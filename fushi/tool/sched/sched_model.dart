// The scheduler's world as the placement policy sees it (sched_policy.dart).
//
// One resident scheduler (tool/sched.dart, sched_daemon.dart) is the only
// place that decides where heavy work runs: on this machine or on another
// one of the dist workers. Every entry (heavy.dart, dist_test.dart,
// pre_push_check.dart, flutter_test_failures.dart) is a client of it
// (sched_client.dart). Design: docs/specs/2026-11-30-compute-scheduler-redesign.md.
//
// Pure data: no IO, no clocks. The daemon builds a [SchedWorld] from its live
// state; the policy turns it into [SchedPlacement]s; `--replay` builds worlds
// from history and runs the same policy.

import '../test_flow/dist_plan.dart' show DistPlatform;
import '../test_flow/heavy_worktree_key.dart';

/// The name of this machine's node. Every other node is a dist worker slot
/// group named as in workers.local.json.
const String kSchedLocalNode = 'local';

/// A checkout as the scheduler keeps worktree-exclusive local runs apart:
/// made only from a path, through the one spelling of a checkout's identity
/// (heavy_worktree_key.dart heavyWorktreeKey: absolute, links resolved,
/// `/`, case-folded where the file system is). A raw path string does not
/// type-check where one is wanted, so two spellings of one checkout cannot
/// compare as two (2026-11-30: `D:\...` from heavy.dart and `D:/...` from
/// jobs did, and both wrote one build/). sched_protocol.dart makes it from
/// the wire field `worktreeRoot`; test/tools/sched_protocol_test.dart keeps
/// that the only maker in the daemon.
extension type const SchedWorktree._(String key) {
  SchedWorktree.of(String root) : this._(heavyWorktreeKey(root));
}

/// What a job is. [test] and [itest] split into units that run in batches on
/// any eligible node; the others are a single unit.
enum SchedJobKind { test, itest, analyze, build, other }

/// One machine. A remote node with `slots: 2` in workers.local.json is ONE
/// node with [slots] = 2, not two nodes.
class SchedNode {
  const SchedNode({
    required this.name,
    required this.platform,
    required this.capabilities,
    required this.slots,
    this.lightSlots = 0,
    this.memBudgetMb,
    this.speed = 1.0,
    this.healthy = true,
    this.unhealthyWhy,
    this.flutterVersion,
    this.cannotPrepare = const <String>{},
    this.warm = const <int, String>{},
    this.foreignBookedMb = 0,
    this.foreignSlots = 0,
    this.foreignLanes = const <int>{},
    this.busySlots = const <int>{},
  });

  final String name;
  bool get local => name == kSchedLocalNode;
  final DistPlatform platform;
  final Set<String> capabilities;

  /// Concurrent heavy tasks (tests, builds, other; analyze on remote nodes).
  final int slots;

  /// Extra lanes only analyze tasks use (this machine: kLightSlotCount); an
  /// analyze task prefers a light lane and falls back to a regular slot.
  final int lightSlots;

  /// Memory all running tasks together may book: defaultHeavyBudgetMb of
  /// the node's RAM (this machine: FUSHI_HEAVY_BUDGET_MB or its own RAM; a
  /// remote node: the RAM its probe reported, SchedProbe.memTotalMb). Null =
  /// RAM unknown (a shim older than `mem_total_mb`): slots only.
  /// 2026-12-02: remote nodes had no budget, so self-linux (16 GB, no swap,
  /// slots 2) ran a full analyze next to a test batch and the kernel's OOM
  /// killer took the analysis server (flutter analyze exit 247 = -9).
  final int? memBudgetMb;

  /// Wall ms per weight ms (DistSpeed.factor); lower is faster.
  final double speed;

  /// False: no new task goes here ([unhealthyWhy] says why: unreachable,
  /// paused, low disk, wrong Flutter, worker setup too old).
  final bool healthy;
  final String? unhealthyWhy;

  /// The Flutter version the node runs; a job pinned to another version
  /// (fushi/.fvmrc of its snapshot) does not go here. Null = unknown (not
  /// probed yet): treated as unhealthy for remote nodes.
  final String? flutterVersion;

  /// Prepare keys (pub key of a snapshot, see [SchedJob.prepareKey]) this
  /// node failed to prepare recently (e.g. pub get could not reach github):
  /// jobs with such a key do not go here until the daemon forgets it.
  final Set<String> cannotPrepare;

