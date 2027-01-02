// This machine's executor for the test batches the scheduler hands back to
// a job's client (SchedRunLocal, sched_dist_job.dart): `flutter test` /
// `dart test` with the JSON reporter, or desktop integration tests, in this
// checkout, without a run-long lease: the daemon admits each batch on its own, and each
// process of a batch runs tied to all it starts (test_flow/step_processes.dart:
// a Job Object with the memory ceiling on Windows, a process group on POSIX),
// which is ended whole when it exits, times out, or the batch is cancelled.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import '../test_flow/dist_plan.dart'
    show
        distTestRunnerOf,
        isDistItestPath,
        kDistCoverageConcurrency,
        kDistItestEntryPath,
        splitByPathChars;
import '../test_flow/dist_results.dart'
    show distItestReport, expandDistItestReports, kDriveProgressLine;
import '../test_flow/flutter_sdk_executables.dart';
import '../test_flow/heavy_budget.dart' show kDefaultTestConcurrency;
import '../test_flow/host_native_libs.dart';
import '../test_flow/hung_tests.dart' show kBatchTimedOut;
import '../test_flow/step_processes.dart';
import '../test_flow/suite_reads.dart' show SuiteReadsRecorder;
import '../test_flow/heavy_job.dart' show readCgroupOomKills;
import '../test_flow/suite_load_stall.dart'
    show
        SuiteLoadGuard,
        compilerWatchOf,
        endTestersUnder,
        kTestHungLimit,
        testHungMessage,
        kCompilerKilled,
        kSuiteLoadStalled,
        loadsSuitesOneByOne,
        loadStallMessage;
import 'sched_proc.dart'
    show
        DistWorkerStalled,
        collectDistProcess,
        distBashExecutable,
        distEffectiveConcurrency,
        distTestEnvironment,
        kDistLocalNativeCeiling,
        kDistLocalNativeStall,
        kLocalMaxCommandChars;
import 'sched_work.dart';
import 'sched_worker_config.dart' show kDistAliveMarker;

/// What one local batch came to. Same shape as a remote batch once its
/// lines are parsed: raw JSON reporter lines (itest: expanded fushiItest
/// reports), lcov texts of a coverage batch taken out.
class SchedLocalRun {
  const SchedLocalRun({
    required this.exitCode,
    required this.lines,
    this.coverage = const <String>[],
    this.infraError,
    this.cancelled = false,
    this.peakMb,
    this.cpu,
  });

  final int exitCode;
  final List<String> lines;
  final List<String> coverage;

  /// The batch got no fair run (timed out, could not start).
  final String? infraError;

  /// Stopped by [SchedLocalBatch.cancel]: no result at all.
  final bool cancelled;

  /// Peak committed memory of the batch's process trees (Job Objects), when
  /// the OS says.
  final int? peakMb;

  /// The processor time of all it ran, when the OS says.
  final Duration? cpu;
}

/// One batch for [SchedLocalExecutor.start].
class SchedLocalBatchRequest {
  const SchedLocalBatchRequest({
    required this.task,
    required this.files,
    required this.environment,
    required this.timeout,
    required this.stderrLog,
    this.onLine,
  });

  /// The scheduler's task id (for logs).
  final String task;

  /// Suite paths relative to the package (itest: `integration_test/...`).
  final List<String> files;

  /// Added to the children's environment (SchedRunLocal.childEnvironment).
  final Map<String, String> environment;
  final Duration timeout;

  /// Gets the children's stderr (and the itest launches' whole output).
  final IOSink stderrLog;

  /// Sees every stdout line as it comes.
  final void Function(String line)? onLine;
}

/// A local batch in flight.
abstract class SchedLocalBatch {
  Future<SchedLocalRun> get done;

  /// Kills the batch's process tree; [done] then completes cancelled.
  Future<void> cancel();
}

/// Runs a job's local batches. [prepare] is called once before the first
/// one; non-null is why this machine cannot run any. Past [lockWaitMax] (null:
/// no bound) of waiting for the checkout's worktree lock, which only getting
/// the native libraries ready needs, it throws [HeavyWaitTimeout].
abstract class SchedLocalExecutor {
  Future<String?> prepare(
    void Function(String line) log, {
    Duration? lockWaitMax,
  });

