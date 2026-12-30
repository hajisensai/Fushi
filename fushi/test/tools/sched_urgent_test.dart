// tests-for-changes: fushi/tool/**
// tests-for-changes: tool/**
//
// Urgent work (sched_model.dart SchedPriority.urgent): where it goes, what
// keeps it from starving everybody else (tool/sched/sched_urgent.dart), and
// which runs are urgent (tool/test_flow/heavy_urgent.dart).

import 'dart:io';
import 'dart:math' as math;

import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_share.dart';
import '../../tool/sched/sched_urgent.dart';
import '../../tool/test_flow/dist_plan.dart' show DistPlatform;
import '../../tool/test_flow/heavy_budget.dart'
    show kLightSlotBase, kNativeSlotBase;
import '../../tool/test_flow/heavy_urgent.dart';

const int _min = 60 * 1000000;
const int _now = 1000 * _min;
const SchedPriority _urgent = SchedPriority.urgent;
const SchedPriority _gate = SchedPriority.gate;
const SchedPriority _normal = SchedPriority.normal;

SchedNode _local({
  int slots = 1,
  int lightSlots = 0,
  int? memBudgetMb,
  int foreignSlots = 0,
  int foreignBookedMb = 0,
}) => SchedNode(
  name: kSchedLocalNode,
  platform: DistPlatform.linux,
  capabilities: const <String>{},
  slots: slots,
  lightSlots: lightSlots,
  memBudgetMb: memBudgetMb,
  foreignSlots: foreignSlots,
  foreignBookedMb: foreignBookedMb,
  speed: 1,
);

SchedNode _remote(String name, {bool cloud = false, bool healthy = true}) =>
    SchedNode(
      name: name,
      platform: DistPlatform.linux,
      capabilities: const <String>{},
      slots: 1,
      speed: 1,
      flutterVersion: '3.50.0',
      healthy: healthy,
      cloud: cloud,
    );

SchedJob _job(
  String id, {
  SchedPriority priority = _normal,
  bool quick = false,
  bool light = false,
  bool remote = false,
  bool cloudOk = false,
  int minutes = 1,
  int units = 1,
  int memMb = 1000,
  int submittedUs = _now,
  SchedJobKind kind = SchedJobKind.build,
}) => SchedJob(
  id: id,
  session: id,
  kind: kind,
  submittedUs: submittedUs,
  pending: <SchedUnit>[
    for (int i = 0; i < units; i++)
      SchedUnit(id: i, path: '$id-$i', weightMs: minutes * 60000),
  ],
  remoteAllowed: remote,
  cloudOk: cloudOk,
  flutterVersion: '3.50.0',
  memMb: memMb,
  capMb: 12288,
  light: light,
  priority: priority,
  quick: quick,
);

SchedRunning _run(int minutes, {int slot = 0, int memMb = 1000}) =>
    SchedRunning(
      task: 'r$slot',
      job: 'R$slot',
      node: kSchedLocalNode,
      slot: slot,
      units: const <int>[99],
      memMb: memMb,
      startedUs: _now,
      estMs: minutes * 60000,
    );

SchedWorld _world(
  List<SchedJob> jobs, {
  List<SchedNode>? nodes,
  List<SchedRunning> running = const <SchedRunning>[],
}) => SchedWorld(
  nowUs: _now,
  nodes: nodes ?? <SchedNode>[_local()],
  jobs: jobs,
  running: running,
);

/// What urgent work owes when it had [minutes] of each place ahead of others.
SchedShare _owing(int minutes) => kSchedUrgentNone
    .at(
      _now - minutes * _min,
      runs: <SchedShareRun>[
        for (final String place in _places)
          (
            task: 'before $place',
            place: place,
            first: true,
            yields: true,
            endUs: _now,
            keeps: <String>{place},
          ),
      ],
      wanted: _places,
    )
    .at(_now, runs: const <SchedShareRun>[], wanted: _places);
const Set<String> _places = <String>{
  kSchedLocalNode,
  '$kSchedLocalNode$kSchedLightPlace',
  'cloud-1',
};

/// It may go first, or (it owes an hour) not.
SchedWorldExtras _share({bool left = true, int quickMs = 600000}) =>
    SchedWorldExtras(
      quickLeftHereMs: quickMs,
      quickLeftElsewhereMs: quickMs,
      urgent: _owing(left ? 0 : 60),
    );

/// The jobs in the order they get this machine's one slot.
List<String> _line(List<SchedJob> jobs, SchedWorldExtras extras) {
  final List<SchedJob> left = <SchedJob>[...jobs];
  final List<String> out = <String>[];
  while (left.isNotEmpty) {
    final SchedPlacement p = schedPlace(_world(left), extras: extras).single;
    out.add(p.job);
    left.removeWhere((SchedJob j) => j.id == p.job);
  }
  return out;
}

/// What a simulation gave: minutes, by place of those while somebody besides
/// urgent work waited there.
typedef _Sim = ({
  double urgentMin,
  double othersMin,
  double waitMin,
  Map<String, ({double urgent, double others})> places,
});

