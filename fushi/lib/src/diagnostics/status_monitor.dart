// 状态监测（设置 › 诊断 › 状态监测，及可选的全局悬浮小窗）：实时看本进程 CPU、内存、
// 帧耗时与 UI 线程卡顿，以及**是谁在占用**，排查「为什么卡」。
//
// 两档采样：
// - 完整档：状态页打开或悬浮小窗开着时 [StatusMonitor.acquire]——全部读数，含后台 isolate
//   读各线程 CPU 与各子系统内存探针。
// - 轻量档：卡顿黑匣子（默认开，`JankBlackBox`）常驻 [StatusMonitor.acquireLight]——只读帧耗时、
//   UI 线程延迟、进程 CPU / RSS 与解码图缓存（都是 O(1) 读数），不起后台 isolate、不跑内存探针；
//   卡顿那一秒照样扫页面与动画。
// 两档都没人要时停计时器、摘掉帧耗时回调。
//
// 每秒一个采样点，历史保留 [kStatusMonitorHistoryLength] 个：
// - CPU：两次 [processCpuTimeMicros] 之差 ÷ 墙钟间隔 ÷ 核数（与 Windows 任务管理器同口径，
//   100% = 所有核跑满）；另给单核口径方便看「某个线程打满一核」。
// - 各线程 CPU：[readThreadCpuTimes] 两次读数之差按线程组汇总（[summarizeThreadCpu]），
//   回答「CPU 是谁吃的」——UI 线程、光栅、mpv、Rust 核心、Dart 后台 isolate。读一次要遍历
//   本进程全部线程，放在采样期间常驻的后台 isolate（[ThreadCpuWorker]）里读，停止采样即撤掉。
// - 内存：进程 RSS（各平台）；Windows 另有私有提交与系统可用内存；Android 另有 malloc；
//   各平台都有 Flutter 解码图缓存；另附已有子系统探针读数（SRS 原生内核、anon/file/shm）。
// - 帧：本秒内实际渲染的帧数、超出刷新预算的卡顿帧数、最慢的构建 / 光栅耗时
//   （[SchedulerBinding.addTimingsCallback]，release 下同样可用）。Flutter 只在需要时出帧，
//   静止时帧数低是正常的，不是掉帧。
// - UI 线程延迟：1 s 周期计时器实际触发比预期晚了多少。主 isolate 被同步任务堵住时计时器
//   排不上队，这一项直接反映「点了没反应」那种卡。
//
// 卡顿记录：某一秒判为卡顿（[isStutterSample]）时，额外扫一遍 widget 树记下当时的可见页面与
// 活跃动画（[scanUiActivity]），连同最忙的线程存进 [StatusMonitor.stutters]。连续卡顿的几秒合成
// 一段（[StutterEvent] 是一段，最长 [kStatusMonitorStutterEpisodeMaxSeconds] 秒），一段结束时
// 附上卡顿前后的操作轨迹与深度归因（[StatusMonitor.stutterContext]）并通知
// [StatusMonitor.onStutterEpisodeClosed]（黑匣子据此落盘）。
//
// 不算卡顿的情形：app 不在前台（hidden / paused / detached，计时器被系统推迟，延迟是假的）；
// 一次延迟 ≥ [kStatusMonitorSuspendLagMs] 而期间进程几乎没用 CPU（系统睡眠 / 进程被挂起）。

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show ImageCache, PaintingBinding;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:fushi/src/diagnostics/native_heap_probe.dart';
import 'package:fushi/src/diagnostics/previous_exit_log.dart'
    show processRssBreakdownProbe;
import 'package:fushi/src/diagnostics/process_cpu_time.dart';
import 'package:fushi/src/diagnostics/thread_cpu_sampler.dart';
import 'package:fushi/src/diagnostics/ui_activity_probe.dart';
import 'package:fushi/src/diagnostics/windows_memory_probe.dart';
import 'package:fushi/src/srs/srs_memory_probe.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 采样间隔。
const Duration kStatusMonitorInterval = Duration(seconds: 1);

/// 保留多少个历史采样点（= 秒数）。
const int kStatusMonitorHistoryLength = 120;

/// 保留多少条卡顿记录。
const int kStatusMonitorStutterLimit = 50;

