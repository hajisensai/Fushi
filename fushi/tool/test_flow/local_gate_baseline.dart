// The merge gate's baseline: which reds of a commit are new, and which the
// merge base already had (tool/local_gate.dart, 2026-12-08).
//
// Why: `gate`, develop's one required status, was "every item green". With 17
// suites red on develop itself no integration PR could get it, and neither
// could the PRs fixing those reds -- the same reds blocked them (#5013: one
// gate run of 356 minutes, 12931 tests, 22 red suites of which 17 were
// develop's). The contract is now "the change brings no new red": a red the
// merge base has as well is pre-existing, it does not block, but it is listed
// and has to be on the books (an open BUG file names it, [GateBugRegistry]).
//
// What counts as the same red (a new red must never pass as pre-existing):
//  - tests / packages: per failing *test*, not per suite. A suite red at the
//    head is re-run at the merge base on the node it was red on (dist_test
//    --workers=<node>), so a node's own trouble is compared with the same
//    node and a red the head's code causes cannot hide behind a different
//    node's red. A red that the head passes on another node is never
//    pre-existing, however the merge base fares on that node: it is not
//    develop's red to register. It is the machine's own ([GateRedKind
//    .machine]: listed, not blocking) when dist_node_fault.dart says so --
//    never red again, and green often enough on other machines of the same
//    platform -- and new otherwise (a flake, or not shown). One of a suite
//    that never started or a batch that crashed is never pre-existing either.
//    A failing test of
//    the head is pre-existing only when the same test fails at the merge
//    base on that node; a suite that does not exist at
//    the merge base, a merge-base run that did not complete, or a failure that
//    cannot be pinned to a test is new. A suite that fails to load is compared
//    by its compile errors (paths and line numbers left out), so a new compile
//    error in a suite that already failed to load is still new.
//  - analyze: per diagnostic (severity, file, rule, message; not the line,
//    which moves with every edit above it), as a multiset: one more of the
//    same diagnostic than the merge base has is new. The merge base is
//    analyzed on the node the head was (dist_test --workers=<node>).
//
// The blind spot, by design: a failing test is matched by its full name
// only (suite + group / test name, [gateTestKey]; a suite that does not
// load: by its compile errors), not by how it fails. A
// test that fails at the merge base and fails at the head *in another way*
// (another assertion, another exception -- the change broke it further)
// passes as pre-existing. Comparing failure messages instead would turn
// every message that carries a path, a time or an address into a new red;
// what keeps this honest is the register: every pre-existing red must be
// named by an open BUG file, so the test stays on the books until fixed.
//
// Pure apart from reading a dist_test output directory; unit-tested in
// test/tools/local_gate_baseline_test.dart.
import 'dart:convert';
import 'dart:io';

import '../../../tool/bug.dart' as bug;
import 'dist_node_fault.dart';
import 'dist_plan.dart' show DistPlatform, distTestFilterActive;
import 'dist_results.dart';
import 'flutter_test_failure_filter.dart';
import 'suite_timings.dart';

/// The key of a failure that cannot be pinned to a test of its suite (the
/// batch crashed before any error event): never pre-existing.
const String kGateUnattributedFailure = '<unattributed batch failure>';

/// The key of a suite that produced no events at all in its batch.
const String kGateNoEvents = '<no events>';

/// One suite's fair run (a batch that ran to a verdict, not an infrastructure
/// failure) in a dist_test output directory.
class GateSuiteRun {
  const GateSuiteRun({
    required this.suite,
    required this.node,
    required this.ok,
    this.failing = const <String>{},
    this.evidence,
  });

  final String suite;
  final String node;
  final bool ok;

  /// The failing tests ([gateTestKey]); empty when [ok].
  final Set<String> failing;

  /// A red run or a re-run as judgeNodeRed takes it.
  final DistSuiteRun? evidence;
}

/// What a dist_test test run left in its output directory (`batches.jsonl`,
/// `batch-<n>.<node>.jsonl` / `rerun-<n>.<node>.jsonl`, `run.log`).
class GateDistRun {
  const GateDistRun({
    required this.suites,
    required this.reruns,
    required this.noFairRun,
    required this.leftToCi,
    this.unplaceable = const <String>{},
    this.unservedCopies = const <String>{},
    this.unretried = const <String>{},
    this.redRuns = const <String, List<GateSuiteRun>>{},
    this.priorReds = const <String, List<GateSuiteRun>>{},
  });

