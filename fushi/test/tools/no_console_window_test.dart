// tests-for-changes: fushi/tool/** tool/**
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
//   不受它管。动作统一经 tool/hidden_task_action.ps1（conhost --headless）。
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
    test('tool/ and fushi/tool/', () {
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

  group('scheduled tasks start console programs without a window', () {
    test('tool/ and fushi/tool/', () {
      final List<String> bad = <String>[];
      int actions = 0;
      for (final (String rel, String text) in _scriptSources()) {
        actions += RegExp(r'New-ScheduledTaskAction').allMatches(text).length;
        bad.addAll(<String>[
          for (final (int line, String why) in _visibleTaskActions(text))
            '$rel:$line: $why',
        ]);
      }
      expect(actions, greaterThan(0), reason: 'the helper moved?');
      expect(
        bad,
        isEmpty,
        reason:
            'an interactive task that runs a console program directly gets '
            'a visible (Windows Terminal) window; build the action with '
            'New-HiddenConsoleTaskAction (tool/hidden_task_action.ps1)',
      );
    });

    test('the rule itself', () {
      // The forms the two installers had (red).
      expect(
        _visibleTaskActions(
          r"$action = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument $arg",
        ),
        hasLength(1),
      );
      expect(
        _visibleTaskActions(
          "New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "
          '"-NoProfile -WindowStyle Hidden -File x.ps1"',
        ),
        hasLength(1),
      );
      for (final String exe in <String>[
        'pwsh',
        'node.exe',
        'dart',
        'python.exe',
        r'C:\Program Files\nodejs\node.exe',
      ]) {
        expect(
          _visibleTaskActions(
            "New-ScheduledTaskAction -Execute '$exe' -Argument 'x'",
          ),
          hasLength(1),
          reason: exe,
        );
      }
      // An executable not known by name is red too: it may be a console one.
      expect(
        _visibleTaskActions(r'New-ScheduledTaskAction -Execute $exe'),
        hasLength(1),
      );
      // conhost without --headless shows its window.
      expect(
        _visibleTaskActions(
          "New-ScheduledTaskAction -Execute 'conhost.exe' -Argument 'cmd /c x'",
        ),
        hasLength(1),
      );
      // What tool/hidden_task_action.ps1 builds.
      expect(
        _visibleTaskActions(
          "New-ScheduledTaskAction -Execute 'conhost.exe' -Argument (\n"
          "  '--headless powershell.exe ' +\n"
          r'  "-EncodedCommand $e")',
        ),
        isEmpty,
      );
      // Not on the interactive desktop: no window to show.
      expect(
        _visibleTaskActions(
          "New-ScheduledTaskAction -Execute 'cmd.exe' -Argument 'x'\n"
          r'$p = New-ScheduledTaskPrincipal -UserId $u -LogonType S4U',
        ),
        isEmpty,
      );
      expect(
        _visibleTaskActions("schtasks /create /tn x /tr 'cmd /c y' /sc daily"),
        hasLength(1),
      );
    });
  });
}

/// The scripts and tools under the repo's tool/ and fushi/tool/ (run from
/// fushi/): (path from the repo root, text).
List<(String, String)> _scriptSources() {
  final List<(String, String)> out = <(String, String)>[];
  for (final (String root, String prefix) in <(String, String)>[
    ('tool', 'fushi/tool'),
    ('../tool', 'tool'),
  ]) {
    final Directory dir = Directory(root);
    if (!dir.existsSync()) continue;
    for (final FileSystemEntity e in dir.listSync(recursive: true)) {
      if (e is! File) continue;
      final String p = e.path.replaceAll(r'\', '/');
      if (!RegExp(r'\.(dart|ps1|psm1|py|mjs|js|cmd|bat)$').hasMatch(p)) {
        continue;
      }
      out.add(('$prefix${p.substring(root.length)}', e.readAsStringSync()));
    }
  }
  return out;
}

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

/// The scheduled-task actions in [text] that would show a console window,
/// as (line, what): a New-ScheduledTaskAction whose -Execute is not
/// `conhost.exe --headless`, or a `schtasks /create` -- unless the file's
/// task runs off the interactive desktop (an S4U / service-account /
/// SYSTEM principal).
List<(int, String)> _visibleTaskActions(String text) {
  if (RegExp(
    r'-LogonType\s+(S4U|ServiceAccount|Password)\b|'
    r'''-UserId\s+['"]?(SYSTEM|NT AUTHORITY)''',
    caseSensitive: false,
  ).hasMatch(text)) {
    return const <(int, String)>[];
  }
  final List<(int, String)> out = <(int, String)>[];
  for (final RegExpMatch m in RegExp(
    r'New-ScheduledTaskAction\b',
  ).allMatches(text)) {
    // The statement: to the end of its line, past an open parenthesis.
    int depth = 0;
    int end = m.end;
    for (; end < text.length; end++) {
      final String c = text[end];
      if (c == '(') depth++;
      if (c == ')') depth--;
      if (c == '\n' && depth <= 0) break;
    }
    final String statement = text.substring(m.end, end);
    final RegExpMatch? exe = RegExp(
      r'''-Execute\s+(?:'([^']*)'|"([^"]*)"|(\S+))''',
    ).firstMatch(statement);
    final String target = exe == null
        ? ''
        : (exe.group(1) ?? exe.group(2) ?? exe.group(3))!;
    final String base = target
        .replaceAll(r'\', '/')
        .split('/')
        .last
        .toLowerCase();
    final bool headless =
        (base == 'conhost.exe' || base == 'conhost') &&
        statement.contains('--headless');
    if (!headless) {
      out.add((
        _lineOf(text, m.start),
        'New-ScheduledTaskAction -Execute ${target.isEmpty ? '?' : target}',
      ));
    }
  }
  for (final RegExpMatch m in RegExp(
    r'schtasks(\.exe)?\s+/create\b',
    caseSensitive: false,
  ).allMatches(text)) {
    out.add((_lineOf(text, m.start), 'schtasks /create'));
  }
  return out;
}
