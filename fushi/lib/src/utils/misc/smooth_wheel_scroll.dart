import 'dart:async' show scheduleMicrotask, unawaited;
import 'dart:collection' show ListQueue;
import 'dart:io' show Platform;
import 'dart:typed_data' show Float64List;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/misc/view_display.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;

/// 粗滚轮一档才需要补间；触控板 / 高精度滚轮本来就连续上报小 delta，再套一层动画
/// 只会拖尾，走原生同步路径。
///
/// 🔴 判据按**物理像素**（BUG-2867）。引擎发的是物理像素、框架 converter 再除以
/// devicePixelRatio 才交给 [PointerScrollEvent.scrollDelta]：
/// - Windows（flutter_window.cc `UpdateScrollOffsetMultiplier`）一档 =
///   `行数 × 100/3` 物理 px，系统默认 3 行即 100；
/// - Linux（fl_scrolling_manager.cc）一档 = `53 × 缩放` 物理 px。
///
/// 旧判据是逻辑 px `>= 80`：Windows 150% 缩放一档只剩 66.7、200% 只剩 50，Linux
/// 任何缩放都是 53——全被当成触控板，根部补间在高 DPI 机器上从未生效。高精度滚轮
/// 1/8 档约 12.5 物理 px，一档最少（每次 1 行）33 物理 px，阈值取两者之间。
///
/// macOS / 移动端：触控板与 Magic Mouse 走 `PointerPanZoom*`，根本不是
/// [PointerScrollEvent]；到这里的只剩物理滚轮，一律补间。
///
/// 🔴 分类只决定**要不要补间**，不决定距离（BUG-2009）：一档走多远是系统「每次
/// 滚动行数」设置说了算，app 只补插值、不打折。
bool isCoarseDesktopPointerScrollDelta(
  double delta, {
  required double devicePixelRatio,
}) =>
    !(Platform.isWindows || Platform.isLinux) ||
    delta.abs() * devicePixelRatio >= kCoarseWheelMinPhysicalDelta;

/// 粗滚轮一档的最小物理像素（见 [isCoarseDesktopPointerScrollDelta]）。
const double kCoarseWheelMinPhysicalDelta = 30;

/// 一档滚轮从起步到停稳的滑行时长（[WheelGlideSimulation]）。
///
/// 旧值 140ms + 每档重开一条 `easeOutCubic`：连拨时（一档间隔 30～60ms）每档开头
/// 速度冲到 3Δ/T、到下一档前又衰减到四成，速度锯齿式一冲一顿，手感「一格一格」。
/// 现在滑行更长、并且**接续上一档的速度**（见 [WheelGlideSimulation]），连拨时
/// 速度连续、匀速推进；单拨首帧就走出约 15%，起步不拖。
const Duration kDesktopWheelScrollDuration = Duration(milliseconds: 240);

/// 一档滚轮的滑行轨迹：三次 Hermite 曲线，从 [from] 以 [startVelocity] 起步、在
/// [duration] 末端以速度 0 落到 [to]。
///
/// 手感要点（「无极滚动」BUG-2834 的第二版）：
/// - **速度连续**：连拨时新一档从上一档当前的速度接着走（[velocityAtLastFrame]），
///   不再每档从头冲刺再刹车；只往上补到起步冲量，不往下砍。
/// - **起步冲量**：静止起步的初速是 `2.4 Δ / T`（介于 easeOutQuad 的 2 与
///   easeOutCubic 的 3 之间）——首帧就有明显位移，尾段又比 cubic 柔。
/// - **不过冲**：初速上限 `3 Δ / T`（此时正是 easeOutCubic），超过会在末端反向。
/// - **无空帧**：`AnimationController` 第一拍的 elapsed 是 0，旧实现每档都有一帧
///   原地不动（连拨时每档一顿）。这里整条时间轴前移 [lead]（一帧），第一拍就是
///   「上一帧之后一帧」的位置。
/// - 落点精确等于 [to]（不经浮点插值），已烘焙面的物理像素格对齐不被破坏。
class WheelGlideSimulation extends Simulation {
  WheelGlideSimulation({
    required this.from,
    required this.to,
    required double startVelocity,
    Duration duration = kDesktopWheelScrollDuration,
    Duration lead = Duration.zero,
  }) : _t = duration.inMicroseconds / Duration.microsecondsPerSecond,
       _lead = lead.inMicroseconds / Duration.microsecondsPerSecond {
    final double delta = to - from;
    // 归一化初速 s = v·T/Δ；方向相反（或 Δ=0）按静止起步。
    final double s = delta == 0 ? 0 : startVelocity * _t / delta;
    _s = s.isFinite
        ? s.clamp(kWheelGlideMinStartSlope, kWheelGlideMaxStartSlope).toDouble()
        : kWheelGlideMinStartSlope;
  }

