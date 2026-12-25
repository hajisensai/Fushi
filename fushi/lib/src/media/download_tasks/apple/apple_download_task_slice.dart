import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassSwipeAction, GlassSwipeActions;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

/// 一条滑动动作（右滑暂停 / 继续、左滑删除）。
class AppleDownloadSwipeAction {
  const AppleDownloadSwipeAction({
    required this.icon,
    required this.label,
    required this.onTriggered,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTriggered;
  final bool destructive;
}

/// 分组切片：分组里的一行（公共 [FushiGroupedListItem]：组首尾圆角 + 行间分隔线），
/// 外加左右滑动作——[leading]（从起始边拉出，暂停 / 继续）与 [trailing]（从结束边
/// 拉出，删除）。滑动是库的 [GlassSwipeActions]：滑一点停住露出圆钮、点按执行，
/// 一滑到底直接执行。读屏经 [CustomSemanticsAction] 拿到同样两个动作（库只在滑开
/// 后才有按钮节点）；键盘用户走行菜单。
class AppleDownloadTaskSlice extends StatelessWidget {
  const AppleDownloadTaskSlice({
    required this.index,
    required this.count,
    required this.child,
    this.leading,
    this.trailing,
    this.separatorIndent,
    super.key,
  });

  final int index;
  final int count;
  final Widget child;
  final AppleDownloadSwipeAction? leading;
  final AppleDownloadSwipeAction? trailing;

  /// 分隔线起始缩进；null = 行内边距 + 行首方块 + 间距（与标题左对齐）。
  final double? separatorIndent;

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    List<GlassSwipeAction> glassActions(
      AppleDownloadSwipeAction? action,
    ) => <GlassSwipeAction>[
      if (action != null)
        GlassSwipeAction(
          icon: FushiIcon(action.icon, size: 18),
          semanticLabel: action.label,
          isDestructive: action.destructive,
          backgroundColor: action.destructive
              ? apple.destructive
              : apple.accent,
          foregroundColor: action.destructive ? Colors.white : apple.onAccent,
          onTap: action.onTriggered,
        ),
    ];
    return FushiGroupedListItem(
      index: index,
      count: count,
      separatorIndent:
          separatorIndent ??
          metrics.rowHorizontal +
              (metrics.desktop ? 28 + 10 : 40 + 12) * metrics.scale,
      child: Semantics(
        customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
          if (leading case final AppleDownloadSwipeAction action)
            CustomSemanticsAction(label: action.label): action.onTriggered,
          if (trailing case final AppleDownloadSwipeAction action)
            CustomSemanticsAction(label: action.label): action.onTriggered,
        },
        // 恒挂：两边都没有动作时库不认领横拖，动作增减也不重挂行内容。
        child: GlassSwipeActions(
          // 与 FushiSwipeActionRow 同值：库默认的 50 圆钮会被矮行裁掉。
          buttonDiameter: 36,
          leadingActions: glassActions(leading),
          trailingActions: glassActions(trailing),
          child: SizedBox(width: double.infinity, child: child),
        ),
      ),
    );
  }
}
