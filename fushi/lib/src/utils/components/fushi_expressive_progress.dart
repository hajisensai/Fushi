import 'dart:async';
import 'dart:math' as math;

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:flutter/foundation.dart' show listEquals;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';

// Material 3 Expressive（2025-05）的进度与加载指示。
//
// material_ui 1.8～1.10 只带了 Expressive 的形状引擎（[MaterialShapes] /
// [RoundedPolygon] / [MaterialShapeBorder]），没有 Expressive 进度组件（波浪
// 进度条 / LoadingIndicator），所以这里按 M3 Expressive 规格自绘，只给 MD3
// 设计系统用（Apple 设计系统走 iOS / macOS 形态，见 glass/fushi_glass_feedback）：
//
// - [FushiWavyLinearProgress]：线性进度。确定态已填段是正弦波（振幅 3、波长
//   40、线宽 4、圆头），值在变化时波形缓慢向前流动（静止的值只保留波形、
//   不跑动画，见 [_RepeatingTicker]），进度接近 0 / 1 时振幅收平；轨道是
//   直线，与已填段之间留缝，尾端一个停止点。不定态是两段波浪沿轨道滑动。
// - [FushiWavyCircularProgress]：圆形进度。波浪绕环一周（振幅 1.6、波长约
//   15），确定态带缝 + 直线底环；不定态是一段长度呼吸、整体旋转的波浪弧。
// - [FushiExpressiveLoadingIndicator]：不定态「加载」——主色形状在官方
//   [MaterialShapes] 之间连续变形并旋转（与 Compose M3E LoadingIndicator 默认
//   序列一致：软爆裂 → 9 瓣饼干 → 五边形 → 胶囊 → 太阳 → 4 瓣饼干 → 椭圆），
//   可选 primaryContainer 圆底（contained）。变形走 [MaterialShapeBorder] 的
//   lerp（曲线配对按形状对全局缓存，每帧只插值三次贝塞尔），节拍用带回弹的
//   弹簧感曲线。
//
// 每个控件只有一个 AnimationController，画在 RepaintBoundary 里；确定态只在
// 值变化后的 [kWavyProgressFlowSettle] 内跑（静止进度条零帧开销）；系统「减少
// 动态效果」（MediaQuery.disableAnimations）时退回直线 / 静止、不跑动画。
// 墨水屏不用这里（调用方退回 Material 原控件的墨水屏处理）。
//
// Apple 设计系统（isGlassDesign）下三个控件在内部改走 Apple 进度，直接调用点
// 也不会漏出 M3E 形态（不跑 ticker、不画波浪 / 形变）：
// - [FushiWavyLinearProgress] → [FushiAppleLinearProgress] 细线（不超过 iOS 4 /
//   macOS 3 的线宽，忽略 waving / 停止点 / 缝）；
// - [FushiWavyCircularProgress] 不定态 → 菊花 [fushiAppleActivityIndicator]，
//   确定态 → 细圆环 [FushiAppleProgressRing]（外框与内边距不变，不跳布局）；
// - [FushiExpressiveLoadingIndicator] → 菊花（iOS 没有 contained 圆底）。
// 调用方显式给的颜色照用。

/// Apple 线性进度的线宽上限：触屏 4、桌面（macOS 尺寸档）3。
double _appleLinearMaxHeight(BuildContext context) {
  return switch (Theme.of(context).platform) {
    TargetPlatform.macOS || TargetPlatform.windows || TargetPlatform.linux => 3,
    _ => 4,
  };
}

/// 确定态的值停止变化多久后波形停止流动（形状保留，只是相位定住）。
const Duration kWavyProgressFlowSettle = Duration(seconds: 3);

/// 按需启停的单个 repeat 控制器：只在需要动画时跑，避免常驻 ticker。
///
/// 不定态一直跑；确定态只在**值还在变**时让波形流动——流动表达的是「任务正在
/// 推进」，而确定态进度条大多是静止的数值展示（继续观看卡片的观看进度、合集
/// 详情、选集栏）。原先确定态无条件常驻 ticker，静止进度条也每个 vsync 整帧
/// 重绘，首页一张继续观看卡片就让主线程常年 ~17% 占用（启动后持续卡顿的来源）。
mixin _RepeatingTicker<T extends StatefulWidget>
    on State<T>, SingleTickerProviderStateMixin<T>, StateResourceScope<T> {
  AnimationController? _ticker;
  Timer? _settleTimer;
  double? _lastValue;
  bool _valueMoving = false;

  Duration get tickerPeriod;

  /// 当前进度值；null = 不定态。
  double? get progressValue;

  /// 这个控件此刻允许动画（减少动态效果 / Apple 设计系统 / 振幅为零时为 false）。
  bool wantsAnimation(BuildContext context);

  AnimationController? get ticker => _ticker;

  void syncTicker() {
    final bool run =
        wantsAnimation(context) && (progressValue == null || _valueMoving);
    if (run) {
      final AnimationController c = _ticker ??= AnimationController(
        vsync: this,
        duration: tickerPeriod,
      );
      if (!c.isAnimating) c.repeat();
    } else {
      _ticker?.stop();
    }
  }

  /// 确定态的值变了 → 流动，[kWavyProgressFlowSettle] 内没再变 → 停。
  void _trackValueChange() {
    final double? value = progressValue;
    if (value != null && _lastValue != null && value != _lastValue) {
      _valueMoving = true;
      _settleTimer?.cancel();
      _settleTimer = ownTimer(
        Timer(kWavyProgressFlowSettle, () {
          _valueMoving = false;
          if (mounted) syncTicker();
        }),
        slot: #settle,
      );
    }
    _lastValue = value;
  }

  @override
  void initState() {
    super.initState();
    _lastValue = progressValue;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    syncTicker();
  }

  @override
  void didUpdateWidget(T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _trackValueChange();
    syncTicker();
  }

  @override
  void dispose() {
    _settleTimer?.cancel();
    _ticker?.dispose();
    super.dispose();
  }
}

