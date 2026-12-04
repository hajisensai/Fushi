// tests-for-changes: fushi/tool/** tool/**
// No process the tools start pops a console window (Windows).
//
// 背景（2026-12-04）：heavy.dart 跑本地测试 / analyze 时屏幕上冒出 Windows
// Terminal 窗口（标题 D:\flutter_sdk\...\dartvm.exe），抢焦点。实测：每个在跑的
// 调度守护进程都挂着一个可见的 WT 窗口——守护进程经 WMI Win32_Process.Create 起
// （sched_launch.dart schedSpawnViaWmi），没带 ProcessStartupInformation，
// dartvm.exe 拿到一个带可见窗口的新控制台；默认终端是 WT 时就是一个抢焦点的 WT
// 窗口，每起一个守护进程（新代数、各 worktree 的私有守护进程）弹一次。
// 同一类的另一个入口：没有控制台的进程（DETACHED 起的守护进程、GUI）用
// inheritStdio 起控制台程序时，Windows 给子进程一个带可见窗口的新控制台；tool/
// 下起进程都经 StepProcesses（step_processes_guard_test.dart），所以在它的
// Windows 半边（stepCreationFlags）统一判：本进程没有控制台就加
// CREATE_NO_WINDOW，有控制台（交互 shell、agent 的无窗口控制台）照旧共享输出。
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

  test('every WMI Win32_Process Create under tool/ hides its window', () {
    // Win32_Process.Create gives a console program a console of its own;
    // without ShowWindow = SW_HIDE that console is a visible (WT) window.
    final RegExp create = RegExp(r'Win32_Process\s+-MethodName\s+Create');
    final List<String> bad = <String>[];
    int sites = 0;
    for (final Directory root in <Directory>[
      Directory('tool'),
      Directory('../tool'),
    ]) {
      if (!root.existsSync()) continue;
      for (final FileSystemEntity e in root.listSync(recursive: true)) {
        if (e is! File) continue;
        final String p = e.path.replaceAll(r'\', '/');
        if (!(p.endsWith('.dart') ||
            p.endsWith('.ps1') ||
            p.endsWith('.psm1') ||
            p.endsWith('.mjs') ||
            p.endsWith('.js'))) {
          continue;
        }
        final String text = e.readAsStringSync();
        if (!create.hasMatch(text)) continue;
        sites++;
        if (!RegExp(r'ProcessStartupInformation\s*=\s*\$\w+').hasMatch(text) ||
            !RegExp(r'ShowWindow\s*=\s*\[uint16\]0').hasMatch(text)) {
          bad.add(p);
        }
      }
    }
    expect(sites, greaterThan(0), reason: 'the daemon start site moved?');
    expect(
      bad,
      isEmpty,
      reason:
          'start it with -Arguments @{...; ProcessStartupInformation=\$si} '
          'and \$si = New-CimInstance -ClassName Win32_ProcessStartup '
          '-ClientOnly -Property @{ShowWindow=[uint16]0} '
          '(sched_launch.dart schedSpawnViaWmi)',
    );
  });
}
