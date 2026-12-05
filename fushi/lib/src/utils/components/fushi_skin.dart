import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_color_roles.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 功能页按设计系统（M3E / Apple）区分的唯一入口（O2 skin-branch-leaks-into-features）。
///
/// 皮肤判据只有 [isGlassDesign]（墨水屏强制 M3E、读不到扩展按 M3E），它只许在
/// `utils/components/**`、`utils/adaptive/**` 里读；功能页需要两套设计系统时只有
/// 三种写法，棘轮 `test/widgets/glass/skin_branch_leak_ratchet_test.dart` 把组件层
/// 之外的判据读取（含转手的 bool 判据）按文件锁死、只减不增：
///
/// - 颜色：读 [FushiRoleColors] 的语义角色，不手写「Apple 取系统色 / MD3 取
///   ColorScheme」三元。
/// - 整块结构：页面级契约 + 两个实现，由 [FushiSkinSwitch]（widget）或
///   [fushiPresentBySkin]（弹出 sheet / 对话框这类命令式呈现）分派。两个实现各是
///   完整的一套，不在一个 build 里交错写 `if (apple)`。
/// - 其余差异（圆角、间距、控件形态）进公共组件本身——组件自带 M3E 与 Apple 两套。

/// 页面级契约的分派点：[material] 与 [apple] 是同一块 UI 的两套完整实现，按当前
/// 设计系统只建其中一个。功能页的「Apple 走 A、MD3 走 B」一律收成它，不读皮肤。
///
/// 本身与设计系统无关的纯分派层（不渲染任何控件外观）。
class FushiSkinSwitch extends StatelessWidget {
  const FushiSkinSwitch({
    super.key,
    required this.material,
    required this.apple,
  });

  /// 只在 Apple 下存在的一块（说明文字、导航栏按钮……），M3E 下不占位。
  const FushiSkinSwitch.appleOnly({super.key, required this.apple})
    : material = _absent;

  /// 只在 M3E（含墨水屏）下存在的一块，Apple 下不占位。
  const FushiSkinSwitch.materialOnly({super.key, required this.material})
    : apple = _absent;

  static Widget _absent(BuildContext _) => const SizedBox.shrink();

  /// M3E（含墨水屏）实现。
  final WidgetBuilder material;

  /// Apple（Cupertino / liquid glass）实现。
  final WidgetBuilder apple;

  @override
  Widget build(BuildContext context) =>
      isGlassDesign(context) ? apple(context) : material(context);
}

/// [FushiSkinSwitch] 的命令式版本：弹 sheet / 对话框 / 菜单这类「呈现」动作按设计
/// 系统选一套呈现器。只收返回 [Future] 的呈现动作，不当取值三元用。
Future<T> fushiPresentBySkin<T>(
  BuildContext context, {
  required Future<T> Function() material,
  required Future<T> Function() apple,
}) => isGlassDesign(context) ? apple() : material();

/// 「更多」菜单钮的字形：Apple 横向 ⋯（iOS / macOS 导航栏与列表行口径），M3E
/// 竖向 ⋮。
IconData fushiMoreIcon(BuildContext context) =>
    isGlassDesign(context) ? FushiIcons.moreHoriz : FushiIcons.more;

/// 可导航行的行尾 chevron：Apple 是 [FushiAppleChevron]（chevron_forward、
/// tertiaryLabel、随度量缩放）；M3E 是 onSurfaceVariant 的 chevron_right，尺寸
/// [materialSize]。
class FushiRowChevron extends StatelessWidget {
  const FushiRowChevron({super.key, this.materialSize = 20});

  /// M3E 字形尺寸。
  final double materialSize;

  @override
  Widget build(BuildContext context) => isGlassDesign(context)
      ? const FushiAppleChevron()
      : FushiIcon(
          FushiIcons.chevronRight,
          size: materialSize,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        );
}

/// 发送钮的字形：Apple 上箭头（iOS Messages 口径），M3E 前进箭头。
IconData fushiSendIcon(BuildContext context) =>
    isGlassDesign(context) ? CupertinoIcons.arrow_up : FushiIcons.forward;

