import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show SliverConstraints;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show pageTitleStyleOf;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiTopFadeScrim, kFushiTopFadeExtent, kFushiTopScrimOverlayOpacity;
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiShellHeaderActions, fushiHeaderTitleFloor;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_page_masthead.dart'
    show
        FushiMastheadActionGroup,
        FushiMastheadRole,
        FushiMastheadScope,
        fushiMastheadCompact,
        fushiMastheadTitleStyle,
        fushiPageTitleTextStyle,
        kFushiMastheadActionExtent;
import 'package:fushi/src/utils/components/fushi_segment_widths.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_bar_cluster.dart'
    show FushiAppleGlassBarButton, fushiAppleBarCapsuleExtent;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_scroll_chrome.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart'
    show FushiAppleFloatingSurface;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show fushiAppleUsesMacMetrics;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassAppBar;

// 顶栏族（AppBar / SliverAppBar / TabBar）的「设计系统分派」包装：构造参数与
// Material 原控件逐个同名同型，调用点只改类名。MD3 下原样构造原控件；玻璃下
// 是 Apple 26 的导航栏形态：
// - AppBar / SliverAppBar：仍是框架 AppBar（标题、bottom、系统状态栏样式、
//   返回键行为全不变），但背景透明、无阴影无底线——顶栏不是一整块玻璃，
//   玻璃只给栏上的控件：返回 / 关闭 / 抽屉键是一枚圆形玻璃钮，actions 收进
//   一枚玻璃胶囊（iOS 26 UIBarButtonItemGroup / messages 演示的 Edit 胶囊）。
//   标题桌面 20 bold 靠前、移动 17 semibold 居中（UINavigationBar 内联标题）。
// - TabBar：iOS 26 分段控件——中性填充的胶囊轨道，选中段是一枚白（深色下
//   浅灰）玻璃滑块，与 TabController 双向同步，Enter / 手柄 A 选中，方向键在
//   页签间移动焦点。

/// 栏上玻璃控件里的图标字号（SF Symbols 在 44 圆钮 / 胶囊里实测 ≈ 19–20）。
const double _kGlassBarIconSize = 20;

/// 玻璃顶栏 leading 槽的宽：玻璃圆钮 + 离屏幕边距（iOS 16 / macOS 12）。
double _glassLeadingWidth(BuildContext context) =>
    fushiAppleBarButtonExtent(context) + _appleBarSideInset(context);

/// 玻璃顶栏上的一枚圆形玻璃钮（返回键 / 单个导航钮）：库的独立 bar button
/// （[FushiAppleBarCircle]）。里面的 [FushiIconButtonControl] 自己处理点击、
/// 焦点、Enter 与语义，玻璃只画底。[alignment] 让 leading 槽里的圆钮贴着离屏幕
/// 边的位置，而不是在槽里居中。
Widget _glassCircle(
  BuildContext context,
  Widget child, {
  AlignmentGeometry alignment = Alignment.center,
}) {
  // 宽松约束（[FushiPageHeader] 的 NavigationToolbar 给 leading 的是整行松
  // 约束）下按自身尺寸收紧，不撑满整行把按钮挤到正中；AppBar leading 槽是
  // 紧约束，两个因子不生效，[alignment] 照旧定位。
  return Align(
    alignment: alignment,
    widthFactor: 1,
    heightFactor: 1,
    child: FushiAppleBarCircle(child: child),
  );
}

/// Apple 导航栏 bar button 的直径 / 胶囊高：窄窗（手机）44、宽窗（桌面工具栏）
/// 36，与库页动作胶囊（[fushiAppleBarCapsuleExtent]）同一判据。
double fushiAppleBarButtonExtent(BuildContext context) =>
    fushiAppleBarCapsuleExtent(context, compact: fushiMastheadCompact(context));

/// 导航栏两端离屏幕边的距离（iOS 导航栏 16、macOS 工具栏 12）。
double _appleBarSideInset(BuildContext context) =>
    fushiMastheadCompact(context) ? 16 : 12 * fushiAppleMacScale(context);

/// iOS 27 / macOS 27 的独立 bar button：一枚自己的玻璃圆
/// （liquid_glass_widgets 的 separate 玻璃钮，经 [FushiAppleGlassBarButton]
/// 渲染，与 `GlassAppBar.pinned` 的返回键同一形态）。玻璃随画质档位；实色档
/// （[glassMaterialOf] == off：系统降低透明度 / 增强对比度 / 墨水屏 / 用户选
/// 实色）退回同形状的系统材质实色圆（[FushiAppleFloatingSurface]），无模糊无
/// 着色器。[child] 自己处理点击 / 焦点 / 语义。
class FushiAppleBarCircle extends StatelessWidget {
  const FushiAppleBarCircle({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final double extent = fushiAppleBarButtonExtent(context);
    final Widget content = SizedBox.square(
      dimension: extent,
      child: IconTheme.merge(
        data: IconThemeData(
          size: extent >= 44 ? _kGlassBarIconSize : 17,
          color: appleColorsOf(context).label,
        ),
        child: Center(child: child),
      ),
    );
    if (glassMaterialOf(context) == FushiGlassMaterial.off) {
      return FushiAppleFloatingSurface(
        shape: const CircleBorder(),
        child: content,
      );
    }
    return FushiAppleGlassBarButton(extent: extent, child: content);
  }
}

/// Apple 导航栏的动作组：相邻动作平铺进一枚库的共享玻璃胶囊
/// （[FushiShellHeaderActions] 在页头大字主位下走 `FushiAppleBarCluster`：
/// [GlassBarItemBackground.shared]），放不下按优先级收进横向「⋯」——与库页导航栏
/// 同一套判据与渲染。[budget] 是这组动作最多能占的宽。
class _AppleBarActions extends StatelessWidget {
  const _AppleBarActions({required this.actions, required this.budget});

  final List<Widget> actions;
  final double budget;

  @override
  Widget build(BuildContext context) {
    // 调用方为旧行手写的间隔（无子 SizedBox）去掉：胶囊里每颗钮自带点按区。
    final List<Widget> items = <Widget>[
      for (final Widget action in actions)
        if (!(action is SizedBox && action.child == null)) action,
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: math.max(0, budget)),
      child: FushiMastheadScope(
        role: FushiMastheadRole.primary,
        child: FushiShellHeaderActions(actions: items),
      ),
    );
  }
}

/// Apple 导航栏动作组的宽度预算：[barWidth] 是整条栏的宽。标题居中时两侧等宽
/// 让位（[GlassAppBar] 的居中标题按两侧较宽者对称收窄），留出标题保底宽
/// （[fushiHeaderTitleFloor]）；靠前标题时扣掉 leading 与标题保底宽。
double _appleActionsBudget(
  BuildContext context, {
  required double barWidth,
  required bool hasLeading,
  required bool hasTitle,
  required bool centerTitle,
}) {
  final double width = barWidth.isFinite
      ? barWidth
      : MediaQuery.sizeOf(context).width;
  final double available = width - _appleBarSideInset(context) * 2;
  final double floor = hasTitle ? fushiHeaderTitleFloor(context, width) : 0;
  if (hasTitle && centerTitle) {
    return math.max(0, (available - floor) / 2 - 8);
  }
  final double leading = hasLeading ? fushiAppleBarButtonExtent(context) : 0;
  return math.max(0, available - leading - floor - 16);
}

/// macOS 档用 macOS 26 的窗口标题字阶，iOS 档用 iOS 的内联导航栏标题 / 大标题。
/// 判据是 Apple 设计系统的唯一档位判据 [fushiAppleUsesMacMetrics]（桌面平台
/// 且窗宽 ≥ 600）。原来只看主题平台：Windows / Linux 窄窗明明是 iOS 档（栏钮
/// 44、搜索胶囊、iOS 列表），大标题却按 macOS 排成 26 号 / 行高 44，比参照
/// iPhone 的 34 号大标题小一大截（用户 2026-11-24「标题栏是不是可以做大」）。
bool _isDesktopBar(BuildContext context) => fushiAppleUsesMacMetrics(context);

/// 玻璃顶栏的默认标题字阶：iOS 导航栏 17 / macOS 工具栏 15 semibold，与
/// [fushiAppleInlineTitleStyle] 同一出厂字阶；它是页面的顶部标题，叠上用户的
/// 页面标题样式（拍板台 DN2p82rNPg，[fushiPageTitleTextStyle]）。
TextStyle _glassTitleStyle(BuildContext context) =>
    fushiPageTitleTextStyle(context, fushiAppleInlineTitleStyle(context));

/// MD3 顶栏（[AppBar] / 小号 [SliverAppBar]）的默认标题字阶：M3 出厂的
/// titleLarge，叠上用户的页面标题样式（拍板台 DN2p82rNPg）。不进主题的
/// `appBarTheme.titleTextStyle`：那会盖掉 medium / large 展开态大标题（BUG-3039）。
TextStyle _md3BarTitleStyle(BuildContext context) => fushiPageTitleTextStyle(
  context,
  Theme.of(context).textTheme.titleLarge ?? const TextStyle(),
);

/// Apple 悬浮栏的内联标题（iOS 26 / macOS 26 导航栏不把标题装进玻璃）：
/// 移动 17 / 桌面 15 semibold、label 色。悬浮顶栏与库页浮动行共用。
TextStyle fushiAppleInlineTitleStyle(BuildContext context) {
  return (Theme.of(context).textTheme.titleMedium ?? const TextStyle())
      .copyWith(
        color: appleColorsOf(context).label,
        fontSize: fushiAppleCompact(context)
            ? 15 * fushiAppleMacScale(context)
            : 17,
        fontWeight: FontWeight.w600,
      );
}

/// [fushiAppleInlineTitleStyle] 的副标题：移动 12 / 桌面 11、secondaryLabel。
TextStyle fushiAppleInlineSubtitleStyle(BuildContext context) {
  return (Theme.of(context).textTheme.labelSmall ?? const TextStyle()).copyWith(
    color: appleColorsOf(context).secondaryLabel,
    fontSize: fushiAppleCompact(context)
        ? 11 * fushiAppleMacScale(context)
        : 12,
  );
}

/// 可点的 Apple 内联标题按下高亮的圆角（与 iOS 导航栏标题菜单同口径）。
const BorderRadius kFushiAppleInlineTitleRadius = BorderRadius.all(
  Radius.circular(10),
);

/// 与框架 AppBar 同一判据推出隐含 leading（抽屉键 / 关闭键 / 返回键），
/// 但渲染成圆形玻璃钮（SF 风格图标）。推不出时返回 null（交回 AppBar，它同样
/// 推不出）。
Widget? _impliedGlassLeading(BuildContext context) {
  final ScaffoldState? scaffold = Scaffold.maybeOf(context);
  final ModalRoute<dynamic>? parentRoute = ModalRoute.of(context);
  final MaterialLocalizations l10n = MaterialLocalizations.of(context);
  final Color fg = appleColorsOf(context).label;
  if (scaffold?.hasDrawer ?? false) {
    return _glassCircle(
      context,
      alignment: AlignmentDirectional.centerEnd,
      FushiIconButtonControl(
        icon: FushiIcon(CupertinoIcons.line_horizontal_3, color: fg, size: 20),
        tooltip: l10n.openAppDrawerTooltip,
        onPressed: () => Scaffold.of(context).openDrawer(),
      ),
    );
  }
  if (parentRoute?.impliesAppBarDismissal ?? false) {
    final bool useCloseButton =
        parentRoute is PageRoute<dynamic> && parentRoute.fullscreenDialog;
    return _glassCircle(
      context,
      alignment: AlignmentDirectional.centerEnd,
      FushiIconButtonControl(
        icon: FushiIcon(
          useCloseButton ? CupertinoIcons.xmark : CupertinoIcons.chevron_back,
          color: fg,
          size: useCloseButton ? 18 : 22,
        ),
        tooltip: useCloseButton
            ? l10n.closeButtonTooltip
            : l10n.backButtonTooltip,
        onPressed: () => Navigator.maybePop(context),
      ),
    );
  }
  return null;
}

Widget? _glassLeading(
  BuildContext context, {
  required Widget? leading,
  required bool automaticallyImplyLeading,
}) {
  if (leading != null) {
    // 调用方给的图标按钮 / 返回 / 关闭键同样落进圆形玻璃底；其它 leading
    // （头像、品牌位……）原样交给 AppBar。
    if (leading is FushiIconButtonControl ||
        leading is IconButton ||
        leading is BackButton ||
        leading is CloseButton) {
      return _glassCircle(
        context,
        leading,
        alignment: AlignmentDirectional.centerEnd,
      );
    }
    return leading;
  }
  if (!automaticallyImplyLeading) return null;
  return _impliedGlassLeading(context);
}

/// 调用方的 actions（空时按 endDrawer 推出侧栏键），未包装。
List<Widget> _resolveGlassActions(
  BuildContext context, {
  required List<Widget>? actions,
  required bool automaticallyImplyActions,
}) {
  List<Widget>? resolved = actions;
  if ((resolved == null || resolved.isEmpty) &&
      automaticallyImplyActions &&
      (Scaffold.maybeOf(context)?.hasEndDrawer ?? false)) {
    resolved = <Widget>[
      FushiIconButtonControl(
        icon: const FushiIcon(CupertinoIcons.sidebar_right, size: 20),
        tooltip: MaterialLocalizations.of(context).openAppDrawerTooltip,
        onPressed: () => Scaffold.of(context).openEndDrawer(),
      ),
    ];
  }
  return resolved ?? const <Widget>[];
}

/// AppBar / SliverAppBar actions 槽里的 Apple 动作组（单个子组件：一枚共享
/// 玻璃胶囊，放不下收「⋯」），离屏幕边 [_appleBarSideInset]。
List<Widget>? _glassActions(
  BuildContext context, {
  required List<Widget>? actions,
  required bool automaticallyImplyActions,
  required double budget,
}) {
  final List<Widget> resolved = _resolveGlassActions(
    context,
    actions: actions,
    automaticallyImplyActions: automaticallyImplyActions,
  );
  if (resolved.isEmpty) return null;
  return <Widget>[
    Center(
      child: Padding(
        padding: EdgeInsetsDirectional.only(end: _appleBarSideInset(context)),
        child: _AppleBarActions(actions: resolved, budget: budget),
      ),
    ),
  ];
}

