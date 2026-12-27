// What a node is kept off for getting it wrong on its own
// (tool/sched/sched_node_wary.dart, BUG-6864).
import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_node_wary.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/test_flow/dist_fault_ledger.dart';
import '../../tool/test_flow/dist_plan.dart' show DistPlatform;

const int _hour = Duration.microsecondsPerHour;
const int _now = 1000 * _hour;

DistNodeFault _fault(
  String suite,
  double hoursAgo, {
  String? commit,
  bool spawns = true,
}) => DistNodeFault(
  atUs: _now - (hoursAgo * _hour).round(),
  commit: commit ?? '$suite@$hoursAgo',
  suite: suite,
  node: 'wight-win',
  kind: 'timeout',
  error: 'x',
  greenOn: const <String>['local'],
  spawns: spawns,
);

SchedNodeWary _wary(
  List<DistNodeFault> faults, {
  int spawning = 30,
  int plain = 300,
  int inHours = 0,
}) => schedNodeWary(
  faults: faults,
  runs: <SchedClassRuns>[
    (atUs: _now - 100 * _hour, spawning: 0, plain: 0),
    (atUs: _now - _hour, spawning: spawning, plain: plain),
  ],
  nowUs: _now + inHours * _hour,
);

SchedNode _node(
  String name, {
  DistPlatform platform = DistPlatform.windows,
  bool healthy = true,
}) => SchedNode(
  name: name,
  platform: platform,
  capabilities: const <String>{},
  slots: 1,
  healthy: healthy,
  unhealthyWhy: healthy ? null : 'off',
  flutterVersion: '3.50.0',
);

