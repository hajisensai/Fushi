import 'package:flutter/widgets.dart';

/// 按**屏幕方向**读滚动位置：倒序列表（`reverse: true`，像素 0 在底部）与正序列表
/// 用同一套「上 / 下」口径。
///
/// [ScrollMetrics.extentBefore] / `scrollDelta` / `maxScrollExtent` 说的是像素轴，倒序时
/// 与屏幕方向相反。「内容有没有滚到页头底下」「往下翻一屏」「End 到底」这类按屏幕方向
/// 说话的逻辑一律走这里，不直接用像素轴，否则在对话 / 日志类倒序列表上全是反的。
extension VisualScrollMetrics on ScrollMetrics {
  /// 屏幕上方还有多少内容（已滚进页头底下的长度）。
  double get extentAbove =>
      axisDirectionIsReversed(axisDirection) ? extentAfter : extentBefore;

  /// 屏幕方向的位移（向下 / 向右为正）与像素轴位移的互换。
  double flipToVisual(double delta) =>
      axisDirectionIsReversed(axisDirection) ? -delta : delta;
}
