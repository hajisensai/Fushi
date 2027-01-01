/// 阅读器面板（导航 / 有声书 / 阅读设置 / 统计）与其它播放器 / 阅读器侧板共用的
/// **唯一一份**视觉组件库——四类侧板是一个整体，页头、页签、进度、卡片、引文卡、
/// 空状态、形状徽标、搜索命中高亮、当前项高亮只在这里定义一次（外壳在
/// `lib/src/reader/reader_desktop_chrome.dart`）。
///
/// 曾有第二份同名组件库 `reader_panel_kit.dart`（BUG-5874），2026-12-06 拍板以本
/// 文件为准合一：旧库独有的多形状徽标（[ReaderShapeBadge]）与命中高亮
/// （[readerHighlightSpans]）、引文卡的上标 / 动作行 / 焦点登记都已并入，旧文件删除；
/// 守卫 `reader_panel_kit_single_source_guard_test.dart` 防止再分叉。
///
/// 两套设计系统：
///  * Material 一律 **M3 Expressive**（用户 2026-10-05：不再区分 MD3 / M3E）：
///    形状对比（大容器 28 / 内卡 20 / 小件 12）、饱和的 container 色块、
///    Emphasized 字阶（页头 titleLarge 加粗、指标用 display 级大数字）、波浪进度、
///    连接式按钮组页签、spring 动效。每个面板最多一块主色块 [ReaderPanelHero]。
///  * Apple 保持 iOS 26 分组列表语汇：卡片圆角 14、分段控件、细线进度、
///    secondaryGroupedBackground 卡面。
///
/// 动效：列表 / 卡片错峰进场用 [readerPanelStagger]（[FushiStaggeredEntrance]），
/// 按压用 [FushiPressScale]；墨水屏 / 减弱动态效果下全部瞬时（共享判据）。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/fushi_stat_figure.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiLinearProgressIndicator;
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiActivatableFocusTarget;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/reader/reader_panel_skin.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';

export 'package:fushi/src/reader/reader_panel_skin.dart'
    show ReaderPanelCardTone;

// ── 形状尺度（M3E 形状对比：大容器 / 内卡 / 小件）────────────────────────────

/// 大容器（侧板外壳、sheet）圆角：M3E 28 / Apple 同 28（系统 sheet）。
const double kReaderPanelLargeRadius = 28;

/// 内卡圆角：M3E 20 / Apple 14（[ReaderPanelSkin.cardRadius]）。
double readerPanelCardRadius(BuildContext context) =>
    ReaderPanelSkin.of(context).cardRadius;

/// 小件（行内高亮、chip、按钮底）圆角：M3E 12 / Apple 10
/// （[ReaderPanelSkin.smallRadius]）。
double readerPanelSmallRadius(BuildContext context) =>
    ReaderPanelSkin.of(context).smallRadius;

/// 面板内容的左右边距：标题、主色块、页签、卡片与输入框同一条左右缘。
const double kReaderPanelInset = 20;

/// 侧板页头高：侧板 56、底部 sheet 48（2027-01-01 起页头只有一行标题）。
const double kReaderPanelHeaderHeight = 56;
const double kReaderPanelHeaderCompactHeight = 48;

/// 面板主色块 [ReaderPanelHero] 的最小高：导航 / 有声书 / 统计三类面板同一规格，
/// 互相切换时下面的内容不上下跳。大字号下按内容长高。
const double kReaderPanelHeroMinHeight = 150;

/// 列表项最小高：手机 48、桌面 40（约定）。
double readerPanelRowMinHeight(BuildContext context) =>
    isDesktopPlatform ? 40 : 48;

/// 卡片 / 列表错峰进场：把第 [index] 项包进 [FushiStaggeredEntrance]。调用方
/// 在列表外包 [FushiEntranceScope]（否则窗口常开）。
Widget readerPanelStagger(int index, Widget child) =>
    FushiStaggeredEntrance(index: index, child: child);

// ── 页头 ─────────────────────────────────────────────────────────────────

/// 面板页头：`标题 … [动作] [×]`，只有一行。
///
/// 2027-01-01 重设计：不再画 cookie 图标底——旁边的面板切换条已经用同一枚图标标明
/// 当前面板；书名 / 章名这类上下文由下面的 [ReaderPanelHero] 说，页头不重复。
/// [subtitle] 只留给「当前作用域」这种页头独有的状态（漫画设置）。
///
/// 标题 titleLarge（M3E w800 / Apple w700）；Apple 的关闭键是灰色圆底 xmark。
/// [title] 变化时（侧板原地换内容）标题交叉淡入（[AnimatedSwitcher]）。
class ReaderPanelHeader extends StatelessWidget {
  const ReaderPanelHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.onClose,
    this.actions = const <Widget>[],
    this.compact = false,
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onClose;
  final List<Widget> actions;

