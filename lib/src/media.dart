import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'metrics.dart';

class MediaResult {
  final Uint8List bytes;
  final String mimeType;
  final int originalBytes;
  final bool changed;
  const MediaResult(
      this.bytes, this.mimeType, this.originalBytes, this.changed);
}

/// Optimizes JPEG and PNG images. Unsupported or unreadable input is returned
/// unchanged. PNG transparency is retained. The original wins if it is smaller.
/// This method is synchronous. Run it in a worker isolate for large images.
/// See the README for a Dart/Flutter example.
class ImageOptimizer {
  final int maxWidth;
  final int maxHeight;
  final int jpegQuality;
  final EfficiencyMetrics metrics;

  ImageOptimizer({
    this.maxWidth = 1280,
    this.maxHeight = 1280,
    this.jpegQuality = 78,
    EfficiencyMetrics? metrics,
  }) : metrics = metrics ?? EfficiencyMetrics() {
    if (maxWidth < 1 || maxHeight < 1 || jpegQuality < 1 || jpegQuality > 100) {
      throw ArgumentError('Invalid image optimization settings');
    }
  }

  MediaResult optimize(Uint8List input,
      {String mimeType = 'application/octet-stream'}) {
    var output = input;
    final jpeg = input.length >= 3 &&
        input[0] == 0xff &&
        input[1] == 0xd8 &&
        input[2] == 0xff;
    final png = input.length >= 8 &&
        input[0] == 137 &&
        input[1] == 80 &&
        input[2] == 78 &&
        input[3] == 71 &&
        input[4] == 13 &&
        input[5] == 10 &&
        input[6] == 26 &&
        input[7] == 10;
    if (jpeg || png) {
      try {
        final decoded = jpeg ? img.decodeJpg(input) : img.decodePng(input);
        if (decoded != null && decoded.numFrames == 1) {
          var image = jpeg ? img.bakeOrientation(decoded) : decoded;
          final ratio = [maxWidth / image.width, maxHeight / image.height, 1.0]
              .reduce((a, b) => a < b ? a : b);
          if (ratio < 1) {
            final width = (image.width * ratio).round().clamp(1, maxWidth);
            final height = (image.height * ratio).round().clamp(1, maxHeight);
            image = img.copyResize(image,
                width: width,
                height: height,
                interpolation: img.Interpolation.average);
          }
          final encoded = jpeg
              ? img.encodeJpg(image, quality: jpegQuality)
              : img.encodePng(image, level: 6);
          if (encoded.length < input.length)
            output = Uint8List.fromList(encoded);
        }
      } catch (_) {
        // Preserve the original if the codec cannot process this image.
      }
    }
    metrics.originalMediaBytes += input.length;
    metrics.optimizedMediaBytes += output.length;
    // The caller's MIME type describes the original bytes. Only replace it
    // when we actually return a newly encoded image.
    if (!identical(output, input)) {
      mimeType = jpeg ? 'image/jpeg' : 'image/png';
    }
    return MediaResult(
        output, mimeType, input.length, !identical(output, input));
  }
}
