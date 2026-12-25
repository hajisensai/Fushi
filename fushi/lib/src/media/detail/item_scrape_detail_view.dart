import 'package:fushi_core/fushi_core.dart' show ItemScrapeMetaRow;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/item_scrape_detail.dart';
import 'package:fushi/src/media/detail/work_detail_sections.dart';
import 'package:fushi/src/utils/components/fushi_series_cover_block.dart'
    show fushiScrapeTagNames, fushiScrapeYear;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 单本刮削资料（[ItemScrapeDetail]）在详情页上的展示派生：书详情页
/// （`BookDetailPage`）与漫画作品页（`MangaSeriesPage`）**同一份**——原名、评分 /
/// 年份 / 类型 chip、简介、资料行（作者 / 发行日期 / 评分(人数) / 来源）与「查看
/// 条目」外链按钮，两页渲染逐字一致。
///
/// [keyPrefix] 给各区块的测试 key 加前缀（书详情页 `book-detail`，漫画作品页
/// `manga-series`）：`<prefix>-rating` / `<prefix>-facts` / `<prefix>-source-link`。
@immutable
class ItemScrapeDetailView {
  ItemScrapeDetailView(
    this.detail, {
    required String title,
    String? author,
    this.keyPrefix = 'book-detail',
  }) : author = _nonEmpty(author),
       originalTitle = _distinct(detail.meta?.originalTitle, title);

  final ItemScrapeDetail detail;
  final String keyPrefix;

  /// 书架侧作者（导入时读出的）；资料行的「作者」。
  final String? author;

  /// 原名；与书名相同不重复占行。
  final String? originalTitle;

  ItemScrapeMetaRow? get meta => detail.meta;

  /// 有任一刮削数据（资料行 / 背景图 / 艺术字）。
  bool get scraped => !detail.isEmpty;

  ImageProvider? get backdrop => detail.backdrop;
  ImageProvider? get logo => detail.logo;

  String? get summary => _nonEmpty(meta?.summary);

  double? get rating {
    final double? r = meta?.rating;
    return r != null && r > 0 ? r : null;
  }

  int? get year => fushiScrapeYear(meta?.airDate);

  /// 类型标签（按热度取前 [limit] 个）。
  List<String> genres({int limit = 3}) =>
      fushiScrapeTagNames(meta?.tagsJson, limit: limit);

  String? get sourceLabel => itemScrapeSourceLabel(meta?.source);

  /// 条目详情页外链（只放行 http(s)）。
  Uri? get detailUri {
    final String? v = _nonEmpty(meta?.detailUrl);
    if (v == null) return null;
    final Uri? uri = Uri.tryParse(v);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    return uri;
  }

  /// 书名下的事实：评分（带人数）、年份、类型。
  List<BookDetailMeta> metaFacts({int genreLimit = 3}) {
    final double? rating = this.rating;
    final int? year = this.year;
    final int? votes = _votes;
    return <BookDetailMeta>[
      if (rating != null)
        BookDetailMeta(
          votes == null ? '' : t.book_detail_rating_votes(count: votes),
          strong: rating.toStringAsFixed(1),
          icon: FushiIcons.filled(FushiIcons.star),
          key: ValueKey<String>('$keyPrefix-rating'),
        ),
      if (year != null) BookDetailMeta('$year'),
      for (final String genre in genres(limit: genreLimit))
        BookDetailMeta(genre),
    ];
  }

  int? get _votes => switch (meta?.ratingCount) {
    final int n when n > 0 => n,
    _ => null,
  };

  /// 资料行：发行日期、[extra]（篇幅等页面自己的事实）、来源。书名下面已经写过的
  /// （作者、评分、年份）不重复：发行日期只在比年份更精确（到月 / 日）时出。
  ///
  /// [origin] = 作品自己的在线来源，排在最前；给了它就不再写资料的来源（同名两行分不
  /// 清谁是谁，资料条目的外链在动作里）。
  List<(String, String)> facts({
    List<(String, String)> extra = const <(String, String)>[],
    String? origin,
  }) {
    final String? date = _nonEmpty(meta?.airDate);
    return <(String, String)>[
      if (origin != null) (t.book_detail_field_source, origin),
      if (date != null && (year == null || date.length > 4))
        (t.book_detail_field_release, date),
      ...extra,
      if (sourceLabel case final String label when origin == null)
        (t.book_detail_field_source, label),
    ];
  }

  /// 「资料」区块；资料行为空时 null。
  Widget? factsSection({
    List<(String, String)> extra = const <(String, String)>[],
    String? origin,
  }) {
    final List<(String, String)> facts = this.facts(
      extra: extra,
      origin: origin,
    );
    return facts.isEmpty
        ? null
        : WorkDetailFacts(
            key: ValueKey<String>('$keyPrefix-facts'),
            facts: facts,
          );
  }

  static String? _nonEmpty(String? s) {
    final String? v = s?.trim();
    return v == null || v.isEmpty ? null : v;
  }

  static String? _distinct(String? s, String other) {
    final String? v = _nonEmpty(s);
    return v == null || v == other.trim() ? null : v;
  }
}

/// 打开刮削条目外链：[launch] 是测试接缝，null = 系统浏览器。
Future<void> openItemScrapeLink(
  Uri uri, {
  Future<void> Function(Uri uri)? launch,
}) async {
  if (launch != null) return launch(uri);
  try {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Object catch (e, st) {
    ErrorLogService.instance.log(
      'item_scrape_detail',
      'open link failed: $e',
      st,
    );
  }
}
