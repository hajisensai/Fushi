import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/foundation/fushi_palette.dart';
import 'package:fushi_ui/src/foundation/fushi_ui_theme.dart';
import 'package:fushi_ui/src/soft/soft_body.dart';
import 'package:fushi_ui/src/soft/soft_control.dart';
import 'package:fushi_ui/src/soft/soft_surface.dart';

/// 按钮的轻重。一屏最多一个 [accent]。
enum FushiSoftTone {
  body,
  accent,
  selected;

  Color background(FushiPalette p) => switch (this) {
    body => p.body,
    accent => p.accent,
    selected => p.selected,
  };

  Color foreground(FushiPalette p) => switch (this) {
    body => p.ink,
    accent => p.onAccent,
    selected => p.onSelected,
  };
}

/// 软体按钮：靠近时鼓起来，按哪凹哪，扯着走会拉长，松手弹回去。
class FushiSoftButton extends StatefulWidget {
  const FushiSoftButton({
    super.key,
    required this.onPressed,
    this.label,
    this.icon,
    this.tone = FushiSoftTone.body,
    this.tooltip,
    this.focusNode,
    this.autofocus = false,
  }) : assert(label != null || icon != null),
       assert(
         label != null || tooltip != null,
         'icon-only buttons need a tooltip for screen readers',
       );

  /// 为空就是停用。
  final VoidCallback? onPressed;
  final String? label;
  final IconData? icon;
  final FushiSoftTone tone;

  /// 只有图标时给读屏念的名字。
  final String? tooltip;
  final FocusNode? focusNode;
  final bool autofocus;

  static const double height = 48;

  @override
  State<FushiSoftButton> createState() => _FushiSoftButtonState();
}

class _FushiSoftButtonState extends State<FushiSoftButton>
    with SingleTickerProviderStateMixin, SoftControlState<FushiSoftButton> {
  List<SoftBody> _bodies(Size size, FushiPalette p) {
    final Offset pull = touch.pull;
    final Rect rest = Offset.zero & size;
    return <SoftBody>[
      SoftBody(
        blobs: <SoftBlob>[
          SoftBlob(
            center: rest.center + pull * 0.5,
            halfWidth:
                size.width / 2 + pull.dx.abs() * 0.5 - pull.dy.abs() * 0.12,
            halfHeight:
                size.height / 2 + pull.dy.abs() * 0.5 - pull.dx.abs() * 0.12,
            color: widget.tone.background(p),
          ),
        ],
        dentAt: touch.at,
        dentDepth: touch.depth.value,
        opacity: widget.onPressed == null ? 0.45 : 1,
        focus: focusRing.value,
        focusRect: rest,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final bool enabled = widget.onPressed != null;
    final Color color = widget.tone
        .foreground(FushiUiTheme.paletteOf(context))
        .withValues(alpha: enabled ? 1 : 0.5);
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label ?? widget.tooltip,
      excludeSemantics: true,
      onTap: widget.onPressed,
      child: interactive(
        enabled: enabled,
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        onActivate: widget.onPressed,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: SoftSurface(
            driver: driver,
            bodies: _bodies,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: FushiSoftButton.height,
                minHeight: FushiSoftButton.height,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: widget.label == null ? 12 : 22,
                ),
                child: ListenableBuilder(
                  listenable: driver,
                  builder: (BuildContext context, Widget? child) =>
                      Transform.translate(
                        offset:
                            touch.pull * 0.6 +
                            Offset(0, touch.depth.value.clamp(-2, 6) * 0.2),
                        child: child,
                      ),
                  child: SoftLabel(
                    icon: widget.icon,
                    label: widget.label,
                    color: color,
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

/// 软体控件里的图标加文字：沿用宿主的字体，只定字号、字重与颜色。
class SoftLabel extends StatelessWidget {
  const SoftLabel({
    super.key,
    this.icon,
    this.label,
    required this.color,
    this.iconSize = 22,
    this.fontSize = 15,
    this.axis = Axis.horizontal,
  });

  final IconData? icon;
  final String? label;
  final Color color;
  final double iconSize;
  final double fontSize;
  final Axis axis;

  @override
  Widget build(BuildContext context) => Flex(
    direction: axis,
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    spacing: axis == Axis.horizontal ? 8 : 3,
    children: <Widget>[
      if (icon != null) Icon(icon, size: iconSize, color: color),
      if (label != null)
        Flexible(
          child: Text(
            label!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DefaultTextStyle.of(context).style.copyWith(
              color: color,
              fontSize: fontSize,
              height: 1.2,
              fontWeight: FontWeight.w700,
              decoration: TextDecoration.none,
            ),
          ),
        ),
    ],
  );
}
