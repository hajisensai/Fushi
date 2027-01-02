import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'sched/sched_client.dart';
import 'sched/sched_dist_job.dart' show kSchedUnavailableExit;
import 'sched/sched_entry.dart';
import 'test_flow/dist_plan.dart' show SuiteLoad, distSuiteLoad;
import 'test_flow/flutter_sdk_executables.dart';
import 'test_flow/flutter_test_failure_filter.dart';
import 'test_flow/heavy_budget.dart';
import 'test_flow/heavy_exit_codes.dart';
import 'test_flow/heavy_history.dart';
import 'test_flow/heavy_scope.dart';
import 'test_flow/heavy_job.dart';
import 'test_flow/heavy_urgent.dart';
import 'test_flow/host_native_libs.dart';
import 'test_flow/step_processes.dart';
import 'test_flow/suite_load_stall.dart';
import 'test_flow/suite_parts.dart';
import 'test_flow/suite_timings.dart';
import 'test_flow/test_entry.dart';
import 'test_flow/test_file_shards.dart';
import 'test_flow/test_groups.dart';

/// Both hosted app shard jobs resolve the workspace before generating i18n.
/// Do not repeat that resolution (including example packages) in each batch.
///
/// dart test defaults to half the available CPUs. On four-core Linux CI,
/// four workers shortened both engine samples without changing the verdict.
/// Leave targeted runs, explicit flags and larger runners alone.
List<String> packageCiDefaults({
  required bool linuxActions,
  required int processors,
  required String directory,
  required List<String> arguments,
  bool appShard = false,
}) {
  if (appShard &&
      linuxActions &&
      !arguments.contains('--pub') &&
      !arguments.contains('--no-pub')) {
    return <String>['--no-pub', ...arguments];
  }
  if (linuxActions &&
      processors == 4 &&
      directory.endsWith('/packages/fushi_engine') &&
      arguments.isEmpty) {
    return const <String>['--concurrency=4'];
  }
  return arguments;
}

