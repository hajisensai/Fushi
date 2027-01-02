// 上次进程「怎么没的」取证：启动时把各平台留下的原生退出 / 崩溃记录摘要折进
// [ErrorLogService]（`log` 落盘，随反馈日志上传）。
//
// 为什么要它：分诊里约一半闪退反馈卡在「Dart 日志无栈」——进程在原生侧崩溃、被系统
// 按内存杀掉、或在裸 Java 线程上抛了未捕获异常时，Dart 的 `FlutterError.onError` /
// `runZonedGuarded` 一概接不到，错误日志里只剩下一次冷启动。这里把系统本来就记着的
// 证据读回来：
//
// - 全平台：本模块自己的会话标记（`session_marker.json`）。启动时写入、每次生命周期
//   变化同步覆写、正常退出（`exitApp` / `detached`）时标 clean；下次启动发现上次没
//   标 clean，就记一条「上次未正常退出」+ 最后的生命周期状态与内存压力时刻——API < 30
//   的 Android（没有 ApplicationExitInfo）靠的就是它。Windows 上按程序路径各用一份
//   （[windowsSessionMarkerFileName]）。标记里还滚动保留最近几次内存采样
//   （[PreviousExitLog.startMemorySampling]：进程 RSS + 各子系统探针），不在任何长活动
//   里的前台内存耗尽闪退（BUG-4075 `Eg5thU2wox`）也留得下崩前的内存曲线。
// - Android 11+：`ActivityManager.getHistoricalProcessExitReasons`（原生
//   `ProcessExitChannel.java`）：reason / description / importance / pss / rss / 时间，
//   native crash 与 ANR 附 trace 摘要；Java 层崩溃（`CRASH`）系统不给 trace，由原生
//   `JavaCrashCapture` 的链式未捕获异常处理器落盘、按 pid + 时间窗并进同一个 trace 字段；
//   外加进程级 `onTrimMemory` 级别记录，与主进程按 pid 记的界面可见性切换（判前台服务
//   进程死时界面在不在屏幕上）。
// - Windows：`crash_dump.cpp` 的未处理异常过滤器在写 minidump 的同时追加一行
//   `crash_summary.log`（异常码、模块+偏移、线程、x64 栈前若干帧）。不上传 minidump。
//   过滤器接不到的死法（`__fastfail` / 堆损坏 / 栈溢出）与卡死被结束，从「应用程序」
//   事件日志按 pid 读 Windows 错误报告（Application Error 1000 / Application Hang 1002）。
// - macOS：`~/Library/Logs/DiagnosticReports/<进程名>-*.ips`（系统崩溃报告）。
// - iOS：MetricKit `MXCrashDiagnostic`（`AppDelegate.swift` 订阅，JSON 落
//   `<ApplicationSupport>/logs/metrickit/`，即诊断目录下的 `metrickit/`）。
//
// 隐私：所有摘要都过 [redactExitReportPaths]，把路径里的用户名换成 `<user>`；不带
// 完整 dump / 完整 tombstone，只带有限长度的摘要。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:fushi/src/diagnostics/diag_channels.dart';
import 'package:fushi/src/utils/misc/build_version.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/held_marker_file.dart';
import 'package:fushi_launch_presence/fushi_launch_presence.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_platform/fushi_channels.dart';

/// 日志 source 标签（不是 i18n key）。
const String kPreviousExitUncleanSource = 'Process.previousExitUnclean';
const String kAndroidExitInfoSource = 'Process.androidExitInfo';
const String kAndroidTrimMemorySource = 'Process.androidTrimMemory';
const String kWindowsCrashSummarySource = 'Process.windowsCrashSummary';
const String kMacCrashReportSource = 'Process.macCrashReport';
const String kIosCrashDiagnosticSource = 'Process.iosCrashDiagnostic';
const String kMemoryPressureSource = 'Process.memoryPressure';

/// 单条摘要的字符上限（摘要不是原文，够定位即可）。
const int kExitSummaryMaxChars = 4000;

/// 首次启用时只回看这么久以内的系统记录，免得把几个月前的旧崩溃全倒进日志。
const Duration kExitReportLookback = Duration(days: 7);

/// 单次启动最多折入的系统崩溃记录条数（每个来源）。
const int kExitReportMaxPerSource = 5;

/// 把路径里的用户名脱敏：`C:\Users\<名>`、`/Users/<名>`、`/home/<名>` → `<user>`。
String redactExitReportPaths(String text) => text
    .replaceAllMapped(
      RegExp(r'([A-Za-z]:[\\/]+Users[\\/]+)[^\\/\s"]+', caseSensitive: false),
      (Match m) => '${m.group(1)}<user>',
    )
    .replaceAllMapped(
      RegExp(r'(/(?:Users|home)/)[^/\s"]+'),
      (Match m) => '${m.group(1)}<user>',
    );

String _cap(String text, [int max = kExitSummaryMaxChars]) => text.length <= max
    ? text
    : '${text.substring(0, max)}…[truncated ${text.length - max} chars]';

String _iso(int ms) =>
    DateTime.fromMillisecondsSinceEpoch(ms).toIso8601String();

/// 上次进程「怎么没的」的分类（[classifyPreviousExit] 的结论）。声明顺序就是优先级：
/// 同一次启动收到多份证据时取最靠前的那种——平台给的明确原因（崩溃 / ANR / 内存 /
/// 用户强停）压过会话标记的推断（[unexpected] / [backgroundReclaim]）。
enum PreviousExitKind {
  /// 原生层崩溃：Android `CRASH_NATIVE`、Windows 未处理异常（`crash_summary.log`）
  /// 或 Windows 错误报告 Application Error 1000。
  nativeCrash,

  /// 崩溃：Android `CRASH` / `INITIALIZATION_FAILURE`、macOS `.ips`、iOS MetricKit。
  crash,

  /// 应用无响应被结束（Android `ANR`、Windows 错误报告 Application Hang 1002）。
  anr,

  /// 被系统按内存 / 资源回收（Android `LOW_MEMORY` / `EXCESSIVE_RESOURCE_USAGE`）。
  memoryKill,

  /// 用户主动强停（Android `USER_REQUESTED` / `USER_STOPPED`：设置里强行停止等）。
  userStopped,

  /// 被厂商系统按应用结束：ColorOS / OxygenOS / realme UI 的 `o-stop`（Android 记成
  /// `OTHER` +「`stop <包名> due to o-stop(<码>)`」，OPlus 框架主动停应用——划掉最近任务、
  /// 一键清理、后台 / 耗电管理），MIUI / HyperOS 的 `SwipeUpClean`（`OTHER` +
  /// 「`SwipeUpClean`」，在最近任务里上划清掉应用；「`OneKeyClean`」，一键清理 / 全部清除），
  /// MIUI / HyperOS 熄屏耗电检查（`OTHER` +
  /// 「`ScreenOffCPUCheckKill over … used … (…%) threshold …`」）。平台给了明确原因，不是
  /// 闪退；真崩溃 / ANR 系统另记 `CRASH*` / `ANR`。否则用户每在最近任务里划掉一次（死时界面
  /// 还在最上层、importance=100，或在跑前台服务、importance=125），下次启动都弹「意外退出」
  /// （反馈 HqhXJvwgq3 / lN8b_hBgKD / PojVLNyNtZ）。耗电检查杀进程说明熄屏时真的在吃 CPU，那条记录按
  /// [androidExitSevere] 落进用户可见的错误日志，不因为不弹闪退报告就藏起来（反馈
  /// Z9FwhY9377）。
  vendorStopped,

  /// 权限变更时被系统按 uid 结束（Android `PERMISSION_CHANGE`：撤销运行时权限；或
  /// `OTHER` + AOSP 框架描述 `[KILL UID] <OP> changed.`：在系统设置里改「所有文件访问
  /// 权限」等 appop；或 `OTHER` + 厂商形态 `[KILL UID] Permission related app op changed`：
  /// OnePlus ColorOS 15 改应用权限时记的，反馈 4u4HnlOcv2）。平台给了明确原因、是系统对用户操作的标准反应，不是闪退——否则
  /// 用户每改一次权限，下次启动都弹「意外退出」（反馈 DyamYE6bPL / g8AEGUyQBU）。
  permissionChanged,

  /// 被系统安全组件当成恶意软件按 uid 结束（Android `OTHER` + 描述整串是
  /// `[KILL UID] malware`：Play Protect 或厂商「设备保护」类组件扫描后杀进程；这串不是
  /// AOSP 框架写的，具体是哪家拿不到）。不是应用内崩溃（没有 Java / Dart / 原生栈），
  /// 上报只会进闪退队列当噪音（反馈 5wMNgObn0U，三星 SM-S9180，启动约 2.7 s 被杀）。
  /// 不弹闪退报告，改在首页出来后提示用户去安全设置里放行
  /// （[offerSecurityKillNoticeAfterStartup]）。
  securityKilled,

  /// 安装新版本时被系统停掉（Android `PACKAGE_UPDATED`：`installPackageLI`，自动更新 /
  /// 覆盖安装）。平台给了明确原因，压过会话标记的「停在前台时没了」——否则每次应用内
  /// 更新装完都弹一次「意外退出」（反馈 8z1tk0jEna / U_gWy3lDbx / jmgMk1gHG2）。
  appUpdated,

  /// 系统结束了会话（Windows 关机 / 注销 / 重启安装更新，或 Restart Manager 关应用）：
  /// runner 收到 `WM_ENDSESSION` 时同步写 `session_end.log`，pid 与上次会话对得上。
  /// 系统发起的终止，不是闪退。
  systemSessionEnd,

  /// 退出意图已在退出链**第一步**同步落盘（关窗 / ⌘Q / 托盘退出 / 更新交接 / 重启），
  /// 链跑到一半进程没了：被安装器强杀、被系统结束、或退出期原生死亡但没留证据。不是
  /// 「停在前台时没了」，不上报；卡在哪一步写进诊断段，用来追「关闭慢」。真有原生崩溃
  /// 摘要时 [nativeCrash] 按优先级压过它，照常上报。
  exitInterrupted,

  /// 停在前台时没了、平台没给原因（会话标记推断，疑似闪退 / 卡死后被强杀）。
  unexpected,

  /// 停在后台时没了、平台没给原因（多半是系统回收；iOS / Android 划掉后台也在这里）。
  backgroundReclaim;

  /// 这种退出值得问用户要不要把日志发给开发者。内存回收只在发生在前台时算（用户眼里
  /// 就是闪退，且多半是 Fushi 自己吃内存）；用户强停与后台回收不算。前后台按
  /// [androidDiedInForeground]：前台服务（125）只在会话标记也说界面在前台时算前台。
  bool worthReporting({required bool foreground}) => switch (this) {
    nativeCrash || crash || anr || unexpected => true,
    memoryKill => foreground,
    userStopped ||
    vendorStopped ||
    permissionChanged ||
    securityKilled ||
    appUpdated ||
    systemSessionEnd ||
    exitInterrupted ||
    backgroundReclaim => false,
  };
}

/// 一条要折进错误日志的摘要。[severe] 为 true 走 `log`（落盘、用户可见），否则走
/// `logDiagnostic`（本次运行的诊断段，同样随反馈上传）。
///
/// [kind] 非空 = 这条证据说明了上次进程怎么没的（[classifyPreviousExit] 据此判定）；
/// 内存 trim 记录、活动面包屑这类旁证为 null。
@immutable
class ExitReportEntry {
  const ExitReportEntry(
    this.source,
    this.text, {
    required this.severe,
    this.kind,
    this.foreground = true,
    this.duringStartup = false,
    this.atMs,
    this.pid,
    this.aliveAtMs,
  });

  final String source;
  final String text;
  final bool severe;
  final PreviousExitKind? kind;

  /// 没的时候在不在前台（平台没说时按 true：崩溃本身不看前后台）。
  final bool foreground;

  /// 上次进程死在启动初始化完成之前（会话标记推断）。
  final bool duringStartup;

  /// 证据里的退出时刻（毫秒）；拿不到为 null。
  final int? atMs;

  /// 这条证据说的是哪个进程；平台没给 pid 的证据为 null。
  final int? pid;

  /// 这条证据说明 [pid] 那个进程在这一刻还活着（会话标记最后一次记生命周期的时刻）。
  /// 为 null 的带 [pid] 证据是「死亡记录」，[atMs] 是死的时刻。[classifyPreviousExit]
  /// 据此把「同一进程之后还活着」的死亡记录排除出判定（厂商告警转储，反馈 632O8xFQSV）。
  final int? aliveAtMs;
}

// ───────────────────────── 会话标记（全平台） ─────────────────────────

/// 上次会话标记里读出来的状态。
@immutable
class PreviousSession {
  const PreviousSession({
    required this.pid,
    required this.startedAt,
    required this.version,
    required this.lifecycle,
    required this.lifecycleAt,
    required this.clean,
    this.initialised = true,
    this.awaitingCrashReportDecision = false,
    this.memoryPressureAt,
    this.memoryPressureCount = 0,
    this.exitReason,
    this.exitStage,
    this.terminatedBy,
    this.launchDetail,
    this.memorySamples = const <String>[],
  });

  final int pid;

  /// 上次进程最近几次内存采样（旧→新，[SessionMarker.recordMemorySample]）；旧版标记没有为空。
  final List<String> memorySamples;

  /// 启动时原生给的界面取证（[LaunchPresence.detail]）；平台没回答为 null。
  final String? launchDetail;

  /// 上次进程在退出链第一步写下的退出意图（`windowClose` / `updateHandoff` /
  /// `restart`…，[SessionMarker.recordExitRequested]）；没发起过退出为 null。
  final String? exitReason;

  /// 退出链最后进入的阶段（并行阶段为在飞步骤的 `+` 连接）；没发起过退出为 null。
  final String? exitStage;

  /// 标 clean 时由谁结束的进程（`exitApp` / `exitWatchdog` / `updateHandoff`…）。
  final String? terminatedBy;
  final int startedAt;
  final String version;
  final String lifecycle;
  final int lifecycleAt;
  final bool clean;

  /// 上次进程走到过「初始化完成、首页出来」（[SessionMarker.recordInitialised]）。旧版本
  /// 写的标记没有这个字段，按 true 处理（不知道就不当成启动即闪退）。
  final bool initialised;

  /// 上次进程没的时候停在启动前的闪退报告提示上、等用户选择
  /// （[SessionMarker.recordAwaitingCrashReportDecision]）：那时初始化还没开始跑，
  /// 没了多半是用户直接关掉 / 杀掉了 app，不是又一次启动即闪退。
  final bool awaitingCrashReportDecision;
  final int? memoryPressureAt;
  final int memoryPressureCount;

  /// 最后停在前台（resumed / inactive / 还在启动）时没了——比后台被回收可疑得多。
  ///
  /// [kSessionLifecycleHeadless]（原生说这次启动没有界面、之后也从没上过屏）不算前台：
  /// 用户根本没看见它，进程在后台被回收不是闪退（BUG-4072）。
  bool get diedInForeground =>
      lifecycle == 'resumed' ||
      lifecycle == 'inactive' ||
      lifecycle == 'launching';

