import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart'
    show fushiMotionDuration;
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

/// [FushiSkinSwitch] 的**内容层**版：列表 / 分组 / 首页小组件这类内容层块按
/// [usesAppleContentLayer] 选实现——Apple 设计系统与 Fushi 设计（非墨水屏）都建
/// [apple]（2026-12-15 用户：Fushi 的列表与首页直接用 Apple 实现，只留主题色），
/// 墨水屏建 [material]。控件层（栏、按钮、开关）仍用 [FushiSkinSwitch]。
///
/// 本身与设计系统无关的纯分派层（不渲染任何控件外观）。
class FushiContentSkinSwitch extends StatelessWidget {
  const FushiContentSkinSwitch({
    super.key,
    required this.material,
    required this.apple,
  });

  /// 墨水屏（M3E）实现。
  final WidgetBuilder material;

  /// Apple（iOS 内容层）实现：Apple 设计系统与 Fushi 设计共用。
  final WidgetBuilder apple;

  @override
  Widget build(BuildContext context) =>
      usesAppleContentLayer(context) ? apple(context) : material(context);
}

/// [FushiSkinSwitch] 的命令式版本：弹 sheet / 对话框 / 菜单这类「呈现」动作按设计
/// 系统选一套呈现器。只收返回 [Future] 的呈现动作，不当取值三元用。
Future<T> fushiPresentBySkin<T>(
  BuildContext context, {
  required Future<T> Function() material,
  required Future<T> Function() apple,
}) => isGlassDesign(context) ? apple() : material();

/// [FushiSkinSwitch] 的顶栏版：`Scaffold.appBar` 这类要 [PreferredSizeWidget] 的槽位
/// 按设计系统选一套顶栏（两套高度各自声明），只建其中一个。
PreferredSizeWidget fushiAppBarBySkin(
  BuildContext context, {
  required PreferredSizeWidget Function() material,
  required PreferredSizeWidget Function() apple,
}) => isGlassDesign(context) ? apple() : material();

/// 可导航行的行尾 chevron：Apple 是 [FushiAppleChevron]（chevron_forward、
/// tertiaryLabel、随度量缩放）；M3E 是 onSurfaceVariant 的 chevron_right，尺寸
/// [materialSize]。列表行附件，按内容层判据 [usesAppleContentLayer] 选（Fushi 设计也是
/// Apple chevron，只有墨水屏是 M3E）。
class FushiRowChevron extends StatelessWidget {
  const FushiRowChevron({super.key, this.materialSize = 20});

  /// M3E 字形尺寸。
  final double materialSize;

  @override
  Widget build(BuildContext context) => usesAppleContentLayer(context)
      ? const FushiAppleChevron()
      : FushiIcon(
          FushiIcons.chevronRight,
          size: materialSize,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        );
}

/// 可折叠块的展开指示：Apple 是 iOS 披露 chevron（[FushiAppleChevron]，展开时转到
/// 朝下 = 1/4 圈），M3E 是 expand_more（展开时翻转朝上 = 半圈，尺寸
/// [materialSize]、颜色 [materialColor]，null 跟随 IconTheme）。旋转时长 / 曲线由
/// 调用方给，时长在此经 [fushiMotionDuration] 门控（减弱动态效果 / 墨水屏直接落位）；
/// 曲线 null = 线性（[AnimatedRotation] 默认）。列表 / 分组的折叠头附件，按内容层判据
/// [usesAppleContentLayer] 选（Fushi 设计也是 Apple 披露 chevron，只有墨水屏是 M3E）。
class FushiDisclosureChevron extends StatelessWidget {
  const FushiDisclosureChevron({
    super.key,
    required this.expanded,
    required this.duration,
    this.curve,
    this.materialIcon = FushiIcons.expandMore,
    this.materialSize = 18,
    this.materialColor,
  });

  final bool expanded;
  final Duration duration;
  final Curve? curve;

  /// M3E 字形。
  final IconData materialIcon;

  /// M3E 字形尺寸。
  final double materialSize;

  /// M3E 字形颜色；null 跟随 IconTheme。
  final Color? materialColor;

  @override
  Widget build(BuildContext context) {
    final bool apple = usesAppleContentLayer(context);
    final double turns = expanded ? (apple ? 0.25 : 0.5) : 0.0;
    final Duration gated = fushiMotionDuration(context, duration);
    final Widget glyph = apple
        ? const FushiAppleChevron()
        : FushiIcon(materialIcon, size: materialSize, color: materialColor);
    final Curve? curve = this.curve;
    return curve == null
        ? AnimatedRotation(turns: turns, duration: gated, child: glyph)
        : AnimatedRotation(
            turns: turns,
            duration: gated,
            curve: curve,
            child: glyph,
          );
  }
}