/// 进度接近两端时振幅收平的系数（M3 Expressive：起步与收尾是直线）。
double _amplitudeEase(double value) {
  final double head = (value / 0.1).clamp(0.0, 1.0);
  final double tail = ((1 - value) / 0.05).clamp(0.0, 1.0);
  return Curves.easeInOut.transform(math.min(head, tail));
}

// ---------------------------------------------------------------------------
// 线性
// ---------------------------------------------------------------------------

/// M3 Expressive 波浪线性进度条，撑满父级宽度（与 Material 线性进度条一致）。
///
/// 布局高度 = 线宽 + 2 × 振幅（默认 4 + 6 = 10）；父级高度不够时振幅自动压小
/// 以适配（极端情况下退成直线），不撑破调用点原有的布局。
class FushiWavyLinearProgress extends StatefulWidget {
  const FushiWavyLinearProgress({
    super.key,
    this.value,
    required this.color,
    required this.trackColor,
    this.strokeWidth = 4,
    this.trackGap = 4,
    this.stopIndicatorColor,
    this.stopIndicatorRadius,
    this.semanticsLabel,
    this.semanticsValue,
    this.waving = true,
  });

  final double? value;
  final Color color;
  final Color trackColor;
  final double strokeWidth;
  final double trackGap;

  /// false = 已填段收平成直线、停止流动（确定态；如有声书暂停时）。振幅以
  /// 300ms 过渡收放，恢复时重新起波。不定态忽略。
  final bool waving;

  /// 尾端停止点颜色；null = 与已填段同色，透明 = 不画。
  final Color? stopIndicatorColor;
  final double? stopIndicatorRadius;
  final String? semanticsLabel;
  final String? semanticsValue;

  static const double amplitude = 3;
  static const double wavelength = 40;

  @override
  State<FushiWavyLinearProgress> createState() =>
      _FushiWavyLinearProgressState();
}

class _FushiWavyLinearProgressState extends State<FushiWavyLinearProgress>
    with
        SingleTickerProviderStateMixin<FushiWavyLinearProgress>,
        StateResourceScope<FushiWavyLinearProgress>,
        _RepeatingTicker<FushiWavyLinearProgress> {
  // 不定态一轮 1.8 秒（与 Material 线性不定态同节拍）；确定态复用同一个控制器
  // 推波形相位（一轮流过一个波长）。
  @override
  Duration get tickerPeriod => const Duration(milliseconds: 1800);

  @override
  double? get progressValue => widget.value;

  // 确定态在两端振幅收平成直线（[_amplitudeEase] 为 0），相位流动看不见，
  // 不跑控制器——否则「已看完」贴底满条这类静止装饰会永远每帧重绘。
  @override
  bool wantsAnimation(BuildContext context) {
    if (!fushiMotionEnabled(context) || isGlassDesign(context)) return false;
    final double? value = widget.value;
    if (value != null && !widget.waving) return false;
    return value == null || _amplitudeEase(value.clamp(0.0, 1.0)) > 0;
  }

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context)) {
      // 父级给紧高度（如 SizedBox(height: 12)）时细线垂直居中，不被撑成粗条。
      return Align(
        heightFactor: 1,
        child: FushiAppleLinearProgress(
          value: widget.value,
          height: math.min(widget.strokeWidth, _appleLinearMaxHeight(context)),
          color: widget.color,
          trackColor: widget.trackColor,
          semanticsLabel: widget.semanticsLabel,
          semanticsValue: widget.semanticsValue,
        ),
      );
    }
    final double? value = widget.value;
    final bool motion = fushiMotionEnabled(context);
    final double stroke = widget.strokeWidth;
    final double amp = motion ? FushiWavyLinearProgress.amplitude : 0;
    return Semantics(
      label: widget.semanticsLabel,
      value:
          widget.semanticsValue ??
          (value == null ? null : '${(value.clamp(0.0, 1.0) * 100).round()}%'),
      // 不用 LayoutBuilder（它不支持固有尺寸查询，放进 IntrinsicHeight 等会抛）：
      // 高度在 [线宽, 线宽 + 2 × 振幅] 之间由父约束决定，画家按实际高度收振幅。
      child: RepaintBoundary(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: double.infinity,
            minHeight: stroke,
            maxHeight: stroke + amp * 2,
          ),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(
              end: value != null && !widget.waving ? 0 : amp,
            ),
            duration: fushiMotionDuration(context, Durations.medium2),
            curve: FushiMotion.enter,
            builder: (BuildContext context, double liveAmp, Widget? _) {
              return TweenAnimationBuilder<double>(
                tween: Tween<double>(end: (value ?? 0).clamp(0.0, 1.0)),
                duration: fushiMotionDuration(context, Durations.medium1),
                curve: FushiMotion.enter,
                builder:
                    (BuildContext context, double animatedValue, Widget? _) {
                      return CustomPaint(
                        size: Size(double.infinity, stroke + amp * 2),
                        painter: _WavyLinearPainter(
                          progress: ticker,
                          value: value == null ? null : animatedValue,
                          color: widget.color,
                          trackColor: widget.trackColor,
                          stopColor: widget.stopIndicatorColor ?? widget.color,
                          stopRadius: widget.stopIndicatorRadius ?? stroke / 2,
                          strokeWidth: stroke,
                          gap: widget.trackGap,
                          amplitude: liveAmp,
                          rtl: Directionality.of(context) == TextDirection.rtl,
                        ),
                      );
                    },
              );
            },
          ),
        ),
      ),
    );
  }
}

