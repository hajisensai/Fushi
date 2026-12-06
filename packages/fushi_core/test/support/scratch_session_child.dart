// scratch_root_test 起的子进程：在 args[0] 这个专属临时根上认领会话、往会话目录里写
// 一个文件，把会话名打到 stdout，然后按 stdin 的命令行事，stdin 关掉（父进程叫它退出）
// 才退出。
//
// args[1]（认领方式）：
// - 缺省：根 isolate 调 claimScratchSession；
// - `lazy`：不调 claimScratchSession，只用会话目录（入口之前就用到的情形）；
// - `isolate`：认领发生在一个后台 isolate 里，那个 isolate 随即退出；根 isolate 之后才
//   往会话目录里写（解包 / 转码的 Isolate.run 先用到会话的情形）。
//
// stdin 命令（一行一条）：
// - `touch <文件名>`：再取一次会话目录（持有方的正常使用），往里写这个文件，回一行
//   `ok <会话目录>`。
import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/scratch_root.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

Future<void> main(List<String> args) async {
  final String root = args[0];
  final String mode = args.length < 2 ? 'claim' : args[1];
  debugScratchRootOverride = Directory(root);
  switch (mode) {
    case 'claim':
      claimScratchSession();
    case 'isolate':
      await runIsolateWithRoots(() {
        debugScratchRootOverride = Directory(root);
        createScratchTempSync('bg_');
      });
  }
  final Directory own = scratchSessionDirectory();
  File(p.join(own.path, 'work.bin')).writeAsBytesSync(<int>[1, 2, 3]);
  stdout.writeln(scratchSessionName());
  await stdout.flush();
  await for (final String line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.startsWith('touch ')) {
      final Directory dir = scratchSessionDirectory();
      File(
        p.join(dir.path, line.substring('touch '.length)),
      ).writeAsBytesSync(<int>[4, 5, 6]);
      stdout.writeln('ok ${dir.path}');
      await stdout.flush();
    }
  }
}
