import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// 替子树回答固有尺寸（intrinsic）与 dry layout 的透传盒。
///
/// 为什么要有：[LayoutBuilder] 按父约束决定子树，**不支持固有尺寸查询**（debug
/// 断言「LayoutBuilder does not support returning intrinsic dimensions」，release
/// 恒答 0）。而 [AlertDialog]（因而 FushiAlertDialog 的两套设计系统）把正文包在
/// [IntrinsicWidth] 里量宽，[Column] 量交叉轴时还会问每个非弹性子节点的固有高度。
/// 会进对话框正文的公共控件只要内部有一层 LayoutBuilder，对话框就布局失败
/// （BUG-6355 / BUG-3501 / BUG-4285 / BUG-4642 同一类）。
///
/// 做法：控件在 build 期就能算出自己的「自然尺寸」（文字估宽、控件固定高等），
/// 用本组件把它们交给固有尺寸查询；布局 / 绘制 / 命中原样交给子树，查询**不再
/// 往下问**，因此永远碰不到下面的 LayoutBuilder。
///
/// - [width]：最大固有宽（无界宽下的自然宽）；
/// - [minWidth]：最小固有宽，null 时等于 [width]（能滚动 / 能收缩的控件给更小值）；
/// - [height]：固有高（min 与 max 同值）；
/// - [fillsBoundedWidth]：dry layout 在有界宽下是否撑满（滑条、撑满的分段）；
/// - [answersDryLayout]：false 时 dry layout 仍交给子树（高度随布局变化、估值
///   不足以当 dry layout 的控件，例如会自动堆叠的设置行）。
///
/// 与设计系统无关：只回答尺寸查询，不画任何东西。
class FushiIntrinsicSize extends SingleChildRenderObjectWidget {
  const FushiIntrinsicSize({
    super.key,
    required this.width,
    this.minWidth,
    required this.height,
    this.fillsBoundedWidth = false,
    this.answersDryLayout = true,
    required super.child,
  });

  final double width;
  final double? minWidth;
  final double height;
  final bool fillsBoundedWidth;
  final bool answersDryLayout;

  @override
  RenderFushiIntrinsicSize createRenderObject(BuildContext context) =>
      RenderFushiIntrinsicSize(
        width: width,
        minWidth: minWidth,
        height: height,
        fillsBoundedWidth: fillsBoundedWidth,
        answersDryLayout: answersDryLayout,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderFushiIntrinsicSize renderObject,
  ) {
    renderObject
      ..intrinsicWidth = width
      ..minIntrinsicWidth = minWidth
      ..intrinsicHeight = height
      ..fillsBoundedWidth = fillsBoundedWidth
      ..answersDryLayout = answersDryLayout;
  }
}

/// [FushiIntrinsicSize] 的渲染对象。
class RenderFushiIntrinsicSize extends RenderProxyBox {
  RenderFushiIntrinsicSize({
    required double width,
    required double? minWidth,
    required double height,
    required bool fillsBoundedWidth,
    required bool answersDryLayout,
  }) : _width = width,
       _minWidth = minWidth,
       _height = height,
       _fillsBoundedWidth = fillsBoundedWidth,
       _answersDryLayout = answersDryLayout;

  double _width;
  set intrinsicWidth(double value) {
    if (value == _width) return;
    _width = value;
    markNeedsLayout();
  }

  double? _minWidth;
  set minIntrinsicWidth(double? value) {
    if (value == _minWidth) return;
    _minWidth = value;
    markNeedsLayout();
  }

  double _height;
  set intrinsicHeight(double value) {
    if (value == _height) return;
    _height = value;
    markNeedsLayout();
  }

  bool _fillsBoundedWidth;
  set fillsBoundedWidth(bool value) {
    if (value == _fillsBoundedWidth) return;
    _fillsBoundedWidth = value;
    markNeedsLayout();
  }

  bool _answersDryLayout;
  set answersDryLayout(bool value) {
    if (value == _answersDryLayout) return;
    _answersDryLayout = value;
    markNeedsLayout();
  }

  double get _maxWidth {
    final double? min = _minWidth;
    return min != null && min > _width ? min : _width;
  }

  @override
  double computeMinIntrinsicWidth(double height) => _minWidth ?? _width;

  @override
  double computeMaxIntrinsicWidth(double height) => _maxWidth;

  @override
  double computeMinIntrinsicHeight(double width) => _height;

  @override
  double computeMaxIntrinsicHeight(double width) => _height;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    if (!_answersDryLayout) return super.computeDryLayout(constraints);
    final double width = _fillsBoundedWidth && constraints.hasBoundedWidth
        ? constraints.maxWidth
        : _maxWidth;
    return constraints.constrain(Size(width, _height));
  }
}
