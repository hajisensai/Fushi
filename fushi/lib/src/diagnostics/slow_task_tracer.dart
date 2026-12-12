// 卡顿黑匣子的「深度归因」（设置 › 诊断，默认关闭；用户 2026-11-29 拍板）。
//
// release 包里没有 Dart profiler（product 模式不编进采样器），卡顿当时主 isolate 又被堵着，
// 事后拿不到「卡住那一刻的 Dart 栈」。这里退而记两类**起点**：
//
// 1. 慢任务：主 isolate 上每个从事件循环进来的回调（计时器、微任务、Future / Stream 续体）
//    在**登记**时抓一份调用栈（[ZoneSpecification] 的 register*Callback 钩子），执行时计时；
//    单次执行 ≥ [kSlowTaskThreshold] 的记下「耗时 + 登记它的调用点」。引擎直接调进来的入口
//    （平台消息、指针包等，经 `zone.run*` 而不经登记）按回调本身的名字记。
// 2. 慢帧：一帧 UI 线程总耗时 ≥ [kSlowFrameThreshold] 时，拆成动画（瞬时帧回调）、构建 /
//    其它、布局、合成位、绘制、语义、帧后回调几段（[FushiWidgetsFlutterBinding] 与
//    [PhaseTimedRootPipelineOwner] 上计时），附上这帧里第一个弄脏元素的 setState 调用点，
//    以及其中 ≥ [kSlowFrameCallbackThreshold] 的单个动画 / 帧后回调的登记点。
//
// 局限（写进用户可见说明）：记的是卡顿**从哪里开始**，不是卡顿期间最费时的那一步——一帧构建
// 慢能说出是谁要的重建，说不出是哪个控件建得慢；卡在原生 / 系统等待里（GC 安全点、插件同步
// 调用）的只能看到入口，原生栈仍要靠 Windows 上的手动抓栈装置。
//
// 开销：关着时 zone 钩子只多一次布尔判断；开着时每次登记多抓一次栈（几微秒），所以默认关、
// 只在排查时开。开关即时生效（只影响打开之后登记的回调），不用重启。

import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

/// 单个任务执行超过这个时长记为慢任务。
const Duration kSlowTaskThreshold = Duration(milliseconds: 50);

/// 一帧 UI 线程总耗时（瞬时帧回调 + 持久帧回调 + 帧后回调）超过这个时长记为慢帧。
const Duration kSlowFrameThreshold = Duration(milliseconds: 50);

/// 慢帧里单个动画 / 帧后回调超过这个时长单独点名。
const Duration kSlowFrameCallbackThreshold = Duration(milliseconds: 8);

/// 最多保留几条慢任务 / 慢帧记录（旧的先丢）。
const int kSlowTaskRecordLimit = 200;

/// 调用点最多取几个应用栈帧。
const int kSlowTaskOriginFrames = 3;

/// 一条慢任务 / 慢帧记录。[origin] 是登记点的原始栈（格式化推迟到输出时，记录时不做字符串活）；
/// [detail] 是已成文的部分（入口名、分段耗时）。
@immutable
class SlowTaskRecord {
  const SlowTaskRecord({
    required this.at,
    required this.micros,
    required this.kind,
    this.detail = '',
    this.origin,
  });

  /// 结束时刻（墙钟）。
  final DateTime at;
  final int micros;

  /// `task` / `entry` / `frame` / `input`。
  final String kind;
  final String detail;
  final StackTrace? origin;

  /// 开始时刻（墙钟，按耗时倒推）。
  DateTime get start => at.subtract(Duration(microseconds: micros));

  /// 一行描述：`task 182ms ← ReaderController._relayout (reader_controller.dart:812) < …`。
  String describe() {
    final StringBuffer b = StringBuffer()
      ..write('$kind ${(micros / 1000).toStringAsFixed(0)}ms');
    if (detail.isNotEmpty) b.write(' $detail');
    final StackTrace? st = origin;
    if (st != null) b.write(' ← ${describeStackOrigin(st)}');
    return b.toString();
  }
}

