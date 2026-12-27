import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

/// 触感反馈的唯一出口（2026-10 交互重做）。
///
/// 只在手机平台（Android / iOS）发：桌面没有马达，鼠标点击再「震」一下也没有
/// 意义。墨水屏阅读器多是带马达的 Android 设备，触感反而是墨水屏下唯一不刷屏
/// 的即时反馈，所以**不**随 eink 关闭。
///
/// 只放「选择发生了变化」这一类语义：切换底栏目的地、分段按钮换段。普通点击
/// 已经由 `InkWell` 的 `Feedback.forTap` 负责，不重复。
void fushiSelectionHaptic(BuildContext context) {
  switch (Theme.of(context).platform) {
    case TargetPlatform.android:
    case TargetPlatform.iOS:
      HapticFeedback.selectionClick();
    case TargetPlatform.fuchsia:
    case TargetPlatform.linux:
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
      break;
  }
}

/// 遥控按键的短促触感：手机字幕遥控器上按下即在另一台设备生效的按钮（播放 /
/// 上下句 / 选集…），以及「电脑已执行」的确认（字幕应用、视频关闭）。手机当
/// 实体遥控器用时眼睛多半在电脑屏幕上，靠这一下确认按到了。平台门同上。
void fushiRemoteActionHaptic(BuildContext context) {
  switch (Theme.of(context).platform) {
    case TargetPlatform.android:
    case TargetPlatform.iOS:
      HapticFeedback.lightImpact();
    case TargetPlatform.fuchsia:
    case TargetPlatform.linux:
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
      break;
  }
}

/// 「拎起」一类的轻触感：长按底栏把选中指示器拎起来拖动时发一次。与
/// [fushiSelectionHaptic] 同一个平台门（只在手机上发）。
void fushiLiftHaptic(BuildContext context) {
  switch (Theme.of(context).platform) {
    case TargetPlatform.android:
    case TargetPlatform.iOS:
      HapticFeedback.lightImpact();
    case TargetPlatform.fuchsia:
    case TargetPlatform.linux:
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
      break;
  }
}

/// 按住按钮把菜单拉开的触感：手指还按着、菜单已经展开，用比 [fushiLiftHaptic]
/// 重一档的一下告诉用户「现在可以滑去选了」。平台门同上。
void fushiMenuOpenHaptic(BuildContext context) {
  switch (Theme.of(context).platform) {
    case TargetPlatform.android:
    case TargetPlatform.iOS:
      HapticFeedback.mediumImpact();
    case TargetPlatform.fuchsia:
    case TargetPlatform.linux:
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
      break;
  }
}