/// 每个采样点保留几个最忙的线程组。
const int kStatusMonitorTopThreads = 8;

/// 一段连续卡顿最长合并几秒（更长的切成多段，长时间持续掉帧也能分段落盘）。
const int kStatusMonitorStutterEpisodeMaxSeconds = 30;

/// 一次 UI 延迟至少这么长、且期间进程 CPU 低于 [kStatusMonitorSuspendCpuPercentOfOneCore]
/// 时视为进程被挂起（系统睡眠、调试器暂停），不算卡顿。UI 线程真卡这么久而几乎不用 CPU
/// 的（死锁式等待）由 Windows hang dump 覆盖。
const int kStatusMonitorSuspendLagMs = 30000;

/// 见 [kStatusMonitorSuspendLagMs]。
const double kStatusMonitorSuspendCpuPercentOfOneCore = 5;

/// 悬浮小窗所在角落。
enum StatusMonitorOverlayCorner { topLeft, topRight, bottomLeft, bottomRight }

/// 一秒内的帧耗时汇总。
@immutable
class FrameWindowStats {
  const FrameWindowStats({
    required this.frames,
    required this.jankFrames,
    required this.worstBuildMs,
    required this.worstRasterMs,
  });

  static const FrameWindowStats empty = FrameWindowStats(
    frames: 0,
    jankFrames: 0,
    worstBuildMs: 0,
    worstRasterMs: 0,
  );

  /// 本窗口内实际渲染的帧数。
  final int frames;

  /// 构建或光栅任一项超出单帧预算的帧数。
  final int jankFrames;

  /// 最慢一帧的 UI 线程构建耗时（毫秒）。
  final double worstBuildMs;

  /// 最慢一帧的光栅线程耗时（毫秒）。
  final double worstRasterMs;
}

/// 把一批帧耗时（构建、光栅，微秒）汇总成 [FrameWindowStats]。[budgetMicros] 是单帧预算
/// （1e6 / 刷新率）；构建或光栅任一项超出即算一帧卡顿。
FrameWindowStats summarizeFrames(
  Iterable<(int buildMicros, int rasterMicros)> frames, {
  required int budgetMicros,
}) {
  int count = 0;
  int jank = 0;
  int worstBuild = 0;
  int worstRaster = 0;
  for (final (int build, int raster) in frames) {
    count++;
    if (build > budgetMicros || raster > budgetMicros) jank++;
    if (build > worstBuild) worstBuild = build;
    if (raster > worstRaster) worstRaster = raster;
  }
  return FrameWindowStats(
    frames: count,
    jankFrames: jank,
    worstBuildMs: worstBuild / 1000,
    worstRasterMs: worstRaster / 1000,
  );
}

/// CPU 占用百分比（所有核合计 = 100%）。任一读数缺失、墙钟没前进或 [cores] 非正时返回
/// null；计数回退（不应发生）按 0 处理。
double? computeCpuPercent({
  required int? previousCpuMicros,
  required int? currentCpuMicros,
  required int wallMicros,
  required int cores,
}) {
  if (previousCpuMicros == null || currentCpuMicros == null) return null;
  if (wallMicros <= 0 || cores <= 0) return null;
  final int delta = currentCpuMicros - previousCpuMicros;
  if (delta <= 0) return 0;
  return delta / wallMicros / cores * 100;
}

/// 一个采样点。取不到的项为 null。
@immutable
class StatusSample {
  const StatusSample({
    required this.time,
    required this.cpuPercent,
    required this.cores,
    required this.rssBytes,
    required this.privateBytes,
    required this.nativeHeapMb,
    required this.systemAvailBytes,
    required this.systemTotalBytes,
    required this.imageCacheBytes,
    required this.imageCacheLive,
    required this.frames,
    required this.frameBudgetMs,
    required this.uiLagMs,
    this.threads = const <ThreadGroupUsage>[],
    this.memoryNotes = const <String>[],
  });

  final DateTime time;

  /// 所有核合计口径（100% = 全部核跑满）。
  final double? cpuPercent;
  final int cores;
  final int rssBytes;

  /// Windows 进程私有提交。
  final int? privateBytes;

  /// Android malloc 已分配。
  final int? nativeHeapMb;

