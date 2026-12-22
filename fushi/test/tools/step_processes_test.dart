// tool/test_flow/step_processes.dart: each process a step starts is tied to
// everything it starts in turn (Windows: a Job Object, POSIX: a process
// group), and ending it -- after it exited by itself, after a timeout, on a
// cancel -- ends what it left behind; tool/sched/sched_local_runner.dart runs
// every process of a local batch that way.
//
// 背景（2026-12-02）：self-mac 上约 10 个父进程已退的 flutter_tester（各占
// 0.6–1.2 GB）。本机批次在 macOS / Linux 上用普通 Process.start 起，超时 / 取消
// 只按当时的父子关系收树，正常结束后什么都不收：flutter 工具先退、
// flutter_tester 被 init 收养后就一直留着。
//
// The POSIX cases run on macOS / Linux only, the Windows ones on Windows
// only (per test, not per file).
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

import '../../tool/sched/sched_local_runner.dart';
import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/step_processes.dart';
import '../../tool/test_flow/step_processes_windows.dart'
    show
        debugAfterStepProcessCreated,
        debugFailStepWait,
        debugStepResourcesHeld;
import '../helpers/real_until.dart';
import '../helpers/windows_step_child.dart';

/// Whether [pid] is a live process (a zombie is not).
bool _alive(int pid) {
  if (Platform.isWindows) {
    return windowsStepChildAlive(pid);
  }
  final ProcessResult r = Process.runSync('ps', <String>[
    '-o',
    'stat=',
    '-p',
    '$pid',
  ]);
  final String stat = '${r.stdout}'.trim();
  return r.exitCode == 0 && stat.isNotEmpty && !stat.startsWith('Z');
}

/// The live members of process group [pgid] (POSIX).
List<int> _groupMembers(int pgid) {
  final ProcessResult r = Process.runSync('ps', <String>[
    '-A',
    '-o',
    'pid=,pgid=,stat=',
  ]);
  return <int>[
    for (final String l in const LineSplitter().convert('${r.stdout}'))
      if (l.trim().split(RegExp(r'\s+')) case [
        final String p,
        final String g,
        final String stat,
        ...,
      ])
        if (int.tryParse(g) == pgid && !stat.startsWith('Z')) int.parse(p),
  ];
}

/// The pid [p] prints on a line of its own first.
Future<int> _firstPid(Process p) async => int.parse(
  (await p.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .firstWhere((String l) => int.tryParse(l.trim()) != null)
          .timeout(const Duration(seconds: 60)))
      .trim(),
);

/// Waits (briefly: ending a job or group is not instant) for [pid] to be
/// gone; fails when it stays.
Future<void> _gone(int pid) async {
  await untilReal(
    () => !_alive(pid),
    what: 'process $pid ended',
    timeout: const Duration(seconds: 15),
    interval: const Duration(milliseconds: 200),
  );
}

