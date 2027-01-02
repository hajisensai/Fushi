// Replays the recorded runs (heavy_history.dart) through the scheduler's own
// placement policy (sched/sched_policy.dart schedPlace) in simulated time:
// `dart tool/heavy.dart --replay[=days]`.
//
// A change to the policy, the slot count, the memory budget or the bookings
// is judged by asking "how long would these same runs have queued under it"
// before it ships: every run that ran on this machine is submitted again at
// the moment it was submitted then, as a single-unit job for this machine
// alone, and schedPlace decides at each submission and each end what starts.
//
// What the replay cannot know, so its totals are for comparing two settings
// on the same runs, not a forecast:
//   * a run takes as long as it did (more runs at once make each slower);
//   * a test run the scheduler split across machines is one unit here, and
//     runs that went to another machine are left out (the other machines'
//     queues are not on record);
//   * the worktree rule (no two build-writing runs of one checkout at once)
//     is kept for runs whose line says which checkout (HeavyHistoryEntry.cwd).
//
// Pure; unit-tested (test/tools/heavy_replay_test.dart).
import 'dart:io';

import '../sched/sched_cpu.dart' show schedCpuGuess, schedCpuMilli;
import '../sched/sched_model.dart';
import '../sched/sched_policy.dart';
import 'dist_plan.dart' show DistPlatform;
import 'heavy_budget.dart';
import 'heavy_history.dart';

/// How long each replayed run queued, by its index in the entries given to
/// [replayHeavyHistory]. Runs that did not run here are not in it.
typedef HeavyReplay = Map<int, Duration>;

class _Job {
  _Job(
    this.index,
    this.submitUs,
    this.ranMs,
    this.bookMb,
    this.kind,
    this.cwd,
    this.cpuMilli,
  );
  final int index;
  final int submitUs;
  final int ranMs;
  final int bookMb;
  final int cpuMilli;
  final String kind;
  final String? cwd;

  String get id => 'r$index';
  bool get light => kind == HeavyKind.analyze.name;
  bool get exclusive =>
      cwd != null &&
      (kind == HeavyKind.test.name || kind == HeavyKind.build.name);

  /// The checkout this run kept others of the same checkout from, as the
  /// scheduler compares checkouts (made once: it reads the file system).
  late final SchedWorktree? worktree = exclusive
      ? SchedWorktree.of(cwd!)
      : null;
}

