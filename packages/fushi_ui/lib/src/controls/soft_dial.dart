import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/controls/soft_button.dart';
import 'package:fushi_ui/src/foundation/fushi_palette.dart';
import 'package:fushi_ui/src/foundation/fushi_ui_theme.dart';
import 'package:fushi_ui/src/motion/fushi_spring.dart';
import 'package:fushi_ui/src/soft/soft_body.dart';
import 'package:fushi_ui/src/soft/soft_control.dart';
import 'package:fushi_ui/src/soft/soft_surface.dart';
import 'package:fushi_ui/src/soft/soft_touch.dart';

/// 拨钮：代替加减号。往哪边拨就往哪边数，拨得越远数得越快；
/// 点两端各走一格，方向键也是。
class FushiSoftDial extends StatefulWidget {
  const FushiSoftDial({
    super.key,
    required this.value,
    required this.onChanged,
    required this.semanticLabel,
    required this.min,
    required this.max,
    this.step = 1,
    this.format,
    this.width = 196,
  }) : assert(max >= min),
       assert(step > 0);

  final int value;
  final int min;
  final int max;
  final int step;
  final ValueChanged<int>? onChanged;
  final String Function(int value)? format;
  final String semanticLabel;
  final double width;

  @override
  State<FushiSoftDial> createState() => _FushiSoftDialState();
}

class _FushiSoftDialState extends State<FushiSoftDial>
    with SingleTickerProviderStateMixin, SoftControlState<FushiSoftDial> {
  late final SpringValue _shift = driver.create(0, FushiSprings.release);

  /// 手指离开中心多远（带符号）；不为空就是正拨着。
  double? _reach;
  double _carry = 0;

  @override
  void initState() {
    super.initState();
    driver.addListener(_count);
  }

  @override
  void didUpdateWidget(FushiSoftDial oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 拨到一半被停用，手势不会再通知结束。
    if (widget.onChanged == null && _reach != null) _end();
  }

  void _add(int steps) {
    final int next = (widget.value + steps * widget.step).clamp(
      widget.min,
      widget.max,
    );
    if (next != widget.value) widget.onChanged?.call(next);
  }

  void _count() {
    final double? reach = _reach;
    if (reach == null || reach.abs() < 6) return;
    // 每秒几格：刚拨开约 3 格，拨到底约 60 格。
    final double far = (reach.abs() / 90).clamp(0.0, 1.0);
    final double rate = 3 + 57 * far * far;
    _carry += reach.sign * rate * driver.frameTime;
    final int whole = _carry.truncate();
    if (whole == 0) return;
    _carry -= whole;
    _add(whole);
  }

  void _pullTo(double dx) {
    _reach = dx;
    _shift
      ..spring = FushiSprings.follow
      ..animateTo(rubberBand(dx, 46));
  }

  void _start() {
    _carry = 0;
    _reach = 0;
    driver.held = true;
  }

  void _end() {
    _reach = null;
    driver.held = false;
    _shift
      ..spring = FushiSprings.release
      ..animateTo(0);
  }

  void _nudge(int direction) {
    _shift
      ..spring = FushiSprings.release
      ..kick(direction * 420);
    _add(direction);
  }

  List<SoftBody> _bodies(Size size, FushiPalette p) {
    final double s = _shift.value;
    final Rect rest = (Offset.zero & size).deflate(1);
    final Rect knob = Rect.fromCenter(
      center: rest.center + Offset(s, 0),
      width: 72 + s.abs() * 0.18,
      height: size.height - 10 - s.abs() * 0.05,
    );
    return <SoftBody>[
      SoftBody(
        goo: 16,
        blobs: <SoftBlob>[
          SoftBlob.rect(
            Rect.fromLTRB(
              rest.left + math.min(0, s) * 0.3,
              rest.top,
              rest.right + math.max(0, s) * 0.3,
              rest.bottom,
            ),
            color: p.body,
          ),
          SoftBlob.rect(knob.inflate(8), color: p.body),
        ],
        cores: <SoftCore>[SoftCore(rect: knob, color: p.mist)],
        dentAt: touch.at,
        dentDepth: touch.depth.value * 0.5,
        opacity: widget.onChanged == null ? 0.45 : 1,
        focus: focusRing.value,
        focusRect: rest,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final bool enabled = widget.onChanged != null;
    final FushiPalette p = FushiUiTheme.paletteOf(context);
    String read(int v) =>
        widget.format?.call(v.clamp(widget.min, widget.max)) ??
        '${v.clamp(widget.min, widget.max)}';
    return Semantics(
      slider: true,
      enabled: enabled,
      label: widget.semanticLabel,
      value: read(widget.value),
      increasedValue: read(widget.value + widget.step),
      decreasedValue: read(widget.value - widget.step),
      onIncrease: enabled ? () => _nudge(1) : null,
      onDecrease: enabled ? () => _nudge(-1) : null,
      excludeSemantics: true,
      child: interactive(
        enabled: enabled,
        onStep: _nudge,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: enabled
              ? (TapUpDetails d) {
                  final double dx = d.localPosition.dx - widget.width / 2;
                  if (dx.abs() > 36) _nudge(dx > 0 ? 1 : -1);
                }
              : null,
          onHorizontalDragStart: enabled ? (_) => _start() : null,
          onHorizontalDragUpdate: enabled
              ? (DragUpdateDetails d) =>
                    _pullTo((_reach ?? 0) + d.primaryDelta!)
              : null,
          onHorizontalDragEnd: enabled ? (_) => _end() : null,
          onHorizontalDragCancel: enabled ? _end : null,
          child: SoftSurface(
            driver: driver,
            bodies: _bodies,
            child: SizedBox(
              width: widget.width,
              height: 52,
              child: Row(
                // 减在左、加在右，和拨的方向一致，不随语言方向翻转。
                textDirection: TextDirection.ltr,
                children: <Widget>[
                  _sign(p, plus: false),
                  Expanded(
                    child: ListenableBuilder(
                      listenable: driver,
                      builder: (BuildContext context, Widget? child) =>
                          Transform.translate(
                            offset: Offset(_shift.value, 0),
                            child: child,
                          ),
                      child: SoftLabel(label: read(widget.value), color: p.ink),
                    ),
                  ),
                  _sign(p, plus: true),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 加减号直接画，不依赖宿主字体有没有这个字形。
  Widget _sign(FushiPalette p, {required bool plus}) => SizedBox(
    width: 48,
    child: Center(
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          _bar(p, const Size(13, 2.2)),
          if (plus) _bar(p, const Size(2.2, 13)),
        ],
      ),
    ),
  );

  Widget _bar(FushiPalette p, Size size) => SizedBox.fromSize(
    size: size,
    child: DecoratedBox(
      decoration: ShapeDecoration(
        color: p.inkMuted,
        shape: const StadiumBorder(),
      ),
    ),
  );
}