void main() {
  const SchedUnit spawning = SchedUnit(
    id: 1,
    path: 'test/s_test.dart',
    weightMs: 1,
    spawns: true,
  );
  const SchedUnit plain = SchedUnit(
    id: 2,
    path: 'test/p_test.dart',
    weightMs: 1,
    platforms: <DistPlatform>{DistPlatform.windows},
  );

  test('a suite rests for a day, twice as long for a second commit', () {
    final List<DistNodeFault> one = <DistNodeFault>[_fault('a', 1)];
    expect(_wary(one).suites, <String>{'a'});
    expect(_wary(one, inHours: 24).suites, isEmpty);
    final List<DistNodeFault> two = <DistNodeFault>[_fault('a', 30), ...one];
    expect(_wary(two, inHours: 24).suites, <String>{'a'});
    expect(_wary(two, inHours: 48).suites, isEmpty);
  });

  test('a class rests once it is often wrong, comes back by itself, and rests '
      'longer when it is wrong again', () {
    final List<DistNodeFault> three = <DistNodeFault>[
      _fault('a', 3),
      _fault('b', 2),
      _fault('c', 1),
    ];
    expect(_wary(three.sublist(1)).spawning, isNull, reason: 'two are few');
    expect(_wary(three).spawning, contains('3 of 30 wrong'));
    expect(_wary(three).plain, isNull);
    expect(
      _wary(three, spawning: 1000).spawning,
      isNull,
      reason: '0.3% is what any machine has',
    );
    expect(_wary(three, inHours: 5).spawning, isNull, reason: 'its turn again');
    final List<DistNodeFault> four = <DistNodeFault>[...three, _fault('d', -5)];
    expect(_wary(four, inHours: 6 + 5).spawning, isNotNull);
    expect(_wary(four, inHours: 12 + 5).spawning, isNull);
    expect(
      _wary(<DistNodeFault>[
        for (final String s in <String>['a', 'b', 'c'])
          _fault(s, 1, commit: 'same'),
      ]).spawning,
      isNull,
      reason: 'one commit may have broken it',
    );
  });

  test('one that never gets better is tried every two days, one that did is '
      'back for good', () {
    List<DistNodeFault> often(int n) => <DistNodeFault>[
      for (int i = 0; i < n; i++) _fault('s$i', 1.0 + i),
    ];
    final List<DistNodeFault> ten = often(10);
    expect(_wary(ten, spawning: 100, inHours: 46).spawning, isNotNull);
    expect(_wary(ten, spawning: 100, inHours: 47).spawning, isNull);
    expect(
      _wary(ten, spawning: 501).spawning,
      isNull,
      reason: 'what it runs right outweighs them',
    );
  });

  test('nothing is held back by faults of before its runs were counted', () {
    final List<DistNodeFault> three = <DistNodeFault>[
      for (final String s in <String>['a', 'b', 'c']) _fault(s, 3),
    ];
    for (final List<SchedClassRuns> runs in <List<SchedClassRuns>>[
      const <SchedClassRuns>[],
      <SchedClassRuns>[(atUs: _now - _hour, spawning: 1, plain: 0)],
    ]) {
      expect(
        schedNodeWary(faults: three, runs: runs, nowUs: _now).spawning,
        isNull,
      );
    }
  });

  test('a second copy of what runs already never goes there', () {
    const SchedJob job = SchedJob(
      id: 'j',
      session: 's',
      kind: SchedJobKind.test,
      submittedUs: 0,
      pending: <SchedUnit>[],
      runningUnits: <SchedUnit>[spawning, plain],
      remoteAllowed: true,
      memMb: 1,
      capMb: 1,
    );
    expect(
      schedAvoidWary(job, <SchedNode>[
        _node('wight-win'),
      ], (SchedNode n, SchedUnit u) => u.spawns),
      <String, Set<int>>{
        'wight-win': <int>{1},
      },
    );
  });

  test('what a slot getting ready has booked is not taken from it by a node '
      'that gets it wrong; its own booking it keeps', () {
    const SchedJob job = SchedJob(
      id: 'j',
      session: 's',
      kind: SchedJobKind.test,
      submittedUs: 0,
      pending: <SchedUnit>[],
      remoteAllowed: true,
      flutterVersion: '3.50.0',
      memMb: 1,
      capMb: 1,
    );
    Map<String, Set<int>> avoid(String holder) => schedAvoidWary(
      job,
      <SchedNode>[_node('wight-win'), _node('win-2')],
      (SchedNode n, SchedUnit u) => n.name == 'wight-win' && u.spawns,
      booked: <({String node, SchedUnit unit})>[
        (node: holder, unit: spawning),
        (node: holder, unit: plain),
      ],
    );
    expect(avoid('win-2'), <String, Set<int>>{
      'wight-win': <int>{spawning.id},
    });
    expect(avoid('wight-win'), isEmpty);
  });

  test('a unit is kept off only while another node may take it', () {
    const SchedJob job = SchedJob(
      id: 'j',
      session: 's',
      kind: SchedJobKind.test,
      submittedUs: 0,
      pending: <SchedUnit>[spawning, plain],
      remoteAllowed: true,
      flutterVersion: '3.50.0',
      memMb: 1,
      capMb: 1,
      avoid: <String, Set<int>>{
        'self-mac': <int>{2},
      },
    );
    final SchedNodeWary w = _wary(<DistNodeFault>[
      _fault(plain.path, 1, spawns: false),
      _fault('b', 2),
      _fault('c', 3),
      _fault('d', 4),
    ]);
    Map<String, Set<int>> avoid(List<SchedNode> others) => schedAvoidWary(
      job,
      <SchedNode>[_node('wight-win'), ...others],
      (SchedNode n, SchedUnit u) => n.name == 'wight-win' && w.of(u.path, u),
    );
    expect(avoid(<SchedNode>[_node('local')])['wight-win'], <int>{1, 2});
    expect(
      avoid(<SchedNode>[
        _node('self-linux', platform: DistPlatform.linux),
      ])['wight-win'],
      <int>{1},
      reason: 'only Windows runs the other',
    );
    expect(
      avoid(<SchedNode>[_node('win-2', healthy: false)])['wight-win'],
      isNull,
      reason: 'a machine that is off takes nothing over',
    );
    expect(avoid(const <SchedNode>[]), <String, Set<int>>{
      'self-mac': <int>{2},
    });
  });
}
