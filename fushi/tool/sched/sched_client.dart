// The client side of the scheduler: every entry (heavy.dart, dist_test.dart,
// pre_push_check.dart, flutter_test_failures.dart) talks to the resident
// daemon through this and nothing else.
//
// One connection = one session. Closing it (or this process dying) cancels
// everything the session asked for: queued requests leave the queue, local
// leases are freed, remote batches are killed. There is no other liveness
// signal: an entry whose own caller is gone (HeavyCallerWatch) just exits.
//
// Which daemon: the checkout's scope (sched_launch.dart schedScope) -- the
// machine's shared daemon when this checkout's scheduler is the released
// one, else a private daemon of this checkout. Only released code starts or
// replaces the shared daemon ([SchedScope.leads]), whatever the caller asks
// for: a client of it that is not has the released scheduler started. One
// that runs there and is not released itself (SchedEndpoint.released) is
// replaced like an older generation. A private client replaces its own
// private daemon whenever that runs other code (another source hash).
//
// Other machines take work only from the shared daemon (generation 40,
// decision infra-sched-private-daemon-fairness): a private daemon gives
// none (SchedDaemon.drivesRemotes), so a private client hands every job
// that may go elsewhere -- one with a snapshot and another machine among
// its nodes -- to the shared daemon over the delegate wire
// (sched_protocol.dart kSchedDelegateProtocol, [SchedDelegateLink]), where
// it queues in the one fair order with everyone else's work and the shared
// daemon places its batches here or elsewhere like any job's. Leases and
// jobs pinned here stay with the private daemon. No shared daemon running
// (or one that is not released, or of an older generation than
// origin/develop's): the client starts the
// released one -- origin/develop's tool/, exported, started by its own
// `sched.dart ensure` (sched_launch.dart schedEnsureReleased) -- never its
// own code. The shared daemon refusing the delegation (an older one
// without it, another delegate protocol): the job runs on this machine
// only, through the private daemon, and says why.
//
// Connect: <state>/sched/endpoint.json names the daemon's loopback port, pid,
// protocol and generation, plus a random token the connection must present.
// No daemon (or a dead one, or an older generation): the client starts one
// (sched_launch: compiles tool/sched.dart to a kernel file named by the hash
// of its sources under <state>/sched/bin/, starts it detached with
// <state>/sched as cwd, waits for the endpoint) and tells an older one to
// retire. Exactly one daemon ever admits new work (<state>/sched/daemon.lock).
//
// Where the scheduler is off (CI=true, FUSHI_HEAVY=off, nested inside a
// lease: heavy_budget heavyLeaseSkipReason), [SchedClient.connect] returns a
// client in [SchedClient.off] mode: lease() is granted at once with no slot,
// submit() hands every unit back as SchedRunLocal at once.
//
// Implementation lives in this file (with sched_protocol.dart for the wire
// format and sched_launch.dart for starting the daemon).

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;

import '../test_flow/heavy_budget.dart'
    show HeavyCompile, HeavyKind, heavyLeaseSkipReason, kHeavyLeaseEnv;
import '../test_flow/heavy_job.dart' show heavyWorktreeLockSkipReason;
import '../test_flow/heavy_offload.dart' show heavyOffloadConfig;
import 'sched_launch.dart';
import 'sched_model.dart';
import 'sched_protocol.dart';
import 'sched_work.dart';

/// A local lease request: run something on this machine (pinned here).
class SchedLeaseRequest {
  const SchedLeaseRequest({
    required this.kind,
    required this.label,
    required this.cwd,
    required this.worktreeRoot,
    required this.bookMb,
    this.bookMeasured = false,
    required this.capMb,
    this.light = false,
    required this.worktreeExclusive,
    this.runKey,
    this.waitMax,
    this.via,
    this.urgent,
    this.locksWorktree,
    this.cpuKey,
    this.cpuMilli,
    required this.compile,
  });

  final HeavyKind kind;
  final String label;
  final String cwd;
  final String? worktreeRoot;
  final int bookMb;

  /// [bookMb] is authoritative for this machine, not an estimate: what runs
  /// of it measured here (heavy_history.dart heavyMeasuredBookMb) or an
  /// explicit `heavy.dart --cap-mb` (BUG-6156). The scheduler books it as
  /// is, never re-estimates it by kind or history; past the budget it
  /// cannot run here (sched_model.dart schedBookMbOn).
  final bool bookMeasured;
  final int capMb;
  final bool light;
  final bool worktreeExclusive;

  /// heavy_budget heavyRunKey: a second submission with the same key while
  /// this one still queues supersedes it (the old one gets
  /// [SchedSuperseded], the new one keeps the old place in line).
  final String? runKey;

  /// Give up (throw [SchedHopeless]) when the daemon predicts the wait
  /// cannot end within this (counted from the request), or when it ends.
  final Duration? waitMax;

  /// history `via` of the holder (pre-push, flutter_test_failures), shown in
  /// --status.
  final String? via;

  /// Why it goes before all others (test_flow/heavy_urgent.dart
  /// heavyUrgentWhy); null: it does not.
  final String? urgent;

  /// Whether the run takes its checkout's worktree lock once it has a slot, so
  /// that it is given none while somebody else holds that; null: as
  /// [heavyWorktreeLockSkipReason] says of this process. Not with a parent that
  /// holds it (ensure_native_libs.dart -- flutter test): that one waits for
  /// this run.
  final bool? locksWorktree;

  /// What its processor use is measured and booked as; null: its kind.
  final String? cpuKey;

  /// The most it books of them, in thousandths of a core, and what it does
  /// until one of [cpuKey] was measured here (heavy_workspace_run.dart
  /// heavyCpuAsk); null: its kind's guess (sched_cpu.dart schedCpuGuess).
  final int? cpuMilli;

  /// How it compiles (heavy_compile.dart heavyCompileOf); null: not at all.
  /// To be said by everyone: a native one that leaves it out is taken for an
  /// older client's (heavy_budget.dart heavyCompileUnsaid).
  final HeavyCompile? compile;

  /// This with [waitMax].
  SchedLeaseRequest waiting(Duration? waitMax) => SchedLeaseRequest(
    kind: kind,
    label: label,
    cwd: cwd,
    worktreeRoot: worktreeRoot,
    bookMb: bookMb,
    bookMeasured: bookMeasured,
    capMb: capMb,
    light: light,
    worktreeExclusive: worktreeExclusive,
    runKey: runKey,
    waitMax: waitMax,
    via: via,
    urgent: urgent,
    locksWorktree: locksWorktree,
    cpuKey: cpuKey,
    cpuMilli: cpuMilli,
    compile: compile,
  );
}

/// Granted local capacity. Hold it while the work runs; [release] it after.
abstract class SchedLease {
  /// Slot index on this machine (light lanes: kLightSlotBase + i); null in
  /// off mode.
  int? get slot;

  /// Why there is no slot (off mode), else null.
  String? get skipReason;
  Duration get waited;

  /// Whether this scheduler holds such a request back while its checkout's
  /// worktree lock is taken: one that finds it taken all the same releases
  /// this, and asks again (SchedEntry.holdHere).
  bool get gatesWorktree;

  /// The environment children must get (FUSHI_HEAVY_LEASE so nested tools
  /// do not ask again).
  Map<String, String> get childEnvironment;

  /// Frees the capacity. [exitCode] / [peakMb] / [ran] go into the daemon's
  /// task journal; [cpu], the processor time of all it ran, is what the next
  /// one of its key books ([SchedLeaseRequest.cpuKey]). Idempotent.
  Future<void> release({
    int? exitCode,
    int? peakMb,
    Duration? ran,
    Duration? cpu,
  });
}

/// What a job runs and where it may run.
class SchedJobRequest {
  const SchedJobRequest({
    required this.kind,
    required this.label,
    required this.cwd,
    required this.worktreeRoot,
    required this.units,
    required this.work,
    required this.localBookMb,
    this.localBookMeasured = false,
    required this.localCapMb,
    this.localAllowed = true,
    this.snapshot,
    this.flutterVersion,
    this.prepareKey,
    this.nodes,
    this.light = false,
    required this.worktreeExclusive,
    this.localCopies = false,
    this.runKey,
    this.waitMax,
    this.maxRun,
    this.priority = SchedPriority.normal,
    this.urgent,
    this.locksWorktree,
    this.soFar,
  });

  final SchedJobKind kind;
  final String label;
  final String cwd;
  final String? worktreeRoot;
  final List<SchedUnit> units;
  final SchedWork work;
  final int localBookMb;

  /// As [SchedLeaseRequest.bookMeasured].
  final bool localBookMeasured;
  final int localCapMb;
  final bool localAllowed;

  /// Null: local only (the daemon never sends it elsewhere).
  final SchedSnapshot? snapshot;
  final String? flutterVersion;
  final String? prepareKey;

  /// Only these nodes (dist_test --workers); kSchedLocalNode names this
  /// machine.
  final Set<String>? nodes;
  final bool light;
  final bool worktreeExclusive;

  /// Its local batches need not run in the worktree: any that finds it taken
  /// runs in a checkout of its own (sched_local_checkouts.dart), so the
  /// scheduler need not keep them apart ([worktreeExclusive]) -- one of
  /// kSchedLocalCopiesGeneration or later is not asked to.
  final bool localCopies;
  final String? runKey;
  final Duration? waitMax;

  /// The whole job's limit (heavy --max-minutes): the daemon kills its
  /// remote batches and ends it with [SchedJobTimedOut]; the client kills
  /// its local ones.
  final Duration? maxRun;

  /// Its class (sched_model.dart SchedPriority): [SchedPriority.gate] only
  /// for the merge gate (dist_test --priority=gate from local_gate.dart);
  /// every other entry submits [SchedPriority.normal].
  final SchedPriority priority;

  /// As [SchedLeaseRequest.urgent].
  final String? urgent;

  /// As [SchedLeaseRequest.locksWorktree].
  final bool? locksWorktree;

  /// As [SchedSubmitWire.soFar] ([schedHandedOn]).
  final SchedSoFar? soFar;
}

