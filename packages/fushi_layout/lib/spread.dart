import 'dart:math' as math;
import 'package:flutter/widgets.dart';
import 'fushi_layout.dart';
import 'session.dart';

/// 页号按阅读顺序递增。宿主决定是否对开和中缝宽度，不在这里推断设备偏好。
final class FlSpread {
  const FlSpread._(this.first, this.second, this.paired, this.reverse);
  final FlNativePage first;
  final FlNativePage? second;
  final bool paired, reverse;

  static Future<FlSpread> open(FlSession session, FlVersion version, int index,
      {required bool paired, bool? reverse}) async {
    if (index < 0) throw ArgumentError.value(index);
    final start = paired ? index - index % 2 : index;
    final first = await session.pageAt(version, start);
    FlNativePage? second;
    try {
      if (index >= first.pages)
        throw RangeError.range(index, 0, first.pages - 1);
      if (paired && start + 1 < first.pages) {
        second = await session.pageAt(version, start + 1);
        if (second.pages != first.pages || second.reverse != first.reverse)
          throw StateError('对开页排版不一致');
      }
      return FlSpread._(first, second, paired, reverse ?? first.reverse);
    } catch (_) {
      first.image.dispose();
      second?.image.dispose();
      rethrow;
    }
  }

  int? get previous => first.index == 0 ? null : first.index - (paired ? 2 : 1);
  int? get next {
    final n = first.index + (paired ? 2 : 1);
    return n < first.pages ? n : null;
  }

  FlNativePage? get left => paired && reverse ? second : first;
  FlNativePage? get right => paired && reverse ? first : second;
  double get width => math.max(first.size.width, second?.size.width ?? 0);
  double get height => math.max(first.size.height, second?.size.height ?? 0);
  FlNativePage page(int index) {
    if (first.index == index) return first;
    if (second?.index == index) return second!;
    throw StateError('页号已离开当前对开');
  }

  void dispose() {
    first.image.dispose();
    second?.image.dispose();
  }
}

/// 视口自动等比缩放。正文、选区、点击与长按拖动共享同一组页内 CSS 坐标。
class FlSpreadView extends StatefulWidget {
  const FlSpreadView(
      {super.key,
      required this.spread,
      this.gap = 16,
      this.picks = const [],
      this.onPick,
      this.onTurn,
      this.onBoundary,
      this.onActivateLink,
      this.highlight = const Color(0x66ffb727)});
  final FlSpread spread;
  final double gap;
  final List<FlPagePick> picks;
  final void Function(FlPageLocation origin, FlPageLocation? focus)? onPick;
  final ValueChanged<int>? onTurn;
  final void Function(FlNativePage page, String path)? onActivateLink;

  /// 已到章节边界时交由书脊导航决定是否换章，true 表示顺读。
  final ValueChanged<bool>? onBoundary;
  final Color highlight;
  @override
  State<FlSpreadView> createState() => _FlSpreadViewState();
}

class _FlSpreadViewState extends State<FlSpreadView> {
  FlPageLocation? origin;
  double drag = 0;

  @override
  void didUpdateWidget(FlSpreadView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spread != widget.spread) {
      origin = null;
      drag = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.spread;
    final gap = s.paired ? widget.gap : 0.0;
    if (!gap.isFinite || gap < 0) throw ArgumentError.value(gap);
    final size = Size(s.width * (s.paired ? 2 : 1) + gap, s.height);
    final panels = <({FlNativePage page, Rect rect})>[];
    void panel(FlNativePage? p, double x) {
      if (p != null) panels.add((page: p, rect: Offset(x, 0) & p.size));
    }

    panel(s.left, s.width - (s.left?.size.width ?? s.width));
    panel(s.right, s.width + gap);
    FlPageLocation? at(Offset p) {
      for (final v in panels) {
        if (v.rect.contains(p))
          return (page: v.page.index, point: p - v.rect.topLeft);
      }
      return null;
    }

    void extend(Offset p) {
      final tip = at(p);
      if (origin != null && tip != null) widget.onPick?.call(origin!, tip);
    }

    return FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: FittedBox(
            fit: BoxFit.contain,
            child: GestureDetector(
              key: ObjectKey(s),
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTapUp: widget.onPick == null
                  ? null
                  : (d) {
                      final point = at(d.localPosition);
                      if (point != null) widget.onPick!(point, null);
                    },
              onLongPressStart: widget.onPick == null
                  ? null
                  : (d) {
                      origin = at(d.localPosition);
                      if (origin != null) widget.onPick!(origin!, origin);
                    },
              onLongPressMoveUpdate:
                  widget.onPick == null ? null : (d) => extend(d.localPosition),
              onLongPressEnd: widget.onPick == null
                  ? null
                  : (d) {
                      extend(d.localPosition);
                      origin = null;
                    },
              onLongPressCancel: () {
                origin = null;
              },
              onHorizontalDragStart: widget.onTurn == null
                  ? null
                  : (_) {
                      drag = 0;
                    },
              onHorizontalDragUpdate: widget.onTurn == null
                  ? null
                  : (d) {
                      drag += d.delta.dx;
                    },
              onHorizontalDragEnd: widget.onTurn == null
                  ? null
                  : (d) {
                      final speed = d.primaryVelocity ?? 0;
                      final delta = drag.abs() >= size.width * 0.1
                          ? drag
                          : speed.abs() >= 400
                              ? speed
                              : 0;
                      drag = 0;
                      if (delta == 0) return;
                      final forward = (delta > 0) == s.reverse;
                      final target = forward ? s.next : s.previous;
                      if (target != null) {
                        widget.onTurn!(target);
                      } else {
                        widget.onBoundary?.call(forward);
                      }
                    },
              child: SizedBox.fromSize(
                  size: size,
                  child: Stack(children: [
                    for (final v in panels)
                      Positioned.fromRect(
                          rect: v.rect,
                          child: ClipRect(
                              child: CustomPaint(
                            foregroundPainter: _SelectionPainter([
                              for (final pick in widget.picks)
                                if (pick.matches(v.page))
                                  ...?pick.selection?.rects
                            ], widget.highlight),
                            child: Stack(fit: StackFit.expand, children: [
                              RawImage(
                                  image: v.page.image,
                                  scale: v.page.dpr,
                                  fit: BoxFit.fill,
                                  filterQuality: FilterQuality.low),
                              FlReadingLayer(
                                  nodes: v.page.semantics,
                                  order: v.page.index,
                                  onActivateLink: widget.onActivateLink == null
                                      ? null
                                      : (path) =>
                                          widget.onActivateLink!(v.page, path))
                            ]),
                          ))),
                  ])),
            )));
  }
}

class _SelectionPainter extends CustomPainter {
  _SelectionPainter(this.rects, this.color);
  final List<Rect> rects;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    if (rects.isEmpty) return;
    final path = Path();
    for (final rect in rects) {
      path.addRect(rect);
    }
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_SelectionPainter old) =>
      rects != old.rects || color != old.color;
}
