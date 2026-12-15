// tool/test_flow/heavy_history.dart heavyMeasuredBookMb: what a run books
// once enough runs of its class were measured on this machine.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_history.dart';

final DateTime _now = DateTime.utc(2026, 11, 18, 12);

HeavyHistoryEntry _run({
  String kind = 'analyze',
  HeavyRanWhere where = HeavyRanWhere.here,
  int? bookMb = 8192,
  int? staticMb,
  int? peakMb = 5000,
  int ran = 200,
  Duration ago = const Duration(hours: 1),
}) => HeavyHistoryEntry(
  at: _now.subtract(ago),
  kind: kind,
  label: 'flutter $kind',
  where: where,
  queued: Duration.zero,
  ran: Duration(seconds: ran),
  exitCode: 0,
  bookMb: bookMb,
  staticMb: staticMb,
  peakMb: peakMb,
);

int? _measured(
  List<HeavyHistoryEntry> history, {
  String kind = 'analyze',
  int staticMb = 8192,
  int capMb = 16384,
}) => heavyMeasuredBookMb(
  history,
  kind: kind,
  staticMb: staticMb,
  capMb: capMb,
  now: _now,
);

void main() {
  test('too few measured runs: the fixed booking stands', () {
    expect(
      _measured(<HeavyHistoryEntry>[
        for (int i = 0; i < kHeavyMeasuredMinSamples - 1; i++) _run(),
      ]),
      isNull,
    );
  });

  test('books the p95 of the peaks plus a tenth, rounded up to 256 MB', () {
    // 100 runs peaking at 4001..4100 MB: p95 is 4095, +10% = 4504.5 -> 4608.
    expect(
      _measured(<HeavyHistoryEntry>[
        for (int i = 1; i <= 100; i++) _run(peakMb: 4000 + i),
      ]),
      4608,
    );
  });

  test('the measured analyze booking of 2026-11-15..18 (p95 5599 MB)', () {
    expect(
      _measured(<HeavyHistoryEntry>[
        for (int i = 0; i < 190; i++) _run(peakMb: 5100),
        for (int i = 0; i < 12; i++) _run(peakMb: 5599),
      ]),
      6400,
    );
  });

  test('lines of tools that took the lease themselves are no samples', () {
    // dist_test's local worker / pre_push_check / flutter_test_failures: the
    // peak is their whole tool's, not one run of the class.
    HeavyHistoryEntry via(int peakMb) => HeavyHistoryEntry(
      at: _now.subtract(const Duration(hours: 1)),
      kind: 'analyze',
      label: 'pre-push analyze',
      where: HeavyRanWhere.here,
      queued: Duration.zero,
      ran: const Duration(seconds: 200),
      exitCode: 0,
      bookMb: 8192,
      staticMb: 8192,
      peakMb: peakMb,
      via: kHeavyViaPrePush,
    );
    expect(
      _measured(<HeavyHistoryEntry>[
        for (int i = 0; i < kHeavyMeasuredMinSamples; i++) via(12000),
      ]),
      isNull,
    );
    expect(
      _measured(<HeavyHistoryEntry>[
        for (int i = 1; i <= 100; i++) _run(peakMb: 4000 + i),
        for (int i = 0; i < 100; i++) via(12000),
      ]),
      4608,
    );
  });

  test('a class that was booked too low books more', () {
    // Small-closure tests booked 4096 MB and peaked at p95 5358 MB.
    expect(
      _measured(
        <HeavyHistoryEntry>[
          for (int i = 0; i < 30; i++)
            _run(kind: 'test', bookMb: 4096, peakMb: 5358),
        ],
        kind: 'test',
        staticMb: 4096,
        capMb: 12288,
      ),
      6144,
    );
  });

  test('only runs of the same kind and booking class count', () {
    final List<HeavyHistoryEntry> history = <HeavyHistoryEntry>[
      for (int i = 0; i < 30; i++)
        _run(kind: 'test', bookMb: 6144, peakMb: 5000),
      for (int i = 0; i < 30; i++)
        _run(kind: 'test', bookMb: 2048, peakMb: 900),
      for (int i = 0; i < 30; i++) _run(peakMb: 7000),
    ];
    expect(
      _measured(history, kind: 'test', staticMb: 6144, capMb: 12288),
      5632,
    );
    expect(
      _measured(history, kind: 'test', staticMb: 2048, capMb: 12288),
      1024,
    );
    expect(
      _measured(history, kind: 'test', staticMb: 7680, capMb: 12288),
      isNull,
    );
  });

  test('a run booked from a measurement stays a sample of its class', () {
    // Once measured, bookMb is the measured value; staticMb names the class.
    expect(
      _measured(<HeavyHistoryEntry>[
        for (int i = 0; i < 30; i++)
          _run(bookMb: 6400, staticMb: 8192, peakMb: 5599),
      ]),
      6400,
    );
    expect(
      _measured(<HeavyHistoryEntry>[
        for (int i = 0; i < 30; i++)
          _run(bookMb: 6400, staticMb: 8192, peakMb: 5599),
      ], staticMb: 6400),
      isNull,
    );
  });

  test('builds are never measured', () {
    expect(
      _measured(
        <HeavyHistoryEntry>[
          for (int i = 0; i < 50; i++)
            _run(kind: 'build', bookMb: 16384, peakMb: 3000),
        ],
        kind: 'build',
        staticMb: 16384,
      ),
      isNull,
    );
  });

  test('runs elsewhere, without a peak, cut short, too old or not yet '
      'ended do not count', () {
    expect(
      _measured(<HeavyHistoryEntry>[
        for (int i = 0; i < 30; i++) _run(where: HeavyRanWhere.elsewhere),
        for (int i = 0; i < 30; i++) _run(peakMb: null),
        for (int i = 0; i < 30; i++)
          _run(ran: kHeavyMeasuredMinRun.inSeconds - 1, peakMb: 480),
        for (int i = 0; i < 30; i++)
          _run(ago: kHeavyMeasuredWindow + const Duration(hours: 1)),
        for (int i = 0; i < 30; i++) _run(ago: const Duration(hours: -1)),
      ]),
      isNull,
    );
  });

  test('only the newest runs of the class count', () {
    expect(
      _measured(<HeavyHistoryEntry>[
        // Older: the app was bigger then.
        for (int i = 0; i < 300; i++)
          _run(peakMb: 9000, ago: Duration(days: 2, minutes: i)),
        for (int i = 0; i < kHeavyMeasuredMaxSamples; i++)
          _run(peakMb: 5000, ago: Duration(minutes: 1 + i)),
      ]),
      5632,
    );
  });

  test('never under half the fixed booking, never over the ceiling', () {
    expect(
      _measured(<HeavyHistoryEntry>[
        for (int i = 0; i < 30; i++) _run(peakMb: 600),
      ]),
      4096,
    );
    expect(
      _measured(<HeavyHistoryEntry>[
        for (int i = 0; i < 30; i++) _run(peakMb: 16300),
      ]),
      16384,
    );
  });

  test('the booking class survives the file', () {
    final Directory dir = Directory.systemTemp.createTempSync('heavy_meas_');
    addTearDown(() => dir.deleteSync(recursive: true));
    appendHeavyHistory(dir, _run(bookMb: 6400, staticMb: 8192));
    appendHeavyHistory(dir, _run(bookMb: 8192));
    final List<HeavyHistoryEntry> back = readHeavyHistory(dir);
    expect(back[0].bookMb, 6400);
    expect(back[0].staticMb, 8192);
    expect(back[0].bookingClassMb, 8192);
    // A line from before bookings were measured: bookMb was the class.
    expect(back[1].staticMb, isNull);
    expect(back[1].bookingClassMb, 8192);
  });

  group('heavyLocalBook: the class, its prior, a run that met the ceiling', () {
    HeavyHistoryEntry scoped(
      String? scope,
      int peakMb, {
      int? capMb,
      int? staticMb,
    }) => HeavyHistoryEntry(
      at: _now.subtract(const Duration(hours: 1)),
      kind: 'analyze',
      label: 'flutter analyze',
      where: HeavyRanWhere.here,
      queued: Duration.zero,
      ran: const Duration(seconds: 300),
      exitCode: 0,
      bookMb: 8192,
      staticMb: staticMb,
      peakMb: peakMb,
      capMb: capMb,
      scope: scope,
    );
    HeavyLocalBook book(List<HeavyHistoryEntry> h, {String? scope}) =>
        heavyLocalBook(
          h,
          kind: 'analyze',
          scope: scope,
          staticMb: 16384,
          kindCapMb: 16384,
          limitMb: 48640,
          now: _now,
        );

    test('a part never measured books what the whole package measured, '
        'not a fixed number', () {
      final List<HeavyHistoryEntry> whole = <HeavyHistoryEntry>[
        for (int i = 0; i < kHeavyMeasuredMinSamples; i++)
          scoped('fushi', 12000),
      ];
      final HeavyLocalBook b = book(whole, scope: 'fushi:0123abcd');
      expect(b.bookMb, heavyPadMb(12000));
      expect(b.authoritative, isFalse, reason: 'a prior, not its measurement');
      expect(
        b.capMb,
        48640,
        reason: 'held to the machine\'s limit, not the kind\'s 16 GB',
      );
      expect(b.why, contains('fushi'));
    });

    test('the whole kind is the last prior: lines before scopes, whatever '
        'fixed booking they had', () {
      final List<HeavyHistoryEntry> old = <HeavyHistoryEntry>[
        for (int i = 0; i < kHeavyMeasuredMinSamples; i++)
          scoped(null, 14000, staticMb: 8192),
      ];
      expect(book(old, scope: 'fushi:0123abcd').bookMb, heavyPadMb(14000));
      expect(book(old, scope: 'fushi').bookMb, heavyPadMb(14000));
    });

    test('a part measured enough books its own p95 + 10%', () {
      final List<HeavyHistoryEntry> h = <HeavyHistoryEntry>[
        for (int i = 0; i < kHeavyMeasuredMinSamples; i++)
          scoped('fushi', 15000),
        for (int i = 0; i < kHeavyMeasuredMinSamples; i++)
          scoped('fushi:0123abcd', 7000),
      ];
      final HeavyLocalBook b = book(h, scope: 'fushi:0123abcd');
      expect(b.bookMb, heavyPadMb(7000));
      expect(b.authoritative, isTrue);
    });

    test('nothing measured: the ceiling, no fixed 8 GB', () {
      expect(
        book(<HeavyHistoryEntry>[], scope: 'fushi:0123abcd').bookMb,
        16384,
      );
    });

    test('a run that met its ceiling: books past it, held to the '
        'machine\'s limit', () {
      final HeavyLocalBook b = book(<HeavyHistoryEntry>[
        scoped('fushi:0123abcd', 16384, capMb: 16384),
      ], scope: 'fushi:0123abcd');
      expect(b.bookMb, heavyPadMb(16384));
      expect(b.capMb, 48640);
      expect(b.authoritative, isTrue, reason: 'checked against the budget');
      expect(b.why, contains('ceiling'));
      final HeavyLocalBook below = book(<HeavyHistoryEntry>[
        scoped('fushi:0123abcd', 9000, capMb: 16384),
      ], scope: 'fushi:0123abcd');
      expect(below.bookMb, isNot(heavyPadMb(16384)));
      expect(below.capMb, 48640);
    });

    test('an explicit --cap-mb is the ceiling and the booking whatever the '
        'class measured, the booking held to the whole budget: past it the '
        'run books the machine and runs alone, it is not a run that cannot '
        'start here (review of #5186)', () {
      HeavyLocalBook explicit(int capMb, {int? limitMb = 48640}) =>
          heavyLocalBook(
            <HeavyHistoryEntry>[
              for (int i = 0; i < kHeavyMeasuredMinSamples; i++)
                scoped(null, 18000, staticMb: 16384),
            ],
            kind: 'analyze',
            scope: null,
            staticMb: 16384,
            kindCapMb: 16384,
            limitMb: limitMb,
            now: _now,
            explicitCapMb: capMb,
          );
      final HeavyLocalBook within = explicit(4096);
      expect(within.bookMb, 4096, reason: 'not the 18000 MB its class took');
      expect(within.capMb, 4096);
      expect(within.authoritative, isTrue);
      expect(within.why, isNull);
      final HeavyLocalBook at = explicit(48640);
      expect((at.bookMb, at.capMb, at.why), (48640, 48640, null));
      final HeavyLocalBook past = explicit(60000);
      expect(past.bookMb, 48640, reason: 'the whole budget, so it can start');
      expect(past.capMb, 60000, reason: 'the Job lets it reach what was asked');
      expect(past.authoritative, isTrue);
      expect(past.why, contains('--cap-mb=60000'));
      expect(past.why, contains('48640 MB budget'));
      final HeavyLocalBook unknown = explicit(60000, limitMb: null);
      expect(
        (unknown.bookMb, unknown.capMb, unknown.why),
        (60000, 60000, null),
      );
    });

    test('BUG-5862: a class never measured is held to the machine\'s limit '
        'from its first run, not the kind\'s ceiling', () {
      final HeavyLocalBook b = book(
        <HeavyHistoryEntry>[],
        scope: 'fushi:0123abcd',
      );
      expect(b.capMb, 48640);
      expect(
        heavyLocalBook(
          <HeavyHistoryEntry>[],
          kind: 'analyze',
          scope: null,
          staticMb: 16384,
          kindCapMb: 16384,
          limitMb: null,
          now: _now,
        ).capMb,
        16384,
        reason: 'RAM unknown: the kind\'s ceiling',
      );
    });

    test('capMb survives the file', () {
      final HeavyHistoryEntry e = scoped('fushi', 16384, capMb: 16384);
      final HeavyHistoryEntry back = HeavyHistoryEntry.tryParse(
        jsonEncode(e.toJson()),
      )!;
      expect(back.capMb, 16384);
    });
  });
}
