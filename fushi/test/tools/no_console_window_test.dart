// tests-for-changes: **
// No process the tools start pops a console window (Windows).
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

  group('WMI Win32_Process Create hides its window, at every call site', () {
    test('the whole repository', () {
      final List<String> bad = <String>[];
      int sites = 0;
      for (final (String rel, String text) in _scriptSources()) {
        sites += _wmiCreate.allMatches(text).length;
        bad.addAll(<String>[for (final int l in _wmiUnhidden(text)) '$rel:$l']);
      }
      expect(sites, greaterThan(0), reason: 'the daemon start site moved?');
      expect(
        bad,
        isEmpty,
        reason:
            r'start it with -Arguments @{...; ProcessStartupInformation=$si} '
            r'and $si = New-CimInstance -ClassName Win32_ProcessStartup '
            '-ClientOnly -Property @{ShowWindow=[uint16]0} '
            '(sched_launch.dart schedSpawnViaWmi)',
      );
    });

    test('the rule itself: per site, not per file', () {
      const String hidden =
          r'$si = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly '
          r'-Property @{ShowWindow=[uint16]0}; '
          r'Invoke-CimMethod -ClassName Win32_Process -MethodName Create '
          r'-Arguments @{CommandLine=$c; ProcessStartupInformation=$si}';
      const String shown =
          r'Invoke-CimMethod -ClassName Win32_Process -MethodName Create '
          r'-Arguments @{CommandLine=$c}';
      expect(_wmiUnhidden(hidden), isEmpty);
      expect(_wmiUnhidden(shown), <int>[1]);
      // A hidden site elsewhere in the file does not cover this one.
      expect(_wmiUnhidden('$hidden\n$shown'), <int>[2]);
      expect(_wmiUnhidden('$shown\n$hidden'), <int>[1]);
      // Startup information that does not hide the window is not enough.
      expect(
        _wmiUnhidden(
          r'$si = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly '
          r'-Property @{Title="x"}; '
          r'Invoke-CimMethod -ClassName Win32_Process -MethodName Create '
          r'-Arguments @{CommandLine=$c; ProcessStartupInformation=$si}',
        ),
        <int>[1],
      );
    });
  });

  group('scheduled tasks: registered only through hidden_task_action.ps1', () {
    test('the whole repository', () {
      final List<String> bad = <String>[];
      bool home = false;
      for (final (String rel, String text) in _scriptSources()) {
        if (rel == _kTaskHome) home = true;
        bad.addAll(<String>[
          for (final (int line, String why) in _taskViolations(rel, text))
            '$rel:$line: $why',
        ]);
      }
      expect(home, isTrue, reason: '$_kTaskHome moved?');
      expect(
        bad,
        isEmpty,
        reason:
            'an interactive task that runs a console program gets a visible '
            '(Windows Terminal) window; register it with '
            'Register-HiddenConsoleTask ($_kTaskHome)',
      );
    });

    test('the rule itself', () {
      List<(int, String)> v(String text, [String rel = 'tool/x.ps1']) =>
          _taskViolations(rel, text);
      // The forms the two installers had.
      expect(
        v(
          "\$action = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument \$a\n"
          'Register-ScheduledTask -TaskName n -Action \$action -Force',
        ),
        hasLength(2),
      );
      // Registering an action made by the helper, outside the helper: red
      // too (the registration is the one entry).
      expect(
        v(
          r'$a = New-HiddenConsoleTaskAction -Execute cmd.exe'
          '\n'
          r'Register-ScheduledTask -TaskName n -Action $a',
        ),
        hasLength(1),
      );
      expect(
        v("Register-HiddenConsoleTask -TaskName n -Execute 'cmd.exe'"),
        isEmpty,
      );
      // Every other way to register: -Xml, COM, schtasks in any form.
      expect(v(r'Register-ScheduledTask -TaskName n -Xml $xml'), hasLength(1));
      expect(v(r"$s = New-Object -ComObject 'Schedule.Service'"), hasLength(1));
      expect(v("schtasks /create /tn x /tr 'cmd /c y'"), hasLength(1));
      expect(
        v("Process.run('schtasks', ['/create', '/tn', 'x'])", 'tool/x.dart'),
        hasLength(1),
      );
      expect(
        v("subprocess.run(['SCHTASKS.EXE', '/Create'])", 'tool/x.py'),
        hasLength(1),
      );
      // Changing an existing task's action goes through the entry too, in
      // the home as well; commands match in any case, not inside a longer
      // name.
      expect(v(r'Set-ScheduledTask -TaskName n -Action $a'), <(int, String)>[
        (1, 'Set-ScheduledTask'),
      ]);
      expect(
        v(r'Set-ScheduledTask -TaskName n -Action $a', _kTaskHome),
        hasLength(1),
      );
      expect(v(r'register-scheduledtask -TaskName n -Action $a'), hasLength(1));
      expect(
        v('Unregister-ScheduledTask -TaskName n -Confirm:\$false'),
        isEmpty,
      );
      // Off the interactive desktop (no window to show), judged per call.
      const String s4u =
          r'$p = New-ScheduledTaskPrincipal -UserId $u -LogonType S4U'
          '\n'
          r'Register-ScheduledTask -TaskName a -Action $x -Principal $p';
      expect(v(s4u), isEmpty);
      expect(
        v(
          '$s4u\n'
          r'Register-ScheduledTask -TaskName b -Action $x',
        ),
        <(int, String)>[(3, 'Register-ScheduledTask')],
      );
      expect(
        v(r"Register-ScheduledTask -TaskName a -Action $x -User 'SYSTEM'"),
        isEmpty,
      );
      expect(
        v(
          r'$p = New-ScheduledTaskPrincipal -UserId $u -LogonType Interactive'
          '\n'
          r'Register-ScheduledTask -TaskName a -Action $x -Principal $p',
        ),
        hasLength(1),
      );
      // ... but -Xml stays red even then.
      expect(
        v(r"Register-ScheduledTask -TaskName a -Xml $x -User 'SYSTEM'"),
        hasLength(1),
      );
    });

    test('the home hides from creation and hands the exit code back', () {
      final String home = File('../$_kTaskHome').readAsStringSync();
      expect(_taskViolations(_kTaskHome, home), isEmpty);
      // Run(cmd, 0 = SW_HIDE from creation, true = wait) and its code.
      expect(
        home,
        matches(RegExp(r'WScript\.Quit\(shell\.Run\([\s\S]*?,\s*0,\s*true\)')),
      );
      expect(home, contains("-Execute 'wscript.exe'"));
      expect(home, contains('//B'));
    });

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
        expect(j['keptExisting'], isTrue, reason: '$j');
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
  }, skip: Platform.isWindows ? false : 'Windows Task Scheduler');
}