/// 单选列表行的行尾选择标记：Apple 是 iOS 单选列表口径——只在选中行画强调色对勾，
/// 未选中行是透明对勾占位（行高与对齐不跳），不画空心圆；M3E 是 radio 实心 / 空心
/// 圆（选中强调色、未选 onSurfaceVariant）。列表行附件，按内容层判据
/// [usesAppleContentLayer] 选（Fushi 设计也是 iOS 对勾，只有墨水屏是 radio）。
class FushiRadioMark extends StatelessWidget {
  const FushiRadioMark({super.key, required this.selected, this.size = 22});

  final bool selected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final Color accent = FushiRoleColors.of(context).accent;
    if (usesAppleContentLayer(context)) {
      return FushiIcon(
        CupertinoIcons.check_mark,
        size: size,
        color: selected ? accent : Colors.transparent,
      );
    }
    return FushiIcon(
      selected ? Icons.radio_button_checked : Icons.radio_button_off,
      size: size,
      color: selected ? accent : Theme.of(context).colorScheme.onSurfaceVariant,
    );
  }
}

/// 输入框旁的提交钮（搜索的「前往」）外形：Apple 强调色实心圆，M3E 强调色实心
/// 圆角方块（圆角 16）。
ShapeBorder fushiSubmitButtonShape(BuildContext context) =>
    isGlassDesign(context)
    ? const CircleBorder()
    : const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(16)),
      );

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

/// 页面级**皮肤契约**的唯一标记：一个功能块在两套设计系统下的全部取值（色、圆角、
/// 间距、字形尺寸……）与行为（设计对象 / 布局策略 / 主题装配、返回 widget 的方法）
/// 收成一个实现本接口的类型，M3E 与 Apple 各一套完整实现（构造 / 子类 / 枚举值），
/// 由 [fushiStyleBySkin] 按设计系统只建其中一个。它是 [FushiSkinSwitch] 的对象版：
/// 功能页拿到的是**解析好的取值与行为**，不是皮肤布尔。
///
/// 约束（`test/widgets/glass/skin_style_contract_guard_test.dart` 锁）：实现类不许
/// 带 `apple` / `glass` / `material` / `cupertino` / `m3e` 这类皮肤旗字段——带出旗
/// 就等于把判据换名转手，调用方又会拿它分支。要区分的每一处差异都写成一个有语义
/// 的取值（`panelRadius`、`hintStyle`……）或行为（返回 widget 的方法，如
/// `Widget? headerSeparator()`）。`bool` 成员即使名字有语义，调用方拿去分支也等于
/// 皮肤判据：`skin_branch_leak_ratchet_test.dart` 把组件层之外对它们的读取判红（零
/// 容忍）；契约若是枚举，它的值（`X.apple` / `X.material`）在契约体外（除
/// [fushiStyleBySkin] 的 `material:` / `apple:` 两个构造回调）被引用同样判红——那就是
/// `== X.apple` 判皮肤。
abstract interface class FushiSkinStyle {}

/// 按设计系统选样式契约 [T] 的一套实现。只收 [FushiSkinStyle]：单个色 / 数的三元
/// 不许走这里（会把 `isGlassDesign ? a : b` 原样换个名字），要么读语义角色
/// （[FushiRoleColors] / 设计令牌），要么归进该功能块的样式契约。
T fushiStyleBySkin<T extends FushiSkinStyle>(
  BuildContext context, {
  required T Function() material,
  required T Function() apple,
}) => isGlassDesign(context) ? apple() : material();

/// [fushiStyleBySkin] 的**内容层**版：列表 / 分组 / 首页小组件的样式契约按
/// [usesAppleContentLayer] 选——Apple 设计系统与 Fushi 设计（非墨水屏）都取
/// [apple]，墨水屏取 [material]。契约里若混有控件层 / 外壳层的取舍（底栏渐隐、
/// 页头按钮……），那部分拆进另一个走 [fushiStyleBySkin] 的契约，不跟着内容层换。
T fushiStyleByContentSkin<T extends FushiSkinStyle>(
  BuildContext context, {
  required T Function() material,
  required T Function() apple,
}) => usesAppleContentLayer(context) ? apple() : material();

/// [fushiStyleBySkin] 的主题版：没有 BuildContext 的装配点（卡面 WebView 注入、
/// 主题派生）按 [ThemeData] 选样式契约 [T] 的一套实现，判据与 [isGlassDesign] 同源
/// （[isGlassDesignTheme]）。
T fushiStyleBySkinTheme<T extends FushiSkinStyle>(
  ThemeData theme, {
  required T Function() material,
  required T Function() apple,
}) => isGlassDesignTheme(theme) ? apple() : material();

/// 只在一套设计系统下存在的东西（[fushiSkinHas]）。
enum FushiSkinOnly {
  /// 只在 M3E（含墨水屏）下存在。
  material,

