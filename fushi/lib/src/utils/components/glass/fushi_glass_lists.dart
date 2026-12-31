import 'dart:math' as math;

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoIcons, CupertinoListTileChevron;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart' show FushiFocusId;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart'
    show FushiDesignTokens;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiCard;
import 'package:fushi/src/utils/components/settings_shared.dart'
    show settingsSegmentRadius;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show
        BadgePosition,
        GlassBadge,
        GlassContainer,
        GlassDisclosureGroup,
        GlassDivider,
        GlassGroupedSection,
        GlassListTile,
        GlassSurfaceStyle,
        InheritedGlassSurfaceStyle,
        LiquidRoundedSuperellipse,
        LiquidVerticalRoundedSuperellipse,
        SliverGlassGroupedSection;

export 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';

// 列表与容器族（ListTile / ExpansionTile / Divider / VerticalDivider / Card /
// Badge）的「设计系统分派」包装：构造参数与 Material 原控件逐个同名同型（含
// 命名构造器），调用点只改类名。MD3 下原样构造原控件；Apple 下由
// `liquid_glass_widgets` 的内容层组件渲染，一律取它们的 **solid** 表面——列表行
// [GlassListTile]、折叠组 [GlassDisclosureGroup]、分隔线 [GlassDivider]、卡片
// `GlassContainer.card`（库里 GlassCard 已弃用、转发到它）、分组
// [GlassGroupedSection]、角标 [GlassBadge]。玻璃只给浮在内容上的导航与控件层。
//
// 命名：仓库已有共享组件 `FushiListTile`（fushi_list_tile.dart）、
// `FushiDivider`（fushi_divider.dart）、`FushiCard` / `FushiBadge`
// （fushi_material_components.dart），所以这四个包装加 `Control` 后缀：
// [FushiListTileControl] / [FushiDividerControl] / [FushiCardControl] /
// [FushiBadgeControl]。

// ─────────────────────── Apple 26 内容层原语 ───────────────────────

/// Apple 分组里设置行的水平内边距 = [FushiAppleMetrics.rowHorizontal]，与分隔线、
/// 分组标题、输入行同一个值（各取各的会让同组几行文字左右错开）。Fushi
/// 设计的分组也用；墨水屏时 null（调用方用各自的默认）。
double? settingsAppleRowInset(BuildContext context) =>
    usesAppleContentLayer(context)
    ? FushiAppleMetrics.of(context).rowHorizontal
    : null;

/// Apple 26 内容层（inset grouped 列表 / 卡片）的度量，按平台分两档：
/// 触屏（iOS / Android）取 iOS 26 的 inset grouped 尺寸，桌面取 macOS 26 的
/// 紧凑尺寸。按 [ThemeData.platform] 判，测试可经主题覆盖平台。
@immutable
class FushiAppleMetrics {
  const FushiAppleMetrics._({
    required this.desktop,
    this.form = false,
    this.scale = 1.0,
  });

  ///
  /// 桌面平台的窄窗（宽 < [kFushiAppleCompactMetricsWidth]）版面就是 iOS 的单列
  /// （设置首页窄屏 = iOS「设置」），取 iOS 档：行高、字号、卡片圆角与 iOS 27
  /// inset grouped 一致（用户 2026-11-24 对照 iOS 27 截图）。
  factory FushiAppleMetrics.of(BuildContext context) {
    if (!fushiAppleUsesMacMetrics(context)) {
      return const FushiAppleMetrics._(desktop: false);
    }
    return FushiAppleMetrics._(
      desktop: true,
      form: FushiAppleFormScope.activeOf(context),
      scale: fushiAppleMacScale(context),
    );
  }

  /// 固定 iOS 档（不随窗口 / 平台换档、不放大）：给自带固定度量的媒体面用
  /// （如照 Niratan 逐值复刻的歌词播放器），其余一律 [FushiAppleMetrics.of]。
  static const FushiAppleMetrics ios = FushiAppleMetrics._(desktop: false);

  /// 按主题平台取档（没有 BuildContext 的装配点用；与 [FushiAppleMetrics.of] 同一判据）。
  factory FushiAppleMetrics.forPlatform(TargetPlatform platform) {
    return FushiAppleMetrics._(
      desktop:
          platform != TargetPlatform.iOS &&
          platform != TargetPlatform.android &&
          platform != TargetPlatform.fuchsia,
    );
  }

  /// 桌面档（macOS / Windows / Linux）。
  final bool desktop;

  /// macOS 27「系统设置」grouped form 档：桌面档且在 [FushiAppleFormScope] 里
  /// （设置宽屏主从的详情窗格）。行内边距收到 10、说明 / 脚注 11 号，内容全宽
  /// （用户 2026-11-24），分组卡换 form 底色 + 0.5 px 描边。
  final bool form;

  /// macOS 档尺寸的放大系数（[fushiAppleMacScale]）：Mac 上 1.0，Windows /
  /// Linux 宽窗放大；iOS 档恒 1.0。下面所有尺寸 getter 都已乘过它。
  final double scale;

  /// 列表行最小高：iOS 27 inset grouped 行 52pt，macOS 27 grouped form 单行 40。
  double get rowMinHeight => (desktop ? 40 : 52) * scale;

  /// 行的水平内边距：iOS inset grouped 16；macOS 27 grouped form 10。
  double get rowHorizontal => (form ? 10 : 16) * scale;

  /// 行的竖直内边距：只在多行（带副标题）时撑高，单行靠 [rowMinHeight]。
  double get rowVertical => (desktop ? 6 : 8) * scale;

  /// 行标题字号：iOS body 17，macOS 27 系统设置 body 13。
  double get titleSize => (desktop ? 13 : 17) * scale;

  /// 行副标题字号：iOS subheadline 15，macOS 27 系统设置说明 11。
  double get subtitleSize => (desktop ? 11 : 15) * scale;

  /// 分组脚注字号：iOS footnote 13；macOS 27 grouped form 的组尾说明 11。
  double get footnoteSize => (form ? 11 : 13) * scale;

  /// grouped form 的内容底（详情窗格，macOS 27 窗口底）：深 #1E1E1E、浅 #F5F5F5。
  Color formBackground(BuildContext context) =>
      Theme.of(context).colorScheme.brightness == Brightness.dark
      ? const Color(0xFF1E1E1E)
      : const Color(0xFFF5F5F5);

  /// grouped form 的分组框底：深 #2A2A2A、浅白。
  Color formGroupBackground(BuildContext context) =>
      Theme.of(context).colorScheme.brightness == Brightness.dark
      ? const Color(0xFF2A2A2A)
      : const Color(0xFFFFFFFF);

  /// 行首图标尺寸。
  double get leadingIconSize => (desktop ? 18 : 22) * scale;

  /// 行尾 chevron 尺寸（列表行以外、自己排版的地方用）。
  double get chevronSize => (desktop ? 13 : 15) * scale;

  /// 行首件与文字的间距（[GlassListTile] 的定值）。
  double get leadingGap => 12;

  /// 行首件宽 [leadingWidth] 的列表行，文字起点距行左缘多远（分隔线缩进用）：
  /// [GlassListTile] 的行首槽至少 28 宽，后接 [leadingGap]。
  double textInset(double leadingWidth) =>
      rowHorizontal + (leadingWidth < 28 ? 28 : leadingWidth) + leadingGap;

  /// 卡片 / 分组圆角：恒取 iOS 27 inset grouped 的 26（与屏幕圆角同心的胶囊感），
  /// 桌面档也不换成 macOS 的 10、不乘 [scale]——两套设计系统的分组卡 / 首页卡
  /// 同一个圆角（2026-12-15 用户：以 iOS 档的大圆角为准，Fushi 与 Cupertino 一致）。
  double get groupRadius => 26;

  /// 分组之间的竖直间距（分组标题在这段间距里）：iOS 27 ≈ 22。
  double get groupSpacing => (desktop ? 20 : 22) * scale;

  /// 设置页行首「彩色圆角方块」图标底的边长。
  double get iconTileSize => (desktop ? 22 : 29) * scale;

  /// 分组 / 卡片圆角。
  BorderRadius get groupBorderRadius => BorderRadius.circular(groupRadius);

  /// 行标题样式：label 色、常规字重；去掉 MD3 bodyLarge 的 0.5 字距。
  TextStyle titleStyle(BuildContext context) =>
      (Theme.of(context).textTheme.bodyLarge ?? const TextStyle()).copyWith(
        fontSize: titleSize,
        fontWeight: FontWeight.w400,
        letterSpacing: 0,
        height: 1.25,
        color: appleColorsOf(context).label,
      );

  /// 行副标题样式：secondaryLabel 色。
  TextStyle subtitleStyle(BuildContext context) =>
      (Theme.of(context).textTheme.bodyMedium ?? const TextStyle()).copyWith(
        fontSize: subtitleSize,
        fontWeight: FontWeight.w400,
        letterSpacing: 0,
        height: 1.3,
        color: appleColorsOf(context).secondaryLabel,
      );

  /// 分组标题 / 脚注样式：13 号 secondaryLabel。
  TextStyle footnoteStyle(BuildContext context) =>
      (Theme.of(context).textTheme.bodySmall ?? const TextStyle()).copyWith(
        fontSize: footnoteSize,
        fontWeight: FontWeight.w400,
        letterSpacing: 0,
        height: 1.3,
        color: appleColorsOf(context).secondaryLabel,
      );
}

