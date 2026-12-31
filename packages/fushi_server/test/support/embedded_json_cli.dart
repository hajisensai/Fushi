/// 测试辅助进程：在同一个进程里跑一条 `--json` 命令，命令还没跑完时别处往 stdout 写一行
/// （`dart test` 的 reporter 就是这样的「别处」）。参数 `owns` 时按进程入口那样独占 stdout。
library;

import 'dart:io';

import 'package:fushi_server/src/cli.dart';

Future<void> main(List<String> args) async {
  // 改道在第一个 await 之前就生效，所以下面那行 print 一定落在命令进行中。
  final Future<int> command = runFushiServerCli(const <String>[
    '-c',
    'no-such-dir/fushi_server.yaml',
    'dict',
    'ls',
    '--json',
  ], ownsStdout: args.contains('owns'));
  // ignore: avoid_print
  print('reporter event');
  exitCode = await command;
}