Future<void> main(List<String> args) async {
  final _FlutterTestFailureOptions options = _FlutterTestFailureOptions.parse(
    args,
  );
  // The machine-wide heavy-run lease (the scheduler, sched/sched_entry.dart;
  // nothing on CI): a slot, and this worktree's build/ and default
  // output directory to itself -- two runs in one checkout used to fight over
  // sqlite3.dll and flutter_test.jsonl.
  final HeavyNeed need = heavyNeedFor(HeavyKind.test);
  // Each test process is held to this machine's limit in a job of its own
  // (_runFlutterTest); this tool, which records the run, is outside that
  // ceiling (test_flow/heavy_job.dart joinHeavyJob, BUG-5877).
  final int jobCapMb = heavyLocalJobCapMb(need.capMb);
  _commandCapMb = jobCapMb;
  _job = joinHeavyJob(log: stderr.writeln);
  final String label = 'flutter_test_failures -> ${options.outputDir}';
  final String? checkout = locateCheckoutRoot();
  if (checkout != null) {
    String? refused;
    try {
      refused = await heavyScopeCheck(
        root: checkout,
        cwd: Directory.current.absolute.path,
        kind: HeavyScopeKind.test,
        targets: heavyTargets(<String>[
          'flutter',
          'test',
          ...options.flutterTestArgs,
        ], 'test'),
        broad: heavyBroadReason(const <String>[], Platform.environment),
        environment: Platform.environment,
        stateDir: heavyStateDir(),
      );
    } on FormatException catch (e) {
      refused = e.message;
    }
    if (refused != null) {
      stderr.writeln('flutter_test_failures: $refused');
      exit(kHeavyUsageExit);
    }
  }
  // The prebuilt native libraries the suites load must be what this source
  // builds (test_flow/host_native_libs.dart); before the queue, so a build
  // does not hold a test slot. Wrapped in heavy.dart this is a second, cheap
  // check; on CI the libraries come from source and nothing is checked.
  // On CI every <CRATE>_LIB is set (host-test-libs built them from source):
  // the check answers `external` and prepares nothing.
  if (checkout != null) {
    final HostNativeLibsResult native = await ensureHostNativeLibs(
      repoRoot: checkout,
      prepare: runHostNativeStreamed,
    );
    if (!native.ok) {
      stderr.writeln(native.message);
      stdout.writeln(
        '$kFlutterTestVerdictPrefix FAILED - not run: the native libraries '
        'do not match the source (tests completed: 0)',
      );
      exit(kHeavyNativeLibsExit);
    }
    if (native.prepared) stderr.writeln(native.message);
  }
  // Said only (test_flow/heavy_urgent.dart): this is a suite or a shard of it.
  final String? urgent;
  try {
    urgent = heavyUrgentWhy(
      environment: Platform.environment,
      checkout: checkout,
      automatic: false,
    );
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    exit(kHeavyUsageExit);
  }
  final SchedEntry entry;
  final SchedHeld lease;
  try {
    entry = await SchedEntry.open(label, log: stderr.writeln);
    lease = await entry.holdHere(
      SchedLeaseRequest(
        kind: need.kind,
        label: label,
        cwd: Directory.current.absolute.path,
        worktreeRoot: checkout,
        bookMb: need.bookedMb,
        capMb: need.capMb,
        light: need.light,
        worktreeExclusive: need.worktreeExclusive,
        waitMax: options.waitMaxMinutes > 0
            ? Duration(minutes: options.waitMaxMinutes)
            : null,
        via: kHeavyViaFlutterTestFailures,
        urgent: urgent,
        compile: heavyCompileForKind(need.kind),
      ),
      log: stderr.writeln,
    );
  } on SchedUnavailable catch (e) {
    stderr.writeln('$e');
    stdout.writeln(
      '$kFlutterTestVerdictPrefix FAILED - not run: $e (tests completed: 0)',
    );
    exit(kSchedUnavailableExit);
  } on Object catch (e) {
    if (e is! SchedHopeless && e is! HeavyWaitTimeout) rethrow;
    stderr.writeln('$e');
    stdout.writeln(
      '$kFlutterTestVerdictPrefix FAILED - not admitted: the '
      'machine had no room (tests completed: 0)',
    );
    exit(kHeavyHopelessExit);
  }
  final Stopwatch held = Stopwatch()..start();
  final Directory outputDir = Directory(options.outputDir)
    ..createSync(recursive: true);
  final File jsonLog = File('${outputDir.path}/flutter_test.jsonl');
  final File stderrLog = File('${outputDir.path}/flutter_test_stderr.log');

  // A shard runs as several batches (--max-suites-per-run, balanced by suite
  // time, see splitIntoBatches); every other run is one batch of "no explicit
  // files". With --experimental-faster-testing one `flutter test` compiles the
  // shard and runs each batch in a flutter_tester of its own, --testers of them
  // at a time (test_flow/test_groups.dart); otherwise each batch is a
  // `flutter test` of its own, one after another. Each batch's events are
  // appended to the same log, each starting with the reporter's own `start`
  // event.
  final List<ShardBatch> shardBatches = options.fileShard == null
      ? <ShardBatch>[(files: <String>[], load: SuiteLoad.tester)]
      : _shardBatches(
          options.fileShard!,
          timingsPath: options.suiteTimingsPath,
          maxSuitesPerRun: options.maxSuitesPerRun,
          testers: options.testers,
          sharedLinuxVm:
              Platform.isLinux &&
              options.flutterTestArgs.contains('--experimental-faster-testing'),
        );
  final List<List<String>> batches = <List<String>>[
    for (final ShardBatch b in shardBatches) b.files,
  ];

  final List<String> testArgs = packageCiDefaults(
    linuxActions:
        Platform.isLinux && Platform.environment['GITHUB_ACTIONS'] == 'true',
    processors: Platform.numberOfProcessors,
    directory: Directory.current.path,
    arguments: options.flutterTestArgs,
    appShard: options.fileShard != null,
  );
  if (!identical(testArgs, options.flutterTestArgs)) {
    stdout.writeln(
      'Test CI on ${Platform.numberOfProcessors} CPUs: ${testArgs.join(' ')}',
    );
  }

  final bool oneCompile =
      batches.length > 1 && testArgs.contains('--experimental-faster-testing');
  // The groups write it themselves.
  final IOSink? logSink = oneCompile ? null : jsonLog.openWrite();
  final IOSink stderrSink = stderrLog.openWrite();
  final List<FlutterTestRunSummary> summaries = <FlutterTestRunSummary>[];
  int exitCode = 0;
  if (oneCompile) {
    final File groupsFile = File('${outputDir.path}/test_groups.json');
    writeTestGroups(
      groupsFile,
      batches,
      testers: options.testers,
      cores: shardBatches.map((ShardBatch b) => b.load.testers).toList(),
    );
    final TestGroupOutput groups = TestGroupOutput(
      batches,
      logFile: jsonLog,
      say: stdout.writeln,
    );
    final _TestRun run = await _runFlutterTest(
      <String>[
        'test',
        '--reporter',
        'json',
        ...testArgs,
        for (final List<String> batch in batches) ...batch,
      ],
      logSink: logSink,
      stderrSink: stderrSink,
      verbose: options.verboseOutput,
      groups: groups,
      environment: <String, String>{
        kTestGroupsVariable: groupsFile.absolute.path,
      },
    );
    exitCode = run.exitCode;
    summaries.addAll(groups.close());
  }
  for (int i = 0; i < batches.length && !oneCompile; i++) {
    if (batches.length > 1) {
      stdout.writeln(
        'Batch ${i + 1}/${batches.length}: '
        '${batches[i].length} test files',
      );
    }
    final ({int exitCode, FlutterTestRunSummary summary}) run = await _runBatch(
      <String>[
        // The JSON events are both the verdict and flutter_test.jsonl.
        'test',
        '--reporter',
        'json',
        ...testArgs,
      ],
      batches[i],
      logSink: logSink,
      stderrSink: stderrSink,
      verbose: options.verboseOutput,
    );
    summaries.add(run.summary);
    if (exitCode == 0) exitCode = run.exitCode;
  }
  await logSink?.close();
  await stderrSink.close();
  final int? peak = _peakMb;
  await lease.release(exitCode: exitCode, peakMb: peak, ran: held.elapsed);
  await entry.close();
  // A holder of the machine-wide queue like a heavy.dart run: one history
  // line (heavy.dart --stats / --replay). None when no slot was taken
  // (nested under a lease, CI).
  if (lease.slot != null) {
    appendHeavyHistory(
      heavyStateDir(),
      heavyHolderEntry(
        via: kHeavyViaFlutterTestFailures,
        need: need,
        label: label,
        cwd: checkout,
        queued: lease.waited,
        ran: held.elapsed,
        exitCode: exitCode,
        peakMb: peak,
      ),
    );
  }
  if (peak != null && heavyCapHit(peak, jobCapMb)) {
    stderr.writeln(
      'heavy: MEMORY CAP HIT ($peak MB of $jobCapMb MB) -- '
      'failures in this run can come from the ceiling, not from the code; '
      'narrow the run or lower --concurrency.',
    );
  }

  final FlutterTestRunSummary summary = FlutterTestRunSummary.merge(summaries);
  final String? verdictFailure = resolveFlutterTestVerdictFailure(
    flutterExitCode: exitCode,
    summary: summary,
    minimumTests: options.minimumTests,
  );

  if (verdictFailure != null) {
    stderr.writeln(
      renderFlutterTestFailureSummary(
        summary,
        logPath: jsonLog.path,
        stderrLogPath: stderrLog.path,
        minimumTests: options.minimumTests,
      ),
    );
    await stderr.flush();
    stdout.writeln(
      '$kFlutterTestVerdictPrefix FAILED - $verdictFailure '
      '(tests completed: ${summary.testsCompleted}, '
      'flutter exit code: $exitCode)',
    );
    await stdout.flush();
    exit(exitCode != 0 ? exitCode : kHeavyRedExit);
  }

  stdout
    ..writeln('Full JSON log: ${jsonLog.path}')
    ..writeln(
      '$kFlutterTestVerdictPrefix PASSED - ${summary.testsCompleted} tests ran, '
      'all tests passed',
    );
  await stdout.flush();
}