/// Events of one job, in order.
sealed class SchedJobEvent {
  const SchedJobEvent();
}

/// Still queued; [ahead] jobs before it, [eta] when the daemon can tell.
class SchedQueued extends SchedJobEvent {
  const SchedQueued({required this.ahead, this.eta, this.why});
  final int ahead;
  final Duration? eta;

  /// What it waits for (`3 slots busy`, `memory: 36/40 GB booked` ...).
  final String? why;
}

/// Run these units here, now, on local [slot]; then call
/// [SchedJobHandle.localDone] with the same [task]. The capacity is held
/// until then.
class SchedRunLocal extends SchedJobEvent {
  const SchedRunLocal({
    required this.task,
    required this.units,
    required this.slot,
    required this.childEnvironment,
  });
  final String task;
  final List<int> units;
  final int? slot;
  final Map<String, String> childEnvironment;
}

/// Stop that local task: a copy elsewhere finished first (its result was
/// already delivered), or the job was cancelled. Still call localDone.
class SchedCancelLocal extends SchedJobEvent {
  const SchedCancelLocal(this.task);
  final String task;
}

class SchedRemoteStarted extends SchedJobEvent {
  const SchedRemoteStarted({
    required this.task,
    required this.node,
    required this.slot,
    required this.units,
  });
  final String task;
  final String node;
  final int slot;
  final List<int> units;
}

/// One stdout line of a remote batch.
class SchedRemoteLine extends SchedJobEvent {
  const SchedRemoteLine(this.task, this.line);
  final String task;
  final String line;
}

/// A daemon-side progress line about the job (pushing, preparing, a node
/// dropped and the units moved ...), for the client to print.
class SchedNote extends SchedJobEvent {
  const SchedNote(this.text);
  final String text;
}

/// A remote batch's verdict. Infrastructure failures never arrive here:
/// they come as [SchedRemoteLost], and the daemon moves those units
/// elsewhere (or hands them back with SchedRunLocal / SchedUnplaceable).
class SchedRemoteDone extends SchedJobEvent {
  const SchedRemoteDone({
    required this.task,
    required this.node,
    required this.exitCode,
    required this.ran,
    this.infra,
  });
  final String task;
  final String node;
  final int exitCode;
  final Duration ran;

  /// It was ended at its time limit: why, and its lines are all there is. Its
  /// units are the client's to settle or to ask for again.
  final String? infra;
}

/// A remote batch announced by [SchedRemoteStarted] ended without a
/// verdict ([why]: infrastructure failure, busy, killed); the daemon has
/// already moved its units on (another node, a copy, back to the queue).
class SchedRemoteLost extends SchedJobEvent {
  const SchedRemoteLost({
    required this.task,
    required this.node,
    required this.why,
  });
  final String task;
  final String node;
  final String why;
}

/// No node runs these units: none ever can (nothing with that platform /
/// capability, every candidate barred for the job or failed them), or none
/// was available for kSchedStalledFor ([stalled]); the client reports them.
class SchedUnplaceable extends SchedJobEvent {
  const SchedUnplaceable({
    required this.units,
    required this.why,
    this.noNode = false,
    this.stalled = false,
  });
  final List<int> units;
  final String why;

  /// True: no configured node has the platform / capabilities these units
  /// need at all (not: candidates exist but failed them). A Linux-pinned
  /// suite with no Linux node is then left to CI instead of counted as not
  /// run (dist_plan DistNoWorker.leftToCi).
  final bool noNode;

  /// True: some node could run these units, but none was available to
  /// (unhealthy, every slot someone else's, its worker short of memory,
  /// failed to prepare) for kSchedStalledFor in total -- they may run once
  /// a node is back (kSchedHopelessExit). False: no node ever can as things
  /// are (kSchedUnplaceableExit).
  final bool stalled;
}

/// Every unit added so far has a result (or was unplaceable). The job stays
/// open: the client either adds units with [SchedJobHandle.more] (the job
/// goes on and another SchedJobDone follows once those have results) or
/// ends it with [SchedJobHandle.cancel]. The events stream closes only when
/// the job ends (cancel, [SchedJobEnded], session closed).
class SchedJobDone extends SchedJobEvent {
  const SchedJobDone();
}

/// The job is over without results: [SchedHopeless], [SchedSuperseded],
/// [SchedJobTimedOut] are the reasons.
class SchedJobEnded extends SchedJobEvent {
  const SchedJobEnded(this.reason);
  final Exception reason;
}

class SchedHopeless implements Exception {
  const SchedHopeless(this.eta, this.waited);
  final Duration? eta;
  final Duration waited;
  @override
  String toString() => eta == null
      ? 'not admitted after ${waited.inSeconds} s'
      : 'gives up now: predicted to wait about ${(eta!.inSeconds / 60).ceil()} '
            'more min';
}

class SchedSuperseded implements Exception {
  const SchedSuperseded();
  @override
  String toString() => 'superseded by a newer run of the same command';
}

/// The job was cancelled ([SchedJobHandle.cancel]).
class SchedJobCancelled implements Exception {
  const SchedJobCancelled();
  @override
  String toString() => 'cancelled';
}

/// The daemon could not take or finish the request (its error, a retiring
/// daemon, the connection to it lost); [why] says which.
class SchedFailed implements Exception {
  const SchedFailed(
    this.why, {
    this.retiring = false,
    this.left,
    this.heard = 0,
    this.soFar,
  });
  final String why;

  /// The daemon is handing over to a newer one: connect again and resubmit.
  final bool retiring;

  /// With [retiring], of a job: the units it gives back, none of which has a
  /// result. Null: it took nothing of the request on.
  final List<int>? left;

  /// How many [SchedJobHandle.more] are in [left] and [soFar]: a later one
  /// did not get there any more.
  final int heard;

  /// For the next scheduler ([schedHandedOn]).
  final SchedSoFar? soFar;

  @override
  String toString() => 'scheduler: $why';
}

class SchedJobTimedOut implements Exception {
  const SchedJobTimedOut(this.limit);
  final Duration limit;
  @override
  String toString() => 'over the ${limit.inMinutes} min limit';
}

abstract class SchedJobHandle {
  String get id;
  Stream<SchedJobEvent> get events;

  /// A local task ended (or was cancelled: [exitCode] null). [ran]: of a test
  /// batch its tests alone, from the first of them on (sched_stats.dart
  /// schedBatchTested); the daemon takes the rest for compiling. [infra]
  /// non-null: it came to no verdict (it could not run here); the daemon
  /// then lets a copy of it, or the original it copies, go on instead of
  /// stopping that one as beaten.
  void localDone(
    String task, {
    int? exitCode,
    Duration? ran,
    int? peakMb,
    Duration? cpu,
    String? infra,
  });

  /// Gives local [task] back not begun, because its checkout's worktree lock is
  /// held by somebody: the scheduler has its units wait for that without a slot
  /// (BUG-7135), and hands them out again. [noCopies]: and every later batch
  /// of the job, which has no checkouts of its own after all
  /// ([SchedJobRequest.localCopies]). False: this scheduler knows nothing of it
  /// ([kSchedGiveBackGeneration]), and the task is still the client's.
  bool giveBack(String task, {bool noCopies = false});

  /// Takes local [task] ([SchedRunLocal]) on: from now until its [localDone]
  /// something of the client's runs there. False: it was taken back meanwhile
  /// (the job is over, or nobody took it for too long), and nothing may start.
  ///
  /// A slot handed out and never begun is nobody's: [cancel] and the end of
  /// the job give it back by themselves, whoever ignored it, and so does the
  /// scheduler after [kSchedGrantTaken].
  bool localBegan(String task);

  /// Adds units (reruns of red suites elsewhere, retries of a local batch
  /// that got no fair run): [avoid] = unit id -> the node it must not go to
  /// again. Allowed after SchedJobDone (the job goes on).
  void more(List<SchedUnit> units, {Map<int, String> avoid = const {}});

  /// Ends the job: queued units leave, remote batches are killed, local
  /// tasks get SchedCancelLocal.
  void cancel();
}

/// A question to the daemon: which other machines could run each of
/// [works] at all, as one-unit jobs of [kind] ([SchedClient.placeable]).
class SchedPlaceableRequest {
  const SchedPlaceableRequest({
    required this.kind,
    required this.works,
    required this.capMb,
    this.flutterVersion,
    this.nodes,
  });

  final SchedJobKind kind;
  final List<SchedWork> works;

  /// The kind's ceiling (SchedJobRequest.localCapMb): what an unmeasured
  /// work books on a node, held to its budget.
  final int capMb;

  /// The checkout's Flutter (SchedJobRequest.flutterVersion).
  final String? flutterVersion;

  /// `--workers`, as the job would carry it.
  final Set<String>? nodes;
}

/// One line of `--status`.
class SchedStatus {
  const SchedStatus(this.lines);
  final List<String> lines;
}

abstract class SchedClient {
  /// Connects (starting / upgrading the daemon when needed). [log] gets
  /// lines like `heavy: starting the scheduler ...`. [compiles]: what it
  /// leases for is one compile (HeavyCompile.waits), which takes its threads
  /// also inside another run's place ([kSchedCompileEnv]).
  static Future<SchedClient> connect({
    required String purpose,
    void Function(String line)? log,
    Map<String, String>? environment,
    bool compiles = false,
  }) => _connect(
    purpose: purpose,
    log: log,
    environment: environment,
    compiles: compiles,
  );

  /// A private checkout's client: leases and jobs pinned to this machine
  /// go to [own] (its private daemon), every job that may go to another
  /// machine to the machine's shared daemon through [link] (see the top of
  /// this file).
  static SchedClient privateScope({
    required SchedClient own,
    required SchedDelegateLink link,
  }) => _PrivateScopeClient(own, link);

  /// Off mode (CI / FUSHI_HEAVY=off / nested): the reason, else null.
  String? get off;

  /// The connection to the daemon ended without [close] (the daemon went
  /// away). What sched_entry.dart runJob reconnects on -- never a job's
  /// exit code alone, which may be the command's own (review of #4694: a
  /// command exiting 71 was run a second time).
  bool get lost;

