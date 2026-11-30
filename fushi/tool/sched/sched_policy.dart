// The placement policy: the one place that decides what runs where.
//
// Pure functions over [SchedWorld] (sched_model.dart). The daemon calls
// [schedPlace] whenever something changes (a submission, a task ending, a
// node's health changing) and starts what it returns; `heavy.dart --replay`
// and [schedEta] drive the same function over simulated time.
//
// Rules (docs/specs/2026-11-30-compute-scheduler-redesign.md §3.3):
//  - Feasibility: node healthy; node in job.nodes (when set); local only if
//    job.localAllowed, remote only if job.remoteAllowed; platform /
//    capabilities of the unit; remote node's flutterVersion == job's;
//    job.prepareKey not in node.cannotPrepare; unit not in job.avoid[node];
//    a free slot (analyze: light lane first, then a regular slot; others:
//    regular slots only; foreignSlots count as taken); on nodes with a
//    memBudgetMb: booked (running + foreignBookedMb) + memMb <= budget,
//    except that an idle node (nothing running, nothing foreign) always
//    admits one task; worktreeExclusive local tasks of the same worktree
//    never overlap.
//  - Fairness: repeatedly pick the job with the fewest running
//    (non-speculative) batches, then the least pending weight, then the
//    earliest submission, and give it its best feasible slot. A job no node
//    can serve right now is skipped, not waited for.
//  - Best slot: the earliest estimated finish = batch weight x node speed
//    (+ kSchedColdPrepareMs on a remote slot whose SchedNode.warm[slot] is
//    not the job's snapshot commit, SchedWorldExtras.jobCommit).
//    Ties: local node last for remote-allowed test
//    jobs (keep this machine free for work only it can do), else by name.
//  - Hold back: a single-unit job does not start on a node when another
//    eligible node that is busy now would, by the running tasks' estimates,
//    free a slot and finish it earlier than this node would.
//  - Batch size (test / itest): distChunkBudgetMs over the job's pending
//    weight eligible for that node, the node's speed, and the summed speed
//    of the nodes the job runs on (including this one); units cut like
//    DistSuiteQueue.take (pinned first, heaviest first, at least one).
//  - Memory reservation: a job whose next unit has been blocked only by this
//    machine's memory for longer than [kSchedReserveAfter] (blockedSinceUs)
//    reserves its localMemMb: other jobs may then take local capacity only
//    within budget - reserved (heavy_budget heavyMayGoAhead rule 2).
//  - Speculation: when a job has nothing pending and a task of it is
//    expected to need more than [kSchedSpeculateMinMs] more, and a feasible
//    slot elsewhere would finish a copy at least [kSchedSpeculateGainMs]
//    earlier, and no other job can use that slot, place a copy
//    (duplicateOf). At most one copy per task; never copies of copies.

import 'sched_model.dart';

/// How long a job may be blocked only by local memory before it reserves.
const Duration kSchedReserveAfter = Duration(minutes: 5);

/// A task must be expected to run at least this much longer to be copied.
const int kSchedSpeculateMinMs = 90 * 1000;

/// A copy must be expected to finish at least this much earlier.
const int kSchedSpeculateGainMs = 60 * 1000;

/// Added to a batch's estimate on a slot not warm with the job's snapshot
/// (checkout + worker_prepare with unchanged dependencies).
const int kSchedColdPrepareMs = 20 * 1000;

/// Facts the policy needs that are not about one node or one job alone.
class SchedWorldExtras {
  const SchedWorldExtras({this.jobCommit = const <String, String>{}});

  /// Job id -> snapshot commit; a slot is warm for the job when
  /// SchedNode.warm[slot] equals it. Jobs without a snapshot (local only)
  /// are absent.
  final Map<String, String> jobCommit;
}

/// Everything that should start now, in the order to start it.
List<SchedPlacement> schedPlace(
  SchedWorld world, {
  SchedWorldExtras extras = const SchedWorldExtras(),
}) {
  throw UnimplementedError('sched_policy: schedPlace');
}

/// How long [jobId] is expected to wait before its first batch starts, by
/// simulating [schedPlace] forward with every running task ending at its
/// estimate and nothing new arriving; optimistic on purpose (a task already
/// past its estimate ends now). Null when it can start now or no node can
/// ever serve it with the current nodes (the daemon says which).
Duration? schedEta(
  SchedWorld world,
  String jobId, {
  SchedWorldExtras extras = const SchedWorldExtras(),
}) {
  throw UnimplementedError('sched_policy: schedEta');
}

/// Why no node can ever run [unit] of [job] with [nodes] as they are (all
/// healthy or not), or null when one can. Used to hand units back to the
/// client as unplaceable instead of queueing them forever.
String? schedNeverPlaceable(
  SchedJob job,
  SchedUnit unit,
  List<SchedNode> nodes,
) {
  throw UnimplementedError('sched_policy: schedNeverPlaceable');
}
