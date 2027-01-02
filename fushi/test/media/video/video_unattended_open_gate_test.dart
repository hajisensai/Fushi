import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_unattended_open_gate.dart';

void main() {
  test('用户自己打开的页从不拦', () {
    final VideoUnattendedOpenGate gate = VideoUnattendedOpenGate(
      unattended: false,
    );
    expect(gate.pending, isFalse);
    expect(gate.observe(1000), isFalse);
  });

  test('打开、跳到某句、跳回去都不算观看', () {
    final VideoUnattendedOpenGate gate = VideoUnattendedOpenGate(
      unattended: true,
    );
    for (final int pos in <int>[0, 1001, 600000, 600800, 0, 900000, 89881]) {
      expect(gate.observe(pos), isFalse);
    }
    expect(gate.pending, isTrue);
  });

  test('连续播满一分钟转正，只报一次', () {
    final VideoUnattendedOpenGate gate = VideoUnattendedOpenGate(
      unattended: true,
    );
    final List<int> claimedAt = <int>[
      for (int s = 0; s <= 120; s++)
        if (gate.observe(s * 1000)) s,
    ];
    expect(claimedAt, <int>[60]);
    expect(gate.pending, isFalse);
  });

  test('暂停期间重复的位置不累计，倍速播放照常累计', () {
    final VideoUnattendedOpenGate gate = VideoUnattendedOpenGate(
      unattended: true,
    );
    for (int i = 0; i < 100; i++) {
      gate.observe(5000);
    }
    expect(gate.pending, isTrue);
    for (int s = 0; s <= 20; s++) {
      gate.observe(5000 + s * 3000);
    }
    expect(gate.pending, isFalse);
  });
}