  /// 底部 sheet 形态（48 高、上边距收窄）。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String? sub = subtitle?.trim();
    final TextStyle? titleStyle = theme.textTheme.titleLarge?.copyWith(
      fontWeight: ReaderPanelSkin.of(context).headerTitleWeight,
      color: fushiNeutralBlockForeground(context),
      height: 1.15,
    );
    final Widget titleBlock = AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
        alignment: AlignmentDirectional.centerStart,
        children: <Widget>[...previous, if (current != null) current],
      ),
      child: Column(
        key: ValueKey<String>('reader_panel_header_$title'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            key: const ValueKey<String>('fushi_side_sheet_title'),
            style: titleStyle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (sub != null && sub.isNotEmpty)
            Text(
              sub,
              key: const ValueKey<String>('fushi_side_sheet_subtitle'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: fushiNeutralSecondaryForeground(context),
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: compact
            ? kReaderPanelHeaderCompactHeight
            : kReaderPanelHeaderHeight,
      ),
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(20, compact ? 0 : 8, 8, 4),
        child: Row(
          children: <Widget>[
            Expanded(child: titleBlock),
            ...actions,
            if (onClose != null)
              Semantics(
                identifier: 'fushi.reader.side_sheet.close',
                // Apple：灰色圆底 xmark（iOS sheet 关闭键）；M3E：标准图标键。
                child: FushiSkinSwitch(
                  material: (BuildContext context) => FushiIconButtonControl(
                    key: const ValueKey<String>('fushi_side_sheet_close'),
                    icon: const FushiIcon(FushiIcons.close),
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    onPressed: onClose,
                  ),
                  apple: (BuildContext context) =>
                      FushiIconButtonControl.filledTonal(
                        key: const ValueKey<String>('fushi_side_sheet_close'),
                        icon: const FushiIcon(FushiIcons.close),
                        iconSize: 18,
                        tooltip: MaterialLocalizations.of(
                          context,
                        ).closeButtonTooltip,
                        onPressed: onClose,
                      ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ── 形状徽标 ───────────────────────────────────────────────────────────────

/// M3E 装饰形状（官方 M3E 形状库 [MaterialShapes]，不自绘）。
enum ReaderBadgeShape {
  /// 圆。
  circle,

  /// 4 瓣饼干（Cookie 4）。
  cookie4,

  /// 9 瓣饼干（Cookie 9，边缘细碎起伏；空状态图标底）。
  cookie9,

  /// 花瓣（Flower，深起伏 8 瓣）。
  flower,
}

/// [shape] 对应的 [ShapeBorder]。
ShapeBorder readerBadgeShapeBorder(ReaderBadgeShape shape) => switch (shape) {
  ReaderBadgeShape.circle => const CircleBorder(),
  ReaderBadgeShape.cookie4 => MaterialShapeBorder(
    shape: MaterialShapes.cookie4Sided,
  ),
  ReaderBadgeShape.cookie9 => MaterialShapeBorder(
    shape: MaterialShapes.cookie9Sided,
  ),
  ReaderBadgeShape.flower => MaterialShapeBorder(shape: MaterialShapes.flower),
};

/// 形状底的图标徽标：M3E 用 [shape] 装饰形状，Apple 一律圆角方块（圆角 = 边长
/// 1/4，SF Symbols 风格的 tinted 底，[ReaderPanelSkin.badgeBorder]）。[color] /
/// [iconColor] 缺省取强调色 / 强调色上的前景。
class ReaderShapeBadge extends StatelessWidget {
  const ReaderShapeBadge({
    super.key,
    required this.icon,
    this.size = 36,
    this.shape = ReaderBadgeShape.cookie4,
    this.color,
    this.iconColor,
    this.iconSize,
  });

  final IconData icon;
  final double size;
  final ReaderBadgeShape shape;
  final Color? color;
  final Color? iconColor;
  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final ShapeBorder border = ReaderPanelSkin.of(
      context,
    ).badgeBorder(shape: readerBadgeShapeBorder(shape), size: size);
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: color ?? roles.accent,
          shape: border,
        ),
        child: Center(
          child: FushiIcon(
            icon,
            size: iconSize ?? size * 0.5,
            color: iconColor ?? roles.onAccent,
          ),
        ),
      ),
    );
  }
}

/// 空状态 / 资源行的图标底：9 瓣饼干形 [ReaderShapeBadge]，底与字形取
/// [ReaderPanelSkin.badgeIconFill] / [ReaderPanelSkin.badgeIconForeground]
/// （M3E primaryContainer；Apple 强调色淡底圆角方 + 强调色字形）。
class ReaderPanelIconBadge extends StatelessWidget {
  const ReaderPanelIconBadge({super.key, required this.icon, this.size = 40});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final ReaderPanelSkin skin = ReaderPanelSkin.of(context);
    return ReaderShapeBadge(
      icon: icon,
      size: size,
      shape: ReaderBadgeShape.cookie9,
      color: skin.badgeIconFill,
      iconColor: skin.badgeIconForeground,
      iconSize: size * 0.52,
    );
  }
}

// ── 页签 ─────────────────────────────────────────────────────────────────

/// 页签的一项。
@immutable
class ReaderPanelTab<T> {
  const ReaderPanelTab({
    required this.value,
    required this.label,
    this.icon,
    this.key,
  });

  final T value;
  final String label;
  final IconData? icon;
  final Key? key;
}

/// 面板分段页签（约定：四类侧板只用这一种）。M3E = 连接式按钮组（选中段弹成
/// 全胶囊、primary 填充）；Apple = 分段控件。撑满可用宽度。
///
/// 按值受控（[selected] / [onChanged]），不持有也不绑定 [TabController]：带横滑
/// 翻页（[TabBarView]）的调用方自己持有控制器，用 [ListenableBuilder] 把
/// `controller.index` 映射成 [selected]，[onChanged] 里 `animateTo`。
///
/// 先按文案分宽铺满整行；连文字都放不下时整排横滚、选中段自动滚进可见区，任何一段
/// 都不截断（Apple / Fushi 的分段控件自己会滚，M3E 连接式按钮组在这里补上）。
class ReaderPanelTabs<T> extends StatefulWidget {
  const ReaderPanelTabs({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onChanged,
    this.padding = const EdgeInsets.fromLTRB(
      kReaderPanelInset,
      4,
      kReaderPanelInset,
      8,
    ),
    this.showIcons,
  });

  final List<ReaderPanelTab<T>> tabs;
  final T selected;
  final ValueChanged<T> onChanged;
  final EdgeInsets padding;

  /// 段内是否带图标；null = 自动（不多于 3 段才带）。
  final bool? showIcons;

  @override
  State<ReaderPanelTabs<T>> createState() => _ReaderPanelTabsState<T>();
}

class _ReaderPanelTabsState<T> extends State<ReaderPanelTabs<T>>
    with StateResourceScope<ReaderPanelTabs<T>> {
  /// 挂在选中段的文字上，用来把它滚进可见区。
  final GlobalKey _selectedLabel = GlobalKey();

  @override
  void initState() {
    super.initState();
    schedulePostFrame((_) => _revealSelected(animate: false));
  }

  @override
  void didUpdateWidget(ReaderPanelTabs<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      schedulePostFrame((_) => _revealSelected(animate: true));
    }
  }

  void _revealSelected({required bool animate}) {
    final BuildContext? label = _selectedLabel.currentContext;
    if (label == null || !label.mounted) return;
    final ScrollableState? scroll = Scrollable.maybeOf(
      label,
      axis: Axis.horizontal,
    );
    final RenderObject? box = label.findRenderObject();
    if (scroll == null || box == null) return;
    unawaited(
      scroll.position.ensureVisible(
        box,
        alignment: 0.5,
        duration: animate
            ? fushiMotionDuration(context, FushiMotion.short)
            : Duration.zero,
        curve: FushiMotion.standard,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<ReaderPanelTab<T>> tabs = widget.tabs;
    if (tabs.length < 2) return const SizedBox.shrink();
    final bool icons = widget.showIcons ?? tabs.length <= 3;
    // [reveal] = 选中段挂上定位键，供外面的横滚区把它滚进可见区；自己会滚的分段只收
    // 纯 Text，不挂。
    Widget labelOf(ReaderPanelTab<T> tab, {required bool reveal}) {
      final Widget text = Text(
        tab.label,
        key: tab.key,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
      if (!reveal || tab.value != widget.selected) return text;
      return KeyedSubtree(key: _selectedLabel, child: text);
    }

    Widget bar({required bool reveal}) => FushiSegmentedButton<T>(
      key: const ValueKey<String>('reader_panel_tabs'),
      expandedInsets: EdgeInsets.zero,
      showSelectedIcon: false,
      segments: <ButtonSegment<T>>[
        for (final ReaderPanelTab<T> tab in tabs)
          ButtonSegment<T>(
            value: tab.value,
            icon: icons && tab.icon != null
                ? FushiIcon(tab.icon!, size: 18)
                : null,
            label: labelOf(tab, reveal: reveal),
          ),
      ],
      selected: <T>{widget.selected},
      onSelectionChanged: (Set<T> values) {
        if (values.isEmpty) return;
        final T next = values.first;
        if (next != widget.selected) widget.onChanged(next);
      },
    );
    return Padding(
      padding: widget.padding,
      // 分段控件的形态按 usesAppleControls 分（与内容层同一判据）：Apple / Fushi 的
      // 分段自己会滚，M3E 连接式按钮组在这里补上横滚。
      child: FushiContentSkinSwitch(
        apple: (_) => bar(reveal: false),
        material: (_) => LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) =>
              HorizontalDragScrollable(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: _FillOrNatural(
                    viewport: constraints.maxWidth,
                    child: bar(reveal: true),
                  ),
                ),
              ),
        ),
      ),
    );
  }
}

/// 横滚区里的一排：放得下就恰好铺满 [viewport]，放不下取 child 的最小固有宽
/// （[FushiSegmentRow] = 文字都不截断的宽）。
class _FillOrNatural extends SingleChildRenderObjectWidget {
  const _FillOrNatural({required this.viewport, required super.child});

  final double viewport;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFillOrNatural(viewport);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderFillOrNatural renderObject,
  ) => renderObject.viewport = viewport;
}

class _RenderFillOrNatural extends RenderProxyBox {
  _RenderFillOrNatural(this._viewport);

  double _viewport;
  set viewport(double value) {
    if (value == _viewport) return;
    _viewport = value;
    markNeedsLayout();
  }

  BoxConstraints _inner(BoxConstraints constraints) {
    final double natural = child!.getMinIntrinsicWidth(double.infinity);
    return constraints.tighten(
      width: _viewport.isFinite ? math.max(_viewport, natural) : natural,
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      child!.getDryLayout(_inner(constraints));

  @override
  void performLayout() {
    child!.layout(_inner(constraints), parentUsesSize: true);
    size = child!.size;
  }
}

/// 与 [TabBarView] 共用一个 [TabController] 的 [ReaderPanelTabs]：选中段跟随控制器
/// （横滑翻页回写），点段 `animateTo`。四类面板的带横滑页签都走这里。
class ReaderPanelControlledTabs extends StatelessWidget {
  const ReaderPanelControlledTabs({
    super.key,
    required this.controller,
    required this.tabs,
    this.padding = const EdgeInsets.fromLTRB(
      kReaderPanelInset,
      4,
      kReaderPanelInset,
      8,
    ),
  });

  final TabController controller;

  /// 第 i 项对应控制器的第 i 页。
  final List<({String label, Key? key})> tabs;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (BuildContext context, _) => ReaderPanelTabs<int>(
      padding: padding,
      selected: controller.index,
      onChanged: controller.animateTo,
      tabs: <ReaderPanelTab<int>>[
        for (final (int i, ({String label, Key? key}) tab) in tabs.indexed)
          ReaderPanelTab<int>(value: i, label: tab.label, key: tab.key),
      ],
    ),
  );
}

// ── 进度 ─────────────────────────────────────────────────────────────────

/// 统一进度表达：M3E 波浪线性进度（全书进度 / 有声书进度）；Apple 4px 细线。
class ReaderPanelProgress extends StatelessWidget {
  const ReaderPanelProgress({
    super.key,
    required this.value,
    this.semanticsLabel,
    this.color,
    this.trackColor,
  });

  /// 0..1；null = 不定态。
  final double? value;
  final String? semanticsLabel;
  final Color? color;

  /// M3E 波浪形态的轨道色；null = secondaryContainer。放在彩色卡面上（如统计面板
  /// 的 tertiaryContainer 阅读位置卡）时须由调用方给一个与卡面拉开对比的轨道，
  /// 否则淡紫轨道融进粉色卡面、只剩一截悬空的波浪。
  final Color? trackColor;

  @override
  Widget build(BuildContext context) {
    return FushiSkinSwitch(
      material: (BuildContext context) {
        if (!isEinkTheme(context)) return _wavy(context);
        final ColorScheme scheme = Theme.of(context).colorScheme;
        return _einkBar(
          fill: scheme.primary,
          track: scheme.surface,
          outline: scheme.outline,
        );
      },
      apple: (BuildContext context) {
        final FushiAppleColors apple = appleColorsOf(context);
        final double? v = value?.clamp(0.0, 1.0);
        return FushiLinearProgressIndicator(
          value: v,
          minHeight: 4,
          color: color ?? apple.accent,
          backgroundColor: apple.tertiaryFill,
          semanticsLabel: semanticsLabel,
          semanticsValue: v == null ? null : '${(v * 100).round()}%',
        );
      },
    );
  }

  /// 墨水屏：空心描边槽 + 实心填充（[color] 覆盖填色）。墨水屏主题的各级描边色都是
  /// 黑，轨道不能拿描边色铺底，否则与填充同色、看不出进度。
  Widget _einkBar({
    required Color fill,
    required Color track,
    required Color outline,
  }) {
    final double? v = value?.clamp(0.0, 1.0);
    return Semantics(
      label: semanticsLabel,
      value: v == null ? null : '${(v * 100).round()}%',
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border.all(color: outline),
          borderRadius: const BorderRadius.all(Radius.circular(3)),
        ),
        child: ClipRRect(
          borderRadius: const BorderRadius.all(Radius.circular(3)),
          child: LinearProgressIndicator(
            value: v,
            minHeight: 6,
            color: color ?? fill,
            backgroundColor: track,
          ),
        ),
      ),
    );
  }

  /// M3E：波浪线性进度。
  Widget _wavy(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final double? v = value?.clamp(0.0, 1.0);
    return FushiWavyLinearProgress(
      value: v,
      color: color ?? scheme.primary,
      trackColor: trackColor ?? scheme.secondaryContainer,
      semanticsLabel: semanticsLabel,
      semanticsValue: v == null ? null : '${(v * 100).round()}%',
    );
  }
}

