import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:fushi/src/utils/components/fushi_elastic_press.dart';
import 'package:fushi/src/utils/components/fushi_compact_landscape.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/misc/smooth_wheel_scroll.dart'
    show OverlayChromeWheelForwarder;
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/page_scroll_registry.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiHeightReporter, FushiTopFadeScrim;
import 'package:fushi/src/utils/components/fushi_fill_slot.dart';
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart'
    show fushiIsChromeIconButton;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleFormScope, FushiAppleMetrics;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/settings_section_anchor.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show kSettingsRowLabelMinWidth, settingsRowHasLeadingIcon;
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_masthead_scaffold.dart'
    show FushiMastheadHeader;
import 'package:fushi/src/utils/components/fushi_page_masthead.dart'
    show
        fushiPageTitleTextStyle,
        FushiMastheadActionGroup,
        FushiMastheadPanel,
        FushiMastheadTitle,
        fushiMastheadBadgeExtent,
        fushiMastheadCompact,
        fushiMastheadProgressOf;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_page_title_metrics.dart'
    show FushiPageTitleTier;
import 'package:fushi/src/utils/components/fushi_horizontal_edge_fade.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show
        FushiAppleLargeTitle,
        FushiAppleNavBar,
        FushiAppleSoftScrollEdge,
        FushiRouteBackButton,
        fushiAppleInlineTitleOpacity,
        fushiAppleLargeTitleBand,
        fushiAppleLargeTitleOpacity;

export 'package:fushi/src/utils/components/settings_section_anchor.dart'
    show SettingsSectionAnchor, SettingsSectionSpy, SettingsSectionSpyScope;

// =============================================================================
// 设置模块统一设计系统（settings kit，2026-10-05）
//
// 设置首页、schema 详情页、各手写设置页与快捷键页共用的一套「壳 + 行 + 动效」
// 积木。两套视觉语言，只按设计系统分流，不按平台：
//
// - [SettingsKitStyle.expressive]：Material 3 Expressive（Material 设计系统一律
//   如此，不再保留普通 MD3 分支）。饱和的 container 色块分区、形状对比（选中图标
//   底在方圆角与圆之间弹簧变形、页头胶囊）、Emphasized 字阶、spring 动效。
// - [SettingsKitStyle.apple]：「玻璃」设计系统（iOS / macOS 26「设置」）。系统色
//   着色的图标字形（不垫底）、液态玻璃胶囊搜索框、大标题收成行内标题。
//
// 墨水屏与系统「减弱动态效果」下所有装饰性动效归零（[fushiMotionEnabled]
// / [fushiMotionDuration]），状态变化仍然发生、只是瞬间到位。
//
// API 一览（快捷键页等新页面直接复用）：
// - [SettingsKitStyle.of]                    当前视觉语言
// - [SettingsSpringValue]                    弹簧驱动的标量 builder
// - [SettingsShapeIcon] / [settingsIconToneFor] 分类 / 行首图标块（M3E 形变）
// - [SettingsSearchBar]                      胶囊搜索栏（↓ 进结果、回车开首条）
// - [SettingsSearchResultsView]              分组 + 高亮的搜索结果（含空状态）
// - [SettingsHighlightedText]                按查询词高亮的文本
// - [SettingsFloatingHeader]                 浮动页头：返回 + 标题胶囊 + 动作组，
//                                             随滚动收缩、当前分组名粘在标题下
// - [SettingsSectionSpy] / [SettingsSectionJumpBar] 页内分组跳转 + 滚动高亮
// - [SettingsModifiedRow]                    「改过默认值」标记 + 单项恢复默认
// - [SettingsDangerRow]                      危险操作行
// - [SettingsEmptyState] / [SettingsLoadingState] 空状态 / 加载态
// - [SettingsKitScaffold]                    以上页头 + 跳转条 + 滚动正文的整页壳
// =============================================================================

/// 设置模块的两套视觉语言。
enum SettingsKitStyle implements FushiSkinStyle {
  /// Material 3 Expressive。
  expressive,

  /// 「玻璃」设计系统（Apple）。
  apple;

  /// 当前上下文的视觉语言：玻璃设计系统 → [apple]，其余一律 [expressive]。
  static SettingsKitStyle of(BuildContext context) =>
      fushiStyleBySkin<SettingsKitStyle>(
        context,
        material: () => SettingsKitStyle.expressive,
        apple: () => SettingsKitStyle.apple,
      );

  /// 状态过渡弹簧：M3E 用 [base]（带过冲的 Expressive 弹簧）；Apple 同刚度改临界
  /// 阻尼——iOS / macOS 的状态过渡不过冲。
  SpringDescription stateSpring(SpringDescription base) => switch (this) {
    SettingsKitStyle.expressive => base,
    SettingsKitStyle.apple => SpringDescription.withDampingRatio(
      mass: base.mass,
      stiffness: base.stiffness,
      ratio: 1,
    ),
  };

  /// 圆角分级·大容器：M3E 28 / Apple（iOS）12。
  double get containerRadius => switch (this) {
    SettingsKitStyle.expressive => 28,
    SettingsKitStyle.apple => 12,
  };

  /// 圆角分级·内卡：M3E 20 / Apple 10。
  double get cardRadius => switch (this) {
    SettingsKitStyle.expressive => 20,
    SettingsKitStyle.apple => 10,
  };

  /// 圆角分级·小件：M3E 12 / Apple 8。
  double get smallRadius => switch (this) {
    SettingsKitStyle.expressive => 12,
    SettingsKitStyle.apple => 8,
  };

  /// 图标块色调的（容器色, 前景色）：M3E 走 ColorScheme 的三组强调 container，
  /// Apple 走 iOS 系统色实底 + 白色字形（墨水屏由 [settingsToneColors] 先塌缩）。
  (Color, Color) toneColors(BuildContext context, SettingsIconTone tone) =>
      switch (this) {
        SettingsKitStyle.expressive => _expressiveToneColors(
          Theme.of(context).colorScheme,
          tone,
        ),
        SettingsKitStyle.apple => _appleToneColors(context, tone),
      };

  /// 计数徽标的（底色, 字色）：M3E secondaryContainer 一组；Apple tertiaryFill 底 +
  /// 次级文字色。
  (Color, Color) countBadgeColors(BuildContext context) => switch (this) {
    SettingsKitStyle.expressive => (
      Theme.of(context).colorScheme.secondaryContainer,
      Theme.of(context).colorScheme.onSecondaryContainer,
    ),
    SettingsKitStyle.apple => (
      appleColorsOf(context).tertiaryFill,
      appleColorsOf(context).secondaryLabel,
    ),
  };

  /// 空状态的字形：M3E 72 的紫色调图标块；Apple 44 的三级文字色裸图标。
  Widget emptyStateGlyph(BuildContext context, IconData icon) => switch (this) {
    SettingsKitStyle.expressive => SettingsShapeIcon(
      icon: icon,
      tone: SettingsIconTone.purple,
      size: 72,
      selected: false,
    ),
    SettingsKitStyle.apple => FushiIcon(
      icon,
      size: 44,
      color: appleColorsOf(context).tertiaryLabel,
    ),
  };

  /// 空状态的（标题, 说明）字样：M3E titleMedium 粗体 + onSurfaceVariant 说明；
  /// Apple titleLarge semibold（label 色）+ 次级文字色说明。
  (TextStyle?, TextStyle?) emptyStateText(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return switch (this) {
      SettingsKitStyle.expressive => (
        theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      SettingsKitStyle.apple => (
        theme.textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w600,
          color: appleColorsOf(context).label,
        ),
        theme.textTheme.bodyMedium?.copyWith(
          color: appleColorsOf(context).secondaryLabel,
        ),
      ),
    };
  }

  /// 加载指示器：M3E 形状变形的 contained loading indicator；Apple 固定
  /// Cupertino 转圈（`.adaptive()` 按平台选，Windows / Android 上 Apple 设计系统
  /// 仍会出 Material 圆圈）。
  Widget loadingIndicator(BuildContext context, {String? semanticsLabel}) =>
      switch (this) {
        SettingsKitStyle.expressive => FushiExpressiveLoadingIndicator(
          contained: true,
          semanticsLabel: semanticsLabel,
        ),
        SettingsKitStyle.apple => fushiAppleActivityIndicator(
          context,
          size: 28,
          radius: 12,
        ),
      };

  /// 危险操作行行首图标块边长：M3E 36；Apple 交给 [SettingsShapeIcon] 的系统档
  /// （null）。
  double? get dangerIconSize => switch (this) {
    SettingsKitStyle.expressive => 36,
    SettingsKitStyle.apple => null,
  };

  /// 页头控件（返回 / 动作 / 标题胶囊）的高：Apple 是 iOS 26 bar button 尺寸
  /// （[fushiAppleFloatingExtent]）；M3E 三块实色胶囊同高
  /// [kFushiFloatingToolbarCompactExtent]。
  double headerControlExtent(BuildContext context) => switch (this) {
    SettingsKitStyle.expressive => kFushiFloatingToolbarCompactExtent,
    SettingsKitStyle.apple => fushiAppleFloatingExtent(context),
  };

  /// 页头控件外的胶囊，与共享悬浮工具栏（`FushiFloatingTopBar`）同一套：Apple 是
  /// 常驻的透明玻璃圆钮 / 胶囊（[FushiFloatingPill] 的 Apple 形态，[shape] 决定圆
  /// 还是胶囊）；M3E 是实色胶囊底，随 [t]（0 展开 → 1 收起）淡入。
  Widget headerCapsule(
    BuildContext context, {
    required Widget child,
    required double t,
    required Color color,
    OutlinedBorder shape = const StadiumBorder(),
  }) => switch (this) {
    SettingsKitStyle.apple => FushiFloatingPill(
      color: color,
      shape: shape,
      padding: EdgeInsets.zero,
      child: child,
    ),
    SettingsKitStyle.expressive => Stack(
      children: <Widget>[
        Positioned.fill(
          child: IgnorePointer(
            child: Opacity(
              opacity: t.clamp(0.0, 1.0),
              child: DecoratedBox(
                decoration: fushiFloatingPillDecoration(context, color: color),
              ),
            ),
          ),
        ),
        child,
      ],
    ),
  };

  /// 页头标题块：Apple 是纯文字（iOS 导航栏标题不进胶囊）；M3E 与返回 / 动作
  /// 同样进 [headerCapsule]。
  Widget headerTitle(
    BuildContext context, {
    required Widget child,
    required double t,
    required Color color,
  }) => switch (this) {
    SettingsKitStyle.apple => child,
    SettingsKitStyle.expressive => headerCapsule(
      context,
      child: child,
      t: t,
      color: color,
    ),
  };

