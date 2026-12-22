import 'dart:async' show unawaited;
import 'dart:math' as math;
import 'dart:ui' show SemanticsRole;

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_sheet_header.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show
        FushiAppleFormScope,
        FushiAppleMetrics,
        fushiAppleMacScale,
        fushiAppleUsesMacMetrics;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show
        AdaptiveSettingsRow,
        AdaptiveSettingsSection,
        AdaptiveSettingsSegmentedRow,
        GlassSettingsPopUpButton;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    hide FushiSpringCurve;
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_menu.dart'
    show fushiOverlayGlassSettings;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassPopover, GlassPopoverController, MorphSpeed;

// 库页「筛选」面板（游戏库 / 视频库共用，2026-10-14 用户定案）。
//
// 库页页头只留一行：筛选维度不再在页头下方铺一排下拉胶囊，而是页头动作里一颗
// 「筛选」按钮（偏离分区默认值时亮圆点），点开这个面板按分组列出全部维度。改动
// 即时生效，面板不必「确定」，底部只有一个「清除全部」。形态：
//
// - 宽窗（≥ [kFushiSheetWideBreakpoint]，Material = M3E）：锚定在「筛选」按钮
//   正下方的下拉面板（popover）——圆角 tonal 底 + 阴影、最大高度到窗口底可滚动、
//   从按钮处弹簧展开；点外部 / Esc / 手柄 B 关闭，打开时焦点进面板首项，关闭后
//   焦点回到筛选按钮。按钮被收进页头「⋯」时锚到「⋯」（页头右侧动作区下沿）。
//   触发控件经 [FushiActionOrigin] 取得（页头按钮 / 「⋯」派发时同步登记）。
// - 窄窗 / 手机（M3E）：全应用唯一的弹层入口 [adaptiveModalSheet]（底部弹层），
//   与改造前一致。
// - Apple 设计系统（2026-11-24，用户截图「整体是 M3E 对话框观感」）：不画 chip，
//   分组列表（inset grouped / macOS grouped form）——少选项（≤ 4）单选是分段
//   控件行（[AdaptiveSettingsSegmentedRow]），多选项单选与排序是「标题 …… 当前
//   值 ⌃⌄」弹出菜单行（[GlassSettingsPopUpButton]，Finder / 照片「排序方式」
//   同款：菜单里当前项打勾），多选维度是对勾行。macOS 档锚在页头按钮下的玻璃
//   popover（标题行右端「清除」）；iOS 档是 sheet，导航栏左「清除」、中标题、
//   右「完成」（[FushiAppleSheetHeader]），没有底部按钮区。没有任何维度生效时
//   「清除」禁用（[showLibraryFilterPanel] 的 `canClear`）。连续的单选行合成
//   一组，[LibraryFilterGroupBreak] 另起一组，多选 / 自定义分组各占一组。
//
// - [showLibraryFilterPanel]：打开面板。[sections] 每次重建都重新求值，读的是
//   页面自己的筛选状态；改状态一律经 `update` 包一层，面板跟着重画。
// - [LibraryFilterSection]：分组标题 + 一组 chip（Wrap 换行）。
// - [LibraryFilterChoiceSection]：单选维度的便捷形态（M3E choice chip）。
// - [LibraryActiveFilterChip]：生效中的筛选条件，页头下方 chip 行里带 ✕ 的那枚。

/// 面板里改筛选状态的包装：先跑 [change]（页面自己 setState / 持久化），再让
/// 面板按新状态重画。
typedef LibraryFilterPanelUpdate = void Function(VoidCallback change);

/// 面板内容构建（每次重建都重新求值）。
typedef LibraryFilterSectionsBuilder =
    List<Widget> Function(
      BuildContext context,
      LibraryFilterPanelUpdate update,
    );