  /// Suites with a fair first (or retried) run. One that runs on two platforms
  /// has one of each: a red of either is what is kept.
  final Map<String, GateSuiteRun> suites;

  /// The re-runs dist_test made of red suites on another node.
  final Map<String, List<GateSuiteRun>> reruns;

  /// Every red first (or retried) run of a suite: [suites] keeps one, and a
  /// suite that runs on two platforms can be red on both.
  final Map<String, List<GateSuiteRun>> redRuns;

  /// Runs of a suite at this commit that were red too and are no result here:
  /// one that broke off after a test had failed, a second copy of a batch, one
  /// of a run this one stands
  /// in for ([replaced]). They only ever speak against a machine's fault.
  final Map<String, List<GateSuiteRun>> priorReds;

  /// Whether [red], one of [this.red], is its machine's own trouble
  /// (dist_node_fault.dart), and why (not).
  DistNodeVerdict judgeNode(GateSuiteRun red) {
    final DistSuiteRun? run = red.evidence;
    final List<GateSuiteRun> others = <GateSuiteRun>[
      ...?reruns[red.suite],
      ...?priorReds[red.suite],
      for (final GateSuiteRun o in redRuns[red.suite] ?? const <GateSuiteRun>[])
        if (!identical(o, red)) o,
    ];
    // The journal and the events have to agree on what each run was.
    if (run == null ||
        run.ok ||
        others.any((GateSuiteRun o) => o.evidence?.ok != o.ok)) {
      return const DistNodeVerdict(nodeOnly: false, why: 'no record to go by');
    }
    return judgeNodeRed(run, <DistSuiteRun>[
      for (final GateSuiteRun o in others) o.evidence!,
    ]);
  }

  /// Suites whose every run was an infrastructure failure / lost.
  final Set<String> noFairRun;

  /// Suites no configured node can run (left to the hosted CI).
  final Set<String> leftToCi;

  /// Suites the scheduler handed back unrun for any other reason (a node
  /// exists but may not / could not run them): not run, so not comparable.
  final Set<String> unplaceable;

  /// Those of [unplaceable] green on one platform whose copy for another that
  /// is not Linux no machine was free for. GitHub's own shards run on Linux
  /// only and never have that copy, so it does not keep a unit that stands
  /// for one of them from counting (BUG-6900).
  final Set<String> unservedCopies;

  /// Suites with a first run that came to nothing and no fair retry of it:
  /// what fair run they have can be of the other platform they run on (or of a
  /// second copy of that run; not told apart here).
  final Set<String> unretried;

  /// Suites that ran and were red.
  List<GateSuiteRun> get red => <GateSuiteRun>[
    for (final GateSuiteRun r in suites.values)
      if (!r.ok) r,
  ]..sort((GateSuiteRun a, GateSuiteRun b) => a.suite.compareTo(b.suite));

  /// [requested] suites that got neither a fair run nor are left to CI: when
  /// any, the run cannot be compared with a baseline at all.
  List<String> unaccounted(Iterable<String> requested) => <String>[
    for (final String s in requested)
      if (!suites.containsKey(s) && !leftToCi.contains(s)) s,
  ];

