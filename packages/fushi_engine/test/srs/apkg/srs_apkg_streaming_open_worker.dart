// srs_apkg_streaming_open_test.dart 起的子进程入口（不是测试文件）：在全新进程里
// 流式打开一个带大媒体的 .colpkg，并回报打开后、取小媒体后的峰值 RSS。
//
// 用法：`dart <本文件> <包路径> <工作目录> <小媒体名>`
import 'dart:typed_data';

import 'package:fushi_engine/srs/apkg/srs_anki_package.dart';

import '../../support/peak_rss_worker_kit.dart';

bool _noZstdFile(String inPath, String outPath) => false;

Uint8List? _noZstd(Uint8List data) => null;

Future<void> main(List<String> args) async {
  late SrsAnkiPackage pkg;
  List<int>? small;
  await measurePeakRss(<Future<void> Function()>[
    () async {
      pkg = SrsAnkiPackage.openFile(
        args[0],
        zstd: _noZstd,
        zstdFile: _noZstdFile,
        workDir: args[1],
        extLogs: true,
      );
    },
    () async {
      small = await pkg.mediaBytes(args[2]);
    },
  ], extra: () => <String, Object?>{'small': small});
}
