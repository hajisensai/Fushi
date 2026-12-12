@TestOn('linux')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// BUG-5625：在 Linux 上真编 `test/build/linux_hang_watchdog/harness.cc`（链
/// `linux/runner/hang_watchdog.cc`）跑起来，证明 GLib 主循环卡住时日志里有主线程的
/// 原生栈（卡住的函数名）和恢复行，Dart 心跳静默时有记录和恢复行。接线与路径的静态
/// 守卫在 `linux_hang_watchdog_guard_test.dart`。
void main() {
  test(
    'harness：主循环卡住 → 主线程栈 + 恢复行；Dart 心跳静默 → 记录 + 恢复行',
    () async {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'fushi_linux_hang_watchdog',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final String exe = '${tmp.path}/harness';
      final ProcessResult build = Process.runSync('sh', <String>[
        '-c',
        'g++ -std=c++20 -O0 -g -fno-omit-frame-pointer -rdynamic -Wall -Werror '
            '-Ilinux/runner test/build/linux_hang_watchdog/harness.cc '
            'linux/runner/hang_watchdog.cc -o "$exe" '
            r'$(pkg-config --cflags --libs glib-2.0) -pthread -ldl',
      ]);
      expect(build.exitCode, 0, reason: '${build.stdout}\n${build.stderr}');

      final String log = '${tmp.path}/hang_watchdog.log';
      final ProcessResult run = await Process.run(exe, <String>[
        log,
      ]).timeout(const Duration(seconds: 60));
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      final String text = File(log).readAsStringSync();

      expect(text, contains('main loop not answering for'));
      // 按行取主线程那一段（不按文本锚切字符串）：停摆行之后第一处 `[main]` 起，到下一条
      // `  thread ` 行前。
      final List<String> lines = text.split('\n');
      final int stall = lines.indexWhere(
        (String l) => l.contains('main loop not answering for'),
      );
      final int mainThread = lines.indexWhere(
        (String l) => l.contains('[main]'),
        stall,
      );
      expect(mainThread, greaterThanOrEqualTo(stall), reason: text);
      final int nextThread = lines.indexWhere(
        (String l) => l.contains('  thread '),
        mainThread + 1,
      );
      final String mainFrames = lines
          .sublist(mainThread, nextThread < 0 ? lines.length : nextThread)
          .join('\n');
      expect(mainFrames, contains('#'), reason: '主线程必须答了回溯信号：\n$text');
      expect(
        text,
        contains('FushiHarnessStuckInMainLoop'),
        reason: '符号段必须指名卡住的函数：\n$text',
      );
      expect(text, contains('main loop answered again after'));
      expect(text, contains('Dart heartbeat silent for'));
      expect(text, contains('Dart heartbeat resumed'));
      expect(
        RegExp(
          r'^\[\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\] pid=\d+ ',
          multiLine: true,
        ).hasMatch(text),
        isTrue,
        reason: '行格式与 Windows / HangWatchdogLog.appendLine 一致',
      );
    },
    skip:
        Platform.isLinux &&
            Process.runSync('sh', <String>[
                  '-c',
                  'command -v g++ && pkg-config --exists glib-2.0',
                ]).exitCode ==
                0
        ? false
        : 'needs Linux + g++ + glib-2.0 dev',
  );
}
