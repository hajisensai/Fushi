// Fushi 设计（非墨水屏）的选择类控件：开关、分段、滑条、复选框。全部实色，不采样
// 背景、不挂着色器。
//
// 形态、尺寸与弹簧参数移植自 mochi-compose（Apache-2.0，
// https://github.com/feice11/mochi-compose）的 MochiSwitch / MochiSlider /
// MochiSegmentedControl / MochiCheckbox，配色用 Fushi 主题色。
//
// 只属于 Fushi 设计：Apple 设计系统走 `liquid_glass_widgets`，墨水屏走 Material，
// 由 `fushi_glass_toggles.dart` 分派。
library;

import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/physics.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_glow.dart';
import 'package:fushi/src/utils/components/fushi_spring_value.dart';
import 'package:liquid_glass_widgets/widgets/shared/glass_focus_region.dart'
    show GlassFocusRegion;
import 'package:material_ui/material_ui.dart';

/// Fushi 开关的轨道尺寸。
const Size kFushiSolidSwitchSize = Size(64, 28);

/// 滑块快速移动时沿运动方向拉长多少（[velocity] = 每秒走几个滑块宽）。
double _jelly(double velocity) =>
    ((velocity * 0.045).clamp(-0.10, 0.16) * 0.6).abs();

/// 拉长 [stretch] 时横向收窄到多少。
double _slim(double stretch) => 1 / (1 + stretch * 0.6);

double _mix(double a, double b, double t) => a + (b - a) * t;

// ---------------------------------------------------------------------------
// 开关
// ---------------------------------------------------------------------------

/// 实色开关：滑块开和关都是白色胶囊，轨道关 = 灰、开 = 主题色。按住时滑块胀出轨道，
/// 滑过去时拉长、到头轻轻回弹。点按与横拖都能切换。
class FushiSolidSwitch extends StatefulWidget {
  const FushiSolidSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.focusNode,
    this.autofocus = false,
    this.activeTrackColor,
    this.inactiveTrackColor,
    this.activeThumbColor,
    this.inactiveThumbColor,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final FocusNode? focusNode;
  final bool autofocus;
  final Color? activeTrackColor;
  final Color? inactiveTrackColor;
  final Color? activeThumbColor;
  final Color? inactiveThumbColor;

  @override
  State<FushiSolidSwitch> createState() => FushiSolidSwitchState();
}

