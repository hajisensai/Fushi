// epub_archive_corrupt_test.dart 起的子进程入口（不是测试文件）：在全新进程里
// 对一本大 EPUB 做被测操作并回报自己的峰值 RSS。
//
// 用法：`dart <本文件> parse <epub 路径> <输出目录>` 或 `dart <本文件> title <epub 路径>`
import 'package:fushi_engine/epub/epub_parser.dart';

import '../support/peak_rss_worker_kit.dart';

Future<void> main(List<String> args) async {
  String? title;
  await measurePeakRss(<Future<void> Function()>[
    () async {
      switch (args[0]) {
        case 'parse':
          EpubParser.parseSyncFromPath(args[1], args[2]);
        case 'title':
          title = EpubParser.readTitleSync(args[1]);
        default:
          throw ArgumentError('unknown mode ${args[0]}');
      }
    },
  ], extra: () => <String, Object?>{'title': title});
}
