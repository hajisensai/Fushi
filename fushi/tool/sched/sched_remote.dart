// A remote node as the daemon drives it: one per worker in workers.local.json
// (a worker with `slots: 2` is one node with two slots).
//
// This machine's schedulers are the only callers, so a slot's checkout lock
// is taken once and KEPT across batches, jobs and schedulers (no per-run
// lock, no worker-side queue): ready() pushes the job's snapshot only when
// the slot does not have it yet and re-prepares only when the slot is not
// warm with it. Which scheduler of this machine uses a slot right now is
// the machine's record (sched_remote_claims.dart): ready() claims the slot
// for the daemon's batch, yieldSlot() lets the claim go when the batch is
// over, and any scheduler here then uses the slot under the same lock. The
// lock is let go by release() once nobody here has used the slot for a
// while (kSchedRemoteIdleRelease) or by close() at exit; which slots are
// locked is that record (heldSlots), never a guess of the daemon's.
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

/// How long a node's `mem_idle_mb` (SchedProbe.memIdleMb) stands for its
/// room (sched_model.dart schedRemoteRoomMb): three probe rounds. Older, or
/// written by a scheduler that does not ask for it, the node has no room
/// figure and only its limit holds (schedRemoteLimitMb).
const Duration kSchedMemIdleFresh = Duration(minutes: 3);

/// What a probe found.
class SchedProbe {
  const SchedProbe({
    required this.reachable,
    this.flutterVersion,
    this.paused = false,
    this.ownPlatformOnly = false,
    this.freeDiskGb,
    this.minFreeDiskGb,
    this.memTotalMb,
    this.memIdleMb,
    this.loadMilli,
    this.setupWhy,
    this.why,
    this.executables,
    this.scripts,
    this.prepareMissing,
    this.localWhy,
  });

  /// ssh answered.
  final bool reachable;
  final String? flutterVersion;

  /// The owner paused it (worker_shim pause).
  final bool paused;

  /// Its owner lets it take only what no other platform can do
  /// (worker_shim limits `OWN_PLATFORM_ONLY`, SchedNode.ownPlatformOnly).
  final bool ownPlatformOnly;
  final int? freeDiskGb;
  final int? minFreeDiskGb;

  /// The node's RAM (`mem_total_mb`), from which its memory budget is
  /// derived (SchedNode.memBudgetMb); null when it did not say.
  final int? memTotalMb;

  /// What the node would have available with no fushi work on it
  /// (`mem_idle_mb`, worker_proc.sh wp_mem_idle_mb: available now plus what
  /// the works its admission let in have taken): its room for work less
  /// what it keeps free is schedRemoteRoomMb. Null when it did not say (a
  /// shim, which admits by no estimate; installed worker files older than
  /// it).
  final int? memIdleMb;

  /// How many of its processors' worth of work was wanting to run over the last
  /// minute, whoever's, in thousandths of all it has: above 1000 everything on
  /// it takes longer by that. Null when it did not say (a shim).
  final int? loadMilli;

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
  /// The slot's lock is held by a run this machine's schedulers do not
  /// know (another machine's scheduler, one here older than generation 31,
  /// which keeps its record apart): try that slot again later.
  busy,

  /// Another scheduler on this machine claimed the slot between the
  /// placement and the take (SchedRemote.inUseElsewhere): nothing ran, no
  /// fault of the node or the units; the slot is placed around while that
  /// claim lasts, no backoff.
  taken,

  /// The worker found the machine's available memory short of the batch's
  /// estimate (worker_proc.sh wp_mem_admit, kDistMemShortMarker): not a
  /// failure of the units; the node takes nothing for a backoff.
  memory,

  /// ssh did not connect / dropped: the node is unhealthy until a probe
  /// succeeds.
  unreachable,

  /// No machine is behind the node right now, which is no failure of one: a
  /// cloud machine that ended for want of work, or has not come yet. The
  /// node takes nothing until a probe finds one.
  gone,

  /// The machine refuses what every prepare needs (distMachineFailureLine):
  /// the node is quarantined at once (sched_remote_nodes.dart
  /// SchedRemoteNodeState.noteInfra), until a trial batch comes to a verdict.
  machine,

  /// A test batch that ran no test -- not one event of `flutter test
  /// --reporter json` came back -- with no word of the machine refusing it
  /// (a refusal is [machine]): no verdict on its units, which go elsewhere.
  /// kSchedNoEventsQuarantineAfter (sched_remote_nodes.dart) of these in a row
  /// (no verdict between) quarantine the node, whatever their cause
  /// (BUG-6029).
  noEvents,

  /// A test batch ran and every error of it is the system refusing what the
  /// tests need (sched_exes.dart SchedNodeFaultScan: a junction it may not
  /// follow, no DPAPI key, a program the shell did not find): the node lacks
  /// that, so its units go elsewhere, once, and it takes no unit that asks
  /// for it for a while (BUG-6497). It works otherwise: nothing against it.
  lacks,