  static PreviousSession? tryParse(String raw) {
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      int asInt(Object? v) => v is int ? v : 0;
      String? asString(Object? v) => v is String && v.isNotEmpty ? v : null;
      return PreviousSession(
        pid: asInt(decoded['pid']),
        startedAt: asInt(decoded['startedAt']),
        version: '${decoded['version'] ?? ''}',
        lifecycle: '${decoded['lifecycle'] ?? 'unknown'}',
        lifecycleAt: asInt(decoded['lifecycleAt']),
        clean: decoded['clean'] == true,
        initialised: decoded['initialised'] != false,
        awaitingCrashReportDecision:
            decoded['awaitingCrashReportDecision'] == true,
        memoryPressureAt: decoded['memoryPressureAt'] is int
            ? decoded['memoryPressureAt'] as int
            : null,
        memoryPressureCount: asInt(decoded['memoryPressureCount']),
        exitReason: asString(decoded['exitReason']),
        exitStage: asString(decoded['exitStage']),
        terminatedBy: asString(decoded['terminatedBy']),
        launchDetail: asString(decoded['launchDetail']),
        memorySamples: <String>[
          if (decoded['memorySamples'] case final List<Object?> samples)
            for (final Object? s in samples)
              if (s is String && s.isNotEmpty) s,
        ],
      );
    } on FormatException {
      return null;
    }
  }
}

/// 会话标记的生命周期初值：原生说这次引擎**没有界面**（Android 无 Activity 附着——
/// audio_service 被系统媒体续播 / 媒体键 / 车机拉起；iOS 后台拉起）。收到第一个真实
/// 生命周期（界面接上来）就被覆盖。见 [PreviousSession.diedInForeground]、BUG-4072。
const String kSessionLifecycleHeadless = 'headless';

/// 会话标记里滚动保留的内存采样次数：按 [kMemorySampleInterval] 约覆盖崩前 3 分钟。
const int kSessionMemorySampleCount = 6;

/// 内存采样间隔。
const Duration kMemorySampleInterval = Duration(seconds: 30);

/// 会话标记文件：每次状态变化**同步**整份原地覆写（[HeldMarkerFile]，句柄常驻），写进内核页缓存后进程下一刻被杀
/// 也不丢。
///
/// 诊断标记（会话标记、活动 / 查词 / 导入 / 启动步进面包屑、致命错误同步追加）的落盘语义
/// （BUG-4943，反馈 OU6bZvpCd0）：**同步 `write` 进内核页缓存，不 fsync**。这些标记要防的是「进程下一刻没了」——Dart 接不到的原生崩溃、SIGKILL、系统回收、
/// 看门狗强杀。进程死不丢页缓存：`write(2)` 返回后数据归内核，进程怎么死都会照常回写。
/// fsync 只多防「整机掉电 / 内核崩溃」，而那种情况下「上次怎么没的」本来就判不准。
/// 代价却落在主线程上：Flutter 3.29 起 Android 的 UI isolate 跑在平台主线程，低端机
/// IO 拥塞时一次 fsync 能卡几秒，每 30 秒的内存采样、每次生命周期 / 内存压力都同步
/// fsync 会话标记，被系统判 ANR（主线程 state=D 停在 `libc fsync`）。所以这些标记一律
/// 只同步写、不带 `flush: true`；守卫见 `test/diagnostics/diagnostic_marker_no_fsync_guard_test.dart`。
class SessionMarker {
  SessionMarker(this.file, {required this.pid, required this.version})
    : _held = HeldMarkerFile(file);

  final File file;
  final HeldMarkerFile _held;
  final int pid;
  final String version;

  int _startedAt = 0;
  String _lifecycle = 'launching';
  int _lifecycleAt = 0;
  bool _clean = false;
  bool _initialised = false;
  bool _awaitingCrashReportDecision = false;
  int? _memoryPressureAt;
  int _memoryPressureCount = 0;
  String? _exitReason;
  String? _exitStage;
  String? _terminatedBy;
  String? _launchDetail;
  final List<String> _memorySamples = <String>[];

  /// 读出上次会话（没有 / 损坏返回 null），然后写入本次会话的初始标记。
  ///
  /// [launch]：原生对本次启动有没有界面的回答；`hasUi == false` 时初值记
  /// [kSessionLifecycleHeadless]，否则（含不知道）记 `launching`。
  PreviousSession? start({required int nowMs, LaunchPresence? launch}) {
    PreviousSession? previous;
    try {
      if (file.existsSync()) {
        previous = PreviousSession.tryParse(file.readAsStringSync());
      }
    } on FileSystemException {
      previous = null;
    }
    _startedAt = nowMs;
    _lifecycle = launch?.hasUi == false
        ? kSessionLifecycleHeadless
        : 'launching';
    _lifecycleAt = nowMs;
    _launchDetail = launch == null || launch.detail.isEmpty
        ? null
        : launch.detail;
    _write();
    return previous;
  }

  /// 记一次生命周期变化。
  ///
  /// 无界面会话（[kSessionLifecycleHeadless]）只在收到 `resumed`（界面真的到了屏幕上、
  /// 用户能看见）时才升级为普通前台状态：iOS 后台拉起时引擎的初始生命周期就是
  /// `inactive`，[PreviousExitLog.foldIntoErrorLog] 补记它会把 headless 覆盖成「算前台」的
  /// `inactive`，之后在后台被回收就被判成「启动即闪退」（反馈 1jhwtJQIZq、BUG-4265）。
  /// `detached` 照常标 clean。
  void recordLifecycle(String state, {required int nowMs}) {
    if (state == 'detached') _clean = true;
    if (_lifecycle != kSessionLifecycleHeadless || state == 'resumed') {
      _lifecycle = state;
      _lifecycleAt = nowMs;
    } else if (state != 'detached') {
      return;
    }
    _write();
  }

  /// 本次启动初始化完成（首页出来了）：之后再没了就不算「启动即闪退」。
  void recordInitialised() {
    if (_initialised) return;
    _initialised = true;
    _write();
  }

  /// 启动前的闪退报告提示出现（true）/ 用户选完（false）。停在提示上没了 = 用户结束。
  void recordAwaitingCrashReportDecision(bool awaiting) {
    if (_awaitingCrashReportDecision == awaiting) return;
    _awaitingCrashReportDecision = awaiting;
    _write();
  }

  void recordMemoryPressure({required int nowMs}) {
    _memoryPressureAt = nowMs;
    _memoryPressureCount++;
    _write();
  }

  /// 记一次内存采样（[PreviousExitLog.startMemorySampling]）：只留最近
  /// [kSessionMemorySampleCount] 次，整份标记照常同步覆写。
  void recordMemorySample(String sample) {
    _memorySamples.add(sample);
    while (_memorySamples.length > kSessionMemorySampleCount) {
      _memorySamples.removeAt(0);
    }
    _write();
  }

  /// 退出意图：退出链的**第一步**、在任何 await 之前同步调用。此后进程不论怎么没的
  /// （看门狗、安装器强杀、系统结束会话），下次启动都不会再判成「停在前台时没了」。
  /// 只记第一次的原因（链尾的 `exitApp` 再调一次是 no-op）。
  void recordExitRequested(String reason) {
    if (_exitReason != null) return;
    _exitReason = reason;
    _exitStage = 'requested';
    _write();
  }

  /// 退出链进入新阶段（没发起过退出时忽略）。
  void recordExitStage(String stage) {
    if (_exitReason == null || _exitStage == stage) return;
    _exitStage = stage;
    _write();
  }

  /// 进程马上就要被有意结束：标 clean。[terminatedBy] 记由谁结束（看门狗强杀也是有意的
  /// 结束，但下次启动会据此记一条「关闭超预算」诊断）。
  void markCleanExit({required int nowMs, String? terminatedBy}) {
    _clean = true;
    _lifecycle = 'exit';
    _lifecycleAt = nowMs;
    _terminatedBy = terminatedBy;
    _write();
  }

  void _write() {
    try {
      _held.write(
        jsonEncode(<String, Object?>{
          'pid': pid,
          'startedAt': _startedAt,
          'version': version,
          'lifecycle': _lifecycle,
          'lifecycleAt': _lifecycleAt,
          'clean': _clean,
          'initialised': _initialised,
          'awaitingCrashReportDecision': _awaitingCrashReportDecision,
          'memoryPressureAt': _memoryPressureAt,
          'memoryPressureCount': _memoryPressureCount,
          'exitReason': _exitReason,
          'exitStage': _exitStage,
          'terminatedBy': _terminatedBy,
          'launchDetail': _launchDetail,
          if (_memorySamples.isNotEmpty) 'memorySamples': _memorySamples,
        }),
        // 不 fsync（BUG-4943）：进程死不丢页缓存，见 [SessionMarker] 文档。
      );
    } on FileSystemException catch (e) {
      debugPrint('[PreviousExitLog] session marker write failed: $e');
    }
  }
}

