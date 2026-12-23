import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';

/// Native Dart example. The host supplies an appropriate cache scope and
/// explicitly opts into gzip request bodies when its server supports them.
class JsonHttpInterceptor {
  final HttpClient _client = HttpClient()..autoUncompress = false;
  final TtlCache<String, ({Object? value})> _cache = TtlCache();
  final JsonPayloadCodec _codec = const JsonPayloadCodec();

  String _key(Uri uri, String scope) => jsonEncode([scope, uri.toString()]);

  Future<Object?> get(Uri uri, {required String scope}) async {
    final result = await _cache.getOrLoad(_key(uri, scope), () async {
      final request = await _client.getUrl(uri);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      final response = await request.close();
      final bytes = await _read(response);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('GET failed: ${response.statusCode}', uri: uri);
      }
      final encoding =
          response.headers.value(HttpHeaders.contentEncodingHeader) ??
              'identity';
      return (value: _codec.decode(EncodedJson(bytes, encoding.toLowerCase())));
    });
    return result.value;
  }

  /// Invalidate affected GET entries only after the write succeeds.
  Future<void> post(Uri uri, Object? body,
      {required String scope,
      required List<Uri> invalidate,
      bool supportsGzipRequests = false}) async {
    final request = await _client.postUrl(uri);
    request.headers.contentType = ContentType.json;
    final encoded = _codec.encode(body);
    if (supportsGzipRequests && encoded.encoding == 'gzip') {
      request.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
      request.add(encoded.bytes);
    } else {
      request.add(utf8.encode(jsonEncode(body)));
    }
    final response = await request.close();
    await response.drain<void>();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('POST failed: ${response.statusCode}', uri: uri);
    }
    for (final cachedUri in invalidate) {
      _cache.invalidate(_key(cachedUri, scope));
    }
  }

  Future<Uint8List> _read(HttpClientResponse response) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  void close() => _client.close();
}