  /// Windows 系统可用物理内存 / 总物理内存。
  final int? systemAvailBytes;
  final int? systemTotalBytes;
  final int imageCacheBytes;
  final int imageCacheLive;
  final FrameWindowStats frames;
  final double frameBudgetMs;

  /// 周期计时器比预期晚触发的毫秒数（UI 线程被堵住的时长）。
  final int uiLagMs;

  /// 本秒最忙的线程组（单核口径降序，最多 [kStatusMonitorTopThreads] 个）；平台不支持或
  /// 还没有上一次读数时为空。
  final List<ThreadGroupUsage> threads;

  /// 已有子系统探针的原始读数（SRS 原生内核、anon/file/shm……），取不到的不列。
  final List<String> memoryNotes;

  /// 单核口径（100% = 一个核跑满）。
  double? get cpuPercentOfOneCore =>
      cpuPercent == null ? null : cpuPercent! * cores;
}

/// 这一秒算不算卡顿：UI 线程被堵 ≥100 ms，或有一帧构建 / 光栅 ≥50 ms（肉眼可见的顿），
/// 或一秒内 ≥5 帧超预算（持续掉帧）。
bool isStutterSample(StatusSample s) =>
    s.uiLagMs >= 100 ||
    math.max(s.frames.worstBuildMs, s.frames.worstRasterMs) >= 50 ||
    s.frames.jankFrames >= 5;

/// 一段卡顿：连续判为卡顿的几秒合成一条。[sample] 是第一秒的采样（页面 / 动画 / 线程都在
/// 那一秒取），其余字段是整段的汇总。
@immutable
class StutterEvent {
  StutterEvent({
    required this.sample,
    required this.pages,
    required this.tickers,
    DateTime? end,
    this.seconds = 1,
    int? worstLagMs,
    double? worstFrameMs,
    int? jankFrames,
    this.context = const <String>[],
  }) : end = end ?? sample.time,
       worstLagMs = worstLagMs ?? sample.uiLagMs,
       worstFrameMs =
           worstFrameMs ??
           math.max(sample.frames.worstBuildMs, sample.frames.worstRasterMs),
       jankFrames = jankFrames ?? sample.frames.jankFrames;

  final StatusSample sample;
  final List<String> pages;

  /// widget 类型名 → 活跃 ticker 数（动画在跑就会逐帧出帧）。
  final Map<String, int> tickers;

  /// 最后一秒卡顿采样的时刻。
  final DateTime end;

  /// 这段包含几秒卡顿采样。
  final int seconds;

  /// 整段最大的 UI 线程延迟。
  final int worstLagMs;

  /// 整段最慢一帧（构建或光栅，毫秒）。
  final double worstFrameMs;

  /// 整段超预算帧数合计。
  final int jankFrames;

  /// 段结束时附上的上下文（操作轨迹、深度归因），每条一行；段还开着时为空。
  final List<String> context;

  /// 第一秒采样窗口的开始时刻（采样时刻往前一个间隔）。
  DateTime get start => sample.time.subtract(kStatusMonitorInterval);

  /// 并入下一秒卡顿采样。
  StutterEvent extend(StatusSample next) => StutterEvent(
    sample: sample,
    pages: pages,
    tickers: tickers,
    end: next.time,
    seconds: seconds + 1,
    worstLagMs: math.max(worstLagMs, next.uiLagMs),
    worstFrameMs: math.max(
      worstFrameMs,
      math.max(next.frames.worstBuildMs, next.frames.worstRasterMs),
    ),
    jankFrames: jankFrames + next.frames.jankFrames,
    context: context,
  );

  /// 收尾：附上上下文。
  StutterEvent withContext(List<String> lines) => StutterEvent(
    sample: sample,
    pages: pages,
    tickers: tickers,
    end: end,
    seconds: seconds,
    worstLagMs: worstLagMs,
    worstFrameMs: worstFrameMs,
    jankFrames: jankFrames,
    context: lines,
  );
}

/// 采样所需的平台读数，测试里替换。
@immutable
class StatusMonitorSources {
  const StatusMonitorSources({
    required this.cpuMicros,
    required this.rssBytes,
    required this.windowsMemory,
    required this.nativeHeapMb,
    required this.imageCache,
    required this.cores,
    required this.refreshRate,
    this.threadTimes,
    this.uiActivity,
    this.memoryNotes,
    this.foreground,
  });

