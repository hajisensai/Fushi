// The resident scheduler: the one place that decides where heavy work runs.
//
// Design: docs/specs/2026-11-30-compute-scheduler-redesign.md. Clients
// (sched_client.dart) connect over loopback TCP (sched_protocol.dart); a
// connection is a session, and a session that ends -- closed, or its
// process gone -- takes everything it asked for with it: queued requests
// leave, local capacity is freed, remote batches are killed.
//
// State: jobs (a local lease is a one-unit, local-only job whose placement
// is answered with `granted` instead of `runLocal`), the tasks running now,
// this machine's node and the remote nodes of the workers config
// (sched_remote.dart). Whenever something changes the daemon builds a
// [SchedWorld], asks the placement policy (sched_policy.dart schedPlace,
// injectable) what starts now and starts it. Everything in a round is
// synchronous; remote work runs in futures that report back by changing
// state and asking for another round.
//
// Failure handling (see [_remoteFailed]): a busy remote slot is taken
// (SchedNode.busySlots, never expected to free) for [kSchedBusyBackoff],
// doubled for each busy answer in a row up to [kSchedBusyBackoffMaxFactor]
// times; an unreachable node is unhealthy until a
// probe succeeds; a prepare failure keeps jobs with the same prepare key off
// that node for [kSchedCannotPrepareFor]; anything else keeps those units
// off that node, and so does a second unreachable / prepare failure of a
// unit there. Whatever its kind, an infra failure that is no fault of other
// work there counts against the node in the machine's record: enough in a
// row quarantine it for every scheduler here, until a single-unit trial
// batch comes to a verdict ([_noteNodeHealth], sched_remote_nodes.dart
// SchedRemoteNodeState.noteInfra, BUG-5975). A unit that failed on two different nodes may then only run
// locally (when its job allows). Whether a pending unit still has a way out
// is decided in one place ([_checkPlaceable] -> schedUnitOutlet), every
// round: none ever -> unplaceable now; none for now -> unplaceable after
// [kSchedStalledFor].
//
// Errors are never swallowed: an exception while handling a message ends
// that request with `failed`; an exception in a placement round (a policy
// bug) ends every job still waiting with `failed`, so nothing queues
// forever. Everything goes to <state>/daemon.log.
//
// TRANSITION LAYER (delete when every active worktree runs the new tools,
// spec §5 / phase 3): checkouts not rebased yet still run the old
// heavy.dart, which admits by OS file locks on <heavy>/slot-N.lock and the
// bookings in slot-N.json ([SchedSlotHolder]). So that both never
// overbook this machine, the daemon (1) holds slot-N.lock and writes
// slot-N.json in that format for every local grant it makes, taking the
// lock briefly under <heavy>/admission.lock like the old tool does, and
// (2) every [kSchedForeignScanEvery] counts the slot files locked by anyone
// else as foreign: they take regular slots (SchedNode.foreignSlots) and
// their recorded booking (or kUnknownHolderCapMb) counts against the budget
// (SchedNode.foreignBookedMb). A retiring daemon's slots are foreign to its
// successor the same way. (Grant files, `grant-*.lock`, are not part of
// this layer: the process a local grant went to holds one, and they are
// scanned with compat off too; heavy-lease.md section 7b.) Each slot file
// held by a tool that is not a daemon is journaled once in
// <heavy>/sched-transition.jsonl ([kSchedTransitionJournal]), the evidence
// for the clean-up condition (docs/bugs/BUG-5648). Removal: drop
// [_takeLocalSlot]'s file lock, the slot-file branch of [_readForeign]
// with its journal, and the `compat` option.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../test_flow/dist_plan.dart'
    show
        DistPlatform,
        DistSpeed,
        distAnalyzeScopeParent,
        distHostPlatform,
        kDistAppPackage,
        kDistCoverageProcessCost,
        kDistRestartManager;
import '../test_flow/suite_load_stall.dart' show kLocalRunLosses;
import '../test_flow/bounded_log.dart';
import '../test_flow/dist_fault_ledger.dart';
import '../test_flow/heavy_budget.dart';
import '../test_flow/heavy_commands.dart' show heavyProjectId;
import '../test_flow/heavy_project_consent.dart' show heavyProjectMayUpload;
import '../test_flow/heavy_scope_rule.dart';
import '../test_flow/hung_tests.dart' show TimedOutBatch, kBatchTimedOut;
import '../test_flow/session_machine.dart' show isSessionMachine;
import '../test_flow/heavy_history.dart'
    show heavyPadMb, heavyTypicalRuns, kHeavyTypicalWindow, readHeavyHistory;
import '../test_flow/step_processes.dart' show stepProcessesUnavailable;
import '../test_flow/heavy_job.dart'
    show
        heavyBudgetMb,
        heavySlotCount,
        heavyWorktreeLockHeld,
        processTreesMb,
        readMemorySnapshot;
import 'sched_accounts.dart';
import 'sched_claude_accounts.dart' show SchedClaudeAccounts;
import 'sched_cloud_standing.dart';
import 'sched_compile.dart';
import 'sched_cpu.dart';
import 'sched_exes.dart';
import 'sched_health.dart';
import 'sched_peaks.dart';
import 'sched_checkout_records.dart' show schedCheckoutPrepareMs;
import 'sched_jobserver.dart' show SchedJobserverFn, schedClearJobservers;
import 'sched_keep.dart';
import 'sched_launch.dart';
import 'sched_auto_gate.dart';
import 'sched_model.dart';
import 'sched_node_wary.dart';
import 'sched_policy.dart';
import 'sched_quick.dart';
import 'sched_share.dart';
import 'sched_urgent.dart';
import 'sched_protocol.dart';
import 'sched_batch_logs.dart' show SchedBatchLogs, kSchedBatchLogsDir;
import 'sched_remote.dart';
import 'sched_remote_claims.dart' show SchedRemoteClaims, kSchedRemoteSlotsDir;
import 'sched_remote_nodes.dart';
import 'sched_remote_cloud.dart'
    show
        CloudSchedRemote,
        SchedWakeable,
        createCloudRemotes,
        schedCloudWhereToLook,
        schedAssistRuns,
        schedCloudConfigPath,
        schedCloudCounts,
        schedCloudReadyNodeNames,
        schedCodexConfigPath,
        schedWakeableArrivingMs;
import 'sched_remote_ssh.dart' show createSchedRemotes;
import 'sched_worker_config.dart' show DistMemShort;
import 'sched_stats.dart'
    show
        SchedTaskOutcome,
        SchedTaskRecord,
        kSchedMeasuredWindow,
        kSchedOverheadSamples,
        readSchedTasks,
        schedJournals,
        schedReadPaces,
        SchedRunnerClock,
        schedMeasuredBookMb,
        schedOverheadMs;
import 'sched_work.dart';
import 'sched_worker_scripts.dart';

/// The placement policy as the daemon calls it (sched_policy.dart).
typedef SchedPlaceFn =
    List<SchedPlacement> Function(SchedWorld world, {SchedWorldExtras extras});

/// What a slot that got ready runs (sched_policy.dart schedUnitsWhenReady).
typedef SchedUnitsWhenReadyFn =
    List<int> Function(
      SchedWorld world,
      String task, {
      SchedWorldExtras extras,
    });

/// The remote nodes a workers config asks for, none of them made yet
/// (sched_remote_ssh.dart, sched_remote_cloud.dart).
typedef SchedRemotesFn = List<SchedRemoteEntry> Function(String configPath);

/// Makes the daemon's automatic gate claims (sched_auto_gate.dart);
/// [environment] is what their runs start from (SchedDaemon.launchEnv).
/// Tests give one whose GitHub, git and processes are theirs.
typedef SchedAutoGateFn =
    SchedAutoGate Function({
      required Directory logDir,
      required bool Function() idleCapacity,
      required void Function(String line) log,
      required Map<String, String> environment,
    });

/// Finds this machine's host executables (sched_exes.dart).
typedef SchedLocalExesFn = Future<Set<String>> Function();

/// A remote node's host executables are probed again after this long (the
/// probe starts a headless Chrome, so not every health probe asks).
const Duration kSchedExeProbeEvery = Duration(minutes: 30);

/// How many lines of a remote batch's getting ready (prepare, push) the
/// daemon keeps for daemon.log should the step fail.
const int kSchedReadyLogKept = 200;

/// Why a private daemon gives no job another machine (SchedDaemon
/// .drivesRemotes): the barred remote nodes' reason in its queued lines and
/// unplaceable answers, and its status.
const String kSchedPrivateRemoteWhy =
    'other machines take work only from the shared scheduler, and this '
    'private one hands them none';

/// With no session and no task for this long the daemon exits.
const Duration kSchedIdleExit = Duration(minutes: 30);

/// A remote slot that answered busy is treated as taken this long; each
/// further busy answer in a row doubles it, up to
/// [kSchedBusyBackoffMaxFactor] times, until a batch gets the slot.
const Duration kSchedBusyBackoff = Duration(seconds: 30);

/// The most [kSchedBusyBackoff] grows to for a slot that keeps answering
/// busy (someone else's long run): 2026-11-30 a slot held by another
/// checkout's dist_test for over ten minutes was handed a batch every 30 s,
/// each costing an ssh round trip and the batch's units a delay.
const int kSchedBusyBackoffMaxFactor = 8;

/// The multiple of [kSchedBusyBackoff] after [streak] (>= 1) busy answers
/// in a row: 1, 2, 4, ... up to [kSchedBusyBackoffMaxFactor].
int schedBusyBackoffFactor(int streak) {
  int factor = 1;
  for (int i = 1; i < streak && factor < kSchedBusyBackoffMaxFactor; i++) {
    factor *= 2;
  }
  return factor < kSchedBusyBackoffMaxFactor
      ? factor
      : kSchedBusyBackoffMaxFactor;
}

/// How long a slot that did not get ready within its limit gets no work, the
/// first time in a row (sched_daemon.dart _neverReady).
const Duration kSchedNeverReadyRest = Duration(minutes: 10);

/// A node that failed to prepare a prepare key is skipped for it this long.
const Duration kSchedCannotPrepareFor = Duration(minutes: 30);

/// On how many machines a snapshot must fail to get ready, and on none
/// succeed, before that is taken for the snapshot's own fault.
const int kSchedUnreadyMost = 3;

/// How many prepare keys a daemon remembers where it saw prepared
/// (SchedDaemon._preparedOn): a key per develop merge and branch in flight.
const int kSchedPreparedKeysKept = 64;

/// A pending unit no node may take now, though one could later
/// (sched_policy.dart SchedOutlet.stalled: every node that could is
/// unhealthy, failed to prepare the job, or has every slot busy with
/// someone else's run), is handed back as unplaceable once it has been
/// stalled this long in total since it last started running, instead of
/// queueing for as long as a node stays down or taken. Time spent open
/// (waiting for a slot of this scheduler's own work) does not count. Not for
/// one that only confirms a verdict ([SchedUnit.confirms]): that one is handed
/// back at once unless some node that could run it is merely busy.
const Duration kSchedStalledFor = Duration(minutes: 10);

/// The [kSchedStalledFor] of congestion (sched_policy.dart
/// SchedOutlet.congested): every node that could run the unit is healthy
/// and kept from it only by other work there -- its slots held by other
/// runs, or its worker short of memory for the job while other admitted or
/// running work held the memory. That work ends, so the unit queues for
/// its turn up to this long in total (counted apart from its stalled time)
/// before it is handed back, rather than being ended NOT RUN after 10
/// minutes of other pull requests' gates (BUG-5969). An hour: longer than
/// any one batch on the slowest node (a 60-suite batch on self-mac), short
/// of a queue that would never drain.
const Duration kSchedCongestedFor = Duration(minutes: 60);

/// How often the daemon looks at slot files it does not hold (transition
/// layer) and runs its housekeeping.
const Duration kSchedForeignScanEvery = Duration(seconds: 2);

/// The label prefix of a slot file / grant file a scheduler daemon wrote
/// (`sched: <job label>`); any other label is an older tool's.
const String kSchedSlotLabelPrefix = 'sched: ';

/// Under the machine's heavy directory: one JSON line per slot-file holder
/// that is not a scheduler daemon, as the transition layer saw it
/// ([SchedDaemon] `_notePreSchedulerHolder`; BUG-5648's clean-up
/// condition).
const String kSchedTransitionJournal = 'sched-transition.jsonl';

/// daemon.log is cut to its newer half past this size.
const int kSchedLogMaxBytes = kBoundedLogMaxBytes;

/// Remote batch limits by kind (tests are sized per batch, see
/// [SchedDaemon.remoteTimeout]).
const Duration kSchedAnalyzeTimeout = Duration(minutes: 30);
const Duration kSchedBuildTimeout = Duration(minutes: 90);

/// Typical lengths of a local lease when this machine's history has none.
const Map<HeavyKind, Duration> _kDefaultLeaseRun = <HeavyKind, Duration>{
  HeavyKind.test: Duration(minutes: 3),
  HeavyKind.analyze: Duration(minutes: 2),
  HeavyKind.build: Duration(minutes: 5),
  HeavyKind.native: Duration(minutes: 5),
  HeavyKind.guest: Duration(minutes: 5),
  HeavyKind.other: Duration(minutes: 2),
};

/// Another daemon holds daemon.lock.
class SchedDaemonLocked implements Exception {
  const SchedDaemonLocked(this.path);
  final String path;
  @override
  String toString() => 'sched: another scheduler holds $path';
}

class _Session {
  _Session(
    this.id,
    this.wire,
    this.pid,
    this.purpose,
    this.generation, {
    this.delegated = false,
  });
  final String id;
  final SchedWire wire;
  final int pid;
  final String purpose;
  late final Set<SchedCloudProvider> cloudProviders = schedCloudProviders(
    purpose,
  );
  bool get cloudOk => cloudProviders.isNotEmpty;

  /// The client's kSchedGeneration (its hello), or [kSchedSameCode].
  final int generation;

  /// A client of another scheduler generation handing this (the shared)
  /// daemon its jobs (kSchedDelegatePurpose): it may send only
  /// kSchedDelegateMessages, the part of the wire every generation of one
  /// kSchedDelegateProtocol speaks alike.
  final bool delegated;
  final Set<String> jobs = <String>{};
  bool gone = false;
}

/// What a job of [work] is measured and booked under (SchedJob.memScope):
/// an analyze's, from what it analyzes (SchedAnalyzeWork.memScope); a
/// test's, the shape of its batches (SchedTestWork.memScope,
/// heavy_budget.dart testMemScope); else the kind as a whole.
String? _memScopeOf(SchedWork? work) => switch (work) {
  final SchedAnalyzeWork w => w.memScope,
  final SchedTestWork w => w.memScope,
  final SchedGuestWork w => w.memScope,
  // Not the kind as a whole: under that stand the runs of clients from before
  // generation 96, a tool/native_libs.* with all it started among them. It is
  // still what the other machines go by until they measured this
  // ([schedMemKeyChain]).
  SchedNativeWork() => 'suite',
  _ => null,
};

/// A `placeable` question waiting for the remote nodes' first probes.
class _PlaceableAsk {
  _PlaceableAsk({
    required this.session,
    required this.id,
    required this.kind,
    required this.works,
    required this.flutterVersion,
    required this.nodes,
    required this.capMb,
  });

  final _Session session;
  final Object? id;
  final SchedJobKind kind;
  final List<SchedWork> works;
  final String? flutterVersion;
  final Set<String>? nodes;
  final int capMb;

  /// [kSchedPlaceableProbeWait] passed: answered with what is known.
  bool due = false;
  Timer? timer;
}

/// A node's worker turned a batch of a job down for memory
/// (SchedRemoteFailureKind.memory): what it said, until when (microseconds)
/// the job sends nothing there, how many such answers in a row (doubling the
/// wait like a busy slot's), and the most units its next batch there takes
/// (0: no limit). One per job and node (_Job.memShort, BUG-5969).
///
/// The rest ends when a batch of the job runs there; the most units does
/// not (BUG-5978): it is what the machine had room for, and a batch cut to
/// it running says nothing of more room. Before, the fitted batch's run
/// dropped it, and the next batch went out at full size to be refused again
/// -- 32 of self-mac's 74 refusals in the first 1.6 h after BUG-5969.
/// It goes when what held the memory then ends: a task of this scheduler on
/// that node that was running when the worker refused (sched_daemon.dart
/// _finishTask), the memory it took back in the machine's room.
///
/// What held it may be nothing this scheduler ever sees end: another
/// scheduler's batch (the one it was retired for, another machine's), the
/// owner's programs. So the most units also follows the room the worker
/// says it had at each later admission there (SchedDaemon._roomSeen,
/// BUG-6441): before, a retired daemon cut a job into 65 batches of one or
/// two suites, 15 s of start-up each, long after the memory was free.
class _MemShort {
  String why = '';

  /// Other work held the machine's memory when it refused
  /// (SchedJob.memShortCongested).
  bool congested = false;
  int untilUs = 0;
  int streak = 0;
  // A single heavy suite can have a higher floor than a whole ordinary
  // batch. Retain the one-unit limit for any pending heavy suite, but
  // remember how many ordinary units fit the same reported room.
  int? ordinaryUnits;

  int get limit => units <= 0 ? units : (ordinaryUnits ?? units);

  int units = 0;

  /// When the worker last refused (microseconds).
  int atUs = 0;

  /// How much more than there was that batch asked for (null: unknown), and
  /// what the batches that ran then and have ended since had booked.
  int? lackedMb;
  int freedMb = 0;

  /// What the last refused batch asked for and how many units it had: only
  /// a room of at least [refusedNeedMb] takes that many again. Null need: a
  /// batch the machine's memory ended while it ran, which no room measured
  /// before a start answers for.
  int? refusedNeedMb;
  int refusedUnits = 0;

  /// The refused batch held a heavy suite (SchedUnit.memHeavy) whose floor
  /// alone was past the room.
  bool heavyBlocked = false;
}

class _Job {
  _Job({
    required this.key,
    required this.clientId,
    required this.session,
    required this.isLease,
    required this.kind,
    required this.label,
    required this.cwd,
    required this.units,
    required this.work,
    required this.memMb,
    required this.memMeasured,
    required this.localCapMb,
    required this.localAllowed,
    required this.snapshot,
    this.projectRoot,
    required this.flutterVersion,
    required this.prepareKey,
    required this.nodes,
    required this.light,
    required SchedWorktree? worktreeExclusive,
    required this.runKey,
    required this.waitMax,
    required this.maxRun,
    required this.submittedUs,
    required this.via,
    SchedWorktree? localCopies,
    required this.locksWorktree,
    required this.worktreeRoot,
    this.cpuKeySaid,
    this.cpuAsk,
    this.copiesTree,
    this.compile,
    this.compileSaid = false,
    this.threads = 1,
    this.parent,
    this.step = false,
    required this.source,
    SchedPriority priority = SchedPriority.normal,
    this.urgent,
    this.handsOver = false,
    int? requestedUs,
  }) : _exclusive = worktreeExclusive,
       _copies = localCopies,
       priority = SchedPriority.of(priority, urgent),
       requestedUs = requestedUs ?? submittedUs,
       pending = units.values.toList(),
       unresolved = units.keys.toSet(),
       pendingSinceUs = <int, int>{
         for (final int id in units.keys) id: submittedUs,
       };

  final String key;
  final String clientId;
  final _Session session;
  final bool isLease;
  final SchedJobKind kind;
  final String label;
  final String cwd;
  final Map<int, SchedUnit> units;
  final SchedWork? work;
  final int memMb;

  /// [memMb] is the client's authoritative booking for this machine: a
  /// measurement of runs here or an explicit --cap-mb (SchedJob.memMeasured).
  final bool memMeasured;
  final int localCapMb;
  final bool localAllowed;
  final SchedSnapshot? snapshot;

  /// An opt-in project's real checkout, distinct from snapshot.repoRoot
  /// (the scheduler's temporary bare repository). A revoked job remains
  /// local even if a later command receives a new authorization.
  final String? projectRoot;
  bool uploadWithheld = false;

  /// What its memory is measured and booked under (SchedJob.memScope,
  /// [_memScopeOf]).
  String? get memScope => step
      ? label
      : isLease && kind == SchedJobKind.native && compileSaid
      ? compile?.name
      : _memScopeOf(work);

  /// How it compiles here (sched_compile.dart); null: not at all.
  final HeavyCompile? compile;

  /// Whether its client said so: what the others were measured to take is a
  /// mix of everything native, and stays apart ([memScope]).
  final bool compileSaid;

  /// SchedLeaseWire.cpuKey and .cpuMilli.
  final String? cpuKeySaid;
  final int? cpuAsk;

  /// What its processor use is measured and booked as (SchedCpuBook).
  String get cpuKey => cpuKeySaid ?? memKey;

  /// The compiler threads it needs to start, and keeps
  /// ([SchedLeaseWire.threads]).
  final int threads;

  /// The task it is a step of, which waits for it
  /// ([SchedLeaseWire.parent]).
  final String? parent;

  /// Whether it is such a step ([kSchedCompilePurpose]): measured by its
  /// label, the library it builds.
  final bool step;

  String get memKey => schedMemKey(kind, memScope);

  /// [memKey], then the keys it books by while not measured on a node
  /// (sched_model.dart schedMemKeyChain).
  List<String> get memKeys => schedMemKeyChain(kind, memScope);
  final String? flutterVersion;
  final String? prepareKey;
  final Set<String>? nodes;
  final bool light;
  SchedWorktree? _exclusive;
  SchedWorktree? _copies;

  /// Its next batch waits for its worktree and runs in no checkout of its own:
  /// one gave its slot back because it could not do without it
  /// ([SchedDaemon._onGiveBack]).
  bool waitsWorktree = false;

  /// SchedJob.worktreeExclusive.
  SchedWorktree? get worktreeExclusive =>
      waitsWorktree ? _exclusive ?? _copies : _exclusive;

  /// SchedLeaseWire.locksWorktree.
  final bool locksWorktree;

  /// SchedJob.localCopies.
  SchedWorktree? get localCopies => waitsWorktree ? null : _copies;

  /// Whichever it is: the worktree that a batch of it here takes the lock of.
  SchedWorktree? get worktree => _exclusive ?? _copies;

  /// [worktree] as a path: a key is none (heavy_worktree_key.dart).
  final String? worktreeRoot;

  /// The tree those checkouts are of.
  final String? copiesTree;
  final String? runKey;
  final Duration? waitMax;
  final Duration? maxRun;
  final String? via;

  /// Its class (SchedJob.priority): a submit may name it (dist_test
  /// --priority=gate), a submit or a lease says why it is [urgent].
  final SchedPriority priority;

  /// Why it goes first, as its client said; null: it does not.
  final String? urgent;
  bool get assistHosted =>
      !isLease && kind == SchedJobKind.test && schedAssists(session.purpose);
  bool get cloudOk => session.cloudOk;

  /// The checkout it is from (else where it runs): whose quick work it counts
  /// as.
  final String source;

  /// Set: a small job of somebody writing code (sched_quick.dart).
  SchedQuickClaim? quick;

  /// What its batches took so far.
  int tookMs = 0;

  /// Place in line (inherited from a superseded run of the same key).
  int submittedUs;

  /// When this request arrived (what waitMax counts from).
  final int requestedUs;

  /// Its client asks the next scheduler when this one gives it back.
  final bool handsOver;

  /// Its batches all run in its worktree from now on.
  void dropCopies() {
    _exclusive ??= _copies;
    _copies = null;
  }

  /// Nothing of it has begun, nor is anything of it on its way.
  bool get untouched =>
      !ended && !doneSent && tasks.isEmpty && pending.length == units.length;

  final List<SchedUnit> pending;
  final Set<int> unresolved;

  /// Unit id -> when it last entered [pending] (submitted, added by
  /// `more`, given back after a failure elsewhere): a batch's queue time in
  /// tasks.jsonl counts from the earliest of its units (sched_stats.dart).
  final Map<int, int> pendingSinceUs;

  int queuedSinceUs(List<int> ids) {
    int? first;
    for (final int id in ids) {
      final int? at = pendingSinceUs[id];
      if (at != null && (first == null || at < first)) first = at;
    }
    return first ?? requestedUs;
  }

  final Set<String> tasks = <String>{};

  /// The suites that were given to a node, whatever came of it.
  final Set<(String node, String path)> given = <(String, String)>{};

  /// How long it was last said to wait, and when that was.
  ({int ms, int atUs})? told;
  final Map<String, Set<int>> avoid = <String, Set<int>>{};

  /// Why, as the job reads it (SchedJob.avoidWhy).
  final Map<String, Map<int, String>> avoidWhy = <String, Map<int, String>>{};

  /// [units] do not go to [node] (again): [why]. The first reason stands.
  void avoidOn(String node, Iterable<int> units, String why) {
    final Set<int> ids = avoid[node] ??= <int>{};
    final Map<int, String> said = avoidWhy[node] ??= <int, String>{};
    for (final int id in units) {
      if (ids.add(id)) said[id] = why;
    }
  }

  /// Unit id -> the nodes where a batch of it came to nothing, whatever the
  /// reason was.
  final Map<int, Set<String>> infraNodes = <int, Set<String>>{};

  /// Unit id -> the nodes where a batch of it began its tests and ended without
  /// a result, and how it did.
  final Map<int, Map<String, String>> cutShort = <int, Map<String, String>>{};

  /// The nodes that could not get its snapshot ready.
  final Map<String, String> unready = <String, String>{};

  /// Units moved off a node that lacked what they need
  /// (SchedRemoteFailureKind.lacks): their next red is the verdict, whatever
  /// it says.
  final Set<int> movedForLack = <int>{};

  /// Node name -> its worker's last memory refusal of a batch of this job
  /// (SchedJob.memShortWhy / memShortUnits); its rest ends once a batch of
  /// it runs there, its most units once what held the memory ends
  /// ([_MemShort]).
  final Map<String, _MemShort> memShort = <String, _MemShort>{};

  /// Unit id -> how long it has been stalled since it last started running
  /// ([kSchedStalledFor]), and when the last round saw it stalled.
  final Map<int, int> stalledUs = <int, int>{};
  final Map<int, int> stalledSeenUs = <int, int>{};

  /// The same for time congested ([kSchedCongestedFor],
  /// SchedOutlet.congested), counted apart.
  final Map<int, int> congestedUs = <int, int>{};
  final Map<int, int> congestedSeenUs = <int, int>{};

  /// [units] started running somewhere: their stall clocks start over.
  void ran(Iterable<int> units) {
    for (final int id in units) {
      stalledUs.remove(id);
      stalledSeenUs.remove(id);
      congestedUs.remove(id);
      congestedSeenUs.remove(id);
    }
  }

  int? blockedSinceUs;
  bool get started => begun != null;

  /// When the first of it began to run, here or under the scheduler that had it
  /// before.
  DateTime? begun;

  /// Another scheduler had it before ([SchedSubmitWire.soFar]).
  bool handedOn = false;

  /// What the next one is told of it.
  SchedSoFar get soFar => SchedSoFar(
    begun: begun,
    avoid: <int, Map<String, String>>{
      for (final SchedUnit u in pending)
        if (<String, String>{
              for (final MapEntry<String, Map<int, String>> e
                  in avoidWhy.entries)
                e.key: ?e.value[u.id],
            }
            case final Map<String, String> on when on.isNotEmpty)
          u.id: on,
    },
  );
  bool ended = false;
  bool doneSent = false;

  int moreSeq = 0;
  String? lastQueuedKey;
  Timer? waitTimer;
  Timer? maxRunTimer;

  bool get remoteAllowed => snapshot != null && !uploadWithheld;
  bool get waiting => !started && !ended;

  void cancelTimers() {
    waitTimer?.cancel();
    maxRunTimer?.cancel();
  }
}

class _Task {
  _Task({
    required this.id,
    required this.job,
    required this.node,
    required this.slot,
    required this.units,
    required this.memMb,
    required this.cpuMilli,
    required this.startedUs,
    required this.estMs,
    required this.light,
    required this.worktreeExclusive,
    required this.duplicateOf,
    required this.queuedUs,
    required this.label,
    required this.kind,
    required this.memKey,
    this.copyPrepareMs,
    this.slotLock,
  }) : firstEstMs = estMs;

  final String id;
  final String job;
  final String node;
  final int slot;
  final List<int> units;
  final int memMb;

  /// What it books of this machine's processors.
  final int cpuMilli;
  int startedUs;
  int estMs;

  /// [estMs] as it began.
  final int firstEstMs;
  final bool light;
  final SchedWorktree? worktreeExclusive;
  String? duplicateOf;
  final int queuedUs;
  final String label;
  final SchedJobKind kind;

  /// Its job's SchedJob.memKey: what its peak is a sample of.
  final String memKey;

  /// Set: it runs in a checkout of its own (SchedJob.localCopies), which
  /// first takes this long to get ready.
  final int? copyPrepareMs;

  /// Remote test batch that came to a verdict: what of its run was not its
  /// tests (sched_stats.dart SchedRunnerClock).
  int? overheadMs;

  /// Its node's pace, where it tells ([SchedDaemon._notePace]).
  SchedPace? pace;

  /// When it was over; null while it runs.
  int? endedUs;

  /// The processor time it took, as its client measured it.
  int? cpuUsedMs;

  /// Every processor was busy at some time while it ran here.
  bool crowded = false;

  /// Remote: when its slot was ready and its run began; 0 before.
  int ranUs = 0;

  /// How long the slot took to get ready, and whether it had no commit ready
  /// before; null while it is at it and when it was ready already.
  int? prepareMs;
  bool fresh = false;

  /// How long that was expected to take when it started, and whether the slot
  /// was ready for another commit's work then.
  int prepareEstMs = 0;

  /// Remote, and its slot is still getting ready: its [units] are booked, and
  /// go to whoever would be done with them sooner (sched_policy.dart
  /// _Round.placeReclaimed).
  bool get preparing => !local && ranUs == 0 && !killed;

  /// Others have its units and it is being stopped, or gets its slot ready for
  /// whoever comes next ([SchedDaemon._stopTask]): nothing of its job is left
  /// with it.
  bool get givenUp => (killed || preparing) && units.isEmpty;

  /// The commit its slot gets ready for; null for a guest's.
  String? commit;
  RandomAccessFile? slotLock;

  /// The grant lock file this local task's holder takes (`hold`), null
  /// for remote tasks or when it could not be written.
  String? grant;

  /// Local: its holder was seen to have it ([SchedDaemon._endDeaf]).
  bool taken = false;

  /// Remote: the client was told it started (`remoteStarted`); it then
  /// hears how it ended, `remoteDone` or `remoteLost`.
  bool announced = false;
  bool killed = false;

  /// Why the daemon stopped it ([SchedTaskOutcome.cancelled] /
  /// [SchedTaskOutcome.speculativeLost]), journaled as its outcome.
  SchedTaskOutcome? stoppedAs;
  bool get local => node == kSchedLocalNode;

  /// Remote: the trial batch of its node's quarantine (claimed in the
  /// machine's record by [SchedDaemon._start]).
  bool trial = false;

  /// Remote: what its end says of the node is in the machine's record
  /// ([SchedDaemon._noteNodeHealth]); a trial ending without that is let
  /// go when the task finishes.
  bool healthNoted = false;
}

/// A remote node as this daemon drives it. What the machine knows of the
/// node -- probe results, its quarantine, prepare keys it failed -- is the
/// machine's record ([SchedRemoteNodeStore],
/// sched_remote_nodes.dart), shared by every scheduler here: read with
/// [sync], changed only through [update]. The rest is this daemon's.
class _RemoteNode {
  _RemoteNode(this.remote, this.store, {required this.spec}) {
    sync();
  }
  final SchedRemote remote;

  /// worker_guest.sh reuses one target directory per repository on a
  /// cloud machine. A replacement can take the same name between probes.
  final Map<String, ({String key, Object host, int atUs})> guestWarm =
      <String, ({String key, Object host, int atUs})>{};

  Object? get guestHost => switch (remote) {
    final CloudSchedRemote w => w.link.up?.boot,
    final SchedWakeable w when w.there => w,
    _ => null,
  };

  /// Keep a hint at most for the worker's default idle lifetime. Once the
  /// worker leaves or changes, none of the old hints are valid (BUG-6881).
  Set<String> guestWarmAt(int nowUs) {
    if (guestWarm.isEmpty) return const <String>{};
    final Object? host = guestHost;
    const Duration idle = Duration(minutes: 20);
    guestWarm.removeWhere(
      (String _, ({String key, Object host, int atUs}) hint) =>
          hint.host != host || nowUs - hint.atUs >= idle.inMicroseconds,
    );
    return <String>{for (final hint in guestWarm.values) hint.key};
  }

  /// The config entry it was made from ([SchedRemoteEntry.spec]).
  final String spec;

  /// Set once the config no longer says [spec] of it while batches still run
  /// here: it takes no new one and goes with its last
  /// ([SchedDaemon._settleRemotes]).
  _Leaving? leaving;
  final SchedRemoteNodeStore store;
  String get name => remote.name;

  /// The machine's record as last read or written here, and its sequence
  /// number.
  SchedRemoteNodeState _state = SchedRemoteNodeState();
  int _seq = -1;

  /// Reads the machine's record; true when it changed since the last look.
  bool sync() {
    final ({int seq, SchedRemoteNodeState state}) r = store.read();
    if (r.seq == _seq) return false;
    _seq = r.seq;
    _state = r.state;
    return true;
  }

  /// Changes the machine's record (read-modify-write under its lock, so
  /// another scheduler's change is never lost).
  void update(void Function(SchedRemoteNodeState s) change) {
    final ({int seq, SchedRemoteNodeState state}) r = store.update(change);
    _seq = r.seq;
    _state = r.state;
  }

  /// This daemon probes the node now (it holds the probe lock).
  bool probing = false;

  bool get healthy => unhealthyWhy == null;

  /// The machine's verdict -- its last probe's, else its quarantine while
  /// that takes no batch -- else this daemon's own reason
  /// ([SchedRemote.ownWhy], read live: it is no fact of the machine, and
  /// is not known to whichever daemon probes the node).
  String? get unhealthyWhy {
    if (leaving == _Leaving.removed) {
      return 'no longer in the workers config; its running work ends first';
    }
    final SchedQuarantine? q = quarantine;
    return _state.unhealthyWhy ??
        (q != null && q.closed ? q.why : null) ??
        remote.ownWhy;
  }

  /// Nothing on record against it: no infra failure since its last
  /// verdict, no quarantine, no trial out.
  bool get healthClean =>
      _state.infraStreak == 0 &&
      _state.quarantineLevel == 0 &&
      _state.trialBy == null;

  /// The claim of a trial that is out while its scheduler is not [alive].
  String? deadTrialBy(bool Function(String issuer) alive) {
    final String? issuer = schedTrialIssuer(_state.trialBy);
    if (issuer == null ||
        quarantine?.state != SchedQuarantineState.trialOut ||
        alive(issuer)) {
      return null;
    }
    return _state.trialBy;
  }

  /// Its quarantine as of now (sched_remote_nodes.dart), null when none.
  SchedQuarantine? get quarantine =>
      _state.quarantineAt(DateTime.now().microsecondsSinceEpoch);
  String? get flutterVersion => _state.flutterVersion;

  /// A probe result has come back, here or from another scheduler.
  int get probedUs => _state.probedUs;
  int get lastProbeUs => _state.lastProbeUs;

  /// RAM its last probe reported (SchedProbe.memTotalMb): its memory budget
  /// is schedRemoteLimitMb of it -- its share, as this machine's is of its
  /// own, held to what its worker could ever admit.
  int? get memTotalMb => _state.memTotalMb;

  /// SchedNode.ownPlatformOnly, by its last probe.
  bool get ownPlatformOnly => _state.ownPlatformOnly;

  /// The prepare keys it failed recently, as of [nowUs].
  Set<String> cannotPrepareAt(int nowUs) => <String>{
    for (final MapEntry<String, int> e in _state.cannotPrepareUntilUs.entries)
      if (e.value > nowUs) e.key,
  };

  int? get memBudgetMb {
    final int? total = memTotalMb;
    return total == null
        ? null
        : schedRemoteLimitMb(
            total,
            share: remote.memBudgetShare,
            dedicatedMemory: remote.dedicatedMemory,
          );
  }

  /// How much longer everything takes there for how full it is
  /// (SchedProbe.loadMilli, as long as a memory figure counts): at least 1.
  double slowedAt(int nowUs) =>
      nowUs - _state.loadUs > kSchedMemIdleFresh.inMicroseconds
      ? 1
      : math.max(1, (_state.loadMilli ?? 0) / 1000);

