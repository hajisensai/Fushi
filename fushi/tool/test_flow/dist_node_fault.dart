// When a red suite is the machine's own trouble and not the code's: the one
// rule (BUG-6861), used by the run that re-runs its red suites
// (sched/sched_dist_job.dart) and by the merge gate that reads what it left
// (test_flow/local_gate_baseline.dart).
//
// Why: a red on one machine whose re-run elsewhere was green stayed a new red
// of the merge gate, and a person ran the whole unit again until it was green
// -- 12 to 60 minutes each, five times on 2026-12-25, nearly always
// wight-win's (it ran 1.3% of the suites and had 67% of such reds). One lucky
// green was the bar then; this one is higher and costs a few suites' time.
//
// A red counts as the machine's own only when
//  1. no other run of the suite of that commit is red, on any machine and any
//     platform: one more red is a real red, whatever was green;
//  2. it is a test that failed: a suite that did not load or compile is red;
//  3. [DistRedKind.greens] further runs, each a batch of its own, on another
//     machine of the *same platform* passed every test that failed. On the
//     same platform, because a suite may take another branch or skip on
//     another one: a bug only Windows has is green on Linux every time. Passed,
//     not merely green: a skipped test shows nothing.
// Anything missing -- no second machine of the platform, a node whose platform
// is not known, a re-run that did not complete -- leaves the red as it is.
//
// The red is never dropped: the run's own verdict stays FAILED with its
// events kept, the gate lists it with the machine and what was green, and
// every such red goes into a ledger ([DistNodeFault]): a test that needs
// excusing again and again is named ([distRepeatedFaults]).
//
// What this cannot tell from the machine's trouble: a test the change made
// flaky that then passes [DistRedKind.greens] times in a row. The bar before
// it could not either, with one green; the ledger is what brings it up.
import 'dart:convert';
import 'dart:io';

import 'bounded_log.dart';
import 'dist_plan.dart' show DistPlatform;
import 'dist_results.dart';
import 'flutter_test_failure_filter.dart';
import 'suite_timings.dart' show matchKnownSuite;

/// How a suite failed, by what it takes to call it the machine's.
enum DistRedKind {
  /// It did not load or compile: the same source fails everywhere. Never.
  load(null),

  /// Which test of it failed is not known: its batch crashed or it never began
  /// (no error of a test of it), or an error is of no suite of its batch. A
  /// green run cannot be held against that. Never.
  unclear(null),

  /// A test said something is wrong: an expectation, an exception.
  assertion(3),

  /// Every error is a wait that ran out: what a slow machine does to a test.
  timeout(2);

  const DistRedKind(this.greens);

  /// How many green runs elsewhere clear it; null: none do.
  final int? greens;
}

/// One run of one suite that came to a verdict, as evidence.
class DistSuiteRun {
  const DistSuiteRun({
    required this.suite,
    required this.node,
    required this.platform,
    required this.batch,
    required this.ok,
    this.kind,
    this.failing = const <String>{},
    this.passed = const <String>{},
    this.error = '',
  });

