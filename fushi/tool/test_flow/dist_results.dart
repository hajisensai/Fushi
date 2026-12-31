/// Verdict over all batches of a `tool/dist_test.dart` run.
///
/// Same bar as `tool/flutter_test_failures.dart` (non-zero exit, no `done`,
/// zero tests → red), plus the distribution-specific one: every suite a batch
/// was given must show up in that batch's event stream. A suite with no
/// `suite` event never even started loading, and must not pass as green.
library;

import 'dart:convert';

import 'dist_plan.dart';
import 'flutter_test_failure_filter.dart';
import 'suite_timings.dart';

/// Purpose and outcome of a row of batches.jsonl that ran nothing itself: the
/// earlier lost runs of its suites are made up for by the batch it names, whose
/// own row comes before it (sched_dist_job.dart; read by
/// local_gate_baseline.dart readGateDistRun).
const String kDistSettled = 'settled';

/// What came back from running one batch to the end on one worker.
class DistBatchResult {
  DistBatchResult({
    required this.batchId,
    required this.worker,
    required this.files,
    required this.exitCode,
    required this.lines,
    required this.elapsed,
    String? infraError,
    this.filtered = false,
  }) : _infraGiven = infraError;

  /// The run selects tests by name / tag ([distTestFilterActive]): a suite
  /// with no matching test is fine, so this batch may run none of its tests
  /// (the whole run must still run one, [DistRunVerdict.failure]).
  final bool filtered;

  final int batchId;
  final String worker;
  final List<String> files;
  final int exitCode;

  /// Raw `--reporter json` stdout lines.
  final List<String> lines;
  final Duration elapsed;

  /// Set when the batch never got a fair run (ssh dropped, timed out, the
  /// worker died) and retries were exhausted -- or its event stream was cut
  /// on the way ([streamCut], [suitesUnreported]).
  late final String? infraError =
      _infraGiven ?? streamCut ?? runAborted ?? testerGone ?? suitesUnreported;
  final String? _infraGiven;

  /// Why the batch is no verdict although nothing failed in it: the runner
  /// exited non-zero before the harness reported a result -- no event at all,
  /// or a run of it without its `done` -- and no test reported an error. The
  /// `flutter test` process itself died (on local, exit 255 with an empty
  /// stderr, a different suite in flight each time: 9 batches in the gate
  /// history to 2026-12-10, every unstarted suite then a "never started" new
  /// red, BUG-6030), or the node refused to run it (BUG-6029). The dist job
  /// re-runs such a batch once on another node; one that aborts there too has
  /// no fair run, which the gate still counts as not green. A run that did
  /// report an error is a verdict as before. Null otherwise.
  late final String? runAborted =
      exitCode != 0 &&
          summary.errors.isEmpty &&
          (summary.success == null || !lines.any(_isEvent))
      ? 'the test runner exited $exitCode before the harness reported a '
            'result (no done event; ${summary.testsCompleted} test(s) '
            'completed, none failed): the run aborted, no verdict'
      : null;

  /// Why the batch is no verdict although it reported errors: every one is a
  /// test process that was gone before its suite loaded, so none is of a test
  /// (2026-12-25: 1 of 4 suites, a commit whose own re-run was green, called a
  /// new red). Run once more; one that dies again is not green either. A suite
  /// that does not compile says so in other words and is a red as before, and
  /// so is a batch with any other error beside it.
  late final String? testerGone =
      exitCode != 0 &&
          summary.errors.isNotEmpty &&
          summary.errors.every(
            (FlutterTestErrorEvent e) =>
                e.testName == 'loading ${e.suitePath}' &&
                e.error.contains(_kTesterGone),
          )
      ? '$kTesterGonePrefix (${<String>{for (final FlutterTestErrorEvent e in summary.errors) e.suitePath}.join(', ')}): the test process was gone before it loaded, no verdict'
      : null;

  static bool _isEvent(String line) => line.startsWith('{');

  /// Why the event stream is no verdict although nothing failed in it: the
  /// runner exited 0 -- which `flutter test` / `dart test` do only after
  /// writing `done` -- yet no `done` arrived and no test reported an error.
  /// The output was cut between the runner and here (a stream that stopped
  /// mid-suite, every test so far a success: 2026-12-08 rerun-34 on
  /// self-mac, called "red on both"), a failure of the node, not of the
  /// tests. Null otherwise.
  late final String? streamCut =
      exitCode == 0 && summary.success == null && summary.errors.isEmpty
      ? 'the event stream ended without its done event although the runner '
            'exited 0 (${summary.testsCompleted} test(s) completed, none '
            'failed): the output was cut on the way, no verdict'
      : null;

