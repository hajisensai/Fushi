/// Flutter 宿主原型。正文位图由调用者持有，生命周期必须覆盖控件使用时间。
library;

import 'dart:ui' as ui;
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';

typedef FlVersion = ({int document, int revision});
typedef FlTap = void Function(FlVersion version, Offset cssPoint);

/// 只携带可朗读内容与元素路径。宿主负责在用户激活时校验版本和导航权限。
final class FlReadingNode {
  const FlReadingNode._(
    this.label,
    this.path,
    this.bounds,
    this.role,
    this.level,
  );
  final String label, path, role;
  final int level;
  final Rect bounds;
  factory FlReadingNode.fromJson(Object? entry) {
    if (entry case {
      'label': String label,
      'path': String path,
      'role': String role,
      'level': int level,
      'rect': {'x': num x, 'y': num y, 'width': num w, 'height': num h},
    }) {
      if (label.trim().isNotEmpty &&
          const {'text', 'link', 'image', 'heading'}.contains(role) &&
          (role == 'heading' ? level >= 1 && level <= 6 : level == 0) &&
          w > 0 &&
          h > 0 &&
          [x, y, w, h, x + w, y + h].every((num n) => n.isFinite)) {
        return FlReadingNode._(
          label,
          path,
          Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble()),
          role,
          level,
        );
      }
    }
    throw const FormatException('无效的阅读节点');
  }
}

/// 文档加载后经过的时间。next 为空表示没有需要推进的任务。
typedef FlTimeline = ({Duration elapsed, Duration? next});

/// 解析帧元数据，在第一帧之前拒绝错误协议、缩放和尺寸。
final class FlRaster {
  FlRaster.fromFrame(this.version, this.image, Map<String, dynamic> frame) {
    if (frame['schema'] != 'fl-display/2' ||
        version.document <= 0 ||
        version.revision < 0) {
      throw const FormatException('不支持的绘制帧或文档版本');
    }
    if (frame['viewport'] case [num w, num h]) {
      final Object? d = frame['dpr'];
      if (d is num &&
          d.isFinite &&
          d > 0 &&
          w.isFinite &&
          h.isFinite &&
          w > 0 &&
          h > 0 &&
          (w * d).isFinite &&
          (h * d).isFinite &&
          (w * d).round() == image.width &&
          (h * d).round() == image.height) {
        size = Size(w.toDouble(), h.toDouble());
        dpr = d.toDouble();
        if (frame['scroll'] case [num x, num y]) {
          if (frame['limits'] case [
            [num left, num right],
            [num top, num bottom],
          ]) {
            if (![
                  x,
                  y,
                  left,
                  right,
                  top,
                  bottom,
                ].every((num v) => v.isFinite) ||
                x < left ||
                x > right ||
                y < top ||
                y > bottom) {
              throw const FormatException('视口滚动范围非法');
            }
            offset = Offset(x.toDouble(), y.toDouble());
            limits = Rect.fromLTRB(
              left.toDouble(),
              top.toDouble(),
              right.toDouble(),
              bottom.toDouble(),
            );
          } else {
            throw const FormatException('缺少视口滚动范围');
          }
        } else if (frame.containsKey('scroll') || frame.containsKey('limits')) {
          throw const FormatException('视口滚动数据不完整');
        } else {
          offset = Offset.zero;
          limits = Rect.zero;
        }
        final clock = frame['timeline'];
        if (clock == null) {
          timeline = null;
        } else if (clock case {'elapsed_ms': int now, 'next_ms': final next}) {
          if (now < 0 ||
              now > 9005499254740991 ||
              (next != null &&
                  (next is! int || next <= now || next > 9007199254740991))) {
            throw const FormatException('实时帧时间非法');
          }
          timeline = (
            elapsed: Duration(milliseconds: now),
            next: next is int ? Duration(milliseconds: next) : null,
          );
        } else {
          throw const FormatException('缺少实时帧时间');
        }
        final Object? nodes = frame['semantics'] ?? const [];
        if (nodes is! List) throw const FormatException('阅读节点应为数组');
        semantics = List<FlReadingNode>.unmodifiable(
          nodes.map(FlReadingNode.fromJson),
        );
        return;
      }
    }
    throw const FormatException('绘制帧与位图尺寸不符');
  }
  final FlVersion version;
  final ui.Image image;
  late final List<FlReadingNode> semantics;
  late final FlTimeline? timeline;
  late final Offset offset;
  late final Rect limits;
  late final Size size;
  late final double dpr;
}