  /// This run with [later], a second run of the suites [again], in place of
  /// what it said about those; what was red in it stays on record
  /// ([priorReds]).
  GateDistRun replaced(Set<String> again, GateDistRun later) => GateDistRun(
    suites: <String, GateSuiteRun>{
      for (final MapEntry<String, GateSuiteRun> e in suites.entries)
        if (!again.contains(e.key)) e.key: e.value,
      ...later.suites,
    },
    reruns: <String, List<GateSuiteRun>>{
      for (final MapEntry<String, List<GateSuiteRun>> e in reruns.entries)
        if (!again.contains(e.key)) e.key: e.value,
      ...later.reruns,
    },
    noFairRun: <String>{...noFairRun.difference(again), ...later.noFairRun},
    leftToCi: <String>{...leftToCi.difference(again), ...later.leftToCi},
    unplaceable: <String>{
      ...unplaceable.difference(again),
      ...later.unplaceable,
      // Had a node the first time: none now is no pass.
      ...later.leftToCi.intersection(again).difference(leftToCi),
    },
    unservedCopies: <String>{
      ...unservedCopies.difference(again),
      ...later.unservedCopies,
    },
    unretried: <String>{...unretried.difference(again), ...later.unretried},
    redRuns: <String, List<GateSuiteRun>>{
      for (final MapEntry<String, List<GateSuiteRun>> e in redRuns.entries)
        if (!again.contains(e.key)) e.key: e.value,
      ...later.redRuns,
    },
    priorReds: <String, List<GateSuiteRun>>{
      for (final String s in <String>{
        ...priorReds.keys,
        ...later.priorReds.keys,
        ...again,
      })
        s: <GateSuiteRun>[
          ...?priorReds[s],
          ...?later.priorReds[s],
          if (again.contains(s)) ...<GateSuiteRun>[
            ...?redRuns[s],
            for (final GateSuiteRun r in reruns[s] ?? const <GateSuiteRun>[])
              if (!r.ok) r,
          ],
        ],
    },
  );
}

final RegExp _leftToCiLine = RegExp(
  r'NO WORKER CAN RUN: (\S+) needs .*\(left to CI, which runs on Linux\)',
);

final RegExp _unplacedLine = RegExp(
  r'NO WORKER (?:CAN RUN|AVAILABLE): (\S+) needs (.*)$',
  multiLine: true,
);

final RegExp _busyCopyLine = RegExp(
  r'NO WORKER AVAILABLE: (\S+) needs (?:macos|windows)[+:]',
);

