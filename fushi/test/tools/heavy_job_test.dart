import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_job.dart';

// Process governance that outlived the file-lock scheduler: the worktree
// lock, the wait limit, the caller watch, the run guard and the Job Object
// flags. Slots, tickets and admission live in the sched_* tests.
void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('heavy_job_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A lock still closing on Windows; the OS temp cleaner gets it.
    }
  });

  test('heavyRemainingWait: one limit for the lock wait and the queue', () {
    expect(heavyRemainingWait(null, const Duration(minutes: 3)), isNull);
    expect(
      heavyRemainingWait(
        const Duration(minutes: 10),
        const Duration(minutes: 3),
      ),
      const Duration(minutes: 7),
    );
    expect(
      heavyRemainingWait(
        const Duration(minutes: 10),
        const Duration(minutes: 12),
      ),
      Duration.zero,
    );
  });

  test('heavyWorktreeKey: one spelling per checkout', () {
    final String wt = '${tmp.path}/wt';
    expect(heavyWorktreeKey('$wt/'), heavyWorktreeKey(wt));
    expect(heavyWorktreeKey('$wt/sub/..'), heavyWorktreeKey(wt));
    expect(heavyWorktreeKey('$wt-2'), isNot(heavyWorktreeKey(wt)));
  });

  group('worktree lock', () {
    test('skip reasons: CI, off, and only the checkout the parent holds', () {
      final String wt = '${tmp.path}/wt';
      expect(heavyWorktreeLockSkipReason(<String, String>{}, wt), isNull);
      expect(
        heavyWorktreeLockSkipReason(<String, String>{'CI': 'true'}, wt),
        'CI',
      );
      expect(
        heavyWorktreeLockSkipReason(<String, String>{'FUSHI_HEAVY': 'off'}, wt),
        'FUSHI_HEAVY=off',
      );
      expect(
        heavyWorktreeLockSkipReason(<String, String>{
          kHeavyWorktreeLockEnv: '$wt/',
        }, wt),
        isNotNull,
      );
      expect(
        heavyWorktreeLockSkipReason(<String, String>{
          kHeavyWorktreeLockEnv: '${tmp.path}/wt2',
        }, wt),
        isNull,
      );
    });

    test(
      'a held lock hands its checkout to children and releases once',
      () async {
        final String wt = '${tmp.path}/wt';
        final HeavyWorktreeLock lock = await takeHeavyWorktreeLock(
          wt,
          'test',
          log: (_) {},
        );
        expect(lock.childEnvironment[kHeavyWorktreeLockEnv], wt);
        // A second taker (this process, another lane) waits and gives up.
        await expectLater(
          takeHeavyWorktreeLock(
            wt,
            'second',
            waitMax: const Duration(milliseconds: 700),
            log: (_) {},
          ),
          throwsA(isA<HeavyWaitTimeout>()),
        );
        lock.release();
        lock.release();
        final HeavyWorktreeLock again = await takeHeavyWorktreeLock(
          wt,
          'again',
          log: (_) {},
        );
        again.release();
      },
    );

    // On a full disk, and it is what the cleanup needs to make room there
    // (disk/room.dart).
    test('held all the same when it cannot be said who holds it', () async {
      final String wt = '${tmp.path}/wt';
      // Written to by nobody, whoever this runs as.
      final Directory info = Directory('$wt/.codex-test/heavy/worktree.json')
        ..createSync(recursive: true);
      File('${info.path}/x').createSync();
      final HeavyWorktreeLock lock = await takeHeavyWorktreeLock(
        wt,
        'test',
        log: (_) {},
      );
      await expectLater(
        takeHeavyWorktreeLock(
          wt,
          'second',
          waitMax: Duration.zero,
          log: (_) {},
        ),
        throwsA(isA<HeavyWaitTimeout>()),
      );
      lock.release();
      (await takeHeavyWorktreeLock(wt, 'again', log: (_) {})).release();
    });

    test(
      'withHeavyWorktreeLock waits for the holder; gives up past waitMax',
      () async {
        final String wt = '${tmp.path}/wt';
        final HeavyWorktreeLock held = await takeHeavyWorktreeLock(
          wt,
          'test run',
          log: (_) {},
        );
        bool ran = false;
        await expectLater(
          withHeavyWorktreeLock(
            wt,
            'native libraries',
            () async => ran = true,
            waitMax: const Duration(seconds: 1),
            environment: <String, String>{},
            log: (_) {},
          ),
          throwsA(
            isA<HeavyWaitTimeout>().having(
              (HeavyWaitTimeout e) => e.message,
              'message',
              allOf(
                contains('native libraries gives up'),
                contains('worktree still busy'),
              ),
            ),
          ),
        );
        expect(ran, isFalse);
        held.release();
        Duration? waited;
        expect(
          await withHeavyWorktreeLock(
            wt,
            'native libraries',
            () async => 'swapped',
            waitMax: const Duration(seconds: 1),
            environment: <String, String>{},
            waited: (Duration d) => waited = d,
            log: (_) {},
          ),
          'swapped',
        );
        expect(waited, isNotNull);
      },
    );

    test(
      'a child of the holder runs without the lock; another checkout child waits',
      () async {
        final String wt = '${tmp.path}/wt';
        final HeavyWorktreeLock held = await takeHeavyWorktreeLock(
          wt,
          'parent',
          log: (_) {},
        );
        addTearDown(held.release);
        Duration? waited;
        expect(
          await withHeavyWorktreeLock(
            wt,
            'child',
            () async => 'swapped',
            environment: held.childEnvironment,
            waited: (Duration d) => waited = d,
            log: (_) {},
          ),
          'swapped',
        );
        expect(waited, Duration.zero);
        await expectLater(
          withHeavyWorktreeLock(
            wt,
            'stranger',
            () async => 'swapped',
            waitMax: const Duration(seconds: 1),
            environment: <String, String>{
              kHeavyWorktreeLockEnv: '${tmp.path}/wt2',
            },
            log: (_) {},
          ),
          throwsA(isA<HeavyWaitTimeout>()),
        );
      },
    );

    test('one waiting for the lock leaves when its caller is gone', () async {
      final String wt = '${tmp.path}/wt';
      final HeavyWorktreeLock holder = await takeHeavyWorktreeLock(
        wt,
        'holder',
        log: (_) {},
      );
      bool gone = false;
      final Future<void> leaves = expectLater(
        takeHeavyWorktreeLock(
          wt,
          'orphan',
          callerGone: () => gone,
          log: (_) {},
        ),
        throwsA(isA<HeavyCallerGone>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 600));
      gone = true;
      await leaves;
      holder.release();
      // The orphan left the worktree lock free.
      final HeavyWorktreeLock again = await takeHeavyWorktreeLock(
        wt,
        'again',
        log: (_) {},
      );
      again.release();
    });
  });

  group('the caller is gone', () {
    test('through a watch: only a run started with a console, and only '
        'after two readings of none in a row', () async {
      List<int> reads = <int>[0, 0, 0];
      int next() => reads.removeAt(0);

      final HeavyCallerWatch detached = HeavyCallerWatch(next);
      expect(detached.watching, isFalse);
      expect(detached.gone(), isFalse);
      expect(detached.gone(), isFalse);
      expect(reads, hasLength(2), reason: 'not read again once unwatched');

      reads = <int>[5, 0, 5, 0, 0];
      final HeavyCallerWatch w = HeavyCallerWatch(next);
      expect(w.watching, isTrue);
      expect(w.gone(), isFalse);
      expect(w.suspect, isTrue);
      expect(w.gone(), isFalse, reason: 'one odd reading cancels nothing');
      expect(w.suspect, isFalse);
      expect(w.gone(), isFalse);
      expect(w.gone(), isTrue);
      expect(w.gone(), isTrue, reason: 'gone stays gone without reading');
      expect(reads, isEmpty);

      reads = <int>[5, 0, 0];
      final HeavyCallerWatch s = HeavyCallerWatch(next);
      expect(await s.settle(gap: Duration.zero), isTrue);
      reads = <int>[5, 0, 3];
      final HeavyCallerWatch back = HeavyCallerWatch(next);
      expect(await back.settle(gap: Duration.zero), isFalse);
      reads = <int>[5, 4];
      expect(await HeavyCallerWatch(next).settle(), isFalse);
      expect(reads, isEmpty);
    });

    test('this process is watched by its own console on Windows only', () {
      final HeavyCallerWatch own = HeavyCallerWatch.forThisProcess();
      if (!Platform.isWindows) expect(own.watching, isFalse);
      // A console that is there is not gone, whatever the test runner has.
      expect(own.gone(), isFalse);
      expect(own.gone(), isFalse);
    });
  });

  group('a run is bound to its caller and its CPU use (HeavyRunGuard)', () {
    test('the caller going is a loss, reported once', () async {
      bool gone = false;
      final List<HeavyRunLoss> lost = <HeavyRunLoss>[];
      final HeavyRunGuard guard = HeavyRunGuard(
        label: 'pre-push tests',
        callerGone: () => gone,
        cpuTime: () => null,
        every: const Duration(milliseconds: 20),
        onLost: lost.add,
      );
      addTearDown(guard.stop);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(lost, isEmpty);
      gone = true;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(lost, <HeavyRunLoss>[HeavyRunLoss.callerGone]);
      expect(guard.watching, isFalse);
    });

    test('a stopped guard no longer watches', () async {
      bool gone = false;
      final List<HeavyRunLoss> lost = <HeavyRunLoss>[];
      final HeavyRunGuard guard = HeavyRunGuard(
        label: 'done',
        callerGone: () => gone,
        every: const Duration(milliseconds: 20),
        onLost: lost.add,
      );
      guard.stop();
      gone = true;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(lost, isEmpty);
    });

    test('a tree that uses no CPU time for the idle limit is a loss; one '
        'that works is not, however long it runs', () async {
      Duration cpu = Duration.zero;
      final List<HeavyRunLoss> lost = <HeavyRunLoss>[];
      final HeavyRunGuard guard = HeavyRunGuard(
        label: 'flutter test',
        cpuTime: () => cpu,
        idleLimit: const Duration(milliseconds: 150),
        every: const Duration(hours: 1),
        onLost: lost.add,
      );
      addTearDown(guard.stop);
      // Working: a second of CPU time between looks, past the limit.
      for (int i = 0; i < 4; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 80));
        cpu += const Duration(seconds: 2);
        guard.check();
      }
      expect(lost, isEmpty);
      // Hung: an idle VM's timers, far below kHeavyIdleCpu.
      for (int i = 0; i < 4; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 80));
        cpu += const Duration(milliseconds: 10);
        guard.check();
      }
      expect(lost, <HeavyRunLoss>[HeavyRunLoss.idle]);
      expect(guard.watching, isFalse);
    });

    test('no idle limit, or no CPU time to read: only the caller is '
        'watched; neither: nothing is', () {
      expect(
        HeavyRunGuard(
          label: 'dist local worker',
          cpuTime: () => Duration.zero,
          idleLimit: null,
        ).watching,
        isFalse,
      );
      final HeavyRunGuard caller = HeavyRunGuard(
        label: 'x',
        callerGone: () => false,
        cpuTime: () => null,
        every: const Duration(hours: 1),
        onLost: (_) => fail('nothing is lost'),
      );
      addTearDown(caller.stop);
      expect(caller.watching, isTrue);
      caller.check();
    });

    test('a lost run leaves with the code of its loss', () {
      expect(heavyRunLossExit(HeavyRunLoss.callerGone), 78);
      expect(heavyRunLossExit(HeavyRunLoss.idle), 76);
    });
  });

  test('the tool\'s job: priority and kill-on-close, never a memory ceiling '
      '(BUG-5877)', () {
    const int priorityClass = 0x20; // JOB_OBJECT_LIMIT_PRIORITY_CLASS
    const int jobMemory = 0x200; // JOB_OBJECT_LIMIT_JOB_MEMORY
    const int killOnClose = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    expect(kHeavyJobLimitFlags, priorityClass | killOnClose);
    expect(kHeavyJobLimitFlags & jobMemory, 0);
  });
}