  /// 页头字样：（展开大标题, 收起标题, 副标题）。M3E headlineSmall / titleMedium
  /// 粗体 + primary 副标题；Apple headlineLarge 粗体 / titleLarge semibold +
  /// 次级文字色副标题。两档标题叠上用户的页面标题样式（拍板台 DN2p82rNPg，
  /// [fushiPageTitleTextStyle]：字号比例 / 粗细 / 颜色，出厂正文色）。
  (TextStyle, TextStyle, TextStyle) headerTextStyles(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return switch (this) {
      SettingsKitStyle.expressive => (
        fushiPageTitleTextStyle(
          context,
          (text.headlineSmall ?? const TextStyle()).copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        fushiPageTitleTextStyle(
          context,
          (text.titleMedium ?? const TextStyle()).copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        (text.labelMedium ?? const TextStyle()).copyWith(
          color: scheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
      SettingsKitStyle.apple => (
        fushiPageTitleTextStyle(
          context,
          (text.headlineLarge ?? const TextStyle()).copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        fushiPageTitleTextStyle(
          context,
          (text.titleLarge ?? const TextStyle()).copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        (text.labelMedium ?? const TextStyle()).copyWith(
          color: appleColorsOf(context).secondaryLabel,
        ),
      ),
    };
  }

  /// 页头行首图标块边长（展开, 收起）：M3E 40 → 28；Apple 30 → 22。
  (double, double) get headerIconExtents => switch (this) {
    SettingsKitStyle.expressive => (40, 28),
    SettingsKitStyle.apple => (30, 22),
  };

  /// 「改过默认值」行的（行水平内缩, 行首图标位宽）：与共享设置行同一套几何——
  /// M3E 取设计令牌的行内缩与 30 宽图标位；Apple 取 [FushiAppleMetrics]。
  (double, double) modifiedRowMetrics(BuildContext context) => switch (this) {
    SettingsKitStyle.expressive => (
      FushiDesignTokens.of(context).spacing.rowHorizontal,
      30,
    ),
    SettingsKitStyle.apple => (
      FushiAppleMetrics.of(context).rowHorizontal,
      FushiAppleMetrics.of(context).iconTileSize,
    ),
  };

  /// 搜索命中片段的字样：M3E primaryContainer 底 + 粗体（墨水屏改下划线、不铺
  /// 底）；Apple 强调色 semibold、不铺底。
  TextStyle searchHighlight(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    return switch (this) {
      SettingsKitStyle.expressive => TextStyle(
        color: eink ? scheme.onSurface : scheme.onPrimaryContainer,
        backgroundColor: eink ? null : scheme.primaryContainer,
        fontWeight: FontWeight.w700,
        decoration: eink ? TextDecoration.underline : null,
      ),
      SettingsKitStyle.apple => TextStyle(
        color: appleColorsOf(context).accent,
        fontWeight: FontWeight.w600,
      ),
    };
  }

  /// 分组标题（搜索结果按目的地分组）的字样：M3E titleSmall primary 粗体；Apple
  /// 系统 footnote（分组表头）。
  TextStyle? groupTitleStyle(BuildContext context) => switch (this) {
    SettingsKitStyle.expressive =>
      Theme.of(context).textTheme.titleSmall?.copyWith(
        color: Theme.of(context).colorScheme.primary,
        fontWeight: FontWeight.w700,
      ),
    SettingsKitStyle.apple => FushiAppleMetrics.of(
      context,
    ).footnoteStyle(context),
  };

  /// 分组卡片的底色：M3E 卡片表面令牌；Apple 二级 grouped 背景（inset grouped
  /// 卡片）。
  Color groupedCardSurface(BuildContext context) => switch (this) {
    SettingsKitStyle.expressive => FushiDesignTokens.of(context).surfaces.card,
    SettingsKitStyle.apple => appleColorsOf(context).secondaryGroupedBackground,
  };

  /// 全屏设置面板（设置搜索）的底色：M3E 页面表面令牌；Apple grouped 背景。
  Color sheetBackground(BuildContext context) => switch (this) {
    SettingsKitStyle.expressive => FushiDesignTokens.of(context).surfaces.page,
    SettingsKitStyle.apple => appleColorsOf(context).groupedBackground,
  };

  /// 主题预设色块（边长 [extent]）在选中弹簧值 [v] 下的圆角：Apple 恒为圆；M3E
  /// 选中时从圆变形成 12 圆角方块（Expressive 形状变形）。
  double presetSwatchRadius(double extent, double v) => switch (this) {
    SettingsKitStyle.expressive =>
      (lerpDouble(extent / 2, 12, v) ?? extent / 2).clamp(4.0, extent / 2),
    SettingsKitStyle.apple => extent / 2,
  };

  /// 当前步骤标记（直径 [extent]）在激活弹簧值 [c] 下的圆角：Apple 恒为圆；M3E
  /// 激活时从圆变形成 0.3 倍边长的圆角方块（Expressive 形状变形）。
  double activeStepRadius(double extent, double c) => switch (this) {
    SettingsKitStyle.expressive => lerpDouble(extent / 2, extent * 0.3, c)!,
    SettingsKitStyle.apple => extent / 2,
  };

  /// 主题预设卡色条的圆角：M3E 6 / Apple 4。
  double get presetStripeRadius => switch (this) {
    SettingsKitStyle.expressive => 6,
    SettingsKitStyle.apple => 4,
  };

  /// 设置整页的底色。M3E 是页面底色；Apple 是 grouped 背景，[groupedForm]（macOS
  /// 27 grouped form 的详情窗格）时取窗口底（深 #1E1E1E / 浅 #F5F5F5），外壳让
  /// 内容区铺到窗口顶，这块底一直画到窗口按钮那一行，没有接缝。
  Color pageBackground(BuildContext context, {required bool groupedForm}) =>
      switch (this) {
        SettingsKitStyle.expressive => fushiPageBackgroundColor(context),
        SettingsKitStyle.apple => fushiPageBackgroundColorOr(
          context,
          groupedForm
              ? FushiAppleMetrics.of(context).formBackground(context)
              : appleColorsOf(context).groupedBackground,
        ),
      };
}

/// [SettingsKitStyle.toneColors] 的 Apple 一支：iOS 系统色实底 + 白色字形。
(Color, Color) _appleToneColors(BuildContext context, SettingsIconTone tone) {
  final bool dark = Theme.of(context).brightness == Brightness.dark;
  final FushiAppleColors apple = appleColorsOf(context);
  final Color fill = switch (tone) {
    SettingsIconTone.green => apple.success,
    SettingsIconTone.orange => apple.warning,
    SettingsIconTone.red => apple.destructive,
    SettingsIconTone.gray => apple.secondaryLabel,
    // 这几种 iOS 系统色在 FushiAppleColors 里没有命名槽位，按 iOS HIG 的
    // 明 / 暗两档取值。蓝是固定的系统蓝，不借强调色：强调色跟随系统，用户选红色
    // 时「蓝」图标会变红。
    SettingsIconTone.blue =>
      dark ? const Color(0xFF0A84FF) : const Color(0xFF007AFF),
    SettingsIconTone.teal =>
      dark ? const Color(0xFF40C8E0) : const Color(0xFF30B0C7),
    SettingsIconTone.purple =>
      dark ? const Color(0xFFBF5AF2) : const Color(0xFFAF52DE),
    SettingsIconTone.pink =>
      dark ? const Color(0xFFFF375F) : const Color(0xFFFF2D55),
  };
  return (fill, Colors.white);
}

/// [SettingsKitStyle.toneColors] 的 M3E 一支：ColorScheme 的三组强调 container。
(Color, Color) _expressiveToneColors(
  ColorScheme scheme,
  SettingsIconTone tone,
) => switch (tone) {
  SettingsIconTone.blue ||
  SettingsIconTone.teal => (scheme.primaryContainer, scheme.onPrimaryContainer),
  SettingsIconTone.purple || SettingsIconTone.pink => (
    scheme.tertiaryContainer,
    scheme.onTertiaryContainer,
  ),
  SettingsIconTone.green || SettingsIconTone.orange => (
    scheme.secondaryContainer,
    scheme.onSecondaryContainer,
  ),
  SettingsIconTone.red => (scheme.errorContainer, scheme.onErrorContainer),
  SettingsIconTone.gray => (
    scheme.surfaceContainerHighest,
    scheme.onSurfaceVariant,
  ),
};

/// 玻璃设计系统里设置详情正文的水平内边距：桌面 28（macOS 详情窗格的留白）、触屏
/// 16（iOS inset grouped 卡片离屏幕边 16）。放在 kit 层而不是
/// `GlassSettingsRenderer`，是为了让手写设置页（TTS 文本规则页等）不必 import
/// 整个设置 renderer——后者经 schema 连着各页面，会把这些页拖进 import 大环
/// （import_cycle_guard_test）。
double settingsGlassDetailHorizontalInset(BuildContext context) =>
    FushiAppleMetrics.of(context).desktop
    ? 28 * fushiAppleMacScale(context)
    : 16;

// -----------------------------------------------------------------------------
// 弹簧
// -----------------------------------------------------------------------------

/// 弹簧驱动的标量：[value] 变化时从当前位置（连同当前速度）弹到新值，减弱动态
/// 效果 / 墨水屏下直接跳到新值。builder 拿到的是**可能越界**的瞬时值（弹簧的
/// overshoot 正是 M3E 的回弹手感），用作颜色插值时调用方自己 clamp。
///
/// Apple（[isGlassDesign]）下同刚度改临界阻尼：iOS / macOS 的状态过渡是不过冲
/// 的弹簧，没有 Expressive 回弹（builder 拿到的值不越界，overshoot 驱动的放大 /
/// 变宽自然归零）。
class SettingsSpringValue extends StatefulWidget {
  const SettingsSpringValue({
    required this.value,
    required this.builder,
    super.key,
    this.spring,
    this.child,
  });

  final double value;
  final SpringDescription? spring;
  final ValueWidgetBuilder<double> builder;
  final Widget? child;

  @override
  State<SettingsSpringValue> createState() => _SettingsSpringValueState();
}

class _SettingsSpringValueState extends State<SettingsSpringValue>
    with TickerProviderStateMixin {
  // initState 里建（不懒建）：从没 build 过就被 dispose 时，懒建会在已失活的
  // element 上查 TickerMode 而抛异常（FushiPressScale 同款坑）。设计系统在
  // [didChangeDependencies] 里确定后，Apple 换成同刚度的临界阻尼弹簧。
  late FushiSpring _spring;

  /// 当前弹簧的参数（initState 建的是未经视觉语言调整的 [_baseSpring]）。
  late SpringDescription _built;

  SpringDescription get _baseSpring =>
      widget.spring ?? fushiExpressiveDefaultSpatial;

  @override
  void initState() {
    super.initState();
    _built = _baseSpring;
    _spring = FushiSpring(vsync: this, initial: widget.value, spring: _built);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final SpringDescription next = SettingsKitStyle.of(
      context,
    ).stateSpring(_baseSpring);
    if (next.mass == _built.mass &&
        next.stiffness == _built.stiffness &&
        next.damping == _built.damping) {
      return;
    }
    _built = next;
    final FushiSpring old = _spring;
    _spring = FushiSpring(vsync: this, initial: old.target, spring: next);
    old.dispose();
  }

  @override
  void didUpdateWidget(SettingsSpringValue oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) {
      _spring.animateTo(widget.value, animate: fushiMotionEnabled(context));
    }
  }

  @override
  void dispose() {
    _spring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _spring.animation,
      child: widget.child,
      builder: (BuildContext context, Widget? child) =>
          widget.builder(context, _spring.value, child),
    );
  }
}

// -----------------------------------------------------------------------------
// 图标块
// -----------------------------------------------------------------------------

/// 图标块的色调。M3E 下映射到 primary / secondary / tertiary / error container，
/// Apple 下映射到 iOS「设置」的系统色块。
enum SettingsIconTone { blue, teal, green, orange, purple, pink, red, gray }

/// (容器色, 前景色)。M3E 走 ColorScheme 的三组强调 container（饱和色块），
/// Apple 走 iOS 系统色实底 + 白色字形。墨水屏下一律塌缩成描边友好的中性色。
(Color, Color) settingsToneColors(
  BuildContext context,
  SettingsIconTone tone, {
  SettingsKitStyle? style,
}) {
  final ColorScheme scheme = Theme.of(context).colorScheme;
  if (isEinkTheme(context)) {
    return (scheme.surfaceContainerHighest, scheme.onSurface);
  }
  return (style ?? SettingsKitStyle.of(context)).toneColors(context, tone);
}

/// 分类 / 行首图标块。
///
/// - M3E：不垫底色（用户 2026-10-29），按色调强调色着色的字形；[selected] 时
///   字形换成 primary。
/// - Apple：不垫底色（用户 2026-10-04），iOS 系统色着色的字形；选中（行是
///   强调色实底时）字形换成 onAccent。
class SettingsShapeIcon extends StatelessWidget {
  const SettingsShapeIcon({
    required this.icon,
    super.key,
    this.tone = SettingsIconTone.blue,
    this.selected = false,
    this.size,
  });

  final IconData icon;
  final SettingsIconTone tone;
  final bool selected;

  /// 块边长；null = M3E 40 / Apple 桌面 22、触屏 30。
  final double? size;

  @override
  Widget build(BuildContext context) =>
      FushiSkinSwitch(material: _buildExpressive, apple: _buildApple);

  Widget _buildApple(BuildContext context) {
    final (Color container, Color _) = settingsToneColors(context, tone);
    // 玻璃：图标不垫底色块（用户 2026-10-04「图标不要填充底」），只用 iOS
    // 系统色给字形着色区分分类；占位宽度与 iOS 图标位一致，文字左缘对齐。
    final double extent =
        size ??
        (FushiAppleMetrics.of(context).desktop
            ? 22 * fushiAppleMacScale(context)
            : 30);
    return SizedBox.square(
      dimension: extent,
      child: Center(
        child: FushiIcon(
          icon,
          size: extent * 0.78,
          color: selected ? appleColorsOf(context).onAccent : container,
        ),
      ),
    );
  }

  Widget _buildExpressive(BuildContext context) {
    // M3E 同样不垫色块（用户 2026-10-29「这些图标底色都去掉」，与 Apple 版和
    // 二级导航行一致）：裸字形统一 primary 实色（见 settingsToneGlyphColor），
    // 宽窄屏同色；占位宽度保持原块边长，标题左缘不漂移。
    final double extent = size ?? 40;
    final Color glyph = selected
        ? Theme.of(context).colorScheme.primary
        : settingsToneGlyphColor(context, tone);
    return SizedBox.square(
      dimension: extent,
      child: Center(
        child: FushiIcon(icon, size: extent * 0.66, color: glyph),
      ),
    );
  }
}

/// Apple 设置分类列表的行首图标：iPhone「设置」的彩色圆角方块 + 白色字形（用户
/// 2026-12-22「以 iphone 为准」）。只用在分类列表；页内标题与行仍不带图标。
class SettingsAppleCategoryIcon extends StatelessWidget {
  const SettingsAppleCategoryIcon({
    required this.icon,
    required this.tone,
    required this.size,
    super.key,
  });

  final IconData icon;
  final SettingsIconTone tone;
  final double size;

  @override
  Widget build(BuildContext context) {
    final (Color container, Color glyph) = settingsToneColors(context, tone);
    // 外层松开父约束：库的列表行给行首件一个最小宽度，直接放会被横向拉成长方形。
    return Center(
      widthFactor: 1,
      heightFactor: 1,
      child: SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: container,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(size * 0.25),
            ),
          ),
          child: Center(
            // 实心字形：iPhone「设置」的图标都是实心白，细线在小色块上发虚。
            child: FushiIcon(icon, size: size * 0.7, fill: 1, color: glyph),
          ),
        ),
      ),
    );
  }
}

