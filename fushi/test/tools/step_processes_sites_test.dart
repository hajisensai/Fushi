// The tool/ entry points that start a command and wait for it go through
// tool/test_flow/step_processes.dart (inStepProcesses): what the command left
// behind when it exited ends with it. And on POSIX, a process that left the
// step's group on its own (setsid, as the Gradle daemon does) is not ended
// with the step -- see the step_processes.dart header for the Gradle /
// Kotlin daemon sources.
//
// 背景（2026-12-02，PR #4821 复审）：pre_push_check、flutter_test_failures、
// dist_test、comprehensive_test_executor、host_native_libs 等处原来直接
// Process.start，正常结束后不收它留下的子进程，超时 / 取消只按当时的进程树杀。
// 这里对能直接调用的入口（host_native_libs 两个、comprehensive 的
// runProcessCommand、inStepProcesses 本身）各验一次；其余入口是 main() 脚本，
// 由 step_processes_guard_test.dart 按结构管。
//
// The POSIX cases run on macOS / Linux only, the Windows ones on Windows
// only (per test).
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/comprehensive_test_executor.dart';
import '../../tool/test_flow/comprehensive_test_matrix.dart';
import '../../tool/test_flow/host_native_libs.dart';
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

/// Waits (briefly: ending a job or group is not instant) for [pid] to be
/// gone; fails when it stays.
Future<void> _gone(int pid) => untilReal(
  () => !_alive(pid),
  what: 'process $pid ended',
  timeout: const Duration(seconds: 15),
  interval: const Duration(milliseconds: 200),
);

/// A command that starts a long sleeper, writes its pid to [pidFile] and
/// prints it, then exits at once: the sleeper is what it leaves behind.
List<String> _leaver(String pidFile) => Platform.isWindows
    ? <String>[
        'powershell',
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        // Started after the adoption: a child born inside the job.
        'Start-Sleep -Milliseconds 1500; '
            r"$c = Start-Process ping -ArgumentList '-n','300','127.0.0.1' "
            r'-PassThru -WindowStyle Hidden; '
            "Set-Content -Path '$pidFile' -Value \$c.Id; "
            r'Write-Output $c.Id',
      ]
    : <String>[
        'sh',
        '-c',
        'sleep 300 >/dev/null 2>&1 & echo \$! > "$pidFile"; echo \$!',
      ];