  /// Since when what is asked for here is wanted. Set (SchedEntry): a scheduler
  /// that is replaced may give back what it has not begun ([handedOver]), and the
  /// next one is told, so that it keeps its place in the queue.
  set since(DateTime? at);

  /// The scheduler gave back what was asked for, or did not take it, because it
  /// is being replaced: ask the next one.
  bool get handedOver;

  /// Queues for local capacity. [onQueue] sees every SchedQueued update.
  /// Throws [SchedHopeless] / [SchedSuperseded].
  Future<SchedLease> lease(
    SchedLeaseRequest request, {
    void Function(SchedQueued update)? onQueue,
  });

  SchedJobHandle submit(SchedJobRequest request);

  Future<SchedStatus> status();

  /// For each of [request]'s works, the other machines that could run it
  /// at all (sched_policy.dart schedRemoteCandidates); of native work, the
  /// cloud machine that would start it now, answered at once. Empty sets when
  /// the scheduler is off.
  Future<List<Set<String>>> placeable(SchedPlaceableRequest request);

  /// Closes the session (cancels whatever is left).
  Future<void> close();
}

// ------------------------------------------------------------ implementation

/// The daemon at the endpoint in [environment]'s state directory, or null
/// when none answers; never starts one (`sched status` / `stop`).
Future<SchedClient?> schedConnectExisting({
  required String purpose,
  Map<String, String>? environment,
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final SchedEndpoint? ep = SchedEndpoint.read(
    schedScope(environment: env, toolDir: schedToolDir()).stateDir,
  );
  if (ep == null) return null;
  final _Hello h = await _hello(ep, purpose, null);
  return h.client;
}

/// Asks the daemon at the endpoint in [environment]'s state directory to
/// retire (`sched stop`); returns its pid, or null when none answered.
Future<int?> schedRetireExisting({Map<String, String>? environment}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final SchedScope scope = schedScope(
    environment: env,
    toolDir: schedToolDir(),
  );
  final SchedEndpoint? ep = SchedEndpoint.read(scope.stateDir);
  if (ep == null) return null;
  return await _retire(ep, scope) ? ep.pid : null;
}

Future<SchedClient> _connect({
  required String purpose,
  void Function(String line)? log,
  Map<String, String>? environment,
  bool compiles = false,
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final String? skip = heavyLeaseSkipReason(env);
  if (skip != null) {
    final SchedEndpoint? step = compiles ? schedCompileStepOf(env) : null;
    if (step == null) return _OffClient(skip);
    final _Hello h = await _hello(
      step,
      kSchedCompilePurpose,
      null,
      parent: env[kHeavyLeaseEnv],
    );
    if (h.client case final SchedClient client) return client;
    // Killed: what runs of it runs on, and its compiles are the business of
    // the one that hands out this machine's threads now. A compile takes no
    // slot, so asking there does not wait for the run it is a step of.
    log?.call(
      'sched: the scheduler this run is of is gone '
      '(${h.problem ?? h.newer ?? 'an older generation answers'}); asking the '
      'one there is now',
    );
    return _connect(
      purpose: purpose,
      log: log,
      environment: <String, String>{...env}
        ..remove(kHeavyLeaseEnv)
        ..remove(kSchedCompileEnv)
        ..remove(kSchedCompileStateEnv),
    );
  }
  final String? toolDir = schedToolDir();
  final SchedScope scope = schedScope(environment: env, toolDir: toolDir);
  if (!scope.shared) log?.call('sched: ${scope.why}');
  final String? found = toolDir == null
      ? heavyOffloadConfig(env, '.')
      : heavyOffloadConfig(env, Directory(toolDir).parent.path);
  // Absolute: the daemon's working directory is not this one.
  final String? distConfig = found == null ? null : File(found).absolute.path;
  final SchedClient own = await _connectScope(
    scope: scope,
    toolDir: toolDir,
    purpose: purpose,
    env: env,
    distConfig: distConfig,
    log: log,
  );
  if (scope.shared) return own;
  return SchedClient.privateScope(
    own: own,
    link: SchedDelegateLink(
      heavyDir: scope.heavyDir,
      toolDir: toolDir,
      environment: env,
      distConfig: distConfig,
      cloudProviders: schedCloudProviders(purpose),
      log: log,
    ),
  );
}

/// Connects to [scope]'s daemon, starting it (or a newer build of it) when
/// needed.
Future<SchedClient> _connectScope({
  required SchedScope scope,
  required String? toolDir,
  required String purpose,
  required Map<String, String> env,
  required String? distConfig,
  void Function(String line)? log,
}) async {
  final Directory state = scope.stateDir;
  if (scope.shared && !scope.leads && toolDir != null) {
    return schedConnectAsClient(
      state: state,
      scope: scope,
      toolDir: toolDir,
      purpose: purpose,
      env: env,
      distConfig: distConfig,
      log: log,
    );
  }
  // A private daemon must run this checkout's code: another build of it
  // (the branch moved on) is replaced, like an older generation. The shared
  // one must be a released one.
  final String? ownHash = scope.shared || toolDir == null
      ? null
      : schedSourceHash(toolDir);
  bool current(SchedEndpoint e) =>
      e.proto == kSchedProtocol &&
      e.generation >= kSchedGeneration &&
      (ownHash == null ? e.released || !scope.leads : e.hash == ownHash);
  Object? lastProblem;
  for (int attempt = 0; attempt < 4; attempt++) {
    final SchedEndpoint? ep = SchedEndpoint.read(state);
    if (ep != null) {
      final bool stale = ownHash == null
          ? scope.leads && !ep.released
          : ep.hash != ownHash;
      final _Hello h = stale
          ? const _Hello(older: true)
          : await _hello(ep, purpose, distConfig, own: ownHash != null);
      final SchedClient? client = h.client;
      if (client != null) return client;
      final String? newer = h.newer;
      if (newer != null) throw StateError(newer);
      if (h.older) {
        log?.call(
          'sched: the running scheduler (pid ${ep.pid}) is '
          '${!stale
              ? 'an older generation'
              : ownHash == null
              ? 'of generation ${ep.generation} and does not say that it is '
                    'released'
              : 'another build of this checkout'}'
          '; asking it to retire',
        );
        await _retire(ep, scope);
      }
      lastProblem = h.problem;
    }
    if (toolDir == null) {
      throw StateError(
        'sched: no scheduler answers in ${state.path} and tool/sched.dart '
        'was not found to start one'
        '${lastProblem == null ? '' : ' ($lastProblem)'}',
      );
    }
    log?.call('sched: starting the scheduler ...');
    try {
      await schedLaunchDaemon(
        stateDir: state,
        toolDir: toolDir,
        environment: env,
        isCurrent: current,
        log: log,
        heavyDir: scope.heavyDir,
        idleExit: scope.shared ? null : kSchedPrivateIdleExit,
        private: !scope.shared,
        released: scope.leads,
      );
    } on Object catch (e) {
      lastProblem = e;
      if (attempt == 3) rethrow;
    }
  }
  throw StateError('sched: could not connect to the scheduler: $lastProblem');
}

/// Why the shared daemon at [ep] should be checked or replaced by the released
/// code ([rel]) before a non-leading client uses it; null when [ep] already
/// says it is released and is at least [rel]'s generation.
String? _sharedUpgradeWhy(SchedEndpoint ep, SchedReleased rel) {
  if (!ep.released) {
    return 'the shared scheduler does not say that it is released';
  }
  if (ep.generation < rel.generation) {
    return 'the shared scheduler (generation ${ep.generation}) is older than '
        'the released generation ${rel.generation} ($kSchedReleasedRef)';
  }
  return null;
}

/// Connects to the shared daemon from a checkout that may not start it
/// ([SchedScope.leads]): the released code does, when none answers, when the
/// running one is older than the released generation or this client, or when
/// it does not say that it is released.
Future<SchedClient> schedConnectAsClient({
  required Directory state,
  required SchedScope scope,
  required String toolDir,
  required String purpose,
  required Map<String, String> env,
  required String? distConfig,
  void Function(String line)? log,
  SchedReleased? Function(String toolDir)? released,
  SchedEnsureReleasedFn ensureReleased = schedEnsureReleased,
}) async {
  final SchedReleased? rel = released != null
      ? released(toolDir)
      : (scope.released ?? schedReadReleased(toolDir, environment: env));
  Object? problem = 'no scheduler answers in ${state.path}';
  Object? ensureError;
  for (final bool again in <bool>[false, true]) {
    final SchedEndpoint? ep = SchedEndpoint.read(state);
    final String? upgradeWhy = !again && ep != null && rel != null
        ? _sharedUpgradeWhy(ep, rel)
        : null;
    // Before trying [ep]: if it is unreleased or behind the registered
    // released generation, let the released code retire it and start the new
    // generation first. On the second pass (after ensureReleased ran once),
    // accept whatever compatible daemon is there (e.g. a released daemon older
    // than the `released` flag, or the previous generation if the new one
    // could not start).
    if (ep != null && upgradeWhy == null && (ep.released || again)) {
      final _Hello h = await _hello(ep, purpose, distConfig);
      if (h.client case final SchedClient client) {
        if (again ||
            rel == null ||
            (h.generation ?? rel.generation) >= rel.generation) {
          return client;
        }
        await client.close();
        problem =
            'the shared scheduler (generation ${h.generation}) is older than '
            'the released generation ${rel.generation}';
      } else {
        if (h.newer case final String newer) throw StateError(newer);
        problem = h.older ? 'it is an older generation' : h.problem;
      }
    }
    if (again) break;
    log?.call(
      upgradeWhy == null
          ? 'sched: ${scope.why}; starting the released scheduler'
          : 'sched: $upgradeWhy; starting the released scheduler',
    );
    try {
      await ensureReleased(
        toolDir: toolDir,
        heavyDir: scope.heavyDir,
        environment: env,
        distConfig: distConfig,
        log: log,
      );
    } on Object catch (e) {
      ensureError = e;
      log?.call('sched: the released scheduler did not start: $e');
    }
  }
  if (ensureError != null) {
    throw StateError(
      'sched: could not connect to the scheduler: '
      'the released scheduler did not start ($ensureError); $problem',
    );
  }
  throw StateError('sched: could not connect to the scheduler: $problem');
}

/// Connects to the daemon in [stateDir] or throws [SchedFailed] with
/// the reason. Never starts a daemon or retries the connection.
Future<SchedClient> schedConnectAt(
  Directory stateDir, {
  required String purpose,
  String? distConfig,
  bool own = false,
}) async {
  final SchedEndpoint ep;
  try {
    ep = SchedEndpoint.readRequired(stateDir);
  } on PathNotFoundException {
    throw const SchedFailed('missing endpoint.json');
  } on FileSystemException catch (e) {
    throw SchedFailed('cannot read endpoint.json: ${e.osError ?? e.message}');
  } on FormatException catch (e) {
    throw SchedFailed(e.message);
  }
  final _Hello hello = await _hello(ep, purpose, distConfig, own: own);
  final SchedClient? client = hello.client;
  if (client != null) return client;
  final Object? why =
      hello.newer ??
      (hello.older ? 'older generation than $kSchedGeneration' : hello.problem);
  throw SchedFailed('scheduler pid ${ep.pid}, port ${ep.port}: $why');
}

/// The machine's shared daemon (`<heavyDir>/sched`) over a delegate
/// session, or null when none answers or it refuses; never starts one
/// (`heavy.dart --status` of a private checkout).
Future<SchedClient?> schedDelegateExisting(Directory heavyDir) async {
  final SchedEndpoint? ep = SchedEndpoint.read(
    Directory('${heavyDir.path}/sched'),
  );
  if (ep == null) return null;
  return (await _helloDelegate(
    ep,
    null,
    const <SchedCloudProvider>{},
  )).hello.client;
}

/// Whether [r] may run on another machine: it has a snapshot to send and
/// its nodes (all, when unset) name one besides this machine.
bool schedJobMayGoElsewhere(SchedJobRequest r) =>
    r.snapshot != null &&
    (r.nodes == null || r.nodes!.any((String n) => n != kSchedLocalNode));

/// [r] pinned to this machine: no snapshot, so no daemon sends it
/// elsewhere.
SchedJobRequest schedJobHereOnly(SchedJobRequest r) => SchedJobRequest(
  kind: r.kind,
  label: r.label,
  cwd: r.cwd,
  worktreeRoot: r.worktreeRoot,
  units: r.units,
  work: r.work,
  localBookMb: r.localBookMb,
  localBookMeasured: r.localBookMeasured,
  localCapMb: r.localCapMb,
  localAllowed: r.localAllowed,
  flutterVersion: r.flutterVersion,
  prepareKey: r.prepareKey,
  nodes: r.nodes,
  light: r.light,
  worktreeExclusive: r.worktreeExclusive,
  runKey: r.runKey,
  waitMax: r.waitMax,
  maxRun: r.maxRun,
  priority: r.priority,
  urgent: r.urgent,
  soFar: r.soFar,
);

/// What a request with [asked] as its locksWorktree says of itself.
bool _locksWorktree(bool? asked, bool writes, String? root) =>
    asked ??
    (writes &&
        root != null &&
        heavyWorktreeLockSkipReason(Platform.environment, root) == null);

/// [r] as the message `submit`: with [schedRequestOf] the one place that names
/// every field, for the daemon's connection and the session mailbox
/// (sched_session_queue.dart) alike. A field that is missing in either is
/// caught by sched_session_queue_test.dart. [generation]: of the daemon it goes
/// to, which gets only what it knows; null: everything.
SchedSubmitWire schedSubmitOf(
  String id,
  SchedJobRequest r, {
  int? generation,
  DateTime? since,
}) => SchedSubmitWire(
  id: id,
  kind: r.kind,
  label: r.label,
  cwd: r.cwd,
  worktreeRoot: r.worktreeRoot,
  units: generation == null ? r.units : schedUnitsKnownTo(r.units, generation),
  work: r.work,
  localBookMb: r.localBookMb,
  localBookMeasured: r.localBookMeasured,
  localCapMb: r.localCapMb,
  localAllowed: r.localAllowed,
  snapshot: generation == null || _canSendSnapshot(r, generation)
      ? r.snapshot
      : null,
  flutterVersion: r.flutterVersion,
  prepareKey: r.prepareKey,
  nodes: r.nodes,
  light: r.light,
  worktreeExclusive:
      r.worktreeExclusive &&
      !(r.localCopies &&
          generation != null &&
          generation >= kSchedLocalCopiesGeneration),
  runKey: r.runKey,
  waitMax: r.waitMax,
  maxRun: r.maxRun,
  priority: r.priority,
  urgent: r.urgent,
  locksWorktree: _locksWorktree(
    r.locksWorktree,
    r.worktreeExclusive || r.localCopies,
    r.worktreeRoot,
  ),
  since: since,
  soFar: r.soFar,
);

/// The request [w] is; the inverse of [schedSubmitOf]. [localCopies] is not on
/// the wire.
SchedJobRequest schedRequestOf(SchedSubmitWire w, {bool localCopies = false}) =>
    SchedJobRequest(
      kind: w.kind,
      label: w.label,
      cwd: w.cwd,
      worktreeRoot: w.worktreeRoot,
      units: w.units,
      work: w.work,
      localBookMb: w.localBookMb,
      localBookMeasured: w.localBookMeasured,
      localCapMb: w.localCapMb,
      localAllowed: w.localAllowed,
      snapshot: w.snapshot,
      flutterVersion: w.flutterVersion,
      prepareKey: w.prepareKey,
      nodes: w.nodes,
      light: w.light,
      worktreeExclusive: w.worktreeExclusive,
      localCopies: localCopies,
      runKey: w.runKey,
      waitMax: w.waitMax,
      maxRun: w.maxRun,
      priority: w.priority,
      urgent: w.urgent,
      locksWorktree: w.locksWorktree,
      soFar: w.soFar,
    );

/// [r] with the `submit` fields of [changes] instead of its own (null: without
/// that field). Every other field stays, also one added later.
SchedJobRequest schedRequestWith(
  SchedJobRequest r,
  Map<String, Object?> changes,
) => schedRequestOf(
  SchedSubmitWire.fromJson(<String, Object?>{
    ...schedSubmitOf('', r).toJson(),
    ...changes,
  }),
  localCopies: r.localCopies,
);

/// One [SchedJobHandle.more].
typedef SchedMore = ({List<SchedUnit> units, Map<int, String> avoid});

/// What the next scheduler is asked for when the one that had [sent] is being
/// replaced and gave it back with [end]: what is left of it, and what was asked
/// for since. [units]: every unit that was ever asked for, by id; [more]: what
/// was added to [sent], in order; [waitMax]: what is left of the wait, for a
/// job that nothing of has begun.
///
/// The one place that says so, for a job of this machine (sched_entry.dart) and
/// one of a session (sched_session_queue.dart).
SchedJobRequest schedHandedOn(
  SchedJobRequest sent,
  SchedFailed end, {
  required Map<int, SchedUnit> units,
  required Duration? waitMax,
  List<SchedMore> more = const <SchedMore>[],
}) {
  final List<int>? left = end.left;
  final SchedSoFar? had = left == null ? sent.soFar : end.soFar;
  final Set<int> ids = <int>{...left ?? sent.units.map((SchedUnit u) => u.id)};
  final Map<int, Map<String, String>> avoid = <int, Map<String, String>>{
    for (final MapEntry<int, Map<String, String>> e
        in (had?.avoid ?? const <int, Map<String, String>>{}).entries)
      e.key: <String, String>{...e.value},
  };
  for (final SchedMore m in more.skip(left == null ? 0 : end.heard)) {
    ids.addAll(m.units.map((SchedUnit u) => u.id));
    m.avoid.forEach(
      (int id, String node) => (avoid[id] ??= <String, String>{}).putIfAbsent(
        node,
        () => kSchedAvoidAsked,
      ),
    );
  }
  return schedRequestWith(sent, <String, Object?>{
    'units': <Object?>[for (final int id in ids) schedUnitToJson(units[id]!)],
    'waitMaxMs': waitMax?.inMilliseconds,
    'soFar': SchedSoFar(begun: had?.begun, avoid: avoid).toJson(),
  });
}

/// Passes the events of one job after the other on as those of one, each at the
/// moment its listener takes it: a job's own stream leaves out what is no
/// longer so by then (_DaemonJob: a `jobDone` from before a later
/// [SchedJobHandle.more]), and events that lay here in between would bring it
/// back.
class SchedEventRelay {
  /// [onCancel]: nobody listens any more.
  SchedEventRelay({required void Function() onCancel}) : _onCancel = onCancel;

  final void Function() _onCancel;

  late final StreamController<SchedJobEvent> _ctl =
      StreamController<SchedJobEvent>(
        sync: true,
        onListen: _flow,
        onResume: _flow,
        onPause: () {
          _held = true;
          _from?.pause();
        },
        onCancel: () {
          _onCancel();
          return detach();
        },
      );
  StreamSubscription<SchedJobEvent>? _from;
  bool _held = true;

  /// Its listener has the end ([SchedJobEnded]).
  bool get over => _over;
  bool _over = false;

  late final Stream<SchedJobEvent> events = _ctl.stream.map((SchedJobEvent e) {
    if (e is SchedJobEnded) _over = true;
    return e;
  });

  void _flow() {
    _held = false;
    _from?.resume();
  }

  /// From now on [from]'s events go to [onEvent], which [add]s what it passes
  /// on.
  void attach(
    Stream<SchedJobEvent> from,
    void Function(SchedJobEvent e) onEvent,
  ) {
    _from = from.listen(
      onEvent,
      onError: (Object e, StackTrace st) {
        if (!_ctl.isClosed) _ctl.addError(e, st);
      },
      onDone: () => unawaited(_close()),
    );
    if (_held) _from?.pause();
  }

  Future<void> detach() async {
    final StreamSubscription<SchedJobEvent>? sub = _from;
    _from = null;
    await sub?.cancel();
  }

  void add(SchedJobEvent e) {
    if (_ctl.isClosed) return;
    _ctl.add(e);
    if (e is SchedJobEnded) unawaited(_close());
  }

  Future<void> _close() async {
    if (!_ctl.isClosed) await _ctl.close();
  }
}

/// Why a job ended, from the fields of `jobEnded`.
Exception schedEndOf(Map<String, Object?> m) => switch (m['reason']) {
  kSchedEndHopeless => SchedHopeless(
    schedMs(m['etaMs']),
    schedMs(m['waitedMs']) ?? Duration.zero,
  ),
  kSchedEndSuperseded => const SchedSuperseded(),
  kSchedEndTimedOut => SchedJobTimedOut(schedMs(m['limitMs']) ?? Duration.zero),
  kSchedEndCancelled => const SchedJobCancelled(),
  _ => SchedFailed('${m['why'] ?? m['reason']}'),
};

/// [e] as the fields of `jobEnded`; [schedEndOf] reads them. What is none of
/// the scheduler's own is a failure.
Map<String, Object?> schedEndFields(Object e) => <String, Object?>{
  'reason': switch (e) {
    SchedHopeless() => kSchedEndHopeless,
    SchedSuperseded() => kSchedEndSuperseded,
    SchedJobTimedOut() => kSchedEndTimedOut,
    SchedJobCancelled() => kSchedEndCancelled,
    _ => kSchedEndFailed,
  },
  if (e is SchedHopeless) ...<String, Object?>{
    'etaMs': ?e.eta?.inMilliseconds,
    'waitedMs': e.waited.inMilliseconds,
  },
  if (e is SchedJobTimedOut) 'limitMs': e.limit.inMilliseconds,
  'why': e is SchedFailed ? e.why : '$e',
};

/// Starts the released scheduler as the machine's shared daemon unless a
/// current one already runs (sched_launch.dart schedEnsureReleased).
typedef SchedEnsureReleasedFn =
    Future<void> Function({
      required String toolDir,
      required Directory heavyDir,
      required Map<String, String> environment,
      required String? distConfig,
      void Function(String line)? log,
    });

/// What a delegate hello came to.
typedef SchedDelegateHello = ({
  SchedClient? client,

  /// The answering daemon's generation (null: nothing answered).
  int? generation,
  String? why,
});

/// A private checkout's way to the machine's shared daemon: one delegate
/// session (hello purpose kSchedDelegatePurpose), opened at the first job
/// that may go to another machine and kept for the client's life. Opening
/// it starts the released scheduler when no shared daemon answers, when the
/// one that does is older than the released generation (origin/develop
/// sched_generation.json), or when it does not say that it is released
/// (SchedEndpoint.released): that is the daemon a released checkout would
/// start, never this checkout's own code. A shared daemon that answers and
/// refuses (no delegation in its generation, another delegate protocol)
/// leaves [link] without a client and with the reason.
class SchedDelegateLink {
  SchedDelegateLink({
    required this.heavyDir,
    required this.toolDir,
    required this.environment,
    required this.distConfig,
    this.cloudProviders = const <SchedCloudProvider>{},
    this.log,
    SchedReleased? Function(String toolDir)? released,
    SchedEnsureReleasedFn? ensureReleased,
  }) : _released =
           released ??
           ((String dir) => schedReadReleased(dir, environment: environment)),
       _ensureReleased = ensureReleased ?? schedEnsureReleased;

  /// The machine's heavy directory: the shared daemon's state is its
  /// `sched/`.
  final Directory heavyDir;

  /// This checkout's tool/ (null: no released scheduler can be started
  /// from here).
  final String? toolDir;
  final Map<String, String> environment;
  final String? distConfig;

  /// The cloud machines this client's jobs may go to (its own purpose names
  /// them, schedCloudProviders): the shared daemon is told.
  final Set<SchedCloudProvider> cloudProviders;
  final void Function(String line)? log;
  final SchedReleased? Function(String toolDir) _released;
  final SchedEnsureReleasedFn _ensureReleased;

  Future<SchedDelegateHello>? _link;

  /// The session, opened once; its [SchedDelegateHello.why] says why there
  /// is none.
  Future<SchedDelegateHello> link() => _link ??= _open();

  /// The session when [link] has been opened and has one.
  Future<SchedClient?> get opened async =>
      _link == null ? null : (await _link!).client;

  Directory get _sharedState => Directory('${heavyDir.path}/sched');

  Future<SchedDelegateHello> _open() async {
    final String? tool = toolDir;
    final SchedReleased? rel = tool == null ? null : _released(tool);
    Object? ensureError;
    for (final bool again in <bool>[false, true]) {
      final SchedEndpoint? ep = SchedEndpoint.read(_sharedState);
      // Where the released code itself is older than the `released` flag, it
      // leaves the daemon as it is.
      final String? upgradeWhy = !again && ep != null && rel != null
          ? _sharedUpgradeWhy(ep, rel)
          : null;
      SchedDelegateHello? hello;
      if (upgradeWhy == null) {
        hello = await _hello(ep);
        final SchedClient? client = hello.client;
        if (client != null) {
          final int? answered = hello.generation;
          if (again ||
              tool == null ||
              rel == null ||
              answered == null ||
              answered >= rel.generation) {
            return hello;
          }
          await client.close();
        }
      }
      if (again) {
        if (ensureError != null) {
          return (
            client: null,
            generation: hello?.generation,
            why: 'the released scheduler did not start: $ensureError',
          );
        }
        return hello!;
      }
      final int? answered = hello?.generation;
      final bool start =
          upgradeWhy != null ||
          answered == null ||
          (rel != null && answered < rel.generation);
      if (!start) return hello!;
      if (tool == null || rel == null) {
        return (
          client: null,
          generation: answered,
          why:
              '${hello!.why}; the released scheduler cannot be started from '
              'here ($kSchedReleasedRef:$kSchedGenerationFile cannot be read)',
        );
      }
      log?.call(
        upgradeWhy != null
            ? 'sched: $upgradeWhy; starting the released scheduler '
                  '(generation ${rel.generation}, $kSchedReleasedRef)'
            : 'sched: starting the released scheduler (generation '
                  '${rel.generation}, $kSchedReleasedRef) for the jobs that '
                  'may go to other machines',
      );
      try {
        await _ensureReleased(
          toolDir: tool,
          heavyDir: heavyDir,
          environment: environment,
          distConfig: distConfig,
          log: log,
        );
      } on Object catch (e) {
        ensureError = e;
        log?.call('sched: the released scheduler did not start: $e');
      }
    }
    throw StateError('unreachable');
  }

  Future<SchedDelegateHello> _hello(SchedEndpoint? ep) async {
    if (ep == null) {
      return (client: null, generation: null, why: 'no shared scheduler runs');
    }
    // An older daemon knows fewer of them: the latest one it may not know is
    // left out until it understands. The plain purpose is known to all.
    final List<SchedCloudProvider> named = <SchedCloudProvider>[
      for (final SchedCloudProvider p in SchedCloudProvider.values)
        if (cloudProviders.contains(p)) p,
    ];
    while (named.isNotEmpty) {
      final ({SchedDelegateHello hello, bool understood}) r =
          await _helloDelegate(ep, distConfig, named.toSet());
      if (r.understood) return r.hello;
      final SchedCloudProvider unknown = named.removeLast();
      log?.call(
        'sched: the shared scheduler (generation ${r.hello.generation}) is '
        'older than delegated jobs on ${unknown.prefix}-N: these '
        'get none',
      );
    }
    return (await _helloDelegate(
      ep,
      distConfig,
      const <SchedCloudProvider>{},
    )).hello;
  }
}

/// A delegate hello to [ep] (kSchedDelegatePurpose): accepted whatever this
/// client's generation when the daemon speaks kSchedDelegateProtocol.
/// `understood` is false when the daemon answered, but not as to a delegating
/// client: one before generation 70 does not know the purpose with a cloud
/// provider ([providers]) behind it, one of 70 only with Claude.
Future<({SchedDelegateHello hello, bool understood})> _helloDelegate(
  SchedEndpoint ep,
  String? distConfig,
  Set<SchedCloudProvider> providers,
) async {
  ({SchedDelegateHello hello, bool understood}) answer(
    SchedDelegateHello hello, {
    bool understood = true,
  }) => (hello: hello, understood: understood);
  final Socket socket;
  try {
    socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      ep.port,
      timeout: const Duration(seconds: 3),
    );
  } on Object catch (e) {
    return answer((
      client: null,
      generation: null,
      why: 'the shared scheduler does not answer on port ${ep.port}: $e',
    ));
  }
  final SchedWire wire = SchedWire(socket);
  final _Router router = _Router(wire);
  wire.send(
    schedMessage('hello', <String, Object?>{
      'proto': kSchedProtocol,
      'generation': kSchedGeneration,
      'token': ep.token,
      'pid': pid,
      'purpose': schedPurposeWith(kSchedDelegatePurpose, providers),
      'distConfig': distConfig,
      'delegate': kSchedDelegateProtocol,
    }),
  );
  final Map<String, Object?>? first = await router.first.timeout(
    const Duration(seconds: 15),
    onTimeout: () => null,
  );
  final int? generation = first?['generation'] as int?;
  if (first != null &&
      first['t'] == 'welcome' &&
      first['delegate'] == kSchedDelegateProtocol) {
    final _DaemonClient client = _DaemonClient(
      wire,
      '${first['session']}',
      first['pid'] as int? ?? ep.pid,
      generation: generation ?? 0,
    );
    router.onMessage = client._onMessage;
    return answer((client: client, generation: generation, why: null));
  }
  await wire.close();
  if (first == null) {
    return answer((
      client: null,
      generation: null,
      why: 'the shared scheduler did not answer hello',
    ));
  }
  if (first['why'] == 'retiring') {
    // On its way out (it drops its endpoint): as good as none running, so
    // the released one is started (SchedDelegateLink._open).
    return answer((
      client: null,
      generation: null,
      why: 'the shared scheduler (pid ${ep.pid}) is retiring',
    ));
  }
  return answer((
    client: null,
    generation: generation,
    why:
        'the shared scheduler (pid ${ep.pid}, generation $generation) takes '
        'no delegated job from this checkout (delegate protocol '
        '$kSchedDelegateProtocol): '
        '${first['t'] == 'welcome' ? 'it does not speak the delegate protocol' : first['why']}',
  ), understood: first.containsKey('delegate'));
}