/// Runs [hours] of endless urgent batches of [minutes] and, for each of [who],
/// of [others] through [schedPlace], [waiting] of each class waiting at any
/// time, keeping the account as the daemon does. What runs takes [took] times
/// what is expected. [local], or [remotes] machines of one slot of which the
/// first [capable] can run it. The longest wait is of the first of [who].
///
/// Without [urgent]: what the others have by themselves. [light]: the urgent batches are analyzes, which have the light lanes.
/// After every batch elsewhere another scheduler has the machine for
/// [busyMinutes], and in every [downMinutes].every it answers for no more than
/// [downMinutes].up.
_Sim _simulate({
  SchedNode? local,
  int remotes = 0,
  int capable = 0,
  bool urgentAnywhere = false,
  int memMb = 1000,
  int othersMemMb = 1000,
  int nativeMb = 0,
  required int minutes,
  int others = 5,
  required List<SchedPriority> who,
  int waiting = 1,
  double took = 1,
  bool urgent = true,
  bool light = false,
  int busyMinutes = 0,
  ({int up, int every})? downMinutes,
  required int hours,
}) {
  int now = _now;
  final Map<String, int> busyUntil = <String, int>{};
  bool isUp(int at) =>
      downMinutes == null ||
      (at - _now) ~/ _min % downMinutes.every < downMinutes.up;
  List<SchedNode> nodesNow() => <SchedNode>[
    ?local,
    for (int i = 0; i < remotes; i++)
      SchedNode(
        name: 'r$i',
        platform: DistPlatform.linux,
        capabilities: <String>{if (i < capable) 'ffmpeg'},
        slots: 1,
        speed: 1,
        flutterVersion: '3.50.0',
        healthy: isUp(now),
        busySlots: <int>{if ((busyUntil['r$i'] ?? 0) > now) 0},
      ),
  ];
  final int slots = nodesNow().fold<int>(
    0,
    (int n, SchedNode m) => n + m.slots,
  );
  final Map<String, SchedJob> jobs = <String, SchedJob>{};
  final Map<String, ({SchedRunning run, SchedPriority of, int endUs})> running =
      <String, ({SchedRunning run, SchedPriority of, int endUs})>{};
  SchedShare owed = kSchedUrgentNone;
  int seq = 0;
  int waitUs = 0;
  int urgentUs = 0;
  int othersUs = 0;
  int firstSinceUs = now;
  final Map<String, ({double urgent, double others})> places =
      <String, ({double urgent, double others})>{};
  void fill() {
    for (final SchedPriority p in <SchedPriority>[
      if (urgent) _urgent,
      ...who,
    ]) {
      final int have = jobs.values
          .where((SchedJob j) => j.priority == p && j.pending.isNotEmpty)
          .length;
      final int want = p == _urgent ? slots + 1 : waiting;
      for (int i = have; i < want; i++) {
        final String id = '${p.name}${seq++}';
        jobs[id] = SchedJob(
          id: id,
          session: id,
          kind: remotes > 0
              ? SchedJobKind.test
              : light && p == _urgent
              ? SchedJobKind.analyze
              : SchedJobKind.build,
          light: light && p == _urgent,
          submittedUs: now,
          pending: <SchedUnit>[
            SchedUnit(
              id: 0,
              path: id,
              weightMs: (p == _urgent ? minutes : others) * 60000,
              capabilities: <String>{
                if (remotes > 0 && !(p == _urgent && urgentAnywhere)) 'ffmpeg',
              },
            ),
          ],
          remoteAllowed: remotes > 0,
          flutterVersion: '3.50.0',
          memMb: p == _urgent ? memMb : othersMemMb,
          capMb: 20000,
          priority: p,
        );
      }
    }
  }

  SchedWorld world() => SchedWorld(
    nowUs: now,
    nodes: nodesNow(),
    jobs: jobs.values.toList(),
    running: <SchedRunning>[
      if (nativeMb > 0)
        SchedRunning(
          task: 'native',
          job: 'native',
          node: kSchedLocalNode,
          slot: kNativeSlotBase,
          light: true,
          units: const <int>[0],
          memMb: nativeMb,
          startedUs: _now,
          estMs: hours * 3600000 * 2,
        ),
      for (final r in running.values) r.run,
    ],
  );

  final int untilUs = _now + hours * 60 * _min;
  while (now < untilUs) {
    // Everything that arrives or starts now, one round after the other.
    while (true) {
      fill();
      final List<SchedPlacement> ps = <SchedPlacement>[
        for (final SchedPlacement p in schedPlace(
          world(),
          extras: SchedWorldExtras(urgent: owed),
        ))
          if (p.duplicateOf == null) p,
      ];
      for (final SchedPlacement p in ps) {
        final SchedJob j = jobs.remove(p.job)!;
        final int us = (p.estMs * 1000 * took).round();
        running[j.id] = (
          run: SchedRunning(
            task: 't${j.id}',
            job: j.id,
            node: p.node,
            slot: p.slot,
            light: p.light,
            units: p.units,
            memMb: p.memMb,
            startedUs: now,
            estMs: p.estMs,
          ),
          of: j.priority,
          endUs: now + us,
        );
        // Of no more work, but still a job of its class.
        jobs[j.id] = SchedJob(
          id: j.id,
          session: j.id,
          kind: j.kind,
          light: j.light,
          submittedUs: j.submittedUs,
          pending: const <SchedUnit>[],
          running: 1,
          remoteAllowed: j.remoteAllowed,
          flutterVersion: j.flutterVersion,
          memMb: j.memMb,
          capMb: j.capMb,
          priority: j.priority,
        );
        if (j.priority == _urgent) {
          urgentUs += us;
        } else {
          othersUs += us;
        }
        if (j.priority == who.firstOrNull) {
          waitUs = math.max(waitUs, now - firstSinceUs);
          firstSinceUs = now;
        }
      }
      owed = schedUrgentSettle(world(), owed).owed;
      if (ps.isEmpty) break;
    }
    final int next = <int>[
      for (final r in running.values) r.endUs,
      for (final int us in busyUntil.values)
        if (us > now) us,
      if (downMinutes != null) now + _min - (now - _now) % _min,
    ].fold<int>(untilUs, math.min);
    for (final r in running.values) {
      final double m = (next - now) / _min;
      final ({double urgent, double others}) had =
          places[r.run.node] ?? (urgent: 0, others: 0);
      places[r.run.node] = r.of == _urgent
          ? (urgent: had.urgent + m, others: had.others)
          : (urgent: had.urgent, others: had.others + m);
    }
    now = next;
    running.removeWhere((String id, r) {
      // What runs on a machine that goes down is lost.
      final bool lost = r.run.node != kSchedLocalNode && !isUp(now);
      if (r.endUs > now && !lost) return false;
      if (busyMinutes > 0) busyUntil[r.run.node] = now + busyMinutes * _min;
      jobs.remove(id);
      return true;
    });
  }
  return (
    urgentMin: urgentUs / _min,
    othersMin: othersUs / _min,
    waitMin: math.max(waitUs, who.isEmpty ? 0 : now - firstSinceUs) / _min,
    places: places,
  );
}

