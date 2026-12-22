import 'dart:convert';

import 'package:fushi_core/fushi_core.dart'
    show CollectionScrapeMetaRow, ItemScrapeMetaRow;
import 'package:material_ui/material_ui.dart';

// =============================================================================
// 有刮削元数据的条目 / 合集的系列元数据：与媒体无关的 [FushiSeriesMeta]。各库只负责
// 从自己的表里取数，取标签 / 年份 / 背景图的口径只写这一份（2026-11-16 所有者：
// 「涉及到刮削的都应该复用」）。合集详情页 hero 与视频首页主卡用它。
// =============================================================================

/// 系列元数据（与媒体类型无关）。没有的项为 null，调用方整项不画。
@immutable
class FushiSeriesMeta {
  const FushiSeriesMeta({
    this.backdrop,
    this.logo,
    this.genres = const <String>[],
    this.rating,
    this.year,
    this.backdropHasText = false,
  });

  /// 无字横版背景图。
  final ImageProvider? backdrop;

  /// 标题艺术字。
  final ImageProvider? logo;

  /// [backdrop] 本身印着片名（只有带字的背景图可用：TMDB 语言标签非空的
  /// backdrop、title card 一类）。为 true 时原图里的字就是标题，调用方不再叠一份
  /// [logo]（2026-11-20 用户拍板设计稿 #3：宁可少一份也不出现两份）。
  final bool backdropHasText;

  /// 类型 / 评分（>0）/ 年份：详情页 hero 把它们画成分开的信息胶囊。
  final List<String> genres;
  final double? rating;
  final int? year;

  /// 换一张背景图，其余字段原样；[backdropHasText] 跟着新图给（默认无字）。
  FushiSeriesMeta withBackdrop(
    ImageProvider backdrop, {
    bool backdropHasText = false,
  }) => FushiSeriesMeta(
    backdrop: backdrop,
    backdropHasText: backdropHasText,
    logo: logo,
    genres: genres,
    rating: rating,
    year: year,
  );

  /// 只补空位的背景图 / logo：已有的（本机刮削的）一律不换，[backdrop] / [logo]
  /// 只填进原本为 null 的槽。补进的背景图是外部来源的无字图（[backdropHasText] 为
  /// false）；原有背景图保留它自己的旗子。两项都补不了时原样返回。
  FushiSeriesMeta withMissingArt({
    ImageProvider? backdrop,
    ImageProvider? logo,
  }) {
    final bool addBackdrop = this.backdrop == null && backdrop != null;
    final bool addLogo = this.logo == null && logo != null;
    if (!addBackdrop && !addLogo) return this;
    return FushiSeriesMeta(
      backdrop: addBackdrop ? backdrop : this.backdrop,
      backdropHasText: addBackdrop ? false : backdropHasText,
      logo: addLogo ? logo : this.logo,
      genres: genres,
      rating: rating,
      year: year,
    );
  }
}

/// 刮削标签 JSON（`[{"name":"日常","count":1234}]`，按热度降序）的前 [limit]
/// 个名字；解析失败 / 没有为空表。`CollectionScrapeMeta.tagsJson` 与
/// `VideoScrapeMeta.tagsJson` 同形。
List<String> fushiScrapeTagNames(String? json, {required int limit}) {
  if (json == null || json.isEmpty) return const <String>[];
  try {
    final Object? decoded = jsonDecode(json);
    if (decoded is! List<Object?>) return const <String>[];
    return <String>[
      for (final Object? tag in decoded)
        if (tag is Map<String, Object?> &&
            tag['name'] is String &&
            (tag['name']! as String).isNotEmpty)
          tag['name']! as String,
    ].take(limit).toList(growable: false);
  } on FormatException {
    return const <String>[];
  }
}

/// 刮削日期（`YYYY-MM-DD` / `YYYY-MM` / 裸年份 `YYYY`）→ 年份；解析不出或早于
/// 1900（脏数据）为 null。
int? fushiScrapeYear(String? date) {
  if (date == null) return null;
  final RegExpMatch? m = RegExp(r'^(\d{4})').firstMatch(date.trim());
  if (m == null) return null;
  final int year = int.parse(m.group(1)!);
  return year >= 1900 ? year : null;
}

/// 普通合集（书 / 漫画等，没有视频那套作品级资料）的系列元数据：合集有刮削资料
/// 行或横版背景图时非 null，否则 null。
FushiSeriesMeta? collectionSeriesMeta({
  required CollectionScrapeMetaRow? scrape,
  required ImageProvider? backdrop,
  ImageProvider? logo,
}) => _scrapeSeriesMeta(
  hasScrape: scrape != null,
  airDate: scrape?.airDate,
  rating: scrape?.rating,
  tagsJson: scrape?.tagsJson,
  backdrop: backdrop,
  logo: logo,
);

/// 合集的系列资料（元数据 + 简介）。
typedef FushiSeriesInfo = ({FushiSeriesMeta meta, String? summary});

/// 合集自己的系列资料 [own] 与借来的成员资料（[borrowed]，通常是最前那卷的
/// [itemSeriesMeta]）的合并（合集详情页 hero）：
/// - [own] 为 null（合集没刮削过、也没有背景图）：整份用借来的；
/// - [own] 有背景图：只用 [own]；
/// - [own] 有资料行但没有背景图（例如 Bangumi 刮过的合集）：文字资料 / logo / 简介
///   仍是 [own] 的，背景图借成员的——「获取各卷封面与横幅」的系列横幅就贴在每卷的
///   背景图上（BUG-6012），合集有资料行不能让它消失。
///
/// [borrowed] 只在需要时调用一次。
FushiSeriesInfo? fushiCollectionSeriesInfo({
  required FushiSeriesInfo? own,
  required FushiSeriesInfo? Function() borrowed,
}) {
  if (own == null) return borrowed();
  if (own.meta.backdrop != null) return own;
  final FushiSeriesMeta? lent = borrowed()?.meta;
  final ImageProvider? backdrop = lent?.backdrop;
  if (lent == null || backdrop == null) return own;
  return (
    meta: own.meta.withBackdrop(
      backdrop,
      backdropHasText: lent.backdropHasText,
    ),
    summary: own.summary,
  );
}

/// 单个条目（书 / 漫画 / 字幕书 / 游戏，`item_scrape_meta` + `item_images`）的
/// 系列元数据，与 [collectionSeriesMeta] 同一口径：有刮削资料行或横版背景图时
/// 非 null，否则 null。
FushiSeriesMeta? itemSeriesMeta({
  required ItemScrapeMetaRow? scrape,
  required ImageProvider? backdrop,
  ImageProvider? logo,
}) => _scrapeSeriesMeta(
  hasScrape: scrape != null,
  airDate: scrape?.airDate,
  rating: scrape?.rating,
  tagsJson: scrape?.tagsJson,
  backdrop: backdrop,
  logo: logo,
);

/// [collectionSeriesMeta] / [itemSeriesMeta] 的共同实现（两张刮削表同形字段）。
FushiSeriesMeta? _scrapeSeriesMeta({
  required bool hasScrape,
  required String? airDate,
  required double? rating,
  required String? tagsJson,
  required ImageProvider? backdrop,
  required ImageProvider? logo,
}) {
  if (!hasScrape && backdrop == null) return null;
  return FushiSeriesMeta(
    backdrop: backdrop,
    logo: logo,
    genres: fushiScrapeTagNames(tagsJson, limit: 4),
    rating: rating != null && rating > 0 ? rating : null,
    year: fushiScrapeYear(airDate),
  );
}
