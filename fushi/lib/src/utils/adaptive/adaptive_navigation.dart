import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show
        FushiBadgeControl,
        FushiGroupedListItem,
        fushiAppleMacScale,
        fushiAppleUsesMacMetrics;
import 'package:fushi/src/utils/adaptive/apple_sidebar_library_host.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/rendering.dart' show OverflowBoxFit, RenderFlex;
import 'package:flutter/services.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/shortcuts/gamepad_forwarding_action.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/nav_bar_style.dart';
import 'package:fushi/src/utils/adaptive/nav_count_badge.dart';
import 'package:fushi/src/utils/adaptive/nav_overflow/nav_overflow_spec.dart';
import 'package:fushi/src/utils/adaptive/nav_shape.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/components/fushi_glass_surface.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show FushiCapsuleScale, kFushiFloatingCapsuleScale;
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart'
    show FushiWavyLinearProgress;
import 'package:fushi/src/utils/components/fushi_haptics.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_compact_landscape.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart'
    show shelfCoverCard;
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/components/nsfw_cover_blur.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive.dart'
    show FushiSpring, fushiExpressiveDefaultSpatial;
import 'package:fushi/src/utils/misc/platform_utils.dart' show WindowSizeClass;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_scroll_chrome.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show fushiMenuAnchorPosition, fushiMenuBoxPosition, showFushiMenu;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show
        AnimatedGlassIndicator,
        GlassButton,
        GlassContainer,
        GlassExtraButtonPosition,
        GlassQuality,
        GlassTab,
        GlassTabBar,
        GlassTabBarExtraButton,
        GlassSpring,
        LiquidGlassSettings,
        LiquidOval,
        LiquidRoundedSuperellipse,
        SpringBuilder,
        VelocitySpringBuilder;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show
        FushiFilledButton,
        FushiTextButton,
        fushiClearGlassSettings,
        fushiGlassButtonRestSettings;
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart'
    show FushiAppleSelectionLens;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;

part 'nav_rail/nav_rail_shape.part.dart';
part 'nav_rail/nav_rail_peek.part.dart';
part 'nav_rail/nav_rail_look.part.dart';
part 'nav_rail/apple_sidebar_tabs.part.dart';

class AdaptiveNavItem {
  final IconData icon;
  final IconData? selectedIcon;
  final String label;

  /// 在图标右上角叠加一个 MD3 小圆点徽标（无文字），标记该目的地为「实验性」。
  /// 底栏与侧栏共用同一渲染，徽标随之一致。
  final bool experimentalBadge;

  /// 图标右上角的待办数字角标（[NavCountBadge]）；0 = 没有。与 [experimentalBadge] 同时
  /// 给时只画数字。收进「更多」的目的地，数字合计到「更多」上。
  final int badgeCount;

  /// [badgeCount] 念给读屏听的整句（「3 张排队卡片」）。
  final String? badgeLabel;

  /// MD3 侧栏选中时图标后面的专属形状（M3E 官方 [MaterialShapes]）：选中由圆
  /// 形变过来并缓慢自转。null = 按序号从 [kNavRailFallbackShapes] 取。
  final RoundedPolygon? railShape;

  /// MD3 侧栏悬停速览卡的内容（鼠标停在图标上弹出）。null = 不弹卡，收起 rail
  /// 的名称照常进 tooltip。
  final AdaptiveNavPeek? peek;

  const AdaptiveNavItem({
    required this.icon,
    required this.label,
    this.selectedIcon,
    this.experimentalBadge = false,
    this.badgeCount = 0,
    this.badgeLabel,
    this.railShape,
    this.peek,
  });

  /// 自己合成整格语义（不读子树）的入口用这个：名称 + 角标说明。
  String get semanticsName => <String>[
    label,
    if (badgeCount > 0) badgeLabel ?? '$badgeCount',
  ].join('，');
}

/// 收纳 [items] 里 [overflow] 那几项的「更多」入口：徽标合计进来，收起来的提醒不丢。
AdaptiveNavItem _navMoreItem(List<AdaptiveNavItem> items, List<int> overflow) {
  final List<AdaptiveNavItem> badged = <AdaptiveNavItem>[
    for (final int i in overflow)
      if (items[i].badgeCount > 0) items[i],
  ];
  return AdaptiveNavItem(
    icon: FushiIcons.moreHoriz,
    label: t.home_nav_more,
    experimentalBadge: overflow.any((int i) => items[i].experimentalBadge),
    badgeCount: badged.fold(0, (int n, AdaptiveNavItem e) => n + e.badgeCount),
    badgeLabel: badged.isEmpty
        ? null
        : badged.map((AdaptiveNavItem e) => e.semanticsName).join('，'),
  );
}

/// [item] 有待办数字时叠 [NavCountBadge]；标记为实验性时，给其图标 [child] 叠加一个 MD3 小圆点 [Badge]（无 label
/// 即默认小圆点，用 error 色吸引注意），否则原样返回。底栏（Material/Cupertino）与
/// 侧栏共用，保证徽标位置/样式一致。
Widget _maybeBadge({
  required AdaptiveNavItem item,
  required Widget child,
  Key? key,
}) {
  // key 挂在外层 KeyedSubtree：导航药丸的 AnimatedSwitcher 靠它区分线框 /
  // 实心两态图标。
  if (item.badgeCount > 0) {
    return NavCountBadge(
      key: key,
      count: item.badgeCount,
      semanticsLabel: item.badgeLabel,
      child: child,
    );
  }
  if (!item.experimentalBadge) return KeyedSubtree(key: key, child: child);
  return KeyedSubtree(
    key: key,
    child: FushiBadgeControl(child: child),
  );
}

/// Marks the root of the self-drawn Material navigation (bottom bar / side rail)
/// so integration tests can locate the top-level destinations without depending
/// on the private widget type or the stock NavigationBar/NavigationRail (which
/// this no longer uses on Material).
const Key fushiMaterialNavKey = ValueKey<String>('fushi-material-nav');

/// Height of the mobile bottom bar's **content box**, in logical pixels —
/// the system gesture inset is let through by [SafeArea] on top of this.
///
/// Single source of truth for the bar's height, mirroring
/// [kAdaptiveNavRailWidth] on the rail side. MD3's nominal 80dp container
/// leaves 28dp of pure padding around a 52dp destination (32 indicator + 4 gap
/// + one labelSmall line); adding the gesture inset on top of that pushed the
/// whole bar to 104dp on a gesture-navigation phone, so it read as floating
/// above the bottom edge rather than sitting on it (BUG-2395). 64dp keeps the
/// destination untouched and drops the slack, leaving only
/// [kAdaptiveNavBarContentPadding] between the labels and the gesture area.
const double kAdaptiveNavBarContentHeight = 64;

/// Breathing room above and below the bottom bar's destinations.
/// A 52dp destination plus twice this is [kAdaptiveNavBarContentHeight].
const double kAdaptiveNavBarContentPadding = 6;

/// 「玻璃」设计系统（iOS 26）悬浮标签栏胶囊的高度（apple_music 演示 64、
/// 系统 UITabBar 实测 62）。
const double kGlassNavBarCapsuleHeight = 62;

/// 胶囊离屏幕左右边的距离。
const double kGlassNavBarSideMargin = 16;

/// 胶囊上沿与内容之间的缝。
const double _kGlassNavBarTopGap = 4;

/// 胶囊内沿到选中气泡的内边距。
const double _kGlassNavBarInnerPadding = 4;

/// 最小化后的标签栏（iOS 26 Music / Podcasts 下滑后）：只剩当前项图标的
/// 圆形胶囊，宽 = 胶囊高。
const double _kGlassNavBarMinimizedWidth = kGlassNavBarCapsuleHeight;

/// 胶囊与右侧独立搜索圆钮之间的缝（iOS 26 `Tab(role: .search)`）。
const double _kGlassNavBarTrailingGap = 10;

/// 底部 scroll edge 带往胶囊上方多伸出的高度：内容在胶囊上沿之前就开始
/// 化开，而不是到胶囊边才被盖住。
const double _kGlassNavBarEdgeOverhang = 24;

/// MD3（Material 3 Expressive）展开态导航 rail 的总宽（图标 + 文字横排的行）。
/// M3E 把 navigation drawer 并进了 expanded navigation rail，规格宽 220–360，
/// 取下限 220：比旧抽屉窄，给内容区多留地方。
const double kMaterialNavRailExpandedWidth = 220;

/// MD3（M3 Expressive）收起态导航 rail 的总宽：规格 96（旧 M3 rail 是 80）。
/// Apple 设计系统的窄条仍是 [kAdaptiveNavRailWidth]。
const double kMaterialNavRailCollapsedWidth = 96;

/// MD3 悬浮导航（底部胶囊 / 侧边面板）离屏幕边的留白。
const double kAdaptiveNavFloatingMargin = 12;

/// MD3 悬浮底栏胶囊上沿与内容（或其上方迷你播放条）之间的缝。迷你条自带
/// 离边 12 的左右留白，与胶囊同宽对齐，底下再留 8，两者叠起来间距一致。
const double kAdaptiveNavBarFloatingTopGap = 4;

/// MD3 悬浮底栏胶囊内左右留白（目的地格从这里开始排）。
const double kAdaptiveNavBarCapsulePadding = 4;

/// MD3 悬浮胶囊里目的地上下的留白（标签可见时胶囊高按它算，约 72–80）。
const double _kCapsuleVerticalPadding = 10;

/// MD3 悬浮底栏一格的最窄宽度：再窄标签就要截断，改收进「更多」。
const double _kMinNavCellWidth = 44;

/// 纯图标（标签隐藏）时一格的最窄宽度：M3 的 48dp 最小触控目标。
const double _kMinIconNavCellWidth = 48;

/// 一格除标签外的横向余量（格内左右 4 的内边距）。
const double _kNavCellLabelSlack = 8;

/// MD3 悬浮 rail 面板离窗口左 / 上 / 下的留白，与面板右侧给阴影的缝。
const double _kMaterialRailFloatingStart = 12;
const double _kMaterialRailFloatingEnd = 6;

/// MD3 悬浮 rail 占位宽比面板宽多出的量。
const double kMaterialNavRailFloatingInset =
    _kMaterialRailFloatingStart + _kMaterialRailFloatingEnd;

/// MD3 悬浮 rail 面板圆角（M3E 大容器 28）。
const double _kMaterialRailPanelRadius = 28;

/// MD3 悬浮胶囊的高度：按「选中多边形 40 + 缝 2 + 标签实际行高」加上下各
/// [_kCapsuleVerticalPadding] 算，跟随（钳到 1.3 的）文字缩放；标签隐藏时只
/// 剩药丸，取 [kAdaptiveNavBarContentHeight]（64）。此前用 64 的最小高 +
/// IntrinsicHeight，Windows 上标签字体行高偏大时下半截被胶囊圆角裁掉
/// （2026-10-06 用户截图）。
double materialNavBarCapsuleHeight(
  BuildContext context, {
  required bool showLabels,
}) {
  if (!showLabels) return kAdaptiveNavBarContentHeight;
  final TextStyle style =
      (Theme.of(context).textTheme.labelMedium ?? const TextStyle()).copyWith(
        fontWeight: FontWeight.w600,
      );
  final TextPainter painter = TextPainter(
    text: TextSpan(text: 'Ag国', style: style),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
    maxLines: 1,
  )..layout();
  final double labelHeight = painter.height;
  painter.dispose();
  return math.max(
    kAdaptiveNavBarContentHeight,
    (2 * _kCapsuleVerticalPadding +
            _kMaterialBarLabeledShapeSize +
            _kMaterialBarLabelGap +
            labelHeight)
        .ceilToDouble(),
  );
}

/// MD3 悬浮底栏右侧 FAB 的实际边长（胶囊同高、再经 [FushiCapsuleScale] 缩放）。
/// 给叠在它上方的外壳按钮（首页「后台任务」小环钮）对齐中线用。
double materialNavBarFabExtent(
  BuildContext context, {
  required bool showLabels,
}) =>
    materialNavBarCapsuleHeight(context, showLabels: showLabels) *
    kFushiFloatingCapsuleScale;

/// MD3 悬浮底栏离屏幕底边的距离：浮在手势区之上，最少 12。
double _materialNavBarBottomMargin(BuildContext context) =>
    math.max(kAdaptiveNavFloatingMargin, MediaQuery.paddingOf(context).bottom);

/// M3E rail 菜单钮的胶囊高度（与导航药丸同为全圆角）。
const double _kMaterialMenuPillHeight = 40;

/// M3 Expressive「expressive」动效方案的 default spatial 弹簧（刚度 380、
/// 阻尼比 0.8）：导航指示器选中时带一点回弹地展开，rail 展开 / 收起同用。
/// 按压类形变用的 standard 方案见 fushi_expressive.dart。
const SpringDescription _kNavExpressiveSpatial = kNavExpressiveSpatial;

/// MD3 展开 rail 一行的高度与收起 rail / 底栏指示器药丸的尺寸（M3 Expressive：
/// 行 56、药丸 56×32，全圆角）。
const double _kMaterialRailRowHeight = 56;

/// 矮窗口紧凑档（BUG-4971）：展开 rail 的行高（仍 ≥48dp 命中区）。
const double _kMaterialRailRowDenseHeight = 48;

/// MD3 展开 rail 一行的高度：[dense] = 矮窗口紧凑档。
double _materialRailRowHeight({required bool dense}) =>
    dense ? _kMaterialRailRowDenseHeight : _kMaterialRailRowHeight;

/// MD3 收起 rail 一格上下的留白（52 的形状槽 + 上下各 4 = 60 的行距）；紧凑档
/// 去掉留白，行距 52。
const double _kMaterialRailCellPadding = 4;

/// MD3 侧栏一个目的地占的纵向高度（排版用的行距）。
double _materialRailPitch({required bool extended, required bool dense}) =>
    extended
    ? _materialRailRowHeight(dense: dense)
    : _kNavRailShapeSize + (dense ? 0 : 2 * _kMaterialRailCellPadding);

@visibleForTesting
double debugNavRailRowHeight({required bool dense}) =>
    _materialRailRowHeight(dense: dense);
const double _kMaterialPillWidth = 56;
const double _kMaterialPillHeight = 32;

/// MD3 底栏选中项图标背后的专属多边形边长（用户 2026-10-24「底部栏的高亮也
/// 用跟侧边栏一样有多边形的」）：纯图标底栏 48（整格高即 48dp 命中区），带
/// 标签时 40、与标签隔 [_kMaterialBarLabelGap]。窄格再按格宽收（见
/// [AdaptiveNavTileMetrics.pillWidth]）。
const double _kMaterialBarShapeSize = 48;
const double _kMaterialBarLabeledShapeSize = 40;
const double _kMaterialBarLabelGap = 2;

/// MD3 底栏一格选中多边形（也是状态层裁剪区）的实际边长。
double _materialBarShapeSize({
  required bool showLabel,
  required double pillWidth,
}) => math.min(
  showLabel ? _kMaterialBarLabeledShapeSize : _kMaterialBarShapeSize,
  pillWidth,
);

/// 当前设计系统下导航 rail / 侧栏实际占的宽（标题栏按它缩进标题）。
double adaptiveNavRailWidthFor(BuildContext context, {required bool extended}) {
  final bool glass = isGlassDesign(context);
  if (glass) return extended ? kGlassNavSidebarWidth : kAdaptiveNavRailWidth;
  // MD3 是悬浮面板：占位宽含面板左右的留白。
  return (extended
          ? kMaterialNavRailExpandedWidth
          : kMaterialNavRailCollapsedWidth) +
      kMaterialNavRailFloatingInset;
}

/// 宽屏主导航（非 compact 尺寸档）此刻的形态。首页外壳画哪一种、桌面自绘
/// 标题栏缩进多少，都从 [resolveAdaptiveNavLayout] 这一份结果派生，两边不会
/// 各算一套。
enum AdaptiveNavLayout {
  /// 只有图标的窄条 rail（MD3 收起 rail / Apple 窄窗口窄条）。
  railCollapsed,

  /// MD3 的 M3E 展开 rail（220）。
  railExpanded,

  /// Apple 设计系统宽窗口的贴边侧栏（[AppleSidebarTabsShell] 侧栏态）。
  appleSidebar,

  /// Apple 设计系统宽窗口收成顶部标签栏（[AppleSidebarTabsShell] 标签栏态，
  /// 左边没有侧栏）。
  appleTabBar,
}

/// 窗口本身该不该给展开的侧栏（不看用户手动收展）：expanded 档且不是横屏矮
/// 窗口。
bool _navSidebarByWindow(
  BuildContext context, {
  required WindowSizeClass sizeClass,
}) =>
    sizeClass == WindowSizeClass.expanded &&
    !isFushiCompactLandscapeWindow(context);

/// 宽屏主导航此刻的形态（单一判据）。窗口默认：expanded（≥840）给展开侧栏、
/// medium 收起；横屏矮窗口（横屏手机，见 [isFushiCompactLandscapeWindow]）虽宽到
/// expanded 档也默认收起——展开侧栏占掉四分之一宽，竖向只摆得下四个目的地，
/// 顶部菜单钮 + 品牌位又吃掉三分之一高。
///
/// [userExpanded] 是用户手动选的展开 / 收起记忆（null = 没切过）：
/// - MD3：rail 顶部菜单钮切换，展开 / 收起 rail 跟着它；
/// - Apple：窗口给侧栏时，侧栏右上的按钮切成顶部标签栏（[userExpanded] ==
///   false → [AdaptiveNavLayout.appleTabBar]），与 MD3 同一个偏好；窗口不给侧栏
///   时恒是窄条，不看记忆。
AdaptiveNavLayout resolveAdaptiveNavLayout(
  BuildContext context, {
  required WindowSizeClass sizeClass,
  bool? userExpanded,
}) {
  final bool byWindow = _navSidebarByWindow(context, sizeClass: sizeClass);
  if (isGlassDesign(context)) {
    if (!byWindow) return AdaptiveNavLayout.railCollapsed;
    return userExpanded == false
        ? AdaptiveNavLayout.appleTabBar
        : AdaptiveNavLayout.appleSidebar;
  }
  return (userExpanded ?? byWindow)
      ? AdaptiveNavLayout.railExpanded
      : AdaptiveNavLayout.railCollapsed;
}

/// 宽屏主导航在内容左边占掉的宽（桌面自绘标题栏据此缩进）：标签栏态左边
/// 没有侧栏为 0，其余按 [adaptiveNavRailWidthFor]。
double adaptiveNavLeadingWidth(
  BuildContext context,
  AdaptiveNavLayout layout,
) => switch (layout) {
  AdaptiveNavLayout.appleTabBar => 0,
  AdaptiveNavLayout.railCollapsed => adaptiveNavRailWidthFor(
    context,
    extended: false,
  ),
  AdaptiveNavLayout.railExpanded || AdaptiveNavLayout.appleSidebar =>
    adaptiveNavRailWidthFor(context, extended: true),
};

/// 胶囊离屏幕底边的距离。iOS 26 的标签栏浮在 home indicator 之上、并不让出
/// 整条手势区（演示同样忽略 safe area），所以只吃掉手势区的一部分，最少 16。
double _glassNavBarBottomMargin(BuildContext context) =>
    math.max(16, MediaQuery.paddingOf(context).bottom - 12);

/// 「玻璃」设计系统展开态侧栏的总宽。macOS 27（Golden Gate）侧栏贴边
/// （edge-to-edge，紧贴窗口左 / 上 / 下缘、无外边距 / 圆角 / 投影，见
/// [AppleEdgeSidebarSurface]），这就是面板本身的宽。窄窗口（medium 尺寸档）
/// 收成只有图标的窄条，总宽回到 [kAdaptiveNavRailWidth]。
const double kGlassNavSidebarWidth = 208;

/// 侧栏行 / 选中填充的圆角与行高（macOS 26 源列表：行高 32–36、圆角 8–10）。
const double _kGlassSidebarRowRadius = 9;
const double _kGlassSidebarRowHeight = 34;

/// 玻璃窄条（侧栏收起）单格宽：图标 + 下方标签。窄条总宽仍是
/// [kAdaptiveNavRailWidth]，扣掉两侧悬浮边距后居中。
const double _kGlassSidebarCollapsedCellWidth = 60;

/// [glassMinimized] / [onGlassExpand] / [glassContentUnder] /
/// [glassSearchIndex] 只有 Apple 设计系统的悬浮胶囊读：
/// - [glassMinimized]：下滑后收成只剩当前项的小圆胶囊（点它 / 对它按
///   Enter 调 [onGlassExpand] 展开，不切 tab）；
/// - [glassContentUnder]：内容还压在胶囊下面，画底部 scroll edge 带；
/// - [glassSearchIndex]：这一项（查词 / 搜索）不进胶囊，单独画成胶囊右侧的
///   圆形玻璃钮（iOS 26 搜索 tab）。
///
/// [searchLeading]：「反转底栏方向」开启时为 true——拆出去的查词钮（Apple 圆钮
/// / MD3 FAB）挪到胶囊**起始侧**（LTR 即左侧），整条底栏成为关闭时的镜像；
/// 胶囊收起时也缩向末端，紧贴 FAB 的另一侧不留空洞。目的地顺序本身由调用方
/// 传入的 [items] 决定（已按反转排好）。
///
/// [barStyle]：底栏形态（用户偏好 `nav_bar_style`，见 [AdaptiveNavBarStyle]）。
/// 拇指转盘 / 相机模式条（`nav_overflow/`）在 MD3 悬浮胶囊与 Apple 胶囊里
/// 都画（2026-10-30 起 Apple 也接，视觉按 [NavOverflowPalette] 换成 Apple）。
Widget adaptiveBottomBar({
  required BuildContext context,
  required int currentIndex,
  required ValueChanged<int> onTap,
  required List<AdaptiveNavItem> items,
  bool glassMinimized = false,
  VoidCallback? onGlassExpand,
  bool glassContentUnder = false,
  int? glassSearchIndex,
  bool showLabels = true,
  AdaptiveNavFab? materialFab,
  bool searchLeading = false,
  ValueChanged<int>? onDragSelect,
  AdaptiveNavBarStyle barStyle = AdaptiveNavBarStyle.flat,
}) {
  // Material: each destination is its OWN gamepad/keyboard focus target, so the
  // app focus ring hugs the single selected item instead of wrapping the whole
  // bar. Directional D-pad steps between adjacent tiles through the normal
  // FushiFocus geometry; A/Enter (or a tap) selects.
  return _MaterialNavCluster(
    axis: Axis.horizontal,
    currentIndex: currentIndex,
    onTap: onTap,
    items: items,
    idPrefix: 'nav-bar',
    glassMinimized: glassMinimized,
    onGlassExpand: onGlassExpand,
    glassContentUnder: glassContentUnder,
    glassSearchIndex: glassSearchIndex,
    showLabels: showLabels,
    materialFab: materialFab,
    searchLeading: searchLeading,
    onDragSelect: onDragSelect,
    barStyle: barStyle,
  );
}