/// Windows 程序路径的比对形式：不分大小写、不分正反斜杠。
String _normalizeWindowsExePath(String path) =>
    path.trim().replaceAll('/', r'\').toLowerCase();

/// [exePath] 这份程序自己的会话标记文件名（BUG-6905）。没用测试根隔离的开发构建与安装版
/// 共用同一个诊断目录，标记共用一份时，后启动的那份会把别人的会话当成自己的「上次进程」：
/// 开发构建崩了，安装版报闪退。「上次怎么没的」其余证据（事件日志、会话结束记录）都按标记里
/// 的 pid 认领，标记分开了它们也就跟着分开。
///
/// 只有 Windows 这样分：macOS 的 App Translocation、Linux 的 AppImage 每次启动路径都不同，
/// 按路径分会找不到自己的上次会话。文件名只带路径的哈希（路径含用户名）。
String windowsSessionMarkerFileName(String exePath) {
  final String digest = sha256
      .convert(utf8.encode(_normalizeWindowsExePath(exePath)))
      .toString();
  return 'session_marker_${digest.substring(0, 16)}.json';
}

/// 旧版各份程序共用的 [shared] 改名成这份程序自己的 [own]：升级后第一次启动仍判得出升级前
/// 那次是怎么没的。旧标记里没有写是哪份程序，改名保证它只被认领一次；已经有自己的标记时不碰
/// （旧版程序可能还在用它）。
void _adoptSharedSessionMarker({required File shared, required File own}) {
  try {
    if (own.existsSync() || !shared.existsSync()) return;
    shared.renameSync(own.path);
  } on FileSystemException catch (e) {
    debugPrint('[PreviousExitLog] adopt shared session marker failed: $e');
  }
}

/// 上次会话没标 clean 时的摘要；标了 clean / 没有上次会话返回 null。
///
/// [androidImportanceAtDeath]：Android `ApplicationExitInfo` 里**同一 pid**（会话标记那个
/// 进程）死时的重要性。它是平台记下的事实，压过标记按生命周期推断的前后台：标记停在
/// `launching` / `inactive` 不等于用户看着——无界面启动的引擎（媒体按键 / 系统媒体续播
/// 拉起的 audio_service 引擎）从来收不到生命周期，进入后台的瞬间被厂商后台管理杀掉时
/// 标记也还停在 `inactive`（崩溃分诊 e1_jaKAeiF：`o-stop(40)` importance=400）。
///
/// [androidUiVisibleAtDeath]：同一进程死前界面可不可见的原生证据
/// （[androidSessionUiVisibleAtDeath]），按 [androidDiedInForeground] 的次序压过标记推断。
///
/// [currentVersion]：本次进程的版本（与标记里的 [PreviousSession.version] 同一来源）。
/// 两边都已知且不同 = 上次进程之后装了新版本：iOS（TestFlight / App Store）与 macOS
/// 装新版时由系统结束旧进程，平台不留原因（没有 Android `PACKAGE_UPDATED` 那样的记录），
/// 标记只会停在 resumed，按「停在前台时没了」会每次更新都误报一次闪退（反馈
/// QL5TsHwY78）。这时归 [PreviousExitKind.appUpdated]；真有崩溃证据（MetricKit、`.ips`、
/// Android `CRASH*`）时 [classifyPreviousExit] 按优先级照常压过它。
ExitReportEntry? describeUncleanPreviousSession(
  PreviousSession? previous, {
  int? androidImportanceAtDeath,
  bool? androidUiVisibleAtDeath,
  String? currentVersion,
}) {
  if (previous == null || previous.clean) return null;
  final bool diedInForeground = androidDiedInForeground(
    androidImportanceAtDeath,
    sessionSaysForeground: previous.diedInForeground,
    uiVisible: androidUiVisibleAtDeath,
  );
  final StringBuffer b = StringBuffer()
    ..write('上次进程没有走正常退出（崩溃、被系统杀、或被强杀）：')
    ..write('pid=${previous.pid} version=${previous.version} ')
    ..write('started=${_iso(previous.startedAt)} ')
    ..write(
      'lastLifecycle=${previous.lifecycle}@${_iso(previous.lifecycleAt)}',
    );
  if (androidImportanceAtDeath != null) {
    b.write(' androidImportanceAtDeath=$androidImportanceAtDeath');
  }
  if (androidUiVisibleAtDeath != null) {
    b.write(' androidUiAtDeath=${_uiVisibilityLabel(androidUiVisibleAtDeath)}');
  }
  final String? launchDetail = previous.launchDetail;
  if (launchDetail != null) b.write(' launch={$launchDetail}');
  if (previous.memoryPressureAt != null) {
    b.write(
      ' memoryPressure=${previous.memoryPressureCount}x '
      'last@${_iso(previous.memoryPressureAt!)}',
    );
  }
  // 内存采样很长（每次几百字、最多 [kSessionMemorySampleCount] 次），放在条目最末：
  // 判定标签（退出意图、前后台结论）必须留在截断点之前（反馈 rfmUsTI66G）。
  final String memory = previous.memorySamples.isEmpty
      ? ''
      : ' memory=[${previous.memorySamples.join('; ')}]';
  if (!previous.initialised) b.write(' 启动初始化未完成');
  final String? exitReason = previous.exitReason;
  if (exitReason != null) {
    // 退出意图在链首已同步落盘：进程是在用户 / 更新 / 重启发起的退出途中没的（安装器
    // 强杀、系统结束会话、退出链被打断），不是停在前台时闪退。真有原生崩溃摘要时由
    // [classifyPreviousExit] 按优先级升级为 nativeCrash。
    b.write(
      ' exitRequested=$exitReason exitStage=${previous.exitStage ?? '?'}'
      '（已发起退出、退出链未走完时没了，按退出被打断处理）',
    );
    return ExitReportEntry(
      kPreviousExitUncleanSource,
      '$b$memory',
      severe: false,
      kind: PreviousExitKind.exitInterrupted,
      foreground: diedInForeground,
      duringStartup: !previous.initialised,
      atMs: previous.lifecycleAt,
      pid: previous.pid,
      aliveAtMs: previous.lifecycleAt,
    );
  }
  if (previous.awaitingCrashReportDecision) {
    // 停在闪退报告提示上（初始化还没开始跑）时没了：用户直接关掉 / 杀掉了 app。
    // 平台另有崩溃证据（Windows 摘要、Android CRASH…）时由 [classifyPreviousExit] 按
    // 优先级压过这条。
    b.write('（停在闪退报告提示上等用户选择时没了，按用户结束处理）');
    return ExitReportEntry(
      kPreviousExitUncleanSource,
      '$b$memory',
      severe: false,
      kind: PreviousExitKind.userStopped,
      foreground: diedInForeground,
      duringStartup: !previous.initialised,
      atMs: previous.lifecycleAt,
      pid: previous.pid,
      aliveAtMs: previous.lifecycleAt,
    );
  }
  final String? previousVersion = knownSessionVersion(previous.version);
  final String? runningVersion = knownSessionVersion(currentVersion);
  if (previousVersion != null &&
      runningVersion != null &&
      previousVersion != runningVersion) {
    b.write(
      '（本次已是 $runningVersion：上次进程之后装了新版本，'
      '多半是安装更新时被系统结束，按更新处理）',
    );
    return ExitReportEntry(
      kPreviousExitUncleanSource,
      '$b$memory',
      severe: false,
      kind: PreviousExitKind.appUpdated,
      foreground: diedInForeground,
      duringStartup: !previous.initialised,
      atMs: previous.lifecycleAt,
      pid: previous.pid,
      aliveAtMs: previous.lifecycleAt,
    );
  }
  b.write(
    diedInForeground
        ? '（停在前台时没了，疑似闪退）'
        : previous.lifecycle == kSessionLifecycleHeadless
        ? '（无界面启动、从没上过屏时没了，多半是系统回收）'
        : '（停在后台时没了，多半是系统回收）',
  );
  return ExitReportEntry(
    kPreviousExitUncleanSource,
    '$b$memory',
    severe: diedInForeground,
    kind: diedInForeground
        ? PreviousExitKind.unexpected
        : PreviousExitKind.backgroundReclaim,
    foreground: diedInForeground,
    duringStartup: !previous.initialised,
    atMs: previous.lifecycleAt,
    pid: previous.pid,
    aliveAtMs: previous.lifecycleAt,
  );
}

/// 版本拿不到（没注入 `FUSHI_BUILD_VERSION`）时会话标记里记的占位值。
const String kUnknownSessionVersion = 'unknown';

/// 会话标记里的版本能不能参与比较：空串 / [kUnknownSessionVersion] 是「不知道」，返回 null。
String? knownSessionVersion(String? version) {
  final String? v = version?.trim();
  return v == null || v.isEmpty || v == kUnknownSessionVersion ? null : v;
}

/// 日志 source：上次退出链超出预算、被退出看门狗结束（有意退出，只作诊断）。
const String kPreviousExitForcedSource = 'Process.previousExitForced';

/// 上次进程正常（clean）结束、但结束者是退出看门狗时的诊断摘要：退出链超出了各步预算
/// 之和，卡在 [PreviousSession.exitStage]。不说明退出方式（kind 为 null），只给「关闭慢」
/// 留线索。其余情况返回 null。
ExitReportEntry? describeForcedPreviousExit(PreviousSession? previous) {
  if (previous == null || !previous.clean) return null;
  if (previous.terminatedBy != kExitTerminatedByWatchdog) return null;
  return ExitReportEntry(
    kPreviousExitForcedSource,
    '上次退出链超出预算，被退出看门狗结束：pid=${previous.pid} '
    'version=${previous.version} exitRequested=${previous.exitReason ?? '?'} '
    'stuckAt=${previous.exitStage ?? '?'} at=${_iso(previous.lifecycleAt)}',
    severe: false,
    atMs: previous.lifecycleAt,
  );
}

/// [SessionMarker.markCleanExit] 的 terminatedBy：退出看门狗到点强制结束。
const String kExitTerminatedByWatchdog = 'exitWatchdog';

// ───────────────────────── Android ─────────────────────────

/// 这些退出原因说明进程是「非正常」没的，走 `log`；其余（用户划掉、自行退出、
/// 包更新…）走诊断段。名字与 `ProcessExitChannel.reasonName` 一致。
const Set<String> kSevereAndroidExitReasons = <String>{
  'CRASH',
  'CRASH_NATIVE',
  'ANR',
  'LOW_MEMORY',
  'SIGNALED',
  'EXCESSIVE_RESOURCE_USAGE',
  'INITIALIZATION_FAILURE',
  'DEPENDENCY_DIED',
  'FREEZER',
};

/// AOSP 框架在 appop 变更时按 uid 杀进程写下的 `ApplicationExitInfo` 描述：
/// `StorageManagerService.killAppForOpChange` 等调 `ActivityManager.killUid(appId, userId,
/// opToName(op) + " changed.")`，`AppExitInfoTracker` 再加上子原因前缀
/// `[KILL UID]`（`SUBREASON_KILL_UID`），原因码是 `REASON_OTHER`。子原因前缀可缺：华为
/// EMUI / HarmonyOS 的 `AppExitInfoTracker` 不加前缀，只记 `MANAGE_EXTERNAL_STORAGE
/// changed.`（反馈 w_dTs9eQ45，BUG-4491）。整串锚定，只认「全大写 appop 名 + changed」这一
/// 形态，外加一条整串原样的权限类 appop 描述 `Permission related app op changed`
/// （OnePlus ColorOS 15 / Android 15 在用户改应用权限时记下，前缀照样是 `[KILL UID]`；
/// AOSP 源码里没查到这串，按观测到的形态收；反馈 4u4HnlOcv2，BUG-5183）。厂商 `OTHER`
/// （`OneKeyClean`、`o-stop(40)` 等）与 `[KILL UID]` 下的其它原因（`malware` 等）不在此列。
final RegExp _aospKillUidOpChanged = RegExp(
  r'^(?:\[KILL UID\] )?(?:[A-Z][A-Z0-9_]*|Permission related app op) changed\.?$',
);

/// 安全组件按 uid 结束「恶意软件」时写下的 `ApplicationExitInfo` 描述：原因码
/// `REASON_OTHER`，描述 `[KILL UID] malware`（`[KILL UID]` 是 `AppExitInfoTracker` 的
/// `SUBREASON_KILL_UID` 前缀，后面是调用方传给 `killUid` 的原因串；反馈 5wMNgObn0U）。
/// 整串锚定、区分大小写；前缀可缺（同 BUG-4491：有的 ROM 的 `AppExitInfoTracker` 不加前缀）。
final RegExp _securityKillMalware = RegExp(r'^(?:\[KILL UID\] )?malware$');

/// AOSP `ProcessErrorStateRecord.scheduleCrashLocked` 想让进程自己崩（例如广播投递失败时
/// 的 `can't deliver broadcast`）、但连 `IApplicationThread.scheduleCrash` 这次 binder 调用
/// 都失败了——进程已死或被冻结（缓存进程冻结器，importance=400）——于是系统直接
/// `killLocked("scheduleCrash for '<msg>' failed", REASON_CRASH)`。原因码虽是 `CRASH`，
/// 应用里并没有发生崩溃（没有 Java / Dart / 原生栈），是系统结束了够不着的进程（反馈
/// rInNABPqPl，BUG-4490）。整串锚定；子原因前缀可有可无。
final RegExp _aospScheduleCrashFailed = RegExp(
  r"^(?:\[[A-Z0-9_ ]+\] )?scheduleCrash for '.+' failed$",
);

/// OPlus（ColorOS / OxygenOS / realme UI）框架停应用时写下的 `ApplicationExitInfo` 描述：
/// 原因码 `REASON_OTHER`，描述形如 `[UNKNOWN] stop app.fushi.reader due to o-stop(40)`
/// （`[...]` 是 `AppExitInfoTracker` 加的子原因前缀，括号里是 OPlus 的停止来源码）。整串
/// 锚定，只认这一形态。
final RegExp _oplusAppStop = RegExp(
  r'^(?:\[[A-Z0-9_ ]+\] )?stop [A-Za-z0-9_.:]+ due to o-stop\(\d+\)$',
);

/// MIUI / HyperOS 在最近任务里上划清掉应用时写下的 `ApplicationExitInfo` 描述：原因码
/// `REASON_OTHER`，描述是 `SwipeUpClean`（反馈 lN8b_hBgKD；BUG-4238 备注里的
/// `#hw7f_pogDW` 也是它）。整串锚定，子原因前缀可有可无。
final RegExp _miuiSwipeUpClean = RegExp(r'^(?:\[[A-Z0-9_ ]+\] )?SwipeUpClean$');

/// MIUI / HyperOS 一键清理（最近任务里的「全部清除」、安全中心加速）结束应用时写下的
/// `ApplicationExitInfo` 描述：原因码 `REASON_OTHER`，描述是 `OneKeyClean`（反馈
/// PojVLNyNtZ，Xiaomi 22041219G，SDK 34；死时在跑前台服务，importance=125）。整串锚定，
/// 子原因前缀可有可无。
final RegExp _miuiOneKeyClean = RegExp(r'^(?:\[[A-Z0-9_ ]+\] )?OneKeyClean$');

/// MIUI / HyperOS 熄屏 CPU 检查杀进程时写下的 `ApplicationExitInfo` 描述：原因码
/// `REASON_OTHER`，描述形如 `ScreenOffCPUCheckKill over +25m0s475ms used +45m1s910ms
/// (180.07031%) threshold 6.0`（熄屏窗口里进程 CPU 占比超过阈值，反馈 Z9FwhY9377）。
/// 子原因前缀可有可无；只锚定开头的标记词，后面的读数格式随 ROM 版本变，不做要求。
final RegExp _miuiScreenOffCpuKill = RegExp(
  r'^(?:\[[A-Z0-9_ ]+\] )?ScreenOffCPUCheckKill(?: .*)?$',
);

/// 厂商框架结束应用时写在 `OTHER` 描述里的已知形态，命中任一条即
/// [PreviousExitKind.vendorStopped]。新厂商形态加在这里，不在 [androidExitKind] 里另开分支。
final List<RegExp> _vendorStopDescriptions = <RegExp>[
  _oplusAppStop,
  _miuiSwipeUpClean,
  _miuiOneKeyClean,
  _miuiScreenOffCpuKill,
];

/// [description]（已 trim）整串匹配某条厂商停应用形态。
bool _isVendorStopDescription(String description) =>
    _vendorStopDescriptions.any((RegExp re) => re.hasMatch(description));

/// 这条 Android 退出记录要不要走 `log`（落盘、用户可见）：[kSevereAndroidExitReasons]，
/// 外加厂商按 CPU 耗电杀进程（MIUI `ScreenOffCPUCheckKill`）——它按
/// [PreviousExitKind.vendorStopped] 不弹闪退报告，但说明熄屏时真的在吃 CPU，是要查的
/// 耗电问题，不能只留在诊断段里；以及安全组件按「恶意软件」杀进程（
/// [PreviousExitKind.securityKilled]）——不弹闪退报告，但用户要能在错误日志里看到原因。
bool androidExitSevere(String reason, {String? description}) =>
    kSevereAndroidExitReasons.contains(reason) ||
    (reason == 'OTHER' &&
        description != null &&
        (_miuiScreenOffCpuKill.hasMatch(description.trim()) ||
            _securityKillMalware.hasMatch(description.trim())));

/// Android 退出原因 → [PreviousExitKind]；包更新 / 权限变更映射成
/// [PreviousExitKind.appUpdated] / [PreviousExitKind.permissionChanged]（明确的良性原因，
/// 要压过会话标记的「疑似闪退」）；不说明问题的原因（自行退出、`SIGNALED`——lmkd 与
/// `Process.killProcess` 重启都报它，分不清；`CRASH` 但描述是系统
/// 「scheduleCrash for '…' failed」——系统结束了够不着的进程，应用里没崩）返回 null，
/// 交给会话标记。`OTHER` 只在
/// [description] 是 AOSP 自己写的 appop 变更杀进程描述时才算权限变更、是 OPlus 的
/// `o-stop` 停应用描述、MIUI / HyperOS 的 `SwipeUpClean` / `OneKeyClean` / 熄屏耗电检查描述时算厂商停止
/// （[PreviousExitKind.vendorStopped]，见 [_vendorStopDescriptions]），是安全组件的
/// `[KILL UID] malware` 时算 [PreviousExitKind.securityKilled]，其它照旧 null。
PreviousExitKind? androidExitKind(String reason, {String? description}) =>
    switch (reason) {
      'CRASH_NATIVE' => PreviousExitKind.nativeCrash,
      'CRASH'
          when description != null &&
              _aospScheduleCrashFailed.hasMatch(description.trim()) =>
        null,
      'CRASH' || 'INITIALIZATION_FAILURE' => PreviousExitKind.crash,
      'ANR' => PreviousExitKind.anr,
      'LOW_MEMORY' || 'EXCESSIVE_RESOURCE_USAGE' => PreviousExitKind.memoryKill,
      'USER_REQUESTED' || 'USER_STOPPED' => PreviousExitKind.userStopped,
      'PACKAGE_UPDATED' => PreviousExitKind.appUpdated,
      'PERMISSION_CHANGE' => PreviousExitKind.permissionChanged,
      'OTHER'
          when description != null &&
              _aospKillUidOpChanged.hasMatch(description.trim()) =>
        PreviousExitKind.permissionChanged,
      'OTHER'
          when description != null &&
              _isVendorStopDescription(description.trim()) =>
        PreviousExitKind.vendorStopped,
      'OTHER'
          when description != null &&
              _securityKillMalware.hasMatch(description.trim()) =>
        PreviousExitKind.securityKilled,
      _ => null,
    };

/// `RunningAppProcessInfo.IMPORTANCE_FOREGROUND`（100）：界面在屏幕最上层、用户正在用。
const int kAndroidForegroundUiImportance = 100;

/// `RunningAppProcessInfo.IMPORTANCE_FOREGROUND_SERVICE`（125）：进程在跑前台服务（放歌、
/// 下载保活、悬浮窗），界面**不一定**在屏幕上；落在它与 [kAndroidForegroundUiImportance]
/// 之间时是不是「停在前台时没了」另看会话标记（[androidDiedInForeground]）。
const int kAndroidForegroundServiceImportance = 125;

/// Android 进程死时算不算「停在前台」——会话标记推断（[describeUncleanPreviousSession]）与
/// `ApplicationExitInfo` 条目（[formatAndroidExitReports]）共用这一个判定，不另写阈值。
///
/// 重要性只在两头是硬事实：<= IMPORTANCE_FOREGROUND（界面在最上层）一定是前台；
/// > IMPORTANCE_FOREGROUND_SERVICE 一定没在用户眼前。落在 101–125（前台服务：放歌 /
/// 下载保活 / 悬浮窗）时界面可能早已退到后台，交给会话标记的生命周期判断（反馈
/// vJrUPZW9I8：标记停在 paused 48 分钟后被杀，却按 125 判成「停在前台时没了」，BUG-4266）。
///
/// 落在 101–125（或没有重要性）时证据按可靠程度依次看：
/// 1. [uiVisible]：原生按 pid 记的同一进程死前最后一次界面可见性
///    （[androidUiVisibleAtDeath]：Activity 可见性切换 + 界面已隐藏的 trim 级别）。它不依赖
///    Dart 起没起来、标记有没有被别的进程覆写，最可靠。
/// 2. [sessionSaysForeground]：同一进程会话标记的 [PreviousSession.diedInForeground]；
///    这条记录对不上会话标记（别的进程 / pid、没有标记）时为 null。
/// 3. 都没有时按前台算（平台没说清时宁可多问一次，与 [ExitReportEntry.foreground] 的缺省一致）。
///
/// 反馈 gTrf6djABo：pid 19272 LOW_MEMORY importance=125，会话标记对不上（中间夹了一个
/// Flutter 没起来的进程），同一 pid 28 分钟前已收到 TRIM_MEMORY_BACKGROUND，旧判定没看
/// 原生旁证、按前台算 → 弹了「低内存闪退」报告（BUG-4744）。
bool androidDiedInForeground(
  int? importance, {
  required bool? sessionSaysForeground,
  bool? uiVisible,
}) => switch (importance) {
  null => uiVisible ?? sessionSaysForeground ?? true,
  final int i when i <= kAndroidForegroundUiImportance => true,
  final int i when i <= kAndroidForegroundServiceImportance =>
    uiVisible ?? sessionSaysForeground ?? true,
  _ => false,
};

/// 日志 source：原生按 pid 记的界面可见性切换（旁证，不说明退出方式）。
const String kAndroidUiVisibilitySource = 'Process.androidUiVisibility';

/// 说明「界面已不在屏幕上」的 `onTrimMemory` 级别：UI_HIDDEN（20）/ BACKGROUND（40）/
/// MODERATE（60）只发给界面不可见的进程。RUNNING_*（5 / 10 / 15）前台也会收到；
/// COMPLETE（80）在 trim 环里与 `onLowMemory`（系统整体内存紧张，前台进程也收）记成同一个
/// 值，分不开，都不算。
bool _trimLevelMeansUiHidden(int level) => level >= 20 && level < 80;

/// 进程 [pid] 在 [deathMs] 死前界面可不可见的原生证据：同一 pid、落在 [sinceMs, deathMs]
/// 里的 Activity 可见性切换（`uiEvents`，原生 `ProcessExitChannel.installUiVisibilityTracking`）与
/// 「界面已隐藏」的 trim（`trims`，[_trimLevelMeansUiHidden]），取最晚的一条。没有证据返回
/// null。
///
/// 旧版本只记了 trim：trim 之后界面又回到前台再被杀时只看 trim 会误判后台。importance 落在
/// 125 本身就说明死时进程不在最上层（界面在最上层是 100），这一取舍可接受；新版本有可见性
/// 切换，回到前台会留下更晚的 `visible`，不再误判。
bool? androidUiVisibleAtDeath(
  Map<Object?, Object?> payload, {
  required int pid,
  required int deathMs,
  int sinceMs = 0,
}) {
  int? latestAt;
  bool? latestVisible;
  void consider(int at, bool visible) {
    if (at < sinceMs || at > deathMs) return;
    if (latestAt != null && at < latestAt!) return;
    latestAt = at;
    latestVisible = visible;
  }

  final Object? trims = payload['trims'];
  if (trims is List) {
    for (final Map<Object?, Object?> t
        in trims.whereType<Map<Object?, Object?>>()) {
      final Object? level = t['level'];
      final Object? at = t['timestamp'];
      if (t['pid'] != pid || level is! int || at is! int) continue;
      if (_trimLevelMeansUiHidden(level)) consider(at, false);
    }
  }
  // 可见性切换后看：同一毫秒里切换记录压过 trim。
  final Object? events = payload['uiEvents'];
  if (events is List) {
    for (final Map<Object?, Object?> e
        in events.whereType<Map<Object?, Object?>>()) {
      final Object? visible = e['visible'];
      final Object? at = e['timestamp'];
      if (e['pid'] != pid || visible is! bool || at is! int) continue;
      consider(at, visible);
    }
  }
  return latestVisible;
}

/// 会话标记那个进程（[pid]，且死在 [startedAtMs] 之后）的 `ApplicationExitInfo` 记录；
/// 没有返回 null。
Map<Object?, Object?>? _androidExitRecordOf(
  Map<Object?, Object?> payload, {
  required int pid,
  required int startedAtMs,
}) {
  final Object? reasons = payload['reasons'];
  if (reasons is! List) return null;
  for (final Map<Object?, Object?> r
      in reasons.whereType<Map<Object?, Object?>>()) {
    if (r['pid'] != pid) continue;
    final Object? timestamp = r['timestamp'];
    if (timestamp is int && timestamp < startedAtMs) continue;
    return r;
  }
  return null;
}

/// 会话标记那个进程死前界面可不可见（[androidUiVisibleAtDeath]）；没有证据返回 null。
///
/// 死亡时刻优先取同一进程的 `ApplicationExitInfo` 记录。没有对得上的记录时——API < 30
/// 根本没有 `reasons`（`ProcessExitChannel` 只在 R 及以上读），或者系统没留这条——用
/// [nextProcessStartedAtMs]（本次进程启动、读会话标记的时刻）作死亡时刻的上界：同名进程
/// 同时只活一个，旧进程一定死在它之前，上界是确定的事实。旧实现拿不到死亡时刻就直接
/// 返回 null，把同一 pid 死前已收到的 UI_HIDDEN 丢掉，回落到停在 inactive 的标记，按前台
/// 误报闪退（反馈 ywhUI7Adc1，realme RMX1971 / Android 10，BUG-5166）。
///
/// [currentPid]：本次进程的 pid。与 [pid] 相同（pid 复用）时用上界会把本次进程自己的
/// trim / 可见性记录算到旧进程头上，这时不用上界。
bool? androidSessionUiVisibleAtDeath(
  Map<Object?, Object?> payload, {
  required int pid,
  int startedAtMs = 0,
  int? nextProcessStartedAtMs,
  int? currentPid,
}) {
  final Object? recordedDeathMs = _androidExitRecordOf(
    payload,
    pid: pid,
    startedAtMs: startedAtMs,
  )?['timestamp'];
  final int? deathMs = recordedDeathMs is int
      ? recordedDeathMs
      : (pid == currentPid ? null : nextProcessStartedAtMs);
  if (deathMs == null) return null;
  return androidUiVisibleAtDeath(
    payload,
    pid: pid,
    deathMs: deathMs,
    sinceMs: startedAtMs,
  );
}

String _uiVisibilityLabel(bool visible) => visible ? 'visible' : 'hidden';

/// [record]（一条 `ApplicationExitInfo`）是不是会话标记 [previous] 那个进程的：pid 相同、
/// 且死在它启动之后（pid 会被复用）；没有时间戳时只看 pid。
bool _isExitRecordOfSession(
  Map<Object?, Object?> record,
  PreviousSession previous,
) {
  if (record['pid'] != previous.pid) return false;
  final Object? timestamp = record['timestamp'];
  return timestamp is! int || timestamp >= previous.startedAt;
}

/// `ComponentCallbacks2.TRIM_MEMORY_*` 的可读名。
String androidTrimLevelName(int level) => switch (level) {
  5 => 'RUNNING_MODERATE',
  10 => 'RUNNING_LOW',
  15 => 'RUNNING_CRITICAL',
  20 => 'UI_HIDDEN',
  40 => 'BACKGROUND',
  60 => 'MODERATE',
  80 => 'COMPLETE',
  _ => 'LEVEL_$level',
};

/// `consumeExitReports` 里会话标记那个进程（[pid]，且死在它启动之后的 [startedAtMs]
/// 之后——pid 会被复用）的死时重要性；没有对得上的记录返回 null。
int? androidImportanceAtDeath(
  Map<Object?, Object?> payload, {
  required int pid,
  int startedAtMs = 0,
}) {
  final Object? importance = _androidExitRecordOf(
    payload,
    pid: pid,
    startedAtMs: startedAtMs,
  )?['importance'];
  return importance is int ? importance : null;
}

/// 把 `ProcessExitChannel.consumeExitReports` 的返回值整理成摘要。
///
/// [previous]：上次会话标记。会话标记那个进程的记录，前后台按 [androidDiedInForeground]
/// 结合原生的界面可见性证据与标记的生命周期判（前台服务 125 时界面已退后台、被 LOW_MEMORY
/// 杀，不算前台内存回收）；别的进程的记录只看原生证据。
List<ExitReportEntry> formatAndroidExitReports(
  Map<Object?, Object?> payload, {
  PreviousSession? previous,
}) {
  final List<ExitReportEntry> out = <ExitReportEntry>[];
  final Object? reasons = payload['reasons'];
  if (reasons is List) {
    for (final Object? r in reasons.take(kExitReportMaxPerSource)) {
      if (r is! Map) continue;
      final String reason = '${r['reason'] ?? 'UNKNOWN'}';
      final StringBuffer b = StringBuffer()
        ..write('reason=$reason status=${r['status']} ')
        ..write('process=${r['processName']} pid=${r['pid']} ')
        ..write('importance=${r['importance']} ')
        ..write('pss=${r['pssKb']}KB rss=${r['rssKb']}KB ')
        ..write(
          'at=${r['timestamp'] is int ? _iso(r['timestamp'] as int) : r['timestamp']}',
        );
      final Object? importance = r['importance'];
      final Object? timestamp = r['timestamp'];
      final Object? pid = r['pid'];
      final PreviousSession? session =
          previous != null && _isExitRecordOfSession(r, previous)
          ? previous
          : null;
      final bool? uiVisible = pid is int && timestamp is int
          ? androidUiVisibleAtDeath(
              payload,
              pid: pid,
              deathMs: timestamp,
              sinceMs: session?.startedAt ?? 0,
            )
          : null;
      if (uiVisible != null) {
        b.write('\nuiAtDeath=${_uiVisibilityLabel(uiVisible)}');
      }
      // uiAtDeath 先于 description / trace 写入：长 trace 摘要会被 _cap 截断，
      // 判定标签必须留在截断点之前。
      final Object? description = r['description'];
      if (description is String && description.isNotEmpty) {
        b.write('\ndescription: $description');
      }
      final Object? trace = r['trace'];
      if (trace is String && trace.isNotEmpty) {
        b.write('\ntrace summary:\n$trace');
      }
      out.add(
        ExitReportEntry(
          kAndroidExitInfoSource,
          _cap(redactExitReportPaths(b.toString())),
          severe: androidExitSevere(
            reason,
            description: description is String ? description : null,
          ),
          kind: androidExitKind(
            reason,
            description: description is String ? description : null,
          ),
          foreground: androidDiedInForeground(
            importance is int ? importance : null,
            sessionSaysForeground: session?.diedInForeground,
            uiVisible: uiVisible,
          ),
          atMs: timestamp is int ? timestamp : null,
          pid: pid is int ? pid : null,
        ),
      );
    }
  }
  final Object? trims = payload['trims'];
  if (trims is List && trims.isNotEmpty) {
    final String lines = trims
        .whereType<Map<Object?, Object?>>()
        .map((Map<Object?, Object?> t) {
          final Object? level = t['level'];
          final Object? at = t['timestamp'];
          return '${level is int ? androidTrimLevelName(level) : level}'
              '@${at is int ? _iso(at) : at} pid=${t['pid']}';
        })
        .join('; ');
    // RUNNING_CRITICAL / COMPLETE 是「快被杀了」的信号，值得落盘。
    final bool severe = trims.whereType<Map<Object?, Object?>>().any((
      Map<Object?, Object?> t,
    ) {
      final Object? level = t['level'];
      return level is int && (level == 15 || level >= 80);
    });
    out.add(
      ExitReportEntry(
        kAndroidTrimMemorySource,
        _cap('onTrimMemory（最近若干次，含上次进程）：$lines'),
        severe: severe,
      ),
    );
  }
  final Object? uiEvents = payload['uiEvents'];
  if (uiEvents is List && uiEvents.isNotEmpty) {
    final String lines = uiEvents
        .whereType<Map<Object?, Object?>>()
        .map((Map<Object?, Object?> e) {
          final Object? visible = e['visible'];
          final Object? at = e['timestamp'];
          return '${visible is bool ? _uiVisibilityLabel(visible) : visible}'
              '@${at is int ? _iso(at) : at} pid=${e['pid']}';
        })
        .join('; ');
    out.add(
      ExitReportEntry(
        kAndroidUiVisibilitySource,
        _cap('界面可见性切换（最近若干次，含上次进程）：$lines'),
        severe: false,
      ),
    );
  }
  return out;
}

// ───────────────────────── Windows ─────────────────────────

/// `%LOCALAPPDATA%\Fushi\crashdumps\crash_summary.log`（与 `crash_dump.cpp` 硬钉同一路径）。
File? resolveWindowsCrashSummaryFile({
  required bool isWindows,
  required String? localAppData,
  required String? testRoot,
}) => resolveLocalAppDataFile(
  r'Fushi\crashdumps\crash_summary.log',
  isWindows: isWindows,
  localAppData: localAppData,
  testRoot: testRoot,
);

/// 日志 source：Windows 会话结束（关机 / 注销 / Restart Manager）时进程被系统结束。
const String kWindowsSessionEndSource = 'Process.windowsSessionEnd';

/// `%LOCALAPPDATA%\Fushi\crashdumps\session_end.log`：runner 在 `WM_ENDSESSION`
/// （wParam=TRUE）时同步追加一行 `pid=<pid> lparam=0x<hex> at=<Unix 毫秒>`（与
/// `crash_dump.cpp` 的 `RecordSessionEnd` 硬钉同一路径、同一格式）。
File? resolveWindowsSessionEndFile({
  required bool isWindows,
  required String? localAppData,
  required String? testRoot,
}) => resolveLocalAppDataFile(
  r'Fushi\crashdumps\session_end.log',
  isWindows: isWindows,
  localAppData: localAppData,
  testRoot: testRoot,
);

/// `WM_ENDSESSION` 的 lParam 位（winuser.h）。
const int _kEndSessionCloseApp = 0x00000001;
const int _kEndSessionCritical = 0x40000000;
const int _kEndSessionLogoff = 0x80000000;

/// 旧版 runner 整份覆写、不带 ` at=` 与行尾，新版追加在它后面时两条会连在一行里，所以按
/// 记录匹配、不按行拆。
final RegExp _sessionEndRecord = RegExp(
  r'pid=(\d+)\s+lparam=0x([0-9a-fA-F]+)(?:\s+at=(\d+))?',
);

/// 从各份程序共用的 [file] 里取走 [previous] 那次会话的结束记录；没有返回 null，文件原样不动。
/// 别的 pid 的记录留给它们自己的程序下次启动时认领（最多留 [kExitReportMaxPerSource] 条）。
/// 早于那次会话启动的同 pid 记录是 pid 被复用，不算；没带时刻的旧格式按文件修改时间算。
String? takeWindowsSessionEnd(File file, {required PreviousSession previous}) {
  final String content;
  final int modifiedMs;
  try {
    if (!file.existsSync()) return null;
    modifiedMs = file.lastModifiedSync().millisecondsSinceEpoch;
    content = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
  } on FileSystemException {
    return null;
  }
  String? own;
  final List<String> others = <String>[];
  for (final RegExpMatch m in _sessionEndRecord.allMatches(content)) {
    final int atMs = int.tryParse(m.group(3) ?? '') ?? modifiedMs;
    // 时刻写实：留下的旧格式记录不会因为这次重写而变「新」。
    final String record = 'pid=${m.group(1)} lparam=0x${m.group(2)} at=$atMs';
    if (int.tryParse(m.group(1)!) != previous.pid) {
      others.add(record);
    } else if (atMs >= previous.startedAt) {
      own = record;
    }
  }
  if (own == null) return null;
  final Iterable<String> kept = others.skip(
    math.max(0, others.length - kExitReportMaxPerSource),
  );
  try {
    file.writeAsStringSync(
      <String>[for (final String record in kept) '$record\r\n'].join(),
    );
  } on FileSystemException catch (e) {
    debugPrint('[PreviousExitLog] clear session end record failed: $e');
  }
  return own;
}

/// 把 `session_end.log` 的内容对上上次会话：pid 相同且上次没标 clean → 系统结束会话
/// （[PreviousExitKind.systemSessionEnd]，不上报）；pid 不符（更早进程的残留）/ 解析不了
/// 返回 null，交回会话标记判定。
ExitReportEntry? formatWindowsSessionEnd(
  String content, {
  required PreviousSession? previous,
}) {
  if (previous == null || previous.clean) return null;
  final RegExpMatch? m = _sessionEndRecord.firstMatch(content);
  if (m == null) return null;
  final int? pidValue = int.tryParse(m.group(1)!);
  final int? lparam = int.tryParse(m.group(2)!, radix: 16);
  if (pidValue == null || lparam == null || pidValue != previous.pid) {
    return null;
  }
  final String why = (lparam & _kEndSessionCloseApp) != 0
      ? 'Restart Manager 关闭应用（安装程序 / 系统更新）'
      : (lparam & _kEndSessionLogoff) != 0
      ? '用户注销'
      : (lparam & _kEndSessionCritical) != 0
      ? '系统强制结束会话'
      : '关机 / 重启';
  return ExitReportEntry(
    kWindowsSessionEndSource,
    '上次进程随 Windows 会话结束被系统终止（$why）：pid=$pidValue '
    'lparam=0x${lparam.toRadixString(16)} '
    'lastLifecycle=${previous.lifecycle}@${_iso(previous.lifecycleAt)}',
    severe: false,
    kind: PreviousExitKind.systemSessionEnd,
    foreground: previous.diedInForeground,
    duringStartup: !previous.initialised,
    atMs: previous.lifecycleAt,
  );
}

/// 上次进程是在有意的退出（链首已写退出意图）或系统结束会话途中没的：遗留的活动
/// 面包屑只是「活动被退出打断」，不是「原生崩溃 / 被系统杀」，降为诊断并改写说明。
List<ExitReportEntry> reclassifyBreadcrumbsForIntentionalExit(
  List<ExitReportEntry> entries, {
  required String why,
}) => <ExitReportEntry>[
  for (final ExitReportEntry e in entries)
    if (e.source == kActivityCrashRecoveredSource)
      ExitReportEntry(
        e.source,
        '（$why，活动随退出被终止，不是崩溃）${e.text}',
        severe: false,
        kind: e.kind,
        foreground: e.foreground,
        duringStartup: e.duringStartup,
        atMs: e.atMs,
      )
    else
      e,
];

/// `crash_summary.log` 行尾的 ` exe=<程序完整路径>`（`crash_dump.cpp` 写的最后一个字段）。
final RegExp _crashSummaryExe = RegExp(r' exe=(.+)$');

/// 开发构建与安装版共用一份 `crash_summary.log`：按行尾的程序路径分开（BUG-6905）。
/// [own] 是 [exePath] 这份程序自己的崩溃（路径已去掉），没带路径的旧格式行也算；[others]
/// 是别的构建的，原样留给它们自己下次启动时认领，最多留 [kExitReportMaxPerSource] 行。
({String own, String others}) splitWindowsCrashSummary(
  String content, {
  required String exePath,
}) {
  final String self = _normalizeWindowsExePath(exePath);
  final List<String> own = <String>[];
  final List<String> others = <String>[];
  for (final String line in content.split(RegExp(r'\r?\n'))) {
    if (line.trim().isEmpty) continue;
    final RegExpMatch? exe = _crashSummaryExe.firstMatch(line);
    if (exe == null) {
      own.add(line);
    } else if (_normalizeWindowsExePath(exe.group(1)!) == self) {
      own.add(line.substring(0, exe.start));
    } else {
      others.add(line);
    }
  }
  final Iterable<String> kept = others.skip(
    math.max(0, others.length - kExitReportMaxPerSource),
  );
  return (
    own: own.join('\n'),
    others: <String>[for (final String line in kept) '$line\r\n'].join(),
  );
}

List<ExitReportEntry> formatWindowsCrashSummary(String content) {
  final List<String> lines = content
      .split(RegExp(r'\r?\n'))
      .where((String l) => l.trim().isNotEmpty)
      .toList();
  final Iterable<String> recent = lines.skip(
    math.max(0, lines.length - kExitReportMaxPerSource),
  );
  return <ExitReportEntry>[
    for (final String line in recent)
      ExitReportEntry(
        kWindowsCrashSummarySource,
        _cap(
          '上次运行 native 未处理异常（minidump 在「诊断 → 崩溃转储」，未上传）：'
          '${redactExitReportPaths(line)}',
        ),
        severe: true,
        kind: PreviousExitKind.nativeCrash,
      ),
  ];
}

/// 日志 source：Windows 错误报告（事件日志 Application Error 1000 / Application Hang 1002）。
const String kWindowsErrorReportSource = 'Process.windowsErrorReport';

/// 查询 Windows「应用程序」事件日志：入参是 wevtutil 的 XPath 过滤式，返回
/// `wevtutil qe ... /f:xml` 的原文；查不了（工具缺失 / 失败 / 超时）返回 null。
typedef WindowsEventQuery = Future<String?> Function(String xpath);

/// wevtutil 没在这么久内返回就放弃（事件日志服务卡住时不拖住启动取证）。
const Duration kWindowsEventQueryTimeout = Duration(seconds: 5);

/// 一条 Windows 错误报告事件（`Application Error` 1000 = 崩溃，`Application Hang`
/// 1002 = 卡死后被结束）。
@immutable
class WindowsErrorEvent {
  const WindowsErrorEvent({
    required this.eventId,
    required this.timeCreated,
    required this.data,
  });

  final int eventId;

  /// 事件 `TimeCreated/@SystemTime` 原文（UTC ISO-8601）。
  final String timeCreated;

  /// `EventData/Data[@Name]` → 值。
  final Map<String, String> data;

  /// 出事进程 pid（事件里是 `0x…` 十六进制）。
  int? get processId {
    final String? raw = data['ProcessId']?.trim().toLowerCase();
    if (raw == null || raw.isEmpty) return null;
    return raw.startsWith('0x')
        ? int.tryParse(raw.substring(2), radix: 16)
        : int.tryParse(raw);
  }
}

/// 上次进程的 Windows 错误报告事件查询式：只要这个 exe 的 1000 / 1002，且不早于
/// [sinceMs]（上次进程启动时刻，再放宽 1 分钟）。pid 在解析后比对（事件里 pid 是
/// 十六进制字符串，XPath 里按字符串比大小写与前导零都不可靠）。
String windowsErrorReportXPath({
  required String exeName,
  required int sinceMs,
  required int nowMs,
}) {
  final int windowMs = math.max(0, nowMs - sinceMs) + 60 * 1000;
  final String safeExe = exeName.replaceAll("'", '');
  return "*[System[Provider[@Name='Application Error' or "
      "@Name='Application Hang'] and (EventID=1000 or EventID=1002) and "
      'TimeCreated[timediff(@SystemTime) <= $windowMs]]] and '
      "*[EventData[Data='$safeExe']]";
}

String _xmlUnescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

/// 解析 `wevtutil qe ... /f:xml` 的输出（若干个顶层 `<Event>`，没有根元素）。
List<WindowsErrorEvent> parseWindowsErrorEvents(String xml) {
  final List<WindowsErrorEvent> out = <WindowsErrorEvent>[];
  for (final RegExpMatch ev in RegExp(
    r'<Event\b[\s\S]*?</Event>',
  ).allMatches(xml)) {
    final String body = ev.group(0)!;
    final int? id = int.tryParse(
      RegExp(r'<EventID\b[^>]*>(\d+)</EventID>').firstMatch(body)?.group(1) ??
          '',
    );
    if (id == null) continue;
    final String time =
        RegExp(
          r'''<TimeCreated\s+SystemTime=['"]([^'"]+)['"]''',
        ).firstMatch(body)?.group(1) ??
        '';
    final Map<String, String> data = <String, String>{
      for (final RegExpMatch d in RegExp(
        r'''<Data\s+Name=['"]([^'"]+)['"]\s*(?:/>|>([\s\S]*?)</Data>)''',
      ).allMatches(body))
        d.group(1)!: _xmlUnescape(d.group(2) ?? ''),
    };
    out.add(WindowsErrorEvent(eventId: id, timeCreated: time, data: data));
  }
  return out;
}

/// 常见 NTSTATUS 异常码的说明（只收分诊里真会遇到的）。
String? windowsExceptionName(String code) =>
    switch (code.trim().toLowerCase().replaceFirst('0x', '')) {
      'c0000005' => '访问冲突',
      'c0000409' =>
        '__fastfail / 栈缓冲区溢出：CRT abort、Rust panic=abort、/GS、CFG 都走这里，'
            '绕过未处理异常过滤器',
      'c00000fd' => '栈溢出',
      'c0000374' => '堆损坏',
      'c000041d' => '用户回调里的未处理异常',
      'c0000602' => 'fail fast',
      'e06d7363' => '未捕获的 C++ 异常',
      '80000003' => '断点',
      _ => null,
    };

/// 把 pid 对得上上次进程的错误报告事件转成证据：1000 → [PreviousExitKind.nativeCrash]，
/// 1002 → [PreviousExitKind.anr]（窗口卡死后被用户在「未响应」里关掉或被系统结束）。
///
/// 为什么要它（BUG-4076）：`crash_dump.cpp` 只装了 `SetUnhandledExceptionFilter`，
/// `__fastfail`（0xc0000409：CRT `abort()`、Rust `panic=abort`、`/GS`）、堆损坏、
/// 栈溢出这些不经过滤器的死法在 `crash_summary.log` 里一行都没有，卡死被结束也不是
/// 异常；桌面「意外退出」报告因此全都没有原生证据。Windows 错误报告照样把它们记进
/// 事件日志，下次启动按 pid 读回来。
List<ExitReportEntry> formatWindowsErrorEvents(
  List<WindowsErrorEvent> events, {
  required PreviousSession previous,
}) {
  final Iterable<WindowsErrorEvent> mine = events
      .where((WindowsErrorEvent e) => e.processId == previous.pid)
      .take(kExitReportMaxPerSource);
  final String tail =
      'lastLifecycle=${previous.lifecycle}@${_iso(previous.lifecycleAt)}';
  final List<ExitReportEntry> out = <ExitReportEntry>[];
  for (final WindowsErrorEvent e in mine) {
    final Map<String, String> d = e.data;
    if (e.eventId == 1000) {
      final String code = d['ExceptionCode'] ?? '?';
      final String? name = windowsExceptionName(code);
      out.add(
        ExitReportEntry(
          kWindowsErrorReportSource,
          _cap(
            redactExitReportPaths(
              '上次进程被 Windows 错误报告记为崩溃（Application Error 1000）：'
              'pid=${previous.pid} at=${e.timeCreated} exception=0x$code'
              '${name == null ? '' : '（$name）'} '
              'module=${d['ModuleName'] ?? '?'}+0x${d['FaultingOffset'] ?? '?'} '
              'moduleVersion=${d['ModuleVersion'] ?? '?'} '
              'moduleTimeStamp=${d['ModuleTimeStamp'] ?? '?'} '
              'appVersion=${d['AppVersion'] ?? '?'} $tail',
            ),
          ),
          severe: true,
          kind: PreviousExitKind.nativeCrash,
          foreground: previous.diedInForeground,
          duringStartup: !previous.initialised,
          atMs: previous.lifecycleAt,
        ),
      );
    } else if (e.eventId == 1002) {
      out.add(
        ExitReportEntry(
          kWindowsErrorReportSource,
          _cap(
            '上次进程卡死后被结束（Application Hang 1002）：pid=${previous.pid} '
            'at=${e.timeCreated} hangType=${d['HangType'] ?? '?'} '
            'appVersion=${d['AppVersion'] ?? '?'} $tail',
          ),
          severe: true,
          kind: PreviousExitKind.anr,
          foreground: previous.diedInForeground,
          duringStartup: !previous.initialised,
          atMs: previous.lifecycleAt,
        ),
      );
    }
  }
  return out;
}

/// 生产实现：`wevtutil qe Application /q:<xpath> /f:xml /rd:true /c:20`。标准用户就能
/// 读「应用程序」日志，不需要管理员。
Future<String?> queryWindowsEventLog(String xpath) async {
  final Process proc;
  try {
    proc = await Process.start('wevtutil', <String>[
      'qe',
      'Application',
      '/q:$xpath',
      '/f:xml',
      '/rd:true',
      '/c:20',
    ]);
  } on ProcessException catch (e) {
    ErrorLogService.instance.logDiagnostic(
      kWindowsErrorReportSource,
      'wevtutil unavailable: $e',
    );
    return null;
  }
  unawaited(proc.stdin.close());
  final Future<String> stdout = proc.stdout
      .transform(systemEncoding.decoder)
      .join();
  final Future<String> stderr = proc.stderr
      .transform(systemEncoding.decoder)
      .join();
  bool timedOut = false;
  final int code = await proc.exitCode.timeout(
    kWindowsEventQueryTimeout,
    onTimeout: () {
      timedOut = true;
      proc.kill();
      return -1;
    },
  );
  if (timedOut || code != 0) {
    ErrorLogService.instance.logDiagnostic(
      kWindowsErrorReportSource,
      timedOut
          ? 'wevtutil timed out after ${kWindowsEventQueryTimeout.inSeconds}s'
          : 'wevtutil exit=$code: ${(await stderr).trim()}',
    );
    return null;
  }
  return stdout;
}

// ───────────────────────── macOS ─────────────────────────

/// 崩溃线程开头属于 abort / 终止机制本身的帧（按符号名去掉参数表比较）。ObjC / C++
/// 未捕获异常的崩溃线程前七八帧全是这些，不跳过的话 [summarizeMacIpsReport] 的帧数上限
/// 会把真正的调用方截掉（反馈 3LRSlAOkXu）。
const Set<String> kMacAbortMechanismSymbols = <String>{
  '__pthread_kill',
  'pthread_kill',
  'raise',
  'abort',
  'abort_message',
  '__abort_with_payload',
  'abort_with_payload_wrapper_internal',
  'abort_with_payload',
  'demangling_terminate_handler',
  '_objc_terminate',
  'std::__terminate',
  'std::terminate',
  '__cxa_throw',
  '__cxa_rethrow',
  'objc_exception_rethrow',
};

String _ipsSymbolName(Object? symbol) {
  final String s = '${symbol ?? ''}';
  final int paren = s.indexOf('(');
  return paren > 0 ? s.substring(0, paren) : s;
}

/// 把 `.ips` 的一段帧数组（`threads[n].frames` / `lastExceptionBacktrace`）写成
/// `\n  <image>+0x<offset> <symbol>` 行，最多 [maxFrames] 帧。
void _writeIpsFrames(
  StringBuffer out,
  List<Object?> frames,
  Object? images,
  int maxFrames,
) {
  for (final Object? f in frames.take(maxFrames)) {
    if (f is! Map) continue;
    final Object? idx = f['imageIndex'];
    String image = '?';
    if (images is List && idx is int && idx >= 0 && idx < images.length) {
      final Object? img = images[idx];
      if (img is Map) image = '${img['name'] ?? '?'}';
    }
    final Object? symbol = f['symbol'];
    out.write(
      '\n  $image+0x${(f['imageOffset'] is int ? f['imageOffset'] as int : 0).toRadixString(16)}'
      '${symbol != null ? ' $symbol' : ''}',
    );
  }
}

/// 把一份 `.ips`（第一行头部 JSON + 正文 JSON）摘成一段：异常类型 / 信号、ObjC 异常
/// 原因（`exceptionReason`）、终止原因、抛异常处的栈（`lastExceptionBacktrace`）、崩溃
/// 线程跳过开头 abort 机制帧后的若干帧。解析不了返回 null。
String? summarizeMacIpsReport(String content, {int maxFrames = 12}) {
  final int newline = content.indexOf('\n');
  if (newline <= 0) return null;
  final Map<Object?, Object?> header;
  final Map<Object?, Object?> body;
  try {
    final Object? h = jsonDecode(content.substring(0, newline));
    final Object? b = jsonDecode(content.substring(newline + 1));
    if (h is! Map || b is! Map) return null;
    header = h;
    body = b;
  } on FormatException {
    return null;
  }
  final StringBuffer out = StringBuffer()
    ..write('app=${header['app_name']} version=${header['app_version']} ')
    ..write('bug_type=${header['bug_type']} at=${header['timestamp']}');
  final Object? exception = body['exception'];
  if (exception is Map) {
    out.write(
      '\nexception: type=${exception['type']} signal=${exception['signal']} '
      'codes=${exception['codes']} subtype=${exception['subtype'] ?? ''}',
    );
  }
  // 未捕获的 ObjC / C++ 异常：原文（如「-[X sel]: unrecognized selector sent to
  // instance」）只在这里，崩溃线程上只剩 abort 链（反馈 3LRSlAOkXu）。
  final Object? reason = body['exceptionReason'];
  if (reason is Map) {
    final Object? message =
        reason['composed_message'] ?? reason['format_string'];
    out.write(
      '\nexceptionReason: ${reason['type'] ?? ''} ${reason['name'] ?? ''}'
      '${message != null ? ': $message' : ''}',
    );
  }
  final Object? termination = body['termination'];
  if (termination is Map) {
    out.write(
      '\ntermination: ${termination['namespace']} '
      'code=${termination['code']} ${termination['indicator'] ?? ''}',
    );
  }
  final Object? asi = body['asi'];
  if (asi is Map && asi.isNotEmpty) out.write('\nasi: ${jsonEncode(asi)}');
  final Object? images = body['usedImages'];
  final Object? backtrace = body['lastExceptionBacktrace'];
  if (backtrace is List && backtrace.isNotEmpty) {
    out.write('\nlast exception backtrace:');
    _writeIpsFrames(out, backtrace, images, maxFrames);
  }
  final Object? threads = body['threads'];
  final Object? faulting = body['faultingThread'];
  if (threads is List &&
      faulting is int &&
      faulting >= 0 &&
      faulting < threads.length) {
    final Object? thread = threads[faulting];
    if (thread is Map) {
      out.write('\nfaulting thread #$faulting ${thread['queue'] ?? ''}:');
      final Object? frames = thread['frames'];
      if (frames is List) {
        int skipped = 0;
        while (skipped < frames.length &&
            frames[skipped] is Map &&
            kMacAbortMechanismSymbols.contains(
              _ipsSymbolName((frames[skipped] as Map)['symbol']),
            )) {
          skipped++;
        }
        if (skipped > 0) out.write('\n  （跳过开头 $skipped 帧 abort 机制）');
        _writeIpsFrames(out, frames.sublist(skipped), images, maxFrames);
      }
    }
  }
  return _cap(redactExitReportPaths(out.toString()));
}

/// `.ips` 头部 JSON 的 `app_version`（`CFBundleShortVersionString`）；解析不了 / 没有返回 null。
String? macIpsAppVersion(String content) {
  final int newline = content.indexOf('\n');
  try {
    final Object? h = jsonDecode(
      newline < 0 ? content : content.substring(0, newline),
    );
    final Object? v = h is Map ? h['app_version'] : null;
    return v is String && v.trim().isNotEmpty ? v.trim() : null;
  } on FormatException {
    return null;
  }
}

/// 版本号的数字主干（`3.3.0-debug.24438+24438` → `3.3.0`）；不是以数字开头的（`unknown`、
/// 本地构建的占位）返回 null。Apple 包的 `CFBundleShortVersionString` 剥掉了预发布段，
/// 会话标记里记的却是完整 build-name，所以只能比主干。
String? _versionCore(String? version) => version == null
    ? null
    : RegExp(r'^\d+(?:\.\d+)*').stringMatch(version.trim());

/// macOS 崩溃报告的版本 [reportVersion] 是否属于 [candidates]（上次会话 / 本次进程的版本）
/// 之一。任一方不知道版本时无从判断，按属于处理（不丢真崩溃）。
bool macCrashReportVersionMatches(
  String? reportVersion,
  Iterable<String?> candidates,
) {
  final String? report = _versionCore(reportVersion);
  if (report == null) return true;
  final Set<String> known = <String>{
    for (final String? c in candidates)
      if (_versionCore(c) case final String core) core,
  };
  return known.isEmpty || known.contains(report);
}

/// 列出 [dir] 里 [processName] 在 [sinceMs] 之后的 `.ips`，按修改时间升序。
List<File> listMacCrashReports(
  Directory dir, {
  required String processName,
  required int sinceMs,
}) {
  if (!dir.existsSync()) return <File>[];
  final String prefix = '${processName.toLowerCase()}-';
  final List<(File, int)> hits = <(File, int)>[];
  try {
    for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
      if (e is! File) continue;
      final String name = e.uri.pathSegments.last.toLowerCase();
      if (!name.startsWith(prefix) || !name.endsWith('.ips')) continue;
      final int modified = e.statSync().modified.millisecondsSinceEpoch;
      if (modified > sinceMs) hits.add((e, modified));
    }
  } on FileSystemException {
    return <File>[];
  }
  hits.sort(((File, int) a, (File, int) b) => a.$2.compareTo(b.$2));
  return <File>[for (final (File, int) h in hits) h.$1];
}