/// 桌面平台窗口宽于此值才用 macOS 紧凑度量（见 [fushiAppleUsesMacMetrics]）。
const double kFushiAppleCompactMetricsWidth = 600;

/// Apple 设计系统「iOS 档 / macOS 档」的**唯一判据**（用户 2026-11-24：窄屏 =
/// iOS，宽屏 = macOS）：主题平台是桌面（macOS / Windows / Linux）且窗口宽
/// ≥ [kFushiAppleCompactMetricsWidth] 才是 macOS 档；触屏平台（iOS / Android /
/// Fuchsia）任何宽度、桌面窄窗（< 600）都是 iOS 档。拿不到 MediaQuery 时按
/// 平台判。[FushiAppleMetrics.of]、`fushiAppleCompact`、`adaptiveModalSheet`
/// 的桌面 sheet 判断都委托这里，不另写平台 / 宽度判断。
bool fushiAppleUsesMacMetrics(BuildContext context) {
  if (!FushiAppleMetrics.forPlatform(Theme.of(context).platform).desktop) {
    return false;
  }
  final double? width = MediaQuery.maybeSizeOf(context)?.width;
  return width == null || width >= kFushiAppleCompactMetricsWidth;
}

/// 选择类控件（开关 / 滑条 / 勾选 / 单选 / 分段）是否取 macOS 紧凑尺寸：只有 Apple
/// 设计系统的桌面宽窗。Fushi 设计不分平台一律 iPhone 尺寸（用户「以 iPhone 为准」），
/// 与它 36–40 高的按钮、胶囊放在一起才协调。
bool fushiControlsUseMacMetrics(BuildContext context) =>
    isGlassDesign(context) && fushiAppleUsesMacMetrics(context);

/// macOS 档在非 Mac 桌面（Windows / Linux）上的统一放大系数。macOS 原生数值
/// （正文 13、控件高 22–28、菜单行 24、列表行 40）是给 Mac Retina + SF 定的，
/// Windows 上配 Segoe UI / 微软雅黑显得又小又挤（用户 2026-11-24 拍板：
/// Windows / Linux 上 macOS 档整体放大，Mac 不变）。13 → 15、22 → 25.3、
/// 40 → 46。
const double kFushiAppleMacScaleNonMac = 1.15;

/// Apple macOS 档尺寸（字号、控件高、行高、内边距、图标、圆角）的**唯一**放大
/// 系数：iOS 档（[fushiAppleUsesMacMetrics] 为 false）恒 1.0；macOS 档在主题
/// 平台为 macOS 时 1.0，其余桌面平台（Windows / Linux）为
/// [kFushiAppleMacScaleNonMac]。只放大 Apple 控件与 chrome，不碰正文排版的
/// textScaler；调用点不另写平台判断。
double fushiAppleMacScale(BuildContext context) {
  if (!fushiAppleUsesMacMetrics(context)) return 1.0;
  return Theme.of(context).platform == TargetPlatform.macOS
      ? 1.0
      : kFushiAppleMacScaleNonMac;
}

/// 子树按 macOS 27「系统设置」grouped form 排版（[FushiAppleMetrics.form]）。
/// 只在桌面档生效：窄窗（< [kFushiAppleCompactMetricsWidth]）仍是 iOS 档。
/// 纯度量作用域，本身不画任何东西（与设计系统分派无关）。
class FushiAppleFormScope extends InheritedWidget {
  const FushiAppleFormScope({required super.child, super.key});

  /// [context] 是否在 grouped form 作用域里。
  static bool activeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FushiAppleFormScope>() != null;

  @override
  bool updateShouldNotify(FushiAppleFormScope oldWidget) => false;
}

/// 物理 1px 的细线粗细（Apple 的 hairline：1 / 屏幕缩放，2x 屏即 0.5pt）。
double fushiHairline(BuildContext context) =>
    1 / MediaQuery.devicePixelRatioOf(context);

/// 可导航行的行尾 chevron：cupertino_ui 的 [CupertinoListTileChevron]（RTL 下
/// 自动镜像）。
class FushiAppleChevron extends StatelessWidget {
  const FushiAppleChevron({super.key});

  @override
  Widget build(BuildContext context) => const CupertinoListTileChevron();
}

/// 选择型列表（单选 / 多选）选中项的行尾强调色对勾（iOS / macOS 菜单与设置
/// 选择列表口径）。导航型列表的选中用强调色实底，不用它。
class FushiAppleCheckmark extends StatelessWidget {
  const FushiAppleCheckmark({super.key});

  @override
  Widget build(BuildContext context) {
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    return FushiIcon(
      CupertinoIcons.checkmark_alt,
      size: metrics.desktop ? 16 * metrics.scale : 20,
      color: appleColorsOf(context).accent,
    );
  }
}

// ─────────────────────── MD3 内容层规格 ───────────────────────

/// MD3 列表行状态层 / 选中底的圆角（行在容器里左右内缩，不顶到容器边）。
const double kFushiMd3RowRadius = 12;

/// MD3 列表行状态层的水平内缩：行内容的起点仍在容器边 16 处（内边距相应减去
/// 这一段），只有高亮块比容器窄一圈。
const double kFushiMd3RowInset = 4;

/// MD3（M3E）卡片圆角（FushiCard / FushiCardControl 同一个值）：M3E 形状分级
/// 的「卡」档 [FushiM3eShape.card]（大容器 28 / 卡 20 / 小件 12）。
const double kFushiMd3CardRadius = FushiM3eShape.card;

/// M3E 卡片默认形状（FushiCardControl 没给 shape 时用，不再交给 cardTheme 的
/// 旧 16 圆角）。
const ShapeBorder _kM3eCardShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(kFushiMd3CardRadius)),
);

/// MD3 内容层（卡片、列表行）的柔和状态层：悬停 onSurface 8%、按下 / 焦点
/// 10%。比控件的 [WidgetState] 默认层更轻，成片的列表扫过去不跳。
WidgetStateProperty<Color?> fushiMd3ContentStateLayer(ColorScheme cs) {
  return WidgetStateProperty.resolveWith((Set<WidgetState> states) {
    if (states.contains(WidgetState.pressed) ||
        states.contains(WidgetState.focused)) {
      return cs.onSurface.withValues(alpha: 0.10);
    }
    if (states.contains(WidgetState.hovered)) {
      return cs.onSurface.withValues(alpha: 0.08);
    }
    return null;
  });
}

