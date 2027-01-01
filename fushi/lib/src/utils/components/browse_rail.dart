/// 「浏览」页三个页签共用的左栏：**一份条目，三种画法**（2026-12-25 重设计，
/// `docs/specs/2026-12-25-browse-redesign.md`）。
///
/// 用法：页面把自己这一栏的内容写成 [BrowseRailSection] / [BrowseRailItem]（纯数据，
/// 选中态的真相在页面），交给 [BrowseRailScaffold] 连同正文一起画：
///
/// ```dart
/// BrowseRailScaffold(
///   focusIdPrefix: 'browse-sources-rail',
///   sections: <BrowseRailSection>[
///     BrowseRailSection(id: 'section', items: <BrowseRailItem>[
///       BrowseRailItem(
///         id: 'installed', title: '已装来源', icon: FushiIcons.extension,
///         count: 9, selected: true, onSelect: () {},
///       ),
///     ]),
///   ],
///   child: 正文,
/// )
/// ```
///
/// - 宽（内容区 ≥ [kBrowseRailBreakpoint]）：左侧一条 [kBrowseRailWidth] 宽的栏，独立
///   滚动，不驱动页头收放；
/// - 窄：正文上方一行横滑 chip（浮动工具区的一层，随页头一起收放）；
/// - Apple 设计系统（宽窄一样）：正文上方一条系统分段，[BrowseRailSection.independent]
///   的分组是旁边的 pull-down。
///
/// 正文不用管左栏在哪：顶部照常按 `FushiFloatingChromeInset` 让位、左右照常按
/// `spacing.page` 留页边，三种画法下都对得齐。宽窄切换不重挂正文。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/nav_shape.dart'
    show kNavRailFallbackShapes;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_page_masthead.dart'
    show FushiAppleSectionSegments;
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_popup_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show FushiAdjustableSegmented;
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 内容区至少这么宽才画成左栏，否则画成正文上方的 chip。
const double kBrowseRailBreakpoint = 840;

/// 左栏的宽；与正文卡片左缘之间留 [kBrowseRailGap]。
const double kBrowseRailWidth = 252;
const double kBrowseRailGap = 36;

/// 条目行尾的动作：文字（「重试」）或图标（置顶），二选一。
///
/// 左栏里每个条目都画自己的动作；chip / Apple 分段里位置不够，只画**选中项**的动作，
/// 排在那一行的末尾。
@immutable
class BrowseRailItemAction {
  const BrowseRailItemAction.text({
    required String this.label,
    required this.onTap,
  }) : icon = null,
       tooltip = label;

  const BrowseRailItemAction.icon({
    required IconData this.icon,
    required this.tooltip,
    required this.onTap,
  }) : label = null;

  final String? label;
  final IconData? icon;
  final String tooltip;
  final VoidCallback onTap;
}

/// 左栏的一个条目。
@immutable
class BrowseRailItem {
  const BrowseRailItem({
    required this.id,
    required this.title,
    required this.onSelect,
    this.selected = false,
    this.icon,
    this.glyph,
    this.image,
    this.imageIsCover = false,
    this.shortTitle,
    this.subtitle,
    this.count,
    this.compactCount,
    this.action,
    this.emphasized = false,
  }) : assert(icon == null || glyph == null);

  /// 本栏内唯一、稳定的身份（widget key 与焦点停靠点都从它派生）。
  final String id;
  final String title;

  /// 点按 / Enter。选中项再点也会回调（来源再点一次刷新、筛选再点一次取消都由
  /// 页面决定）。
  final VoidCallback onSelect;
  final bool selected;

  /// 行首标记：图标，或来源名的一两个字（[glyph]），或来源自己的图标（[image]，优先，
  /// 组件负责裁成形状）；都为 null 时不画标记。
  final IconData? icon;
  final String? glyph;
  final Widget? image;

  /// [image] 是内容封面（媒体库封面）而不是来源图标：标记画成小圆角方块，封面
  /// 不被多边形切掉角，也不跟选中态换底色。
  final bool imageIsCover;

  /// chip / 分段里用的短名（「热门」）；null = [title]。
  final String? shortTitle;

