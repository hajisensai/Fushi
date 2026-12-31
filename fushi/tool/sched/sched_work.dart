// What a batch runs, wherever it runs: shared by the client (sched_client.dart,
// sched_dist_job.dart), the daemon (sched_daemon.dart) and the remote nodes
// (sched_remote.dart). Plain data with a JSON form (it crosses the
// client <-> daemon connection).

import '../test_flow/heavy_commands.dart'
    show HeavyGuestRepo, heavyGuestRepo, heavyGuestRunsTests, heavyGuestDisplay;
import '../test_flow/dist_plan.dart'
    show
        DistAnalyze,
        DistBuild,
        DistToolchain,
        distAnalyzeScope,
        kDistAppPackage,
        kDistCargo,
        kDistGuestToolchains,
        distTestFilterActive,
        isDistItestPath,
        isDistPackageDir,
        isSafeDistAnalyzeRepoPath,
        isSafeDistTestPath,
        kDistAnalyzeOptions,
        kDistAnalyzeTools,
        kDistMinBatchWall;
import 'sched_model.dart' show SchedJobKind, SchedNode, SchedUnit;

/// The snapshot a job's remote batches run: dist_snapshot.dart
/// createDistSnapshot (HEAD + uncommitted changes, secrets as in HEAD),
/// pushed from [repoRoot]'s object store.
class SchedSnapshot {
  const SchedSnapshot({
    required this.repoRoot,
    required this.commit,
    required this.base,
    required this.tree,
    this.guest = false,
  });

  /// Of another repository ([SchedGuestWork]): a slot gets its objects, and its
  /// checkout stays the one of this repository.
  final bool guest;

  final String repoRoot;
  final String commit;
  final String base;
  final String tree;

  Map<String, Object?> toJson() => <String, Object?>{
    'repoRoot': repoRoot,
    'commit': commit,
    'base': base,
    'tree': tree,
    if (guest) 'guest': true,
  };

  static SchedSnapshot fromJson(Map<String, Object?> j) => SchedSnapshot(
    repoRoot: j['repoRoot']! as String,
    commit: j['commit']! as String,
    base: j['base']! as String,
    tree: j['tree']! as String,
    guest: j['guest'] == true,
  );
}

/// What one batch of a job does with its units.
sealed class SchedWork {
  const SchedWork();

  Map<String, Object?> toJson();

  static SchedWork fromJson(Map<String, Object?> j) => switch (j['type']) {
    'test' => SchedTestWork(
      package: j['package']! as String,
      flutterArgs: (j['flutterArgs']! as List<Object?>).cast<String>(),
      concurrency: j['concurrency'] as int?,
      coverage: j['coverage'] == true,
      itest: j['itest'] == true,
      memScope: j['memScope'] as String?,
    ),
    'analyze' => SchedAnalyzeWork.fromJson(j),
    'native' => SchedNativeWork(
      crate: j['crate']! as String,
      suite: NativeSuite.values.byName(j['suite']! as String),
      options: (j['options']! as List<Object?>).cast<String>(),
    ),
    'guest' => SchedGuestWork(
      repo: j['repo']! as String,
      dir: j['dir']! as String,
      verb: j['verb']! as String,
      args: (j['args']! as List<Object?>).cast<String>(),
    ),
    'build' => SchedBuildWork(
      tool: j['tool']! as String,
      args: (j['args']! as List<Object?>).cast<String>(),
      toolchain: DistToolchain.values.byName(j['toolchain']! as String),
    ),
    _ => throw FormatException('unknown work ${j['type']}'),
  };
}

/// `flutter test` / `dart test` of the batch's units (suite paths relative
/// to [package]) with the JSON reporter, as worker_run.sh runs them.
class SchedTestWork extends SchedWork {
  const SchedTestWork({
    required this.package,
    this.flutterArgs = const <String>[],
    this.concurrency,
    this.coverage = false,
    this.itest = false,
    this.memScope,
  });

  /// Relative to the checkout root: `fushi` or `packages/<name>`
  /// (dist_plan isDistPackageDir).
  final String package;

  /// Passed through (name / tag filters ...), already checked by
  /// heavy_offload / worker_shim check_flutter_arg for remote batches.
  final List<String> flutterArgs;

  /// Explicit -j / --concurrency cap; null = the node's own.
  final int? concurrency;
  final bool coverage;
  final bool itest;

  /// The shape its batches' memory is measured and booked under
  /// (heavy_budget.dart testMemScope); null: the kind as a whole (a client
  /// before generation 23).
  final String? memScope;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'test',
    if (memScope != null) 'memScope': memScope,
    'package': package,
    'flutterArgs': flutterArgs,
    'concurrency': concurrency,
    'coverage': coverage,
    'itest': itest,
  };
}

