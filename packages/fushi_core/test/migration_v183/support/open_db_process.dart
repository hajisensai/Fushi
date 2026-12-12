// 并发升级用例的开库子进程（`concurrent_upgrade_test.dart` 起两份：主进程与 `:popup`）。
//
// 用法：由 [buildOpenProcessExecutable] 经 `dart build cli` 编成产物后 `<产物> <main|popup>`
// （原生 sqlite3 随产物的 `bundle/lib/`，不依赖共享的 `.dart_tool/native_assets.yaml`）。
// 启动后打一行 [kOpenProcessReady]；此后从 stdin 每收一行库目录就按角色开一次库、打一行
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