  /// 第二行小字（「每日放送 + 热门」「连接超时」）；只在左栏里画。
  final String? subtitle;

  /// 行尾计数；null 不画，0 照画。
  final int? count;

  /// 只在窄屏 chip / 分段里画的计数（左栏里这个数已经写在 [subtitle] 里）。
  final int? compactCount;

  final BrowseRailItemAction? action;

  /// 不是筛选项而是一个入口（「添加来源」）：标题用强调色。
  final bool emphasized;

  String get compactTitle => shortTitle ?? title;
}

/// 左栏的一组条目。
@immutable
class BrowseRailSection {
  const BrowseRailSection({
    required this.id,
    required this.items,
    this.title,
    this.independent = false,
  });

  final String id;
  final List<BrowseRailItem> items;

  /// 分组小标题（「状态」「类型」「已固定」）；chip 行里不画，组间只留分隔。
  final String? title;

  /// 与其它分组是**各自独立**的一个筛选维度（下载的「类型」对「状态」）。只影响
  /// Apple 形态：非独立的分组并成一条分段，独立的分组各是一个 pull-down。
  final bool independent;
}

/// 窄屏上的画法。
enum BrowseRailCompactStyle {
  /// 胶囊 chip：文字 + 计数（在线源、下载）。
  chip,

  /// 标记在上、名字在下的小方块（发现的来源）。
  glyph,
}

/// 左栏 + 正文。见库注释。
///
/// @design dual
/// Fushi：实色条目 / chip，M3E 多边形标记；墨水屏：黑白描边、选中反色、无动效；
/// Apple：系统分段 + pull-down（[FushiAppleSectionSegments] /
/// [FushiApplePopUpButtonFace]）。
class BrowseRailScaffold extends StatefulWidget {
  const BrowseRailScaffold({
    required this.sections,
    required this.child,
    required this.focusIdPrefix,
    this.compactStyle = BrowseRailCompactStyle.chip,
    this.headerBuilder,
    super.key,
  });

  /// 一个条目都没有时整栏不画（「发现 › 视频」），正文占满。
  final List<BrowseRailSection> sections;
  final Widget child;

  /// 条目焦点停靠点 / key 的前缀：`<前缀>-<条目 id>`。
  final String focusIdPrefix;
  final BrowseRailCompactStyle compactStyle;

  /// 页面自己的头部（搜索框），`rail` = 此刻左栏是否画着。画左栏时它落在正文里的
  /// [BrowseRailHeaderSlot]、随内容滚；没有左栏时画在工具区里 chip 条 / 分段的上方。
  /// 两处是同一个 element：拖窗口跨过断点不会重挂，输入中不丢焦点。
  ///
  /// 正文必须放一个 [BrowseRailHeaderSlot]，否则宽屏上没有地方画它。
  final Widget Function(BuildContext context, {required bool rail})?
  headerBuilder;

  @override
  State<BrowseRailScaffold> createState() => _BrowseRailScaffoldState();
}

class _BrowseRailScaffoldState extends State<BrowseRailScaffold> {
  /// 不在浮动工具区作用域里（独立管理页）时自备一份恒显示的，chip 行照样叠放让位。
  FushiFloatingChromeController? _ownChrome;

  final GlobalKey _headerKey = GlobalKey();

