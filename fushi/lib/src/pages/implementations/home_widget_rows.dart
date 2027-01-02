/// 首页小组件放大后用来填内容的共用排版件：按高度列几行（[HomeWidgetRowList] +
/// [HomeWidgetRow]），以及大字旁的小统计（[HomeWidgetStat]）。
///
/// 纯内容层，配色取 [HomeWidgetStyle]；只有行的点按面分两套（Apple 内容层
/// [FushiPlainButton]，墨水屏 [InkWell]）。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/pages/implementations/home_dashboard_widgets.dart'
    show HomeTodayGoalPager;
import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart'
    show FushiBorderRadius;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

/// 一行至少 / 至多多高（默认字号；随文字缩放），列与列之间的间距。
const double kHomeWidgetRowMin = 40;
const double kHomeWidgetRowMax = 72;
const double _kColumnGap = 32;

/// 把 [count] 行铺进给定的区域：放得下几行放几行（不画半行），一列放不下全部、
/// 又够宽时才分成几列，行高在 [kHomeWidgetRowMin]…[kHomeWidgetRowMax] 之间撑开。一行都放不下时不画。
class HomeWidgetRowList extends StatelessWidget {
  const HomeWidgetRowList({
    super.key,
    required this.count,
    required this.rowBuilder,
    this.columnMinWidth = 260,
  });

  final int count;
  final Widget Function(BuildContext context, int index, double height)
  rowBuilder;
  final double columnMinWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) {
      final double min = MediaQuery.textScalerOf(
        context,
      ).scale(kHomeWidgetRowMin);
      final int fits = (box.maxHeight / min).floor();
      if (count == 0 || fits < 1) return const SizedBox.shrink();
      final int columns = math.min(
        ((box.maxWidth + _kColumnGap) / (columnMinWidth + _kColumnGap))
            .floor()
            .clamp(1, count),
        (count / fits).ceil(),
      );
      final int rows = math.min(fits, (count / columns).ceil());
      final double height = math.min(
        math.max(min, kHomeWidgetRowMax),
        box.maxHeight / rows,
      );
      final Color line = HomeWidgetStyle.of(
        context,
      ).foreground.withValues(alpha: 0.1);
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int row = 0; row < rows; row++)
            SizedBox(
              height: height,
              child: Row(
                spacing: _kColumnGap,
                children: <Widget>[
                  for (int column = 0; column < columns; column++)
                    Expanded(
                      child: row * columns + column >= count
                          ? const SizedBox.shrink()
                          : FushiStaggeredEntrance(
                              index: row * columns + column,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  border: row == 0
                                      ? null
                                      : Border(top: BorderSide(color: line)),
                                ),
                                child: rowBuilder(
                                  context,
                                  row * columns + column,
                                  height,
                                ),
                              ),
                            ),
                    ),
                ],
              ),
            ),
        ],
      );
    },
  );
}

/// 列表里的一行：起始侧图 / 图标、标题（下面可带一行说明）、结束侧内容。
class HomeWidgetRow extends StatelessWidget {
  const HomeWidgetRow({
    super.key,
    required this.title,
    this.subtitle,
    this.subtitleColor,
    this.leading,
    this.trailing,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final Color? subtitleColor;
  final Widget? leading;
  final Widget? trailing;

  /// 非空时这一行自己是点按目标（不触发整块的点按）。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final HomeWidgetStyle style = HomeWidgetStyle.of(context);
    final FushiTypography type = context.fushiType;
    final String? sub = subtitle;
    final Widget body = Row(
      spacing: 10,
      children: <Widget>[
        ?leading,
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodyMedium.copyWith(
                    fontWeight: FontWeight.w600,
                    height: 1.2,
                    color: style.foreground,
                  ),
                ),
              ),
              if (sub != null)
                Flexible(
                  child: Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.bodySmall.copyWith(
                      height: 1.2,
                      color: subtitleColor ?? style.muted,
                    ),
                  ),
                ),
            ],
          ),
        ),
        ?trailing,
      ],
    );
    final VoidCallback? tap = onTap;
    if (tap == null) return body;
    return FushiContentSkinSwitch(
      apple: (_) => FushiPlainButton(
        onPressed: tap,
        borderRadius: FushiBorderRadius.chip,
        child: body,
      ),
      material: (_) => Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: tap,
          borderRadius: FushiBorderRadius.chip,
          child: body,
        ),
      ),
    );
  }
}

