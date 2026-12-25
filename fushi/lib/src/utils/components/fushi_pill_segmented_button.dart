import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_segment_widths.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

/// M3E 分段选择器（Material 设计系统）：一条扁平的 tonal 胶囊轨道，选中段是
/// 一枚 primary 实底小胶囊（见 [fushiPillSegmentSelectedFill]）——与浏览页「书架 / 漫画 / 游戏 / 视频」的二级
/// 页签（`LibrarySectionTabs(floating: true, secondary: true)`）同一形态。
///
/// 2026-10-09 用户截图：设置里「深色模式」的三图标分段是 Material 2 式的描边
/// 分段按钮，与浏览页的胶囊页签两种风格。统一取胶囊页签这一种：M3E 的分段 /
/// 页签都是「轨道 + 选中胶囊」，没有描边分隔线；每段的悬停 / 按下 state layer
/// 与命中区就是那枚胶囊（与选中胶囊同形同大）。
///
/// 继承 [SegmentedButton] 只为让既有调用点、焦点 / 无障碍判据与测试
/// （`widget is SegmentedButton`）照常识别它是分段按钮；渲染完全由本类负责。
///
/// [style] 只为签名兼容而接收、**不参与渲染**：调用方传的都是 Material
/// 分段的密度 / 命中区（`kSettingsSegmentedStyle` = compact + shrinkWrap），
/// 胶囊分段本身就是紧凑几何（段高 [segmentHeight] = 36，低于 Material 分段默认
/// 40），与浏览页二级页签同形，不随调用方的 Material 密度再缩。估宽见
/// `SegmentedStripMetrics.pill`（settings_shared.dart），与这里的几何常量同源。
class FushiPillSegmentedButton<T> extends SegmentedButton<T> {
  const FushiPillSegmentedButton({
    required super.segments,
    required super.selected,
    super.onSelectionChanged,
    super.multiSelectionEnabled,
    super.emptySelectionAllowed,
    super.style,
    this.tonal = false,
    super.key,
  }) : super(showSelectedIcon: false);

  /// 柔和样式：选中段用 secondaryContainer，轨道只留细边、不铺底——两者亮度只差几档，
  /// 铺了底就分不出选中（见 [fushiPillSegmentSelectedFill]）。给常驻在内容旁边的开关用。
  /// 墨水屏不分样式。
  final bool tonal;

  /// 段高（与浏览页二级页签同高）。
  static const double segmentHeight = 36;

  /// 轨道内边距（与二级页签胶囊框同值）。
  static const double trackPadding = 4;

  /// 段的左右内边距：文字段 / 纯图标段。
  static const double labelPadding = 16;
  static const double iconOnlyPadding = 12;

  /// 宽度不够时段的左右内边距最多收到这里（再不够才折行）。
  static const double minSegmentPadding = 8;

  /// 段内图标尺寸与「图标 + 文字」段的图标 / 文字间距。
  static const double iconSize = 18;
  static const double iconLabelGap = 8;

  @override
  State<SegmentedButton<T>> createState() =>
      _FushiPillSegmentedButtonState<T>();
}

class _FushiPillSegmentedButtonState<T> extends State<SegmentedButton<T>> {
  FushiPillSegmentedButton<T> get _w => widget as FushiPillSegmentedButton<T>;

