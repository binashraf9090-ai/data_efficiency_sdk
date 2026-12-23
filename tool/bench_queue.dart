import 'dart:io';
import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';
import 'package:data_efficiency_sdk/data_efficiency_io.dart';

Future<void> main() async {
  final dir = await Directory.systemTemp.createTemp('sdk_manual_check_');
  final file = File('${dir.path}/queue.json');

  // ১. অফলাইন-টু-অনলাইন ও ডুপ্লিকেট চেক
  final queue = OfflineQueue(store: FileQueueStore(file));
  await queue.enqueue(id: 'order-1', type: 'order', payload: {'qty': 2});
  final dup =
      await queue.enqueue(id: 'order-1', type: 'order', payload: {'qty': 2});
  print('Duplicate rejected: ${!dup}');

  // ধরা যাক প্রথমে নেট নেই (exception থ্রো করলো)
  await queue.drain((item) async => throw StateError('No internet'));
  print('After offline drain, pending items: ${(await queue.list()).length}');

  // এখন নেট ফিরেছে ধরে নিয়ে আবার drain (অপেক্ষার সময় এড়াতে নতুন instance)
  final sentIds = <String>[];
  final onlineQueue = OfflineQueue(
    store: FileQueueStore(file),
    now: () => DateTime.now().add(const Duration(seconds: 10)),
  );
  await onlineQueue.drain((item) async => sentIds.add(item.id));
  print('Sent after online: $sentIds');
  print('Remaining after online: ${(await onlineQueue.list()).length}');

  // ২. নষ্ট ফাইল (Corrupt JSON) রিকভারি চেক
  await file.writeAsString('{{{broken_json!!!');
  try {
    final recovered = OfflineQueue(store: FileQueueStore(file));
    final items = await recovered.list();
    print('Corrupt file recovered safely. Items: ${items.length}');
  } catch (e) {
    print('Corrupt file CRASHED with: $e');
  }

  await dir.delete(recursive: true);
}
