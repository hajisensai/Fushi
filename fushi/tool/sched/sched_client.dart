// The client side of the scheduler: every entry (heavy.dart, dist_test.dart,
// pre_push_check.dart, flutter_test_failures.dart) talks to the resident
// daemon through this and nothing else.
//
// One connection = one session. Closing it (or this process dying) cancels
// everything the session asked for: queued requests leave the queue, local
// leases are freed, remote batches are killed. There is no other liveness
// signal: an entry whose own caller is gone (HeavyCallerWatch) just exits.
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

import '../test_flow/heavy_budget.dart' show HeavyKind;
import 'sched_model.dart';
import 'sched_work.dart';

/// A local lease request: run something on this machine (pinned here).
class SchedLeaseRequest {
  const SchedLeaseRequest({
    required this.kind,
    required this.label,
    required this.cwd,
    required this.worktreeRoot,
    required this.bookMb,
    required this.capMb,
    this.light = false,
    this.worktreeExclusive = false,
    this.runKey,
    this.waitMax,
    this.via,
  });

  final HeavyKind kind;
  final String label;
  final String cwd;
  final String? worktreeRoot;
  final int bookMb;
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
}

/// Granted local capacity. Hold it while the work runs; [release] it after.
abstract class SchedLease {
  /// Slot index on this machine (light lanes: kLightSlotBase + i); null in
  /// off mode.
  int? get slot;

  /// Why there is no slot (off mode), else null.
  String? get skipReason;
  Duration get waited;

  /// The environment children must get (FUSHI_HEAVY_LEASE so nested tools
  /// do not ask again).
  Map<String, String> get childEnvironment;

  /// Frees the capacity. [exitCode] / [peakMb] / [ran] go into the daemon's
  /// task journal. Idempotent.
  Future<void> release({int? exitCode, int? peakMb, Duration? ran});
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
    required this.localCapMb,
    this.localAllowed = true,
    this.snapshot,
    this.flutterVersion,
    this.prepareKey,
    this.nodes,
    this.light = false,
    this.worktreeExclusive = false,
    this.runKey,
    this.waitMax,
    this.maxRun,
  });

  final SchedJobKind kind;
  final String label;
  final String cwd;
  final String? worktreeRoot;
  final List<SchedUnit> units;
  final SchedWork work;
  final int localBookMb;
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
  final String? runKey;
  final Duration? waitMax;

  /// The whole job's limit (heavy --max-minutes): the daemon kills its
  /// remote batches and ends it with [SchedJobTimedOut]; the client kills
  /// its local ones.
  final Duration? maxRun;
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
/// the daemon moves those units elsewhere (or hands them back with
/// SchedRunLocal / SchedUnplaceable).
class SchedRemoteDone extends SchedJobEvent {
  const SchedRemoteDone({
    required this.task,
    required this.node,
    required this.exitCode,
    required this.ran,
  });
  final String task;
  final String node;
  final int exitCode;
  final Duration ran;
}

/// No node can run these units (nothing with that platform / capability,
/// or every candidate failed them); the client reports them.
class SchedUnplaceable extends SchedJobEvent {
  const SchedUnplaceable({required this.units, required this.why});
  final List<int> units;
  final String why;
}

/// Every unit has a result (or was unplaceable); no more events.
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

class SchedJobTimedOut implements Exception {
  const SchedJobTimedOut(this.limit);
  final Duration limit;
  @override
  String toString() => 'over the ${limit.inMinutes} min limit';
}

abstract class SchedJobHandle {
  String get id;
  Stream<SchedJobEvent> get events;

  /// A local task ended (or was cancelled: [exitCode] null).
  void localDone(String task, {int? exitCode, Duration? ran, int? peakMb});

  /// Adds units (reruns of red suites elsewhere): [avoid] = unit id -> the
  /// node it must not go to again.
  void more(List<SchedUnit> units, {Map<int, String> avoid = const {}});

  /// Ends the job: queued units leave, remote batches are killed, local
  /// tasks get SchedCancelLocal.
  void cancel();
}

/// One line of `--status`.
class SchedStatus {
  const SchedStatus(this.lines);
  final List<String> lines;
}

abstract class SchedClient {
  /// Connects (starting / upgrading the daemon when needed). [log] gets
  /// lines like `heavy: starting the scheduler ...`.
  static Future<SchedClient> connect({
    required String purpose,
    void Function(String line)? log,
    Map<String, String>? environment,
  }) => throw UnimplementedError('sched_client: connect');

  /// Off mode (CI / FUSHI_HEAVY=off / nested): the reason, else null.
  String? get off;

  /// Queues for local capacity. [onQueue] sees every SchedQueued update.
  /// Throws [SchedHopeless] / [SchedSuperseded].
  Future<SchedLease> lease(
    SchedLeaseRequest request, {
    void Function(SchedQueued update)? onQueue,
  });

  SchedJobHandle submit(SchedJobRequest request);

  Future<SchedStatus> status();

  /// Closes the session (cancels whatever is left).
  Future<void> close();
}