  /// Slot index -> snapshot commit already checked out and prepared there.
  final Map<int, String> warm;

  /// Only this machine, during the transition: memory and regular slots held
  /// by tools outside the scheduler (older checkouts' heavy.dart file locks,
  /// a retiring daemon). They count against [memBudgetMb] and [slots].
  final int foreignBookedMb;
  final int foreignSlots;

  /// Light lanes (kLightSlotBase + i) someone else holds (transition layer):
  /// taken for analyze like [foreignSlots] are for the rest.
  final Set<int> foreignLanes;

  /// Remote slots that answered busy (someone else's run holds the slot's
  /// lock) and are not asked again yet. Taken, and for a time nobody here
  /// knows: unlike this scheduler's own running tasks they have no expected
  /// end, so no decision may count on them freeing (hold-back, the earliest
  /// finish, speculation, the ETA). 2026-11-30: they were fed to the policy
  /// as running tasks ending when the backoff did, so a single-unit job kept
  /// holding back from a free local slot for a "soon free" remote slot that
  /// stayed busy, for six minutes.
  final Set<int> busySlots;
}

/// One unit of work: a test suite (path relative to the package), an itest
/// file, or the whole of a single-unit job (analyze / build / other: path is
/// a label).
class SchedUnit {
  const SchedUnit({
    required this.id,
    required this.path,
    required this.weightMs,
    this.platforms,
    this.capabilities = const <String>{},
  });

  /// Unique within its job.
  final int id;
  final String path;

  /// Estimated wall time on a speed-1.0 node (suite_timings.json weight, or
  /// the median of the kind for single-unit jobs).
  final int weightMs;

  /// Null: any platform.
  final Set<DistPlatform>? platforms;
  final Set<String> capabilities;

  /// Only some nodes can take it (dist_plan DistUnit.pinned): batched first.
  bool get pinned => platforms != null || capabilities.isNotEmpty;
}

/// What one analyze books on another machine running [platform]. The
/// client's booking ([SchedJob.memMb]) is this machine's: heavy_budget's
/// analyze booking (measured on the Windows desktop, p90 8 GB) or its
/// measured book of the runs here, neither of which says what the analysis
/// server takes under another OS. Per OS, from the scheduler's
/// journal (tasks.jsonl) of 2026-11-30..12-02, full `flutter analyze` of the
/// app:
///   * Windows (this desktop, peaks measured): p50 11.6 GB, p90 15.9 GB,
///     max 16.4 GB -- the 8 GB constant is long outgrown.
///   * Linux (self-linux, 16 GB, no swap): 36 of 64 runs were OOM-killed
///     (exit 247); the analysis server was seen at 9.7 GB RSS and still
///     growing when it was killed.
///   * macOS (self-mac, 16 GB with swap): no peak recorded; the app's
///     analyzer heap is the same Dart VM's as on Linux.
/// Remote nodes report no peaks yet and have no ceiling that stops a run
/// (this machine's Job object does), so each OS books the analyze ceiling
/// until its own peaks are measured: on a 16 GB node a full analyze runs
/// only when nothing else does.
int schedAnalyzeBookMbOn(DistPlatform platform) => switch (platform) {
  DistPlatform.windows => 16384,
  DistPlatform.linux => 16384,
  DistPlatform.macos => 16384,
};

/// What one batch of a [kind] job whose client booked [memMb] (for this
/// machine) books on a node: [memMb] on this machine and for every kind but
/// analyze (a test batch's booking follows its import closure and testers,
/// not the OS); an analyze on another machine books
/// [schedAnalyzeBookMbOn] of that machine's platform.
int schedBookMbOn(
  SchedJobKind kind,
  int memMb, {
  required bool local,
  required DistPlatform platform,
}) => local || kind != SchedJobKind.analyze
    ? memMb
    : schedAnalyzeBookMbOn(platform);

/// A job as the policy sees it.
class SchedJob {
  const SchedJob({
    required this.id,
    required this.session,
    required this.kind,
    required this.submittedUs,
    required this.pending,
    this.running = 0,
    this.runningSpeculative = 0,
    this.localAllowed = true,
    this.remoteAllowed = false,
    this.nodes,
    this.avoid = const <String, Set<int>>{},
    required this.memMb,
    this.light = false,
    this.worktreeExclusive,
    this.flutterVersion,
    this.prepareKey,
    this.blockedSinceUs,
    this.runningUnits = const <SchedUnit>[],
  });

