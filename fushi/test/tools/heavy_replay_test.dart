// tool/test_flow/heavy_replay.dart: the recorded runs queued again by the
// scheduler's own placement policy in simulated time (`heavy.dart --replay`).

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_history.dart';
import '../../tool/test_flow/heavy_replay.dart';

final DateTime _t0 = DateTime.utc(2026, 11, 18, 12);

/// A run submitted [at] seconds after [_t0] that queued [queued] s and ran
/// [ran] s.
HeavyHistoryEntry _run({
  required int at,
  required int ran,
  int queued = 0,
  String kind = 'test',
  int? bookMb = 6144,
  int? staticMb,
  int? peakMb,
  String? cwd,
  HeavyRanWhere where = HeavyRanWhere.here,
}) => HeavyHistoryEntry(
  at: _t0.add(Duration(seconds: at + queued + ran)),
  kind: kind,
  label: kind,
  where: where,
  queued: Duration(seconds: queued),
  ran: Duration(seconds: ran),
  exitCode: 0,
  bookMb: bookMb,
  staticMb: staticMb,
  peakMb: peakMb,
  cwd: cwd,
);

Map<int, int> _replay(
  List<HeavyHistoryEntry> entries, {
  int slots = 3,
  int? budgetMb = 32768,
  List<int>? books,
}) => replayHeavyHistory(
  entries,
  slots: slots,
  budgetMb: budgetMb,
  books: books,
).map((int i, Duration d) => MapEntry<int, int>(i, d.inSeconds));

void main() {
  test('runs that fit start at once', () {
    expect(
      _replay(<HeavyHistoryEntry>[
        _run(at: 0, ran: 100),
        _run(at: 0, ran: 100),
        _run(at: 0, ran: 100, kind: 'analyze', bookMb: 8192),
      ]),
      <int, int>{0: 0, 1: 0, 2: 0},
    );
  });

  test('a run waits for the slot until the run holding it ends, exactly', () {
    final Map<int, int> q = _replay(<HeavyHistoryEntry>[
      _run(at: 0, ran: 100),
      _run(at: 0, ran: 100),
      _run(at: 30, ran: 10),
    ], slots: 1);
    expect(q.keys, unorderedEquals(<int>[0, 1, 2]));
    // One of the first two starts at 0, the other at 100; the third, submitted
    // at 30, starts when a slot frees (100 or 200).
    expect(
      <int>[q[0]!, q[1]!]..sort(),
      anyOf(equals(<int>[0, 100]), equals(<int>[0, 110])),
    );
    expect(q[2], anyOf(70, 170));
  });

  test('analyze takes a light lane while every regular slot is busy', () {
    expect(
      _replay(<HeavyHistoryEntry>[
        _run(at: 0, ran: 100),
        _run(at: 0, ran: 100, kind: 'analyze', bookMb: 8192),
      ], slots: 1),
      <int, int>{0: 0, 1: 0},
    );
  });

  test('the memory budget, not the slots, keeps the third test waiting', () {
    final Map<int, int> q = _replay(<HeavyHistoryEntry>[
      _run(at: 0, ran: 100),
      _run(at: 0, ran: 100),
      _run(at: 0, ran: 100),
    ], budgetMb: 16384);
    expect(q.values.toList()..sort(), <int>[0, 0, 100]);
  });

  test('bookings given replace the recorded ones', () {
    final List<HeavyHistoryEntry> runs = <HeavyHistoryEntry>[
      _run(at: 0, ran: 100),
      _run(at: 0, ran: 100),
      _run(at: 0, ran: 100),
    ];
    expect(
      _replay(runs, budgetMb: 16384, books: <int>[4096, 4096, 4096]),
      <int, int>{0: 0, 1: 0, 2: 0},
    );
  });

  test('two build-writing runs of one checkout do not overlap; of two '
      'checkouts they do', () {
    final Map<int, int> same = _replay(<HeavyHistoryEntry>[
      _run(at: 0, ran: 100, cwd: 'D:/a'),
      _run(at: 0, ran: 100, cwd: 'D:/a'),
    ]);
    expect(same.values.toList()..sort(), <int>[0, 100]);
    expect(
      _replay(<HeavyHistoryEntry>[
        _run(at: 0, ran: 100, cwd: 'D:/a'),
        _run(at: 0, ran: 100, cwd: 'D:/b'),
      ]),
      <int, int>{0: 0, 1: 0},
    );
  });

  test('runs that went to another machine are left out', () {
    expect(
      _replay(<HeavyHistoryEntry>[
        _run(at: 0, ran: 100),
        _run(at: 0, ran: 100, queued: 30, where: HeavyRanWhere.elsewhere),
      ], slots: 1),
      <int, int>{0: 0},
    );
  });

  test(
    'a run that recorded no booking (a build) books the largest ceiling',
    () {
      expect(heavyReplayStaticBook(_run(at: 0, ran: 1, bookMb: null)), 16384);
      expect(
        heavyReplayStaticBook(
          _run(at: 0, ran: 1, bookMb: 6400, staticMb: 8192),
        ),
        8192,
      );
    },
  );

  test('measured bookings use only the runs that ended before the run was '
      'submitted', () {
    final List<HeavyHistoryEntry> runs = <HeavyHistoryEntry>[
      for (int i = 0; i < kHeavyMeasuredMinSamples; i++)
        _run(at: i * 100, ran: 60, kind: 'analyze', bookMb: 8192, peakMb: 5599),
      _run(
        at: kHeavyMeasuredMinSamples * 100,
        ran: 60,
        kind: 'analyze',
        bookMb: 8192,
        peakMb: 5599,
      ),
      _run(at: 5000, ran: 60, kind: 'build', bookMb: null, peakMb: 900),
    ];
    final List<int> books = heavyReplayMeasuredBooks(runs);
    // Not enough runs on record yet for the first twenty.
    expect(books.take(kHeavyMeasuredMinSamples), everyElement(8192));
    expect(books[kHeavyMeasuredMinSamples], 6400);
    expect(books.last, 16384);
  });

  test('the report puts the recorded queue next to the replayed one', () {
    final List<HeavyHistoryEntry> runs = <HeavyHistoryEntry>[
      _run(at: 0, ran: 100),
      _run(at: 0, ran: 10, queued: 5),
      _run(at: 0, ran: 10, queued: 30, where: HeavyRanWhere.elsewhere),
    ];
    final String report = renderHeavyReplay(
      runs,
      replayHeavyHistory(runs, slots: 1, budgetMb: 32768),
      days: 7,
      slots: 1,
      budgetMb: 32768,
    );
    expect(report, contains('replay of the last 7 day(s)'));
    expect(report, contains('1 slot(s)'));
    expect(report, contains('test        2 run(s)  recorded p50 0s'));
    expect(report, contains('replay   p50 0s'));
    expect(report, isNot(contains('never started')));
  });
}
