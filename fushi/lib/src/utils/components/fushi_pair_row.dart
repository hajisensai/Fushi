import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 两个子控件：放得下就同一行，放不下就上下两行。纯布局，与设计系统无关。
///
/// - 默认：[leading] 吃满剩余宽、[trailing] 按自己的宽度靠尾（等价于
///   `Row(Expanded(leading), trailing)`）；剩余宽不够 [leading] 可读时改两行。
/// - [FushiPairRow.equal]：两个等宽并排；任一个的固有宽超过一半时改两行、各自撑满。
class FushiPairRow extends MultiChildRenderObjectWidget {
  FushiPairRow({
    required this.gap,
    required Widget leading,
    required Widget trailing,
    super.key,
  }) : equal = false,
       super(children: <Widget>[leading, trailing]);

  FushiPairRow.equal({
    required this.gap,
    required Widget leading,
    required Widget trailing,
    super.key,
  }) : equal = true,
       super(children: <Widget>[leading, trailing]);

  final double gap;
  final bool equal;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderFushiPairRow(
    gap: gap,
    equal: equal,
    textDirection: Directionality.of(context),
  );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderFushiPairRow renderObject,
  ) {
    renderObject
      ..gap = gap
      ..equal = equal
      ..textDirection = Directionality.of(context);
  }
}

class _PairParentData extends ContainerBoxParentData<RenderBox> {}

/// [FushiPairRow] 的渲染对象。
class RenderFushiPairRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _PairParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _PairParentData> {
  RenderFushiPairRow({
    required double gap,
    required bool equal,
    required TextDirection textDirection,
  }) : _gap = gap,
       _equal = equal,
       _textDirection = textDirection;

  /// 默认形态里 leading 至少要留的宽度：行宽的 35%，封顶 140。
  static double _minLeadingRoom(double width) => math.min(width * 0.35, 140);

  double _gap;
  set gap(double value) {
    if (_gap == value) return;
    _gap = value;
    markNeedsLayout();
  }

  bool _equal;
  set equal(bool value) {
    if (_equal == value) return;
    _equal = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  RenderBox get _leading => firstChild!;
  RenderBox get _trailing => lastChild!;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _PairParentData) {
      child.parentData = _PairParentData();
    }
  }

  @override
  double computeMinIntrinsicWidth(double height) => math.max(
    _leading.getMinIntrinsicWidth(height),
    _trailing.getMinIntrinsicWidth(height),
  );

  @override
  double computeMaxIntrinsicWidth(double height) {
    final double leading = _leading.getMaxIntrinsicWidth(height);
    final double trailing = _trailing.getMaxIntrinsicWidth(height);
    return _gap +
        (_equal ? 2 * math.max(leading, trailing) : leading + trailing);
  }

  double _intrinsicHeight(
    double width,
    double Function(RenderBox child, double width) heightOf,
  ) {
    if (!width.isFinite) {
      return math.max(heightOf(_leading, width), heightOf(_trailing, width));
    }
    final (double, double)? widths = _rowWidths(
      width,
      () => math.min(width, _trailing.getMaxIntrinsicWidth(double.infinity)),
    );
    return widths == null
        ? heightOf(_leading, width) + _gap + heightOf(_trailing, width)
        : math.max(
            heightOf(_leading, widths.$1),
            heightOf(_trailing, widths.$2),
          );
  }

  @override
  double computeMinIntrinsicHeight(double width) => _intrinsicHeight(
    width,
    (RenderBox child, double width) => child.getMinIntrinsicHeight(width),
  );

  @override
  double computeMaxIntrinsicHeight(double width) => _intrinsicHeight(
    width,
    (RenderBox child, double width) => child.getMaxIntrinsicHeight(width),
  );

  /// 同一行时两边各多宽；null = 放不下，改两行。
  (double, double)? _rowWidths(double width, double Function() trailingWidth) {
    if (_equal) {
      final double half = (width - _gap) / 2;
      final bool fits =
          _leading.getMaxIntrinsicWidth(double.infinity) <= half &&
          _trailing.getMaxIntrinsicWidth(double.infinity) <= half;
      return fits ? (half, half) : null;
    }
    final double trailing = trailingWidth();
    final double remaining = width - trailing - _gap;
    return remaining >= _minLeadingRoom(width) ? (remaining, trailing) : null;
  }

  ({Size size, Offset leading, Offset trailing}) _computeLayout(
    BoxConstraints constraints,
    ChildLayouter layoutChild,
  ) {
    final bool rtl = _textDirection == TextDirection.rtl;
    ({Size size, Offset leading, Offset trailing}) row(
      double width,
      Size leading,
      Size trailing,
    ) {
      final double height = math.max(leading.height, trailing.height);
      return (
        size: constraints.constrain(Size(width, height)),
        leading: Offset(
          rtl ? width - leading.width : 0,
          (height - leading.height) / 2,
        ),
        trailing: Offset(
          rtl ? 0 : width - trailing.width,
          (height - trailing.height) / 2,
        ),
      );
    }

    if (!constraints.hasBoundedWidth) {
      final Size leading = layoutChild(_leading, const BoxConstraints());
      final Size trailing = layoutChild(_trailing, const BoxConstraints());
      return row(leading.width + _gap + trailing.width, leading, trailing);
    }

    final double width = constraints.maxWidth;
    Size? trailing;
    final (double, double)? widths = _rowWidths(width, () {
      trailing = layoutChild(_trailing, BoxConstraints(maxWidth: width));
      return trailing!.width;
    });
    if (widths != null) {
      final Size leading = layoutChild(
        _leading,
        BoxConstraints.tightFor(width: widths.$1),
      );
      trailing ??= layoutChild(
        _trailing,
        BoxConstraints.tightFor(width: widths.$2),
      );
      return row(width, leading, trailing!);
    }

    final BoxConstraints lineConstraints = _equal
        ? BoxConstraints.tightFor(width: width)
        : BoxConstraints(maxWidth: width);
    final Size leading = layoutChild(_leading, lineConstraints);
    trailing ??= layoutChild(_trailing, lineConstraints);
    return (
      size: constraints.constrain(
        Size(width, leading.height + _gap + trailing!.height),
      ),
      leading: Offset(rtl ? width - leading.width : 0, 0),
      trailing: Offset(
        rtl ? 0 : width - trailing!.width,
        leading.height + _gap,
      ),
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _computeLayout(constraints, ChildLayoutHelper.dryLayoutChild).size;

  @override
  void performLayout() {
    final ({Size size, Offset leading, Offset trailing}) result =
        _computeLayout(constraints, ChildLayoutHelper.layoutChild);
    size = result.size;
    (_leading.parentData! as _PairParentData).offset = result.leading;
    (_trailing.parentData! as _PairParentData).offset = result.trailing;
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
