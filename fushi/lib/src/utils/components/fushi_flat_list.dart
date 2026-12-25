/// 平铺列表的一套零件（「浏览 › 在线源」及其二级页，2026-12-25 重设计）：多边形单字
/// 标记、分组标题、细线分隔的行、裸文字下拉、筛选工具行。
///
/// 三种外观一次写齐：
/// - Fushi：行直接铺在页面上，只靠 1px 细线分隔，标记是中性色的 M3E 多边形；
/// - 墨水屏：同一版式，细线换成实线、标记只描边；
/// - Apple：行收进 inset grouped 卡片（[FushiGroupedListItem]），下拉是系统 pop-up
///   button（[FushiApplePopUpButtonFace]）。
///
/// 颜色只取主题角色，不按名字取色（来源的辨识靠形状 + 首字）。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/nav_shape.dart'
    show kNavRailFallbackShapes;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_popup_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 工具行里控件的高度（搜索框、下拉、主按钮同高，中线对齐）。
const double kFushiFlatToolbarHeight = 48;

/// 行首标记的边长。
const double kFushiPolygonMarkSize = 36;

/// [name] 固定对应的 M3E 多边形下标：同一个来源在哪一页都是同一个形状。
int fushiPolygonMarkShapeIndex(String name) {
  int hash = 0;
  for (final int unit in name.trim().codeUnits) {
    hash = (hash * 31 + unit) & 0x3fffffff;
  }
  return hash % kNavRailFallbackShapes.length;
}

/// 来源 / 扩展 / 仓库的行首标记：M3E 多边形里的首字，或 [icon]，或自己的图标
/// [image]（优先，这里负责裁成形状；取不到图时由 [image] 自己退回 [FushiPolygonMark]）。
///
/// @design dual
/// Fushi / Apple：中性灰底；墨水屏：透明底 + 描边。
class FushiPolygonMark extends StatelessWidget {
  const FushiPolygonMark({
    required this.name,
    super.key,
    this.icon,
    this.image,
    this.size = kFushiPolygonMarkSize,
  });

  final String name;
  final IconData? icon;
  final Widget? image;
  final double size;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final ShapeBorder shape = MaterialShapeBorder(
      shape: kNavRailFallbackShapes[fushiPolygonMarkShapeIndex(name)],
      side: eink ? BorderSide(color: scheme.onSurface) : BorderSide.none,
    );
    final String trimmed = name.trim();
    final Widget? image = this.image;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: eink ? Colors.transparent : scheme.surfaceContainerHighest,
          shape: shape,
        ),
        child: image != null
            ? ClipPath(
                clipper: ShapeBorderClipper(shape: shape),
                child: SizedBox.square(dimension: size, child: image),
              )
            : icon != null
            ? FushiIcon(icon, size: size * 0.52, color: scheme.onSurface)
            : Text(
                trimmed.isEmpty ? '?' : trimmed.characters.first.toUpperCase(),
                maxLines: 1,
                textScaler: TextScaler.noScaling,
                style: context.fushiType.titleSmall.copyWith(
                  height: 1,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
      ),
    );
  }
}

/// 分组标题行尾的文字动作（「全部更新」「批量安装」）。
@immutable
class FushiFlatHeaderAction {
  const FushiFlatHeaderAction({
    required this.label,
    required this.onTap,
    this.key,
  });

  final Key? key;
  final String label;

  /// null = 此刻不可用（批量动作进行中），置灰不消失。
  final VoidCallback? onTap;
}

/// 平铺列表的分组标题：标题 + 说明小字 + 行尾文字动作；给了 [onToggle] 时整段可点，
/// 收起 / 展开这一组。
///
/// 与设计系统无关：只有文字与公共按钮。
class FushiFlatGroupHeader extends StatelessWidget {
  const FushiFlatGroupHeader({
    required this.title,
    super.key,
    this.note,
    this.actions = const <FushiFlatHeaderAction>[],
    this.expanded,
    this.onToggle,
    this.toggleKey,
    this.first = false,
  });

  final String title;
  final String? note;
  final List<FushiFlatHeaderAction> actions;

  /// null = 这一组不能收起。
  final bool? expanded;
  final VoidCallback? onToggle;

  /// 挂在可点标题上的 key。
  final Key? toggleKey;