  /// [suite]'s run in batch [r], which came to a verdict ([DistBatchResult
  /// .infraError] null).
  factory DistSuiteRun.of(
    DistBatchResult r,
    String suite, {
    required DistPlatform? platform,
  }) {
    final Set<String> files = r.files.toSet();
    final ({Set<String> passed, Set<String> skipped}) ended = _endedTests(
      r.lines,
      files,
      suite,
    );
    final Set<String> passed = ended.passed.difference(ended.skipped);
    // A record of a verdict with no events to show for it is no green.
    if (r.infraError == null && !redSuitesOf(r).contains(suite)) {
      return DistSuiteRun(
        suite: suite,
        node: r.worker,
        platform: platform,
        batch: r.batchId,
        ok: true,
        passed: passed,
      );
    }
    final List<FlutterTestErrorEvent> errors = <FlutterTestErrorEvent>[
      for (final FlutterTestErrorEvent e in r.summary.errors)
        if (matchKnownSuite(e.suitePath, files) == suite) e,
    ];
    final List<FlutterTestErrorEvent> stray = <FlutterTestErrorEvent>[
      for (final FlutterTestErrorEvent e in r.summary.errors)
        if (matchKnownSuite(e.suitePath, files) == null) e,
    ];
    final bool load = errors.followedBy(stray).any(_loads);
    return DistSuiteRun(
      suite: suite,
      node: r.worker,
      platform: platform,
      batch: r.batchId,
      ok: false,
      kind: load
          ? DistRedKind.load
          : errors.isEmpty ||
                stray.isNotEmpty ||
                r.missingSuites.contains(suite)
          ? DistRedKind.unclear
          : errors.every(
              (FlutterTestErrorEvent e) =>
                  e.error.trimLeft().startsWith('TimeoutException'),
            )
          ? DistRedKind.timeout
          : DistRedKind.assertion,
      failing: <String>{
        for (final FlutterTestErrorEvent e in errors) e.testName,
      },
      passed: passed,
      error: errors.isEmpty && stray.isEmpty
          ? '${r.failure}'
          : errors.followedBy(stray).first.error.trim().split('\n').first,
    );
  }

  /// What is known of [suite] from batch [r], which broke off (lost machine,
  /// ended at its limit, a load that stalled): red when a test of it had
  /// failed by then, else null -- it says nothing, least of all green.
  static DistSuiteRun? brokenOff(
    DistBatchResult r,
    String suite, {
    required DistPlatform? platform,
  }) {
    final Set<String> files = r.files.toSet();
    final List<FlutterTestErrorEvent> errors = <FlutterTestErrorEvent>[
      for (final FlutterTestErrorEvent e in r.summary.errors)
        // A tester that went away reads like a suite that does not load.
        if (matchKnownSuite(e.suitePath, files) == suite && !_loads(e)) e,
    ];
    if (errors.isEmpty) return null;
    return DistSuiteRun(
      suite: suite,
      node: r.worker,
      platform: platform,
      batch: r.batchId,
      ok: false,
      kind: DistRedKind.unclear,
      failing: <String>{
        for (final FlutterTestErrorEvent e in errors) e.testName,
      },
      error: errors.first.error.trim().split('\n').first,
    );
  }

  final String suite;
  final String node;

  /// Of [node]; null when not known, which is evidence of nothing.
  final DistPlatform? platform;

  /// The batch it ran in: two runs of one batch are not independent.
  final int batch;
  final bool ok;

  /// Red only.
  final DistRedKind? kind;

  /// The tests with an error, by their full names.
  final Set<String> failing;

  /// The tests that ran to a success, skipped ones left out.
  final Set<String> passed;

  /// The first line of the first error.
  final String error;
}

bool _loads(FlutterTestErrorEvent e) =>
    e.testName.startsWith('loading ') ||
    e.testName.startsWith('compiling ') ||
    e.testName == '<load error>';

/// The suites of [r] that are red ([failedSuitesOf]), or all of them when some
/// error is of no suite of it.
Set<String> redSuitesOf(DistBatchResult r) {
  if (r.infraError != null || r.failure == null) return const <String>{};
  final Set<String> files = r.files.toSet();
  return r.summary.errors.any(
        (FlutterTestErrorEvent e) =>
            matchKnownSuite(e.suitePath, files) == null,
      )
      ? files
      : failedSuitesOf(r).toSet();
}

