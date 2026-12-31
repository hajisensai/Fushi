import 'dart:math';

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
    expect(schedKeepIdle(uses), const <Duration>[
      // None at work from 20 to 28 and from 40 to 44.
      Duration(minutes: 10),
      // Not two from 10 to 44.
      Duration(minutes: 42, seconds: 30),
    ]);
  });

  test('a lull of more than an hour is an end; no machine stays longer than '
      'one', () {
    expect(schedKeepIdle(<SchedUse>[_use(0, 1), _use(62, 63)]), <Duration>[
      Duration.zero,
    ]);
    expect(schedKeepIdle(<SchedUse>[_use(0, 1), _use(56, 57)]), <Duration>[
      kSchedKeepMost,
    ]);
  });

  test('batches one right after another are no lull', () {
    expect(schedKeepIdle(<SchedUse>[_use(0, 5), _use(5, 9)]), <Duration>[
      Duration.zero,
    ]);
  });

  test('one pass says of each number of machines what looking at it alone '
      'says (BUG-6969)', () {
    // Minute by minute: how many are at work, and since when not [machine].
    Duration alone(List<SchedUse> uses, int machine) {
      int? since;
      bool was = false;
      int longest = 0;
      for (int m = 0; m <= 400; m++) {
        final bool now =
            uses
                .where(
                  (SchedUse u) =>
                      u.fromUs <= m * _minute && u.toUs > m * _minute,
                )
                .length >=
            machine;
        if (was && !now) since = m;
        if (!was && now && since != null && m - since <= 60) {
          longest = max(longest, m - since);
        }
        was = now;
      }
      return Duration(
        microseconds: min(longest * _minute * 5 ~/ 4, 60 * _minute),
      );
    }

    final Random random = Random(6969);
    for (int round = 0; round < 200; round++) {
      final List<SchedUse> uses = <SchedUse>[
        for (int i = 0; i < 1 + random.nextInt(25); i++)
          () {
            final int from = random.nextInt(300);
            // Some of them over as they began.
            return _use(from, from + random.nextInt(40));
          }(),
      ];
      final List<Duration> keep = schedKeepIdle(uses);
      expect(keep, <Duration>[
        for (int k = 1; k <= keep.length; k++) alone(uses, k),
      ], reason: '$uses');
      expect(alone(uses, keep.length + 1), Duration.zero);
    }
  });

  test('the last to have worked are kept first, and those at work count; '
      'the batches are gone through again only when they are others', () {
    final SchedCloudUses uses = SchedCloudUses();
    for (final (String node, SchedUse use) in <(String, SchedUse)>[
      ('cloud-1', _use(0, 10)),
      ('cloud-2', _use(0, 10)),
      ('cloud-1', _use(40, 50)),
      ('cloud-2', _use(40, 50)),
    ]) {
      uses.add(node, use);
    }
    final Map<String, int> idle = <String, int>{
      'cloud-1': 48 * _minute,
      'cloud-2': 50 * _minute,
      'cloud-3': 49 * _minute,
    };
    Set<String> kept({required int at, int atWork = 0}) =>
        uses.kept(idleSinceUs: idle, atWork: atWork, nowUs: at * _minute);
    expect(kept(at: 75), <String>{'cloud-2', 'cloud-3'});
    expect(kept(at: 75, atWork: 1), <String>{'cloud-2'});
    expect(kept(at: 90), isEmpty);
    expect(uses.scans, 1);
    uses.add('cloud-1', _use(89, 90));
    expect(uses.lastUs('cloud-1', nowUs: 91 * _minute), 90 * _minute);
    expect(kept(at: 91), <String>{'cloud-2'});
    expect(kept(at: 92), <String>{'cloud-2'});
    expect(uses.scans, 2);
    // A day later the first ones are out of it.
    final int day = kSchedKeepWindow.inMinutes;
    expect(kept(at: day + 45), isEmpty);
    expect(uses.scans, 3);
    expect(uses.lastUs('cloud-2', nowUs: (day + 51) * _minute), isNull);
  });
}
