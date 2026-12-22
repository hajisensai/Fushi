import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/foundation/fushi_palette.dart';

/// 库的唯一主题入口。app 在根上放一个，把自己的配色与墨水屏判定接进来。
class FushiUiTheme extends InheritedWidget {
  const FushiUiTheme({
    super.key,
    required this.palette,
    this.quiet = false,
    required super.child,
  });

  final FushiPalette palette;

  /// 安静模式：没有回弹、没有光影，只剩描边。墨水屏必开。
  final bool quiet;

  static FushiUiTheme? _maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FushiUiTheme>();

  static FushiPalette paletteOf(BuildContext context) =>
      _maybeOf(context)?.palette ??
      (MediaQuery.platformBrightnessOf(context) == Brightness.dark
          ? FushiPalette.deep
          : FushiPalette.shallows);

  /// 是否只画描边、不画光影。
  static bool flatOf(BuildContext context) => _maybeOf(context)?.quiet ?? false;

  /// 是否不要回弹：安静模式，或系统开了「减弱动态效果」。
  static bool stillOf(BuildContext context) =>
      flatOf(context) || MediaQuery.disableAnimationsOf(context);

  @override
  bool updateShouldNotify(FushiUiTheme oldWidget) =>
      palette != oldWidget.palette || quiet != oldWidget.quiet;
}

/// 圆角只有这三级加胶囊，全部是连续曲率。里层圆角 = 外层圆角 − 间距。
abstract final class FushiRadii {
  static const double small = 6;
  static const double medium = 14;
  static const double large = 26;

  static double inner(double outer, double gap) =>
      outer - gap < 0 ? 0 : outer - gap;
}