/// 对话气泡类表面的成对色：用户气泡 / 中性填充（对方气泡、对话里的选项卡）及其
/// 前景。M3E primaryContainer / surfaceContainerHigh；Apple accent / secondaryFill
/// （iOS Messages）；墨水屏一律纸色底 + 正文色（描边由调用方加）。
@immutable
class FushiChatColors {
  const FushiChatColors({
    required this.userBubble,
    required this.onUserBubble,
    required this.neutralFill,
    required this.onNeutralFill,
  });

  static FushiChatColors of(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (isGlassDesign(context)) {
      final FushiAppleColors apple = appleColorsOf(context);
      return FushiChatColors(
        userBubble: apple.accent,
        onUserBubble: apple.onAccent,
        neutralFill: apple.secondaryFill,
        onNeutralFill: apple.label,
      );
    }
    if (isEinkTheme(context)) {
      return FushiChatColors(
        userBubble: scheme.surface,
        onUserBubble: scheme.onSurface,
        neutralFill: scheme.surface,
        onNeutralFill: scheme.onSurface,
      );
    }
    return FushiChatColors(
      userBubble: scheme.primaryContainer,
      onUserBubble: scheme.onPrimaryContainer,
      neutralFill: scheme.surfaceContainerHigh,
      onNeutralFill: scheme.onSurface,
    );
  }

  final Color userBubble;
  final Color onUserBubble;
  final Color neutralFill;
  final Color onNeutralFill;
}

/// 色块里的图标底（glyph tile）外形：MD3 是给定的 M3E 多边形 [materialShape]，
/// Apple 是圆角方块（圆角 = 边长 × [appleRadiusFactor]，默认 30%，与导入面色块
/// 同一套语言）。
ShapeBorder fushiGlyphTileShape(
  BuildContext context,
  RoundedPolygon materialShape,
  double size, {
  BorderSide side = BorderSide.none,
  double appleRadiusFactor = 0.3,
}) {
  if (isGlassDesign(context)) {
    return RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(size * appleRadiusFactor),
      side: side,
    );
  }
  return MaterialShapeBorder(side: side, shape: materialShape);
}

/// 卡片 / 预览框的轮廓线：Apple 是物理 1px 的 separator 发丝线，M3E 是 1px 的
/// outlineVariant。
BorderSide fushiOutlineSide(BuildContext context) => isGlassDesign(context)
    ? BorderSide(
        color: appleColorsOf(context).separator,
        width: fushiHairline(context),
      )
    : BorderSide(color: Theme.of(context).colorScheme.outlineVariant);

/// 自绘按钮形（样张按钮、示意按钮）的圆角，跟随设计系统的按钮形状：Apple 胶囊，
/// M3E chip 档圆角。
BorderRadius fushiButtonRadius(BuildContext context) => isGlassDesign(context)
    ? const BorderRadius.all(Radius.circular(999))
    : BorderRadius.circular(FushiRadii.chipValue);

/// 页面级**样式契约**的标记：一个功能块在两套设计系统下的全部取值（色、圆角、
/// 间距、字形尺寸……）收成一个实现本接口的不可变类，类上给 M3E 与 Apple 两个完整
/// 的构造（工厂），由 [fushiStyleBySkin] 按设计系统只建其中一个。它是
/// [FushiSkinSwitch] 的取值版：功能页拿到的是**解析好的取值**，不是皮肤布尔。
///
/// 约束（`test/widgets/glass/skin_style_contract_guard_test.dart` 锁）：实现类不许
/// 带 `apple` / `glass` / `material` / `cupertino` / `m3e` 这类皮肤旗字段——带出旗
/// 就等于把判据换名转手，调用方又会拿它分支。要区分的每一处差异都写成一个有语义
/// 的字段（`panelRadius`、`showsHeaderDivider`……）。
abstract interface class FushiSkinStyle {}

/// 按设计系统选样式契约 [T] 的一套实现。只收 [FushiSkinStyle]：单个色 / 数的三元
/// 不许走这里（会把 `isGlassDesign ? a : b` 原样换个名字），要么读语义角色
/// （[FushiRoleColors] / 设计令牌），要么归进该功能块的样式契约。
T fushiStyleBySkin<T extends FushiSkinStyle>(
  BuildContext context, {
  required T Function() material,
  required T Function() apple,
}) => isGlassDesign(context) ? apple() : material();

