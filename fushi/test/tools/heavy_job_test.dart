import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_budget.dart' show heavyCapHit;
import '../../tool/test_flow/heavy_job.dart';
import '../../tool/test_flow/step_processes.dart';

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
    if (Platform.isWindows) {
      expect(
        heavyWorktreeKey(wt.replaceAll('/', r'\').toUpperCase()),
        heavyWorktreeKey(wt),
      );
    }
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

    test('the job says how much CPU time its tree used', () {
      final HeavyJob? job = joinHeavyJob();
      if (job == null) return; // not Windows x64, or CI / FUSHI_HEAVY=off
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

  test('the tool\'s job: priority and kill-on-close, never a memory ceiling '
      '(BUG-5877)', () {
    const int priorityClass = 0x20; // JOB_OBJECT_LIMIT_PRIORITY_CLASS
    const int jobMemory = 0x200; // JOB_OBJECT_LIMIT_JOB_MEMORY
    const int killOnClose = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    expect(kHeavyJobLimitFlags, priorityClass | killOnClose);
    expect(kHeavyJobLimitFlags & jobMemory, 0);
  });

  // BUG-5877: heavy.dart sat in the Job that held its command to the run's
  // ceiling. When the analysis server filled it, the tool's own VM could
  // not commit a new worker thread's stack and aborted (`Could not start
  // thread DartWorker: 22`, 0xC0000409) -- no verdict, no peak, no history
  // line. Now the command alone is under the ceiling, in a job of its own:
  // a command that fills it to the brim and stays there leaves the tool
  // free to start threads, and the tool reads the command's peak.
  test('a command held at its ceiling does not starve the tool that runs it '
      '(BUG-5877)', () async {
    if (!Platform.isWindows) return; // Job Objects
    final HeavyJob? job = joinHeavyJob();
    if (job == null) return; // 32-bit, CI or FUSHI_HEAVY=off: no jobs at all
    const int capMb = 700;
    final StepProcesses steps = StepProcesses(capMb: capMb);
    try {
      // Commits native memory in its job until Windows refuses (16 MB, then
      // 4 MB blocks), then holds it full for a while: the moment the tool
      // would have died in -- in the old arrangement it can no longer commit
      // the 64 MB below. Native blocks, not the managed heap, and nothing
      // smaller than 4 MB, so the CLR keeps enough room to report "full";
      // the filler may still die of its full job later, which is fine --
      // only the tool's survival is under test.
      final Process filler = await steps.start('powershell', <String>[
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'$n = 0; foreach ($size in 16MB, 4MB) { try { while ($true) { '
            r'[void][Runtime.InteropServices.Marshal]::AllocHGlobal($size); '
            r'$n++ } } catch { } }; '
            r'[Console]::Out.WriteLine("full"); [Console]::Out.Flush(); '
            r'Start-Sleep -Seconds 4; [Console]::Out.WriteLine($n)',
      ]);
      final Completer<void> full = Completer<void>();
      final Future<void> out = filler.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .forEach((String l) {
            if (l.trim() == 'full' && !full.isCompleted) full.complete();
          });
      final Future<void> err = filler.stderr.drain<void>();
      unawaited(
        filler.exitCode.then((int code) {
          if (!full.isCompleted) {
            full.completeError(StateError('filler exited $code before full'));
          }
        }),
      );
      await full.future.timeout(const Duration(minutes: 2));
      // The job is at its ceiling now. The tool still commits memory of its
      // own -- what it could not do inside that job --
      final Uint8List mine = Uint8List(64 << 20);
      for (int i = 0; i < mine.length; i += 4096) {
        mine[i] = 1;
      }
      expect(mine[mine.length - 4096], 1);
      // -- and still runs commands of its own side by side: each one's exit
      // and pipes come back through wait callbacks on pool threads, the
      // path whose worker thread start aborted the tool (isolate `temp`).
      final StepProcesses more = StepProcesses();
      try {
        final List<int> codes = await Future.wait(<Future<int>>[
          for (int i = 0; i < 16; i++)
            more.start('cmd', <String>['/c', 'exit', '$i']).then((
              Process p,
            ) async {
              await Future.wait(<Future<void>>[
                p.stdout.drain<void>(),
                p.stderr.drain<void>(),
              ]);
              return p.exitCode;
            }),
        ]);
        expect(codes, <int>[for (int i = 0; i < 16; i++) i]);
      } finally {
        await more.close();
      }
      await filler.exitCode.timeout(const Duration(minutes: 1));
      await steps.end(filler);
      await Future.wait(<Future<void>>[out, err]);
      final int? peak = steps.peakMb();
      expect(peak, isNotNull);
      expect(heavyCapHit(peak!, capMb), isTrue, reason: 'peak $peak MB');
    } finally {
      await steps.close();
    }
    // Filling a 700 MB job and holding it outlasts the default 30 s.
  }, timeout: const Timeout(Duration(minutes: 4)));
}
