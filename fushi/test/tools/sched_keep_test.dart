import 'package:test/test.dart';

import '../../tool/sched/sched_keep.dart';

const int _minute = 60 * 1000000;

SchedUse _use(int from, int to) => (fromUs: from * _minute, toUs: to * _minute);

void main() {
  test('a machine is kept a quarter longer than the longest lull after which '
      'so many were at work again', () {
    // Two at first, one of them alone for a while, and both once more.
    final List<SchedUse> uses = <SchedUse>[
      _use(0, 10),
      _use(0, 20),
      _use(28, 40),
      _use(44, 50),
      _use(44, 50),
    ];
    // None at work from 20 to 28 and from 40 to 44.
    expect(schedKeepIdle(uses, machine: 1), const Duration(minutes: 10));
    // Not two from 10 to 44.
    expect(
      schedKeepIdle(uses, machine: 2),
      const Duration(minutes: 42, seconds: 30),
    );
    expect(schedKeepIdle(uses, machine: 3), Duration.zero);
  });

  test('a lull of more than an hour is an end; no machine stays longer than '
      'one', () {
    expect(
      schedKeepIdle(<SchedUse>[_use(0, 1), _use(62, 63)], machine: 1),
      Duration.zero,
    );
    expect(
      schedKeepIdle(<SchedUse>[_use(0, 1), _use(56, 57)], machine: 1),
      kSchedKeepMost,
    );
  });

  test('batches one right after another are no lull', () {
    expect(
      schedKeepIdle(<SchedUse>[_use(0, 5), _use(5, 9)], machine: 1),
      Duration.zero,
    );
  });

  test('the last to have worked are kept first, and those at work count', () {
    final List<SchedUse> uses = <SchedUse>[
      _use(0, 10),
      _use(0, 10),
      _use(40, 50),
      _use(40, 50),
    ];
    final Map<String, int> idle = <String, int>{
      'cloud-1': 48 * _minute,
      'cloud-2': 50 * _minute,
      'cloud-3': 49 * _minute,
    };
    expect(
      schedKept(uses, idleSinceUs: idle, atWork: 0, nowUs: 75 * _minute),
      <String>{'cloud-2', 'cloud-3'},
    );
    expect(
      schedKept(uses, idleSinceUs: idle, atWork: 1, nowUs: 75 * _minute),
      <String>{'cloud-2'},
    );
    expect(
      schedKept(uses, idleSinceUs: idle, atWork: 0, nowUs: 90 * _minute),
      isEmpty,
    );
  });
}
