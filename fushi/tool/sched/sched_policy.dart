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
//    on a node with a memBudgetMb, what one batch of the job books there
//    (SchedJob.memMbOn: what it measured there, else an estimate held to
//    the budget, so only a measurement can exceed it) within that budget
//    (its booking there, SchedJob.bookMbOn, is that held to the node's
//    room, so it never outgrows an empty node: BUG-6031)
//    -- a job past a node's limit cannot run there at all: it is not queued for it, not counted in its
//    ETA, and every kind of job is judged by this one rule (2026-12-02: a
//    full analyze booking 14 GB queued for the 10 GB workers as "remote
//    slots busy" and waited 72 min); a free slot (analyze: light lane first,
//    then a regular slot; others: regular slots only; foreignSlots count as
//    taken); booked (running + foreignBookedMb) + memMb <= budget (less
//    what a reserving job holds there); a remote node whose worker found the
//    machine short of memory for a batch of the job (SchedJob.memShortWhy)
//    takes no batch of that job until its backoff ends -- other jobs still
//    go there (BUG-5969) -- unavailable for now, never a "cannot": its budget is held to
//    what the worker could ever admit (sched_model.dart
//    schedRemoteLimitMb), so a refusal says only that something else holds
//    the memory now; a unit kept off that way is bounded by the daemon's
//    kSchedStalledFor -- memory nobody here booked there (a slot someone
//    else holds) is the worker's to judge by what the machine has available
//    (worker_proc.sh wp_mem_admit); worktreeExclusive local tasks of the
//    same worktree never overlap; a job that can run in checkouts of its own
//    (SchedJob.localCopies) goes on beside them, with what no other machine
//    can take ([_copyBar]). [schedWaits] says which of these keeps a
//    job off each node, for its queued line.
//  - Priority: jobs of a higher class (SchedJob.priority, SchedPriority:
//    `urgent` work, the merge gate's `gate`, everyone's `normal`) are served
//    before any job of a lower class -- every slot that frees goes to them first;
//    nothing running is preempted. Fairness applies within a class. Before
//    the gate the small jobs of somebody writing code (SchedJob.quick,
//    sched_quick.dart), as long as their share of the slots' time lasts;
//    after that between it and the ordinary ones. An urgent job goes before
//    all of them where it owes them little for having done so, and after them
//    where it owes more, until as much of theirs has run there
//    (sched_urgent.dart, sched_share.dart).
//  - Fairness: repeatedly pick the job with the fewest running
//    (non-speculative) batches, then the least pending weight, then the
//    earliest submission, and give it its best feasible slot. A job no node
//    can serve right now is skipped, not waited for.
//  - Best slot: the least cost, and one cost for every choice between
//    slots (best, hold back, where a speculative copy goes): the wait for
//    the slot + the estimated run there x the node's price
//    (SchedNode.timePrice: 1 on a regular remote, kSchedStandbyTimePrice on
//    a standby one, kSchedLocalTimePrice on this machine). The estimated
//    run = batch weight x node speed (+ [schedPrepareMs] on a remote
//    slot whose SchedNode.warm[slot] is not the job's snapshot commit,
//    SchedWorldExtras.jobCommit). So remotes are preferred and this machine
//    is kept for what only it can do, by a rate of exchange and not by
//    rank: a dearer node takes the batch when it is faster by more than
//    its price. Ties: the cheaper node, then by name.
//  - Hold back: a single-unit job does not start on a node when another
//    eligible node that is busy now would, by the estimates of this
//    scheduler's own running tasks, free a slot and finish it earlier than
//    this node would, at no higher cost (the wait included): a free slot
//    is given up for an estimate only when the result comes sooner, never
//    to move the work to a cheaper node later. Only those estimates count: a slot held by someone
//    else (foreignSlots / foreignLanes here, busySlots on a remote node) or
//    on a node that is unhealthy / failed the job has no expected end and is
//    never a reason to wait.
//  - Not worth getting ready for: a slot that is cold for a test job is not
//    given to it when the slots running the job now would be done with all of
//    it before this one was ready ([_Round.tooLate], BUG-6450).
//  - A slot has its units only once it is ready. Until then they are a
//    booking: past [kSchedBookMostMs] of getting ready a single unit, the
//    others stay pending; any slot with nothing else to do may take what is
//    booked when it would be done with it sooner ([_Round.placeReclaimed]);
//    and what the slot runs is cut when it is ready, from what is left then
//    ([schedUnitsWhenReady]). Not a copy: nothing runs twice, so it goes for
//    tests too (BUG-6865).
//  - Batch size (test / itest): distChunkBudgetMs over the job's pending
//    weight eligible for that node, the node's speed, and the summed speed
//    of the nodes the job runs on (including this one); units cut like
//    DistSuiteQueue.take (pinned first, heaviest first, at least one). At
//    least so long that the node's own overhead (SchedNode.overheadMs) is
//    no more than [kSchedOverheadShare] of it, but never past the time all
//    pending work can be done in ([_Round.drainMs]): the last batches must
//    not outlast the rest (BUG-6447). A
//    node on trial after a quarantine (SchedNode.trialOnly) gets one unit.
//    A quarantined node is unhealthy (the daemon folds the quarantine into
//    its unhealthyWhy), so it takes no batch at all.
//  - Memory reservation: a job whose next unit was first blocked by this
//    machine's memory longer than [kSchedReserveAfter] ago
//    ([schedBlockedSince]), and a gate job the moment this machine's
//    memory is what keeps it off here ([_Round.memoryBlockedHere]),
//    reserves its memMb: other jobs may then take local capacity only
//    within budget - reserved. On another machine, or for a quick job on
//    this one, a job that has nothing running claims the one node it would
//    get on first ([_Round.waitsFor]): a quick, an urgent and a gate job at
//    once,
//    any other after [kSchedReserveAfter]. Reservations hold against the jobs behind
//    the reserving one ([_Round.holdsAgainst]): a lower class always, the
//    same class when it does not reserve or reserved later; a lower class's
//    reservation never holds against a higher one.
//  - Speculation: when a job has nothing pending and a task of it is
//    expected ([schedExpectedEndUs]: a straggler far past its estimate
//    needs as long again) to need more than [kSchedSpeculateMinMs] more, and a feasible
//    slot elsewhere would finish a copy at least [kSchedSpeculateGainMs]
//    earlier, and no other job can use that slot, place a copy
//    (duplicateOf). At most one copy per task; never copies of copies.
//    Only for jobs whose verdict is a function of their snapshot
//    ([schedKindSpeculates]): the first copy to finish stands for both.

import 'dart:convert' show jsonEncode;
import 'dart:math' as math;

import '../test_flow/dist_plan.dart'
    show
        DistBatch,
        DistPlatform,
        DistSpeed,
        DistSuiteQueue,
        DistUnit,
        distChunkBudgetMs,
        distGuestToolTag,
        distLacking,
        kDistAppPackage,
        kDistMaxBatchWall,
        kDistMinBatchWall,
        kDistProbeWall;
import '../test_flow/heavy_budget.dart' show kLightSlotBase, kNativeSlotBase;
import 'sched_cloud_standing.dart' show schedCloudMayUse;
import 'sched_model.dart';
import 'sched_share.dart';
import 'sched_urgent.dart';
import '../test_flow/heavy_project_ops.dart' show kCloudGuestPackages;

/// Whether a job of [kind] may get speculative copies. The first copy to
/// come to a verdict stands for the units and the other stops, so only
/// work whose verdict is a function of its snapshot qualifies: analyze and
/// compile checks. Tests do not -- a suite can pass on one run and fail or
/// hang on another, and a copy that passes first would hide the original's
/// red (or the hang, itself a finding) behind a green that also goes into
/// heavy.dart's result cache. A test batch that overruns ends at its
/// timeout as an infrastructure failure and is rerun like any other.
bool schedKindSpeculates(SchedJobKind kind) => switch (kind) {
  SchedJobKind.analyze || SchedJobKind.build => true,
  SchedJobKind.test ||
  SchedJobKind.itest ||
  SchedJobKind.native ||
  SchedJobKind.guest ||
  SchedJobKind.other => false,
};

/// How long a job may be blocked only by local memory before it reserves.
const Duration kSchedReserveAfter = Duration(minutes: 5);

/// The job's [SchedJob.blockedSinceUs] after a round in which it did not
/// start: the first round local memory kept it out starts the clock, and
/// the clock runs on until a batch of the job starts (the daemon clears it
/// then) -- whatever it waits for meanwhile. A slot that small jobs keep
/// taking first turns the reason into "all slots busy" for a round; had
/// that reset the clock (2026-11-30, review of #4694), a steady stream of
/// small jobs kept a big one from ever reserving. A job whose booking is
/// more than the whole budget is never blocked by memory: it cannot run
/// here at all ([schedWaits] SchedWaitKind.cannot) and reserves nothing.
int? schedBlockedSince({
  required int? previousUs,
  required bool memoryBlocked,
  required int nowUs,
}) => previousUs ?? (memoryBlocked ? nowUs : null);

/// A task must be expected to run at least this much longer to be copied.
const int kSchedSpeculateMinMs = 90 * 1000;

/// A copy must be expected to finish at least this much earlier.
const int kSchedSpeculateGainMs = 60 * 1000;

/// What getting a slot ready for a snapshot is taken to add (checkout +
/// worker_prepare with unchanged dependencies) on a node where none was
/// measured yet ([schedPrepareMs]).
const int kSchedColdPrepareMs = 20 * 1000;

/// The same for a cloud machine that has nothing yet, before one of its
/// provider was measured: at least what the slowest took (2026-12-24, Claude:
/// 119 to 641 s; 2026-12-25, Codex: 639 to 950 s). Too little and it is asked
/// for, and given work, that is done before it is of any use.
const int kSchedCloudPrepareMs = 15 * 60 * 1000;

/// What [node], with nothing there yet, takes to get ready.
int schedFreshPrepareMs(SchedNode node) =>
    node.freshPrepareMs ??
    (node.cloud ? kSchedCloudPrepareMs : null) ??
    node.prepareMs ??
    kSchedColdPrepareMs;

/// What [slot] of [node] takes to get ready for [commit]: nothing when it is
/// there, else what the node was measured to take -- from nothing, or from
/// another commit (BUG-6450).
int schedPrepareMs(SchedNode node, int slot, String? commit) {
  if (node.local) return 0;
  final String? there = node.warm[slot];
  if (commit != null && there == commit) return 0;
  return there == null
      ? schedFreshPrepareMs(node)
      : node.prepareMs ?? kSchedColdPrepareMs;
}

/// What a machine that has not run a guest repository's work with these
/// dependencies ([SchedNode.guestWarm]) takes on top of the run: the snapshot,
/// and a cold cache. One that has only gets the snapshot
/// ([kSchedColdPrepareMs]).
const int kSchedGuestColdMs = 4 * 60 * 1000;

/// [schedPrepareMs] for [job]: a guest's snapshot touches no checkout.
int _prepareMs(
  SchedJob job,
  SchedNode node,
  int slot,
  String? commit, {
  Set<String>? guestWarm,
}) {
  if (job.kind != SchedJobKind.guest) return schedPrepareMs(node, slot, commit);
  if (node.local) return 0;
  return (guestWarm ?? node.guestWarm).contains(job.prepareKey)
      ? kSchedColdPrepareMs
      : kSchedGuestColdMs;
}

/// A slot that takes longer than this to get ready books one unit, not a
/// batch.
const int kSchedBookMostMs = 60 * 1000;

/// A slot must be done with what it takes from one that is getting ready at
/// least this much earlier.
const int kSchedReclaimGainMs = 30 * 1000;

/// The longest a slot may be at getting ready, expected to take [estMs], the
/// [again]th time in a row that it did not get there. Long: others have its
/// units meanwhile ([_Round.placeReclaimed]), and 2026-12-25 preparations of up
/// to 24 minutes did end; this is for one that never does (70 minutes), and for
/// units nobody else can run.
Duration schedPrepareLimit(
  int estMs, {
  int again = 0,
  Duration least = kSchedPrepareLeast,
}) {
  final Duration twice = Duration(milliseconds: 2 * estMs);
  return (twice > least ? twice : least) * (again + 1);
}

const Duration kSchedPrepareLeast = Duration(minutes: 20);

/// The most of a test batch's time a node's own overhead may take
/// ([SchedNode.overheadMs]), as long as [kSchedFloorMost] allows.
const double kSchedOverheadShare = 0.25;

/// The longest a batch is made for that alone, whatever was measured.
const Duration kSchedFloorMost = Duration(minutes: 2);

/// The shortest a batch on [node] should be when all pending work can be done
/// in [drainMs]: never under [kDistMinBatchWall], which is all of it for a
/// node whose overhead is small or not known.
Duration schedBatchFloor(SchedNode node, double drainMs) {
  final int? overhead = node.overheadMs;
  final int least = kDistMinBatchWall.inMilliseconds;
  if (overhead == null) return kDistMinBatchWall;
  double ms = overhead / kSchedOverheadShare;
  if (ms > kSchedFloorMost.inMilliseconds) {
    ms = kSchedFloorMost.inMilliseconds.toDouble();
  }
  if (ms > drainMs) ms = drainMs;
  return Duration(milliseconds: ms < least ? least : ms.round());
}

/// A running task past this many times its estimate is a straggler: its
/// remaining time is then taken to be as long as it has run so far.
const double kSchedStragglerFactor = 1.5;

/// When [r] is expected to end, seen at [nowUs], for the decisions that
/// must not be optimistic (speculation, hold-back): its estimate while it
/// is within it; [kSchedStragglerFactor] x its estimate while it is a
/// little over; and once past that, a straggler, now + what it has run so
/// far (it went that slowly, nothing says it speeds up). [schedEta] keeps
/// its own optimistic rule (an overdue task ends now) on purpose -- the
/// two must not share one: 2026-11-30 a 25-suite local batch estimated at
/// 1-2 min ran 923 s under load while a remote node sat idle, because
/// speculation took "overdue" to mean "about to end" as the ETA does.
///
/// Of one still getting ready: when its slot is expected to be, by the same
/// rule, and what its units take after that.
int schedExpectedEndUs(SchedRunning r, int nowUs) => switch (r.preparing) {
  null => _expectedUs(r.startedUs, r.estMs, nowUs),
  final SchedPreparing p =>
    schedExpectedReadyUs(r, nowUs)! + math.max(0, r.estMs - p.estMs) * 1000,
};

/// When the slot [r] is getting ready is expected to be; null: it is.
int? schedExpectedReadyUs(SchedRunning r, int nowUs) => switch (r.preparing) {
  null => null,
  final SchedPreparing p => _expectedUs(r.startedUs, p.estMs, nowUs),
};

int _expectedUs(int startedUs, int estMs, int nowUs) {
  final int estUs = estMs * 1000;
  final int ran = nowUs - startedUs;
  if (ran <= estUs) return startedUs + estUs;
  final int straggleUs = (estUs * kSchedStragglerFactor).round();
  if (ran < straggleUs) return startedUs + straggleUs;
  return nowUs + ran;
}

/// A node's speed factor (wall ms per weight ms, SchedNode.speed) from the
/// [measured] average of its finished batches, corrected by its batches
/// running now: one that has already taken longer per weight than
/// [measured] says (a loaded machine) proves the node is at least that
/// slow now, without waiting for the batch to end and be recorded.
double schedLiveSpeed(
  double measured,
  Iterable<({int ranMs, int weightMs})> running,
) {
  double out = measured;
  for (final ({int ranMs, int weightMs}) r in running) {
    if (r.weightMs <= 0) continue;
    final double now = r.ranMs / r.weightMs;
    if (now > out) out = now;
  }
  return out;
}

/// Facts the policy needs that are not about one node or one job alone.
class SchedWorldExtras {
  const SchedWorldExtras({
    this.jobCommit = const <String, String>{},
    this.quickLeftHereMs = 0,
    this.quickLeftElsewhereMs = 0,
    this.urgent = kSchedUrgentNone,
  });

  /// What urgent jobs owe the others for having gone ahead of them, as of the
  /// last start or end ([schedUrgentSettle]); a round brings it up to its time.
  final SchedShare urgent;

  /// What quick jobs may still take ahead of the gate, of this machine and
  /// of the others (sched_quick.dart schedQuickLeftMs).
  final int quickLeftHereMs;
  final int quickLeftElsewhereMs;

  /// Job id -> snapshot commit; a slot is warm for the job when
  /// SchedNode.warm[slot] equals it. Jobs without a snapshot (local only)
  /// are absent.
  final Map<String, String> jobCommit;

  SchedWorldExtras withUrgent(SchedShare urgent) => SchedWorldExtras(
    jobCommit: jobCommit,
    quickLeftHereMs: quickLeftHereMs,
    quickLeftElsewhereMs: quickLeftElsewhereMs,
    urgent: urgent,
  );
}