  final double from;
  final double to;
  final double _t;
  final double _lead;
  late final double _s;

  /// 最近一次被求值的时刻（= 最近一帧画出来的位置），供下一档接续速度。
  double _lastT = 0;

  /// 归一化进度；时长为 0（动效关闭）时一开始就在终点。
  double _u(double time) =>
      _t <= 0 ? 1 : ((time + _lead) / _t).clamp(0.0, 1.0).toDouble();

  @override
  double x(double time) {
    _lastT = time;
    final double u = _u(time);
    if (u >= 1) return to;
    final double u2 = u * u;
    final double u3 = u2 * u;
    // Hermite：h10·s + h01（p0 项已并进 from）。
    final double f = _s * (u3 - 2 * u2 + u) + 3 * u2 - 2 * u3;
    return from + (to - from) * f;
  }

  @override
  double dx(double time) {
    final double u = _u(time);
    if (u >= 1) return 0;
    // f'(u) = (1-u)(s + u(6-3s))
    final double fp = (1 - u) * (_s + u * (6 - 3 * _s));
    return (to - from) * fp / _t;
  }

  /// 最近一帧（最近一次 [x] 求值时刻）的速度，逻辑 px / 秒。
  double get velocityAtLastFrame => dx(_lastT);

  @override
  bool isDone(double time) => _u(time) >= 1;
}

/// 滚轮补间里画面最多落后输入几档（见 `_SmoothWheelScrollScopeState._ease`）。
/// 一档的距离取当次事件的 delta（系统「每次滚动行数」决定），所以是按档数、
/// 不按像素。
const double kWheelMaxLagSteps = 3;

/// 静止起步时的归一化初速（见 [WheelGlideSimulation]）。
const double kWheelGlideMinStartSlope = 2.4;

/// 归一化初速上限：超过 3 的三次 Hermite 会在末端反向（过冲）。
const double kWheelGlideMaxStartSlope = 3;

/// 把滚轮补间的落点对齐到**物理像素格**：返回离 [offset] 最近的、乘以
/// [physicalPixelsPerUnit]（每滚动单位对应的物理像素）后是整数的偏移；后者为 null
/// 时原样返回。
///
/// 起因（BUG-4842，视频系列墙滚轮卡顿）：Windows 一档 = 100 物理 px，但整体「界面
/// 大小」缩放是首启按窗口算出的任意小数（如 1.0051），一档实际移动 100.51 物理
/// px——落点与上一次停稳的位置差个零头，屏上所有已烘焙的面（`BakedSurface`，
/// Impeller 下手动的 raster cache）都贴不回原纹理，每一档都把整屏几十个封面面重新
/// 离屏渲染一遍。停稳位置都在同一张物理像素格上，任意两次停稳之间的位移就都是
/// 整数像素，原纹理原样可贴。
///
/// 每档距离只差不到半个物理像素，与系统「每次滚动行数」决定距离（BUG-2009）不冲突。
double snapScrollOffsetToDevicePixels(
  double offset, {
  required double? physicalPixelsPerUnit,
}) {
  final double? k = physicalPixelsPerUnit;
  if (k == null || !k.isFinite || k <= 0) return offset;
  return (offset * k).roundToDouble() / k;
}

/// 见 [SmoothWheelScrollScope.isRewinding]。全 app 只有一个根部补间层、且拉回
/// 是同步完成的，一个全局标志足够。
bool _rewinding = false;

/// 见 [SmoothWheelScrollScope.forwardPointerScroll]：本次裁决里被转发滚动的
/// position（不在指针下也照常补间）。只在同步 `pointerScroll` 期间非空。
ScrollPosition? _forwardedTarget;