const String _kTaskHome = 'tool/hidden_task_action.ps1';

/// Installs the launcher twice (under a LOCALAPPDATA of the test's), then
/// once more over a file put at its path, and builds a payload for a command
/// whose text looks like placeholders.
const String _kLauncherScenario = r'''
$ErrorActionPreference = 'Stop'
. $env:FUSHI_TASK_HELPER
$a = Install-HiddenTaskLauncher
$b = Install-HiddenTaskLauncher
$sha = [Security.Cryptography.SHA256]::Create()
$hash = -join ($sha.ComputeHash([IO.File]::ReadAllBytes($a))[0..3] | ForEach-Object { $_.ToString('x2') })
[IO.File]::WriteAllText($a, 'kept')
$c = Install-HiddenTaskLauncher
$kept = [IO.File]::ReadAllText($c) -eq 'kept'
$tmp = @(Get-ChildItem (Split-Path -Parent $a) -Filter '*.tmp').Count
$payload = New-HiddenTaskPayload -Execute 'C:\x{1}y{0}\a.exe' -Argument "/c echo {0} {1} it's"
@{ name = (Split-Path -Leaf $a); sha8 = $hash; same = ($a -eq $b -and $b -eq $c); keptExisting = $kept; tmpLeft = $tmp; payload = $payload } | ConvertTo-Json -Compress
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

/// This file: its rule tests spell out the forms the rules reject.
const String _kSelf = 'fushi/test/tools/no_console_window_test.dart';

/// Every script or source file of the repository (tracked or not yet,
/// ignored ones aside) that could start a process through WMI or the Task
/// Scheduler: (path from the repo root, text). git grep picks the candidates
/// (any mention, any case); the rules read them whole. Run from fushi/.
List<(String, String)> _scriptSources() {
  final ProcessResult r = Process.runSync('git', <String>[
    'grep',
    '--untracked',
    '-l',
    '-i',
    '-E',
    r'win32_process|scheduledtask|schtasks|schedule\.service',
    '--',
    for (final String ext in _kScriptExtensions) '*.$ext',
  ], workingDirectory: '..');
  // 1: no match anywhere -- the scanner itself would be blind then, which
  // the callers' "found the home / the daemon site" checks catch.
  expect(r.exitCode, anyOf(0, 1), reason: '${r.stderr}');
  return <(String, String)>[
    for (final String rel in '${r.stdout}'.split('\n'))
      if (rel.trim().isNotEmpty && rel.trim() != _kSelf)
        (rel.trim(), File('../${rel.trim()}').readAsStringSync()),
  ];
}

/// What is scanned: everything a process can be started from.
const List<String> _kScriptExtensions = <String>[
  'dart',
  'ps1',
  'psm1',
  'psd1',
  'py',
  'js',
  'mjs',
  'cjs',
  'ts',
  'cmd',
  'bat',
  'sh',
  'vbs',
  'rs',
  'kt',
  'swift',
  'cc',
  'cpp',
  'c',
  'h',
  'cs',
  'go',
  'yml',
  'yaml',
];

final RegExp _wmiCreate = RegExp(r'Win32_Process\s+-MethodName\s+Create');

/// The 1-based line of [at] in [text].
int _lineOf(String text, int at) =>
    '\n'.allMatches(text.substring(0, at)).length + 1;

/// The lines of the WMI Win32_Process Create calls in [text] whose own
/// `-Arguments @{...}` does not pass ProcessStartupInformation made (by a
/// `$x = New-CimInstance ... ShowWindow=[uint16]0` between the previous
/// Create and this one) to hide the window.
List<int> _wmiUnhidden(String text) {
  final List<int> out = <int>[];
  int previous = 0;
  for (final RegExpMatch m in _wmiCreate.allMatches(text)) {
    final int args = text.indexOf('@{', m.end);
    String? table;
    if (args >= 0) {
      int depth = 0;
      for (int i = args + 1; i < text.length; i++) {
        if (text[i] == '{') depth++;
        if (text[i] == '}' && --depth == 0) {
          table = text.substring(args, i + 1);
          break;
        }
      }
    }
    final RegExpMatch? si = table == null
        ? null
        : RegExp(r'ProcessStartupInformation\s*=\s*\$(\w+)').firstMatch(table);
    final bool hidden =
        si != null &&
        RegExp(
          '\\\$${si.group(1)}\\s*=\\s*New-CimInstance[^;]*'
          r'ShowWindow\s*=\s*\[uint16\]0',
        ).hasMatch(text.substring(previous, m.start));
    if (!hidden) out.add(_lineOf(text, m.start));
    previous = m.end;
  }
  return out;
}

/// The statement of the call starting at [from] in [text]: to the end of its
/// line, past an open parenthesis.
String _statementAt(String text, int from) {
  int depth = 0;
  int end = from;
  for (; end < text.length; end++) {
    final String c = text[end];
    if (c == '(') depth++;
    if (c == ')') depth--;
    if (c == '\n' && depth <= 0) break;
  }
  return text.substring(from, end);
}

/// [name] as a PowerShell command: any case, not inside a longer name
/// (Unregister-ScheduledTask is not Register-ScheduledTask).
RegExp _cmdlet(String name) =>
    RegExp('(?<![\\w-])$name(?![\\w-])', caseSensitive: false);

/// Why the scheduled-task code in [text] (the file [rel]) could show a
/// console window, as (line, what). Tasks are registered only by
/// Register-HiddenConsoleTask in [_kTaskHome]: elsewhere New-ScheduledTaskAction
/// and Register-ScheduledTask are red, Set-ScheduledTask everywhere -- except a Register-ScheduledTask whose
/// own principal is off the interactive desktop (`-User SYSTEM`, or
/// `-Principal $p` with `$p = New-ScheduledTaskPrincipal ... -LogonType
/// S4U|ServiceAccount|Password` or `-UserId SYSTEM` before it). Everywhere:
/// `-Xml`, the COM Schedule.Service and schtasks in any form.
List<(int, String)> _taskViolations(String rel, String text) {
  final List<(int, String)> out = <(int, String)>[];
  final bool home = rel == _kTaskHome;
  if (!home) {
    for (final RegExpMatch m in _cmdlet(
      'New-ScheduledTaskAction',
    ).allMatches(text)) {
      out.add((_lineOf(text, m.start), 'New-ScheduledTaskAction'));
    }
  }
  // Changing an existing task's action is registering it again.
  for (final RegExpMatch m in _cmdlet('Set-ScheduledTask').allMatches(text)) {
    out.add((_lineOf(text, m.start), 'Set-ScheduledTask'));
  }
  int previous = 0;
  for (final RegExpMatch m in _cmdlet(
    'Register-ScheduledTask',
  ).allMatches(text)) {
    final String call = _statementAt(text, m.end);
    final String before = text.substring(previous, m.start);
    previous = m.end;
    if (RegExp(r'-Xml\b', caseSensitive: false).hasMatch(call)) {
      out.add((_lineOf(text, m.start), 'Register-ScheduledTask -Xml'));
      continue;
    }
    if (home) continue;
    final RegExpMatch? principal = RegExp(
      r'-Principal\s+\$(\w+)',
    ).firstMatch(call);
    final bool offDesktop =
        RegExp(
          r'''-User(Id)?\s+['"]?(SYSTEM|NT AUTHORITY)''',
          caseSensitive: false,
        ).hasMatch(call) ||
        (principal != null &&
            RegExp(
              '\\\$${principal.group(1)}\\s*=\\s*New-ScheduledTaskPrincipal'
              r'''[^\n]*(-LogonType\s+(S4U|ServiceAccount|Password)\b|-UserId\s+['"]?(SYSTEM|NT AUTHORITY))''',
              caseSensitive: false,
            ).hasMatch(before));
    if (!offDesktop) {
      out.add((_lineOf(text, m.start), 'Register-ScheduledTask'));
    }
  }
  for (final (String pattern, String what) in <(String, String)>[
    (r'Schedule\.Service', 'COM Schedule.Service'),
    (r'\bschtasks\b', 'schtasks'),
  ]) {
    for (final RegExpMatch m in RegExp(
      pattern,
      caseSensitive: false,
    ).allMatches(text)) {
      out.add((_lineOf(text, m.start), what));
    }
  }
  return out;
}
