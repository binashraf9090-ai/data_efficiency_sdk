# Data Efficiency SDK

[বাংলা সংস্করণ](README.bn.md)

A Dart SDK for reducing data transfer and supporting offline workflows in Dart and Flutter applications. It provides image optimization, JSON compression, caching, and a persistent queue for host-managed synchronization.

## Features

- `ImageOptimizer` resizes and re-encodes JPEG and PNG images when the result is smaller. PNG transparency is retained. Unsupported or unreadable inputs are returned unchanged.
- `optimizeImageInWorker` runs image processing in a native Dart isolate.
- `TtlCache` provides bounded in-memory caching, expiration, least-recently-used eviction, and coalescing of concurrent loads for the same key.
- `JsonPayloadCodec` encodes JSON as gzip when it is smaller than UTF-8 JSON. The receiver must support the selected encoding.
- `OfflineQueue` stores pending operations, supports retries with exponential backoff, and exposes failure details for inspection.
- `FileQueueStore` and `FileByteCache` provide file-backed persistence in Dart IO environments.

## Getting started

Use a Dart SDK compatible with the lockfile. The current development lockfile requires Dart 3.11 or later.

```sh
dart pub get
dart analyze
dart test
dart run example/main.dart
```

To use the package from another Dart or Flutter project, add a path dependency to its `pubspec.yaml`.

```yaml
dependencies:
  data_efficiency_sdk:
    path: /path/to/data_efficiency_sdk
```

Replace the example path with the location of the package on your machine.

Or add it directly from GitHub without cloning:

```yaml
dependencies:
  data_efficiency_sdk:
    git:
      url: [https://github.com/binashraf9090-ai/data_efficiency_sdk.git](https://github.com/binashraf9090-ai/data_efficiency_sdk.git)
      ref: v0.1.0
```
## Image optimization

```dart
import 'dart:typed_data';
import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';

MediaResult optimizeImage(Uint8List bytes) =>
    ImageOptimizer(maxWidth: 1280, maxHeight: 1280, jpegQuality: 78)
        .optimize(bytes, mimeType: 'image/jpeg');
```

Use the returned `bytes` and `mimeType` together. The original bytes are returned if re-encoding does not reduce the size or processing fails. JPEG re-encoding can affect visual quality.

For native Flutter applications, use the worker helper to avoid blocking the UI isolate.

```dart
final result = await optimizeImageInWorker(
  imageBytes,
  maxWidth: 1280,
  maxHeight: 1280,
  mimeType: 'image/jpeg',
);
```

The helper uses a separate isolate on native platforms. Its metrics are not shared with the calling isolate. On Web its future completes with an `UnsupportedError`; a separately integrated Web Worker is needed for parallel processing.

## TTL cache

```dart
import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';

final cache = TtlCache<String, String>(
  maxEntries: 128,
  ttl: const Duration(minutes: 5),
);

Future<String> getCatalog(Future<String> Function() fetch) =>
    cache.getOrLoad('catalog:public:v1', fetch);

void refreshCatalog() => cache.invalidate('catalog:public:v1');
```

Include all inputs that affect a result in the cache key, such as account scope, language, and version. Invalidate affected entries when data changes. Values should be treated as immutable.

## Gzip JSON

```dart
const codec = JsonPayloadCodec();
final encoded = codec.encode({'items': ['apple', 'pear']});
final decoded = codec.decode(encoded);
print(encoded.encoding); // gzip or identity
```

When transmitting a payload, communicate its encoding to the receiver. Only send gzip request bodies to services that support them. `example/http_interceptor.dart` demonstrates a native HTTP wrapper with gzip negotiation and cache invalidation.

## Offline queue

```dart
import 'dart:io';
import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';
import 'package:data_efficiency_sdk/data_efficiency_io.dart';

final queue = OfflineQueue(
  store: FileQueueStore(File('app-data/queue.json')),
);

// In an async function:
await queue.enqueue(
  id: 'draft-unique-id',
  type: 'draft',
  payload: {'text': 'Hello'},
);

for (final item in await queue.list()) {
  print('${item.id}: ${item.lastError}, next: ${item.nextRetryAt}');
}
```

The host application calls `drain` when connectivity returns and when retries are due. Its send callback must throw on failure. Use `isRetryable` to classify permanent failures, and `retryFailed` to manually reset a failed item.

`OfflineQueue` rejects duplicate IDs while they are queued. Delivery can repeat, so the receiving application must handle repeated IDs idempotently. A successfully delivered ID can be enqueued again. The queue does not guarantee exactly-once delivery.

`lastError` records the most recent delivery error. `nextRetryAt` is null for new items and terminal failures. Error text may contain application data; consider its contents before including it in logs.

## File persistence and recovery

File stores write a temporary file in the same directory and rename it into place. The previous snapshot is retained as `.bak`. When the primary file is corrupt, a valid backup is restored and the original is copied to a `.corrupt-…` file.

If no valid backup exists, the byte cache can start empty. The queue reports an error instead of silently discarding pending work. `FileQueueStore.resetCorruptFile()` explicitly resets a corrupt queue after preserving its file and can lose pending work.

Restoring an older snapshot may replay previously delivered items or omit newer ones. Rename and durability guarantees depend on the filesystem.

## Limitations and benchmarks

- File stores are intended for a single-process pilot. Do not share a file between concurrent store instances or processes. Large workloads may require a database-backed implementation.
- The file APIs require `dart:io`. Web applications need a separate persistent `QueueStore` implementation.
- The SDK does not automatically detect connectivity, schedule background work, or send HTTP requests. The host application owns those responsibilities.
- Image savings depend on the source and quality settings. Five 1280 × 720 JPEG samples yielded approximately 28.2–29.8% savings. A 27–40% range is a test target, not a guarantee.
- The repetitive 500-item JSON in `tool/bench_json.dart` achieved 93.9% savings. Other payloads may compress much less.
- Platform-specific testing, real-network benchmarks, audio/video support, and a team dashboard remain future work.

Run the sample benchmarks with

```sh
dart run tool/bench_json.dart
dart run tool/bench_queue.dart
```

## License

The public core is available under the [MIT License](LICENSE). Separately developed proprietary services may have their own terms. The package currently has `publish_to: none` in `pubspec.yaml`.