void main() {
  group('the order', () {
    final List<SchedJob> all = <SchedJob>[
      _job('normal', submittedUs: _now - 9),
      _job('gate', priority: _gate, submittedUs: _now - 8),
      _job('small', quick: true, submittedUs: _now - 7),
      _job('urgent', priority: _urgent, submittedUs: _now - 10),
    ];

    test('urgent, small jobs, the merge gate, the rest', () {
      expect(_line(all, _share()), <String>[
        'urgent',
        'small',
        'gate',
        'normal',
      ]);
    });

    test('past its share it lets everybody else go first', () {
      expect(_line(all, _share(left: false)), <String>[
        'small',
        'gate',
        'normal',
        'urgent',
      ]);
      // A small one stays a small one.
      expect(
        _line(<SchedJob>[
          _job('gate', priority: _gate),
          _job('urgent', priority: _urgent, quick: true),
        ], _share(left: false)),
        <String>['urgent', 'gate'],
      );
    });

    test('what runs is not stopped for it', () {
      expect(
        schedPlace(
          _world(
            <SchedJob>[_job('urgent', priority: _urgent)],
            running: <SchedRunning>[_run(60)],
          ),
          extras: _share(),
        ),
        isEmpty,
      );
    });

    test('a lease that only this machine can run goes first too, whatever '
        'its kind', () {
      for (final SchedJobKind kind in <SchedJobKind>[
        SchedJobKind.other,
        SchedJobKind.native,
        SchedJobKind.guest,
        SchedJobKind.analyze,
      ]) {
        final List<SchedPlacement> ps = schedPlace(
          _world(<SchedJob>[
            _job('gate', priority: _gate, submittedUs: _now - 1),
            _job('urgent', priority: _urgent, kind: kind),
          ]),
          extras: _share(),
        );
        expect(ps.first.job, 'urgent', reason: kind.name);
      }
    });
  });

  group('the account', () {
    const String here = kSchedLocalNode;
    SchedShareRun run(
      String task,
      int endMinute, {
      bool first = true,
      bool yields = true,
      String place = here,
    }) => (
      task: task,
      place: place,
      first: first,
      yields: yields,
      endUs: _now + endMinute * _min,
      keeps: const <String>{},
    );
    SchedShare at(
      SchedShare from,
      int minute,
      List<SchedShareRun> runs, {
      Set<String> wanted = const <String>{here},
      Set<String> still = const <String>{},
      Set<String> besides = const <String>{},
    }) => from.at(
      _now + minute * _min,
      runs: <SchedShareRun>[
        for (final SchedShareRun r in runs)
          (
            task: r.task,
            place: r.place,
            first: r.first,
            yields: r.yields,
            endUs: r.endUs,
            keeps: <String>{
              if (r.first && wanted.contains(r.place)) r.place,
              if (r.first) ...besides,
            },
          ),
      ],
      wanted: wanted,
      still: still,
    );
    int owed(SchedShare s, [String place = here]) =>
        (s.owedUs[place] ?? 0) ~/ _min;

    test('all of a batch is owed from its start, and paid by what the others '
        'have there, slot time for slot time', () {
      final SchedShareRun long = run('u', 200);
      SchedShare s = at(kSchedUrgentNone, 0, <SchedShareRun>[long]);
      expect(owed(s), 200);
      expect(s.leftUs(here), (15 - 200) * _min);
      // Time alone pays nothing while somebody waits, however many slots.
      s = at(s, 100, <SchedShareRun>[long]);
      expect(owed(s), 200);
      s = at(s, 100, <SchedShareRun>[
        long,
        run('a', 130, first: false),
        run('b', 130, first: false),
        run('far', 130, first: false, place: 'r0'),
      ]);
      s = at(s, 130, <SchedShareRun>[long]);
      expect(owed(s), 140, reason: '30 minutes of two; none of another place');
      s = at(s, 200, const <SchedShareRun>[]);
      expect(owed(s), 140, reason: 'none of it is forgotten');
      s = at(s, 200, <SchedShareRun>[run('c', 500, first: false)]);
      // Asked in between or not.
      for (int m = 201; m < 340; m++) {
        s = at(s, m, <SchedShareRun>[run('c', 500, first: false)]);
      }
      expect(owed(s), 1);
      s = at(s, 500, const <SchedShareRun>[]);
      expect(s.owes, isFalse, reason: 'nothing is saved up');
    });

    test('a batch that takes less than expected owes that, and more, more', () {
      SchedShare s = at(kSchedUrgentNone, 0, <SchedShareRun>[run('u', 60)]);
      expect(owed(at(s, 10, const <SchedShareRun>[])), 10);
      s = at(s, 90, <SchedShareRun>[run('u', 60)]);
      expect(owed(s), 90);
      expect(owed(at(s, 95, const <SchedShareRun>[])), 95);
    });

    test('nothing is owed while nobody waits, and what it has then pays: the '
        'others could have had it', () {
      const Set<String> nobody = <String>{};
      final List<SchedShareRun> two = <SchedShareRun>[
        run('u', 100),
        run('v', 100),
      ];
      SchedShare s = at(kSchedUrgentNone, 0, two, wanted: nobody);
      s = at(s, 60, two, wanted: nobody);
      expect(s.owes, isFalse);
      // Somebody comes: the rest of what runs; and is served 10 minutes later:
      // what it had of that.
      s = at(s, 90, two);
      expect(owed(s), 20);
      s = at(s, 95, two, wanted: nobody);
      expect(owed(s), 10);
      s = at(s, 96, two, wanted: nobody);
      expect(owed(s), 8);
      // The next one: 2 * 4 and those 8.
      expect(owed(at(s, 96, two)), 16);
      // With none of it there: one slot's time.
      SchedShare idle = at(kSchedUrgentNone, 0, <SchedShareRun>[run('w', 50)]);
      idle = at(idle, 50, const <SchedShareRun>[], wanted: nobody);
      expect(owed(at(idle, 70, const <SchedShareRun>[])), 30);
    });

    test('several that were there before anybody waited owe together no more '
        'than one past the grace', () {
      const Set<String> nobody = <String>{};
      final List<SchedShareRun> four = <SchedShareRun>[
        for (int i = 0; i < 4; i++) run('u$i', 40),
      ];
      SchedShare s = at(kSchedUrgentNone, 0, four, wanted: nobody);
      s = at(s, 0, four);
      expect(owed(s), 40 + 15);
      // The first of them is what is owed; the second from its 25th minute on.
      s = at(s, 10, four.sublist(1));
      expect(owed(s), 10 + 15);
      s = at(s, 20, const <SchedShareRun>[]);
      expect(owed(s), 10);
    });

    test('what the others leave it when it owes too much is not owed, until '
        'somebody else comes; a small job\'s is', () {
      final SchedShareRun u = run('u', 60);
      SchedShare s = at(kSchedUrgentNone, 0, <SchedShareRun>[u]);
      s = at(s, 10, <SchedShareRun>[u, run('left', 500)]);
      expect(owed(s), 60);
      s = at(s, 60, <SchedShareRun>[run('left', 500)]);
      expect(owed(s), 60);
      expect(
        owed(at(s, 60, <SchedShareRun>[run('small', 65, yields: false)])),
        65,
      );
      s = at(s, 60, <SchedShareRun>[
        run('left', 500),
      ], wanted: const <String>{});
      s = at(s, 110, <SchedShareRun>[run('left', 500)]);
      expect(owed(s), 10 + 390);
    });

    test('while nobody can have the place its clock stands still: nothing is '
        'paid and nothing owed, however often', () {
      const Set<String> none = <String>{};
      SchedShare s = at(kSchedUrgentNone, 0, <SchedShareRun>[run('u', 20)]);
      s = at(
        s,
        20,
        const <SchedShareRun>[],
        wanted: none,
        still: <String>{here},
      );
      s = at(s, 500, const <SchedShareRun>[]);
      expect(owed(s), 20);
      // What runs through it owes what it had with somebody able to come.
      s = at(kSchedUrgentNone, 0, <SchedShareRun>[run('u', 100)]);
      for (int m = 10; m < 90; m += 20) {
        s = at(
          s,
          m,
          <SchedShareRun>[run('u', 100)],
          wanted: none,
          still: <String>{here},
        );
        s = at(s, m + 10, <SchedShareRun>[run('u', 100)]);
      }
      expect(owed(s), 60);
      expect(owed(at(s, 100, const <SchedShareRun>[])), 60);
      // What the others have then is not theirs instead of what it had.
      s = at(
        s,
        100,
        <SchedShareRun>[run('o', 300, first: false)],
        wanted: none,
        still: <String>{here},
      );
      s = at(s, 200, <SchedShareRun>[run('o', 300, first: false)]);
      expect(owed(s), 60);
      expect(owed(at(s, 230, const <SchedShareRun>[])), 30);
    });

    test('is of every place where it keeps somebody waiting, and paid at each '
        'by what they have there', () {
      final SchedShareRun lane = run('u', 40, place: 'lane');
      SchedShare s = at(
        kSchedUrgentNone,
        0,
        <SchedShareRun>[lane],
        besides: <String>{here},
      );
      expect(owed(s), 40);
      expect(owed(s, 'lane'), 0);
      // One of theirs ends and the next starts at the same moment.
      for (final Set<String> besides in <Set<String>>[
        const <String>{},
        <String>{here},
      ]) {
        s = at(s, 5, <SchedShareRun>[lane], besides: besides);
      }
      expect(owed(s), 40);
      // It fits beside them now.
      s = at(s, 10, <SchedShareRun>[lane, run('o', 15, first: false)]);
      expect(owed(s), 10);
      expect(owed(at(s, 15, <SchedShareRun>[lane])), 5);
    });

    test('its share is a number of the account, not of the code', () {
      const SchedShare tenth = SchedShare(
        share: 0.1,
        grace: Duration(minutes: 1),
      );
      SchedShare s = at(tenth, 0, <SchedShareRun>[run('u', 10)]);
      s = at(s, 0, <SchedShareRun>[run('u', 10), run('o', 90, first: false)]);
      s = at(s, 10, <SchedShareRun>[run('o', 90, first: false)]);
      expect(owed(at(s, 45, const <SchedShareRun>[])), 5);
    });

    test('counts where somebody waits for the same place', () {
      Map<String, int> owes(List<SchedJob> others, {bool light = false}) =>
          schedUrgentSettle(
            SchedWorld(
              nowUs: _now,
              nodes: <SchedNode>[_local(lightSlots: 1)],
              jobs: <SchedJob>[
                _job('u', priority: _urgent),
                ...others,
              ],
              running: <SchedRunning>[
                SchedRunning(
                  task: 't',
                  job: 'u',
                  node: here,
                  slot: light ? kLightSlotBase : 0,
                  light: light,
                  units: const <int>[0],
                  memMb: 1000,
                  startedUs: _now,
                  estMs: 60000,
                ),
              ],
            ),
            kSchedUrgentNone,
          ).owed.owedUs;
      expect(owes(<SchedJob>[]), isEmpty);
      expect(owes(<SchedJob>[_job('v', priority: _urgent)]), isEmpty);
      expect(owes(<SchedJob>[_job('n')]), <String, int>{here: _min});
      expect(owes(<SchedJob>[_job('g', priority: _gate)]), <String, int>{
        here: _min,
      });
      // Its light lane is no place for a build.
      expect(owes(<SchedJob>[_job('n')], light: true), isEmpty);
      expect(
        owes(<SchedJob>[
          _job('a', light: true, kind: SchedJobKind.analyze),
        ], light: true),
        <String, int>{'$here$kSchedLightPlace': _min},
      );
      // What cannot run here does not wait here; native work waits for nothing.
      expect(owes(<SchedJob>[_job('n', kind: SchedJobKind.native)]), isEmpty);
    });

    test('a machine nobody can have for now keeps the debt; one that nobody '
        'waits for does not', () {
      int left(SchedNode node, {SchedJob? job}) {
        final SchedJob n = job ?? _job('n', remote: true);
        SchedWorld world(int minute) => SchedWorld(
          nowUs: _now + minute * _min,
          nodes: <SchedNode>[node],
          jobs: <SchedJob>[n],
          running: const <SchedRunning>[],
        );
        final SchedShare s = schedUrgentSettle(world(0), _owing(60)).owed;
        return (schedUrgentSettle(world(30), s).owed.owedUs[node.name] ?? 0) ~/
            _min;
      }

      SchedNode r({
        bool healthy = true,
        Set<int> busy = const <int>{},
        String? flutter = '3.50.0',
        int? roomMb,
      }) => SchedNode(
        name: 'cloud-1',
        platform: DistPlatform.linux,
        capabilities: const <String>{},
        slots: 1,
        speed: 1,
        flutterVersion: flutter,
        healthy: healthy,
        busySlots: busy,
        memBudgetMb: 8000,
        memRoomMb: roomMb,
      );
      SchedJob short({Set<String> congested = const <String>{}}) => SchedJob(
        id: 'n',
        session: 'n',
        kind: SchedJobKind.build,
        submittedUs: _now,
        pending: const <SchedUnit>[
          SchedUnit(id: 0, path: 'n', weightMs: 60000),
        ],
        remoteAllowed: true,
        flutterVersion: '3.50.0',
        memMb: 1000,
        capMb: 1000,
        memShortWhy: const <String, String>{'cloud-1': 'no room'},
        memShortCongested: congested,
      );
      expect(left(r()), 60);
      expect(left(r(healthy: false)), 60);
      expect(left(r(busy: <int>{0})), 60);
      expect(left(r(flutter: null)), 60);
      expect(left(r(), job: short()), 60);
      expect(left(r(), job: short(congested: <String>{'cloud-1'})), 60);
      expect(left(_local(foreignSlots: 1)), 60);
      expect(left(_local(memBudgetMb: 1500, foreignBookedMb: 1000)), 60);
      // It can never run there.
      expect(left(r(flutter: '3.49.0')), 30);
      expect(left(r(), job: _job('n')), 30);
    });

    test('memory its worker lacks for somebody since urgent work has it is '
        'owed, and the next urgent batch waits until he has asked again', () {
      SchedWorld world({required bool runs, required bool short}) => SchedWorld(
        nowUs: _now,
        nodes: <SchedNode>[
          SchedNode(
            name: 'cloud-1',
            platform: DistPlatform.linux,
            capabilities: const <String>{},
            slots: 2,
            speed: 1,
            flutterVersion: '3.50.0',
          ),
        ],
        jobs: <SchedJob>[
          _job('u', priority: _urgent, remote: true),
          _job('v', priority: _urgent, remote: true),
          SchedJob(
            id: 'n',
            session: 'n',
            kind: SchedJobKind.build,
            submittedUs: _now,
            pending: const <SchedUnit>[
              SchedUnit(id: 0, path: 'n', weightMs: 60000),
            ],
            localAllowed: false,
            remoteAllowed: true,
            flutterVersion: '3.50.0',
            memMb: 1000,
            capMb: 1000,
            memShortWhy: <String, String>{if (short) 'cloud-1': 'no room'},
            memShortCongested: <String>{if (short) 'cloud-1'},
          ),
        ],
        running: <SchedRunning>[
          if (runs)
            SchedRunning(
              task: 't',
              job: 'u',
              node: 'cloud-1',
              slot: 0,
              units: const <int>[9],
              memMb: 1000,
              startedUs: _now,
              estMs: 40 * 60000,
            ),
        ],
      );
      expect(
        schedUrgentSettle(
          world(runs: true, short: true),
          kSchedUrgentNone,
        ).owed.owedUs,
        <String, int>{'cloud-1': 40 * _min},
      );
      List<String> starts(SchedWorld w) => <String>[
        for (final SchedPlacement p in schedPlace(
          w,
          extras: _share(left: false),
        ))
          p.job,
      ];
      expect(starts(world(runs: true, short: true)), isEmpty);
      expect(starts(world(runs: false, short: false)).first, 'n');
      // Others have it: the machine is not kept idle for him. With one there
      // it is not known any more whose memory he lacks.
      expect(starts(world(runs: false, short: true)), <String>['u']);
    });

    test('memory is the whole machine\'s: an urgent analyze owes a build that '
        'has a slot and no room, and a build an analyze that has a lane', () {
      Map<String, int> owes({
        required bool light,
        required SchedJob other,
        int memMb = 14000,
        int budgetMb = 20000,
        int otherRunsMb = 0,
      }) => schedUrgentSettle(
        SchedWorld(
          nowUs: _now,
          nodes: <SchedNode>[
            _local(slots: 2, lightSlots: 2, memBudgetMb: budgetMb),
          ],
          jobs: <SchedJob>[
            _job('u', priority: _urgent),
            other,
          ],
          running: <SchedRunning>[
            SchedRunning(
              task: 't',
              job: 'u',
              node: here,
              slot: light ? kLightSlotBase : 0,
              light: light,
              units: const <int>[0],
              memMb: memMb,
              startedUs: _now,
              estMs: 60000,
            ),
            if (otherRunsMb > 0) _run(9, slot: 1, memMb: otherRunsMb),
          ],
        ),
        kSchedUrgentNone,
      ).owed.owedUs;
      final SchedJob build = _job('b', memMb: 12000);
      final SchedJob analyze = _job(
        'a',
        memMb: 12000,
        light: true,
        kind: SchedJobKind.analyze,
      );
      const String lanes = '$here$kSchedLightPlace';
      expect(owes(light: true, other: build), <String, int>{here: _min});
      expect(owes(light: false, other: analyze), <String, int>{lanes: _min});
      // There is room for both, or none for him without it either.
      expect(owes(light: true, other: build, budgetMb: 30000), isEmpty);
      expect(owes(light: true, other: build, otherRunsMb: 10000), isEmpty);
    });

    test('used up in the middle of a round: the rest of the slots go to the '
        'others', () {
      final List<SchedPlacement> ps = schedPlace(
        _world(
          <SchedJob>[
            _job('urgent', priority: _urgent, units: 8, minutes: 10),
            _job('gate', priority: _gate, units: 8),
          ],
          nodes: <SchedNode>[_local(slots: 4)],
        ),
        extras: _share(),
      );
      // The second batch overdraws the 15 minutes.
      expect(
        <String>[for (final SchedPlacement p in ps) p.job],
        <String>['urgent', 'urgent', 'gate', 'gate'],
      );
    });
  });

  group('endless urgent work', () {
    // What sched_share.dart promises, at every place and whatever its size:
    // the time urgent work had there while somebody waited is at most what the
    // others had, the grace and one batch; and who waits is started after at
    // most what runs, the grace and one batch.
    final int graceMin = kSchedUrgentGrace.inMinutes;

    void check(
      String name, {
      SchedNode? local,
      int remotes = 0,
      int capable = 0,
      int memMb = 1000,
      int? othersMemMb,
      int nativeMb = 0,
      double took = 1,
      int least = 40,
      List<int> urgentMinutes = const <int>[3, 40, 120],
      int others = 5,
      bool several = false,
      bool light = false,
      int busyMinutes = 0,
      ({int up, int every})? downMinutes,
    }) => test(name, () {
      for (final int minutes in urgentMinutes) {
        for (final List<SchedPriority> who in <List<SchedPriority>>[
          <SchedPriority>[_gate],
          <SchedPriority>[_normal],
          <SchedPriority>[_gate, _normal],
        ]) {
          for (final int waiting in <int>[1, 8]) {
            const int hours = 80;
            final _Sim s = _simulate(
              local: local,
              remotes: remotes,
              capable: capable,
              memMb: memMb,
              othersMemMb: othersMemMb ?? memMb,
              nativeMb: nativeMb,
              minutes: minutes,
              others: others,
              who: who,
              waiting: waiting,
              took: took,
              light: light,
              busyMinutes: busyMinutes,
              downMinutes: downMinutes,
              hours: hours,
            );
            final String of = who.map((SchedPriority p) => p.name).join('+');
            final double share =
                100 * s.urgentMin / (s.urgentMin + s.othersMin);
            final String reason =
                '$name | $minutes min | $of x$waiting | urgent '
                '${share.toStringAsFixed(1)}% | others '
                '${(100 - share).toStringAsFixed(1)}% | longest wait '
                '${s.waitMin.toStringAsFixed(0)} min';
            printOnFailure(reason);
            final double batch = minutes * took;
            // Of a machine whose memory lanes and slots share, urgent work has
            // more of the time than the others where they had no use for it
            // (beside one build there is room for an analyze and for no
            // second build). They have half of what they had without it; one at
            // a time less, as below.
            if (light) {
              final _Sim alone = _simulate(
                local: local,
                othersMemMb: othersMemMb ?? memMb,
                urgent: false,
                minutes: minutes,
                others: others,
                who: who,
                waiting: waiting,
                hours: hours,
              );
              expect(
                s.othersMin,
                greaterThanOrEqualTo(
                  alone.othersMin * (waiting == 1 ? 0.4 : 0.5) -
                      graceMin -
                      batch -
                      others,
                ),
                reason:
                    '$reason | alone ${alone.othersMin.toStringAsFixed(0)}'
                    ' min, with it ${s.othersMin.toStringAsFixed(0)}',
              );
            }
            // One at a time cannot be in several slots that come free together:
            // the rest of them nobody waits for.
            for (final MapEntry<String, ({double urgent, double others})> e
                in light || (several && waiting == 1)
                    ? const <
                        MapEntry<String, ({double urgent, double others})>
                      >[]
                    : s.places.entries) {
              expect(
                e.value.urgent - e.value.others,
                lessThanOrEqualTo(graceMin + batch + 1),
                reason: '$reason at ${e.key}',
              );
            }
            // Not while others have the machine, which nobody here can shorten.
            if (busyMinutes == 0 && downMinutes == null) {
              expect(
                s.waitMin,
                lessThanOrEqualTo(graceMin + batch + others * took),
                reason: reason,
              );
            }
            // Nor is it starved.
            expect(share, greaterThan(least), reason: reason);
          }
        }
      }
    });

    check('1 slot', local: _local());
    check('4 slots', local: _local(slots: 4), several: true);
    check(
      '40 GB: 2 slots, room for one',
      local: _local(slots: 2, memBudgetMb: 30720),
      memMb: 16384,
    );
    check(
      '64 GB: 3 slots, a native build has the room of one',
      local: _local(slots: 3, memBudgetMb: 49152),
      memMb: 16384,
      nativeMb: 4096,
    );
    check(
      '64 GB: 1 of 3 slots is another daemon\'s',
      local: _local(
        slots: 3,
        memBudgetMb: 49152,
        foreignSlots: 1,
        foreignBookedMb: 8192,
      ),
      memMb: 12288,
    );
    check(
      '64 GB: 2 of 3 slots are another daemon\'s',
      local: _local(
        slots: 3,
        memBudgetMb: 49152,
        foreignSlots: 2,
        foreignBookedMb: 16384,
      ),
      memMb: 12288,
    );
    for (final int n in <int>[2, 3, 6]) {
      check('1 of $n machines elsewhere can', remotes: n, capable: 1);
    }
    check(
      '3 machines elsewhere, all can',
      remotes: 3,
      capable: 3,
      several: true,
    );
    check(
      'the others need the room of two of its batches',
      local: _local(slots: 3, memBudgetMb: 12000),
      memMb: 4000,
      othersMemMb: 8000,
      least: 30,
    );
    for (final int busy in <int>[3, 10, 40]) {
      check(
        'another scheduler has the machine for $busy minutes after each batch',
        remotes: 1,
        capable: 1,
        busyMinutes: busy,
      );
    }
    check(
      'the machine is down every other 3 minutes',
      remotes: 1,
      capable: 1,
      downMinutes: (up: 3, every: 6),
      urgentMinutes: const <int>[3, 40],
      others: 2,
      least: 30,
    );
    check(
      'the machine is down for 5 minutes of every hour',
      remotes: 1,
      capable: 1,
      downMinutes: (up: 55, every: 60),
    );
    for (final (String what, int slots, int budgetMb, int memMb, int otherMb)
        in <(String, int, int, int, int)>[
          ('40 GB: analyzes, a build waits', 2, 30720, 14336, 16384),
          ('40 GB: analyzes, a test waits', 2, 30720, 14336, 12288),
          ('32 GB: analyzes, a build waits', 1, 20480, 12288, 16384),
          ('32 GB: analyzes, a test waits', 1, 20480, 12288, 12288),
          ('64 GB: analyzes, a build waits', 3, 49152, 16384, 20480),
        ]) {
      check(
        what,
        local: _local(slots: slots, lightSlots: 2, memBudgetMb: budgetMb),
        memMb: memMb,
        othersMemMb: otherMb,
        light: true,
        least: 20,
      );
    }
    check('batches take twice what is expected', local: _local(), took: 2);
    check(
      'batches take half of what is expected',
      local: _local(slots: 4),
      several: true,
      took: 0.5,
      least: 30,
    );
    // Then it has less: the others are not stopped either, and what they had
    // on top of what was owed is not saved up.
    check(
      'the others\' batches are long',
      local: _local(slots: 2),
      others: 60,
      least: 15,
    );

    test('has every slot while nobody waits', () {
      for (final SchedNode node in <SchedNode>[_local(), _local(slots: 4)]) {
        final _Sim s = _simulate(
          local: node,
          minutes: 40,
          who: const <SchedPriority>[],
          hours: 100,
        );
        expect(s.urgentMin / (100 * 60 * node.slots), greaterThan(0.99));
      }
    });

    test('that only one machine of several can run leaves the others\' work '
        'there its half, though it has the rest to itself', () {
      final _Sim s = _simulate(
        remotes: 3,
        capable: 1,
        urgentAnywhere: true,
        minutes: 40,
        who: const <SchedPriority>[_normal],
        hours: 100,
      );
      final ({double urgent, double others}) r0 = s.places['r0']!;
      expect(r0.others / (r0.urgent + r0.others), closeTo(0.5, 0.02));
      expect(s.places['r1']!.urgent, greaterThan(99 * 60));
      expect(s.waitMin, lessThanOrEqualTo(graceMin + 45));
    });

    test('a long batch goes first, is not cut, and is made up for before the '
        'next', () {
      SchedShare owed = kSchedUrgentNone;
      SchedWorld world(int minute, {SchedRunning? running}) => SchedWorld(
        nowUs: _now + minute * _min,
        nodes: <SchedNode>[_local()],
        jobs: <SchedJob>[
          _job('gate', priority: _gate, minutes: 5),
          _job('urgent', priority: _urgent, minutes: 40),
        ],
        running: <SchedRunning>[if (running != null) running],
      );
      SchedPlacement next(int minute) => schedPlace(
        world(minute),
        extras: SchedWorldExtras(urgent: owed),
      ).single;
      int minute = 0;
      final List<String> order = <String>[];
      while (minute < 200) {
        final SchedPlacement p = next(minute);
        order.add(p.job);
        owed = schedUrgentSettle(
          world(
            minute,
            running: SchedRunning(
              task: 't$minute',
              job: p.job,
              node: p.node,
              slot: p.slot,
              units: p.units,
              memMb: p.memMb,
              startedUs: _now + minute * _min,
              estMs: p.estMs,
            ),
          ),
          owed,
        ).owed;
        minute += p.estMs ~/ 60000;
      }
      // 40 owed, less than 15 after six batches of 5; then 40 more on top.
      expect(order, <String>[
        'urgent',
        for (int i = 0; i < 6; i++) 'gate',
        'urgent',
        for (int i = 0; i < 8; i++) 'gate',
        'urgent',
        for (int i = 0; i < 2; i++) 'gate',
      ]);
    });

    test('an estimate of the wait is what the wait then is', () {
      for (final SchedNode node in <SchedNode>[
        _local(),
        _local(slots: 2, memBudgetMb: 1500),
      ]) {
        final SchedWorld world = _world(
          <SchedJob>[
            for (int i = 0; i < 20; i++)
              _job('urgent$i', priority: _urgent, minutes: 5),
            _job('gate', priority: _gate),
          ],
          nodes: <SchedNode>[node],
          running: <SchedRunning>[_run(1)],
        );
        expect(
          schedEta(world, 'gate', extras: _share()),
          const Duration(minutes: 16),
          reason: '${node.slots} slot(s)',
        );
        expect(
          schedEta(world, 'gate', extras: _share(left: false)),
          const Duration(minutes: 1),
        );
      }
      // An urgent job that owes waits for the others until they had as much.
      expect(
        schedEta(
          _world(<SchedJob>[
            _job('urgent', priority: _urgent),
            for (int i = 0; i < 30; i++) _job('n$i', minutes: 5),
          ]),
          'urgent',
          extras: SchedWorldExtras(urgent: _owing(60)),
        ),
        const Duration(minutes: 50),
      );
    });

    test('a gate that an urgent batch takes the room of in a round keeps what '
        'is left from an ordinary job in the same one', () {
      expect(
        <String>[
          for (final SchedPlacement p in schedPlace(
            _world(
              <SchedJob>[
                _job('urgent', priority: _urgent, memMb: 16000),
                _job('small', memMb: 8000),
                _job('gate', priority: _gate, memMb: 40000),
              ],
              nodes: <SchedNode>[_local(slots: 3, memBudgetMb: 48000)],
            ),
            extras: _share(),
          ))
            p.job,
        ],
        <String>['urgent'],
      );
    });

    test('what needs the room of two of its batches is not kept waiting by '
        'small ones that owe', () {
      List<String> starts({int foreignMb = 0}) => <String>[
        for (final SchedPlacement p in schedPlace(
          _world(
            <SchedJob>[
              _job('urgent', priority: _urgent, memMb: 2000),
              _job('big', memMb: 8000),
            ],
            nodes: <SchedNode>[
              _local(slots: 3, memBudgetMb: 10000, foreignBookedMb: foreignMb),
            ],
            running: <SchedRunning>[_run(9, memMb: 4000)],
          ),
          extras: _share(left: false),
        ))
          p.job,
      ];
      expect(starts(), isEmpty);
      // It would not fit once that has ended either: nothing is kept idle.
      expect(starts(foreignMb: 3000), <String>['urgent']);
    });

    test('goes after the others in the line only where it owes them '
        'everywhere', () {
      Set<String> last(SchedShare owed, {bool remote = false}) =>
          schedUrgentSettle(
            _world(
              <SchedJob>[
                _job('u', priority: _urgent, remote: remote),
                _job('n', remote: remote),
              ],
              nodes: <SchedNode>[_local(), _remote('r0')],
            ),
            owed,
          ).last;
      expect(last(kSchedUrgentNone), isEmpty);
      expect(last(_owing(60)), <String>{'u'});
      expect(last(_owing(60), remote: true), isEmpty);
    });
  });

  test('memory that keeps it off here is kept free for it at once, while its '
      'share lasts', () {
    List<String> starts({required bool left}) => <String>[
      for (final SchedPlacement p in schedPlace(
        _world(
          <SchedJob>[
            _job('urgent', priority: _urgent, memMb: 6000),
            _job('n', memMb: 3000, submittedUs: _now - 1),
          ],
          nodes: <SchedNode>[_local(slots: 3, memBudgetMb: 10000)],
          running: <SchedRunning>[_run(9, memMb: 6000)],
        ),
        extras: _share(left: left),
      ))
        p.job,
    ];
    expect(starts(left: true), isEmpty);
    expect(starts(left: false), <String>['n']);
  });

  test('what it has to do counts when a cloud machine is asked for', () {
    bool asked(SchedPriority? priority) => schedWorthAsking(
      _world(
        <SchedJob>[
          if (priority != null)
            _job(
              'j',
              priority: priority,
              units: 60,
              minutes: 2,
              remote: true,
              cloudOk: true,
              kind: SchedJobKind.test,
            ),
        ],
        nodes: <SchedNode>[
          _local(),
          _remote('cloud-1', cloud: true, healthy: false),
        ],
        running: <SchedRunning>[_run(60)],
      ),
      _remote('cloud-1', cloud: true, healthy: false),
      arrivingMs: const <String, int>{},
      startMs: 300000,
      extras: _share(),
    );
    expect(asked(null), isFalse);
    expect(asked(_normal), isTrue);
    expect(asked(_urgent), isTrue);
    // And saying so keeps every provider's machines open to it: the merge
    // gate's variable, which narrows them, is another one.
    expect(
      schedCloudProviders(
        schedPurpose('dist_test', const <String, String>{
          kSchedUrgentEnv: 'unblocks every run',
        }),
      ),
      SchedCloudProvider.values.toSet(),
    );
  });

  group('who is urgent', () {
    test('a change mostly to the tools everybody runs through; docs and the '
        'tools\' tests say nothing', () {
      expect(
        heavyToolingWhy(<String>[
          'fushi/tool/sched/sched_policy.dart',
          'fushi/tool/heavy.dart',
          'fushi/lib/main.dart',
          'fushi/test/tools/sched_policy_test.dart',
          'docs/agent/heavy-lease.md',
          'docs/bugs/BUG-1.md',
          'CLAUDE.md',
        ]),
        'automatic: 2 of 3 changed file(s) are the scheduler\'s and the test '
        'tools\'',
      );
      for (final String hook in <String>[
        'require_heavy_lease.mjs',
        'heavy_exec.mjs',
        'heavy_commands.json',
        'subagent_wait_slice.mjs',
        'subagent_hold_stop.mjs',
        'foreground_wait.mjs',
        'shell_segments.mjs',
        'install_heavy_hooks.mjs',
      ]) {
        expect(
          heavyToolingWhy(<String>['tool/claude_hooks/$hook']),
          isNotNull,
          reason: hook,
        );
      }
      expect(
        heavyToolingWhy(<String>[
          'tool/cloud_session/session.mjs',
          'tool/claude_hooks/cloud_session.test.mjs',
        ]),
        isNotNull,
        reason: 'a test there says no more than one of fushi/test/tools/',
      );
      expect(heavyToolingWhy(const <String>[]), isNull);
      expect(heavyToolingWhy(<String>['docs/agent/heavy-lease.md']), isNull);
      expect(
        heavyToolingWhy(<String>[
          'fushi/tool/heavy.dart',
          'fushi/lib/main.dart',
        ]),
        isNull,
        reason: 'half is not most',
      );
      // A large integration branch that brings a few of them along.
      expect(
        heavyToolingWhy(<String>[
          for (int i = 0; i < 30; i++) 'fushi/tool/sched/a$i.dart',
          for (int i = 0; i < 200; i++) 'fushi/lib/b$i.dart',
        ]),
        isNull,
      );
    });

    test('not a change of which model a subagent has, or of who hears of a red '
        'CI, though its hooks are in the same directory', () {
      const List<String> agents = <String>[
        '.claude/agents/architect.md',
        '.claude/agents/general.md',
        '.claude/agents/reviewer.md',
        '.claude/agents/scout.md',
        '.claude/agents/worker.md',
        'CLAUDE.md',
        'docs/agent/fast-workflow.md',
        'tool/claude_hooks/subagent_config.test.mjs',
        'tool/claude_hooks/subagent_model_router.mjs',
        'tool/claude_hooks/workflow_agent_type_default.mjs',
      ];
      expect(heavyToolingWhy(agents), isNull, reason: '#5373');
      expect(
        heavyToolingWhy(<String>[
          ...agents,
          'tool/claude_hooks/sync_agent_claude_md.mjs',
        ]),
        isNull,
        reason: '#4913',
      );
      expect(
        heavyToolingWhy(<String>[
          'tool/claude_hooks/ci_red_watch.mjs',
          'tool/claude_hooks/ci_red_watch.test.mjs',
          'tool/claude_hooks/install_ci_red_sweep.ps1',
        ]),
        isNull,
      );
    });

    test('every path of the list is there', () {
      final List<String> tracked =
          '${Process.runSync('git', <String>['ls-files', 'fushi/tool', 'tool'], workingDirectory: '..').stdout}'
              .split('\n');
      for (final String p in kHeavyToolingPaths) {
        expect(tracked.any((String t) => t.startsWith(p)), isTrue, reason: p);
      }
    });

    group('of a checkout', () {
      late Directory repo;
      void git(List<String> args) {
        final ProcessResult r = Process.runSync(
          'git',
          args,
          workingDirectory: repo.path,
        );
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }

      void write(String path, String text) => File('${repo.path}/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);

      void commit(String message) {
        git(<String>['add', '-A']);
        git(<String>['commit', '-q', '-m', message]);
      }

      setUp(() {
        repo = Directory.systemTemp.createTempSync('sched_urgent');
        git(<String>['init', '-q']);
        git(<String>['config', 'user.email', 't@example.invalid']);
        git(<String>['config', 'user.name', 't']);
        write('fushi/tool/heavy.dart', 'a');
        write('fushi/lib/main.dart', 'a');
        commit('base');
      });
      tearDown(() => repo.deleteSync(recursive: true));

      test('by what it changed since it left develop, committed or not', () {
        expect(
          heavyCheckoutUrgentWhy(repo.path),
          isNull,
          reason: 'no origin/develop to compare with',
        );
        git(<String>['update-ref', 'refs/remotes/origin/develop', 'HEAD']);
        expect(heavyCheckoutUrgentWhy(repo.path), isNull);
        write('fushi/lib/main.dart', 'b');
        expect(heavyCheckoutUrgentWhy(repo.path), isNull);
        git(<String>['checkout', '-q', '--', 'fushi/lib/main.dart']);
        write('fushi/tool/heavy.dart', 'b');
        expect(heavyCheckoutUrgentWhy(repo.path), contains('1 of 1'));
        commit('tooling');
        expect(heavyCheckoutUrgentWhy(repo.path), contains('1 of 1'));
        // Not yet tracked, but part of what the checkout is about.
        write('fushi/lib/new.dart', 'n');
        expect(heavyCheckoutUrgentWhy(repo.path), isNull);
      });
    });

    test('what is said goes before what the checkout says, and a merge '
        'gate\'s own class before both', () {
      String? why({
        String? option,
        Map<String, String> env = const <String, String>{},
        bool automatic = true,
        String? checkout = '/c',
      }) => heavyUrgentWhy(
        option: option,
        environment: env,
        checkout: checkout,
        automatic: automatic,
        ofCheckout: (String root) => 'automatic $root',
      );
      const Map<String, String> said = <String, String>{
        kSchedUrgentEnv: 'every test run hangs',
      };
      expect(why(), 'automatic /c');
      expect(why(checkout: null), isNull);
      expect(why(automatic: false), isNull);
      expect(why(env: said, automatic: false), 'every test run hangs');
      expect(why(option: 'by flag', env: said), 'by flag');
      for (final String class_ in <String>['gate', 'normal']) {
        expect(
          why(env: <String, String>{...said, kSchedPriorityEnv: class_}),
          isNull,
        );
      }
    });

    test('there is none without a reason', () {
      expect(heavyUrgentOption(<String>['--check-only']), isNull);
      expect(
        heavyUrgentOption(<String>['--urgent=  the  queue\nis stuck ']),
        'the queue is stuck',
      );
      expect(heavyUrgentOption(<String>['--urgent=修好卡死的队列']), '修好卡死的队列');
      expect(
        heavyUrgentOption(<String>['--urgent=${'x' * 500}'])!.length,
        lessThan(200),
      );
      for (final String arg in <String>[
        '--urgent',
        '--urgent=',
        '--urgent=1',
        '--urgent=yes',
        '--urgent=true',
      ]) {
        expect(
          () => heavyUrgentOption(<String>[arg]),
          throwsFormatException,
          reason: arg,
        );
      }
      expect(
        () => heavyUrgentWhy(
          environment: const <String, String>{kSchedUrgentEnv: '1'},
          checkout: null,
        ),
        throwsFormatException,
      );
    });

    test('by itself only what names its test files', () {
      expect(heavyTestsNamed(<String>['test/a_test.dart']), isTrue);
      expect(heavyTestsNamed(const <String>[]), isFalse);
      expect(heavyTestsNamed(<String>['test']), isFalse);
      expect(
        heavyTestsNamed(<String>['test/a_test.dart', 'test/reader']),
        isFalse,
      );
    });
  });

  test('a light lane is what the share test takes it for', () {
    final SchedPlacement p = schedPlace(
      _world(
        <SchedJob>[
          _job('a', priority: _urgent, light: true, kind: SchedJobKind.analyze),
        ],
        nodes: <SchedNode>[_local(lightSlots: 1)],
      ),
      extras: _share(),
    ).single;
    expect(p.slot, kLightSlotBase);
  });
}
