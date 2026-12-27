// Slots that take long to get ready (tool/sched/sched_policy.dart): what they
// book, who may have it meanwhile, what they run in the end (BUG-6865).
import 'dart:math' as math;

import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/test_flow/dist_plan.dart' show DistPlatform;

const String _flutter = '3.50.3';
const SchedWorldExtras _c = SchedWorldExtras(
  jobCommit: <String, String>{'J': 'c', 'K': 'k'},
);
const Map<int, String> _warm = <int, String>{0: 'c'};

SchedNode _node(
  String name, {
  double speed = 1,
  int? freshPrepareMs,
  Map<int, String> warm = _warm,
  DistPlatform platform = DistPlatform.linux,
  int? overheadMs,
  bool healthy = true,
}) => SchedNode(
  name: name,
  platform: platform,
  capabilities: const <String>{},
  slots: 1,
  speed: speed,
  healthy: healthy,
  flutterVersion: _flutter,
  cloud: SchedCloudProvider.ofNode(name) != null,
  warm: warm,
  overheadMs: overheadMs,
  freshPrepareMs: freshPrepareMs,
);

SchedJob _job(
  List<SchedUnit> pending, {
  int running = 0,
  String id = 'J',
  SchedJobKind kind = SchedJobKind.test,
}) => SchedJob(
  id: id,
  session: 's',
  kind: kind,
  submittedUs: 0,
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

List<SchedUnit> _units(int n, int weightMs, {int from = 0}) => <SchedUnit>[
  for (int i = from; i < from + n; i++)
    SchedUnit(id: i, path: 'test/s${i}_test.dart', weightMs: weightMs),
];

/// A task on [node] that has been getting ready for [ranS] of [prepareS].
SchedRunning _getting(
  String task,
  String node,
  List<SchedUnit> units, {
  int ranS = 0,
  required int prepareS,
}) => SchedRunning(
  task: task,
  job: 'J',
  node: node,
  slot: 0,
  units: <int>[for (final SchedUnit u in units) u.id],
  memMb: 2000,
  startedUs: -ranS * 1000000,
  estMs: prepareS * 1000 + 60000,
  preparing: (estMs: prepareS * 1000, units: units),
);

List<SchedPlacement> _place(
  List<SchedNode> nodes,
  List<SchedJob> jobs,
  List<SchedRunning> running,
) => schedPlace(
  SchedWorld(nowUs: 0, nodes: nodes, jobs: jobs, running: running),
  extras: _c,
);

void main() {
  test('a slot long from ready books one unit, the lightest of its batch', () {
    final List<SchedUnit> units = <SchedUnit>[
      ..._units(40, 10000),
      ..._units(1, 1000, from: 40),
    ];
    List<SchedPlacement> on(int freshS) => _place(
      <SchedNode>[
        _node(
          'wight-win',
          freshPrepareMs: freshS * 1000,
          warm: const <int, String>{},
        ),
      ],
      <SchedJob>[_job(units)],
      const <SchedRunning>[],
    );
    expect(on(30).single.units.length, greaterThan(5));
    final SchedPlacement slow = on(300).single;
    expect(slow.units, hasLength(1));
    expect(slow.prepareMs, 300000);
    expect(slow.foreseen.length, greaterThan(5));
    expect(slow.estMs, greaterThan(300000));
  });

  test('a cloud machine nobody measured is taken to be slow', () {
    SchedNode n(String name) => _node(name, warm: const <int, String>{});
    expect(schedPrepareMs(n('codex-1'), 0, 'c'), kSchedCloudPrepareMs);
    expect(schedPrepareMs(n('mac'), 0, 'c'), kSchedColdPrepareMs);
  });

  group('what a slot that is not ready has booked', () {
    final List<SchedUnit> booked = _units(60, 2000);
    List<SchedPlacement> placed({
      int ranS = 0,
      int prepareS = 600,
      List<SchedUnit> pending = const <SchedUnit>[],
      String idle = 'linux',
      Map<int, String> warm = _warm,
      int? freshPrepareMs,
      SchedJobKind kind = SchedJobKind.test,
      List<SchedJob> others = const <SchedJob>[],
    }) => _place(
      <SchedNode>[
        _node('wight-win', warm: const <int, String>{}),
        _node(idle, warm: warm, freshPrepareMs: freshPrepareMs),
      ],
      <SchedJob>[_job(pending, running: 1, kind: kind), ...others],
      <SchedRunning>[
        _getting('t1', 'wight-win', booked, ranS: ranS, prepareS: prepareS),
      ],
    );

    test('goes to a slot that has nothing else to do', () {
      final SchedPlacement p = placed().single;
      expect(p.node, 'linux');
      expect(p.takenFrom, <String>{'t1'});
      expect(p.units, isNotEmpty);
      expect(p.duplicateOf, isNull);
    });

    test('for whatever machine, and once it is late too', () {
      expect(placed(idle: 'cloud-1').single.node, 'cloud-1');
      // 251 s, expected in 90: it may take as long again.
      expect(placed(ranS: 251, prepareS: 90).single.node, 'linux');
    });

    test('stays when it is ready soon, or the other is no sooner', () {
      final SchedUnit one = booked.first;
      expect(
        _place(
          <SchedNode>[
            _node('wight-win', warm: const <int, String>{}),
            _node('linux'),
          ],
          <SchedJob>[_job(const <SchedUnit>[], running: 1)],
          <SchedRunning>[
            _getting(
              't1',
              'wight-win',
              <SchedUnit>[one],
              ranS: 80,
              prepareS: 90,
            ),
          ],
        ),
        isEmpty,
      );
      expect(
        placed(warm: const <int, String>{}, freshPrepareMs: 900000),
        isEmpty,
      );
    });

    test('after what is pending, and not before another job that waits', () {
      final SchedPlacement p = placed(
        pending: _units(200, 2000, from: 100),
      ).single;
      expect(p.takenFrom, isEmpty);
      expect(p.units.every((int id) => id >= 100), isTrue);
      final List<SchedPlacement> other = placed(
        others: <SchedJob>[_job(_units(1, 1000, from: 500), id: 'K')],
      );
      expect(other.single.job, 'K');
    });

    test('is not a native suite\'s: that spares this machine', () {
      expect(placed(kind: SchedJobKind.native), isEmpty);
      expect(placed(kind: SchedJobKind.analyze).single.takenFrom, <String>{
        't1',
      });
    });
  });

  test('ready: a batch of what is left by then', () {
    final SchedUnit one = _units(1, 1000).single;
    List<int> run(int pending, {int others = 0}) => schedUnitsWhenReady(
      SchedWorld(
        nowUs: 0,
        nodes: <SchedNode>[
          _node('codex-1'),
          for (int i = 1; i <= others; i++) _node('cloud-$i'),
        ],
        jobs: <SchedJob>[
          _job(_units(pending, 2000, from: 10), running: others + 1),
        ],
        running: <SchedRunning>[
          _getting('t1', 'codex-1', <SchedUnit>[one], prepareS: 600),
          for (int i = 1; i <= others; i++)
            SchedRunning(
              task: 'o$i',
              job: 'J',
              node: 'cloud-$i',
              slot: 0,
              units: const <int>[999],
              memMb: 2000,
              startedUs: 0,
              estMs: 60000,
            ),
        ],
      ),
      't1',
      extras: _c,
    );
    expect(run(0), <int>[0]);
    expect(run(600).length, greaterThan(100));
    expect(run(600, others: 15).length, lessThan(30));
  });

  test('how long a slot may be at it', () {
    expect(schedPrepareLimit(90000), kSchedPrepareLeast);
    expect(schedPrepareLimit(900000), const Duration(minutes: 30));
    expect(
      schedPrepareLimit(900000, again: 1),
      const Duration(minutes: 60),
      reason: 'one that takes that long gets there in the end',
    );
  });

  test('the round of 2026-12-25, 17:39 on, replayed', () {
    final ({double doneMin, int waitedOn, double lastOther}) r = _Replay()
        .run();
    // ignore: avoid_print
    print(
      'replayed: done after ${r.doneMin.toStringAsFixed(1)} min, '
      'the machines without Codex after ${r.lastOther.toStringAsFixed(1)}; '
      'stopped while getting ready: ${r.waitedOn}',
    );
    // As it was: 27, the last 12 of them for the 572 files that Codex's
    // machines had; the others were done with the rest after 14.9.
    expect(r.doneMin, lessThan(17));
  });
}

/// The round from when the first Codex machine came: the batches that ran, as
/// weights, on the machines as they were, with the times they really took to
/// come and to get ready.
class _Replay {
  /// Files, average weight in ms, and whether only this machine may run them.
  static const List<(int, int, bool)> batches = <(int, int, bool)>[
    (86, 2804, false),
    (1, 113998, true),
    (259, 2115, false),
    (80, 2115, false),
    (76, 2047, false),
    (83, 2363, false),
    (109, 2620, false),
    (75, 2165, false),
    (85, 2182, false),
    (1, 47775, true),
    (70, 2718, false),
    (55, 2035, false),
    (111, 1954, false),
    (2, 7898, true),
    (2, 6750, true),
    (2, 6661, true),
    (126, 1685, false),
    (2, 6993, true),
    (2, 6994, true),
    (62, 1515, false),
    (59, 1560, false),
    (56, 1930, false),
    (2, 7071, true),
    (67, 2050, false),
    (64, 1612, false),
    (94, 1893, false),
    (95, 1651, false),
    (2, 6997, true),
    (66, 1657, false),
    (3, 10405, true),
    (135, 1771, false),
    (75, 1684, false),
    (4, 5215, true),
    (4, 7150, true),
    (4, 3765, true),
    (72, 1582, false),
    (177, 1564, false),
    (113, 1688, false),
    (69, 1780, false),
    (59, 2154, false),
    (60, 1775, false),
    (77, 1345, false),
    (75, 1856, false),
    (72, 1316, false),
    (61, 1552, false),
    (86, 1120, false),
    (64, 1477, false),
    (69, 1196, false),
    (126, 1493, false),
    (60, 1324, false),
    (125, 1333, false),
    (56, 1428, false),
    (51, 1621, false),
    (64, 1365, false),
    (76, 1212, false),
    (65, 1319, false),
    (55, 1490, false),
    (104, 1496, false),
    (45, 1862, false),
    (66, 1151, false),
    (66, 1327, false),
    (58, 1333, false),
    (52, 1537, false),
    (49, 1714, false),
    (79, 1722, false),
    (61, 1460, false),
    (34, 1526, false),
    (55, 1468, false),
    (40, 1549, false),
    (40, 1655, false),
    (61, 1388, false),
    (67, 1314, false),
    (50, 1556, false),
    (44, 1658, false),
    (67, 1096, false),
    (62, 1545, false),
    (17, 2304, false),
    (34, 1853, false),
    (63, 1395, false),
    (57, 1368, false),
    (11, 1598, false),
    (81, 1395, false),
    (52, 1461, false),
    (60, 1322, false),
    (28, 2188, false),
    (43, 1630, false),
    (10, 1971, false),
    (37, 1481, false),
    (43, 1457, false),
    (10, 1718, false),
    (52, 1334, false),
    (34, 1584, false),
    (27, 1672, false),
    (34, 1470, false),
    (22, 1850, false),
    (10, 1935, false),
    (24, 1795, false),
    (19, 1919, false),
    (1, 14913, true),
    (83, 3373, false), //
  ];

  /// Node, how long after the start it is free (or there).
  static const Map<String, int> freeS = <String, int>{
    'cloud-6': 376, 'cloud-8': 309, 'cloud-4': 203, 'cloud-10': 64, //
    'cloud-7': 94, 'cloud-9': 537, 'cloud-12': 61, 'cloud-11': 245,
    'cloud-15': 308, 'cloud-1': 239, 'cloud-2': 239, 'cloud-16': 236,
    'cloud-3': 101, 'cloud-5': 148,
    'self-linux': 10, 'self-mac': 141, 'wight-win': 211, 'local': 3,
    'codex-1': 0, 'codex-6': 58, 'codex-5': 58, 'codex-7': 58,
    'codex-8': 143, 'codex-2': 227, 'codex-3': 227, 'codex-4': 227,
  };

  /// How long getting ready really took.
  static const Map<String, int> readyS = <String, int>{
    'codex-1': 953, 'codex-6': 866, 'codex-5': 908, 'codex-7': 1090, //
    'codex-8': 1029, 'codex-2': 719, 'codex-3': 739, 'codex-4': 796,
  };

  static double speedOf(String n) => switch (n) {
    'self-linux' => 0.4,
    'self-mac' => 0.9,
    'wight-win' => 1.6,
    _ => n.startsWith('codex') ? 1.5 : 1,
  };
  static int overheadMsOf(String n) => switch (n) {
    'self-linux' || 'self-mac' => 6000,
    'local' => 0,
    'wight-win' => 50000,
    _ => n.startsWith('codex') ? 45000 : 25000,
  };

  ({double doneMin, int waitedOn, double lastOther}) run() {
    final List<SchedUnit> pending = <SchedUnit>[];
    for (final (int n, int ms, bool here) in batches) {
      for (int i = 0; i < n; i++) {
        pending.add(
          SchedUnit(
            id: pending.length,
            path: 'test/s${pending.length}_test.dart',
            weightMs: ms,
            platforms: here ? const <DistPlatform>{DistPlatform.windows} : null,
          ),
        );
      }
    }
    final Map<int, SchedUnit> all = <int, SchedUnit>{
      for (final SchedUnit u in pending) u.id: u,
    };
    final Map<String, _Sim> running = <String, _Sim>{};
    final Set<String> warm = <String>{};
    int seq = 0;
    int stopped = 0;
    int last = 0;
    int lastOther = 0;
    for (int s = 0; pending.isNotEmpty || running.isNotEmpty; s += 2) {
      if (s > 7200) fail('not done after two hours');
      SchedWorld world() => SchedWorld(
        nowUs: s * 1000000,
        nodes: <SchedNode>[
          for (final MapEntry<String, int> e in freeS.entries)
            SchedNode(
              name: e.key == 'local' ? kSchedLocalNode : e.key,
              platform: e.key == 'local' || e.key == 'wight-win'
                  ? DistPlatform.windows
                  : e.key == 'self-mac'
                  ? DistPlatform.macos
                  : DistPlatform.linux,
              capabilities: const <String>{},
              slots: 1,
              speed: speedOf(e.key),
              overheadMs: overheadMsOf(e.key),
              healthy: s >= e.value,
              flutterVersion: _flutter,
              cloud: SchedCloudProvider.ofNode(e.key) != null,
              warm: warm.contains(e.key) || !readyS.containsKey(e.key)
                  ? _warm
                  : const <int, String>{},
            ),
        ],
        jobs: <SchedJob>[
          _job(List<SchedUnit>.of(pending), running: running.length),
        ],
        running: <SchedRunning>[
          for (final _Sim t in running.values)
            SchedRunning(
              task: t.id,
              job: 'J',
              node: t.node,
              slot: 0,
              units: t.units,
              memMb: 2000,
              startedUs: t.fromS * 1000000,
              estMs: t.estMs,
              preparing: t.readyS == null
                  ? null
                  : (
                      estMs: t.prepareEstMs,
                      units: <SchedUnit>[
                        for (final int id in t.units) all[id]!,
                      ],
                    ),
            ),
        ],
      );
      int endS(String node, List<int> units) =>
          s +
          ((units.fold<int>(0, (int a, int id) => a + all[id]!.weightMs) *
                          speedOf(node) +
                      overheadMsOf(node)) /
                  1000)
              .ceil();
      for (final _Sim t in running.values.toList()) {
        if (t.readyS case final int at when at <= s) {
          final List<int> run = schedUnitsWhenReady(world(), t.id, extras: _c);
          warm.add(t.node);
          pending.removeWhere((SchedUnit u) => run.contains(u.id));
          pending.addAll(<SchedUnit>[
            for (final int id in t.units)
              if (!run.contains(id)) all[id]!,
          ]);
          t
            ..units = run
            ..readyS = null
            ..endS = endS(t.node, run)
            ..estMs = (endS(t.node, run) - t.fromS) * 1000;
        } else if (t.readyS == null && t.endS <= s) {
          running.remove(t.id);
          last = math.max(last, s);
          if (!t.node.startsWith('codex')) lastOther = math.max(lastOther, s);
        }
      }
      if (pending.isEmpty && running.isEmpty) break;
      for (final SchedPlacement p in schedPlace(world(), extras: _c)) {
        pending.removeWhere((SchedUnit u) => p.units.contains(u.id));
        for (final String from in p.takenFrom) {
          final _Sim t = running[from]!;
          t.units = <int>[
            for (final int id in t.units)
              if (!p.units.contains(id)) id,
          ];
          if (t.units.isEmpty) {
            stopped++;
            running.remove(from);
          }
        }
        final bool ready = p.prepareMs == 0;
        final String real = p.node == kSchedLocalNode ? 'local' : p.node;
        final _Sim t = _Sim('t${seq++}', p.node, List<int>.of(p.units), s)
          ..estMs = p.estMs
          ..prepareEstMs = p.prepareMs
          ..readyS = ready ? null : s + readyS[real]!
          ..endS = endS(real, p.units);
        running[t.id] = t;
      }
    }
    return (doneMin: last / 60, waitedOn: stopped, lastOther: lastOther / 60);
  }
}

class _Sim {
  _Sim(this.id, this.node, this.units, this.fromS);
  final String id;
  final String node;
  List<int> units;
  final int fromS;
  int estMs = 0;
  int prepareEstMs = 0;
  int? readyS;
  int endS = 0;
}