/// 返回键图标统一：MD3 一律 Material 的 `arrow_back`（框架在 iOS / macOS 上
/// 默认给 `arrow_back_ios`，与其余平台不一致）；Apple 下调用方给的
/// [BackButton] 也画成 SF 风格的 chevron（它落在圆形玻璃钮里）。
class _BackIconTheme extends StatelessWidget {
  const _BackIconTheme({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bool glass = isGlassDesign(context);
    final ActionIconThemeData base =
        ActionIconTheme.of(context) ?? const ActionIconThemeData();
    return ActionIconTheme(
      data: base.copyWith(
        backButtonIconBuilder: (BuildContext context) => glass
            ? const FushiIcon(CupertinoIcons.chevron_back, size: 22)
            : const Icon(FushiIcons.back),
      ),
      child: child,
    );
  }
}

/// Apple 26 的 scroll edge effect（顶栏版）：内容滚到顶栏下面之后，顶栏下沿
/// 往内容里延伸一段 soft 渐隐 + 渐进模糊（[FushiAppleScrollEdge]），内容是
/// 「化进」栏里而不是被一刀切掉。是否滚到栏下用与框架 AppBar 同一个判据
/// （Scaffold 的 [ScrollNotificationObserver] + [notificationPredicate]）。
/// 边缘带画在栏的盒子外面（Stack 不裁剪），Scaffold 先画 body 后画 appBar，
/// 所以它正好盖在正文顶部；不参与命中测试。[enabled] 为 false（MD3）时只是
/// 一层透传的 Stack。
///
/// （曾经 MD3 下还把「滚到内容上面后的顶栏底色」上报给桌面自绘标题栏，让
/// 两条栏同色。2026-10-06 起标题栏浮在页面上、本身透明，顶栏经 MediaQuery
/// 顶部 padding 自己铺到标题栏底下，颜色天然连续；再上报反而会把标题栏切进
/// 「沉浸页」排法、整页随滚动上下跳 32 px，所以拿掉了。）
class _AppleBarScrollEdge extends StatefulWidget {
  const _AppleBarScrollEdge({
    required this.enabled,
    required this.notificationPredicate,
    required this.child,
  });

  final bool enabled;
  final ScrollNotificationPredicate notificationPredicate;
  final Widget child;

  @override
  State<_AppleBarScrollEdge> createState() => _AppleBarScrollEdgeState();
}

class _AppleBarScrollEdgeState extends State<_AppleBarScrollEdge> {
  ScrollNotificationObserverState? _observer;
  bool _scrolledUnder = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _observer?.removeListener(_handleScroll);
    _observer = ScrollNotificationObserver.maybeOf(context);
    _observer?.addListener(_handleScroll);
  }

  @override
  void dispose() {
    _observer?.removeListener(_handleScroll);
    _observer = null;
    super.dispose();
  }

  void _handleScroll(ScrollNotification notification) {
    if (!widget.enabled) return;
    if (notification is! ScrollUpdateNotification ||
        !widget.notificationPredicate(notification)) {
      return;
    }
    final ScrollMetrics metrics = notification.metrics;
    final bool under = switch (metrics.axisDirection) {
      AxisDirection.up => metrics.extentAfter > 0,
      AxisDirection.down => metrics.extentBefore > 0,
      AxisDirection.left || AxisDirection.right => _scrolledUnder,
    };
    if (under != _scrolledUnder && mounted) {
      setState(() => _scrolledUnder = under);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.passthrough,
      children: <Widget>[
        // 画在顶栏**之下**：iOS 27 的 scroll edge 底（[FushiAppleScrollEdgeBackdrop]：
        // 模糊 + 压暗 / 提亮，下沿一条发丝线）从窗口顶一直铺到栏下沿。正文铺
        // 到透明顶栏下面（extendBodyBehindAppBar，如作品详情 hero）时盖住滚进
        // 栏区的内容；正文排在栏下面的页面栏区本来就是页面底色，只多出下沿
        // 发丝线。内容没滚到栏下时不画。
        if (widget.enabled)
          Positioned.fill(
            child: FushiAppleSoftScrollEdge(
              visible: _scrolledUnder,
              fill: true,
            ),
          ),
        widget.child,
      ],
    );
  }
}

/// iOS 27 / macOS 27 导航栏的 scroll edge 底（所有者 2026-11-24 对照 iOS 27
/// 图书深色截图定版）：内容滚到栏下面时，从窗口顶（含状态栏 / 桌面窗口按钮
/// 行）到栏下沿是**一整块**模糊 + 压暗（浅色下提亮）的底，下沿较利落、带一条
/// 极淡的发丝线，再往下只有一小段渐隐。
///
/// 画质档位（只认 [glassMaterialOf]）：
/// - 实色档（[FushiGlassMaterial.off]，含降低透明度 / 增强对比度 / 墨水屏）：
///   不模糊，不透明的页面底色（systemBackground）+ 发丝线；
/// - minimal → standard → premium：模糊逐档加重、底色逐档更透。
///
/// [height] 是底的高（从调用方坐标的 0 到发丝线；发丝线画在盒内最下一个物理
/// 像素），[progress] 0…1 是淡入进度（0 不画）。不接指针、不参与语义。
class FushiAppleScrollEdgeBackdrop extends StatelessWidget {
  const FushiAppleScrollEdgeBackdrop({
    required this.height,
    required this.progress,
    this.color,
    super.key,
  });

  final double height;
  final double progress;

  /// 底色；默认页面底色（[fushiAppleScrollEdgeColor]）。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final double p = progress.clamp(0.0, 1.0);
    if (p <= 0) return SizedBox(height: height);
    final Color base = (color ?? fushiAppleScrollEdgeColor(context)).withValues(
      alpha: 1,
    );
    final FushiAppleColors apple = appleColorsOf(context);
    final (double sigma, double alpha) = switch (glassMaterialOf(context)) {
      FushiGlassMaterial.off => (0.0, 1.0),
      FushiGlassMaterial.minimal => (12.0, 0.9),
      FushiGlassMaterial.standard => (20.0, 0.8),
      FushiGlassMaterial.premium => (30.0, 0.7),
    };
    final double hairline = 1 / MediaQuery.devicePixelRatioOf(context);
    Widget fill = ColoredBox(color: base.withValues(alpha: alpha * p));
    if (sigma > 0) {
      fill = ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: sigma * p, sigmaY: sigma * p),
          child: fill,
        ),
      );
    }
    return IgnorePointer(
      child: SizedBox(
        height: height,
        child: Stack(
          clipBehavior: Clip.none,
          fit: StackFit.expand,
          children: <Widget>[
            if (height > 0) fill,
            Positioned(
              left: 0,
              right: 0,
              top: math.max(0, height - hairline),
              height: hairline,
              child: ColoredBox(
                color: apple.separator.withValues(alpha: apple.separator.a * p),
              ),
            ),
            // 下沿外一小段渐隐（实色档同样有：内容不在发丝线处被一刀切）。
            Positioned(
              left: 0,
              right: 0,
              top: height,
              height: kFushiAppleScrollEdgeTail,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      base.withValues(alpha: 0.35 * alpha * p),
                      base.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// [FushiAppleScrollEdgeBackdrop] 发丝线下面那一小段渐隐的高。
const double kFushiAppleScrollEdgeTail = 8;

/// [FushiAppleScrollEdgeBackdrop] 的开关形态：[visible] 切换时按
/// [FushiMotion.short] 淡入淡出。底高 [solidExtent]（0 = 只有发丝线与下沿渐隐，
/// 用于栏本身就是实底、内容在栏下沿被裁的页面）；[fill] 为 true 时铺满父级给的
/// 高（栏背后整块）。
class FushiAppleSoftScrollEdge extends StatelessWidget {
  const FushiAppleSoftScrollEdge({
    required this.visible,
    this.solidExtent = 0,
    this.fill = false,
    this.color,
    super.key,
  });

  final bool visible;
  final double solidExtent;
  final bool fill;

  /// 底色；默认页面底色（[fushiAppleScrollEdgeColor]）。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: visible ? 1 : 0),
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      builder: (BuildContext context, double p, Widget? _) => fill
          ? LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) =>
                  FushiAppleScrollEdgeBackdrop(
                    height: constraints.maxHeight,
                    progress: p,
                    color: color,
                  ),
            )
          : Align(
              alignment: Alignment.topCenter,
              heightFactor: 1,
              child: FushiAppleScrollEdgeBackdrop(
                height: solidExtent,
                progress: p,
                color: color,
              ),
            ),
    );
  }
}

/// iOS 27 / macOS 27 导航栏（Apple 设计系统的二级页顶栏）：直接用库的
/// [GlassAppBar]——栏本身透明、不画底色，标题是不进玻璃的纯文字（手机 17 /
/// 桌面 15 semibold，手机居中、桌面靠前），返回 / 关闭 / 抽屉键是一枚独立玻璃
/// 圆钮（[FushiAppleBarCircle]，`separate`），动作平铺进一枚共享玻璃胶囊
/// （`shared`），放不下按优先级收进横向「⋯」。玻璃随画质档位，实色档是实色面。
///
/// 桌面的窗口标题栏（红绿灯 / 窗口按钮）单独占最上面一行，经 MediaQuery 顶部
/// padding 让位；本栏的 SafeArea 把工具栏排在它下面，不与窗口按钮同一行。
///
/// 大标题收起时的居中小标题：调用方把淡入包在 [title] 外面传进来即可，本组件
/// 只负责字阶。
class FushiAppleNavBar extends StatelessWidget implements PreferredSizeWidget {
  const FushiAppleNavBar({
    super.key,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.title,
    this.actions,
    this.automaticallyImplyActions = true,
    this.centerTitle,
    this.titleTextStyle,
    this.bottom,
    this.toolbarHeight,
    this.primary = true,
  });

  final Widget? leading;
  final bool automaticallyImplyLeading;
  final Widget? title;
  final List<Widget>? actions;
  final bool automaticallyImplyActions;

  /// null = 手机居中、桌面靠前。
  final bool? centerTitle;
  final TextStyle? titleTextStyle;
  final PreferredSizeWidget? bottom;

  /// 工具栏行高；null 取 [kToolbarHeight]（与 Material AppBar 同高，Scaffold
  /// 的让位、调用方读的 [preferredSize] 都不变；玻璃钮在行里垂直居中）。
  final double? toolbarHeight;

  /// false = 不让位状态栏 / 窗口标题栏（不在页面顶端的栏）。
  final bool primary;

  @override
  Size get preferredSize => Size.fromHeight(
    (toolbarHeight ?? kToolbarHeight) + (bottom?.preferredSize.height ?? 0),
  );

  @override
  Widget build(BuildContext context) {
    final bool center = centerTitle ?? !_isDesktopBar(context);
    final Widget? resolvedLeading = _glassLeading(
      context,
      leading: leading,
      automaticallyImplyLeading: automaticallyImplyLeading,
    );
    final List<Widget> resolvedActions = _resolveGlassActions(
      context,
      actions: actions,
      automaticallyImplyActions: automaticallyImplyActions,
    );
    final Widget? currentTitle = title;
    final Widget? styledTitle = currentTitle == null
        ? null
        : DefaultTextStyle.merge(
            style: titleTextStyle ?? _glassTitleStyle(context),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            child: currentTitle,
          );
    Widget bar = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) =>
          GlassAppBar(
            leading: resolvedLeading,
            title: styledTitle,
            actions: resolvedActions.isEmpty
                ? null
                : <Widget>[
                    _AppleBarActions(
                      actions: resolvedActions,
                      budget: _appleActionsBudget(
                        context,
                        barWidth: constraints.maxWidth,
                        hasLeading: resolvedLeading != null,
                        hasTitle: styledTitle != null,
                        centerTitle: center,
                      ),
                    ),
                  ],
            centerTitle: center,
            toolbarHeight: toolbarHeight ?? kToolbarHeight,
            padding: EdgeInsets.symmetric(
              horizontal: _appleBarSideInset(context),
            ),
            bottom: bottom,
          ),
    );
    if (!primary) {
      bar = MediaQuery.removePadding(
        context: context,
        removeTop: true,
        child: bar,
      );
    }
    // 栏上的 Material 按钮（IconButton / InkWell）要有 Material 祖先；栏本身
    // 透明，不画任何底。
    return Material(type: MaterialType.transparency, child: bar);
  }
}

/// iOS 大标题（[FushiAppleLargeTitle]）占的那一行高：iOS 52（UINavigationBar
/// 大标题模式 96 − 内联 44）、桌面 44。
double fushiAppleLargeTitleBand(BuildContext context) => _isDesktopBar(context)
    ? _kAppleLargeTitleBandDesktop * fushiAppleMacScale(context)
    : _kAppleLargeTitleBand;

/// iOS 大标题行（`prefersLargeTitles`，与库 `GlassLargeTitle` 同字阶：iOS 34 /
/// 桌面 26 bold，靠前）：滚动时随内容上移收进导航栏、换成居中 17pt 小标题。
/// [badge] 是标题前的形状图标（设置分类图标等）。
class FushiAppleLargeTitle extends StatelessWidget {
  const FushiAppleLargeTitle({required this.title, this.badge, super.key});

  final String title;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final Widget? lead = badge;
    return Semantics(
      header: true,
      child: Row(
        children: <Widget>[
          if (lead != null) ...<Widget>[lead, const SizedBox(width: 10)],
          Expanded(
            child: Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: _glassLargeTitleStyle(context),
            ),
          ),
        ],
      ),
    );
  }
}

/// 大标题收起进度（0 = 大标题完全露出，1 = 已收进导航栏）对应的两段淡变：
/// 大标题在前六成淡出，栏里的小标题在后半段淡入（UIKit 的两段式交叉淡变，
/// 与库 `GlassAppBar` 的 largeTitleController 同一曲线）。
double fushiAppleLargeTitleOpacity(double progress) =>
    (1 - progress / 0.6).clamp(0.0, 1.0);

/// 见 [fushiAppleLargeTitleOpacity]：栏里的居中小标题。
double fushiAppleInlineTitleOpacity(double progress) =>
    FushiMotion.enter.transform(((progress - 0.5) / 0.5).clamp(0.0, 1.0));

/// [AppBar] 的设计系统分派版。[preferredSize] 与 AppBar 同一对象形态
/// （Scaffold 经 `AppBar.preferredHeightFor` 读主题 toolbarHeight 依赖它）。
class FushiAppBar extends StatelessWidget implements PreferredSizeWidget {
  const FushiAppBar({
    super.key,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.title,
    this.actions,
    this.automaticallyImplyActions = true,
    this.flexibleSpace,
    this.bottom,
    this.elevation,
    this.scrolledUnderElevation,
    this.notificationPredicate = defaultScrollNotificationPredicate,
    this.shadowColor,
    this.surfaceTintColor,
    this.shape,
    this.backgroundColor,
    this.foregroundColor,
    this.iconTheme,
    this.actionsIconTheme,
    this.primary = true,
    this.centerTitle,
    this.excludeHeaderSemantics = false,
    this.titleSpacing,
    this.toolbarOpacity = 1.0,
    this.bottomOpacity = 1.0,
    this.toolbarHeight,
    this.leadingWidth,
    this.toolbarTextStyle,
    this.titleTextStyle,
    this.systemOverlayStyle,
    this.forceMaterialTransparency = false,
    this.useDefaultSemanticsOrder = true,
    this.clipBehavior,
    this.actionsPadding,
    this.animateColor = false,
  });