  /// 工具行正下方的第一组：上距少一档。
  final bool first;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool? expanded = this.expanded;
    final FushiSpringSpec spring = context.fushiMotion.spatialFast;
    final Widget label = Semantics(
      header: true,
      child: Row(
        children: <Widget>[
          Flexible(
            child: Text.rich(
              TextSpan(
                children: <InlineSpan>[
                  TextSpan(
                    text: title,
                    style: context.fushiType.titleMedium.copyWith(
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  if (note case final String note)
                    TextSpan(
                      text: '   $note',
                      style: context.fushiType.bodyMedium.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (expanded != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 4),
              child: AnimatedRotation(
                turns: expanded ? 0.5 : 0,
                duration: spring.duration,
                curve: spring.curve,
                child: FushiIcon(
                  FushiIcons.expandMore,
                  size: 20,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
    return Padding(
      padding: EdgeInsets.only(top: first ? 12 : 24, bottom: 2),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: Row(
          spacing: 8,
          children: <Widget>[
            Expanded(
              child: expanded == null
                  ? label
                  : Semantics(
                      button: true,
                      expanded: expanded,
                      child: Material(
                        type: MaterialType.transparency,
                        child: InkWell(
                          key: toggleKey,
                          borderRadius: FushiM3eShape.smallRadius,
                          onTap: onToggle,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: label,
                          ),
                        ),
                      ),
                    ),
            ),
            for (final FushiFlatHeaderAction action in actions)
              FushiTextButton(
                key: action.key,
                size: FushiButtonSize.s,
                onPressed: action.onTap,
                child: Text(
                  action.label,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 平铺列表的一行。[index] / [count] 是它在本组里的位置。
///
/// @design dual
/// Fushi / 墨水屏：直接铺在页面上，顶上一条细线；Apple：inset grouped 卡片的一格。
class FushiFlatRow extends StatelessWidget {
  const FushiFlatRow({
    required this.index,
    required this.count,
    required this.child,
    super.key,
    this.onTap,
    this.minHeight = 66,
    this.separatorIndent = kFushiPolygonMarkSize + 16 + 16,
  });

  final int index;
  final int count;
  final Widget child;

  /// null = 行本身不可点（动作都在按钮上）。
  final VoidCallback? onTap;
  final double minHeight;

  /// Apple 分隔线的起点（文字起点）。
  final double separatorIndent;

  @override
  Widget build(BuildContext context) {
    final VoidCallback? onTap = this.onTap;
    final Widget content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Center(widthFactor: null, heightFactor: 1, child: child),
    );
    if (isGlassDesign(context)) {
      return FushiGroupedListItem(
        index: index,
        count: count,
        separatorIndent: separatorIndent,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: content,
        ),
      );
    }
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: isEinkTheme(context)
                ? scheme.onSurface
                : scheme.outlineVariant,
          ),
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: onTap == null
            ? content
            : InkWell(
                borderRadius: FushiM3eShape.smallRadius,
                onTap: onTap,
                child: content,
              ),
      ),
    );
  }
}

/// 平铺行里的文字列：名称 + 一行说明（[subtitle] 放不下折到 [subtitleMaxLines] 行）。
///
/// 与设计系统无关：纯文字。
class FushiFlatRowText extends StatelessWidget {
  const FushiFlatRowText({
    required this.title,
    super.key,
    this.subtitle,
    this.subtitleMaxLines = 1,
    this.badge,
  });

  final String title;
  final String? subtitle;
  final int subtitleMaxLines;

  /// 跟在名称后面的小标签（NSFW）。
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final String? subtitle = this.subtitle;
    final Widget name = Text(
      title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: context.fushiType.bodyLarge.copyWith(
        color: Theme.of(context).colorScheme.onSurface,
        fontWeight: FontWeight.w600,
        height: 1.3,
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (badge case final Widget badge)
          // 放得下就跟在名称后面，窄到放不下时落到下一行。
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[name, badge],
          )
        else
          name,
        if (subtitle != null && subtitle.isNotEmpty)
          Text(
            subtitle,
            maxLines: subtitleMaxLines,
            overflow: TextOverflow.ellipsis,
            style: context.fushiType.bodyMedium.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
      ],
    );
  }
}

/// 宽 [width] 的平铺列表排几列：放得下两行各 420 就排两列。
///
/// @design dual
/// Apple 的行收在 inset grouped 卡片里，恒一列。
int fushiFlatListColumns(BuildContext context, double width) =>
    isGlassDesign(context) || width < 420 * 2 + kFushiFlatColumnGap ? 1 : 2;

/// 两列之间的间距。
const double kFushiFlatColumnGap = 36;

/// 行首标记 + 文字 + 行尾动作的标准排布。
///
/// 与设计系统无关：纯布局。
class FushiFlatRowLayout extends StatelessWidget {
  const FushiFlatRowLayout({
    required this.mark,
    required this.text,
    super.key,
    this.trailing = const <Widget>[],
    this.padding = const EdgeInsets.symmetric(vertical: 10),
  });

  final Widget mark;
  final Widget text;
  final List<Widget> trailing;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Row(
      children: <Widget>[
        mark,
        const SizedBox(width: 16),
        Expanded(child: text),
        if (trailing.isNotEmpty) const SizedBox(width: 12),
        ...trailing,
      ],
    ),
  );
}

// ───────────── 筛选 ─────────────

/// 筛选下拉的一个选项。
@immutable
class FushiInlineFilterOption {
  const FushiInlineFilterOption({
    required this.value,
    required this.label,
    this.key,
  });

  final String value;
  final String label;
  final Key? key;
}

/// 一个筛选 / 排序维度（纯数据）：宽屏画成裸文字下拉，窄屏收进筛选面板里画成一组
/// chip，同一份定义。
@immutable
class FushiInlineFilter {
  const FushiInlineFilter({
    required this.title,
    required this.options,
    required this.value,
    required this.onChanged,
    this.allLabel,
    this.allKey,
    this.key,
  });

  /// 下拉按钮的 key。
  final Key? key;

  /// 维度名：没选时下拉显示它，也是面板里的小标题。
  final String title;
  final List<FushiInlineFilterOption> options;

  /// null = 不筛（只在 [allLabel] 非空时合法）。
  final String? value;
  final ValueChanged<String?> onChanged;

  /// 「全部…」那一项的文案；null = 没有「不筛」这一档（排序）。
  final String? allLabel;
  final Key? allKey;

  /// 此刻真的筛掉了东西（排序不算）。
  bool get narrowing => allLabel != null && value != null;

  String get currentLabel {
    for (final FushiInlineFilterOption option in options) {
      if (option.value == value) return option.label;
    }
    return title;
  }
}

/// [PopupMenuButton] 把 null 结果当取消，「全部」项要包一层才选得中。
@immutable
class _FilterPick {
  const _FilterPick(this.value);

  final String? value;
}

/// 裸文字下拉：当前值 + 小三角，没有底。
///
/// @design dual
/// Fushi：无底文字；墨水屏：描边；Apple：系统 pop-up button。
class FushiInlineFilterButton extends StatelessWidget {
  const FushiInlineFilterButton({
    required this.filter,
    super.key,
    this.enabled,
  });

  final FushiInlineFilter filter;
  final bool? enabled;

  @override
  Widget build(BuildContext context) => FushiPopupMenuButton<_FilterPick>(
    key: filter.key,
    tooltip: filter.title,
    padding: EdgeInsets.zero,
    enabled: enabled ?? true,
    onSelected: (_FilterPick pick) => filter.onChanged(pick.value),
    itemBuilder: (BuildContext context) => <PopupMenuEntry<_FilterPick>>[
      if (filter.allLabel case final String label)
        PopupMenuItem<_FilterPick>(
          key: filter.allKey,
          value: const _FilterPick(null),
          child: Text(label),
        ),
      for (final FushiInlineFilterOption option in filter.options)
        PopupMenuItem<_FilterPick>(
          key: option.key,
          value: _FilterPick(option.value),
          child: Text(option.label),
        ),
    ],
    child: _InlineFilterFace(
      label: filter.currentLabel,
      active: filter.narrowing,
    ),
  );
}

/// 与 [FushiInlineFilterButton] 同一张脸、但点了交给调用方（多选弹窗）。
///
/// 与设计系统无关：外观在 [_InlineFilterFace]。
class FushiFlatPickerButton extends StatelessWidget {
  const FushiFlatPickerButton({
    required this.label,
    required this.onTap,
    super.key,
  });

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onTap != null,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: FushiM3eShape.smallRadius,
        onTap: onTap,
        child: _InlineFilterFace(label: label, active: false),
      ),
    ),
  );
}

class _InlineFilterFace extends StatelessWidget
    implements FushiShapedMenuTrigger {
  const _InlineFilterFace({required this.label, required this.active});

  final String label;
  final bool active;

  @override
  ShapeBorder menuTriggerShape(BuildContext context) =>
      RoundedRectangleBorder(borderRadius: FushiM3eShape.smallRadius);

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context)) {
      return FushiApplePopUpButtonFace(
        label: label,
        active: active,
        maxLabelWidth: 180,
      );
    }
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final Color ink = eink && active ? scheme.surface : scheme.onSurface;
    return Container(
      height: eink ? 40 : kFushiFlatToolbarHeight,
      padding: const EdgeInsetsDirectional.only(start: 12, end: 6),
      decoration: eink
          ? BoxDecoration(
              color: active ? scheme.onSurface : null,
              border: Border.all(color: scheme.onSurface),
              borderRadius: FushiM3eShape.smallRadius,
            )
          : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.fushiType.labelLarge.copyWith(
                fontWeight: FontWeight.w600,
                color: ink,
              ),
            ),
          ),
          FushiIcon(FushiIcons.dropDown, size: 22, color: ink),
        ],
      ),
    );
  }
}

