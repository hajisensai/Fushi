// Fushi 设计（非墨水屏）的选择类控件：开关、分段、滑条。全部实色，按住时浮起放大，
// 不采样背景、不挂着色器。
//
// 形态与弹簧参数参考 chen08209/prism_ui（GPL-3.0，
// https://github.com/chen08209/prism_ui）关掉 Liquid Glass 时的 switch.dart、
// segmented_control.dart；滑条沿用本仓已定的 iPhone 式细轨 + 白色滑块。
//
// 只属于 Fushi 设计：Apple 设计系统走 `liquid_glass_widgets`，墨水屏走 Material，
// 由 `fushi_glass_toggles.dart` 分派。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:liquid_glass_widgets/widgets/shared/glass_focus_region.dart'
    show GlassFocusRegion;
import 'package:material_ui/material_ui.dart';

/// Fushi 开关的轨道尺寸（M3 / prism_ui：52×32）。
const Size kFushiSolidSwitchSize = Size(52, 32);

List<BoxShadow> _thumbShadow(ColorScheme cs, double strength) => <BoxShadow>[
  if (strength > 0)
    BoxShadow(
      color: cs.shadow.withValues(alpha: 0.2 * strength.clamp(0.0, 1.0)),
      offset: const Offset(0, 2),
      blurRadius: 6,
    ),
];

// ---------------------------------------------------------------------------
// 开关
// ---------------------------------------------------------------------------

/// 实色开关：关 = 灰轨 + 灰圆钮，开 = 主题色轨 + 圆钮；按住时圆钮浮起变白、放大到
/// 略高出轨道，切换途中横向拉长。点按与横拖都能切换。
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
  State<FushiSolidSwitch> createState() => _FushiSolidSwitchState();
}

