# Data Efficiency SDK

ডেভেলপার ও সফটওয়্যার টিমের জন্য একটি Dart SDK-এর প্রথম সংস্করণ। নির্বাচিত ছবি ও JSON ছোট করা, একই ডাটা পুনরায় লোড কমানো এবং অফলাইন কাজের সিঙ্ক পরিচালনায় এটি ব্যবহার করা যায়।

## কী আছে

- JPEG ও PNG অপটিমাইজেশন। PNG-এর স্বচ্ছতা রাখা হয়। ছোট ফল না পেলে বা ছবি পড়া না গেলে মূল ফাইল ফেরত দেয়।
- JSON-এর জন্য lossless gzip বা সাধারণ UTF-8 payload।
- মেমোরিতে TTL cache, সীমিত সংখ্যক এন্ট্রি এবং একই সময়ের একই অনুরোধ একবার লোড করার ব্যবস্থা।
- `dart:io` পরিবেশে ফাইলভিত্তিক byte cache ও অফলাইন কিউ।
- কিউতে পুনরায় চেষ্টা, ক্রমবর্ধমান অপেক্ষা এবং ব্যর্থ কাজ আবার চালানোর ব্যবস্থা।
- সংযোগের অবস্থা অনুযায়ী ছবির সেটিংস এবং স্থানীয় মেট্রিক।

## চালানো

Dart SDK দিয়ে প্রজেক্ট ফোল্ডারে চালান।

```sh
dart pub get
dart analyze
dart test
dart run example/main.dart
```

অন্য Dart বা Flutter প্রজেক্টে স্থানীয় path dependency হিসেবে এই ফোল্ডার যুক্ত করা যায়।

```yaml
dependencies:
  data_efficiency_sdk:
    path: /path/to/data_efficiency_sdk
```

## ব্যবহার

```dart
import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';

final metrics = EfficiencyMetrics();
final cache = TtlCache<String, String>(metrics: metrics);

Future<String> getCatalog(Future<String> Function() fetch) =>
    cache.getOrLoad('catalog:public:v1', fetch);
```

ক্যাশের key-তে অ্যাকাউন্ট, ভাষা, সংস্করণসহ ফল বদলে দেয় এমন সব তথ্য রাখুন। লগআউট হলে সংশ্লিষ্ট ক্যাশ মুছুন।

```dart
final result = ImageOptimizer(maxWidth: 1280, maxHeight: 1280)
    .optimize(imageBytes);
// result.bytes এবং result.mimeType ব্যবহার করুন।
```

ছবি প্রসেসিংয়ের `optimize` synchronous। Flutter UI thread-এ বড় ছবি সরাসরি প্রসেস করলে UI আটকে যেতে পারে। Native প্ল্যাটফর্মে নিচের helper ব্যবহার করা যায়। JSON gzip পাঠানোর আগে গ্রহণকারী সার্ভারকে সেই encoding সমর্থন করতে হবে। SDK নিজে HTTP অনুরোধ পাঠায় না।

Native Dart/Flutter-এ আলাদা isolate-এর উদাহরণ

```dart
import 'dart:isolate';
import 'dart:typed_data';
import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';

Future<MediaResult> optimizeInWorker(Uint8List bytes) =>
    Isolate.run(() => ImageOptimizer().optimize(bytes));
```

প্যাকেজে সরাসরি helper-ও আছে

```dart
final result = await optimizeImageInWorker(
  imageBytes,
  maxWidth: 1280,
  maxHeight: 1280,
  mimeType: 'image/jpeg',
);
// result.bytes এবং result.mimeType ব্যবহার করুন।
```

Worker-এর metrics মূল isolate-এর metrics থেকে আলাদা। Helper native Dart/Flutter-এ isolate চালায়। Web-এ এটি `UnsupportedError` দেয়। Flutter Web-এ `compute` একই event loop-এ চলতে পারে। সেখানে সত্যিকারের parallel কাজের জন্য Web Worker আলাদাভাবে যুক্ত করতে হবে।

```dart
import 'dart:io';
import 'package:data_efficiency_sdk/data_efficiency_sdk.dart';
import 'package:data_efficiency_sdk/data_efficiency_io.dart';

final queue = OfflineQueue(store: FileQueueStore(File('app-data/queue.json')));
await queue.enqueue(id: 'draft-unique-id', type: 'draft', payload: {'text': 'Hello'});
await queue.drain((item) async {
  // এখানে অ্যাপের নিজস্ব সার্ভারে পাঠান। ব্যর্থ হলে exception দিন।
});
```

হোস্ট অ্যাপ নেট ফিরে এলে এবং পরবর্তী retry সময়ে `drain` চালাবে। একই কাজ আবার পৌঁছাতে পারে, বিশেষ করে পাঠানোর পর অ্যাপ বন্ধ হয়ে গেলে। সার্ভারে একই ID-র পুনরাবৃত্তি সামলাতে হবে। পেমেন্ট বা স্টক নিশ্চিত করার সিদ্ধান্ত সার্ভারের। `list` দিয়ে অবস্থা এবং `retryFailed` দিয়ে ব্যর্থ কাজ পুনরায় চালানোর সুযোগ আছে।