  @override
  void dispose() {
    _ownChrome?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final List<BrowseRailSection> sections = <BrowseRailSection>[
      for (final BrowseRailSection section in widget.sections)
        if (section.items.isNotEmpty) section,
    ];
    final bool scoped = FushiFloatingChromeScope.maybeOf(context) != null;
    final Widget body = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool apple = isGlassDesign(context);
        final bool rail =
            !apple &&
            sections.isNotEmpty &&
            constraints.maxWidth >= kBrowseRailBreakpoint;
        final double page = FushiDesignTokens.of(context).spacing.page;
        final Widget strip = sections.isEmpty || rail
            ? const SizedBox.shrink()
            : apple
            ? _AppleRailBar(
                sections: sections,
                focusIdPrefix: widget.focusIdPrefix,
              )
            : _RailStrip(
                sections: sections,
                focusIdPrefix: widget.focusIdPrefix,
                style: widget.compactStyle,
              );
        final Widget? header = switch (widget.headerBuilder) {
          null => null,
          final Widget Function(BuildContext, {required bool rail}) build =>
            KeyedSubtree(
              key: _headerKey,
              child: build(context, rail: rail),
            ),
        };
        // 树形恒定：宽窄切换只改正文的左边距与左栏这一个兄弟节点。
        return FushiFloatingChromeOverlay(
          opaqueChrome: true,
          chrome: header == null || rail
              ? strip
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Padding(
                      padding: EdgeInsets.fromLTRB(page, 4, page, 12),
                      child: header,
                    ),
                    strip,
                  ],
                ),
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: Padding(
                  padding: EdgeInsetsDirectional.only(
                    // 正文自带一份页边，间隙里扣掉它。
                    start: rail ? kBrowseRailWidth + kBrowseRailGap : 0,
                  ),
                  child: _RailHeaderScope(
                    header: rail ? header : null,
                    child: widget.child,
                  ),
                ),
              ),
              if (rail)
                PositionedDirectional(
                  start: page,
                  top: 0,
                  bottom: 0,
                  width: kBrowseRailWidth,
                  child: _RailColumn(
                    sections: sections,
                    focusIdPrefix: widget.focusIdPrefix,
                  ),
                ),
            ],
          ),
        );
      },
    );
    if (scoped) return body;
    return FushiFloatingChromeScope(
      controller: _ownChrome ??= FushiFloatingChromeController(),
      child: body,
    );
  }
}

class _RailHeaderScope extends InheritedWidget {
  const _RailHeaderScope({required this.header, required super.child});

  final Widget? header;

  @override
  bool updateShouldNotify(_RailHeaderScope oldWidget) =>
      oldWidget.header != header;
}

/// 正文里画 [BrowseRailScaffold.headerBuilder] 的位置；头部此刻画在工具区里（窄屏 /
/// Apple）时不占位。
///
/// 与设计系统无关的纯占位。
class BrowseRailHeaderSlot extends StatelessWidget {
  const BrowseRailHeaderSlot({this.padding = EdgeInsets.zero, super.key});

  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final Widget? header = context
        .dependOnInheritedWidgetOfExactType<_RailHeaderScope>()
        ?.header;
    if (header == null) return const SizedBox.shrink();
    return Padding(padding: padding, child: header);
  }
}

// ───────────── 宽：左栏 ─────────────

class _RailColumn extends StatelessWidget {
  const _RailColumn({required this.sections, required this.focusIdPrefix});

  final List<BrowseRailSection> sections;
  final String focusIdPrefix;