/// 从栈里取最多 [maxFrames] 个应用自己的栈帧，`函数 (文件:行)` 用 ` < ` 相连（调用方在右）。
/// 不用 `函数@文件:行`：反馈日志脱敏会把 `x@y.dart:n` 当邮箱抹掉。
///
/// 整栈都是框架 / SDK 时退回栈顶几帧（`~` 开头）；栈是非符号化格式（iOS 包带
/// `--split-debug-info`，帧是 `#00 abs … virt …`）时原样保留前几行，可用该构建的符号离线还原。
String describeStackOrigin(
  StackTrace stack, {
  int maxFrames = kSlowTaskOriginFrames,
}) {
  final RegExp frame = RegExp(r'^#\d+\s+(.+?) \((.+?):(\d+)(?::\d+)?\)$');
  final List<String> app = <String>[];
  final List<String> framework = <String>[];
  final List<String> raw = <String>[];
  for (final String line in stack.toString().split('\n')) {
    final String trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final RegExpMatch? m = frame.firstMatch(trimmed);
    if (m == null) {
      if (trimmed.startsWith('#') && raw.length < maxFrames + 3) {
        raw.add(trimmed.replaceAll(RegExp(r'\s+'), ' '));
      }
      continue;
    }
    final String uri = m.group(2)!;
    if (uri.endsWith('/slow_task_tracer.dart') ||
        uri.endsWith('/fushi_binding.dart') ||
        uri.endsWith('/ui_activity_probe.dart')) {
      continue;
    }
    final String file = uri.substring(uri.lastIndexOf('/') + 1);
    final String text = '${m.group(1)} ($file:${m.group(3)})';
    if (_isFrameworkUri(uri)) {
      if (framework.length < maxFrames) framework.add(text);
      continue;
    }
    app.add(text);
    if (app.length >= maxFrames) break;
  }
  if (app.isNotEmpty) return app.join(' < ');
  if (framework.isNotEmpty) return '~${framework.join(' < ')}';
  if (raw.isNotEmpty) return raw.join(' | ');
  return '?';
}

bool _isFrameworkUri(String uri) =>
    uri.startsWith('dart:') ||
    uri.startsWith('package:flutter/') ||
    uri.startsWith('package:material_ui/') ||
    uri.startsWith('package:cupertino_ui/') ||
    uri.startsWith('package:flutter_riverpod/') ||
    uri.startsWith('package:riverpod/') ||
    uri.startsWith('package:stack_trace/');

/// 深度归因的状态与记录（进程内单例式的静态类：zone 钩子与 binding 覆写都要无对象地访问）。
abstract final class SlowTaskTracer {
  static bool _enabled = false;

  /// 是否在记。关掉时已包过的回调照常跑、只是不再计时之外的事都不做（见 [_finish]）。
  static bool get enabled => _enabled;
  static set enabled(bool value) {
    _enabled = value;
    if (!value) _resetFrame();
  }

  static final Stopwatch _clock = Stopwatch()..start();
  static final ListQueue<SlowTaskRecord> _records = ListQueue<SlowTaskRecord>();

  /// 本 isolate 上正在执行的被计时任务层数。
  static int _depth = 0;

  /// 由本类包出来的回调（`zone.run*` 见到它们时不重复计时）。
  static final Expando<bool> _wrapped = Expando<bool>('slowTaskWrapped');

  /// 记录快照（旧在前）。
  static List<SlowTaskRecord> get records =>
      List<SlowTaskRecord>.unmodifiable(_records);

  /// 结束时刻落在 [from, to] 内的记录。
  static List<SlowTaskRecord> recordsBetween(DateTime from, DateTime to) =>
      <SlowTaskRecord>[
        for (final SlowTaskRecord r in _records)
          if (!r.at.isBefore(from) && !r.start.isAfter(to)) r,
      ];

  static int get _now => _clock.elapsedMicroseconds;

  @visibleForTesting
  static void addRecordForTest(SlowTaskRecord record) => _add(record);

  @visibleForTesting
  static void resetForTest() {
    _enabled = false;
    _records.clear();
    _depth = 0;
    _resetFrame();
  }

  static void _add(SlowTaskRecord record) {
    _records.addLast(record);
    while (_records.length > kSlowTaskRecordLimit) {
      _records.removeFirst();
    }
  }