/// 行首的小图标（没有封面的行）。
class HomeWidgetRowIcon extends StatelessWidget {
  const HomeWidgetRowIcon(this.icon, {super.key, this.color});

  final IconData icon;
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 24,
    child: Center(
      child: FushiIcon(
        icon,
        size: 20,
        color: color ?? HomeWidgetStyle.of(context).accent,
      ),
    ),
  );
}

/// 空态：矮格一行（图标 + 文字），高格图标在上、文字在下，整组居中。
class HomeWidgetEmpty extends StatelessWidget {
  const HomeWidgetEmpty({
    super.key,
    required this.icon,
    required this.text,
    this.textKey,
    this.color,
  });

  final IconData icon;
  final String text;
  final Key? textKey;

  /// 图标色；null = 次要文字色。
  final Color? color;

  static const double _tallMinHeight = 96;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) {
      final HomeWidgetStyle style = HomeWidgetStyle.of(context);
      final bool tall =
          box.maxHeight >=
          MediaQuery.textScalerOf(context).scale(_tallMinHeight);
      final Widget glyph = FushiIcon(
        icon,
        size: tall ? 28 : 18,
        color: color ?? style.muted,
      );
      final Widget label = Text(
        text,
        key: textKey,
        maxLines: tall ? 3 : 2,
        overflow: TextOverflow.ellipsis,
        textAlign: tall ? TextAlign.center : TextAlign.start,
        style: context.fushiType.bodyMedium.copyWith(
          fontWeight: FontWeight.w600,
          height: 1.3,
          color: style.foreground,
        ),
      );
      if (tall) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: <Widget>[glyph, label],
          ),
        );
      }
      return Row(
        spacing: 8,
        children: <Widget>[
          glyph,
          Expanded(child: label),
        ],
      );
    },
  );
}

/// 一格小统计：上面数字、下面说明。三套外观共用内容排版。
class HomeWidgetStat extends StatelessWidget {
  const HomeWidgetStat({
    super.key,
    required this.value,
    required this.label,
    this.color,
  });

  final String value;
  final String label;
  final Color? color;

  /// 默认字号下保留原来的行间留白。
  static const double extent = 42;

  TextStyle _valueStyle(BuildContext context) =>
      context.fushiType.titleMedium.copyWith(
        height: 1.2,
        fontWeight: FontWeight.w700,
        color: color ?? HomeWidgetStyle.of(context).foreground,
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      );

  TextStyle _labelStyle(BuildContext context) => context.fushiType.bodySmall
      .copyWith(height: 1.3, color: HomeWidgetStyle.of(context).muted);

  /// 两行都按 Text 的实际字阶、字体链和系统无障碍设置测量。非线性缩放
  /// 下不能把 scale(1) 当成全局倍数。
  Size measure(BuildContext context) {
    final DefaultTextStyle defaults = DefaultTextStyle.of(context);
    final TextPainter painter = TextPainter(
      maxLines: 1,
      textDirection: Directionality.of(context),
      locale: Localizations.maybeLocaleOf(context),
      textScaler: MediaQuery.textScalerOf(context),
      textHeightBehavior:
          defaults.textHeightBehavior ??
          DefaultTextHeightBehavior.maybeOf(context),
    );
    Size line(String text, TextStyle style) {
      painter.text = TextSpan(
        text: text,
        style: defaults.style
            .merge(style)
            .copyWith(
              fontWeight: MediaQuery.boldTextOf(context)
                  ? FontWeight.bold
                  : null,
              height: MediaQuery.maybeLineHeightScaleFactorOverrideOf(context),
              letterSpacing: MediaQuery.maybeLetterSpacingOverrideOf(context),
              wordSpacing: MediaQuery.maybeWordSpacingOverrideOf(context),
            ),
      );
      painter.layout();
      return painter.size;
    }

    final Size number = line(value, _valueStyle(context));
    final Size caption = line(label, _labelStyle(context));
    painter.dispose();
    return Size(
      math.max(number.width, caption.width).ceilToDouble(),
      math.max(extent, number.height + caption.height),
    );
  }

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        // 单列仍放不下、或复习格固定三列时，各行单独缩小。
        // 说明文字再长，也不把本来放得下的数字一起缩小。
        Widget line(String text, TextStyle style) => FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(text, maxLines: 1, style: style),
        );
        // 只有两行加起来太高时才整体缩小。
        return FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: box.maxWidth),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                line(value, _valueStyle(context)),
                line(label, _labelStyle(context)),
              ],
            ),
          ),
        );
      },
    ),
  );
}

