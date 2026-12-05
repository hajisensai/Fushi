import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleChevron;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/fushi_color_roles.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';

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
    required this.chipSurface,
    required this.onChipSurface,
    required this.raisedSurface,
    required this.raisedSurfaceHighest,
    required this.shadow,
    required this.highlightContainer,
    required this.highlightTint,
    required this.onHighlight,
    required this.onHighlightVariant,
    required this.badgeFill,
    required this.imageBadgeFill,
    required this.onBadge,
    required this.heroGlow,
    required this.groupedSurfaceLow,
    required this.controlGlyph,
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

  /// 成组面上的可拖小片 / 次级胶囊底（布局编辑器的控件片）：Apple
  /// tertiaryGroupedBackground / MD3 secondaryContainer。
  final Color chipSurface;

  /// [chipSurface] 上的前景：Apple label / MD3 onSecondaryContainer。
  final Color onChipSurface;

  /// 模拟画面 / 舞台的上层底（渐变顶端）：Apple tertiaryGroupedBackground / MD3
  /// surfaceContainerHigh。
  final Color raisedSurface;

  /// 模拟画面 / 舞台的下层底（渐变底端）：Apple secondaryGroupedBackground / MD3
  /// surfaceContainerHighest。
  final Color raisedSurfaceHighest;

  /// 投影色（不含透明度，调用方按层级叠 alpha）：Apple 纯黑 / MD3 shadow。
  final Color shadow;

  /// 「当前 / 续播」那一项的整卡底：Apple 高一阶的实色 raised 底
  /// （surfaceContainerHigh，iOS 选中行同款——单色强调色下 primaryContainer 是灰
  /// 填充、认不出来）/ MD3 primaryContainer 饱和色块。
  final Color highlightContainer;

  /// 「当前」那一行的列表行着色底：Apple 强调色 14% 淡染 / MD3 primaryContainer。
  final Color highlightTint;

  /// [highlightContainer] / [highlightTint] 上的主文字：Apple onSurface / MD3
  /// onPrimaryContainer。
  final Color onHighlight;

  /// [highlightContainer] / [highlightTint] 上的次要文字：Apple onSurfaceVariant /
  /// MD3 onPrimaryContainer 78%。
  final Color onHighlightVariant;

  /// 列表里的中性数字胶囊（集号、计数）底：Apple tertiaryFill / MD3
  /// secondaryContainer。
  final Color badgeFill;

  /// 压在缩略图上的数字胶囊底：Apple 86% 不透明的 surface / MD3
  /// secondaryContainer。
  final Color imageBadgeFill;

  /// [badgeFill] / [imageBadgeFill] 上的数字：Apple onSurface / MD3
  /// onSecondaryContainer。
  final Color onBadge;

  /// 没图时 hero 起始侧上角的色晕（不透明端，渐到同色 0 透明）：Apple 强调色 22% /
  /// MD3 primaryContainer 55%。
  final Color heroGlow;

  /// 预览框 / 示意图外框底：Apple secondaryGroupedBackground / MD3
  /// surfaceContainerLow。
  final Color groupedSurfaceLow;

  /// 播放控件浮层里的图标：Apple 与文字同一 label（AVKit 播放控件不上强调色）/
  /// MD3 primary。
  final Color controlGlyph;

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
        chipSurface: apple.tertiaryGroupedBackground,
        onChipSurface: apple.label,
        raisedSurface: apple.tertiaryGroupedBackground,
        raisedSurfaceHighest: apple.secondaryGroupedBackground,
        shadow: Colors.black,
        highlightContainer: scheme.surfaceContainerHigh,
        highlightTint: scheme.primary.withValues(alpha: 0.14),
        onHighlight: scheme.onSurface,
        onHighlightVariant: scheme.onSurfaceVariant,
        badgeFill: apple.tertiaryFill,
        imageBadgeFill: scheme.surface.withValues(alpha: 0.86),
        onBadge: scheme.onSurface,
        heroGlow: scheme.primary.withValues(alpha: 0.22),
        groupedSurfaceLow: apple.secondaryGroupedBackground,
        controlGlyph: apple.label,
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
      chipSurface: scheme.secondaryContainer,
      onChipSurface: scheme.onSecondaryContainer,
      raisedSurface: scheme.surfaceContainerHigh,
      raisedSurfaceHighest: scheme.surfaceContainerHighest,
      shadow: scheme.shadow,
      highlightContainer: scheme.primaryContainer,
      highlightTint: scheme.primaryContainer,
      onHighlight: scheme.onPrimaryContainer,
      onHighlightVariant: scheme.onPrimaryContainer.withValues(alpha: 0.78),
      badgeFill: scheme.secondaryContainer,
      imageBadgeFill: scheme.secondaryContainer,
      onBadge: scheme.onSecondaryContainer,
      heroGlow: scheme.primaryContainer.withValues(alpha: 0.55),
      groupedSurfaceLow: scheme.surfaceContainerLow,
      controlGlyph: scheme.primary,
    );
  }
}