  static StatusMonitorSources platform() => StatusMonitorSources(
    cpuMicros: processCpuTimeMicros,
    rssBytes: () => ProcessInfo.currentRss,
    windowsMemory: readWindowsMemory,
    nativeHeapMb: nativeHeapAllocatedMb,
    imageCache: () => PaintingBinding.instance.imageCache,
    cores: Platform.numberOfProcessors,
    refreshRate: _currentRefreshRate,
    threadTimes: _platformThreadTimes,
    uiActivity: () => scanUiActivity(WidgetsBinding.instance.rootElement),
    memoryNotes: _platformMemoryNotes,
    foreground: _platformForeground,
  );

  final int? Function() cpuMicros;
  final int Function() rssBytes;
  final WindowsMemoryReading? Function() windowsMemory;
  final int? Function() nativeHeapMb;
  final ImageCache Function() imageCache;
  final int cores;
  final double Function() refreshRate;

  /// 开始采样时调用一次，得到各线程累计 CPU 的读数来源（后台读），停止采样时 close；
  /// null = 不读。
  final ThreadCpuSource Function()? threadTimes;

  /// 当前可见页面与活跃动画（只在卡顿那一秒调用）；null = 不扫。
  final UiActivitySnapshot Function()? uiActivity;

  /// 子系统内存读数；null = 不读。
  final List<String> Function()? memoryNotes;

  /// app 此刻是否在前台（resumed / inactive）；null = 视为一直在前台、也不挂生命周期监听。
  final bool Function()? foreground;
}

bool _platformForeground() {
  final AppLifecycleState? state = SchedulerBinding.instance.lifecycleState;
  return state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;
}

/// 在主 isolate 上取一次自身线程 id（= UI 线程），后台 isolate 读线程时据此标出 UI 线程。
ThreadCpuSource _platformThreadTimes() =>
    ThreadCpuWorker(uiThreadId: currentThreadId());

List<String> _platformMemoryNotes() {
  final List<String> out = <String>[];
  for (final String? Function() probe in <String? Function()>[
    processRssBreakdownProbe,
    srsMemoryProbe,
  ]) {
    // 不包 try：两个探针自己把「这个平台没有这项读数」折成 null；剩下会抛的只有 fushi_fsrs
    // 加载不了（硬依赖，部署缺陷），那不是「这一项不列」。
    final String? v = probe();
    if (v != null && v.isNotEmpty) out.add(v);
  }
  return out;
}

double _currentRefreshRate() {
  final double rate =
      SchedulerBinding
          .instance
          .platformDispatcher
          .views
          .firstOrNull
          ?.display
          .refreshRate ??
      60;
  return rate > 0 ? rate : 60;
}

/// 状态监测的采样器 + 悬浮小窗偏好。
class StatusMonitor extends ChangeNotifier {
  /// [nowMicros] 是单调时钟（微秒），测试里替换；默认取一个常驻运行的 [Stopwatch]。
  StatusMonitor({StatusMonitorSources? sources, int Function()? nowMicros})
    : _sources = sources {
    _now = nowMicros ?? () => _watch.elapsedMicroseconds;
  }

  static final StatusMonitor instance = StatusMonitor();

  static const String _overlayKey = 'status_monitor_overlay_enabled';
  static const String _cornerKey = 'status_monitor_overlay_corner';

  StatusMonitorSources? _sources;
  StatusMonitorSources get _src => _sources ??= StatusMonitorSources.platform();
  final Stopwatch _watch = Stopwatch()..start();
  late final int Function() _now;

  final ListQueue<StatusSample> _history = ListQueue<StatusSample>();
  final ListQueue<StutterEvent> _stutters = ListQueue<StutterEvent>();
  final List<(int, int)> _pendingFrames = <(int, int)>[];
  Timer? _timer;
  int _holders = 0;
  int _lightHolders = 0;

  /// [_stutters] 的最后一段是否还开着（上一个采样点也是卡顿）。
  bool _episodeOpen = false;