/// 任意内容的 Apple 实色可点面（只管交互状态，不排版；列表行的排版由
/// [GlassListTile] 做）：按下 = systemFill 高亮、桌面悬停 = tertiaryFill、
/// 键盘 / 手柄焦点 = 强调色 2px 描边，选中 = [selectedBackground]（默认
/// secondaryFill；导航列表传强调色实底，选择列表传透明、改用行尾对勾）。
///
/// 焦点契约与 Material 行一致：[focusable] 时自身是一个 Tab 停靠点，Enter /
/// 手柄 A 经 [ActivateIntent] 触发 [onTap]；外层已有焦点目标（FushiFocusTarget）
/// 的调用点传 `focusable: false`，避免一行两个停靠点。树结构恒定：focusable /
/// enabled / selected 只改参数、不增删层，切换时行内子树（Switch 等）不重挂。
///
/// 不直接用库行的 onTap：[GlassListTile] 给了 onTap 就在内部自建一个关不掉、也
/// 换不掉的焦点节点（没有 focusNode / autofocus / focusable / 禁用态 / 悬停 /
/// 选中底），套在 FushiFocusTarget 里会变成一行两个停靠点；cupertino_ui 的
/// CupertinoListTile 没有键盘焦点与长按，且最小高写死 44。
class FushiAppleRow extends StatefulWidget {
  const FushiAppleRow({
    required this.child,
    super.key,
    this.onTap,
    this.onLongPress,
    this.enabled = true,
    this.selected = false,
    this.focusable = true,
    this.focusNode,
    this.autofocus = false,
    this.onFocusChange,
    this.borderRadius,
    this.background,
    this.selectedBackground,
    this.mouseCursor,
    this.stateBackground = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool enabled;
  final bool selected;

  /// false = 行不参与焦点遍历（外层焦点目标负责 Tab / Enter）。
  final bool focusable;
  final FocusNode? focusNode;
  final bool autofocus;
  final ValueChanged<bool>? onFocusChange;
  final BorderRadius? borderRadius;

  /// 常态底色；null = 透明（行坐在分组卡上）。
  final Color? background;

  /// 选中底色；null = secondaryFill。
  final Color? selectedBackground;
  final MouseCursor? mouseCursor;

  /// false = 悬停 / 按下不铺底色（封面卡：反馈由悬停放大与材质扫光负责，
  /// 铺一块灰底会在封面后面露出卡片轮廓）。
  final bool stateBackground;

  @override
  State<FushiAppleRow> createState() => _FushiAppleRowState();
}

class _FushiAppleRowState extends State<FushiAppleRow> {
  bool _pressed = false;
  bool _hovered = false;
  bool _focusHighlight = false;

  bool get _interactive =>
      widget.enabled && (widget.onTap != null || widget.onLongPress != null);

  void _setHovered(bool value) {
    if (_hovered == value || !mounted) return;
    setState(() => _hovered = value);
  }

  void _setPressed(bool value) {
    if (_pressed == value || !mounted) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final bool interactive = _interactive;
    // 选中底色为透明（选择型列表：选中只靠行尾对勾）时，选中不压住悬停 / 按下
    // 反馈——否则当前项悬停没有任何反应。
    final Color selectedBg = widget.selectedBackground ?? apple.secondaryFill;
    final bool paintSelected = widget.selected && selectedBg.a > 0;
    // 没有底色时停在「高亮色的全透明」上，不用 [Colors.transparent]：那是透明的黑，
    // 不透明的高亮渐变过去，半路会发黑。
    final Color? given = widget.background;
    final Color rest = given == null || given.a == 0
        ? apple.fill.withValues(alpha: 0)
        : given;
    final Color background = !interactive || !widget.stateBackground
        ? (paintSelected ? selectedBg : rest)
        : _pressed
        ? apple.fill
        : paintSelected
        ? selectedBg
        : _hovered
        ? apple.tertiaryFill
        : rest;
    final BorderRadius radius = widget.borderRadius ?? BorderRadius.zero;
    final Widget row = Semantics(
      button: interactive && widget.onTap != null,
      selected: widget.selected,
      enabled: widget.enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: interactive ? (_) => _setPressed(true) : null,
        onTapUp: interactive ? (_) => _setPressed(false) : null,
        onTapCancel: interactive ? () => _setPressed(false) : null,
        onTap: interactive ? widget.onTap : null,
        onLongPress: interactive ? widget.onLongPress : null,
        child: AnimatedContainer(
          // 按下即亮、松开淡出（iOS 单元格的高亮节奏）。
          duration: _pressed
              ? Duration.zero
              : fushiMotionDuration(context, Durations.short4),
          curve: Curves.easeOut,
          decoration: BoxDecoration(color: background, borderRadius: radius),
          foregroundDecoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: _focusHighlight ? apple.accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: widget.child,
        ),
      ),
    );
    // 没有任何点按回调的行是纯内容行（典型：可点的卡片 / 分组格里的一行文字）：不挂
    // FocusableActionDetector——它关着也会留一个取不到焦点的 Focus 节点，挡在外层
    // 真正的焦点目标前面（`Focus.of` / 焦点归属取到这颗死节点）。与 M3E 行
    // （onTap == null 时不挂 InkWell）同一口径。只看回调有无、不看 [enabled]：
    // 启用态切换不重挂行内容。
    if (widget.onTap == null && widget.onLongPress == null) return row;
    // 焦点归外层管的行（[focusable] = false）同理不留焦点节点，只跟踪悬停。
    if (!widget.focusable) {
      return MouseRegion(
        cursor: interactive
            ? (widget.mouseCursor ?? SystemMouseCursors.click)
            : MouseCursor.defer,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: row,
      );
    }
    return FocusableActionDetector(
      enabled: interactive && widget.onTap != null,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onFocusChange: widget.onFocusChange,
      onShowFocusHighlight: (bool value) {
        if (mounted && value != _focusHighlight) {
          setState(() => _focusHighlight = value);
        }
      },
      onShowHoverHighlight: _setHovered,
      mouseCursor: interactive
          ? (widget.mouseCursor ?? SystemMouseCursors.click)
          : MouseCursor.defer,
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            if (_interactive) widget.onTap?.call();
            return null;
          },
        ),
      },
      child: row,
    );
  }
}

/// Apple 的实色卡片 / 分组面：库的 `GlassContainer.card` solid 表面（连续曲率
/// 圆角、无阴影、不走着色器），底色默认 secondarySystemGroupedBackground。
///
/// 卡内挂一个透明 [Material]，行内 InkWell 的墨水画在卡片上；并把
/// [InheritedGlassSurfaceStyle] 还原成 glass——solid 卡会让里面没写明表面的库
/// 按钮 / chip 全变实色，而本应用的控件表面由「玻璃画质」档位决定。
class FushiAppleGroupSurface extends StatelessWidget {
  const FushiAppleGroupSurface({
    required this.child,
    super.key,
    this.color,
    this.borderRadius,
    this.side,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget? child;

  /// null = secondaryGroupedBackground。
  final Color? color;

  /// null = [FushiAppleMetrics.groupBorderRadius]。库的形状只分上 / 下两档
  /// 圆角，左右不同的取较大者。
  final BorderRadius? borderRadius;
  final BorderSide? side;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final BorderRadius radius =
        borderRadius ?? FushiAppleMetrics.of(context).groupBorderRadius;
    return GlassContainer.card(
      surfaceStyle: GlassSurfaceStyle.solid,
      padding: EdgeInsets.zero,
      color: color ?? appleColorsOf(context).secondaryGroupedBackground,
      shape: LiquidVerticalRoundedSuperellipse(
        topRadius: math.max(radius.topLeft.x, radius.topRight.x),
        bottomRadius: math.max(radius.bottomLeft.x, radius.bottomRight.x),
        side: side ?? BorderSide.none,
      ),
      clipBehavior: clipBehavior,
      child: InheritedGlassSurfaceStyle(
        surfaceStyle: GlassSurfaceStyle.glass,
        child: Material(type: MaterialType.transparency, child: child),
      ),
    );
  }
}

/// [GlassListTile] 的行首件：保持自身尺寸居中（库的行首槽强制最小宽 28，直接放
/// 会把色点 / 小徽章横向拉扁），图标尺寸与颜色取 app 的。
Widget fushiGlassTileLeading({
  required Widget child,
  required Color color,
  required double iconSize,
  TextStyle? textStyle,
}) => Center(
  widthFactor: 1,
  heightFactor: 1,
  child: IconTheme.merge(
    data: IconThemeData(color: color, size: iconSize),
    child: DefaultTextStyle.merge(
      style: (textStyle ?? const TextStyle()).copyWith(color: color),
      child: child,
    ),
  ),
);

/// 分隔线粗细：调用点给的 ≤ 1 的值（MD3 的 0.5 / 1 细线）一律收成物理 1px，
/// 只有显式更粗的（强调用）照给。
double _hairlineThickness(BuildContext context, double? requested) {
  final double hairline = fushiHairline(context);
  if (requested == null || requested <= 1) return hairline;
  return requested;
}

// ───────────────────────────── ListTile ─────────────────────────────

/// [ListTile] 的设计系统分派版。
///
/// Apple 下是库的 [GlassListTile] 排版（行首件 / 标题 / 副标题 / 行尾件），外面
/// 是 [FushiAppleRow] 的交互面：悬停 = tertiaryFill、按下 = systemFill；选中 =
/// 行尾强调色对勾（选择型，默认），调用点给了 selectedTileColor 时 = 整行铺该
/// 底色（导航型）；键盘 / 手柄焦点画强调色描边。行自身是 Tab 停靠点，Enter /
/// 手柄 A → ActivateIntent 触发 onTap。行首 / 行尾件恒竖直居中，
/// [titleAlignment] / [horizontalTitleGap] 只对 MD3 生效。
///
/// MD3 下是原生 [ListTile]（形状 / 选中色由 listTileTheme 给：内缩 12 圆角
/// 状态层、secondaryContainer 选中底 + onSecondaryContainer 前景），左右各
/// 内缩 [kFushiMd3RowInset]，文字起点仍在 16。
class FushiListTileControl extends StatelessWidget {
  const FushiListTileControl({
    super.key,
    this.leading,
    this.title,
    this.subtitle,
    this.trailing,
    this.isThreeLine,
    this.dense,
    this.visualDensity,
    this.shape,
    this.style,
    this.selectedColor,
    this.iconColor,
    this.textColor,
    this.titleTextStyle,
    this.subtitleTextStyle,
    this.leadingAndTrailingTextStyle,
    this.contentPadding,
    this.enabled = true,
    this.onTap,
    this.onLongPress,
    this.onFocusChange,
    this.mouseCursor,
    this.selected = false,
    this.focusColor,
    this.hoverColor,
    this.splashColor,
    this.focusNode,
    this.autofocus = false,
    this.tileColor,
    this.selectedTileColor,
    this.enableFeedback,
    this.horizontalTitleGap,
    this.minVerticalPadding,
    this.minLeadingWidth,
    this.minTileHeight,
    this.titleAlignment,
    this.internalAddSemanticForOnTap = true,
    this.statesController,
  });

  final Widget? leading;
  final Widget? title;
  final Widget? subtitle;
  final Widget? trailing;
  final bool? isThreeLine;
  final bool? dense;
  final VisualDensity? visualDensity;
  final ShapeBorder? shape;
  final ListTileStyle? style;
  final Color? selectedColor;
  final Color? iconColor;
  final Color? textColor;
  final TextStyle? titleTextStyle;
  final TextStyle? subtitleTextStyle;
  final TextStyle? leadingAndTrailingTextStyle;
  final EdgeInsetsGeometry? contentPadding;
  final bool enabled;
  final GestureTapCallback? onTap;
  final GestureLongPressCallback? onLongPress;
  final ValueChanged<bool>? onFocusChange;
  final MouseCursor? mouseCursor;
  final bool selected;
  final Color? focusColor;
  final Color? hoverColor;
  final Color? splashColor;
  final FocusNode? focusNode;
  final bool autofocus;
  final Color? tileColor;
  final Color? selectedTileColor;
  final bool? enableFeedback;
  final double? horizontalTitleGap;
  final double? minVerticalPadding;
  final double? minLeadingWidth;
  final double? minTileHeight;
  final ListTileTitleAlignment? titleAlignment;
  final bool internalAddSemanticForOnTap;
  final WidgetStatesController? statesController;

