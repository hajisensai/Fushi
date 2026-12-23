import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart'
    show appleColorsOf;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiBadgeControl;

/// 主导航目的地图标右上角的数字角标（「还有 N 张排队卡片」这类待办提醒）。
///
/// 徽标本体是公共组件 [FushiBadgeControl]（M3E = `Badge`、Cupertino = iOS 红色徽标，配色
/// 各自取所在设计系统的）；这里只加动效：出现时淡入，数字变化时交叉淡化。[count] ≤ 0 时
/// 原样返回 [child]。
class NavCountBadge extends StatelessWidget {
  const NavCountBadge({
    super.key,
    required this.count,
    required this.child,
    this.semanticsLabel,
  });

  /// 超过它画「99+」：导航图标上放不下更长的数字。
  static const int maxCount = 99;

  final int count;

  /// 读屏念什么（「3 张排队卡片」）；光一个数字听不出是什么。
  final String? semanticsLabel;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return child;
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool glass = isGlassDesign(context);
    final Color background = glass
        ? appleColorsOf(context).destructive
        : colors.error;
    final Color foreground = glass ? Colors.white : colors.onError;
    final String text = count > maxCount ? '$maxCount+' : '$count';
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: fushiMotionDuration(context, FushiMotion.medium),
      curve: FushiMotion.standard,
      builder: (BuildContext context, double shown, Widget? icon) =>
          FushiBadgeControl(
            backgroundColor: background.withValues(alpha: background.a * shown),
            textColor: foreground.withValues(alpha: foreground.a * shown),
            label: Semantics(
              label: semanticsLabel ?? text,
              excludeSemantics: true,
              child: AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                child: Text(text, key: ValueKey<String>(text)),
              ),
            ),
            child: icon,
          ),
      child: child,
    );
  }
}