class _WavyLinearPainter extends CustomPainter {
  _WavyLinearPainter({
    required this.progress,
    required this.value,
    required this.color,
    required this.trackColor,
    required this.stopColor,
    required this.stopRadius,
    required this.strokeWidth,
    required this.gap,
    required this.amplitude,
    required this.rtl,
  }) : super(repaint: progress);

  final Animation<double>? progress;
  final double? value;
  final Color color;
  final Color trackColor;
  final Color stopColor;
  final double stopRadius;
  final double strokeWidth;
  final double gap;
  final double amplitude;
  final bool rtl;

  // Material 线性不定态的两段线头 / 线尾节拍（1800ms 一轮）。
  static const Curve _line1Head = Interval(
    0,
    750 / 1800,
    curve: Cubic(0.2, 0, 0.8, 1),
  );
  static const Curve _line1Tail = Interval(
    333 / 1800,
    (333 + 750) / 1800,
    curve: Cubic(0.4, 0, 1, 1),
  );
  static const Curve _line2Head = Interval(
    1000 / 1800,
    (1000 + 567) / 1800,
    curve: Cubic(0, 0, 0.65, 1),
  );
  static const Curve _line2Tail = Interval(
    1267 / 1800,
    (1267 + 533) / 1800,
    curve: Cubic(0.10, 0, 0.45, 1),
  );

  Paint _stroke(Color c) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = strokeWidth
    ..strokeCap = StrokeCap.round
    ..color = c;