/// This tool's Job Object (null where there is none: other hosts, CI): what
/// the load-stall watch reads the test tree's CPU time from.
HeavyJob? _job;

/// The ceiling of each test process's own job (heavy_job.dart HeavyStepJob).
int? _commandCapMb;

/// The highest of those jobs' peaks so far: the run's peak.
int? _peakMb;

typedef _TestRun = ({
  int exitCode,
  List<String> lines,
  SuiteLoadWatch watch,

  /// The suites the run was cut off on while they loaded; null when not.
  List<String>? stalled,
  String? lostCompiler,
});

/// One test process: its stdout lines go to [logSink] (and are returned for
/// parsing), its stderr to [stderrSink] and our own stderr. With [groups] the
/// lines go there instead.
Future<_TestRun> _runFlutterTest(
  List<String> flutterArgs, {
  required IOSink? logSink,
  required IOSink stderrSink,
  required bool verbose,
  TestGroupOutput? groups,
  Map<String, String>? environment,
}) async {
  // Under the runner of the package this was started in (the app and Flutter
  // packages: flutter test; pure Dart packages: dart test) -- the one rule of
  // test_flow/test_entry.dart, so CI's package loop, the dist workers and a
  // local run all enter a package's tests the same way.
  final List<String> command;
  try {
    command = testCommandFor(Directory.current.path, <String>[
      FlutterSdkExecutables.current().flutter(),
      ...flutterArgs,
    ]);
  } on TestEntryMismatch catch (e) {
    stderr.writeln(e.message);
    exit(kHeavyUsageExit);
  }
  // Tied to all it starts (test_flow/step_processes.dart): a flutter_tester
  // the flutter tool outlived ends with it.
  return inStepProcesses(capMb: _commandCapMb, (StepProcesses steps) async {
    final Process process = await steps.start(
      command.first,
      command.skip(1).toList(),
      environment: environment,
      shellOnWindows: true,
    );
    final SuiteLoadGuard guard = SuiteLoadGuard(
      onStall: (List<String> suites) => unawaited(steps.end(process)),
      cpuTime: steps.cpuTime ?? _job?.cpuTime,
      compiler: compilerWatchOf(process.pid, kills: readCgroupOomKills),
      enabled: loadsSuitesOneByOne(flutterArgs),
    );
    const Duration reportInterval = Duration(minutes: 1);
    final Timer? progress = Platform.environment['GITHUB_ACTIONS'] == 'true'
        ? Timer.periodic(reportInterval, (_) {
            final List<String> quiet = groups == null
                ? <String>[?guard.watch.quietProgress(reportInterval)]
                : groups.quietProgress(reportInterval);
            quiet.forEach(stderr.writeln);
          })
        : null;
    final List<String> jsonLines = <String>[];
    final Completer<void> stdoutDone = Completer<void>();
    final Completer<void> stderrDone = Completer<void>();
    const Utf8Decoder decoder = Utf8Decoder(allowMalformed: true);

    process.stdout
        .transform(decoder)
        .transform(const LineSplitter())
        .listen(
          (String line) {
            if (groups != null) {
              groups.addLine(line);
              if (verbose) stdout.writeln(line);
              return;
            }
            jsonLines.add(line);
            guard.watch.addLine(line);
            logSink!.writeln(line);
            if (verbose) {
              stdout.writeln(line);
            }
          },
          onDone: stdoutDone.complete,
          onError: stdoutDone.completeError,
        );

    // Always mirror the child's stderr. Native-assets / compile failures report
    // exclusively there, and swallowing it is what makes a dead run look silent
    // and therefore green.
    process.stderr
        .transform(decoder)
        .listen(
          (String chunk) {
            stderrSink.write(chunk);
            stderr.write(chunk);
          },
          onDone: stderrDone.complete,
          onError: stderrDone.completeError,
        );

    final int exitCode;
    try {
      exitCode = await process.exitCode;
      // A leftover holding the pipes would keep them open.
      await steps.end(process);
      await Future.wait(<Future<void>>[stdoutDone.future, stderrDone.future]);
    } finally {
      progress?.cancel();
      guard.stop();
    }
    final int? peak = steps.peakMb();
    final int? most = _peakMb;
    if (peak != null && (most == null || peak > most)) _peakMb = peak;
    return (
      exitCode: exitCode,
      lines: jsonLines,
      watch: guard.watch,
      stalled: guard.stalledSuites,
      lostCompiler: guard.lostCompiler,
    );
  });
}