  final Widget? leading;
  final bool automaticallyImplyLeading;
  final Widget? title;
  final List<Widget>? actions;
  final bool automaticallyImplyActions;
  final Widget? flexibleSpace;
  final PreferredSizeWidget? bottom;
  final double? elevation;
  final double? scrolledUnderElevation;
  final ScrollNotificationPredicate notificationPredicate;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final ShapeBorder? shape;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final IconThemeData? iconTheme;
  final IconThemeData? actionsIconTheme;
  final bool primary;
  final bool? centerTitle;
  final bool excludeHeaderSemantics;
  final double? titleSpacing;
  final double toolbarOpacity;
  final double bottomOpacity;
  final double? toolbarHeight;
  final double? leadingWidth;
  final TextStyle? toolbarTextStyle;
  final TextStyle? titleTextStyle;
  final SystemUiOverlayStyle? systemOverlayStyle;
  final bool forceMaterialTransparency;
  final bool useDefaultSemanticsOrder;
  final Clip? clipBehavior;
  final EdgeInsetsGeometry? actionsPadding;
  final bool animateColor;

  @override
  Size get preferredSize =>
      AppBar(toolbarHeight: toolbarHeight, bottom: bottom).preferredSize;

  /// Material（M3E）下是否画成悬浮页头行：调用方自带 [flexibleSpace]（hero
  /// 背景图等）时保留原形态——那种栏本身就是页面的一部分，不是工具栏。
  bool get _floatingMaterial => flexibleSpace == null;

  @override
  Widget build(BuildContext context) {
    final bool glass = isGlassDesign(context);
    // 墨水屏不走悬浮页头（滚动逐帧收缩 + 模糊底板在墨水屏上只会残影、拖慢
    // 刷新），与 FushiPageScaffold / FushiToolScaffold 在墨水屏下回落旧页头
    // 同一口径：画静态 AppBar。
    final bool floating = !glass && _floatingMaterial && !isEinkTheme(context);
    // 结构恒定：两套设计系统都包同一层返回键图标主题 + scroll edge 观察层 +
    // 悬浮收起层，只换参数。
    return _BackIconTheme(
      child: _AppleBarScrollEdge(
        enabled: glass,
        notificationPredicate: notificationPredicate,
        child: _M3eAppBarScrollAway(
          enabled: floating,
          notificationPredicate: notificationPredicate,
          builder:
              (
                FushiScrollAwayController chrome,
                ValueListenable<bool> scrolledUnder,
              ) => _buildBar(
                context,
                glass,
                floating ? chrome : null,
                scrolledUnder,
              ),
        ),
      ),
    );
  }

  Widget _buildBar(
    BuildContext context,
    bool glass,
    FushiScrollAwayController? floating,
    ValueListenable<bool> scrolledUnder,
  ) {
    if (floating != null) {
      return _buildFloating(context, scrolledUnder);
    }
    if (glass) return _buildApple(context);
    // 调用方给了前景色（压在封面 / 图片上的栏）时标题跟前景色走，不套页面标题色。
    final TextStyle? resolvedTitleStyle =
        titleTextStyle ??
        (foregroundColor == null ? _md3BarTitleStyle(context) : null);
    return AppBar(
      leading: leading,
      automaticallyImplyLeading: automaticallyImplyLeading,
      title: title,
      actions: actions,
      automaticallyImplyActions: automaticallyImplyActions,
      flexibleSpace: flexibleSpace,
      bottom: bottom,
      elevation: elevation,
      scrolledUnderElevation: scrolledUnderElevation,
      notificationPredicate: notificationPredicate,
      shadowColor: shadowColor,
      surfaceTintColor: surfaceTintColor,
      shape: shape,
      backgroundColor: backgroundColor,
      foregroundColor: foregroundColor,
      iconTheme: iconTheme,
      actionsIconTheme: actionsIconTheme,
      primary: primary,
      centerTitle: centerTitle,
      excludeHeaderSemantics: excludeHeaderSemantics,
      titleSpacing: titleSpacing,
      toolbarOpacity: toolbarOpacity,
      bottomOpacity: bottomOpacity,
      toolbarHeight: toolbarHeight,
      leadingWidth: leadingWidth,
      toolbarTextStyle: toolbarTextStyle,
      titleTextStyle: resolvedTitleStyle,
      systemOverlayStyle: systemOverlayStyle,
      forceMaterialTransparency: forceMaterialTransparency,
      useDefaultSemanticsOrder: useDefaultSemanticsOrder,
      clipBehavior: clipBehavior,
      actionsPadding: actionsPadding,
      animateColor: animateColor,
    );
  }

  /// Apple（Cupertino）= iOS 27 / macOS 27 导航栏（[FushiAppleNavBar]，库的
  /// [GlassAppBar] + 玻璃 bar button）。栏透明；自带 [flexibleSpace]（hero 背景
  /// 等）的调用方把它垫在栏下面。状态栏图标按主题明暗（与 M3 AppBar 透明底时
  /// 同一判据），调用方给了 [systemOverlayStyle] 用调用方的。
  Widget _buildApple(BuildContext context) {
    Widget bar = FushiAppleNavBar(
      leading: leading,
      automaticallyImplyLeading: automaticallyImplyLeading,
      title: title,
      actions: actions,
      automaticallyImplyActions: automaticallyImplyActions,
      centerTitle: centerTitle,
      titleTextStyle: titleTextStyle,
      bottom: bottom,
      toolbarHeight: toolbarHeight,
      primary: primary,
    );
    final IconThemeData? icons = iconTheme;
    final Color? fg = foregroundColor;
    if (icons != null || fg != null) {
      bar = IconTheme.merge(
        data: (icons ?? const IconThemeData()).copyWith(
          color: icons?.color ?? fg,
        ),
        child: bar,
      );
    }
    if (toolbarOpacity < 1) bar = Opacity(opacity: toolbarOpacity, child: bar);
    final Widget? space = flexibleSpace;
    if (space != null) {
      bar = Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          Positioned.fill(child: space),
          bar,
        ],
      );
    }
    final SystemUiOverlayStyle overlay =
        systemOverlayStyle ??
        AppBarTheme.of(context).systemOverlayStyle ??
        (Theme.of(context).brightness == Brightness.dark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark)
            .copyWith(statusBarColor: Colors.transparent);
    return AnnotatedRegion<SystemUiOverlayStyle>(value: overlay, child: bar);
  }

  /// M3E 悬浮顶栏 = 二级页的现行页头（2026-11-15 所有者「二级页还是胶囊」）：
  /// 与 `FushiMastheadScaffold` 同一行——返回键是页头大字口径的裸图标按钮
  /// （[FushiMastheadActionGroup]），页名是收起字号的页头大字（不装标题胶囊），
  /// 动作平铺成裸图标、放不下按优先级收进「⋯」（[FushiShellHeaderActions] 的
  /// 页头大字口径）。栏本身透明无阴影；内容滚到栏下时只靠共享渐隐遮罩保证
  /// 可读性。子组件原样挂进行里，key / 焦点 / 菜单锚点不变。
  ///
  /// 栏高仍是 AppBar 的 toolbarHeight（[preferredSize] 不变，Scaffold 让位不变），
  /// 页名取页头大字的收起字号，放得进 56 的工具栏。
  Widget _buildFloating(
    BuildContext context,
    ValueListenable<bool> scrolledUnder,
  ) {
    final Widget? resolvedLeading =
        leading ??
        (automaticallyImplyLeading ? _impliedM3eLeading(context) : null);
    List<Widget>? resolvedActions = actions;
    if ((resolvedActions == null || resolvedActions.isEmpty) &&
        automaticallyImplyActions &&
        (Scaffold.maybeOf(context)?.hasEndDrawer ?? false)) {
      resolvedActions = <Widget>[
        IconButton(
          icon: const Icon(FushiIcons.menu),
          tooltip: MaterialLocalizations.of(context).openAppDrawerTooltip,
          onPressed: () => Scaffold.of(context).openEndDrawer(),
        ),
      ];
    }
    // 调用方为旧胶囊行手写的间隔（无子 SizedBox）去掉：页头大字动作组给每项
    // 至少一颗按钮宽（[kFushiMastheadActionExtent]）并自带间隙，留着它们会各
    // 撑出一段 48 宽的空槽（标定对话框「采样 / 删除 / 应用 / 关闭」之间）。
    final List<Widget> finalActions = <Widget>[
      for (final Widget action in resolvedActions ?? const <Widget>[])
        if (!(action is SizedBox && action.child == null)) action,
    ];
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget? currentTitle = title;
    final Widget? titleBox = currentTitle == null
        ? null
        : _FushiMastheadBarTitle(
            style: titleTextStyle,
            header: !excludeHeaderSemantics,
            child: currentTitle,
          );
    final Widget row = Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double leadWidth = resolvedLeading == null
              ? 0
              : kFushiMastheadActionExtent + 14;
          final double budget = math.max(
            0,
            constraints.maxWidth -
                leadWidth -
                14 -
                fushiHeaderTitleFloor(context, constraints.maxWidth),
          );
          return Row(
            children: <Widget>[
              if (resolvedLeading != null) ...<Widget>[
                FushiMastheadActionGroup(items: <Widget>[resolvedLeading]),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Align(
                  alignment: centerTitle ?? false
                      ? Alignment.center
                      : AlignmentDirectional.centerStart,
                  child: titleBox ?? const SizedBox.shrink(),
                ),
              ),
              if (finalActions.isNotEmpty) ...<Widget>[
                const SizedBox(width: 14),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: budget),
                  child: FushiMastheadScope(
                    role: FushiMastheadRole.primary,
                    child: FushiShellHeaderActions(actions: finalActions),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
    final Widget bar = AppBar(
      automaticallyImplyLeading: false,
      title: row,
      automaticallyImplyActions: false,
      bottom: bottom,
      elevation: 0,
      scrolledUnderElevation: 0,
      notificationPredicate: notificationPredicate,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shape: shape,
      // 透明：页面底色直接透上来，栏上不垫任何胶囊。
      backgroundColor: backgroundColor ?? Colors.transparent,
      foregroundColor: foregroundColor,
      iconTheme: iconTheme,
      actionsIconTheme: actionsIconTheme,
      primary: primary,
      centerTitle: false,
      // 整行（返回 / 页名 / 动作）进了 title 槽：页名自己标 header 语义
      // （[_FushiMastheadBarTitle]），不让 AppBar 把整行标成标题。
      excludeHeaderSemantics: true,
      titleSpacing: 0,
      toolbarOpacity: toolbarOpacity,
      bottomOpacity: bottomOpacity,
      toolbarHeight: toolbarHeight,
      toolbarTextStyle: toolbarTextStyle,
      systemOverlayStyle: systemOverlayStyle,
      forceMaterialTransparency: forceMaterialTransparency,
      useDefaultSemanticsOrder: useDefaultSemanticsOrder,
      // 按钮的悬停 / 焦点高亮可能略出工具栏，栏本身透明无底，不裁。
      clipBehavior: clipBehavior ?? Clip.none,
      actionsPadding: actionsPadding,
      animateColor: animateColor,
    );
    // 内容滚离顶部后的顶部可读性遮罩：只用共享的 [FushiTopFadeScrim]（无硬边
    // 的平滑渐变），按正文与栏的几何关系分两种画法——
    //
    // - 正文在栏**下面**开始（普通 Scaffold）：正文视口顶边就是栏下沿，内容
    //   在这条线上被裁掉，线以上是不透明的页面底色。渐隐从栏下沿往下画、顶边
    //   不透明度 1（与线上的底色同色同值），切线被完全藏住。
    // - 正文**铺到栏底下**（[Scaffold.extendBodyBehindAppBar]，详情页 fanart
    //   背景一直铺到窗口顶）：内容从窗口顶端起就在栏后面滚。渐隐必须从栏的
    //   顶端开始、跨过整条栏连续降到 0——曾经仍从栏下沿起画（栏内透明），不
    //   透明度在下沿处从 0 跳到 0.92，滚动后集卡在栏下沿被一条水平硬边切开。
    //
    // 渐隐画在栏外（Stack 不裁）且画在栏**之下**，不占正文版面、不接指针。
    final ScaffoldState? scaffold = Scaffold.maybeOf(context);
    final bool bodyBehindBar = scaffold?.widget.extendBodyBehindAppBar ?? false;
    final Color? scaffoldColor = scaffold?.widget.backgroundColor;
    final Color? scrimColor = scaffoldColor != null && scaffoldColor.a >= 1
        ? scaffoldColor
        : null;
    Widget fadeIn(Widget scrim) => ValueListenableBuilder<bool>(
      valueListenable: scrolledUnder,
      builder: (BuildContext context, bool under, Widget? scrim) =>
          AnimatedOpacity(
            opacity: under ? 1 : 0,
            duration: fushiMotionDuration(context, FushiMotion.short),
            child: scrim,
          ),
      child: scrim,
    );
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.passthrough,
      children: <Widget>[
        if (bodyBehindBar)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            bottom: -kFushiTopFadeExtent,
            child: fadeIn(
              LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) =>
                    FushiTopFadeScrim(
                      solidHeight: 0,
                      fadeExtent: constraints.maxHeight,
                      topOpacity: kFushiTopScrimOverlayOpacity,
                      color: scrimColor,
                    ),
              ),
            ),
          ),
        if (!bodyBehindBar)
          Positioned(
            left: 0,
            right: 0,
            bottom: -kFushiTopFadeExtent,
            height: kFushiTopFadeExtent,
            child: fadeIn(
              FushiTopFadeScrim(
                solidHeight: 0,
                topOpacity: 1,
                color: scrimColor,
              ),
            ),
          ),
        // 栏（胶囊）排在两种遮罩之后：胶囊的悬浮投影（向下 3 + 模糊 8）落在
        // 栏下沿之外，正好压在栏下沿遮罩的不透明顶边上。遮罩若画在栏之上，
        // 一滚动就把投影在栏下沿齐刷刷盖掉，返回圆 / 标题胶囊 / 动作胶囊的下半
        // 圈像被切平、整宽一条直线。与库页
        // [FushiFloatingChromeOverlay]「遮罩在内容之上、chrome 之下」同一约定。
        bar,
      ],
    );
  }
}