class _FushiSolidSwitchState extends State<FushiSolidSwitch>
    with TickerProviderStateMixin {
  static const double _thumb = 24;
  static const Size _midThumb = Size(34, 22);
  static const double _heldThumb = 40;
  static const Offset _heldStretch = Offset(10, -2);

  late final AnimationController _toggle = AnimationController(
    vsync: this,
    value: widget.value ? 1 : 0,
  );
  late final CurvedAnimation _position = CurvedAnimation(
    parent: _toggle,
    curve: FushiMotion.release,
    reverseCurve: FushiMotion.release.flipped,
  );
  late final AnimationController _press = AnimationController(vsync: this);
  Timer? _tapLift;
  bool _dragging = false;

  /// 从起拖到这一程走完：位移与手指一比一，不经弹簧曲线。
  bool _follow = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _toggle.duration = fushiMotionDuration(context, FushiMotion.medium);
    _press.duration = fushiMotionDuration(context, FushiMotion.short);
  }

  @override
  void didUpdateWidget(FushiSolidSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value == widget.value || _dragging) return;
    if (_toggle.isDismissed || _toggle.isCompleted) _follow = false;
    // 键盘、读屏或外部改值也浮起滑过去；拖动松手时已过半程，不再浮一次。
    if ((_toggle.value - (widget.value ? 1 : 0)).abs() > 0.5) _liftAcross();
    _settle();
  }

  @override
  void dispose() {
    _tapLift?.cancel();
    _position.dispose();
    _press.dispose();
    _toggle.dispose();
    super.dispose();
  }

  void _settle() => widget.value ? _toggle.forward() : _toggle.reverse();

  void _flip() => widget.onChanged(!widget.value);

  void _lift() {
    _tapLift?.cancel();
    _press.forward();
  }

  void _liftAcross() {
    _lift();
    _tapLift = Timer(
      fushiMotionDuration(context, FushiMotion.short),
      _press.reverse,
    );
  }

  void _handleTap() {
    _liftAcross();
    _flip();
  }

  void _handleDragStart(DragStartDetails _) {
    _lift();
    _dragging = true;
    _follow = true;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    final bool rtl = Directionality.of(context) == TextDirection.rtl;
    final double dx = details.primaryDelta ?? 0;
    _toggle.value +=
        (rtl ? -dx : dx) /
        (kFushiSolidSwitchSize.width - kFushiSolidSwitchSize.height);
  }

  void _handleDragEnd([DragEndDetails? _]) {
    if (!_dragging) return;
    _press.reverse();
    _dragging = false;
    if (_toggle.value >= 0.5 != widget.value) _flip();
    // 新值随下一次重建到；调用方不采纳时退回原位。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_dragging) _settle();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _handleDragCancel() {
    _press.reverse();
    if (!_dragging) return;
    _dragging = false;
    _settle();
  }

  Rect _thumbRect(bool rtl) {
    const Size track = kFushiSolidSwitchSize;
    final double stretch = math.sin(math.pi * _toggle.value.clamp(0.0, 1.0));
    final Size size = Size.lerp(
      Size.lerp(const Size.square(_thumb), _midThumb, stretch),
      const Size.square(_heldThumb) + _heldStretch * stretch,
      FushiMotion.standard.transform(_press.value),
    )!;
    final double along =
        track.height / 2 +
        (track.width - track.height) *
            (_follow ? _toggle.value : _position.value);
    return Rect.fromCenter(
      center: Offset(rtl ? track.width - along : along, track.height / 2),
      width: size.width,
      height: size.height,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool rtl = Directionality.of(context) == TextDirection.rtl;
    final Widget parts = AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[_position, _press]),
      builder: (BuildContext context, Widget? _) {
        final double on = _toggle.value.clamp(0.0, 1.0);
        final double lift = FushiMotion.standard.transform(_press.value);
        final Color thumb = Color.lerp(
          widget.inactiveThumbColor ?? cs.outline,
          widget.activeThumbColor ?? cs.onPrimary,
          on,
        )!;
        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Positioned.fill(
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: const StadiumBorder(),
                  color: Color.lerp(
                    widget.inactiveTrackColor ??
                        // 压在分组卡（surfaceContainer 一档）上也分得清。
                        Color.alphaBlend(
                          cs.onSurface.withValues(alpha: 0.12),
                          FushiDesignTokens.of(context).surfaces.search,
                        ),
                    widget.activeTrackColor ?? cs.primary,
                    on,
                  ),
                ),
              ),
            ),
            Positioned.fromRect(
              rect: _thumbRect(rtl),
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: const StadiumBorder(),
                  color: Color.lerp(thumb, Colors.white, lift),
                  shadows: _thumbShadow(cs, lift),
                ),
              ),
            ),
          ],
        );
      },
    );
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
          onTapDown: (TapDownDetails _) => _lift(),
          onTap: _handleTap,
          onTapCancel: () {
            if (!_dragging) _press.reverse();
          },
          onHorizontalDragStart: _handleDragStart,
          onHorizontalDragUpdate: _handleDragUpdate,
          onHorizontalDragEnd: _handleDragEnd,
          onHorizontalDragCancel: _handleDragCancel,
          child: SizedBox.fromSize(size: kFushiSolidSwitchSize, child: parts),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 滑条
// ---------------------------------------------------------------------------