/// 打开库页筛选面板。[sections] 返回各分组（通常是 [LibraryFilterSection] /
/// [LibraryFilterChoiceSection]，也可以夹开关行之类的非 chip 控件）；
/// [onClearAll] 是「清除全部」，只复位面板里的维度。
///
/// 必须在筛选按钮 onTap 的**同步段**里调用（第一个 `await` 之前），宽窗才拿得到
/// 锚点（[FushiActionOrigin.current]）；拿不到时退回 [adaptiveModalSheet]。
///
/// [canClear]：此刻有没有可清除的维度（每次重建都重新求值）；Apple 设计系统下
/// 为 false 时「清除」禁用。null = 恒可用（M3E 行为不变，按钮恒可点）。
Future<void> showLibraryFilterPanel({
  required BuildContext context,
  required String title,
  required LibraryFilterSectionsBuilder sections,
  required String clearLabel,
  required VoidCallback onClearAll,
  ValueGetter<bool>? canClear,
  Key? clearKey,
}) {
  final BuildContext? origin = FushiActionOrigin.current;
  return fushiPresentBySkin<void>(
    context,
    apple: () {
      if (origin != null && fushiAppleUsesMacMetrics(context)) {
        return _showLibraryFilterPopover(
          context: context,
          origin: origin,
          title: title,
          sections: sections,
          clearLabel: clearLabel,
          onClearAll: onClearAll,
          canClear: canClear,
          clearKey: clearKey,
        );
      }
      return adaptiveModalSheet<void>(
        context: context,
        builder: (BuildContext sheetContext) => StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            void update(VoidCallback change) {
              change();
              setSheetState(() {});
            }

            return _AppleLibraryFilterSheet(
              title: title,
              sections: sections(context, update),
              clearEnabled: canClear?.call() ?? true,
              onClear: () => update(onClearAll),
              clearKey: clearKey,
            );
          },
        ),
      );
    },
    material: () {
      final bool popover =
          origin != null &&
          MediaQuery.sizeOf(context).width >= kFushiSheetWideBreakpoint;
      if (popover) {
        return _showLibraryFilterPopover(
          context: context,
          origin: origin,
          title: title,
          sections: sections,
          clearLabel: clearLabel,
          onClearAll: onClearAll,
          canClear: canClear,
          clearKey: clearKey,
        );
      }
      return adaptiveModalSheet<void>(
        context: context,
        builder: (BuildContext sheetContext) {
          return StatefulBuilder(
            builder: (BuildContext context, StateSetter setSheetState) {
              void update(VoidCallback change) {
                change();
                setSheetState(() {});
              }

              final FushiDesignTokens tokens = FushiDesignTokens.of(context);
              return FushiModalSheetFrame(
                title: title,
                leadingIcon: FushiIcons.filter,
                scrollable: true,
                bodyPadding: EdgeInsets.symmetric(
                  horizontal: tokens.spacing.page,
                ),
                body: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    ...sections(context, update),
                    SizedBox(height: tokens.spacing.gap),
                  ],
                ),
                footer: Row(
                  children: <Widget>[
                    const Spacer(),
                    FushiTextButton(
                      key: clearKey,
                      onPressed: () => update(onClearAll),
                      child: Text(clearLabel),
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
    },
  );
}

/// 下拉面板与锚点 / 窗口边缘的间距。
const double _kPopoverGap = 8;
const double _kPopoverMargin = 16;

/// 下拉面板宽：一行放得下四五枚 chip，又不像居中面板那样铺满半个窗口。
const double _kPopoverWidth = 420;

/// Apple macOS 档 popover 的宽（乘 [fushiAppleMacScale]）：分组表单一行放得下
/// 「标题 + 四段分段控件」，不像居中 sheet 那样铺开。
const double _kApplePopoverWidth = 380;

/// 下拉面板至少给到的高度（锚点贴近窗口底时也不压成一条缝）。
const double _kPopoverMinHeight = 240;

/// 宽窗下拉面板：锚在 [origin]（筛选按钮或「⋯」）正下方、右缘对齐锚点右缘。
Future<void> _showLibraryFilterPopover({
  required BuildContext context,
  required BuildContext origin,
  required String title,
  required LibraryFilterSectionsBuilder sections,
  required String clearLabel,
  required VoidCallback onClearAll,
  ValueGetter<bool>? canClear,
  Key? clearKey,
}) async {
  final NavigatorState navigator = Navigator.of(context);
  final RenderBox overlay =
      navigator.overlay!.context.findRenderObject()! as RenderBox;
  final RenderBox anchorBox = origin.findRenderObject()! as RenderBox;
  final Rect anchor = Rect.fromPoints(
    anchorBox.localToGlobal(Offset.zero, ancestor: overlay),
    anchorBox.localToGlobal(
      anchorBox.size.bottomRight(Offset.zero),
      ancestor: overlay,
    ),
  );
  final bool motion = fushiMotionEnabled(context);
  final CapturedThemes themes = InheritedTheme.capture(
    from: context,
    to: navigator.context,
  );
  await navigator.push<void>(
    RawDialogRoute<void>(
      barrierDismissible: true,
      // 下拉面板不压暗页面（M3 菜单 / 下拉同口径），点外部即关。
      barrierColor: Colors.transparent,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      transitionDuration: fushiMotionDuration(context, FushiMotion.medium),
      traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
      pageBuilder:
          (
            BuildContext routeContext,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
          ) => themes.wrap(
            _LibraryFilterPopover(
              anchor: anchor,
              animation: motion ? animation : null,
              title: title,
              sections: sections,
              clearLabel: clearLabel,
              onClearAll: onClearAll,
              canClear: canClear,
              clearKey: clearKey,
            ),
          ),
    ),
  );
  // 关闭后焦点回到触发它的按钮（被收进「⋯」时回到「⋯」）。
  if (origin.mounted) _firstFocusNodeIn(origin)?.requestFocus();
}

/// [context] 子树里第一个可聚焦节点（页头按钮自己的焦点节点）。
FocusNode? _firstFocusNodeIn(BuildContext context) {
  final FocusNode? outer = Focus.maybeOf(context, createDependency: false);
  FocusNode? found;
  void visit(Element element) {
    if (found != null) return;
    final FocusNode? node = Focus.maybeOf(element, createDependency: false);
    if (node != null &&
        node != outer &&
        node.canRequestFocus &&
        !node.skipTraversal) {
      found = node;
      return;
    }
    element.visitChildElements(visit);
  }

  context.visitChildElements(visit);
  return found;
}

class _LibraryFilterPopover extends StatefulWidget {
  const _LibraryFilterPopover({
    required this.anchor,
    required this.animation,
    required this.title,
    required this.sections,
    required this.clearLabel,
    required this.onClearAll,
    this.canClear,
    this.clearKey,
  });

  /// 锚点矩形（Navigator overlay 坐标）。
  final Rect anchor;

  /// 进出场动画；null = 无动效（墨水屏 / 减弱动态效果）。
  final Animation<double>? animation;
  final String title;
  final LibraryFilterSectionsBuilder sections;
  final String clearLabel;
  final VoidCallback onClearAll;
  final ValueGetter<bool>? canClear;
  final Key? clearKey;

  @override
  State<_LibraryFilterPopover> createState() => _LibraryFilterPopoverState();
}

/// [child] 第一次排好版后调一次 [onMounted]。
class _AfterMount extends StatefulWidget {
  const _AfterMount({required this.onMounted, required this.child});

  final VoidCallback onMounted;
  final Widget child;

  @override
  State<_AfterMount> createState() => _AfterMountState();
}

class _AfterMountState extends State<_AfterMount>
    with StateResourceScope<_AfterMount> {
  @override
  void initState() {
    super.initState();
    schedulePostFrame((_) {
      if (mounted) widget.onMounted();
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _LibraryFilterPopoverState extends State<_LibraryFilterPopover>
    with StateResourceScope<_LibraryFilterPopover> {
  final FocusNode _contentNode = FocusNode(
    debugLabel: 'library-filter-popover',
    skipTraversal: true,
  );

  final GlassPopoverController _popover = GlassPopoverController();

  /// 路由出栈（Esc / 手柄 B）时让库把弹层收回去。
  void _onRouteStatus(AnimationStatus status) {
    if (status == AnimationStatus.reverse) _popover.close();
  }

  /// Apple：面板、形变与点外面关闭都是库的 [GlassPopover]，从锚点按钮长出。
  Widget _buildApplePopover(BuildContext context) {
    final MediaQueryData media = MediaQuery.of(context);
    final double width = math.min(
      _FilterPopoverSkin.of(context).preferredWidth(context),
      media.size.width - _kPopoverMargin * 2,
    );
    final double maxHeight = math.max(
      _kPopoverMinHeight,
      media.size.height - media.padding.vertical - _kPopoverMargin * 2,
    );
    return Stack(
      children: <Widget>[
        Positioned.fromRect(
          rect: widget.anchor,
          child: GlassPopover(
            controller: _popover,
            popoverWidth: width,
            settings: fushiOverlayGlassSettings(context, thick: true),
            quality: fushiGlassQuality(context, prominent: true),
            morphSpeed: fushiMotionEnabled(context)
                ? MorphSpeed.normal
                : MorphSpeed.instant,
            onClose: () {
              final ModalRoute<Object?>? route = ModalRoute.of(context);
              if (route != null && route.isCurrent) Navigator.pop(context);
            },
            triggerBuilder: (BuildContext context, VoidCallback toggle) =>
                const SizedBox.expand(),
            contentBuilder: (BuildContext context, VoidCallback close) =>
                Semantics(
                  role: SemanticsRole.dialog,
                  label: widget.title,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxHeight),
                    child: _AfterMount(
                      onMounted: _focusFirst,
                      child: _buildApplePanel(context),
                    ),
                  ),
                ),
          ),
        ),
      ],
    );
  }

  @override
  void initState() {
    super.initState();
    widget.animation?.addStatusListener(_onRouteStatus);
    schedulePostFrame((_) {
      if (mounted) _popover.open();
    });
    // Apple 的内容等弹层展开才挂上，由 [_AfterMount] 触发。
    schedulePostFrame((_) => _focusFirst());
  }

  /// 打开即把焦点放到面板首项（第一枚 chip），键盘 / 手柄不必先按一次 Tab。
  void _focusFirst() {
    if (!mounted) return;
    // 遍历序按挂载先后，弹层展开时重挂过就不再是从上到下，所以按位置挑。
    final List<FocusNode> nodes = _contentNode.traversalDescendants.toList()
      ..sort((FocusNode a, FocusNode b) {
        final int row = a.rect.top.compareTo(b.rect.top);
        return row != 0 ? row : a.rect.left.compareTo(b.rect.left);
      });
    nodes.firstOrNull?.requestFocus();
  }

  @override
  void dispose() {
    widget.animation?.removeStatusListener(_onRouteStatus);
    _contentNode.dispose();
    super.dispose();
  }

  void _update(VoidCallback change) {
    change();
    setState(() {});
  }

  /// Apple macOS 档：库的 [GlassPopover] 里的内容——标题行（标题 + 行尾「清除」），下面是 macOS 27 grouped form
  /// 的分组（[FushiAppleFormScope]：分组框底 + 发丝描边，圆角走
  /// [FushiAppleMetrics.groupRadius]）。没有底部按钮区。
  Widget _buildApplePanel(BuildContext context) {
    final double k = fushiAppleMacScale(context);
    // 标题 = 行标题字号（macOS 档 13 × 放大系数）加粗，取共享度量，不另写字号。
    final TextStyle titleStyle = FushiAppleMetrics.of(
      context,
    ).titleStyle(context).copyWith(fontWeight: FontWeight.w600);
    return Material(
      type: MaterialType.transparency,
      child: FushiDialogScope(
        child: FushiAppleFormScope(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: EdgeInsets.fromLTRB(16 * k, 10 * k, 10 * k, 4 * k),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: titleStyle,
                        ),
                      ),
                    ),
                    FushiTextButton(
                      key: widget.clearKey,
                      onPressed: (widget.canClear?.call() ?? true)
                          ? () => _update(widget.onClearAll)
                          : null,
                      child: Text(widget.clearLabel),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: Focus(
                  focusNode: _contentNode,
                  child: SingleChildScrollView(
                    primary: false,
                    padding: EdgeInsets.fromLTRB(12 * k, 6 * k, 12 * k, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: appleLibraryFilterGroups(
                        widget.sections(context, _update),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// M3E 面板：surfaceContainerHigh 圆角 24、level 6 投影（墨水屏描边不投影）。
  Widget _buildMaterialPanel(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool eink = isEinkTheme(context);
    const BorderRadius radius = BorderRadius.all(Radius.circular(24));
    return Material(
      color: cs.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      elevation: eink ? 0 : 6,
      shadowColor: cs.shadow,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: FushiDialogScope(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child: Row(
                children: <Widget>[
                  FushiIcon(
                    FushiIcons.filter,
                    color: cs.onSurfaceVariant,
                    size: 20,
                  ),
                  SizedBox(width: tokens.spacing.gap + 4),
                  Expanded(
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.type.listTitle.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: Focus(
                focusNode: _contentNode,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: widget.sections(context, _update),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FushiTextButton(
                  key: widget.clearKey,
                  onPressed: () => _update(widget.onClearAll),
                  child: Text(widget.clearLabel),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    apple: _buildApplePopover,
    material: _buildMaterialPopover,
  );

  Widget _buildMaterialPopover(BuildContext context) {
    final MediaQueryData media = MediaQuery.of(context);
    final Size screen = media.size;
    final _FilterPopoverSkin skin = _FilterPopoverSkin.of(context);

    final double width = math.min(
      skin.preferredWidth(context),
      screen.width - _kPopoverMargin * 2,
    );
    // 锚点在右半边（页头动作）时右缘对齐锚点右缘，在左半边（chip 行里的生效
    // 条件）时左缘对齐锚点左缘；贴不下时夹回窗口内。
    final bool alignRight = widget.anchor.center.dx >= screen.width / 2;
    final double left =
        (alignRight ? widget.anchor.right - width : widget.anchor.left).clamp(
          _kPopoverMargin,
          math.max(_kPopoverMargin, screen.width - _kPopoverMargin - width),
        );
    final double top = widget.anchor.bottom + _kPopoverGap;
    final double maxHeight = math.max(
      _kPopoverMinHeight,
      screen.height - top - _kPopoverMargin - media.padding.bottom,
    );
    // 弹簧展开的原点：锚点中心在面板里的横向位置，纵向贴顶。
    final double originX = ((widget.anchor.center.dx - left) / width).clamp(
      0.0,
      1.0,
    );
    final Widget panel = skin.panel(context, this);

    Widget body = Semantics(
      role: SemanticsRole.dialog,
      label: widget.title,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: panel,
      ),
    );
    final Animation<double>? animation = widget.animation;
    if (animation != null) {
      // M3E 下拉：从锚点处纵向弹簧展开 + 轻缩放（带一点回弹），透明度只吃
      // 前段并夹到 0..1（弹簧会过冲）。
      final Animation<double> spatial = CurvedAnimation(
        parent: animation,
        curve: FushiSpringCurve.spatial,
        reverseCurve: FushiMotion.exit,
      );
      final Animation<double> fade = fushiUnitClamped(
        CurvedAnimation(
          parent: animation,
          curve: const Interval(0, 0.5, curve: FushiMotion.enter),
          reverseCurve: FushiMotion.exit,
        ),
      );
      final Alignment alignment = Alignment(originX * 2 - 1, -1);
      body = FadeTransition(
        opacity: fade,
        child: AnimatedBuilder(
          animation: spatial,
          child: body,
          builder: (BuildContext context, Widget? child) => Transform(
            alignment: alignment,
            transform: Matrix4.diagonal3Values(
              0.92 + 0.08 * spatial.value,
              0.8 + 0.2 * spatial.value,
              1,
            ),
            child: child,
          ),
        ),
      );
    }
    return Stack(
      children: <Widget>[
        Positioned(left: left, top: top, width: width, child: body),
      ],
    );
  }
}

/// Apple iOS 档的筛选 sheet：iOS 27 sheet 导航栏（左「清除」、中标题、右
/// 「完成」）+ 可滚动的 inset grouped 分组，没有底部按钮区。「完成」只关闭——
/// 改动本就即时生效、即时持久化。
class _AppleLibraryFilterSheet extends StatelessWidget {
  const _AppleLibraryFilterSheet({
    required this.title,
    required this.sections,
    required this.clearEnabled,
    required this.onClear,
    this.clearKey,
  });

  final String title;
  final List<Widget> sections;
  final bool clearEnabled;
  final VoidCallback onClear;
  final Key? clearKey;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: FushiDialogScope(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            FushiAppleSheetHeader(
              title: title,
              leading: FushiTextButton(
                key: clearKey,
                onPressed: clearEnabled ? onClear : null,
                child: Text(t.clear),
              ),
              trailing: FushiFilledButton(
                key: const ValueKey<String>('library-filter-sheet-done'),
                onPressed: () => Navigator.of(context).maybePop(),
                child: Text(t.dialog_done),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: appleLibraryFilterGroups(sections),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Apple 下把面板的分组列表排成 inset grouped / grouped form 的组：连续的单选行
/// （[LibraryFilterChoiceSection]、开关行等）合成一组，[LibraryFilterGroupBreak]
/// 另起一组；[LibraryFilterSection] / [LibraryFilterMultiChoiceSection] 自带组
/// 标题，各占一组；无子节点的 [SizedBox]（M3E 的间距）丢掉。
List<Widget> appleLibraryFilterGroups(List<Widget> sections) {
  final List<Widget> groups = <Widget>[];
  final List<Widget> run = <Widget>[];
  void flush() {
    if (run.isEmpty) return;
    groups.add(AdaptiveSettingsSection(children: List<Widget>.of(run)));
    run.clear();
  }

  for (final Widget section in sections) {
    if (section is LibraryFilterGroupBreak) {
      flush();
    } else if (section is SizedBox && section.child == null) {
      continue;
    } else if (section is LibraryFilterSection ||
        section is LibraryFilterMultiChoiceSection) {
      flush();
      groups.add(section);
    } else {
      run.add(section);
    }
  }
  flush();
  return groups;
}

/// Apple 下的分组断点（上一组到此为止，后面的单选行另起一组，如「排序 / 每行
/// 数量」与筛选维度分开）。M3E 下是零尺寸占位，不改变 chip 面板的排版。
class LibraryFilterGroupBreak extends StatelessWidget {
  const LibraryFilterGroupBreak({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// 筛选面板里的一个分组：分组标题 + 一组 chip（放不下换行）。Apple 下是带组
/// 标题的分组卡，[children] 原样排在卡内（自定义内容的兜底；常规维度用
/// [LibraryFilterChoiceSection] / [LibraryFilterMultiChoiceSection]，Apple 下
/// 是分段 / 菜单 / 对勾行而不是 chip）。
class LibraryFilterSection extends StatelessWidget {
  const LibraryFilterSection({
    required this.title,
    required this.children,
    super.key,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiSkinSwitch(
      apple: (BuildContext context) => AdaptiveSettingsSection(
        title: title,
        children: <Widget>[
          Padding(
            padding: EdgeInsets.all(tokens.spacing.gap * 1.5),
            child: Wrap(
              spacing: tokens.spacing.gap,
              runSpacing: tokens.spacing.gap,
              children: children,
            ),
          ),
        ],
      ),
      material: (BuildContext context) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: EdgeInsets.only(
                top: tokens.spacing.gap * 2,
                bottom: tokens.spacing.gap,
              ),
              child: Text(title, style: tokens.type.sectionLabel),
            ),
            Wrap(
              spacing: tokens.spacing.gap,
              runSpacing: tokens.spacing.gap,
              children: children,
            ),
          ],
        );
      },
    );
  }
}

/// 单选维度：每个档位一枚 choice chip，[allValue] 那一档显示 [allLabel]
/// （「全部」）。点已选中的档位不取消（单选维度总有一档生效）。
class LibraryFilterChoiceSection<T> extends StatelessWidget {
  const LibraryFilterChoiceSection({
    required this.title,
    required this.values,
    required this.selected,
    required this.allValue,
    required this.allLabel,
    required this.labelOf,
    required this.onSelected,
    this.avatarOf,
    this.alwaysMenu = false,
    super.key,
  });

  final String title;
  final List<T> values;
  final T selected;
  final T allValue;
  final String allLabel;
  final String Function(T value) labelOf;
  final ValueChanged<T> onSelected;

  /// 档位前的图标（可选）。
  final IconData? Function(T value)? avatarOf;

  /// Apple 下恒用弹出菜单行（排序方式这类「选一种排列」的维度，Finder / 照片
  /// 「排序方式」同款：菜单里当前项打勾），档位再少也不画成分段控件。M3E 不受
  /// 影响。
  final bool alwaysMenu;

  /// Apple 下档位不超过这个数（且没要求 [alwaysMenu]）用分段控件，否则弹出菜单。
  static const int appleSegmentLimit = 4;

  String _label(T value) => value == allValue ? allLabel : labelOf(value);

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    apple: (BuildContext context) => _buildApple(context),
    material: _buildMaterial,
  );

  Widget _buildMaterial(BuildContext context) {
    return LibraryFilterSection(
      title: title,
      children: <Widget>[
        for (final T value in values)
          FushiChoiceChip(
            avatar: switch (avatarOf?.call(value)) {
              final IconData icon => FushiIcon(icon, size: 18),
              null => null,
            },
            label: Text(_label(value)),
            selected: value == selected,
            onSelected: (_) {
              if (value != selected) onSelected(value);
            },
          ),
      ],
    );
  }

  /// Apple：少档位 = 「标题 + 分段控件」行（放不下时分段换到标题下方或退成
  /// 菜单，判据在 [AdaptiveSettingsSegmentedRow]）；多档位 / [alwaysMenu] =
  /// 「标题 …… 当前值 ⌃⌄」弹出菜单行（[GlassSettingsPopUpButton]），菜单里
  /// 当前项打勾。两种都是一个焦点停靠点：左右键逐档切换，菜单行 Enter 打开
  /// 菜单。
  Widget _buildApple(BuildContext context) {
    final int index = values.indexOf(selected);
    void pick(int i) {
      final T value = values[i];
      if (value != selected) onSelected(value);
    }

    if (!alwaysMenu && values.length <= appleSegmentLimit) {
      return AdaptiveSettingsSegmentedRow<int>(
        title: title,
        segments: <ButtonSegment<int>>[
          for (int i = 0; i < values.length; i++)
            ButtonSegment<int>(value: i, label: Text(_label(values[i]))),
        ],
        selected: index < 0 ? 0 : index,
        onChanged: pick,
      );
    }
    const double maxLabelWidth = 160;
    final IconData? Function(T value)? iconOf = avatarOf;
    return AdaptiveSettingsRow(
      title: title,
      trailingWidth: GlassSettingsPopUpButton.maxFaceWidth(
        context,
        maxLabelWidth: maxLabelWidth,
      ),
      trailing: GlassSettingsPopUpButton(
        semanticLabel: title,
        labels: <String>[for (final T value in values) _label(value)],
        icons: iconOf == null
            ? null
            : <IconData?>[for (final T value in values) iconOf(value)],
        selectedIndex: index < 0 ? null : index,
        maxLabelWidth: maxLabelWidth,
        onChanged: pick,
      ),
    );
  }
}

/// 多选维度：每个档位一枚 filter chip，可同时勾多个；一个都不勾 = 不按这一维筛
/// （所以不需要单独的「全部」档）。点已勾的档位取消勾选。Apple 下是带组标题
/// 的对勾行分组（iOS / macOS 设置里的多选列表）。
class LibraryFilterMultiChoiceSection<T> extends StatelessWidget {
  const LibraryFilterMultiChoiceSection({
    required this.title,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onChanged,
    this.itemKeyOf,
    super.key,
  });

  final String title;
  final List<T> values;
  final Set<T> selected;
  final String Function(T value) labelOf;

  /// 勾选集变化后的新集合（不可变副本）。
  final ValueChanged<Set<T>> onChanged;

  /// 每一档的 key（测试 / 焦点定位用）；null = `library-filter-multi-<值>`。
  final Key Function(T value)? itemKeyOf;

  Key _keyOf(T value) =>
      itemKeyOf?.call(value) ?? ValueKey<String>('library-filter-multi-$value');

  void _toggle(T value, bool on) {
    final Set<T> next = <T>{...selected};
    if (on) {
      next.add(value);
    } else {
      next.remove(value);
    }
    onChanged(Set<T>.unmodifiable(next));
  }

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    apple: (BuildContext context) => AdaptiveSettingsSection(
      title: title,
      children: <Widget>[
        for (final T value in values)
          // 勾上时行尾是强调色对勾（列表行的选择型选中态）。
          Semantics(
            key: _keyOf(value),
            checked: selected.contains(value),
            child: FushiListItem(
              title: Text(labelOf(value)),
              selected: selected.contains(value),
              onTap: () => _toggle(value, !selected.contains(value)),
            ),
          ),
      ],
    ),
    material: _buildMaterialSkin,
  );

  Widget _buildMaterialSkin(BuildContext context) {
    return LibraryFilterSection(
      title: title,
      children: <Widget>[
        for (final T value in values)
          FushiFilterChip(
            key: _keyOf(value),
            label: Text(labelOf(value)),
            selected: selected.contains(value),
            onSelected: (bool on) => _toggle(value, on),
          ),
      ],
    );
  }
}

/// 页头下方 chip 行里的一枚生效中筛选条件：点 ✕（或手柄 X）移除这一条，
/// 点 chip 本身打开筛选面板。
class LibraryActiveFilterChip extends StatelessWidget {
  const LibraryActiveFilterChip({
    required this.label,
    required this.onRemove,
    this.onTap,
    super.key,
  });

  final String label;
  final VoidCallback onRemove;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final VoidCallback? tap = onTap;
    return FushiTagChip(
      label: label,
      selected: true,
      // 以 chip 自己为触发控件派发：宽窗筛选面板锚在这枚 chip 下方。
      onTap: tap == null
          ? null
          : () => unawaited(FushiActionOrigin.dispatch(context, tap)),
      onDeleted: onRemove,
    );
  }
}

/// 筛选弹出面板的两套实现（样式契约）：面板外观与它的首选宽度出自同一套。
sealed class _FilterPopoverSkin implements FushiSkinStyle {
  const _FilterPopoverSkin();

  static _FilterPopoverSkin of(BuildContext context) =>
      fushiStyleBySkin<_FilterPopoverSkin>(
        context,
        material: () => const _FilterPopoverMaterialSkin(),
        apple: () => const _FilterPopoverAppleSkin(),
      );

  /// 面板首选宽（再夹进窗口）。
  double preferredWidth(BuildContext context);

  /// 面板本体。
  Widget panel(BuildContext context, _LibraryFilterPopoverState state);
}

/// M3E：420 宽的 surfaceContainerHigh 面板。
final class _FilterPopoverMaterialSkin extends _FilterPopoverSkin {
  const _FilterPopoverMaterialSkin();

  @override
  double preferredWidth(BuildContext context) => _kPopoverWidth;

  @override
  Widget panel(BuildContext context, _LibraryFilterPopoverState state) =>
      state._buildMaterialPanel(context);
}

/// Apple：380 宽（macOS 档随桌面缩放）的 macOS 27 菜单面板。
final class _FilterPopoverAppleSkin extends _FilterPopoverSkin {
  const _FilterPopoverAppleSkin();

  @override
  double preferredWidth(BuildContext context) =>
      _kApplePopoverWidth * fushiAppleMacScale(context);

  @override
  Widget panel(BuildContext context, _LibraryFilterPopoverState state) =>
      state._buildApplePanel(context);
}
