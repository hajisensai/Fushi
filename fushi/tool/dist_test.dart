import 'dart:async';
import 'dart:io';

import 'sched/sched_client.dart';
import 'sched/sched_dist_job.dart';
import 'test_flow/hosted_queue.dart' show isAssistedUnit, isGreenWatchUnit;
import 'sched/sched_entry.dart';
import 'sched/sched_local_task.dart';
import 'sched/sched_model.dart'
    show
        kSchedAssistPurpose,
        SchedJobKind,
        SchedPriority,
        kSchedLocalNode,
        kSchedPriorityEnv;
import 'sched/sched_work.dart';
import 'sched/sched_remote_cloud.dart' show CloudPool, schedCloudPools;
import 'sched/sched_worker_config.dart';
import 'test_flow/dist_node_fault.dart' show kDistNodeFaultsFile;
import 'test_flow/dist_plan.dart';
import 'test_flow/heavy_budget.dart';
import 'test_flow/heavy_exit_codes.dart';
import 'test_flow/analyze_two_step.dart' show twoStepAnalyzeCommand;
import 'test_flow/heavy_i18n.dart' show heavyCommandAnalyzesApp, heavyI18nDart;
import 'test_flow/heavy_job.dart';
import 'test_flow/heavy_offload.dart'
    show
        DistTestArgs,
        DistTestArgsParse,
        DistTestArgsRejected,
        heavyEnvReadHere,
        heavyOffloadConfig,
        heavySourcesRead,
        parseDistTestArgs;
import 'test_flow/heavy_scope.dart';
import 'test_flow/heavy_urgent.dart';
import 'test_flow/path_list_file.dart';
import 'test_flow/step_processes.dart';
import 'test_flow/heavy_aside.dart' show kHeavyAside, runHeavyAside;
import 'test_flow/light_client.dart';
import 'test_flow/test_entry.dart' show TestRunner, testRunnerOfDir;

