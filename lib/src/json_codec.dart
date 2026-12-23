import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// A payload and its encoding. The receiver must support the chosen encoding.
class EncodedJson {
  final Uint8List bytes;
  final String encoding;
  const EncodedJson(this.bytes, this.encoding);
}

/// Lossless JSON compression. Small or incompressible payloads remain plain.
class JsonPayloadCodec {
  const JsonPayloadCodec();

  EncodedJson encode(Object? value) {
    final raw = Uint8List.fromList(utf8.encode(jsonEncode(value)));
    final zipped = Uint8List.fromList(GZipEncoder().encode(raw));
    return zipped.length < raw.length
        ? EncodedJson(zipped, 'gzip')
        : EncodedJson(raw, 'identity');
  }

  Object? decode(EncodedJson payload) {
    final bytes = switch (payload.encoding) {
      'identity' => payload.bytes,
      'gzip' => GZipDecoder().decodeBytes(payload.bytes),
      _ => throw ArgumentError('Unsupported encoding'),
    };
    return jsonDecode(utf8.decode(bytes));
  }
}
