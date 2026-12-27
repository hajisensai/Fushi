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

    test(
      'only analyze, native and another repository\'s may share a worktree; every kind has a '
      'ceiling',
      () {
        for (final HeavyKind k in HeavyKind.values) {
          final HeavyNeed n = heavyNeedFor(k);
          expect(
            n.worktreeExclusive,
            k != HeavyKind.analyze &&
                k != HeavyKind.native &&
                k != HeavyKind.guest,
            reason: '$k',
          );
          expect(n.capMb, greaterThanOrEqualTo(8192), reason: '$k');
        }
      },
    );

    // 2026-10-25: analyze is mostly memory and under one core; holding a
    // regular slot at its full ceiling made tests queue behind it.
    test('only analyze and native are light; with nothing measured every kind '
        'that queues books its ceiling (2026-12-02: no fixed analyze booking '
        'any more)', () {
      for (final HeavyKind k in HeavyKind.values) {
        final HeavyNeed n = heavyNeedFor(k);
        final bool native = k == HeavyKind.native;
        // Another repository's: at its prior until measured.
        if (k == HeavyKind.guest) {
          expect(n.light, isFalse);
          continue;
        }
        expect(n.light, k == HeavyKind.analyze || native, reason: '$k');
        // Native work does not queue: what it books holds back others only.
        expect(n.bookedMb, native ? lessThan(n.capMb) : n.capMb, reason: '$k');
      }
      // 2026-11-10: the 8 GB ceiling killed one full analyze in five. The
      // fixed 8 GB booking went 2026-12-02 (whole-app runs peaked at 11-17
      // GB): an analyze books what runs of its scope measured, else the
      // enclosing scope's, else this ceiling (heavy_history.dart
      // heavyLocalBook).
      expect(heavyNeedFor(HeavyKind.analyze).capMb, 16384);
      // On a 64 GB machine (48 GB since 2026-12-02, the owner's call: 3/4
      // of the RAM): the three slots' unmeasured test runs fit, five do not.
      final int test = heavyNeedFor(HeavyKind.test).bookedMb;
      final int budget = defaultHeavyBudgetMb(65156);
      expect(3 * test, lessThanOrEqualTo(budget));
      expect(5 * test, greaterThan(budget));
    });
  });

  test('defaultHeavySlots: one per 20 GB, 1..4', () {
    expect(defaultHeavySlots(8 * 1024), 1);
    expect(defaultHeavySlots(32 * 1024), 1);
    expect(defaultHeavySlots(65156), 3);
    expect(defaultHeavySlots(256 * 1024), 4);
  });

  test('defaultHeavyBudgetMb: 3/4 of the RAM (or a node share), '
      'down to 256 MB', () {
    expect(defaultHeavyBudgetMb(65156), 48640);
    expect(defaultHeavyBudgetMb(32 * 1024), 24576);
    expect(defaultHeavyBudgetMb(16384), 12288);
    expect(defaultHeavyBudgetMb(15917), 11776);
    expect(defaultHeavyBudgetMb(19925), 14848);
    expect(
      defaultHeavyBudgetMb(19925, share: (num: 4, den: 5)),
      15872,
      reason: 'self-linux, a 20 GB VM at 4/5 (owner, 2026-12-02)',
    );
    expect(
      defaultHeavyBudgetMb(16384, share: (num: 4, den: 5)),
      13056,
      reason: 'self-mac, 16 GB at 4/5',
    );
    expect(defaultHeavyBudgetMb(8 * 1024), 6144);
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

  test('testMemScope: the memory class of a test run, the same inputs as its '
      'booking (closure bucket, testers; dart test apart)', () {
    expect(testMemScope(closureFiles: 1039, testers: null), 'small');
    expect(testMemScope(closureFiles: 8683, testers: 4), 'large:j4');
    expect(testMemScope(closureFiles: null, testers: 2), 'dir:j2');
    expect(testMemScope(closureFiles: 8683, testers: 0), 'large:j1');
    expect(testMemScope(closureFiles: 8683, testers: 99), 'large:j64');
    expect(
      testMemScope(closureFiles: 8683, testers: 4, flutter: false),
      'dart',
    );
    expect(
      testMemScope(closureFiles: kSmallTestClosureFiles, testers: 1),
      isNot(testMemScope(closureFiles: kSmallTestClosureFiles + 1, testers: 1)),
    );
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

  group('heavyLocalCeilingMb (BUG-5862)', () {
    test('every kind is held to the machine limit here, not its own '
        'ceiling', () {
      final int limit = defaultHeavyBudgetMb(65156);
      for (final HeavyKind k in HeavyKind.values) {
        final int kindCap = heavyNeedFor(k).capMb;
        expect(kindCap, lessThan(limit), reason: '$k');
        expect(
          heavyLocalCeilingMb(kindCapMb: kindCap, limitMb: limit),
          limit,
          reason: '$k',
        );
      }
    });

    test('RAM unknown, or an explicit cap above the limit: that cap', () {
      expect(heavyLocalCeilingMb(kindCapMb: 16384, limitMb: null), 16384);
      expect(heavyLocalCeilingMb(kindCapMb: 65536, limitMb: 48640), 65536);
    });
  });
}
