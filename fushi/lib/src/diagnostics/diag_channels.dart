// 原生证据通道登记表：native runner / 插件写在固定路径的取证文件，启动时读后清、按严重度
// 折进错误日志（随复制 / 分享 / 反馈上传带走）。
//
// 每一种原生证据（WGC 帧捕获生命周期、present 楔死、主线程停泵、代码完整性拦截……）只在
// [kNativeEvidenceChannels] 里登记一项：相对 `%LOCALAPPDATA%` 的路径（与 native 端硬钉
// 同一确定路径）、日志 source、折入的严重度和说明头。定位、读后清、折入只有这里一份，
// `main.dart` 启动时调一次 [foldNativeEvidence]。新增一种原生证据只加一项，不再复制一个
// `*Log` 类。
//
// 上次进程「怎么没的」（[PreviousExitLog]）不是单文件读后清，而是跨平台的退出判定，
// 不在这张表里；它读 Windows 崩溃摘要 / 会话结束文件时复用这里的 [resolveLocalAppDataFile]
// 与 [readAndClearTextFile]。

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 折进错误日志的哪一段。
enum DiagSeverity {
  /// 用户可见的错误（错误日志页计数、正文）：用户报问题时最该复制给开发者的那一行。
  error,

  /// 诊断 / 取证段（TODO-1083）：不计错误数，但随复制 / 分享 / 上传带走。
  diagnostic,
}

/// 一种原生证据文件。
@immutable
class NativeEvidenceChannel {
  const NativeEvidenceChannel({
    required this.id,
    required this.relativePath,
    required this.source,
    required this.severity,
    required this.header,
  });

  /// 登记表里的唯一名（测试 / 文档引用）。
  final String id;

  /// 相对 `%LOCALAPPDATA%` 的路径（反斜杠分隔，与 native 端写入路径逐字一致）。
  final String relativePath;

  /// 折入错误日志时的 source。
  final String source;

  final DiagSeverity severity;

  /// 折入时放在证据正文前的说明（一行，告诉读日志的人这段是什么、该看哪里）。
  final String header;

  /// 证据文件（仅 Windows；非 Windows / 没有 LOCALAPPDATA 返回 null）。
  File? resolve({required bool isWindows, required String? localAppData}) =>
      resolveLocalAppDataFile(
        relativePath,
        isWindows: isWindows,
        localAppData: localAppData,
      );

  /// 本进程所在平台的证据文件。
  File? resolveForPlatform() => resolve(
    isWindows: Platform.isWindows,
    localAppData: Platform.environment['LOCALAPPDATA'],
  );

  /// 折入错误日志的正文。
  String message(String content) => '$header\n$content';
}

/// BUG-209 / TODO-398：WGC（Windows.Graphics.Capture）帧捕获生命周期日志
/// （`packages/flutter_inappwebview_windows/windows/utils/wgc_log.cpp`，Release 也写）。
const NativeEvidenceChannel wgcCaptureChannel = NativeEvidenceChannel(
  id: 'wgc_capture',
  relativePath: r'Fushi\wgc_capture.log',
  source: 'WGC.captureLog',
  severity: DiagSeverity.diagnostic,
  header: '上次运行的 Windows WGC 帧捕获生命周期日志（BUG-209 取证）：',
);

/// BUG-772：present 楔死取证（runApp 后首帧始终没 rasterize，`PresentStallLog.appendStall`）。
const NativeEvidenceChannel presentStallChannel = NativeEvidenceChannel(
  id: 'present_stall',
  relativePath: r'Fushi\present_stall.log',
  source: 'PresentWatchdog.stall',
  severity: DiagSeverity.diagnostic,
  header: '上次运行 present 楔死取证（BUG-772，raster/present 管线未出首帧）：',
);