typedef _StatPage = ({int start, int end, int columns});

/// 保持传入顺序。优先减少列数，省去末尾的零值后仍摆不下才翻页。
class HomeWidgetStatGrid extends StatelessWidget {
  const HomeWidgetStatGrid({super.key, required this.stats, this.nonZeroCount})
    : assert(nonZeroCount == null || nonZeroCount >= 0);

  final List<({String value, String label})> stats;

  /// 前面有数的项都要能看到。未指定时保留全部，不从本地化文案猜数值。
  final int? nonZeroCount;

  static const double _gap = 12;

  // 每增加一项，所需列数和最小列宽都只会增加。单列再窄也保留。
  static _StatPage _fit(List<Size> sizes, Size space, int start, int limit) {
    double width = 0;
    double height = 0;
    int columns = 1;
    int end = start;
    while (end < limit) {
      width = math.max(width, sizes[end].width);
      height = math.max(height, sizes[end].height);
      final int rows = math.max(1, (space.height / height).floor());
      final int needed = ((end + 1 - start) / rows).ceil();
      if (needed > 1 && needed * width + (needed - 1) * _gap > space.width) {
        break;
      }
      columns = needed;
      end++;
    }
    return (start: start, end: end, columns: columns);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) {
      if (stats.isEmpty || box.biggest.isEmpty) return const SizedBox.shrink();
      final List<HomeWidgetStat> cells = <HomeWidgetStat>[
        for (final ({String value, String label}) stat in stats)
          HomeWidgetStat(value: stat.value, label: stat.label),
      ];
      final List<Size> sizes = <Size>[
        for (final HomeWidgetStat cell in cells) cell.measure(context),
      ];
      Widget grid(_StatPage page) => Column(
        children: <Widget>[
          for (int i = page.start; i < page.end; i += page.columns)
            Expanded(
              child: Row(
                spacing: _gap,
                children: <Widget>[
                  for (int j = i; j < i + page.columns; j++)
                    Expanded(
                      child: j >= page.end
                          ? const SizedBox.shrink()
                          : FushiStaggeredEntrance(
                              index: j - page.start,
                              child: cells[j],
                            ),
                    ),
                ],
              ),
            ),
        ],
      );
      final _StatPage first = _fit(sizes, box.biggest, 0, stats.length);
      final int requiredCount = math.min(
        nonZeroCount ?? stats.length,
        stats.length,
      );
      if (first.end >= requiredCount) return grid(first);

      final Size space = HomeTodayGoalPager.pageSize(box.biggest);
      final List<_StatPage> pages = <_StatPage>[];
      int start = 0;
      while (start < requiredCount) {
        final _StatPage page = _fit(sizes, space, start, requiredCount);
        pages.add(page);
        start = page.end;
      }
      return HomeTodayGoalPager(
        count: pages.length,
        dotKeyPrefix: 'home-today-stat-dot',
        dotColor: HomeWidgetStyle.of(context).foreground,
        dotLabel: (int i) => stats
            .getRange(pages[i].start, pages[i].end)
            .map((({String value, String label}) stat) => stat.label)
            .join(' · '),
        pageBuilder: (BuildContext context, int i) => grid(pages[i]),
      );
    },
  );
}
