import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

import 'package:fushi/src/media/novel/online/lnreader_legacy_state.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// app 主进程的 v183 宿主文件步骤表（第 3 批设计 §2.5 H1 / H3 / H4）：顺序与
/// [V183HostStepId.on]`(HostStepSide.app)` 一一对应，[HostStepRunner] 构造期校验。
///
/// 每一代主库开库后由 `AppModel` 建一个、先跑一遍（[HostStepRunner.run]），同一个
/// 实例也是各步骤消费端的重试入口（[HostStepRunner.runStep]，如 LNReader 面的
/// 「状态读取失败 → 重试」），不另开导入通道。还没实现的步骤是 [PendingHostStep]，
/// 由负责的 PR 换成 [FileHostStep]。
HostStepRunner buildAppHostStepRunner({
  required FushiDatabase database,
  required String databaseDirectory,
}) => HostStepRunner(
  db: database,
  side: HostStepSide.app,
  steps: <HostStep>[
    const PendingHostStep(V183HostStepId.d2LayoutApp, owner: 'D2-app'),
    LnReaderLegacyImportStep(
      root: Directory(AppStorageArea.lnreader.pathUnder(databaseDirectory)),
    ),
    const PendingHostStep(V183HostStepId.n1LegacyPlansFinal, owner: 'N1'),
  ],
);