  /// Why the batch is no verdict although the runner reported success: it
  /// exited 0 with a green `done` and no error, yet suites it was given have no
  /// event at all. A runner says that only when every suite it was given
  /// passed, so the events of these were lost on the way; which way is not
  /// known, and neither is a red test (BUG-6986: 4 suites, "which test failed is
  /// not known ... no green elsewhere clears it", so they were re-run by
  /// hand). Run once more elsewhere; unreported there too is still not green.
  /// Any error, or a runner that exited red, is a verdict as before.
  late final String? suitesUnreported =
      exitCode == 0 &&
          summary.success == true &&
          summary.errors.isEmpty &&
          missingSuites.isNotEmpty
      ? '$_missingText although the runner reported success: their output was '
            'lost on the way, no verdict'
      : null;

  /// One summary over every `flutter test` process of the batch (the local
  /// worker may run a batch as several; IDs restart at each `start` event).
  late final FlutterTestRunSummary summary =
      FlutterTestRunSummary.merge(<FlutterTestRunSummary>[
        for (final List<String> run in splitEventRuns(lines))
          parseFlutterTestJsonEvents(run),
      ]);

  /// Suites of [files] that have no `suite` event in [lines].
  late final List<String> missingSuites = _missingSuites();

  List<String> _missingSuites() {
    final Set<String> seen = <String>{};
    final Set<String> wanted = files.toSet();
    for (final String line in lines) {
      if (!line.startsWith('{')) continue;
      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } on FormatException {
        continue;
      }
      if (decoded is! Map<String, Object?> || decoded['type'] != 'suite') {
        continue;
      }
      final Object? suite = decoded['suite'];
      if (suite is! Map<String, Object?> || suite['path'] is! String) continue;
      final String? path = matchKnownSuite(suite['path']! as String, wanted);
      if (path != null) seen.add(path);
    }
    return <String>[
      for (final String f in files)
        if (!seen.contains(f)) f,
    ];
  }

  /// Why this batch is red, or null.
  String? get failure {
    if (infraError != null) return infraError;
    // Under a filter, package:test's "no tests ran" exit of a batch whose
    // suites all loaded and reported `done: success` without an error is the
    // filter matching nothing here, not a failure: a local run of the same
    // files passes as long as some other suite matched. A load / compile
    // failure is still a failed test or a missing `done`, so it stays red.
    final bool nothingMatched =
        filtered &&
        exitCode == kTestNoTestsRanExitCode &&
        summary.success == true &&
        summary.errors.isEmpty;
    final String? verdict = resolveFlutterTestVerdictFailure(
      flutterExitCode: nothingMatched ? 0 : exitCode,
      summary: summary,
      minimumTests: filtered ? 0 : 1,
    );
    if (verdict != null) return verdict;
    return missingSuites.isEmpty ? null : _missingText;
  }

  String get _missingText =>
      '${missingSuites.length} suite(s) produced no events: '
      '${missingSuites.take(5).join(', ')}'
      '${missingSuites.length > 5 ? ', ...' : ''}';
}

/// package:test (test_core platform_helpers.dart) when the process that was to
/// run a suite closed its connection before the suite said what it holds.
const String _kTesterGone = 'Connection closed before test suite loaded.';

/// How [DistBatchResult.testerGone] begins.
const String kTesterGonePrefix = 'suite never started';

/// package:test's exit code when no test ran (`flutter test` / `dart test`
/// pass it on): with a name / tag filter, "no test of these suites matched".
const int kTestNoTestsRanExitCode = 79;

/// Splits a json-reporter stream holding several runs back to back at each
/// run's `start` event. A stream with no `start` at all is one run.
///
/// Lines that are no event (not a JSON object) never make a run of their
/// own: they ride along with the run they precede. Flutter 3.50 prints its
/// shader compiler warnings to stdout before the reporter's `start`; cut
/// off as a run of their own they read as a run with no `done` and turned a
/// green batch red.
List<List<String>> splitEventRuns(List<String> lines) {
  final List<List<String>> runs = <List<String>>[];
  List<String> current = <String>[];
  bool currentHasEvents = false;
  for (final String line in lines) {
    if (line.contains('"type":"start"') && currentHasEvents) {
      runs.add(current);
      current = <String>[];
      currentHasEvents = false;
    }
    current.add(line);
    if (line.startsWith('{')) currentHasEvents = true;
  }
  if (currentHasEvents || runs.isEmpty) {
    runs.add(current);
  } else {
    runs.last.addAll(current);
  }
  return runs;
}

