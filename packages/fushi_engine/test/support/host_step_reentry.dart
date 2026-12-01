// 宿主文件步骤的「中途崩溃可重入」（设计 §7.4「复制后 / 库提交后 / 删源前各杀一次」）：
// 对齐守卫 + 通用判定，app（`fushi/test/storage/app_host_steps_reentry_test.dart`）与服务端
// （`packages/fushi_server/test/server_host_steps_reentry_test.dart`）共用。
//
// 机制与库段的 `crash_reentry_test.dart` 一样是「新步骤自动进用例」，只是宿主步骤要先铺
// 旧版留下的文件，没法全自动：每个宿主把步骤清单里的每个 [FileHostStep] 登记一条
// [HostStepReentryCase]（怎么铺旧文件），[unregisteredFileHostSteps] / [staleHostStepCases]
// 是两个方向的对齐守卫——把 `PendingHostStep` 换成实现却没登记重入用例，守卫就红。
// 每条登记的用例由 [expectHostStepCrashReentrant] 在执行器拥有的三个注入点
// `hostStepAfterPrepare`（复制后）/ `hostStepAfterCommit`（库提交后）/
// `hostStepBeforeSourceDelete`（暂存件转正后、删源前）各崩一次，重跑后库与文件树都必须与
// 一次跑完逐字节相同。
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

import '../../../fushi_core/test/migration_v183/support/fixture_db.dart';
import '../../../fushi_core/test/migration_v183/support/reentry_harness.dart';
import '../../../fushi_core/test/migration_v183/support/v183_faults.dart';

export '../../../fushi_core/test/migration_v183/support/fixture_db.dart'
    show ReleaseFixture;

/// 按数据目录装出宿主的步骤清单（与生产装配同一份；步骤实现要文件路径时从 `dataDir` 拿）。
typedef HostStepAssembly = List<HostStep> Function(Directory dataDir);

/// 一个宿主文件步骤的重入用例。
final class HostStepReentryCase {
  /// 见字段。
  const HostStepReentryCase({
    required this.prepare,
    this.fixture = ReleaseFixture.v182,
  });

  /// 在 fixture 还原后、第一次跑之前往 `dataDir` 里铺旧版留下的文件（`state.json`、
  /// `local_audio_*.db` 等）。
  final void Function(Directory dataDir) prepare;

  /// 起点库（默认上一个正式版 v182，开库时升到当前版本，再跑宿主步骤）。
  final ReleaseFixture fixture;
}

/// [assemble] 出的清单里是 [FileHostStep]、却没在 [registry] 里登记重入用例的步骤。
Set<V183HostStepId> unregisteredFileHostSteps(
  HostStepAssembly assemble,
  Map<V183HostStepId, HostStepReentryCase> registry,
) => <V183HostStepId>{
  for (final HostStep step in assemble(Directory.systemTemp))
    if (step is FileHostStep && !registry.containsKey(step.id)) step.id,
};

/// [registry] 里登记了、清单里却不是 [FileHostStep] 的步骤（登记过期，或先登记了用例却
/// 没换掉 `PendingHostStep`）。
Set<V183HostStepId> staleHostStepCases(
  HostStepAssembly assemble,
  Map<V183HostStepId, HostStepReentryCase> registry,
) {
  final Set<V183HostStepId> implemented = <V183HostStepId>{
    for (final HostStep step in assemble(Directory.systemTemp))
      if (step is FileHostStep) step.id,
  };
  return registry.keys.toSet().difference(implemented);
}

/// 步骤 [id] 在 `hostStepAfterPrepare` / `hostStepAfterCommit` /
/// `hostStepBeforeSourceDelete` 各崩一次，再不带故障重跑，
/// 库的整库导出与 `dataDir` 的文件树（[fileTreeDigest]）都必须与一次跑完逐字节相同；已完成
/// 的步骤再跑一遍（每次启动都会补调收尾）也不得改变任何东西。
///
/// 每一「次启动」= 按目录开库（测试上下文，未实现段放行）+ 跑 [side] 的全部宿主步骤 +
/// 关库，与生产「开库成功后、任何服务启动前执行」一致。
Future<void> expectHostStepCrashReentrant({
  required HostStepSide side,
  required V183HostStepId id,
  required HostStepReentryCase reentryCase,
  required HostStepAssembly assemble,
  required Directory workDir,
}) => expectCrashReentrant<FaultSite>(
  fixture: reentryCase.fixture,
  workDir: workDir,
  faultPoints: <FaultSite>[
    FaultSite(MigrationFaultPoint.hostStepAfterPrepare, id.id),
    FaultSite(MigrationFaultPoint.hostStepAfterCommit, id.id),
    FaultSite(MigrationFaultPoint.hostStepBeforeSourceDelete, id.id),
  ],
  fileTree: fileTreeDigest,
  prepare: reentryCase.prepare,
  upgrade: (Directory dataDir, FaultSite? crashAt) async {
    final FushiDatabase db = FushiDatabase.forTestingDirectory(dataDir.path);
    try {
      await db.customSelect('SELECT 1').get();
      await HostStepRunner(
        db: db,
        side: side,
        steps: assemble(dataDir),
        faults: crashAt == null ? null : CrashOnce(crashAt),
      ).run();
    } finally {
      await db.close();
    }
  },
);