  static void _finish(
    int startMicros,
    String kind, {
    StackTrace? origin,
    String detail = '',
  }) {
    if (!_enabled) return;
    // 只记最外层：同一段工作常被包好几层（`Timer` 在自定义 zone 里先 bindCallbackGuarded、
    // 再被根 createTimer 以新闭包登记一次），内层的耗时已含在外层里。外层的登记栈同样经过
    // 应用调用点（Timer.run → createTimer → 登记），调用点不丢。
    if (_depth > 0) return;
    final int micros = _now - startMicros;
    if (micros < kSlowTaskThreshold.inMicroseconds) return;
    // 引擎的帧入口（onBeginFrame / onDrawFrame）由慢帧记录覆盖，不再按入口记一遍。
    if (kind == 'entry' &&
        (_frameStart != null || _lastFrameEnd >= startMicros)) {
      return;
    }
    _add(
      SlowTaskRecord(
        at: DateTime.now(),
        micros: micros,
        kind: kind,
        detail: detail,
        origin: origin,
      ),
    );
  }

  // ---- zone 钩子 ----

  /// 装进 `main()` 的 `runZonedGuarded(zoneSpecification:)`：整个 app 的回调都在这个 zone 或其
  /// 子 zone 里登记 / 执行。钩子常驻、按 [enabled] 决定做不做事。
  static ZoneSpecification zoneSpecification() => const ZoneSpecification(
    registerCallback: _registerCallback,
    registerUnaryCallback: _registerUnaryCallback,
    registerBinaryCallback: _registerBinaryCallback,
    run: _run,
    runUnary: _runUnary,
    runBinary: _runBinary,
  );

  static ZoneCallback<R> _registerCallback<R>(
    Zone self,
    ZoneDelegate parent,
    Zone zone,
    R Function() f,
  ) {
    final ZoneCallback<R> registered = parent.registerCallback(zone, f);
    if (!_enabled || _wrapped[f] == true) return registered;
    final StackTrace origin = StackTrace.current;
    R wrapper() {
      final int t0 = _now;
      _depth++;
      try {
        return registered();
      } finally {
        _depth--;
        _finish(t0, 'task', origin: origin);
      }
    }

    _wrapped[wrapper] = true;
    return wrapper;
  }

  static ZoneUnaryCallback<R, T> _registerUnaryCallback<R, T>(
    Zone self,
    ZoneDelegate parent,
    Zone zone,
    R Function(T) f,
  ) {
    final ZoneUnaryCallback<R, T> registered = parent.registerUnaryCallback(
      zone,
      f,
    );
    if (!_enabled || _wrapped[f] == true) return registered;
    final StackTrace origin = StackTrace.current;
    R wrapper(T arg) {
      final int t0 = _now;
      _depth++;
      try {
        return registered(arg);
      } finally {
        _depth--;
        _finish(t0, 'task', origin: origin);
      }
    }

    _wrapped[wrapper] = true;
    return wrapper;
  }

  static ZoneBinaryCallback<R, T1, T2> _registerBinaryCallback<R, T1, T2>(
    Zone self,
    ZoneDelegate parent,
    Zone zone,
    R Function(T1, T2) f,
  ) {
    final ZoneBinaryCallback<R, T1, T2> registered = parent
        .registerBinaryCallback(zone, f);
    if (!_enabled || _wrapped[f] == true) return registered;
    final StackTrace origin = StackTrace.current;
    R wrapper(T1 a, T2 b) {
      final int t0 = _now;
      _depth++;
      try {
        return registered(a, b);
      } finally {
        _depth--;
        _finish(t0, 'task', origin: origin);
      }
    }

    _wrapped[wrapper] = true;
    return wrapper;
  }

  /// 引擎直接调进来的入口（平台消息、指针包、生命周期……）不经登记，只在这里见得到。
  /// 已包过的回调、嵌套调用、帧回调（由慢帧记录覆盖）都不重复计。
  static bool _timesEntry(Function f) =>
      _enabled && _depth == 0 && _frameStart == null && _wrapped[f] != true;