/// Everything that should start now, in the order to start it.
List<SchedPlacement> schedPlace(
  SchedWorld world, {
  SchedWorldExtras extras = const SchedWorldExtras(),
}) => _Round(world, extras).place();

/// What urgent work owes the others in [world], [from] being that of the last
/// time, and the urgent jobs that wait and go after the others wherever they
/// could run. For the daemon after every round; [schedPlace] and [schedEta]
/// count on from it by themselves.
({SchedShare owed, Set<String> last}) schedUrgentSettle(
  SchedWorld world,
  SchedShare from,
) {
  final _Round round = _Round(
    world,
    SchedWorldExtras(urgent: from),
    reserve: false,
  );
  return (
    owed: round.urgent,
    last: <String>{
      for (final _JobState s in round.states)
        if (s.urgent && round.goesLast(s)) s.job.id,
    },
  );
}

/// The units [task], whose slot is ready now, is to run: the next batch for it
/// out of what it booked and what is pending, as things are now and not as
/// they were when it began to get ready. What of its booking is not among them
/// is pending again.
List<int> schedUnitsWhenReady(
  SchedWorld world,
  String task, {
  SchedWorldExtras extras = const SchedWorldExtras(),
}) => _Round(world, extras).unitsWhenReady(task);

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
  SchedJob? target;
  for (final SchedJob j in world.jobs) {
    if (j.id == jobId) target = j;
  }
  if (target == null || target.pending.isEmpty) return null;
  final SchedJob job = target;
  if (job.pending.every(
    (SchedUnit u) => schedNeverPlaceable(job, u, world.nodes) != null,
  )) {
    return null;
  }
  SchedWorld w = world;
  // A finished guest can warm the next run of its repository. Change only
  // the simulated caches, never the daemon's snapshot.
  final Map<String, Set<String>> guestWarm = <String, Set<String>>{
    for (final SchedNode n in world.nodes)
      if (n.cloud) n.name: Set<String>.of(n.guestWarm),
  };
  int taskSeq = 0;
  SchedWorldExtras now = extras;
  bool atOnce = true;
  // Every step either starts something or ends at least one task, and a
  // task started here ends in a later step, so this bound is generous.
  for (int step = 0; step < 100000; step++) {
    final _Round round = _Round(w, now, guestWarm: guestWarm);
    final List<SchedPlacement> placed = round.place();
    if (placed.any(
      (SchedPlacement p) => p.job == jobId && p.duplicateOf == null,
    )) {
      if (atOnce) return null;
      return Duration(microseconds: w.nowUs - world.nowUs);
    }
    final List<SchedRunning> running = <SchedRunning>[...w.running];
    final Map<String, SchedJob> jobs = <String, SchedJob>{
      for (final SchedJob j in w.jobs) j.id: j,
    };
    for (final SchedPlacement p in placed) {
      if (p.takenFrom.isNotEmpty) {
        final List<SchedRunning> rest = <SchedRunning>[
          for (final SchedRunning r in running)
            if (!p.takenFrom.contains(r.task))
              r
            else if (_without(r, p.units) case final SchedRunning left)
              left,
        ];
        running
          ..clear()
          ..addAll(rest);
      }
      running.add(
        _projectedRun('~eta-${taskSeq++}', jobs[p.job]!, p, running, w.nowUs),
      );
      jobs[p.job] = _jobStarted(jobs[p.job]!, p);
    }
    if (running.isEmpty) return null;
    // An urgent job, and who waits behind one, see what it owes on the way.
    now = now.withUrgent(round.settled(round.urgent, running));
    if (placed.isNotEmpty && now.urgent.owes) {
      // Nor may what it was given in this round be all it may have now: as
      // the daemon does, once more before anything ends.
      w = SchedWorld(
        nowUs: w.nowUs,
        nodes: w.nodes,
        jobs: <SchedJob>[for (final SchedJob j in w.jobs) jobs[j.id]!],
        running: running,
      );
      continue;
    }
    atOnce = false;
    // Optimistic: an overdue task ends now; the next end is the earliest.
    int nextUs = -1;
    for (final SchedRunning r in running) {
      final int end = _endUs(r) < w.nowUs ? w.nowUs : _endUs(r);
      if (nextUs < 0 || end < nextUs) nextUs = end;
    }
    final Set<String> ended = <String>{
      for (final SchedRunning r in running)
        if (_endUs(r) <= nextUs) r.task,
    };
    // First to finish wins: the copy or original of an ended task stops too.
    for (final SchedRunning r in running) {
      if (r.duplicateOf != null && ended.contains(r.duplicateOf)) {
        ended.add(r.task);
      }
    }
    for (final SchedRunning r in running) {
      if (r.duplicateOf != null && ended.contains(r.task)) {
        ended.add(r.duplicateOf!);
      }
    }
    final List<SchedRunning> left = <SchedRunning>[];
    for (final SchedRunning r in running) {
      if (!ended.contains(r.task)) {
        left.add(r);
        continue;
      }
      final SchedJob? j = jobs[r.job];
      if (j == null) continue;
      jobs[r.job] = _jobEnded(j, r);
      if (r.guest && j.prepareKey != null) {
        final String key = j.prepareKey!;
        final int colon = key.startsWith('guest:')
            ? key.indexOf(':', 'guest:'.length)
            : -1;
        final Set<String>? warm = guestWarm[r.node];
        if (warm != null && colon >= 0) {
          final String repo = key.substring(0, colon + 1);
          warm
            ..removeWhere((String old) => old.startsWith(repo))
            ..add(key);
        }
      }
    }
    w = SchedWorld(
      nowUs: nextUs,
      nodes: w.nodes,
      jobs: <SchedJob>[for (final SchedJob j in w.jobs) jobs[j.id]!],
      running: left,
    );
  }
  return null;
}

/// Book a simulated start exactly as a real start. In particular, the next
/// round must still see the guest limit and any worktree it is holding.
SchedRunning _projectedRun(
  String task,
  SchedJob job,
  SchedPlacement p,
  List<SchedRunning> running,
  int nowUs,
) => SchedRunning(
  task: task,
  job: p.job,
  node: p.node,
  slot: p.slot,
  units: p.foreseen,
  memMb: p.memMb,
  startedUs: nowUs,
  estMs: p.estMs,
  light: p.light,
  guest: job.kind == SchedJobKind.guest,
  worktreeExclusive: p.node == kSchedLocalNode
      ? schedWorktreeHeld(
          job.worktreeExclusive,
          job.localCopies,
          running.map((SchedRunning r) => r.worktreeExclusive),
        )
      : null,
  duplicateOf: p.duplicateOf,
);

/// One immutable placement snapshot per wake round. The daemon evaluates
/// every candidate against this same projection until a machine is asked
/// for or a provider changes state. No cross-round cache or stale grants.
class SchedCloudDemand extends SchedWorld {
  SchedCloudDemand._(SchedWorld world)
    : super(
        nowUs: world.nowUs,
        nodes: world.nodes,
        jobs: world.jobs,
        running: world.running,
      );

  final Map<SchedJob, List<_CloudLoad>> _pending =
      <SchedJob, List<_CloudLoad>>{};
  List<_CloudLoad> _loads(SchedJob job) => _pending.putIfAbsent(job, () {
    // _unitBar differs within a job only by the host requirements, the
    // cloud exclusion and per-unit avoid list. Never merge an avoided id.
    final Set<int> avoided = job.avoid.values.expand((Set<int> s) => s).toSet();
    final Map<(int, String, bool, int?), _CloudLoad> classes =
        <(int, String, bool, int?), _CloudLoad>{};
    for (final SchedUnit u in job.pending) {
      final int os =
          u.platforms?.fold<int>(
            0,
            (int mask, DistPlatform p) => mask | (1 << p.index),
          ) ??
          -1;
      final String caps = u.capabilities.isEmpty
          ? ''
          : jsonEncode(u.capabilities.toList()..sort());
      final key = (
        os,
        caps,
        kSchedCloudUnfit.containsKey(u.path),
        avoided.contains(u.id) ? u.id : null,
      );
      final _CloudLoad group = classes.putIfAbsent(key, () => _CloudLoad(u));
      group.ms += u.weightMs;
      group.count++;
    }
    return classes.values.toList();
  });
}

class _CloudLoad {
  _CloudLoad(this.sample);
  _CloudLoad.one(this.sample) {
    ms = sample.weightMs;
    count = 1;
  }
  final SchedUnit sample;
  int ms = 0;
  int count = 0;
}

/// Native and guest jobs take any available place immediately, never waiting
/// for a machine to arrive. Only what will still queue after this round can
/// use a new machine (BUG-6881). Use placement itself for the order, memory,
/// worktree and guest limit; count the places taken against the remaining work.
SchedCloudDemand schedCloudDemand(
  SchedWorld world, {
  SchedWorldExtras extras = const SchedWorldExtras(),
}) {
  if (world is SchedCloudDemand) return world;
  bool immediate(SchedJob j) =>
      j.kind == SchedJobKind.native || j.kind == SchedJobKind.guest;
  if (!world.jobs.any(
    (SchedJob j) => immediate(j) && j.remoteAllowed && j.pending.isNotEmpty,
  )) {
    return SchedCloudDemand._(world);
  }
  final List<SchedPlacement> starts = <SchedPlacement>[];
  _Round(world, extras).placeFair(starts);
  final Map<String, SchedJob> jobs = <String, SchedJob>{
    for (final SchedJob j in world.jobs) j.id: j,
  };
  final List<SchedRunning> running = <SchedRunning>[...world.running];
  for (final SchedPlacement p in starts) {
    final SchedJob j = jobs[p.job]!;
    if (!immediate(j)) continue;
    running.add(
      _projectedRun('~now-${running.length}', j, p, running, world.nowUs),
    );
    jobs[p.job] = _jobStarted(j, p);
  }
  if (running.length == world.running.length) return SchedCloudDemand._(world);
  return SchedCloudDemand._(
    SchedWorld(
      nowUs: world.nowUs,
      nodes: world.nodes,
      jobs: jobs.values.toList(),
      running: running,
    ),
  );
}

/// [r], getting ready, without [taken] of its units; null: none is left.
SchedRunning? _without(SchedRunning r, List<int> taken) {
  final SchedPreparing p = r.preparing!;
  final List<SchedUnit> left = <SchedUnit>[
    for (final SchedUnit u in p.units)
      if (!taken.contains(u.id)) u,
  ];
  if (left.isEmpty) return null;
  return SchedRunning(
    task: r.task,
    job: r.job,
    node: r.node,
    slot: r.slot,
    units: <int>[for (final SchedUnit u in left) u.id],
    memMb: r.memMb,
    startedUs: r.startedUs,
    estMs: r.estMs,
    light: r.light,
    guest: r.guest,
    worktreeExclusive: r.worktreeExclusive,
    preparing: (estMs: p.estMs, units: left),
  );
}

/// Why no node can ever run [unit] of [job] with [nodes] as they are (all
/// healthy or not), or null when one can. The static part of
/// [schedUnitOutlet].
String? schedNeverPlaceable(
  SchedJob job,
  SchedUnit unit,
  List<SchedNode> nodes,
) => _never(job, unit, nodes, avoid: true);

String? _never(
  SchedJob job,
  SchedUnit unit,
  List<SchedNode> nodes, {
  required bool avoid,
}) {
  if (nodes.isEmpty) return '${unit.path}: no nodes';
  final List<String> why = <String>[];
  for (final SchedNode n in nodes) {
    final String? bar =
        _nodeBar(job, n, now: false) ?? _unitBar(job, unit, n, avoid: avoid);
    if (bar == null) return null;
    why.add('${n.name}: $bar');
  }
  return '${unit.path}: no node can run it (${why.join('; ')})';
}

/// Where a pending unit stands: some node may take it now ([open]), none
/// ever will ([never]), or none may now but one may later ([stalled]:
/// every node that could is unhealthy, has failed to prepare the job, has
/// not said its Flutter version yet, or has every slot busy with someone
/// else's run, SchedNode.busySlots). Slots taken by this
/// scheduler's own work do not count: a unit waiting for one is open.
class SchedOutlet {
  const SchedOutlet.open()
    : never = null,
      noNode = false,
      stalled = null,
      congested = false;
  const SchedOutlet.never(String this.never, {required this.noNode})
    : stalled = null,
      congested = false;
  const SchedOutlet.stalled(String this.stalled, {this.congested = false})
    : never = null,
      noNode = false;

  /// Why no node can ever run it.
  final String? never;

  /// With [never]: no configured node has the unit's platform and
  /// capabilities at all ([schedNoConfiguredNode]) -- a fact of the config,
  /// not of this job. A node that exists but is barred for this job (not in
  /// its `--workers`, remote not allowed because no snapshot was made, a
  /// different Flutter, failed it) leaves this false: the unit is then not
  /// run, never "left to CI".
  final bool noNode;

  /// Why no node may run it now although one could later.
  final String? stalled;

  /// With [stalled]: every node that could run it is healthy and kept from
  /// it only by other work there -- every slot held by another run, or its
  /// worker short of memory for this job while other admitted or running
  /// work held the machine's memory (SchedJob.memShortCongested). That
  /// work ends and frees it: congestion, which the daemon waits out for
  /// kSchedCongestedFor, not the kSchedStalledFor a node that is down,
  /// cannot prepare, or has no room even with nothing else on it gets
  /// (BUG-5969: three Mac-only suites of a local_gate were handed back NOT
  /// RUN after 600 s while the Mac was only busy with other gates' work).
  final bool congested;

  bool get open => never == null && stalled == null;
}

/// The one judgment of whether [unit] of [job] still has a way out with
/// [nodes]: the same feasibility [schedPlace] uses (health, the job's
/// nodes, local / remote allowed, Flutter version, a failed prepare,
/// platform, capabilities, the job's avoid list, every slot busy with
/// someone else's run), slots of this scheduler's own work free or not. The
/// daemon asks it after every change and hands back a never-placeable unit
/// at once and a stalled one after a bounded wait (sched_daemon.dart
/// kSchedStalledFor), so no unit queues forever.
SchedOutlet schedUnitOutlet(
  SchedJob job,
  SchedUnit unit,
  List<SchedNode> nodes,
) {
  final String? never = _never(job, unit, nodes, avoid: true);
  if (never != null) {
    return SchedOutlet.never(
      never,
      noNode: schedNoConfiguredNode(unit, nodes, guestTools: job.guestTools),
    );
  }
  final List<String> why = <String>[];
  bool congested = true;
  for (final SchedNode n in nodes) {
    if (_nodeBar(job, n, now: false) != null ||
        _unitBar(job, unit, n, avoid: true) != null) {
      continue;
    }
    final String? bar = _nodeBar(job, n, now: true);
    if (bar == null) return const SchedOutlet.open();
    why.add('${n.name}: $bar');
    if (!_congestedOnly(job, n)) congested = false;
  }
  return SchedOutlet.stalled(
    '${unit.path}: no node may run it now (${why.join('; ')})',
    congested: congested && why.isNotEmpty,
  );
}

/// Whether what keeps [node] from [job] now is only other work there: a
/// healthy node, its Flutter known, the job's prepare not failed there,
/// and every slot held by another run or its worker short of memory for
/// the job while other work held it (SchedJob.memShortCongested).
bool _congestedOnly(SchedJob job, SchedNode node) {
  if (!node.healthy) return false;
  if (!node.local &&
      job.kind != SchedJobKind.guest &&
      node.flutterVersion == null) {
    return false;
  }
  final String? key = job.prepareKey;
  if (key != null && node.cannotPrepare.contains(key)) return false;
  final bool slotsTaken = node.slots > 0 && node.busySlots.length >= node.slots;
  final bool memHeld =
      job.memShortWhy.containsKey(node.name) &&
      job.memShortCongested.contains(node.name);
  if (job.memShortWhy.containsKey(node.name) && !memHeld) return false;
  return slotsTaken || memHeld;
}

/// Whether none of [nodes] (the whole config, healthy or not) could ever
/// run [unit] by the unit's own needs -- platform and capabilities --
/// whatever job it belongs to. The one structural judgment: a suite the
/// config has no node for at all may be left to CI (sched_dist_job.dart,
/// dist_plan.dart DistNoWorker.forUnit); a node that exists but is
/// unavailable to this job, or right now, never makes it so.
bool schedNoConfiguredNode(
  SchedUnit unit,
  List<SchedNode> nodes, {
  Set<String> guestTools = const <String>{},
}) => !nodes.any(
  (SchedNode n) => _unitNeedsBar(unit, n, guestTools: guestTools) == null,
);

