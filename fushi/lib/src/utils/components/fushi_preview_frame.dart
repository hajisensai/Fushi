/// 外观预览的选框（mochi 的主题卡，Apache-2.0；取值见组件重设计 2026-12-30）。
///
/// 没选的是细描边、略小；选中的描边加粗换成主题色，弹到原大。只画描边与缩放，里面放什么、
/// 点按与读屏由调用方管。属于 Fushi 外观：Apple 与墨水屏各用自己的选中样式，不套这个框。
library;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive.dart';

class FushiPreviewFrame extends StatefulWidget {
  const FushiPreviewFrame({
    required this.selected,
    required this.child,
    super.key,
  });

  final bool selected;
  final Widget child;

  static const double radius = 22;
  static const double inset = 6;

  @override
  State<FushiPreviewFrame> createState() => _FushiPreviewFrameState();
}

class _FushiPreviewFrameState extends State<FushiPreviewFrame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pick = AnimationController.unbounded(
    vsync: this,
    value: widget.selected ? 1 : 0,
  );

  @override
  void didUpdateWidget(FushiPreviewFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected == widget.selected) return;
    final double to = widget.selected ? 1 : 0;
    if (fushiMotionEnabled(context)) {
      _pick.animateWith(
        SpringSimulation(
          fushiExpressiveFastSpatial,
          _pick.value,
          to,
          _pick.velocity,
        ),
      );
    } else {
      _pick.value = to;
    }
  }

  @override
  void dispose() {
    _pick.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _pick,
      child: ClipRRect(
        borderRadius: const BorderRadius.all(
          Radius.circular(FushiPreviewFrame.radius - FushiPreviewFrame.inset),
        ),
        child: widget.child,
      ),
      builder: (BuildContext context, Widget? child) {
        final double settled = _pick.value.clamp(0.0, 1.0);
        return Transform.scale(
          scale: 0.95 + 0.05 * _pick.value,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.all(
                Radius.circular(FushiPreviewFrame.radius),
              ),
              border: Border.all(
                width: 1.5 + settled,
                color: Color.lerp(cs.outlineVariant, cs.primary, settled)!,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(FushiPreviewFrame.inset),
              child: child,
            ),
          ),
        );
      },
    );
  }
}