/// Runs the unit tests spread over several machines -- a thin command line
/// over the machine's scheduler (tool/sched/, sched/sched_dist_job.dart),
/// which decides which node runs which batch.
///
///   cd fushi
///   dart tool/dist_test.dart                     # all of test/
///   dart tool/dist_test.dart test/reader         # a subtree / files
///   dart tool/dist_test.dart --files-from=list.txt
///                                                # the paths of a list
///                                                # file, one per line
///                                                # (`-`: stdin); a list
///                                                # of hundreds goes here,
///                                                # not on the command line
///                                                # (cmd.exe behind dart.bat
///                                                # stops at 8191 chars)
///   dart tool/dist_test.dart --workers=self-mac  # only these nodes
///                                                # (`local`: this machine)
///   dart tool/dist_test.dart --no-local          # not on this machine
///   dart tool/dist_test.dart --status            # = heavy.dart --status
///   dart tool/dist_test.dart --dry-run           # show what would run
///   dart tool/dist_test.dart --itest             # the desktop integration
///                                                # tests of dist_itests.json
///   dart tool/dist_test.dart --analyze [paths]   # flutter analyze on any
///                                                # node; with
///                                                # --analyzer=dart dart
///                                                # analyze, with
///                                                # --package=packages/<name>
///                                                # from there (paths as
///                                                # typed there, ../ allowed
///                                                # into fushi/ packages/*)
///   dart tool/dist_test.dart --package=packages/fushi_engine [paths]
///                                                # a workspace package's tests
///                                                # (pure Dart ones: dart test)
///   dart tool/dist_test.dart --coverage [--coverage-out=lcov.info]
///                                                # lcov merged from every batch
///   dart tool/dist_test.dart --build -- flutter build apk --release
///   dart tool/dist_test.dart --build -- gradlew :app:assembleRelease
///                                                # compile check on any node;
///                                                # red elsewhere: built here
///                                                # once more
///   --max-minutes=N  stop after N minutes (124); --concurrency=N  at most N
///   test processes per batch; --output-dir=DIR  run.log / batches.jsonl
///   (default .codex-test/dist/<runId>/)
///   --as-hosted  every suite once and on Linux, as a shard on GitHub runs it
///   (test_flow/release_assist.dart)
///   --priority=gate  the merge gate's class (sched_model.dart
///   SchedPriority): placed before every ordinary job; without the flag
///   the FUSHI_SCHED_PRIORITY variable (kSchedPriorityEnv), else normal.
///   Only tool/local_gate.dart asks, through the variable
///   (test/tools/sched_priority_test.dart).
///   --urgent="<reason>"  (or FUSHI_SCHED_URGENT) a repair or a speed-up
///   others wait for: before every other job within a share of the slots'
///   time (test_flow/heavy_urgent.dart)
///
/// The other options are the test options every batch passes on to
/// `flutter test` / `dart test` (name / tag / timeout filters such as
/// `--exclude-tags golden`, `-j N`, the bare flags heavy_offload.dart
/// parseDistTestArgs lists), or with --analyze the analyze options of
/// kDistAnalyzeOptions (dist_plan.dart parseDistAnalyze); anything else is
/// refused (64), the options removed
/// with the 2026-11-30 scheduler with a note of what replaced them. The nodes are the scheduler's: this machine and
/// the workers of FUSHI_DIST_CONFIG, else tool/dist_test/workers.local.json
/// (the scheduler reads it). tool/heavy.dart submits the same jobs for the
/// `flutter test` / `flutter analyze` / compile checks it is given.
///
/// Last stdout line: `DIST TEST VERDICT: PASSED|FAILED|NOT RUN - ...`
/// (`DIST ANALYZE: ...` / `DIST BUILD: ...`); exit code 0 only when green,
/// 64 usage, 71 scheduler unavailable (sched/sched_entry.dart), 75 not
/// admitted, 124 --max-minutes, 130 Ctrl-C, 78 caller gone.
Future<void> main(List<String> args) async {
  becomeLightClient('dist_test', args);
  if (args.firstOrNull == kHeavyAside) {
    return runHeavyAside(args.sublist(1));
  }
  final DistTestOptions o;
  try {
    o = DistTestOptions.parse(
      args,
      dartTests: _dartTestsOf,
      environment: Platform.environment,
    );
  } on FormatException catch (e) {
    stderr.writeln('dist_test: ${e.message}');
    exit(kSchedUsageExit);
  }
  if (o.status) exit(await schedPrintStatus(out: stdout.writeln));
  final String? root = locateCheckoutRoot();
  if (root == null) {
    stderr.writeln('dist_test: not inside a fushi checkout');
    exit(kSchedUsageExit);
  }
  final String repoRoot = Directory(root).absolute.path.replaceAll(r'\', '/');
  final Set<String>? nodes;
  try {
    nodes = _nodesOf(o.workers, repoRoot);
  } on FormatException catch (e) {
    stderr.writeln('dist_test: ${e.message}');
    exit(kSchedUsageExit);
  }
  final bool remote =
      heavyOffloadConfig(Platform.environment, '$repoRoot/fushi') != null;
  final HeavyNeed need = heavyNeedFor(
    o.analyze
        ? HeavyKind.analyze
        : o.buildCommand != null
        ? HeavyKind.build
        : HeavyKind.test,
  );
  final String? urgent;
  try {
    urgent =
        o.dryRun ||
            o.priorityStated ||
            heavyLeaseSkipReason(Platform.environment) != null
        ? null
        : heavyUrgentWhy(
            option: o.urgent,
            environment: Platform.environment,
            checkout: repoRoot,
            automatic:
                o.analyze || o.buildCommand != null || heavyTestsNamed(o.paths),
          );
  } on FormatException catch (e) {
    stderr.writeln('dist_test: ${e.message}');
    exit(kSchedUsageExit);
  }
  if (urgent != null) stderr.writeln('dist_test: urgent: $urgent');
  final Duration? maxRun = o.maxMinutes > 0
      ? Duration(minutes: o.maxMinutes)
      : null;

  if (o.buildCommand != null && o.build == null) {
    stderr.writeln(
      '--build takes `-- flutter build <apk|appbundle|windows|macos> '
      '[--debug|--profile|--release] [--split-per-abi] '
      '[--target-platform=android-...]` or `-- gradlew '
      '<:app:assemble*|:app:bundle*>` (macos --debug only), not: '
      '${o.buildCommand!.join(' ')}',
    );
    exit(kSchedUsageExit);
  }
  if (<bool>[
        o.itest,
        o.analyze,
        o.buildCommand != null,
      ].where((bool b) => b).length >
      1) {
    stderr.writeln('--itest, --analyze and --build each run on their own');
    exit(kSchedUsageExit);
  }

  final SchedTestJobSpec? test = o.analyze || o.buildCommand != null
      ? null
      : SchedTestJobSpec(
          repoRoot: repoRoot,
          package: o.package,
          paths: o.paths.isEmpty && !o.itest ? const <String>['test'] : o.paths,
          flutterArgs: o.flutterArgs,
          concurrency: o.concurrency,
          coverage: o.coverage,
          coverageOut: o.coverageOut,
          itest: o.itest,
          nodes: nodes,
          noLocal: o.noLocal,
          asHosted: o.asHosted,
          remoteAllowed: remote,
          worktreeOnly:
              remote &&
              heavyEnvReadHere(
                Platform.environment,
                (String name) => heavySourcesRead(repoRoot, name),
              ).isNotEmpty,
          localBookMb: need.bookedMb,
          localCapMb: need.capMb,
          label: 'dist_test ${o.itest ? 'itest' : o.package}',
          maxRun: maxRun,
          outputDir: o.outputDir,
          assistHosted: isAssistedUnit(o.outputDir, Platform.environment),
          watchGreen: isGreenWatchUnit(o.outputDir, Platform.environment),
          priority: o.priority,
          urgent: urgent,
        );
  if (o.dryRun) exit(_dryRun(o, test));
  // A change in progress runs its own tests (test_flow/heavy_scope.dart); what
  // the scheduler starts for CI is nobody's change.
  if (!o.itest &&
      o.buildCommand == null &&
      test?.assistHosted != true &&
      test?.watchGreen != true) {
    String? refused;
    try {
      refused = await heavyScopeCheck(
        root: repoRoot,
        cwd: o.analyze
            ? '$repoRoot/${o.analyzeJob!.dir}'
            : '$repoRoot/${o.package}',
        kind: o.analyze ? HeavyScopeKind.analyze : HeavyScopeKind.test,
        targets: o.analyze
            ? heavyTargets(o.analyzeJob!.command, 'analyze')
            : o.paths,
        broad: heavyBroadReason(args, Platform.environment),
        environment: Platform.environment,
        stateDir: heavyStateDir(),
      );
    } on FormatException catch (e) {
      refused = e.message;
    }
    if (refused != null) {
      stderr.writeln('dist_test: $refused');
      exit(kSchedUsageExit);
    }
  }

  // Everything this run starts here (a local batch's flutter_tester, a
  // build) ends with this process, however it ends: the Job's kill-on-close
  // (Windows); the build's own process group, ended on the way out
  // (POSIX, test_flow/step_processes.dart). Remote batches end when the
  // scheduler sees the connection close.
  joinHeavyJob(log: stderr.writeln);
  final HeavyCallerWatch caller = HeavyCallerWatch.forThisProcess();
  final SchedEntry entry;
  try {
    entry = await SchedEntry.open(
      test?.assistHosted == true ? kSchedAssistPurpose : 'dist_test',
      log: stderr.writeln,
    );
  } on SchedUnavailable catch (e) {
    stderr.writeln('dist_test: $e');
    exit(kSchedUnavailableExit);
  }
  void leave(int code, String why) {
    stderr.writeln(why);
    // The build / analyze started here, with all it started.
    unawaited(endToolNow(code));
  }

  final Timer? watch = caller.watching
      ? Timer.periodic(kHeavyCallerCheckEvery, (Timer t) {
          if (caller.gone()) {
            t.cancel();
            leave(kHeavyCallerGoneExit, '$kHeavyCallerGoneText; ending');
          }
        })
      : null;
  final StreamSubscription<ProcessSignal> ctrlC = ProcessSignal.sigint
      .watch()
      .listen(
        (_) => leave(kHeavyInterruptedExit, 'dist_test: interrupted; ending'),
      );

  final int code;
  if (test != null) {
    final Map<String, DistPlatform> platforms = distWorkerPlatforms(
      heavyOffloadConfig(Platform.environment, '${test.repoRoot}/fushi'),
    );
    code = await entry.runJob(
      (SchedClient c) => runSchedTestJob(
        c,
        test,
        platforms: platforms,
        faults: File('${heavyStateDir().path}/$kDistNodeFaultsFile'),
      ),
    );
  } else {
    final DistBuild? build = o.build;
    final DistAnalyze? analyze = o.analyzeJob;
    final SchedWork work = build != null
        ? SchedBuildWork.of(build)
        : SchedAnalyzeWork.of(analyze!);
    final List<String> argv = build != null
        ? (build.tool == 'gradle'
              ? <String>[
                  Platform.isWindows ? 'gradlew.bat' : './gradlew',
                  ...build.args,
                ]
              : <String>['flutter', 'build', ...build.args])
        : analyze!.command;
    final String cwd = build == null
        ? '$repoRoot/${analyze!.dir}'
        : build.tool == 'gradle'
        ? '$repoRoot/fushi/android'
        : '$repoRoot/fushi';
    code = await entry.runJob(
      (SchedClient c) => runSchedSingleJob(
        c,
        SchedSingleJobSpec(
          kind: build != null ? SchedJobKind.build : SchedJobKind.analyze,
          repoRoot: repoRoot,
          cwd: cwd,
          label: 'dist_test ${argv.join(' ')}',
          work: work,
          remoteAllowed: remote,
          localAllowed: !o.noLocal,
          localBookMb: need.bookedMb,
          localCapMb: need.capMb,
          light: need.light,
          nodes: nodes,
          maxRun: maxRun,
          outputDir: o.outputDir,
          priority: o.priority,
          urgent: urgent,
        ),
        runHere: (SchedRunLocal grant, SchedLocalTask task) =>
            inStepProcesses((StepProcesses steps) async {
              try {
                // An analyze of the app placed here needs the untracked
                // shader bundles pubspec.yaml lists (analyze runs no build
                // hook), as heavy.dart and worker_analyze.sh build them.
                if (build == null &&
                    heavyCommandAnalyzesApp(
                      argv,
                      cwd: cwd,
                      checkout: repoRoot,
                      isWindows: Platform.isWindows,
                    )) {
                  final Process gen = await steps.start(
                    heavyI18nDart(
                      argv,
                      checkout: repoRoot,
                      fallback: selfDart,
                      isWindows: Platform.isWindows,
                    ),
                    <String>['$repoRoot/fushi/tool/gen_shader_bundles.dart'],
                    workingDirectory: cwd,
                    environment: grant.childEnvironment,
                    mode: ProcessStartMode.inheritStdio,
                  );
                  task.running(() => steps.end(gen));
                  final int genCode = await gen.exitCode;
                  if (genCode != 0) {
                    stderr.writeln(
                      'dist_test: fushi/tool/gen_shader_bundles.dart failed '
                      '(exit $genCode); not analyzing without the shader '
                      'bundles pubspec.yaml lists',
                    );
                    return genCode;
                  }
                }
                // The plugin after the analyzer, as heavy.dart and
                // worker_analyze.sh run it (test_flow/analyze_two_step.dart).
                final List<String> here =
                    (build != null
                        ? null
                        : twoStepAnalyzeCommand(
                            argv,
                            checkout: repoRoot,
                            dart: heavyI18nDart(
                              argv,
                              checkout: repoRoot,
                              fallback: selfDart,
                              isWindows: Platform.isWindows,
                            ),
                          )) ??
                    argv;
                final Process p = await steps.start(
                  here.first,
                  here.skip(1).toList(),
                  workingDirectory: cwd,
                  environment: grant.childEnvironment,
                  shellOnWindows: true,
                  mode: ProcessStartMode.inheritStdio,
                );
                // A stop that came while it was being started ends it now.
                task.running(() => steps.end(p));
                return await p.exitCode;
              } on ProcessException catch (e) {
                stderr.writeln('dist_test: cannot start ${argv.first}: $e');
                return kHeavyCannotStartExit;
              }
            }),
      ),
    );
  }
  watch?.cancel();
  await ctrlC.cancel();
  await entry.close();
  exit(code);
}

/// `--workers=a,b` as scheduler node names: `local`, or a config entry of
/// kind local, is this machine ([kSchedLocalNode]). Throws
/// [FormatException] for a name the config does not have.
Set<String>? _nodesOf(Set<String>? workers, String repoRoot) {
  if (workers == null) return null;
  final String? path = heavyOffloadConfig(
    Platform.environment,
    '$repoRoot/fushi',
  );
  final List<DistWorkerConfig> config;
  try {
    config = path == null
        ? const <DistWorkerConfig>[]
        : readDistWorkers(File(path).readAsStringSync());
  } on DistConfigError catch (e) {
    throw FormatException('$path: $e');
  }
  final Map<String, DistWorkerConfig> byName = <String, DistWorkerConfig>{
    for (final DistWorkerConfig w in config) w.name: w,
  };
  String? noClouds;
  final Set<String> cloud = <String>{
    if (path != null)
      for (final CloudPool pool in schedCloudPools(
        path,
        bad: (String why) => noClouds = why,
      ))
        for (int k = 1; k <= pool.machines; k++) pool.provider.nodeName(k),
  };
  return <String>{
    for (final String w in workers)
      if (w == kSchedLocalNode || byName[w]?.kind == DistWorkerKind.local)
        kSchedLocalNode
      else if (byName.containsKey(w) || cloud.contains(w))
        w
      else
        throw FormatException(
          '--workers: no worker named $w '
          '(${path ?? 'no worker config'}; `local` is this machine)'
          '${noClouds == null ? '' : '; $noClouds'}',
        ),
  };
}

/// `--dry-run`: what the run would be, without contacting the scheduler.
int _dryRun(DistTestOptions o, SchedTestJobSpec? test) {
  if (test == null) {
    stdout.writeln(
      o.analyze
          ? 'one analyze task in ${o.analyzeJob!.dir}: '
                '${o.analyzeJob!.command.join(' ')}'
          : 'one compile check: ${o.build!.label}',
    );
    return 0;
  }
  final SchedTestPlan plan;
  try {
    plan = planSchedTest(test);
  } on SchedPlanError catch (e) {
    stderr.writeln(e.message);
    return kSchedUsageExit;
  }
  final Map<String, (int, int)> byLabel = <String, (int, int)>{};
  for (final DistUnit u in plan.units) {
    final (int, int) prev = byLabel[u.label] ?? (0, 0);
    byLabel[u.label] = (prev.$1 + 1, prev.$2 + u.weightMs);
  }
  final int totalMs = plan.units.fold<int>(
    0,
    (int s, DistUnit u) => s + u.weightMs,
  );
  stdout.writeln(
    '${plan.units.length} suite placements, '
    '~${(totalMs / 60000).toStringAsFixed(1)} model minutes; the scheduler '
    'cuts batches for every node${test.nodes == null ? '' : ' of ${test.nodes!.join(', ')}'}'
    '${test.noLocal ? ' (not this machine)' : ''}:',
  );
  for (final String label in byLabel.keys.toList()..sort()) {
    final (int, int) v = byLabel[label]!;
    stdout.writeln(
      '  $label: ${v.$1} suites, ~${(v.$2 / 60000).toStringAsFixed(1)} min',
    );
  }
  return 0;
}

/// Options dist_test.dart took before the 2026-11-30 scheduler, and what
/// replaced each: refused with this note instead of reaching every batch's
/// `flutter test` as an unknown flag.
const Map<String, String> kDistTestRemovedOptions = <String, String>{
  '--config':
      'the scheduler reads FUSHI_DIST_CONFIG, else '
      'tool/dist_test/workers.local.json',
  '--offload': 'every run is a scheduler job now; --workers= picks nodes',
  '--offload-claim': 'every run is a scheduler job now; --workers= picks nodes',
  '--busy-retries': 'the scheduler queues a batch until a slot is free',
};

/// `--name=value` / `--name` -> `--name`.
String _optionName(String arg) {
  final int eq = arg.indexOf('=');
  return eq < 0 ? arg : arg.substring(0, eq);
}

/// Whether [package]'s tests run under `dart test` (test_entry.dart).
bool _dartTestsOf(String package) {
  final String? root = locateCheckoutRoot();
  return root != null && testRunnerOfDir('$root/$package') == TestRunner.dart;
}

class DistTestOptions {
  DistTestOptions({
    required this.paths,
    required this.flutterArgs,
    required this.workers,
    required this.outputDir,
    required this.status,
    required this.dryRun,
    required this.itest,
    required this.analyze,
    required this.noLocal,
    required this.asHosted,
    required this.package,
    required this.coverage,
    required this.coverageOut,
    required this.buildCommand,
    required this.maxMinutes,
    required this.concurrency,
    this.analyzeJob,
    this.priority = SchedPriority.normal,
    this.priorityStated = false,
    this.urgent,
  });

  final List<String> paths;

  /// `--analyze`: the job (dist_plan.dart parseDistAnalyze of the paths and
  /// options, `--analyzer=` and `--package=`); [paths] / [flutterArgs] are
  /// its paths as typed and its options.
  final DistAnalyze? analyzeJob;

  /// Passed to every `flutter test` (an analyze: its options).
  final List<String> flutterArgs;
  final Set<String>? workers;
  final String? outputDir;
  final bool status;
  final bool dryRun;
  final bool itest;
  final bool analyze;
  final bool noLocal;

  /// Every suite once, on Linux.
  final bool asHosted;

  /// Whose test/ this run covers: [kDistAppPackage] or `packages/<name>`.
  final String package;
  final bool coverage;
  final String? coverageOut;

  /// `--build -- <command>`: the command as given (null without `--build`).
  final List<String>? buildCommand;

  /// [buildCommand] as a compile check, or null when it is none.
  DistBuild? get build =>
      buildCommand == null ? null : distBuildOf(buildCommand!);

  /// `--max-minutes=N`: 0 = no limit.
  final int maxMinutes;

  /// `--concurrency=N`: at most N test processes per batch on any node.
  final int? concurrency;

  /// `--priority=normal|gate` (else [kSchedPriorityEnv] in [environment]):
  /// the job's class in the scheduler.
  final SchedPriority priority;

  /// `--priority=` was given: that and nothing else is its class.
  final bool priorityStated;

  /// `--urgent=<reason>` (heavy_urgent.dart heavyUrgentOption).
  final String? urgent;

  /// [dartTests]: whether a package's tests run under `dart test` (its
  /// options are judged by that runner's list).
  /// [analyzePathExists]: whether a path (relative to the package
  /// directory) exists in this checkout; the default looks.
  /// [readPathList]: the paths of a `--files-from=` value (a file, `-` for
  /// stdin); the default reads them (path_list_file.dart).
  /// [environment]: the client's environment ([kSchedPriorityEnv]).
  static DistTestOptions parse(
    List<String> args, {
    required bool Function(String package) dartTests,
    bool Function(String package, String path)? analyzePathExists,
    List<String> Function(String value)? readPathList,
    Map<String, String> environment = const <String, String>{},
  }) {
    final List<String> paths = <String>[];
    final List<String> rest = <String>[];
    final List<String> flutterArgs = <String>[];
    Set<String>? workers;
    String? outputDir;
    bool status = false;
    bool dryRun = false;
    bool itest = false;
    bool analyze = false;
    bool noLocal = false;
    bool asHosted = false;
    String package = kDistAppPackage;
    bool coverage = false;
    String? coverageOut;
    bool build = false;
    List<String>? buildCommand;
    int maxMinutes = 0;
    int? concurrency;
    SchedPriority priority = _priorityOf(
      environment[kSchedPriorityEnv] ?? SchedPriority.normal.name,
      kSchedPriorityEnv,
    );
    bool stated = false;
    String? urgent;
    String analyzer = 'flutter';
    DistAnalyze? analyzeJob;
    final List<String> listed = <String>[];
    bool filesFrom = false;
    for (int i = 0; i < args.length; i++) {
      final String arg = args[i];
      if (arg == '--' && build) {
        buildCommand = args.sublist(i + 1);
        break;
      }
      if (arg == '--build') {
        build = true;
        buildCommand = const <String>[];
      } else if (arg == '--coverage') {
        coverage = true;
      } else if (arg.startsWith('--coverage-out=')) {
        coverageOut = arg.substring('--coverage-out='.length);
      } else if (arg.startsWith('--package=')) {
        package = arg.substring('--package='.length).replaceAll(r'\', '/');
      } else if (arg == '--status') {
        status = true;
      } else if (arg == '--dry-run') {
        dryRun = true;
      } else if (arg == '--itest') {
        itest = true;
      } else if (arg == '--analyze') {
        analyze = true;
      } else if (arg.startsWith('--analyzer=')) {
        analyzer = arg.substring('--analyzer='.length);
      } else if (arg == '--no-local') {
        noLocal = true;
      } else if (arg == '--as-hosted') {
        asHosted = true;
      } else if (arg.startsWith('--max-minutes=')) {
        maxMinutes = int.tryParse(arg.substring('--max-minutes='.length)) ?? 0;
      } else if (arg.startsWith('--concurrency=')) {
        final int? n = int.tryParse(arg.substring('--concurrency='.length));
        concurrency = n != null && n >= 1 ? n : null;
      } else if (arg == kHeavyBroadOption ||
          arg.startsWith('$kHeavyBroadOption=')) {
        // heavyBroadReason reads it.
      } else if (isUrgentOption(arg)) {
        urgent = heavyUrgentOption(<String>[arg]);
      } else if (arg.startsWith('--priority=')) {
        stated = true;
        priority = _priorityOf(
          arg.substring('--priority='.length),
          '--priority',
        );
      } else if (arg.startsWith('--workers=')) {
        workers = arg.substring('--workers='.length).split(',').toSet();
      } else if (arg.startsWith(kFilesFromOption)) {
        filesFrom = true;
        listed.addAll(
          (readPathList ?? readPathListOption)(
            arg.substring(kFilesFromOption.length),
          ),
        );
      } else if (arg.startsWith('--output-dir=')) {
        outputDir = arg.substring('--output-dir='.length);
      } else if (kDistTestRemovedOptions.containsKey(_optionName(arg))) {
        throw FormatException(
          '${_optionName(arg)} was removed with the 2026-11-30 scheduler: '
          '${kDistTestRemovedOptions[_optionName(arg)]}',
        );
      } else {
        rest.add(arg);
      }
    }
    if (urgent != null && stated) {
      throw const FormatException(
        '--urgent and --priority each name a class: give one',
      );
    }
    if (filesFrom && (analyze || build)) {
      throw const FormatException(
        '--files-from= lists test files; --analyze / --build take their '
        'paths on the command line',
      );
    }
    if (analyze) {
      final String dir = package;
      final bool Function(String, String) exists =
          analyzePathExists ?? _analyzePathExists;
      switch (parseDistAnalyze(
        tool: analyzer,
        dir: dir,
        args: rest,
        exists: (String p) => exists(dir, p),
      )) {
        case DistAnalyzeRejected(:final String reason):
          throw FormatException('--analyze: $reason');
        case DistAnalyzeJob(analyze: final DistAnalyze job):
          analyzeJob = job;
          paths.addAll(job.dirPaths);
          flutterArgs.addAll(job.options);
      }
    } else if (analyzer != 'flutter') {
      throw const FormatException('--analyzer goes with --analyze');
    } else if (rest.isNotEmpty) {
      final DistTestArgsParse parsed = parseDistTestArgs(
        rest,
        dart: !itest && !build && dartTests(package),
      );
      switch (parsed) {
        case DistTestArgsRejected(:final String reason):
          throw FormatException(reason);
        case DistTestArgs():
          if (parsed.coverage || parsed.coveragePath != null) {
            throw const FormatException(
              'use --coverage [--coverage-out=<lcov file>], not flutter '
              "test's --coverage / --coverage-path",
            );
          }
          flutterArgs.addAll(parsed.options);
          paths.addAll(parsed.paths.map((String p) => p.replaceAll(r'\', '/')));
          concurrency ??= parsed.concurrency;
      }
    }
    paths.addAll(listed);
    return DistTestOptions(
      paths: paths,
      flutterArgs: flutterArgs,
      workers: workers,
      outputDir: outputDir,
      status: status,
      dryRun: dryRun,
      itest: itest,
      analyze: analyze,
      noLocal: noLocal,
      asHosted: asHosted,
      package: package,
      coverage: coverage,
      coverageOut: coverageOut,
      buildCommand: buildCommand,
      maxMinutes: maxMinutes,
      concurrency: concurrency,
      analyzeJob: analyzeJob,
      priority: priority,
      priorityStated: stated,
      urgent: urgent,
    );
  }
}

/// Whether [path] (relative to [package]) exists in this checkout.
bool _analyzePathExists(String package, String path) {
  final String? root = locateCheckoutRoot();
  return root != null &&
      FileSystemEntity.typeSync('$root/$package/$path') !=
          FileSystemEntityType.notFound;
}

/// [text] as a [SchedPriority]; [source] (the flag or variable it came
/// from) names it when it is none.
SchedPriority _priorityOf(String text, String source) =>
    SchedPriority.parse(text) ??
    (throw FormatException(
      '$source takes ${SchedPriority.named.map((SchedPriority p) => p.name).join(' or ')}, not $text',
    ));