  /// 自上一个采样点以来 app 是否离开过前台（这一拍的计时器延迟不可信）。
  bool _leftForeground = false;
  AppLifecycleListener? _lifecycle;

  /// 一段卡顿结束（已附上下文）时调用；卡顿黑匣子据此落盘。
  void Function(StutterEvent event)? onStutterEpisodeClosed;

  /// 一段卡顿结束时取 [from, to] 之间的上下文行（操作轨迹、深度归因）；null = 不附。卡顿黑匣子装上。
  List<String> Function(DateTime from, DateTime to)? stutterContext;
  int? _lastCpuMicros;
  int _lastTickMicros = 0;
  ThreadCpuSource? _threadSource;
  List<ThreadCpuTime>? _lastThreads;
  int _lastThreadMicros = 0;
  bool _sampling = false;

  /// 每次开始采样加一：停掉又重开后，上一轮还在后台读的线程结果作废。
  int _generation = 0;

  bool _overlayEnabled = false;
  StatusMonitorOverlayCorner _corner = StatusMonitorOverlayCorner.topRight;

  /// 悬浮小窗是否开着（持久化）。
  bool get overlayEnabled => _overlayEnabled;

  /// 悬浮小窗所在角落（持久化）。
  StatusMonitorOverlayCorner get overlayCorner => _corner;

  /// 是否正在采样（任一档）。
  bool get running => _timer != null;

  /// 是否在完整档（有人在看状态页 / 悬浮小窗）。
  bool get fullSampling => _holders > 0;

  /// 历史采样点，旧在前。
  List<StatusSample> get history => List<StatusSample>.unmodifiable(_history);

  /// 卡顿记录，新在前。
  List<StutterEvent> get stutters =>
      List<StutterEvent>.unmodifiable(_stutters.toList().reversed);

  /// 最近一个采样点；还没采过为 null。
  StatusSample? get latest => _history.isEmpty ? null : _history.last;