/// 仅接收 fl_host.overlay_commands 的平面高亮子集。一个层一次合成，重叠不加深。
final class FlOverlay {
  FlOverlay._(this.version, this._layers);
  final FlVersion version;
  final List<({Color color, Path path})> _layers;

  factory FlOverlay.fromCommands(FlVersion version, List<dynamic> commands) {
    final List<({Color color, Path path})> layers = [];
    Path? path;
    Color? color;
    double opacity = 0;
    for (final dynamic op in commands) {
      switch (op) {
        case {'op': 'push', 'opacity': num alpha}
            when path == null && alpha >= 0 && alpha <= 1:
          opacity = alpha.toDouble();
          path = Path();
          color = null;
        case {
              'op': 'box',
              'rect': {'x': num x, 'y': num y, 'width': num w, 'height': num h},
              'color': [int r, int g, int b, 255],
            }
            when path != null:
          if (![x, y, w, h, x + w, y + h].every((num n) => n.isFinite) ||
              w < 0 ||
              h < 0 ||
              [r, g, b].any((int n) => n < 0 || n > 255)) {
            throw const FormatException('高亮矩形或颜色无效');
          }
          final Color next = Color.fromARGB((255 * opacity).round(), r, g, b);
          if (color != null && color != next)
            throw const FormatException('同层颜色不一致');
          color = next;
          path.addRect(
            Rect.fromLTWH(
              x.toDouble(),
              y.toDouble(),
              w.toDouble(),
              h.toDouble(),
            ),
          );
        case {'op': 'pop'} when path != null && color != null:
          layers.add((color: color, path: path));
          path = null;
        default:
          throw const FormatException('高亮命令序列无效');
      }
    }
    if (path != null) throw const FormatException('高亮图层未闭合');
    return FlOverlay._(version, layers);
  }
}

class FlView extends StatefulWidget {
  const FlView({
    super.key,
    required this.raster,
    this.overlay,
    this.onTap,
    this.onLongPress,
    this.onScroll,
    this.onActivateLink,
    this.controller,
  });
  final FlRaster raster;
  final FlOverlay? overlay;
  final FlTap? onTap;
  final FlTap? onLongPress;

  /// 设置时滚轮交由宿主处理文档滚动，缩放仍可用双指手势。
  final void Function(FlVersion version, Offset cssDelta)? onScroll;
  final void Function(FlVersion version, String path)? onActivateLink;
  final TransformationController? controller;
  @override
  State<FlView> createState() => _FlViewState();
}

class _FlViewState extends State<FlView> {
  final TransformationController _local = TransformationController();
  TransformationController get _controller => widget.controller ?? _local;
  @override
  void didUpdateWidget(FlView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.raster.version.document != widget.raster.version.document &&
        widget.controller == null) {
      _local.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _local.dispose();
    super.dispose();
  }

  void _point(Offset local, FlTap? callback) {
    final Offset css = _controller.toScene(local);
    if (widget.raster.size.contains(css))
      callback?.call(widget.raster.version, css);
  }

  @override
  Widget build(BuildContext context) {
    final FlRaster page = widget.raster;
    final FlOverlay? overlay = widget.overlay;
    if (overlay != null && overlay.version != page.version)
      throw StateError('高亮与帧的版本不同');
    return GestureDetector(
      key: ValueKey<FlVersion>(page.version),
      excludeFromSemantics: true,
      onTapUp: widget.onTap == null
          ? null
          : (TapUpDetails d) => _point(d.localPosition, widget.onTap),
      onLongPressStart: widget.onLongPress == null
          ? null
          : (LongPressStartDetails d) =>
                _point(d.localPosition, widget.onLongPress),
      child: Listener(
        onPointerSignal: (PointerSignalEvent event) {
          final callback = widget.onScroll;
          if (callback == null || event is! PointerScrollEvent) return;
          GestureBinding.instance.pointerSignalResolver.register(event, (
            PointerSignalEvent _,
          ) {
            final Offset delta =
                _controller.toScene(event.localPosition + event.scrollDelta) -
                _controller.toScene(event.localPosition);
            callback(page.version, delta);
          });
        },
        child: InteractiveViewer(
          scaleFactor: widget.onScroll == null
              ? kDefaultMouseScrollToScaleFactor
              : double.infinity,
          trackpadScrollCausesScale: widget.onScroll != null,
          constrained: false,
          alignment: Alignment.topLeft,
          transformationController: _controller,
          minScale: 1,
          maxScale: 5,
          child: FlRasterSurface(
            raster: page,
            overlay: overlay,
            onActivateLink: widget.onActivateLink,
          ),
        ),
      ),
    );
  }
}