/// Reads the output directory [dir] of a dist_test test run; [filtered] as
/// the run's `--name` / `--tags` / `--exclude-tags` made it
/// ([distTestFilterActive]).
GateDistRun readGateDistRun(Directory dir, {required bool filtered}) {
  final Map<String, GateSuiteRun> suites = <String, GateSuiteRun>{};
  final Map<String, List<GateSuiteRun>> reruns = <String, List<GateSuiteRun>>{};
  final Map<String, List<GateSuiteRun>> redRuns =
      <String, List<GateSuiteRun>>{};
  final Map<String, List<GateSuiteRun>> priorReds =
      <String, List<GateSuiteRun>>{};
  final Set<String> infra = <String>{};
  // First runs that came to nothing, less the fair retries since.
  final Map<String, int> owed = <String, int>{};
  final File batches = File('${dir.path}/batches.jsonl');
  final List<String> entries = batches.existsSync()
      ? batches.readAsLinesSync()
      : const <String>[];
  for (final String line in entries) {
    if (line.trim().isEmpty) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      continue;
    }
    if (decoded is! Map<String, Object?>) continue;
    final String outcome = '${decoded['outcome']}';
    final String purpose = '${decoded['purpose']}';
    final String node = '${decoded['node']}';
    final DistPlatform? platform = DistPlatform.values
        .asNameMap()['${decoded['platform']}'];
    final Object? batch = decoded['batch'];
    final List<String> paths = <String>[
      for (final Object? p
          in (decoded['paths'] as List<Object?>? ?? <Object?>[]))
        '$p',
    ];
    if (outcome == kDistSettled) {
      // Never for a suite without a fair run in this journal.
      for (final String p in paths) {
        if (suites.containsKey(p)) owed[p] = (owed[p] ?? 0) - 1;
      }
      continue;
    }
    final bool rerun = purpose == 'rerun';
    final int? exitCode = decoded['exitCode'] as int?;
    final int? ms = decoded['ms'] as int?;
    DistBatchResult read() {
      final File events = File(
        '${dir.path}/${rerun ? 'rerun' : 'batch'}-$batch.$node.jsonl',
      );
      return DistBatchResult(
        batchId: batch is int ? batch : -1,
        worker: node,
        files: paths,
        exitCode: exitCode ?? -1,
        lines: events.existsSync()
            ? events.readAsLinesSync()
            : const <String>[],
        elapsed: Duration(milliseconds: ms ?? 0),
        filtered: filtered,
      );
    }

    if (outcome != 'ok' && outcome != 'failed') {
      final DistBatchResult r = read();
      for (final String path in paths) {
        if (DistSuiteRun.brokenOff(r, path, platform: platform)
            case final DistSuiteRun run) {
          (priorReds[path] ??= <GateSuiteRun>[]).add(
            GateSuiteRun(
              suite: path,
              node: node,
              ok: false,
              failing: failingTestKeys(r, path),
              evidence: run,
            ),
          );
        }
      }
      // A second copy of units that have their result.
      if (outcome == 'ignored') continue;
      if (!rerun) {
        infra.addAll(paths);
        if (purpose == 'first') {
          for (final String p in paths) {
            owed[p] = (owed[p] ?? 0) + 1;
          }
        }
      }
      continue;
    }
    final DistBatchResult r = read();
    // The journal's outcome is the scheduler's verdict on the batch; the
    // event stream is read for which suite / test failed.
    final Set<String> failed = outcome == 'ok'
        ? <String>{}
        : failedSuitesOf(r).toSet();
    if (outcome == 'failed' &&
        (failed.isEmpty ||
            r.summary.errors.any(
              (FlutterTestErrorEvent e) =>
                  matchKnownSuite(e.suitePath, paths.toSet()) == null,
            ))) {
      // Red, and not known of which suite: of any.
      failed.addAll(paths);
    }
    if (purpose == 'retry' || purpose == 'recovered') {
      for (final String p in paths) {
        owed[p] = (owed[p] ?? 0) - 1;
      }
    }
    for (final String path in paths) {
      final bool ok = !failed.contains(path);
      final GateSuiteRun run = GateSuiteRun(
        suite: path,
        node: node,
        ok: ok,
        failing: ok ? const <String>{} : failingTestKeys(r, path),
        evidence: ok && !rerun
            ? null
            : DistSuiteRun.of(r, path, platform: platform),
      );
      if (!ok && !rerun) (redRuns[path] ??= <GateSuiteRun>[]).add(run);
      if (rerun) {
        reruns.putIfAbsent(path, () => <GateSuiteRun>[]).add(run);
      } else if (suites[path]?.ok ?? true) {
        suites[path] = run;
      }
    }
  }
  final File log = File('${dir.path}/run.log');
  final String text = log.existsSync() ? log.readAsStringSync() : '';
  final Set<String> leftToCi = <String>{
    for (final RegExpMatch m in _leftToCiLine.allMatches(text)) m.group(1)!,
  };
  final Set<String> unplaceable = <String>{
    for (final RegExpMatch m in _unplacedLine.allMatches(text))
      if (!leftToCi.contains(m.group(1))) m.group(1)!,
  };
  final Set<String> owing = <String>{
    for (final MapEntry<String, int> e in owed.entries)
      if (e.value > 0) e.key,
  };
  // One that no machine can run at all is no passing shortage.
  final Set<String> never = <String>{
    for (final RegExpMatch m in _unplacedLine.allMatches(text))
      if (m.group(0)!.startsWith('NO WORKER CAN RUN')) m.group(1)!,
  };
  return GateDistRun(
    suites: suites,
    reruns: reruns,
    noFairRun: infra.difference(suites.keys.toSet()),
    leftToCi: leftToCi,
    // With a fair run on another platform too: that one is no run of this.
    unplaceable: unplaceable,
    unservedCopies: <String>{
      for (final RegExpMatch m in _busyCopyLine.allMatches(text))
        if (suites[m.group(1)]?.ok == true &&
            !redRuns.containsKey(m.group(1)) &&
            !never.contains(m.group(1)) &&
            !owing.contains(m.group(1)))
          m.group(1)!,
    },
    unretried: owing,
    redRuns: redRuns,
    priorReds: priorReds,
  );
}

/// The failing tests of [suite] in batch [r], as [gateTestKey]s.
Set<String> failingTestKeys(DistBatchResult r, String suite) {
  if (r.missingSuites.contains(suite)) return <String>{kGateNoEvents};
  final Set<String> files = r.files.toSet();
  final Set<String> keys = <String>{
    for (final FlutterTestErrorEvent e in r.summary.errors)
      if (matchKnownSuite(e.suitePath, files) == suite)
        gateTestKey(e.testName, e.error),
  };
  return keys.isEmpty ? <String>{kGateUnattributedFailure} : keys;
}