/// 面板里的一枚选项 chip：36 高、12 圆角，选中主色实底；[excluded] 是三态里的
/// 「排除」。
///
/// @design dual
/// Fushi：实色 chip；墨水屏 / Apple：公共 [FushiFilterChip]。
class FushiFlatChip extends StatelessWidget {
  const FushiFlatChip({
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
    this.excluded = false,
  });

  final String label;
  final bool selected;
  final bool excluded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context) || isEinkTheme(context)) {
      return FushiFilterChip(
        label: Text(label),
        selected: selected || excluded,
        // 墨水屏选中是黑底，对勾默认色也是黑的，看不见。
        checkmarkColor: Theme.of(context).colorScheme.surface,
        tone: excluded
            ? FushiFilterChipTone.exclude
            : FushiFilterChipTone.include,
        onSelected: onTap == null ? null : (_) => onTap!(),
      );
    }
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final ({Color fill, Color ink}) colors = excluded
        ? (fill: scheme.errorContainer, ink: scheme.onErrorContainer)
        : selected
        ? (fill: scheme.primary, ink: scheme.onPrimary)
        : (fill: scheme.surfaceContainerHigh, ink: scheme.onSurface);
    return Semantics(
      button: true,
      selected: selected || excluded,
      child: FushiPressScale(
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            customBorder: const RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(12)),
            ),
            onTap: onTap,
            child: AnimatedContainer(
              duration: fushiMotionDuration(context, FushiMotion.short),
              curve: FushiMotion.standard,
              constraints: const BoxConstraints(minHeight: 36, minWidth: 48),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: colors.fill,
                borderRadius: const BorderRadius.all(Radius.circular(12)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: <Widget>[
                  if (excluded)
                    FushiIcon(FushiIcons.block, size: 16, color: colors.ink),
                  Flexible(
                    child: Text(
                      label,
                      style: context.fushiType.labelLarge.copyWith(
                        color: colors.ink,
                        fontWeight: selected || excluded
                            ? FontWeight.w600
                            : FontWeight.w500,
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

/// 列表页的工具行：搜索框 + 筛选下拉 + 行尾动作。
///
/// - 宽（≥ [breakpoint]）：`[搜索框……] [下拉] [下拉] [动作]` 一行；
/// - 窄：只剩搜索框，筛选收进框尾的「筛选」图标打开的底部面板，[compactTrailing]
///   也放在框尾。
///
/// 与设计系统无关：控件各自分外观，这里只排版。
class FushiFilterToolbar extends StatelessWidget {
  const FushiFilterToolbar({
    required this.searchBuilder,
    required this.filterButtonKey,
    super.key,
    this.filters = const <FushiInlineFilter>[],
    this.trailing = const <Widget>[],
    this.compactTrailing = const <Widget>[],
    this.breakpoint = 720,
  });

  /// 建搜索框；参数是要放进框尾的动作。
  final Widget Function(List<Widget> trailing) searchBuilder;
  final Key filterButtonKey;
  final List<FushiInlineFilter> filters;
  final List<Widget> trailing;
  final List<Widget> compactTrailing;
  final double breakpoint;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      if (constraints.maxWidth >= breakpoint) {
        return Row(
          spacing: 8,
          children: <Widget>[
            Expanded(child: searchBuilder(const <Widget>[])),
            for (final FushiInlineFilter filter in filters)
              FushiInlineFilterButton(filter: filter),
            ...trailing,
          ],
        );
      }
      return searchBuilder(<Widget>[
        if (filters.isNotEmpty)
          FushiIconButton(
            key: filterButtonKey,
            icon: FushiIcons.settings,
            tooltip: t.novel_source_filters_title,
            size: 20,
            enabledColor: filters.any((FushiInlineFilter f) => f.narrowing)
                ? Theme.of(context).colorScheme.primary
                : null,
            onTap: () => showFushiInlineFilterSheet(context, filters: filters),
          ),
        ...compactTrailing,
      ]);
    },
  );
}

/// 窄屏的筛选面板：每个维度一组 chip，点了立即生效。
Future<void> showFushiInlineFilterSheet(
  BuildContext context, {
  required List<FushiInlineFilter> filters,
}) => adaptiveModalSheet<void>(
  context: context,
  builder: (BuildContext context) => _InlineFilterSheet(filters: filters),
);

class _InlineFilterSheet extends StatefulWidget {
  const _InlineFilterSheet({required this.filters});

  final List<FushiInlineFilter> filters;

  @override
  State<_InlineFilterSheet> createState() => _InlineFilterSheetState();
}

class _InlineFilterSheetState extends State<_InlineFilterSheet> {
  /// 面板开着时页面在下面照样重建，但这份 [FushiInlineFilter] 是打开那一刻的：选中态
  /// 自己记。
  late final List<String?> _values = <String?>[
    for (final FushiInlineFilter filter in widget.filters) filter.value,
  ];

  void _pick(int index, String? value) {
    setState(() => _values[index] = value);
    widget.filters[index].onChanged(value);
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < widget.filters.length; i++) ...<Widget>[
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 20, bottom: 8),
              child: Text(
                widget.filters[i].title,
                style: context.fushiType.bodyMedium.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                if (widget.filters[i].allLabel case final String label)
                  FushiFlatChip(
                    key: widget.filters[i].allKey,
                    label: label,
                    selected: _values[i] == null,
                    onTap: () => _pick(i, null),
                  ),
                for (final FushiInlineFilterOption option
                    in widget.filters[i].options)
                  FushiFlatChip(
                    key: option.key,
                    label: option.label,
                    selected: _values[i] == option.value,
                    onTap: () => _pick(i, option.value),
                  ),
              ],
            ),
          ],
        ],
      ),
    ),
  );
}