  @override
  Widget build(BuildContext context) {
    // 内容层（[usesAppleContentLayer]）：Apple 设计系统与 Fushi 设计都是 iOS 行，
    // 只有墨水屏走下面的 Material ListTile（2026-12-15 用户）。
    if (usesAppleContentLayer(context)) return _GlassListTileHost(config: this);
    // MD3：状态层 / 选中底是内缩的 12 圆角块（listTileTheme 给形状与选中色），
    // 行左右各让出 [kFushiMd3RowInset]，内边距相应减去同样一段，文字起点仍在
    // 容器边 16 处。调用点自己给了 contentPadding / 整行底色（tileColor，要顶满
    // 容器）或墨水屏时不内缩，与以前一致。
    final bool inset =
        contentPadding == null && tileColor == null && !isEinkTheme(context);
    final Widget tile = ListTile(
      leading: leading,
      title: title,
      subtitle: subtitle,
      trailing: trailing,
      isThreeLine: isThreeLine,
      dense: dense,
      visualDensity: visualDensity,
      // M3E：选中行的高亮块形变到 corner-large（16），静止 / 悬停沿用主题 12。
      shape:
          shape ??
          (selected && !isEinkTheme(context)
              ? const RoundedRectangleBorder(
                  borderRadius: BorderRadius.all(
                    Radius.circular(FushiM3eShape.listActive),
                  ),
                )
              : null),
      style: style,
      selectedColor: selectedColor,
      iconColor: iconColor,
      textColor: textColor,
      titleTextStyle: titleTextStyle,
      subtitleTextStyle: subtitleTextStyle,
      leadingAndTrailingTextStyle: leadingAndTrailingTextStyle,
      contentPadding: inset
          ? const EdgeInsetsDirectional.symmetric(
              horizontal: 16 - kFushiMd3RowInset,
            )
          : contentPadding,
      enabled: enabled,
      onTap: onTap,
      onLongPress: onLongPress,
      onFocusChange: onFocusChange,
      mouseCursor: mouseCursor,
      selected: selected,
      focusColor: focusColor,
      hoverColor: hoverColor,
      splashColor: splashColor,
      focusNode: focusNode,
      autofocus: autofocus,
      tileColor: tileColor,
      selectedTileColor: selectedTileColor,
      enableFeedback: enableFeedback,
      horizontalTitleGap: horizontalTitleGap,
      minVerticalPadding: minVerticalPadding,
      minLeadingWidth: minLeadingWidth,
      minTileHeight: minTileHeight,
      titleAlignment: titleAlignment,
      internalAddSemanticForOnTap: internalAddSemanticForOnTap,
      statesController: statesController,
    );
    if (!inset) return tile;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: kFushiMd3RowInset),
      child: tile,
    );
  }
}

class _GlassListTileHost extends StatelessWidget {
  const _GlassListTileHost({required this.config});

  final FushiListTileControl config;

  @override
  Widget build(BuildContext context) {
    final FushiListTileControl c = config;
    final FushiAppleColors apple = appleColorsOf(context);
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);

    final bool enabled = c.enabled;
    final bool selected = c.selected;
    final Color disabled = apple.tertiaryLabel;
    // 选中态两种口径（与设置侧栏 / 菜单一致）：
    // - 调用点给了 selectedTileColor = 导航型（「当前位置」）：整行铺那个底色；
    // - 否则 = 选择型（单选 / 多选列表，ListTile 的绝大多数用法）：不铺底、不
    //   加粗，行尾强调色对勾（调用点自己给了 trailing 就用它的）。
    final bool navSelected = selected && c.selectedTileColor != null;
    final bool autoCheck = selected && !navSelected && c.trailing == null;
    // 选中前景：调用点显式给的 selectedColor 优先，否则不变色（选中信号是
    // 对勾 / 底色，不是彩色文字）。
    final Color titleColor = !enabled
        ? disabled
        : selected && c.selectedColor != null
        ? c.selectedColor!
        : (c.textColor ?? apple.label);
    final Color subtitleColor = !enabled
        ? disabled
        : (c.textColor ?? apple.secondaryLabel);
    // 行首图标：强调色（iOS 列表图标口径）；行尾附件：secondaryLabel。
    final Color leadingColor = !enabled
        ? disabled
        : selected && c.selectedColor != null
        ? c.selectedColor!
        : (c.iconColor ?? apple.accent);
    final Color trailingColor = !enabled
        ? disabled
        : (c.iconColor ?? apple.secondaryLabel);
    final Widget? leading = c.leading;
    final Widget? trailingWidget = autoCheck
        ? const FushiAppleCheckmark()
        : c.trailing;

    final TextStyle titleStyle = metrics
        .titleStyle(context)
        .merge(c.titleTextStyle)
        .copyWith(color: titleColor);
    final TextStyle subtitleStyle = metrics
        .subtitleStyle(context)
        .merge(c.subtitleTextStyle)
        .copyWith(color: subtitleColor);
    final TextStyle trailingStyle = metrics
        .titleStyle(context)
        .merge(c.leadingAndTrailingTextStyle)
        .copyWith(color: trailingColor);

    final EdgeInsetsGeometry padding =
        (c.contentPadding ??
                EdgeInsetsDirectional.symmetric(
                  horizontal: metrics.rowHorizontal,
                ))
            .add(
              EdgeInsets.symmetric(
                vertical: c.minVerticalPadding ?? metrics.rowVertical,
              ),
            );
    final double minHeight = c.minTileHeight ?? metrics.rowMinHeight;

    final BorderRadius radius = _cornerRadius(c.shape) != null
        ? BorderRadius.circular(_cornerRadius(c.shape)!)
        : BorderRadius.zero;
    return FushiAppleRow(
      onTap: c.onTap,
      onLongPress: c.onLongPress,
      enabled: enabled,
      selected: selected,
      focusNode: c.focusNode,
      autofocus: c.autofocus,
      onFocusChange: c.onFocusChange,
      mouseCursor: c.mouseCursor,
      borderRadius: radius,
      background: c.tileColor,
      selectedBackground: navSelected
          ? c.selectedTileColor
          : Colors.transparent,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: GlassListTile(
          contentPadding: padding,
          titleStyle: titleStyle,
          subtitleStyle: subtitleStyle,
          leading: leading == null
              ? null
              : ConstrainedBox(
                  constraints: BoxConstraints(minWidth: c.minLeadingWidth ?? 0),
                  child: fushiGlassTileLeading(
                    color: leadingColor,
                    iconSize: metrics.leadingIconSize,
                    textStyle: trailingStyle,
                    child: leading,
                  ),
                ),
          title: c.title ?? const SizedBox.shrink(),
          subtitle: c.subtitle,
          trailing: trailingWidget == null
              ? null
              : IconTheme.merge(
                  data: IconThemeData(color: trailingColor),
                  child: DefaultTextStyle.merge(
                    style: trailingStyle,
                    child: trailingWidget,
                  ),
                ),
        ),
      ),
    );
  }
}

// ─────────────────────────── ExpansionTile ───────────────────────────

/// [ExpansionTile] 的设计系统分派版。
///
/// Apple：库的 [GlassDisclosureGroup]（展开动画、展开态语义、收起后子项退出键盘
/// 焦点），表头经它的 headerBuilder 换成 [FushiListTileControl]（Tab 可达、Enter /
/// 手柄 A 展开收起），行尾是披露箭头。时长与曲线取 expansionAnimationStyle，默认
/// 用库的 250ms easeInOutCubic（反向曲线由库取镜像，不单独配）。
/// [ExpansibleController]、initiallyExpanded、maintainState（默认收起即卸载子项，
/// 不建不可见的内容）、onExpansionChanged 语义与原控件一致。
class FushiExpansionTile extends StatelessWidget {
  const FushiExpansionTile({
    super.key,
    this.leading,
    required this.title,
    this.subtitle,
    this.onExpansionChanged,
    this.children = const <Widget>[],
    this.trailing,
    this.showTrailingIcon = true,
    this.initiallyExpanded = false,
    this.maintainState = false,
    this.tilePadding,
    this.expandedCrossAxisAlignment,
    this.expandedAlignment,
    this.childrenPadding,
    this.backgroundColor,
    this.collapsedBackgroundColor,
    this.textColor,
    this.collapsedTextColor,
    this.iconColor,
    this.collapsedIconColor,
    this.shape,
    this.collapsedShape,
    this.clipBehavior,
    this.controlAffinity,
    this.controller,
    this.dense,
    this.splashColor,
    this.visualDensity,
    this.minTileHeight,
    this.enableFeedback = true,
    this.enabled = true,
    this.expansionAnimationStyle,
    this.internalAddSemanticForOnTap = false,
    this.statesController,
  });