// ── 主色块 ────────────────────────────────────────────────────────────────

/// 面板主色块：导航 / 有声书 / 统计每个面板**最多一块**，小说、漫画、视频、音乐
/// 共用（2027-01-01 拍板：色块保留但做小，各模块同一规格）。
///
/// 三段自上而下、撑满 [kReaderPanelHeroMinHeight]：
///  1. 首行：可选封面（[cover]，按 [coverAspectRatio] 定宽）+ [headline] + 可选
///     [trailing]（大号百分比 / 计时键）；
///  2. 可选进度（[progress]：[ReaderPanelHeroBar] 或可拖滑条）；
///  3. 可选读数行（[footer]，各项两端对齐，最多三项）。
///
/// 底色走 [ReaderPanelCard] 的 emphasis：M3E 是 primaryContainer，Apple 与墨水屏
/// 不铺彩色（Apple 分组卡面、墨水屏描边）。控件与播放键不放进来，放在色块下面。
class ReaderPanelHero extends StatelessWidget {
  const ReaderPanelHero({
    super.key,
    required this.headline,
    this.cover,
    this.coverAspectRatio = 45 / 64,
    this.trailing,
    this.progress,
    this.footer = const <Widget>[],
    this.onTap,
  });

  /// 封面高；宽由 [coverAspectRatio] 定（书 / 漫画 / 视频竖封面、唱片方封面）。
  static const double coverHeight = 64;

