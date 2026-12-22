import 'dart:ui' as ui show ImageFilter, lerpDouble;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:liquid_glass_widgets/utils/liquid_morph_physics.dart';

/// Apple 菜单形变里「真按钮」那一半（只服务 Cupertino；M3E 菜单从不驱动它，
/// 空闲时原样画子节点、不加任何图层）。
///
/// 库的 `GlassMenu` 只能隐藏 / 反冲**交给它的** trigger，而我们的菜单是路由、
/// 按钮留在下面的页面里。[FushiMenuTriggerHost] 把按钮外观包一层，菜单路由
/// 打开时经 [FushiMenuTriggerRef] 找到它、挂上 [FushiMenuTriggerMorph]：
/// 按钮在水滴带走它时隐去，收回时再现、被轻轻顶一下。调用点不用改。
class FushiMenuTriggerHost extends SingleChildRenderObjectWidget {
  const FushiMenuTriggerHost({required Widget super.child, super.key});

  @override
  RenderFushiMenuTriggerHost createRenderObject(BuildContext context) =>
      RenderFushiMenuTriggerHost();
}

/// 与菜单里那只 `GlassMenu` 同时开合的库形变控制器，折算成按钮这一帧该怎么画。
/// 时间曲线全部来自库（[GlassMorphController.computeState]），这里不另造。
class FushiMenuTriggerMorph extends ChangeNotifier {
  FushiMenuTriggerMorph({required TickerProvider vsync})
    : _controller = GlassMorphController(vsync: vsync) {
    // 与 GlassMenu 自己的设置一致：反冲幅度近似恒定、只有竖直方向。
    _controller
      ..recoilHalfTravelPx = LiquidMorphPhysics.menuRecoilHalfTravelPx
      ..verticalOnlyRecoil = true
      ..addListener(notifyListeners);
  }

  final GlassMorphController _controller;
  double _travelY = 0;
  bool _premium = false;
  bool _kick = true;

  /// [travelY]：菜单中心相对按钮中心的竖直位移（决定反冲方向）。
  ///
  /// [kick]：收回时按钮要不要被顶开一下。只有玻璃按钮要：扁平图标没有外壳，
  /// 顶起来就是图标自己往上跳十几像素。
  void open({
    required double travelY,
    required GlassQuality quality,
    bool kick = true,
  }) {
    _travelY = travelY;
    _kick = kick;
    _premium =
        quality == GlassQuality.premium &&
        ui.ImageFilter.isShaderFilterSupported;
    _controller.open();
  }

  void close() => _controller.close();

