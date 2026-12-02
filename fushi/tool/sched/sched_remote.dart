// A remote node as the daemon drives it: one per worker in workers.local.json
// (a worker with `slots: 2` is one node with two slots).
//
// The daemon is the only caller, so a slot's checkout lock is taken once and
// KEPT across batches and jobs (no per-run lock, no worker-side queue, no
// yield): ready() pushes the job's snapshot only when the slot does not have
// it yet and re-prepares only when the slot is not warm with it. The lock is
// let go by release() when the daemon has had nothing for the node for a
// while (kSchedRemoteIdleRelease) or exits; which slots are locked is the
// node's own record (heldSlots), never a guess of the daemon's.
//
// Implementation: SshSchedRemote in sched_remote_ssh.dart, reusing the ssh
// plumbing of sched_worker_config.dart (ssh options, shim requests,
// trusted script delivery, push, worker_prepare / worker_run / worker_analyze
// / worker_build / worker_kill, exit-code decoding).

import '../test_flow/dist_plan.dart' show DistPlatform;
import '../test_flow/heavy_budget.dart' show HeavyBudgetShare;
import 'sched_work.dart';
import 'sched_worker_scripts.dart' show SchedWorkerScripts;
import 'sched_worker_config.dart' show DistMemShort;

/// Let a remote slot's checkout lock go after this long with nothing to run.
const Duration kSchedRemoteIdleRelease = Duration(minutes: 10);

/// How often the daemon probes every node's health while it has clients.
const Duration kSchedProbeEvery = Duration(seconds: 60);

/// What a probe found.
class SchedProbe {
  const SchedProbe({
    required this.reachable,
    this.flutterVersion,
    this.paused = false,
    this.freeDiskGb,
    this.minFreeDiskGb,
    this.memTotalMb,
    this.setupWhy,
    this.why,
    this.executables,
    this.scripts,
    this.prepareMissing,
    this.workerScriptsWhy,
    this.localWhy,
  });

  /// ssh answered.
  final bool reachable;
  final String? flutterVersion;

  /// The owner paused it (worker_shim pause).
  final bool paused;
  final int? freeDiskGb;
  final int? minFreeDiskGb;

  /// The node's RAM (`mem_total_mb`), from which its memory budget is
  /// derived (SchedNode.memBudgetMb); null when it did not say.
  final int? memTotalMb;

  /// Non-null: the worker's installed shim is too old for what the daemon
  /// needs (the owner must rerun worker_setup); the text says what.
  final String? setupWhy;

  /// Free text when not healthy (ssh error tail ...).
  final String? why;

  /// The host executables (dist_plan.dart kDistHostExecutables, by
  /// capability) the node found when the probe asked for them, null when
  /// not asked or when the node could not say (a shim / slot.sh older than
  /// the `exes` probe: it has none of them until its owner reruns
  /// worker_setup).
  final Set<String>? executables;

  /// What a shim worker said of its installed files (version, auto-update;
  /// sched_worker_scripts.dart); null for a trusted worker.
  final SchedWorkerScripts? scripts;

  /// What the worker's worker_prepare.sh needs that the machine lacks
  /// (`prepare_missing`: `python`), null when nothing or not reported. Every
  /// job is prepared first, so such a node takes no work (2026-12-02:
  /// wight-win, without python, failed every prepare at "vendored
  /// binaries" and was handed one after another).
  final String? prepareMissing;

  /// Non-null: a trusted worker the daemon cannot give develop's worker
  /// scripts yet (it has not read them); says why.
  final String? workerScriptsWhy;

  /// Non-null: this machine could not start the node's local end (ssh, git
  /// push) -- the probe never reached the node, which says nothing about
  /// it: no perl here ([schedNoStepsLine]), no ssh here.
  final String? localWhy;

  /// The reason this node takes no work, or null when it may.
  String? get unhealthyWhy {
    final String? local = localWhy;
    if (local != null) return 'not reached from here: $local';
    if (!reachable) return 'unreachable${why == null ? '' : ': $why'}';
    if (setupWhy != null) return 'needs worker_setup: $setupWhy';
    if (paused) return 'paused by its owner';
    final int? free = freeDiskGb;
    final int? min = minFreeDiskGb;
    if (free != null && min != null && free < min) {
      return 'only $free GB free disk (needs $min)';
    }
    if (flutterVersion == null) return 'Flutter version unknown';
    final String? missing = prepareMissing;
    if (missing != null) {
      return 'missing $missing, which its worker_prepare.sh needs';
    }
    if (workerScriptsWhy != null) return workerScriptsWhy;
    return null;
  }
}

