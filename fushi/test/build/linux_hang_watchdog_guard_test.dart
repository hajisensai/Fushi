import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/hang_watchdog_log.dart';

/// BUG-5625：Linux runner 的卡顿看门狗（`linux/runner/hang_watchdog.cc`）。
///
/// 现场：Niri / Flatpak 用户进首页后界面冻住，没有崩溃、没有日志，只能让反馈人自己挂
/// gdb。看门狗让 app 自己记下卡在哪，下次启动由 [HangWatchdogLog] 折进错误日志。这里钉：
/// ① runner 真的接上了（心跳通道、启动 / 停止、编进 CMake）；② native 与 Dart 解析的是
/// 同一个日志文件；③ 在 Linux 上真编一个 harness 跑起来，证明主循环卡住时日志里有主线程
/// 的原生栈（卡住的函数名）、恢复行，以及 Dart 心跳静默记录。
void main() {
  final String app = File('linux/runner/my_application.cc').readAsStringSync();
  final String dog = File('linux/runner/hang_watchdog.cc').readAsStringSync();
  final String cmake = File('linux/runner/CMakeLists.txt').readAsStringSync();

  test('runner 应答 app.fushi/window 的 dartHeartbeat 并喂给看门狗', () {
    expect(app, contains('"app.fushi/window"'));
    expect(app, contains('"dartHeartbeat"'));
    expect(app, contains('fushi::hang_watchdog::NoteDartHeartbeat();'));
  });

  test('release / profile 启动、shutdown 停止、编进 runner', () {
    expect(
      RegExp(
        r'#ifdef NDEBUG[\s\S]*?fushi::hang_watchdog::Start\(',
      ).hasMatch(app),
      isTrue,
      reason: '与 Dart 心跳一致只在非 debug 构建布防（断点不是卡死）',
    );
    expect(app, contains('DefaultLogPath()'));
    expect(
      RegExp(
        r'my_application_shutdown\([^)]*\)\s*\{[^}]*fushi::hang_watchdog::Stop\(\);',
      ).hasMatch(app),
      isTrue,
    );
    expect(cmake, contains('"hang_watchdog.cc"'));
    expect(cmake, contains('Threads::Threads'));
  });

  test('native 与 Dart 是同一个日志文件', () {
    expect(
      dog,
      contains(
        'g_get_user_cache_dir()) + "/fushi/crashdumps/hang_watchdog.log"',
      ),
    );
    expect(
      HangWatchdogLog.resolveLogFile(
        isLinux: true,
        xdgCacheHome: '/home/u/.var/app/app.fushi.reader/cache',
        home: '/home/u',
      )!.path,
      '/home/u/.var/app/app.fushi.reader/cache/fushi/crashdumps/hang_watchdog.log',
    );
  });

  test('harness：主循环卡住 → 主线程栈 + 恢复行；Dart 心跳静默 → 记录 + 恢复行', () async {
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
    final int stall = text.indexOf('main loop not answering for');
    final int mainThread = text.indexOf('[main]', stall);
    expect(mainThread, greaterThan(stall), reason: text);
    final int nextThread = text.indexOf('  thread ', mainThread);
    final String mainFrames = text.substring(
      mainThread,
      nextThread < 0 ? text.length : nextThread,
    );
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
  }, skip: _hasNativeToolchain() ? false : 'needs Linux + g++ + glib-2.0 dev');
}

bool _hasNativeToolchain() {
  if (!Platform.isLinux) return false;
  return Process.runSync('sh', <String>[
        '-c',
        'command -v g++ && pkg-config --exists glib-2.0',
      ]).exitCode ==
      0;
}
