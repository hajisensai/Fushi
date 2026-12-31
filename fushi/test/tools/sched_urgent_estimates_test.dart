// tests-for-changes: fushi/tool/sched/**
//
// What sched_urgent_share_test.dart asks, where the batches do not take what
// they were estimated at. An estimate is the median of a whole kind of work, so
// a cold build is over twice of it each time, and nothing corrects that
// (2026-12-30: urgent work that was to be "over soon" went on one batch after
// the other through the others' turn; a merge gate got no batch in 40 hours).

import 'dart:math' as math;

import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart';
import 'sched_urgent_days.dart';

const int _graceMin = 15;

/// Together with those of sched_urgent_share_test.dart 168 random cases.
const int _seeds = 6;
const int _casesEach = 14;

const UrgentMachine _gb40 = (
  slots: 2,
  lanes: 2,
  budgetMb: 30720,
  foreignMin: 0,
);
const UrgentMachine _gb64 = (
  slots: 3,
  lanes: 2,
  budgetMb: 49152,
  foreignMin: 0,
);

UrgentStream _stream(
  String name,
  SchedPriority priority,
  int minutes,
  int memMb, {
  double? takes = 1,
  bool light = false,
}) => UrgentStream(
  name,
  priority,
  minutes: minutes,
  memMb: memMb,
  takes: takes,
  light: light,
  waiting: 3,
  seed: memMb + minutes,
);

/// Plays it through, looking again every [lookMin] minutes though nothing has
/// happened: where the end expected of a batch that is late moves on, only who
/// looks again sees it. Neither side may wait longer than the other's turn. What
/// each has of what it has by itself.
({double others, double urgent, String what}) _part(
  UrgentMachine m,
  List<UrgentStream> urgent,
  List<UrgentStream> others, {
  required int hours,
  required int lookMin,
  String name = '',
}) {
  UrgentPlayed play(List<UrgentStream> of) =>
      playUrgent(m, of, hours: hours, lookMin: lookMin);
  final UrgentPlayed both = play(<UrgentStream>[...urgent, ...others]);
  final double had = both.othersHad / play(others).othersHad;
  final double got = both.urgentHad / play(urgent).urgentHad;
  final double batch = both.urgentLongest;
  final double own = both.othersLongest;
  final String what =
      '$name $m\n$urgent\n$others\nof what each has by itself: others $had, '
      'urgent $got; longest from start to start: others ${both.othersGap}, '
      'urgent ${both.urgentGap} min; longest batch: others $own, urgent '
      '$batch; batches: ${both.batches}';
  expect(
    both.othersGap,
    lessThanOrEqualTo(own + 2 * _graceMin + batch),
    reason: what,
  );
  expect(
    both.urgentGap,
    lessThanOrEqualTo(batch + (_graceMin + own + batch) + own),
    reason: what,
  );
  expect(both.empty, 0, reason: what);
  return (others: had, urgent: got, what: what);
}

void _halfEach(
  UrgentMachine m,
  List<UrgentStream> urgent,
  List<UrgentStream> others, {
  double least = 0.4,
}) {
  final ({double others, double urgent, String what}) p = _part(
    m,
    urgent,
    others,
    hours: 40,
    lookMin: 1,
  );
  expect(p.others, greaterThan(0.48), reason: p.what);
  expect(p.urgent, greaterThan(least), reason: p.what);
}