/// What a hello came to: a [client], or why not.
class _Hello {
  const _Hello({
    this.client,
    this.generation,
    this.older = false,
    this.newer,
    this.problem,
  });
  final SchedClient? client;

  /// The answering daemon's generation, when [client] is non-null.
  final int? generation;

  /// The daemon is an older generation: retire it.
  final bool older;

  /// The daemon speaks a protocol this client cannot (it is newer).
  final String? newer;
  final Object? problem;
}

/// [own]: [ep] is this checkout's own daemon, of this very code.
Future<_Hello> _hello(
  SchedEndpoint ep,
  String purpose,
  String? distConfig, {
  String? parent,
  bool own = false,
}) async {
  final Socket socket;
  try {
    socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      ep.port,
      timeout: const Duration(seconds: 3),
    );
  } on Object catch (e) {
    return _Hello(problem: 'no answer on port ${ep.port}: $e');
  }
  final SchedWire wire = SchedWire(socket);
  final _Router router = _Router(wire);
  wire.send(
    schedMessage('hello', <String, Object?>{
      'proto': kSchedProtocol,
      'generation': kSchedGeneration,
      'token': ep.token,
      'pid': pid,
      'purpose': purpose,
      'distConfig': distConfig,
    }),
  );
  final Map<String, Object?>? first;
  try {
    first = await router.first.timeout(const Duration(seconds: 15));
  } on TimeoutException {
    await wire.close();
    return const _Hello(problem: 'timed out waiting for hello');
  }
  if (first == null) {
    // Router completes with null only on EOF. A FormatException may
    // contain the entire reply, so report its type, not its source.
    final Object? cause = await wire.closed;
    final String detail = switch (cause) {
      null => '',
      SocketException(:final osError) => ': ${osError ?? 'socket error'}',
      _ => ': ${cause.runtimeType}',
    };
    return _Hello(problem: 'connection closed before hello reply$detail');
  }
  if ((first['t'] != 'welcome' && first['t'] != 'refuse') ||
      first['generation'] is! int? ||
      first['proto'] is! int? ||
      first['pid'] is! int?) {
    await wire.close();
    return const _Hello(problem: 'invalid hello reply');
  }
  if (first['t'] == 'welcome') {
    final int generation = first['generation'] as int? ?? 0;
    if (generation < kSchedGeneration) {
      await wire.close();
      return const _Hello(older: true);
    }
    final _DaemonClient client = _DaemonClient(
      wire,
      '${first['session']}',
      first['pid'] as int? ?? ep.pid,
      generation: own ? kSchedSameCode : generation,
      parent: parent,
    );
    router.onMessage = client._onMessage;
    return _Hello(client: client, generation: generation);
  }
  await wire.close();
  final int generation = first['generation'] as int? ?? 0;
  final int proto = first['proto'] as int? ?? 0;
  if (generation < kSchedGeneration) return const _Hello(older: true);
  if (proto != kSchedProtocol) {
    return _Hello(
      newer:
          'sched: the running scheduler speaks protocol $proto, generation '
          '$generation; the tools of this checkout speak $kSchedProtocol / '
          '$kSchedGeneration (rebase onto develop)',
    );
  }
  final String why = first['why'] is String
      ? first['why'] as String
      : 'unspecified';
  return _Hello(
    problem:
        'refused: ${ep.token.isEmpty ? why : why.replaceAll(ep.token, '[redacted]')}',
  );
}

