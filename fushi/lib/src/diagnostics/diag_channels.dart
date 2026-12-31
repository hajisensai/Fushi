// 原生证据通道登记表：native runner / 插件写在固定路径的取证文件，启动时读后清、按严重度
// 折进错误日志（随复制 / 分享 / 反馈上传带走）。
//
// 每一种原生证据（WGC 帧捕获生命周期、present 楔死、主线程停泵、代码完整性拦截……）只在
// [kNativeEvidenceChannels] 里登记一项：相对 `%LOCALAPPDATA%` 的路径（与 native 端硬钉
// 同一确定路径；Linux runner 也写的再登记相对用户缓存目录的路径）、日志 source、折入的
// 严重度和说明头。定位、读后清、折入只有这里一份，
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
    this.linuxCacheRelativePath,
    this.linuxHeader,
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

  /// Linux runner 写的同一种证据：相对用户缓存目录（native `g_get_user_cache_dir()`：
  /// `XDG_CACHE_HOME` 非空就用它，否则 `$HOME/.cache`；Flatpak 里两边同一进程环境）的
  /// 路径（正斜杠分隔）。null = Linux 上没有这种证据。
  final String? linuxCacheRelativePath;

  /// Linux 上折入时的说明头（证据形状与 Windows 不同时才给）；null 用 [header]。
  final String? linuxHeader;

  /// 证据文件：Windows 在 `%LOCALAPPDATA%` 下；Linux 在用户缓存目录下（只对登记了
  /// [linuxCacheRelativePath] 的证据）。其它平台 / 所需环境变量缺失返回 null。
  File? resolve({
    required bool isWindows,
    required String? localAppData,
    String? testRoot,
    bool isLinux = false,
    String? xdgCacheHome,
    String? home,
  }) {
    if (isWindows) {
      return resolveLocalAppDataFile(
        relativePath,
        isWindows: true,
        localAppData: localAppData,
        testRoot: testRoot,
      );
    }
    final String? linuxRelative = linuxCacheRelativePath;
    if (!isLinux || linuxRelative == null) return null;
    return resolveLinuxUserCacheFile(
      linuxRelative,
      xdgCacheHome: xdgCacheHome,
      home: home,
    );
  }

  /// 本进程所在平台的证据文件。
  File? resolveForPlatform() {
    final Map<String, String> env = Platform.environment;
    return resolve(
      isWindows: Platform.isWindows,
      localAppData: env['LOCALAPPDATA'],
      testRoot: env[kNativeTestRootEnvironment],
      isLinux: Platform.isLinux,
      xdgCacheHome: env['XDG_CACHE_HOME'],
      home: env['HOME'],
    );
  }

  /// 折入错误日志的正文（[isLinux] 时用 [linuxHeader]，没给就用 [header]）。
  String message(String content, {bool isLinux = false}) =>
      '${isLinux ? linuxHeader ?? header : header}\n$content';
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
///
/// Linux runner 的同名看门狗（`fushi/linux/runner/hang_watchdog.cc`，BUG-5625）写进用户缓存
/// 目录；Linux 没有 minidump，全线程原生栈直接写在记录里，随错误日志一起走。
const NativeEvidenceChannel hangWatchdogChannel = NativeEvidenceChannel(
  id: 'hang_watchdog',
  relativePath: r'Fushi\crashdumps\hang_watchdog.log',
  linuxCacheRelativePath: 'fushi/crashdumps/hang_watchdog.log',
  linuxHeader:
      '上次运行界面卡住过（GLib 主循环 ≥3 秒没应答，或主循环在转但 Dart 心跳静默 ≥10 秒），'
      '看门狗当时记下了全线程原生栈（下面就是，随错误日志发送给开发者即可）：',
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

/// native 端认的测试根环境变量（`crash_dump.cpp` / `wgc_log.cpp` 的 `GetEnvironmentVariableW`）。
/// 只认环境变量：native 看不到同名 dart-define，只用 dart-define 隔离时它仍写在
/// `%LOCALAPPDATA%` 下，读取端也得去那里找。
const String kNativeTestRootEnvironment = 'FUSHI_TEST_ROOT';

/// Windows 原生证据（文件或目录）的路径。[relative] 以 `Fushi\` 开头。与 native 写入端同一
/// 判据：设了测试根（[testRoot]，[kNativeTestRootEnvironment] 的值）时是
/// `<测试根>\logs\native\<Fushi 之下的部分>`，否则是 `%LOCALAPPDATA%\<relative>`。
/// 非 Windows、或两个根都没有时返回 null。
///
/// 读取端必须跟着写入端走：读完要清空，只看 `%LOCALAPPDATA%` 会让测试实例读走并清掉
/// 安装版的证据，自己的反而读不到（BUG-6905）。
String? resolveWindowsEvidencePath(
  String relative, {
  required bool isWindows,
  required String? localAppData,
  required String? testRoot,
}) {
  assert(relative.startsWith(_kWindowsEvidencePrefix), relative);
  if (!isWindows) return null;
  if (testRoot != null && testRoot.isNotEmpty) {
    return '$testRoot\\logs\\native\\'
        '${relative.substring(_kWindowsEvidencePrefix.length)}';
  }
  if (localAppData == null || localAppData.isEmpty) return null;
  return '$localAppData\\$relative';
}

const String _kWindowsEvidencePrefix = r'Fushi\';

/// [resolveWindowsEvidencePath] 的文件形式。
File? resolveLocalAppDataFile(
  String relative, {
  required bool isWindows,
  required String? localAppData,
  required String? testRoot,
}) {
  final String? path = resolveWindowsEvidencePath(
    relative,
    isWindows: isWindows,
    localAppData: localAppData,
    testRoot: testRoot,
  );
  return path == null ? null : File(path);
}

/// Linux 用户缓存目录，与 native `g_get_user_cache_dir()` 同一判定：`XDG_CACHE_HOME`
/// 非空就用它，否则 `$HOME/.cache`；两个都没有返回 null。
String? resolveLinuxUserCacheDir({
  required String? xdgCacheHome,
  required String? home,
}) {
  if (xdgCacheHome != null && xdgCacheHome.isNotEmpty) return xdgCacheHome;
  if (home != null && home.isNotEmpty) return '$home/.cache';
  return null;
}

/// `<Linux 用户缓存目录>/<relative>`（与 [resolveLocalAppDataFile] 对称：证据文件在 OS 的
/// 用户缓存目录里，是 native runner 写的，不在 Fushi 数据根下，不属于存储区域登记表；
/// 缓存目录缺失返回 null）。
File? resolveLinuxUserCacheFile(
  String relative, {
  required String? xdgCacheHome,
  required String? home,
}) {
  final String? base = resolveLinuxUserCacheDir(
    xdgCacheHome: xdgCacheHome,
    home: home,
  );
  return base == null ? null : File('$base/$relative');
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
  String? testRoot,
  required ErrorLogService sink,
  bool isLinux = false,
  String? xdgCacheHome,
  String? home,
}) {
  final File? file = channel.resolve(
    isWindows: isWindows,
    localAppData: localAppData,
    testRoot: testRoot,
    isLinux: isLinux,
    xdgCacheHome: xdgCacheHome,
    home: home,
  );
  if (file == null) return false;
  final String? content = readAndClearTextFile(file);
  if (content == null) return false;
  final String message = channel.message(content, isLinux: isLinux);
  switch (channel.severity) {
    case DiagSeverity.error:
      sink.log(channel.source, message);
    case DiagSeverity.diagnostic:
      sink.logDiagnostic(channel.source, message);
  }
  return true;
}

/// 启动时（[ErrorLogService.init] 之后）把上次运行留下的全部原生证据折进错误日志。
/// 每个通道独立：一个读失败不影响其余，任何异常都不阻塞启动。
Future<void> foldNativeEvidence() async {
  final bool isWindows = Platform.isWindows;
  final bool isLinux = Platform.isLinux;
  if (!isWindows && !isLinux) return;
  final Map<String, String> env = Platform.environment;
  for (final NativeEvidenceChannel channel in kNativeEvidenceChannels) {
    try {
      foldNativeEvidenceChannel(
        channel,
        isWindows: isWindows,
        localAppData: env['LOCALAPPDATA'],
        testRoot: env[kNativeTestRootEnvironment],
        isLinux: isLinux,
        xdgCacheHome: env['XDG_CACHE_HOME'],
        home: env['HOME'],
        sink: ErrorLogService.instance,
      );
    } catch (e) {
      debugPrint('[foldNativeEvidence] ${channel.id} failed: $e');
    }
  }
}