/// `type` of the one line an integration test launch reports (worker_run.sh
/// itest mode, and the local worker): `flutter drive` has no json reporter.
const String kDistItestReportType = 'fushiItest';

/// The json reporter's first event of a run.
const String _kStartEventType = 'start';

/// The report line of one integration test launch; [tail] is the end of
/// drive's output (the failure, when there is one).
String distItestReport({
  required String path,
  required int exitCode,
  required int ms,
  String tail = '',
}) => jsonEncode(<String, Object?>{
  'type': kDistItestReportType,
  'path': path,
  'exitCode': exitCode,
  'ms': ms,
  'tail': base64Encode(utf8.encode(tail)),
});

/// The app's progress lines in `flutter drive` output:
/// `flutter: 00:04 +1 ~1: <test name>` on macOS, without the `flutter: `
/// prefix on Windows.
final RegExp kDriveProgressLine = RegExp(
  r'^(?:flutter: )?\d+:\d+ \+\d+(?: ~(\d+))?(?: -\d+)?: (.*)$',
  multiLine: true,
);

/// The tests one `flutter drive` launch ran and skipped, from the app's
/// progress lines ([kDriveProgressLine]): `+N` also counts the binding's
/// hidden `(tearDownAll)`, so tests are the distinct names.
({int tests, int skipped}) driveProgressOf(String output) {
  final Set<String> names = <String>{};
  int skipped = 0;
  for (final RegExpMatch m in kDriveProgressLine.allMatches(output)) {
    skipped = int.tryParse(m.group(1) ?? '') ?? 0;
    final String name = m.group(2)!.trim();
    if (const <String>{
      '(setUpAll)',
      '(tearDownAll)',
      'All tests passed!',
      'Some tests failed.',
    }.contains(name)) {
      continue;
    }
    names.add(name);
  }
  return (tests: names.length, skipped: skipped);
}

/// Turns every [distItestReport] line into a json-reporter run of its own
/// (one suite, one test named after the file: green on exit 0, otherwise an
/// error carrying the output tail), so the verdict, the timings and the
/// re-runs treat integration tests like any other suite. Other lines pass
/// through.
List<String> expandDistItestReports(List<String> lines) {
  final List<String> out = <String>[];
  for (final String line in lines) {
    Object? decoded;
    if (line.startsWith('{"type":"$kDistItestReportType"')) {
      try {
        decoded = jsonDecode(line);
      } on FormatException {
        decoded = null;
      }
    }
    if (decoded is! Map<String, Object?>) {
      out.add(line);
      continue;
    }
    final String path = '${decoded['path']}';
    final int exitCode = (decoded['exitCode'] as num?)?.toInt() ?? -1;
    final int ms = (decoded['ms'] as num?)?.toInt() ?? 0;
    String tail;
    try {
      tail = utf8.decode(
        base64Decode('${decoded['tail'] ?? ''}'),
        allowMalformed: true,
      );
    } on FormatException {
      tail = '';
    }
    final ({int tests, int skipped}) progress = driveProgressOf(tail);
    // drive passes a launch whose every test skipped; nothing ran, so the
    // manifest lists the file for a platform it does not run on.
    final bool allSkipped =
        exitCode == 0 &&
        progress.skipped > 0 &&
        progress.skipped >= progress.tests;
    final bool ok = exitCode == 0 && !allSkipped;
    out.addAll(<String>[
      jsonEncode(<String, Object?>{
        'type': _kStartEventType,
        'protocolVersion': '0.1.1',
        'time': 0,
      }),
      jsonEncode(<String, Object?>{
        'type': 'suite',
        'suite': <String, Object?>{'id': 0, 'platform': 'app', 'path': path},
        'time': 0,
      }),
      jsonEncode(<String, Object?>{
        'type': 'testStart',
        'test': <String, Object?>{
          'id': 1,
          'name': path,
          'suiteID': 0,
          'groupIDs': <int>[],
          'metadata': <String, Object?>{'skip': false, 'skipReason': null},
        },
        'time': 0,
      }),
      if (!ok)
        jsonEncode(<String, Object?>{
          'type': 'error',
          'testID': 1,
          'error': allSkipped
              ? 'every test of this file skipped on this platform '
                    '(${progress.skipped}): nothing ran; list it in '
                    'dist_itests.json only for platforms it runs on\n$tail'
              : 'flutter drive exited $exitCode\n$tail',
          'stackTrace': '',
          'isFailure': true,
          'time': ms,
        }),
      jsonEncode(<String, Object?>{
        'type': 'testDone',
        'testID': 1,
        'result': ok ? 'success' : 'failure',
        'skipped': false,
        'hidden': false,
        'time': ms,
      }),
      // Some skipped, the rest ran: reported (platform skip report).
      if (ok && progress.skipped > 0) ...<String>[
        jsonEncode(<String, Object?>{
          'type': 'testStart',
          'test': <String, Object?>{
            'id': 2,
            'name': '$path (${progress.skipped} skipped)',
            'suiteID': 0,
            'groupIDs': <int>[],
            'metadata': <String, Object?>{
              'skip': true,
              'skipReason':
                  '${progress.skipped} test(s) skipped on this platform',
            },
          },
          'time': ms,
        }),
        jsonEncode(<String, Object?>{
          'type': 'testDone',
          'testID': 2,
          'result': 'success',
          'skipped': true,
          'hidden': false,
          'time': ms,
        }),
      ],
      jsonEncode(<String, Object?>{'type': 'done', 'success': ok, 'time': ms}),
    ]);
  }
  return out;
}