  /// worker_prepare failed for this snapshot's dependencies (pub get could
  /// not fetch, Flutter mismatch, native build): jobs with the same
  /// prepareKey avoid this node for a while.
  prepare,

  /// What an earlier batch under this machine's tenure left on the slot
  /// could not be ended before the lock was handed back (worker_slot.sh
  /// refused the take: no worker_kill.sh, or it failed; a shim's `kill`
  /// failed): the slot takes nothing for a backoff, like a busy one. No
  /// failure of the units -- they never got there.
  leftovers,

  /// What this machine had to send did not get out, for its own network or the
  /// mailbox's host (sched_cloud_box.dart CloudNotSent): nothing against the
  /// node or the units, which never got there. The slot rests for a backoff,
  /// like a busy one.
  link,

  /// Anything else (disk full ...): the batch goes elsewhere.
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
    this.memRoomMb,
    this.oomKills,
    this.killedExit,
    this.infraKind,
    this.tmpGone,
    this.transcript,
  });

  /// The worker's exit code: the one its exit line said
  /// (sched_worker_config.dart kDistExitMarker), else ssh's with
  /// distRemoteExitCode applied.
  final int exitCode;
  final Duration ran;

  /// Non-null: not a verdict but an infrastructure failure (ssh dropped,
  /// stalled, busy at run time, refused by the shim, toolchain missing);
  /// the daemon gives the units another node.
  final String? infra;

  /// With [infra]: set when the batch never started and that was no fault
  /// of its units -- [SchedRemoteFailureKind.busy]: the slot's lock went to
  /// another run while nobody worked on it (worker_slot.sh `handover`), or
  /// the worker turned the batch down for now; [SchedRemoteFailureKind
  /// .machine] / [SchedRemoteFailureKind.noEvents]: a test batch that ran
  /// no test, the machine refusing it or for no reason it said (BUG-6029).
  /// Null: whatever ended it counts against the units on that node.
  final SchedRemoteFailureKind? infraKind;

  /// The most memory the batch's processes took, as its worker sampled it
  /// (worker_proc.sh); null when it did not say (Windows, an older script).
  final int? peakMb;

  /// Why the worker measured no peak, when it said so
  /// (kDistPeakNoneMarker): not sampled, which is no measurement -- never
  /// a 0.
  final String? peakNone;

  /// Non-null: the worker ended the batch for passing its ceiling, as its
  /// exit line said (sched_worker_config.dart DistExitStatus.overCap; never
  /// from a stderr line, BUG-5993).
  final ({int capMb, int seenMb})? overCap;

  /// Non-null: the machine could not admit the batch; nothing ran ([infra]
  /// says so too).
  final DistMemShort? memShort;

  /// The most memory the machine could have granted when it admitted the
  /// batch, the batch itself not counted (kDistMemRoomMarker); null when its
  /// worker did not say.
  final int? memRoomMb;

  /// Non-null: processes on the machine were ended by the kernel's OOM
  /// killer while the batch ran (how many, its exit line's `oom-kill=`,
  /// DistExitStatus.oomKills).
  final int? oomKills;

  /// Non-null: the work ended as a SIGKILL from outside its worker ends it
  /// (that exit code, 137 / 247, and its sampler did not end it:
  /// sched_worker_config.dart DistExitStatus.killedExit).
  final int? killedExit;

  /// Non-null: the batch's own temp directory, or what it put there, was
  /// gone when the batch ended -- removed from outside while it ran
  /// (worker_run.sh, sched_worker_config.dart kDistTmpGoneMarker,
  /// BUG-5973); what was gone.
  final String? tmpGone;

  /// Non-null: where this machine kept the batch's ssh log, stdout and
  /// stderr (sched_batch_logs.dart), as it did not end clean.
  final String? transcript;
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

/// A remote node as the config asks for it, not made yet: what is compared
/// when the config changes (sched_daemon.dart SchedDaemon._settleRemotes).
class SchedRemoteEntry {
  const SchedRemoteEntry({
    required this.name,
    required this.spec,
    required this.make,
  });

  /// [SchedRemote.name] of what [make] makes.
  final String name;

  /// Everything the config says that [make] goes by, as text: two entries
  /// with the same [name] and [spec] make the same node, so the one there is
  /// stays. Something left out of it takes effect only once the scheduler is
  /// started anew.
  final String spec;

  /// Makes the node. Nothing is taken or reached by it.
  final SchedRemote Function() make;
}

/// A node that snapshots are pushed to, which says how that went: every push,
/// also one ahead of its batch, whose failure nobody else hears of.
abstract interface class SchedPushes {
  /// Got there, or [stalled]: it was ended for want of progress.
  set onPushed(void Function({required bool stalled})? heard);
}

abstract class SchedRemote {
  String get name;

  /// Where the node is (its ssh host): with [name], the key of the
  /// machine's record of it (sched_remote_nodes.dart), so two configs
  /// naming one machine differently share it and one name reused for
  /// another machine does not.
  String get address;