  final Widget? leading;
  final Widget title;
  final Widget? subtitle;
  final ValueChanged<bool>? onExpansionChanged;
  final List<Widget> children;
  final Widget? trailing;
  final bool showTrailingIcon;
  final bool initiallyExpanded;
  final bool maintainState;
  final EdgeInsetsGeometry? tilePadding;
  final CrossAxisAlignment? expandedCrossAxisAlignment;
  final AlignmentGeometry? expandedAlignment;
  final EdgeInsetsGeometry? childrenPadding;
  final Color? backgroundColor;
  final Color? collapsedBackgroundColor;
  final Color? textColor;
  final Color? collapsedTextColor;
  final Color? iconColor;
  final Color? collapsedIconColor;
  final ShapeBorder? shape;
  final ShapeBorder? collapsedShape;
  final Clip? clipBehavior;
  final ListTileControlAffinity? controlAffinity;
  final ExpansibleController? controller;
  final bool? dense;
  final Color? splashColor;
  final VisualDensity? visualDensity;
  final double? minTileHeight;
  final bool? enableFeedback;
  final bool enabled;
  final AnimationStyle? expansionAnimationStyle;
  final bool internalAddSemanticForOnTap;
  final WidgetStatesController? statesController;

  @override
  Widget build(BuildContext context) {
    // 内容层（[usesAppleContentLayer]）：Fushi 设计也走 iOS 折叠行，墨水屏走 MD3。
    if (usesAppleContentLayer(context)) {
      return _GlassExpansionTile(config: this);
    }
    // MD3：Material 默认在展开态上下各画一条 dividerColor 线、收起态无线，
    // 一开一合整块上下跳线。改成展开 / 收起同一个无边 12 圆角形状（水波裁在
    // 圆角里），展开内容与表头留在同一块面上；展开图标仍是 Material 默认的
    // expand_more 旋转。调用点 / 主题给了形状就用它的；墨水屏保持原样（分隔线
    // 在那里是唯一的块边界）。
    final ExpansionTileThemeData expansionTheme = ExpansionTileTheme.of(
      context,
    );
    final bool softShape = !isEinkTheme(context);
    const ShapeBorder md3Shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(kFushiMd3RowRadius)),
    );
    // Expansible 把展开态存进 PageStorage，存储标识 = 从它往上到最近 PageStorage
    // 为止沿途所有 PageStorageKey。调用方没给自己的 PageStorageKey 时，这个标识
    // 和带 PageStorageKey 的祖先滚动视图完全相同（滚动写 double、展开读 bool?，
    // 互相类型转换异常，release 下整片灰色 ErrorWidget，BUG-3271）；而在它上方
    // 补任何 PageStorageKey 都会同时成为展开区内所有后代的前缀，只是把撞槽挪到
    // 展开区里的 TextField / 下拉框滚动视图身上，还让同级展开区互相串展开态。
    // Flutter 的约定是「要记忆展开态就由调用方给唯一 PageStorageKey」，所以没给
    // 时让 Expansible 落在一个只属于它的 PageStorage 边界下（标识为空，读写都是
    // no-op，不记忆、不撞槽），表头与子项再接回原 bucket，后代照旧持久化。
    final PageStorageBucket? outerBucket = key is PageStorageKey
        ? null
        : PageStorage.maybeOf(context);
    Widget? storage(Widget? child) => child == null || outerBucket == null
        ? child
        : PageStorage(bucket: outerBucket, child: child);
    final Widget tile = ExpansionTile(
      leading: storage(leading),
      title: storage(title)!,
      subtitle: storage(subtitle),
      onExpansionChanged: onExpansionChanged,
      trailing: storage(trailing),
      showTrailingIcon: showTrailingIcon,
      initiallyExpanded: initiallyExpanded,
      maintainState: maintainState,
      tilePadding: tilePadding,
      expandedCrossAxisAlignment: expandedCrossAxisAlignment,
      expandedAlignment: expandedAlignment,
      childrenPadding: childrenPadding,
      backgroundColor: backgroundColor,
      collapsedBackgroundColor: collapsedBackgroundColor,
      textColor: textColor,
      collapsedTextColor: collapsedTextColor,
      iconColor: iconColor,
      collapsedIconColor: collapsedIconColor,
      shape: shape ?? expansionTheme.shape ?? (softShape ? md3Shape : null),
      collapsedShape:
          collapsedShape ??
          expansionTheme.collapsedShape ??
          (softShape ? md3Shape : null),
      clipBehavior:
          clipBehavior ??
          expansionTheme.clipBehavior ??
          (softShape ? Clip.antiAlias : null),
      controlAffinity: controlAffinity,
      controller: controller,
      dense: dense,
      splashColor: splashColor,
      visualDensity: visualDensity,
      minTileHeight: minTileHeight,
      enableFeedback: enableFeedback,
      enabled: enabled,
      expansionAnimationStyle: expansionAnimationStyle,
      internalAddSemanticForOnTap: internalAddSemanticForOnTap,
      statesController: statesController,
      children: outerBucket == null
          ? children
          : <Widget>[
              for (final Widget child in children)
                PageStorage(
                  // 子项自带的键原样参与同级比对（与 KeyedSubtree.wrap 同口径）。
                  key: child.key == null ? null : ValueKey<Key>(child.key!),
                  bucket: outerBucket,
                  child: child,
                ),
            ],
    );
    if (outerBucket == null) return tile;
    return PageStorage(bucket: _expansionOnlyBucket, child: tile);
  }

  /// Expansible 专用的 PageStorage 边界。它的标识在这里恒为空（边界与它之间
  /// 没有 PageStorageKey），PageStorageBucket 对空标识不读不写，所以这个 bucket
  /// 永远不存任何东西；表头与子项已经接回外层 bucket，不会落到这里。
  static final PageStorageBucket _expansionOnlyBucket = PageStorageBucket();
}

class _GlassExpansionTile extends StatefulWidget {
  const _GlassExpansionTile({required this.config});

  final FushiExpansionTile config;

  @override
  State<_GlassExpansionTile> createState() => _GlassExpansionTileState();
}

