import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 替设置行 / 表单行里的 LayoutBuilder 回答 intrinsic 尺寸（BUG-3501）：对话框把
/// 正文包在 `IntrinsicWidth` 里，行族里凡按可用宽换排法的都要套它。
///
/// 布局 / 绘制 / 命中全部原样交给子树；只有 intrinsic 查询不往下问（往下问就撞上
/// LayoutBuilder：release 答 0、debug 抛「LayoutBuilder does not support returning
/// intrinsic dimensions」）。
class FushiRowIntrinsics extends SingleChildRenderObjectWidget {
  const FushiRowIntrinsics({
    required this.minWidth,
    required this.maxWidth,
    required this.height,
    required super.child,
    super.key,
  });

  final double minWidth;
  final double maxWidth;
  final double height;

  @override
  _RenderFushiRowIntrinsics createRenderObject(BuildContext context) =>
      _RenderFushiRowIntrinsics(
        minWidth: minWidth,
        maxWidth: maxWidth,
        height: height,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFushiRowIntrinsics renderObject,
  ) {
    renderObject
      ..minWidth = minWidth
      ..maxWidth = maxWidth
      ..height = height;
  }
}

class _RenderFushiRowIntrinsics extends RenderProxyBox {
  _RenderFushiRowIntrinsics({
    required double minWidth,
    required double maxWidth,
    required double height,
  }) : _minWidth = minWidth,
       _maxWidth = maxWidth,
       _height = height;

  double _minWidth;
  set minWidth(double v) {
    if (v == _minWidth) return;
    _minWidth = v;
    markNeedsLayout();
  }

  double _maxWidth;
  set maxWidth(double v) {
    if (v == _maxWidth) return;
    _maxWidth = v;
    markNeedsLayout();
  }

  double _height;
  set height(double v) {
    if (v == _height) return;
    _height = v;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicWidth(double height) => _minWidth;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _maxWidth < _minWidth ? _minWidth : _maxWidth;

  @override
  double computeMinIntrinsicHeight(double width) => _height;

  @override
  double computeMaxIntrinsicHeight(double width) => _height;
}