  static R _run<R>(Zone self, ZoneDelegate parent, Zone zone, R Function() f) {
    if (!_timesEntry(f)) return parent.run(zone, f);
    final int t0 = _now;
    _depth++;
    try {
      return parent.run(zone, f);
    } finally {
      _depth--;
      _finish(t0, 'entry', detail: _entryName(f));
    }
  }

  static R _runUnary<R, T>(
    Zone self,
    ZoneDelegate parent,
    Zone zone,
    R Function(T) f,
    T arg,
  ) {
    if (!_timesEntry(f)) return parent.runUnary(zone, f, arg);
    final int t0 = _now;
    _depth++;
    try {
      return parent.runUnary(zone, f, arg);
    } finally {
      _depth--;
      _finish(t0, 'entry', detail: _entryName(f));
    }
  }

  static R _runBinary<R, T1, T2>(
    Zone self,
    ZoneDelegate parent,
    Zone zone,
    R Function(T1, T2) f,
    T1 a,
    T2 b,
  ) {
    if (!_timesEntry(f)) return parent.runBinary(zone, f, a, b);
    final int t0 = _now;
    _depth++;
    try {
      return parent.runBinary(zone, f, a, b);
    } finally {
      _depth--;
      _finish(t0, 'entry', detail: _entryName(f));
    }
  }

  /// `Closure: (…) => void from Function '_handlePointerDataPacket':.` → `_handlePointerDataPacket`；
  /// 匿名闭包（AOT 下没有名字）记签名。
  static String _entryName(Function f) {
    final String s = f.toString();
    final RegExpMatch? m = RegExp(r"from Function '([^']+)'").firstMatch(s);
    if (m != null) return m.group(1)!;
    return s.startsWith('Closure: ') ? s.substring('Closure: '.length) : s;
  }

  // ---- 帧分段（由 FushiWidgetsFlutterBinding / PhaseTimedRootPipelineOwner 喂）----

  static int? _frameStart;

  /// 上一帧收尾的时刻（判断某个入口是不是帧入口）。
  static int _lastFrameEnd = -1;
  static int _beginMicros = 0;
  static int _drawFrameMicros = 0;
  static int _drawTotalMicros = 0;
  static int _layoutMicros = 0;
  static int _compositingMicros = 0;
  static int _paintMicros = 0;
  static int _semanticsMicros = 0;
  static StackTrace? _firstDirty;
  static final List<String> _frameCallbacks = <String>[];

  static void _resetFrame() {
    _frameStart = null;
    _beginMicros = 0;
    _drawFrameMicros = 0;
    _drawTotalMicros = 0;
    _layoutMicros = 0;
    _compositingMicros = 0;
    _paintMicros = 0;
    _semanticsMicros = 0;
    _firstDirty = null;
    _frameCallbacks.clear();
  }

  /// `handleBeginFrame` 开始（新一帧）。
  static int beginFrameStart() {
    final int t = _now;
    _frameStart = t;
    return t;
  }

  /// `handleBeginFrame` 结束（瞬时帧回调 = 动画）。
  static void beginFrameEnd(int start) {
    _beginMicros = _now - start;
  }

  /// `handleDrawFrame` 开始；没有配对的 begin（引擎只发 draw）时也以此为帧起点。
  static int drawStart() {
    final int t = _now;
    _frameStart ??= t;
    return t;
  }

  /// `drawFrame`（持久帧回调：构建 + 渲染管线）耗时。
  static void drawFrameDone(int start) {
    _drawFrameMicros = _now - start;
  }

  /// 渲染管线某一段的耗时（[PhaseTimedRootPipelineOwner]）。
  static void pipelinePhase(String phase, int micros) {
    switch (phase) {
      case 'layout':
        _layoutMicros += micros;
      case 'compositing':
        _compositingMicros += micros;
      case 'paint':
        _paintMicros += micros;
      case 'semantics':
        _semanticsMicros += micros;
    }
  }

  /// 这一帧里第一次弄脏元素的调用栈（[UiActivityProbe] 的 onBuildScheduled 钩子转来）。
  static void noteBuildScheduled(StackTrace stack) {
    if (!_enabled) return;
    _firstDirty ??= stack;
  }