/// Suites confirmed only after every outstanding placement from a stalled
/// local batch finished its retry. Never a replacement for a batch verdict.
typedef RecoveredSuites = ({
  List<String> files,
  int tests,
  String worker,
  Duration elapsed,
});

/// The whole run.
class DistRunVerdict {
  DistRunVerdict({
    required this.results,
    required this.requested,
    this.recovered = const <RecoveredSuites>[],
    this.filtered = false,
    this.noWorker = const <DistNoWorker>[],
    this.remembered = const <String, int>{},
  });

  final List<DistBatchResult> results;

  /// The [requested] suites not run because an earlier green of theirs holds
  /// for this tree (suite_results.dart), and the tests that green was of.
  final Map<String, int> remembered;
  final List<RecoveredSuites> recovered;

  /// Placements no worker of the config can run (dist_plan.dart
  /// [distNoWorker]), reported by name. The ones left to CI are not in
  /// [requested]; the others are, and so count as not run.
  final List<DistNoWorker> noWorker;

  /// The [noWorker] placements this run goes on without.
  late final List<DistNoWorker> leftToCi = <DistNoWorker>[
    for (final DistNoWorker n in noWorker)
      if (n.leftToCi) n,
  ];

  /// Tests are selected by name / tag: single batches may run none, the run
  /// as a whole must still run at least one (as `flutter test` here would).
  final bool filtered;

  /// Every suite placement the run was asked to run, one entry per placement
  /// (a suite pinned to two platforms is listed twice), whatever became of
  /// it. Green needs each of them back in some batch's result ([notRun]).
  final List<String> requested;

  /// [requested] placements no batch result accounts for, in request order:
  /// no eligible worker, left in the queue, or lost on the way. Derived from
  /// what came back rather than from the scheduler's queue, so a placement
  /// lost anywhere can never pass as green. A suite a batch was given but
  /// never got to is red in that batch already
  /// ([DistBatchResult.missingSuites]).
  late final List<String> notRun = _notRun();

  List<String> _notRun() {
    final Map<String, int> ran = <String, int>{
      for (final String f in remembered.keys) f: 1,
    };
    for (final DistBatchResult r in results) {
      for (final String f in r.files) {
        ran[f] = (ran[f] ?? 0) + 1;
      }
    }
    for (final RecoveredSuites part in recovered) {
      for (final String f in part.files) {
        ran[f] = (ran[f] ?? 0) + 1;
      }
    }
    final List<String> missing = <String>[];
    for (final String path in requested) {
      final int left = ran[path] ?? 0;
      if (left == 0) {
        missing.add(path);
      } else {
        ran[path] = left - 1;
      }
    }
    return missing;
  }

  /// [requested] placements that came back in a batch result, or are
  /// [remembered].
  int get suitesRan => requested.length - notRun.length;

