// Days of urgent work and others' on one machine, played through with the real
// [schedPlace], the account kept as the daemon keeps it. Nothing here asks the
// account what it thinks: only what ran counts. What is expected of it:
// sched_urgent_share_test.dart, sched_urgent_estimates_test.dart.

import 'dart:math' as math;

import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_share.dart';
import '../../tool/sched/sched_urgent.dart';
import '../../tool/test_flow/dist_plan.dart' show DistPlatform;

const int kUrgentPlayMin = 60 * 1000000;
const int kUrgentPlayStart = 1000 * kUrgentPlayMin;

/// Work of one kind that never ends: [waiting] jobs at any time, each estimated
/// at [minutes].
class UrgentStream {
  const UrgentStream(
    this.name,
    this.priority, {
    required this.minutes,
    required this.memMb,
    this.light = false,
    this.waiting = 5,
    this.once,
    this.takes = 1,
    this.seed = 0,
  });

  final String name;
  final SchedPriority priority;
  final int minutes;
  final int memMb;

  /// An analyze, which has the light lanes; else a build.
  final bool light;
  final int waiting;

  /// No more than so many jobs in all.
  final int? once;

  /// How long its batches take, times the estimate, which never learns of it: a
  /// lease's is the median of its kind. Null: each something else, from 0.4 to 6
  /// times, drawn by [seed].
  final double? takes;
  final int seed;

  static const List<double> _drift = <double>[0.4, 0.7, 1, 1, 1.6, 3, 6];

  /// What its job number [n] really takes; the same whatever else goes on.
  int realUs(int n) =>
      (minutes *
              kUrgentPlayMin *
              (takes ??
                  _drift[math.Random(
                    seed * 100003 + n,
                  ).nextInt(_drift.length)]))
          .round();

  bool get urgent => priority == SchedPriority.urgent;

  @override
  String toString() =>
      '$name: ${priority.name} ${light ? 'analyze' : 'build'} '
      '$minutes min x${takes ?? '0.4-6'} $memMb MB';
}

/// The machine of a case. [foreignMin]: after every batch in a slot another
/// scheduler has all its slots for so long.
typedef UrgentMachine = ({int slots, int lanes, int? budgetMb, int foreignMin});

class UrgentPlayed {
  /// Minutes that batches of each stream ran, how many, and the longest that
  /// one of its jobs waited.
  final Map<String, double> ran = <String, double>{};
  final Map<String, int> batches = <String, int>{};
  final Map<String, double> waited = <String, double>{};

  /// The longest from one start of any of the others' batches, or of urgent
  /// ones, to the next, but for the time in which another scheduler had the
  /// machine.
  double othersGap = 0;
  double urgentGap = 0;

  /// The longest batch of the others, and of urgent work, that began.
  double othersLongest = 0;
  double urgentLongest = 0;

  /// Minutes in which what lay idle had room for an urgent job that waited, and
  /// no other job waited that could have any of it, now or once the others' own
  /// work has ended, or that would have had to wait for that urgent one when
  /// some of what ran had ended: one keeps free what the next of the others
  /// needs.
  double wasted = 0;

  /// Minutes in which nothing at all ran though somebody could have.
  double empty = 0;

  /// What the others, or urgent work, had of the machine: minutes times the
  /// part of its slots, of its lanes or of its memory, whichever was most. Not
  /// what each batch counts for: one of 18 GB has as much of a machine of 20 as
  /// three of 6.
  double othersHad = 0;
  double urgentHad = 0;
}

