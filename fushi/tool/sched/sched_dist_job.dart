// The client side of a heavy job: turns one test / itest / analyze / build
// request into a scheduler job (sched_client.dart), runs the batches the
// daemon hands back to this machine, collects the remote ones, and ends with
// the same verdict lines as tool/dist_test.dart always printed
// (`DIST TEST VERDICT: ...`, `DIST ANALYZE: ...`, `DIST BUILD: ...`).
// Entries: tool/heavy.dart and tool/dist_test.dart. Replaces dist_test's
// `_main` / `_Scheduler` / `_jobOffMachine` and LocalDistWorker.
// tests-for-changes: **/*.sh
//
// Observable by construction: every line printed also goes to
// `<outputDir>/run.log`, and every batch (local or remote) leaves one line
// in `<outputDir>/batches.jsonl` (node, units, start / end, exit code,
// outcome).
//
// Design: docs/specs/2026-11-30-compute-scheduler-redesign.md.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../test_flow/compile_break.dart';
import '../test_flow/hung_tests.dart';
import '../test_flow/dist_coverage.dart';
import '../test_flow/dist_node_fault.dart';
import '../test_flow/dist_plan.dart';
import '../test_flow/dist_results.dart';
import '../test_flow/dist_stall_recovery.dart';
import '../test_flow/dist_snapshot.dart';
import '../test_flow/heavy_aside.dart' show planTestAside;
import '../test_flow/heavy_budget.dart'
    show HeavyKind, heavyNeedFor, testMemScope;
import '../test_flow/heavy_exit_codes.dart';
import '../test_flow/heavy_project_ops.dart' show kHeavyProjectTestOps;
import '../test_flow/heavy_job.dart'
    show
        HeavyWaitTimeout,
        heavyLocalJobCapMb,
        heavySlotCount,
        heavyStateDir,
        heavyWorktreeLockSkipReason,
        kHeavyWorktreeLockBrief,
        readMemorySnapshot,
        withHeavyWorktreeForRun;
import '../test_flow/flutter_sdk_executables.dart';
import '../test_flow/flutter_test_failure_filter.dart'
    show FlutterTestErrorEvent, renderFlutterTestFailureSummary;
import '../test_flow/hosted_queue.dart'
    show
        kHostedStartedFile,
        kHostedYieldReason,
        kGreenUnitFile,
        kHandedOutFile,
        kHandedOutShare,
        kGreenUnitReason,
        kMovedUnitFile,
        kMovedUnitReason;
import '../test_flow/suite_reads.dart';
import '../test_flow/suite_results.dart';
import '../test_flow/suite_timings.dart';
import '../test_flow/test_entry.dart' show TestRunner, testRunnerOfDir;
import 'sched_client.dart';
import 'sched_session_queue.dart';
import 'sched_local_checkouts.dart';
import 'sched_local_runner.dart';
import 'sched_policy.dart' show kSchedColdPrepareMs;
import 'sched_local_task.dart';
import 'sched_model.dart';
import 'sched_proc.dart' show kLocalMaxCommandChars;
import 'sched_stats.dart' show schedBatchTested;
import 'sched_suites.dart';
import 'sched_work.dart';
import 'sched_worker_config.dart'
    show DistConfigError, DistWorkerConfig, DistWorkerKind, readDistWorkers;

export 'sched_suites.dart';

/// Exit code of a job the scheduler would not admit in time (heavy's 75).
const int kSchedHopelessExit = kHeavyHopelessExit;

/// Exit code of a job a newer submission of the same command replaced.
const int kSchedSupersededExit = kHeavySupersededExit;

/// Exit code of a job cut off by its time limit.
const int kSchedTimedOutExit = kHeavyTimedOutExit;

/// Exit code of a request that cannot be planned (usage error).
const int kSchedUsageExit = kHeavyUsageExit;

/// Exit code of a job no node may run at all (heavy_exit_codes.dart
/// kHeavyUnplaceableExit): not a wait that ran out. A job some node could
/// run but none was available to for kSchedStalledFor ends with
/// [kSchedHopelessExit] instead (SchedUnplaceable.stalled).
const int kSchedUnplaceableExit = kHeavyUnplaceableExit;

/// Exit code of a job the scheduler could not take or finish: the daemon
/// could not be reached or started, its connection was lost mid-job, or it
/// retired (SchedFailed). Not a verdict on the work: the entries connect
/// again and resubmit once (the job is idempotent), and only exit with this
/// when that fails too.
const int kSchedUnavailableExit = kHeavyUnavailableExit;

/// Whether a [kind] job's local task writes the checkout's build/ (native
/// assets, sqlite3.dll, result files; an itest also build/windows): the
/// [heavyNeedFor] table's answer, the one judge every local run is held to.
/// The job asks the scheduler to keep such tasks of one worktree apart
/// (`worktreeExclusive`), and runs each one here holding the worktree lock
/// (withHeavyWorktreeForRun): two local batches of one job, two jobs of one
/// checkout, and a job batch next to heavy.dart's own run of a test / build
/// no longer write one build/ at once (2026-11-30: job batches did neither).
/// A test batch may also run in a checkout of its own
/// (sched_local_checkouts.dart): then it holds that, and not the worktree.
bool schedJobWritesWorktree(SchedJobKind kind) => heavyNeedFor(switch (kind) {
  SchedJobKind.test || SchedJobKind.itest => HeavyKind.test,
  SchedJobKind.analyze => HeavyKind.analyze,
  SchedJobKind.build => HeavyKind.build,
  SchedJobKind.native => HeavyKind.native,
  SchedJobKind.guest => HeavyKind.guest,
  SchedJobKind.other => HeavyKind.other,
}).worktreeExclusive;

/// A test or itest run.
class SchedTestJobSpec {
  const SchedTestJobSpec({
    required this.repoRoot,
    this.package = kDistAppPackage,
    this.paths = const <String>['test'],
    this.flutterArgs = const <String>[],
    this.concurrency,
    this.coverage = false,
    this.assistHosted = false,
    this.watchGreen = false,
    this.asHosted = false,
    this.coverageOut,
    this.itest = false,
    this.nodes,
    this.noLocal = false,
    this.remoteAllowed = false,
    required this.localBookMb,
    this.localBookMeasured = false,
    required this.localCapMb,
    required this.label,
    this.runKey,
    this.waitMax,
    this.maxRun,
    this.outputDir,
    this.memScope,
    this.worktreeOnly = false,
    this.priority = SchedPriority.normal,
    this.urgent,
  });

  /// The checkout root (forward slashes).
  final String repoRoot;

  /// Only a redundant local copy of an independently scheduled hosted unit.
  /// Never shorten ordinary tests, classification or the actual hosted run.
  final bool assistHosted;
  // This does not opt into assistance's fail-fast or running-shard rules.
  final bool watchGreen;

  /// Every suite once, on Linux (dist_test --as-hosted; dist_plan.dart
  /// [distAsHosted]).
  final bool asHosted;

  /// `fushi` or `packages/<name>`.
  final String package;

  /// Files / directories under the package's test/ (itest: manifest
  /// entries under integration_test/, empty = all of the manifest).
  final List<String> paths;

  /// Passed to every `flutter test` (name / tag filters ...), without
  /// `--coverage` (see [coverage]).
  final List<String> flutterArgs;

  /// Explicit -j cap; null = each node's own.
  final int? concurrency;
  final bool coverage;

  /// Where the merged lcov goes; default `<package>/coverage/lcov.info`.
  final String? coverageOut;
  final bool itest;

  /// Only these nodes (dist_test --workers); [kSchedLocalNode] names this
  /// machine.
  final Set<String>? nodes;

  /// This machine runs none of it.
  final bool noLocal;

  /// Other machines may run it (a snapshot is made and shipped). Its local
  /// batches may then run in checkouts of their own, too.
  final bool remoteAllowed;

  /// What it runs here has to run in the worktree itself: it writes files
  /// there that are wanted (`--update-goldens`), or goes by variables of this
  /// machine (heavy_offload.dart heavyEnvReadHere).
  final bool worktreeOnly;
  final int localBookMb;

  /// [localBookMb] is the client's authoritative booking for this machine
  /// (SchedJobRequest.localBookMeasured: measured here or an explicit
  /// --cap-mb).
  final bool localBookMeasured;
  final int localCapMb;
  final String label;
  final String? runKey;
  final Duration? waitMax;
  final Duration? maxRun;

  /// Default `<repoRoot>/.codex-test/dist/<runId>`.
  final String? outputDir;

  /// Its class (SchedJobRequest.priority).
  final SchedPriority priority;

  /// Why it goes before all others (SchedJobRequest.urgent).
  final String? urgent;

  /// The shape its batches' memory is classed by (heavy_budget.dart
  /// testMemScope; heavy.dart knows the import closure); null: a whole
  /// directory run of [concurrency] processes.
  final String? memScope;
}

/// An analyze, a compile check or any other single-unit heavy command.
class SchedSingleJobSpec {
  const SchedSingleJobSpec({
    required this.kind,
    required this.repoRoot,
    required this.cwd,
    required this.label,
    this.work,
    this.remoteAllowed = false,
    this.localAllowed = true,
    required this.localBookMb,
    this.localBookMeasured = false,
    required this.localCapMb,
    this.light = false,
    this.nodes,
    this.runKey,
    this.waitMax,
    this.maxRun,
    this.weightMs = 60000,
    this.outputDir,
    this.priority = SchedPriority.normal,
    this.urgent,
  });

  /// [SchedJobKind.analyze], [SchedJobKind.build], [SchedJobKind.native] or
  /// [SchedJobKind.other].
  final SchedJobKind kind;
  final String repoRoot;
  final String cwd;
  final String label;

  /// What a remote node runs ([SchedAnalyzeWork] / [SchedBuildWork]); null
  /// = this machine only.
  final SchedWork? work;
  final bool remoteAllowed;
  final bool localAllowed;
  final int localBookMb;

  /// [localBookMb] is the client's authoritative booking for this machine
  /// (SchedJobRequest.localBookMeasured: measured here or an explicit
  /// --cap-mb).
  final bool localBookMeasured;
  final int localCapMb;
  final bool light;
  final Set<String>? nodes;
  final String? runKey;
  final Duration? waitMax;
  final Duration? maxRun;

  /// Expected wall time on a speed-1.0 node.
  final int weightMs;
  final String? outputDir;

  /// Its class (SchedJobRequest.priority).
  final SchedPriority priority;

  /// Why it goes before all others (SchedJobRequest.urgent).
  final String? urgent;
}

/// What remote batches of a job run: the snapshot, the Flutter version it
/// pins and the identity of all inputs to remote preparation.
class SchedJobSource {
  const SchedJobSource({
    required this.snapshot,
    this.flutterVersion,
    this.guestKey,
  });

  final SchedSnapshot snapshot;
  final String? flutterVersion;

  /// A prepare also compiles native code and generates sources. Keep a failed
  /// tree off the node, without penalizing its fix or crediting another tree's
  /// success to this one. The prefix separates old persisted pub hashes.
  String get prepareKey => guestKey ?? 'tree:${snapshot.tree}';

  /// Of another repository's snapshot (heavy_guest_snapshot.dart): what its
  /// compiled dependencies go by, the same for every tree with one lock file.
  final String? guestKey;
}

/// Makes the snapshot of [repoRoot]'s working tree (createDistSnapshot) with
/// its Flutter version and prepare key; null (said through [log]) when no
/// snapshot can be made: the job then stays on this machine.
typedef SchedSourceMaker =
    Future<SchedJobSource?> Function(
      String repoRoot,
      void Function(String line) log,
    );

/// The default [SchedSourceMaker].
Future<SchedJobSource?> schedJobSource(
  String repoRoot,
  void Function(String line) log,
) async {
  final Directory scratch = Directory.systemTemp.createTempSync('sched_job_');
  final DistSnapshot snapshot;
  try {
    snapshot = await createDistSnapshot(
      GitCheckout(repoRoot),
      scratchDir: scratch,
    );
  } on DistSnapshotError catch (e) {
    log('no snapshot of the working tree (${e.message}): this machine only');
    return null;
  } finally {
    scratch.deleteSync(recursive: true);
  }
  log(
    'snapshot ${snapshot.commit.substring(0, 12)}'
    '${snapshot.isHead ? ' (= HEAD)' : ' (HEAD + working tree)'}; '
    'held at HEAD: ${snapshot.protectedPaths.join(', ')}',
  );
  return SchedJobSource(
    snapshot: SchedSnapshot(
      repoRoot: repoRoot,
      commit: snapshot.commit,
      base: snapshot.base,
      tree: snapshot.tree,
    ),
    flutterVersion: readFvmrcFlutterVersion(repoRoot),
  );
}

/// The `flutter` entry of `<repoRoot>/fushi/.fvmrc`, or null.
String? readFvmrcFlutterVersion(String repoRoot) {
  final File f = File('$repoRoot/fushi/.fvmrc');
  if (!f.existsSync()) return null;
  try {
    final Object? v = jsonDecode(f.readAsStringSync());
    final Object? flutter = v is Map<String, Object?> ? v['flutter'] : null;
    return flutter is String ? flutter : null;
  } on FormatException {
    return null;
  }
}

/// Where worker_prepare.sh sits in a checkout: the one place pub.key's
/// formula is written.
const String kSchedWorkerPreparePath = 'fushi/tool/dist_test/worker_prepare.sh';

/// The pathspecs of worker_prepare.sh's
/// `pub_key=$(git ls-files -s -- <pathspecs> | git hash-object --stdin)`,
/// read from the script itself [script] (continuation lines joined, quotes
/// dropped). Used for the worker warm-cache parity check only. The
/// scheduler's failure key must never depend on this input subset.
/// Throws [FormatException] when the script has no such line -- a changed
/// formula must fail loudly, not key every snapshot alike.
List<String> schedPubKeyPathspecs(String script) {
  final String joined = script.replaceAll(RegExp(r'\\\r?\n'), ' ');
  final RegExpMatch? m = RegExp(
    r'^pub_key=\$\(git ls-files -s -- (.+?) \| git hash-object --stdin\)\s*$',
    multiLine: true,
  ).firstMatch(joined);
  if (m == null) {
    throw const FormatException(
      '$kSchedWorkerPreparePath: no "pub_key=\$(git ls-files -s -- ... | '
      'git hash-object --stdin)" line',
    );
  }
  final List<String> specs = <String>[
    for (final String w in m.group(1)!.trim().split(RegExp(r'\s+')))
      if (w.startsWith("'") && w.endsWith("'") && w.length >= 2)
        w.substring(1, w.length - 1)
      else if (w.contains(RegExp(r'[\x22\x27$`*?\[]')))
        throw FormatException(
          '$kSchedWorkerPreparePath: pub_key pathspec $w is not a plain or '
          'single-quoted word',
        )
      else
        w,
  ];
  if (specs.isEmpty) {
    throw const FormatException('$kSchedWorkerPreparePath: no pathspecs');
  }
  return specs;
}

