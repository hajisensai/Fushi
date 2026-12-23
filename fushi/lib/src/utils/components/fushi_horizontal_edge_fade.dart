import 'package:flutter/scheduler.dart';
import 'package:flutter/rendering.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

/// 横向滚动行两端的渐隐（M3E：横滑行溢出窗口边缘时柔和淡出，而不是被
/// 一刀切掉，同时暗示「还能横滑」）。
///
/// 只在**真的还有内容**的那一侧淡：读子树里横向滚动视图的 [ScrollMetrics]——
/// `extentBefore > 0` 才淡左端，`extentAfter > 0` 才淡右端。没溢出、停在起点 /
/// 终点时首尾项完整可见，不会被渐隐吃掉一截（HBK-AUDIT-019：原先恒定淡掉两端，
/// 筛选行的第一枚 chip 一进页就是半透明的）。
///
/// 用 dstIn 着色遮罩实现：不改版面、不接指针。遮罩会把子树画进离屏图层，里面的
/// 玻璃取不到背后的画面、折射出一块黑（BUG-6352）：两端都不用淡时不进离屏图层；
/// 正在淡时用 [FushiGlassNoBackdropScope] 让子树里的玻璃改画不取背景的形态。只认直属（depth 0）、方向为
/// [axis] 的滚动。[axis] 传 [Axis.vertical] 时淡的是上 / 下两端（对话框里定高
/// 滚动列表溢出时柔和淡出，而不是被硬切一刀）。
class FushiHorizontalEdgeFade extends StatefulWidget {
  const FushiHorizontalEdgeFade({
    required this.child,
    this.extent = 24,
    this.axis = Axis.horizontal,
    super.key,
  });

  final Widget child;

  /// 跟踪并渐隐的滚动方向。
  final Axis axis;

  /// 每一侧渐隐的宽度（逻辑 px）。
  final double extent;

  @override
  State<FushiHorizontalEdgeFade> createState() =>
      _FushiHorizontalEdgeFadeState();
}

class _FushiHorizontalEdgeFadeState extends State<FushiHorizontalEdgeFade> {
  bool _fadeStart = false;
  bool _fadeEnd = false;

  bool _track(ScrollMetrics metrics, int depth) {
    if (depth != 0 || metrics.axis != widget.axis) return false;
    final bool start = metrics.extentBefore > 0.5;
    final bool end = metrics.extentAfter > 0.5;
    if (start != _fadeStart || end != _fadeEnd) {
      void apply() {
        if (!mounted) return;
        if (start == _fadeStart && end == _fadeEnd) return;
        setState(() {
          _fadeStart = start;
          _fadeEnd = end;
        });
      }

      // 布局阶段发出的通知等到本帧末再改；首帧 / 内容变宽的指标通知在帧后的微任务
      // 里才到，那时排帧末回调不会带来新的一帧，要直接改。
      final SchedulerBinding scheduler = SchedulerBinding.instance;
      if (scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks) {
        scheduler.addPostFrameCallback((_) => apply());
      } else {
        apply();
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final bool vertical = widget.axis == Axis.vertical;
    final bool rtl =
        !vertical && Directionality.of(context) == TextDirection.rtl;
    // 「起点 / 终点」是滚动方向上的，RTL 下起点在右边。
    final bool fadeLeft = rtl ? _fadeEnd : _fadeStart;
    final bool fadeRight = rtl ? _fadeStart : _fadeEnd;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (ScrollMetricsNotification n) =>
          _track(n.metrics, n.depth),
      child: NotificationListener<ScrollNotification>(
        onNotification: (ScrollNotification n) => _track(n.metrics, n.depth),
        child: _EdgeMask(
          fadeStart: fadeLeft,
          fadeEnd: fadeRight,
          vertical: vertical,
          extent: widget.extent,
          child: isGlassDesign(context)
              ? FushiGlassNoBackdropScope(
                  active: fadeLeft || fadeRight,
                  child: widget.child,
                )
              : widget.child,
        ),
      ),
    );
  }
}

class _EdgeMask extends SingleChildRenderObjectWidget {
  const _EdgeMask({
    required this.fadeStart,
    required this.fadeEnd,
    required this.vertical,
    required this.extent,
    required Widget super.child,
  });

  /// 左 / 上端是否渐隐。
  final bool fadeStart;

  /// 右 / 下端是否渐隐。
  final bool fadeEnd;
  final bool vertical;
  final double extent;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderEdgeMask(
    fadeStart: fadeStart,
    fadeEnd: fadeEnd,
    vertical: vertical,
    extent: extent,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderEdgeMask renderObject) {
    renderObject.update(
      fadeStart: fadeStart,
      fadeEnd: fadeEnd,
      vertical: vertical,
      extent: extent,
    );
  }
}

/// 与 [RenderShaderMask] 同一画法，但两端都不淡时直接画子节点、不建图层。
class _RenderEdgeMask extends RenderProxyBox {
  _RenderEdgeMask({
    required bool fadeStart,
    required bool fadeEnd,
    required bool vertical,
    required double extent,
  }) : _fadeStart = fadeStart,
       _fadeEnd = fadeEnd,
       _vertical = vertical,
       _extent = extent;

  bool _fadeStart;
  bool _fadeEnd;
  bool _vertical;
  double _extent;

  void update({
    required bool fadeStart,
    required bool fadeEnd,
    required bool vertical,
    required double extent,
  }) {
    if (fadeStart == _fadeStart &&
        fadeEnd == _fadeEnd &&
        vertical == _vertical &&
        extent == _extent) {
      return;
    }
    final bool masked = alwaysNeedsCompositing;
    _fadeStart = fadeStart;
    _fadeEnd = fadeEnd;
    _vertical = vertical;
    _extent = extent;
    if (masked != alwaysNeedsCompositing) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => child != null && (_fadeStart || _fadeEnd);

  @override
  void paint(PaintingContext context, Offset offset) {
    final double length = _vertical ? size.height : size.width;
    if (!alwaysNeedsCompositing || length <= _extent * 2) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    const Color clear = Color(0x00000000);
    const Color half = Color(0x80000000);
    const Color solid = Color(0xFF000000);
    final double edge = _extent / length;
    final ShaderMaskLayer mask =
        (layer as ShaderMaskLayer?) ?? ShaderMaskLayer();
    layer = mask
      ..shader = LinearGradient(
        begin: _vertical ? Alignment.topCenter : Alignment.centerLeft,
        end: _vertical ? Alignment.bottomCenter : Alignment.centerRight,
        colors: <Color>[
          _fadeStart ? clear : solid,
          _fadeStart ? half : solid,
          solid,
          solid,
          _fadeEnd ? half : solid,
          _fadeEnd ? clear : solid,
        ],
        stops: <double>[0, edge / 2, edge, 1 - edge, 1 - edge / 2, 1],
      ).createShader(Offset.zero & size)
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(mask, super.paint, offset);
  }
}