/// [lookMin]: how often the daemon looks again though nothing has happened, as
/// it does every few seconds; 0: never.
UrgentPlayed playUrgent(
  UrgentMachine m,
  List<UrgentStream> streams, {
  required int hours,
  int lookMin = 0,
}) {
  int now = kUrgentPlayStart;
  int seq = 0;
  int foreignUntil = 0;
  final UrgentPlayed out = UrgentPlayed();
  final Map<String, (UrgentStream, SchedJob)> jobs =
      <String, (UrgentStream, SchedJob)>{};
  final Map<String, int> made = <String, int>{};
  final Map<String, int> takesUs = <String, int>{};
  final Map<String, (UrgentStream, SchedRunning)> running =
      <String, (UrgentStream, SchedRunning)>{};
  SchedShare owed = kSchedUrgentNone;
  int usable = 0;
  final Map<bool, int> lastStart = <bool, int>{true: 0, false: 0};
  void gap(bool urgent) {
    final double minutes = (usable - lastStart[urgent]!) / kUrgentPlayMin;
    if (urgent) {
      out.urgentGap = math.max(out.urgentGap, minutes);
    } else {
      out.othersGap = math.max(out.othersGap, minutes);
    }
    lastStart[urgent] = usable;
  }

  void fill() {
    for (final UrgentStream s in streams) {
      int have = jobs.values
          .where((r) => r.$1 == s && r.$2.pending.isNotEmpty)
          .length;
      while (have++ < s.waiting && (made[s.name] ?? 0) < (s.once ?? 1 << 30)) {
        made[s.name] = (made[s.name] ?? 0) + 1;
        final String id = '${s.name}${seq++}';
        takesUs[id] = s.realUs(made[s.name]!);
        jobs[id] = (
          s,
          urgentStreamJob(
            s,
            id,
            submittedUs: now,
            running: false,
            blockedUs: null,
          ),
        );
      }
    }
  }

  SchedNode node() => SchedNode(
    name: kSchedLocalNode,
    platform: DistPlatform.linux,
    capabilities: const <String>{},
    slots: m.slots,
    lightSlots: m.lanes,
    memBudgetMb: m.budgetMb,
    foreignSlots: foreignUntil > now ? m.slots : 0,
    speed: 1,
  );
  SchedWorld world() => SchedWorld(
    nowUs: now,
    nodes: <SchedNode>[node()],
    jobs: <SchedJob>[for (final r in jobs.values) r.$2],
    running: <SchedRunning>[for (final r in running.values) r.$2],
  );

  final int untilUs = kUrgentPlayStart + hours * 60 * kUrgentPlayMin;
  while (now < untilUs) {
    while (true) {
      fill();
      final List<SchedPlacement> ps = schedPlace(
        world(),
        extras: SchedWorldExtras(urgent: owed),
      );
      for (final SchedPlacement p in ps) {
        final (UrgentStream s, SchedJob j) = jobs[p.job]!;
        running[p.job] = (
          s,
          SchedRunning(
            task: 't${p.job}',
            job: p.job,
            node: p.node,
            slot: p.slot,
            light: p.light,
            units: p.units,
            memMb: p.memMb,
            startedUs: now,
            estMs: p.estMs,
          ),
        );
        jobs[p.job] = (
          s,
          urgentStreamJob(
            s,
            p.job,
            submittedUs: j.submittedUs,
            running: true,
            blockedUs: null,
          ),
        );
        gap(s.urgent);
        final double takes = takesUs[p.job]! / kUrgentPlayMin;
        if (s.urgent) {
          out.urgentLongest = math.max(out.urgentLongest, takes);
        } else {
          out.othersLongest = math.max(out.othersLongest, takes);
        }
        out.batches[s.name] = (out.batches[s.name] ?? 0) + 1;
        out.waited[s.name] = math.max(
          out.waited[s.name] ?? 0,
          (now - j.submittedUs) / kUrgentPlayMin,
        );
      }
      owed = schedUrgentSettle(world(), owed).owed;
      if (ps.isEmpty) break;
    }
    // As the daemon does: since when nothing but memory keeps a job off.
    final List<SchedNodeWait> Function(String jobId) waits = schedWaitsIn(
      world(),
      extras: SchedWorldExtras(urgent: owed),
    );
    for (final MapEntry<String, (UrgentStream, SchedJob)> e
        in jobs.entries.toList()) {
      final (UrgentStream s, SchedJob j) = e.value;
      if (j.pending.isEmpty) continue;
      final List<SchedNodeWait> why = waits(j.id);
      final bool memory =
          why.isNotEmpty &&
          why.every((SchedNodeWait n) => n.kind == SchedWaitKind.memory);
      if (memory == (j.blockedSinceUs != null)) continue;
      jobs[e.key] = (
        s,
        urgentStreamJob(
          s,
          j.id,
          submittedUs: j.submittedUs,
          running: false,
          blockedUs: memory ? now : null,
        ),
      );
    }

    int next = untilUs;
    for (final MapEntry<String, (UrgentStream, SchedRunning)> e
        in running.entries) {
      next = math.min(next, e.value.$2.startedUs + takesUs[e.key]!);
    }
    if (lookMin > 0) {
      final int every = lookMin * kUrgentPlayMin;
      next = math.min(next, now + every - (now - kUrgentPlayStart) % every);
    }
    if (foreignUntil > now) next = math.min(next, foreignUntil);
    if (owed.turnUs case final int us when us > now) next = math.min(next, us);

    // What is free, seen from outside.
    final int slots = foreignUntil > now
        ? 0
        : m.slots - running.values.where((r) => !r.$2.light).length;
    final int lanes = m.lanes - running.values.where((r) => r.$2.light).length;
    int mbOf(Iterable<(UrgentStream, SchedRunning)> of) =>
        of.fold<int>(0, (int n, r) => n + r.$2.memMb);
    final int budget = m.budgetMb ?? 1 << 30;
    final int free = budget - mbOf(running.values);
    final int besideUrgent =
        budget - mbOf(running.values.where((r) => r.$1.urgent));
    bool room(UrgentStream s) =>
        s.memMb <= free && (s.light && lanes > 0 || slots > 0);
    final Set<UrgentStream> waiting = <UrgentStream>{
      for (final r in jobs.values)
        if (r.$2.pending.isNotEmpty) r.$1,
    };
    final double minutes = (next - now) / kUrgentPlayMin;
    // Of one of [other] beside some of what runs, in whatever order that ends.
    bool inTheWay(UrgentStream urgent, UrgentStream other) {
      List<List<SchedRunning>> parts = <List<SchedRunning>>[<SchedRunning>[]];
      for (final (UrgentStream _, SchedRunning r) in running.values) {
        parts = <List<SchedRunning>>[
          ...parts,
          for (final List<SchedRunning> p in parts) <SchedRunning>[...p, r],
        ];
      }
      bool fits(UrgentStream s, List<SchedRunning> of, {UrgentStream? and}) {
        final int inLanes = of.where((SchedRunning r) => r.light).length;
        final bool lane = and != null && and.light && inLanes < m.lanes;
        final int lanes = inLanes + (lane ? 1 : 0);
        final int slots = of.length - inLanes + (and != null && !lane ? 1 : 0);
        return of.fold<int>(0, (int n, SchedRunning r) => n + r.memMb) +
                    (and?.memMb ?? 0) +
                    s.memMb <=
                budget &&
            (slots < m.slots || s.light && lanes < m.lanes);
      }

      return parts.any(
        (List<SchedRunning> p) =>
            fits(other, p) && !fits(other, p, and: urgent),
      );
    }

    if (waiting.any(
          (UrgentStream s) =>
              s.urgent &&
              room(s) &&
              !waiting.any((UrgentStream o) => !o.urgent && inTheWay(s, o)),
        ) &&
        !waiting.any(
          (UrgentStream s) => !s.urgent && s.memMb <= besideUrgent,
        )) {
      out.wasted += minutes;
    }
    if (running.isEmpty && waiting.any(room)) out.empty += minutes;
    for (final (UrgentStream s, SchedRunning _) in running.values) {
      out.ran[s.name] = (out.ran[s.name] ?? 0) + minutes;
    }
    if (foreignUntil <= now) usable += next - now;
    double had(bool urgent) {
      final Iterable<(UrgentStream, SchedRunning)> of = running.values.where(
        (r) => r.$1.urgent == urgent,
      );
      final int lanes = of.where((r) => r.$2.light).length;
      return minutes *
          <double>[
            (of.length - lanes) / m.slots,
            if (m.lanes > 0) lanes / m.lanes,
            if (m.budgetMb case final int mb) mbOf(of) / mb,
          ].reduce(math.max);
    }

    out
      ..othersHad += had(false)
      ..urgentHad += had(true);
    now = next;
    running.removeWhere((String id, (UrgentStream, SchedRunning) r) {
      if (r.$2.startedUs + takesUs[id]! > now) return false;
      if (m.foreignMin > 0 && !r.$2.light) {
        foreignUntil = now + m.foreignMin * kUrgentPlayMin;
      }
      jobs.remove(id);
      takesUs.remove(id);
      return true;
    });
  }
  gap(true);
  gap(false);
  for (final (UrgentStream s, SchedJob j) in jobs.values) {
    if (j.pending.isEmpty) continue;
    out.waited[s.name] = math.max(
      out.waited[s.name] ?? 0,
      (now - j.submittedUs) / kUrgentPlayMin,
    );
  }
  return out;
}

