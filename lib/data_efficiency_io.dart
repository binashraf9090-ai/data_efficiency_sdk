/// File-backed persistence for Dart environments with dart:io.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:collection';
import 'dart:typed_data';

import 'src/queue.dart';

// All files are owned by one store instance. Temporary files are in the same
// directory so rename stays on the same filesystem.
Future<void> _atomicWrite(File file, List<int> bytes) async {
  await file.parent.create(recursive: true);
  final temporary = File('${file.path}.tmp');
  try {
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(file.path);
  } finally {
    if (await temporary.exists()) await temporary.delete();
  }
}

Future<void> _quarantine(File file) async {
  var path = '${file.path}.corrupt-${DateTime.now().microsecondsSinceEpoch}';
  while (await File(path).exists()) {
    path = '$path.bak';
  }
  await file.copy(path);
}

Future<T> _readSnapshot<T>(
    File file, T Function(Object?) decode, T Function() empty,
    {required bool allowEmptyRecovery}) async {
  final backup = File('${file.path}.bak');
  if (!await file.exists()) {
    if (!await backup.exists()) return empty();
    try {
      final bytes = await backup.readAsBytes();
      final value = decode(jsonDecode(utf8.decode(bytes)));
      await _atomicWrite(file, bytes);
      return value;
    } on FormatException {
      if (!allowEmptyRecovery) rethrow;
      await _quarantine(backup);
      await _atomicWrite(file, utf8.encode(jsonEncode(empty())));
      return empty();
    }
  }
  try {
    return decode(jsonDecode(await file.readAsString()));
  } on FormatException {
    // Try the previous committed snapshot before considering an empty cache.
  }
  if (await backup.exists()) {
    try {
      final bytes = await backup.readAsBytes();
      final value = decode(jsonDecode(utf8.decode(bytes)));
      await _quarantine(file);
      await _atomicWrite(file, bytes);
      return value;
    } on FormatException {
      // An invalid backup cannot be used for recovery.
    }
  }
  if (!allowEmptyRecovery) {
    throw FormatException(
        'Queue file is corrupt and no valid backup exists: ${file.path}');
  }
  await _quarantine(file);
  await _atomicWrite(file, utf8.encode(jsonEncode(empty())));
  return empty();
}

Future<void> _writeSnapshot<T>(
    File file, Object value, T Function(Object?) decode, T Function() empty,
    {required bool allowEmptyRecovery}) async {
  decode(value);
  await _readSnapshot(file, decode, empty,
      allowEmptyRecovery: allowEmptyRecovery);
  if (await file.exists()) {
    await _atomicWrite(File('${file.path}.bak'), await file.readAsBytes());
  }
  await _atomicWrite(file, utf8.encode(jsonEncode(value)));
}

List<Map<String, dynamic>> _decodeQueue(Object? value) {
  if (value is! List) throw const FormatException('Invalid queue snapshot');
  final entries = <Map<String, dynamic>>[];
  final ids = <String>{};
  for (final entry in value) {
    if (entry is! Map<String, dynamic> ||
        entry['id'] is! String ||
        (entry['id'] as String).isEmpty ||
        entry['type'] is! String ||
        (entry['type'] as String).isEmpty ||
        entry['payload'] is! Map<String, dynamic> ||
        entry['attempts'] is! int ||
        (entry['attempts'] as int) < 0 ||
        entry['nextAttempt'] is! String ||
        entry['failed'] is! bool ||
        (entry['lastError'] != null && entry['lastError'] is! String) ||
        !ids.add(entry['id'] as String)) {
      throw const FormatException('Invalid queue entry');
    }
    QueueItem.fromJson(entry); // Also validates the timestamp.
    entries.add(entry);
  }
  return entries;
}

List<Map<String, dynamic>> _emptyQueue() => [];

typedef _CacheEntry = ({Uint8List bytes, DateTime expires});

Map<String, _CacheEntry> _decodeCache(Object? value) {
  if (value is! Map<String, dynamic>)
    throw const FormatException('Invalid cache snapshot');
  final entries = <String, _CacheEntry>{};
  for (final entry in value.entries) {
    final data = entry.value;
    if (data is! Map<String, dynamic> ||
        data['bytes'] is! String ||
        data['expires'] is! String) {
      throw const FormatException('Invalid cache entry');
    }
    entries[entry.key] = (
      bytes: base64Decode(data['bytes'] as String),
      expires: DateTime.parse(data['expires'] as String),
    );
  }
  return entries;
}

