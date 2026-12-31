import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:fushi/src/utils/misc/system_overlay_style.dart';
import 'package:material_ui/material_ui.dart';

/// 页面声明状态栏下面垫的是什么颜色，状态栏图标取能看清的深浅；[background] 为 null
/// = 不表态，跟 app 主题。纯声明、零布局、不画东西，与设计系统无关。
///
/// 页面不要自己调 `SystemChrome.setSystemUIOverlayStyle`：根部的 [AnnotatedRegion]
/// 按 app 主题逐帧下发，一次性设置下一帧就被盖掉——浅色主题下的黑底页面于是是深色
/// 图标压黑底。状态栏样式由框架从图层树上状态栏那一点取，这里只在那一条上标注，
/// 导航栏仍归根部。
class FushiStatusBarColorScope extends StatelessWidget {
  const FushiStatusBarColorScope({
    required this.background,
    required this.child,
    super.key,
  });

  final Color? background;
  final Widget child;

  @override
  Widget build(BuildContext context) => _StatusBarStyleRegion(
    background: background,
    height: MediaQuery.maybeViewPaddingOf(context)?.top ?? 0,
    child: child,
  );
}

/// 在本页顶端 [height]（状态栏）那一条上标注与 [background] 匹配的图标深浅。
///
/// 不用 [AnnotatedRegion]：它没有「此刻不标注」的取值，按状态增删它会重挂整页。
class _StatusBarStyleRegion extends SingleChildRenderObjectWidget {
  const _StatusBarStyleRegion({
    required this.background,
    required this.height,
    required super.child,
  });

  final Color? background;
  final double height;

  SystemUiOverlayStyle? get _style {
    final Color? color = background;
    return color == null
        ? null
        : fushiSystemOverlayStyle(ThemeData.estimateBrightnessForColor(color));
  }

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderStatusBarStyleRegion(style: _style, height: height);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderStatusBarStyleRegion renderObject,
  ) {
    renderObject
      ..style = _style
      ..height = height;
  }
}

class _RenderStatusBarStyleRegion extends RenderProxyBox {
  _RenderStatusBarStyleRegion({
    required SystemUiOverlayStyle? style,
    required double height,
  }) : _style = style,
       _height = height;

  SystemUiOverlayStyle? _style;
  set style(SystemUiOverlayStyle? value) {
    if (value == _style) return;
    _style = value;
    markNeedsPaint();
  }

  double _height;
  set height(double value) {
    if (value == _height) return;
    _height = value;
    markNeedsPaint();
  }

  final LayerHandle<AnnotatedRegionLayer<SystemUiOverlayStyle>> _region =
      LayerHandle<AnnotatedRegionLayer<SystemUiOverlayStyle>>();

  // 恒定，不随 [style] 变：合成位一变，子树的重绘边界要整体重排。
  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    final SystemUiOverlayStyle? style = _style;
    if (style == null || _height <= 0) {
      _region.layer = null;
      super.paint(context, offset);
      return;
    }
    final AnnotatedRegionLayer<SystemUiOverlayStyle> layer =
        AnnotatedRegionLayer<SystemUiOverlayStyle>(
          style,
          size: Size(size.width, _height),
          offset: offset,
        );
    _region.layer = layer;
    context.pushLayer(layer, super.paint, offset);
  }

  @override
  void dispose() {
    _region.layer = null;
    super.dispose();
  }
}
