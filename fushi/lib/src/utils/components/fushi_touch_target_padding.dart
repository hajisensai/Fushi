import 'dart:math' as math;

import 'package:flutter/rendering.dart'
    show BoxHitTestResult, BoxParentData, RenderShiftedBox;
import 'package:fushi/src/utils/components/fushi_icon_button.dart'
    show FushiTouchTargetBand;
import 'package:material_ui/material_ui.dart';

/// 触控平台（[ThemeData.materialTapTargetSize] 为 padded，即 Android / iOS）上把
/// [child] 的**实际命中与语义区域**撑到至少 [minHeight]×[minWidth]，外观尺寸不变：
/// 子组件按原尺寸居中，四周让出的空白里的触点转发到子组件最近的边上（文本框
/// 落点只沿出界的那一维收进边界，横向位置照旧）；外包一层语义容器，子组件
/// 未单独成节点的语义（文本框的点按 / 聚焦）合并进这枚至少 48 的节点。
/// 桌面精确指针（shrinkWrap）直接返回 [child]。父级给的是更紧的约束时让位于
/// 父级，不溢出（HBK-AUDIT-020）。
class FushiTouchTargetPadding extends StatelessWidget {
  const FushiTouchTargetPadding({
    super.key,
    required this.child,
    this.minHeight = kMinInteractiveDimension,
    this.minWidth = 0,
  });

  final Widget child;
  final double minHeight;
  final double minWidth;

  @override
  Widget build(BuildContext context) {
    if (Theme.of(context).materialTapTargetSize !=
        MaterialTapTargetSize.padded) {
      return child;
    }
    return Semantics(
      container: true,
      child: _FushiTouchTargetBox(
        minSize: Size(minWidth, minHeight),
        // 让出的边距里的触点会转发进 [child]：里面的紧凑动作钮据此把命中 /
        // 语义区域竖向撑满这条带（[FushiIconButton.padTouchTarget]）。
        child: FushiTouchTargetBand(height: minHeight, child: child),
      ),
    );
  }
}

class _FushiTouchTargetBox extends SingleChildRenderObjectWidget {
  const _FushiTouchTargetBox({required this.minSize, required Widget child})
    : super(child: child);

  final Size minSize;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFushiTouchTargetBox(minSize);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFushiTouchTargetBox renderObject,
  ) {
    renderObject.minSize = minSize;
  }
}

class _RenderFushiTouchTargetBox extends RenderShiftedBox {
  _RenderFushiTouchTargetBox(this._minSize) : super(null);

  /// 夹回子组件时离右 / 下边界留的距离（逻辑 px），让夹出的点落在开区间内。
  static const double _kEdgeInset = 0.5;

  Size _minSize;
  set minSize(Size value) {
    if (_minSize == value) return;
    _minSize = value;
    markNeedsLayout();
  }

  // 只放开高度下限：宽度约束原样交给子组件（工具条 / 整行搜索框靠父级的
  // 紧宽度撑满，放成松约束会改变它们的横向布局）。
  BoxConstraints _childConstraints(BoxConstraints constraints) =>
      constraints.copyWith(minHeight: 0);

  Size _sizeFor(BoxConstraints constraints, Size childSize) =>
      constraints.constrain(
        Size(
          math.max(childSize.width, _minSize.width),
          math.max(childSize.height, _minSize.height),
        ),
      );

  @override
  double computeMinIntrinsicWidth(double height) =>
      math.max(super.computeMinIntrinsicWidth(height), _minSize.width);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      math.max(super.computeMaxIntrinsicWidth(height), _minSize.width);

  @override
  double computeMinIntrinsicHeight(double width) =>
      math.max(super.computeMinIntrinsicHeight(width), _minSize.height);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      math.max(super.computeMaxIntrinsicHeight(width), _minSize.height);

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null) return constraints.smallest;
    return _sizeFor(
      constraints,
      child.getDryLayout(_childConstraints(constraints)),
    );
  }

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_childConstraints(constraints), parentUsesSize: true);
    size = _sizeFor(constraints, child.size);
    final BoxParentData parentData = child.parentData! as BoxParentData;
    parentData.offset = Alignment.center.alongOffset(
      Offset(size.width - child.size.width, size.height - child.size.height),
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (super.hitTest(result, position: position)) return true;
    final RenderBox? child = this.child;
    if (child == null || !size.contains(position)) return false;
    // 落在让出的边距里：沿出界的那一维把触点收进子组件边界，其余照旧。
    final Offset childOffset = (child.parentData! as BoxParentData).offset;
    final Offset local = position - childOffset;
    // 上限要收进开区间：[Size.contains] 不含右 / 下边界，夹到恰好等于宽 / 高
    // 的点不算命中，下沿那半截让出的边距就点不到（Codex 第五轮）。
    final Offset clamped = Offset(
      local.dx.clamp(0.0, math.max(0.0, child.size.width - _kEdgeInset)),
      local.dy.clamp(0.0, math.max(0.0, child.size.height - _kEdgeInset)),
    );
    final Offset shift = clamped - local;
    return result.addWithRawTransform(
      transform: Matrix4.translationValues(
        shift.dx - childOffset.dx,
        shift.dy - childOffset.dy,
        0,
      ),
      position: position,
      hitTest: (BoxHitTestResult result, Offset transformed) =>
          child.hitTest(result, position: transformed),
    );
  }
}