// ───────────────────────── iOS ─────────────────────────

/// 崩溃线程最多摘这么多帧。内存耗尽的 abort 头三帧总是 libsystem_kernel / pthread / c，
/// 真正有用的 Runner（静态链接的 Rust）/ Flutter 帧在后面，12 帧经常截在 FFI 入口之前（BUG-4102）。
const int kMetricKitMaxFrames = 32;

/// 把 `MXCrashDiagnostic.jsonRepresentation()` 摘成一段：元数据 + 归属线程的调用链
/// 前若干帧（binaryName + 偏移）+ 这些帧所在镜像的 UUID（拿构建的 dSYM 符号化时按 UUID
/// 对上是哪一次构建，`atos -o <dSYM> -l 0x100000000 <0x100000000+偏移>`）。解析不了返回 null。
String? summarizeMetricKitCrash(
  String json, {
  int maxFrames = kMetricKitMaxFrames,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final StringBuffer out = StringBuffer();
  final Object? meta = decoded['diagnosticMetaData'];
  if (meta is Map) {
    out.write(
      'app=${meta['appVersion']}(${meta['appBuildVersion']}) '
      'os=${meta['osVersion']} device=${meta['deviceType']} '
      'exceptionType=${meta['exceptionType']} code=${meta['exceptionCode']} '
      'signal=${meta['signal']}',
    );
    final Object? reason = meta['terminationReason'];
    if (reason != null) out.write('\ntermination: $reason');
    final Object? vm = meta['virtualMemoryRegionInfo'];
    if (vm is String && vm.isNotEmpty) out.write('\nvm region: $vm');
    // 原生侧调用树超限、连崩溃线程都放不下时只剩元数据（AppDelegate.swift
    // FushiCrashDiagnostics）：明说栈被丢了，不让读报告的人以为系统没给。
    final Object? dropped = meta['callStackTreeDropped'];
    if (dropped != null) out.write('\ncall stack tree dropped: $dropped bytes');
  }
  final Object? tree = decoded['callStackTree'];
  if (tree is Map && tree['callStacks'] is List) {
    final List<Object?> stacks = tree['callStacks'] as List<Object?>;
    final Map<Object?, Object?>? attributed = stacks
        .whereType<Map<Object?, Object?>>()
        .where((Map<Object?, Object?> s) => s['threadAttributed'] == true)
        .firstOrNull;
    Object? frames = attributed?['callStackRootFrames'];
    int n = 0;
    final Map<String, String> uuids = <String, String>{};
    if (frames is List && frames.isNotEmpty) out.write('\ncrashed thread:');
    while (frames is List && frames.isNotEmpty && n < maxFrames) {
      final Object? f = frames.first;
      if (f is! Map) break;
      final Object? name = f['binaryName'];
      out.write('\n  $name+${f['offsetIntoBinaryTextSegment']}');
      final Object? uuid = f['binaryUUID'];
      if (name is String && uuid is String && uuid.isNotEmpty) {
        uuids.putIfAbsent(name, () => uuid);
      }
      n++;
      frames = f['subFrames'];
    }
    if (uuids.isNotEmpty) {
      out.write('\nbinary uuids:');
      for (final MapEntry<String, String> e in uuids.entries) {
        out.write('\n  ${e.key}=${e.value}');
      }
    }
    final Object? others = tree['callStacksDropped'];
    if (others is int && others > 0) {
      out.write('\nother threads dropped: $others');
    }
  }
  if (out.isEmpty) return null;
  return _cap(redactExitReportPaths(out.toString()));
}

// ───────────────────────── 活动面包屑 ─────────────────────────

const String kActivityCrashRecoveredSource = 'Process.activityCrashRecovered';
const String _kActivityBreadcrumbPrefix = 'activity_';

/// macOS 崩溃报告「已看到哪一份」的游标文件（诊断目录内，与日志同住）。
const String _kExitReportStateFileName = 'previous_exit_state.json';
const String _kActivityBreadcrumbSuffix = '.breadcrumb';
final RegExp _kActivityNamePattern = RegExp(r'^[a-z0-9_]+$');

/// [fileName] 是 [ActivityBreadcrumb] 写的文件名（`activity_<[a-z0-9_]+>.breadcrumb`）时
/// 返回其中的活动名，否则 null。读面包屑与旧位置搬迁（`AppPaths.migrateLegacyDiagnostics`）
/// 共用这一个判据，不另抄前后缀。
String? activityNameFromBreadcrumbFileName(String fileName) {
  if (!fileName.startsWith(_kActivityBreadcrumbPrefix) ||
      !fileName.endsWith(_kActivityBreadcrumbSuffix)) {
    return null;
  }
  const int start = _kActivityBreadcrumbPrefix.length;
  final int end = fileName.length - _kActivityBreadcrumbSuffix.length;
  if (end <= start) return null;
  final String activity = fileName.substring(start, end);
  return _kActivityNamePattern.hasMatch(activity) ? activity : null;
}

/// 文件名固定的面包屑 → 活动名：查词栈、词典导入（Dart 一条 + native 步进一条）。写入端
/// 早于 [ActivityBreadcrumb]，且其中一个由 native 写，文件名不能改；但「残留算不算崩溃」
/// 与活动面包屑是同一个问题，只能由 [describeActivityBreadcrumb] 按会话判定回答。以前
/// `ErrorLogService.init` 见到残留就记「崩溃」：弹窗开着时正常退出也被报成查词闪退
/// （反馈 KHMoUXnGzc，BUG-6395）。
const Map<String, String> kFixedNameBreadcrumbActivities = <String, String>{
  kLookupBreadcrumbFileName: 'lookup',
  kImportBreadcrumbFileName: 'dict_import',
  kImportStepBreadcrumbFileName: 'dict_import_native_step',
};

/// 「进程没的时候正在做什么」：长活动（复习同步一轮等）开始时**同步**写一个小文件、
/// 阶段变化时覆写、结束时抹成空白。下次启动还有内容 = 进程死在这次活动里（Dart 接不到的
/// 原生崩溃 / 被系统杀），[PreviousExitLog] 把内容折成
/// [kActivityCrashRecoveredSource]。[activity] 只能是 `[a-z0-9_]`。
abstract final class ActivityBreadcrumb {
  /// 面包屑目录；默认错误日志目录（未 init 时为 null，此时记录是空操作）。
  @visibleForTesting
  static Directory? Function() directoryResolver = () =>
      ErrorLogService.instance.appDirectory;

  /// 路径 → 常驻句柄（目录在一次运行里不变，条数 = 活动种类数）。
  static final Map<String, HeldMarkerFile> _held = <String, HeldMarkerFile>{};

  static HeldMarkerFile? _marker(String activity) {
    assert(_kActivityNamePattern.hasMatch(activity), activity);
    final Directory? dir = directoryResolver();
    if (dir == null) return null;
    final String path =
        '${dir.path}${Platform.pathSeparator}'
        '$_kActivityBreadcrumbPrefix$activity$_kActivityBreadcrumbSuffix';
    return _held.putIfAbsent(path, () => HeldMarkerFile(File(path)));
  }

  static void mark(String activity, String detail) {
    final HeldMarkerFile? f = _marker(activity);
    if (f == null) return;
    try {
      // 不 fsync（BUG-4943）：进程死不丢页缓存，见 [SessionMarker] 文档。
      f.write('[${DateTime.now().toIso8601String()}] $detail');
    } on FileSystemException catch (e) {
      debugPrint('[ActivityBreadcrumb] mark $activity failed: $e');
    }
  }

  static void clear(String activity) {
    final HeldMarkerFile? f = _marker(activity);
    if (f == null) return;
    try {
      f.clear();
    } on FileSystemException catch (e) {
      debugPrint('[ActivityBreadcrumb] clear $activity failed: $e');
    }
  }
}

/// 上次进程留下的一个活动面包屑：活动名 + 文件内容（[ActivityBreadcrumb.mark] 写的那行）。
@immutable
class ActivityBreadcrumbRecord {
  const ActivityBreadcrumbRecord(this.activity, this.detail);

  final String activity;
  final String detail;
}

/// 读出并清空 [dir] 里上次进程留下的活动面包屑（含
/// [kFixedNameBreadcrumbActivities]）。只读文件、不下结论：严重级要等上次会话的前后台判定出来后由
/// [describeActivityBreadcrumb] 定。
List<ActivityBreadcrumbRecord> takeActivityBreadcrumbs(Directory dir) {
  final List<ActivityBreadcrumbRecord> out = <ActivityBreadcrumbRecord>[];
  if (!dir.existsSync()) return out;
  for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
    if (e is! File) continue;
    final String name = e.uri.pathSegments.last;
    final String? activity =
        kFixedNameBreadcrumbActivities[name] ??
        activityNameFromBreadcrumbFileName(name);
    if (activity == null) continue;
    try {
      final String? detail = HeldMarkerFile.consume(e);
      // 导入的两条不走常驻句柄（一条由 native 写），读完照旧删掉。
      if (name == kImportBreadcrumbFileName ||
          name == kImportStepBreadcrumbFileName) {
        e.deleteSync();
      }
      if (detail == null) continue;
      out.add(ActivityBreadcrumbRecord(activity, detail));
    } on FileSystemException catch (err) {
      debugPrint('[ActivityBreadcrumb] recover $activity failed: $err');
    }
  }
  return out;
}