  /// 只在 Apple（Cupertino / liquid glass）下存在。
  apple,
}

/// 声明式能力：[only] 声明的那套设计系统是不是当前这套。只给「某一项只在一套设计
/// 系统下**存在**」的声明式可见性用——设置 schema 是不带 BuildContext 的常量树，
/// 项的有无只能在 `visible` 回调里声明。版式 / 取值差异一律走公共组件或契约，不许
/// 拿它分支：皮肤分支外泄守卫把组件层之外的每一处读取都计为违规，只有登记在
/// `_declaredExceptions` 里的声明式能力表放行。
bool fushiSkinHas(BuildContext context, FushiSkinOnly only) => switch (only) {
  FushiSkinOnly.material => !isGlassDesign(context),
  FushiSkinOnly.apple => isGlassDesign(context),
};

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
    required this.menuChevron,
    required this.completedStatus,
    required this.neutralFill,
    required this.placeholderFill,
    required this.inputFill,
    required this.barDivider,
    required this.conflictOutline,
    required this.playerPageBackground,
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

  /// 打开下一层的菜单行 / 工作台行行尾 chevron：Apple label / MD3
  /// onSurfaceVariant。
  final Color menuChevron;

  /// 「已完成」状态字形（下载任务等的生命周期图标）：Apple 语义绿 success（单色
  /// 强调色在 Apple 下是黑 / 白，不表达成功）/ MD3 primary。
  final Color completedStatus;

  /// 无色调的中性小胶囊底：Apple systemFill / MD3 surfaceContainerHigh。
  final Color neutralFill;

  /// 缺图占位（无头像首字等）的中性底：Apple systemFill / MD3 搜索面色阶
  /// （[FushiSurfaceColors.search]）。
  final Color placeholderFill;

  /// 未编辑态输入框 / 地址栏的底：Apple tertiarySystemFill（Safari 地址栏）/ MD3
  /// surfaceContainerHighest。
  final Color inputFill;

  /// 工具条 / 标签栏底边的分隔线：Apple 系统 separator（本身带 alpha 的发丝线色）/
  /// MD3 30% outline（墨水屏实心 outline：30% alpha 合成抖动灰）。
  final Color barDivider;

  /// 冲突条目卡的描边：Apple destructive 45% 细描边（不铺粉色错误底块）/ MD3
  /// errorContainer。
  final Color conflictOutline;

  /// 播放页整页底：Apple 页面底 surface（顶栏恒透明，整页黑底会让它变成黑条）/
  /// MD3 黑底（深色浮动胶囊浮在画面上方的黑带里，与原生播放器同一套）。
  final Color playerPageBackground;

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
        menuChevron: apple.label,
        completedStatus: apple.success,
        neutralFill: apple.fill,
        placeholderFill: apple.fill,
        inputFill: apple.tertiaryFill,
        barDivider: apple.separator,
        conflictOutline: apple.destructive.withValues(alpha: 0.45),
        playerPageBackground: scheme.surface,
      );
    }
    final FushiSurfaceColors surfaces = FushiDesignTokens.of(context).surfaces;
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
      menuChevron: scheme.onSurfaceVariant,
      completedStatus: scheme.primary,
      neutralFill: scheme.surfaceContainerHigh,
      placeholderFill: surfaces.search,
      inputFill: scheme.surfaceContainerHighest,
      barDivider: isEinkTheme(context)
          ? surfaces.outline
          : surfaces.outline.withValues(alpha: 0.3),
      conflictOutline: scheme.errorContainer,
      playerPageBackground: Colors.black,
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

/// 页内横幅 / 页头卡（更新提醒、「新功能」页头）的底、前景与圆角：M3E 是 [tone]
/// 的饱和容器色块（圆角 28），Apple 是实色 secondarySystemGroupedBackground 卡底
/// + 正文色（圆角 12，iOS inset grouped 口径）。
@immutable
final class FushiBannerStyle implements FushiSkinStyle {
  const FushiBannerStyle({
    required this.fill,
    required this.onFill,
    required this.radius,
  });

  static FushiBannerStyle of(BuildContext context, FushiTone tone) =>
      fushiStyleBySkin<FushiBannerStyle>(
        context,
        material: () {
          final ColorScheme cs = Theme.of(context).colorScheme;
          return FushiBannerStyle(
            fill: cs.containerOf(tone),
            onFill: cs.onContainerOf(tone),
            radius: FushiM3eShape.containerLargeRadius,
          );
        },
        apple: () => FushiBannerStyle(
          fill: appleColorsOf(context).secondaryGroupedBackground,
          onFill: FushiDesignTokens.of(context).surfaces.onSurface,
          radius: FushiBorderRadius.card,
        ),
      );

  final Color fill;
  final Color onFill;
  final BorderRadius radius;
}
