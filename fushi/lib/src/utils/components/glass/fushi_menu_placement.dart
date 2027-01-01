import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassAnchorPlacement;

/// 菜单 / 下拉 / 弹层放在触发器哪一侧（用户 2026-12-29「全局都不应该挡住的」）。
///
/// 全 app 唯一一处规则，两套设计系统与墨水屏共用：
/// - 先试下方，再试上方，与触发器隔 [kFushiMenuGap]；
/// - 上下都放不下整张时放到左右；
/// - 左右也没有地方，就在较宽裕的一侧限高、里面滚动。
///
/// 长列表（下拉）上下有一侧还算宽裕（[_kRoomyHeight]）就留在那一侧滚动；卡片的条目菜单
/// 要一眼看全，传 `preferWhole`：只要左右摆得下就整张放到侧面（BUG-7044）。
///
/// **任何情况都不盖住触发器**，也不为了多露几行而平移过去压住它。

/// 菜单与触发器之间的间距。
const double kFushiMenuGap = 8;

/// 尺寸 ≤ 这个值的锚视为「点」（右键 / 长按位置）：不留间距，菜单的角落在点上。
const double kFushiMenuPointExtent = 2;

/// 上下较宽裕的一侧至少有这么高时，长菜单宁可留在那一侧滚动，不放到侧面。
const double _kRoomyHeight = 320;

/// 算出 [size] 的面板相对 [trigger] 的位置，收在 [bounds]（去掉安全区与留白的屏幕）
/// 之内。三个矩形同一坐标系。[region] 是触发器所在的工具条（[FushiMenuClearance]），
/// 上下展开时整条让开。
GlassAnchorPlacement fushiMenuPlacement({
  required Rect trigger,
  required Size size,
  required Rect bounds,
  Rect? region,
  bool preferWhole = false,
}) {
  final bool point =
      trigger.width <= kFushiMenuPointExtent &&
      trigger.height <= kFushiMenuPointExtent;
  final double gap = point ? 0 : kFushiMenuGap;
  // 竖着的工具条（侧栏）整条让开就没有地方了，只让开按钮。
  final Rect clear = region == null || region.height > trigger.height * 2.5
      ? trigger
      : Rect.fromLTRB(
          trigger.left,
          math.min(trigger.top, region.top),
          trigger.right,
          math.max(trigger.bottom, region.bottom),
        );
  final double below = math.max(0, bounds.bottom - clear.bottom - gap);
  final double above = math.max(0, clear.top - gap - bounds.top);
  final double left = trigger.left - gap - bounds.left;
  final double right = bounds.right - trigger.right - gap;

  final bool fitsBelow = size.height <= below;
  final bool fitsAbove = size.height <= above;
  if (!fitsBelow &&
      !fitsAbove &&
      math.max(left, right) >= size.width &&
      (point || preferWhole || math.max(below, above) < _kRoomyHeight)) {
    final bool toRight = right >= size.width;
    final double top = trigger.top.clamp(
      bounds.top,
      math.max(bounds.top, bounds.bottom - size.height),
    );
    return GlassAnchorPlacement(
      edge:
          Offset(toRight ? trigger.right + gap : trigger.left - gap, top) &
          Size.zero,
      alignment: toRight ? Alignment.topLeft : Alignment.topRight,
      maxHeight: bounds.height,
      axis: Axis.horizontal,
    );
  }

  final bool down = fitsBelow || (!fitsAbove && below >= above);
  return GlassAnchorPlacement(
    edge: Rect.fromLTWH(
      trigger.left,
      down ? clear.bottom + gap : clear.top - gap,
      trigger.width,
      0,
    ),
    alignment: Alignment(
      _alignX(trigger, size, bounds, point: point),
      down ? -1 : 1,
    ),
    maxHeight: down ? below : above,
  );
}

/// 横向：靠屏幕一侧的触发器与菜单同侧边对齐，居中一带的居中；越界由画菜单的一方
/// 平移回来。
double _alignX(Rect trigger, Size size, Rect bounds, {required bool point}) {
  if (point) return trigger.left + size.width <= bounds.right ? -1 : 1;
  final double at = (trigger.center.dx - bounds.left) / bounds.width;
  if (at >= 0.35 && at <= 0.65) return 0;
  return at > 0.5 ? 1 : -1;
}

/// 不走库弹层时（墨水屏）把面板摆到触发器旁边，规则同 [fushiMenuPlacement]。
class FushiMenuPlacementLayout extends SingleChildLayoutDelegate {
  const FushiMenuPlacementLayout({
    required this.trigger,
    required this.width,
    required this.padding,
    this.region,
    this.preferWhole = false,
  });

  final Rect trigger;
  final double width;

  /// 安全区加屏幕留白。
  final EdgeInsets padding;
  final Rect? region;

  /// 见 [fushiMenuPlacement]：上下摆不全就整张放到侧面，不留在上下滚动。
  final bool preferWhole;

  Rect _bounds(Size size) => padding.deflateRect(Offset.zero & size);

  GlassAnchorPlacement _place(Size size, double height) => fushiMenuPlacement(
    trigger: trigger,
    size: Size(width, height),
    bounds: _bounds(size),
    region: region,
    preferWhole: preferWhole,
  );

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        minWidth: width,
        maxWidth: width,
        // 面板自己会滚动：先按「内容再长也放得下」的那一侧限高。
        maxHeight: _place(constraints.biggest, double.infinity).maxHeight,
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final GlassAnchorPlacement placed = _place(size, childSize.height);
    final Rect bounds = _bounds(size);
    final Rect edge = placed.edge;
    final double x =
        edge.left + (placed.alignment.x + 1) / 2 * (edge.width - width);
    return Offset(
      x.clamp(bounds.left, math.max(bounds.left, bounds.right - width)),
      edge.top - (placed.alignment.y > 0 ? childSize.height : 0),
    );
  }

  @override
  bool shouldRelayout(FushiMenuPlacementLayout oldDelegate) =>
      trigger != oldDelegate.trigger ||
      width != oldDelegate.width ||
      padding != oldDelegate.padding ||
      region != oldDelegate.region ||
      preferWhole != oldDelegate.preferWhole;
}

/// 标出一条工具条 / 播放条：里面的按钮弹出菜单时，菜单让开整条，不压在条身上。
class FushiMenuClearance extends SingleChildRenderObjectWidget {
  const FushiMenuClearance({required Widget super.child, super.key});

  /// [context] 所在的那一条；不在任何一条里时为 null。
  static RenderBox? of(BuildContext context) =>
      context.findAncestorRenderObjectOfType<_RenderFushiMenuClearance>();

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFushiMenuClearance();
}

class _RenderFushiMenuClearance extends RenderProxyBox {}

/// [box] 在 [space] 坐标系里的矩形；任一方已卸载或还没排好时为 null。
Rect? fushiMenuRectIn(RenderBox? box, RenderObject? space) {
  if (box == null || !box.attached || !box.hasSize) return null;
  if (space == null || !space.attached) return null;
  return MatrixUtils.transformRect(
    box.getTransformTo(space),
    Offset.zero & box.size,
  );
}
