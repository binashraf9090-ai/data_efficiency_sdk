import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:data_efficiency_sdk/data_efficiency_io.dart';
import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

void main() {
  test('worker optimization matches synchronous output', () async {
    final image = img.Image(width: 120, height: 80);
    final bytes = Uint8List.fromList(img.encodeJpg(image, quality: 95));
    final expected = ImageOptimizer(maxWidth: 40, maxHeight: 40)
        .optimize(bytes, mimeType: 'image/jpeg');
    final actual = await optimizeImageInWorker(bytes,
        maxWidth: 40, maxHeight: 40, mimeType: 'image/jpeg');
    expect(actual.bytes, expected.bytes);
    expect(actual.mimeType, expected.mimeType);
    expect(actual.changed, expected.changed);
  });
  group('TTL cache', () {
    test('expired recent entries do not evict live entries', () {
      var now = DateTime.utc(2025);
      final cache = TtlCache<String, int>(
          maxEntries: 2, ttl: const Duration(seconds: 10), now: () => now);
      cache.put('old', 1);
      now = now.add(const Duration(seconds: 5));
      cache.put('live', 2);
      expect(cache.get('old'), 1); // Make the older entry most recently used.
      now = now.add(const Duration(seconds: 5));
      cache.put('new', 3);
      expect(cache.get('old'), isNull);
      expect(cache.get('live'), 2);
      expect(cache.get('new'), 3);
    });
    test('coalesces loads, expires entries and evicts least recent', () async {
      var now = DateTime.utc(2025);
      final cache = TtlCache<String, int>(
          maxEntries: 2, ttl: const Duration(seconds: 10), now: () => now);
      final pending = Completer<int>();
      var loads = 0;
      Future<int> load() {
        loads++;
        return pending.future;
      }

      final first = cache.getOrLoad('a', load);
      final second = cache.getOrLoad('a', load);
      pending.complete(42);
      expect(await Future.wait([first, second]), [42, 42]);
      expect(loads, 1);
      cache.put('b', 2);
      expect(cache.get('a'), 42);
      cache.put('c', 3);
      expect(cache.get('b'), isNull);
      now = now.add(const Duration(seconds: 11));
      expect(cache.get('a'), isNull);
    });
    test('invalidating an in-flight request prevents stale caching', () async {
      final cache = TtlCache<String, int>();
      final pending = Completer<int>();
      final result = cache.getOrLoad('a', () => pending.future);
      cache.invalidate('a');
      pending.complete(1);
      expect(await result, 1);
      expect(cache.get('a'), isNull);
    });
    test('failed loads can be retried', () async {
      final cache = TtlCache<String, int>();
      await expectLater(
          cache.getOrLoad('a', () async => throw StateError('fail')),
          throwsStateError);
      expect(await cache.getOrLoad('a', () async => 3), 3);
    });
  });
  test('unchanged image preserves the supplied MIME type', () {
    final bytes = Uint8List.fromList([255, 216, 255, 0]);
    final result =
        ImageOptimizer().optimize(bytes, mimeType: 'custom/original');
    expect(result.changed, isFalse);
    expect(result.bytes, same(bytes));
    expect(result.mimeType, 'custom/original');
  });
  test('JPEG resize and fallback', () {
    final image = img.Image(width: 800, height: 600);
    for (final pixel in image) {
      pixel.setRgb(pixel.x % 256, pixel.y % 256, (pixel.x + pixel.y) % 256);
    }
    final original = Uint8List.fromList(img.encodeJpg(image, quality: 95));
    final optimizer = ImageOptimizer(maxWidth: 320, maxHeight: 320);
    final result = optimizer.optimize(original);
    expect(result.changed, isTrue);
    expect(result.bytes.length, lessThan(original.length));
    expect(img.decodeJpg(result.bytes)!.width, 320);
    final invalid = Uint8List.fromList([255, 216, 255, 0]);
    expect(optimizer.optimize(invalid).bytes, invalid);
    expect(optimizer.metrics.mediaSavingsPercent, greaterThan(0));
  });
  test('PNG retains transparency', () {
    final image = img.Image(width: 200, height: 200, numChannels: 4);
    img.fill(image, color: img.ColorRgba8(20, 40, 60, 80));
    final result = ImageOptimizer(maxWidth: 50, maxHeight: 50)
        .optimize(Uint8List.fromList(img.encodePng(image, level: 0)));
    final decoded = img.decodePng(result.bytes)!;
    expect(decoded.width, 50);
    expect(decoded.getPixel(0, 0).a, 80);
  });
  test('JSON gzip round trip and plain fallback', () {
    const codec = JsonPayloadCodec();
    final data = {'items': List.filled(200, 'product')};
    final encoded = codec.encode(data);
    expect(encoded.encoding, 'gzip');
    expect(codec.decode(encoded), data);
    expect(codec.encode(1).encoding, 'identity');
  });
  test('queue persists, retries with backoff and retains failed items',
      () async {
    final dir = await Directory.systemTemp.createTemp('efficiency_test_');
    try {
      final file = File('${dir.path}/queue.json');
      var now = DateTime.utc(2025);
      OfflineQueue create() => OfflineQueue(
          store: FileQueueStore(file), now: () => now, maxAttempts: 2);
      final queue = create();
      expect(
          await queue
              .enqueue(id: '1', type: 'draft', payload: {'text': 'hello'}),
          isTrue);
      expect(await queue.enqueue(id: '1', type: 'draft', payload: {}), isFalse);
      final restored = create();
      var sends = 0;
      Future<void> fail(QueueItem item) async {
        sends++;
        throw StateError('offline');
      }

      await restored.drain(fail);
      await restored.drain(fail);
      expect(sends, 1);
      now = now.add(const Duration(seconds: 3));
      await restored.drain(fail);
      expect((await restored.list()).single.failed, isTrue);
      await restored.retryFailed('1');
      await restored.drain((item) async {
        expect(item.payload['text'], 'hello');
      });
      expect(await restored.list(), isEmpty);
    } finally {
      await dir.delete(recursive: true);
    }
  });
  test('concurrent queue drains send once', () async {
    final queue = OfflineQueue(store: MemoryQueueStore());
    await queue.enqueue(id: '1', type: 'draft', payload: {});
    final pending = Completer<void>();
    var sends = 0;
    Future<void> send(QueueItem _) async {
      sends++;
      await pending.future;
    }

    final first = queue.drain(send);
    final second = queue.drain(send);
    pending.complete();
    await Future.wait([first, second]);
    expect(sends, 1);
  });
  test('file cache survives restart and expires entries', () async {
    final dir = await Directory.systemTemp.createTemp('efficiency_cache_');
    try {
      var now = DateTime.utc(2025);
      final file = File('${dir.path}/cache.json');
      FileByteCache create() => FileByteCache(file,
          maxBytes: 4, ttl: const Duration(seconds: 10), now: () => now);
      final cache = create();
      await cache.put('a', Uint8List.fromList([1, 2, 3]));
      final restored = create();
      expect(await restored.get('a'), [1, 2, 3]);
      await restored.put('b', Uint8List.fromList([4, 5]));
      expect(await restored.get('a'), isNull);
      now = now.add(const Duration(seconds: 11));
      expect(await restored.get('b'), isNull);
    } finally {
      await dir.delete(recursive: true);
    }
  });
  group('file recovery', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('efficiency_recovery_');
    });
    tearDown(() async => dir.delete(recursive: true));

    test('interrupted temporary writes do not replace committed data',
        () async {
      final file = File('${dir.path}/queue.json');
      final store = FileQueueStore(file);
      final queue = OfflineQueue(store: store);
      await queue.enqueue(id: 'a', type: 'draft', payload: {});
      await File('${file.path}.tmp').writeAsString('[broken');
      expect((await store.load()).single['id'], 'a');
      await store.save(await store.load());
      expect((await store.load()).single['id'], 'a');
    });

    test('failed replacement preserves committed queue and cache', () async {
      final queueFile = File('${dir.path}/queue.json');
      final queue = OfflineQueue(store: FileQueueStore(queueFile));
      await queue.enqueue(id: 'a', type: 'draft', payload: {});
      await Directory('${queueFile.path}.bak').create();
      await expectLater(queue.enqueue(id: 'b', type: 'draft', payload: {}),
          throwsA(isA<FileSystemException>()));
      expect((await queue.list()).single.id, 'a');

      final cacheFile = File('${dir.path}/cache.json');
      final cache = FileByteCache(cacheFile);
      await cache.put('a', Uint8List.fromList([1]));
      await Directory('${cacheFile.path}.bak').create();
      await expectLater(cache.put('b', Uint8List.fromList([2])),
          throwsA(isA<FileSystemException>()));
      expect(await cache.get('a'), [1]);
      expect(await cache.get('b'), isNull);
    });

    test('invalid primary and backup require explicit queue recovery',
        () async {
      final file = File('${dir.path}/queue.json');
      await file.writeAsString('[bad');
      await File('${file.path}.bak').writeAsString('{"wrong":"shape"}');
      await expectLater(FileQueueStore(file).load(), throwsFormatException);
      expect(await file.readAsString(), '[bad');
    });

    test('cache restores previous snapshot and preserves corrupt file',
        () async {
      final file = File('${dir.path}/cache.json');
      final cache = FileByteCache(file);
      await cache.put('a', Uint8List.fromList([1]));
      await cache.put('b', Uint8List.fromList([2]));
      await file.writeAsString('{broken');
      final restored = FileByteCache(file);
      expect(await restored.get('a'), [1]);
      expect(await restored.get('b'), isNull);
      expect(dir.listSync().where((f) => f.path.contains('.corrupt-')),
          isNotEmpty);
    });

    test('unrecoverable cache starts empty and remains usable', () async {
      final file = File('${dir.path}/cache.json');
      await file.writeAsString('{"bad":{"bytes":"!","expires":"bad"}}');
      final cache = FileByteCache(file);
      expect(await cache.get('bad'), isNull);
      await cache.put('new', Uint8List.fromList([7]));
      expect(await FileByteCache(file).get('new'), [7]);
    });

    test('queue restores backup without silently losing corrupt data',
        () async {
      final file = File('${dir.path}/queue.json');
      final queue = OfflineQueue(store: FileQueueStore(file));
      await queue.enqueue(id: 'a', type: 'draft', payload: {});
      await queue.enqueue(id: 'b', type: 'draft', payload: {});
      await file.writeAsString('not json');
      final restored = OfflineQueue(store: FileQueueStore(file));
      expect((await restored.list()).map((e) => e.id), ['a']);
      expect(dir.listSync().where((f) => f.path.contains('.corrupt-')),
          isNotEmpty);
    });

    test('unrecoverable queue requires explicit reset', () async {
      final file = File('${dir.path}/queue.json');
      await file.writeAsString('[{"id":"incomplete"}]');
      final store = FileQueueStore(file);
      await expectLater(store.load(), throwsFormatException);
      expect(await file.readAsString(), contains('incomplete'));
      await store.resetCorruptFile();
      expect(await store.load(), isEmpty);
      await expectLater(store.resetCorruptFile(), throwsStateError);
    });

    test('oversized cache replacement preserves existing entry', () async {
      final cache = FileByteCache(File('${dir.path}/cache.json'), maxBytes: 2);
      await cache.put('a', Uint8List.fromList([1, 2]));
      await cache.put('a', Uint8List.fromList([3, 4, 5]));
      expect(await cache.get('a'), [1, 2]);
    });
  });
  test('concurrent duplicate enqueue accepts one item', () async {
    final queue = OfflineQueue(store: MemoryQueueStore());
    final results = await Future.wait(List.generate(30,
        (i) => queue.enqueue(id: 'same', type: 'draft', payload: {'i': i})));
    expect(results.where((accepted) => accepted), hasLength(1));
    expect(await queue.list(), hasLength(1));
  });
  test('permanent failure is retained without further retries', () async {
    final queue = OfflineQueue(store: MemoryQueueStore());
    await queue.enqueue(id: 'a', type: 'draft', payload: {'value': 1});
    var calls = 0;
    Future<void> send(QueueItem item) async {
      calls++;
      item.payload['value'] = 99;
      throw StateError('permanent');
    }

    await queue.drain(send, isRetryable: (_) => false);
    await queue.drain(send);
    final item = (await queue.list()).single;
    expect(calls, 1);
    expect(item.failed, isTrue);
    expect(item.payload['value'], 1);
    await queue.retryFailed('a');
    expect((await queue.list()).single.attempts, 0);
  });
  test('failure details survive restart and clear on manual retry', () async {
    final dir = await Directory.systemTemp.createTemp('queue_details_');
    try {
      final file = File('${dir.path}/queue.json');
      final now = DateTime.utc(2025);
      final queue = OfflineQueue(store: FileQueueStore(file), now: () => now);
      await queue.enqueue(id: 'a', type: 'draft', payload: {});
      await queue.drain((_) async => throw StateError('offline'));
      final restored =
          OfflineQueue(store: FileQueueStore(file), now: () => now);
      final item = (await restored.list()).single;
      expect(item.lastError, contains('offline'));
      expect(item.nextRetryAt, now.add(const Duration(seconds: 2)));
      final terminal = OfflineQueue(
          store: FileQueueStore(file), now: () => now, maxAttempts: 1);
      final later = OfflineQueue(
          store: FileQueueStore(file),
          now: () => now.add(const Duration(seconds: 3)),
          maxAttempts: 2);
      await later.drain((_) async => throw StateError('permanent'));
      final failed = (await terminal.list()).single;
      expect(failed.failed, isTrue);
      expect(failed.nextRetryAt, isNull);
      await terminal.retryFailed('a');
      expect((await terminal.list()).single.lastError, isNull);
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
