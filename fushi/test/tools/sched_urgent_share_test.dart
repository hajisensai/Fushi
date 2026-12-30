// tests-for-changes: fushi/tool/sched/**
//
// What an endless stream of urgent work leaves the others, and what they leave
// it (tool/sched/sched_share.dart), on machines and with work drawn at random:
// days of [schedPlace] played through, the account kept as the daemon keeps it.
// Nothing here asks the account what it thinks: only what ran counts.

import 'dart:math' as math;

import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_share.dart';
import '../../tool/sched/sched_urgent.dart';
import '../../tool/test_flow/dist_plan.dart' show DistPlatform;

const int _min = 60 * 1000000;
const int _start = 1000 * _min;
const int _graceMin = 15;

/// Work of one kind that never ends: [waiting] jobs of [minutes] at any time.
class _Stream {
  const _Stream(
    this.name,
    this.priority, {
    required this.minutes,
    required this.memMb,
    this.light = false,
    this.waiting = 5,
    this.once,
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

  bool get urgent => priority == SchedPriority.urgent;

  @override
  String toString() =>
      '$name: ${priority.name} ${light ? 'analyze' : 'build'} '
      '$minutes min $memMb MB';
}

/// The machine of a case. [foreignMin]: after every batch in a slot another
/// scheduler has all its slots for so long.
typedef _Machine = ({int slots, int lanes, int? budgetMb, int foreignMin});

class _Result {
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

  /// Minutes in which what lay idle had room for an urgent job that waited, and
  /// no other job waited that could have any of it, now or once the others' own
  /// work has ended.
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

_Result _play(_Machine m, List<_Stream> streams, {required int hours}) {
  int now = _start;
  int seq = 0;
  int foreignUntil = 0;
  final _Result out = _Result();
  final Map<String, (_Stream, SchedJob)> jobs = <String, (_Stream, SchedJob)>{};
  final Map<String, int> made = <String, int>{};
  final Map<String, (_Stream, SchedRunning)> running =
      <String, (_Stream, SchedRunning)>{};
  SchedShare owed = kSchedUrgentNone;
  int usable = 0;
  final Map<bool, int> lastStart = <bool, int>{true: 0, false: 0};
  void gap(bool urgent) {
    final double minutes = (usable - lastStart[urgent]!) / _min;
    if (urgent) {
      out.urgentGap = math.max(out.urgentGap, minutes);
    } else {
      out.othersGap = math.max(out.othersGap, minutes);
    }
    lastStart[urgent] = usable;
  }

  void fill() {
    for (final _Stream s in streams) {
      int have = jobs.values
          .where((r) => r.$1 == s && r.$2.pending.isNotEmpty)
          .length;
      while (have++ < s.waiting && (made[s.name] ?? 0) < (s.once ?? 1 << 30)) {
        made[s.name] = (made[s.name] ?? 0) + 1;
        final String id = '${s.name}${seq++}';
        jobs[id] = (
          s,
          _job(s, id, submittedUs: now, running: false, blockedUs: null),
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

  final int untilUs = _start + hours * 60 * _min;
  while (now < untilUs) {
    while (true) {
      fill();
      final List<SchedPlacement> ps = schedPlace(
        world(),
        extras: SchedWorldExtras(urgent: owed),
      );
      for (final SchedPlacement p in ps) {
        final (_Stream s, SchedJob j) = jobs[p.job]!;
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
          _job(
            s,
            p.job,
            submittedUs: j.submittedUs,
            running: true,
            blockedUs: null,
          ),
        );
        gap(s.urgent);
        out.batches[s.name] = (out.batches[s.name] ?? 0) + 1;
        out.waited[s.name] = math.max(
          out.waited[s.name] ?? 0,
          (now - j.submittedUs) / _min,
        );
      }
      owed = schedUrgentSettle(world(), owed).owed;
      if (ps.isEmpty) break;
    }
    // As the daemon does: since when nothing but memory keeps a job off.
    final SchedWorld w = world();
    for (final MapEntry<String, (_Stream, SchedJob)> e
        in jobs.entries.toList()) {
      final (_Stream s, SchedJob j) = e.value;
      if (j.pending.isEmpty) continue;
      final List<SchedNodeWait> why = schedWaits(
        w,
        j.id,
        extras: SchedWorldExtras(urgent: owed),
      );
      final bool memory =
          why.isNotEmpty &&
          why.every((SchedNodeWait n) => n.kind == SchedWaitKind.memory);
      if (memory == (j.blockedSinceUs != null)) continue;
      jobs[e.key] = (
        s,
        _job(
          s,
          j.id,
          submittedUs: j.submittedUs,
          running: false,
          blockedUs: memory ? now : null,
        ),
      );
    }

    int next = untilUs;
    for (final (_Stream s, SchedRunning r) in running.values) {
      next = math.min(next, r.startedUs + s.minutes * _min);
    }
    if (foreignUntil > now) next = math.min(next, foreignUntil);
    if (owed.turnUs case final int us when us > now) next = math.min(next, us);

    // What is free, seen from outside.
    final int slots = foreignUntil > now
        ? 0
        : m.slots - running.values.where((r) => !r.$2.light).length;
    final int lanes = m.lanes - running.values.where((r) => r.$2.light).length;
    int mbOf(Iterable<(_Stream, SchedRunning)> of) =>
        of.fold<int>(0, (int n, r) => n + r.$2.memMb);
    final int budget = m.budgetMb ?? 1 << 30;
    final int free = budget - mbOf(running.values);
    final int besideUrgent =
        budget - mbOf(running.values.where((r) => r.$1.urgent));
    bool room(_Stream s) =>
        s.memMb <= free && (s.light && lanes > 0 || slots > 0);
    final Set<_Stream> waiting = <_Stream>{
      for (final r in jobs.values)
        if (r.$2.pending.isNotEmpty) r.$1,
    };
    final double minutes = (next - now) / _min;
    if (waiting.any((_Stream s) => s.urgent && room(s)) &&
        !waiting.any((_Stream s) => !s.urgent && s.memMb <= besideUrgent)) {
      out.wasted += minutes;
    }
    if (running.isEmpty && waiting.any(room)) out.empty += minutes;
    for (final (_Stream s, SchedRunning _) in running.values) {
      out.ran[s.name] = (out.ran[s.name] ?? 0) + minutes;
    }
    if (foreignUntil <= now) usable += next - now;
    double had(bool urgent) {
      final Iterable<(_Stream, SchedRunning)> of = running.values.where(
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
    running.removeWhere((String id, (_Stream, SchedRunning) r) {
      if (r.$2.startedUs + r.$1.minutes * _min > now) return false;
      if (m.foreignMin > 0 && !r.$2.light) {
        foreignUntil = now + m.foreignMin * _min;
      }
      jobs.remove(id);
      return true;
    });
  }
  gap(true);
  gap(false);
  for (final (_Stream s, SchedJob j) in jobs.values) {
    if (j.pending.isEmpty) continue;
    out.waited[s.name] = math.max(
      out.waited[s.name] ?? 0,
      (now - j.submittedUs) / _min,
    );
  }
  return out;
}

SchedJob _job(
  _Stream s,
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

/// A machine and work for it, drawn by [rnd].
(_Machine, List<_Stream> others, List<_Stream> urgent) _drawn(
  math.Random rnd, {
  required bool foreign,
}) {
  T pick<T>(List<T> of) => of[rnd.nextInt(of.length)];
  final int? budget = pick(<int?>[null, 20480, 30720, 49152, 98304]);
  int mem() =>
      1024 * (4 + rnd.nextInt(17)).clamp(1, (budget ?? 1 << 20) ~/ 1024);
  List<_Stream> streams(
    String name,
    int most,
    List<SchedPriority> of,
    List<int> minutes,
  ) => <_Stream>[
    for (int i = 0, n = 1 + rnd.nextInt(most); i < n; i++)
      _Stream(
        '$name$i-',
        pick(of),
        minutes: pick(minutes),
        memMb: mem(),
        light: rnd.nextInt(3) == 0,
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
      2,
      <SchedPriority>[SchedPriority.urgent],
      <int>[2, 3, 10, 40, 90],
    ),
  );
}

int _longest(List<_Stream> of) =>
    of.fold<int>(0, (int n, _Stream s) => math.max(n, s.minutes));

/// Of random cases: enough of them to have every mix, few enough to run in a
/// minute.
const int _seeds = 4;
const int _casesEach = 14;
const int _hours = 30;

void main() {
  final List<double> othersOf = <double>[];
  final List<double> urgentOf = <double>[];
  final List<double> wastedOf = <double>[];

  for (int seed = 0; seed < _seeds; seed++) {
    test(
      'work without end of both sides, on any machine: neither waits longer '
      'than the other\'s turn, and each has its part (${seed + 1} of $_seeds)',
      () {
        final math.Random rnd = math.Random(20261230 + seed);
        for (int n = 0; n < _casesEach; n++) {
          final bool foreign = n % 5 == 4;
          final (_Machine m, List<_Stream> others, List<_Stream> urgent) =
              _drawn(rnd, foreign: foreign);
          final _Result both = _play(m, <_Stream>[
            ...urgent,
            ...others,
          ], hours: _hours);
          final String what =
              'seed $seed case $n: $m\n$urgent\n$others\nlongest from start to '
              'start: others ${both.othersGap}, urgent ${both.urgentGap} min; '
              'room for urgent work idle ${both.wasted} min, everything '
              '${both.empty}; ran: ${both.ran}';
          // What sched_share.dart promises. [batch] of the urgent work, [own]
          // of the others.
          final int batch = _longest(urgent);
          final int own = _longest(others);
          expect(
            both.othersGap,
            lessThanOrEqualTo(own + 2 * _graceMin + batch),
            reason: what,
          );
          // Its batch, what is owed after one, and what runs then.
          expect(
            both.urgentGap,
            lessThanOrEqualTo(batch + (_graceMin + own + batch) + own),
            reason: what,
          );
          // Nothing runs only while an ordinary job has the memory kept free
          // though another scheduler has the slots: that is so without urgent
          // work too.
          expect(
            both.empty,
            lessThanOrEqualTo(
              foreign ? _play(m, others, hours: _hours).empty : 0,
            ),
            reason: what,
          );
          if (foreign) continue;

          // What each would have of the machine by itself.
          final double had =
              both.othersHad / _play(m, others, hours: _hours).othersHad;
          final double got =
              both.urgentHad / _play(m, urgent, hours: _hours).urgentHad;
          final double wasted = both.wasted / (_hours * 60);
          expect(had, greaterThan(0.35), reason: what);
          expect(got, greaterThan(0.25), reason: what);
          expect(wasted, lessThan(0.2), reason: what);
          othersOf.add(had);
          urgentOf.add(got);
          wastedOf.add(wasted);
        }
      },
      timeout: const Timeout(Duration(minutes: 4)),
    );
  }

  test(
    'how long somebody is told he waits is how long he does, whoever\'s turn '
    'it is and becomes',
    () {
      final math.Random rnd = math.Random(11);
      int told = 0;
      for (int n = 0; n < 150; n++) {
        final SchedNode node = SchedNode(
          name: kSchedLocalNode,
          platform: DistPlatform.linux,
          capabilities: const <String>{},
          slots: 1 + rnd.nextInt(3),
          lightSlots: rnd.nextInt(3),
          memBudgetMb: 30720,
          speed: 1,
        );
        int now = _start;
        final Map<String, SchedJob> jobs = <String, SchedJob>{};
        final Map<String, _Stream> of = <String, _Stream>{};
        for (int i = 0; i < 8; i++) {
          final _Stream s = _Stream(
            'j$i',
            const <SchedPriority>[
              SchedPriority.urgent,
              SchedPriority.urgent,
              SchedPriority.gate,
              SchedPriority.normal,
              SchedPriority.normal,
            ][rnd.nextInt(5)],
            minutes: 1 + rnd.nextInt(50),
            memMb: 4000 + 1000 * rnd.nextInt(13),
            light: rnd.nextInt(3) == 0,
          );
          of[s.name] = s;
          jobs[s.name] = _job(
            s,
            s.name,
            submittedUs: now - i,
            running: false,
            blockedUs: null,
          );
        }
        final Map<String, SchedRunning> running = <String, SchedRunning>{};
        SchedShare owed = kSchedUrgentNone;
        SchedWorld world() => SchedWorld(
          nowUs: now,
          nodes: <SchedNode>[node],
          jobs: jobs.values.toList(),
          running: running.values.toList(),
        );
        Map<String, int>? due;
        while (jobs.isNotEmpty) {
          while (true) {
            final List<SchedPlacement> ps = schedPlace(
              world(),
              extras: SchedWorldExtras(urgent: owed),
            );
            for (final SchedPlacement p in ps) {
              expect(
                due == null ? now : due[p.job],
                now,
                reason: '$n: ${p.job} of ${of.values.toList()} on $node',
              );
              running[p.job] = SchedRunning(
                task: 't${p.job}',
                job: p.job,
                node: p.node,
                slot: p.slot,
                light: p.light,
                units: p.units,
                memMb: p.memMb,
                startedUs: now,
                estMs: p.estMs,
              );
              jobs[p.job] = _job(
                of[p.job]!,
                p.job,
                submittedUs: jobs[p.job]!.submittedUs,
                running: true,
                blockedUs: null,
              );
            }
            owed = schedUrgentSettle(world(), owed).owed;
            if (ps.isEmpty) break;
          }
          due ??= <String, int>{
            for (final SchedJob j in jobs.values)
              if (j.pending.isNotEmpty)
                j.id:
                    now +
                    schedEta(
                      world(),
                      j.id,
                      extras: SchedWorldExtras(urgent: owed),
                    )!.inMicroseconds,
          };
          now = <int>[
            for (final SchedRunning r in running.values)
              r.startedUs + r.estMs * 1000,
            if (owed.turnUs case final int us when us > now) us,
          ].reduce(math.min);
          running.removeWhere((String id, SchedRunning r) {
            if (r.startedUs + r.estMs * 1000 > now) return false;
            jobs.remove(id);
            return true;
          });
        }
        told += due!.length;
      }
      expect(told, greaterThan(400));
    },
  );

  test('over all of them: half each, and nothing idle', () {
    double least(List<double> of, double part) =>
        (of.toList()..sort())[(of.length * part).floor()];
    double mean(List<double> of) =>
        of.fold<double>(0, (double n, double v) => n + v) / of.length;
    printOnFailure('others $othersOf\nurgent $urgentOf\nwasted $wastedOf');
    expect(othersOf, hasLength(greaterThan(_seeds * _casesEach ~/ 2)));
    expect(least(othersOf, 0.1), greaterThan(0.47));
    expect(least(othersOf, 0.5), greaterThan(0.49));
    expect(least(urgentOf, 0.1), greaterThan(0.35));
    expect(least(urgentOf, 0.5), greaterThan(0.48));
    expect(mean(wastedOf), lessThan(0.02));
  });
}