/// Asks the daemon at [ep], the one of [scope], to retire; true when it said
/// it will.
///
/// It retires for its own generation or a newer one. Released code replaces
/// an unreleased shared daemon, and a checkout its private one, also where
/// that has the newer generation, and so names that one.
Future<bool> _retire(SchedEndpoint ep, SchedScope scope) async {
  final Socket socket;
  try {
    socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      ep.port,
      timeout: const Duration(seconds: 3),
    );
  } on Object {
    return false;
  }
  final SchedWire wire = SchedWire(socket);
  final _Router router = _Router(wire);
  wire.send(
    schedMessage('hello', <String, Object?>{
      'proto': kSchedProtocol,
      'generation': (scope.shared ? scope.leads && !ep.released : true)
          ? math.max(ep.generation, kSchedGeneration)
          : kSchedGeneration,
      'token': ep.token,
      'pid': pid,
      'purpose': scope.leads && ep.released
          ? kSchedRetireReleased
          : kSchedRetire,
    }),
  );
  final Map<String, Object?>? m = await router.first.timeout(
    const Duration(seconds: 15),
    onTimeout: () => null,
  );
  await wire.close();
  return m?['t'] == 'retiring';
}

/// Hands the first message to [first] and every later one to [onMessage].
class _Router {
  _Router(SchedWire wire) {
    wire.messages.listen(
      (Map<String, Object?> m) {
        if (!_first.isCompleted) {
          _first.complete(m);
        } else {
          onMessage?.call(m);
        }
      },
      onDone: () {
        if (!_first.isCompleted) _first.complete(null);
      },
    );
  }