/// Why no worker takes [units] of [work], or null: what goes on a worker's
/// command line or stdin is checked before it is sent (sched_remote_ssh.dart),
/// and before a request from a mailbox gets a machine at all
/// (sched_session_queue.dart), where a refusal would count against the machine.
String? schedWorkRefusal(SchedWork work, List<String> units) {
  switch (work) {
    case SchedTestWork():
      for (final String f in units) {
        if (!isSafeDistTestPath(f)) {
          return 'refusing to send unsafe test path "$f"';
        }
      }
      if (!isDistPackageDir(work.package)) {
        return 'refusing to send package "${work.package}"';
      }
      return (work.itest || units.any(isDistItestPath)) &&
              !units.every(isDistItestPath)
          ? 'integration tests run alone and never through the shim'
          : null;
    case SchedAnalyzeWork():
      for (final String o in work.options) {
        if (!kDistAnalyzeOptions.contains(o)) {
          return 'refusing to send analyze option "$o"';
        }
      }
      if (!kDistAnalyzeTools.contains(work.tool) ||
          !isDistPackageDir(work.dir)) {
        return 'refusing to send analyze "${work.tool}" in "${work.dir}"';
      }
      for (final String p in work.paths) {
        if (!isSafeDistAnalyzeRepoPath(p)) {
          return 'refusing to send unsafe analyze path "$p"';
        }
      }
      return null;
    // These say it themselves: DistBuild is only what distBuildOf made,
    // `request` throws.
    case SchedBuildWork() || SchedNativeWork() || SchedGuestWork():
      return null;
  }
}

/// The weight a batch of [units] times its node by, or null when its time says
/// nothing about how fast the node is next to others (dist_plan.dart
/// DistSpeed): what a node takes per weight compares only where the weights
/// are measurements of just what ran.
///
/// - A test batch: of the app's suites, whole (no `--name` or tag picks tests
///   out of them; `--exclude-tags` is what the measurements were taken with),
///   at the node's own concurrency, without coverage, and with at most a
///   quarter of its weight a guess. 2026-12-25: 16 small suites of a package,
///   weighed by their file sizes, ran in 5 s and counted their machine as 25;
///   no cloud machine was asked for with two whole suites waiting (BUG-6502).
/// - An integration batch: every one weighs the same and is timed apart from
///   the rest.
/// - Anything else is one unit of a typical length: never.
int? schedSpeedWeightMs(
  SchedJobKind kind,
  SchedWork? work,
  Iterable<SchedUnit> units,
) {
  if (!_timesNodes(kind, work)) return null;
  int all = 0;
  int guessed = 0;
  for (final SchedUnit u in units) {
    all += u.weightMs;
    if (u.guessed) guessed += u.weightMs;
  }
  if (all <= 0) return null;
  return kind == SchedJobKind.test && guessed * 4 > all ? null : all;
}

/// More than all but one in a hundred of the app's suites take
/// (suite_timings.json of 2026-12-30: 6547 of them, 1.4 s on average, 21.9 s
/// at the 99th percentile).
const int kSchedGuessMostMs = 22 * 1000;

/// The most a batch of [units] should weigh, each guess of it put at
/// [kSchedGuessMostMs] or more; [schedSpeedWeightMs] where that is known. A
/// batch that takes longer than this says that its node is slow; one that
/// does not says nothing. 2026-12-30: six suites, two of them new, estimated
/// at 3 s, had run for 8 minutes on an overloaded machine, which went on
/// counting as speed 1.0, because more than a quarter of the batch was a guess
/// (BUG-6921). Null as [schedSpeedWeightMs] for all other reasons.
int? schedSpeedMostWeightMs(
  SchedJobKind kind,
  SchedWork? work,
  List<SchedUnit> units,
) {
  if (schedSpeedWeightMs(kind, work, units) case final int ms) return ms;
  if (!_timesNodes(kind, work) || units.isEmpty) return null;
  return units.fold<int>(
    0,
    (int ms, SchedUnit u) =>
        ms +
        (u.guessed && u.weightMs < kSchedGuessMostMs
            ? kSchedGuessMostMs
            : u.weightMs),
  );
}

/// Whether what a batch of [work] runs is what its weights were taken from.
bool _timesNodes(SchedJobKind kind, SchedWork? work) => switch (kind) {
  SchedJobKind.itest => true,
  SchedJobKind.test =>
    work is SchedTestWork &&
        work.package == kDistAppPackage &&
        !work.coverage &&
        work.concurrency == null &&
        !_picksTests(work.flutterArgs),
  SchedJobKind.analyze ||
  SchedJobKind.build ||
  SchedJobKind.native ||
  SchedJobKind.guest ||
  SchedJobKind.other => false,
};