/// 把面包屑折成日志条目，严重级与上次会话的判定统一（拍板台 left3525）：面包屑只说明
/// 「死的时候在做什么」，不说明怎么死的，所以不自带严重级，跟同一次启动的会话判定走——
/// - 有会话判定（[unclean]，[describeUncleanPreviousSession] 的结果，已服从 Android
///   死时重要性 / 界面可见性）：它算严重（停在前台时没了）才严重；后台被系统回收、退出
///   途中没了、停在闪退提示上被关掉都只作诊断，内容（模型 / need / headroom 等）照样进日志。
/// - 上次会话标了 clean（[previous] 非 null 且 clean）：活动没收尾但退出链走完了，只作诊断。
/// - 没有上次会话标记（[previous] 为 null）：前后台不知道，按严重记（与
///   [ExitReportEntry.foreground] 的缺省一致，宁可多记一次）。
/// 面包屑条目不带 [ExitReportEntry.kind]，不参与 [classifyPreviousExit] 选种类。
ExitReportEntry describeActivityBreadcrumb(
  ActivityBreadcrumbRecord record, {
  required PreviousSession? previous,
  required ExitReportEntry? unclean,
}) {
  final bool severe;
  final bool foreground;
  final String judgement;
  if (unclean != null) {
    severe = unclean.severe;
    foreground = unclean.foreground;
    judgement = severe
        ? '（会话判定：停在前台时没了，疑似原生崩溃 / 被杀）'
        : '（会话判定：${unclean.kind?.name ?? 'unknown'}，'
              '${foreground ? '' : '停在后台、'}不按崩溃记，只作诊断）';
  } else if (previous != null) {
    severe = false;
    foreground = previous.diedInForeground;
    judgement = '（上次会话已标正常退出：活动没收尾就走完了退出链，只作诊断）';
  } else {
    severe = true;
    foreground = true;
    judgement = '（没有上次会话标记，前后台未知：原生崩溃 / 被系统杀 / 强杀）';
  }
  return ExitReportEntry(
    kActivityCrashRecoveredSource,
    _cap(
      redactExitReportPaths(
        '上次进程在「${record.activity}」进行中没了$judgement：${record.detail}',
      ),
    ),
    severe: severe,
    foreground: foreground,
  );
}

