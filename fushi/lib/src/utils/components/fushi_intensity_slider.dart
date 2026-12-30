// 强度滑条：给「越往右越强」的设置用。过半后填充变成流动的蓝紫光场、带闪动的星点，
// 拉到顶时滑块周围散开一圈粒子。光和粒子只是装饰，不带信息。
//
// 尺寸、弹簧、光场与粒子参数移植自 mochi-compose（Apache-2.0，
// https://github.com/feice11/mochi-compose）的 MochiIntensitySlider。
//
// 这一套外观只属于 Fushi 设计；Apple 与墨水屏由 [FushiIntensitySlider] 分派到
// 各自的普通滑条。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_spring_value.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:liquid_glass_widgets/widgets/shared/glass_focus_region.dart'
    show GlassFocusRegion;
import 'package:material_ui/material_ui.dart';
import 'package:visibility_detector/visibility_detector.dart';

/// 强度滑条。[value] 取 0..1；[divisions] 非空时分档（档数 = divisions + 1）。
class FushiIntensitySlider extends StatelessWidget {
  const FushiIntensitySlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.onChangeEnd,
    this.divisions,
    this.label,
    this.semanticFormatterCallback,
    this.autofocus = false,
  });

  final double value;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final int? divisions;

  /// 读屏名称；null = 由外层行的语义提供。
  final String? label;
  final SemanticFormatterCallback? semanticFormatterCallback;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    if (usesAppleControls(context) && !isGlassDesign(context)) {
      return FushiSolidIntensitySlider(
        value: value,
        onChanged: onChanged,
        onChangeEnd: onChangeEnd,
        divisions: divisions,
        label: label,
        semanticFormatterCallback: semanticFormatterCallback,
        autofocus: autofocus,
      );
    }
    return FushiSlider(
      value: value,
      onChanged: onChanged,
      onChangeEnd: onChangeEnd,
      divisions: divisions,
      label: label,
      semanticFormatterCallback: semanticFormatterCallback,
      autofocus: autofocus,
    );
  }
}

const double _kHeight = 32;
const double _kTrackTop = 4;
const double _kTrackHeight = 24;
const double _kThumb = 28;
const double _kPressedThumb = 32;

/// 滑块中心离轨道两端的距离。
const double _kInset = 13;

/// 连续滑条在中点的吸附范围，以及已吸住后要拖出多远才脱开。
const double _kSnapIn = 0.025;
const double _kSnapOut = 0.033;

/// 换值时滑块走过去的时长（秒）：分档 / 键盘、点按轨道。
const double _kStepSeconds = 0.15;
const double _kTapSeconds = 0.3;

/// 光场揭开、粒子散开的时长（秒）。
const double _kRevealSeconds = 2;
const double _kBurstSeconds = 0.62;
const int _kStarCount = 14;

const Color _kBlue = Color(0xFF339CFF);
const Color _kPurpleLight = Color(0xFF924FF7);
const Color _kPurpleDark = Color(0xFFAD7BF9);

const Cubic _kMoveEase = Cubic(0.23, 1, 0.32, 1);
const Cubic _kStarEase = Cubic(0.45, 0, 0.55, 1);
const Cubic _kBurstEase = Cubic(0.25, 1, 0.5, 1);
const Cubic _kRevealEase = Cubic(0.25, 0.1, 0.25, 1);

const List<Offset> _kBurstTo = <Offset>[
  Offset(-3, -34),
  Offset(15, -29),
  Offset(30, -19),
  Offset(34, -2),
  Offset(26, 20),
  Offset(12, 31),
  Offset(-6, 34),
  Offset(-22, 26),
  Offset(-32, 9),
  Offset(-32, -10),
  Offset(-21, -26),
  Offset(7, -24),
  Offset(24, -9),
  Offset(20, 10),
  Offset(-9, 21),
  Offset(-25, -5),
];
const List<double> _kBurstDelay = <double>[
  0, .008, 0, .012, 0, .01, 0, .014, 0, .008, 0, .006, 0, .01, 0, .012, //
];

Future<void>? _fieldLoad;
ui.FragmentProgram? _fieldProgram;

