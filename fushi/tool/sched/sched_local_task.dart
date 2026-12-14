// A local task of a scheduler job, from the moment this machine is granted
// it until it is done: the one handle a stop (SchedCancelLocal, the job's
// end, its maxRun) reaches, whatever the task is doing then.
//
//   granted -> preparing / waitingLock -> running -> done
//
// Before 2026-11-30 a stop only reached a task once its process ran: the
// job looked the task up in a table filled when the batch started, the
// job's own end stopped a snapshot of that table, and heavy.dart's single
// task had nothing to kill while it prepared. A stop that came while the
// task prepared or waited for the worktree lock was lost, and the task
// started afterwards on a slot the scheduler had already given away. Every
// local path of a job (sched_dist_job.dart: test / itest batches and single
// tasks, heavy.dart's run of an analyze / build placed here) registers one
// of these when the grant arrives and checks it between phases;
// [cancelled] ends the worktree lock wait (as its callerGone), and the
// running phase names what stops the work.

import 'dart:async';

/// Where a local task is.
enum SchedLocalPhase { granted, preparing, waitingLock, running, done }

/// The task was stopped before it got to run its work.
class SchedLocalCancelled implements Exception {
  const SchedLocalCancelled(this.phase);
  final SchedLocalPhase phase;
  @override
  String toString() => 'stopped by the scheduler while ${phase.name}';
}

/// One local task's state; see the file comment.
class SchedLocalTask {
  SchedLocalTask(this.id);

  /// The scheduler's task id.
  final String id;

  SchedLocalPhase _phase = SchedLocalPhase.granted;
  bool _cancelled = false;
  Future<void> Function()? _stop;
  final Completer<void> _cancelledSignal = Completer<void>();

  SchedLocalPhase get phase => _phase;

  /// A stop arrived (at any phase before done).
  bool get cancelled => _cancelled;

  /// Completes when a stop arrives.
  Future<void> get whenCancelled => _cancelledSignal.future;

  /// Moves on to [next] (paths differ in order: a job batch prepares and
  /// then waits for the lock, a single task the other way round). Throws
  /// [SchedLocalCancelled] when a stop arrived before: the caller must not
  /// start that phase's work.
  void enter(SchedLocalPhase next) {
    if (_phase == SchedLocalPhase.done ||
        next == SchedLocalPhase.done ||
        next == SchedLocalPhase.granted) {
      throw StateError('local task $id: ${_phase.name} -> ${next.name}');
    }
    if (_cancelled) throw SchedLocalCancelled(_phase);
    _phase = next;
  }

  /// The work started: [stop] ends it. A stop that arrived while the work
  /// was being started takes effect at once.
  void running(Future<void> Function() stop) {
    if (_phase == SchedLocalPhase.done) return;
    _phase = SchedLocalPhase.running;
    _stop = stop;
    if (_cancelled) unawaited(stop());
  }

  /// Stops the task wherever it is: before the work starts, the next
  /// [enter] / [running] sees it (and a worktree lock wait polling
  /// [cancelled] ends); while it runs, its stop is called. No-op once done.
  Future<void> cancel() async {
    if (_cancelled || _phase == SchedLocalPhase.done) return;
    _cancelled = true;
    _cancelledSignal.complete();
    final Future<void> Function()? stop = _stop;
    if (stop != null) await stop();
  }

  /// The task is over (ran, failed, or stopped).
  void done() {
    _phase = SchedLocalPhase.done;
    _stop = null;
  }
}