class _GlassExpansionTileState extends State<_GlassExpansionTile>
    with StateResourceScope<_GlassExpansionTile> {
  static const Duration _kExpand = Duration(milliseconds: 250);

  late ExpansibleController _controller;

  /// 完全收起（收起动画也走完了）：子项卸载或移出舞台。
  late bool _closed;

  /// 展开 / 收起时长，经 [fushiMotionDuration]：墨水屏与系统「减弱动态效果」下
  /// 瞬时到位。首次 build 前由 [didChangeDependencies] 定下。
  Duration _duration = Duration.zero;

  FushiExpansionTile get _c => widget.config;

  @override
  void initState() {
    super.initState();
    _controller = _c.controller ?? ExpansibleController();
    if (_c.initiallyExpanded) _controller.expand();
    _closed = !_controller.isExpanded;
    listenTo(_controller, _onExpansionChanged, slot: #controller);
  }

  @override
  void didUpdateWidget(covariant _GlassExpansionTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    final FushiExpansionTile old = oldWidget.config;
    if (old.controller != _c.controller) {
      // 同槽位的空登记会先摘掉旧 controller 上的监听，再释放它。
      onTeardown(() {}, slot: #controller);
      if (old.controller == null) _controller.dispose();
      _controller = _c.controller ?? ExpansibleController();
      _closed = !_controller.isExpanded;
      listenTo(_controller, _onExpansionChanged, slot: #controller);
    }
    _resolveDuration();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveDuration();
  }

  void _resolveDuration() {
    _duration = fushiMotionDuration(
      context,
      _c.expansionAnimationStyle?.duration ?? _kExpand,
    );
  }

  @override
  void dispose() {
    // 先摘监听（listenTo 登记），再释放自建 controller。
    releaseResources();
    if (_c.controller == null) _controller.dispose();
    super.dispose();
  }

  void _onExpansionChanged() {
    setState(() {
      if (_controller.isExpanded) {
        _closed = false;
      } else if (_duration == Duration.zero) {
        // 零时长没有收起动画可等（[_onFadeEnd] 会在本次重建途中同步触发）。
        _closed = true;
      }
    });
    _c.onExpansionChanged?.call(_controller.isExpanded);
  }

  void _onFadeEnd() {
    if (_closed || _controller.isExpanded) return;
    setState(() => _closed = true);
  }

  void _toggle() {
    if (_controller.isExpanded) {
      _controller.collapse();
    } else {
      _controller.expand();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ExpansionTileThemeData tileTheme = ExpansionTileTheme.of(context);
    final bool expanded = _controller.isExpanded;
    final Curve curve =
        _c.expansionAnimationStyle?.curve ?? Curves.easeInOutCubic;

    final Color? textColor = expanded
        ? (_c.textColor ?? tileTheme.textColor)
        : (_c.collapsedTextColor ?? tileTheme.collapsedTextColor);
    // 行首图标与披露箭头分开配色：调用点的 iconColor 只作用于 leading，
    // 披露箭头恒为系统灰（iOS 披露指示器口径，展开不变色）。
    final Color? iconColor = expanded
        ? (_c.iconColor ?? tileTheme.iconColor)
        : (_c.collapsedIconColor ?? tileTheme.collapsedIconColor);

    // chevron 在 RTL 下镜像成朝左，展开要反向转才朝下。
    final bool rtl = Directionality.of(context) == TextDirection.rtl;
    final Widget expandIcon = AnimatedRotation(
      turns: expanded ? (rtl ? -0.25 : 0.25) : 0,
      duration: _duration,
      curve: curve,
      child: const FushiAppleChevron(),
    );
    final bool leadingAffinity =
        (_c.controlAffinity ?? ListTileControlAffinity.trailing) ==
        ListTileControlAffinity.leading;
    final Widget? leading = leadingAffinity && _c.showTrailingIcon
        ? expandIcon
        : _c.leading;
    final Widget? trailing =
        _c.trailing ??
        (!leadingAffinity && _c.showTrailingIcon ? expandIcon : null);

    final Widget header = FushiListTileControl(
      leading: leading,
      title: _c.title,
      subtitle: _c.subtitle,
      trailing: trailing,
      onTap: _c.enabled ? _toggle : null,
      enabled: _c.enabled,
      dense: _c.dense,
      visualDensity: _c.visualDensity,
      contentPadding: _c.tilePadding ?? tileTheme.tilePadding,
      minTileHeight: _c.minTileHeight,
      textColor: textColor,
      iconColor: iconColor,
    );

    final Widget body = Align(
      alignment:
          _c.expandedAlignment ??
          tileTheme.expandedAlignment ??
          Alignment.center,
      child: Padding(
        padding:
            _c.childrenPadding ?? tileTheme.childrenPadding ?? EdgeInsets.zero,
        child: Column(
          crossAxisAlignment:
              _c.expandedCrossAxisAlignment ?? CrossAxisAlignment.center,
          children: _c.children,
        ),
      ),
    );
    final bool removeChildren = _closed && !_c.maintainState;

    Widget result = GlassDisclosureGroup(
      title: _c.title,
      isExpanded: expanded,
      enableHaptics: false,
      showDividers: false,
      childrenPadding: EdgeInsets.zero,
      animationDuration: _duration,
      animationCurve: curve,
      headerBuilder: (BuildContext context, bool _, VoidCallback _) => header,
      children: <Widget>[
        // 库不报告收起动画何时走完；同时长、同曲线的淡入淡出既是展开动效的一部分，
        // 也给出「可以卸载子项」的时刻。
        AnimatedOpacity(
          opacity: expanded ? 1 : 0,
          duration: _duration,
          curve: curve,
          onEnd: _onFadeEnd,
          child: removeChildren
              ? const SizedBox.shrink()
              : TickerMode(
                  enabled: !_closed,
                  child: Offstage(offstage: _closed, child: body),
                ),
        ),
      ],
    );
    // 是否套实色分组面只看「有没有配背景色」（静态），不看当前展开态：按展开态
    // 增删这一层会让表头整棵重挂，Enter 展开后焦点当场丢失。
    final Color? expandedBg = _c.backgroundColor ?? tileTheme.backgroundColor;
    final Color? collapsedBg =
        _c.collapsedBackgroundColor ?? tileTheme.collapsedBackgroundColor;
    if (expandedBg != null || collapsedBg != null) {
      final Color? background = expanded ? expandedBg : collapsedBg;
      result = FushiAppleGroupSurface(
        color: background == null || background.a == 0
            ? Colors.transparent
            : background,
        borderRadius: _cornerRadius(_c.shape) == null
            ? null
            : BorderRadius.circular(_cornerRadius(_c.shape)!),
        child: result,
      );
    }
    return result;
  }
}

// ───────────────────────────── Divider ─────────────────────────────

/// [Divider] 的设计系统分派版。仓库已有共享组件 `FushiDivider`，故名
/// `FushiDividerControl`。
class FushiDividerControl extends StatelessWidget {
  const FushiDividerControl({
    super.key,
    this.height,
    this.thickness,
    this.indent,
    this.endIndent,
    this.color,
    this.radius,
  });

  final double? height;
  final double? thickness;
  final double? indent;
  final double? endIndent;
  final Color? color;
  final BorderRadiusGeometry? radius;

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      return Divider(
        height: height,
        // MD3：outlineVariant 1px（主题里是 0.5 的物理细线，在 1x 屏上发虚）；
        // 墨水屏交回主题（与以前一致）。
        thickness: thickness ?? (isEinkTheme(context) ? null : 1),
        indent: indent,
        endIndent: endIndent,
        color: color,
        radius: radius,
      );
    }
    // Apple：库的 [GlassDivider]，separator 色、物理 1px。
    final DividerThemeData dividerTheme = DividerTheme.of(context);
    return GlassDivider(
      height: height ?? dividerTheme.space ?? 16,
      thickness: _hairlineThickness(
        context,
        thickness ?? dividerTheme.thickness,
      ),
      indent: indent ?? dividerTheme.indent ?? 0,
      endIndent: endIndent ?? dividerTheme.endIndent ?? 0,
      color: color ?? appleColorsOf(context).separator,
    );
  }
}

/// [VerticalDivider] 的设计系统分派版。
class FushiVerticalDivider extends StatelessWidget {
  const FushiVerticalDivider({
    super.key,
    this.width,
    this.thickness,
    this.indent,
    this.endIndent,
    this.color,
    this.radius,
  });

  final double? width;
  final double? thickness;
  final double? indent;
  final double? endIndent;
  final Color? color;
  final BorderRadiusGeometry? radius;

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      return VerticalDivider(
        width: width,
        thickness: thickness ?? (isEinkTheme(context) ? null : 1),
        indent: indent,
        endIndent: endIndent,
        color: color,
        radius: radius,
      );
    }
    final DividerThemeData dividerTheme = DividerTheme.of(context);
    return GlassDivider.vertical(
      height: width ?? dividerTheme.space ?? 16,
      thickness: _hairlineThickness(
        context,
        thickness ?? dividerTheme.thickness,
      ),
      indent: indent ?? dividerTheme.indent ?? 0,
      endIndent: endIndent ?? dividerTheme.endIndent ?? 0,
      color: color ?? appleColorsOf(context).separator,
    );
  }
}

// ───────────────────────────── Card ─────────────────────────────

enum _CardVariant { elevated, filled, outlined }

/// [Card] 的设计系统分派版（含 `.filled` / `.outlined`）。仓库已有共享组件
/// `FushiCard`，故名 `FushiCardControl`。
///
/// Apple 下是库的 solid 卡片（[FushiAppleGroupSurface]）：
/// 底色 secondarySystemGroupedBackground（调用点显式 color 优先）、连续曲率
/// 圆角（调用点显式 shape 的圆角优先）、无描边无阴影；
/// outlined 是调用点显式要的边界，叠一圈 separator 物理细线。零内边距，与
/// Material Card 一致由 child 留白。
///
/// MD3 下是原生 [Card]，规格见 build 内注释（无阴影、16 圆角、填充分层）。
class FushiCardControl extends StatelessWidget {
  const FushiCardControl({
    super.key,
    this.color,
    this.shadowColor,
    this.surfaceTintColor,
    this.elevation,
    this.shape,
    this.borderOnForeground = true,
    this.margin,
    this.clipBehavior,
    this.child,
    this.semanticContainer = true,
  }) : _variant = _CardVariant.elevated;

  const FushiCardControl.filled({
    super.key,
    this.color,
    this.shadowColor,
    this.surfaceTintColor,
    this.elevation,
    this.shape,
    this.borderOnForeground = true,
    this.margin,
    this.clipBehavior,
    this.child,
    this.semanticContainer = true,
  }) : _variant = _CardVariant.filled;

  const FushiCardControl.outlined({
    super.key,
    this.color,
    this.shadowColor,
    this.surfaceTintColor,
    this.elevation,
    this.shape,
    this.borderOnForeground = true,
    this.margin,
    this.clipBehavior,
    this.child,
    this.semanticContainer = true,
  }) : _variant = _CardVariant.outlined;