/// 随设计系统解析的语义内容色：Apple 取系统色板（[appleColorsOf]），M3E（含墨水屏）
/// 取 [ColorScheme] 的对应角色。功能页要「次要文字色 / 强调色 / 危险色」时读这里，
/// 不再各自写 `isGlassDesign ? appleColorsOf(..).x : colorScheme.y`。
@immutable
class FushiRoleColors {
  const FushiRoleColors({
    required this.label,
    required this.secondaryLabel,
    required this.accent,
    required this.destructive,
    required this.warning,
    required this.success,
    required this.inlineAction,
    required this.pageBackground,
    required this.tertiaryLabel,
    required this.onAccent,
    required this.separator,
    required this.groupedSurface,
  });

  /// 主文字：Apple label / MD3 onSurface。
  final Color label;

  /// 次要文字、说明、图标：Apple secondaryLabel / MD3 onSurfaceVariant。
  final Color secondaryLabel;

  /// 强调色：Apple accent / MD3 primary。
  final Color accent;

  /// 危险 / 错误：Apple destructive / MD3 error。
  final Color destructive;

  /// 警示：Apple warning / MD3 tertiary。
  final Color warning;

  /// 成功 / 完成：Apple success / MD3 tertiary。
  final Color success;

  /// 列表行内可点的操作字形：Apple accent（iOS 列表行里的可点图标口径）/ MD3
  /// onSurfaceVariant（中性）。
  final Color inlineAction;

  /// 页面底：Apple groupedBackground / MD3 surface。
  final Color pageBackground;

  /// 第三级文字（行尾箭头、占位）：Apple tertiaryLabel / MD3 onSurfaceVariant。
  final Color tertiaryLabel;

  /// 强调色上的前景：Apple onAccent / MD3 onPrimary。
  final Color onAccent;

  /// 分隔线：Apple separator / MD3 outlineVariant。
  final Color separator;

  /// 页面底之上的成组面（工具栏、浮层、卡片底）：Apple secondaryGroupedBackground
  /// / MD3 surfaceContainer。
  final Color groupedSurface;

  static FushiRoleColors of(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (isGlassDesign(context)) {
      final FushiAppleColors apple = appleColorsOf(context);
      return FushiRoleColors(
        label: apple.label,
        secondaryLabel: apple.secondaryLabel,
        accent: apple.accent,
        destructive: apple.destructive,
        warning: apple.warning,
        success: apple.success,
        inlineAction: apple.accent,
        pageBackground: apple.groupedBackground,
        tertiaryLabel: apple.tertiaryLabel,
        onAccent: apple.onAccent,
        separator: apple.separator,
        groupedSurface: apple.secondaryGroupedBackground,
      );
    }
    return FushiRoleColors(
      label: scheme.onSurface,
      secondaryLabel: scheme.onSurfaceVariant,
      accent: scheme.primary,
      destructive: scheme.error,
      warning: scheme.tertiary,
      success: scheme.tertiary,
      inlineAction: scheme.onSurfaceVariant,
      pageBackground: scheme.surface,
      tertiaryLabel: scheme.onSurfaceVariant,
      onAccent: scheme.onPrimary,
      separator: scheme.outlineVariant,
      groupedSurface: scheme.surfaceContainer,
    );
  }
}

/// 语义色调 [tone] 的「着色底 + 前景」一对：M3E 是色调容器
/// （[FushiColorRoles.containerOf] / [FushiColorRoles.onContainerOf]），Apple 是 iOS
/// `.bordered` 着色（[FushiColorRoles.accentOf] 16% 底 + 同色字）。
({Color background, Color foreground}) fushiTintedColors(
  BuildContext context,
  FushiTone tone,
) {
  final ColorScheme cs = Theme.of(context).colorScheme;
  if (isGlassDesign(context)) {
    final Color accent = cs.accentOf(tone);
    return (background: accent.withValues(alpha: 0.16), foreground: accent);
  }
  return (background: cs.containerOf(tone), foreground: cs.onContainerOf(tone));
}