({Set<String> passed, Set<String> skipped}) _endedTests(
  List<String> lines,
  Set<String> files,
  String suite,
) {
  final Set<String> passed = <String>{};
  final Set<String> skipped = <String>{};
  for (final List<String> run in splitEventRuns(lines)) {
    final Set<int> suites = <int>{};
    final Map<int, String> names = <int, String>{};
    for (final String line in run) {
      if (!line.startsWith('{')) continue;
      final Object? event;
      try {
        event = jsonDecode(line);
      } on FormatException {
        continue;
      }
      switch (event) {
        case {
          'type': 'suite',
          'suite': {'id': final int id, 'path': final String path},
        }:
          if (matchKnownSuite(path, files) == suite) suites.add(id);
        case {
          'type': 'testStart',
          'test': {
            'id': final int id,
            'suiteID': final int of,
            'name': final String name,
          },
        }:
          if (suites.contains(of)) names[id] = name;
        case {'type': 'testDone', 'testID': final int id}:
          final String? name = names[id];
          if (name == null || name.startsWith('loading ')) continue;
          if (event['result'] != 'success') continue;
          (event['skipped'] == true ? skipped : passed).add(name);
      }
    }
  }
  return (passed: passed, skipped: skipped);
}

/// What the other runs of a red suite make of it ([judgeNodeRed]).
class DistNodeVerdict {
  const DistNodeVerdict({
    required this.nodeOnly,
    required this.why,
    this.greens = const <DistSuiteRun>[],
    this.open = false,
  });

  /// The machine's own trouble; false: red.
  final bool nodeOnly;
  final String why;

  /// The runs that count for it.
  final List<DistSuiteRun> greens;

  /// Not settled: one more run could still clear it.
  final bool open;
}

/// Whether [red] is its machine's own trouble, by [others]: every other run of
/// that suite of that commit which came to a verdict, except green first runs.
/// See the file header for the rule.
DistNodeVerdict judgeNodeRed(DistSuiteRun red, Iterable<DistSuiteRun> others) {
  final Set<String> redToo = <String>{
    for (final DistSuiteRun o in others)
      if (!o.ok) o.node,
  };
  if (redToo.isNotEmpty) {
    return DistNodeVerdict(
      nodeOnly: false,
      why: 'red on ${red.node} and again on ${redToo.join(', ')}',
    );
  }
  final int? needed = (red.kind ?? DistRedKind.unclear).greens;
  if (needed == null || red.failing.isEmpty) {
    return DistNodeVerdict(
      nodeOnly: false,
      why:
          '${red.kind == DistRedKind.load ? 'the suite did not load' : 'which test failed is not known'} '
          'on ${red.node}: no green elsewhere clears it',
    );
  }
  final DistPlatform? platform = red.platform;
  if (platform == null) {
    return DistNodeVerdict(
      nodeOnly: false,
      why: 'the platform of ${red.node} is not known',
    );
  }
  final Set<int> batches = <int>{};
  final List<DistSuiteRun> greens = <DistSuiteRun>[
    for (final DistSuiteRun o in others)
      if (o.node != red.node &&
          o.platform == platform &&
          o.passed.isNotEmpty &&
          o.passed.containsAll(red.failing) &&
          batches.add(o.batch))
        o,
  ];
  final String on = greens.isEmpty
      ? ''
      : ' (${greens.map((DistSuiteRun g) => g.node).join(', ')})';
  final String what = 'on another ${platform.name} machine';
  if (greens.length < needed) {
    return DistNodeVerdict(
      nodeOnly: false,
      open: true,
      greens: greens,
      why:
          '${red.kind!.name} on ${red.node}, ${greens.length} of the $needed '
          'green runs $what it takes$on',
    );
  }
  return DistNodeVerdict(
    nodeOnly: true,
    greens: greens,
    why:
        'only on ${red.node}: ${red.kind!.name}, then green '
        '${greens.length} times $what$on',
  );
}

// ---- the ledger ------------------------------------------------------------

/// The ledger's name under the machine's heavy state directory.
const String kDistNodeFaultsFile = 'node_faults.jsonl';

/// One red called its machine's own trouble.
class DistNodeFault {
  const DistNodeFault({
    required this.atUs,
    required this.commit,
    required this.suite,
    required this.node,
    required this.kind,
    required this.error,
    required this.greenOn,
    required this.spawns,
  });

  final int atUs;
  final String commit;

  /// As [distFaultSuite] names it.
  final String suite;
  final String node;
  final String kind;
  final String error;
  final List<String> greenOn;