  @override
  void paint(Canvas canvas, Size size) {
    final double t = progress?.value ?? 0;
    final double cy = size.height / 2;
    final double half = strokeWidth / 2;
    // 父级给的高度不够完整振幅时按实际高度收小（极端情况退成直线）。
    final double amplitude = math.min(
      this.amplitude,
      math.max(0, (size.height - strokeWidth) / 2),
    );
    // 圆头会伸出端点半个线宽：可画区间两端各内缩半个线宽。
    final double left = half;
    final double right = size.width - half;
    final double usable = right - left;
    if (usable <= 0) return;
    // 波形相位：一轮控制器流过一个波长（向进度方向流动）。
    final double phase = t * 2 * math.pi;

    double xOf(double f) => rtl ? right - usable * f : left + usable * f;

    void wave(double f0, double f1, double amp) {
      if (f1 - f0 <= 0) return;
      final double a = xOf(f0);
      final double b = xOf(f1);
      final double lo = math.min(a, b);
      final double hi = math.max(a, b);
      final Path path = Path();
      final double dir = rtl ? -1 : 1;
      // 两端包络：波形在已填段首尾各半个波长内从中线平滑起落。否则起点落在
      // 正弦的任意相位上——段很短时（如全书 7%）整段只剩一个翘起的「钩子」，
      // 段首也会离开轨道中线（2026-10-09 书内统计面板反馈）。
      const double taperSpan = FushiWavyLinearProgress.wavelength / 2;
      double envelope(double x) {
        final double edge = math.min(x - lo, hi - x);
        final double f = (edge / taperSpan).clamp(0.0, 1.0);
        return f * f * (3 - 2 * f);
      }

      double yAt(double x) =>
          cy +
          amp *
              envelope(x) *
              math.sin(
                2 * math.pi * (x * dir) / FushiWavyLinearProgress.wavelength -
                    phase,
              );
      path.moveTo(lo, yAt(lo));
      for (double x = lo + 1; x < hi; x += 1) {
        path.lineTo(x, yAt(x));
      }
      path.lineTo(hi, yAt(hi));
      canvas.drawPath(path, _stroke(color));
    }

    void line(double f0, double f1, Color c) {
      if (f1 - f0 <= 0) return;
      canvas.drawLine(Offset(xOf(f0), cy), Offset(xOf(f1), cy), _stroke(c));
    }

    // 缝（含两侧圆头）换算成分数。
    final double gapF = (gap + strokeWidth) / usable;
    final double? v = value;
    if (v != null) {
      final double amp = amplitude * _amplitudeEase(v);
      if (v > 0) wave(0, v, amp);
      final double trackStart = v <= 0 ? 0 : v + gapF;
      if (trackStart < 1) line(trackStart, 1, trackColor);
      // 停止点：轨道尾端一个已填色小圆点（进度到头后被已填段盖住）。
      if (stopColor.a > 0 && v < 1) {
        canvas.drawCircle(
          Offset(xOf(1), cy),
          math.min(stopRadius, half),
          Paint()..color = stopColor,
        );
      }
      return;
    }

    // 不定态：两段波浪沿轨道滑动，空处是带缝的直线轨道。
    final List<(double, double)> segments = <(double, double)>[
      (_line1Tail.transform(t), _line1Head.transform(t)),
      (_line2Tail.transform(t), _line2Head.transform(t)),
    ];
    double cursor = 0;
    for (final (double s, double e) in segments) {
      if (e - s <= 0.001) continue;
      line(cursor, s - gapF, trackColor);
      wave(s, e, amplitude);
      cursor = e + gapF;
    }
    line(cursor, 1, trackColor);
  }

  @override
  bool shouldRepaint(_WavyLinearPainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.stopColor != stopColor ||
      oldDelegate.stopRadius != stopRadius ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.gap != gap ||
      oldDelegate.amplitude != amplitude ||
      oldDelegate.rtl != rtl ||
      oldDelegate.progress != progress;
}

// ---------------------------------------------------------------------------
// 圆形
// ---------------------------------------------------------------------------

/// M3 Expressive 波浪圆形进度。默认外框 40、内边距 4（与 Flutter M3 2024 版
/// CircularProgressIndicator 的布局尺寸一致，替换后不跳布局）；父级紧约束更小
/// 时跟着缩，线宽与振幅等比收小。
class FushiWavyCircularProgress extends StatefulWidget {
  const FushiWavyCircularProgress({
    super.key,
    this.value,
    required this.color,
    required this.trackColor,
    this.strokeWidth = 4,
    this.trackGap = 4,
    this.size = 40,
    this.padding = const EdgeInsets.all(4),
    this.semanticsLabel,
    this.semanticsValue,
  });

  final double? value;
  final Color color;
  final Color trackColor;
  final double strokeWidth;
  final double trackGap;
  final double size;
  final EdgeInsetsGeometry padding;
  final String? semanticsLabel;
  final String? semanticsValue;