/// worker_prepare.sh's pub.key for a checkout of [tree], computed the way
/// the worker does on it: the pathspecs from that tree's own
/// worker_prepare.sh ([schedPubKeyPathspecs]), `git ls-files -s` over an
/// index read from [tree] (what a fresh checkout's index holds), piped to
/// `git hash-object --stdin`. Git does the matching; nothing here repeats
/// it.
Future<String> schedPubWarmKey(String repoRoot, String tree) async {
  Future<ProcessResult> git(
    List<String> args, {
    Map<String, String>? environment,
  }) => Process.run(
    'git',
    <String>['-C', repoRoot, ...args],
    environment: environment,
    stdoutEncoding: null,
    stderrEncoding: utf8,
  );
  String text(Object? bytes) => utf8.decode(bytes! as List<int>);

  final ProcessResult show = await git(<String>[
    'show',
    '$tree:$kSchedWorkerPreparePath',
  ]);
  if (show.exitCode != 0) {
    throw StateError(
      'git show $tree:$kSchedWorkerPreparePath: ${show.stderr}'.trim(),
    );
  }
  final List<String> specs = schedPubKeyPathspecs(text(show.stdout));
  final Directory tmp = Directory.systemTemp.createTempSync('sched_pubkey');
  try {
    final Map<String, String> index = <String, String>{
      'GIT_INDEX_FILE': '${tmp.path}/index',
    };
    final ProcessResult read = await git(<String>[
      'read-tree',
      tree,
    ], environment: index);
    if (read.exitCode != 0) {
      throw StateError('git read-tree $tree: ${read.stderr}'.trim());
    }
    final ProcessResult ls = await git(<String>[
      'ls-files',
      '-s',
      '--',
      ...specs,
    ], environment: index);
    if (ls.exitCode != 0) {
      throw StateError('git ls-files: ${ls.stderr}'.trim());
    }
    final Process hash = await Process.start('git', <String>[
      '-C',
      repoRoot,
      'hash-object',
      '--stdin',
    ]);
    hash.stdin.add(ls.stdout as List<int>);
    await hash.stdin.close();
    final Future<String> out = hash.stdout.transform(utf8.decoder).join();
    final Future<String> err = hash.stderr.transform(utf8.decoder).join();
    if (await hash.exitCode != 0) {
      throw StateError('git hash-object: ${await err}'.trim());
    }
    return (await out).trim();
  } finally {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A temp index; the OS temp cleaner gets it.
    }
  }
}

/// A run id: `YYYYMMDD-HHMMSS-xxxx` (the random tail keeps two runs started
/// in the same second apart).
String schedRunId() {
  final DateTime n = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final String tail = Random()
      .nextInt(0x10000)
      .toRadixString(16)
      .padLeft(4, '0');
  return '${n.year}${two(n.month)}${two(n.day)}-'
      '${two(n.hour)}${two(n.minute)}${two(n.second)}-$tail';
}

/// What a test job runs: every placement, and the weight of every suite.
class SchedTestPlan {
  const SchedTestPlan({
    required this.units,
    required this.weights,
    this.excluded = const <String>[],
    this.spawning = const <String>{},
  });

  final List<DistUnit> units;

  /// The suites that start processes ([distSuiteSpawns]).
  final Set<String> spawning;

  /// Suites the run's `--exclude-tags` leaves nothing of
  /// ([distSuiteExcludedWhole]): not placed, not requested.
  final List<String> excluded;

  /// Suite path -> weight (also the set of known suites for timings).
  final Map<String, int> weights;

  /// This plan without the suites [paths].
  SchedTestPlan without(Set<String> paths) => SchedTestPlan(
    units: <DistUnit>[
      for (final DistUnit u in units)
        if (!paths.contains(u.path)) u,
    ],
    weights: weights,
    excluded: excluded,
    spawning: spawning,
  );
}

/// Plans [spec]'s placements (dist_test's planning: discovery, measured
/// timings, static requirement scan + manual pins, itest manifest).
/// Throws [SchedPlanError].
SchedTestPlan planSchedTest(SchedTestJobSpec spec) {
  final String fushiDir = '${spec.repoRoot}/$kDistAppPackage';
  if (spec.itest && spec.flutterArgs.isNotEmpty) {
    throw SchedPlanError(
      '--itest takes no flutter test options '
      '(${spec.flutterArgs.join(' ')}): each file is one app launch',
    );
  }
  if (!isDistPackageDir(spec.package) ||
      (spec.package != kDistAppPackage && spec.itest)) {
    throw SchedPlanError(
      '--package takes packages/<name> and goes with test runs only: '
      '${spec.package}',
    );
  }
  final String packageDir = '${spec.repoRoot}/${spec.package}';
  if (spec.itest) {
    final File manifestFile = File('$fushiDir/$kDistItestManifestPath');
    final Map<String, Set<DistPlatform>> manifest;
    try {
      manifest = readDistItests(manifestFile.readAsStringSync());
    } on FormatException catch (e) {
      throw SchedPlanError('$kDistItestManifestPath: ${e.message}');
    } on FileSystemException catch (e) {
      throw SchedPlanError('$kDistItestManifestPath: ${e.message}');
    }
    final List<String> wanted = <String>[
      for (final String p in spec.paths)
        if (p != 'test') p,
    ];
    final List<String> unlisted = <String>[
      for (final String p in wanted)
        if (!manifest.containsKey(p)) p,
    ];
    if (unlisted.isNotEmpty) {
      throw SchedPlanError(
        'not in $kDistItestManifestPath (add it there with its platforms): '
        '${unlisted.join(', ')}',
      );
    }
    final Map<String, Set<DistPlatform>> selected = wanted.isEmpty
        ? manifest
        : <String, Set<DistPlatform>>{
            for (final String p in wanted) p: manifest[p]!,
          };
    return SchedTestPlan(
      units: distItestUnits(selected),
      weights: <String, int>{
        for (final String p in selected.keys) p: kDistItestWeightMs,
      },
    );
  }
  if (!Directory('$packageDir/test').existsSync()) {
    throw SchedPlanError('${spec.package} has no test/ directory');
  }
  if (spec.coverage &&
      distTestRunnerOf(File('$packageDir/pubspec.yaml').readAsStringSync()) ==
          'dart') {
    throw const SchedPlanError(
      '--coverage goes with flutter test runs only (not --itest, not a pure '
      'Dart package)',
    );
  }
  final Map<String, int> found = schedDiscoverSuites(packageDir, spec.paths);
  if (found.isEmpty) {
    throw SchedPlanError('no *_test.dart under ${spec.paths.join(', ')}');
  }
  final Set<String> excludedTags = distExcludedTags(spec.flutterArgs);
  final Map<String, String> sources = <String, String>{
    for (final String p in found.keys)
      p: File('$packageDir/$p').readAsStringSync(),
  };
  final List<String> excluded = <String>[
    for (final String p in found.keys)
      if (distSuiteExcludedWhole(sources[p]!, excludedTags)) p,
  ]..sort();
  final Map<String, int> bytes = <String, int>{
    for (final MapEntry<String, int> e in found.entries)
      if (!excluded.contains(e.key)) e.key: e.value,
  };
  if (bytes.isEmpty) {
    throw SchedPlanError(
      'every suite under ${spec.paths.join(', ')} is excluded whole by '
      '--exclude-tags ${excludedTags.join(',')}: nothing to run',
    );
  }
  final List<String> unsafe = <String>[
    for (final String p in bytes.keys)
      if (!isSafeDistTestPath(p)) p,
  ];
  if (unsafe.isNotEmpty) {
    throw SchedPlanError(
      'test paths outside [A-Za-z0-9_./-] cannot be shipped: '
      '${unsafe.join(', ')}',
    );
  }
  // Measured timings and manual pins exist for the app's suites only; a
  // package's weights are estimates on the same scale.
  final bool app = spec.package == kDistAppPackage;
  final Map<String, int> timings = readSuiteTimings(
    File('$fushiDir/$kSuiteTimingsPath'),
  );
  final Map<String, int> weights = app
      ? suiteShardWeights(bytes, timings)
      : packageSuiteWeights(bytes, timings);
  final File affinity = File('$fushiDir/$kDistAffinityPath');
  final Map<String, Set<DistPlatform>> pins = app && affinity.existsSync()
      ? readDistAffinity(affinity.readAsStringSync())
      : <String, Set<DistPlatform>>{};
  final Map<String, Set<String>> scripts = schedRepoScripts(spec.repoRoot);
  final DistEntryScan entries = schedEntryScan(spec.repoRoot);
  SuiteRequirement placed(SuiteRequirement r) =>
      spec.asHosted ? distAsHosted(r) : r;
  final Map<String, SuiteRequirement> requirements = <String, SuiteRequirement>{
    for (final String p in bytes.keys)
      p: placed(
        applyDistPin(
          scanSuiteRequirement(
            sources[p]!,
            scripts: scripts,
            entries: entries.reachedFrom('${spec.package}/$p', sources[p]!),
          ),
          pins[p],
        ),
      ),
  };
  final Map<String, String?> helpers = <String, String?>{};
  String? helper(String path) => helpers.putIfAbsent(path, () {
    final File f = File('$packageDir/$path');
    return f.existsSync() ? f.readAsStringSync() : null;
  });
  return SchedTestPlan(
    units: distUnits(
      weights: weights,
      guessed: <String>{
        for (final String p in weights.keys)
          if (!app || !timings.containsKey(p)) p,
      },
      requirements: requirements,
    ),
    weights: weights,
    excluded: excluded,
    spawning: <String>{
      for (final MapEntry<String, String> s in sources.entries)
        if (distSuiteSpawns(s.key, s.value, helper)) s.key,
    },
  );
}

final RegExp _spawns = RegExp(
  r'\bProcess\.(?:run|runSync|start)\b|\bStepProcesses\b|\bresolveBash\b|'
  r"\bkillProcessTree\b|\bCHROME_EXECUTABLE\b|'chrome'",
);

final RegExp _helperImport = RegExp(
  r"""^import\s+'([^':]*\bhelpers/[^']+\.dart)'""",
  multiLine: true,
);

/// Whether the suite [path] of [source] starts processes itself or by a test
/// helper it imports ([helper]: the source of a file of its package, null when
/// there is none): the class of tests a machine slow at starting them, or a
/// session that may not do what their children need, gets wrong
/// (sched_node_wary.dart). Not through the app's code or tool/, which a test
/// mostly fakes: a hint for placing it, never for judging it.
bool distSuiteSpawns(
  String path,
  String source,
  String? Function(String path) helper,
) =>
    _spawns.hasMatch(source) ||
    _helperImport.allMatches(source).any((RegExpMatch m) {
      final String? of = helper(Uri.parse(path).resolve(m.group(1)!).path);
      return of != null && _spawns.hasMatch(of);
    });

/// [DistEntryScan] over the checkout at [repoRoot].
DistEntryScan schedEntryScan(String repoRoot) => DistEntryScan((String path) {
  final File f = File('$repoRoot/$path');
  return f.existsSync() ? f.readAsStringSync() : null;
});

