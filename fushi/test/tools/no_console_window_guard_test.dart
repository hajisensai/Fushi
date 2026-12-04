// tests-for-changes: **
// No process the tools start pops a console window (Windows): the static
// guards over the whole repository. The real processes and scheduled tasks
// are no_console_window_test.dart.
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

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:test/test.dart';

void main() {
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
      // In a Dart file only its string literals are the script (read through
      // the syntax tree): a hiding `$si = ...` left in a comment does not
      // hide, a Create in a comment is no call; lines stay the file's.
      expect(
        _wmiUnhidden(
          _scriptText(
            'tool/x.dart',
            '// \$si = New-CimInstance -ClassName Win32_ProcessStartup '
                '-ClientOnly -Property @{ShowWindow=[uint16]0};\n'
                "const String c = r'Invoke-CimMethod -ClassName Win32_Process "
                '-MethodName Create -Arguments @{CommandLine=\$c; '
                "ProcessStartupInformation=\$si}';\n"
                '// $shown\n',
          ),
        ),
        <int>[2],
      );
      // An escaped `\$` in a Dart string is the `$` PowerShell gets.
      expect(
        _wmiUnhidden(
          _scriptText(
            'tool/x.dart',
            "const String c = '${hidden.replaceAll(r'$', r'\$')}';",
          ),
        ),
        isEmpty,
      );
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
          _taskViolations(rel, _scriptText(rel, text));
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
        v(
          "void f() => Process.run('schtasks', ['/create', '/tn', 'x']);",
          'tool/x.dart',
        ),
        hasLength(1),
      );
      expect(
        v("subprocess.run(['SCHTASKS.EXE', '/Create'])", 'tool/x.py'),
        hasLength(1),
      );
      // A Dart file's comments are not script; its strings are.
      expect(
        v('// schtasks /create is gone\nvoid f() {}', 'tool/x.dart'),
        isEmpty,
      );
      expect(
        v(
          r'// $p = New-ScheduledTaskPrincipal -UserId $u -LogonType S4U'
              '\n'
              r"const String c = r'Register-ScheduledTask -TaskName a -Action $x "
              r"-Principal $p';",
          'tool/x.dart',
        ),
        <(int, String)>[(2, 'Register-ScheduledTask')],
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
  });
}

const String _kTaskHome = 'tool/hidden_task_action.ps1';

/// This file: its rule tests spell out the forms the rules reject.
const String _kSelf = 'fushi/test/tools/no_console_window_guard_test.dart';

/// Every script or source file of the repository (tracked or not yet,
/// ignored ones aside) that could start a process through WMI or the Task
/// Scheduler: (path from the repo root, text). git grep picks the candidates
/// (any mention, any case); the rules read them whole -- a Dart file as its
/// string literals ([_scriptText]): the script it runs is there, its code and
/// comments are not script. Run from fushi/.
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
        (
          rel.trim(),
          _scriptText(rel.trim(), File('../${rel.trim()}').readAsStringSync()),
        ),
  ];
}

/// The script text of the file [rel] with contents [raw]: of a Dart file only
/// its string literals (where its PowerShell / commands are), read through
/// the syntax tree -- code, comments and interpolated expressions blanked out
/// to the same length with the line breaks kept (so lines are the file's), an
/// escaped `\$` read as the `$` it is; any other file as it is.
String _scriptText(String rel, String raw) {
  if (!rel.endsWith('.dart')) return raw;
  final List<String> out = <String>[
    for (int i = 0; i < raw.length; i++)
      raw[i] == '\n' || raw[i] == '\r' ? raw[i] : ' ',
  ];
  parseString(content: raw, throwIfDiagnostics: false).unit.accept(
    _StringParts((int start, int end, {required bool rawString}) {
      for (int i = start; i < end; i++) {
        out[i] = raw[i];
      }
      if (rawString) return;
      for (int i = start; i + 1 < end; i++) {
        if (raw[i] != r'\') continue;
        if (raw[i + 1] == r'$') out[i] = ' ';
        i++;
      }
    }),
  );
  return out.join();
}

/// Hands the contents of each string literal part to [keep]: (start, end) in
/// the source, and whether it is a raw string (no escapes).
class _StringParts extends RecursiveAstVisitor<void> {
  _StringParts(this.keep);

  final void Function(int start, int end, {required bool rawString}) keep;

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) =>
      keep(node.contentsOffset, node.contentsEnd, rawString: node.isRaw);

  @override
  void visitInterpolationString(InterpolationString node) =>
      keep(node.contentsOffset, node.contentsEnd, rawString: false);
}

/// The name of the PowerShell variable `$name` at [from] in [text] (white
/// space before it skipped), or null when no variable stands there.
String? _psVariableAt(String text, int from) {
  int i = from;
  while (i < text.length && text[i].trim().isEmpty) {
    i++;
  }
  if (i >= text.length || text[i] != r'$') return null;
  final int start = ++i;
  while (i < text.length && _psWordChar(text.codeUnitAt(i))) {
    i++;
  }
  return i > start ? text.substring(start, i) : null;
}

bool _psWordChar(int c) =>
    c == 0x5f || // _
    (c >= 0x30 && c <= 0x39) ||
    (c >= 0x41 && c <= 0x5a) ||
    (c >= 0x61 && c <= 0x7a);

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
    final RegExpMatch? key = table == null
        ? null
        : RegExp(r'ProcessStartupInformation\s*=').firstMatch(table);
    final String? si = key == null ? null : _psVariableAt(table!, key.end);
    final bool hidden =
        si != null &&
        RegExp(
          '\\\$${RegExp.escape(si)}\\s*=\\s*New-CimInstance[^;]*'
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
    final RegExpMatch? principalKey = RegExp(r'-Principal\s').firstMatch(call);
    final String? principal = principalKey == null
        ? null
        : _psVariableAt(call, principalKey.end);
    final bool offDesktop =
        RegExp(
          r'''-User(Id)?\s+['"]?(SYSTEM|NT AUTHORITY)''',
          caseSensitive: false,
        ).hasMatch(call) ||
        (principal != null &&
            RegExp(
              '\\\$${RegExp.escape(principal)}\\s*=\\s*New-ScheduledTaskPrincipal'
              r'''[^\n]*(-LogonType\s+(S4U|ServiceAccount|Password)\b|-UserId\s+['"]?(SYSTEM|NT AUTHORITY))''',
              caseSensitive: false,
            ).hasMatch(before));
    if (!offDesktop) {
      out.add((_lineOf(text, m.start), 'Register-ScheduledTask'));
    }
  }
  void anywhere(RegExp form, String what) {
    for (final RegExpMatch m in form.allMatches(text)) {
      out.add((_lineOf(text, m.start), what));
    }
  }

  anywhere(
    RegExp(r'Schedule\.Service', caseSensitive: false),
    'COM Schedule.Service',
  );
  anywhere(RegExp(r'\bschtasks\b', caseSensitive: false), 'schtasks');
  return out;
}
