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
Future<HostStepReport> runServerHostSteps(FushiDatabase db) => HostStepRunner(
  db: db,
  side: HostStepSide.server,
  steps: kServerHostSteps,
).run();
