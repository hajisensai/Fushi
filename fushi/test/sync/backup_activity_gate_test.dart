import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/auto_backup/backup_activity_gate.dart';

/// 导出锁按持有者放（以前是一个布尔：先跑完的一方会把另一方正持有的锁放掉），恢复流程计数只增减、
/// 结束回调只生效一次。
void main() {
  test('导出锁：别人持有时拿不到；只有持有者的凭据放得掉', () {
    final BackupActivityGate gate = BackupActivityGate();
    final Object? first = gate.tryBeginExport();
    expect(first, isNotNull);
    expect(gate.exportActive, isTrue);
    expect(gate.tryBeginExport(), isNull);

    expect(gate.endExport(Object()), isFalse);
    expect(gate.exportActive, isTrue);

    expect(gate.endExport(first!), isTrue);
    expect(gate.exportActive, isFalse);
    // 旧凭据放第二次不影响后来的持有者。
    final Object? second = gate.tryBeginExport();
    expect(second, isNotNull);
    expect(gate.endExport(first), isFalse);
    expect(gate.exportActive, isTrue);
  });

  test('恢复流程：可叠加，结束回调重复调只减一次', () {
    final BackupActivityGate gate = BackupActivityGate();
    expect(gate.restoreFlowActive, isFalse);
    final void Function() a = gate.beginRestoreFlow();
    final void Function() b = gate.beginRestoreFlow();
    a();
    a();
    expect(gate.restoreFlowActive, isTrue);
    b();
    expect(gate.restoreFlowActive, isFalse);
  });
}
