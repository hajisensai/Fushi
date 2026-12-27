// What a node is kept off because it keeps getting it wrong on its own
// (BUG-6864). Automatic both ways: by the ledger of reds that turned out to be
// a machine's own (test_flow/dist_node_fault.dart) against what the node ran
// (tasks.jsonl), and by time.
//
// Three days to 2026-12-25: wight-win ran 2532 suites and was alone in 39
// reds, the four other machines together ran 194489 and were alone in 19. Of its suites that
// start processes 8.7% were red, of the others 0.3%; every other machine was
// at 0.1% or less with both. A tester there takes twice as long, but a test
// that starts a JVM took 62 s for 3.5 s here, against a 30 s limit. It had one
// slot and nearly always one batch, and a suite alone in its batch failed all
// the same: fewer batches at once would have changed nothing, so what is held
// back is the kind of suite.
//
//  - A suite: off a node that got it wrong for [kSchedWarySuiteRest], twice as
//    long with each further commit it got it wrong at.
//  - A class of suites -- those that start processes, or the others -- off a
//    node that got [kSchedWaryFaults] or more of them wrong at two commits or
//    more within [kSchedWaryWindow] and that is [kSchedWaryShare] or more of
//    those it ran: for [kSchedWaryClassRest] after the last one, twice as long
//    with each more, never over [kSchedWaryClassRestMax]. Then it gets them
//    again: one more wrong and it rests again; none, and what it runs right
//    outweighs the old ones, which run out of the window in the end.
//
// Only a preference: a unit that no other node may take now, or that waited
// [kSchedWaryWait] for one, goes there all the same (sched_policy.dart
// schedAvoidWary), and what comes of it is judged like anything else.
import 'dart:math' as math;

import '../test_flow/dist_fault_ledger.dart';
import 'sched_model.dart';

const Duration kSchedWarySuiteRest = Duration(hours: 24);
const Duration kSchedWarySuiteRestMax = Duration(days: 7);
const Duration kSchedWaryWindow = Duration(days: 7);
const Duration kSchedWaryClassRest = Duration(hours: 6);
const Duration kSchedWaryClassRestMax = Duration(hours: 48);

/// A unit that waited this long goes to whoever takes it: the other machine of
/// its platform may be full for hours, and a red there is run again anyway.
const Duration kSchedWaryWait = Duration(minutes: 20);
const int kSchedWaryFaults = 3;

/// How often the ledger is looked at.
const Duration kSchedWaryEvery = Duration(seconds: 10);

/// Ten times what the worst of the other machines had, a quarter of
/// wight-win's.
const double kSchedWaryShare = 0.02;

/// How far back the ledger is read.
const Duration kSchedWaryLedger = kDistFaultRepeatWindow;

/// The suites of one batch that came to a verdict, by class.
typedef SchedClassRuns = ({int atUs, int spawning, int plain});

/// What one node is kept off now.
class SchedNodeWary {
  const SchedNodeWary({
    this.suites = const <String>{},
    this.spawning,
    this.plain,
  });

  /// As distFaultSuite names them.
  final Set<String> suites;

  /// Why it gets no suite that starts processes; null: it does.
  final String? spawning;

  /// Why it gets no other suite.
  final String? plain;

  bool get idle => suites.isEmpty && spawning == null && plain == null;

  bool of(String suite, SchedUnit unit) =>
      suites.contains(suite) || (unit.spawns ? spawning : plain) != null;

  /// For the node's status line; '' with nothing held back.
  String get text => <String>[
    if (spawning != null) 'no suites that start processes ($spawning)',
    if (plain != null) 'no plain suites ($plain)',
    if (suites.isNotEmpty)
      'not ${suites.length} suite(s) only it got wrong '
          '(${(suites.toList()..sort()).take(3).join(', ')}'
          '${suites.length > 3 ? ', ...' : ''})',
  ].join('; ');
}

int _times(int doublings) => 1 << math.min(doublings, 20);

/// What a node is kept off as of [nowUs]: [faults] are the ledger's of it,
/// [runs] what it ran. See the file header.
SchedNodeWary schedNodeWary({
  required Iterable<DistNodeFault> faults,
  required Iterable<SchedClassRuns> runs,
  required int nowUs,
}) {
  final Map<String, List<DistNodeFault>> bySuite =
      <String, List<DistNodeFault>>{};
  for (final DistNodeFault f in faults) {
    (bySuite[f.suite] ??= <DistNodeFault>[]).add(f);
  }
  final Set<String> suites = <String>{
    for (final MapEntry<String, List<DistNodeFault>> e in bySuite.entries)
      if (_last(e.value) +
              math.min(
                kSchedWarySuiteRest.inMicroseconds *
                    _times(_commits(e.value) - 1),
                kSchedWarySuiteRestMax.inMicroseconds,
              ) >
          nowUs)
        e.key,
  };
  // Not from before it is known what the node ran: the share would be of
  // nothing.
  final int from = math.max(
    nowUs - kSchedWaryWindow.inMicroseconds,
    runs.fold<int>(nowUs, (int at, SchedClassRuns r) => math.min(at, r.atUs)),
  );
  String? held(bool spawning) {
    final List<DistNodeFault> wrong = <DistNodeFault>[
      for (final DistNodeFault f in faults)
        if (f.spawns == spawning && f.atUs >= from) f,
    ];
    if (wrong.length < kSchedWaryFaults || _commits(wrong) < 2) return null;
    int ran = 0;
    for (final SchedClassRuns r in runs) {
      if (r.atUs >= from) ran += spawning ? r.spawning : r.plain;
    }
    if (wrong.length < ran * kSchedWaryShare) return null;
    final int until =
        _last(wrong) +
        math.min(
          kSchedWaryClassRest.inMicroseconds *
              _times(wrong.length - kSchedWaryFaults),
          kSchedWaryClassRestMax.inMicroseconds,
        );
    if (until <= nowUs) return null;
    return '${wrong.length} of $ran wrong on its own in '
        '${kSchedWaryWindow.inDays} days, tried again in '
        '${((until - nowUs) / Duration.microsecondsPerHour).ceil()} h';
  }

  return SchedNodeWary(
    suites: suites,
    spawning: held(true),
    plain: held(false),
  );
}

int _last(List<DistNodeFault> faults) =>
    faults.fold<int>(0, (int at, DistNodeFault f) => math.max(at, f.atUs));

int _commits(List<DistNodeFault> faults) =>
    <String>{for (final DistNodeFault f in faults) f.commit}.length;
