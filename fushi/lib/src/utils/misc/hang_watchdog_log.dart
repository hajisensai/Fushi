import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:fushi/src/utils/misc/error_log_service.dart';

/// BUG-2588：把 native runner 主线程停泵看门狗（Windows `fushi/windows/runner/hang_watchdog.cpp`，
/// Linux `fushi/linux/runner/hang_watchdog.cc`，BUG-5625）上次运行留下的记录折进 [ErrorLogService]。
///
/// 卡死 / 卡顿（主线程不再泵消息）不是崩溃：没有异常、`SetUnhandledExceptionFilter` 不会触发、
/// WER 不留 dump，Dart 侧的查词面包屑下次启动只能报一条 `Lookup.crashRecovered`——分不清
/// 「崩了」还是「卡死后被强杀」，更看不到主线程当时卡在哪。看门狗在主线程连续停泵超过
/// 阈值（`kStallDumpThresholdMs`，3 s）时从旁路线程抓一份全线程栈 minidump（`crashdumps\hang-<pid>-<tick>.dmp`，诊断区
/// 「崩溃转储」页自动列出），并往同目录 `hang_watchdog.log` 追加一行「什么时候、卡了多久、
/// dump 在哪」。本类在启动时（[ErrorLogService.init] 之后）把这一行读出折成
/// `MainThread.hangRecovered`，与 `Lookup.crashRecovered` 并排出现在错误日志里；读后清空
/// （滚动语义，与 WGC 日志 / 面包屑一致）。
class HangWatchdogLog {
  HangWatchdogLog._();

  /// 日志文件相对 `%LOCALAPPDATA%` 的子路径（native 端 `hang_watchdog.cpp` 写进与
  /// crash dump 同一目录，文件名 `hang_watchdog.log`——两边硬钉同一确定路径）。
  static const String _relativePath = r'Fushi\crashdumps\hang_watchdog.log';

  /// Linux：相对用户缓存目录的子路径。native 端 `hang_watchdog.cc` 的
  /// `DefaultLogPath()` 用 `g_get_user_cache_dir()`：`XDG_CACHE_HOME` 非空就用它，
  /// 否则 `$HOME/.cache`（Flatpak 里两边同一进程环境，都落进
  /// `~/.var/app/app.fushi.reader/cache`）。
  static const String _linuxRelativePath = 'fushi/crashdumps/hang_watchdog.log';

  /// 解析日志文件（Windows / Linux）。所需环境变量缺失或其它平台返回 null。
  /// 生产调用方：[foldIntoErrorLog] 与启动期限（`startup_stall_deadline.dart`）。
  static File? resolveLogFile({
    bool isWindows = false,
    String? localAppData,
    bool isLinux = false,
    String? xdgCacheHome,
    String? home,
  }) {
    if (isWindows) {
      final String? base = localAppData;
      if (base == null || base.isEmpty) return null;
      return File('$base\\$_relativePath');
    }
    if (isLinux) {
      final String? cache = (xdgCacheHome != null && xdgCacheHome.isNotEmpty)
          ? xdgCacheHome
          : (home != null && home.isNotEmpty ? '$home/.cache' : null);
      if (cache == null) return null;
      return File('$cache/$_linuxRelativePath');
    }
    return null;
  }

  /// 当前进程的日志文件（按真实平台与环境变量）。
  static File? resolveCurrentLogFile() {
    final Map<String, String> env = Platform.environment;
    return resolveLogFile(
      isWindows: Platform.isWindows,
      localAppData: env['LOCALAPPDATA'],
      isLinux: Platform.isLinux,
      xdgCacheHome: env['XDG_CACHE_HOME'],
      home: env['HOME'],
    );
  }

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

  /// 纯逻辑：读 [file] 内容，非空则返回内容并清空文件；不存在 / 空 / 读失败返回 null。
  @visibleForTesting
  static String? readAndClear(File file) {
    if (!file.existsSync()) return null;
    String content;
    try {
      content = file.readAsStringSync().trim();
    } catch (_) {
      return null;
    }
    if (content.isEmpty) return null;
    try {
      file.writeAsStringSync('', flush: true);
    } catch (_) {
      // 清不掉就留着，下次启动再折入（会重复一次，可接受，不影响取证）。
    }
    return content;
  }

  /// `MainThread.hangRecovered` 的正文（按平台：Windows 的栈在 minidump 里，Linux 的
  /// 全线程栈直接写在记录里，随「发送给开发者」的错误日志一起走）。
  @visibleForTesting
  static String describeRecord(String content, {required bool isWindows}) {
    if (isWindows) {
      return '上次运行看门狗抓过全线程栈 dump（主线程停泵 ≥3 秒，或主线程在泵消息但 Dart 心跳静默 ≥10 秒，'
          '界面卡住 / 黑屏；或启动后主窗一直没显示，`startup:` 行写着卡在哪个启动阶段）——'
          '请在「诊断 → 崩溃转储」分享 hang-*.dmp：\n$content';
    }
    return '上次运行界面卡住过（GLib 主循环 ≥3 秒没应答，或主循环在转但 Dart 心跳静默 ≥10 秒），'
        '看门狗当时记下了全线程原生栈（下面就是，随错误日志发送给开发者即可）：\n$content';
  }

  /// 把上次运行的看门狗记录折进 [ErrorLogService]（Windows / Linux）。在
  /// [ErrorLogService.init] 之后调用。任何异常静默吞掉（不阻塞启动）。
  static Future<void> foldIntoErrorLog() async {
    try {
      final File? file = resolveCurrentLogFile();
      if (file == null) return;
      final String? content = readAndClear(file);
      if (content == null) return;
      // 走用户可见的 log（不是 logDiagnostic）：这条正是用户报「卡死」时最该复制给
      // 开发者的一行——Windows 指向诊断区里那份可分享的 hang dump，Linux 栈就在正文里。
      ErrorLogService.instance.log(
        'MainThread.hangRecovered',
        describeRecord(content, isWindows: Platform.isWindows),
      );
    } catch (e) {
      debugPrint('[HangWatchdogLog] foldIntoErrorLog failed: $e');
    }
  }
}
