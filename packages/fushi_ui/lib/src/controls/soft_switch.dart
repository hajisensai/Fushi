import 'dart:ui' show lerpDouble;

import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/foundation/fushi_palette.dart';
import 'package:fushi_ui/src/motion/fushi_spring.dart';
import 'package:fushi_ui/src/soft/soft_body.dart';
import 'package:fushi_ui/src/soft/soft_control.dart';
import 'package:fushi_ui/src/soft/soft_surface.dart';

/// 开关：强调色从珠子里漫出来填满轨道。点一下、拖着拨、回车都行。
class FushiSoftSwitch extends StatefulWidget {
  const FushiSoftSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    required this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String semanticLabel;

  @override
  State<FushiSoftSwitch> createState() => _FushiSoftSwitchState();
}

class _FushiSoftSwitchState extends State<FushiSoftSwitch>
    with SingleTickerProviderStateMixin, SoftControlState<FushiSoftSwitch> {
  static const Size _size = Size(60, 48);
  static const double _travel = 22;

  late final SpringValue _at = driver.create(
    widget.value ? 1 : 0,
    FushiSprings.morph,
    tolerance: 0.002,
  );
  double _dragFrom = 0;

  @override
  void didUpdateWidget(FushiSoftSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value ||
        (oldWidget.onChanged != null && widget.onChanged == null)) {
      _settle();
    }
  }

  void _settle() => _at.animateTo(widget.value ? 1 : 0);

  void _toggle() => widget.onChanged?.call(!widget.value);

  List<SoftBody> _bodies(Size size, FushiPalette p) {
    final double t = _at.value;
    final double k = t.clamp(0.0, 1.0);
    final Rect track = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: 54,
      height: 32,
    );
    final double x = lerpDouble(track.left + 16, track.right - 16, t)!;
    // 走得越快拉得越长。
    final double stretch = (_at.velocity.abs() * 0.7).clamp(0.0, 7.0);
    final double r = 11 + (touch.pressed ? 1.5 : 0);
    final Rect knob = Rect.fromCenter(
      center: Offset(x, track.center.dy),
      width: (r + stretch) * 2,
      height: (r - stretch * 0.25) * 2,
    );
    return <SoftBody>[
      SoftBody(
        goo: 10,
        blobs: <SoftBlob>[
          SoftBlob.rect(track, color: p.mist),
          SoftBlob.rect(knob.inflate(5), color: p.mist),
        ],
        cores: <SoftCore>[
          SoftCore(
            rect: Rect.fromLTRB(
              track.left + 3,
              track.top + 3,
              lerpDouble(track.left + 3, track.right - 3, k)!,
              track.bottom - 3,
            ),
            color: p.accent,
            opacity: (k * 3).clamp(0.0, 1.0),
          ),
          SoftCore(
            rect: knob,
            color: p.brightness == Brightness.dark ? p.selected : p.body,
          ),
        ],
        dentAt: touch.at,
        dentDepth: touch.depth.value * 0.5,
        lift: 3,
        opacity: widget.onChanged == null ? 0.45 : 1,
        focus: focusRing.value,
        focusRect: track,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final bool enabled = widget.onChanged != null;
    return Semantics(
      toggled: widget.value,
      enabled: enabled,
      label: widget.semanticLabel,
      onTap: enabled ? _toggle : null,
      child: interactive(
        enabled: enabled,
        onActivate: _toggle,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: enabled ? _toggle : null,
          onHorizontalDragStart: enabled
              ? (_) => _dragFrom = widget.value ? 1 : 0
              : null,
          onHorizontalDragUpdate: enabled
              ? (DragUpdateDetails d) {
                  _dragFrom += d.primaryDelta! / _travel;
                  _at.animateTo(_dragFrom.clamp(-0.12, 1.12));
                }
              : null,
          onHorizontalDragEnd: enabled
              ? (DragEndDetails d) {
                  final bool on = _dragFrom + d.primaryVelocity! / 900 > 0.5;
                  _at.animateTo(on ? 1 : 0);
                  if (on != widget.value) {
                    widget.onChanged!(on);
                    settleAfterHost(_settle);
                  }
                }
              : null,
          child: SoftSurface(
            driver: driver,
            bodies: _bodies,
            child: SizedBox.fromSize(size: _size),
          ),
        ),
      ),
    );
  }
}
