// What every entry (tool/heavy.dart, tool/dist_test.dart,
// tool/pre_push_check.dart, tool/flutter_test_failures.dart) does with its
// scheduler connection, in one place:
//
//   * connect (SchedClient.connect: off mode under CI / FUSHI_HEAVY=off /
//     a parent's grant, where nothing is contacted or started);
//   * when the daemon goes away mid-request (connection lost, a retiring
//     daemon handing over, SchedFailed): connect again and ask once more --
//     a lease or a job is idempotent -- and only when that fails too give up
//     with [SchedUnavailable] (the entries exit kSchedUnavailableExit). Work
//     never silently runs here instead;
//   * a queued lease ends when the entry's caller is gone (HeavyCallerWatch):
//     the connection closes, which takes the request out of the queue.
//
// Design: docs/specs/2026-11-30-compute-scheduler-redesign.md.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import '../test_flow/heavy_job.dart'
    show
        HeavyCallerGone,
        HeavyWorktreeLock,
        heavyRemainingWait,
        holdHeavyWorktreeForRun,
        kHeavyCallerCheckEvery;
import '../test_flow/heavy_budget.dart' show heavyLeaseSkipReason;
import '../test_flow/step_processes.dart' show stepProcessesUnavailable;
import 'sched_client.dart';
import 'sched_dist_job.dart' show kSchedUnavailableExit;
import 'sched_launch.dart' show SchedScope, schedScope, schedToolDir;
import 'sched_model.dart' show SchedUnit, schedPurpose;
import 'sched_protocol.dart' show schedUnitToJson;
import 'sched_session_queue.dart' show endSessionJobs, sessionJobLines;
import 'sched_remote.dart' show schedNoStepsLine;

/// The scheduler could not be reached, or went away twice for one request.
class SchedUnavailable implements Exception {
  const SchedUnavailable(this.why);
  final String why;
  @override
  String toString() => 'scheduler unavailable: $why';
}

/// One entry's session with the scheduler; [client] changes when it
/// reconnects.
class SchedEntry {
  SchedEntry._(this.purpose, this._client, this._log, this._connect) {
    _client.since = _since;
  }

  /// Connects for [purpose]. Throws [SchedUnavailable].
  static Future<SchedEntry> open(
    String purpose, {
    void Function(String line)? log,
    Map<String, String>? environment,
    bool compiles = false,
    Future<SchedClient> Function()? connect,
  }) async {
    final void Function(String) say = log ?? (String _) {};
    final Future<SchedClient> Function() dial =
        connect ??
        () => SchedClient.connect(
          purpose: schedPurpose(purpose, environment ?? Platform.environment),
          log: say,
          environment: environment,
          compiles: compiles,
        );
    return SchedEntry._(purpose, await _dial(dial), say, dial);
  }

  final String purpose;
  final void Function(String line) _log;
  final Future<SchedClient> Function() _connect;
  SchedClient _client;

  /// When it was begun: what it asks a later scheduler for is as old.
  final DateTime _since = DateTime.now();

  SchedClient get client => _client;

  /// Off mode's reason (CI, FUSHI_HEAVY=off, a parent's grant), else null.
  String? get off => _client.off;

  static Future<SchedClient> _dial(Future<SchedClient> Function() dial) async {
    try {
      return await dial();
    } on Object catch (e) {
      throw SchedUnavailable('$e');
    }
  }

  /// Drops the current connection and makes a new one.
  Future<void> reconnect(String why) async {
    _log('sched: $why; connecting again and resubmitting');
    try {
      await _client.close();
    } on Object {
      // Already gone.
    }
    _client = await _dial(_connect)
      ..since = _since;
  }

  /// Runs a job through [body] (runSchedTestJob / runSchedSingleJob). A
  /// job the daemon's going away ended (the connection was [SchedClient.lost]
  /// and the job came back kSchedUnavailableExit) is answered by one
  /// reconnect and one more run; the second such result stands. One that a
  /// scheduler gave back for being replaced ([SchedClient.handedOver]) is no
  /// such failure, however often that happens. A 71 with the connection intact
  /// is otherwise the command's own code and stands.
  Future<int> runJob(Future<int> Function(SchedClient client) body) async {
    bool lost = false;
    while (true) {
      final SchedClient client = _client.off != null
          ? _client
          : _HandoverClient(this);
      final int code = await body(client);
      if (code != kSchedUnavailableExit) return code;
      final bool given = _client.handedOver;
      if (!given && (lost || !_client.lost)) return code;
      if (!given) lost = true;
      try {
        await reconnect(
          given
              ? 'the scheduler is handing over'
              : 'the scheduler went away during the job',
        );
      } on SchedUnavailable catch (e) {
        _log('sched: $e');
        return kSchedUnavailableExit;
      }
    }
  }