  /// Why this scheduler itself cannot use the node right now, whatever
  /// the machine knows of it (null: it can): a trusted node it has no
  /// develop worker files to give yet. Read live, never from a probe: the
  /// probe of a node is shared by every scheduler of the machine
  /// (sched_remote_nodes.dart) and this is no fact of the node. (Review of
  /// #4869: kept from this daemon's own probes, it was never learnt while
  /// another daemon probed, and never cleared once it had.)
  String? get ownWhy;
  DistPlatform get platform;
  Set<String> get capabilities;

  /// Every `slot` argument below is 0-based (0 .. slots - 1).
  int get slots;

  /// The share of the machine's RAM its work may book
  /// (DistWorkerConfig.memBudgetShare).
  HeavyBudgetShare get memBudgetShare;

  bool get dedicatedMemory;

  /// The config's `standby` (DistWorkerConfig.standby, SchedNode.standby).
  bool get standby;

  /// Owner cap on test processes per batch (workers.local.json concurrency).
  int? get concurrency;

  /// Whether the node can run itest batches (trusted, with `itest`).
  bool get runsItests;

  /// The commit slot [slot] holds checked out and prepared, if any. Read
  /// from the machine's record when this scheduler does not hold the slot,
  /// so another scheduler here may change it between two calls: read it
  /// once per use (2026-12-08: `!= null` then `!` on a second read threw in
  /// a placement round while another scheduler released the slot).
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

  /// The slots another scheduler on this machine uses right now (slot ->
  /// who: `scheduler pid 1234 (sched-dev/abc)`), read from the machine's
  /// record each time (sched_remote_claims.dart). A placement goes around
  /// them like around this scheduler's own running tasks; they end when
  /// that batch does.
  Map<int, String> get inUseElsewhere;

  /// Health, and with [executables] also which host executables the node
  /// has ([SchedProbe.executables]; slower, a headless Chrome is started).
  Future<SchedProbe> probe({bool executables = false});

  /// Claims [slot] for this scheduler (throws [SchedRemoteFailure] `taken`
  /// while another scheduler here has it) and brings it to [snapshot]:
  /// takes the slot's lock if not held,
  /// pushes the commit if the slot does not have it, checks it out and runs
  /// worker_prepare unless already warm with it. Throws [SchedRemoteFailure].
  Future<void> ready(
    int slot,
    SchedSnapshot snapshot, {
    required void Function(String line) log,
  });

  /// Pushes [snapshot] to every slot that lacks it, without preparing
  /// (called on submission so a placement finds the commit there); a slot
  /// another scheduler here uses is skipped, and each slot's claim is let
  /// go again after its push. Failures are logged, not thrown. A [ready] on
  /// the slot goes ahead of it (a push of another snapshot that is going on
  /// ends and is made up for later), and it is dropped once [wanted] says
  /// that nobody is waiting for the snapshot any more.
  Future<void> prefetch(
    SchedSnapshot snapshot, {
    required void Function(String line) log,
    bool Function()? wanted,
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

  /// Ends whatever is done for the batch on [slot] now: its [ready], which
  /// then throws (BUG-6496), or its [run] (which returns infra 'killed'),
  /// a run() whose process has not started yet included: it then does not
  /// start it, or kills it as soon as it has.
  Future<void> kill(int slot);

  /// Asks a shim worker to replace its installed files with the official
  /// develop's (worker_shim.sh `update`, which takes no argument: the
  /// source is fixed on the worker and only its owner's AUTO_UPDATE=1
  /// allows it). Returns what came of it in one line; never throws.
  Future<String> updateScripts();

  /// The daemon's batch on [slot] is over (whatever came of ready() and
  /// run()): lets this scheduler's claim go, the lock stays. Every task
  /// that ready() was called for ends with it.
  Future<void> yieldSlot(int slot);

  /// Lets the slot's lock go (worker finish / drop) unless another
  /// scheduler here uses the slot now or, with [idleFor], any scheduler
  /// here used it within that long. The daemon calls it after
  /// kSchedRemoteIdleRelease idle.
  Future<void> release(int slot, {Duration? idleFor});

  /// Ends the node's life (daemon exit, a config reload dropping this
  /// object): from the call on, no [ready] or [prefetch] takes a lock
  /// (ready throws [SchedRemoteFailure] `other`, prefetch does nothing), and
  /// every slot this scheduler used last is released after whatever is
  /// already queued on it -- so a take in flight right now is let go as
  /// soon as it lands; a slot another scheduler here uses, or used last
  /// within kSchedRemoteIdleRelease, stays to its idle release. Completes
  /// when every slot has been dealt with. Idempotent.
  ///
  /// (2026-11-30: the daemon released only [heldSlots] on reload / exit; a
  /// take in flight then locked the slot afterwards with nobody left to let
  /// it go, and a successor met the slot busy for 15 minutes.)
  Future<void> close();
}