class FushiSolidSwitchState extends State<FushiSolidSwitch>
    with SingleTickerProviderStateMixin {
  static const Size _thumb = Size(38, 24);
  static const double _inset = 2;
  static const double _travel = 22;

  final _SegmentsFrame _frame = _SegmentsFrame();
  late final Ticker _ticker = createTicker(_tick);
  Duration _elapsed = Duration.zero;

  /// 滑块位置（0 = 关，1 = 开，两端会冲过头）与按住的程度。
  late final FushiSpringValue _at = FushiSpringValue(widget.value ? 1 : 0);
  final FushiSpringValue _press = FushiSpringValue();
  bool _held = false;

  /// 拖动中手指对应的位置；null = 没在拖。
  double? _finger;

  double get _goal {
    final double? finger = _finger;
    if (finger == null) return widget.value ? 1 : 0;
    // 拖过两端时只跟一点点。
    final double inside = finger.clamp(0.0, 1.0);
    return inside + (finger - inside) * 0.12;
  }

  /// 滑块此刻的矩形（从左到右的布局），供测试量动效。
  @visibleForTesting
  Rect get debugThumb => _thumbRect;

  @override
  void didUpdateWidget(FushiSolidSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _wake();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  void _wake() {
    if (!fushiMotionEnabled(context)) {
      _at.jump(_goal);
      _press.jump(0);
      _frame.bump();
    } else if (!_ticker.isActive) {
      _elapsed = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final double dt = (elapsed - _elapsed).inMicroseconds / 1e6;
    _elapsed = elapsed;
    if (dt <= 0) return;
    final bool dragging = _finger != null;
    final double goal = _goal;
    final double pressed = _held ? 1 : 0;
    _at.step(
      goal,
      dt,
      response: dragging ? 0.12 : 0.36,
      damping: dragging ? 1 : 0.68,
    );
    _press.step(pressed, dt, response: 0.24, damping: 0.7);
    final bool a = _at.settle(goal);
    final bool b = _press.settle(pressed);
    if (a && b) _ticker.stop();
    _frame.bump();
  }

  void _flip() => widget.onChanged(!widget.value);

  void _hold(bool value) {
    if (_held == value) return;
    _held = value;
    _wake();
  }

  void _dragStart(DragStartDetails _) {
    _finger = _at.value;
    _hold(true);
  }

  void _dragUpdate(DragUpdateDetails details) {
    final bool rtl = Directionality.of(context) == TextDirection.rtl;
    final double dx = details.primaryDelta ?? 0;
    _finger = (_finger ?? _at.value) + (rtl ? -dx : dx) / _travel;
    _wake();
  }

  void _dragEnd([DragEndDetails? _]) {
    final double? finger = _finger;
    if (finger == null) return;
    // 先放手再报：调用方不采纳时目标就是原来的值，滑块自己退回去。
    _finger = null;
    _held = false;
    if (finger >= 0.5 != widget.value) _flip();
    _wake();
  }

  void _dragCancel() {
    _finger = null;
    _held = false;
    _wake();
  }

  Rect get _thumbRect {
    final double lift = math.max(0, _press.value);
    final double stretch = _jelly(_at.velocity * _travel / _thumb.width);
    return Rect.fromCenter(
      center: Offset(
        _inset + _thumb.width / 2 + _travel * _at.value,
        kFushiSolidSwitchSize.height / 2,
      ),
      width: _thumb.width * _mix(1, 1.22, lift) * (1 + stretch),
      height: _thumb.height * _mix(1, 1.34, lift) * _slim(stretch),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool dark = cs.brightness == Brightness.dark;
    return GlassFocusRegion(
      enabled: true,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      shape: const StadiumBorder(),
      toggled: widget.value,
      onKeyboardActivate: _flip,
      semanticOnTap: _flip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTapDown: (TapDownDetails _) => _hold(true),
          onTap: () {
            _hold(false);
            _flip();
          },
          onTapCancel: () {
            if (_finger == null) _hold(false);
          },
          onHorizontalDragStart: _dragStart,
          onHorizontalDragUpdate: _dragUpdate,
          onHorizontalDragEnd: _dragEnd,
          onHorizontalDragCancel: _dragCancel,
          child: CustomPaint(
            size: kFushiSolidSwitchSize,
            painter: _SwitchPainter(
              thumb: () => _thumbRect,
              on: () => _at.value.clamp(0.0, 1.0),
              lift: () => _press.value.clamp(0.0, 1.0),
              rtl: Directionality.of(context) == TextDirection.rtl,
              offTrack:
                  widget.inactiveTrackColor ??
                  cs.onSurface.withValues(alpha: dark ? 0.24 : 0.12),
              onTrack: widget.activeTrackColor ?? cs.primary,
              offThumb: widget.inactiveThumbColor ?? Colors.white,
              onThumb: widget.activeThumbColor ?? Colors.white,
              shadow: cs.shadow,
              frame: _frame,
            ),
          ),
        ),
      ),
    );
  }
}

/// 滑块下面那圈淡影：浅色轨道上的白滑块靠它分出边界，按住时加深。
void _paintThumbShadow(Canvas canvas, RRect body, Color shadow, double lift) =>
    canvas.drawRRect(
      body.shift(const Offset(0, 1.5)),
      Paint()
        ..color = shadow.withValues(alpha: _mix(0.14, 0.22, lift))
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    );

class _SwitchPainter extends CustomPainter {
  _SwitchPainter({
    required this.thumb,
    required this.on,
    required this.lift,
    required this.rtl,
    required this.offTrack,
    required this.onTrack,
    required this.offThumb,
    required this.onThumb,
    required this.shadow,
    required Listenable frame,
  }) : super(repaint: frame);

  final ValueGetter<Rect> thumb;
  final ValueGetter<double> on;
  final ValueGetter<double> lift;
  final bool rtl;
  final Color offTrack;
  final Color onTrack;
  final Color offThumb;
  final Color onThumb;
  final Color shadow;

  @override
  void paint(Canvas canvas, Size size) {
    final double t = on();
    Rect rect = thumb();
    if (rtl) {
      rect = Rect.fromLTRB(
        size.width - rect.right,
        rect.top,
        size.width - rect.left,
        rect.bottom,
      );
    }
    final RRect body = RRect.fromRectAndRadius(
      rect,
      Radius.circular(rect.shortestSide / 2),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Offset.zero & size,
        Radius.circular(size.height / 2),
      ),
      Paint()..color = Color.lerp(offTrack, onTrack, t)!,
    );
    _paintThumbShadow(canvas, body, shadow, lift());
    canvas.drawRRect(body, Paint()..color = Color.lerp(offThumb, onThumb, t)!);
  }

  @override
  bool shouldRepaint(_SwitchPainter old) =>
      old.rtl != rtl ||
      old.offTrack != offTrack ||
      old.onTrack != onTrack ||
      old.offThumb != offThumb ||
      old.onThumb != onThumb ||
      old.shadow != shadow;
}

// ---------------------------------------------------------------------------
// 滑条
// ---------------------------------------------------------------------------

/// 实色滑条本体：细轨 + 白色胶囊滑块。按住时滑块放大、轨道变粗，快拖时拉长，拖出
/// 两端时被拉住一点，松手弹回。点轨道跳值、次级进度、
/// 刻度由外层 `FushiAppleSlider` 补，两套设计系统同一份。
class FushiSolidSlider extends StatefulWidget {
  const FushiSolidSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    required this.onChangeStart,
    required this.onChangeEnd,
    required this.activeColor,
    required this.inactiveColor,
    required this.thumbColor,
    required this.thumbRadius,
    required this.trackHeight,
    this.divisions,
    this.label,
    this.semanticFormatterCallback,
    this.focusNode,
    this.autofocus = false,
  });

  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double> onChangeStart;
  final ValueChanged<double> onChangeEnd;
  final String? label;
  final SemanticFormatterCallback? semanticFormatterCallback;
  final Color activeColor;
  final Color inactiveColor;
  final Color thumbColor;

  /// 滑块中心距轨道两端的距离，也定滑块大小（高 1.6 倍、宽再 ×37/24，与
  /// `GlassSlider` 同一套几何，叠在上面的刻度才对得齐）。
  final double thumbRadius;
  final double trackHeight;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  State<FushiSolidSlider> createState() => FushiSolidSliderState();
}