/// BUG-2588：主线程停泵看门狗（`fushi/windows/runner/hang_watchdog.cpp`）与启动期限
/// （`startup_stall_deadline.dart`）的记录，与 crash dump 同目录。走用户可见的错误段：
/// 这条正是用户报「卡死」时最该复制给开发者的一行，它指向诊断区里那份可分享的 hang dump。
const NativeEvidenceChannel hangWatchdogChannel = NativeEvidenceChannel(
  id: 'hang_watchdog',
  relativePath: r'Fushi\crashdumps\hang_watchdog.log',
  source: 'MainThread.hangRecovered',
  severity: DiagSeverity.error,
  header:
      '上次运行看门狗抓过全线程栈 dump（主线程停泵 ≥3 秒，或主线程在泵消息但 Dart 心跳静默 ≥10 秒，'
      '界面卡住 / 黑屏；或启动后主窗一直没显示，`startup:` 行写着卡在哪个启动阶段）——'
      '请在「诊断 → 崩溃转储」分享 hang-*.dmp：',
);

/// BUG-5484：runner 自动读出的智能应用控制 / WDAC 拦截记录
/// （`fushi/windows/runner/code_integrity_probe.cpp`）。
const NativeEvidenceChannel codeIntegrityChannel = NativeEvidenceChannel(
  id: 'code_integrity',
  relativePath: r'Fushi\crashdumps\code_integrity.log',
  source: 'CodeIntegrity.blocked',
  severity: DiagSeverity.error,
  header:
      'Windows 代码完整性 / 智能应用控制的状态与拦截记录（`blocked` 行点名被拦的 Fushi 文件；'
      '为 0 条时说明卡住与系统拦截无关）：',
);

/// 全部原生证据通道。启动时按此顺序折入。
const List<NativeEvidenceChannel> kNativeEvidenceChannels =
    <NativeEvidenceChannel>[
      wgcCaptureChannel,
      presentStallChannel,
      hangWatchdogChannel,
      codeIntegrityChannel,
    ];

/// `%LOCALAPPDATA%\<relative>`（仅 Windows；非 Windows / LOCALAPPDATA 缺失或为空返回 null）。
File? resolveLocalAppDataFile(
  String relative, {
  required bool isWindows,
  required String? localAppData,
}) {
  if (!isWindows || localAppData == null || localAppData.isEmpty) return null;
  return File('$localAppData\\$relative');
}

/// 读出并清空证据文件（滚动语义：下次启动不重复折入）。不存在 / 只有空白 / 读失败返回
/// null；清不掉就留着（下次启动会再折入一次，可接受，不影响取证）。native 端写的可能不是
/// 合法 UTF-8，按容错解码读。
String? readAndClearTextFile(File file) {
  final String content;
  try {
    if (!file.existsSync()) return null;
    content = utf8.decode(file.readAsBytesSync(), allowMalformed: true).trim();
  } on FileSystemException {
    return null;
  }
  if (content.isEmpty) return null;
  try {
    file.writeAsStringSync('', flush: true);
  } on FileSystemException {
    // 清不掉留着，下次启动再折入一次。
  }
  return content;
}

/// 把 [channel] 的证据（若有）读后清并折进 [sink]。返回是否折入了内容。
@visibleForTesting
bool foldNativeEvidenceChannel(
  NativeEvidenceChannel channel, {
  required bool isWindows,
  required String? localAppData,
  required ErrorLogService sink,
}) {
  final File? file = channel.resolve(
    isWindows: isWindows,
    localAppData: localAppData,
  );
  if (file == null) return false;
  final String? content = readAndClearTextFile(file);
  if (content == null) return false;
  switch (channel.severity) {
    case DiagSeverity.error:
      sink.log(channel.source, channel.message(content));
    case DiagSeverity.diagnostic:
      sink.logDiagnostic(channel.source, channel.message(content));
  }
  return true;
}

/// 启动时（[ErrorLogService.init] 之后）把上次运行留下的全部原生证据折进错误日志。
/// 每个通道独立：一个读失败不影响其余，任何异常都不阻塞启动。
Future<void> foldNativeEvidence() async {
  final bool isWindows = Platform.isWindows;
  if (!isWindows) return;
  final String? localAppData = Platform.environment['LOCALAPPDATA'];
  for (final NativeEvidenceChannel channel in kNativeEvidenceChannels) {
    try {
      foldNativeEvidenceChannel(
        channel,
        isWindows: isWindows,
        localAppData: localAppData,
        sink: ErrorLogService.instance,
      );
    } catch (e) {
      debugPrint('[foldNativeEvidence] ${channel.id} failed: $e');
    }
  }
}