  @override
  Widget build(BuildContext context) {
    final List<Widget> children = <Widget>[];
    int index = 0;
    for (final BrowseRailSection section in sections) {
      final String? title = section.title;
      if (title != null) {
        children.add(
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              12,
              children.isEmpty ? 4 : 16,
              12,
              4,
            ),
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.labelMedium.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        );
      } else if (children.isNotEmpty) {
        children.add(const SizedBox(height: 16));
      }
      for (final BrowseRailItem item in section.items) {
        children.add(
          FushiStaggeredEntrance(
            key: ValueKey<String>('entrance-${item.id}'),
            index: index,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: _RailRow(
                item: item,
                shapeIndex: index,
                focusIdPrefix: focusIdPrefix,
              ),
            ),
          ),
        );
        index++;
      }
    }
    // 左栏自己滚，不算主滚动区：它的通知不许收放页头。
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (_) => true,
      child: NotificationListener<ScrollNotification>(
        onNotification: (_) => true,
        child: FushiFloatingChromeVisiblePadding(
          child: FocusTraversalGroup(
            child: FushiEntranceScope(
              child: SingleChildScrollView(
                key: ValueKey<String>('$focusIdPrefix-column'),
                primary: false,
                padding: EdgeInsets.only(
                  top: 8,
                  bottom: 24 + MediaQuery.paddingOf(context).bottom,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一个条目的可点面：语义、焦点登记、墨水、按压缩放都在这里，左栏行与 chip 共用。
class _RailTap extends StatefulWidget {
  const _RailTap({
    required this.item,
    required this.focusIdPrefix,
    required this.shape,
    required this.child,
  });

  final BrowseRailItem item;
  final String focusIdPrefix;
  final ShapeBorder shape;
  final Widget child;

  @override
  State<_RailTap> createState() => _RailTapState();
}

class _RailTapState extends State<_RailTap> {
  final FocusNode _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final BrowseRailItem item = widget.item;
    final String id = '${widget.focusIdPrefix}-${item.id}';
    final int? count = item.count;
    return Semantics(
      container: true,
      button: true,
      selected: item.selected,
      label: <String>[
        item.title,
        if (item.subtitle != null) item.subtitle!,
        if (count != null) '$count',
      ].join(', '),
      excludeSemantics: true,
      onTap: item.onSelect,
      child: FushiFocusRegistration(
        id: FushiFocusId(id),
        focusNode: _focus,
        child: FushiPressScale(
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: ValueKey<String>(id),
              focusNode: _focus,
              customBorder: widget.shape,
              onTap: item.onSelect,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

/// 条目此刻的底 / 字色（Fushi 与墨水屏）。
({Color fill, Color ink, Color sub, BorderSide side}) _railColors(
  BuildContext context,
  BrowseRailItem item, {
  required bool chip,
}) {
  final ColorScheme scheme = Theme.of(context).colorScheme;
  if (isEinkTheme(context)) {
    final Color ink = item.selected ? scheme.surface : scheme.onSurface;
    return (
      fill: item.selected ? scheme.onSurface : scheme.surface,
      ink: ink,
      sub: ink,
      side: chip ? BorderSide(color: scheme.onSurface) : BorderSide.none,
    );
  }
  if (item.selected) {
    return (
      fill: chip ? scheme.primary : scheme.primaryContainer,
      ink: chip ? scheme.onPrimary : scheme.onPrimaryContainer,
      sub: chip
          ? scheme.onPrimary
          : scheme.onPrimaryContainer.withValues(alpha: 0.8),
      side: BorderSide.none,
    );
  }
  return (
    fill: chip
        ? scheme.surfaceContainerHigh
        : scheme.surfaceContainerHigh.withValues(alpha: 0),
    ink: item.emphasized ? scheme.primary : scheme.onSurface,
    sub: scheme.onSurfaceVariant,
    side: BorderSide.none,
  );
}

/// 行首标记：M3E 多边形里的图标 / 单字 / 来源图标；相邻条目形状不同。
class _RailMark extends StatelessWidget {
  const _RailMark({
    required this.item,
    required this.shapeIndex,
    required this.extent,
  });

  final BrowseRailItem item;
  final int shapeIndex;
  final double extent;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final Color ink = eink
        ? (item.selected ? scheme.surface : scheme.onSurface)
        : item.selected
        ? scheme.onPrimary
        : item.emphasized
        ? scheme.primary
        : scheme.onSurfaceVariant;
    final BorderSide side = eink ? BorderSide(color: ink) : BorderSide.none;
    final ShapeBorder shape = item.imageIsCover
        ? RoundedRectangleBorder(
            borderRadius: FushiM3eShape.smallRadius,
            side: side,
          )
        : MaterialShapeBorder(
            shape:
                kNavRailFallbackShapes[shapeIndex %
                    kNavRailFallbackShapes.length],
            side: side,
          );
    final String? glyph = item.glyph;
    final Widget? image = item.image;
    return AnimatedContainer(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      width: extent,
      height: extent,
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        color: eink
            ? Colors.transparent
            : item.selected
            ? scheme.primary
            : scheme.surfaceContainerHighest,
        shape: shape,
      ),
      child: image != null
          ? ClipPath(
              clipper: ShapeBorderClipper(shape: shape),
              child: SizedBox.square(dimension: extent, child: image),
            )
          : glyph != null
          ? Text(
              glyph,
              maxLines: 1,
              textScaler: TextScaler.noScaling,
              style: context.fushiType.titleSmall.copyWith(
                height: 1,
                fontWeight: FontWeight.w700,
                color: ink,
              ),
            )
          : FushiIcon(item.icon, size: extent * 0.52, color: ink),
    );
  }
}

bool _hasMark(BrowseRailItem item) =>
    item.icon != null || item.glyph != null || item.image != null;

/// 行尾动作按钮。[ink] 是所在底色上的字色。
Widget _railAction(
  BuildContext context,
  BrowseRailItem item, {
  required String focusIdPrefix,
  Color? ink,
}) {
  final BrowseRailItemAction action = item.action!;
  final Key key = ValueKey<String>('$focusIdPrefix-${item.id}-action');
  final String? label = action.label;
  if (label == null) {
    return FushiIconButton(
      key: key,
      icon: action.icon!,
      tooltip: action.tooltip,
      size: 18,
      enabledColor: ink,
      onTap: action.onTap,
    );
  }
  return FushiTextButton(
    key: key,
    onPressed: action.onTap,
    style: ink == null ? null : TextButton.styleFrom(foregroundColor: ink),
    child: Text(label),
  );
}

/// 左栏的一行。
class _RailRow extends StatelessWidget {
  const _RailRow({
    required this.item,
    required this.shapeIndex,
    required this.focusIdPrefix,
  });

  static const double _height = 56;

  final BrowseRailItem item;
  final int shapeIndex;
  final String focusIdPrefix;

  @override
  Widget build(BuildContext context) {
    final ({Color fill, Color ink, Color sub, BorderSide side}) colors =
        _railColors(context, item, chip: false);
    final RoundedRectangleBorder shape = RoundedRectangleBorder(
      borderRadius: FushiM3eShape.cardRadius,
      side: colors.side,
    );
    final String? subtitle = item.subtitle;
    final int? count = item.count;
    final bool action = item.action != null;
    return AnimatedContainer(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      decoration: ShapeDecoration(color: colors.fill, shape: shape),
      child: Row(
        children: <Widget>[
          Expanded(
            child: _RailTap(
              item: item,
              focusIdPrefix: focusIdPrefix,
              shape: shape,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _height),
                child: Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(
                    12,
                    10,
                    action ? 4 : 14,
                    10,
                  ),
                  child: Row(
                    spacing: 12,
                    children: <Widget>[
                      if (_hasMark(item))
                        _RailMark(
                          item: item,
                          shapeIndex: shapeIndex,
                          extent: 36,
                        ),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.fushiType.labelLarge.copyWith(
                                fontWeight: FontWeight.w600,
                                color: colors.ink,
                              ),
                            ),
                            if (subtitle != null)
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.fushiType.bodySmall.copyWith(
                                  color: colors.sub,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (count != null)
                        Text(
                          '$count',
                          maxLines: 1,
                          style: context.fushiType.labelLarge.tabular.copyWith(
                            color: colors.sub,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (action)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 4),
              child: _railAction(
                context,
                item,
                focusIdPrefix: focusIdPrefix,
                ink: item.selected || isEinkTheme(context) ? colors.ink : null,
              ),
            ),
        ],
      ),
    );
  }
}

// ───────────── 窄：横滑 chip ─────────────

BrowseRailItem? _selectedWithAction(List<BrowseRailSection> sections) {
  for (final BrowseRailSection section in sections) {
    for (final BrowseRailItem item in section.items) {
      if (item.selected && item.action != null) return item;
    }
  }
  return null;
}

class _RailStrip extends StatefulWidget {
  const _RailStrip({
    required this.sections,
    required this.focusIdPrefix,
    required this.style,
  });

  final List<BrowseRailSection> sections;
  final String focusIdPrefix;
  final BrowseRailCompactStyle style;

  @override
  State<_RailStrip> createState() => _RailStripState();
}

class _RailStripState extends State<_RailStrip>
    with StateResourceScope<_RailStrip> {
  final ScrollController _scroll = ScrollController();
  final Map<String, GlobalKey> _keys = <String, GlobalKey>{};

  static Set<String> _selectedOf(_RailStrip widget) => <String>{
    for (final BrowseRailSection section in widget.sections)
      for (final BrowseRailItem item in section.items)
        if (item.selected) item.id,
  };

  @override
  void initState() {
    super.initState();
    _reveal(_selectedOf(widget), animate: false);
  }

  @override
  void didUpdateWidget(_RailStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    _reveal(
      _selectedOf(widget).difference(_selectedOf(oldWidget)),
      animate: true,
    );
  }

  /// 新选中的 chip 滚进视野。只动本行自己的滚动位置：`Scrollable.ensureVisible`
  /// 会一路带动外层的页签翻页。
  void _reveal(Set<String> ids, {required bool animate}) {
    if (ids.isEmpty) return;
    schedulePostFrame((_) {
      if (!_scroll.hasClients) return;
      final RenderObject? target = _keys[ids.first]?.currentContext
          ?.findRenderObject();
      if (target == null || !target.attached) return;
      _scroll.position.ensureVisible(
        target,
        alignment: 0.5,
        duration: animate
            ? fushiMotionDuration(context, FushiMotion.medium)
            : Duration.zero,
        curve: FushiMotion.standard,
      );
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double page = FushiDesignTokens.of(context).spacing.page;
    final bool glyph = widget.style == BrowseRailCompactStyle.glyph;
    final List<Widget> children = <Widget>[];
    int index = 0;
    for (final BrowseRailSection section in widget.sections) {
      if (children.isNotEmpty) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: SizedBox(
              width: 1,
              height: 20,
              child: ColoredBox(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
          ),
        );
      }
      for (final BrowseRailItem item in section.items) {
        children.add(
          KeyedSubtree(
            key: _keys.putIfAbsent(item.id, GlobalKey.new),
            child: FushiStaggeredEntrance(
              index: index,
              child: glyph
                  ? _GlyphChip(
                      item: item,
                      shapeIndex: index,
                      focusIdPrefix: widget.focusIdPrefix,
                    )
                  : _TextChip(item: item, focusIdPrefix: widget.focusIdPrefix),
            ),
          ),
        );
        index++;
      }
    }
    final BrowseRailItem? action = _selectedWithAction(widget.sections);
    if (action != null) {
      children.add(
        _railAction(context, action, focusIdPrefix: widget.focusIdPrefix),
      );
    }
    return FocusTraversalGroup(
      child: FushiEntranceScope(
        child: HorizontalDragScrollable(
          child: SingleChildScrollView(
            key: ValueKey<String>('${widget.focusIdPrefix}-strip'),
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            primary: false,
            padding: EdgeInsets.symmetric(horizontal: page),
            child: Row(
              crossAxisAlignment: glyph
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              spacing: glyph ? 4 : 8,
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}

/// 胶囊 chip（高 40，命中区上下补到 48）。
class _TextChip extends StatelessWidget {
  const _TextChip({required this.item, required this.focusIdPrefix});

  final BrowseRailItem item;
  final String focusIdPrefix;

  @override
  Widget build(BuildContext context) {
    final ({Color fill, Color ink, Color sub, BorderSide side}) colors =
        _railColors(context, item, chip: true);
    final int? count = item.count ?? item.compactCount;
    final TextStyle style = context.fushiType.labelLarge.copyWith(
      fontWeight: FontWeight.w600,
      color: colors.ink,
    );
    return _RailTap(
      item: item,
      focusIdPrefix: focusIdPrefix,
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: AnimatedContainer(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: ShapeDecoration(
            color: colors.fill,
            shape: StadiumBorder(side: colors.side),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: <Widget>[
              if (item.emphasized && item.icon != null)
                FushiIcon(item.icon, size: 18, color: colors.ink),
              Text(item.compactTitle, maxLines: 1, style: style),
              if (count != null)
                Text(
                  '$count',
                  maxLines: 1,
                  style: style.tabular.copyWith(color: colors.sub),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 标记在上、名字在下的方块（发现的来源）。
class _GlyphChip extends StatelessWidget {
  const _GlyphChip({
    required this.item,
    required this.shapeIndex,
    required this.focusIdPrefix,
  });

  final BrowseRailItem item;
  final int shapeIndex;
  final String focusIdPrefix;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return _RailTap(
      item: item,
      focusIdPrefix: focusIdPrefix,
      shape: const RoundedRectangleBorder(
        borderRadius: FushiM3eShape.cardRadius,
      ),
      child: SizedBox(
        width: 72,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: <Widget>[
              if (_hasMark(item))
                DecoratedBox(
                  // 墨水屏选中：标记反色（黑底白字），不靠深浅。
                  decoration: ShapeDecoration(
                    color: isEinkTheme(context) && item.selected
                        ? scheme.onSurface
                        : Colors.transparent,
                    shape: MaterialShapeBorder(
                      shape:
                          kNavRailFallbackShapes[shapeIndex %
                              kNavRailFallbackShapes.length],
                    ),
                  ),
                  child: _RailMark(
                    item: item,
                    shapeIndex: shapeIndex,
                    extent: 48,
                  ),
                ),
              Text(
                item.compactTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: context.fushiType.labelMedium.copyWith(
                  fontWeight: item.selected ? FontWeight.w700 : FontWeight.w500,
                  color: item.selected
                      ? scheme.onSurface
                      : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ───────────── Apple：分段 + pull-down ─────────────

class _AppleRailBar extends StatelessWidget {
  const _AppleRailBar({required this.sections, required this.focusIdPrefix});

  final List<BrowseRailSection> sections;
  final String focusIdPrefix;

  static String _label(BrowseRailItem item) =>
      switch (item.count ?? item.compactCount) {
        final int count => '${item.compactTitle} $count',
        null => item.compactTitle,
      };

  @override
  Widget build(BuildContext context) {
    final double page = FushiDesignTokens.of(context).spacing.page;
    final List<BrowseRailItem> main = <BrowseRailItem>[
      for (final BrowseRailSection section in sections)
        if (!section.independent) ...section.items,
    ];
    final BrowseRailItem? action = _selectedWithAction(sections);
    return Padding(
      key: ValueKey<String>('$focusIdPrefix-segments'),
      padding: EdgeInsets.symmetric(horizontal: page),
      child: Row(
        spacing: 8,
        children: <Widget>[
          if (main.isNotEmpty)
            Expanded(
              // 段多放不下时由分段自己收进「更多」。
              child: _segments(context, main),
            ),
          for (final BrowseRailSection section in sections)
            if (section.independent) _pullDown(section),
          if (action != null)
            _railAction(context, action, focusIdPrefix: focusIdPrefix),
        ],
      ),
    );
  }

  Widget _segments(BuildContext context, List<BrowseRailItem> main) {
    final int index = main.indexWhere((BrowseRailItem i) => i.selected);
    final String selected = main[index < 0 ? 0 : index].id;
    void select(String id) =>
        main.firstWhere((BrowseRailItem item) => item.id == id).onSelect();
    return FushiAdjustableSegmented<String>(
      values: <String>[for (final BrowseRailItem item in main) item.id],
      selected: selected,
      onChanged: select,
      focusIdPrefix: focusIdPrefix,
      focusId: FushiFocusId('$focusIdPrefix-sections'),
      selectedIsCurrent: index >= 0,
      child: FushiAppleSectionSegments<String>(
        tabs: <LibrarySectionTab<String>>[
          for (final BrowseRailItem item in main)
            LibrarySectionTab<String>(
              value: item.id,
              label: _label(item),
              labelKey: ValueKey<String>('$focusIdPrefix-${item.id}'),
            ),
        ],
        selected: selected,
        onChanged: select,
        fill: fushiAppleCompact(context),
        selectedIsCurrent: index >= 0,
      ),
    );
  }

  Widget _pullDown(BrowseRailSection section) {
    final BrowseRailItem? current = section.items
        .where((BrowseRailItem item) => item.selected)
        .firstOrNull;
    final String title = section.title ?? section.items.first.title;
    return FushiOverflowMenu<BrowseRailItem>(
      key: ValueKey<String>('$focusIdPrefix-${section.id}'),
      tooltip: title,
      padding: EdgeInsets.zero,
      onSelected: (BrowseRailItem item) => item.onSelect(),
      items: <PopupMenuEntry<BrowseRailItem>>[
        for (final BrowseRailItem item in section.items)
          FushiPopupMenuItem<BrowseRailItem>(
            key: ValueKey<String>('$focusIdPrefix-${item.id}'),
            value: item,
            label: item.count == null
                ? item.title
                : '${item.title}  ${item.count}',
            selected: item.selected,
          ),
      ],
      child: FushiApplePopUpButtonFace(
        label: current?.title ?? title,
        active: current != null,
      ),
    );
  }
}
