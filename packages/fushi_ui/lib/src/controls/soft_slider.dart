import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/controls/soft_button.dart';
import 'package:fushi_ui/src/foundation/fushi_palette.dart';
import 'package:fushi_ui/src/foundation/fushi_ui_theme.dart';
import 'package:fushi_ui/src/motion/fushi_spring.dart';
import 'package:fushi_ui/src/soft/soft_body.dart';
import 'package:fushi_ui/src/soft/soft_control.dart';
import 'package:fushi_ui/src/soft/soft_surface.dart';
import 'package:fushi_ui/src/soft/soft_touch.dart';

/// 滑杆：按住会从珠子上冒出一颗读数，拉过头轨道会被扯长。
class FushiSoftSlider extends StatefulWidget {
  const FushiSoftSlider({
    super.key,
    required this.value,
    required this.onChanged,
    required this.semanticLabel,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.onChangeEnd,
    this.format,
  }) : assert(max > min),
       assert(value >= min && value <= max),
       assert(divisions == null || divisions > 0);

  final double value;
  final double min;
  final double max;

  /// 分成几格；不给就是连续的，方向键每次走 5%。
  final int? divisions;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  /// 读数怎么写；不给就不冒读数。
  final String Function(double value)? format;
  final String semanticLabel;

  @override
  State<FushiSoftSlider> createState() => _FushiSoftSliderState();
}