/// 全 app 唯一的鼠标滚轮「无极滚动」层（BUG-2834，接替 BUG-1959/1960 的
/// `FushiScrollController`）。
///
/// Flutter 的 [ScrollPositionWithSingleContext.pointerScroll] 把一档 delta 单帧
/// `forcePixels` 过去，视觉上一格一跳。旧方案靠自定义 [ScrollController] 改写
/// `pointerScroll`，但只有显式接了它的滚动区生效——全仓 ~300 个滚动视图只有 3 个
/// 接了，没写控制器的 ListView 走 [Scrollable] 内部写死的 `ScrollController()`，
/// 根本接不进去。
///
/// 这里改在**根部**一次接住所有滚动区，不挑控制器：
/// 1. 根 [Listener] 在 [PointerSignalResolver] 裁决**之前**收到滚轮事件（命中路径
///    由内向外，`GestureBinding` 排在最后），记下「本事件正在裁决」；
/// 2. 裁决时胜出的 Scrollable 同步 `pointerScroll` → 同步发出
///    [ScrollUpdateNotification]，根 [NotificationListener] 由此拿到**是哪个
///    position、从哪到哪**；
/// 3. 同一任务的 microtask 里把它拉回起点、再补间到目标（连拨从未到达的目标继续
///    累加）。整个过程在一个任务内完成，中间不出帧，不会闪跳。
///
/// 保持原生的情况：Flutter 滚完后物理接管（PageView / 转盘吸附 → 不是空闲态）；
/// 关闭动画的无障碍设置；被别的滚动区联动、不在指针下的跟随者。
class SmoothWheelScrollScope extends StatefulWidget {
  const SmoothWheelScrollScope({required this.child, super.key});

  final Widget child;

  /// 是否正处在补间的「拉回起点」那一步（同步 `jumpTo`，期间同步发出一组
  /// start / update / end 通知，update 的 delta 与用户这一档**反向**）。
  ///
  /// 按滚动**方向**做判断的监听者必须忽略这段通知：它不是用户输入，紧接着的
  /// 补间会把位置带回目标。只读位置 / 尺寸的监听者不受影响。
  static bool get isRewinding => _rewinding;

  /// 把一档滚轮**转发**给不在指针下的 [position]（[WheelScrollForwarder] 用：
  /// 固定版面里鼠标停在非滚动区时滚它的主滚动区）。
  ///
  /// 根部补间只认指针下的滚动区（排除被监听器同步联动的跟随者），转发目标
  /// 不在指针下，直接 `pointerScroll` 会退化成单帧瞬移；经这里登记后照常补间。
  static void forwardPointerScroll(ScrollPosition position, double delta) {
    final ScrollPosition? previous = _forwardedTarget;
    _forwardedTarget = position;
    try {
      position.pointerScroll(delta);
    } finally {
      _forwardedTarget = previous;
    }
  }

  /// 把一条**不再冒泡到根部**的滚动更新交给本层补间。
  ///
  /// 菜单浮层的滚动通知会被 `MenuOverlayScrollBoundary` 截在锚点处（不让页面
  /// 把它当正文滚动，BUG-3359），截下的更新经这里补报，菜单滚轮照旧平滑。
  static void observeIsolatedScrollUpdate(
    BuildContext context,
    ScrollUpdateNotification notification,
  ) {
    context
        .findAncestorStateOfType<_SmoothWheelScrollScopeState>()
        ?._onScrollUpdate(notification);
  }

  @override
  State<SmoothWheelScrollScope> createState() => _SmoothWheelScrollScopeState();
}

class _WheelStep {
  _WheelStep(this.from, this.to);

  final double from;
  double to;
}

class _WheelEase {
  _WheelEase(this.target, this.forward, this.glide);

  final double target;
  final bool forward;

  /// 自绘的滑行轨迹；null = 回退到 `animateTo` 的那类 position（无法接续速度）。
  final WheelGlideSimulation? glide;
}

/// 诊断读 [TickerMode]，不登记依赖：`TickerMode.valuesOf` 会让被滚动的 Scrollable 依赖
/// 它，之后切页（TickerMode 翻转）就换掉整个 [ScrollPosition]，正好扰动要诊断的对象。
bool _readTickerEnabled(BuildContext context) =>
    TickerMode.getValuesNotifier(context).value.enabled;

class _SmoothWheelScrollScopeState extends State<SmoothWheelScrollScope> {
  /// 正在裁决的滚轮事件；microtask 里清空。
  PointerScrollEvent? _resolving;

  /// 本事件裁决期间被滚动的 position（指针下的那个）。
  final Map<ScrollPosition, _WheelStep> _steps = <ScrollPosition, _WheelStep>{};

  /// 飞行中的补间。完成 / 被打断后由 whenComplete 摘掉。
  final Map<ScrollPosition, _WheelEase> _eases = <ScrollPosition, _WheelEase>{};

  /// 本次手势判成粗滚轮还是细指针；null = 没有进行中的手势。按**手势**锁而不是
  /// 逐事件判：同一次拨动的尾帧可能小于阈值，逐事件判会让尾帧同步落地、掐断补间。
  bool? _gestureIsCoarse;

