import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/controls/soft_button.dart';
import 'package:fushi_ui/src/foundation/fushi_palette.dart';
import 'package:fushi_ui/src/foundation/fushi_ui_theme.dart';
import 'package:fushi_ui/src/motion/fushi_spring.dart';
import 'package:fushi_ui/src/soft/soft_body.dart';
import 'package:fushi_ui/src/soft/soft_control.dart';
import 'package:fushi_ui/src/soft/soft_surface.dart';

@immutable
class FushiSoftAction {
  const FushiSoftAction({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;

  /// 读屏念的名字，界面上不显示。
  final String label;
  final VoidCallback? onPressed;
}

/// 一排图标按钮：平时靠在一起将连未连，按住一颗它就鼓起来，和邻居融成一片。
class FushiSoftButtonGroup extends StatefulWidget {
  const FushiSoftButtonGroup({super.key, required this.actions})
    : assert(actions.length <= SoftBody.maxBlobs);

  final List<FushiSoftAction> actions;

  static const double cellWidth = 56;

  @override
  State<FushiSoftButtonGroup> createState() => _FushiSoftButtonGroupState();
}

class _FushiSoftButtonGroupState extends State<FushiSoftButtonGroup>
    with
        SingleTickerProviderStateMixin,
        SoftControlState<FushiSoftButtonGroup> {
  late List<SpringValue> _grow = _makeGrow();
  int _focused = -1;

  List<SpringValue> _makeGrow() => <SpringValue>[
    for (int i = 0; i < widget.actions.length; i++)
      driver.create(0, FushiSprings.release),
  ];

  @override
  void didUpdateWidget(FushiSoftButtonGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.actions.length != widget.actions.length) {
      _grow.forEach(driver.remove);
      _grow = _makeGrow();
      _focused = -1;
      focusRing.jumpTo(0);
    }
  }

  void _squeeze(int? pressed) {
    for (int i = 0; i < _grow.length; i++) {
      final int d = pressed == null ? 9 : (i - pressed).abs();
      _grow[i].animateTo(
        d == 0
            ? 5
            : d == 1
            ? -2.5
            : 0,
      );
    }
  }

  Rect _cell(int i) => Rect.fromLTWH(
    (isRtl ? widget.actions.length - 1 - i : i) *
        FushiSoftButtonGroup.cellWidth,
    0,
    FushiSoftButtonGroup.cellWidth,
    FushiSoftButton.height,
  );

  List<SoftBody> _bodies(Size size, FushiPalette p) => <SoftBody>[
    SoftBody(
      goo: 18,
      blobs: <SoftBlob>[
        for (int i = 0; i < widget.actions.length; i++)
          SoftBlob(
            center: _cell(i).center,
            halfWidth: 27 + _grow[i].value,
            halfHeight: 23 + _grow[i].value * 0.5,
            color: p.body,
          ),
      ],
      dentAt: touch.at,
      dentDepth: touch.depth.value,
      focus: focusRing.value,
      focusRect: _focused < 0 ? null : _cell(_focused).deflate(2),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final FushiPalette p = FushiUiTheme.paletteOf(context);
    return MouseRegion(
      onHover: (e) => touch.hover(e.localPosition),
      onExit: (_) => touch.hover(null),
      child: SoftSurface(
        driver: driver,
        bodies: _bodies,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (int i = 0; i < widget.actions.length; i++) _button(i, p),
          ],
        ),
      ),
    );
  }

  Widget _button(int i, FushiPalette p) {
    final FushiSoftAction action = widget.actions[i];
    final bool enabled = action.onPressed != null;
    final Offset origin = _cell(i).topLeft;
    return Semantics(
      button: true,
      enabled: enabled,
      label: action.label,
      excludeSemantics: true,
      onTap: action.onPressed,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowFocusHighlight: (bool on) {
          if (on) _focused = i;
          if (on || _focused == i) focusRing.animateTo(on ? 1 : 0);
          driver.wake();
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              touch.pulse(_cell(i).center);
              _grow[i].kick(90);
              action.onPressed?.call();
              return null;
            },
          ),
        },
        child: Listener(
          onPointerDown: enabled
              ? (PointerDownEvent e) {
                  touch.press(origin + e.localPosition);
                  _squeeze(i);
                }
              : null,
          onPointerUp: (_) => _letGo(),
          onPointerCancel: (_) => _letGo(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: action.onPressed,
            child: SizedBox(
              width: FushiSoftButtonGroup.cellWidth,
              height: FushiSoftButton.height,
              child: Icon(
                action.icon,
                size: 24,
                color: p.ink.withValues(alpha: enabled ? 1 : 0.4),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _letGo() {
    touch.release();
    _squeeze(null);
  }
}
