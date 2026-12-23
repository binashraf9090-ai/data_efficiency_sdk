import 'dart:convert';
import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';

void main() {
  // একটি বাস্তবসম্মত ৫০০ প্রোডাক্টের বড় JSON লিস্ট
  final sampleData = {
    'status': 'ok',
    'items': List.generate(
      500,
      (i) => {
        'id': 'prod-$i',
        'name': 'Sample Product Item $i',
        'price': 150 + (i % 50),
        'inStock': i.isEven,
        'category': 'groceries',
      },
    ),
  };

  final rawBytes = utf8.encode(jsonEncode(sampleData)).length;
  const codec = JsonPayloadCodec();

  final sw = Stopwatch()..start();
  final encoded = codec.encode(sampleData);
  final decoded = codec.decode(encoded);
  sw.stop();

  final compressedBytes = encoded.bytes.length;
  final savedPercent = ((rawBytes - compressedBytes) / rawBytes * 100);

  print('Encoding: ${encoded.encoding}');
  print('Before: $rawBytes bytes -> After: $compressedBytes bytes');
  print('Savings: ${savedPercent.toStringAsFixed(1)}%');
  print('Time (encode + decode): ${sw.elapsedMilliseconds} ms');
  print('Data intact: ${(decoded as Map)['items'].length == 500}');
}