/// The line the scheduler's log and status give when this machine cannot
/// start step processes at all ([why]: test_flow/step_processes.dart
/// stepProcessesUnavailable()), null when it can: then no local batch runs
/// and no remote node is reached, and it is this machine, not the nodes.
String? schedNoStepsLine(String? why) => why == null
    ? null
    : 'this machine cannot start steps: $why -- no local batch runs and no '
          'remote node is reached until it is fixed';

/// ready() could not bring the slot to the snapshot.
class SchedRemoteFailure implements Exception {
  const SchedRemoteFailure(this.kind, this.message);

  final SchedRemoteFailureKind kind;
  final String message;

  @override
  String toString() => '${kind.name}: $message';
}

enum SchedRemoteFailureKind {
  /// The slot's lock is held by someone else (an older checkout's
  /// dist_test, a retiring daemon): try that slot again later.
  busy,

  /// The worker found the machine's available memory short of the batch's
  /// estimate (worker_proc.sh wp_mem_admit, kDistMemShortMarker): not a
  /// failure of the units; the node takes nothing for a backoff.
  memory,

  /// ssh did not connect / dropped: the node is unhealthy until a probe
  /// succeeds.
  unreachable,

  /// The machine refuses what every prepare needs (distMachineFailureLine):
  /// the node takes no work for kSchedMachineFailureFor.
  machine,

  /// worker_prepare failed for this snapshot's dependencies (pub get could
  /// not fetch, Flutter mismatch, native build): jobs with the same
  /// prepareKey avoid this node for a while.
  prepare,

  /// Anything else (push failed, disk full ...): the batch goes elsewhere.
  other,
}

/// What one remote batch came to.
class SchedRemoteResult {
  const SchedRemoteResult({
    required this.exitCode,
    required this.ran,
    this.infra,
    this.peakMb,
    this.peakNone,
    this.overCap,
    this.memShort,
    this.oomKills,
    this.killedExit,
  });

  /// The worker's exit code (distRemoteExitCode applied).
  final int exitCode;
  final Duration ran;

  /// Non-null: not a verdict but an infrastructure failure (ssh dropped,
  /// stalled, busy at run time, refused by the shim, toolchain missing);
  /// the daemon gives the units another node.
  final String? infra;

  /// The most memory the batch's processes took, as its worker sampled it
  /// (worker_proc.sh); null when it did not say (Windows, an older script).
  final int? peakMb;

  /// Why the worker measured no peak, when it said so
  /// (kDistPeakNoneMarker): not sampled, which is no measurement -- never
  /// a 0.
  final String? peakNone;

  /// Non-null: the worker ended the batch for passing its ceiling.
  final ({int capMb, int seenMb})? overCap;

  /// Non-null: the machine could not admit the batch; nothing ran ([infra]
  /// says so too).
  final DistMemShort? memShort;

  /// Non-null: processes on the machine were ended by the kernel's OOM
  /// killer while the batch ran (how many, worker_proc.sh WP_OOM_KILL).
  final int? oomKills;

  /// Non-null: the work ended as a SIGKILL from outside its worker ends it
  /// (that exit code; worker_proc.sh WP_KILLED, sched_worker_config.dart
  /// kDistKilledMarker).
  final int? killedExit;
}

/// What one remote batch may take on its node (worker_proc.sh).
class SchedRemoteMemory {
  const SchedRemoteMemory({
    required this.capMb,
    required this.needMb,
    required this.floorMb,
  });

  /// DIST_MEM_CAP_MB: past this the worker ends it ([schedRemoteCapMb]).
  final int capMb;

  /// DIST_MEM_NEED_MB: what it is estimated to take ([schedRemoteNeedMb]);
  /// the worker admits it only when the machine has that available beside
  /// what other admitted works hold back, and ends it past this once the
  /// machine runs short.
  final int needMb;

