import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_lease.dart';

// Real OS file locks in a private state directory; memory is injected (it
// only sizes the default slot count) so the machine's live load cannot make
// these flaky.
void main() {
  late Directory tmp;
  const MemorySnapshot roomy = MemorySnapshot(
    totalPhysMb: 64 * 1024,
    availPhysMb: 40000,
    availCommitMb: 60000,
  );

  setUp(() => tmp = Directory.systemTemp.createTempSync('heavy_lease_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // A lock still closing on Windows; the OS temp cleaner gets it.
    }
  });

  Map<String, String> env(int slots, {int? budgetMb}) => <String, String>{
    'FUSHI_HEAVY_DIR': '${tmp.path}/state',
    'FUSHI_HEAVY_SLOTS': '$slots',
    if (budgetMb != null) 'FUSHI_HEAVY_BUDGET_MB': '$budgetMb',
  };

  Future<HeavyLease> take(
    int slots, {
    // Not analyze: that one is light (own slots, no queue), see below.
    HeavyKind kind = HeavyKind.other,
    String? worktree,
    MemorySnapshot memory = roomy,
    int? budgetMb,
    Duration? waitMax = const Duration(seconds: 1),
  }) async {
    final HeavyLease lease = await acquireHeavyLease(
      need: heavyNeedFor(kind),
      label: 'lease-${kind.name}',
      worktreeRoot: worktree,
      waitMax: waitMax,
      environment: env(slots, budgetMb: budgetMb),
      readMemory: () => memory,
      poll: const Duration(milliseconds: 50),
      log: (_) {},
    );
    // Slots held in this process stay marked in-process until released; a
    // test failing before its own release() must not leak them into the
    // following tests (release() is idempotent).
    addTearDown(lease.release);
    return lease;
  }

  test(
    'a full machine refuses (never "runs anyway") and names the holder',
    () async {
      final HeavyLease a = await take(1);
      expect(a.slot, 0);
      await expectLater(
        take(1),
        throwsA(
          isA<HeavyLeaseTimeout>().having(
            (HeavyLeaseTimeout e) => e.message,
            'message',
            allOf(contains('all 1 slots busy'), contains('lease-other')),
          ),
        ),
      );
      a.release();
      final HeavyLease b = await take(1);
      expect(b.slot, 0);
      b.release();
    },
  );

  test(
    'distinct slots up to the count; holders are visible to others',
    () async {
      final HeavyLease a = await take(2);
      final HeavyLease b = await take(2);
      expect(<int?>{a.slot, b.slot}, <int>{0, 1});
      final List<HeavyHolder> holders = readHeavyHolders(
        Directory('${tmp.path}/state'),
        2,
      );
      expect(holders.map((HeavyHolder h) => h.pid).toSet(), <int>{pid});
      a.release();
      b.release();
      expect(readHeavyHolders(Directory('${tmp.path}/state'), 2), isEmpty);
    },
  );

  // No memory admission (2026-10-03, owner's call): a busy desktop with a
  // free slot must not keep an agent -- and everyone queued behind it --
  // waiting for "available RAM above a reserve".
  test('a free slot is taken at once however little memory is free', () async {
    const MemorySnapshot starved = MemorySnapshot(
      totalPhysMb: 64 * 1024,
      availPhysMb: 600,
      availCommitMb: 300,
    );
    final HeavyLease a = await take(2, kind: HeavyKind.build, memory: starved);
    final HeavyLease b = await take(2, kind: HeavyKind.test, memory: starved);
    expect(<int?>{a.slot, b.slot}, <int>{0, 1});
    expect(a.waited, lessThan(const Duration(seconds: 1)));
    expect(b.waited, lessThan(const Duration(seconds: 1)));
    a.release();
    b.release();
  });

  // 2026-10-19 (owner's call): free slots are not enough, the holders'
  // ceilings plus the next one's must fit the budget (32 GB in this test;
  // the default has been 5/8 of the RAM since 2026-11-20).
  test(
    'a free slot waits while the ceilings would overbook the budget',
    () async {
      // The budget is pinned: the default follows the host's RAM.
      final HeavyLease t1 = await take(4, kind: HeavyKind.test);
      final HeavyLease t2 = await take(4, kind: HeavyKind.test);
      await expectLater(
        take(4, kind: HeavyKind.test, budgetMb: 32768),
        throwsA(
          isA<HeavyLeaseTimeout>().having(
            (HeavyLeaseTimeout e) => e.message,
            'message',
            allOf(
              contains('memory budget: 24576 MB booked + 12288 MB > 32768 MB'),
              contains('lease-test'),
            ),
          ),
        ),
      );
      // An analyze still fits next to the two test runs, booked at its
      // measured footprint (8 GB) rather than its 16 GB ceiling.
      final HeavyLease a = await take(
        4,
        kind: HeavyKind.analyze,
        budgetMb: 32768,
      );
      expect(
        readHeavyHolders(
          Directory('${tmp.path}/state'),
          4,
        ).map((HeavyHolder h) => h.bookedMb).fold(0, (int s, int m) => s + m),
        24576 + 8192,
      );
      a.release();
      t2.release();
      final HeavyLease t3 = await take(4, kind: HeavyKind.test);
      t3.release();
      t1.release();
    },
  );

  test('a lone run starts even when its ceiling exceeds the budget', () async {
    final HeavyLease b = await take(2, kind: HeavyKind.build, budgetMb: 4096);
    expect(b.slot, 0);
    b.release();
  });

  // A session started with a larger FUSHI_HEAVY_SLOTS holds slots past our
  // count; they are not ours to take, but they book memory all the same.
  test(
    'a slot held past this process\'s slot count still books the budget',
    () async {
      final String? dart = _dartExecutable();
      if (dart == null) {
        markTestSkipped('no dart executable to hold a slot in a child');
        return;
      }
      final Directory state = Directory('${tmp.path}/state')
        ..createSync(recursive: true);
      File('${state.path}/slot-5.json').writeAsStringSync(
        '{"pid":1,"startedAt":1,"label":"wide session","cwd":"","capMb":24576}',
      );
      final File holder = File('${tmp.path}/hold.dart')
        ..writeAsStringSync(_holdLockScript);
      final Process child = await Process.start(dart, <String>[
        holder.path,
        '${state.path}/slot-5.lock',
      ]);
      try {
        await child.stdout
            .transform(const SystemEncoding().decoder)
            .firstWhere((String l) => l.contains('locked'))
            .timeout(const Duration(seconds: 60));
        expect(readHeavyHolders(state, 2).map((HeavyHolder h) => h.slot), <int>[
          5,
        ]);
        await expectLater(
          take(2, kind: HeavyKind.test, budgetMb: 32768),
          throwsA(
            isA<HeavyLeaseTimeout>().having(
              (HeavyLeaseTimeout e) => e.message,
              'message',
              allOf(
                contains('24576 MB booked + 12288 MB > 32768 MB'),
                contains('wide session'),
              ),
            ),
          ),
        );
        // An analyze fits next to it, in a light slot.
        final HeavyLease a = await take(
          2,
          kind: HeavyKind.analyze,
          budgetMb: 32768,
        );
        expect(a.slot, kLightSlotBase);
        a.release();
      } finally {
        await child.stdin.close();
        await child.exitCode.timeout(const Duration(seconds: 30));
      }
      final HeavyLease t = await take(2, kind: HeavyKind.test);
      expect(t.slot, 0);
      t.release();
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'build/-writers of one worktree run one at a time; analyze does not',
    () async {
      final String wt = '${tmp.path}/wt';
      final HeavyLease t = await take(4, kind: HeavyKind.test, worktree: wt);
      await expectLater(
        take(4, kind: HeavyKind.build, worktree: wt),
        throwsA(
          isA<HeavyLeaseTimeout>().having(
            (HeavyLeaseTimeout e) => e.message,
            'message',
            contains('worktree still busy'),
          ),
        ),
      );
      final HeavyLease a = await take(4, kind: HeavyKind.analyze, worktree: wt);
      expect(a.slot, isNotNull);
      a.release();
      // Another checkout is not blocked.
      final HeavyLease other = await take(
        4,
        kind: HeavyKind.test,
        worktree: '${tmp.path}/wt2',
      );
      other.release();
      t.release();
      final HeavyLease again = await take(
        4,
        kind: HeavyKind.test,
        worktree: wt,
      );
      again.release();
    },
  );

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
    if (Platform.isWindows) {
      expect(
        heavyWorktreeKey(wt.replaceAll('/', r'\').toUpperCase()),
        heavyWorktreeKey(wt),
      );
    }
    expect(heavyWorktreeKey('$wt-2'), isNot(heavyWorktreeKey(wt)));
  });

  // A child skips the worktree lock only when its parent holds this very
  // checkout's (FUSHI_HEAVY_WORKTREE_LOCK naming it); a parent's slot alone
  // (FUSHI_HEAVY_LEASE, an analyze) or another checkout's lock does not count.
  test(
    'a child skips the worktree lock only for the checkout its parent holds',
    () async {
      final String wt = '${tmp.path}/wt';
      final HeavyLease t = await take(4, kind: HeavyKind.test, worktree: wt);
      expect(t.childEnvironment[kHeavyWorktreeLockEnv], wt);
      Future<String> swap(Map<String, String> extra) => withHeavyWorktreeLock(
        wt,
        'native libraries',
        () async => 'swapped',
        waitMax: const Duration(seconds: 1),
        environment: <String, String>{...env(4), ...extra},
        log: (_) {},
      );
      // Under the test's own child environment: held by the parent.
      Duration? waited;
      expect(
        await withHeavyWorktreeLock(
          wt,
          'native libraries',
          () async => 'swapped',
          environment: <String, String>{...env(4), ...t.childEnvironment},
          waited: (Duration d) => waited = d,
          log: (_) {},
        ),
        'swapped',
      );
      expect(waited, Duration.zero);
      // A child of a run in another checkout: not held, waits, gives up.
      await expectLater(
        swap(<String, String>{kHeavyWorktreeLockEnv: '${tmp.path}/wt2'}),
        throwsA(isA<HeavyLeaseTimeout>()),
      );
      // A child of an analyze lease: a slot, no worktree lock.
      final HeavyLease a = await take(4, kind: HeavyKind.analyze, worktree: wt);
      expect(a.childEnvironment.containsKey(kHeavyLeaseEnv), isTrue);
      expect(a.childEnvironment.containsKey(kHeavyWorktreeLockEnv), isFalse);
      await expectLater(
        swap(a.childEnvironment),
        throwsA(isA<HeavyLeaseTimeout>()),
      );
      // A test nested under that analyze takes no slot but still the lock.
      Future<HeavyLease> nested() => acquireHeavyLease(
        need: heavyNeedFor(HeavyKind.test),
        label: 'nested-test',
        worktreeRoot: wt,
        waitMax: const Duration(seconds: 1),
        environment: <String, String>{...env(4), ...a.childEnvironment},
        readMemory: () => roomy,
        poll: const Duration(milliseconds: 50),
        log: (_) {},
      );
      await expectLater(nested(), throwsA(isA<HeavyLeaseTimeout>()));
      t.release();
      final HeavyLease n = await nested();
      addTearDown(n.release);
      expect(n.slot, isNull);
      expect(n.holdsWorktreeLock, isTrue);
      expect(n.childEnvironment, <String, String>{kHeavyWorktreeLockEnv: wt});
      n.release();
      a.release();
    },
  );

  // Swapping the prebuilt native libraries waits for the worktree lock a test
  // of the checkout holds (host_native_libs.dart), bounded like a lease.
  test(
    'withHeavyWorktreeLock waits for a test of the checkout; gives up past waitMax',
    () async {
      final String wt = '${tmp.path}/wt';
      final HeavyLease t = await take(4, kind: HeavyKind.test, worktree: wt);
      bool ran = false;
      await expectLater(
        withHeavyWorktreeLock(
          wt,
          'native libraries',
          () async => ran = true,
          waitMax: const Duration(seconds: 1),
          environment: env(4),
          log: (_) {},
        ),
        throwsA(
          isA<HeavyLeaseTimeout>().having(
            (HeavyLeaseTimeout e) => e.message,
            'message',
            allOf(
              contains('native libraries gives up'),
              contains('worktree still busy'),
            ),
          ),
        ),
      );
      expect(ran, isFalse);
      t.release();
      expect(
        await withHeavyWorktreeLock(
          wt,
          'native libraries',
          () async => 'swapped',
          waitMax: const Duration(seconds: 1),
          environment: env(4),
          log: (_) {},
        ),
        'swapped',
      );
      // While it holds the lock, a test of the checkout waits.
      await withHeavyWorktreeLock(
        wt,
        'native libraries',
        () async {
          await expectLater(
            take(4, kind: HeavyKind.test, worktree: wt),
            throwsA(isA<HeavyLeaseTimeout>()),
          );
        },
        environment: env(4),
        log: (_) {},
      );
    },
  );

  // Queue, never give up (2026-10-03, owner's call): without a wait limit a
  // waiter stays queued however long the machine is busy.
  test('without a wait limit a waiter queues until a slot frees', () async {
    final HeavyLease a = await take(1);
    bool admitted = false;
    final Future<HeavyLease> waiting = take(1, waitMax: null)
      ..then((_) => admitted = true);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(admitted, isFalse);
    expect(
      readHeavyQueue(Directory('${tmp.path}/state')).map((q) => q.label),
      <String>['lease-other'],
    );
    a.release();
    final HeavyLease b = await waiting;
    expect(b.slot, 0);
    expect(readHeavyQueue(Directory('${tmp.path}/state')), isEmpty);
    b.release();
  });

  // 2026-11-22 (owner): a queue that already says the wait limit cannot be
  // met is not waited out; without such a prediction the limit still runs.
  group('a wait limit the queue cannot meet', () {
    Future<HeavyLease> limited(Map<String, Duration> typical) =>
        acquireHeavyLease(
          need: heavyNeedFor(HeavyKind.other),
          label: 'limited',
          waitMax: const Duration(minutes: 10),
          environment: env(1),
          readMemory: () => roomy,
          poll: const Duration(milliseconds: 50),
          log: (_) {},
          typicalRuns: typical,
        );

    test('gives up at once, names the prediction, leaves the queue', () async {
      final HeavyLease a = await take(1);
      final Stopwatch sw = Stopwatch()..start();
      await expectLater(
        limited(<String, Duration>{'other': const Duration(minutes: 40)}),
        throwsA(
          isA<HeavyLeaseTimeout>().having(
            (HeavyLeaseTimeout e) => e.message,
            'message',
            allOf(contains('gives up now'), contains('10 min limit')),
          ),
        ),
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 10)));
      expect(readHeavyQueue(Directory('${tmp.path}/state')), isEmpty);
      a.release();
    });

    // The prediction is this machine's queue only: a run also offered to
    // the other machines may be taken there any minute.
    test('does not give up while another machine may take it', () async {
      final HeavyLease a = await take(1);
      final _FakeRival rival = _FakeRival();
      bool settled = false;
      final Future<HeavyLease> waiting = acquireHeavyLease(
        need: heavyNeedFor(HeavyKind.other),
        label: 'limited',
        waitMax: const Duration(minutes: 10),
        environment: env(1),
        readMemory: () => roomy,
        poll: const Duration(milliseconds: 50),
        log: (_) {},
        rival: rival,
        typicalRuns: <String, Duration>{'other': const Duration(minutes: 40)},
      )..whenComplete(() => settled = true).ignore();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(settled, isFalse);
      rival.tookIt = true;
      await expectLater(waiting, throwsA(isA<HeavyLeaseWithdrawn>()));
      a.release();
    });

    // A waiter ahead that the memory budget keeps out may be passed
    // (heavyMayGoAhead), so its typical run is not counted ahead.
    test('does not count a waiter ahead it may go ahead of', () async {
      final String? dart = _dartExecutable();
      if (dart == null) {
        markTestSkipped('no dart executable to hold a ticket in a child');
        return;
      }
      final HeavyLease b = await take(1, kind: HeavyKind.build);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // The head: another process's run of 16 GB that does not fit next to
      // the build's 16 GB within 30000 MB, queued after the build started.
      final Directory queue = Directory('${tmp.path}/state/queue')
        ..createSync(recursive: true);
      final String head =
          '${'${DateTime.now().microsecondsSinceEpoch}'.padLeft(20, '0')}'
          '-1-0';
      File('${queue.path}/$head.json').writeAsStringSync(
        '{"pid":1,"label":"head","bookedMb":16384,"kind":"other"}',
      );
      final File holder = File('${tmp.path}/hold.dart')
        ..writeAsStringSync(_holdLockScript);
      final Process child = await Process.start(dart, <String>[
        holder.path,
        '${queue.path}/$head.ticket',
      ]);
      try {
        await child.stdout
            .transform(const SystemEncoding().decoder)
            .firstWhere((String l) => l.contains('locked'))
            .timeout(const Duration(seconds: 60));
        bool gone = false;
        bool settled = false;
        // A 12 GB test may go ahead of it: counting the head's 40 min
        // would predict 43 min and give up; without it, 3 min.
        final Future<HeavyLease> waiting = acquireHeavyLease(
          need: heavyNeedFor(HeavyKind.test),
          label: 'limited',
          waitMax: const Duration(minutes: 10),
          environment: env(1, budgetMb: 30000),
          readMemory: () => roomy,
          poll: const Duration(milliseconds: 50),
          log: (_) {},
          callerGone: () => gone,
          typicalRuns: <String, Duration>{
            'build': const Duration(minutes: 3),
            'other': const Duration(minutes: 40),
          },
        )..whenComplete(() => settled = true).ignore();
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(settled, isFalse);
        expect(
          readHeavyQueue(Directory('${tmp.path}/state')).map((q) => q.label),
          <String>['head', 'limited'],
        );
        gone = true;
        await expectLater(waiting, throwsA(isA<HeavyLeaseCallerGone>()));
      } finally {
        await child.stdin.close();
        await child.exitCode.timeout(const Duration(seconds: 30));
        b.release();
      }
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('keeps waiting while the prediction fits the limit', () async {
      final HeavyLease a = await take(1);
      bool settled = false;
      final Future<HeavyLease> waiting = limited(<String, Duration>{
        'other': const Duration(minutes: 3),
      })..whenComplete(() => settled = true).ignore();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(settled, isFalse);
      a.release();
      final HeavyLease b = await waiting;
      expect(b.slot, 0);
      b.release();
    });
  });

  // 2026-11-20: a stopped tool call left heavy.dart queued with nobody
  // waiting; once admitted its command died in the dead console
  // (0xC0000142) and the next orphan took the slot (heavy_lease.dart
  // HeavyCallerWatch).
  group('a held slot is bound to its holder (HeavyLeaseGuard)', () {
    // 2026-11-29: a pre_push_check whose caller had been stopped held a slot
    // for 67 minutes; only heavy.dart watched its caller then.
    test('the caller going while the slot is held is a loss, reported once, '
        'for any tool that took the lease', () async {
      bool gone = false;
      final HeavyLease lease = await acquireHeavyLease(
        need: heavyNeedFor(HeavyKind.other),
        label: 'pre-push tests',
        environment: env(1),
        readMemory: () => roomy,
        poll: const Duration(milliseconds: 50),
        guardEvery: const Duration(milliseconds: 20),
        log: (_) {},
        callerGone: () => gone,
      );
      addTearDown(lease.release);
      final List<HeavyLeaseLoss> lost = <HeavyLeaseLoss>[];
      lease.onLost = lost.add;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(lost, isEmpty);
      gone = true;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(lost, <HeavyLeaseLoss>[HeavyLeaseLoss.callerGone]);
    });

    // A lane without a slot has no Job Object to end the run either (off,
    // CI), so the caller is all that tells it nobody waits any more.
    for (final MapEntry<String, Map<String, String>> lane
        in <String, Map<String, String>>{
          'FUSHI_HEAVY=off': <String, String>{'FUSHI_HEAVY': 'off'},
          'CI': <String, String>{'CI': 'true'},
          'held by parent pid 4242': <String, String>{kHeavyLeaseEnv: '4242'},
        }.entries) {
      test('a lease without a slot (${lane.key}) is bound to the caller all '
          'the same', () async {
        bool gone = false;
        final HeavyLease lease = await acquireHeavyLease(
          need: heavyNeedFor(HeavyKind.test),
          label: 'no slot',
          environment: <String, String>{...env(1), ...lane.value},
          readMemory: () => roomy,
          guardEvery: const Duration(milliseconds: 20),
          log: (_) {},
          callerGone: () => gone,
        );
        addTearDown(lease.release);
        expect(lease.slot, isNull);
        expect(lease.skipReason, lane.key);
        final List<HeavyLeaseLoss> lost = <HeavyLeaseLoss>[];
        lease.onLost = lost.add;
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(lost, isEmpty);
        gone = true;
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(lost, <HeavyLeaseLoss>[HeavyLeaseLoss.callerGone]);
      });
    }

    test('a handler for a loss cannot be set on a lease that is no longer '
        'watched: it would never be called', () async {
      final HeavyLease lease = await acquireHeavyLease(
        need: heavyNeedFor(HeavyKind.other),
        label: 'released',
        environment: <String, String>{...env(1), 'FUSHI_HEAVY': 'off'},
        readMemory: () => roomy,
        log: (_) {},
        callerGone: () => false,
      );
      lease.release();
      expect(() => lease.onLost = (_) {}, throwsStateError);
    });

    test('a released slot is no longer watched', () async {
      bool gone = false;
      final HeavyLease lease = await acquireHeavyLease(
        need: heavyNeedFor(HeavyKind.other),
        label: 'done',
        environment: env(1),
        readMemory: () => roomy,
        guardEvery: const Duration(milliseconds: 20),
        log: (_) {},
        callerGone: () => gone,
      );
      final List<HeavyLeaseLoss> lost = <HeavyLeaseLoss>[];
      lease.onLost = lost.add;
      lease.release();
      gone = true;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(lost, isEmpty);
    });

    test('a tree that uses no CPU time for the idle limit is a loss; one '
        'that works is not, however long it runs', () async {
      Duration cpu = Duration.zero;
      final List<HeavyLeaseLoss> lost = <HeavyLeaseLoss>[];
      final HeavyLeaseGuard guard = HeavyLeaseGuard(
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
      expect(lost, <HeavyLeaseLoss>[HeavyLeaseLoss.idle]);
      expect(guard.watching, isFalse);
    });

    test('no idle limit, or no CPU time to read: only the caller is '
        'watched; neither: nothing is', () {
      expect(
        HeavyLeaseGuard(
          label: 'dist local worker',
          cpuTime: () => Duration.zero,
          idleLimit: null,
        ).watching,
        isFalse,
      );
      final HeavyLeaseGuard caller = HeavyLeaseGuard(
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

    test('a lost holder leaves with the code of its loss', () {
      expect(heavyLeaseLossExit(HeavyLeaseLoss.callerGone), 78);
      expect(heavyLeaseLossExit(HeavyLeaseLoss.idle), 76);
    });

    test('the job says how much CPU time its tree used', () {
      final HeavyJob? job = joinHeavyJob(null);
      if (job == null) return; // not Windows x64, or CI
      final Duration? before = job.cpuTime();
      expect(before, isNotNull);
      int spin = 0;
      final Stopwatch sw = Stopwatch()..start();
      while (sw.elapsedMilliseconds < 300) {
        spin++;
      }
      expect(spin, greaterThan(0));
      expect(job.cpuTime()! - before!, greaterThan(Duration.zero));
    });
  });

  group('the caller is gone', () {
    Future<HeavyLease> queue({
      required bool Function() callerGone,
      String? worktree,
    }) => acquireHeavyLease(
      need: HeavyNeed(
        kind: HeavyKind.test,
        capMb: 2048,
        worktreeExclusive: worktree != null,
      ),
      label: 'orphan',
      worktreeRoot: worktree,
      environment: env(1),
      readMemory: () => roomy,
      poll: const Duration(milliseconds: 50),
      log: (_) {},
      callerGone: callerGone,
    );

    test('a queued run leaves the queue and takes no slot', () async {
      final Directory state = Directory('${tmp.path}/state');
      final HeavyLease busy = await take(1);
      bool gone = false;
      final Future<HeavyLease> orphan = queue(callerGone: () => gone);
      final Future<void> leaves = expectLater(
        orphan,
        throwsA(isA<HeavyLeaseCallerGone>()),
      );
      final Stopwatch sw = Stopwatch()..start();
      while (readHeavyQueue(state).isEmpty) {
        if (sw.elapsed > const Duration(seconds: 20)) fail('never queued');
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      gone = true;
      await leaves;
      expect(readHeavyQueue(state), isEmpty);
      expect(
        Directory('${state.path}/queue').listSync(),
        isEmpty,
        reason: 'ticket left behind',
      );
      // The slot it waited for goes to the next one, not to it.
      busy.release();
      final HeavyLease next = await take(1);
      expect(next.slot, 0);
    });

    test('one waiting for its worktree lets the worktree go', () async {
      final String wt = '${tmp.path}/wt';
      bool gone = false;
      final HeavyLease holder = await queue(
        callerGone: () => false,
        worktree: wt,
      );
      final Future<void> leaves = expectLater(
        queue(callerGone: () => gone, worktree: wt),
        throwsA(isA<HeavyLeaseCallerGone>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 600));
      gone = true;
      await leaves;
      holder.release();
      // Neither left the worktree lock held.
      final HeavyLease again = await queue(
        callerGone: () => false,
        worktree: wt,
      );
      again.release();
    });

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

      // The watch is what acquireHeavyLease is given.
      final HeavyLease busy = await take(1);
      reads = <int>[5, 2, 0, 0];
      final HeavyCallerWatch q = HeavyCallerWatch(next);
      await expectLater(
        queue(callerGone: q.gone),
        throwsA(isA<HeavyLeaseCallerGone>()),
      );
      busy.release();
    });

    test('this process is watched by its own console on Windows only', () {
      final HeavyCallerWatch own = HeavyCallerWatch.forThisProcess();
      if (!Platform.isWindows) expect(own.watching, isFalse);
      // A console that is there is not gone, whatever the test runner has.
      expect(own.gone(), isFalse);
      expect(own.gone(), isFalse);
    });
  });

  test('a dead waiter\'s ticket is swept, not waited on', () async {
    final Directory queue = Directory('${tmp.path}/state/queue')
      ..createSync(recursive: true);
    File('${queue.path}/00000000000000000001-1-0.ticket').createSync();
    File(
      '${queue.path}/00000000000000000001-1-0.json',
    ).writeAsStringSync('{"pid":1,"label":"dead"}');
    final HeavyLease a = await take(1);
    expect(a.waited, lessThan(const Duration(seconds: 1)));
    expect(queue.listSync(), isEmpty);
    a.release();
  });

  // Windows: deleting a file opens it with DELETE access, and until that
  // handle closes every other open of it fails with a sharing violation. A
  // waiter probing a ticket at that moment used to die with exit 255, however
  // long it had already queued. Any handle opened without sharing refuses the
  // probe the same way, which is what the helper process holds here.
  test(
    'a ticket another process has open unshared reads as live, not a crash',
    () async {
      final Directory state = Directory('${tmp.path}/state');
      final Directory queue = Directory('${state.path}/queue')
        ..createSync(recursive: true);
      const String name = '00000000000000000001-1-0';
      final File ticket = File('${queue.path}/$name.ticket')..createSync();
      final Process holder = await Process.start(
        'powershell.exe',
        <String>['-NoProfile', '-NonInteractive', '-Command', _holdUnsharedPs],
        environment: <String, String>{'HEAVY_TEST_FILE': ticket.path},
      );
      addTearDown(holder.kill);
      final Stream<String> lines = holder.stdout
          .transform(systemEncoding.decoder)
          .transform(const LineSplitter());
      expect(await lines.first, 'held');

      expect(readHeavyQueue(state).map((HeavyQueued q) => q.name), <String>[
        name,
      ]);
      expect(ticket.existsSync(), isTrue);

      holder.kill();
      await holder.exitCode;
      // Nobody holds it now: an ordinary dead ticket, swept.
      expect(readHeavyQueue(state), isEmpty);
      expect(ticket.existsSync(), isFalse);
    },
    skip: Platform.isWindows ? false : 'sharing violations are Windows-only',
  );

  // First come, first served across processes: a free slot goes to the oldest
  // live ticket, not to whoever polls first.
  test(
    'a free slot waits for an earlier live ticket in another process',
    () async {
      final String? dart = _dartExecutable();
      if (dart == null) {
        markTestSkipped('no dart executable to hold a ticket in a child');
        return;
      }
      final Directory queue = Directory('${tmp.path}/state/queue')
        ..createSync(recursive: true);
      const String early = '00000000000000000001-1-0';
      File(
        '${queue.path}/$early.json',
      ).writeAsStringSync('{"pid":1,"label":"earlier run"}');
      final File holder = File('${tmp.path}/hold.dart')
        ..writeAsStringSync(_holdLockScript);
      final Process child = await Process.start(dart, <String>[
        holder.path,
        '${queue.path}/$early.ticket',
      ]);
      try {
        await child.stdout
            .transform(const SystemEncoding().decoder)
            .firstWhere((String l) => l.contains('locked'))
            .timeout(const Duration(seconds: 60));
        await expectLater(
          take(1),
          throwsA(
            isA<HeavyLeaseTimeout>().having(
              (HeavyLeaseTimeout e) => e.message,
              'message',
              allOf(contains('queued behind 1'), contains('earlier run')),
            ),
          ),
        );
      } finally {
        await child.stdin.close();
        await child.exitCode.timeout(const Duration(seconds: 30));
      }
      final HeavyLease a = await take(1);
      expect(a.slot, 0);
      expect(File('${queue.path}/$early.ticket').existsSync(), isFalse);
      a.release();
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  // 2026-10-25 (owner's feedback: "analyze barely uses CPU but holds task
  // slots and slows the tests down"): analyze takes no regular slot and no
  // queue ticket, only memory budget.
  test('analyze runs while every slot is busy and never queues', () async {
    final HeavyLease t = await take(1, kind: HeavyKind.test);
    bool queued = false;
    final Future<HeavyLease> waiting = take(
      1,
      kind: HeavyKind.test,
      waitMax: null,
    )..then((_) => queued = true);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(readHeavyQueue(Directory('${tmp.path}/state')), hasLength(1));
    final HeavyLease a = await take(1, kind: HeavyKind.analyze);
    expect(a.slot, kLightSlotBase);
    expect(a.waited, lessThan(const Duration(seconds: 1)));
    // It took no ticket and left the regular slot for the queued test.
    expect(
      readHeavyQueue(Directory('${tmp.path}/state')).map((q) => q.label),
      <String>['lease-test'],
    );
    expect(queued, isFalse);
    t.release();
    final HeavyLease t2 = await waiting;
    expect(t2.slot, 0);
    a.release();
    t2.release();
  });

  test('light slots are bounded and still book the budget', () async {
    final HeavyLease a1 = await take(1, kind: HeavyKind.analyze);
    final HeavyLease a2 = await take(1, kind: HeavyKind.analyze);
    expect(<int?>{a1.slot, a2.slot}, <int>{kLightSlotBase, kLightSlotBase + 1});
    await expectLater(
      take(1, kind: HeavyKind.analyze),
      throwsA(
        isA<HeavyLeaseTimeout>().having(
          (HeavyLeaseTimeout e) => e.message,
          'message',
          contains('all $kLightSlotCount light slots busy'),
        ),
      ),
    );
    // Two analyzes (16384 MB) + a test (12288 MB) > a 16 GB budget.
    await expectLater(
      take(1, kind: HeavyKind.test, budgetMb: 16384),
      throwsA(
        isA<HeavyLeaseTimeout>().having(
          (HeavyLeaseTimeout e) => e.message,
          'message',
          contains('16384 MB booked + 12288 MB > 16384 MB'),
        ),
      ),
    );
    a2.release();
    a1.release();
  });

  test('children inherit the lease; nested tools take none', () async {
    final HeavyLease a = await take(1);
    expect(a.childEnvironment[kHeavyLeaseEnv], '$pid');
    final HeavyLease nested = await acquireHeavyLease(
      need: heavyNeedFor(HeavyKind.test),
      label: 'nested',
      worktreeRoot: '${tmp.path}/wt',
      environment: <String, String>{...env(1), ...a.childEnvironment},
      readMemory: () => roomy,
      log: (_) {},
    );
    expect(nested.slot, isNull);
    expect(nested.skipReason, contains('$pid'));
    // The parent holds a slot but no worktree lock, so the nested test takes
    // the checkout's lock itself and hands that (only that) to its children.
    expect(nested.holdsWorktreeLock, isTrue);
    expect(nested.childEnvironment, <String, String>{
      kHeavyWorktreeLockEnv: '${tmp.path}/wt',
    });
    nested.release();
    a.release();
  });

  // 2026-11-11 (owner's call after a night of 20-run queues): a 7.5 GB test at
  // the head that did not fit the budget kept seven 2 GB `dart test` runs
  // waiting behind it with two of three slots idle.
  group('going ahead of a run that does not fit the budget', () {
    HeavyNeed booking(int mb) =>
        HeavyNeed(kind: HeavyKind.test, capMb: mb, worktreeExclusive: false);

    Future<HeavyLease> submit(
      HeavyNeed need, {
      List<String>? said,
      Duration? waitMax = const Duration(seconds: 1),
    }) async {
      final HeavyLease lease = await acquireHeavyLease(
        need: need,
        label: 'books-${need.bookedMb}',
        waitMax: waitMax,
        environment: env(3, budgetMb: 16384),
        readMemory: () => roomy,
        poll: const Duration(milliseconds: 50),
        log: (String l) => said?.add(l),
      );
      addTearDown(lease.release);
      return lease;
    }

    /// A live ticket of another process that queued just now and books
    /// [bookedMb]; the returned callback ends that process.
    Future<Future<void> Function()> queuedElsewhere(int bookedMb) async {
      final Directory queue = Directory('${tmp.path}/state/queue')
        ..createSync(recursive: true);
      final String name =
          '${'${DateTime.now().microsecondsSinceEpoch}'.padLeft(20, '0')}-1-0';
      File(
        '${queue.path}/$name.json',
      ).writeAsStringSync('{"pid":1,"label":"big test","bookedMb":$bookedMb}');
      final File holder = File('${tmp.path}/hold.dart')
        ..writeAsStringSync(_holdLockScript);
      final Process child = await Process.start(_dartExecutable()!, <String>[
        holder.path,
        '${queue.path}/$name.ticket',
      ]);
      await child.stdout
          .transform(const SystemEncoding().decoder)
          .firstWhere((String l) => l.contains('locked'))
          .timeout(const Duration(seconds: 60));
      return () async {
        await child.stdin.close();
        await child.exitCode.timeout(const Duration(seconds: 30));
      };
    }

    test(
      'a small run takes a free slot ahead of it; the head keeps its place',
      () async {
        if (_dartExecutable() == null) {
          markTestSkipped('no dart executable to hold a ticket in a child');
          return;
        }
        final HeavyLease running = await submit(booking(10240));
        final Future<void> Function() endHead = await queuedElsewhere(7680);
        try {
          final List<String> said = <String>[];
          final HeavyLease small = await submit(booking(2048), said: said);
          expect(small.slot, 1);
          expect(said.join('\n'), contains('goes ahead of 1 earlier run(s)'));
          expect(
            readHeavyQueue(
              Directory('${tmp.path}/state'),
            ).map((HeavyQueued q) => q.label),
            <String>['big test'],
          );
          // As large as the head: it does not fit either, and waits its turn.
          await expectLater(
            submit(booking(7680)),
            throwsA(
              isA<HeavyLeaseTimeout>().having(
                (HeavyLeaseTimeout e) => e.message,
                'message',
                contains('queued behind 1'),
              ),
            ),
          );
          small.release();
        } finally {
          await endHead();
        }
        running.release();
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );

    test(
      'not when the head could start, nor into the room the head needs',
      () async {
        if (_dartExecutable() == null) {
          markTestSkipped('no dart executable to hold a ticket in a child');
          return;
        }
        final HeavyLease running = await submit(booking(6000));
        final Future<void> Function() endHead = await queuedElsewhere(7680);
        try {
          // 6000 + 7680 fits: the head starts at its next look, nobody
          // slips in front of it meanwhile.
          await expectLater(
            submit(booking(2048)),
            throwsA(isA<HeavyLeaseTimeout>()),
          );
          // An analyze (never queues, books 8192) started after the head
          // queued: the head is blocked now, and 8192 + 2048 more would leave
          // less than its 7680 of the 16384 once the older run is done.
          await Future<void>.delayed(const Duration(milliseconds: 20));
          final HeavyLease analyze = await acquireHeavyLease(
            need: heavyNeedFor(HeavyKind.analyze),
            label: 'analyze',
            environment: env(3, budgetMb: 16384),
            readMemory: () => roomy,
            log: (_) {},
          );
          addTearDown(analyze.release);
          await expectLater(
            submit(booking(2048)),
            throwsA(
              isA<HeavyLeaseTimeout>().having(
                (HeavyLeaseTimeout e) => e.message,
                'message',
                contains('queued behind 1'),
              ),
            ),
          );
          analyze.release();
        } finally {
          await endHead();
        }
        running.release();
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });

  // 2026-11-11: stopping a tool call does not reach a heavy.dart below a
  // `bash script.sh` hop on Windows, so a re-launched script queued the same
  // run again next to the one nobody was reading any more (four instances of
  // one script that night).
  group('the same command submitted again from the same directory', () {
    Future<HeavyLease> submit(
      String runKey, {
      String? worktree,
      List<String>? said,
      Duration? waitMax,
    }) => acquireHeavyLease(
      need: HeavyNeed(
        kind: HeavyKind.test,
        capMb: 2048,
        worktreeExclusive: worktree != null,
      ),
      label: 'run-$runKey',
      worktreeRoot: worktree,
      runKey: runKey,
      waitMax: waitMax,
      environment: env(1),
      readMemory: () => roomy,
      poll: const Duration(milliseconds: 50),
      log: (String l) => said?.add(l),
    );

    Future<void> until(bool Function() ok) async {
      final Stopwatch sw = Stopwatch()..start();
      while (!ok()) {
        if (sw.elapsed > const Duration(seconds: 20)) fail('timed out');
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    test('takes the queued one\'s place; that one leaves', () async {
      final Directory state = Directory('${tmp.path}/state');
      final String wt = '${tmp.path}/wt';
      final HeavyLease busy = await take(1);
      final Future<HeavyLease> first = submit('k', worktree: wt);
      final Future<void> firstLeaves = expectLater(
        first,
        throwsA(
          isA<HeavyLeaseSuperseded>().having(
            (HeavyLeaseSuperseded e) => e.byPid,
            'byPid',
            pid,
          ),
        ),
      );
      await until(() => readHeavyQueue(state).length == 1);
      final HeavyQueued was = readHeavyQueue(state).single;

      final List<String> said = <String>[];
      final Future<HeavyLease> again = submit('k', worktree: wt, said: said);
      await firstLeaves;
      await until(
        () =>
            readHeavyQueue(state).length == 1 &&
            readHeavyQueue(state).single.name != was.name,
      );
      final HeavyQueued now = readHeavyQueue(state).single;
      expect(now.enqueuedUs, was.enqueuedUs);
      expect(now.runKey, 'k');
      expect(said.join('\n'), contains('taking its place in the queue'));

      busy.release();
      final HeavyLease lease = await again;
      expect(lease.slot, 0);
      lease.release();
      expect(
        Directory('${state.path}/queue').listSync(),
        isEmpty,
        reason: 'ticket or .superseded marker left behind',
      );
    });

    test('another command in the same worktree just waits its turn', () async {
      final Directory state = Directory('${tmp.path}/state');
      final String wt = '${tmp.path}/wt';
      final HeavyLease busy = await take(1);
      bool firstDone = false;
      final Future<HeavyLease> first = submit('k', worktree: wt)
        ..then((_) => firstDone = true);
      await until(() => readHeavyQueue(state).length == 1);
      await expectLater(
        submit('other', worktree: wt, waitMax: const Duration(seconds: 1)),
        throwsA(
          isA<HeavyLeaseTimeout>().having(
            (HeavyLeaseTimeout e) => e.message,
            'message',
            contains('worktree still busy'),
          ),
        ),
      );
      expect(firstDone, isFalse);
      busy.release();
      (await first).release();
    });

    test(
      'a queued run in another process is told through its ticket',
      () async {
        final String? dart = _dartExecutable();
        if (dart == null) {
          markTestSkipped('no dart executable to hold a ticket in a child');
          return;
        }
        final Directory state = Directory('${tmp.path}/state');
        final Directory queue = Directory('${state.path}/queue')
          ..createSync(recursive: true);
        const String early = '00000000000000000007-4242-0';
        File('${queue.path}/$early.json').writeAsStringSync(
          '{"pid":4242,"label":"first","bookedMb":2048,"runKey":"k"}',
        );
        final File holder = File('${tmp.path}/hold.dart')
          ..writeAsStringSync(_holdLockScript);
        final Process child = await Process.start(dart, <String>[
          holder.path,
          '${queue.path}/$early.ticket',
        ]);
        final HeavyLease busy = await take(1);
        final Future<HeavyLease> again;
        try {
          await child.stdout
              .transform(const SystemEncoding().decoder)
              .firstWhere((String l) => l.contains('locked'))
              .timeout(const Duration(seconds: 60));
          again = submit('k');
          final File marker = File('${queue.path}/$early.superseded');
          await until(marker.existsSync);
          expect(marker.readAsStringSync(), '$pid');
          // Queued under the superseded run's time, so in its place.
          expect(
            readHeavyQueue(state).map((HeavyQueued q) => q.name),
            contains(startsWith('00000000000000000007-$pid-')),
          );
        } finally {
          await child.stdin.close();
          await child.exitCode.timeout(const Duration(seconds: 30));
        }
        busy.release();
        final HeavyLease lease = await again;
        lease.release();
        expect(queue.listSync(), isEmpty);
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });

  // pre_push_check --no-lease (2026-10-02): a caller that schedules runs
  // itself drops the memory ceiling, never the priority or the kill-on-exit
  // that stops a leftover flutter_tester holding sqlite3.dll.
  test('the job keeps priority and kill-on-close without a memory ceiling', () {
    const int priorityClass = 0x20; // JOB_OBJECT_LIMIT_PRIORITY_CLASS
    const int jobMemory = 0x200; // JOB_OBJECT_LIMIT_JOB_MEMORY
    const int killOnClose = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    expect(
      heavyJobLimitFlags(memoryCap: true),
      priorityClass | jobMemory | killOnClose,
    );
    expect(heavyJobLimitFlags(memoryCap: false), priorityClass | killOnClose);
  });
}

/// The SDK's dart next to the running flutter (FLUTTER_ROOT is set by the
/// flutter tool), or null where it cannot be found.
String? _dartExecutable() {
  final String? root = Platform.environment['FLUTTER_ROOT'];
  if (root == null || root.isEmpty) return null;
  final String exe = Platform.isWindows ? 'dart.exe' : 'dart';
  final File f = File('$root/bin/cache/dart-sdk/bin/$exe');
  return f.existsSync() ? f.path : null;
}

/// PowerShell: holds `$env:HEAVY_TEST_FILE` open with no sharing until it is
/// killed.
const String _holdUnsharedPs =
    r"$f = [IO.File]::Open($env:HEAVY_TEST_FILE, 'Open', 'ReadWrite', 'None'); "
    r"[Console]::Out.WriteLine('held'); "
    r'Start-Sleep -Seconds 600';

/// Holds an exclusive lock on args[0] until its stdin closes.
const String _holdLockScript = '''
import 'dart:io';

void main(List<String> args) {
  final RandomAccessFile f = File(args[0]).openSync(mode: FileMode.append);
  f.lockSync(FileLock.exclusive);
  stdout.writeln('locked');
  stdin.listen((_) {}, onDone: () {
    f.closeSync();
    exit(0);
  });
}
''';

/// The other machines' side of a queued run: takes it once [tookIt] is set.
class _FakeRival implements HeavyLeaseRival {
  @override
  bool tookIt = false;

  @override
  bool claimHere() => !tookIt;
}
