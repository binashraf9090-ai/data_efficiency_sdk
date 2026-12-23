import 'dart:typed_data';

import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';
import 'package:image/image.dart' as img;

Future<void> main() async {
  final picture = img.Image(width: 1800, height: 1200);
  for (final pixel in picture) {
    pixel.setRgb(pixel.x % 256, pixel.y % 256, (pixel.x + pixel.y) % 256);
  }
  final original = Uint8List.fromList(img.encodeJpg(picture, quality: 95));
  final metrics = EfficiencyMetrics();
  final policy = const NetworkPolicy();
  final optimized = policy
      .imageOptimizer(ConnectionMode.constrained, metrics: metrics)
      .optimize(original);
  print(
      'Synthetic image: ${original.length} -> ${optimized.bytes.length} bytes');
  print('Media savings: ${metrics.mediaSavingsPercent.toStringAsFixed(1)}%');

  final cache = TtlCache<String, Uint8List>(metrics: metrics);
  var loads = 0;
  Future<Uint8List> load() async {
    loads++;
    return optimized.bytes;
  }

  await cache.getOrLoad('demo:product:1', load);
  await cache.getOrLoad('demo:product:1', load);
  print('Demo loader calls: $loads');
  print('Metrics: ${metrics.snapshot()}');

  final queue = OfflineQueue(store: MemoryQueueStore());
  await queue
      .enqueue(id: 'demo-draft-1', type: 'draft', payload: {'text': 'Hello'});
  await queue.drain((item) async {
    print('Host would send ${item.type} with ID ${item.id}');
  });
}