/// Whether [args] leave out tests by more than `--exclude-tags`.
bool _picksTests(List<String> args) {
  final List<String> rest = <String>[];
  for (int i = 0; i < args.length; i++) {
    if (args[i] == '--exclude-tags' || args[i] == '-x') {
      i++;
    } else if (!args[i].startsWith('--exclude-tags=')) {
      rest.add(args[i]);
    }
  }
  return distTestFilterActive(rest);
}

/// The least weight of a finished test batch that times its node: a shorter
/// one is mostly the runner's own start. A 1.6 s suite that took 67 s must
/// not make the next full batch look 42x slower -- on this machine no less
/// than on another.
final int kSchedSpeedLeastMs = kDistMinBatchWall.inMilliseconds;

/// What a test batch is at before its first test, starting its process and
/// compiling, where that was not measured ([SchedNode.loadMs]). 2026-12-30, on
/// a 4-core machine with other work going: 40 to 74 s in five of eight batches
/// of one to four suites.
const int kSchedLoadUsualMs = 60 * 1000;

/// How long this machine must have had nothing to run for what it was measured
/// at to count no more (sched_daemon.dart _restedHere): batches of a queue
/// follow each other within seconds.
const Duration kSchedRested = Duration(minutes: 1);

/// [schedSpeedWeightMs] of a finished batch, null also for a test batch under
/// [kSchedSpeedLeastMs].
int? schedSpeedSampleMs(
  SchedJobKind kind,
  SchedWork? work,
  Iterable<SchedUnit> units,
) {
  final int? ms = schedSpeedWeightMs(kind, work, units);
  if (ms == null) return null;
  return kind == SchedJobKind.test && ms < kSchedSpeedLeastMs ? null : ms;
}

/// An analyze job's one batch ([DistAnalyze]: the analyzer as typed, run
/// from its package directory over checkout-relative paths;
/// worker_analyze.sh).
class SchedAnalyzeWork extends SchedWork {
  const SchedAnalyzeWork({
    this.tool = 'flutter',
    this.dir = kDistAppPackage,
    required this.options,
    required this.paths,
  });

  SchedAnalyzeWork.of(DistAnalyze a)
    : tool = a.tool,
      dir = a.dir,
      options = a.options,
      paths = a.paths;

  factory SchedAnalyzeWork.fromJson(Map<String, Object?> j) => SchedAnalyzeWork(
    tool: j['tool']! as String,
    dir: j['dir']! as String,
    options: (j['options']! as List<Object?>).cast<String>(),
    paths: (j['paths']! as List<Object?>).cast<String>(),
  );

  /// `flutter` or `dart`.
  final String tool;

  /// `fushi` or `packages/<name>`, relative to the checkout root.
  final String dir;
  final List<String> options;

  /// Relative to the checkout root.
  final List<String> paths;

  DistAnalyze get analyze =>
      DistAnalyze(tool: tool, dir: dir, options: options, paths: paths);

  /// What its memory is measured and booked under (dist_plan.dart
  /// distAnalyzeScope).
  String get memScope => distAnalyzeScope(dir, paths);

  /// The command as it runs, and where (logs).
  String get label => '${analyze.command.join(' ')} (in $dir/)';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'analyze',
    'tool': tool,
    'dir': dir,
    'options': options,
    'paths': paths,
  };
}

/// A compile check (worker_build.sh): only the log and the exit code come
/// back.
class SchedBuildWork extends SchedWork {
  const SchedBuildWork({
    required this.tool,
    required this.args,
    required this.toolchain,
  });

  SchedBuildWork.of(DistBuild build)
    : tool = build.tool,
      args = build.args,
      toolchain = build.toolchain;

  /// `flutter` or `gradle` (DistBuild.tool).
  final String tool;
  final List<String> args;
  final DistToolchain toolchain;

  DistBuild get build =>
      DistBuild(tool: tool, args: args, toolchain: toolchain);

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'build',
    'tool': tool,
    'args': args,
    'toolchain': toolchain.name,
  };
}

/// How a whole native suite is run (worker_native.sh).
enum NativeSuite {
  /// `bash tool/rust_test.sh <crate>`: one process per share of the tests.
  shards,

  /// `cargo test` in the crate's directory.
  cargo,

  /// `bash native/fushidicts/tests/run_all.sh`: cmake and ctest.
  ctest,
}

/// What the options of a [SchedNativeWork] may be; worker_native.sh holds
/// them to the same. A test by name is not among them: that is an edit loop,
/// it stays where it is typed.
final RegExp kNativeWorkOption = RegExp(
  r'^(--release|--locked|--lib|--tests|--profile=(quick|release)'
  r'|--features=[a-z0-9_,]+)$',
);