class _FushiSoftSliderState extends State<FushiSoftSlider>
    with SingleTickerProviderStateMixin, SoftControlState<FushiSoftSlider> {
  static const double _inset = 14;

  late final SpringValue _at = driver.create(
    _fraction,
    FushiSprings.lead,
    tolerance: 0.0005,
  );
  late final SpringValue _over = driver.create(0, FushiSprings.release);
  late final SpringValue _grab = driver.create(
    0,
    FushiSprings.morph,
    tolerance: 0.002,
  );
  bool _dragging = false;

  /// 最近一次报给宿主的值。宿主要到下一帧才把它传回来，所以结束时报这个。
  late double _sent = widget.value;

  double get _fraction => widget.max > widget.min
      ? ((widget.value - widget.min) / (widget.max - widget.min)).clamp(0, 1)
      : 0;

  @override
  void didUpdateWidget(FushiSoftSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sent = widget.value;
    _at.animateTo(_fraction);
    if (widget.onChanged == null && _dragging) _letGo();
  }

  double _snap(double f) {
    final double c = f.clamp(0.0, 1.0);
    final int? n = widget.divisions;
    return n == null ? c : (c * n).round() / n;
  }

  double _valueAt(double f) => widget.min + (widget.max - widget.min) * f;

  void _emit(double fraction) {
    final double v = _valueAt(_snap(fraction));
    if (v == _sent) return;
    _sent = v;
    widget.onChanged?.call(v);
  }

  void _dragTo(Offset p) {
    final double width = context.size!.width - _inset * 2;
    final double f = (p.dx - _inset) / width;
    _over
      ..spring = FushiSprings.follow
      ..animateTo(rubberBand((f - f.clamp(0.0, 1.0)) * width, 22));
    _emit(f);
  }

  void _start(Offset p) {
    _dragging = true;
    _at.spring = FushiSprings.follow;
    _grab.animateTo(1);
    _dragTo(p);
  }

  void _end() {
    if (!_dragging) return;
    _letGo();
    _finish();
  }

  void _finish() {
    widget.onChangeEnd?.call(_sent);
    settleAfterHost(() => _sent = widget.value);
  }

  void _tap(Offset p) {
    _emit((p.dx - _inset) / (context.size!.width - _inset * 2));
    _finish();
  }

  void _letGo() {
    _dragging = false;
    _at.spring = FushiSprings.lead;
    _over
      ..spring = FushiSprings.release
      ..animateTo(0);
    _grab.animateTo(0);
  }

  void _step(int direction) {
    final double by = widget.divisions == null ? 0.05 : 1 / widget.divisions!;
    _emit(_fraction + direction * by);
    _finish();
  }

  Offset _thumb(Size size) => Offset(
    _inset + (size.width - _inset * 2) * _at.value + _over.value,
    size.height / 2,
  );

  List<SoftBody> _bodies(Size size, FushiPalette p) {
    final double g = _grab.value;
    final Offset thumb = _thumb(size);
    final double over = _over.value;
    // 扯长的同时变细，体积看着不变。
    final double half = 5 - over.abs() * 0.08;
    final Rect track = Rect.fromLTRB(
      4 + (over < 0 ? over : 0),
      thumb.dy - half,
      size.width - 4 + (over > 0 ? over : 0),
      thumb.dy + half,
    );
    return <SoftBody>[
      SoftBody(
        goo: 22,
        lift: 3,
        blobs: <SoftBlob>[
          SoftBlob.rect(track, color: p.mist),
          SoftBlob(
            center: thumb,
            halfWidth: 14 + g * 3,
            halfHeight: 14 + g * 3,
            color: p.mist,
          ),
          if (widget.format != null && g > 0.02) ...<SoftBlob>[
            SoftBlob(
              center: thumb - Offset(0, 22 * g),
              halfWidth: 6 * g,
              halfHeight: 10 * g,
              color: p.mist,
            ),
            SoftBlob(
              center: thumb - Offset(0, 42 * g),
              halfWidth: 26 * g,
              halfHeight: 15 * g,
              color: p.mist,
            ),
          ],
        ],
        cores: <SoftCore>[
          SoftCore(
            rect: Rect.fromLTRB(
              track.left + 1,
              track.top + 1,
              thumb.dx,
              track.bottom - 1,
            ),
            color: p.accent,
          ),
          SoftCore(
            rect: Rect.fromCircle(center: thumb, radius: 9 + g * 2.5),
            color: p.selected,
          ),
        ],
        dentAt: touch.at,
        dentDepth: touch.pressed ? 0 : touch.depth.value * 0.6,
        opacity: widget.onChanged == null ? 0.45 : 1,
        focus: focusRing.value,
        focusRect: Rect.fromCircle(center: thumb, radius: 16),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final bool enabled = widget.onChanged != null;
    final FushiPalette p = FushiUiTheme.paletteOf(context);
    String read(double f) =>
        widget.format?.call(_valueAt(_snap(f))) ?? '${(f * 100).round()}%';
    final double by = widget.divisions == null ? 0.05 : 1 / widget.divisions!;
    return Semantics(
      slider: true,
      enabled: enabled,
      label: widget.semanticLabel,
      value: read(_fraction),
      increasedValue: read((_fraction + by).clamp(0.0, 1.0)),
      decreasedValue: read((_fraction - by).clamp(0.0, 1.0)),
      onIncrease: enabled ? () => _step(1) : null,
      onDecrease: enabled ? () => _step(-1) : null,
      excludeSemantics: true,
      child: interactive(
        enabled: enabled,
        onStep: _step,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // 松手才算数：上下滚页面时手指碰到滑杆不会改值。
          onTapUp: enabled ? (TapUpDetails d) => _tap(d.localPosition) : null,
          onHorizontalDragStart: enabled
              ? (DragStartDetails d) => _start(d.localPosition)
              : null,
          onHorizontalDragUpdate: enabled
              ? (DragUpdateDetails d) => _dragTo(d.localPosition)
              : null,
          onHorizontalDragEnd: enabled ? (_) => _end() : null,
          onHorizontalDragCancel: enabled ? _end : null,
          child: SoftSurface(
            driver: driver,
            bodies: _bodies,
            child: SizedBox(
              height: FushiSoftButton.height,
              width: double.infinity,
              child: widget.format == null
                  ? null
                  : ListenableBuilder(
                      listenable: driver,
                      builder: (BuildContext context, Widget? child) =>
                          _readout(p),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _readout(FushiPalette p) {
    final double g = _grab.value;
    if (g <= 0.4) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final Offset at = _thumb(box.biggest) - Offset(0, 42 * g);
        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Positioned(
              left: at.dx - 30,
              top: at.dy - 15,
              width: 60,
              height: 30,
              child: Opacity(
                opacity: ((g - 0.4) / 0.4).clamp(0.0, 1.0),
                child: Center(
                  child: SoftLabel(
                    label: widget.format!(widget.value),
                    fontSize: 13.5,
                    color: p.ink,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
