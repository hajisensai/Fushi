import 'package:test/test.dart';

import '../../tool/test_flow/heavy_budget.dart';

void main() {
  group('withDefaultTestConcurrency', () {
    test('adds a default to flutter test only', () {
      expect(
        withDefaultTestConcurrency(<String>['flutter', 'test', 'a_test.dart']),
        <String>['flutter', 'test', '--concurrency=4', 'a_test.dart'],
      );
      expect(
        withDefaultTestConcurrency(<String>[
          'D:/sdk/bin/flutter.bat',
          'test',
          'a_test.dart',
          '--no-pub',
        ]),
        <String>[
          'D:/sdk/bin/flutter.bat',
          'test',
          '--concurrency=4',
          'a_test.dart',
          '--no-pub',
        ],
      );
      expect(
        withDefaultTestConcurrency(<String>['fvm', 'flutter', 'test']),
        <String>['fvm', 'flutter', 'test', '--concurrency=4'],
      );
    });

    test('keeps an explicit choice and other commands', () {
      for (final List<String> argv in <List<String>>[
        <String>['flutter', 'test', '--concurrency=1', 'a_test.dart'],
        <String>['flutter', 'test', '--concurrency', '2'],
        <String>['flutter', 'test', '-j', '2'],
        <String>['flutter', 'test', '-j2'],
        <String>['flutter', 'analyze', '--no-pub'],
        <String>['dart', 'test'],
        <String>['gradlew', 'test'],
        <String>[],
      ]) {
        expect(withDefaultTestConcurrency(argv), argv);
      }
    });
  });

  group('classifyHeavyCommand', () {
    HeavyKind kind(List<String> argv) => classifyHeavyCommand(argv).kind;

    test('flutter / dart / fvm subcommands', () {
      expect(
        kind(<String>['flutter', 'test', 'test/a_test.dart']),
        HeavyKind.test,
      );
      expect(
        kind(<String>[r'D:\flutter\bin\flutter.bat', '--no-color', 'test']),
        HeavyKind.test,
      );
      expect(kind(<String>['dart', 'test']), HeavyKind.test);
      expect(
        kind(<String>['flutter', 'analyze', '--no-pub']),
        HeavyKind.analyze,
      );
      expect(kind(<String>['dart.exe', 'analyze']), HeavyKind.analyze);
      expect(kind(<String>['flutter', 'build', 'windows']), HeavyKind.build);
      expect(kind(<String>['fvm', 'flutter', 'test']), HeavyKind.test);
      expect(kind(<String>['flutter', 'pub', 'get']), HeavyKind.other);
    });

    test('gradle / xcodebuild / the Windows itest runner are builds', () {
      expect(
        kind(<String>[r'.\gradlew.bat', ':app:assembleRelease']),
        HeavyKind.build,
      );
      expect(kind(<String>['./gradlew', 'assembleDebug']), HeavyKind.build);
      expect(
        kind(<String>['xcodebuild', '-scheme', 'Runner']),
        HeavyKind.build,
      );
      expect(
        kind(<String>['powershell', '-File', r'tool\run_windows_itest.ps1']),
        HeavyKind.build,
      );
      expect(kind(<String>[]), HeavyKind.other);
    });

    // Wrapped in heavy.dart these tools take no lease of their own and their
    // Job Object nests inside the wrapper's, so the wrapper books and caps
    // for them: exactly their own ceiling, neither the generic 16 GB nor
    // less than pre_push_check --parallel needs.
    test('lease-taking repo tools are booked at their own ceiling', () {
      int cap(List<String> argv) => classifyHeavyCommand(argv).capMb;
      final int test = heavyNeedFor(HeavyKind.test).capMb;
      final int analyze = heavyNeedFor(HeavyKind.analyze).capMb;
      // One step at a time: the tree's ceiling is the largest step's own, so
      // no step runs under another kind's (smaller) ceiling.
      expect(cap(<String>['dart', 'tool/pre_push_check.dart']), analyze);
      for (final HeavyKind kind in kPrePushStepKinds) {
        expect(
          prePushCheckCapMb(parallel: false),
          greaterThanOrEqualTo(heavyNeedFor(kind).capMb),
          reason: '$kind',
        );
      }
      expect(
        cap(<String>['dart', 'run', r'tool\pre_push_check.dart', '--parallel']),
        test + analyze,
      );
      expect(prePushCheckCapMb(parallel: true), test + analyze);
      expect(
        cap(<String>['dart.exe', 'tool/flutter_test_failures.dart', '--x=1']),
        test,
      );
      final HeavyNeed ftf = classifyHeavyCommand(<String>[
        'dart',
        'tool/flutter_test_failures.dart',
      ]);
      expect(ftf.kind, HeavyKind.test);
      expect(ftf.worktreeExclusive, isTrue);
      // Any other dart script / `dart run` of one stays as before.
      expect(kind(<String>['dart', 'tool/i18n_sync.dart']), HeavyKind.other);
      expect(kind(<String>['dart', 'run', 'slang']), HeavyKind.build);
    });

    test('only analyze may share a worktree; every kind has a ceiling', () {
      for (final HeavyKind k in HeavyKind.values) {
        final HeavyNeed n = heavyNeedFor(k);
        expect(n.worktreeExclusive, k != HeavyKind.analyze, reason: '$k');
        expect(n.capMb, greaterThanOrEqualTo(8192), reason: '$k');
      }
    });

    // 2026-10-25: analyze is mostly memory and under one core; holding a
    // regular slot at its full ceiling made tests queue behind it.
    test('only analyze is light and books less than its ceiling', () {
      for (final HeavyKind k in HeavyKind.values) {
        final HeavyNeed n = heavyNeedFor(k);
        expect(n.light, k == HeavyKind.analyze, reason: '$k');
        expect(n.bookedMb, lessThanOrEqualTo(n.capMb), reason: '$k');
        if (k != HeavyKind.analyze) {
          expect(n.bookedMb, n.capMb, reason: '$k');
        }
      }
      final HeavyNeed analyze = heavyNeedFor(HeavyKind.analyze);
      // 2026-11-10: the 8 GB ceiling killed one full analyze in five.
      expect(analyze.capMb, 16384);
      expect(analyze.bookedMb, 8192);
      // On a 64 GB machine (40 GB since 2026-11-20, the owner's call): three
      // test runs at their fixed booking fit, as the replay that set the
      // budget assumed; a fourth never does, nor do three next to an
      // analyze. Two tests and an analyze fit, as do a test and both light
      // slots.
      final int test = heavyNeedFor(HeavyKind.test).bookedMb;
      final int budget = defaultHeavyBudgetMb(65156);
      expect(3 * test, lessThanOrEqualTo(budget));
      expect(4 * test, greaterThan(budget));
      expect(3 * test + analyze.bookedMb, greaterThan(budget));
      expect(2 * test + analyze.bookedMb, lessThanOrEqualTo(budget));
      expect(
        test + kLightSlotCount * analyze.bookedMb,
        lessThanOrEqualTo(budget),
      );
    });
  });

  test('defaultHeavySlots: one per 20 GB, 1..4', () {
    expect(defaultHeavySlots(8 * 1024), 1);
    expect(defaultHeavySlots(32 * 1024), 1);
    expect(defaultHeavySlots(65156), 3);
    expect(defaultHeavySlots(256 * 1024), 4);
  });

  test('defaultHeavyBudgetMb: 5/8 of the RAM in whole GB', () {
    expect(defaultHeavyBudgetMb(65156), 40960);
    expect(defaultHeavyBudgetMb(32 * 1024), 20480);
    expect(defaultHeavyBudgetMb(8 * 1024), 5120);
  });

  // 2026-10-19 (owner's call): three 12-16 GB ceilings promised 48 GB on a
  // 64 GB desktop full of agent sessions; the commit limit ran out.
  test('heavyBudgetBlocker books the holders\' ceilings, not free RAM', () {
    final int test = heavyNeedFor(HeavyKind.test).bookedMb;
    final int analyze = heavyNeedFor(HeavyKind.analyze).bookedMb;
    final int build = heavyNeedFor(HeavyKind.build).bookedMb;
    const int budget = 32768;
    // Idle machine: always starts, even past the budget on its own.
    expect(
      heavyBudgetBlocker(needMb: 40000, heldCapsMb: <int>[], budgetMb: budget),
      isNull,
    );
    expect(
      heavyBudgetBlocker(
        needMb: analyze,
        heldCapsMb: <int>[test, test],
        budgetMb: budget,
      ),
      isNull,
    );
    expect(
      heavyBudgetBlocker(
        needMb: test,
        heldCapsMb: <int>[build],
        budgetMb: budget,
      ),
      isNull,
    );
    expect(
      heavyBudgetBlocker(
        needMb: test,
        heldCapsMb: <int>[test, test],
        budgetMb: budget,
      ),
      contains('memory budget: 24576 MB booked + 12288 MB > 32768 MB'),
    );
    expect(
      heavyBudgetBlocker(
        needMb: analyze,
        heldCapsMb: <int>[build, test],
        budgetMb: budget,
      ),
      isNotNull,
    );
  });

  // 2026-11-11: a small run may go ahead of queued runs that do not fit the
  // budget, but never into the room the head needs.
  group('heavyMayGoAhead', () {
    const int budget = 16384;
    HeavyHolder holder(int bookedMb, int startedAtMs) => HeavyHolder(
      slot: 0,
      pid: 1,
      startedAtMs: startedAtMs,
      label: 'h',
      cwd: '',
      capMb: bookedMb,
    );
    // An older test (7680) and an analyze that started after the head queued.
    final List<HeavyHolder> busy = <HeavyHolder>[
      holder(7680, 1000),
      holder(4608, 3000),
    ];
    const HeavyEarlier head = (bookedMb: 7680, enqueuedUs: 2000000);

    test('past a head that does not fit, within what the head leaves', () {
      expect(
        heavyMayGoAhead(
          needMb: 2048,
          earlier: <HeavyEarlier>[head],
          holders: busy,
          budgetMb: budget,
        ),
        isTrue,
      );
      // 4608 + 2048 + 2048 already started since the head queued: 2048 more
      // would leave the head less than its 7680 of the 16384.
      expect(
        heavyMayGoAhead(
          needMb: 2048,
          earlier: <HeavyEarlier>[head],
          holders: <HeavyHolder>[
            holder(4608, 3000),
            holder(2048, 4000),
            holder(2048, 5000),
          ],
          budgetMb: budget,
        ),
        isFalse,
      );
      // A head that books the whole budget needs every run gone.
      expect(
        heavyMayGoAhead(
          needMb: 2048,
          earlier: <HeavyEarlier>[(bookedMb: 16384, enqueuedUs: 2000000)],
          holders: <HeavyHolder>[holder(7680, 1000)],
          budgetMb: budget,
        ),
        isFalse,
      );
    });

    test('never past a waiter that can start, or one of unknown size', () {
      // The head fits next to the analyze alone.
      expect(
        heavyMayGoAhead(
          needMb: 2048,
          earlier: <HeavyEarlier>[head],
          holders: <HeavyHolder>[holder(4608, 3000)],
          budgetMb: budget,
        ),
        isFalse,
      );
      // The head does not fit, but the second waiter does: it goes next.
      expect(
        heavyMayGoAhead(
          needMb: 2048,
          earlier: <HeavyEarlier>[head, (bookedMb: 2048, enqueuedUs: 2500000)],
          holders: busy,
          budgetMb: budget,
        ),
        isFalse,
      );
      // Queued by an older checkout's tool: no booking recorded.
      expect(
        heavyMayGoAhead(
          needMb: 2048,
          earlier: <HeavyEarlier>[(bookedMb: null, enqueuedUs: 2000000)],
          holders: busy,
          budgetMb: budget,
        ),
        isFalse,
      );
      // No budget on this machine: slots alone pace the runs.
      expect(
        heavyMayGoAhead(
          needMb: 2048,
          earlier: <HeavyEarlier>[head],
          holders: busy,
          budgetMb: null,
        ),
        isFalse,
      );
    });
  });

  test('heavyRunKey: one run however the tool and directory are spelled', () {
    final String key = heavyRunKey(
      cwd: r'D:\repo\.worktrees\a\fushi',
      argv: <String>['flutter', 'test', 'test/a_test.dart', '--no-pub'],
    );
    expect(
      heavyRunKey(
        cwd: 'd:/repo/.worktrees/a/fushi/',
        argv: <String>[
          'D:/sdk/bin/flutter.bat',
          'test',
          'test/a_test.dart',
          '--no-pub',
        ],
      ),
      key,
    );
    expect(
      heavyRunKey(
        cwd: r'D:\repo\.worktrees\b\fushi',
        argv: <String>['flutter', 'test', 'test/a_test.dart', '--no-pub'],
      ),
      isNot(key),
    );
    expect(
      heavyRunKey(
        cwd: r'D:\repo\.worktrees\a\fushi',
        argv: <String>['flutter', 'test', 'test/b_test.dart', '--no-pub'],
      ),
      isNot(key),
    );
  });

  test('a holder without a recorded ceiling books the largest one', () {
    final HeavyHolder? old = HeavyHolder.fromJson(0, <String, Object>{
      'pid': 7,
      'startedAt': 1,
      'label': 'old',
      'cwd': '',
    });
    expect(old?.capMb, isNull);
    expect(old?.bookedMb, kUnknownHolderCapMb);
    for (final HeavyKind k in HeavyKind.values) {
      expect(heavyNeedFor(k).capMb, lessThanOrEqualTo(kUnknownHolderCapMb));
    }
  });

  test('HeavyHolder JSON round-trips and rejects junk', () {
    const HeavyHolder h = HeavyHolder(
      slot: 2,
      pid: 42,
      startedAtMs: 7,
      label: 'flutter test',
      cwd: 'D:/x',
    );
    final HeavyHolder? back = HeavyHolder.fromJson(2, h.toJson());
    expect(back?.pid, 42);
    expect(
      HeavyHolder.fromJson(
        2,
        const HeavyHolder(
          slot: 2,
          pid: 42,
          startedAtMs: 7,
          label: 'flutter test',
          cwd: 'D:/x',
          capMb: 12288,
        ).toJson(),
      )?.bookedMb,
      12288,
    );
    // A holder written by an older checkout still carries needMb; it is read
    // as usual (the field is simply ignored now).
    expect(
      HeavyHolder.fromJson(1, <String, Object>{
        'pid': 7,
        'needMb': 3072,
        'startedAt': 1,
        'label': 'old',
        'cwd': '',
      })?.label,
      'old',
    );
    expect(back?.label, 'flutter test');
    expect(HeavyHolder.fromJson(0, ''), isNull);
    expect(HeavyHolder.fromJson(0, <String, Object>{'pid': 'x'}), isNull);
  });

  test('heavyLeaseSkipReason: CI, manual off, nested under a holder', () {
    expect(heavyLeaseSkipReason(<String, String>{}), isNull);
    expect(heavyLeaseSkipReason(<String, String>{'CI': 'true'}), 'CI');
    expect(
      heavyLeaseSkipReason(<String, String>{'FUSHI_HEAVY': 'OFF'}),
      'FUSHI_HEAVY=off',
    );
    expect(
      heavyLeaseSkipReason(<String, String>{kHeavyLeaseEnv: '123'}),
      contains('123'),
    );
    expect(heavyLeaseSkipReason(<String, String>{kHeavyLeaseEnv: ''}), isNull);
  });

  test('heavyCapHit: at or just under the ceiling', () {
    expect(heavyCapHit(12288, 12288), isTrue);
    expect(heavyCapHit(12250, 12288), isTrue);
    expect(heavyCapHit(9000, 12288), isFalse);
  });

  // 2026-11-05：测试按 import 闭包与测试进程数预定，不再一律订 12 GB 上限。
  test('testBookMb: small / large closure, extra testers, ceiling', () {
    final int cap = heavyNeedFor(HeavyKind.test).capMb;
    expect(testBookMb(closureFiles: null, testers: 1), cap);
    expect(testBookMb(closureFiles: 1039, testers: 1), 4096);
    expect(testBookMb(closureFiles: 8683, testers: 1), 6144);
    expect(testBookMb(closureFiles: 8683, testers: 4), 6144 + 3 * 512);
    expect(testBookMb(closureFiles: 8683, testers: 0), 6144);
    expect(testBookMb(closureFiles: 8683, testers: 64), cap);
    // dart test: one VM, no flutter_tools; whole-package runs included.
    expect(
      testBookMb(closureFiles: null, testers: 8, flutter: false),
      kDartTestBookMb,
    );
    expect(kDartTestBookMb, greaterThan(765));
    // The measured peaks (comment in heavy_budget.dart) stay under booking.
    expect(testBookMb(closureFiles: 1039, testers: 1), greaterThan(3331));
    expect(testBookMb(closureFiles: 2276, testers: 1), greaterThan(4832));
    expect(testBookMb(closureFiles: 8683, testers: 4), greaterThan(5593));
  });

  test('dartTestCommandFor: shared flags pass, flutter-only flags refuse', () {
    expect(
      dartTestCommandFor(<String>[
        'D:/sdk/bin/flutter.bat',
        'test',
        '--concurrency=4',
        'test/a_test.dart',
        '--plain-name',
        'x y',
        '-j',
        '2',
        '--no-pub',
      ]),
      <String>[
        'D:/sdk/bin/dart.bat',
        'test',
        '--concurrency=4',
        'test/a_test.dart',
        '--plain-name',
        'x y',
        '-j',
        '2',
      ],
    );
    expect(
      dartTestCommandFor(<String>['flutter', 'test', '-j3', 'a_test.dart']),
      <String>['dart', 'test', '-j3', 'a_test.dart'],
    );
    expect(
      dartTestCommandFor(<String>['/sdk/bin/flutter', 'test', 'a_test.dart']),
      <String>['/sdk/bin/dart', 'test', 'a_test.dart'],
    );
    for (final String flutterOnly in <String>[
      '--dart-define=A=1',
      '--update-goldens',
      '--coverage',
      '--enable-impeller',
    ]) {
      expect(
        dartTestCommandFor(<String>['flutter', 'test', flutterOnly, 'a.dart']),
        isNull,
        reason: flutterOnly,
      );
    }
    expect(dartTestCommandFor(<String>['fvm', 'flutter', 'test']), isNull);
    expect(dartTestCommandFor(<String>['flutter', 'analyze']), isNull);
    expect(dartTestCommandFor(<String>['flutter', 'test', '-j']), isNull);
  });

  test('testConcurrencyOf: --concurrency=N, --concurrency N, -jN, -j N', () {
    expect(
      testConcurrencyOf(<String>['flutter', 'test', '--concurrency=3']),
      3,
    );
    expect(
      testConcurrencyOf(<String>['flutter', 'test', '--concurrency', '2']),
      2,
    );
    expect(testConcurrencyOf(<String>['flutter', 'test', '-j6']), 6);
    expect(testConcurrencyOf(<String>['flutter', 'test', '-j', '5']), 5);
    expect(
      testConcurrencyOf(<String>['flutter', 'test', 'a_test.dart']),
      isNull,
    );
  });
}