  final Completer<Map<String, Object?>?> _first =
      Completer<Map<String, Object?>?>();
  void Function(Map<String, Object?> m)? onMessage;
  Future<Map<String, Object?>?> get first => _first.future;
}

class _PendingLease {
  _PendingLease(this.onQueue);
  final void Function(SchedQueued update)? onQueue;
  final Completer<SchedLease> done = Completer<SchedLease>();
}

class _DaemonClient implements SchedClient {
  _DaemonClient(
    this._wire,
    this.session,
    this.daemonPid, {
    required this.generation,
    this.parent,
  }) {
    unawaited(_wire.closed.then((Object? e) => _lost(e)));
  }

  final SchedWire _wire;

  /// The grant its leases are steps of ([SchedLeaseWire.parent]).
  final String? parent;
  final String session;
  final int daemonPid;

  /// The daemon's; [kSchedSameCode] for this checkout's own.
  final int generation;
  int _seq = 0;
  bool _closed = false;
  final Map<String, _PendingLease> _leases = <String, _PendingLease>{};
  final Map<String, _DaemonJob> _jobs = <String, _DaemonJob>{};
  final Map<String, Completer<SchedStatus>> _statuses =
      <String, Completer<SchedStatus>>{};
  final Map<String, Completer<List<Set<String>>>> _placeables =
      <String, Completer<List<Set<String>>>>{};

  @override
  String? get off => null;

  bool _closing = false;

  @override
  bool get lost => _closed && !_closing;

  @override
  DateTime? since;

  @override
  bool handedOver = false;

  void _send(Map<String, Object?> m) => _wire.send(m);

  @override
  Future<SchedLease> lease(
    SchedLeaseRequest request, {
    void Function(SchedQueued update)? onQueue,
  }) {
    if (_closed) {
      return Future<SchedLease>.error(const SchedFailed('client closed'));
    }
    final String id = 'l${++_seq}';
    final _PendingLease p = _PendingLease(onQueue);
    _leases[id] = p;
    _send(
      schedLeaseMessage(
        id: id,
        kind: request.kind,
        label: request.label,
        cwd: request.cwd,
        worktreeRoot: request.worktreeRoot,
        bookMb: request.bookMb,
        bookMeasured: request.bookMeasured,
        capMb: request.capMb,
        light: request.light,
        worktreeExclusive: request.worktreeExclusive,
        runKey: request.runKey,
        waitMax: request.waitMax,
        via: request.via,
        urgent: request.urgent,
        locksWorktree: _locksWorktree(
          request.locksWorktree,
          request.worktreeExclusive,
          request.worktreeRoot,
        ),
        cpuKey: request.cpuKey,
        cpuMilli: request.cpuMilli,
        compile: request.compile,
        parent: parent,
        since: since,
      ),
    );
    return p.done.future;
  }

  @override
  SchedJobHandle submit(SchedJobRequest r) {
    final String id = 'j${++_seq}';
    final _DaemonJob job = _DaemonJob(this, id);
    if (_closed) {
      job._event(const SchedJobEnded(SchedFailed('client closed')));
      return job;
    }
    _jobs[id] = job;
    _send(schedSubmitOf(id, r, generation: generation, since: since).toJson());
    return job;
  }

  @override
  Future<SchedStatus> status() {
    if (_closed) {
      return Future<SchedStatus>.error(const SchedFailed('client closed'));
    }
    final String id = 's${++_seq}';
    final Completer<SchedStatus> c = Completer<SchedStatus>();
    _statuses[id] = c;
    _send(schedMessage('status', <String, Object?>{'id': id}));
    return c.future;
  }

  @override
  Future<List<Set<String>>> placeable(SchedPlaceableRequest r) {
    if (_closed) {
      return Future<List<Set<String>>>.error(
        const SchedFailed('client closed'),
      );
    }
    final String id = 'p${++_seq}';
    final Completer<List<Set<String>>> c = Completer<List<Set<String>>>();
    _placeables[id] = c;
    _send(
      schedMessage('placeable', <String, Object?>{
        'id': id,
        'kind': r.kind.name,
        'works': <Map<String, Object?>>[
          for (final SchedWork w in r.works) w.toJson(),
        ],
        'flutterVersion': r.flutterVersion,
        'nodes': r.nodes?.toList(),
        'capMb': r.capMb,
      }),
    );
    return c.future;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closing = true;
    await _wire.close();
    _lost(null);
  }

