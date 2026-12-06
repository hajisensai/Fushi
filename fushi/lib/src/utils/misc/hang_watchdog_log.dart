import 'dart:io';

import 'package:fushi/src/diagnostics/diag_channels.dart';

/// BUG-2588：把 native runner 主线程停泵看门狗（`fushi/windows/runner/hang_watchdog.cpp`）
/// 上次运行留下的记录折进 `ErrorLogService`。
///
/// 卡死 / 卡顿（主线程不再泵消息）不是崩溃：没有异常、`SetUnhandledExceptionFilter` 不会触发、
/// WER 不留 dump，Dart 侧的查词面包屑下次启动只能报一条 `Lookup.crashRecovered`——分不清
/// 「崩了」还是「卡死后被强杀」，更看不到主线程当时卡在哪。看门狗在主线程连续停泵超过
/// 阈值（`kStallDumpThresholdMs`，3 s）时从旁路线程抓一份全线程栈 minidump（`crashdumps\hang-<pid>-<tick>.dmp`，诊断区
/// 「崩溃转储」页自动列出），并往同目录 `hang_watchdog.log` 追加一行「什么时候、卡了多久、
/// dump 在哪」。启动时（`ErrorLogService.init` 之后）[foldNativeEvidence] 按登记表里的
/// [hangWatchdogChannel] 把这一行读出折成 `MainThread.hangRecovered`，与
/// `Lookup.crashRecovered` 并排出现在错误日志里；读后清空。本类只剩 Dart 侧的写入。
class HangWatchdogLog {
  HangWatchdogLog._();

  /// 解析日志文件（仅 Windows）。环境变量 `LOCALAPPDATA` 缺失或非 Windows 返回 null。
  /// 路径登记在 [hangWatchdogChannel]（与 native `hang_watchdog.cpp` 硬钉同一确定路径）。
  /// 生产调用方：启动期限（`startup_stall_deadline.dart`）；启动折入走 [foldNativeEvidence]。
  static File? resolveLogFile({bool isWindows = false, String? localAppData}) =>
      hangWatchdogChannel.resolve(
        isWindows: isWindows,
        localAppData: localAppData,
      );

  /// Dart 侧往同一个日志追加一行（启动期限，`startup_stall_deadline.dart`）。格式与
  /// native `AppendHangLogLine` 一致：`[YYYY-MM-DD HH:MM:SS] pid=<pid> <text>`（本地时间）。
  /// 写不进静默放弃：取证不能挡启动。
  static void appendLine(File file, String text, {required DateTime now}) {
    String two(int v) => v.toString().padLeft(2, '0');
    final DateTime t = now.toLocal();
    final String stamp =
        '${t.year.toString().padLeft(4, '0')}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        '[$stamp] pid=$pid $text\r\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {}
  }
}