  /// 上一次滚轮事件的时刻；静默超过 [_kWheelGestureIdle] 视为新手势重新分类。
  /// 取调度器帧时间戳：widget 测试里 `pump(d)` 会推进它。
  Duration? _lastWheelStamp;

  static const Duration _kWheelGestureIdle = Duration(milliseconds: 200);

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollInertiaCancelEvent) {
      _onInertiaCancel();
      return;
    }
    if (event is! PointerScrollEvent) return;
    if (event.kind != PointerDeviceKind.mouse) return;
    if (!fushiMotionEnabled(context)) {
      SmoothWheelScrollDiagnostics.instance.recordSignal(
        event,
        outcome: 'skip_motion_off',
        activeEases: _eases.length,
        tickerEnabled: _readTickerEnabled(context),
      );
      return;
    }
    if (!_classifyCoarse(event)) {
      SmoothWheelScrollDiagnostics.instance.recordSignal(
        event,
        outcome: 'skip_fine_pointer',
        activeEases: _eases.length,
        tickerEnabled: _readTickerEnabled(context),
      );
      return;
    }
    _resolving = event;
    _steps.clear();
    SmoothWheelScrollDiagnostics.instance.recordSignal(
      event,
      outcome: 'resolving',
      activeEases: _eases.length,
      tickerEnabled: _readTickerEnabled(context),
    );
    scheduleMicrotask(() => _flush(event));
  }

  bool _classifyCoarse(PointerScrollEvent event) {
    final Duration now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final Duration? last = _lastWheelStamp;
    if (last == null || now - last > _kWheelGestureIdle) {
      _gestureIsCoarse = null;
    }
    _lastWheelStamp = now;
    final Offset d = event.scrollDelta;
    final double magnitude = d.dx.abs() > d.dy.abs() ? d.dx : d.dy;
    return _gestureIsCoarse ??= isCoarseDesktopPointerScrollDelta(
      magnitude,
      devicePixelRatio: View.maybeOf(context)?.devicePixelRatio ?? 1.0,
    );
  }

  /// 惯性取消（[PointerScrollInertiaCancelEvent]）：Scrollable 已在本监听之前调了
  /// `pointerScroll(0)`，把飞行中的补间掐在半路。要停的是动画，不是用户已经拨出去
  /// 的距离——直接落到既定目标，并清掉手势分类。
  void _onInertiaCancel() {
    _gestureIsCoarse = null;
    _lastWheelStamp = null;
    int cancelled = 0;
    for (final MapEntry<ScrollPosition, _WheelEase> e
        in _eases.entries.toList()) {
      final ScrollPosition p = e.key;
      // 仍在补间的（不在本次取消的命中路径上）不动。
      if (p.isScrollingNotifier.value) continue;
      _eases.remove(p);
      cancelled++;
      if (p.hasPixels && p.pixels != e.value.target) p.jumpTo(e.value.target);
    }
    SmoothWheelScrollDiagnostics.instance.recordInertiaCancel(
      cancelledCount: cancelled,
      remainingEases: _eases.length,
    );
  }

  bool _onScrollUpdate(ScrollUpdateNotification n) {
    final PointerScrollEvent? event = _resolving;
    if (event == null || n.dragDetails != null) return false;
    final BuildContext? origin = n.context;
    if (origin == null) return false;
    final ScrollableState? scrollable = Scrollable.maybeOf(origin);
    if (scrollable == null) return false;
    final ScrollPosition p = scrollable.position;
    if (!identical(p, _forwardedTarget) &&
        !_isUnderPointer(scrollable, event)) {
      return false;
    }
    final double delta = n.scrollDelta ?? 0;
    final _WheelStep? step = _steps[p];
    if (step == null) {
      _steps[p] = _WheelStep(p.pixels - delta, p.pixels);
    } else {
      step.to = p.pixels;
    }
    return false;
  }

  /// 只认指针下的滚动区：监听器里同步联动的跟随者（字幕面板跟随视频进度等）
  /// 也会在裁决期间发 update，它们不是被滚轮滚的那个。
  bool _isUnderPointer(ScrollableState scrollable, PointerScrollEvent event) {
    final RenderObject? box = scrollable.context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    return (Offset.zero & box.size).contains(box.globalToLocal(event.position));
  }

  void _flush(PointerScrollEvent event) {
    if (!identical(_resolving, event)) return;
    _resolving = null;
    final List<MapEntry<ScrollPosition, _WheelStep>> steps = _steps.entries
        .toList();
    _steps.clear();
    if (steps.isEmpty) {
      SmoothWheelScrollDiagnostics.instance.recordSignal(
        event,
        outcome: 'flush_no_steps',
        activeEases: _eases.length,
        tickerEnabled: mounted ? _readTickerEnabled(context) : null,
      );
      return;
    }
    for (final MapEntry<ScrollPosition, _WheelStep> s in steps) {
      _ease(s.key, s.value);
    }
  }

  void _ease(ScrollPosition p, _WheelStep step) {
    final double delta = step.to - step.from;
    if (delta == 0 || !p.hasContentDimensions) {
      SmoothWheelScrollDiagnostics.instance.recordEaseEvent(
        outcome: delta == 0 ? 'skip_zero_delta' : 'skip_no_dimensions',
        activeEases: _eases.length,
        tickerEnabled: mounted ? _readTickerEnabled(context) : null,
        delta: delta,
      );
      return;
    }
    // 物理已经接管（PageView / 转盘的吸附模拟）：pointerScroll 收尾的
    // goBallistic 没回到空闲，保持原生。
    if (p.isScrollingNotifier.value) {
      SmoothWheelScrollDiagnostics.instance.recordEaseEvent(
        outcome: 'skip_is_scrolling',
        activeEases: _eases.length,
        tickerEnabled: mounted ? _readTickerEnabled(context) : null,
        delta: delta,
      );
      return;
    }
    final bool forward = delta > 0;
    final _WheelEase? running = _eases[p];
    // 连拨同向：从尚未到达的目标继续累加，否则快速连拨会不断吃掉前一段。
    // 反拨：从当前视觉位置起步，一反拨就立即响应。
    final double base = running != null && running.forward == forward
        ? running.target
        : step.from;
    // Flutter 已按边界钳过：落在边上就是边，不再往回算。
    final bool atEdge =
        step.to == p.minScrollExtent || step.to == p.maxScrollExtent;
    final double target = atEdge
        ? step.to
        : snapScrollOffsetToDevicePixels(
            base + delta,
            physicalPixelsPerUnit: _physicalPixelsPerScrollUnit(p),
          ).clamp(p.minScrollExtent, p.maxScrollExtent).toDouble();
    // 拉回起点只是补间的内部步骤：发出的那条反向 ScrollUpdate 不是用户在往回
    // 滚。按滚动方向收放 chrome 的监听者（浮动工具栏 / 大标题）据
    // [SmoothWheelScrollScope.isRewinding] 忽略它，否则每拨一档都会「收起 →
    // 弹回 → 收起」（BUG-2975 的闪烁 / 回弹）。
    //
    // 画面最多落后输入 [kWheelMaxLagSteps] 档：一口气拨很多档（快速甩滚轮）时
    // 目标会远远跑在画面前面，逐档重开的滑行追不上，松手后页面还要滑一大段
    // 才停——像「输入被攒着慢慢放」。超出的部分立即落地，只把最后这几档交给
    // 滑行：总距离不变，松手后至多再滑一段 [kDesktopWheelScrollDuration]。
    final double maxLag = delta.abs() * kWheelMaxLagSteps;
    final double from = (target - step.from).abs() > maxLag
        ? target - (forward ? maxLag : -maxLag)
        : step.from;
    _rewinding = true;
    try {
      p.jumpTo(from);
    } finally {
      _rewinding = false;
    }
    if (target == from) {
      _eases.remove(p);
      SmoothWheelScrollDiagnostics.instance.recordEaseEvent(
        outcome: 'ease_noop_target_eq_from',
        activeEases: _eases.length,
        tickerEnabled: mounted ? _readTickerEnabled(context) : null,
        delta: delta,
        from: from,
        target: target,
      );
      return;
    }
    // 同向连拨接续上一档当前速度；反拨从静止起步（立即响应）。
    final double carry = running != null && running.forward == forward
        ? running.glide?.velocityAtLastFrame ?? 0
        : 0;
    // 与其它动效同一道门（减弱动态效果 / 墨水屏）：时长只取 [fushiMotionDuration]。
    final Duration duration = fushiMotionDuration(
      context,
      kDesktopWheelScrollDuration,
    );
    final Future<void> done;
    final WheelGlideSimulation? glide;
    if (p is ScrollPositionWithSingleContext) {
      glide = WheelGlideSimulation(
        from: from,
        to: target,
        startVelocity: carry,
        duration: duration,
        lead: _frameInterval(p),
      );
      final DrivenScrollActivity activity = DrivenScrollActivity.simulation(
        p,
        glide,
        vsync: p.context.vsync,
      );
      p.beginActivity(activity);
      done = activity.done;
    } else {
      // NestedScrollView 等协调式 position 不是自己的 activity 委托，走它们
      // 自己的 animateTo（协调器内部会分配给内外两层）。
      glide = null;
      done = p.animateTo(
        target,
        duration: duration,
        curve: Curves.easeOutCubic,
      );
    }
    final _WheelEase ease = _WheelEase(target, forward, glide);
    _eases[p] = ease;
    final bool? positionTickerEnabled = p.context.storageContext.mounted
        ? _readTickerEnabled(p.context.storageContext)
        : null;
    SmoothWheelScrollDiagnostics.instance.recordEaseEvent(
      outcome: 'ease_started',
      activeEases: _eases.length,
      tickerEnabled: positionTickerEnabled,
      delta: delta,
      from: from,
      target: target,
    );
    unawaited(
      done.whenComplete(() {
        final bool removed = identical(_eases[p], ease);
        if (removed) _eases.remove(p);
        SmoothWheelScrollDiagnostics.instance.recordEaseEvent(
          outcome: removed ? 'ease_done' : 'ease_superseded',
          activeEases: _eases.length,
          pixels: p.hasPixels ? p.pixels : null,
          target: target,
        );
      }),
    );
  }

  /// 一帧的时长（按 [p] 所在显示器刷新率），作为滑行轨迹的起步提前量。
  static Duration _frameInterval(ScrollPosition p) {
    final BuildContext context = p.context.storageContext;
    final double hz = displayRefreshRateOfView(
      context.mounted ? View.maybeOf(context) : null,
    );
    final double safeHz = hz >= 24 ? hz : kFallbackDisplayRefreshRate;
    return Duration(
      microseconds: (Duration.microsecondsPerSecond / safeHz).round(),
    );
  }

  /// [p] 的滚动区每滚一个单位，内容在屏幕上移动多少物理像素：设备像素比 × 祖先
  /// 变换沿滚动轴的缩放（含整体「界面大小」缩放）。变换带旋转 / 斜切 / 透视、或
  /// 滚动区不在树上时返回 null（不对齐）。
  static double? _physicalPixelsPerScrollUnit(ScrollPosition p) {
    final BuildContext context = p.context.storageContext;
    if (!context.mounted) return null;
    final RenderObject? box = context.findRenderObject();
    if (box is! RenderBox || !box.attached) return null;
    final double? dpr = View.maybeOf(context)?.devicePixelRatio;
    if (dpr == null) return null;
    final Float64List m = box.getTransformTo(null).storage;
    const double eps = 1e-9;
    if (m[1].abs() > eps ||
        m[4].abs() > eps ||
        m[3].abs() > eps ||
        m[7].abs() > eps ||
        (m[15] - 1).abs() > eps) {
      return null;
    }
    final double scale = p.axis == Axis.vertical ? m[5] : m[0];
    return scale > 0 ? scale * dpr : null;
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerSignal: _onPointerSignal,
    child: NotificationListener<ScrollUpdateNotification>(
      onNotification: _onScrollUpdate,
      child: widget.child,
    ),
  );
}