/// The nodes that may run some pending unit of [job] now, by the same
/// feasibility [schedPlace] uses (health, the job's nodes, local / remote
/// allowed, Flutter version, a failed prepare of its prepare key, a unit's
/// platform / capabilities / avoid list), slots free or not. The daemon
/// pushes a job's snapshot ahead (prefetch) only to these: a node the
/// policy would never give the job need not get its snapshot nor have its
/// slots locked for it.
Set<String> schedFeasibleNodes(SchedJob job, List<SchedNode> nodes) => <String>{
  for (final SchedNode n in nodes)
    if (_nodeBar(job, n, now: true) == null &&
        job.pending.any((SchedUnit u) => _unitBar(job, u, n) == null))
      n.name,
};

/// [job]'s [SchedJob.avoid] with the pending units each node is [wary] of
/// (sched_node_wary.dart) added, where another node may take them now: a
/// machine that gets a suite wrong on its own is passed over for it, never
/// the reason it does not run. What a slot that is still getting ready has
/// [booked] such a machine does not take from it either
/// ([_Round.placeReclaimed]).
Map<String, Set<int>> schedAvoidWary(
  SchedJob job,
  List<SchedNode> nodes,
  bool Function(SchedNode node, SchedUnit unit) wary, {
  List<({String node, SchedUnit unit})> booked =
      const <({String node, SchedUnit unit})>[],
}) {
  final Map<String, Set<int>> avoid = <String, Set<int>>{
    for (final MapEntry<String, Set<int>> e in job.avoid.entries)
      e.key: Set<int>.of(e.value),
  };
  final List<SchedNode> open = <SchedNode>[
    for (final SchedNode n in nodes)
      if (_nodeBar(job, n, now: true) == null) n,
  ];
  for (final SchedUnit u in job.pending) {
    final List<SchedNode> off = <SchedNode>[
      for (final SchedNode n in nodes)
        if (wary(n, u)) n,
    ];
    if (off.isEmpty ||
        !open.any(
          (SchedNode n) => !off.contains(n) && _unitBar(job, u, n) == null,
        )) {
      continue;
    }
    for (final SchedNode n in off) {
      (avoid[n.name] ??= <int>{}).add(u.id);
    }
  }
  for (final (:String node, :SchedUnit unit) in booked) {
    for (final SchedNode n in nodes) {
      if (n.name != node && wary(n, unit)) {
        (avoid[n.name] ??= <int>{}).add(unit.id);
      }
    }
  }
  // A second copy of what runs already is never needed there.
  for (final SchedUnit u in job.runningUnits) {
    for (final SchedNode n in nodes) {
      if (wary(n, u)) (avoid[n.name] ??= <int>{}).add(u.id);
    }
  }
  return avoid;
}

/// The other machines among [nodes] that could run some pending unit of
/// [job] at all: healthy, their Flutter known and the job's, no reserve that
/// is not needed, and nothing
/// that does not change by itself keeping the job off ([_nodeBar] with
/// `now: false`: the job's nodes, its memory measured past the node's
/// budget, no platform / capability for any unit). What runs there now does
/// not count. heavy.dart splits a whole-app analyze into parts only when one
/// part has such a machine (sched_daemon.dart `placeable`): without one the
/// parts all run here, and each resolves nearly the whole app, together far
/// more than the one whole run (review of #4794).
Set<String> schedRemoteCandidates(SchedJob job, List<SchedNode> nodes) =>
    <String>{
      for (final SchedNode n in nodes)
        if (!n.local &&
            n.healthy &&
            (job.kind == SchedJobKind.guest || n.flutterVersion != null) &&
            (job.guestTools.isEmpty || !n.guestProbePending) &&
            _nodeBar(job, n, now: false) == null &&
            job.pending.any((SchedUnit u) => _unitBar(job, u, n) == null))
          n.name,
    };

/// What keeps a job off a node now ([schedWaits]).
enum SchedWaitKind {
  /// The job leaves the node out: not in its nodes, local or remote not
  /// allowed. Nothing to say about it in a queued line.
  excluded,

  /// The node can never run the job as things are: past its memory limit,
  /// another Flutter, no platform / capability for any pending unit, every
  /// pending unit failed there.
  cannot,

  /// Not now: unhealthy, a failed prepare, its Flutter not known yet, every
  /// slot held by someone else's run, its worker found it short of memory.
  unavailable,

  /// Every slot (and light lane) taken.
  slots,

  /// A slot is free but the job's booking does not fit next to what runs.
  memory,

  /// A run of the same worktree is going on this machine.
  worktree,
}

/// Why [job] does not start on [node] now ([schedWaits]).
class SchedNodeWait {
  const SchedNodeWait(this.node, this.kind, this.why);

  final String node;
  final SchedWaitKind kind;
  final String why;
}

