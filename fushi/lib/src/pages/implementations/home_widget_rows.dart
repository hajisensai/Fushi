/// 首页小组件放大后用来填内容的共用排版件：按高度列几行（[HomeWidgetRowList] +
/// [HomeWidgetRow]），以及大字旁的小统计（[HomeWidgetStat]）。
///
/// 纯内容层，配色取 [HomeWidgetStyle]；只有行的点按面分两套（Apple 内容层
/// [FushiPlainButton]，墨水屏 [InkWell]）。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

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

/// 一格小统计：上面数字、下面说明。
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

  /// 默认字号下的高度。
  static const double extent = 42;

  @override
  Widget build(BuildContext context) {
    final HomeWidgetStyle style = HomeWidgetStyle.of(context);
    final FushiTypography type = context.fushiType;
    return MergeSemantics(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: type.titleMedium.copyWith(
              height: 1.2,
              fontWeight: FontWeight.w700,
              color: color ?? style.foreground,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: type.bodySmall.copyWith(height: 1.3, color: style.muted),
          ),
        ],
      ),
    );
  }
}

/// 小统计铺满给定区域：按宽高决定几列几行，列数取刚好放完的最少列（不留半空的末行），
/// 放不下的从末尾省掉。
class HomeWidgetStatGrid extends StatelessWidget {
  const HomeWidgetStatGrid({super.key, required this.stats});

  final List<({String value, String label})> stats;

  static const double _columnMin = 72;
  static const double _gap = 12;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) {
      final double scale = MediaQuery.textScalerOf(context).scale(1);
      final int fitRows = (box.maxHeight / (HomeWidgetStat.extent * scale))
          .floor();
      if (stats.isEmpty || fitRows < 1) return const SizedBox.shrink();
      final int fitColumns = math.max(
        1,
        ((box.maxWidth + _gap) / (_columnMin * scale + _gap)).floor(),
      );
      final int count = math.min(stats.length, fitRows * fitColumns);
      final int columns = (count / fitRows).ceil();
      final int rows = (count / columns).ceil();
      return Column(
        children: <Widget>[
          for (int row = 0; row < rows; row++)
            Expanded(
              child: Row(
                spacing: _gap,
                children: <Widget>[
                  for (int column = 0; column < columns; column++)
                    Expanded(
                      child: row * columns + column >= count
                          ? const SizedBox.shrink()
                          : FushiStaggeredEntrance(
                              index: row * columns + column,
                              child: HomeWidgetStat(
                                value: stats[row * columns + column].value,
                                label: stats[row * columns + column].label,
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
