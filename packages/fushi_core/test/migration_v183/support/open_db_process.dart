// 并发升级用例的开库子进程（`concurrent_upgrade_test.dart` 起两份：主进程与 `:popup`）。
//
// 用法：`dart run <本文件> <main|popup>`（工作目录是 `packages/fushi_core`，原生 sqlite3
// 经 build hook 交付，与 `tool/db_fixture/dump_release_fixture.dart` 的 runner 同一条路）。
// 编译好后打一行 [kOpenProcessReady]；此后从 stdin 每收一行库目录就按角色开一次库、打一行
// `[kOpenOutcomePrefix]<结果>`；stdin 关闭即退出。一个进程跑完全部轮次，只编译一次；父进程
// 在两方都就绪后才同时下发同一个目录，所以两次开库确实并发。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'concurrent_open.dart';

Future<void> main(List<String> args) async {
  final OpenRole role = OpenRole.values.byName(args.single);
  stdout.writeln(kOpenProcessReady);
  await stdout.flush();
  await for (final String line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.isEmpty) continue;
    final String outcome = await openAndClassify(Directory(line), role);
    stdout.writeln('$kOpenOutcomePrefix$outcome');
    await stdout.flush();
  }
}