/// Queues the runs of [entries] that ran here again, in the order they were
/// submitted, through [schedPlace]: one node (this machine) with [slots]
/// regular slots, [lightSlots] light lanes for analyze and [budgetMb] of
/// bookings (null: not limited by booking); run i books [books] i (default:
/// [heavyReplayStaticBook]). With [cores] they also book the cores each kept busy
/// ([heavyReplayCpuMilli]), and no more start than there are when [byCores].
/// [load] hears how long how many were busy, in thousandths of a core.
HeavyReplay replayHeavyHistory(
  List<HeavyHistoryEntry> entries, {
  required int slots,
  required int? budgetMb,
  List<int>? books,
  int lightSlots = kLightSlotCount,
  int? cores,
  bool byCores = true,
  void Function(int cpuMilli, Duration during)? load,
}) {
  final List<_Job> jobs = <_Job>[];
  for (int i = 0; i < entries.length; i++) {
    final HeavyHistoryEntry e = entries[i];
    if (e.where != HeavyRanWhere.here) continue;
    final int startUs = e.at.microsecondsSinceEpoch - e.ran.inMicroseconds;
    jobs.add(
      _Job(
        i,
        startUs - e.queued.inMicroseconds,
        e.ran.inMilliseconds < 1 ? 1 : e.ran.inMilliseconds,
        books?[i] ?? heavyReplayStaticBook(e),
        e.kind,
        e.cwd,
        cores == null ? 0 : heavyReplayCpuMilli(e, cores),
      ),
    );
  }
  jobs.sort((_Job a, _Job b) {
    final int byTime = a.submitUs.compareTo(b.submitUs);
    return byTime != 0 ? byTime : a.index.compareTo(b.index);
  });
  final HeavyReplay waited = <int, Duration>{};
  if (jobs.isEmpty) return waited;

  final SchedNode node = SchedNode(
    name: kSchedLocalNode,
    platform: Platform.isMacOS
        ? DistPlatform.macos
        : Platform.isLinux
        ? DistPlatform.linux
        : DistPlatform.windows,
    capabilities: const <String>{},
    slots: slots,
    lightSlots: lightSlots,
    memBudgetMb: budgetMb,
    cpuMilli: cores == null || !byCores ? null : cores * 1000,
  );
  final Map<String, _Job> byId = <String, _Job>{
    for (final _Job j in jobs) j.id: j,
  };
  final List<_Job> waiting = <_Job>[];
  final List<SchedRunning> running = <SchedRunning>[];
  int next = 0;
  int now = jobs.first.submitUs;
  int task = 0;
  while (next < jobs.length || waiting.isNotEmpty || running.isNotEmpty) {
    while (next < jobs.length && jobs[next].submitUs <= now) {
      waiting.add(jobs[next++]);
    }
    running.removeWhere(
      (SchedRunning r) => r.startedUs + r.estMs * 1000 <= now,
    );
    final List<SchedPlacement> placed = waiting.isEmpty
        ? const <SchedPlacement>[]
        : schedPlace(
            SchedWorld(
              nowUs: now,
              nodes: <SchedNode>[node],
              running: running,
              jobs: <SchedJob>[
                for (final _Job j in waiting)
                  SchedJob(
                    id: j.id,
                    session: j.id,
                    kind: _kindOf(j.kind),
                    submittedUs: j.submitUs,
                    pending: <SchedUnit>[
                      SchedUnit(id: 0, path: j.kind, weightMs: j.ranMs),
                    ],
                    memMb: j.bookMb,
                    capMb: j.bookMb,
                    cpuMilli: j.cpuMilli,
                    light: j.light,
                    worktreeExclusive: j.worktree,
                  ),
              ],
            ),
          );
    for (final SchedPlacement p in placed) {
      final _Job? j = byId[p.job];
      if (j == null || !waiting.remove(j)) continue;
      waited[j.index] = Duration(microseconds: now - j.submitUs);
      running.add(
        SchedRunning(
          task: 't${task++}',
          job: j.id,
          node: p.node,
          slot: p.slot,
          units: p.units,
          memMb: p.memMb,
          cpuMilli: p.cpuMilli,
          startedUs: now,
          // The replay's clock: a run takes what it took.
          estMs: j.ranMs,
          light: p.light,
          worktreeExclusive: j.worktree,
        ),
      );
    }
    // The next moment anything can change: a submission or an end.
    int? at = next < jobs.length ? jobs[next].submitUs : null;
    for (final SchedRunning r in running) {
      final int end = r.startedUs + r.estMs * 1000;
      if (at == null || end < at) at = end;
    }
    if (at == null) {
      // Waiters nothing can ever place (a booking above the budget): they
      // never start.
      break;
    }
    final int then = at > now ? at : now + 1;
    load?.call(
      running.fold<int>(
        0,
        (int sum, SchedRunning r) => sum + byId[r.job]!.cpuMilli,
      ),
      Duration(microseconds: then - now),
    );
    now = then;
  }
  return waited;
}

SchedJobKind _kindOf(String kind) => switch (kind) {
  'test' => SchedJobKind.test,
  'analyze' => SchedJobKind.analyze,
  'build' => SchedJobKind.build,
  'native' => SchedJobKind.native,
  'guest' => SchedJobKind.guest,
  _ => SchedJobKind.other,
};

/// The cores a run kept busy ([HeavyHistoryEntry.cpu]), in thousandths; of one
/// from before that was on record its kind's guess.
int heavyReplayCpuMilli(HeavyHistoryEntry e, int cores) => switch (e.cpu) {
  final Duration cpu => schedCpuMilli(cpu, e.ran).clamp(1, cores * 1000),
  null => schedCpuGuess(_kindOf(e.kind), cores),
};