/// One batch ([files]; none: the package's whole test/) to a summary: a run
/// cut off on a stalled suite load (test_flow/suite_load_stall.dart) is
/// retried once -- the suites that had not finished, or the whole command
/// when the batch names none -- and a second stall is the batch's failure.
Future<({int exitCode, FlutterTestRunSummary summary})> _runBatch(
  List<String> baseArgs,
  List<String> files, {
  required IOSink? logSink,
  required IOSink stderrSink,
  required bool verbose,
}) async {
  final _TestRun first = await _runFlutterTest(
    <String>[...baseArgs, ...files],
    logSink: logSink,
    stderrSink: stderrSink,
    verbose: verbose,
  );
  final List<String>? stalled = first.stalled;
  if (stalled == null) {
    return (
      exitCode: first.exitCode,
      summary: parseFlutterTestJsonEvents(first.lines),
    );
  }
  if (first.watch.reportedFailure) {
    stderr.writeln(
      'Loader stalled after a test error; preserving the failure: '
      '${jsonEncode(stalled)}',
    );
    return (
      exitCode: kHeavyRedExit,
      summary: parseFlutterTestJsonEvents(first.lines),
    );
  }
  stderr.writeln(
    loadStallMessage(
      stalled,
      kSuiteLoadStallLimit,
      lostCompiler: first.lostCompiler,
    ),
  );
  final List<String>? rerun = rerunAfterLoadStall(files, first.watch.finished);
  final _TestRun retry = await _runFlutterTest(
    <String>[...baseArgs, ...(rerun ?? files)],
    logSink: logSink,
    stderrSink: stderrSink,
    verbose: verbose,
  );
  if (retry.stalled != null) {
    stderr.writeln(
      loadStallMessage(
        retry.stalled!,
        kSuiteLoadStallLimit,
        again: true,
        lostCompiler: retry.lostCompiler,
      ),
    );
    // No `done` event: the verdict reports a run that never finished.
    return (
      exitCode: retry.exitCode == 0 ? 1 : retry.exitCode,
      summary: parseFlutterTestJsonEvents(retry.lines),
    );
  }
  final FlutterTestRunSummary second = parseFlutterTestJsonEvents(retry.lines);
  return (
    exitCode: retry.exitCode,
    summary: rerun == null
        ? second
        : mergeAfterLoadStall(first.watch.finishedLines(first.lines), second),
  );
}

