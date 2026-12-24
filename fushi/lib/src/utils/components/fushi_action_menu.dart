import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/focus/fushi_focus_controller.dart' show FushiFocusId;
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show activeContextMenuAnchor;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveModalSheet;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiListItem, FushiModalSheetFrame, FushiPopupMenuItem;
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show showFushiContextMenu;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

/// [showFushiActionMenu] 的一项。
@immutable
class FushiMenuAction<T> {
  const FushiMenuAction({
    required this.value,
    required this.icon,
    required this.label,
    this.key,
    this.color,
  });

  /// 选中后 [showFushiActionMenu] 返回的值。
  final T value;
  final IconData icon;
  final String label;

  /// 菜单行 / 面板行共用的 key（测试与焦点 id 都按它找；两种容器只会出现一种）。
  final Key? key;

  /// 危险项等的强调色（右键菜单行与面板行同用）。
  final Color? color;
}

/// 「一张卡 / 一行的动作清单」的唯一弹出口：容器按入口分，清单只写一份。
///
/// * 桌面右键（[anchor]，或 `contextMenuInvoker` 同步派发期间的
///   [activeContextMenuAnchor]）→ 指针处的统一右键菜单 [showFushiContextMenu]；
/// * 长按 / 菜单键 / 手柄 → [adaptiveModalSheet]（窄屏底部面板、宽屏居中卡片），
///   带 [title] / [subtitle] / [leadingIcon] 头部，首项自动聚焦。
///
/// 改造前各页面各写一份「`showAppDialog` / `adaptiveModalSheet` + 一列
/// `FushiListItem`」，右键也弹在屏幕正中（反馈 FE1HAf43Nb）；同类调用点由守卫
/// `context_menu_unified_guard_test.dart` 盯住。
///
/// 锚点只在同步派发期间可读：调用方在第一个 `await` 之前调本函数，或先读好
/// [activeContextMenuAnchor] 再经 [anchor] 传进来。
Future<T?> showFushiActionMenu<T>({
  required BuildContext context,
  required String title,
  required List<FushiMenuAction<T>> actions,
  String? subtitle,
  IconData? leadingIcon,
  Offset? anchor,
}) {
  if (actions.isEmpty) return Future<T?>.value();
  final Offset? pointer = anchor ?? activeContextMenuAnchor;
  if (pointer != null) {
    return showFushiContextMenu<T>(
      context: context,
      globalPosition: pointer,
      items: <PopupMenuEntry<T>>[
        for (final FushiMenuAction<T> action in actions)
          FushiPopupMenuItem<T>(
            key: action.key,
            value: action.value,
            icon: action.icon,
            label: action.label,
            color: action.color,
          ),
      ],
    );
  }
  return adaptiveModalSheet<T>(
    context: context,
    builder: (BuildContext sheetContext) => FushiModalSheetFrame(
      title: title,
      subtitle: subtitle,
      leadingIcon: leadingIcon,
      scrollable: true,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int i = 0; i < actions.length; i++)
            FushiListItem(
              key: actions[i].key,
              focusId: switch (actions[i].key) {
                final ValueKey<String> k => FushiFocusId(k.value),
                _ => null,
              },
              autofocus: i == 0,
              leading: FushiIcon(actions[i].icon, color: actions[i].color),
              title: Text(
                actions[i].label,
                style: actions[i].color == null
                    ? null
                    : TextStyle(color: actions[i].color),
              ),
              onTap: () => Navigator.of(sheetContext).pop(actions[i].value),
            ),
        ],
      ),
    ),
  );
}
