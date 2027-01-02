// 步骤自己的 Job Object（tool/test_flow/heavy_job.dart 的 HeavyStepJob）：
// 进了它的进程连同之后起的子进程，在步骤结束时一起被收掉。
//
// 背景（2026-11-28/29）：pre_push_check 的全量 flutter analyze 跑在测试的 12 GB
// 上限下、撞上限以 0xC0000409 退出，留下的分析服务器没人收，后面两个 analyze
// 与它挤在同一个 job 里。
@TestOn('windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_job.dart';
import '../../tool/test_flow/step_processes.dart';
import '../../tool/test_flow/step_processes_windows.dart';
import '../helpers/real_until.dart';
import '../helpers/windows_step_child.dart';

bool _alive(int pid) {
  return windowsStepChildAlive(pid);
}

void main() {
  final String? skip = heavyLeaseSkipReason(Platform.environment);
  final bool jobsOff = skip == 'CI' || skip == 'FUSHI_HEAVY=off';

  test('没有租约的环境（CI / FUSHI_HEAVY=off）不开步骤 job', () {
    final HeavyStepJob? job = HeavyStepJob.open(1024);
    addTearDown(() => job?.close());
    expect(job == null, jobsOff);
  });

  test('步骤结束：进了 job 的进程和它之后起的子进程都被结束', () async {
    final HeavyStepJob job = HeavyStepJob.open(
      heavyNeedFor(HeavyKind.analyze).capMb,
    )!;
    addTearDown(job.close);
    expect(job.capMb, heavyNeedFor(HeavyKind.analyze).capMb);

    // 父进程在 job 里创建（step_processes_windows.dart），它起的子进程
    // （flutter.bat 起 dart、dart 起分析服务器同理）生来就在 job 里。
    final Process parent = startProcessInJob(job.handle, 'powershell', <String>[
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      startWindowsSleeper + r'Write-Output $child.Id; Start-Sleep -Seconds 300',
    ]);
    addTearDown(() => parent.kill());

    final String line = await parent.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((String l) => int.tryParse(l.trim()) != null)
        .timeout(const Duration(seconds: 60));
    final int child = int.parse(line.trim());
    addTearDown(() => Process.killPid(child));
    expect(_alive(child), isTrue);
    expect(job.peakMb(), greaterThan(0));

    job.close();
    expect(
      await parent.exitCode.timeout(const Duration(seconds: 30)),
      isNot(0),
    );
    await untilReal(() => !(_alive(child)), what: '!(_alive(child))');
    expect(_alive(child), isFalse, reason: '步骤留下的子进程没被收掉');

    // 关了之后不再起进程，再关一次也没事。
    expect(job.handle, 0);
    expect(
      () => startProcessInJob(job.handle, 'cmd', const <String>['/c', 'exit']),
      throwsStateError,
    );
    expect(job.peakMb(), isNull);
    job.close();
  }, skip: jobsOff ? 'no job objects in this environment' : null);

  test('the job says how much CPU time its tree used', () async {
    final HeavyJob? job = joinHeavyJob();
    if (job == null) return; // 32-bit, CI or FUSHI_HEAVY=off
    final Duration? before = job.cpuTime();
    expect(before, isNotNull);
    // Until it says so, not for so long: on a busy machine 300 ms went by
    // without this process getting one tick of the clock Windows counts by.
    await untilReal(() {
      final Stopwatch sw = Stopwatch()..start();
      while (sw.elapsedMilliseconds < 50) {}
      return job.cpuTime()! > before!;
    }, what: 'CPU time of the job to grow');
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
