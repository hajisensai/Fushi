import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_date_time_picker.dart'
    show showFushiDateRangePicker;
import 'package:fushi/src/pages/implementations/stat_charts.dart';
import 'package:fushi/src/pages/implementations/stat_chart_entrance.dart';
import 'package:fushi/src/pages/implementations/stat_shared.dart';
import 'package:fushi/src/stats/stat_range.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/stat_contribution_heatmap.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi_engine/stats/stat_derive.dart'
    show StatDayTotal, statDayTotalsOf;
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/stats/stat_window.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 统计中心的范围条（对齐 Niratan 统计面板的「Range」）：日 / 周 / 月 / 年 / 全部
/// 粒度 + 上一段 / 下一段 + 当前区间文字。四个 tab 共用一份 [StatRangeSelection]
/// （[StatisticsCenterPage] 持有），切 tab 不丢范围。
///
/// 范围只驱动「分析」类区块（范围图表、所选范围汇总、趋势、速度、来源、按媒体
/// 列表）；顶部四张时段卡（今日 / 本周 / 本月 / 全部）与目标卡是**固定**的当下
/// 视图，不跟范围走——与 Niratan「Today / This Week 恒为当下」同一取舍。
class StatRangeBar extends StatelessWidget {
  const StatRangeBar({
    required this.range,
    required this.onChanged,
    super.key,
    this.padding,
    this.trailing,
  });

  final StatRange range;
  final ValueChanged<StatRangeSelection> onChanged;

  /// 行尾控件（统计设置按钮，[StatSettingsButton]）。
  final Widget? trailing;

  /// 外边距；null = 左右上 [FushiSpacingTokens.card]、下 0（与区块卡同一节奏）。
  final EdgeInsetsGeometry? padding;

  /// 粒度分段控件的最大宽度：宽屏下不把六段拉满整栏（每段会宽到像按钮条），
  /// 窄屏按可用宽度等分。
  static const double kSegmentsMaxWidth = 480;

  void _selectMode(BuildContext context, StatRangeMode mode) {
    if (mode == StatRangeMode.custom) {
      _pickCustomRange(context);
      return;
    }
    onChanged(
      StatRangeSelection(
        mode: mode,
        // 换粒度保留锚点：在「2026-05」里切到「周」落在 5 月那一周，而不是跳回本周。
        anchorKey: range.anchorKey == range.todayKey ? null : range.anchorKey,
      ),
    );
  }

  /// 「自定义」：弹日期区间选择器（[showFushiDateRangePicker]），初值 = 当前所选区间，可选到今日
  /// （统计日口径的今日——重置整点前的凌晨仍算昨天）为止；取消则范围不变。
  /// 选择器给的是日历日，按 [FushiDatabase.statCalendarDayKeyOf] 直接当统计日
  /// key（统计日的标签就是它那一天的日历日），不再过 [StatCalendar.dateKeyOf]
  /// 前移重置整点。
  Future<void> _pickCustomRange(BuildContext context) async {
    final DateTime lastDate = FushiDatabase.statDateKeyToDay(range.todayKey);
    final DateTime earliest = FushiDatabase.statDateKeyToDay(range.earliestKey);
    final DateTime tenYearsBack = DateTime(lastDate.year - 10);
    final DateTime domainStart = earliest.isBefore(tenYearsBack)
        ? earliest
        : tenYearsBack;
    // 选择跨 tab 共享，当前域可能没有这么早的数据；编辑不能截短原区间。
    final DateTime selectedStart = FushiDatabase.statDateKeyToDay(
      range.fromKey,
    );
    final DateTime firstDate = selectedStart.isBefore(domainStart)
        ? selectedStart
        : domainStart;
    DateTime clamp(DateTime d) => d.isBefore(firstDate)
        ? firstDate
        : d.isAfter(lastDate)
        ? lastDate
        : d;
    final DateTimeRange? picked = await showFushiDateRangePicker(
      context: context,
      firstDate: firstDate,
      lastDate: lastDate,
      currentDate: lastDate,
      initialDateRange: DateTimeRange(
        start: clamp(FushiDatabase.statDateKeyToDay(range.fromKey)),
        end: clamp(FushiDatabase.statDateKeyToDay(range.toKey)),
      ),
      helpText: t.stat_range_custom_pick,
    );
    if (picked == null || !context.mounted) return;
    onChanged(
      StatRangeSelection.custom(
        fromKey: FushiDatabase.statCalendarDayKeyOf(picked.start),
        toKey: FushiDatabase.statCalendarDayKeyOf(picked.end),
      ),
    );
  }