/// What the shell scripts git tracks under [repoRoot] need of the host
/// (dist_plan.dart distScriptCapabilities); none where git lists none.
Map<String, Set<String>> schedRepoScripts(String repoRoot) {
  final ProcessResult r = Process.runSync(
    'git',
    <String>['-C', repoRoot, 'ls-files', '-z', '--', '*.sh'],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (r.exitCode != 0) return const <String, Set<String>>{};
  return distScriptCapabilities(<String, String>{
    for (final String p in '${r.stdout}'.split('\x00'))
      if (p.isNotEmpty && File('$repoRoot/$p').existsSync())
        p: File('$repoRoot/$p').readAsStringSync(),
  });
}

/// Prints and journals one job's run: every line to the caller and to
/// `run.log`, every batch to `batches.jsonl`.
class _RunLog {
  _RunLog(this.dir, this._out, this._err)
    : _log = File('${dir.path}/run.log').openSync(mode: FileMode.append),
      _batches = File(
        '${dir.path}/batches.jsonl',
      ).openSync(mode: FileMode.append);

  final Directory dir;
  final void Function(String line) _out;
  final void Function(String line) _err;
  final RandomAccessFile _log;
  final RandomAccessFile _batches;
  bool _closed = false;

  void say(String text) {
    _out(text);
    _write(text);
  }

  void err(String text) {
    _err(text);
    _write(text);
  }

  void _write(String text) {
    if (_closed) return;
    _log.writeStringSync(text.endsWith('\n') ? text : '$text\n');
  }

  void batch({
    required int batch,
    required String task,
    required String node,
    required String purpose,
    required List<String> paths,
    required DateTime start,
    required DateTime end,
    required int? exitCode,
    required String outcome,
    int? peakMb,
    DistPlatform? platform,
  }) {
    if (_closed) return;
    final Map<String, Object?> entry = <String, Object?>{
      'batch': batch,
      'task': task,
      'node': node,
      if (platform != null) 'platform': platform.name,
      'purpose': purpose,
      'units': paths.length,
      'paths': paths,
      'start': start.toUtc().toIso8601String(),
      'end': end.toUtc().toIso8601String(),
      'ms': end.difference(start).inMilliseconds,
      'exitCode': exitCode,
      'outcome': outcome,
      if (peakMb != null) 'peakMb': peakMb,
    };
    _batches.writeStringSync('${jsonEncode(entry)}\n');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _log.closeSync();
    _batches.closeSync();
  }
}

String _queuedLine(SchedQueued q) =>
    'queued: ${q.ahead} job(s) ahead'
    '${q.eta == null ? '' : ', about ${(q.eta!.inSeconds / 60).ceil()} min'}'
    '${q.why == null ? '' : ' (${q.why})'}';

/// The exit code and text of a job the daemon ended without results.
({int code, String text}) _endedOf(Exception reason) => switch (reason) {
  SchedHopeless() => (code: kSchedHopelessExit, text: '$reason'),
  SchedSuperseded() => (code: kSchedSupersededExit, text: '$reason'),
  SchedJobTimedOut() => (code: kSchedTimedOutExit, text: '$reason'),
  SchedFailed() => (code: kSchedUnavailableExit, text: '$reason'),
  _ => (code: kHeavyRedExit, text: '$reason'),
};

/// The exit code of a test job by its [verdict]: green 0; red 1 when a
/// batch failed or a suite went missing for any other reason; otherwise,
/// when every suite that did not run is one the scheduler handed back
/// ([DistRunVerdict.noWorker], not left to CI, with why per node) and none
/// that ran failed -- never a red verdict on any test:
///  - [kSchedUnplaceableExit] when one of them no node can ever run as
///    things are (none has its platform / capabilities, or each one that
///    does is barred for the job, past its memory limit, or failed it):
///    running it again changes nothing until the nodes or the options do;
///  - [kSchedHopelessExit] when every one of them is in [stalled]: some
///    node could run it, but none was available to (unhealthy, every slot
///    someone else's, its worker short of memory, failed to prepare) for
///    kSchedStalledFor in total -- a wait that ran out; it may run once a
///    node is back.
int schedTestExitCode(
  DistRunVerdict verdict, {
  Iterable<DistNoWorker> stalled = const <DistNoWorker>[],
}) {
  if (verdict.failure == null) return kHeavyOkExit;
  if (verdict.failedBatches.isNotEmpty || verdict.notRun.isEmpty) {
    return kHeavyRedExit;
  }
  if (verdict.filtered &&
      verdict.results.isNotEmpty &&
      verdict.testsCompleted == 0) {
    return kHeavyRedExit;
  }
  final Map<String, int> stranded = <String, int>{};
  for (final DistNoWorker n in verdict.noWorker) {
    if (!n.leftToCi) stranded[n.unit.path] = (stranded[n.unit.path] ?? 0) + 1;
  }
  if (stranded.isEmpty) return kHeavyRedExit;
  for (final String path in verdict.notRun) {
    final int left = stranded[path] ?? 0;
    if (left == 0) return kHeavyRedExit;
    stranded[path] = left - 1;
  }
  final Set<DistNoWorker> waited = Set<DistNoWorker>.identity()
    ..addAll(stalled);
  return verdict.noWorker.every(
        (DistNoWorker n) => n.leftToCi || waited.contains(n),
      )
      ? kSchedHopelessExit
      : kSchedUnplaceableExit;
}

/// What a job's event stream closing without a [SchedJobEnded] means: the
/// scheduler stopped talking about the job, the same failure as a lost
/// connection -- kSchedUnavailableExit, which the entries answer with one
/// reconnect and resubmit (sched_entry.dart SchedEntry.runJob). Never a
/// verdict on the work and never a "wait ran out" (kSchedHopelessExit).
const SchedFailed kSchedJobStreamClosed = SchedFailed(
  'the scheduler closed the job without ending it',
);

// ---------------------------------------------------------------- test jobs

/// Runs a test / itest job through the scheduler; returns its exit code
/// (0 green, 1 red, [kSchedUsageExit], [kSchedHopelessExit],
/// [kSchedSupersededExit], [kSchedTimedOutExit]). The last line printed is
/// `DIST TEST VERDICT: PASSED|FAILED|NOT RUN - ...`.
///
/// [local] runs this machine's batches (default [SchedLocalRunner]), and
/// [copies] has the checkouts for the ones that find the worktree taken
/// (default, without a [local]: [_localCopies]);
/// [source] makes the snapshot remote batches run (default
/// [schedJobSource]). [memory]: the suites it has a green of that holds for
/// this tree are not run and counted as passed (the verdict says how many),
/// and it is given what passes here.
Future<int> runSchedTestJob(
  SchedClient client,
  SchedTestJobSpec spec, {
  void Function(String line)? out,
  void Function(String line)? err,
  SchedLocalExecutor? local,
  SchedLocalCopies? copies,
  SchedSourceMaker source = schedJobSource,
  Map<String, DistPlatform> platforms = const <String, DistPlatform>{},
  File? faults,
  SuiteMemory? memory,
}) async {
  final String runId = schedRunId();
  final Directory dir = Directory(
    spec.outputDir ?? '${spec.repoRoot}/.codex-test/dist/$runId',
  )..createSync(recursive: true);
  final _RunLog log = _RunLog(
    dir,
    out ?? stdout.writeln,
    err ?? stderr.writeln,
  );
  try {
    SchedTestPlan plan;
    try {
      plan = await planTestAside(spec);
    } on SchedPlanError catch (e) {
      log.err(e.message);
      return kSchedUsageExit;
    }
    final Map<String, SuiteGreen> remembered =
        memory?.lookUp(plan.units) ?? const <String, SuiteGreen>{};
    if (remembered.isNotEmpty) {
      log.say(
        '${remembered.length} of ${plan.units.length} suite(s) not run again: '
        'none of their inputs changed since they passed '
        '(fushi/tool/test_flow/suite_results.dart; --no-cache runs them all)',
      );
      File('${dir.path}/from-cache.txt').writeAsStringSync(
        <String>[
          for (final MapEntry<String, SuiteGreen> e in remembered.entries)
            '${e.key}\t${e.value.tests}\t${e.value.at.toIso8601String()}\t'
                '${e.value.node}\n',
        ].join(),
      );
      if (remembered.length == plan.units.length) {
        log.say(rememberedVerdict(remembered));
        return kHeavyOkExit;
      }
      plan = plan.without(remembered.keys.toSet());
    }
    _printPlan(log, plan.units);
    if (plan.excluded.isNotEmpty) {
      log.say(
        '${plan.excluded.length} suite(s) not run: --exclude-tags excludes '
        'every test of them (their library tags): '
        '${plan.excluded.join(', ')}',
      );
    }
    log.say('logs: ${dir.absolute.path}');
    final SchedJobSource? src = spec.remoteAllowed
        ? await source(spec.repoRoot, log.say)
        : null;
    if (spec.noLocal && src == null) {
      log.say(
        'DIST TEST VERDICT: NOT RUN - no node can run it: no other machine '
        'may run it and this one is left out (no snapshot / not offloadable)',
      );
      return kSchedUnplaceableExit;
    }
    if (memory != null && src != null && src.snapshot.tree != memory.tree) {
      // Edited since the run began, or a file the snapshot holds at HEAD:
      // what the other machines run is not what the keys are of.
      memory.drop('the snapshot is of another tree');
    }
    final SchedTestWork work = SchedTestWork(
      package: spec.package,
      flutterArgs: <String>[
        for (final String a in spec.flutterArgs)
          if (a != '--coverage') a,
      ],
      concurrency: spec.concurrency,
      coverage: spec.coverage,
      itest: spec.itest,
      memScope:
          spec.memScope ??
          testMemScope(
            closureFiles: null,
            testers: spec.concurrency,
            flutter:
                testRunnerOfDir('${spec.repoRoot}/${spec.package}') !=
                TestRunner.dart,
          ),
    );
    SchedLocalRunner runner(String root, {bool nativeLibs = true}) =>
        SchedLocalRunner(
          repoRoot: root,
          work: work,
          // This machine's Job ceiling, not the kind's: the kind's goes
          // to the scheduler for the other machines (BUG-5862).
          capMb: heavyLocalJobCapMb(spec.localCapMb),
          nativeLibs: nativeLibs,
        );
    // An integration test's app is built into the worktree, once a job. And
    // a run under a parent that holds the worktree (or where no lock is
    // taken) could not tell whether another batch is in it.
    final bool apart =
        src != null &&
        !spec.itest &&
        !spec.noLocal &&
        !spec.worktreeOnly &&
        client.off == null &&
        heavyWorktreeLockSkipReason(Platform.environment, spec.repoRoot) ==
            null;
    return await _TestJob(
      client: client,
      spec: spec,
      plan: plan,
      work: work,
      source: src,
      local: local ?? runner(spec.repoRoot),
      copies: !apart
          ? null
          : local != null
          ? copies
          : await _localCopies(
              spec.repoRoot,
              src.snapshot,
              // worker_prepare.sh has just got the libraries ready.
              (String root) => runner(root, nativeLibs: false),
              log,
            ),
      log: log,
      platforms: platforms,
      faults: faults,
      memory: memory,
      remembered: <String, int>{
        for (final MapEntry<String, SuiteGreen> e in remembered.entries)
          e.key: e.value.tests,
      },
    ).run();
  } finally {
    log.close();
  }
}

/// The verdict of a run every suite of which has a green that holds.
String rememberedVerdict(Map<String, SuiteGreen> greens) {
  final DistRunVerdict v = DistRunVerdict(
    results: const <DistBatchResult>[],
    requested: greens.keys.toList(),
    remembered: <String, int>{
      for (final MapEntry<String, SuiteGreen> e in greens.entries)
        e.key: e.value.tests,
    },
  );
  return 'DIST TEST VERDICT: PASSED - ${v.suitesRan} of ${v.requested.length} '
      'suites, ${v.testsCompleted} tests ran on 0 worker(s) in 0s'
      '${v.rememberedNote}';
}

/// The checkouts of [repoRoot]'s repository on this machine for local batches
/// of [snapshot], or null (said on [log]) when there can be none.
Future<SchedLocalCopies?> _localCopies(
  String repoRoot,
  SchedSnapshot snapshot,
  SchedLocalExecutor Function(String root) executor,
  _RunLog log,
) async {
  try {
    final SchedLocalCheckouts pool = SchedLocalCheckouts(
      pool: await schedCheckoutPool(heavyStateDir(), repoRoot),
      commit: snapshot.commit,
      tree: snapshot.tree,
      most: heavySlotCount(readMemorySnapshot()),
      executor: executor,
      make: (String root) => schedMakeCheckout(repoRoot, root),
      prepare:
          (
            String root, {
            required String commit,
            required Map<String, String> environment,
            required void Function(Future<void> Function() stop) running,
            required void Function(String line) log,
          }) => schedPrepareCheckout(
            root,
            commit: commit,
            environment: environment,
            running: running,
            log: log,
            toolDir: '$repoRoot/fushi/tool',
            sdkBin: File(
              FlutterSdkExecutables.current(checkout: repoRoot).flutter(),
            ).parent.path,
          ),
      clean: schedCheckoutClean,
      freeGb: schedDiskFreeGb,
    );
    // Beside the job: nothing waits for it.
    unawaited(pool.sweep(log.say));
    return pool;
  } on SchedCheckoutError catch (e) {
    log.say('one local batch at a time ($e)');
    return null;
  }
}

void _printPlan(_RunLog log, List<DistUnit> units) {
  final Map<String, (int, int)> byLabel = <String, (int, int)>{};
  for (final DistUnit u in units) {
    final (int, int) prev = byLabel[u.label] ?? (0, 0);
    byLabel[u.label] = (prev.$1 + 1, prev.$2 + u.weightMs);
  }
  final int totalMs = units.fold<int>(0, (int s, DistUnit u) => s + u.weightMs);
  log.say(
    '${units.length} suite placements, ~${(totalMs / 60000).toStringAsFixed(1)} '
    'model minutes; the scheduler cuts batches for every node:',
  );
  for (final String label in byLabel.keys.toList()..sort()) {
    final (int, int) v = byLabel[label]!;
    log.say(
      '  $label: ${v.$1} suites, ~${(v.$2 / 60000).toStringAsFixed(1)} min',
    );
  }
}

enum _Purpose { first, retry, rerun }

/// A red suite of the first runs, and what its re-runs said so far.
class _Red {
  _Red(this.unit, this.run);

  final DistUnit unit;
  final DistSuiteRun run;

  /// Every other run of the suite that came to a verdict.
  final List<DistSuiteRun> others = <DistSuiteRun>[];

  /// Re-runs that said nothing: no fair run, or the failing test not run.
  int wasted = 0;

  /// The machines the re-run out now is kept off besides the red one.
  Set<String> spared = <String>{};

  /// A re-run of it is out. Each red goes on by itself as soon as its own is
  /// back: in rounds, one slow machine's held up what was asked for all the
  /// others (BUG-7126).
  bool out = false;

  /// No machine but one already green can take it: that one again.
  bool sameAgain = false;

  /// No other machine of its platform can take it.
  bool noTwin = false;

  /// Set once nothing more is asked for it, and why when that is not in
  /// [judgeNodeRed]'s words.
  bool closed = false;
  String? gaveUp;

  DistNodeVerdict get verdict => judgeNodeRed(run, others);
}

/// A red suite's re-runs that may come to nothing before it stays red.
const int _kMaxWasted = 2;

class _Unit {
  _Unit(
    this.id,
    this.unit,
    this.purpose, {
    this.red,
    this.spawns = false,
    int? origin,
  }) : origin = origin ?? id;

  final int id;

  /// The placement it stands for: its own, or the first run's a retry is of.
  final int origin;
  final DistUnit unit;
  final _Purpose purpose;

  /// Rerun: the red it is for.
  final _Red? red;

  /// [SchedUnit.spawns].
  final bool spawns;

  SchedUnit get sched => SchedUnit(
    id: id,
    path: unit.path,
    weightMs: unit.weightMs,
    platforms: unit.platforms,
    capabilities: unit.capabilities,
    memHeavy: unit.memHeavy,
    guessed: unit.guessed,
    spawns: spawns,
    confirms: purpose == _Purpose.rerun,
  );
}

class _RemoteTask {
  _RemoteTask(this.batch, this.node, this.units, this.start);
  final int batch;
  final String node;
  final List<int> units;
  final DateTime start;
  final List<String> lines = <String>[];
}

/// A local batch that got no fair run, held while its units are retried
/// on another node: dropped when they all come back, recorded red when any
/// of them cannot be placed.
class _Held {
  _Held(this.result, this.ids, this.retries, this.recovery);

  /// The batch's own units.
  final List<int> ids;
  final StallRecovery? recovery;
  final DistBatchResult result;
  final Set<int> retries;
}

class _TestJob {
  _TestJob({
    required this.client,
    required this.spec,
    required this.plan,
    required this.work,
    required this.source,
    required this.local,
    required this.copies,
    required this.log,
    required this.platforms,
    required this.faults,
    this.memory,
    this.remembered = const <String, int>{},
  }) : filtered = distTestFilterActive(spec.flutterArgs);

  final SchedClient client;
  final SchedTestJobSpec spec;
  final SchedTestPlan plan;
  final SchedTestWork work;
  final SchedJobSource? source;
  final SchedLocalExecutor local;

  /// Where a local batch goes that finds the worktree taken; null: it waits.
  SchedLocalCopies? copies;
  final _RunLog log;
  final bool filtered;

  /// The platform of each other node, by name; one missing is not known.
  final Map<String, DistPlatform> platforms;

  /// The ledger of reds that were a machine's own; null: none is kept.
  final File? faults;

  /// Who is told which suites passed; null: nobody.
  final SuiteMemory? memory;

  /// The suites not in [plan] because [memory] has a green of them, and their
  /// tests.
  final Map<String, int> remembered;

  late final SchedJobHandle _handle;
  final Map<int, _Unit> _units = <int, _Unit>{};
  final Set<int> _pending = <int>{};

  /// The suites no machine has taken yet ([_handedOut]).
  final Set<int> _waiting = <int>{};
  bool _saidHandedOut = false;
  int _nextUnit = 1;
  int _nextBatch = 1;

  final List<DistBatchResult> _results = <DistBatchResult>[];
  final List<String> _coverage = <String>[];
  final Map<int, int> _weightByBatch = <int, int>{};
  final List<DistNoWorker> _noWorker = <DistNoWorker>[];

  /// Why the scheduler found no node for each of [_noWorker] (its
  /// `unplaceable` why: per node, what keeps the suite off it).
  final List<String> _noWorkerWhy = <String>[];

  /// The ones of [_noWorker] some node could have run but none was
  /// available to for kSchedStalledFor (SchedUnplaceable.stalled).
  final List<DistNoWorker> _stalled = <DistNoWorker>[];
  final List<DistRerun> _reruns = <DistRerun>[];
  final List<DistNotRerun> _notRerun = <DistNotRerun>[];

  final Map<String, _RemoteTask> _remote = <String, _RemoteTask>{};

  /// Every local task from its grant until it is done (sched_local_task.dart):
  /// what a stop reaches, whatever phase the task is in.
  final Map<String, SchedLocalTask> _localTasks = <String, SchedLocalTask>{};
  final List<RecoveredSuites> _recovered = <RecoveredSuites>[];
  final Map<int, _Held> _heldByRetry = <int, _Held>{};

  /// [_Unit.origin] -> how many of its journaled first runs came to nothing
  /// and no journaled retry answers for: what readGateDistRun would count as
  /// owed ([_settle]).
  final Map<int, int> _owed = <int, int>{};

  /// Every local task's whole handling (run, localDone, journal, result).
  final Set<Future<void>> _localFlows = <Future<void>>{};
  Future<String?>? _prepared;

  /// The red suites being looked into; null before the first runs are in.
  List<_Red>? _reds;

  /// By suite: its runs that are no result here but had a test of it fail
  /// before they broke off ([_speaksAgainst]).
  final Map<String, List<DistSuiteRun>> _broken =
      <String, List<DistSuiteRun>>{};
  String? _lastQueued;
  final Stopwatch _wall = Stopwatch();
  final Completer<int> _end = Completer<int>();

  /// Set once the job is over (verdict or ended): late events are ignored.
  bool _over = false;

  SchedJobKind get _kind => spec.itest ? SchedJobKind.itest : SchedJobKind.test;

  Future<int> run() async {
    final List<SchedUnit> first = <SchedUnit>[
      for (final DistUnit u in plan.units) _add(u, _Purpose.first).sched,
    ];
    _wall.start();
    _handle = submitSessionJob(
      client,
      SchedJobRequest(
        kind: _kind,
        label: spec.label,
        cwd: '${spec.repoRoot}/${spec.package}',
        worktreeRoot: spec.repoRoot,
        units: first,
        work: work,
        localBookMb: spec.localBookMb,
        localBookMeasured: spec.localBookMeasured,
        localCapMb: spec.localCapMb,
        localAllowed: !spec.noLocal,
        worktreeExclusive: schedJobWritesWorktree(_kind),
        localCopies: copies != null,
        snapshot: source?.snapshot,
        flutterVersion: source?.flutterVersion,
        prepareKey: source?.prepareKey,
        nodes: spec.nodes,
        runKey: spec.runKey,
        waitMax: spec.waitMax,
        maxRun: spec.maxRun,
        priority: spec.priority,
        urgent: spec.urgent,
      ),
    );
    final StreamSubscription<SchedJobEvent> sub = _handle.events.listen(
      _on,
      onDone: () {
        if (_over) return;
        unawaited(_ended(kSchedJobStreamClosed));
      },
      onError: (Object e) {
        if (_over) return;
        unawaited(_ended(SchedFailed('scheduler connection: $e')));
      },
    );
    // A signal can stop this run, never mark it successful. The gate
    // independently verifies the complete partition before it can pass.
    final watched = spec.assistHosted || spec.watchGreen;
    void yieldIfCovered() {
      if (_over) return;
      bool seen(String file) => File('${log.dir.path}/$file').existsSync();
      final String reason;
      if (spec.assistHosted && seen(kHostedStartedFile)) {
        reason = kHostedYieldReason;
      } else if (spec.watchGreen && seen(kMovedUnitFile)) {
        reason = kMovedUnitReason;
      } else if (spec.watchGreen && seen(kGreenUnitFile)) {
        reason = kGreenUnitReason;
      } else {
        return;
      }
      log.say('Releasing redundant unit: $reason');
      unawaited(_ended(const SchedSuperseded(), explanation: reason));
      _handle.cancel();
    }

    final Timer? watch = watched
        ? Timer.periodic(const Duration(seconds: 3), (_) => yieldIfCovered())
        : null;
    if (watched) yieldIfCovered();
    final int code = await _end.future;
    watch?.cancel();
    await sub.cancel();
    return code;
  }

  DistPlatform? _platformOf(String node) => node == kSchedLocalNode
      ? distHostPlatform()
      : SchedCloudProvider.ofNode(node) != null
      ? DistPlatform.linux
      : platforms[node];

  _Unit _add(DistUnit u, _Purpose purpose, {_Red? red, int? origin}) {
    final _Unit unit = _Unit(
      _nextUnit++,
      u,
      purpose,
      red: red,
      origin: origin,
      spawns: plan.spawning.contains(u.path),
    );
    _units[unit.id] = unit;
    _pending.add(unit.id);
    if (purpose != _Purpose.rerun) _waiting.add(unit.id);
    return unit;
  }

  /// [ids] are at a machine, or have none. Once next to nothing of the run
  /// waits for one any more, says so to whoever feeds the machines one run
  /// after another ([kHandedOutFile]): what is left is a tail no other run
  /// has to wait for.
  void _handedOut(Iterable<int> ids) {
    _waiting.removeAll(ids);
    if (_saidHandedOut ||
        _waiting.length * kHandedOutShare > plan.units.length) {
      return;
    }
    _saidHandedOut = true;
    File('${log.dir.path}/$kHandedOutFile').writeAsStringSync('');
  }

  void _on(SchedJobEvent e) {
    if (_over) {
      // A local task handed out after the end is not begun, and so goes back.
      return;
    }
    switch (e) {
      case SchedQueued():
        final String line = _queuedLine(e);
        if (line != _lastQueued) log.say(line);
        _lastQueued = line;
      case SchedRunLocal():
        // Registered now, before anything is awaited: a stop that comes
        // while it prepares or waits for the worktree lock reaches it.
        if (!_handle.localBegan(e.task)) return;
        final SchedLocalTask task = SchedLocalTask(e.task);
        _localTasks[e.task] = task;
        _handedOut(e.units);
        late final Future<void> flow;
        flow = _runLocal(e, task).whenComplete(() => _localFlows.remove(flow));
        _localFlows.add(flow);
      case SchedCancelLocal():
        final SchedLocalTask? t = _localTasks[e.task];
        if (t != null) {
          log.say(
            '[local] task ${e.task} stopped by the scheduler '
            '(${t.phase.name})',
          );
          unawaited(t.cancel());
        }
      case SchedRemoteStarted():
        final _RemoteTask t = _RemoteTask(
          _nextBatch++,
          e.node,
          e.units,
          DateTime.now(),
        );
        _remote[e.task] = t;
        _handedOut(e.units);
        log.say(
          '[${schedSlotLabel(e.node, e.slot)}] batch ${t.batch}: ${e.units.length} suite(s)',
        );
      case SchedRemoteLine():
        _remote[e.task]?.lines.add(e.line);
        _watchCompile(e.line);
      case SchedNote():
        log.say(e.text);
      case SchedRemoteDone():
        _remoteDone(e);
      case SchedRemoteLost():
        _remoteLost(e);
      case SchedUnplaceable():
        _unplaceable(e);
      case SchedJobDone():
        _advance();
      case SchedJobEnded():
        unawaited(_ended(e.reason));
    }
  }

  final CompileBreakWatch _compile = CompileBreakWatch();

  /// Ends the job at the first line that several of its suites fail to compile
  /// at: the others would each compile the app to say the same. Not for a
  /// merge gate or a CI shard, which look at each suite's own result.
  void _watchCompile(String line) {
    if (_over ||
        spec.priority.judgesEverySuite ||
        spec.assistHosted ||
        spec.watchGreen ||
        spec.asHosted) {
      return;
    }
    final CompileBreak? found = _compile.addLine(line);
    if (found == null) return;
    _over = true;
    final int passed = _results.fold<int>(
      0,
      (int n, DistBatchResult r) => n + _passedIn(r).length,
    );
    _handle.cancel();
    unawaited(
      _stopLocal().then((_) {
        _journalLost();
        log.say(
          'DIST TEST VERDICT: FAILED - the code does not compile: $found\n'
          '${found.suites.length} suites failed there and every other one that '
          'uses it would: stopped after $passed of ${plan.units.length} '
          'suite(s) passed, the rest was not run. Fix that line and run the '
          'same command again',
        );
        _end.complete(kHeavyRedExit);
      }),
    );
  }

  /// A remote batch with no verdict: journaled now; its units are the
  /// daemon's to move on.
  void _remoteLost(SchedRemoteLost e) {
    final _RemoteTask? t = _remote.remove(e.task);
    if (t == null) return;
    log.say('[${e.node}] batch ${t.batch}: no result (${e.why})');
    if (t.lines.isNotEmpty) {
      final bool rerun = _isRerun(t.units);
      File(
        '${log.dir.path}/${rerun ? 'rerun' : 'batch'}-${t.batch}.${e.node}.jsonl',
      ).writeAsStringSync('${t.lines.join('\n')}\n');
      _speaksAgainst(
        t.units,
        DistBatchResult(
          batchId: t.batch,
          worker: e.node,
          files: <String>[
            for (final int id in t.units)
              if (_units.containsKey(id)) _path(id),
          ],
          exitCode: -1,
          lines: t.lines,
          elapsed: DateTime.now().difference(t.start),
          infraError: e.why,
          filtered: filtered,
        ),
      );
    }
    log.batch(
      batch: t.batch,
      task: e.task,
      node: e.node,
      purpose: _purposeOf(t.units),
      paths: <String>[
        for (final int id in t.units)
          if (_units.containsKey(id)) _path(id),
      ],
      start: t.start,
      end: DateTime.now(),
      exitCode: null,
      outcome: 'infra',
      platform: _platformOf(e.node),
    );
    _owe(t.units);
  }

  /// The suites batch [r] shows to have passed; a red whose suite is not known
  /// is everyone's.
  static List<String> _passedIn(DistBatchResult r) {
    if (r.infraError != null) return const <String>[];
    final Set<String> red = failedSuitesOf(r).toSet();
    final Set<String> files = r.files.toSet();
    if (r.failure != null &&
        (red.isEmpty ||
            r.summary.errors.any(
              (FlutterTestErrorEvent e) =>
                  matchKnownSuite(e.suitePath, files) == null,
            ))) {
      return const <String>[];
    }
    final Set<String> missing = r.missingSuites.toSet();
    return <String>[
      for (final String f in r.files)
        if (!red.contains(f) && !missing.contains(f)) f,
    ];
  }

  /// Batch [r] is no result (it broke off, or is a second copy), but a test
  /// that failed in it did fail at this commit: that suite's red is no
  /// machine's own.
  void _speaksAgainst(List<int> ids, DistBatchResult r) {
    for (final int id in ids) {
      final _Unit? u = _units[id];
      if (u == null) continue;
      if (DistSuiteRun.brokenOff(
            r,
            u.unit.path,
            platform: _platformOf(r.worker),
          )
          case final DistSuiteRun run) {
        (u.red?.others ?? (_broken[u.unit.path] ??= <DistSuiteRun>[])).add(run);
      }
    }
  }

  void _remoteDone(SchedRemoteDone e) {
    final _RemoteTask? t = _remote.remove(e.task);
    if (t == null) return;
    final List<String> lines;
    final List<String> lcov;
    if (work.itest) {
      lines = expandDistItestReports(t.lines);
      lcov = const <String>[];
    } else {
      final ({List<String> lines, List<String> lcov}) split = splitDistCoverage(
        t.lines,
      );
      lines = split.lines;
      lcov = split.lcov;
    }
    _accept(
      batch: t.batch,
      task: e.task,
      node: e.node,
      ids: t.units,
      exitCode: e.exitCode,
      lines: lines,
      coverage: lcov,
      elapsed: e.ran,
      start: t.start,
      infraError: e.infra,
    );
  }

  Duration _timeout(List<String> files, int weightMs) =>
      Duration(milliseconds: weightMs * 3) +
      const Duration(minutes: 10) +
      (work.coverage
          ? kDistCoverageProcessCost *
                splitByPathChars(files, kLocalMaxCommandChars).length
          : Duration.zero);

  /// One local task, from its grant to its report; the task leaves
  /// [_localTasks] before anything reports (localDone, the batch's result),
  /// so [_advance] never waits for a task that is over.
  Future<void> _runLocal(SchedRunLocal g, SchedLocalTask task) async {
    final int batch = _nextBatch++;
    final DateTime start = DateTime.now();
    final List<int> ids = g.units.where(_units.containsKey).toList();
    final List<String> files = <String>[for (final int id in ids) _path(id)];
    final int weight = ids.fold<int>(
      0,
      (int s, int id) => s + _units[id]!.unit.weightMs,
    );
    final Stopwatch sw = Stopwatch()..start();
    void retire() {
      task.done();
      _localTasks.remove(g.task);
    }

    /// Gives the slot back while somebody else has the worktree
    /// ([SchedJobHandle.giveBack]); false: it cannot, and waits with it.
    bool giveBack({bool noCopies = false}) {
      if (!_handle.giveBack(g.task, noCopies: noCopies)) return false;
      log.say(
        '[local] batch $batch: this worktree is taken; its slot goes to '
        'others until it is free',
      );
      retire();
      _journalCancelled(batch, g.task, ids, files, start, null);
      return true;
    }

    /// [SchedLocalExecutor.prepare], once for the job; null: what it needs the
    /// worktree for waits, and the slot was given back.
    Future<({String? cannot})?> prepared() async {
      for (Duration? most = kHeavyWorktreeLockBrief; ; most = null) {
        final Future<String?> p = _prepared ??= local
            .prepare(log.say, lockWaitMax: most)
            .catchError(
              (Object e) => '$e',
              test: (e) => e is! HeavyWaitTimeout,
            );
        try {
          return (cannot: await p);
        } on HeavyWaitTimeout {
          if (identical(_prepared, p)) _prepared = null;
          if (task.cancelled || _over) return (cannot: null);
          if (giveBack()) return null;
        }
      }
    }

    String? cannot;
    try {
      task.enter(SchedLocalPhase.preparing);
      final ({String? cannot})? ready = await prepared();
      if (ready == null) return;
      cannot = ready.cannot;
      if (cannot == null && !_over) task.enter(SchedLocalPhase.waitingLock);
    } on SchedLocalCancelled {
      // Stopped before it ran: reported as cancelled below.
    }
    if (task.cancelled || (_over && cannot == null)) {
      retire();
      _handle.localDone(g.task);
      _journalCancelled(batch, g.task, ids, files, start, null);
      return;
    }
    if (cannot != null) {
      retire();
      _handle.localDone(
        g.task,
        exitCode: -1,
        ran: sw.elapsed,
        infra: 'cannot run tests here: ${cannot.split('\n').first}',
      );
      if (_over) return;
      log.say('[local] cannot run tests here: ${cannot.split('\n').first}');
      _accept(
        batch: batch,
        task: g.task,
        node: kSchedLocalNode,
        ids: ids,
        exitCode: -1,
        lines: const <String>[],
        coverage: const <String>[],
        elapsed: sw.elapsed,
        start: start,
        infraError:
            'this machine cannot run tests: ${cannot.split('\n').first}',
      );
      return;
    }
    final IOSink stderrLog = File(
      '${log.dir.path}/${_isRerun(ids) ? 'rerun' : 'batch'}-$batch.$kSchedLocalNode.stderr.log',
    ).openWrite();
    // What the batch itself took: neither the wait for the worktree nor what
    // a checkout took to get ready says anything of this machine's speed.
    final Stopwatch ran = Stopwatch();
    SchedLocalBatchRequest request(Map<String, String> held) {
      if (task.cancelled) throw SchedLocalCancelled(task.phase);
      ran.start();
      return SchedLocalBatchRequest(
        task: g.task,
        files: files,
        environment: <String, String>{...g.childEnvironment, ...held},
        timeout: _timeout(files, weight),
        stderrLog: stderrLog,
        onLine: _watchCompile,
      );
    }

    Future<SchedLocalRun> done(SchedLocalBatch running) {
      task.running(running.cancel);
      return running.done;
    }

    Future<SchedLocalRun> inWorktree({Duration? waitMax}) =>
        withHeavyWorktreeForRun(
          schedJobWritesWorktree(_kind),
          spec.repoRoot,
          spec.label,
          (Map<String, String> lockEnvironment) {
            final SchedLocalBatchRequest r = request(lockEnvironment);
            log.say('[local] batch $batch: ${files.length} suite(s)');
            return done(local.start(r));
          },
          waitMax: waitMax,
          // The lock wait ends as soon as the task is stopped.
          callerGone: () => task.cancelled,
          log: waitMax == null ? log.say : (_) {},
        );

    /// The batch in a checkout of its own; null when there is none.
    Future<SchedLocalRun?> inCheckout(
      SchedLocalCopies from, {
      required bool onlyReady,
    }) async {
      final ({SchedLocalCheckout checkout, SchedLocalExecutor executor})? at;
      try {
        at = await from.take(
          environment: g.childEnvironment,
          running: task.running,
          log: log.say,
          onlyReady: onlyReady,
        );
      } on SchedCheckoutError catch (e) {
        if (task.cancelled) rethrow;
        // Not asked again: this job's next batches would fail like this one.
        copies = null;
        log.say('[local] one batch at a time from now on: $e');
        return null;
      }
      if (at == null) return null;
      try {
        final SchedLocalBatchRequest r = request(const <String, String>{});
        final String? bad = await at.executor.prepare(log.say);
        if (bad != null) throw SchedCheckoutError(bad);
        log.say(
          '[local] batch $batch: ${files.length} suite(s), in '
          '${at.checkout.root}',
        );
        return await done(at.executor.start(r));
      } finally {
        at.checkout.release();
      }
    }

    Future<SchedLocalRun?> tryWorktree(Duration waitMax) async {
      try {
        return await inWorktree(waitMax: waitMax);
      } on HeavyWaitTimeout catch (e) {
        if (waitMax > Duration.zero) log.say('$e');
        return null;
      }
    }

    SchedLocalRun run;
    try {
      final SchedLocalCopies? apart = copies;
      SchedLocalRun? ended;
      if (apart != null) {
        ended =
            await tryWorktree(Duration.zero) ??
            await inCheckout(apart, onlyReady: true);
        if (ended == null && copies != null) {
          // A checkout that has to be got ready first takes longer than a
          // short hold of the worktree (a native library check) does.
          ended =
              await tryWorktree(
                const Duration(milliseconds: kSchedColdPrepareMs),
              ) ??
              await inCheckout(apart, onlyReady: false);
        }
      }
      ended ??= await tryWorktree(kHeavyWorktreeLockBrief);
      if (ended == null &&
          !task.cancelled &&
          !_over &&
          giveBack(noCopies: copies == null)) {
        await stderrLog.close();
        return;
      }
      run = ended ?? await inWorktree();
    } on Object catch (e) {
      run = task.cancelled
          ? const SchedLocalRun(
              exitCode: -1,
              lines: <String>[],
              cancelled: true,
              infraError: 'stopped while waiting for the worktree lock',
            )
          : SchedLocalRun(
              exitCode: -1,
              lines: const <String>[],
              infraError: 'could not run here: $e',
            );
    }
    retire();
    await stderrLog.close();
    ran.stop();
    _handle.localDone(
      g.task,
      exitCode: run.cancelled ? null : run.exitCode,
      ran: _kind == SchedJobKind.test
          ? schedBatchTested(ran.elapsed, run.lines)
          : ran.elapsed,
      peakMb: run.peakMb,
      cpu: run.cpu,
      infra: run.cancelled ? null : run.infraError,
    );
    if (run.cancelled || _over) {
      _journalCancelled(batch, g.task, ids, files, start, run.peakMb);
      return;
    }
    _accept(
      batch: batch,
      task: g.task,
      node: kSchedLocalNode,
      ids: ids,
      exitCode: run.exitCode,
      lines: run.lines,
      coverage: run.coverage,
      elapsed: ran.elapsed,
      start: start,
      infraError: run.infraError,
      peakMb: run.peakMb,
    );
  }

  /// A local batch stopped (or the job over) before it had a result.
  void _journalCancelled(
    int batch,
    String task,
    List<int> ids,
    List<String> files,
    DateTime start,
    int? peakMb,
  ) {
    log.batch(
      batch: batch,
      task: task,
      node: kSchedLocalNode,
      purpose: _purposeOf(ids),
      paths: files,
      start: start,
      end: DateTime.now(),
      exitCode: null,
      outcome: 'cancelled',
      peakMb: peakMb,
    );
    _owe(ids);
    if (_over) return;
    log.say('[local] batch $batch cancelled');
    _advance();
  }

  String _path(int id) => _units[id]!.unit.path;
  bool _isRerun(List<int> ids) =>
      ids.isNotEmpty && _units[ids.first]!.purpose == _Purpose.rerun;

  /// A batch of first runs and retries together is one of first runs: called
  /// a retry, it would answer for a run its first ones do not have.
  String _purposeOf(List<int> ids) => ids.isEmpty || ids.any(_isFirst)
      ? _Purpose.first.name
      : _units[ids.first]!.purpose.name;
  bool _isFirst(int id) => _units[id]!.purpose == _Purpose.first;

  /// The batch of [ids] was journaled as come to nothing.
  void _owe(List<int> ids) {
    if (!ids.any(_isFirst)) return;
    for (final int id in ids) {
      _owed.update(_units[id]!.origin, (int n) => n + 1, ifAbsent: () => 1);
    }
  }

  /// A journaled row answers for one lost run of each of [ids].
  void _credit(Iterable<int> ids) {
    for (final int id in ids) {
      final int origin = _units[id]!.origin;
      final int left = (_owed[origin] ?? 0) - 1;
      left > 0 ? _owed[origin] = left : _owed.remove(origin);
    }
  }

  /// Says in the journal that the lost runs of [ids] are made up for: they
  /// passed in [batch], just journaled. A batch the scheduler took back (its
  /// node was busy, out of memory, gone) goes out again as the first run it
  /// still is, so its own row cannot say so, and the merge gate ran every such
  /// suite once more (BUG-6446). By placement, not by path: a suite that runs
  /// on two platforms has one of each, and one never answers for the other.
  void _settle(int batch, String task, String node, Iterable<int> ids) {
    while (true) {
      final List<int> owed = <int>[
        for (final int id in ids)
          if ((_owed[_units[id]!.origin] ?? 0) > 0) id,
      ];
      if (owed.isEmpty) return;
      final DateTime now = DateTime.now();
      log.batch(
        batch: batch,
        task: task,
        node: node,
        purpose: kDistSettled,
        paths: <String>[for (final int id in owed) _path(id)],
        start: now,
        end: now,
        exitCode: null,
        outcome: kDistSettled,
      );
      _credit(owed);
    }
  }

  /// Unit [id], which had no turn in its batch, once more, for what it was for:
  /// the red it is to confirm, the batch that is held for it.
  _Unit _againFor(int id) {
    final _Unit was = _units[id]!;
    final _Unit unit = _add(
      was.unit,
      was.purpose == _Purpose.first ? _Purpose.retry : was.purpose,
      red: was.red,
      origin: was.origin,
    );
    if (_heldByRetry.remove(id) case final _Held held
        when held.retries.remove(id)) {
      held.retries.add(unit.id);
      _heldByRetry[unit.id] = held;
    }
    return unit;
  }

  /// One batch came back (local or remote).
  void _accept({
    required int batch,
    required String task,
    required String node,
    required List<int> ids,
    required int exitCode,
    required List<String> lines,
    required List<String> coverage,
    required Duration elapsed,
    required DateTime start,
    String? infraError,
    int? peakMb,
  }) {
    // Coverage is written when the run ends: of one that was ended there is
    // none, not of the suites that were through either, so all run again.
    final TimedOutBatch? cut = spec.coverage
        ? null
        : TimedOutBatch.of(infraError, <String>[
            for (final int id in ids) _path(id),
          ], lines);
    if (cut != null) {
      final List<_Unit> again = <_Unit>[
        for (final int id in ids)
          if (cut.rest.contains(_path(id)) && _pending.remove(id))
            _againFor(id),
      ];
      log.say(
        '[$node] batch $batch: $infraError: '
        '${<String>[for (final MapEntry<String, String> h in cut.hung.entries) '${h.key} HUNG at "${h.value}"'].join(', ')}'
        '${cut.hung.isEmpty ? 'no suite hung' : ''}; '
        '${cut.decided.length} other suite(s) had ended, ${again.length} run '
        'again',
      );
      _hung.addAll(cut.hung.keys);
      if (again.isNotEmpty) {
        // As for a batch of which nothing is known: what was slow here may be
        // the machine.
        _handle.more(
          <SchedUnit>[for (final _Unit u in again) u.sched],
          avoid: <int, String>{for (final _Unit u in again) u.id: node},
        );
      }
      _accept(
        batch: batch,
        task: task,
        node: node,
        ids: <int>[
          for (final int id in ids)
            if (!cut.rest.contains(_path(id))) id,
        ],
        exitCode: cut.green ? 0 : 1,
        lines: cut.lines,
        coverage: coverage,
        elapsed: elapsed,
        start: start,
        peakMb: peakMb,
      );
      return;
    }
    final ({List<String> lines, List<SuiteReads> reads}) split =
        splitSuiteReads(lines);
    lines = split.lines;
    final List<String> files = <String>[for (final int id in ids) _path(id)];
    final bool rerun = _isRerun(ids);
    final DistBatchResult r = DistBatchResult(
      batchId: batch,
      worker: node,
      files: files,
      exitCode: exitCode,
      lines: lines,
      elapsed: elapsed,
      infraError: infraError,
      filtered: filtered,
    );
    final String base =
        '${log.dir.path}/${rerun ? 'rerun' : 'batch'}-$batch.$node';
    File(
      '$base.jsonl',
    ).writeAsStringSync(lines.isEmpty ? '' : '${lines.join('\n')}\n');
    final bool live = ids.any(_pending.contains);
    if (!live || r.infraError != null) _speaksAgainst(ids, r);
    final String? failure = r.failure;
    final List<String> passed = _passedIn(r);
    for (final String path in failedSuitesOf(r)) {
      memory?.red(path);
    }
    log.batch(
      batch: batch,
      task: task,
      node: node,
      purpose: _purposeOf(ids),
      paths: files,
      start: start,
      end: DateTime.now(),
      exitCode: exitCode,
      outcome: !live
          ? 'ignored'
          : r.infraError != null
          ? 'infra'
          : failure == null
          ? 'ok'
          : 'failed',
      peakMb: peakMb,
      platform: _platformOf(node),
    );
    if (!live) {
      // A copy of units that already have a result (the daemon's
      // speculative duplicate finished second): not counted twice.
      log.say('[$node] batch $batch: a second copy, ignored');
      return;
    }
    if (!rerun) {
      if (r.infraError != null) {
        _owe(ids);
      } else {
        if (!ids.any(_isFirst)) _credit(ids);
        if (passed.isNotEmpty) {
          _settle(batch, task, node, <int>[
            for (final int id in ids)
              if (passed.contains(_path(id))) id,
          ]);
          // A green on Linux in another platform's place is not that one's.
          final Set<String> partly = <String>{
            for (final int id in ids)
              if (_instead.contains(_units[id]!.origin)) _path(id),
          };
          memory?.passedIn(r, <String>[
            for (final String path in passed)
              if (!partly.contains(path)) path,
          ], split.reads);
        }
      }
    }
    if (rerun) {
      for (final int id in ids) {
        if (!_pending.remove(id)) continue;
        final _Red red = _units[id]!.red!;
        final DistRerunOutcome outcome = _rerunSaid(red, r);
        _reruns.add(
          DistRerun(
            path: red.run.suite,
            redOn: red.run.node,
            rerunOn: node,
            outcome: outcome,
          ),
        );
        log.say(
          '[$node] re-run of ${red.run.suite} (red on ${red.run.node}): '
          '${outcome.name}',
        );
      }
      _advance();
      return;
    }
    final bool firstTry = ids.every(
      (int id) => _units[id]!.purpose == _Purpose.first,
    );
    if (r.infraError != null &&
        firstTry &&
        !(node == kSchedLocalNode && StallRecovery.hasTestError(r))) {
      // No fair run here (timed out, could not start): once more on another
      // node, as dist_test requeued such a batch once. A test process that
      // died on its own says nothing of the node: any may, this one too --
      // often the only one that can.
      // Local Flutter load stalls have per-test evidence. Keep the normal
      // whole retry for coverage, speculative overlap and all other failures.
      final StallRecovery? recovery =
          node == kSchedLocalNode &&
              !spec.itest &&
              !spec.coverage &&
              ids.every(_pending.contains)
          ? StallRecovery.plan(r)
          : null;
      final List<_Unit> retries = <_Unit>[];
      for (final int id in ids) {
        if (!_pending.remove(id)) continue;
        if (recovery != null && !recovery.needsRetry(_path(id))) continue;
        retries.add(
          _add(_units[id]!.unit, _Purpose.retry, origin: _units[id]!.origin),
        );
      }
      final _Held held = _Held(r, ids, <int>{
        for (final _Unit u in retries) u.id,
      }, recovery);
      if (recovery != null) {
        log.say(
          '[$node] batch $batch: retrying ${retries.length} of ${ids.length} suites; '
          'finished suites are provisional until all retries pass',
        );
      }
      for (final _Unit u in retries) {
        _heldByRetry[u.id] = held;
      }
      final bool anyNode = r.testerGone != null && r.infraError == r.testerGone;
      log.say(
        '[$node] batch $batch requeued${anyNode ? '' : ' on another node'}: '
        '${r.infraError}',
      );
      _handle.more(
        <SchedUnit>[for (final _Unit u in retries) u.sched],
        avoid: <int, String>{
          if (!anyNode)
            for (final _Unit u in retries) u.id: node,
        },
      );
      return;
    }
    for (final int id in ids) {
      _pending.remove(id);
      final _Held? held = _heldByRetry.remove(id);
      if (held == null || !held.retries.remove(id)) continue;
      final RecoveredSuites? confirmed = held.recovery?.returned(_path(id), r);
      if (confirmed != null && held.retries.isEmpty) {
        _recovered.add(confirmed);
        // Keep the original infra row and its raw log. Only now may the
        // per-suite gate ledger count the completed files as a fair run.
        final DateTime now = DateTime.now();
        log.batch(
          batch: held.result.batchId,
          task: task,
          node: confirmed.worker,
          purpose: 'recovered',
          paths: confirmed.files,
          start: now,
          end: now,
          exitCode: null,
          outcome: 'ok',
        );
        final List<int> made = <int>[
          for (final int id in held.ids)
            if (confirmed.files.contains(_path(id))) id,
        ];
        _credit(made);
        _settle(held.result.batchId, task, confirmed.worker, made);
        log.say(
          '[${confirmed.worker}] batch ${held.result.batchId}: '
          'confirmed ${confirmed.files.length} completed suites after retry',
        );
      }
    }
    _results.add(r);
    _coverage.addAll(coverage);
    _weightByBatch[batch] = ids.fold<int>(
      0,
      (int s, int id) => s + _units[id]!.unit.weightMs,
    );
    log.say(
      '[$node] batch $batch (${files.length} suites): '
      '${r.summary.testsCompleted} tests, '
      '${failure == null ? 'ok' : 'FAILED'} in ${elapsed.inSeconds}s; '
      '${_pending.length} suites left',
    );
    // Infrastructure retries above can still recover. Once a test failure
    // is recorded, this unit can never be published by the helper. Preserve
    // the original red and use normal cancellation and missing-suite reporting.
    if (spec.assistHosted && failure != null && r.infraError == null) {
      log.say('Hosted assistance stopped after a failed batch; no unit credit');
      unawaited(_finish());
      return;
    }
    _advance();
  }

  /// First runs on Linux of suites that need a platform no machine has
  /// ([DistUnit.onLinuxInstead]), and those of them nothing could run either.
  final Set<int> _instead = <int>{};
  final Set<int> _insteadNowhere = <int>{};

  /// [u], which needs a platform the config has no machine of, runs on Linux
  /// for its other tests, as on CI: a red there is a red. It stays "not run"
  /// for what only its own platform says.
  _Unit? _onLinuxInstead(DistUnit u) {
    final DistUnit? instead = u.onLinuxInstead;
    if (instead == null ||
        _units.values.any(
          (_Unit o) =>
              o.unit.path == u.path &&
              (o.unit.platforms?.contains(DistPlatform.linux) ?? true),
        )) {
      return null;
    }
    final _Unit unit = _add(instead, _Purpose.first);
    _instead.add(unit.id);
    return unit;
  }

  void _unplaceable(SchedUnplaceable e) {
    final List<_Unit> instead = <_Unit>[];
    for (final int id in e.units) {
      _handedOut(<int>[id]);
      if (!_pending.remove(id)) continue;
      final _Unit u = _units[id]!;
      if (_instead.contains(id)) {
        _insteadNowhere.add(id);
        log.say('  ${u.unit.path}: nor can a Linux machine run it (${e.why})');
        continue;
      }
      switch (u.purpose) {
        case _Purpose.first:
          final DistNoWorker n = DistNoWorker.forUnit(
            u.unit,
            noConfiguredNode: e.noNode,
          );
          _noWorker.add(n);
          if (!n.leftToCi) _noWorkerWhy.add(e.why);
          if (e.stalled) {
            _stalled.add(n);
            log.say(
              '  NO WORKER AVAILABLE: ${u.unit.path} needs ${u.unit.label}: '
              'no worker was free to run it (${e.why})',
            );
          } else {
            log.say('  NO WORKER CAN RUN: ${n.line} (${e.why})');
            if (e.noNode) {
              if (_onLinuxInstead(u.unit) case final _Unit i) instead.add(i);
            }
          }
        case _Purpose.retry:
          final _Held? held = _heldByRetry.remove(id);
          if (held != null && !_results.contains(held.result)) {
            // Nowhere else to go: the failed run is its result.
            _results.add(held.result);
          }
          log.say('  ${u.unit.path}: no other node for its retry (${e.why})');
        case _Purpose.rerun:
          _noRerunNode(u.red!, e.why);
      }
    }
    if (instead.isNotEmpty) {
      log.say(
        'running ${instead.length} of them on Linux for the tests that need '
        'no other platform',
      );
      _handle.more(<SchedUnit>[for (final _Unit i in instead) i.sched]);
    }
    _advance();
  }

  /// After every change: asks for the classification re-runs once all
  /// first results are in, and ends the job once those are in too.
  void _advance() {
    if (_over) return;
    if (_pending.any((int id) => _units[id]!.purpose != _Purpose.rerun)) return;
    if (_reds == null && _localTasks.isNotEmpty) return;
    _askReruns();
    if (_pending.isNotEmpty || _localTasks.isNotEmpty) return;
    unawaited(_finish());
  }

  /// Suites a batch was ended at its time limit for ([TimedOutBatch.hung]).
  final Set<String> _hung = <String>{};

  List<_Red> _firstReds() {
    final List<_Red> reds = <_Red>[
      for (final DistBatchResult r in _results)
        for (final String path in failedSuitesOf(r))
          if (_unitOf(r, path) case final DistUnit u)
            _Red(u, DistSuiteRun.of(r, path, platform: _platformOf(r.worker))),
    ];
    // Red in two first runs (it runs on two platforms): each speaks against
    // the other.
    for (final _Red red in reds) {
      red.others.addAll(<DistSuiteRun>[
        for (final _Red o in reds)
          if (!identical(o, red) && o.run.suite == red.run.suite) o.run,
        ...?_broken[red.run.suite],
      ]);
    }
    // Ten minutes a run, and it hangs on the next machine as well. A gate asks
    // all the same: it must not blame the change for the machine.
    if (!spec.priority.judgesEverySuite) {
      for (final _Red red in reds) {
        if (!_hung.contains(red.run.suite)) continue;
        const String why = 'it hung; run it alone once it is fixed';
        red
          ..closed = true
          ..gaveUp = why;
        _notRerun.add((path: red.run.suite, redOn: red.run.node, why: why));
      }
    }
    if (reds.length > kDistMaxReruns) {
      final String why =
          '${reds.length} red suites (re-runs only up to $kDistMaxReruns)';
      for (final _Red red in reds) {
        red
          ..closed = true
          ..gaveUp = why;
        _notRerun.add((path: red.run.suite, redOn: red.run.node, why: why));
      }
    }
    return reds;
  }

  /// One more run of every red suite not settled yet, away from the machine it
  /// was red on: until it is red again, or green as often as it takes for the
  /// red to be that machine's own (dist_node_fault.dart), or nobody can say.
  /// One at a time per suite, so that each is a batch of its own, and a real
  /// red costs one.
  void _askReruns() {
    final List<_Red> open = <_Red>[
      for (final _Red red in _reds ??= _firstReds())
        if (!red.out && !red.closed && (red.others.isEmpty || red.verdict.open))
          red,
    ];
    if (open.isEmpty) return;
    final List<_Unit> asked = <_Unit>[
      for (final _Red red in open)
        _add(
          _pinRerun(red)
              ? DistUnit(
                  path: red.unit.path,
                  weightMs: red.unit.weightMs,
                  platform: red.run.platform,
                  capabilities: red.unit.capabilities,
                  memHeavy: red.unit.memHeavy,
                  guessed: red.unit.guessed,
                )
              : red.unit,
          _Purpose.rerun,
          red: red,
        ),
    ];
    log.say(
      're-running ${asked.length} red suite(s) on another machine: is the red '
      'the code\'s or the machine\'s',
    );
    // A unit has one node to avoid per message: the others go ahead of it, so
    // that they are known before it can be placed.
    for (final _Unit u in asked) {
      final _Red red = u.red!..out = true;
      red.spared = red.sameAgain
          ? <String>{}
          : <String>{for (final DistSuiteRun g in red.verdict.greens) g.node};
      for (final String node in red.spared) {
        _handle.more(const <SchedUnit>[], avoid: <int, String>{u.id: node});
      }
    }
    _handle.more(
      <SchedUnit>[for (final _Unit u in asked) u.sched],
      avoid: <int, String>{for (final _Unit u in asked) u.id: u.red!.run.node},
    );
  }

  /// Whether [red]'s next run has to be on its own platform, where alone a
  /// green counts. Not the first of a suite red here: the one other machine of
  /// this platform may be off, and a real red need not wait for it to be found
  /// red anywhere.
  bool _pinRerun(_Red red) =>
      red.run.platform != null &&
      !red.noTwin &&
      (red.others.isNotEmpty ||
          (red.run.node != kSchedLocalNode &&
              red.run.platform == distHostPlatform()));

  DistRerunOutcome _rerunSaid(_Red red, DistBatchResult r) {
    red.out = false;
    if (r.infraError != null) {
      if (!red.verdict.open) return DistRerunOutcome.redOnBoth;
      _wasted(red, 'the re-run on ${r.worker} came to nothing');
      return DistRerunOutcome.rerunInfra;
    }
    final DistSuiteRun run = DistSuiteRun.of(
      r,
      red.run.suite,
      platform: _platformOf(r.worker),
    );
    final int before = red.verdict.greens.length;
    red.others.add(run);
    // An integration test is minutes per run, and no merge waits on one.
    if (spec.itest) red.closed = true;
    if (!run.ok) return DistRerunOutcome.redOnBoth;
    final DistNodeVerdict now = red.verdict;
    if (now.open && now.greens.length == before) {
      if (run.platform == red.run.platform) {
        _wasted(red, 'the failing test did not run on ${r.worker}');
      } else if (red.noTwin) {
        red.closed = true;
      }
    }
    return DistRerunOutcome.onlyOriginal;
  }

  void _wasted(_Red red, String why) {
    if (++red.wasted < _kMaxWasted) return;
    red
      ..closed = true
      ..gaveUp = why;
  }

  /// The scheduler has no node for [red]'s re-run: one it was green on again,
  /// or, for the report, one of any platform; else it stays red.
  void _noRerunNode(_Red red, String why) {
    red.out = false;
    if (red.spared.isNotEmpty) {
      red.sameAgain = true;
      return;
    }
    if (!red.noTwin && red.run.platform != null && red.others.isEmpty) {
      red
        ..noTwin = true
        ..gaveUp = 'no other ${red.run.platform!.name} machine may run it';
      return;
    }
    red
      ..closed = true
      ..gaveUp ??= 'no other machine may run it ($why)';
    if (red.others.isEmpty) {
      _notRerun.add((
        path: red.run.suite,
        redOn: red.run.node,
        why: 'no other machine may run it ($why)',
      ));
    }
  }

  /// What every red suite came to, for the report; the ones that were their
  /// machine's own go into the ledger.
  ({List<DistRedVerdict> verdicts, List<String> repeated}) _judgeReds() {
    final List<_Red> reds = _reds ?? const <_Red>[];
    final List<DistNodeFault> found = <DistNodeFault>[
      for (final _Red red in reds)
        if (red.verdict case final DistNodeVerdict v when v.nodeOnly)
          DistNodeFault(
            atUs: DateTime.now().microsecondsSinceEpoch,
            commit: source?.snapshot.commit ?? '',
            suite: distFaultSuite(spec.package, red.run.suite),
            node: red.run.node,
            kind: red.run.kind!.name,
            error: red.run.error,
            greenOn: <String>[for (final DistSuiteRun g in v.greens) g.node],
            spawns: plan.spawning.contains(red.run.suite),
          ),
    ];
    final File? ledger = faults;
    List<String> repeated = const <String>[];
    if (ledger != null && found.isNotEmpty) {
      try {
        appendNodeFaults(ledger, found);
      } on FileSystemException catch (e) {
        log.say('could not write ${ledger.path}: $e');
      }
      final Set<String> mine = <String>{
        for (final DistNodeFault f in found) f.suite,
      };
      repeated = distRepeatedFaults(<DistNodeFault>[
        for (final DistNodeFault f in readNodeFaults(
          ledger,
          sinceUs: DateTime.now()
              .subtract(kDistFaultRepeatWindow)
              .microsecondsSinceEpoch,
        ))
          if (mine.contains(f.suite)) f,
      ]);
    }
    return (
      verdicts: <DistRedVerdict>[
        for (final _Red red in reds)
          if (red.verdict case final DistNodeVerdict v)
            (
              path: red.run.suite,
              redOn: red.run.node,
              nodeOnly: v.nodeOnly,
              why:
                  '${v.why}'
                  '${v.nodeOnly || !v.open || red.gaveUp == null ? '' : '; ${red.gaveUp}'}',
              error: red.run.error,
            ),
      ],
      repeated: repeated,
    );
  }

  /// The placement of [path] that batch [r] ran.
  DistUnit? _unitOf(DistBatchResult r, String path) {
    for (final _Unit u in _units.values) {
      if (u.purpose != _Purpose.rerun && u.unit.path == path) {
        if (r.files.contains(path)) return u.unit;
      }
    }
    return null;
  }

  /// Remote tasks that never reported back (the daemon moved their units):
  /// journaled as lost.
  void _journalLost() {
    for (final MapEntry<String, _RemoteTask> e in _remote.entries) {
      log.batch(
        batch: e.value.batch,
        task: e.key,
        node: e.value.node,
        purpose: _purposeOf(e.value.units),
        paths: <String>[
          for (final int id in e.value.units)
            if (_units.containsKey(id)) _path(id),
        ],
        start: e.value.start,
        end: DateTime.now(),
        exitCode: null,
        outcome: 'lost',
      );
    }
    _remote.clear();
  }

  Future<void> _ended(Exception reason, {String? explanation}) async {
    if (_over) return;
    _over = true;
    final ({int code, String text}) end = _endedOf(reason);
    await _stopLocal();
    _journalLost();
    log.say(
      end.code == kSchedTimedOutExit
          ? 'DIST TEST VERDICT: FAILED - ${end.text}'
          : 'DIST TEST VERDICT: NOT RUN - ${explanation ?? end.text}',
    );
    _end.complete(end.code);
  }

  Future<void> _stopLocal() async {
    // Every task the job holds, whatever its phase: one still preparing or
    // waiting for the worktree lock never starts.
    for (final SchedLocalTask t in _localTasks.values.toList()) {
      await t.cancel();
    }
    await Future.wait(<Future<void>>[
      for (final Future<void> f in _localFlows.toList()) f,
    ]);
  }

  Future<void> _finish() async {
    if (_over) return;
    _over = true;
    await _stopLocal();
    _handle.cancel();
    _journalLost();
    _wall.stop();
    for (final int id in _pending) {
      final _Unit u = _units[id]!;
      if (u.purpose == _Purpose.rerun) {
        _notRerun.add((
          path: u.unit.path,
          redOn: u.red!.run.node,
          why: 'the job ended before the re-run came back',
        ));
      } else {
        final _Held? held = _heldByRetry.remove(id);
        if (held != null && !_results.contains(held.result)) {
          _results.add(held.result);
        }
      }
    }
    final Directory out = log.dir;
    final DistRunVerdict verdict = DistRunVerdict(
      results: _results,
      recovered: _recovered,
      filtered: filtered,
      requested: <String>[
        for (final _Unit u in _units.values)
          if (u.purpose == _Purpose.first &&
              !_insteadNowhere.contains(u.id) &&
              !_noWorker.any(
                (DistNoWorker n) => n.leftToCi && n.unit == u.unit,
              ))
            u.unit.path,
        ...remembered.keys,
      ],
      noWorker: _noWorker,
      remembered: remembered,
    );
    memory?.complete = true;
    _writeTimings(out, _results, plan.weights.keys.toSet());
    if (spec.coverage) {
      _writeCoverage(
        _coverage,
        package: spec.package,
        to: File(
          spec.coverageOut ??
              '${spec.repoRoot}/${spec.package}/coverage/lcov.info',
        ),
      );
    }
    final ({List<DistRedVerdict> verdicts, List<String> repeated}) judged =
        _judgeReds();
    final String summary =
        renderDistSummary(
          verdict: verdict,
          estimatedMsByBatch: _weightByBatch,
          wall: _wall.elapsed,
          snapshot: source?.snapshot.commit ?? 'working tree (this machine)',
        ) +
        renderDistFollowUp(
          reruns: _reruns,
          notRerun: _notRerun,
          verdicts: judged.verdicts,
          repeated: judged.repeated,
          skips: <DistPlatformSkip>[
            for (final DistBatchResult r in _results) ...platformSkipsOf(r),
          ],
        );
    File('${out.path}/summary.md').writeAsStringSync(summary);
    log.say(summary);
    for (final DistBatchResult r in verdict.failedBatches) {
      if (r.infraError != null) continue;
      log.err(
        renderFlutterTestFailureSummary(
          r.summary,
          logPath: '${out.path}/batch-${r.batchId}.${r.worker}.jsonl',
          stderrLogPath:
              '${out.path}/batch-${r.batchId}.${r.worker}.stderr.log',
        ),
      );
    }
    final String? failure = verdict.failure;
    final bool machineOnly =
        verdict.notRun.isEmpty &&
        judged.verdicts.isNotEmpty &&
        judged.verdicts.every((DistRedVerdict v) => v.nodeOnly) &&
        verdict.failedBatches.every(
          (DistBatchResult r) => r.infraError == null,
        );
    final int code = schedTestExitCode(verdict, stalled: _stalled);
    log.say(
      code == kSchedUnplaceableExit || code == kSchedHopelessExit
          ? 'DIST TEST VERDICT: NOT RUN - '
                '${code == kSchedHopelessExit ? 'no node was available for' : 'no node can run'} '
                '${verdict.notRun.length} of ${verdict.requested.length} '
                'suite(s)'
                '${verdict.suitesRan == 0 ? '' : ' (the other ${verdict.suitesRan} passed)'}: '
                '${_noWorkerWhy.toSet().take(3).join('; ')}'
                '${_noWorkerWhy.toSet().length > 3 ? '; ...' : ''}'
          : failure == null
          ? 'DIST TEST VERDICT: PASSED - ${verdict.suitesRan} of '
                '${verdict.requested.length} suites, '
                '${verdict.testsCompleted} tests ran on '
                '${<String>{for (final DistBatchResult r in _results) r.worker, for (final RecoveredSuites p in _recovered) p.worker}.length} '
                'worker(s) in ${_wall.elapsed.inSeconds}s'
                '${verdict.rememberedNote}'
                '${verdict.leftToCi.isEmpty ? '' : '; ${verdict.leftToCi.length} suite(s) not run here, no worker can run them (left to CI): '
                          '${verdict.leftToCi.take(5).map((DistNoWorker n) => '${n.unit.path} needs ${n.unit.label}').join(', ')}'}'
          : 'DIST TEST VERDICT: FAILED - $failure '
                '(tests completed: ${verdict.testsCompleted}'
                '${verdict.rememberedNote})'
                '${machineOnly ? '; every red is its machine\'s own, see "Red suites re-run on another machine"' : ''}',
    );
    _end.complete(code);
  }

  /// Merges the batches' lcov into [to] (only `lib/` records of [package]).
  void _writeCoverage(
    List<String> lcov, {
    required String package,
    required File to,
  }) {
    final DistCoverage merged = <String, Map<int, int>>{};
    int dropped = 0;
    for (final String text in lcov) {
      dropped += mergeLcov(merged, text, package: package);
    }
    to.parent.createSync(recursive: true);
    to.writeAsStringSync(renderLcov(merged));
    log.say(
      'DIST COVERAGE: ${to.absolute.path} (${merged.length} files from '
      '${lcov.length} test processes'
      '${dropped == 0 ? '' : '; $dropped records outside $package/lib dropped'})',
    );
  }
}

