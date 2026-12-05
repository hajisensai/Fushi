import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleChevron;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/fushi_color_roles.dart';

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

/// 页面级契约的非 widget 实现（设计对象 / 布局策略 / 主题装配这类「一整套」）：
/// 实现了它的类型才能经 [fushiContractBySkin] 按设计系统选一套。颜色、圆角、
/// 字号这类单值不实现它——单值差异读 [FushiRoleColors] 或进公共组件本身。
abstract interface class FushiSkinContract {}

/// [FushiSkinSwitch] 的对象版：[material] / [apple] 是同一份契约 [T] 的两套完整
/// 实现，按当前设计系统只建其中一个。只收 [FushiSkinContract]，不当取值三元用。
T fushiContractBySkin<T extends FushiSkinContract>(
  BuildContext context, {
  required T Function() material,
  required T Function() apple,
}) => isGlassDesign(context) ? apple() : material();

/// 导航型列表行的行尾箭头：Apple 是 iOS 披露箭头（[FushiAppleChevron]，
/// tertiaryLabel），M3E 是 20dp onSurfaceVariant 的 chevronRight。
class FushiListChevron extends StatelessWidget {
  const FushiListChevron({super.key});

  @override
  Widget build(BuildContext context) => isGlassDesign(context)
      ? const FushiAppleChevron()
      : FushiIcon(
          FushiIcons.chevronRight,
          size: 20,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        );
}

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
    required this.outline,
    required this.completion,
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

  /// 空心 / 未到的轮廓字形（阶段轨的未到格、空心圆点）：Apple tertiaryLabel /
  /// MD3 outline。
  final Color outline;

  /// 「已看完 / 已完成」标记（列表行尾的实心对勾）：Apple 主题强调色
  /// （ColorScheme.primary）/ MD3 tertiary。
  final Color completion;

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
        outline: apple.tertiaryLabel,
        completion: scheme.primary,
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
      outline: scheme.outline,
      completion: scheme.tertiary,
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

/// 随设计系统换字形的语义图标：同一个意思 Apple 与 M3E 各用自己的字形。功能页要
/// 「拖动把手 / 更多 / 速度」时读这里，不自己按皮肤挑字形。
@immutable
class FushiRoleIcons {
  const FushiRoleIcons._({
    required this.dragHandle,
    required this.more,
    required this.speed,
    required this.unlinked,
  });

  /// 拖动排序把手：Apple 三横线（dragHandle）/ M3E 六点（dragIndicator）。
  final IconData dragHandle;

  /// 更多菜单：Apple 横排三点（moreHoriz）/ M3E 竖排三点（more）。
  final IconData more;

  /// 播放速度：Apple 速度表（CupertinoIcons.speedometer）/ M3E speed_rounded。
  final IconData speed;

  /// 「没关联上」：M3E 断开的链接（linkOff）；Apple 没有断链字形（它映射成与旁边
  /// 链接钮同一个普通链接），用问号表示「是哪一条？」。
  final IconData unlinked;

  static const FushiRoleIcons _apple = FushiRoleIcons._(
    dragHandle: FushiIcons.dragHandle,
    more: FushiIcons.moreHoriz,
    speed: CupertinoIcons.speedometer,
    unlinked: FushiIcons.help,
  );

  static const FushiRoleIcons _material = FushiRoleIcons._(
    dragHandle: FushiIcons.dragIndicator,
    more: FushiIcons.more,
    speed: Icons.speed_rounded,
    unlinked: FushiIcons.linkOff,
  );

  static FushiRoleIcons of(BuildContext context) =>
      isGlassDesign(context) ? _apple : _material;
}