/// Self-drawn Material navigation as a row (bottom bar) or column (side rail) of
/// per-item gamepad/keyboard focus targets. Reproduces the MD3 destination look
/// (indicator pill + icon swap + label) so the app focus ring can hug a single
/// destination — the stock [NavigationBar]/[NavigationRail] only expose the
/// whole bar as one focusable region.
class _MaterialNavCluster extends StatelessWidget {
  const _MaterialNavCluster({
    required this.axis,
    required this.currentIndex,
    required this.onTap,
    required this.items,
    required this.idPrefix,
    this.leading,
    this.extended = true,
    this.onToggleExtended,
    this.glassMinimized = false,
    this.onGlassExpand,
    this.glassContentUnder = false,
    this.glassSearchIndex,
    this.showLabels = true,
    this.materialFab,
    this.searchLeading = false,
    this.onDragSelect,
    this.barStyle = AdaptiveNavBarStyle.flat,
  });

  /// 底栏形态，见 [adaptiveBottomBar]；MD3 悬浮胶囊与 Apple 胶囊都读，侧栏不读。
  final AdaptiveNavBarStyle barStyle;

  /// MD3 悬浮底栏「长按拎起选中指示器、拖到目标模块松手」的落地回调（参数同
  /// [onTap] 的序号）。null = 不启用长按拖选（侧栏、玻璃底栏、调用方没接）。
  /// 与 [onTap] 分开是因为宿主要知道「这是一次拖选」，好接上模块切换转场。
  final ValueChanged<int>? onDragSelect;

  /// [Axis.horizontal] = bottom bar; [Axis.vertical] = side rail.
  final Axis axis;
  final int currentIndex;
  final ValueChanged<int> onTap;
  final List<AdaptiveNavItem> items;

  /// Stable per-position focus id prefix; the bar and rail use distinct prefixes
  /// so their ids never collide (only one is mounted at a time anyway).
  final String idPrefix;

  /// Rail-only leading widget (the app logo). Ignored for the bottom bar.
  final Widget? leading;

  /// 侧栏形态：true = 图标 + 文字横排的展开侧栏 / rail，false = 收起。
  /// 玻璃是 208 悬浮侧栏 / 80 窄条，MD3 是 220 展开 rail / 96 收起 rail。
  /// 底栏不读它。
  final bool extended;

  /// MD3 rail 顶部菜单钮（M3E navigation rail 的 menu button）：切换展开 /
  /// 收起。null = 不画菜单钮；Apple 设计系统与底栏不读。
  final VoidCallback? onToggleExtended;

  /// 见 [adaptiveBottomBar]；只有 Apple 设计系统的底栏读。
  final bool glassMinimized;
  final VoidCallback? onGlassExpand;
  final bool glassContentUnder;

  /// 查词 / 搜索目的地：Apple 拆成胶囊右侧的圆形玻璃钮，MD3 拆成悬浮胶囊右侧
  /// 的大号 FAB（[materialFab] 非空时它留在胶囊里）。
  final int? glassSearchIndex;

  /// MD3 悬浮底栏是否在图标下显示标签（用户偏好 `nav_bar_labels_visible`，
  /// 出厂关 = 纯图标；本组件参数缺省仍为 true，由调用方传偏好值）。
  final bool showLabels;

  /// MD3 悬浮底栏右侧 FAB 的覆盖（当前页自己的主操作）；null = 用查词目的地。
  final AdaptiveNavFab? materialFab;

  /// 查词钮 / FAB 放在胶囊起始侧（反转底栏方向），见 [adaptiveBottomBar]。
  final bool searchLeading;

  Widget _cell(
    BuildContext context,
    int i, {
    bool iconOnly = false,
    double? cellWidth,
    bool glassOwnLens = false,
    bool railDense = false,
  }) {
    return _NavFocusCell(
      id: FushiFocusId('$idPrefix-$i'),
      glassOwnLens: glassOwnLens,
      railDense: railDense,
      item: items[i],
      selected: i == currentIndex,
      horizontal: axis == Axis.horizontal,
      extended: axis == Axis.vertical && extended,
      iconOnly: iconOnly,
      cellWidth: cellWidth,
      railShape: navShapeOf(items, i),
      order: i,
      onSelect: () {
        if (i != currentIndex) fushiSelectionHaptic(context);
        onTap(i);
      },
    );
  }

