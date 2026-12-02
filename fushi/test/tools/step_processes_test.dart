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

import 'package:test/test.dart';

import '../../tool/sched/sched_local_runner.dart';
import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/step_processes.dart';
import '../helpers/real_until.dart';

/// Whether [pid] is a live process (a zombie is not).
bool _alive(int pid) {
  if (Platform.isWindows) {
    final ProcessResult r = Process.runSync('tasklist', <String>[
      '/FI',
      'PID eq $pid',
      '/NH',
      '/FO',
      'CSV',
    ]);
    return '${r.stdout}'.contains('"$pid"');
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
      final Process p = await steps.start('sh', <String>[
        '-c',
        r'''sh -c "trap '' TERM; while :; do sleep 1; done" '''
            r'>/dev/null 2>&1 & echo $!; sleep 300',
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
          // Started after the adoption: a child born inside the job.
          r'Start-Sleep -Milliseconds 1500; '
              r"$c = Start-Process ping -ArgumentList '-n','300','127.0.0.1' "
              r'-PassThru -WindowStyle Hidden; Write-Output $c.Id',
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
    /// a detached ping, in the batch's job), writes its pid, and with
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
      pid = (await Process.start('ping', <String>['-n', '300', '127.0.0.1'],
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
      final SchedLocalBatch batch = runner.start(
        SchedLocalBatchRequest(
          task: 't1',
          files: <String>[s.path],
          environment: const <String, String>{},
          timeout: timeout,
          stderrLog: err,
        ),
      );
      if (cancel) {
        await untilReal(
          () => pidFile.existsSync() && pidFile.readAsStringSync().isNotEmpty,
          what: 'the orphan was started',
          timeout: const Duration(minutes: 2),
        );
        await batch.cancel();
      }
      final SchedLocalRun run = await batch.done.timeout(
        const Duration(minutes: 4),
      );
      await err.close();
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
      );
      expect(r.run.infraError, contains('timed out'));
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