  final Color? color;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final double? elevation;
  final ShapeBorder? shape;
  final bool borderOnForeground;
  final EdgeInsetsGeometry? margin;
  final Clip? clipBehavior;
  final Widget? child;
  final bool semanticContainer;
  final _CardVariant _variant;

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      // MD3 内容层卡片：无阴影、无 surface tint，靠填充分层表达边界——
      // 常规 / filled = cardTheme 的 surfaceContainerLow；调用点要求了抬升
      // （elevation > 0）的换成高一档的 surfaceContainer、阴影压平；outlined =
      // surface 底 + outlineVariant 1px（cardTheme 的形状不带边，原样透传会
      // 把 Card.outlined 的边吞掉）。墨水屏：填充塌缩成背景色，描边换成实
      // outline，抬升不换色（与以前一致）。
      final ColorScheme cs = Theme.of(context).colorScheme;
      final bool eink = isEinkTheme(context);
      final bool raised = elevation != null && elevation! > 0;
      final double? flatElevation = raised && !eink ? 0 : elevation;
      final Color flatShadow = shadowColor ?? Colors.transparent;
      final Color flatTint = surfaceTintColor ?? Colors.transparent;
      switch (_variant) {
        case _CardVariant.elevated:
          return Card(
            color: color ?? (raised && !eink ? cs.surfaceContainer : null),
            shadowColor: flatShadow,
            surfaceTintColor: flatTint,
            elevation: flatElevation,
            shape: shape ?? (eink ? null : _kM3eCardShape),
            borderOnForeground: borderOnForeground,
            margin: margin,
            clipBehavior: clipBehavior,
            semanticContainer: semanticContainer,
            child: child,
          );
        case _CardVariant.filled:
          return Card.filled(
            color: color,
            shadowColor: flatShadow,
            surfaceTintColor: flatTint,
            elevation: flatElevation,
            shape: shape ?? (eink ? null : _kM3eCardShape),
            borderOnForeground: borderOnForeground,
            margin: margin,
            clipBehavior: clipBehavior,
            semanticContainer: semanticContainer,
            child: child,
          );
        case _CardVariant.outlined:
          return Card.outlined(
            color: color ?? (eink ? null : cs.surface),
            shadowColor: flatShadow,
            surfaceTintColor: flatTint,
            elevation: flatElevation,
            shape:
                shape ??
                RoundedRectangleBorder(
                  borderRadius: const BorderRadius.all(
                    Radius.circular(kFushiMd3CardRadius),
                  ),
                  side: BorderSide(
                    color: eink ? cs.outline : cs.outlineVariant,
                  ),
                ),
            borderOnForeground: borderOnForeground,
            margin: margin,
            clipBehavior: clipBehavior,
            semanticContainer: semanticContainer,
            child: child,
          );
      }
    }

    final CardThemeData cardTheme = Theme.of(context).cardTheme;
    final double? explicitRadius = _cornerRadius(shape);
    final ShapeBorder? explicitShape = shape;
    final BorderSide? explicitSide =
        explicitShape is OutlinedBorder && explicitShape.side != BorderSide.none
        ? explicitShape.side
        : null;
    final BorderSide? side = _variant == _CardVariant.outlined
        ? BorderSide(
            color: appleColorsOf(context).separator,
            width: fushiHairline(context),
          )
        : explicitSide;
    Widget card = FushiAppleGroupSurface(
      color: _appleCardColor(context, color),
      borderRadius: explicitRadius == null
          ? null
          : BorderRadius.circular(explicitRadius),
      side: side,
      clipBehavior: clipBehavior ?? cardTheme.clipBehavior ?? Clip.none,
      child: child,
    );
    card = Semantics(container: semanticContainer, child: card);
    return Padding(
      padding: margin ?? cardTheme.margin ?? const EdgeInsets.all(4),
      child: card,
    );
  }
}

/// Apple 下卡片底色：调用点按 MD3 色阶给的「抬高一档」容器色
/// （surfaceContainerHigh / Highest，MD3 里用来把卡片从同色页面上拉开）在
/// Apple 色板里分别是 #2C2C2E / #3A3A3C 这类控件灰，铺成整张卡就是一块发闷
/// 的灰板。按 Apple 的分组底阶梯映射：High → 卡片底
/// （secondarySystemGroupedBackground，即 null 默认），Highest → 再嵌一层
/// （tertiarySystemGroupedBackground）。其余显式色原样尊重。
Color? _appleCardColor(BuildContext context, Color? color) {
  if (color == null) return null;
  final ColorScheme cs = Theme.of(context).colorScheme;
  if (color == cs.surfaceContainerHigh) return null;
  if (color == cs.surfaceContainerHighest) {
    return appleColorsOf(context).tertiaryGroupedBackground;
  }
  return color;
}

double? _cornerRadius(ShapeBorder? shape) {
  BorderRadiusGeometry? radius;
  if (shape is RoundedRectangleBorder) radius = shape.borderRadius;
  if (shape is RoundedSuperellipseBorder) radius = shape.borderRadius;
  if (shape is ContinuousRectangleBorder) radius = shape.borderRadius;
  if (radius == null) return null;
  return radius.resolve(TextDirection.ltr).topLeft.x;
}

// ───────────────────────────── Badge ─────────────────────────────

/// [Badge] 的设计系统分派版（含 `.count`）。仓库已有共享组件 `FushiBadge`，
/// 故名 `FushiBadgeControl`。
///
/// Apple 是库的 [GlassBadge]（solid 表面）：无 label → 圆点；`.count` / 数字文字
/// label → 计数胶囊（超过 maxCount 显示 `max+`）。库的角标只有「圆点」和「数字」
/// 两种内容、尺寸与位置是定值：非数字的 label 退成圆点（文字进读屏），
/// smallSize / largeSize / textStyle / padding / alignment / offset 只对 MD3 生效。
/// RTL 下角标在左上角。
class FushiBadgeControl extends StatelessWidget {
  const FushiBadgeControl({
    super.key,
    this.backgroundColor,
    this.textColor,
    this.smallSize,
    this.largeSize,
    this.textStyle,
    this.padding,
    this.alignment,
    this.offset,
    this.label,
    this.semanticLabel,
    this.isLabelVisible = true,
    this.child,
  }) : _count = null,
       _maxCount = 999;

  const FushiBadgeControl.count({
    super.key,
    this.backgroundColor,
    this.textColor,
    this.smallSize,
    this.largeSize,
    this.textStyle,
    this.padding,
    this.alignment,
    this.offset,
    required int count,
    int maxCount = 999,
    this.semanticLabel,
    this.isLabelVisible = true,
    this.child,
  }) : label = null,
       _count = count,
       _maxCount = maxCount;

  final Color? backgroundColor;
  final Color? textColor;
  final double? smallSize;
  final double? largeSize;
  final TextStyle? textStyle;
  final EdgeInsetsGeometry? padding;
  final AlignmentGeometry? alignment;
  final Offset? offset;
  final Widget? label;

  /// 读屏念什么（「3 张排队卡片」）；null 时念角标上的文字。只对 Apple 生效，
  /// MD3 的 [label] 自带语义。
  final String? semanticLabel;
  final bool isLabelVisible;
  final Widget? child;
  final int? _count;
  final int _maxCount;

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      if (_count != null) {
        return Badge.count(
          backgroundColor: backgroundColor,
          textColor: textColor,
          smallSize: smallSize,
          largeSize: largeSize,
          textStyle: textStyle,
          padding: padding,
          alignment: alignment,
          offset: offset,
          count: _count,
          maxCount: _maxCount,
          isLabelVisible: isLabelVisible,
          child: child,
        );
      }
      return Badge(
        backgroundColor: backgroundColor,
        textColor: textColor,
        smallSize: smallSize,
        largeSize: largeSize,
        textStyle: textStyle,
        padding: padding,
        alignment: alignment,
        offset: offset,
        label: label,
        isLabelVisible: isLabelVisible,
        child: child,
      );
    }

    final Widget base = child ?? const SizedBox.shrink();
    final Color bg = backgroundColor ?? appleColorsOf(context).destructive;
    final BadgePosition position =
        Directionality.of(context) == TextDirection.rtl
        ? BadgePosition.topLeft
        : BadgePosition.topRight;
    final Widget? labelWidget = label;
    final String? labelText = labelWidget is Text
        ? labelWidget.data ?? labelWidget.textSpan?.toPlainText()
        : null;
    final int? count = _count ?? int.tryParse(labelText ?? '');
    // 结构恒定：隐藏时仍是同一个 [GlassBadge]（透明圆点），不能拆掉它——
    // isLabelVisible 一切换就整棵重挂会让 child 里的按钮当场丢焦点。
    final Widget badge = isLabelVisible && count != null
        ? GlassBadge(
            count: count,
            maxCount: _maxCount,
            showZero: true,
            position: position,
            backgroundColor: bg,
            textColor: textColor ?? Colors.white,
            surfaceStyle: GlassSurfaceStyle.solid,
            // 库的默认读屏文案是写死的英文「n notifications」。
            semanticLabel:
                semanticLabel ?? (count > _maxCount ? '$_maxCount+' : '$count'),
            child: base,
          )
        : GlassBadge.dot(
            dotColor: isLabelVisible ? bg : Colors.transparent,
            position: position,
            surfaceStyle: GlassSurfaceStyle.solid,
            semanticLabel: isLabelVisible
                ? (semanticLabel ?? labelText ?? '')
                : '',
            child: base,
          );
    // 库的 Stack 把 child 摆在左上角：父级给的盒子比 child 大时整体居中，角标跟着
    // child 走。
    return Align(widthFactor: 1, heightFactor: 1, child: badge);
  }
}

// ───────────────────────────── 分组列表 ─────────────────────────────

/// 分组列表里第 [index] 行（共 [count] 行）的圆角。两套设计系统都是 iOS inset
/// grouped（只有组首两上角 / 组尾两下角是分组圆角，中间行方角，整组读作一块
/// 圆角卡；2026-12-15 用户：全应用的列表都用 Cupertino 列表）。分组圆角按内容层
/// 判据 [usesAppleContentLayer]：Apple 设计系统与 Fushi 设计取
/// [FushiAppleMetrics.groupRadius]，墨水屏取 [settingsSegmentRadius]。
BorderRadius fushiGroupedItemRadius(
  BuildContext context,
  int index,
  int count,
) {
  if (!usesAppleContentLayer(context)) {
    return settingsSegmentRadius(index, count);
  }
  final Radius outer = Radius.circular(
    FushiAppleMetrics.of(context).groupRadius,
  );
  return BorderRadius.vertical(
    top: index <= 0 ? outer : Radius.zero,
    bottom: index >= count - 1 ? outer : Radius.zero,
  );
}

/// 分组列表行与行之间的缝：两套设计系统都是 0（inset grouped，行间靠
/// separator 细线）。自己插行间距的列表（拖拽重排列）用它取 spacing。
double fushiGroupedListGap(BuildContext context) => 0;