class _FlutterTestFailureOptions {
  const _FlutterTestFailureOptions({
    required this.outputDir,
    required this.verboseOutput,
    required this.minimumTests,
    required this.flutterTestArgs,
    required this.fileShard,
    required this.waitMaxMinutes,
    required this.maxSuitesPerRun,
    required this.testers,
    required this.suiteTimingsPath,
  });

  final String outputDir;
  final bool verboseOutput;
  final int minimumTests;
  final List<String> flutterTestArgs;
  final TestFileShard? fileShard;

  /// How long to queue for the heavy-run lease before failing; 0 (the
  /// default) waits in the queue until admitted.
  final int waitMaxMinutes;

  /// With `--file-shard`: run the shard as batches of at most this many suites,
  /// each in a process of its own (see [splitIntoBatches]); 0 = one run.
  final int maxSuitesPerRun;

  /// With `--max-suites-per-run` and `--experimental-faster-testing`: how many
  /// of those processes run at a time (test_flow/test_groups.dart). By default
  /// what the environment says ([_testersIn]).
  final int testers;

  /// With `--file-shard`: the timing table the partition is balanced by
  /// (test_flow/suite_timings.dart); null = the checked-in one. Every shard
  /// of one run must be given the same table.
  final String? suiteTimingsPath;