void main() {
  late Directory tmp;
  late String pidFile;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('step_sites_test');
    pidFile = '${tmp.path}/left.pid'.replaceAll(r'\', '/');
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows: a handle still closing; the OS temp cleaner gets it.
    }
  });

  /// The sleeper's pid, killed at the test's end whatever happened.
  int leftPid() {
    final int pid = int.parse(File(pidFile).readAsStringSync().trim());
    addTearDown(() => Process.killPid(pid, ProcessSignal.sigkill));
    return pid;
  }

  group('inStepProcesses', () {
    test('what a command left behind ends when the body returns', () async {
      final List<String> cmd = _leaver(pidFile);
      final int code = await inStepProcesses((StepProcesses steps) async {
        final Process p = await steps.start(cmd.first, cmd.sublist(1));
        final Future<String> out = p.stdout.transform(utf8.decoder).join();
        final int code = await p.exitCode;
        expect(_alive(leftPid()), isTrue, reason: 'the parent went first');
        await steps.end(p);
        await out;
        return code;
      });
      expect(code, 0);
      await _gone(leftPid());
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('and when the body throws', () async {
      final List<String> cmd = _leaver(pidFile);
      await expectLater(
        inStepProcesses((StepProcesses steps) async {
          final Process p = await steps.start(
            cmd.first,
            cmd.sublist(1),
            mode: ProcessStartMode.inheritStdio,
          );
          await p.exitCode;
          throw StateError('body failed');
        }),
        throwsStateError,
      );
      await _gone(leftPid());
    }, timeout: const Timeout(Duration(minutes: 1)));
  });

  group('the entry points', () {
    test('runHostNativeStreamed: output kept, leftover ended', () async {
      final HostNativeStep r = await runHostNativeStreamed(_leaver(pidFile));
      expect(r.exitCode, 0, reason: r.output);
      final int pid = leftPid();
      expect(r.output, contains('$pid'));
      await _gone(pid);
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('runHostNativeStreamed: a command that cannot start is 127', () async {
      final HostNativeStep r = await runHostNativeStreamed(<String>[
        '${tmp.path}/no-such-program',
      ]);
      expect(r.exitCode, 127);
      expect(r.output, startsWith('cannot start'));
    });

    test('runHostNativeCommand: leftover ended', () async {
      final List<String> cmd = _leaver(pidFile);
      // An absolute path starts as is (no cmd.exe in between on Windows,
      // whose own child could be born before the job adopts it).
      final String exe = Platform.isWindows
          ? '${Process.runSync('where', <String>[cmd.first]).stdout}'
                .split('\n')
                .first
                .trim()
          : cmd.first;
      expect(
        await runHostNativeCommand(<String>[
          exe,
          ...cmd.sublist(1),
        ], Platform.environment),
        0,
      );
      await _gone(leftPid());
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('runProcessCommand: output and exit kept, leftover ended', () async {
      final List<String> cmd = _leaver(pidFile);
      final CommandResult r = await runProcessCommand(
        CommandRequest(
          platform: TestPlatformId.values.first,
          scenario: ScenarioId.values.first,
          command: cmd.join(' '),
          invocation: CommandInvocation(
            executable: cmd.first,
            args: cmd.sublist(1),
            displayCommand: cmd.join(' '),
          ),
          workingDirectory: tmp.path,
          outputDir: tmp.path,
          streamOutput: false,
        ),
      );
      expect(r.exitCode, 0, reason: r.stderr);
      final int pid = leftPid();
      expect(r.stdout, contains('$pid'));
      await _gone(pid);
    }, timeout: const Timeout(Duration(minutes: 1)));
  });

  // The Gradle daemon setsid()s itself before it tells its client where it
  // is (step_processes.dart header): a process that left the step's group
  // that way is not ended with the step; one that stayed in it is.
  test(
    'POSIX: a member that setsid() itself (a daemon) outlives the step, one '
    'that stayed in the group does not',
    () async {
      const String script = r'''
use POSIX ();
pipe(my $r, my $w) or die "pipe: $!";
my $d = fork();
die "fork: $!" unless defined $d;
if ($d == 0) {
  close $r;
  POSIX::setsid() or die "setsid: $!";
  print $w "detached\n";
  close $w;
  open STDOUT, '>', '/dev/null';
  open STDERR, '>', '/dev/null';
  sleep 300;
  exit 0;
}
close $w;
my $ok = <$r>;
die "daemon did not detach\n" unless defined $ok && $ok eq "detached\n";
my $c = fork();
die "fork: $!" unless defined $c;
if ($c == 0) {
  open STDOUT, '>', '/dev/null';
  open STDERR, '>', '/dev/null';
  sleep 300;
  exit 0;
}
print "$d $c\n";
exit 0;
''';
      final StepProcesses steps = StepProcesses();
      addTearDown(steps.close);
      final Process p = await steps.start('perl', <String>['-e', script]);
      final List<int> pids = (await p.stdout.transform(utf8.decoder).join())
          .trim()
          .split(' ')
          .map(int.parse)
          .toList();
      final int daemon = pids[0];
      final int member = pids[1];
      addTearDown(() => Process.killPid(daemon, ProcessSignal.sigkill));
      addTearDown(() => Process.killPid(member, ProcessSignal.sigkill));
      expect(await p.exitCode, 0);
      expect(_alive(daemon), isTrue);
      expect(_alive(member), isTrue, reason: 'the parent went first');

      await steps.end(p);
      expect(_alive(member), isFalse, reason: 'left behind in the group');
      expect(_alive(daemon), isTrue, reason: 'left the group by setsid');
    },
    testOn: 'mac-os || linux',
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