/// 后台加载光场着色器（只加载一次）；加载不了时填充退回静止的蓝紫渐变。
Future<void> ensureIntensityFieldProgram() => _fieldLoad ??=
    ui.FragmentProgram.fromAsset('shaders/intensity_field.frag').then<void>(
      (ui.FragmentProgram program) => _fieldProgram = program,
      onError: (Object error) =>
          debugPrint('[intensity] field shader unavailable: $error'),
    );

double _mix(double a, double b, double t) => a + (b - a) * t;

double _hash(int i, int salt) {
  final double n = math.sin((i + 1) * 12.9898 + salt * 78.233) * 43758.5453;
  return n - n.floorToDouble();
}

/// 一颗星：在自己的位置附近缓慢游走。
class _Star {
  _Star(int i)
    : base = (4 + _hash(i, 14) * 92).round() / 100,
      opacity = 0.4 + _hash(i, 11) * 0.6,
      scale = 0.5 + _hash(i, 12) * 0.45,
      from = Offset(
        ((_hash(i, 1) - 0.5) * 8).roundToDouble(),
        (12 + (_hash(i, 2) - 0.5) * 14).roundToDouble(),
      ) {
    to = from;
  }

  final double base;
  final double opacity;
  final double scale;
  Offset from;
  late Offset to;
  double start = 0;
  double duration = 1;
  double next = 0;

  Offset at(double time) => Offset.lerp(
    from,
    to,
    _kStarEase.transform(((time - start) / duration).clamp(0.0, 1.0)),
  )!;

  void advance(double time, math.Random random) {
    if (time < next) return;
    from = at(time);
    duration = 1.6 * (0.8 + random.nextDouble() * 1.2);
    to = Offset(
      ((random.nextDouble() - 0.5) * 8).roundToDouble(),
      (12 + (random.nextDouble() - 0.5) * 14).roundToDouble(),
    );
    start = time;
    next = time + duration;
  }
}

class _Frame extends ChangeNotifier {
  void bump() => notifyListeners();
}

/// Fushi 外观的强度滑条；页面用 [FushiIntensitySlider]。
class FushiSolidIntensitySlider extends StatefulWidget {
  const FushiSolidIntensitySlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.onChangeEnd,
    this.divisions,
    this.label,
    this.semanticFormatterCallback,
    this.autofocus = false,
  });

  final double value;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final int? divisions;
  final String? label;
  final SemanticFormatterCallback? semanticFormatterCallback;
  final bool autofocus;

  @override
  State<FushiSolidIntensitySlider> createState() =>
      FushiSolidIntensitySliderState();
}

