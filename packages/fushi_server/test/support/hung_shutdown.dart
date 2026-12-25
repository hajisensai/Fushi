/// 测试辅助进程：装上停机时限后停机永远收不完（`hang`：异步等不到；`block`：主 isolate
/// 被同步调用卡住），或者马上收完（`done`）。退出码：时限给 10，正常收完给 3。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/serve_stop_deadline.dart';

Future<void> main(List<String> args) async {
  await armServeStopDeadline(
    kExitSelfUpdated,
    limit: Duration(milliseconds: int.parse(args[1])),
  );
  switch (args[0]) {
    case 'hang':
      // 开着的监听口让进程不会自己结束。
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      await Completer<void>().future;
    case 'block':
      sleep(const Duration(minutes: 10));
  }
  exitCode = 3;
}