/// 叠在图片 / hero 背景上的白字胶囊的描边：M3E 是 [alpha] 透明度的白色描边
/// （outlined chip 的语言）；Apple 的元信息胶囊是无描边的半透明胶囊（null）。
Border? fushiOnImageChipBorder(BuildContext context, double alpha) =>
    isGlassDesign(context)
    ? null
    : Border.all(color: Colors.white.withValues(alpha: alpha));

/// 面板内的局部配色：M3E 原样返回 [cs]（tonal 容器色，像素不变）；Apple 下把
/// 面板常用的容器 / 前景角色换成 Apple 语义色——分区 / 读数底 = tertiaryFill，
/// 波形与列表底 = secondaryFill，当前项 / 非零读数 = 强调色 18% 淡底，前景 =
/// label / secondaryLabel / accent，面板里不再出现 secondaryContainer /
/// surfaceContainer 这类 M3E tonal 色块。只作局部配色，不改主题。
ColorScheme fushiPanelLocalScheme(BuildContext context, ColorScheme cs) {
  if (!isGlassDesign(context)) return cs;
  final FushiAppleColors apple = appleColorsOf(context);
  final Color tint = apple.accent.withValues(alpha: 0.18);
  return cs.copyWith(
    primary: apple.accent,
    onPrimary: apple.onAccent,
    error: apple.destructive,
    surfaceContainer: apple.tertiaryFill,
    surfaceContainerHighest: apple.secondaryFill,
    secondaryContainer: tint,
    onSecondaryContainer: apple.label,
    onSurface: apple.label,
    onSurfaceVariant: apple.secondaryLabel,
    outlineVariant: apple.separator,
  );
}

/// 卡片抬升（当前 / 悬停 / 焦点）的投影：只有 M3E 有（[fushiM3eCardShadow]，[t]
/// 0..1 是抬升档）；Apple 与墨水屏不画投影（null）。
List<BoxShadow>? fushiCardLiftShadow(BuildContext context, double t) {
  if (isGlassDesign(context) || isEinkTheme(context)) return null;
  return fushiM3eCardShadow(context, t);
}

/// 拖放目标悬停时的罩色（配强调色描边 [hoverColor] 用）：墨水屏不画罩（null）；
/// Apple 是中性 systemFill 灰罩（单色强调色下黑 / 白半透明罩是一块脏色）；M3E
/// 是 [hoverColor] 12%。
Color? fushiDropHoverFill(BuildContext context, Color hoverColor) {
  if (isEinkTheme(context)) return null;
  if (isGlassDesign(context)) return appleColorsOf(context).fill;
  return hoverColor.withValues(alpha: 0.12);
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

  /// 播放速度：Apple 速度表（CupertinoIcons.speedometer）/ M3E 速度（FushiIcons.speed）。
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
    speed: FushiIcons.speed,
    unlinked: FushiIcons.linkOff,
  );

  static FushiRoleIcons of(BuildContext context) =>
      isGlassDesign(context) ? _apple : _material;
}
