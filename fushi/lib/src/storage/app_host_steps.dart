/// app 的 v183 宿主文件步骤清单（第 3 批 P0，设计 §2.5）。
///
/// 主进程开主库（升级）之后、任何媒体服务启动前执行；`:popup` 与复习写入宿主不跑
/// （它们不拥有文件布局）。各步骤由负责的 PR 把 [PendingHostStep] 换成 `FileHostStep`
/// 实现，并把 [V183HostStepId.implemented] 改成 true（升级门按它判，见 `pendingV183Segments`）。
/// 两者一致由静态守卫 `test/storage/app_host_steps_registry_guard_test.dart` 在 CI 里查。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

/// app 的步骤实现位（顺序 = [V183HostStepId.on] 的 app 段）。
const List<HostStep> kAppHostSteps = <HostStep>[
  PendingHostStep(V183HostStepId.d2LayoutApp),
  PendingHostStep(V183HostStepId.m2LnreaderImport),
  PendingHostStep(V183HostStepId.n1LegacyPlansFinal),
];

/// 跑 app 的宿主文件步骤。
Future<HostStepReport> runAppHostSteps(FushiDatabase db) =>
    HostStepRunner(db: db, side: HostStepSide.app, steps: kAppHostSteps).run();
