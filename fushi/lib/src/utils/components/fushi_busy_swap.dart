// 按钮的「进行中」：宽高不变，内容糊着换成转圈，做完换回来。
//
// 等待时长、切换与 8 线转圈取自 mochi-compose（Apache-2.0，
// https://github.com/feice11/mochi-compose）的 MochiLoadingButton / MochiActivityIndicator。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_blur_swap.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiCircularProgressIndicator;
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';

/// 把 [busy] 换成「转圈该不该露面」：等 [showDelay] 才出现（一闪而过的不打扰人），
/// 出现后至少停 [minShown]。转圈没收起时按钮也不能点，看到的和能做的一致。
class FushiBusyGate extends StatefulWidget {
  const FushiBusyGate({required this.busy, required this.builder, super.key});

  final bool busy;

  /// [shown] = 画转圈；[blocked] = 这会儿不收点击。
  final Widget Function(
    BuildContext context, {
    required bool shown,
    required bool blocked,
  })
  builder;

  static const Duration showDelay = Duration(milliseconds: 150);
  static const Duration minShown = Duration(milliseconds: 500);

  @override
  State<FushiBusyGate> createState() => _FushiBusyGateState();
}

class _FushiBusyGateState extends State<FushiBusyGate>
    with StateResourceScope<FushiBusyGate> {
  late bool _shown = widget.busy;
  bool _holding = false;

  /// 等着露面 / 露面后还要停多久，同一时刻只有一个。
  static const Object _timer = 'busy-gate';

  @override
  void didUpdateWidget(FushiBusyGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.busy == widget.busy || _holding) return;
    releaseSlot(_timer);
    if (!widget.busy) {
      _shown = false;
    } else if (!_shown) {
      ownTimer(Timer(FushiBusyGate.showDelay, _show), slot: _timer);
    }
  }

  void _show() {
    if (!mounted) return;
    setState(() => _shown = true);
    _holding = true;
    ownTimer(
      Timer(FushiBusyGate.minShown, () {
        _holding = false;
        if (mounted && !widget.busy) setState(() => _shown = false);
      }),
      slot: _timer,
    );
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, shown: _shown, blocked: _shown || widget.busy);
}

/// [child] 与转圈原地互换，占位始终是 [child] 的大小。
class FushiBusySwap extends StatelessWidget {
  const FushiBusySwap({required this.busy, required this.child, super.key});

  final bool busy;
  final Widget child;

  static const Duration _enter = Duration(milliseconds: 480);
  static const Duration _exit = Duration(milliseconds: 280);

  @override
  Widget build(BuildContext context) {
    final double fontSize = DefaultTextStyle.of(context).style.fontSize ?? 14;
    final double size =
        (MediaQuery.textScalerOf(context).scale(fontSize) * 1.125)
            .roundToDouble();
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: busy ? 1 : 0),
      duration: fushiMotionDuration(context, busy ? _enter : _exit),
      child: child,
      builder: (BuildContext context, double v, Widget? child) =>
          ConstrainedBox(
            constraints: BoxConstraints(minWidth: size, minHeight: size),
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                FushiBlurSwap(progress: 1 - v, scale: 0.86, child: child!),
                if (v > 0)
                  FushiBlurSwap(
                    progress: v,
                    scale: 0.86,
                    child: FushiActivitySpinner(size: size),
                  ),
              ],
            ),
          ),
    );
  }
}

/// 8 根短线转圈，颜色随所在的按钮。Apple 与墨水屏走各自的系统转圈。
class FushiActivitySpinner extends StatefulWidget {
  const FushiActivitySpinner({required this.size, super.key, this.color});

  final double size;
  final Color? color;

  @override
  State<FushiActivitySpinner> createState() => _FushiActivitySpinnerState();
}

class _FushiActivitySpinnerState extends State<FushiActivitySpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _turn = AnimationController(
    vsync: this,
    duration: _period,
  );

  /// 一圈一秒。
  static const Duration _period = Duration(seconds: 1);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_solid(context) && fushiMotionEnabled(context)) {
      if (!_turn.isAnimating) _turn.repeat();
    } else {
      _turn.stop();
    }
  }

  bool _solid(BuildContext context) =>
      !isGlassDesign(context) && !isEinkTheme(context);

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Color color =
        widget.color ??
        IconTheme.of(context).color ??
        Theme.of(context).colorScheme.onSurface;
    if (!_solid(context)) {
      return SizedBox.square(
        dimension: widget.size,
        child: FushiCircularProgressIndicator(strokeWidth: 2, color: color),
      );
    }
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.square(widget.size),
        painter: _SpokesPainter(turn: _turn, color: color),
      ),
    );
  }
}

class _SpokesPainter extends CustomPainter {
  _SpokesPainter({required this.turn, required this.color})
    : super(repaint: turn);

  final Animation<double> turn;
  final Color color;

  static const int _count = 8;
  static const double _rest = 0.3;

  /// 一根短线在一圈里的亮度：先快速亮起，再慢慢暗回。
  static double _alpha(double t) => t < 0.1
      ? _rest + (1 - _rest) * (t / 0.1)
      : t < 0.5
      ? 1 - (1 - _rest) * ((t - 0.1) / 0.4)
      : _rest;

  @override
  void paint(Canvas canvas, Size size) {
    final double r = size.shortestSide / 2;
    final double width = r * 0.25;
    final double length = r * 0.6;
    final Paint paint = Paint();
    canvas.translate(size.width / 2, size.height / 2);
    final RRect spoke = RRect.fromRectAndRadius(
      Rect.fromLTWH(-width / 2, -r, width, length),
      Radius.circular(width / 2),
    );
    for (int i = 0; i < _count; i++) {
      final double alpha = _alpha((turn.value - i / _count + 1) % 1);
      paint.color = color.withValues(alpha: color.a * alpha);
      canvas.save();
      canvas.rotate(i * 2 * math.pi / _count);
      canvas.drawRRect(spoke, paint);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_SpokesPainter old) =>
      old.color != color || old.turn != turn;
}