class FushiSolidSliderState extends State<FushiSolidSlider>
    with SingleTickerProviderStateMixin {
  /// 拖出两端时轨道最多被拽长多少。
  static const double _maxPull = 10;

  final _SegmentsFrame _frame = _SegmentsFrame();
  late final Ticker _ticker = createTicker(_tick);
  Duration _elapsed = Duration.zero;
  bool _pressed = false;

  /// 滑块画在哪（0..1）、按住的程度、被拽出两端的长度（负 = 起始侧）。
  late final FushiSpringValue _at = FushiSpringValue(_fraction);
  final FushiSpringValue _lift = FushiSpringValue();
  final FushiSpringValue _pull = FushiSpringValue();
  double _pullGoal = 0;

  /// 滑块能走的长度，取自控件上一次绘制的宽。
  double _travel = 0;
  double? _dragValue;

  double get _stretch =>
      1 + _jelly(_at.velocity * _travel / (widget.thumbRadius * 37 / 15));

  /// 滑块此刻的放大与拉伸，供测试量动效。
  @visibleForTesting
  ({double lift, double stretch}) get debugThumb =>
      (lift: _lift.value, stretch: _stretch);

  /// 轨道被拽出去的长度，供测试量动效。
  @visibleForTesting
  double get debugPull => _pull.value;

  @override
  void didUpdateWidget(FushiSolidSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 播放进度这类自己往前走的值一次只挪一两个像素：直接画过去，不为它一直跑帧。
    final double moved = (_fraction - _at.value).abs() * _travel;
    if (moved < 3 && !_pressed && !_ticker.isActive) {
      _at.jump(_fraction);
      _frame.bump();
    } else if (moved > 0) {
      _wake();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  void _wake() {
    if (!fushiMotionEnabled(context)) {
      _at.jump(_fraction);
      _lift.jump(0);
      _pull.jump(0);
      _frame.bump();
    } else if (!_ticker.isActive) {
      _elapsed = Duration.zero;
      _ticker.start();
    }
  }

  void _setPressed(bool value) {
    _pressed = value;
    if (!value) _pullGoal = 0;
    _wake();
  }

  void _tick(Duration elapsed) {
    final double dt = (elapsed - _elapsed).inMicroseconds / 1e6;
    _elapsed = elapsed;
    if (dt <= 0) return;
    final double lift = _pressed ? 1 : 0;
    _at.step(_fraction, dt, response: 0.2, damping: 0.82);
    _lift.step(lift, dt, response: 0.24, damping: 0.7);
    _pull.step(_pullGoal, dt, response: 0.26, damping: 0.62);
    final bool a = _at.settle(_fraction, 2e-4);
    final bool b = _lift.settle(lift);
    final bool c = _pull.settle(_pullGoal, 0.02);
    if (a && b && c) _ticker.stop();
    _frame.bump();
  }

  bool get _enabled => widget.onChanged != null;
  double get _range => widget.max - widget.min;
  double get _fraction =>
      _range <= 0 ? 0 : ((widget.value - widget.min) / _range).clamp(0.0, 1.0);

  double _snap(double v) {
    final double clamped = v.clamp(widget.min, widget.max);
    final int? divisions = widget.divisions;
    if (divisions == null || divisions <= 0) return clamped;
    return widget.min +
        ((clamped - widget.min) / _range * divisions).roundToDouble() /
            divisions *
            _range;
  }

  double _stepped(int direction) =>
      _snap(widget.value + direction * _range / (widget.divisions ?? 10));

  void _adjust(int direction) {
    final double next = _stepped(direction);
    if (next == widget.value) return;
    widget.onChangeStart(widget.value);
    widget.onChanged?.call(next);
    widget.onChangeEnd(next);
  }

  void _measure() =>
      _travel = math.max(0, context.size!.width - widget.thumbRadius * 2);

  void _start(DragStartDetails _) {
    _measure();
    _setPressed(true);
    // 外层在这个回调里把值跳到指针下。
    widget.onChangeStart(widget.value);
  }

  void _update(DragUpdateDetails details) {
    _measure();
    if (_travel <= 0) return;
    double t = (details.localPosition.dx - widget.thumbRadius) / _travel;
    if (Directionality.of(context) == TextDirection.rtl) t = 1 - t;
    final double inside = t.clamp(0.0, 1.0);
    final double over = (t - inside) * _travel;
    _pullGoal = over.sign * _maxPull * (1 - 1 / (over.abs() * 0.05 + 1));
    t = inside;
    _wake();
    final double next = _snap(widget.min + t * _range);
    if (next == (_dragValue ?? widget.value)) return;
    _dragValue = next;
    widget.onChanged?.call(next);
  }

  void _end() {
    _setPressed(false);
    final double value = _dragValue ?? widget.value;
    _dragValue = null;
    widget.onChangeEnd(value);
  }

  void _cancel() {
    if (_pressed) _end();
  }

  String _semantic(double v) =>
      widget.semanticFormatterCallback?.call(v) ??
      '${((v - widget.min) / _range * 100).round()}%';

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final double height = widget.thumbRadius * 2 + 16;
    return Opacity(
      opacity: _enabled ? 1 : 0.38,
      child: GlassFocusRegion(
        enabled: _enabled,
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        shape: const StadiumBorder(),
        isSlider: true,
        semanticLabel: widget.label,
        semanticValue: _semantic(widget.value),
        semanticIncreasedValue: _semantic(_stepped(1)),
        semanticDecreasedValue: _semantic(_stepped(-1)),
        semanticOnIncrease: _enabled ? () => _adjust(1) : null,
        semanticOnDecrease: _enabled ? () => _adjust(-1) : null,
        onKeyboardIncrease: _enabled ? () => _adjust(1) : null,
        onKeyboardDecrease: _enabled ? () => _adjust(-1) : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onHorizontalDragStart: _enabled ? _start : null,
          onHorizontalDragUpdate: _enabled ? _update : null,
          onHorizontalDragEnd: _enabled ? (_) => _end() : null,
          // 系统打断拖动（来电、手势被收走）也要收尾，否则滑块停在放大态。
          onHorizontalDragCancel: _enabled ? _cancel : null,
          child: SizedBox(
            width: double.infinity,
            height: height,
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _SolidSliderPainter(
                  at: () => _at.value.clamp(0.0, 1.0),
                  onTravel: (double travel) => _travel = travel,
                  rtl: Directionality.of(context) == TextDirection.rtl,
                  active: widget.activeColor,
                  inactive: widget.inactiveColor,
                  thumb: widget.thumbColor,
                  shadow: cs.shadow,
                  thumbRadius: widget.thumbRadius,
                  trackHeight: widget.trackHeight,
                  motion: () => (
                    lift: math.max(0, _lift.value),
                    stretch: _stretch,
                    pull: _pull.value,
                  ),
                  frame: _frame,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SolidSliderPainter extends CustomPainter {
  _SolidSliderPainter({
    required this.at,
    required this.onTravel,
    required this.rtl,
    required this.active,
    required this.inactive,
    required this.thumb,
    required this.shadow,
    required this.thumbRadius,
    required this.trackHeight,
    required this.motion,
    required Listenable frame,
  }) : super(repaint: frame);

  final ValueGetter<double> at;
  final ValueChanged<double> onTravel;
  final bool rtl;
  final Color active;
  final Color inactive;
  final Color thumb;
  final Color shadow;
  final double thumbRadius;
  final double trackHeight;
  final ValueGetter<({double lift, double stretch, double pull})> motion;

  @override
  void paint(Canvas canvas, Size size) {
    final double cy = size.height / 2;
    final double usable = math.max(0, size.width - thumbRadius * 2);
    onTravel(usable);
    final (:double lift, :double stretch, :double pull) = motion();
    // 起始侧 / 末尾侧被拽出去的长度。
    final double before = math.max(0, -pull);
    final double after = math.max(0, pull);
    double along(double x) => rtl ? size.width - x : x;
    final double x = _mix(
      thumbRadius - before,
      thumbRadius + usable + after,
      at(),
    );
    final double track = trackHeight * _mix(1, 1.35, lift);
    void bar(double from, double to, Color color) {
      if (to <= from || color.a == 0) return;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromPoints(
            Offset(along(from), cy - track / 2),
            Offset(along(to), cy + track / 2),
          ),
          Radius.circular(track / 2),
        ),
        Paint()..color = color,
      );
    }

    bar(-before, size.width + after, inactive);
    bar(-before, x, active);

    final double tug = pull.abs() / 10 * 0.12;
    final Rect rect = Rect.fromCenter(
      center: Offset(along(x), cy),
      width: thumbRadius * 37 / 15 * _mix(1, 1.2, lift) * stretch * (1 - tug),
      height:
          thumbRadius *
          1.6 *
          _mix(1, 1.25, lift) *
          _slim(stretch - 1) *
          (1 + tug * 0.6),
    );
    final RRect body = RRect.fromRectAndRadius(
      rect,
      Radius.circular(rect.shortestSide / 2),
    );
    _paintThumbShadow(canvas, body, shadow, lift.clamp(0.0, 1.0));
    canvas.drawRRect(body, Paint()..color = thumb);
  }

  @override
  bool shouldRepaint(_SolidSliderPainter old) =>
      old.rtl != rtl ||
      old.active != active ||
      old.inactive != inactive ||
      old.thumb != thumb ||
      old.shadow != shadow ||
      old.thumbRadius != thumbRadius ||
      old.trackHeight != trackHeight;
}

// ---------------------------------------------------------------------------
// 分段
// ---------------------------------------------------------------------------

/// 分段滑块的颜色：不着主题色，浅色下是白、深色下是比轨道亮的中性色。上面的字用
/// `onSurface`。
Color fushiSolidSegmentThumbColor(ColorScheme cs) =>
    cs.brightness == Brightness.dark
    ? Color.alphaBlend(cs.onSurface.withValues(alpha: 0.22), cs.surfaceBright)
    : Colors.white;

/// [FushiSolidSegments] 的一段。
class FushiSolidSegment {
  const FushiSolidSegment({
    required this.extent,
    this.label,
    this.labelKey,
    this.icon,
    this.semanticLabel,
    this.enabled = true,
  });

  /// 沿主轴的长度（由外层的共用分宽定好）。
  final double extent;
  final String? label;

  /// 调用方挂在标签 [Text] 上的 key。
  final Key? labelKey;

  /// 只在没有 [label] 时画。
  final Widget? icon;
  final String? semanticLabel;
  final bool enabled;
}

/// 实色分段条本体：灰胶囊轨 + 中性亮色滑块（浅色下是白）。换项时滑块前沿先走、
/// 后沿慢半拍，整块被拉长再收回；按住滑块时它胀大一点并亮起一片光，可拖着换项，
/// 拖过两端还能拽出去一点。段宽、滚动、悬停提示由外层 `FushiAppleSegmentedControl`
/// 定，两套设计系统同一份。
class FushiSolidSegments extends StatefulWidget {
  const FushiSolidSegments({
    super.key,
    required this.segments,
    required this.selectedIndex,
    required this.onSelected,
    required this.crossExtent,
    required this.selectedStyle,
    required this.unselectedStyle,
    required this.enabled,
    this.direction = Axis.horizontal,
    this.draggable = true,
    this.overhang = true,
    this.labelLines = 1,
    this.rowHeight,
  });

  final List<FushiSolidSegment> segments;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final double crossExtent;
  final TextStyle selectedStyle;
  final TextStyle unselectedStyle;
  final bool enabled;
  final Axis direction;

  /// 横向能滚动时关掉：横拖归滚动。
  final bool draggable;

  /// 浮起的滑块能不能高出轨道。外层会裁切（横向滚动的视口）时关掉：滑块只长到轨道
  /// 那么高，不露出被切平的边。
  final bool overhang;

  /// 段内文字最多几行（放不下时外层给 2，[crossExtent] 随之长高）。
  final int labelLines;

  /// 单行时的控件高：折行长高后圆角与浮起幅度仍按它算，角不会大到切掉文字。
  /// null = 就是 [crossExtent]。
  final double? rowHeight;

  /// 轨道内边距。
  static const double inset = 2;

  /// 折行时文字两侧的留白（单行时由段宽自带）。
  static const double wrapPadding = 6;

  @override
  State<FushiSolidSegments> createState() => FushiSolidSegmentsState();
}

class _SegmentsFrame extends ChangeNotifier {
  void bump() => notifyListeners();
}

class FushiSolidSegmentsState extends State<FushiSolidSegments>
    with SingleTickerProviderStateMixin {
  /// 拖过两端时滑块中心还能再走多远。
  static const double _reach = 12;

  double get _rowHeight =>
      math.min(widget.rowHeight ?? widget.crossExtent, widget.crossExtent);

  final _SegmentsFrame _frame = _SegmentsFrame();
  late final Ticker _ticker = createTicker(_tick);
  Duration _elapsed = Duration.zero;

  /// 滑块中心（沿主轴，从起始侧量起）、慢半拍跟着它的后沿、长度、按住的程度。
  late final FushiSpringValue _at = FushiSpringValue(
    _centerOf(widget.selectedIndex),
  );
  late final FushiSpringValue _tail = FushiSpringValue(_at.value);
  late final FushiSpringValue _extent = FushiSpringValue(
    widget.segments[widget.selectedIndex].extent,
  );
  final FushiSpringValue _lift = FushiSpringValue();
  final FushiPressGlow _glow = FushiPressGlow();

  bool _dragging = false;
  double _grab = 0;
  double _finger = 0;

  bool get _horizontal => widget.direction == Axis.horizontal;
  bool get _mirrored =>
      _horizontal && Directionality.of(context) == TextDirection.rtl;

  double _startOf(int index) {
    double start = FushiSolidSegments.inset;
    for (int i = 0; i < index; i++) {
      start += widget.segments[i].extent;
    }
    return start;
  }

  double _centerOf(int index) =>
      _startOf(index) + widget.segments[index].extent / 2;

  double get _total =>
      _startOf(widget.segments.length) + FushiSolidSegments.inset;

  int _indexAt(double along) {
    double end = FushiSolidSegments.inset;
    for (int i = 0; i < widget.segments.length; i++) {
      end += widget.segments[i].extent;
      if (along < end) return i;
    }
    return widget.segments.length - 1;
  }

  int get _target => _dragging ? _indexAt(_finger) : widget.selectedIndex;
  double get _goalX => _dragging ? _finger : _centerOf(widget.selectedIndex);
  double get _goalW => widget.segments[_target].extent;

  @override
  void didUpdateWidget(FushiSolidSegments oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex) {
      _wake();
      return;
    }
    // 只是段宽变了（窗口缩放、换语言）：直接就位，不滑。
    if (!_ticker.isActive && !_dragging) _rest();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  void _rest() {
    _at.jump(_goalX);
    _tail.jump(_goalX);
    _extent.jump(_goalW);
    _lift.jump(0);
    _glow.clear();
  }

  void _wake() {
    if (!fushiMotionEnabled(context)) {
      _rest();
      _frame.bump();
    } else if (!_ticker.isActive) {
      _elapsed = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final double dt = (elapsed - _elapsed).inMicroseconds / 1e6;
    _elapsed = elapsed;
    if (dt <= 0) return;
    final double lift = _dragging ? 1 : 0;
    _at.step(
      _goalX,
      dt,
      response: _dragging ? 0.22 : 0.42,
      damping: _dragging ? 0.86 : 0.72,
    );
    _tail.step(_at.value, dt, response: _dragging ? 0.16 : 0.24, damping: 0.9);
    _extent.step(_goalW, dt, response: 0.3, damping: 0.9);
    _lift.step(lift, dt, response: 0.24, damping: 0.7);
    final bool glowing = _glow.tick(dt);
    final bool a = _at.settle(_goalX, 0.02);
    final bool b = _tail.settle(_goalX, 0.02);
    final bool c = _extent.settle(_goalW, 0.02);
    final bool d = _lift.settle(lift);
    if (a && b && c && d && !glowing) _ticker.stop();
    _frame.bump();
  }

  /// 滑块矩形（控件坐标，已按 RTL 镜像）。
  Rect get _thumb {
    final double head = _at.value;
    final double back = _mix(head, _tail.value, 0.55);
    final double lag = (head - back).abs();
    final double base = _extent.value + lag;
    final double swell = 1 + 0.14 * math.max(0, _lift.value);
    final double thin =
        1 -
        0.16 *
            FushiMotion.standard.transform(
              (lag / math.max(1, _extent.value) / 1.2).clamp(0.0, 1.0),
            );
    // 段很宽时按住只多出一小截，不按比例撑出去。
    final double main = base * math.min(swell, 1 + 12 / base);
    final double rest = widget.crossExtent - 2 * FushiSolidSegments.inset;
    final double raised = rest * thin * (1 + (swell - 1) * 0.6);
    final double cross = widget.overhang
        ? raised
        : math.min(raised, widget.crossExtent);
    final double middle = (head + back) / 2;
    final double x = _mirrored ? _total - middle : middle;
    final Offset center = _horizontal
        ? Offset(x, widget.crossExtent / 2)
        : Offset(widget.crossExtent / 2, middle);
    return Rect.fromCenter(
      center: center,
      width: _horizontal ? main : cross,
      height: _horizontal ? cross : main,
    );
  }

  /// 滑块此刻的矩形，供测试量动效。
  @visibleForTesting
  Rect get debugThumb => _thumb;

  double _along(Offset local) => !_horizontal
      ? local.dy
      : _mirrored
      ? _total - local.dx
      : local.dx;

  bool _grabs(Offset local) =>
      (_along(local) - _at.value).abs() <= _extent.value / 2;

  void _dragDown(DragDownDetails details) {
    _dragging = true;
    _grab = _along(details.localPosition) - _at.value;
    _finger = _at.value;
    final Rect thumb = _thumb;
    _glow.press(details.localPosition, thumb.size);
    _wake();
  }

  void _dragUpdate(DragUpdateDetails details) {
    _finger = (_along(details.localPosition) - _grab).clamp(
      _centerOf(0) - _reach,
      _centerOf(widget.segments.length - 1) + _reach,
    );
    _glow.move(details.localPosition);
    _wake();
  }

  void _dragEnd([DragEndDetails? _]) {
    if (!_dragging) return;
    final int index = _indexAt(_finger);
    _dragging = false;
    _glow.release();
    if (index != widget.selectedIndex) widget.onSelected(index);
    // 调用方不采纳（或那一段禁用）时滑回原位。
    _wake();
  }

  void _dragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _glow.release();
    _wake();
  }

  Map<Type, GestureRecognizerFactory> get _gestures {
    if (!widget.enabled || !widget.draggable) {
      return const <Type, GestureRecognizerFactory>{};
    }
    return _horizontal
        ? <Type, GestureRecognizerFactory>{
            _HorizontalThumbDrag:
                GestureRecognizerFactoryWithHandlers<_HorizontalThumbDrag>(
                  _HorizontalThumbDrag.new,
                  (_HorizontalThumbDrag drag) => _bind(drag..grabs = _grabs),
                ),
          }
        : <Type, GestureRecognizerFactory>{
            _VerticalThumbDrag:
                GestureRecognizerFactoryWithHandlers<_VerticalThumbDrag>(
                  _VerticalThumbDrag.new,
                  (_VerticalThumbDrag drag) => _bind(drag..grabs = _grabs),
                ),
          };
  }

  void _bind(DragGestureRecognizer drag) => drag
    ..dragStartBehavior = DragStartBehavior.down
    ..onDown = _dragDown
    ..onUpdate = _dragUpdate
    ..onEnd = _dragEnd
    ..onCancel = _dragCancel;

  Widget _cell(int index) {
    final FushiSolidSegment segment = widget.segments[index];
    final bool selected = index == widget.selectedIndex;
    final bool enabled = widget.enabled && segment.enabled;
    void activate() {
      if (!selected) widget.onSelected(index);
    }

    final String? label = segment.label;
    // 文字的反白由滑块上那一层画；图标没有第二份，整枚跟着滑块位置换色。
    final Widget content = Center(
      child: label != null
          ? Padding(
              padding: EdgeInsets.symmetric(
                horizontal: widget.labelLines > 1
                    ? FushiSolidSegments.wrapPadding
                    : 0,
              ),
              child: Text(
                label,
                key: segment.labelKey,
                maxLines: widget.labelLines,
                softWrap: widget.labelLines > 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: widget.unselectedStyle,
              ),
            )
          : const SizedBox.shrink(),
    );
    return SizedBox(
      width: _horizontal ? segment.extent : null,
      height: _horizontal ? null : segment.extent,
      child: Opacity(
        opacity: segment.enabled ? 1 : 0.38,
        child: GlassFocusRegion(
          enabled: enabled,
          canRequestFocus: enabled,
          isButton: true,
          tracksSelection: true,
          isSelected: selected,
          semanticLabel: segment.semanticLabel ?? label,
          shape: const StadiumBorder(),
          onKeyboardActivate: activate,
          semanticOnTap: enabled ? activate : null,
          child: MouseRegion(
            cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: enabled ? activate : null,
              child: _PressDim(enabled: enabled && !selected, child: content),
            ),
          ),
        ),
      ),
    );
  }

  /// 第 [index] 段有多少被滑块盖住（0–1）。
  double _coverage(int index) {
    final double start = _startOf(index);
    final double extent = widget.segments[index].extent;
    final double shared =
        math.min(start + extent, _at.value + _extent.value / 2) -
        math.max(start, _at.value - _extent.value / 2);
    return extent <= 0 ? 0 : (shared / extent).clamp(0.0, 1.0);
  }

  Widget _icons() => Padding(
    padding: _horizontal
        ? const EdgeInsets.symmetric(horizontal: FushiSolidSegments.inset)
        : const EdgeInsets.symmetric(vertical: FushiSolidSegments.inset),
    child: Flex(
      direction: widget.direction,
      children: <Widget>[
        for (int i = 0; i < widget.segments.length; i++)
          SizedBox(
            width: _horizontal ? widget.segments[i].extent : null,
            height: _horizontal ? null : widget.segments[i].extent,
            child: widget.segments[i].label != null
                ? null
                : Center(
                    child: AnimatedBuilder(
                      animation: _frame,
                      builder: (BuildContext context, Widget? child) =>
                          IconTheme.merge(
                            data: IconThemeData(
                              color: Color.lerp(
                                widget.unselectedStyle.color,
                                widget.selectedStyle.color,
                                _coverage(i),
                              ),
                            ),
                            child: child!,
                          ),
                      child: widget.segments[i].icon,
                    ),
                  ),
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool hasIcons = widget.segments.any(
      (FushiSolidSegment s) => s.label == null && s.icon != null,
    );
    final Widget bar = SizedBox(
      width: _horizontal ? _total : widget.crossExtent,
      height: _horizontal ? widget.crossExtent : _total,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          Positioned.fill(
            child: DecoratedBox(
              decoration: ShapeDecoration(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    _horizontal ? _rowHeight / 2 : 18,
                  ),
                ),
                color: Color.alphaBlend(
                  cs.onSurface.withValues(alpha: 0.06),
                  FushiDesignTokens.of(context).surfaces.search,
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: Padding(
              padding: _horizontal
                  ? const EdgeInsets.symmetric(
                      horizontal: FushiSolidSegments.inset,
                    )
                  : const EdgeInsets.symmetric(
                      vertical: FushiSolidSegments.inset,
                    ),
              child: Flex(
                direction: widget.direction,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (int i = 0; i < widget.segments.length; i++) _cell(i),
                ],
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _SegmentsThumbPainter(
                  thumb: () => _thumb,
                  lift: () => _lift.value.clamp(0.0, 1.0),
                  glow: () =>
                      _glow.visible ? _glow.shader(cs.brightness) : null,
                  frame: _frame,
                  color: fushiSolidSegmentThumbColor(cs),
                  shadow: cs.shadow,
                  labels: <String?>[
                    for (final FushiSolidSegment s in widget.segments) s.label,
                  ],
                  centers: <double>[
                    for (int i = 0; i < widget.segments.length; i++)
                      _mirrored ? _total - _centerOf(i) : _centerOf(i),
                  ],
                  widths: <double>[
                    for (final FushiSolidSegment s in widget.segments)
                      _horizontal
                          ? s.extent
                          : widget.crossExtent - 2 * FushiSolidSegments.inset,
                  ],
                  horizontal: _horizontal,
                  lines: widget.labelLines,
                  radius: !_horizontal
                      ? 15
                      : widget.labelLines > 1
                      ? _rowHeight / 2 - FushiSolidSegments.inset
                      : null,
                  style: DefaultTextStyle.of(
                    context,
                  ).style.merge(widget.selectedStyle),
                  scaler: MediaQuery.textScalerOf(context),
                  direction: Directionality.of(context),
                ),
              ),
            ),
          ),
          if (hasIcons) Positioned.fill(child: IgnorePointer(child: _icons())),
        ],
      ),
    );
    return Opacity(
      opacity: widget.enabled ? 1 : 0.38,
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        excludeFromSemantics: true,
        gestures: _gestures,
        child: bar,
      ),
    );
  }
}

/// 按住未选中的段时文字先淡下去，松手弹回（iOS 分段控件的按下反馈）。
class _PressDim extends StatefulWidget {
  const _PressDim({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<_PressDim> createState() => _PressDimState();
}

class _PressDimState extends State<_PressDim>
    with SingleTickerProviderStateMixin {
  static const double _pressed = 0.2;
  static const SpringDescription _spring = SpringDescription(
    mass: 1,
    stiffness: 169,
    damping: 26,
  );

  late final AnimationController _opacity = AnimationController.unbounded(
    vsync: this,
    value: 1,
  );

  @override
  void dispose() {
    _opacity.dispose();
    super.dispose();
  }

  void _fadeTo(double target) {
    if (_opacity.value == target && !_opacity.isAnimating) return;
    if (!fushiMotionEnabled(context)) {
      _opacity.value = target;
      return;
    }
    _opacity.animateWith(
      SpringSimulation(
        _spring,
        _opacity.value,
        target,
        _opacity.velocity,
        tolerance: const Tolerance(distance: 1e-3, velocity: 1e-2),
        snapToEnd: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (_) {
      if (widget.enabled) _fadeTo(_pressed);
    },
    onPointerUp: (_) => _fadeTo(1),
    onPointerCancel: (_) => _fadeTo(1),
    child: AnimatedBuilder(
      animation: _opacity,
      builder: (BuildContext _, Widget? child) =>
          Opacity(opacity: _opacity.value.clamp(0.0, 1.0), child: child),
      child: widget.child,
    ),
  );
}

/// 滑块与压在它上面的反白文字：文字裁在滑块形状里，滑过时逐像素换色。
class _SegmentsThumbPainter extends CustomPainter {
  _SegmentsThumbPainter({
    required this.thumb,
    required this.lift,
    required this.glow,
    required Listenable frame,
    required this.color,
    required this.shadow,
    required this.labels,
    required this.centers,
    required this.widths,
    required this.horizontal,
    required this.lines,
    required this.radius,
    required this.style,
    required this.scaler,
    required this.direction,
  }) : super(repaint: frame);

  final ValueGetter<Rect> thumb;
  final ValueGetter<double> lift;
  final ValueGetter<Shader?> glow;
  final Color color;
  final Color shadow;
  final List<String?> labels;
  final List<double> centers;
  final List<double> widths;
  final bool horizontal;
  final int lines;

  /// null = 全胶囊。
  final double? radius;
  final TextStyle style;
  final TextScaler scaler;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = thumb();
    final RRect body = RRect.fromRectAndRadius(
      rect,
      Radius.circular(radius ?? rect.height / 2),
    );
    _paintThumbShadow(canvas, body, shadow, lift());
    canvas
      ..drawRRect(body, Paint()..color = color)
      ..save()
      ..clipRRect(body);
    final Shader? light = glow();
    if (light != null) canvas.drawRect(rect, Paint()..shader = light);
    for (int i = 0; i < labels.length; i++) {
      final String? label = labels[i];
      if (label == null) continue;
      final Offset center = horizontal
          ? Offset(centers[i], size.height / 2)
          : Offset(size.width / 2, centers[i]);
      // 离滑块远的段不用排字。
      if (!rect.overlaps(
        Rect.fromCenter(center: center, width: widths[i], height: size.height),
      )) {
        continue;
      }
      final TextPainter text =
          TextPainter(
            text: TextSpan(text: label, style: style),
            maxLines: lines,
            ellipsis: '…',
            textAlign: TextAlign.center,
            textScaler: scaler,
            textDirection: direction,
          )..layout(
            maxWidth: math.max(
              0,
              widths[i] - (lines > 1 ? 2 * FushiSolidSegments.wrapPadding : 0),
            ),
          );
      text
        ..paint(canvas, center - text.size.center(Offset.zero))
        ..dispose();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SegmentsThumbPainter old) => true;
}

/// 只在按住滑块时起拖，其余位置留给点按与外层滚动。
class _HorizontalThumbDrag extends HorizontalDragGestureRecognizer {
  bool Function(Offset local) grabs = (Offset _) => false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (grabs(event.localPosition)) super.addAllowedPointer(event);
  }
}

class _VerticalThumbDrag extends VerticalDragGestureRecognizer {
  bool Function(Offset local) grabs = (Offset _) => false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (grabs(event.localPosition)) super.addAllowedPointer(event);
  }
}

// ---------------------------------------------------------------------------
// 复选框
// ---------------------------------------------------------------------------

/// 实色圆形勾选的画面：未选只有一圈细环，选中时主题色从中间胀开、对勾描出来；部分
/// 选中画一道横线。只管画，点按、焦点与读屏由外层的控件给。
class FushiSolidCheckMark extends StatefulWidget {
  const FushiSolidCheckMark({
    super.key,
    required this.value,
    required this.size,
    required this.fill,
    required this.check,
    required this.ring,
  });

  /// null = 部分选中。
  final bool? value;
  final double size;
  final Color fill;
  final Color check;
  final Color ring;

  @override
  State<FushiSolidCheckMark> createState() => _FushiSolidCheckMarkState();
}

class _FushiSolidCheckMarkState extends State<FushiSolidCheckMark>
    with TickerProviderStateMixin {
  late final AnimationController _on = AnimationController(
    vsync: this,
    value: widget.value == false ? 0 : 1,
  );
  late final AnimationController _dash = AnimationController(
    vsync: this,
    value: widget.value == null ? 1 : 0,
  );
  late final CurvedAnimation _grow = CurvedAnimation(
    parent: _on,
    curve: FushiMotion.release,
    reverseCurve: FushiMotion.standard,
  );

  @override
  void didUpdateWidget(FushiSolidCheckMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value == widget.value) return;
    final Duration time = fushiMotionDuration(context, FushiMotion.medium);
    _on.animateTo(widget.value == false ? 0 : 1, duration: time);
    // 取消勾选时保持原来的记号淡出去。
    if (widget.value != false) {
      _dash.animateTo(
        widget.value == null ? 1 : 0,
        duration: oldWidget.value == false ? Duration.zero : time,
        curve: FushiMotion.standard,
      );
    }
  }

  @override
  void dispose() {
    _grow.dispose();
    _on.dispose();
    _dash.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(widget.size),
    painter: _CheckMarkPainter(
      grow: _grow,
      dash: _dash,
      fill: widget.fill,
      check: widget.check,
      ring: widget.ring,
    ),
  );
}

class _CheckMarkPainter extends CustomPainter {
  _CheckMarkPainter({
    required this.grow,
    required this.dash,
    required this.fill,
    required this.check,
    required this.ring,
  }) : super(repaint: Listenable.merge(<Listenable>[grow, dash]));

  final Animation<double> grow;
  final Animation<double> dash;
  final Color fill;
  final Color check;
  final Color ring;

  @override
  void paint(Canvas canvas, Size size) {
    final double unit = size.shortestSide / 24;
    final Offset center = size.center(Offset.zero);
    final double p = grow.value;
    final double shown = p.clamp(0.0, 1.0);
    if (p < 1) {
      canvas.drawCircle(
        center,
        size.shortestSide / 2 - 0.75 * unit,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5 * unit
          ..color = ring,
      );
    }
    if (shown == 0) return;
    canvas.drawCircle(
      center,
      size.shortestSide / 2 * (0.6 + 0.4 * p),
      Paint()..color = fill.withValues(alpha: fill.a * shown),
    );
    final double d = dash.value.clamp(0.0, 1.0);
    final Path mark = Path()
      ..moveTo(size.width * 0.28, size.height * _mix(0.52, 0.5, d))
      ..lineTo(
        size.width * _mix(0.44, 0.5, d),
        size.height * _mix(0.67, 0.5, d),
      )
      ..lineTo(
        size.width * _mix(0.73, 0.72, d),
        size.height * _mix(0.36, 0.5, d),
      );
    final PathMetric line = mark.computeMetrics().single;
    canvas.drawPath(
      line.extractPath(0, line.length * shown),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 * unit
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = check,
    );
  }

  @override
  bool shouldRepaint(_CheckMarkPainter old) =>
      old.fill != fill || old.check != check || old.ring != ring;
}
