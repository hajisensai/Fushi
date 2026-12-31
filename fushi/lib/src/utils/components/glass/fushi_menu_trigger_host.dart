import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 标出一枚按钮的整块外观（玻璃圆钮、只装一枚按钮的胶囊），与设计系统无关、不画任何
/// 东西。调用方给的锚点常常只是里面的图标；菜单打开时经 [of] 找到这块外壳，把整枚
/// 按钮让开，而不是只让开图标。
class FushiMenuTriggerHost extends SingleChildRenderObjectWidget {
  const FushiMenuTriggerHost({required Widget super.child, super.key});

  static RenderBox? of(RenderObject? anchor) =>
      RenderFushiMenuTriggerHost.of(anchor);

  @override
  RenderFushiMenuTriggerHost createRenderObject(BuildContext context) =>
      RenderFushiMenuTriggerHost();
}

class RenderFushiMenuTriggerHost extends RenderProxyBox {
  /// 菜单锚点 [anchor] 对应的按钮外壳：与它大致重合（交并比 ≥ 0.6）的最外层
  /// 祖先宿主（玻璃胶囊里只有这一枚按钮时就是整枚胶囊），没有则取子树里第一个
  /// 重合的。列表行、输入框等没有宿主的锚点返回 null，菜单只让开锚点自己。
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
}

/// 两块矩形的交并比（0 = 不相交，1 = 完全重合）。
double fushiRectOverlap(Rect a, Rect b) {
  final Rect hit = a.intersect(b);
  if (hit.width <= 0 || hit.height <= 0) return 0;
  final double shared = hit.width * hit.height;
  final double total = a.width * a.height + b.width * b.height - shared;
  return total <= 0 ? 0 : shared / total;
}