/// BUG-6232 零副作用滚轮诊断环：只记录最近 [maxEntries] 条滚轮信号与补间状态，
/// 不修改任何滚动行为。供 [JankBlackBox]（「刚才卡了」标记 / 反馈日志）附带取证，
/// 用于现场区分：
/// - 滚轮事件是否到达 Flutter（无记录 = 平台/路由层丢事件）
/// - 是否被裁决跳过（`flush_no_steps` / `skip_is_scrolling` / `skip_motion_off`）
/// - 补间是否发出但未推进（`ease_started` 后无 `ease_done` 且 `tickerMuted=true` 或
///   `transientCallbacks=0` → `Ticker` / vsync 停摆，同时解释 PageDown 失效而拖滚动条有效）。
class SmoothWheelScrollDiagnostics {
  SmoothWheelScrollDiagnostics._();

  static final SmoothWheelScrollDiagnostics instance =
      SmoothWheelScrollDiagnostics._();

  static const int maxEntries = 32;

  final ListQueue<String> _entries = ListQueue<String>(maxEntries);
  int _activeEases = 0;
  bool? _lastTickerEnabled;

  void recordSignal(
    PointerScrollEvent event, {
    required String outcome,
    required int activeEases,
    bool? tickerEnabled,
  }) {
    _activeEases = activeEases;
    if (tickerEnabled != null) _lastTickerEnabled = tickerEnabled;
    final Offset d = event.scrollDelta;
    _push(
      '$outcome dx=${d.dx.toStringAsFixed(1)} dy=${d.dy.toStringAsFixed(1)} '
      'eases=$activeEases ticker=${_fmtBool(tickerEnabled)} '
      '${_schedulerTag()}',
    );
  }