  void _lost(Object? error) {
    if (_closed &&
        _leases.isEmpty &&
        _jobs.isEmpty &&
        _statuses.isEmpty &&
        _placeables.isEmpty) {
      return;
    }
    _closed = true;
    final SchedFailed why = SchedFailed(
      'connection to the scheduler lost${error == null ? '' : ': $error'}',
    );
    for (final _PendingLease p in _leases.values) {
      if (!p.done.isCompleted) p.done.completeError(why);
    }
    _leases.clear();
    for (final _DaemonJob j in _jobs.values.toList()) {
      j._event(SchedJobEnded(why));
    }
    _jobs.clear();
    for (final Completer<SchedStatus> c in _statuses.values) {
      if (!c.isCompleted) c.completeError(why);
    }
    _statuses.clear();
    for (final Completer<List<Set<String>>> c in _placeables.values) {
      if (!c.isCompleted) c.completeError(why);
    }
    _placeables.clear();
  }

  void _onMessage(Map<String, Object?> m) {
    final String id = '${m['id']}';
    final String type = '${m['t']}';
    if (type == 'statusReply') {
      _statuses
          .remove(id)
          ?.complete(
            SchedStatus(
              (m['lines'] as List<Object?>? ?? const <Object?>[])
                  .cast<String>(),
            ),
          );
      return;
    }
    if (type == 'placeableReply') {
      _placeables.remove(id)?.complete(<Set<String>>[
        for (final Object? n in m['nodes'] as List<Object?>? ?? <Object?>[])
          (n! as List<Object?>).cast<String>().toSet(),
      ]);
      return;
    }
    if (type == 'retiring') return;
    final _PendingLease? lease = _leases[id];
    if (lease != null) {
      _onLeaseMessage(id, lease, type, m);
      return;
    }
    final _DaemonJob? job = _jobs[id];
    if (job != null) job._onMessage(type, m);
  }

  void _onLeaseMessage(
    String id,
    _PendingLease p,
    String type,
    Map<String, Object?> m,
  ) {
    switch (type) {
      case 'queued':
        p.onQueue?.call(
          SchedQueued(
            ahead: m['ahead'] as int? ?? 0,
            eta: schedMs(m['etaMs']),
            why: m['why'] as String?,
          ),
        );
      case 'granted':
        _leases.remove(id);
        final String? path = m['hold'] as String?;
        final SchedGrantHold? hold = SchedGrantHold.take(path);
        if (hold == null && SchedGrantHold.takenBack(path)) {
          p.done.completeError(
            const SchedFailed('the scheduler took the slot back'),
          );
          return;
        }
        p.done.complete(
          _DaemonLease(
            this,
            id,
            m['slot'] as int?,
            schedMs(m['waitedMs']) ?? Duration.zero,
            schedStringMap(m['env']),
            hold,
          ),
        );
      case 'hopeless':
        _leases.remove(id);
        p.done.completeError(
          SchedHopeless(
            schedMs(m['etaMs']),
            schedMs(m['waitedMs']) ?? Duration.zero,
          ),
        );
      case 'superseded':
        _leases.remove(id);
        p.done.completeError(const SchedSuperseded());
      case 'failed':
        _leases.remove(id);
        if (m['retiring'] == true) handedOver = true;
        p.done.completeError(
          SchedFailed('${m['why']}', retiring: m['retiring'] == true),
        );
    }
  }
}

class _DaemonLease implements SchedLease {
  _DaemonLease(
    this._client,
    this._id,
    this.slot,
    this.waited,
    this._env,
    this._hold,
  );

  final _DaemonClient _client;
  final String _id;
  final Map<String, String> _env;

  /// This process holds the grant while the work runs, so a daemon that
  /// dies meanwhile leaves it visible to the next one.
  final SchedGrantHold? _hold;
  bool _released = false;

  @override
  final int? slot;
  @override
  String? get skipReason => null;
  @override
  final Duration waited;
  @override
  bool get gatesWorktree => _client.generation >= kSchedGiveBackGeneration;
  @override
  Map<String, String> get childEnvironment => Map<String, String>.of(_env);

  @override
  Future<void> release({
    int? exitCode,
    int? peakMb,
    Duration? ran,
    Duration? cpu,
  }) async {
    if (_released) return;
    _released = true;
    _hold?.release();
    _client._send(
      schedMessage('release', <String, Object?>{
        'id': _id,
        'exitCode': exitCode,
        'peakMb': peakMb,
        'ranMs': ran?.inMilliseconds,
        'cpuMs': cpu?.inMilliseconds,
      }),
    );
  }
}

class _DaemonJob implements SchedJobHandle {
  _DaemonJob(this._client, this.id) {
    events = _ctl.stream.transform(
      StreamTransformer<SchedJobEvent, SchedJobEvent>.fromHandlers(
        handleData: (SchedJobEvent e, EventSink<SchedJobEvent> sink) {
          if (e is SchedJobDone) {
            // A jobDone the daemon sent before it saw a later more() is
            // stale: the daemon reopened the job and will send another.
            final int seq = _doneSeqs.removeFirst();
            if (seq < _moreSent) return;
          }
          if (e is SchedRunLocal && !_granted.containsKey(e.task)) return;
          sink.add(e);
          // SchedJobDone leaves the job open (more() / cancel() follow);
          // only an end closes the stream.
          if (e is SchedJobEnded) {
            _finished = true;
            sink.close();
            cancel();
            _client._jobs.remove(id);
            unawaited(_ctl.close());
          }
        },
      ),
    );
  }

  final _DaemonClient _client;
  @override
  final String id;
  // What nobody listens to any more, nobody runs.
  late final StreamController<SchedJobEvent> _ctl =
      StreamController<SchedJobEvent>(onCancel: cancel);
  final Queue<int> _doneSeqs = Queue<int>();
  int _moreSent = 0;
  bool _finished = false;

  /// The grant files of the local tasks handed to this job and not begun.
  final Map<String, String?> _granted = <String, String?>{};

  /// The local tasks that were begun, each with its grant, until their
  /// [localDone] (SchedGrantHold).
  final Map<String, SchedGrantHold?> _begun = <String, SchedGrantHold?>{};
  bool _cancelled = false;
  bool _endedAdded = false;

  @override
  late final Stream<SchedJobEvent> events;

  void _event(SchedJobEvent e) {
    if (_ctl.isClosed || _endedAdded) return;
    if (e is SchedJobEnded) _endedAdded = true;
    _ctl.add(e);
  }

  void _onMessage(String type, Map<String, Object?> m) {
    final String task = '${m['task']}';
    switch (type) {
      case 'queued':
        _event(
          SchedQueued(
            ahead: m['ahead'] as int? ?? 0,
            eta: schedMs(m['etaMs']),
            why: m['why'] as String?,
          ),
        );
      case 'runLocal':
        // [cancel] gave it back already: the scheduler had not read that yet.
        if (_cancelled) return;
        _granted[task] = m['hold'] as String?;
        _event(
          SchedRunLocal(
            task: task,
            units: schedIntList(m['units']),
            slot: m['slot'] as int?,
            childEnvironment: schedStringMap(m['env']),
          ),
        );
      case 'cancelLocal':
        _event(SchedCancelLocal(task));
      case 'remoteStarted':
        _event(
          SchedRemoteStarted(
            task: task,
            node: '${m['node']}',
            slot: m['slot'] as int? ?? 0,
            units: schedIntList(m['units']),
          ),
        );
      case 'remoteLine':
        _event(SchedRemoteLine(task, '${m['line']}'));
      case 'note':
        _event(SchedNote('${m['text']}'));
      case 'remoteDone':
        _event(
          SchedRemoteDone(
            task: task,
            node: '${m['node']}',
            exitCode: m['exitCode'] as int? ?? -1,
            ran: schedMs(m['ranMs']) ?? Duration.zero,
            infra: m['infra'] as String?,
          ),
        );
      case 'remoteLost':
        _event(
          SchedRemoteLost(task: task, node: '${m['node']}', why: '${m['why']}'),
        );
      case 'unplaceable':
        _event(
          SchedUnplaceable(
            units: schedIntList(m['units']),
            why: '${m['why']}',
            noNode: m['noNode'] == true,
            stalled: m['stalled'] == true,
          ),
        );
      case 'jobDone':
        _doneSeqs.add(m['seq'] as int? ?? 0);
        _event(const SchedJobDone());
      case 'jobEnded':
        _event(SchedJobEnded(schedEndOf(m)));
      case 'failed':
        if (m['retiring'] == true) _client.handedOver = true;
        _event(
          SchedJobEnded(
            SchedFailed(
              '${m['why']}',
              retiring: m['retiring'] == true,
              left: m['left'] == null ? null : schedIntList(m['left']),
              heard: m['seq'] as int? ?? 0,
              soFar: SchedSoFar.of(m['soFar']),
            ),
          ),
        );
    }
  }

  @override
  bool localBegan(String task) {
    if (_begun.containsKey(task)) return true;
    if (!_granted.containsKey(task)) return false;
    final String? path = _granted.remove(task);
    final SchedGrantHold? hold = SchedGrantHold.take(path);
    if (hold == null && SchedGrantHold.takenBack(path)) return false;
    _begun[task] = hold;
    return true;
  }

  @override
  void localDone(
    String task, {
    int? exitCode,
    Duration? ran,
    int? peakMb,
    Duration? cpu,
    String? infra,
  }) {
    _granted.remove(task);
    _begun.remove(task)?.release();
    _client._send(
      schedMessage('localDone', <String, Object?>{
        'id': id,
        'task': task,
        'exitCode': exitCode,
        'ranMs': ran?.inMilliseconds,
        'peakMb': peakMb,
        'cpuMs': cpu?.inMilliseconds,
        'infra': infra,
      }),
    );
  }

  @override
  bool giveBack(String task, {bool noCopies = false}) {
    if (_client.generation < kSchedGiveBackGeneration) return false;
    _granted.remove(task);
    _begun.remove(task)?.release();
    _client._send(
      schedMessage('giveBack', <String, Object?>{
        'id': id,
        'task': task,
        'noCopies': noCopies,
      }),
    );
    return true;
  }