  @override
  State<FushiWavyCircularProgress> createState() =>
      _FushiWavyCircularProgressState();
}

class _FushiWavyCircularProgressState extends State<FushiWavyCircularProgress>
    with
        SingleTickerProviderStateMixin<FushiWavyCircularProgress>,
        StateResourceScope<FushiWavyCircularProgress>,
        _RepeatingTicker<FushiWavyCircularProgress> {
  // 不定态：一轮 8 秒里 6 次「伸长—收缩」呼吸（每次 1.333 秒，与 Material
  // 圆形不定态同节拍）；确定态同一个控制器推波形相位。
  @override
  Duration get tickerPeriod => const Duration(milliseconds: 8000);

  @override
  double? get progressValue => widget.value;

  @override
  bool wantsAnimation(BuildContext context) =>
      fushiMotionEnabled(context) && !isGlassDesign(context);

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context)) return _buildApple(context);
    final double? value = widget.value;
    final bool motion = fushiMotionEnabled(context);
    return Semantics(
      label: widget.semanticsLabel,
      value:
          widget.semanticsValue ??
          (value == null ? null : '${(value.clamp(0.0, 1.0) * 100).round()}%'),
      child: SizedBox.square(
        dimension: widget.size,
        child: Padding(
          padding: widget.padding,
          child: RepaintBoundary(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: (value ?? 0).clamp(0.0, 1.0)),
              duration: fushiMotionDuration(context, Durations.medium1),
              curve: FushiMotion.enter,
              builder: (BuildContext context, double animatedValue, Widget? _) {
                return CustomPaint(
                  painter: _WavyCircularPainter(
                    progress: ticker,
                    value: value == null ? null : animatedValue,
                    color: widget.color,
                    trackColor: widget.trackColor,
                    strokeWidth: widget.strokeWidth,
                    gap: widget.trackGap,
                    wavy: motion,
                    clockwise: Directionality.of(context) != TextDirection.rtl,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// Apple：外框 [FushiWavyCircularProgress.size] 与内边距不变，不定态菊花、
  /// 确定态细圆环（小外框线宽 2，否则 3）。
  Widget _buildApple(BuildContext context) {
    final double? value = widget.value;
    final double inner = math.max(
      0,
      widget.size - widget.padding.resolve(Directionality.of(context)).vertical,
    );
    final Widget indicator;
    if (value == null) {
      final Widget spinner = fushiAppleActivityIndicator(
        context,
        size: inner,
        color: widget.color,
      );
      indicator = widget.semanticsLabel == null
          ? spinner
          : Semantics(label: widget.semanticsLabel, child: spinner);
    } else {
      indicator = FushiAppleProgressRing(
        value: value,
        size: inner,
        strokeWidth: inner <= 24 ? 2 : 3,
        color: widget.color,
        trackColor: widget.trackColor,
        semanticsLabel: widget.semanticsLabel,
        semanticsValue: widget.semanticsValue,
      );
    }
    return SizedBox.square(
      dimension: widget.size,
      child: Padding(padding: widget.padding, child: indicator),
    );
  }
}

class _WavyCircularPainter extends CustomPainter {
  _WavyCircularPainter({
    required this.progress,
    required this.value,
    required this.color,
    required this.trackColor,
    required this.strokeWidth,
    required this.gap,
    required this.wavy,
    required this.clockwise,
  }) : super(repaint: progress);

  final Animation<double>? progress;
  final double? value;
  final Color color;
  final Color trackColor;
  final double strokeWidth;
  final double gap;
  final bool wavy;
  final bool clockwise;

  @override
  void paint(Canvas canvas, Size size) {
    final double side = math.min(size.width, size.height);
    if (side <= 0) return;
    // 小尺寸（调用点塞进 14~20 的格子）时线宽 / 振幅按 32 的基准等比缩。
    final double k = (side / 32).clamp(0.0, 1.0);
    final double stroke = math.max(1.5, strokeWidth * k);
    final double amp = wavy ? 1.6 * k : 0;
    final Offset c = size.center(Offset.zero);
    final double radius = side / 2 - stroke / 2 - amp;
    if (radius <= 0) return;
    // 波长约 15：按周长取整数个波，首尾接得上。
    final int waves = math.max(3, (2 * math.pi * radius / 15).round());
    final double t = progress?.value ?? 0;
    final double phase = t * 2 * math.pi * 6;
    final double dir = clockwise ? 1 : -1;
    final Paint stroked = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;

    void waveArc(double start, double sweep, double a) {
      if (sweep <= 0) return;
      final Path path = Path();
      final int steps = math.max(8, (sweep * radius).ceil());
      for (int i = 0; i <= steps; i++) {
        final double theta = start + sweep * i / steps;
        final double r = radius + a * math.sin(waves * theta - phase);
        final double angle = -math.pi / 2 + dir * theta;
        final Offset p = c + Offset(math.cos(angle), math.sin(angle)) * r;
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      canvas.drawPath(path, stroked..color = color);
    }

    // 缝（含两侧圆头）换算成弧度。
    final double gapAngle = (gap + stroke) / radius;
    final double? v = value;
    if (v != null) {
      final double sweep = 2 * math.pi * v;
      waveArc(0, sweep, amp * _amplitudeEase(v));
      final double trackStart = v <= 0 ? 0 : sweep + gapAngle;
      final double trackEnd = v <= 0 ? 2 * math.pi : 2 * math.pi - gapAngle;
      if (trackEnd > trackStart) {
        canvas.drawArc(
          Rect.fromCircle(center: c, radius: radius),
          -math.pi / 2 + dir * trackStart,
          dir * (trackEnd - trackStart),
          false,
          stroked..color = trackColor,
        );
      }
      return;
    }

    // 不定态：每 1/6 轮一次「线头先跑、线尾追上」，弧长在 ~10° 与 ~270°
    // 之间呼吸；每次呼吸后起点累进 270°，再叠一个整体慢转。
    final double cycles = t * 6;
    final int index = cycles.floor();
    final double p = cycles - index;
    final double head = Curves.fastOutSlowIn.transform((p * 2).clamp(0.0, 1.0));
    final double tail = Curves.fastOutSlowIn.transform(
      (p * 2 - 1).clamp(0.0, 1.0),
    );
    const double maxSweep = math.pi * 1.5;
    const double minSweep = math.pi / 18;
    final double base = index * maxSweep + t * 2 * math.pi * 2;
    final double start = base + tail * maxSweep;
    final double sweep = minSweep + (head - tail) * (maxSweep - minSweep);
    waveArc(start, sweep, amp);
  }

  @override
  bool shouldRepaint(_WavyCircularPainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.gap != gap ||
      oldDelegate.wavy != wavy ||
      oldDelegate.clockwise != clockwise ||
      oldDelegate.progress != progress;
}

// ---------------------------------------------------------------------------
// 分段圆环
// ---------------------------------------------------------------------------

/// 多任务分段进度环：一圈按 [values] 的个数切成等长弧段（段间留缝），每段是
/// 一项任务自己的进度；只有一段时就是整圈（与 [FushiWavyCircularProgress] 的
/// 确定态同形）。
///
/// - MD3：已填部分是波浪（振幅 1.6、波长约 15，两端收平），未填部分是直线轨道；
///   某段为 null（不定态）时，一小截波浪在该段内来回滑动。
/// - Apple：细圆头弧、不画波浪；不定态段画成半透明满段（同
///   [FushiAppleLinearProgress] 静止不定态）、不跑动画。
///
/// 外框 [size] × [size]，环贴外框内沿画（没有内边距），中心留给调用方叠图标。
/// [colors] 与 [values] 一一对应。墨水屏调用方先过 `einkSafeProgressValue`
/// 把不定态钉成 0（不跑往复动画）。
class FushiSegmentedProgressRing extends StatefulWidget {
  const FushiSegmentedProgressRing({
    super.key,
    required this.values,
    required this.colors,
    required this.trackColor,
    this.size = 40,
    this.strokeWidth = 3,
    this.semanticsLabel,
  }) : assert(values.length == colors.length);

  final List<double?> values;
  final List<Color> colors;
  final Color trackColor;
  final double size;
  final double strokeWidth;
  final String? semanticsLabel;

  @override
  State<FushiSegmentedProgressRing> createState() =>
      _FushiSegmentedProgressRingState();
}

class _FushiSegmentedProgressRingState extends State<FushiSegmentedProgressRing>
    with
        SingleTickerProviderStateMixin<FushiSegmentedProgressRing>,
        StateResourceScope<FushiSegmentedProgressRing>,
        _RepeatingTicker<FushiSegmentedProgressRing> {
  // 不定态的滑块一个来回 2.4 秒；确定态同一个控制器推波形相位。
  @override
  Duration get tickerPeriod => const Duration(milliseconds: 2400);

  // 任一段不定 → 一直跑；全部确定时把各段之和当「值」，任一段推进即流动。
  @override
  double? get progressValue {
    double sum = 0;
    for (final double? v in widget.values) {
      if (v == null) return null;
      sum += v;
    }
    return sum;
  }

  @override
  bool wantsAnimation(BuildContext context) =>
      fushiMotionEnabled(context) && !isGlassDesign(context);

  @override
  Widget build(BuildContext context) {
    final bool apple = isGlassDesign(context);
    final bool motion = fushiMotionEnabled(context) && !apple;
    return Semantics(
      label: widget.semanticsLabel,
      child: SizedBox.square(
        dimension: widget.size,
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _SegmentedRingPainter(
              progress: ticker,
              values: widget.values,
              colors: widget.colors,
              trackColor: widget.trackColor,
              strokeWidth: apple
                  ? math.min(widget.strokeWidth, widget.size <= 28 ? 2 : 3)
                  : widget.strokeWidth,
              wavy: motion,
              animateIndeterminate: motion,
              clockwise: Directionality.of(context) != TextDirection.rtl,
            ),
          ),
        ),
      ),
    );
  }
}

class _SegmentedRingPainter extends CustomPainter {
  _SegmentedRingPainter({
    required this.progress,
    required this.values,
    required this.colors,
    required this.trackColor,
    required this.strokeWidth,
    required this.wavy,
    required this.animateIndeterminate,
    required this.clockwise,
  }) : super(repaint: progress);

  final Animation<double>? progress;
  final List<double?> values;
  final List<Color> colors;
  final Color trackColor;
  final double strokeWidth;
  final bool wavy;
  final bool animateIndeterminate;
  final bool clockwise;

  /// 不定态滑块占所在段的比例。
  static const double _chunk = 0.35;

  @override
  void paint(Canvas canvas, Size size) {
    final int n = values.length;
    final double side = math.min(size.width, size.height);
    if (n == 0 || side <= 0) return;
    final double amp = wavy ? 1.6 * (side / 40).clamp(0.0, 1.0) : 0;
    final Offset c = size.center(Offset.zero);
    final double radius = side / 2 - strokeWidth / 2 - amp;
    if (radius <= 0) return;
    final int waves = math.max(3, (2 * math.pi * radius / 15).round());
    final double t = progress?.value ?? 0;
    final double phase = t * 2 * math.pi;
    final double dir = clockwise ? 1 : -1;
    // 缝（含两侧圆头）换算成弧度；段间缝与段内「已填 / 轨道」缝同宽。
    final double gap = (strokeWidth + 3) / radius;
    final double segment = n == 1 ? 2 * math.pi : (2 * math.pi - n * gap) / n;
    if (segment <= 0) return;
    final Rect rect = Rect.fromCircle(center: c, radius: radius);
    final Paint stroked = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    void waveArc(double start, double sweep, double a, Color color) {
      if (sweep <= 0) return;
      final Path path = Path();
      final int steps = math.max(8, (sweep * radius).ceil());
      for (int i = 0; i <= steps; i++) {
        final double theta = start + sweep * i / steps;
        final double r = radius + a * math.sin(waves * theta - phase);
        final double angle = -math.pi / 2 + dir * theta;
        final Offset p = c + Offset(math.cos(angle), math.sin(angle)) * r;
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      canvas.drawPath(path, stroked..color = color);
    }

    void trackArc(double start, double end, Color color) {
      if (end - start <= 0) return;
      canvas.drawArc(
        rect,
        -math.pi / 2 + dir * start,
        dir * (end - start),
        false,
        stroked..color = color,
      );
    }

    for (int i = 0; i < n; i++) {
      // 第一段从 12 点（偏半个缝）起；单段整圈时尾端留一个缝给轨道收口。
      final double start = n == 1 ? 0 : i * (segment + gap) + gap / 2;
      final double end = n == 1 ? 2 * math.pi - gap : start + segment;
      final double usable = end - start;
      final Color color = colors[i];
      final double? v = values[i];
      if (v != null) {
        final double value = v.clamp(0.0, 1.0);
        final double filled = (n == 1 ? 2 * math.pi : usable) * value;
        waveArc(
          start,
          math.min(filled, usable),
          amp * _amplitudeEase(value),
          color,
        );
        trackArc(value <= 0 ? start : start + filled + gap, end, trackColor);
        continue;
      }
      if (!animateIndeterminate) {
        trackArc(start, end, color.withValues(alpha: color.a * 0.5));
        continue;
      }
      // 不定态：一截波浪在段内往返（余弦缓动，两端停顿自然）。
      final double chunk = usable * _chunk;
      final double travel = 0.5 - 0.5 * math.cos(2 * math.pi * t);
      final double s = start + (usable - chunk) * travel;
      trackArc(start, s - gap, trackColor);
      waveArc(s, chunk, amp, color);
      trackArc(s + chunk + gap, end, trackColor);
    }
  }

  @override
  bool shouldRepaint(_SegmentedRingPainter oldDelegate) =>
      !listEquals(oldDelegate.values, values) ||
      !listEquals(oldDelegate.colors, colors) ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.wavy != wavy ||
      oldDelegate.animateIndeterminate != animateIndeterminate ||
      oldDelegate.clockwise != clockwise ||
      oldDelegate.progress != progress;
}

// ---------------------------------------------------------------------------
// LoadingIndicator
// ---------------------------------------------------------------------------

/// M3 Expressive 默认 LoadingIndicator 的形状序列（官方 [MaterialShapes]，与
/// Compose `LoadingIndicatorDefaults.IndeterminateIndicatorPolygons` 同序）。
/// 包成 [MaterialShapeBorder] 后相邻两项 lerp 即形变；配对结果由
/// [MaterialShapeBorder] 按形状对缓存，所有指示器共用。
final List<MaterialShapeBorder> _kLoadingShapes = <MaterialShapeBorder>[
  for (final RoundedPolygon shape in <RoundedPolygon>[
    MaterialShapes.softBurst,
    MaterialShapes.cookie9Sided,
    MaterialShapes.pentagon,
    MaterialShapes.pill,
    MaterialShapes.sunny,
    MaterialShapes.cookie4Sided,
    MaterialShapes.oval,
  ])
    MaterialShapeBorder(shape: shape),
];

/// 弹簧感节拍：快速冲过目标再回落（阻尼回弹）。
const Curve _kMorphCurve = Cubic(0.34, 1.45, 0.64, 1);

/// M3 Expressive LoadingIndicator（不定态「加载」，区别于进度环）：主色形状
/// 在官方 [MaterialShapes] 之间连续变形并旋转。[contained] 为 true 时铺 primaryContainer
/// 圆底、形状用 onPrimaryContainer。默认外框 48，形状占 38/48。
///
/// 系统「减少动态效果」时停在静止的软爆裂形（序列首项），不动画。
class FushiExpressiveLoadingIndicator extends StatefulWidget {
  const FushiExpressiveLoadingIndicator({
    super.key,
    this.size = 48,
    this.contained = false,
    this.color,
    this.containerColor,
    this.semanticsLabel,
  });

  final double size;
  final bool contained;
  final Color? color;
  final Color? containerColor;
  final String? semanticsLabel;

  @override
  State<FushiExpressiveLoadingIndicator> createState() =>
      _FushiExpressiveLoadingIndicatorState();
}

class _FushiExpressiveLoadingIndicatorState
    extends State<FushiExpressiveLoadingIndicator>
    with
        SingleTickerProviderStateMixin<FushiExpressiveLoadingIndicator>,
        StateResourceScope<FushiExpressiveLoadingIndicator>,
        _RepeatingTicker<FushiExpressiveLoadingIndicator> {
  /// 每次变形 650ms，一轮走完全部形状。
  static const int _morphMs = 650;

  @override
  Duration get tickerPeriod =>
      Duration(milliseconds: _morphMs * _kLoadingShapes.length);

  // 「加载」恒为不定态，一直变形。
  @override
  double? get progressValue => null;

  @override
  bool wantsAnimation(BuildContext context) =>
      fushiMotionEnabled(context) && !isGlassDesign(context);

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context)) {
      // iOS / macOS 的不定态「加载」是菊花：不变形、不铺 contained 圆底；
      // 颜色只认调用方显式给的，否则系统灰。
      // 外框与 MD3 同为 size × size，切设计系统不跳布局、不被父级撑宽。
      return Semantics(
        label: widget.semanticsLabel,
        child: SizedBox.square(
          dimension: widget.size,
          child: Center(
            child: fushiAppleActivityIndicator(
              context,
              size: widget.size,
              color: widget.color,
            ),
          ),
        ),
      );
    }
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color color =
        widget.color ?? (widget.contained ? cs.onPrimaryContainer : cs.primary);
    Widget body = RepaintBoundary(
      child: CustomPaint(
        painter: _MorphPainter(
          progress: ticker,
          animate: fushiMotionEnabled(context),
          color: color,
          containerColor: widget.contained
              ? (widget.containerColor ?? cs.primaryContainer)
              : null,
        ),
      ),
    );
    body = SizedBox.square(dimension: widget.size, child: body);
    return Semantics(label: widget.semanticsLabel, child: body);
  }
}

class _MorphPainter extends CustomPainter {
  _MorphPainter({
    required this.progress,
    required this.animate,
    required this.color,
    required this.containerColor,
  }) : super(repaint: progress);

  final Animation<double>? progress;
  final bool animate;
  final Color color;
  final Color? containerColor;

  @override
  void paint(Canvas canvas, Size size) {
    final double side = math.min(size.width, size.height);
    if (side <= 0) return;
    final Offset c = size.center(Offset.zero);
    final Color? container = containerColor;
    if (container != null) {
      canvas.drawCircle(c, side / 2, Paint()..color = container);
    }
    // 形状占 38/48；contained 时再收一点，给圆底留边。
    final double radius = side / 2 * (container != null ? 0.66 : 0.79);
    final int n = _kLoadingShapes.length;
    final double t = animate ? (progress?.value ?? 0) : 0;
    final double steps = t * n;
    final int index = steps.floor() % n;
    final double local = steps - steps.floor();
    // 每段前 70% 时间变形、后 30% 停留，变形用弹簧感曲线（可略越过目标，
    // 官方 Morph 允许略出 [0, 1] 的回弹值）。
    final double morph = animate
        ? _kMorphCurve.transform((local / 0.7).clamp(0.0, 1.0))
        : 0;
    final ShapeBorder shape = animate
        ? ShapeBorder.lerp(
            _kLoadingShapes[index],
            _kLoadingShapes[(index + 1) % n],
            morph,
          )!
        : _kLoadingShapes.first;
    // 整体匀速慢转一圈 + 每次变形额外转 4π/n（≈ 规范的 90°，同样带弹簧感）；
    // 一轮合计 3 整圈，ticker 回绕时角度连续。
    final double rotation = animate
        ? 2 * math.pi * t + (index + morph) * (4 * math.pi / n)
        : 0;
    final Path path = shape.getOuterPath(
      Rect.fromCircle(center: Offset.zero, radius: radius),
    );
    canvas
      ..save()
      ..translate(c.dx, c.dy)
      ..rotate(rotation)
      ..drawPath(
        path,
        Paint()
          ..color = color
          ..isAntiAlias = true,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_MorphPainter oldDelegate) =>
      oldDelegate.animate != animate ||
      oldDelegate.color != color ||
      oldDelegate.containerColor != containerColor ||
      oldDelegate.progress != progress;
}

/// 静止的读数条（匹配置信度、评分这类「值」而不是「进度」）：不跑动画、不每帧
/// 重绘。M3E 是停了波的 [FushiWavyLinearProgress]（主题进度色 / 轨道色）；Apple 与
/// 墨水屏本来就是实线，走共享指示器 [FushiLinearProgressIndicator]。
class FushiStillMeter extends StatelessWidget {
  const FushiStillMeter({super.key, required this.value});

  final double value;

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context) || isEinkTheme(context)) {
      return FushiLinearProgressIndicator(value: value);
    }
    final ThemeData theme = Theme.of(context);
    return FushiWavyLinearProgress(
      value: value,
      color: theme.progressIndicatorTheme.color ?? theme.colorScheme.primary,
      trackColor:
          theme.progressIndicatorTheme.linearTrackColor ??
          theme.colorScheme.secondaryContainer,
      waving: false,
    );
  }
}
