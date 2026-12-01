import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fixture_db.dart';
import 'support/reentry_harness.dart';
import 'support/v183_faults.dart';
import 'support/v183_snapshot.dart';

/// 真实 v182 发版 fixture 上的「中途崩溃可重入」（设计 §7.4）：v183 台阶经过的**每一个**
/// 故障注入点各崩一次，再不带故障重开，整库导出必须与一次跑完逐字节相同。
///
/// 走生产口径的升级前快照（`snapshotBeforeV183: true`，生产构造器恒为 true）：
/// - 注入点不手写清单：先用记录型注入器跑一遍，经过哪些点（快照写入前、段提交前 / 后、段内
///   检查点）就在哪些点各崩一次。各项 PR 把 `PendingSegment` 换成实现、或在段里加
///   `ctx.checkpoint(...)` 后，新段 / 新检查点自动进入本用例，不用回来登记；
/// - 设计 §2.4 的不变量：上次升级中途崩溃时快照已经在了，重开**不得重做**——它是 182 形态
///   唯一可信的副本，重做就会把迁移了一半的库 VACUUM 成快照。所以每次（基线、重开、每个
///   注入点崩溃再重开之后）都断言 `fushi.db.pre-v183` 与 v182 fixture 原样逐字节相同、
///   没有暂存件残留，并把快照导出纳入与基线的比较。
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v183_reentry_'));
  tearDown(() => deleteTempDir(tmp));

  test('v182 fixture：v183 每个注入点崩溃后重开，结果与一次跑完逐字节相同', () async {
    final String pristine = pristineFixtureDump(ReleaseFixture.v182);

    final Directory probeDir = Directory(p.join(tmp.path, 'probe'))
      ..createSync();
    materializeFixture(ReleaseFixture.v182, probeDir);
    final RecordingFaults recorder = RecordingFaults();
    await openWithCurrentCode(
      probeDir,
      hostContext: DatabaseHostContext.forTests(
        snapshotBeforeV183: true,
        faults: recorder,
      ),
    );
    expect(
      readUserVersion(p.join(probeDir.path, fushiDatabaseFileName)),
      kFushiDbSchemaVersion,
    );

    final List<FaultSite> sites = recorder.sites;
    // 自检：快照写入前一个点；执行器内建的账本段与登记表里每个已实现的单段都经过了
    // 提交前 / 后两个点。
    expect(
      sites,
      contains(
        const FaultSite(
          MigrationFaultPoint.beforeSnapshotWrite,
          kV183SnapshotStepId,
        ),
      ),
      reason: '生产口径的升级没有经过快照写入前的注入点',
    );
    for (final String id in <String>[
      kV183LedgerSegmentId,
      for (final V183Step step in kV183Steps)
        if (step is DbSegment) step.id,
    ]) {
      for (final MigrationFaultPoint point in <MigrationFaultPoint>[
        MigrationFaultPoint.beforeSegmentCommit,
        MigrationFaultPoint.afterSegmentCommit,
      ]) {
        expect(
          sites,
          contains(FaultSite(point, id)),
          reason: '段 $id 没有经过 ${point.name}',
        );
      }
    }

    await expectCrashReentrant<FaultSite>(
      fixture: ReleaseFixture.v182,
      workDir: Directory(p.join(tmp.path, 'runs'))..createSync(),
      faultPoints: sites,
      upgrade: (Directory dbDir, FaultSite? crashAt) => openWithCurrentCode(
        dbDir,
        hostContext: DatabaseHostContext.forTests(
          snapshotBeforeV183: true,
          faults: crashAt == null ? null : CrashOnce(crashAt),
        ),
      ),
      extraState: <String, String Function(Directory dbDir)>{
        'pre-v183 snapshot': (Directory dbDir) => expectPristinePreV183Snapshot(
          dbDir,
          pristine,
          context: '${p.basename(dbDir.path)}：',
        ),
      },
    );
  });
}