  final String id;

  /// The client connection it belongs to (fairness is per job, not session).
  final String session;
  final SchedJobKind kind;
  final int submittedUs;

  /// Units not placed yet. Empty with [running] > 0: the job's tail.
  final List<SchedUnit> pending;

  /// Batches of this job running now (all nodes), and how many of those are
  /// speculative duplicates.
  final int running;
  final int runningSpeculative;

  final bool localAllowed;
  final bool remoteAllowed;

  /// Null: every node; else only these node names (dist_test --workers).
  final Set<String>? nodes;

  /// Node name -> unit ids that must not go to that node
  /// again (a rerun of a red suite on another machine; a unit that hit an
  /// infrastructure failure there).
  final Map<String, Set<int>> avoid;

  /// What one batch of this job books on this machine (heavy_budget
  /// testBookMb / measured book / heavyNeedFor().bookedMb); on any node it
  /// books [memMbOn] of it, counted against that node's
  /// [SchedNode.memBudgetMb].
  final int memMb;

  /// What one batch of this job books on [node] ([schedBookMbOn]).
  int memMbOn(SchedNode node) =>
      schedBookMbOn(kind, memMb, local: node.local, platform: node.platform);

  /// Analyze: may use a light lane.
  final bool light;

  /// Worktree root when its local runs write build/ (HeavyNeed
  /// .worktreeExclusive): no two such local tasks of one worktree overlap.
  final SchedWorktree? worktreeExclusive;

  /// fushi/.fvmrc of the job's snapshot; remote nodes must match.
  final String? flutterVersion;

  /// Hash of the snapshot's dependency inputs (worker_prepare pub.key);
  /// see [SchedNode.cannotPrepare].
  final String? prepareKey;

  /// Since when the job has waited, counted from the first round this
  /// machine's memory kept it out (schedBlockedSince; cleared when a batch
  /// of it starts); a job blocked longer than kSchedReserveAfter reserves
  /// its share (see the policy).
  final int? blockedSinceUs;

  /// The units of this job's running batches (handed out, not finished).
  /// The policy needs their platforms, capabilities and weights to place a
  /// speculative copy of a running batch; a running task with a unit id
  /// missing here is never copied.
  final List<SchedUnit> runningUnits;

  int get pendingMs =>
      pending.fold<int>(0, (int s, SchedUnit u) => s + u.weightMs);
}

/// A batch running now.
class SchedRunning {
  const SchedRunning({
    required this.task,
    required this.job,
    required this.node,
    required this.slot,
    required this.units,
    required this.memMb,
    required this.startedUs,
    required this.estMs,
    this.light = false,
    this.worktreeExclusive,
    this.duplicateOf,
  });

  final String task;
  final String job;
  final String node;

  /// Slot index on the node (light lanes: kLightSlotBase + i).
  final int slot;
  final List<int> units;
  final int memMb;
  final int startedUs;

  /// Expected wall time on that node (weights x node speed).
  final int estMs;
  final bool light;
  final SchedWorktree? worktreeExclusive;

  /// A speculative copy of that task (first to finish wins).
  final String? duplicateOf;
}

class SchedWorld {
  const SchedWorld({
    required this.nowUs,
    required this.nodes,
    required this.jobs,
    required this.running,
  });

  final int nowUs;
  final List<SchedNode> nodes;
  final List<SchedJob> jobs;
  final List<SchedRunning> running;
}

/// One decision: run [units] of [job] on [slot] of [node].
class SchedPlacement {
  const SchedPlacement({
    required this.job,
    required this.node,
    required this.slot,
    required this.units,
    required this.memMb,
    required this.estMs,
    this.light = false,
    this.duplicateOf,
  });

  final String job;
  final String node;
  final int slot;
  final List<int> units;
  final int memMb;
  final int estMs;
  final bool light;

  /// Set for a speculative copy of a running task.
  final String? duplicateOf;

  @override
  String toString() =>
      'SchedPlacement($job -> $node#$slot units=$units mem=$memMb est=$estMs'
      '${light ? ' light' : ''}${duplicateOf == null ? '' : ' dup=$duplicateOf'})';
}
