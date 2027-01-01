import 'package:flutter/foundation.dart' show Key;

/// `LibrarySectionTabs` 的一段：值 + 用户可读标签。
class LibrarySectionTab<T> {
  const LibrarySectionTab({
    required this.value,
    required this.label,
    this.labelKey,
    this.orderId,
    this.badge = 0,
    this.badgeLabel,
  });

  final T value;
  final String label;

  /// 用户自定义顺序里这一段的稳定身份（见 `LibrarySectionTabs.orderKey`）。值
  /// 会随状态变的段（如「在线源」组页签的值是组内上次停留的分区）必须给；
  /// null = 用 `value.toString()`。
  final String? orderId;

  /// 挂在这一段文字上的稳定 key（测试 / 焦点驱动按 id 命中某段，不依赖文案）；
  /// null 不挂。
  final Key? labelKey;

  /// 角标数字（「浏览」的下载：未完成任务数）；0 不画。
  final int badge;

  /// 角标的完整读法（「4 个未完成任务」），只进语义；null = 只念数字。
  final String? badgeLabel;

  /// 角标上的字：超过 99 写「99+」。
  String get badgeText => badge > 99 ? '99+' : '$badge';

  /// 画不出独立角标的控件（Apple 分段、M3 TabBar）用的文案：数字跟在标签后面。
  String get labelWithBadge => badge > 0 ? '$label $badgeText' : label;
}