/// Why job [jobId] of [world] does not start on each node now, by the very
/// rules [schedPlace] applies -- the daemon's queued line and the
/// reservation clock read it, so what they say cannot drift from what the
/// policy does (2026-12-02: they had their own copy, which kept telling a
/// job past every remote node's limit that the "remote slots" were busy).
/// A node the job could start on this moment is left out (the job then
/// waits for its turn, or holds back for a faster node). Empty for an
/// unknown job.
List<SchedNodeWait> schedWaits(
  SchedWorld world,
  String jobId, {
  SchedWorldExtras extras = const SchedWorldExtras(),
}) {
  final _Round round = _Round(world, extras);
  _JobState? state;
  for (final _JobState s in round.states) {
    if (s.job.id == jobId) state = s;
  }
  if (state == null) return const <SchedNodeWait>[];
  final SchedJob job = state.job;
  final List<SchedNodeWait> out = <SchedNodeWait>[];
  for (final SchedNode n in world.nodes) {
    final String? scope = _scopeBar(job, n);
    if (scope != null) {
      out.add(SchedNodeWait(n.name, SchedWaitKind.excluded, scope));
      continue;
    }
    final String? never =
        _nodeBar(job, n, now: false) ??
        (job.pending.isEmpty ||
                job.pending.any((SchedUnit u) => _unitBar(job, u, n) == null)
            ? null
            : _unitBar(job, job.pending.first, n));
    if (never != null) {
      out.add(SchedNodeWait(n.name, SchedWaitKind.cannot, never));
      continue;
    }
    final String? now = _nodeBar(job, n, now: true);
    if (now != null) {
      out.add(SchedNodeWait(n.name, SchedWaitKind.unavailable, now));
      continue;
    }
    final ({SchedWaitKind kind, String why})? slot = _slotBar(
      job,
      n,
      round.runs,
      round.reservedOn(n, state),
    );
    if (slot != null) {
      out.add(SchedNodeWait(n.name, slot.kind, slot.why));
    } else if (_inCopy(job, n, round.runs) &&
        job.pending.isNotEmpty &&
        round.eligibleOn(state, n).isEmpty) {
      out.add(
        SchedNodeWait(
          n.name,
          SchedWaitKind.worktree,
          _copyBar(job, job.pending.first, round.runs, world.nodes) ??
              'this worktree already has a run going, done with it sooner',
        ),
      );
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// Feasibility.

bool _splits(SchedJobKind kind) =>
    kind == SchedJobKind.test || kind == SchedJobKind.itest;

int _endUs(SchedRunning r) => r.startedUs + r.estMs * 1000;

/// Guest source can be sent only when the current machine has reported
/// the complete toolchain. Also checked at publication, after any re-probe.
String? schedGuestToolBar(
  Set<String> tools,
  Set<String> capabilities,
  DistPlatform platform,
) {
  if (tools.isEmpty) return null;
  if (platform != DistPlatform.linux) return 'guest builds need Linux';
  final List<String> missing = <String>[
    for (final String tool in tools)
      if (!capabilities.contains(distGuestToolTag(tool))) tool,
  ];
  return missing.isEmpty
      ? null
      : 'unverified guest tools: ${missing.join(',')}';
}

/// An authorized pending guest can ask one already running cloud worker
/// to prepare missing tools. No wake for setup alone, no broad prewarm
/// across the pool, and no installation if a suitable worker is ready.
Map<String, Set<String>> schedGuestPreparations(
  SchedWorld world,
  Set<String> willing,
) {
  final Map<String, Set<String>> out = <String, Set<String>>{};
  if (willing.isEmpty) return out;
  for (final SchedJob job in world.jobs) {
    if (job.kind != SchedJobKind.guest ||
        !job.remoteAllowed ||
        job.pending.isEmpty ||
        job.guestTools.isEmpty) {
      continue;
    }
    final List<SchedNode> candidates = <SchedNode>[
      for (final SchedNode n in world.nodes)
        if (n.cloud &&
            n.healthy &&
            !n.guestProbePending &&
            n.platform == DistPlatform.linux &&
            _nodeBar(job, n, now: true, preparing: true) == null &&
            job.pending.any((SchedUnit u) => _unitBar(job, u, n) == null))
          n,
    ];
    if (candidates.any(
      (SchedNode n) =>
          schedGuestToolBar(job.guestTools, n.capabilities, n.platform) == null,
    )) {
      continue;
    }
    SchedNode? best;
    Set<String>? needs;
    for (final SchedCloudProvider provider in SchedCloudProvider.values) {
      for (final SchedNode n in candidates) {
        if (SchedCloudProvider.ofNode(n.name) != provider ||
            !willing.contains(n.name)) {
          continue;
        }
        final Set<String> missing = <String>{
          for (final String tool in job.guestTools)
            if (!n.capabilities.contains(distGuestToolTag(tool))) tool,
        };
        if (!missing.every(kCloudGuestPackages.containsKey)) continue;
        if (needs == null || missing.length < needs.length) {
          best = n;
          needs = missing;
        }
      }
    }
    if (best != null) (out[best.name] ??= <String>{}).addAll(needs!);
  }
  return out;
}

/// Why [node] cannot take any unit of [job]; [now] adds the conditions that
/// may change by themselves (health, a failed prepare, an unprobed Flutter);
/// not [short]: all of them but its worker having found it short of memory.
String? _nodeBar(
  SchedJob job,
  SchedNode node, {
  required bool now,
  bool arriving = false,
  bool preparing = false,
  bool short = true,
}) {
  final String? scope = _scopeBar(job, node);
  if (scope != null) return scope;
  if (now && !arriving && !node.healthy) {
    return 'unhealthy${node.unhealthyWhy == null ? '' : ': ${node.unhealthyWhy}'}';
  }
  if (!preparing && node.cloud && job.guestTools.isNotEmpty) {
    // A cold cloud slot is a potential outlet for asking and waiting only.
    // A cached health record never substitutes for a worker's own probes.
    if (node.guestProbePending && node.platform == DistPlatform.linux) {
      if (now && !arriving) return 'waiting for guest tool probes';
    } else {
      final String? reason = schedGuestToolBar(
        job.guestTools,
        node.capabilities,
        node.platform,
      );
      if (reason != null) return reason;
    }
  }
  if (!node.local && job.kind != SchedJobKind.guest) {
    final String? v = node.flutterVersion;
    if (v == null) {
      if (now && !arriving) return 'Flutter version unknown';
    } else if (v != job.flutterVersion) {
      return 'Flutter $v, job needs ${job.flutterVersion}';
    }
  }
  final String? limit = _memoryLimitBar(job, node);
  if (limit != null) return limit;
  final String? key = job.prepareKey;
  if (now && key != null && node.cannotPrepare.contains(key)) {
    return 'cannot prepare $key';
  }
  if (now && node.slots > 0 && node.busySlots.length >= node.slots) {
    return 'every slot busy with another run';
  }
  final String? shortWhy = job.memShortWhy[node.name];
  if (now && short && shortWhy != null) return 'short of memory: $shortWhy';
  final bool lanes = job.light && node.local && node.lightSlots > 0;
  if (node.slots <= 0 && !lanes) return 'no slots';
  return null;
}

/// The same eligibility for a machine in transit as one already here,
/// except for health and an as-yet unknown Flutter. A failed prepare, an
/// explicit worker list or a missing executable still rules it out.
bool _canTake(SchedJob job, SchedUnit unit, SchedNode node) =>
    _nodeBar(job, node, now: true, arriving: !node.healthy) == null &&
    _unitBar(job, unit, node) == null;

/// Whether [front] has a machine that can take this very unit, including
/// those not yet called for. A free machine for some other unit is no spare
/// for this one (BUG-6880). When short, still ask for any usable spare first.
bool _hasFront(
  SchedJob job,
  SchedUnit unit,
  SchedCloudProvider front,
  Iterable<SchedNode> nodes, {
  required bool spareOnly,
  Map<String, int> arrivingMs = const <String, int>{},
}) {
  for (final SchedNode n in nodes) {
    if (!n.cloud || SchedCloudProvider.ofNode(n.name) != front) continue;
    if (n.healthy || n.coming || arrivingMs.containsKey(n.name)) {
      if (spareOnly) continue;
    } else if (!(n.askable ?? !spareOnly)) {
      continue;
    }
    if (_canTake(job, unit, n)) return true;
  }
  return false;
}

/// Online machines always take work. Before asking for a reserve, check
/// whether the provider it stands in for can take this unit (BUG-6500).
String? _reserveBar(
  SchedJob job,
  SchedUnit unit,
  SchedNode node,
  Iterable<SchedNode> nodes,
) {
  if (!node.cloud || node.healthy || node.coming) return null;
  final SchedCloudProvider? provider = SchedCloudProvider.ofNode(node.name);
  final SchedCloudProvider? front = provider?.standsInFor;
  if (front == null || !job.cloudProviders.contains(front)) return null;
  final String? why = node.reserveWhy;
  final bool have = _hasFront(job, unit, front, nodes, spareOnly: why == null);
  return schedCloudMayUse(
        provider!,
        have: <SchedCloudProvider>{if (have) front},
        out: const <SchedCloudProvider>{},
        short: const <SchedCloudProvider>{},
      )
      ? null
      : why ?? 'in reserve: ${front.name} has a machine to ask for';
}

/// Whether [node] could take [unit] on arrival, including job-specific
/// restrictions that still apply even if the machine itself comes up.
bool schedWouldTake(
  SchedJob job,
  SchedUnit unit,
  SchedNode node, {
  Iterable<SchedNode> nodes = const <SchedNode>[],
}) => _canTake(job, unit, node) && _reserveBar(job, unit, node, nodes) == null;

/// Total weight of the pending units [node] could take, counted once each.
Duration schedWaitingFor(
  SchedNode node,
  Iterable<SchedJob> jobs, {
  Iterable<SchedNode> nodes = const <SchedNode>[],
}) {
  int ms = 0;
  for (final SchedJob j in jobs) {
    for (final SchedUnit u in j.pending) {
      if (schedWouldTake(j, u, node, nodes: nodes)) ms += u.weightMs;
    }
  }
  return Duration(milliseconds: ms);
}

/// Whether to ask for [node], which is not there. Ask for the first cloud
/// machine with any demand, unless the owner is sparing its use. A reserve
/// (and every further machine) must earn its start: it must work longer
/// than it takes to arrive and get ready (BUG-6451).
bool schedWorthAsking(
  SchedWorld world,
  SchedNode node, {
  required Map<String, int> arrivingMs,
  required int startMs,
  SchedWorldExtras extras = const SchedWorldExtras(),
}) => _worthOneMore(
  world,
  node,
  arrivingMs: arrivingMs,
  startMs: startMs,
  extras: extras,
);

/// Whether [node]'s provider is needed to supplement the one it stands in
/// for. Count only the work both could do and only where there is no further
/// machine of the primary provider to ask for. Its reserve's own capacity
/// is not evidence that it is not needed.
bool schedFallsShort(
  SchedWorld world,
  SchedNode node, {
  required Map<String, int> arrivingMs,
  required int startMs,
  SchedWorldExtras extras = const SchedWorldExtras(),
}) {
  final SchedCloudProvider? front = SchedCloudProvider.ofNode(
    node.name,
  )?.standsInFor;
  return front != null &&
      _worthOneMore(
        world,
        node,
        front: front,
        arrivingMs: arrivingMs,
        startMs: startMs,
        extras: extras,
      );
}

/// A cloud machine earns its start S when the work it takes off the machines
/// that are there would have kept them longer than S. For machines as fast as
/// it that is: the work, even with it helping, takes longer than 2S. Its own
/// time is not the measure: beside a machine that is overloaded, a fast one is
/// done with the same work in a fraction of what it saves there, and was not
/// asked for with an hour and a half of work waiting (BUG-6903). Which machines
/// count is a fact of each unit, not of a provider or even the whole job
/// (BUG-6880).
bool _worthOneMore(
  SchedWorld original,
  SchedNode node, {
  SchedCloudProvider? front,
  required Map<String, int> arrivingMs,
  required int startMs,
  required SchedWorldExtras extras,
}) {
  final SchedCloudDemand world = schedCloudDemand(original, extras: extras);
  final SchedCloudProvider? provider = SchedCloudProvider.ofNode(node.name);
  final List<SchedNode> others = <SchedNode>[
    for (final SchedNode n in world.nodes)
      if (n.name != node.name &&
          (n.healthy || arrivingMs.containsKey(n.name)) &&
          (front == null || SchedCloudProvider.ofNode(n.name) != provider))
        n,
  ];
  final List<SchedNode> kin = <SchedNode>[
    for (final SchedNode n in others)
      if (n.cloud &&
          (SchedCloudProvider.ofNode(n.name) == provider ||
              SchedCloudProvider.ofNode(n.name) == provider?.standsInFor))
        n,
  ];
  final Map<SchedJob, List<_CloudLoad>> work = <SchedJob, List<_CloudLoad>>{};
  for (final SchedJob j in world.jobs) {
    if (j.pending.isEmpty ||
        _nodeBar(j, node, now: true, arriving: !node.healthy) != null) {
      continue;
    }
    bool takes(SchedUnit u) {
      if (_unitBar(j, u, node) != null) return false;
      // Ask one worker to verify a new toolchain before scaling its pool.
      // A pending probe for a unit this job avoids there does not count.
      if (node.guestProbePending && j.guestTools.isNotEmpty) {
        bool samePool(SchedNode n) =>
            SchedCloudProvider.ofNode(n.name) == provider && _canTake(j, u, n);
        if (kin.any((SchedNode n) => n.guestProbePending && samePool(n)) &&
            !kin.any(
              (SchedNode n) => n.healthy && !n.guestProbePending && samePool(n),
            )) {
          return false;
        }
      }
      if (front == null) return _reserveBar(j, u, node, world.nodes) == null;
      return !_hasFront(
            j,
            u,
            front,
            world.nodes,
            spareOnly: true,
            arrivingMs: arrivingMs,
          ) &&
          kin.any((SchedNode n) => _canTake(j, u, n));
    }

    final List<_CloudLoad> pending = world
        ._loads(j)
        .where((_CloudLoad g) => takes(g.sample))
        .toList();
    if (pending.isEmpty) continue;
    if (front == null &&
        !node.sparing &&
        pending.any(
          (_CloudLoad g) => !kin.any((SchedNode n) => _canTake(j, g.sample, n)),
        )) {
      return true;
    }
    // A job with no pending unit is no reason to wake a machine. The
    // bookings of a guest or native run cannot be reclaimed, either.
    if (j.kind != SchedJobKind.guest && j.kind != SchedJobKind.native) {
      for (final SchedRunning r in world.running) {
        if (r.job == j.id && r.preparing != null) {
          pending.addAll(r.preparing!.units.where(takes).map(_CloudLoad.one));
        }
      }
    }
    work[j] = pending;
  }
  if (work.isEmpty) return false;
  final List<_Run> runs = <_Run>[
    for (final SchedRunning r in world.running) _runOf(r, world.nowUs),
  ];

  // Keep the indivisible runs of other repositories apart from test
  // batches: neither a fresh Flutter checkout nor its overhead applies.
  for (final bool guest in <bool>[true, false]) {
    final List<SchedJob> jobs = <SchedJob>[
      for (final SchedJob j in work.keys)
        if ((j.kind == SchedJobKind.guest) == guest) j,
    ];
    if (jobs.isEmpty) continue;
    final Map<SchedJob, int> weights = <SchedJob, int>{
      for (final SchedJob j in jobs)
        j: work[j]!.fold<int>(0, (int sum, _CloudLoad g) => sum + g.ms),
    };
    SchedJob largest(List<SchedJob> js) => js.reduce(
      (SchedJob a, SchedJob b) => weights[b]! > weights[a]! ? b : a,
    );
    final int start = startMs + _arrivalCostMs(largest(jobs), node);
    final List<(List<_SlotFrom>, List<_CloudLoad>)> there =
        <(List<_SlotFrom>, List<_CloudLoad>)>[];
    final Map<_CloudLoad, List<_MachineBudget>> choices =
        <_CloudLoad, List<_MachineBudget>>{
          for (final SchedJob j in jobs)
            for (final _CloudLoad load in work[j]!) load: <_MachineBudget>[],
        };
    int coming = 0;
    for (final SchedNode n in others) {
      final List<SchedJob> here = <SchedJob>[];
      final List<_CloudLoad> eligible = <_CloudLoad>[];
      for (final SchedJob j in jobs) {
        if (_nodeBar(j, n, now: true, arriving: !n.healthy) != null) continue;
        final int before = eligible.length;
        final int pendingMs = n.local ? _weightOf(j.pending) : 0;
        for (final _CloudLoad load in work[j]!) {
          final SchedUnit u = load.sample;
          if (_unitBar(j, u, n) == null &&
              _sparedBar(j, u, n, world.nodes, pendingMs) == null) {
            eligible.add(load);
          }
        }
        if (eligible.length > before) here.add(j);
      }
      if (here.isEmpty) continue;
      final SchedJob main = largest(here);
      final int? inMs = arrivingMs[n.name];
      final List<({double fromMs, double speed})> slots = _slotsFrom(
        n,
        runs,
        world.nowUs,
        extras.jobCommit[main.id],
        here,
        prepareFor: main,
        arrivingMs: inMs,
      );
      if (inMs != null) coming += slots.length;
      there.add((slots, eligible));
    }
    // [node] has to take [start] of their time off the others, a weight of
    // start / relieved, and is done with that at the horizon.
    final double relieved =
        _sharedSpeed(<_SlotFrom>[
          for (final (List<_SlotFrom> slots, _) in there) ...slots,
        ]) ??
        node.speed;
    final int horizon = (start * (1 + node.speed / relieved)).round();
    for (final (List<_SlotFrom> slots, List<_CloudLoad> eligible) in there) {
      final _MachineBudget budget = _MachineBudget(slots, horizon);
      if (budget.free > 0) {
        for (final _CloudLoad load in eligible) {
          choices[load]!.add(budget);
        }
      }
    }
    // A single invocation cannot be split over multiple arriving machines.
    if (guest &&
        coming >=
            choices.keys.fold<int>(
              0,
              (int sum, _CloudLoad g) => sum + g.count,
            )) {
      continue;
    }
    final _MachineBudget candidate = _MachineBudget(
      _slotsFrom(
        node,
        const <_Run>[],
        world.nowUs,
        null,
        jobs,
        prepareFor: largest(jobs),
        arrivingMs: startMs,
      ),
      horizon,
    );
    if (candidate.free <= 0) continue;
    for (final List<_MachineBudget> places in choices.values) {
      places.add(candidate);
    }
    if (!_fitsByDeadline(choices)) return true;
  }
  return false;
}

/// A slot of a machine, as [_slotsFrom] has it.
typedef _SlotFrom = ({double fromMs, double speed});

/// Work in speed-1 milliseconds a machine can do before the wake threshold.
/// A slot shared by several classes contributes its capacity just once.
class _MachineBudget {
  _MachineBudget(List<({double fromMs, double speed})> slots, int horizon)
    : free = slots
          .fold<double>(
            0,
            (double ms, ({double fromMs, double speed}) slot) =>
                ms + math.max(0, horizon - slot.fromMs) / slot.speed,
          )
          .floor();
  int free;
  final Map<_CloudLoad, int> used = <_CloudLoad, int>{};
}

/// What a weight takes (SchedNode.speed) when [slots] share it, each as much
/// as it gets done in the same time; null: there is none.
double? _sharedSpeed(List<_SlotFrom> slots) {
  if (slots.isEmpty) return null;
  double rate = 0;
  for (final _SlotFrom s in slots) {
    rate += 1 / s.speed;
  }
  return slots.length / rate;
}

/// Is there a feasible allocation by then? A single unrestricted unit must
/// not make all other units runnable everywhere. Move earlier allocations
/// along alternating paths when two kinds of work need the same machine.
/// Only aggregates of equivalent units enter this calculation, never paths
/// or individual tests. Actual indivisible batches are still cut by _Round.
bool _fitsByDeadline(Map<_CloudLoad, List<_MachineBudget>> choices) {
  final Set<_MachineBudget> all = choices.values
      .expand((List<_MachineBudget> b) => b)
      .toSet();
  final int needed = choices.keys.fold<int>(
    0,
    (int ms, _CloudLoad g) => ms + g.ms,
  );
  if (all.fold<int>(0, (int ms, _MachineBudget b) => ms + b.free) < needed) {
    return false;
  }
  if (choices.values.every(
    (List<_MachineBudget> b) => b.length == all.length,
  )) {
    return true;
  }
  final List<_CloudLoad> loads = choices.keys.toList()
    ..sort(
      (_CloudLoad a, _CloudLoad b) =>
          choices[a]!.length.compareTo(choices[b]!.length),
    );
  int assign(_CloudLoad load, int need, Set<_MachineBudget> seen) {
    int left = need;
    for (final _MachineBudget b in choices[load]!) {
      if (!seen.add(b)) continue;
      if (left > b.free) {
        for (final _CloudLoad old in b.used.keys.toList()) {
          final int used = b.used[old]!;
          if (old == load || used == 0) continue;
          final int move = assign(old, math.min(left - b.free, used), seen);
          b.used[old] = used - move;
          b.free += move;
          if (b.free >= left) break;
        }
      }
      final int take = math.min(left, b.free);
      if (take > 0) {
        b.free -= take;
        b.used[load] = (b.used[load] ?? 0) + take;
        left -= take;
      }
      if (left == 0) break;
    }
    return need - left;
  }

  for (final _CloudLoad load in loads) {
    int left = load.ms;
    while (left > 0) {
      final int got = assign(load, left, <_MachineBudget>{});
      if (got == 0) return false;
      left -= got;
    }
  }
  return true;
}

int _arrivalCostMs(SchedJob job, SchedNode node) =>
    job.kind == SchedJobKind.guest
    ? _prepareMs(job, node, 0, null)
    : schedFreshPrepareMs(node) + (node.overheadMs ?? 0);

_Run _runOf(SchedRunning r, int nowUs) => _Run(
  job: r.job,
  node: r.node,
  slot: r.slot,
  light: r.light,
  memMb: r.memMb,
  endUs: schedExpectedEndUs(r, nowUs),
  readyUs: schedExpectedReadyUs(r, nowUs),
  worktreeExclusive: r.worktreeExclusive,
  guest: r.guest,
);

/// From when on each slot of [node] that [jobs]' work can really have works on
/// [commit]'s tests: after what it runs now, or once it is ready. A slot
/// somebody outside the scheduler holds is not theirs, and on this machine a
/// worktree runs one job at a time ([_slotBar]): jobs of one worktree have one
/// slot between them, however many are free, and it from when what that
/// worktree runs now is over -- unless one has tests for its platform, which
/// go on in checkouts of their own ([_copyBar]). Nor is a slot more than the node's memory can
/// take beside the others, by what the job with the most to do books there:
/// 2026-12-25 neither of the owner's machines with two slots ever ran two
/// batches of the app at once, and both slots were counted.
List<({double fromMs, double speed})> _slotsFrom(
  SchedNode node,
  List<_Run> runs,
  int nowUs,
  String? commit,
  Iterable<SchedJob> jobs, {
  SchedJob? prepareFor,
  int? arrivingMs,
}) {
  if (jobs.isEmpty) return const <({double fromMs, double speed})>[];
  final SchedJob job = prepareFor ?? jobs.first;
  final bool guest = job.kind == SchedJobKind.guest;
  // Only reclaimable bookings are part of the shared work. In particular,
  // the slot holding a guest stays taken until its entire command ends.
  double leftMs(_Run r) =>
      math.max(0, (r.guest || guest ? r.endUs : r.readyUs ?? r.endUs) - nowUs) /
      1000.0;
  final double overhead = guest ? 0 : (node.overheadMs ?? 0).toDouble();
  final List<double> running = <double>[];
  final List<double> free = <double>[];
  for (int i = 0; i < node.slots; i++) {
    if (node.busySlots.contains(i)) continue;
    final _Run? r = runs
        .where((_Run r) => r.node == node.name && !r.light && r.slot == i)
        .lastOrNull;
    if (r == null) {
      free.add(
        arrivingMs == null
            ? overhead + _prepareMs(job, node, i, commit)
            : (arrivingMs + _arrivalCostMs(job, node)).toDouble(),
      );
    } else {
      running.add(
        overhead + leftMs(r) + (guest ? _prepareMs(job, node, i, commit) : 0),
      );
    }
  }
  // Which of those that run nothing of ours they hold is not known, nor
  // until when.
  free.sort();
  final int ours = math.max(0, free.length - node.foreignSlots);
  final int needMb = jobs
      .reduce(
        (SchedJob a, SchedJob b) =>
            _weightOf(b.pending) > _weightOf(a.pending) ? b : a,
      )
      .bookMbOn(node);
  int fit(int bookedMb) {
    if (node.memRoomOrBudgetMb == null) return node.slots;
    int n = 0;
    while (n < node.slots &&
        schedBudgetFits(
          node,
          bookedMb: bookedMb + n * needMb,
          needMb: needMb,
          reservedMb: 0,
        )) {
      n++;
    }
    return n;
  }

  final int now = fit(
    runs
        .where((_Run r) => r.node == node.name)
        .fold<int>(0, (int mb, _Run r) => mb + r.memMb),
  );
  final List<double> from = (<double>[
    ...running,
    ...free.take(math.min(ours, now)),
  ]..sort()).take(math.max(1, fit(0))).toList();
  if (guest && node.guestMost != null) {
    // A free regular slot may still have to wait for a guest permit.
    final int most = node.guestMost!;
    final List<double> permits = <double>[
      for (final _Run r in runs)
        if (r.node == node.name && r.guest && !r.light) leftMs(r),
    ]..sort();
    final int open = math.max(0, most - permits.length);
    if (from.length > most) from.length = most;
    for (int i = open; i < from.length; i++) {
      from[i] = math.max(from[i], permits[i - open]);
    }
  }
  final Set<SchedWorktree?> worktrees = <SchedWorktree?>{
    for (final SchedJob j in jobs)
      if (_nodeBar(j, node, now: true) == null)
        j.worktreeExclusive ??
            (j.pending.any((SchedUnit u) => u.platforms != null)
                ? null
                : j.localCopies),
  };
  if (!node.local || worktrees.contains(null)) {
    return <({double fromMs, double speed})>[
      for (final double ms in from) (fromMs: ms, speed: node.speed),
    ];
  }
  final List<double> after = <double>[
    for (final SchedWorktree? w in worktrees)
      runs
          .where((_Run r) => r.node == node.name && r.worktreeExclusive == w)
          .fold<double>(
            0,
            (double ms, _Run r) => math.max(ms, overhead + leftMs(r)),
          ),
  ]..sort();
  return <({double fromMs, double speed})>[
    for (int i = 0; i < after.length && i < from.length; i++)
      (fromMs: math.max(after[i], from[i]), speed: node.speed),
  ];
}

/// Why [job] leaves [node] out by its own scope (its nodes, local / remote
/// allowed).
String? _scopeBar(SchedJob job, SchedNode node) {
  final Set<String>? only = job.nodes;
  if (only != null && !only.contains(node.name)) return 'not in job nodes';
  if (node.local && !job.localAllowed) return 'local not allowed';
  if (!node.local && !job.remoteAllowed) {
    return job.remoteWhy ?? 'remote not allowed';
  }
  if (node.cloud &&
      !job.cloudProviders.contains(SchedCloudProvider.ofNode(node.name))) {
    return 'a cloud machine, and a commit status may come of this job';
  }
  if (!node.local && !node.cloud && job.kind == SchedJobKind.guest) {
    return 'work of another repository goes to cloud machines only';
  }
  if (node.cloud &&
      job.kind == SchedJobKind.analyze &&
      job.memScope == kDistAppPackage) {
    return 'not on a cloud machine: $kSchedCloudWholeAnalyze';
  }
  return null;
}

/// Why [node] cannot run any batch of [job] by memory: one batch books more
/// there ([SchedJob.memMbOn]) than the node's whole budget, its limit (a
/// remote node's: schedRemoteLimitMb, its share of the RAM held to the RAM
/// less what the machine keeps free, the most its worker could ever
/// admit). Null when it fits or the node's RAM is unknown. The one
/// structural feasibility rule by memory, for every kind of job and every
/// node, this machine included; what a worker finds short at run time
/// (SchedJob.memShortWhy) only makes the node unavailable to that job for
/// a while.
String? _memoryLimitBar(SchedJob job, SchedNode node) {
  if (_startsAtOnce(job, node)) return null;
  final int? budget = node.memBudgetMb;
  if (budget == null) return null;
  final int need = job.memMbOn(node);
  if (need <= budget) return null;
  return 'its limit $budget MB < the $need MB this needs';
}

/// Why [node] lacks what [unit] itself needs (platform, capabilities), or its
/// owner keeps it for other units ([SchedNode.ownPlatformOnly]).
String? _unitNeedsBar(
  SchedUnit unit,
  SchedNode node, {
  required Set<String> guestTools,
}) {
  if (node.cloud) {
    final String? unfit = kSchedCloudUnfit[unit.path];
    if (unfit != null) return 'not on a cloud machine: $unfit';
  }
  final Set<DistPlatform>? ps = unit.platforms;
  if (ps != null && !ps.contains(node.platform)) {
    return 'platform ${node.platform.name}';
  }
  if (node.ownPlatformOnly && (ps == null || ps.length > 1)) {
    return 'its owner keeps it for what only ${node.platform.name} can run';
  }
  // The guest reproduction's tools are checked by _nodeBar against
  // dedicated probes. Only other requirements apply to the original
  // command as well (e.g. ctest here does not need make or a compiler).
  final Set<String> lacking = distLacking(
    guestTools.isEmpty
        ? unit.capabilities
        : unit.capabilities.difference(guestTools),
    has: node.capabilities,
    platform: node.platform,
  );
  if (lacking.isNotEmpty) return 'missing ${lacking.join(',')}';
  return null;
}

/// Why [node] cannot take [unit] of [job] at all.
String? _unitBar(
  SchedJob job,
  SchedUnit unit,
  SchedNode node, {
  bool avoid = true,
}) {
  final String? needs = _unitNeedsBar(unit, node, guestTools: job.guestTools);
  if (needs != null) return needs;
  if (avoid && (job.avoid[node.name]?.contains(unit.id) ?? false)) {
    return 'avoided (failed it there)';
  }
  return null;
}

/// Why this machine leaves [unit] of [job] to the cloud machines: they are
/// there so that it is not worn down by what can run elsewhere, and a price
/// alone does not keep a free slot from taking the next batch.
///
///  - An assisted unit ([SchedJob.assistHosted]) waits for one even while
///    none is up: nobody waits for it here, and the hosted shard it stands in
///    for starts sooner or later.
///  - Any other job of tests runs here until one is up, and keeps its last
///    [kSchedCloudSpareMs]. One with [kSchedCloudWaitMs] or more left waits
///    for a machine that is coming ([SchedNode.coming]).
///  - So does an analyze of directories of the app ([SchedJob.analyzesTrees]);
///    any other analyze goes by price.
///
/// Null when no cloud machine could take the unit (its platform, a program it
/// needs, it failed there).
String? _sparedBar(
  SchedJob job,
  SchedUnit unit,
  SchedNode node,
  List<SchedNode> nodes,
  int left,
) {
  if (!node.local || !job.cloudOk) return null;
  final bool waits;
  switch (job.kind) {
    case SchedJobKind.test:
      if (!job.assistHosted && left <= kSchedCloudSpareMs) return null;
      waits = left >= kSchedCloudWaitMs;
    case SchedJobKind.analyze:
      if (!job.analyzesTrees) return null;
      waits = true;
    case SchedJobKind.itest ||
        SchedJobKind.build ||
        SchedJobKind.native ||
        SchedJobKind.guest ||
        SchedJobKind.other:
      return null;
  }
  for (final SchedNode n in nodes) {
    if (n.cloud &&
        (job.assistHosted || (waits && n.coming && !n.healthy)
            ? schedWouldTake(job, unit, n, nodes: nodes)
            : n.healthy && _canTake(job, unit, n))) {
      return 'left to ${n.name}, a cloud machine';
    }
  }
  return null;
}

/// The worktree a local task holds while it runs: [exclusive], its job's
/// SchedJob.worktreeExclusive; for a job with [copies] (SchedJob.localCopies)
/// that worktree while no other task holds it ([held]: what the local tasks
/// running now hold), else none -- it runs in a checkout of its own.
SchedWorktree? schedWorktreeHeld(
  SchedWorktree? exclusive,
  SchedWorktree? copies,
  Iterable<SchedWorktree?> held,
) => exclusive ?? (copies != null && !held.contains(copies) ? copies : null);

/// Whether a batch of [job] on [node] now would run in a checkout of its own.
bool _inCopy(SchedJob job, SchedNode node, List<_Run> runs) {
  final SchedWorktree? w = job.localCopies;
  return w != null &&
      node.local &&
      runs.any((_Run r) => r.node == node.name && r.worktreeExclusive == w);
}

/// Why a batch in a checkout of its own ([_inCopy]) leaves [unit] of [job]
/// to another machine: such batches are for what waits for this machine
/// alone, not to have it do more of what the others can. A unit of some
/// platforms only (few machines have it) is left to one with a free slot; any
/// other to every one that may take it, busy or not. Null when none could.
String? _copyBar(
  SchedJob job,
  SchedUnit unit,
  List<_Run> runs,
  List<SchedNode> nodes,
) {
  for (final SchedNode n in nodes) {
    if (n.local ||
        _nodeBar(job, n, now: true) != null ||
        _unitBar(job, unit, n) != null) {
      continue;
    }
    if (unit.platforms == null || _slotBar(job, n, runs, 0) == null) {
      return 'this worktree already has a run going; left to ${n.name}';
    }
  }
  return null;
}

/// A task occupying a slot: running now or placed earlier in this round.
class _Run {
  _Run({
    required this.job,
    required this.node,
    required this.slot,
    required this.light,
    required this.memMb,
    required this.endUs,
    required this.worktreeExclusive,
    this.readyUs,
    this.guest = false,
  });

  /// Of a guest job ([SchedNode.guestMost]).
  final bool guest;

  final String job;
  final String node;
  final int slot;
  final bool light;
  final int memMb;
  final int endUs;
  final SchedWorktree? worktreeExclusive;

  /// When its slot is ready, while it is getting there: its units are still
  /// anybody's ([_JobState.held]).
  final int? readyUs;
}

/// Native work on this machine never waits: compiles were always free to run
/// side by side and stay so. The scheduler knows of them -- what they book
/// counts against what queues ([_slotBar]), they are in --status, and they
/// end with their caller -- but it is no gate for them.
bool _startsAtOnce(SchedJob job, SchedNode node) =>
    node.local && job.kind == SchedJobKind.native;

/// What work competes for on [node] (sched_share.dart): its slots, or
/// ([light]) the lanes of an analyze, which no build can have.
String _placeOf(String node, {bool light = false}) =>
    light ? '$node$kSchedLightPlace' : node;

/// How the place of a machine's light lanes is told from that of its slots.
const String kSchedLightPlace = ' light';

/// Where [r] keeps others out; null: nowhere, native work here has a place of
/// its own ([_startsAtOnce]).
String? _placeOfRun(SchedRunning r) => r.light && r.slot >= kNativeSlotBase
    ? null
    : _placeOf(r.node, light: r.light);

/// A free slot a job may take.
typedef _Slot = ({int slot, bool light});

/// Why [job] gets no slot on [node] given [runs] (keeping [reservedMb] of
/// its memory for others), or null when [_slotFor] has one: a
/// worktree-exclusive run of the same worktree is on this machine, the
/// booking does not fit next to what runs there, or every slot is taken.
/// A job past the node's limit never gets here ([_memoryLimitBar]); what it
/// books is held to the node's room ([SchedJob.bookMbOn]), so with nothing
/// else booked there it always fits and a memory wait here is only ever
/// for other work to end (BUG-6031).
({SchedWaitKind kind, String why})? _slotBar(
  SchedJob job,
  SchedNode node,
  List<_Run> runs,
  int reservedMb,
) {
  if (_startsAtOnce(job, node)) return null;
  final Set<int> regular = <int>{};
  final Set<int> lanes = <int>{};
  int booked = 0;
  for (final _Run r in runs) {
    if (r.node == node.name) {
      (r.light ? lanes : regular).add(r.slot);
      booked += r.memMb;
    }
  }
  final SchedWorktree? wx = job.worktreeExclusive;
  if (node.local && wx != null) {
    for (final _Run r in runs) {
      if (r.node == node.name && r.worktreeExclusive == wx) {
        return (
          kind: SchedWaitKind.worktree,
          why: 'this worktree already has a run going',
        );
      }
    }
  }
  final bool lane =
      job.light &&
      node.local &&
      <int>[
        for (int i = 0; i < node.lightSlots; i++) kLightSlotBase + i,
      ].any((int l) => !lanes.contains(l) && !node.foreignLanes.contains(l));
  final Set<int> busy = node.busySlots;
  final int free =
      node.slots -
      node.foreignSlots -
      regular.length -
      busy.where((int i) => !regular.contains(i)).length;
  if (!lane && free <= 0) {
    return (kind: SchedWaitKind.slots, why: 'all ${node.slots} slots busy');
  }
  final int? most = node.guestMost;
  if (!lane &&
      most != null &&
      job.kind == SchedJobKind.guest &&
      runs
              .where((_Run r) => r.node == node.name && r.guest && !r.light)
              .length >=
          most) {
    return (
      kind: SchedWaitKind.slots,
      why: '$most run(s) of other repositories going here, the most at once',
    );
  }
  final int? budget = node.memRoomOrBudgetMb;
  final int need = job.bookMbOn(node);
  if (budget != null &&
      !schedBudgetFits(
        node,
        bookedMb: booked,
        needMb: need,
        reservedMb: reservedMb,
      )) {
    final int taken = booked + node.foreignBookedMb;
    return (
      kind: SchedWaitKind.memory,
      why:
          '$taken/$budget MB booked, needs $need MB'
          '${reservedMb > 0 ? ' ($reservedMb MB held for a job ahead of it)' : ''}',
    );
  }
  return null;
}

/// Whether a batch booking [needMb] fits [node]'s budget next to the
/// [bookedMb] this scheduler's tasks book there, what others booked there
/// ([SchedNode.foreignBookedMb]) and [reservedMb] held for a job waiting
/// longer. A node without a budget (RAM unknown) always fits. The one
/// budget rule: the policy's slot choice and the daemon's last check before
/// starting a local task (sched_daemon.dart _fitsBudget) both ask this.
/// Slots someone else holds on a remote node carry memory nobody here
/// booked: the node's worker admits by what the machine really has
/// (worker_proc.sh wp_mem_admit). A remote node's budget here is held to
/// its room (SchedNode.memRoomOrBudgetMb): what its worker admits with no
/// fushi work there, which already counts this scheduler's own work there
/// as free, so the bookings of that work are summed against it.
bool schedBudgetFits(
  SchedNode node, {
  required int bookedMb,
  required int needMb,
  int reservedMb = 0,
}) {
  final int? budget = node.memRoomOrBudgetMb;
  return budget == null ||
      bookedMb + node.foreignBookedMb + needMb <= budget - reservedMb;
}

/// The slot [job] would take on [node] given [runs], or null when
/// [_slotBar] says why none.
_Slot? _slotFor(
  SchedJob job,
  SchedNode node,
  List<_Run> runs,
  int reservedMb,
  String? commit,
) {
  if (_slotBar(job, node, runs, reservedMb) != null) return null;
  final Set<int> regular = <int>{};
  final Set<int> lanes = <int>{};
  for (final _Run r in runs) {
    if (r.node == node.name) (r.light ? lanes : regular).add(r.slot);
  }
  if (_startsAtOnce(job, node)) {
    int i = kNativeSlotBase;
    while (lanes.contains(i) || node.foreignLanes.contains(i)) {
      i++;
    }
    return (slot: i, light: true);
  }
  if (job.light && node.local) {
    for (int i = 0; i < node.lightSlots; i++) {
      final int lane = kLightSlotBase + i;
      if (!lanes.contains(lane) && !node.foreignLanes.contains(lane)) {
        return (slot: lane, light: true);
      }
    }
  }
  final Set<int> busy = node.busySlots;
  int? first;
  for (int i = 0; i < node.slots; i++) {
    if (regular.contains(i) || busy.contains(i)) continue;
    if (!node.local && commit != null && node.warm[i] == commit) {
      return (slot: i, light: false);
    }
    first ??= i;
  }
  return first == null ? null : (slot: first, light: false);
}

/// When [workMs] of weight is done by [slots], each working from its `fromMs`
/// on at its speed; infinite without any.
double _drainMs(double workMs, List<({double fromMs, double speed})> slots) {
  final List<({double fromMs, double speed})> order =
      List<({double fromMs, double speed})>.of(slots)..sort(
        (
          ({double fromMs, double speed}) a,
          ({double fromMs, double speed}) b,
        ) => a.fromMs.compareTo(b.fromMs),
      );
  double left = workMs;
  double rate = 0;
  for (int i = 0; i < order.length; i++) {
    rate += 1 / order[i].speed;
    final double next = i + 1 < order.length
        ? order[i + 1].fromMs
        : double.infinity;
    final double span = next - order[i].fromMs;
    if (left <= span * rate) return order[i].fromMs + left / rate;
    left -= span * rate;
  }
  return double.infinity;
}

int _weightOf(List<SchedUnit> units) =>
    units.fold<int>(0, (int s, SchedUnit u) => s + u.weightMs);

/// A measured [DistSpeed] of exactly [factor] (SchedNode.speed is already
/// the measured average, so the probe cap does not apply).
DistSpeed _speedOf(double factor) =>
    DistSpeed(prior: factor)
      ..record(wallMs: (factor * 1000000).round(), weightMs: 1000000);

/// The next batch of [job] for [node] out of [eligible] (not empty):
/// dist_plan's guided self-scheduling budget and DistSuiteQueue's cut.
List<SchedUnit> _cut(
  SchedJob job,
  List<SchedUnit> eligible,
  SchedNode node,
  double otherSpeedSum,
  List<SchedNode> nodes,
  double drainMs, {
  int heldMs = 0,
}) {
  if (!_splits(job.kind)) return <SchedUnit>[eligible.first];
  // A node on trial after a quarantine gets one unit, the units only some
  // nodes may run last: what it holds if it fails again is one suite that
  // another node can take.
  if (node.trialOnly) {
    return <SchedUnit>[
      eligible.firstWhere(
        (SchedUnit u) => !u.pinned,
        orElse: () => eligible.first,
      ),
    ];
  }
  // No more heavy suites than the batch's ceiling there holds
  // (schedMemHeavyMost): the rest wait for the next batches.
  final int heavyMost = schedMemHeavyMost(_batchCeilingMb(job, node));
  final List<SchedUnit> pool = _heavyHeld(eligible, heavyMost);
  // Splitting a short tail pinned to a single remote slot cannot expose
  // parallelism. Count even busy alternatives, so a temporary lack of slots
  // cannot make a shared suite exclusive. Keep the normal wall-time cap.
  final int remaining = _weightOf(eligible);
  final bool exclusive =
      job.kind == SchedJobKind.test &&
      !node.local &&
      node.slots == 1 &&
      pool.length > 1 &&
      remaining <= kDistProbeWall.inMilliseconds &&
      remaining * node.speed <= kDistMaxBatchWall.inMilliseconds &&
      pool.every((SchedUnit u) => u.pinned) &&
      !nodes.any(
        (SchedNode other) =>
            other.name != node.name &&
            _nodeBar(job, other, now: false) == null &&
            pool.any((SchedUnit u) => _unitBar(job, u, other) == null),
      );
  // A foreground request arriving mid-batch must wait for it to finish. Keep
  // assisted work at probe size even on warm nodes.
  final Duration maxWall = job.assistHosted
      ? kDistProbeWall
      : kDistMaxBatchWall;
  final Duration floor = schedBatchFloor(node, drainMs);
  final int budget = exclusive
      ? remaining
      : distChunkBudgetMs(
          // What slots that are not ready have booked is there to be had too.
          remainingEligibleMs: remaining + heldMs,
          speed: _speedOf(node.speed),
          minWall: floor < maxWall ? floor : maxWall,
          maxWall: maxWall,
          liveSpeedSum: otherSpeedSum + 1 / node.speed,
        );
  final Map<DistUnit, SchedUnit> back = Map<DistUnit, SchedUnit>.identity();
  for (final SchedUnit u in pool) {
    back[DistUnit(
          path: u.path,
          weightMs: u.weightMs,
          capabilities: u.pinned ? const <String>{'pinned'} : const <String>{},
        )] =
        u;
  }
  final DistBatch batch = DistSuiteQueue(
    back.keys,
  ).take(eligible: (DistUnit _) => true, budgetMs: budget)!;
  final List<SchedUnit> units = <SchedUnit>[
    for (final DistUnit d in batch.units) back[d]!,
  ];
  final int? most = job.memShortUnits[node.name];
  if (most == null) return units;
  if (job.isolateHeavy.contains(node.name)) {
    // Keep the queue's pinned-first order. Never mix a heavy probe
    // with ordinary work, or inflate the time- and size-bounded cut.
    if (units.first.memHeavy) return [units.first];
    return units.take(most).takeWhile((unit) => !unit.memHeavy).toList();
  }
  // Its worker refused a bigger batch of this job for memory: what fits,
  // the units only some nodes may run first (SchedJob.memShortUnits).
  return _heavyHeld(<SchedUnit>[
    ...pool.where((SchedUnit u) => u.pinned),
    ...units.where((SchedUnit u) => !u.pinned),
  ], heavyMost).take(most).toList();
}

/// The ceiling a batch of [job] runs under on [node]: the kind's, held to
/// the node's budget (sched_model.dart schedRemoteCapMb, whose limit the
/// budget is; this machine: its budget too).
int _batchCeilingMb(SchedJob job, SchedNode node) {
  final int? budget = node.memBudgetMb;
  return budget != null && budget < job.capMb ? budget : job.capMb;
}

/// [units] in order, without the [SchedUnit.memHeavy] ones past the first
/// [most].
List<SchedUnit> _heavyHeld(List<SchedUnit> units, int most) {
  int heavy = 0;
  return <SchedUnit>[
    for (final SchedUnit u in units)
      if (!u.memHeavy || ++heavy <= most) u,
  ];
}

// ---------------------------------------------------------------------------
// One placement round.

class _JobState {
  _JobState(this.job)
    : pending = <SchedUnit>[...job.pending],
      batches = job.running - job.runningSpeculative;

  final SchedJob job;
  List<SchedUnit> pending;

  /// What tasks of it whose slots are still getting ready have booked, by
  /// task.
  Map<String, List<SchedUnit>> held = <String, List<SchedUnit>>{};

  /// Non-speculative batches running, this round's included.
  int batches;

  /// 1 / speed of each node slot running a non-speculative batch of it.
  double speedSum = 0;

  /// The nodes it keeps the memory of a batch free on for itself.
  final Set<String> holds = <String>{};

  /// A quick job that goes before the gate: until, in this round, no node of
  /// which its share is left could start it.
  late bool ahead = job.quick;

  /// The same of an urgent job, which goes before everybody. One that no
  /// longer does goes after the ordinary ones, unless it is a quick one.
  late bool first = urgent;

  bool get urgent => job.priority == SchedPriority.urgent;

  /// Its place among the classes now ([schedServiceRank]).
  int get rank => rankWith(first: first, ahead: ahead);

  /// Of a job that as an urgent one may still go [first] and whose share as a
  /// quick one lasts ([ahead]), or not; a quick one is then between the gate
  /// and the rest.
  int rankWith({required bool first, required bool ahead}) {
    if (job.quick && !ahead && !(urgent && first)) return 1;
    return schedServiceRank(
      job.priority,
      job.assistHosted,
      quick: job.quick,
      urgentSpent: !first,
    );
  }

  // The hold-back threshold uses the snapshot, not the progressively
  // shrinking list. Sum it once per job rather than once per unit.
  late final int originalMs = _weightOf(job.pending);
  int get pendingMs => _weightOf(pending);

  /// All of it that no slot has begun.
  int get unbegunMs => held.values.fold(
    pendingMs,
    (int s, List<SchedUnit> u) => s + _weightOf(u),
  );
}

class _Choice {
  _Choice({
    required this.node,
    required this.slot,
    required this.units,
    required this.estMs,
    required this.score,
  });

  final SchedNode node;
  final _Slot slot;
  final List<SchedUnit> units;
  final int estMs;

  /// The batch's cost ([_Round._cost]) per weight ms: comparable across
  /// nodes whose batches are cut to different sizes. A speculative copy's:
  /// the cost itself (the same units everywhere).
  final double score;
}

class _Round {
  _Round(
    this.world,
    this.extras, {
    this.guestWarm = const <String, Set<String>>{},
    bool reserve = true,
  }) : runs = <_Run>[
         for (final SchedRunning r in world.running) _runOf(r, world.nowUs),
       ],
       states = <_JobState>[for (final SchedJob j in world.jobs) _JobState(j)] {
    final Map<String, double> speedOf = <String, double>{
      for (final SchedNode n in world.nodes) n.name: n.speed,
    };
    final Map<String, _JobState> byId = <String, _JobState>{
      for (final _JobState s in states) s.job.id: s,
    };
    for (final SchedRunning r in world.running) {
      final _JobState? s = byId[r.job];
      final double? sp = speedOf[r.node];
      if (s != null && sp != null && r.duplicateOf == null) {
        s.speedSum += 1 / sp;
        if (r.preparing case final SchedPreparing p) s.held[r.task] = p.units;
      }
    }
    urgent = settled(extras.urgent, world.running);
    if (reserve) _reserve();
  }

  /// Who keeps memory free, and where ([_JobState.holds]).
  void _reserve() {
    final int after = kSchedReserveAfter.inMicroseconds;
    _reserveHere();
    // Then what gets nothing at all, the first in line first.
    final List<_JobState> open = <_JobState>[
      for (final _JobState s in states)
        if (s.pending.isNotEmpty &&
            s.batches == 0 &&
            (s.job.quick ||
                s.job.priority == SchedPriority.gate ||
                (s.urgent && mayGoFirst(s, here: false)) ||
                world.nowUs - s.job.submittedUs > after))
          s,
    ]..sort(_fairOrder);
    for (final _JobState s in open) {
      final SchedNode? n = waitsFor(s);
      if (n != null) s.holds.add(n.name);
    }
  }

  /// This machine's part of it. Once more after every start here: whom memory
  /// keeps off only since then holds against those behind him in this round,
  /// as he would in the next. When every slot came free at the same moment, a
  /// gate that an urgent batch had just taken the room of held nothing, and a
  /// small ordinary one took the rest, round after round.
  void _reserveHere() {
    final int after = kSchedReserveAfter.inMicroseconds;
    for (final _JobState s in states) {
      if (s.pending.isEmpty) continue;
      final int? since = s.job.blockedSinceUs;
      final bool waited = since != null && world.nowUs - since > after;
      if (switch (s.job.priority) {
        SchedPriority.gate => memoryBlockedHere(s),
        SchedPriority.urgent =>
          waited || (memoryBlockedHere(s) && mayGoFirst(s, here: true)),
        SchedPriority.normal => waited,
      }) {
        s.holds.addAll(<String>[
          for (final SchedNode n in world.nodes)
            if (n.local) n.name,
        ]);
      }
    }
  }

  /// The node [s], which gets no slot now, would get one on first if nobody
  /// else took what comes free there; null when it gets one now. Memory it
  /// waits for must be kept free: on a machine of two slots with room for one
  /// analyze, or two test batches, each batch that ended was followed by the
  /// next one, and analyzes waited 10 minutes and more (2026-12-25). This
  /// machine's is a quick job's to claim only: [schedBlockedSince] is the
  /// others' rule for it.
  SchedNode? waitsFor(_JobState s) {
    final _Choice? c = best(s);
    if (c != null) return heldBackFor(s, c);
    SchedNode? top;
    int topUs = 0;
    for (final SchedNode n in world.nodes) {
      if (n.local && !s.job.quick) continue;
      if (_nodeBar(s.job, n, now: true) != null || !firstOn(s, n)) continue;
      final List<SchedUnit> eligible = eligibleOn(s, n);
      if (eligible.isEmpty) continue;
      final ({int freeUs, _Slot slot})? free = freeOn(s, n);
      if (free == null) continue;
      final int endUs =
          free.freeUs +
          _estMs(
                s.job,
                eligible.first.weightMs,
                n,
                free.slot.slot,
                extras.jobCommit[s.job.id],
              ) *
              1000;
      if (top == null || endUs < topUs) {
        top = n;
        topUs = endUs;
      }
    }
    return top;
  }

  /// When, and which, slot of [node] comes free for [s] as what runs there
  /// ends one by one by its estimates; null when it has one now or never
  /// would (what others hold there stays taken).
  ({int freeUs, _Slot slot})? freeOn(_JobState s, SchedNode node) {
    final String? commit = extras.jobCommit[s.job.id];
    final int reserved = reservedOn(node, s);
    if (_slotFor(s.job, node, runs, reserved, commit) != null) return null;
    final List<_Run> left = <_Run>[...runs];
    final List<_Run> there = <_Run>[
      for (final _Run r in runs)
        if (r.node == node.name) r,
    ]..sort((_Run a, _Run b) => a.endUs.compareTo(b.endUs));
    for (final _Run r in there) {
      left.remove(r);
      final _Slot? slot = _slotFor(s.job, node, left, reserved, commit);
      if (slot != null) {
        return (freeUs: math.max(r.endUs, world.nowUs), slot: slot);
      }
    }
    return null;
  }

  /// [s]'s place among the classes on [node]: an urgent or a quick job's is
  /// the first where it may still go first, though it got nothing in this
  /// round ([_JobState.first], [_JobState.ahead]).
  int rankOn(_JobState s, SchedNode node) =>
      s.rankWith(first: leads(s, node), ahead: quickLeft[node.local]! > 0);

  /// Whether no job of a higher class waits for [node]: what comes free there
  /// is that one's.
  bool firstOn(_JobState s, SchedNode node) => !states.any(
    (_JobState o) =>
        !identical(o, s) &&
        o.pending.isNotEmpty &&
        rankOn(o, node) > rankOn(s, node) &&
        _nodeBar(o.job, node, now: true) == null &&
        eligibleOn(o, node).isNotEmpty,
  );

  /// Whether this machine's memory, and nothing else, keeps [s] off it now:
  /// it may run here, a unit of it is eligible, a slot is free, and what
  /// is booked leaves no room for one batch of it (no reservation counted:
  /// what really runs). A gate job reserves on that alone; a normal one
  /// only once the daemon's clock ([schedBlockedSince]) has run past
  /// [kSchedReserveAfter].
  bool memoryBlockedHere(_JobState s) {
    for (final SchedNode n in world.nodes) {
      if (!n.local) continue;
      if (_nodeBar(s.job, n, now: true) != null) return false;
      if (eligibleOn(s, n).isEmpty) return false;
      return _slotBar(s.job, n, runs, 0)?.kind == SchedWaitKind.memory;
    }
    return false;
  }

  final SchedWorld world;
  final SchedWorldExtras extras;
  final List<_Run> runs;
  final Map<String, Set<String>> guestWarm;

  List<SchedPlacement> place() {
    final List<SchedPlacement> out = <SchedPlacement>[];
    placeFair(out);
    placeReclaimed(out);
    placeSpeculative(out);
    return out;
  }

  /// Wall ms of [weightMs] on [slot] of [node], cold prepare included.
  int _estMs(
    SchedJob job,
    int weightMs,
    SchedNode node,
    int slot,
    String? commit,
  ) =>
      (weightMs * node.speed).round() +
      _prepareMs(job, node, slot, commit, guestWarm: guestWarm[node.name]);

  /// What is left of the quick jobs' share, of this machine (true) and of
  /// the others.
  late final Map<bool, int> quickLeft = <bool, int>{
    true: extras.quickLeftHereMs,
    false: extras.quickLeftElsewhereMs,
  };

  /// What urgent work owes at the time of this round, before it starts any.
  late final SchedShare urgent;

  /// [from] now, with [running] and who waits as the round has left them.
  SchedShare settled(SchedShare from, Iterable<SchedRunning> running) {
    if (!from.owes && !states.any((_JobState s) => s.urgent)) {
      return kSchedUrgentNone;
    }
    _waiters.clear();
    final Map<String, SchedJob> jobs = <String, SchedJob>{
      for (final _JobState s in states)
        if (s.urgent) s.job.id: s.job,
    };
    return from.at(
      world.nowUs,
      runs: <SchedShareRun>[
        for (final SchedRunning r in running)
          if (_placeOfRun(r) case final String place)
            (
              task: r.task,
              place: place,
              first: jobs.containsKey(r.job),
              // A small one goes on as a small one.
              yields: !(jobs[r.job]?.quick ?? false),
              endUs: schedExpectedEndUs(r, world.nowUs),
              keeps: jobs.containsKey(r.job)
                  ? _keptBy(r, place)
                  : const <String>{},
            ),
      ],
      wanted: <String>{
        for (final SchedNode n in world.nodes)
          for (final bool light in _lanesOf(n))
            if (_waitersAt(n, light: light).now.isNotEmpty)
              _placeOf(n.name, light: light),
      },
      still: <String>{
        for (final SchedNode n in world.nodes)
          for (final bool light in _lanesOf(n))
            if (_waitersAt(n, light: light) case (
              now: final List<_JobState> now,
              later: true,
            ) when now.isEmpty)
              _placeOf(n.name, light: light),
      },
    );
  }

  static List<bool> _lanesOf(SchedNode n) => <bool>[false, if (n.local) true];

  /// The places where the running urgent [r], itself on [place], keeps
  /// somebody waiting: that one, and those where only memory lacks and would
  /// not without what urgent work has on the machine. Memory is the whole
  /// machine's: an urgent analyze in a light lane keeps a build out of a free
  /// slot as one in the slot would.
  Set<String> _keptBy(SchedRunning r, String place) {
    final Set<String> out = <String>{};
    for (final SchedNode n in world.nodes) {
      if (n.name != r.node) continue;
      for (final bool light in _lanesOf(n)) {
        final String p = _placeOf(n.name, light: light);
        final List<_JobState> waiters = _waitersAt(n, light: light).now;
        if (p == place
            ? waiters.isNotEmpty
            : _keptOut(waiters, n, light: light)) {
          out.add(p);
        }
      }
    }
    return out;
  }

  /// Whether one of [waiters], who wait for the slots of [node] or for its
  /// [light] lanes, does not get what is free there only for the memory urgent
  /// work has on the machine: of those who would without it, one after the
  /// other, some do not with it. Asked of all of them together, as between
  /// two batches there is room for a moment, which the next one takes. Not for
  /// the memory of native work, which nothing holds back ([_startsAtOnce]).
  bool _keptOut(
    List<_JobState> waiters,
    SchedNode node, {
    required bool light,
  }) {
    if (waiters.any((_JobState o) => _crowdedOut(o.job, node))) return true;
    int all = 0;
    int urgentMb = 0;
    final Set<int> taken = <int>{
      if (light) ...node.foreignLanes else ...node.busySlots,
    };
    for (final _Run r in runs) {
      if (r.node != node.name) continue;
      all += r.memMb;
      if (_urgentJobs.contains(r.job) && r.slot < kNativeSlotBase) {
        urgentMb += r.memMb;
      }
      if (r.light == light && r.slot < kNativeSlotBase) taken.add(r.slot);
    }
    if (urgentMb == 0) return false;
    final int free = light
        ? node.lightSlots - taken.length
        : node.slots - node.foreignSlots - taken.length;
    final List<_JobState> line = <_JobState>[...waiters]..sort(_fairOrder);
    List<_JobState> served(int booked) {
      final List<_JobState> out = <_JobState>[];
      final Set<SchedWorktree> held = <SchedWorktree>{
        for (final _Run r in runs)
          if (r.node == node.name) ?r.worktreeExclusive,
      };
      for (final _JobState o in line) {
        final SchedWorktree? w = node.local ? o.job.worktreeExclusive : null;
        final int most = w == null && _splits(o.job.kind)
            ? o.pending.length
            : 1;
        final int mb = o.job.bookMbOn(node);
        for (int i = 0; i < most && out.length < free; i++) {
          if (w != null && held.contains(w) ||
              !schedBudgetFits(node, bookedMb: booked, needMb: mb)) {
            break;
          }
          booked += mb;
          if (w != null) held.add(w);
          out.add(o);
        }
      }
      return out;
    }

    final List<_JobState> beside = served(all);
    return served(all - urgentMb).any((_JobState o) => !beside.remove(o));
  }

  late final Set<String> _urgentJobs = <String>{
    for (final _JobState s in states)
      if (s.urgent) s.job.id,
  };

  /// Whether [node]'s worker turned [job] down for memory while other work
  /// had some of it, and urgent work runs there: it has that room, or part.
  bool _crowdedOut(SchedJob job, SchedNode node) =>
      job.memShortWhy.containsKey(node.name) &&
      job.memShortCongested.contains(node.name) &&
      runs.any((_Run r) => r.node == node.name && _urgentJobs.contains(r.job));

  /// How many ms more urgent work may owe at each place, less what it was
  /// given ahead of others in this round.
  final Map<String, int> _urgentLeft = <String, int>{};
  int _leftAt(String place) =>
      _urgentLeft[place] ??= urgent.leftUs(place) ~/ 1000;

  /// The places of [node] where somebody waits whom urgent [s] could keep
  /// waiting by running there: his slot or lane, and, where memory is counted,
  /// what any of the machine's places needs of it.
  Iterable<String> contested(_JobState s, SchedNode node) sync* {
    for (final bool light in _lanesOf(node)) {
      if ((!light || s.job.light || node.memBudgetMb != null) &&
          _waitersAt(node, light: light).now.isNotEmpty) {
        yield _placeOf(node.name, light: light);
      }
    }
  }

  /// Whether urgent [s] goes before the others on [node]: it owes none of
  /// those too much who wait there. One place of the machine is enough, so
  /// that it neither has nor claims what another place waits for.
  bool leads(_JobState s, SchedNode node) =>
      s.urgent && contested(s, node).every((String p) => _leftAt(p) > 0);

  bool mayGoFirst(_JobState s, {required bool here}) =>
      world.nodes.any((SchedNode n) => n.local == here && leads(s, n));

  /// Whether urgent [s] waits and comes after the others wherever it could run.
  bool goesLast(_JobState s) {
    final List<SchedNode> on = <SchedNode>[
      for (final SchedNode n in world.nodes)
        if (_nodeBar(s.job, n, now: true) == null &&
            eligibleOn(s, n).isNotEmpty)
          n,
    ];
    return on.isNotEmpty && !on.any((SchedNode n) => leads(s, n));
  }

  final List<_JobState> states;

  /// Memory [s] must leave free on [node].
  int reservedOn(SchedNode node, _JobState s) =>
      math.max(_claimedOn(node, s), owedRoom(node, s));

  /// What the most demanding of those needs whom only memory that this
  /// scheduler's work has keeps off a place of [node] where urgent [s] owes
  /// them, whatever place that work is on. Without it small urgent batches
  /// would take what each one that ends leaves, one after the other, and what
  /// needs the room of two never start. Not of a small job, which past its
  /// turn is what any small one is; and not for somebody who waits for what
  /// others than this scheduler hold: he may wait for hours.
  int owedRoom(SchedNode node, _JobState s) {
    int most = 0;
    for (final _JobState o in _owedOn(node, s)) {
      if (_slotBar(o.job, node, runs, 0)?.kind == SchedWaitKind.memory &&
          freeOn(o, node) != null) {
        most = math.max(most, o.job.bookMbOn(node));
      }
    }
    return most;
  }

  /// Who waits where urgent [s], no small job, owes too much on [node].
  Iterable<_JobState> _owedOn(SchedNode node, _JobState s) sync* {
    if (!s.urgent || s.job.quick) return;
    for (final String place in contested(s, node)) {
      if (_leftAt(place) > 0) continue;
      yield* _waitersAt(node, light: place != node.name).now;
    }
  }

  /// What the reserving jobs that hold against [s] ([holdsAgainst]) hold on
  /// [node]. A job past the node's limit holds nothing: it can never run there.
  int _claimedOn(SchedNode node, _JobState s) {
    int sum = 0;
    for (final _JobState r in states) {
      if (!r.holds.contains(node.name) || identical(r, s)) continue;
      if (_memoryLimitBar(r.job, node) != null) continue;
      if (!holdsAgainst(r, s, node)) continue;
      sum += r.job.bookMbOn(node);
    }
    return sum;
  }

  /// Whether reserving [r]'s memory is kept free from [s]: [r] is of a
  /// higher class; or of the same one and [s] does not reserve, or reserved
  /// after it (gate: submitted later -- gates go in their order of arrival;
  /// the others: blocked later, [SchedJob.blockedSinceUs]). Never from a job of
  /// a higher class: the gate is not held off by an ordinary job's claim.
  bool holdsAgainst(_JobState r, _JobState s, SchedNode node) {
    final int byClass = rankOn(r, node).compareTo(rankOn(s, node));
    if (byClass != 0) return byClass > 0;
    if (!s.holds.contains(node.name)) return true;
    return _reservedBefore(r.job, s.job);
  }

  static bool _reservedBefore(SchedJob a, SchedJob b) {
    final int c = switch (a.priority) {
      SchedPriority.gate => a.submittedUs.compareTo(b.submittedUs),
      SchedPriority.urgent ||
      SchedPriority.normal => (a.blockedSinceUs ?? a.submittedUs).compareTo(
        b.blockedSinceUs ?? b.submittedUs,
      ),
    };
    return c != 0 ? c < 0 : a.id.compareTo(b.id) < 0;
  }

  List<SchedUnit> eligibleOn(_JobState s, SchedNode node) {
    final bool copy = _inCopy(s.job, node, runs);
    final List<SchedUnit> units = <SchedUnit>[
      for (final SchedUnit u in s.pending)
        if (_unitBar(s.job, u, node) == null &&
            _sparedBar(s.job, u, node, world.nodes, s.originalMs) == null &&
            (!copy || _copyBar(s.job, u, runs, world.nodes) == null))
          u,
    ];
    return copy && doneBefore(s, node, units) ? const <SchedUnit>[] : units;
  }

  /// Whether what already runs of [s]'s worktree on [node] is through with
  /// all there is for it here ([units] and the other jobs' of that worktree)
  /// before the checkout for [units] is ready and has run them: 2026-12-25 45
  /// suites took 122 s so, and 90 s one batch after the other.
  bool doneBefore(_JobState s, SchedNode node, List<SchedUnit> units) {
    final List<_JobState> sharing = <_JobState>[
      for (final _JobState o in states)
        if (o.job.localCopies == s.job.localCopies) o,
    ];
    final Set<String> jobs = <String>{
      for (final _JobState o in sharing) o.job.id,
    };
    int work = 0;
    for (final _JobState o in sharing) {
      for (final SchedUnit u in o.pending) {
        if (_unitBar(o.job, u, node) == null &&
            _copyBar(o.job, u, runs, world.nodes) == null) {
          work += u.weightMs;
        }
      }
    }
    return _drainMs(work.toDouble(), <({double fromMs, double speed})>[
          for (final _Run r in runs)
            if (r.node == node.name &&
                !r.light &&
                (jobs.contains(r.job) ||
                    r.worktreeExclusive == s.job.localCopies))
              (
                fromMs: math.max(0, r.endUs - world.nowUs) / 1000,
                speed: node.speed,
              ),
        ]) <=
        s.job.copyPrepareMs + kSchedColdPrepareMs;
  }

  /// How long all pending work takes from now on when the slots that may run
  /// [s] share it, each from the end of what it runs now: a batch on [here]
  /// longer than that would be what the rest waits for. Another job's work
  /// counts when it may run on [here]: its nodes then have something to do
  /// after [s]'s own tail.
  double drainMs(_JobState s, SchedNode here) {
    final String? commit = extras.jobCommit[s.job.id];
    final List<_JobState> sharing = <_JobState>[
      for (final _JobState o in states)
        if (o.pending.isNotEmpty &&
            (identical(o, s) || _nodeBar(o.job, here, now: true) == null))
          o,
    ];
    final List<({double fromMs, double speed})> slots =
        <({double fromMs, double speed})>[];
    for (final SchedNode n in world.nodes) {
      if (_nodeBar(s.job, n, now: true) != null) continue;
      if (!s.pending.any(
        (SchedUnit u) =>
            _unitBar(s.job, u, n) == null &&
            _sparedBar(s.job, u, n, world.nodes, s.originalMs) == null,
      )) {
        continue;
      }
      slots.addAll(
        _slotsFrom(n, runs, world.nowUs, commit, <SchedJob>[
          for (final _JobState o in sharing) o.job,
        ], prepareFor: s.job),
      );
    }
    return _drainMs(
      sharing.fold<double>(0, (double ms, _JobState o) => ms + o.unbegunMs),
      slots,
    );
  }

  /// Whether [slot] of [node], cold for [s], would be ready only after the
  /// slots running [s] now had done all that is pending: a batch there is
  /// what everything else waits for in the end. Only what runs counts, and it
  /// ends: once nothing of [s] runs, no slot is too late.
  ///
  /// For a quick or an urgent job that may still go first every slot that
  /// runs anything counts: it is the next to have it. Getting one ready took
  /// more of such jobs' time than their tests (2026-12-25).
  bool tooLate(
    _JobState s,
    SchedNode node,
    _Slot slot,
    List<SchedUnit> eligible,
  ) {
    if (!_splits(s.job.kind)) return false;
    final int ready = schedPrepareMs(
      node,
      slot.slot,
      extras.jobCommit[s.job.id],
    );
    if (ready == 0) return false;
    final List<({double fromMs, double speed})> slots =
        <({double fromMs, double speed})>[];
    final List<SchedNode> on = <SchedNode>[];
    for (final SchedNode n in world.nodes) {
      if (identical(n, node) || _nodeBar(s.job, n, now: true) != null) continue;
      final bool next = (s.job.quick && quickLeft[n.local]! > 0) || leads(s, n);
      final List<_Run> mine = <_Run>[
        for (final _Run r in runs)
          if (r.node == n.name && (next || r.job == s.job.id) && !r.light) r,
      ];
      if (mine.isEmpty) continue;
      on.add(n);
      for (final _Run r in mine) {
        final int left = (r.readyUs ?? r.endUs) - world.nowUs;
        slots.add((
          fromMs:
              (left < 0 ? 0.0 : left / 1000.0) +
              (n.overheadMs ?? 0) +
              (r.job == s.job.id
                  ? 0
                  : schedPrepareMs(n, r.slot, extras.jobCommit[s.job.id])),
          speed: n.speed,
        ));
      }
    }
    if (slots.isEmpty ||
        !eligible.every(
          (SchedUnit u) => on.any(
            (SchedNode n) =>
                _unitBar(s.job, u, n) == null &&
                _sparedBar(s.job, u, n, world.nodes, s.originalMs) == null,
          ),
        )) {
      return false;
    }
    return _drainMs(s.unbegunMs.toDouble(), slots) <=
        ready + (node.overheadMs ?? 0);
  }

  /// The best slot for [s]'s next batch right now, or null.
  _Choice? best(_JobState s) {
    final String? commit = extras.jobCommit[s.job.id];
    _Choice? top;
    // A whole native suite goes to a cloud machine that would start it now,
    // whatever the price: compiling is what wears this machine down. None is
    // waited for -- with none free it starts here at once ([_startsAtOnce]).
    // So does a guest repository's; that one may have to queue here, and goes
    // to the first cloud machine that is free meanwhile.
    final bool cloudNow =
        (s.job.kind == SchedJobKind.native ||
            s.job.kind == SchedJobKind.guest) &&
        world.nodes.any(
          (SchedNode n) =>
              n.cloud &&
              _nodeBar(s.job, n, now: true) == null &&
              eligibleOn(s, n).isNotEmpty &&
              _slotFor(s.job, n, runs, reservedOn(n, s), commit) != null,
        );
    for (final SchedNode n in world.nodes) {
      if (cloudNow && !n.cloud) continue;
      if (_nodeBar(s.job, n, now: true) != null) continue;
      if (!s.first && s.ahead && quickLeft[n.local]! <= 0 && wantedByGate(n)) {
        continue;
      }
      final List<SchedUnit> eligible = eligibleOn(s, n);
      if (eligible.isEmpty) continue;
      final _Slot? slot = _slotFor(s.job, n, runs, reservedOn(n, s), commit);
      if (slot == null || tooLate(s, n, slot, eligible)) continue;
      if (s.urgent && !_startsAtOnce(s.job, n)) {
        if (s.first && !leads(s, n)) continue;
        // How much of what its worker has is not known here: what runs ends
        // first, then he who was turned down asks again.
        if (_owedOn(n, s).any((_JobState o) => _crowdedOut(o.job, n))) continue;
      }
      final List<SchedUnit> units = _cut(
        s.job,
        eligible,
        n,
        s.speedSum,
        world.nodes,
        n.overheadMs == null ? 0 : drainMs(s, n),
        heldMs: heldMsOn(s, n),
      );
      final int weight = _weightOf(units);
      final int est = _estMs(s.job, weight, n, slot.slot, commit);
      final _Choice c = _Choice(
        node: n,
        slot: slot,
        units: units,
        estMs: est,
        score: weight > 0 ? _cost(n, est) / weight : _cost(n, est),
      );
      // A reserve's machine that is up takes work, but not before one that it
      // stands in for and that would start it now.
      final bool? first = top == null ? null : _standsIn(c, top);
      if (first ?? (top == null || _better(c, top))) top = c;
    }
    return top;
  }

  /// The weight of what of [s] slots that are not ready have booked and
  /// [node] could run.
  int heldMsOn(_JobState s, SchedNode node) => <int>[
    for (final List<SchedUnit> held in s.held.values)
      for (final SchedUnit u in held)
        if (_unitBar(s.job, u, node) == null) u.weightMs,
  ].fold<int>(0, (int a, int b) => a + b);

  /// Whether [a]'s node is one that [b]'s stands in for (true), or the other
  /// way round (false); null: neither.
  static bool? _standsIn(_Choice a, _Choice b) {
    final SchedCloudProvider? pa = SchedCloudProvider.ofNode(a.node.name);
    final SchedCloudProvider? pb = SchedCloudProvider.ofNode(b.node.name);
    if (pa == null || pb == null) return null;
    if (pb.standsInFor == pa) return true;
    return pa.standsInFor == pb ? false : null;
  }

  /// What a run of [estMs] on [node], started after [waitMs], costs: the
  /// one measure every choice between slots is made by (best, hold back,
  /// where a copy goes). Waiting takes nobody's machine and counts as it
  /// is; the run counts at the node's price (SchedNode.timePrice).
  static double _cost(SchedNode node, int estMs, {int waitMs = 0}) =>
      waitMs + estMs * node.timePrice;

  /// The lower cost ([_Choice.score]); on a tie the cheaper node, then by
  /// name and slot.
  static bool _better(_Choice a, _Choice b) {
    final double eps = 1e-9 * (a.score.abs() + b.score.abs() + 1);
    if ((a.score - b.score).abs() > eps) return a.score < b.score;
    if (a.node.timePrice != b.node.timePrice) {
      return a.node.timePrice < b.node.timePrice;
    }
    final int byName = a.node.name.compareTo(b.node.name);
    return byName != 0 ? byName < 0 : a.slot.slot < b.slot.slot;
  }

  /// Hold back: [s] is a single unit, and a node busy now with this
  /// scheduler's own tasks would, by their estimates, free a slot and
  /// finish it before [c] would, at no higher cost ([_cost], the wait for
  /// the slot included). [runs] holds only those tasks (and this
  /// round's placements); what others hold (SchedNode.foreignSlots,
  /// SchedNode.busySlots) stays taken in [_slotFor] whatever ends, so it is
  /// never waited for. Nor is a node that a job of a higher class waits for:
  /// with a merge gate going, the slot was always about to be free and never
  /// this job's (2026-12-25, an analyze that this machine had room for waited
  /// 6 minutes). The node, or null to start [c].
  SchedNode? heldBackFor(_JobState s, _Choice c) {
    // Where it can start now is where it goes ([best]).
    if (s.job.kind == SchedJobKind.guest) return null;
    if (s.pending.length != 1 || s.job.running > 0 || s.batches > 0) {
      return null;
    }
    final SchedUnit unit = s.pending.single;
    final String? commit = extras.jobCommit[s.job.id];
    final int hereUs = world.nowUs + c.estMs * 1000;
    final double here = _cost(c.node, c.estMs);
    for (final SchedNode m in world.nodes) {
      if (identical(m, c.node)) continue;
      if (_nodeBar(s.job, m, now: true) != null) continue;
      if (_unitBar(s.job, unit, m) != null) continue;
      if (_sparedBar(s.job, unit, m, world.nodes, s.originalMs) != null) {
        continue;
      }
      if (_inCopy(s.job, m, runs)) continue;
      if (!firstOn(s, m)) continue;
      final ({int freeUs, _Slot slot})? free = freeOn(s, m);
      if (free == null) continue;
      final int estMs = _estMs(s.job, unit.weightMs, m, free.slot.slot, commit);
      final double there = _cost(
        m,
        estMs,
        waitMs: (free.freeUs - world.nowUs) ~/ 1000,
      );
      if (free.freeUs + estMs * 1000 < hereUs && there <= here) return m;
    }
    return null;
  }

  void placeFair(List<SchedPlacement> out) {
    final Set<_JobState> skipped = Set<_JobState>.identity();
    while (true) {
      final List<_JobState> open = <_JobState>[
        for (final _JobState s in states)
          if (s.pending.isNotEmpty && !skipped.contains(s)) s,
      ];
      if (open.isEmpty) return;
      open.sort(_fairOrder);
      final _JobState s = open.first;
      final _Choice? c = best(s);
      if (c == null || heldBackFor(s, c) != null) {
        // It may no longer go first where it could start: once more after
        // those it went before, wherever it could.
        if (s.first) {
          s.first = false;
        } else if (s.ahead) {
          s.ahead = false;
        } else {
          skipped.add(s);
        }
        continue;
      }
      if (s.first && !_startsAtOnce(s.job, c.node)) {
        for (final String place in contested(s, c.node)) {
          _urgentLeft[place] = _leftAt(place) - c.estMs;
        }
      }
      final bool ahead = !s.first && s.ahead && wantedByGate(c.node);
      if (ahead) {
        final int left = quickLeft[c.node.local]! - c.estMs;
        quickLeft[c.node.local] = left;
      }
      final SchedPlacement p = start(s, c, null, ahead: ahead);
      out.add(p);
      s.pending.removeWhere((SchedUnit u) => p.units.contains(u.id));
      s.batches++;
      s.speedSum += 1 / c.node.speed;
      s.holds.clear();
      _waiters.clear();
      if (c.node.local) _reserveHere();
    }
  }

  /// Class first ([_JobState.rank], higher first), then fairness within it.
  static int _fairOrder(_JobState a, _JobState b) {
    int c = b.rank.compareTo(a.rank);
    if (c != 0) return c;
    c = a.batches.compareTo(b.batches);
    if (c != 0) return c;
    c = a.pendingMs.compareTo(b.pendingMs);
    if (c != 0) return c;
    c = a.job.submittedUs.compareTo(b.job.submittedUs);
    return c != 0 ? c : a.job.id.compareTo(b.job.id);
  }

  /// Whether a gate job waits for [node], be it for a slot or for memory.
  bool wantedByGate(SchedNode node) => states.any(
    (_JobState g) =>
        g.job.priority == SchedPriority.gate &&
        _nodeBar(g.job, node, now: true) == null &&
        eligibleOn(g, node).isNotEmpty,
  );

  /// Who besides urgent work waits for a slot of [node], or for one of its
  /// [light] lanes: those who would have it once this scheduler's work there
  /// has ended ([now]), and whether there are any whom what is none of its
  /// work keeps off for a time ([later]) -- the machine is down, others hold
  /// all of it, its owner's programs have the memory. That is no place nobody
  /// wants: who waits for it still does when it is back.
  ({List<_JobState> now, bool later}) _waitersAt(
    SchedNode node, {
    required bool light,
  }) => _waiters[_placeOf(node.name, light: light)] ??= () {
    final List<_JobState> now = <_JobState>[];
    bool later = false;
    for (final _JobState o in states) {
      if (!_wants(o, node, light: light)) continue;
      if (_heldByOthers(o.job, node, light: light)) {
        later = true;
      } else {
        now.add(o);
      }
    }
    return (now: now, later: later);
  }();
  final Map<String, ({List<_JobState> now, bool later})> _waiters =
      <String, ({List<_JobState> now, bool later})>{};

  /// Not assistance, which has what nobody else wants, nor native work here,
  /// which waits for nothing. A light lane is an analyze's only, and one waits
  /// for a slot only while every lane is taken.
  bool _wants(_JobState o, SchedNode node, {required bool light}) {
    if (o.urgent ||
        o.job.assistHosted ||
        _startsAtOnce(o.job, node) ||
        o.pending.isEmpty) {
      return false;
    }
    final bool lanes = o.job.light && node.local && node.lightSlots > 0;
    if (light ? !lanes : lanes && _laneFree(node)) return false;
    return _nodeBar(o.job, node, now: false) == null &&
        eligibleOn(o, node).isNotEmpty;
  }

  bool _laneFree(SchedNode node) =>
      <int>[for (int i = 0; i < node.lightSlots; i++) kLightSlotBase + i].any(
        (int lane) =>
            !node.foreignLanes.contains(lane) &&
            !runs.any((_Run r) => r.node == node.name && r.slot == lane),
      );

  /// Whether what is none of this scheduler's work keeps [job] off its place
  /// on [node] for now.
  bool _heldByOthers(SchedJob job, SchedNode node, {required bool light}) {
    if (_nodeBar(job, node, now: true, short: false) != null) return true;
    if (job.memShortWhy.containsKey(node.name) && !_crowdedOut(job, node)) {
      return true;
    }
    final bool taken = light
        ? <int>[
            for (int i = 0; i < node.lightSlots; i++) kLightSlotBase + i,
          ].every(node.foreignLanes.contains)
        : node.slots - node.foreignSlots - node.busySlots.length <= 0;
    return taken ||
        !schedBudgetFits(node, bookedMb: 0, needMb: job.bookMbOn(node));
  }

  SchedPlacement start(
    _JobState s,
    _Choice c,
    String? duplicateOf, {
    bool ahead = false,
    Set<String> takenFrom = const <String>{},
  }) {
    final int mem = s.job.bookMbOn(c.node);
    final int ready = _prepareMs(
      s.job,
      c.node,
      c.slot.slot,
      extras.jobCommit[s.job.id],
      guestWarm: guestWarm[c.node.name],
    );
    // Not the heavy ones: what waits for it to be ready is what the others
    // can do in no time at the end.
    final List<SchedUnit> units =
        duplicateOf == null && ready > kSchedBookMostMs && _splits(s.job.kind)
        ? <SchedUnit>[
            c.units.reduce(
              (SchedUnit a, SchedUnit b) => b.weightMs < a.weightMs ? b : a,
            ),
          ]
        : c.units;
    runs.add(
      _Run(
        job: s.job.id,
        node: c.node.name,
        slot: c.slot.slot,
        light: c.slot.light,
        memMb: mem,
        endUs: world.nowUs + c.estMs * 1000,
        worktreeExclusive: c.node.local
            ? schedWorktreeHeld(
                s.job.worktreeExclusive,
                s.job.localCopies,
                runs.map((_Run r) => r.worktreeExclusive),
              )
            : null,
        guest: s.job.kind == SchedJobKind.guest,
      ),
    );
    return SchedPlacement(
      job: s.job.id,
      node: c.node.name,
      slot: c.slot.slot,
      units: <int>[for (final SchedUnit u in units) u.id],
      foreseen: <int>[for (final SchedUnit u in c.units) u.id],
      memMb: mem,
      estMs: c.estMs,
      prepareMs: ready,
      takenFrom: takenFrom,
      light: c.slot.light,
      duplicateOf: duplicateOf,
      ahead: ahead,
    );
  }

  /// Gives the slots that nothing pending is for what slots that are still
  /// getting ready have booked, where that is over [kSchedReclaimGainMs]
  /// sooner and costs no more ([_cost]).
  ///
  /// 2026-12-25: eight Codex machines booked 586 files and got ready for 11 to
  /// 16 minutes. The others were done with the rest after four and idle for the
  /// next six.
  void placeReclaimed(List<SchedPlacement> out) {
    final Map<String, SchedNode> nodeOf = <String, SchedNode>{
      for (final SchedNode n in world.nodes) n.name: n,
    };
    final Map<String, SchedRunning> holders = <String, SchedRunning>{
      for (final SchedRunning r in world.running)
        if (r.preparing != null && nodeOf.containsKey(r.node)) r.task: r,
    };
    // Not a native suite nor a guest's run: it went to a cloud machine to spare
    // this one.
    for (final _JobState s in <_JobState>[
      for (final _JobState s in states)
        if (s.held.isNotEmpty &&
            s.job.kind != SchedJobKind.native &&
            s.job.kind != SchedJobKind.guest)
          s,
    ]..sort(_fairOrder)) {
      final List<SchedUnit> pending = s.pending;
      final Map<String, List<SchedUnit>> held = s.held;
      final Map<String, List<SchedUnit>> open = <String, List<SchedUnit>>{
        for (final MapEntry<String, List<SchedUnit>> e in held.entries)
          if (holders.containsKey(e.key)) e.key: List<SchedUnit>.of(e.value),
      };
      int leftMs(String task) {
        final SchedRunning r = holders[task]!;
        final SchedNode n = nodeOf[r.node]!;
        return (schedExpectedReadyUs(r, world.nowUs)! - world.nowUs) ~/ 1000 +
            (_weightOf(r.preparing!.units) * n.speed).round() +
            (n.overheadMs ?? 0);
      }

      while (open.isNotEmpty) {
        s
          ..pending = <SchedUnit>[
            for (final List<SchedUnit> u in open.values) ...u,
          ]
          ..held = <String, List<SchedUnit>>{};
        final _Choice? c = best(s);
        if (c == null) break;
        final Set<String> from = <String>{
          for (final MapEntry<String, List<SchedUnit>> e in open.entries)
            if (e.value.any(c.units.contains)) e.key,
        };
        final int doneMs = c.estMs + (c.node.overheadMs ?? 0);
        final List<String> sooner = <String>[
          for (final String t in from)
            if (doneMs + kSchedReclaimGainMs > leftMs(t) ||
                _cost(c.node, doneMs) >
                    _cost(nodeOf[holders[t]!.node]!, leftMs(t)))
              t,
        ];
        if (sooner.isNotEmpty) {
          sooner.forEach(open.remove);
          continue;
        }
        final SchedPlacement p = start(s, c, null, takenFrom: from);
        out.add(p);
        s
          ..batches += 1
          ..speedSum += 1 / c.node.speed;
        for (final String t in from) {
          open[t]!.removeWhere((SchedUnit u) => p.units.contains(u.id));
          if (open[t]!.isEmpty) open.remove(t);
        }
      }
      s
        ..pending = pending
        ..held = held;
    }
  }

  /// [schedUnitsWhenReady].
  List<int> unitsWhenReady(String task) {
    final SchedRunning r = world.running.firstWhere(
      (SchedRunning r) => r.task == task,
    );
    final SchedPreparing? p = r.preparing;
    final SchedNode? node = world.nodes
        .where((SchedNode n) => n.name == r.node)
        .firstOrNull;
    final _JobState? s = states
        .where((_JobState s) => s.job.id == r.job)
        .firstOrNull;
    if (p == null ||
        node == null ||
        s == null ||
        node.trialOnly ||
        !_splits(s.job.kind)) {
      return r.units;
    }
    runs.removeWhere((_Run o) => o.node == r.node && o.slot == r.slot);
    s
      ..held.remove(task)
      ..speedSum -= 1 / node.speed
      ..pending = <SchedUnit>[...p.units, ...s.pending];
    final List<SchedUnit> eligible = eligibleOn(s, node);
    if (eligible.isEmpty) return r.units;
    return <int>[
      for (final SchedUnit u in _cut(
        s.job,
        eligible,
        node,
        math.max(0, s.speedSum),
        world.nodes,
        node.overheadMs == null ? 0 : drainMs(s, node),
        heldMs: heldMsOn(s, node),
      ))
        u.id,
    ];
  }

  /// Whether a job other than [s] that still has pending work could start
  /// on [node] now.
  bool wantedByOthers(_JobState s, SchedNode node) =>
      states.any((_JobState o) => !identical(o, s) && _couldStart(o, node));

  bool _couldStart(_JobState o, SchedNode node) =>
      o.pending.isNotEmpty &&
      _nodeBar(o.job, node, now: true) == null &&
      eligibleOn(o, node).isNotEmpty &&
      _slotFor(
            o.job,
            node,
            runs,
            reservedOn(node, o),
            extras.jobCommit[o.job.id],
          ) !=
          null;

  void placeSpeculative(List<SchedPlacement> out) {
    final Map<String, _JobState> byId = <String, _JobState>{
      for (final _JobState s in states) s.job.id: s,
    };
    final Map<String, SchedNode> nodeOf = <String, SchedNode>{
      for (final SchedNode n in world.nodes) n.name: n,
    };
    final Set<String> copied = <String>{
      for (final SchedRunning r in world.running)
        if (r.duplicateOf != null) r.duplicateOf!,
    };
    final List<SchedRunning> tails =
        <SchedRunning>[
          for (final SchedRunning r in world.running)
            if (r.duplicateOf == null &&
                r.preparing == null &&
                !copied.contains(r.task) &&
                (byId[r.job]?.pending.isEmpty ?? false) &&
                schedKindSpeculates(byId[r.job]!.job.kind) &&
                nodeOf.containsKey(r.node) &&
                schedExpectedEndUs(r, world.nowUs) - world.nowUs >
                    kSchedSpeculateMinMs * 1000)
              r,
        ]..sort(
          (SchedRunning a, SchedRunning b) => schedExpectedEndUs(
            b,
            world.nowUs,
          ).compareTo(schedExpectedEndUs(a, world.nowUs)),
        );
    for (final SchedRunning r in tails) {
      final _JobState s = byId[r.job]!;
      final Map<int, SchedUnit> known = <int, SchedUnit>{
        for (final SchedUnit u in s.job.runningUnits) u.id: u,
      };
      if (!r.units.every(known.containsKey)) continue;
      final List<SchedUnit> units = <SchedUnit>[
        for (final int id in r.units) known[id]!,
      ];
      final int weight = _weightOf(units);
      final String? commit = extras.jobCommit[s.job.id];
      _Choice? top;
      for (final SchedNode n in world.nodes) {
        if (n.name == r.node) continue;
        // A copy is a whole batch: never the trial of a quarantined node.
        if (n.trialOnly) continue;
        if (_nodeBar(s.job, n, now: true) != null) continue;
        if (units.any((SchedUnit u) => _unitBar(s.job, u, n) != null)) {
          continue;
        }
        final _Slot? slot = _slotFor(s.job, n, runs, reservedOn(n, s), commit);
        if (slot == null) continue;
        final int est = _estMs(s.job, weight, n, slot.slot, commit);
        // A copy exists for the time it saves: a slot that would not finish
        // it kSchedSpeculateGainMs earlier is no candidate, so an idle node
        // with no gain cannot hide one that has (adding a candidate never
        // makes the outcome worse).
        if (world.nowUs + est * 1000 >
            schedExpectedEndUs(r, world.nowUs) - kSchedSpeculateGainMs * 1000) {
          continue;
        }
        if (wantedByOthers(s, n)) continue;
        final _Choice c = _Choice(
          node: n,
          slot: slot,
          units: units,
          estMs: est,
          score: _cost(n, est),
        );
        if (top == null || _better(c, top)) top = c;
      }
      // Among the slots that gain enough, the cheapest by cost like any
      // placement.
      if (top != null) out.add(start(s, top, r.task));
    }
  }
}

// ---------------------------------------------------------------------------
// schedEta's bookkeeping.

SchedJob _jobWith(
  SchedJob j, {
  required List<SchedUnit> pending,
  required int running,
  required int runningSpeculative,
  required List<SchedUnit> runningUnits,
}) => SchedJob(
  id: j.id,
  session: j.session,
  kind: j.kind,
  submittedUs: j.submittedUs,
  pending: pending,
  running: running,
  runningSpeculative: runningSpeculative,
  localAllowed: j.localAllowed,
  remoteAllowed: j.remoteAllowed,
  guestTools: j.guestTools,
  remoteWhy: j.remoteWhy,
  nodes: j.nodes,
  avoid: j.avoid,
  memMb: j.memMb,
  capMb: j.capMb,
  memMeasured: j.memMeasured,
  memScope: j.memScope,
  light: j.light,
  worktreeExclusive: j.worktreeExclusive,
  localCopies: j.localCopies,
  copyPrepareMs: j.copyPrepareMs,
  flutterVersion: j.flutterVersion,
  prepareKey: j.prepareKey,
  blockedSinceUs: j.blockedSinceUs,
  runningUnits: runningUnits,
  memShortWhy: j.memShortWhy,
  memShortUnits: j.memShortUnits,
  isolateHeavy: j.isolateHeavy,
  memShortCongested: j.memShortCongested,
  priority: j.priority,
  assistHosted: j.assistHosted,
  analyzesTrees: j.analyzesTrees,
  quick: j.quick,
  cloudProviders: j.cloudProviders,
);

SchedJob _jobStarted(SchedJob j, SchedPlacement p) {
  final Set<int> ids = p.foreseen.toSet();
  final bool dup = p.duplicateOf != null;
  return _jobWith(
    j,
    pending: dup
        ? j.pending
        : <SchedUnit>[
            for (final SchedUnit u in j.pending)
              if (!ids.contains(u.id)) u,
          ],
    running: j.running + 1,
    runningSpeculative: j.runningSpeculative + (dup ? 1 : 0),
    runningUnits: dup
        ? j.runningUnits
        : <SchedUnit>[
            ...j.runningUnits,
            for (final SchedUnit u in j.pending)
              if (ids.contains(u.id)) u,
          ],
  );
}

SchedJob _jobEnded(SchedJob j, SchedRunning r) {
  final Set<int> ids = r.units.toSet();
  final bool dup = r.duplicateOf != null;
  return _jobWith(
    j,
    pending: j.pending,
    running: j.running > 0 ? j.running - 1 : 0,
    runningSpeculative: dup && j.runningSpeculative > 0
        ? j.runningSpeculative - 1
        : j.runningSpeculative,
    runningUnits: <SchedUnit>[
      for (final SchedUnit u in j.runningUnits)
        if (!ids.contains(u.id)) u,
    ],
  );
}