  /// DIST_MEM_FLOOR_MB: what is to stay free on the machine
  /// ([schedRemoteReserveMb]).
  final int floorMb;
}

abstract class SchedRemote {
  String get name;
  DistPlatform get platform;
  Set<String> get capabilities;

  /// Every `slot` argument below is 0-based (0 .. slots - 1).
  int get slots;

  /// The share of the machine's RAM its work may book
  /// (DistWorkerConfig.memBudgetShare).
  HeavyBudgetShare get memBudgetShare;

  /// Owner cap on test processes per batch (workers.local.json concurrency).
  int? get concurrency;

  /// Whether the node can run itest batches (trusted macOS with `itest`).
  bool get runsItests;

  /// The commit slot [slot] holds checked out and prepared, if any.
  String? warmCommit(int slot);

  /// The slots whose checkout lock this node holds now: taken by [ready] or
  /// [prefetch], let go by [release] or found lost. The one record of the
  /// remote locks -- whoever takes a lock records it here, where it is
  /// taken -- and what the daemon's idle release and status go by.
  /// (2026-11-30: the daemon kept its own set, added to only when a task
  /// started, so slots locked by a prefetch alone were never let go and a
  /// successor daemon met them busy for 15 minutes.)
  ///
  /// Only locks already held: a take still in flight (in [ready] or
  /// [prefetch]) is not here yet. Letting every lock go for good, in-flight
  /// takes included (config reload, retire, exit), is [close], which does
  /// not go by this set.
  Set<int> get heldSlots;

  /// Health, and with [executables] also which host executables the node
  /// has ([SchedProbe.executables]; slower, a headless Chrome is started).
  Future<SchedProbe> probe({bool executables = false});

  /// Brings [slot] to [snapshot]: takes the slot's lock if not held,
  /// pushes the commit if the slot does not have it, checks it out and runs
  /// worker_prepare unless already warm with it. Throws [SchedRemoteFailure].
  Future<void> ready(
    int slot,
    SchedSnapshot snapshot, {
    required void Function(String line) log,
  });

  /// Pushes [snapshot] to every slot that lacks it, without preparing
  /// (called on submission so a placement finds the commit there).
  /// Failures are logged, not thrown.
  Future<void> prefetch(
    SchedSnapshot snapshot, {
    required void Function(String line) log,
  });

  /// Runs one batch on [slot] (already ready() for the job's snapshot):
  /// [units] are suite / itest paths for test work, analyze paths for
  /// analyze work (empty = whole package), ignored for build work. Every
  /// stdout line goes to [onLine] as it comes (test work: flutter test JSON
  /// events, fushiCoverage / fushiItest lines). [timeout] kills it remotely
  /// and reports infra.
  Future<SchedRemoteResult> run(
    int slot,
    SchedWork work,
    List<String> units, {
    required Duration timeout,
    required void Function(String line) onLine,
    required void Function(String line) log,
    SchedRemoteMemory? memory,
  });

  /// Kills whatever runs on [slot] now (run() then returns infra 'killed'),
  /// a run() whose process has not started yet included: it then does not
  /// start it, or kills it as soon as it has.
  Future<void> kill(int slot);

  /// Asks a shim worker to replace its installed files with the official
  /// develop's (worker_shim.sh `update`, which takes no argument: the
  /// source is fixed on the worker and only its owner's AUTO_UPDATE=1
  /// allows it). Returns what came of it in one line; never throws.
  Future<String> updateScripts();

  /// Lets the slot's lock go (worker finish / drop). The daemon calls it
  /// after kSchedRemoteIdleRelease idle.
  Future<void> release(int slot);

  /// Ends the node's life (daemon exit, a config reload dropping this
  /// object): from the call on, no [ready] or [prefetch] takes a lock
  /// (ready throws [SchedRemoteFailure] `other`, prefetch does nothing), and
  /// every slot is released after whatever is already queued on it -- so a
  /// take in flight right now is let go as soon as it lands. Completes when
  /// every slot has been released. Idempotent.
  ///
  /// (2026-11-30: the daemon released only [heldSlots] on reload / exit; a
  /// take in flight then locked the slot afterwards with nobody left to let
  /// it go, and a successor met the slot busy for 15 minutes.)
  Future<void> close();
}
