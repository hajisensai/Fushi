import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fixture_db.dart';
import 'support/reentry_harness.dart';

/// 真实 v182 发版 fixture 上的「中途崩溃可重入」（设计 §7.4）：v183 台阶经过的**每一个**
/// 故障注入点各崩一次，再不带故障重开，整库导出必须与一次跑完逐字节相同。
///
/// 注入点不手写清单：先用记录型注入器跑一遍，经过哪些点（段提交前 / 后、段内检查点）就
/// 在哪些点各崩一次。各项 PR 把 `PendingSegment` 换成实现、或在段里加
/// `ctx.checkpoint(...)` 后，新段 / 新检查点自动进入本用例，不用回来登记。
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v183_reentry_'));
  tearDown(() => deleteTempDir(tmp));

  test('v182 fixture：v183 每个注入点崩溃后重开，结果与一次跑完逐字节相同', () async {
    final Directory probeDir = Directory(p.join(tmp.path, 'probe'))
      ..createSync();
    materializeFixture(ReleaseFixture.v182, probeDir);
    final _RecordingFaults recorder = _RecordingFaults();
    await openWithCurrentCode(
      probeDir,
      hostContext: DatabaseHostContext.forTests(faults: recorder),
    );
    expect(readUserVersion(p.join(probeDir.path, fushiDatabaseFileName)), 183);

    final List<_FaultSite> sites = recorder.sites;
    // 自检：执行器内建的账本段与登记表里每个已实现的单段都经过了提交前 / 后两个点。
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
          contains(_FaultSite(point, id, null)),
          reason: '段 $id 没有经过 ${point.name}',
        );
      }
    }

    await expectCrashReentrant<_FaultSite>(
      fixture: ReleaseFixture.v182,
      workDir: Directory(p.join(tmp.path, 'runs'))..createSync(),
      faultPoints: sites,
      upgrade: (Directory dbDir, _FaultSite? crashAt) => openWithCurrentCode(
        dbDir,
        hostContext: DatabaseHostContext.forTests(
          faults: crashAt == null ? null : _CrashOnce(crashAt),
        ),
      ),
    );
  });
}

/// 一个注入点：位置 + 段 id + 检查点标签（只有 `segmentCheckpoint` 有）。
final class _FaultSite {
  const _FaultSite(this.point, this.stepId, this.label);

  final MigrationFaultPoint point;
  final String stepId;
  final String? label;

  @override
  bool operator ==(Object other) =>
      other is _FaultSite &&
      other.point == point &&
      other.stepId == stepId &&
      other.label == label;

  @override
  int get hashCode => Object.hash(point, stepId, label);

  @override
  String toString() =>
      '${point.name} $stepId${label == null ? '' : ' [$label]'}';
}

/// 只记录经过的注入点（去重、保序），不抛。
final class _RecordingFaults implements MigrationFaultInjector {
  final List<_FaultSite> sites = <_FaultSite>[];

  @override
  void reached(MigrationFaultPoint point, String stepId, {String? label}) {
    final _FaultSite site = _FaultSite(point, stepId, label);
    if (!sites.contains(site)) sites.add(site);
  }
}

/// 第一次经过 [site] 时抛 [InjectedMigrationCrash]。
final class _CrashOnce implements MigrationFaultInjector {
  _CrashOnce(this.site);

  final _FaultSite site;
  bool _fired = false;

  @override
  void reached(MigrationFaultPoint point, String stepId, {String? label}) {
    if (_fired || _FaultSite(point, stepId, label) != site) return;
    _fired = true;
    throw InjectedMigrationCrash(site);
  }
}
