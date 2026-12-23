import 'dart:convert';
import 'dart:io';

import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';
import 'package:image/image.dart' as img;

/// Usage: dart run example/compare_images.dart input-directory output-directory
Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('Provide input and output directories.');
    exitCode = 1;
    return;
  }
  final input = Directory(args[0]);
  final output = Directory(args[1]);
  if (await input.resolveSymbolicLinks() ==
      await output
          .create(recursive: true)
          .then((directory) => directory.resolveSymbolicLinks())) {
    throw ArgumentError('Input and output directories must differ.');
  }
  final files = await input
      .list()
      .where((entry) =>
          entry is File &&
          RegExp(r'\.(jpe?g|png)$', caseSensitive: false).hasMatch(entry.path))
      .cast<File>()
      .toList();
  files.sort((a, b) => a.path.compareTo(b.path));
  final results = <Map<String, Object?>>[];
  final optimizer = ImageOptimizer();
  for (final file in files) {
    final bytes = await file.readAsBytes();
    final image = img.decodeImage(bytes);
    final result = optimizer.optimize(bytes,
        mimeType: file.path.toLowerCase().endsWith('.png')
            ? 'image/png'
            : 'image/jpeg');
    final name = file.uri.pathSegments.last;
    final destination = File('${output.path}/$name');
    if (await destination.exists()) {
      throw StateError('Output already exists: ${destination.path}');
    }
    await destination.writeAsBytes(result.bytes);
    final row = <String, Object?>{
      'file': name,
      'width': image?.width,
      'height': image?.height,
      'originalBytes': bytes.length,
      'optimizedBytes': result.bytes.length,
      'savingsPercent':
          bytes.isEmpty ? 0 : (1 - result.bytes.length / bytes.length) * 100,
    };
    results.add(row);
    stdout.writeln(jsonEncode(row));
  }
  final report = File('${output.path}/report.json');
  if (await report.exists()) throw StateError('Report already exists.');
  await report
      .writeAsString(const JsonEncoder.withIndent('  ').convert(results));
}