void main() {
  test('this machine can start step processes', () {
    expect(stepProcessesUnavailable(), isNull);
  });

  group('one process', () {
    test('POSIX: a grandchild its parent left behind is ended once the parent '
        'exited by itself; the whole group is gone', () async {
      final StepProcesses steps = StepProcesses();
      addTearDown(steps.close);
      final Process p = await steps.start('sh', <String>[
        '-c',
        r'sleep 300 >/dev/null 2>&1 & echo $!',
      ]);
      final int orphan = await _firstPid(p);
      addTearDown(() => Process.killPid(orphan, ProcessSignal.sigkill));
      expect(await p.exitCode, 0);
      expect(_alive(orphan), isTrue, reason: 'the parent went first');
      expect(_groupMembers(p.pid), <int>[orphan], reason: 'own group');

      await steps.end(p);
      expect(_alive(orphan), isFalse, reason: 'left behind');
      expect(_groupMembers(p.pid), isEmpty);
    }, testOn: 'mac-os || linux');

    test('POSIX: a running group is ended by SIGTERM, a member that ignores it '
        'by SIGKILL after the grace', () async {
      final StepProcesses steps = StepProcesses();
      addTearDown(steps.close);
      // The member reports its own pid only after its TERM trap is in place:
      // reading `$!` from the parent raced the trap, and a TERM that landed
      // first ended the member at once (no grace to wait out).
      final Process p = await steps.start('sh', <String>[
        '-c',
        r'''sh -c 'trap "" TERM; echo $$; while :; do sleep 1; done' '''
            r'2>/dev/null & sleep 300',
      ]);
      final int stubborn = await _firstPid(p);
      addTearDown(() => Process.killPid(stubborn, ProcessSignal.sigkill));
      expect(_alive(stubborn), isTrue);

      final Stopwatch sw = Stopwatch()..start();
      await steps.end(p);
      expect(await p.exitCode, isNot(0));
      expect(sw.elapsed, greaterThanOrEqualTo(kStepTermGrace));
      expect(_alive(stubborn), isFalse);
      expect(_groupMembers(p.pid), isEmpty);
    }, testOn: 'mac-os || linux');

    test(
      'Windows: a grandchild its parent left behind is ended once the parent '
      'exited by itself (the job of the process)',
      () async {
        final StepProcesses steps = StepProcesses();
        addTearDown(steps.close);
        final Process p = await steps.start('powershell', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          startWindowsSleeper + r'Write-Output $child.Id',
        ]);
        final int orphan = await _firstPid(p);
        addTearDown(() => Process.killPid(orphan));
        expect(await p.exitCode, 0);
        expect(_alive(orphan), isTrue, reason: 'the parent went first');

        await steps.end(p);
        await _gone(orphan);
        expect(_alive(orphan), isFalse, reason: 'left behind');
        expect(steps.peakMb(), greaterThan(0));
      },
      testOn: 'windows',
    );
  });

  // The race the Windows start closes (2026-12-02): a process started and
  // only then put in its job runs in between, and what it starts there --
  // cmd.exe starting the real command at once -- is born outside the job;
  // after the process exits normally nothing ends it. The step's process is
  // now created inside its job (step_processes_windows.dart), so no timing
  // lets a child out: the tests hold this thread right after the process
  // was created, the window a start-then-assign has, and still find every
  // child in the job.
  group('Windows: nothing a step starts is born outside its job', () {
    late StepProcesses steps;
    late Directory tmp;
    setUp(() {
      steps = StepProcesses();
      tmp = Directory.systemTemp.createTempSync('step_children_');
    });
    tearDown(() async {
      debugAfterStepProcessCreated = null;
      await steps.close();
      await tmp.delete(recursive: true);
    });

    /// Kills [pids] at the end of the test should one survive (only this
    /// test's own processes, by pid).
    void reap(List<int> pids) => addTearDown(() {
      for (final int c in pids) {
        Process.killPid(c);
      }
    });

    for (final bool held in <bool>[true, false]) {
      test(
        'cmd.exe starts a child at once and exits; ending the step ends '
        'the child${held ? ' (this thread held after creation)' : ''}',
        () async {
          if (held) {
            // Long enough for cmd.exe to have started its child.
            debugAfterStepProcessCreated = (int _) =>
                sleep(const Duration(seconds: 2));
          }
          final File marker = File('${tmp.path}/child.pid');
          final Process p = await steps.start(
            'cmd',
            <String>[
              '/d',
              '/c',
              'start',
              '/b',
              ...reportingWindowsChild('STEP_CHILD'),
            ],
            environment: <String, String>{'STEP_CHILD': marker.path},
          );
          expect(await p.exitCode, 0);
          final int child = await reportedWindowsPid(marker);
          reap(<int>[child]);
          expect(
            _alive(child),
            isTrue,
            reason: 'cmd.exe left its child running',
          );

          await steps.end(p);
          await _gone(child);
        },
        timeout: const Timeout(Duration(minutes: 1)),
      );
    }

    test('closing the step while cmd.exe runs ends it and all it started '
        '(this thread held after creation)', () async {
      debugAfterStepProcessCreated = (int _) =>
          sleep(const Duration(seconds: 2));
      final File first = File('${tmp.path}/first.pid');
      final File second = File('${tmp.path}/second.pid');
      final Process p = await steps.start(
        'cmd',
        <String>[
          '/d',
          '/c',
          'start',
          '/b',
          ...reportingWindowsChild('STEP_FIRST'),
          '&',
          ...reportingWindowsChild('STEP_SECOND'),
        ],
        environment: <String, String>{
          'STEP_FIRST': first.path,
          'STEP_SECOND': second.path,
        },
      );
      final List<int> children = await Future.wait(<Future<int>>[
        reportedWindowsPid(first),
        reportedWindowsPid(second),
      ]);
      reap(<int>[p.pid, ...children]);
      expect(children.toSet(), hasLength(2));
      expect(children.every(_alive), isTrue, reason: 'both children running');

      await steps.close();
      expect(await p.exitCode.timeout(const Duration(seconds: 15)), isNot(0));
      for (final int c in children) {
        await _gone(c);
      }
    }, timeout: const Timeout(Duration(minutes: 1)));
  }, testOn: 'windows');

  // The Windows start is Dart's Process.start in all a caller sees: stdin to
  // its end, stdout / stderr, the exit code (signed), the command line Dart
  // would build, the environment, inherited stdio, a start that fails.
  group('Windows: a step process behaves as Process.start', () {
    late StepProcesses steps;
    setUp(() => steps = StepProcesses());
    tearDown(() => steps.close());

    Future<({int code, String out, String err})> run(
      Process p, [
      String? input,
    ]) async {
      final Future<String> out = p.stdout
          .transform(systemEncoding.decoder)
          .join();
      final Future<String> err = p.stderr
          .transform(systemEncoding.decoder)
          .join();
      if (input != null) p.stdin.write(input);
      await p.stdin.close();
      return (code: await p.exitCode, out: await out, err: await err);
    }

    test('stdin to its end, stdout', () async {
      final ({int code, String out, String err}) r = await run(
        await steps.start('findstr', const <String>['^']),
        'b\na\n',
      );
      expect(r.code, 0);
      expect(const LineSplitter().convert(r.out), <String>['b', 'a']);
    });

    test('a large input and output go through whole', () async {
      final String big = List<String>.generate(
        20000,
        (int i) => 'line ${i.toString().padLeft(6, '0')}',
      ).join('\n');
      final ({int code, String out, String err}) r = await run(
        await steps.start('findstr', const <String>['^']),
        '$big\n',
      );
      expect(r.code, 0);
      expect(const LineSplitter().convert(r.out), hasLength(20000));
    });

    test('stderr and the exit code', () async {
      final ({int code, String out, String err}) r = await run(
        await steps.start('cmd', <String>[
          '/c',
          'echo',
          'oops',
          '1>&2',
          '&',
          'exit',
          '/b',
          '3',
        ]),
      );
      expect(r.code, 3);
      expect(r.err.trim(), 'oops');
      final ({int code, String out, String err}) crash = await run(
        await steps.start('cmd', <String>['/c', 'exit', '-1073741819']),
      );
      expect(crash.code, -1073741819, reason: 'signed, as Dart reports it');
    });

    test('the command line is the one Process.start builds', () async {
      const List<String> args = <String>[
        '/c',
        'echo',
        'a b',
        'c"d',
        r'e\',
        r'f g\',
        r'h\"i',
        '',
      ];
      final ProcessResult dart = await Process.run('cmd', args);
      final ({int code, String out, String err}) ours = await run(
        await steps.start('cmd', args),
      );
      expect(ours.out, '${dart.stdout}');
      final ProcessResult dartShell = await Process.run('echo', const <String>[
        'x y',
        'z',
      ], runInShell: true);
      final ({int code, String out, String err}) oursShell = await run(
        await steps.start('echo', const <String>[
          'x y',
          'z',
        ], shellOnWindows: true),
      );
      expect(oursShell.out, '${dartShell.stdout}');
    });

    test('the environment: added to the parent\'s, or alone', () async {
      final ({int code, String out, String err}) added = await run(
        await steps.start(
          'cmd',
          const <String>['/c', 'echo', '%FUSHI_STEP_T%', '%SystemRoot%'],
          environment: const <String, String>{'FUSHI_STEP_T': 'v1'},
        ),
      );
      expect(added.out.trim(), 'v1 ${Platform.environment['SystemRoot']}');
      final ({int code, String out, String err}) alone = await run(
        await steps.start(
          // Backslashes: cmd.exe refuses its own path with slashes.
          '${Platform.environment['SystemRoot']}\\System32\\cmd.exe',
          const <String>['/c', 'set'],
          environment: <String, String>{
            'FUSHI_STEP_T': 'v2',
            'SystemRoot': Platform.environment['SystemRoot']!,
          },
          includeParentEnvironment: false,
        ),
      );
      expect(alone.out, contains('FUSHI_STEP_T=v2'));
      expect(alone.out, isNot(contains('PATH=')));
    });

    test('inherited stdio: no streams of its own, the exit code', () async {
      final Process p = await steps.start('cmd', const <String>[
        '/c',
        'exit',
        '5',
      ], mode: ProcessStartMode.inheritStdio);
      expect(() => p.stdout, throwsStateError);
      expect(await p.exitCode, 5);
    });

    // BUG-6374: Windows cancels what a thread left pending when it exits; the
    // threads an isolate runs on come and go. A child silent for minutes lost
    // the read waiting for it, its stream looked finished, and its next write
    // failed: tool/native_libs.ps1 exited 1 after every long Rust link. Its
    // own VM, whose idle threads end at once, with other isolates taking the
    // main one's threads over: the read the child's silence leaves pending
    // outlives the thread that made it.
    test('a silent child keeps its pipes while the threads of the VM come and '
        'go', () async {
      final Directory tmp = Directory.systemTemp.createTempSync('step_quiet');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final Uri tool = Directory.current.uri.resolve(
        'tool/test_flow/step_processes.dart',
      );
      final File script = File('${tmp.path}/quiet.dart')
        ..writeAsStringSync('''
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import '$tool';

Future<void> main() => inStepProcesses((StepProcesses steps) async {
  final Process p = await steps.start('powershell.exe', const <String>[
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    'Write-Host one; Start-Sleep 3; Write-Host two; '
        '[Console]::Error.WriteLine("three"); exit 7',
  ]);
  final Future<String> out = p.stdout.transform(utf8.decoder).join();
  final Future<String> err = p.stderr.transform(utf8.decoder).join();
  await p.stdin.close();
  bool done = false;
  p.exitCode.then((int _) => done = true);
  while (!done) {
    await Future.wait(<Future<void>>[
      for (int i = 0; i < 4; i++)
        Isolate.run(() => sleep(const Duration(milliseconds: 20))),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  print(jsonEncode(<Object>[
    await p.exitCode,
    (await out).split(RegExp(r'\\s+')),
    (await err).trim(),
  ]));
});
''');
      final String? sdk = Platform.environment['FLUTTER_ROOT'];
      expect(sdk, isNotNull, reason: 'flutter test sets FLUTTER_ROOT');
      final ProcessResult
      r = await Process.run('$sdk/bin/cache/dart-sdk/bin/dart.exe', <String>[
        '--worker-timeout-millis=1',
        '--packages=${Directory.current.parent.path}/.dart_tool/package_config.json',
        script.path,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(jsonDecode('${r.stdout}'.trim()), <Object>[
        7,
        <String>['one', 'two', ''],
        'three',
      ]);
    });

    // Review of #4821: a wait Windows refuses (the process's exit, a pipe's
    // operations) left handles and memory behind, and the process running.
    test('the exit cannot be watched: the start fails and gives back every '
        'handle, and the process does not run', () async {
      addTearDown(() {
        debugFailStepWait = null;
        debugAfterStepProcessCreated = null;
      });
      final int before = debugStepResourcesHeld;
      int? started;
      debugAfterStepProcessCreated = (int pid) => started = pid;
      debugFailStepWait = () => true;
      await expectLater(
        steps.start('powershell.exe', windowsSleeperArgs),
        throwsA(isA<ProcessException>()),
      );
      expect(started, isNotNull, reason: 'it was created');
      addTearDown(() => Process.killPid(started!));
      expect(debugStepResourcesHeld, before);
      await _gone(started!);
    });

    test('a pipe cannot be watched: its stream fails, and once the process '
        'is gone every handle is given back', () async {
      addTearDown(() => debugFailStepWait = null);
      final int before = debugStepResourcesHeld;
      int asked = 0;
      // The process's exit is watched; each pipe's first operation is not.
      debugFailStepWait = () => ++asked > 1;
      final Process p = await steps.start('cmd', const <String>[
        '/c',
        'echo',
        'hi',
      ]);
      final List<Object> errors = <Object>[];
      Future<void> drain(Stream<List<int>> s) =>
          s.drain<void>().catchError((Object e) => errors.add(e));
      await Future.wait(<Future<void>>[drain(p.stdout), drain(p.stderr)]);
      await p.stdin.close();
      expect(errors, hasLength(2));
      expect(errors, everyElement(isA<FileSystemException>()));
      await p.exitCode;
      await steps.end(p);
      expect(debugStepResourcesHeld, before);
    });

    test('a program that does not exist does not start', () async {
      await expectLater(
        steps.start('fushi-no-such-program-4821', const <String>[]),
        throwsA(
          isA<ProcessException>().having(
            (ProcessException e) => e.errorCode,
            'errorCode',
            2,
          ),
        ),
      );
      expect(
        () => steps.start(
          'cmd',
          const <String>[],
          mode: ProcessStartMode.detached,
        ),
        throwsArgumentError,
      );
    });
  }, testOn: 'windows');

  group('a local scheduler batch (real dart test)', () {
    final String root = Directory.current.parent.absolute.path.replaceAll(
      r'\',
      '/',
    );
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('step_proc_test'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows: a handle still closing; the OS temp cleaner gets it.
      }
    });

    /// A suite that starts a process meant to outlive it (POSIX: a
    /// background job of a shell that exits, in the batch's group; Windows:
    /// a detached local sleeper, in the batch's job), writes its pid, and with
    /// [hang] then waits.
    File suite({required bool hang}) {
      final String pidFile = '${tmp.path}/orphan.pid'.replaceAll(r'\', '/');
      return File('${tmp.path}/leaves_test.dart')..writeAsStringSync('''
import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
void main() {
  test('leaves a process behind', () async {
    final int pid;
    if (Platform.isWindows) {
      pid = (await Process.start('powershell.exe', <String>${jsonEncode(windowsSleeperArgs)},
          mode: ProcessStartMode.detached)).pid;
    } else {
      final Process sh = await Process.start('sh',
          <String>['-c', r'sleep 300 >/dev/null 2>&1 & echo \$!']);
      pid = int.parse((await sh.stdout.transform(utf8.decoder).join()).trim());
      await sh.exitCode;
    }
    File('$pidFile').writeAsStringSync('\$pid');
    ${hang ? 'await Future<void>.delayed(const Duration(minutes: 5));' : ''}
  }, timeout: Timeout.none);
}
''');
    }

    Future<({SchedLocalRun run, int orphan})> runBatch({
      required bool hang,
      Duration timeout = const Duration(minutes: 3),
      bool cancel = false,
      bool expire = false,
    }) async {
      final File s = suite(hang: hang);
      final File pidFile = File('${tmp.path}/orphan.pid');
      final SchedLocalRunner runner = SchedLocalRunner(
        repoRoot: root,
        work: const SchedTestWork(package: 'packages/fushi_core'),
        nativeLibs: false,
      );
      expect(await runner.prepare((_) {}), isNull);
      final IOSink err = File('${tmp.path}/err.log').openWrite();
      SchedLocalBatch start() => runner.start(
        SchedLocalBatchRequest(
          task: 't1',
          files: <String>[s.path],
          environment: const <String, String>{},
          timeout: timeout,
          stderrLog: err,
        ),
      );
      // Keep process creation, streams, polling and cleanup on real time.
      // Only the scheduler's budget timer runs on a virtual clock. The
      // runner deducts launch time, so its requested delay must fall between
      // the remaining outer budget and the full budget.
      final FakeAsync clock = FakeAsync();
      final Zone timerZone = clock.run((FakeAsync _) => Zone.current);
      final Stopwatch elapsed = Stopwatch()..start();
      final List<Duration> deadlines = <Duration>[];
      Timer schedule(
        Zone self,
        ZoneDelegate parent,
        Zone zone,
        Duration duration,
        void Function() callback,
      ) {
        if (duration > timeout || duration < timeout - elapsed.elapsed) {
          return parent.createTimer(zone, duration, callback);
        }
        deadlines.add(duration);
        return timerZone.createTimer(
          duration,
          zone.bindCallbackGuarded(callback),
        );
      }

      final SchedLocalBatch batch = expire
          ? runZoned(
              start,
              zoneSpecification: ZoneSpecification(createTimer: schedule),
            )
          : start();
      final SchedLocalRun run;
      try {
        if (cancel || expire) {
          await untilReal(
            () => pidFile.existsSync() && pidFile.readAsStringSync().isNotEmpty,
            what: 'the orphan was started',
            timeout: const Duration(minutes: 2),
          );
          if (expire) {
            final int child = int.parse(pidFile.readAsStringSync());
            expect(deadlines, hasLength(1));
            const Duration tick = Duration(microseconds: 1);
            clock.elapse(deadlines.single - tick);
            expect(clock.nonPeriodicTimerCount, 1);
            expect(_alive(child), isTrue, reason: 'no early termination');
            clock.elapse(tick);
            expect(clock.nonPeriodicTimerCount, 0);
          } else {
            await batch.cancel();
          }
        }
        run = await batch.done.timeout(const Duration(minutes: 4));
      } catch (_) {
        await batch.cancel();
        rethrow;
      } finally {
        await err.close();
      }
      expect(
        pidFile.existsSync(),
        isTrue,
        reason: 'the suite never started its orphan: ${run.lines.join('\n')}',
      );
      final int orphan = int.parse(pidFile.readAsStringSync());
      addTearDown(() => Process.killPid(orphan, ProcessSignal.sigkill));
      return (run: run, orphan: orphan);
    }

    test('ended normally: what the batch left behind is gone', () async {
      final ({SchedLocalRun run, int orphan}) r = await runBatch(hang: false);
      expect(r.run.infraError, isNull);
      expect(r.run.exitCode, 0, reason: r.run.lines.join('\n'));
      await _gone(r.orphan);
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('timed out: what the batch left behind is gone', () async {
      final ({SchedLocalRun run, int orphan}) r = await runBatch(
        hang: true,
        timeout: const Duration(seconds: 90),
        expire: true,
      );
      expect(r.run.infraError, contains('timed out'));
      expect(r.run.cancelled, isFalse);
      await _gone(r.orphan);
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('cancelled: what the batch left behind is gone', () async {
      final ({SchedLocalRun run, int orphan}) r = await runBatch(
        hang: true,
        cancel: true,
      );
      expect(r.run.cancelled, isTrue);
      await _gone(r.orphan);
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}
