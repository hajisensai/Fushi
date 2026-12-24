import 'dart:async' show FutureOr, unawaited;
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/misc/smooth_wheel_scroll.dart'
    show OverlayChromeWheelForwarder;
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_soft_keyboard.dart';
// SelectedContent 住在 rendering 层（selection.dart），material 不转出它。
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        BoxParentData,
        RenderProxyBox,
        RenderShiftedBox,
        SelectedContent;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        LogicalKeyboardKey,
        SystemChannels,
        TextInputAction,
        TextInputFormatter;
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_compact_landscape.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/focus/page_scroll_registry.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_popup_origin.dart';
import 'package:fushi/src/utils/components/fushi_gamepad_keyboard.dart';
import 'package:fushi/src/utils/components/fushi_glass_surface.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiDialogHeroIcon, fushiM3eMenuAnimationStyle;
import 'package:fushi/src/utils/components/fushi_header_search.dart';
import 'package:fushi/src/utils/components/fushi_header_more_button.dart'
    show FushiHeaderMoreButton, FushiHeaderMoreEntry;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show
        FushiFloatingChromeController,
        FushiFloatingChromeInset,
        FushiFloatingChromeOverlay,
        FushiFloatingChromeScope,
        FushiHeightReporter,
        FushiTopFadeScrim,
        kFushiTopFadeExtent,
        kFushiTopScrimOverlayOpacity;
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart';
import 'package:fushi/src/utils/components/fushi_static_masthead.dart'
    show FushiStaticMasthead;
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_masthead_scaffold.dart'
    show FushiMastheadScaffold;
import 'package:fushi/src/utils/components/fushi_page_masthead.dart'
    show
        FushiMastheadActionGroup,
        FushiMastheadTrailingScope,
        fushiMastheadItemsWithTrailing,
        FushiMastheadRole,
        fushiMastheadCompact,
        fushiMastheadRoleOf,
        fushiPageTitleTextStyle,
        kFushiMastheadActionExtent,
        kFushiMastheadActionGap;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show fushiFloatingPillDecoration, kFushiFloatingTopBarOverflowHysteresis;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_bar_cluster.dart'
    show FushiAppleBarCluster;
import 'package:fushi/src/utils/components/glass/fushi_apple_scroll_chrome.dart'
    show fushiNotificationDrivesPageChrome;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/glass/fushi_native_material.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/system_transparency.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show
        GlassColorWell,
        GlassContainer,
        LiquidRoundedRectangle,
        LiquidRoundedSuperellipse;
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';

// ── 「玻璃」设计系统的共享原语 ────────────────────────────────────────────
//
// 共享组件在 [isGlassDesign] 为 true 时换成 `liquid_glass_widgets` 组件族，
// MD3 分支一行不动。下面几个原语给本文件与 settings_shared / adaptive_* 共用。

/// 玻璃组件的形状：按 Fushi 圆角令牌取左上角半径的连续曲率超椭圆。
LiquidRoundedSuperellipse fushiGlassShapeOf(BorderRadius radius) =>
    LiquidRoundedSuperellipse(borderRadius: radius.topLeft.x);

/// 玻璃背衬：把一层玻璃画在 [child] **背后**（Stack 的兄弟层），而不是把
/// [child] 包进玻璃。
///
/// 存在的理由是**结构恒定**：导航栏 / 工具条底下挂着带 GlobalKey 的子树，
/// 若按「是否玻璃」把它们包进 / 拆出 GlassContainer，设计系统或材质一切换，
/// 整棵子树就在同一帧里被重挂（LayoutBuilder 里还会触发 framework 的
/// `_elements.contains(element)` 断言，Mac 调试版红屏）。这里外层永远是同一个
/// Stack、[child] 永远在同一个槽位，切换时只换背景槽里的那一层。
///
/// [enabled] 为 false（MD3）时背景槽是空盒，布局与绘制都与不包时一致
/// （passthrough：[child] 拿到的约束与不包时一字不差）。
class FushiGlassBackdrop extends StatelessWidget {
  const FushiGlassBackdrop({
    required this.child,
    required this.enabled,
    super.key,
    this.borderRadius = BorderRadius.zero,
    this.tint,
    this.prominent = false,
  });

  final Widget child;
  final bool enabled;
  final BorderRadius borderRadius;

  /// 玻璃着色；null = 主题默认（surfaceContainerHigh 色阶）。
  final Color? tint;

  /// 静态主表面（导航栏、顶栏）在液态档用 premium 渲染。
  final bool prominent;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.passthrough,
      children: <Widget>[
        Positioned.fill(
          child: enabled
              ? IgnorePointer(
                  child: GlassContainer(
                    // premium 档必须自带 LiquidGlassLayer（BUG-2957）。
                    useOwnLayer: true,
                    shape: fushiGlassShapeOf(borderRadius),
                    quality: fushiGlassQuality(context, prominent: prominent),
                    settings: tint == null
                        ? null
                        : fushiGlassSettings(context, tint: tint),
                    child: const SizedBox.expand(),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        child,
      ],
    );
  }
}

/// 玻璃设计系统下的按压高亮层：给没有自带交互外观的实色行（设置行、分组
/// 折叠头、可点卡片）一个 iOS 单元格口径的按下反馈——systemFill 灰底（不是
/// MD3 的墨水涟漪）。只旁观指针，不进手势竞技场。
class FushiGlassPressHighlight extends StatefulWidget {
  const FushiGlassPressHighlight({
    required this.child,
    super.key,
    this.borderRadius,
  });

  final Widget child;
  final BorderRadius? borderRadius;

  @override
  State<FushiGlassPressHighlight> createState() =>
      _FushiGlassPressHighlightState();
}

class _FushiGlassPressHighlightState extends State<FushiGlassPressHighlight> {
  bool _pressed = false;

  void _set(bool value) {
    if (_pressed == value || !mounted) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final Color pressedColor = appleColorsOf(context).fill;
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedContainer(
        duration: _pressed
            ? Duration.zero
            : fushiMotionDuration(context, Durations.short3),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: _pressed ? pressedColor : Colors.transparent,
          borderRadius: widget.borderRadius,
        ),
        child: widget.child,
      ),
    );
  }
}

class FushiCard extends StatefulWidget {
  const FushiCard({
    required this.child,
    super.key,
    this.padding,
    this.margin,
    this.color,
    this.borderColor,
    this.borderRadius,
    this.shape,
    this.selected = false,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.focusId,
    this.pressScale = true,
    this.grouped = false,
    this.clipBehavior = Clip.antiAlias,
    this.variant = FushiCardVariant.filled,
    this.tone = FushiCardTone.neutral,
    this.morph,
    this.stateLayer = true,
  });

  /// M3 卡片三类容器（填充 / 抬升 / 描边），默认填充。调用点显式 [color] /
  /// [borderColor] 仍优先。
  final FushiCardVariant variant;

  /// M3E 饱和配色变体：非 neutral 时底色换成对应 container 色块、卡内未显式
  /// 着色的文字与图标换成 onContainer（Apple 落到淡染底，见
  /// [fushiCardToneColors]）。
  final FushiCardTone tone;

  /// 是否做 M3E 交互形变（悬停内侧角 → 12、按下 / 选中 → 16，弹簧驱动）。
  /// null = 分组列表格（[grouped]）开、独立卡片关——M3E 的形变是列表分段的
  /// 语言，独立卡片的反馈是抬升 + 按压回弹。
  final bool? morph;

  /// false = 悬停 / 按下不画状态层（MD3 InkWell 透明、无水波；Apple 行不铺
  /// 底色）。封面卡（[shelfCoverCard]）用：卡面透明，状态层会在封面后面露出
  /// 一块底板，悬停反馈改由 FushiHoverLift 放大与材质扫光承担。
  final bool stateLayer;

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final Color? color;
  final Color? borderColor;
  final BorderRadius? borderRadius;

  /// MD3 卡面的完整外形（如 `shellShape(...)` 的平滑圆角）：给了就代替
  /// [borderRadius] 的圆弧角，卡面 / 裁剪 / 水波 / 按压层一律按它画，与卡内同形
  /// 的色块严丝合缝。不参与形变（[morph]）；描边仍按卡片状态叠上去。Apple 玻璃卡
  /// 自有连续曲率圆角，只读 [borderRadius]。
  final OutlinedBorder? shape;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 可点卡片按下时是否轻微下沉（[FushiPressScale]）。false = 两套设计系统都
  /// 不缩放，只留状态层 / 高亮反馈。
  final bool pressScale;

  /// 这张卡是分组列表里的一格（[FushiGroupedListItem] 等）或整组的底（设置分组卡
  /// `AdaptiveSettingsSurface`）。Apple 下 inset grouped 的单元格按下只高亮、不缩放
  /// （整组里单独一格缩一下会和上下格错开一道缝）；MD3 分段卡不受影响。
  ///
  /// 分组卡属于**内容层**：卡面按 [usesAppleContentLayer] 选——Fushi 设计（非墨水屏）
  /// 也画 Apple 的实色分组面（2026-12-15 用户：列表都用 Apple 实现），独立卡片
  /// （grouped = false）仍按 [isGlassDesign] 分两套。
  final bool grouped;

  /// 卡片是否把内容裁进自身圆角。封面卡（`shelfCoverCard`，底色透明、封面即
  /// 卡片）传 [Clip.none]：封面框自己裁圆角并画阴影，被卡片裁掉阴影就没了。
  final Clip clipBehavior;

  /// 桌面端鼠标右键（secondary tap）触发，通常映射到与 [onLongPress] 相同的
  /// 上下文菜单。触摸/手柄设备没有 secondary tap，故配线全平台无副作用。
  final VoidCallback? onSecondaryTap;
  final FushiFocusId? focusId;

  @override
  State<FushiCard> createState() => _FushiCardState();
}

class _FushiCardState extends State<FushiCard>
    with SingleTickerProviderStateMixin, StateResourceScope<FushiCard> {
  late final FushiFocusId _fallbackFocusId = FushiFocusId(
    'fushi-card-${identityHashCode(this)}',
  );

  /// M3E 交互形变 / 抬升的弹簧：0 静止、1 悬停、2 按下 / 选中。只在需要时
  /// 惰性创建（大多数卡片不可点，不该各挂一个 ticker）。
  FushiSpring? _spring;
  bool _hovered = false;
  bool _pressed = false;

  /// 点按回调：卡片在带色组件里时放进该组件的弹层来源里跑——这次点按经页面
  /// State 转弹的对话框 / 弹层也承接组件配色（见 `fushi_popup_origin.dart`）。
  VoidCallback? get _onTap => fushiPopupOriginTap(context, widget.onTap);

  bool get _interactive =>
      widget.onTap != null ||
      widget.onLongPress != null ||
      widget.onSecondaryTap != null;

  bool get _morphEnabled => widget.morph ?? widget.grouped;

  /// 是否需要弹簧驱动的视觉（形变或抬升卡的悬停投影）。
  bool get _animated =>
      _morphEnabled ||
      (widget.variant == FushiCardVariant.elevated && _interactive);

  double get _stateLevel {
    if (_pressed || widget.selected) return 2;
    if (_hovered) return 1;
    return 0;
  }

  FushiSpring _ensureSpring() => _spring ??= FushiSpring(
    vsync: this,
    initial: _stateLevel,
    spring: fushiExpressiveDefaultSpatial,
  );

  void _retarget() {
    if (!mounted || !_animated || !fushiMotionEnabled(context)) {
      return;
    }
    _ensureSpring().animateTo(
      _stateLevel,
      animate: fushiMotionEnabled(context),
    );
  }

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
    _retarget();
  }

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
    _retarget();
  }

  @override
  void didUpdateWidget(covariant FushiCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected && _spring != null) {
      // didUpdateWidget 在构建期：弹簧重定向挪到帧后（直接改 controller 会在
      // 构建中把子孙标脏），并补一帧确保回调真的跑。
      schedulePostFrame((_) => _retarget());
      SchedulerBinding.instance.ensureVisualUpdate();
    }
  }

  @override
  void dispose() {
    _spring?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool eink = isEinkTheme(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    // M3E 内容层卡片（2026-10-05 列表 / 卡片统一为 M3E）：
    // - 填充（默认）= surfaceContainerLow（tokens.surfaces.group）分层、20 圆角、
    //   无描边无阴影；抬升 = 同底 + level1 投影（悬停 level2）；描边 = surface 底
    //   + outlineVariant 1px；
    // - 饱和变体（[FushiCard.tone]）= xxxContainer 色块 + onXxxContainer 前景；
    // - 选中 = secondaryContainer 底（全局唯一的卡片选中口径）。
    final FushiCardColors? toneColors = fushiCardToneColors(
      context,
      widget.tone,
    );
    final Color baseColor =
        toneColors?.container ??
        (widget.variant == FushiCardVariant.outlined && !eink
            ? scheme.surface
            : tokens.surfaces.group);
    final Color effectiveColor =
        widget.color ??
        (widget.selected ? tokens.surfaces.selected : baseColor);
    final Color? foreground = widget.color == null && widget.selected && !eink
        ? scheme.onSecondaryContainer
        : (widget.color == null ? toneColors?.onContainer : null);
    final BorderRadius baseRadius =
        widget.borderRadius ??
        const BorderRadius.all(Radius.circular(kFushiMd3CardRadius));
    // eink 把所有 surface container 塌缩为背景色（theme_notifier eink scheme），
    // 卡片没有边就与页面融为一体；主题层只给裸 Card 补了描边（CardThemeData），
    // FushiCard 在这里自己补。选中态加粗到 2px——eink 下 selected 填充色同样
    // 塌缩，边宽是唯一可辨的选中信号。
    // 透明描边等于没有描边：不要让它占 1px 笔宽把内容（封面即卡片的封面）
    // 往里挤，造成卡片比卡槽窄 2px。
    final BorderSide side =
        widget.borderColor != null && widget.borderColor!.a > 0
        ? BorderSide(color: widget.borderColor!)
        : (eink
              ? BorderSide(
                  color: tokens.surfaces.outline,
                  width: widget.selected ? 2 : 1,
                )
              : widget.variant == FushiCardVariant.outlined
              ? BorderSide(color: scheme.outlineVariant)
              : BorderSide.none);
    Widget content = Padding(
      padding: widget.padding ?? EdgeInsets.all(tokens.spacing.card),
      child: widget.child,
    );
    // 前景层恒在（只换颜色）：按选中 / 配色增删这一层会让卡内子树整棵重挂。
    content = IconTheme.merge(
      data: IconThemeData(color: foreground),
      child: DefaultTextStyle.merge(
        style: TextStyle(color: foreground),
        child: content,
      ),
    );
    final bool appleSurface = widget.grouped
        ? usesAppleContentLayer(context)
        : isGlassDesign(context);
    final Widget card = appleSurface
        ? _buildGlassCard(context, content, toneColors: toneColors)
        : ContextMenuTrigger(
            // 右键菜单不再硬绑鼠标次按钮：改由绑定表决定哪个鼠标键唤出（默认仍是右键），
            // 用户把右键绑给页面动作时菜单自动让位。InkWell 只留 tap / longPress。
            onInvoke: contextMenuInvoker(widget.onSecondaryTap),
            child: Padding(
              padding: widget.margin ?? EdgeInsets.zero,
              // 可点的卡片按下即轻微下沉（2026-10 交互重做）：只旁观指针事件，不进
              // 手势竞技场，InkWell 的点击 / 长按语义不变；eink / 减弱动态效果下不包。
              // 分段列表格（grouped + 形变）的按压反馈是形变，不缩放（整组里单独
              // 一格缩一下会和上下格错开一道缝）。
              child: FushiPressScale(
                enabled:
                    widget.pressScale &&
                    !(widget.grouped && _morphEnabled) &&
                    (widget.onTap != null || widget.onLongPress != null),
                child: _buildMd3Surface(
                  context,
                  content: content,
                  color: effectiveColor,
                  baseRadius: baseRadius,
                  side: side,
                  eink: eink,
                  scheme: scheme,
                ),
              ),
            ),
          );
    if (widget.onTap == null) return card;
    if (FushiFocusRoot.maybeControllerOf(context) == null) return card;

    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _onTap?.call();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(
        id: widget.focusId ?? _fallbackFocusId,
        child: card,
      ),
    );
  }

  /// MD3（M3E）卡面：底色经状态时长渐变；圆角 / 投影跟随弹簧（形变卡悬停
  /// 内侧角 → 12、按下 / 选中 → 16；抬升卡悬停 level1 → level2）。树结构
  /// 恒定：不论是否形变 / 抬升，都是 AnimatedBuilder → AnimatedContainer →
  /// Material → (InkWell) → content。
  Widget _buildMd3Surface(
    BuildContext context, {
    required Widget content,
    required Color color,
    required BorderRadius baseRadius,
    required BorderSide side,
    required bool eink,
    required ColorScheme scheme,
  }) {
    final bool elevated = widget.variant == FushiCardVariant.elevated && !eink;
    // 弹簧在首次需要时以「当前状态」为初值建好，之后的悬停 / 按下才有过渡。
    if (_animated) _ensureSpring();
    // 动效关（墨水屏 / 减弱动态效果）或未首次交互时直接取状态值，不建弹簧。
    final Animation<double> level = _animated && fushiMotionEnabled(context)
        ? _spring!.animation
        : AlwaysStoppedAnimation<double>(_animated ? _stateLevel : 0);
    return AnimatedBuilder(
      animation: level,
      builder: (BuildContext context, Widget? _) {
        final double t = level.value;
        final BorderRadius radius = _morphEnabled
            ? fushiM3eMorphRadius(baseRadius, t)
            : baseRadius;
        final OutlinedBorder? fixedShape = widget.shape;
        final OutlinedBorder surfaceShape =
            fixedShape ?? RoundedRectangleBorder(borderRadius: radius);
        // 颜色走状态时长渐变（AnimatedContainer）；圆角 / 投影由弹簧逐帧给值，
        // AnimatedContainer 只在两帧之间补间，弹簧仍是形变节奏的唯一来源。
        return AnimatedContainer(
          duration: fushiMotionDuration(context, fushiMd3StateDuration),
          curve: fushiMd3StateCurve,
          decoration: ShapeDecoration(
            color: color,
            shape: surfaceShape.copyWith(side: side),
            shadows: elevated
                ? fushiM3eCardShadow(context, t.clamp(0.0, 1.0))
                : null,
          ),
          child: Material(
            type: MaterialType.transparency,
            shape: surfaceShape,
            clipBehavior: widget.clipBehavior,
            child: !_interactive
                ? content
                : InkWell(
                    onTap: _onTap,
                    onLongPress: widget.onLongPress,
                    onHover: _setHovered,
                    onHighlightChanged: _setPressed,
                    // 状态层 / 水波按卡片外形走：Material 裁剪时与之重合
                    // （像素不变），封面卡不裁剪时靠它保持圆角。
                    //
                    // 必须走 customBorder、不能传 borderRadius：形变卡的圆角
                    // 随弹簧逐帧变，InkWell 在 borderRadius 变化时会把悬停高亮
                    // **销毁重建**（从透明重新淡入），弹簧没停之前悬停变深一直
                    // 被拉回 0——鼠标在行间划过时变深要等形变走完才跟上（2026-11-20
                    // 反馈 #6）。customBorder 变化只原地更新已有高亮的外形。
                    customBorder: surfaceShape,
                    // 柔和状态层（悬停 8% / 按下 10% onSurface），水波
                    // 由外层 Material 裁在圆角里；墨水屏交回默认。
                    overlayColor: !widget.stateLayer
                        ? const WidgetStatePropertyAll<Color>(
                            Colors.transparent,
                          )
                        : eink
                        ? null
                        : fushiMd3ContentStateLayer(scheme),
                    splashFactory: widget.stateLayer
                        ? null
                        : NoSplash.splashFactory,
                    child: content,
                  ),
          ),
        );
      },
    );
  }

  /// 玻璃设计系统：Apple 26 的内容层卡片是**实色**而不是玻璃——底色
  /// secondarySystemGroupedBackground（调用点显式 color 优先）、连续曲率圆角
  /// （iOS ≈ 24 / 桌面 12，调用点显式 borderRadius 优先）、无描边无阴影。选中态
  /// 是强调色 1.5px 细描边（不是 MD3 的 tonal 色块）；按下是 systemFill 高亮。
  /// 焦点（外层 Actions + FushiFocusTarget）、右键菜单、按压下沉与 margin 和
  /// MD3 分支同一套，调用点的 key / focusId 不变。
  ///
  /// 点击面是 [FushiAppleRow]（同 MD3 的 InkWell）：没有 FushiFocusRoot 时它
  /// 自己就是 Tab 停靠点（Enter / 手柄 A → onTap，强调色焦点描边）；有焦点根时
  /// 交给外层 FushiFocusTarget，行自身不再取焦点（一卡一个停靠点）。
  Widget _buildGlassCard(
    BuildContext context,
    Widget content, {
    required FushiCardColors? toneColors,
  }) {
    final FushiAppleColors apple = appleColorsOf(context);
    // 配色变体（[FushiCard.tone]）的淡染底叠在实色组底上（不直接透到页面
    // 背景），调用点显式 color 仍优先；neutral 交回组底默认色。
    final Color? surfaceColor =
        widget.color ??
        (toneColors == null
            ? null
            : Color.alphaBlend(
                toneColors.container,
                apple.secondaryGroupedBackground,
              ));
    final BorderRadius radius =
        widget.borderRadius ?? FushiAppleMetrics.of(context).groupBorderRadius;
    final bool interactive = widget.onTap != null || widget.onLongPress != null;
    Widget body = content;
    if (interactive) {
      body = FushiAppleRow(
        onTap: _onTap,
        onLongPress: widget.onLongPress,
        selected: widget.selected,
        // 卡片选中靠下面的强调色描边，不铺选中底。
        selectedBackground: Colors.transparent,
        stateBackground: widget.stateLayer,
        focusable: FushiFocusRoot.maybeControllerOf(context) == null,
        borderRadius: radius,
        child: body,
      );
    }
    // 描边层恒在（只换颜色）：按选中态增删这一层会让卡片内容整棵重挂。
    final BorderSide outline = BorderSide(
      color:
          widget.borderColor ??
          (widget.selected ? apple.accent : Colors.transparent),
      width: widget.borderColor == null ? 1.5 : 1,
    );
    final OutlinedBorder? fixedShape = widget.shape;
    body = DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: fixedShape != null
          ? ShapeDecoration(shape: fixedShape.copyWith(side: outline))
          : BoxDecoration(
              borderRadius: radius,
              border: Border.fromBorderSide(outline),
            ),
      child: body,
    );
    return ContextMenuTrigger(
      onInvoke: contextMenuInvoker(widget.onSecondaryTap),
      child: Padding(
        padding: widget.margin ?? EdgeInsets.zero,
        // 分组单元格（[grouped]）只高亮不缩放，见 [FushiCard.grouped]。
        child: FushiPressScale(
          enabled:
              widget.pressScale &&
              !widget.grouped &&
              (widget.onTap != null || widget.onLongPress != null),
          child: FushiAppleGroupSurface(
            color: surfaceColor,
            borderRadius: radius,
            clipBehavior: widget.clipBehavior,
            child: body,
          ),
        ),
      ),
    );
  }
}

enum FushiListDensity { standard, compact }

/// 选中态高亮形状：fill = 满宽方角（平铺列表），pill = 内缩圆角（导航列表），
/// tonalPill = 形状同 pill、底色一律用柔和的 secondaryContainer（紧挨着正文长时间
/// 停留的列表：强调色实底太抢眼）。
enum FushiListItemSelectedShape { fill, pill, tonalPill }

/// 行所在的「分段卡」（每行自成一张圆角卡，见 `AdaptiveSettingsSection` 的 MD3
/// 分段排法）的圆角。[FushiListItem] 在这张卡里时状态层 / 选中底贴满整张卡、
/// 取卡的圆角：内缩是给平铺列表 / 对话框选择列表设计的（一块容器里多行，高亮
/// 不顶到容器边），放在独立分段卡里就成了「悬浮高亮比卡小一圈、圆角也对不上」
/// （用户 10-16）。
class FushiSegmentTileScope extends InheritedWidget {
  const FushiSegmentTileScope({
    required this.borderRadius,
    required super.child,
    super.key,
  });

  final BorderRadius borderRadius;

  static BorderRadius? radiusOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<FushiSegmentTileScope>()
      ?.borderRadius;

  @override
  bool updateShouldNotify(FushiSegmentTileScope oldWidget) =>
      borderRadius != oldWidget.borderRadius;
}

class FushiListItem extends StatefulWidget {
  const FushiListItem({
    required this.title,
    super.key,
    this.subtitle,
    this.leading,
    this.trailing,
    this.selected = false,
    this.selectedShape = FushiListItemSelectedShape.fill,
    this.onTap,
    this.minHeight,
    this.density = FushiListDensity.standard,
    this.padding,
    this.titleMaxLines = 1,
    this.subtitleMaxLines = 2,
    this.focusId,
    this.autofocus = false,
    this.isThreeLine = false,
  });

  /// 三行列表项（M3 three-line list item）：最小高 88，行首 / 行尾与标题顶对齐，
  /// 副标题默认放宽到两行。与单行（56）/ 双行（72，带副标题）构成三档高度。
  final bool isThreeLine;

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
  final FushiListItemSelectedShape selectedShape;
  final VoidCallback? onTap;
  final double? minHeight;
  final FushiListDensity density;
  final EdgeInsetsGeometry? padding;

  /// 标题最多几行，默认 1。
  ///
  /// BUG-1184 调查记录：曾把默认值改成 2（因为列表项承载的正是书名、视频名、词典名
  /// 这类长文本，单行 ellipsis 在窄屏上只看得到开头几个字）。**该改动已回退**：
  /// 本组件自身行高虽只有 minHeight 下限，但相当多调用点把它放在固定高度的容器里
  /// （golden `list_tile_narrow` 即在 150×80 的盒子里复现出 overflow 红条），窄容器
  /// 里标题一换行就会撑破父容器。所以放宽必须逐调用点显式进行——只在父容器高度自由
  /// 的地方传 `titleMaxLines: 2`，而不是改默认值连带影响每一个既有调用点。
  ///
  /// null = 不限行数：只给父容器高度自由、且截断会丢掉**唯一区分信息**的调用点
  /// （发现页同系列书名只在末尾差一个卷号，两行 ellipsis 恰好把卷号切掉）。
  final int? titleMaxLines;
  final int subtitleMaxLines;
  final FushiFocusId? focusId;

  /// 本行开屏即拿到键盘焦点（等价于框架 `ListTile.autofocus`）。
  ///
  /// BUG-1425：把裸 `ListTile` 收口到本组件时，唯一没有对应物的就是 `autofocus`。
  /// 焦点驱动纪律下它不是装饰——「打开对话框即落在正确的那一行，回车直接确认」
  /// （texthooker 窗口选择器的 BUG-1049 行为）全靠它。只在 [onTap] 非空、真正建出
  /// [InkWell] 焦点节点时有意义。
  final bool autofocus;

  @override
  State<FushiListItem> createState() => _FushiListItemState();
}

class _FushiListItemState extends State<FushiListItem> {
  late final FushiFocusId _fallbackFocusId = FushiFocusId(
    'fushi-list-item-${identityHashCode(this)}',
  );

  /// 按下中：M3E 列表行按下 / 选中时高亮块形变到 corner-large（16）。
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value || !mounted) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    // MD3 列表行（2026-10-04 卡片 / 列表统一）：选中 = secondaryContainer 底 +
    // onSecondaryContainer 前景，字重不变（选中信号是底色块，不是粗体彩字）。
    // 墨水屏 secondaryContainer 塌缩成背景色，保留原来的 primary 前景 + 加粗 +
    // 实描边（见下）三重信号，可读性不倒退。
    final Color color = widget.selected
        ? tokens.surfaces.selected
        : Colors.transparent;
    final Color selectedForeground = eink
        ? tokens.surfaces.primary
        : scheme.onSecondaryContainer;
    final bool boldSelected = widget.selected && eink;
    final Color primaryForeground = widget.selected
        ? selectedForeground
        : tokens.surfaces.onSurface;
    final Color secondaryForeground = widget.selected
        ? selectedForeground
        : tokens.surfaces.onVariant;
    final TextStyle titleStyle = tokens.type.listTitle.copyWith(
      color: primaryForeground,
      fontWeight: boldSelected
          ? FontWeight.w700
          : tokens.type.listTitle.fontWeight,
    );
    // 副标题 bodyMedium（MD3 列表规格；原来的 bodySmall 在两行列表里偏小）。
    final TextStyle subtitleStyle =
        (Theme.of(context).textTheme.bodyMedium ?? tokens.type.listSubtitle)
            .copyWith(
              color: secondaryForeground,
              fontWeight: boldSelected ? FontWeight.w600 : null,
            );
    final TextStyle metadataStyle = tokens.type.metadata.copyWith(
      color: secondaryForeground,
      fontWeight: boldSelected
          ? FontWeight.w700
          : tokens.type.metadata.fontWeight,
    );
    // 最小高 56，带副标题的两行行 72（MD3 one-line / two-line list item）。
    final double resolvedMinHeight =
        widget.minHeight ??
        switch (widget.density) {
          FushiListDensity.standard =>
            widget.isThreeLine
                ? 88
                : widget.subtitle != null
                ? 72
                : tokens.density.listMinHeight,
          FushiListDensity.compact => tokens.density.compactListMinHeight,
        };

    // 对话框面板里的行一律按圆角高亮排（MD3 规范的对话框选择列表），选中
    // 不再是顶到两边的整行色块。
    final bool pill =
        widget.selectedShape != FushiListItemSelectedShape.fill ||
        FushiDialogScope.of(context);
    // 状态层 / 选中底一律是内缩的 12 圆角块（不顶到容器边）：pill（导航 /
    // 对话框）内缩 8，平铺列表内缩 4——平铺行默认内边距同步减 4，文字起点仍在
    // 容器边 16 处，与分隔线、分组标题对齐。
    final BorderRadius? tileRadius = FushiSegmentTileScope.radiusOf(context);
    final double inset = tileRadius != null
        ? 0
        : pill
        ? tokens.spacing.gap
        : kFushiMd3RowInset;
    // M3E 列表行形变：静止 / 悬停 12（corner-medium），按下 / 选中 16
    // （corner-large）；墨水屏不形变。
    final BorderRadius highlightRadius =
        tileRadius ??
        BorderRadius.all(
          Radius.circular(
            (widget.selected || _pressed) && !eink
                ? FushiM3eShape.listActive
                : kFushiMd3RowRadius,
          ),
        );
    final double horizontalPadding = pill || tileRadius != null
        ? tokens.spacing.rowHorizontal
        : tokens.spacing.rowHorizontal - inset;
    final Widget content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: resolvedMinHeight),
      child: Padding(
        padding:
            widget.padding ??
            EdgeInsets.symmetric(
              horizontal: horizontalPadding,
              vertical: tokens.spacing.rowVertical,
            ),
        child: Row(
          crossAxisAlignment: widget.isThreeLine
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: <Widget>[
            if (widget.leading != null) ...<Widget>[
              // 行首图标 24、单色、无底（MD3 list leading icon）；要 M3E 形状底的
              // 调用点传 [FushiListLeadingIcon]。
              IconTheme.merge(
                data: IconThemeData(color: secondaryForeground, size: 24),
                child: widget.leading!,
              ),
              SizedBox(width: tokens.spacing.gap * 2),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  DefaultTextStyle.merge(
                    style: titleStyle,
                    maxLines: widget.titleMaxLines,
                    // 不限行时不能带 ellipsis：TextPainter 在 maxLines 为 null
                    // 时把省略号作用于**第一行**，「不限行」反而退化成单行。
                    overflow: widget.titleMaxLines == null
                        ? null
                        : TextOverflow.ellipsis,
                    child: widget.title,
                  ),
                  if (widget.subtitle != null)
                    Padding(
                      padding: EdgeInsets.only(top: tokens.spacing.gap / 4),
                      child: DefaultTextStyle.merge(
                        style: subtitleStyle,
                        maxLines: widget.isThreeLine
                            ? math.max(2, widget.subtitleMaxLines)
                            : widget.subtitleMaxLines,
                        overflow: TextOverflow.ellipsis,
                        child: widget.subtitle!,
                      ),
                    ),
                ],
              ),
            ),
            if (widget.trailing != null) ...<Widget>[
              SizedBox(width: tokens.spacing.gap + 4),
              DefaultTextStyle.merge(
                style: metadataStyle,
                child: IconTheme.merge(
                  data: IconThemeData(color: secondaryForeground),
                  child: widget.trailing!,
                ),
              ),
            ],
          ],
        ),
      ),
    );

    // 内容层（[usesAppleContentLayer]）：Apple 设计系统与 Fushi 设计都是 iOS 实色行，
    // 只有墨水屏走下面的 MD3 行（2026-12-15 用户：列表都用 Apple 实现）。
    if (usesAppleContentLayer(context)) {
      return _wrapFocus(context, _buildGlassTile(context, pill));
    }
    // **两态都画边框**，未选中时透明：BoxDecoration 的 border 会把子节点向内挤
    // 1px，只在选中时给边框会让同一行选中后比未选中高 2px（功能选择卡片在列表里
    // 逐行错位）。几何恒定，颜色才是唯一的选中信号。
    //
    // 非 eink 下选中边也保持透明：secondaryContainer 填充已经把选中态说清楚了，
    // 再叠一圈细边只是填充之上的第二条线。eink 下选中填充塌缩成背景色，边是唯一
    // 信号，那里保留并换成实描边色。
    final BoxBorder border = Border.all(
      color: widget.selected && eink
          ? tokens.surfaces.outline
          : Colors.transparent,
    );
    final Widget material = AnimatedContainer(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      margin: EdgeInsets.symmetric(horizontal: inset),
      decoration: BoxDecoration(
        color: color,
        borderRadius: highlightRadius,
        border: border,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: widget.onTap == null
            ? content
            : InkWell(
                onTap: widget.onTap,
                autofocus: widget.autofocus,
                onHighlightChanged: _setPressed,
                borderRadius: highlightRadius,
                // 柔和状态层（悬停 8% / 按下 10% onSurface）；墨水屏交回默认。
                overlayColor: eink ? null : fushiMd3ContentStateLayer(scheme),
                child: content,
              ),
      ),
    );
    return _wrapFocus(context, material);
  }

  /// 焦点包装：MD3 与玻璃两条分支共用同一套（Actions 在 FushiFocusTarget 之上，
  /// Enter / 手柄 A → [ActivateIntent] → onTap），focusId 与 key 不随设计系统变。
  Widget _wrapFocus(BuildContext context, Widget material) {
    if (widget.onTap == null) return material;

    final FushiFocusId effectiveFocusId = widget.focusId ?? _fallbackFocusId;
    final Widget target = Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap?.call();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(
        id: effectiveFocusId,
        // MD3 下 autofocus 落在 InkWell 上；玻璃行没有 InkWell，由焦点目标
        // 自己开屏取焦（Enter 同样经上面的 Actions 激活）。
        autofocus: widget.autofocus && usesAppleContentLayer(context),
        child: material,
      ),
    );
    if (FushiFocusRoot.maybeControllerOf(context) == null) return material;
    return target;
  }

  /// 玻璃设计系统：iOS inset grouped 的**实色行**（[FushiAppleRow]，不是玻璃）。
  /// 最小高 44（桌面 38；compact 密度再收 4）、左右 16、标题 17 label /
  /// 副标题 15 secondaryLabel（桌面 15 / 13）、行首图标强调色、行尾附件
  /// secondaryLabel；悬停 = tertiaryFill、按下 = systemFill。选中按列表性质
  /// 分两种（与设置侧栏 / 菜单同一口径）：
  /// - 导航型（[FushiListItemSelectedShape.pill]，不在对话框里）= 强调色实底 +
  ///   onAccent 图标 / 文字，圆角桌面 8 / 移动 12；
  ///   [FushiListItemSelectedShape.tonalPill] 同形，底 / 字换成 secondaryContainer 一对；
  /// - 选择型（平铺列表、对话框里的单选）= 不铺底、不加粗，行尾强调色对勾
  ///   （调用点没给 trailing 时自动补 [FushiAppleCheckmark]，给了就把它染成
  ///   强调色）。
  /// 标题行数、minHeight、padding 等调用点契约与 MD3 同。
  ///
  /// 焦点：有 FushiFocusRoot 时由 [_wrapFocus] 的焦点目标负责 Tab / Enter，行
  /// 自身不再是停靠点（一行一个停靠点）；没有焦点根时行自己可 Tab、Enter 激活。
  Widget _buildGlassTile(BuildContext context, bool pill) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final bool compact = widget.density == FushiListDensity.compact;
    final bool inDialog = FushiDialogScope.of(context);
    final bool navSelected = widget.selected && pill && !inDialog;
    final bool checkSelected = widget.selected && !navSelected;
    // 导航型选中行上的前景一律 onAccent（强调色实底上的反色）。
    final bool tonal =
        widget.selectedShape == FushiListItemSelectedShape.tonalPill;
    final Color? navForeground = !navSelected
        ? null
        : tonal
        ? Theme.of(context).colorScheme.onSecondaryContainer
        : apple.onAccent;
    final TextStyle titleStyle = metrics
        .titleStyle(context)
        .copyWith(
          fontSize: compact ? metrics.titleSize - 2 : null,
          color: navForeground,
        );
    final TextStyle subtitleStyle = metrics
        .subtitleStyle(context)
        .copyWith(
          fontSize: compact ? metrics.subtitleSize - 2 : null,
          color: navForeground?.withValues(alpha: 0.8),
        );
    final Widget? trailing =
        widget.trailing ?? (checkSelected ? const FushiAppleCheckmark() : null);
    final double minHeight =
        widget.minHeight ??
        (widget.isThreeLine
            ? metrics.rowMinHeight + 20
            : compact
            ? metrics.rowMinHeight - 4
            : metrics.rowMinHeight);
    final Widget content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Padding(
        padding:
            widget.padding ??
            EdgeInsets.symmetric(
              horizontal: metrics.rowHorizontal,
              vertical: compact ? metrics.rowVertical - 2 : metrics.rowVertical,
            ),
        child: Row(
          children: <Widget>[
            if (widget.leading != null) ...<Widget>[
              IconTheme.merge(
                data: IconThemeData(
                  color: navForeground ?? apple.accent,
                  size: metrics.leadingIconSize,
                ),
                child: widget.leading!,
              ),
              SizedBox(width: metrics.leadingGap),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  DefaultTextStyle.merge(
                    style: titleStyle,
                    maxLines: widget.titleMaxLines,
                    // 不限行时不能带 ellipsis（同 MD3 分支的说明）。
                    overflow: widget.titleMaxLines == null
                        ? null
                        : TextOverflow.ellipsis,
                    child: widget.title,
                  ),
                  if (widget.subtitle != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: DefaultTextStyle.merge(
                        style: subtitleStyle,
                        maxLines: widget.subtitleMaxLines,
                        overflow: TextOverflow.ellipsis,
                        child: widget.subtitle!,
                      ),
                    ),
                ],
              ),
            ),
            if (trailing != null) ...<Widget>[
              const SizedBox(width: 8),
              DefaultTextStyle.merge(
                style: subtitleStyle,
                child: IconTheme.merge(
                  data: IconThemeData(
                    color:
                        navForeground ??
                        (checkSelected ? apple.accent : apple.secondaryLabel),
                  ),
                  child: trailing,
                ),
              ),
            ],
          ],
        ),
      ),
    );
    final BorderRadius radius = pill || inDialog
        ? BorderRadius.circular(metrics.desktop ? 8 * metrics.scale : 12)
        : BorderRadius.zero;
    return Padding(
      padding: pill
          ? EdgeInsets.symmetric(horizontal: tokens.spacing.gap)
          : EdgeInsets.zero,
      child: FushiAppleRow(
        onTap: widget.onTap,
        selected: widget.selected,
        // 选择型选中不铺底（透明），悬停 / 按下照常反馈；导航型铺强调色实底。
        selectedBackground: !navSelected
            ? Colors.transparent
            : tonal
            ? tokens.surfaces.selected
            : apple.accent,
        focusable: FushiFocusRoot.maybeControllerOf(context) == null,
        autofocus: widget.autofocus,
        borderRadius: radius,
        child: content,
      ),
    );
  }
}

/// 搜索框形态层（[FushiSearchBar] 的底）。
///
/// @design dual —— MD3：40 高填充胶囊（large 档 56 的 M3 SearchBar）；Apple 设计系统：iOS 27 `tertiarySystemFill` 实色搜索
/// 胶囊（高 36、无描边、灰放大镜 / 占位字、有内容时灰色 ⊗），macOS 27 宽窗
/// 高 28、13pt（见 `FushiTextFieldControl` 的 Apple 分支）。
class FushiSearchField extends StatelessWidget {
  const FushiSearchField({
    required this.controller,
    required this.focusNode,
    required this.hintText,
    required this.onChanged,
    required this.onSubmitted,
    super.key,
    this.fieldKey,
    this.clearButtonKey,
    this.focusId,
    this.onClear,
    this.size = FushiSearchFieldSize.regular,
    this.trailing = const <Widget>[],
    this.leading,
    this.autofocus = false,
    this.keyboardType = TextInputType.text,
    this.hideAssistWhenFilled = false,
  });

  /// 有内容时收起输入辅助钮（移动端粘贴 / 桌面屏幕键盘），位置让给输入框；清空后
  /// 回来。窄屏上一行还要放别的动作时用，两套设计系统同一语义。
  final bool hideAssistWhenFilled;

  /// 软键盘类型。地址栏传 [TextInputType.url]：移动端给出带「/」「.」的网址键盘，
  /// 且不对网址做自动更正 / 首字母大写（[TextInputType.url] 下 autocorrect 关闭）。
  /// 提交动作仍是 [TextInputAction.search]（见下方 BUG-2620 的说明）。
  final TextInputType keyboardType;

  bool get _autocorrect => keyboardType != TextInputType.url;

  /// 替换前置放大镜的控件（M3E search bar 的 leading：返回箭头 / 菜单钮）。
  /// 为空时是放大镜。会被包进 [FushiSearchLeading]，两套设计系统都仍认得出
  /// 这是搜索框（胶囊形态不丢）。
  final Widget? leading;

  /// 挂载后自动取焦点（搜索页 / 搜索视图打开即可输入）。
  final bool autofocus;

  final Key? fieldKey;
  final Key? clearButtonKey;

  /// 尺寸档：[FushiSearchFieldSize.regular] 是工具条 / 行内搜索胶囊（MD3 40、
  /// Apple 36）；[FushiSearchFieldSize.large] 是页面顶部的独立搜索栏——MD3 按
  /// M3 SearchBar（56 高全圆角、24 前置图标、48 触控的尾部动作、bodyLarge），
  /// Apple iOS 档是大标题下的独立搜索栏（44 高、20 放大镜，
  /// [kFushiAppleSearchBarHeight]），macOS 档仍是 28 高的 NSSearchField。
  final FushiSearchFieldSize size;

  /// 尾部动作（排在清除 / 软键盘按钮之后），例如直达管理页的圆钮。large 档
  /// MD3 下每个动作给 48×48 触控区。
  final List<Widget> trailing;
  final FushiFocusId? focusId;
  final TextEditingController controller;
  final FocusNode focusNode;
  final String hintText;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback? onClear;

  /// 搜索框尾部按钮（清除 + 软键盘 / 粘贴），MD3 与 Apple 两条分支共用。
  List<Widget> _trailing(
    BuildContext context,
    TextEditingValue value, {
    bool large = false,
  }) {
    // large 档（MD3 SearchBar）：24 图标 + 12 内边距 = 48 触控区。
    final double iconSize = large
        ? kFushiSearchFieldLargeIconSize
        : kFushiSearchFieldIconSize;
    final EdgeInsets padding = large
        ? const EdgeInsets.all(12)
        : const EdgeInsets.all(4);
    // Apple（iOS 27 UISearchTextField / macOS 27 NSSearchField）：清除钮是灰色
    // 实心 ⊗（xmark.circle.fill），屏幕键盘 / 粘贴辅助钮同为灰色小图标、排在
    // 清除钮之后；macOS 宽窗的搜索框只有 28 高，图标再收一档。
    final bool apple = isGlassDesign(context);
    final bool appleDesktop = apple && FushiAppleMetrics.of(context).desktop;
    final double appleIconSize = appleDesktop
        ? 14 * fushiAppleMacScale(context)
        : 16;
    final Color? appleIconColor = apple
        ? appleColorsOf(context).secondaryLabel
        : null;
    final Widget? inputSuffix = _fushiTextFieldInputSuffix(
      context: context,
      controller: controller,
      onChanged: onChanged,
      iconSize: apple ? appleIconSize : iconSize,
      padding: apple ? const EdgeInsets.all(3) : padding,
      color: appleIconColor,
      revealOnFocus: focusNode,
    );
    return <Widget>[
      if (onClear != null && value.text.isNotEmpty)
        FushiIconButton(
          key: clearButtonKey,
          icon: apple ? CupertinoIcons.clear_circled_solid : FushiIcons.close,
          tooltip: t.clear,
          size: apple ? appleIconSize : iconSize,
          padding: apple ? const EdgeInsets.all(3) : padding,
          enabledColor: appleIconColor,
          padTouchTarget: true,
          onTap: () {
            onClear?.call();
            if (focusNode.canRequestFocus) {
              focusNode.requestFocus();
            }
          },
        ),
      if (inputSuffix != null &&
          !(hideAssistWhenFilled && value.text.isNotEmpty))
        inputSuffix,
      for (final Widget action in trailing)
        large
            ? ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                child: Center(widthFactor: 1, heightFactor: 1, child: action),
              )
            : action,
    ];
  }

  /// 提交的收尾：清 composing，移动端再收起软键盘（BUG-2686）。
  ///
  /// 焦点刻意**不**交出去：unfocus 之后 [FushiFocusRoot] 的被动修复会把焦点
  /// 还给登记过的搜索框（BUG-2620），移动端键盘随之再弹一次。所以只收键盘、
  /// 不交焦点——再点一下框（EditableText.requestKeyboard）键盘就回来。
  ///
  /// 收键盘必须排在 EditableText 自己的收尾**之后**：提交动作带 shouldUnfocus，
  /// 而焦点还在，它会在 onSubmitted 之后排一个 microtask 重建输入连接并 show
  /// （flutter#84240 的「开发者把焦点留住了就重置键盘」）。在这里同步 hide 会被
  /// 那次 show 覆盖——实测日志就是 hide → clearClient → setClient → show。
  /// 所以收键盘排到下一帧的后帧回调：帧总在 microtask 队列排空之后才开始，顺序
  /// 是确定的，不是靠等时间。后帧回调本身不调度帧，必须显式 scheduleFrame，否则
  /// 没有别的 setState 时它永远不跑。桌面端没有要收的软键盘，维持原样。
  void _finishSubmit() {
    controller.clearComposing();
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        if (!focusNode.hasFocus) return;
        unawaited(
          SystemChannels.textInput.invokeMethod<void>('TextInput.hide'),
        );
      })
      ..scheduleFrame();
  }

  /// MD3 large 档 = M3 SearchBar：56 高、28 圆角全胶囊、surfaceContainerHigh
  /// 填充、无描边；前置放大镜 24、尾部动作 48 触控区、bodyLarge 正文竖直居中。
  /// 聚焦不画 2px 主色描边（那是文本框的语言，SearchBar 没有），改用状态层：
  /// 悬停 8% / 聚焦 10% onSurface 叠在填充上，键盘焦点照样看得见。
  /// 墨水屏：无填充、1px onSurface 实线描边（聚焦 2px），不靠灰阶状态层。
  Widget _buildMd3Large(BuildContext context, TextEditingValue value) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final bool eink = isEinkTheme(context);
    final List<Widget> trailing = _trailing(context, value, large: true);
    final BorderRadius radius = BorderRadius.circular(
      kFushiSearchFieldLargeHeight / 2,
    );
    OutlineInputBorder border(BorderSide side) =>
        OutlineInputBorder(borderRadius: radius, borderSide: side);
    final BorderSide resting = eink
        ? BorderSide(color: cs.onSurface)
        : BorderSide.none;
    final Color base = cs.surfaceContainerHigh;
    final TextStyle text = (theme.textTheme.bodyLarge ?? const TextStyle())
        .copyWith(
          color: cs.onSurface,
          height: 1.25,
          leadingDistribution: TextLeadingDistribution.even,
        );
    final double largeHeight = math.max(
      kFushiSearchFieldLargeHeight,
      textLineHeight(context, text) + 12.0,
    );
    return SizedBox(
      height: largeHeight,
      child: TextField(
        key: fieldKey,
        controller: controller,
        focusNode: focusNode,
        autofocus: autofocus,
        style: text,
        textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(
          isDense: true,
          constraints: BoxConstraints(minHeight: largeHeight),
          hintText: hintText,
          hintStyle: text.copyWith(color: cs.onSurfaceVariant),
          filled: !eink,
          fillColor: eink
              ? null
              : WidgetStateColor.resolveWith((Set<WidgetState> states) {
                  if (states.contains(WidgetState.focused)) {
                    return Color.alphaBlend(
                      cs.onSurface.withValues(alpha: 0.10),
                      base,
                    );
                  }
                  if (states.contains(WidgetState.hovered)) {
                    return Color.alphaBlend(
                      cs.onSurface.withValues(alpha: 0.08),
                      base,
                    );
                  }
                  return base;
                }),
          hoverColor: Colors.transparent,
          border: border(resting),
          enabledBorder: border(resting),
          focusedBorder: border(
            eink ? BorderSide(color: cs.onSurface, width: 2) : BorderSide.none,
          ),
          prefixIcon: leading == null
              ? const Padding(
                  padding: EdgeInsetsDirectional.only(start: 16, end: 12),
                  child: FushiIcon(
                    FushiIcons.search,
                    size: kFushiSearchFieldLargeIconSize,
                  ),
                )
              : Padding(
                  // 48 触控的 leading 钮：4 + 48 + 4，与尾部动作对称。
                  padding: const EdgeInsetsDirectional.only(start: 4, end: 4),
                  child: FushiSearchLeading(child: leading!),
                ),
          prefixIconColor: cs.onSurfaceVariant,
          // 图标槽给满 56：InputDecorator 的容器高取图标槽与正文的较大者，
          // 只给 48 时容器是 48、贴在 56 盒子顶上，正文比胶囊中线高 4px。
          prefixIconConstraints: const BoxConstraints(
            minHeight: kFushiSearchFieldLargeHeight,
          ),
          suffixIcon: trailing.isEmpty
              ? null
              : Padding(
                  padding: const EdgeInsetsDirectional.only(end: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: trailing,
                  ),
                ),
          suffixIconColor: cs.onSurfaceVariant,
          suffixIconConstraints: const BoxConstraints(
            minHeight: kFushiSearchFieldLargeHeight,
          ),
          contentPadding: const EdgeInsetsDirectional.only(
            end: 16,
            top: 4,
            bottom: 4,
          ),
        ),
        keyboardType: keyboardType,
        autocorrect: _autocorrect,
        textInputAction: TextInputAction.search,
        onEditingComplete: _finishSubmit,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        selectionControls: fushiTextSelectionHandleControls(context),
        contextMenuBuilder: fushiEditableTextContextMenuBuilder,
        magnifierConfiguration: fushiTextMagnifierConfiguration(context),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget searchBar;
    if (isGlassDesign(context)) {
      // Apple 设计系统：内容层的搜索框是 systemFill 实色胶囊（UISearchBar 的
      // searchTextField，高 36），不是玻璃——玻璃只给浮在内容上的导航层。
      // 走 FushiTextFieldControl 的 Apple 分支（前缀放大镜 → 胶囊形态），与
      // 其它 Apple 输入框同一实现。fieldKey / 清除键 key / 焦点节点与 MD3 分支
      // 同一套；提交收尾与 MD3 一致（onEditingComplete 不交焦点）；物理回车的
      // 提交兜底在下面的 Focus 层，两条分支共用。
      searchBar = ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, value, _) {
          final List<Widget> trailing = _trailing(context, value);
          // iOS 27 搜索胶囊（tertiarySystemFill 实色、无描边、高 36）/ macOS 27
          // 宽窗搜索框（高 28）：形态全由 FushiTextFieldControl 认出前缀放大镜
          // 后给出（与设置页 / 库页页头的 CupertinoSearchTextField 同一套参数），
          // 这里只装配放大镜、灰色 ⊗ 清除钮与输入辅助钮。large 档在 iOS 档是
          // 大标题下的独立搜索栏（44 高，[FushiAppleLargeSearchScope]）。
          final Widget field = FushiTextFieldControl(
            key: fieldKey,
            controller: controller,
            focusNode: focusNode,
            autofocus: autofocus,
            decoration: InputDecoration(
              hintText: hintText,
              prefixIcon: leading == null
                  ? const FushiIcon(
                      FushiIcons.search,
                      size: kFushiSearchFieldIconSize,
                    )
                  : FushiSearchLeading(child: leading!),
              suffixIcon: trailing.isEmpty
                  ? null
                  : Row(mainAxisSize: MainAxisSize.min, children: trailing),
            ),
            keyboardType: keyboardType,
            autocorrect: _autocorrect,
            textInputAction: TextInputAction.search,
            onEditingComplete: _finishSubmit,
            onChanged: onChanged,
            onSubmitted: onSubmitted,
          );
          return size == FushiSearchFieldSize.large
              ? FushiAppleLargeSearchScope(child: field)
              : field;
        },
      );
    } else {
      searchBar = ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, value, _) {
          if (size == FushiSearchFieldSize.large) {
            return _buildMd3Large(context, value);
          }
          final List<Widget> trailing = _trailing(context, value);
          // MD3（2026-10-04 输入框统一）：与库页搜索同一枚填充胶囊——
          // fushiMd3FieldDecoration 认出前缀放大镜后给全圆角、surfaceContainerHigh
          // 填充、静止无描边、聚焦 2px 主色（墨水屏保留描边）。内边距收回 40 高
          // 的工具条尺度（helper 的搜索默认内边距是给更高的独立搜索框的）。
          final TextStyle fieldStyle = fushiFieldTextStyle(
            tokens.type.listTitle,
          );
          final double regularHeight = math.max(
            kFushiSearchFieldHeight,
            textLineHeight(context, fieldStyle) + 12.0,
          );
          final InputDecoration decoration =
              fushiMd3FieldDecoration(
                context,
                InputDecoration(
                  isDense: true,
                  hintText: hintText,
                  // 占位符与正文同字号、只换颜色（M3 规格；与 BUG-2973 对
                  // FushiTextField 的修法同一口径）：小一号的占位符在竖直居中的
                  // 单行里按基线对齐，会比正文偏下。
                  hintStyle: fieldStyle.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  prefixIcon: leading == null
                      ? const FushiIcon(
                          FushiIcons.search,
                          size: kFushiSearchFieldIconSize,
                        )
                      : FushiSearchLeading(child: leading!),
                  prefixIconConstraints: BoxConstraints(
                    minWidth: 48,
                    minHeight: regularHeight,
                  ),
                  suffixIcon: trailing.isEmpty
                      ? null
                      : Row(mainAxisSize: MainAxisSize.min, children: trailing),
                  suffixIconConstraints: const BoxConstraints(
                    minWidth: 32,
                    minHeight: 32,
                  ),
                  constraints: BoxConstraints(minHeight: regularHeight),
                ),
              )!.copyWith(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
              );
          return SizedBox(
            height: regularHeight,
            child: TextField(
              key: fieldKey,
              controller: controller,
              focusNode: focusNode,
              autofocus: autofocus,
              // 行距上下均分：bodyLarge 1.5 倍行高按比例分配时字形落在行盒
              // 中线下方约 2px（见 [fushiFieldTextStyle]）。
              style: fieldStyle,
              textAlignVertical: TextAlignVertical.center,
              decoration: decoration,
              keyboardType: keyboardType,
              autocorrect: _autocorrect,
              // 搜索框的提交动作必须显式声明：不声明时软键盘/IME 给的是
              // 「完成」，而 `TextInputAction.done` 的默认收尾是 unfocus——焦点
              // 一掉，[FushiFocusRoot] 的修复链又会把它以编程方式还回来，桌面端
              // 的 EditableText 对非点击获得的焦点整段选中，于是按下回车的观感
              // 就是「文字被全选、什么也没搜」（BUG-2620）。
              textInputAction: TextInputAction.search,
              // 给了 onEditingComplete 就不会走默认的 unfocus 收尾，焦点留在
              // 框里；onSubmitted 仍照常触发。composing 要自己清，移动端的软
              // 键盘也要自己收（见 [_finishSubmit]）。
              onEditingComplete: _finishSubmit,
              onChanged: onChanged,
              onSubmitted: onSubmitted,
              selectionControls: fushiTextSelectionHandleControls(context),
              contextMenuBuilder: fushiEditableTextContextMenuBuilder,
              magnifierConfiguration: fushiTextMagnifierConfiguration(context),
            ),
          );
        },
      );
    }
    // 触控平台的命中 / 语义区域至少 48（HBK-AUDIT-020）：regular 档外观仍是
    // 40 高的工具条胶囊，外面让出 4px 的上下边距给扩大的目标；桌面精确指针
    // （shrinkWrap）原样不动。
    //
    // 焦点登记要包在触控外扩层里面：环按登记锚点的盒子画，锚点必须是 40 高的
    // 可见胶囊，而不是外扩后的 48 高命中区，否则触控平台上环上下各偏出 4px。
    final Widget anchoredSearchBar =
        focusId == null || FushiFocusRoot.maybeControllerOf(context) == null
        ? searchBar
        : FushiFocusRegistration(
            id: focusId!,
            focusNode: focusNode,
            child: searchBar,
          );
    final Widget touchSearchBar = FushiTouchTargetPadding(
      child: anchoredSearchBar,
    );
    // 物理回车的兜底：提交动作本该由平台 text-input 桥转成 onSubmitted，但那条
    // 路要穿过 engine 的输入插件，桌面端一旦没走到，按回车就是「什么也没发生」，
    // 用户只能靠改动输入再等防抖才搜得出来（BUG-2620）。键事件这一层是确定性的，
    // 直接在这里认领裸回车并调 onSubmitted，handled 同时挡住重复提交。
    //
    // 两种情况必须放行：带修饰键的回车（不是提交语义），以及 IME 组字期间的回车
    // ——那一下是确认候选词，抢走它等于日文/中文输入法在搜索框里没法选词。
    final Widget submittable = Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey != LogicalKeyboardKey.enter &&
            event.logicalKey != LogicalKeyboardKey.numpadEnter) {
          return KeyEventResult.ignored;
        }
        if (HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isShiftPressed ||
            HardwareKeyboard.instance.isAltPressed ||
            HardwareKeyboard.instance.isMetaPressed) {
          return KeyEventResult.ignored;
        }
        if (!focusNode.hasFocus) return KeyEventResult.ignored;
        if (controller.value.composing.isValid) return KeyEventResult.ignored;
        onSubmitted(controller.text);
        // 有的移动端输入法把「搜索」键发成回车键事件而不是 editor action，
        // 走到这里的提交同样要收键盘。
        _finishSubmit();
        return KeyEventResult.handled;
      },
      child: touchSearchBar,
    );
    return submittable;
  }
}

/// 搜索框统一形态（2026-09，2026-10-04 改填充胶囊）：与三大媒体库页（书架 / 视频库 /
/// 游戏库）的工具条搜索框对齐——MD3 固定 40 高、填充全胶囊（静止无描边）、18px
/// 图标 + `isDense`；Apple 是高 36 的 systemFill 实色胶囊。
/// 此前 [FushiSearchField] 用的是 MD3 搜索条形态（高填充容器色、圆角 12、高约 56），
/// 导致同一导航里「发现」页与「全部视频」页两种外观，且比同行的筛选按钮更高。
///
/// 常量定义放在类之后：`m3e_design_system_static_test` 用 `class FushiSearchField`
/// 这个字面量当上一段切片的终点，插在类前会把这段注释卷进它的扫描面。
const double kFushiSearchFieldHeight = 40;

/// 触控平台（[ThemeData.materialTapTargetSize] 为 padded，即 Android / iOS）上把
/// [child] 的**实际命中与语义区域**撑到至少 [minHeight]×[minWidth]，外观尺寸不变：
/// 子组件按原尺寸居中，四周让出的空白里的触点转发到子组件最近的边上（文本框
/// 落点只沿出界的那一维收进边界，横向位置照旧）；外包一层语义容器，子组件
/// 未单独成节点的语义（文本框的点按 / 聚焦）合并进这枚至少 48 的节点。
/// 桌面精确指针（shrinkWrap）直接返回 [child]。父级给的是更紧的约束时让位于
/// 父级，不溢出（HBK-AUDIT-020）。
class FushiTouchTargetPadding extends StatelessWidget {
  const FushiTouchTargetPadding({
    super.key,
    required this.child,
    this.minHeight = kMinInteractiveDimension,
    this.minWidth = 0,
  });

  final Widget child;
  final double minHeight;
  final double minWidth;

  @override
  Widget build(BuildContext context) {
    if (Theme.of(context).materialTapTargetSize !=
        MaterialTapTargetSize.padded) {
      return child;
    }
    return Semantics(
      container: true,
      child: _FushiTouchTargetBox(
        minSize: Size(minWidth, minHeight),
        // 让出的边距里的触点会转发进 [child]：里面的紧凑动作钮据此把命中 /
        // 语义区域竖向撑满这条带（[FushiIconButton.padTouchTarget]）。
        child: FushiTouchTargetBand(height: minHeight, child: child),
      ),
    );
  }
}

class _FushiTouchTargetBox extends SingleChildRenderObjectWidget {
  const _FushiTouchTargetBox({required this.minSize, required Widget child})
    : super(child: child);

  final Size minSize;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFushiTouchTargetBox(minSize);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFushiTouchTargetBox renderObject,
  ) {
    renderObject.minSize = minSize;
  }
}

class _RenderFushiTouchTargetBox extends RenderShiftedBox {
  _RenderFushiTouchTargetBox(this._minSize) : super(null);

  /// 夹回子组件时离右 / 下边界留的距离（逻辑 px），让夹出的点落在开区间内。
  static const double _kEdgeInset = 0.5;

  Size _minSize;
  set minSize(Size value) {
    if (_minSize == value) return;
    _minSize = value;
    markNeedsLayout();
  }

  // 只放开高度下限：宽度约束原样交给子组件（工具条 / 整行搜索框靠父级的
  // 紧宽度撑满，放成松约束会改变它们的横向布局）。
  BoxConstraints _childConstraints(BoxConstraints constraints) =>
      constraints.copyWith(minHeight: 0);

  Size _sizeFor(BoxConstraints constraints, Size childSize) =>
      constraints.constrain(
        Size(
          math.max(childSize.width, _minSize.width),
          math.max(childSize.height, _minSize.height),
        ),
      );

  @override
  double computeMinIntrinsicWidth(double height) =>
      math.max(super.computeMinIntrinsicWidth(height), _minSize.width);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      math.max(super.computeMaxIntrinsicWidth(height), _minSize.width);

  @override
  double computeMinIntrinsicHeight(double width) =>
      math.max(super.computeMinIntrinsicHeight(width), _minSize.height);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      math.max(super.computeMaxIntrinsicHeight(width), _minSize.height);

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null) return constraints.smallest;
    return _sizeFor(
      constraints,
      child.getDryLayout(_childConstraints(constraints)),
    );
  }

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_childConstraints(constraints), parentUsesSize: true);
    size = _sizeFor(constraints, child.size);
    final BoxParentData parentData = child.parentData! as BoxParentData;
    parentData.offset = Alignment.center.alongOffset(
      Offset(size.width - child.size.width, size.height - child.size.height),
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (super.hitTest(result, position: position)) return true;
    final RenderBox? child = this.child;
    if (child == null || !size.contains(position)) return false;
    // 落在让出的边距里：沿出界的那一维把触点收进子组件边界，其余照旧。
    final Offset childOffset = (child.parentData! as BoxParentData).offset;
    final Offset local = position - childOffset;
    // 上限要收进开区间：[Size.contains] 不含右 / 下边界，夹到恰好等于宽 / 高
    // 的点不算命中，下沿那半截让出的边距就点不到（Codex 第五轮）。
    final Offset clamped = Offset(
      local.dx.clamp(0.0, math.max(0.0, child.size.width - _kEdgeInset)),
      local.dy.clamp(0.0, math.max(0.0, child.size.height - _kEdgeInset)),
    );
    final Offset shift = clamped - local;
    return result.addWithRawTransform(
      transform: Matrix4.translationValues(
        shift.dx - childOffset.dx,
        shift.dy - childOffset.dy,
        0,
      ),
      position: position,
      hitTest: (BoxHitTestResult result, Offset transformed) =>
          child.hitTest(result, position: transformed),
    );
  }
}

/// [FushiSearchField] 的尺寸档，见 [FushiSearchField.size]。
enum FushiSearchFieldSize { regular, large }

/// MD3 large 档（M3 SearchBar）的高度；Apple iOS 档的 large 见
/// [kFushiAppleSearchBarHeight]（44）。
const double kFushiSearchFieldLargeHeight = 56;

/// MD3 large 档的前置 / 尾部图标尺寸（M3 SearchBar 24dp）。
const double kFushiSearchFieldLargeIconSize = 24;

/// 搜索框内前缀/后缀图标尺寸。[FushiIconButton] 默认 24px 图标 + `spacing.gap` 内边距
/// 合计约 40 高，正好撑破 [kFushiSearchFieldHeight] 的内容区，故 trailing 按钮必须同时
/// 收窄 size 与 padding。
const double kFushiSearchFieldIconSize = 18;

class FushiTextField extends StatefulWidget implements FushiAppleFormRowField {
  const FushiTextField({
    super.key,
    this.controller,
    this.initialValue,
    this.focusNode,
    this.autofocus = false,
    this.readOnly = false,
    this.obscureText = false,
    this.hintText,
    this.labelText,
    this.suffixText,
    this.keyboardType = TextInputType.text,
    this.textInputAction,
    this.onChanged,
    this.onSubmitted,
    this.suffixIcon,
    this.prefixIcon,
    this.maxLines = 1,
    this.minLines,
    this.expands = false,
    this.textAlignVertical,
    this.style,
    this.contentPadding,
    this.focusId,
    this.variant = FushiTextFieldVariant.filled,
    this.size,
    this.helperText,
    this.errorText,
    this.maxLength,
    this.enabled,
    this.clearable = false,
    this.onClear,
    this.showObscureToggle = true,
    this.showInputAssist = true,
    this.inputFormatters,
    this.contextMenuBuilder,
    this.contentInsertionConfiguration,
    this.autocorrect = true,
    this.scrollPadding = const EdgeInsets.all(20),
  }) : assert(controller == null || initialValue == null);

  final TextEditingController? controller;
  final String? initialValue;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool readOnly;
  final bool obscureText;
  final String? hintText;
  final String? labelText;
  final String? suffixText;
  final TextInputType keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? suffixIcon;
  final Widget? prefixIcon;
  final int? maxLines;
  final int? minLines;
  final bool expands;
  final TextAlignVertical? textAlignVertical;
  final TextStyle? style;
  final EdgeInsetsGeometry? contentPadding;
  final FushiFocusId? focusId;

  /// M3E 文本框两类：filled（默认，填充底、静止无描边）/ outlined（透明底 +
  /// 1px outline 描边，标题骑在描边线上）。Apple 设计系统只有一种实色输入框，
  /// 两类同形。
  final FushiTextFieldVariant variant;

  /// 尺寸档（单行最小高度 40 / 48 / 56）；为空时按内容自然高度（历史行为）。
  final FushiInputSize? size;

  /// 帮助文本 / 错误文本（错误优先，错误态描边换 error 色）。
  final String? helperText;
  final String? errorText;

  /// 最大字数；给了就在右下角显示计数。
  final int? maxLength;
  final bool? enabled;

  /// 有内容时在尾部给清空钮（需要 [controller]）。清空后调 [onChanged] 与
  /// [onClear]。
  final bool clearable;
  final VoidCallback? onClear;

  /// [obscureText] 为真时在尾部给显隐切换钮（M3E 密码框）。
  final bool showObscureToggle;

  /// 尾部的输入辅助钮（移动端粘贴 / 桌面端软键盘）。只装几位数字的窄框（集号等）
  /// 关掉：辅助钮会占走一半宽度，粘贴对它也没有意义。
  final bool showInputAssist;
  final List<TextInputFormatter>? inputFormatters;

  /// 自定义长按 / 右键菜单（给了就整个替换默认菜单，调用方自己带上
  /// `editableTextState.contextMenuButtonItems`）；为空用设计系统默认菜单。
  final EditableTextContextMenuBuilder? contextMenuBuilder;

  /// 输入法插入的富内容（Android 键盘的剪贴板图片 / 贴图等）。
  final ContentInsertionConfiguration? contentInsertionConfiguration;

  /// 输入法自动纠错（URL / 主机名 / 路径等字段关掉）。
  final bool autocorrect;

  /// 聚焦 / 键盘弹出时把光标滚进可见区，光标四周至少留出的距离（字段下方还跟着
  /// 工具条时加大下边，免得工具条压在键盘下面）。
  final EdgeInsets scrollPadding;

  @override
  State<FushiTextField> createState() => _FushiTextFieldState();
}

class _FushiTextFieldState extends State<FushiTextField> {
  late final FocusNode _ownedFocusNode = FocusNode(
    debugLabel: widget.hintText ?? widget.labelText ?? 'fushi-text-field',
  );

  FocusNode get _effectiveFocusNode => widget.focusNode ?? _ownedFocusNode;

  /// 密码显隐：true = 遮挡（初值跟 [FushiTextField.obscureText]）。
  late bool _obscured = widget.obscureText;

  @override
  void didUpdateWidget(FushiTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.obscureText != widget.obscureText) {
      _obscured = widget.obscureText;
    }
  }

  @override
  void dispose() {
    _ownedFocusNode.dispose();
    super.dispose();
  }

  /// 尾部动作：调用方给的 suffixIcon 优先；否则 清空钮 / 密码显隐 / 输入辅助
  /// （软键盘 / 粘贴）按需排成一行。
  Widget? _buildSuffix(BuildContext context) {
    if (widget.suffixIcon != null) return widget.suffixIcon;
    final TextEditingController? controller = widget.controller;
    final bool editable = !widget.readOnly && (widget.enabled ?? true);
    if (isGlassDesign(context)) {
      return _buildAppleSuffix(context, controller, editable);
    }
    // 尺寸档下尾部钮收成紧凑尺寸（20 + 6 = 32），否则 48 的标准触控区会把
    // small（40）档撑高。
    final bool compact = widget.size != null;
    final double? iconSize = compact ? 20 : null;
    final EdgeInsets? padding = compact ? const EdgeInsets.all(6) : null;
    final Widget? assist = _fushiTextFieldInputSuffix(
      context: context,
      controller: editable && widget.showInputAssist ? controller : null,
      onChanged: widget.onChanged,
      iconSize: iconSize,
      padding: padding,
    );
    final bool toggle = widget.obscureText && widget.showObscureToggle;
    final bool clear = widget.clearable && editable && controller != null;
    if (!toggle && !clear) return assist;
    Widget row(bool hasText) => Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (clear && hasText)
          FushiIconButton(
            icon: FushiIcons.cancel,
            tooltip: t.clear,
            size: iconSize,
            padding: padding,
            padTouchTarget: true,
            onTap: () {
              controller.clear();
              widget.onChanged?.call('');
              widget.onClear?.call();
            },
          ),
        if (toggle)
          FushiIconButton(
            icon: _obscured ? FushiIcons.visibility : FushiIcons.visibilityOff,
            tooltip: _obscured
                ? t.text_field_password_show
                : t.text_field_password_hide,
            size: iconSize,
            padding: padding,
            padTouchTarget: true,
            onTap: () => setState(() => _obscured = !_obscured),
          ),
        if (assist != null) assist,
      ],
    );
    if (!clear) return row(false);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (BuildContext context, TextEditingValue value, Widget? _) =>
          row(value.text.isNotEmpty),
    );
  }

  /// Apple（iOS 27 UITextField / macOS 27 NSTextField）的尾部件：清除钮是灰色
  /// 实心 ⊗（`xmark.circle.fill`，tertiaryLabel），**编辑中**（字段聚焦且有内容）
  /// 才出现（`clearButtonMode = .whileEditing`）；屏幕键盘 / 粘贴辅助钮同为
  /// tertiaryLabel 小图标，也只在字段聚焦时出现。分组里的表单行
  /// （[FushiAppleFormRowScope]）默认带清除钮。图标按 Apple 档收小，不撑高行。
  Widget? _buildAppleSuffix(
    BuildContext context,
    TextEditingController? controller,
    bool editable,
  ) {
    final bool desktop = FushiAppleMetrics.of(context).desktop;
    final double iconSize = desktop ? 14 * fushiAppleMacScale(context) : 17;
    const EdgeInsets padding = EdgeInsets.all(3);
    final Color quiet = appleColorsOf(context).tertiaryLabel;
    final bool toggle = widget.obscureText && widget.showObscureToggle;
    final bool clear =
        (widget.clearable || FushiAppleFormRowScope.of(context)) &&
        editable &&
        controller != null &&
        !widget.obscureText;
    final bool assist =
        editable && widget.showInputAssist && controller != null;
    if (!toggle && !clear && !assist) return null;
    final Widget? assistButton = _fushiTextFieldInputSuffix(
      context: context,
      controller: assist ? controller : null,
      onChanged: widget.onChanged,
      iconSize: iconSize,
      padding: padding,
      padTouchTarget: false,
      color: quiet,
    );
    Widget row(bool active, bool hasText) => Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (clear && active && hasText)
          FushiIconButton(
            icon: CupertinoIcons.clear_circled_solid,
            tooltip: t.clear,
            size: iconSize,
            padding: padding,
            padTouchTarget: false,
            enabledColor: quiet,
            onTap: () {
              controller.clear();
              widget.onChanged?.call('');
              widget.onClear?.call();
              _effectiveFocusNode.requestFocus();
            },
          ),
        if (toggle)
          FushiIconButton(
            icon: _obscured ? FushiIcons.visibility : FushiIcons.visibilityOff,
            tooltip: _obscured
                ? t.text_field_password_show
                : t.text_field_password_hide,
            size: iconSize,
            padding: padding,
            padTouchTarget: false,
            enabledColor: appleColorsOf(context).secondaryLabel,
            onTap: () => setState(() => _obscured = !_obscured),
          ),
        if (assistButton != null && active) assistButton,
      ],
    );
    return FushiFieldFocusReveal(
      fieldFocus: _effectiveFocusNode,
      builder: (BuildContext context, bool active) => controller == null
          ? row(active, false)
          : ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder:
                  (BuildContext context, TextEditingValue value, Widget? _) =>
                      row(active, value.text.isNotEmpty),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool glass = isGlassDesign(context);
    final Widget? effectiveSuffix = _buildSuffix(context);
    final FushiInputSize? size = widget.size;
    final bool singleLine = !widget.expands && (widget.maxLines ?? 2) == 1;
    final TextStyle? style =
        widget.style ?? (glass ? null : tokens.type.listTitle);
    // 尺寸档的单行：竖直内边距 = (档高 − 行高) / 2，正文与占位符（同字号，
    // BUG-2973）恰好居中。InputDecoration.constraints 的最小高度只会把多出来
    // 的高度加在正文下方，不能用它居中。
    double? sizedVertical;
    if (size != null && singleLine && !glass) {
      final ThemeData theme = Theme.of(context);
      final TextPainter painter = TextPainter(
        text: TextSpan(
          text: 'Hg',
          style: (theme.textTheme.bodyLarge ?? const TextStyle()).merge(style),
        ),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      sizedVertical = math.max(
        0,
        (fushiInputSizeHeight(size) - painter.height) / 2,
      );
      painter.dispose();
    }
    // 2026-10-04 输入框统一：两套设计系统都走 FushiTextFormFieldControl。
    // - MD3：经 fushiMd3FieldDecoration 得到 surfaceContainerHigh 柔和填充、
    //   圆角 12、静止无描边、聚焦 2px 主色（以前这里自带常驻灰描边方框）；
    // - Apple：内容层的实色输入框（tertiaryFill、圆角 10、标签在框上方），
    //   不再是液态玻璃 GlassTextField；字号 / 占位色交给 Apple 默认，所以
    //   token 字体只在 MD3 下给。
    // 两条路都是 TextFormField 语义（initialValue / Form 校验照旧）。
    final Widget textField = FushiTextFormFieldControl(
      controller: widget.controller,
      initialValue: widget.initialValue,
      focusNode: _effectiveFocusNode,
      autofocus: widget.autofocus,
      readOnly: widget.readOnly,
      obscureText: widget.obscureText && _obscured,
      enabled: widget.enabled,
      maxLength: widget.maxLength,
      inputFormatters: widget.inputFormatters,
      contextMenuBuilder:
          widget.contextMenuBuilder ?? fushiEditableTextContextMenuBuilder,
      contentInsertionConfiguration: widget.contentInsertionConfiguration,
      autocorrect: widget.autocorrect,
      scrollPadding: widget.scrollPadding,
      keyboardType: widget.keyboardType,
      textInputAction: widget.textInputAction,
      maxLines: widget.expands ? null : widget.maxLines,
      minLines: widget.minLines,
      expands: widget.expands,
      textAlignVertical:
          widget.textAlignVertical ??
          (size != null && singleLine ? TextAlignVertical.center : null),
      style: style,
      decoration: InputDecoration(
        hintText: widget.hintText,
        labelText: widget.labelText,
        suffixText: widget.suffixText,
        helperText: widget.helperText,
        errorText: widget.errorText,
        border: switch (widget.variant) {
          FushiTextFieldVariant.filled => null,
          FushiTextFieldVariant.outlined => const FushiOutlinedFieldBorder(),
          FushiTextFieldVariant.embedded => const FushiEmbeddedFieldBorder(),
        },
        // 尺寸档：单行给最小高度（文字由 textAlignVertical 居中），多行只给
        // 下限，仍随内容长高（自适应高度）。
        // 尺寸档走 dense 布局：非 dense 的 InputDecorator 自带 48 的最小
        // 交互高度，small 档会被撑到 48。
        isDense: size != null ? true : null,
        constraints: size == null
            ? null
            : BoxConstraints(minHeight: fushiInputSizeHeight(size)),
        // 图标槽给满档高：InputDecorator 的容器高取图标槽与正文的较大者，
        // 槽比档高矮时容器贴在盒子顶上，正文偏离中线（同 FushiSearchField
        // large 档的处理）。
        suffixIconConstraints: size == null || !singleLine
            ? null
            : BoxConstraints(
                minWidth: 40,
                minHeight: fushiInputSizeHeight(size),
              ),
        prefixIconConstraints: size == null || !singleLine
            ? null
            : BoxConstraints(
                minWidth: 40,
                minHeight: fushiInputSizeHeight(size),
              ),
        // 占位符与正文同一字号 / 行高（M3 规格：placeholder 只换颜色）。
        // BUG-2973：此前用更小的 listSubtitle，InputDecorator 把占位符的首行
        // 基线对齐到正文首行基线，两种行高的 ascent 差让占位符整体下沉——
        // 多行占位符在框里偏下 5px、下边距只剩上边距的一半。
        hintStyle: glass
            ? null
            : (widget.style ?? tokens.type.listTitle).copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        labelStyle: glass ? null : tokens.type.metadata,
        floatingLabelStyle: glass ? null : tokens.type.sectionLabel,
        contentPadding:
            widget.contentPadding ??
            (glass
                ? null
                : EdgeInsets.symmetric(
                    horizontal: tokens.spacing.rowHorizontal,
                    vertical: sizedVertical ?? tokens.spacing.rowVertical,
                  )),
        suffixIcon: effectiveSuffix,
        prefixIcon: widget.prefixIcon,
      ),
      onChanged: widget.onChanged,
      onFieldSubmitted: widget.onSubmitted,
    );
    if (widget.focusId == null) return textField;
    if (FushiFocusRoot.maybeControllerOf(context) == null) return textField;
    return FushiFocusRegistration(
      id: widget.focusId!,
      focusNode: _effectiveFocusNode,
      child: textField,
    );
  }
}

/// [FushiTextField] 的 M3E 两类：filled（填充底）/ outlined（描边）。
enum FushiTextFieldVariant {
  filled,
  outlined,

  /// 不带底框：底色、描边与聚焦态由外层容器画（见 [FushiEmbeddedFieldBorder]）。
  embedded,
}

/// 输入框尺寸档（单行最小高度）：small 40 / medium 48 / large 56（M3 文本框
/// 默认 56；工具条 / 对话框里的紧凑输入用 40 / 48）。
enum FushiInputSize { small, medium, large }

/// [FushiInputSize] 的单行最小高度。
double fushiInputSizeHeight(FushiInputSize size) => switch (size) {
  FushiInputSize.small => 40,
  FushiInputSize.medium => 48,
  FushiInputSize.large => 56,
};

/// The input-assist suffix icon for a text field. On desktop (no system IME) it
/// opens the on-screen [showGamepadKeyboard]; on mobile it offers one-tap
/// clipboard paste (the system IME types, but paste otherwise needs a
/// long-press). [onChanged] is forwarded so a programmatic edit (on-screen
/// keyboard input or paste) still updates reactive fields — Flutter does not
/// fire `onChanged` on programmatic controller mutations.
/// [iconSize] / [padding] 为空时保持 [FushiIconButton] 的默认尺寸（[FushiTextField]
/// 等常规输入框沿用原样）；[FushiSearchField] 传紧凑值，否则默认按钮会撑破 40 高的
/// 搜索框内容区。
Widget? _fushiTextFieldInputSuffix({
  required BuildContext context,
  required TextEditingController? controller,
  ValueChanged<String>? onChanged,
  double? iconSize,
  EdgeInsets? padding,
  bool padTouchTarget = true,
  Color? color,
  FocusNode? revealOnFocus,
}) {
  if (controller == null) return null;
  // Apple（iOS / macOS 没有常驻的输入辅助钮）：给了字段焦点节点就只在字段聚焦
  // （或钮自己拿着焦点）时出现，不在每个框尾巴上常驻一枚键盘 / 粘贴图标。
  if (revealOnFocus != null && isGlassDesign(context)) {
    final Widget? button = _fushiTextFieldInputSuffix(
      context: context,
      controller: controller,
      onChanged: onChanged,
      iconSize: iconSize,
      padding: padding,
      padTouchTarget: padTouchTarget,
      color: color,
    );
    if (button == null) return null;
    return FushiFieldFocusReveal(
      fieldFocus: revealOnFocus,
      builder: (BuildContext context, bool active) =>
          active ? button : const SizedBox.shrink(),
    );
  }
  // 彩色色块里的字段：尾部钮跟指示线 / 标题同一档压暗的块前景色；其余用
  // [color]（Apple 搜索框的灰色辅助钮）或 IconButton 默认（M3 trailing icon =
  // onSurfaceVariant）。
  final Color? quiet =
      FushiFieldFillScope.foregroundOf(context)?.withValues(alpha: 0.72) ??
      color;
  final TargetPlatform platform = Theme.of(context).platform;
  final bool isDesktop =
      platform == TargetPlatform.windows ||
      platform == TargetPlatform.linux ||
      platform == TargetPlatform.macOS;
  if (isDesktop) {
    return FushiIconButton(
      icon: FushiIcons.keyboard,
      tooltip: t.on_screen_keyboard,
      enabledColor: quiet,
      size: iconSize,
      padding: padding,
      padTouchTarget: padTouchTarget,
      onTap: () =>
          showGamepadKeyboard(context, controller, onChanged: onChanged),
    );
  }
  return FushiIconButton(
    icon: FushiIcons.paste,
    tooltip: t.paste,
    enabledColor: quiet,
    size: iconSize,
    padding: padding,
    padTouchTarget: padTouchTarget,
    onTap: () async {
      if (await gamepadKeyboardPaste(controller)) {
        onChanged?.call(controller.text);
      }
    },
  );
}

/// 输入框尾部「只在编辑中出现」的件（Apple 的清除钮 / 输入辅助钮）：[builder]
/// 的 `active` = 字段 [fieldFocus] 聚焦，或这组件里的按钮自己拿着焦点（键盘 /
/// 手柄从字段 Tab 到按钮上时不消失）。整组挂在字段的 [TextFieldTapRegion] 里：
/// 点按钮不算「点到字段外」，桌面上不会先失焦把按钮收掉、点击落空。
///
/// 与设计系统无关的行为原语（外观由 [builder] 给）；目前只有 Apple 分支用。
class FushiFieldFocusReveal extends StatefulWidget {
  const FushiFieldFocusReveal({
    required this.fieldFocus,
    required this.builder,
    super.key,
  });

  final FocusNode fieldFocus;
  final Widget Function(BuildContext context, bool active) builder;

  @override
  State<FushiFieldFocusReveal> createState() => _FushiFieldFocusRevealState();
}

class _FushiFieldFocusRevealState extends State<FushiFieldFocusReveal>
    with StateResourceScope<FushiFieldFocusReveal> {
  bool _selfFocused = false;

  @override
  void initState() {
    super.initState();
    listenTo(widget.fieldFocus, _onFieldFocus, slot: #fieldFocus);
  }

  @override
  void didUpdateWidget(FushiFieldFocusReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fieldFocus != widget.fieldFocus) {
      listenTo(widget.fieldFocus, _onFieldFocus, slot: #fieldFocus);
    }
  }

  void _onFieldFocus() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return TextFieldTapRegion(
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (bool focused) => setState(() => _selfFocused = focused),
        child: widget.builder(
          context,
          widget.fieldFocus.hasFocus || _selfFocused,
        ),
      ),
    );
  }
}

class FushiSelectableChip extends StatelessWidget {
  const FushiSelectableChip({
    required this.label,
    required this.selected,
    required this.onSelected,
    super.key,
    this.avatar,
    this.leadingIcon,
    this.tooltip,
    this.focusId,
    this.allowLabelOverflow = false,
    this.iconOnly = false,
  });

  final String label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final Widget? avatar;
  final IconData? leadingIcon;
  final String? tooltip;
  final FushiFocusId? focusId;

  /// 仅图标模式（TODO-640）：置 true 时 chip 只渲染 [leadingIcon]、不显示文字标签，
  /// 把横排「图标 + 文字」压成紧凑「纯图标」（解决顶栏挤不下 / 显示不全）。文字说明
  /// 通过 hover / 长按 [Tooltip] 呈现：未显式传 [tooltip] 时回退用 [label] 作 tooltip，
  /// 保证图标语义可读。需要 [leadingIcon] 非空（否则退化为普通文字 chip）。

  /// 默认 false：标签单行 + 省略号（标签筛选条等密集横排，宽度受限时优先省略）。
  /// 置 true：标签不省略、按固有宽度完整渲染（横滑分类条等空间充裕、标签必须可读的
  /// 场景，如视频设置顶部分类条 TODO-556）。Material [ChoiceChip] 给 label 的约束
  /// 上界由 chip 自身布局推导（即便在横向无界滚动里也是有限值），故单纯靠无界宽度无法
  /// 避免省略；改 [Text.overflow] 为 visible + softWrap:false 才能让 chip 随固有宽度撑开。
  final bool allowLabelOverflow;

  /// 见构造器：仅图标模式（TODO-640），需 [leadingIcon] 非空才生效。
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    // E-ink：容器色双双塌缩到页面底色/前景，于是选中态既没有填充差异、边框还
    // 变成了底色——选中的 chip 比未选中的更没有边，是个负信号。反色填充是墨水
    // 屏上唯一稳定可辨的选中通道（与 segmentedButtonTheme / chipTheme 的处理
    // 同源）。
    // MD3（2026-10-04 chip 统一）：全胶囊、未选中 surfaceContainerHigh 柔和填充
    // 无描边，选中 secondaryContainer + 对勾（MD3 filter chip），与全胶囊按钮、
    // 填充输入框同一语言。
    final Color selectedFill = eink
        ? colors.onSurface
        : colors.secondaryContainer;
    final Color foreground = selected
        ? (eink ? colors.surface : colors.onSecondaryContainer)
        : tokens.surfaces.onSurface;
    // 仅图标模式（TODO-640）：图标当作 chip 的 label（不再放进 avatar + 文字），
    // chip 收成正方裸图标；需 leadingIcon 非空才生效，否则退化为普通文字 chip。
    final bool effectiveIconOnly = iconOnly && leadingIcon != null;
    final Widget? baseAvatar = effectiveIconOnly
        ? null
        : (avatar ??
              (leadingIcon == null
                  ? null
                  : FushiIcon(leadingIcon, size: 18, color: foreground)));
    // 有前导图标时选中 = 图标原位换成对勾（M3 filter chip），不走 RawChip 自带
    // 对勾：后者会在 avatar 上叠深色圆形 scrim（见 fushiChipLeadingCheckSwap）。
    // 槽宽不变，选中前后文字不位移。
    final Widget? effectiveAvatar = baseAvatar == null
        ? null
        : fushiChipLeadingCheckSwap(
            context,
            avatar: baseAvatar,
            selected: selected,
            checkColor: foreground,
          );
    final Widget labelWidget = effectiveIconOnly
        ? FushiIcon(leadingIcon, size: 18, color: foreground)
        : Text(
            label,
            maxLines: 1,
            softWrap: !allowLabelOverflow,
            overflow: allowLabelOverflow
                ? TextOverflow.visible
                : TextOverflow.ellipsis,
          );
    if (isGlassDesign(context)) {
      // Apple 设计系统：chip 是液态玻璃胶囊——未选中透明玻璃 + label 字，选中
      // 强调色着色玻璃 + 反色字（降低透明度时回落实色），与 FushiChoiceChip
      // 同一枚（fushiAppleChip）。外层已由 FushiFocusTarget 接管焦点时 chip 不再自带
      // 焦点节点。tooltip 规则与 MD3 分支相同。
      final bool wrapped =
          focusId != null && FushiFocusRoot.maybeControllerOf(context) != null;
      final Widget appleChip = fushiAppleChip(
        context,
        label: effectiveIconOnly
            ? FushiIcon(leadingIcon, size: 16)
            : Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        avatar: effectiveIconOnly
            ? null
            : (avatar ?? (leadingIcon == null ? null : FushiIcon(leadingIcon))),
        selected: selected,
        onTap: onSelected == null ? null : () => onSelected!(!selected),
        tooltip: tooltip ?? (effectiveIconOnly ? label : null),
        focusable: !wrapped,
      );
      return _wrapChipFocus(
        context,
        Semantics(selected: selected, child: appleChip),
      );
    }
    final ChoiceChip chip = ChoiceChip(
      avatar: effectiveAvatar,
      label: labelWidget,
      // 仅图标模式下 label 是 Icon，去掉 ChoiceChip 默认 label padding 让图标居中收紧。
      labelPadding: effectiveIconOnly ? EdgeInsets.zero : null,
      selected: selected,
      // MD3 filter chip 的选中信号是对勾；仅图标模式没有位置放它，有前导图标时
      // 对勾由前导槽原位替换（effectiveAvatar），只有纯文字 chip 用 RawChip 对勾。
      showCheckmark: !effectiveIconOnly && effectiveAvatar == null,
      checkmarkColor: foreground,
      selectedColor: selectedFill,
      backgroundColor: eink ? Colors.transparent : colors.surfaceContainerHigh,
      labelStyle: tokens.type.controlLabel.copyWith(color: foreground),
      side: eink
          ? BorderSide(color: selected ? colors.outline : colors.outlineVariant)
          : BorderSide.none,
      shape: const StadiumBorder(),
      visualDensity: VisualDensity.compact,
      // 视觉保持紧凑；触控命中与语义区由外层 FushiTouchTargetPadding 补到 48
      // （HBK-AUDIT-038）。不能改成 padded：RawChip 的 padded 命中区会被
      // VisualDensity.compact 的 -8 吃掉，只剩 40。
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onSelected: onSelected,
    );
    // 仅图标模式默认用 label 作 tooltip（图标语义靠 hover / 长按文字说明），
    // 显式 tooltip 优先。普通模式仍按传入 tooltip（null 则不包 Tooltip）。
    final String? effectiveTooltip =
        tooltip ?? (effectiveIconOnly ? label : null);
    // 触控平台（主题 padded）把命中 / 语义区补到 48 高，桌面精确指针原样。
    // MergeSemantics 把 chip 自带的点按 / 选中语义并进这枚 48 高的节点，否则
    // 无障碍点按目标仍是 chip 自身的 32 高节点。
    final Widget touchChip = MergeSemantics(
      child: FushiTouchTargetPadding(child: chip),
    );
    final Widget withTooltip = effectiveTooltip == null
        ? touchChip
        : Tooltip(message: effectiveTooltip, child: touchChip);
    return _wrapChipFocus(context, withTooltip);
  }

  Widget _wrapChipFocus(BuildContext context, Widget withTooltip) {
    if (focusId == null) return withTooltip;
    if (FushiFocusRoot.maybeControllerOf(context) == null) return withTooltip;
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onSelected?.call(!selected);
            return null;
          },
        ),
      },
      child: FushiFocusTarget(
        id: focusId!,
        enabled: onSelected != null,
        child: withTooltip,
      ),
    );
  }
}

class FushiActionChip extends StatelessWidget {
  const FushiActionChip({
    required this.label,
    required this.icon,
    required this.onPressed,
    super.key,
    this.focusId,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPressed;
  final FushiFocusId? focusId;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    if (isGlassDesign(context)) {
      // Apple：与 FushiSelectableChip 同一枚玻璃胶囊（fushiAppleChip），图标单色
      // 强调色——动作 chip 的「可点」信号落在图标上，不靠彩色底。
      final bool wrapped =
          focusId != null && FushiFocusRoot.maybeControllerOf(context) != null;
      return _wrapFocus(
        context,
        fushiAppleChip(
          context,
          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          avatar: FushiIcon(icon),
          iconTheme: IconThemeData(color: appleColorsOf(context).accent),
          onTap: onPressed,
          focusable: !wrapped,
        ),
      );
    }
    final bool eink = isEinkTheme(context);
    // MD3（2026-10-04 chip 统一）：tonal 胶囊——surfaceContainerHigh 填充、无
    // 描边、高 32，与 FushiSelectableChip 未选中态同一观感；墨水屏填充是抖动
    // 灰，保留描边。
    final OutlinedButton button = OutlinedButton.icon(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.primary,
        backgroundColor: eink ? null : colors.surfaceContainerHigh,
        side: eink ? BorderSide(color: colors.outlineVariant) : BorderSide.none,
        shape: const StadiumBorder(),
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: FushiIcon(icon, size: 18),
      label: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: tokens.type.controlLabel,
      ),
    );
    return _wrapFocus(context, button);
  }

  Widget _wrapFocus(BuildContext context, Widget button) {
    if (focusId == null) return button;
    if (FushiFocusRoot.maybeControllerOf(context) == null) return button;
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onPressed();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(id: focusId!, child: button),
    );
  }
}

enum FushiTagChipTone { filled, surface }

class FushiTagChip extends StatefulWidget {
  const FushiTagChip({
    required this.label,
    super.key,
    this.color,
    this.selected = false,
    this.dimmed = false,
    this.tone = FushiTagChipTone.filled,
    this.onTap,
    this.onDeleted,
    this.focusId,
    this.status,
  });

  final String label;
  final Color? color;
  final bool selected;
  final bool dimmed;
  final FushiTagChipTone tone;

  /// 语义状态（成功 / 警告 / 错误）：色相取 [fushiStatusColor]（MD3 harmonize
  /// 绿 / 橙 + error、Apple 系统色、墨水屏 onSurface）。设了就覆盖 [color] /
  /// [tone] 的配色：MD3 状态色 14% 淡底 + 状态色字，Apple 纯展示标签同样淡底 +
  /// 状态色字、可交互标签只在前置圆点上体现，墨水屏页面底 + 描边。
  final FushiStatusTone? status;
  final VoidCallback? onTap;
  final VoidCallback? onDeleted;
  final FushiFocusId? focusId;

  @override
  State<FushiTagChip> createState() => _FushiTagChipState();
}

class _FushiTagChipState extends State<FushiTagChip> {
  /// Stable derived id so a tappable chip is a gamepad/keyboard focus target by
  /// default — Stateful (not Stateless) so identityHashCode is stable across
  /// rebuilds. Mirrors FushiCard / FushiListItem.
  late final FushiFocusId _fallbackFocusId = FushiFocusId(
    'fushi-tag-chip-${identityHashCode(this)}',
  );

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    // eink：这里的每一档 alpha（0.44 / 0.88 / 0.2 / 0.12 / 0.4）在墨水屏上都是
    // 抖动灰，而 overlay 底又塌成页面底色——未选中的 surface chip 整个消失。
    // 一律实心：selected 反色（chipTheme 同款），未选中页面底色 + 描边，dimmed
    // 只保留文字不加透明。
    final bool eink = isEinkTheme(context);
    final Color tagColor = widget.color ?? colors.primary;
    if (isGlassDesign(context)) {
      return _wrapFocus(context, _buildGlass(context));
    }
    final Color baseColor =
        widget.color ??
        (widget.selected ? colors.primaryContainer : tokens.surfaces.overlay);
    final Color? statusColor = widget.status == null
        ? null
        : fushiStatusColor(context, widget.status!);
    final Color toneBackground = switch (widget.tone) {
      FushiTagChipTone.filled =>
        eink
            ? baseColor
            : widget.dimmed
            ? baseColor.withValues(alpha: 0.44)
            : baseColor.withValues(alpha: widget.color == null ? 1 : 0.88),
      FushiTagChipTone.surface =>
        eink
            ? (widget.selected ? colors.onSurface : colors.surface)
            : widget.selected
            ? tagColor.withValues(alpha: widget.dimmed ? 0.12 : 0.2)
            : tokens.surfaces.search.withValues(
                alpha: widget.dimmed ? 0.44 : 1,
              ),
    };
    final Color background = statusColor == null
        ? toneBackground
        : eink
        ? colors.surface
        : statusColor.withValues(alpha: widget.dimmed ? 0.08 : 0.14);
    final Color toneForeground = switch (widget.tone) {
      FushiTagChipTone.filled => _foregroundFor(toneBackground),
      FushiTagChipTone.surface =>
        eink
            ? (widget.selected ? colors.surface : colors.onSurface)
            : widget.dimmed
            ? colors.onSurface.withValues(alpha: 0.4)
            : colors.onSurface,
    };
    final Color foreground = statusColor == null
        ? toneForeground
        : widget.dimmed && !eink
        ? statusColor.withValues(alpha: 0.6)
        : statusColor;
    final BoxBorder? border = statusColor != null
        ? (widget.selected || eink
              ? Border.all(color: eink ? colors.outline : statusColor)
              : null)
        : widget.selected
        ? Border.all(
            color: widget.tone == FushiTagChipTone.surface
                ? tagColor
                : colors.primary,
          )
        : eink && widget.tone == FushiTagChipTone.surface
        ? Border.all(color: colors.outline)
        : null;
    final Text labelText = Text(
      widget.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: tokens.type.metadata.copyWith(
        color: foreground,
        fontWeight: FontWeight.w500,
      ),
    );
    // 可交互（点选 / 删除）的标签是全胶囊 chip；纯展示标签是圆角 6 的小标签
    // （MD3 小组件圆角），两者一眼分得开（2026-10-04 chip / 标签统一）。
    final BorderRadius radius = widget.onTap != null || widget.onDeleted != null
        ? _pillRadius
        : tokens.radii.chipRadius;
    final List<Widget> contentChildren = <Widget>[
      if (statusColor == null &&
          widget.tone == FushiTagChipTone.surface &&
          widget.color != null) ...<Widget>[
        DecoratedBox(
          decoration: BoxDecoration(
            color: widget.color,
            shape: BoxShape.circle,
          ),
          child: const SizedBox(width: 10, height: 10),
        ),
        SizedBox(width: tokens.spacing.gap * 0.625),
      ],
      Flexible(child: labelText),
      if (widget.onDeleted != null) ...<Widget>[
        SizedBox(width: tokens.spacing.gap * 0.375),
        InkWell(
          customBorder: const CircleBorder(),
          onTap: widget.onDeleted,
          child: FushiIcon(FushiIcons.close, size: 14, color: foreground),
        ),
      ],
    ];
    final Widget content = Row(
      mainAxisSize: MainAxisSize.min,
      children: contentChildren,
    );
    final Widget chip = AnimatedContainer(
      duration: fushiMotionDuration(context, fushiMd3StateDuration),
      curve: fushiMd3StateCurve,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacing.gap,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: radius,
        border: border,
      ),
      child: content,
    );
    final Widget surface = widget.onTap == null
        ? chip
        : Material(
            type: MaterialType.transparency,
            borderRadius: radius,
            child: InkWell(
              borderRadius: radius,
              onTap: widget.onTap,
              child: chip,
            ),
          );
    return _wrapFocus(context, surface);
  }

  /// MD3 可交互标签的全胶囊（2026-10-04 chip 统一，与胶囊按钮 / 筛选 chip 同一
  /// 语言）。
  static const BorderRadius _pillRadius = BorderRadius.all(
    Radius.circular(999),
  );

  /// Apple 设计系统：可交互标签与 FushiChoiceChip 同一枚液态玻璃胶囊
  /// （fushiAppleChip）：未选中透明玻璃，选中强调色着色玻璃；纯展示标签是
  /// 矮一号的实色灰胶囊。标签色
  /// 只体现在前面那颗圆点上，不再整块着色。纯展示标签不进焦点链；外层已由
  /// FushiFocusTarget 接管焦点时 chip 不再自带焦点节点。
  Widget _buildGlass(BuildContext context) {
    final bool interactive = widget.onTap != null || widget.onDeleted != null;
    final bool wrapped =
        interactive && FushiFocusRoot.maybeControllerOf(context) != null;
    final Color? statusColor = widget.status == null
        ? null
        : fushiStatusColor(context, widget.status!);
    final Color? dotColor = statusColor ?? widget.color;
    final Widget? dot = dotColor == null
        ? null
        : DecoratedBox(
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            child: const SizedBox(width: 8, height: 8),
          );
    if (!interactive) {
      // 纯展示标签：矮一号的胶囊（高约 22、左右 8、12 号 w500
      // secondaryLabel 字），与可交互 chip 区分开。不铺 systemFill 灰底
      // （用户 2026-10-04「很多地方有底色」：元信息胶囊不是内容卡），只留一圈
      // 发丝分隔线描边；选中换 label 色描边。语义状态标签换成状态色 15% 淡底
      // + 状态色字（iOS 状态徽标），不再加圆点。
      final FushiAppleColors apple = appleColorsOf(context);
      final Widget tag = Container(
        constraints: const BoxConstraints(minHeight: 22),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: statusColor?.withValues(alpha: 0.15),
          border: statusColor != null
              ? null
              : Border.all(
                  color: widget.selected
                      ? apple.secondaryLabel
                      : apple.separator,
                  width: 0.8,
                ),
          borderRadius: _pillRadius,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (dot != null && statusColor == null) ...<Widget>[
              SizedBox.square(dimension: 6, child: dot),
              const SizedBox(width: 5),
            ],
            Flexible(
              child: Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    (Theme.of(context).textTheme.labelMedium ??
                            const TextStyle())
                        .copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color:
                              statusColor ??
                              (widget.selected
                                  ? apple.label
                                  : apple.secondaryLabel),
                        ),
              ),
            ),
          ],
        ),
      );
      return widget.dimmed ? Opacity(opacity: 0.45, child: tag) : tag;
    }
    final Widget chip = fushiAppleChip(
      context,
      label: Text(widget.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      avatar: dot,
      selected: widget.selected,
      onTap: widget.onTap,
      onDeleted: widget.onDeleted,
      focusable: !wrapped,
    );
    // dimmed 是「这条标签当前不参与筛选」：整枚减淡，形状与颜色不变。
    return widget.dimmed ? Opacity(opacity: 0.45, child: chip) : chip;
  }

  Widget _wrapFocus(BuildContext context, Widget surface) {
    if (widget.onTap == null && widget.onDeleted == null) return surface;
    // Outside a FushiFocusRoot stay a bare tappable chip (zero overhead).
    if (FushiFocusRoot.maybeControllerOf(context) == null) return surface;
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap?.call();
            return null;
          },
        ),
        GamepadButtonIntent: CallbackAction<GamepadButtonIntent>(
          onInvoke: (GamepadButtonIntent intent) {
            if (intent.button != GamepadButton.x || widget.onDeleted == null) {
              return false;
            }
            widget.onDeleted!();
            return true;
          },
        ),
      },
      child: FushiFocusTarget(
        id: widget.focusId ?? _fallbackFocusId,
        child: surface,
      ),
    );
  }

  static Color _foregroundFor(Color background) {
    return ThemeData.estimateBrightnessForColor(background) == Brightness.dark
        ? Colors.white
        : Colors.black;
  }
}

class FushiBadge extends StatelessWidget {
  const FushiBadge({
    required this.icon,
    super.key,
    this.background,
    this.foreground,
    this.size = 14,
    this.padding,
  });

  final IconData icon;
  final Color? background;
  final Color? foreground;
  final double size;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    if (isGlassDesign(context)) {
      // Apple：内容层的实色小徽章（tertiaryFill 灰底、同尺寸同圆角），图标单色
      // secondaryLabel——不是着色玻璃，也不是彩色底块。调用方显式给的底色 /
      // 前景色照用。
      final FushiAppleColors apple = appleColorsOf(context);
      return Container(
        padding: padding ?? EdgeInsets.all(tokens.spacing.gap / 2),
        decoration: BoxDecoration(
          // Apple 默认不垫 systemFill 底（SF Symbol 单色直接上屏）。
          color: background ?? Colors.transparent,
          borderRadius: tokens.radii.chipRadius,
        ),
        child: FushiIcon(
          icon,
          size: size,
          color: foreground ?? apple.secondaryLabel,
        ),
      );
    }
    return Container(
      padding: padding ?? EdgeInsets.all(tokens.spacing.gap / 2),
      decoration: BoxDecoration(
        color: background ?? colors.primaryContainer,
        borderRadius: tokens.radii.chipRadius,
      ),
      child: FushiIcon(
        icon,
        size: size,
        color: foreground ?? colors.onPrimaryContainer,
      ),
    );
  }
}

/// 窗口高度低于此值时 MD3 对话框头部收紧（见 [FushiModalSheetFrame]）。
const double _kMd3DialogHeaderCompactHeight = 480;

class FushiModalSheetFrame extends StatelessWidget {
  const FushiModalSheetFrame({
    required this.body,
    super.key,
    this.title,
    this.subtitle,
    this.leadingIcon,
    this.footer,
    this.maxHeightFactor,
    this.bodyPadding,
    this.footerPadding,
    this.scrollable = false,
  });

  final Widget body;
  final String? title;
  final String? subtitle;
  final IconData? leadingIcon;
  final Widget? footer;
  final double? maxHeightFactor;
  final EdgeInsetsGeometry? bodyPadding;
  final EdgeInsetsGeometry? footerPadding;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool glassDesign = isGlassDesign(context);
    // 放在对话框面板里（FushiDialogFrame 包了 [FushiDialogScope]）时按对话框
    // 规范排：底部动作区不再压分隔线；底部区包 [FushiDialogActionScope]，
    // Apple 下取消类文字按钮画成系统灰胶囊。作底部 sheet 用时维持原样。
    final bool inDialog = FushiDialogScope.of(context);
    // Apple 不画 leadingIcon、MD3 对话框里没标题时也不画，只剩图标时就没有头部。
    final bool hasHeader = (glassDesign || inDialog)
        ? (title != null || subtitle != null)
        : _hasHeader;
    final List<Widget> children = <Widget>[
      if (hasHeader) _buildHeader(context, tokens, colors),
      _buildBody(tokens),
      if (footer != null) ...<Widget>[
        // 弹层统一（2026-10-04）：MD3 sheet 底部动作区不压分隔线（墨水屏保留，
        // 它靠线分区），四周 24、动作靠右（MD3 规范）；Apple 维持细分隔线。
        if (inDialog || (!glassDesign && !isEinkTheme(context)))
          const SizedBox.shrink()
        else if (glassDesign)
          const FushiDividerControl(height: 1)
        else
          Divider(height: 1, thickness: 1, color: tokens.surfaces.outline),
        Padding(
          padding:
              footerPadding ??
              (inDialog || glassDesign
                  ? EdgeInsets.fromLTRB(
                      tokens.spacing.page,
                      0,
                      tokens.spacing.page,
                      tokens.spacing.page,
                    )
                  : const EdgeInsets.fromLTRB(24, 16, 24, 24)),
          child: FushiDialogActionScope(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: footer!,
            ),
          ),
        ),
      ],
    ];

    final Widget sheet = SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    final double? heightFactor = maxHeightFactor;
    if (heightFactor == null) return sheet;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * heightFactor,
      ),
      child: sheet,
    );
  }

  bool get _hasHeader =>
      title != null || subtitle != null || leadingIcon != null;

  Widget _buildHeader(
    BuildContext context,
    FushiDesignTokens tokens,
    ColorScheme colors,
  ) {
    if (isGlassDesign(context)) return _buildAppleHeader(context, tokens);
    final bool inDialog = FushiDialogScope.of(context);
    if (inDialog) return _buildMd3DialogHeader(context, tokens, colors);
    final Widget text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (title != null)
          Text(
            title!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: tokens.type.listTitle.copyWith(fontWeight: FontWeight.w600),
          ),
        if (subtitle != null)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacing.gap / 2),
            child: Text(
              subtitle!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: tokens.type.listSubtitle,
            ),
          ),
      ],
    );

    // MD3 sheet 头部左右 24（2026-10-04 弹层统一，MD3 规范内边距）；顶部已有
    // 拖动条的 48 交互区，不再叠 24。
    return Padding(
      padding: EdgeInsets.fromLTRB(
        24,
        tokens.spacing.gap,
        24,
        tokens.spacing.gap,
      ),
      child: Row(
        children: <Widget>[
          // 2026-10-04：去掉 primaryContainer 彩色底块——几乎所有弹层头部都顶着
          // 一枚彩色方块，用户点名嫌丑。MD3 的 sheet 头部图标是无底单色
          // （onSurfaceVariant），只做标题前的语义提示。
          if (leadingIcon != null) ...<Widget>[
            FushiIcon(leadingIcon, color: colors.onSurfaceVariant, size: 20),
            SizedBox(width: tokens.spacing.gap + 4),
          ],
          Expanded(child: text),
        ],
      ),
    );
  }

  /// Apple 头部（macOS 26 sheet）：标题 15 / 17 semibold label 靠左，可选
  /// 一行 13 号 secondaryLabel 说明。[leadingIcon] 不画——左上角的彩色图标
  /// 方块是 MD3 的语汇，Apple 的 sheet 只有文字标题。
  Widget _buildAppleHeader(BuildContext context, FushiDesignTokens tokens) {
    final FushiAppleColors apple = appleColorsOf(context);
    final bool compact = fushiAppleCompact(context);
    final double macScale = fushiAppleMacScale(context);
    final TextTheme tt = Theme.of(context).textTheme;
    final double pad = compact ? 20 * macScale : 24;
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, pad, pad, tokens.spacing.gap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (title != null)
            Text(
              title!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: (tt.titleMedium ?? const TextStyle()).copyWith(
                fontSize: compact ? 15 * macScale : 17,
                fontWeight: FontWeight.w600,
                height: 1.3,
                letterSpacing: 0,
                color: apple.label,
              ),
            ),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                subtitle!,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: (tt.bodySmall ?? const TextStyle()).copyWith(
                  fontSize: 13,
                  height: 1.35,
                  color: apple.secondaryLabel,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// MD3 对话框头部：有图标且有标题时按规范把单色图标（24，secondary，无底
  /// 块）居中放在标题上方、标题随之居中；没有标题时不单独画图标（孤零零的
  /// 图标压在左对齐正文上方只是噪音）。标题 22 w600 onSurface，说明 14
  /// onSurfaceVariant，四周 24。
  Widget _buildMd3DialogHeader(
    BuildContext context,
    FushiDesignTokens tokens,
    ColorScheme colors,
  ) {
    final TextTheme tt = Theme.of(context).textTheme;
    // 矮窗口（桌面小窗 / 横屏手机）里规范头部（24 内边距 + 两行 22 号标题 +
    // 图标）能吃掉近百像素，把正文挤到放不下自身控件而溢出。矮于阈值时收紧
    // 内边距、标题只留一行、不画居中图标，把高度让回正文。
    final bool compactHeight =
        MediaQuery.sizeOf(context).height < _kMd3DialogHeaderCompactHeight;
    final bool hero = !compactHeight && leadingIcon != null && title != null;
    final CrossAxisAlignment align = hero
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;
    final TextAlign textAlign = hero ? TextAlign.center : TextAlign.start;
    return Padding(
      padding: compactHeight
          ? const EdgeInsets.fromLTRB(24, 16, 24, 8)
          : const EdgeInsets.fromLTRB(24, 24, 24, 16),
      child: Column(
        crossAxisAlignment: align,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (hero) ...<Widget>[
            // M3E：图标 hero 带形状库装饰底（9 瓣饼干 + secondaryContainer）。
            FushiDialogHeroIcon(icon: leadingIcon, size: 56),
            const SizedBox(height: 16),
          ],
          if (title != null)
            Text(
              title!,
              maxLines: compactHeight ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              textAlign: textAlign,
              style: (tt.headlineSmall ?? const TextStyle()).copyWith(
                fontSize: 22,
                fontWeight: FontWeight.w600,
                height: 1.27,
                color: colors.onSurface,
              ),
            ),
          if (subtitle != null)
            Padding(
              padding: EdgeInsets.only(top: title != null ? 8 : 0),
              child: Text(
                subtitle!,
                maxLines: compactHeight ? 1 : 3,
                overflow: TextOverflow.ellipsis,
                textAlign: textAlign,
                style: (tt.bodyMedium ?? const TextStyle()).copyWith(
                  fontSize: 14,
                  height: 1.5,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBody(FushiDesignTokens tokens) {
    final Widget padded = Padding(
      padding: bodyPadding ?? EdgeInsets.zero,
      child: body,
    );
    // The body is always [Flexible] so it is bounded by the sheet's height
    // constraint rather than overflowing the Column. The only difference is who
    // provides the scroll viewport: with [scrollable] the frame wraps it in a
    // SingleChildScrollView; without it the caller supplies its own scroller
    // (ListView/SingleChildScrollView) which then scrolls within the bound.
    // Returning a non-flexible body here let a caller-scroller take its full
    // intrinsic height and overflow on short screens (HBK-AUDIT, switch dialog).
    return Flexible(
      child: scrollable ? SingleChildScrollView(child: padded) : padded,
    );
  }
}

class FushiDialogFrame extends StatelessWidget {
  const FushiDialogFrame({
    required this.child,
    super.key,
    this.maxWidth = 420,
    this.maxHeightFactor = 0.82,
    this.insetPadding,
    this.padding = EdgeInsets.zero,
    this.scrollable = true,
    this.appleLiquidGlass = false,
  });

  final Widget child;
  final double maxWidth;
  final double maxHeightFactor;

  /// Apple 设计系统下面板用真·液态玻璃（厚档 + premium 渲染，见
  /// [FushiAppleDialogPanel.liquidGlass]），而不是默认的近实色面板。只给内容
  /// 本身就是「浮在页面上的预览」、文字不多的对话框（右键详情）用；系统降低
  /// 透明度时自动回落实色。MD3 不受影响。
  final bool appleLiquidGlass;

  /// 对话框与屏幕边缘的留白。null = 按屏宽自适应（见 [_resolveInsetPadding]）。
  ///
  /// BUG-1184：此前默认硬编码 `horizontal: 40`。窄屏上这 80px 是纯损失——320dp 的
  /// 手机上对话框正文只剩 240px，再扣掉 [FushiModalSheetFrame] 的头部内边距和
  /// 52px 的图标徽标，标题只剩约 144px，于是几乎所有对话框标题都被省略成「…」。
  /// 40 这个值只对宽屏合理（且宽屏本来就被 [maxWidth] 420 兜住，边距几乎不起作用），
  /// 真正需要它自适应的恰恰是窄屏。少数已经手动传 `tokens.spacing.card` 绕开该默认
  /// 值的调用点即是佐证——现在默认值自己就做对了，不必每处再记得覆盖。
  final EdgeInsets? insetPadding;
  final EdgeInsetsGeometry padding;
  final bool scrollable;

  /// 屏幕越窄，边距越小：320dp 上取 16（与卡片内边距同级），随屏宽线性放大到宽屏
  /// 的 40 为止。用比例而非断点，避免在某个宽度上突然跳变。
  ///
  /// 横屏矮窗口（横屏手机）再经 [fushiCompactLandscapeInset] 收紧（含调用方显式传的
  /// 边距），把高度还给内容（拍板台 MANKlxTTpV）。
  EdgeInsets _resolveInsetPadding(Size screenSize) {
    final double screenWidth = screenSize.width;
    final EdgeInsets base =
        insetPadding ??
        EdgeInsets.symmetric(
          horizontal: screenWidth.isFinite
              ? (screenWidth * 0.05).clamp(16.0, 40.0)
              : 40.0,
          vertical: 24,
        );
    return fushiCompactLandscapeInset(screenSize, base);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Size screenSize = MediaQuery.sizeOf(context);
    final double screenHeight = screenSize.height;
    final Widget padded = Padding(padding: padding, child: child);
    // 横屏矮窗口：宽度上限放宽、屏高比例封顶取消（见 fushi_compact_landscape.dart）。
    final Widget body = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: fushiCompactLandscapeMaxWidth(screenSize, maxWidth),
        maxHeight:
            screenHeight *
            fushiCompactLandscapeHeightFraction(screenSize, maxHeightFactor),
      ),
      child: scrollable ? SingleChildScrollView(child: padded) : padded,
    );
    if (isGlassDesign(context)) {
      // Apple 设计系统：Dialog 只剩布局职责（insetPadding、键盘避让、语义），
      // 自身完全透明无阴影；表面是 macOS 26 sheet 式的实色面板（圆角 24、
      // 柔和大阴影，见 [FushiAppleDialogPanel]），面板内是菜单式列表选中。
      return Dialog(
        clipBehavior: Clip.none,
        insetPadding: _resolveInsetPadding(screenSize),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        child: FushiAppleDialogPanel(
          radius: 24,
          liquidGlass: appleLiquidGlass,
          child: body,
        ),
      );
    }
    // MD3：surfaceContainerHigh 面板（主题给）、圆角 28、无 tint；墨水屏下
    // 补一圈实描边（面板与背景同为白，边是唯一的边界）。毛玻璃：Dialog 自己
    // 的底色与 tint 让位，表面交给 FushiGlassSurface 画。面板内包
    // [FushiDialogScope]，列表行改用圆角选中高亮。
    final bool glass = glassMaterialOf(context) != FushiGlassMaterial.off;
    final bool eink = isEinkTheme(context);
    return Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: _resolveInsetPadding(screenSize),
      shape: RoundedRectangleBorder(
        borderRadius: tokens.radii.dialogRadius,
        side: eink
            ? BorderSide(color: Theme.of(context).colorScheme.outline)
            : BorderSide.none,
      ),
      backgroundColor: glass ? Colors.transparent : null,
      surfaceTintColor: Colors.transparent,
      child: FushiDialogScope(
        child: glass
            ? FushiGlassSurface(
                borderRadius: tokens.radii.dialogRadius,
                child: body,
              )
            : body,
      ),
    );
  }
}

enum FushiColorSwatchShape { block, dot }

class FushiColorSwatch extends StatelessWidget {
  const FushiColorSwatch({
    required this.color,
    super.key,
    this.size = 20,
    this.width,
    this.height,
    this.shape = FushiColorSwatchShape.block,
    this.selected = false,
    this.onTap,
    this.label,
    this.textColor,
    this.borderColor,
    this.overlay,
  });

  final Color color;
  final double size;
  final double? width;
  final double? height;
  final FushiColorSwatchShape shape;
  final bool selected;
  final VoidCallback? onTap;
  final String? label;
  final Color? textColor;
  final Color? borderColor;
  final Widget? overlay;

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context)) return _buildApple(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool isDot = shape == FushiColorSwatchShape.dot;
    final double resolvedWidth = width ?? size;
    final double resolvedHeight = height ?? size;
    final BorderRadius inkRadius = isDot
        ? BorderRadius.circular(resolvedHeight / 2)
        : tokens.radii.chipRadius;
    final BorderSide borderSide = BorderSide(
      color: selected ? colors.primary : borderColor ?? colors.outlineVariant,
      width: selected ? 3 : 1,
    );
    final Color foreground = _swatchForegroundFor(color);
    final Widget? swatchOverlay = selected
        ? FushiIcon(FushiIcons.check, color: foreground, size: 20)
        : overlay;
    final Widget swatch = SizedBox(
      width: resolvedWidth,
      height: resolvedHeight,
      child: AnimatedContainer(
        duration: fushiMotionDuration(context, fushiMd3StateDuration),
        curve: fushiMd3StateCurve,
        decoration: BoxDecoration(
          color: color,
          shape: isDot ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: isDot ? null : tokens.radii.chipRadius,
          border: Border.fromBorderSide(borderSide),
        ),
        child: swatchOverlay == null
            ? null
            : Center(
                child: IconTheme.merge(
                  data: IconThemeData(color: foreground, size: 20),
                  child: swatchOverlay,
                ),
              ),
      ),
    );
    return _buildSwatchInteractive(
      context,
      visual: swatch,
      inkRadius: inkRadius,
      selected: selected,
      onTap: onTap,
      label: label,
      textColor: textColor,
    );
  }
}

/// 设置行行尾的「当前颜色」指示（点整行打开取色对话框）。
///
/// - MD3：[FushiColorSwatch]（[shape] / [size] / [borderColor] 原样转交）。
/// - Apple：`liquid_glass_widgets` 1.30 的 [GlassColorWell]（iOS 27 UIColorWell：
///   彩虹色环 + 内圈色块，不带玻璃底座；用户 2026-12-16「液态玻璃新组件都用」）。
///   只做指示：点按与读屏都交给所在的行（行的 onTap 打开取色器、行标题即读屏
///   名），色环本身不进焦点链、不单独朗读、不接指针——库的色环即使没给
///   onPressed 也挂着一个不透明的点按识别器（onTapCancel 恒非空），会在手势竞技场
///   里吃掉行的点按，所以整个包进 [IgnorePointer]。
class FushiColorWell extends StatelessWidget {
  const FushiColorWell({
    required this.color,
    super.key,
    this.size = 24,
    this.shape = FushiColorSwatchShape.dot,
    this.borderColor,
  });

  final Color color;

  /// MD3 色样边长；Apple 色环是库的 iOS 27 定值（28pt）。
  final double size;

  /// MD3 色样形状（Apple 恒为圆形色环）。
  final FushiColorSwatchShape shape;

  /// MD3 色样描边色。
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    if (!isGlassDesign(context)) {
      return FushiColorSwatch(
        color: color,
        size: size,
        shape: shape,
        borderColor: borderColor,
      );
    }
    return IgnorePointer(
      child: ExcludeSemantics(
        child: ExcludeFocus(
          child: GlassColorWell(
            color: color,
            showGlassPlatter: false,
            enableHaptics: false,
          ),
        ),
      ),
    );
  }
}

/// Apple 选中环的线宽与环内间隙（iOS 颜色选择器 / UIColorWell 的选中态）。
const double _kAppleSwatchRingWidth = 2;
const double _kAppleSwatchRingGap = 2;

extension on FushiColorSwatch {
  /// Apple（iOS 26 颜色选择器）：色点本体 + 0.5pt 发丝描边（白 / 浅色色点在
  /// 浅底上也看得见轮廓）；选中时外圈一道 2pt 强调色环、环与色块之间 2pt
  /// 间隙——色块向内收、外框尺寸不变，不画对勾。dot = 圆、block = 圆角块。
  /// 按下反馈是整块变淡（见 [_buildSwatchInteractive] 的 Apple 分支）。
  Widget _buildApple(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final bool isDot = shape == FushiColorSwatchShape.dot;
    final double resolvedWidth = width ?? size;
    final double resolvedHeight = height ?? size;
    final double outerRadius = isDot ? resolvedHeight / 2 : 10;
    const double inset = _kAppleSwatchRingWidth + _kAppleSwatchRingGap;
    final double innerRadius = isDot
        ? resolvedHeight / 2
        : math.max(0, outerRadius - inset);
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    final Widget swatch = SizedBox(
      width: resolvedWidth,
      height: resolvedHeight,
      child: AnimatedContainer(
        duration: duration,
        curve: FushiMotion.standard,
        padding: EdgeInsets.all(selected ? inset : 0),
        decoration: BoxDecoration(
          shape: isDot ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: isDot ? null : BorderRadius.circular(outerRadius),
          border: Border.all(
            color: selected ? apple.accent : Colors.transparent,
            width: _kAppleSwatchRingWidth,
          ),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: color,
            shape: isDot ? BoxShape.circle : BoxShape.rectangle,
            borderRadius: isDot ? null : BorderRadius.circular(innerRadius),
            border: Border.all(
              color: borderColor ?? apple.separator,
              width: 0.5,
            ),
          ),
          child: overlay == null
              ? null
              : Center(
                  child: IconTheme.merge(
                    data: IconThemeData(
                      color: _swatchForegroundFor(color),
                      size: 20,
                    ),
                    child: overlay!,
                  ),
                ),
        ),
      ),
    );
    return _buildSwatchInteractive(
      context,
      visual: swatch,
      inkRadius: BorderRadius.circular(outerRadius),
      selected: selected,
      onTap: onTap,
      label: label,
      textColor: textColor,
    );
  }
}

/// Apple 下色块的按下反馈：按住整块降到 0.5 不透明度、松开 150ms 回升（iOS
/// `.plain` 按钮口径），不是水波。只旁观指针（[Listener]），点按由
/// [GestureDetector] 接；焦点 / 激活仍由外层 [FushiActivatableFocusTarget] 负责。
class _AppleSwatchPressDim extends StatefulWidget {
  const _AppleSwatchPressDim({
    required this.onTap,
    required this.child,
    this.onLongPress,
  });

  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  State<_AppleSwatchPressDim> createState() => _AppleSwatchPressDimState();
}

class _AppleSwatchPressDimState extends State<_AppleSwatchPressDim> {
  bool _pressed = false;

  void _set(bool value) {
    if (_pressed == value || !mounted) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: AnimatedOpacity(
            opacity: _pressed ? 0.5 : 1,
            duration: _pressed
                ? Duration.zero
                : fushiMotionDuration(context, Durations.short3),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Shared interactive wrapper for swatch widgets: InkWell ripple + a single
/// gamepad/keyboard focus stop + selection semantics + optional caption label.
///
/// [visual] is the bare painted swatch (it owns its own size/shape/border).
/// [inkRadius] clips the ripple. Factored out of [FushiColorSwatch] so
/// [FushiSchemeSwatch] inherits the EXACT focus-stop behaviour: under a
/// [FushiFocusRoot] the directional controller navigates ONLY between
/// registered FushiFocusTargets — a bare InkWell makes its own (unregistered)
/// Focus node, so gamepad/keyboard navigation skips the whole swatch row (the
/// theme picker was unreachable: "到不了主题的位置"). We register each swatch as a
/// single focus stop (A/Enter activates onTap), keeping the InkWell for
/// mouse/touch ripple but barring it from grabbing a competing focus node.
/// Off-root (mobile touch) the InkWell is unchanged.
Widget _buildSwatchInteractive(
  BuildContext context, {
  required Widget visual,
  required BorderRadius inkRadius,
  required bool selected,
  required VoidCallback? onTap,
  VoidCallback? onLongPress,
  String? label,
  Color? textColor,
}) {
  final Widget interactiveSwatch;
  if (onTap == null) {
    interactiveSwatch = visual;
  } else {
    final bool underFocusRoot =
        FushiFocusRoot.maybeControllerOf(context) != null;
    // Apple：按下整块变淡（[_AppleSwatchPressDim]），无 InkWell 水波 / 高亮层。
    final Widget inkSwatch = isGlassDesign(context)
        ? _AppleSwatchPressDim(
            onTap: onTap,
            onLongPress: onLongPress,
            child: visual,
          )
        : Material(
            color: Colors.transparent,
            borderRadius: inkRadius,
            child: InkWell(
              borderRadius: inkRadius,
              onTap: onTap,
              // TODO-928: 长按是鼠标/触摸语义；手柄/焦点路径走下面的
              // FushiActivatableFocusTarget（只有 onTap），长按在那里不生效，符合现状无障碍。
              onLongPress: onLongPress,
              canRequestFocus: !underFocusRoot,
              child: visual,
            ),
          );
    interactiveSwatch = underFocusRoot
        ? FushiActivatableFocusTarget(
            focusIdPrefix: 'color-swatch',
            onTap: onTap,
            child: inkSwatch,
          )
        : inkSwatch;
  }
  final Widget semanticSwatch = Semantics(
    button: onTap != null,
    selected: selected,
    child: interactiveSwatch,
  );
  if (label == null) return semanticSwatch;
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  return Column(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      semanticSwatch,
      SizedBox(height: tokens.spacing.gap / 2),
      Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: tokens.type.metadata.copyWith(
          color: textColor ?? tokens.surfaces.onSurface,
        ),
      ),
    ],
  );
}

/// Registers [child] as a single gamepad/keyboard focus stop whose A/Enter
/// ([ActivateIntent]) fires [onTap]. The [Actions] sits ABOVE the
/// [FushiFocusTarget] on purpose: the gamepad A path dispatches the intent at
/// the focused node's context (gamepad_service `_dispatchButton`), which finds
/// an Actions handler only by walking UP — so a handler placed *inside*
/// FushiFocusTarget (as [FushiFocusable] does) would never fire. Use this for
/// a discrete tap target whose own visual (e.g. an InkWell with
/// `canRequestFocus: false`) must stay mouse/touch-tappable without grabbing a
/// competing, unregistered focus node. Only meaningful under a [FushiFocusRoot].
class FushiActivatableFocusTarget extends StatefulWidget {
  const FushiActivatableFocusTarget({
    required this.onTap,
    required this.child,
    super.key,
    this.focusIdPrefix = 'tap-stop',
  });

  final VoidCallback onTap;
  final Widget child;
  final String focusIdPrefix;

  @override
  State<FushiActivatableFocusTarget> createState() =>
      _FushiActivatableFocusTargetState();
}

class _FushiActivatableFocusTargetState
    extends State<FushiActivatableFocusTarget> {
  late final FushiFocusId _focusId = FushiFocusId(
    '${widget.focusIdPrefix}-${identityHashCode(this)}',
  );

  @override
  Widget build(BuildContext context) {
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(id: _focusId, child: widget.child),
    );
  }
}

Color _swatchForegroundFor(Color background) {
  return ThemeData.estimateBrightnessForColor(background) == Brightness.dark
      ? Colors.white
      : Colors.black;
}

/// The four colours a [FushiSchemeSwatch] previews for a generated
/// [ColorScheme], in the order the swatch paints them:
/// `[text, background, button, menu]` =
/// `[onSurface, surface, primary, surfaceContainerHigh]`.
///
/// This answers "what does this theme actually look like?" the way a user
/// reads a UI: the **text colour** sitting on the **page background** (top-left
/// triangle, shown as a 「文」glyph) and the **button/accent colour** dropped on
/// a **popup-menu surface** (bottom-right triangle, shown as a dot). Surface vs
/// surfaceContainerHigh also keeps light/dark presets that share one seed
/// distinct (their backgrounds differ), and makes the three dark presets
/// readable apart at a glance instead of three near-identical dark circles.
List<Color> fushiSchemeSwatchColors(ColorScheme scheme) => <Color>[
  scheme.onSurface,
  scheme.surface,
  scheme.primary,
  scheme.surfaceContainerHigh,
];

/// A rounded-square swatch split on the diagonal to preview the four real
/// generated scheme colours instead of a single seed colour. The top-left
/// triangle paints the **page background** with the **text colour** as a 「文」
/// glyph (text-on-background contrast); the bottom-right triangle paints the
/// **popup-menu surface** with the **button/accent colour** as a dot
/// (button-on-menu). Used by the theme picker so each swatch accurately
/// predicts the applied theme; a single-colour seed swatch could not (e.g.
/// light/dark presets share one seed, the three dark presets look identical).
/// Single-colour swatches (tag colour, custom-colour preview) keep using
/// [FushiColorSwatch].
class FushiSchemeSwatch extends StatelessWidget {
  const FushiSchemeSwatch({
    required this.colors,
    super.key,
    this.size = 48,
    this.selected = false,
    this.onTap,
    this.onLongPress,
    this.overlay,
    this.borderColor,
  }) : assert(colors.length == 4, 'scheme swatch needs exactly 4 colours');

  /// `[text, background, button, menu]` — see [fushiSchemeSwatchColors].
  final List<Color> colors;
  final double size;
  final bool selected;
  final VoidCallback? onTap;

  /// TODO-928: 长按动作（鼠标/触摸语义）。自定义 swatch 用它「长按进编辑页」，
  /// 而单击统一为「切换主题」。手柄/焦点路径无长按（见 [_buildSwatchInteractive]），
  /// 故焦点用户的编辑入口另由可达的「编辑」图标按钮提供，不靠此回调。
  final VoidCallback? onLongPress;

  /// Centred badge icon for non-preset swatches (system = auto, custom = palette).
  final Widget? overlay;
  // TODO-1320: 主题卡片一律不带 caption 文字（无 label/textColor）——系统/预设/自定义
  // 所有 swatch 统一只显示完整对角预览、无底部多余文字。带文字标签的单色 swatch 仍走
  // FushiColorSwatch（它保留 label/textColor）。
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color textRole = colors[0];
    final Color backgroundRole = colors[1];
    final Color buttonRole = colors[2];
    final Color menuRole = colors[3];
    // 选中强调色：Apple 设计系统走 Apple 强调色，MD3 走 primary。
    final Color accent = isGlassDesign(context)
        ? appleColorsOf(context).accent
        : cs.primary;
    final Color onAccent = appleOnAccent(accent);
    final double radius = size * 0.24;
    // 微缩界面预览（用户 2026-10-04：主题图标重新设计）：页面底 + 顶栏（菜单面）
    // + 两条文字线（文字色）+ 强调色胶囊按钮，一眼看出「这套主题长什么样」，
    // 取代旧的对角分色 + 「文」字。色板之外隔 2px 留缝再套选中环（macOS 外观
    // 缩略图式），选中徽标在右上角；系统 / 自定义的提示图标在右下角。
    final Widget preview = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.square(size),
          painter: SchemeMiniUiPainter(
            textColor: textRole,
            backgroundColor: backgroundRole,
            buttonColor: buttonRole,
            barColor: menuRole,
          ),
        ),
      ),
    );
    Widget cornerBadge(Widget icon, Color bg, Color fg, double d) => Container(
      width: d,
      height: d,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
        border: Border.all(color: backgroundRole, width: 1.5),
      ),
      child: IconTheme.merge(
        data: IconThemeData(color: fg, size: d * 0.62),
        child: icon,
      ),
    );
    const double ring = 2;
    const double gap = 2;
    final Widget visual = SizedBox(
      width: size + 2 * (ring + gap),
      height: size + 2 * (ring + gap),
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          Positioned.fill(
            child: AnimatedContainer(
              duration: fushiMotionDuration(context, fushiMd3StateDuration),
              curve: fushiMd3StateCurve,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius + ring + gap),
                border: Border.all(
                  color: selected ? accent : Colors.transparent,
                  width: ring,
                ),
              ),
            ),
          ),
          Positioned(
            left: ring + gap,
            top: ring + gap,
            width: size,
            height: size,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(
                  color:
                      borderColor ?? cs.outlineVariant.withValues(alpha: 0.6),
                  width: 0.5,
                ),
              ),
              child: preview,
            ),
          ),
          if (overlay != null)
            Positioned(
              right: ring + gap + size * 0.06,
              bottom: ring + gap + size * 0.06,
              child: cornerBadge(
                overlay!,
                menuRole,
                _swatchForegroundFor(menuRole),
                size * 0.34,
              ),
            ),
          if (selected)
            Positioned(
              right: 0,
              top: 0,
              child: cornerBadge(
                const FushiIcon(FushiIcons.check),
                accent,
                onAccent,
                size * 0.36,
              ),
            ),
        ],
      ),
    );
    return _buildSwatchInteractive(
      context,
      visual: visual,
      inkRadius: BorderRadius.circular(radius + ring + gap),
      selected: selected,
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

/// Paints the diagonal scheme preview: the canvas is split corner-to-corner
/// (top-right -> bottom-left) into a top-left triangle filled with
/// [backgroundColor] (carrying a [textColor] 「文」 glyph) and a bottom-right
/// triangle filled with [menuColor] (carrying a [buttonColor] dot). This mirrors
/// how a user reads a theme: text on the page vs a button on a popup menu.
@visibleForTesting
class SchemeDiagonalPainter extends CustomPainter {
  const SchemeDiagonalPainter({
    required this.textColor,
    required this.backgroundColor,
    required this.buttonColor,
    required this.menuColor,
    required this.showGlyph,
    required this.textDirection,
  });

  final Color textColor;
  final Color backgroundColor;
  final Color buttonColor;
  final Color menuColor;
  final bool showGlyph;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()..style = PaintingStyle.fill;
    // Top-left triangle = page background (the card decoration already fills it,
    // but paint it explicitly so the painter is self-contained / testable).
    paint.color = backgroundColor;
    final Path topLeft = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(topLeft, paint);
    // Bottom-right triangle = popup-menu surface.
    paint.color = menuColor;
    final Path bottomRight = Path()
      ..moveTo(size.width, 0)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(bottomRight, paint);

    // Button/accent dot in the bottom-right triangle's centroid.
    final double dotRadius = size.shortestSide * 0.13;
    final Offset dotCenter = Offset(size.width * 0.68, size.height * 0.68);
    paint.color = buttonColor;
    canvas.drawCircle(dotCenter, dotRadius, paint);

    if (!showGlyph) return;
    // 「文」 glyph in the top-left triangle, in the text role, to show the real
    // text-on-background contrast of this theme.
    final TextPainter tp = TextPainter(
      text: TextSpan(
        text: '文',
        style: TextStyle(
          color: textColor,
          fontSize: size.shortestSide * 0.34,
          height: 1,
        ),
      ),
      textDirection: textDirection,
    )..layout();
    tp.paint(
      canvas,
      Offset(
        size.width * 0.30 - tp.width / 2,
        size.height * 0.30 - tp.height / 2,
      ),
    );
  }

  @override
  bool shouldRepaint(SchemeDiagonalPainter oldDelegate) =>
      oldDelegate.textColor != textColor ||
      oldDelegate.backgroundColor != backgroundColor ||
      oldDelegate.buttonColor != buttonColor ||
      oldDelegate.menuColor != menuColor ||
      oldDelegate.showGlyph != showGlyph ||
      oldDelegate.textDirection != textDirection;
}

class FushiPreviewSwitch extends StatelessWidget {
  const FushiPreviewSwitch({
    required this.trackColor,
    required this.thumbColor,
    super.key,
  });

  final Color trackColor;
  final Color thumbColor;

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context)) {
      // 纯预览：与设置页 Apple 开关同一枚 [FushiAppleSwitch]，恒为开；
      // onChanged 为 null = 纯展示（不吃手势、不进焦点遍历）。
      return FushiAppleSwitch(
        value: true,
        onChanged: null,
        activeTrackColor: trackColor,
        activeThumbColor: thumbColor,
      );
    }
    return Switch(
      value: true,
      onChanged: null,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      thumbColor: WidgetStatePropertyAll<Color>(thumbColor),
      trackColor: WidgetStatePropertyAll<Color>(trackColor),
    );
  }
}

class FushiPageHeader extends StatelessWidget {
  const FushiPageHeader({
    required this.title,
    super.key,
    this.subtitle,
    this.leading,
    this.actions = const <Widget>[],
    this.bottom,
    this.padding,
    this.compact = false,
    this.titleRevealed,
    this.search,
    this.menuAnchor,
  }) : titleWidget = null;

  /// 用任意组件占据页头主位。适合把分段导航直接放进页头动作同一行，避免再渲染
  /// 一个重复标题；自定义标题与 [subtitle] 互斥。
  const FushiPageHeader.customTitle({
    required Widget title,
    super.key,
    this.leading,
    this.actions = const <Widget>[],
    this.padding,
    this.compact = false,
    this.search,
    this.menuAnchor,
  }) : title = null,
       titleWidget = title,
       subtitle = null,
       bottom = null,
       titleRevealed = null;

  /// null = 标题恒显示；非 null = 标题随该值淡入 / 淡出（详情页：hero 里已有
  /// 大标题，顶栏标题等 hero 标题滚出视口再出现，避免同屏两个相同标题）。
  final bool? titleRevealed;

  /// 推出来的独立页（不在首页外壳里）的页头：标题 + 自动返回键。
  ///
  /// 返回键是 [FushiRouteBackButton]：Apple 设计系统下是 44 的圆形玻璃钮
  /// （SF chevron），MD3 下是 `arrow_back` 图标按钮（48 命中盒）；[onBack]
  /// 为 null 时 `Navigator.maybePop`，当前路由不能返回时不出现。标题走页头
  /// 自己的大标题字阶（Apple 粗体收字距）。用来替代各页手写的
  /// 「返回键 + titleLarge」Row。
  FushiPageHeader.route({
    required String this.title,
    super.key,
    this.subtitle,
    this.actions = const <Widget>[],
    this.bottom,
    this.padding,
    VoidCallback? onBack,
    Key? backButtonKey,
  }) : titleWidget = null,
       compact = false,
       titleRevealed = null,
       search = null,
       menuAnchor = null,
       leading = FushiRouteBackButton(key: backButtonKey, onPressed: onBack);

  final String? title;
  final Widget? titleWidget;
  final String? subtitle;
  final Widget? leading;
  final List<Widget> actions;
  final Widget? bottom;
  final EdgeInsetsGeometry? padding;
  final bool compact;

  /// 可展开搜索（库页单行页头，2026-10-14）：非 null 时动作首位自动加一颗恒外露
  /// 的 🔍（[fushiHeaderSearchButton]），点开后整行页头换成搜索栏
  /// （[FushiHeaderSearchBar]）——在库页外壳里由外壳的浮动工具栏行换，独立
  /// 使用时由本页头这一行换。
  final FushiHeaderSearchController? search;

  /// 跟着动作组走的常驻菜单锚点（库页「排序」菜单，一律是
  /// `FushiHeaderMenuAnchor` 或内部画它的组件）：铺满动作组，动作画在本行就
  /// 随本行、登记进外壳浮动工具栏就随那枚胶囊
  /// （[fushiHeaderActionsWithMenuAnchor]）。动作可能被收进 ⋯，菜单不能挂在
  /// 某颗按钮上；也不能锚在页头这一行——动作交给外壳时这一行只剩页签。弹出
  /// 位置由 `FushiHeaderMenuController` 按触发控件（按钮或 ⋯）定（BUG-4715）。
  final Widget? menuAnchor;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiHeaderSearchController? search = this.search;
    final List<Widget> actions = search == null
        ? this.actions
        : <Widget>[fushiHeaderSearchButton(search), ...this.actions];
    // TODO-667 / BUG-2402: 顶部留白按「页头主位是什么」先分两类，标题类再分三档。
    // - 页头主位是嵌入的分段 tab 行（[titleWidget] 非空）：顶距恒 0，与窗口宽度
    //   无关，理由见下方 [resolvedTop] 处的注释。
    // 以下三档只适用于纯文字大标题（[title]）：
    // - [compact] 模式（上方已有 AppBar，由 [FushiPageScaffold] 传入）顶距最小，
    //   只留一个 gap，标题紧贴 AppBar 下沿。
    // - 非 compact 但窗口是手机竖屏 / 窄窗（[WindowSizeClass.compact]，宽 < 600）：
    //   页头本身就是顶部锚点，外层 [SafeArea] 已让出状态栏 / 刘海，再叠
    //   `page + 8` 会让标题离顶部空出一行（用户反馈「和摄像头差一行」）。
    //   收到普通 `page`，保留必要呼吸又不顶到摄像头。
    // - 非 compact 的中 / 宽窗（桌面 / 平板，宽 >= 600）：窗口顶部无系统栏遮挡、
    //   内容区另有左右留白，`page + 8` 的标题区呼吸感合适。
    // BUG-401: classify on the real physical width. FushiPageHeader renders
    // inside FushiAppUiScale, so MediaQuery.sizeOf here is the inflated
    // logical width; multiply by the net app UI scale to recover the real
    // viewport width before applying the compact breakpoint.
    final bool narrowWindow =
        windowSizeClassReal(
          MediaQuery.sizeOf(context).width,
          FushiAppUiScale.of(context),
        ) ==
        WindowSizeClass.compact;
    // Embedded tabs already own a touch-height row, so the header is a seam
    // between the shell chrome and those tabs, not a title band. Whatever sits
    // above it already yields the space that seam needs -- SafeArea for the
    // status bar / notch on phones, FushiDesktopTitleBar's real 32px caption row
    // on desktop -- and the tabs carry their own 13px of centring slack inside
    // the 46px MD3 TabBar. A title margin here is therefore a second, redundant
    // one at every window size, which is why this arm ignores [narrowWindow].
    // 首页外壳顶部的大标题条（[FushiShellLargeTitleBar]）已经画了同名页面名
    // （如查词页的「查词」）：这里不再重复画标题，只留动作行，顶距同嵌入页签
    // 一样归 0——外壳的标题条就是它上面的那段呼吸。
    final bool shellShowsTitle =
        titleWidget == null &&
        !compact &&
        title != null &&
        FushiShellTitleScope.maybeTitleOf(context) == title;
    final double resolvedTop = titleWidget != null || shellShowsTitle
        ? 0
        : compact
        ? tokens.spacing.gap
        : (narrowWindow ? tokens.spacing.page : tokens.spacing.page + 8);
    final EdgeInsetsGeometry resolvedPadding =
        padding ??
        EdgeInsets.fromLTRB(
          tokens.spacing.page,
          resolvedTop,
          tokens.spacing.page,
          bottom == null ? tokens.spacing.gap + 4 : tokens.spacing.gap,
        );
    final String? resolvedSubtitle =
        subtitle == null || subtitle!.trim().isEmpty ? null : subtitle;
    // 2026-10-05「全部用浮动工具栏统一」：Material（M3 Expressive）下页头不再
    // 是一条平铺的文字行，而是浮在内容上的几颗分离胶囊——返回键一枚圆胶囊、
    // 标题一枚标题胶囊（titleLarge 加粗）、动作收进一枚按钮组胶囊（见
    // [_FushiPageHeaderRow]）。Apple 设计系统保持既有玻璃形态。
    final bool floatingChrome = !isGlassDesign(context);
    // Apple（iOS 26 / macOS 26）：推出来的页（有返回键）页头就是一条导航栏——
    // 栏透明、返回玻璃圆钮、标题按导航栏 inline 字阶（移动居中 17 semibold、
    // 桌面靠前）、动作收进 [FushiToolbar] 玻璃胶囊。根页（无返回键）仍是
    // 左对齐大标题。
    final bool appleNavBar =
        !floatingChrome &&
        leading != null &&
        titleWidget == null &&
        !shellShowsTitle;
    final Widget? appleNavTitle = appleNavBar
        ? _FushiAppleNavTitle(title: title!, subtitle: resolvedSubtitle)
        : null;
    final Widget? floatingTitle =
        floatingChrome && titleWidget == null && !shellShowsTitle
        ? Align(
            alignment: AlignmentDirectional.centerStart,
            child: FushiPageChromeTitle(
              title: Text(title!),
              subtitle: resolvedSubtitle == null
                  ? null
                  : Text(resolvedSubtitle),
            ),
          )
        : null;
    final Widget unfadedTitle =
        titleWidget ??
        floatingTitle ??
        appleNavTitle ??
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (!shellShowsTitle)
              Text(
                title!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                // 玻璃设计系统：GlassLargeTitle 的大标题观感（更重、略收字距）。
                // 根页大标题叠上用户的页面标题样式（拍板台 DN2p82rNPg）。
                style: fushiPageTitleTextStyle(
                  context,
                  isGlassDesign(context)
                      ? tokens.type.pageTitle.copyWith(
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.4,
                        )
                      : tokens.type.pageTitle,
                ),
              ),
            if (resolvedSubtitle != null)
              Padding(
                padding: EdgeInsets.only(
                  top: shellShowsTitle ? 0 : tokens.spacing.gap / 2,
                ),
                child: Text(
                  resolvedSubtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.type.listSubtitle,
                ),
              ),
          ],
        );

    final bool? revealed = titleRevealed;
    final Widget resolvedTitle = revealed == null
        ? unfadedTitle
        : AnimatedOpacity(
            key: const ValueKey<String>('fushi_page_header_title_fade'),
            opacity: revealed ? 1 : 0,
            duration: fushiMotionDuration(context, FushiMotion.short),
            child: IgnorePointer(ignoring: !revealed, child: unfadedTitle),
          );

    // 2026-10-04「顶部标签栏做成全宽」：在首页外壳里、主位是分区页签（或标题
    // 已由外壳大标题条画出）时，动作交给外壳大标题条右侧（iOS 26 / macOS 26
    // 的大标题行工具栏胶囊、MD3 top app bar 的 actions 位），页签独占一整行。
    // 有 leading（返回键）的页头不收：返回键与动作同属一条导航行。
    final FushiShellActionsSlot? shellActions =
        actions.isNotEmpty &&
            leading == null &&
            (titleWidget != null || shellShowsTitle)
        ? FushiShellTitleScope.maybeActionsSlotOf(context)
        : null;
    // 库页外壳里的页头：主位是外壳给的零尺寸占位（页签由外壳浮动工具栏画），
    // 动作也登记进外壳的悬浮动作组——这一行什么都不画。此时不再留页头的上下
    // 内边距，否则页签胶囊与下面的搜索行 / 列表之间平白多一段空白（用户
    // 2026-10-06 截图「页签行→搜索框间距过大」「标题下方一条空白带」）。
    final Widget? slotTitle = titleWidget;
    final bool emptyRow =
        padding == null &&
        leading == null &&
        bottom == null &&
        slotTitle is SizedBox &&
        slotTitle.child == null &&
        slotTitle.width == 0 &&
        slotTitle.height == 0 &&
        (actions.isEmpty || shellActions != null);

    return Padding(
      padding: emptyRow ? EdgeInsets.zero : resolvedPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _FushiPageHeaderRow(
            tokens: tokens,
            leading: floatingChrome
                ? fushiFloatingLeading(leading)
                : fushiAppleNavLeading(leading),
            title: resolvedTitle,
            actionItems: actions,
            floatingActions: floatingChrome,
            appleActions: !floatingChrome,
            appleNavBarHeight: appleNavBar
                ? (resolvedSubtitle == null
                      ? kFushiAppleNavBarHeight
                      : kFushiAppleNavBarSubtitleHeight)
                : null,
            shellActions: shellActions,
            search: search,
            menuAnchor: menuAnchor,
          ),
          if (bottom != null)
            Padding(
              padding: EdgeInsets.only(top: tokens.spacing.gap + 4),
              child: bottom!,
            ),
        ],
      ),
    );
  }
}

/// 页头下发给标题位组件的「自报自然宽」通道。
///
/// 动因（2026-08-13 手机顶栏显示不全）：页头一行同时放分段导航（标题位）和一排
/// 动作按钮，两边都想要宽度；窄屏上动作区按自然宽优先拿，分段条被挤到只剩一小截。
/// 「动作何时该收进 ⋯ 菜单」的正确判据是**标题位的自然宽 + 动作自然宽 > 行宽**，
/// 而标题位是任意 widget，页头无法自行估宽——由标题位里的分段条（自然宽是纯
/// build 期可算量）经本作用域上报。没有上报（纯文字标题等）就永不收纳。
///
/// 上报发生在子组件 build 期，回调内部经 post-frame 才 setState，且同值去重——
/// 估宽只依赖标签/字号/缩放，不依赖布局结果，不会形成布局反馈振荡。
class FushiHeaderCrampScope extends InheritedWidget {
  const FushiHeaderCrampScope({
    required this.reportTitleNaturalWidth,
    required super.child,
    super.key,
  });

  /// 标题位组件在 build 期上报自己的自然宽（逻辑像素）。
  final void Function(double width) reportTitleNaturalWidth;

  /// 静态查找（不建立依赖：回调每次 build 重建，依赖会造成无谓的子树重建）。
  static FushiHeaderCrampScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<FushiHeaderCrampScope>();

  @override
  bool updateShouldNotify(FushiHeaderCrampScope oldWidget) => false;
}

/// TODO-1126 / BUG-541: [FushiPageHeader] 的标题 + 动作行。
///
/// 根因：旧实现（7ce19740c + 3df631aaf）标题 [Expanded](flex:1) 与动作区
/// [Flexible](flex:1) **均分**剩余宽，动作格恒占页头右半幅（与图标实际总宽无关），
/// 再套 [Align](centerRight) 把按钮推到右半幅右缘才勉强靠右。窄窗时 4 个图标自然宽
/// 超过右半幅视口，内层 [SingleChildScrollView](reverse:true) 把最左侧 [FushiIcons.add]
/// 裁到视口外（用户看到像个「-」）。
///
/// 修法：标题 [Expanded]（tight）吃满剩余，动作区作为**非弹性**子项按自身自然宽落在
/// 页头最右侧——不再与标题 flex 均分，宽窗行为零变化。用 [LayoutBuilder] 拿到整行可用
/// 宽，给动作区套 [ConstrainedBox]（maxWidth = 整行宽 − 动作前 gap，title 允许被压到
/// 0）：放得下时约束不触发、动作区取自然宽、所有图标可见且靠右；仅当动作总宽超过该
/// 上界（极端窄窗，如 master-detail 208px 左栏）时约束触发，内层横向
/// [SingleChildScrollView] 收缩 + 可横滚兜底，消除 RenderFlex overflow，滚动起始边在
/// 左、最左侧动作（回归态被裁的 [FushiIcons.add]）默认可见。三个 home tab（视频/书架/词典）
/// 页头均无 leading + actions 并存，故不必为 leading 额外预留。
class _FushiPageHeaderRow extends StatefulWidget {
  const _FushiPageHeaderRow({
    required this.tokens,
    required this.title,
    required this.leading,
    required this.actionItems,
    this.floatingActions = false,
    this.appleActions = false,
    this.appleNavBarHeight,
    this.shellActions,
    this.search,
    this.menuAnchor,
  });

  final FushiDesignTokens tokens;

  /// 见 [FushiPageHeader.menuAnchor]。
  final Widget? menuAnchor;

  /// 可展开搜索（见 [FushiPageHeader.search]）：动作交给外壳时随动作一起登记，
  /// 外壳的浮动工具栏行据此整行换成搜索栏；独立使用时本行自己换。
  final FushiHeaderSearchController? search;

  /// Material（M3E）下把动作行装进一枚悬浮按钮组胶囊。
  final bool floatingActions;

  /// Apple 下把图标动作收进 [FushiToolbar] 玻璃胶囊（见
  /// [fushiAppleHeaderActionGroups]）。
  final bool appleActions;

  /// 非 null：Apple 导航栏形态（[_FushiAppleNavRow]，这一行定高为该值）。
  final double? appleNavBarHeight;
  final Widget title;
  final Widget? leading;
  final List<Widget> actionItems;

  /// 非 null：动作登记到外壳大标题条（见 [FushiShellActionsSlot]），本行不画。
  final FushiShellActionsSlot? shellActions;

  @override
  State<_FushiPageHeaderRow> createState() => _FushiPageHeaderRowState();
}

class _FushiPageHeaderRowState extends State<_FushiPageHeaderRow> {
  FushiDesignTokens get tokens => widget.tokens;

  /// 标题位（经 [FushiHeaderCrampScope]）最近一次上报的自然宽；null = 从未上报
  /// （纯文字标题等），此时给标题留 [fushiHeaderTitleFloor] 的保底宽。
  double? _titleNaturalWidth;

  /// 动作收纳的回差状态（见 [FushiHeaderOverflowFit]）。
  final FushiHeaderOverflowFit _overflowFit = FushiHeaderOverflowFit();

  void _onTitleWidthReported(double width) {
    if (_titleNaturalWidth == width) return;
    // 上报发生在子组件 build 期，不能同帧 setState；post-frame 再落。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _titleNaturalWidth == width) return;
      setState(() => _titleNaturalWidth = width);
    });
  }

  Widget _buildActionRow(List<Widget> items) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      // 动作之间也居中：同一行里可能混着纯图标键（40~48 高）和带标签的药丸
      // （更高），顶对齐会让图标浮在药丸文字上方。
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        for (int index = 0; index < items.length; index++) ...<Widget>[
          if (index > 0) SizedBox(width: tokens.spacing.gap / 2),
          items[index],
        ],
      ],
    );
  }

  /// 当前登记着动作的外壳槽（换槽 / 不再需要时先撤回旧登记）。
  FushiShellActionsSlot? _claimedSlot;

  void _syncShellClaim(FushiShellActionsSlot? slot) {
    if (!identical(_claimedSlot, slot)) {
      _claimedSlot?.release(this);
      _claimedSlot = slot;
    }
    if (slot == null) return;
    // 可见 = 没被保活外壳停帧（TickerMode）且不在 IndexedStack 的隐藏子区里
    // （[Visibility]，IndexedStack 不停帧）。两者都建立依赖，变化时本页头重建、
    // 重新登记。
    slot.claim(
      this,
      visible: TickerMode.valuesOf(context).enabled && Visibility.of(context),
      actions: FushiShellHeaderActions(
        actions: widget.actionItems,
        search: widget.search,
        menuAnchor: widget.menuAnchor,
      ),
    );
  }

  @override
  void dispose() {
    _claimedSlot?.release(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget? leading = widget.leading;
    final FushiShellActionsSlot? shellActions = widget.shellActions;
    _syncShellClaim(shellActions);
    // 动作交给外壳时本行只剩标题位（分区页签独占整行）。
    final List<Widget> actionItems = shellActions == null
        ? widget.actionItems
        : const <Widget>[];
    final FushiHeaderSearchController? search = widget.search;
    if (search != null && shellActions != null && isGlassDesign(context)) {
      // Apple 库页外壳：搜索不进动作行，是大标题下常驻的整宽搜索框（iOS 27
      // 图书），在本页的嵌套工具区里、随内容一起滚走。
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildRow(context, leading, actionItems),
          _AppleHeaderSearchField(controller: search),
        ],
      );
    }
    if (search != null && shellActions == null) {
      // 独立使用（不在库页外壳里）：展开搜索时整行换成搜索栏。
      return ListenableBuilder(
        listenable: search,
        builder: (BuildContext context, Widget? _) => search.expanded
            ? FushiHeaderSearchBar(controller: search)
            : _buildRow(context, leading, actionItems),
      );
    }
    return _buildRow(context, leading, actionItems);
  }

  Widget _buildRow(
    BuildContext context,
    Widget? leading,
    List<Widget> actionItems,
  ) {
    final double leadingGap = tokens.spacing.gap + 4;
    final double actionsGap = tokens.spacing.gap;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Widget titleChild = Expanded(
          child: FushiHeaderCrampScope(
            reportTitleNaturalWidth: _onTitleWidthReported,
            child: widget.title,
          ),
        );

        final List<Widget> children = <Widget>[];
        if (leading != null) {
          children.add(
            Padding(
              // 方向性内边距：RTL（ar / he）下 [Row] 会把 leading 排到行尾（视觉右
              // 侧），此时「leading 与标题之间的空隙」在它的**左**边。写死物理 right
              // 会让空隙跑到屏幕边缘那侧，返回键直接贴上标题。以前只有两个页面显式
              // 传 leading，现在脚手架默认给每个可返回页插一个，这条必须是 directional。
              // 只留水平间距；垂直位置由整行的 [CrossAxisAlignment.center] 决定
              // （见下方 Row 处注释），不再用常数凑。
              padding: EdgeInsetsDirectional.only(end: leadingGap),
              child: leading,
            ),
          );
        }
        children.add(titleChild);
        Widget? trailing;
        if (actionItems.isNotEmpty) {
          // 动作区可用宽上界：整行宽减去动作前 gap，**再减去留给标题的保底宽**。
          // leading（含右 gap）作为非弹性子项另行占位，不计入此上界——它在 Row 里已被
          // 独立扣除；这里只需保证「gap + 动作区」不超过整行宽即可避免 overflow。
          //
          // BUG-1184：原先只保证不 overflow，标题作为 [Expanded] 被允许压到 0。窄屏上
          // 4~5 个动作按钮就能把标题吃干净——不报错，但页面标题（合集名、书名）彻底
          // 消失，用户只看到一排图标。动作区本就套着横向滚动视图，被限宽后是「滚动」
          // 而不是「丢失」；标题被压到 0 才是真的丢失。所以保底给标题留几个字的宽度，
          // 超出的动作让它滚。保底值随文字缩放走，并且不超过行宽的三分之一，免得动作
          // 很少时反而挤到按钮。
          final double titleFloor = fushiHeaderTitleFloor(
            context,
            constraints.maxWidth,
          );
          final double maxActionsWidth = constraints.maxWidth.isFinite
              ? (constraints.maxWidth - actionsGap - titleFloor).clamp(
                  0.0,
                  double.infinity,
                )
              : double.infinity;
          // 带 label 的动作是否**允许**展开成药丸：按**页头本地可用宽**（而非整窗宽）
          // 判定，经 UI 缩放还原真实宽后仅 expanded（≥840）才允许。桌面带导航栏 /
          // 分栏时整窗 ≥840 但本地宽更窄，若按整窗判定会误展开、把 [Expanded] 标题
          // 挤到贴按钮/折行（用户反馈「已经重叠了还没降级成无字」）。允许了也要药丸
          // 放得下才真展开（[fushiResolveHeaderActions]），结论经
          // [FushiHeaderLabelScope] 下发。
          final bool allowLabels =
              constraints.maxWidth.isFinite &&
              windowSizeClassReal(
                    constraints.maxWidth,
                    FushiAppUiScale.of(context),
                  ) ==
                  WindowSizeClass.expanded;

          // Apple 导航栏形态里返回键不在 Row 里被单独扣除（[NavigationToolbar]
          // 给 trailing 的是整行宽的松约束），上界要再减去它占的那一段。
          final double navLeadingReserve =
              widget.appleNavBarHeight != null && leading != null
              ? kFushiAppleNavBarHeight + leadingGap
              : 0;

          // 统一自适应收纳（[fushiResolveHeaderActions]）：动作区预算 = 行宽 − 动作前
          // gap − 标题位要的宽 − 返回键 − 胶囊装饰余量。标题位是分段导航等自报自然宽
          // 的组件（customTitle，2026-08-13 手机顶栏显示不全）时按上报的自然宽留，
          // 否则留 BUG-1184 的标题保底宽。宽窗先药丸、再纯图标、再从最低优先级起逐颗
          // 收进 ⋯；全放得下就一个不收（用户定案：仅在左边位置不够时才变）。
          final double leadingReserve = leading == null
              ? 0
              : navLeadingReserve > 0
              ? navLeadingReserve
              : (widget.floatingActions ? kFushiPageChromeExtent : 48) +
                    leadingGap;
          final double budget = constraints.maxWidth.isFinite
              ? constraints.maxWidth -
                    actionsGap -
                    (_titleNaturalWidth ?? titleFloor) -
                    leadingReserve -
                    (widget.floatingActions ? 8 : 0) -
                    (widget.appleActions ? 16 : 0)
              : double.infinity;
          final FushiResolvedHeaderActions resolved = fushiResolveHeaderActions(
            context,
            actions: actionItems,
            budget: budget,
            allowLabels: allowLabels,
            fit: _overflowFit,
          );
          final List<Widget> resolvedItems = resolved.items;
          final bool expandLabels = resolved.expandLabels;

          trailing = fushiHeaderActionsWithMenuAnchor(
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: (maxActionsWidth - navLeadingReserve).clamp(
                  0.0,
                  double.infinity,
                ),
              ),
              child: HorizontalDragScrollable(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const ClampingScrollPhysics(),
                  child: FushiHeaderLabelScope(
                    expandLabels: expandLabels,
                    child: widget.floatingActions
                        ? fushiFloatingHeaderActionGroups(
                            resolvedItems,
                            _buildActionRow,
                            expandLabels: expandLabels,
                          )
                        : widget.appleActions
                        ? fushiAppleHeaderActionGroups(
                            context,
                            resolvedItems,
                            expandLabels: expandLabels,
                          )
                        : _buildActionRow(resolvedItems),
                  ),
                ),
              ),
            ),
            widget.menuAnchor,
          );
          children
            ..add(SizedBox(width: actionsGap))
            ..add(trailing);
        }

        final double? navBarHeight = widget.appleNavBarHeight;
        if (navBarHeight != null) {
          return _FushiAppleNavRow(
            height: navBarHeight,
            leading: leading,
            middle: FushiHeaderCrampScope(
              reportTitleNaturalWidth: _onTitleWidthReported,
              child: widget.title,
            ),
            trailing: trailing,
            middleSpacing: leadingGap,
          );
        }

        // BUG-2033: 前导键 / 动作键与标题**垂直居中**对齐，不再按 start 顶对齐。
        //
        // 旧实现顶对齐 + 给 leading 写死 `top: gap / 2`，是拿一个常数去凑
        // 「48 高的 BackButton 图标中心（距顶 24）」和「pageTitle 行盒中心
        // （22 × 1.27 / 2 ≈ 14）」的差，凑出来仍差 ~14px：箭头恒比标题低一截
        // （用户报「左上角文字和返回箭头没对齐」）。动作区同理（图标中心 20~24
        // vs 标题中心 14）。这个差随字号档位、文字缩放、按钮尺寸变化，任何常数
        // 都只在一种组合下正确。
        //
        // 居中是唯一不含常数的判据：Row 把两侧按各自实际高度居中，字号、
        // textScaler、按钮尺寸怎么变都成立。标题带副标题 / 折行时，前导键落在
        // 整个标题块的中心（ListTile / AppBar 两行标题的既有做法）。
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: children,
        );
      },
    );
  }
}

/// 页头动作区自然宽估算：[FushiIconButton] = 图标 + 内边距（[expandLabels] 且
/// 带 [FushiIconButton.label] 时按「图标 + 文字」药丸量，文字宽随 [textScaler]
/// 走）；其它 widget 给一个按钮级的保守值。只依赖 build 期可得的量（标签 /
/// 字号 / 缩放），不依赖布局结果——据此做的收纳决策不会回头改变自己的输入。
///
/// 逻辑像素：App UI 缩放同比放大约束与组件，「几颗放得下」与缩放无关。
double _estimateHeaderActionsWidth(
  FushiDesignTokens tokens,
  List<Widget> items, {
  bool expandLabels = false,
  TextScaler textScaler = TextScaler.noScaling,
}) {
  double total = 0;
  for (int index = 0; index < items.length; index++) {
    final Widget item = items[index];
    final bool standalone = fushiIsStandaloneHeaderAction(
      item,
      expandLabels: expandLabels,
    );
    if (index > 0) {
      // 文字动作（药丸 / 文字按钮）各自一枚胶囊，与邻居隔 8；图标之间 gap/2。
      final bool prevStandalone = fushiIsStandaloneHeaderAction(
        items[index - 1],
        expandLabels: expandLabels,
      );
      total += standalone || prevStandalone ? 8 : tokens.spacing.gap / 2;
    }
    if (item is FushiIconButton) {
      final String? label = item.label;
      if (expandLabels && label != null) {
        final TextPainter painter = TextPainter(
          text: TextSpan(text: label, style: tokens.type.controlLabel),
          textDirection: TextDirection.ltr,
          textScaler: textScaler,
          maxLines: 1,
        )..layout();
        total +=
            (tokens.spacing.rowHorizontal - 4) +
            tokens.spacing.rowHorizontal +
            (item.size ?? 20) +
            tokens.spacing.gap +
            painter.width;
        painter.dispose();
      } else {
        final double icon = item.size ?? 24.0;
        final EdgeInsets padding =
            item.padding ?? EdgeInsets.all(tokens.spacing.gap);
        total += icon + padding.horizontal;
      }
    } else {
      total += 48.0;
    }
  }
  return total;
}

/// 页头动作行里一颗动作能否收进「⋯」：是动作的 [FushiIconButton]
/// （[_isHeaderActionButton]），且没标 [FushiIconButton.alwaysVisible]、不在选中态
/// （激活中的切换按钮收进菜单就看不出它开着）。其它组件（文字按钮、自带菜单的
/// 按钮、装饰图标）恒外露——它们派生不出菜单项。
bool fushiIsCollapsibleHeaderAction(Widget item) =>
    _isHeaderActionButton(item) &&
    !(item as FushiIconButton).alwaysVisible &&
    item.selected != true;

/// 是不是一颗「动作」按钮：有点击回调，或显式禁用（`enabled: false`，回调常随
/// 禁用一起置空）。禁用的动作照样参与收纳、在「⋯」里置灰——收不收只看宽度与
/// 优先级，不看此刻能不能点；否则一颗按钮会随启用 / 禁用在动作行与「⋯」之间来回
/// 跳（复习浏览页「撤销」写入完成一启用就被收走）。既没回调也没禁用的是装饰图标。
bool _isHeaderActionButton(Widget item) =>
    item is FushiIconButton && (item.onTap != null || !item.enabled);

/// 标了 [FushiIconButton.alwaysVisible]、但派生得出菜单项的动作（是动作按钮、
/// 不在选中态）：平时恒外露，只有 `collapsePinned` 的窄位才在最后收。
bool _isPinnedHeaderAction(Widget item) =>
    _isHeaderActionButton(item) &&
    (item as FushiIconButton).alwaysVisible &&
    item.selected != true;

/// [actions] 里可收纳动作的收纳顺序（最先收的在前）：
/// [FushiIconButton.overflowPriority] 低的先收，同优先级越靠后越先收。纯函数。
List<int> fushiHeaderCollapseOrder(List<Widget> actions) {
  final List<int> order = <int>[
    for (int i = 0; i < actions.length; i++)
      if (fushiIsCollapsibleHeaderAction(actions[i])) i,
  ];
  int priorityOf(int i) => (actions[i] as FushiIconButton).overflowPriority;
  order.sort((int a, int b) {
    final int byPriority = priorityOf(a).compareTo(priorityOf(b));
    return byPriority != 0 ? byPriority : b.compareTo(a);
  });
  return order;
}

/// 在 [budget] 里要收几颗：`widthWith(k)` 是收 k 颗后动作区的估算宽（k > 0 时
/// 已把「⋯」自身计入），取放得下的最小 k——从最低优先级起一颗一颗收，不是一次
/// 全收。全收也放不下时，只要全收比不收窄就全收（剩下的交给横滑兜底），否则一颗
/// 不收（收了也省不出宽度，平白多一次点击）。纯函数。
int fushiHeaderCollapseCount({
  required int collapsible,
  required double Function(int collapsed) widthWith,
  required double budget,
}) {
  if (!budget.isFinite) return 0;
  for (int k = 0; k <= collapsible; k++) {
    if (widthWith(k) <= budget) return k;
  }
  return collapsible > 0 && widthWith(collapsible) < widthWith(0)
      ? collapsible
      : 0;
}

/// 页头动作「收几颗」的决策状态：只为展开方向加回差
/// （[kFushiFloatingTopBarOverflowHysteresis]，与 `FushiFloatingTopBar` 的
/// 自适应溢出同一口径）——窗口在临界宽度附近拖动时不来回跳。由持有它的 State
/// 保活；动作集合变了回差参照作废。
///
/// 决策输入只有 build 期估算值（[_estimateHeaderActionsWidth]、标题位上报宽），
/// 不读布局结果，所以没有「收纳 → 布局变 → 再收纳」的反馈环；回差只防人为拖窗时
/// 的临界抖动。
class FushiHeaderOverflowFit {
  int? _lastCollapsed;
  Object? _lastSignature;

  /// 带回差的收纳颗数（参数同 [fushiHeaderCollapseCount]）。[signature] 标识
  /// 动作集合，变了就不拿上一次结果作参照。
  int collapsedFor({
    required int collapsible,
    required double Function(int collapsed) widthWith,
    required double budget,
    required Object signature,
  }) {
    final int fresh = fushiHeaderCollapseCount(
      collapsible: collapsible,
      widthWith: widthWith,
      budget: budget,
    );
    final int? last = _lastSignature == signature ? _lastCollapsed : null;
    int result = fresh;
    if (last != null && fresh < last) {
      // 展开：多放出来的那几颗要连回差一起放得下才放出来。
      final int strict = fushiHeaderCollapseCount(
        collapsible: collapsible,
        widthWith: widthWith,
        budget: budget - kFushiFloatingTopBarOverflowHysteresis,
      );
      result = strict < last ? strict : last;
    }
    _lastCollapsed = result;
    _lastSignature = signature;
    return result;
  }

  /// 不收纳（药丸形态等）时清掉参照。
  void reset() {
    _lastCollapsed = null;
    _lastSignature = null;
  }
}

/// 估算「⋯」按钮占宽用的样板（与 [_headerOverflowMenuButton] 同一颗按钮）。
const FushiIconButton _kHeaderOverflowProbe = FushiIconButton(
  icon: FushiIcons.more,
  tooltip: '',
);

/// ⋯ 溢出按钮的 key（测试 / 焦点驱动定位用）。
const ValueKey<String> kFushiHeaderOverflowMenuKey = ValueKey<String>(
  'fushi-header-overflow-menu',
);

/// [fushiResolveHeaderActions] 的结果：实际摆出来的动作（被收纳的已换成末尾
/// 一颗「⋯」），以及带 label 的动作是否展开成药丸。
typedef FushiResolvedHeaderActions = ({List<Widget> items, bool expandLabels});

/// 页面「⋯」（[FushiHeaderMoreButton]）里的项平铺成独立图标钮时的收纳优先级：
/// 低于任何页面动作——宽度放不下时最先收回「⋯」。
const int kFushiHeaderMoreEntryOverflowPriority = -1000;

/// 「⋯」菜单项 → 平铺的图标钮：文案只进 tooltip（[FushiIconButton] 由它出
/// Semantics），沿用菜单项的 key（测试 / 焦点驱动按同一个 key 定位，无论它此刻
/// 平铺还是在菜单里）、同一个回调、同一个禁用态。[FushiHeaderMoreEntry.busy]
/// 时这颗按钮置灰不可重入，并恒外露（进行中的状态不能藏进「⋯」）。
FushiIconButton _headerActionOfMoreEntry(FushiHeaderMoreEntry entry) =>
    FushiIconButton(
      key: entry.key,
      icon: entry.icon,
      tooltip: entry.label,
      enabled: entry.enabled && !entry.busy,
      alwaysVisible: entry.busy,
      overflowPriority: kFushiHeaderMoreEntryOverflowPriority,
      onTap: entry.onSelected,
    );

/// Apple iOS 档（[fushiAppleUsesMacMetrics] 为 false）页头 / 顶栏最多平铺几颗
/// 动作（iOS 27 导航栏尾部惯例，用户 2026-11-24 拍板），其余按收纳优先级收进
/// 「⋯」。macOS 档与 M3E 不设上限（放得下就全平铺）。
const int kFushiAppleIosHeaderMaxActions = 3;

/// [fushiResolveHeaderActions] 在当前设计系统 / 档位下至少要收几颗：Apple iOS 档
/// 超过 [kFushiAppleIosHeaderMaxActions] 的部分，其余 0。
int fushiHeaderMinCollapsed(BuildContext context, int actionCount) =>
    isGlassDesign(context) && !fushiAppleUsesMacMetrics(context)
    ? math.max(0, actionCount - kFushiAppleIosHeaderMaxActions)
    : 0;

/// 页头 / 顶栏动作行的**唯一**自适应收纳判据（[FushiPageHeader]、外壳动作组
/// [FushiShellHeaderActions]、自带 AppBar 的页面共用；M3E 与 Apple 同一套）。
///
/// 页面只声明动作与重要程度（[FushiIconButton.overflowPriority] /
/// [FushiIconButton.alwaysVisible]），摆放在这里决定。[budget] 是动作区**实际**
/// 可用宽（调用方用 [LayoutBuilder] 的局部约束扣掉标题保底等，绝不用 MediaQuery
/// 整窗宽——BUG-1186 / BUG-401），逐级降级：
///
/// 1. [allowLabels]（宽窗）且药丸形态放得下：全部带字平铺；
/// 2. 否则纯图标；仍放不下就从最低优先级起**逐颗**收进末尾的「⋯」，「⋯」只在
///    至少收进一颗时出现，且它自身的宽度计入判定；
/// 3. 全收也放不下：剩余外露动作交给调用方的横滑兜底。
///
/// 页面自己挂的「⋯」（[FushiHeaderMoreButton]，库页的低频动作）也按这条走：
/// 它的项先平铺成独立图标钮（[kFushiHeaderMoreEntryOverflowPriority]，最先收），
/// 放不下才逐颗收回这颗「⋯」；一项都没收时「⋯」不出现（用户 2026-11-24「宽窗
/// 有空间还是展开最好」，CLAUDE.md「工具栏默认平铺」）。
///
/// 收纳不改外露动作的相对顺序，「⋯」恒在最后——焦点遍历即「外露按钮 → ⋯」。
/// 菜单项由被收纳动作的图标 + 文案（label 优先、回退 tooltip）派生，共用同一个
/// onTap，禁用态同步置灰。[fit] 非空时展开方向带回差。
///
/// Apple iOS 档另有数量上限（[fushiHeaderMinCollapsed]）：宽度放得下也最多平铺
/// [kFushiAppleIosHeaderMaxActions] 颗，不带字展开；M3E 判据不变。
FushiResolvedHeaderActions fushiResolveHeaderActions(
  BuildContext context, {
  required List<Widget> actions,
  required double budget,
  bool allowLabels = false,
  bool collapsePinned = false,
  FushiHeaderOverflowFit? fit,
}) {
  // 页头动作只收得进「⋯」的是 [FushiIconButton]（菜单项从它的图标 + 文案派生）。
  // [FushiIconButtonControl] 派生不出菜单项，放不下时只能横滑、右侧按钮被藏起
  // 来（用户 2026-11-25 合集页实报）：页面顶栏动作一律用 [FushiIconButton]。
  assert(
    !actions.any((Widget action) => action is FushiIconButtonControl),
    'Header actions must be FushiIconButton, not FushiIconButtonControl: '
    'only FushiIconButton can collapse into the overflow menu.',
  );
  // 页面自带的「⋯」：它的项展开进动作行（[flat]），记下每项在行里的位置与
  // 「⋯」该落的位置（紧跟在它的项后面，即它原来的位置）。
  final int pageMoreAt = actions.indexWhere(
    (Widget item) => item is FushiHeaderMoreButton,
  );
  final FushiHeaderMoreButton? pageMore = pageMoreAt < 0
      ? null
      : actions[pageMoreAt] as FushiHeaderMoreButton;
  final Map<int, FushiHeaderMoreEntry> entryAt = <int, FushiHeaderMoreEntry>{};
  final List<Widget> flat = <Widget>[];
  int moreSlot = -1;
  for (int i = 0; i < actions.length; i++) {
    if (i != pageMoreAt) {
      flat.add(actions[i]);
      continue;
    }
    // keepEntriesInMenu：页面的分节菜单不平铺，「⋯」恒在、项恒在菜单里。
    if (!pageMore!.keepEntriesInMenu) {
      for (final FushiHeaderMoreEntry entry in pageMore.entries) {
        entryAt[flat.length] = entry;
        flat.add(_headerActionOfMoreEntry(entry));
      }
    }
    moreSlot = flat.length;
  }

  // 收掉 [hidden] 后的动作行：页面有「⋯」时被收的项回到它的菜单（页面原有项
  // 在 entries，收进来的外露动作在分隔线上面的 leadingEntries，设计稿 11-20
  // #16「不另生第二颗」），否则末尾另生一颗自适应「⋯」。
  List<Widget> assemble(Set<int> hidden) {
    final List<Widget> visible = <Widget>[];
    if (pageMore == null) {
      for (int i = 0; i < flat.length; i++) {
        if (!hidden.contains(i)) visible.add(flat[i]);
      }
      if (hidden.isEmpty) return visible;
      return <Widget>[
        ...visible,
        _headerOverflowMenuButton(<FushiIconButton>[
          for (int i = 0; i < flat.length; i++)
            if (hidden.contains(i)) flat[i] as FushiIconButton,
        ]),
      ];
    }
    final bool showMore =
        hidden.isNotEmpty ||
        pageMore.leadingEntries.isNotEmpty ||
        pageMore.keepEntriesInMenu;
    for (int i = 0; i <= flat.length; i++) {
      if (i == moreSlot && showMore) {
        visible.add(
          FushiHeaderMoreButton(
            key: pageMore.key,
            buttonKey: pageMore.buttonKey,
            keepEntriesInMenu: pageMore.keepEntriesInMenu,
            entries: pageMore.keepEntriesInMenu
                ? pageMore.entries
                : <FushiHeaderMoreEntry>[
                    for (int j = 0; j < flat.length; j++)
                      if (hidden.contains(j) && entryAt[j] != null) entryAt[j]!,
                  ],
            leadingEntries: <FushiHeaderMoreEntry>[
              for (int j = 0; j < flat.length; j++)
                if (hidden.contains(j) && entryAt[j] == null)
                  fushiHeaderMoreEntryOf(flat[j] as FushiIconButton, j),
              ...pageMore.leadingEntries,
            ],
          ),
        );
      }
      if (i < flat.length && !hidden.contains(i)) visible.add(flat[i]);
    }
    return visible;
  }

  final int minCollapsed = fushiHeaderMinCollapsed(context, flat.length);
  if (flat.isEmpty || (!budget.isFinite && minCollapsed == 0)) {
    return (items: assemble(const <int>{}), expandLabels: allowLabels);
  }
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  final TextScaler textScaler = MediaQuery.textScalerOf(context);
  if (minCollapsed == 0 &&
      allowLabels &&
      _estimateHeaderActionsWidth(
            tokens,
            assemble(const <int>{}),
            expandLabels: true,
            textScaler: textScaler,
          ) <=
          budget) {
    fit?.reset();
    return (items: assemble(const <int>{}), expandLabels: true);
  }
  // [collapsePinned]：别的都收完还放不下时，标了 alwaysVisible 的按钮也收（排在
  // 收纳顺序最后）。给没有横滑余地的窄位用——页头大字顶栏窄窗下动作槽只有一颗
  // 按钮宽，「搜索 + ⋯」两颗排不下就只留「⋯」，不裁成半颗。
  final List<int> order = <int>[
    ...fushiHeaderCollapseOrder(flat),
    if (collapsePinned)
      for (int i = flat.length - 1; i >= 0; i--)
        if (_isPinnedHeaderAction(flat[i])) i,
  ];

  // 估算口径：外露动作 + 「⋯」（出现时）。页面「⋯」按它本身计宽，自适应「⋯」
  // 用同形的探针按钮计宽。
  double widthWith(int collapsed) {
    final Set<int> hidden = order.take(collapsed).toSet();
    final bool showMore =
        hidden.isNotEmpty ||
        (pageMore != null &&
            (pageMore.leadingEntries.isNotEmpty || pageMore.keepEntriesInMenu));
    return _estimateHeaderActionsWidth(tokens, <Widget>[
      for (int i = 0; i < flat.length; i++)
        if (!hidden.contains(i)) flat[i],
      if (showMore) pageMore ?? _kHeaderOverflowProbe,
    ], textScaler: textScaler);
  }

  if (!budget.isFinite) {
    return (
      items: assemble(order.take(math.min(minCollapsed, order.length)).toSet()),
      expandLabels: false,
    );
  }
  final int widthCollapsed = fit == null
      ? fushiHeaderCollapseCount(
          collapsible: order.length,
          widthWith: widthWith,
          budget: budget,
        )
      : fit.collapsedFor(
          collapsible: order.length,
          widthWith: widthWith,
          budget: budget,
          signature: Object.hashAll(<Object?>[
            for (final Widget item in flat)
              item is FushiIconButton
                  ? Object.hash(
                      item.key,
                      item.icon,
                      item.overflowPriority,
                      fushiIsCollapsibleHeaderAction(item),
                    )
                  : (item.key ?? item.runtimeType),
          ]),
        );
  final int collapsed = math.max(
    widthCollapsed,
    math.min(minCollapsed, order.length),
  );
  return (items: assemble(order.take(collapsed).toSet()), expandLabels: false);
}

/// 页头标题位的保底宽（BUG-1184）：动作再多也给标题留几个字的宽度，随文字缩放
/// 走，且不超过行宽的三分之一（动作很少时不反过来挤按钮）。
double fushiHeaderTitleFloor(BuildContext context, double rowWidth) =>
    rowWidth.isFinite
    ? math.min(96.0 * MediaQuery.textScalerOf(context).scale(1), rowWidth / 3)
    : 0.0;

/// 自带 AppBar（[FushiAppBar]）的页面给 [fushiResolveHeaderActions] 的动作区
/// 预算：[barWidth] 是这条 AppBar **实际拿到的**约束宽（调用点用 [LayoutBuilder]
/// 取，BUG-1186），扣掉返回键位、标题间距、标题保底（[fushiHeaderTitleFloor]）、
/// 动作胶囊内边距与行尾边距。AppBar 的 actions 排在 Row 里、拿不到有界约束，
/// 只能由外层量好宽再传进来。
double fushiAppBarActionsBudget(BuildContext context, double barWidth) {
  if (!barWidth.isFinite) return double.infinity;
  const double leadingSlot = kFushiPageChromeExtent + 16;
  const double titleSpacing = 8;
  const double capsulePadding = 8;
  const double trailingEdge = 16;
  return barWidth -
      leadingSlot -
      titleSpacing -
      capsulePadding -
      trailingEdge -
      fushiHeaderTitleFloor(context, barWidth);
}

/// 页头动作里自带一枚按钮胶囊的「文字动作」（图标 + 文字的 outlined / text /
/// filled / split 按钮）。它们本身就是胶囊，再包进按钮组胶囊就是「胶囊包胶囊」
/// （2026-10-06 用户截图：游戏库「开始串流」）。
///
/// [expandLabels] 时带 [FushiIconButton.label] 的图标按钮也展开成「图标 + 文字」
/// 的 tonal 药丸（如统计中心「重置时刻」），同样算文字动作。
bool fushiIsStandaloneHeaderAction(Widget item, {bool expandLabels = false}) =>
    item is FushiOutlinedButton ||
    item is FushiTextButton ||
    item is FushiFilledButton ||
    item is FushiSplitButton ||
    (expandLabels && item is FushiIconButton && item.label != null);

/// M3E 悬浮页头的动作区：连续的图标动作收进一枚按钮组胶囊
/// （[FushiPageChromeCapsule]，56 高），文字动作（[fushiIsStandaloneHeaderAction]）
/// 不进组胶囊，自身渲染成一枚同高的 tonal 胶囊按钮（[FushiFloatingTextAction]），
/// 与按钮组并排、间距 8。原顺序保留：动作被切成「图标段 / 文字动作」交替的几段。
Widget fushiFloatingHeaderActionGroups(
  List<Widget> items,
  Widget Function(List<Widget> icons) iconGroup, {
  bool expandLabels = false,
}) {
  final List<Widget> segments = <Widget>[];
  List<Widget> run = <Widget>[];
  void flushRun() {
    if (run.isEmpty) return;
    // 只有一颗图标按钮：可见形状就是一枚圆，按钮撑满它（state layer / 命中区
    // = 圆，2026-10-09 用户截图「反馈页刷新键的灰色悬停比圆小一圈」）。
    segments.add(
      run.length == 1 && fushiIsChromeIconButton(run.single)
          ? FushiPageChromeCircle(child: run.single)
          : FushiPageChromeCapsule(child: iconGroup(run)),
    );
    run = <Widget>[];
  }

  for (final Widget item in items) {
    if (fushiIsStandaloneHeaderAction(item, expandLabels: expandLabels)) {
      flushRun();
      segments.add(FushiFloatingTextAction(child: item));
    } else {
      run.add(item);
    }
  }
  flushRun();
  if (segments.length == 1) return segments.single;
  return Row(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.center,
    children: <Widget>[
      for (int i = 0; i < segments.length; i++) ...<Widget>[
        if (i > 0) const SizedBox(width: 8),
        segments[i],
      ],
    ],
  );
}

/// Apple 导航栏的标准行高（iOS 26 bar button / 玻璃圆钮 44pt）。
const double kFushiAppleNavBarHeight = 44;

/// Apple 导航栏带副标题时的行高（标题 + 一行副标题）。
const double kFushiAppleNavBarSubtitleHeight = 52;

/// Apple 页头 / 工具条的动作区（iOS 26 / macOS 26 导航栏）：连续的图标动作收进
/// 一枚 [FushiToolbar] 玻璃胶囊（单个按钮时收成正圆），文字动作
/// （[fushiIsStandaloneHeaderAction]）不进胶囊，按 Apple 按钮自身形态排在旁边，
/// 间距 10（与 [FushiToolbar] 的组间距同口径）。原顺序保留。
///
/// iOS 27 / macOS 27：图标动作的胶囊是库的共享玻璃胶囊（[FushiAppleBarCluster]：
/// `GlassPinnedBarChrome` + `GlassBarItem.custom(background: shared)`，与库页
/// 导航栏同一个），随画质档位，实色档是实色胶囊。
Widget fushiAppleHeaderActionGroups(
  BuildContext context,
  List<Widget> items, {
  bool expandLabels = false,
}) {
  final List<Widget> segments = <Widget>[];
  List<Widget> run = <Widget>[];
  final bool compact = fushiMastheadCompact(context);
  void flushRun() {
    if (run.isEmpty) return;
    segments.add(FushiAppleBarCluster(items: run, compact: compact));
    run = <Widget>[];
  }

  for (final Widget item in items) {
    if (fushiIsStandaloneHeaderAction(item, expandLabels: expandLabels)) {
      flushRun();
      segments.add(item);
    } else {
      run.add(item);
    }
  }
  flushRun();
  if (segments.length == 1) return segments.single;
  return Row(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.center,
    children: <Widget>[
      for (int i = 0; i < segments.length; i++) ...<Widget>[
        if (i > 0) const SizedBox(width: 10),
        segments[i],
      ],
    ],
  );
}

/// Apple 导航栏的 leading：[FushiRouteBackButton] 自身就是玻璃圆钮，原样；
/// 其它图标键（关闭 / 抽屉 / 自定义图标键）收进单按钮 [FushiToolbar]（正圆
/// 玻璃钮，与返回键同一形态）；头像、品牌位等非按钮 leading 原样返回。
///
/// iOS 27：图标键是库的独立玻璃圆钮（[FushiAppleBarCircle]，`separate`）。
Widget? fushiAppleNavLeading(Widget? leading) {
  if (leading == null || leading is FushiRouteBackButton) return leading;
  if (fushiIsChromeIconButton(leading)) {
    return FushiAppleBarCircle(child: leading);
  }
  return leading;
}

/// Apple 导航栏 inline 标题字阶：移动 17 semibold（iOS 26 导航栏）、桌面
/// 20 bold（macOS 26 窗口工具栏标题），label 色。与 [FushiAppBar] 的 Apple
/// 标题同一口径。
///
/// iOS 27 / macOS 27：移动 17 / 桌面 15 semibold（[fushiAppleInlineTitleStyle]，
/// macOS 工具栏标题不再用 20 bold 的窗口大字）。
///
/// 它是推出页的页名，叠上用户的页面标题样式（拍板台 DN2p82rNPg）。
TextStyle fushiAppleNavTitleStyle(BuildContext context) =>
    fushiPageTitleTextStyle(context, fushiAppleInlineTitleStyle(context));

/// Apple 导航栏的标题块：单行标题（+ 可选单行副标题，13pt secondaryLabel），
/// 移动端居中、桌面靠前。
class _FushiAppleNavTitle extends StatelessWidget {
  const _FushiAppleNavTitle({required this.title, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final bool desktop = fushiAppleCompact(context);
    final TextAlign align = desktop ? TextAlign.start : TextAlign.center;
    final String? sub = subtitle;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: desktop
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: <Widget>[
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: align,
          style: fushiAppleNavTitleStyle(context),
        ),
        if (sub != null)
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: align,
            style: (Theme.of(context).textTheme.bodySmall ?? const TextStyle())
                .copyWith(color: appleColorsOf(context).secondaryLabel),
          ),
      ],
    );
  }
}

/// Apple（iOS 26 / macOS 26）导航栏的一行：栏本身透明，leading（玻璃圆钮）、
/// 标题、trailing（[FushiToolbar] 动作胶囊）。移动端标题按**整行**居中
/// （[NavigationToolbar] 的 centerMiddle：两侧宽度不对称时仍居中，放不下才
/// 贴向一侧——与 UINavigationBar / AppBar 同一算法），桌面靠前。
class _FushiAppleNavRow extends StatelessWidget {
  const _FushiAppleNavRow({
    required this.height,
    required this.middle,
    required this.middleSpacing,
    this.leading,
    this.trailing,
  });

  final double height;
  final Widget middle;
  final double middleSpacing;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: NavigationToolbar(
        leading: leading,
        middle: middle,
        trailing: trailing,
        centerMiddle: !fushiAppleCompact(context),
        middleSpacing: middleSpacing,
      ),
    );
  }
}

/// 悬浮页头里的文字动作：把 outlined / text / filled 按钮统一成 M3E 悬浮
/// tonal 胶囊按钮——secondaryContainer 底、无描边、与按钮组胶囊同高
/// （[kFushiPageChromeExtent]）、带悬浮投影。经按钮主题下发，调用方的按钮
/// 组件（key / 焦点 / 语义 / 菜单锚点）原样保留；调用方显式给的 style 仍优先。
class FushiFloatingTextAction extends StatelessWidget {
  const FushiFloatingTextAction({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final bool eink = isEinkTheme(context);
    final ButtonStyle floating = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll<Size>(
        Size(kFushiPageChromeExtent, kFushiPageChromeExtent),
      ),
      padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
        EdgeInsets.symmetric(horizontal: 20),
      ),
      shape: const WidgetStatePropertyAll<OutlinedBorder>(StadiumBorder()),
      backgroundColor: WidgetStateProperty.resolveWith<Color?>(
        (Set<WidgetState> states) => states.contains(WidgetState.disabled)
            ? cs.onSurface.withValues(alpha: 0.12)
            : cs.secondaryContainer,
      ),
      foregroundColor: WidgetStateProperty.resolveWith<Color?>(
        (Set<WidgetState> states) => states.contains(WidgetState.disabled)
            ? cs.onSurface.withValues(alpha: 0.38)
            : cs.onSecondaryContainer,
      ),
      iconColor: WidgetStateProperty.resolveWith<Color?>(
        (Set<WidgetState> states) => states.contains(WidgetState.disabled)
            ? cs.onSurface.withValues(alpha: 0.38)
            : cs.onSecondaryContainer,
      ),
      side: WidgetStatePropertyAll<BorderSide?>(
        eink ? BorderSide(color: cs.outline) : BorderSide.none,
      ),
      elevation: WidgetStatePropertyAll<double>(eink ? 0 : 3),
      shadowColor: WidgetStatePropertyAll<Color>(cs.shadow),
      surfaceTintColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    );
    ButtonStyle over(ButtonStyle? base) =>
        floating.merge(base ?? const ButtonStyle());
    if (child is FushiIconButton) {
      // 展开成药丸的 [FushiIconButton]：药丸自己就是 tonal 胶囊，这里只把它
      // 撑到与按钮组同高、补上悬浮投影；不再外包任何胶囊。
      return DecoratedBox(
        decoration: fushiFloatingPillDecoration(
          context,
          color: eink ? Colors.transparent : cs.secondaryContainer,
        ),
        child: FushiHeaderLabelScope(
          expandLabels: true,
          pillHeight: kFushiPageChromeExtent,
          child: child,
        ),
      );
    }
    return Theme(
      data: theme.copyWith(
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: over(theme.outlinedButtonTheme.style),
        ),
        textButtonTheme: TextButtonThemeData(
          style: over(theme.textButtonTheme.style),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: over(theme.filledButtonTheme.style),
        ),
      ),
      child: child,
    );
  }
}

/// ⋯ 溢出按钮：菜单项由被收纳的 [FushiIconButton] 的图标 + 文案（label 优先、
/// 回退 tooltip）就地派生，动作行为共享同一个 onTap，不复制第二份实现。
/// 被收纳的图标动作 → 「⋯」菜单项（图标 + 文案（label 优先、回退 tooltip）、同一个
/// onTap、禁用态同步）。[index] 是它在动作行里的位置，用来给没有 key 的动作派生
/// 一个稳定的菜单项 key。
FushiHeaderMoreEntry fushiHeaderMoreEntryOf(FushiIconButton action, int index) {
  final FutureOr<void> Function()? onTap = action.onTap;
  return FushiHeaderMoreEntry(
    key: ValueKey<String>('fushi-header-collapsed-$index'),
    icon: action.icon,
    label: action.label ?? action.tooltip,
    enabled: action.enabled && onTap != null,
    onSelected: onTap ?? () {},
  );
}

/// 布局后把子节点的**自然宽**（不受当前约束影响的最大固有宽）报给 [onSize]
/// （变了才报）。报布局后的实际尺寸会成反馈环：预算按它扣 → 收纳结果变 → 子节点
/// 拿到的约束变、尺寸跟着变 → 又改预算，页头来回跳。纯布局量具，与设计系统无关。
class _FushiSizeReporter extends SingleChildRenderObjectWidget {
  const _FushiSizeReporter({
    required this.onSize,
    required super.child,
    super.key,
  });

  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFushiSizeReporter(onSize);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFushiSizeReporter renderObject,
  ) => renderObject.onSize = onSize;
}

class _RenderFushiSizeReporter extends RenderProxyBox {
  _RenderFushiSizeReporter(this.onSize);

  ValueChanged<Size> onSize;
  Size? _last;

  @override
  void performLayout() {
    super.performLayout();
    final RenderBox? box = child;
    final Size natural = box == null
        ? Size.zero
        : Size(box.getMaxIntrinsicWidth(double.infinity), size.height);
    if (_last != natural) {
      _last = natural;
      onSize(natural);
    }
  }
}

/// [item] 是不是动作行末尾的「⋮」（自适应溢出钮或页面自带的「⋯」）。
bool fushiIsHeaderOverflowItem(Widget item) =>
    item.key == kFushiHeaderOverflowMenuKey || item is FushiHeaderMoreButton;

Widget _headerOverflowMenuButton(List<FushiIconButton> collapsed) {
  return Builder(
    key: kFushiHeaderOverflowMenuKey,
    builder: (BuildContext anchorContext) => FushiIconButton(
      // Apple：iOS 导航栏的「更多」是横向 ⋯。
      icon: FushiRoleIcons.of(anchorContext).more,
      tooltip: t.common_more_actions,
      // Apple：收进来的动作带角标（如待确认身份数）时 ⋯ 也亮红点，不让提醒随
      // 收起消失（设计稿 v5）。M3E 不变。
      badge:
          isGlassDesign(anchorContext) &&
          collapsed.any((FushiIconButton action) => action.badge),
      onTap: () => _showHeaderOverflowMenu(anchorContext, collapsed),
    ),
  );
}

Future<void> _showHeaderOverflowMenu(
  BuildContext anchorContext,
  List<FushiIconButton> collapsed,
) async {
  final PopupMenuPositionBuilder position = fushiMenuAnchorPosition(
    anchorContext,
  );
  final FushiIconButton? choice = await showFushiMenu<FushiIconButton>(
    context: anchorContext,
    positionBuilder: position,
    items: <PopupMenuEntry<FushiIconButton>>[
      for (final FushiIconButton action in collapsed)
        PopupMenuItem<FushiIconButton>(
          value: action,
          enabled: action.enabled && action.onTap != null,
          child: Row(
            children: <Widget>[
              FushiIcon(action.icon, size: 20),
              const SizedBox(width: 12),
              Expanded(child: Text(action.label ?? action.tooltip)),
            ],
          ),
        ),
    ],
  );
  final FutureOr<void> Function()? onTap = choice?.onTap;
  if (onTap == null) return;
  // 被收纳的动作由「⋯」代为派发：触发控件记成「⋯」（库页筛选面板据此锚在页头
  // 右侧动作区下沿、关闭后焦点回到「⋯」）。
  if (!anchorContext.mounted) {
    await onTap();
    return;
  }
  await FushiActionOrigin.dispatch(anchorContext, onTap);
}

/// 外壳大标题条右侧的页头动作（页头登记进 [FushiShellActionsSlot] 的就是它）。
///
/// 两套设计系统都是标题行右侧的一排图标：Apple 由 [FushiToolbar] 收进一枚
/// 液态玻璃胶囊（iOS 26 / macOS 26 大标题行工具栏），MD3 是 top app bar 的
/// actions 位（无底一排图标按钮）。一律纯图标（文案是 tooltip）——标题行上
/// 放图标 + 文字的药丸会把大标题挤没。外壳给的宽放不下时，按
/// [fushiResolveHeaderActions]（与页头同一套判据、同一个菜单）从最低优先级起
/// 逐颗收进 ⋯，全收仍不够才横向滚动兜底。
class FushiShellHeaderActions extends StatefulWidget {
  const FushiShellHeaderActions({
    required this.actions,
    this.appleDesktopActions = const <Widget>[],
    this.appleFloating = false,
    this.search,
    this.menuAnchor,
    super.key,
  });

  final List<Widget> actions;

  /// 只在 Apple macOS 档（Apple 设计系统且 [fushiAppleUsesMacMetrics]）排在
  /// [actions] 最前的动作：macOS 工具栏惯例放进工具栏的动作（如推荐页「刷新」），
  /// iOS 走下拉刷新、M3E 放在内容段头，那两处不出现。
  final List<Widget> appleDesktopActions;

  /// 这份动作所属页头的菜单锚点（见 [FushiPageHeader.menuAnchor]）：铺满本
  /// 动作组，菜单从外壳浮动工具栏胶囊里的触发按钮下方弹出。
  final Widget? menuAnchor;

  /// 这份动作所属页头的可展开搜索（见 [FushiPageHeader.search]）：库页外壳的
  /// 浮动工具栏行在它展开时整行换成搜索栏。
  final FushiHeaderSearchController? search;

  /// Apple 设计系统下画成悬浮工具栏胶囊（库页外壳的浮动工具栏行：
  /// `FushiToolbar(floating: true)`，横滑视口不裁投影）。MD3 不受影响。
  final bool appleFloating;

  /// 这一档实际排出的动作列表（唯一实现）：Apple macOS 档把
  /// [appleDesktopActions] 排在 [actions] 最前，其余档只有 [actions]。
  /// 排版（[_FushiShellHeaderActionsState]）与换组身份
  /// （[FushiFloatingActionsPill]）都从这里取，两处看到的是同一组按钮。
  List<Widget> resolvedActions(BuildContext context) => <Widget>[
    if (isGlassDesign(context) && fushiAppleUsesMacMetrics(context))
      ...appleDesktopActions,
    ...actions,
  ];

  @override
  State<FushiShellHeaderActions> createState() =>
      _FushiShellHeaderActionsState();
}

class _FushiShellHeaderActionsState extends State<FushiShellHeaderActions> {
  final FushiHeaderOverflowFit _overflowFit = FushiHeaderOverflowFit();

  /// 主位（[FushiMastheadTrailingScope]）上一帧量到的实际宽；null = 还没量到，
  /// 先按 scope 给的估算宽。主位可能不止一颗按钮（首页头像 + 配置胶囊），
  /// 只按估算扣预算会把「⋮」挤出可视区。
  double? _trailingWidth;

  void _onTrailingSize(Size size) {
    if (_trailingWidth == size.width) return;
    // 布局阶段量到的尺寸：下一帧再按它重算收纳。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _trailingWidth != size.width) {
        setState(() => _trailingWidth = size.width);
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  Widget build(BuildContext context) {
    final bool apple = isGlassDesign(context);
    return fushiHeaderActionsWithMenuAnchor(
      _buildActions(context, apple),
      widget.menuAnchor,
    );
  }

  Widget _buildActions(BuildContext context, bool apple) {
    final List<Widget> actions = widget.resolvedActions(context);
    // 库页「页头大字」顶栏（重设计外壳，MD3 与 Apple 都生效）：每个动作一枚
    // 连体按钮。收进「⋯」的判定照旧，只是每颗按钮更宽（48 + 间隙 3，估算口径
    // 一颗约 44），预算按比例收紧，免得估算放得下、实际排不下。
    final bool masthead =
        fushiMastheadRoleOf(context) == FushiMastheadRole.primary;
    // M3E 页头大字：主位（导入 / 头像）并进本组，排在「⋮」之前。
    final FushiMastheadTrailingScope? primary = masthead && !apple
        ? FushiMastheadTrailingScope.maybeOf(context)
        : null;
    final Widget? trailing = primary?.trailing;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double reserve = trailing == null
            ? 0
            : (_trailingWidth ?? primary!.extent) + kFushiMastheadActionGap;
        // −16：Apple 工具栏胶囊两端的内边距与 MD3 按钮组胶囊内边距的余量。
        final List<Widget> resolved = fushiResolveHeaderActions(
          context,
          actions: masthead && apple && widget.search != null
              ? <Widget>[
                  for (final Widget action in actions)
                    if (action.key !=
                        const ValueKey<String>('fushi-header-search-button'))
                      action,
                ]
              : actions,
          // 窄窗有主位时其余动作全收进「⋮」，右上角只留 主位 + ⋮（2026-12-15
          // 用户：窄屏留账号、配置、更多操作就够了）。
          budget: masthead && trailing != null && fushiMastheadCompact(context)
              ? 0
              : masthead
              ? (constraints.maxWidth - 16 - reserve) *
                    (44 /
                        (kFushiMastheadActionExtent + kFushiMastheadActionGap))
              : constraints.maxWidth - 16,
          collapsePinned: masthead,
          fit: _overflowFit,
        ).items;
        final List<Widget> items = trailing == null
            ? resolved
            : fushiMastheadItemsWithTrailing(
                resolved,
                _FushiSizeReporter(
                  // 稳定身份：主位随「⋮」出没在组里换下标，按 key 对上才不会被
                  // 当成新子树重建（重建会丢掉配置胶囊已载入的配置列表，宽度归零
                  // → 收纳变 → 下标又变，页头来回跳）。
                  key: const ValueKey<String>('fushi-masthead-primary'),
                  onSize: _onTrailingSize,
                  child: trailing,
                ),
                isOverflow: fushiIsHeaderOverflowItem,
              );
        if (masthead && apple) {
          // Apple 库页导航栏：库的 bar button 渲染——每个动作一枚独立的中性
          // 玻璃圆钮（GlassBarItemBackground.separate），跟随画质档位。🔍 不在
          // 栏上：搜索是大标题下的整宽搜索框（见 [_AppleHeaderSearchField]）。
          return FushiHeaderLabelScope(
            expandLabels: false,
            child: HorizontalDragScrollable(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const ClampingScrollPhysics(),
                clipBehavior: Clip.none,
                child: FushiAppleBarCluster(
                  items: items,
                  compact: fushiMastheadCompact(context),
                ),
              ),
            ),
          );
        }
        if (masthead) {
          return FushiHeaderLabelScope(
            expandLabels: false,
            child: HorizontalDragScrollable(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const ClampingScrollPhysics(),
                child: FushiMastheadActionGroup(items: items),
              ),
            ),
          );
        }
        if (apple && widget.appleFloating) {
          return FushiHeaderLabelScope(
            expandLabels: false,
            child: HorizontalDragScrollable(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const ClampingScrollPhysics(),
                clipBehavior: Clip.none,
                child: FushiToolbar(floating: true, children: items),
              ),
            ),
          );
        }
        // MD3（M3E）：图标动作收进一枚悬浮按钮组胶囊，与页头 / 顶栏同一形态；
        // 带文字的动作自身就是一枚同高胶囊按钮，排在组旁（见
        // [fushiFloatingHeaderActionGroups]），不再被包进组胶囊。
        final Widget toolbar = apple
            ? fushiAppleHeaderActionGroups(context, items)
            : fushiFloatingHeaderActionGroups(
                items,
                (List<Widget> icons) => FushiToolbar(children: icons),
              );
        return FushiHeaderLabelScope(
          expandLabels: false,
          child: HorizontalDragScrollable(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const ClampingScrollPhysics(),
              child: toolbar,
            ),
          ),
        );
      },
    );
  }
}

/// 把常驻菜单锚点 [menuAnchor]（`FushiHeaderMenuAnchor`）铺满动作组 [actions]：
/// 锚点在这个坐标系里把锚框挪到触发控件（按钮或 ⋯）上，菜单从触发控件下沿
/// 弹出（BUG-4715）。null 时原样返回。
Widget fushiHeaderActionsWithMenuAnchor(Widget actions, Widget? menuAnchor) {
  if (menuAnchor == null) return actions;
  return Stack(
    clipBehavior: Clip.none,
    children: <Widget>[
      actions,
      Positioned.fill(child: menuAnchor),
    ],
  );
}

/// 底部安全区（iOS home indicator / Android 手势条）的高度。
///
/// [FushiPageScaffold] / [FushiToolScaffold] 的 body 外层 `SafeArea` 是
/// `bottom: false`——底部 inset **不扣 viewport**，让内容能一直画到屏幕最底（否则那条
/// 34pt 就是一条谁也用不了的底色空白，滚动内容在切线处被拦腰截断，BUG-2440）。代价是
/// body 自己得把这段补进滚动 padding，不然末项静止时被手势条压住。
///
/// 取 `padding` 而不是 `viewPadding`：键盘弹出时 `padding.bottom` 归零（那段已被
/// `viewInsets` 接管），跟着归零才不会在键盘上方多顶一块空白；桌面与无手势条的设备上
/// 本来就是 0，本函数与整套改动一并成为空操作。
double bottomSafeInsetOf(BuildContext context) =>
    MediaQuery.paddingOf(context).bottom;

/// 把底部安全区补进 [base] 的下边（**相加**，不是取 max）。
///
/// 这里与 BUG-383「逐边 max、不相加」的口径**故意不同**，因为语义不同：那边两个值描述
/// 的是同一段「离屏幕边缘的距离」（控件 margin vs 系统 inset），取大的即可；这里 [base]
/// 是内容与内容之间的呼吸位（卡片间距 / 页边距），系统 inset 是被手势条吃掉的不可用区，
/// 两段各自成立——只取 max 会让末项贴着手势条，视觉上比别的项少一截间距。
EdgeInsets withBottomSafeInset(BuildContext context, EdgeInsets base) =>
    base.copyWith(bottom: base.bottom + bottomSafeInsetOf(context));

class FushiPageScaffold extends StatefulWidget {
  const FushiPageScaffold({
    required this.title,
    required this.body,
    super.key,
    this.subtitle,
    this.actions = const <Widget>[],
    this.leading,
    this.automaticallyImplyLeading = true,
    this.floatingActionButton,
    this.floatingActionButtonLocation,
    this.headerBottom,
    this.bottomNavigationBar,
    this.headerCompact,
    this.extendBodyBehindHeader = true,
    this.header,
    this.materialHeader,
    this.headerTitle,
    this.revealTitleAfterScroll,
    this.masthead,
    this.mastheadBottom,
  });

  final String title;

  /// 重设计外壳（`shellRedesignActive`，墨水屏除外）下改用二级页的页头大字外壳
  /// （[FushiMastheadScaffold]：返回键 + 页名大字 + 平铺裸图标动作，放不下才收
  /// 「⋯」，滚动后页名收缩、垫 90% 底色 + 模糊底板）。[title] / [actions] /
  /// [leading] / [automaticallyImplyLeading] / [extendBodyBehindHeader] / 悬浮
  /// 按钮 / 底栏照用；页名行下方一行取 [mastheadBottom]，没有时取 [headerTitle]
  /// （页签）或 [headerBottom]；[subtitle] 画在页名下一行；[revealTitleAfterScroll]
  /// 映射为「正文自带大标题、页名滚过该偏移后淡入」（[FushiMastheadFrame.titleInBody]
  /// + `titleRevealOffset`）。[header] 在这一形态下不生效。墨水屏照旧走原来的页头。
  ///
  /// null（默认）= [header] 为 null 时开启：二级页统一成现行页头（2026-11-15
  /// 所有者「二级页还是胶囊」）。自带整条页头的页面（[header] 非 null）照旧；
  /// 页头必须是自定义形态、又不传 [header] 的页面显式传 false。
  final bool? masthead;

  /// [masthead] 的生效值（见其注释）。
  bool get mastheadEnabled => masthead ?? header == null;

  /// [masthead] 形态页名行下方的一行（页签 / 筛选条）。
  final Widget? mastheadBottom;

  /// 非 null = 页头标题初始隐藏，正文竖向滚过这个距离（逻辑像素）后淡入。
  /// 给「正文顶部已有同名大标题」的详情页用（[MediaDetailLayout] 的 hero）：
  /// 否则顶栏胶囊与 hero 各有一个相同标题。返回键 / 动作不受影响。
  final double? revealTitleAfterScroll;

  /// 整条替换默认的 [FushiPageHeader]（仍挂页头收起外壳与让位测高）。给「页头
  /// 本身就是一条悬浮工具栏」的页面用（更新中心：`[返回] [域筛选 …] ⋯`，
  /// [FushiFloatingTopBar]）；非 null 时 [subtitle] / [actions] / [leading] /
  /// [headerBottom] 不再生效，返回键由 [header] 自己画。[title] 仍作页面名
  /// 进无障碍语义。
  final Widget? header;

  /// 只在 M3E（含墨水屏）下生效的 [header]：Apple 设计系统的二级页走标准导航栏
  /// （由 [title] / [actions] / [headerBottom] 组成），不画页面自绘的整条页头。
  /// 「M3E 是自绘悬浮顶栏、Apple 是系统导航栏」的页面传它，不在页面里按皮肤
  /// 挑 [header]。[header] 非 null 时以 [header] 为准。
  final Widget? materialHeader;

  /// 当前设计系统下实际生效的整条页头（[header]，否则 M3E 下的 [materialHeader]）。
  Widget? headerOf(BuildContext context) =>
      header ?? (isGlassDesign(context) ? null : materialHeader);
  final String? subtitle;
  final Widget body;

  /// 非 null 时用它占据页头主位（[FushiPageHeader.customTitle]）：分段导航直接与
  /// 返回键同一行，不再画 [title] 文字标题（它只剩语义 / 调试用途），[subtitle] 与
  /// [headerBottom] 不显示。主位组件经 [FushiHeaderCrampScope] 上报自然宽时，放不下
  /// 的 [actions] 自动收进 ⋯ 菜单。[header] 非 null 时整条页头由它接管，本字段不生效。
  final Widget? headerTitle;

  /// **默认开启**（2026-10-06 结构收口：「页头 + 正文上下排」时页头收起后让出
  /// 的那段是实色空白、正文在页头下沿被硬切——统计中心等截图）。正文必须消费
  /// `MediaQuery.paddingOf(context).top`（`ListView` / `GridView` 默认 padding、
  /// `SafeArea`、`SliverSafeArea` 或显式加进内边距）；确实无法让内容滚到页头
  /// 底下的页面（WebView、定高版面）显式传 false，并写明理由（守卫
  /// `floating_top_scrim_guard_test.dart` 按白名单管）。
  ///
  /// 正文铺到页头底下（与 [Scaffold.extendBodyBehindAppBar] 同义）：页头只是
  /// 几颗浮在正文上的胶囊，正文从窗口顶端画起（详情页的 fanart / 模糊背景
  /// 一直铺到顶）。正文经 `MediaQuery.paddingOf(context).top` 拿到「状态栏 +
  /// 页头」的让位高度，自己决定哪些东西让开（[MediaDetailLayout] 即如此）。
  /// 内容滚离顶部后的可读性只靠共享 [FushiTopFadeScrim] 从顶端连续渐隐，
  /// 不画任何整宽底带。只在 Material（M3E 悬浮页头）下生效；Apple 设计系统
  /// 的页头不是悬浮胶囊，仍按竖排处理。
  final bool extendBodyBehindHeader;
  final List<Widget> actions;
  final Widget? leading;

  /// Whether a route back button is inserted when [leading] is null.
  ///
  /// The button is rendered inside [FushiPageHeader], beside the title. Older
  /// versions put it in a separate, otherwise-empty [AppBar], which wasted a
  /// full row and left the title visually detached from its navigation action.
  final bool automaticallyImplyLeading;
  final Widget? floatingActionButton;
  final FloatingActionButtonLocation? floatingActionButtonLocation;
  final Widget? headerBottom;
  final Widget? bottomNavigationBar;
  final bool? headerCompact;

  @override
  State<FushiPageScaffold> createState() => _FushiPageScaffoldState();
}

class _FushiPageScaffoldState extends State<FushiPageScaffold> {
  // Owns a PrimaryScrollController so a [body] built from a primary ScrollView
  // (CustomScrollView/ListView with no explicit controller) attaches here. The
  // gamepad LB/RB page-scroll fallback reaches it via
  // PrimaryScrollController.maybeOf even on pure-display pages with no focus
  // geometry (e.g. reading statistics), where D-pad edge takeover can't help.
  final ScrollController _scrollController = ScrollController();

  /// M3E 悬浮页头「内容往下滚收起、往回滚出现」（Apple 设计系统不喂通知，
  /// 页头恒在）。
  final FushiScrollAwayController _chrome = FushiScrollAwayController();

  /// [FushiPageScaffold.header] 是模块页页头大字（[FushiStaticMasthead]）时的
  /// 库页同款工具区 controller（显隐 + 大字随滚动收缩的偏移）。`late`：只有走
  /// 这一形态的页面才建；热重载时已存在的 State 也能建出来。
  late final FushiFloatingChromeController _moduleMastheadChrome =
      FushiFloatingChromeController();

  /// [FushiPageScaffold.extendBodyBehindHeader] 下页头的实测高度（不含状态栏）。
  double _headerHeight = 0;

  /// [FushiPageScaffold.extendBodyBehindHeader] 下正文是否已滚离顶部（内容在
  /// 页头底下）：驱动顶部渐隐遮罩。
  final ValueNotifier<bool> _scrolledUnder = ValueNotifier<bool>(false);

  /// Apple 导航栏形态下正文是否已滚到栏下面（驱动 soft scroll edge）。`late`：
  /// 热重载时已存在的 State 也能建出来。
  late final ValueNotifier<bool> _appleScrolledUnder = ValueNotifier<bool>(
    false,
  );

  /// [FushiPageScaffold.revealTitleAfterScroll]：标题是否已该显示。
  final ValueNotifier<bool> _titleRevealed = ValueNotifier<bool>(false);

  /// [FushiPageScaffold.masthead] 形态下 [FushiPageScaffold.revealTitleAfterScroll]
  /// 的偏移源（[FushiMastheadFrame.titleRevealOffset] 要可监听的值）。
  late final ValueNotifier<double> _mastheadRevealOffset =
      ValueNotifier<double>(widget.revealTitleAfterScroll ?? 0);

  @override
  void didUpdateWidget(covariant FushiPageScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    final double? reveal = widget.revealTitleAfterScroll;
    if (reveal != null) _mastheadRevealOffset.value = reveal;
  }

  void _onHeaderHeight(double height) {
    if (!mounted || height == _headerHeight) return;
    setState(() => _headerHeight = height);
  }

  /// 主滚动区深度：版面修正通知只认它（见 [FushiScrollOwnerDepth]）。
  final FushiScrollOwnerDepth _scrollOwner = FushiScrollOwnerDepth();

  /// 竖向滚动位置的来源：用户 / 动画滚动（[ScrollUpdateNotification]）与版面
  /// 修正（[ScrollMetricsNotification]：列表缩短 / 视口变高把位置夹回顶部只发
  /// 这一种，漏掉它遮罩与标题会停在「已滚动」态；只认主滚动区，嵌套小列表的首次
  /// 布局不算）。其它通知返回 null。
  ScrollMetrics? _verticalScrollMetrics(Notification notification) {
    if (notification is ScrollUpdateNotification) {
      _scrollOwner.claim(notification);
    }
    final ScrollMetrics? metrics = switch (notification) {
      ScrollUpdateNotification(:final ScrollMetrics metrics) => metrics,
      final ScrollMetricsNotification n when _scrollOwner.owns(n) => n.metrics,
      _ => null,
    };
    if (metrics == null || metrics.axis != Axis.vertical) return null;
    return metrics;
  }

  void _trackTitleReveal(Notification notification) {
    final double? after = widget.revealTitleAfterScroll;
    if (after == null) return;
    final ScrollMetrics? metrics = _verticalScrollMetrics(notification);
    if (metrics != null) _titleRevealed.value = metrics.extentBefore > after;
  }

  bool _trackScrolledUnder(Notification notification) {
    _trackTitleReveal(notification);
    // 只看竖向轴、不限深度：正文常是横向 TabBarView 套各页竖向列表（统计
    // 中心），竖向滚动的 depth 是 1。
    final ScrollMetrics? metrics = _verticalScrollMetrics(notification);
    if (metrics != null) _scrolledUnder.value = metrics.extentBefore > 0;
    return false;
  }

  @override
  void initState() {
    super.initState();
    // Register as the active page scroll controller so the gamepad LB/RB
    // page-scroll fallback can reach this page's body even when focus rests on
    // the top-level fallback node (a pure-display page with nothing focusable),
    // which is an ancestor of this controller and thus invisible to
    // PrimaryScrollController.maybeOf.
    PageScrollRegistry.push(_scrollController);
  }

  @override
  void dispose() {
    PageScrollRegistry.pop(_scrollController);
    _scrollController.dispose();
    _chrome.dispose();
    _moduleMastheadChrome.dispose();
    _scrolledUnder.dispose();
    _titleRevealed.dispose();
    _appleScrolledUnder.dispose();
    _mastheadRevealOffset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Apple（Cupertino）的二级页默认是 iOS 27 / macOS 27 导航栏（下面的
    // [FushiPageHeader] 导航行），不走页头大字；显式 `masthead: true`（库页等）
    // 照旧。
    final Widget? pageHeader = widget.headerOf(context);
    final bool masthead =
        widget.masthead ?? (pageHeader == null && !isGlassDesign(context));
    if (masthead && shellRedesignActive(context)) {
      return _buildMasthead(context);
    }
    if (pageHeader is FushiStaticMasthead && shellRedesignActive(context)) {
      return _buildModuleMasthead(context);
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget? effectiveLeading =
        widget.leading ??
        (widget.automaticallyImplyLeading ? _defaultLeading(context) : null);
    final bool floatingChrome = !isGlassDesign(context);
    final bool extendBody = widget.extendBodyBehindHeader && floatingChrome;
    Widget buildHeader(bool? titleRevealed) => FushiScrollAwayChrome(
      controller: _chrome,
      enabled: floatingChrome,
      child: pageHeader != null
          ? Semantics(
              label: widget.title,
              container: true,
              explicitChildNodes: true,
              child: pageHeader,
            )
          : widget.headerTitle != null
          ? FushiPageHeader.customTitle(
              title: widget.headerTitle!,
              leading: effectiveLeading,
              actions: widget.actions,
              compact: widget.headerCompact ?? effectiveLeading != null,
            )
          : FushiPageHeader(
              title: widget.title,
              subtitle: widget.subtitle,
              leading: effectiveLeading,
              actions: widget.actions,
              bottom: widget.headerBottom,
              compact: widget.headerCompact ?? effectiveLeading != null,
              titleRevealed: titleRevealed,
            ),
    );
    final Widget header = widget.revealTitleAfterScroll == null
        ? buildHeader(null)
        : ValueListenableBuilder<bool>(
            valueListenable: _titleRevealed,
            builder: (BuildContext context, bool revealed, Widget? _) =>
                buildHeader(revealed),
          );
    return PrimaryScrollController(
      controller: _scrollController,
      // Inherit on EVERY platform. The default is mobile-only, which would
      // leave the body's primary ScrollView UNATTACHED on desktop (and, worse,
      // shadow this controller with PrimaryScrollController.none) — but the
      // gamepad LB/RB page-scroll fallback that reaches this controller is a
      // desktop feature. All-platform inherit makes the body scroll reachable
      // everywhere.
      automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
      child: Scaffold(
        backgroundColor: fushiPageBackgroundColor(context),
        floatingActionButton: widget.floatingActionButton,
        floatingActionButtonLocation: widget.floatingActionButtonLocation,
        bottomNavigationBar: FushiKeyboardFollowingBar.wrap(
          widget.bottomNavigationBar,
        ),
        body: extendBody
            ? _buildBodyBehindHeader(context, header)
            : SafeArea(
                // bottom:false —— 底部安全区（iOS home indicator / Android 手势条）**不在这里
                // 扣**，交给 body 自己按 [bottomSafeInsetOf] 加进内容 padding（BUG-2440）。
                // SafeArea 扣底是把 viewport 硬切在手势条之上：那条 34pt 变成一条谁也用不了的
                // 底色空白，滚动内容在切线处被拦腰截断（卡片边框、文字切一半），怎么滚都进不去；
                // 更糟的是它同时 removePadding 把 padding.bottom 清零，让 body 里**已经写好**的
                // `+ mediaPadding.bottom` 集体变成死代码（settings 三处渲染器都中招）。
                // 让内容滚过安全区、只在滚动 padding 里补偿，才是这两条诉求（不留空白 + 末项
                // 不被压）唯一同时成立的形态。与 BUG-383 / BUG-1783 同一范式：拿掉 SafeArea、
                // 改走显式 inset，逐边取值不相加。
                bottom: false,
                // stretch (not start) so every page body receives a tight full-width
                // constraint. Under start the cross axis stays loose, and any body
                // that shrink-wraps its width (e.g. a vertical SingleChildScrollView
                // like FushiLogPanel) collapses into a tall, content-width column on
                // the left instead of filling the page. The header left-aligns its
                // own content internally, so it is unaffected by stretch.
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    // 结构恒定：两套设计系统都挂着收起外壳与滚动监听，Apple 下只是
                    // 不喂通知（页头恒显示）。
                    header,
                    Expanded(
                      // 页头收起只上移淡出、占位高度不变（不改正文视口，BUG-2975），
                      // 正文顶边因此停在一段空白下沿；收起时在正文顶边加一道渐隐，
                      // 内容柔和淡出而不是被硬切。正文是任意组件、无法统一加滚动
                      // 内边距，所以页头不叠放到正文上。
                      child: Stack(
                        fit: StackFit.passthrough,
                        children: <Widget>[
                          NotificationListener<Notification>(
                            onNotification: (Notification notification) {
                              _trackTitleReveal(notification);
                              if (!floatingChrome) {
                                final ScrollMetrics? m = _verticalScrollMetrics(
                                  notification,
                                );
                                if (m != null) {
                                  _appleScrolledUnder.value =
                                      m.extentBefore > 0.5;
                                }
                              }
                              return floatingChrome &&
                                  _chrome.handleNotification(notification);
                            },
                            child: widget.body,
                          ),
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            child: ListenableBuilder(
                              listenable: _chrome,
                              builder: (BuildContext context, Widget? scrim) =>
                                  AnimatedOpacity(
                                    opacity: floatingChrome && _chrome.hidden
                                        ? 1
                                        : 0,
                                    duration: fushiMotionDuration(
                                      context,
                                      FushiMotion.short,
                                    ),
                                    child: scrim,
                                  ),
                              // 遮罩顶边紧贴页头让出的那段页面底色（正文视口在这条
                              // 线上被裁掉）：从 1 起才看不出切线。
                              child: FushiTopFadeScrim(
                                solidHeight: 0,
                                topOpacity: 1,
                                color: tokens.surfaces.page,
                              ),
                            ),
                          ),
                          // Apple（iOS 27）：正文滚到导航栏下面时，栏下沿是库的
                          // soft scroll edge（GlassScrollEdgeEffect，不模糊）。
                          if (!floatingChrome)
                            Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              child: ValueListenableBuilder<bool>(
                                valueListenable: _appleScrolledUnder,
                                builder:
                                    (
                                      BuildContext context,
                                      bool under,
                                      Widget? _,
                                    ) => FushiAppleSoftScrollEdge(
                                      visible: under,
                                      color: tokens.surfaces.page,
                                    ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  /// [FushiPageScaffold.header] 是模块页页头大字（[FushiStaticMasthead]，复习页
  /// 等）：与首页 / 库页同一套页头大字工具区（`FushiFloatingChromeOverlay(
  /// masthead: true)`）——大字随滚动收缩、往下滚收起往回滚弹出、内容从页头底下
  /// 穿过、底板（90% 页面底色 + 模糊）随滚动渐入，MD3 与 Apple 同一口径。原来
  /// 它走下面的「收起外壳 + 正文」：大字钉死不收、正文在页头下沿被硬切，与其它
  /// 模块不一致。正文照 [FushiPageScaffold.extendBodyBehindHeader] 的约定从
  /// `MediaQuery.paddingOf(context).top` 拿让位（= 工具区下沿）。
  Widget _buildModuleMasthead(BuildContext context) {
    return PrimaryScrollController(
      controller: _scrollController,
      automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
      child: Scaffold(
        backgroundColor: fushiPageBackgroundColor(context),
        floatingActionButton: widget.floatingActionButton,
        floatingActionButtonLocation: widget.floatingActionButtonLocation,
        bottomNavigationBar: FushiKeyboardFollowingBar.wrap(
          widget.bottomNavigationBar,
        ),
        body: SafeArea(
          // 底部安全区交给正文（同 [build] 里竖排形态的说明，BUG-2440）。
          bottom: false,
          child: FushiFloatingChromeScope(
            controller: _moduleMastheadChrome,
            child: FushiFloatingChromeOverlay(
              masthead: true,
              chrome: Semantics(
                label: widget.title,
                container: true,
                explicitChildNodes: true,
                child: widget.headerOf(context),
              ),
              child: NotificationListener<ScrollNotification>(
                onNotification: (ScrollNotification notification) {
                  if (fushiNotificationDrivesPageChrome(notification)) {
                    _moduleMastheadChrome.handleScrollNotification(
                      notification,
                    );
                  }
                  return false;
                },
                child: Builder(
                  builder: (BuildContext context) {
                    // 工具区让位改由 MediaQuery 顶部 padding 下发（正文按
                    // [FushiPageScaffold.extendBodyBehindHeader] 的约定消费），
                    // 子树里的 inset 归零，不重复让。
                    final double inset = FushiFloatingChromeInset.of(context);
                    final MediaQueryData media = MediaQuery.of(context);
                    return MediaQuery(
                      data: media.copyWith(
                        padding: media.padding.copyWith(top: inset),
                        viewPadding: media.viewPadding.copyWith(top: inset),
                      ),
                      child: FushiFloatingChromeInset(
                        top: 0,
                        child: widget.body,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// [FushiPageScaffold.masthead]：二级页的页头大字外壳。主滚动控制器仍是本页
  /// 这一个（[PageScrollRegistry] 已在 initState 登记），外壳不再另挂。
  Widget _buildMasthead(BuildContext context) {
    final String? subtitle = widget.subtitle;
    final bool reveal = widget.revealTitleAfterScroll != null;
    return PrimaryScrollController(
      controller: _scrollController,
      automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
      child: FushiMastheadScaffold(
        ownPrimaryScroll: false,
        title: widget.title,
        subtitle: subtitle == null || subtitle.trim().isEmpty
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FushiDesignTokens.of(context).type.listSubtitle,
                ),
              ),
        titleInBody: reveal,
        titleRevealOffset: reveal ? _mastheadRevealOffset : null,
        actions: widget.actions,
        leading: widget.leading,
        implyBack: widget.automaticallyImplyLeading,
        bottom:
            widget.mastheadBottom ?? widget.headerTitle ?? widget.headerBottom,
        extendBodyBehindHeader: widget.extendBodyBehindHeader,
        floatingActionButton: widget.floatingActionButton,
        floatingActionButtonLocation: widget.floatingActionButtonLocation,
        bottomNavigationBar: widget.bottomNavigationBar,
        body: widget.body,
      ),
    );
  }

  /// [FushiPageScaffold.extendBodyBehindHeader]：正文占满整页（从窗口顶端画
  /// 起），页头浮在它上面；正文的 MediaQuery 顶部 padding = 状态栏 + 页头实测
  /// 高度（与 [Scaffold.extendBodyBehindAppBar] 同一约定）。页头收起只是上移
  /// 淡出，让位高度恒定，不改正文版面。左右安全区照常扣（横屏刘海）。
  Widget _buildBodyBehindHeader(BuildContext context, Widget header) {
    final MediaQueryData media = MediaQuery.of(context);
    final double statusTop = media.padding.top;
    final double inset = statusTop + _headerHeight;
    return SafeArea(
      top: false,
      bottom: false,
      child: OverlayChromeWheelForwarder(
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: MediaQuery(
                data: media.copyWith(
                  padding: media.padding.copyWith(
                    top: inset,
                    left: 0,
                    right: 0,
                  ),
                  viewPadding: media.viewPadding.copyWith(top: inset),
                ),
                child: NotificationListener<Notification>(
                  onNotification: (Notification notification) {
                    _trackScrolledUnder(notification);
                    return _chrome.handleNotification(notification);
                  },
                  child: widget.body,
                ),
              ),
            ),
            // 顶部可读性：从窗口顶端起、跨过整条页头连续降到 0 的共享渐隐
            // （无实色段、无硬边），只在内容滚到页头底下时出现。
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ValueListenableBuilder<bool>(
                valueListenable: _scrolledUnder,
                builder: (BuildContext context, bool under, Widget? scrim) =>
                    AnimatedOpacity(
                      opacity: under ? 1 : 0,
                      duration: fushiMotionDuration(context, FushiMotion.short),
                      child: scrim,
                    ),
                child: FushiTopFadeScrim(
                  solidHeight: 0,
                  fadeExtent: inset + kFushiTopFadeExtent,
                  topOpacity: kFushiTopScrimOverlayOpacity,
                ),
              ),
            ),
            Positioned(
              top: statusTop,
              left: 0,
              right: 0,
              child: FushiHeightReporter(
                onHeight: _onHeaderHeight,
                child: header,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 页头默认返回键（[leading] 为 null 且当前路由可 pop 时插入）。
  ///
  /// 命中盒必须撑到 [kMinInteractiveDimension]（48）：被它取代的
  /// `Scaffold.appBar` 自动 [BackButton] 本就是 48×48 的 [IconButton]，而
  /// [FushiIconButton] 在 `padding: EdgeInsets.zero` + 无 constraints 下只有图标
  /// 本体那么大（24×24）——手机触屏上就成了「点不中的返回箭头」，也与
  /// 本脚手架**显式**传入的 [BackButton]（新手引导等）不是
  /// 同一命中口径。图标视觉尺寸不变，只把 InkWell 命中盒撑开。
  ///
  /// 与 [FushiToolScaffold] 同名方法看着一样但**不能合并**：那边整条工具条
  /// 只有 44 高，它在外层用 `SizedBox.square(40)` 自己撑命中盒，塞不下 48。
  ///
  /// 判据是 [fushiRouteImpliesBack]（本页路由，不是整个导航栈：弹出菜单压栈时
  /// 根页不该长出返回键）；没有 Navigator 的场景（裸组件测试 / 嵌入式外壳）只是
  /// 没有返回键，不该整页抛异常。
  Widget? _defaultLeading(BuildContext context) {
    if (!fushiRouteImpliesBack(context)) return null;
    // Apple：返回键统一为导航栏的玻璃圆钮（SF chevron，44pt）。
    if (isGlassDesign(context)) return const FushiRouteBackButton();
    return FushiIconButton(
      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
      icon: FushiIcons.back,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(
        minWidth: kMinInteractiveDimension,
        minHeight: kMinInteractiveDimension,
      ),
      onTap: () => Navigator.of(context).maybePop(),
    );
  }
}

class FushiToolScaffold extends StatelessWidget {
  const FushiToolScaffold({
    required this.title,
    required this.body,
    super.key,
    this.leading,
    this.actions = const <Widget>[],
    this.subtitle,
    this.bottom,
    this.bottomNavigationBar,
    this.backgroundColor,
  }) : titleWidget = null;

  const FushiToolScaffold.customTitle({
    required Widget title,
    required this.body,
    super.key,
    this.leading,
    this.actions = const <Widget>[],
    this.subtitle,
    this.bottom,
    this.bottomNavigationBar,
    this.backgroundColor,
  }) : title = null,
       titleWidget = title;

  final String? title;
  final Widget? titleWidget;
  final Widget body;
  final Widget? leading;
  final List<Widget> actions;

  /// 页名下一行（如词典管理页的「配置 · 名字」按钮，可交互）。与页名分开传：
  /// 页名保持纯文字才能走页头大字（[_mastheadTitle]），副标题塞进标题组件会让
  /// 整页退回旧胶囊顶栏（BUG-5410）。页头大字形态下画在页名下方
  /// （[FushiMastheadScaffold.subtitle]），旧形态画在顶栏行下方。
  final Widget? subtitle;
  final Widget? bottom;
  final Widget? bottomNavigationBar;
  final Color? backgroundColor;

  /// 页头大字形态用的页名：纯文字标题（含 [FushiToolScaffold.customTitle] 传
  /// 的单个 [Text]）；自定义组件标题（带副标题按钮等）取不到页名时为 null。
  String? get _mastheadTitle {
    final String? plain = title;
    if (plain != null) return plain;
    final Widget? custom = titleWidget;
    if (custom is Text) return custom.data;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final String? mastheadTitle = _mastheadTitle;
    // 重设计外壳（墨水屏除外）：与 [FushiPageScaffold] 同一现行页头——返回键 +
    // 页名大字 + 平铺裸图标动作（放不下收「⋯」），滚动后页名收缩、垫底板。
    // 工具页正文多是定高面板 / 自带滚动的分栏，排在页头下沿以下
    // （不叠放到页头底下），也不另挂主滚动控制器（分栏里多个
    // 竖向列表不能共用一个）。
    if (mastheadTitle != null && shellRedesignActive(context)) {
      return FushiMastheadScaffold(
        title: mastheadTitle,
        actions: actions,
        leading: leading,
        subtitle: subtitle,
        bottom: bottom,
        extendBodyBehindHeader: false,
        ownPrimaryScroll: false,
        backgroundColor: backgroundColor,
        bottomNavigationBar: bottomNavigationBar,
        body: body,
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget? effectiveLeading = leading ?? _defaultLeading(context);

    return Scaffold(
      backgroundColor: backgroundColor ?? fushiPageBackgroundColor(context),
      bottomNavigationBar: FushiKeyboardFollowingBar.wrap(bottomNavigationBar),
      body: SafeArea(
        // 与 [FushiPageScaffold] 同一口径（BUG-2440）：底部 inset 不扣 viewport。
        // 本脚手架的底部动作条走 [Scaffold.bottomNavigationBar]（在这层 SafeArea 之外、
        // 各自已套 SafeArea），不受影响；body 的滚动内容按 [withBottomSafeInset] 补偿。
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spacing.gap,
                4,
                tokens.spacing.gap,
                2,
              ),
              // Apple 设计系统（iOS 26 / macOS 26 导航栏）：栏本身透明、不再整条
              // 装进玻璃胶囊——返回键是玻璃圆钮、标题按导航栏 inline 字阶（移动
              // 居中 / 桌面靠前）、动作收进 [FushiToolbar] 玻璃胶囊。
              child: SizedBox(
                // MD3（M3E 悬浮工具条）：返回键 / 标题 / 动作各是一枚
                // [kFushiPageChromeExtent] 高的悬浮胶囊，行高与胶囊同高（行高
                // 小于胶囊会把返回圆压扁、标题胶囊下半截截平）；Apple 是 44
                // 的导航栏行（玻璃圆钮 44pt）。
                height: isGlassDesign(context)
                    ? kFushiAppleNavBarHeight
                    : kFushiPageChromeExtent,
                // BUG-1184：动作区上界原先取 `MediaQuery.sizeOf(context).width * 0.48`
                // ——**整窗宽**。这个脚手架并不总是占满窗口（嵌在分栏/对话框/受限宽面板
                // 里时更常见），此时 0.48×整窗可以超过本行的真实可用宽，Row 直接右溢出。
                // 与 [_FushiPageHeaderRow] 同一类错误，那边已按本地约束修过；这里改用
                // LayoutBuilder 的局部约束，并同样给标题留保底宽，超出的动作横向滚动。
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints constraints) {
                    final double gapHalf = tokens.spacing.gap / 2;
                    final bool floating = !isGlassDesign(context);
                    final double leadingExtent = floating
                        ? kFushiPageChromeExtent
                        : kFushiAppleNavBarHeight;
                    final double leadingWidth = effectiveLeading != null
                        ? leadingExtent + gapHalf
                        : 0;
                    final double titleFloor = constraints.maxWidth.isFinite
                        ? math.min(
                            96.0 * MediaQuery.textScalerOf(context).scale(1),
                            constraints.maxWidth / 3,
                          )
                        : 0.0;
                    final double maxActionsWidth = constraints.maxWidth.isFinite
                        ? (constraints.maxWidth -
                                  leadingWidth -
                                  gapHalf -
                                  titleFloor)
                              .clamp(0.0, double.infinity)
                        : double.infinity;
                    if (!floating) {
                      return _FushiAppleNavRow(
                        height: kFushiAppleNavBarHeight,
                        leading: fushiAppleNavLeading(effectiveLeading),
                        middle: _buildAppleTitle(context),
                        middleSpacing: gapHalf,
                        trailing: actions.isEmpty
                            ? null
                            : ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: maxActionsWidth,
                                ),
                                child: HorizontalDragScrollable(
                                  child: SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    reverse: true,
                                    child: fushiAppleHeaderActionGroups(
                                      context,
                                      actions,
                                    ),
                                  ),
                                ),
                              ),
                      );
                    }
                    return Row(
                      children: <Widget>[
                        if (effectiveLeading != null) ...<Widget>[
                          SizedBox.square(
                            dimension: leadingExtent,
                            child: FushiPageChromeCircle(
                              child: effectiveLeading,
                            ),
                          ),
                          SizedBox(width: gapHalf),
                        ],
                        Expanded(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: FushiPageChromeTitle(
                              title: _buildTitle(tokens),
                            ),
                          ),
                        ),
                        if (actions.isNotEmpty) ...<Widget>[
                          SizedBox(width: gapHalf),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: maxActionsWidth,
                            ),
                            child: HorizontalDragScrollable(
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                reverse: true,
                                child: FushiPageChromeCapsule(
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: actions,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ),
            if (subtitle != null)
              Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  tokens.spacing.gap,
                  0,
                  tokens.spacing.gap,
                  tokens.spacing.gap / 2,
                ),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: subtitle,
                ),
              ),
            if (bottom != null)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.spacing.gap,
                  0,
                  tokens.spacing.gap,
                  tokens.spacing.gap / 2,
                ),
                child: bottom!,
              ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }

  Widget? _defaultLeading(BuildContext context) {
    if (!fushiRouteImpliesBack(context)) return null;
    // Apple：返回键统一为导航栏的玻璃圆钮（SF chevron，44pt）。
    if (isGlassDesign(context)) return const FushiRouteBackButton();
    return FushiIconButton(
      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
      icon: FushiIcons.back,
      padding: EdgeInsets.zero,
      onTap: () => Navigator.of(context).maybePop(),
    );
  }

  /// Apple 导航栏标题：inline 字阶（[fushiAppleNavTitleStyle]），移动端居中。
  Widget _buildAppleTitle(BuildContext context) {
    final TextStyle titleStyle = fushiAppleNavTitleStyle(context);
    final TextAlign align = fushiAppleCompact(context)
        ? TextAlign.start
        : TextAlign.center;
    final Widget? customTitle = titleWidget;
    if (customTitle != null) {
      return DefaultTextStyle.merge(
        style: titleStyle,
        maxLines: 1,
        textAlign: align,
        overflow: TextOverflow.ellipsis,
        child: customTitle,
      );
    }
    return Text(
      title!,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: align,
      style: titleStyle,
    );
  }

  Widget _buildTitle(FushiDesignTokens tokens) {
    final TextStyle titleStyle = tokens.type.listTitle.copyWith(
      color: tokens.surfaces.onSurface,
    );
    final Widget? customTitle = titleWidget;
    if (customTitle != null) {
      return DefaultTextStyle.merge(
        style: titleStyle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        child: customTitle,
      );
    }
    return Text(
      title!,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: titleStyle,
    );
  }
}

class FushiTransientScaffold extends StatelessWidget {
  const FushiTransientScaffold({
    required this.body,
    super.key,
    this.backgroundColor,
    this.safeArea = true,
  });

  final Widget body;
  final Color? backgroundColor;
  final bool safeArea;

  @override
  Widget build(BuildContext context) {
    final Widget content = safeArea ? SafeArea(child: body) : body;
    return Scaffold(
      backgroundColor: backgroundColor ?? fushiPageBackgroundColor(context),
      body: content,
    );
  }
}

class FushiOverlayScaffold extends StatelessWidget {
  const FushiOverlayScaffold({
    required this.body,
    super.key,
    this.safeArea = true,
  });

  final Widget body;
  final bool safeArea;

  @override
  Widget build(BuildContext context) {
    final Widget content = safeArea ? SafeArea(child: body) : body;
    return Scaffold(backgroundColor: Colors.transparent, body: content);
  }
}

/// 导入类对话框统一的「文件选择行」（2026-11 导入对话框统一）。
///
/// 一组选择项读作一个 M3E 分段组（[FushiFilePickerGroup]：2px 缝、首尾大圆角；
/// Apple inset grouped），每行是 tonal 底（MD3 对话框里比面板高一级的
/// surfaceContainerHighest，与填充式输入框同色）+ 行首形状底图标 / 缩略图 +
/// 标题 + 副行（未选写格式 / 用途，已选写文件名）+ 尾部紧凑动作。整行可点。
///
/// - [selected]：已选——底色换成 secondaryContainer、行首图标弹簧换成主色
///   cookie 对勾（有 [thumbnail] 时保留缩略图）；给了 [onClear] 时尾部追加
///   「清除」钮。
/// - [thumbnail]：代替行首图标的预览（封面图），封面选择也并进同一套行。
/// - [below]：标题 / 副行下方的整宽控件（如字幕行的「本地 | 转录」分段）。
///
/// 单独使用（不在 [FushiFilePickerGroup] 里）时是一张独立圆角行。
class FushiFilePickerRow extends StatelessWidget {
  const FushiFilePickerRow({
    required this.title,
    required this.icon,
    super.key,
    this.subtitle,
    this.actions = const <Widget>[],
    this.onTap,
    this.enabled = true,
    this.below,
    this.selected = false,
    this.thumbnail,
    this.onClear,
    this.clearTooltip,
    this.focusId,
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final List<Widget> actions;

  /// 标题 / 副标题下方的整宽控件（如字幕行的「本地 | 转录」分段）：放在行尾
  /// 窄屏会挤掉标题，放这里随行宽伸展。
  final Widget? below;
  final VoidCallback? onTap;
  final bool enabled;

  /// 已选（见类注释）。
  final bool selected;

  /// 行首预览（封面缩略图等），代替 [icon]。
  final Widget? thumbnail;

  /// 已选时尾部「清除」钮的回调；null = 不给清除钮。
  final VoidCallback? onClear;

  /// 清除钮的 tooltip；null = 通用「清除」。
  final String? clearTooltip;
  final FushiFocusId? focusId;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiMotionScheme motion = context.fushiMotion;
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool glass = isGlassDesign(context);
    final bool eink = isEinkTheme(context);
    final String? sub = subtitle;
    final Widget? thumb = thumbnail;
    final Widget leading =
        thumb ??
        AnimatedSwitcher(
          duration: motion.spatialDefault.duration,
          switchInCurve: motion.spatialDefault.curve,
          switchOutCurve: motion.effectsFast.curve,
          transitionBuilder: (Widget child, Animation<double> animation) =>
              ScaleTransition(
                scale: animation,
                child: FadeTransition(
                  opacity: fushiUnitClamped(animation),
                  child: child,
                ),
              ),
          child: FushiListLeadingIcon(
            selected ? FushiIcons.success : icon,
            key: ValueKey<bool>(selected),
            shape: selected
                ? FushiLeadingShape.cookie
                : FushiLeadingShape.circle,
            tone: selected ? FushiCardTone.primary : FushiCardTone.secondary,
          ),
        );
    final VoidCallback? clear = onClear;
    final List<Widget> trailing = <Widget>[
      ...actions,
      if (selected && clear != null)
        FushiIconButton(
          icon: FushiIcons.close,
          tooltip: clearTooltip ?? t.clear,
          isWideTapArea: true,
          enabled: enabled,
          onTap: clear,
        ),
    ];
    final Widget? below = this.below;
    final Widget? subtitleWidget = below == null
        ? (sub == null || sub.isEmpty
              ? null
              : Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis))
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (sub != null && sub.isNotEmpty) Text(sub),
              SizedBox(height: tokens.spacing.gap),
              below,
            ],
          );
    final Widget item = AnimatedOpacity(
      opacity: enabled ? 1 : 0.38,
      duration: motion.effectsFast.duration,
      curve: motion.effectsFast.curve,
      child: FushiListItem(
        minHeight: 64,
        leading: leading,
        title: Text(title),
        subtitle: subtitleWidget,
        trailing: trailing.isEmpty
            ? null
            : Row(mainAxisSize: MainAxisSize.min, children: trailing),
      ),
    );
    // tonal 底：MD3 比所在表面高一级（对话框面板上 = surfaceContainerHighest，
    // 与填充式输入框同色）；已选交给 FushiCard 的选中色（secondaryContainer）；
    // Apple / 墨水屏走 FushiCard 自己的分组行外观。
    final Color? tonal = glass || eink || selected
        ? null
        : (FushiDialogScope.of(context)
              ? cs.surfaceContainerHighest
              : cs.surfaceContainerHigh);
    return Semantics(
      selected: selected,
      child: FushiGroupedListItem(
        index: 0,
        count: 1,
        color: tonal,
        selected: selected,
        focusId: focusId,
        onTap: enabled ? onTap : null,
        child: item,
      ),
    );
  }
}

/// 表单 / 导入对话框里分组的小标题（M3E 列表小标题：primary 色、与行文字齐；
/// Apple 组头次要文字色）。
class FushiFormSectionLabel extends StatelessWidget {
  const FushiFormSectionLabel({required this.text, super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color color = isGlassDesign(context)
        ? tokens.surfaces.onVariant
        : tokens.surfaces.primary;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.spacing.gap),
      child: Semantics(
        header: true,
        child: Text(
          text,
          style: tokens.type.sectionLabel.copyWith(color: color),
        ),
      ),
    );
  }
}

/// 表单分组：可选小标题 + 一列字段，字段间距统一 gap × 1.5（12）；组与组之间
/// 由调用方给 `tokens.spacing.card`（20）。导入对话框的文本字段一律经它排，
/// 节奏一致。
class FushiFormSection extends StatelessWidget {
  const FushiFormSection({required this.children, super.key, this.label});

  final String? label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String? head = label;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (head != null) ...<Widget>[
          FushiFormSectionLabel(text: head),
          SizedBox(height: tokens.spacing.gap),
        ],
        for (int i = 0; i < children.length; i++) ...<Widget>[
          if (i > 0) SizedBox(height: tokens.spacing.gap * 1.5),
          children[i],
        ],
      ],
    );
  }
}

class FushiOverflowMenu<T> extends StatefulWidget {
  const FushiOverflowMenu({
    required this.items,
    required this.onSelected,
    super.key,
    this.icon = FushiIcons.more,
    this.iconWidget,
    this.child,
    this.tooltip,
    this.iconSize,
    this.padding = const EdgeInsets.all(8),
    this.splashRadius,
  });

  final List<PopupMenuEntry<T>> items;
  final ValueChanged<T> onSelected;
  final IconData icon;
  final Widget? iconWidget;
  final Widget? child;
  final String? tooltip;
  final double? iconSize;
  final EdgeInsetsGeometry padding;
  final double? splashRadius;

  @override
  State<FushiOverflowMenu<T>> createState() => _FushiOverflowMenuState<T>();
}

class _FushiOverflowMenuState<T> extends State<FushiOverflowMenu<T>> {
  final GlobalKey<PopupMenuButtonState<T>> _menuKey =
      GlobalKey<PopupMenuButtonState<T>>();
  late final FushiFocusId _fallbackFocusId = FushiFocusId(
    'fushi-overflow-menu-${identityHashCode(this)}',
  );

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme cs = Theme.of(context).colorScheme;
    // 两套设计系统同一个弹出菜单组件：[FushiPopupMenuButton] 在 MD3 下就是
    // PopupMenuButton，Apple 下走 showFushiMenu 的 macOS / iOS 菜单路由（与
    // 全 app 其它弹出菜单同一套行、同一块面板）。MD3 面板：surfaceContainer、
    // 圆角 12、轻阴影、无 tint，宽 200–320。
    final PopupMenuButton<T> menu = FushiPopupMenuButton<T>(
      key: _menuKey,
      tooltip: widget.tooltip,
      icon: widget.child == null
          ? widget.iconWidget ?? FushiIcon(widget.icon, size: widget.iconSize)
          : null,
      shape: RoundedRectangleBorder(
        borderRadius: tokens.radii.menuRadius,
        side: isEinkTheme(context)
            ? BorderSide(color: cs.outline)
            : BorderSide.none,
      ),
      color: Theme.of(context).popupMenuTheme.color ?? cs.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      elevation: 3,
      menuPadding: const EdgeInsets.symmetric(vertical: 6),
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 320),
      padding: widget.padding,
      splashRadius: widget.splashRadius,
      position: PopupMenuPosition.under,
      popUpAnimationStyle: fushiM3eMenuAnimationStyle,
      onSelected: widget.onSelected,
      itemBuilder: (BuildContext context) => widget.items,
      child: widget.child,
    );
    if (FushiFocusRoot.maybeControllerOf(context) == null) return menu;
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _menuKey.currentState?.showButtonMenu();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(id: _fallbackFocusId, child: menu),
    );
  }
}

/// 带结构化文案的菜单项。MD3 下行是圆角内缩高亮（左右各内缩 6、圆角 8，
/// 悬停 / 焦点 secondaryContainer），行高 44、14 号 onSurface 文字、20 号
/// onSurfaceVariant 图标、选中行尾对勾；Apple 下 showFushiMenu 按
/// [FushiMenuItemData] 的字段直接画 macOS / iOS 菜单行，不用 child。
class FushiPopupMenuItem<T> extends PopupMenuItem<T>
    implements FushiMenuItemData {
  FushiPopupMenuItem({
    required this.label,
    required T value,
    super.key,
    this.icon,
    this.color,
    this.selected = false,
    bool enabled = true,
  }) : super(
         value: value,
         enabled: enabled,
         height: 44,
         padding: EdgeInsets.zero,
         child: _FushiPopupMenuItemContent(
           label: label,
           icon: icon,
           color: color,
           selected: selected,
         ),
       );

  @override
  final String label;
  @override
  final IconData? icon;
  @override
  final Color? color;
  @override
  final bool selected;

  @override
  PopupMenuItemState<T, FushiPopupMenuItem<T>> createState() =>
      _FushiPopupMenuItemState<T>();
}

class _FushiPopupMenuItemState<T>
    extends PopupMenuItemState<T, FushiPopupMenuItem<T>> {
  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    const BorderRadius radius = BorderRadius.all(Radius.circular(12));
    // M3E 菜单（2026-10-05 浮层统一）：选中项常驻 secondaryContainer 圆角块
    // （内缩、不横贯容器），其上的悬停 / 焦点 / 按下叠 onSurface 状态层。
    final bool selected = widget.selected && !isEinkTheme(context);
    final Color hover = selected
        ? cs.onSecondaryContainer.withValues(alpha: 0.08)
        : cs.secondaryContainer;
    // 与 PopupMenuItemState.build 同一套语义 / 焦点 / 点击（handleTap：先
    // onTap 再带值关菜单），只把整行高亮换成内缩的圆角块。
    return MergeSemantics(
      child: Semantics(
        enabled: widget.enabled,
        selected: widget.selected,
        button: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.enabled ? handleTap : null,
              canRequestFocus: widget.enabled,
              mouseCursor: widget.mouseCursor,
              borderRadius: radius,
              hoverColor: hover,
              focusColor: selected
                  ? cs.onSecondaryContainer.withValues(alpha: 0.12)
                  : cs.secondaryContainer,
              highlightColor: hover,
              child: Ink(
                decoration: BoxDecoration(
                  color: selected ? cs.secondaryContainer : null,
                  borderRadius: radius,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Opacity(
                    opacity: widget.enabled ? 1 : 0.38,
                    child: buildChild(),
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

class _FushiPopupMenuItemContent extends StatelessWidget {
  const _FushiPopupMenuItemContent({
    required this.label,
    this.icon,
    this.color,
    this.selected = false,
  });

  final String label;
  final IconData? icon;
  final Color? color;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextTheme tt = Theme.of(context).textTheme;
    // 选中项底是 secondaryContainer（墨水屏不铺底），前景必须用配对的
    // onSecondaryContainer：onSurface 在白 surface 深色自定义主题下与该底只有
    // 约 2.1:1（HBK-AUDIT-041）。调用方显式给的 color（如 destructive）优先。
    final bool onContainer = selected && !isEinkTheme(context);
    final Color foreground =
        color ?? (onContainer ? cs.onSecondaryContainer : cs.onSurface);
    final TextStyle textStyle = (tt.bodyMedium ?? const TextStyle()).copyWith(
      fontSize: 14,
      color: foreground,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
    );

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Row(
        children: <Widget>[
          if (icon != null) ...<Widget>[
            FushiIcon(
              icon,
              size: 20,
              color:
                  color ??
                  (onContainer ? cs.onSecondaryContainer : cs.onSurfaceVariant),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textStyle,
            ),
          ),
          if (selected) ...<Widget>[
            const SizedBox(width: 12),
            FushiIcon(
              FushiIcons.check,
              size: 20,
              color:
                  color ?? (onContainer ? cs.onSecondaryContainer : cs.primary),
            ),
          ],
        ],
      ),
    );
  }
}

class FushiLogPanel extends StatefulWidget {
  const FushiLogPanel({
    required this.log,
    required this.shareAction,
    super.key,
  });

  final String log;
  final ValueChanged<String> shareAction;

  @override
  State<FushiLogPanel> createState() => _FushiLogPanelState();
}

class _FushiLogPanelState extends State<FushiLogPanel> {
  // TODO-762：日志正文从「单个 `TextField`（maxLines:null, expands:true）全量渲染」
  // 改为按行 `ListView.builder` 懒加载。错误/调试日志最大 ~512KB、数万行
  // monospace，旧实现把整段一次性在 UI 线程做 `TextPainter.layout`（无行虚拟化），
  // 首帧 layout 几百 ms~数秒 → 打开「错误日志」卡顿。改为 ListView.builder 后只对
  // 视口内行做 layout，首帧恒定。选区/复制改由 `SelectionArea` 跨行提供。
  //
  // BUG-119 不回归（最高风险点）：旧实现之所以用 TextField，是为了让 EditableText
  // 当唯一滚动器，避免拖拽选区时被祖先 Scrollable 的 bringIntoView「拽回」。这里
  // 保留同一道防线——把 [_LogSelectionScrollController] 接到 ListView 的 controller：
  // 拖拽选区期间，除「指针贴边 + 朝外侧」的合法边缘自动滚动外，一律拦掉程序化
  // `jumpTo`/`animateTo`（选区把视口往光标/extent 拽回的来源），手动滚动不受影响。
  // SelectionArea 套纯 Text（无 EditableText caret）本就没有旧的 caret bringIntoView
  // 来源，此 gate 作为纵深防御守住不变式。守卫 `log_panel_scroll_select_guard_test`。
  late final _LogSelectionScrollController _scrollController =
      _LogSelectionScrollController();

  // BUG-1582 / flutter#119355：拿到 SelectionArea 的 state 以便主动清选区。
  // `SelectionAreaState.selectableRegion` 是公开 getter，不必把 SelectionArea
  // 换成裸 SelectableRegion（那会连带重写 selectionControls / magnifier 的平台
  // 分流，风险远大于收益）。
  final GlobalKey<SelectionAreaState> _selectionAreaKey =
      GlobalKey<SelectionAreaState>();

  // 当前是否真的有选区。只作清理前的短路判据，不参与渲染，故不进 setState。
  bool _hasSelection = false;

  /// BUG-1582：用户主动滚动后丢弃选区。
  ///
  /// 根因在框架（flutter#119355）：`SelectionArea` 套 `Scrollable` 时，选区端点
  /// 所在的行被 `ListView.builder` 回收/detach 后，`_ScrollableSelectionContainerDelegate`
  /// 仍持有指向它的 `currentSelectionEndIndex`；下一次长按走
  /// `handleSelectWord` → `_updateDragLocationsFromGeometries()`（该方法**无条件**
  /// 执行，同文件 `handleSelectAll` 却有 `currentSelectionStartIndex != -1` 守卫）
  /// → 读到 `SelectionGeometry.endSelectionPoint == null` → `!` 抛空断言。
  /// release 下 `assert(geometry.hasSelection)` 不执行，所以只在真机上炸。
  ///
  /// 为什么「清掉」是正解而不是掩盖：本面板的选区**本就是视口内有界的**——
  /// `ListView.builder` 不构造视口外行，`SelectionArea` 拿不到它们的 Selectable，
  /// 这正是「复制全部」存在的理由（见下方 `Positioned` 注释）。用户滚走之后那份
  /// 选区已经不可用，框架只是崩溃而非优雅降级。把它清掉让模型诚实：选区活在
  /// 你划它的那一屏里。
  ///
  /// 边缘自动滚动（拖拽选区拖到视口边缘）必须放行，否则一拖就自毁选区。
  ///
  /// 判据不能只看「指针是否按下」——本面板对**任何主键按下**都置
  /// [_LogSelectionScrollController.pointerSelectionActive]（它服务的是
  /// `logSelectionScrollDecision` 的拽回拦截，故意粗），拖列表滚动同样会置位。
  /// 真正能分开两者的是 [ScrollUpdateNotification.dragDetails]：
  ///
  /// | 场景 | dragDetails | 指针按下 | 处置 |
  /// |---|---|---|---|
  /// | 滚轮 / 键盘滚动 | null | 否 | 清 |
  /// | 用户拖列表滚动 | 非 null | 是 | 清 |
  /// | 拖后惯性滑动 | null | 否 | 清 |
  /// | **拖选区时的边缘自动滚动** | null（animateTo 驱动） | **是** | **放行** |
  ///
  /// 即只有「非拖拽产生的滚动 + 指针仍按着」这一格才是边缘自动滚动。
  void _dropStaleSelectionOnUserScroll(ScrollUpdateNotification notification) {
    if (!_hasSelection) return;
    final bool edgeAutoScrollDuringDragSelect =
        notification.dragDetails == null &&
        _scrollController.pointerSelectionActive;
    if (edgeAutoScrollDuringDragSelect) return;
    _hasSelection = false;
    _selectionAreaKey.currentState?.selectableRegion.clearSelection();
  }

  /// BUG-2715：行集合被**非滚动**原因换掉时丢弃选区（BUG-1582 的补全）。
  ///
  /// 与 BUG-1582 同一个框架不变式（`scrollable.dart` `_updateDragLocationsFromGeometries`
  /// 假定 `currentSelectionStart/EndIndex` 指向的 Selectable 仍持有选区），但 BUG-1582
  /// 只收口了「用户滚动回收端点行」这一个来源。选区端点行离开 `selectables` 的
  /// 来源其实有三个，另两个与滚动无关：
  ///
  /// 1. **日志内容变化**：错误/调试日志页监听日志服务，新条目一来就整段重拼
  ///    （新条目在最前，所有行下移）→ 行 Text 内容变化 → `RenderParagraph.text`
  ///    走 layout 分支，把旧 `_SelectableFragment` 从 registrar `remove()` 掉再注册新的。
  ///    `_removeSelectable` 只把下标减一，选区端点于是指向一个**没有选区**的片段。
  /// 2. **视口变高度**（转屏 / 分屏 / 键盘）：视口变矮后端点行落出 cacheExtent 被回收，
  ///    同样只做下标减一；外层 `StaticSelectionContainerDelegate` 也会因此读到空端点。
  ///
  /// 之后再长按到**命不中任何 Selectable 的位置**（每条错误日志都有的空行——空文本
  /// 的 `RenderParagraph` 不注册片段；行尾空白；列表内边距），
  /// `_handleSelectBoundary` 不改下标就返回，`handleSelectWord` 随即无条件读陈旧下标
  /// → `startSelectionPoint!` / `endSelectionPoint!` 空断言（release 下 assert 不执行，
  /// 直接 Null check operator）。
  ///
  /// 选区只对「划它时屏幕上那批行」有意义：行被换掉，旧选区指的已经不是同一段
  /// 文字；所以在行集合被换掉时清掉选区，让选区状态与渲染快照同步。纯尾部追加
  /// 不换掉任何既有行（见 [logUpdateReplacesRows]），选区与菜单照常保留
  /// （TODO-1380「日志流追加期间菜单保持打开」）。无条件清（不看 [_hasSelection]）：
  /// 桌面单击留下的折叠选区 plainText 为空，同样持有下标。
  void _dropSelectionForReplacedRows() {
    _hasSelection = false;
    _selectionAreaKey.currentState?.selectableRegion.clearSelection();
  }

  // BUG-2715：上一次看到的视口主轴尺寸，用来从 ScrollMetricsNotification 里
  // 只挑出「视口本身变了」这一种（懒加载列表滚动时 maxScrollExtent 估值也会变，
  // 那由 [_dropStaleSelectionOnUserScroll] 管）。
  double? _lastViewportDimension;

  void _dropSelectionOnViewportResize(ScrollMetricsNotification notification) {
    final double viewport = notification.metrics.viewportDimension;
    final double? previous = _lastViewportDimension;
    _lastViewportDimension = viewport;
    if (previous == null || (previous - viewport).abs() < 0.5) return;
    _dropSelectionForReplacedRows();
  }

  // 整段 log 按行预切一次（不在 build 里反复 split），仅 widget.log 变化时重切。
  // ListView.builder 按 [_lines] 索引懒构造每行，只渲染视口内行。
  late List<String> _lines = _splitLines(widget.log);

  static List<String> _splitLines(String log) => log.split('\n');

  // TODO-1380/BUG-694：右键/长按菜单的自持锚点——面板内最近一次 pointer down 的
  // 全局坐标。框架的 SelectableRegionState.contextMenuAnchors 只在首帧用「右键
  // 位置」当锚点（用一次即清空），之后每次 toolbar 重建（选区几何变化 →
  // SelectionOverlay.markNeedsBuild → overlay entry 重建）都退回 glyph 路径，对
  // startSelectionPoint/endSelectionPoint 做空断言；而本面板是懒加载 ListView +
  // 持续追加的日志流，端点所在行可被滚动回收 / 内容更新 detach（框架
  // getSelectionGeometry 明说 detached/off-screen 时端点可为 null）→ 菜单重建
  // 即崩（Null check operator，崩溃栈见 docs/bugs/BUG-694）。菜单只能由面板内
  // 的一次 pointer down（右键 / 长按）召出，外层 Listener 先于 SelectionArea
  // 看到它；自持该坐标让每次重建都锚在召出位置，幂等且完全不依赖选区几何。
  Offset? _lastPointerDownGlobalPosition;

  @override
  void didUpdateWidget(covariant FushiLogPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.log != widget.log) {
      final List<String> newLines = _splitLines(widget.log);
      // BUG-2715：既有行被换掉时先清选区再换行——此刻旧片段还在 registrar 里，
      // 清得干净。纯尾部追加不动既有行，保留选区。
      if (logUpdateReplacesRows(_lines, newLines)) {
        _dropSelectionForReplacedRows();
      }
      _lines = newLines;
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  // 「复制全部」不走 SelectionArea：ListView.builder 不构造视口外行，
  // SelectionArea 拿不到视口外行的 Selectable，「全选→复制」只能拿到当前
  // 视口内的几十行（TODO-762 回归，复核 af417805 实测 5000 行只复制到 38 行）。
  // 错误/调试日志页「复制整段去排障」是核心用途，所以「复制全部」直走
  // [widget.log] 全量、绕开 SelectionArea 的视口限制，保证一定拿到整段日志。
  Future<void> _copyAllToClipboard() async {
    // BUG-925：Windows 平台通道偶发把剪贴板 setData 抛成 PlatformException（剪贴板被
    // 其它进程独占 / 通道竞态）。这是「复制全部」的兜底入口，绝不能让一次复制失败把
    // 异常逃逸到 framework 顶层（与崩溃签名混淆）。失败时降级 debugPrint，不打断 UI。
    try {
      await Clipboard.setData(ClipboardData(text: widget.log));
    } catch (e) {
      debugPrint('[FushiLogPanel] copy-all to clipboard failed: $e');
    }
  }

  // 上下文菜单：覆盖框架默认的「复制」（只拿视口选区）语义。保留默认
  // 项里「全选」之外的那些行为不变，但额外提供两个走全量 [widget.log] 的入口：
  // 「复制全部」（复制整段日志）与「分享」（分享整段日志）。拖拽部分视口
  // 选区的默认「复制」仍可用（对可见内容有效）；但「全选语义」必须给全量。
  Widget _buildContextMenu(
    BuildContext context,
    SelectableRegionState selectableRegionState,
  ) {
    final List<ContextMenuButtonItem> items = <ContextMenuButtonItem>[
      // 增加「复制全部」入口：复制 widget.log 全量，不受视口限制。
      ContextMenuButtonItem(
        label: t.log_copy_all,
        onPressed: () {
          selectableRegionState.hideToolbar();
          _copyAllToClipboard();
        },
      ),
      ...selectableRegionState.contextMenuButtonItems,
      // 分享也用全量（错误/调试日志「分享整段去排障」是核心用途）。
      ContextMenuButtonItem(
        label: t.share,
        onPressed: () {
          selectableRegionState.hideToolbar();
          if (widget.log.isNotEmpty) widget.shareAction(widget.log);
        },
      ),
    ];
    // BUG-1438（与 BUG-129/261/381/781 同族）：[_lastPointerDownGlobalPosition] 是
    // 窗口坐标；换算到菜单所在 Overlay 的本地坐标由 [FushiTextContextMenu] 统一做
    // （`textContextMenuAnchorsInOverlay`），这里只给窗口坐标，不再自己换算一遍。
    final Offset anchor = _lastPointerDownGlobalPosition ?? Offset.zero;
    return FushiTextContextMenu(
      // TODO-1380/BUG-694：锚点自持（[_lastPointerDownGlobalPosition]），不读
      // selectableRegionState.contextMenuAnchors——其 glyph 回退路径对选区端点
      // 空断言，toolbar 重建即崩。null 分支不可达（菜单必由面板内 pointer down
      // 召出），仅作类型收口。
      anchors: TextSelectionToolbarAnchors(primaryAnchor: anchor),
      buttonItems: items,
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final TextStyle lineStyle = tokens.type.metadata.copyWith(
      color: tokens.surfaces.onSurface,
      fontFamily: 'monospace',
    );
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacing.page),
        child: FushiCard(
          padding: EdgeInsets.zero,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              return Stack(
                children: <Widget>[
                  Listener(
                    onPointerDown: (PointerDownEvent event) {
                      // TODO-1380：先记全局坐标当菜单锚点（右键/长按也走这里，
                      // 见 [_lastPointerDownGlobalPosition]），再做主键判定。
                      _lastPointerDownGlobalPosition = event.position;
                      if (event.buttons & kPrimaryButton == 0) return;
                      _scrollController.beginPointerSelection();
                    },
                    onPointerMove: (PointerMoveEvent event) {
                      // 主键松开（拖拽选区结束）→ 解除拦截，恢复程序化滚动。
                      // TODO-822 后拖拽期间不再追踪指针几何，move 只需观测主键状态。
                      if (event.buttons & kPrimaryButton == 0) {
                        _scrollController.endPointerSelection();
                      }
                    },
                    onPointerUp: (_) => _scrollController.endPointerSelection(),
                    onPointerCancel: (_) =>
                        _scrollController.endPointerSelection(),
                    child: FushiSelectionArea(
                      selectionAreaKey: _selectionAreaKey,
                      contextMenuBuilder: _buildContextMenu,
                      // BUG-1582：记住「当前有没有选区」，供
                      // [_dropStaleSelectionOnUserScroll] 短路。不进 setState——
                      // 它不参与渲染，且选区变化本就每帧可发生。
                      onSelectionChanged: (SelectedContent? content) {
                        _hasSelection =
                            content != null && content.plainText.isNotEmpty;
                      },
                      child: NotificationListener<ScrollMetricsNotification>(
                        // BUG-2715：视口变高度（转屏 / 分屏）回收端点行。
                        onNotification:
                            (ScrollMetricsNotification notification) {
                              _dropSelectionOnViewportResize(notification);
                              return false;
                            },
                        child: NotificationListener<ScrollUpdateNotification>(
                          // BUG-1582：挂在 SelectionArea 与 ListView 之间——滚动
                          // 通知自下而上冒泡，这里既拿得到，又不会拦住外层。
                          onNotification:
                              (ScrollUpdateNotification notification) {
                                _dropStaleSelectionOnUserScroll(notification);
                                return false;
                              },
                          child: ListView.builder(
                            controller: _scrollController,
                            padding: EdgeInsets.all(tokens.spacing.card),
                            itemCount: _lines.length,
                            itemBuilder: (BuildContext context, int index) {
                              // TODO-806/TODO-822：单行不换行（softWrap:false）。
                              // 换行会把一行日志拆成多视觉行 → SelectionArea 的单行
                              // 选区命中要对每段 wrap 后的子矩形逐一求交，命中成本随
                              // 行长放大（TODO-806 框选坐标错位、TODO-822 拖拽卡顿的
                              // 放大器）。日志是 monospace，超视口宽的长行在屏幕右侧
                              // 裁切（本列表只纵向滚动、无横向滚动层），看全整段走
                              // 下方常驻「复制全部」（拿 widget.log 未裁剪全量）。
                              //
                              // BUG-925：仅 softWrap:false 时，行 Text 的布局宽度 =
                              // 整行无界单行宽（ListView 只纵向滚动，水平方向没有约束
                              // 收口它）。SelectionArea 对这种无界宽度的 Selectable 做
                              // 命中测试 / getBoxesForSelection 时（单击 / 框选触发），
                              // 会对超出视口的极端横坐标求交，触发越界（与 BUG-413/423
                              // 同族坐标错位）→ 点一下调试日志文字就崩。把每行 Text 的
                              // 布局宽度钉死在视口可用宽度内（ConstrainedBox + ClipRect），
                              // Selectable 的矩形不再越界，同时保留逐行选择能力——超视口
                              // 的长行仍按原设计在右侧裁切（看全整段走「复制全部」）。
                              return ClipRect(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: constraints.maxWidth,
                                  ),
                                  child: Text(
                                    _lines[index],
                                    style: lineStyle,
                                    softWrap: false,
                                    overflow: TextOverflow.clip,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                  // 始终可见的「复制全部」入口：复制 widget.log 全量、绕开
                  // SelectionArea 的视口限制，保证用户一定能拿到整段日志（不会
                  // 退化成只复制视口内的几十行）。
                  Positioned(
                    top: tokens.spacing.card,
                    right: tokens.spacing.card,
                    child: Tooltip(
                      message: t.log_copy_all,
                      // 设计系统分派：MD3 tonal 按压变形；Apple 浮在日志上的玻璃胶囊。
                      child: FushiFilledButton.tonalIcon(
                        onPressed: _copyAllToClipboard,
                        icon: const FushiIcon(FushiIcons.copyAll, size: 18),
                        label: Text(t.log_copy_all),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// BUG-2715：一次日志更新是否会换掉某个**已有文字**的行（`_lines[i]` 非空且
/// 更新后该下标的文字不同或不复存在）。
///
/// 行 i 的 Text 内容一变，`RenderParagraph` 就把旧的选区片段从 registrar 移除，
/// 选区端点可能随之陈旧（见 [_FushiLogPanelState._dropSelectionForReplacedRows]）。
/// 空行不注册片段、新增行只是 add，都不会让端点陈旧——所以纯尾部追加（含「末尾
/// 空行被填上文字」）返回 false；新条目插在最前（错误 / 调试日志页的真实顺序）、
/// 截断、清空都返回 true。
bool logUpdateReplacesRows(List<String> oldLines, List<String> newLines) {
  for (int i = 0; i < oldLines.length; i++) {
    if (oldLines[i].isEmpty) continue;
    if (i >= newLines.length || newLines[i] != oldLines[i]) return true;
  }
  return false;
}

/// BUG-119 拽回判据的纯函数核心：在拖拽选区期间，决定是否放行一次程序化滚动
/// （`jumpTo` / `animateTo`）。从 [_LogSelectionScrollController._allowProgrammaticScroll]
/// 抽出，便于在 widget 渲染之外单测——把不变式钉死，防止有人把拦截逻辑掏空后
/// 结构守卫仍全绿（复核 ③ 指出旧守卫名存实亡）。
///
/// 规则（TODO-934——按滚动 API 区分边缘自动滚动 vs 键盘拽回）：
/// * 选区拖拽未激活 → 一律放行（非选区期的滚动不受影响）。
/// * 位移可忽略（<=0.5px）→ 放行（无实质滚动）。
/// * 选区拖拽激活 + 有实质位移 + 动画滚动（`animateTo`，[animated]=true）→ 放行：
///   这是 `EdgeDraggingAutoScroller` 的边缘自动滚动（拖到边区继续滚动延伸选区），
///   每帧步长被 SDK 钳在 ≤20px，不是一次跳到底。
/// * 选区拖拽激活 + 有实质位移 + 瞬跳滚动（`jumpTo`，[animated]=false）→ 拦截：
///   纯 SelectionArea + Text 结构下，拖拽框选期间唯一会瞬跳的程序化滚动是
///   `_ScrollableSelectionContainerDelegate._jumpToEdge`（键盘 granular/directional
///   扩展选区把视口往 extent 拽回，BUG-119 同源），拖拽期间一律拦掉。
///
/// TODO-934（调试日志框选拖到边区不响应）的根因修复：
/// BUG-423 当时一刀切「拖拽期一律拦掉程序化滚动」止住了卡死，代价是边缘自动滚动
/// 也被拦——拖到边区不再滚动延伸选区。但 BUG-423 把「Selectable 集合单调膨胀」当
/// 根因其实不准确：`ListView.builder` 离屏行会被回收（其 `Selectable` 从
/// `SelectionContainer` `remove()` 掉），`selectables` 大小被钉在「视口 + cacheExtent」
/// 内有界，不随滚动距离膨胀。真正的卡死放大器是 `softWrap:true` 长行——其
/// `RenderParagraph.getBoxesForSelection` 成本随该行换行成的视觉行数 O(N) 放大，
/// 而边缘自动滚动每帧持续重算选区几何。BUG-423 的 `softWrap:false` + BUG-448 的
/// `ConstrainedBox`+`ClipRect`（把每行布局宽度钉死在视口内）已经把每帧几何成本压成
/// O(视口可见内容)、与滚动距离无关——卡死链路已从根上断掉。因此可以安全恢复边缘
/// 自动滚动：放行 `animateTo`（有界一小步），仅保留拦掉 `jumpTo`（键盘拽回，纵深防御）。
///
/// 手动滚动（applyUserOffset / pointerScroll）不经本判据，不受影响。
bool logSelectionScrollDecision({
  required bool pointerSelectionActive,
  required double delta,
  required bool animated,
}) {
  if (!pointerSelectionActive) return true;
  if (delta.abs() <= 0.5) return true;
  // 动画滚动 = 边缘自动滚动（有界一小步），放行以延伸选区；
  // 瞬跳滚动 = 键盘拽回（_jumpToEdge），拖拽期一律拦。
  return animated;
}

class _LogSelectionScrollController extends ScrollController {
  _LogSelectionScrollController()
    : super(debugLabel: 'fushi-log-selection-scroll');

  // 拖拽选区是否激活。这是 [logSelectionScrollDecision] 唯一需要的状态——
  // TODO-822 简化判据后不再追踪指针几何 / 手动滚动标志（边缘自动滚动整条拿掉，
  // 不存在按指针位置/方向区分的特殊情况）。
  bool _pointerSelectionActive = false;

  void beginPointerSelection() {
    _pointerSelectionActive = true;
  }

  void endPointerSelection() {
    _pointerSelectionActive = false;
  }

  /// 拖拽选区是否正在进行。面板据此区分「用户主动滚动」与「拖拽选区期间的边缘
  /// 自动滚动」——只有前者才丢弃失效选区（BUG-1582）。
  bool get pointerSelectionActive => _pointerSelectionActive;

  // [animated]=true 表示来自 animateTo（边缘自动滚动），false 表示来自 jumpTo
  // （键盘拽回）。判据据此放行边缘自动滚动、仅拦掉拽回（TODO-934）。
  bool _allowProgrammaticScroll(double targetOffset, {required bool animated}) {
    // 仅当当前确实附着了唯一 ScrollPosition 时才有「当前像素」可比对；否则
    // 无可拦截的拽回，直接放行（纯判据下沉到 [logSelectionScrollDecision]）。
    if (!hasClients || positions.length != 1) return true;
    return logSelectionScrollDecision(
      pointerSelectionActive: _pointerSelectionActive,
      delta: targetOffset - position.pixels,
      animated: animated,
    );
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _LogSelectionScrollPosition(
      physics: physics,
      context: context,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
      controller: this,
    );
  }

  @override
  Future<void> animateTo(
    double offset, {
    required Duration duration,
    required Curve curve,
  }) {
    if (!_allowProgrammaticScroll(offset, animated: true)) {
      return Future<void>.value();
    }
    return super.animateTo(offset, duration: duration, curve: curve);
  }

  @override
  void jumpTo(double value) {
    if (!_allowProgrammaticScroll(value, animated: false)) return;
    super.jumpTo(value);
  }
}

class _LogSelectionScrollPosition extends ScrollPositionWithSingleContext {
  _LogSelectionScrollPosition({
    required super.physics,
    required super.context,
    required super.oldPosition,
    required super.debugLabel,
    required this.controller,
  });

  final _LogSelectionScrollController controller;

  // 手动滚动（applyUserOffset / pointerScroll）不 override：它们是用户拖滚动条 /
  // 滚轮的入口，本就该照常生效，不经拦截判据。程序化滚动按 API 区分（TODO-934）：
  // animateTo = 边缘自动滚动（EdgeDraggingAutoScroller，放行以拖到边区延伸选区）、
  // jumpTo = 键盘 granular/directional 扩展的 _jumpToEdge 拽回（拖拽期拦掉）。
  @override
  Future<void> animateTo(
    double to, {
    required Duration duration,
    required Curve curve,
  }) {
    if (!controller._allowProgrammaticScroll(to, animated: true)) {
      return Future<void>.value();
    }
    return super.animateTo(to, duration: duration, curve: curve);
  }

  @override
  void jumpTo(double value) {
    if (!controller._allowProgrammaticScroll(value, animated: false)) return;
    super.jumpTo(value);
  }
}

class FushiEditorPanel extends StatelessWidget {
  const FushiEditorPanel({required this.controller, super.key, this.focusNode});

  final TextEditingController controller;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.all(tokens.spacing.page),
      child: FushiCard(
        padding: EdgeInsets.zero,
        child: Stack(
          children: <Widget>[
            TextField(
              controller: controller,
              focusNode: focusNode,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: tokens.type.listSubtitle.copyWith(
                color: tokens.surfaces.onSurface,
                fontFamily: 'monospace',
              ),
              decoration: InputDecoration(
                // 嵌在卡片里的无框输入：不吃全局输入框主题的填充底。
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.all(tokens.spacing.card),
              ),
              selectionControls: fushiTextSelectionHandleControls(context),
              contextMenuBuilder: fushiEditableTextContextMenuBuilder,
              magnifierConfiguration: fushiTextMagnifierConfiguration(context),
            ),
            Positioned(
              top: tokens.spacing.gap,
              right: tokens.spacing.gap,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const FushiHideKeyboardButton(),
                  ?_fushiTextFieldInputSuffix(
                    context: context,
                    controller: controller,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 浮层面板（[FushiPopupSurface]）实际呈现的底色：Apple 下面板是系统材质
/// （secondarySystemGroupedBackground 色系），M3E 下就是调用方给的 [material]。浮层
/// 里要与面板同色的不透明盖板、WebView 首帧底色取它，深色下才不会一块纯黑
/// （systemGroupedBackground）压在面板上闪一下。
Color fushiPopupPanelColor(BuildContext context, Color material) =>
    isGlassDesign(context)
    ? appleColorsOf(context).secondaryGroupedBackground
    : material;

class FushiPopupSurface extends StatelessWidget {
  const FushiPopupSurface({
    required this.child,
    super.key,
    this.color,
    this.padding = EdgeInsets.zero,
    this.elevation = 0,
    this.showBorder = true,
    this.clipBehavior = Clip.antiAlias,
    this.borderOnForeground = true,
    this.borderRadius,
    this.standaloneWindow = false,
  });

  final Widget child;

  /// 面板底色。传**全透明色**（alpha 0，如 `Colors.transparent`）表示「本层不画
  /// 面板，由外层已画好的卡面透出来」——app 外查词窗（popup_dictionary_page）的
  /// 基础层就是这样：整卡由外层 [standaloneWindow] surface 画，基础层 WebView 文档
  /// 也透明。此时背衬（玻璃 / 实底面板 / 原生材质）一律不画：不能把透明色当底色再
  /// 压成不透明——`Colors.transparent.withValues(alpha: 1)` 是**纯黑**（BUG-3225：
  /// Android app 外查词窗词条区整块黑底、浅色主题深色字看不见）。
  final Color? color;
  final EdgeInsetsGeometry padding;
  final double elevation;
  final bool showBorder;
  final Clip clipBehavior;

  /// [color] 显式要求「不画面板」（全透明），见 [color]。
  bool get _panelSuppressed => color != null && color!.a == 0;

  /// 这块 surface 是一扇**独立窗口**的整窗面板（悬浮词典、全局查词窗）。
  ///
  /// Apple 设计系统下玻璃只能折射本窗口里自己画的像素，采不到窗口背后其它
  /// app 的画面——独立窗口里的玻璃只会是一块发灰的半透明板。这里改画不透明
  /// 的系统材质面板（调用方底色压成不透明，默认深 #1C1C1E / 浅白），保留 Apple
  /// 圆角与 1px separator 描边。MD3 不受影响。
  final bool standaloneWindow;

  /// Apple 浮层面板的默认圆角（iOS 26 弹出面板 / macOS 26 popover 在 12–16）。
  static const double _appleRadius = 14;

  /// 圆角覆写。默认 null = 走设计令牌的卡片圆角（10）。
  ///
  /// 唯一的现实用途是**贴边的 surface**：查词弹窗的底部 dock 面板铺满屏幕最左到最右
  /// （BUG-2439），此时左右两侧的圆角弧会在屏幕边缘露出背景，看起来就是「没铺满」。
  /// 贴哪条边就把那两个角摊平，别整块改令牌——其余 surface 的圆角是全局一致的。
  final BorderRadius? borderRadius;

  /// BUG-1692：描边画在子节点**之前**还是**之后**。
  ///
  /// 默认 true（Flutter [Material] 的默认值）时，描边走 `CustomPaint.foregroundPainter`，
  /// 在子节点之后绘制，且其 paint bounds 是**整个 surface**。当 surface 里装的是原生
  /// 平台视图（查词浮层的 WebView）时这是致命的：macOS engine 会把「平台视图之上
  /// 的 Flutter 绘制区域」逐 rect 写进 `FlutterMutatorView` 的 `_hitTestIgnoreRegion`，
  /// 落在其中的点 `hitTest:` 直接 return nil，于是**整块 WebView 收不到任何鼠标事件**
  /// ——用户看到的就是「查词框点哪都没反应」。
  ///
  /// 装平台视图的 surface 传 false，把描边挪到子节点之前绘制即可解除。纯 Flutter
  /// 子树无须改动（描边盖在不透明子节点上才需要 foreground）。
  ///
  /// BUG-2166：改成「之前绘制」的代价是**不透明的子节点会把描边整条盖掉**。查词浮层
  /// 的 WebView 铺满顶栏以下的整块 surface 且文档背景不透明，于是四边描边只剩顶栏那
  /// 一小段、以及圆角弧被 [clipBehavior] 裁出 WebView 的那几段还看得见——用户看到的
  /// 就是「查词框没包边」。修法见 [_borderInsetChild]：为 false 时把子节点沿描边内缩
  /// 一圈并按内圈半径再裁一次，描边环永远落在子节点之外，两个 bug 同时成立。
  final bool borderOnForeground;

  /// [BorderSide] 的默认笔宽，也是 [borderOnForeground] 为 false 时子节点内缩的量。
  static const double _borderWidth = 1;

  /// BUG-2166：描边画在子节点之前（[borderOnForeground] = false）时，给子节点让出
  /// 描边所占的那一圈——沿四边内缩 [_borderWidth]，再按**内圈**半径
  /// （`cardRadius - _borderWidth`）裁一次。不这样做，铺满 surface 的不透明子节点
  /// （查词浮层的 WebView）会把描边直边段整条盖住，只在圆角处漏出几段弧。
  ///
  /// 描边走 [BorderSide.strokeAlignInside]（[RoundedRectangleBorder] 的默认），
  /// 占 shape 内侧 `[0, _borderWidth]`，因此内缩一个笔宽即可完全避让。
  ///
  /// 描边仍画在子节点**之前**，BUG-1692 的 macOS 命中测试修复不受影响。
  Widget _borderInsetChild(
    FushiDesignTokens tokens,
    Widget content, {
    BorderRadius? outerRadius,
  }) {
    if (!showBorder || borderOnForeground) return content;
    return Padding(
      padding: const EdgeInsets.all(_borderWidth),
      child: ClipRRect(
        borderRadius: _deflate(outerRadius ?? _outerRadius(tokens)),
        child: content,
      ),
    );
  }

  BorderRadius _outerRadius(FushiDesignTokens tokens) =>
      borderRadius ?? tokens.radii.cardRadius;

  BorderRadius get _appleOuterRadius =>
      borderRadius ?? const BorderRadius.all(Radius.circular(_appleRadius));

  /// 内圈半径 = 外圈逐角减一个笔宽（摊平的角保持摊平，不会被减成负数）。
  static BorderRadius _deflate(BorderRadius outer) {
    Radius shrink(Radius r) => Radius.elliptical(
      math.max(0, r.x - _borderWidth),
      math.max(0, r.y - _borderWidth),
    );
    return BorderRadius.only(
      topLeft: shrink(outer.topLeft),
      topRight: shrink(outer.topRight),
      bottomLeft: shrink(outer.bottomLeft),
      bottomRight: shrink(outer.bottomRight),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 玻璃设计系统：浮层面换成 [GlassContainer]。装平台视图（查词 WebView）的
    // surface（[borderOnForeground] = false，BUG-1692 / BUG-2166）维持原路径：
    // 着色器层压在平台视图上会重新引出 macOS 命中测试被吞的老问题。
    final bool apple = isGlassDesign(context);
    if (apple && standaloneWindow) {
      // 独立窗口（见 [standaloneWindow]）：不透明系统材质面板 + 1px separator。
      // 走与 MD3 相同的 Material + [_borderInsetChild] 骨架，装平台视图
      // （[borderOnForeground] = false）时 BUG-1692 / BUG-2166 的修法照样成立。
      final bool dark =
          Theme.of(context).colorScheme.brightness == Brightness.dark;
      final BorderRadius radius = _appleOuterRadius;
      return Material(
        color:
            (color ??
                    (dark ? const Color(0xFF1C1C1E) : const Color(0xFFFFFFFF)))
                .withValues(alpha: 1),
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: showBorder
              ? BorderSide(
                  color: appleColorsOf(context).separator,
                  width: _borderWidth,
                )
              : BorderSide.none,
        ),
        clipBehavior: clipBehavior,
        borderOnForeground: borderOnForeground,
        child: _borderInsetChild(
          tokens,
          Padding(padding: padding, child: child),
          outerRadius: radius,
        ),
      );
    }
    if (apple && borderOnForeground) {
      final BorderRadius radius = _appleOuterRadius;
      // Apple 浮层：圆角 14 的玻璃面板 + 1px separator 细描边（iOS 26 弹出
      // 面板 / macOS 26 popover 的发丝边，压在玻璃边缘高光上，浅色背景上也
      // 勾得出轮廓）。描边层恒在、[showBorder] 只换颜色。
      final Widget content = Padding(padding: padding, child: child);
      // 内部仍给一层透明 Material：浮层里常有依赖 Material 祖先的 MD3 子组件
      // （InkWell 等），去掉祖先会在它们身上抛断言。
      return DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: radius,
            side: BorderSide(
              color: showBorder
                  ? appleColorsOf(context).separator
                  : Colors.transparent,
              width: _borderWidth,
            ),
          ),
        ),
        child: GlassContainer(
          // premium 档必须自带 LiquidGlassLayer（BUG-2957）。
          useOwnLayer: true,
          shape: fushiGlassShapeOf(radius),
          quality: fushiGlassQuality(context, prominent: true),
          settings: color == null
              ? null
              : fushiGlassSettings(context, tint: color),
          clipBehavior: clipBehavior,
          child: Material(type: MaterialType.transparency, child: content),
        ),
      );
    }
    // MD3 浮层（2026-10-04）：surfaceContainer 面板 + 一层轻阴影（elevation 2，
    // 无 tint）把浮层从页面上托起来。描边刻意保留为柔和的 outlineVariant 细线：
    // 查词浮层常与页面同色（阅读器主题色灌进来），独立浮窗又直接压在桌面壁纸
    // 上——阴影在透明窗边缘被裁掉，边界只能靠这条线（BUG-2166「查词框没包边」、
    // BUG-818）。墨水屏不要阴影（灰阶抖动）。
    final bool eink = isEinkTheme(context);
    if (apple) {
      // Apple 查词浮层（装平台视图：查词 WebView，[borderOnForeground] = false）。
      // 液态玻璃画在 WebView **背后**（[_ApplePopupGlassBackdrop] 的背景槽），
      // WebView 文档在 Apple 设计系统下透明（popup.css `html.fushi-glass-host`），
      // 于是看到的就是玻璃 + 词条——与浏览器扩展页内弹窗同一观感。玻璃不能压在
      // WebView 之上（BUG-1692 macOS 命中测试被吞），所以描边也画在子节点之前、
      // 子节点内缩一圈（BUG-2166 同一修法）。
      final BorderRadius radius = _appleOuterRadius;
      return _ApplePopupGlassBackdrop(
        enabled: !_panelSuppressed,
        borderRadius: radius,
        panelColor: _applePanelColor(context),
        child: Material(
          color: Colors.transparent,
          elevation: 0,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: showBorder
                ? BorderSide(
                    color: appleColorsOf(context).separator,
                    width: _borderWidth,
                  )
                : BorderSide.none,
          ),
          clipBehavior: clipBehavior,
          borderOnForeground: borderOnForeground,
          child: _borderInsetChild(
            tokens,
            Padding(padding: padding, child: child),
            outerRadius: radius,
          ),
        ),
      );
    }
    // MD3 查词浮层（装平台视图、非独立窗）同样是玻璃材质，与浏览器扩展页内弹窗
    // 同一组参数（用户 2026-10-04：「查词框要和浏览器扩展一样有液态玻璃材质」，
    // 扩展在任何主题下都是玻璃）：面板色（主色 5% 淡染）亮 90% / 暗 88% + 20 模糊，
    // 画在 WebView 背后（[_ApplePopupGlassBackdrop] 背景槽），WebView 文档透明
    // （popup.css `html.fushi-glass-host`）。Material 改透明、去掉 elevation 投影
    // ——半透明面上的阴影会透出来把玻璃压脏——轮廓靠 outlineVariant 细线。
    // 墨水屏、独立窗（standaloneWindow：背后是别的 app，BUG-818 要求不透明）照旧实色。
    // 结构恒定：两种情况都挂在同一个 Stack 槽位里，切换时 WebView 不会被拆出重挂；
    // 纯 Flutter 浮层（foreground 描边）不受影响。
    final bool md3Glass = !borderOnForeground && !eink && !standaloneWindow;
    // iOS / macOS 墨水屏：实底同样不能由 Flutter `Material` 画——嵌套层的 Flutter
    // 底色紧跟在父层查词 WebView（圆角裁剪）之后绘制，压在正文上的部分整块透明
    // （反馈 hQpYQyWJNQ，见 [fushiNativePopupBackdropHostAvailable]）。改由背衬槽画
    // 原生实色面板（墨水屏下系统材质不可用，[_ApplePopupGlassBackdrop._buildGlass]
    // 自然落到 solidColor），颜色与墨水屏原卡面一致、不带主色淡染。
    final bool einkNativePanel =
        !borderOnForeground &&
        eink &&
        !standaloneWindow &&
        fushiGlassOverPlatformView(context) &&
        fushiNativePopupBackdropHostAvailable(Theme.of(context));
    final bool backdropPanel = md3Glass || einkNativePanel;
    final Widget md3 = Material(
      color: backdropPanel
          ? Colors.transparent
          : (color ?? tokens.surfaces.card),
      elevation: backdropPanel ? 0 : (eink || elevation > 0 ? elevation : 2),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: _outerRadius(tokens),
        side: showBorder
            ? BorderSide(color: tokens.surfaces.outline, width: _borderWidth)
            : BorderSide.none,
      ),
      clipBehavior: clipBehavior,
      borderOnForeground: borderOnForeground,
      child: _borderInsetChild(tokens, Padding(padding: padding, child: child)),
    );
    if (borderOnForeground) return md3;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return _ApplePopupGlassBackdrop(
      enabled: backdropPanel && !_panelSuppressed,
      md3: true,
      borderRadius: _outerRadius(tokens),
      panelColor: einkNativePanel
          ? (color ?? tokens.surfaces.card).withValues(alpha: 1)
          : Color.alphaBlend(
              scheme.primary.withValues(alpha: 0.05),
              (color ?? scheme.surfaceContainer).withValues(alpha: 1),
            ),
      child: md3,
    );
  }

  /// Apple 查词面板的材质底色：调用方传主题页面底（`colorScheme.surface` =
  /// systemGroupedBackground，深色是纯黑）或不传时，深色取浮层惯用的
  /// secondarySystemGroupedBackground（#1C1C1E，iOS 26 popover 的材质色），浅色取
  /// systemGroupedBackground（#F2F2F7）——词典卡是压在面板上的半透明白填充
  /// （popup.css `--fa-cell`，用户 2026-11-27「白卡也上材质」），面板若也是白，卡就
  /// 读不出来。用户手动指定的词典底色（overrideDictionaryColor）原样尊重。
  Color _applePanelColor(BuildContext context) {
    final Color? requested = color;
    if (requested == null ||
        requested == Theme.of(context).colorScheme.surface) {
      final FushiAppleColors apple = appleColorsOf(context);
      return Theme.of(context).colorScheme.brightness == Brightness.dark
          ? apple.secondaryGroupedBackground
          : apple.groupedBackground;
    }
    return requested;
  }
}

/// 所有查词浮层层（第一层 / 热槽与每一层嵌套）的 BackdropFilter 共用的背景快照
/// key。等价于在所有浮层的公共祖先挂一个 [BackdropGroup]，但浮层宿主有六处
/// （视频 / 网页视频 / 阅读器 / 查词页 / texthooker / 悬浮歌词），各自的 Stack 里
/// 浮层是 [Positioned] 直接子项，用一个全局 key 让它们无需改宿主结构就进同一组。
/// 只有 Impeller 认这个 key（同 key 的滤镜共用第一次读到的背景，子层模糊的是正文
/// 而不是下面那层查词卡）；Skia 后端忽略它。
final BackdropKey kFushiLookupPopupBackdropKey = BackdropKey();

/// Apple 查词浮层的玻璃背衬（[FushiPopupSurface] 装平台视图时用）。
///
/// 与 [FushiGlassBackdrop] 同一形态（Stack 兄弟层、passthrough、[enabled] 为
/// false 时背景槽是空盒），区别在材质参数：查词面板背后是正文（阅读器 /
/// 视频 / 漫画 / 上一层查词卡），要读得清词条，所以不用控件层那种几乎透明的
/// 薄玻璃，而是「面板底色 亮 90% / 暗 88% + 20 模糊」。
///
/// 逐平台（[fushiPopupBackdropSampleable]）：Windows / Linux 的 WebView 以纹理
/// 合成进 Flutter 场景，采得到背后的正文，是真玻璃；iOS / macOS 背后的正文是
/// 原生平台视图，Android 的阅读器 WebView 走 Hybrid Composition（真 Android
/// View，Flutter 画在它上面的层是独立 overlay surface），都采不到，半透明填充
/// 只会把下面的字原样透出来，所以直接画**不透明**面板 + 发丝描边（iOS / macOS
/// 另有原生系统材质，见 [_buildNativeMaterial]）。降低透明度 / 高对比度 / 墨水屏
/// 同样不透明、零模糊。
class _ApplePopupGlassBackdrop extends StatelessWidget {
  const _ApplePopupGlassBackdrop({
    required this.enabled,
    required this.borderRadius,
    required this.panelColor,
    required this.child,
    this.md3 = false,
  });

  final bool enabled;

  /// MD3 版：Flutter 自己的 [BackdropFilter] 磨砂（不走 liquid_glass 的高光 /
  /// 折射，MD3 没有那套光照语言）。iOS / macOS / Android 背后是原生平台视图、
  /// 采不到，直接画不透明面板色。
  final bool md3;
  final BorderRadius borderRadius;
  final Color panelColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Apple 面板的光感（用户 2026-11-27「浅色和深色都要带着这点光感」，参照 Hoshi
    // Reader）：左侧压暗 → 右上柔光，加一圈左上亮、右下微亮的镜面描边。画在材质之上、
    // WebView 之下（同 [_PopupOuterShadowPainter] 的位置规则：原生背衬仍是第一个绘制的
    // 东西）。MD3 没有这套光照语言；墨水屏 / 高对比度不画。槽位恒在（空盒占位），
    // 切换时 WebView 不会被拆出重挂。
    final bool sheen =
        enabled &&
        !md3 &&
        !isEinkTheme(context) &&
        !(MediaQuery.maybeHighContrastOf(context) ?? false);
    return Stack(
      fit: StackFit.passthrough,
      children: <Widget>[
        Positioned.fill(
          child: enabled ? _buildGlass(context) : const SizedBox.shrink(),
        ),
        Positioned.fill(
          child: sheen
              ? IgnorePointer(
                  child: CustomPaint(
                    painter: _ApplePanelSheenPainter(
                      borderRadius: borderRadius,
                      dark:
                          Theme.of(context).colorScheme.brightness ==
                          Brightness.dark,
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        child,
      ],
    );
  }

  Widget _buildGlass(BuildContext context) {
    final bool dark =
        Theme.of(context).colorScheme.brightness == Brightness.dark;
    final Color opaque = panelColor.withValues(alpha: 1);
    // iOS / macOS：背衬一律是原生平台视图——能真模糊就是系统材质，透明度不被允许
    // 就是原生实色面板。实底不能由 Flutter 画：嵌套层的 Flutter 实底紧跟在父层查词
    // WebView（带圆角裁剪）之后绘制，iOS 引擎把这段内容裁成父层的圆角形状，压在正文
    // 上的部分整块透明（反馈 hQpYQyWJNQ，见 [fushiNativePopupBackdropHostAvailable]）。
    if (fushiGlassOverPlatformView(context) &&
        fushiNativePopupBackdropHostAvailable(Theme.of(context))) {
      return _buildNativeMaterial(
        context,
        dark: dark,
        solidColor: fushiNativePopupMaterialAvailableOf(context)
            ? null
            : opaque,
      );
    }
    // 查词面板压在**正文文字**上（阅读器 / 视频字幕 / 上一层查词卡），可读性优先：
    // - 采不到背后画面（iOS / macOS 背后是原生 WebView 平台视图；Android 的 WebView
    //   是 Hybrid Composition 原生 View，BackdropFilter 与着色器都采不到，半透明
    //   填充只会把下面的字原样透出来——用户报「Mac 上嵌套查词很透明」）、降低透明度、
    //   高对比度、墨水屏：一律不透明面板；
    // - 能真模糊（Windows / Linux，WebView 以纹理合成进 Flutter 场景）：
    //   面板色 亮 90% / 暗 88% + 20 模糊。这是用户 2026-10-05 认定「刚好」的观感
    //   （从当时截图反推有效 alpha ≈ 0.89；0.66 / 0.72 被嫌太透）。
    //   每一层嵌套查词都用这同一组参数（用户 2026-10-05 拍板「每层都和第一层一样」），
    //   且所有查词层的 BackdropFilter 共用一个 [kFushiLookupPopupBackdropKey]：
    //   Impeller 下同 key 的滤镜共用一张背景快照，子层模糊的是正文而不是下面那层
    //   查词卡（玻璃叠玻璃不会一层比一层实）。Skia 后端（Windows / Linux 默认）忽略
    //   这个 key，那里各层只是参数一致。
    //   MD3 的玻璃材质档恒为 off（[FushiGlassTheme.material] 只在玻璃设计系统下
    //   非 off），所以 MD3 直接问系统「降低透明度」；Apple 问材质档（已扣除它）。
    final bool transparencyAllowed = md3
        ? !SystemTransparency.reduceTransparency.value
        : glassMaterialOf(context) != FushiGlassMaterial.off;
    final bool realBlur =
        fushiPopupBackdropSampleable(context) &&
        transparencyAllowed &&
        !(MediaQuery.maybeHighContrastOf(context) ?? false) &&
        !isEinkTheme(context);
    // MD3（M3E）查词面板：内容区要读作实底（用户 2026-10-06：88% / 90% 下背后竖排
    // 正文透出来「很乱」，且 Windows Skia 下模糊并不总生效，透出的就是清晰的字）。
    // 提到 97%：背后正文已不可读，仍保留一丝材质与 20 模糊。Apple 玻璃维持原参数。
    final double panelAlpha = md3 ? 0.97 : (dark ? 0.88 : 0.9);
    final Color fill = realBlur ? opaque.withValues(alpha: panelAlpha) : opaque;
    // 玻璃设计系统的「毛玻璃」档（frosted）与 MD3 同走 BackdropFilter，才能进同一个
    // 背景快照组；液态玻璃着色器（liquid_glass_widgets）每个 GlassContainer 自带
    // 私有 BackdropGroup，进不了跨层的组。
    if (md3 ||
        (realBlur && glassMaterialOf(context) == FushiGlassMaterial.minimal)) {
      return IgnorePointer(
        child: ClipRRect(
          borderRadius: borderRadius,
          child: realBlur
              ? BackdropFilter(
                  backdropGroupKey: kFushiLookupPopupBackdropKey,
                  filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                  child: ColoredBox(color: fill),
                )
              : ColoredBox(color: opaque),
        ),
      );
    }
    if (!realBlur) {
      // 不走玻璃着色器：它在平台视图上的回落只管「采样为空」的像素，采到的是透明
      // 平台视图区时仍按半透明合成。直接画实色系统材质面板。
      return IgnorePointer(
        child: ClipRRect(
          borderRadius: borderRadius,
          child: ColoredBox(color: opaque),
        ),
      );
    }
    return IgnorePointer(
      child: GlassContainer(
        useOwnLayer: true,
        shape: LiquidRoundedRectangle(borderRadius: borderRadius.topLeft.x),
        quality: fushiGlassQuality(context, prominent: true),
        settings: fushiGlassSettingsOverPlatformView(
          context,
          tint: fill,
        ).copyWith(blur: 20, platformViewFallbackColor: opaque),
        platformViewBackdrop: fushiGlassOverPlatformView(context),
        child: const SizedBox.expand(),
      ),
    );
  }

  /// iOS / macOS 真模糊：弹窗 WebView 下方垫原生系统材质
  /// （[FushiNativeMaterialBackdrop]：macOS `NSVisualEffectView` `.withinWindow` /
  /// iOS `UIVisualEffectView`），系统合成器在窗口内模糊背后的阅读器 WKWebView
  /// ——Flutter 的 [BackdropFilter] 采不到原生平台视图，这条路采得到。
  ///
  /// - MD3：材质上叠一层面板色（主色 5% 淡染的 surfaceContainer）低 alpha 色层，
  ///   面板仍读作 MD3 的配色；Apple：纯系统材质，只有用户手动指定的词典底色才淡染。
  /// - 投影只画在形状**外侧**（[_PopupOuterShadowPainter]），画在原生视图**之后**：
  ///   原生背衬必须是本层第一个绘制的东西（iOS 合成规则，见
  ///   [fushiNativePopupBackdropHostAvailable]）。它不碰形状内侧，不会压暗面板；它
  ///   只盖在原生背衬（本身不接收事件）与更早的平台视图上，不给本层 WebView 挖
  ///   macOS hit-test 忽略区（BUG-1692）。
  /// - [solidColor] 非 null（透明度不被允许）：原生侧不挂材质，画这块不透明实色面板。
  Widget _buildNativeMaterial(
    BuildContext context, {
    required bool dark,
    Color? solidColor,
  }) {
    final Color appleDefault = appleColorsOf(
      context,
    ).secondaryGroupedBackground;
    // 嵌套层与第一层同一材质 / 色层（用户 2026-10-05 拍板）。
    final Color? tint = solidColor != null
        ? null
        : md3
        ? panelColor.withValues(alpha: dark ? 0.42 : 0.38)
        : (panelColor.withValues(alpha: 1) == appleDefault.withValues(alpha: 1)
              ? null
              : panelColor.withValues(alpha: 0.4));
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: <Widget>[
        // 原生背衬必须是本层**第一个**绘制的东西（反馈 hQpYQyWJNQ，见
        // [fushiNativePopupBackdropHostAvailable]）：嵌套层排在它前面的 Flutter 内容
        // 会落进父层查词 WebView 之后的那段合成切片，被裁成父层的圆角形状，压在正文上
        // 的部分整块不显示。
        FushiNativeMaterialBackdrop(
          dark: dark,
          borderRadius: borderRadius.topLeft.x,
          continuousCorners: !md3,
          tint: tint,
          solidColor: solidColor,
        ),
        // 墨水屏不画投影（灰阶抖动），与 MD3 墨水屏卡面不带 elevation 同口径。
        if (!isEinkTheme(context))
          IgnorePointer(
            child: CustomPaint(
              painter: _PopupOuterShadowPainter(
                borderRadius: borderRadius,
                continuousCorners: !md3,
                color: Colors.black.withValues(alpha: dark ? 0.45 : 0.18),
              ),
            ),
          ),
      ],
    );
  }
}

/// 只画在面板形状**外侧**的柔和投影（内侧裁掉）：它画在原生背衬**之上**（见
/// [_ApplePopupGlassBackdrop._buildNativeMaterial]），内侧必须一个像素都不碰，否则
/// 会压暗面板。挖掉的形状与原生背衬同形（Apple 连续曲率圆角 = superellipse）。
class _PopupOuterShadowPainter extends CustomPainter {
  const _PopupOuterShadowPainter({
    required this.borderRadius,
    required this.continuousCorners,
    required this.color,
  });

  final BorderRadius borderRadius;
  final bool continuousCorners;
  final Color color;

  static const double _blurSigma = 12;
  static const double _offsetY = 4;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = Offset.zero & size;
    final RRect shape = borderRadius.toRRect(rect);
    final Path panel = continuousCorners
        ? (Path()..addRSuperellipse(borderRadius.toRSuperellipse(rect)))
        : (Path()..addRRect(shape));
    final Rect bounds = rect.inflate(_blurSigma * 3 + _offsetY);
    canvas.save();
    canvas.clipPath(
      Path.combine(PathOperation.difference, Path()..addRect(bounds), panel),
    );
    canvas.drawRRect(
      shape.shift(const Offset(0, _offsetY)),
      Paint()
        ..color = color
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, _blurSigma),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PopupOuterShadowPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.continuousCorners != continuousCorners ||
      oldDelegate.color != color;
}

/// Apple 查词面板的光感层（见 [_ApplePopupGlassBackdrop.build]）：
/// - 斜向明暗：左侧压暗、右侧提亮，像光从右上斜照在玻璃上；
/// - 右上一团柔光；
/// - 镜面描边：外缘 1px 的发丝描边（Material side，separator 色）以内再画 1.5px 亮环，
///   左上最亮、中段淡出、右下微亮回来——边缘因此清楚，不再糊进背后画面。
/// 浅色与深色同一套方向，只换强度。全部裁在面板形状内（连续曲率圆角）。
class _ApplePanelSheenPainter extends CustomPainter {
  const _ApplePanelSheenPainter({
    required this.borderRadius,
    required this.dark,
  });

  final BorderRadius borderRadius;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Rect rect = Offset.zero & size;
    final Path panel = Path()
      ..addRSuperellipse(borderRadius.toRSuperellipse(rect));
    canvas.save();
    canvas.clipPath(panel);
    final Color shade = dark
        ? Colors.black.withValues(alpha: 0.22)
        : const Color(0xFF50556E).withValues(alpha: 0.06);
    final Color light = Colors.white.withValues(alpha: dark ? 0.1 : 0.3);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: const Alignment(-1, -0.35),
          end: const Alignment(1, 0.35),
          colors: <Color>[shade, shade.withValues(alpha: 0), light],
          stops: const <double>[0, 0.55, 1],
        ).createShader(rect),
    );
    final double glowRadius = size.shortestSide * 0.9;
    final Offset glowCenter = Offset(size.width, size.height * 0.2);
    canvas.drawCircle(
      glowCenter,
      glowRadius,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            Colors.white.withValues(alpha: dark ? 0.06 : 0.35),
            Colors.white.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: glowCenter, radius: glowRadius)),
    );
    canvas.restore();
    // 镜面亮环：落在 1px 发丝描边以内（描边占 [0, 1]，WebView 也从 1px 内缩处开始）。
    const double inset = 1.75;
    final Rect ringRect = rect.deflate(inset);
    BorderRadius inner(BorderRadius r) => BorderRadius.only(
      topLeft: Radius.circular(math.max(0, r.topLeft.x - inset)),
      topRight: Radius.circular(math.max(0, r.topRight.x - inset)),
      bottomLeft: Radius.circular(math.max(0, r.bottomLeft.x - inset)),
      bottomRight: Radius.circular(math.max(0, r.bottomRight.x - inset)),
    );
    final Color spec = Colors.white.withValues(alpha: dark ? 0.4 : 0.9);
    final Color specLow = Colors.white.withValues(alpha: dark ? 0.15 : 0.5);
    canvas.drawPath(
      Path()..addRSuperellipse(inner(borderRadius).toRSuperellipse(ringRect)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            spec,
            spec.withValues(alpha: 0),
            specLow.withValues(alpha: 0),
            specLow,
          ],
          stops: const <double>[0, 0.28, 0.72, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_ApplePanelSheenPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius || oldDelegate.dark != dark;
}

class FushiCompactSearchRow extends StatelessWidget {
  const FushiCompactSearchRow({
    required this.controller,
    required this.focusNode,
    required this.hintText,
    required this.onSubmit,
    super.key,
    this.onClose,
    this.fieldKey,
    this.closeButtonKey,
    this.searchButtonKey,
    this.hintLocales,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hintText;
  final ValueChanged<String> onSubmit;
  final VoidCallback? onClose;
  final Key? fieldKey;
  final Key? closeButtonKey;
  final Key? searchButtonKey;

  /// 希望输入法切到哪种语言（Android `EditorInfo.hintLocales`，API 24+）。
  ///
  /// 由调用方从「查词输入法语言」偏好算出来传进来（`AppModel.lookupImeHintLocales`），组件
  /// **不自己读设置**：这几个组件被大量无 ProviderScope 的 widget 测试直接 pump，
  /// 往 build 路径里加 Riverpod 读取会让整页 build 抛。
  final List<Locale>? hintLocales;

  void _submit() {
    final String query = controller.text.trim();
    if (query.isEmpty) return;
    onSubmit(query);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String closeTooltip = MaterialLocalizations.of(
      context,
    ).closeButtonTooltip;
    // 这一行的粘贴钮不是输入框尾部动作，而是与关闭 / 搜索钮（36）并排的
    // 行内按钮：跟它们同一尺寸，不单独撑到 48（单独撑高会让它成为整行最靠上
    // 的焦点目标，初始焦点从关闭钮跳到粘贴钮）。这一行三枚 36 钮的触控区是
    // 另一处待补的缺口。
    final Widget? keyboardSuffix = _fushiTextFieldInputSuffix(
      context: context,
      controller: controller,
      padTouchTarget: false,
      revealOnFocus: focusNode,
    );
    // 与 [FushiSearchField] 同一形态语言：MD3 是 surfaceContainerHigh 填充胶囊。
    // Apple 复用 [FushiSearchField] 的 Apple 分支（[FushiTextFieldControl] 认出
    // 前缀放大镜 → iOS 搜索胶囊：SF 放大镜、36 高、聚焦强调色内环），见
    // [_buildApple]。
    if (isGlassDesign(context)) return _buildApple(context, keyboardSuffix);
    final TextStyle fieldStyle = fushiFieldTextStyle(tokens.type.listTitle);
    final double rowHeight = math.max(
      44.0,
      textLineHeight(context, fieldStyle) + 12.0,
    );
    return FushiCard(
      color: tokens.surfaces.search,
      borderRadius: BorderRadius.all(Radius.circular(rowHeight / 2)),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: SizedBox(
        height: rowHeight,
        child: Row(
          children: <Widget>[
            if (onClose != null)
              _CompactSearchIconButton(
                key: closeButtonKey,
                icon: FushiIcons.close,
                tooltip: closeTooltip,
                onPressed: onClose!,
              ),
            Expanded(
              child: TextField(
                key: fieldKey,
                controller: controller,
                focusNode: focusNode,
                // 正文行距上下均分（[fushiFieldTextStyle]）；占位符与正文同字号、
                // 只换颜色——小一号的占位符按基线对齐到正文上，比框中线偏下
                // （同 BUG-2973）。行盒在 44 起跳的行里竖直居中并随大字号长高。
                style: fieldStyle,
                textAlignVertical: TextAlignVertical.center,
                decoration: InputDecoration(
                  hintText: hintText,
                  hintStyle: fieldStyle.copyWith(
                    color: tokens.type.listSubtitle.color,
                  ),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  // 嵌在卡片里的无框输入：不吃全局输入框主题的填充底。
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
                textInputAction: TextInputAction.search,
                hintLocales: hintLocales,
                onSubmitted: (_) => _submit(),
                selectionControls: fushiTextSelectionHandleControls(context),
                contextMenuBuilder: fushiEditableTextContextMenuBuilder,
                magnifierConfiguration: fushiTextMagnifierConfiguration(
                  context,
                ),
              ),
            ),
            if (keyboardSuffix != null) keyboardSuffix,
            _CompactSearchIconButton(
              key: searchButtonKey,
              icon: FushiIcons.search,
              tooltip: MaterialLocalizations.of(context).searchFieldLabel,
              onPressed: _submit,
            ),
          ],
        ),
      ),
    );
  }
}

extension on FushiCompactSearchRow {
  /// Apple：一行 = iOS 搜索胶囊（+ 关闭键）。胶囊显式给实色 tertiaryFill 填充
  /// （UISearchTextField 的底）——这一行常压在查词弹窗的平台视图旁，透明的
  /// 着色器玻璃 bezel 会采到平台视图的黑底，所以不走玻璃搜索胶囊。提交走软
  /// 键盘的「搜索」键 / 物理回车（iOS 搜索框没有单独的提交钮）；关闭键是
  /// 胶囊旁的 plain 图标键。fieldKey / closeButtonKey / 焦点节点与 MD3 同一套。
  Widget _buildApple(BuildContext context, Widget? keyboardSuffix) {
    final FushiAppleColors apple = appleColorsOf(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Row(
        children: <Widget>[
          Expanded(
            child: FushiTextFieldControl(
              key: fieldKey,
              controller: controller,
              focusNode: focusNode,
              hintLocales: hintLocales,
              decoration: InputDecoration(
                hintText: hintText,
                filled: true,
                fillColor: apple.tertiaryFill,
                prefixIcon: const FushiIcon(
                  FushiIcons.search,
                  size: kFushiSearchFieldIconSize,
                ),
                suffixIcon: keyboardSuffix,
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _submit(),
            ),
          ),
          if (onClose != null) ...<Widget>[
            const SizedBox(width: 4),
            _CompactSearchIconButton(
              key: closeButtonKey,
              icon: FushiIcons.close,
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              onPressed: onClose!,
            ),
          ],
        ],
      ),
    );
  }
}

class _CompactSearchIconButton extends StatelessWidget {
  const _CompactSearchIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return SizedBox(
      width: 36,
      height: 36,
      child: FushiIconButton(
        icon: icon,
        enabledColor: tokens.surfaces.onVariant,
        size: 20,
        tooltip: tooltip,
        padding: EdgeInsets.zero,
        onTap: onPressed,
      ),
    );
  }
}

/// [FushiSchemeSwatch] 的微缩界面：页面底色上一条顶栏、两条文字线与一枚
/// 强调色胶囊按钮，比例随色板尺寸缩放。
@visibleForTesting
class SchemeMiniUiPainter extends CustomPainter {
  const SchemeMiniUiPainter({
    required this.textColor,
    required this.backgroundColor,
    required this.buttonColor,
    required this.barColor,
  });

  final Color textColor;
  final Color backgroundColor;
  final Color buttonColor;
  final Color barColor;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Paint paint = Paint()..isAntiAlias = true;
    canvas.drawRect(Offset.zero & size, paint..color = backgroundColor);
    // 顶栏：菜单 / 卡片面色，带一枚强调色小圆点（导航选中的暗示）。
    canvas.drawRect(Rect.fromLTWH(0, 0, w, h * 0.24), paint..color = barColor);
    canvas.drawCircle(
      Offset(w * 0.16, h * 0.12),
      h * 0.045,
      paint..color = buttonColor,
    );
    RRect line(double top, double width, double height) =>
        RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.12, top, w * width, height),
          Radius.circular(height / 2),
        );
    canvas.drawRRect(
      line(h * 0.36, 0.62, h * 0.075),
      paint..color = textColor.withValues(alpha: 0.9),
    );
    canvas.drawRRect(
      line(h * 0.50, 0.44, h * 0.06),
      paint..color = textColor.withValues(alpha: 0.42),
    );
    // 强调色胶囊按钮。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.12, h * 0.68, w * 0.42, h * 0.16),
        Radius.circular(h * 0.08),
      ),
      paint..color = buttonColor,
    );
  }

  @override
  bool shouldRepaint(SchemeMiniUiPainter old) =>
      old.textColor != textColor ||
      old.backgroundColor != backgroundColor ||
      old.buttonColor != buttonColor ||
      old.barColor != barColor;
}

/// Apple 库页大标题下的整宽搜索框（iOS 27 图书：tertiarySystemFill 胶囊、灰
/// 放大镜、无描边）——公共 [FushiSearchField] 的 Apple 分支。
/// 绑定页头搜索的输入框与焦点（[FushiHeaderSearchController]），Ctrl+F / `/`
/// 照旧落到这里；获得焦点时把本页主滚动区滚回顶部（大标题展开、搜索框露出）。
/// Esc：有内容先清空，空框再按交还焦点。IME 组字期间不发查询。
class _AppleHeaderSearchField extends StatefulWidget {
  const _AppleHeaderSearchField({required this.controller});

  final FushiHeaderSearchController controller;

  @override
  State<_AppleHeaderSearchField> createState() =>
      _AppleHeaderSearchFieldState();
}

class _AppleHeaderSearchFieldState extends State<_AppleHeaderSearchField>
    with StateResourceScope<_AppleHeaderSearchField> {
  FocusNode get _focus => widget.controller.fieldFocusNode;

  @override
  void initState() {
    super.initState();
    listenTo(_focus, _onFocus, slot: #focus);
  }

  @override
  void didUpdateWidget(_AppleHeaderSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      listenTo(_focus, _onFocus, slot: #focus);
    }
  }

  void _onFocus() {
    if (!_focus.hasFocus || !mounted) return;
    final ScrollController? scroll = PrimaryScrollController.maybeOf(context);
    if (scroll == null || !scroll.hasClients) return;
    final ScrollPosition position = scroll.positions.first;
    if (position.pixels <= position.minScrollExtent) return;
    position.animateTo(
      position.minScrollExtent,
      duration: fushiMotionDuration(context, FushiMotion.medium),
      curve: FushiMotion.standard,
    );
  }

  bool get _composing {
    final TextRange range = widget.controller.textController.value.composing;
    return range.isValid && !range.isCollapsed;
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        _composing) {
      return KeyEventResult.ignored;
    }
    if (widget.controller.hasQuery) {
      widget.controller.clear();
    } else {
      _focus.unfocus();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final bool desktop = FushiAppleMetrics.of(context).desktop;
    final double macScale = fushiAppleMacScale(context);
    final FushiHeaderSearchController search = widget.controller;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        FushiDesignTokens.of(context).spacing.page,
        desktop ? 4 * macScale : 2,
        FushiDesignTokens.of(context).spacing.page,
        desktop ? 8 * macScale : 10,
      ),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        // 公共搜索框（[FushiSearchField] 的 Apple 分支：iOS 27 tertiaryFill
        // 胶囊 / macOS 27 宽窗 28 高搜索框），与扩展页、库页工具条同一实现。
        child: FushiSearchField(
          fieldKey: search.fieldKey,
          controller: search.textController,
          focusNode: _focus,
          hintText: search.hintText,
          onChanged: (String query) {
            if (!_composing) search.onQueryChanged(query);
          },
          onSubmitted: search.onQueryChanged,
          onClear: search.clear,
        ),
      ),
    );
  }
}