  /// Apple 设计系统（iOS 26）的悬浮标签栏本体：一枚放目的地的玻璃胶囊，
  /// [glassSearchIndex] 那一项拆成右侧的圆形玻璃钮。下滑最小化时胶囊收成
  /// 只剩当前项图标的圆（宽度动画；减弱动态效果下瞬间到位），其余目的地
  /// 淡出并移出焦点遍历 / 命中测试。焦点 id 与展开态一致（`nav-bar-<序号>`），
  /// 最小化圆用单独的 `nav-mini-bar`。
  ///
  /// 底栏样式（[barStyle]，2026-10-30 用户拍板「Apple 下也要真正画出拇指
  /// 转盘与相机模式条」）：拇指转盘 / 相机模式条时胶囊里换成 `nav_overflow/`
  /// 的同一份原型（Apple 配色与 lens，见 [NavOverflowPalette]），查词仍是
  /// 右侧圆钮；胶囊自己的「横拖 lens」与统一 lens 让位给原型（模式条横拨、
  /// 转盘旋钮），转盘的固定格自己画 lens。平铺保持原样。
  Widget _buildGlassTabBar(BuildContext context) {
    final int? rawSearch = glassSearchIndex;
    final int? search =
        rawSearch != null &&
            rawSearch >= 0 &&
            rawSearch < items.length &&
            items.length > 1
        ? rawSearch
        : null;
    final bool selectedInCapsule = currentIndex != search;
    // 搜索项选中时不收起（iOS 进搜索会展开搜索栏，这里至少保证能切回去）。
    final bool minimized = glassMinimized && selectedInCapsule;
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    const Curve curve = FushiMotion.standard;
    final List<int> capsuleIndices = <int>[
      for (int i = 0; i < items.length; i++)
        if (i != search) i,
    ];
    // 平铺样式直接用库的 iOS 27 标签栏；拇指转盘 / 相机模式条库里没有对应
    // 组件，仍走下面的自绘胶囊 + `nav_overflow/` 原型（2026-10-30 拍板）。
    if (!barStyle.isOverflowVariant || capsuleIndices.isEmpty) {
      return _AppleLibraryTabBar(
        items: items,
        currentIndex: currentIndex,
        onTap: onTap,
        search: search,
        tabIndices: capsuleIndices,
        minimized: minimized,
        onExpand: onGlassExpand,
        searchLeading: searchLeading,
      );
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double searchSpace = search == null
            ? 0
            : kGlassNavBarCapsuleHeight + _kGlassNavBarTrailingGap;
        final double fullWidth = math.max(
          _kGlassNavBarMinimizedWidth,
          constraints.maxWidth - searchSpace,
        );
        final double innerFull = fullWidth - 2 * _kGlassNavBarInnerPadding;
        const double innerMini =
            _kGlassNavBarMinimizedWidth - 2 * _kGlassNavBarInnerPadding;
        final bool variant =
            barStyle.isOverflowVariant && capsuleIndices.isNotEmpty;
        final Widget fullRow = variant
            ? buildNavOverflowVariant(
                barStyle,
                NavOverflowSpec(
                  items: items,
                  indices: capsuleIndices,
                  currentIndex: currentIndex,
                  // 保持 iOS 标签栏的点按切换语义（同胶囊拖动 lens 的落地），
                  // 一律走 [onTap]，不走 MD3 的拖选转场。
                  onSelect: (int i) {
                    if (i != currentIndex) fushiSelectionHaptic(context);
                    onTap(i);
                  },
                  cellBuilder: (int i, double cellWidth) => _cell(
                    context,
                    i,
                    cellWidth: cellWidth,
                    glassOwnLens: true,
                  ),
                  width: innerFull,
                  height:
                      kGlassNavBarCapsuleHeight - 2 * _kGlassNavBarInnerPadding,
                  focusIdPrefix: idPrefix,
                ),
              )
            : Row(
                children: <Widget>[
                  for (final int i in capsuleIndices)
                    Expanded(child: _cell(context, i)),
                ],
              );
        // 隐藏的那一层不挂焦点目标：FushiFocus 按几何找方向邻居，透明但仍注册
        // 的目标会让 D-pad 落到看不见的格子上。
        final Widget miniCell = selectedInCapsule
            ? _NavFocusCell(
                id: const FushiFocusId('nav-mini-bar'),
                item: items[currentIndex],
                selected: true,
                horizontal: true,
                iconOnly: true,
                onSelect: onGlassExpand ?? () {},
              )
            : const SizedBox.shrink();
        Widget layer({
          required bool shown,
          required double width,
          required Widget child,
        }) {
          return IgnorePointer(
            ignoring: !shown,
            child: ExcludeFocus(
              excluding: !shown,
              child: AnimatedOpacity(
                opacity: shown ? 1 : 0,
                duration: duration,
                curve: curve,
                child: OverflowBox(
                  alignment: AlignmentDirectional.centerStart,
                  minWidth: width,
                  maxWidth: width,
                  child: child,
                ),
              ),
            ),
          );
        }

        // 原型样式时胶囊不画统一 lens（它按整枚胶囊的格数等分对齐，与转盘的
        // 固定格 + 旋钮、模式条的滚动条带都对不上），由原型自己画。
        final int? selectedPos = selectedInCapsule && !variant
            ? capsuleIndices.indexOf(currentIndex)
            : null;
        // 搜索圆钮：默认在胶囊右侧；反转底栏方向时挪到左侧（[searchLeading]）。
        Widget searchButton(int index) => SizedBox.square(
          dimension: kGlassNavBarCapsuleHeight,
          child: GlassContainer(
            // premium 档必须自带 LiquidGlassLayer（BUG-2957），见
            // [fushiGlassQuality]。
            useOwnLayer: true,
            shape: const LiquidOval(),
            quality: fushiGlassQuality(context, prominent: true),
            settings: fushiClearGlassSettings(context, bar: true),
            child: Padding(
              padding: const EdgeInsets.all(_kGlassNavBarInnerPadding),
              child: _cell(context, index, iconOnly: true),
            ),
          ),
        );
        return SizedBox(
          height: kGlassNavBarCapsuleHeight,
          child: Row(
            children: <Widget>[
              if (searchLeading && search != null) searchButton(search),
              if (searchLeading) const Spacer(),
              // 胶囊自成一个遍历组，与搜索圆钮按两者的布局盒排 Tab 序，不随
              // 胶囊里相机模式条的滚动翻转（同 MD3 悬浮底栏，见
              // [_MaterialFloatingBar]）。
              FocusTraversalGroup(
                child: _GlassTabCapsule(
                  width: minimized ? _kGlassNavBarMinimizedWidth : fullWidth,
                  minimized: minimized,
                  itemCount: capsuleIndices.length,
                  selectedPos: selectedPos,
                  // 原型样式时横拖归原型（模式条横拨 / 转盘旋钮），胶囊不再横拖滑 lens。
                  swipeSelect: !variant,
                  duration: duration,
                  curve: curve,
                  onSelectPos: (int pos) {
                    final int i = capsuleIndices[pos];
                    if (i != currentIndex) fushiSelectionHaptic(context);
                    onTap(i);
                  },
                  children: <Widget>[
                    layer(
                      shown: !minimized,
                      width: innerFull,
                      child: minimized ? const SizedBox.shrink() : fullRow,
                    ),
                    layer(
                      shown: minimized,
                      width: innerMini,
                      child: minimized ? miniCell : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
              if (!searchLeading) const Spacer(),
              if (!searchLeading && search != null) searchButton(search),
            ],
          ),
        );
      },
    );
  }

  /// MD3 悬浮底栏（M3E floating toolbar 形态）：vibrant 饱和容器色的大胶囊 +
  /// 右侧一颗独立的大号圆角方 FAB（[AdaptiveNavFab]；默认是「查词」目的地本身，
  /// 与 Apple 胶囊把搜索拆成右侧圆钮同一个 [glassSearchIndex] 判据），随滚动
  /// 弹簧收起成当前项小胶囊（[_MaterialFloatingBar]）。
  Widget _buildMaterialFloatingBar(BuildContext context) {
    final int? rawSearch = glassSearchIndex;
    int? search;
    if (materialFab == null &&
        rawSearch != null &&
        rawSearch >= 0 &&
        rawSearch < items.length &&
        items.length > 1) {
      search = rawSearch;
    }
    final List<int> capsuleIndices = <int>[
      for (int i = 0; i < items.length; i++)
        if (i != search) i,
    ];
    AdaptiveNavFab? fab = materialFab;
    final int? searchIndex = search;
    final bool currentValid = currentIndex >= 0 && currentIndex < items.length;
    // BUG-3064：FAB 那一项（查词）选中时同样随下滑收起——胶囊里没有当前项可
    // 留，整条胶囊让位（M3E 浮动工具栏滚走、FAB 留下），回滚 / 焦点进入再展开。
    // 此前这里直接不收起，查词页往下滑底栏纹丝不动。
    final bool fabCurrent = currentIndex == searchIndex;
    final bool minimized = glassMinimized && currentValid;
    if (fab == null && searchIndex != null) {
      final AdaptiveNavItem searchItem = items[searchIndex];
      fab = AdaptiveNavFab(
        icon: searchItem.icon,
        selectedIcon: searchItem.selectedIcon,
        label: searchItem.label,
        experimentalBadge: searchItem.experimentalBadge,
        badgeCount: searchItem.badgeCount,
        badgeLabel: searchItem.badgeLabel,
        selected: currentIndex == searchIndex,
        onPressed: () {
          // 反馈 TyMqz158nj：FAB 是当前项且胶囊已让位时，FAB 就是收起态里
          // 「当前项」的那颗小钮——与胶囊目的地当前时的小胶囊同一语义：点它
          // 只展开底栏、不重复触发目的地（查词的导航入口会清空查询，清空后
          // 页面常常没有可滚动内容，回滚这条恢复路径也跟着没了，用户被困在
          // 查词页）。
          final VoidCallback? expand = onGlassExpand;
          if (fabCurrent && minimized && expand != null) {
            expand();
            return;
          }
          if (!fabCurrent) fushiSelectionHaptic(context);
          onTap(searchIndex);
        },
      );
    }
    final double capsuleHeight = materialNavBarCapsuleHeight(
      context,
      showLabels: showLabels,
    );
    return _MaterialFloatingBar(
      minimized: minimized,
      onExpand: onGlassExpand,
      showLabels: showLabels,
      currentItem: currentValid && !fabCurrent ? items[currentIndex] : null,
      expandFocusIds: <FushiFocusId>[
        FushiFocusId('$idPrefix-$currentIndex'),
        _NavMoreCell.focusId,
      ],
      fab: fab,
      fabLeading: searchLeading,
      height: capsuleHeight,
      capsule: SizedBox(
        height: capsuleHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: kAdaptiveNavBarCapsulePadding,
          ),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints box) =>
                _buildMaterialFloatingRow(context, box, capsuleIndices),
          ),
        ),
      ),
    );
  }

  /// MD3 悬浮底栏胶囊里的一排目的地（[indices] 是进胶囊的那些，按视觉序）。
  /// 标签显示时恒显示、不截断：
  /// 1. 每格要的宽 = max([_kMinNavCellWidth], 标签实宽（12 号 w600、跟随
  ///    文字缩放）+ [_kNavCellLabelSlack])；标签隐藏时每格就是最窄宽；
  /// 2. 全部放得下 → 全部出现，最宽一格乘以格数也放得下就等分，否则按所需宽
  ///    比例分（窄格自动走紧凑形态：药丸收窄、标签小一号）；纯图标时每格
  ///    至少 [_kMinIconNavCellWidth]（48 触控目标）；
  /// 3. 放不下 → 按用户的模块顺序从前往后放，剩下的收进最右的「更多」。
  ///    反转底栏方向（[searchLeading]）时整排镜像：[indices] 已是倒序，从末端
  ///    （用户顺序的开头）往回放，「更多」挪到最左、紧挨查词 FAB，菜单里仍按
  ///    用户顺序列出。
  Widget _buildMaterialFloatingRow(
    BuildContext context,
    BoxConstraints box,
    List<int> indices,
  ) {
    if (!box.hasBoundedWidth || indices.isEmpty) {
      return Row(
        children: <Widget>[
          for (final int i in indices) Expanded(child: _cell(context, i)),
        ],
      );
    }
    final double width = box.maxWidth;
    if (this.barStyle.isOverflowVariant) {
      final ValueChanged<int> select = onDragSelect ?? onTap;
      return buildNavOverflowVariant(
        this.barStyle,
        NavOverflowSpec(
          items: items,
          indices: indices,
          currentIndex: currentIndex,
          onSelect: (int i) {
            if (i != currentIndex) fushiSelectionHaptic(context);
            select(i);
          },
          cellBuilder: (int i, double cellWidth) =>
              _cell(context, i, cellWidth: cellWidth),
          width: width,
          height: box.maxHeight.isFinite
              ? box.maxHeight
              : kAdaptiveNavBarContentHeight,
          focusIdPrefix: idPrefix,
        ),
      );
    }
    final TextStyle style =
        (Theme.of(context).textTheme.labelMedium ?? const TextStyle()).copyWith(
          fontWeight: FontWeight.w600,
        );
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final TextDirection direction = Directionality.of(context);
    double need(String label) {
      if (!showLabels) return _kMinIconNavCellWidth;
      final TextPainter painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: direction,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final double labelWidth = painter.width;
      painter.dispose();
      return math.max(_kMinNavCellWidth, labelWidth + _kNavCellLabelSlack);
    }

    final Map<int, double> needs = <int, double>{
      for (final int i in indices) i: need(items[i].label),
    };
    final double total = needs.values.fold(0, (double a, double b) => a + b);
    final List<int> visible = <int>[];
    double? moreNeed;
    if (total <= width) {
      visible.addAll(indices);
    } else {
      final double more = need(t.home_nav_more);
      moreNeed = more;
      double used = more;
      final Iterable<int> fillOrder = searchLeading
          ? indices.reversed
          : indices;
      final Set<int> fits = <int>{};
      for (final int i in fillOrder) {
        if (used + needs[i]! > width) break;
        fits.add(i);
        used += needs[i]!;
      }
      visible.addAll(indices.where(fits.contains));
    }
    final List<int> overflow = <int>[
      for (final int i in searchLeading ? indices.reversed : indices)
        if (!visible.contains(i)) i,
    ];
    final double? moreSlot = moreNeed;
    final List<double> slotNeeds = <double>[
      for (final int i in visible) needs[i]!,
      if (moreSlot != null) moreSlot,
    ];
    final double slotTotal = slotNeeds.fold(0, (double a, double b) => a + b);
    final double maxNeed = slotNeeds.fold(
      0,
      (double a, double b) => math.max(a, b),
    );
    final bool equal = maxNeed * slotNeeds.length <= width;
    double cellWidthOf(double slotNeed) =>
        equal ? width / slotNeeds.length : width * slotNeed / slotTotal;
    int flexOf(double slotNeed) => equal ? 1 : (slotNeed * 10).round();
    // 唯一一枚在项间滑动的指示器（[_SlidingIndicatorScope]）：当前页在「更多」
    // 里时滑到「更多」那格，是 FAB 那一项（查词）时不画。
    final FushiFocusId? selectedId = visible.contains(currentIndex)
        ? FushiFocusId('$idPrefix-$currentIndex')
        : (overflow.contains(currentIndex) ? _NavMoreCell.focusId : null);
    final _FloatingBarStyle? barStyle = _FloatingBarStyle.maybeOf(context);
    final Widget? moreCell = moreSlot == null
        ? null
        : Expanded(
            flex: flexOf(moreSlot),
            child: _NavMoreCell(
              items: items,
              overflow: overflow,
              currentIndex: currentIndex,
              onTap: onTap,
              cellWidth: cellWidthOf(moreSlot),
            ),
          );
    final ValueChanged<int>? dragSelect = onDragSelect;
    return _SlidingIndicatorScope(
      selectedId: selectedId,
      // 与侧栏同一枚液态墨滴：槽是方的，滑动时画成拉伸的圆，落定交给选中项
      // 的多边形由圆变形（[NavMorphShape]）。
      liquid: true,
      color: barStyle?.indicator ?? Theme.of(context).colorScheme.tertiary,
      // 长按拖选只认胶囊里看得见的目的地；「更多」不参与（拖到它上面松手 =
      // 取消），FAB（查词）不在胶囊里。
      dragTargets: dragSelect == null
          ? null
          : <FushiFocusId, int>{
              for (final int i in visible) FushiFocusId('$idPrefix-$i'): i,
            },
      dragExcludedId: moreCell == null ? null : _NavMoreCell.focusId,
      onDragSelect: dragSelect,
      hoverColor: barStyle?.content ?? Theme.of(context).colorScheme.onSurface,
      child: Row(
        children: <Widget>[
          if (searchLeading && moreCell != null) moreCell,
          for (final int i in visible)
            Expanded(
              flex: flexOf(needs[i]!),
              child: _cell(context, i, cellWidth: cellWidthOf(needs[i]!)),
            ),
          if (!searchLeading && moreCell != null) moreCell,
        ],
      ),
    );
  }

  /// 侧栏面板：原悬浮面板 / 色脊（平滑圆角的悬浮色块）/ 镂空脊（贴边色块 +
  /// 当前项缺口）。目的地的配色经 [_RailLookScope] 下发。
  Widget _railSurface(
    BuildContext context, {
    required _RailLook? look,
    required bool glassDesign,
    required Widget child,
  }) {
    if (look == null) {
      return _FloatingNavSurface(
        paint: !glassDesign,
        borderRadius: BorderRadius.circular(_kMaterialRailPanelRadius),
        child: child,
      );
    }
    final Widget scoped = _RailLookScope(look: look, child: child);
    if (look.standard) {
      // M3E 标准侧栏：贴边直角、无阴影、不铺底——路由层页面背景（渐变 / 形状 /
      // 用户背景图）从侧栏底下一直铺过来，侧栏与内容同处一张底上。
      return scoped;
    }
    if (look.notch) {
      return _RailNotchSurface(
        color: look.accent.container,
        // 这里的 context 在侧栏自己的 SafeArea 之外：顶部安全区 = 色块要补画的高度。
        topBleed: MediaQuery.paddingOf(context).top,
        child: scoped,
      );
    }
    return _FloatingNavSurface(
      borderRadius: BorderRadius.circular(_kRailSpineRadius),
      shape: shellShape(context, BorderRadius.circular(_kRailSpineRadius)),
      color: look.accent.container,
      // 色脊底是半透明色差，投影会透出来发脏（2026-12-15 用户）。
      elevated: false,
      child: scoped,
    );
  }

  /// MD3 侧栏目的地列表（视口内）的自然高度。
  double _railListExtent({
    required bool notchRail,
    required bool railExtended,
    required bool dense,
  }) =>
      (notchRail ? 0 : 8) +
      items.length * _materialRailPitch(extended: railExtended, dense: dense);

  /// 侧栏目的地的滚动视口：只有一枚在项间纵向滑动的指示器；镂空脊下滚动控制器
  /// 交给缺口（[_RailNotchSurfaceState]）。
  Widget _railList(
    BuildContext context, {
    required bool glassDesign,
    required bool notchRail,
    required bool railExtended,
    required _RailLook? look,
    required ColorScheme colors,
    required bool dense,
    required List<Widget> Function({required double? cellWidth, bool railDense})
    buildTiles,
  }) {
    // 反馈 #ChIDEam2hf：桌面默认会给 SingleChildScrollView 画常驻滚动条，
    // 项高只差一点点溢出时就整条竖线立在侧栏上，既多余又难看。侧栏
    // 只靠滚轮 / 触摸 / 焦点自动滚入滚动，不画滚动条。
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: _RailScrollView(
        // 侧栏同样只有一枚在项间纵向滑动的指示器（2026-10-06
        // 用户「侧边栏也要有切换动画」）：收起 rail 的 56×32
        // 药丸、展开 rail 的整行药丸都由它滑过去，选中项超出
        // 可视区时自动滚进来。Apple 设计系统的行不登记药丸槽，
        // 滑块不画。
        child: _SlidingIndicatorScope(
          selectedId: currentIndex >= 0 && currentIndex < items.length
              ? FushiFocusId('$idPrefix-$currentIndex')
              : null,
          // MD3 侧栏是液态墨滴（M3E 组合方案，2026-10-23）：
          // 收起态墨滴与落定后的专属形状同为 primary，展开态
          // 是 secondaryContainer 整行药丸。
          liquid: !glassDesign,
          color: isEinkTheme(context)
              ? colors.onSurface
              : (look != null
                    ? (railExtended ? look.rowFill : look.accent.indicator)
                    : (railExtended
                          ? colors.secondaryContainer
                          : colors.primary)),
          child: Column(
            children: <Widget>[
              // 镂空脊首尾的缺口余量在视口外（见 build），这里不再占位。
              if (!notchRail) const SizedBox(height: 8),
              for (final Widget tile in buildTiles(
                cellWidth: null,
                railDense: dense,
              ))
                Padding(
                  padding: EdgeInsets.symmetric(vertical: glassDesign ? 1 : 0),
                  child: tile,
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool horizontal = axis == Axis.horizontal;
    final bool glassDesign = isGlassDesign(context);
    // 侧栏是否展开（图标 + 文字横排）；收起的 rail 与底栏都是「图标为主」。
    final bool railExtended = !horizontal && extended;

    // MD3 底栏格宽不足时（手机竖屏最多 8 个入口，每格约 45dp）药丸宽度按格宽
    // 收窄、标签缩小一号并按格宽省略，而不是被硬压溢出；所有入口的标签恒显示
    // （2026-10-05 用户反馈：此前一度改成「仅选中项显示标签」，要求恢复全部文字）。
    // 侧栏与玻璃胶囊恒为完整形态（cellWidth: null）。
    List<Widget> buildTiles({
      required double? cellWidth,
      bool railDense = false,
    }) => <Widget>[
      for (int i = 0; i < items.length; i++)
        _cell(context, i, cellWidth: cellWidth, railDense: railDense),
    ];

    // 结构恒定：无论 MD3 / 毛玻璃 / 液态 / 玻璃设计系统，外层永远是同一个
    // [_NavSurfaceBackdrop]，带 [fushiMaterialNavKey] 的 Material 永远在它的
    // 同一个槽位里，切换时只换背景槽与几何参数。旧实现按「是否玻璃」把 Material
    // 包进 / 拆出 FushiGlassSurface，设计系统一切换整条导航（含各目的地的焦点
    // 目标）就在同一帧里被重挂，Mac 调试版触发 `_elements.contains(element)`
    // 断言。MD3 的底色 / 毛玻璃 / eink 描边都画在悬浮胶囊 / 面板
    // （[_FloatingNavSurface]）上。
    if (horizontal) {
      // 玻璃设计系统（iOS 26）：底栏是离左右 16、离底 ≥16 的悬浮玻璃胶囊
      // （+ 右侧搜索圆钮），胶囊本体在前景里画（随最小化变宽窄，见
      // [_buildGlassTabBar]）；背景槽只画底部 scroll edge 带——从导航区上沿
      // 再往上伸 24，内容在胶囊上方就开始化开。手势区不再整条让出
      // （SafeArea 不吃 bottom）。
      // MD3（M3 Expressive，2026-10-06 用户「底部栏改为 m3e 悬浮的」）：离左右
      // 12、离底 ≥12 的悬浮全胶囊（surfaceContainer + 阴影，不贴边、不占满宽），
      // 内高 64；选中项是 56×32 的全圆角 secondaryContainer 药丸（expressive
      // spatial 弹簧带回弹地展开），12 号 w500 标签恒显示；目的地太多放不下时
      // 先收窄格宽 / 小一号字，再放不下就把超出的收进最右的「更多」（见
      // [_buildMaterialFloatingRow]），标签不截断。手势区不整条让出：胶囊浮在
      // 它上面（与 Apple 胶囊同一套 extendBody 让内容从下面滚过）。
      final double glassBottom = glassDesign
          ? _glassNavBarBottomMargin(context)
          : _materialNavBarBottomMargin(context);
      return _NavSurfaceBackdrop(
        baseColor: colors.surfaceContainer,
        glassBackground: glassDesign
            ? Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  Positioned(
                    left: 0,
                    right: 0,
                    top: -_kGlassNavBarEdgeOverhang,
                    bottom: 0,
                    child: FushiAppleScrollEdge(
                      side: FushiScrollEdgeSide.bottom,
                      visible: glassContentUnder,
                      // 只是一层淡淡的压暗 + 轻模糊：胶囊要透出并折射后面
                      // 的内容，底色铺满就只剩一块平板（iOS 26 同样很淡）。
                      maxSigma: 4,
                      maxAlpha: 0.4,
                    ),
                  ),
                ],
              )
            : null,
        child: Material(
          key: fushiMaterialNavKey,
          // 悬浮胶囊之外完全透明，内容从下面滚过；底色 / 阴影 / eink 描边都画在
          // 胶囊（[_FloatingNavSurface]）上。
          type: MaterialType.transparency,
          // Clamp text scaling exactly like the stock NavigationBar: at the
          // system's largest font sizes an unclamped label would push the bar to
          // a third of the screen.
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.3,
            child: SafeArea(
              top: false,
              bottom: false,
              // minHeight, not a fixed height: even clamped, a scaled label can
              // outgrow the content box, and a fixed box would overflow instead
              // of growing (the old 80 only hid this behind spare room).
              // IntrinsicHeight is what makes that "grow" well defined — each
              // destination centers itself inside the row, so under a loose
              // constraint the row would otherwise stretch to the whole screen.
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: glassDesign
                      ? kGlassNavBarCapsuleHeight +
                            _kGlassNavBarTopGap +
                            glassBottom
                      : kAdaptiveNavBarContentHeight +
                            kAdaptiveNavBarFloatingTopGap +
                            glassBottom,
                ),
                child: Padding(
                  padding: glassDesign
                      ? EdgeInsets.fromLTRB(
                          kGlassNavBarSideMargin,
                          _kGlassNavBarTopGap,
                          kGlassNavBarSideMargin,
                          glassBottom,
                        )
                      : EdgeInsets.fromLTRB(
                          kAdaptiveNavFloatingMargin,
                          kAdaptiveNavBarFloatingTopGap,
                          kAdaptiveNavFloatingMargin,
                          glassBottom,
                        ),
                  child: glassDesign
                      // 底部浮动胶囊与查词圆钮同样按全局胶囊比例缩
                      // （[kFushiFloatingCapsuleScale]，2026-10-30 用户「胶囊
                      // 最好就是所有地方都要生效」）。
                      ? FushiCapsuleScale(child: _buildGlassTabBar(context))
                      : FushiCapsuleScale(
                          child: _buildMaterialFloatingBar(context),
                        ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    // 玻璃设计系统（macOS 26）：侧栏是离窗口左 / 上 / 下 8、圆角 20 的悬浮
    // 玻璃面板，宽窗口展开、medium 档收成窄条。MD3（M3 Expressive navigation
    // rail）：展开态 220 宽（行高 56、图标 + 文字横排、选中药丸撑满整行，取代
    // 旧 navigation drawer），收起态 96 宽（56×32 药丸 + 下方 12 号标签）；
    // 顶部是切换两态的菜单钮（[onToggleExtended]）+ 品牌位，宽度变化走
    // spatial 弹簧（[_AnimatedRailWidth]）。2026-10-06 用户「横屏也改为 m3e
    // 悬浮的」：MD3 rail 不再是贴边整列，而是离窗口左 / 上 / 下 12 的悬浮
    // 圆角面板（surfaceContainer + 阴影，[_FloatingNavSurface]），面板右侧留 6
    // 给阴影；占位宽 = 面板宽 + [kMaterialNavRailFloatingInset]。
    // 两套的行都从上往下排（品牌位在顶），不再在剩余高度里居中。
    final double railWidth = railExtended
        ? (glassDesign ? kGlassNavSidebarWidth : kMaterialNavRailExpandedWidth)
        : (glassDesign
              ? kAdaptiveNavRailWidth
              : kMaterialNavRailCollapsedWidth);
    // 贴边侧栏的内容内边距（面板本身不再离窗口留边）。
    const double glassInset = 8;
    // 重设计侧栏（镂空脊 / 色脊，见 nav_rail_look.part.dart）；null = 原悬浮面板。
    final _RailLook? look = glassDesign ? null : _RailLook.resolve(context);
    final bool notchRail = look?.notch ?? false;
    // M3E 标准侧栏同样贴边铺满占位宽、不留悬浮留白。
    final bool flushRail = notchRail || (look?.standard ?? false);
    final VoidCallback? toggle = glassDesign ? null : onToggleExtended;
    final Widget? menu = toggle == null
        ? null
        : _NavRailMenuButton(
            extended: railExtended,
            onPressed: toggle,
            color: look?.foreground,
          );
    final Widget? brand = leading;
    // 品牌位：收起 rail 居中 64；展开态（玻璃侧栏 / MD3 展开 rail）靠起始边、
    // 缩到 56 的应用图标（FittedBox 等比缩）；MD3 展开态与菜单钮同排时缩到 48。
    final Widget header;
    if (menu != null && railExtended) {
      header = Padding(
        padding: const EdgeInsetsDirectional.only(start: 4, bottom: 4),
        child: Row(
          children: <Widget>[
            menu,
            if (brand != null) ...<Widget>[
              const SizedBox(width: 8),
              SizedBox.square(dimension: 48, child: brand),
            ],
          ],
        ),
      );
    } else {
      header = Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (menu != null)
            Padding(padding: const EdgeInsets.only(bottom: 4), child: menu),
          if (brand != null)
            Align(
              alignment: railExtended
                  ? AlignmentDirectional.centerStart
                  : Alignment.center,
              widthFactor: railExtended ? null : 1,
              heightFactor: 1,
              child: SizedBox(
                width: glassDesign || railExtended ? 56 : null,
                height: glassDesign || railExtended ? 56 : null,
                child: brand,
              ),
            ),
        ],
      );
    }
    return _NavSurfaceBackdrop(
      baseColor: colors.surface,
      materialFill: look != null && look.standard
          ? look.accent.container
          : null,
      child: Material(
        key: fushiMaterialNavKey,
        // 悬浮面板之外透明；底色 / 阴影 / eink 描边画在 [_FloatingNavSurface]。
        type: MaterialType.transparency,
        child: _AnimatedRailWidth(
          width: glassDesign
              ? railWidth
              : railWidth + kMaterialNavRailFloatingInset,
          child: SafeArea(
            right: false,
            child: Padding(
              // 镂空脊贴边铺满占位宽，不留悬浮留白。
              padding: glassDesign || flushRail
                  ? EdgeInsets.zero
                  : const EdgeInsetsDirectional.fromSTEB(
                      _kMaterialRailFloatingStart,
                      _kMaterialRailFloatingStart,
                      _kMaterialRailFloatingEnd,
                      _kMaterialRailFloatingStart,
                    ),
              // 速览卡贴在这块悬浮面板的右缘外（见 [_NavRailPeekScope]）。
              child: _NavRailPeekScope(
                enabled: !glassDesign,
                child: _railSurface(
                  context,
                  look: look,
                  glassDesign: glassDesign,
                  // 面板按当前宽、内容按目标宽（见 [_AnimatedRailWidth]）。
                  child: _RailTargetWidth(
                    child: Padding(
                      padding: glassDesign
                          ? EdgeInsets.symmetric(
                              horizontal: railExtended
                                  ? glassInset
                                  : (kAdaptiveNavRailWidth -
                                            _kGlassSidebarCollapsedCellWidth) /
                                        2,
                              vertical: glassInset,
                            )
                          : (notchRail
                                // 镂空脊：目的地排在「缺口起始边 → 侧栏内缘」这一段里
                                // 居中 / 铺开，上方多留一点给贴边的菜单钮。
                                ? EdgeInsetsDirectional.fromSTEB(
                                    _kRailNotchStart + (railExtended ? 12 : 0),
                                    18,
                                    railExtended ? 12 : 0,
                                    _kRailNotchBottomInset,
                                  )
                                : EdgeInsets.symmetric(
                                    horizontal: railExtended ? 12 : 0,
                                    vertical: 8,
                                  )),
                      child: Column(
                        children: <Widget>[
                          if (menu != null || brand != null) header,
                          // 镂空脊：缺口上沿的内凹圆角让在列表视口外（视口顶 −
                          // bleed − fillet 仍在侧栏里），当前项滚到视口顶时缺口不被截。
                          if (notchRail)
                            const SizedBox(
                              height: _kRailNotchFillet + _kRailNotchBleed,
                            ),
                          // 矮窗口下所有 tile 的总高可能超过可用高度（BUG-4971）：先
                          // 换紧凑行距（收起 60→52、展开 56→48，命中区仍 ≥48dp），
                          // 还放不下就在视口里滚动，不裁条目、不 RenderFlex 溢出。
                          Expanded(
                            child: LayoutBuilder(
                              builder:
                                  (BuildContext context, BoxConstraints box) =>
                                      _railList(
                                        context,
                                        glassDesign: glassDesign,
                                        notchRail: notchRail,
                                        railExtended: railExtended,
                                        look: look,
                                        colors: colors,
                                        // Apple 设计系统的侧栏行另有尺寸，不走紧凑档。
                                        dense:
                                            !glassDesign &&
                                            _railListExtent(
                                                  notchRail: notchRail,
                                                  railExtended: railExtended,
                                                  dense: false,
                                                ) >
                                                box.maxHeight,
                                        buildTiles: buildTiles,
                                      ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Apple 平铺底栏胶囊里最多几格（iOS `UITabBarController`：超过 5 个 tab 时
/// 前 4 个平铺、第 5 格是「更多」）。查词圆钮在胶囊外，不计入。
const int _kAppleTabBarMaxSlots = 5;

/// Apple 设计系统平铺底栏（2026-11-24 用户「底部栏也不太像 iOS 27」）：库的
/// [GlassTabBar.minimizable]（iOS 27 `UITabBar` + `.tabBarMinimizeBehavior`，
/// 选中透镜用库默认的 1.20 indicatorJelly），查词 / 搜索目的地是库的
/// [GlassTabBarExtraButton]（`selected` 时库隐藏胶囊里的选中 pill，只这一颗
/// 宣告选中），钉在末端、最小化时不收起（`Tab(role: .search)` 圆钮）。
///
/// - 「更多」（用户 2026-11-24）：胶囊里的目的地超过 [_kAppleTabBarMaxSlots]
///   个时只平铺前 4 个（按用户在「导航与首页」排的顺序），第 5 格是「更多」，
///   点开 Apple 玻璃菜单（[showFushiMenu] 的 Apple 分支）列出其余目的地，当前
///   所在项打勾；当前目的地在菜单里时透镜停在「更多」上。宽屏同样最多 5 格；
/// - 玻璃画质：栏按 [fushiGlassQuality] 的 prominent 口径取档，材质（含实色档的
///   不透明零模糊）来自 [FushiGlassScope] 映射的库主题，不另传 settings；
/// - 最小化：仍由宿主的 [FushiAppleScrollChrome] 决定，点最小化圆走
///   [onExpand]；搜索项选中时不收起（调用方已判）；
/// - 焦点：整条栏是一个 [GamepadNavCluster] 焦点站（与 iOS 原生 tab bar 同一
///   写法），方向键 / 手柄左右在全部目的地（含收进「更多」的和查词钮）间逐个
///   切换；Enter / A 打开「更多」菜单（菜单内方向键 + Enter 选、Esc 关）。鼠标 /
///   触摸照常点库的格。名称进 tooltip 与库的 Semantics，「更多」的语义带上
///   收进去的目的地名；
/// - 反转底栏方向（[searchLeading]）：库的额外按钮在可最小化形态里只能排在
///   末端，起始侧的搜索圆钮改用库的 [GlassButton]，胶囊 pill 选中 lens 在搜索
///   选中时用 `showIndicator: false` 隐去。
class _AppleLibraryTabBar extends StatefulWidget {
  const _AppleLibraryTabBar({
    required this.items,
    required this.currentIndex,
    required this.onTap,
    required this.search,
    required this.tabIndices,
    required this.minimized,
    required this.onExpand,
    required this.searchLeading,
  });

  final List<AdaptiveNavItem> items;
  final int currentIndex;
  final ValueChanged<int> onTap;

  /// 拆成独立圆钮的查词目的地；null = 没有。
  final int? search;

  /// 进胶囊的目的地（视觉序，不含 [search]）。
  final List<int> tabIndices;
  final bool minimized;
  final VoidCallback? onExpand;
  final bool searchLeading;

  @override
  State<_AppleLibraryTabBar> createState() => _AppleLibraryTabBarState();
}

class _AppleLibraryTabBarState extends State<_AppleLibraryTabBar> {
  /// 整条底栏（胶囊 + 查词钮）：「更多」格的位置按库的布局从它推出来。不给
  /// 「更多」的图标挂 GlobalKey——库会同时挂出未选中行与透镜下的选中行，同一
  /// 图标两份，GlobalKey 会重复。
  final GlobalKey _barKey = GlobalKey(debugLabel: 'apple-tab-bar');

  List<int> get _shown => widget.tabIndices.length > _kAppleTabBarMaxSlots
      ? widget.tabIndices.sublist(0, _kAppleTabBarMaxSlots - 1)
      : widget.tabIndices;

  List<int> get _overflow => widget.tabIndices.length > _kAppleTabBarMaxSlots
      ? widget.tabIndices.sublist(_kAppleTabBarMaxSlots - 1)
      : const <int>[];

  void _select(int i) {
    if (i != widget.currentIndex) fushiSelectionHaptic(context);
    widget.onTap(i);
  }

  Future<void> _openMore() async {
    final List<int> overflow = _overflow;
    if (overflow.isEmpty) return;
    final RenderObject? box = _barKey.currentContext?.findRenderObject();
    if (box is! RenderBox) return;
    // 锚在「更多」整格：库的胶囊从起始边铺到查词钮前（末端查词钮占一个栏高
    // + 库默认间距 8；起始侧查词钮占一个栏高 + [_kGlassNavBarTrailingGap]），
    // 格宽等分，「更多」是最后一格。菜单从格上方展开。格子按栏的本地坐标算，
    // 换算到菜单路由的 Overlay 由 showFushiMenu 做。
    final bool hasSearch = widget.search != null;
    final int cells = _shown.length + 1;
    Rect moreCell(Size bar) {
      final double pillStart = hasSearch && widget.searchLeading
          ? kGlassNavBarCapsuleHeight + _kGlassNavBarTrailingGap
          : 0;
      final double pillEnd = hasSearch && !widget.searchLeading
          ? bar.width - kGlassNavBarCapsuleHeight - 8
          : bar.width;
      final double cellWidth = (pillEnd - pillStart) / cells;
      return Rect.fromLTWH(pillEnd - cellWidth, 0, cellWidth, bar.height);
    }

    final int? picked = await showFushiMenu<int>(
      context: context,
      positionBuilder: fushiMenuBoxPosition(box, rect: moreCell),
      semanticLabel: t.home_nav_more,
      // Apple 菜单给 initialValue 对应项画行尾对勾。
      initialValue: overflow.contains(widget.currentIndex)
          ? widget.currentIndex
          : null,
      items: <PopupMenuEntry<int>>[
        for (final int i in overflow)
          PopupMenuItem<int>(
            value: i,
            // iOS 27 菜单行：文字在前、图标（带徽标）在行尾；当前项的行首
            // 对勾由 Apple 菜单按 initialValue 画。
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    widget.items[i].label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 12),
                _maybeBadge(
                  item: widget.items[i],
                  child: FushiIcon(
                    i == widget.currentIndex
                        ? (widget.items[i].selectedIcon ?? widget.items[i].icon)
                        : widget.items[i].icon,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    if (picked == null || !mounted) return;
    _select(picked);
  }

  Widget _glyph(AdaptiveNavItem item, {required bool selected}) => FushiTooltip(
    message: item.label,
    excludeFromSemantics: true,
    child: _maybeBadge(
      item: item,
      child: FushiIcon(selected ? (item.selectedIcon ?? item.icon) : item.icon),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final List<AdaptiveNavItem> items = widget.items;
    final int currentIndex = widget.currentIndex;
    final int? search = widget.search;
    final List<int> shown = _shown;
    final List<int> overflow = _overflow;
    final bool searchSelected = search != null && currentIndex == search;
    final bool moreSelected = overflow.contains(currentIndex);
    final bool minimizedShowsCurrent = widget.minimized && moreSelected;
    final int selectedPos = moreSelected
        ? shown.length
        : math.max(0, shown.indexOf(currentIndex));
    final GlassQuality quality = fushiGlassQuality(context, prominent: true);
    final bool overPlatformView = fushiGlassOverPlatformView(context);

    final AdaptiveNavItem moreItem = _navMoreItem(items, overflow);
    // 「更多」的读屏语义带上收进去的目的地名（也就交代了还有几项）。
    final String moreSemantics = <String>[
      t.home_nav_more,
      for (final int i in overflow) items[i].semanticsName,
    ].join('，');

    Widget tabBar({GlassTabBarExtraButton? extraButton}) =>
        GlassTabBar.minimizable(
          tabs: <GlassTab>[
            for (final int i in shown)
              GlassTab(
                icon: _glyph(items[i], selected: false),
                activeIcon: _glyph(items[i], selected: true),
                // 主导航底栏纯图标（CLAUDE.md UI 硬规则）：名称只进 tooltip
                // 与 Semantics。
                semanticLabel: items[i].semanticsName,
              ),
            if (overflow.isNotEmpty)
              // 缩起态（用户 2026-11-24）：库的最小化圆只画被选中那一格
              // （`GlassTabBar.minimizable` 没有自定义最小化内容的参数，
              // `collapsedLogoBuilder` 只在 searchable 形态的 searchConfig
              // 里），当前目的地收在「更多」里时圆里会是「⋯」。缩起期间把
              // 这一格换成当前目的地自己的图标 / 徽标 / 语义，展开后恢复「更多」。
              if (minimizedShowsCurrent)
                GlassTab(
                  icon: _glyph(items[currentIndex], selected: true),
                  activeIcon: _glyph(items[currentIndex], selected: true),
                  semanticLabel: items[currentIndex].semanticsName,
                )
              else
                GlassTab(
                  icon: _glyph(moreItem, selected: false),
                  activeIcon: _glyph(moreItem, selected: true),
                  semanticLabel: moreSemantics,
                ),
          ],
          selectedIndex: selectedPos,
          onTabSelected: (int pos) {
            if (pos >= shown.length) {
              unawaited(_openMore());
            } else {
              _select(shown[pos]);
            }
          },
          minimized: widget.minimized,
          onMinimizedTabTap: widget.onExpand,
          extraButton: extraButton,
          horizontalPadding: 0,
          verticalPadding: 0,
          barHeight: kGlassNavBarCapsuleHeight,
          showIndicator: !searchSelected,
          selectedIconColor: apple.accent,
          quality: quality,
          platformViewBackdrop: overPlatformView,
        );

    final Widget bar;
    if (search == null) {
      bar = tabBar();
    } else if (!widget.searchLeading) {
      bar = tabBar(
        extraButton: GlassTabBarExtraButton(
          icon: _glyph(items[search], selected: searchSelected),
          onTap: () => _select(search),
          label: items[search].semanticsName,
          size: kGlassNavBarCapsuleHeight,
          position: GlassExtraButtonPosition.afterSearch,
          collapseOnSearchFocus: false,
          selected: searchSelected,
        ),
      );
    } else {
      bar = Row(
        children: <Widget>[
          GlassButton(
            icon: _glyph(items[search], selected: searchSelected),
            onTap: () => _select(search),
            label: items[search].semanticsName,
            width: kGlassNavBarCapsuleHeight,
            height: kGlassNavBarCapsuleHeight,
            iconColor: searchSelected ? apple.accent : null,
            isSelected: searchSelected,
            // premium 档必须自带 LiquidGlassLayer（BUG-2957）。
            useOwnLayer: true,
            quality: quality,
            platformViewBackdrop: overPlatformView,
          ),
          const SizedBox(width: _kGlassNavBarTrailingGap),
          Expanded(child: tabBar()),
        ],
      );
    }
    return SizedBox(
      key: _barKey,
      height: kGlassNavBarCapsuleHeight,
      child: GamepadNavCluster(
        axis: Axis.horizontal,
        count: items.length,
        currentIndex: currentIndex,
        onSelect: _select,
        // 缩起时 Enter / A 是展开（与点最小化圆同一动作），展开时打开「更多」。
        onActivate: widget.minimized
            ? widget.onExpand
            : (overflow.isEmpty ? null : () => unawaited(_openMore())),
        child: bar,
      ),
    );
  }
}

/// MD3 悬浮底栏右侧那颗独立 FAB 的内容（应用级主操作）。默认由
/// [adaptiveBottomBar] 用「查词」目的地生成；调用方可以换成当前页自己的主操作
/// （例如视频源后台补刮任务），保证同一时刻屏幕上只有这一颗。
@immutable
class AdaptiveNavFab {
  const AdaptiveNavFab({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.selectedIcon,
    this.selected = false,
    this.experimentalBadge = false,
    this.badgeCount = 0,
    this.badgeLabel,
  });

  final IconData icon;
  final IconData? selectedIcon;

  /// tooltip / 读屏名（FAB 本身不画字）。
  final String label;
  final VoidCallback onPressed;

  /// 它代表的目的地正是当前页（实心图标）。
  final bool selected;
  final bool experimentalBadge;

  /// 同 [AdaptiveNavItem.badgeCount] / [AdaptiveNavItem.badgeLabel]。
  final int badgeCount;
  final String? badgeLabel;
}

/// MD3 悬浮底栏胶囊内的配色与标签开关，由 [_MaterialFloatingBar] 提供给
/// 里面的目的地（[_FushiNavTile]）：vibrant 胶囊上的前景、选中指示器与其前景。
/// 侧轨不挂它，目的地照旧 surface 配色。
class _FloatingBarStyle extends InheritedWidget {
  const _FloatingBarStyle({
    required this.showLabels,
    required this.content,
    required this.indicator,
    required this.onIndicator,
    required super.child,
  });

  final bool showLabels;

  /// 胶囊上未选中的图标 / 标签色。
  final Color content;

  /// 选中项指示器药丸色（比胶囊更深一阶）与其上的图标色。
  final Color indicator;
  final Color onIndicator;

  static _FloatingBarStyle? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_FloatingBarStyle>();

  @override
  bool updateShouldNotify(_FloatingBarStyle oldWidget) =>
      oldWidget.showLabels != showLabels ||
      oldWidget.content != content ||
      oldWidget.indicator != indicator ||
      oldWidget.onIndicator != onIndicator;
}

/// MD3 悬浮底栏本体（2026-10-06 用户参考 M3E 官方 floating toolbar 示例）：
///
/// - 左：vibrant 饱和容器色（tertiaryContainer，随主题）的大胶囊，装目的地；
///   选中项是更深一阶的 tertiary 指示器药丸 + onTertiary 图标；
/// - 右：一颗与胶囊同高的大号圆角方 FAB（primaryContainer，[_NavBarFab]）；
/// - 随滚动收起（与 Apple 胶囊共用 [FushiAppleScrollChrome] 的最小化状态机：
///   下滑累计 20 收起、上滑 12 展开，只认用户滚动、到顶 / 到底的回弹不触发）：
///   胶囊按 expressive spatial 弹簧缩成只装当前项图标 + 标签的小胶囊（指示器
///   色），FAB 原地保留；点小胶囊、向上滚或焦点进入底栏都弹簧展开。
///
/// 收起只改胶囊的**绘制宽度**与两层内容的透明度：底栏占的高度不变，页面的
/// 滚动视口与 MediaQuery padding 都不随之变化，不会引起内容跳动 / 回弹。
/// 隐藏的那一层同时移出命中测试与焦点遍历，手柄不会落到看不见的格子上。
/// 墨水屏 / 减弱动态效果下直接切换。
class _MaterialFloatingBar extends StatefulWidget {
  const _MaterialFloatingBar({
    required this.minimized,
    required this.onExpand,
    required this.showLabels,
    required this.currentItem,
    required this.expandFocusIds,
    required this.fab,
    required this.capsule,
    required this.height,
    this.fabLeading = false,
  });

  /// 胶囊高（[materialNavBarCapsuleHeight]）；FAB 与之同高。
  final double height;

  final bool minimized;
  final VoidCallback? onExpand;
  final bool showLabels;

  /// 胶囊里的当前项（收起后留下的小胶囊）。null = 当前目的地不在胶囊里
  /// （FAB 那一项），收起时整条胶囊让位、只留 FAB。
  final AdaptiveNavItem? currentItem;

  /// 从收起小胶囊展开后焦点挪去的目标，按顺序试（当前项格 / 「更多」）。
  final List<FushiFocusId> expandFocusIds;
  final AdaptiveNavFab? fab;

  /// 展开态的胶囊内容（目的地一排）。
  final Widget capsule;

  /// FAB 在胶囊起始侧（反转底栏方向）：整条底栏镜像，胶囊收起时缩向末端。
  final bool fabLeading;

  @override
  State<_MaterialFloatingBar> createState() => _MaterialFloatingBarState();
}

class _MaterialFloatingBarState extends State<_MaterialFloatingBar>
    with SingleTickerProviderStateMixin {
  /// 收起小胶囊里指示器药丸的高与左右内边距、胶囊内留白。
  static const double _kMiniPillHeight = 48;
  static const double _kMiniPillPadding = 16;
  static const double _kMiniInset = 8;

  late final FushiSpring _min = FushiSpring(
    vsync: this,
    initial: widget.minimized ? 1 : 0,
    spring: _kNavExpressiveSpatial,
  );

  @override
  void didUpdateWidget(covariant _MaterialFloatingBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.minimized != widget.minimized) {
      _min.animateTo(
        widget.minimized ? 1 : 0,
        animate: fushiMotionEnabled(context),
      );
    }
  }

  @override
  void dispose() {
    _min.dispose();
    super.dispose();
  }

  void _expand() => widget.onExpand?.call();

  /// 焦点进入底栏（任一目的地 / FAB）：收起态就展开。
  void _onBarFocusChange(bool hasFocus) {
    if (hasFocus && widget.minimized) _expand();
  }

  /// 焦点落在收起小胶囊上：展开，并在新一帧把焦点交给展开后的当前项格
  /// （小胶囊随即移出焦点遍历，不挪走焦点就丢了）。
  void _onMiniFocusChange(bool hasFocus) {
    if (!hasFocus || !widget.minimized) return;
    _expand();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final FushiFocusController? controller = FushiFocusRoot.maybeControllerOf(
        context,
      );
      if (controller == null) return;
      for (final FushiFocusId id in widget.expandFocusIds) {
        if (controller.requestById(id)) return;
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  double _miniWidth(BuildContext context, TextStyle labelStyle) {
    final AdaptiveNavItem? item = widget.currentItem;
    if (item == null) return 0;
    double content = 24;
    if (widget.showLabels) {
      final TextPainter painter = TextPainter(
        text: TextSpan(text: item.label, style: labelStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      content += 8 + painter.width;
      painter.dispose();
    }
    return content + 2 * _kMiniPillPadding + 2 * _kMiniInset;
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool eink = isEinkTheme(context);
    final Color capsuleColor = eink
        ? colors.surfaceContainer
        : colors.tertiaryContainer;
    final Color content = eink ? colors.onSurface : colors.onTertiaryContainer;
    final Color indicator = eink ? colors.onSurface : colors.tertiary;
    final Color onIndicator = eink ? colors.surface : colors.onTertiary;
    final TextStyle miniLabelStyle = (textTheme.labelLarge ?? const TextStyle())
        .copyWith(fontWeight: FontWeight.w600, color: onIndicator);
    final AdaptiveNavItem? current = widget.currentItem;
    final Widget mini = current == null
        ? const SizedBox.shrink()
        : Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: _onMiniFocusChange,
            child: _NavMiniCapsule(
              item: current,
              showLabel: widget.showLabels,
              color: indicator,
              foreground: onIndicator,
              labelStyle: miniLabelStyle,
              height: _kMiniPillHeight,
              horizontalPadding: _kMiniPillPadding,
              onPressed: _expand,
            ),
          );
    final AdaptiveNavFab? fab = widget.fab;
    // 反转底栏方向时整条镜像：FAB 在起始侧，胶囊与收起小胶囊都贴末端
    // （紧挨 FAB 的另一侧），收起时朝末端缩。
    final bool leading = widget.fabLeading;
    final AlignmentDirectional anchor = leading
        ? AlignmentDirectional.centerEnd
        : AlignmentDirectional.centerStart;
    final List<Widget> fabSlot = <Widget>[
      if (fab != null) ...<Widget>[
        if (!leading) const SizedBox(width: kAdaptiveNavFloatingMargin),
        _NavBarFab(fab: fab, height: widget.height),
        if (leading) const SizedBox(width: kAdaptiveNavFloatingMargin),
      ],
    ];
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: _onBarFocusChange,
      child: _FloatingBarStyle(
        showLabels: widget.showLabels,
        content: content,
        indicator: indicator,
        onIndicator: onIndicator,
        child: Row(
          children: <Widget>[
            if (leading) ...fabSlot,
            Expanded(
              // 胶囊自成一个遍历组：底栏组里只剩「胶囊」与「FAB」两员，按两者
              // 稳定的布局盒排序（胶囊在前，反转时 FAB 在前），与胶囊内容此刻
              // 的几何无关。相机模式条放不下时溢出格摆在胶囊外、与 FAB 同列，
              // 焦点停到哪格条带就滚到哪格；不隔开的话 FAB 与各格混在同一个
              // 阅读顺序里按「此刻」的横坐标排，名次随条带滚动翻转，Tab 在
              // 末几格与 FAB 之间打转、当前项之前的目的地永远到不了（Android
              // appSmoke 窄屏实锤）。
              child: FocusTraversalGroup(
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints box) {
                    final double full = box.maxWidth;
                    final double miniWidth = math.min(
                      full,
                      _miniWidth(context, miniLabelStyle),
                    );
                    return AnimatedBuilder(
                      animation: _min.animation,
                      builder: (BuildContext context, Widget? _) {
                        final double target = _min.target;
                        final double raw = _min.value;
                        final double t = (raw - target).abs() < 0.001
                            ? target
                            : raw;
                        final double shown = t.clamp(0.0, 1.0);
                        final double width = (full + (miniWidth - full) * t)
                            .clamp(miniWidth * 0.9, full);
                        final bool minimized = widget.minimized;
                        // 没有小胶囊可留（FAB 是当前项）：整条胶囊连同底色淡出让位。
                        final bool vanish = widget.currentItem == null;
                        return Align(
                          alignment: anchor,
                          heightFactor: 1,
                          child: _NavCapsuleVanish(
                            vanish: vanish,
                            minimized: minimized,
                            shown: shown,
                            child: SizedBox(
                              width: width,
                              child: _FloatingNavSurface(
                                color: capsuleColor,
                                borderRadius: BorderRadius.circular(
                                  kAdaptiveNavBarContentHeight / 2,
                                ),
                                child: Stack(
                                  fit: StackFit.passthrough,
                                  children: <Widget>[
                                    IgnorePointer(
                                      ignoring: minimized,
                                      child: ExcludeFocus(
                                        excluding: minimized,
                                        child: Opacity(
                                          opacity: 1 - shown,
                                          child: OverflowBox(
                                            alignment: anchor,
                                            minWidth: full,
                                            maxWidth: full,
                                            fit: OverflowBoxFit.deferToChild,
                                            child: widget.capsule,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        ignoring: !minimized,
                                        child: ExcludeFocus(
                                          excluding: !minimized,
                                          child: Opacity(
                                            opacity: shown,
                                            child: Align(
                                              alignment: anchor,
                                              child: Padding(
                                                padding: leading
                                                    ? const EdgeInsetsDirectional.only(
                                                        end: _kMiniInset,
                                                      )
                                                    : const EdgeInsetsDirectional.only(
                                                        start: _kMiniInset,
                                                      ),
                                                child: mini,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ),
            if (!leading) ...fabSlot,
          ],
        ),
      ),
    );
  }
}

/// BUG-3064：当前目的地不在胶囊里（FAB 那一项）时，收起没有小胶囊可留——
/// 整条胶囊（连同底色 / 投影）随收起进度淡出，收起后不吃指针、不进焦点遍历、
/// 不进语义树；[vanish] 为 false 时原样返回，树结构不变。
class _NavCapsuleVanish extends StatelessWidget {
  const _NavCapsuleVanish({
    required this.vanish,
    required this.minimized,
    required this.shown,
    required this.child,
  });

  final bool vanish;
  final bool minimized;

  /// 收起进度（0 = 展开，1 = 收起）。
  final double shown;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bool gone = vanish && minimized;
    return ExcludeSemantics(
      excluding: gone,
      child: IgnorePointer(
        ignoring: gone,
        child: ExcludeFocus(
          excluding: gone,
          child: Opacity(opacity: vanish ? 1 - shown : 1, child: child),
        ),
      ),
    );
  }
}

/// 收起态的小胶囊：当前目的地的图标（+ 标签），M3E 活动指示器色的全圆角
/// 药丸。点按 / A / 回车展开整条胶囊（不切 tab）。焦点 id `nav-mini-bar`
/// （与 Apple 胶囊最小化圆同名，两套设计系统不会同时挂载）。
class _NavMiniCapsule extends StatelessWidget {
  const _NavMiniCapsule({
    required this.item,
    required this.showLabel,
    required this.color,
    required this.foreground,
    required this.labelStyle,
    required this.height,
    required this.horizontalPadding,
    required this.onPressed,
  });

  final AdaptiveNavItem item;
  final bool showLabel;
  final Color color;
  final Color foreground;
  final TextStyle labelStyle;
  final double height;
  final double horizontalPadding;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final BorderRadius radius = BorderRadius.circular(height / 2);
    return FushiTooltip(
      message: item.label,
      child: Semantics(
        button: true,
        selected: true,
        label: item.semanticsName,
        excludeSemantics: true,
        onTap: onPressed,
        child: Material(
          color: color,
          shape: RoundedRectangleBorder(borderRadius: radius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            canRequestFocus: false,
            child: FushiFocusTarget(
              id: const FushiFocusId('nav-mini-bar'),
              child: SizedBox(
                height: height,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _maybeBadge(
                        item: item,
                        child: FushiIcon(
                          item.selectedIcon ?? item.icon,
                          size: 24,
                          color: foreground,
                        ),
                      ),
                      if (showLabel) ...<Widget>[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            item.label,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: labelStyle,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// MD3 悬浮底栏右侧的大号圆角方 FAB（M3E floating toolbar 旁的 FAB）：与胶囊
/// 同高 64、圆角 20、primaryContainer 饱和色、轻阴影；按下按 M3E 弹簧缩放
/// （[FushiPressScale]）。独立焦点目标 `nav-bar-fab`，A / 回车触发。墨水屏
/// 无阴影、描边。
class _NavBarFab extends StatelessWidget {
  const _NavBarFab({required this.fab, required this.height});

  /// 与胶囊同高（正方形）。
  final double height;

  static const FushiFocusId focusId = FushiFocusId('nav-bar-fab');
  static const double _kRadius = 20;

  final AdaptiveNavFab fab;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final Color color = eink
        ? colors.surfaceContainer
        : colors.primaryContainer;
    final Color foreground = eink
        ? colors.onSurface
        : colors.onPrimaryContainer;
    final IconData icon = fab.selected
        ? (fab.selectedIcon ?? fab.icon)
        : fab.icon;
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    final Widget glyph = FushiIcon(
      icon,
      key: ValueKey<(IconData, bool)>((icon, fab.selected)),
      size: 28,
      color: foreground,
    );
    return FushiTooltip(
      message: fab.label,
      child: Semantics(
        button: true,
        selected: fab.selected,
        label: <String>[
          fab.label,
          if (fab.badgeCount > 0) fab.badgeLabel ?? '${fab.badgeCount}',
        ].join('，'),
        excludeSemantics: true,
        onTap: fab.onPressed,
        child: FushiPressScale(
          scale: 0.92,
          child: Material(
            color: color,
            surfaceTintColor: Colors.transparent,
            shadowColor: colors.shadow,
            elevation: eink ? 0 : 3,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(_kRadius),
              side: eink ? BorderSide(color: colors.outline) : BorderSide.none,
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: fab.onPressed,
              canRequestFocus: false,
              child: FushiFocusTarget(
                id: focusId,
                child: SizedBox.square(
                  dimension: height,
                  child: Center(
                    child: AnimatedSwitcher(
                      duration: duration,
                      switchInCurve: FushiMotion.enter,
                      switchOutCurve: FushiMotion.exit,
                      child: fab.badgeCount > 0
                          ? NavCountBadge(
                              key: glyph.key,
                              count: fab.badgeCount,
                              child: glyph,
                            )
                          : fab.experimentalBadge
                          ? FushiBadgeControl(key: glyph.key, child: glyph)
                          : glyph,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// MD3 悬浮底栏的**滑动**活动指示器（2026-10-06 用户「底部栏切换做个滚动
/// 动画」）：胶囊里只有这一枚指示器药丸，切换目的地时按 M3E expressive
/// spatial 弹簧从旧项滑到新项（位置 + 宽度一起插值），而不是旧项淡出、新项原地
/// 展开。各目的地仍保留自己的药丸槽（几何不变，状态层照旧裁到它）；滑动进行中
/// 目的地自己的填充置透明、只画这一枚滑块，落定后滑块消失、交回选中项自己的
/// 药丸（两者同色同矩形，交接处看不出来）。
///
/// 目标位置在 paint 时直接取被选中目的地药丸槽的真实矩形（目的地在 build 时向
/// 本 scope 登记自己的槽 key），不靠估算的格宽 / 字高，任何文字缩放下都严丝合缝。
/// 墨水屏 / 减弱动态效果下直接跳到新位置。
class _SlidingIndicatorScope extends StatefulWidget {
  const _SlidingIndicatorScope({
    required this.selectedId,
    required this.color,
    required this.child,
    this.dragTargets,
    this.dragExcludedId,
    this.onDragSelect,
    this.hoverColor,
    this.liquid = false,
  });

  /// 液态墨滴（MD3 侧栏）：滑动时前沿先走、后沿后到，指示器沿行进方向拉长、
  /// 横向收细，落点随弹簧回弹（见 [_liquidRect]）。MD3 侧栏与 MD3 底栏都开；
  /// false = 整块平移（Apple 侧栏）。
  final bool liquid;

  /// 拖选的目标：目的地焦点 id → 序号。null = 不启用拖选。
  ///
  /// 交互（2026-10-10 用户「底部栏长按拖动、松手到达对应模块」；2026-10-14
  /// 改为 iOS 26 标签栏式「按下直接横拖」，长按后再拖仍可）：在胶囊任意处按下
  /// 横拖（或长按），选中指示器被拎起（放大 + 投影）；左右拖动时它跟着
  /// 手指走，经过的目的地亮一层悬停状态层；松手吸附到离手指最近的目的地
  /// （弹簧滑过去，复用切换时的滑动），并经 [onDragSelect] 切过去。拖回原位、
  /// 拖出胶囊或停在「更多」上松手 = 取消，指示器弹回原位。最近目的地按真实
  /// 槽矩形算，反转底栏 / RTL 自然成立。减弱动态效果下指示器不跟手、不拎起，
  /// 只在松手后直接切换。
  final Map<FushiFocusId, int>? dragTargets;

  /// 拖选时不参与的格（「更多」）：停在它上面松手按取消处理。
  final FushiFocusId? dragExcludedId;
  final ValueChanged<int>? onDragSelect;

  /// 拖选经过目的地时悬停状态层的颜色（按 M3 状态层不透明度叠）。
  final Color? hoverColor;

  /// 选中目的地的焦点 id（`nav-bar-<序号>`，当前页在「更多」里时是
  /// `nav-bar-more`）。
  final FushiFocusId? selectedId;
  final Color color;
  final Widget child;

  static _SlidingIndicatorRegistry? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SlidingIndicatorRegistry>();

  @override
  State<_SlidingIndicatorScope> createState() => _SlidingIndicatorScopeState();
}

class _SlidingIndicatorRegistry extends InheritedWidget {
  const _SlidingIndicatorRegistry({
    required this.state,
    required this.sliding,
    required this.dragSelect,
    required this.dragHoverId,
    required super.child,
  });

  final _SlidingIndicatorScopeState state;

  /// 滑块正在滑（或被拎起拖动）：目的地自己的药丸先不填色。
  final bool sliding;

  /// 启用了长按拖选：目的地的 tooltip 不再抢长按（见 [_NavFocusCell]）。
  final bool dragSelect;

  /// 跟手拖选进行中，指示器此刻「罩着」的目的地：它临时换成选中态的图标与
  /// 前景色（拎起的药丸经过哪一项，哪一项就亮），原选中项退回普通态。null =
  /// 没在拖，或减弱动态效果下指示器不跟手（那时改画悬停状态层）。只影响外观，
  /// 语义里的选中仍是真实的当前项。
  final FushiFocusId? dragHoverId;

  @override
  bool updateShouldNotify(_SlidingIndicatorRegistry oldWidget) =>
      !identical(oldWidget.state, state) ||
      oldWidget.sliding != sliding ||
      oldWidget.dragSelect != dragSelect ||
      oldWidget.dragHoverId != dragHoverId;
}

class _SlidingIndicatorScopeState extends State<_SlidingIndicatorScope>
    with TickerProviderStateMixin, StateResourceScope<_SlidingIndicatorScope> {
  final Map<FushiFocusId, GlobalKey> _slots = <FushiFocusId, GlobalKey>{};

  late final FushiSpring _progress = FushiSpring(
    vsync: this,
    initial: 1,
    spring: _kNavExpressiveSpatial,
  );

  /// 本次滑动的起点（上一帧画出来的矩形）；null = 没有在滑。
  Rect? _from;

  /// 最近一次画出来的矩形，切换时作为新一段滑动的起点。
  Rect? _painted;

  bool _sliding = false;

  /// 长按拖选：指示器被拎起的程度（0 = 静止，1 = 拎起：放大 + 投影）。
  late final FushiSpring _lift = FushiSpring(
    vsync: this,
    spring: _kNavExpressiveSpatial,
  );

  /// 拖选进行中：手指在本 scope 里的位置（null = 没在拖）。
  Offset? _dragPoint;

  /// 拖选进行中离手指最近的目的地（悬停状态层画在它上面）。
  FushiFocusId? _hoverId;

  /// 拖选时指示器是否跟手（减弱动态效果下不跟手、不拎起）。
  bool _dragFollows = false;

  /// 只为跟手重绘（拖动的每一帧不重建整排目的地）。
  final ValueNotifier<int> _dragTick = ValueNotifier<int>(0);

  bool get _dragging => _dragPoint != null;

  @override
  void initState() {
    super.initState();
    _progress.animation.addStatusListener(_onStatus);
    onTeardown(() => _progress.animation.removeStatusListener(_onStatus));
    listenTo(_progress.animation, _onProgress);
    // 挂载时的当前项也要在可视区里（BUG-4971：矮窗口冷启动 / 侧栏重建时停在
    // 「设置」这类末尾项，旧实现只在选中变化时滚入，缺口与指示器都在视口外）。
    _revealSelected();
  }

  /// 离 [point] 最近的拖选目标（按槽矩形中心的横向距离）。
  FushiFocusId? _nearestTarget(Offset point) {
    final Map<FushiFocusId, int>? targets = widget.dragTargets;
    if (targets == null) return null;
    FushiFocusId? best;
    double bestDistance = double.infinity;
    for (final FushiFocusId id in targets.keys) {
      final Rect? rect = _rectOf(id);
      if (rect == null) continue;
      final double distance = (rect.center.dx - point.dx).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        best = id;
      }
    }
    return best;
  }

  /// 拖选开始。两个入口共用：按下后直接横向拖过触摸判定距离（[kTouchSlop]，
  /// iOS 26 标签栏式，[lift] = false）；或长按后再拖（[lift] = true，保留
  /// 「按住不动、想好了再拖」的路径，并给一下拎起触感）。
  void _beginDrag(Offset localPosition, {required bool lift}) {
    if (widget.dragTargets == null || _dragging) return;
    _dragFollows = fushiMotionEnabled(context);
    if (lift) fushiLiftHaptic(context);
    _lift.animateTo(1, animate: _dragFollows);
    setState(() {
      _dragPoint = localPosition;
      _hoverId = _nearestTarget(localPosition);
    });
  }

  void _moveDrag(Offset localPosition) {
    if (!_dragging) return;
    _dragPoint = localPosition;
    final FushiFocusId? hover = _nearestTarget(localPosition);
    if (hover != _hoverId) {
      fushiSelectionHaptic(context);
      setState(() => _hoverId = hover);
    }
    _dragTick.value++;
  }

  /// 松手：落在胶囊里、不在「更多」上、且最近的目的地不是当前项 → 切过去；
  /// 否则取消、指示器弹回原位。落点取最后一次移动的位置（两种识别器的结束
  /// 回调都不再带新位置）。
  void _endDrag() {
    final Offset? point = _dragPoint;
    if (point == null) return;
    final RenderObject? box = context.findRenderObject();
    final bool inside =
        box is RenderBox &&
        box.hasSize &&
        (Offset.zero & box.size).inflate(_kNavDragSelectSlop).contains(point);
    final Rect? excluded = _rectOfCell(widget.dragExcludedId);
    final bool onExcluded =
        excluded != null &&
        point.dx >= excluded.left &&
        point.dx <= excluded.right;
    final FushiFocusId? target = inside && !onExcluded
        ? _nearestTarget(point)
        : null;
    final int? index = target == null ? null : widget.dragTargets?[target];
    if (index == null || target == widget.selectedId) {
      _cancelDrag();
      return;
    }
    _finishDrag();
    // 选中变化经 didUpdateWidget 从 [_painted]（拖着的那一枚）弹簧滑到新目的地。
    widget.onDragSelect?.call(index);
  }

  void _cancelDrag() {
    if (!_dragging) return;
    final Rect? from = _painted;
    final bool animate = _dragFollows && from != null;
    _finishDrag();
    if (animate) {
      _progress.animateTo(0, animate: false);
      _progress.animateTo(1, animate: true);
      _from = from;
      _sliding = true;
    }
  }

  void _finishDrag() {
    _lift.animateTo(0, animate: _dragFollows);
    setState(() {
      _dragPoint = null;
      _hoverId = null;
    });
  }

  /// [id] 那一整格（Row 的直接子，不只是药丸槽）相对本 scope 的矩形，用来判断
  /// 「停在更多上」。
  Rect? _rectOfCell(FushiFocusId? id) {
    if (id == null) return null;
    final RenderObject? scope = context.findRenderObject();
    if (scope is! RenderBox || !scope.hasSize) return null;
    RenderObject? node = _slots[id]?.currentContext?.findRenderObject();
    while (node != null && node.parent is! RenderFlex) {
      node = node.parent;
    }
    if (node is! RenderBox || !node.attached || !node.hasSize) {
      return _rectOf(id);
    }
    return node.localToGlobal(Offset.zero, ancestor: scope) & node.size;
  }

  /// 滑动落定：交回选中项自己的药丸。状态回调可能在 build 中途（重置进度时）
  /// 触发，推到帧后再复核、再 setState。
  void _onStatus(AnimationStatus status) {
    if (status.isAnimating || !_sliding) return;
    _land();
  }

  /// 墨滴**首次到达**终点（进度 ≥ 1）就交接，不等弹簧 `isDone`：默认容差
  /// （位置与速度都 < 1e-3）要到约 0.53 s 才成立，而墨滴约 0.2 s 就已到位，
  /// 中间整段静止空等，多边形迟迟不出（用户 2026-10-26「点完到达后还要等一下
  /// 才显示出多边形」）。剩下的过冲由 [NavMorphShape] 自己的弹簧吸收。
  void _onProgress() {
    if (_sliding && _progress.value >= 1) _land();
  }

  void _land() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_sliding) return;
      if (_progress.value < 1 && _progress.animation.isAnimating) return;
      setState(() {
        _sliding = false;
        _from = null;
      });
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 目的地在 build 时登记自己的药丸槽。
  void register(FushiFocusId id, GlobalKey slot) => _slots[id] = slot;

  void unregister(FushiFocusId id, GlobalKey slot) {
    if (identical(_slots[id], slot)) _slots.remove(id);
  }

  @override
  void didUpdateWidget(covariant _SlidingIndicatorScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedId != widget.selectedId) {
      final Rect? from = _painted ?? _rectOf(oldWidget.selectedId);
      final bool animate =
          fushiMotionEnabled(context) &&
          from != null &&
          oldWidget.selectedId != null;
      _progress.animateTo(0, animate: false);
      _progress.animateTo(1, animate: animate);
      // build 内直接改字段：紧接着的 build 就用新值（不能 setState）。
      _from = animate ? from : null;
      _sliding = animate;
      _revealSelected();
    }
  }

  /// 选中项在可滚动的侧栏里超出可视区时滚进来（底栏没有 Scrollable，空操作）。
  void _revealSelected() {
    schedulePostFrame((_) async {
      if (!mounted) return;
      final BuildContext? slot = _slots[widget.selectedId]?.currentContext;
      if (slot == null || !slot.mounted) return;
      final Duration duration = fushiMotionDuration(slot, FushiMotion.medium);
      await FushiFocusScroll.ensureVisible(
        slot,
        alignment: 0,
        duration: duration,
        curve: FushiMotion.standard,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
      if (!slot.mounted) return;
      await FushiFocusScroll.ensureVisible(
        slot,
        alignment: 0,
        duration: duration,
        curve: FushiMotion.standard,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _notchHost?.detach(this);
    // 先摘监听再释放 _progress。
    releaseResources();
    _progress.dispose();
    _lift.dispose();
    _dragTick.dispose();
    super.dispose();
  }

  /// [id] 那一格药丸槽的渲染对象。在 paint 期读：槽可能正好在本帧被 GlobalKey
  /// 重挂（元素处于 inactive），[BuildContext.findRenderObject] 对 inactive 元素
  /// 会抛断言；[Element.renderObject] 不断言，失活元素的渲染对象已 detach，由
  /// 调用方的 `attached` 判据挡掉，下一帧按新位置再画。
  RenderObject? _slotRenderObject(FushiFocusId id) {
    final BuildContext? slot = _slots[id]?.currentContext;
    return slot is Element ? slot.renderObject : null;
  }

  /// [id] 那一格药丸槽相对本 scope 的矩形（取上一帧的布局）。
  Rect? _rectOf(FushiFocusId? id) {
    final RenderObject? scope = context.findRenderObject();
    if (id == null || scope is! RenderBox || !scope.hasSize) return null;
    final RenderObject? slot = _slotRenderObject(id);
    if (slot is! RenderBox || !slot.attached || !slot.hasSize) return null;
    return slot.localToGlobal(Offset.zero, ancestor: scope) & slot.size;
  }

  /// 指示器此刻该画在哪（相对 [scope]）：静止 = 选中槽，滑动中 = 当帧的插值
  /// 矩形。与 [_SlidingIndicatorPainter] 同一算法，但不改任何状态；镂空脊的
  /// 缺口（[_RailNotchSurfaceState]）按它定位。
  Rect? _currentRect(RenderBox scope) {
    final Rect? target = _targetIn(scope);
    if (target == null) return null;
    final Rect? from = _from;
    if (from == null || !_sliding) return target;
    final double t = _progress.value;
    return widget.liquid
        ? _SlidingIndicatorPainter._liquidRect(from, target, t)
        : Rect.lerp(from, target, t)!;
  }

  _RailNotchSurfaceState? _notchHost;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final _RailNotchSurfaceState? host = _RailNotchHost.maybeOf(context);
    if (!identical(host, _notchHost)) {
      _notchHost?.detach(this);
      _notchHost = host;
    }
    host?.attach(this);
  }

  /// 选中目的地药丸槽相对 [scope] 的矩形；还没布局 / 没登记时 null。
  Rect? _targetIn(RenderBox scope) {
    final FushiFocusId? id = widget.selectedId;
    if (id == null) return null;
    final RenderObject? slot = _slotRenderObject(id);
    if (slot is! RenderBox || !slot.attached || !slot.hasSize) return null;
    return slot.localToGlobal(Offset.zero, ancestor: scope) & slot.size;
  }

  @override
  Widget build(BuildContext context) {
    final bool dragSelect = widget.dragTargets != null;
    Widget child = CustomPaint(
      painter: _SlidingIndicatorPainter(this),
      child: widget.child,
    );
    if (dragSelect) {
      // 短按仍由各目的地自己的 InkWell 拿走（横拖识别器过线前、长按识别器
      // 超时前都不接受）。只认触摸 / 触笔：鼠标在桌面窄窗里拖动没有这个语义。
      child = GestureDetector(
        behavior: HitTestBehavior.translucent,
        // 拖选是纯指针手势，不进语义树：长按识别器默认挂的 longPress 语义动作
        // 会以 Offset.zero 回放 start/end，读屏用户「双击按住」就被静默切到
        // 胶囊最左那一项；横向拖动识别器同理会挂 scrollLeft / scrollRight。
        // 读屏切模块走各目的地自己的点击语义。
        excludeFromSemantics: true,
        supportedDevices: const <PointerDeviceKind>{
          PointerDeviceKind.touch,
          PointerDeviceKind.stylus,
          PointerDeviceKind.invertedStylus,
        },
        // 按下即可横拖（2026-10-14 用户「像 iOS 26 标签栏一样按住直接拖过去」）：
        // 横向位移超过触摸判定距离才接受，没过线抬手 = 点按，仍归目的地自己的
        // InkWell；纵向手势横向分量不过线不会被吃。
        onHorizontalDragStart: (DragStartDetails d) =>
            _beginDrag(d.localPosition, lift: false),
        onHorizontalDragUpdate: (DragUpdateDetails d) =>
            _moveDrag(d.localPosition),
        onHorizontalDragEnd: (DragEndDetails _) => _endDrag(),
        onHorizontalDragCancel: _cancelDrag,
        // 按住不动超过系统长按时长后再拖，同样拎起指示器（长按只服务拖选）。
        onLongPressStart: (LongPressStartDetails d) =>
            _beginDrag(d.localPosition, lift: true),
        onLongPressMoveUpdate: (LongPressMoveUpdateDetails d) =>
            _moveDrag(d.localPosition),
        onLongPressEnd: (LongPressEndDetails _) => _endDrag(),
        onLongPressCancel: _cancelDrag,
        child: child,
      );
    }
    return _SlidingIndicatorRegistry(
      state: this,
      sliding: _sliding || (_dragging && _dragFollows),
      dragSelect: dragSelect,
      dragHoverId: _dragging && _dragFollows ? _hoverId : null,
      child: child,
    );
  }
}

/// 长按拖选松手时，手指离开胶囊多远仍算「在胶囊里」（逻辑像素）。超出 = 取消。
const double _kNavDragSelectSlop = 24;

/// 拎起时指示器放大的比例（1 + 此值）。
const double _kNavDragLiftScale = 0.12;

class _SlidingIndicatorPainter extends CustomPainter {
  _SlidingIndicatorPainter(this.state)
    : super(
        repaint: Listenable.merge(<Listenable>[
          state._progress.animation,
          state._lift.animation,
          state._dragTick,
        ]),
      );

  final _SlidingIndicatorScopeState state;

  @override
  void paint(Canvas canvas, Size size) {
    final RenderObject? scope = state.context.findRenderObject();
    if (scope is! RenderBox || !scope.hasSize) return;
    final Offset? drag = state._dragPoint;
    if (drag != null) {
      _paintDrag(canvas, scope, drag);
      return;
    }
    final Rect? target = state._targetIn(scope);
    if (target == null) {
      state._painted = null;
      return;
    }
    final double t = state._progress.value;
    final Rect? from = state._from;
    final Rect rect = from == null || !state._sliding
        ? target
        : (state.widget.liquid
              ? _liquidRect(from, target, t)
              : Rect.lerp(from, target, t)!);
    state._painted = rect;
    // 静止时选中项自己的药丸在画（同色同矩形），滑块不重复画。
    if (!state._sliding) return;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        rect,
        Radius.circular(math.min(rect.width, rect.height) / 2),
      ),
      Paint()..color = state.widget.color,
    );
  }

  /// 液态墨滴在进度 [t] 时的矩形：沿位移较大的轴，前沿按 `1-(1-t)²`、后沿按
  /// `t²` 走，两沿在 t = 1 汇合（之后的弹簧过冲两沿同步，落点回弹）；拉得越长
  /// 横向越细，位移越远收得越多（最多收到 65%）。
  static Rect _liquidRect(Rect a, Rect b, double t) {
    if (t >= 1 || t <= 0) return Rect.lerp(a, b, t)!;
    final double lead = 1 - (1 - t) * (1 - t);
    final double trail = t * t;
    final bool vertical =
        (b.center.dy - a.center.dy).abs() >= (b.center.dx - a.center.dx).abs();
    final double distance = vertical
        ? (b.center.dy - a.center.dy).abs()
        : (b.center.dx - a.center.dx).abs();
    final double thin =
        1 - 0.35 * (lead - trail) * 2 * (distance / 240).clamp(0.0, 1.0);
    double edge(double from, double to, double p) => from + (to - from) * p;
    if (vertical) {
      final bool down = b.center.dy >= a.center.dy;
      final double top = edge(a.top, b.top, down ? trail : lead);
      final double bottom = edge(a.bottom, b.bottom, down ? lead : trail);
      final double cx = edge(a.center.dx, b.center.dx, t);
      final double w = edge(a.width, b.width, t) * thin;
      return Rect.fromLTRB(cx - w / 2, top, cx + w / 2, bottom);
    }
    final bool right = b.center.dx >= a.center.dx;
    final double left = edge(a.left, b.left, right ? trail : lead);
    final double rightEdge = edge(a.right, b.right, right ? lead : trail);
    final double cy = edge(a.center.dy, b.center.dy, t);
    final double h = edge(a.height, b.height, t) * thin;
    return Rect.fromLTRB(left, cy - h / 2, rightEdge, cy + h / 2);
  }

  /// 长按拖选中：悬停目的地的状态层 + 跟手的拎起指示器。
  void _paintDrag(Canvas canvas, RenderBox scope, Offset drag) {
    final Rect? hover = state._rectOf(state._hoverId);
    if (!state._dragFollows) {
      // 减弱动态效果：指示器不跟手（原地照常由选中项自己画），经过的目的地
      // 改画一层 M3 悬停状态层（不透明度 8%）。跟手时的悬停反馈是被罩着的
      // 那一项换成选中态图标（见 [_SlidingIndicatorRegistry.dragHoverId]）。
      final Color? hoverColor = state.widget.hoverColor;
      if (hover != null && hoverColor != null) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(hover, Radius.circular(hover.height / 2)),
          Paint()..color = hoverColor.withValues(alpha: 0.08),
        );
      }
      return;
    }
    final Rect? base = state._targetIn(scope) ?? hover ?? state._painted;
    if (base == null) return;
    final double halfWidth = base.width / 2;
    final double cx = drag.dx.clamp(halfWidth, scope.size.width - halfWidth);
    final Rect rect = Rect.fromCenter(
      center: Offset(cx, base.center.dy),
      width: base.width,
      height: base.height,
    );
    state._painted = rect;
    final double lift = state._lift.value.clamp(0.0, 1.0);
    final Rect lifted = Rect.fromCenter(
      center: rect.center,
      width: rect.width * (1 + _kNavDragLiftScale * lift),
      height: rect.height * (1 + _kNavDragLiftScale * lift),
    );
    final RRect pill = RRect.fromRectAndRadius(
      lifted,
      Radius.circular(lifted.height / 2),
    );
    if (lift > 0) {
      canvas.drawShadow(
        Path()..addRRect(pill),
        const Color(0xFF000000),
        6 * lift,
        false,
      );
    }
    canvas.drawRRect(pill, Paint()..color = state.widget.color);
  }

  @override
  bool shouldRepaint(_SlidingIndicatorPainter oldDelegate) => true;
}

/// 「更多」菜单的圆角（M3E 大容器）。
const double _kNavMenuRadius = 28;

/// 「更多」菜单里的一行：图标 + 标签；当前页整行是与底栏同款的 tertiary
/// 指示器胶囊（onTertiary 前景），其余是胶囊上的 onTertiaryContainer 色。
class _NavMenuRow extends StatelessWidget {
  const _NavMenuRow({
    required this.item,
    required this.selected,
    required this.content,
    required this.indicator,
    required this.onIndicator,
    required this.labelStyle,
  });

  final AdaptiveNavItem item;
  final bool selected;
  final Color content;
  final Color indicator;
  final Color onIndicator;
  final TextStyle labelStyle;

  @override
  Widget build(BuildContext context) {
    final Color foreground = selected ? onIndicator : content;
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: selected ? indicator : indicator.withValues(alpha: 0),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(
        children: <Widget>[
          _maybeBadge(
            item: item,
            child: FushiIcon(
              selected ? (item.selectedIcon ?? item.icon) : item.icon,
              size: 24,
              color: foreground,
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: labelStyle.copyWith(
                color: foreground,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// MD3 悬浮导航的表面（底部胶囊 / 侧边面板）：surfaceContainer 实底 + 轻阴影
/// （elevation 3），全圆角裁剪；系统毛玻璃材质开着时换成同色阶的
/// [FushiGlassSurface]；eink 不画阴影（灰阶下糊成脏边），改一圈前景色描边。
/// 目的地的水波画在这块 Material 上。
///
/// [paint] 为 false（Apple 设计系统，玻璃另画）时只是透明直通，结构不变——
/// 设计系统切换不重挂目的地。
/// 侧栏目的地列表的滚动容器：镂空脊下把滚动控制器交给 [_RailNotchSurfaceState]
/// （缺口要跟着滚动走），其它样式就是普通的 [SingleChildScrollView]。
class _RailScrollView extends StatelessWidget {
  const _RailScrollView({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: _RailNotchHost.maybeOf(context)?.scroll,
    child: child,
  );
}

class _FloatingNavSurface extends StatelessWidget {
  const _FloatingNavSurface({
    required this.borderRadius,
    required this.child,
    this.paint = true,
    this.color,
    this.shape,
    this.elevated = true,
  });

  /// 面板外形；null = 按 [borderRadius] 的普通圆角矩形（色脊传平滑圆角）。
  final OutlinedBorder? shape;

  /// 是否画投影。半透明底（侧栏三种样式共用的 60% surfaceContainer 色差）下投影
  /// 会从底里透出来、看着发脏，那些调用点传 false。
  final bool elevated;

  final BorderRadius borderRadius;
  final bool paint;
  final Widget child;

  /// 表面色；null = surfaceContainer（侧轨面板）。底栏胶囊传 vibrant 容器色。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final bool frosted =
        paint && glassMaterialOf(context) != FushiGlassMaterial.off;
    final Color base = color ?? colors.surfaceContainer;
    return Material(
      color: paint && !frosted ? base : Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shadowColor: colors.shadow,
      elevation: paint && elevated && !eink ? 3 : 0,
      shape: paint && !eink && shape != null
          ? shape!
          : RoundedRectangleBorder(
              borderRadius: paint ? borderRadius : BorderRadius.zero,
              side: paint && eink
                  ? BorderSide(color: colors.outline)
                  : BorderSide.none,
            ),
      clipBehavior: paint ? Clip.antiAlias : Clip.none,
      child: Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          Positioned.fill(
            child: IgnorePointer(
              child: frosted
                  ? FushiGlassSurface(
                      baseColor: base,
                      borderRadius: borderRadius,
                      showBorder: false,
                      grouped: true,
                      child: const SizedBox.expand(),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

/// MD3 悬浮底栏「更多」格：目的地多到格宽放不下标签时，超出的（按用户的模块
/// 顺序排在后面的那些）收进这里，点开是列出它们的菜单。当前页在其中时这一格
/// 显示为选中（药丸实底），菜单里当前项加粗带勾。独立焦点目标
/// `nav-bar-more`，A / 回车打开菜单。
class _NavMoreCell extends StatefulWidget {
  const _NavMoreCell({
    required this.items,
    required this.overflow,
    required this.currentIndex,
    required this.onTap,
    required this.cellWidth,
  });

  final List<AdaptiveNavItem> items;

  /// 收进菜单的目的地序号（与 [items] 同一视觉序）。
  final List<int> overflow;
  final int currentIndex;
  final ValueChanged<int> onTap;
  final double? cellWidth;

  static const FushiFocusId focusId = FushiFocusId('nav-bar-more');

  @override
  State<_NavMoreCell> createState() => _NavMoreCellState();
}

class _NavMoreCellState extends State<_NavMoreCell> {
  Future<void> _open() async {
    // 菜单与底栏胶囊同一套配色（2026-10-06 用户「颜色要和底部栏一致」）：
    // tertiaryContainer 底 + onTertiaryContainer 字 / 图标，当前项是同款 tertiary
    // 指示器胶囊（不打勾）；大圆角，从「更多」处展开。墨水屏
    // 换成 surface 底 + 反色指示器。
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final Color menuColor = eink
        ? colors.surfaceContainer
        : colors.tertiaryContainer;
    final Color content = eink ? colors.onSurface : colors.onTertiaryContainer;
    final Color indicator = eink ? colors.onSurface : colors.tertiary;
    final Color onIndicator = eink ? colors.surface : colors.onTertiary;
    final TextStyle labelStyle =
        (Theme.of(context).textTheme.labelLarge ?? const TextStyle());
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    final int? picked = await showFushiMenu<int>(
      context: context,
      positionBuilder: fushiMenuAnchorPosition(context),
      color: menuColor,
      surfaceTintColor: Colors.transparent,
      shadowColor: colors.shadow,
      elevation: eink ? 0 : 3,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(_kNavMenuRadius),
        side: eink ? BorderSide(color: colors.outline) : BorderSide.none,
      ),
      menuPadding: const EdgeInsets.symmetric(vertical: 8),
      popUpAnimationStyle: AnimationStyle(
        // BUG-3005：原生菜单把这条曲线用于整条 route.animation，随后会再
        // 经 Interval 驱动尺寸与透明度；spatial 回弹超过 1 会让 Interval
        // 断言。这里必须用保持 0..1 的 effects 弹簧。
        curve: FushiMotion.enter,
        duration: duration,
        reverseCurve: FushiMotion.exit,
        reverseDuration: fushiMotionDuration(context, FushiMotion.short),
      ),
      items: <PopupMenuEntry<int>>[
        for (final int i in widget.overflow)
          PopupMenuItem<int>(
            value: i,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: _NavMenuRow(
              item: widget.items[i],
              selected: i == widget.currentIndex,
              content: content,
              indicator: indicator,
              onIndicator: onIndicator,
              labelStyle: labelStyle,
            ),
          ),
      ],
    );
    if (picked == null || !mounted) return;
    if (picked != widget.currentIndex) fushiSelectionHaptic(context);
    widget.onTap(picked);
  }

  @override
  Widget build(BuildContext context) {
    final bool selected = widget.overflow.contains(widget.currentIndex);
    return _NavFocusCell(
      id: _NavMoreCell.focusId,
      item: _navMoreItem(widget.items, widget.overflow),
      selected: selected,
      horizontal: true,
      cellWidth: widget.cellWidth,
      onSelect: () => unawaited(_open()),
    );
  }
}

/// rail 与其右侧内容区的宽度同步：包住 `Row(rail, Expanded(内容))`，内容里
/// **看不见的**保活子树用 [NavRailSyncedContent] 包一层。
///
/// rail 展开 / 收起时宽度逐帧变化，`Expanded` 内容的宽度约束随之逐帧变化，整棵
/// 内容树（含 Offstage 保活的各 tab 页——Offstage 仍参与布局）每帧重排，侧栏
/// 动画随之掉帧。被 Offstage 藏起的保活 tab 在过渡期间改按**两态里较宽的内容
/// 宽**排版：约束不变即跳过子树布局，一次切换至多重排一次（收起在开始时、展开
/// 在结束时）；它不绘制，宽度错一点也看不见。
///
/// 可见内容**不能**这样钉宽：钉在较宽一端时右侧贴边的内容（顶栏动作、卡片右侧
/// 数值）整段过渡被裁掉、结束时再一次性重排弹回——展开 / 收起侧栏时右边闪烁
/// （BUG-3447）。可见 tab 照常随 rail 逐帧重排，与拖动窗口边缘同一代价。
class NavRailContentSync extends StatefulWidget {
  const NavRailContentSync({super.key, required this.child});

  final Widget child;

  static _NavRailContentLag? _of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_NavRailContentSyncScope>()?.lag;

  @override
  State<NavRailContentSync> createState() => _NavRailContentSyncState();
}

class _NavRailContentSyncState extends State<NavRailContentSync> {
  final _NavRailContentLag _lag = _NavRailContentLag();

  @override
  Widget build(BuildContext context) =>
      _NavRailContentSyncScope(lag: _lag, child: widget.child);
}

/// rail 当前宽比本次过渡较窄一端多出的宽度（静止时 0）。可变对象而非 Listenable：
/// rail 在 build 阶段写，内容区在同一帧随后的 layout 阶段读。
class _NavRailContentLag {
  double _railExcess = 0;
}

class _NavRailContentSyncScope extends InheritedWidget {
  const _NavRailContentSyncScope({required this.lag, required super.child});

  final _NavRailContentLag lag;

  @override
  bool updateShouldNotify(_NavRailContentSyncScope oldWidget) =>
      lag != oldWidget.lag;
}

/// [NavRailContentSync] 的内容侧：静止或 [hidden] 为 false 时与直接放 [child]
/// 几何一致；[hidden] 为 true 时 rail 过渡中把 [child] 钉在恒定宽度上。树结构
/// 恒定（不随动画或 [hidden] 增删层级），子树状态不重挂。
class NavRailSyncedContent extends StatelessWidget {
  const NavRailSyncedContent({
    super.key,
    required this.hidden,
    required this.child,
  });

  /// [child] 当前是否不可见（Offstage 藏起的保活 tab）。只有不可见的子树才钉宽，
  /// 见 [NavRailContentSync]。
  final bool hidden;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double excess = hidden && constraints.hasBoundedWidth
            ? NavRailContentSync._of(context)?._railExcess ?? 0
            : 0;
        final double width = math.max(0.0, constraints.maxWidth + excess);
        return ClipRect(
          clipBehavior: excess == 0 ? Clip.none : Clip.hardEdge,
          child: OverflowBox(
            alignment: AlignmentDirectional.centerStart,
            minWidth: excess == 0 ? constraints.minWidth : width,
            maxWidth: excess == 0 ? constraints.maxWidth : width,
            child: child,
          ),
        );
      },
    );
  }
}

/// rail 宽度在展开 / 收起两态之间按 M3E default spatial 弹簧过渡。
///
/// 两层几何分开：**面板**（悬浮面板 / 色脊色块 / 镂空脊色块，连同 SafeArea 与
/// 悬浮留白）按**当前宽**逐帧排版，右缘始终贴着内容区起始边一起动；面板里的
/// **内容**（菜单钮、品牌位、目的地）经 [_RailTargetWidth] 按**目标宽**排版、
/// 由面板裁出当前宽——展开时整行逐渐露出、收起时右侧空白收拢，过渡中不会把
/// 展开态的行硬压进收起宽度里溢出。
///
/// 旧实现把整块面板也放进「按目标宽排版」的 OverflowBox：收起时色块立刻缩到
/// 收起宽，而占位宽（内容区起始边）还停在弹簧当前值上，二者之间露出一条页面
/// 底色的竖带，镂空脊的舞台圆角也贴在竖带外侧（BUG-4853）。静止时两层同宽、
/// 不裁剪，几何与不包时一致。树结构不随动画增删层级，目的地的焦点目标不会
/// 重挂。墨水屏 / 减弱动态效果下瞬间到位。
class _AnimatedRailWidth extends StatefulWidget {
  const _AnimatedRailWidth({required this.width, required this.child});

  final double width;
  final Widget child;

  @override
  State<_AnimatedRailWidth> createState() => _AnimatedRailWidthState();
}

/// [_AnimatedRailWidth] 当帧的「目标宽 − 当前宽」：rail 在 build 阶段写，面板
/// 里的 [_RailTargetWidth] 在同一帧随后的 layout 阶段读（与 [_NavRailContentLag]
/// 同一读写时序）。可变对象而非 Listenable：值变化总伴随外层宽度变化，内层约束
/// 跟着变，布局必然重跑。
class _RailWidthLag {
  double targetExcess = 0;
}

class _RailWidthLagScope extends InheritedWidget {
  const _RailWidthLagScope({required this.lag, required super.child});

  final _RailWidthLag lag;

  static _RailWidthLag? _of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_RailWidthLagScope>()?.lag;

  @override
  bool updateShouldNotify(_RailWidthLagScope oldWidget) => lag != oldWidget.lag;
}

class _AnimatedRailWidthState extends State<_AnimatedRailWidth>
    with SingleTickerProviderStateMixin {
  late final FushiSpring _width = FushiSpring(
    vsync: this,
    initial: widget.width,
    spring: fushiExpressiveDefaultSpatial,
  );

  final _RailWidthLag _lag = _RailWidthLag();

  /// 本次过渡两端里较窄的一端（静止时 = 当前宽）；[NavRailContentSync] 据此让
  /// 藏起的保活子树在整个过渡里保持同一宽度（可见内容照常逐帧跟随，BUG-3447）。
  late double _narrowEnd = widget.width;

  @override
  void didUpdateWidget(covariant _AnimatedRailWidth oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.width != widget.width) {
      _narrowEnd = math.min(_width.value, widget.width);
      _width.animateTo(widget.width, animate: fushiMotionEnabled(context));
    }
  }

  @override
  void dispose() {
    _width.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _RailWidthLagScope(
      lag: _lag,
      child: AnimatedBuilder(
        animation: _width.animation,
        child: widget.child,
        builder: (BuildContext context, Widget? child) {
          final double target = widget.width;
          final double raw = _width.value;
          final bool settled = (raw - target).abs() < 0.5;
          final double shown = settled ? target : math.max(0.0, raw);
          // build 阶段写、面板内容与右侧内容区在随后的 layout 阶段读：同一帧内
          // rail 宽与内容可用宽同步变化，二者之和恒定。
          NavRailContentSync._of(context)?._railExcess = settled
              ? 0
              : shown - _narrowEnd;
          _lag.targetExcess = target - shown;
          return SizedBox(width: shown, child: child);
        },
      ),
    );
  }
}

/// [_AnimatedRailWidth] 的内容侧：包在 rail 面板**里面**，把面板内容按目标宽
/// 排版、裁到面板当前宽。静止时（差值 0）与直接放 [child] 几何一致、不裁剪。
class _RailTargetWidth extends StatelessWidget {
  const _RailTargetWidth({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double excess = constraints.hasBoundedWidth
            ? _RailWidthLagScope._of(context)?.targetExcess ?? 0
            : 0;
        final double width = math.max(0.0, constraints.maxWidth + excess);
        return ClipRect(
          clipBehavior: excess == 0 ? Clip.none : Clip.hardEdge,
          child: OverflowBox(
            alignment: AlignmentDirectional.centerStart,
            minWidth: excess == 0 ? constraints.minWidth : width,
            maxWidth: excess == 0 ? constraints.maxWidth : width,
            child: child,
          ),
        );
      },
    );
  }
}

/// MD3 rail 顶部的菜单钮（M3E navigation rail 的 menu button）：切换展开 /
/// 收起。图标 menu ↔ menu_open 旋转交叉淡化；悬停 / 按压 / 焦点状态层是与
/// 导航药丸同圆角的 56×40 胶囊。独立焦点目标（`nav-rail-menu`），
/// `autoHome: false`：被动 auto-home 仍落到第一个目的地，只有显式方向导航
/// 才停在这里；A / 回车经 [InkWell] 的 ActivateIntent 映射触发。
class _NavRailMenuButton extends StatelessWidget {
  const _NavRailMenuButton({
    required this.extended,
    required this.onPressed,
    this.color,
  });

  /// 图标色；null = onSurfaceVariant（重设计侧栏传色块上的前景色）。
  final Color? color;

  static const FushiFocusId focusId = FushiFocusId('nav-rail-menu');

  final bool extended;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    final String tooltip = extended
        ? t.home_nav_rail_collapse
        : t.home_nav_rail_expand;
    // 展开态用 menu_open（M3 navigation rail 的「收起」语义），不用 ‹：‹ 读作
    // 「返回」（2026-10-09 用户截图「看起来像返回，不像收起」）。
    final IconData icon = extended ? FushiIcons.menuOpen : FushiIcons.menu;
    const BorderRadius radius = BorderRadius.all(
      Radius.circular(_kMaterialMenuPillHeight / 2),
    );
    void activate() {
      fushiSelectionHaptic(context);
      onPressed();
    }

    return FushiTooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        expanded: extended,
        label: tooltip,
        excludeSemantics: true,
        onTap: activate,
        child: InkWell(
          onTap: activate,
          canRequestFocus: false,
          borderRadius: radius,
          child: FushiFocusTarget(
            id: focusId,
            autoHome: false,
            child: SizedBox(
              width: _kMaterialPillWidth,
              height: _kMaterialMenuPillHeight,
              child: Center(
                child: AnimatedSwitcher(
                  duration: duration,
                  switchInCurve: FushiMotion.enter,
                  switchOutCurve: FushiMotion.exit,
                  transitionBuilder:
                      (Widget child, Animation<double> animation) {
                        return FadeTransition(
                          opacity: animation,
                          child: RotationTransition(
                            turns: Tween<double>(
                              begin: -0.125,
                              end: 0,
                            ).animate(animation),
                            child: child,
                          ),
                        );
                      },
                  child: FushiIcon(
                    icon,
                    key: ValueKey<IconData>(icon),
                    size: 24,
                    color: color ?? colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Apple 主导航静止的选中 lens 底色（底部标签栏胶囊与宽窗顶部标签栏共用）：
/// 比胶囊更亮一阶的透明 pill（iOS 26 Music 演示 indicatorColor = label@20%；
/// 这里玻璃本身更透，深色白@10%——再高在深色栏上就是一块灰白雾——浅色
/// 黑@7%）。实色档换高一阶的分组底色。
Color appleNavLensRestColor(BuildContext context) {
  if (glassMaterialOf(context) == FushiGlassMaterial.off) {
    return appleColorsOf(context).tertiaryGroupedBackground;
  }
  return Theme.of(context).colorScheme.brightness == Brightness.dark
      ? Colors.white.withValues(alpha: 0.10)
      : Colors.black.withValues(alpha: 0.07);
}

/// Apple 设计系统（iOS 26）标签栏的玻璃胶囊本体：无色透明玻璃（
/// [fushiClearGlassSettings] 的 bar 档）+ 选中项下一枚更亮的透明 lens。
///
/// 交互对齐 iOS 26 / 库 `GlassTabBar.bottom`：按下时整枚胶囊轻微放大（1.04），
/// 选中 lens 由静止的半透明 pill 化成会折射的液态玻璃透镜并向外鼓出；按住
/// 横向拖动时透镜跟手在各项之间滑行（带速度相关的果冻形变），松手吸附到最近
/// 一项并切过去；点选另一项时透镜沿弹簧滑过去。lens 只是背景装饰——各目的地
/// 的焦点目标 / 点击都在 [children] 里，键盘 / 手柄路径不变。
///
/// 结构恒定：Stack 槽位数固定（静止 lens、[children]、玻璃透镜），不显示的槽位
/// 用占位，切换最小化 / 选中不重挂目的地。系统降低透明度（材质 off）下 lens
/// 是实色高一阶底、不出玻璃透镜；减弱动态效果下不鼓出、不放大。
class _GlassTabCapsule extends StatefulWidget {
  const _GlassTabCapsule({
    required this.width,
    required this.minimized,
    required this.itemCount,
    required this.selectedPos,
    required this.duration,
    required this.curve,
    required this.onSelectPos,
    required this.children,
    this.swipeSelect = true,
  });

  /// 按住横拖让 lens 在各项间滑行、松手切过去。原型样式（模式条 / 转盘）关掉
  /// 它：横拖归原型，否则两个横向拖动识别器在竞技场里抢同一根指针。
  final bool swipeSelect;

  /// 胶囊目标宽（展开 = 可用宽减搜索圆钮，最小化 = 胶囊高）。
  final double width;
  final bool minimized;

  /// 胶囊里的目的地数（不含拆出去的搜索项）。
  final int itemCount;

  /// 选中项在胶囊里的序号；选中的是搜索圆钮时为 null（胶囊里不画 lens）。
  final int? selectedPos;
  final Duration duration;
  final Curve curve;

  /// 拖动松手后选中胶囊里第 [pos] 项。
  final ValueChanged<int> onSelectPos;

  /// 展开层与最小化层（见 [_MaterialNavCluster._buildGlassTabBar]）。
  final List<Widget> children;

  @override
  State<_GlassTabCapsule> createState() => _GlassTabCapsuleState();
}

class _GlassTabCapsuleState extends State<_GlassTabCapsule> {
  /// 透镜鼓出时超出 lens 原尺寸的量（库 GlassTabBar.bottom 默认 12 / 8）。
  static const EdgeInsets _kLensExpansion = EdgeInsets.symmetric(
    horizontal: 10,
    vertical: 7,
  );

  bool _down = false;
  bool _dragging = false;

  /// 拖动中透镜的对齐值（-1 = 第一项、1 = 最后一项）；null = 跟随选中项。
  double? _dragAlign;

  bool get _lensEnabled =>
      !widget.minimized && widget.selectedPos != null && widget.itemCount > 0;

  double _alignFor(int pos) =>
      widget.itemCount <= 1 ? 0 : -1 + 2 * pos / (widget.itemCount - 1);

  double _alignAt(double dx) {
    final double inner = widget.width - 2 * _kGlassNavBarInnerPadding;
    if (inner <= 0 || widget.itemCount <= 1) return 0;
    final double slot =
        (dx - _kGlassNavBarInnerPadding) / inner * widget.itemCount - 0.5;
    return (-1 + 2 * slot / (widget.itemCount - 1)).clamp(-1.0, 1.0);
  }

  void _setDown(bool down) {
    if (_down == down || !mounted) return;
    setState(() => _down = down);
  }

  void _onDragStart(DragStartDetails details) {
    if (!_lensEnabled || widget.itemCount <= 1) return;
    setState(() {
      _dragging = true;
      _dragAlign = _alignAt(details.localPosition.dx);
    });
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_dragging) return;
    setState(() => _dragAlign = _alignAt(details.localPosition.dx));
  }

  void _onDragEnd() {
    if (!_dragging) return;
    final double align = _dragAlign ?? 0;
    final int pos = ((align + 1) / 2 * (widget.itemCount - 1)).round().clamp(
      0,
      widget.itemCount - 1,
    );
    setState(() {
      _dragging = false;
      _down = false;
      _dragAlign = null;
    });
    widget.onSelectPos(pos);
  }

  @override
  Widget build(BuildContext context) {
    final bool dark =
        Theme.of(context).colorScheme.brightness == Brightness.dark;
    final bool solid = glassMaterialOf(context) == FushiGlassMaterial.off;
    final Duration duration = fushiMotionDuration(context, widget.duration);
    final bool reduceMotion = duration == Duration.zero;
    final bool morph = !solid && !reduceMotion;
    final GlassQuality quality = fushiGlassQuality(context, prominent: true);
    const double radius = kGlassNavBarCapsuleHeight / 2;
    final Color restColor = appleNavLensRestColor(context);
    // 透镜：几乎无色、一圈细亮边 + 折射。深色收低光照与 rim，避免拖动时
    // 整颗透镜泛白。
    final LiquidGlassSettings lensSettings = LiquidGlassSettings(
      glassColor: Colors.white.withValues(alpha: dark ? 0.03 : 0.12),
      thickness: 20,
      refractiveIndex: 1.12,
      lightIntensity: dark ? 0.4 : 0.8,
      ambientRim: dark ? 0.25 : 0.3,
      chromaticAberration: 0,
      blur: 0,
    );
    final int? selectedPos = widget.selectedPos;
    final double target = selectedPos == null ? 0 : _alignFor(selectedPos);
    final double align = _dragAlign ?? target;

    Widget content(double value, double velocity, double thickness) {
      final bool lens = _lensEnabled;
      return Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: <Widget>[
          if (lens)
            AnimatedGlassIndicator(
              velocity: velocity,
              itemCount: widget.itemCount,
              alignment: Alignment(value, 0),
              thickness: thickness,
              quality: quality,
              indicatorColor: restColor,
              isBackgroundIndicator: true,
              paintGlass: false,
              expansion: _kLensExpansion,
              settings: lensSettings,
            )
          else
            const Positioned.fill(child: SizedBox.shrink()),
          ...widget.children,
          if (lens && morph && thickness > 0.05)
            AnimatedGlassIndicator(
              velocity: velocity,
              itemCount: widget.itemCount,
              alignment: Alignment(value, 0),
              thickness: thickness,
              quality: quality,
              indicatorColor: restColor,
              isBackgroundIndicator: false,
              paintBackground: false,
              expansion: _kLensExpansion,
              settings: lensSettings,
              pinchStrength: 0.4,
            )
          else
            const Positioned.fill(child: SizedBox.shrink()),
        ],
      );
    }

    return Listener(
      onPointerDown: (_) => _setDown(true),
      onPointerUp: (_) {
        if (!_dragging) _setDown(false);
      },
      onPointerCancel: (_) {
        if (!_dragging) _setDown(false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        excludeFromSemantics: true,
        onHorizontalDragStart: widget.swipeSelect ? _onDragStart : null,
        onHorizontalDragUpdate: widget.swipeSelect ? _onDragUpdate : null,
        onHorizontalDragEnd: widget.swipeSelect
            ? (DragEndDetails _) => _onDragEnd()
            : null,
        onHorizontalDragCancel: widget.swipeSelect ? _onDragEnd : null,
        child: SpringBuilder(
          value: morph && _down ? 1.04 : 1.0,
          spring: GlassSpring.snappy(duration: Durations.medium2),
          builder: (BuildContext context, double scale, Widget? _) {
            return Transform.scale(
              scale: scale,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: widget.width),
                duration: duration,
                curve: widget.curve,
                builder: (BuildContext context, double w, Widget? _) {
                  // 宽度动画中 / 最小化时裁到胶囊内（隐藏层是定宽溢出盒）；
                  // 静止展开时不裁，透镜按下才能鼓出胶囊边。
                  final bool clip =
                      widget.minimized || (w - widget.width).abs() > 0.5;
                  return SizedBox(
                    width: w,
                    height: kGlassNavBarCapsuleHeight,
                    child: GlassContainer(
                      // premium 档必须自带 LiquidGlassLayer（BUG-2957）；透镜
                      // 指示器在这层里分组渲染。
                      useOwnLayer: true,
                      shape: const LiquidRoundedSuperellipse(
                        borderRadius: radius,
                      ),
                      quality: quality,
                      settings: fushiClearGlassSettings(context, bar: true),
                      child: ClipRRect(
                        clipBehavior: clip ? Clip.antiAlias : Clip.none,
                        borderRadius: BorderRadius.circular(radius),
                        child: Padding(
                          padding: const EdgeInsets.all(
                            _kGlassNavBarInnerPadding,
                          ),
                          child: VelocitySpringBuilder(
                            value: align,
                            springWhenActive: GlassSpring.interactive(),
                            springWhenReleased: GlassSpring.snappy(
                              duration: Durations.medium3,
                            ),
                            active: _dragging,
                            builder:
                                (
                                  BuildContext context,
                                  double value,
                                  double velocity,
                                  Widget? _,
                                ) {
                                  return SpringBuilder(
                                    value:
                                        morph &&
                                            _lensEnabled &&
                                            (_down ||
                                                _dragging ||
                                                (value - target).abs() > 0.05)
                                        ? 1.0
                                        : 0.0,
                                    spring: GlassSpring.snappy(
                                      duration: Durations.medium2,
                                    ),
                                    builder:
                                        (
                                          BuildContext context,
                                          double thickness,
                                          Widget? _,
                                        ) => content(
                                          reduceMotion ? align : value,
                                          reduceMotion ? 0 : velocity,
                                          thickness,
                                        ),
                                  );
                                },
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 导航面的背衬：一个恒定的 passthrough [Stack]，背景槽按设计系统 / 材质换成
/// 玻璃设计系统的贴边侧栏底（[AppleEdgeSidebarSurface]，侧栏 / 窄条）或
/// 底栏的 scroll edge 带（[glassBackground]）、MD3 毛玻璃的 [FushiGlassSurface]（同色阶半透明 +
/// 背景模糊），或 MD3 实心时的空盒；[child]（带 [fushiMaterialNavKey] 的
/// Material）恒在第二个槽位，几何与不包时一字不差。
class _NavSurfaceBackdrop extends StatelessWidget {
  const _NavSurfaceBackdrop({
    required this.baseColor,
    required this.child,
    this.glassBackground,
    this.materialFill,
  });

  final Color baseColor;
  final Widget child;

  /// MD3 下铺满整个导航区（含窗口顶部安全区）的底色；null = 不铺底。M3E 标准
  /// 侧栏用它画与内容区的那一层色差（铺在这一层而不是侧栏面板里：面板在侧栏
  /// 自己的 SafeArea 之内，铺不到窗口上沿）。
  final Color? materialFill;

  /// 玻璃设计系统下整个替换背景槽（底栏：胶囊在前景里画，背景槽只放
  /// scroll edge 带）；null = 侧栏的 [AppleEdgeSidebarSurface]。
  final Widget? glassBackground;

  @override
  Widget build(BuildContext context) {
    final Widget background;
    final Widget? glassOverride = glassBackground;
    if (isGlassDesign(context) && glassOverride != null) {
      background = glassOverride;
    } else if (isGlassDesign(context)) {
      // 侧栏 / 窄条：macOS 27 贴边侧栏底（铺满导航区，右缘发丝线）。
      background = const AppleEdgeSidebarSurface();
    } else {
      // MD3 导航是悬浮胶囊 / 面板，毛玻璃画在 [_FloatingNavSurface] 里，
      // 胶囊之外不铺底；M3E 标准侧栏铺 [materialFill]。
      final Color? fill = materialFill;
      background = fill == null
          ? const SizedBox.shrink()
          : ColoredBox(color: fill);
    }
    // 不裁剪：底栏的 scroll edge 带要伸出导航区上沿画到内容上（Scaffold 先画
    // body 后画 bottomNavigationBar）。其余背景都在盒内，裁不裁没有区别。
    return Stack(
      fit: StackFit.passthrough,
      clipBehavior: Clip.none,
      children: <Widget>[
        Positioned.fill(child: IgnorePointer(child: background)),
        child,
      ],
    );
  }
}

/// One Material navigation destination wrapped as an independent gamepad/keyboard
/// focus target. The [FushiFocusTarget] hugs the icon+label content so the app
/// focus ring frames just this item. A/Enter resolve to [ActivateIntent] (mapped
/// here to [onSelect]); a mouse/touch tap calls it directly. The [InkWell] does
/// not request focus — the focus node belongs to the [FushiFocusTarget].
class _NavFocusCell extends StatefulWidget {
  const _NavFocusCell({
    required this.id,
    required this.item,
    required this.selected,
    required this.horizontal,
    required this.onSelect,
    this.extended = true,
    this.iconOnly = false,
    this.cellWidth,
    this.glassOwnLens = false,
    this.railShape,
    this.order = 0,
    this.railDense = false,
  });

  /// 在整排里的序号（速览卡据此判断内容上下交换的方向）。
  final int order;

  /// MD3 侧栏矮窗口紧凑档（BUG-4971）：收起格去掉上下留白、展开行高 48。
  final bool railDense;

  final FushiFocusId id;
  final AdaptiveNavItem item;
  final bool selected;
  final bool horizontal;
  final VoidCallback onSelect;

  /// MD3 侧栏选中形状（见 [AdaptiveNavItem.railShape]）；底栏不读。
  final RoundedPolygon? railShape;

  /// Apple 转盘胶囊的固定格：自己画选中 lens（胶囊的统一 lens 只在平铺时画）。
  final bool glassOwnLens;

  /// 侧栏是否展开（见 [_MaterialNavCluster.extended]）。
  final bool extended;

  /// 只画图标的圆形目的地（Apple 底栏的搜索圆钮 / 最小化圆）。
  final bool iconOnly;

  /// MD3 底栏单格可用宽度；null = 侧栏 / 玻璃胶囊 / 宽度未知，按完整形态绘制。
  final double? cellWidth;

  @override
  State<_NavFocusCell> createState() => _NavFocusCellState();
}

class _NavFocusCellState extends State<_NavFocusCell> {
  /// MD3 底栏 / 收起 rail 的指示器药丸（[_FushiNavTile] 的 pill 槽）。状态层按它
  /// 的矩形裁剪，见 [_NavIndicatorInkWell]。
  final GlobalKey _indicatorKey = GlobalKey(debugLabel: 'nav-indicator');

  /// 重设计侧栏展开行的图标槽：悬停 / 按压状态层只画在它上面（设计稿
  /// `.dest .slot .hov`），不铺整行。
  final GlobalKey _glyphKey = GlobalKey(debugLabel: 'nav-glyph');

  /// 所在 MD3 悬浮胶囊的滑动指示器（登记本格药丸槽，供它取目标矩形）。
  _SlidingIndicatorScopeState? _slider;

  @override
  void dispose() {
    _slider?.unregister(widget.id, _indicatorKey);
    super.dispose();
  }

  FushiFocusId get id => widget.id;
  AdaptiveNavItem get item => widget.item;
  bool get selected => widget.selected;
  bool get horizontal => widget.horizontal;
  VoidCallback get onSelect => widget.onSelect;
  bool get extended => widget.extended;
  bool get iconOnly => widget.iconOnly;
  double? get cellWidth => widget.cellWidth;

  @override
  Widget build(BuildContext context) {
    final _SlidingIndicatorRegistry? registry = _SlidingIndicatorScope.maybeOf(
      context,
    );
    final _SlidingIndicatorScopeState? slider = registry?.state;
    final bool dragSelect = registry?.dragSelect ?? false;
    // 跟手拖选中：被拎起的指示器罩着的那一项临时画成选中态（只是外观）。
    final FushiFocusId? dragHover = registry?.dragHoverId;
    final bool looksSelected = dragHover == null ? selected : dragHover == id;
    if (!identical(slider, _slider)) {
      _slider?.unregister(id, _indicatorKey);
      _slider = slider;
    }
    slider?.register(id, _indicatorKey);
    final bool glassDesign = isGlassDesign(context);
    // 窄格适配只作用于 MD3 底栏：格宽不足时药丸按格宽收窄、标签缩小一号，
    // 标签恒显示。玻璃胶囊（iOS 26）与侧栏恒为完整形态。
    final AdaptiveNavTileMetrics metrics = AdaptiveNavTileMetrics.forCellWidth(
      horizontal && !glassDesign && !iconOnly ? cellWidth : null,
    );
    Widget tile = _FushiNavTile(
      item: item,
      selected: looksSelected,
      horizontal: horizontal,
      extended: extended,
      iconOnly: iconOnly,
      pillWidth: metrics.pillWidth,
      compactLabel: metrics.compact,
      indicatorKey: _indicatorKey,
      glyphKey: _glyphKey,
      glassOwnLens: widget.glassOwnLens,
      railShape: widget.railShape,
      railDense: widget.railDense,
    );
    // MD3 收起 rail 纯图标（用户 2026-10-23「侧边栏收起不显示文字」）：名称进
    // tooltip / 速览卡标题与无障碍语义，与纯图标底栏同一规则。
    final bool collapsedMaterialRail = !horizontal && !extended && !glassDesign;
    final bool labelsHidden =
        collapsedMaterialRail ||
        !(_FloatingBarStyle.maybeOf(context)?.showLabels ?? true);
    if (collapsedMaterialRail && item.peek != null) {
      // 有速览卡的目的地：悬停弹的是速览卡（标题就是名称），不再叠一个 tooltip。
      tile = Semantics(label: item.label, selected: selected, child: tile);
    } else if (labelsHidden) {
      // 纯图标底栏（出厂形态）：名称进 tooltip（长按 / 悬停可见），无障碍语义
      // 仍报原文案——不靠 tooltip 的语义（那是「提示」不是「名称」）。
      tile = Semantics(
        label: item.label,
        selected: selected,
        child: FushiTooltip(
          message: item.label,
          excludeFromSemantics: true,
          // 底栏启用了长按拖选时长按归拖选（tooltip 的长按识别器在更深处、
          // 会先赢）；悬停 tooltip 不受影响，名称仍在语义里。
          triggerMode: dragSelect ? TooltipTriggerMode.manual : null,
          child: tile,
        ),
      );
    } else if (metrics.compact) {
      // 窄格里的标签可能被省略，用 tooltip 补出完整名称（长按 / 悬停可见）。
      tile = FushiTooltip(
        message: item.label,
        triggerMode: dragSelect ? TooltipTriggerMode.manual : null,
        child: tile,
      );
    }
    // MD3 展开 rail 的行靠起始边（药丸包住图标 + 文字），其余居中。
    final bool materialRailRow = !glassDesign && !horizontal && extended;
    // 玻璃：按压反馈与选中态都是中性灰填充，桌面侧栏行悬停给一层最浅的
    // systemFill（macOS 源列表的 hover）；不画 MD 涟漪。
    final Color glassHover = appleColorsOf(context).tertiaryFill;
    // 重设计侧栏（镂空脊 / 色脊）：选中由镂空 / 色脊自己表达，状态层照设计稿
    // 只是图标槽上的一枚圆（前景色 14%），选中项不画，也不画涟漪——整行的灰色
    // 药丸会叠在镂空上露出一截圆头，切换时涟漪还会跟着刚到的镂空一起露出来。
    final _RailLook? railLook = horizontal || glassDesign
        ? null
        : _RailLookScope.maybeOf(context);
    // ActivateIntent must sit ABOVE the focus node: the gamepad/keyboard path
    // dispatches it at the primary-focus context and walks UP the Actions chain.
    final Widget cell = Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (ActivateIntent intent) {
            onSelect();
            return null;
          },
        ),
      },
      child: _NavIndicatorInkWell(
        // MD3 底栏 / 收起 rail：悬停 / 按压 / 焦点状态层（含涟漪）只画在指示器
        // 药丸上、与选中高亮同尺寸同圆角（M3 NavigationBar 的 indicator ink；
        // 2026-10-05 用户反馈「点击灰色那个直接跟高亮范围一致」）。展开 rail 的
        // 行本身就是药丸、玻璃不画涟漪，药丸槽不挂载时状态层退回整格。
        indicatorKey: glassDesign
            ? null
            : (materialRailRow
                  ? (railLook != null ? _glyphKey : null)
                  : _indicatorKey),
        onTap: onSelect,
        canRequestFocus: false,
        // MD3 Expressive：状态层与药丸同为全圆角（展开 rail 的行 28，收起
        // rail / 底栏的指示器 16）。
        borderRadius: glassDesign
            ? BorderRadius.circular(
                horizontal
                    ? kGlassNavBarCapsuleHeight / 2
                    : _kGlassSidebarRowRadius,
              )
            : BorderRadius.circular(
                materialRailRow
                    ? (railLook != null
                          ? _kNavRailRowShapeSize / 2
                          : _materialRailRowHeight(dense: widget.railDense) / 2)
                    : (collapsedMaterialRail
                          ? _kNavRailShapeSize / 2
                          : _materialBarShapeSize(
                                  showLabel: !labelsHidden,
                                  pillWidth: metrics.pillWidth,
                                ) /
                                2),
              ),
        // 玻璃设计系统不画 MD 涟漪（按压反馈是选中气泡本身）；InkWell 本身保留，
        // 焦点目标的父链不随设计系统变。
        splashFactory: glassDesign || railLook != null
            ? NoSplash.splashFactory
            : null,
        overlayColor: glassDesign
            ? WidgetStateProperty.resolveWith<Color>(
                (Set<WidgetState> states) =>
                    !horizontal &&
                        !selected &&
                        states.contains(WidgetState.hovered)
                    ? glassHover
                    : Colors.transparent,
              )
            : (railLook == null
                  ? null
                  : WidgetStateProperty.resolveWith<Color>((
                      Set<WidgetState> states,
                    ) {
                      if (selected) return Colors.transparent;
                      if (states.contains(WidgetState.pressed)) {
                        return railLook.foreground.withValues(alpha: 0.2);
                      }
                      if (states.contains(WidgetState.hovered) ||
                          states.contains(WidgetState.focused)) {
                        return railLook.foreground.withValues(alpha: 0.14);
                      }
                      return Colors.transparent;
                    })),
        child: Padding(
          padding: glassDesign || materialRailRow
              ? EdgeInsets.zero
              : EdgeInsets.symmetric(
                  // 底栏的多边形槽自己就是 48（纯图标）/ 40 + 标签，整格点击区
                  // 已足 48dp 触控目标，不再上下补边。
                  vertical: horizontal || widget.railDense
                      ? 0
                      : _kMaterialRailCellPadding,
                  horizontal: horizontal ? 4 : 0,
                ),
          child: Align(
            alignment: materialRailRow
                ? AlignmentDirectional.centerStart
                : Alignment.center,
            widthFactor: materialRailRow ? null : 1,
            heightFactor: 1,
            child: FushiFocusTarget(id: id, child: tile),
          ),
        ),
      ),
    );
    // MD3 侧栏：鼠标悬停弹速览卡（见 [_NavRailPeekScope]），点下去先收卡。
    final _NavRailPeekScopeState? peek =
        !horizontal && !glassDesign && item.peek != null
        ? _NavRailPeekScope.maybeOf(context)
        : null;
    if (peek == null) return cell;
    return Listener(
      onPointerDown: (_) => peek.close(),
      child: MouseRegion(
        onEnter: (_) => peek.enter(
          _NavRailPeekTarget(
            id: id,
            item: item,
            anchor: _indicatorKey,
            order: widget.order,
            onSelect: onSelect,
            shape: widget.railShape,
          ),
        ),
        onExit: (_) => peek.leave(),
        child: cell,
      ),
    );
  }
}

/// 状态层（悬停 / 按压 / 焦点高亮与涟漪）只画在 [indicatorKey] 所指的指示器
/// 药丸矩形内的 [InkWell]（同 M3 NavigationBar 的 `_IndicatorInkWell`）：整格
/// 仍是点击区，灰色反馈却与选中高亮同尺寸。[indicatorKey] 为 null 或尚未挂载时
/// 与普通 [InkWell] 相同，状态层铺满整个控件。
class _NavIndicatorInkWell extends InkWell {
  const _NavIndicatorInkWell({
    required this.indicatorKey,
    super.onTap,
    super.canRequestFocus,
    super.borderRadius,
    super.splashFactory,
    super.overlayColor,
    super.child,
  });

  final GlobalKey? indicatorKey;

  @override
  RectCallback? getRectCallback(RenderBox referenceBox) {
    final GlobalKey? key = indicatorKey;
    if (key == null || key.currentContext == null) return null;
    return () {
      final RenderObject? indicator = key.currentContext?.findRenderObject();
      if (indicator is! RenderBox ||
          !indicator.attached ||
          !indicator.hasSize ||
          !referenceBox.attached) {
        return Offset.zero & referenceBox.size;
      }
      return indicator.localToGlobal(Offset.zero, ancestor: referenceBox) &
          indicator.size;
    };
  }
}

/// Pure MD3 destination visual: the destination's own M3E shape behind the icon
/// (drawn when selected) over a label. Shared by the bottom bar and the side rail.
///
/// 2026-10-24 起底栏与侧栏同一套选中高亮：该目的地的专属多边形
/// （[NavMorphShape]），墨滴落定后由圆形弹簧变形出来；图标的线框 ↔ 实心切换走
/// 一次轻缩放交叉淡化，标签字重随之过渡。墨水屏 / 减弱动态效果下瞬间到位。
class _FushiNavTile extends StatelessWidget {
  const _FushiNavTile({
    required this.item,
    required this.selected,
    this.horizontal = true,
    this.extended = true,
    this.iconOnly = false,
    this.pillWidth = AdaptiveNavTileMetrics.fullPillWidth,
    this.compactLabel = false,
    this.indicatorKey,
    this.glyphKey,
    this.glassOwnLens = false,
    this.railShape,
    this.railDense = false,
  });

  final AdaptiveNavItem item;
  final bool selected;

  /// MD3 展开 rail 矮窗口紧凑档：行高 48（见 [_materialRailRowHeight]）。
  final bool railDense;

  /// MD3 侧栏选中形状（收起格 52、展开行图标后 40）。
  final RoundedPolygon? railShape;

  /// Apple 底栏胶囊里的格自己画选中 lens（拇指转盘的固定格；平铺时 lens 由
  /// [_GlassTabCapsule] 统一画）。
  final bool glassOwnLens;

  /// 底栏（图标在上、小字在下）还是侧栏行。
  final bool horizontal;

  /// 侧栏：展开行（图标 + 文字横排）还是只有图标的收起格。
  final bool extended;

  /// 仅 Apple 底栏读：只画图标的圆（搜索圆钮 / 最小化圆），标签进 Tooltip。
  final bool iconOnly;

  /// 玻璃设计系统（Apple 26）的目的地：强调色实底的选中气泡 / 圆角行 +
  /// onAccent 图标与文字，未选中用 label 色；不是 MD3 的 tonal 药丸。
  /// - 底栏（iOS 26 标签栏）：图标 24 在上、10.5 号字在下，选中气泡撑满胶囊内高；
  /// - 侧栏展开（macOS 26 源列表）：行高 34、圆角 9，图标 19 + 14 号字横排；
  /// - 侧栏窄条：44×36 的图标格，标签进 Tooltip。
  Widget _buildGlass(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    // 侧栏 / 窄条选中态改成 macOS 26 源列表的中性色圆角底（用户 2026-11-24
    // 「侧栏还不是 macOS 27」，取代 2026-10-04 的强调色实底）：标签 label 色，
    // 图标强调色，与宽窗口的 [AppleSidebarTabsShell] 同一套。
    final Color fg = apple.label;
    final Color fill = selected
        ? apple.secondaryFill
        : apple.secondaryFill.withValues(alpha: 0);
    // 底栏的选中气泡是玻璃里一枚更亮的无色透明 lens（iOS 26 标签栏 / Music
    // 演示 indicatorColor = label@20%，参照 Niratan 的选中 pill 不着强调色）+
    // 一圈细高光边 + 柔和投影；强调色只落在选中项的图标与文字上。系统降低透明度
    // 时实色高一阶底、无高光。侧栏行仍是强调色实底源列表选中行（Niratan 同）。
    // 实色 / 玻璃两档的 lens 取值与拇指转盘、相机模式条同一份
    // （[NavOverflowPalette]）。
    final NavOverflowPalette lens = NavOverflowPalette.of(context);
    final Color tabFg = selected ? apple.accent : apple.label;
    final Color lensFill = selected
        ? lens.highlight
        : apple.label.withValues(alpha: 0);
    final Border? lensRim = selected ? lens.highlightRim : null;
    final List<BoxShadow>? lensShadow = selected ? lens.highlightShadows : null;
    final IconData icon = selected
        ? (item.selectedIcon ?? item.icon)
        : item.icon;
    Widget glyph(double size, {Color? color}) => _maybeBadge(
      item: item,
      child: FushiIcon(icon, size: size, color: color ?? fg),
    );
    if (horizontal && iconOnly) {
      const double extent =
          kGlassNavBarCapsuleHeight - 2 * _kGlassNavBarInnerPadding;
      return FushiTooltip(
        message: item.label,
        child: Semantics(
          label: item.label,
          selected: selected,
          child: AnimatedContainer(
            duration: duration,
            curve: FushiMotion.standard,
            width: extent,
            height: extent,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: lensFill,
              shape: BoxShape.circle,
              border: lensRim,
              boxShadow: lensShadow,
            ),
            child: glyph(24, color: tabFg),
          ),
        ),
      );
    }
    if (horizontal) {
      // 胶囊里的格不画自己的选中气泡：选中 lens 由 [_GlassTabCapsule] 统一画
      // （能在项间滑行 / 拖动、按下化成液态透镜）。
      //
      // 底栏纯图标（与 MD3 底栏同一规则，用户 2026-10-12「底部栏跟安卓一样文字
      // 也去掉」）：文字只进 tooltip 与无障碍语义，不再画在图标下面。
      //
      // 拇指转盘的固定格（[glassOwnLens]）：胶囊的统一 lens 按整枚胶囊格数
      // 等分对齐、与「固定格 + 旋钮」对不上，改由格自己画同款 lens（实色档高
      // 一阶底 / 玻璃档透明 + 细高光边 + 柔和投影，[NavOverflowPalette] 同一
      // 份），选中换格时随 [duration] 淡入淡出。
      const double cellHeight =
          kGlassNavBarCapsuleHeight - 2 * _kGlassNavBarInnerPadding;
      return FushiTooltip(
        message: item.label,
        child: Semantics(
          label: item.label,
          selected: selected,
          child: AnimatedContainer(
            duration: duration,
            curve: FushiMotion.standard,
            width: double.infinity,
            height: cellHeight,
            alignment: Alignment.center,
            decoration: glassOwnLens
                ? BoxDecoration(
                    color: lensFill,
                    borderRadius: BorderRadius.circular(cellHeight / 2),
                    border: lensRim,
                    boxShadow: lensShadow,
                  )
                : null,
            child: glyph(24, color: tabFg),
          ),
        ),
      );
    }
    final BoxDecoration rowDecoration = BoxDecoration(
      color: fill,
      borderRadius: BorderRadius.circular(_kGlassSidebarRowRadius),
    );
    if (!extended) {
      // 窄条（medium 窗口）：图标在上、10 号标签在下，标签恒显示（2026-10-05
      // 用户反馈「所有文字不要隐藏」，与 MD3 收起 rail 一致）；放不下按格宽省略，
      // tooltip 补全名。
      return FushiTooltip(
        message: item.label,
        child: AnimatedContainer(
          duration: duration,
          curve: FushiMotion.standard,
          width: _kGlassSidebarCollapsedCellWidth,
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
          alignment: Alignment.center,
          decoration: rowDecoration,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              glyph(20, color: apple.accent),
              const SizedBox(height: 2),
              Text(
                item.label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: (textTheme.labelSmall ?? const TextStyle()).copyWith(
                  fontSize: 10,
                  height: 1.2,
                  color: fg,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return AnimatedContainer(
      duration: duration,
      curve: FushiMotion.standard,
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: _kGlassSidebarRowHeight),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: rowDecoration,
      child: Row(
        children: <Widget>[
          glyph(19, color: apple.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: (textTheme.bodyMedium ?? const TextStyle()).copyWith(
                color: fg,
                fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// MD3 药丸展开后的宽度：完整形态 56（M3 Expressive 导航栏 / 收起 rail
  /// 指示器 56×32），MD3 底栏窄格按格宽收窄（见 [AdaptiveNavTileMetrics]）。
  final double pillWidth;

  /// MD3 底栏窄格：标签缩小一号（11），仍按格宽单行省略；标签恒显示，不再
  /// 「只给选中项显示标签」（2026-10-05 用户反馈）。
  final bool compactLabel;

  /// 挂在 MD3 指示器槽上（底栏 = 选中多边形的方槽，收起 rail = 52 方槽），供
  /// [_NavIndicatorInkWell] 把状态层裁到指示器、滑动墨滴取落点。
  final GlobalKey? indicatorKey;

  /// 挂在 MD3 展开 rail 行的图标槽上：重设计侧栏把状态层裁到这一格。
  final GlobalKey? glyphKey;

  /// MD3 展开 rail 的一行（M3 Expressive expanded navigation rail）：行高 56，
  /// 24 图标 + 14 号 w500 标签横排，选中是包住图标与文字的全圆角
  /// secondaryContainer 药丸（onSecondaryContainer 前景），未选中
  /// onSurfaceVariant。药丸填充随选中淡入；墨水屏反色药丸。
  Widget _buildMaterialRailRow(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool eink = isEinkTheme(context);
    final _SlidingIndicatorRegistry? slider = _SlidingIndicatorScope.maybeOf(
      context,
    );
    // 滑块正在纵向滑：本行先不填色；有滑块时填色瞬间切换（动效由滑块给），
    // 否则落定交接处会多一段淡入。
    final bool sliding = slider?.sliding ?? false;
    final _RailLook? look = _RailLookScope.maybeOf(context);
    final Color pillColor = sliding
        ? Colors.transparent
        : (eink
              ? colors.onSurface
              : (look?.rowFill ?? colors.secondaryContainer));
    final Color fg = look != null
        ? (selected ? look.selectedLabel : look.foreground)
        : (selected
              ? (eink ? colors.surface : colors.onSecondaryContainer)
              : colors.onSurfaceVariant);
    final Duration duration = slider != null
        ? Duration.zero
        : fushiMotionDuration(context, FushiMotion.short);
    final IconData icon = selected
        ? (item.selectedIcon ?? item.icon)
        : item.icon;
    // 选中项图标背后的小专属形状（墨滴落定后由圆形变过来，见 [NavMorphShape]）；
    // 形状在时图标改 onPrimary。
    final bool shapeShown = selected && !sliding && railShape != null;
    final Widget glyph = SizedBox.square(
      key: glyphKey,
      dimension: _kNavRailRowShapeSize,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          if (railShape != null)
            NavMorphShape(
              shape: railShape!,
              visible: shapeShown,
              color: eink
                  ? colors.surface
                  : (look?.accent.indicator ?? colors.primary),
              size: _kNavRailRowShapeSize,
            ),
          _maybeBadge(
            item: item,
            child: FushiIcon(
              icon,
              size: 24,
              color: shapeShown
                  ? (eink
                        ? colors.onSurface
                        : (look?.accent.onIndicator ?? colors.onPrimary))
                  : fg,
            ),
          ),
        ],
      ),
    );
    final TextStyle labelStyle = look != null
        // 重设计侧栏：选中项的名字加大加粗（展开态才有文字）。
        ? (textTheme.titleMedium ?? const TextStyle()).copyWith(
            color: fg,
            fontSize: selected ? 19 : 15,
            fontWeight: selected ? FontWeight.w900 : FontWeight.w700,
            letterSpacing: selected ? -0.4 : 0,
          )
        : (textTheme.labelLarge ?? const TextStyle()).copyWith(
            color: fg,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          );
    final double baseRowHeight = _materialRailRowHeight(dense: railDense);
    final double rowHeight = math.max(
      baseRowHeight,
      textLineHeight(context, labelStyle) + 12,
    );
    // 选中药丸撑满整行（2026-10-05 用户反馈「这个条的长度不对」）：旧实现药丸
    // 只包住图标 + 文字，而外层 InkWell 的悬停 / 焦点状态层是整行宽，选中项上
    // 就叠出一枚短的强调色药丸 + 一条更长的灰色底。现在两者同宽同圆角；选中时
    // 药丸实底盖住其下的状态层，只剩一个指示器。大字号下随文字行高自然长高，
    // 不裁字。
    return AnimatedContainer(
      // 滑动指示器的终点读这一行的真实矩形。
      key: indicatorKey,
      duration: duration,
      curve: FushiMotion.standard,
      width: double.infinity,
      constraints: BoxConstraints(minHeight: rowHeight),
      padding: const EdgeInsetsDirectional.fromSTEB(8, 6, 24, 6),
      decoration: BoxDecoration(
        color: selected ? pillColor : pillColor.withValues(alpha: 0),
        borderRadius: BorderRadius.circular(rowHeight / 2),
      ),
      child: Row(
        children: <Widget>[
          glyph,
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: labelStyle,
            ),
          ),
        ],
      ),
    );
  }

  /// MD3 收起 rail 的一格（M3E 组合方案，2026-10-23）：纯图标，选中项图标
  /// 背后是 52 的 primary 专属形状（[NavMorphShape]），图标 onPrimary。墨滴
  /// 还在路上时新选中项只把图标染成 primary、形状不画，落定后形状从圆变出来。
  /// 52 的方槽同时是墨滴的落点矩形（[indicatorKey]）与状态层的圆形裁剪区。
  Widget _buildMaterialRailCollapsed(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final bool sliding =
        _SlidingIndicatorScope.maybeOf(context)?.sliding ?? false;
    final bool landed = selected && !sliding;
    final _RailLook? look = _RailLookScope.maybeOf(context);
    // 新选中项一开始就朝 onPrimary 渐变（时长与墨滴滑行同量级），墨滴滑到
    // 它底下时字形已经是反色。此前滑行中染成 primary，与 primary 墨滴同色，
    // 图标整个被「纯色盖住」直到落定（用户 2026-10-26）。
    final Color fg = selected
        ? (eink
              ? colors.surface
              : (look?.accent.onIndicator ?? colors.onPrimary))
        : (look?.foreground ?? colors.onSurfaceVariant);
    final IconData icon = selected
        ? (item.selectedIcon ?? item.icon)
        : item.icon;
    return SizedBox.square(
      key: indicatorKey,
      dimension: _kNavRailShapeSize,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          NavMorphShape(
            shape: railShape ?? kNavRailFallbackShapes.first,
            visible: landed,
            color: eink
                ? colors.onSurface
                : (look?.accent.indicator ?? colors.primary),
            size: _kNavRailShapeSize,
          ),
          TweenAnimationBuilder<Color?>(
            tween: ColorTween(end: fg),
            duration: fushiMotionDuration(context, FushiMotion.medium),
            curve: FushiMotion.standard,
            builder: (BuildContext context, Color? color, Widget? _) =>
                _maybeBadge(
                  item: item,
                  child: FushiIcon(icon, size: 24, color: color),
                ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 设计系统切换时目的地视觉整块换新，不跨设计系统补间：两套都以
    // AnimatedContainer 为根，玻璃行是撑满宽（tight 无穷宽）、MD3 行是松宽，
    // 同类型原地更新会在两者之间插值约束，触发 box.dart「Cannot interpolate
    // between finite constraints and unbounded constraints」红屏。这里只是叶子
    // （焦点目标在 [_NavFocusCell] 里、更上层），换新不影响焦点。
    if (isGlassDesign(context)) {
      return KeyedSubtree(
        key: const ValueKey<String>('glass-nav-tile'),
        child: _buildGlass(context),
      );
    }
    if (!horizontal && extended) return _buildMaterialRailRow(context);
    if (!horizontal) return _buildMaterialRailCollapsed(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    // MD3 悬浮底栏的 vibrant 胶囊（[_FloatingBarStyle]）：指示器 / 前景取胶囊
    // 给的配色（eink 已在那里换成反色）；侧轨照旧 surface 配色。
    final _FloatingBarStyle? bar = _FloatingBarStyle.maybeOf(context);
    final bool showLabel = bar?.showLabels ?? true;
    // eink：选中药丸的 secondaryContainer == 页面底色，选中项只剩图标实心/线框
    // 之差；改反色药丸（segmentedButtonTheme / chipTheme 同一套处理）。
    final bool eink = isEinkTheme(context);
    // 滑动指示器正在项间滑：本格药丸先不填色，只留那一枚滑块。
    // 墨滴正在项间滑（或被拎起拖动）：本格多边形先不画，落定后由圆变出来。
    final bool sliding =
        _SlidingIndicatorScope.maybeOf(context)?.sliding ?? false;
    final Color indicatorColor =
        bar?.indicator ?? (eink ? colors.onSurface : colors.secondaryContainer);
    final Color pillIconColor =
        bar?.onIndicator ??
        (eink ? colors.surface : colors.onSecondaryContainer);
    final Color idleColor = bar?.content ?? colors.onSurfaceVariant;
    final Color selectedLabelColor = bar?.content ?? colors.onSurface;
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    final IconData icon = selected
        ? (item.selectedIcon ?? item.icon)
        : item.icon;
    final double shapeSize = _materialBarShapeSize(
      showLabel: showLabel,
      pillWidth: pillWidth,
    );
    // 图标线框 ↔ 实心切换：一次轻缩放交叉淡化。
    final Widget glyph = AnimatedSwitcher(
      duration: duration,
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      transitionBuilder: (Widget child, Animation<double> animation) {
        return FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.8, end: 1).animate(animation),
            child: child,
          ),
        );
      },
      child: _maybeBadge(
        key: ValueKey<(IconData, bool)>((icon, selected)),
        item: item,
        child: FushiIcon(
          icon,
          size: 24,
          color: selected ? pillIconColor : idleColor,
        ),
      ),
    );
    // M3 Expressive 导航标签：12 号 w500（labelMedium），选中加粗一档保证墨水
    // 屏上也分得清。
    final Widget label = AnimatedDefaultTextStyle(
      duration: duration,
      curve: FushiMotion.standard,
      style: (textTheme.labelMedium ?? const TextStyle()).copyWith(
        fontSize: compactLabel ? 11 : 12,
        color: selected ? selectedLabelColor : idleColor,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
      ),
      child: Text(
        item.label,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
      ),
    );
    // 选中项图标背后是该目的地的专属 M3E 多边形（与侧栏同一形状），墨滴落定
    // 后由圆形弹簧变形出来（[NavMorphShape]）。方槽同时是墨滴落点与状态层的
    // 圆形裁剪区（[indicatorKey]）。
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox.square(
          key: indicatorKey,
          dimension: shapeSize,
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              NavMorphShape(
                shape: railShape ?? kNavRailFallbackShapes.first,
                visible: selected && !sliding,
                color: indicatorColor,
                size: shapeSize,
              ),
              glyph,
            ],
          ),
        ),
        if (showLabel) ...<Widget>[
          const SizedBox(height: _kMaterialBarLabelGap),
          label,
        ],
      ],
    );
  }
}

/// 底栏单格的绘制尺寸（2026-10 体验优化）。
///
/// 格宽 ≥ [compactMaxCellWidth] 时与 M3 Expressive 导航栏相同：药丸 56、
/// 12 号标签；更窄时切到紧凑形态：药丸宽度随格宽收窄（扣掉格内左右 4dp
/// 内边距，下限为图标药丸高度 32）、标签缩小到 11 号并按格宽省略。**所有入口
/// 的标签恒显示**（2026-10-05 用户反馈：曾在窄格只给选中项显示标签）。只
/// 作用于 MD3 底栏；玻璃胶囊与侧栏恒为完整形态。
@immutable
class AdaptiveNavTileMetrics {
  const AdaptiveNavTileMetrics({
    required this.pillWidth,
    required this.compact,
  });

  /// 格宽低于该值就切到紧凑形态（窄药丸 + 小一号标签）。
  static const double compactMaxCellWidth = 64;
  static const double fullPillWidth = _kMaterialPillWidth;
  static const double pillHeight = _kMaterialPillHeight;

  /// 格内左右合计内边距（见 [_NavFocusCell] 的 horizontal: 4）。
  static const double _cellHorizontalPadding = 8;

  final double pillWidth;

  /// 窄格紧凑形态：标签缩小一号、配 tooltip 补全名（标签仍显示）。
  final bool compact;

  static AdaptiveNavTileMetrics forCellWidth(double? cellWidth) {
    if (cellWidth == null || cellWidth >= compactMaxCellWidth) {
      return const AdaptiveNavTileMetrics(
        pillWidth: fullPillWidth,
        compact: false,
      );
    }
    final double pill = (cellWidth - _cellHorizontalPadding)
        .clamp(pillHeight, fullPillWidth)
        .toDouble();
    return AdaptiveNavTileMetrics(pillWidth: pill, compact: true);
  }
}

/// Width of the desktop navigation rail, in logical pixels.
///
/// Single source of truth: the rail itself lays out against it, and the Windows
/// app frame indents its title by the same amount so the caption text lines up
/// with the content pane instead of floating over the rail.
const double kAdaptiveNavRailWidth = 80;

/// Self-drawn Material navigation rail (per-item gamepad/keyboard focus). Mirrors
/// `NavigationRail(labelType: all)` with a leading logo and centered group, but
/// each destination is its own focus target so the ring hugs one item. [items]
/// and [currentIndex] are in visual order; [onTap] receives the visual index
/// (the caller keeps its visual→logical mapping, e.g. reversed rails).
Widget adaptiveNavRail({
  required BuildContext context,
  required int currentIndex,
  required ValueChanged<int> onTap,
  required List<AdaptiveNavItem> items,
  Widget? leading,
  bool extended = true,
  VoidCallback? onToggleExtended,
}) {
  // [extended]：玻璃设计系统是图标 + 文字的悬浮侧栏 / 窄条；MD3 是 M3E 的
  // 展开 rail（220）/ 收起 rail（96）。[onToggleExtended] 非空时 MD3 rail 顶部
  // 画菜单钮切换两态（调用方负责记住，见 [resolveAdaptiveNavLayout]）。
  return _MaterialNavCluster(
    axis: Axis.vertical,
    currentIndex: currentIndex,
    onTap: onTap,
    items: items,
    idPrefix: 'nav-rail',
    leading: leading,
    extended: extended,
    onToggleExtended: onToggleExtended,
  );
}

/// Wraps a stock NavigationBar / NavigationRail as a SINGLE gamepad/keyboard
/// focus stop. Directional focus can land on the navigation chrome (the app
/// focus ring follows it) and the along-axis D-pad switches tabs in place,
/// instead of focus leaking onto the bar's unregistered destinations and
/// dropping the ring. Mouse/touch still tap the underlying destinations
/// (ExcludeFocus only removes them from focus traversal). Passes [child]
/// straight through when there is no FushiFocusRoot (plain widget tests).
class GamepadNavCluster extends StatefulWidget {
  const GamepadNavCluster({
    required this.axis,
    required this.count,
    required this.currentIndex,
    required this.onSelect,
    required this.child,
    this.onActivate,
    super.key,
  });

  /// Enter / 手柄 A 落在整条栏上时的动作（Apple 平铺底栏：打开「更多」菜单）。
  /// null = 不处理，按键照常交给祖先。
  final VoidCallback? onActivate;

  /// The cluster's main axis: [Axis.horizontal] (bottom bar) switches on D-pad
  /// Left/Right; [Axis.vertical] (side rail) switches on D-pad Up/Down.
  final Axis axis;
  final int count;
  final int currentIndex;

  /// Called with the new index when the D-pad steps to an adjacent tab. The
  /// index is in the same (possibly reversed) visual space as [currentIndex],
  /// so the caller's existing visual→logical mapping still applies.
  final ValueChanged<int> onSelect;
  final Widget child;

  @override
  State<GamepadNavCluster> createState() => _GamepadNavClusterState();
}

class _GamepadNavClusterState extends State<GamepadNavCluster> {
  late final FushiFocusId _focusId = FushiFocusId(
    'nav-cluster-${identityHashCode(this)}',
  );

  void _step(int delta) {
    if (widget.count <= 0) return;
    final int next = (widget.currentIndex + delta).clamp(0, widget.count - 1);
    if (next != widget.currentIndex) widget.onSelect(next);
  }

  @override
  Widget build(BuildContext context) {
    if (FushiFocusRoot.maybeControllerOf(context) == null) {
      return widget.child;
    }
    final bool horizontal = widget.axis == Axis.horizontal;
    return Actions(
      actions: <Type, Action<Intent>>{
        // 只消费沿轴的两个方向键，跨轴按键**显式转发**给祖先（离开导航栏）。
        // 原先靠覆写 isEnabled 让位是不成立的：Actions.maybeInvoke 上溯停在第一个
        // 注册了该 Intent 类型的层，与 enabled 无关，被让位的按键其实是被静默吞掉。
        // 见 [GamepadButtonForwardingAction] 类文档。
        GamepadButtonIntent: GamepadButtonForwardingAction(
          ancestorContext: context,
          handle: (GamepadButton button) {
            final GamepadButton prev = horizontal
                ? GamepadButton.dpadLeft
                : GamepadButton.dpadUp;
            final GamepadButton next = horizontal
                ? GamepadButton.dpadRight
                : GamepadButton.dpadDown;
            if (button == next) {
              _step(1);
              return true;
            }
            if (button == prev) {
              _step(-1);
              return true;
            }
            final VoidCallback? activate = widget.onActivate;
            if (button == GamepadButton.a && activate != null) {
              activate();
              return true;
            }
            return false;
          },
        ),
      },
      child: Shortcuts(
        // Android delivers the D-pad as arrow keys; mirror the along-axis step.
        shortcuts: <ShortcutActivator, Intent>{
          SingleActivator(
            horizontal
                ? LogicalKeyboardKey.arrowLeft
                : LogicalKeyboardKey.arrowUp,
          ): const _NavStepIntent(
            -1,
          ),
          SingleActivator(
            horizontal
                ? LogicalKeyboardKey.arrowRight
                : LogicalKeyboardKey.arrowDown,
          ): const _NavStepIntent(
            1,
          ),
        },
        child: Actions(
          actions: <Type, Action<Intent>>{
            _NavStepIntent: CallbackAction<_NavStepIntent>(
              onInvoke: (_NavStepIntent intent) {
                _step(intent.delta);
                return null;
              },
            ),
            if (widget.onActivate case final VoidCallback activate)
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (ActivateIntent intent) {
                  activate();
                  return null;
                },
              ),
          },
          child: FushiFocusTarget(
            id: _focusId,
            child: ExcludeFocus(child: widget.child),
          ),
        ),
      ),
    );
  }
}

class _NavStepIntent extends Intent {
  const _NavStepIntent(this.delta);
  final int delta;
}

PreferredSizeWidget adaptiveAppBar({
  required BuildContext context,
  Widget? leading,
  Widget? title,
  List<Widget>? actions,
  double? titleSpacing,
  PreferredSizeWidget? bottom,
}) {
  // [FushiAppBar] 自己按设计系统分派：Apple 26 顶栏（透明底、圆形玻璃返回钮、
  // actions 收进一枚玻璃胶囊）/ MD3（统一的 arrow_back 返回键与顶栏主题）。
  return FushiAppBar(
    leading: leading,
    title: title,
    actions: actions,
    titleSpacing: titleSpacing,
    bottom: bottom,
  );
}