  /// 主文字：一般是 [ReaderPanelHeroTitle]。
  final Widget headline;
  final Widget? cover;
  final double coverAspectRatio;
  final Widget? trailing;
  final Widget? progress;
  final List<Widget> footer;
  final VoidCallback? onTap;

  /// 色块上的主要前景。
  static Color foregroundOf(BuildContext context) =>
      ReaderPanelCard.foregroundFor(context, ReaderPanelCardTone.emphasis);

  /// 色块上的次要前景（副标题、读数行）。
  static Color secondaryOf(BuildContext context) =>
      ReaderPanelSkin.of(context).toneSecondary(foregroundOf(context));

  @override
  Widget build(BuildContext context) {
    final TextStyle? footerStyle = Theme.of(context).textTheme.bodySmall
        ?.copyWith(
          color: secondaryOf(context),
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        );
    return ReaderPanelCard(
      tone: ReaderPanelCardTone.emphasis,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: kReaderPanelHeroMinHeight - 28,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              children: <Widget>[
                if (cover != null) ...<Widget>[
                  ClipRRect(
                    borderRadius: const BorderRadius.all(Radius.circular(8)),
                    child: SizedBox(
                      width: coverHeight * coverAspectRatio,
                      height: coverHeight,
                      child: cover,
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(child: headline),
                if (trailing != null) ...<Widget>[
                  const SizedBox(width: 12),
                  trailing!,
                ],
              ],
            ),
            if (progress != null)
              Padding(padding: const EdgeInsets.only(top: 10), child: progress),
            if (footer.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: DefaultTextStyle.merge(
                  style: footerStyle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      for (final (int i, Widget item)
                          in footer.indexed) ...<Widget>[
                        if (i > 0) const SizedBox(width: 12),
                        Flexible(child: item),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// [ReaderPanelHero] 的两行文字：主标题（默认最多两行）+ 次要说明。
class ReaderPanelHeroTitle extends StatelessWidget {
  const ReaderPanelHeroTitle({
    super.key,
    required this.title,
    this.subtitle,
    this.maxLines = 2,
  });

  final String title;
  final String? subtitle;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final String sub = subtitle?.trim() ?? '';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          title,
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
          style: text.titleSmall?.copyWith(
            color: ReaderPanelHero.foregroundOf(context),
            fontWeight: FontWeight.w700,
            height: 1.35,
          ),
        ),
        if (sub.isNotEmpty)
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.bodySmall?.copyWith(
              color: ReaderPanelHero.secondaryOf(context),
            ),
          ),
      ],
    );
  }
}

/// [ReaderPanelHero] 里的只读进度条：5 高的平直圆头条（色块里不用波浪——高度要与
/// 可拖滑条版对齐）。
class ReaderPanelHeroBar extends StatelessWidget {
  const ReaderPanelHeroBar({
    super.key,
    required this.value,
    this.semanticsLabel,
  });

  /// 0..1。
  final double value;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final Color fg = ReaderPanelHero.foregroundOf(context);
    final double v = value.clamp(0.0, 1.0);
    return FushiSkinSwitch(
      material: (BuildContext context) => Semantics(
        label: semanticsLabel,
        value: '${(v * 100).round()}%',
        child: ClipRRect(
          borderRadius: const BorderRadius.all(Radius.circular(3)),
          child: SizedBox(
            height: 5,
            child: ColoredBox(
              color: fg.withValues(alpha: 0.22),
              child: FractionallySizedBox(
                alignment: AlignmentDirectional.centerStart,
                widthFactor: v,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: fg,
                    borderRadius: const BorderRadius.all(Radius.circular(3)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      apple: (BuildContext context) =>
          ReaderPanelProgress(value: v, semanticsLabel: semanticsLabel),
    );
  }
}

// ── 卡片 ─────────────────────────────────────────────────────────────────

/// 面板卡片（圆角 M3E 20 / Apple 14）。emphasis 在 M3E 下铺 primaryContainer
/// 大色块（不是淡描边），Apple 下仍是分组卡面（iOS 不用彩色卡）。
class ReaderPanelCard extends StatelessWidget {
  const ReaderPanelCard({
    super.key,
    required this.child,
    this.tone = ReaderPanelCardTone.neutral,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
  });

  final Widget child;
  final ReaderPanelCardTone tone;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  /// 该色调下的前景色（卡内文字 / 图标取它）。
  static Color foregroundFor(BuildContext context, ReaderPanelCardTone tone) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return switch (ReaderPanelSkin.of(context).resolveTone(tone)) {
      ReaderPanelCardTone.neutral => FushiRoleColors.of(context).label,
      ReaderPanelCardTone.emphasis => scheme.onPrimaryContainer,
      ReaderPanelCardTone.tertiary => scheme.onTertiaryContainer,
    };
  }

  static Color backgroundFor(BuildContext context, ReaderPanelCardTone tone) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return switch (ReaderPanelSkin.of(context).resolveTone(tone)) {
      ReaderPanelCardTone.neutral => FushiRoleColors.of(context).groupedSurface,
      ReaderPanelCardTone.emphasis => scheme.primaryContainer,
      ReaderPanelCardTone.tertiary => scheme.tertiaryContainer,
    };
  }

  @override
  Widget build(BuildContext context) {
    final double radius = readerPanelCardRadius(context);
    final OutlinedBorder shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(radius)),
      side: isEinkTheme(context)
          ? BorderSide(color: Theme.of(context).colorScheme.outline)
          : BorderSide.none,
    );
    final Widget card = Material(
      color: backgroundFor(context, tone),
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: padding,
          child: DefaultTextStyle.merge(
            style: TextStyle(color: foregroundFor(context, tone)),
            child: IconTheme.merge(
              data: IconThemeData(color: foregroundFor(context, tone)),
              child: child,
            ),
          ),
        ),
      ),
    );
    if (onTap == null) return card;
    return FushiPressScale(child: card);
  }
}

/// 引文卡（收藏 / 书签 / 搜索结果 / 句子共用）：左侧直色条 + 可选上标（章名 /
/// 页码 / 时间）+ 正文（可带搜索命中高亮）+ 次要信息行 + 右下动作。
///
/// [current] = 当前项（[ReaderPanelSkin.quoteCurrentFill] 底 + 色条加粗）。
/// [highlight] 给出 [text] 里的命中区间时正文按 [readerHighlightSpans] 高亮。
/// 整卡可点（[onTap]）带按压回弹；在 FushiFocusRoot 下登记成可激活焦点目标
/// （[focusIdPrefix]），否则由 [InkWell] 自己聚焦。墨水屏加描边。
///
/// 色条用 [Stack] 里上下贴边的 [PositionedDirectional] 画（随卡高伸缩），不用
/// [IntrinsicHeight]：[actions] 里的按钮 / Tooltip / 尺寸动画子树不一定支持固有尺寸
/// 查询。
class ReaderQuoteCard extends StatelessWidget {
  const ReaderQuoteCard({
    super.key,
    required this.text,
    this.highlight,
    this.overline,
    this.note,
    this.meta,
    this.actions = const <Widget>[],
    this.onTap,
    this.railColor,
    this.current = false,
    this.maxLines = 4,
    this.textKey,
    this.focusIdPrefix = 'reader-quote-card',
  });

  final String text;

  /// [text] 里的搜索命中区间（越界 / 空区间不高亮）。
  final TextRange? highlight;

  /// 正文上方的小字上标（章名 / 页码 / 时间戳）。
  final String? overline;

  /// 正文下方用户自己写的备注，全文显示（不截断）。
  final String? note;
  final String? meta;

  /// 次要信息行右侧的动作（播放 / 复制 / 删除……）。
  final List<Widget> actions;
  final VoidCallback? onTap;

  /// 色条颜色；null = 强调色。
  final Color? railColor;
  final bool current;
  final int? maxLines;

  /// 正文 [Text] 的 key（测试 / 焦点定位）。
  final Key? textKey;

  /// FushiFocusRoot 下登记焦点目标用的 id 前缀。
  final String focusIdPrefix;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ReaderPanelSkin skin = ReaderPanelSkin.of(context);
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final bool eink = isEinkTheme(context);
    final Color bg = current ? skin.quoteCurrentFill : roles.groupedSurface;
    final Color fg = current ? skin.quoteCurrentForeground : roles.label;
    final Color rail = railColor ?? roles.accent;
    final String? over = overline?.trim();
    final String? noteText = note?.trim();
    final String? m = meta?.trim();
    final bool hasMeta = m != null && m.isNotEmpty;
    final TextStyle? bodyStyle = theme.textTheme.bodyMedium?.copyWith(
      color: fg,
      height: 1.5,
    );
    final TextRange? hit = highlight;
    final Widget body = hit == null
        ? Text(
            text,
            key: textKey,
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
            style: bodyStyle,
          )
        : Text.rich(
            readerHighlightSpans(
              context,
              text: text,
              start: hit.start,
              end: hit.end,
            ),
            key: textKey,
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
            style: bodyStyle,
          );
    final Widget column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (over != null && over.isNotEmpty) ...<Widget>[
          Text(
            over,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: current ? fg : roles.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
        ],
        body,
        if (noteText != null && noteText.isNotEmpty) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            noteText,
            style: theme.textTheme.bodySmall?.copyWith(
              color: fg.withValues(alpha: 0.8),
              height: 1.5,
            ),
          ),
        ],
        if (hasMeta || actions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    m ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: fg.withValues(alpha: 0.7),
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ),
                ...actions,
              ],
            ),
          ),
      ],
    );
    final double railWidth = current ? 6 : 4;
    final Widget content = Stack(
      children: <Widget>[
        Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            railWidth + 12,
            2,
            0,
            actions.isEmpty ? 2 : 0,
          ),
          child: column,
        ),
        PositionedDirectional(
          key: const ValueKey<String>('reader_quote_card_rail'),
          start: 0,
          top: 0,
          bottom: 0,
          child: AnimatedContainer(
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.standard,
            width: railWidth,
            decoration: ShapeDecoration(
              color: rail,
              shape: const StadiumBorder(),
            ),
          ),
        ),
      ],
    );
    final bool focusRoot = FushiFocusRoot.maybeControllerOf(context) != null;
    final Widget card = Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(skin.quoteRadius)),
        side: eink
            ? BorderSide(color: theme.colorScheme.outline)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        // FushiFocusRoot 下由登记的焦点目标做唯一停靠点，否则 InkWell 自己可聚焦。
        canRequestFocus: !focusRoot,
        splashFactory: skin.splashFactory,
        highlightColor: skin.highlightColor,
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            10,
            10,
            actions.isEmpty ? 8 : 2,
            actions.isEmpty ? 10 : 2,
          ),
          child: content,
        ),
      ),
    );
    final Widget pressable = Semantics(
      selected: current,
      child: FushiPressScale(enabled: onTap != null, child: card),
    );
    if (onTap == null || !focusRoot) return pressable;
    return FushiActivatableFocusTarget(
      focusIdPrefix: focusIdPrefix,
      onTap: onTap!,
      child: pressable,
    );
  }
}

