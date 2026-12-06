import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/hang_watchdog_log.dart';

/// BUG-5625：Linux runner 的卡顿看门狗（`linux/runner/hang_watchdog.cc`）。
///
/// 现场：Niri / Flatpak 用户进首页后界面冻住，没有崩溃、没有日志，只能让反馈人自己挂
/// gdb。看门狗让 app 自己记下卡在哪，下次启动由 [HangWatchdogLog] 折进错误日志。这里钉：
/// ① runner 真的接上了（心跳通道、启动 / 停止、编进 CMake）；② native 与 Dart 解析的是
/// 同一个日志文件。真编 harness 实跑在 `linux_hang_watchdog_harness_test.dart`
/// （`@TestOn('linux')`，与本文件的跨平台静态守卫分开，dist 才会把它派到 Linux 机器）。
void main() {
  final String app = File('linux/runner/my_application.cc').readAsStringSync();
  final String dog = File('linux/runner/hang_watchdog.cc').readAsStringSync();
  final String cmake = File('linux/runner/CMakeLists.txt').readAsStringSync();

  test('runner 应答 app.fushi/window 的 dartHeartbeat 并喂给看门狗', () {
    // 通道 / 方法名取自清单生成的常量（`fushi_channel_names.h`），分发走生成的
    // `DispatchWindow`：清单把 dartHeartbeat 登记到 linux 才会生成这个接口。
    expect(app, contains('fushi_channels::kWindow'));
    expect(app, contains('fushi_channels::DispatchWindow('));
    expect(
      app,
      contains('void WindowDartHeartbeat(FlMethodCall* call) override'),
    );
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
}
