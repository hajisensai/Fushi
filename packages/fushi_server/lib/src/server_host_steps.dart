/// 无头服务端的 v183 宿主文件步骤清单（第 3 批 P0，设计 §2.5）。
///
/// 与 app 共用 `HostStepRunner`；开库成功后、任何服务启动前执行。清单与
/// [V183HostStepId.implemented] 一致（升级门按后者判，见 `pendingV183Segments`）由静态守卫
/// `test/server_host_steps_registry_guard_test.dart` 在 CI 里查。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/server_layout_step.dart';
import 'package:fushi_server/src/server_paths.dart';

/// [paths] 上服务端的步骤实现位（顺序 = [V183HostStepId.on] 的 server 段）。[db] 是刚升好的
/// 库：布局步骤从 v182 留下的下载记录判旧下载落盘根里的种子是不是归外接 qBittorrent；
/// [config] 说明本服务端有没有可能用过外接 qBittorrent（没有就不把悬空租约当 qB 的种子）。
List<HostStep> serverHostSteps(
  ServerPaths paths,
  FushiDatabase db,
  ServerConfig config,
) => <HostStep>[
  ServerLayoutStep(
    paths,
    db,
    externalQbittorrentConfigured: config.mayUseExternalQbittorrent,
  ),
];

/// 跑服务端的宿主文件步骤。
///
/// 服务端没有按步骤重试的消费端（app 的 LNReader 面那样），步骤没完成就不该带着旧布局
/// 起服务：步骤默认的 [HostStepFailurePolicy.abortStartup] 本来就让失败原样抛出；万一
/// 有步骤声明了 [HostStepFailurePolicy.retryByConsumer]，这里也把 [HostStepReport.failed]
/// 的第一条原样抛出、中止启动（下次启动整步重做），不让它在服务端被悄悄隔离掉。
Future<HostStepReport> runServerHostSteps(
  FushiDatabase db,
  ServerPaths paths,
  ServerConfig config,
) async {
  final HostStepReport report = await HostStepRunner(
    db: db,
    side: HostStepSide.server,
    steps: serverHostSteps(paths, db, config),
  ).run();
  if (report.failed.isNotEmpty) {
    final HostStepFailure first = report.failed.first;
    Error.throwWithStackTrace(first.error, first.stackTrace);
  }
  return report;
}
