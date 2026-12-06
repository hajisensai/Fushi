// tests-for-changes: tool/hidden_task_action.ps1 fushi/tool/sched/sched_launch.dart fushi/tool/test_flow/step_processes_windows.dart
// No process the tools start pops a console window (Windows): real
// processes and real (temporary) scheduled tasks. The static guards over
// the whole repository are no_console_window_guard_test.dart.
//
// 背景（2026-12-04）：heavy.dart 跑本地测试 / analyze 时屏幕上冒出 Windows
// Terminal 窗口（标题 D:\flutter_sdk\...\dartvm.exe），抢焦点。实测：每个在跑的
// 调度守护进程都挂着一个可见的 WT 窗口——守护进程经 WMI Win32_Process.Create 起
// （sched_launch.dart schedSpawnViaWmi），没带 ProcessStartupInformation，
// dartvm.exe 拿到一个带可见窗口的新控制台；默认终端是 WT 时就是一个抢焦点的 WT
// 窗口，每起一个守护进程（新代数、各 worktree 的私有守护进程）弹一次。
// 同一类的其他入口：
// * 没有控制台的进程（DETACHED 起的守护进程、GUI）用 inheritStdio 起控制台程序时，
//   Windows 给子进程一个带可见窗口的新控制台；tool/ 下起进程都经 StepProcesses
//   （step_processes_guard_test.dart），所以在它的 Windows 半边
//   （stepCreationFlags）统一判：本进程没有控制台就加 CREATE_NO_WINDOW，有控制台
//   （交互 shell、agent 的无窗口控制台）照旧共享输出；
// * 交互登录的计划任务直接 -Execute 控制台程序（cmd / powershell / node ...）：
//   每次触发一个 WT 窗口，`-WindowStyle Hidden` 是起来之后才藏、WT 接管的窗口
//   不受它管。计划任务统一经 tool/hidden_task_action.ps1 的 Register-HiddenConsoleTask 注册（wscript JScript Run(...,0,true) 外层：从创建起隐藏、退出码原样带回）。
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_launch.dart';
import '../../tool/test_flow/step_processes_windows.dart'
    show stepCreationFlags;

const int _kCreateNoWindow = 0x08000000;

/// Runs test/helpers/console_window_probe.dart with [args]; its JSON line.
Future<Map<String, Object?>> _probe(List<String> args) async {
  final ProcessResult r = await Process.run(schedDartExecutable(), <String>[
    'test/helpers/console_window_probe.dart',
    ...args,
  ]);
  expect(r.exitCode, 0, reason: 'probe ${args.join(' ')}: ${r.stderr}');
  final String line = '${r.stdout}'.trim().split('\n').last;
  return jsonDecode(line) as Map<String, Object?>;
}