/// A failing test as compared across commits: `test: <full name>`, or for a
/// suite that did not load `load: <its compile errors>` ([gateLoadFingerprint]).
String gateTestKey(String testName, String error) {
  if (testName.startsWith('loading ') ||
      testName.startsWith('compiling ') ||
      testName == '<load error>') {
    return 'load: ${gateLoadFingerprint(error)}';
  }
  return 'test: $testName';
}

/// The compile errors of a load failure without what differs between two
/// checkouts of the same source: absolute path prefixes (up to `fushi/` or a
/// package directory) and `:line:col`.
String gateLoadFingerprint(String error) {
  String norm(String line) => line
      .replaceAll(r'\', '/')
      .replaceAll(RegExp(r'\S*/(?=(?:fushi|packages)/)'), '')
      .replaceAll(RegExp(r':\d+:\d+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final List<String> lines = const LineSplitter()
      .convert(error)
      .where((String l) => l.contains('Error:'))
      .map(norm)
      .toSet()
      .toList();
  if (lines.isEmpty) {
    final String first = const LineSplitter()
        .convert(error)
        .firstWhere((String l) => l.trim().isNotEmpty, orElse: () => '');
    return norm(first);
  }
  lines.sort();
  return lines.join(' | ');
}

/// Whether a red is new (blocks the merge), the merge base had it too, or it
/// is the trouble of the machine it was red on alone ([GateDistRun.judgeNode]).
enum GateRedKind { fresh, preexisting, machine }

/// One red of the head: a failing test (tests / packages) or an analyzer
/// diagnostic (analyze).
class GateRed {
  const GateRed({
    required this.item,
    required this.subject,
    required this.detail,
    required this.kind,
    required this.why,
    this.node,
  });

  factory GateRed.fromJson(Map<String, Object?> j) => GateRed(
    item: '${j['item']}',
    subject: '${j['subject']}',
    detail: '${j['detail']}',
    // One this build does not know blocks.
    kind: GateRedKind.values.asNameMap()['${j['kind']}'] ?? GateRedKind.fresh,
    why: '${j['why']}',
    node: j['node'] as String?,
  );

  /// `tests`, `packages` or `analyze`.
  final String item;

  /// The suite (fushi/-relative for tests, `packages/<p>/test/...` for
  /// packages) or the analyzed file (fushi/-relative).
  final String subject;

  /// The failing test key, or `<severity> <rule>: <message>`.
  final String detail;
  final GateRedKind kind;
  final String why;

  /// The node it was red on (tests / packages).
  final String? node;

  /// What an open BUG file must name for this red to count as registered:
  /// every one of these, each as a whole path / rule name
  /// ([gateRegistryNames]): the suite (tests / packages) or the file and
  /// the rule (analyze).
  List<RegExp> get registryPatterns => <RegExp>[
    gateRegistryPathPattern(
      subject,
      // tests / analyze subjects are fushi/-relative; a BUG file names them
      // as they are or from the repository root.
      fushiRelative: item != 'packages',
    ),
    if (item == 'analyze')
      gateRegistryNamePattern(detail.split(':').first.split(' ').last),
  ];

  Map<String, Object?> toJson() => <String, Object?>{
    'item': item,
    'subject': subject,
    'detail': detail,
    'kind': kind.name,
    'why': why,
    if (node != null) 'node': node,
  };

  @override
  String toString() =>
      '$subject: $detail${node == null ? '' : ' [$node]'} ($why)';
}

/// Whether a failing-test key can be compared with the merge base at all: a
/// batch crash or a suite that never produced an event says nothing about
/// the code, and is never pre-existing.
bool gateKeyComparable(String key) =>
    key != kGateUnattributedFailure && key != kGateNoEvents;

/// Whether [h], red in [head], is worth re-running at the merge base: some
/// failing test of it could turn out pre-existing ([classifyTestReds] calls
/// it new without looking otherwise).
bool gateNeedsBaseRun(GateDistRun head, GateSuiteRun h) =>
    !(head.reruns[h.suite] ?? const <GateSuiteRun>[]).any(
      (GateSuiteRun r) => r.ok,
    ) &&
    h.failing.any(gateKeyComparable);

/// Classifies every failing test of [head]'s red suites against the merge
/// base: [base] maps a node to the merge-base re-run of the suites that were
/// red on that node; [absentAtBase] are the red suites the merge base does
/// not have. [subjectOf] turns a suite path of the run into the red's subject
/// (the package prefix for package runs).
List<GateRed> classifyTestReds({
  required String item,
  required GateDistRun head,
  required Map<String, GateDistRun?> base,
  required Set<String> absentAtBase,
  String Function(String suite)? subjectOf,
}) {
  final List<GateRed> out = <GateRed>[];
  for (final GateSuiteRun h in head.red) {
    final String subject = subjectOf == null ? h.suite : subjectOf(h.suite);
    final List<String> greenOn = <String>[
      for (final GateSuiteRun r in head.reruns[h.suite] ?? <GateSuiteRun>[])
        if (r.ok) r.node,
    ];
    GateRed red(String key, GateRedKind kind, String why) => GateRed(
      item: item,
      subject: subject,
      detail: key,
      kind: kind,
      why: why,
      node: h.node,
    );
    final GateSuiteRun? b = absentAtBase.contains(h.suite)
        ? null
        : base[h.node]?.suites[h.suite];
    final DistNodeVerdict node = head.judgeNode(h);
    for (final String key in h.failing.toList()..sort()) {
      if (node.nodeOnly) {
        out.add(
          red(key, GateRedKind.machine, '${node.why} -- ${h.evidence!.error}'),
        );
      } else if (greenOn.isNotEmpty) {
        // Red on one node, green on another at the same commit: a node's
        // false red (or a flake). Never registered as the merge base's red,
        // whatever the merge base does on that node.
        out.add(
          red(
            key,
            GateRedKind.fresh,
            'node-dependent: green on ${greenOn.join(', ')} at the head, but '
            'not shown to be the machine: ${node.why}; it is not a red of '
            'develop',
          ),
        );
      } else if (!gateKeyComparable(key)) {
        out.add(
          red(
            key,
            GateRedKind.fresh,
            key == kGateNoEvents
                ? 'the suite never started: not attributable to the code'
                : 'not attributable to a test',
          ),
        );
      } else if (absentAtBase.contains(h.suite)) {
        out.add(red(key, GateRedKind.fresh, 'suite not at the merge base'));
      } else if (b == null || b.node != h.node) {
        out.add(
          red(
            key,
            GateRedKind.fresh,
            'no completed merge-base run on ${h.node}',
          ),
        );
      } else if (!b.ok && b.failing.contains(key)) {
        out.add(
          red(
            key,
            GateRedKind.preexisting,
            'red at the merge base on ${h.node} too',
          ),
        );
      } else {
        out.add(
          red(
            key,
            GateRedKind.fresh,
            b.ok
                ? 'suite green at the merge base on ${h.node}'
                : 'this test passes at the merge base on ${h.node}',
          ),
        );
      }
    }
  }
  return out;
}

/// One analyzer diagnostic as `flutter analyze` / `dart analyze` print it:
/// `  error - <message> - <file>:<line>:<col> - <rule>`.
class AnalyzerDiagnostic {
  const AnalyzerDiagnostic({
    required this.severity,
    required this.message,
    required this.file,
    required this.rule,
  });

  final String severity;
  final String message;
  final String file;
  final String rule;

  /// What two commits' diagnostics are compared by (no line / column).
  String get key => '$file\u0000$severity $rule: $message';

  @override
  String toString() => '$severity $rule: $message - $file';
}

final RegExp _diagnosticLine = RegExp(
  r'^\s*(error|warning|info|lint) - (.+) - (\S+?):\d+:\d+ - ([\w-]+)\s*$',
  multiLine: true,
);

/// Every diagnostic in [output], files `/`-separated.
List<AnalyzerDiagnostic> parseAnalyzerDiagnostics(String output) =>
    <AnalyzerDiagnostic>[
      for (final RegExpMatch m in _diagnosticLine.allMatches(output))
        AnalyzerDiagnostic(
          severity: m.group(1)!,
          message: m.group(2)!.trim(),
          file: m.group(3)!.replaceAll(r'\', '/'),
          rule: m.group(4)!,
        ),
    ];

/// The analyzer's `N issue(s) found` count in [output], or null.
int? analyzerIssueCount(String output) {
  final RegExpMatch? m = RegExp(
    r'^(\d+) issues? found',
    multiLine: true,
  ).firstMatch(output);
  return m == null ? null : int.parse(m.group(1)!);
}

/// The scheduler node a dist_test --analyze ran on: the one its
/// `DIST ANALYZE: ran on <node> ...` line names, or `local` (dist_test's
/// name for this machine) when it printed none -- placed here, it runs the
/// analyzer itself and prints only the analyzer's own summary.
String gateAnalyzeNode(String output) {
  final Iterable<RegExpMatch> m = RegExp(
    r'^DIST ANALYZE: ran on (\S+)',
    multiLine: true,
  ).allMatches(output);
  return m.isEmpty ? 'local' : m.last.group(1)!;
}

/// [head]'s diagnostics against [base] (null: the merge base gave no
/// verdict, so every one is new), as multisets.
List<GateRed> classifyDiagnostics({
  required List<AnalyzerDiagnostic> head,
  required List<AnalyzerDiagnostic>? base,
}) {
  final Map<String, int> left = <String, int>{};
  for (final AnalyzerDiagnostic d in base ?? <AnalyzerDiagnostic>[]) {
    left[d.key] = (left[d.key] ?? 0) + 1;
  }
  final List<GateRed> out = <GateRed>[];
  for (final AnalyzerDiagnostic d in head) {
    final int n = left[d.key] ?? 0;
    final bool had = n > 0;
    if (had) left[d.key] = n - 1;
    out.add(
      GateRed(
        item: 'analyze',
        subject: d.file,
        detail: '${d.severity} ${d.rule}: ${d.message}',
        kind: had ? GateRedKind.preexisting : GateRedKind.fresh,
        why: base == null
            ? 'no merge-base analyze verdict'
            : had
            ? 'the merge base has it too'
            : 'not at the merge base',
      ),
    );
  }
  return out;
}

/// The characters a path is made of: a path named in a BUG file only counts
/// when none of them touches it on either side, so `test/a_test.dart` is
/// not named by `packages/x/test/a_test.dart` nor `lib/a.dart` by
/// `lib/a.dart.orig`. A sentence's full stop or a `:line` after it is fine.
const String _pathChars = r'\w.\\/-';

/// [path] named in a BUG file as a whole path; [fushiRelative]: it may also
/// be written from the repository root (`fushi/<path>`), or as a relative
/// markdown link (`../../fushi/<path>`).
RegExp gateRegistryPathPattern(String path, {required bool fushiRelative}) =>
    RegExp(
      '(?<=^|[^$_pathChars]|\\.\\./)'
      '${fushiRelative ? '(?:fushi/)?' : ''}'
      '${RegExp.escape(path)}'
      '(?![\\w/\\\\-]|\\.[\\w/\\\\-])',
      multiLine: true,
    );

/// [name] (an analyzer rule) named in a BUG file as a whole identifier:
/// `dead_code` is not named by `dead_code_catch_following_catch`.
RegExp gateRegistryNamePattern(String name) =>
    RegExp('(?<![\\w-])${RegExp.escape(name)}(?![\\w-])');

/// The pre-existing reds' one register: the open BUG files
/// (`docs/bugs/BUG-*.md` with a `[ ] ①` line, tool/bug.dart's own
/// [bug.statusIcons]). A pre-existing red is registered when one open BUG
/// file names every one of its [GateRed.registryPatterns]; one that is not
/// keeps its item red until it is, so a red develop carries can never be
/// passed over without a BUG that tracks it.
class GateBugRegistry {
  GateBugRegistry(this.openBugs);

  /// BUG id (file name without `.md`) -> body, open ones only.
  final Map<String, String> openBugs;

  /// Whether the BUG [body] is still open.
  static bool isOpen(String body) => bug.statusIcons(body).$1 == '🚧';

  /// The open BUG that registers [red], or null.
  String? bugFor(GateRed red) {
    final List<RegExp> names = red.registryPatterns;
    for (final MapEntry<String, String> e in openBugs.entries) {
      if (names.every((RegExp n) => n.hasMatch(e.value))) return e.key;
    }
    return null;
  }
}

/// The open BUG files among [files] (path -> body).
Map<String, String> openBugsOf(Map<String, String> files) => <String, String>{
  for (final MapEntry<String, String> e in files.entries)
    if (GateBugRegistry.isOpen(e.value))
      e.key.split('/').last.replaceFirst(RegExp(r'\.md$'), ''): e.value,
};