void _writeTimings(
  Directory out,
  List<DistBatchResult> results,
  Set<String> known,
) {
  final Map<String, Map<String, int>> byWorker = <String, Map<String, int>>{};
  for (final DistBatchResult r in results) {
    final Map<String, int> durations = suiteDurationsFromEvents(
      r.lines.where((String l) => l.startsWith('{')).map(_decodeEvent).nonNulls,
      known,
    );
    byWorker.putIfAbsent(r.worker, () => <String, int>{}).addAll(<String, int>{
      for (final MapEntry<String, int> e in durations.entries)
        e.key: roundSuiteTiming(e.value),
    });
  }
  for (final MapEntry<String, Map<String, int>> e in byWorker.entries) {
    writeSuiteTimings(File('${out.path}/timings.${e.key}.json'), e.value);
  }
}

Map<String, Object?>? _decodeEvent(String line) {
  try {
    final Object? v = jsonDecode(line);
    return v is Map<String, Object?> ? v : null;
  } on FormatException {
    return null;
  }
}

// -------------------------------------------------------------- single jobs

String _tagOf(SchedSingleJobSpec spec) => switch (spec.kind) {
  SchedJobKind.analyze => 'ANALYZE',
  SchedJobKind.build => 'BUILD',
  SchedJobKind.native => 'NATIVE',
  SchedJobKind.guest => 'GUEST',
  _ => 'RUN',
};