  /// 期间步进器「‹ 区间 ›」：与粒度分段同高（40）的紧凑胶囊。M3E 是扁平
  /// surfaceContainerHigh 底的小胶囊（不浮、无投影，曾是 56 高的悬浮大胶囊，
  /// 与旁边 40 高的分段按钮组一高一矮、两种样式）；Apple 保持无底一排。
  Widget _periodStepper(BuildContext context, FushiDesignTokens tokens) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    const BoxConstraints button = BoxConstraints.tightFor(
      width: _kStepperHeight,
      height: _kStepperHeight,
    );
    final Widget row = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        FushiIconButton(
          icon: Icons.chevron_left,
          tooltip: t.stat_range_previous,
          enabled: range.canGoPrevious,
          size: 20,
          padding: EdgeInsets.zero,
          constraints: button,
          onTap: () => onChanged(range.shifted(-1)),
        ),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 88),
            child: _customAware(
              context,
              AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                switchInCurve: FushiMotion.enter,
                switchOutCurve: FushiMotion.exit,
                // 完整起止日期比月标签长；只在空间不足时缩小，保留两端日期。
                child: FittedBox(
                  key: ValueKey<String>(formatStatRange(range)),
                  fit: BoxFit.scaleDown,
                  child: Text(
                    formatStatRange(range),
                    textAlign: TextAlign.center,
                    style: tokens.type.metadata.copyWith(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        FushiIconButton(
          icon: Icons.chevron_right,
          tooltip: t.stat_range_next,
          enabled: range.canGoNext,
          size: 20,
          padding: EdgeInsets.zero,
          constraints: button,
          onTap: () => onChanged(range.shifted(1)),
        ),
      ],
    );
    return FushiSkinSwitch(
      apple: (BuildContext context) => row,
      material: (BuildContext context) {
        final bool eink = isEinkTheme(context);
        return SizedBox(
          height: _kStepperHeight,
          child: DecoratedBox(
            key: const ValueKey<String>('stat-range-stepper'),
            decoration: ShapeDecoration(
              color: eink ? Colors.transparent : scheme.surfaceContainerHigh,
              shape: StadiumBorder(
                side: eink
                    ? BorderSide(color: scheme.outline)
                    : BorderSide.none,
              ),
            ),
            child: row,
          ),
        );
      },
    );
  }

  /// 自定义区间下，步进器中间的区间文字本身可点 → 重新选区间。
  Widget _customAware(BuildContext context, Widget child) {
    if (range.mode != StatRangeMode.custom) return child;
    const Key key = ValueKey<String>('stat-range-custom-label');
    final Widget label = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: child,
    );
    return FushiTooltip(
      message: t.stat_range_custom_edit,
      child: FushiSkinSwitch(
        apple: (BuildContext context) => FushiPlainButton(
          key: key,
          onPressed: () => _pickCustomRange(context),
          borderRadius: const BorderRadius.all(Radius.circular(999)),
          child: label,
        ),
        material: (BuildContext context) => InkWell(
          key: key,
          customBorder: const StadiumBorder(),
          onTap: () => _pickCustomRange(context),
          child: label,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 2026-10 统计中心重设计：粒度是分段控件（MD3 = M3 Expressive 连接式按钮
    // 组，Apple = 分段控件，经 [FushiSegmentedButton] 一处分派）。2026-10-06：
    // 粒度分段与期间步进器同一行、同高 40（此前分两行、步进器是悬浮大胶囊），
    // 窄屏摆不下时步进器折到下一行。
    return Padding(
      padding:
          padding ??
          EdgeInsets.fromLTRB(
            tokens.spacing.card,
            tokens.spacing.card,
            tokens.spacing.card,
            0,
          ),
      child: Wrap(
        spacing: tokens.spacing.gap,
        runSpacing: tokens.spacing.gap,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: kSegmentsMaxWidth),
            child: FushiSegmentedButton<StatRangeMode>(
              key: const ValueKey<String>('stat-range-modes'),
              segments: <ButtonSegment<StatRangeMode>>[
                for (final StatRangeMode mode in StatRangeMode.values)
                  if (mode == StatRangeMode.custom)
                    // 「自定义」是纯图标段（文案进 tooltip / 语义）：六段等分
                    // 在手机宽下每段不到 60，任何语言的「自定义」都会被截断。
                    ButtonSegment<StatRangeMode>(
                      value: mode,
                      icon: const FushiIcon(
                        FushiIcons.calendar,
                        key: ValueKey<String>('stat-range-mode-custom'),
                      ),
                      tooltip: statRangeModeLabel(mode),
                    )
                  else
                    ButtonSegment<StatRangeMode>(
                      value: mode,
                      label: Text(
                        statRangeModeLabel(mode),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
              ],
              selected: <StatRangeMode>{range.mode},
              showSelectedIcon: false,
              // 六段（含「自定义」）在手机宽（约 358 可用）下等分每段不到 60，
              // 默认左右各 16 会把「全部」「自定义」挤成省略号；收到 8。
              style: const ButtonStyle(
                padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
                  EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              onSelectionChanged: (Set<StatRangeMode> modes) {
                if (modes.isNotEmpty) _selectMode(context, modes.first);
              },
            ),
          ),
          _periodStepper(context, tokens),
          // 「回到当前」快捷入口（2026-10-09，PDF 图 2）：日 / 周 / 月 / 年粒度下
          // 翻到了不含今日的那一段（或学习日历点了别的日子）才出现，文案跟着
          // 粒度走（今日 / 本周 / 本月 / 本年），一步回到含今日的同粒度区间。
          // 此前只在「日」粒度出现且恒写「本月」、点了还会把粒度改成月。
          if (statRangeCurrentLabel(range) case final String label)
            FushiActionChip(
              key: const ValueKey<String>('stat-range-back-to-current'),
              label: label,
              icon: FushiIcons.calendar,
              onPressed: () => onChanged(StatRangeSelection(mode: range.mode)),
            ),
          // 自定义区间：分段里「自定义」已选中、再点不会触发，给一个改区间的入口。
          if (range.mode == StatRangeMode.custom)
            FushiActionChip(
              key: const ValueKey<String>('stat-range-custom-edit'),
              label: t.stat_range_custom_edit,
              icon: FushiIcons.edit,
              onPressed: () => _pickCustomRange(context),
            ),
          if (trailing case final Widget tr) tr,
        ],
      ),
    );
  }
}

/// 期间步进器的高：与 M3E 连接式分段按钮组（40）同高。
const double _kStepperHeight = 40;

String statRangeModeLabel(StatRangeMode mode) => switch (mode) {
  StatRangeMode.day => t.stat_range_mode_day,
  StatRangeMode.week => t.stat_range_mode_week,
  StatRangeMode.month => t.stat_range_mode_month,
  StatRangeMode.year => t.stat_range_mode_year,
  StatRangeMode.all => t.stat_all_time,
  StatRangeMode.custom => t.stat_range_mode_custom,
};

/// 范围条「回到当前」入口的文案：日 / 周 / 月 / 年粒度且区间**不含今日**时给
/// 「今日 / 本周 / 本月 / 本年」，否则（已在当前段、全部、自定义）null = 不出现。
String? statRangeCurrentLabel(StatRange range) {
  if (range.contains(range.todayKey)) return null;
  return switch (range.mode) {
    StatRangeMode.day => t.stat_today,
    StatRangeMode.week => t.stat_this_week,
    StatRangeMode.month => t.stat_this_month,
    StatRangeMode.year => t.stat_this_year,
    StatRangeMode.all || StatRangeMode.custom => null,
  };
}

/// 区间文字：日 `2026-09-28`、周 `09-22 ~ 09-28`、月 `2026-09`、年 `2026`、
/// 全部 / 自定义 `2025-03-01 ~ 2026-09-28`（单日只写一天）。
String formatStatRange(StatRange range) {
  switch (range.mode) {
    case StatRangeMode.day:
      return range.fromKey;
    case StatRangeMode.week:
      return '${range.fromKey.substring(5)} ~ ${range.toKey.substring(5)}';
    case StatRangeMode.month:
      return range.fromKey.substring(0, 7);
    case StatRangeMode.year:
      return range.fromKey.substring(0, 4);
    case StatRangeMode.all:
    case StatRangeMode.custom:
      return range.fromKey == range.toKey
          ? range.fromKey
          : '${range.fromKey} ~ ${range.toKey}';
  }
}

/// 纯函数：把「dateKey → 当日合计」折成范围图表的柱：≤ 62 天逐日（空日补 0），
/// 更长按周（周一为桶键）/ 按月（`yyyy-MM`）汇总，粒度由 [StatRange.chartGrain]
/// 决定。输出按时间升序；只统计 [range] 内的日子。
List<StatDayData> buildStatRangeChartData(
  Map<String, StatDayData> byDay,
  StatRange range,
) {
  final List<String> keys = range.dayKeys;
  switch (range.chartGrain) {
    case StatRangeChartGrain.day:
      return <StatDayData>[
        for (final String key in keys)
          StatDayData(dateKey: key)
            ..chars = byDay[key]?.chars ?? 0
            ..ms = byDay[key]?.ms ?? 0,
      ];
    case StatRangeChartGrain.week:
    case StatRangeChartGrain.month:
      final bool weekly = range.chartGrain == StatRangeChartGrain.week;
      final Map<String, StatDayData> buckets = <String, StatDayData>{};
      for (final String key in keys) {
        final String bucket = weekly
            ? range.calendar.weekStartOf(key)
            : key.substring(0, 7);
        final StatDayData data = buckets.putIfAbsent(
          bucket,
          () => StatDayData(
            dateKey: bucket,
            // 周桶键是周的第一天，可能早于区间起点（自定义区间从周中开始）；标签夹到
            // 区间起点，免得首柱写着区间外的日期。
            label: weekly
                ? (bucket.compareTo(range.fromKey) < 0 ? range.fromKey : bucket)
                      .substring(5)
                : bucket.substring(2),
          ),
        );
        final StatDayData? day = byDay[key];
        if (day == null) continue;
        data.chars += day.chars;
        data.ms += day.ms;
      }
      return buckets.values.toList();
  }
}

/// 加载时已算好的按日合计（[StatFacts.dayTotals]，Rust 派生）→ 范围图表 / 日历热力图的
/// 输入形状。统计中心总览用它，不再在 UI isolate 上逐条遍历全域日面。
Map<String, StatDayData> statDaysByKeyOf(Iterable<StatDayTotal> totals) =>
    <String, StatDayData>{
      for (final StatDayTotal t in totals)
        t.dateKey: StatDayData(dateKey: t.dateKey)
          ..chars = t.chars
          ..ms = t.ms,
    };

/// 纯函数：把日面行按 dateKey 汇总（范围图表 / 日历热力图共用的输入形状）。
Map<String, StatDayData> sumStatDaysByKey(Iterable<StatFact> rows) =>
    statDaysByKeyOf(statDayTotalsOf(rows));

/// 纯函数：计数面事件（dateKey, 次数）落在 [range] 内的合计（查词 / 制卡 /
/// 收藏按范围求和，与 [bucketActivityByDateKey] 同一批事件）。
int sumStatEventsInRange(Iterable<(String, int)> events, StatRange range) {
  int total = 0;
  for (final (String dateKey, int count) in events) {
    if (range.contains(dateKey)) total += count;
  }
  return total;
}

/// 「所选范围」卡的计数行：查词 / 制卡 / 收藏词 / 收藏句，按 [range] 求和。
/// 2026-10-09 删掉「时段明细」四张卡后，收藏两项只剩这里能看到（四个 tab 同形）。
List<StatSummaryLine> buildStatRangeCounterLines(
  StatRange range, {
  required Iterable<(String, int)> lookups,
  required Iterable<(String, int)> mined,
  required Iterable<(String, int)> favorited,
  required Iterable<(String, int)> favoritedSentences,
}) => <StatSummaryLine>[
  StatSummaryLine(
    label: t.stat_lookup,
    value: '${sumStatEventsInRange(lookups, range)}',
  ),
  StatSummaryLine(
    label: t.stat_mined,
    value: '${sumStatEventsInRange(mined, range)}',
  ),
  StatSummaryLine(
    label: t.stat_favorited,
    value: '${sumStatEventsInRange(favorited, range)}',
  ),
  StatSummaryLine(
    label: t.stat_favorited_sentence,
    value: '${sumStatEventsInRange(favoritedSentences, range)}',
  ),
];

/// 范围时长柱状图：标题 = 「时长 · 区间」，柱粒度随范围自动变（日 / 周 / 月），
/// 横轴标签按柱数稀疏到约 7 个，一年 53 根周柱也不糊成一片。
Widget buildStatRangeChartSection(
  BuildContext context,
  StatRange range,
  Map<String, StatDayData> byDay,
) {
  final List<StatDayData> data = buildStatRangeChartData(byDay, range);
  int totalMs = 0;
  for (final StatDayData d in data) {
    totalMs += d.ms;
  }
  return buildStatDailyDurationChartSection(
    context,
    data,
    title: t.stat_metric_time,
    subtitle: '${formatStatRange(range)} · ${formatStatTime(totalMs)}',
    labelEvery: math.max(1, (data.length / 7).ceil()),
  );
}

/// 「所选范围」汇总卡：时长 / 字数 / 活跃天数 / 日均时长（+ 调用方给的额外行，
/// 如阅读速度、查词数）。数字全部出自 [range] 内的日面。
Widget buildStatRangeSummary(
  BuildContext context,
  StatRange range,
  Map<String, StatDayData> byDay, {
  List<StatSummaryLine> extraLines = const <StatSummaryLine>[],
}) {
  int chars = 0;
  int ms = 0;
  int activeDays = 0;
  byDay.forEach((String key, StatDayData d) {
    if (!range.contains(key)) return;
    chars += d.chars;
    ms += d.ms;
    if (d.chars > 0 || d.ms > 0) activeDays++;
  });
  final int avgMs = activeDays == 0 ? 0 : ms ~/ activeDays;
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  final ColorScheme scheme = Theme.of(context).colorScheme;
  final List<(String, String, String?)> cells = <(String, String, String?)>[
    // 字数打头（群反馈 2026-10-07「应该把字数排在最前面」）：阅读量是这张卡
    // 最常被看的数，时长紧随其后。
    (t.stat_metric_chars, formatStatChars(chars), null),
    (t.stat_metric_time, formatStatTime(ms), null),
    (t.stat_range_active_days, t.stat_format_days(n: activeDays), null),
    (t.stat_daily_average, formatStatTime(avgMs), null),
    for (final StatSummaryLine l in extraLines)
      (l.label ?? '', l.value, l.note),
  ];
  // 2026-10 统计中心重设计：区块卡外框（[StatSectionCard]），区间进副标题。
  return StatSectionCard(
    title: t.stat_range_summary,
    subtitle: formatStatRange(range),
    icon: Icons.summarize_outlined,
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double gap = tokens.spacing.card;
        final int columns = constraints.maxWidth >= 520 ? 4 : 2;
        final double cellWidth =
            (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            for (final (String label, String value, String? note) in cells)
              SizedBox(
                width: cellWidth,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        value,
                        maxLines: 1,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.type.metadata.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    // 口径说明不截断：截掉的正是用来对账的数，窄格里换行。
                    if (note != null)
                      Text(
                        note,
                        style: tokens.type.metadata.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    ),
  );
}

/// 「过去一周」火苗的大小档：近 7 天里有学习记录的天数 → 0（一天都没有，画灰
/// 色线框）/ 1（1–2 天，小）/ 2（3–5 天，中）/ 3（6–7 天，大）。取代原「连续天数」
/// 卡（PDF「连续天数改成过去一周的天数，按数量分成三个不同大小的小火苗」）。
int statWeekFlameTier(int activeDays) {
  if (activeDays <= 0) return 0;
  if (activeDays <= 2) return 1;
  if (activeDays <= 5) return 2;
  return 3;
}

/// [statWeekFlameTier] 各档的火苗图标尺寸（0 档 = 灰色线框，与 1 档同大）。
double statWeekFlameSize(int tier) => switch (tier) {
  3 => 40,
  2 => 32,
  _ => 24,
};

/// 学习日历（Niratan「Reading Calendar」）：本域的逐日热力图，格子深浅 = 当日
/// 学习时长（只有字数的日子如实算最浅一档）；点某天 → 范围切到那一天。
///
/// 2026-10-09 统计中心精简：「连续天数」卡并进来——卡内上面一行是「过去一周」
/// （[window] 含今日的近 7 个统计日，升序）：左边一枚按活跃天数分三档大小的
/// 火苗 + 天数，右边 7 个日格（有记录 = 实心火苗，没有 = 淡色线框）；下面是日历。
Widget buildStatRangeCalendarSection(
  BuildContext context, {
  required Map<String, StatDayData> byDay,
  required StatWindow window,
  required ValueChanged<String> onDaySelected,
}) {
  final List<String> weekKeys = window.lastDayKeys(7);
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  final Map<String, int> values = <String, int>{
    for (final MapEntry<String, StatDayData> e in byDay.entries)
      if (e.value.ms > 0 || e.value.chars > 0)
        e.key: math.max(e.value.ms ~/ 1000, 1),
  };
  return StatSectionCard(
    key: const ValueKey<String>('stat-calendar-section'),
    title: t.stat_range_calendar,
    icon: Icons.calendar_month_outlined,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        StatWeekFlameRow(
          weekKeys: weekKeys,
          activeKeys: values.keys.toSet(),
          onDaySelected: onDaySelected,
        ),
        SizedBox(height: tokens.spacing.card),
        StatContributionHeatmap(
          valueByDateKey: values,
          now: window.now,
          calendar: window.calendar,
          baseColor: tokens.surfaces.primary,
          emptyColor: statHeatmapEmptyColors(context).$1,
          emptyBorderColor: statHeatmapEmptyColors(context).$2,
          valueLabel: (String dateKey, int _) {
            final StatDayData? d = byDay[dateKey];
            final String day = formatStatHeatmapDay(dateKey);
            if (d == null) return day;
            final List<String> parts = <String>[
              day,
              if (d.ms > 0) formatStatTime(d.ms),
              if (d.chars > 0) formatStatChars(d.chars),
            ];
            return parts.join(' · ');
          },
          onDaySelected: (String dateKey, int _) => onDaySelected(dateKey),
        ),
      ],
    ),
  );
}

/// 「过去一周」一行：分档火苗 + 天数 · 7 个日格（点某格 = 范围切到那一天）。进场
/// 时火苗从 0 弹到原大、日格自左向右错峰点亮（[StatChartEntrance]，减弱动效 /
/// 墨水屏下直接落位）。
class StatWeekFlameRow extends StatelessWidget {
  const StatWeekFlameRow({
    required this.weekKeys,
    required this.activeKeys,
    required this.onDaySelected,
    super.key,
  });

  /// 近 7 个统计日 key，升序（最后一个是今日）。
  final List<String> weekKeys;

  /// 有学习记录的统计日。
  final Set<String> activeKeys;
  final ValueChanged<String> onDaySelected;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final StatChartColors colors = statChartColorsOf(context);
    final MaterialLocalizations l10n = MaterialLocalizations.of(context);
    final int active = weekKeys.where(activeKeys.contains).length;
    final int tier = statWeekFlameTier(active);
    final Color flameColor = tier == 0 ? scheme.outlineVariant : colors.series;
    return StatChartEntrance(
      replayKey: active,
      builder: (BuildContext context, double p) {
        // 一行：左边分档火苗，右边「过去一周 · N 天」+ 7 个日格。日格区吃剩余
        // 宽度（Expanded），手机宽也排得下一行。
        final Widget flame = SizedBox.square(
          dimension: 44,
          child: Center(
            child: Transform.scale(
              scale: FushiSpringCurve.spatialFast.transform(p),
              child: FushiIcon(
                FushiIcons.streak,
                key: ValueKey<String>('stat-week-flame-tier-$tier'),
                size: statWeekFlameSize(tier),
                fill: tier == 0 ? 0 : 1,
                color: flameColor,
              ),
            ),
          ),
        );
        final Widget caption = Text.rich(
          TextSpan(
            children: <InlineSpan>[
              TextSpan(
                text: t.stat_format_days(n: active),
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              TextSpan(text: '  ${t.stat_week_past}'),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: tokens.type.metadata.copyWith(color: scheme.onSurfaceVariant),
        );
        final Widget days = Row(
          children: <Widget>[
            for (int i = 0; i < weekKeys.length; i++)
              _StatWeekDayCell(
                dateKey: weekKeys[i],
                active: activeKeys.contains(weekKeys[i]),
                isToday: i == weekKeys.length - 1,
                weekday:
                    l10n.narrowWeekdays[FushiDatabase.statDateKeyToDay(
                          weekKeys[i],
                        ).weekday %
                        7],
                // 自左向右错峰：第 i 格在进度过了 i/9 之后才开始长。
                progress: ((p * 9 - i) / 3).clamp(0.0, 1.0),
                color: colors.series,
                onTap: () => onDaySelected(weekKeys[i]),
              ),
          ],
        );
        return Semantics(
          container: true,
          label: t.stat_week_past,
          value: t.stat_format_days(n: active),
          child: Row(
            children: <Widget>[
              flame,
              SizedBox(width: tokens.spacing.gap),
              // 宽屏不把 7 个日格拉满整卡（桌面上会稀疏成一排散点），限宽贴左。
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        caption,
                        SizedBox(height: tokens.spacing.gap / 2),
                        days,
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _StatWeekDayCell extends StatelessWidget {
  const _StatWeekDayCell({
    required this.dateKey,
    required this.active,
    required this.isToday,
    required this.weekday,
    required this.progress,
    required this.color,
    required this.onTap,
  });

  final String dateKey;
  final bool active;
  final bool isToday;
  final String weekday;
  final double progress;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Expanded(
      child: FushiTooltip(
        message: formatStatHeatmapDay(dateKey),
        child: InkWell(
          key: ValueKey<String>('stat-week-day-$dateKey'),
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                SizedBox.square(
                  dimension: 22,
                  child: Center(
                    child: Transform.scale(
                      scale: active
                          ? FushiSpringCurve.spatialFast.transform(progress)
                          : 1,
                      child: FushiIcon(
                        FushiIcons.streak,
                        size: active ? 20 : 16,
                        fill: active ? 1 : 0,
                        color: active
                            ? color
                            : scheme.outlineVariant.withValues(alpha: 0.8),
                      ),
                    ),
                  ),
                ),
                SizedBox(height: tokens.spacing.gap / 2),
                Text(
                  weekday,
                  style: tokens.type.metadata.copyWith(
                    color: isToday ? scheme.onSurface : scheme.onSurfaceVariant,
                    fontWeight: isToday ? FontWeight.w700 : null,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
