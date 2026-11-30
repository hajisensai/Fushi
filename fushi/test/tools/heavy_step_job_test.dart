// 步骤自己的 Job Object（tool/test_flow/heavy_lease.dart 的 HeavyStepJob）：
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

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_budget.dart';
import '../../tool/test_flow/heavy_lease.dart';

bool _alive(int pid) {
  final ProcessResult r = Process.runSync('tasklist', <String>[
    '/FI',
    'PID eq $pid',
    '/NH',
    '/FO',
    'CSV',
  ]);
  return '${r.stdout}'.contains('"$pid"');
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

    // 父进程先睡一会儿再起子进程：子进程是进了 job 之后才出生的（flutter.bat
    // 起 dart、dart 起分析服务器同理）。
    final Process parent = await Process.start('powershell', <String>[
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      r'Start-Sleep -Milliseconds 1500; '
          r"$p = Start-Process ping -ArgumentList '-n','300','127.0.0.1' "
          r'-PassThru -WindowStyle Hidden; '
          r'Write-Output $p.Id; Start-Sleep -Seconds 300',
    ]);
    addTearDown(() => parent.kill());
    expect(job.adopt(parent.pid), isTrue);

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
    for (int i = 0; i < 50 && _alive(child); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(_alive(child), isFalse, reason: '步骤留下的子进程没被收掉');

    // 关了之后不再接进程，再关一次也没事。
    expect(job.adopt(pid), isFalse);
    expect(job.peakMb(), isNull);
    job.close();
  }, skip: jobsOff ? 'no job objects in this environment' : null);

  test('已经结束的进程接不进来', () async {
    final HeavyStepJob job = HeavyStepJob.open(1024)!;
    addTearDown(job.close);
    final Process p = await Process.start('cmd', <String>['/c', 'exit', '0']);
    await p.exitCode;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(job.adopt(p.pid), isFalse);
  }, skip: jobsOff ? 'no job objects in this environment' : null);
}