  /// Queues [request] for local capacity. A [SchedFailed] (connection lost)
  /// reconnects and asks once more, with what is left of
  /// [SchedLeaseRequest.waitMax]; a second one is [SchedUnavailable]. A daemon
  /// that is being replaced does not count, as in [runJob]. While
  /// queued, [callerGone] is asked every [every]: once it says so the
  /// connection closes (the daemon drops the request) and [HeavyCallerGone]
  /// is thrown. Also throws [SchedHopeless], [SchedSuperseded].
  Future<SchedLease> lease(
    SchedLeaseRequest request, {
    void Function(SchedQueued update)? onQueue,
    bool Function()? callerGone,
    Duration every = kHeavyCallerCheckEvery,
  }) async {
    final Stopwatch waited = Stopwatch()..start();
    bool lost = false;
    for (int attempt = 0; ; attempt++) {
      final Duration? limit = request.waitMax;
      final SchedLeaseRequest r = attempt == 0 || limit == null
          ? request
          : request.waiting(
              waited.elapsed >= limit ? Duration.zero : limit - waited.elapsed,
            );
      try {
        return await _leaseWatched(r, onQueue, callerGone, every);
      } on SchedFailed catch (e) {
        if (!e.retiring) {
          if (lost) throw SchedUnavailable(e.why);
          lost = true;
        }
        await reconnect(e.retiring ? 'the scheduler is handing over' : e.why);
      }
    }
  }

  Future<SchedLease> _leaseWatched(
    SchedLeaseRequest r,
    void Function(SchedQueued update)? onQueue,
    bool Function()? callerGone,
    Duration every,
  ) async {
    final Future<SchedLease> asked = _client.lease(r, onQueue: onQueue);
    if (callerGone == null || _client.off != null) return asked;
    final Completer<SchedLease> out = Completer<SchedLease>();
    final Timer watch = Timer.periodic(every, (Timer t) {
      if (out.isCompleted || !callerGone()) return;
      t.cancel();
      out.completeError(const HeavyCallerGone());
      // Closing the session takes the queued request with it.
      unawaited(_client.close());
    });
    asked.then(
      (SchedLease l) {
        if (out.isCompleted) {
          unawaited(l.release());
        } else {
          out.complete(l);
        }
      },
      onError: (Object e, StackTrace st) {
        if (!out.isCompleted) out.completeError(e, st);
      },
    );
    try {
      return await out.future;
    } finally {
      watch.cancel();
    }
  }

  /// [lease], then -- for a [SchedLeaseRequest.worktreeExclusive] request of
  /// a checkout, unless CI / FUSHI_HEAVY=off / a parent holds it -- this
  /// checkout's worktree file lock for as long as the work runs (the
  /// scheduler keeps its own tasks of one worktree apart; the lock keeps out
  /// the native library swap of tools it does not schedule,
  /// ensure_native_libs.dart). What pre_push_check and flutter_test_failures
  /// hold around a run here. Throws what [lease] throws, and
  /// [HeavyWaitTimeout] when the lock is not had within what is left of
  /// [SchedLeaseRequest.waitMax].
  Future<SchedHeld> holdHere(
    SchedLeaseRequest request, {
    void Function(SchedQueued update)? onQueue,
    bool Function()? callerGone,
    void Function(String line)? log,
  }) async {
    final Stopwatch sw = Stopwatch()..start();
    final SchedLease lease = await this.lease(
      request,
      onQueue: onQueue,
      callerGone: callerGone,
    );
    try {
      return SchedHeld._(
        lease,
        await holdHeavyWorktreeForRun(
          request.worktreeExclusive,
          request.worktreeRoot,
          request.label,
          waitMax: heavyRemainingWait(request.waitMax, sw.elapsed),
          callerGone: callerGone,
          log: log,
        ),
      );
    } on Object {
      await lease.release();
      rethrow;
    }
  }

