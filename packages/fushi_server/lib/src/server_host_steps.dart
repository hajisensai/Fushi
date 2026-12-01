/// 无头服务端的 v183 宿主文件步骤清单（第 3 批 P0，设计 §2.5）。
///
/// 与 app 共用 `HostStepRunner`；开库成功后、任何服务启动前执行。各步骤由负责的 PR
/// 把 [PendingHostStep] 换成 `FileHostStep` 实现，并把
/// [V183HostStepId.implemented] 改成 true（升级门按它判，见 `pendingV183Segments`）。
/// 两者一致由静态守卫 `test/server_host_steps_registry_guard_test.dart` 在 CI 里查。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

/// 服务端的步骤实现位（顺序 = [V183HostStepId.on] 的 server 段）。
const List<HostStep> kServerHostSteps = <HostStep>[
  PendingHostStep(V183HostStepId.d2LayoutServer),
];

/// 跑服务端的宿主文件步骤。
///
/// 服务端没有按步骤重试的消费端（app 的 LNReader 面那样），步骤没完成就不该带着旧布局
/// 起服务：步骤默认的 [HostStepFailurePolicy.abortStartup] 本来就让失败原样抛出；万一
/// 有步骤声明了 [HostStepFailurePolicy.retryByConsumer]，这里也把 [HostStepReport.failed]
/// 的第一条原样抛出、中止启动（下次启动整步重做），不让它在服务端被悄悄隔离掉。
Future<HostStepReport> runServerHostSteps(FushiDatabase db) async {
  final HostStepReport report = await HostStepRunner(
    db: db,
    side: HostStepSide.server,
    steps: kServerHostSteps,
  ).run();
  if (report.failed.isNotEmpty) {
    final HostStepFailure first = report.failed.first;
    Error.throwWithStackTrace(first.error, first.stackTrace);
  }
  return report;
}