  /// The suite starts processes (sched/sched_model.dart SchedUnit.spawns).
  final bool spawns;

  Map<String, Object?> toJson() => <String, Object?>{
    'atUs': atUs,
    'commit': commit,
    'suite': suite,
    'node': node,
    'kind': kind,
    'error': error,
    'greenOn': greenOn,
    if (spawns) 'spawns': true,
  };

  static DistNodeFault? fromJson(Object? j) => switch (j) {
    {
      'atUs': final int atUs,
      'commit': final String commit,
      'suite': final String suite,
      'node': final String node,
    } =>
      DistNodeFault(
        atUs: atUs,
        commit: commit,
        suite: suite,
        node: node,
        kind: '${j['kind']}',
        error: '${j['error'] ?? ''}',
        greenOn: <String>[
          if (j['greenOn'] case final List<Object?> on)
            for (final Object? n in on) '$n',
        ],
        spawns: j['spawns'] == true,
      ),
    _ => null,
  };
}

/// [path] of [package] (`fushi`, `packages/<name>`) as the ledger names it.
String distFaultSuite(String package, String path) =>
    package == 'fushi' ? path : '$package/$path';

void appendNodeFaults(File ledger, Iterable<DistNodeFault> faults) {
  final String text = <String>[
    for (final DistNodeFault f in faults) '${jsonEncode(f.toJson())}\n',
  ].join();
  if (text.isEmpty) return;
  ledger.parent.createSync(recursive: true);
  appendBoundedLog(ledger, text);
}

/// The faults of [ledger] at or after [sinceUs]; a line that cannot be read is
/// skipped, a missing ledger is none.
List<DistNodeFault> readNodeFaults(File ledger, {required int sinceUs}) {
  final List<String> lines;
  try {
    lines = const LineSplitter().convert(
      utf8.decode(ledger.readAsBytesSync(), allowMalformed: true),
    );
  } on FileSystemException {
    return const <DistNodeFault>[];
  }
  return <DistNodeFault>[
    for (final String line in lines)
      if (_faultOf(line) case final DistNodeFault f when f.atUs >= sinceUs) f,
  ];
}

DistNodeFault? _faultOf(String line) {
  try {
    return DistNodeFault.fromJson(jsonDecode(line));
  } on FormatException {
    return null;
  }
}

/// How far back a test's faults count as repeated.
const Duration kDistFaultRepeatWindow = Duration(days: 14);

/// The commits a suite has to have been excused at to be named when it was
/// one machine every time. On a second machine it is named at once.
const int kDistFaultRepeats = 3;

/// What [faults] say of tests that need excusing again and again, one line per
/// suite, worst first: wrong on several machines, it is the test that is
/// unstable; on one only, the machine.
List<String> distRepeatedFaults(Iterable<DistNodeFault> faults) {
  final Map<String, List<DistNodeFault>> bySuite =
      <String, List<DistNodeFault>>{};
  for (final DistNodeFault f in faults) {
    (bySuite[f.suite] ??= <DistNodeFault>[]).add(f);
  }
  final List<({int commits, String line})> out = <({int commits, String line})>[
    for (final MapEntry<String, List<DistNodeFault>> e in bySuite.entries)
      if (<String>{for (final DistNodeFault f in e.value) f.node}.toList()
          case final List<String> nodes)
        if (<String>{for (final DistNodeFault f in e.value) f.commit}.length
            case final int commits
            when nodes.length > 1 || commits >= kDistFaultRepeats)
          (
            commits: commits,
            line:
                '${e.key}: excused at $commits commit(s) in '
                '${kDistFaultRepeatWindow.inDays} days, on ${nodes.join(', ')} '
                '(last: ${e.value.last.error})'
                '${nodes.length > 1 ? ' -- unstable: register a BUG and fix the test' : ' -- that machine cannot run it as written: fix the test or say what it needs'}',
          ),
  ]..sort((a, b) => b.commits.compareTo(a.commits));
  return <String>[for (final e in out) e.line];
}