/// 读出、清空并折成日志条目（[takeActivityBreadcrumbs] + [describeActivityBreadcrumb]）。
/// 不传会话判定时按「没有上次会话标记」处理。
List<ExitReportEntry> collectActivityBreadcrumbs(
  Directory dir, {
  PreviousSession? previous,
  ExitReportEntry? unclean,
}) => <ExitReportEntry>[
  for (final ActivityBreadcrumbRecord r in takeActivityBreadcrumbs(dir))
    describeActivityBreadcrumb(r, previous: previous, unclean: unclean),
];

// ───────────────────────── 判定 ─────────────────────────

/// 单份崩溃报告正文里证据摘要的总长上限（反馈正文上限 8000，留出头部说明）。
const int kExitVerdictSummaryMaxChars = 6000;

/// 一次启动对「上次怎么没的」的结论（[classifyPreviousExit]）。
@immutable
class PreviousExitVerdict {
  const PreviousExitVerdict({
    required this.kind,
    required this.count,
    required this.foreground,
    required this.duringStartup,
    required this.atMs,
    required this.version,
    required this.summary,
  });

  final PreviousExitKind kind;

  /// 这次启动收到的同类证据条数（连续崩溃时 > 1，例如 Windows 摘要里有几行）。
  final int count;
  final bool foreground;

