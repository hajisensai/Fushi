/// 书 / 漫画详情页的各区块：阅读记录、目录、同系列、收藏的句子、上次读到的页、
/// 更新开关、没刮削时的提示条。
///
/// 内容层，与设计系统无关：只用主题色与公共组件，外观差异由公共组件自己分。
/// 区块都不留左右页边距，由 `BookDetailLayout` 摆放。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_audio/fushi_audio.dart' show FavoriteSentence;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/book_detail_data.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/pages/implementations/stat_charts.dart'
    show formatStatCharsAxis;
import 'package:fushi/src/pages/implementations/stat_shared.dart'
    show formatStatChars;
import 'package:fushi/src/stats/study_goals.dart' show formatStudyGoalDuration;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// 目录 / 收藏句收起时最多显示几条。
const int _kCollapsedToc = 12;
const int _kCollapsedFavorites = 4;

/// 「上次读到」最多往回带几页。
const int _kRecentPages = 7;

Widget _box(Widget child, {int index = 3}) => SliverToBoxAdapter(
  child: FushiStaggeredEntrance(index: index, child: child),
);

/// 「还没有简介和评分」提示条，带一个直接刮削的按钮。
class BookDetailUnscrapedNotice extends StatelessWidget {
  const BookDetailUnscrapedNotice({required this.onScrape, super.key});