  /// 启动时读一次偏好；悬浮小窗开着就直接开始采样。
  Future<void> init() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    _overlayEnabled = prefs.getBool(_overlayKey) ?? false;
    final int cornerIndex =
        prefs.getInt(_cornerKey) ?? StatusMonitorOverlayCorner.topRight.index;
    _corner =
        StatusMonitorOverlayCorner.values[cornerIndex.clamp(
          0,
          StatusMonitorOverlayCorner.values.length - 1,
        )];
    if (_overlayEnabled) acquire();
    notifyListeners();
  }

  /// 开 / 关悬浮小窗。
  Future<void> setOverlayEnabled(bool value) async {
    if (value == _overlayEnabled) return;
    _overlayEnabled = value;
    if (value) {
      acquire();
    } else {
      release();
    }
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_overlayKey, value);
  }

  /// 改悬浮小窗角落。
  Future<void> setOverlayCorner(StatusMonitorOverlayCorner corner) async {
    if (corner == _corner) return;
    _corner = corner;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_cornerKey, corner.index);
  }

  /// 清空卡顿记录。
  void clearStutters() {
    if (_stutters.isEmpty) return;
    _stutters.clear();
    _episodeOpen = false;
    notifyListeners();
  }

  /// 有人要看（完整档）：第一个持有者到来时开始采样，或从轻量档升上来。与 [release] 成对调用。
  void acquire() {
    _holders++;
    if (_holders != 1) return;
    if (_timer == null) {
      _start();
    } else {
      _openThreads();
    }
  }

  /// 不看了：最后一个完整档持有者离开时停止采样，或退回轻量档（黑匣子还在用时）。历史保留，
  /// 下次打开还能看到之前的曲线。
  void release() {
    if (_holders == 0) return;
    _holders--;
    if (_holders != 0) return;
    if (_lightHolders == 0) {
      _stop();
    } else {
      _closeThreads();
    }
  }

  /// 轻量档持有（卡顿黑匣子常驻）。与 [releaseLight] 成对调用。
  void acquireLight() {
    _lightHolders++;
    if (_lightHolders == 1 && _timer == null) _start();
  }

  /// 见 [acquireLight]。
  void releaseLight() {
    if (_lightHolders == 0) return;
    _lightHolders--;
    if (_lightHolders == 0 && _holders == 0) _stop();
  }

  void _start() {
    _generation++;
    _lastTickMicros = _now();
    _lastCpuMicros = _readCpu();
    _leftForeground = false;
    _pendingFrames.clear();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    if (_src.foreground != null) {
      _lifecycle = AppLifecycleListener(onStateChange: _onLifecycle);
    }
    _timer = Timer.periodic(kStatusMonitorInterval, (_) => sample());
    if (fullSampling) _openThreads();
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _lifecycle?.dispose();
    _lifecycle = null;
    _pendingFrames.clear();
    _closeThreads();
    _closeEpisode();
  }

  void _openThreads() {
    if (_threadSource != null) return;
    _generation++;
    _lastThreads = null;
    _threadSource = _openThreadSource();
    unawaited(_readThreads(_generation));
  }

  void _closeThreads() {
    _lastThreads = null;
    _threadSource?.close();
    _threadSource = null;
  }

  void _onLifecycle(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _leftForeground = true;
    }
  }

  bool _isForeground() {
    try {
      return _src.foreground?.call() ?? true;
    } on Object {
      return true;
    }
  }

  ThreadCpuSource? _openThreadSource() {
    try {
      return _src.threadTimes?.call();
    } on Object {
      return null;
    }
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final FrameTiming t in timings) {
      _pendingFrames.add((
        t.buildDuration.inMicroseconds,
        t.rasterDuration.inMicroseconds,
      ));
    }
  }

  int? _readCpu() {
    try {
      return _src.cpuMicros();
    } on Object {
      return null;
    }
  }

  /// 读一次各线程 CPU，与上一次比出各线程组占用；第一次（或读失败）返回空表。
  Future<List<ThreadGroupUsage>> _readThreads(int generation) async {
    final ThreadCpuSource? source = _threadSource;
    if (source == null) return const <ThreadGroupUsage>[];
    final List<ThreadCpuTime> now;
    try {
      now = await source.read();
    } on Object {
      return const <ThreadGroupUsage>[];
    }
    if (generation != _generation) return const <ThreadGroupUsage>[];
    final int t = _now();
    final List<ThreadCpuTime>? before = _lastThreads;
    final int wall = t - _lastThreadMicros;
    _lastThreads = now;
    _lastThreadMicros = t;
    if (before == null) return const <ThreadGroupUsage>[];
    final List<ThreadGroupUsage> all = summarizeThreadCpu(
      before,
      now,
      wallMicros: wall,
    );
    return all.length <= kStatusMonitorTopThreads
        ? all
        : all.sublist(0, kStatusMonitorTopThreads);
  }

  /// 采一个点（周期计时器调用；测试里直接调）。上一次还没采完（后台读线程未返回）时跳过。
  @visibleForTesting
  Future<void> sample() async {
    if (_sampling) return;
    _sampling = true;
    try {
      await _sample();
    } finally {
      _sampling = false;
    }
  }

  Future<void> _sample() async {
    final StatusMonitorSources src = _src;
    final int generation = _generation;
    final int nowMicros = _now();
    final int wall = nowMicros - _lastTickMicros;
    final int lagMs = ((wall - kStatusMonitorInterval.inMicroseconds) / 1000)
        .round()
        .clamp(0, 1 << 31);
    _lastTickMicros = nowMicros;

    final int? cpu = _readCpu();
    final double? cpuPercent = computeCpuPercent(
      previousCpuMicros: _lastCpuMicros,
      currentCpuMicros: cpu,
      wallMicros: wall,
      cores: src.cores,
    );
    _lastCpuMicros = cpu;

    // 离开过前台（或此刻不在前台）的这一拍，计时器延迟是系统推迟造成的，不算卡顿。
    final bool trustLag = !_leftForeground && _isForeground();
    _leftForeground = false;

    // 内存探针只在完整档读（轻量档只留 O(1) 读数）。
    WindowsMemoryReading? win;
    int? heap;
    List<String> notes = const <String>[];
    if (fullSampling) {
      try {
        win = src.windowsMemory();
      } on Object {
        win = null;
      }
      try {
        heap = src.nativeHeapMb();
      } on Object {
        heap = null;
      }
      // 不兜底（见 [_platformMemoryNotes]）：读数来源抛的是原生库加载失败，交给调用方的错误通道。
      notes = src.memoryNotes?.call() ?? const <String>[];
    }

    final double rate = src.refreshRate();
    final int budgetMicros = (1000000 / rate).round();
    final FrameWindowStats frames = summarizeFrames(
      _pendingFrames,
      budgetMicros: budgetMicros,
    );
    _pendingFrames.clear();
    final ImageCache cache = src.imageCache();
    final int rss = src.rssBytes();
    final DateTime time = DateTime.now();

    final List<ThreadGroupUsage> threads = await _readThreads(generation);
    // 后台读线程期间被停掉（关页 / 关小窗）：这一点不要了。
    if (generation != _generation || !running) return;

    final StatusSample sample = StatusSample(
      time: time,
      cpuPercent: cpuPercent,
      cores: src.cores,
      rssBytes: rss,
      privateBytes: win?.privateBytes,
      nativeHeapMb: heap,
      systemAvailBytes: win?.availPhysBytes,
      systemTotalBytes: win?.totalPhysBytes,
      imageCacheBytes: cache.currentSizeBytes,
      imageCacheLive: cache.liveImageCount,
      frames: frames,
      frameBudgetMs: budgetMicros / 1000,
      uiLagMs: lagMs,
      threads: threads,
      memoryNotes: notes,
    );
    _history.addLast(sample);
    while (_history.length > kStatusMonitorHistoryLength) {
      _history.removeFirst();
    }
    if (trustLag && !_looksSuspended(sample) && isStutterSample(sample)) {
      _recordStutter(sample);
    } else {
      _closeEpisode();
    }
    // 轻量档（卡顿黑匣子常驻、状态页未开且悬浮小窗关闭）只靠
    // onStutterEpisodeClosed 落盘，没有 UI 监听实时采样；此时每秒通知会唤醒
    // 根层监听者在完全静止的页面上每 1 秒排一帧（BUG-5583 / #5589）。
    if (fullSampling) notifyListeners();
  }

  /// 长延迟而期间几乎没用 CPU：进程被挂起（系统睡眠 / 调试器），不是卡顿。
  static bool _looksSuspended(StatusSample s) {
    if (s.uiLagMs < kStatusMonitorSuspendLagMs) return false;
    final double? oneCore = s.cpuPercentOfOneCore;
    return oneCore == null ||
        oneCore < kStatusMonitorSuspendCpuPercentOfOneCore;
  }

  void _recordStutter(StatusSample sample) {
    if (_episodeOpen && _stutters.isNotEmpty) {
      final StutterEvent extended = _stutters.removeLast().extend(sample);
      _stutters.addLast(extended);
      if (extended.seconds >= kStatusMonitorStutterEpisodeMaxSeconds) {
        _closeEpisode();
      }
      return;
    }
    UiActivitySnapshot? ui;
    try {
      ui = _src.uiActivity?.call();
    } on Object {
      ui = null;
    }
    _stutters.addLast(
      StutterEvent(
        sample: sample,
        pages: ui?.pages ?? const <String>[],
        tickers: ui?.tickers ?? const <String, int>{},
      ),
    );
    _episodeOpen = true;
    while (_stutters.length > kStatusMonitorStutterLimit) {
      _stutters.removeFirst();
    }
  }

  /// 结束开着的那段：附上下文、通知监听者。
  void _closeEpisode() {
    if (!_episodeOpen) return;
    _episodeOpen = false;
    if (_stutters.isEmpty) return;
    final StutterEvent open = _stutters.removeLast();
    List<String> lines = const <String>[];
    final List<String> Function(DateTime, DateTime)? context = stutterContext;
    if (context != null) {
      try {
        lines = context(open.start, open.end);
      } on Object {
        lines = const <String>[];
      }
    }
    final StutterEvent closed = open.withContext(lines);
    _stutters.addLast(closed);
    try {
      onStutterEpisodeClosed?.call(closed);
    } on Object {
      // 落盘失败不影响采样。
    }
  }

  /// 立刻结束正在进行的那段卡顿（「标记刚才卡了」要把它一并写进去）。
  void flushOpenStutter() => _closeEpisode();

  /// 把当前历史与卡顿记录写成纯文本（复制给开发者用）。
  String describeHistory() {
    final StringBuffer b = StringBuffer()
      ..writeln(
        'time cpu% rssMB privMB heapMB sysAvailMB imgMB frames jank '
        'buildMaxMs rasterMaxMs uiLagMs threads(1core%)',
      );
    for (final StatusSample s in _history) {
      b.writeln(_describeSample(s));
    }
    if (_stutters.isNotEmpty) {
      b.writeln('\nstutters:');
      for (final StutterEvent e in _stutters) {
        b.write(describeStutter(e));
      }
    }
    final StatusSample? last = latest;
    if (last != null && last.memoryNotes.isNotEmpty) {
      b.writeln('\nmemory: ${last.memoryNotes.join(' ')}');
    }
    return b.toString();
  }

  /// 一段卡顿的多行文本（状态页复制、黑匣子落盘共用）：首行汇总，其后缩进的上下文行。
  static String describeStutter(StutterEvent e) {
    final StringBuffer b = StringBuffer()
      ..write(_hms(e.sample.time))
      ..write(e.seconds > 1 ? '~${_hms(e.end)} (${e.seconds}s)' : '')
      ..writeln(
        ' lag=${e.worstLagMs}ms jank=${e.jankFrames} '
        'worstFrame=${e.worstFrameMs.toStringAsFixed(1)}ms '
        'build=${e.sample.frames.worstBuildMs.toStringAsFixed(1)}ms '
        'raster=${e.sample.frames.worstRasterMs.toStringAsFixed(1)}ms '
        'cpu1core=${e.sample.cpuPercentOfOneCore?.toStringAsFixed(0) ?? '-'}% '
        'page=[${e.pages.join('>')}] '
        'tick=[${e.tickers.isEmpty ? '' : describeTickerOwners(e.tickers)}] '
        'threads=[${describeThreadGroups(e.sample.threads)}]',
      );
    for (final String line in e.context) {
      b.writeln('  $line');
    }
    return b.toString();
  }

  /// 最近 [seconds] 个采样点（表头 + 每点一行，「标记刚才卡了」用）。
  List<String> describeRecentSamples(int seconds) {
    final List<StatusSample> all = _history.toList();
    final int from = math.max(0, all.length - seconds);
    return <String>[
      'time cpu% rssMB privMB heapMB sysAvailMB imgMB frames jank '
          'buildMaxMs rasterMaxMs uiLagMs threads(1core%)',
      for (final StatusSample s in all.sublist(from)) _describeSample(s),
    ];
  }

  static String _hms(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  static String _describeSample(StatusSample s) {
    String mb(int? bytes) => bytes == null ? '-' : '${bytes >> 20}';
    return <String>[
      _hms(s.time),
      s.cpuPercent?.toStringAsFixed(1) ?? '-',
      mb(s.rssBytes),
      mb(s.privateBytes),
      s.nativeHeapMb?.toString() ?? '-',
      mb(s.systemAvailBytes),
      mb(s.imageCacheBytes),
      '${s.frames.frames}',
      '${s.frames.jankFrames}',
      s.frames.worstBuildMs.toStringAsFixed(1),
      s.frames.worstRasterMs.toStringAsFixed(1),
      '${s.uiLagMs}',
      '[${describeThreadGroups(s.threads, max: 3)}]',
    ].join(' ');
  }

  /// 测试收尾：停采样、清历史与持有计数。
  @visibleForTesting
  void resetForTest() {
    if (_timer != null) _stop();
    _holders = 0;
    _lightHolders = 0;
    _episodeOpen = false;
    onStutterEpisodeClosed = null;
    stutterContext = null;
    _history.clear();
    _stutters.clear();
    _overlayEnabled = false;
    _corner = StatusMonitorOverlayCorner.topRight;
  }
}

/// `1.ui 85%; 1.raster 30%; DartWorker×4 12%`：线程组单核口径占用。
String describeThreadGroups(List<ThreadGroupUsage> groups, {int max = 8}) =>
    groups
        .take(max)
        .map(
          (ThreadGroupUsage g) =>
              '${g.group.isEmpty ? '?' : g.group}'
              '${g.threads > 1 ? '×${g.threads}' : ''} '
              '${g.percentOfOneCore.toStringAsFixed(0)}%',
        )
        .join('; ');
