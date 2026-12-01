/// app 的 v183 宿主文件步骤清单（第 3 批 P0，设计 §2.5）。
///
/// 主进程开主库（升级）之后、任何媒体服务启动前执行；`:popup` 与复习写入宿主不跑
/// （它们不拥有文件布局）。各步骤由负责的 PR 把 [PendingHostStep] 换成 `FileHostStep`
/// 实现，并把 [V183HostStepId.implemented] 改成 true（升级门按它判，见 `pendingV183Segments`）。
/// 两者一致由静态守卫 `test/storage/app_host_steps_registry_guard_test.dart` 在 CI 里查。
///
/// 每一代主库开库后 `AppModel` 用 [buildAppHostStepRunner] 建**一个**执行器、先跑一遍
/// （[HostStepRunner.run]，失败按各步骤声明的 [HostStepFailurePolicy] 处理）；同一个实例
/// 也是各步骤消费端的重试入口（[HostStepRunner.runStep]，如 LNReader 面的「状态读取失败
/// → 重试」）——不另开导入通道，同一步骤的并发调用由执行器合并。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

import 'package:fushi/src/media/novel/online/lnreader_legacy_state.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// app 的步骤实现位（顺序 = [V183HostStepId.on] 的 app 段，执行器构造期校验）。
/// [databaseDirectory] 是数据根（各 `AppStorageArea` 由它派生）。
List<HostStep> appHostSteps({required String databaseDirectory}) => <HostStep>[
  const PendingHostStep(V183HostStepId.d2LayoutApp),
  LnReaderLegacyImportStep(
    root: Directory(AppStorageArea.lnreader.pathUnder(databaseDirectory)),
  ),
  const PendingHostStep(V183HostStepId.n1LegacyPlansFinal),
];

/// 本代主库的 app 宿主步骤执行器（见库文档）。
HostStepRunner buildAppHostStepRunner({
  required FushiDatabase database,
  required String databaseDirectory,
}) => HostStepRunner(
  db: database,
  side: HostStepSide.app,
  steps: appHostSteps(databaseDirectory: databaseDirectory),
);