void main() {
  // [takes]: times the estimate; null: 0.4 to 6 times, each batch its own.
  for (final (
        String name,
        UrgentMachine m,
        double? takes,
        (int, int) buildMinMb,
        (int, int) analyzeMinMb,
        int gateMb,
      )
      in <(String, UrgentMachine, double?, (int, int), (int, int), int)>[
        ('40 GB, takes 2.5', _gb40, 2.5, (4, 14336), (3, 14336), 20000),
        ('40 GB, takes 4', _gb40, 4, (3, 14336), (2, 14336), 20000),
        ('40 GB, takes 0.4-6', _gb40, null, (5, 14336), (3, 14336), 20000),
        ('64 GB, takes 2', _gb64, 2, (6, 16384), (4, 14336), 36000),
        ('64 GB, takes 3', _gb64, 3, (4, 16384), (2, 14336), 36000),
        ('64 GB, takes 0.4-6', _gb64, null, (5, 16384), (3, 14336), 36000),
      ]) {
    test('urgent builds and analyzes leave a gate that needs the room of both '
        'its half: $name times what is expected', () {
      _halfEach(
        m,
        <UrgentStream>[
          _stream(
            'build',
            SchedPriority.urgent,
            buildMinMb.$1,
            buildMinMb.$2,
            takes: takes,
          ),
          _stream(
            'analyze',
            SchedPriority.urgent,
            analyzeMinMb.$1,
            analyzeMinMb.$2,
            takes: takes,
            light: true,
          ),
        ],
        <UrgentStream>[_stream('gate', SchedPriority.gate, 5, gateMb)],
        // Six times 5 minutes are more than a turn, and its next batch has to
        // wait for the memory first.
        least: takes == null ? 0.35 : 0.4,
      );
    });
  }

  for (final double takes in <double>[1, 3]) {
    test('one that leaves the next of the others room, but not the one who '
        'then claims it, is not let in beside each batch of theirs '
        '(takes $takes)', () {
      _halfEach(
        (slots: 4, lanes: 1, budgetMb: 20480, foreignMin: 0),
        <UrgentStream>[
          _stream('urgent', SchedPriority.urgent, 12, 6144, takes: takes),
        ],
        <UrgentStream>[
          _stream('big', SchedPriority.gate, 12, 15360),
          _stream('small', SchedPriority.gate, 3, 14336),
        ],
      );
    });
  }

  for (final double takes in <double>[1, 4]) {
    test('the one slot is not given away while an urgent build waits for the '
        'memory of analyzes (takes $takes)', () {
      _halfEach(
        (slots: 1, lanes: 2, budgetMb: 20480, foreignMin: 0),
        <UrgentStream>[
          _stream('urgent', SchedPriority.urgent, 30, 14336, takes: takes),
        ],
        <UrgentStream>[
          _stream(
            'analyze',
            SchedPriority.gate,
            1,
            7168,
            takes: null,
            light: true,
          ),
          _stream('build', SchedPriority.normal, 5, 5120),
        ],
      );
    });
  }

  final List<double> othersOf = <double>[];
  final List<double> urgentOf = <double>[];
  for (int seed = 0; seed < _seeds; seed++) {
    test(
      'batches that take 0.4 to 6 times their estimate, and urgent ones that '
      'always take 2 to 4 times: neither side waits longer than the other\'s '
      'turn, and each has its part (${seed + 1} of $_seeds)',
      () {
        final math.Random rnd = math.Random(20261231 + seed);
        for (int n = 0; n < _casesEach; n++) {
          final (
            UrgentMachine m,
            List<UrgentStream> others,
            List<UrgentStream> urgent,
          ) = drawnUrgentCase(
            rnd,
            foreign: false,
            offEstimate: true,
          );
          final ({double others, double urgent, String what}) p = _part(
            m,
            urgent,
            others,
            hours: 30,
            lookMin: 3,
            name: 'seed $seed case $n',
          );
          expect(p.others, greaterThan(0.4), reason: p.what);
          expect(p.urgent, greaterThan(0.25), reason: p.what);
          othersOf.add(p.others);
          urgentOf.add(p.urgent);
        }
      },
      timeout: const Timeout(Duration(minutes: 4)),
    );
  }

  test('over all of them: half each', () {
    double least(List<double> of, double part) =>
        (of.toList()..sort())[(of.length * part).floor()];
    printOnFailure('others $othersOf\nurgent $urgentOf');
    expect(othersOf, hasLength(_seeds * _casesEach));
    expect(least(othersOf, 0.1), greaterThan(0.47));
    expect(least(othersOf, 0.5), greaterThan(0.49));
    expect(least(urgentOf, 0.1), greaterThan(0.42));
    expect(least(urgentOf, 0.5), greaterThan(0.48));
  });
}
