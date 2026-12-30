// 「已删除 · 撤销」：整条都能点的反色胶囊，圆环走完就收起，按住时暂停。
//
// 尺寸与时长取自 mochi-compose（Apache-2.0，https://github.com/feice11/mochi-compose）的
// MochiUndoToastDefaults。
library;

import 'dart:math' as math;

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_apple_toast_hud.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

/// 带撤销的提示条，交给 `ScaffoldMessenger.showSnackBar`：排队、滑走、`closed` 的原因
/// 都和普通提示条一样，只是倒计时由圆环自己走（[SnackBar] 的计时停不下来）。
///
/// - Fushi：反色胶囊，左边圆环是剩余时间；
/// - Apple：库的 `GlassToast`，撤销是里面的按钮；
/// - 墨水屏：细边胶囊，不画圆环（连续重绘 = 残影），时间照走。
///
/// 读屏 / 开关控制打开时不自动收起。
class FushiUndoSnackBar extends SnackBar {
  FushiUndoSnackBar({
    required String message,
    required String undoLabel,
    required VoidCallback onUndo,
    super.key,
    Key? undoKey,
    Duration visible = defaultVisible,
  }) : super(
         content: _UndoNotice(
           message: message,
           label: undoLabel,
           onUndo: onUndo,
           buttonKey: undoKey,
           visible: visible,
         ),
         // 到时由圆环收起，框架自己的计时不参与。
         persist: true,
         backgroundColor: Colors.transparent,
         elevation: 0,
         padding: EdgeInsets.zero,
         behavior: SnackBarBehavior.floating,
         hitTestBehavior: HitTestBehavior.deferToChild,
         clipBehavior: Clip.none,
       );

  static const Duration defaultVisible = Duration(seconds: 5);
}

class _UndoNotice extends StatefulWidget {
  const _UndoNotice({
    required this.message,
    required this.label,
    required this.onUndo,
    required this.buttonKey,
    required this.visible,
  });

  final String message;
  final String label;
  final VoidCallback onUndo;
  final Key? buttonKey;
  final Duration visible;

  @override
  State<_UndoNotice> createState() => _UndoNoticeState();
}

class _UndoNoticeState extends State<_UndoNotice>
    with SingleTickerProviderStateMixin {
  // 剩余时间，不是装饰动效：「减弱动态效果」下照样按原时长走。
  late final AnimationController _left = AnimationController(
    vsync: this,
    duration: widget.visible,
    animationBehavior: AnimationBehavior.preserve,
    value: 1,
  )..addStatusListener(_onStatus);
  bool _held = false;
  bool _done = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run();
  }

  void _run() {
    if (_done) return;
    if (_held || MediaQuery.accessibleNavigationOf(context)) {
      _left.stop();
    } else {
      _left.reverse();
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) {
      _close(SnackBarClosedReason.timeout);
    }
  }

  void _close(SnackBarClosedReason reason) {
    if (_done || !mounted) return;
    _done = true;
    _left.stop();
    ScaffoldMessenger.of(context).hideCurrentSnackBar(reason: reason);
  }

  void _undo() {
    if (_done) return;
    widget.onUndo();
    _close(SnackBarClosedReason.action);
  }

  void _hold(bool held) {
    if (_held == held || !mounted) return;
    setState(() => _held = held);
    _run();
  }

  @override
  void dispose() {
    _left.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _hold(true),
    onPointerUp: (_) => _hold(false),
    onPointerCancel: (_) => _hold(false),
    child: Center(
      heightFactor: 1,
      child: isGlassDesign(context)
          ? FushiAppleNotice(
              message: widget.message,
              type: GlassToastType.info,
              action: GlassToastAction(label: widget.label, onPressed: _undo),
            )
          : _pill(context),
    ),
  );

  Widget _pill(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final Color ink = scheme.onInverseSurface;
    final TextStyle text = FushiDesignTokens.of(
      context,
    ).type.controlLabel.copyWith(color: ink, fontWeight: FontWeight.w500);
    return AnimatedScale(
      scale: _held && fushiMotionEnabled(context) ? 1.04 : 1,
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      child: Semantics(
        button: true,
        child: Material(
          color: scheme.inverseSurface,
          elevation: eink ? 0 : 3,
          shape: StadiumBorder(
            side: eink ? BorderSide(color: ink) : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: widget.buttonKey,
            onTap: _undo,
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                eink ? 20 : 10,
                10,
                20,
                10,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (!eink) ...<Widget>[
                    RepaintBoundary(
                      child: CustomPaint(
                        size: const Size.square(28),
                        painter: _RingPainter(left: _left, color: ink),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Flexible(child: Text(widget.message, style: text)),
                  const SizedBox(width: 16),
                  Text(
                    widget.label,
                    style: text.copyWith(
                      color: eink ? ink : scheme.inversePrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.left, required this.color})
    : super(repaint: left);

  final Animation<double> left;
  final Color color;

  static const double _stroke = 3;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect ring = (Offset.zero & size).deflate(_stroke / 2);
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round
      ..color = color.withValues(alpha: color.a * 0.3);
    canvas.drawOval(ring, paint);
    if (left.value <= 0) return;
    paint.color = color;
    canvas.drawArc(ring, -math.pi / 2, 2 * math.pi * left.value, false, paint);
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.color != color || old.left != left;
}