  SchedLocalBatch start(SchedLocalBatchRequest request);
}

/// The real executor: processes in [repoRoot]/[work.package].
class SchedLocalRunner implements SchedLocalExecutor {
  SchedLocalRunner({
    required this.repoRoot,
    required this.work,
    this.capMb,
    this.concurrency = kDefaultTestConcurrency,
    this.nativeLibs = true,
  });

  final String repoRoot;
  final SchedTestWork work;

  /// The memory ceiling of each process tree of a batch (heavy_job.dart
  /// heavyLocalJobCapMb: this machine's limit; Windows Job Objects); null =
  /// none.
  final int? capMb;

  /// Test processes per batch before [SchedTestWork.concurrency] caps it.
  final int concurrency;

  /// Check (and prepare) the host native libraries in [prepare]; tests of
  /// this file turn it off.
  final bool nativeLibs;

  String get _fushiDir => '$repoRoot/fushi';

  /// The integration test app was built by an earlier batch of this job.
  bool _itestBuilt = false;

  /// Serializes itest batches (one app build, one data root at a time).
  Future<void> _itestTurn = Future<void>.value();

  @override
  Future<String?> prepare(
    void Function(String line) log, {
    Duration? lockWaitMax,
  }) async {
    // pub workspace: the resolution lands in the workspace root's .dart_tool.
    if (!File('$repoRoot/.dart_tool/package_config.json').existsSync() &&
        !File(
          '$repoRoot/${work.package}/.dart_tool/package_config.json',
        ).existsSync()) {
      return 'local checkout has no pub get yet; run '
          'tool/setup_worktree.ps1 first';
    }
    // The batches run on the checkout's Flutter SDK entry (the patched SDK
    // heavy.dart built / reused for it); without one they would silently
    // build on an unpatched SDK.
    if (File('$repoRoot/fushi/tool/flutter_sdk_store.dart').existsSync() &&
        recordedSdkEntry(repoRoot) == null) {
      return 'local checkout has no Flutter SDK entry (.dart_tool/'
          'fushi_flutter_root); run bash ci/apply-patches.sh first';
    }
    // Without process groups (POSIX: no perl) what a batch leaves behind
    // would outlive it: not one batch here.
    final String? noGroups = stepProcessesUnavailable();
    if (noGroups != null) return noGroups;
    if (!nativeLibs) return null;
    // The prebuilt native libraries the tests load must be what this
    // checkout's source builds (check, prepare when they do not match,
    // refuse when they cannot be), as a remote prepare builds them.
    final HostNativeLibsResult native = await ensureHostNativeLibs(
      repoRoot: repoRoot,
      check: runHostNativeCaptured,
      prepare: (List<String> argv) => _prepareNativeLibs(argv, log),
      waitMax: lockWaitMax,
      log: log,
    );
    log(native.message.split('\n').first);
    return native.ok ? null : native.message;
  }

  /// Runs the native library preparation [argv], bounded like a remote
  /// prepare's native phase: silence for [kDistLocalNativeStall], or
  /// [kDistLocalNativeCeiling] in all, means it hangs.
  Future<HostNativeStep> _prepareNativeLibs(
    List<String> argv,
    void Function(String line) log,
  ) async {
    final StepProcesses step = StepProcesses();
    final ({ProcessResult result, bool stalled, bool overran}) done;
    try {
      final Process p = await step.start(
        argv.first,
        argv.sublist(1),
        workingDirectory: repoRoot,
      );
      unawaited(p.stdin.close());
      done = await collectDistProcess(
        p,
        stallAfter: kDistLocalNativeStall,
        ceiling: kDistLocalNativeCeiling,
        kill: () => step.end(p),
        afterExit: () => step.end(p),
      );
    } finally {
      // What the preparation left behind (a build's compiler servers) ends
      // with it.
      await step.close();
    }
    if (done.stalled || done.overran) {
      throw DistWorkerStalled(
        '${argv.join(' ')} '
        '${done.stalled ? 'printed nothing for ${kDistLocalNativeStall.inMinutes} min' : 'was still running after ${kDistLocalNativeCeiling.inMinutes} min'} '
        'and was killed',
      );
    }
    final ProcessResult r = done.result;
    return (exitCode: r.exitCode, output: '${r.stdout}${r.stderr}');
  }