  @override
  void more(List<SchedUnit> units, {Map<int, String> avoid = const {}}) {
    if (_finished) throw StateError('job $id is over; more() comes too late');
    _moreSent++;
    _client._send(
      schedMessage('more', <String, Object?>{
        'id': id,
        'seq': _moreSent,
        'units': <Map<String, Object?>>[
          for (final SchedUnit u in schedUnitsKnownTo(
            units,
            _client.generation,
          ))
            schedUnitToJson(u),
        ],
        'avoid': <String, String>{
          for (final MapEntry<int, String> e in avoid.entries)
            '${e.key}': e.value,
        },
      }),
    );
  }

  /// Says which local tasks were begun and go on until their [localDone]: any
  /// other one, also one still on its way here, is over with this.
  @override
  void cancel() {
    if (_cancelled || (_finished && _granted.isEmpty)) return;
    _cancelled = true;
    _granted.clear();
    _client._send(
      schedMessage('cancel', <String, Object?>{
        'id': id,
        'begun': _begun.keys.toList(),
      }),
    );
  }
}

/// A shared daemon may speak the delegate protocol yet predate a work
/// kind or a guest operation. Check its actual handshake before sending
/// anything, including a placement query. No snapshots on a mismatch.
bool schedDelegateKnows(int? generation, SchedJobKind kind, SchedWork work) =>
    switch (kind) {
      SchedJobKind.native => (generation ?? 0) >= 70 && work is SchedNativeWork,
      SchedJobKind.guest =>
        work is SchedGuestWork && work.knownTo(generation ?? 0),
      _ => work is! SchedGuestWork,
    };

/// A guest snapshot must never be mistaken for a normal checkout. Check on
/// the last hop too, including a reconnected client using a different daemon.
bool _canSendSnapshot(SchedJobRequest r, int? generation) =>
    r.snapshot != null &&
    r.snapshot!.guest == (r.kind == SchedJobKind.guest) &&
    schedDelegateKnows(generation, r.kind, r.work);

/// A private checkout's client ([SchedClient.privateScope]).
class _PrivateScopeClient implements SchedClient {
  _PrivateScopeClient(this._own, this._link);

  final SchedClient _own;
  final SchedDelegateLink _link;
  SchedClient? _shared;
  int _seq = 0;

  @override
  String? get off => _own.off;

  /// Either session lost: the entry connects again (both anew).
  @override
  bool get lost => _own.lost || (_shared?.lost ?? false);

  DateTime? _since;

  @override
  set since(DateTime? at) => _own.since = _since = at;

  @override
  bool get handedOver => _own.handedOver || (_shared?.handedOver ?? false);

  @override
  Future<SchedLease> lease(
    SchedLeaseRequest request, {
    void Function(SchedQueued update)? onQueue,
  }) => _own.lease(request, onQueue: onQueue);

  @override
  SchedJobHandle submit(SchedJobRequest r) {
    if (!schedJobMayGoElsewhere(r)) return _own.submit(r);
    return _DeferredJob(
      'd${++_seq}',
      _link.link().then((SchedDelegateHello h) {
        final SchedClient? shared = h.client;
        if (shared != null) {
          _shared = shared..since = _since;
          if (_canSendSnapshot(r, h.generation)) {
            return (handle: shared.submit(r), note: null);
          }
        }
        final String why =
            h.why ??
            'shared generation ${h.generation} cannot run ${r.kind.name} for this checkout';
        return (
          handle: _own.submit(schedJobHereOnly(r)),
          note:
              'other machines are not used: $why; this job runs on this '
              'machine only (a private scheduler gives other machines no '
              'work)',
        );
      }),
    );
  }

  @override
  Future<SchedStatus> status() async {
    final SchedStatus own = await _own.status();
    final SchedClient? shared = await _link.opened;
    if (shared == null) return own;
    return SchedStatus(<String>[
      ...own.lines,
      'the shared scheduler (jobs this checkout handed to it):',
      ...(await shared.status()).lines,
    ]);
  }

  @override
  Future<List<Set<String>>> placeable(SchedPlaceableRequest r) async {
    final SchedDelegateHello h = await _link.link();
    final SchedClient? shared = h.client;
    if (shared == null ||
        r.works.any(
          (SchedWork w) => !schedDelegateKnows(h.generation, r.kind, w),
        )) {
      return <Set<String>>[for (final SchedWork _ in r.works) <String>{}];
    }
    _shared = shared;
    return shared.placeable(r);
  }

  @override
  Future<void> close() async {
    await _own.close();
    final SchedClient? shared = await _link.opened;
    await shared?.close();
  }
}

/// A job whose handle comes once its daemon is known ([_PrivateScopeClient]
/// opens the delegate session first): events are forwarded as they come,
/// calls are passed on in the order they were made.
class _DeferredJob implements SchedJobHandle {
  _DeferredJob(this.id, Future<({SchedJobHandle handle, String? note})> inner) {
    _inner = inner.then(
      (({SchedJobHandle handle, String? note}) x) {
        final String? note = x.note;
        if (note != null) _relay.add(SchedNote(note));
        _relay.attach(x.handle.events, _relay.add);
        return _handle = x.handle;
      },
      onError: (Object e, StackTrace st) {
        _relay.add(SchedJobEnded(SchedFailed('$e')));
        return Future<SchedJobHandle>.error(e, st);
      },
    );
    // Its error is the job's end above; calls made after it go nowhere.
    unawaited(_inner.then((_) {}, onError: (Object _) {}));
  }

  @override
  final String id;
  late final SchedEventRelay _relay = SchedEventRelay(onCancel: cancel);
  late final Future<SchedJobHandle> _inner;
  SchedJobHandle? _handle;

  @override
  Stream<SchedJobEvent> get events => _relay.events;

  void _then(void Function(SchedJobHandle h) call) => unawaited(
    _inner.then((SchedJobHandle h) {
      try {
        call(h);
      } on StateError {
        // The job ended on its way here (more() after its end): as late
        // as a call made after it.
      }
    }, onError: (Object _) {}),
  );

  // What it is asked of came through the handle.
  @override
  bool localBegan(String task) => _handle?.localBegan(task) ?? false;

  @override
  bool giveBack(String task, {bool noCopies = false}) =>
      _handle?.giveBack(task, noCopies: noCopies) ?? false;

  @override
  void localDone(
    String task, {
    int? exitCode,
    Duration? ran,
    int? peakMb,
    Duration? cpu,
    String? infra,
  }) => _then(
    (SchedJobHandle h) => h.localDone(
      task,
      exitCode: exitCode,
      ran: ran,
      peakMb: peakMb,
      cpu: cpu,
      infra: infra,
    ),
  );

  @override
  void more(List<SchedUnit> units, {Map<int, String> avoid = const {}}) {
    if (_relay.over) throw StateError('job $id is over; more() comes too late');
    _then((SchedJobHandle h) => h.more(units, avoid: avoid));
  }

  @override
  void cancel() {
    if (_relay.over) return;
    _then((SchedJobHandle h) => h.cancel());
  }
}

/// The client where the scheduler is off: everything runs here at once.
class _OffClient implements SchedClient {
  _OffClient(this.off);

  @override
  final String off;

  @override
  bool get lost => false;

  @override
  set since(DateTime? at) {}

  @override
  bool get handedOver => false;

  @override
  Future<SchedLease> lease(
    SchedLeaseRequest request, {
    void Function(SchedQueued update)? onQueue,
  }) async => _OffLease(off);

  @override
  SchedJobHandle submit(SchedJobRequest request) => _OffJob(request);

  @override
  Future<SchedStatus> status() async =>
      SchedStatus(<String>['scheduler off: $off']);

  @override
  Future<List<Set<String>>> placeable(SchedPlaceableRequest r) async =>
      <Set<String>>[for (final SchedWork _ in r.works) <String>{}];

  @override
  Future<void> close() async {}
}

class _OffLease implements SchedLease {
  _OffLease(this.skipReason);
  @override
  int? get slot => null;
  @override
  final String skipReason;
  @override
  Duration get waited => Duration.zero;
  @override
  bool get gatesWorktree => false;
  @override
  Map<String, String> get childEnvironment => const <String, String>{};
  @override
  Future<void> release({
    int? exitCode,
    int? peakMb,
    Duration? ran,
    Duration? cpu,
  }) async {}
}

class _OffJob implements SchedJobHandle {
  _OffJob(SchedJobRequest r) : id = 'off' {
    _run(<int>[for (final SchedUnit u in r.units) u.id]);
  }

  @override
  final String id;
  final StreamController<SchedJobEvent> _ctl =
      StreamController<SchedJobEvent>();
  final Set<String> _live = <String>{};
  int _seq = 0;
  bool _over = false;

  @override
  Stream<SchedJobEvent> get events => _ctl.stream;

  void _run(List<int> units) {
    if (units.isEmpty) return;
    final String task = 'off-${++_seq}';
    _live.add(task);
    _ctl.add(
      SchedRunLocal(
        task: task,
        units: units,
        slot: null,
        childEnvironment: const <String, String>{},
      ),
    );
  }

  void _finish(SchedJobEvent last) {
    if (_over) return;
    _over = true;
    _ctl.add(last);
    unawaited(_ctl.close());
  }

  @override
  bool localBegan(String task) => _live.contains(task);

  @override
  bool giveBack(String task, {bool noCopies = false}) => false;

  @override
  void localDone(
    String task, {
    int? exitCode,
    Duration? ran,
    int? peakMb,
    Duration? cpu,
    String? infra,
  }) {
    if (!_live.remove(task) || _over) return;
    // Done leaves the job open: more() may follow, cancel() ends it.
    if (_live.isEmpty) _ctl.add(const SchedJobDone());
  }

  @override
  void more(List<SchedUnit> units, {Map<int, String> avoid = const {}}) {
    if (_over) throw StateError('job $id is over; more() comes too late');
    _run(<int>[for (final SchedUnit u in units) u.id]);
  }

  @override
  void cancel() {
    if (_over) return;
    for (final String t in _live) {
      _ctl.add(SchedCancelLocal(t));
    }
    _finish(const SchedJobEnded(SchedJobCancelled()));
  }
}
