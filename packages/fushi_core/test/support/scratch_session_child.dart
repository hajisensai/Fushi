// scratch_root_test 起的子进程：在 args[0] 这个专属临时根上认领会话、往会话目录里写
// 一个文件，把会话名打到 stdout，然后等 stdin 关掉（父进程叫它退出）才退出。
// args[1] == 'lazy' 时不调 claimScratchSession，只用会话目录（入口之前就用到的情形）。
import 'dart:io';

import 'package:fushi_core/scratch_root.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  debugScratchRootOverride = Directory(args[0]);
  if (args.length < 2 || args[1] != 'lazy') claimScratchSession();
  final Directory own = scratchSessionDirectory();
  File(p.join(own.path, 'work.bin')).writeAsBytesSync(<int>[1, 2, 3]);
  stdout.writeln(scratchSessionName());
  await stdout.flush();
  await stdin.drain<void>();
}