  @override
  SchedLocalBatch start(SchedLocalBatchRequest request) {
    final _LocalBatch batch = _LocalBatch(request, capMb);
    batch.done =
        (request.files.any(isDistItestPath)
                ? _serializedItests(batch)
                : _runTests(batch))
            .catchError(
              (Object e) => batch.result(
                exitCode: -1,
                lines: const <String>[],
                infraError: 'could not run: $e',
              ),
            );
    return batch;
  }

  Future<SchedLocalRun> _serializedItests(_LocalBatch batch) {
    final Completer<void> mine = Completer<void>();
    final Future<void> before = _itestTurn;
    _itestTurn = mine.future;
    return before.then((_) => _runItests(batch)).whenComplete(mine.complete);
  }

  Map<String, String> _environment(SchedLocalBatchRequest r) =>
      <String, String>{
        ...distTestEnvironment(Platform.environment),
        ...r.environment,
      };

  Future<SchedLocalRun> _runTests(_LocalBatch batch) async {
    final SchedLocalBatchRequest r = batch.request;
    final String dir = '$repoRoot/${work.package}';
    final bool dart =
        distTestRunnerOf(File('$dir/pubspec.yaml').readAsStringSync()) ==
        'dart';
    final bool coverage = work.coverage && !dart;
    final List<String> args = <String>[
      for (final String a in work.flutterArgs)
        if (a != '--coverage') a,
    ];
    // cmd.exe (flutter.bat) caps a command line at 8191 characters, so a big
    // batch runs as several back-to-back processes; their event streams are
    // concatenated (each starts with its own `start` event).
    final List<String> lines = <String>[];
    final List<String> lcov = <String>[];
    final Stopwatch elapsed = Stopwatch()..start();
    int exitCode = 0;
    int part = 0;
    // Coverage is never answered from a remembered green.
    final SuiteReadsRecorder? reads = work.coverage
        ? null
        : await SuiteReadsRecorder.begin(repoRoot, dart: dart);
    Future<List<String>> recorded() async =>
        await reads?.finish() ?? const <String>[];
    try {
      for (final List<String> chunk in splitByPathChars(
        r.files,
        kLocalMaxCommandChars,
      )) {
        if (batch.cancelled) break;
        final File? covFile = coverage
            ? File(
                '${Directory.systemTemp.path}/sched_cov_${pid}_${r.task}_${part++}.info',
              )
            : null;
        final Process process = await batch.start(
          dart
              ? FlutterSdkExecutables.current(checkout: repoRoot).dart()
              : FlutterSdkExecutables.current(checkout: repoRoot).flutter(),
          <String>[
            'test',
            if (!dart) '--no-pub',
            '--reporter',
            'json',
            if (covFile != null)
              '--concurrency=$kDistCoverageConcurrency'
            else
              '--concurrency=${distEffectiveConcurrency(concurrency, work.concurrency)}',
            if (covFile != null) ...<String>[
              '--coverage',
              '--coverage-path=${covFile.path}',
            ],
            ...args,
            ...chunk,
          ],
          workingDirectory: dir,
          environment: <String, String>{
            ..._environment(r),
            ...?reads?.environment,
          },
          includeParentEnvironment: false,
          shellOnWindows: true,
        );
        reads?.started();
        final _Drive run = await batch.drive(
          process,
          timeout: _left(r.timeout, elapsed),
          // A `flutter test` loads its suites one by one: a load that stops
          // is ended here and the batch counts as an infrastructure failure
          // (the scheduler runs its suites again, elsewhere if it can).
          watchLoad: !dart,
          recoverFailedLoads: !coverage && loadsSuitesOneByOne(args),
        );
        if (covFile != null && covFile.existsSync()) {
          lcov.add(covFile.readAsStringSync());
          covFile.deleteSync();
        }
        lines.addAll(run.lines);
        if (exitCode == 0) exitCode = run.exitCode;
        if (run.infraError != null) {
          return await batch.result(
            exitCode: run.exitCode,
            lines: <String>[...lines, ...await recorded()],
            coverage: lcov,
            infraError: run.infraError,
          );
        }
      }
    } on ProcessException catch (e) {
      await recorded();
      return await batch.result(
        exitCode: -1,
        lines: lines,
        infraError: 'could not start: ${e.message}',
      );
    }
    return await batch.result(
      exitCode: exitCode,
      lines: <String>[...lines, ...await recorded()],
      coverage: lcov,
    );
  }

