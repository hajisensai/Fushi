import 'dart:async';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isGlassDesign;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

/// 列表行「向左滑执行一个操作」（删除 / 移出 / 复习）的两套设计系统实现。
///
/// - MD3：[Dismissible]，滑开露出 [background]。
/// - Apple：liquid_glass_widgets 的 [GlassSwipeActions]——iOS 26 / 27 的圆形玻璃
///   操作钮，滑一点停住露出按钮、点按执行，一滑到底直接执行。
///
/// [confirm] 返回 false 时不执行。[removesRow] 说明 [onAction] 会不会让这一行从
/// 列表里消失：不会的（复习、自带确认框的删除）滑完弹回原位。
class FushiSwipeActionRow extends StatelessWidget {
  const FushiSwipeActionRow({
    required this.rowKey,
    required this.icon,
    required this.label,
    required this.onAction,
    required this.background,
    required this.child,
    this.confirm,
    this.destructive = true,
    this.removesRow = true,
    super.key,
  });

  /// 行的稳定身份（按数据 id，不按下标）。
  final Key rowKey;
  final IconData icon;

  /// 操作名（读屏；圆钮只画图标）。
  final String label;
  final FutureOr<void> Function() onAction;
  final Future<bool> Function()? confirm;
  final bool destructive;
  final bool removesRow;

  /// MD3 滑开后露出的底。
  final Widget background;
  final Widget child;

  Future<void> _run() async {
    final Future<bool> Function()? ask = confirm;
    if (ask != null && !await ask()) return;
    await onAction();
  }

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      return Dismissible(
        key: rowKey,
        direction: DismissDirection.endToStart,
        background: background,
        confirmDismiss: (DismissDirection _) async {
          if (!removesRow) {
            await _run();
            return false;
          }
          return await confirm?.call() ?? true;
        },
        onDismissed: (DismissDirection _) => onAction(),
        child: child,
      );
    }
    final FushiAppleColors apple = appleColorsOf(context);
    return GlassSwipeActions(
      key: rowKey,
      // 最矮的行是 44，库默认的 50 圆钮会被行裁掉。
      buttonDiameter: 36,
      trailingActions: <GlassSwipeAction>[
        GlassSwipeAction(
          icon: FushiIcon(icon, size: 18),
          semanticLabel: label,
          isDestructive: destructive,
          backgroundColor: destructive ? apple.destructive : apple.accent,
          foregroundColor: destructive ? Colors.white : apple.onAccent,
          onTap: () => unawaited(_run()),
        ),
      ],
      child: child,
    );
  }
}