  Future<void> close() async {
    // A job given up early may still be in the mailbox.
    await endSessionJobs();
    await _client.close();
  }
}

/// `heavy.dart --status` / `dist_test.dart --status`: the scheduler's live
/// view (nodes, running tasks, queue) on [out]. Never starts a scheduler;
/// in off mode (CI, FUSHI_HEAVY=off, a parent's grant) contacts nothing.
/// Returns 0, or [kSchedUnavailableExit] when a scheduler is on record but
/// does not answer.
Future<int> schedPrintStatus({
  required void Function(String line) out,
  Map<String, String>? environment,
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final String? off = heavyLeaseSkipReason(env);
  if (off != null) {
    out('heavy: scheduler off ($off): runs start at once');
    return 0;
  }
  final SchedScope scope = schedScope(
    environment: env,
    toolDir: schedToolDir(),
  );
  if (!scope.shared) out('heavy: ${scope.why}');
  for (final String line in sessionJobLines()) {
    out('heavy: $line');
  }
  final SchedClient? c;
  try {
    c = await schedConnectExisting(purpose: 'status', environment: env);
  } on Object catch (e) {
    out('heavy: the scheduler does not answer: $e');
    return kSchedUnavailableExit;
  }
  if (c == null) {
    out(
      'heavy: no scheduler running '
      '(${scope.stateDir.path}); '
      'the next heavy run starts one',
    );
    final String? noSteps = schedNoStepsLine(stepProcessesUnavailable());
    if (noSteps != null) out('heavy: $noSteps');
    return 0;
  }
  try {
    (await c.status()).lines.forEach(out);
  } on SchedFailed catch (e) {
    out('heavy: $e');
    return kSchedUnavailableExit;
  } finally {
    await c.close();
  }
  if (!scope.shared) {
    // This checkout's jobs for other machines queue in the shared daemon
    // (sched_client.dart SchedDelegateLink): its view too.
    final SchedClient? shared = await schedDelegateExisting(scope.heavyDir);
    if (shared == null) {
      out(
        'heavy: the shared scheduler (the one that gives other machines '
        'work) is not running',
      );
    } else {
      try {
        out(
          'heavy: the shared scheduler (where the jobs of this checkout '
          'that may go to other machines queue):',
        );
        (await shared.status()).lines.forEach(out);
      } on SchedFailed catch (e) {
        out('heavy: the shared scheduler: $e');
      } finally {
        await shared.close();
      }
    }
  }
  return 0;
}

/// A local lease plus, when the run writes the checkout's build/, its
/// worktree lock ([SchedEntry.holdHere]).
class SchedHeld {
  SchedHeld._(this.lease, this._worktree);

  final SchedLease lease;
  final HeavyWorktreeLock? _worktree;

  int? get slot => lease.slot;
  String? get skipReason => lease.skipReason;
  Duration get waited => lease.waited;
  bool get holdsWorktreeLock => _worktree != null;

  /// For the processes the run starts: the lease's grant and the lock's
  /// holder, so a nested heavy.dart neither queues nor waits for either.
  Map<String, String> get childEnvironment => <String, String>{
    ...lease.childEnvironment,
    ...?_worktree?.childEnvironment,
  };

  Future<void> release({int? exitCode, int? peakMb, Duration? ran}) async {
    _worktree?.release();
    await lease.release(exitCode: exitCode, peakMb: peakMb, ran: ran);
  }
}

/// Client view passed to [SchedEntry.runJob] so a multi-unit job whose
/// retiring scheduler hands back remaining unstarted batches seamlessly
/// continues only the unfinished units on the successor daemon without
/// restarting from scratch or re-running completed batches.
class _HandoverClient implements SchedClient {
  _HandoverClient(this._entry);

  final SchedEntry _entry;

  @override
  String? get off => _entry._client.off;

  @override
  bool get lost => _entry._client.lost;

  @override
  set since(DateTime? at) => _entry._client.since = at;

  @override
  bool get handedOver => _entry._client.handedOver;

  @override
  Future<SchedLease> lease(
    SchedLeaseRequest request, {
    void Function(SchedQueued update)? onQueue,
  }) => _entry._client.lease(request, onQueue: onQueue);

  @override
  SchedJobHandle submit(SchedJobRequest request) =>
      _HandoverJobHandle(_entry, request);

  @override
  Future<SchedStatus> status() => _entry._client.status();

  @override
  Future<List<Set<String>>> placeable(SchedPlaceableRequest request) =>
      _entry._client.placeable(request);

  @override
  Future<void> close() => _entry._client.close();
}

/// Wraps a [SchedJobHandle] across partial retiring handovers.
///
/// If the daemon retires before any unit has started (`!_anyStarted`), the
/// retiring end is forwarded so [SchedEntry.runJob] reconnects and re-runs
/// the job body (preserving untouched handover semantics). Once at least one
/// batch has started, a retiring end reconnects internally and resubmits only
/// the remaining unfinished units with the original [SchedEntry._since].
class _HandoverJobHandle implements SchedJobHandle {
  _HandoverJobHandle(this._entry, this._initial)
    : _open = <int, SchedUnit>{
        for (final SchedUnit u in _initial.units) u.id: u,
      } {
    final SchedJobHandle first = _entry._client.submit(_initial);
    id = first.id;
    _attach(first);
  }

  final SchedEntry _entry;
  final SchedJobRequest _initial;
  final Stopwatch _elapsed = Stopwatch()..start();
  final Map<int, SchedUnit> _open;
  final Map<String, List<int>> _remoteUnits = <String, List<int>>{};
  final Map<String, List<int>> _localUnits = <String, List<int>>{};
  final Map<String, String> _extToInner = <String, String>{};
  final List<({List<SchedUnit> units, Map<int, String> avoid})> _queuedMore =
      <({List<SchedUnit> units, Map<int, String> avoid})>[];

  @override
  late final String id;

  late final StreamController<SchedJobEvent> _ctl =
      StreamController<SchedJobEvent>(onCancel: cancel);

  SchedJobHandle? _inner;
  StreamSubscription<SchedJobEvent>? _sub;
  int _round = 0;
  bool _anyStarted = false;
  bool _reconnecting = false;
  bool _cancelled = false;
  bool _ended = false;

  @override
  Stream<SchedJobEvent> get events => _ctl.stream;

  String _extTask(String task) => _round == 0 ? task : 'h$_round-$task';

  void _emit(SchedJobEvent e) {
    if (_ctl.isClosed || _ended || _cancelled) return;
    _ctl.add(e);
  }

  void _finishWith(SchedJobEvent e) {
    if (_ended) return;
    _ended = true;
    _inner = null;
    unawaited(_sub?.cancel());
    _sub = null;
    if (!_ctl.isClosed) {
      _ctl.add(e);
      unawaited(_ctl.close());
    }
  }

  void _attach(SchedJobHandle handle) {
    unawaited(_sub?.cancel());
    _sub = null;
    _inner = handle;
    _sub = handle.events.listen(
      _onEvent,
      onError: (Object e, StackTrace st) {
        if (_reconnecting || _ended || _cancelled) return;
        if (!_ctl.isClosed) _ctl.addError(e, st);
      },
      onDone: () {
        if (_reconnecting || _ended || _cancelled) return;
        _inner = null;
        _sub = null;
        if (!_ctl.isClosed) unawaited(_ctl.close());
      },
    );
  }

  void _onEvent(SchedJobEvent e) {
    if (_ended || _cancelled) return;
    switch (e) {
      case SchedQueued() || SchedNote() || SchedJobDone():
        _emit(e);
      case SchedRunLocal():
        _anyStarted = true;
        final String ext = _extTask(e.task);
        _extToInner[ext] = e.task;
        _localUnits[ext] = e.units;
        _emit(
          SchedRunLocal(
            task: ext,
            units: e.units,
            slot: e.slot,
            childEnvironment: e.childEnvironment,
          ),
        );
      case SchedCancelLocal():
        _emit(SchedCancelLocal(_extTask(e.task)));
      case SchedRemoteStarted():
        _anyStarted = true;
        final String ext = _extTask(e.task);
        _remoteUnits[ext] = e.units;
        _emit(
          SchedRemoteStarted(
            task: ext,
            node: e.node,
            slot: e.slot,
            units: e.units,
          ),
        );
      case SchedRemoteLine():
        _emit(SchedRemoteLine(_extTask(e.task), e.line));
      case SchedRemoteDone():
        final String ext = _extTask(e.task);
        final List<int>? units = _remoteUnits.remove(ext);
        if (units != null) {
          for (final int u in units) {
            _open.remove(u);
          }
        }
        _emit(
          SchedRemoteDone(
            task: ext,
            node: e.node,
            exitCode: e.exitCode,
            ran: e.ran,
            infra: e.infra,
          ),
        );
      case SchedRemoteLost():
        final String ext = _extTask(e.task);
        _remoteUnits.remove(ext);
        _emit(SchedRemoteLost(task: ext, node: e.node, why: e.why));
      case SchedUnplaceable():
        _anyStarted = true;
        for (final int u in e.units) {
          _open.remove(u);
        }
        _emit(e);
      case SchedJobEnded():
        if (e.reason case SchedFailed(
          retiring: true,
        ) when _anyStarted && !_cancelled) {
          unawaited(_handOver());
          return;
        }
        _finishWith(e);
    }
  }

  void _drainQueuedMore() {
    for (final ({List<SchedUnit> units, Map<int, String> avoid}) q
        in _queuedMore) {
      for (final SchedUnit u in q.units) {
        _open[u.id] = u;
      }
    }
    _queuedMore.clear();
  }

  Future<void> _handOver() async {
    _reconnecting = true;
    _inner = null;
    final Future<void>? cancelling = _sub?.cancel();
    _sub = null;
    if (cancelling != null) await cancelling;
    if (_cancelled || _ended) return;
    _drainQueuedMore();
    if (_open.isEmpty) {
      _reconnecting = false;
      _emit(const SchedJobDone());
      return;
    }
    final Duration? maxRun = _initial.maxRun;
    if (maxRun != null && _elapsed.elapsed >= maxRun) {
      _reconnecting = false;
      _finishWith(SchedJobEnded(SchedJobTimedOut(maxRun)));
      return;
    }
    _emit(
      SchedNote(
        'The scheduler is handing over; continuing ${_open.length} '
        'remaining unit(s) on the new scheduler',
      ),
    );
    try {
      await _entry.reconnect('the scheduler is handing over');
    } on SchedUnavailable catch (e) {
      _reconnecting = false;
      _finishWith(SchedJobEnded(SchedFailed(e.why)));
      return;
    }
    if (_cancelled || _ended) return;
    _drainQueuedMore();
    if (_open.isEmpty) {
      _reconnecting = false;
      _emit(const SchedJobDone());
      return;
    }
    _round++;
    _remoteUnits.clear();
    _localUnits.clear();
    _extToInner.clear();
    final SchedJobRequest next = schedRequestWith(_initial, <String, Object?>{
      'units': _open.values.map(schedUnitToJson).toList(),
      'waitMaxMs': null,
      if (maxRun != null)
        'maxRunMs': math.max(1, (maxRun - _elapsed.elapsed).inMilliseconds),
    });
    _reconnecting = false;
    _attach(_entry._client.submit(next));
  }

  @override
  bool localBegan(String task) {
    final String? innerTask = _extToInner[task];
    final SchedJobHandle? inner = _inner;
    if (innerTask == null || inner == null) return false;
    final bool ok = inner.localBegan(innerTask);
    if (!ok) {
      _extToInner.remove(task);
      _localUnits.remove(task);
    }
    return ok;
  }

  @override
  void localDone(
    String task, {
    int? exitCode,
    Duration? ran,
    int? peakMb,
    String? infra,
  }) {
    final String? innerTask = _extToInner.remove(task);
    final List<int>? units = _localUnits.remove(task);
    if (units != null) {
      for (final int u in units) {
        _open.remove(u);
      }
    }
    if (innerTask != null) {
      _inner?.localDone(
        innerTask,
        exitCode: exitCode,
        ran: ran,
        peakMb: peakMb,
        infra: infra,
      );
    }
  }

  @override
  void more(List<SchedUnit> units, {Map<int, String> avoid = const {}}) {
    if (_ended || _cancelled) {
      throw StateError('job $id is over; more() comes too late');
    }
    for (final SchedUnit u in units) {
      _open[u.id] = u;
    }
    if (_reconnecting) {
      _queuedMore.add((units: units, avoid: avoid));
      return;
    }
    final SchedJobHandle? inner = _inner;
    if (inner == null) {
      if (_open.isNotEmpty) unawaited(_handOver());
      return;
    }
    inner.more(units, avoid: avoid);
  }

  @override
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _inner?.cancel();
    _inner = null;
    unawaited(_sub?.cancel());
    _sub = null;
    if (!_ctl.isClosed) unawaited(_ctl.close());
  }
}
