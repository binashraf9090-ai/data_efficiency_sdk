import 'dart:async';
import 'dart:convert';

/// Persistence boundary. Implementations must replace the stored snapshot
/// atomically where the platform permits.
abstract interface class QueueStore {
  Future<List<Map<String, dynamic>>> load();
  Future<void> save(List<Map<String, dynamic>> entries);
}

class MemoryQueueStore implements QueueStore {
  String _data = '[]';
  @override
  Future<List<Map<String, dynamic>>> load() async =>
      (jsonDecode(_data) as List).cast<Map<String, dynamic>>();
  @override
  Future<void> save(List<Map<String, dynamic>> entries) async {
    _data = jsonEncode(entries);
  }
}

class QueueItem {
  final String id;
  final String type;
  final Map<String, dynamic> payload;
  final int attempts;
  final DateTime nextAttempt;
  final bool failed;

  /// Last delivery error, if available. May contain application data.
  final String? lastError;

  /// Scheduled retry time, or null for a new or terminally failed item.
  DateTime? get nextRetryAt => failed || attempts == 0 ? null : nextAttempt;

  QueueItem({
    required this.id,
    required this.type,
    required Map<String, dynamic> payload,
    required this.nextAttempt,
    this.attempts = 0,
    this.failed = false,
    this.lastError,
  }) : payload = jsonDecode(jsonEncode(payload)) as Map<String, dynamic>;

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'payload': payload,
        'attempts': attempts,
        'nextAttempt': nextAttempt.toUtc().toIso8601String(),
        'failed': failed,
        if (lastError != null) 'lastError': lastError,
      };

  factory QueueItem.fromJson(Map<String, dynamic> json) => QueueItem(
        id: json['id'] as String,
        type: json['type'] as String,
        payload: json['payload'] as Map<String, dynamic>,
        attempts: json['attempts'] as int,
        nextAttempt: DateTime.parse(json['nextAttempt'] as String),
        failed: json['failed'] as bool,
        lastError: json['lastError'] as String?,
      );

  QueueItem withState(
          {required int attempts,
          required DateTime nextAttempt,
          required bool failed,
          String? lastError,
          bool clearError = false}) =>
      QueueItem(
          id: id,
          type: type,
          payload: payload,
          attempts: attempts,
          nextAttempt: nextAttempt,
          failed: failed,
          lastError: clearError ? null : lastError ?? this.lastError);
}

/// A single-process offline queue. Call drain when connectivity returns and
/// again at the next retry time. The handler must tolerate repeat delivery.
class OfflineQueue {
  final QueueStore store;
  final int maxAttempts;
  final Duration baseDelay;
  final Duration maxDelay;
  final DateTime Function() _now;
  Future<void> _tail = Future.value();
  Future<void>? _draining;

  OfflineQueue({
    required this.store,
    this.maxAttempts = 5,
    this.baseDelay = const Duration(seconds: 2),
    this.maxDelay = const Duration(minutes: 5),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    if (maxAttempts < 1 || baseDelay <= Duration.zero || maxDelay < baseDelay) {
      throw ArgumentError('Invalid retry settings');
    }
  }

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<List<QueueItem>> _read() async =>
      (await store.load()).map(QueueItem.fromJson).toList();
  Future<void> _write(List<QueueItem> items) =>
      store.save(items.map((item) => item.toJson()).toList());

  Future<List<QueueItem>> list() => _serial(_read);

  /// Returns false if an item with the same ID is already queued.
  Future<bool> enqueue(
      {required String id,
      required String type,
      required Map<String, dynamic> payload}) {
    if (id.isEmpty || type.isEmpty)
      throw ArgumentError('id and type are required');
    final item =
        QueueItem(id: id, type: type, payload: payload, nextAttempt: _now());
    return _serial(() async {
      final items = await _read();
      if (items.any((entry) => entry.id == id)) return false;
      items.add(item);
      await _write(items);
      return true;
    });
  }

  Future<void> retryFailed(String id) => _serial(() async {
        final items = await _read();
        final index = items.indexWhere((item) => item.id == id && item.failed);
        if (index < 0) return;
        items[index] = items[index].withState(
            attempts: 0, nextAttempt: _now(), failed: false, clearError: true);
        await _write(items);
      });

  /// A failed delivery is retried unless [isRetryable] returns false or the
  /// attempt limit is reached. Concurrent drains share the first handler.
  Future<void> drain(Future<void> Function(QueueItem item) send,
      {bool Function(Object error)? isRetryable}) {
    final active = _draining;
    if (active != null) return active;
    final run = _drain(send, isRetryable).whenComplete(() {
      _draining = null;
    });
    _draining = run;
    return run;
  }

  Future<void> _drain(Future<void> Function(QueueItem item) send,
      bool Function(Object error)? isRetryable) async {
    final ready = (await list())
        .where((item) => !item.failed && !item.nextAttempt.isAfter(_now()))
        .toList();
    for (final item in ready) {
      Object? failure;
      try {
        await send(item);
      } catch (error) {
        failure = error;
      }
      await _serial(() async {
        final items = await _read();
        final index = items.indexWhere((entry) => entry.id == item.id);
        if (index < 0) return;
        if (failure == null) {
          items.removeAt(index);
        } else {
          final current = items[index];
          final attempts = current.attempts + 1;
          final terminal = attempts >= maxAttempts ||
              (isRetryable != null && !isRetryable(failure));
          var delay = baseDelay;
          for (var i = 1; i < attempts && delay < maxDelay; i++) {
            delay = delay.inMicroseconds > maxDelay.inMicroseconds ~/ 2
                ? maxDelay
                : delay * 2;
          }
          items[index] = current.withState(
              attempts: attempts,
              nextAttempt: terminal ? _now() : _now().add(delay),
              failed: terminal,
              lastError: _errorSummary(failure));
        }
        await _write(items);
      });
    }
  }

  String _errorSummary(Object error) {
    final text = error.toString();
    return text.length <= 1024 ? text : '${text.substring(0, 1024)}…';
  }
}
