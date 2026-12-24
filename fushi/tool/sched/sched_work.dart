// What a batch runs, wherever it runs: shared by the client (sched_client.dart,
// sched_dist_job.dart), the daemon (sched_daemon.dart) and the remote nodes
// (sched_remote.dart). Plain data with a JSON form (it crosses the
// client <-> daemon connection).

import '../test_flow/dist_plan.dart'
    show
        DistAnalyze,
        DistBuild,
        DistToolchain,
        distAnalyzeScope,
        kDistAppPackage;

/// The snapshot a job's remote batches run: dist_snapshot.dart
/// createDistSnapshot (HEAD + uncommitted changes, secrets as in HEAD),
/// pushed from [repoRoot]'s object store.
class SchedSnapshot {
  const SchedSnapshot({
    required this.repoRoot,
    required this.commit,
    required this.base,
    required this.tree,
  });

  final String repoRoot;
  final String commit;
  final String base;
  final String tree;

  Map<String, Object?> toJson() => <String, Object?>{
    'repoRoot': repoRoot,
    'commit': commit,
    'base': base,
    'tree': tree,
  };

  static SchedSnapshot fromJson(Map<String, Object?> j) => SchedSnapshot(
    repoRoot: j['repoRoot']! as String,
    commit: j['commit']! as String,
    base: j['base']! as String,
    tree: j['tree']! as String,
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

  /// Whether it is one whole top-level directory of the app: minutes of work
  /// and gigabytes, as a part of the merge gate's analyze is
  /// (test_flow/heavy_analyze_split.dart).
  bool get appPart =>
      dir == kDistAppPackage &&
      paths.length == 1 &&
      _appDirectory.hasMatch(paths.single);

  static final RegExp _appDirectory = RegExp('^$kDistAppPackage/[a-z0-9_]+\$');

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