/// 不安装手势或缩放的位图、语义与选区表面，供连续跨章视口和单章视图共用。
class FlRasterSurface extends StatelessWidget {
  const FlRasterSurface({
    super.key,
    required this.raster,
    this.overlay,
    this.onActivateLink,
    this.readingNodes,
    this.readingOrder,
  });
  final List<FlReadingNode>? readingNodes;
  final int? readingOrder;
  final FlRaster raster;
  final FlOverlay? overlay;
  final void Function(FlVersion version, String path)? onActivateLink;
  @override
  Widget build(BuildContext context) {
    final page = raster;
    final overlay = this.overlay;
    if (overlay != null && overlay.version != page.version)
      throw StateError('高亮与帧的版本不同');
    return SizedBox.fromSize(
      size: page.size,
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: RawImage(
                image: page.image,
                scale: page.dpr,
                fit: BoxFit.none,
                alignment: Alignment.topLeft,
                filterQuality: FilterQuality.low,
              ),
            ),
            if (overlay != null)
              IgnorePointer(
                child: CustomPaint(painter: _HighlightPainter(overlay)),
              ),
            FlReadingLayer(
              nodes: readingNodes ?? page.semantics,
              order: readingOrder,
              onActivateLink: onActivateLink == null
                  ? null
                  : (path) => onActivateLink!(page.version, path),
            ),
          ],
        ),
      ),
    );
  }
}

class _HighlightPainter extends CustomPainter {
  _HighlightPainter(this.overlay);
  final FlOverlay overlay;
  @override
  void paint(Canvas canvas, Size size) {
    for (final layer in overlay._layers) {
      canvas.drawPath(layer.path, Paint()..color = layer.color);
    }
  }

  @override
  bool shouldRepaint(_HighlightPainter oldDelegate) =>
      overlay != oldDelegate.overlay;
}

/// 页面之间按阅读序号排列，页面内部按 DOM 顺序。原始 URL 不进入语义树。
class FlReadingLayer extends StatelessWidget {
  const FlReadingLayer({
    super.key,
    required this.nodes,
    this.order,
    this.onActivateLink,
  });
  final List<FlReadingNode> nodes;
  final int? order;
  final ValueChanged<String>? onActivateLink;
  @override
  Widget build(BuildContext context) {
    if (nodes.isEmpty) return const SizedBox.shrink();
    final children = Stack(
      fit: StackFit.expand,
      children: [
        for (final (i, node) in nodes.indexed)
          Positioned.fromRect(
            rect: node.bounds,
            child: _ReadingTarget(
              key: ValueKey((order, node.path, i)),
              node: node,
              index: i,
              focusOrder: order == null
                  ? null
                  : order! + i / (nodes.length + 1),
              activate: node.role == 'link' && onActivateLink != null
                  ? () => onActivateLink!(node.path)
                  : null,
            ),
          ),
      ],
    );
    if (order == null) return children;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      sortKey: OrdinalSortKey(order!.toDouble()),
      child: children,
    );
  }
}

class _ReadingTarget extends StatelessWidget {
  const _ReadingTarget({
    super.key,
    required this.node,
    required this.index,
    required this.focusOrder,
    required this.activate,
  });
  final FlReadingNode node;
  final int index;
  final double? focusOrder;
  final VoidCallback? activate;

  Widget _semantics(bool? focused) => Semantics(
    container: true,
    sortKey: OrdinalSortKey(index.toDouble()),
    label: node.label,
    headingLevel: node.role == 'heading' ? node.level : null,
    link: node.role == 'link',
    image: node.role == 'image',
    onTap: activate,
    focusable: focused == null ? null : true,
    focused: focused,
    child: focused == true
        ? DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xff008477), width: 2),
            ),
          )
        : const SizedBox.expand(),
  );

  @override
  Widget build(BuildContext context) {
    if (focusOrder == null) return _semantics(null);
    return FocusTraversalOrder(
      order: NumericFocusOrder(focusOrder!),
      child: Focus(
        includeSemantics: false,
        onKeyEvent: (_, event) {
          if (activate != null &&
              event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.space)) {
            activate!();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Builder(
          builder: (context) => _semantics(Focus.of(context).hasPrimaryFocus),
        ),
      ),
    );
  }
}
