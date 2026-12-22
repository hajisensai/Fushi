import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';

// 外壳样式是规范定值，不再是用户设置（2026-12-22 所有者拍板）：库页恒为封面网格，
// MD3 侧栏恒为镂空脊，圆角恒为连续曲率。旧偏好键（`shell_content_layout` /
// `shell_content_layout_install_default` / `shell_block_arrangement` /
// `shell_rail_style` / `shell_smooth_corners`）冻结不读，见 `preference_keys.dart`。

/// 重设计外壳（色块大字卡、页头大字）是否生效：MD3 与 Apple 设计系统都生效，
/// 只有墨水屏保持原有外壳（大面积色块 + 弹簧动效在墨水屏上只剩残影）。
/// 镂空脊侧栏另由侧栏自己限定在 MD3：Apple 设计系统的侧栏是系统风格的
/// `AppleSidebarTabsShell`。
bool shellRedesignActive(BuildContext context) => !isEinkTheme(context);

/// 连续曲率圆角（superellipse）下半径的放大系数：同半径的 superellipse 视觉上比
/// 圆弧「更方」，放大后与原圆角观感对齐。
const double kShellSmoothRadiusScale = 1.25;

/// 外壳组件的圆角形状：连续曲率的 [RoundedSuperellipseBorder]，半径按
/// [kShellSmoothRadiusScale] 放大。
OutlinedBorder shellShape(
  BorderRadiusGeometry radius, {
  BorderSide side = BorderSide.none,
}) => RoundedSuperellipseBorder(
  borderRadius: radius * kShellSmoothRadiusScale,
  side: side,
);

/// 按 [shellShape] 裁剪子树。
class ShellClip extends StatelessWidget {
  const ShellClip({required this.radius, required this.child, super.key});

  final BorderRadiusGeometry radius;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRSuperellipse(
    borderRadius: radius * kShellSmoothRadiusScale,
    child: child,
  );
}

/// 内容区上沿到窗口上沿之间、被外壳吃掉的那段顶部安全区（桌面自绘标题行、
/// 手机状态栏）的高度。内容区本身从这段之下开始布局，滚动内容也在那里被裁掉；
/// 页头的底板要一直铺到窗口上沿才不会在这条线上露出一道硬边，所以把高度下发
/// 给页头，由它向上多画这一段。
class ShellStageTopBleed extends InheritedWidget {
  const ShellStageTopBleed({
    required this.top,
    required super.child,
    super.key,
  });

  final double top;

  @override
  bool updateShouldNotify(ShellStageTopBleed oldWidget) => oldWidget.top != top;
}

/// 页头底板要向上多画的高度；外壳没装 [ShellStageTopBleed]（二级页、测试）为 0。
double shellStageTopBleedOf(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<ShellStageTopBleed>()?.top ?? 0;

/// 外壳强调色（侧栏、页头共用）。
@immutable
class ShellAccentColors {
  const ShellAccentColors({
    required this.indicator,
    required this.onIndicator,
    required this.strong,
    required this.container,
    required this.onContainer,
  });

  /// 取 [scheme] 的 primary 一族。
  ShellAccentColors.fromScheme(ColorScheme scheme)
    : indicator = scheme.primary,
      onIndicator = scheme.onPrimary,
      strong = scheme.primary,
      container = scheme.primaryContainer,
      onContainer = scheme.onPrimaryContainer;

  /// 当前项指示器（多边形）的填充色。
  final Color indicator;

  /// 指示器上的图标色。
  final Color onIndicator;

  /// 页面底色上的强调文字色（选中的一级切换、选中的二级页签）。
  final Color strong;

  /// 侧栏色块底色。
  final Color container;

  /// 侧栏色块上的图标 / 文字色。
  final Color onContainer;
}

/// 外壳强调色（侧栏、页头）：恒取应用主题色，不随内容变色（2026-11-12 用户
/// 拍板砍掉「封面取色」）。
ShellAccentColors shellAccentOf(BuildContext context) =>
    ShellAccentColors.fromScheme(Theme.of(context).colorScheme);
