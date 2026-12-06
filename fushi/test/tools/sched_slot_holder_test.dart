// The scheduler's transition layer (sched_daemon.dart _scanForeign) reads
// the slot files older checkouts' heavy.dart still write
// (<state>/slot-N.json): SchedSlotHolder.

import 'package:test/test.dart';

import '../../tool/sched/sched_daemon.dart';
import '../../tool/test_flow/heavy_budget.dart';

void main() {
  test('a holder without a recorded ceiling books the largest one', () {
    final SchedSlotHolder? old = SchedSlotHolder.fromJson(0, <String, Object>{
      'pid': 7,
      'startedAt': 1,
      'label': 'old',
      'cwd': '',
    });
    expect(old?.capMb, isNull);
    expect(old?.bookedMb, kUnknownHolderCapMb);
    for (final HeavyKind k in HeavyKind.values) {
      expect(heavyNeedFor(k).capMb, lessThanOrEqualTo(kUnknownHolderCapMb));
    }
  });

  test('SchedSlotHolder JSON round-trips and rejects junk', () {
    const SchedSlotHolder h = SchedSlotHolder(
      slot: 2,
      pid: 42,
      startedAtMs: 7,
      label: 'flutter test',
      cwd: 'D:/x',
    );
    final SchedSlotHolder? back = SchedSlotHolder.fromJson(2, h.toJson());
    expect(back?.pid, 42);
    expect(
      SchedSlotHolder.fromJson(
        2,
        const SchedSlotHolder(
          slot: 2,
          pid: 42,
          startedAtMs: 7,
          label: 'flutter test',
          cwd: 'D:/x',
          capMb: 12288,
        ).toJson(),
      )?.bookedMb,
      12288,
    );
    // A holder written by an older checkout still carries needMb; it is read
    // as usual (the field is simply ignored now).
    expect(
      SchedSlotHolder.fromJson(1, <String, Object>{
        'pid': 7,
        'needMb': 3072,
        'startedAt': 1,
        'label': 'old',
        'cwd': '',
      })?.label,
      'old',
    );
    expect(back?.label, 'flutter test');
    expect(SchedSlotHolder.fromJson(0, ''), isNull);
    expect(SchedSlotHolder.fromJson(0, <String, Object>{'pid': 'x'}), isNull);
  });
}
