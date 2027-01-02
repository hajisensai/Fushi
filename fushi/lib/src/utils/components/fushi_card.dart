import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_zoom_route.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_popup_origin.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';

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
    this.zoomSource = false,
  });

  /// 从这张卡打开的详情页是否从它原位放大（[FushiZoomSource]）。封面卡
  /// （[shelfCoverCard]）恒开；同一调用点恒定，不随状态切换。
  final bool zoomSource;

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
  VoidCallback? get _onTap =>
      fushiPopupOriginTap(context, _fromCard(widget.onTap));
  VoidCallback? get _onLongPress => _fromCard(widget.onLongPress);
  VoidCallback? get _onSecondaryTap => _fromCard(widget.onSecondaryTap);

  final FushiZoomHandle _zoom = FushiZoomHandle();

  /// 回调跑之前先记下「接下来打开的页来自这张卡」。
  VoidCallback? _fromCard(VoidCallback? action) {
    if (action == null || !widget.zoomSource) return action;
    return () {
      _zoom.activate();
      action();
    };
  }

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
    final Widget surface = appleSurface
        ? _buildGlassCard(context, content, toneColors: toneColors)
        : ContextMenuTrigger(
            // 右键菜单不再硬绑鼠标次按钮：改由绑定表决定哪个鼠标键唤出（默认仍是右键），
            // 用户把右键绑给页面动作时菜单自动让位。InkWell 只留 tap / longPress。
            onInvoke: contextMenuInvoker(_onSecondaryTap),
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
    final Widget card = widget.zoomSource
        ? FushiZoomSource(
            handle: _zoom,
            id: widget.focusId ?? widget.key,
            child: surface,
          )
        : surface;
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
            shape: surfaceShape,
            shadows: elevated
                ? fushiM3eCardShadow(context, t.clamp(0.0, 1.0))
                : null,
          ),
          // 描边画在前景层（与 Apple 分支一致）：padding 为 0 且内容铺满卡面
          // （如剧照主卡）时，画在背景层会被封面与渐变整块盖住。
          foregroundDecoration: ShapeDecoration(
            shape: surfaceShape.copyWith(side: side),
          ),
          child: Material(
            type: MaterialType.transparency,
            shape: surfaceShape,
            clipBehavior: widget.clipBehavior,
            child: !_interactive
                ? content
                : InkWell(
                    onTap: _onTap,
                    onLongPress: _onLongPress,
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
        onLongPress: _onLongPress,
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
      onInvoke: contextMenuInvoker(_onSecondaryTap),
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