/// Runs an analyze / compile check / other heavy command through the
/// scheduler; returns its exit code. Placed on this machine, [runHere] runs
/// the entry's own command (with its junctions, i18n generation ...) and
/// its code is the result; it gets the task's [SchedLocalTask], which a stop
/// (the scheduler taking the task back, the job's end, its maxRun) reaches
/// in any phase -- [runHere] checks it between its own steps and names what
/// stops its process ([SchedLocalTask.running]). Placed elsewhere, the node's output is printed as it
/// comes, then `DIST ANALYZE: ran on <node> in Ns -> exit N` /
/// `DIST BUILD: <command> ran on <node> in Ns -> exit N`. A compile check
/// red elsewhere is built here once more (that machine's toolchain may be
/// the cause), and this machine's result counts.
Future<int> runSchedSingleJob(
  SchedClient client,
  SchedSingleJobSpec spec, {
  required Future<int> Function(SchedRunLocal grant, SchedLocalTask task)
  runHere,
  void Function(String line)? out,
  void Function(String line)? err,
  SchedSourceMaker source = schedJobSource,
  DistPlatform? hostPlatform,
}) async {
  final String runId = schedRunId();
  final Directory dir = Directory(
    spec.outputDir ?? '${spec.repoRoot}/.codex-test/dist/$runId',
  )..createSync(recursive: true);
  final _RunLog log = _RunLog(
    dir,
    out ?? stdout.writeln,
    err ?? stderr.writeln,
  );
  final String tag = _tagOf(spec);
  try {
    final SchedWork? work = spec.work;
    final SchedJobSource? src = spec.remoteAllowed && work != null
        ? await source(spec.repoRoot, log.say)
        : null;
    if (!spec.localAllowed && src == null) {
      log.say(
        'DIST $tag: NOT RUN - no node can run it: this machine is left out '
        'and no other machine may run it',
      );
      return kSchedUnplaceableExit;
    }
    final DistBuild? build = work is SchedBuildWork ? work.build : null;
    final _SingleOutcome first = await _singleRound(
      client,
      spec,
      log,
      tag: tag,
      build: build,
      source: src,
      localAllowed: spec.localAllowed,
      runHere: runHere,
    );
    if (build != null &&
        first.node != null &&
        first.node != kSchedLocalNode &&
        first.code != 0 &&
        !first.ended) {
      final String? why = schedLocalRecheckBar(
        spec,
        build,
        host: hostPlatform ?? distHostPlatform(),
      );
      if (why != null) {
        // Nothing here can say otherwise: that machine's red is the result.
        log.say(
          'the compile check was red on ${first.node}; not built again '
          'here ($why), so that result stands',
        );
        return first.code;
      }
      log.say(
        'the compile check was red on ${first.node}; building here once more '
        '(that machine\'s toolchain may be the cause)',
      );
      final _SingleOutcome again = await _singleRound(
        client,
        spec,
        log,
        tag: tag,
        build: build,
        source: null,
        localAllowed: true,
        runHere: runHere,
      );
      return again.code;
    }
    if (work is SchedGuestWork &&
        first.node != null &&
        first.node != kSchedLocalNode &&
        !first.ended) {
      final bool none =
          first.code == 0 &&
          (work.runsTests || work.verb.endsWith('-analyze')) &&
          (first.tests ?? 0) <= 0;
      if (first.code == 0 && !none) {
        log.say(
          'green on Linux (${first.node}): nothing about code for Windows only, '
          'and no stand-in for a gate that asks for Windows',
        );
        return first.code;
      }
      if (!spec.localAllowed) return first.code == 0 ? 1 : first.code;
      log.say(
        '${none ? (work.runsTests ? 'no test ran' : 'no analyzer summary') : 'red'} on ${first.node} (Linux); running it '
        'here once more, and this machine\'s result counts',
      );
      return (await _singleRound(
        client,
        spec,
        log,
        tag: tag,
        build: null,
        source: null,
        localAllowed: true,
        runHere: runHere,
      )).code;
    }
    return first.code;
  } finally {
    log.close();
  }
}