/// [FushiAppBar] M3E 顶栏的页名：页头大字的收起字号（窄窗 28 / 宽窗 36，与
/// `FushiMastheadHeader` 收缩到底时同一字号），单行省略。调用方给的
/// [style] 叠在上面。字号随系统字体缩放，但封顶到放得进工具栏（
/// [kToolbarHeight]）的一行，不撑高、不溢出栏。
class _FushiMastheadBarTitle extends StatelessWidget {
  const _FushiMastheadBarTitle({
    required this.child,
    required this.header,
    this.style,
  });

  final Widget child;
  final bool header;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final bool compact = fushiMastheadCompact(context);
    // 与页头大字收起态同一字号，跟着用户的页面标题字号比例走（拍板台 DN2p82rNPg）。
    final double size = pageTitleStyleOf(context).scaleFont(compact ? 28 : 36);
    final TextStyle base = fushiMastheadTitleStyle(
      context,
      compact: compact,
    ).copyWith(fontSize: size, letterSpacing: -0.045 * size, height: 1.1);
    final TextStyle resolved = style == null ? base : base.merge(style);
    final double lineHeight =
        (resolved.fontSize ?? size) * (resolved.height ?? 1.1);
    return Semantics(
      header: header,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: math.max(1, kToolbarHeight / lineHeight),
        child: DefaultTextStyle.merge(
          style: resolved,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          child: child,
        ),
      ),
    );
  }
}

/// 与框架 AppBar 同一判据推出 M3E 悬浮顶栏的隐含 leading（抽屉键 / 关闭键 /
/// 返回键），裸图标按钮（现行页头不垫圆胶囊）。推不出时返回 null。
Widget? _impliedM3eLeading(BuildContext context) {
  final ScaffoldState? scaffold = Scaffold.maybeOf(context);
  final ModalRoute<dynamic>? parentRoute = ModalRoute.of(context);
  if (scaffold?.hasDrawer ?? false) {
    return IconButton(
      icon: const Icon(FushiIcons.menu),
      tooltip: MaterialLocalizations.of(context).openAppDrawerTooltip,
      onPressed: () => Scaffold.of(context).openDrawer(),
    );
  }
  if (parentRoute?.impliesAppBarDismissal ?? false) {
    final bool useCloseButton =
        parentRoute is PageRoute<dynamic> && parentRoute.fullscreenDialog;
    return useCloseButton ? const CloseButton() : const BackButton();
  }
  return null;
}

/// 悬浮顶栏的「随滚动收起」状态源：订阅 Scaffold 的
/// [ScrollNotificationObserver]（与框架 AppBar 判 scrolledUnder 同一来源），
/// 把用户滚动方向喂给 [FushiScrollAwayController]。[enabled] 为 false 时不喂
/// （Apple / 非悬浮形态），树结构不变。
class _M3eAppBarScrollAway extends StatefulWidget {
  const _M3eAppBarScrollAway({
    required this.enabled,
    required this.notificationPredicate,
    required this.builder,
  });

  final bool enabled;
  final ScrollNotificationPredicate notificationPredicate;
  final Widget Function(
    FushiScrollAwayController chrome,
    ValueListenable<bool> scrolledUnder,
  )
  builder;

  @override
  State<_M3eAppBarScrollAway> createState() => _M3eAppBarScrollAwayState();
}

class _M3eAppBarScrollAwayState extends State<_M3eAppBarScrollAway> {
  final FushiScrollAwayController _chrome = FushiScrollAwayController();

  /// 正文是否已滚离顶部（内容在栏底下）：驱动栏下沿的渐隐遮罩。
  final ValueNotifier<bool> _scrolledUnder = ValueNotifier<bool>(false);
  ScrollNotificationObserverState? _observer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _observer?.removeListener(_handle);
    _observer = ScrollNotificationObserver.maybeOf(context);
    _observer?.addListener(_handle);
  }

  void _handle(ScrollNotification notification) {
    if (!widget.enabled || !widget.notificationPredicate(notification)) return;
    _chrome.handleNotification(notification);
    // ScrollNotificationObserver 把视口尺寸变化（ScrollMetricsNotification）
    // 也转成 ScrollUpdateNotification 转发，这一支就够了。
    if (notification is ScrollUpdateNotification &&
        notification.metrics.axis == Axis.vertical) {
      _scrolledUnder.value = notification.metrics.extentBefore > 0;
    }
  }

  @override
  void dispose() {
    _observer?.removeListener(_handle);
    _observer = null;
    _chrome.dispose();
    _scrolledUnder.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_chrome, _scrolledUnder);
}

/// [SliverAppBar] 的变体：普通 / medium / large（M3 可收起的大标题栏）。
enum _FushiSliverAppBarVariant { small, medium, large }

/// [SliverAppBar] 的设计系统分派版（含 `.medium` / `.large`）。
///
/// - MD3：原样构造 [SliverAppBar] / [SliverAppBar.medium] /
///   [SliverAppBar.large]（M3 的 headlineSmall / headlineMedium 大标题随滚动
///   收进 22 号的小标题）。
/// - Apple 26：有标题、调用方没自带 flexibleSpace 时是 iOS 大标题导航栏——
///   大标题（iOS 34 / 桌面 26 bold，靠前）排在工具栏下面，随滚动被工具栏
///   「吃进去」并淡出，同时居中的 17 semibold 小标题淡入；栏钉住（floating
///   栏除外）。钉住后内容在栏下面滚，栏的下沿是一段 scroll edge 渐隐。
class FushiSliverAppBar extends StatelessWidget {
  const FushiSliverAppBar({
    super.key,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.title,
    this.actions,
    this.automaticallyImplyActions = true,
    this.flexibleSpace,
    this.bottom,
    this.elevation,
    this.scrolledUnderElevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.forceElevated = false,
    this.backgroundColor,
    this.foregroundColor,
    this.iconTheme,
    this.actionsIconTheme,
    this.primary = true,
    this.centerTitle,
    this.excludeHeaderSemantics = false,
    this.titleSpacing,
    this.collapsedHeight,
    this.expandedHeight,
    this.floating = false,
    this.pinned = false,
    this.snap = false,
    this.stretch = false,
    this.stretchTriggerOffset = 100.0,
    this.onStretchTrigger,
    this.shape,
    this.toolbarHeight = kToolbarHeight,
    this.leadingWidth,
    this.toolbarTextStyle,
    this.titleTextStyle,
    this.systemOverlayStyle,
    this.forceMaterialTransparency = false,
    this.useDefaultSemanticsOrder = true,
    this.clipBehavior,
    this.actionsPadding,
  }) : _variant = _FushiSliverAppBarVariant.small;

  /// [SliverAppBar.medium] 的分派版（默认钉住、工具栏 64）。
  const FushiSliverAppBar.medium({
    super.key,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.title,
    this.actions,
    this.automaticallyImplyActions = true,
    this.flexibleSpace,
    this.bottom,
    this.elevation,
    this.scrolledUnderElevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.forceElevated = false,
    this.backgroundColor,
    this.foregroundColor,
    this.iconTheme,
    this.actionsIconTheme,
    this.primary = true,
    this.centerTitle,
    this.excludeHeaderSemantics = false,
    this.titleSpacing,
    this.collapsedHeight,
    this.expandedHeight,
    this.floating = false,
    this.pinned = true,
    this.snap = false,
    this.stretch = false,
    this.stretchTriggerOffset = 100.0,
    this.onStretchTrigger,
    this.shape,
    this.toolbarHeight = 64,
    this.leadingWidth,
    this.toolbarTextStyle,
    this.titleTextStyle,
    this.systemOverlayStyle,
    this.forceMaterialTransparency = false,
    this.useDefaultSemanticsOrder = true,
    this.clipBehavior,
    this.actionsPadding,
  }) : _variant = _FushiSliverAppBarVariant.medium;

  /// [SliverAppBar.large] 的分派版（默认钉住、工具栏 64）。
  const FushiSliverAppBar.large({
    super.key,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.title,
    this.actions,
    this.automaticallyImplyActions = true,
    this.flexibleSpace,
    this.bottom,
    this.elevation,
    this.scrolledUnderElevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.forceElevated = false,
    this.backgroundColor,
    this.foregroundColor,
    this.iconTheme,
    this.actionsIconTheme,
    this.primary = true,
    this.centerTitle,
    this.excludeHeaderSemantics = false,
    this.titleSpacing,
    this.collapsedHeight,
    this.expandedHeight,
    this.floating = false,
    this.pinned = true,
    this.snap = false,
    this.stretch = false,
    this.stretchTriggerOffset = 100.0,
    this.onStretchTrigger,
    this.shape,
    this.toolbarHeight = 64,
    this.leadingWidth,
    this.toolbarTextStyle,
    this.titleTextStyle,
    this.systemOverlayStyle,
    this.forceMaterialTransparency = false,
    this.useDefaultSemanticsOrder = true,
    this.clipBehavior,
    this.actionsPadding,
  }) : _variant = _FushiSliverAppBarVariant.large;

  final Widget? leading;
  final bool automaticallyImplyLeading;
  final Widget? title;
  final List<Widget>? actions;
  final bool automaticallyImplyActions;
  final Widget? flexibleSpace;
  final PreferredSizeWidget? bottom;
  final double? elevation;
  final double? scrolledUnderElevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final bool forceElevated;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final IconThemeData? iconTheme;
  final IconThemeData? actionsIconTheme;
  final bool primary;
  final bool? centerTitle;
  final bool excludeHeaderSemantics;
  final double? titleSpacing;
  final double? collapsedHeight;
  final double? expandedHeight;
  final bool floating;
  final bool pinned;
  final bool snap;
  final bool stretch;
  final double stretchTriggerOffset;
  final AsyncCallback? onStretchTrigger;
  final ShapeBorder? shape;
  final double toolbarHeight;
  final double? leadingWidth;
  final TextStyle? toolbarTextStyle;
  final TextStyle? titleTextStyle;
  final SystemUiOverlayStyle? systemOverlayStyle;
  final bool forceMaterialTransparency;
  final bool useDefaultSemanticsOrder;
  final Clip? clipBehavior;
  final EdgeInsetsGeometry? actionsPadding;
  final _FushiSliverAppBarVariant _variant;

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      return _BackIconTheme(child: _material(context));
    }
    return _BackIconTheme(child: _glass(context));
  }

  SliverAppBar _material(BuildContext context) {
    switch (_variant) {
      case _FushiSliverAppBarVariant.small:
        return SliverAppBar(
          leading: leading,
          automaticallyImplyLeading: automaticallyImplyLeading,
          title: title,
          actions: actions,
          automaticallyImplyActions: automaticallyImplyActions,
          flexibleSpace: flexibleSpace,
          bottom: bottom,
          elevation: elevation,
          scrolledUnderElevation: scrolledUnderElevation,
          shadowColor: shadowColor,
          surfaceTintColor: surfaceTintColor,
          forceElevated: forceElevated,
          backgroundColor: backgroundColor,
          foregroundColor: foregroundColor,
          iconTheme: iconTheme,
          actionsIconTheme: actionsIconTheme,
          primary: primary,
          centerTitle: centerTitle,
          excludeHeaderSemantics: excludeHeaderSemantics,
          titleSpacing: titleSpacing,
          collapsedHeight: collapsedHeight,
          expandedHeight: expandedHeight,
          floating: floating,
          pinned: pinned,
          snap: snap,
          stretch: stretch,
          stretchTriggerOffset: stretchTriggerOffset,
          onStretchTrigger: onStretchTrigger,
          shape: shape,
          toolbarHeight: toolbarHeight,
          leadingWidth: leadingWidth,
          toolbarTextStyle: toolbarTextStyle,
          titleTextStyle:
              titleTextStyle ??
              (foregroundColor == null ? _md3BarTitleStyle(context) : null),
          systemOverlayStyle: systemOverlayStyle,
          forceMaterialTransparency: forceMaterialTransparency,
          useDefaultSemanticsOrder: useDefaultSemanticsOrder,
          clipBehavior: clipBehavior,
          actionsPadding: actionsPadding,
        );
      case _FushiSliverAppBarVariant.medium:
        return SliverAppBar.medium(
          leading: leading,
          automaticallyImplyLeading: automaticallyImplyLeading,
          title: title,
          actions: actions,
          automaticallyImplyActions: automaticallyImplyActions,
          flexibleSpace: flexibleSpace,
          bottom: bottom,
          elevation: elevation,
          scrolledUnderElevation: scrolledUnderElevation,
          shadowColor: shadowColor,
          surfaceTintColor: surfaceTintColor,
          forceElevated: forceElevated,
          backgroundColor: backgroundColor,
          foregroundColor: foregroundColor,
          iconTheme: iconTheme,
          actionsIconTheme: actionsIconTheme,
          primary: primary,
          centerTitle: centerTitle,
          excludeHeaderSemantics: excludeHeaderSemantics,
          titleSpacing: titleSpacing,
          collapsedHeight: collapsedHeight,
          expandedHeight: expandedHeight,
          floating: floating,
          pinned: pinned,
          snap: snap,
          stretch: stretch,
          stretchTriggerOffset: stretchTriggerOffset,
          onStretchTrigger: onStretchTrigger,
          shape: shape,
          toolbarHeight: toolbarHeight,
          leadingWidth: leadingWidth,
          toolbarTextStyle: toolbarTextStyle,
          titleTextStyle: titleTextStyle,
          systemOverlayStyle: systemOverlayStyle,
          forceMaterialTransparency: forceMaterialTransparency,
          useDefaultSemanticsOrder: useDefaultSemanticsOrder,
          clipBehavior: clipBehavior,
          actionsPadding: actionsPadding,
        );
      case _FushiSliverAppBarVariant.large:
        return SliverAppBar.large(
          leading: leading,
          automaticallyImplyLeading: automaticallyImplyLeading,
          title: title,
          actions: actions,
          automaticallyImplyActions: automaticallyImplyActions,
          flexibleSpace: flexibleSpace,
          bottom: bottom,
          elevation: elevation,
          scrolledUnderElevation: scrolledUnderElevation,
          shadowColor: shadowColor,
          surfaceTintColor: surfaceTintColor,
          forceElevated: forceElevated,
          backgroundColor: backgroundColor,
          foregroundColor: foregroundColor,
          iconTheme: iconTheme,
          actionsIconTheme: actionsIconTheme,
          primary: primary,
          centerTitle: centerTitle,
          excludeHeaderSemantics: excludeHeaderSemantics,
          titleSpacing: titleSpacing,
          collapsedHeight: collapsedHeight,
          expandedHeight: expandedHeight,
          floating: floating,
          pinned: pinned,
          snap: snap,
          stretch: stretch,
          stretchTriggerOffset: stretchTriggerOffset,
          onStretchTrigger: onStretchTrigger,
          shape: shape,
          toolbarHeight: toolbarHeight,
          leadingWidth: leadingWidth,
          toolbarTextStyle: toolbarTextStyle,
          titleTextStyle: titleTextStyle,
          systemOverlayStyle: systemOverlayStyle,
          forceMaterialTransparency: forceMaterialTransparency,
          useDefaultSemanticsOrder: useDefaultSemanticsOrder,
          clipBehavior: clipBehavior,
          actionsPadding: actionsPadding,
        );
    }
  }

  /// 自带 flexibleSpace（封面头图之类）的调用方有自己的设计，只换控件皮肤、
  /// 不接大标题与渐隐底。
  Widget _glass(BuildContext context) {
    // 动作组的宽度预算要整条栏的宽：AppBar 的 actions 行给子组件的是无界宽，
    // 从 sliver 的横轴宽算。
    return SliverLayoutBuilder(
      builder: (BuildContext context, SliverConstraints constraints) =>
          _glassBar(context, constraints.crossAxisExtent),
    );
  }

  Widget _glassBar(BuildContext context, double barWidth) {
    final bool desktop = _isDesktopBar(context);
    final bool ownBackdrop = flexibleSpace == null;
    final Widget? resolvedTitle = title;
    final bool largeTitle =
        ownBackdrop &&
        resolvedTitle != null &&
        (_variant != _FushiSliverAppBarVariant.small || expandedHeight == null);
    final double bottomHeight = bottom?.preferredSize.height ?? 0;
    final double band = fushiAppleLargeTitleBand(context);
    final Color pageColor = Theme.of(context).scaffoldBackgroundColor;
    final Widget? glassLeading = _glassLeading(
      context,
      leading: leading,
      automaticallyImplyLeading: automaticallyImplyLeading,
    );
    final bool center = largeTitle ? true : (centerTitle ?? !desktop);
    return SliverAppBar(
      leading: glassLeading,
      automaticallyImplyLeading: automaticallyImplyLeading,
      title: largeTitle
          ? _AppleCollapsedTitle(band: band, child: resolvedTitle)
          : resolvedTitle,
      actions: _glassActions(
        context,
        actions: actions,
        automaticallyImplyActions: automaticallyImplyActions,
        budget: _appleActionsBudget(
          context,
          barWidth: barWidth,
          hasLeading: glassLeading != null,
          hasTitle: resolvedTitle != null,
          centerTitle: center,
        ),
      ),
      automaticallyImplyActions: automaticallyImplyActions,
      flexibleSpace: ownBackdrop
          ? _AppleSliverBackdrop(
              color: pageColor,
              largeTitle: largeTitle ? resolvedTitle : null,
              largeTitleStyle: _glassLargeTitleStyle(context),
              band: band,
              bottomHeight: bottomHeight,
              horizontalPadding: desktop
                  ? 20 * fushiAppleMacScale(context)
                  : 16,
            )
          : flexibleSpace,
      bottom: bottom,
      elevation: 0,
      scrolledUnderElevation: 0,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      forceElevated: forceElevated,
      // 不是玻璃面。自绘底（[_AppleSliverBackdrop]）时栏本身透明——底与
      // 下沿渐隐由它画；调用方自带 flexibleSpace 时仍是页面实色底，钉住时
      // 滚上来的内容不会从标题底下透出来。
      backgroundColor: ownBackdrop ? Colors.transparent : pageColor,
      foregroundColor: foregroundColor,
      iconTheme: iconTheme,
      actionsIconTheme: actionsIconTheme,
      primary: primary,
      centerTitle: center,
      excludeHeaderSemantics: excludeHeaderSemantics,
      titleSpacing: titleSpacing,
      collapsedHeight: collapsedHeight,
      expandedHeight: largeTitle
          ? (expandedHeight ?? toolbarHeight + band + bottomHeight)
          : expandedHeight,
      floating: floating,
      // iOS 的大标题导航栏恒钉住；floating 栏保留调用方的行为。
      pinned: largeTitle && !floating ? true : pinned,
      snap: snap,
      stretch: stretch,
      stretchTriggerOffset: stretchTriggerOffset,
      onStretchTrigger: onStretchTrigger,
      shape: shape,
      toolbarHeight: toolbarHeight,
      leadingWidth: leadingWidth ?? _glassLeadingWidth(context),
      toolbarTextStyle: toolbarTextStyle,
      titleTextStyle:
          titleTextStyle ??
          (largeTitle
              ? _glassInlineTitleStyle(context)
              : _glassTitleStyle(context)),
      systemOverlayStyle: systemOverlayStyle,
      forceMaterialTransparency: forceMaterialTransparency,
      useDefaultSemanticsOrder: useDefaultSemanticsOrder,
      clipBehavior: clipBehavior,
      actionsPadding: actionsPadding,
    );
  }
}