  List<DistBatchResult> get failedBatches => <DistBatchResult>[
    for (final DistBatchResult r in results)
      if (r.failure != null) r,
  ];

  int get testsRemembered =>
      remembered.values.fold<int>(0, (int n, int tests) => n + tests);

  /// How many of the run come from [remembered], for the end of its verdict
  /// line; empty when none do.
  String get rememberedNote => remembered.isEmpty
      ? ''
      : '; ${remembered.length} suite(s) from cache ($testsRemembered tests), '
            '${suitesRan - remembered.length} suite(s) run '
            '(${testsCompleted - testsRemembered} tests)';

  int get testsCompleted => results.fold<int>(
    recovered.fold<int>(
      testsRemembered,
      (int n, RecoveredSuites part) => n + part.tests,
    ),
    (int sum, DistBatchResult r) => sum + r.summary.testsCompleted,
  );

  /// Null when green.
  String? get failure {
    final List<DistBatchResult> failed = failedBatches;
    if (results.isEmpty) return 'no batch ran';
    if (failed.isNotEmpty) {
      return '${failed.length} of ${results.length} batch(es) failed';
    }
    if (filtered && testsCompleted == 0) {
      return 'no test matched the name / tag filter in any suite';
    }
    if (notRun.isNotEmpty) {
      final int stranded = noWorker
          .where((DistNoWorker n) => !n.leftToCi)
          .length;
      return '${notRun.length} of ${requested.length} suite(s) never ran'
          '${stranded == 0 ? '' : ' ($stranded of them: no worker can run them)'}: '
          '${notRun.take(5).join(', ')}'
          '${notRun.length > 5 ? ', ...' : ''}';
    }
    return null;
  }
}

/// Per-worker totals for the summary table.
class DistWorkerStats {
  int batches = 0;
  int suites = 0;
  int tests = 0;
  int estimatedMs = 0;
  Duration busy = Duration.zero;
}

Map<String, DistWorkerStats> distWorkerStats(
  List<DistBatchResult> results,
  Map<int, int> estimatedMsByBatch,
) {
  final Map<String, DistWorkerStats> stats = <String, DistWorkerStats>{};
  for (final DistBatchResult r in results) {
    final DistWorkerStats s = stats.putIfAbsent(
      r.worker,
      () => DistWorkerStats(),
    );
    s.batches++;
    s.suites += r.files.length;
    s.tests += r.summary.testsCompleted;
    s.estimatedMs += estimatedMsByBatch[r.batchId] ?? 0;
    s.busy += r.elapsed;
  }
  return stats;
}

/// Markdown summary written to `<output>/summary.md`.
String renderDistSummary({
  required DistRunVerdict verdict,
  required Map<int, int> estimatedMsByBatch,
  required Duration wall,
  required String snapshot,
}) {
  final StringBuffer out = StringBuffer()
    ..writeln('# dist_test summary')
    ..writeln()
    ..writeln('- snapshot: `$snapshot`')
    ..writeln('- wall: ${_fmt(wall)}')
    ..writeln(
      '- suites ran: ${verdict.suitesRan} of ${verdict.requested.length}',
    )
    ..writeln('- tests completed: ${verdict.testsCompleted}')
    ..write(
      verdict.remembered.isEmpty
          ? ''
          : '- of these from cache, not run again: '
                '${verdict.remembered.length} suites, '
                '${verdict.testsRemembered} tests\n',
    )
    ..writeln(
      '- verdict: ${verdict.failure == null ? 'PASSED' : 'FAILED - '
                '${verdict.failure}'}',
    )
    ..writeln()
    ..writeln(
      '| worker | batches | suites | tests | busy | model weight '
      '| wall / weight |',
    )
    ..writeln('|---|---|---|---|---|---|---|');
  final Map<String, DistWorkerStats> stats = distWorkerStats(
    verdict.results,
    estimatedMsByBatch,
  );
  for (final RecoveredSuites part in verdict.recovered) {
    final DistWorkerStats worker = stats.putIfAbsent(
      part.worker,
      DistWorkerStats.new,
    );
    worker.batches++;
    worker.suites += part.files.length;
    worker.tests += part.tests;
    worker.busy += part.elapsed;
  }
  for (final String name in stats.keys.toList()..sort()) {
    final DistWorkerStats s = stats[name]!;
    final String speed = s.estimatedMs == 0
        ? '-'
        : (s.busy.inMilliseconds / s.estimatedMs).toStringAsFixed(2);
    out.writeln(
      '| $name | ${s.batches} | ${s.suites} | ${s.tests} '
      '| ${_fmt(s.busy)} | ${_fmt(Duration(milliseconds: s.estimatedMs))} '
      '| $speed |',
    );
  }
  final List<DistBatchResult> failed = verdict.failedBatches;
  if (failed.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## Failed batches');
    for (final DistBatchResult r in failed) {
      out
        ..writeln()
        ..writeln('### batch ${r.batchId} on ${r.worker}')
        ..writeln()
        ..writeln(r.failure)
        ..writeln();
      for (final FlutterTestErrorEvent e in r.summary.errors.take(20)) {
        final String firstLine = e.error.trim().split('\n').first;
        out.writeln('- `${e.suitePath}` :: ${e.testName} — $firstLine');
      }
    }
  }
  if (verdict.notRun.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## Never ran')
      ..writeln();
    for (final String path in verdict.notRun) {
      out.writeln('- `$path`');
    }
  }
  if (verdict.noWorker.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## No worker can run')
      ..writeln();
    for (final DistNoWorker n in verdict.noWorker) {
      out.writeln('- ${n.line}');
    }
  }
  return out.toString();
}