/// Why a compile check red on another machine is not built here once more,
/// or null when it is: only this machine, allowed for the run (not
/// `--no-local`, in `--workers`), and able to build the target ([host]
/// among the build's platforms -- a macOS build is not made on Windows)
/// may overrule that machine's red. Otherwise the remote red is the
/// verdict: asking this machine anyway could only end unplaceable and
/// turn a real red into "not run".
String? schedLocalRecheckBar(
  SchedSingleJobSpec spec,
  DistBuild build, {
  required DistPlatform host,
}) {
  if (!spec.localAllowed) return 'this machine is left out (--no-local)';
  final Set<String>? nodes = spec.nodes;
  if (nodes != null && !nodes.contains(kSchedLocalNode)) {
    return 'this machine is not in --workers';
  }
  if (!build.runsOn(host)) {
    return 'this ${host.name} machine cannot build ${build.label}';
  }
  return null;
}

/// The tests a line of cargo's says were run: `test result: ok. 3 passed; 1
/// failed; ...`, once per test binary. 0 for any other line.
int cargoTestsRan(String line) {
  final RegExpMatch? m = RegExp(
    r'^test result: \w+\. (\d+) passed; (\d+) failed;',
  ).firstMatch(line.trimLeft());
  return m == null ? 0 : int.parse(m[1]!) + int.parse(m[2]!);
}