  void recordEaseEvent({
    required String outcome,
    required int activeEases,
    bool? tickerEnabled,
    double? delta,
    double? from,
    double? target,
    double? pixels,
  }) {
    _activeEases = activeEases;
    if (tickerEnabled != null) _lastTickerEnabled = tickerEnabled;
    final StringBuffer b = StringBuffer(outcome);
    if (delta != null) b.write(' d=${delta.toStringAsFixed(1)}');
    if (from != null) b.write(' from=${from.toStringAsFixed(1)}');
    if (target != null) b.write(' to=${target.toStringAsFixed(1)}');
    if (pixels != null) b.write(' px=${pixels.toStringAsFixed(1)}');
    b.write(' eases=$activeEases');
    if (tickerEnabled != null) b.write(' ticker=${_fmtBool(tickerEnabled)}');
    b.write(' ${_schedulerTag()}');
    _push(b.toString());
  }

  void recordInertiaCancel({
    required int cancelledCount,
    required int remainingEases,
  }) {
    _activeEases = remainingEases;
    _push(
      'inertia_cancel cancelled=$cancelledCount eases=$remainingEases '
      '${_schedulerTag()}',
    );
  }

  /// 当前状态摘要 + 最近事件列表；从未收到滚轮事件时返回空列表（零噪声）。
  List<String> snapshotLines() {
    if (_entries.isEmpty) return const <String>[];
    return <String>[
      'activeEases=$_activeEases '
          'tickerMuted=${_lastTickerEnabled == false} '
          'rewinding=$_rewinding ${_schedulerTag()}',
      ..._entries,
    ];
  }