  void _toggle(T value) {
    final ValueChanged<Set<T>>? changed = _w.onSelectionChanged;
    if (changed == null) return;
    final Set<T> current = _w.selected;
    if (!_w.multiSelectionEnabled) {
      if (current.contains(value)) {
        if (_w.emptySelectionAllowed) changed(<T>{});
        return;
      }
      changed(<T>{value});
      return;
    }
    final Set<T> next = Set<T>.of(current);
    if (next.contains(value)) {
      if (next.length == 1 && !_w.emptySelectionAllowed) return;
      next.remove(value);
    } else {
      next.add(value);
    }
    changed(next);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final bool eink = isEinkTheme(context);
    final bool tonal = _w.tonal && !eink;
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    final TextStyle base = (theme.textTheme.labelLarge ?? const TextStyle())
        .copyWith(height: 1.2);

    Widget segment(ButtonSegment<T> s) {
      final bool on = _w.selected.contains(s.value);
      final bool enabled = s.enabled && _w.onSelectionChanged != null;
      final Color fg = !enabled
          ? cs.onSurface.withValues(alpha: 0.38)
          : on
          ? tonal
                ? cs.onSecondaryContainer
                : fushiPillSegmentSelectedForeground(cs, eink: eink)
          : cs.onSurfaceVariant;
      final Widget content = IconTheme.merge(
        data: IconThemeData(color: fg, size: FushiPillSegmentedButton.iconSize),
        child: DefaultTextStyle.merge(
          style: base.copyWith(
            color: fg,
            fontWeight: on ? FontWeight.w700 : FontWeight.w500,
          ),
          // 段宽 ≥ 自然宽时单行不会折；所有退让都用尽仍放不下时折成两行，
          // 而不是省略号吞掉文案（反馈 GaI5uPQEbF）。
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (s.icon != null) s.icon!,
              if (s.icon != null && s.label != null)
                const SizedBox(width: FushiPillSegmentedButton.iconLabelGap),
              if (s.label != null) Flexible(child: s.label!),
            ],
          ),
        ),
      );
      const ShapeBorder pill = StadiumBorder();
      // 段自身只带最小内边距；首选内边距（[FushiPillSegmentedButton.labelPadding]
      // / [FushiPillSegmentedButton.iconOnlyPadding]）多出的部分由
      // [FushiSegmentRow] 按可用宽度分配（放不下时先收它，再折行）。
      Widget body = AnimatedContainer(
        duration: duration,
        curve: FushiMotion.standard,
        constraints: const BoxConstraints(
          minHeight: FushiPillSegmentedButton.segmentHeight,
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: FushiPillSegmentedButton.minSegmentPadding,
          vertical: 2,
        ),
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: tonal && enabled
              ? cs.secondaryContainer.withValues(alpha: on ? 1 : 0)
              : fushiPillSegmentFill(
                  cs,
                  selected: on,
                  enabled: enabled,
                  eink: eink,
                ),
          shape: StadiumBorder(side: BorderSide.none),
        ),
        child: content,
      );
      body = Material(
        type: MaterialType.transparency,
        shape: pill,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: pill,
          onTap: enabled ? () => _toggle(s.value) : null,
          child: body,
        ),
      );
      body = Semantics(
        button: true,
        selected: on,
        enabled: enabled,
        inMutuallyExclusiveGroup: !_w.multiSelectionEnabled,
        child: body,
      );
      final String? tip = s.tooltip;
      if (tip != null && tip.isNotEmpty) {
        body = FushiTooltip(message: tip, child: body);
      }
      return body;
    }

    return DecoratedBox(
      decoration: ShapeDecoration(
        // 轨道 = surfaceContainerHigh（设计令牌的 search 面，与浏览页二级页签
        // 胶囊框同一角色）。
        color: tonal ? null : FushiDesignTokens.of(context).surfaces.search,
        shape: StadiumBorder(
          side: eink
              ? BorderSide(color: cs.outline)
              : tonal
              ? BorderSide(color: cs.outlineVariant)
              : BorderSide.none,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(FushiPillSegmentedButton.trackPadding),
        // 段宽分配见 [fushiSegmentWidths]：放得下时各段等宽（选中胶囊切换不跳
        // 宽），放不下时按内容分宽 → 收内边距 → 折行，不再一律等比缩窄截断。
        child: FushiSegmentRow(
          extras: <double>[
            for (final ButtonSegment<T> s in _w.segments)
              2 *
                  ((s.label == null
                          ? FushiPillSegmentedButton.iconOnlyPadding
                          : FushiPillSegmentedButton.labelPadding) -
                      FushiPillSegmentedButton.minSegmentPadding),
          ],
          textDirection: Directionality.of(context),
          children: <Widget>[
            for (final ButtonSegment<T> s in _w.segments) segment(s),
          ],
        ),
      ),
    );
  }
}

/// 选中段的填充色。
///
/// 2026-10-09 审查：最初取 secondaryContainer（与浏览页二级页签同色），但它和
/// surfaceContainerHigh 轨道在 M3 色调上只差几档（亮色 tone 90 vs 92），选中
/// 与未选中几乎分不出来，所有设置分段都受影响。改取 primary：与轨道至少相差
/// 一半色调区间，亮 / 暗、任意种子色下都满足 WCAG 非文本 3:1（测试按多种子
/// 实测）。墨水屏用 onSurface 实底（灰阶下也是最强对比）。
Color fushiPillSegmentSelectedFill(ColorScheme cs, {bool eink = false}) =>
    eink ? cs.onSurface : cs.primary;

/// 段的填充色：选中取 [fushiPillSegmentSelectedFill]；禁用的选中段按 M3 禁用态
/// 取 onSurface 12%——与禁用文字色（onSurface 38%）配对。早先禁用时只把文字
/// 换灰、底仍是 primary 实底，灰字压在强调色上读不出（库页「色块摆放」在封面
/// 网格下置灰时的「规整」）。未选中段是同色透明（保留补间动画的起止色相）。
Color fushiPillSegmentFill(
  ColorScheme cs, {
  required bool selected,
  required bool enabled,
  bool eink = false,
}) {
  final Color fill = enabled
      ? fushiPillSegmentSelectedFill(cs, eink: eink)
      : cs.onSurface.withValues(alpha: 0.12);
  return selected ? fill : fill.withValues(alpha: 0);
}

/// 选中段的图标 / 文字色（与 [fushiPillSegmentSelectedFill] 配对的 on- 色）。
Color fushiPillSegmentSelectedForeground(ColorScheme cs, {bool eink = false}) =>
    eink ? cs.surface : cs.onPrimary;
