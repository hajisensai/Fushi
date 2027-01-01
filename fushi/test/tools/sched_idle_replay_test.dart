// Rounds of 2026-12-30 and 31 on a machine made for a session (4 cores, 16 GB,
// one slot) and its cloud machines, run again through the policy: files waited
// by the hundred while this machine stood idle, machines began to get ready all
// over, and the last batches took twice what they were cut for (BUG-6949).
//
// What a batch really takes is what 216 batches of those two days took on cloud
// machines, 22 s there and back, 11 s to the first test, and for each suite
// 1.25 s besides a third of its CI time. What the policy knows of it is what
// the daemon would.
//
// What it says and what not (BUG-6969): the times compare the two policies on
// one and the same course of events, and are no forecast. Both sides are faster
// than the real rounds were, because no other job has the machines here, no
// batch is much slower than the average one, and machines come and get ready as
// they did that day whatever the policy asked for. "Before" is the policy of
// generation 90 alone. In the real rounds this machine did take one file at the
// start (ext7: 128 s of it, df7: 86 s): their jobs had a limit to how long they
// wait, which the ones here have not, so it stays all but idle. Of ext7, the
// biggest round, about 9% is what the policy is worth, not the difference to
// the real 1102 s.
import 'dart:math' as math;

import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/test_flow/dist_plan.dart'
    show DistPlatform, DistSpeed, kDistMaxBatchWall, kDistSuiteOverheadMs;
import '../../tool/test_flow/heavy_budget.dart' show kLightSlotBase;

const String _flutter = '3.50.3';

/// How the scheduler goes about it.
typedef _How = ({bool attended, bool goesOn, int suiteMs});

/// Up to generation 90.
const _How _before = (attended: true, goesOn: false, suiteMs: 1500);
const _How _now = (
  attended: false,
  goesOn: true,
  suiteMs: kDistSuiteOverheadMs,
);

/// Files of so many CI milliseconds (suite_timings.json, rounded).
typedef _Files = List<(int n, int ms)>;

typedef _Submitted = ({String id, String commit, int atS, _Files files});

/// A cloud machine: when it is free for these jobs, and what getting it ready
/// takes, from another commit or, when it is new, from nothing.
typedef _Cloud = ({int freeS, bool fresh, int prepareS});

const _Files _ext7 = <(int, int)>[
  (1, 440000), (1, 205000), (1, 180000), (1, 175000), (1, 165000), //
  (1, 95000), (1, 85000), (1, 80000), (1, 70000), (1, 65000), (1, 60000),
  (2, 55000), (2, 50000), (1, 45000), (3, 40000), (6, 35000), (6, 30000),
  (4, 25000), (10, 20000), (22, 15000), (18, 10000), (9, 9000), (16, 8000),
  (12, 7000), (18, 6000), (11, 5000), (14, 4500), (14, 4000), (18, 3500),
  (21, 3000), (25, 2500), (20, 2000), (254, 1500), (48, 1000), (22, 900),
  (24, 800), (19, 700), (29, 600), (22, 500), (24, 400), (38, 300),
  (45, 200), (223, 100),
];

const _Files _quality = <(int, int)>[
  (1, 440000), (1, 205000), (1, 165000), (1, 95000), (1, 85000), //
  (1, 70000), (2, 55000), (1, 45000), (3, 40000), (2, 35000), (4, 30000),
  (3, 25000), (7, 20000), (12, 15000), (18, 10000), (7, 9000), (10, 8000),
  (9, 7000), (16, 6000), (7, 5000), (10, 4500), (11, 4000), (10, 3500),
  (11, 3000), (10, 2500), (9, 2000), (83, 1500), (17, 1000), (10, 900),
  (8, 800), (13, 700), (13, 600), (15, 500), (16, 400), (18, 300),
  (35, 200), (103, 100),
];

const _Files _df7 = <(int, int)>[
  (1, 65000), (4, 1500), (1, 400), (2, 200), (2, 100), //
];

