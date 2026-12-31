import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/diagnostics/diag_channels.dart';

/// TODO-607 P0-3：定位 native runner 写出的 Windows minidump（崩溃转储）。
///
/// native 侧（`fushi/windows/runner/crash_dump.cpp` 的 `WriteDumpFilter`）在进程
/// 未捕获异常时，经 `SetUnhandledExceptionFilter` 把 minidump 写进应用自有目录
/// `%LOCALAPPDATA%\Fushi\crashdumps\`，文件名 `hibiki-<pid>-<tickcount>.dmp`
/// （文件名前缀是 native 侧沿用的历史前缀）
/// （两边硬钉同一确定路径，与 `wgc_capture.log` 同根，无 bundle id 推测）。
///
/// 纯 native 闪退（访问违例 / 栈溢出 / 跨线程 teardown 竞态）会绕过 Dart 的
/// `FlutterError.onError` / `runZonedGuarded` / `PlatformDispatcher.onError`，错误
/// 日志里一片空白——这些 `.dmp` 是定位此类崩溃的唯一二进制证据（cdb `!analyze -v`
/// 能解出崩溃帧偏移）。本类把它们暴露给「诊断区 → 崩溃转储」，用户即可一键打开
/// 目录 / 分享给开发者，不必再手动翻 `%LOCALAPPDATA%`。
///
/// 设计成纯函数（注入目录），与 `NativeEvidenceChannel.resolve`（`diag_channels.dart`）同一可测范式：
/// 列目录 + 解析路径都不绑死真实环境，便于在临时目录里单测。
class CrashDumpLocator {
  CrashDumpLocator._();

  /// dump 目录（native 端 `ResolveCrashDumpDirectory` 用同一常量——两边硬钉，无
  /// bundle id 推测），由 [resolveWindowsEvidencePath] 接到 `%LOCALAPPDATA%` 或测试根上。
  static const String _relativePath = r'Fushi\crashdumps';

  /// minidump 文件扩展名（小写，匹配不区分大小写）。
  static const String dumpExtension = '.dmp';

  /// 解析 crashdumps 目录（仅 Windows）。非 Windows、或 `LOCALAPPDATA` 缺失/为空
  /// 时返回 null（上层据此隐藏整个崩溃转储项）。
  ///
  /// 纯函数：参数由调用方注入（生产走 [currentPlatformDumpDirectory]），单测注入临时目录。
  @visibleForTesting
  static Directory? resolveDumpDirectory({
    required bool isWindows,
    required String? localAppData,
    required String? testRoot,
  }) {
    final String? path = resolveWindowsEvidencePath(
      _relativePath,
      isWindows: isWindows,
      localAppData: localAppData,
      testRoot: testRoot,
    );
    return path == null ? null : Directory(path);
  }

  /// 本进程的 crashdumps 目录（诊断页列表与「打开文件夹」共用）。
  static Directory? currentPlatformDumpDirectory() => resolveDumpDirectory(
    isWindows: Platform.isWindows,
    localAppData: Platform.environment['LOCALAPPDATA'],
    testRoot: Platform.environment[kNativeTestRootEnvironment],
  );

  /// 列出 [dir] 下的所有 `.dmp` 文件，按修改时间**降序**（最近的崩溃在前）。
  ///
  /// 目录不存在 / 读失败 / 无 dump 返回空列表（绝不抛——诊断 UI 不该因列目录失败
  /// 而崩）。纯文件操作，便于单测注入临时目录。
  @visibleForTesting
  static List<File> listDumps(Directory dir) {
    if (!dir.existsSync()) return <File>[];
    List<FileSystemEntity> entities;
    try {
      entities = dir.listSync(followLinks: false);
    } catch (_) {
      return <File>[];
    }
    final List<File> dumps = <File>[];
    for (final FileSystemEntity entity in entities) {
      if (entity is! File) continue;
      if (!entity.path.toLowerCase().endsWith(dumpExtension)) continue;
      dumps.add(entity);
    }
    dumps.sort((File a, File b) {
      DateTime aTime;
      DateTime bTime;
      try {
        aTime = a.statSync().modified;
      } catch (_) {
        aTime = DateTime.fromMillisecondsSinceEpoch(0);
      }
      try {
        bTime = b.statSync().modified;
      } catch (_) {
        bTime = DateTime.fromMillisecondsSinceEpoch(0);
      }
      return bTime.compareTo(aTime);
    });
    return dumps;
  }

  /// 便捷封装：用 [currentPlatformDumpDirectory] 解析并列出 dump。
  /// 非 Windows / 解析失败返回空列表。诊断区直接调它取列表。
  static List<File> listCurrentPlatformDumps() {
    final Directory? dir = currentPlatformDumpDirectory();
    if (dir == null) return <File>[];
    return listDumps(dir);
  }
}
