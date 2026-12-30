// tests-for-changes: fushi/tool/sched/**
//
// What an endless stream of urgent work leaves the others, and what they leave
// it (tool/sched/sched_share.dart), on machines and with work drawn at random:
// days of it played through (sched_urgent_days.dart), every batch taking what it
// was estimated at. Where they do not: sched_urgent_estimates_test.dart.

import 'dart:math' as math;

import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_policy.dart';
import '../../tool/sched/sched_share.dart';
import '../../tool/sched/sched_urgent.dart';
import '../../tool/test_flow/dist_plan.dart' show DistPlatform;
import 'sched_urgent_days.dart';

const int _graceMin = 15;

int _longest(List<UrgentStream> of) =>
    of.fold<int>(0, (int n, UrgentStream s) => math.max(n, s.minutes));

/// Of random cases: enough of them to have every mix, few enough to run in
/// two minutes.
const int _seeds = 6;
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
          final (
            UrgentMachine m,
            List<UrgentStream> others,
            List<UrgentStream> urgent,
          ) = drawnUrgentCase(
            rnd,
            foreign: foreign,
          );
          final UrgentPlayed both = playUrgent(m, <UrgentStream>[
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
              foreign ? playUrgent(m, others, hours: _hours).empty : 0,
            ),
            reason: what,
          );
          if (foreign) continue;

          // What each would have of the machine by itself.
          final double had =
              both.othersHad / playUrgent(m, others, hours: _hours).othersHad;
          final double got =
              both.urgentHad / playUrgent(m, urgent, hours: _hours).urgentHad;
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

  test('what is owed is paid though another of theirs would claim the memory '
      'of the one that a small urgent batch leaves none', () {
    // The gate runs its analyzes one by one: whose turn is next has the memory
    // kept free. Beside a small build the other one had none either, claimed
    // too, and so was taken for kept out by it: half and half, which is never
    // paid, and the big build got one batch in 30 hours.
    const UrgentStream big = UrgentStream(
      'big',
      SchedPriority.urgent,
      minutes: 10,
      memMb: 18432,
    );
    final UrgentPlayed both = playUrgent(
      (slots: 4, lanes: 1, budgetMb: 30720, foreignMin: 0),
      const <UrgentStream>[
        UrgentStream('small', SchedPriority.urgent, minutes: 3, memMb: 4096),
        big,
        UrgentStream(
          'long',
          SchedPriority.gate,
          minutes: 15,
          memMb: 13312,
          light: true,
        ),
        UrgentStream(
          'short',
          SchedPriority.gate,
          minutes: 12,
          memMb: 16384,
          light: true,
        ),
      ],
      hours: 30,
    );
    final String what = '${both.batches}, waited ${both.waited}';
    expect(both.ran['big'], greaterThan(0.4 * 30 * 60), reason: what);
    expect(both.ran['short'], greaterThan(0.4 * 30 * 60), reason: what);
  });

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
        int now = kUrgentPlayStart;
        final Map<String, SchedJob> jobs = <String, SchedJob>{};
        final Map<String, UrgentStream> of = <String, UrgentStream>{};
        for (int i = 0; i < 8; i++) {
          final UrgentStream s = UrgentStream(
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
          jobs[s.name] = urgentStreamJob(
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
              jobs[p.job] = urgentStreamJob(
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