  /// 单个动画 / 帧后回调的耗时；够慢才点名。
  static void noteFrameCallback(String kind, int micros, String site) {
    if (!_enabled) return;
    if (micros < kSlowFrameCallbackThreshold.inMicroseconds) return;
    _frameCallbacks.add('$kind ${(micros / 1000).toStringAsFixed(0)}ms $site');
  }

  /// `handleDrawFrame` 结束：一帧收尾，够慢就成一条记录。
  static void drawEnd(int drawStartMicros) {
    final int? start = _frameStart;
    if (start == null) return;
    _drawTotalMicros = _now - drawStartMicros;
    final int total = _beginMicros + _drawTotalMicros;
    if (_enabled && total >= kSlowFrameThreshold.inMicroseconds) {
      final int pipeline =
          _layoutMicros + _compositingMicros + _paintMicros + _semanticsMicros;
      final int build = (_drawFrameMicros - pipeline).clamp(0, 1 << 40);
      final int post = (_drawTotalMicros - _drawFrameMicros).clamp(0, 1 << 40);
      String ms(int us) => (us / 1000).toStringAsFixed(0);
      final StringBuffer detail = StringBuffer(
        '[anim ${ms(_beginMicros)} · build/other ${ms(build)} · '
        'layout ${ms(_layoutMicros)} · compositing ${ms(_compositingMicros)} · '
        'paint ${ms(_paintMicros)} · semantics ${ms(_semanticsMicros)} · '
        'post ${ms(post)}]',
      );
      final StackTrace? dirty = _firstDirty;
      if (dirty != null) {
        detail.write(' rebuild by ${describeStackOrigin(dirty)}');
      }
      if (_frameCallbacks.isNotEmpty) {
        detail.write(' callbacks {${_frameCallbacks.join('; ')}}');
      }
      _add(
        SlowTaskRecord(
          at: DateTime.now(),
          micros: total,
          kind: 'frame',
          detail: detail.toString(),
        ),
      );
    }
    _lastFrameEnd = _now;
    _resetFrame();
  }

  /// 指针事件分发（点按回调在抬起那一刻同步跑在这里面）。
  static void noteInputDispatch(int startMicros, String event) {
    if (!_enabled || _frameStart != null) return;
    final int micros = _now - startMicros;
    if (micros < kSlowTaskThreshold.inMicroseconds) return;
    _add(
      SlowTaskRecord(
        at: DateTime.now(),
        micros: micros,
        kind: 'input',
        detail: event,
      ),
    );
  }

  /// 给 binding 覆写取当前单调时钟。
  static int get nowMicros => _now;
}

/// 根 [PipelineOwner]：渲染管线各段计时（深度归因关着时只多一次判断）。
///
/// 与框架默认的根 owner（私有 `_DefaultRootPipelineOwner`）一样不管理渲染树、只当各
/// [RenderView] owner 的父节点；`flushLayout` 等在根上调用时递归子 owner，所以根上计的是整棵树。
final class PhaseTimedRootPipelineOwner extends PipelineOwner {
  PhaseTimedRootPipelineOwner() : super(onSemanticsUpdate: _noSemantics);

  // 根 owner 不挂渲染树，没有语义树可发（与框架默认根 owner 一致）。
  static void _noSemantics(ui.SemanticsUpdate _) {
    assert(false, 'root pipeline owner has no render tree');
  }

  // 与框架默认根 owner 一致：根上不挂渲染树（各 RenderView 的 owner 是它的子节点）。
  @override
  set rootNode(RenderObject? _) {
    assert(false, 'root pipeline owner does not manage a render tree');
  }

  void _timed(String phase, VoidCallback run) {
    if (!SlowTaskTracer.enabled) {
      run();
      return;
    }
    final int t0 = SlowTaskTracer.nowMicros;
    try {
      run();
    } finally {
      SlowTaskTracer.pipelinePhase(phase, SlowTaskTracer.nowMicros - t0);
    }
  }

  @override
  void flushLayout() => _timed('layout', super.flushLayout);

  @override
  void flushCompositingBits() =>
      _timed('compositing', super.flushCompositingBits);

  @override
  void flushPaint() => _timed('paint', super.flushPaint);

  @override
  void flushSemantics() => _timed('semantics', super.flushSemantics);
}