Map<String, _CacheEntry> _emptyCache() => {};

/// Use a dedicated file per queue. One process/queue instance should own it.
/// Recovery can replay an older snapshot. Delivery handlers must be idempotent.
class FileQueueStore implements QueueStore {
  final File file;
  FileQueueStore(this.file);

  @override
  Future<List<Map<String, dynamic>>> load() =>
      _readSnapshot(file, _decodeQueue, _emptyQueue, allowEmptyRecovery: false);

  @override
  Future<void> save(List<Map<String, dynamic>> entries) =>
      _writeSnapshot(file, entries, _decodeQueue, _emptyQueue,
          allowEmptyRecovery: false);

  /// Explicitly discard an unrecoverable queue after preserving its file.
  /// This can lose pending work. It refuses to reset a valid queue.
  Future<void> resetCorruptFile() async {
    if (!await file.exists()) throw StateError('No corrupt queue file');
    try {
      _decodeQueue(jsonDecode(await file.readAsString()));
    } on FormatException {
      await _quarantine(file);
      await _atomicWrite(file, utf8.encode('[]'));
      return;
    }
    throw StateError('Queue file is valid');
  }
}

/// Small, file-backed byte cache for a single process. The limit counts payload
/// bytes. A JSON snapshot is rewritten on changes, so use a database-backed
/// implementation for large caches.
class FileByteCache {
  final File file;
  final int maxBytes;
  final Duration ttl;
  final DateTime Function() _now;
  final _entries =
      LinkedHashMap<String, ({Uint8List bytes, DateTime expires})>();
  Future<void> _tail = Future.value();
  bool _loaded = false;

  FileByteCache(this.file,
      {this.maxBytes = 32 * 1024 * 1024,
      this.ttl = const Duration(minutes: 15),
      DateTime Function()? now})
      : _now = now ?? DateTime.now {
    if (maxBytes < 1 || ttl <= Duration.zero)
      throw ArgumentError('Invalid cache limits');
  }

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> _load() async {
    if (_loaded) return;
    final restored = await _readSnapshot(file, _decodeCache, _emptyCache,
        allowEmptyRecovery: true);
    _entries.clear();
    _entries.addAll(restored);
    _trim();
    _loaded = true;
  }

  void _trim() {
    final now = _now();
    _entries.removeWhere((_, entry) => !now.isBefore(entry.expires));
    var size =
        _entries.values.fold<int>(0, (sum, entry) => sum + entry.bytes.length);
    while (size > maxBytes && _entries.isNotEmpty) {
      size -= _entries.remove(_entries.keys.first)!.bytes.length;
    }
  }

  Future<void> _save() async {
    try {
      await _writeSnapshot(
          file,
          {
            for (final entry in _entries.entries)
              entry.key: {
                'bytes': base64Encode(entry.value.bytes),
                'expires': entry.value.expires.toUtc().toIso8601String(),
              },
          },
          _decodeCache,
          _emptyCache,
          allowEmptyRecovery: true);
    } catch (_) {
      // Reload the committed snapshot on the next operation.
      _entries.clear();
      _loaded = false;
      rethrow;
    }
  }

  Future<Uint8List?> get(String key) => _serial(() async {
        await _load();
        final entry = _entries.remove(key);
        if (entry == null) return null;
        if (!_now().isBefore(entry.expires)) {
          await _save();
          return null;
        }
        _entries[key] = entry;
        return Uint8List.fromList(entry.bytes);
      });

  Future<void> put(String key, Uint8List bytes) {
    final copy = Uint8List.fromList(bytes);
    return _serial(() async {
      await _load();
      if (copy.length > maxBytes) return;
      _entries.remove(key);
      _entries[key] = (bytes: copy, expires: _now().add(ttl));
      _trim();
      await _save();
    });
  }

  Future<void> clear() => _serial(() async {
        await _load();
        _entries.clear();
        await _save();
      });
}