/// Runs [script] in powershell with tool/hidden_task_action.ps1's path in
/// FUSHI_TASK_HELPER (and [environment]).
Future<ProcessResult> _helperScript(
  String script, [
  Map<String, String> environment = const <String, String>{},
]) => Process.run(
  'powershell.exe',
  <String>[
    '-NoProfile',
    '-NonInteractive',
    '-ExecutionPolicy',
    'Bypass',
    '-Command',
    script,
  ],
  environment: <String, String>{
    'FUSHI_TASK_HELPER': File(
      '../$_kTaskHome',
    ).absolute.path.replaceAll('/', r'\'),
    ...environment,
  },
  // The quoting scenario prints non-ASCII text as UTF-8.
  stdoutEncoding: utf8,
);

void main() {
  test(
    'a step gets CREATE_NO_WINDOW when it has its own stdio or nothing to '
    'share; an inherited-stdio step of a process with a console shares it',
    () {
      bool noWindow({required bool ownStdio, required bool hasConsole}) =>
          stepCreationFlags(ownStdio: ownStdio, hasConsole: hasConsole) &
              _kCreateNoWindow !=
          0;
      expect(noWindow(ownStdio: true, hasConsole: true), isTrue);
      expect(noWindow(ownStdio: true, hasConsole: false), isTrue);
      expect(noWindow(ownStdio: false, hasConsole: false), isTrue);
      expect(noWindow(ownStdio: false, hasConsole: true), isFalse);
    },
  );

  group('Windows, real processes', () {
    test('a caller without a console: its inherited-stdio step has a console '
        'with no visible window', () async {
      final Map<String, Object?> r = await _probe(<String>[
        'step-without-console',
      ]);
      expect(r['callerHasConsole'], isFalse, reason: '$r');
      // A console (what the step starts in turn shares), but no window.
      expect(r['attached'], isTrue, reason: '$r');
      expect(r['visible'], isFalse, reason: '$r');
      expect(r['window'], 0, reason: '$r');
    });

    test('a caller with a console: its inherited-stdio step shares it (the '
        'output of an interactive run stays where it was)', () async {
      final Map<String, Object?> r = await _probe(<String>[
        'step-with-console',
      ]);
      expect(r['callerHasConsole'], isTrue, reason: '$r');
      expect(r['shared'], isTrue, reason: '$r');
    });

    test('the scheduler daemon started through WMI has no visible console '
        'window', () async {
      final int pid = await schedSpawnViaWmi(
        r'C:\Windows\System32\PING.EXE',
        <String>['-n', '60', '127.0.0.1'],
        workingDirectory: Directory.systemTemp.path,
      );
      try {
        final Map<String, Object?> r = await _probe(<String>['attach', '$pid']);
        expect(r['attached'], isTrue, reason: '$r');
        expect(r['visible'], isFalse, reason: '$r');
      } finally {
        Process.killPid(pid);
      }
    });
  }, skip: Platform.isWindows ? false : 'Windows consoles');

  group('hidden scheduled tasks, for real', () {
    test('the launcher is content-addressed and written once; the payload '
        'takes the command as it is and needs no WMI', () async {
      final Directory appData = Directory.systemTemp.createTempSync(
        'hidden_task_',
      );
      try {
        final ProcessResult r = await Process.run(
          'powershell.exe',
          <String>[
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-Command',
            _kLauncherScenario,
          ],
          environment: <String, String>{
            'FUSHI_TASK_HELPER': File(
              '../$_kTaskHome',
            ).absolute.path.replaceAll('/', r'\'),
            'LOCALAPPDATA': appData.path,
          },
        );
        expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
        final Map<String, Object?> j =
            jsonDecode('${r.stdout}'.trim().split('\n').last)
                as Map<String, Object?>;
        // The name carries the first 8 hex digits of the content's sha256.
        expect(j['name'], 'hidden_task_launcher-${j['sha8']}.js', reason: '$j');
        expect(j['same'], isTrue, reason: '$j');
        // Present already: not written again (a running task may read it).
        expect(j['untouched'], isTrue, reason: '$j');
        // Present with other content: replaced with the right one.
        expect(j['repaired'], isTrue, reason: '$j');
        expect(j['tmpLeft'], 0, reason: '$j');
        final String payload = j['payload']! as String;
        expect(payload, contains(r"$i.FileName = 'C:\x{1}y{0}\a.exe'"));
        expect(payload, contains(r"$i.Arguments = '/c echo {0} {1} it''s'"));
        expect(
          payload,
          isNot(
            matches(
              RegExp(
                r'Get-Cim|Get-Wmi|Win32_Process|Invoke-Cim',
                caseSensitive: false,
              ),
            ),
          ),
        );
      } finally {
        appData.deleteSync(recursive: true);
      }
    });

    test('the command survives quoting: ASCII and typographic single quotes '
        '(U+2018..U+201B), \$, backticks, braces', () async {
      final ProcessResult r = await _helperScript(_kQuotingScenario);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
      final List<Object?> cases =
          jsonDecode('${r.stdout}'.trim().split('\n').last) as List<Object?>;
      expect(cases, hasLength(4));
      for (final Object? c in cases) {
        final Map<String, Object?> m = c! as Map<String, Object?>;
        expect(m['parseErrors'], 0, reason: '$m');
        expect(m['fileName'], m['execute'], reason: '$m');
        expect(m['arguments'], m['argument'], reason: '$m');
      }
    });

    test('a layer 2 whose parent is not its launcher ends without running the '
        'command', () async {
      final Directory dir = Directory.systemTemp.createTempSync('hidden_task_');
      try {
        final File marker = File('${dir.path}/ran.txt');
        // Run layer 2 straight from this test: its parent is powershell,
        // not wscript -- what a reused pid looks like.
        final ProcessResult r = await _helperScript(
          _kForeignParentScenario,
          <String, String>{'FUSHI_TASK_MARKER': marker.path},
        );
        expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
        expect('${r.stdout}'.trim().split('\n').last.trim(), 'exit=1');
        expect(marker.existsSync(), isFalse, reason: 'the command ran');
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('a real task: the exit code of its command is its LastTaskResult, '
        'and ending it ends the command', () async {
      final String helper = File(
        '../$_kTaskHome',
      ).absolute.path.replaceAll('/', r'\');
      final String name = 'FushiNoConsoleWindowTest-$pid';
      // A unique marker in the command line of what the task runs.
      final String marker = '127.0.0.${3 + pid % 250}';
      final ProcessResult r = await Process.run(
        'powershell.exe',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-Command',
          _kTaskScenario,
        ],
        environment: <String, String>{
          'FUSHI_TASK_HELPER': helper,
          'FUSHI_TASK_NAME': name,
          'FUSHI_TASK_MARKER': marker,
        },
      );
      final String out = '${r.stdout}'.trim();
      if (out.contains('UNAVAILABLE')) {
        markTestSkipped('no Task Scheduler for this user here: $out');
        return;
      }
      expect(r.exitCode, 0, reason: '$out\n${r.stderr}');
      final Map<String, Object?> j =
          jsonDecode(out.split('\n').last) as Map<String, Object?>;
      expect(j['result'], 7, reason: '$j');
      expect(j['runningBefore'], isTrue, reason: '$j');
      expect(j['leftAfterStop'], 0, reason: '$j');
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('a real task shaped like the installed ones (cmd running node, '
        'output appended to a file): it ends within the time limit with '
        'result 0 and its output is in the file', () async {
      final String? node = _whichOnPath('node.exe');
      if (node == null) {
        markTestSkipped('no node.exe on PATH');
        return;
      }
      final Directory dir = Directory.systemTemp.createTempSync('fushi task ');
      addTearDown(() => dir.deleteSync(recursive: true));
      final ProcessResult r =
          await _helperScript(_kNodeTaskScenario, <String, String>{
            'FUSHI_TASK_NAME': 'FushiNoConsoleWindowNodeTest-$pid',
            'FUSHI_TASK_NODE': node,
            'FUSHI_TASK_DIR': dir.path,
          });
      final String out = '${r.stdout}'.trim();
      if (out.contains('UNAVAILABLE')) {
        markTestSkipped('no Task Scheduler for this user here: $out');
        return;
      }
      expect(r.exitCode, 0, reason: '$out\n${r.stderr}');
      final Map<String, Object?> j =
          jsonDecode(out.split('\n').last) as Map<String, Object?>;
      expect(j['done'], isTrue, reason: 'still running after 30 s: $j');
      expect(j['result'], 0, reason: '$j');
      expect(
        File('${dir.path}${Platform.pathSeparator}up load.log')
            .readAsStringSync()
            .split(RegExp(r'\r?\n'))
            .where((String l) => l.isNotEmpty)
            .toList(),
        <String>['out --days 3', 'err --days 3'],
      );
    }, timeout: const Timeout(Duration(minutes: 2)));
  }, skip: Platform.isWindows ? false : 'Windows Task Scheduler');
}

const String _kTaskHome = 'tool/hidden_task_action.ps1';

/// Installs the launcher (under a LOCALAPPDATA of the test's), again over the
/// intact file (dated back, to see whether it is written), again over a
/// damaged one; and builds a payload for a command whose text looks like
/// placeholders.
const String _kLauncherScenario = r'''
$ErrorActionPreference = 'Stop'
. $env:FUSHI_TASK_HELPER
$a = Install-HiddenTaskLauncher
$good = [IO.File]::ReadAllBytes($a)
$sha = [Security.Cryptography.SHA256]::Create()
$hash = -join ($sha.ComputeHash($good)[0..3] | ForEach-Object { $_.ToString('x2') })
$old = [DateTime]::new(2000, 1, 1)
[IO.File]::SetLastWriteTimeUtc($a, $old)
$b = Install-HiddenTaskLauncher
$untouched = [IO.File]::GetLastWriteTimeUtc($b) -eq $old
[IO.File]::WriteAllText($a, 'damaged')
$c = Install-HiddenTaskLauncher
$repaired = [Convert]::ToBase64String([IO.File]::ReadAllBytes($c)) -eq [Convert]::ToBase64String($good)
$tmp = @(Get-ChildItem (Split-Path -Parent $a) -Filter '*.tmp').Count
$payload = New-HiddenTaskPayload -Execute 'C:\x{1}y{0}\a.exe' -Argument "/c echo {0} {1} it's"
@{ name = (Split-Path -Leaf $a); sha8 = $hash; same = ($a -eq $b -and $b -eq $c); untouched = $untouched; repaired = $repaired; tmpLeft = $tmp; payload = $payload } | ConvertTo-Json -Compress
''';

/// Builds layer 2 for commands full of quotes and parses it back: what
/// $i.FileName / $i.Arguments are given, against what went in.
const String _kQuotingScenario = r'''
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
. $env:FUSHI_TASK_HELPER
$q = { param($c) [string][char]$c }
$cases = @(
  @('C:\a b\it''s $env:X `n {0} {1} 目录\x.exe', 'arg ''q'' $(whoami) `$y "dq" {0}'),
  @("C:\Bob$(& $q 0x2019)s\x.exe", "pre $(& $q 0x2018)mid$(& $q 0x2019) end; Remove-Item nothing"),
  @("C:\z$(& $q 0x201B)\y.exe", "a$(& $q 0x201A)b"),
  @("C:\$(& $q 0x2018)$(& $q 0x27)$(& $q 0x201A)\w.exe", "$(& $q 0x201B)$(& $q 0x2019)'")
)
$out = foreach ($c in $cases) {
  $p = New-HiddenTaskPayload -Execute $c[0] -Argument $c[1]
  $errs = $null; $tokens = $null
  $ast = [Management.Automation.Language.Parser]::ParseInput($p, [ref]$tokens, [ref]$errs)
  $value = {
    param($name)
    $n = $ast.Find({ param($x) $x -is [Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq $name }, $true)
    $e = $n.Right.Expression
    if ($e -is [Management.Automation.Language.StringConstantExpressionAst]) { $e.Value } else { "<not a constant: $($n.Right.Extent.Text)>" }
  }
  @{ execute = $c[0]; argument = $c[1]; fileName = (& $value '$i.FileName'); arguments = (& $value '$i.Arguments'); parseErrors = $errs.Count }
}
ConvertTo-Json -Compress -InputObject @($out)
''';

/// Runs layer 2 for `cmd /c echo x > <marker>` straight from this
/// powershell (not from wscript) and prints its exit code.
const String _kForeignParentScenario = r'''
$ErrorActionPreference = 'Stop'
. $env:FUSHI_TASK_HELPER
$p = New-HiddenTaskPayload -Execute 'cmd.exe' -Argument "/c echo x > `"$env:FUSHI_TASK_MARKER`""
$e = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($p))
$i = New-Object System.Diagnostics.ProcessStartInfo 'powershell.exe', "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $e"
$i.UseShellExecute = $false
$i.RedirectStandardOutput = $true
$i.RedirectStandardError = $true
$c = [System.Diagnostics.Process]::Start($i)
$err = $c.StandardError.ReadToEndAsync()
$null = $c.StandardOutput.ReadToEnd()
$null = $err.Result
$c.WaitForExit()
"exit=$($c.ExitCode)"
''';

/// Registers a temporary task (exit 7), runs it to its end, reads its
/// LastTaskResult; then one that waits, ends it the way a time limit does
/// (Stop-ScheduledTask) and counts what of its command is left. Always
/// unregisters. Prints `UNAVAILABLE ...` when it cannot register at all.
const String _kTaskScenario = r'''
$ErrorActionPreference = 'Stop'
. $env:FUSHI_TASK_HELPER
$n = $env:FUSHI_TASK_NAME
$m = $env:FUSHI_TASK_MARKER
function Wait-TaskDone {
  for ($i = 0; $i -lt 240; $i++) {
    $t = Get-ScheduledTask -TaskName $n
    $info = Get-ScheduledTaskInfo -TaskName $n
    if ($t.State -ne 'Running' -and $info.LastTaskResult -ne 267011 -and $info.LastTaskResult -ne 267009) { return $info.LastTaskResult }
    Start-Sleep -Milliseconds 250
  }
  throw 'the task did not finish'
}
function Get-Left { @(Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like "*-n 600 $m*" }).Count }
try {
  try {
    Register-HiddenConsoleTask -TaskName $n -Execute 'cmd.exe' -Argument '/c exit 7' | Out-Null
  } catch {
    "UNAVAILABLE $($_.Exception.Message)"
    exit 0
  }
  Start-ScheduledTask -TaskName $n
  $result = Wait-TaskDone
  Register-HiddenConsoleTask -TaskName $n -Execute 'cmd.exe' -Argument "/c ping -n 600 $m >nul" | Out-Null
  Start-ScheduledTask -TaskName $n
  $running = $false
  for ($i = 0; $i -lt 120 -and -not $running; $i++) { Start-Sleep -Milliseconds 250; $running = (Get-Left) -gt 0 }
  Stop-ScheduledTask -TaskName $n
  $left = Get-Left
  for ($i = 0; $i -lt 40 -and $left -gt 0; $i++) { Start-Sleep -Milliseconds 250; $left = Get-Left }
  @{ result = $result; runningBefore = $running; leftAfterStop = $left } | ConvertTo-Json -Compress
} finally {
  Unregister-ScheduledTask -TaskName $n -Confirm:$false -ErrorAction SilentlyContinue
}
''';

/// The first [exe] on PATH, or null.
String? _whichOnPath(String exe) {
  for (final String d in (Platform.environment['PATH'] ?? '').split(';')) {
    if (d.isEmpty) continue;
    final File f = File('$d${Platform.pathSeparator}$exe');
    if (f.existsSync()) return f.path;
  }
  return null;
}

/// The command line of tool/install_claude_usage_upload.ps1 (cmd /c "node
/// script args >> log 2>&1", paths with spaces) with a script that writes a
/// line to stdout and one to stderr: the task must end by itself (within
/// 30 s) with result 0 and both lines in the file.
const String _kNodeTaskScenario = r'''
$ErrorActionPreference = 'Stop'
. $env:FUSHI_TASK_HELPER
$n = $env:FUSHI_TASK_NAME
$script = Join-Path $env:FUSHI_TASK_DIR 'up load.mjs'
$log = Join-Path $env:FUSHI_TASK_DIR 'up load.log'
Set-Content -LiteralPath $script -Encoding ascii -Value @'
const a = process.argv.slice(2).join(' ');
console.log('out ' + a);
console.error('err ' + a);
'@
$arg = "/c `"`"$env:FUSHI_TASK_NODE`" `"$script`" --days 3 >> `"$log`" 2>&1`""
try {
  try {
    Register-HiddenConsoleTask -TaskName $n -Execute 'cmd.exe' -Argument $arg | Out-Null
  } catch {
    "UNAVAILABLE $($_.Exception.Message)"
    exit 0
  }
  Start-ScheduledTask -TaskName $n
  $done = $false
  for ($i = 0; $i -lt 120 -and -not $done; $i++) {
    Start-Sleep -Milliseconds 250
    $info = Get-ScheduledTaskInfo -TaskName $n
    $done = (Get-ScheduledTask -TaskName $n).State -ne 'Running' -and $info.LastTaskResult -ne 267011 -and $info.LastTaskResult -ne 267009
  }
  if (-not $done) { Stop-ScheduledTask -TaskName $n }
  @{ done = $done; result = (Get-ScheduledTaskInfo -TaskName $n).LastTaskResult } | ConvertTo-Json -Compress
} finally {
  Unregister-ScheduledTask -TaskName $n -Confirm:$false -ErrorAction SilentlyContinue
}
''';