/// Evidence belongs to one operation and one attempt. An unrelated Cargo
/// summary or a successful process with no tests is not a Dart/Node verdict.
int guestEvidence(String verb, String line) {
  if (kHeavyProjectTestOps.contains(verb)) {
    final RegExpMatch? m = RegExp(
      r'^::fushi-guest tests:: ([a-z]+-test) ([1-9][0-9]{0,8})$',
    ).firstMatch(line.trimRight());
    return m != null && m[1] == verb ? int.parse(m[2]!) : 0;
  }
  final String text = line
      .replaceAll(RegExp(r'\x1b\[[0-9;]*[a-zA-Z]'), '')
      .trim();
  switch (verb) {
    case 'dart-test' || 'flutter-test':
      final RegExpMatch? m = RegExp(
        r'(?:^|\s)\+(\d+)(?: ~\d+)?: All tests passed!$',
      ).firstMatch(text);
      return m == null ? 0 : int.parse(m[1]!);
    case 'dart-analyze':
      return text == 'No issues found!' ? 1 : 0;
    case 'flutter-analyze':
      return RegExp(
            r'^No issues found!(?:\s+\(ran in [\d.]+s\))?$',
          ).hasMatch(text)
          ? 1
          : 0;
    case 'python-unittest':
      // unittest includes skipped cases in "Ran N tests" and prints their
      // number separately. An entirely skipped suite has no evidence.
      final RegExpMatch? ran = RegExp(
        r'^Ran (\d+) tests? in [\d.]+s$',
      ).firstMatch(text);
      if (ran != null) return int.tryParse(ran[1]!) ?? 0;
      final RegExpMatch? skipped = RegExp(
        r'^OK \(skipped=(\d+)(?:, .*)?\)$',
      ).firstMatch(text);
      return skipped == null ? 0 : -(int.tryParse(skipped[1]!) ?? 0);
    case 'npm-verify' || 'npm-test' || 'node-test':
      final RegExpMatch? m = RegExp(
        r'^(?:#|ℹ)\s+pass\s+(\d+)$',
      ).firstMatch(text);
      return m == null ? 0 : int.parse(m[1]!);
    default:
      return cargoTestsRan(text);
  }
}

