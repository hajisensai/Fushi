/// 按窗口宽度分的五档，不按设备分：桌面窗口拖窄了就是手机的样子。
/// 全库只有这四个分界值，页面不另写数字。
enum FushiWidthClass {
  /// 600 以下：导航在底部，单栏。
  compact(0),

  /// 600 到 839：导航在左侧、只有图标，单栏。
  medium(600),

  /// 840 到 1199：左侧图标，列表与详情并排。
  expanded(840),

  /// 1200 到 1599：左侧图标加文字，列表与详情并排。
  large(1200),

  /// 1600 以上：可以有第三栏，正文宽度不再增加。
  extraLarge(1600);

  const FushiWidthClass(this.minWidth);

  final double minWidth;

  static FushiWidthClass of(double width) =>
      values.lastWhere((FushiWidthClass c) => width >= c.minWidth);

  bool get hasSideNavigation => index >= medium.index;
  bool get hasNavigationLabels => index >= large.index;
  bool get hasTwoPanes => index >= expanded.index;
  bool get hasThreePanes => index >= extraLarge.index;
}