String _fmt(Duration d) {
  final int s = d.inSeconds;
  return s >= 60
      ? '${s ~/ 60}m${(s % 60).toString().padLeft(2, '0')}s'
      : '${s}s';
}

/// Suites of [result] that failed: the ones with an error event, plus the
/// ones that never produced events. Empty for an infrastructure failure (the
/// batch never got a fair run) or a green batch. A red batch whose failure
/// cannot be pinned to a suite (crash before any error event) names all its
/// files.
List<String> failedSuitesOf(DistBatchResult result) {
  if (result.infraError != null || result.failure == null) {
    return const <String>[];
  }
  final Set<String> files = result.files.toSet();
  final Set<String> failed = <String>{
    for (final FlutterTestErrorEvent e in result.summary.errors)
      ?matchKnownSuite(e.suitePath, files),
    ...result.missingSuites,
  };
  if (failed.isEmpty) return List<String>.of(result.files);
  return <String>[
    for (final String f in result.files)
      if (failed.contains(f)) f,
  ];
}

/// At most this many red suites are re-run for classification; beyond that
/// the run is broken in a way one re-run each will not explain.
const int kDistMaxReruns = 20;

enum DistRerunOutcome {
  /// Red again on the other machine: a real red.
  redOnBoth,

  /// Green on the other machine: red only where it first ran. One green
  /// proves nothing yet: whether the red is that machine's own is
  /// dist_node_fault.dart judgeNodeRed's to say, from every run of the suite.
  onlyOriginal,

  /// The re-run itself never got a fair run (ssh dropped, timed out).
  rerunInfra,
}

/// One red suite and what a re-run of it on another machine said. The run's
/// own verdict never changes because of a re-run; the merge gate's may
/// (dist_node_fault.dart judgeNodeRed).
class DistRerun {
  const DistRerun({
    required this.path,
    required this.redOn,
    required this.rerunOn,
    required this.outcome,
  });

  final String path;
  final String redOn;
  final String rerunOn;
  final DistRerunOutcome outcome;
}

/// A red suite that got no classification re-run, and why.
typedef DistNotRerun = ({String path, String redOn, String why});

/// The outcome of re-running [path] (red on another worker) as [rerun].
DistRerunOutcome classifyRerun(DistBatchResult rerun) {
  if (rerun.infraError != null) return DistRerunOutcome.rerunInfra;
  return rerun.failure == null
      ? DistRerunOutcome.onlyOriginal
      : DistRerunOutcome.redOnBoth;
}

/// A test the worker skipped with a reason that names a platform: the static
/// scan placed its suite on a machine where (part of) it does not run, so that
/// coverage silently went missing. Reported, never written back: a host
/// dependency is fixed at the root, and `dist_affinity.json` takes a pin by
/// hand with its reason (see the spec).
class DistPlatformSkip {
  const DistPlatformSkip({
    required this.path,
    required this.test,
    required this.reason,
    required this.worker,
  });

  final String path;
  final String test;
  final String reason;
  final String worker;
}

