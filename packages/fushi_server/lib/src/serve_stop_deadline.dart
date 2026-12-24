/// `serve` 停机的总时限。
///
/// 停机要逐个等：隧道、下载管线、词典补写、库里的后台工作、关库。任何一环卡住（对端不
/// 应答、原生调用不返回）整个进程就退不出去——远程更新装完后尤其糟：没有人会来强杀，
/// 服务管理器一直等不到旧进程退出，新版起不来。
library;

import 'dart:io';
import 'dart:isolate';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_core/fushi_core.dart' show spawnOwnedIsolate;
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';

/// 比 systemd 默认的 `TimeoutStopSec=90s` 短：自己退出能带上约定的退出码。
const Duration kServeStopDeadline = Duration(seconds: 60);

/// **只给测试用**的环境变量：把总时限改成这么多毫秒，不用真等一分钟。生效时启动打一条警告（`cli.dart`）。
const String kServeStopDeadlineOverrideEnv = 'FUSHI_SERVER_STOP_DEADLINE_MS';

/// [kServeStopDeadlineOverrideEnv] 的值；没设 / 不是整数为 null。
Duration? serveStopDeadlineOverride() {
  final int? ms = int.tryParse(
    Platform.environment[kServeStopDeadlineOverrideEnv] ?? '',
  );
  return ms == null ? null : Duration(milliseconds: ms);
}

/// 从现在起最多再等 [limit]（缺省 [kServeStopDeadline]），到时整个进程以 [exitCode] 退出。先正常收完就什么都不发生。
///
/// 计时放在独立 isolate：主 isolate 被同步原生调用卡住时照样到点，主 isolate 跑完时它也
/// 不拖着进程。到点强退等同于被服务管理器杀掉：库是 WAL，下次启动照常恢复。
Future<void> armServeStopDeadline(ExitCode exitCode, {Duration? limit}) async {
  limit ??= serveStopDeadlineOverride() ?? kServeStopDeadline;
  // 等到计时真的开始才返回：之后主 isolate 可能马上被同步调用卡住。
  final ReceivePort armed = ReceivePort();
  await spawnOwnedIsolate(_exitAtDeadline, (
    armed: armed.sendPort,
    limit: limit,
    exitCode: exitCode,
    notice: tr(
      '停机超过 ${limit.inSeconds} 秒仍没收完，强制退出。',
      'Shutdown did not finish within ${limit.inSeconds}s; forcing exit.',
    ),
  ), onExit: armed.sendPort);
  await armed.first;
}

Future<void> _exitAtDeadline(
  ({SendPort armed, Duration limit, ExitCode exitCode, String notice}) arm,
) async {
  final Future<void> deadline = Future<void>.delayed(arm.limit);
  IsolateSoleReply.sendValue(arm.armed, null);
  await deadline;
  stderr.writeln(arm.notice);
  exit(arm.exitCode);
}
