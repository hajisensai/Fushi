// What tool/dist_test/worker_proc.sh does on a Windows worker only: the Job
// Object that ends a work's leftovers, no process group memory under Git
// Bash, one spelling per proxy variable. Everything the scripts do alike on
// every worker is in dist_worker_watch_test.dart and
// dist_worker_loopback_proxy_test.dart, which run on any machine.
@TestOn('windows')
library;

import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_worker_config.dart';
import '../../tool/test_flow/git_bash.dart' show resolveBash;
import '../helpers/dist_worker_checkout.dart';
import '../helpers/dist_worker_scripts.dart';

const String _runA = '20261129-120000-aaaa';

void main() {
  late DistWorkerCheckout fixture;
  late String bash;
  late String checkout;
  late String state;
  late String tool;

  setUp(() {
    fixture = DistWorkerCheckout.create(<String>[
      'worker_kill.sh',
      'worker_proc.sh',
    ]);
    bash = fixture.bash;
    checkout = fixture.checkout;
    state = fixture.state;
    tool = fixture.tool;
  });

  tearDown(() {
    // Whatever a failed test left running.
    Process.runSync(bash, <String>[
      '$tool/worker_kill.sh',
    ], environment: workerScriptEnv());
    try {
      fixture.home.deleteSync(recursive: true);
    } on FileSystemException {
      // A process that is still going holds a file: the next run's temp
      // cleanup takes it.
    }
  });

  bool alive(String pid) =>
      Process.runSync(bash, <String>[
        '-c',
        'kill -0 $pid',
      ], environment: workerScriptEnv()).exitCode ==
      0;

  String read(String name) => File('$state/$name').readAsStringSync().trim();

  Future<void> until(bool Function() done, {int seconds = 30}) async {
    final Stopwatch sw = Stopwatch()..start();
    while (!done()) {
      if (sw.elapsed.inSeconds >= seconds) fail('not within $seconds s');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// A Windows process [pid] (a Windows pid, not an msys one) is running.
  bool windowsAlive(String pid) =>
      '${Process.runSync('tasklist', <String>['/FI', 'PID eq $pid', '/NH']).stdout}'
          .contains(RegExp('\\b$pid\\b'));

  test('Windows: a program the work started is ended with the work even when '
      'its parent is long gone (its job; 2026-12-10: three flutter_testers '
      'sat on wight-win for six hours after their flutter tool, one holding '
      'build/native_assets/windows/sqlite3.dll, and every later build there '
      'failed)', () async {
    // powershell starts ping and exits: ping hangs off no tree, msys or
    // Windows -- a flutter_tester whose flutter tool is gone.
    File('$checkout/orphan.sh').writeAsStringSync(r'''
powershell.exe -NoProfile -Command '(Start-Process ping.exe -ArgumentList "-n 300 127.0.0.1" -WindowStyle Hidden -PassThru).Id' > "$1/orphan"
''');
    File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
state=\$1
wp_spawn env bash "$checkout/orphan.sh" "\$state" < /dev/null
pid=\$wp_child
wp_wait "\$pid"
echo "rc=\$?"
wp_reap "\$pid"
''');
    final ProcessResult r = await Process.run(bash, <String>[
      '$checkout/runner.sh',
      state,
    ], environment: workerScriptEnv());
    expect('${r.stdout}', contains('rc=0'), reason: '${r.stderr}');
    final String orphan = read('orphan');
    expect(orphan, matches(RegExp(r'^\d+$')), reason: '${r.stderr}');
    try {
      expect(
        '${r.stderr}',
        // ping, and the console host Start-Process gave it.
        matches(RegExp(r'ending what the work left running \(\d+ Windows')),
      );
      // wp_reap returns once its job is ended: no wait here.
      expect(windowsAlive(orphan), isFalse);
    } finally {
      Process.runSync('taskkill', <String>['/F', '/PID', orphan]);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('Windows: the job lasts as long as the work, not as its first Windows '
      'process (an msys program that execs another, as `env` does, leaves '
      'its own at once)', () async {
    File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
state=\$1
wp_spawn env bash -c 'ping -n 3 127.0.0.1 > /dev/null; echo done > "\$0/done"' "\$state" < /dev/null
pid=\$wp_child
wp_wait "\$pid"
echo "rc=\$?"
wp_reap "\$pid"
''');
    final ProcessResult r = await Process.run(bash, <String>[
      '$checkout/runner.sh',
      state,
    ], environment: workerScriptEnv());
    expect('${r.stdout}', contains('rc=0'), reason: '${r.stderr}');
    expect(read('done'), 'done');
    expect('${r.stderr}', isNot(contains('no Windows job')));
    expect('${r.stderr}', isNot(contains('left running')));
  }, timeout: const Timeout(Duration(minutes: 2)));

  Future<String> sampled(String work) async {
    File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
state=\$1
wp_work_begin "\$state" run
wp_spawn $work < /dev/null
pid=\$wp_child
wp_wait "\$pid"
wp_reap "\$pid"
wp_work_end "\$state"
''');
    final ProcessResult r = await Process.run(
      bash,
      <String>['$checkout/runner.sh', state],
      // Past the first two seconds' 0.2 s looks, none for 30 s.
      environment: workerScriptEnv(<String, String>{
        'DIST_ALIVE_EVERY': '60',
        'DIST_MEM_EVERY': '30',
      }),
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return '${r.stderr}';
  }

  test('where the process memory cannot be read (Git Bash) the work says so '
      'instead of a peak', () async {
    Directory('$state/lock').createSync(recursive: true);
    File('$state/lock/owner').writeAsStringSync('$_runA\n');
    final String err = await sampled('sleep 1');
    expect(
      err,
      contains('$kDistPeakNoneMarker process memory unreadable here'),
      reason: err,
    );
    expect(err, isNot(contains(kDistPeakMarker)), reason: err);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a work child that is gone: its job has ended the group already '
      ' (the script was killed outright, the tool exited, a tester '
      'stayed)', () async {
    File('$checkout/runner.sh').writeAsStringSync('''
export DIST_TENURE=$_runA
. "$tool/worker_proc.sh"
state=\$1
wp_spawn bash -c 'sleep 300 > /dev/null 2>&1 & echo \$! > "\$0/grandchild"; exit 0' "\$state" < /dev/null
pid=\$wp_child
wp_holder "\$state" run "\$pid"
wait "\$pid"
''');
    // The runner ends without wp_reap / wp_work_end, as if it had been
    // killed: its holder record names a child that is gone.
    final ProcessResult r = await Process.run(bash, <String>[
      '$checkout/runner.sh',
      state,
    ], environment: workerScriptEnv());
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final String grandchild = read('grandchild');
    // The work's job (wp_spawn) ends with its script: nothing stays for
    // worker_kill.sh, which still clears the record.
    await until(() => !alive(grandchild), seconds: 20);
    expect(File('$state/holder').existsSync(), isTrue);
    final ProcessResult k = Process.runSync(bash, <String>[
      '$tool/worker_kill.sh',
    ], environment: workerScriptEnv());
    expect(k.exitCode, 0, reason: '${k.stderr}');
    await until(() => !alive(grandchild), seconds: 20);
    expect(File('$state/holder').existsSync(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('Windows：每个代理变量只留一个名字，.NET 能读环境（MSBuild 起 CL.exe 的同一调用）', () {
    // PowerShell 5.1 跑在 .NET Framework 上，和 BuildTools 的 MSBuild 同一套
    // ProcessStartInfo；属性 getter 的异常会被 PowerShell 吞成 $null，所以显式
    // 调 get_EnvironmentVariables()。
    const String probe =
        r"powershell.exe -NoProfile -Command '(New-Object Diagnostics.ProcessStartInfo cmd).get_EnvironmentVariables().Count' 2>&1; "
        r"echo; env | grep -i -E '^(no|http|https)_proxy=' | sort";
    ProcessResult run({required bool viaWorkerProc}) => Process.runSync(
      resolveBash(),
      <String>[
        '-c',
        // bash 区分大小写，在这里两种拼写都设上，就是 wight-win 当时的环境。
        'export no_proxy=lower.example NO_PROXY=upper.example '
            'http_proxy=http://lower:1 HTTP_PROXY=http://upper:2; '
            '${viaWorkerProc ? '. "\$1" && ' : ''}$probe',
        '-',
        File(
          'tool/dist_test/worker_proc.sh',
        ).absolute.path.replaceAll(r'\', '/'),
      ],
      environment: <String, String>{
        for (final MapEntry<String, String> e in Platform.environment.entries)
          if (!e.key.toLowerCase().endsWith('_proxy')) e.key: e.value,
      },
      includeParentEnvironment: false,
    );

    final ProcessResult before = run(viaWorkerProc: false);
    expect(
      '${before.stdout}',
      contains('ArgumentException'),
      reason: '对照：两种拼写并存时 .NET 起不了进程\n${before.stdout}${before.stderr}',
    );

    final ProcessResult after = run(viaWorkerProc: true);
    expect(after.exitCode, 0, reason: '${after.stdout}${after.stderr}');
    final String out = '${after.stdout}';
    expect(out, isNot(contains('Exception')), reason: out);
    expect(
      RegExp(r'^\d+$', multiLine: true).hasMatch(out),
      isTrue,
      reason: out,
    );
    final List<String> vars = out
        .split('\n')
        .where((String l) => l.contains('_PROXY=') || l.contains('_proxy='))
        .toList();
    expect(vars, <String>[
      'HTTP_PROXY=http://lower:1',
      'NO_PROXY=lower.example,upper.example,localhost,127.0.0.1,::1,[::1]',
    ]);
  });
}