  /// main.yml runs this program of whatever pull request it tests, and an older
  /// one would hand an option it does not know on to `flutter test`.
  static int _testersIn(Map<String, String> environment) {
    final String raw = environment['FUSHI_UNIT_TESTERS'] ?? '1';
    final int? testers = int.tryParse(raw);
    if (testers != null && testers > 0) return testers;
    stderr.writeln('Invalid FUSHI_UNIT_TESTERS: $raw');
    exit(kHeavyUsageExit);
  }

  static _FlutterTestFailureOptions parse(List<String> args) {
    String outputDir = '../.codex-test/flutter-test';
    bool verboseOutput = false;
    int minimumTests = 1;
    final List<String> flutterTestArgs = <String>[];
    TestFileShard? fileShard;
    int waitMaxMinutes = 0;
    int maxSuitesPerRun = 0;
    int testers = _testersIn(Platform.environment);
    String? suiteTimingsPath;

    for (final String arg in args) {
      if (arg.startsWith('--wait-max-min=')) {
        final String raw = arg.substring('--wait-max-min='.length);
        final int? parsed = int.tryParse(raw);
        if (parsed == null || parsed < 0) {
          stderr.writeln('Invalid --wait-max-min value: $raw');
          exit(kHeavyUsageExit);
        }
        waitMaxMinutes = parsed;
      } else if (arg.startsWith('--output-dir=')) {
        outputDir = arg.substring('--output-dir='.length);
      } else if (arg.startsWith('--min-tests=')) {
        final String raw = arg.substring('--min-tests='.length);
        final int? parsed = int.tryParse(raw);
        if (parsed == null || parsed < 0) {
          stderr.writeln('Invalid --min-tests value: $raw');
          exit(kHeavyUsageExit);
        }
        minimumTests = parsed;
      } else if (arg.startsWith('--file-shard=')) {
        final String raw = arg.substring('--file-shard='.length);
        fileShard = TestFileShard.tryParse(raw);
        if (fileShard == null) {
          stderr.writeln(
            'Invalid --file-shard value: $raw '
            '(expected <index>/<total>, 0 <= index < total)',
          );
          exit(kHeavyUsageExit);
        }
      } else if (arg.startsWith('--max-suites-per-run=')) {
        final String raw = arg.substring('--max-suites-per-run='.length);
        final int? parsed = int.tryParse(raw);
        if (parsed == null || parsed < 1) {
          stderr.writeln('Invalid --max-suites-per-run value: $raw');
          exit(kHeavyUsageExit);
        }
        maxSuitesPerRun = parsed;
      } else if (arg.startsWith('--testers=')) {
        final String raw = arg.substring('--testers='.length);
        final int? parsed = int.tryParse(raw);
        if (parsed == null || parsed < 1) {
          stderr.writeln('Invalid --testers value: $raw');
          exit(kHeavyUsageExit);
        }
        testers = parsed;
      } else if (arg.startsWith('--suite-timings=')) {
        suiteTimingsPath = arg.substring('--suite-timings='.length);
        if (!File(suiteTimingsPath).existsSync()) {
          // A missing table would silently fall back to estimates and give
          // this shard a partition different from its siblings'.
          stderr.writeln('--suite-timings: no such file: $suiteTimingsPath');
          exit(kHeavyUsageExit);
        }
      } else if (arg == '--verbose-output') {
        verboseOutput = true;
      } else {
        flutterTestArgs.add(arg);
      }
    }

    if ((maxSuitesPerRun > 0 || suiteTimingsPath != null) &&
        fileShard == null) {
      // Batching and the timing table need the explicit file list that only
      // --file-shard builds.
      stderr.writeln(
        '--max-suites-per-run / --suite-timings need --file-shard',
      );
      exit(kHeavyUsageExit);
    }

    if (testers > 1 &&
        (maxSuitesPerRun == 0 ||
            !flutterTestArgs.contains('--experimental-faster-testing'))) {
      // Without them there is nothing to run side by side.
      stderr.writeln(
        '--testers needs --max-suites-per-run and '
        '--experimental-faster-testing',
      );
      exit(kHeavyUsageExit);
    }

    return _FlutterTestFailureOptions(
      outputDir: outputDir,
      verboseOutput: verboseOutput,
      minimumTests: minimumTests,
      flutterTestArgs: flutterTestArgs,
      fileShard: fileShard,
      waitMaxMinutes: waitMaxMinutes,
      maxSuitesPerRun: maxSuitesPerRun,
      testers: testers,
      suiteTimingsPath: suiteTimingsPath,
    );
  }
}

