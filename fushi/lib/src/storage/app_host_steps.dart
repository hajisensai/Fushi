/// app 的 v183 宿主文件步骤清单（第 3 批 P0，设计 §2.5）。
///
/// 主进程开主库（升级）之后、任何媒体服务启动前执行；`:popup` 与复习写入宿主不跑
/// （它们不拥有文件布局）。各步骤由负责的 PR 把 [PendingHostStep] 换成 `FileHostStep`
/// 实现。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

/// app 的步骤实现位（顺序 = [V183HostStepId.on] 的 app 段）。
const List<HostStep> kAppHostSteps = <HostStep>[
  PendingHostStep(V183HostStepId.d2LayoutApp, owner: 'D2-app'),
  PendingHostStep(V183HostStepId.m2LnreaderImport, owner: 'M2b'),
  PendingHostStep(V183HostStepId.n1LegacyPlansFinal, owner: 'N1'),
];

/// 跑 app 的宿主文件步骤。
Future<HostStepReport> runAppHostSteps(FushiDatabase db) =>
    HostStepRunner(db: db, side: HostStepSide.app, steps: kAppHostSteps).run();