  /// 死在启动初始化完成之前：提示必须赶在下一次初始化之前出现。
  final bool duringStartup;
  final int atMs;

  /// 出事那次进程的版本（会话标记里记的；没有时为本次版本）。
  final String version;

  /// 全部证据的摘要文本（已脱敏、限长），作为崩溃报告正文的主体。
  final String summary;

  bool get worthReporting => kind.worthReporting(foreground: foreground);
}

/// 用 [PreviousExitLog.collect] 收到的证据判定上次进程怎么没的；没有任何说明退出方式的
/// 证据（上次正常退出、首次启动）返回 null。
///
/// 规则（[PreviousExitKind] 的声明顺序即优先级）：
/// - 平台明确原因压过会话标记推断：Android 说 `USER_REQUESTED` 时，即使标记显示停在
///   前台也算用户强停，不算闪退；Windows 有崩溃摘要时，标记的「疑似闪退」升级为原生崩溃。
/// - 「启动即闪退」只看会话标记（只有它知道初始化走没走完），与选中的种类无关。
/// - 同一进程之后还活着的死亡记录不是死因（[isSupersededDeathRecord]），不参与选种类：
///   厂商系统给存活进程发转储也记成 `CRASH_NATIVE`，不能压过同一 pid 更晚的真实退出
///   （反馈 632O8xFQSV：荣耀 vss 告警转储压过了 `MANAGE_EXTERNAL_STORAGE changed.`）。
/// - 摘要里决定种类的证据排最前、每条单独限长，再整体限长：会话标记的内存采样再长也
///   挤不掉平台证据（反馈 rfmUsTI66G、3LRSlAOkXu）。
PreviousExitVerdict? classifyPreviousExit(
  List<ExitReportEntry> entries, {
  required String version,
  required int nowMs,
}) {
  final Set<ExitReportEntry> superseded = <ExitReportEntry>{
    for (final ExitReportEntry e in entries)
      if (isSupersededDeathRecord(e, entries)) e,
  };
  final List<ExitReportEntry> classified = <ExitReportEntry>[
    for (final ExitReportEntry e in entries)
      if (e.kind != null && !superseded.contains(e)) e,
  ];
  if (classified.isEmpty) return null;
  final PreviousExitKind kind = classified
      .map((ExitReportEntry e) => e.kind!)
      .reduce(
        (PreviousExitKind a, PreviousExitKind b) => a.index <= b.index ? a : b,
      );
  final List<ExitReportEntry> chosen = <ExitReportEntry>[
    for (final ExitReportEntry e in classified)
      if (e.kind == kind) e,
  ];
  final int at = chosen
      .map((ExitReportEntry e) => e.atMs ?? 0)
      .fold<int>(0, math.max);
  final List<ExitReportEntry> others =
      <ExitReportEntry>[
        for (final ExitReportEntry e in classified)
          if (e.kind != kind) e,
      ]..sort(
        (ExitReportEntry a, ExitReportEntry b) =>
            a.kind!.index.compareTo(b.kind!.index),
      );
  final String summary = <String>[
    for (final ExitReportEntry e in chosen) '[${e.source}] ${_cap(e.text)}',
    for (final ExitReportEntry e in others) '[${e.source}] ${_cap(e.text)}',
    for (final ExitReportEntry e in entries)
      if (superseded.contains(e))
        '[${e.source}]（同一进程之后仍在运行，不是死因）${_cap(e.text)}'
      else if (e.kind == null)
        '[${e.source}] ${_cap(e.text)}',
  ].join('\n\n');
  return PreviousExitVerdict(
    kind: kind,
    count: chosen.length,
    foreground: chosen.any((ExitReportEntry e) => e.foreground),
    duringStartup: entries.any((ExitReportEntry e) => e.duringStartup),
    atMs: at > 0 ? at : nowMs,
    version: version,
    summary: _cap(summary, kExitVerdictSummaryMaxChars),
  );
}

/// [record] 是不是被同一进程更晚的证据推翻的死亡记录：带 [ExitReportEntry.pid]、
/// [ExitReportEntry.atMs] 且不是存活证据，而 [entries] 里同一 pid 另有更晚的死亡记录、
/// 或会话标记在它之后还记到了生命周期（进程那时还活着）。
bool isSupersededDeathRecord(
  ExitReportEntry record,
  List<ExitReportEntry> entries,
) {
  final int? pid = record.pid;
  final int? at = record.atMs;
  if (pid == null || at == null || record.aliveAtMs != null) return false;
  for (final ExitReportEntry other in entries) {
    if (identical(other, record) || other.pid != pid) continue;
    final int? later = other.aliveAtMs ?? other.atMs;
    if (later != null && later > at) return true;
  }
  return false;
}

// ───────────────────────── 装配 ─────────────────────────

/// 跨运行的去重状态（macOS 看到哪份 `.ips` 了），放在应用文档目录。
class _ExitReportState {
  _ExitReportState(this.file);

  final File file;

  int readMacSeenAt() {
    try {
      if (!file.existsSync()) return 0;
      final Object? d = jsonDecode(file.readAsStringSync());
      return d is Map && d['macIpsSeenAt'] is int
          ? d['macIpsSeenAt'] as int
          : 0;
    } on Object {
      return 0;
    }
  }

  void writeMacSeenAt(int ms) {
    try {
      file.writeAsStringSync(jsonEncode(<String, Object?>{'macIpsSeenAt': ms}));
    } on FileSystemException catch (e) {
      debugPrint('[PreviousExitLog] state write failed: $e');
    }
  }
}

class _ExitEvidenceObserver with WidgetsBindingObserver {
  _ExitEvidenceObserver(this.marker);

