import 'dart:isolate';
import 'dart:typed_data';

import 'media.dart';

/// Runs image optimization in a native Dart isolate.
/// Metrics belong to the worker; use the returned sizes for host metrics.
Future<MediaResult> optimizeImageInWorker(Uint8List input,
    {int maxWidth = 1280,
    int maxHeight = 1280,
    int jpegQuality = 78,
    String mimeType = 'application/octet-stream'}) {
  final bytes = Uint8List.fromList(input);
  return Isolate.run(() => ImageOptimizer(
          maxWidth: maxWidth, maxHeight: maxHeight, jpegQuality: jpegQuality)
      .optimize(bytes, mimeType: mimeType));
}