/// iOS 大标题行占的高度（UINavigationBar 大标题模式 96 − 内联 44 = 52）；
/// macOS 26 的窗口大标题小一号。
const double _kAppleLargeTitleBand = 52;
const double _kAppleLargeTitleBandDesktop = 44;

/// 大标题字阶：iOS 34 bold、桌面 26 bold（label 色），叠上用户的页面标题样式
/// （字号比例 / 粗细 / 颜色，拍板台 DN2p82rNPg）。
TextStyle _glassLargeTitleStyle(BuildContext context) {
  final bool desktop = _isDesktopBar(context);
  return fushiPageTitleTextStyle(
    context,
    (Theme.of(context).textTheme.headlineMedium ?? const TextStyle()).copyWith(
      fontSize: desktop ? 26 * fushiAppleMacScale(context) : 34,
      fontWeight: FontWeight.w700,
      height: 1.2,
      letterSpacing: desktop ? 0 : 0.37,
    ),
  );
}

/// MD3 外壳大标题行的展开态字阶：headlineMedium 加粗，叠上用户的页面标题样式。
TextStyle _md3ShellLargeTitleStyle(BuildContext context, ThemeData theme) {
  return fushiPageTitleTextStyle(
    context,
    (theme.textTheme.headlineMedium ?? const TextStyle()).copyWith(
      fontWeight: FontWeight.w700,
    ),
  );
}

/// 大标题收起后的内联小标题：出厂 17 semibold、居中（两端一致），与大标题同一
/// 份用户页面标题样式（拍板台 DN2p82rNPg）：展开 / 收起一起缩，比例不变。
TextStyle _glassInlineTitleStyle(BuildContext context) {
  return fushiPageTitleTextStyle(
    context,
    (Theme.of(context).textTheme.titleMedium ?? const TextStyle()).copyWith(
      fontSize: 17,
      fontWeight: FontWeight.w600,
    ),
  );
}

/// 大标题行还露在外面的高度（0 = 完全收进工具栏）。读 SliverAppBar 提供的
/// [FlexibleSpaceBarSettings]；读不到（不在 SliverAppBar 里）当作已收起。
double _visibleLargeTitleBand(BuildContext context) {
  final FlexibleSpaceBarSettings? settings = context
      .dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>();
  if (settings == null) return 0;
  return math.max(0, settings.currentExtent - settings.minExtent);
}

/// 工具栏里的内联小标题：大标题还露着时隐藏，大标题快收进工具栏时淡入。
/// 纯由滚动位置驱动（不是定时动画），减弱动态效果下同样跟手。
class _AppleCollapsedTitle extends StatelessWidget {
  const _AppleCollapsedTitle({required this.band, required this.child});

  final double band;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final double visible = _visibleLargeTitleBand(context);
    final double opacity = (1 - visible / (band * 0.45)).clamp(0.0, 1.0);
    return ExcludeSemantics(
      excluding: opacity == 0,
      child: Opacity(opacity: opacity, child: child),
    );
  }
}

/// Apple 大标题 SliverAppBar 的底：页面实色 + 下沿 scroll edge 段（钉住后
/// 内容在栏下面滚时，这一段从实色渐隐成透明并叠渐进模糊），以及工具栏下面
/// 那行靠前的大标题——它随栏收起被工具栏「吃进去」（裁剪）并淡出。
class _AppleSliverBackdrop extends StatelessWidget {
  const _AppleSliverBackdrop({
    required this.color,
    required this.largeTitle,
    required this.largeTitleStyle,
    required this.band,
    required this.bottomHeight,
    required this.horizontalPadding,
  });