/// 分组列表行间分隔线的颜色（内容层判据 [usesAppleContentLayer]）：Apple 设计系统与
/// Fushi 设计是 Apple separator，墨水屏 outlineVariant。
Color fushiGroupedSeparatorColor(BuildContext context) =>
    usesAppleContentLayer(context)
    ? appleColorsOf(context).separator
    : Theme.of(context).colorScheme.outlineVariant;

/// 一组可独立操作的卡片（步骤卡、可拖排的条目卡）的排法：两套设计系统都是
/// 彼此独立的卡片（全局卡片圆角、间距 [separateGap]）——Cupertino 列表口径下
/// 不再有 M3E 的「分段卡组」。
@immutable
class FushiCardGroupLayout {
  const FushiCardGroupLayout._({required this.grouped, required this.spacing});

  static FushiCardGroupLayout of(
    BuildContext context, {
    required double separateGap,
  }) => FushiCardGroupLayout._(grouped: false, spacing: separateGap);

  /// 交给 [FushiCard.grouped]。
  final bool grouped;

  /// 卡片之间的间距。
  final double spacing;

  /// 第 [index]（共 [count]）张卡的圆角；null = 卡片默认圆角。
  BorderRadius? radiusOf(BuildContext context, int index, int count) =>
      grouped ? fushiGroupedItemRadius(context, index, count) : null;
}

/// 分组列表的一行外壳：把 [child] 放进一张按组内位置定圆角的 [FushiCard]。
///
/// 两套设计系统都是 inset grouped（Cupertino 列表）：行间无缝，非首行顶部一条
/// 从文字起点（[separatorIndent]，默认行内边距）开始的物理细线
/// （[fushiGroupedSeparatorColor]）；可点行按下只高亮不缩放（[FushiCard.grouped]）。
///
/// 结构恒定：分隔线层（Stack 的第 2 个孩子）在两套设计系统、任何位置都在，
/// 只换高度与颜色——按设计系统 / 行位置增删它会让行内容整棵重挂。
///
/// 行内容的交互有两种接法：整行可点时把 [onTap] 等交给本外壳（焦点目标由
/// FushiCard 挂）；行内已有自己的可点行（[FushiListItem] 带 onTap）时外壳不传。
class FushiGroupedListItem extends StatelessWidget {
  const FushiGroupedListItem({
    required this.index,
    required this.count,
    required this.child,
    super.key,
    this.margin = EdgeInsets.zero,
    this.includeGap = true,
    this.separatorIndent,
    this.color,
    this.selected = false,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.focusId,
  });

  /// 本行在组内的位置（0 起）与组内总行数：决定圆角、缝与分隔线。
  final int index;
  final int count;
  final Widget child;

  /// 外边距（通常是左右页边距）；行间缝（[fushiGroupedListGap]）另加在底部。
  final EdgeInsetsGeometry margin;

  /// 是否由本行的下外边距给出行间缝。外层列表自己插 spacing 的（如
  /// FushiReorderableColumn，用 [fushiGroupedListGap]）传 false。
  final bool includeGap;

  /// 分隔线的起点（距行左缘）。null = 行内边距；带行首图标的行传
  /// [FushiAppleMetrics.textInset]，让线从文字起点开始。
  final double? separatorIndent;
  final Color? color;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final FushiFocusId? focusId;

  @override
  Widget build(BuildContext context) {
    final bool glass = usesAppleContentLayer(context);
    final bool last = index >= count - 1;
    final bool separator = index > 0;
    final double gap = includeGap && !last ? fushiGroupedListGap(context) : 0;
    return FushiCard(
      margin: margin.add(EdgeInsets.only(bottom: gap)),
      padding: EdgeInsets.zero,
      borderRadius: fushiGroupedItemRadius(context, index, count),
      color: color,
      selected: selected,
      grouped: true,
      onTap: onTap,
      onLongPress: onLongPress,
      onSecondaryTap: onSecondaryTap,
      focusId: focusId,
      child: Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          child,
          PositionedDirectional(
            top: 0,
            start:
                separatorIndent ??
                (glass
                    ? FushiAppleMetrics.of(context).rowHorizontal
                    : FushiDesignTokens.of(context).spacing.rowHorizontal),
            end: 0,
            child: IgnorePointer(
              child: GlassDivider(
                height: separator ? fushiHairline(context) : 0,
                thickness: separator ? fushiHairline(context) : 0,
                color: fushiGroupedSeparatorColor(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一组行读作一个分组。[children] 是各行内容；行要整行可点、带焦点目标时直接用
/// [FushiGroupedListItem] 自己拼。
///
/// - Apple 和 Fushi 内容层：库的 [GlassGroupedSection]（整组一张 solid 卡），行间
///   [GlassDivider] 从 [separatorIndent] 起（库自动插的那条只认 GlassListTile 的
///   行首件，缩进给不进去，所以显式排）。
/// - 墨水屏：每行一张分段卡（[FushiGroupedListItem]）。
class FushiGroupedList extends StatelessWidget {
  const FushiGroupedList({
    required this.children,
    super.key,
    this.padding = EdgeInsets.zero,
    this.separatorIndent,
  });

  final List<Widget> children;

  /// 整组的外边距（通常左右页边距）。
  final EdgeInsetsGeometry padding;

  /// 见 [FushiGroupedListItem.separatorIndent]。
  final double? separatorIndent;

  @override
  Widget build(BuildContext context) {
    final int count = children.length;
    if (usesAppleContentLayer(context)) {
      final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
      final double hairline = fushiHairline(context);
      return GlassGroupedSection(
        margin: padding,
        surfaceStyle: GlassSurfaceStyle.solid,
        color: appleColorsOf(context).secondaryGroupedBackground,
        shape: LiquidRoundedSuperellipse(borderRadius: metrics.groupRadius),
        children: <Widget>[
          for (int i = 0; i < count; i++) ...<Widget>[
            if (i > 0)
              GlassDivider(
                height: hairline,
                thickness: hairline,
                indent: separatorIndent ?? metrics.rowHorizontal,
                color: fushiGroupedSeparatorColor(context),
              ),
            // 行内 InkWell 的墨水要有 Material 祖先。键同墨水屏分支：行带
            // LocalKey 时外壳跟着它走，GlobalKey 不能复用在两层上。
            Material(
              key: children[i].key is LocalKey
                  ? ValueKey<Key?>(children[i].key)
                  : null,
              type: MaterialType.transparency,
              child: InheritedGlassSurfaceStyle(
                surfaceStyle: GlassSurfaceStyle.glass,
                // 库的列不撑满子行，窄内容会居中。
                child: SizedBox(width: double.infinity, child: children[i]),
              ),
            ),
          ],
        ],
      );
    }
    return Padding(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < count; i++)
            FushiGroupedListItem(
              // 行带 LocalKey 时外壳跟着它走（重排时外壳与行一起移动）；
              // GlobalKey 不能复用在两层上，那种行外壳按位置复用。
              key: children[i].key is LocalKey
                  ? ValueKey<Key?>(children[i].key)
                  : null,
              index: i,
              count: count,
              separatorIndent: separatorIndent,
              child: children[i],
            ),
        ],
      ),
    );
  }
}

/// [FushiGroupedList] 的 sliver 版：[itemBuilder] 只建行内容，外壳（圆角 /
/// 缝 / 分隔线）由本组件按位置套上，长列表懒建。
///
/// - 墨水屏：每行一张分段卡（[FushiGroupedListItem]）。
/// - Apple 和 Fushi 内容层：`liquid_glass_widgets` 1.30 的 [SliverGlassGroupedSection]（iOS inset
///   grouped 的懒建 sliver，用户 2026-12-16「液态玻璃新组件都用」）：整组一张
///   实色卡（solid 表面，零着色器；分组列表是内容层，各画质档同为实色）、
///   secondaryGroupedBackground 底、app 的分组圆角，行间库的 separator 细线从
///   [separatorIndent] 起；卡片按视口裁剪，只建可见行。
class SliverFushiGroupedList extends StatelessWidget {
  const SliverFushiGroupedList({
    required this.itemCount,
    required this.itemBuilder,
    super.key,
    this.itemMargin = EdgeInsets.zero,
    this.separatorIndent,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  /// 每行的外边距（通常左右页边距）。
  final EdgeInsetsGeometry itemMargin;

  /// 见 [FushiGroupedListItem.separatorIndent]。
  final double? separatorIndent;

  @override
  Widget build(BuildContext context) {
    if (usesAppleContentLayer(context)) {
      final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
      return SliverGlassGroupedSection.builder(
        itemCount: itemCount,
        itemBuilder: itemBuilder,
        margin: itemMargin,
        dividerIndent: separatorIndent ?? metrics.rowHorizontal,
        surfaceStyle: GlassSurfaceStyle.solid,
        color: appleColorsOf(context).secondaryGroupedBackground,
        shape: LiquidRoundedSuperellipse(borderRadius: metrics.groupRadius),
      );
    }
    return SliverList.builder(
      itemCount: itemCount,
      itemBuilder: (BuildContext context, int index) => FushiGroupedListItem(
        index: index,
        count: itemCount,
        margin: itemMargin,
        separatorIndent: separatorIndent,
        child: itemBuilder(context, index),
      ),
    );
  }
}