void main() {
  void says(String what, _Result was, _Result is_) => printOnFailure(
    '$what: before ${was.wallS}, now ${is_.wallS}; this machine worked '
    '${was.localS}, now ${is_.localS} s; machines began to get ready '
    '${was.prepares}, now ${is_.prepares} times',
  );

  test('a machine that nobody sits at takes tests with cloud ones about', () {
    List<String> nodes({required bool attended}) => <String>[
      for (final SchedPlacement p in schedPlace(
        SchedWorld(
          nowUs: 0,
          nodes: <SchedNode>[
            SchedNode(
              name: kSchedLocalNode,
              platform: DistPlatform.linux,
              capabilities: const <String>{},
              slots: 1,
              attended: attended,
            ),
            const SchedNode(
              name: 'cloud-1',
              platform: DistPlatform.linux,
              capabilities: <String>{},
              slots: 1,
              flutterVersion: _flutter,
              cloud: true,
              warm: <int, String>{0: 'c'},
            ),
          ],
          jobs: <SchedJob>[
            _job(
              'J',
              <SchedUnit>[
                for (int i = 0; i < 40; i++)
                  SchedUnit(
                    id: i,
                    path: 'test/u${i}_test.dart',
                    weightMs: 9000,
                  ),
              ],
              submittedS: 0,
              running: 0,
            ),
          ],
          running: const <SchedRunning>[],
        ),
        extras: const SchedWorldExtras(jobCommit: <String, String>{'J': 'c'}),
      ))
        p.node,
    ];
    expect(nodes(attended: true), <String>['cloud-1']);
    expect(
      nodes(attended: false),
      unorderedEquals(<String>['cloud-1', kSchedLocalNode]),
    );
  });

  test('ext7, 1011 files on 14 machines, most of them on their way (really '
      '1102 s)', () {
    const Map<String, _Cloud> clouds = <String, _Cloud>{
      'cloud-7': (freeS: 10, fresh: false, prepareS: 133),
      'cloud-3': (freeS: 177, fresh: false, prepareS: 82),
      'cloud-1': (freeS: 213, fresh: true, prepareS: 161),
      'cloud-2': (freeS: 213, fresh: true, prepareS: 158),
      'cloud-11': (freeS: 245, fresh: false, prepareS: 121),
      'cloud-4': (freeS: 273, fresh: true, prepareS: 176),
      'cloud-15': (freeS: 273, fresh: true, prepareS: 192),
      'cloud-5': (freeS: 273, fresh: true, prepareS: 186),
      'cloud-12': (freeS: 273, fresh: true, prepareS: 198),
      'cloud-10': (freeS: 273, fresh: true, prepareS: 186),
      'cloud-6': (freeS: 273, fresh: true, prepareS: 180),
      'cloud-13': (freeS: 273, fresh: true, prepareS: 182),
      'cloud-16': (freeS: 333, fresh: true, prepareS: 208),
      'cloud-8': (freeS: 368, fresh: false, prepareS: 109),
    };
    const _Submitted job = (id: 'J', commit: 'c', atS: 0, files: _ext7);
    final _Result was = _run(_before, <_Submitted>[job], clouds);
    final _Result is_ = _run(_now, <_Submitted>[job], clouds);
    says('ext7', was, is_);
    expect(was.wallS['J'], inInclusiveRange(700, 1102));
    expect(is_.wallS['J'], lessThan(was.wallS['J']! * 0.93));
    // Not what happened: see the top of this file. One batch at most, since
    // the compile on the far machines counts (schedBatchStartMs).
    expect(was.localS, lessThan(was.wallS['J']! * 0.1));
    expect(is_.localS, greaterThan(is_.wallS['J']! * 0.8));
  });

  test('with the memory a session\'s machine has, it does its share, and what '
      'only it can run waits for one batch at most (BUG-6969)', () {
    // 12 GB for everything here, 10 of them booked for a batch (measured:
    // sched_daemon.dart _localNode): beside one there is room for a small
    // analyze and for nothing else.
    const Map<String, _Cloud> clouds = <String, _Cloud>{
      'cloud-2': (freeS: 0, fresh: false, prepareS: 29),
      'cloud-3': (freeS: 338, fresh: true, prepareS: 241),
    };
    const _Submitted job = (id: 'J', commit: 'c', atS: 0, files: _quality);
    const List<_Here> here = <_Here>[
      (id: 'small', atS: 100, memMb: 2000, light: true, runS: 20),
      (id: 'big', atS: 200, memMb: 6000, light: true, runS: 60),
      (id: 'whole', atS: 600, memMb: 6000, light: false, runS: 60),
    ];
    _Result run(_How how) => _run(
      how,
      <_Submitted>[job],
      clouds,
      memory: (budgetMb: 12288, testMb: 10000),
      here: here,
    );
    final _Result was = run(_before);
    final _Result is_ = run(_now);
    says('memory', was, is_);
    printOnFailure('waits: before ${was.waitS}, now ${is_.waitS}');
    expect(is_.wallS['J'], lessThan(was.wallS['J']! * 0.85));
    expect(is_.localS, greaterThan(is_.wallS['J']! * 0.6));
    expect(is_.mostMb, lessThanOrEqualTo(12288));
    expect(is_.waitS['small'], 0, reason: 'there is room beside a batch');
    for (final String id in <String>['big', 'whole']) {
      expect(
        is_.waitS[id],
        inInclusiveRange(1, kDistMaxBatchWall.inSeconds + 60),
        reason: id,
      );
    }
  });

  test('quality, 499 files on 4 machines busy at first (really 961 s)', () {
    const Map<String, _Cloud> clouds = <String, _Cloud>{
      'cloud-6': (freeS: 174, fresh: false, prepareS: 22),
      'cloud-2': (freeS: 190, fresh: false, prepareS: 19),
      'cloud-14': (freeS: 506, fresh: false, prepareS: 25),
      'cloud-4': (freeS: 778, fresh: false, prepareS: 34),
    };
    const _Submitted job = (id: 'J', commit: 'c', atS: 0, files: _quality);
    final _Result was = _run(_before, <_Submitted>[job], clouds, localS: 30);
    final _Result is_ = _run(_now, <_Submitted>[job], clouds, localS: 30);
    says('quality', was, is_);
    expect(was.wallS['J'], inInclusiveRange(850, 1000));
    expect(is_.wallS['J'], lessThan(was.wallS['J']! * 0.9));
  });

  test('the same on two machines, here from the start (really 1449 s)', () {
    const Map<String, _Cloud> clouds = <String, _Cloud>{
      'cloud-2': (freeS: 0, fresh: false, prepareS: 29),
      'cloud-3': (freeS: 338, fresh: true, prepareS: 241),
    };
    const _Submitted job = (id: 'J', commit: 'c', atS: 0, files: _quality);
    final _Result was = _run(_before, <_Submitted>[job], clouds);
    final _Result is_ = _run(_now, <_Submitted>[job], clouds);
    says('two machines', was, is_);
    expect(was.wallS['J'], inInclusiveRange(1200, 1500));
    expect(is_.wallS['J'], lessThan(was.wallS['J']! * 0.75));
    expect(is_.localS, greaterThan(is_.wallS['J']! * 0.8));
  });

  test('df7, 10 files, this machine busy for 13 s more (really 205 s)', () {
    const Map<String, _Cloud> clouds = <String, _Cloud>{
      'cloud-3': (freeS: 6, fresh: false, prepareS: 133),
    };
    const _Submitted job = (id: 'J', commit: 'c', atS: 0, files: _df7);
    final _Result was = _run(_before, <_Submitted>[job], clouds, localS: 13);
    final _Result is_ = _run(_now, <_Submitted>[job], clouds, localS: 13);
    says('df7', was, is_);
    expect(was.wallS['J'], inInclusiveRange(170, 210));
    expect(is_.wallS['J'], lessThan(was.wallS['J']! * 0.85));
  });

  test('one file', () {
    const Map<String, _Cloud> clouds = <String, _Cloud>{
      'cloud-3': (freeS: 0, fresh: false, prepareS: 40),
      'cloud-4': (freeS: 0, fresh: true, prepareS: 180),
    };
    const _Submitted job = (
      id: 'J',
      commit: 'c',
      atS: 0,
      files: <(int, int)>[(1, 15000)],
    );
    final _Result was = _run(_before, <_Submitted>[job], clouds);
    final _Result is_ = _run(_now, <_Submitted>[job], clouds);
    says('one file', was, is_);
    expect(is_.wallS['J'], lessThan(was.wallS['J']! * 0.5));
    expect(is_.prepares, 0);
  });

  test('14 files, and once more a minute later, nine new machines about', () {
    final Map<String, _Cloud> clouds = <String, _Cloud>{
      for (int i = 1; i <= 9; i++)
        'cloud-$i': (freeS: 0, fresh: true, prepareS: 90),
    };
    const _Files files = <(int, int)>[(2, 10000), (4, 3000), (8, 500)];
    const List<_Submitted> jobs = <_Submitted>[
      (id: 'J', commit: 'c', atS: 0, files: files),
      (id: 'K', commit: 'c', atS: 54, files: files),
      (id: 'L', commit: 'l', atS: 100, files: _quality),
    ];
    final _Result was = _run(_before, jobs, clouds);
    final _Result is_ = _run(_now, jobs, clouds);
    says('twice', was, is_);
    expect(is_.wallS['J'], lessThan(was.wallS['J']! * 0.6));
    for (final String j in <String>['K', 'L']) {
      expect(is_.wallS[j], lessThan(was.wallS[j]!), reason: j);
    }
  });
}

