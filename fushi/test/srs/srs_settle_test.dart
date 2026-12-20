import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/srs/srs_op_ledger.dart';

import 'srs_test_support.dart';

void main() {
  const frame = Duration(milliseconds: 60);

  testWidgets('空闲补帧仍推进完整的最少轮数', (tester) async {
    final start = tester.binding.clock.now();
    await srsSettle(tester);
    expect(tester.binding.clock.now().difference(start), frame * 12);
  });

  testWidgets('补帧期间发起的操作回包后还要连续静默三轮', (tester) async {
    final start = tester.binding.clock.now();
    bool started = false;
    Timer(frame * 4, () {
      final id = SrsOpLedger.begin('settle-test');
      started = true;
      addTearDown(() => SrsOpLedger.cancel(id));
      Timer(frame * 7, () => SrsOpLedger.end(id));
    });
    await srsSettle(tester);
    expect(started, isTrue);
    expect(tester.binding.clock.now().difference(start), frame * 13);
  });

  testWidgets('补帧和静默判定共用原来的总轮数预算', (tester) async {
    for (final cap in [2, 11]) {
      final start = tester.binding.clock.now();
      await expectLater(
        srsSettle(tester, maxRounds: cap),
        throwsA(isA<TestFailure>()),
      );
      expect(tester.binding.clock.now().difference(start), frame * cap);
    }
  });

  testWidgets('最少帧数不足三轮时仍须等足三轮', (tester) async {
    final start = tester.binding.clock.now();
    await srsSettle(tester, minRounds: 1, maxRounds: 3);
    expect(tester.binding.clock.now().difference(start), frame * 3);
  });

  testWidgets('忽略常驻动画也不能忽略没有回包的操作', (tester) async {
    final token = SrsOpLedger.begin('pending-test');
    addTearDown(() => SrsOpLedger.cancel(token));
    await expectLater(
      srsSettle(tester, minRounds: 1, maxRounds: 4, untilFramesIdle: false),
      throwsA(
        isA<TestFailure>().having(
          (e) => e.message,
          'message',
          contains('在途 1'),
        ),
      ),
    );
  });
}