/// The booking a run had when bookings were fixed per kind and closure: its
/// class ([HeavyHistoryEntry.bookingClassMb]), or the largest ceiling for a
/// run that recorded none (a build).
int heavyReplayStaticBook(HeavyHistoryEntry e) =>
    e.bookingClassMb ?? kUnknownHolderCapMb;

/// The booking each of [entries] gets when its class is measured
/// ([heavyMeasuredBookMb]) from the runs that ended before it was submitted,
/// by index; the fixed booking where there were too few.
List<int> heavyReplayMeasuredBooks(List<HeavyHistoryEntry> entries) => <int>[
  for (final HeavyHistoryEntry e in entries)
    e.bookingClassMb == null
        ? kUnknownHolderCapMb
        : heavyMeasuredBookMb(
                entries,
                kind: e.kind,
                scope: e.scope,
                staticMb: heavyClassStaticMb(e.kind, e.bookingClassMb),
                capMb: _capOf(e.kind),
                now: e.at.subtract(e.ran + e.queued),
              ) ??
              e.bookingClassMb!,
];

int _capOf(String kind) {
  for (final HeavyKind k in HeavyKind.values) {
    if (k.name == kind) return heavyNeedFor(k).capMb;
  }
  return kUnknownHolderCapMb;
}

String _span(int seconds) => seconds < 120
    ? '${seconds}s'
    : seconds < 7200
    ? '${seconds ~/ 60}m${(seconds % 60).toString().padLeft(2, '0')}s'
    : '${seconds ~/ 3600}h${((seconds % 3600) ~/ 60).toString().padLeft(2, '0')}m';

/// The settings, then one line per kind: how long the runs that ran here
/// queued then (recorded) and in the replay (p50 / p90 / max / in all), and
/// how many the replay never started.
String renderHeavyReplay(
  List<HeavyHistoryEntry> entries,
  HeavyReplay replay, {
  required int days,
  required int slots,
  required int? budgetMb,
}) {
  final StringBuffer out = StringBuffer()
    ..writeln(
      'replay of the last $days day(s) through the scheduler policy: '
      '$slots slot(s) + $kLightSlotCount light, '
      '${budgetMb == null ? 'no memory budget' : 'budget $budgetMb MB'}',
    );
  final Map<String, List<int>> was = <String, List<int>>{};
  final Map<String, List<int>> now = <String, List<int>>{};
  final Map<String, int> never = <String, int>{};
  for (int i = 0; i < entries.length; i++) {
    final HeavyHistoryEntry e = entries[i];
    if (e.where != HeavyRanWhere.here) continue;
    was.putIfAbsent(e.kind, () => <int>[]).add(e.queued.inSeconds);
    final Duration? q = replay[i];
    if (q == null) {
      never[e.kind] = (never[e.kind] ?? 0) + 1;
    } else {
      now.putIfAbsent(e.kind, () => <int>[]).add(q.inSeconds);
    }
  }
  String stats(List<int>? q) {
    if (q == null || q.isEmpty) return '-';
    return 'p50 ${_span(heavyPercentile(q, 0.5))} / '
        'p90 ${_span(heavyPercentile(q, 0.9))} / '
        'max ${_span(q.reduce((int a, int b) => a > b ? a : b))}, '
        '${_span(q.fold<int>(0, (int s, int v) => s + v))} in all';
  }

  for (final String kind in was.keys.toList()..sort()) {
    out
      ..writeln(
        '  ${kind.padRight(8)} ${'${was[kind]!.length}'.padLeft(4)} run(s)  '
        'recorded ${stats(was[kind])}',
      )
      ..writeln(
        '  ${''.padRight(8)} ${''.padLeft(4)}          replay   '
        '${stats(now[kind])}'
        '${never[kind] == null ? '' : ', ${never[kind]} never started'}',
      );
  }
  return out.toString();
}