/// [waitS]: how long each [_Here] waited; [mostMb]: the most that was booked
/// here at once.
typedef _Result = ({
  Map<String, int> wallS,
  int localS,
  int prepares,
  Map<String, int> waitS,
  int mostMb,
});

/// Work of somebody else that only this machine can run.
typedef _Here = ({String id, int atS, int memMb, bool light, int runS});

_Result _run(
  _How how,
  List<_Submitted> jobs,
  Map<String, _Cloud> clouds, {
  int localS = 0,
  ({int budgetMb, int testMb})? memory,
  List<_Here> here = const <_Here>[],
}) {
  final Map<String, int> waitS = <String, int>{};
  int mostMb = 0;
  final Map<String, List<SchedUnit>> pending = <String, List<SchedUnit>>{};
  final Map<String, Map<int, SchedUnit>> all = <String, Map<int, SchedUnit>>{};
  final Map<String, int> doneS = <String, int>{};
  void submit(_Submitted j) {
    final List<SchedUnit> units = <SchedUnit>[];
    for (final (int n, int ms) in j.files) {
      for (int i = 0; i < n; i++) {
        units.add(
          SchedUnit(
            id: units.length,
            path: 'test/${j.id}${units.length}_test.dart',
            weightMs: ms + how.suiteMs,
          ),
        );
      }
    }
    pending[j.id] = units;
    all[j.id] = <int, SchedUnit>{for (final SchedUnit u in units) u.id: u};
  }

  final Map<String, DistSpeed> speeds = <String, DistSpeed>{
    kSchedLocalNode: DistSpeed(),
    'cloud': DistSpeed()..record(wallMs: 37, weightMs: 100),
  };
  // From another commit, from nothing: what the daemon had measured.
  const int prepareMs = 45000;
  const int freshMs = 180000;
  final Map<String, String> warm = <String, String>{};
  final Set<String> used = <String>{
    for (final MapEntry<String, _Cloud> c in clouds.entries)
      if (!c.value.fresh) c.key,
  };
  final SchedWorldExtras extras = SchedWorldExtras(
    jobCommit: <String, String>{
      for (final _Submitted j in jobs) j.id: j.commit,
    },
  );
  final Map<String, _Batch> running = <String, _Batch>{};
  int seq = 0;
  int localMs = 0;
  int prepares = 0;
  final List<_Submitted> toCome = List<_Submitted>.of(jobs);

  int testsMs(_Batch b) => b.units.fold<int>(
    0,
    (int ms, int id) =>
        ms + 1250 + (all[b.job]![id]!.weightMs - how.suiteMs) ~/ 3,
  );
  int runS(_Batch b) =>
      ((testsMs(b) + (b.node == kSchedLocalNode ? 20000 : 33000)) / 1000)
          .ceil();

  for (int s = 0; ; s++) {
    if (s > 7200) fail('not done after two hours');
    toCome.removeWhere((_Submitted j) {
      if (j.atS > s) return false;
      submit(j);
      return true;
    });
    SchedWorld world() => SchedWorld(
      nowUs: s * 1000000,
      nodes: <SchedNode>[
        SchedNode(
          name: kSchedLocalNode,
          platform: DistPlatform.linux,
          capabilities: const <String>{},
          slots: 1,
          attended: how.attended,
          speed: speeds[kSchedLocalNode]!.factor,
          loadMs: 20000,
          foreignSlots: s < localS ? 1 : 0,
          lightSlots: here.isEmpty ? 0 : 1,
          memBudgetMb: memory?.budgetMb,
          measuredMb: <String, int>{
            if (memory != null) SchedJobKind.test.name: memory.testMb,
          },
        ),
        for (final MapEntry<String, _Cloud> c in clouds.entries)
          SchedNode(
            name: c.key,
            platform: DistPlatform.linux,
            capabilities: const <String>{},
            slots: 1,
            speed: speeds['cloud']!.factor,
            overheadMs: 22000,
            loadMs: 11000,
            prepareMs: prepareMs,
            freshPrepareMs: freshMs,
            healthy: s >= c.value.freeS,
            coming: s < c.value.freeS && c.value.fresh,
            flutterVersion: _flutter,
            cloud: true,
            warm: <int, String>{
              0: ?warm[c.key] ?? (used.contains(c.key) ? 'older' : null),
            },
          ),
      ],
      jobs: <SchedJob>[
        for (final MapEntry<String, List<SchedUnit>> j in pending.entries)
          if (!doneS.containsKey(j.key))
            _job(
              j.key,
              List<SchedUnit>.of(j.value),
              submittedS: jobs.firstWhere((_Submitted o) => o.id == j.key).atS,
              running: running.values
                  .where((_Batch b) => b.job == j.key)
                  .length,
            ),
        for (final _Here h in here)
          if (h.atS <= s && !waitS.containsKey(h.id))
            SchedJob(
              id: h.id,
              session: h.id,
              kind: h.light ? SchedJobKind.analyze : SchedJobKind.other,
              submittedUs: h.atS * 1000000,
              pending: <SchedUnit>[
                SchedUnit(id: 0, path: h.id, weightMs: h.runS * 1000),
              ],
              memMb: h.memMb,
              memMeasured: true,
              capMb: 12288,
              light: h.light,
            ),
      ],
      running: <SchedRunning>[
        for (final _Batch b in running.values)
          SchedRunning(
            task: b.id,
            job: b.units.isEmpty ? '' : b.job,
            node: b.node,
            slot: b.slot,
            light: b.slot >= kLightSlotBase,
            units: b.units,
            memMb: b.memMb,
            startedUs: b.fromS * 1000000,
            estMs: b.units.isEmpty ? b.prepareEstMs : b.estMs,
            preparing: b.readyS == null
                ? null
                : (
                    estMs: b.prepareEstMs,
                    units: <SchedUnit>[
                      for (final int id in b.units) all[b.job]![id]!,
                    ],
                  ),
          ),
      ],
    );
    for (final _Batch b in running.values.toList()) {
      if (waitS.containsKey(b.job)) {
        if (b.endS <= s) running.remove(b.id);
        continue;
      }
      if (b.readyS case final int at when at <= s) {
        warm[b.node] = extras.jobCommit[b.job]!;
        used.add(b.node);
        if (b.units.isEmpty) {
          running.remove(b.id);
          continue;
        }
        final List<int> run = schedUnitsWhenReady(
          world(),
          b.id,
          extras: extras,
        );
        pending[b.job]!
          ..removeWhere((SchedUnit u) => run.contains(u.id))
          ..addAll(<SchedUnit>[
            for (final int id in b.units)
              if (!run.contains(id)) all[b.job]![id]!,
          ]);
        b
          ..units = run
          ..readyS = null
          ..estMs =
              (s - b.fromS) * 1000 +
              11000 +
              (run.fold<int>(
                        0,
                        (int ms, int id) => ms + all[b.job]![id]!.weightMs,
                      ) *
                      speeds['cloud']!.factor)
                  .round();
        b.endS = s + runS(b);
      } else if (b.readyS == null && b.endS <= s) {
        running.remove(b.id);
        final int weight = b.units.fold<int>(
          0,
          (int ms, int id) => ms + all[b.job]![id]!.weightMs,
        );
        if (weight >= 20000) {
          speeds[b.node == kSchedLocalNode ? b.node : 'cloud']!.record(
            wallMs: testsMs(b),
            weightMs: weight,
          );
        }
        if (b.node == kSchedLocalNode) localMs += (s - b.fromS) * 1000;
        if (pending[b.job]!.isEmpty &&
            !running.values.any(
              (_Batch o) => o.job == b.job && o.units.isNotEmpty,
            )) {
          doneS[b.job] = s;
        }
      }
    }
    if (toCome.isEmpty &&
        doneS.length == jobs.length &&
        waitS.length == here.length) {
      break;
    }
    for (final SchedPlacement p in schedPlace(world(), extras: extras)) {
      final _Here? only = here.where((_Here h) => h.id == p.job).firstOrNull;
      if (only != null) {
        waitS[only.id] = s - only.atS;
        running['t$seq'] = _Batch('t$seq', p.job, p.node, p.units, s)
          ..slot = p.slot
          ..memMb = p.memMb
          ..estMs = p.estMs
          ..endS = s + only.runS;
        seq++;
        continue;
      }
      pending[p.job]!.removeWhere((SchedUnit u) => p.units.contains(u.id));
      for (final String from in p.takenFrom) {
        final _Batch b = running[from]!;
        b.units = <int>[
          for (final int id in b.units)
            if (!p.units.contains(id)) id,
        ];
        if (b.units.isEmpty && !how.goesOn) {
          running.remove(from);
        }
      }
      final _Cloud? cloud = clouds[p.node];
      final _Batch b = _Batch('t${seq++}', p.job, p.node, p.units, s)
        ..slot = p.slot
        ..memMb = p.memMb
        ..estMs = p.estMs
        ..prepareEstMs = p.prepareMs;
      if (p.prepareMs > 0) {
        prepares++;
        b.readyS =
            s +
            (!used.contains(p.node) || warm[p.node] == null
                ? cloud!.prepareS
                : prepareMs ~/ 1000);
      } else {
        b.endS = s + runS(b);
      }
      running[b.id] = b;
    }
    mostMb = math.max(
      mostMb,
      running.values
          .where((_Batch b) => b.node == kSchedLocalNode)
          .fold<int>(0, (int mb, _Batch b) => mb + b.memMb),
    );
  }
  return (
    wallS: <String, int>{
      for (final _Submitted j in jobs) j.id: doneS[j.id]! - j.atS,
    },
    localS: localMs ~/ 1000,
    prepares: prepares,
    waitS: waitS,
    mostMb: mostMb,
  );
}

SchedJob _job(
  String id,
  List<SchedUnit> pending, {
  required int submittedS,
  required int running,
}) => SchedJob(
  id: id,
  session: id,
  kind: SchedJobKind.test,
  submittedUs: submittedS * 1000000,
  pending: pending,
  running: running,
  runningSpeculative: 0,
  localAllowed: true,
  remoteAllowed: true,
  memMb: 2000,
  capMb: 12288,
  flutterVersion: _flutter,
  cloudOk: true,
  cloudProviders: SchedCloudProvider.values.toSet(),
);

class _Batch {
  _Batch(this.id, this.job, this.node, List<int> units, this.fromS)
    : units = List<int>.of(units);
  final String id;
  final String job;
  final String node;
  List<int> units;
  final int fromS;
  int slot = 0;
  int memMb = 0;
  int estMs = 0;
  int prepareEstMs = 0;
  int? readyS;
  int endS = 0;
}