  /// What its worker's admission could grant now with no fushi work on the
  /// machine (schedRemoteRoomMb of its last fresh `mem_idle_mb`), null when
  /// it has not said lately (kSchedMemIdleFresh).
  int? memRoomMbAt(int nowUs) {
    final int? idle = _state.memIdleMb;
    final int? limit = memBudgetMb;
    if (idle == null ||
        limit == null ||
        nowUs - _state.memIdleUs > kSchedMemIdleFresh.inMicroseconds) {
      return null;
    }
    return schedRemoteRoomMb(
      idle,
      memTotalMb: memTotalMb,
      limitMb: limit,
      dedicatedMemory: remote.dedicatedMemory,
    );
  }

  /// A cloud heartbeat already reports all executables of the current
  /// machine. Adding an older probe can give it its predecessor's tools.
  /// A batch's evidence overrides even a positive probe (BUG-6880).
  Set<String> get capabilities => <String>{
    ...remote.capabilities,
    if (remote is! CloudSchedRemote) ..._state.exes,
  }.difference(lacking);

  Set<String> get lacking =>
      _state.lackingAt(DateTime.now().microsecondsSinceEpoch);
  String? get exesWhy => _state.exesWhy;
  bool get exesDue =>
      _state.exesWhy == 'not probed yet' ||
      DateTime.now().microsecondsSinceEpoch - _state.exesProbedUs >
          kSchedExeProbeEvery.inMicroseconds;
  final Map<int, int> busyUntilUs = <int, int>{};

  /// Slots that did not get ready within their limit (sched_policy.dart
  /// schedPrepareLimit), until when they rest for it, and how often in a row.
  final Map<int, int> restUntilUs = <int, int>{};
  final Map<int, int> neverReady = <int, int>{};

  /// What a shim worker's last probe said of its installed files
  /// (sched_worker_scripts.dart); when this daemon last asked it to update
  /// them, whether that is under way, and what the last ask came to.
  SchedWorkerScripts? get scripts => _state.scripts;
  int scriptsAskedUs = 0;
  bool updatingScripts = false;
  String? scriptsLastAsk;

  /// Slot -> busy answers in a row (reset once a batch gets the slot):
  /// the backoff's doubling ([kSchedBusyBackoffMaxFactor]).
  final Map<int, int> busyStreak = <int, int>{};

  /// Last time a held slot ([SchedRemote.heldSlots]) ran or was first seen
  /// held: the idle release counts from here.
  final Map<int, int> lastUsedUs = <int, int>{};

  /// The slots another scheduler on this machine uses now (slot -> who;
  /// SchedRemote.inUseElsewhere), read with the foreign local holders
  /// ([SchedDaemon._scanForeign]): placed around like this scheduler's own
  /// running tasks, no backoff.
  Map<int, String> elsewhere = const <int, String>{};
}

/// What becomes of a node whose config entry changed under its work.
enum _Leaving {
  /// The entry is gone: to everything waiting, so is the node.
  removed,

  /// The entry says something else now: a node made from it takes the place.
  /// Until then the slots are busy, not the node unhealthy -- work only this
  /// machine can do waits for the next one.
  replaced,
}

/// Transition layer: one held slot as slot-N.json records it, in the format
/// the old heavy.dart of checkouts not rebased yet reads and writes.
class SchedSlotHolder {
  const SchedSlotHolder({
    required this.slot,
    required this.pid,
    required this.startedAtMs,
    required this.label,
    required this.cwd,
    this.capMb,
    this.kind,
    this.worktree,
  });

  final int slot;
  final int pid;
  final int startedAtMs;
  final String label;
  final String cwd;

  /// The memory the holder booked; null when it recorded none.
  final int? capMb;

  /// The [HeavyKind] name of the run; null when an older tool wrote none.
  final String? kind;

  /// Canonical key of the worktree held exclusively, if any.
  final String? worktree;

  /// What this holder counts against the budget.
  int get bookedMb => capMb ?? kUnknownHolderCapMb;

  Map<String, Object> toJson() => <String, Object>{
    'pid': pid,
    'startedAt': startedAtMs,
    'label': label,
    'cwd': cwd,
    if (capMb != null) 'capMb': capMb!,
    if (kind != null) 'kind': kind!,
    if (worktree != null) 'worktree': worktree!,
  };

  static SchedSlotHolder? fromJson(int slot, Object? json) {
    if (json is! Map) return null;
    final Object? pid = json['pid'];
    final Object? at = json['startedAt'];
    if (pid is! int || at is! int) return null;
    return SchedSlotHolder(
      slot: slot,
      pid: pid,
      startedAtMs: at,
      label: '${json['label'] ?? ''}',
      cwd: '${json['cwd'] ?? ''}',
      capMb: json['capMb'] is int ? json['capMb'] as int : null,
      kind: json['kind'] is String ? json['kind'] as String : null,
      worktree: json['worktree'] is String ? json['worktree'] as String : null,
    );
  }
}

/// Memory of this machine, in MB: free, and held by the processes asked about.
typedef SchedMemory = ({int freeMb, int heldMb});
typedef SchedMemoryProbe = SchedMemory? Function(Set<int> holders);

/// What has to stay free beside all that is booked.
const int kSchedMemoryFloorMb = 512;

class _Foreign {
  const _Foreign(this.slot, this.mb, this.label, this.pid, {this.worktree});
  final int slot;
  final int mb;
  final String label;
  final int pid;
  final SchedWorktree? worktree;
}

class SchedDaemon {
  SchedDaemon({
    required Directory stateDir,
    Directory? heavyDir,
    Map<String, String>? environment,
    this.place = schedPlace,
    this.eta = schedEta,
    SchedRemotesFn? remotes,
    SchedResources? resources,
    SchedLocalExesFn? localExecutables,
    SchedOfficialScriptsFn? officialScripts,
    int? localSlots,
    int? localBudgetMb,
    bool budgetUnlimited = false,
    SchedMemoryProbe? memoryProbe,
    int? cores,
    int? Function()? cpuBusy,
    int? compileThreads,
    SchedJobserverFn? jobserver,
    this.compat = true,
    this.drivesRemotes = true,
    bool released = true,
    this.hash = 'dev',
    this.idleExit = kSchedIdleExit,
    this.probeEvery = kSchedProbeEvery,
    this.remoteIdleRelease = kSchedRemoteIdleRelease,
    this.scanEvery = kSchedForeignScanEvery,
    this.busyBackoff = kSchedBusyBackoff,
    this.prepareLeast = kSchedPrepareLeast,
    this.unitsWhenReady = schedUnitsWhenReady,
    this.quarantineFor = kSchedQuarantineFor,
    this.stalledFor = kSchedStalledFor,
    this.congestedFor = kSchedCongestedFor,
    this.healthEvery = kSchedHealthEvery,
    SchedHealthSend? healthSend,
    this.grantTaken = kSchedGrantTaken,
    this.onLog,
    String? Function()? stepProcessesWhy,
    SchedAutoGateFn? autoGate,
    DateTime Function()? clock,
  }) : // Checked first, before any initializer below reads under it (the
       // kept worker files): never relative, the daemon's working directory
       // is no checkout and no caller's (sched_launch.dart
       // kSchedResourceFiles).
       stateDir = _absoluteStateDir(stateDir),
       heavyDir = heavyDir ?? stateDir.parent,
       released = released && drivesRemotes,
       _stepsWhy = stepProcessesWhy ?? stepProcessesUnavailable,
       _autoGateOf = autoGate,
       _clock = clock ?? DateTime.now,
       env = <String, String>{
         ...environment ?? Platform.environment,
         'FUSHI_HEAVY_DIR': (heavyDir ?? stateDir.parent).path,
       },
       launchEnv = Map<String, String>.unmodifiable(
         environment ?? Platform.environment,
       ),
       _workerFiles = SchedWorkerFilesBox(
         files: SchedWorkerFiles.load(_keptWorkerFiles(stateDir)),
         why: 'not read yet',
       ),
       _remotesOf = _remotesSource(
         remotes,
         resources,
         heavyDir ?? stateDir.parent,
       ),
       // Only a real daemon (its resources loaded) goes to the network for
       // develop's worker scripts; one with injected remotes is told how.
       _healthSendOf = healthSend,
       officialScripts =
           officialScripts ??
           (resources == null
               ? null
               : () => schedFetchOfficialScripts(
                   tempParent: Directory('${stateDir.path}/worker-scripts'),
                 )),
       localExecutables =
           localExecutables ??
           (() => schedProbeLocalExecutables(environment: environment)) {
    attended = !isSessionMachine(launchEnv);
    final MemorySnapshot? memory = readMemorySnapshot();
    slots = localSlots ?? heavySlotCount(memory, env);
    budgetMb = budgetUnlimited
        ? null
        : localBudgetMb ?? heavyBudgetMb(memory, env);
    // A budget somebody set is theirs to answer for.
    _memoryProbe =
        memoryProbe ??
        (budgetUnlimited ||
                localBudgetMb != null ||
                (env['FUSHI_HEAVY_BUDGET_MB'] ?? '').isNotEmpty
            ? null
            : _readMemory);
    // Of a budget that is given the processors are no part unless they are.
    cpuCores =
        cores ??
        (budgetUnlimited || localBudgetMb != null
            ? null
            : Platform.numberOfProcessors);
    _cpuLook = cpuBusy != null
        ? ((int booked) => switch (cpuBusy()) {
            final int busy => (busy: busy, others: math.max(0, busy - booked)),
            null => null,
          })
        : cores != null || cpuCores == null
        ? null
        : SchedCpuMeter(cpuCores!).look;
    _compile = SchedCompilePool(
      threads: compileThreads ?? Platform.numberOfProcessors,
      heavyDir: this.heavyDir,
      stateDir: this.stateDir,
      tag: _issuer,
      open: jobserver,
      log: _log,
    );
  }

  /// The memory that is free on this machine and what its heavy runs hold of
  /// the rest; null: not looked at.
  late final SchedMemoryProbe? _memoryProbe;

  static SchedMemory? _readMemory(Set<int> holders) {
    final int? free = readMemorySnapshot()?.availPhysMb;
    final int? held = free == null ? null : processTreesMb(holders);
    return held == null ? null : (freeMb: free!, heldMb: held);
  }

  /// What of [budgetMb] everything else on this machine has taken: the budget
  /// is a share of its RAM, for a machine that has the rest to itself. It is
  /// booked like another scheduler's run. 2026-12-31: 24 waiting clients held
  /// 6 of 13.4 GB, the budget said 12 were there, and the kernel ended the
  /// compiler of the run that was let in on them, five times.
  int _othersMb = 0;

  void _lookAtMemory({bool kick = true}) {
    final int? budget = budgetMb;
    final SchedMemoryProbe? probe = _memoryProbe;
    if (budget == null || probe == null) return;
    if (_jobs.isEmpty && _othersMb == 0) return;
    final SchedMemory? m = probe(<int>{
      for (final _Task t in _tasks.values)
        if (t.local) ?_jobs[t.job]?.session.pid,
      for (final _Foreign f in _foreign)
        if (f.pid > 0) f.pid,
    });
    if (m == null) return;
    // In steps: a few MB more or less are no news.
    final int others =
        math.max(0, budget - (m.freeMb + m.heldMb - kSchedMemoryFloorMb)) ~/
        256 *
        256;
    if (others == _othersMb) return;
    final bool more = others < _othersMb;
    _othersMb = others;
    if (_jobs.values.any((_Job j) => j.localAllowed && j.pending.isNotEmpty)) {
      _event(
        'memory',
        '$others of $budget MB taken by what is no scheduled run '
            '(${m.freeMb} free, ${m.heldMb} in runs)',
      );
    }
    if (more && kick) _kick();
  }

  /// One line of daemon.log for whoever looks for trouble there: `event <kind>
  /// <what>`.
  void _event(String kind, String what) => _log('event $kind $what');

  /// This machine's compiler threads, for all that compiles here.
  late final SchedCompilePool _compile;
  Timer? _compileTimer;
  bool _compileFree = false;

  /// Whether a compile waits to start.
  bool get _compileWaits => _jobs.values.any(
    (_Job j) =>
        !j.ended &&
        j.localAllowed &&
        j.pending.isNotEmpty &&
        (j.compile?.waits ?? false),
  );

  /// [schedCompileNeed] as of the last round: what changes it kicks one.
  int _compileNeed = 0;

  /// Moves the threads as long as anything compiles or waits for them
  /// ([SchedCompilePool.tick]).
  void _tendCompiles() {
    if (_stopped || _compileNeed == 0 && !_compile.active) {
      _compileTimer?.cancel();
      _compileTimer = null;
      return;
    }
    final Duration every = _compileNeed > 0
        ? kSchedCompileWaitTick
        : kSchedCompileTick;
    _compileTimer?.cancel();
    _compileTimer = Timer(
      every,
      () => _guard('compile threads', () {
        _compileTimer = null;
        final bool free = _compile.tick(need: _compileNeed);
        // Enough that stay free are no reason to look again: what ends is.
        if (free && !_compileFree) _kick();
        _compileFree = free;
        _tendCompiles();
      }),
    );
  }

  final Directory stateDir;
  final Directory heavyDir;

  /// [SchedNode.attended] of this machine.
  late final bool attended;

  /// The daemon's own environment: [launchEnv] with FUSHI_HEAVY_DIR naming
  /// [heavyDir], the state it serves.
  final Map<String, String> env;

  /// The environment the daemon was started with, without the
  /// FUSHI_HEAVY_DIR [env] adds. What a process it starts on nobody's
  /// behalf begins from -- the automatic gate runs ([autoGate]): with [env]
  /// the tools of a gated PR from before generation 93 take the shared
  /// scheduler for theirs whatever they are (sched_launch.dart schedScope,
  /// sched_auto_gate.dart autoGateEnvironment). One the launcher itself
  /// was given stays: then every client here shares that state anyway.
  final Map<String, String> launchEnv;
  final SchedPlaceFn place;

  final SchedEtaFn eta;

  /// Where [remotes] comes from, decided (and refused) at construction:
  /// injected, or the real nodes over [_workerFiles] and [remoteClaims].
  final SchedRemotesFn Function(
    SchedWorkerFilesBox files,
    SchedRemoteClaims claims,
    void Function(String line) log,
  )
  _remotesOf;

  /// This machine's record of which scheduler uses which remote slot
  /// (sched_remote_claims.dart), under the heavy directory every scheduler
  /// here shares, like the grant and slot files.
  late final SchedRemoteClaims remoteClaims = SchedRemoteClaims(
    Directory('${heavyDir.path}/$kSchedRemoteSlotsDir'),
    owner: 'scheduler pid $pid (${stateDir.path.replaceAll(r'\', '/')})',
  );

  /// The remote nodes of a workers config: injected, or the real ones with
  /// the loaded resources and [_workerFiles]. Late only because
  /// [_workerFiles] is made in the same initializer list; whether there is
  /// a source at all was settled by the constructor ([_remotesSource]).
  late final SchedRemotesFn remotes = _remotesOf(
    _workerFiles,
    remoteClaims,
    _log,
  );

  /// Probes this machine's host executables once, at [start].
  final SchedLocalExesFn localExecutables;

  /// Reads develop's worker files: their version, which shim workers that
  /// allow it are brought to, and the files themselves, which trusted
  /// workers are given (sched_worker_scripts.dart); null: never.
  final SchedOfficialScriptsFn? officialScripts;

  /// develop's worker files as this daemon has them (kept under
  /// [_keptWorkerFiles] across restarts); what trusted workers run.
  final SchedWorkerFilesBox _workerFiles;

  static Directory _keptWorkerFiles(Directory stateDir) =>
      Directory('${stateDir.path}/worker-scripts/kept');
  String? _officialScripts;
  String? _officialScriptsWhy = 'not checked yet';
  int _officialCheckedUs = 0;
  bool _officialChecking = false;

  /// [stateDir], refused unless absolute.
  static Directory _absoluteStateDir(Directory stateDir) {
    if (!stateDir.isAbsolute) {
      throw ArgumentError.value(stateDir.path, 'stateDir', 'not absolute');
    }
    return stateDir;
  }

  /// The injected [remotes], or the real remote nodes
  /// ([createSchedRemotes]) with the daemon's loaded [resources]; having neither
  /// is refused here, when the daemon is made, not at its first remote use.
  static SchedRemotesFn Function(
    SchedWorkerFilesBox files,
    SchedRemoteClaims claims,
    void Function(String line) log,
  )
  _remotesSource(
    SchedRemotesFn? remotes,
    SchedResources? resources,
    Directory heavyDir,
  ) {
    if (remotes != null) {
      return (SchedWorkerFilesBox _, SchedRemoteClaims _, _) => remotes;
    }
    if (resources == null) {
      throw ArgumentError(
        'SchedDaemon needs resources (SchedResources.load) unless remotes '
        'are injected',
      );
    }
    // One trigger pool survives config refreshes and changes to the
    // slot count. Existing and newly added nodes share its cooldowns.
    final SchedClaudeAccounts accounts = SchedClaudeAccounts(
      Directory('${heavyDir.path}/cloud'),
    );
    // Every scheduler of this machine keeps them in one place, like the slot
    // records.
    final SchedBatchLogs batchLogs = SchedBatchLogs(
      Directory('${heavyDir.path}/$kSchedBatchLogsDir'),
    );
    return (
      SchedWorkerFilesBox box,
      SchedRemoteClaims claims,
      void Function(String line) log,
    ) =>
        (String path) => <SchedRemoteEntry>[
          ...createSchedRemotes(
            path,
            slotScript: resources.slotScript,
            workerFiles: () => box.read(),
            claims: claims,
            batchLogs: batchLogs,
          ),
          ...createCloudRemotes(
            path,
            claudeAccounts: accounts,
            log: log,
            stateDir: heavyDir,
            slotScript: resources.slotScript,
            workerFiles: () => box.read(),
            claims: claims,
            batchLogs: batchLogs,
          ),
        ];
  }

  /// Hold slot-N.lock for local grants and count other holders (the
  /// transition layer, see the file comment).
  final bool compat;

  /// Whether this daemon sends work to other machines: the machine's
  /// shared daemon does; a private one (sched_launch.dart schedScope,
  /// `serve --private`) never does -- it runs its checkout's work here only
  /// and leaves every other machine to the shared daemon, to whose queue
  /// its checkout's clients hand their jobs that may go elsewhere
  /// (sched_client.dart, kSchedDelegatePurpose). It still lists the
  /// configured remote nodes, so a unit only another machine can run is
  /// told so (barred, [kSchedPrivateRemoteWhy]) instead of looking as if no
  /// machine had its platform. 2026-12-08 (BUG-5969 survey): a private
  /// daemon's full dist_test held a 12 GB slot of self-linux outside the
  /// shared queue's fair order.
  final bool drivesRemotes;

  /// The machine's shared daemon, whose launcher showed that this is the
  /// released code or that its state is nobody else's (sched_launch.dart
  /// SchedScope.leads). It makes room for nothing else ([_mayRetireFor]).
  final bool released;
  final String hash;
  final Duration idleExit;

  final SchedAutoGateFn? _autoGateOf;

  /// The automatic gate claims of open pull requests
  /// (sched_auto_gate.dart): the machine's shared daemon only -- a private
  /// one serves one checkout under development and claims nothing. Off
  /// until a workers config with `"autoGate"` is read ([_readAutoGate]).
  late final SchedAutoGate? autoGate = !drivesRemotes
      ? null
      : (_autoGateOf ??
            ({
              required Directory logDir,
              required bool Function() idleCapacity,
              required void Function(String line) log,
              required Map<String, String> environment,
            }) => SchedAutoGate(
              logDir: logDir,
              idleCapacity: idleCapacity,
              log: log,
              environment: environment,
            ))(
          logDir: Directory('${stateDir.path}/auto-gate'),
          idleCapacity: _idleCapacity,
          log: _log,
          environment: launchEnv,
        );

  /// The automatic runs are assistance on the cloud machines
  /// ([_readAutoGate]).
  bool _cloudAssist = false;

  /// Nothing waits for a slot and some node has one free: the moment an
  /// automatic gate run of an ordinary pull request may start without
  /// taking anything from a dev session (sched_auto_gate.dart).
  bool _idleCapacity() {
    if (_retiring || _stopped) return false;
    if (_cloudAssist) {
      // Their time, not this machine's, however busy it is: only work that
      // one of them could take keeps them. What waits for this machine alone
      // (a build, a suite only Windows runs) does not.
      final List<SchedJob> waiting = <SchedJob>[
        for (final _Job j in _jobs.values)
          if (!j.ended &&
              !j.doneSent &&
              j.pending.isNotEmpty &&
              j.cloudOk &&
              j.remoteAllowed)
            _jobView(j),
      ];
      if (waiting.isEmpty) return true;
      final List<SchedNode> nodes = _nodes(_nowUs);
      return !nodes.any(
        (SchedNode n) =>
            n.cloud &&
            schedWaitingFor(n, waiting, nodes: nodes) > Duration.zero,
      );
    }
    if (_jobs.values.any(
      (_Job j) => !j.ended && !j.doneSent && j.pending.isNotEmpty,
    )) {
      return false;
    }
    final int heavyHere =
        _tasks.values
            .where((_Task t) => t.local && t.slot < kLightSlotBase)
            .length +
        _foreign.where((_Foreign f) => f.slot < kLightSlotBase).length;
    if (heavyHere < slots) return true;
    return _remotes.values.any(
      (_RemoteNode n) =>
          n.healthy &&
          n.leaving == null &&
          _tasks.values.where((_Task t) => t.node == n.name).length <
              n.remote.slots,
    );
  }

  /// How the cloud providers stand ([_lookAtClouds]).
  late final SchedCloudStandings _clouds = SchedCloudStandings(heavyDir);

  /// The nodes of a cloud provider that the config still has.
  Iterable<(_RemoteNode, SchedWakeable)> _cloudNodes(
    SchedCloudProvider p,
  ) sync* {
    for (final _RemoteNode n in _remotes.values) {
      if (n.leaving == _Leaving.removed) continue;
      if (n.remote case final SchedWakeable w
          when SchedCloudProvider.ofNode(n.name) == p) {
        yield (n, w);
      }
    }
  }

  /// Actual machines still on offer after asking the primary provider.
  /// Read once per wake round, never once per unit or policy snapshot.
  Set<String>? _spare;

  /// Why the machines of cloud provider [p] are a reserve not needed now;
  /// null when they are to be asked for as the work needs them. Not of one
  /// that is up or on its way: that takes work ([_nodes]).
  String? _reserveWhy(SchedCloudProvider p) =>
      schedCloudMayUse(
        p,
        have: <SchedCloudProvider>{
          for (final SchedCloudProvider q in SchedCloudProvider.values)
            if (_cloudNodes(q).isNotEmpty) q,
        },
        out: _clouds.out,
        short: _clouds.short,
      )
      ? null
      : 'in reserve: ${p.standsInFor!.name} is not out, and enough';

  /// Takes in what is known of the cloud machines now. An outage that began
  /// or ended moves the work: whom to ask for, where to place, how many runs
  /// of assistance.
  void _lookAtClouds({bool refreshOutages = false}) {
    if (!drivesRemotes) return;
    final int nowMs = _nowMs;
    bool turned = false;
    for (final SchedCloudProvider p in SchedCloudProvider.values) {
      final List<(_RemoteNode, SchedWakeable)> all = _cloudNodes(p).toList();
      final List<(_RemoteNode, SchedWakeable)> up =
          <(_RemoteNode, SchedWakeable)>[
            for (final (_RemoteNode, SchedWakeable) c in all)
              if (c.$1.healthy && c.$2.there) c,
          ];
      // Recovery is visible on every tick. Only a wake result or a new
      // round of probes needs to reread the files for a newer reason for
      // an ongoing outage (BUG-6884).
      if (!refreshOutages && up.isEmpty && _clouds.of(p).outage != null) {
        continue;
      }
      if (!_clouds.see(p, <SchedCloudSight>[
        for (final (_RemoteNode n, SchedWakeable w) in up.isEmpty ? all : up)
          (
            node: n.name,
            healthy: n.healthy,
            there: w.there,
            arriving: w.arriving != null,
            askable: w.askable,
            missed: w.missed,
          ),
      ], nowMs: nowMs)) {
        continue;
      }
      turned = true;
      final SchedCloudOutage? outage = _clouds.of(p).outage;
      _log(
        'cloud ${p.name}: '
        '${outage == null ? 'there again' : 'out (${outage.why})'}',
      );
    }
    _keepClouds(turned: turned);
  }

  void _keepClouds({required bool turned}) {
    // One that leaves has a successor that goes by its own eyes.
    if (!_retiring) {
      try {
        _clouds.save();
      } on FileSystemException catch (e) {
        _log('keeping how the cloud providers stand: $e');
      }
    }
    if (!turned) return;
    _readAutoGate();
    _workCame = true;
    _kick();
  }

  /// Check every reserve machine: their capabilities, prepare failures and
  /// the jobs naming them can differ even within one provider (BUG-6880).
  void _lookAtShortage(SchedCloudProvider front, {SchedWorld? world}) {
    if (_clouds.of(front).outage != null) return;
    final List<(_RemoteNode, SchedWakeable)> all = _cloudNodes(front).toList();
    String? why;
    if (world != null &&
        all.isNotEmpty &&
        world.nodes.any(
          (SchedNode n) =>
              n.cloud &&
              SchedCloudProvider.ofNode(n.name)?.standsInFor == front &&
              schedFallsShort(
                world,
                n,
                startMs: (_remotes[n.name]!.remote as SchedWakeable)
                    .start
                    .inMilliseconds,
                more: <String, int>{
                  for (final (_RemoteNode o, SchedWakeable w) in _cloudNodes(
                    SchedCloudProvider.ofNode(n.name)!,
                  ))
                    if (o.leaving == null && !o.healthy && w.arriving == null)
                      if (w.askable) o.name: w.start.inMilliseconds,
                },
                extras: _extras(),
                eta: _etaOf,
              ),
        )) {
      final List<SchedNode> active = <SchedNode>[
        for (final SchedNode n in world.nodes)
          if (n.cloud &&
              SchedCloudProvider.ofNode(n.name) == front &&
              (n.healthy || n.arrivingMs != null))
            n,
      ];
      int ms = 0;
      for (final SchedJob j in world.jobs) {
        for (final SchedUnit u in j.pending) {
          if (active.any(
            (SchedNode n) => schedWouldTake(j, u, n, nodes: world.nodes),
          )) {
            ms += u.weightMs;
          }
        }
      }
      why =
          '${active.length} of ${all.length} machine(s) in use or on their way, '
          'no other for this work, ${Duration(milliseconds: ms).inMinutes} min '
          'of work waiting';
    }
    if (!_clouds.lack(front, why, nowMs: _nowMs)) return;
    final SchedCloudShort? short = _clouds.of(front).short;
    _log(
      'cloud ${front.name}: '
      '${short == null ? 'enough again' : 'too few (${short.why})'}',
    );
    _keepClouds(turned: true);
  }

  /// A line for each cloud provider there are nodes of.
  List<String> _cloudLines() => <String>[
    for (final SchedCloudProvider p in SchedCloudProvider.values)
      if (_cloudNodes(p).isNotEmpty)
        'cloud ${p.name}: ${_cloudText(p)}, '
            '${_cloudNodes(p).where(((_RemoteNode, SchedWakeable) c) => c.$1.healthy && c.$2.there).length}'
            '/${_cloudNodes(p).length} machine(s) up',
    if (_cloudNodes(SchedCloudProvider.claude).firstOrNull?.$2
        case CloudSchedRemote(accounts: final accounts?))
      'Claude accounts: ${accounts.summary}',
  ];

  String _cloudText(SchedCloudProvider p) {
    final String? reserve = _reserveWhy(p);
    if (reserve != null) return reserve;
    final SchedCloudProvider? front = p.standsInFor;
    final SchedCloudOutage? outage = _clouds.of(p).outage;
    final String out = outage == null
        ? ''
        : 'out for '
              '${(_nowMs - outage.sinceMs) ~/ Duration.millisecondsPerMinute} min '
              '(${outage.why})';
    if (front == null || _cloudNodes(front).isEmpty) {
      return outage == null ? 'in use' : out;
    }
    final SchedCloudOutage? stead = _clouds.of(front).outage;
    return '${stead == null ? 'helping' : 'standing in for'} ${front.name} '
        '${stead == null ? 'out ' : ''}'
        '(${stead?.why ?? _clouds.of(front).short?.why})'
        '${out.isEmpty ? '' : ', $out'}';
  }

  /// Reads the workers config's `"autoGate"`.
  void _readAutoGate() {
    final SchedAutoGate? gate = autoGate;
    final String? path = _configPath;
    if (gate == null || path == null) return;
    AutoGateConfig config;
    try {
      final bool cloud = schedCloudCounts(path);
      final int machines = schedCloudReadyNodeNames(
        path,
        out: _clouds.out,
        short: _clouds.short,
      ).length;
      config = AutoGateConfig.read(
        jsonDecode(File(path).readAsStringSync()),
        configPath: path,
        cloudCounts: cloud,
        assistRuns: cloud ? schedAssistRuns(machines) : kAutoGateMaxRunning,
      );
      _cloudAssist = cloud && config.assistOnly;
    } on Object catch (e) {
      // Unreadable for a moment (an editor replacing it) or for good: off,
      // and the next change of the file is read again.
      config = AutoGateConfig.off('workers config $path: $e');
    }
    gate.configure(config);
  }

  final Duration probeEvery;
  final Duration remoteIdleRelease;
  final Duration scanEvery;
  final Duration busyBackoff;

  /// The least a slot has to get ready (sched_policy.dart schedPrepareLimit).
  final Duration prepareLeast;
  final SchedUnitsWhenReadyFn unitsWhenReady;
  final Duration stalledFor;
  final Duration congestedFor;

  /// [kSchedHealthEvery]; tests shorten it.
  final Duration healthEvery;
  final SchedHealthSend? _healthSendOf;

  /// [kSchedGrantTaken]; tests shorten it.
  final Duration grantTaken;

  /// The first quarantine's rest of a node whose batches keep failing
  /// (sched_remote_nodes.dart kSchedQuarantineFor; tests shorten it).
  final Duration quarantineFor;

  /// Also gets every daemon.log line (tests).
  final void Function(String line)? onLog;

  late final int slots;
  late final int? budgetMb;
  late final DistPlatform platform = distHostPlatform();

  /// What time it is for everything that is planned by (tests move it).
  final DateTime Function() _clock;

  ServerSocket? _server;
  RandomAccessFile? _daemonLock;

  /// Held from start to the end of shutdown (through a retire): while it is
  /// held, a grant file of this daemon that nobody has locked yet is a
  /// grant on its way to its holder, which any other daemon counts as held
  /// ([_readForeign]). 2026-11-30 (review of #4694): an unlocked grant read
  /// as "its holder let go", so between the grant message and the client's
  /// lock a retiring daemon's successor deleted it and booked the capacity
  /// again; only the transition layer's slot files covered that.
  RandomAccessFile? _aliveLock;

  /// `grant-<pid>x<token>.alive`: [_aliveLock]'s file.
  String get _aliveName =>
      '${_grantTag.substring(0, _grantTag.length - 1)}$kSchedGrantAliveSuffix';
  late final String token = schedNewToken();
  final Completer<void> _done = Completer<void>();
  final int _startedUs = DateTime.now().microsecondsSinceEpoch;

  /// Why this machine cannot start step processes (test_flow/
  /// step_processes.dart stepProcessesUnavailable; tests hand in their
  /// own), said at start and in every status.
  final String? Function() _stepsWhy;
  bool _retiring = false;
  bool _stopped = false;
  bool _kickQueued = false;
  int _sessionSeq = 0;
  int _taskSeq = 0;
  int? _idleSinceUs;
  Timer? _tick;
  Timer? _probeTimer;

  final Map<String, _Session> _sessions = <String, _Session>{};
  final Map<String, _Job> _jobs = <String, _Job>{};

  /// Where each prepare key ([_Job.prepareKey]) was seen prepared: the
  /// remote nodes that got ready for one of its jobs, and this machine
  /// ([kSchedLocalNode]) when one of its batches came to a verdict here.
  /// A failed prepare is the snapshot's (its dependencies, its build
  /// files) until this says the same key prepares elsewhere: only then is
  /// it the node's ([_remoteFailed]). The newest [kSchedPreparedKeysKept]
  /// keys are kept.
  final Map<String, Set<String>> _preparedOn = <String, Set<String>>{};
  final Map<String, _Task> _tasks = <String, _Task>{};
  final Map<String, _RemoteNode> _remotes = <String, _RemoteNode>{};

  /// This machine's capabilities: the configured ones of the workers
  /// config's `kind: local` entry and the host executables found at start.
  Set<String> _localConfigured = const <String>{};
  Set<String> _localExes = const <String>{};
  Set<String> get _localCaps => <String>{
    ..._localConfigured, ..._localExes,
    // Remote owners opt in only after verifying access in the worker session.
    if (platform == DistPlatform.windows) kDistRestartManager,
  };
  String? _configPath;
  String? _configStamp;

  /// The remote nodes the config asks for, by name, as last read;
  /// [_remotes] is brought to it by [_settleRemotes].
  Map<String, SchedRemoteEntry> _wantedRemotes = <String, SchedRemoteEntry>{};
  final Map<String, Map<SchedJobKind, DistSpeed>> _speeds =
      <String, Map<SchedJobKind, DistSpeed>>{};

  /// Remote node ([schedMeasuredAs]: the cloud machines together) -> the
  /// overheads of its last test batches, oldest first ([schedOverheadMs]).
  /// Read back from the journal at start.
  final Map<String, List<int>> _overheads = <String, List<int>>{};

  /// The same, of what a test batch was at before its first test
  /// ([SchedNode.loadMs]).
  final Map<String, List<int>> _loads = <String, List<int>>{};

  /// The same for how long its slots took to get ready for another commit,
  /// and from nothing (BUG-6450).
  final Map<String, List<int>> _prepares = <String, List<int>>{};
  final Map<String, List<int>> _freshPrepares = <String, List<int>>{};
  Map<String, Duration> _typical = const <String, Duration>{};
  int _typicalReadUs = 0;

  /// Slot index -> lock file of the local grants (transition layer).
  final Map<int, RandomAccessFile> _heldSlots = <int, RandomAccessFile>{};
  List<_Foreign> _foreign = const <_Foreign>[];

  /// Port the daemon listens on (after [start]).
  int get port => _server!.port;

  /// Completes once the daemon has shut down.
  Future<void> get done => _done.future;
  bool get retiring => _retiring;

  int get _nowUs => _clock().microsecondsSinceEpoch;
  int get _nowMs => _clock().millisecondsSinceEpoch;

  // ---------------------------------------------------------------- startup