  /// null = 这一帧按钮不可见（正由菜单的玻璃代画）。
  ({double dy, double scaleX, double scaleY})? frameFor(Size size) {
    if (!_controller.isShowing) return (dy: 0, scaleX: 1, scaleY: 1);
    final LiquidMorphState state = _controller.computeState(
      finalDx: 0,
      finalDy: _travelY,
    );
    // 着色器档由库的触发器水滴接棒，到水滴消失那一帧才换回真按钮；轻量档没有
    // 那颗水滴，面板缩到很小时就换回。玻璃按钮不能套半透明图层（会打断背景
    // 采样），所以只有显 / 隐两态。
    final bool visible = !_controller.isClosing
        ? false
        : _premium
        ? !state.isPlatterActive
        : _controller.value < 0.22;
    if (!visible) return null;
    if (!_kick) return (dy: 0, scaleX: 1, scaleY: 1);
    final double width = size.width;
    final double height = size.height;
    final double widthScale = width > height && width > 0
        ? (ui.lerpDouble(height, width, state.triggerWidthProgress)! / width)
              .clamp(0.90, 1.04)
        : 1;
    return (
      dy: state.triggerPushDy,
      scaleX: (state.triggerImpactScale * widthScale).clamp(0.90, 1.04),
      scaleY: state.triggerImpactScale,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}

/// 菜单对触发按钮外壳的持有。菜单活得可以比按钮久（菜单开着时页面重建把按钮换掉、
/// 整页卸载），所以菜单从不直接存渲染对象：外壳知道谁持有自己，销毁时把这里的
/// [host] 清掉，之后形变就只剩菜单自己那一半。用完 [release]。
class FushiMenuTriggerRef {
  FushiMenuTriggerRef._(RenderFushiMenuTriggerHost this._host) {
    _host!._refs.add(this);
  }

  /// 见 [RenderFushiMenuTriggerHost.of]；锚点不是按钮时为 null。
  static FushiMenuTriggerRef? of(RenderObject? anchor) {
    final RenderFushiMenuTriggerHost? host = RenderFushiMenuTriggerHost.of(
      anchor,
    );
    return host == null ? null : FushiMenuTriggerRef._(host);
  }

  RenderFushiMenuTriggerHost? _host;

  /// 还活着的外壳；按钮已销毁或已 [release] 时为 null。
  RenderFushiMenuTriggerHost? get host => _host;

  FushiMenuTriggerMorph? _morph;

  /// 让按钮跟着 [morph] 画。
  void drive(FushiMenuTriggerMorph morph) {
    _morph = morph;
    _host?.morph = morph;
  }

  /// 不再驱动这枚按钮；已被别的菜单接管的不动。
  void release() {
    final RenderFushiMenuTriggerHost? host = _host;
    _host = null;
    if (host == null) return;
    host._refs.remove(this);
    if (_morph != null && identical(host.morph, _morph)) host.morph = null;
  }
}

class RenderFushiMenuTriggerHost extends RenderProxyBox {
  FushiMenuTriggerMorph? _morph;
  final Set<FushiMenuTriggerRef> _refs = <FushiMenuTriggerRef>{};

  /// 挂上 / 摘下形变。同一按钮上一次收回还没播完又被打开时，新的直接接管。
  FushiMenuTriggerMorph? get morph => _morph;
  set morph(FushiMenuTriggerMorph? value) {
    if (identical(value, _morph)) return;
    if (attached) _morph?.removeListener(markNeedsPaint);
    _morph = value;
    if (attached) value?.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  /// 菜单锚点 [anchor] 对应的按钮外壳：与它大致重合（交并比 ≥ 0.6）的最外层
  /// 祖先宿主（玻璃胶囊里只有这一枚按钮时就是整枚胶囊），没有则取子树里第一个
  /// 重合的。列表行、输入框等没有宿主的锚点返回 null，菜单从零长出、不动锚点。
  static RenderFushiMenuTriggerHost? of(RenderObject? anchor) {
    if (anchor is! RenderBox || !anchor.attached || !anchor.hasSize) {
      return null;
    }
    RenderFushiMenuTriggerHost? found;
    for (RenderObject? node = anchor; node != null; node = node.parent) {
      if (node is! RenderBox || !node.hasSize) continue;
      if (_overlap(node.size, anchor.size) < 0.4) break;
      if (node is RenderFushiMenuTriggerHost &&
          _coincides(inner: anchor, outer: node)) {
        found = node;
      }
    }
    if (found != null) return found;
    void visit(RenderObject node) {
      if (found != null) return;
      if (node is RenderFushiMenuTriggerHost &&
          node.hasSize &&
          _coincides(inner: node, outer: anchor)) {
        found = node;
        return;
      }
      node.visitChildren(visit);
    }

    anchor.visitChildren(visit);
    return found;
  }

  static double _overlap(Size a, Size b) {
    final double areaA = a.width * a.height;
    final double areaB = b.width * b.height;
    if (areaA <= 0 || areaB <= 0) return 0;
    return areaA < areaB ? areaA / areaB : areaB / areaA;
  }

  static bool _coincides({required RenderBox inner, required RenderBox outer}) {
    final Rect rect = MatrixUtils.transformRect(
      inner.getTransformTo(outer),
      Offset.zero & inner.size,
    );
    return fushiRectOverlap(rect, Offset.zero & outer.size) >= 0.6;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _morph?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _morph?.removeListener(markNeedsPaint);
    super.detach();
  }

  /// 按钮可能先于菜单销毁：清掉所有持有（监听已在 [detach] 摘掉）。
  @override
  void dispose() {
    for (final FushiMenuTriggerRef ref in _refs) {
      ref._host = null;
    }
    _refs.clear();
    _morph = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final FushiMenuTriggerMorph? morph = _morph;
    if (morph == null) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final ({double dy, double scaleX, double scaleY})? frame = morph.frameFor(
      size,
    );
    if (frame == null) {
      layer = null;
      return;
    }
    final Offset center = size.center(Offset.zero);
    final Matrix4 transform = Matrix4.identity()
      ..translateByDouble(center.dx, center.dy + frame.dy, 0, 1)
      ..scaleByDouble(frame.scaleX, frame.scaleY, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
    layer = context.pushTransform(
      needsCompositing,
      offset,
      transform,
      super.paint,
      oldLayer: layer is TransformLayer ? layer as TransformLayer? : null,
    );
  }
}

/// 两块矩形的交并比（0 = 不相交，1 = 完全重合）。
double fushiRectOverlap(Rect a, Rect b) {
  final Rect hit = a.intersect(b);
  if (hit.width <= 0 || hit.height <= 0) return 0;
  final double shared = hit.width * hit.height;
  final double total = a.width * a.height + b.width * b.height - shared;
  return total <= 0 ? 0 : shared / total;
}