/// 把 [text] 里 [start, end) 的命中段做成高亮 span（[ReaderPanelSkin.highlightHit]：
/// M3E tertiaryContainer 底 + 加粗；Apple 强调色 22% 底 + 加粗）。空区间不高亮，
/// 越界按文本长度截断。
TextSpan readerHighlightSpans(
  BuildContext context, {
  required String text,
  required int start,
  required int end,
}) {
  final int s = start.clamp(0, text.length);
  final int e = end.clamp(s, text.length);
  if (s == e) return TextSpan(text: text);
  final TextStyle hit = ReaderPanelSkin.of(context).highlightHit;
  return TextSpan(
    children: <InlineSpan>[
      TextSpan(text: text.substring(0, s)),
      TextSpan(text: text.substring(s, e), style: hit),
      TextSpan(text: text.substring(e)),
    ],
  );
}

/// 列表行（章节 / 句子 / 资源）：最小高 48 / 40，当前项 = secondaryContainer
/// 胶囊底 + 前置图标（约定「当前项高亮统一」）。
class ReaderPanelListItem extends StatelessWidget {
  const ReaderPanelListItem({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.leadingIcon,
    this.currentIcon = FushiIcons.play,
    this.current = false,
    this.onTap,
    this.titleMaxLines = 2,
    this.indent = 0,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final IconData? leadingIcon;

  /// 当前项的前置图标（非当前项不画，标题对齐留同宽空位时用 [leadingIcon]）。
  final IconData currentIcon;
  final bool current;
  final VoidCallback? onTap;
  final int titleMaxLines;
  final double indent;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ReaderPanelSkin skin = ReaderPanelSkin.of(context);
    final Color currentBg = skin.listCurrentFill;
    final Color fg = current
        ? skin.listCurrentForeground
        : FushiRoleColors.of(context).label;
    final Color secondary = current
        ? fg.withValues(alpha: 0.78)
        : fushiNeutralSecondaryForeground(context);
    final IconData? icon = current ? currentIcon : leadingIcon;
    final String? sub = subtitle?.trim();
    // 当前项高亮底色补间过渡（当前章 / 当前句切换时不是硬切）；减弱动态与墨水屏
    // 下时长归零。
    return Semantics(
      selected: current,
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(
          end: current ? currentBg : currentBg.withValues(alpha: 0),
        ),
        duration: fushiMotionDuration(context, FushiMotion.medium),
        curve: FushiMotion.standard,
        builder: (BuildContext context, Color? bg, Widget? child) => Material(
          color: bg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(
              Radius.circular(readerPanelSmallRadius(context) + 4),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: readerPanelRowMinHeight(context),
              ),
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(12 + indent, 8, 12, 8),
                child: Row(
                  children: <Widget>[
                    if (icon != null) ...<Widget>[
                      FushiIcon(icon, size: 20, color: fg),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            title,
                            maxLines: titleMaxLines,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              color: fg,
                              fontWeight: current
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                            ),
                          ),
                          if (sub != null && sub.isNotEmpty)
                            Text(
                              sub,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: secondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (trailing != null) ...<Widget>[
                      const SizedBox(width: 8),
                      DefaultTextStyle.merge(
                        style: TextStyle(color: secondary),
                        child: trailing!,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── 指标 / 空状态 / 分组标题 ─────────────────────────────────────────────

/// Display 级大数字指标（百分比 / 时间）：M3E displaySmall w700 + 小号单位；
/// Apple largeTitle 粗体（同字阶族）。
class ReaderStatNumber extends StatelessWidget {
  const ReaderStatNumber({
    super.key,
    required this.value,
    this.unit,
    this.label,
    this.color,
    this.large = true,
  });

  final String value;
  final String? unit;
  final String? label;
  final Color? color;

  /// false = headlineMedium（并排的次要指标）。
  final bool large;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color fg =
        color ??
        DefaultTextStyle.of(context).style.color ??
        theme.colorScheme.onSurface;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        FushiStatFigure(
          unit == null || unit!.isEmpty ? value : '$value ${unit!}',
          color: fg,
          unitColor: fg.withValues(alpha: 0.8),
          style: large
              ? theme.textTheme.displaySmall
              : theme.textTheme.headlineMedium,
        ),
        if (label != null && label!.isNotEmpty) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            label!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: fg.withValues(alpha: 0.75),
            ),
          ),
        ],
      ],
    );
  }
}

/// 空状态（图标 + 一句话 + 可选按钮）。
class ReaderPanelEmpty extends StatelessWidget {
  const ReaderPanelEmpty({
    super.key,
    required this.icon,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ReaderPanelIconBadge(icon: icon, size: 56),
          const SizedBox(height: 16),
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: fushiNeutralSecondaryForeground(context),
            ),
          ),
          if (actionLabel != null && onAction != null) ...<Widget>[
            const SizedBox(height: 16),
            FushiFilledButton.tonal(
              onPressed: onAction,
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}

/// 面板内分组小标题（M3E：primary labelLarge w700；Apple：13 号 secondaryLabel
/// 大写感灰字——取 labelMedium）。右侧 [trailing]（计数 / 查询词等补充）默认
/// labelMedium 三级标签色、等宽数字。
class ReaderPanelSectionLabel extends StatelessWidget {
  const ReaderPanelSectionLabel(
    this.label, {
    super.key,
    this.padding = const EdgeInsets.fromLTRB(4, 16, 4, 8),
    this.trailing,
  });

  final String label;
  final EdgeInsets padding;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final ReaderPanelSkin skin = ReaderPanelSkin.of(context);
    final TextStyle? style = skin.sectionLabelStyle?.copyWith(
      fontWeight: skin.sectionLabelWeight,
    );
    return Padding(
      padding: padding,
      child: Row(
        children: <Widget>[
          Expanded(child: Text(label, style: style)),
          if (trailing != null)
            DefaultTextStyle.merge(
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: FushiRoleColors.of(context).tertiaryLabel,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
              child: trailing!,
            ),
        ],
      ),
    );
  }
}
