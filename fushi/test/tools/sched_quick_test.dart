// The small jobs of somebody writing code (tool/sched/sched_quick.dart): what
// is one, and how much of the slots' time they may take from the merge gate.
import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_quick.dart';

const int _min = Duration.microsecondsPerMinute;

void main() {
  test('a few minutes of a checkout in ten are quick: neither many small jobs '
      'nor one big one in pieces get more', () {
    final SchedQuickSources s = SchedQuickSources();
    bool quick(String from, int minutes, {required int at}) =>
        s.take(from, minutes * 60000, nowUs: at * _min) != null;
    expect(quick('a', 6, at: 0), isFalse, reason: 'big');
    expect(quick('a', 3, at: 0), isTrue, reason: 'the big one took nothing');
    expect(quick('a', 3, at: 1), isFalse);
    expect(quick('a', 2, at: 1), isTrue);
    expect(quick('a', 1, at: 9), isFalse);
    expect(quick('b', 5, at: 9), isTrue, reason: 'another checkout');
    expect(quick('a', 3, at: 10), isTrue, reason: 'the first is long ago');
    expect(quick('a', 1, at: 10), isFalse);
  });

  test('what a job took counts, not what it was estimated at', () {
    final SchedQuickSources s = SchedQuickSources();
    final SchedQuickClaim c = s.take('a', 5 * 60000, nowUs: 0)!;
    expect(s.take('a', 60000, nowUs: 1), isNull);
    c.ms = 30000;
    expect(s.take('a', 4 * 60000, nowUs: 2), isNotNull);
  });

  test('only tests and analyze', () {
    expect(SchedJobKind.values.where(schedKindQuick), <SchedJobKind>[
      SchedJobKind.test,
      SchedJobKind.analyze,
    ]);
  });

  test('ahead of the gate: a tenth of the last ten minutes of the slots', () {
    int left(List<(int, int)> ahead, {int slots = 3}) => schedQuickLeftMs(
      <({int startUs, int endUs})>[
        for (final (int from, int to) in ahead)
          (startUs: from * _min, endUs: to * _min),
      ],
      slots: slots,
      nowUs: 100 * _min,
    );
    expect(left(const <(int, int)>[]), 3 * 60000);
    expect(left(const <(int, int)>[], slots: 20), 20 * 60000);
    // Over long ago; partly in the window; to run for one minute more.
    expect(left(const <(int, int)>[(80, 90)]), 3 * 60000);
    expect(left(const <(int, int)>[(85, 91), (99, 101)]), 0);
    expect(left(const <(int, int)>[(85, 91), (99, 100)]), 60000);
  });
}
