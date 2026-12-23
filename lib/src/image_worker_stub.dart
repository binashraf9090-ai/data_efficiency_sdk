import 'dart:typed_data';

import 'media.dart';

/// Browser builds need a separately configured Web Worker.
Future<MediaResult> optimizeImageInWorker(Uint8List input,
        {int maxWidth = 1280,
        int maxHeight = 1280,
        int jpegQuality = 78,
        String mimeType = 'application/octet-stream'}) =>
    Future.error(UnsupportedError('Use a Web Worker on this platform.'));