  @visibleForTesting
  void resetForTest() {
    _entries.clear();
    _activeEases = 0;
    _lastTickerEnabled = null;
  }

  void _push(String line) {
    final DateTime now = DateTime.now();
    final String ts =
        '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}.'
        '${now.millisecond.toString().padLeft(3, '0')}';
    if (_entries.length >= maxEntries) _entries.removeFirst();
    _entries.addLast('$ts $line');
  }

  static String _fmtBool(bool? v) => v == null ? '?' : (v ? 'on' : 'muted');

  static String _schedulerTag() {
    final SchedulerBinding s = SchedulerBinding.instance;
    return 'phase=${s.schedulerPhase.name} tcb=${s.transientCallbackCount}';
  }
}

/// 固定版面（版面不整体滚动、只有一块主滚动区）的**滚轮转发层**：鼠标停在
/// [child] 里任何没有接住这一档滚轮的位置（状态卡、筛选行、卡片头、空白处），
/// 都把它转给 [controller] 的主滚动区——不再只有指针正好在列表上才滚得动。
///
/// 只是 [PointerSignalResolver] 里的**兜底**：命中路径由内向外登记、先登记者
/// 胜出，指针下的嵌套滚动区（列表本身、横滚 chip 行的 Shift+滚轮、侧板里的
/// 可滚内容）只要还能往这个方向滚就由它自己接，这里不抢。经
/// [SmoothWheelScrollScope.forwardPointerScroll] 转发，根部补间照常生效。
/// 只处理滚轮（[PointerScrollEvent]）：触屏拖动 / 触控板手势仍各归各的滚动区。
class WheelScrollForwarder extends StatelessWidget {
  const WheelScrollForwarder({
    required this.controller,
    required this.child,
    super.key,
  });

  /// 主滚动区的控制器；没挂上（列表为空态）或挂了多个 position 时不转发。
  final ScrollController controller;

  final Widget child;

  void _onPointerSignal(PointerSignalEvent event) {
    if (controller.positions.length != 1) return;
    registerWheelForwardFallback(event, controller.position);
  }

  @override
  Widget build(BuildContext context) => Listener(
    // 空白处（Padding / 卡片间隙）没有子组件命中，也要接住滚轮。
    behavior: HitTestBehavior.translucent,
    onPointerSignal: _onPointerSignal,
    child: child,
  );
}