final RegExp _platformWords = RegExp(
  r'\b(windows|mac ?os|macos|darwin|linux|platform|host)\b',
  caseSensitive: false,
);

/// Platform-worded skips in [result]'s event streams.
List<DistPlatformSkip> platformSkipsOf(DistBatchResult result) {
  final Set<String> files = result.files.toSet();
  final List<DistPlatformSkip> skips = <DistPlatformSkip>[];
  for (final List<String> run in splitEventRuns(result.lines)) {
    final Map<int, String> suites = <int, String>{};
    for (final String line in run) {
      if (!line.startsWith('{')) continue;
      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } on FormatException {
        continue;
      }
      if (decoded is! Map<String, Object?>) continue;
      if (decoded['type'] == 'suite') {
        final Object? suite = decoded['suite'];
        if (suite is Map<String, Object?> &&
            suite['id'] is int &&
            suite['path'] is String) {
          final String? path = matchKnownSuite(suite['path']! as String, files);
          if (path != null) suites[suite['id']! as int] = path;
        }
        continue;
      }
      if (decoded['type'] != 'testStart') continue;
      final Object? test = decoded['test'];
      if (test is! Map<String, Object?>) continue;
      final Object? metadata = test['metadata'];
      if (metadata is! Map<String, Object?> || metadata['skip'] != true) {
        continue;
      }
      final Object? reason = metadata['skipReason'];
      if (reason is! String || !_platformWords.hasMatch(reason)) continue;
      final String? path = suites[test['suiteID']];
      if (path == null) continue;
      skips.add(
        DistPlatformSkip(
          path: path,
          test: '${test['name']}',
          reason: reason,
          worker: result.worker,
        ),
      );
    }
  }
  return skips;
}

/// What the re-runs of one red suite come to (dist_node_fault.dart
/// judgeNodeRed).
typedef DistRedVerdict = ({
  String path,
  String redOn,
  bool nodeOnly,
  String why,
  String error,
});

/// The report sections for [reruns], their [verdicts], the tests [repeated]
/// in the ledger and [skips] (empty when there is nothing to say), appended to
/// `summary.md`.
String renderDistFollowUp({
  required List<DistRerun> reruns,
  required List<DistNotRerun> notRerun,
  required List<DistPlatformSkip> skips,
  List<DistRedVerdict> verdicts = const <DistRedVerdict>[],
  List<String> repeated = const <String>[],
}) {
  final StringBuffer out = StringBuffer();
  if (reruns.isNotEmpty || notRerun.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## Red suites re-run on another machine')
      ..writeln()
      ..writeln(
        'The verdict above stands. The merge gate lets a red pass that is '
        'its machine\'s own (docs/agent/fast-workflow.md).',
      )
      ..writeln()
      ..writeln('| suite | red on | re-run on | result |')
      ..writeln('|---|---|---|---|');
    for (final DistRerun r in reruns) {
      final String result = switch (r.outcome) {
        DistRerunOutcome.redOnBoth => 'red on both: real red',
        DistRerunOutcome.onlyOriginal => 'only red on ${r.redOn}',
        DistRerunOutcome.rerunInfra => 're-run did not complete',
      };
      out.writeln('| `${r.path}` | ${r.redOn} | ${r.rerunOn} | $result |');
    }
    for (final DistNotRerun n in notRerun) {
      out.writeln('| `${n.path}` | ${n.redOn} | - | not re-run: ${n.why} |');
    }
  }
  if (verdicts.isNotEmpty) {
    out.writeln();
    for (final DistRedVerdict v in verdicts) {
      out.writeln(
        '- `${v.path}`: ${v.nodeOnly ? 'MACHINE FAULT' : 'RED'} - ${v.why}'
        '${v.error.isEmpty ? '' : ' -- ${v.error}'}',
      );
    }
  }
  if (repeated.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## Excused again and again')
      ..writeln();
    for (final String line in repeated) {
      out.writeln('- $line');
    }
  }
  if (skips.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## Skipped for a platform reason')
      ..writeln()
      ..writeln(
        'These ran where (part of) them skips; the scan did not see the '
        'host dependency. Fix it at the root, or pin the suite by hand in '
        'tool/test_flow/dist_affinity.json with the reason.',
      )
      ..writeln();
    for (final DistPlatformSkip s in skips) {
      out.writeln('- `${s.path}` on ${s.worker}: ${s.test} — ${s.reason}');
    }
  }
  return out.toString();
}