  final SessionMarker marker;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    marker.recordLifecycle(
      state.name,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  @override
  void didHaveMemoryPressure() {
    marker.recordMemoryPressure(nowMs: DateTime.now().millisecondsSinceEpoch);
    unawaited(PreviousExitLog.sampleMemory(trigger: 'pressure'));
    ErrorLogService.instance.logDiagnostic(
      kMemoryPressureSource,
      'system memory pressure; rss=${(ProcessInfo.currentRss / (1 << 20)).round()}MB '
      'maxRss=${(ProcessInfo.maxRss / (1 << 20)).round()}MB',
    );
  }
}

/// 内存采样的子系统探针：返回一小段紧凑读数（如 `srs=1/1 …`），没有可报的返回 null。
/// 便宜的无 I/O 读数可同步返回；需要读大 `/proc` 文件或枚举目录的探针须返回 `Future`
/// 并经 `runIsolateWithRoots` 放到后台 isolate，绝不在主线程阻塞。
typedef MemoryProbe = FutureOr<String?> Function();

/// 进程线程数探针（Android / Linux 读 `/proc/self/status` 的 `Threads:`）：`thr=95`；别的平台
/// 或读不到返回 null。线程栈也吃地址空间与内存，看它随时间涨不涨。
String? processThreadCountProbe() => Platform.isAndroid || Platform.isLinux
    ? parseProcStatusThreads(_procStatus())
    : null;

String? _procStatus() {
  try {
    return File('/proc/self/status').readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

/// 进程常驻内存分项探针（Android / Linux 读 `/proc/self/status`）：`anon=…MB file=…MB shm=…MB`。
///
/// anon = 匿名页（Dart 堆、malloc、线程栈、部分 GPU 映射）；file = 文件映射页（so、srs.db 的 mmap
/// 读——干净页，内存紧时可回收）；shm = 共享内存（ashmem / memfd）。BUG-4075：分清涨的是不是 srs.db
/// 的 mmap 文件页。别的平台或读不到返回 null。
String? processRssBreakdownProbe() => Platform.isAndroid || Platform.isLinux
    ? parseProcStatusRssBreakdown(_procStatus())
    : null;

/// 从 `/proc/<pid>/status` 正文取 `RssAnon` / `RssFile` / `RssShmem`（kB），格式化为
/// `anon=…MB file=…MB shm=…MB`；一项都没有返回 null，缺的项不写。
@visibleForTesting
String? parseProcStatusRssBreakdown(String? status) {
  if (status == null) return null;
  final List<String> parts = <String>[];
  for (final (String key, String label) in const <(String, String)>[
    ('RssAnon', 'anon'),
    ('RssFile', 'file'),
    ('RssShmem', 'shm'),
  ]) {
    final RegExpMatch? m = RegExp(
      '^$key'
      r':\s*(\d+)\s*kB',
      multiLine: true,
    ).firstMatch(status);
    if (m != null) parts.add('$label=${int.parse(m.group(1)!) >> 10}MB');
  }
  return parts.isEmpty ? null : parts.join(' ');
}

/// 从 `/proc/<pid>/status` 正文取 `Threads:` 行，格式化为 `thr=<n>`；没有返回 null。
@visibleForTesting
String? parseProcStatusThreads(String? status) {
  if (status == null) return null;
  final RegExpMatch? m = RegExp(
    r'^Threads:\s*(\d+)',
    multiLine: true,
  ).firstMatch(status);
  return m == null ? null : 'thr=${m.group(1)}';
}

String _formatMemorySample({
  required DateTime now,
  required int rssBytes,
  required int maxRssBytes,
  required List<String?> readings,
  String? trigger,
}) {
  String two(int v) => v.toString().padLeft(2, '0');
  final StringBuffer b = StringBuffer()
    ..write('${two(now.hour)}:${two(now.minute)}:${two(now.second)} ')
    ..write('rss=${rssBytes >> 20}MB max=${maxRssBytes >> 20}MB');
  for (final String? reading in readings) {
    if (reading != null && reading.isNotEmpty) b.write(' $reading');
  }
  if (trigger != null) b.write(' ($trigger)');
  return b.toString();
}

Future<String?> _guardAsyncMemoryProbe(Future<String?> future) async {
  try {
    return await future;
  } on Object {
    return 'probe!';
  }
}

/// 收集 [probes] 本次读数；全部同步返回时直接产出 `List<String?>`，存在异步探针时并行
/// 等待并产出 `Future<List<String?>>`。任一探针同步抛出或异步报错都折成 `'probe!'`。
FutureOr<List<String?>> _collectMemoryProbeReadings(List<MemoryProbe> probes) {
  final List<FutureOr<String?>> pending = <FutureOr<String?>>[];
  bool hasAsync = false;
  for (final MemoryProbe probe in probes) {
    FutureOr<String?> reading;
    try {
      reading = probe();
    } on Object {
      reading = 'probe!';
    }
    if (reading is Future<String?>) {
      hasAsync = true;
      pending.add(_guardAsyncMemoryProbe(reading));
    } else {
      pending.add(reading);
    }
  }
  if (!hasAsync) {
    return <String?>[
      for (final FutureOr<String?> item in pending) item as String?,
    ];
  }
  return Future.wait<String?>(<Future<String?>>[
    for (final FutureOr<String?> item in pending)
      item is Future<String?> ? item : Future<String?>.value(item),
  ]);
}

/// 一次内存采样的文本：`HH:mm:ss rss=…MB max=…MB [探针…] [(trigger)]`。探针抛异常时记
/// `probe!` 而不是让采样失败（取证不能反过来变成崩溃源）。
Future<String> describeMemorySample({
  required DateTime now,
  required int rssBytes,
  required int maxRssBytes,
  List<MemoryProbe> probes = const <MemoryProbe>[],
  String? trigger,
}) async {
  final List<String?> readings = await _collectMemoryProbeReadings(probes);
  return _formatMemorySample(
    now: now,
    rssBytes: rssBytes,
    maxRssBytes: maxRssBytes,
    readings: readings,
    trigger: trigger,
  );
}

/// 启动时调用一次（[ErrorLogService.init] 之后）。
abstract final class PreviousExitLog {
  static SessionMarker? _marker;
  static _ExitEvidenceObserver? _observer;
  static PreviousSession? _previous;
  static PreviousExitVerdict? _verdict;
  static Timer? _memoryTimer;
  static List<MemoryProbe> _memoryProbes = const <MemoryProbe>[];
  static int _samplingEpoch = 0;
  static bool _periodicSampleInFlight = false;

  /// 本次启动对上次退出的判定（[foldIntoErrorLog] 之后可读；没有异常退出为 null）。
  static PreviousExitVerdict? get verdict => _verdict;

  /// 开始周期内存采样（[foldIntoErrorLog] 之后、生产启动时调一次；重复调用只换探针）：每
  /// [kMemorySampleInterval] 把进程 RSS 与 [probes] 的读数写进会话标记，下次启动若上次没正常
  /// 退出，「上次未正常退出」那条带上崩前最近几次采样。
  ///
  /// 开始时那一次采样默认立即采。生产启动传 [firstSampleAfter]（首帧上屏且入场动效跑完）
  /// 把它挪出首帧关键路径；周期定时器照旧立即开始，[firstSampleAfter] 一直不完成也只是
  /// 少了开头这一次。
  static void startMemorySampling({
    List<MemoryProbe> probes = const <MemoryProbe>[],
    Future<void>? firstSampleAfter,
  }) {
    _memoryProbes = probes;
    if (_marker == null || _memoryTimer != null) return;
    final Timer timer = Timer.periodic(
      kMemorySampleInterval,
      (_) => unawaited(sampleMemory()),
    );
    _memoryTimer = timer;
    if (firstSampleAfter == null) {
      unawaited(sampleMemory(trigger: 'start'));
      return;
    }
    unawaited(
      firstSampleAfter.then((_) {
        // 等待期间采样被停掉（测试收尾）就不再补这一次。
        if (identical(_memoryTimer, timer)) {
          unawaited(sampleMemory(trigger: 'start'));
        }
      }),
    );
  }

  /// 停止周期采样（测试收尾用）。
  @visibleForTesting
  static void stopMemorySampling() {
    _samplingEpoch++;
    _periodicSampleInFlight = false;
    _memoryTimer?.cancel();
    _memoryTimer = null;
    _memoryProbes = const <MemoryProbe>[];
  }

  /// 立即采一次（周期定时器、系统内存压力回调调用）。没开始记录会话时为空操作。
  ///
  /// 全部探针为同步返回时立即落盘；存在异步探针（后台 isolate 读 `/proc` 等）时并行
  /// 等待它们全部完成后再落盘，不阻塞主线程。周期采样若上一轮还在跑则跳过，防堆积。
  static Future<void> sampleMemory({String? trigger}) {
    final SessionMarker? marker = _marker;
    if (marker == null) return Future<void>.value();
    final bool isPeriodic = trigger == null;
    if (isPeriodic && _periodicSampleInFlight) return Future<void>.value();
    final DateTime now = DateTime.now();
    final int rssBytes = ProcessInfo.currentRss;
    final int maxRssBytes = ProcessInfo.maxRss;
    final int epoch = _samplingEpoch;
    final FutureOr<List<String?>> collected = _collectMemoryProbeReadings(
      _memoryProbes,
    );
    if (collected is List<String?>) {
      marker.recordMemorySample(
        _formatMemorySample(
          now: now,
          rssBytes: rssBytes,
          maxRssBytes: maxRssBytes,
          readings: collected,
          trigger: trigger,
        ),
      );
      return Future<void>.value();
    }
    if (isPeriodic) _periodicSampleInFlight = true;
    return _finishAsyncMemorySample(
      collected,
      marker: marker,
      epoch: epoch,
      isPeriodic: isPeriodic,
      now: now,
      rssBytes: rssBytes,
      maxRssBytes: maxRssBytes,
      trigger: trigger,
    );
  }

  static Future<void> _finishAsyncMemorySample(
    Future<List<String?>> readingsFuture, {
    required SessionMarker marker,
    required int epoch,
    required bool isPeriodic,
    required DateTime now,
    required int rssBytes,
    required int maxRssBytes,
    required String? trigger,
  }) async {
    final List<String?> readings;
    try {
      readings = await readingsFuture;
    } finally {
      if (isPeriodic && epoch == _samplingEpoch) {
        _periodicSampleInFlight = false;
      }
    }
    // 等待期间会话被换掉或采样已停（测试收尾）：不再回写旧标记。
    if (!identical(_marker, marker) || epoch != _samplingEpoch) return;
    marker.recordMemorySample(
      _formatMemorySample(
        now: now,
        rssBytes: rssBytes,
        maxRssBytes: maxRssBytes,
        readings: readings,
        trigger: trigger,
      ),
    );
  }

  /// 本次启动初始化完成（首页出来了）时调用：之后再没了不算「启动即闪退」。
  static void markInitialised() => _marker?.recordInitialised();

  /// 启动前的闪退报告提示出现（true）/ 用户选完（false）时调用：停在提示上没了的那次
  /// 下次启动按用户结束处理，不算又一次启动即闪退。
  static void markAwaitingCrashReportDecision(bool awaiting) =>
      _marker?.recordAwaitingCrashReportDecision(awaiting);

  /// 退出链第一步（任何 await 之前）调用：同步落盘退出意图。由
  /// `AppExitCoordinator.begin` 统一调用，别处不要直接调。
  static void markExitRequested(String reason) =>
      _marker?.recordExitRequested(reason);

  /// 退出链进入新阶段（`AppExitCoordinator` 的阶段跟踪调用）。
  static void markExitStage(String stage) => _marker?.recordExitStage(stage);

  /// 进程马上要被有意结束时调用：本次会话标 clean。桌面由 `AppExitCoordinator.terminate`
  /// 统一调用；[terminatedBy] 记由谁结束。
  static void markCleanExit({String? terminatedBy}) {
    _marker?.markCleanExit(
      nowMs: DateTime.now().millisecondsSinceEpoch,
      terminatedBy: terminatedBy,
    );
  }

  /// 生产入口：按平台收集上次退出证据并折进错误日志，再开始记录本次会话。
  ///
  /// [collector] 只给测试替换收集实现（免得在开发机上读走真实的崩溃摘要文件）。
  static Future<void> foldIntoErrorLog({
    @visibleForTesting
    Future<List<ExitReportEntry>> Function(Directory diagnosticsDir)? collector,
  }) async {
    try {
      final Directory? diagnosticsDir = ErrorLogService.instance.appDirectory;
      if (diagnosticsDir == null) return;
      final List<ExitReportEntry> entries = collector != null
          ? await collector(diagnosticsDir)
          : await collect(
              diagnosticsDir: diagnosticsDir,
              version: fushiRunningCodeVersion ?? kUnknownSessionVersion,
            );
      final String? previousVersion = _previous?.version;
      _verdict = classifyPreviousExit(
        entries,
        version: previousVersion != null && previousVersion.isNotEmpty
            ? previousVersion
            : fushiRunningCodeVersion ?? kUnknownSessionVersion,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      for (final ExitReportEntry e in entries) {
        if (e.severe) {
          ErrorLogService.instance.log(e.source, e.text);
        } else {
          ErrorLogService.instance.logDiagnostic(e.source, e.text);
        }
      }
      final SessionMarker? marker = _marker;
      if (marker != null && _observer == null) {
        _observer = _ExitEvidenceObserver(marker);
        WidgetsBinding.instance.addObserver(_observer!);
        // 观察者挂上之前发生的生命周期变化收不到：不补记的话标记会一直停在
        // `launching`（算前台），之后被后台回收也会判成「启动即闪退」。
        final AppLifecycleState? current =
            WidgetsBinding.instance.lifecycleState;
        if (current != null) {
          marker.recordLifecycle(
            current.name,
            nowMs: DateTime.now().millisecondsSinceEpoch,
          );
        }
      }
    } on Object catch (e, st) {
      ErrorLogService.instance.log('PreviousExitLog.fold', e, st);
    }
  }

  /// 可注入的收集实现（测试缝）。平台开关与各来源的位置都可替换。
  @visibleForTesting
  static Future<List<ExitReportEntry>> collect({
    required Directory diagnosticsDir,
    required String version,
    bool? isAndroid,
    bool? isWindows,
    bool? isMacOS,
    bool? isIOS,
    MethodChannel? androidChannel,
    MethodChannel? launchChannel,
    String? localAppData,
    String? testRoot,
    WindowsEventQuery? windowsEventQuery,
    String? windowsExeName,
    String? windowsExePath,
    Directory? macReportsDir,
    String? macProcessName,
    Directory? iosMetricKitDir,
    int? nowMs,
  }) async {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final List<ExitReportEntry> out = <ExitReportEntry>[];

    // 启动早期（复习同步等长活动开跑之前）收走上次进程留下的活动面包屑；严重级等下面
    // 会话判定出来后统一定（[describeActivityBreadcrumb]）。
    final List<ActivityBreadcrumbRecord> breadcrumbs = takeActivityBreadcrumbs(
      diagnosticsDir,
    );

    final String exePath = windowsExePath ?? Platform.resolvedExecutable;
    File markerFile = File(
      '${diagnosticsDir.path}${Platform.pathSeparator}session_marker.json',
    );
    if (isWindows ?? Platform.isWindows) {
      final File own = File(
        '${diagnosticsDir.path}${Platform.pathSeparator}'
        '${windowsSessionMarkerFileName(exePath)}',
      );
      _adoptSharedSessionMarker(shared: markerFile, own: own);
      markerFile = own;
    }
    final SessionMarker marker = SessionMarker(
      markerFile,
      pid: pid,
      version: version,
    );
    // 先问原生这次启动有没有界面（BUG-4072）：无界面会话的标记记 headless，之后在后台
    // 被回收不算「启动即闪退」。只有移动端有这种启动；桌面 / 没注册通道 → null（不知道）。
    final bool mobile =
        (isAndroid ?? Platform.isAndroid) || (isIOS ?? Platform.isIOS);
    final LaunchPresence? launch = mobile
        ? await queryLaunchPresence(
            channel: launchChannel ?? launchPresenceChannel,
          )
        : null;
    final PreviousSession? previous = marker.start(nowMs: now, launch: launch);
    _previous = previous;
    _samplingEpoch++;
    _periodicSampleInFlight = false;
    _marker = marker;

    // Android 的退出记录先取：同一 pid 的记录带着进程死时的重要性，会话标记的前后台
    // 推断要服从它（[describeUncleanPreviousSession]）。
    Map<Object?, Object?>? androidPayload;
    if (isAndroid ?? Platform.isAndroid) {
      try {
        androidPayload = await (androidChannel ?? FushiChannels.processExit)
            .invokeMapMethod<Object?, Object?>(
              'consumeExitReports',
              <String, Object?>{
                'lookbackMs': kExitReportLookback.inMilliseconds,
              },
            );
      } on MissingPluginException {
        // :popup 等没注册通道的引擎：没有可读的。
      } on PlatformException catch (e, st) {
        ErrorLogService.instance.log('PreviousExitLog.android', e, st);
      }
    }

    final ExitReportEntry? unclean = describeUncleanPreviousSession(
      previous,
      currentVersion: version,
      androidImportanceAtDeath: previous == null || androidPayload == null
          ? null
          : androidImportanceAtDeath(
              androidPayload,
              pid: previous.pid,
              startedAtMs: previous.startedAt,
            ),
      androidUiVisibleAtDeath: previous == null || androidPayload == null
          ? null
          : androidSessionUiVisibleAtDeath(
              androidPayload,
              pid: previous.pid,
              startedAtMs: previous.startedAt,
              nextProcessStartedAtMs: now,
              currentPid: pid,
            ),
    );
    for (final ActivityBreadcrumbRecord r in breadcrumbs) {
      out.add(
        describeActivityBreadcrumb(r, previous: previous, unclean: unclean),
      );
    }
    if (unclean != null) out.add(unclean);
    final ExitReportEntry? forced = describeForcedPreviousExit(previous);
    if (forced != null) out.add(forced);
    if (androidPayload != null) {
      out.addAll(formatAndroidExitReports(androidPayload, previous: previous));
    }

    if (isWindows ?? Platform.isWindows) {
      final File? file = resolveWindowsCrashSummaryFile(
        isWindows: true,
        localAppData: localAppData ?? Platform.environment['LOCALAPPDATA'],
        testRoot: testRoot ?? Platform.environment[kNativeTestRootEnvironment],
      );
      final String? content = file == null ? null : readAndClearTextFile(file);
      if (content != null) {
        final ({String own, String others}) split = splitWindowsCrashSummary(
          content,
          exePath: exePath,
        );
        out.addAll(formatWindowsCrashSummary(split.own));
        if (split.others.isNotEmpty) {
          try {
            file!.writeAsStringSync(split.others, mode: FileMode.append);
          } on FileSystemException catch (e) {
            debugPrint('[previous-exit] keep other builds\' crash lines: $e');
          }
        }
      }
      final File? sessionEndFile = resolveWindowsSessionEndFile(
        isWindows: true,
        localAppData: localAppData ?? Platform.environment['LOCALAPPDATA'],
        testRoot: testRoot ?? Platform.environment[kNativeTestRootEnvironment],
      );
      final String? sessionEnd = sessionEndFile == null || previous == null
          ? null
          : takeWindowsSessionEnd(sessionEndFile, previous: previous);
      if (sessionEnd != null) {
        final ExitReportEntry? ended = formatWindowsSessionEnd(
          sessionEnd,
          previous: previous,
        );
        if (ended != null) out.add(ended);
      }
      // 上次没标 clean 才查事件日志：按 pid 找 Windows 错误报告记下的崩溃 / 卡死。
      if (previous != null && !previous.clean) {
        final String exe =
            windowsExeName ??
            File(Platform.resolvedExecutable).uri.pathSegments.last;
        final String? xml = await (windowsEventQuery ?? queryWindowsEventLog)(
          windowsErrorReportXPath(
            exeName: exe,
            sinceMs: previous.startedAt,
            nowMs: now,
          ),
        );
        if (xml != null) {
          out.addAll(
            formatWindowsErrorEvents(
              parseWindowsErrorEvents(xml),
              previous: previous,
            ),
          );
        }
      }
    }

    if (isMacOS ?? Platform.isMacOS) {
      final String home = Platform.environment['HOME'] ?? '';
      final Directory dir =
          macReportsDir ?? Directory('$home/Library/Logs/DiagnosticReports');
      final String processName =
          macProcessName ??
          File(Platform.resolvedExecutable).uri.pathSegments.last;
      final _ExitReportState state = _ExitReportState(
        File('${diagnosticsDir.path}/$_kExitReportStateFileName'),
      );
      final int seen = state.readMacSeenAt();
      // 只收上次会话启动之后的报告：更早的属于更早的进程，不是「上次怎么没的」
      // （反馈 J1ZWNUeaCT、BUG-4268）。没有上次会话（首次启动 / 标记丢了）时退回回看窗口。
      final int since = <int>[
        seen,
        now - kExitReportLookback.inMilliseconds,
        previous?.startedAt ?? 0,
      ].reduce(math.max);
      final List<File> reports = listMacCrashReports(
        dir,
        processName: processName,
        sinceMs: since,
      );
      int newest = seen;
      for (final File f in reports.skip(
        math.max(0, reports.length - kExitReportMaxPerSource),
      )) {
        try {
          final String raw = f.readAsStringSync();
          final String? summary = summarizeMacIpsReport(raw);
          final String? reportVersion = macIpsAppVersion(raw);
          if (summary != null &&
              !macCrashReportVersionMatches(reportVersion, <String?>[
                previous?.version,
                version,
              ])) {
            // 同进程名、版本却对不上（别处留着的旧副本、旧安装启动失败）：不是上次那个
            // 进程的崩溃，只作诊断，不判定退出方式（反馈 J1ZWNUeaCT：3.3.0 上报了
            // 3.0.1 三天前的 dyld「Library missing」，BUG-4268）。
            out.add(
              ExitReportEntry(
                kMacCrashReportSource,
                '$summary\n（崩溃报告版本 $reportVersion 与上次会话 '
                '${previous?.version ?? '?'} / 本次 $version 都不符，'
                '不是上次进程的崩溃，只作诊断）',
                severe: false,
              ),
            );
            continue;
          }
          out.add(
            summary != null
                ? ExitReportEntry(
                    kMacCrashReportSource,
                    summary,
                    severe: true,
                    kind: PreviousExitKind.crash,
                  )
                : ExitReportEntry(
                    kMacCrashReportSource,
                    'crash report ${f.uri.pathSegments.last} '
                    '(${raw.length} chars) could not be parsed',
                    severe: true,
                    kind: PreviousExitKind.crash,
                  ),
          );
        } on FileSystemException catch (e) {
          ErrorLogService.instance.logDiagnostic(
            kMacCrashReportSource,
            'cannot read crash report: $e',
          );
        }
      }
      for (final File f in reports) {
        newest = math.max(newest, f.statSync().modified.millisecondsSinceEpoch);
      }
      if (newest > seen) state.writeMacSeenAt(newest);
    }

    if (isIOS ?? Platform.isIOS) {
      final Directory dir =
          iosMetricKitDir ??
          Directory(
            '${diagnosticsDir.path}/${AppPaths.metricKitDirectoryName}',
          );
      if (dir.existsSync()) {
        final List<File> files =
            dir
                .listSync()
                .whereType<File>()
                .where((File f) => f.path.endsWith('.json'))
                .toList()
              ..sort((File a, File b) => a.path.compareTo(b.path));
        for (final File f in files) {
          try {
            if (files.indexOf(f) >= files.length - kExitReportMaxPerSource) {
              final String raw = f.readAsStringSync();
              final String? summary = summarizeMetricKitCrash(raw);
              out.add(
                ExitReportEntry(
                  kIosCrashDiagnosticSource,
                  summary ??
                      'MetricKit crash payload (${raw.length} chars, likely '
                          'truncated) could not be parsed',
                  severe: true,
                  kind: PreviousExitKind.crash,
                ),
              );
            }
            f.deleteSync();
          } on FileSystemException catch (e) {
            ErrorLogService.instance.logDiagnostic(
              kIosCrashDiagnosticSource,
              'cannot read MetricKit payload: $e',
            );
          }
        }
      }
    }
    final String? intentionalExit = previous?.exitReason != null
        ? '上次进程已发起退出（${previous!.exitReason}）'
        : previous?.clean ?? false
        ? '上次进程正常退出'
        : out.any(
            (ExitReportEntry e) => e.kind == PreviousExitKind.systemSessionEnd,
          )
        ? '上次进程随 Windows 会话结束被系统终止'
        : null;
    if (intentionalExit != null) {
      return reclassifyBreadcrumbsForIntentionalExit(out, why: intentionalExit);
    }
    return out;
  }
}