/// This shard's suites under `test/` (the directory `flutter test` scans by
/// default), cut into the batches it runs as: passed as explicit paths so the
/// other shards' suites are never compiled here. Do not combine
/// `--file-shard` with explicit test paths. Balanced by the measured suite
/// times in [timingsPath] (default [kSuiteTimingsPath]; see
/// test_flow/suite_timings.dart), the same partition `dart
/// tool/test_file_shard.dart` prints.
List<ShardBatch> _shardBatches(
  TestFileShard shard, {
  required String? timingsPath,
  required int maxSuitesPerRun,
  required int testers,
  required bool sharedLinuxVm,
}) {
  final TestFilePartition partition = appTestFilePartition(
    total: shard.total,
    timingsPath: timingsPath,
  );
  final List<String> selected = partition.shards[shard.index];
  if (selected.isEmpty) {
    // An empty path list would make `flutter test` fall back to the WHOLE
    // test/ directory, silently turning this shard into a full run.
    stderr.writeln(
      'File shard ${shard.index}/${shard.total} is empty '
      '(${partition.weights.length} test files); lower --file-shard total.',
    );
    exit(kHeavyUsageExit);
  }
  stdout.writeln(
    'File shard ${shard.index}/${shard.total}: '
    '${selected.length} of ${partition.weights.length} test files, '
    '~${(partition.predictedMs(selected) / 60000).toStringAsFixed(1)} '
    'suite-minutes (${partition.measured} of ${partition.weights.length} '
    'suites have a measured time in ${timingsPath ?? kSuiteTimingsPath})',
  );
  final List<ShardBatch> batches = maxSuitesPerRun > 0
      ? planShardBatches(
          selected,
          partition.weights,
          maxSuitesPerRun,
          testers: testers,
          sharedLinuxVm: sharedLinuxVm,
          loadOf: (String path) => distSuiteLoad(
            suiteSourceWithOwner(
              path,
              (String p) => File(p).readAsStringSync(),
            ),
          ),
        )
      : <ShardBatch>[(files: selected, load: SuiteLoad.tester)];
  if (batches.length > 1) {
    stdout.writeln(
      'Batches (predicted suite-minutes): '
      '${batches.map((ShardBatch b) => '${(partition.predictedMs(b.files) / 60000).toStringAsFixed(1)}${b.load == SuiteLoad.browser ? ' (browser)' : ''}').join(' / ')}',
    );
  }
  return batches;
}
