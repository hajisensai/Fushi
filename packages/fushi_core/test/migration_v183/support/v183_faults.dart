// v183 迁移与宿主文件步骤的故障注入夹具（P0 的 `MigrationFaultInjector`）：记录型注入器
// 自动收集经过的注入点，「第一次经过就崩」的注入器在指定点抛 [InjectedMigrationCrash]。
// 库段的崩溃重入用例（`crash_reentry_test.dart`）与宿主文件步骤的重入用例共用。
import 'package:fushi_core/fushi_core.dart'
    show MigrationFaultInjector, MigrationFaultPoint;

import 'reentry_harness.dart';

/// 一个注入点：位置 + 段 / 步骤 id + 检查点标签（只有 `segmentCheckpoint` 有）。
final class FaultSite {
  /// 见字段。
  const FaultSite(this.point, this.stepId, [this.label]);

  /// 位置。
  final MigrationFaultPoint point;

  /// 段 / 步骤 id。
  final String stepId;

  /// 检查点标签。
  final String? label;

  @override
  bool operator ==(Object other) =>
      other is FaultSite &&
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
final class RecordingFaults implements MigrationFaultInjector {
  /// 经过的注入点。
  final List<FaultSite> sites = <FaultSite>[];

  @override
  void reached(MigrationFaultPoint point, String stepId, {String? label}) {
    final FaultSite site = FaultSite(point, stepId, label);
    if (!sites.contains(site)) sites.add(site);
  }
}

/// 第一次经过 [site] 时抛 [InjectedMigrationCrash]。
final class CrashOnce implements MigrationFaultInjector {
  /// 见字段。
  CrashOnce(this.site);

  /// 在哪崩。
  final FaultSite site;
  bool _fired = false;

  @override
  void reached(MigrationFaultPoint point, String stepId, {String? label}) {
    if (_fired || FaultSite(point, stepId, label) != site) return;
    _fired = true;
    throw InjectedMigrationCrash(site);
  }
}