class FushiSolidIntensitySliderState extends State<FushiSolidIntensitySlider>
    with SingleTickerProviderStateMixin {
  final _Frame _frame = _Frame();
  final Key _visibilityKey = UniqueKey();
  final math.Random _random = math.Random(7);
  final List<_Star> _stars = <_Star>[
    for (int i = 0; i < _kStarCount; i++) _Star(i),
  ];
  final FushiSpringValue _thumb = FushiSpringValue(1);
  late final Ticker _ticker = createTicker(_tick);
  Duration _elapsed = Duration.zero;
  ui.FragmentShader? _shader;

  /// 滑块画在哪（0..1），以及正在走的那一段。
  late double _shown = _value;
  late double _from = _value;
  double _progress = 1;
  double _seconds = _kStepSeconds;

  /// 下一次 [widget.value] 变化用多久走过去；拖动中为 0（直接跟手）。
  double _nextSeconds = _kStepSeconds;

  /// 光场自己的钟，只在有光时走；揭开与粒子记的是它的读数，null = 没有。
  double _time = 0;
  double? _revealAt;
  double? _burstAt;

  bool _pressed = false;
  bool _snapped = false;
  bool _visible = true;
  double? _dragValue;

  double get _value => widget.value.clamp(0.0, 1.0);
  bool get _enabled => widget.onChanged != null;
  double get _high {
    final double t = ((_shown - 0.5) / 0.5).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  bool get _bursting =>
      _burstAt != null && _time - _burstAt! < _kBurstSeconds + 0.02;

  /// 此刻画的位置、光场强度、是否在散粒子、是否还在跑帧，供测试量动效。
  @visibleForTesting
  ({double shown, double high, bool bursting, bool ticking}) get debugState => (
    shown: _shown,
    high: _high,
    bursting: _bursting,
    ticking: _ticker.isActive,
  );

  @override
  void initState() {
    super.initState();
    if (_fieldProgram == null) {
      ensureIntensityFieldProgram().then((_) {
        if (mounted) _frame.bump();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _wake();
  }

  @override
  void didUpdateWidget(FushiSolidIntensitySlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    final double old = oldWidget.value.clamp(0.0, 1.0);
    if (old == _value) return;
    if (fushiMotionEnabled(context)) {
      if (old <= 0.5 && _value > 0.5) _revealAt = _time;
      if (old < 0.999 && _value >= 0.999) _burstAt = _time;
    }
    _from = _shown;
    _seconds = _nextSeconds;
    _nextSeconds = _kStepSeconds;
    _progress = _seconds <= 0 ? 1 : 0;
    if (_progress == 1) _shown = _value;
    _wake();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _shader?.dispose();
    _frame.dispose();
    super.dispose();
  }

  bool get _needsFrames =>
      _progress < 1 ||
      _pressed ||
      _thumb.value != 1 ||
      (_visible && (_high > 0 || _bursting));

  void _wake() {
    if (!fushiMotionEnabled(context)) {
      _ticker.stop();
      _progress = 1;
      _shown = _value;
      _thumb.jump(1);
      _revealAt = _burstAt = null;
    } else if (_needsFrames && !_ticker.isActive) {
      _elapsed = Duration.zero;
      _ticker.start();
    }
    _frame.bump();
  }

  void _tick(Duration elapsed) {
    final double dt = (elapsed - _elapsed).inMicroseconds / 1e6;
    _elapsed = elapsed;
    if (dt <= 0) return;
    if (_progress < 1) {
      _progress = math.min(1, _progress + dt / _seconds);
      _shown = _progress == 1
          ? _value
          : _mix(_from, _value, _kMoveEase.transform(_progress));
    }
    final double goal = _pressed ? _kPressedThumb / _kThumb : 1;
    final double stiffness = _pressed ? 420 : 220;
    final double omega = math.sqrt(stiffness);
    _thumb.stepOmega(
      goal,
      dt,
      omega: omega,
      damping: (_pressed ? 38 : 26) / (2 * omega),
    );
    _thumb.settle(goal);
    if (_high > 0 || _bursting) {
      _time += dt;
      for (final _Star star in _stars) {
        star.advance(_time, _random);
      }
    }
    if (!_needsFrames) _ticker.stop();
    _frame.bump();
  }

  void _setPressed(bool value) {
    if (_pressed == value) return;
    _pressed = value;
    _wake();
  }

  double _snap(double v) {
    final int? divisions = widget.divisions;
    final double clamped = v.clamp(0.0, 1.0);
    return divisions == null || divisions <= 0
        ? clamped
        : (clamped * divisions).roundToDouble() / divisions;
  }

  double _valueAt(Offset local) {
    final double travel = context.size!.width - 2 - _kInset * 2;
    if (travel <= 0) return _value;
    final double t = ((local.dx - 1 - _kInset) / travel).clamp(0.0, 1.0);
    return Directionality.of(context) == TextDirection.rtl ? 1 - t : t;
  }

  void _emit(double next, double seconds) {
    if (next == (_dragValue ?? _value)) return;
    _nextSeconds = seconds;
    widget.onChanged?.call(next);
  }

  void _tap(TapUpDetails details) {
    double t = _valueAt(details.localPosition);
    if (widget.divisions == null && (t - 0.5).abs() < _kSnapIn) t = 0.5;
    final double next = _snap(t);
    _emit(next, widget.divisions == null ? _kTapSeconds : _kStepSeconds);
    widget.onChangeEnd?.call(next);
  }

  void _dragStart(DragStartDetails details) {
    _snapped = widget.divisions == null && (_value - 0.5).abs() <= _kSnapIn;
    _setPressed(true);
    _dragTo(details.localPosition);
  }

  void _dragTo(Offset local) {
    double t = _valueAt(local);
    if (widget.divisions == null) {
      _snapped = (t - 0.5).abs() <= (_snapped ? _kSnapOut : _kSnapIn);
      if (_snapped) t = 0.5;
    }
    final double next = _snap(t);
    _emit(next, widget.divisions == null ? 0 : _kStepSeconds);
    _dragValue = next;
  }

  void _dragEnd() {
    final double? value = _dragValue;
    _dragValue = null;
    if (value != null) widget.onChangeEnd?.call(value);
  }

  double _stepped(int direction) => _snap(
    _value + direction * (widget.divisions == null ? 0.05 : 1 / _divisions),
  );

  int get _divisions => math.max(1, widget.divisions ?? 1);

  void _adjust(int direction) {
    final double next = _stepped(direction);
    if (next == _value) return;
    _emit(next, _kStepSeconds);
    widget.onChangeEnd?.call(next);
  }

  String _semantic(double v) =>
      widget.semanticFormatterCallback?.call(v) ?? '${(v * 100).round()}%';

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool dark = cs.brightness == Brightness.dark;
    return Opacity(
      opacity: _enabled ? 1 : 0.38,
      child: GlassFocusRegion(
        enabled: _enabled,
        autofocus: widget.autofocus,
        shape: const StadiumBorder(),
        isSlider: true,
        semanticLabel: widget.label,
        semanticValue: _semantic(_value),
        semanticIncreasedValue: _semantic(_stepped(1)),
        semanticDecreasedValue: _semantic(_stepped(-1)),
        semanticOnIncrease: _enabled ? () => _adjust(1) : null,
        semanticOnDecrease: _enabled ? () => _adjust(-1) : null,
        onKeyboardIncrease: _enabled ? () => _adjust(1) : null,
        onKeyboardDecrease: _enabled ? () => _adjust(-1) : null,
        child: Listener(
          onPointerDown: _enabled ? (_) => _setPressed(true) : null,
          onPointerUp: (_) => _setPressed(false),
          onPointerCancel: (_) => _setPressed(false),
          child: MouseRegion(
            cursor: _enabled ? SystemMouseCursors.click : MouseCursor.defer,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTapUp: _enabled ? _tap : null,
              onHorizontalDragStart: _enabled ? _dragStart : null,
              onHorizontalDragUpdate: _enabled
                  ? (DragUpdateDetails d) => _dragTo(d.localPosition)
                  : null,
              onHorizontalDragEnd: _enabled ? (_) => _dragEnd() : null,
              onHorizontalDragCancel: _enabled ? _dragEnd : null,
              child: VisibilityDetector(
                key: _visibilityKey,
                onVisibilityChanged: (VisibilityInfo info) {
                  if (!mounted) return;
                  _visible = info.visibleFraction > 0;
                  _wake();
                },
                child: SizedBox(
                  width: double.infinity,
                  height: _kHeight,
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _IntensityPainter(
                        state: this,
                        rtl: Directionality.of(context) == TextDirection.rtl,
                        divisions: widget.divisions,
                        ink: cs.onSurface,
                        accent: cs.primary,
                        tick: cs.onSurfaceVariant,
                        shadow: cs.shadow,
                        purple: dark ? _kPurpleDark : _kPurpleLight,
                        dark: dark,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _IntensityPainter extends CustomPainter {
  _IntensityPainter({
    required this.state,
    required this.rtl,
    required this.divisions,
    required this.ink,
    required this.accent,
    required this.tick,
    required this.shadow,
    required this.purple,
    required this.dark,
  }) : super(repaint: state._frame);

  final FushiSolidIntensitySliderState state;
  final bool rtl;
  final int? divisions;
  final Color ink;
  final Color accent;
  final Color tick;
  final Color shadow;
  final Color purple;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= _kInset * 2 + 2) return;
    canvas.save();
    if (rtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    final double p = state._shown;
    final double high = state._high;
    final Rect track = Rect.fromLTWH(
      1,
      _kTrackTop,
      size.width - 2,
      _kTrackHeight,
    );
    final double travel = track.width - _kInset * 2;
    final Offset thumb = Offset(
      track.left + _kInset + travel * p,
      _kHeight / 2,
    );
    final RRect capsule = RRect.fromRectAndRadius(
      track,
      const Radius.circular(_kTrackHeight / 2),
    );
    canvas.drawRRect(capsule, Paint()..color = ink.withValues(alpha: 0.1));
    canvas.drawRRect(
      capsule.deflate(0.25),
      Paint()
        ..color = ink.withValues(alpha: 0.06)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.5,
    );

    // 填充的末端在中段正好落在滑块中心，靠近两端时逐渐收回到轨道边上。
    final int? stops = divisions == null || divisions! <= 0 ? null : divisions;
    final double edge = stops == null ? 0.1 : 1 / stops;
    final double near = math.min(1, math.min(p / edge, (1 - p) / edge));
    final double span =
        track.width * p + (_kInset - p * _kInset * 2) * math.max(0, near);
    if (span > 0) {
      canvas.save();
      canvas.clipRRect(capsule);
      canvas.clipRect(Rect.fromLTWH(track.left, track.top, span, track.height));
      canvas.drawRect(track, Paint()..color = accent);
      if (high > 0) {
        final Rect field = track.shift(Offset(span - track.width, 0));
        _paintField(canvas, field, high);
        _paintStars(canvas, field, high);
      }
      canvas.restore();
    }

    final double ticks = 1 - high;
    if (ticks > 0.01) {
      final int count = stops ?? 2;
      for (int i = 0; i <= count; i++) {
        if (stops == null && i != 1) continue;
        final double at = i / count;
        final bool filled = at <= p + 1e-4;
        canvas.drawCircle(
          Offset(track.left + _kInset + travel * at, thumb.dy),
          2 * (1 - 0.25 * high),
          Paint()
            ..color = filled
                ? Colors.white.withValues(alpha: 0.3 * ticks)
                : tick.withValues(alpha: 0.5 * ticks),
        );
      }
    }

    if (state._bursting) _paintBurst(canvas, thumb);

    final double radius = _kThumb / 2 * state._thumb.value;
    canvas.drawCircle(
      thumb.translate(0, 1),
      radius,
      Paint()
        ..color = shadow.withValues(alpha: 0.27)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    );
    canvas.drawCircle(thumb, radius, Paint()..color = Colors.white);
    canvas.drawCircle(
      thumb,
      radius - 0.25,
      Paint()
        ..color = shadow.withValues(alpha: dark ? 0.2 : 0.15)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.5,
    );
    canvas.restore();
  }

  void _paintField(Canvas canvas, Rect rect, double alpha) {
    final ui.FragmentProgram? program = _fieldProgram;
    if (program == null) {
      canvas.drawRect(
        rect,
        Paint()
          ..shader = ui.Gradient.linear(
            rect.centerLeft,
            rect.centerRight,
            <Color>[
              Color.lerp(_kBlue, purple, 0.4)!.withValues(alpha: alpha),
              purple.withValues(alpha: alpha),
              Color.lerp(purple, _kBlue, 0.28)!.withValues(alpha: alpha),
            ],
            const <double>[0, 0.55, 1],
          ),
      );
      return;
    }
    final ui.FragmentShader shader = state._shader ??= program.fragmentShader();
    final double time = state._time;
    final double t = time * 1.25;
    final double? revealAt = state._revealAt;
    final double reveal = revealAt == null
        ? 0
        : 1 -
              _kRevealEase.transform(
                ((time - revealAt) / _kRevealSeconds).clamp(0.0, 1.0),
              );
    int slot = 0;
    void put(List<double> values) {
      for (final double value in values) {
        shader.setFloat(slot++, value);
      }
    }

    void color(Color c) => put(<double>[c.r, c.g, c.b]);
    double s(double k) => math.sin(t * k);
    double c(double k) => math.cos(t * k);
    double ws(double k) => 0.7 + 0.3 * math.sin(time * k);
    double wc(double k) => 0.7 + 0.3 * math.cos(time * k);
    const double q = 1.55;

    // 次序与 intensity_field.frag 的 uniform 声明一致。
    put(<double>[rect.left, rect.top, rect.width, rect.height]);
    put(<double>[time, alpha, reveal, 120]);
    color(purple);
    color(Color.lerp(purple, _kBlue, 0.6)!);
    color(Color.lerp(_kBlue, purple, 0.72)!);
    put(<double>[
      math.sin(time * 0.5) * 0.02,
      math.cos(time * 0.7) * 0.02,
      math.sin(time * 0.6) * 0.02,
    ]);
    put(<double>[(.18 + s(.42) * .18) * q, .36 + c(.5) * .42]);
    put(<double>[(.34 + c(.62) * .24) * q, .62 + s(.47) * .38]);
    put(<double>[(.52 + s(.38) * .28) * q, .3 + c(.58) * .36]);
    put(<double>[(.7 + c(.54) * .24) * q, .68 + s(.41) * .36]);
    put(<double>[(.88 + s(.74) * .16) * q, .36 + c(.64) * .4]);
    put(<double>[(.12 + c(.48) * .2) * q, .72 + s(.7) * .3]);
    put(<double>[(.3 + s(.58) * .22) * q, .44 + c(.52) * .42]);
    put(<double>[(.46 + c(.68) * .26) * q, .72 + s(.56) * .32]);
    put(<double>[(.6 + s(.44) * .28) * q, .26 + c(.6) * .38]);
    put(<double>[(.76 + c(.5) * .22) * q, .54 + s(.66) * .4]);
    put(<double>[(.92 + s(.7) * .15) * q, .66 + c(.46) * .3]);
    put(<double>[(.06 + c(.4) * .14) * q, .32 + s(.6) * .4]);
    put(<double>[ws(.91), wc(1.07), ws(.76), wc(1.18)]);
    put(<double>[ws(1.03), wc(.83), ws(1.24), wc(.96)]);
    put(<double>[ws(1.11), wc(.72), ws(1.29), wc(.88)]);
    canvas.drawRect(rect, Paint()..shader = shader);
  }

  void _paintStars(Canvas canvas, Rect rect, double high) {
    for (int i = 0; i < state._stars.length; i++) {
      final _Star star = state._stars[i];
      final double alpha =
          (high * _kStarCount - i).clamp(0.0, 1.0) * star.opacity;
      if (alpha <= 0.01) continue;
      final Offset at =
          rect.topLeft +
          Offset(rect.width * star.base, 0) +
          star.at(state._time);
      final double radius = 1.5 * star.scale;
      canvas.drawCircle(
        at,
        radius + 2.5 * star.scale,
        Paint()..color = Colors.white.withValues(alpha: 0.119 * alpha),
      );
      canvas.drawCircle(
        at,
        radius,
        Paint()..color = Colors.white.withValues(alpha: 0.72 * alpha),
      );
    }
  }

  void _paintBurst(Canvas canvas, Offset center) {
    for (int i = 0; i < _kBurstTo.length; i++) {
      final double t =
          (state._time - state._burstAt! - _kBurstDelay[i]) / _kBurstSeconds;
      if (t <= 0 || t >= 1) continue;
      final double opacity;
      final double scale;
      final double moved;
      if (t < 0.22) {
        final double e = _kBurstEase.transform(t / 0.22);
        opacity = e;
        scale = _mix(0.25, 1.28, e);
        moved = 0;
      } else {
        final double e = _kBurstEase.transform((t - 0.22) / 0.78);
        opacity = 1 - e;
        scale = _mix(1.28, 0.55, e);
        moved = e;
      }
      final double blue = i % 4 == 2
          ? 0.18
          : i % 4 == 0 && i > 0
          ? 0.32
          : 0;
      canvas.drawCircle(
        center + _kBurstTo[i] * moved,
        2.5 * scale,
        Paint()
          ..color = Color.lerp(
            purple,
            _kBlue,
            blue,
          )!.withValues(alpha: opacity.clamp(0.0, 1.0)),
      );
    }
  }

  @override
  bool shouldRepaint(_IntensityPainter old) =>
      old.rtl != rtl ||
      old.divisions != divisions ||
      old.ink != ink ||
      old.accent != accent ||
      old.tick != tick ||
      old.shadow != shadow ||
      old.purple != purple ||
      old.dark != dark;
}