  /// Takes daemon.lock (throws [SchedDaemonLocked] when another daemon has
  /// it), listens on a loopback port and publishes endpoint.json.
  Future<void> start() async {
    stateDir.createSync(recursive: true);
    final File lockFile = File('${stateDir.path}/daemon.lock');
    final String key = schedLockKey(lockFile);
    if (schedProcessLocks.containsKey(key)) {
      throw SchedDaemonLocked(lockFile.path);
    }
    final RandomAccessFile? lock = schedTryLock(lockFile);
    if (lock == null) throw SchedDaemonLocked(lockFile.path);
    _daemonLock = lock;
    schedProcessLocks[key] = this;
    _loadPeaks();
    try {
      lock.truncateSync(0);
      lock.writeStringSync('$pid\n');
      lock.flushSync();
    } on FileSystemException {
      // Diagnostics only: the lock is what counts.
    }
    // Made and locked under admission.lock, where the scan that deletes
    // unheld .alive files runs: else a scan could delete it between its
    // creation and its lock (this daemon would hold a lock on a deleted
    // file nobody sees) or hold it in a probe while this lock is tried
    // (review of #4694).
    final File alive = File('${heavyDir.path}/$_aliveName');
    final RandomAccessFile? aliveLock = _underAdmission(
      () => schedTryLock(alive),
    );
    if (aliveLock == null) {
      // pid and token are this process's, and no scan probes it now.
      throw StateError('${alive.path} is held by someone else');
    }
    _aliveLock = aliveLock;
    schedProcessLocks[schedLockKey(alive)] = this;
    schedClearJobservers(
      Directory('${stateDir.path}/jobs'),
      (String issuer) =>
          _issuerAlive('$kSchedGrantFilePrefix$issuer$kSchedGrantAliveSuffix'),
    );
    // Before any client is served: a unit that needs one of them must not
    // meet a local node that has not looked yet (it would be judged never
    // placeable here).
    _localExes = await localExecutables();
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_accept, onError: (Object e) => _log('accept: $e'));
    SchedEndpoint(
      port: _server!.port,
      pid: pid,
      proto: kSchedProtocol,
      generation: kSchedGeneration,
      token: token,
      hash: hash,
      released: released,
    ).write(stateDir);
    _log(
      'started: pid $pid port ${_server!.port} proto $kSchedProtocol '
      'gen $kSchedGeneration hash $hash; local slots $slots, budget '
      '${budgetMb ?? '-'} MB, compat ${compat ? 'on' : 'off'}, in a job: '
      '${schedInJob() ? 'yes' : 'no'}; host executables '
      '${_localExes.isEmpty ? 'none' : (_localExes.toList()..sort()).join(',')}',
    );
    final String? noSteps = schedNoStepsLine(_stepsWhy());
    if (noSteps != null) _log(noSteps);
    _readTypical();
    final String? fromEnv = env['FUSHI_DIST_CONFIG'];
    if (fromEnv != null && fromEnv.isNotEmpty) _useConfig(fromEnv);
    _scanForeign();
    _guard('health', _openHealth);
    _tick = Timer.periodic(scanEvery, (_) => _guard('tick', _onTick));
  }

  /// Stops at once: sessions are closed (their work cancelled), remote
  /// slots released, locks let go.
  Future<void> stop() => _shutdown('stopped');

  // ---------------------------------------------------------------- logging

  void _log(String line) {
    final String text = '${DateTime.now().toIso8601String()} $line';
    onLog?.call(text);
    try {
      appendBoundedLog(
        File('${stateDir.path}/daemon.log'),
        '$text\n',
        maxBytes: kSchedLogMaxBytes,
      );
    } on FileSystemException {
      // The log is diagnostics; the daemon keeps working without it.
    }
  }

  /// What every daemon of this machine learned about the remote nodes
  /// (sched_peaks.dart): [_peaks] and [_pastCap] are its view, rebuilt
  /// whenever the file changed ([_refreshPeaks]).
  late final SchedPeakStore _peakStore = SchedPeakStore(heavyDir);

  /// Remote node ([schedMeasuredAs]) -> memory key (SchedJob.memKey) -> peaks its worker
  /// reported with each batch's size, oldest first ([_peakStore]): what a
  /// batch under that key books there ([SchedNode.measuredMb],
  /// schedMeasuredBookMb over the newest of all sizes), and what a test
  /// batch of a given size needs there ([_batchMeasuredOn]). Kept to
  /// [kSchedPeakSamplesKept], so a size class has samples of its own.
  final Map<String, Map<String, List<SchedPeakSample>>> _peaks =
      <String, Map<String, List<SchedPeakSample>>>{};

  /// Remote node -> memory key -> the most a batch under that key had
  /// reached when its worker ended it at its ceiling there (DIST_MEM_CAP_MB,
  /// at most the node's budget), or the machine's OOM killer did: one such end is a measurement past what
  /// the node can give, so the key needs at least that there from then on
  /// and, past the node's budget, cannot run there ([_measuredOn]) --
  /// without five samples first, every one of them a batch run into the
  /// ceiling. Only for keys of a fixed shape (schedMemKeyFixedShape): a test
  /// batch's size varies, and one fat batch must not bar every batch of
  /// its kind from the node.
  final Map<String, Map<String, int>> _pastCap = <String, Map<String, int>>{};

  /// Starts the machine's measurement file from the journals the daemons
  /// kept before it existed (this one's, the shared daemon's, every private
  /// one's), then reads it.
  void _loadPeaks() {
    final Set<String> seen = <String>{};
    final List<File> journals = <File>[
      File('${stateDir.path}/tasks.jsonl'),
      ...schedJournals(heavyDir),
    ].where((File f) => seen.add(f.absolute.path)).toList();
    _paces = schedReadPaces(
      journals,
      since: DateTime.now().subtract(kSchedMeasuredWindow),
    );
    _peakStore.seed(journals, window: kSchedMeasuredWindow);
    _spent.addAll(
      readSchedAccounts(<File>[
        journals.first,
      ], since: DateTime.now().subtract(kSchedAccountWindow)),
    );
    _refreshPeaks();
    // Only the daemon that writes this journal sends batches elsewhere.
    for (final SchedTaskRecord r in readSchedTasks(
      journals.first,
      since: DateTime.now().subtract(kSchedMeasuredWindow),
    )) {
      if (r.outcome != SchedTaskOutcome.reclaimed) {
        _noteCloudUse(r.node, r.startedUs, r.endedUs);
      }
      if (r.overheadMs case final int ms) _noteMs(_overheads, r.node, ms);
      if (r.prepareMs case final int ms) {
        _noteMs(r.fresh ? _freshPrepares : _prepares, r.node, ms);
      }
      if (r.kind == SchedJobKind.analyze.name &&
          (r.outcome == SchedTaskOutcome.ok ||
              r.outcome == SchedTaskOutcome.red)) {
        (_analyzeRuns[r.memKey] ??= <int>[]).add(
          (r.endedUs - r.startedUs) ~/ 1000,
        );
      }
      if ((r.units, r.spawnUnits) case (final int all, final int spawning)) {
        _noteClassRuns(r.node, (
          atUs: r.endedUs,
          spawning: spawning,
          plain: all - spawning,
        ));
      }
    }
  }

  /// Rebuilds [_peaks] / [_pastCap] when another daemon (or this one)
  /// recorded something since the last look.
  void _refreshPeaks() {
    final List<SchedPeak>? all = _peakStore.readIfChanged(
      window: kSchedMeasuredWindow,
    );
    if (all == null) return;
    _peaks.clear();
    _pastCap.clear();
    for (final SchedPeak p in all) {
      _notePeak(
        p.node,
        p.memKey,
        p.peakMb,
        units: p.units,
        overCap: p.overCapMb != null,
      );
    }
  }

  void _notePeak(
    String node,
    String key,
    int peakMb, {
    int? units,
    bool overCap = false,
  }) {
    final List<SchedPeakSample> peaks =
        (_peaks[schedMeasuredAs(node)] ??=
                <String, List<SchedPeakSample>>{})[key] ??=
            <SchedPeakSample>[];
    peaks.add((mb: peakMb, units: units));
    if (peaks.length > kSchedPeakSamplesKept) peaks.removeAt(0);
    if (overCap && schedMemKeyFixedShape(key)) {
      final Map<String, int> past = _pastCap[schedMeasuredAs(node)] ??=
          <String, int>{};
      if (peakMb > (past[key] ?? 0)) past[key] = peakMb;
    }
  }

  /// What a batch under each memory key needs on [node] by what was
  /// measured there: p95 + 10% of its peaks (enough of them,
  /// schedMeasuredBookMb), and at least what one reached when it was ended
  /// at the node's ceiling plus a tenth (heavyPadMb: the same margin as a
  /// measurement; that batch's next try is held to the node's whole limit,
  /// schedRemoteCapMb, so past the limit it is not placed there again).
  Map<String, int> _measuredOn(String node) {
    _refreshPeaks();
    final Map<String, int> out = <String, int>{
      for (final MapEntry<String, List<SchedPeakSample>> e
          in (_peaks[schedMeasuredAs(node)] ??
                  const <String, List<SchedPeakSample>>{})
              .entries)
        if (schedMeasuredBookMb(<int>[
              for (final SchedPeakSample s in e.value) s.mb,
            ])
            case final int mb)
          e.key: mb,
    };
    for (final MapEntry<String, int> e
        in (_pastCap[schedMeasuredAs(node)] ?? const <String, int>{}).entries) {
      final int past = heavyPadMb(e.value);
      if (past > (out[e.key] ?? 0)) out[e.key] = past;
    }
    if (node == kSchedLocalNode && !attended) {
      // Nothing measures a batch here (test_flow/step_processes.dart: Windows
      // does) nor holds it to a ceiling, and the job's own figure is no
      // measurement: 7680 MB, where one in twenty took more than 10160 on the
      // cloud machines, which are of the same kind as this one.
      for (final SchedCloudProvider p in SchedCloudProvider.values) {
        _measuredOn(p.prefix).forEach((String key, int mb) {
          if (_peaks[kSchedLocalNode]?.containsKey(key) ?? false) return;
          final int held = math.min(mb, budgetMb ?? mb);
          if (held > (out[key] ?? 0)) out[key] = held;
        });
      }
    }
    return out;
  }

  void _journal(
    _Task t, {
    int? exitCode,
    String? infra,
    int? peakMb,
    String? peakNone,
    int? overCapMb,
    bool busy = false,
  }) {
    final _Job? j = _jobs[t.job];
    final SchedTaskOutcome outcome = SchedTaskOutcome.of(
      stopped: t.stoppedAs,
      busy: busy,
      infra: infra,
      exitCode: exitCode,
    );
    if (outcome != SchedTaskOutcome.reclaimed) {
      _noteCloudUse(t.node, t.startedUs, _nowUs);
    }
    final int? spawning =
        j != null &&
            t.kind == SchedJobKind.test &&
            (outcome == SchedTaskOutcome.ok || outcome == SchedTaskOutcome.red)
        ? t.units.where((int id) => j.units[id]?.spawns ?? false).length
        : null;
    if (spawning != null) {
      _noteClassRuns(t.node, (
        atUs: _nowUs,
        spawning: spawning,
        plain: t.units.length - spawning,
      ));
    }
    final String? tree = j == null ? null : schedAccountTree(j.source);
    final Map<String, Object?> line = <String, Object?>{
      'job': t.job,
      // Whose it was (sched_accounts.dart).
      'tree': ?tree,
      'branch': tree == null ? null : heavyBranchOf(tree),
      'set': j == null || t.kind != SchedJobKind.test || j.isLease
          ? null
          : schedWorkSet(<String>[
              for (final SchedUnit u in j.units.values) u.path,
            ]),
      'label': t.label,
      'kind': t.kind.name,
      'memKey': t.memKey == t.kind.name ? null : t.memKey,
      'session': j?.session.purpose,
      'node': t.node,
      'slot': t.slot,
      'units': t.units.length,
      'spawnUnits': spawning,
      'queuedUs': t.queuedUs,
      'startedUs': t.startedUs,
      'endedUs': _nowUs,
      'nodeSlots': t.local ? slots : _remotes[t.node]?.remote.slots,
      'memMb': t.memMb,
      'outcome': outcome.wire,
      'exit': exitCode,
      'infra': infra,
      'killed': t.killed ? true : null,
      'speculative': t.duplicateOf != null ? true : null,
      'peakMb': peakMb,
      // The worker said it measured no peak, and why: not sampled, which is
      // no 0 (kDistPeakNoneMarker). No `peakMb` and no `peakNone`: its
      // scripts predate the sampler or nothing measures there.
      'peakNone': peakMb == null ? peakNone : null,
      'overCapMb': overCapMb,
      'cpuMilli': t.cpuMilli == 0 ? null : t.cpuMilli,
      'cpuMs': t.cpuUsedMs,
      'testedMs': t.pace?.tookMs,
      'weightMs': t.pace?.weightMs,
      'overheadMs': t.overheadMs,
      'prepareMs': t.prepareMs,
      'fresh': t.fresh && t.prepareMs != null ? true : null,
    }..removeWhere((String _, Object? v) => v == null);
    if (SchedAccountEntry.fromJson(line) case final SchedAccountEntry e) {
      _spent.add(e);
    }
    try {
      appendBoundedLog(
        File('${stateDir.path}/tasks.jsonl'),
        '${jsonEncode(line)}\n',
      );
    } on FileSystemException catch (e) {
      _log('tasks.jsonl: $e');
    }
  }

  /// The last day's tasks, as the accounts need them: the journal's at the
  /// start, and each one that ended since.
  final List<SchedAccountEntry> _spent = <SchedAccountEntry>[];

  /// The accounts of the last day (sched_accounts.dart).
  List<SchedAccount> _accounts() {
    final int since = _nowUs - kSchedAccountWindow.inMicroseconds;
    _spent.removeWhere((SchedAccountEntry e) => e.endedUs < since);
    return schedAccounts(_spent);
  }

  /// Runs [body]; an exception is logged (never silently dropped).
  void _guard(String what, void Function() body) {
    try {
      body();
    } on Object catch (e, st) {
      _health?.error();
      _log('$what failed: $e\n$st');
    }
  }

  // --------------------------------------------------------------- sessions

  void _accept(Socket socket) {
    final SchedWire wire = SchedWire(socket);
    _Session? session;
    final Timer helloTimeout = Timer(const Duration(seconds: 10), () {
      if (session == null) unawaited(wire.close());
    });
    wire.messages.listen((Map<String, Object?> m) {
      if (_stopped) return;
      try {
        if (session == null) {
          session = _hello(wire, m);
          if (session == null) unawaited(wire.close());
          return;
        }
        _handle(session!, m);
      } on Object catch (e, st) {
        _log('handling ${m['t']} failed: $e\n$st');
        _failRequest(session, wire, m, '$e');
      }
    });
    unawaited(
      wire.closed.then((Object? error) {
        helloTimeout.cancel();
        final _Session? s = session;
        if (s != null) _guard('session end', () => _sessionGone(s, error));
      }),
    );
  }

  _Session? _hello(SchedWire wire, Map<String, Object?> m) {
    Map<String, Object?> refuse(String why, {bool delegate = false}) =>
        schedMessage('refuse', <String, Object?>{
          'why': why,
          'proto': kSchedProtocol,
          'generation': kSchedGeneration,
          if (delegate) 'delegate': kSchedDelegateProtocol,
        });
    if (m['t'] != 'hello') {
      wire.send(refuse('expected hello'));
      return null;
    }
    final int generation = m['generation'] is int ? m['generation']! as int : 0;
    final int proto = m['proto'] is int ? m['proto']! as int : 0;
    if (m['token'] != token) {
      wire.send(refuse('bad token'));
      return null;
    }
    if (m['purpose'] case kSchedRetire || kSchedRetireReleased) {
      final String? no = _mayRetireFor(
        generation,
        released: m['purpose'] == kSchedRetireReleased,
      );
      if (no == null) {
        wire.send(schedMessage('retiring', <String, Object?>{'pid': pid}));
        _retire('asked by a generation $generation client (pid ${m['pid']})');
      } else {
        _log('not retiring for pid ${m['pid']}: $no');
        wire.send(refuse(no));
      }
      return null;
    }
    // A delegating client is judged by the delegate wire alone: its
    // generation, whatever it is, does not matter (sched_protocol.dart
    // kSchedDelegateProtocol).
    final bool delegated = schedDelegates(m['purpose']);
    if (delegated) {
      final Object? version = m['delegate'];
      if (!drivesRemotes) {
        wire.send(
          refuse('a private scheduler takes no delegated jobs', delegate: true),
        );
        return null;
      }
      if (version != kSchedDelegateProtocol) {
        wire.send(
          refuse(
            'delegate protocol $version (this scheduler speaks '
            '$kSchedDelegateProtocol)',
            delegate: true,
          ),
        );
        return null;
      }
    } else if (proto != kSchedProtocol) {
      wire.send(refuse('protocol $proto (this daemon speaks $kSchedProtocol)'));
      return null;
    }
    if (!delegated && generation > kSchedGeneration) {
      wire.send(refuse('newer generation $generation: retire this daemon'));
      return null;
    }
    if (!delegated && generation < kSchedOldestClientGeneration) {
      wire.send(
        refuse(
          'client generation $generation is older than '
          '$kSchedOldestClientGeneration, the oldest this scheduler serves: '
          'merge origin/develop into this checkout',
        ),
      );
      return null;
    }
    // A step of what still runs here (kSchedCompileEnv) is part of it.
    if (_retiring && m['purpose'] != kSchedCompilePurpose) {
      wire.send(refuse('retiring'));
      return null;
    }
    final Object? config = m['distConfig'];
    if (config is String && config.isNotEmpty) _useConfig(config);
    final _Session s = _Session(
      's${++_sessionSeq}',
      wire,
      m['pid'] is int ? m['pid']! as int : 0,
      '${m['purpose'] ?? '?'}',
      // Only the checkout that a private daemon is of talks to it, and it is
      // replaced when the code there changes.
      !drivesRemotes && generation == kSchedGeneration
          ? kSchedSameCode
          : generation,
      delegated: delegated,
    );
    _sessions[s.id] = s;
    _idleSinceUs = null;
    wire.send(
      schedMessage('welcome', <String, Object?>{
        'proto': kSchedProtocol,
        'generation': kSchedGeneration,
        'pid': pid,
        'session': s.id,
        'hash': hash,
        if (delegated) 'delegate': kSchedDelegateProtocol,
      }),
    );
    _log(
      'session ${s.id} (${s.purpose}, pid ${s.pid}'
      '${delegated ? ', generation $generation' : ''}) connected',
    );
    _ensureProbing();
    return s;
  }

  /// Why this daemon does not retire for a client of [generation] that says
  /// it is of the [released] code, or not; null: it does.
  ///
  /// A newer generation alone is no word on that: every branch that changes
  /// the scheduler has one, and before BUG-6971 took the machine's daemon from
  /// everybody with it.
  String? _mayRetireFor(int generation, {required bool released}) {
    if (generation < kSchedGeneration) {
      return 'retire needs generation >= $kSchedGeneration';
    }
    if (generation > kSchedGeneration && this.released && !released) {
      return 'generation $generation is not released, or its tools do not say '
          'so: this scheduler, the released generation $kSchedGeneration, '
          'stays. Unset $kSchedScopeEnv, and that checkout has one of its own';
    }
    return null;
  }

  void _handle(_Session s, Map<String, Object?> m) {
    if (s.delegated &&
        !kSchedDelegateMessages.contains(m['t']) &&
        !kSchedDelegateLater.contains(m['t'])) {
      throw FormatException(
        'message ${m['t']} is not part of the delegate protocol',
      );
    }
    switch (m['t']) {
      case 'lease':
        _onLease(s, SchedLeaseWire.fromJson(m));
      case 'release':
        _onRelease(s, m);
      case 'submit':
        _onSubmit(s, SchedSubmitWire.fromJson(m));
      case 'localDone':
        _onLocalDone(s, m);
      case 'giveBack':
        _onGiveBack(s, m);
      case 'more':
        _onMore(s, m);
      case 'cancel':
        final _Job? j = _jobs['${s.id}/${m['id']}'];
        if (j == null) return;
        // Null: a client older than generation 99, whose
        // every local task goes on until its localDone.
        if (m['begun'] case final List<Object?> begun) {
          _takeBack(j, (_Task t) => !begun.contains(t.id), 'never begun');
        }
        _end(j, kSchedEndCancelled);
      case 'placeable':
        _onPlaceable(s, m);
      case 'status':
        s.wire.send(
          schedMessage('statusReply', <String, Object?>{
            'id': m['id'],
            'lines': statusLines(),
          }),
        );
      case 'retire':
        final int g = m['generation'] is int ? m['generation']! as int : 0;
        if (_mayRetireFor(g, released: false) == null) {
          s.wire.send(schedMessage('retiring', <String, Object?>{'pid': pid}));
          _retire('asked by session ${s.id} (generation $g)');
        }
      default:
        throw FormatException('unknown message ${m['t']}');
    }
  }

  final List<_PlaceableAsk> _placeableAsks = <_PlaceableAsk>[];

  /// Which other machines could run each of the works asked about at all
  /// (sched_policy.dart schedRemoteCandidates), for a client deciding how
  /// to cut its run (heavy.dart _analyzeParts). Answered once every remote
  /// node has been probed: a daemon just started knows nothing of them yet,
  /// and "none" would then keep the run whole only because it asked too
  /// early. A node whose probe does not come within
  /// [kSchedPlaceableProbeWait] is left out.
  void _onPlaceable(_Session s, Map<String, Object?> m) {
    final Object? nodes = m['nodes'];
    final _PlaceableAsk ask = _PlaceableAsk(
      session: s,
      id: m['id'],
      kind: SchedJobKind.values.byName(m['kind']! as String),
      works: <SchedWork>[
        for (final Object? w in m['works']! as List<Object?>)
          SchedWork.fromJson(
            (w! as Map<Object?, Object?>).cast<String, Object?>(),
          ),
      ],
      flutterVersion: m['flutterVersion'] as String?,
      nodes: nodes is List<Object?> ? nodes.cast<String>().toSet() : null,
      capMb: m['capMb']! as int,
    );
    if (ask.kind == SchedJobKind.native) {
      // Only a machine that is free now is of use, and what is not known
      // yet is not free.
      final SchedWorld world = _world(_nowUs);
      final List<SchedNode> cloud = <SchedNode>[
        for (final SchedNode n in world.nodes)
          if (drivesRemotes && n.cloud) n,
      ];
      s.wire.send(
        schedMessage('placeableReply', <String, Object?>{
          'id': ask.id,
          'nodes': <List<String>>[
            for (final SchedWork w in ask.works)
              <String>[
                for (final SchedPlacement p in schedPlace(
                  SchedWorld(
                    nowUs: world.nowUs,
                    nodes: cloud,
                    jobs: <SchedJob>[_placeableView(ask, w, world.nowUs)],
                    running: world.running,
                  ),
                ))
                  p.node,
              ],
          ],
        }),
      );
      return;
    }
    if (!drivesRemotes) {
      // No other machine is this daemon's to give work to.
      s.wire.send(
        schedMessage('placeableReply', <String, Object?>{
          'id': ask.id,
          'nodes': <List<String>>[
            for (final SchedWork _ in ask.works) <String>[],
          ],
        }),
      );
      return;
    }
    _placeableAsks.add(ask);
    ask.timer = Timer(kSchedPlaceableProbeWait, () {
      ask.due = true;
      _guard('placeable', _answerPlaceable);
    });
    _ensureProbing();
    _answerPlaceable();
  }

  /// Answers every `placeable` question that can be: all remote nodes
  /// probed, or its wait over.
  void _answerPlaceable() {
    if (_placeableAsks.isEmpty) return;
    final bool probed = _remotes.values.every(_probedFresh);
    final int now = _nowUs;
    List<SchedNode>? nodes;
    for (final _PlaceableAsk ask in _placeableAsks.toList()) {
      if (!probed && !ask.due && !ask.session.gone) continue;
      _placeableAsks.remove(ask);
      ask.timer?.cancel();
      if (ask.session.gone) continue;
      final List<SchedNode> all = nodes ??= _nodes(now);
      ask.session.wire.send(
        schedMessage('placeableReply', <String, Object?>{
          'id': ask.id,
          'nodes': <List<String>>[
            for (final SchedWork w in ask.works)
              schedRemoteCandidates(_placeableView(ask, w, now), all).toList()
                ..sort(),
          ],
        }),
      );
    }
  }

  /// [ask]'s [work] as the one-unit job it would be submitted as
  /// (sched_dist_job.dart runSchedSingleJob), allowed anywhere but here.
  SchedJob _placeableView(_PlaceableAsk ask, SchedWork work, int now) =>
      SchedJob(
        id: 'placeable/${ask.session.id}/${ask.id}',
        session: ask.session.id,
        kind: ask.kind,
        guestTools: schedGuestCloudTools(work),
        submittedUs: now,
        pending: <SchedUnit>[
          SchedUnit(
            id: 0,
            path: 'placeable',
            weightMs: 0,
            capabilities: schedWorkNeeds(work),
          ),
        ],
        localAllowed: false,
        remoteAllowed: true,
        nodes: ask.nodes,
        memMb: ask.capMb,
        capMb: ask.capMb,
        memScope: _memScopeOf(work),
        flutterVersion: ask.flutterVersion,
        cloudProviders: ask.session.cloudProviders,
      );

  /// A request that could not be handled gets a definite end.
  void _failRequest(
    _Session? s,
    SchedWire wire,
    Map<String, Object?> m,
    String why,
  ) {
    final Object? id = m['id'];
    if (s == null || id is! String) return;
    final _Job? j = _jobs['${s.id}/$id'];
    if (j != null) {
      _end(j, kSchedEndFailed, why: why);
    } else if (m['t'] == 'lease' || m['t'] == 'submit') {
      wire.send(
        schedMessage('failed', <String, Object?>{'id': id, 'why': why}),
      );
    }
  }

  void _sessionGone(_Session s, Object? error) {
    if (s.gone) return;
    s.gone = true;
    _sessions.remove(s.id);
    _answerPlaceable();
    _log(
      'session ${s.id} (${s.purpose}) closed'
      '${error == null ? '' : ': $error'}; cancelling ${s.jobs.length} job(s)',
    );
    for (final String key in s.jobs.toList()) {
      final _Job? j = _jobs[key];
      if (j == null) continue;
      j.ended = true;
      j.cancelTimers();
      j.pending.clear();
      for (final String id in j.tasks.toList()) {
        final _Task? t = _tasks[id];
        if (t == null) continue;
        if (t.local) {
          // The client's processes went with it (or are its to end).
          t.killed = true;
          t.stoppedAs = SchedTaskOutcome.cancelled;
          _finishTask(t, infra: 'client gone');
        } else {
          _stopTask(t, SchedTaskOutcome.cancelled);
        }
      }
      if (j.tasks.isEmpty) _dropJob(key);
    }
    _kick();
  }

  void _send(_Job j, String type, Map<String, Object?> fields) {
    if (j.session.gone) return;
    j.session.wire.send(
      schedMessage(type, <String, Object?>{'id': j.clientId, ...fields}),
    );
  }

  // --------------------------------------------------------------- requests

  /// [at] as a time of this scheduler's: not to come, and not older than a
  /// request can be.
  int _since(DateTime? at) {
    final int now = _nowUs;
    return at == null
        ? now
        : at.microsecondsSinceEpoch.clamp(
            now - kSchedSinceMost.inMicroseconds,
            now,
          );
  }

  void _onLease(_Session s, SchedLeaseWire r) {
    final bool step = s.purpose == kSchedCompilePurpose;
    if (_retiring && !step) {
      s.wire.send(
        schedMessage('failed', <String, Object?>{
          'id': r.id,
          'why': 'the scheduler is retiring',
          'retiring': true,
        }),
      );
      return;
    }
    if (_jobs.containsKey('${s.id}/${r.id}')) {
      throw FormatException('duplicate request id ${r.id}');
    }
    final Duration run =
        _typical[r.kind.name] ?? _kDefaultLeaseRun[r.kind] ?? Duration.zero;
    final _Job j = _Job(
      key: '${s.id}/${r.id}',
      clientId: r.id,
      session: s,
      isLease: true,
      kind: switch (r.kind) {
        HeavyKind.test => SchedJobKind.test,
        HeavyKind.analyze => SchedJobKind.analyze,
        HeavyKind.build => SchedJobKind.build,
        HeavyKind.native => SchedJobKind.native,
        HeavyKind.guest => SchedJobKind.guest,
        HeavyKind.other => SchedJobKind.other,
      },
      label: r.label,
      cwd: r.cwd,
      units: <int, SchedUnit>{
        0: SchedUnit(id: 0, path: r.label, weightMs: run.inMilliseconds),
      },
      work: null,
      memMb: r.bookMb,
      memMeasured: r.bookMeasured,
      localCapMb: r.capMb,
      localAllowed: true,
      snapshot: null,
      flutterVersion: null,
      prepareKey: null,
      nodes: null,
      light: r.light,
      worktreeExclusive: r.worktreeExclusive ? r.worktree : null,
      locksWorktree: r.locksWorktree,
      worktreeRoot: r.worktreeRoot,
      cpuKeySaid: r.cpuKey,
      cpuAsk: r.cpuMilli,
      runKey: r.runKey,
      waitMax: r.waitMax,
      maxRun: null,
      submittedUs: _since(r.since),
      // What is left of its wait is what it asked for (SchedEntry.lease).
      requestedUs: _nowUs,
      handsOver: r.since != null,
      via: r.via,
      source: r.worktree?.key ?? r.cwd,
      urgent: r.urgent,
      compile: r.compile ?? heavyCompileUnsaid(r.kind),
      compileSaid: r.compile != null,
      threads: math.min(r.threads, _compile.threads),
      parent: r.parent?.split('/').last,
      step: step,
    );
    _admit(s, j);
  }

  /// No guest is ever prefetched. In particular a missing flag, a new
  /// operation from an old client or a project store presented as an ordinary
  /// checkout must not reach the generic prefetch path below.
  ({SchedSnapshot? snapshot, String? projectRoot}) _admittedSnapshot(
    _Session s,
    SchedSubmitWire r,
  ) {
    const local = (snapshot: null, projectRoot: null);
    final SchedSnapshot? snapshot = r.snapshot;
    if (!drivesRemotes || snapshot == null) return local;
    final SchedWork work = r.work;
    final bool guest = r.kind == SchedJobKind.guest;
    if (guest != snapshot.guest || guest != (work is SchedGuestWork)) {
      return local;
    }
    if (work is SchedGuestWork) {
      if (!work.knownTo(math.min(s.generation, kSchedGeneration))) return local;
      if (heavyProjectId(work.repo) != null) {
        final String? root = r.worktreeRoot;
        if (root == null) return local;
        try {
          // The worker would reject this too, but only after the upload.
          work.request(snapshot.commit);
        } on FormatException {
          return local;
        }
        return (snapshot: snapshot, projectRoot: root);
      }
    }
    final String store = snapshot.repoRoot.replaceAll(r'\', '/').toLowerCase();
    if (RegExp(r'/guest/project-[^/]+\.git/?$').hasMatch(store)) return local;
    return (snapshot: snapshot, projectRoot: null);
  }

  /// The worker may change after placement or during ready(). Recheck
  /// against the live hello before publishing source, even if the client
  /// omitted the requirements or a policy supplied a stale placement.
  bool _guestToolsReady(_Job j, _RemoteNode node) {
    final Set<String> tools = schedGuestCloudTools(j.work);
    if (tools.isEmpty) return true;
    final SchedRemote remote = node.remote;
    return remote is SchedWakeable &&
        (remote as SchedWakeable).there &&
        node.healthy &&
        schedGuestToolBar(tools, node.capabilities, remote.platform) == null;
  }

  /// Refresh at admission, while queued and again at publication. The
  /// policy can propose a placement, but never grants upload permission.
  bool _mayUploadGuest(_Job j, [_RemoteNode? node]) {
    if (!j.remoteAllowed) return false;
    final String? root = j.projectRoot;
    final SchedRemote? remote = node?.remote;
    final bool allowedNode =
        node == null ||
        (remote is SchedWakeable &&
            node.leaving == null &&
            j.session.cloudProviders.contains(
              SchedCloudProvider.ofNode(node.name),
            ));
    if (node != null && allowedNode && !_guestToolsReady(j, node)) {
      _send(j, 'note', <String, Object?>{
        'text':
            'Guest snapshot withheld: ${node.name} has not confirmed '
            'the required build tools.',
      });
      return false;
    }
    if (allowedNode &&
        (root == null ||
            heavyProjectMayUpload(
              repoId: (j.work! as SchedGuestWork).repo,
              root: root,
              stateDir: heavyDir,
              workersConfig: _configPath,
              snapshotRepo: j.snapshot!.repoRoot,
              snapshotCommit: j.snapshot!.commit,
              snapshotTree: j.snapshot!.tree,
              nodeName: node?.name,
              mailbox: remote is CloudSchedRemote
                  ? remote.link.box.remote
                  : null,
            ))) {
      return true;
    }
    j.uploadWithheld = true;
    _send(j, 'note', <String, Object?>{
      'text':
          'Guest snapshot withheld: upload is not authorized for this destination.',
    });
    return false;
  }

  /// Ends [j] when it is more than its checkout's change is about and its client
  /// is too old to have said so itself (heavy_scope_rule.dart). Nothing of a
  /// merge gate, of CI's work or of another machine's checkout.
  Future<void> _refuseOldScope(_Session s, _Job j, SchedSubmitWire r) async {
    final String? root = r.worktreeRoot;
    if (s.generation >= kSchedScopeGeneration ||
        root == null ||
        r.priority == SchedPriority.gate ||
        s.purpose.startsWith(kSchedAssistPurpose)) {
      return;
    }
    final SchedWork work = r.work;
    final String? why = await heavyOldClientRefusal(
      root,
      suites: work is SchedTestWork && r.kind == SchedJobKind.test
          ? <String>[
              for (final SchedUnit u in r.units) '${work.package}/${u.path}',
            ]
          : const <String>[],
      wholeAnalyze: work is SchedAnalyzeWork && _analyzesApp(work),
    );
    if (why == null || j.ended) return;
    _log('${j.key} $why');
    _end(j, kSchedEndFailed, why: why);
  }

  static bool _analyzesApp(SchedAnalyzeWork w) {
    if (w.dir != 'fushi') return false;
    return w.paths.isEmpty ||
        w.paths.any(
          const <String>{'.', 'lib', 'lib/', 'test', 'test/'}.contains,
        );
  }

  void _onSubmit(_Session s, SchedSubmitWire r) {
    if (_retiring) {
      s.wire.send(
        schedMessage('failed', <String, Object?>{
          'id': r.id,
          'why': 'the scheduler is retiring',
          'retiring': true,
        }),
      );
      return;
    }
    if (_jobs.containsKey('${s.id}/${r.id}')) {
      throw FormatException('duplicate request id ${r.id}');
    }
    final Map<int, SchedUnit> units = <int, SchedUnit>{};
    for (final SchedUnit u in r.units) {
      if (units.containsKey(u.id)) {
        throw FormatException('unit id ${u.id} twice in job ${r.id}');
      }
      units[u.id] = u;
    }
    if (units.isEmpty) throw FormatException('job ${r.id} has no units');
    final admission = _admittedSnapshot(s, r);
    final _Job j = _Job(
      key: '${s.id}/${r.id}',
      clientId: r.id,
      session: s,
      isLease: false,
      kind: r.kind,
      label: r.label,
      cwd: r.cwd,
      units: units,
      work: r.work,
      memMb: r.localBookMb,
      memMeasured: r.localBookMeasured,
      localCapMb: r.localCapMb,
      localAllowed: r.localAllowed,
      snapshot: admission.snapshot,
      projectRoot: admission.projectRoot,
      flutterVersion: r.flutterVersion,
      prepareKey: r.prepareKey,
      nodes: r.nodes,
      light: r.light,
      worktreeExclusive: r.worktreeExclusive ? r.worktree : null,
      locksWorktree: r.locksWorktree,
      worktreeRoot: r.worktreeRoot,
      // A test job writes its checkout wherever it runs: one that does not
      // ask for the worktree to itself has checkouts of its own
      // (kSchedLocalCopiesGeneration).
      localCopies: !r.worktreeExclusive && r.kind == SchedJobKind.test
          ? r.worktree
          : null,
      copiesTree: r.snapshot?.tree,
      runKey: r.runKey,
      waitMax: r.waitMax,
      maxRun: r.maxRun,
      submittedUs: _since(r.since),
      handsOver: r.since != null,
      via: null,
      source: r.worktree?.key ?? r.cwd,
      priority: r.priority,
      urgent: r.urgent,
      compile: _compileOf(r.kind, r.work),
    );
    if (r.soFar case final SchedSoFar before) {
      j.handedOn = true;
      before.avoid.forEach(
        (int id, Map<String, String> on) => on.forEach(
          (String node, String why) => j.avoidOn(node, <int>[id], why),
        ),
      );
      if (before.begun case final DateTime at) _begins(j, at);
    }
    if (j.projectRoot != null) _mayUploadGuest(j);
    if (s.delegated && s.generation < kSchedGeneration) {
      _send(j, 'note', <String, Object?>{
        'text': schedBehindNote(s.generation),
      });
    }
    final String tree = schedAccountTree(j.source);
    final String? waste = schedWasteNote(
      _accounts().where((SchedAccount a) => a.tree == tree).firstOrNull,
    );
    if (waste != null) _send(j, 'note', <String, Object?>{'text': waste});
    _admit(s, j);
    unawaited(_refuseOldScope(s, j, r));
    _expectNodes();
    final SchedSnapshot? snap = j.snapshot;
    if (snap != null && !snap.guest) {
      // Ahead of placement, only to the nodes the policy would give this
      // job (schedFeasibleNodes: the same feasibility as placement), not
      // every friend's machine on every submission.
      final Set<String> feasible = schedFeasibleNodes(
        _jobView(j),
        _nodes(_nowUs),
      );
      for (final _RemoteNode n in _remotes.values) {
        if (n.leaving != null || !feasible.contains(n.name)) continue;
        unawaited(
          n.remote
              .prefetch(
                snap,
                log: (String l) => _log('${n.name} prefetch: $l'),
                wanted: () => !j.ended,
              )
              .catchError((Object e) => _log('${n.name} prefetch: $e')),
        );
      }
    }
  }

  /// Tells the cloud machines that are up of the work there is for them -- on
  /// its way, being sent or waiting for a place on them -- so that none
  /// leaves for having nothing to do (BUG-6491).
  void _expectNodes() {
    if (!drivesRemotes) return;
    final Set<String> kept = _keptIdle();
    SchedWorld? world;
    for (final _RemoteNode n in _remotes.values) {
      final SchedRemote r = n.remote;
      if (r is! SchedWakeable || n.leaving != null || !n.healthy) continue;
      bool work = _tasks.values.any((_Task t) => t.node == n.name);
      if (!work && _jobs.values.any((_Job j) => j.pending.isNotEmpty)) {
        world ??= _world(_nowUs);
        final SchedNode node = world.nodes.firstWhere(
          (SchedNode w) => w.name == n.name,
        );
        work =
            schedWaitingFor(node, world.jobs, nodes: world.nodes) >
            Duration.zero;
      }
      if (work || kept.contains(n.name)) (r as SchedWakeable).expect();
    }
  }

  /// The idle cloud machines worth keeping for what comes next
  /// (sched_keep.dart).
  Set<String> _keptIdle() {
    if (!drivesRemotes || _retiring) return const <String>{};
    final int now = _nowUs;
    final Set<String> out = <String>{};
    for (final SchedCloudProvider p in SchedCloudProvider.values) {
      final SchedCloudUses? uses = _cloudUses[p];
      if (uses == null) continue;
      int atWork = 0;
      final Map<String, int> idle = <String, int>{};
      for (final (_RemoteNode n, _) in _cloudNodes(p)) {
        if (n.leaving != null || !n.healthy) continue;
        if (_tasks.values.any((_Task t) => t.node == n.name)) {
          atWork++;
        } else if (uses.lastUs(n.name, nowUs: now) case final int us) {
          idle[n.name] = us;
        }
      }
      out.addAll(uses.kept(idleSinceUs: idle, atWork: atWork, nowUs: now));
    }
    return out;
  }

  /// What ran on the cloud machines of late, by provider.
  final Map<SchedCloudProvider, SchedCloudUses> _cloudUses =
      <SchedCloudProvider, SchedCloudUses>{};

  void _noteCloudUse(String node, int fromUs, int toUs) {
    if (SchedCloudProvider.ofNode(node) case final SchedCloudProvider p) {
      (_cloudUses[p] ??= SchedCloudUses()).add(node, (
        fromUs: fromUs,
        toUs: toUs,
      ));
    }
  }

  /// Asks for the nodes that have to be asked for ([SchedWakeable]) and are
  /// worth it for the work that waits, one after the other: each counts for
  /// the next.
  ///
  /// Before every round that has work new to it ([_workCame]): this machine
  /// may start on it in that round, long before the node is there, and leaves
  /// it only to one that was asked for ([SchedWakeable.coming]). With each
  /// probe besides.
  ///
  /// Of a provider that is out ([_lookAtClouds]) one at a time is asked for,
  /// to find out that it is back, and nothing counts on it: whichever can be
  /// asked and was not tried for the longest, when the provider is due for a
  /// try (sched_cloud_standing.dart schedCloudProbeDue). So is one that did
  /// not come while others of its provider do; once an outage is over, what
  /// failed in it holds none back ([_missed]).
  void _wantNodes() {
    _lookAtClouds(refreshOutages: true);
    _sayLate();
    if (!drivesRemotes ||
        !_remotes.values.any((_RemoteNode n) => n.remote is SchedWakeable)) {
      return;
    }
    if (!_jobs.values.any(
      (_Job j) => j.pending.isNotEmpty && j.remoteAllowed,
    )) {
      _spare = null;
      SchedCloudProvider.values.forEach(_lookAtShortage);
      return;
    }
    if (_jobs.values.any(
      (_Job j) =>
          j.remoteAllowed &&
          j.pending.isNotEmpty &&
          schedGuestCloudTools(j.work).isNotEmpty,
    )) {
      final Map<String, CloudSchedRemote> willing = <String, CloudSchedRemote>{
        for (final _RemoteNode n in _remotes.values)
          if (n.remote case final CloudSchedRemote cloud
              when n.leaving == null && cloud.link.canPrepareGuestTools)
            n.name: cloud,
      };
      if (willing.isNotEmpty) {
        schedGuestPreparations(_world(_nowUs), willing.keys.toSet()).forEach((
          String name,
          Set<String> missing,
        ) {
          if (willing[name]!.link.prepareGuestTools(missing)) {
            _log(
              '$name: asked the cloud worker to prepare ${missing.join(', ')}',
            );
          }
        });
      }
    }
    SchedWorld demand() => schedCloudDemand(_world(_nowUs), extras: _extras());
    SchedWorld world = demand();
    SchedNode current(SchedNode n) =>
        world.nodes.firstWhere((SchedNode now) => now.name == n.name);
    Duration waiting(SchedNode n) =>
        schedWaitingFor(current(n), world.jobs, nodes: world.nodes);
    final Map<SchedCloudProvider?, List<(SchedNode, SchedWakeable)>> away =
        <SchedCloudProvider?, List<(SchedNode, SchedWakeable)>>{};
    final Set<SchedCloudProvider> out = _clouds.out;
    final Map<SchedCloudProvider, List<(SchedNode, SchedWakeable)>> again =
        <SchedCloudProvider, List<(SchedNode, SchedWakeable)>>{};
    void want(SchedNode node, SchedWakeable w) => w.wanted(
      waiting(node),
      log: (String l) {
        _log('${node.name}: $l');
        // Refused: at once the turn of the reserve.
        if (!_stopped) _lookAtClouds(refreshOutages: true);
      },
    );
    // How many more of each may be asked for at once, where some did not come
    // or are over the usual time. The rest are tried one by one, like those
    // that did not.
    final Map<SchedCloudProvider, int> room = <SchedCloudProvider, int>{
      for (final SchedCloudProvider p in SchedCloudProvider.values)
        p: ?_roomToAsk(p),
    };
    for (final SchedNode node in world.nodes) {
      final _RemoteNode? n = _remotes[node.name];
      if (n == null || n.leaving != null || node.healthy) continue;
      if (n.remote case final SchedWakeable w) {
        final SchedCloudProvider? p = SchedCloudProvider.ofNode(node.name);
        final bool isOut = out.contains(p);
        if (w.arriving != null || !w.askable) {
          continue;
        } else if (p != null &&
            (isOut || _missed(p, w) != null || (room[p] ?? 1) <= 0)) {
          (again[p] ??= <(SchedNode, SchedWakeable)>[]).add((node, w));
        } else {
          (away[p] ??= <(SchedNode, SchedWakeable)>[]).add((node, w));
          if (p != null && room.containsKey(p)) room[p] = room[p]! - 1;
        }
      }
    }
    final Map<String, Set<String>> foreseen = <String, Set<String>>{};
    void retry(SchedCloudProvider p, List<(SchedNode, SchedWakeable)> all) {
      if (!_probeDue(p, out: out.contains(p))) return;
      // Nothing counts on a machine of one that is out, no job stays for it.
      final SchedWorld lasting = out.contains(p)
          ? schedLasting(world, extras: _extras(), eta: _etaOf)
          : world;
      final List<(SchedNode, SchedWakeable)> may = <(SchedNode, SchedWakeable)>[
        for (final (SchedNode, SchedWakeable) c in all)
          if (schedWaitingFor(current(c.$1), lasting.jobs, nodes: world.nodes) >
              Duration.zero)
            c,
      ];
      if (may.isEmpty) return;
      final (SchedNode, SchedWakeable) next = may.reduce(
        ((SchedNode, SchedWakeable) a, (SchedNode, SchedWakeable) b) =>
            (_missed(p, b.$2)?.atMs ?? 0) < (_missed(p, a.$2)?.atMs ?? 0)
            ? b
            : a,
      );
      if (out.contains(p)) {
        if (next.$2.sparing &&
            !schedWorthAsking(
              lasting,
              current(next.$1),
              startMs: next.$2.start.inMilliseconds,
              extras: _extras(),
              eta: _etaOf,
            )) {
          return;
        }
        want(next.$1, next.$2);
        _trying[p] = next.$1.name;
      } else {
        (away[p] ??= <(SchedNode, SchedWakeable)>[]).add(next);
      }
    }

    // A reserve after those it stands in for: all of them that the work is
    // worth are asked for by then.
    for (final SchedCloudProvider? p in <SchedCloudProvider?>[
      null,
      ...SchedCloudProvider.values,
    ]) {
      if (p?.standsInFor case final SchedCloudProvider front) {
        _spare = <String>{
          for (final (SchedNode n, SchedWakeable w)
              in away[front] ?? const <(SchedNode, SchedWakeable)>[])
            if (w.askable) n.name,
        };
        world = demand();
        _lookAtShortage(front, world: world);
        world = demand();
      }
      if (p != null) {
        if (again[p] case final List<(SchedNode, SchedWakeable)> all) {
          retry(p, all);
        }
      }
      for (final (SchedNode node, SchedWakeable w)
          in away[p] ?? const <(SchedNode, SchedWakeable)>[]) {
        if (!schedWorthAsking(
          world,
          current(node),
          startMs: w.start.inMilliseconds,
          foreseen: foreseen,
          more: <String, int>{
            for (final (SchedNode o, SchedWakeable w) in away[p]!)
              if (w.askable && w.arriving == null)
                o.name: w.start.inMilliseconds,
          },
          extras: _extras(),
          eta: _etaOf,
        )) {
          continue;
        }
        if (p != null && (again[p]?.contains((node, w)) ?? false)) {
          _trying[p] = node.name;
        }
        want(node, w);
        // Null: it has not come when asked before, and is left alone for now.
        // Else the others count on it, and this machine may leave work to it.
        if (w.arriving != null) world = demand();
      }
    }
  }

  /// The machine of a provider that was last tried again after one did not
  /// come: until that is settled, no other is.
  final Map<SchedCloudProvider, String> _trying =
      <SchedCloudProvider, String>{};

  /// How many more of [p]'s machines may be asked for at once; null: as many as
  /// the work is worth.
  int? _roomToAsk(SchedCloudProvider p) {
    final List<SchedWakeable> all = <SchedWakeable>[
      for (final (_, SchedWakeable w) in _cloudNodes(p)) w,
    ];
    final int there = all.where((SchedWakeable w) => w.there).length;
    final List<Duration> coming = <Duration>[
      for (final SchedWakeable w in all)
        if (!w.there) ?w.arriving,
    ];
    final SchedCloudCeiling? top = _clouds.letIn(
      p,
      there: there,
      missed: <SchedCloudMissed>[
        for (final SchedWakeable w in all) ?_missed(p, w),
      ],
    );
    // Some are over the usual time: not late yet, but no reason to ask for
    // more of them all at once.
    if (coming.where((Duration d) => d == Duration.zero).length >=
        kSchedCloudNoShows) {
      return 0;
    }
    return top == null ? null : top.most - there - coming.length;
  }

  /// Those said to be late: the node, and when it was asked for.
  final Map<String, int> _saidLate = <String, int>{};

  /// Says once of each that did not come which session was to be it: why it did
  /// not start, only that session's page tells.
  void _sayLate() {
    for (final _RemoteNode n in _remotes.values) {
      if (n.remote case final CloudSchedRemote c) {
        final SchedCloudMissed? m = c.missed;
        if (m == null ||
            m.kind != SchedCloudMiss.passes ||
            _saidLate[n.name] == m.atMs) {
          continue;
        }
        _saidLate[n.name] = m.atMs;
        if (_nowMs - m.atMs > kSchedCloudNoShowKept.inMilliseconds) continue;
        _log(
          '${n.name}: ${m.why} within '
          '${Duration(milliseconds: _nowMs - m.atMs).inMinutes} min; '
          '${schedCloudWhereToLook(c.session)}',
        );
      }
    }
  }

  /// What of [w]'s, a machine of [p], still counts against asking for it.
  SchedCloudMissed? _missed(SchedCloudProvider p, SchedWakeable w) =>
      _clouds.of(p).counts(w.missed, nowMs: _nowMs);

  /// Whether another try at [p] is due, some machine of it having failed to
  /// come; while it is [out], none may be on its way either. One that takes
  /// work has come, however short a time ago.
  bool _probeDue(SchedCloudProvider p, {required bool out}) {
    final List<(_RemoteNode, SchedWakeable)> all = _cloudNodes(p).toList();
    return !all.any(
          ((_RemoteNode, SchedWakeable) c) =>
              !c.$1.healthy &&
              c.$2.arriving != null &&
              (out || c.$1.name == _trying[p]),
        ) &&
        schedCloudProbeDue(
          <SchedCloudMissed>[
            for (final (_, SchedWakeable w) in all) ?_missed(p, w),
          ],
          answeredMs: _clouds.of(p).answeredMs,
          nowMs: _nowMs,
        );
  }

  /// Work came to wait since the last round: submitted, added, or back from a
  /// batch that ended without a verdict.
  bool _workCame = false;

  void _admit(_Session s, _Job j) {
    // The rest of one that has begun is not the newer run.
    if (j.runKey != null && j.waiting) {
      for (final _Job other in _jobs.values.toList()) {
        if (other.runKey != j.runKey || !other.waiting) continue;
        if (other.submittedUs < j.submittedUs) {
          j.submittedUs = other.submittedUs;
        }
        _log('${other.key} superseded by ${j.key} (same run key)');
        _end(other, kSchedEndSuperseded);
      }
    }
    if (j.priority != SchedPriority.gate &&
        !j.assistHosted &&
        schedKindQuick(j.kind)) {
      j.quick = _quickSources.take(
        j.source,
        _quickEstimateMs(j),
        nowUs: _nowUs,
      );
    }
    _jobs[j.key] = j;
    _workCame = true;
    s.jobs.add(j.key);
    // With nothing here it was not looked at, and the round this one starts in
    // comes before the next scan.
    if (j.localAllowed) {
      _lookAtMemory();
      if (!_jobs.values.any((_Job o) => !identical(o, j))) {
        _lookAtCpu(kick: false);
      }
      _lookAtLocks();
    }
    final Duration? waitMax = j.waitMax;
    if (waitMax != null && j.waiting) j.waitTimer = Timer(waitMax, _kick);
    _log(
      '${j.key} ${j.isLease ? 'lease' : 'job'} ${j.kind.name} "${j.label}" '
      '${j.units.length} unit(s), ${j.memMb} MB'
      '${_classOf(j)}'
      '${j.remoteAllowed ? ', remote ok' : ''}',
    );
    _kick();
  }

  /// [key]'s job is over: of a quick one counts what it took.
  void _dropJob(String key) {
    final _Job? j = _jobs.remove(key);
    j?.quick?.ms = j.tookMs;
  }

  String _classOf(_Job j) => switch (j.priority) {
    SchedPriority.urgent => ', urgent: ${j.urgent}',
    SchedPriority.gate => ', gate priority',
    SchedPriority.normal => j.quick == null ? '' : ', small job, first',
  };

  final SchedQuickSources _quickSources = SchedQuickSources();

  /// What all of [j] is estimated to take on one slot of the fastest machine
  /// that may run it: its tests' weights at that one's pace; for an analyze,
  /// whose weight is that of any, what the last ones of the same trees took.
  int _quickEstimateMs(_Job j) =>
      (j.kind == SchedJobKind.analyze
          ? schedOverheadMs(_analyzeRuns[j.memKey] ?? const <int>[])
          : null) ??
      _pacedMs(j, j.units.keys.toList());

  int _pacedMs(_Job j, List<int> units) => _paces.estimateMs(
    _weight(j, units),
    schedFeasibleNodes(_jobView(j), _nodes(_nowUs)),
    j.kind,
  );

  /// How long tests take on each machine, by the journals of every daemon
  /// here ([_loadPeaks]) and what has ended since.
  SchedPaces _paces = SchedPaces();

  /// The analyzes' run times of late, by [SchedTaskRecord.memKey].
  final Map<String, List<int>> _analyzeRuns = <String, List<int>>{};

  /// The batches of quick jobs that went ahead of a waiting gate job.
  final List<_Task> _wentAhead = <_Task>[];

  /// What urgent jobs owe the others, machine by machine (sched_urgent.dart).
  SchedShare _urgent = kSchedUrgentNone;

  /// Brings [_urgent] up to [world]: after whatever started, ended or came.
  /// The urgent jobs that go after the others now.
  Set<String> _settleUrgent(SchedWorld world) {
    final ({SchedShare owed, Set<String> last}) u = schedUrgentSettle(
      world,
      _urgent,
    );
    _urgent = u.owed;
    return u.last;
  }

  bool get _urgentMatters =>
      _urgent.owes ||
      _jobs.values.any((_Job j) => j.priority == SchedPriority.urgent);

  int _quickLeftMs(int now, {required bool here}) {
    _wentAhead.removeWhere(
      (_Task t) =>
          t.endedUs != null &&
          now - t.endedUs! >= kSchedQuickWindow.inMicroseconds,
    );
    return schedQuickLeftMs(
      <({int startUs, int endUs})>[
        for (final _Task t in _wentAhead)
          if (t.local == here)
            (
              startUs: t.startedUs,
              endUs: t.endedUs ?? math.max(now, t.startedUs + t.estMs * 1000),
            ),
      ],
      slots: here
          ? slots
          : _remotes.values.fold<int>(
              0,
              (int sum, _RemoteNode n) =>
                  sum + (n.healthy ? n.remote.slots : 0),
            ),
      nowUs: now,
    );
  }

  void _onRelease(_Session s, Map<String, Object?> m) {
    final _Job? j = _jobs['${s.id}/${m['id']}'];
    if (j == null || !j.isLease) return;
    final int? exitCode = m['exitCode'] as int?;
    final int? peakMb = m['peakMb'] as int?;
    j.ended = true;
    j.cancelTimers();
    j.pending.clear();
    for (final String id in j.tasks.toList()) {
      final _Task? t = _tasks[id];
      if (t != null) {
        _noteCpu(j, t, m);
        _finishTask(t, exitCode: exitCode, peakMb: peakMb);
      }
    }
    _dropJob(j.key);
    s.jobs.remove(j.key);
    _kick();
  }

  /// What [t] took of this machine's processors, by its client's word (`cpuMs`
  /// of a run that lasted from its grant to now).
  void _noteCpu(_Job j, _Task t, Map<String, Object?> m) {
    final Duration? cpu = schedMs(m['cpuMs']);
    if (cpu == null || (j.compile?.usesJobserver ?? false)) return;
    // Of a lease the run itself; of a batch all of it, compiling included.
    final Duration ran =
        (j.isLease ? schedMs(m['ranMs']) : null) ??
        Duration(microseconds: _nowUs - t.startedUs);
    t.cpuUsedMs = cpu.inMilliseconds;
    // Who had to share the processors kept fewer busy than it would have:
    // booked at that, more of it would be let in the fuller the machine is.
    if (t.crowded && schedCpuMilli(cpu, ran) < t.cpuMilli) return;
    try {
      _cpuBook.note(j.cpuKey, cpu: cpu, ran: ran);
    } on FileSystemException catch (e) {
      _log('$kSchedCpuFile: $e');
    }
  }

  void _onLocalDone(_Session s, Map<String, Object?> m) {
    final _Job? j = _jobs['${s.id}/${m['id']}'];
    final _Task? t = _tasks['${m['task']}'];
    if (j == null || t == null || t.job != j.key || !t.local) {
      _log('localDone for unknown task ${m['task']} of ${s.id}/${m['id']}');
      return;
    }
    final int? exitCode = m['exitCode'] as int?;
    final Duration? ran = schedMs(m['ranMs']);
    final String? infra = m['infra'] as String?;
    final bool wasKilled = t.killed;
    if (infra == null && !wasKilled && exitCode != null) _noteCpu(j, t, m);
    if (infra == null && exitCode != null && ran != null) {
      _notePace(j, t, exitCode: exitCode, ran: ran);
    }
    _finishTask(
      t,
      exitCode: exitCode,
      infra: infra,
      peakMb: m['peakMb'] as int?,
    );
    if (j.ended || wasKilled) {
      _kick();
      return;
    }
    if (infra != null) {
      // No verdict: never a reason to stop another copy of the units.
      _log('${j.key} local ${t.id} came to no verdict: $infra');
      if (kLocalRunLosses.where(infra.startsWith).firstOrNull
          case final String kind) {
        _event(kind.replaceAll(' ', '-'), '${j.key} ${t.id}: $infra');
      }
      if (!_handOverToCopy(j, t)) {
        // No other copy runs: the client decides (it gives the units
        // back with more(), or takes this as the end).
        j.unresolved.removeAll(t.units);
        _maybeDone(j);
      }
      _kick();
      return;
    }
    if (exitCode != null && ran != null) {
      if (j.kind == SchedJobKind.test) {
        // [ran] is of the tests alone (sched_dist_job.dart).
        final int load =
            (t.endedUs! - t.startedUs) ~/ 1000 -
            (t.copyPrepareMs ?? 0) -
            ran.inMilliseconds;
        if (load > 0) _noteMs(_loads, kSchedLocalNode, load);
      }
      _noteSpeed(j, t, exitCode: exitCode, ran: ran);
    }
    _prepared(j, kSchedLocalNode);
    _resolved(j, t);
    _maybeDone(j);
    _kick();
  }

  /// A local task's client found its worktree's lock held: what it was given
  /// waits for that without a slot ([_locked]).
  void _onGiveBack(_Session s, Map<String, Object?> m) {
    final _Job? j = _jobs['${s.id}/${m['id']}'];
    final _Task? t = _tasks['${m['task']}'];
    if (j == null || t == null || t.job != j.key || !t.local) {
      _log('giveBack of unknown task ${m['task']} of ${s.id}/${m['id']}');
      return;
    }
    final bool wanted = !j.ended && !t.killed;
    _log(
      '${schedSlotLabel(t.node, t.slot)} ${t.id} given back: '
      '${j.worktree?.key} is locked',
    );
    t.stoppedAs ??= SchedTaskOutcome.cancelled;
    _finishTask(t, infra: 'its worktree was taken');
    if (m['noCopies'] == true) j.dropCopies();
    if (wanted && !_handOverToCopy(j, t)) {
      j.waitsWorktree = true;
      _backToPending(j, t.units);
    }
    _lookAtLocks();
    _kick();
  }

  /// [j]'s prepare key was prepared on [node] ([_preparedOn]).
  void _prepared(_Job j, String node) {
    final String? key = j.prepareKey;
    if (key == null) return;
    // Newest last: a key seen again moves to the end.
    final Set<String> on = _preparedOn.remove(key) ?? <String>{};
    _preparedOn[key] = on..add(node);
    while (_preparedOn.length > kSchedPreparedKeysKept) {
      _preparedOn.remove(_preparedOn.keys.first);
    }
  }

  void _onMore(_Session s, Map<String, Object?> m) {
    final _Job? j = _jobs['${s.id}/${m['id']}'];
    if (j == null) throw FormatException('more: no job ${m['id']}');
    if (j.ended || j.isLease) return;
    final int seq = m['seq'] is int ? m['seq']! as int : 0;
    if (seq > j.moreSeq) j.moreSeq = seq;
    for (final Object? raw in (m['units'] as List<Object?>?) ?? <Object?>[]) {
      final SchedUnit u = schedUnitFromJson(
        (raw! as Map<Object?, Object?>).cast<String, Object?>(),
      );
      if (j.unresolved.contains(u.id)) {
        _log('${j.key}: more() unit ${u.id} is still open; ignored');
        continue;
      }
      j.units[u.id] = u;
      j.pending.add(u);
      _workCame = true;
      j.pendingSinceUs[u.id] = _nowUs;
      j.unresolved.add(u.id);
      j.ran(<int>[u.id]);
      j.infraNodes.remove(u.id);
      j.cutShort.remove(u.id);
      j.movedForLack.remove(u.id);
    }
    if (j.quick case final SchedQuickClaim claim) {
      claim.ms = math.max(
        claim.ms,
        j.tookMs + _pacedMs(j, <int>[...j.unresolved]),
      );
      if (claim.ms > kSchedQuickMost.inMilliseconds) j.quick = null;
    }
    final Object? avoid = m['avoid'];
    if (avoid is Map) {
      for (final MapEntry<Object?, Object?> e in avoid.entries) {
        final int? id = int.tryParse('${e.key}');
        if (id == null) continue;
        final String node = '${e.value}';
        final String? path = j.units[id]?.path;
        // A delegated job may have run elsewhere, which only its own
        // scheduler knows, and so may one that another had before.
        if (path != null &&
            !j.session.delegated &&
            !j.handedOn &&
            !j.given.contains((node, path))) {
          _health?.phantom(node);
        }
        j.avoidOn(node, <int>[id], kSchedAvoidAsked);
      }
    }
    j.doneSent = false;
    _kick();
  }

  // ------------------------------------------------------------ job endings

  /// Ends [j] without results ([reason]: one of the kSchedEnd* values).
  void _end(
    _Job j,
    String reason, {
    Duration? etaLeft,
    Duration? waited,
    Duration? limit,
    String? why,
    bool retiring = false,
  }) {
    if (j.ended) return;
    final Map<String, Object?> rest = <String, Object?>{
      if (retiring && !j.isLease) ...<String, Object?>{
        'left': <int>[for (final SchedUnit u in j.pending) u.id],
        'seq': j.moreSeq,
        'soFar': j.soFar.toJson(),
      },
    };
    j.ended = true;
    j.cancelTimers();
    j.pending.clear();
    j.unresolved.clear();
    for (final String id in j.tasks.toList()) {
      final _Task? t = _tasks[id];
      if (t != null) _stopTask(t, SchedTaskOutcome.cancelled);
    }
    if (retiring) {
      _send(j, 'failed', <String, Object?>{
        'why': why,
        'retiring': true,
        ...rest,
      });
    } else if (j.isLease) {
      switch (reason) {
        case kSchedEndHopeless:
          _send(j, 'hopeless', <String, Object?>{
            'etaMs': etaLeft?.inMilliseconds,
            'waitedMs': waited?.inMilliseconds ?? 0,
          });
        case kSchedEndSuperseded:
          _send(j, 'superseded', const <String, Object?>{});
        default:
          _send(j, 'failed', <String, Object?>{'why': why ?? reason});
      }
    } else {
      _send(j, 'jobEnded', <String, Object?>{
        'reason': reason,
        'etaMs': etaLeft?.inMilliseconds,
        'waitedMs': waited?.inMilliseconds,
        'limitMs': limit?.inMilliseconds,
        'why': why,
      });
    }
    if (j.tasks.isEmpty) {
      _dropJob(j.key);
      j.session.jobs.remove(j.key);
    }
    _kick();
  }

  /// Stops a running task: remote ones are killed, local ones are told to
  /// stop (the client still reports localDone).
  ///
  /// One whose slot is still getting ready only loses its units: what is done
  /// there so far -- the packages, the libraries, the snapshot -- is the
  /// machine's, not the job's, and whatever runs there next begins with it.
  /// Stopped, it was done all over: 2026-12-31 two machines ended 158 s into
  /// the 182 it takes, and began again from nothing 40 ms later for the next
  /// job; nine of them the evening before, for a job sent again ten seconds
  /// later. Going on is never longer for that one by more than getting from one
  /// commit to another takes, and sooner by all that was done before.
  void _stopTask(_Task t, SchedTaskOutcome why) {
    if (t.killed || t.givenUp) return;
    if (_goesOnGettingReady(t)) {
      t
        ..stoppedAs = why
        ..units.clear()
        ..duplicateOf = null
        ..estMs = t.prepareEstMs;
      _jobs[t.job]?.tasks.remove(t.id);
      return;
    }
    t.killed = true;
    t.stoppedAs = why;
    if (t.local) {
      final _Job? j = _jobs[t.job];
      if (j != null && !j.isLease) {
        _send(j, 'cancelLocal', <String, Object?>{'task': t.id});
      }
      return;
    }
    _killRemote(t);
  }

  void _killRemote(_Task t) {
    final _RemoteNode? n = _remotes[t.node];
    if (n == null) return;
    unawaited(
      n.remote
          .kill(t.slot)
          .catchError(
            (Object e) => _log('${schedSlotLabel(t.node, t.slot)} kill: $e'),
          ),
    );
  }

  /// Whether [t], not needed any more, gets its slot ready all the same. Not a
  /// guest's, whose snapshot may no longer be sent, nor the trial of a node that
  /// kept failing, nor on one that is leaving or for a daemon that is.
  bool _goesOnGettingReady(_Task t) =>
      t.preparing &&
      t.commit != null &&
      !t.trial &&
      !_retiring &&
      _remotes[t.node]?.leaving == null;

  /// Ends what gets ready for nobody ([_stopTask]) on [node], or anywhere.
  void _stopGettingReady([String? node]) {
    for (final _Task t in _tasks.values.toList()) {
      if (t.killed || !t.givenUp || (node != null && t.node != node)) continue;
      t.killed = true;
      _killRemote(t);
    }
  }

  /// Frees the slots of [j]'s local tasks that [untaken] says nobody runs: no
  /// localDone will ever come for them. 2026-12-31 one such task had the only
  /// slot of a machine for 21 minutes, until its client went.
  void _takeBack(_Job j, bool Function(_Task t) untaken, String why) {
    for (final String id in j.tasks.toList()) {
      final _Task? t = _tasks[id];
      if (t == null || !t.local || !untaken(t)) continue;
      _log('${schedSlotLabel(t.node, t.slot)} ${t.id} taken back: $why');
      t
        ..killed = true
        ..stoppedAs ??= SchedTaskOutcome.cancelled;
      _finishTask(t, infra: why);
      _kick();
    }
  }

  /// Ends the jobs whose client was handed a local slot and did not take it
  /// ([SchedGrantHold]) for [grantTaken]: it does not read what it is sent, and
  /// would keep the slot as long as it lives.
  void _endDeaf(int now) {
    for (final _Task t in _tasks.values.toList()) {
      final String? grant = t.grant;
      if (!t.local ||
          grant == null ||
          t.taken ||
          now - t.startedUs < grantTaken.inMicroseconds) {
        continue;
      }
      final File lock = File(grant);
      // Its record goes when the holder lets go, before it says so.
      if (_heldByAnother(lock) || !schedGrantJson(lock).existsSync()) {
        t.taken = true;
        continue;
      }
      final _Job? j = _jobs[t.job];
      if (j == null) continue;
      final String why =
          'the slot it was given was not taken for '
          '${grantTaken.inSeconds} s: its client does not answer';
      _takeBack(j, (_Task o) => o.id == t.id, why);
      _end(j, kSchedEndFailed, why: why);
    }
  }

  void _finishTask(
    _Task t, {
    int? exitCode,
    String? infra,
    int? peakMb,
    String? peakNone,
    int? overCapMb,
    bool busy = false,
  }) {
    if (_tasks.remove(t.id) == null) return;
    if (t.local) _compile.end(t.id);
    // What it starts books and is measured by itself; the tree of all of them
    // is nobody's need.
    if (_jobs[t.job]?.compile == HeavyCompile.coordinator) peakMb = null;
    t.endedUs = _nowUs;
    if (t.local) _localEndedUs = _nowUs;
    final int tookMs = (_nowUs - t.startedUs) ~/ 1000;
    _jobs[t.job]?.tookMs += tookMs;
    if (_jobs[t.job]?.isLease == false &&
        infra == null &&
        exitCode != null &&
        !busy &&
        !t.killed) {
      _health?.ended(
        schedMeasuredAs(t.node),
        estMs: t.firstEstMs,
        tookMs: tookMs,
      );
    }
    if (t.kind == SchedJobKind.analyze && infra == null && !busy && !t.killed) {
      (_analyzeRuns[t.memKey] ??= <int>[]).add(tookMs);
    }
    if (t.local && peakMb != null && infra == null && !busy) {
      // This machine's measurement, like a remote batch's (_runRemote): what
      // batches of the key book here from now on (_localNode, BUG-5976).
      _peakStore.append((
        node: kSchedLocalNode,
        memKey: t.memKey,
        peakMb: peakMb,
        overCapMb: null,
        units: t.units.length,
        endedUs: _nowUs,
      ));
    }
    _journal(
      t,
      exitCode: exitCode,
      infra: infra,
      peakMb: peakMb,
      peakNone: peakNone,
      overCapMb: overCapMb,
      busy: busy,
    );
    if (t.local) {
      _dropUntakenGrant(t);
      final RandomAccessFile? lock = t.slotLock;
      if (lock != null) {
        _heldSlots.remove(t.slot);
        schedProcessLocks.remove(
          schedLockKey(File('${heavyDir.path}/slot-${t.slot}.lock')),
        );
        try {
          lock.closeSync();
        } on FileSystemException catch (e) {
          _log('slot-${t.slot}.lock close: $e');
        }
      }
    } else {
      // Its memory is back in the machine's room: a job refused there while
      // it ran may send its whole batch again (_MemShort, BUG-5978).
      for (final _Job o in _jobs.values) {
        final _MemShort? m = o.memShort[t.node];
        if (m != null && t.startedUs < m.atUs) {
          m.units = 0;
          m.freedMb += t.memMb;
          if (_nowUs < m.untilUs && m.freedMb >= (m.lackedMb ?? 1 << 40)) {
            // As much as it lacked is what it rested for: it asks again now,
            // before the next batch has the room. It stays known how often it
            // was turned down: if what has the memory is none of this
            // scheduler's, the end of a batch here says nothing of it.
            m.untilUs = _nowUs;
          }
        }
        if (m != null && m.streak == 0 && m.units <= 0 && _nowUs >= m.untilUs) {
          o.memShort.remove(t.node);
        }
      }
      final _RemoteNode? n = _remotes[t.node];
      if (n != null && t.trial && !t.healthNoted) {
        // Ended with no word on the node (cancelled, busy, refused for
        // memory, the client gone): the next trial may go.
        _noteNodeHealth(t, n, _NodeHealth.none);
      }
      if (n != null) {
        n.lastUsedUs[t.slot] = _nowUs;
        // Every remote task's end, whatever came of it: the slot is free
        // for this machine's other schedulers again (its lock stays).
        unawaited(
          n.remote
              .yieldSlot(t.slot)
              .catchError(
                (Object e) =>
                    _log('${schedSlotLabel(n.name, t.slot)} yield: $e'),
              ),
        );
      }
    }
    final _Job? j = _jobs[t.job];
    if (j != null) {
      j.tasks.remove(t.id);
      if (j.ended && j.tasks.isEmpty) {
        _dropJob(j.key);
        j.session.jobs.remove(j.key);
      }
    }
  }

  /// Deletes local task [t]'s grant files unless its holder has them
  /// locked: a client that went away before it took the grant (or never
  /// got the message) leaves nothing behind. A holder still running keeps
  /// them, and deletes them itself when it lets go.
  void _dropUntakenGrant(_Task t) {
    final String? path = t.grant;
    if (path == null) return;
    final File lock = File(path);
    if (_heldByAnother(lock)) return;
    RandomAccessFile? mine;
    try {
      // Locked while its record goes: a holder that comes for it now finds
      // either the lock taken or the record gone, never half a grant.
      mine = schedTryLock(lock);
      if (mine == null) return;
      final File record = schedGrantJson(lock);
      if (record.existsSync()) record.deleteSync();
    } on FileSystemException catch (e) {
      _log('grant ${lock.path}: $e');
    } finally {
      mine?.closeSync();
    }
    try {
      if (lock.existsSync()) lock.deleteSync();
    } on FileSystemException catch (e) {
      _log('grant ${lock.path}: $e');
    }
  }

  /// [t] (finished already) came to no verdict: whether another copy of
  /// its units runs on and stands for them -- the original [t] copied, or
  /// [t]'s copy, which becomes the original. Their units stay open.
  bool _handOverToCopy(_Job j, _Task t) {
    final String? original = t.duplicateOf;
    if (original != null) return _tasks[original]?.job == j.key;
    for (final _Task o in _tasks.values) {
      if (o.job == j.key && o.duplicateOf == t.id) {
        o.duplicateOf = null;
        return true;
      }
    }
    return false;
  }

  /// [t]'s units have their verdict: they leave the job's open set and any
  /// other copy of them stops. Only jobs whose verdict is a function of
  /// their snapshot have copies (schedKindSpeculates), so which copy came
  /// first does not decide the verdict.
  void _resolved(_Job j, _Task t) {
    j.unresolved.removeAll(t.units);
    for (final _Task other in _tasks.values.toList()) {
      if (other.job != j.key) continue;
      if (other.duplicateOf == t.id || t.duplicateOf == other.id) {
        _stopTask(other, SchedTaskOutcome.speculativeLost);
      }
    }
  }

  void _maybeDone(_Job j) {
    if (j.isLease || j.ended || j.doneSent) return;
    if (j.pending.isNotEmpty ||
        j.unresolved.isNotEmpty ||
        j.tasks.any((String id) => !(_tasks[id]?.givenUp ?? false))) {
      return;
    }
    // The job stays open (the client may add units with more() or end it
    // with cancel); maxRun keeps counting, it limits the whole job.
    j.doneSent = true;
    j.waitTimer?.cancel();
    _send(j, 'jobDone', <String, Object?>{'seq': j.moreSeq});
    _log('${j.key} done');
  }

  // ------------------------------------------------------------- placement

  void _kick() {
    if (_kickQueued || _stopped) return;
    _kickQueued = true;
    scheduleMicrotask(() {
      _kickQueued = false;
      _round();
    });
  }

  void _round() {
    if (_stopped) return;
    try {
      _roundBody();
    } on Object catch (e, st) {
      _health?.error();
      _log('placement round failed: $e\n$st');
      for (final _Job j in _jobs.values.toList()) {
        if (j.ended || j.doneSent || j.pending.isEmpty) continue;
        _end(j, kSchedEndFailed, why: 'scheduler error: $e');
      }
    }
    if (_retiredDone) unawaited(_shutdown('retired'));
  }

  void _roundBody() {
    final int now = _nowUs;
    // What was getting ready then, and came to nothing.
    if (_retiring) _handOver();
    _expire(now);
    for (final _Job j in _jobs.values) {
      if (j.projectRoot != null && j.pending.isNotEmpty && j.remoteAllowed) {
        _mayUploadGuest(j);
      }
    }
    _checkPlaceable(now);
    final bool asked = _workCame;
    if (_workCame) {
      _workCame = false;
      _wantNodes();
    }
    if (_compileWaits) _compile.look();
    final SchedWorldExtras extras = _extras();
    final List<SchedPlacement> placements = _anyUnbegun
        ? place(_world(now, forPlacement: true), extras: extras)
        : const <SchedPlacement>[];
    for (final SchedPlacement p in placements) {
      _start(p, now);
    }
    _compileNeed = _compileWaits ? schedCompileNeed(_world(now)) : 0;
    if (_compileTimer == null) _tendCompiles();
    final List<_Job> waiting = <_Job>[
      for (final _Job j in _jobs.values)
        if (j.waiting && j.pending.isNotEmpty) j,
    ];
    if (waiting.isEmpty && !_urgentMatters) {
      _urgent = kSchedUrgentNone;
      return;
    }
    SchedWorld world = _world(now);
    waiting.sort(_lineOrder(_settleUrgent(world)));
    SchedWorldExtras then = extras.withUrgent(_urgent);
    Map<String, Duration?> gone() =>
        schedGivingUp(world, extras: then, eta: _etaOf);
    Map<String, Duration?> givingUp = gone();
    if (!asked && givingUp.isNotEmpty) {
      // What runs may have turned out slower since the last work came: nobody
      // is sent away before it is known that no machine is asked for it.
      _wantNodes();
      world = _world(now);
      _settleUrgent(world);
      then = extras.withUrgent(_urgent);
      givingUp = gone();
    }
    final List<SchedNodeWait> Function(String job) waits = schedWaitsIn(
      world,
      extras: then,
    );
    for (int i = 0; i < waiting.length; i++) {
      _updateWaiting(waiting[i], i, world, then, waits, now, givingUp);
    }
  }

  /// [eta]; null too when it fails.
  Duration? _etaOf(
    SchedWorld world,
    String job, {
    SchedWorldExtras extras = const SchedWorldExtras(),
  }) {
    try {
      return eta(world, job, extras: extras);
    } on Object catch (e, st) {
      _log('eta for $job failed: $e\n$st');
      return null;
    }
  }

  /// The line waiting jobs are told their place in (`queued.ahead`,
  /// --status): class first (SchedPriority, higher first, as placement
  /// serves them, the urgent jobs of [last] behind the others), then arrival.
  static int Function(_Job a, _Job b) _lineOrder(Set<String> last) {
    int rank(_Job j) => schedServiceRank(
      j.priority,
      j.assistHosted,
      quick: j.quick != null,
      urgentSpent: last.contains(j.key),
    );
    return (_Job a, _Job b) {
      final int c = rank(b).compareTo(rank(a));
      if (c != 0) return c;
      final int t = a.submittedUs.compareTo(b.submittedUs);
      return t != 0 ? t : a.key.compareTo(b.key);
    };
  }

  /// Whether anything waits for a slot to begin: pending, or booked on one
  /// that is still getting ready.
  bool get _anyUnbegun =>
      _tasks.values.any(
        (_Task t) =>
            t.preparing &&
            !t.givenUp &&
            !(_jobs[t.job] != null && _drainingForHandOver(_jobs[t.job]!)),
      ) ||
      _jobs.values.any(
        (_Job j) =>
            !j.ended &&
            !j.doneSent &&
            j.pending.isNotEmpty &&
            !_drainingForHandOver(j),
      );

  void _expire(int now) {
    for (final _RemoteNode n in _remotes.values) {
      n.busyUntilUs.removeWhere((int _, int until) => until <= now);
      n.restUntilUs.removeWhere((int _, int until) => until <= now);
    }
  }

  SchedWorldExtras _extras() => SchedWorldExtras(
    jobCommit: <String, String>{
      for (final _Job j in _jobs.values)
        if (j.snapshot != null) j.key: j.snapshot!.commit,
    },
    quickLeftHereMs: _quickLeftMs(_nowUs, here: true),
    quickLeftElsewhereMs: _quickLeftMs(_nowUs, here: false),
    urgent: _urgent,
  );

  /// [node]'s test speed for placement: the measured average corrected by
  /// its test batches running now (sched_policy.dart schedLiveSpeed), so a
  /// loaded node looks slow while its batch still runs, not only once it
  /// ends and is recorded. Only of the app's tests: what an integration run
  /// takes is on another scale. Its guesses count as the most they should take
  /// (sched_work.dart schedSpeedMostWeightMs), a short batch as
  /// [kSchedSpeedLeastMs], and to that comes what a batch is at before its
  /// first test ([_loadMsOn]): a runner that starts and compiles is no load.
  double _liveSpeed(String node, int now) => schedLiveSpeed(
    _factor(node, SchedJobKind.test),
    <({int ranMs, int weightMs})>[
      for (final _Task t in _tasks.values)
        if (t.node == node && t.kind == SchedJobKind.test)
          if (_jobs[t.job] case final _Job j?)
            if (schedSpeedMostWeightMs(j.kind, j.work, _unitsOf(j, t.units))
                case final int weightMs?)
              (
                // Not the time its slot took to get ready.
                ranMs: t.local
                    ? math.max(
                        0,
                        (now - t.startedUs) ~/ 1000 - (t.copyPrepareMs ?? 0),
                      )
                    : t.ranUs == 0
                    ? 0
                    : (now - t.ranUs) ~/ 1000,
                weightMs:
                    math.max(weightMs, kSchedSpeedLeastMs) +
                    (_loadMsOn(node, now) ?? kSchedLoadUsualMs),
              ),
    ],
  );

  /// This machine as a node: its slots, light lanes, budget and what
  /// others (older tools, a retiring daemon) hold of them. The one place
  /// this machine's capacity is put together: the policy, the wait reason
  /// ([_whyWaiting]), the slot taken at start ([_takeLocalSlot]) and the
  /// status all read it. 2026-11-30: foreign light lanes were counted only
  /// by the wait reason, so the policy put an analyze on a lane an older
  /// tool held.
  SchedNode _localNode(int now) => SchedNode(
    name: kSchedLocalNode,
    platform: platform,
    capabilities: _localCaps,
    slots: slots,
    lightSlots: kLightSlotCount,
    memBudgetMb: budgetMb,
    attended: attended,
    // Whatever has the processors slows all that runs here: tests show it in
    // what they take ([_liveSpeed]), a compile or a program of somebody else's
    // only in what is asked of them together.
    speed: math.max(
      _liveSpeed(kSchedLocalNode, now),
      _factor(kSchedLocalNode, SchedJobKind.test) * _cpuSlowed,
    ),
    loadMs: _loadMsOn(kSchedLocalNode, now),
    measuredMb: _measuredOn(kSchedLocalNode),
    guestMost: heavyGuestMost(Platform.numberOfProcessors),
    compileThreads: _compile.threads,
    compileOthers: _compile.others,
    foreignBookedMb: _foreign.fold<int>(
      _othersMb,
      (int s, _Foreign f) => s + f.mb,
    ),
    foreignSlots: _foreign.where((_Foreign f) => f.slot < slots).length,
    foreignLanes: <int>{
      for (final _Foreign f in _foreign)
        if (f.slot >= kLightSlotBase) f.slot,
    },
    foreignWorktrees: <SchedWorktree>{
      for (final _Foreign f in _foreign)
        if (f.worktree != null) f.worktree!,
    },
    lockedWorktrees: _locked,
    cpuMilli: cpuCores == null ? null : cpuCores! * 1000,
    cpuOthersMilli: _cpuOthers,
  );

  /// The worktrees of waiting work whose lock somebody has who has no slot of
  /// this scheduler for it: the native library build of a checkout
  /// (host_native_libs.dart), a tool that does not ask (heavy_job.dart). Like
  /// one that another scheduler's run has: nothing that needs it gets a slot,
  /// to wait there for the lock (BUG-7135, a 3 minute test that had one for
  /// an hour).
  Set<SchedWorktree> _locked = const <SchedWorktree>{};

  void _lookAtLocks() {
    final Set<SchedWorktree> ours = <SchedWorktree>{
      for (final _Task t in _tasks.values) ?t.worktreeExclusive,
    };
    final Map<SchedWorktree, String> wanted = <SchedWorktree, String>{
      for (final _Job j in _jobs.values)
        if (!j.ended &&
            j.localAllowed &&
            j.locksWorktree &&
            j.pending.isNotEmpty)
          if ((j.worktree, j.worktreeRoot) case (
            final SchedWorktree w,
            final String root,
          ))
            w: root,
    };
    final Set<SchedWorktree> now = <SchedWorktree>{
      for (final MapEntry<SchedWorktree, String>(
            key: SchedWorktree w,
            value: String root,
          )
          in wanted.entries)
        if (!ours.contains(w) && heavyWorktreeLockHeld(root)) w,
    };
    if (now.length == _locked.length && now.containsAll(_locked)) return;
    _log(
      'worktrees locked by others: '
      '${now.isEmpty ? 'none' : now.map((SchedWorktree w) => w.key).join(', ')}',
    );
    _locked = now;
    _kick();
  }

  List<SchedNode> _nodes(int now) {
    return <SchedNode>[
      _localNode(now),
      for (final _RemoteNode n in _remotes.values)
        SchedNode(
          name: n.name,
          platform: n.remote.platform,
          capabilities: n.capabilities,
          slots: n.remote.slots,
          memBudgetMb: n.memBudgetMb,
          memRoomMb: n.memRoomMbAt(now),
          measuredMb: _measuredOn(n.name),
          standby: n.remote.standby,
          ownPlatformOnly: n.ownPlatformOnly,
          cloud: n.remote is SchedWakeable,
          guestWarm: n.guestWarmAt(now),
          guestProbePending: switch (n.remote) {
            final SchedWakeable w => !w.there,
            _ => false,
          },
          askable: _spare?.contains(n.name),
          arrivingMs: switch (n.remote) {
            final SchedWakeable w
                when !n.healthy &&
                    n.leaving == null &&
                    !_clouds.out.contains(SchedCloudProvider.ofNode(n.name)) =>
              schedWakeableArrivingMs(w),
            _ => null,
          },
          coming: switch (n.remote) {
            final SchedWakeable w =>
              w.coming &&
                  !_clouds.out.contains(SchedCloudProvider.ofNode(n.name)),
            _ => false,
          },
          sparing: switch (n.remote) {
            final SchedWakeable w => w.sparing,
            _ => false,
          },
          reserveWhy: switch ((n.remote, SchedCloudProvider.ofNode(n.name))) {
            (final SchedWakeable w, final SchedCloudProvider p) =>
              n.healthy || w.there || w.coming ? null : _reserveWhy(p),
            _ => null,
          },
          speed: math.max(
            _liveSpeed(n.name, now),
            _factor(n.name, SchedJobKind.test) * n.slowedAt(now),
          ),
          overheadMs: schedOverheadMs(
            _overheads[schedMeasuredAs(n.name)] ?? const <int>[],
          ),
          loadMs: _loadMsOn(n.name, now),
          prepareMs: _prepareMsOn(n.name, now, fresh: false),
          freshPrepareMs: _prepareMsOn(n.name, now, fresh: true),
          healthy: n.healthy,
          unhealthyWhy: n.healthy ? null : n.unhealthyWhy,
          trialOnly: n.quarantine?.state == SchedQuarantineState.trialOpen,
          flutterVersion: n.flutterVersion,
          cannotPrepare: n.cannotPrepareAt(now),
          busySlots: <int>{
            for (final int s in <int>{
              ...n.busyUntilUs.keys,
              ...n.restUntilUs.keys,
              ...n.elsewhere.keys,
              if (n.leaving != null)
                for (int i = 0; i < n.remote.slots; i++) i,
            })
              if (!_tasks.values.any(
                (_Task t) => t.node == n.name && t.slot == s,
              ))
                s,
          },
          warm: <int, String>{
            for (int i = 0; i < n.remote.slots; i++)
              if (_tasks.values
                          .where(
                            (_Task t) =>
                                t.node == n.name && t.slot == i && t.preparing,
                          )
                          .firstOrNull
                          ?.commit ??
                      n.remote.warmCommit(i)
                  case final String c)
                // Once it is free: what it is getting ready for.
                i: c,
          },
        ),
    ];
  }

  /// [SchedNode.loadMs] of [node] (for a cloud machine: of its provider's).
  int? _loadMsOn(String node, int now) =>
      node == kSchedLocalNode && _restedHere(now)
      ? null
      : schedOverheadMs(_loads[schedMeasuredAs(node)] ?? const <int>[]);

  /// Whether this machine has had nothing to run for [kSchedRested]: what it
  /// was measured at before then (its speed, what compiling takes) says nothing
  /// any more. Unlike the others it is somebody's to work on, and what made it
  /// slow is most likely over: with speed 10 still on record, an idle machine had
  /// a cloud machine asked for two minutes of work (BUG-6921). If it is not over,
  /// the next batch shows it while it runs.
  bool _restedHere(int now) =>
      now - _localEndedUs >= kSchedRested.inMicroseconds &&
      !_tasks.values.any((_Task t) => t.local);

  /// When the last task here ended.
  int _localEndedUs = 0;

  /// What getting ready on [node] takes, [fresh] or from another commit: as
  /// measured there (for a cloud machine: on all of its provider), or as long
  /// as one is at it now and not done, if that is more.
  int? _prepareMsOn(String node, int now, {required bool fresh}) {
    final String as = schedMeasuredAs(node);
    int? ms = schedOverheadMs(
      (fresh ? _freshPrepares : _prepares)[as] ?? const <int>[],
    );
    for (final _Task t in _tasks.values) {
      if (!t.preparing ||
          t.kind == SchedJobKind.guest ||
          t.fresh != fresh ||
          schedMeasuredAs(t.node) != as) {
        continue;
      }
      final int so = (now - t.startedUs) ~/ 1000;
      if (so > (ms ?? t.prepareEstMs)) ms = so;
    }
    return ms;
  }

  /// What a batch of [j] is held to and estimated to take on [n], and what
  /// the machine keeps free (worker_proc.sh DIST_MEM_*): the one place the
  /// numbers sent with a remote batch are made. The need is held to the
  /// node's limit (schedRemoteCapMb, schedRemoteLimitMb), so its worker can
  /// always admit it once the machine's memory is free enough.
  ///
  /// A test batch of [units] suites needs what batches of its size took
  /// there ([_batchMeasuredOn]) when that is less than the key's
  /// measurement over every size (BUG-5917): the latter is its fattest
  /// batches' and kept a 16 GB Mac from ever admitting 2 suites.
  ///
  /// An estimate -- anything but what batches of the job's own memory key
  /// measured there -- is also held to the node's room (SchedNode.memRoomMb,
  /// what its worker could admit with no fushi work on the machine): asked
  /// for more, the worker turns the batch down every time, however idle the
  /// machine (2026-12-08: an unmeasured analyze estimated at self-mac's
  /// 13056 MB limit against 11.5 GB available idle). A measurement past the
  /// room is not cut down: the job waits for the node instead ([_jobView]).
  ///
  /// One holding [heavy] heavy suites (SchedUnit.memHeavy) needs at least
  /// what those take (schedMemHeavyNeedMb), however small its size class
  /// measured (BUG-5993); that floor is part of the estimate, so it too is
  /// held to the room when the job's own key is unmeasured there.
  SchedRemoteMemory _remoteMemory(
    _Job j,
    _RemoteNode n, {
    int? units,
    int heavy = 0,
  }) {
    _refreshPeaks();
    final int capMb = schedRemoteCapMb(
      j.localCapMb,
      n.memTotalMb,
      share: n.remote.memBudgetShare,
      dedicatedMemory: n.remote.dedicatedMemory,
      pastCapMb: _pastCap[schedMeasuredAs(n.name)]?[j.memKey],
    );
    final int need = schedRemoteNeedMb(
      measuredMb: schedLeastMeasured(
        schedMeasuredOrPrior(_measuredOn(n.name), j.memKeys),
        units == null ? null : _batchMeasuredOn(n.name, j.memKeys, units),
      ),
      memMb: j.memMb,
      capMb: capMb,
      heavyMb: schedMemHeavyNeedMb(heavy),
    );
    final int? room = n.memRoomMbAt(_nowUs);
    final bool measured = _measuredOn(n.name).containsKey(j.memKey);
    // Never held to a room of 0: DIST_MEM_NEED_MB=0 is "no estimate" to the
    // worker, which then admits the batch unchecked (worker_proc.sh
    // wp_mem_admit) -- on the very machine with no room at all. A node
    // without room is unavailable to every job instead ([_roomOf]).
    int admission = need;
    if (room != null && room > 0 && !measured && need > room) {
      admission = room;
      // A first file-only analyze has no peak for its own scope. Asking
      // for the entire last probe leaves no room for SSH / worker startup
      // jitter (seven idle Mac refusals were 6-176 MiB short). Keep the full
      // scheduler booking, worker floor and cap. Only the provisional
      // admission estimate gets a margin of at most 1/32 and 192 MiB.
      if (j.work case SchedAnalyzeWork(:final paths)
          when paths.isNotEmpty &&
              paths.every((path) => path.endsWith('.dart'))) {
        final int margin = room ~/ 32;
        admission -= margin < 192 ? margin : 192;
      }
    }
    if (!measured &&
        n.remote is SchedWakeable &&
        j.kind == SchedJobKind.analyze &&
        distAnalyzeScopeParent(j.memScope ?? '') == kDistAppPackage &&
        admission > kSchedCloudAnalyzeMb) {
      admission = kSchedCloudAnalyzeMb;
    }
    return SchedRemoteMemory(
      capMb: capMb,
      needMb: admission,
      floorMb: schedRemoteReserveMb(
        n.memTotalMb,
        dedicatedMemory: n.remote.dedicatedMemory,
      ),
    );
  }

  /// The most units under [below] whose batch of job [j] needs on [n] no
  /// more than [roomMb] (_remoteMemory, by size class); null: none.
  int? _unitsThatFit(
    _Job j,
    _RemoteNode n, {
    required int below,
    required int roomMb,
  }) {
    // The need follows the size class (schedUnitsClass): the biggest batch
    // of each class below is enough to ask about.
    int u = below - 1;
    while (u >= 1) {
      if (_remoteMemory(j, n, units: u).needMb <= roomMb) return u;
      u = schedUnitsClass(u) ~/ 2;
    }
    return null;
  }

  /// The worker of [n] had [roomMb] to grant when it admitted [t]: every
  /// job held to a most units there by an earlier refusal is held to what
  /// fits in that instead, more or fewer (_MemShort, BUG-6441). As many as
  /// were refused go again only once the room covers what they asked for.
  void _roomSeen(_RemoteNode n, _Task t, int roomMb) {
    for (final _Job j in _jobs.values) {
      final _MemShort? m = j.memShort[n.name];
      final int? needMb = m?.refusedNeedMb;
      // Admitted before that refusal: older news than the refusal's own.
      if (m == null || needMb == null || t.startedUs <= m.atUs) continue;
      final bool heavyBlocked =
          m.heavyBlocked && roomMb < schedMemHeavyNeedMb(1);
      final int? fits = _unitsThatFit(
        j,
        n,
        below: heavyBlocked || roomMb >= needMb
            ? j.pending.length + 1
            : m.refusedUnits,
        roomMb: roomMb,
      );
      if (fits == null) continue;
      if (heavyBlocked) {
        m.ordinaryUnits = fits;
        continue;
      }
      m
        ..heavyBlocked = false
        ..ordinaryUnits = null
        ..units = roomMb >= needMb && fits >= j.pending.length ? 0 : fits;
      if (m.units <= 0 && _nowUs >= m.untilUs) j.memShort.remove(n.name);
    }
  }

  /// SchedJob.copyPrepareMs of [j]: what the pool has, less what the batches
  /// running now have of it.
  int _copyPrepareMs(_Job j) {
    final String? tree = j.copiesTree;
    if (j.localCopies == null || tree == null) return 0;
    return schedCheckoutPrepareMs(
      heavyDir,
      tree: tree,
      inUse: _tasks.values.where((_Task t) => t.copyPrepareMs != null).length,
    );
  }

  /// What a batch of [units] under the first of [keys] measured on [node]
  /// needs there by the batches of its size class (schedBatchMeasuredMb);
  /// null for a key of a fixed shape (an analyze, a build: one size) or
  /// with too few such batches.
  int? _batchMeasuredOn(String node, List<String> keys, int units) {
    final Map<String, List<SchedPeakSample>>? byKey =
        _peaks[schedMeasuredAs(node)];
    if (byKey == null) return null;
    for (final String k in keys) {
      final List<SchedPeakSample>? samples = byKey[k];
      if (samples == null) continue;
      if (schedMemKeyFixedShape(k)) return null;
      return schedBatchMeasuredMb(samples, units);
    }
    return null;
  }

  /// What each node gets wrong on its own (sched_node_wary.dart): the ledger
  /// as last read, what the nodes ran, and what comes of them.
  File get _faultLedger => File('${heavyDir.path}/$kDistNodeFaultsFile');
  (DateTime, int)? _faultStamp;
  List<DistNodeFault> _faults = const <DistNodeFault>[];
  final Map<String, List<SchedClassRuns>> _classRuns =
      <String, List<SchedClassRuns>>{};
  Map<String, SchedNodeWary> _wary = const <String, SchedNodeWary>{};
  int _waryUs = 0;

  void _noteClassRuns(String node, SchedClassRuns runs) {
    final List<SchedClassRuns> of = _classRuns[node] ??= <SchedClassRuns>[];
    of
      ..add(runs)
      ..removeWhere(
        (SchedClassRuns r) =>
            r.atUs < runs.atUs - kSchedWaryWindow.inMicroseconds,
      );
  }

  /// Node -> what it is kept off, the ones with anything only. Read again when
  /// the ledger changed (looked at every few seconds) and as time goes by.
  Map<String, SchedNodeWary> _waryNow(int now) {
    if (now - _waryUs < kSchedWaryEvery.inMicroseconds) return _wary;
    _waryUs = now;
    final FileStat stat = _faultLedger.statSync();
    final (DateTime, int) stamp = (stat.modified, stat.size);
    if (stat.type == FileSystemEntityType.notFound) {
      return _wary = const <String, SchedNodeWary>{};
    }
    if (stamp != _faultStamp) {
      _faultStamp = stamp;
      _faults = readNodeFaults(
        _faultLedger,
        sinceUs: now - kSchedWaryLedger.inMicroseconds,
      );
    }
    final Map<String, SchedNodeWary> next = <String, SchedNodeWary>{};
    for (final String node in <String>{
      for (final DistNodeFault f in _faults) f.node,
    }) {
      final SchedNodeWary w = schedNodeWary(
        faults: _faults.where((DistNodeFault f) => f.node == node),
        runs: _classRuns[node] ?? const <SchedClassRuns>[],
        nowUs: now,
      );
      if (!w.idle) next[node] = w;
      if (w.text.isNotEmpty != (_wary[node] != null)) {
        _log('$node: ${w.idle ? 'gets everything again' : w.text}');
      }
    }
    return _wary = next;
  }

  /// [spare]: the nodes, when some is to be passed over for what it gets wrong
  /// ([_waryNow]). For placing only: what a unit may never run on is judged
  /// without.
  SchedJob _jobView(
    _Job j, {
    List<SchedNode>? spare,
    Map<String, Set<int>>? avoid,
  }) {
    if (spare != null && j.work is SchedTestWork) {
      final String package = (j.work! as SchedTestWork).package;
      final int now = _nowUs;
      final Map<String, Set<int>> avoid = schedAvoidWary(
        _jobView(j),
        spare,
        (SchedNode n, SchedUnit u) =>
            now - (j.pendingSinceUs[u.id] ?? now) <
                kSchedWaryWait.inMicroseconds &&
            (_wary[n.name]?.of(distFaultSuite(package, u.path), u) ?? false),
        booked: <({String node, SchedUnit unit})>[
          for (final String id in j.tasks)
            if (_tasks[id] case final _Task t when t.preparing)
              for (final SchedUnit u in _unitsOf(j, t.units))
                (node: t.node, unit: u),
        ],
      );
      return _jobView(j, avoid: avoid);
    }
    final ({Map<String, String> why, Map<String, int> units}) room = _roomOf(j);
    int speculative = 0;
    int gone = 0;
    for (final String id in j.tasks) {
      if (_tasks[id]?.duplicateOf != null) speculative++;
      if (_tasks[id]?.givenUp ?? false) gone++;
    }
    return SchedJob(
      id: j.key,
      session: j.session.id,
      kind: j.kind,
      submittedUs: j.submittedUs,
      pending: List<SchedUnit>.unmodifiable(j.pending),
      running: j.tasks.length - gone,
      runningSpeculative: speculative,
      localAllowed: j.localAllowed,
      remoteAllowed: j.remoteAllowed,
      guestTools: schedGuestCloudTools(j.work),
      remoteWhy: drivesRemotes ? null : kSchedPrivateRemoteWhy,
      nodes: j.nodes,
      avoid:
          avoid ??
          <String, Set<int>>{
            for (final MapEntry<String, Set<int>> e in j.avoid.entries)
              e.key: Set<int>.of(e.value),
          },
      avoidWhy: j.avoidWhy,
      memMb: _beyondParentMb(j),
      cpuMilli: _cpuMilliOf(j),
      capMb: j.localCapMb,
      memMeasured: j.memMeasured || _parentOf(j) != null,
      memScope: j.memScope,
      compile: j.compile,
      threads: j.threads,
      analyzesTrees: switch (j.work) {
        SchedAnalyzeWork(:final String dir, :final List<String> paths) =>
          dir == kDistAppPackage &&
              paths.isNotEmpty &&
              !paths.any((String p) => p.endsWith('.dart')),
        _ => false,
      },
      light: j.light,
      worktreeExclusive: j.worktreeExclusive,
      localCopies: j.localCopies,
      locksWorktree: j.locksWorktree,
      copyPrepareMs: _copyPrepareMs(j),
      flutterVersion: j.flutterVersion,
      prepareKey: j.prepareKey,
      blockedSinceUs: j.blockedSinceUs,
      priority: j.priority,
      assistHosted: j.assistHosted,
      quick: j.quick != null,
      waitLeft: switch (j.waitMax) {
        final Duration most when j.waiting =>
          most - Duration(microseconds: _nowUs - j.requestedUs),
        _ => null,
      },
      cloudProviders: j.session.cloudProviders,
      memShortWhy: <String, String>{
        ...room.why,
        for (final MapEntry<String, _MemShort> e in j.memShort.entries)
          if (_nowUs < e.value.untilUs) e.key: e.value.why,
      },
      memShortUnits: <String, int>{
        ...room.units,
        for (final MapEntry<String, _MemShort> e in j.memShort.entries)
          if (e.value.limit case final int limit when limit > 0)
            e.key: switch (room.units[e.key]) {
              final int r? when r < limit => r,
              _ => limit,
            },
      },
      isolateHeavy: <String>{
        for (final e in j.memShort.entries)
          if (e.value.units > 0 && e.value.ordinaryUnits != null) e.key,
      },
      memShortCongested: <String>{
        for (final MapEntry<String, _MemShort> e in j.memShort.entries)
          if (e.value.congested && _nowUs < e.value.untilUs) e.key,
      },
    );
  }

  /// What a batch of [j] books of this machine's processors: a compile the
  /// threads that are its own (the pool lends it what the rest leaves), one that
  /// only starts such compiles nothing, all else what runs of its key kept busy.
  int _cpuMilliOf(_Job j) => cpuCores == null
      ? 0
      : switch (j.compile) {
          HeavyCompile.coordinator => 0,
          HeavyCompile.jobserver || HeavyCompile.fixed => j.threads * 1000,
          HeavyCompile.shared || HeavyCompile.sharedFixed || null => switch ((
            _cpuBook.of(j.cpuKey),
            j.cpuAsk,
          )) {
            (final int measured, final int ask) => math.min(measured, ask),
            (final int? measured, final int? ask) =>
              measured ?? ask ?? schedCpuGuess(j.kind, cpuCores!),
          },
        };

  /// This machine's cores, when work is booked against them.
  late final int? cpuCores;
  late final SchedCpuBook _cpuBook = SchedCpuBook(heavyDir);
  late final SchedCpuLook? Function(int booked)? _cpuLook;

  /// SchedNode.cpuOthersMilli, in whole cores: less is no news.
  int _cpuOthers = 0;

  /// How many times over what runs here, all of it, asks for the processors: at
  /// least 1.
  double _cpuSlowed = 1;

  Map<String, String> _startCompile(HeavyCompile how, _Job j, _Task t) {
    _keepBooked(starting: t);
    return _compile.start(
      t.id,
      how,
      amongOthers:
          _jobs[_parentOf(j)?.job]?.compile == HeavyCompile.coordinator,
      waiting: _compileWaits,
      own: j.threads,
    );
  }

  /// The pool lends compiles what the other work here has not booked.
  void _keepBooked({_Task? starting}) {
    int milli = 0;
    for (final _Task t in _tasks.values) {
      if (t.local && t != starting && _compile.givenTo(t.id) == 0) {
        milli += t.cpuMilli;
      }
    }
    _compile.kept = (milli / 1000).ceil();
  }

  void _lookAtCpu({bool kick = true}) {
    if (cpuCores == null) return;
    _cpuBook.refresh();
    _keepBooked();
    int booked = 0;
    for (final _Task t in _tasks.values) {
      if (!t.local) continue;
      booked += math.max(t.cpuMilli, _compile.givenTo(t.id) * 1000);
    }
    final SchedCpuLook? look = _cpuLook?.call(booked);
    if (look == null) return;
    if (look.busy >= cpuCores! * 950) {
      for (final _Task t in _tasks.values) {
        if (t.local) t.crowded = true;
      }
    }
    final int others = look.others ~/ 1000 * 1000;
    _cpuSlowed = math.max(1, (booked + others) / (cpuCores! * 1000));
    if (others == _cpuOthers) return;
    final bool more = others < _cpuOthers;
    _cpuOthers = others;
    if (_jobs.values.any((_Job j) => j.localAllowed && j.pending.isNotEmpty)) {
      _event(
        'cpu',
        '${others ~/ 1000} of $cpuCores cores busy beyond the '
            '${(booked / 1000).toStringAsFixed(1)} booked',
      );
    }
    if (more && kick) _kick();
  }

  _Task? _parentOf(_Job j) => j.parent == null ? null : _tasks[j.parent];

  /// What [j] books here: a step of a run that waits for it has what that run
  /// booked, less what its other steps have, and books only what it needs more.
  int _beyondParentMb(_Job j) {
    final _Task? parent = _parentOf(j);
    if (parent == null) return j.memMb;
    final Map<String, int> measured = _measuredOn(kSchedLocalNode);
    int needs = measured[j.memKey] ?? j.memMb;
    int booked = parent.memMb;
    for (final _Task t in _tasks.values) {
      final _Job? o = _jobs[t.job];
      if (o == null || o.parent != j.parent || identical(o, j)) continue;
      needs += measured[o.memKey] ?? o.memMb;
      booked += t.memMb;
    }
    return math.max(0, needs - booked);
  }

  /// What the remote nodes' rooms (SchedNode.memRoomMb) say of job [j]:
  /// the nodes where even its smallest batch needs more than the room --
  /// unavailable to it for now, like a refusal of its worker but known
  /// before any batch is sent, and never congestion (the room already
  /// counts every fushi work there as free: what holds the memory is
  /// something else) -- and, for the others, the most units whose batch
  /// needs no more than the room ([_unitsThatFit]). The room moves with
  /// what else the machine runs, so this is asked again every round.
  ({Map<String, String> why, Map<String, int> units}) _roomOf(_Job j) {
    final Map<String, String> why = <String, String>{};
    final Map<String, int> units = <String, int>{};
    if (!j.remoteAllowed || j.pending.isEmpty) return (why: why, units: units);
    final int now = _nowUs;
    final bool splits =
        j.kind == SchedJobKind.test || j.kind == SchedJobKind.itest;
    for (final _RemoteNode n in _remotes.values) {
      final int? room = n.memRoomMbAt(now);
      if (room == null) continue;
      final int one = _remoteMemory(j, n, units: 1).needMb;
      // A room of 0 admits no batch, whatever it needs.
      if (room <= 0 || one > room) {
        why[n.name] =
            'its room is $room MB (what its worker admits with no other '
            'fushi work there) < the $one MB a batch of this needs';
        continue;
      }
      if (!splits) continue;
      final int? fit = _unitsThatFit(
        j,
        n,
        below: j.pending.length + 1,
        roomMb: room,
      );
      if (fit != null && fit < j.pending.length) units[n.name] = fit;
    }
    return (why: why, units: units);
  }

  SchedWorld _world(int now, {bool forPlacement = false}) {
    final List<SchedRunning> running = <SchedRunning>[
      for (final _Task t in _tasks.values)
        SchedRunning(
          task: t.id,
          // Of no job any more: only its slot is still taken.
          job: t.givenUp ? '' : t.job,
          node: t.node,
          slot: t.slot,
          units: t.units,
          memMb: t.memMb,
          startedUs: t.startedUs,
          estMs: t.estMs,
          light: t.light,
          worktreeExclusive: t.worktreeExclusive,
          duplicateOf: t.duplicateOf,
          guest: t.kind == SchedJobKind.guest,
          threads: t.local ? _compile.ownOf(t.id) : 0,
          cpuMilli: t.cpuMilli,
          preparing:
              t.preparing &&
                  t.duplicateOf == null &&
                  (!forPlacement ||
                      _jobs[t.job] == null ||
                      !_drainingForHandOver(_jobs[t.job]!))
              ? (
                  estMs: t.prepareEstMs,
                  units: _jobs[t.job] == null
                      ? const <SchedUnit>[]
                      : _unitsOf(_jobs[t.job]!, t.units),
                )
              : null,
        ),
    ];
    final List<SchedNode> nodes = _nodes(now);
    final Map<String, SchedNodeWary> wary = _waryNow(now);
    return SchedWorld(
      nowUs: now,
      nodes: nodes,
      jobs: <SchedJob>[
        for (final _Job j in _jobs.values)
          if (!j.ended &&
              !j.doneSent &&
              (j.pending.isNotEmpty || j.tasks.isNotEmpty) &&
              (!forPlacement || !_drainingForHandOver(j)))
            _jobView(j, spare: wary.isEmpty ? null : nodes),
      ],
      running: running,
    );
  }

  /// The world as the policy would see it now (tests, status).
  SchedWorld debugWorld() => _world(_nowUs);

  /// Tests: ends [node]'s quarantine rest now (its trial may go).
  void debugEndQuarantineRest(String node) {
    final _RemoteNode? n = _remotes[node];
    if (n == null) return;
    n.update((SchedRemoteNodeState s) => s.quarantineUntilUs = 0);
    _kick();
  }

  /// Tests: [task] has been getting ready for [by] longer than it has.
  void debugLatePreparing(String task, Duration by) {
    _tasks[task]!.startedUs -= by.inMicroseconds;
    _kick();
  }

  /// Tests: [key] was prepared on [node] ([_preparedOn]).
  void debugPrepared(String key, String node) {
    final Set<String> on = _preparedOn.remove(key) ?? <String>{};
    _preparedOn[key] = on..add(node);
  }

  /// Tests: probes every remote node now.
  void debugProbeAll() => _probeAll(force: true);

  /// Tests: takes [path] as the workers config, as a client's hello does.
  void debugUseConfig(String path) => _useConfig(path);

  /// Gives every pending unit without a way out a definite end. The one
  /// judgment is the policy's (sched_policy.dart schedUnitOutlet: the same
  /// feasibility placement uses, with this round's nodes -- busy slots
  /// included -- and avoid lists), asked for every pending unit in every
  /// round, so a verdict never goes stale: never placeable -> unplaceable now; stalled -> unplaceable
  /// once stalled for [stalledFor] in total since it last ran. Failures
  /// only ever narrow the way out ([_remoteFailed]: avoid lists), so every
  /// unit ends: run, run here, or handed back.
  void _checkPlaceable(int now) {
    List<SchedNode>? nodes;
    // Read from files: once, not for every unit.
    late final List<SchedNode> coming = <SchedNode>[
      for (final SchedNode n in nodes!)
        if (_remotes[n.name]?.remote case final SchedWakeable w
            when w.arriving != null)
          n,
    ];

    for (final _Job j in _jobs.values.toList()) {
      if (j.ended ||
          j.doneSent ||
          j.pending.isEmpty ||
          _drainingForHandOver(j)) {
        j.stalledSeenUs.clear();
        j.congestedSeenUs.clear();
        continue;
      }
      nodes ??= _nodes(now);
      final SchedJob view = _jobView(j);
      // why -> the units, whether no configured node could ever take them
      // (noNode), and whether some node could but none was available for
      // stalledFor (stalled) rather than none ever can.
      final Map<String, ({List<int> ids, bool noNode, bool stalled})> gone =
          <String, ({List<int> ids, bool noNode, bool stalled})>{};
      final Set<int> pendingIds = <int>{};
      for (final SchedUnit u in j.pending) {
        pendingIds.add(u.id);
        final SchedOutlet o = schedUnitOutlet(view, u, nodes);
        final String? never = o.never;
        final String? stalled = o.stalled;
        if (never != null) {
          (gone[never] ??= (
            ids: <int>[],
            noNode: o.noNode,
            stalled: false,
          )).ids.add(u.id);
          continue;
        }
        if (stalled == null) {
          j.stalledSeenUs.remove(u.id);
          j.congestedSeenUs.remove(u.id);
          continue;
        }
        // A machine that was asked for and is not late yet is a way out: what
        // it takes to come (and, had it been the first provider's, the
        // reserve's after it) is no time without one.
        if (!o.congested &&
            coming.any(
              (SchedNode n) => schedWouldTake(view, u, n, nodes: nodes!),
            )) {
          j.stalledSeenUs.remove(u.id);
          j.congestedSeenUs.remove(u.id);
          continue;
        }
        // The verdict is there already, and no machine is at work that would
        // get to it: no reason to keep the run waiting for one that is off
        // (2027-01-01: ten minutes each time the other Mac was paused).
        if (u.confirms && !o.queues) {
          (gone['$stalled; a re-run does not wait for it'] ??= (
            ids: <int>[],
            noNode: false,
            stalled: true,
          )).ids.add(u.id);
          continue;
        }
        // Congestion and a node that is down are timed apart, each with
        // its own bound: waiting for other work to end is a turn in the
        // queue, not a way out lost.
        final bool congested = o.congested;
        final Map<int, int> clock = congested ? j.congestedUs : j.stalledUs;
        final Map<int, int> seenAt = congested
            ? j.congestedSeenUs
            : j.stalledSeenUs;
        (congested ? j.stalledSeenUs : j.congestedSeenUs).remove(u.id);
        final Duration bound = congested ? congestedFor : stalledFor;
        final int? seen = seenAt[u.id];
        final int total = (clock[u.id] ?? 0) + (seen == null ? 0 : now - seen);
        clock[u.id] = total;
        seenAt[u.id] = now;
        if (total >= bound.inMicroseconds) {
          final String why =
              '$stalled, ${congested ? 'congested' : 'stalled'} for '
              '${bound.inSeconds} s in total';
          (gone[why] ??= (
            ids: <int>[],
            noNode: false,
            stalled: true,
          )).ids.add(u.id);
        }
      }
      // Not pending (in flight): not stalled now.
      j.stalledSeenUs.removeWhere((int id, int _) => !pendingIds.contains(id));
      j.congestedSeenUs.removeWhere(
        (int id, int _) => !pendingIds.contains(id),
      );
      if (gone.isEmpty) continue;
      for (final MapEntry<String, ({List<int> ids, bool noNode, bool stalled})>
          g
          in gone.entries) {
        final List<int> ids = g.value.ids;
        j.pending.removeWhere((SchedUnit u) => ids.contains(u.id));
        j.unresolved.removeAll(ids);
        j.ran(ids);
        _log('${j.key}: units $ids unplaceable: ${g.key}');
        if (j.isLease) {
          _end(j, kSchedEndFailed, why: 'unplaceable: ${g.key}');
          break;
        }
        _send(j, 'unplaceable', <String, Object?>{
          'units': ids,
          'why': g.key,
          'noNode': g.value.noNode,
          'stalled': g.value.stalled,
        });
      }
      _maybeDone(j);
    }
  }

  /// The first of [j] began to run [at]: it waits to start no longer, and its
  /// time limit counts from there.
  void _begins(_Job j, DateTime at) {
    j.begun = at;
    j.waitTimer?.cancel();
    final Duration? maxRun = j.maxRun;
    if (maxRun == null) return;
    final Duration ran = DateTime.now().difference(at);
    final Duration left = ran.isNegative ? maxRun : maxRun - ran;
    j.maxRunTimer = Timer(
      left.isNegative ? Duration.zero : left,
      () => _guard(
        'maxRun ${j.key}',
        () => _end(j, kSchedEndTimedOut, limit: maxRun),
      ),
    );
  }

  void _start(SchedPlacement p, int now) {
    final _Job? j = _jobs[p.job];
    if (j == null || j.ended || j.doneSent) {
      _log('policy placed $p for a job that is gone; skipped');
      return;
    }
    if (_drainingForHandOver(j)) return;
    final bool local = p.node == kSchedLocalNode;
    final _RemoteNode? remote = _remotes[p.node];
    if (!local && remote == null) {
      _log('policy placed $p on an unknown node; skipped');
      return;
    }
    if (local ? !j.localAllowed : !j.remoteAllowed) {
      _log('policy placed $p where the job may not run; skipped');
      return;
    }
    if (!local && j.snapshot!.guest && !_mayUploadGuest(j, remote!)) {
      if (j.remoteAllowed) {
        // Tool availability is specific to this node, unlike consent.
        j.avoidOn(p.node, p.units, 'it lacks the tools');
        _workCame = true;
      }
      _kick();
      return;
    }
    final List<int> units;
    final String? dup = p.duplicateOf;
    if (dup != null) {
      final _Task? orig = _tasks[dup];
      if (orig == null ||
          orig.job != j.key ||
          orig.duplicateOf != null ||
          orig.killed ||
          _tasks.values.any((_Task t) => t.duplicateOf == dup)) {
        _log('policy placed copy $p of a task that cannot be copied; skipped');
        return;
      }
      units = List<int>.of(orig.units);
    } else {
      final Set<int> free = <int>{
        for (final SchedUnit u in j.pending) u.id,
        for (final String id in p.takenFrom)
          if (_tasks[id] case final _Task h when h.job == j.key && h.preparing)
            ...h.units,
      };
      if (p.units.isEmpty || !p.units.every(free.contains)) {
        _log('policy placed $p with units not pending; skipped');
        return;
      }
      units = List<int>.of(p.units);
    }
    int slot = p.slot;
    RandomAccessFile? lock;
    String? hold;
    SchedWorktree? holds;
    final String taskId = 't${++_taskSeq}';
    if (local) {
      final ({
        int slot,
        RandomAccessFile? lock,
        String? hold,
        SchedWorktree? holds,
      })?
      got = _takeLocalSlot(p, j, taskId);
      if (got == null) {
        _log('no slot file free for $p (an older tool took one); rescanning');
        _scanForeign();
        return;
      }
      slot = got.slot;
      lock = got.lock;
      hold = got.hold;
      holds = got.holds;
    } else if (_tasks.values.any(
      (_Task t) => t.node == p.node && t.slot == p.slot,
    )) {
      _log('policy placed $p on a slot that is running; skipped');
      return;
    }
    if (remote != null &&
        (remote.busyUntilUs.containsKey(p.slot) ||
            remote.restUntilUs.containsKey(p.slot))) {
      _log('policy placed $p on a slot someone else holds (busy); skipped');
      return;
    }
    // A node on trial: one batch, claimed in the machine's record so that
    // no other placement -- this round's next, another scheduler's -- goes
    // there before it ends. One placed while the world still showed the
    // node on trial, after this round's first took the trial (or another
    // scheduler quarantined it meanwhile), does not start.
    final SchedQuarantine? q = remote?.quarantine;
    if (q != null && q.closed) {
      _log('policy placed $p on a quarantined node (${q.why}); skipped');
      _kick();
      return;
    }
    final bool trial =
        remote != null && q?.state == SchedQuarantineState.trialOpen;
    if (trial && !_claimTrial(remote, p)) {
      _log('policy placed $p on a node whose trial batch is out; skipped');
      _kick();
      return;
    }
    if (dup == null) {
      j.pending.removeWhere((SchedUnit u) => units.contains(u.id));
      for (final String id in p.takenFrom) {
        final _Task h = _tasks[id]!;
        h.units.removeWhere(units.contains);
        _log(
          '${schedSlotLabel(h.node, h.slot)} $id is still getting ready: '
          '${h.units.isEmpty ? 'all' : 'some'} of its units go to '
          '${schedSlotLabel(p.node, p.slot)}',
        );
        if (h.units.isEmpty) _stopTask(h, SchedTaskOutcome.reclaimed);
      }
    }
    final _Task t =
        _Task(
            id: taskId,
            job: j.key,
            node: p.node,
            slot: slot,
            units: units,
            memMb: p.memMb,
            cpuMilli: p.cpuMilli,
            startedUs: now,
            estMs: p.estMs,
            light: p.light,
            worktreeExclusive: holds,
            copyPrepareMs: local && j.localCopies != null && holds == null
                ? _copyPrepareMs(j)
                : null,
            duplicateOf: dup,
            queuedUs: j.queuedSinceUs(units),
            label: j.label,
            kind: j.kind,
            memKey: j.memKey,
            slotLock: lock,
          )
          ..grant = hold
          ..trial = trial
          ..prepareEstMs = p.prepareMs
          ..commit = local || j.snapshot!.guest ? null : j.snapshot!.commit;
    if (local && _restedHere(now)) {
      _speeds.remove(kSchedLocalNode);
      _loads.remove(kSchedLocalNode);
    }
    _tasks[t.id] = t;
    j.given.addAll(<(String, String)>[
      for (final SchedUnit u in _unitsOf(j, units)) (t.node, u.path),
    ]);
    if (p.ahead) _wentAhead.add(t);
    j.tasks.add(t.id);
    j.blockedSinceUs = null;
    if (local) j.waitsWorktree = false;
    if (!j.started) _begins(j, DateTime.now());
    _log(
      'start ${t.id} ${j.key} on ${schedSlotLabel(t.node, t.slot)} units ${t.units}'
      '${dup == null ? '' : ' (copy of $dup)'}'
      '${trial ? ' (trial batch of its quarantine)' : ''}',
    );
    if (local) {
      j.ran(units);
      final HeavyCompile? how = j.compile;
      final Map<String, String> childEnv = <String, String>{
        kHeavyLeaseEnv: '${j.session.pid}/${t.id}',
        kSchedCompileEnv: '$port:$kSchedProtocol:$kSchedGeneration:$token',
        kSchedCompileStateEnv: stateDir.path,
        if (how != null) ..._startCompile(how, j, t),
      };
      // The next thread that is free is news to who still waits.
      _compileFree = false;
      _tendCompiles();
      if (j.isLease) {
        _send(j, 'granted', <String, Object?>{
          'slot': slot,
          'waitedMs': (now - j.requestedUs) ~/ 1000,
          'env': childEnv,
          'hold': hold,
        });
      } else {
        _send(j, 'runLocal', <String, Object?>{
          'task': t.id,
          'units': units,
          'slot': slot,
          'env': childEnv,
          'hold': hold,
        });
      }
    } else {
      remote!.lastUsedUs[slot] = now;
      unawaited(_runRemote(t, remote, j));
    }
  }

  /// The local slot for [p]: its slot when free, else another free one of
  /// the same lane, taken under admission.lock against what others hold at
  /// that moment (foreign grants, live memory, worktree exclusivity) and
  /// recorded as a grant file (plus slot-N.lock/json with the transition
  /// layer) before releasing admission.lock. Null when every slot of the
  /// lane is taken, the worktree is exclusively held elsewhere, or the
  /// budget no longer fits.
  ({int slot, RandomAccessFile? lock, String? hold, SchedWorktree? holds})?
  _takeLocalSlot(SchedPlacement p, _Job j, String taskId) {
    return _underAdmission(() {
      // What others hold now, not up to kSchedForeignScanEvery ago: one may
      // have taken a slot since the policy looked, and the slot, worktree
      // exclusivity, live OS memory and budget are checked again against that
      // before recording this grant atomically under admission.lock.
      _setForeign(_readForeign());
      _lookAtMemory(kick: false);
      if (j.worktreeExclusive != null &&
          _foreign.any((_Foreign f) => f.worktree == j.worktreeExclusive)) {
        _log(
          'worktree already held by another scheduler for $p; not starting it',
        );
        return null;
      }
      _lookAtLocks();
      if (j.locksWorktree && _locked.contains(j.worktreeExclusive)) {
        _log('worktree locked by another run for $p; not starting it');
        return null;
      }
      if (!_fitsBudget(p)) {
        _log(
          'local budget no longer fits $p (others took some of it since the '
          'last look); not starting it',
        );
        return null;
      }
      final List<int> free = _freeLocalSlots(p);
      if (free.isEmpty) return null;
      final SchedWorktree? holds = schedWorktreeHeld(
        j.worktreeExclusive,
        j.localCopies,
        <SchedWorktree?>[
          for (final _Task t in _tasks.values) t.worktreeExclusive,
          for (final _Foreign f in _foreign) f.worktree,
          if (j.locksWorktree) ..._locked,
        ],
      );
      if (!compat) {
        final int slot = free.first;
        final String? hold = _writeGrant(
          taskId,
          slot,
          p.memMb,
          j,
          worktree: holds?.key,
        );
        return (slot: slot, lock: null, hold: hold, holds: holds);
      }
      for (final int i in free) {
        final File f = File('${heavyDir.path}/slot-$i.lock');
        final String key = schedLockKey(f);
        if (schedProcessLocks.containsKey(key)) continue;
        final RandomAccessFile? lock = schedTryLock(f);
        if (lock == null) continue;
        schedProcessLocks[key] = this;
        _heldSlots[i] = lock;
        try {
          File('${heavyDir.path}/slot-$i.json').writeAsStringSync(
            jsonEncode(
              SchedSlotHolder(
                slot: i,
                pid: j.session.pid,
                startedAtMs: DateTime.now().millisecondsSinceEpoch,
                label: '$kSchedSlotLabelPrefix${j.label}',
                cwd: j.cwd,
                capMb: p.memMb,
                kind: _holderKind(j.kind),
                worktree: holds?.key,
              ).toJson(),
            ),
          );
        } on FileSystemException catch (e) {
          _log('slot-$i.json: $e');
        }
        final String? hold = _writeGrant(
          taskId,
          i,
          p.memMb,
          j,
          worktree: holds?.key,
        );
        return (slot: i, lock: lock, hold: hold, holds: holds);
      }
      return null;
    });
  }

  /// How a batch of a job compiles when it runs here. Every kind has to be
  /// decided: one that is not counted compiles beside the machine's limit.
  static HeavyCompile? _compileOf(SchedJobKind kind, SchedWork work) =>
      switch (kind) {
        SchedJobKind.native =>
          work is SchedNativeWork && work.suite == NativeSuite.ctest
              ? HeavyCompile.fixed
              : heavyCompileForKind(HeavyKind.native),
        SchedJobKind.build => heavyCompileForKind(HeavyKind.build),
        SchedJobKind.guest => heavyCompileForKind(HeavyKind.guest),
        SchedJobKind.other => heavyCompileForKind(HeavyKind.other),
        SchedJobKind.analyze => heavyCompileForKind(HeavyKind.analyze),
        SchedJobKind.test ||
        SchedJobKind.itest => heavyCompileForKind(HeavyKind.test),
      };

  static String _holderKind(SchedJobKind kind) => switch (kind) {
    SchedJobKind.analyze => HeavyKind.analyze.name,
    SchedJobKind.build => HeavyKind.build.name,
    SchedJobKind.native => HeavyKind.native.name,
    SchedJobKind.guest => HeavyKind.guest.name,
    SchedJobKind.other => HeavyKind.other.name,
    SchedJobKind.test || SchedJobKind.itest => HeavyKind.test.name,
  };

  /// This daemon's grant files: `grant-<pid>x<token>-<task>.lock`.
  late final String _grantTag = '$kSchedGrantFilePrefix$_issuer-';

  /// This daemon in the names of its files.
  late final String _issuer = '${pid}x${token.substring(0, 8)}';

  /// Writes local task [taskId]'s grant record under admission.lock and
  /// returns the lock file its holder takes ([SchedGrantHold]); null when it
  /// cannot be written (the grant then has no record beyond this daemon, as
  /// before generation 8).
  String? _writeGrant(
    String taskId,
    int slot,
    int memMb,
    _Job j, {
    String? worktree,
  }) {
    final File lock = File('${heavyDir.path}/$_grantTag$taskId.lock').absolute;
    try {
      heavyDir.createSync(recursive: true);
      schedGrantJson(lock).writeAsStringSync(
        jsonEncode(<String, Object>{
          ...SchedSlotHolder(
            slot: slot,
            pid: j.session.pid,
            startedAtMs: DateTime.now().millisecondsSinceEpoch,
            label: '$kSchedSlotLabelPrefix${j.label}',
            cwd: j.cwd,
            capMb: memMb,
            kind: _holderKind(j.kind),
            worktree: worktree,
          ).toJson(),
          'slot': slot,
        }),
      );
      // There from now on, not once its holder has it: the other schedulers
      // here see by it that the slot is given away ([_readForeign]).
      lock.createSync();
    } on FileSystemException catch (e) {
      _log('grant record ${lock.path}: $e');
      return null;
    }
    return lock.path;
  }

  /// The slots of [p]'s lane (its own first) neither this daemon's tasks
  /// nor anyone else holds.
  List<int> _freeLocalSlots(SchedPlacement p) {
    final List<int> lane = p.slot >= kNativeSlotBase
        ? <int>[p.slot]
        : p.light
        ? <int>[for (int i = 0; i < kLightSlotCount; i++) kLightSlotBase + i]
        : <int>[for (int i = 0; i < slots; i++) i];
    final Set<int> mine = <int>{
      for (final _Task t in _tasks.values)
        if (t.local) t.slot,
    };
    final Set<int> foreign = <int>{for (final _Foreign f in _foreign) f.slot};
    return <int>[
      if (lane.contains(p.slot)) p.slot,
      ...lane.where((int i) => i != p.slot),
    ].where((int i) => !mine.contains(i) && !foreign.contains(i)).toList();
  }

  /// Whether [p]'s booking fits this machine's budget with what runs here
  /// and what others hold now (the policy's rule, sched_policy.dart
  /// _slotBar).
  bool _fitsBudget(SchedPlacement p) {
    SchedTake booked = SchedTake.none;
    bool compiles = false;
    for (final _Task t in _tasks.values) {
      if (!t.local) continue;
      booked += SchedTake(mb: t.memMb, cpu: t.cpuMilli);
      compiles = compiles || _compile.ownOf(t.id) > 0;
    }
    // Native work waits for other compiles alone (sched_policy.dart
    // _compileBar): the first one, and one that books nothing, just starts.
    if (p.slot >= kNativeSlotBase) {
      if (_jobs[p.job]?.compile?.waits != true || !compiles) return true;
      // One started since the policy looked may have taken all there was.
      _compile.look();
      final int? threads = _jobs[p.job]?.threads;
      if (threads == null || _compile.spare < threads) return false;
      if (p.memMb == 0) return true;
      return schedMemoryFits(
        _localNode(_nowUs),
        booked: booked,
        need: SchedTake(mb: p.memMb),
      );
    }
    return schedBudgetFits(
      _localNode(_nowUs),
      booked: booked,
      need: SchedTake(mb: p.memMb, cpu: p.cpuMilli),
    );
  }

  T _underAdmission<T>(T Function() body) {
    heavyDir.createSync(recursive: true);
    final RandomAccessFile gate = File(
      '${heavyDir.path}/admission.lock',
    ).openSync(mode: FileMode.append);
    try {
      gate.lockSync(FileLock.blockingExclusive);
      return body();
    } finally {
      gate.closeSync();
    }
  }

  /// What others hold on this machine, read again now: grant files held
  /// by their work's process (a daemon before this one, a retiring one) and,
  /// with the transition layer, slot files older tools hold.
  void _scanForeign() {
    if (_stopped) return;
    _setForeign(_underAdmission(_readForeign));
    _lookAtMemory();
    _lookAtCpu();
    _lookAtLocks();
    _scanRemoteClaims();
  }

  /// Which remote slots this machine's other schedulers use now
  /// ([_RemoteNode.elsewhere]); logged and re-planned when that changes.
  void _scanRemoteClaims() {
    if (_stopped) return;
    bool changed = false;
    for (final _RemoteNode n in _remotes.values) {
      final Map<int, String> now = n.remote.inUseElsewhere;
      String sig(Map<int, String> m) =>
          (m.entries
                  .map((MapEntry<int, String> e) => '${e.key}=${e.value}')
                  .toList()
                ..sort())
              .join(',');
      if (sig(now) == sig(n.elsewhere)) continue;
      n.elsewhere = now;
      changed = true;
      _log(
        '${n.name}: slots in use by another scheduler here: '
        '${now.isEmpty ? 'none' : now.entries.map((MapEntry<int, String> e) => '${schedSlotMark(e.key)} ${e.value}').join('; ')}',
      );
    }
    if (changed) _kick();
  }

  void _setForeign(List<_Foreign> found) {
    String sig(List<_Foreign> l) =>
        (l
                .map(
                  (_Foreign f) =>
                      '${f.slot}:${f.mb}:${f.pid}:${f.worktree?.key ?? ''}',
                )
                .toList()
              ..sort())
            .join(',');
    if (sig(found) != sig(_foreign)) {
      _log(
        'foreign slot holders: '
        '${found.isEmpty ? 'none' : found.map((_Foreign f) => 'slot ${f.slot} ${f.label} (pid ${f.pid}, ${f.mb} MB)').join('; ')}',
      );
      _foreign = found;
      _kick();
    }
  }

  /// Pre-scheduler holders already journaled by this daemon
  /// ([_notePreSchedulerHolder]): `<slot>/<pid>/<startedAtMs>`.
  final Set<String> _preSchedulerSeen = <String>{};

  /// Journals, once per holder, a slot file held by a tool that is not a
  /// scheduler daemon (an old heavy.dart of a checkout not rebased yet) in
  /// [kSchedTransitionJournal] under the machine's heavy directory: the
  /// evidence the clean-up condition of the transition layer (BUG-5648)
  /// is read from. daemon.log is cut to its newer half past
  /// kSchedLogMaxBytes (about two days here), too short for that
  /// condition's 7 days.
  void _notePreSchedulerHolder(int slot, SchedSlotHolder? h) {
    if (!_preSchedulerSeen.add('$slot/${h?.pid}/${h?.startedAtMs}')) return;
    try {
      final String line = jsonEncode(<String, Object?>{
        'at': DateTime.now().toUtc().toIso8601String(),
        'layer': 'BUG-5648',
        'slot': slot,
        'pid': h?.pid,
        'label': h?.label,
        'cwd': h?.cwd,
      });
      appendBoundedLog(
        File('${heavyDir.path}/$kSchedTransitionJournal'),
        '$line\n',
      );
    } on FileSystemException catch (e) {
      _log('$kSchedTransitionJournal: $e');
    }
  }

  /// What anyone but this daemon holds here: every active `grant-*.lock` is
  /// counted on its own (never collapsed by slot index), and a compat
  /// `slot-N.lock` written by a scheduler is skipped only when a matching
  /// grant already covers that slot; the caller holds admission.lock
  /// ([_underAdmission]).
  List<_Foreign> _readForeign() {
    final RegExp slotFile = RegExp(r'^slot-(\d+)\.lock$');
    final List<_Foreign> grants = <_Foreign>[];
    final Set<int> grantSlots = <int>{};
    final List<_Foreign> slotHolders = <_Foreign>[];

    final List<FileSystemEntity> entries;
    try {
      entries = heavyDir.listSync(followLinks: false);
    } on FileSystemException {
      return const <_Foreign>[];
    }
    // Grant prefixes (`grant-<pid>x<token>-`) of the daemons alive now
    // other than this one; their .alive files nobody holds are left over
    // from daemons that died and go.
    final List<String> aliveIssuers = <String>[];
    for (final FileSystemEntity e in entries) {
      final String name = e.path.replaceAll(r'\', '/').split('/').last;
      if (!name.startsWith(kSchedGrantFilePrefix) ||
          !name.endsWith(kSchedGrantAliveSuffix) ||
          name == _aliveName) {
        continue;
      }
      final File f = File(e.path);
      if (_heldByAnother(f, unknown: true)) {
        aliveIssuers.add(
          '${name.substring(0, name.length - kSchedGrantAliveSuffix.length)}-',
        );
      } else {
        try {
          f.deleteSync();
        } on FileSystemException {
          // Being deleted by its owner right now.
        }
      }
    }
    // Pass 1: every active grant file is a distinct local authorization.
    for (final FileSystemEntity e in entries) {
      final String name = e.path.replaceAll(r'\', '/').split('/').last;
      if (!name.startsWith(kSchedGrantFilePrefix) || !name.endsWith('.lock')) {
        continue;
      }
      if (name.startsWith(_grantTag) &&
          _tasks.containsKey(
            name.substring(_grantTag.length, name.length - '.lock'.length),
          )) {
        continue; // Counted as this daemon's own task.
      }
      final File f = File(e.path);
      final bool onItsWay = aliveIssuers.any(name.startsWith);
      if (!onItsWay && !_heldByAnother(f)) {
        // Nobody holds it and its issuer is gone or done with it (this
        // daemon's own, its task over): its holder let go, died, or never
        // took it. Nothing runs on it. One whose issuer is alive is on its
        // way to its holder (or that daemon drops it when its task ends):
        // counted as held below.
        for (final File stale in <File>[f, schedGrantJson(f)]) {
          try {
            stale.deleteSync();
          } on FileSystemException {
            // Being taken or deleted by someone else right now.
          }
        }
        continue;
      }
      final SchedSlotHolder? h = _readHolder(schedGrantJson(f), null);
      final int slot = h?.slot ?? -1;
      if (slot >= 0) grantSlots.add(slot);
      grants.add(
        _Foreign(
          slot,
          h?.bookedMb ?? kUnknownHolderCapMb,
          h?.label ?? '?',
          h?.pid ?? 0,
          worktree: h?.worktree == null
              ? null
              : SchedWorktree.fromKey(h!.worktree!),
        ),
      );
    }
    // Pass 2: transition-layer slot-N.lock files. Skip a scheduler's compat
    // lock when its grant file already accounted for that slot.
    if (compat) {
      for (final FileSystemEntity e in entries) {
        final String name = e.path.replaceAll(r'\', '/').split('/').last;
        final RegExpMatch? m = slotFile.firstMatch(name);
        if (m == null) continue;
        final File f = File(e.path);
        if (!_heldByAnother(f)) continue;
        final int slot = int.parse(m.group(1)!);
        final SchedSlotHolder? h = _readHolder(
          File('${heavyDir.path}/slot-$slot.json'),
          slot,
        );
        final bool fromSched =
            h?.label.startsWith(kSchedSlotLabelPrefix) ?? false;
        if (fromSched && grantSlots.contains(slot)) continue;
        slotHolders.add(
          _Foreign(
            slot,
            h?.bookedMb ?? kUnknownHolderCapMb,
            h?.label ?? '?',
            h?.pid ?? 0,
            worktree: h?.worktree == null
                ? null
                : SchedWorktree.fromKey(h!.worktree!),
          ),
        );
        if (!fromSched) _notePreSchedulerHolder(slot, h);
      }
    }
    return <_Foreign>[...grants, ...slotHolders];
  }

  /// Whether someone other than this daemon holds lock file [f] now;
  /// [unknown] when it cannot be opened to tell. A daemon's `.alive` file
  /// that cannot be asked counts as held: taken for dead, a running
  /// scheduler would lose its grants' record and its trial (BUG-6929).
  bool _heldByAnother(File f, {bool unknown = false}) {
    final Object? owner = schedProcessLocks[schedLockKey(f)];
    if (identical(owner, this)) return false;
    if (owner != null) return true;
    final RandomAccessFile? probe;
    try {
      probe = schedTryLock(f);
    } on FileSystemException catch (err) {
      _log('probe ${f.path}: $err');
      return unknown;
    }
    if (probe == null) return true;
    probe.closeSync();
    return false;
  }

  /// The holder record [json] keeps; [slot] when the file has none (slot-N
  /// files are named by it). Null when unreadable.
  static SchedSlotHolder? _readHolder(File json, int? slot) {
    try {
      final Object? data = jsonDecode(json.readAsStringSync());
      final int? at = slot ?? (data is Map ? data['slot'] as int? : null);
      return at == null ? null : SchedSlotHolder.fromJson(at, data);
    } on Object {
      return null;
    }
  }

  void _updateWaiting(
    _Job j,
    int position,
    SchedWorld world,
    SchedWorldExtras extras,
    List<SchedNodeWait> Function(String job) waitsOf,
    int now,
    Map<String, Duration?> givingUp,
  ) {
    final (String why, bool memoryOnly) = _whyWaiting(j, world, waitsOf);
    j.blockedSinceUs = schedBlockedSince(
      previousUs: j.blockedSinceUs,
      memoryBlocked: memoryOnly,
      nowUs: now,
    );
    final String key = '$position|$why';
    final bool changed = key != j.lastQueuedKey;
    final Duration waited = Duration(microseconds: now - j.requestedUs);
    if (givingUp.containsKey(j.key)) {
      final Duration? etaLeft = givingUp[j.key];
      if (etaLeft != null && _awaited(j)) _health?.predicted(etaLeft);
      _log(
        etaLeft == null
            ? '${j.key} not admitted after ${waited.inSeconds} s'
            : '${j.key} gives up: eta ${etaLeft.inSeconds} s',
      );
      _end(j, kSchedEndHopeless, etaLeft: etaLeft, waited: waited);
      return;
    }
    if (changed) {
      j.lastQueuedKey = key;
      final int? etaMs = _etaOf(world, j.key, extras: extras)?.inMilliseconds;
      j.told = etaMs == null ? null : (ms: etaMs, atUs: now);
      _send(j, 'queued', <String, Object?>{
        'ahead': position,
        'etaMs': etaMs,
        'why': why,
      });
    }
  }

  /// What [j] waits for, and whether only this machine's memory keeps it
  /// from starting (a free local slot, and no other node that could take
  /// it once a slot or memory there frees). Read off the policy's own
  /// judgment of every node (schedWaitsIn), so the line says what placement
  /// does: a node past whose limit the job is says so and is not waited
  /// for ("not on self-linux: its limit 12288 MB < the 14080 MB this
  /// needs"), instead of "remote slots busy".
  (String, bool) _whyWaiting(
    _Job j,
    SchedWorld world,
    List<SchedNodeWait> Function(String job) waitsOf,
  ) {
    final List<SchedNodeWait> waits = waitsOf(j.key);
    final Map<String, SchedNodeWait> byNode = <String, SchedNodeWait>{
      for (final SchedNodeWait w in waits) w.node: w,
    };
    String? localWhy;
    final List<String> remoteSlots = <String>[];
    final List<String> remoteMemory = <String>[];
    final List<String> unavailable = <String>[];
    final List<String> coming = <String>[];
    int unasked = 0;
    final List<String> cannot = <String>[];
    bool open = false;
    bool remoteMayFree = false;
    for (final SchedNode n in world.nodes) {
      final SchedNodeWait? w = byNode[n.name];
      if (w == null) {
        open = true;
        continue;
      }
      switch (w.kind) {
        case SchedWaitKind.excluded:
          break;
        case SchedWaitKind.cannot:
          cannot.add('${n.name}: ${w.why}');
        case SchedWaitKind.unavailable:
          if (n.arrivingMs case final int ms when !n.healthy) {
            coming.add(
              ms <= 0
                  ? '${n.name} (arriving now)'
                  : '${n.name} (about ${(ms / 60000).ceil()} min)',
            );
          } else if (n.cloud) {
            unasked++;
          } else if (!n.local) {
            unavailable.add(n.name);
          }
        case SchedWaitKind.slots:
          if (n.local) {
            // Or as many runs of other repositories as it takes at once.
            localWhy = w.why == 'all ${n.slots} slots busy'
                ? 'all $slots local slots busy'
                : w.why;
          } else {
            remoteSlots.add(n.name);
            remoteMayFree = true;
          }
        case SchedWaitKind.memory:
          if (n.local) {
            localWhy = 'memory: ${w.why}';
          } else {
            remoteMemory.add('${n.name} ${w.why}');
            remoteMayFree = true;
          }
        case SchedWaitKind.cpu:
          localWhy = 'processors: ${w.why}';
        case SchedWaitKind.worktree:
          localWhy = w.why;
      }
    }
    final List<String> parts = <String>[
      if (open) 'behind earlier jobs',
      if (localWhy != null) localWhy,
      if (remoteMemory.isNotEmpty) 'remote memory: ${remoteMemory.join(', ')}',
      if (remoteSlots.isNotEmpty)
        'remote slots busy: ${remoteSlots.join(', ')}',
      if (coming.isNotEmpty) 'on the way: ${coming.join(', ')}',
      if (unasked > 0) '$unasked cloud machine(s) not there',
      if (unavailable.isNotEmpty) 'unavailable now: ${unavailable.join(', ')}',
      if (cannot.isNotEmpty) 'cannot run on ${cannot.join('; ')}',
    ];
    final bool memoryOnly =
        !open &&
        (byNode[kSchedLocalNode]?.kind.ofBudget ?? false) &&
        !remoteMayFree;
    return (
      parts.isEmpty ? 'behind earlier jobs' : parts.join('; '),
      memoryOnly,
    );
  }

  // ------------------------------------------------------------ remote runs

  /// The limit of one remote batch of [units] of [j] on [node].
  Duration remoteTimeout(
    SchedJobKind kind,
    SchedWork? work,
    int weightMs,
    String node,
  ) {
    switch (kind) {
      case SchedJobKind.test:
      case SchedJobKind.itest:
        final bool coverage = work is SchedTestWork && work.coverage;
        // dist_test.dart _batchTimeout; a batch's suites fit one command on
        // a remote node, so coverage pays its process cost once.
        return Duration(
              milliseconds:
                  (weightMs *
                          math.max(
                            _speed(node, kind).factor,
                            _factor(node, kind),
                          ) *
                          3)
                      .round(),
            ) +
            const Duration(minutes: 10) +
            (coverage ? kDistCoverageProcessCost : Duration.zero);
      case SchedJobKind.analyze:
      case SchedJobKind.other:
        return kSchedAnalyzeTimeout;
      case SchedJobKind.build || SchedJobKind.native || SchedJobKind.guest:
        return kSchedBuildTimeout;
    }
  }

  Future<void> _runRemote(_Task t, _RemoteNode n, _Job j) async {
    final SchedWork work = j.work!;
    // What the node printed getting ready goes to the client; the end of it
    // is also kept here, for daemon.log when the step fails: the failure's
    // message is its last line only, and the client that saw the rest may
    // be gone (BUG-5975: wight-win's "fushidicts cmake configure failed"
    // 40 times with no trace of why cmake failed).
    final List<String> said = <String>[];
    void say(String line) {
      said.add(line);
      if (said.length > kSchedReadyLogKept) said.removeAt(0);
      _send(j, 'note', <String, Object?>{
        'text': '${schedSlotLabel(n.name, t.slot)}: $line',
      });
    }

    final String? before = n.remote.warmCommit(t.slot);
    final int readyFrom = _nowUs;
    t.fresh = before == null && !j.snapshot!.guest;
    final Duration limit = schedPrepareLimit(
      t.prepareEstMs,
      again: n.neverReady[t.slot] ?? 0,
      least: prepareLeast,
    );
    final Timer late = Timer(
      limit,
      () => _guard('${t.id} not ready', () => _neverReady(t, n, j, limit)),
    );
    try {
      final SchedRemote remote = n.remote;
      final SchedSnapshot snapshot = j.snapshot!;
      if (remote is CloudSchedRemote && snapshot.guest) {
        await remote.ready(
          t.slot,
          snapshot,
          log: say,
          mayUploadGuest: () => !t.killed && !j.ended && _mayUploadGuest(j, n),
        );
      } else {
        await remote.ready(t.slot, snapshot, log: say);
      }
      if (snapshot.guest && !t.killed && !_mayUploadGuest(j, n)) {
        throw const SchedRemoteFailure(
          SchedRemoteFailureKind.lacks,
          'guest upload authorization or worker eligibility changed',
        );
      }
      late.cancel();
      // A guest's snapshot prepares nothing: no measure of what that takes.
      if (before != j.snapshot!.commit && !j.snapshot!.guest) {
        final int ms = (_nowUs - readyFrom) ~/ 1000;
        t.prepareMs = ms;
        _noteMs(t.fresh ? _freshPrepares : _prepares, n.name, ms);
      }
      if (t.preparing && !t.givenUp) _chooseUnits(t, j);
      final bool forNobody = t.givenUp;
      t.ranUs = _nowUs;
      n.busyStreak.remove(t.slot);
      n.neverReady.remove(t.slot);
      _prepared(j, n.name);
      if (forNobody && !t.killed) {
        _log(
          '${schedSlotLabel(n.name, t.slot)} ${t.id} is ready, for whoever '
          'comes next',
        );
        _finishTask(t, infra: kSchedReadyForNext);
        _kick();
        return;
      }
    } on Object catch (e, st) {
      late.cancel();
      final SchedRemoteFailure f = e is SchedRemoteFailure
          ? e
          : SchedRemoteFailure(SchedRemoteFailureKind.other, '$e');
      if (!identical(e, f)) {
        _log('${schedSlotLabel(n.name, t.slot)} ready threw: $e\n$st');
      }
      if (t.givenUp && !t.killed) {
        // The snapshot's repository may be gone with its job, whatever that
        // makes of it: no word on the node. The next batch there finds out
        // what is wrong with it.
        _finishTask(t, infra: '${f.kind.name}: ${f.message}');
        _kick();
        return;
      }
      if (!t.killed &&
          f.kind != SchedRemoteFailureKind.busy &&
          f.kind != SchedRemoteFailureKind.taken) {
        _log(
          '${schedSlotLabel(n.name, t.slot)} ${t.id} getting ready failed; '
          'its last ${said.length} line(s):\n${said.join('\n')}',
        );
      }
      // A withdrawn authorization says nothing about the node's health.
      _guard(
        'remote failure',
        () => _remoteFailed(
          t,
          n,
          j.uploadWithheld ? SchedRemoteFailureKind.lacks : f.kind,
          f.message,
        ),
      );
      return;
    }
    if (t.killed) {
      _finishTask(t, infra: 'killed before it ran');
      _kick();
      return;
    }
    t.announced = true;
    _send(j, 'remoteStarted', <String, Object?>{
      'task': t.id,
      'node': n.name,
      'slot': t.slot,
      'units': t.units,
    });
    final List<String> args = switch (work) {
      SchedTestWork() => <String>[
        for (final int id in t.units) j.units[id]!.path,
      ],
      SchedAnalyzeWork(:final List<String> paths) => paths,
      SchedBuildWork() ||
      SchedNativeWork() ||
      SchedGuestWork() => const <String>[],
    };
    // Even a cancelled run can have discarded the old dependencies.
    final Object? guestHost = work is SchedGuestWork ? n.guestHost : null;
    if (work is SchedGuestWork) n.guestWarm.remove(work.repo);
    final SchedRemoteResult r;
    String? lastEvent;
    // What a test run says of its suites and tests, without what they print.
    final List<String> told = <String>[];
    // `flutter test` says its first event before it compiles anything.
    bool began() =>
        lastEvent != null ||
        (j.kind != SchedJobKind.test && j.kind != SchedJobKind.itest);
    final SchedRunnerClock runner = SchedRunnerClock();
    final SchedNodeFaultScan faults = SchedNodeFaultScan(n.remote.platform);
    try {
      r = await n.remote.run(
        t.slot,
        work,
        args,
        timeout: remoteTimeout(j.kind, work, _weight(j, t.units), n.name),
        memory: _remoteMemory(
          j,
          n,
          units: t.units.length,
          heavy: t.units
              .where((int id) => j.units[id]?.memHeavy ?? false)
              .length,
        ),
        onLine: (String line) {
          if (line.startsWith('{')) {
            lastEvent = line;
            if (j.kind == SchedJobKind.test &&
                !line.contains('"type":"print"') &&
                !line.contains('"type":"error"')) {
              told.add(line);
            }
            runner.add(line);
          }
          faults.add(line);
          if (!t.killed) {
            _send(j, 'remoteLine', <String, Object?>{
              'task': t.id,
              'line': line,
            });
          }
        },
        log: (String line) =>
            _log('${schedSlotLabel(n.name, t.slot)} ${t.id}: $line'),
      );
    } on Object catch (e, st) {
      _log('${schedSlotLabel(n.name, t.slot)} run threw: $e\n$st');
      j.ran(t.units);
      _guard(
        'remote failure',
        () => _remoteFailed(
          t,
          n,
          SchedRemoteFailureKind.other,
          '$e',
          began: began(),
        ),
      );
      return;
    }
    _guard('remote result', () {
      // The batch's temp directory was removed from outside while it ran
      // (worker_run.sh, BUG-5973): its result may be a casualty of that, so
      // the job's output says so next to it. run() logged it here already.
      final String? tmpGone = r.tmpGone;
      if (tmpGone != null) {
        _send(j, 'note', <String, Object?>{
          'text':
              '${schedSlotLabel(n.name, t.slot)} ${t.id}: the batch\'s temp '
              'directory was gone when it ended ($tmpGone): something on '
              'that machine removed it while the batch ran (BUG-5973)'
              '${r.transcript == null ? '' : '; transcript ${r.transcript}'}',
        });
      }
      if (t.killed) {
        _finishTask(t, exitCode: r.exitCode, infra: r.infra ?? 'killed');
        _sendRemoteLost(t, r.infra ?? 'killed');
        _kick();
        return;
      }
      final int? peak = r.peakMb;
      final ({int capMb, int seenMb})? over = r.overCap;
      final int? sample = peak ?? over?.seenMb;
      // Ended without a verdict by the machine's memory: a SIGKILL from
      // outside the worker (the OOM killer, jetsam;
      // DistExitStatus.killedExit), or a red that is no verdict of the
      // command (not its 1) while the kernel's OOM killer struck on the
      // machine -- that counter is the machine's, so a 1 next to another
      // slot's kill stays a verdict.
      final int? killed = r.killedExit;
      final int? oom = r.oomKills;
      final bool outOfMemory =
          r.exitCode != 0 &&
          (killed != null || (oom != null && oom > 0 && r.exitCode != 1));
      if (sample != null) {
        // For every daemon of the machine, this one included.
        _peakStore.append((
          node: n.name,
          memKey: j.memKey,
          peakMb: sample,
          overCapMb: over?.capMb ?? (outOfMemory ? sample : null),
          units: t.units.length,
          endedUs: _nowUs,
        ));
        _refreshPeaks();
      }
      final String? infra = r.infra;
      final SchedRemoteFailureKind? notStarted = r.infraKind;
      if (infra != null && notStarted != null) {
        // Never started, through no fault of the units (the lock went to
        // another run between batches; the node ran no test of them,
        // BUG-6029): nothing ran, so their stall clocks go on.
        _remoteFailed(t, n, notStarted, infra);
        return;
      }
      final DistMemShort? short = r.memShort;
      if (short != null && infra != null) {
        // Refused before it started: nothing ran, so the units' stall
        // clocks go on (_Job.ran) -- a node that keeps refusing cannot keep
        // a unit forever by taking it now and then.
        _remoteFailed(
          t,
          n,
          SchedRemoteFailureKind.memory,
          infra,
          memShort: short,
        );
        return;
      }
      // It ran (to whatever end): the units' stall clocks start over.
      j.ran(t.units);
      // A batch of it ran there: its memory rest there is over. What fit
      // stays the most its batches take there until the memory held then is
      // freed (_MemShort, BUG-5978).
      final _MemShort? fitted = j.memShort[n.name];
      if (fitted != null) {
        fitted
          ..why = ''
          ..untilUs = 0
          ..streak = 0;
        if (fitted.units <= 0) j.memShort.remove(n.name);
      }
      if (r.memRoomMb case final int roomMb) _roomSeen(n, t, roomMb);
      // Ended at its time limit: a test that hangs, as a rule, and no other
      // machine makes it end (hung_tests.dart). The client knows the suites
      // from their lines and asks for those again that had not had their turn.
      // When none hung, it is the machine that is too slow.
      final _Job? open = _jobs[j.key];
      if (infra != null &&
          infra.startsWith(kBatchTimedOut) &&
          lastEvent != null &&
          j.kind == SchedJobKind.test &&
          open != null &&
          !open.ended &&
          j.session.generation >= kSchedTimedOutDone) {
        final TimedOutBatch? cut = TimedOutBatch.of(
          infra,
          <String>[for (final int id in t.units) ?j.units[id]?.path],
          <String>[...told, ?lastEvent],
        );
        _noteNodeHealth(
          t,
          n,
          cut?.hung.isNotEmpty ?? false ? _NodeHealth.none : _NodeHealth.failed,
          why: infra,
        );
        _finishTask(t, infra: infra, peakMb: peak);
        _resolved(j, t);
        _send(j, 'remoteDone', <String, Object?>{
          'task': t.id,
          'node': n.name,
          'exitCode': r.exitCode,
          'ranMs': r.ran.inMilliseconds,
          'infra': infra,
        });
        _maybeDone(j);
        _kick();
        return;
      }
      if (infra != null) {
        _remoteFailed(
          t,
          n,
          SchedRemoteFailureKind.other,
          infra,
          peakMb: peak,
          began: began(),
        );
        return;
      }
      if (over != null) {
        // Not a verdict on the units, whatever its code (flutter exits 0
        // on the sampler's TERM; its exit line says it, BUG-5993): this
        // node could not give them the memory. They go elsewhere; what it
        // reached is now what the job's memory key needs here at least
        // (_pastCap), so past the node's limit it is not placed here again.
        _remoteFailed(
          t,
          n,
          SchedRemoteFailureKind.other,
          'ended by its worker past its memory ceiling: '
          '${over.seenMb} MB > ${over.capMb} MB',
          peakMb: sample,
          overCapMb: over.capMb,
          began: true,
        );
        return;
      }
      // A memory failure of the node: it rests, the units go elsewhere, the
      // peak above was noted for the job's memory key.
      if (outOfMemory) {
        _remoteFailed(
          t,
          n,
          SchedRemoteFailureKind.memory,
          killed != null
              ? 'ended by a SIGKILL from outside its worker (exit $killed: '
                    'the OOM killer or jetsam'
                    '${peak == null ? '' : ', peak $peak MB'})'
              : 'the kernel OOM killer ended $oom process(es) there while '
                    'it ran (exit ${r.exitCode}'
                    '${peak == null ? '' : ', peak $peak MB'})',
          peakMb: peak,
          began: true,
        );
        return;
      }
      // Red for nothing but what the node lacks (BUG-6497). Once per unit:
      // what is red again elsewhere is red.
      if (r.exitCode != 0 &&
          j.kind == SchedJobKind.test &&
          faults.lacks.isNotEmpty &&
          !t.units.any(j.movedForLack.contains)) {
        j.movedForLack.addAll(t.units);
        n.update(
          (SchedRemoteNodeState s) =>
              s.noteLacking(faults.lacks, nowUs: _nowUs),
        );
        _remoteFailed(
          t,
          n,
          SchedRemoteFailureKind.lacks,
          'the node lacks ${_capsText(faults.lacks)}, which its tests need: '
          '${faults.said}',
          peakMb: peak,
          began: true,
        );
        return;
      }
      // A verdict: whatever failed there before, the node works.
      _noteNodeHealth(t, n, _NodeHealth.verdict);
      if (work is SchedGuestWork &&
          guestHost != null &&
          guestHost == n.guestHost &&
          j.prepareKey != null) {
        n.guestWarm[work.repo] = (
          key: j.prepareKey!,
          host: guestHost,
          atUs: _nowUs,
        );
      }
      if (j.kind == SchedJobKind.test) {
        final int? overhead = runner.overheadMs(r.ran);
        if (overhead != null) {
          t.overheadMs = overhead;
          _noteMs(_overheads, n.name, overhead);
          if (runner.loadMs case final int ms) _noteMs(_loads, n.name, ms);
        }
      }
      final Duration tested =
          j.kind != SchedJobKind.test || t.overheadMs == null
          ? r.ran
          : r.ran -
                Duration(milliseconds: t.overheadMs! + (runner.loadMs ?? 0));
      _notePace(j, t, exitCode: r.exitCode, ran: tested);
      _finishTask(t, exitCode: r.exitCode, peakMb: peak, peakNone: r.peakNone);
      final _Job? live = _jobs[j.key];
      if (live == null || live.ended) {
        _kick();
        return;
      }
      _noteSpeed(j, t, exitCode: r.exitCode, ran: tested);
      _resolved(j, t);
      _send(j, 'remoteDone', <String, Object?>{
        'task': t.id,
        'node': n.name,
        'exitCode': r.exitCode,
        'ranMs': r.ran.inMilliseconds,
      });
      _maybeDone(j);
      _kick();
    });
  }

  /// [t]'s slot is ready: what it runs is decided now, by what is left now
  /// (sched_policy.dart schedUnitsWhenReady). The rest of what it had booked
  /// is pending again.
  void _chooseUnits(_Task t, _Job j) {
    if (t.trial ||
        t.duplicateOf != null ||
        j.ended ||
        _drainingForHandOver(j)) {
      return;
    }
    // A copy: the world's running tasks may name [t]'s own list.
    final List<int> run = List<int>.of(
      unitsWhenReady(_world(_nowUs), t.id, extras: _extras()),
    );
    final Set<int> before = t.units.toSet();
    final Set<int> now = run.toSet();
    t
      ..units.clear()
      ..units.addAll(run)
      ..estMs =
          (_nowUs - t.startedUs) ~/ 1000 +
          (_weight(j, run) * _liveSpeed(t.node, _nowUs)).round() +
          (j.kind == SchedJobKind.test ? _loadMsOn(t.node, _nowUs) ?? 0 : 0);
    if (now.length == before.length && before.containsAll(now)) return;
    j.pending.removeWhere((SchedUnit u) => now.contains(u.id));
    _backToPending(j, before.difference(now));
    _log(
      '${schedSlotLabel(t.node, t.slot)} ${t.id} is ready: runs units '
      '${t.units}',
    );
    _kick();
  }

  /// [ids] of [j], booked and never begun, wait for a slot again.
  void _backToPending(_Job j, Iterable<int> ids) {
    for (final int id in ids) {
      final SchedUnit? u = j.units[id];
      if (u == null || !j.unresolved.contains(id)) continue;
      j.pending.add(u);
      j.pendingSinceUs[id] = _nowUs;
      _workCame = true;
    }
  }

  /// [t]'s slot has been getting ready for [limit]: its units go elsewhere,
  /// it is stopped, and gets nothing for a while -- the longer the more often
  /// this happens in a row; one that would take that long has longer next time
  /// (sched_policy.dart schedPrepareLimit).
  void _neverReady(_Task t, _RemoteNode n, _Job j, Duration limit) {
    if (!t.preparing) return;
    final int again = n.neverReady[t.slot] = (n.neverReady[t.slot] ?? 0) + 1;
    final Duration rest = kSchedNeverReadyRest * schedBusyBackoffFactor(again);
    _log(
      '${schedSlotLabel(n.name, t.slot)} ${t.id} is not ready after '
      '${limit.inSeconds} s: stopped, its units go elsewhere, and it rests '
      'for ${rest.inMinutes} min',
    );
    n.restUntilUs[t.slot] = _nowUs + rest.inMicroseconds;
    // At least that long: what is known of it from now on.
    t.prepareMs = limit.inMilliseconds;
    _noteMs(t.fresh ? _freshPrepares : _prepares, n.name, limit.inMilliseconds);
    final bool forNobody = t.givenUp;
    _backToPending(j, t.units);
    t
      ..units.clear()
      ..killed = true
      ..stoppedAs ??= SchedTaskOutcome.infra;
    _killRemote(t);
    if (forNobody) return;
    _send(j, 'note', <String, Object?>{
      'text':
          '${n.name}: not ready after ${limit.inMinutes} min; its units go '
          'elsewhere',
    });
    _kick();
  }

  /// The jobs [node] is resting for after a memory refusal of theirs, for
  /// its status line ('' when none).
  String _memShortText(String node, int now) {
    final List<String> resting = <String>[
      for (final _Job j in _jobs.values)
        if (!j.ended && now < (j.memShort[node]?.untilUs ?? 0))
          '${j.label}: ${j.memShort[node]!.why}',
    ];
    return resting.isEmpty
        ? ''
        : ', short of memory for ${resting.length} job(s) (${resting.join('; ')})';
  }

  /// Tells [t]'s client that the remote batch it was told started is over
  /// without a verdict (2026-11-30, review of #4694: only a note said so,
  /// and a single job whose remote copy failed and whose local run could
  /// not start waited for that copy forever).
  void _sendRemoteLost(_Task t, String why) {
    if (!t.announced) return;
    final _Job? j = _jobs[t.job];
    if (j == null || j.ended) return;
    _send(j, 'remoteLost', <String, Object?>{
      'task': t.id,
      'node': t.node,
      'why': why,
    });
  }

  /// A remote batch did not come to a verdict: record what it says about
  /// the node, and give its units back to the queue (or to its copy).
  void _remoteFailed(
    _Task t,
    _RemoteNode n,
    SchedRemoteFailureKind kind,
    String message, {
    int? peakMb,
    int? overCapMb,
    DistMemShort? memShort,
    bool began = false,
  }) {
    _log('${schedSlotLabel(n.name, t.slot)} ${t.id} ${kind.name}: $message');
    final String said = _oneLine('${kind.name}: $message');
    // A failed prepare is the snapshot's -- its dependencies, its build
    // files -- unless its prepare key is known to prepare elsewhere (another
    // node, or this machine): only then does it say the node cannot. The
    // key rests on this node either way (cannotPrepareUntilUs below).
    // Counted against the node, one broken branch would quarantine every
    // node it reached, and every other job with them (review of #5028).
    final String? prepareKey = _jobs[t.job]?.prepareKey;
    final bool preparedElsewhere =
        prepareKey != null &&
        (_preparedOn[prepareKey] ?? const <String>{}).any(
          (String o) => o != n.name,
        );
    // Busy, taken, leftovers: another run holds the slot. Memory: what this
    // job needs against what the machine has (refused) or could give (a
    // kill, past the ceiling). Killed: this scheduler stopped it. Gone:
    // there is no machine it could be about. None of it
    // says the node cannot run work; every other failure does, whatever its
    // kind or text -- a prepare only as above.
    final bool againstNode =
        !t.killed &&
        overCapMb == null &&
        switch (kind) {
          SchedRemoteFailureKind.busy ||
          SchedRemoteFailureKind.taken ||
          SchedRemoteFailureKind.leftovers ||
          SchedRemoteFailureKind.link ||
          SchedRemoteFailureKind.gone ||
          SchedRemoteFailureKind.lacks ||
          SchedRemoteFailureKind.memory => false,
          SchedRemoteFailureKind.prepare => preparedElsewhere,
          SchedRemoteFailureKind.unreachable ||
          SchedRemoteFailureKind.machine ||
          SchedRemoteFailureKind.noEvents ||
          SchedRemoteFailureKind.other => true,
        };
    _noteNodeHealth(
      t,
      n,
      againstNode ? _NodeHealth.failed : _NodeHealth.none,
      why: '${kind.name}: $message',
      machine: kind == SchedRemoteFailureKind.machine,
      noEvents: kind == SchedRemoteFailureKind.noEvents,
    );
    _finishTask(
      t,
      infra: '${kind.name}: $message',
      peakMb: peakMb,
      overCapMb: overCapMb,
      busy:
          kind == SchedRemoteFailureKind.busy ||
          kind == SchedRemoteFailureKind.taken ||
          kind == SchedRemoteFailureKind.leftovers ||
          kind == SchedRemoteFailureKind.link ||
          kind == SchedRemoteFailureKind.gone ||
          kind == SchedRemoteFailureKind.memory,
    );
    _sendRemoteLost(t, '${kind.name}: $message');
    final _Job? j = _jobs[t.job];
    if (t.killed || j == null || j.ended) {
      _kick();
      return;
    }
    final int now = _nowUs;
    switch (kind) {
      // Leftovers that could not be ended hold the slot like another run:
      // that slot rests, the node's other slots and the units go on.
      case SchedRemoteFailureKind.busy ||
          SchedRemoteFailureKind.leftovers ||
          SchedRemoteFailureKind.link:
        final int streak = n.busyStreak[t.slot] =
            (n.busyStreak[t.slot] ?? 0) + 1;
        n.busyUntilUs[t.slot] =
            now + busyBackoff.inMicroseconds * schedBusyBackoffFactor(streak);
      case SchedRemoteFailureKind.taken:
        // Another scheduler here claimed it after this round looked: a
        // fact read again from the machine's record, not a wait to guess.
        _scanRemoteClaims();
      case SchedRemoteFailureKind.memory:
        // The worker says what it has room for (avail - held - floor): a
        // smaller batch whose need fits there goes next, now; only when not
        // even one unit fits is the machine's memory held elsewhere and the
        // node rests (BUG-5917: a 16 GB Mac refused 22- and 11-suite
        // batches 4 minutes apart until the Mac-only suites stalled out,
        // while 2 suites fit its room).
        final int? roomMb = memShort == null
            ? null
            : memShort.availMb - memShort.heldMb - memShort.floorMb;
        // Removing ordinary suites cannot make even one heavy tester
        // fit below its floor. Back off immediately instead of submitting
        // the same heavy suite at every smaller batch size. A later
        // one-unit probe still goes through normal worker admission.
        final bool heavyBlocked =
            roomMb != null &&
            roomMb < schedMemHeavyNeedMb(1) &&
            t.units.any((id) => j.units[id]?.memHeavy == true);
        final int? fits = roomMb == null || heavyBlocked
            ? null
            : _unitsThatFit(j, n, below: t.units.length, roomMb: roomMb);
        // What was refused is this job's need against the room the
        // machine had: only this job rests there (SchedJob.memShortWhy,
        // BUG-5969). Kept in this daemon's job, not in the node's record
        // that every scheduler here shares: another job's batches -- this
        // daemon's or another's -- need what they need and go on to be
        // admitted or refused by the worker on their own.
        final _MemShort m = j.memShort[n.name] ??= _MemShort();
        final int oldLimit = m.limit;
        // Keep any earlier batch-size restriction (BUG-5978). The
        // fallback to one still applies when no ordinary batch fits.
        m.ordinaryUnits = heavyBlocked
            ? _unitsThatFit(
                j,
                n,
                below: (oldLimit > 0 ? oldLimit : j.units.length) + 1,
                roomMb: roomMb,
              )
            : null;
        m
          ..atUs = now
          ..why = message
          // Congestion: other admitted work held part of the memory, or
          // other runs were on the machine (theirs taken memory is out of
          // its available, not in held). Nothing else there and still no
          // room: the machine has none for it even idle.
          ..congested =
              memShort != null &&
              (memShort.heldMb > 0 ||
                  n.elsewhere.isNotEmpty ||
                  _tasks.values.any(
                    (_Task o) => o.node == n.name && o.id != t.id,
                  ))
          ..refusedNeedMb = memShort?.needMb
          ..lackedMb = roomMb == null ? null : memShort!.needMb - roomMb
          ..freedMb = 0
          ..refusedUnits = t.units.length
          ..heavyBlocked = heavyBlocked
          ..units =
              fits ?? (memShort != null ? 1 : schedHalfBatch(t.units.length));
        if (fits == null) {
          m
            ..streak += 1
            ..untilUs =
                now +
                busyBackoff.inMicroseconds * schedBusyBackoffFactor(m.streak);
        }
      // Whatever its numbers say, the node is only unavailable for now:
      // what it was asked for is held to what it could ever admit
      // (schedRemoteLimitMb), so its available memory is short only
      // because something else holds it now -- other admitted batches,
      // other runs, its owner's programs. A batch that could never fit
      // there is never sent (sched_policy.dart _memoryLimitBar); one that
      // keeps being refused is bounded by kSchedStalledFor, its units'
      // stall clocks going on across the backoffs (_Job.ran is called
      // only for a batch that ran).
      case SchedRemoteFailureKind.unreachable || SchedRemoteFailureKind.gone:
        n.guestWarm.clear();
        n.update(
          (SchedRemoteNodeState s) => s.unhealthyWhy = '${kind.name}: $message',
        );
      case SchedRemoteFailureKind.machine:
        // Quarantined at once (_noteNodeHealth above).
        j.avoidOn(n.name, t.units, 'not run there: $said');
      case SchedRemoteFailureKind.noEvents:
        // Ran none of them: they go elsewhere; the node is quarantined once
        // this happens kSchedNoEventsQuarantineAfter times in a row
        // (_noteNodeHealth above, BUG-6029).
        j.avoidOn(n.name, t.units, 'not run there: $said');
      case SchedRemoteFailureKind.prepare:
        final String? key = j.prepareKey;
        if (key != null) {
          n.update((SchedRemoteNodeState s) {
            s.cannotPrepareUntilUs
              ..removeWhere((String _, int until) => until <= now)
              ..[key] = now + kSchedCannotPrepareFor.inMicroseconds;
          });
          j.unready[n.name] = said;
          if (!preparedElsewhere && j.unready.length >= kSchedUnreadyMost) {
            // The snapshot's own fault by now: no more machines are kept busy,
            // or called, to find it out again.
            final String why =
                'not run anywhere: its snapshot could not be got ready on '
                '${j.unready.keys.join(', ')}, last $said';
            for (final String r in _remotes.keys) {
              j.avoidOn(r, j.units.keys, why);
            }
          }
        } else {
          j.avoidOn(n.name, t.units, 'not run there: $said');
        }
      case SchedRemoteFailureKind.lacks || SchedRemoteFailureKind.other:
        j.avoidOn(
          n.name,
          t.units,
          '${began ? 'cut short' : 'not run'} there: $said',
        );
    }
    // Busy and a memory refusal are not failures of the units: someone
    // else holds the slot, or the machine's memory, for now. A batch the
    // machine's memory ended
    // while it ran (the OOM killer, jetsam) did run there: like any other
    // end without a verdict it counts against that node for its units, so
    // one that keeps being killed there stops going there.
    final bool noFault =
        kind == SchedRemoteFailureKind.busy ||
        kind == SchedRemoteFailureKind.taken ||
        kind == SchedRemoteFailureKind.leftovers ||
        kind == SchedRemoteFailureKind.link ||
        kind == SchedRemoteFailureKind.gone ||
        (kind == SchedRemoteFailureKind.memory && memShort != null);
    if (!noFault) {
      for (final int id in t.units) {
        // Unreachable / prepare mark the node for a while; a unit that
        // meets it a second time there stops going there, so a node that
        // keeps coming back and failing cannot keep a unit forever.
        // Busy is not a failure of the unit (another run holds the slot).
        if (!(j.infraNodes[id] ??= <String>{}).add(n.name)) {
          j.avoidOn(n.name, <int>[
            id,
          ], '${began ? 'cut short' : 'not run'} there twice: $said');
        }
        // What never began says nothing of the unit, however many machines
        // there were it did not begin on: another may run it. 2026-12-31 two
        // machines that could not even start a batch kept its suites off all
        // the others, "failed it there" (130 suites, none had run).
        if (!began) continue;
        final Map<String, String> cut = j.cutShort[id] ??= <String, String>{};
        cut[n.name] = said;
        if (cut.length >= 2) {
          // It may be what ends the machines it runs on: only this one is left
          // for it (when its job allows; schedUnitOutlet decides).
          final String why =
              'not run there: cut short on ${<String>[for (final MapEntry<String, String> e in cut.entries) '${e.key} (${e.value})'].join(' and ')}';
          for (final String r in _remotes.keys) {
            j.avoidOn(r, <int>[id], why);
          }
        }
      }
    }
    if (!_handOverToCopy(j, t)) {
      final Set<int> pendingIds = <int>{
        for (final SchedUnit u in j.pending) u.id,
      };
      final List<SchedUnit> back = <SchedUnit>[
        for (final int id in t.units)
          if (!pendingIds.contains(id) && j.unresolved.contains(id))
            j.units[id]!,
      ];
      j.pending.insertAll(0, back);
      if (back.isNotEmpty) _workCame = true;
      for (final SchedUnit u in back) {
        j.pendingSinceUs[u.id] = now;
      }
    }
    if (kind != SchedRemoteFailureKind.busy &&
        kind != SchedRemoteFailureKind.taken) {
      // Memory included: the client hears why its batch did not start.
      _send(j, 'note', <String, Object?>{
        'text':
            '${n.name}: ${kind.name} ($message); '
            '${t.units.length} unit(s) go elsewhere',
      });
    }
    _kick();
  }

  static String _oneLine(String s) {
    final String line = s.split('\n').first.trim();
    return line.length <= 160 ? line : '${line.substring(0, 160)}...';
  }

  /// Who a trial claim or an infra failure comes from, across the
  /// schedulers of this machine: this daemon's state directory and [key].
  String _machineWide(String key) =>
      '${stateDir.path.replaceAll(r'\', '/')}:$key';

  /// Who holds the trial of [node] that a batch of [job] on [slot] is.
  String _trialClaim(Object job, String node, int slot) => schedTrialClaim(
    _machineWide('$job on ${schedSlotLabel(node, slot)}'),
    issuer: _aliveName,
  );

  /// Whether the scheduler whose `.alive` file is [name] runs.
  bool _issuerAlive(String name) {
    if (name == _aliveName) return true;
    final File f = File('${heavyDir.path}/$name');
    return f.existsSync() && _heldByAnother(f, unknown: true);
  }

  /// A trial batch a scheduler that is gone left out on [n] is let go, so
  /// that the next batch here is the trial (BUG-6929).
  bool _dropDeadTrial(_RemoteNode n) {
    final String? by = n.deadTrialBy(_issuerAlive);
    if (by == null) return false;
    bool dropped = false;
    try {
      n.update(
        (SchedRemoteNodeState s) =>
            dropped = s.dropDeadTrial(_issuerAlive, nowUs: _nowUs),
      );
    } on Object catch (e, st) {
      _log('${n.name}: letting the trial of $by go failed: $e\n$st');
      return false;
    }
    if (dropped) {
      _log('${n.name}: its trial is over, its scheduler is gone: $by');
    }
    return dropped;
  }

  /// Claims [n]'s trial batch for placement [p] in the machine's record;
  /// false when another placement (this daemon's or another scheduler's)
  /// has it.
  bool _claimTrial(_RemoteNode n, SchedPlacement p) {
    bool got = false;
    n.update(
      (SchedRemoteNodeState s) =>
          got = s.claimTrial(_trialClaim(p.job, n.name, p.slot), nowUs: _nowUs),
    );
    return got;
  }

  /// Records what the end of remote task [t] says of its node [n] in the
  /// machine's record, once per task: a verdict lifts any quarantine, a
  /// failure counts against the node ([machine]: at once), and a trial
  /// batch that ended with neither is let go. Every scheduler of this
  /// machine reads the result, so the batches of one scheduler that keep
  /// failing there keep the others' off too.
  void _noteNodeHealth(
    _Task t,
    _RemoteNode n,
    _NodeHealth h, {
    String? why,
    bool machine = false,
    bool noEvents = false,
  }) {
    if (t.healthNoted) return;
    t.healthNoted = true;
    if (h == _NodeHealth.verdict) {
      // The usual end: a working node with nothing on record. Read, not
      // written -- another scheduler may have recorded failures since.
      n.sync();
      if (n.healthClean) return;
    }
    final String trialBy = _trialClaim(t.job, n.name, t.slot);
    final String? was = n.quarantine?.why;
    bool lifted = false;
    bool closed = false;
    try {
      n.update((SchedRemoteNodeState s) {
        switch (h) {
          case _NodeHealth.verdict:
            lifted = s.noteVerdict() && was != null;
          case _NodeHealth.failed:
            closed = s.noteInfra(
              why ?? 'infra',
              job: _machineWide(t.job),
              nowUs: _nowUs,
              startedUs: t.startedUs,
              machine: machine,
              noEvents: noEvents,
              base: quarantineFor,
            );
          case _NodeHealth.none:
            if (t.trial) s.releaseTrial(trialBy);
        }
      });
    } on Object catch (e, st) {
      // The record could not be written: what this end says is lost, the
      // next batch's end says it again.
      _log('${n.name}: recording its health failed: $e\n$st');
      return;
    }
    if (lifted) {
      _log('${n.name}: quarantine lifted (a batch came to a verdict)');
    }
    if (closed) _log('${n.name}: ${n.quarantine?.why ?? 'quarantined'}');
  }

  // ----------------------------------------------------------- nodes & time

  DistSpeed _speed(String node, SchedJobKind kind) =>
      (_speeds[node] ??= <SchedJobKind, DistSpeed>{})[kind] ??= DistSpeed();

  /// How fast [node] is as far as is known now (DistSpeed.factorAt). A cloud
  /// machine that ran nothing (lately) is like the others.
  double _factor(String node, SchedJobKind kind) {
    if (node == kSchedLocalNode && _restedHere(_nowUs)) {
      return DistSpeed().factor;
    }
    final String like = schedMeasuredAs(node);
    return _speed(node, kind).factorAt(
      _nowMs,
      toward: like == node ? null : _speed(like, kind).factorAt(_nowMs),
    );
  }

  /// Times [t]'s node by [t], which ended, if it can (sched_work.dart
  /// schedSpeedSampleMs), or by the most it should have taken
  /// (schedSpeedMostWeightMs) if it took longer than the node was known to.
  /// [ran]: its tests, without what it was at before the first of them. Only a
  /// green batch: one whose suites do not load is over at once, and one that
  /// hung until its timeout is no slow machine.
  void _noteSpeed(
    _Job j,
    _Task t, {
    required int exitCode,
    required Duration ran,
  }) {
    if (exitCode != 0 || ran <= Duration.zero) return;
    final List<SchedUnit> units = _unitsOf(j, t.units);
    int? weightMs = schedSpeedSampleMs(j.kind, j.work, units);
    if (weightMs == null) {
      final int? most = schedSpeedMostWeightMs(j.kind, j.work, units);
      if (most == null ||
          most < kSchedSpeedLeastMs ||
          ran.inMilliseconds <= most * _factor(t.node, j.kind)) {
        return;
      }
      weightMs = most;
    }
    for (final String as in <String>{t.node, schedMeasuredAs(t.node)}) {
      _speed(
        as,
        j.kind,
      ).record(wallMs: ran.inMilliseconds, weightMs: weightMs, atMs: _nowMs);
    }
  }

  /// Takes down what [t], which is about to end, says of its node's pace
  /// ([SchedPaces]): of a green batch whose weights are measurements.
  void _notePace(
    _Job j,
    _Task t, {
    required int exitCode,
    required Duration ran,
  }) {
    if (exitCode != 0 || t.killed || ran <= Duration.zero) return;
    final int? weightMs = schedSpeedSampleMs(
      j.kind,
      j.work,
      _unitsOf(j, t.units),
    );
    if (weightMs == null) return;
    final SchedPace pace = (tookMs: ran.inMilliseconds, weightMs: weightMs);
    t.pace = pace;
    _paces.add(t.node, j.kind.name, pace);
  }

  List<SchedUnit> _unitsOf(_Job j, List<int> ids) => <SchedUnit>[
    for (final int id in ids) ?j.units[id],
  ];

  void _noteMs(Map<String, List<int>> of, String node, int ms) {
    final List<int> all = of[schedMeasuredAs(node)] ??= <int>[];
    all.add(ms);
    if (all.length > kSchedOverheadSamples) all.removeAt(0);
  }

  int _weight(_Job j, List<int> units) =>
      units.fold<int>(0, (int s, int id) => s + (j.units[id]?.weightMs ?? 0));

  void _readTypical() {
    _typicalReadUs = _nowUs;
    try {
      _typical = heavyTypicalRuns(
        readHeavyHistory(
          heavyDir,
          since: DateTime.now().subtract(kHeavyTypicalWindow),
        ),
      );
    } on Object catch (e) {
      _log('history: $e');
    }
  }

  void _useConfig(String path) {
    if (path == _configPath) return;
    if (!File(path).isAbsolute) {
      // Relative to whose directory? Not the daemon's (<state>/sched):
      // clients and the launcher send absolute paths.
      _log('workers config path is not absolute, ignored: $path');
      return;
    }
    _log('workers config: $path');
    _configPath = path;
    _readConfig(path);
  }

  /// Reads the workers config, and the cloud nodes' beside it, as they are
  /// now. What it says takes effect at once, whatever runs: a node whose
  /// entry changed is the only one that waits, for its own work.
  void _readConfig(String path) {
    // Before the reading: a write during it is seen as one more change.
    _configStamp = _stampOf(path);
    _readAutoGate();
    try {
      final Object? decoded = jsonDecode(File(path).readAsStringSync());
      final Set<String> caps = <String>{};
      if (decoded is Map && decoded['workers'] is List) {
        for (final Object? w in decoded['workers']! as List<Object?>) {
          if (w is Map && w['kind'] == 'local' && w['capabilities'] is List) {
            caps.addAll((w['capabilities']! as List<Object?>).cast<String>());
          }
        }
      }
      _localConfigured = schedConfiguredCaps(caps);
    } on Object catch (e) {
      _log('workers config $path: $e');
    }
    try {
      _wantedRemotes = <String, SchedRemoteEntry>{
        for (final SchedRemoteEntry e in remotes(path)) e.name: e,
      };
    } on Object catch (e, st) {
      _wantedRemotes = <String, SchedRemoteEntry>{};
      _log('remote nodes from $path: $e\n$st (local node only)');
    }
    _settleRemotes();
    _log('remote nodes: ${_wantedRemotes.keys.join(', ')}');
    _kick();
  }

  /// Brings [_remotes] to [_wantedRemotes], node by node. One whose entry is
  /// the same stays as it is, with its locks, its warm checkouts and its
  /// running batches. One whose entry changed or went is let go as soon as
  /// nothing of this daemon runs there, and until then takes nothing new
  /// ([_RemoteNode.leaving]); then the one that takes its place is made.
  ///
  /// Until generation 59 any change waited for a moment with no remote task
  /// at all, which new placements kept from ever coming (BUG-6427).
  void _settleRemotes() {
    final Set<String> working = <String>{
      for (final _Task t in _tasks.values)
        if (!t.local) t.node,
    };
    for (final _RemoteNode n in _remotes.values.toList()) {
      final SchedRemoteEntry? entry = _wantedRemotes[n.name];
      if (entry?.spec == n.spec) {
        // Also one that was leaving: the config was changed back.
        n.leaving = null;
        continue;
      }
      if (working.contains(n.name)) {
        final _Leaving how = entry == null
            ? _Leaving.removed
            : _Leaving.replaced;
        if (n.leaving != how) {
          n.leaving = how;
          _log('${n.name}: ${how.name} in the config once its work here ends');
          _stopGettingReady(n.name);
        }
        continue;
      }
      _remotes.remove(n.name);
      _log('${n.name}: let go (${entry == null ? 'removed' : 'changed'})');
      // close(), not a release of heldSlots: a lock whose take is in flight
      // (a prefetch) is not held yet and would be left behind with the old
      // node object (sched_remote.dart SchedRemote.close).
      if (drivesRemotes) {
        unawaited(
          n.remote.close().catchError(
            (Object e) => _log('${n.name} close: $e'),
          ),
        );
      }
    }
    if (_wantedRemotes.keys.every(_remotes.containsKey)) return;
    // In the config's order; what is on its way out comes last.
    final Map<String, _RemoteNode> next = <String, _RemoteNode>{};
    for (final SchedRemoteEntry e in _wantedRemotes.values.toList()) {
      try {
        next[e.name] = _remotes[e.name] ?? _makeRemote(e);
      } on Object catch (err, st) {
        // Tried again when the config changes, not at every tick.
        _wantedRemotes.remove(e.name);
        _log('${e.name}: could not be made: $err\n$st');
      }
    }
    for (final _RemoteNode n in _remotes.values) {
      next.putIfAbsent(n.name, () => n);
    }
    _remotes
      ..clear()
      ..addAll(next);
    if (_sessions.isNotEmpty) _probeAll();
    _kick();
  }

  _RemoteNode _makeRemote(SchedRemoteEntry entry) {
    final SchedRemote r = entry.make();
    if (r case final SchedPushes p) {
      p.onPushed = ({required bool stalled}) =>
          _health?.pushed(schedMeasuredAs(r.name), stalled: stalled);
    }
    return _RemoteNode(
      r,
      SchedRemoteNodeStore(
        Directory('${heavyDir.path}/remote-nodes'),
        node: r.name,
        address: r.address,
      ),
      spec: entry.spec,
    );
  }

  void _ensureProbing() {
    if (!drivesRemotes) return;
    _probeTimer ??= Timer.periodic(probeEvery, (_) {
      // A machine is kept only by who still hears of it.
      if (_sessions.isNotEmpty || _keptIdle().isNotEmpty) {
        _guard('probe', _probeAll);
      }
    });
    final int now = _nowUs;
    if (_remotes.values.any(
      (_RemoteNode n) => now - n.lastProbeUs > probeEvery.inMicroseconds,
    )) {
      _probeAll();
    }
  }

  /// A probe result of [n] fresh enough to answer `placeable` with (from
  /// this daemon or another scheduler here).
  bool _probedFresh(_RemoteNode n) =>
      n.probedUs != 0 && _nowUs - n.probedUs <= 2 * probeEvery.inMicroseconds;

  /// Probes every remote node whose machine record has no probe from the
  /// last half [probeEvery] ([force]: every one), unless another scheduler
  /// here probes it right now: one prober per node for the machine
  /// (SchedRemoteNodeStore.tryProbe), the others read its result
  /// ([_syncNodes]).
  void _probeAll({bool force = false}) {
    if (!drivesRemotes) return;
    _checkOfficialScripts();
    _wantNodes();
    _expectNodes();
    final int now = _nowUs;
    for (final _RemoteNode n in _remotes.values) {
      if (n.probing) continue;
      n.sync();
      // A trusted node this daemon has no develop worker files for: its
      // probe would install none and ask the node's old ones what they
      // lack -- no fact of the machine for the shared record. It reads
      // what a daemon that has them found.
      if (n.remote.ownWhy != null) continue;
      if (!force && now - n.lastProbeUs < probeEvery.inMicroseconds ~/ 2) {
        continue;
      }
      if (!n.store.tryProbe()) continue;
      n.probing = true;
      unawaited(_probeOne(n, now));
    }
  }

  /// Probes [n] (this daemon holds its probe lock) and records what it
  /// found in the machine's record. Whatever happens -- the probe or the
  /// record write failing -- the probe lock is let go at the end, so the
  /// node is probed again (by this daemon or another).
  Future<void> _probeOne(_RemoteNode n, int startedUs) async {
    final String? was = n.unhealthyWhy;
    String? exesLine;
    bool reachable = false;
    try {
      n.update((SchedRemoteNodeState s) => s.lastProbeUs = startedUs);
      final bool exes = n.exesDue;
      SchedProbe? p;
      Object? error;
      try {
        p = await n.remote.probe(executables: exes);
      } on Object catch (e, st) {
        error = e;
        _log('${n.name} probe failed: $e\n$st');
      }
      final int at = _nowUs;
      final SchedProbe? probe = p;
      n.update((SchedRemoteNodeState s) {
        s.probedUs = at;
        if (probe == null) {
          s.unhealthyWhy = 'probe failed: $error';
          return;
        }
        // A quarantine is not the probe's to lift: it is kept apart in the
        // record (SchedRemoteNodeState.quarantineAt) and only a batch's
        // verdict ends it -- a node that answers a probe may still fail
        // every prepare (BUG-5975).
        s
          ..unhealthyWhy = probe.unhealthyWhy
          ..flutterVersion = probe.flutterVersion
          ..memTotalMb = probe.memTotalMb;
        // A node that did not answer said nothing of its owner's setting.
        if (probe.reachable) s.ownPlatformOnly = probe.ownPlatformOnly;
        if (probe.memIdleMb case final int idle?) {
          s
            ..memIdleMb = idle
            ..memIdleUs = at;
        }
        if (probe.loadMilli case final int load?) {
          s
            ..loadMilli = load
            ..loadUs = at;
        }
        // A cloud probe carries the heartbeat even when the next costly
        // SSH executable probe is not due. Keep the shared record in sync.
        final Set<String>? found = probe.executables;
        final bool changed =
            n.remote is CloudSchedRemote &&
            found != null &&
            (s.exesWhy != null ||
                found.length != s.exes.length ||
                !s.exes.containsAll(found));
        if ((exes || changed) && probe.reachable && probe.why == null) {
          s
            ..exes = found ?? <String>{}
            ..exesWhy = found == null
                ? 'not reported (its worker_setup predates the exes probe)'
                : null
            ..exesProbedUs = at;
          exesLine = found == null
              ? s.exesWhy
              : found.isEmpty
              ? 'none'
              : (found.toList()..sort()).join(',');
        }
        if (probe.reachable) s.scripts = probe.scripts;
      });
      reachable = probe?.reachable ?? false;
      if (!reachable) n.guestWarm.clear();
      if (exesLine != null) _log('${n.name}: host executables $exesLine');
      if (n.unhealthyWhy != was) {
        _log(
          '${n.name}: ${n.unhealthyWhy ?? 'healthy (Flutter ${n.flutterVersion})'}',
        );
      }
    } on Object catch (e, st) {
      // The machine's record could not be written: the result is lost,
      // the next probe asks again.
      _log('${n.name}: recording its probe failed: $e\n$st');
    } finally {
      n.store.probeDone();
      n.probing = false;
    }
    if (reachable) {
      _checkOfficialScripts();
      _maybeUpdateScripts(n);
    }
    // A worker may be up but unable to run the queued command. Reconsider
    // which provider to ask as soon as its tool probes come back.
    if (n.remote is SchedWakeable &&
        (exesLine != null || n.unhealthyWhy != was) &&
        _jobs.values.any(
          (_Job j) =>
              j.remoteAllowed &&
              j.pending.isNotEmpty &&
              schedGuestCloudTools(j.work).isNotEmpty,
        )) {
      _workCame = true;
    }
    _lookAtClouds();
    _kick();
    _answerPlaceable();
  }

  /// Reads every remote node's machine record (another scheduler here
  /// probed it, or recorded a failure there); re-plans when one changed.
  void _syncNodes() {
    bool changed = false;
    for (final _RemoteNode n in _remotes.values) {
      if (n.sync()) changed = true;
      if (_dropDeadTrial(n)) changed = true;
    }
    if (changed) {
      _kick();
      _answerPlaceable();
    }
  }

  /// Reads develop's worker files, at most every [kSchedScriptsCheckEvery]
  /// and only while there are remote nodes (sooner while a trusted one has
  /// none to run); then asks every shim node behind them to update, and
  /// keeps them for the trusted ones.
  void _checkOfficialScripts() {
    final SchedOfficialScriptsFn? read = officialScripts;
    if (read == null || _officialChecking) return;
    if (_remotes.isEmpty) return;
    final Duration every = _workerFiles.files == null
        ? kSchedScriptsRetryEvery
        : kSchedScriptsCheckEvery;
    if (_officialCheckedUs != 0 &&
        _nowUs - _officialCheckedUs < every.inMicroseconds) {
      return;
    }
    _officialChecking = true;
    _officialCheckedUs = _nowUs;
    read()
        .then(
          (SchedWorkerFiles f) {
            final String v = f.version;
            if (v != _officialScripts) _log('worker scripts on develop: $v');
            _officialScripts = v;
            _officialScriptsWhy = null;
            if (f.files.isNotEmpty) {
              _workerFiles
                ..files = f
                ..why = null;
              try {
                f.save(_keptWorkerFiles(stateDir));
              } on FileSystemException catch (e) {
                _log('keeping the worker scripts: $e');
              }
            }
          },
          onError: (Object e) {
            _officialScriptsWhy = '$e';
            _workerFiles.why = '$e';
            _log('worker scripts on develop: $e');
          },
        )
        .whenComplete(() {
          _officialChecking = false;
          for (final _RemoteNode n in _remotes.values) {
            _maybeUpdateScripts(n);
          }
          // A trusted node this daemon had no worker files for is usable
          // now (SchedRemote.ownWhy): placed at once, not at its next
          // probe.
          _kick();
          _answerPlaceable();
        });
  }

  /// Asks [n] to update its installed files when its owner allows it and
  /// develop's differ (at most every [kSchedScriptsUpdateEvery]); a probe
  /// afterwards shows what it has. Only between runs: a run spans several
  /// connections to the installed shim and slot.sh (lock, prepare, run,
  /// finish), so not while this daemon holds a slot of the node or runs
  /// anything there (the shim itself also turns `update` down while any
  /// checkout is locked).
  void _maybeUpdateScripts(_RemoteNode n) {
    if (_stopped || n.updatingScripts) return;
    if (!schedScriptsWantUpdate(n.scripts, _officialScripts)) return;
    if (n.remote.heldSlots.isNotEmpty ||
        _tasks.values.any((_Task t) => t.node == n.name)) {
      return;
    }
    if (n.scriptsAskedUs != 0 &&
        _nowUs - n.scriptsAskedUs < kSchedScriptsUpdateEvery.inMicroseconds) {
      return;
    }
    n.updatingScripts = true;
    n.scriptsAskedUs = _nowUs;
    _log(
      '${n.name}: worker scripts ${n.scripts!.version} behind develop '
      '$_officialScripts; asking it to update',
    );
    n.remote.updateScripts().then((String r) {
      n.updatingScripts = false;
      n.scriptsLastAsk = r;
      _log('${n.name}: update: $r');
      if (!_stopped && _sessions.isNotEmpty) _probeAll();
    });
  }

  /// The workers config and the cloud nodes' beside it, as last changed.
  static String _stampOf(String path) =>
      '${File(path).statSync().modified} '
      '${File(schedCloudConfigPath(path)).statSync().modified} '
      '${File(schedCodexConfigPath(path)).statSync().modified}';

  void _onTick() {
    if (_stopped) return;
    final int now = _nowUs;
    _scanForeign();
    _endDeaf(now);
    _syncNodes();
    _lookAtHealth();
    final String? path = _configPath;
    if (path != null) {
      try {
        final String m = _stampOf(path);
        if (_configStamp != null && m != _configStamp) {
          _log('workers config changed');
          _readConfig(path);
        }
      } on FileSystemException {
        // Gone for a moment (an editor replacing it): next tick.
      }
      _settleRemotes();
    }
    // One asked for is late by now, or one that was there fell silent.
    if (_sessions.isNotEmpty) _lookAtClouds();
    // Retiring too: it starts nothing then, but still ends a run whose PR
    // moved on (SchedAutoGate.retire).
    autoGate?.tick();
    if (now - _typicalReadUs > const Duration(hours: 1).inMicroseconds) {
      _readTypical();
    }
    for (final _RemoteNode n
        in drivesRemotes ? _remotes.values : const <_RemoteNode>[]) {
      final Set<int> held = n.remote.heldSlots;
      n.lastUsedUs.removeWhere((int slot, int _) => !held.contains(slot));
      for (final int slot in held) {
        if (n.elsewhere.containsKey(slot) ||
            _tasks.values.any(
              (_Task t) => t.node == n.name && t.slot == slot,
            )) {
          continue;
        }
        // Held without ever running here (a prefetch took it, another
        // scheduler here used it): idle from now; release() leaves it to
        // whoever here used it within remoteIdleRelease.
        final int last = n.lastUsedUs.putIfAbsent(slot, () => now);
        if (now - last < remoteIdleRelease.inMicroseconds) continue;
        n.lastUsedUs.remove(slot);
        _log('${schedSlotLabel(n.name, slot)} idle: releasing');
        unawaited(
          n.remote
              .release(slot, idleFor: remoteIdleRelease)
              .catchError(
                (Object e) =>
                    _log('${schedSlotLabel(n.name, slot)} release: $e'),
              ),
        );
      }
    }
    // Re-plan while anything waits: busy backoffs and cannot-prepare marks
    // expire, wait limits run out, foreign holders come and go.
    if (_anyUnbegun) _kick();
    // With automatic gate claims on it stays: nobody else would look at
    // the pull requests.
    if (_sessions.isEmpty &&
        _tasks.isEmpty &&
        _jobs.isEmpty &&
        _keptIdle().isEmpty &&
        !(autoGate?.keepsAlive ?? false)) {
      _idleSinceUs ??= now;
      if (now - _idleSinceUs! >= idleExit.inMicroseconds) {
        unawaited(_shutdown('idle for ${idleExit.inMinutes} min'));
      }
    } else {
      _idleSinceUs = null;
    }
    if (_retiredDone) unawaited(_shutdown('retired'));
  }

  // ------------------------------------------------------------------ health

  /// Of the machine's released scheduler only: a private one is code somebody
  /// works on, and the shared one has the machines and everybody's work.
  /// Null too once it has handed over.
  SchedHealth? _health;
  late final SchedHealthFile _healthFile = SchedHealthFile(
    stateDir,
    environment: launchEnv,
    generation: kSchedGeneration,
  );
  late final SchedHealthSend? _healthSend =
      _healthSendOf ?? schedHealthSend(launchEnv, stateDir: stateDir);
  int _healthUs = 0;
  bool _healthSaid = false;

  /// Something is to be sent; from when on, when it last was, and how often it
  /// did not work since.
  bool _healthDue = false;
  bool _healthSending = false;
  int _healthSendUs = 0;
  int _healthToldUs = 0;
  int _healthTries = 0;

  void _openHealth() {
    if (!released) return;
    final SchedHealth h = _healthFile.open(_nowMs);
    _healthDue = h.episodes.isNotEmpty;
    _health = h;
    _keepHealth();
  }

  /// Never in the way of the work: whatever goes wrong in here is a line in
  /// the log, once.
  void _lookAtHealth() {
    final SchedHealth? h = _health;
    final int now = _nowUs;
    if (h == null || now - _healthUs < healthEvery.inMicroseconds) return;
    _healthUs = now;
    try {
      if (h.tick(_nowMs, _healthSight(now))) {
        _healthDue = true;
        _healthTries = 0;
        _healthSendUs = 0;
      } else if (now - _healthToldUs >
              const Duration(hours: 1).inMicroseconds &&
          h.episodes.any((SchedHealthEpisode e) => e.endedMs == null)) {
        // That it still is so: one that is heard of no more counts as over.
        _healthDue = true;
      }
    } on Object catch (e, st) {
      if (!_healthSaid) _log('health: $e\n$st');
      _healthSaid = true;
    }
    _keepHealth();
    _sendHealth(now);
  }

  void _keepHealth({String? stopped}) {
    try {
      _healthFile.write(_health!, _nowMs, stopped: stopped);
    } on Object catch (e) {
      if (!_healthSaid) _log('health.json: $e');
      _healthSaid = true;
    }
  }

  void _closeHealth(String why) {
    if (_health == null) return;
    _keepHealth(stopped: why);
    _health = null;
  }

  void _sendHealth(int now) {
    final SchedHealthSend? send = _healthSend;
    if (send == null || !_healthDue || _healthSending || now < _healthSendUs) {
      return;
    }
    _healthSending = true;
    _healthDue = false;
    unawaited(() async {
      bool took = false;
      try {
        took = await send();
      } on Object catch (e) {
        _log('sending the health report: $e');
      }
      _healthSending = false;
      // What came meanwhile goes at once, the rest later and later.
      if (took) {
        _healthTries = 0;
        _healthToldUs = _nowUs;
        return;
      }
      if (_healthTries == 0) _log('the health report was not taken; later');
      _healthDue = true;
      _healthSendUs =
          _nowUs +
          (const Duration(minutes: 10) * (1 << math.min(_healthTries++, 4)))
              .inMicroseconds;
    }());
  }

  /// Whether somebody waits for [j].
  bool _awaited(_Job j) => j.priority != SchedPriority.gate && !j.assistHosted;

  SchedHealthSight _healthSight(int now) {
    final List<_Job> waiting = <_Job>[
      for (final _Job j in _jobs.values)
        if (!j.ended && !j.doneSent && j.pending.isNotEmpty) j,
    ];
    return (
      clouds: <SchedHealthCloud>[
        for (final SchedCloudProvider p in SchedCloudProvider.values)
          if (_cloudNodes(p).toList()
              case final List<(_RemoteNode, SchedWakeable)> all
              when all.isNotEmpty)
            (
              name: p.prefix,
              up: all
                  .where(((_RemoteNode, SchedWakeable) c) => c.$2.there)
                  .length,
              machines: all.length,
              wanted:
                  _reserveWhy(p) == null &&
                  waiting.any(
                    (_Job j) =>
                        j.cloudOk &&
                        j.remoteAllowed &&
                        (j.nodes == null ||
                            all.any(
                              ((_RemoteNode, SchedWakeable) c) =>
                                  j.nodes!.contains(c.$1.name),
                            )),
                  ),
              why: _clouds.of(p).outage?.why,
              noShows: <String?>[
                for (final (_RemoteNode n, SchedWakeable w) in all)
                  if (_missed(p, w) case final SchedCloudMissed m
                      when m.kind == SchedCloudMiss.passes &&
                          _nowMs - m.atMs <
                              kSchedCloudNoShowKept.inMilliseconds)
                    switch (n.remote) {
                      final CloudSchedRemote c => c.session,
                      _ => null,
                    },
              ],
            ),
      ],
      waiting: <SchedHealthJob>[
        for (final _Job j in waiting)
          // Hosted shards it helps out with start elsewhere if not here.
          if (!j.assistHosted)
            (
              id: j.key,
              kind: j.kind.name,
              gate: j.priority == SchedPriority.gate,
              // Other after any of it began or ended.
              step:
                  j.tookMs +
                  _tasks.values
                      .where((_Task t) => t.job == j.key)
                      .fold<int>(0, (int s, _Task t) => s ^ t.startedUs),
              etaMs: switch (j.told) {
                (:final int ms, :final int atUs) => math.max(
                  0,
                  ms - (now - atUs) ~/ 1000,
                ),
                null => null,
              },
            ),
      ],
      running: <SchedHealthTask>[
        for (final _Task t in _tasks.values)
          (
            id: t.id,
            node: schedMeasuredAs(t.node),
            kind: t.kind.name,
            estMs: _jobs[t.job]?.isLease ?? true
                ? math.max(t.firstEstMs, kSchedHealthGrantLeast.inMilliseconds)
                : t.firstEstMs,
            idle: _heldIdle(t),
          ),
      ],
    );
  }

  /// Whether [t] has its slot and nothing of it runs: here nobody holds the
  /// grant (SchedGrantHold: whoever works on it does), elsewhere none of its
  /// suites are left with it. The lock file is made by who takes the grant and
  /// goes with him, so the look is never in the way of one just taking it.
  bool _heldIdle(_Task t) {
    if (!t.local) {
      return t.units.isEmpty &&
          (t.kind == SchedJobKind.test || t.kind == SchedJobKind.itest);
    }
    final String? grant = t.grant;
    if (grant == null) return false;
    final File lock = File(grant);
    return !lock.existsSync() || !_heldByAnother(lock, unknown: true);
  }

  // ------------------------------------------------------- retire & shutdown

  /// Retiring and nothing in flight is left: its tasks, its jobs and the
  /// automatic gate runs it started (SchedAutoGate.retire lets them finish).
  bool get _retiredDone =>
      _retiring &&
      _tasks.isEmpty &&
      !_jobs.values.any((_Job j) => !j.ended) &&
      !(autoGate?.keepsAlive ?? false);

  /// Hands over to a newer daemon: lets daemon.lock go, removes
  /// endpoint.json (when still ours), refuses new work, and exits once what
  /// is in flight is done -- automatic gate runs included. Its slot files
  /// are foreign to the successor.
  void _retire(String why) {
    if (_retiring || _stopped) return;
    _retiring = true;
    _log('retiring: $why');
    // Before the next one may start: it goes on from this.
    _closeHealth('retired');
    _stopGettingReady();
    autoGate?.retire();
    SchedEndpoint.deleteIfOurs(stateDir, token);
    _releaseDaemonLock();
    _handOver();
    _kick();
  }

  /// Whether [j]'s client has the next scheduler do what is left of it
  /// ([kSchedPartialHandOver]).
  bool _handsOverRemaining(_Job j) =>
      !j.ended &&
      !j.doneSent &&
      !j.isLease &&
      !j.step &&
      j.handsOver &&
      j.session.generation >= kSchedPartialHandOver;

  /// What [j] still has to run is the next scheduler's: nothing more of it
  /// starts here, and once what runs has ended it is given back.
  bool _drainingForHandOver(_Job j) =>
      _retiring && _handsOverRemaining(j) && j.pending.isNotEmpty;

  /// Gives back what nothing of has begun, and the rest of what has
  /// ([_drainingForHandOver]): the next scheduler has it wait with everything
  /// else, in its place. Two queues for the same machines know nothing of each
  /// other, and the one of 2026-12-31 went on for 40 minutes, once with 17
  /// suites on a machine that five younger ones waited for. The steps of what
  /// runs here stay (kSchedCompilePurpose), and so does the rest of what an
  /// older client asked for: it would ask for all of it again, or once only.
  void _handOver() {
    final List<_Job> give = <_Job>[
      for (final _Job j in _jobs.values)
        if (j.handsOver &&
            !j.step &&
            j.tasks.isEmpty &&
            (j.untouched || _drainingForHandOver(j)))
          j,
    ];
    if (give.isEmpty) return;
    _log(
      'handing over ${give.length} request(s) to the next scheduler: '
      '${give.map((_Job j) => j.key).join(', ')}',
    );
    for (final _Job j in give) {
      _end(
        j,
        kSchedEndFailed,
        why: 'the scheduler is retiring',
        retiring: true,
      );
    }
  }

  /// Last at shutdown: from now on this daemon's untaken grants read as
  /// abandoned (none are left: every task has finished and dropped them).
  void _releaseAliveLock() {
    final RandomAccessFile? lock = _aliveLock;
    if (lock == null) return;
    _aliveLock = null;
    final File f = File('${heavyDir.path}/$_aliveName');
    schedProcessLocks.remove(schedLockKey(f));
    try {
      lock.closeSync();
      f.deleteSync();
    } on FileSystemException catch (e) {
      _log('$_aliveName: $e');
    }
  }

  void _releaseDaemonLock() {
    final RandomAccessFile? lock = _daemonLock;
    if (lock == null) return;
    _daemonLock = null;
    schedProcessLocks.remove(
      schedLockKey(File('${stateDir.path}/daemon.lock')),
    );
    try {
      lock.closeSync();
    } on FileSystemException catch (e) {
      _log('daemon.lock close: $e');
    }
  }

  Future<void> _shutdown(String why) async {
    if (_stopped) return;
    _stopped = true;
    _log('shutting down: $why');
    _closeHealth(why);
    _tick?.cancel();
    _compileTimer?.cancel();
    autoGate?.close('shutting down');
    _probeTimer?.cancel();
    for (final _PlaceableAsk ask in _placeableAsks) {
      ask.timer?.cancel();
    }
    _placeableAsks.clear();
    try {
      await _server?.close();
    } on Object catch (e) {
      _log('server close: $e');
    }
    for (final _Session s in _sessions.values.toList()) {
      await s.wire.close();
    }
    for (final _Job j in _jobs.values) {
      j.cancelTimers();
    }
    for (final _Task t in _tasks.values.toList()) {
      if (!t.local) {
        await _remotes[t.node]?.remote
            .kill(t.slot)
            .timeout(const Duration(seconds: 30))
            .catchError(
              (Object e) => _log('${schedSlotLabel(t.node, t.slot)} kill: $e'),
            );
      }
      _finishTask(t, infra: 'scheduler $why');
    }
    await Future.wait(<Future<void>>[
      if (drivesRemotes)
        for (final _RemoteNode n in _remotes.values)
          n.remote
              .close()
              .timeout(const Duration(seconds: 60))
              .catchError((Object e) => _log('${n.name} close: $e')),
    ]);
    for (final MapEntry<int, RandomAccessFile> e in _heldSlots.entries) {
      schedProcessLocks.remove(
        schedLockKey(File('${heavyDir.path}/slot-${e.key}.lock')),
      );
      try {
        e.value.closeSync();
      } on FileSystemException {
        // Closing at exit: the OS drops it with the process anyway.
      }
    }
    _heldSlots.clear();
    _compile.close();
    SchedEndpoint.deleteIfOurs(stateDir, token);
    _releaseDaemonLock();
    _releaseAliveLock();
    _log('stopped');
    if (!_done.isCompleted) _done.complete();
  }

  // ----------------------------------------------------------------- status

  /// The `status` text (heavy.dart --status prints it).
  List<String> statusLines() {
    final int now = _nowUs;
    String mins(int us) {
      final int s = us ~/ 1000000;
      return s < 120 ? '$s s' : '${s ~/ 60} min';
    }

    final List<String> out = <String>[
      'scheduler pid $pid (proto $kSchedProtocol, generation '
          '$kSchedGeneration, build $hash), up ${mins(now - _startedUs)}, '
          '${_sessions.length} session(s), in a job: '
          '${schedInJob() ? 'yes' : 'no'}${_retiring ? ', RETIRING' : ''}'
          '${drivesRemotes ? '' : ', private: $kSchedPrivateRemoteWhy'}',
      ?schedNoStepsLine(_stepsWhy()),
      ...?autoGate?.statusLines(),
      ..._cloudLines(),
    ];
    final List<_Task> local = <_Task>[
      for (final _Task t in _tasks.values)
        if (t.local) t,
    ];
    final SchedNode localNode = _localNode(now);
    final int booked =
        local.fold<int>(0, (int s, _Task t) => s + t.memMb) +
        localNode.foreignBookedMb;
    out.add(
      'node local: ${local.where((_Task t) => t.slot < kLightSlotBase).length}'
      '/$slots slots, ${local.where((_Task t) => t.slot >= kLightSlotBase && t.slot < kNativeSlotBase).length}'
      '/$kLightSlotCount light, '
      '${local.where((_Task t) => t.slot >= kNativeSlotBase).length} native, '
      'booked $booked/${budgetMb ?? '-'} MB, speed '
      '${_factor(kSchedLocalNode, SchedJobKind.test).toStringAsFixed(2)}'
      ', caps ${_capsText(_localCaps)}',
    );
    if (_compile.line case final String line) out.add('  $line');
    for (final _Foreign f in _foreign) {
      out.add(
        '  foreign: slot ${f.slot} ${f.label} (pid ${f.pid}, ${f.mb} MB; '
        'held outside this scheduler)',
      );
    }
    for (final _RemoteNode n in _remotes.values) {
      // What another scheduler here runs there is no free slot either.
      final int used = <int>{
        for (final _Task t in _tasks.values)
          if (t.node == n.name) t.slot,
        ...n.elsewhere.keys,
      }.length;
      final List<String> warm = <String>[
        for (int i = 0; i < n.remote.slots; i++)
          if (n.remote.warmCommit(i) case final String c)
            '${schedSlotMark(i)} ${c.substring(0, c.length.clamp(0, 10))}',
      ];
      final String scripts = schedScriptsStatus(
        n.scripts,
        official: _officialScripts,
        officialWhy: _officialScriptsWhy,
        lastAsk: n.updatingScripts ? 'updating now' : n.scriptsLastAsk,
      );
      out.add(
        'node ${n.name}: ${n.healthy ? 'healthy' : 'unhealthy (${n.unhealthyWhy})'}'
        ', Flutter ${n.flutterVersion ?? '?'}, $used/${n.remote.slots} slots, '
        'booked ${_tasks.values.where((_Task t) => t.node == n.name).fold<int>(0, (int s, _Task t) => s + t.memMb)}'
        '/${n.memBudgetMb ?? '-'} MB, '
        'speed ${_factor(n.name, SchedJobKind.test).toStringAsFixed(2)}'
        ', caps ${_capsText(n.capabilities)}'
        '${n.exesWhy == null ? '' : ' (host executables ${n.exesWhy})'}'
        '${n.lacking.isEmpty ? '' : ' (a batch showed it lacks ${_capsText(n.lacking)})'}'
        '${n.ownPlatformOnly ? ', only what ${n.remote.platform.name} alone can run (its owner)' : ''}'
        '${warm.isEmpty ? '' : ', warm ${warm.join(' ')}'}'
        '${n.busyUntilUs.isEmpty ? '' : ', busy ${n.busyUntilUs.keys.map((int s) => schedSlotMark(s)).join(' ')}'}'
        '${n.restUntilUs.isEmpty ? '' : ', never got ready ${n.restUntilUs.keys.map((int s) => schedSlotMark(s)).join(' ')}'}'
        '${n.elsewhere.isEmpty ? '' : ', in use here by ${n.elsewhere.entries.map((MapEntry<int, String> e) => '${schedSlotMark(e.key)} ${e.value}').join('; ')}'}'
        "${n.remote.dedicatedMemory ? ', dedicated memory, reserve ${schedRemoteReserveMb(n.memTotalMb, dedicatedMemory: true)} MB, idle room ${n.memRoomMbAt(now) ?? '-'} MB' : ''}"
        '${_memShortText(n.name, now)}'
        '${n.healthy && n.quarantine != null ? ', ${n.quarantine!.why}' : ''}'
        '${_wary[n.name] == null ? '' : ', ${_wary[n.name]!.text}'}'
        '${scripts.isEmpty ? '' : ', $scripts'}',
      );
    }
    for (final _Task t in _tasks.values) {
      out.add(
        'running ${t.id}: ${t.label} on ${schedSlotLabel(t.node, t.slot)}, '
        '${t.units.length} unit(s), ${mins(now - t.startedUs)}'
        ', ${t.memMb} MB'
        '${_jobs[t.job]?.urgent == null ? '' : _classOf(_jobs[t.job]!)}'
        '${t.duplicateOf == null ? '' : ', copy of ${t.duplicateOf}'}'
        '${t.killed ? ', stopping' : ''}'
        '${t.preparing ? ', getting ready' : ''}',
      );
    }
    final SchedWorld world = _world(now);
    final Set<String> last = _settleUrgent(world);
    final SchedWorldExtras extras = _extras();
    final List<_Job> waiting = <_Job>[
      for (final _Job j in _jobs.values)
        if (!j.ended && !j.doneSent && j.pending.isNotEmpty) j,
    ]..sort(_lineOrder(last));
    if (_urgentMatters) {
      final String grace = '${kSchedUrgentGrace.inMinutes} min';
      final String owed = <String>[
        for (final MapEntry<String, int> e in _urgent.owedUs.entries)
          '${mins(e.value)} on ${e.key}'
              '${_urgent.goesFirst(e.key) ? '' : ' (the others first)'}',
      ].join(', ');
      out.add(
        'urgent work goes first on a machine until it has kept those who '
        'wait there out for $grace, then they do until that is made up for '
        '(what runs is not stopped): owes '
        '${owed.isEmpty ? 'nothing' : owed}',
      );
    }
    final List<SchedNodeWait> Function(String job) waits = schedWaitsIn(
      world,
      extras: extras,
    );
    for (int i = 0; i < waiting.length; i++) {
      final _Job j = waiting[i];
      Duration? e;
      try {
        e = eta(world, j.key, extras: extras);
      } on Object catch (err) {
        _log('status eta ${j.key}: $err');
      }
      out.add(
        'queued #${i + 1}: ${j.label} (${j.kind.name}'
        '${_classOf(j)}'
        ', ${j.pending.length} '
        'unit(s) pending, ${j.session.purpose}${j.via == null ? '' : ', ${j.via}'}) '
        'waiting ${mins(now - j.requestedUs)} -- ${_whyWaiting(j, world, waits).$1}'
        '${e == null ? '' : ', eta ~${(e.inSeconds / 60).ceil()} min'}',
      );
    }
    out.addAll(schedAccountLines(_accounts()));
    return out;
  }
}

/// Capabilities for a status line.
String _capsText(Set<String> caps) =>
    caps.isEmpty ? 'none' : (caps.toList()..sort()).join(',');

/// What the end of a remote batch says of its node
/// ([SchedDaemon._noteNodeHealth]).
enum _NodeHealth {
  /// It came to a verdict (passed or red): the node works.
  verdict,

  /// It failed in a way that is the node's (not busy, taken, memory,
  /// killed here).
  failed,

  /// Nothing about the node.
  none,
}