  /// Integration tests: the app is built once per job from the generated
  /// entry (tool/dist_test/itest_entry.sh), then each file is one
  /// `flutter drive` launch of that binary under a fresh data root, off
  /// screen; Windows launches go through tool/run_windows_itest.ps1, Linux
  /// ones get an X server and a session bus of their own, as in
  /// tool/dist_test/worker_run.sh.
  Future<SchedLocalRun> _runItests(_LocalBatch batch) async {
    final SchedLocalBatchRequest r = batch.request;
    if (!r.files.every(isDistItestPath)) {
      return await batch.result(
        exitCode: -1,
        lines: const <String>[],
        infraError: 'integration tests run in batches of their own',
      );
    }
    final Stopwatch elapsed = Stopwatch()..start();
    final List<String> reports = <String>[];
    int exitCode = 0;
    String? buildFailure;
    try {
      if (!_itestBuilt) {
        r.stderrLog.writeln('== building the integration test app');
        final _Drive build = await batch.drive(
          await batch.start(
            FlutterSdkExecutables.current(checkout: repoRoot).flutter(),
            <String>[
              'build',
              Platform.operatingSystem,
              '--debug',
              '--no-pub',
              '-t',
              await _writeItestEntry(),
            ],
            workingDirectory: _fushiDir,
            shellOnWindows: true,
          ),
          timeout: _left(r.timeout, elapsed),
          echo: true,
        );
        if (build.infraError != null) {
          return await batch.result(
            exitCode: build.exitCode,
            lines: const <String>[],
            infraError: build.infraError,
          );
        }
        if (build.exitCode == 0) {
          _itestBuilt = true;
        } else {
          buildFailure = build.lines
              .skip(build.lines.length > 40 ? build.lines.length - 40 : 0)
              .join('\n');
        }
      }
      for (final String file in r.files) {
        if (batch.cancelled) break;
        final Stopwatch sw = Stopwatch()..start();
        int status;
        String tail;
        if (buildFailure != null) {
          status = 1;
          tail = 'the app did not build:\n$buildFailure';
        } else {
          r.stderrLog.writeln('== $file');
          final _Drive run = await batch.drive(
            await _startItest(batch, file),
            timeout: _left(r.timeout, elapsed),
            echo: true,
          );
          if (run.infraError != null) {
            return await batch.result(
              exitCode: run.exitCode,
              lines: expandDistItestReports(reports),
              infraError: run.infraError,
            );
          }
          status = run.exitCode;
          final Directory? evidence = _itestEvidence(run.lines);
          tail = _itestTail(run.lines, evidence);
          // A green launch's evidence is of no further use; a red one's
          // stays for the triage.
          if (status == 0 && evidence != null && evidence.existsSync()) {
            try {
              evidence.deleteSync(recursive: true);
            } on FileSystemException {
              // WebView2 can hold its profile a moment past the app's exit.
            }
          }
        }
        if (exitCode == 0) exitCode = status;
        reports.add(
          distItestReport(
            path: file,
            exitCode: status,
            ms: sw.elapsedMilliseconds,
            tail: tail,
          ),
        );
      }
    } on ProcessException catch (e) {
      return await batch.result(
        exitCode: -1,
        lines: expandDistItestReports(reports),
        infraError: 'could not start: ${e.message}',
      );
    }
    return await batch.result(
      exitCode: exitCode,
      lines: expandDistItestReports(reports),
    );
  }