SchedJob urgentStreamJob(
  UrgentStream s,
  String id, {
  required int submittedUs,
  required bool running,
  required int? blockedUs,
}) => SchedJob(
  id: id,
  session: id,
  kind: s.light ? SchedJobKind.analyze : SchedJobKind.build,
  light: s.light,
  submittedUs: submittedUs,
  pending: <SchedUnit>[
    if (!running) SchedUnit(id: 0, path: id, weightMs: s.minutes * 60000),
  ],
  running: running ? 1 : 0,
  flutterVersion: '3.50.0',
  memMb: s.memMb,
  capMb: 40000,
  priority: s.priority,
  blockedSinceUs: blockedUs,
);

/// A machine and work for it, drawn by [rnd]. [offEstimate]: memory is short,
/// there is more than one kind of urgent work, one of them always takes 2 to 4
/// times its estimate, and hardly any of the rest what it is estimated at.
(UrgentMachine, List<UrgentStream> others, List<UrgentStream> urgent)
drawnUrgentCase(
  math.Random rnd, {
  required bool foreign,
  bool offEstimate = false,
}) {
  T pick<T>(List<T> of) => of[rnd.nextInt(of.length)];
  final int? budget = pick(<int?>[
    if (!offEstimate) null,
    20480,
    30720,
    49152,
    if (!offEstimate) 98304,
  ]);
  double? takes(String name, int i) => !offEstimate
      ? 1
      : name == 'u' && i == 0
      ? pick(<double>[2, 2.5, 3, 4])
      : pick(<double?>[null, null, 1, 0.4, 2.5]);
  int mem() =>
      1024 * (4 + rnd.nextInt(17)).clamp(1, (budget ?? 1 << 20) ~/ 1024);
  List<UrgentStream> streams(
    String name,
    int most,
    List<SchedPriority> of,
    List<int> minutes, {
    int least = 1,
  }) => <UrgentStream>[
    for (int i = 0, n = least + rnd.nextInt(most + 1 - least); i < n; i++)
      UrgentStream(
        '$name$i-',
        pick(of),
        minutes: pick(minutes),
        memMb: mem(),
        light: rnd.nextInt(3) == 0,
        waiting: offEstimate ? 3 : 5,
        takes: takes(name, i),
        seed: offEstimate ? rnd.nextInt(1 << 20) : 0,
      ),
  ];
  return (
    (
      slots: 1 + rnd.nextInt(4),
      lanes: rnd.nextInt(3),
      budgetMb: budget,
      foreignMin: foreign ? pick(<int>[3, 10, 40]) : 0,
    ),
    streams(
      'o',
      3,
      <SchedPriority>[SchedPriority.gate, SchedPriority.normal],
      <int>[1, 3, 5, 12, 15, 30],
    ),
    streams(
      'u',
      offEstimate ? 3 : 2,
      <SchedPriority>[SchedPriority.urgent],
      offEstimate ? <int>[2, 3, 7, 12, 30] : <int>[2, 3, 10, 40, 90],
      least: offEstimate ? 2 : 1,
    ),
  );
}