/// 把滚轮 [event] 作为**兜底**转给 [target]：指针下的嵌套滚动区先登记者胜出
/// （[PointerSignalResolver]），只有没人接时才由 [target] 补间滚动。[target] 在
/// 这一方向已到头、不接受用户偏移或还没布局时不登记，留给外层。
void registerWheelForwardFallback(
  PointerSignalEvent event,
  ScrollPosition target,
) {
  if (event is! PointerScrollEvent) return;
  final ScrollPosition p = target;
  if (!p.hasContentDimensions || !p.hasPixels) return;
  if (!p.physics.shouldAcceptUserOffset(p)) return;
  double delta = p.axis == Axis.vertical
      ? event.scrollDelta.dy
      : event.scrollDelta.dx;
  if (axisDirectionIsReversed(p.axisDirection)) delta = -delta;
  if (delta == 0) return;
  final double to = (p.pixels + delta)
      .clamp(p.minScrollExtent, p.maxScrollExtent)
      .toDouble();
  // 已在这一头的边上：不登记，留给外层（与 Scrollable 自己的判据一致）。
  if (to == p.pixels) return;
  GestureBinding.instance.pointerSignalResolver.register(event, (
    PointerSignalEvent _,
  ) {
    // 登记到回调之间（同一次分发内）目标被换下 / 卸载：不再转发。
    if (!p.hasPixels || p.context.notificationContext?.mounted != true) return;
    SmoothWheelScrollScope.forwardPointerScroll(p, delta);
  });
}

/// 叠放页头（页头 / 跳转条 / 浮动工具区浮在正文上、正文铺到它们底下）的
/// **滚轮兜底层**，挂在叠放框架的根上（与设计系统无关的纯输入层）。
///
/// 页头层与正文是 Stack 里的兄弟，不在正文滚动区的命中路径上：鼠标停在页头、
/// 跳转条、页头的空白处滚滚轮，没有任何滚动区接，页面「卡住」不动。本层把这些
/// 没人接的滚轮转给这一页的主滚动区：
/// - 给了 [controller]（且只挂了一个位置）就用它；
/// - 否则认正文冒上来的**最浅一层竖向**滚动通知（含首次布局的
///   [ScrollMetricsNotification]）所属的滚动区；并排多栏时取最近滚动过的那栏。
///
/// 只是 [PointerSignalResolver] 的兜底：指针下的滚动区（正文本身、横滚 chip
/// 行的 Shift+滚轮、弹出层里的列表）能往这个方向滚就由它自己接。
class OverlayChromeWheelForwarder extends StatefulWidget {
  const OverlayChromeWheelForwarder({
    required this.child,
    this.controller,
    super.key,
  });

  /// 这一页的主滚动区；null = 从正文的滚动通知里认。
  final ScrollController? controller;

  final Widget child;

  @override
  State<OverlayChromeWheelForwarder> createState() =>
      _OverlayChromeWheelForwarderState();
}

class _OverlayChromeWheelForwarderState
    extends State<OverlayChromeWheelForwarder> {
  static bool _alive(ScrollPosition p) =>
      p.hasPixels && p.context.notificationContext?.mounted == true;

  /// 最近一次冒上来的最浅竖向滚动区及其深度。
  ScrollPosition? _learned;
  int? _learnedDepth;

  bool _onNotification(Notification notification) {
    final BuildContext? source;
    final int depth;
    final Axis axis;
    switch (notification) {
      case ScrollNotification():
        source = notification.context;
        depth = notification.depth;
        axis = notification.metrics.axis;
      case ScrollMetricsNotification():
        source = notification.context;
        depth = notification.depth;
        axis = notification.metrics.axis;
      default:
        return false;
    }
    if (source == null || axis != Axis.vertical) return false;
    final int? known = _learnedDepth;
    final ScrollPosition? current = _learned;
    if (known != null && depth > known && current != null && _alive(current)) {
      return false;
    }
    final ScrollPosition? position = Scrollable.maybeOf(source)?.position;
    if (position != null) {
      _learned = position;
      _learnedDepth = depth;
    }
    return false;
  }

  ScrollPosition? get _target {
    final ScrollController? controller = widget.controller;
    if (controller != null) {
      return controller.positions.length == 1 ? controller.position : null;
    }
    final ScrollPosition? learned = _learned;
    return learned != null && _alive(learned) ? learned : null;
  }

  void _onPointerSignal(PointerSignalEvent event) {
    final ScrollPosition? target = _target;
    if (target != null) registerWheelForwardFallback(event, target);
  }

  @override
  Widget build(BuildContext context) => Listener(
    // 页头的空白处（Padding / 胶囊间隙）没有子组件命中，也要接住滚轮。
    behavior: HitTestBehavior.translucent,
    onPointerSignal: _onPointerSignal,
    child: NotificationListener<Notification>(
      onNotification: _onNotification,
      child: widget.child,
    ),
  );
}