  /// Writes [kDistItestEntryPath] when its content changed (an unchanged
  /// file keeps the build incremental); returns its path.
  Future<String> _writeItestEntry() async {
    final ProcessResult r = await Process.run(distBashExecutable(), <String>[
      'tool/dist_test/itest_entry.sh',
    ], workingDirectory: _fushiDir);
    if (r.exitCode != 0) {
      throw ProcessException('bash', <String>[
        'tool/dist_test/itest_entry.sh',
      ], 'itest_entry.sh failed: ${r.stderr}');
    }
    final File entry = File('$_fushiDir/$kDistItestEntryPath');
    final String text = '${r.stdout}';
    if (!entry.existsSync() || entry.readAsStringSync() != text) {
      entry
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    }
    return kDistItestEntryPath;
  }

  Future<Process> _startItest(_LocalBatch batch, String file) {
    final SchedLocalBatchRequest r = batch.request;
    if (Platform.isWindows) {
      return batch.start(
        'powershell',
        <String>[
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-File',
          '$_fushiDir/tool/run_windows_itest.ps1',
          '-Target',
          kDistItestEntryPath,
          '-ApplicationBinary',
          // Absolute: flutter looks a relative binary up on PATH on Windows.
          File(
            '$_fushiDir/build/windows/x64/runner/Debug/fushi.exe',
          ).absolute.path,
          '-DistItest',
          file,
        ],
        workingDirectory: _fushiDir,
        environment: _environment(r),
        includeParentEnvironment: false,
      );
    }
    final Directory root = Directory.systemTemp.createTempSync('sched_itest_');
    final String flutter = FlutterSdkExecutables.current(
      checkout: repoRoot,
    ).flutter();
    final bool linux = Platform.isLinux;
    return batch.start(
      linux ? 'xvfb-run' : flutter,
      <String>[
        if (linux) ...<String>[
          '-a',
          '-s',
          '-screen 0 1280x800x24',
          'dbus-run-session',
          '--',
          flutter,
        ],
        'drive',
        '--no-pub',
        '-d',
        Platform.operatingSystem,
        '--driver=test_driver/integration_test.dart',
        '-t',
        kDistItestEntryPath,
        '--use-application-binary=${linux ? 'build/linux/${Abi.current() == Abi.linuxArm64 ? 'arm64' : 'x64'}/debug/bundle/fushi' : 'build/macos/Build/Products/Debug/fushi.app'}',
      ],
      workingDirectory: _fushiDir,
      environment: <String, String>{
        ..._environment(r),
        'FUSHI_TEST_HIDDEN': '1',
        'FUSHI_TEST_ROOT': root.path,
        'FUSHI_TEST_RUN_ID': 'sched-itest-$pid',
        'FUSHI_DIST_ITEST': file,
        if (linux) 'GDK_BACKEND': 'x11',
      },
      includeParentEnvironment: false,
    );
  }

  /// The evidence directory run_windows_itest.ps1 printed, if any.
  Directory? _itestEvidence(List<String> output) {
    const String marker = '[itest] evidence: ';
    for (final String line in output.reversed) {
      final int at = line.indexOf(marker);
      if (at >= 0) return Directory(line.substring(at + marker.length).trim());
    }
    return null;
  }

  /// The end of a launch's output: on Windows the runner keeps flutter's
  /// output in [evidence]/command.log.
  String _itestTail(List<String> output, Directory? evidence) {
    final File? log = evidence == null
        ? null
        : File('${evidence.path}/command.log');
    final List<String> all = log != null && log.existsSync()
        ? log.readAsLinesSync()
        : output;
    return <String>[
      ...all.where(kDriveProgressLine.hasMatch),
      '...',
      ...all.skip(all.length > 40 ? all.length - 40 : 0),
    ].join('\n');
  }
}

Duration _left(Duration timeout, Stopwatch elapsed) {
  final Duration d = timeout - elapsed.elapsed;
  return d.isNegative ? Duration.zero : d;
}

/// One process's collected output.
class _Drive {
  const _Drive({required this.exitCode, required this.lines, this.infraError});

  final int exitCode;
  final List<String> lines;
  final String? infraError;
}

class _LocalBatch implements SchedLocalBatch {
  _LocalBatch(this.request, int? capMb)
    : _processes = StepProcesses(capMb: capMb);

  final SchedLocalBatchRequest request;

  /// The batch's processes, each tied to all it starts.
  final StepProcesses _processes;
  Process? _process;
  bool cancelled = false;