/// 筛选面板 / 行内的溢出菜单动作。
@immutable
class FushiFlatMenuAction {
  const FushiFlatMenuAction({
    required this.label,
    required this.icon,
    required this.onTap,
    this.key,
    this.destructive = false,
  });

  /// 挂在 [PopupMenuItem] 上（测试 / 焦点驱动按它找菜单项）。
  final Key? key;
  final String label;
  final IconData icon;

  /// 为 null 表示当前不可用（组首的「上移」、组尾的「下移」）：菜单里是禁用项，
  /// 不是消失——位置稳定，键盘用户不会摸不着。
  final VoidCallback? onTap;

  /// 破坏性动作（清数据、卸载）：菜单里用 error 色。
  final bool destructive;
}

/// 行尾「⋯」菜单。
///
/// 与设计系统无关：菜单本体由 [FushiPopupMenuButton] 分外观。
class FushiFlatOverflowMenu extends StatelessWidget {
  const FushiFlatOverflowMenu({required this.actions, super.key});

  final List<FushiFlatMenuAction> actions;

  @override
  Widget build(BuildContext context) {
    final Color error = Theme.of(context).colorScheme.error;
    return FushiPopupMenuButton<FushiFlatMenuAction>(
      tooltip: t.common_more_actions,
      icon: const FushiIcon(FushiIcons.more),
      onSelected: (FushiFlatMenuAction action) => action.onTap?.call(),
      itemBuilder: (BuildContext context) =>
          <PopupMenuEntry<FushiFlatMenuAction>>[
            for (final FushiFlatMenuAction action in actions)
              PopupMenuItem<FushiFlatMenuAction>(
                key: action.key,
                value: action,
                enabled: action.onTap != null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    FushiIcon(
                      action.icon,
                      size: 20,
                      color: action.destructive ? error : null,
                    ),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Text(
                        action.label,
                        style: action.destructive
                            ? TextStyle(color: error)
                            : null,
                      ),
                    ),
                  ],
                ),
              ),
          ],
    );
  }
}