/// 无底色图标的字形色（M3E）：分类图标一律 primary 实色（用户 2026-11-05
/// 「设置页图标统一颜色、不要发虚」——tertiary / secondary 在浅色主题里是
/// 发灰的淡色，onSurfaceVariant 更淡；且宽屏二级导航行本就全用 primary，按
/// 色调分色会让窄屏首页与宽屏侧栏不一致）。只有破坏性行（red）保留 error；
/// 墨水屏塌缩成 onSurface。色调只在 Apple 风格里区分 iOS 系统色。
Color settingsToneGlyphColor(BuildContext context, SettingsIconTone tone) {
  final ColorScheme scheme = Theme.of(context).colorScheme;
  if (isEinkTheme(context)) return scheme.onSurface;
  return tone == SettingsIconTone.red ? scheme.error : scheme.primary;
}

// -----------------------------------------------------------------------------
// 搜索栏
// -----------------------------------------------------------------------------

/// 设置搜索栏。
///
/// - M3E：高 56 全圆角胶囊（M3 search bar），surfaceContainerHigh 填充；获得
///   焦点时填充提亮一档并画 2px primary 描边，清除钮弹簧放大出现。
/// - Apple：共享 [FushiSearchField] 的 Apple 分支（macOS 宽窗 13 号、触屏 17 号）。
///
/// 键盘：↓ 调 [onArrowDown]（把焦点交给结果列表），回车调 [onSubmitted]
/// （约定为「打开第一条结果」）。
class SettingsSearchBar extends StatefulWidget {
  const SettingsSearchBar({
    required this.controller,
    required this.onChanged,
    super.key,
    this.focusNode,
    this.hintText,
    this.onSubmitted,
    this.onArrowDown,
    this.autofocus = false,
    this.fillColor,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final FocusNode? focusNode;
  final String? hintText;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onArrowDown;
  final bool autofocus;

  /// M3E 填充色覆盖（画在已有色块上时提一档用）；null = `surfaces.search`。
  final Color? fillColor;

  @override
  State<SettingsSearchBar> createState() => _SettingsSearchBarState();
}

class _SettingsSearchBarState extends State<SettingsSearchBar>
    with StateResourceScope<SettingsSearchBar> {
  FocusNode? _ownFocusNode;

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    listenTo(_focusNode, _onFocusChanged, slot: #focus);
    listenTo(widget.controller, _onTextChanged, slot: #text);
  }

  @override
  void didUpdateWidget(SettingsSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      listenTo(widget.controller, _onTextChanged, slot: #text);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      listenTo(_focusNode, _onFocusChanged, slot: #focus);
    }
  }

  @override
  void dispose() {
    // 先摘监听再释放自有 FocusNode。
    releaseResources();
    _ownFocusNode?.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  void _clear() {
    widget.controller.clear();
    widget.onChanged('');
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
        widget.onArrowDown != null) {
      widget.onArrowDown!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    // 输入框随内容层：Fushi 与 Apple 同走共享搜索框，M3E 那份只剩墨水屏在用。
    final Widget field = FushiContentSkinSwitch(
      material: _buildExpressive,
      apple: _buildApple,
    );
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: field,
    );
  }

  /// iOS 27 / macOS 27 搜索框：共享 [FushiSearchField] 的 Apple 分支 large 档
  /// （tertiarySystemFill 实色胶囊、无描边、灰放大镜 / 占位字、有内容时 ⊗；
  /// iOS 档是大标题下的独立搜索栏，高 44 / 20 放大镜 / 17pt，macOS 宽窗高 28 /
  /// 13pt）。
  Widget _buildApple(BuildContext context) {
    return FushiSearchField(
      controller: widget.controller,
      focusNode: _focusNode,
      autofocus: widget.autofocus,
      hintText: widget.hintText ?? t.settings_search_hint,
      size: FushiSearchFieldSize.large,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted ?? (String _) {},
      onClear: _clear,
    );
  }

  Widget _buildExpressive(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final bool focused = _focusNode.hasFocus;
    final bool hasText = widget.controller.text.isNotEmpty;
    const BorderRadius capsule = BorderRadius.all(Radius.circular(28));
    const InputBorder flat = OutlineInputBorder(
      borderRadius: capsule,
      borderSide: BorderSide.none,
    );
    final Color fill =
        widget.fillColor ??
        (focused ? scheme.surfaceContainerHighest : tokens.surfaces.search);
    return Material(
      type: MaterialType.transparency,
      child: FushiTextFieldControl(
        controller: widget.controller,
        focusNode: _focusNode,
        autofocus: widget.autofocus,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: widget.hintText ?? t.settings_search_hint,
          prefixIcon: Padding(
            padding: EdgeInsetsDirectional.only(
              start: tokens.spacing.rowHorizontal,
              end: tokens.spacing.gap,
            ),
            child: FushiIcon(
              FushiIcons.search,
              color: focused ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
          suffixIcon: SettingsSpringValue(
            value: hasText ? 1 : 0,
            spring: fushiExpressiveFastSpatial,
            builder: (BuildContext context, double v, Widget? child) {
              if (v <= 0.01 && !hasText) return const SizedBox.shrink();
              return Transform.scale(scale: v.clamp(0.0, 1.2), child: child);
            },
            child: FushiIconButtonControl(
              icon: const FushiIcon(FushiIcons.close),
              tooltip: t.clear,
              onPressed: _clear,
            ),
          ),
          contentPadding: EdgeInsets.symmetric(
            vertical: tokens.spacing.rowVertical + 4,
          ),
          filled: !eink,
          fillColor: eink ? null : fill,
          border: eink ? const OutlineInputBorder(borderRadius: capsule) : flat,
          enabledBorder: eink ? null : flat,
          focusedBorder: eink
              ? null
              : OutlineInputBorder(
                  borderRadius: capsule,
                  borderSide: BorderSide(color: scheme.primary, width: 2),
                ),
        ),
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
      ),
    );
  }
}

/// 小计数徽标（搜索分组条数、分类「N 项已修改」）。
class SettingsCountBadge extends StatelessWidget {
  const SettingsCountBadge({required this.count, super.key, this.label});

  final int count;

  /// 非空时显示文字而不是纯数字。
  final String? label;

  @override
  Widget build(BuildContext context) {
    final (Color fill, Color fg) = SettingsKitStyle.of(
      context,
    ).countBadgeColors(context);
    return DecoratedBox(
      decoration: ShapeDecoration(color: fill, shape: const StadiumBorder()),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Text(
          label ?? '$count',
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: fg,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 空状态 / 加载态
// -----------------------------------------------------------------------------

/// 空状态：M3E 是 tertiaryContainer 圆形图标块 + titleMedium 粗体 + 说明 +
/// 可选按钮；Apple 是灰色大图标 + 17 号 semibold + 15 号次级说明。
class SettingsEmptyState extends StatelessWidget {
  const SettingsEmptyState({
    required this.icon,
    required this.title,
    super.key,
    this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SettingsKitStyle style = SettingsKitStyle.of(context);
    final Widget glyph = style.emptyStateGlyph(context, icon);
    final (TextStyle? titleStyle, TextStyle? messageStyle) = style
        .emptyStateText(context);
    return FushiStaggeredEntrance(
      index: 0,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacing.page,
          vertical: tokens.spacing.section,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            glyph,
            SizedBox(height: tokens.spacing.card),
            Text(title, textAlign: TextAlign.center, style: titleStyle),
            if (message != null) ...<Widget>[
              SizedBox(height: tokens.spacing.gap),
              Text(message!, textAlign: TextAlign.center, style: messageStyle),
            ],
            if (action != null) ...<Widget>[
              SizedBox(height: tokens.spacing.card),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// 加载态：M3E 是形状变形的 loading indicator（contained），Apple 是系统转圈。
class SettingsLoadingState extends StatelessWidget {
  const SettingsLoadingState({super.key, this.label});

  final String? label;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.all(tokens.spacing.section),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SettingsKitStyle.of(
            context,
          ).loadingIndicator(context, semanticsLabel: label),
          if (label != null) ...<Widget>[
            SizedBox(height: tokens.spacing.card),
            Text(label!, textAlign: TextAlign.center),
          ],
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 浮动页头
// -----------------------------------------------------------------------------

/// 浮动页头：返回钮 + 标题胶囊 + 尾部动作组，三块都是悬浮的独立形状。
///
/// - 展开态（内容在顶）：标题大号（M3E headlineSmall 粗体 / Apple 28 粗体），
///   胶囊无底色，像一条直接写在页面上的大标题。
/// - 收缩态（[scrollController] 向下滚过阈值）：标题收成 titleMedium，胶囊
///   换成 surfaceContainerHigh 实底 + 阴影（Apple 是液态玻璃）浮在内容上方，
///   动作组同样成胶囊——M3E floating toolbar 的形态。两态之间走弹簧。
/// - [subtitle]：粘性分组标题（滚动时当前所在分组名），切换时上下淡入。
///
/// 返回钮仅在 [onBack] 非空时出现；[actions] 为空时不画动作组。
class SettingsFloatingHeader extends StatefulWidget {
  const SettingsFloatingHeader({
    required this.title,
    super.key,
    this.subtitle,
    this.pinnedSubtitle,
    this.onBack,
    this.actions = const <Widget>[],
    this.scrollController,
    this.leadingIcon,
    this.leadingTone = SettingsIconTone.blue,
  });

  final String title;
  final String? subtitle;

  /// 页名下常驻的一行（宿主给的组件，可交互，如词典管理页的「配置 · 名字」
  /// 按钮），排在 [subtitle]（当前分组名）之前；不随滚动分组切换。
  final Widget? pinnedSubtitle;
  final VoidCallback? onBack;
  final List<Widget> actions;
  final ScrollController? scrollController;

  /// 标题左侧的分类图标块（详情页标题带上分类形状，与导航一致）。
  final IconData? leadingIcon;
  final SettingsIconTone leadingTone;

  @override
  State<SettingsFloatingHeader> createState() => _SettingsFloatingHeaderState();
}

/// 设置页头页名下的「当前分组名」一行（与设计系统无关的纯内容 / 动效层，两套
/// 页头共用）。
///
/// 分组名互换只交叉淡入、**行高不动**；只有「有 ↔ 无」才按尺寸过渡。此前新旧
/// 两行各套一层 SizeTransition 叠在 Stack 里，中段两行都只剩一半高，页头每跨一个
/// 分组就先缩后涨约 10px，吸在页头下面的跳转条跟着上下跳（滚动抖动）。
class SettingsHeaderSubtitleSwitcher extends StatelessWidget {
  const SettingsHeaderSubtitleSwitcher({
    required this.subtitle,
    required this.style,
    this.padding = EdgeInsets.zero,
    super.key,
  });

  final String? subtitle;
  final TextStyle style;

  /// 有分组名时行外的留白（无分组名时一并收起）。
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final String? text = subtitle;
    final bool shown = text != null && text.isNotEmpty;
    return FushiAnimatedSize(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.enter,
      alignment: AlignmentDirectional.topStart,
      child: !shown
          ? const SizedBox.shrink()
          : Padding(
              padding: padding,
              child: AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                switchInCurve: FushiMotion.enter,
                switchOutCurve: FushiMotion.exit,
                layoutBuilder: (Widget? current, List<Widget> previous) =>
                    Stack(
                      alignment: AlignmentDirectional.centerStart,
                      children: <Widget>[...previous, ?current],
                    ),
                child: Text(
                  text,
                  key: ValueKey<String>(text),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
            ),
    );
  }
}

class _SettingsFloatingHeaderState extends State<SettingsFloatingHeader>
    with StateResourceScope<SettingsFloatingHeader> {
  bool _collapsed = false;

  // 记原始位置：窗口跨过宽窄断点或切换减弱动态效果时，需要按新条件重算。
  double _mastheadOffset = 0;
  bool _compact = false;
  bool _motionEnabled = true;

  double _progressAt(double offset) => fushiMastheadProgressOf(
    compact: _compact,
    motionEnabled: _motionEnabled,
    offset: offset,
  );

  /// 上一次 build 是否走了页头大字形态：只有它需要逐帧跟踪偏移，胶囊形态仍只
  /// 认 [_collapsed] 两态。
  bool _masthead = false;

  @override
  void initState() {
    super.initState();
    _listenScroll();
  }

  @override
  void didUpdateWidget(SettingsFloatingHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      _listenScroll();
      _onScroll();
    }
  }

  void _listenScroll() {
    final ScrollController? controller = widget.scrollController;
    if (controller != null) {
      listenTo(controller, _onScroll, slot: #scroll);
    } else {
      onTeardown(() {}, slot: #scroll);
    }
  }

  void _onScroll() {
    final ScrollController? controller = widget.scrollController;
    if (controller == null || !controller.hasClients) return;
    // 只看第一个附着位置：同一 controller 偶尔被短暂挂到两个滚动视图上
    // （路由转场期间），读 offset 会断言。
    final double offset = controller.positions.first.pixels;
    final bool collapsed = offset > 12;
    // 只在视觉进度变化时重建。页头收完之后，滚轮补间仍会产生许多偏移。
    final bool changed = _masthead
        ? _progressAt(offset) != _progressAt(_mastheadOffset)
        : collapsed != _collapsed;
    _mastheadOffset = offset;
    _collapsed = collapsed;
    if (changed) setState(() {});
  }

  // 与其它顶部浮动胶囊同一个整体缩放（[kFushiFloatingCapsuleScale]）。
  @override
  Widget build(BuildContext context) {
    // 重设计外壳（墨水屏除外，两套设计系统同一形态）：与库页同一套页头大字。
    _masthead = shellRedesignActive(context);
    if (_masthead) return _buildMasthead(context);
    return FushiCapsuleScale(child: _buildHeader(context));
  }

  /// 页头大字形态（与库页页头大字同一套语言）：返回键与动作组是
  /// [FushiMastheadActionGroup] 的圆角分段钮（与库页右侧动作同形），页名是
  /// [FushiMastheadTitle] 大字，分类形状图标坐在页名后面的徽标位。
  /// 随正文滚动，页名在绘制层按库页的进度曲线缩小、版面同步
  /// 收短；滚到页头下面的正文由壳铺的 [FushiMastheadPanel] 底板遮住。
  Widget _buildMasthead(BuildContext context) {
    _compact = fushiMastheadCompact(context);
    _motionEnabled = fushiMotionEnabled(context);
    final double p = _progressAt(_mastheadOffset);
    final IconData? icon = widget.leadingIcon;
    // 与音乐 / 媒体服务器二级页同一行（[FushiMastheadHeader]）：返回键 + 页名大字
    // + 分类形状徽标 + 平铺动作（放不下才收「⋯」）。不画「当前分组名」小字：
    // 它只在有跳转条时才有值，而跳转条里高亮的那枚就是它（2026-12-15 用户：
    // 重复了，砍掉）。
    return FushiMastheadHeader(
      title: widget.title,
      // 设置页满屏是小字行：页名用二级字阶，不用库页的 84 / w900 大字。
      titleTier: FushiPageTitleTier.section,
      progress: p,
      onBack: widget.onBack,
      actions: widget.actions,
      subtitle: widget.pinnedSubtitle,
      badge: icon == null
          ? null
          : (BuildContext context, bool compact, double p) => SettingsShapeIcon(
              icon: icon,
              tone: widget.leadingTone,
              size: fushiMastheadBadgeExtent(compact: compact, p: p),
            ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final SettingsKitStyle style = SettingsKitStyle.of(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 与共享悬浮工具栏（fushi_floating_toolbar.dart 的 FushiFloatingTopBar）
    // 同一套胶囊：同色板、同阴影 / 发丝描边；展开态胶囊淡出成纯文字标题。
    final Color pillColor = fushiFloatingToolbarPalette(context).container;
    final double extent = style.headerControlExtent(context);
    Widget capsule({
      required Widget child,
      required double t,
      OutlinedBorder shape = const StadiumBorder(),
    }) => style.headerCapsule(
      context,
      child: child,
      t: t,
      color: pillColor,
      shape: shape,
    );
    final (
      TextStyle expandedTitle,
      TextStyle collapsedTitle,
      TextStyle subtitleStyle,
    ) = style.headerTextStyles(
      context,
    );
    final (double iconExpanded, double iconCollapsed) = style.headerIconExtents;

    return SettingsSpringValue(
      value: _collapsed ? 1 : 0,
      builder: (BuildContext context, double t, Widget? _) {
        final double c = t.clamp(0.0, 1.0);
        final Widget titleBlock = Padding(
          padding: EdgeInsets.symmetric(
            horizontal: lerpDouble(4, tokens.spacing.rowHorizontal + 2, c)!,
            vertical: lerpDouble(2, 6, c)!,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (widget.leadingIcon != null) ...<Widget>[
                SettingsShapeIcon(
                  icon: widget.leadingIcon!,
                  tone: widget.leadingTone,
                  size: lerpDouble(iconExpanded, iconCollapsed, c),
                ),
                SizedBox(width: tokens.spacing.gap + 4),
              ],
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle.lerp(expandedTitle, collapsedTitle, c),
                    ),
                    ?widget.pinnedSubtitle,
                    SettingsHeaderSubtitleSwitcher(
                      subtitle: widget.subtitle,
                      style: subtitleStyle,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
        return Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacing.page - 4,
            tokens.spacing.gap,
            tokens.spacing.page - 4,
            tokens.spacing.gap,
          ),
          child: Row(
            children: <Widget>[
              // 2026-10-09 用户截图「标题胶囊和 ⋮ 高度不一致、贴在一起」：三块
              // 胶囊同高（[kFushiFloatingToolbarCompactExtent]，与
              // FushiFloatingTopBar 同一档），块间留 gap；单颗图标的胶囊塌成
              // 圆，按钮经 [FushiFillSlot] 撑满（ink / 命中区 = 可见圆）。
              if (widget.onBack != null) ...<Widget>[
                FushiElasticPress(
                  group: true,
                  child: capsule(
                    t: 1,
                    shape: const CircleBorder(),
                    child: FushiFillSlot.wrap(
                      extent: Size.square(extent),
                      shape: const CircleBorder(),
                      child: FushiIconButtonControl(
                        icon: const FushiIcon(FushiIcons.back),
                        tooltip: MaterialLocalizations.of(
                          context,
                        ).backButtonTooltip,
                        onPressed: widget.onBack,
                      ),
                    ),
                  ),
                ),
                SizedBox(width: tokens.spacing.gap),
              ],
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: () {
                    final Widget title = ConstrainedBox(
                      constraints: BoxConstraints(minHeight: extent),
                      child: Align(
                        widthFactor: 1,
                        heightFactor: 1,
                        alignment: AlignmentDirectional.centerStart,
                        child: titleBlock,
                      ),
                    );
                    return style.headerTitle(
                      context,
                      child: title,
                      t: t,
                      color: pillColor,
                    );
                  }(),
                ),
              ),
              if (widget.actions.isNotEmpty) ...<Widget>[
                SizedBox(width: tokens.spacing.gap),
                FushiElasticPress(
                  group: true,
                  child: capsule(
                    t: math.max(t, 0.6),
                    shape:
                        widget.actions.length == 1 &&
                            fushiIsChromeIconButton(widget.actions.single)
                        ? const CircleBorder()
                        : const StadiumBorder(),
                    child:
                        widget.actions.length == 1 &&
                            fushiIsChromeIconButton(widget.actions.single)
                        ? FushiFillSlot.wrap(
                            extent: Size.square(extent),
                            shape: const CircleBorder(),
                            child: widget.actions.single,
                          )
                        : ConstrainedBox(
                            constraints: BoxConstraints(minHeight: extent),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              child: Center(
                                widthFactor: 1,
                                child: FushiButtonGroup(
                                  spacing: 2,
                                  children: widget.actions,
                                ),
                              ),
                            ),
                          ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

// -----------------------------------------------------------------------------
// 页内分组跳转
// -----------------------------------------------------------------------------

/// 页内分组跳转条：一排胶囊（分组名），当前分组胶囊弹簧变宽 + 填色
/// （M3E secondaryContainer / Apple 强调色）。可横向滚动；键盘 Tab 可达、
/// Enter 跳转。
///
/// 当前分组变化（滚动正文跨过分组边界 / 点胶囊跳转）时，跳转条自己横向滚动把当前
/// 胶囊带进可见区（反馈 anuYVUChGs：「设置 › 视频」滚到「音频」时高亮胶囊停在屏外）。
/// 所有走 [SettingsKitScaffold] 的设置页共用这一个组件，一处修复全部受益。
class SettingsSectionJumpBar extends StatefulWidget {
  const SettingsSectionJumpBar({
    required this.sections,
    required this.activeId,
    required this.onSelected,
    super.key,
    this.padding,
  });

  /// Apple 分组标签的字样；并排的页标题也用它（同字号同行高，基线对齐）。
  static TextStyle appleLabelStyleOf(BuildContext context, FontWeight weight) {
    final bool desktop = FushiAppleMetrics.of(context).desktop;
    return TextStyle(
      fontSize: desktop ? 13 * fushiAppleMacScale(context) : 15,
      height: math.max(
        1.25,
        Theme.of(context).textTheme.bodyMedium?.height ?? 1.25,
      ),
      color: appleColorsOf(context).label,
      fontWeight: weight,
    );
  }

  /// (分组 id, 分组标题)。
  final List<(String, String)> sections;
  final String? activeId;
  final ValueChanged<String> onSelected;
  final EdgeInsetsGeometry? padding;

  @override
  State<SettingsSectionJumpBar> createState() => _SettingsSectionJumpBarState();
}

class _SettingsSectionJumpBarState extends State<SettingsSectionJumpBar>
    with StateResourceScope<SettingsSectionJumpBar> {
  final ScrollController _controller = ScrollController();

  /// 每个分组胶囊一把 key，按分组 id 取：定位当前胶囊的几何用。分组集合变了就
  /// 只保留仍在的那些。
  final Map<String, GlobalKey> _chipKeys = <String, GlobalKey>{};

  GlobalKey _keyFor(String id) =>
      _chipKeys.putIfAbsent(id, () => GlobalKey(debugLabel: 'jump-chip-$id'));

  @override
  void initState() {
    super.initState();
    _scheduleRevealActive(animate: false);
  }

  @override
  void didUpdateWidget(SettingsSectionJumpBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final Set<String> live = <String>{
      for (final (String id, String _) in widget.sections) id,
    };
    _chipKeys.removeWhere((String id, GlobalKey _) => !live.contains(id));
    if (oldWidget.activeId != widget.activeId) {
      _scheduleRevealActive(animate: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 布局完成后把当前分组胶囊滚进跳转条可见区（两侧各留一点余量，让相邻胶囊露头，
  /// 用户看得出还能往哪边滑）。只动跳转条**自己**这一层横向滚动视图：
  /// `Scrollable.ensureVisible` 会顺着祖先链把外层纵向正文也一起对齐，那会打断
  /// 用户正在进行的纵向滚动。
  void _scheduleRevealActive({required bool animate}) {
    final String? id = widget.activeId;
    if (id == null) return;
    schedulePostFrame((Duration _) {
      if (!mounted || !_controller.hasClients) return;
      final BuildContext? chipContext = _chipKeys[id]?.currentContext;
      final RenderObject? chip = chipContext?.findRenderObject();
      if (chip is! RenderBox || !chip.attached || !chip.hasSize) return;
      final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
        chip,
      );
      if (viewport == null) return;
      final ScrollPosition position = _controller.position;
      const double margin = 24;
      final double startEdge = viewport.getOffsetToReveal(chip, 0).offset;
      final double endEdge = viewport.getOffsetToReveal(chip, 1).offset;
      final double current = position.pixels;
      double? target;
      if (startEdge - margin < current) {
        target = startEdge - margin;
      } else if (endEdge + margin > current) {
        target = endEdge + margin;
      }
      if (target == null) return;
      final double to = target.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((to - current).abs() < 0.5) return;
      final Duration duration = animate
          ? fushiMotionDuration(context, FushiMotion.medium)
          : Duration.zero;
      if (duration == Duration.zero) {
        position.jumpTo(to);
      } else {
        position.animateTo(to, duration: duration, curve: FushiMotion.standard);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 分组只有寥寥几个：一次全部建出（Row），而不是懒建的 ListView——离屏胶囊
    // 也要有几何，当前分组滚到屏外时才定位得到它。最小高 44，大字号随内容长高。
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: HorizontalDragScrollable(
        // 放不下时在还有内容的那一侧渐隐，不硬切。
        child: FushiHorizontalEdgeFade(
          child: SingleChildScrollView(
            key: const ValueKey<String>('settings-jump-bar-scroll'),
            controller: _controller,
            scrollDirection: Axis.horizontal,
            padding:
                widget.padding ??
                EdgeInsets.symmetric(horizontal: tokens.spacing.page),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: <Widget>[
                  for (final (int index, (String id, String title))
                      in widget.sections.indexed) ...<Widget>[
                    if (index > 0) const SizedBox(width: 6),
                    _JumpChip(
                      key: _keyFor(id),
                      valueKey: ValueKey<String>('settings-jump.$id'),
                      label: title,
                      selected: id == widget.activeId,
                      onTap: () => widget.onSelected(id),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _JumpChip extends StatelessWidget {
  const _JumpChip({
    required this.label,
    required this.selected,
    required this.onTap,
    required this.valueKey,
    super.key,
  });

  /// 稳定的 `settings-jump.<id>` key（测试按它找胶囊）；外层 [key] 是跳转条定位
  /// 几何用的 GlobalKey。
  final Key valueKey;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// Apple：macOS 27 系统设置 / iOS 27 的无底文字标签——未选中透明、label 色
  /// regular；选中是中性灰（secondaryFill）胶囊底 + semibold，不用强调色实心。
  /// 字号随 [FushiAppleMetrics]（桌面宽窗 13 / 触屏与窄窗 15）。按钮本体
  /// 是 [CupertinoButton]（[FushiPlainButton]）。
  Widget _buildApple(BuildContext context) {
    final FushiAppleColors colors = appleColorsOf(context);
    final bool desktop = FushiAppleMetrics.of(context).desktop;
    final double macScale = fushiAppleMacScale(context);
    return KeyedSubtree(
      key: valueKey,
      child: FushiPlainButton(
        onPressed: onTap,
        fill: selected ? colors.secondaryFill : null,
        borderRadius: const BorderRadius.all(Radius.circular(999)),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: desktop ? 10 * macScale : 12,
            vertical: desktop ? 4 * macScale : 6,
          ),
          child: Text(
            label,
            maxLines: 1,
            style: SettingsSectionJumpBar.appleLabelStyleOf(
              context,
              selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FushiSkinSwitch(material: _buildExpressive, apple: _buildApple);
  }

  /// M3E（含墨水屏）：surfaceContainerHigh 胶囊，选中换 secondaryContainer 并
  /// 变宽（M3E 按钮组「选中项变宽」）；墨水屏选中加 2px 描边。
  Widget _buildExpressive(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final Color idle = scheme.surfaceContainerHigh;
    final Color active = scheme.secondaryContainer;
    final Color idleFg = scheme.onSurfaceVariant;
    final Color activeFg = scheme.onSecondaryContainer;
    return KeyedSubtree(
      key: valueKey,
      child: SettingsSpringValue(
        value: selected ? 1 : 0,
        builder: (BuildContext context, double t, Widget? _) {
          final double c = t.clamp(0.0, 1.0);
          return FushiPressScale(
            child: Material(
              color: Color.lerp(idle, active, c),
              shape: StadiumBorder(
                side: eink && selected
                    ? BorderSide(color: scheme.onSurface, width: 2)
                    : BorderSide.none,
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onTap,
                child: Padding(
                  // 选中胶囊变宽（M3E 按钮组「选中项变宽」）。
                  padding: EdgeInsets.symmetric(
                    horizontal: lerpDouble(14, 20, t)!,
                    vertical: 7,
                  ),
                  child: Text(
                    label,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: Color.lerp(idleFg, activeFg, c),
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 行装饰：改过默认值 / 危险操作
// -----------------------------------------------------------------------------

/// 「改过默认值」装饰：[modified] 时行首边缘出现一枚 primary 小圆点（弹簧放大），
/// 行尾追加一个「恢复默认」图标钮（键盘 / 手柄可达）。未修改时原样返回 [child]
/// 的同一棵树（不额外包层，避免切换时 State 重建）。
///
/// 只给确实需要逐行标记的局部面板用（漫画阅读器「当前作品」覆盖全局值）。普通
/// schema 设置页的行不再包这一层，恢复默认走页级的「恢复本页默认」
/// （settings_page_reset.dart）。
class SettingsModifiedRow extends StatelessWidget {
  const SettingsModifiedRow({
    required this.modified,
    required this.onReset,
    required this.child,
    super.key,
    this.resetTooltip,
  });

  final bool modified;
  final VoidCallback onReset;

  /// 行尾按钮的说明；null = 「恢复默认」。
  final String? resetTooltip;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Color dot = FushiRoleColors.of(context).accent;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 与共享设置行的行内缩 / 行首图标位一致。
    final (double horizontalInset, double iconWidth) = SettingsKitStyle.of(
      context,
    ).modifiedRowMetrics(context);
    final double labelWidth =
        (kSettingsRowLabelMinWidth * MediaQuery.textScalerOf(context).scale(1))
            .clamp(kSettingsRowLabelMinWidth, 2 * kSettingsRowLabelMinWidth)
            .toDouble();
    final double contentMinWidth =
        2 * horizontalInset +
        labelWidth +
        (settingsRowHasLeadingIcon(child)
            ? iconWidth + tokens.spacing.gap + 4
            : 0);
    // The reset control keeps its full touch target. Below this width it gets
    // its own line so the settings row can use the entire pane width.
    const double resetWidth = kMinInteractiveDimension + 4;
    return Stack(
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool stacked =
                constraints.maxWidth < contentMinWidth + resetWidth;
            return Flex(
              mainAxisSize: MainAxisSize.min,
              direction: stacked ? Axis.vertical : Axis.horizontal,
              crossAxisAlignment: stacked
                  ? CrossAxisAlignment.stretch
                  : CrossAxisAlignment.center,
              children: <Widget>[
                // Keep the same element ancestry while width / modified changes.
                Flexible(
                  flex: stacked ? 0 : 1,
                  fit: FlexFit.tight,
                  child: child,
                ),
                FushiAnimatedSize(
                  duration: fushiMotionDuration(context, FushiMotion.short),
                  curve: FushiMotion.standard,
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    widthFactor: 1,
                    heightFactor: 1,
                    child: modified
                        ? Padding(
                            padding: const EdgeInsetsDirectional.only(end: 4),
                            child: FushiIconButtonControl(
                              key: const ValueKey<String>(
                                'settings-reset-default',
                              ),
                              icon: const FushiIcon(FushiIcons.undo),
                              tooltip:
                                  resetTooltip ?? t.settings_reset_to_default,
                              onPressed: onReset,
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            );
          },
        ),
        PositionedDirectional(
          start: 3,
          top: 0,
          bottom: 0,
          child: IgnorePointer(
            child: Center(
              child: SettingsSpringValue(
                value: modified ? 1 : 0,
                spring: fushiExpressiveFastSpatial,
                builder: (BuildContext context, double v, Widget? _) {
                  if (v <= 0.01) return const SizedBox.shrink();
                  return FushiTooltip(
                    message: t.settings_modified_hint,
                    child: SizedBox.square(
                      dimension: 6 * v.clamp(0.0, 1.4),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: dot,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 危险操作行：error 色调的图标块 + error 色标题（Apple：destructive 红字），
/// 按压回弹。用于清空 / 删除 / 重置这类不可撤销的动作。
class SettingsDangerRow extends StatelessWidget {
  const SettingsDangerRow({
    required this.title,
    required this.onTap,
    super.key,
    this.subtitle,
    this.icon,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final double? iconSize = SettingsKitStyle.of(context).dangerIconSize;
    final Color danger = FushiRoleColors.of(context).destructive;
    return FushiPressScale(
      child: FushiListItem(
        leading: icon == null
            ? null
            : SettingsShapeIcon(
                icon: icon!,
                tone: SettingsIconTone.red,
                size: iconSize,
              ),
        title: Text(
          title,
          style: TextStyle(color: danger, fontWeight: FontWeight.w600),
        ),
        titleMaxLines: 2,
        subtitle: subtitle == null ? null : Text(subtitle!),
        onTap: onTap,
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 整页壳
// -----------------------------------------------------------------------------

/// 设置子页整页壳：浮动页头（返回 + 标题胶囊 + 动作组）+ 可选分组跳转条 +
/// 自持滚动的正文。正文由 [bodyBuilder] 按给定的滚动控制器与 [SettingsSectionSpy]
/// 构建（schema 详情页用 spy 给分组挂锚点；手写页可以忽略 spy）。
///
/// 页面底色走 `surfaces.page`（Apple 走 groupedBackground），整页 [Material]
/// 提供 ink 上下文。
class SettingsKitScaffold extends StatefulWidget {
  const SettingsKitScaffold({
    required this.title,
    required this.bodyBuilder,
    super.key,
    this.leadingIcon,
    this.leadingTone = SettingsIconTone.blue,
    this.actions = const <Widget>[],
    this.showBack = true,
    this.sections = const <(String, String)>[],
    this.floatingActionButton,
    this.bodyConsumesTopPadding = false,
    this.subtitle,
  });

  /// 静态行列表页（字体推荐、自由软件声明、选项选择页…）：正文是一列
  /// [children]，滚到叠放的页头底下；[bottom] 钉在列表下方、不随内容滚动
  /// （多选态的批量操作栏）。原 `AdaptiveSettingsScaffold` 并入这里——设置子页
  /// 只有这一套整页壳（架构重构 O3）。
  SettingsKitScaffold.list({
    required this.title,
    required List<Widget> children,
    super.key,
    this.actions = const <Widget>[],
    this.subtitle,
    this.floatingActionButton,
    EdgeInsetsGeometry? padding,
    Widget? bottom,
  }) : leadingIcon = null,
       leadingTone = SettingsIconTone.blue,
       showBack = true,
       sections = const <(String, String)>[],
       bodyConsumesTopPadding = true,
       bodyBuilder =
           ((
             BuildContext context,
             ScrollController controller,
             SettingsSectionSpy _,
           ) => _listBody(context, controller, children, padding, bottom));

  static Widget _listBody(
    BuildContext context,
    ScrollController controller,
    List<Widget> children,
    EdgeInsetsGeometry? padding,
    Widget? bottom,
  ) {
    final EdgeInsetsGeometry listPadding =
        padding ??
        EdgeInsets.fromLTRB(
          16,
          8,
          16,
          8 + MediaQuery.paddingOf(context).bottom,
        );
    final Widget list = ListView(
      controller: controller,
      // 列表滚到叠放的页头底下：顶部内边距加上壳的页头让位。
      padding: listPadding.add(
        EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      ),
      children: children,
    );
    if (bottom == null) return list;
    return Column(
      children: <Widget>[
        Expanded(child: list),
        bottom,
      ],
    );
  }

  final String title;

  /// 页名下常驻的一行（见 [SettingsFloatingHeader.pinnedSubtitle]）。
  final Widget? subtitle;
  final IconData? leadingIcon;
  final SettingsIconTone leadingTone;
  final List<Widget> actions;

  /// true = 能 pop 时画返回钮（根页 / 嵌入宿主传 false）。
  final bool showBack;

  /// 旧接口保留（不再使用）：分组表现在由页内带标题的共享分组组件自动登记
  /// （见 settings_section_anchor.dart），≥ 2 个分组即画跳转条。
  final List<(String, String)> sections;

  /// 页面主操作（如字体库的「导入字体」扩展 FAB）。独立路由页交给 Scaffold
  /// 定位；嵌在宽屏右窗格时叠在右下角。
  final Widget? floatingActionButton;

  /// M3E 下页头 + 跳转条叠放在正文上（2026-10-06 结构收口：此前上下排，页头
  /// 下沿把正文硬切）。正文的 `MediaQuery.paddingOf(context).top` = 状态栏 +
  /// 页头 + 跳转条的让位高度（[bodyBuilder] 的 context 在这层 MediaQuery 之下）。
  ///
  /// true = 正文的滚动视图自己把这段让位加进内容内边距，内容往下滚时滚到页头
  /// 底下；false（默认，固定版面 / 尚未迁移的正文）= 壳替正文整体让开（不能滚到
  /// 页头底下，但也不会被挡）。Apple 设计系统仍是上下排，两者等价。
  final bool bodyConsumesTopPadding;

  final Widget Function(
    BuildContext context,
    ScrollController controller,
    SettingsSectionSpy spy,
  )
  bodyBuilder;

  @override
  State<SettingsKitScaffold> createState() => _SettingsKitScaffoldState();
}

class _SettingsKitScaffoldState extends State<SettingsKitScaffold> {
  final ScrollController _controller = ScrollController();
  final SettingsSectionSpy _spy = SettingsSectionSpy();

  /// 叠放形态下页头（展开态）与跳转条的实测高度：正文顶部让位 = 状态栏 + 两者。
  ///
  /// 放在 notifier 里而不是 State 字段 + setState：跳转条出现 / 页头收展时高度
  /// **逐帧**变化（尺寸过渡动画 + FushiHeightReporter 每帧回报），若每帧 setState
  /// 整个壳，正文 [SettingsKitScaffold.bodyBuilder] 就跟着逐帧整页重建（进详情页
  /// 前 ~20 帧每帧重建全部设置行，实测的掉帧主因）。现在只有让位那一层 MediaQuery
  /// 重建，正文按 `MediaQuery.paddingOf` 的精确依赖只刷新真正读让位的叶子。
  final ValueNotifier<double> _headerHeight = ValueNotifier<double>(0);
  final ValueNotifier<double> _jumpBarHeight = ValueNotifier<double>(0);

  /// 页头的实时高度（含收缩中）：页头大字形态的底板 [FushiMastheadPanel] 跟着
  /// 它收短；正文让位仍只认展开态的 [_headerHeight]。`late`：热重载时已存在的
  /// State 也能建出来。
  late final ValueNotifier<double> _liveHeaderHeight = ValueNotifier<double>(0);

  /// 正文已滚离顶部（内容在页头底下）：驱动共享顶部渐隐。
  final ValueNotifier<bool> _scrolledUnder = ValueNotifier<bool>(false);

  /// 正文子树缓存：壳自身因外层依赖（窗口尺寸、软键盘 viewInsets 逐帧动画等）
  /// 重建时复用同一个实例，不重跑 [SettingsKitScaffold.bodyBuilder]；宿主重建
  /// （带来新的 bodyBuilder 闭包）时在 [didUpdateWidget] 里作废。正文自己的依赖
  /// （主题、让位 padding 等）照常由框架按依赖通知刷新。
  Widget? _body;

  /// 页头只在正文停在顶端时记高度：页头大字形态从偏移 0 起就随滚动收缩
  /// （胶囊形态则在 12 之后收起），若跟着改让位，正文会在滚动中跟着跳。
  bool get _headerAtRest =>
      !_controller.hasClients || _controller.positions.first.pixels <= 0;

  void _onHeaderHeight(double height) {
    if (mounted) _liveHeaderHeight.value = height;
    if (!mounted || height == _headerHeight.value) return;
    if (_headerHeight.value > 0 && !_headerAtRest) return;
    _headerHeight.value = height;
  }

  void _onJumpBarHeight(double height) {
    if (!mounted) return;
    _jumpBarHeight.value = height;
  }

  void _onScroll() {
    // 只看第一个附着位置（同 [SettingsFloatingHeader]：转场期间偶有两个）。
    _scrolledUnder.value =
        _controller.hasClients && _controller.positions.first.pixels > 0;
  }

  @override
  void initState() {
    super.initState();
    _spy.attach(_controller);
    _controller.addListener(_onScroll);
    // 独立路由页登记为当前页滚动控制器：手柄 LB / RB 翻屏兜底够得到正文
    // （与 FushiPageScaffold 同一约定）。嵌在宽屏右窗格时不登记——那里由宿主页负责。
    if (widget.showBack) PageScrollRegistry.push(_controller);
  }

  @override
  void didUpdateWidget(SettingsKitScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    _body = null;
  }

  @override
  void dispose() {
    if (widget.showBack) PageScrollRegistry.pop(_controller);
    _spy.dispose();
    _controller.removeListener(_onScroll);
    _controller.dispose();
    _headerHeight.dispose();
    _jumpBarHeight.dispose();
    _liveHeaderHeight.dispose();
    _scrolledUnder.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool form = _groupedFormPane(context);
    final Color page = SettingsKitStyle.of(
      context,
    ).pageBackground(context, groupedForm: form);
    final bool canPop =
        widget.showBack && (ModalRoute.of(context)?.canPop ?? false);
    // 正文在 Builder 里构建：[bodyBuilder] 拿到的 context 在下面的 MediaQuery
    // 让位之下（叠放形态）/ SafeArea 之下（上下排），读顶部 padding 才对。
    final Widget body = _body ??= SettingsSectionSpyScope(
      spy: _spy,
      child: PrimaryScrollController(
        controller: _controller,
        automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
        child: Builder(
          builder: (BuildContext context) =>
              widget.bodyBuilder(context, _controller, _spy),
        ),
      ),
    );
    // 页头副标题（当前分组名）与跳转条只随 spy 刷新：滚动跨过分组边界时只重建
    // 这两块，不再 setState 整个壳（此前那会连带整页设置行重建，滚动掉帧）。
    final Widget header = ListenableBuilder(
      listenable: _spy,
      builder: (BuildContext context, Widget? _) {
        // 分组跳转条：页内只要有 ≥ 2 个带标题的分组就出现（单组页不画）。
        final List<(String, String)> sections = _spy.sections;
        String? activeTitle;
        if (sections.length >= 2) {
          for (final (String id, String title) in sections) {
            if (id == _spy.activeId) activeTitle = title;
          }
        }
        return SettingsFloatingHeader(
          title: widget.title,
          subtitle: activeTitle,
          pinnedSubtitle: widget.subtitle,
          leadingIcon: widget.leadingIcon,
          leadingTone: widget.leadingTone,
          scrollController: _controller,
          onBack: canPop ? () => Navigator.of(context).maybePop() : null,
          actions: widget.actions,
        );
      },
    );
    // 跳转条吸在页头下方（不随正文滚动），出现 / 消失走尺寸 + 淡入过渡。
    // 与下方第一个分组标题之间留一档 gap：此前胶囊底紧贴分组标题，两排
    // 文字读成一行。
    final Widget jumpBar = ListenableBuilder(
      listenable: _spy,
      builder: (BuildContext context, Widget? _) {
        final List<(String, String)> sections = _spy.sections;
        return FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.enter,
          alignment: Alignment.topCenter,
          child: sections.length >= 2
              ? Padding(
                  padding: EdgeInsets.only(bottom: tokens.spacing.gap),
                  child: SettingsSectionJumpBar(
                    sections: sections,
                    activeId: _spy.activeId,
                    onSelected: (String id) => _spy.jumpTo(
                      id,
                      duration: fushiMotionDuration(context, FushiMotion.long),
                    ),
                  ),
                )
              : const SizedBox(width: double.infinity),
        );
      },
    );
    // 页头 / 跳转条浮在正文上、不在正文滚动区的命中路径上：停在它们上面的
    // 滚轮转给正文（此前鼠标在页头一带滚轮不动，「卡住」）。
    final Widget column = OverlayChromeWheelForwarder(
      controller: _controller,
      child: FushiSkinSwitch(
        material: (BuildContext context) => _buildOverlaid(
          context,
          header: header,
          jumpBar: jumpBar,
          body: body,
        ),
        apple: (BuildContext context) => form
            ? FushiAppleFormScope(
                child: _buildApple(
                  context,
                  jumpBar: jumpBar,
                  body: body,
                  canPop: canPop,
                  form: true,
                ),
              )
            : _buildApple(
                context,
                jumpBar: jumpBar,
                body: body,
                canPop: canPop,
              ),
      ),
    );
    // 独立路由页用 Scaffold（SnackBar / 键盘避让都要它）；嵌在宽屏右窗格时
    // 只铺 Material，不再套第二层 Scaffold。
    if (widget.showBack) {
      return Scaffold(
        backgroundColor: page,
        body: column,
        floatingActionButton: widget.floatingActionButton,
      );
    }
    final Widget? fab = widget.floatingActionButton;
    return Material(
      color: page,
      child: fab == null
          ? column
          : Stack(
              children: <Widget>[
                Positioned.fill(child: column),
                PositionedDirectional(
                  end: tokens.spacing.page,
                  bottom: tokens.spacing.page,
                  child: SafeArea(top: false, child: fab),
                ),
              ],
            ),
    );
  }

  /// Apple（Cupertino）= iOS 27 / macOS 27 的设置子页：最上面一行导航栏
  /// （[FushiAppleNavBar]：透明栏、玻璃返回圆钮、动作进共享玻璃胶囊），下面是
  /// 靠前的大标题与分组跳转条。正文顶部让位 = 大标题行 + 跳转
  /// 条；正文往下滚时大标题随内容上移、被导航栏下沿收走并淡出，栏里淡入居中的
  /// 17pt 小标题（UIKit `prefersLargeTitles` 的两段式交叉淡变）；跳转条随之上移
  /// 后吸在栏下。内容压到栏 / 跳转条下面时下沿是库的 soft scroll edge。
  ///
  /// 正文不自己消费顶部让位时（[SettingsKitScaffold.bodyConsumesTopPadding] 为
  /// false），壳替它整体让开，大标题不随内容滚，只在滚离顶部后淡出。
  Widget _buildApple(
    BuildContext context, {
    required Widget jumpBar,
    required Widget body,
    required bool canPop,
    bool form = false,
  }) {
    // grouped form（macOS 27 系统设置的详情窗格）没有大标题行：标题常驻工具栏。
    // 横屏手机同理：iOS 在竖向紧凑尺寸类（iPhone 横屏）下不出大标题、标题直接
    // 常驻导航栏，这里只有 ~400dp 高，大标题行再吃 52 就只剩一半给正文。
    final bool inlineTitleOnly = form || isFushiCompactLandscapeWindow(context);
    final double band = inlineTitleOnly ? 0 : fushiAppleLargeTitleBand(context);
    final bool consumes = widget.bodyConsumesTopPadding;
    double offset() =>
        _controller.hasClients ? _controller.positions.first.pixels : 0;
    // 大标题已收走的那段（0…band）；不随内容滚的正文恒为 0。
    double slide() => consumes ? offset().clamp(0.0, band) : 0;
    double progress() => inlineTitleOnly
        ? 1.0
        : consumes
        ? (offset() / band).clamp(0.0, 1.0)
        : (offset() > 12 ? 1.0 : 0.0);
    // iOS 大标题只有文字、与下面的卡片左对齐，不带分类图标。
    final Widget largeTitle = FushiAppleLargeTitle(title: widget.title);
    final double inset = settingsGlassDetailHorizontalInset(context);
    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (form)
            // macOS 27 窗口工具栏（紧贴窗口按钮行下方的一行，高
            // [_kFormToolbarHeight]）：‹ 返回（只在能返回时）+ 13 号 bold 标题
            // （左缘 = 内容左缘）、紧接分组跳转条（放不下横向滚动）、右侧动作
            // （恢复默认圆钮）贴详情右缘，三者垂直居中。
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: math.max(
                  0,
                  settingsGlassDetailHorizontalInset(context) - _kFormBarInset,
                ),
              ),
              child: FushiAppleNavBar(
                primary: false,
                automaticallyImplyLeading: false,
                toolbarHeight: _kFormToolbarHeight,
                leading: canPop
                    ? FushiRouteBackButton(
                        onPressed: () => Navigator.of(context).maybePop(),
                      )
                    : null,
                centerTitle: false,
                // 与紧挨着的分组跳转条同字号同行高，基线才对得齐。
                titleTextStyle: SettingsSectionJumpBar.appleLabelStyleOf(
                  context,
                  FontWeight.w700,
                ),
                title: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(widget.title),
                    Flexible(child: _formJumpBar(context)),
                  ],
                ),
                actions: widget.actions,
              ),
            )
          else
            FushiAppleNavBar(
              // 已在 SafeArea 里，栏不再让位状态栏 / 窗口标题栏。
              primary: false,
              automaticallyImplyLeading: false,
              leading: canPop
                  ? FushiRouteBackButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                    )
                  : null,
              title: ListenableBuilder(
                listenable: _controller,
                builder: (BuildContext context, Widget? child) {
                  final double o = fushiAppleInlineTitleOpacity(progress());
                  return ExcludeSemantics(
                    excluding: o == 0,
                    child: Opacity(opacity: o, child: child),
                  );
                },
                child: Text(widget.title),
              ),
              actions: widget.actions,
            ),
          Expanded(
            child: Builder(
              builder: (BuildContext context) {
                final MediaQueryData media = MediaQuery.of(context);
                return Stack(
                  children: <Widget>[
                    Positioned.fill(
                      child: ListenableBuilder(
                        listenable: _jumpBarHeight,
                        child: consumes
                            ? body
                            : SafeArea(bottom: false, child: body),
                        builder: (BuildContext context, Widget? content) {
                          // grouped form 的跳转条在工具栏行里，正文不让位。
                          final double top = form
                              ? 0
                              : band + _jumpBarHeight.value;
                          return MediaQuery(
                            data: media.copyWith(
                              padding: media.padding.copyWith(top: top),
                              viewPadding: media.viewPadding.copyWith(top: top),
                            ),
                            child: content!,
                          );
                        },
                      ),
                    ),
                    // 内容压到导航栏 / 吸顶跳转条下面：跳转条后面垫页面底色，
                    // 下沿 soft 渐隐（库 GlassScrollEdgeEffect，不模糊）。
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: ListenableBuilder(
                        listenable: Listenable.merge(<Listenable>[
                          _controller,
                          _jumpBarHeight,
                        ]),
                        builder: (BuildContext context, Widget? _) {
                          final double jumpTop = band - slide();
                          return FushiAppleSoftScrollEdge(
                            visible: form
                                ? offset() > 0
                                : consumes
                                ? offset() >= band - 0.5
                                : offset() > 0,
                            solidExtent: form
                                ? 0
                                : jumpTop + _jumpBarHeight.value,
                          );
                        },
                      ),
                    ),
                    if (!inlineTitleOnly)
                      ListenableBuilder(
                        listenable: _controller,
                        child: largeTitle,
                        builder: (BuildContext context, Widget? title) {
                          final double o = fushiAppleLargeTitleOpacity(
                            progress(),
                          );
                          return Positioned(
                            top: -slide(),
                            left: inset,
                            right: inset,
                            height: band,
                            child: ExcludeSemantics(
                              excluding: o == 0,
                              child: AnimatedOpacity(
                                opacity: o,
                                duration: consumes
                                    ? Duration.zero
                                    : fushiMotionDuration(
                                        context,
                                        FushiMotion.short,
                                      ),
                                child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: title,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    if (!form)
                      ListenableBuilder(
                        listenable: _controller,
                        child: FushiHeightReporter(
                          onHeight: _onJumpBarHeight,
                          child: jumpBar,
                        ),
                        builder: (BuildContext context, Widget? bar) =>
                            Positioned(
                              top: band - slide(),
                              left: 0,
                              right: 0,
                              child: bar!,
                            ),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// 本页在 Apple 设计系统下是否按 macOS 27 grouped form 排：宽屏主从的详情窗格
  /// （不画返回钮的那一种）、桌面档宽窗。只在 Apple 一支（整页底色、整页排法）
  /// 里起作用。
  bool _groupedFormPane(BuildContext context) =>
      !widget.showBack && FushiAppleMetrics.of(context).desktop;

  /// grouped form 工具栏行里的分组跳转条（页内 ≥ 2 个带标题分组才有）：接在
  /// 标题后、左边留 16，选中项中性灰圆角底（[_JumpChip] 的 Apple 形态）。
  Widget _formJumpBar(BuildContext context) => ListenableBuilder(
    listenable: _spy,
    builder: (BuildContext context, Widget? _) {
      final List<(String, String)> sections = _spy.sections;
      if (sections.length < 2) return const SizedBox.shrink();
      return SettingsSectionJumpBar(
        padding: const EdgeInsetsDirectional.only(start: 16),
        sections: sections,
        activeId: _spy.activeId,
        onSelected: (String id) => _spy.jumpTo(
          id,
          duration: fushiMotionDuration(context, FushiMotion.long),
        ),
      );
    },
  );

  /// [FushiAppleNavBar] 桌面档自带的水平边距（抵掉后标题贴内容左缘）。
  static const double _kFormBarInset = 12;

  /// grouped form 工具栏行高（macOS 27 窗口工具栏 52）。
  static const double _kFormToolbarHeight = 52;

  /// M3E 叠放形态（与 [FushiPageScaffold] 的 extendBodyBehindHeader 同一约定）：
  /// 正文占满整页，页头 + 跳转条浮在它上面；正文的 MediaQuery 顶部 padding =
  /// 状态栏 + 两者实测高度。内容滚离顶部后的可读性只靠共享顶部渐隐，不画底带。
  ///
  /// 让位高度变化只重建这里的 MediaQuery 与渐隐层（[_headerHeight] /
  /// [_jumpBarHeight] 是 notifier），[body] 作为同一个 child 实例透传、不重建。
  Widget _buildOverlaid(
    BuildContext context, {
    required Widget header,
    required Widget jumpBar,
    required Widget body,
  }) {
    final MediaQueryData media = MediaQuery.of(context);
    final double statusTop = media.padding.top;
    final Listenable insetChanged = Listenable.merge(<Listenable>[
      _headerHeight,
      _jumpBarHeight,
    ]);
    double inset() => statusTop + _headerHeight.value + _jumpBarHeight.value;
    // 缓存只随本次布局存活。页头收缩完后，滚动本身不会改变底板的输入。
    FushiMastheadPanel? panel;
    return SafeArea(
      top: false,
      bottom: false,
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: ListenableBuilder(
              listenable: insetChanged,
              child: widget.bodyConsumesTopPadding
                  ? body
                  : SafeArea(bottom: false, child: body),
              builder: (BuildContext context, Widget? content) => MediaQuery(
                data: media.copyWith(
                  padding: media.padding.copyWith(
                    top: inset(),
                    left: 0,
                    right: 0,
                  ),
                  viewPadding: media.viewPadding.copyWith(top: inset()),
                ),
                child: content!,
              ),
            ),
          ),
          if (shellRedesignActive(context))
            // 页头大字形态：与库页同一块底板——正文滚到页头下面时页面底色按
            // 进度铺到 90% + 背后高斯模糊（sigma 到 18），未滚动时不画；底板
            // 盖住状态栏 + 页头（实时高度，随页名收缩）+ 跳转条。
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ListenableBuilder(
                listenable: Listenable.merge(<Listenable>[
                  _controller,
                  _liveHeaderHeight,
                  _jumpBarHeight,
                ]),
                builder: (BuildContext context, Widget? _) {
                  final double height =
                      statusTop +
                      _liveHeaderHeight.value +
                      _jumpBarHeight.value;
                  final double progress =
                      !widget.bodyConsumesTopPadding || !_controller.hasClients
                      ? 0
                      : fushiMastheadProgressOf(
                          compact: fushiMastheadCompact(context),
                          motionEnabled: fushiMotionEnabled(context),
                          offset: _controller.positions.first.pixels,
                        );
                  final FushiMastheadPanel? last = panel;
                  if (last != null &&
                      last.height == height &&
                      last.progress == progress) {
                    return last;
                  }
                  return panel = FushiMastheadPanel(
                    height: height,
                    progress: progress,
                  );
                },
              ),
            )
          else
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ListenableBuilder(
                listenable: Listenable.merge(<Listenable>[
                  _scrolledUnder,
                  insetChanged,
                ]),
                builder: (BuildContext context, Widget? _) => AnimatedOpacity(
                  opacity: _scrolledUnder.value && widget.bodyConsumesTopPadding
                      ? 1
                      : 0,
                  duration: fushiMotionDuration(context, FushiMotion.short),
                  // 2026-10-09 Android 用户截图：页头 + 跳转条背后透出正文
                  // （「结果中的词头数量上限 99」压在状态栏与胶囊之间）。遮罩
                  // 实色盖满整段让位（状态栏 + 页头 + 跳转条），再往下柔和渐隐；
                  // 与库页外壳顶部遮罩同一口径（BUG-3132 的修法）。
                  //
                  // shoulderOpacity 必须同为 1：FushiTopFadeScrim 的「肩段」缺省从
                  // topOpacity 缓降到 0.82 倍，跳转条正好落在肩段下半，背后的正文
                  // 以 ~15% 透出（截图巡检：胶囊之间透出「覆写范围」）。让位区要的
                  // 是真实色，渐隐只发生在让位区以下。
                  child: FushiTopFadeScrim(
                    solidHeight: inset(),
                    topOpacity: 1,
                    shoulderOpacity: 1,
                  ),
                ),
              ),
            ),
          Positioned(
            top: statusTop,
            left: 0,
            right: 0,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                FushiHeightReporter(onHeight: _onHeaderHeight, child: header),
                FushiHeightReporter(onHeight: _onJumpBarHeight, child: jumpBar),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