  @override
  late final Future<SchedLocalRun> done;

  @override
  Future<void> cancel() async {
    cancelled = true;
    final Process? p = _process;
    if (p != null) await _processes.end(p);
  }

  /// Starts one process of the batch ([StepProcesses.start]).
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool shellOnWindows = false,
  }) => _processes.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: includeParentEnvironment,
    shellOnWindows: shellOnWindows,
  );

  /// Collects [process]'s stdout lines (to [SchedLocalBatchRequest.onLine]
  /// as they come), mirrors stderr into the batch's stderr log, kills the
  /// tree after [timeout]. [echo]: stdout goes to the log too.
  Future<_Drive> drive(
    Process process, {
    required Duration timeout,
    bool echo = false,
    bool watchLoad = false,
    bool recoverFailedLoads = false,
  }) async {
    _process = process;
    if (cancelled) unawaited(_processes.end(process));
    unawaited(process.stdin.close());
    const Utf8Decoder decoder = Utf8Decoder(allowMalformed: true);
    final List<String> lines = <String>[];
    // Followed through the JSON reporter on stdout, with this batch's Windows
    // job or Linux group CPU time. Without a reading nothing is judged.
    late final SuiteLoadGuard? load;
    load = watchLoad
        ? SuiteLoadGuard(
            recoverFailedLoads: recoverFailedLoads,
            onStall: (List<String> suites) {
              request.stderrLog.writeln(
                loadStallMessage(
                  suites,
                  load!.stalledAfter,
                  lostCompiler: load.lostCompiler,
                ),
              );
              unawaited(_processes.end(process));
            },
            onHung: (List<String> tests) => request.stderrLog.writeln(
              testHungMessage(
                tests,
                kTestHungLimit,
                endTestersUnder(process.pid),
              ),
            ),
            cpuTime: _processes.cpuTime,
            compiler: compilerWatchOf(process.pid, kills: readCgroupOomKills),
          )
        : null;
    final Future<void> out = process.stdout
        .transform(decoder)
        .transform(const LineSplitter())
        .forEach((String line) {
          load?.watch.addLine(line);
          lines.add(line);
          if (echo) request.stderrLog.writeln(line);
          request.onLine?.call(line);
        });
    final Future<void> err = process.stderr
        .transform(decoder)
        .transform(const LineSplitter())
        .forEach((String line) {
          if (line.trim() == kDistAliveMarker) return;
          request.stderrLog.writeln(line);
        });
    bool timedOut = false;
    final Timer timer = Timer(timeout, () {
      timedOut = true;
      unawaited(_processes.end(process));
    });
    final int exitCode = await process.exitCode;
    timer.cancel();
    load?.stop();
    // Also after a normal exit: what it left behind (a flutter_tester whose
    // flutter tool went first) ends with it, and lets go of the pipes.
    await _processes.end(process);
    _process = null;
    try {
      await Future.wait(<Future<void>>[
        out,
        err,
      ]).timeout(const Duration(seconds: 10));
    } on TimeoutException {
      // A survivor out of reach holds the pipes open: keep what arrived.
    }
    return _Drive(
      exitCode: exitCode,
      lines: lines,
      infraError: timedOut
          ? '$kBatchTimedOut ${timeout.inMinutes} min and was killed'
          : load?.lostCompiler != null
          ? '$kCompilerKilled (${load!.lostCompiler}) and the run was ended'
          : load?.stalledSuites != null
          ? '$kSuiteLoadStalled (${load!.stalledSuites!.join(', ')}) and '
                'was killed'
          : null,
    );
  }

  /// The batch's result, once whatever it still runs has ended.
  Future<SchedLocalRun> result({
    required int exitCode,
    required List<String> lines,
    List<String> coverage = const <String>[],
    String? infraError,
  }) async {
    await _processes.close();
    final int? peak = _processes.peakMb();
    return SchedLocalRun(
      exitCode: exitCode,
      lines: lines,
      coverage: coverage,
      infraError: cancelled ? 'cancelled' : infraError,
      cancelled: cancelled,
      peakMb: peak,
      cpu: _processes.cpuTime?.call(),
    );
  }
}