`drain`-এ ঐচ্ছিক `isRetryable` দিয়ে স্থায়ী ব্যর্থতা চিহ্নিত করা যায়। একই instance-এ queued ID পুনরায় যোগ করলে `false` আসে। সফলভাবে পাঠানো ID পরে আবার যোগ করা যায়। দীর্ঘমেয়াদি deduplication হোস্ট সার্ভারের দায়িত্ব।

`await queue.list()` থেকে প্রতিটি `QueueItem`-এর `lastError`, `attempts`, `failed` ও `nextRetryAt` দেখা যায়। নতুন বা চূড়ান্তভাবে ব্যর্থ আইটেমের `nextRetryAt` null। পুরোনো ফাইলেও নতুন ক্ষেত্র ছাড়া পড়া যায়। Error text-এ অ্যাপের তথ্য থাকতে পারে, তাই লগ বা রিপোর্টে পাঠানোর আগে হোস্ট অ্যাপ তা পর্যালোচনা করবে।

`example/http_interceptor.dart`-এ native HTTP wrapper-এর উদাহরণ আছে। GET-এ gzip চাওয়া হয়, সার্ভারের encoding অনুযায়ী JSON পড়া হয়। POST-এ `supportsGzipRequests: true` দিলে সার্ভার সমর্থন করলে gzip body পাঠানো যায়। সফল POST-এর পর দেওয়া URI-গুলোর ক্যাশ invalidation হয়। `scope`-এ অ্যাকাউন্টসহ ফল বদলে দেয় এমন তথ্য দিন।

ফাইল স্টোর একই ডিরেক্টরিতে temporary file লিখে rename করে এবং আগের snapshot `.bak`-এ রাখে। নষ্ট ফাইলের কপি `.corrupt-…` নামে রাখা হয়। বৈধ backup থাকলে সেটি ফিরিয়ে আনা হয়। এতে আগের কিছু কাজ আবার দেখা দিতে পারে। ক্যাশে backup না থাকলে খালি ক্যাশ দিয়ে শুরু হয়। কিউয়ে বৈধ backup না থাকলে exception আসে। ফাইল পরীক্ষা করে প্রয়োজন হলে `FileQueueStore.resetCorruptFile()` দিয়ে স্পষ্টভাবে খালি করতে হয়। এতে অপেক্ষমাণ কাজ হারাতে পারে। Rename-এর নিশ্চয়তা ফাইলসিস্টেমের ওপর নির্ভর করে।

## সীমা ও পরবর্তী কাজ

মূল লাইব্রেরিতে `dart:io` নেই। ফাইল স্টোর কেবল IO পরিবেশের জন্য। Web-এ স্থায়ী স্টোরেজের জন্য `QueueStore`-এর আলাদা implementation লাগবে। ফাইল স্টোর ও ফাইল ক্যাশ ছোট পাইলটের জন্য, একসঙ্গে একটিমাত্র instance/process ব্যবহার করুন। বড় ডাটার জন্য database-backed store উপযুক্ত। ক্যাশে কী রাখা হবে ও কত দিন রাখা হবে তা হোস্ট অ্যাপ নির্ধারণ করবে।

এটি single-process pilot-এর জন্য। একাধিক process বা store instance একই ফাইল একসঙ্গে ব্যবহার করা সমর্থিত নয়। ডেস্কটপ ও মোবাইলের প্ল্যাটফর্মভিত্তিক পরীক্ষা, Web স্টোর, অডিও/ভিডিও, পূর্ণ সার্ভার ইন্টিগ্রেশন, ড্যাশবোর্ড ও বাস্তব নেটওয়ার্ক বেঞ্চমার্ক বাকি।

ছবিতে আনুমানিক ২৭–৪০% সাশ্রয় একটি পরীক্ষার লক্ষ্য হিসেবে ধরুন। পাঁচটি 1280×720 JPG নমুনায় ২৮.২–২৯.৮% কমেছে। ছবির মান ও উৎসভেদে ফল বদলাবে। `tool/bench_json.dart`-এর পুনরাবৃত্তিমূলক ৫০০ আইটেমের JSON-এ ৯৩.৯% কমেছিল। অন্য JSON-এ এত সাশ্রয় নাও হতে পারে। এগুলো নির্দিষ্ট নমুনার ফল, নিশ্চয়তা নেই।

এই পাবলিক কোর MIT লাইসেন্সে প্রকাশযোগ্য। শর্তের জন্য `LICENSE` দেখুন। ভবিষ্যতের আলাদা proprietary Pro সেবা বা কোডের লাইসেন্স আলাদাভাবে নির্ধারণ করা যাবে। প্রকাশের আগে copyright attribution, প্যাকেজের নাম ও প্রকাশনার সেটিংস যাচাই করুন। বর্তমানে `publish_to: none` দেওয়া আছে।