/// A whole native test suite of this source, run on a Linux machine: only the
/// log and the exit code come back. Windows-only code (`cfg(windows)`, MSVC)
/// is not in its verdict; the native-*-gate.yml jobs build it.
class SchedNativeWork extends SchedWork {
  const SchedNativeWork({
    required this.crate,
    required this.suite,
    this.options = const <String>[],
  });

  /// A directory of native/.
  final String crate;
  final NativeSuite suite;
  final List<String> options;

  /// The arguments of worker_native.sh. Throws for what it would refuse.
  List<String> get request {
    if (!RegExp(r'^[a-z0-9_]+$').hasMatch(crate) ||
        !options.every(kNativeWorkOption.hasMatch)) {
      throw FormatException('no native suite: $crate ${options.join(' ')}');
    }
    return <String>[suite.name, crate, ...options];
  }

  String get label => switch (suite) {
    NativeSuite.shards => 'rust_test $crate ${options.join(' ')}'.trim(),
    NativeSuite.cargo => 'cargo test ${options.join(' ')} (native/$crate)',
    NativeSuite.ctest => 'ctest (native/$crate)',
  };

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'native',
    'crate': crate,
    'suite': suite.name,
    'options': options,
  };
}

/// A registered guest operation on Linux. Only the result comes back.
class SchedGuestWork extends SchedWork {
  const SchedGuestWork({
    required this.repo,
    required this.dir,
    required this.verb,
    required this.args,
  });

  /// [HeavyGuestRepo.id].
  final String repo;

  /// Where the guest command works, from the root; empty: the root.
  final String dir;

  /// One of the operations declared for this repository.
  final String verb;
  final List<String> args;

  bool get runsTests => heavyGuestRunsTests(verb, args);

  /// Unknown repositories must never be delegated.
  bool knownTo(int generation) {
    final HeavyGuestRepo? r = heavyGuestRepo(repo);
    return r != null && generation >= r.since && r.allows(dir, verb, args);
  }

  /// What its memory is measured and booked under.
  String get memScope => '$repo-$verb';

  /// The arguments of worker_guest.sh for [commit]. Throws for what it would
  /// refuse.
  List<String> request(String commit) {
    final HeavyGuestRepo? r = heavyGuestRepo(repo);
    if (r == null ||
        !RegExp(r'^[0-9a-f]{40}(?:[0-9a-f]{24})?$').hasMatch(commit) ||
        !r.allows(dir, verb, args)) {
      throw const FormatException('invalid guest request');
    }
    return <String>[
      repo,
      commit,
      if (dir.isEmpty) '.' else dir,
      if (r.prepare.isEmpty) '-' else r.prepare.join(','),
      verb,
      ...args,
    ];
  }

  String get label => heavyGuestRepo(repo)?.profile == null
      ? '${heavyGuestDisplay(verb)} ${args.join(' ')} ($repo${dir.isEmpty ? '' : '/$dir'})'
      : '${heavyGuestDisplay(verb)} ($repo)';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'guest',
    'repo': repo,
    'dir': dir,
    'verb': verb,
    'args': args,
  };
}

/// What this operation needs only to reproduce a guest command on Linux.
/// Derive it from the work even if a submitting client omitted its unit's
/// capabilities. The original command here uses the caller's own environment.
Set<String> schedGuestCloudTools(SchedWork? work) {
  if (work is! SchedGuestWork) return const <String>{};
  final String verb = work.verb;
  return kDistGuestToolchains[verb] ??
      kDistGuestToolchains[verb.split('-').first] ??
      const <String>{};
}

/// The capabilities a node needs for [work] (dist_plan.dart). Those of a guest
/// command are its reproduction's, and bind other machines only
/// (sched_policy.dart _unitNeedsBar).
Set<String> schedWorkNeeds(SchedWork? work) => switch (work) {
  // Not the node of a guest's prepare scripts: only a cloud machine runs
  // those (worker_guest.sh, no verdict without it), and this machine must
  // take the run without it.
  SchedGuestWork(:final verb)
      when verb.startsWith('dart-') || verb.startsWith('flutter-') =>
    const <String>{},
  SchedGuestWork(:final verb)
      when verb.startsWith('npm-') || verb == 'node-test' =>
    const <String>{'node'},
  SchedGuestWork(verb: 'python-unittest') => const <String>{'python3'},
  SchedGuestWork() when schedGuestCloudTools(work).isNotEmpty =>
    schedGuestCloudTools(work),
  SchedNativeWork() || SchedGuestWork() => const <String>{kDistCargo},
  _ => const <String>{},
};