/// 实色滑条本体：细轨 + 白色胶囊滑块。按住时滑块弹簧放大，拖动时按速度拉长、停下
/// 时压扁回弹，松手弹回原大小（与分段滑块同一套手感）。点轨道跳值、次级进度、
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
  static const double _liftK = 311;
  static const double _liftC = 20.9;
  static const double _stretchK = 162;
  static const double _stretchC = 7.6;
  static const double _stretchGain = 2.4e-4;

  final _SegmentsFrame _frame = _SegmentsFrame();
  late final Ticker _ticker;
  Duration _elapsed = Duration.zero;
  bool _pressed = false;
  double _lift = 0;
  double _vlift = 0;
  double _stretch = 1;
  double _vstretch = 0;

  /// 滑块中心上一帧的位置与低通后的速度（像素 / 秒）。
  double? _lastX;
  double _speed = 0;
  double _travel = 0;
  double? _dragValue;

  /// 滑块此刻的放大与拉伸，供测试量动效。
  @visibleForTesting
  ({double lift, double stretch}) get debugThumb =>
      (lift: _lift, stretch: _stretch);

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  void _setPressed(bool value) {
    _pressed = value;
    if (!fushiMotionEnabled(context)) {
      _lift = value ? 1 : 0;
      _frame.bump();
    } else if (!_ticker.isActive) {
      _elapsed = Duration.zero;
      _lastX = null;
      _speed = 0;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final double dt = ((elapsed - _elapsed).inMicroseconds / 1e6).clamp(
      0.0,
      0.05,
    );
    _elapsed = elapsed;
    if (dt <= 0) return;
    final double x = _fraction * _travel;
    // 指针事件不一定每帧都到：低通一下，不让速度在 0 与峰值之间跳。
    final double raw = _pressed ? (x - (_lastX ?? x)).abs() / dt : 0;
    _lastX = x;
    _speed += (raw - _speed) * (1 - math.exp(-dt / 0.05));
    final double goal = _pressed ? 1 : 0;
    final int steps = (dt / 0.004).ceil();
    final double h = dt / steps;
    for (int i = 0; i < steps; i++) {
      _vlift += (_liftK * (goal - _lift) - _liftC * _vlift) * h;
      _lift += _vlift * h;
      final double pulled = 1 + _stretchGain * _speed;
      _vstretch +=
          (_stretchK * (pulled - _stretch) - _stretchC * _vstretch) * h;
      _stretch += _vstretch * h;
    }
    if (!_pressed &&
        _lift.abs() < 0.002 &&
        _vlift.abs() < 0.01 &&
        (_stretch - 1).abs() < 0.003 &&
        _vstretch.abs() < 0.03) {
      _lift = _vlift = _vstretch = 0;
      _stretch = 1;
      _ticker.stop();
    }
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

  void _start(DragStartDetails _) {
    _setPressed(true);
    // 外层在这个回调里把值跳到指针下。
    widget.onChangeStart(widget.value);
  }

  void _update(DragUpdateDetails details, double width) {
    final double usable = width - widget.thumbRadius * 2;
    if (usable <= 0) return;
    double t = ((details.localPosition.dx - widget.thumbRadius) / usable).clamp(
      0.0,
      1.0,
    );
    if (Directionality.of(context) == TextDirection.rtl) t = 1 - t;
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
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final double width = constraints.maxWidth;
            _travel = math.max(0, width - widget.thumbRadius * 2);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onHorizontalDragStart: _enabled ? _start : null,
              onHorizontalDragUpdate: _enabled
                  ? (DragUpdateDetails d) => _update(d, width)
                  : null,
              onHorizontalDragEnd: _enabled ? (_) => _end() : null,
              // 系统打断拖动（来电、手势被收走）也要收尾，否则滑块停在放大态。
              onHorizontalDragCancel: _enabled ? _cancel : null,
              child: SizedBox(
                width: width,
                height: height,
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _SolidSliderPainter(
                      fraction: _fraction,
                      rtl: Directionality.of(context) == TextDirection.rtl,
                      active: widget.activeColor,
                      inactive: widget.inactiveColor,
                      thumb: widget.thumbColor,
                      shadow: cs.shadow,
                      thumbRadius: widget.thumbRadius,
                      trackHeight: widget.trackHeight,
                      motion: () => (lift: _lift, stretch: _stretch),
                      frame: _frame,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _SolidSliderPainter extends CustomPainter {
  _SolidSliderPainter({
    required this.fraction,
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

  final double fraction;
  final bool rtl;
  final Color active;
  final Color inactive;
  final Color thumb;
  final Color shadow;
  final double thumbRadius;
  final double trackHeight;
  final ValueGetter<({double lift, double stretch})> motion;

  @override
  void paint(Canvas canvas, Size size) {
    final double cy = size.height / 2;
    final double usable = math.max(0, size.width - thumbRadius * 2);
    final double x = thumbRadius + usable * (rtl ? 1 - fraction : fraction);
    void bar(double left, double right, Color color) {
      if (right <= left || color.a == 0) return;
      canvas.drawRRect(
        RRect.fromLTRBR(
          left,
          cy - trackHeight / 2,
          right,
          cy + trackHeight / 2,
          Radius.circular(trackHeight / 2),
        ),
        Paint()..color = color,
      );
    }

    bar(0, size.width, inactive);
    rtl ? bar(x, size.width, active) : bar(0, x, active);

    final (:double lift, :double stretch) = motion();
    final double pull = stretch.clamp(0.8, 1.35);
    final double size0 = thumbRadius * 1.6 * (1 + 0.3 * lift);
    final double height = size0 / pull;
    final RRect body = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(x, cy),
        width: size0 * 37 / 24 * pull,
        height: height,
      ),
      Radius.circular(height / 2),
    );
    canvas
      ..drawRRect(
        body.shift(const Offset(0, 2)),
        Paint()
          ..color = shadow.withValues(alpha: 0.16 + 0.08 * lift.clamp(0.0, 1.0))
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      )
      ..drawRRect(body, Paint()..color = thumb);
  }

  @override
  bool shouldRepaint(_SolidSliderPainter old) =>
      old.fraction != fraction ||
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

/// 实色分段条本体：灰胶囊轨 + 主题色滑块，滑块上的字反白。手感照 prism_ui 的分段
/// 控件：换项时滑块先浮起变大、冒出轨道滑过去，途中拉长、停下时压扁回弹再落回；
/// 按住滑块可拖着换项，拖过两端还能拽出去一点。段宽、滚动、悬停提示由外层
/// `FushiAppleSegmentedControl` 定，两套设计系统同一份。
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
  static const double inset = 3;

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
  // 弹簧参数（质量 1）取自 prism_ui 的分段控件。
  static const double _slideK = 240.25;
  static const double _slideC = 26.35;
  static const double _followK = 500;
  static const double _followC = 39;
  static const double _liftK = 600;
  static const double _liftC = 48;
  // 拉伸是一根欠阻尼的软弹簧，追着速度跑：起步慢慢拉长，停下时冲过头压扁再弹回。
  static const double _stretchK = 162;
  static const double _stretchC = 7.6;
  static const double _stretchGain = 1.2e-4;
  static const double _stretchArea = 1.07;

  /// 拖过两端时滑块中心还能再走多远。
  static const double _reach = 12;

  /// 以下长度都是 iOS 28 高滑块上的实测值，按本控件滑块高度等比放大。
  double get _ratio =>
      ((_horizontal ? _rowHeight : widget.crossExtent) -
          2 * FushiSolidSegments.inset) /
      28;
  double get _rowHeight =>
      math.min(widget.rowHeight ?? widget.crossExtent, widget.crossExtent);
  double get _liftMain => 12 * _ratio;
  double get _liftCross => 8 * _ratio;

  /// 离目标比这远（点按换项）时滑块也浮起来，不只在拖动时。
  double get _liftDistance => 25 * _ratio;

  final _SegmentsFrame _frame = _SegmentsFrame();
  late final Ticker _ticker = createTicker(_tick);
  Duration _elapsed = Duration.zero;

  /// 滑块中心与长度（沿主轴，从起始侧量起）及各自速度。
  late double _x = _centerOf(widget.selectedIndex);
  late double _w = widget.segments[widget.selectedIndex].extent;
  double _vx = 0;
  double _vw = 0;
  double _lift = 0;
  double _vlift = 0;
  double _stretch = 1;
  double _vstretch = 0;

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
  double get _goalLift =>
      _dragging || (_goalX - _x).abs() > _liftDistance ? 1 : 0;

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
    _x = _goalX;
    _w = _goalW;
    _lift = _goalLift;
    _stretch = 1;
    _vx = _vw = _vlift = _vstretch = 0;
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
    final double dt = ((elapsed - _elapsed).inMicroseconds / 1e6).clamp(
      0.0,
      0.05,
    );
    _elapsed = elapsed;
    if (dt > 0) {
      final int steps = (dt / 0.004).ceil();
      final double h = dt / steps;
      final double k = _dragging ? _followK : _slideK;
      final double c = _dragging ? _followC : _slideC;
      for (int i = 0; i < steps; i++) {
        _vx += (k * (_goalX - _x) - c * _vx) * h;
        _x += _vx * h;
        _vw += (_slideK * (_goalW - _w) - _slideC * _vw) * h;
        _w += _vw * h;
        _vlift += (_liftK * (_goalLift - _lift) - _liftC * _vlift) * h;
        _lift += _vlift * h;
        final double pulled = 1 + _stretchGain * _vx.abs() / _ratio;
        _vstretch +=
            (_stretchK * (pulled - _stretch) - _stretchC * _vstretch) * h;
        _stretch += _vstretch * h;
      }
    }
    final bool settled =
        (_goalX - _x).abs() < 0.01 &&
        _vx.abs() < 0.05 &&
        (_goalW - _w).abs() < 0.01 &&
        _vw.abs() < 0.05 &&
        (_goalLift - _lift).abs() < 0.002 &&
        _vlift.abs() < 0.01 &&
        (_stretch - 1).abs() < 0.003 &&
        _vstretch.abs() < 0.03;
    if (settled) {
      _rest();
      _ticker.stop();
    }
    _frame.bump();
  }

  /// 滑块矩形（控件坐标，已按 RTL 镜像）。
  Rect get _thumb {
    final double lift = _lift.clamp(0.0, 1.0);
    final double stretch = _stretch.clamp(0.7, 1.6);
    final double main = (_w + 2 * _liftMain * lift) * stretch;
    final double raised =
        (widget.crossExtent -
            2 * FushiSolidSegments.inset +
            2 * _liftCross * lift) /
        math.pow(stretch, _stretchArea);
    final double cross = widget.overhang
        ? raised
        : math.min(raised, widget.crossExtent);
    final double x = _mirrored ? _total - _x : _x;
    final Offset center = _horizontal
        ? Offset(x, widget.crossExtent / 2)
        : Offset(widget.crossExtent / 2, _x);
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

  bool _grabs(Offset local) => (_along(local) - _x).abs() <= _w / 2;

  void _dragDown(DragDownDetails details) {
    _dragging = true;
    _grab = _along(details.localPosition) - _x;
    _finger = _x;
    _wake();
  }

  void _dragUpdate(DragUpdateDetails details) {
    _finger = (_along(details.localPosition) - _grab).clamp(
      _centerOf(0) - _reach,
      _centerOf(widget.segments.length - 1) + _reach,
    );
    _wake();
  }

  void _dragEnd([DragEndDetails? _]) {
    if (!_dragging) return;
    final int index = _indexAt(_finger);
    _dragging = false;
    if (index != widget.selectedIndex) widget.onSelected(index);
    // 调用方不采纳（或那一段禁用）时滑回原位。
    _wake();
  }

  void _dragCancel() {
    if (!_dragging) return;
    _dragging = false;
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
        math.min(start + extent, _x + _w / 2) - math.max(start, _x - _w / 2);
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
                  lift: () => _lift,
                  frame: _frame,
                  color: cs.primary,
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
    final double raised = lift().clamp(0.0, 1.0);
    if (raised > 0) {
      canvas.drawRRect(
        body.shift(const Offset(0, 2)),
        Paint()
          ..color = shadow.withValues(alpha: 0.2 * raised)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      );
    }
    canvas
      ..drawRRect(body, Paint()..color = color)
      ..save()
      ..clipRRect(body);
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