  final Color color;
  final Widget? largeTitle;
  final TextStyle largeTitleStyle;
  final double band;
  final double bottomHeight;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final FlexibleSpaceBarSettings? settings = context
        .dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>();
    final bool under = settings?.isScrolledUnder ?? false;
    final double visible = _visibleLargeTitleBand(context);
    final double titleOpacity = ((visible - band * 0.35) / (band * 0.5)).clamp(
      0.0,
      1.0,
    );
    final Widget? title = largeTitle;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // 停在顶部：栏区是页面实底；钉住后内容在栏下面滚：实底淡出，换成
        // iOS 27 scroll edge 底（模糊 + 压暗、下沿发丝线）。
        AnimatedOpacity(
          opacity: under ? 0 : 1,
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          child: ColoredBox(color: color),
        ),
        FushiAppleSoftScrollEdge(visible: under, color: color, fill: true),
        if (title != null && settings != null)
          Positioned(
            left: horizontalPadding,
            right: horizontalPadding,
            top: settings.minExtent - bottomHeight,
            bottom: bottomHeight,
            child: ClipRect(
              child: OverflowBox(
                alignment: AlignmentDirectional.bottomStart,
                minHeight: 0,
                maxHeight: double.infinity,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ExcludeSemantics(
                    excluding: titleOpacity == 0,
                    child: Opacity(
                      opacity: titleOpacity,
                      child: DefaultTextStyle(
                        style: largeTitleStyle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        child: Semantics(header: true, child: title),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 本页该不该画隐含返回键：与 [AppBar] 同一判据，看**本页所在路由**
/// （[ModalRoute.impliesAppBarDismissal]：下面还有路由，或登记了本地历史）。
///
/// 不能用 `Navigator.canPop()`：它问的是整个导航栈，弹出菜单 / 对话框 / 底部弹层
/// 这些压在本页之上的弹出路由也算数。根页（首页外壳里的 tab）在「⋯」菜单打开
/// 期间一重建就凭空长出返回键（用户 2026-10-19 截图：浏览器页点「⋯」左上角
/// 出现返回）。没有路由的裸组件场景才退回问导航器。
bool fushiRouteImpliesBack(BuildContext context) {
  final ModalRoute<Object?>? route = ModalRoute.of(context);
  if (route != null) return route.impliesAppBarDismissal;
  return Navigator.maybeOf(context)?.canPop() ?? false;
}

/// 页头（[FushiPageHeader.route]）的返回键：Apple 是 44 的圆形玻璃钮
/// （SF chevron，与玻璃顶栏的隐含返回键同一形态），MD3 是 `arrow_back`
/// 图标按钮（48 命中盒，与脚手架默认返回键同口径）。[onPressed] 为 null 时
/// `Navigator.maybePop`；那种情况下当前路由不能返回就不出现。
class FushiRouteBackButton extends StatelessWidget {
  const FushiRouteBackButton({this.onPressed, super.key});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final VoidCallback? explicit = onPressed;
    if (explicit == null && !fushiRouteImpliesBack(context)) {
      return const SizedBox.shrink();
    }
    final VoidCallback handler =
        explicit ?? () => Navigator.of(context).maybePop();
    final String tooltip = MaterialLocalizations.of(context).backButtonTooltip;
    if (isGlassDesign(context)) {
      return _glassCircle(
        context,
        FushiIconButtonControl(
          icon: FushiIcon(
            CupertinoIcons.chevron_back,
            color: appleColorsOf(context).label,
            size: 22,
          ),
          tooltip: tooltip,
          onPressed: handler,
        ),
      );
    }
    // M3E：返回键是一枚悬浮圆胶囊（2026-10-05 页头统一为浮动工具栏）。
    return FushiPageChromeCircle(
      child: FushiIconButtonControl(
        icon: const Icon(FushiIcons.back),
        tooltip: tooltip,
        onPressed: handler,
      ),
    );
  }
}

/// 首页外壳给当前 tab 子树下发的「外壳已经显示的页面名」。
///
/// 外壳顶部的 [FushiShellLargeTitleBar] 已经画了这个名字；tab 内自己的
/// [FushiPageHeader] 若是同名纯文字标题（如查词页的「查词」）就不再重复画。
/// 值按 tab 固定（外壳在每个 tab 的内容外各包一层），不随设计系统 / 滚动变。
class FushiShellTitleScope extends InheritedWidget {
  const FushiShellTitleScope({
    required this.title,
    required super.child,
    this.actionsSlot,
    super.key,
  });

  /// 外壳为这个 tab 显示的页面名；null = 外壳不显示大标题（首页 / 设置等）。
  final String? title;

  /// 外壳大标题条右侧的动作槽（见 [FushiShellActionsSlot]）；null = 外壳不收
  /// 页头动作，页头照旧把动作画在自己那一行。
  final FushiShellActionsSlot? actionsSlot;

  /// 最近的外壳页面名；不在首页外壳里（推出来的路由、组件测试）为 null。
  static String? maybeTitleOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FushiShellTitleScope>()?.title;

  /// 最近外壳的动作槽；外壳这一 tab 不显示大标题时也返回 null（没有地方放）。
  static FushiShellActionsSlot? maybeActionsSlotOf(BuildContext context) {
    final FushiShellTitleScope? scope = context
        .dependOnInheritedWidgetOfExactType<FushiShellTitleScope>();
    if (scope == null || scope.title == null) return null;
    return scope.actionsSlot;
  }

  @override
  bool updateShouldNotify(FushiShellTitleScope oldWidget) =>
      oldWidget.title != title || oldWidget.actionsSlot != actionsSlot;
}

/// 首页外壳大标题条右侧的「页头动作」槽（2026-10-04「顶部标签栏做成全宽」）。
///
/// 库页的页头原本把分区页签和动作（搜索 / 合集 / 刷新…）挤在同一行，页签只
/// 分到左边一截。iOS 26 / macOS 26 的做法是动作进大标题行右侧的工具栏胶囊、
/// MD3 是 top app bar 的 actions 位——两者都是「标题行右侧」。外壳的大标题条
/// 正好就是那一行，所以页头在外壳里时把动作**登记**到这里，自己那一行只剩
/// 页签、整行铺满。
///
/// 同一外壳下常驻着多份页头（保活的 tab / 分区、IndexedStack 里的子区），
/// 每份登记时带上自己此刻是否可见（TickerMode + [Visibility]），槽显示**最后
/// 登记的可见**那份。登记发生在页头 build 期，通知延到帧末（build 期不能让
/// 树上更早的条重建）。
class FushiShellActionsSlot extends ChangeNotifier {
  final Map<Object, ({bool visible, Widget actions})> _claims =
      <Object, ({bool visible, Widget actions})>{};
  bool _notifyScheduled = false;
  bool _disposed = false;

  /// 当前应显示的动作；没有可见的登记时为 null。
  Widget? get actions {
    Widget? result;
    for (final ({bool visible, Widget actions}) claim in _claims.values) {
      if (claim.visible) result = claim.actions;
    }
    return result;
  }

  /// [owner]（通常是页头的 State）登记 / 更新自己的动作。
  void claim(Object owner, {required bool visible, required Widget actions}) {
    _claims[owner] = (visible: visible, actions: actions);
    _scheduleNotify();
  }

  /// [owner] 撤回登记（页头卸载、或不再需要外壳代放动作）。
  void release(Object owner) {
    if (_claims.remove(owner) != null) _scheduleNotify();
  }

  void _scheduleNotify() {
    if (_notifyScheduled || _disposed) return;
    _notifyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      _notifyScheduled = false;
      if (!_disposed) notifyListeners();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _disposed = true;
    _claims.clear();
    super.dispose();
  }
}

/// 首页外壳（库页 / 浏览 / 查词）的页面大标题条：在库页自己的分区页签行
/// 之上，随内容滚离顶部收起（[collapsed] 由外壳的 [FushiLargeTitleCollapse]
/// 给出）。
///
/// - Apple：iOS 34 / 桌面 26 bold 的大标题靠前，收起时被条的下沿「吃进去」
///   并淡出，同时条顶部淡入居中的 17 semibold 小标题（与
///   [FushiSliverAppBar.large] 的玻璃版同一字阶）；条本身无底色。
/// - MD3：large top app bar 语义——headlineMedium（28）靠前，收起成
///   titleLarge（22）靠前小标题，底色从透明过渡到 surfaceContainer，无阴影线。
///
/// 结构恒定：[title] 为 null（外壳这一 tab 不显示大标题）时只是高度 0，
/// 两套设计系统、展开 / 收起都是同一棵树，切换不重挂外壳下面的子树。
/// 墨水屏与「减弱动态效果」下 [fushiMotionDuration] 归零，直接切换。
/// [FushiShellLargeTitleBar] 的裁剪框：行盒向下多放 16（胶囊投影）。
class _ShellTitleShadowClipper extends CustomClipper<Rect> {
  const _ShellTitleShadowClipper();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-16, 0, size.width + 16, size.height + 16);

  @override
  bool shouldReclip(_ShellTitleShadowClipper oldClipper) => false;
}

class FushiShellLargeTitleBar extends StatelessWidget {
  const FushiShellLargeTitleBar({
    required this.title,
    required this.collapsed,
    this.actions,
    super.key,
  });

  final String? title;
  final bool collapsed;

  /// 可见页头登记的动作（[FushiShellActionsSlot]）：画在标题行右侧——Apple 是
  /// 一枚工具栏玻璃胶囊，MD3 是 top app bar 的 actions 位。null = 外壳不收动作。
  final FushiShellActionsSlot? actions;

  @override
  Widget build(BuildContext context) {
    final FushiShellActionsSlot? slot = actions;
    if (slot == null) return _buildBar(context, null);
    return ListenableBuilder(
      listenable: slot,
      builder: (BuildContext context, Widget? _) =>
          _buildBar(context, slot.actions),
    );
  }

  Widget _buildBar(BuildContext context, Widget? trailing) {
    final bool apple = isGlassDesign(context);
    final bool desktop = _isDesktopBar(context);
    final ThemeData theme = Theme.of(context);
    final String text = title ?? '';
    final bool hasTitle = text.isNotEmpty;
    final double horizontal = FushiDesignTokens.of(context).spacing.page;
    // 展开 / 收起高度。Apple：iOS 大标题行 52、内联栏 44；桌面大标题小一号，
    // 收起后贴着窗口控制条只留一条 32 的内联标题行。MD3：标题行 + large app
    // bar 的下边距（移动 64 / 桌面 56），收起成紧凑的 titleLarge 行。
    final double baseExpandedHeight = apple
        ? (desktop ? 46 * fushiAppleMacScale(context) : 52)
        : (desktop ? 56 : 64);
    // 标题行右侧挂着动作时，收起后也要容得下一排 44 的按钮（桌面 Apple 的
    // 32 内联行放不下）。
    // MD3（M3E 悬浮页头）：收起后标题是一枚 [kFushiPageChromeExtent] 高的
    // 悬浮标题胶囊，行高 = 胶囊 + 上下各 4（行外层有 ClipRect，行高小于胶囊
    // 就会把胶囊下半截裁平）。
    const double md3CollapsedHeight = kFushiPageChromeExtent + 8;
    final double collapsedHeight = math.max(
      apple
          ? (desktop ? 32 * fushiAppleMacScale(context) : 44)
          : md3CollapsedHeight,
      trailing == null ? 0.0 : (apple ? 44.0 : md3CollapsedHeight),
    );
    // 展开态不得比收起态矮（桌面 MD3 展开 56 < 胶囊行 64），否则「收起」反而
    // 长高。
    final double expandedHeight = math.max(baseExpandedHeight, collapsedHeight);
    final TextStyle largeStyle = apple
        ? _glassLargeTitleStyle(context)
        // M3E Emphasized 字阶：展开态大标题加粗。
        // 叠上用户的页面标题样式（字号比例 / 粗细 / 颜色）。
        : _md3ShellLargeTitleStyle(context, theme);
    final TextStyle smallStyle = apple
        ? _glassInlineTitleStyle(context)
        : FushiPageChromeTitle.titleStyleOf(context);
    // 收起时不再给标题条单独铺 surfaceContainer：分区页签行、搜索行仍是页面
    // 底色，只有标题条变灰会在页头中间切出一道色带（用户 2026-10-04「往下拖这块
    // 会泛灰」）。两套设计系统都保持透明，收起靠字号 / 高度变化表达。
    const Color scrolledColor = Colors.transparent;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: collapsed ? 1 : 0),
      duration: fushiMotionDuration(context, FushiMotion.medium),
      curve: FushiMotion.standard,
      builder: (BuildContext context, double t, Widget? _) {
        final double height = hasTitle
            ? lerpDouble(expandedHeight, collapsedHeight, t)!
            : 0;
        // 大标题先走：收起前半程就淡完；小标题后半程才出现，两者不叠字。
        // 看不见的那一份文字置空（不删组件，树结构不变）：静止时页面上只有一个
        // 页面名文本，按文字找组件的测试 / 无障碍不会数到两份。
        final double largeOpacity = (1 - t * 2).clamp(0.0, 1.0);
        final double smallOpacity = ((t - 0.5) * 2).clamp(0.0, 1.0);
        return SizedBox(
          height: height,
          // 只裁上 / 左 / 右（收起途中大标题溢出行高）：下沿放出 16 给 M3E
          // 标题胶囊的悬浮投影（向下 3 + 模糊 8）。整行裁平会把胶囊下沿和
          // 投影一刀切掉，叠在内容上时看得见一道缺口（2026-10-06 用户截图）。
          child: ClipRect(
            clipper: const _ShellTitleShadowClipper(),
            child: ColoredBox(
              color: scrolledColor.withValues(alpha: scrolledColor.a * t),
              // 标题区与右侧动作是同一行：两份标题叠在 Expanded 里，动作是行尾
              // 的非弹性子项。无动作时尾项是零宽占位，结构不变。
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: horizontal),
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints box) => Row(
                    children: <Widget>[
                      Expanded(
                        child: _titleStack(
                          apple: apple,
                          text: text,
                          hasTitle: hasTitle,
                          largeStyle: largeStyle,
                          smallStyle: smallStyle,
                          largeOpacity: largeOpacity,
                          smallOpacity: smallOpacity,
                          collapsedHeight: collapsedHeight,
                        ),
                      ),
                      _trailing(
                        context,
                        trailing: trailing,
                        rowWidth: box.maxWidth,
                        title: hasTitle ? text : '',
                        largeStyle: largeStyle,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 行尾动作：限宽 = 行宽 − 给标题留的宽（大标题实际字宽，至多行宽 45%）−
  /// 间距；动作自己在这个宽度内决定是否收进 ⋯。
  Widget _trailing(
    BuildContext context, {
    required Widget? trailing,
    required double rowWidth,
    required String title,
    required TextStyle largeStyle,
  }) {
    if (trailing == null || !rowWidth.isFinite) return const SizedBox.shrink();
    final TextPainter painter = TextPainter(
      text: TextSpan(text: title, style: largeStyle),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final double titleWidth = painter.width;
    painter.dispose();
    const double gap = 12;
    final double maxWidth = math.max(
      0.0,
      rowWidth - math.min(titleWidth, rowWidth * 0.45) - gap,
    );
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: gap),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: trailing,
      ),
    );
  }

  /// MD3：收起态小标题装进悬浮标题胶囊；Apple 原样。
  Widget _maybeTitleCapsule({required bool apple, required Widget child}) {
    if (apple) return child;
    return FushiPageChromeTitle(title: child);
  }

  Widget _titleStack({
    required bool apple,
    required String text,
    required bool hasTitle,
    required TextStyle largeStyle,
    required TextStyle smallStyle,
    required double largeOpacity,
    required double smallOpacity,
    required double collapsedHeight,
  }) {
    const double horizontal = 0;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // 大标题贴条的下沿：条变矮时它随下沿上移、顶部被裁掉。
        Positioned(
          left: horizontal,
          right: horizontal,
          bottom: apple ? 4 : 8,
          child: ExcludeSemantics(
            excluding: !hasTitle || largeOpacity == 0,
            child: Opacity(
              opacity: largeOpacity,
              child: Semantics(
                header: true,
                child: Text(
                  largeOpacity > 0 ? text : '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: largeStyle,
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: horizontal,
          right: horizontal,
          top: 0,
          height: collapsedHeight,
          child: ExcludeSemantics(
            excluding: !hasTitle || smallOpacity == 0,
            child: Opacity(
              opacity: smallOpacity,
              child: Align(
                // Apple 的内联标题居中；MD3 收起后的小标题靠前，收进一枚
                // 悬浮标题胶囊（M3E 浮动工具栏：大标题随滚动「缩」成胶囊）。
                alignment: apple
                    ? Alignment.center
                    : AlignmentDirectional.centerStart,
                child: Transform.scale(
                  scale: apple ? 1 : 0.92 + 0.08 * smallOpacity,
                  alignment: AlignmentDirectional.centerStart,
                  child: _maybeTitleCapsule(
                    apple: apple,
                    child: Semantics(
                      header: true,
                      child: Text(
                        smallOpacity > 0 ? text : '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: smallStyle,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Apple 文字页签在 label 内边距之内、文字两侧各再留的内衬（悬停 / 焦点圆角
/// 底的呼吸位）。量页签宽度的调用方（`LibrarySectionTabs` 的铺满判据）必须把它
/// 算进去，否则判「放得下」的一档实际会把文字挤到渐隐截断。
const double kFushiAppleTabContentInset = 6.0;

/// Apple 文字页签的首选左右内边距；铺满档放不下时最多收到 [_kAppleTabMinPadding]。
const double _kAppleTabPadding = 12.0;
const double _kAppleTabMinPadding = 4.0;

/// M3E 分段胶囊页签每侧吃掉的水平宽：轨道离边 12 + 轨道内 TabBar 内边距 4。
/// 量页签宽度的调用方（`LibrarySectionTabs` 的铺满判据）必须扣掉两侧这一截。
const double kFushiM3eTabTrackInset = 16.0;

/// 轨道贴齐页边（`trackInset: 0`）时每侧只剩轨道内 TabBar 内边距这一截。
const double kFushiM3eFlushTabTrackInset = 4.0;

/// [TabBar] 的设计系统分派版（含 `.secondary`）。实现 [PreferredSizeWidget]
/// 供 `AppBar.bottom` 使用，[preferredSize] 与同参 TabBar 一致（两套设计系统
/// 下高度相同，切换不跳布局）。
class FushiTabBar extends StatelessWidget implements PreferredSizeWidget {
  const FushiTabBar({
    super.key,
    required this.tabs,
    this.controller,
    this.scrollController,
    this.isScrollable = false,
    this.padding,
    this.indicatorColor,
    this.automaticIndicatorColorAdjustment = true,
    this.indicatorWeight = 2.0,
    this.indicatorPadding = EdgeInsets.zero,
    this.indicator,
    this.indicatorSize,
    this.dividerColor,
    this.dividerHeight,
    this.labelColor,
    this.labelStyle,
    this.labelPadding,
    this.unselectedLabelColor,
    this.unselectedLabelStyle,
    this.dragStartBehavior = DragStartBehavior.start,
    this.overlayColor,
    this.mouseCursor,
    this.enableFeedback,
    this.onTap,
    this.onHover,
    this.onFocusChange,
    this.physics,
    this.splashFactory,
    this.splashBorderRadius,
    this.tabAlignment,
    this.textScaler,
    this.indicatorAnimation,
    this.track = true,
    this.segmented = true,
    this.trackInset,
  }) : _secondary = false;

  const FushiTabBar.secondary({
    super.key,
    required this.tabs,
    this.controller,
    this.scrollController,
    this.isScrollable = false,
    this.padding,
    this.indicatorColor,
    this.automaticIndicatorColorAdjustment = true,
    this.indicatorWeight = 2.0,
    this.indicatorPadding = EdgeInsets.zero,
    this.indicator,
    this.indicatorSize,
    this.dividerColor,
    this.dividerHeight,
    this.labelColor,
    this.labelStyle,
    this.labelPadding,
    this.unselectedLabelColor,
    this.unselectedLabelStyle,
    this.dragStartBehavior = DragStartBehavior.start,
    this.overlayColor,
    this.mouseCursor,
    this.enableFeedback,
    this.onTap,
    this.onHover,
    this.onFocusChange,
    this.physics,
    this.splashFactory,
    this.splashBorderRadius,
    this.tabAlignment,
    this.textScaler,
    this.indicatorAnimation,
    this.track = true,
    this.segmented = true,
    this.trackInset,
  }) : _secondary = true;

  final List<Widget> tabs;
  final TabController? controller;
  final TabBarScrollController? scrollController;
  final bool isScrollable;
  final EdgeInsetsGeometry? padding;
  final Color? indicatorColor;
  final bool automaticIndicatorColorAdjustment;
  final double indicatorWeight;
  final EdgeInsetsGeometry indicatorPadding;
  final Decoration? indicator;
  final TabBarIndicatorSize? indicatorSize;
  final Color? dividerColor;
  final double? dividerHeight;
  final Color? labelColor;
  final TextStyle? labelStyle;
  final EdgeInsetsGeometry? labelPadding;
  final Color? unselectedLabelColor;
  final TextStyle? unselectedLabelStyle;
  final DragStartBehavior dragStartBehavior;
  final WidgetStateProperty<Color?>? overlayColor;
  final MouseCursor? mouseCursor;
  final bool? enableFeedback;
  final ValueChanged<int>? onTap;
  final TabValueChanged<bool>? onHover;
  final TabValueChanged<bool>? onFocusChange;
  final ScrollPhysics? physics;
  final InteractiveInkFeatureFactory? splashFactory;
  final BorderRadius? splashBorderRadius;
  final TabAlignment? tabAlignment;
  final TextScaler? textScaler;
  final TabIndicatorAnimation? indicatorAnimation;

  /// Material（M3E）下是否自带那条分段胶囊轨道。已经装在别的悬浮胶囊里的页签
  /// （库页浮动工具栏的页签胶囊，`LibrarySectionTabs(floating: true)`）传
  /// false：只画胶囊里的 TabBar 本体，不再叠第二层轨道——胶囊套胶囊会出两圈
  /// 圆角与底色，内层还会被外层裁掉两端。Apple 设计系统下忽略。
  final bool track;

  /// Material 下是否画成 M3E 分段（选中段是一枚 secondaryContainer 胶囊）。
  /// false = 框架原生的 M3 页签：一级是文字下的圆头短条，`.secondary` 是横贯
  /// 整个页签的细下划线 + 整排淡分隔线（库页二级分区，2026-10-30 方案 B）。
  /// Apple 设计系统不读它。
  final bool segmented;

  /// Material（M3E）分段胶囊轨道离左右边缘的距离；null = 默认 12（轨道在
  /// 一块没有页边的全宽区域里时留的呼吸位）。调用方已经按页边内缩（页签与
  /// 页面大标题 / 内容共用同一条页边）时传 0，轨道左缘才与标题左缘对齐——
  /// 否则轨道比标题多缩进 12（2026-10-06 用户截图「浏览顶部左边没对齐」）。
  final double? trackInset;
  final bool _secondary;

  /// MD3（2026-10 页签统一，Material 3 Expressive）：调用方没显式给的值按
  /// 主题补默认——主页签选中 primary + titleSmall w600、未选中
  /// onSurfaceVariant w500，指示条 3px 圆头 primary、宽度跟文字
  /// （[TabBarIndicatorSize.label]，框架 M3 默认就是这一形态并随切换滑动），
  /// 整排分隔线压成极淡的 outlineVariant；次级页签全宽 2px 下划线（框架
  /// 默认）+ onSurface 文字。状态层圆角。墨水屏分隔线保持实描边，选中 /
  /// 未选中靠字重与指示条区分。[theme] 为 null 时（[preferredSize]）只要几何，
  /// 不碰颜色。
  TabBar _material([ThemeData? theme, bool segmented = false]) {
    final ColorScheme? cs = theme?.colorScheme;
    if (segmented && cs != null) return _segmentedMaterial(theme!, cs);
    final TextStyle? titleSmall = theme?.textTheme.titleSmall;
    final bool eink = theme?.extension<FushiEinkTheme>()?.einkMode ?? false;
    final Color? labelColor =
        this.labelColor ?? (_secondary ? cs?.onSurface : cs?.primary);
    final Color? unselectedLabelColor =
        this.unselectedLabelColor ?? cs?.onSurfaceVariant;
    final TextStyle? labelStyle =
        this.labelStyle ?? titleSmall?.copyWith(fontWeight: FontWeight.w600);
    final TextStyle? unselectedLabelStyle =
        this.unselectedLabelStyle ??
        (this.labelStyle == null
            ? titleSmall?.copyWith(fontWeight: FontWeight.w500)
            : null);
    final Color? dividerColor =
        this.dividerColor ??
        (cs == null || eink
            ? null
            : cs.outlineVariant.withValues(alpha: cs.outlineVariant.a * 0.5));
    final BorderRadius? splashBorderRadius =
        this.splashBorderRadius ??
        (theme == null ? null : BorderRadius.circular(10));
    // 主页签指示条（2026-10-04 默认页签重做，MD3 Expressive）：3dp 全圆头胶囊，
    // 宽度跟文字、两端各让 2dp——框架 M3 默认只圆上两角、底边是直角压在分隔线
    // 上，读起来像一截被切掉的色块。调用方给了 [indicator] 原样用；给了
    // [indicatorColor] 只换颜色。几何（[preferredSize]）不读它，高度不变。
    final Decoration? indicator =
        this.indicator ??
        (_secondary || cs == null
            ? null
            : UnderlineTabIndicator(
                borderSide: BorderSide(
                  width: 3,
                  color: indicatorColor ?? cs.primary,
                ),
                borderRadius: const BorderRadius.all(Radius.circular(3)),
                insets: const EdgeInsets.symmetric(horizontal: 2),
              ));
    if (_secondary) {
      return TabBar.secondary(
        tabs: tabs,
        controller: controller,
        scrollController: scrollController,
        isScrollable: isScrollable,
        padding: padding,
        indicatorColor: indicatorColor,
        automaticIndicatorColorAdjustment: automaticIndicatorColorAdjustment,
        indicatorWeight: indicatorWeight,
        indicatorPadding: indicatorPadding,
        indicator: indicator,
        indicatorSize: indicatorSize,
        dividerColor: dividerColor,
        dividerHeight: dividerHeight,
        labelColor: labelColor,
        labelStyle: labelStyle,
        labelPadding: labelPadding,
        unselectedLabelColor: unselectedLabelColor,
        unselectedLabelStyle: unselectedLabelStyle,
        dragStartBehavior: dragStartBehavior,
        overlayColor: overlayColor,
        mouseCursor: mouseCursor,
        enableFeedback: enableFeedback,
        onTap: onTap,
        onHover: onHover,
        onFocusChange: onFocusChange,
        physics: physics,
        splashFactory: splashFactory,
        splashBorderRadius: splashBorderRadius,
        tabAlignment: tabAlignment,
        textScaler: textScaler,
        indicatorAnimation: indicatorAnimation,
      );
    }
    return TabBar(
      tabs: tabs,
      controller: controller,
      scrollController: scrollController,
      isScrollable: isScrollable,
      padding: padding,
      indicatorColor: indicatorColor,
      automaticIndicatorColorAdjustment: automaticIndicatorColorAdjustment,
      indicatorWeight: indicatorWeight,
      indicatorPadding: indicatorPadding,
      indicator: indicator,
      indicatorSize: indicatorSize,
      dividerColor: dividerColor,
      dividerHeight: dividerHeight,
      labelColor: labelColor,
      labelStyle: labelStyle,
      labelPadding: labelPadding,
      unselectedLabelColor: unselectedLabelColor,
      unselectedLabelStyle: unselectedLabelStyle,
      dragStartBehavior: dragStartBehavior,
      overlayColor: overlayColor,
      mouseCursor: mouseCursor,
      enableFeedback: enableFeedback,
      onTap: onTap,
      onHover: onHover,
      onFocusChange: onFocusChange,
      physics: physics,
      splashFactory: splashFactory,
      splashBorderRadius: splashBorderRadius,
      tabAlignment: tabAlignment,
      textScaler: textScaler,
      indicatorAnimation: indicatorAnimation,
    );
  }

  /// M3E 分段胶囊里的 TabBar（2026-10-05「全部用浮动工具栏统一」）：选中段是
  /// 一枚 secondaryContainer 全胶囊滑块（随 TabController 动画弹性滑动，
  /// [TabIndicatorAnimation.elastic] = M3E 指示器的伸缩形变），无下划线、无
  /// 分隔线。调用方显式给的颜色 / 字阶 / 指示器照用。
  TabBar _segmentedMaterial(ThemeData theme, ColorScheme cs) {
    final TextStyle? titleSmall = theme.textTheme.titleSmall;
    final bool eink = theme.extension<FushiEinkTheme>()?.einkMode ?? false;
    final Decoration indicator =
        this.indicator ??
        ShapeDecoration(
          color: indicatorColor ?? cs.secondaryContainer,
          shape: StadiumBorder(
            side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
          ),
        );
    final TextStyle? labelStyle =
        this.labelStyle ?? titleSmall?.copyWith(fontWeight: FontWeight.w700);
    final TextStyle? unselectedLabelStyle =
        this.unselectedLabelStyle ??
        (this.labelStyle == null
            ? titleSmall?.copyWith(fontWeight: FontWeight.w500)
            : null);
    final bool motion = !eink;
    final TabBar Function({required List<Widget> tabs}) build = _secondary
        ? ({required List<Widget> tabs}) => TabBar.secondary(
            tabs: tabs,
            controller: controller,
            scrollController: scrollController,
            isScrollable: isScrollable,
            padding: padding ?? const EdgeInsets.all(4),
            automaticIndicatorColorAdjustment:
                automaticIndicatorColorAdjustment,
            indicatorWeight: indicatorWeight,
            indicatorPadding: indicatorPadding,
            indicator: indicator,
            indicatorSize: indicatorSize ?? TabBarIndicatorSize.tab,
            dividerColor: Colors.transparent,
            dividerHeight: 0,
            labelColor: labelColor ?? cs.onSecondaryContainer,
            labelStyle: labelStyle,
            labelPadding: labelPadding,
            unselectedLabelColor: unselectedLabelColor ?? cs.onSurfaceVariant,
            unselectedLabelStyle: unselectedLabelStyle,
            dragStartBehavior: dragStartBehavior,
            overlayColor: overlayColor,
            mouseCursor: mouseCursor,
            enableFeedback: enableFeedback,
            onTap: onTap,
            onHover: onHover,
            onFocusChange: onFocusChange,
            physics: physics,
            splashFactory: splashFactory,
            splashBorderRadius:
                splashBorderRadius ?? BorderRadius.circular(999),
            tabAlignment: tabAlignment,
            textScaler: textScaler,
            indicatorAnimation:
                indicatorAnimation ??
                (motion
                    ? TabIndicatorAnimation.elastic
                    : TabIndicatorAnimation.linear),
          )
        : ({required List<Widget> tabs}) => TabBar(
            tabs: tabs,
            controller: controller,
            scrollController: scrollController,
            isScrollable: isScrollable,
            padding: padding ?? const EdgeInsets.all(4),
            automaticIndicatorColorAdjustment:
                automaticIndicatorColorAdjustment,
            indicatorWeight: indicatorWeight,
            indicatorPadding: indicatorPadding,
            indicator: indicator,
            indicatorSize: indicatorSize ?? TabBarIndicatorSize.tab,
            dividerColor: Colors.transparent,
            dividerHeight: 0,
            labelColor: labelColor ?? cs.onSecondaryContainer,
            labelStyle: labelStyle,
            labelPadding: labelPadding,
            unselectedLabelColor: unselectedLabelColor ?? cs.onSurfaceVariant,
            unselectedLabelStyle: unselectedLabelStyle,
            dragStartBehavior: dragStartBehavior,
            overlayColor: overlayColor,
            mouseCursor: mouseCursor,
            enableFeedback: enableFeedback,
            onTap: onTap,
            onHover: onHover,
            onFocusChange: onFocusChange,
            physics: physics,
            splashFactory: splashFactory,
            splashBorderRadius:
                splashBorderRadius ?? BorderRadius.circular(999),
            tabAlignment: tabAlignment,
            textScaler: textScaler,
            indicatorAnimation:
                indicatorAnimation ??
                (motion
                    ? TabIndicatorAnimation.elastic
                    : TabIndicatorAnimation.linear),
          );
    return build(tabs: tabs);
  }

  @override
  Size get preferredSize => _material().preferredSize;

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      if (!segmented) {
        return Material(
          type: MaterialType.transparency,
          child: _material(Theme.of(context)),
        );
      }
      if (track) return _FushiM3eSegmentedTabs(bar: this);
      return Material(
        type: MaterialType.transparency,
        child: _material(Theme.of(context), true),
      );
    }
    return _FushiGlassTabBar(bar: this);
  }
}

/// M3E 分段胶囊页签：一条悬浮页头同色（standard 面）的全胶囊轨道，里面是
/// [FushiTabBar._segmentedMaterial]（框架 TabBar：焦点、Enter / 方向键、
/// TabController 双向同步、横滑跟手都是框架原生行为）。总高与
/// [FushiTabBar.preferredSize] 相同（放在 `AppBar.bottom` 里不跳布局），轨道
/// 上下各让 3、左右离边 12，看起来浮在页面上。
class _FushiM3eSegmentedTabs extends StatelessWidget {
  const _FushiM3eSegmentedTabs({required this.bar});

  final FushiTabBar bar;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final bool eink = theme.extension<FushiEinkTheme>()?.einkMode ?? false;
    final TextStyle tabStyle =
        bar.labelStyle ?? theme.textTheme.titleSmall ?? const TextStyle();
    final TextScaler effectiveScaler =
        bar.textScaler ?? MediaQuery.textScalerOf(context);
    final double scaledLine =
        effectiveScaler.scale(tabStyle.fontSize ?? 14.0) *
        (tabStyle.height ?? 1.4);
    final double minHeight = math.max(
      bar.preferredSize.height,
      // 装在 AppBar 里时栏高固定是 preferredSize：只要一行字放得下就不往上长。
      scaledLine + 8.0,
    );
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: bar.trackInset ?? kFushiM3eTabTrackInset - 4,
          vertical: 3,
        ),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: fushiPageChromeColor(context),
            shape: StadiumBorder(
              side: eink
                  ? BorderSide(color: cs.outline)
                  : BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4)),
            ),
          ),
          child: ClipPath(
            clipper: const ShapeBorderClipper(shape: StadiumBorder()),
            child: Material(
              type: MaterialType.transparency,
              child: bar._material(theme, true),
            ),
          ),
        ),
      ),
    );
  }
}

class _FushiGlassTabBar extends StatefulWidget {
  const _FushiGlassTabBar({required this.bar});

  final FushiTabBar bar;

  @override
  State<_FushiGlassTabBar> createState() => _FushiGlassTabBarState();
}

class _FushiGlassTabBarState extends State<_FushiGlassTabBar>
    with StateResourceScope<_FushiGlassTabBar> {
  TabController? _controller;
  int _shown = 0;
  List<GlobalKey> _segmentKeys = <GlobalKey>[];

  /// 各页签的文字（内容）区：指示条按它量宽度，铺满（fill）档的页签再宽，
  /// 短条也只跟文字一样长（iOS 文字页签的下划线跟字走）。
  List<GlobalKey> _contentKeys = <GlobalKey>[];
  final GlobalKey _rowKey = GlobalKey();

  FushiTabBar get _bar => widget.bar;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateController();
  }

  @override
  void didUpdateWidget(_FushiGlassTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bar.controller != _bar.controller) _updateController();
  }

  void _updateController() {
    final TabController? next =
        _bar.controller ?? DefaultTabController.maybeOf(context);
    if (next == null) {
      throw FlutterError(
        'No TabController for FushiTabBar.\n'
        'Provide a controller or put a DefaultTabController above it.',
      );
    }
    if (identical(next, _controller)) return;
    _controller = next;
    // 两条监听各占一个槽位：换控制器时重挂，上一条自动摘掉。
    final Animation<double>? animation = next.animation;
    if (animation == null) {
      onTeardown(() {}, slot: #tabAnimation);
    } else {
      listenTo(animation, _onAnimation, slot: #tabAnimation);
    }
    listenTo(next, _onIndex, slot: #tabController);
    _shown = next.index;
  }

  int get _selected {
    final TabController c = _controller!;
    if (c.indexIsChanging) return c.index;
    final double value = c.animation?.value ?? c.index.toDouble();
    return value.round().clamp(0, c.length - 1);
  }

  void _onAnimation() {
    if (_selected != _shown && mounted) setState(() => _shown = _selected);
  }

  void _onIndex() {
    if (!mounted) return;
    setState(() => _shown = _selected);
    _scrollSelectedIntoView();
  }

  void _scrollSelectedIntoView() {
    if (!_bar.isScrollable) return;
    schedulePostFrame((_) {
      if (!mounted) return;
      final int index = _controller!.index;
      if (index >= _segmentKeys.length) return;
      final BuildContext? target = _segmentKeys[index].currentContext;
      if (target == null) return;
      // 焦点驱动滚动的唯一实现者（守卫 focus_architecture_static_test）。
      FushiFocusScroll.ensureVisible(
        target,
        duration: fushiMotionDuration(context, Durations.short4),
      );
    });
  }

  void _select(int index) {
    _controller!.animateTo(index);
    _bar.onTap?.call(index);
  }

  static String _semanticLabelOf(Widget tab) {
    if (tab is Tab) {
      if (tab.text != null) return tab.text!;
      final Widget? child = tab.child;
      if (child is Text) return child.data ?? '';
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final List<Widget> tabs = _bar.tabs;
    if (_segmentKeys.length != tabs.length) {
      _segmentKeys = <GlobalKey>[
        for (int i = 0; i < tabs.length; i++) GlobalKey(),
      ];
      _contentKeys = <GlobalKey>[
        for (int i = 0; i < tabs.length; i++) GlobalKey(),
      ];
    }
    const double outerVertical = 0;
    final TextStyle sampleStyle =
        _bar.labelStyle ?? theme.textTheme.titleSmall ?? const TextStyle();
    final double sampleFontSize = (sampleStyle.fontSize ?? 14.0).clamp(
      12.0,
      15.0,
    );
    final TextScaler effectiveScaler =
        _bar.textScaler ?? MediaQuery.textScalerOf(context);
    final double scaledLine =
        effectiveScaler.scale(sampleFontSize) * (sampleStyle.height ?? 1.4);
    final double height = math.max(
      _bar.preferredSize.height,
      // 装在 AppBar 里时栏高固定是 preferredSize：只要一行字放得下就不往上长。
      scaledLine + 4.0,
    );
    final int selected = _shown.clamp(0, tabs.length - 1);
    // 选中下划线：调用方的 indicatorColor 优先，否则强调色（默认单色主题即
    // 黑 / 白）。圆角短条，宽度跟随文字。
    final Color indicator = _bar.indicatorColor ?? apple.accent;
    final TabAlignment alignment =
        _bar.tabAlignment ??
        TabBarTheme.of(context).tabAlignment ??
        (_bar.isScrollable ? TabAlignment.start : TabAlignment.fill);
    final bool fill = !_bar.isScrollable && alignment == TabAlignment.fill;
    // 铺满档（BUG-4205）：页签宽由 [FushiSegmentRow] 按共用分宽分配，不再
    // 「各页签等分整行」让最长的页签先变省略号。调用方没给 labelPadding 时，
    // 页签自身只带最小内边距，首选内边距多出的部分作为 extras 交给分宽
    // （放不下时先收它）。
    final EdgeInsetsGeometry tabPadding =
        _bar.labelPadding ??
        EdgeInsets.symmetric(
          horizontal: fill ? _kAppleTabMinPadding : _kAppleTabPadding,
        );
    final double tabPaddingExtra = _bar.labelPadding == null && fill
        ? 2 * (_kAppleTabPadding - _kAppleTabMinPadding)
        : 0;

    Widget segment(int i) {
      final bool isSelected = i == selected;
      // Apple 式文字页签（用户 2026-10-04：顶部不用分段控件、继续用标签页）：
      // 选中 = 强调色 semibold + 文字下方圆角强调色短条；未选中 =
      // secondaryLabel。没有 MD3 水波纹、没有整条分隔线。主题里的 MD3
      // TabBarTheme 颜色不读，调用方显式给的颜色照用。
      final Color fg = isSelected
          ? (_bar.labelColor ?? apple.accent)
          : (_bar.unselectedLabelColor ?? apple.secondaryLabel);
      final TextStyle base =
          (isSelected
              ? _bar.labelStyle
              : (_bar.unselectedLabelStyle ?? _bar.labelStyle)) ??
          theme.textTheme.titleSmall ??
          const TextStyle();
      // 下限 12：库页分区页签在窄屏逐级收紧时会显式下发 13 / 12 号字。
      final double fontSize = (base.fontSize ?? 14).clamp(12.0, 15.0);
      Widget content = DefaultTextStyle(
        style: base.copyWith(
          color: fg,
          fontSize: fontSize,
          fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        child: IconTheme.merge(
          data: IconThemeData(color: fg, size: 20),
          child: tabs[i],
        ),
      );
      if (_bar.textScaler != null) {
        content = MediaQuery.withNoTextScaling(
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: _bar.textScaler),
            child: content,
          ),
        );
      }
      Widget button = _FushiAppleTab(
        key: _segmentKeys[i],
        contentKey: _contentKeys[i],
        selected: isSelected,
        indicator: indicator,
        height: height,
        padding: tabPadding,
        semanticLabel: _semanticLabelOf(tabs[i]),
        onTap: () => _select(i),
        child: content,
      );
      button = Semantics(selected: isSelected, child: button);
      final TabValueChanged<bool>? onHover = _bar.onHover;
      if (onHover != null) {
        button = MouseRegion(
          onEnter: (_) => onHover(true, i),
          onExit: (_) => onHover(false, i),
          child: button,
        );
      }
      final TabValueChanged<bool>? onFocusChange = _bar.onFocusChange;
      if (onFocusChange != null) {
        button = Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (bool focused) => onFocusChange(focused, i),
          child: button,
        );
      }
      return button;
    }

    // 整排共用一条下划线，随 TabController.animation 在相邻两页签之间插值滑动
    // （点选时动画过去，横滑翻页时实时跟手）。在绘制阶段量各页签的位置，
    // 布局已完成，不必等下一帧。
    Widget slidingIndicator(Widget tabsRow) => CustomPaint(
      key: _rowKey,
      foregroundPainter: _FushiTabIndicatorPainter(
        animation:
            _controller!.animation ??
            AlwaysStoppedAnimation<double>(_controller!.index.toDouble()),
        controller: _controller!,
        tabKeys: _contentKeys,
        rowKey: _rowKey,
        color: indicator,
        // 量的是文字区，两端各多出 2px，短条比字略宽一点、不显得局促。
        inset: -2,
      ),
      child: tabsRow,
    );

    Widget row;
    if (_bar.isScrollable) {
      // 桌面端默认 dragDevices 不含鼠标：可滚动的标签行鼠标也要拖得动。
      row = HorizontalDragScrollable(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          controller: _bar.scrollController,
          physics: _bar.physics,
          dragStartBehavior: _bar.dragStartBehavior,
          child: slidingIndicator(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (int i = 0; i < tabs.length; i++) segment(i),
              ],
            ),
          ),
        ),
      );
    } else if (alignment == TabAlignment.center) {
      row = slidingIndicator(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[for (int i = 0; i < tabs.length; i++) segment(i)],
        ),
      );
    } else {
      row = slidingIndicator(
        FushiSegmentRow(
          fill: true,
          extras: List<double>.filled(tabs.length, tabPaddingExtra),
          children: <Widget>[for (int i = 0; i < tabs.length; i++) segment(i)],
        ),
      );
    }
    final Widget track = Material(type: MaterialType.transparency, child: row);
    final bool hugs = _bar.isScrollable || alignment == TabAlignment.center;
    final AlignmentGeometry hugAlignment = alignment == TabAlignment.center
        ? Alignment.center
        : AlignmentDirectional.centerStart;
    return FocusTraversalGroup(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: height),
        child: Padding(
          padding: (_bar.padding ?? const EdgeInsets.symmetric(horizontal: 8))
              .resolve(Directionality.of(context))
              .copyWith(top: outerVertical, bottom: outerVertical),
          child: hugs ? Align(alignment: hugAlignment, child: track) : track,
        ),
      ),
    );
  }
}

/// 玻璃设计系统的单个文字页签：文字 + 选中时下方 3px 圆角强调色短条，悬停
/// 一层极淡填充；可 Tab 聚焦、Enter 触发（ActivateIntent）。
class _FushiAppleTab extends StatefulWidget {
  const _FushiAppleTab({
    super.key,
    required this.contentKey,
    required this.selected,
    required this.indicator,
    required this.height,
    required this.padding,
    required this.semanticLabel,
    required this.onTap,
    required this.child,
  });

  /// 挂在文字区上，供滑动指示条量宽度。
  final GlobalKey contentKey;
  final bool selected;
  final Color indicator;
  final double height;
  final EdgeInsetsGeometry padding;
  final String semanticLabel;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_FushiAppleTab> createState() => _FushiAppleTabState();
}

class _FushiAppleTabState extends State<_FushiAppleTab> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.semanticLabel.isEmpty ? null : widget.semanticLabel,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (bool v) => setState(() => _hovered = v),
        onShowFocusHighlight: (bool v) => setState(() => _focused = v),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (ActivateIntent _) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: widget.height),
            child: Padding(
              padding: widget.padding,
              child: Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  Positioned.fill(
                    top: 6,
                    bottom: 6,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: _hovered || _focused
                            ? apple.tertiaryFill
                            : Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                          side: _focused
                              ? BorderSide(color: widget.indicator, width: 1.5)
                              : BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: kFushiAppleTabContentInset,
                    ),
                    child: Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: KeyedSubtree(
                        key: widget.contentKey,
                        child: widget.child,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [_FushiGlassTabBarState] 的滑动下划线：读 TabController 动画值，在第
/// floor / ceil 两个页签的文字区之间线性插值位置与宽度。
class _FushiTabIndicatorPainter extends CustomPainter {
  _FushiTabIndicatorPainter({
    required Animation<double> animation,
    required this.controller,
    required this.tabKeys,
    required this.rowKey,
    required this.color,
    required this.inset,
  }) : _animation = animation,
       super(repaint: animation);

  final Animation<double> _animation;
  final TabController controller;
  final List<GlobalKey> tabKeys;
  final GlobalKey rowKey;
  final Color color;
  final double inset;

  Rect? _tabRect(int index) {
    if (index < 0 || index >= tabKeys.length) return null;
    final RenderObject? tab = tabKeys[index].currentContext?.findRenderObject();
    final RenderObject? row = rowKey.currentContext?.findRenderObject();
    if (tab is! RenderBox || row is! RenderBox || !tab.hasSize) return null;
    final Offset origin = tab.localToGlobal(Offset.zero, ancestor: row);
    return origin & tab.size;
  }

  /// 液态拉伸（iOS 26 液态指示器）：两条边按不同缓动插值——前进方向上的
  /// 前沿先走（ease-out）、后沿后到（ease-in），中途短条被拉长、把 A 与 B
  /// 连成一条，再向 B 收拢。曲线只是 t 的函数、t 直接取自
  /// TabController.animation：点选时随动画、横滑翻页时跟手；往回拖时 t 反向
  /// 走，同一对曲线自然让左沿成为前沿。减弱动态效果下框架把动画时长归零，
  /// 指示条直接落到目标，不出现拉伸。
  static double _leadEdge(double t) => 1 - (1 - t) * (1 - t);
  static double _trailEdge(double t) => t * t;

  @override
  void paint(Canvas canvas, Size size) {
    if (tabKeys.isEmpty) return;
    final double value = _animation.value.clamp(0.0, tabKeys.length - 1.0);
    final int from = value.floor();
    final int to = value.ceil();
    final Rect? a = _tabRect(from);
    final Rect? b = _tabRect(to);
    if (a == null || b == null) return;
    final double t = value - from;
    // 从 floor 页签走向 ceil 页签时，屏幕上向右走（LTR）的话右沿是前沿；
    // RTL 下 ceil 在左边，左沿成为前沿。
    final bool towardRight = b.left >= a.left;
    final double leftT = towardRight ? _trailEdge(t) : _leadEdge(t);
    final double rightT = towardRight ? _leadEdge(t) : _trailEdge(t);
    final double left = lerpDouble(a.left, b.left, leftT)! + inset;
    final double right = lerpDouble(a.right, b.right, rightT)! - inset;
    if (right <= left) return;
    final Rect bar = Rect.fromLTRB(
      left,
      size.height - 5,
      right,
      size.height - 2,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(bar, const Radius.circular(1.5)),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_FushiTabIndicatorPainter old) =>
      old.color != color ||
      old.inset != inset ||
      old.controller != controller ||
      old.tabKeys != tabKeys;
}
