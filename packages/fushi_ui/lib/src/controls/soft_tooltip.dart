import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/controls/soft_button.dart';
import 'package:fushi_ui/src/foundation/fushi_palette.dart';
import 'package:fushi_ui/src/foundation/fushi_ui_theme.dart';

/// 纯图标控件的名字：鼠标停住或长按时从图标旁边冒出来。
/// 行为（延时、读屏、触发）用 Flutter 的 [RawTooltip]，只换外形。
class FushiSoftTooltip extends StatelessWidget {
  const FushiSoftTooltip({
    super.key,
    required this.message,
    required this.child,
    this.side = AxisDirection.up,
  });

  final String message;
  final Widget child;

  /// 往哪边冒：底栏往上，侧栏往右。
  final AxisDirection side;

  @override
  Widget build(BuildContext context) {
    final FushiPalette p = FushiUiTheme.paletteOf(context);
    final bool still = FushiUiTheme.stillOf(context);
    return RawTooltip(
      // 控件自己的 Semantics 已经念了名字，这里不重复。
      semanticsTooltip: null,
      hoverDelay: const Duration(milliseconds: 450),
      touchDelay: const Duration(milliseconds: 900),
      ignorePointer: true,
      positionDelegate: (TooltipPositionContext c) => switch (side) {
        AxisDirection.up => Offset(
          c.target.dx - c.tooltipSize.width / 2,
          c.target.dy - c.targetSize.height / 2 - c.tooltipSize.height - 6,
        ),
        AxisDirection.down => Offset(
          c.target.dx - c.tooltipSize.width / 2,
          c.target.dy + c.targetSize.height / 2 + 6,
        ),
        AxisDirection.right => Offset(
          c.target.dx + c.targetSize.width / 2 + 6,
          c.target.dy - c.tooltipSize.height / 2,
        ),
        AxisDirection.left => Offset(
          c.target.dx - c.targetSize.width / 2 - c.tooltipSize.width - 6,
          c.target.dy - c.tooltipSize.height / 2,
        ),
      },
      tooltipBuilder: (BuildContext context, Animation<double> show) {
        final Widget bubble = DecoratedBox(
          decoration: ShapeDecoration(
            color: p.selected,
            shape: const StadiumBorder(),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: SoftLabel(label: message, fontSize: 13, color: p.onSelected),
          ),
        );
        return FadeTransition(
          opacity: show,
          child: still
              ? bubble
              : ScaleTransition(
                  scale: show.drive(
                    Tween<double>(
                      begin: 0.6,
                      end: 1,
                    ).chain(CurveTween(curve: Curves.easeOutBack)),
                  ),
                  alignment: switch (side) {
                    AxisDirection.up => Alignment.bottomCenter,
                    AxisDirection.down => Alignment.topCenter,
                    AxisDirection.right => Alignment.centerLeft,
                    AxisDirection.left => Alignment.centerRight,
                  },
                  child: bubble,
                ),
        );
      },
      child: child,
    );
  }
}