  /// null = 正在刮削。
  final VoidCallback? onScrape;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Container(
        key: const ValueKey<String>('book-detail-unscraped-hint'),
        constraints: const BoxConstraints(maxWidth: 760),
        padding: const EdgeInsets.fromLTRB(20, 14, 14, 14),
        decoration: BoxDecoration(
          color: cs.surfaceContainer,
          borderRadius: FushiM3eShape.cardRadius,
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    t.book_detail_unscraped_title,
                    style: context.fushiType.bodyLarge.copyWith(
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    t.book_detail_unscraped_hint,
                    style: context.fushiType.bodyMedium.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),
            FushiFilledButton.tonalIcon(
              key: const ValueKey<String>('book-detail-unscraped-scrape'),
              onPressed: onScrape,
              icon: const FushiIcon(FushiIcons.imageSearch),
              label: Text(t.book_detail_scrape_action),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「阅读记录」卡：总时长、最近 14 天、速度 / 查词 / 制卡。
class BookDetailReadingCard extends StatelessWidget {
  const BookDetailReadingCard({required this.stats, super.key});

  final BookReadingStats stats;

  @override
  Widget build(BuildContext context) {
    final double? perHour = stats.perHour;
    final List<(String, String)> figures = <(String, String)>[
      if (perHour != null)
        (
          formatStatCharsAxis(perHour.round()),
          stats.perHourIsPages
              ? t.book_detail_stats_pages_per_hour
              : t.book_detail_stats_chars_per_hour,
        ),
      (formatStatCharsAxis(stats.lookups), t.stat_lookup),
      (formatStatCharsAxis(stats.cards), t.stat_mined),
    ];
    return DetailActivityCard(
      key: const ValueKey<String>('book-detail-reading-card'),
      heading: t.book_detail_stats_heading,
      totalMs: stats.totalMs,
      dayKeys: stats.dayKeys,
      dayMs: stats.dayMs,
      figures: figures,
    );
  }
}

/// 「阅读记录」「收听记录」卡的画法：总时长大字、最近 14 天柱图、三个数。
class DetailActivityCard extends StatelessWidget {
  const DetailActivityCard({
    required this.heading,
    required this.totalMs,
    required this.dayKeys,
    required this.dayMs,
    required this.figures,
    super.key,
  });

  final String heading;
  final int totalMs;

  /// 最近 14 个统计日，升序；[dayMs] 与它等长。
  final List<String> dayKeys;
  final List<int> dayMs;

  /// 底下一排（数值，名字）。
  final List<(String, String)> figures;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final MaterialLocalizations dates = MaterialLocalizations.of(context);
    final TextStyle quiet = type.bodySmall.copyWith(color: cs.onSurfaceVariant);
    String day(String key) {
      final DateTime? d = DateTime.tryParse(key);
      return d == null ? key : dates.formatShortMonthDay(d);
    }

    final int peak = dayMs.fold(0, math.max);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 24),
      decoration: BoxDecoration(
        color: cs.surfaceContainer,
        borderRadius: FushiM3eShape.cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  heading,
                  style: type.titleMedium.copyWith(
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ),
              Text(t.book_detail_stats_recent, style: quiet),
            ],
          ),
          const SizedBox(height: 10),
          Text.rich(
            TextSpan(
              children: _bigFigures(
                formatStudyGoalDuration(totalMs),
                unit: type.titleMediumEmphasized.copyWith(color: cs.onSurface),
              ),
            ),
            style: type.displaySmallEmphasized.copyWith(
              fontWeight: FontWeight.w800,
              height: 1.1,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 72,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                for (final (int i, int ms) in dayMs.indexed)
                  Expanded(
                    child: FushiTooltip(
                      message:
                          '${day(dayKeys[i])} · '
                          '${formatStudyGoalDuration(ms)}',
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2.5),
                        child: SizedBox(
                          height: 72,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: AnimatedContainer(
                              duration: fushiMotionDuration(
                                context,
                                FushiMotion.medium,
                              ),
                              curve: FushiMotion.standard,
                              height: ms <= 0 || peak <= 0
                                  ? 5
                                  : math.max(8, 72 * ms / peak),
                              decoration: BoxDecoration(
                                color: ms <= 0 ? cs.outlineVariant : cs.primary,
                                borderRadius: const BorderRadius.all(
                                  Radius.circular(FushiM3eShape.extraSmall),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Text(day(dayKeys.first), style: quiet),
              Text(t.stat_today, style: quiet),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Divider(height: 1, color: cs.outlineVariant),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (final (String value, String label) in figures)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        value,
                        style: type.titleLarge.copyWith(
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                      Text(label, style: quiet),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// 「4小时 50分」→ 数字大、单位小；各语言的单位写法不同，按「是不是数字」切。
  static List<InlineSpan> _bigFigures(String text, {required TextStyle unit}) =>
      <InlineSpan>[
        for (final RegExpMatch m in RegExp(r'\d+|\D+').allMatches(text))
          TextSpan(
            text: m.group(0),
            style: int.tryParse(m.group(0)!) != null ? null : unit,
          ),
      ];
}

/// 「目录」：默认只摆读到处附近的一段，「全部 N 章」就地展开（懒建）。卷可折叠，读到的
/// 那一卷默认展开。
class BookDetailTocSection extends StatefulWidget {
  const BookDetailTocSection({
    required this.entries,
    required this.onOpen,
    super.key,
  });

  final List<BookTocEntry> entries;
  final ValueChanged<BookTocEntry> onOpen;

  @override
  State<BookDetailTocSection> createState() => _BookDetailTocSectionState();
}

class _BookDetailTocSectionState extends State<BookDetailTocSection> {
  bool _expanded = false;

  /// 用户点过折叠箭头的卷 → 展开没有。键是（层级, 章下标），同级不重复。
  final Map<(int, int), bool> _folds = <(int, int), bool>{};

  static (int, int) _foldKey(BookTocEntry e) => (e.depth, e.sectionIndex);

  bool _foldable(int i) =>
      i + 1 < widget.entries.length &&
      widget.entries[i + 1].depth > widget.entries[i].depth;

  bool _open(int i) {
    final BookTocEntry entry = widget.entries[i];
    return _folds[_foldKey(entry)] ?? entry.state == BookTocState.current;
  }

  /// 现在该画的行（[BookDetailTocSection.entries] 的下标）：没有哪个上级是收起的。
  List<int> _visibleRows() {
    final List<BookTocEntry> all = widget.entries;
    final List<int> rows = <int>[];
    int? closedDepth;
    for (int i = 0; i < all.length; i++) {
      if (closedDepth != null && all[i].depth > closedDepth) continue;
      rows.add(i);
      closedDepth = _foldable(i) && !_open(i) ? all[i].depth : null;
    }
    return rows;
  }

  /// [rows] 里从 [start] 起的一段，前面补上它所在的各级卷名。
  List<int> _window(List<int> rows, int start) {
    final List<int> parents = <int>[];
    int depth = widget.entries[rows[start]].depth;
    for (int i = start - 1; i >= 0 && depth > 0; i--) {
      final int parentDepth = widget.entries[rows[i]].depth;
      if (parentDepth >= depth) continue;
      parents.add(rows[i]);
      depth = parentDepth;
    }
    return <int>[
      ...parents.reversed,
      ...rows.sublist(start, start + _kCollapsedToc),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final List<BookTocEntry> all = widget.entries;
    final List<int> rows = _visibleRows();
    final bool folds = rows.length > _kCollapsedToc;
    // 卷与它下面的章都在「当前」里：读到的是画出来的最深那一行。
    final int current = rows.lastIndexWhere(
      (int i) => all[i].state == BookTocState.current,
    );
    final List<int> shown = _expanded || !folds
        ? rows
        : _window(
            rows,
            math.max(0, current - 2).clamp(0, rows.length - _kCollapsedToc),
          );
    final int? here = current < 0 ? null : rows[current];
    return SliverMainAxisGroup(
      slivers: <Widget>[
        _box(
          BookDetailSectionTitle(
            t.book_detail_toc_heading,
            trailing: !folds
                ? null
                : _expanded
                ? t.collection_collapse
                : t.book_detail_toc_show_all(
                    n: <int>[
                      for (int i = 0; i < all.length; i++)
                        if (!_foldable(i)) i,
                    ].length,
                  ),
            trailingKey: const ValueKey<String>('book-detail-toc-toggle'),
            onTrailing: () => setState(() => _expanded = !_expanded),
          ),
        ),
        // 卷名独占一行，同一卷的章排成网格。
        for (final List<int> run in _runs(shown))
          if (_foldable(run.first))
            SliverToBoxAdapter(
              child: SizedBox(
                height: _rowExtent(context),
                child: _row(run.first, here: here),
              ),
            )
          else
            SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 480,
                mainAxisExtent: _rowExtent(context),
                crossAxisSpacing: 40,
              ),
              itemCount: run.length,
              itemBuilder: fushiStaggeredItemBuilder(
                (BuildContext context, int i) => _row(run[i], here: here),
              ),
            ),
      ],
    );
  }

  static double _rowExtent(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(48).clamp(48, 80);

  /// [shown] 切成一段段：能折叠的卷名各自一段，其余连着的合成一段。
  List<List<int>> _runs(List<int> shown) {
    final List<List<int>> runs = <List<int>>[];
    for (final int i in shown) {
      if (_foldable(i) || runs.isEmpty || _foldable(runs.last.first)) {
        runs.add(<int>[i]);
      } else {
        runs.last.add(i);
      }
    }
    return runs;
  }

  Widget _row(int i, {required int? here}) {
    final BookTocEntry entry = widget.entries[i];
    final bool open = _open(i);
    return _TocRow(
      entry: entry,
      here: i == here,
      open: _foldable(i) ? open : null,
      onToggle: () => setState(() => _folds[_foldKey(entry)] = !open),
      onTap: () => widget.onOpen(entry),
    );
  }
}

class _TocRow extends StatelessWidget {
  const _TocRow({
    required this.entry,
    required this.here,
    required this.open,
    required this.onToggle,
    required this.onTap,
  });

  final BookTocEntry entry;

  /// 读到的就是这一行。
  final bool here;

  /// 卷展开着没有；null = 没有子项。
  final bool? open;
  final VoidCallback onToggle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final bool? open = this.open;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: cs.outlineVariant)),
      ),
      child: BookDetailTap(
        onTap: onTap,
        child: Row(
          children: <Widget>[
            SizedBox(width: entry.depth * 24),
            FushiIcon(
              switch (entry.state) {
                BookTocState.read => FushiIcons.check,
                BookTocState.current => FushiIcons.filled(FushiIcons.bookmark),
                BookTocState.unread => FushiIcons.radioUnchecked,
              },
              size: 18,
              color: here ? cs.primary : cs.onSurfaceVariant,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                entry.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.bodyLarge.copyWith(
                  fontWeight: here || open != null ? FontWeight.w700 : null,
                  color: here
                      ? cs.primary
                      : entry.state == BookTocState.read
                      ? cs.onSurface
                      : cs.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              here
                  ? t.book_detail_toc_here
                  : entry.characters <= 0
                  ? ''
                  : formatStatChars(entry.characters),
              style: type.bodySmall.copyWith(
                fontWeight: here ? FontWeight.w700 : null,
                color: here ? cs.primary : cs.onSurfaceVariant,
              ),
            ),
            if (open != null)
              AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: fushiMotionDuration(context, FushiMotion.medium),
                curve: FushiMotion.release,
                child: FushiIconButtonControl(
                  key: ValueKey<String>(
                    'book-detail-toc-fold-${entry.sectionIndex}',
                  ),
                  tooltip: open
                      ? MaterialLocalizations.of(context).expandedIconTapHint
                      : MaterialLocalizations.of(context).collapsedIconTapHint,
                  icon: const FushiIcon(FushiIcons.expandMore, size: 20),
                  onPressed: onToggle,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 「同系列」：一排封面，正在看的这一卷高亮，打开时就滚到它附近。
class BookDetailSeriesSection extends StatefulWidget {
  const BookDetailSeriesSection({
    required this.volumes,
    required this.coverOf,
    required this.onOpen,
    super.key,
  });

  final List<BookSeriesVolume> volumes;
  final File? Function(BookSeriesVolume volume) coverOf;
  final ValueChanged<BookSeriesVolume> onOpen;

  @override
  State<BookDetailSeriesSection> createState() =>
      _BookDetailSeriesSectionState();
}

class _BookDetailSeriesSectionState extends State<BookDetailSeriesSection> {
  static const double _width = 116;
  static const double _gap = 20;

  late final ScrollController _scroll = ScrollController(
    initialScrollOffset:
        math.max(
          0,
          widget.volumes.indexWhere((BookSeriesVolume v) => v.isCurrent) - 2,
        ) *
        (_width + _gap),
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double text = MediaQuery.textScalerOf(context).scale(44);
    return _box(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          BookDetailSectionTitle(
            t.book_detail_series_heading,
            trailing: t.book_detail_series_count(n: widget.volumes.length),
          ),
          SizedBox(
            height: 165 + 8 + text,
            child: HorizontalDragScrollable(
              child: ListView.separated(
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                physics: desktopAwareScrollPhysics(),
                itemCount: widget.volumes.length,
                separatorBuilder: (_, _) => const SizedBox(width: _gap),
                itemBuilder: (BuildContext context, int i) =>
                    _volume(context, widget.volumes[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _volume(BuildContext context, BookSeriesVolume v) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final File? cover = widget.coverOf(v);
    final num? n = v.volume;
    final Widget typeset = BookDetailTypesetCover(title: v.title);
    return SizedBox(
      width: _width,
      child: BookDetailTap(
        key: ValueKey<String>('book-detail-volume-${v.bookKey}'),
        onTap: v.isCurrent ? null : () => widget.onOpen(v),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              height: 165,
              width: _width,
              child: ShelfMaterialSurface(
                material: ShelfCoverMaterial.glossyBook,
                compact: true,
                child: SizedBox.expand(
                  child: cover == null
                      ? typeset
                      : Image(
                          image: resizedFileImage(cover, width: 360),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => typeset,
                        ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              n == null ? v.title : t.book_detail_volume_number(n: n),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.fushiType.bodyMedium.copyWith(
                fontWeight: FontWeight.w600,
                color: v.isCurrent ? cs.primary : cs.onSurface,
              ),
            ),
            Text(
              switch (v.state) {
                BookTocState.read => t.media_detail_status_completed,
                BookTocState.current => t.book_detail_volume_reading,
                BookTocState.unread => t.book_detail_volume_unread,
              },
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.fushiType.bodySmall.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「收藏的句子」：宽时两列、窄时一列。
class BookDetailFavoritesSection extends StatefulWidget {
  const BookDetailFavoritesSection({
    required this.favorites,
    required this.onOpen,
    super.key,
  });

  final List<FavoriteSentence> favorites;
  final ValueChanged<FavoriteSentence> onOpen;

  @override
  State<BookDetailFavoritesSection> createState() =>
      _BookDetailFavoritesSectionState();
}

class _BookDetailFavoritesSectionState
    extends State<BookDetailFavoritesSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final List<FavoriteSentence> all = widget.favorites;
    final bool folds = all.length > _kCollapsedFavorites;
    final int count = _expanded || !folds ? all.length : _kCollapsedFavorites;
    return SliverMainAxisGroup(
      slivers: <Widget>[
        _box(
          BookDetailSectionTitle(
            t.book_detail_favorites_heading,
            trailing: !folds
                ? null
                : _expanded
                ? t.collection_collapse
                : t.book_detail_favorites_show_all(n: all.length),
            trailingKey: const ValueKey<String>('book-detail-favorites-toggle'),
            onTrailing: () => setState(() => _expanded = !_expanded),
          ),
        ),
        SliverList.builder(
          itemCount: (count + 1) ~/ 2,
          itemBuilder: (BuildContext context, int row) {
            final List<Widget> pair = <Widget>[
              for (int i = row * 2; i < math.min(row * 2 + 2, count); i++)
                _sentence(context, all[i]),
            ];
            return FushiStaggeredEntrance(
              index: row,
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints box) =>
                    box.maxWidth < 560
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: pair,
                      )
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Expanded(child: pair.first),
                          const SizedBox(width: 40),
                          Expanded(
                            child: pair.length > 1
                                ? pair[1]
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _sentence(BuildContext context, FavoriteSentence f) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final String? place = f.source == 'manga' && f.sectionIndex != null
        ? t.book_detail_page_number(n: f.sectionIndex! + 1)
        : f.chapterLabel;
    return BookDetailTap(
      onTap: () => widget.onOpen(f),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              f.text.trim(),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: context.fushiType.bodyLarge.copyWith(
                height: 1.7,
                color: cs.onSurface,
              ),
            ),
            if (place != null && place.isNotEmpty)
              Text(
                place,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.bodySmall.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 「上次读到」：到当前页为止的最后几页，末一张就是当前页。
class BookDetailRecentPagesSection extends StatelessWidget {
  const BookDetailRecentPagesSection({
    required this.pages,
    required this.onOpenPage,
    super.key,
  });

  final BookReadPages pages;

  /// 0 起计的页下标。
  final ValueChanged<int> onOpenPage;

  @override
  Widget build(BuildContext context) {
    const double gap = 14;
    final int read = pages.files.length;
    return _box(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          BookDetailSectionTitle(
            t.book_detail_pages_heading,
            trailing: t.book_detail_pages_read,
            trailingKey: const ValueKey<String>('book-detail-pages-read'),
            onTrailing: () => unawaited(
              Navigator.of(context).push(
                adaptivePageRoute<void>(
                  context: context,
                  builder: (_) =>
                      BookReadPagesPage(pages: pages, onOpenPage: onOpenPage),
                ),
              ),
            ),
          ),
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints box) {
              final int slots = ((box.maxWidth + gap) / (96 + gap))
                  .floor()
                  .clamp(3, _kRecentPages);
              final int first = math.max(0, read - slots);
              final double width = math.min(
                116,
                (box.maxWidth - gap * (slots - 1)) / slots,
              );
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (int i = first; i < read; i++) ...<Widget>[
                    if (i > first) const SizedBox(width: gap),
                    SizedBox(
                      width: width,
                      child: _PageThumb(
                        file: pages.files[i],
                        index: i,
                        current: i == read - 1,
                        onTap: () => onOpenPage(i),
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _PageThumb extends StatelessWidget {
  const _PageThumb({
    required this.file,
    required this.index,
    required this.current,
    required this.onTap,
  });

  final File file;
  final int index;
  final bool current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return BookDetailTap(
      key: ValueKey<String>('book-detail-page-$index'),
      onTap: onTap,
      child: Column(
        children: <Widget>[
          Container(
            foregroundDecoration: BoxDecoration(
              borderRadius: const BorderRadius.all(
                Radius.circular(FushiM3eShape.extraSmall),
              ),
              border: Border.all(
                color: current ? cs.primary : cs.outlineVariant,
                width: current ? 3 : 1,
              ),
            ),
            child: ClipRRect(
              borderRadius: const BorderRadius.all(
                Radius.circular(FushiM3eShape.extraSmall),
              ),
              child: AspectRatio(
                aspectRatio: 0.7,
                child: Image(
                  image: resizedFileImage(file, width: 320),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) =>
                      ColoredBox(color: cs.surfaceContainer),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            t.book_detail_page_number(n: index + 1),
            maxLines: 1,
            style: context.fushiType.bodySmall.copyWith(
              fontWeight: current ? FontWeight.w700 : null,
              color: current ? cs.primary : cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 「读过的页面」：读过的每一页（没读到的不在里面，不剧透），点一页从那里打开。
class BookReadPagesPage extends StatelessWidget {
  const BookReadPagesPage({
    required this.pages,
    required this.onOpenPage,
    super.key,
  });

  final BookReadPages pages;
  final ValueChanged<int> onOpenPage;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiPageScaffold(
      title: t.book_detail_pages_read,
      body: Builder(
        builder: (BuildContext context) => FushiEntranceScope(
          child: GridView.builder(
            padding:
                EdgeInsets.all(tokens.spacing.page) +
                MediaQuery.paddingOf(context),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 150,
              mainAxisSpacing: 14,
              crossAxisSpacing: 14,
              // 页图 0.7 + 页码一行。
              childAspectRatio: 0.58,
            ),
            itemCount: pages.files.length,
            itemBuilder: fushiStaggeredItemBuilder(
              (BuildContext context, int i) => Align(
                alignment: Alignment.topCenter,
                child: _PageThumb(
                  file: pages.files[i],
                  index: i,
                  current: i == pages.files.length - 1,
                  onTap: () => onOpenPage(i),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 在线作品的「更新」：两个开关。
class BookDetailSwitches extends StatelessWidget {
  const BookDetailSwitches({required this.items, super.key});

  final List<
    ({Key key, String label, bool value, ValueChanged<bool>? onChanged})
  >
  items;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      BookDetailSectionTitle(t.book_detail_updates_heading, top: 0),
      for (final ({
            Key key,
            String label,
            bool value,
            ValueChanged<bool>? onChanged,
          })
          item
          in items)
        MergeSemantics(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(item.label, style: context.fushiType.bodyLarge),
                ),
                const SizedBox(width: 12),
                FushiSwitch(
                  key: item.key,
                  value: item.value,
                  onChanged: item.onChanged,
                ),
              ],
            ),
          ),
        ),
    ],
  );
}
