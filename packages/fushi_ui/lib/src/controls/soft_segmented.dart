import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/controls/soft_button.dart';
import 'package:fushi_ui/src/foundation/fushi_palette.dart';
import 'package:fushi_ui/src/foundation/fushi_ui_theme.dart';
import 'package:fushi_ui/src/motion/fushi_spring.dart';
import 'package:fushi_ui/src/motion/spring_driver.dart';
import 'package:fushi_ui/src/soft/soft_body.dart';
import 'package:fushi_ui/src/soft/soft_control.dart';
import 'package:fushi_ui/src/soft/soft_surface.dart';

@immutable
class FushiSoftSegment<T> {
  const FushiSoftSegment({required this.value, required this.label, this.icon});

  final T value;
  final String label;
  final IconData? icon;
}

/// 选中团的两条边各走各的：前沿先到，后沿追上，中间自然拉长。
/// 位置用「第几格」表示，与布局尺寸无关，窗口变宽也不会跳。
class SoftSelection {
  SoftSelection(SpringDriver driver, int index)
    : _low = driver.create(
        index.toDouble(),
        FushiSprings.trail,
        tolerance: 0.001,
      ),
      _high = driver.create(
        index.toDouble(),
        FushiSprings.lead,
        tolerance: 0.001,
      );

  final SpringValue _low;
  final SpringValue _high;

  double get low => math.min(_low.value, _high.value);
  double get high => math.max(_low.value, _high.value);

  void moveTo(double index) {
    final bool forward = index >= (_low.value + _high.value) / 2;
    _low.spring = forward ? FushiSprings.trail : FushiSprings.lead;
    _high.spring = forward ? FushiSprings.lead : FushiSprings.trail;
    _low.animateTo(index);
    _high.animateTo(index);
  }

  /// 选中团盖住第 [index] 格多少，0 到 1。上面的字按它变色，才不会被盖没。
  double coverage(int index) {
    final double away = index < low
        ? low - index
        : index > high
        ? index - high
        : 0;
    return (1 - away * 2).clamp(0.0, 1.0);
  }

  /// 从每一格的矩形里插出选中团现在的矩形。
  Rect resolve(List<Rect> cells) {
    Rect at(double i) {
      final double c = i.clamp(0, cells.length - 1).toDouble();
      final int a = c.floor();
      final int b = math.min(a + 1, cells.length - 1);
      return Rect.lerp(cells[a], cells[b], c - a)!;
    }

    return at(low).expandToInclude(at(high));
  }
}

/// 分段选择。点、按住滑、方向键都行。
class FushiSoftSegmented<T> extends StatefulWidget {
  const FushiSoftSegmented({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.tone = FushiSoftTone.selected,
  }) : assert(segments.length > 1);

  final List<FushiSoftSegment<T>> segments;
  final T selected;
  final ValueChanged<T>? onChanged;
  final FushiSoftTone tone;

  @override
  State<FushiSoftSegmented<T>> createState() => _FushiSoftSegmentedState<T>();
}

class _FushiSoftSegmentedState<T> extends State<FushiSoftSegmented<T>>
    with
        SingleTickerProviderStateMixin,
        SoftControlState<FushiSoftSegmented<T>> {
  late List<GlobalKey> _keys = _makeKeys();
  late final SoftSelection _selection = SoftSelection(driver, _index);
  int? _dragging;

  int get _index => math.max(
    0,
    widget.segments.indexWhere(
      (FushiSoftSegment<T> s) => s.value == widget.selected,
    ),
  );

  List<GlobalKey> _makeKeys() =>
      List<GlobalKey>.generate(widget.segments.length, (_) => GlobalKey());

  @override
  void didUpdateWidget(FushiSoftSegmented<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.segments.length != widget.segments.length) {
      _keys = _makeKeys();
      _dragging = null;
    }
    if (widget.onChanged == null) _dragging = null;
    if (_dragging == null) _selection.moveTo(_index.toDouble());
  }

  /// 绘制与手势时布局已经完成，直接读每一格的真实位置。
  List<Rect> _cells() {
    final RenderBox own = context.findRenderObject()! as RenderBox;
    return <Rect>[
      for (final GlobalKey k in _keys)
        () {
          final RenderBox b =
              k.currentContext!.findRenderObject()! as RenderBox;
          return b.localToGlobal(Offset.zero, ancestor: own) & b.size;
        }(),
    ];
  }

  List<SoftBody> _bodies(Size size, FushiPalette p) {
    final Rect pill = _selection.resolve(_cells()).deflate(5);
    return <SoftBody>[
      SoftBody(
        goo: 14,
        blobs: <SoftBlob>[
          SoftBlob.rect((Offset.zero & size).deflate(1), color: p.body),
          // 选中的地方把轮廓顶出来一点。
          SoftBlob.rect(pill.inflate(7), color: p.body),
        ],
        cores: <SoftCore>[
          SoftCore(rect: pill, color: widget.tone.background(p)),
        ],
        dentAt: touch.at,
        dentDepth: touch.depth.value * 0.7,
        opacity: widget.onChanged == null ? 0.45 : 1,
        focus: focusRing.value,
        focusRect: Offset.zero & size,
      ),
    ];
  }

  void _pick(int i) {
    final int next = i.clamp(0, widget.segments.length - 1);
    if (next != _index) widget.onChanged?.call(widget.segments[next].value);
  }

  void _slide(Offset p) {
    final List<Rect> cells = _cells();
    int best = 0;
    for (int i = 1; i < cells.length; i++) {
      if ((cells[i].center.dx - p.dx).abs() <
          (cells[best].center.dx - p.dx).abs()) {
        best = i;
      }
    }
    if (_dragging == best) return;
    setState(() => _dragging = best);
    _selection.moveTo(best.toDouble());
  }

  void _endSlide() {
    final int? at = _dragging;
    setState(() => _dragging = null);
    if (at == null) return;
    _pick(at);
    settleAfterHost(() {
      if (_dragging == null) _selection.moveTo(_index.toDouble());
    });
  }

  @override
  Widget build(BuildContext context) {
    final FushiPalette p = FushiUiTheme.paletteOf(context);
    final bool enabled = widget.onChanged != null;
    return interactive(
      enabled: enabled,
      onStep: (int d) => _pick(_index + (isRtl ? -d : d)),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onHorizontalDragStart: enabled
            ? (DragStartDetails d) => _slide(d.localPosition)
            : null,
        onHorizontalDragUpdate: enabled
            ? (DragUpdateDetails d) => _slide(d.localPosition)
            : null,
        onHorizontalDragEnd: enabled ? (_) => _endSlide() : null,
        onHorizontalDragCancel: enabled ? _endSlide : null,
        child: SoftSurface(
          driver: driver,
          bodies: _bodies,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (int i = 0; i < widget.segments.length; i++)
                Flexible(
                  child: Semantics(
                    inMutuallyExclusiveGroup: true,
                    selected: i == _index,
                    button: true,
                    enabled: enabled,
                    child: GestureDetector(
                      key: _keys[i],
                      behavior: HitTestBehavior.opaque,
                      onTap: enabled ? () => _pick(i) : null,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 52,
                          minHeight: FushiSoftButton.height,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 17),
                          child: ListenableBuilder(
                            listenable: driver,
                            builder: (BuildContext context, Widget? child) =>
                                SoftLabel(
                                  icon: widget.segments[i].icon,
                                  label: widget.segments[i].label,
                                  iconSize: 20,
                                  color: Color.lerp(
                                    p.ink,
                                    widget.tone.foreground(p),
                                    _selection.coverage(i),
                                  )!,
                                ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