class _SingleOutcome {
  const _SingleOutcome(this.code, {this.node, this.ended = false, this.tests});

  /// Number of tests or analyzer summaries seen on the remote attempt.
  final int? tests;
  final int code;

  /// Where it ran; null when it did not.
  final String? node;

  /// The daemon ended the job (hopeless, superseded, timed out).
  final bool ended;
}

Future<_SingleOutcome> _singleRound(
  SchedClient client,
  SchedSingleJobSpec spec,
  _RunLog log, {
  required String tag,
  required DistBuild? build,
  required SchedJobSource? source,
  required bool localAllowed,
  required Future<int> Function(SchedRunLocal grant, SchedLocalTask task)
  runHere,
}) async {
  // A job without remote work never leaves this machine (no snapshot); the
  // request still names some work, which no node reads.
  final SchedWork work =
      spec.work ??
      const SchedAnalyzeWork(options: <String>[], paths: <String>[]);
  final SchedJobHandle handle = submitSessionJob(
    client,
    SchedJobRequest(
      kind: spec.kind,
      label: spec.label,
      cwd: spec.cwd,
      worktreeRoot: spec.repoRoot,
      units: <SchedUnit>[
        SchedUnit(
          id: 0,
          path: spec.label,
          weightMs: spec.weightMs,
          capabilities: schedWorkNeeds(work),
          platforms: work is SchedNativeWork || work is SchedGuestWork
              ? <DistPlatform>{DistPlatform.linux, distHostPlatform()}
              : build == null || DistPlatform.values.every(build.runsOn)
              ? null
              : <DistPlatform>{
                  for (final DistPlatform p in DistPlatform.values)
                    if (build.runsOn(p)) p,
                },
        ),
      ],
      work: work,
      localBookMb: spec.localBookMb,
      localBookMeasured: spec.localBookMeasured,
      localCapMb: spec.localCapMb,
      localAllowed: localAllowed,
      snapshot: source?.snapshot,
      flutterVersion: source?.flutterVersion,
      prepareKey: source?.prepareKey,
      nodes: spec.nodes,
      light: spec.light,
      worktreeExclusive: schedJobWritesWorktree(spec.kind),
      runKey: spec.runKey,
      waitMax: spec.waitMax,
      maxRun: spec.maxRun,
      priority: spec.priority,
      urgent: spec.urgent,
    ),
  );
  final Completer<_SingleOutcome> done = Completer<_SingleOutcome>();
  final String what = tag.toLowerCase();
  String? lastQueued;
  final Map<String, int> evidence = <String, int>{};
  final Map<String, ({String node, DateTime start, File file})> remote =
      <String, ({String node, DateTime start, File file})>{};
  // The local task from its grant until it is done (sched_local_task.dart).
  SchedLocalTask? localTask;
  Future<void>? localFlow;
  // A local run that could not start while a remote copy was out: the
  // job's result if that copy ends without one too (SchedRemoteLost) or
  // the daemon has nothing left for the job (SchedJobDone).
  _SingleOutcome? localNoVerdict;
  void finish(_SingleOutcome o) {
    if (!done.isCompleted) done.complete(o);
  }

  Future<void> runLocal(SchedRunLocal g, SchedLocalTask task) async {
    final DateTime start = DateTime.now();
    final Stopwatch sw = Stopwatch()..start();
    log.say('[local] $what: ${spec.label}');
    int code;
    String? infra;
    bool began = false;
    Future<int> inWorktree({Duration? waitMax}) => withHeavyWorktreeForRun(
      schedJobWritesWorktree(spec.kind),
      spec.repoRoot,
      spec.label,
      (Map<String, String> lockEnvironment) {
        if (task.cancelled) throw SchedLocalCancelled(task.phase);
        began = true;
        return runHere(
          SchedRunLocal(
            task: g.task,
            units: g.units,
            slot: g.slot,
            childEnvironment: <String, String>{
              ...g.childEnvironment,
              ...lockEnvironment,
            },
          ),
          task,
        );
      },
      waitMax: waitMax,
      // The lock wait ends as soon as the task is stopped.
      callerGone: () => task.cancelled,
      log: log.say,
    );
    try {
      task.enter(SchedLocalPhase.waitingLock);
      int? ended;
      try {
        ended = await inWorktree(waitMax: kHeavyWorktreeLockBrief);
      } on HeavyWaitTimeout {
        // Not of the lock: the command's own.
        if (began) rethrow;
        if (!task.cancelled && handle.giveBack(g.task)) {
          log.say(
            '[local] $what: this worktree is taken; its slot goes to others '
            'until it is free',
          );
          task.done();
          if (identical(localTask, task)) localTask = null;
          return;
        }
      }
      code = ended ?? await inWorktree();
    } on Object catch (e) {
      if (!task.cancelled) log.err('[local] $what could not run: $e');
      code = kHeavyRedExit;
      infra = 'could not run: $e';
    }
    sw.stop();
    final bool cancelled = task.cancelled;
    task.done();
    if (identical(localTask, task)) localTask = null;
    handle.localDone(
      g.task,
      exitCode: cancelled ? null : code,
      ran: sw.elapsed,
      infra: cancelled ? null : infra,
    );
    log.batch(
      batch: 1,
      task: g.task,
      node: kSchedLocalNode,
      purpose: what,
      paths: <String>[spec.label],
      start: start,
      end: DateTime.now(),
      exitCode: cancelled ? null : code,
      outcome: cancelled
          ? 'cancelled'
          : infra != null
          ? 'infra'
          : code == 0
          ? 'ok'
          : 'failed',
    );
    // A run that could not start is no verdict while a copy of the job
    // runs on another node: that copy's result stands (the daemon keeps
    // it going). With none, it ends the job red as before.
    if (!cancelled) {
      final _SingleOutcome mine = _SingleOutcome(code, node: kSchedLocalNode);
      if (infra == null || remote.isEmpty) {
        finish(mine);
      } else {
        localNoVerdict = mine;
      }
    }
  }

  final StreamSubscription<SchedJobEvent> sub = handle.events.listen(
    (SchedJobEvent e) {
      // A local task handed out after the end is not begun: it goes back.
      if (done.isCompleted) return;
      switch (e) {
        case SchedQueued():
          final String line = _queuedLine(e);
          if (line != lastQueued) log.say(line);
          lastQueued = line;
        case SchedRunLocal():
          // Registered now: a stop that comes while it prepares or waits
          // for the worktree lock reaches it.
          if (!handle.localBegan(e.task)) return;
          final SchedLocalTask task = SchedLocalTask(e.task);
          localTask = task;
          localFlow = runLocal(e, task);
        case SchedCancelLocal():
          final SchedLocalTask? task = localTask;
          if (task != null && task.id == e.task) {
            log.say('[local] stopped by the scheduler (${task.phase.name})');
            unawaited(task.cancel());
          }
        case SchedRemoteStarted():
          remote[e.task] = (
            node: e.node,
            start: DateTime.now(),
            file: File('${log.dir.path}/$what.${e.node}.log'),
          );
          evidence[e.task] = 0;
          final String? analyze = switch (work) {
            final SchedAnalyzeWork w => w.label,
            final SchedGuestWork w => w.label,
            _ => null,
          };
          log.say('[${e.node}] ${build?.label ?? analyze ?? 'analyze'}');
        case SchedRemoteLine():
          if (work is SchedGuestWork && remote.containsKey(e.task)) {
            evidence[e.task] =
                (evidence[e.task] ?? 0) + guestEvidence(work.verb, e.line);
          }
          remote[e.task]?.file.writeAsStringSync(
            '${e.line}\n',
            mode: FileMode.append,
          );
          log.say(e.line);
        case SchedNote():
          log.say(e.text);
        case SchedRemoteDone():
          final ({String node, DateTime start, File file})? t = remote.remove(
            e.task,
          );
          log.batch(
            batch: 1,
            task: e.task,
            node: e.node,
            purpose: what,
            paths: <String>[spec.label],
            start: t?.start ?? DateTime.now(),
            end: DateTime.now(),
            exitCode: e.exitCode,
            outcome: e.exitCode == 0 ? 'ok' : 'failed',
          );
          log.say(
            'DIST $tag: ${build?.label ?? ''}'
            '${build == null ? '' : ' '}ran on ${e.node} in '
            '${e.ran.inSeconds}s -> exit ${e.exitCode}',
          );
          finish(
            _SingleOutcome(
              e.exitCode,
              node: e.node,
              tests: evidence.remove(e.task),
            ),
          );
        case SchedRemoteLost():
          evidence.remove(e.task);
          final ({String node, DateTime start, File file})? t = remote.remove(
            e.task,
          );
          log.batch(
            batch: 1,
            task: e.task,
            node: e.node,
            purpose: what,
            paths: <String>[spec.label],
            start: t?.start ?? DateTime.now(),
            end: DateTime.now(),
            exitCode: null,
            outcome: 'infra',
          );
          log.say('[${e.node}] no result (${e.why})');
          final _SingleOutcome? mine = localNoVerdict;
          if (mine != null && remote.isEmpty) finish(mine);
        case SchedUnplaceable(stalled: true):
          log.say('DIST $tag: NOT RUN - no node was available: ${e.why}');
          finish(const _SingleOutcome(kSchedHopelessExit));
        case SchedUnplaceable():
          log.say('DIST $tag: NOT RUN - no node can run it: ${e.why}');
          finish(const _SingleOutcome(kSchedUnplaceableExit));
        case SchedJobDone():
          // Nothing more is coming for the job: a local run that could
          // not start while a copy was out is all there is.
          final _SingleOutcome? mine = localNoVerdict;
          if (mine != null) finish(mine);
        case SchedJobEnded():
          final ({int code, String text}) end = _endedOf(e.reason);
          unawaited(localTask?.cancel());
          log.say('DIST $tag: NOT RUN - ${end.text}');
          finish(_SingleOutcome(end.code, ended: true));
      }
    },
    onDone: () {
      if (done.isCompleted || localTask != null) return;
      final ({int code, String text}) end = _endedOf(kSchedJobStreamClosed);
      log.say('DIST $tag: NOT RUN - ${end.text}');
      finish(_SingleOutcome(end.code, ended: true));
    },
  );
  final _SingleOutcome outcome = await done.future;
  // A local task stopped by the end is waited for: nothing it started
  // outlives the job.
  await localFlow;
  handle.cancel();
  await sub.cancel();
  return outcome;
}

/// The platform of each other machine of the workers config at [path], by
/// name; none without a config that can be read.
Map<String, DistPlatform> distWorkerPlatforms(String? path) {
  if (path == null) return const <String, DistPlatform>{};
  try {
    return <String, DistPlatform>{
      for (final DistWorkerConfig w in readDistWorkers(
        File(path).readAsStringSync(),
      ))
        if (w.kind != DistWorkerKind.local) w.name: w.platform,
    };
  } on DistConfigError {
    return const <String, DistPlatform>{};
  } on FileSystemException {
    return const <String, DistPlatform>{};
  }
}
