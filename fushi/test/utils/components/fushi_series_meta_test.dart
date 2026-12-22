import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_series_meta.dart';
import 'package:fushi_core/fushi_core.dart'
    show CollectionScrapeMetaRow, ItemScrapeMetaRow, MediaKind;
import 'package:material_ui/material_ui.dart';

/// 系列元数据（合集详情页 hero / 视频首页主卡同一份）：标签解析、年份解析、
/// 「有没有资料」判据与合集资料的合并口径。
void main() {
  CollectionScrapeMetaRow scrape({
    String? airDate,
    double? rating,
    String? tagsJson,
  }) => CollectionScrapeMetaRow(
    collectionId: 1,
    source: 'anilist',
    subjectId: '1',
    title: 'x',
    airDate: airDate,
    rating: rating,
    tagsJson: tagsJson,
    scrapedAt: DateTime(2026, 11, 16),
  );

  test('合集资料：标签前四个 / 评分 / 年份', () {
    final FushiSeriesMeta? meta = collectionSeriesMeta(
      scrape: scrape(
        airDate: '2014-04-01',
        rating: 8.8,
        tagsJson:
            '[{"name":"日常"},{"name":"喜剧"},{"name":"校园"},{"name":"奇幻"},'
            '{"name":"冒险"}]',
      ),
      backdrop: null,
    );
    expect(meta, isNotNull);
    expect(meta!.genres, <String>['日常', '喜剧', '校园', '奇幻']);
    expect(meta.rating, 8.8);
    expect(meta.year, 2014);
  });

  test('单本资料与合集同一口径', () {
    final FushiSeriesMeta? meta = itemSeriesMeta(
      scrape: ItemScrapeMetaRow(
        mediaType: MediaKind.epub.dbValue,
        entryKey: 'b',
        source: 'bangumi',
        airDate: '2019-07-01',
        rating: 7.6,
        tagsJson: '[{"name":"奇幻"},{"name":"冒险"}]',
        scrapedAt: 1,
      ),
      backdrop: null,
    );
    expect(meta!.genres, <String>['奇幻', '冒险']);
    expect(meta.rating, 7.6);
    expect(meta.year, 2019);
    expect(itemSeriesMeta(scrape: null, backdrop: null), isNull);
  });

  test('没有刮削资料也没有背景图 → null', () {
    expect(collectionSeriesMeta(scrape: null, backdrop: null), isNull);
  });

  test('只有背景图也算系列：资料字段都为空', () {
    final FushiSeriesMeta? meta = collectionSeriesMeta(
      scrape: null,
      backdrop: MemoryImage(Uint8List(1)),
    );
    expect(meta, isNotNull);
    expect(meta!.backdrop, isNotNull);
    expect(meta.genres, isEmpty);
    expect(meta.rating, isNull);
    expect(meta.year, isNull);
  });

  test('标签 JSON 坏 / 非数组 → 空表；评分 ≤0 不画', () {
    expect(fushiScrapeTagNames('{bad', limit: 2), isEmpty);
    expect(fushiScrapeTagNames('{"a":1}', limit: 2), isEmpty);
    expect(
      collectionSeriesMeta(scrape: scrape(rating: 0), backdrop: null)!.rating,
      isNull,
    );
  });

  test('年份解析：裸年份 / 残缺日期可读，1900 以前当脏数据', () {
    expect(fushiScrapeYear('2014'), 2014);
    expect(fushiScrapeYear(' 2014-04 '), 2014);
    expect(fushiScrapeYear('1800-01-01'), isNull);
    expect(fushiScrapeYear('unknown'), isNull);
  });

  group('withMissingArt（BUG-5924：服务器图只补空位）', () {
    final ImageProvider scrapedBackdrop = MemoryImage(Uint8List(1));
    final ImageProvider scrapedLogo = MemoryImage(Uint8List(2));
    final ImageProvider serverBackdrop = MemoryImage(Uint8List(3));
    final ImageProvider serverLogo = MemoryImage(Uint8List(4));

    test('空资料：背景 / logo 都由服务器补上，补进的背景当无字图', () {
      final FushiSeriesMeta meta = const FushiSeriesMeta().withMissingArt(
        backdrop: serverBackdrop,
        logo: serverLogo,
      );
      expect(meta.backdrop, same(serverBackdrop));
      expect(meta.logo, same(serverLogo));
      expect(meta.backdropHasText, isFalse);
    });

    test('本机刮削的图不被换掉，其余字段原样', () {
      final FushiSeriesMeta scraped = FushiSeriesMeta(
        backdrop: scrapedBackdrop,
        backdropHasText: true,
        genres: const <String>['日常'],
        rating: 8.8,
        year: 2014,
      );
      final FushiSeriesMeta meta = scraped.withMissingArt(
        backdrop: serverBackdrop,
        logo: serverLogo,
      );
      expect(meta.backdrop, same(scrapedBackdrop));
      expect(meta.backdropHasText, isTrue, reason: '保留原背景图自己的旗子');
      expect(meta.logo, same(serverLogo), reason: '只补空着的 logo');
      expect(meta.genres, scraped.genres);
      expect(meta.rating, 8.8);
      expect(meta.year, 2014);
    });

    test('都有或都不补时原样返回同一个对象', () {
      final FushiSeriesMeta full = FushiSeriesMeta(
        backdrop: scrapedBackdrop,
        logo: scrapedLogo,
      );
      expect(
        full.withMissingArt(backdrop: serverBackdrop, logo: serverLogo),
        same(full),
      );
      const FushiSeriesMeta empty = FushiSeriesMeta();
      expect(empty.withMissingArt(), same(empty));
    });
  });

  // BUG-6012 审查：合集有资料行（Bangumi 刮过）但没有背景图时，「获取各卷封面与
  // 横幅」贴在每卷上的横幅必须经借来那卷显示。
  group('fushiCollectionSeriesInfo（合集资料 + 借来那卷）', () {
    final ImageProvider ownBackdrop = MemoryImage(Uint8List(1));
    final ImageProvider lentBackdrop = MemoryImage(Uint8List(2));
    final FushiSeriesInfo lent = (
      meta: FushiSeriesMeta(
        backdrop: lentBackdrop,
        backdropHasText: true,
        rating: 1,
      ),
      summary: 'lent summary',
    );

    test('合集没有资料：整份用借来的', () {
      expect(
        fushiCollectionSeriesInfo(own: null, borrowed: () => lent),
        same(lent),
      );
    });

    test('合集有背景图：只用自己的，不去借', () {
      final FushiSeriesInfo own = (
        meta: FushiSeriesMeta(backdrop: ownBackdrop, rating: 5),
        summary: 'own summary',
      );
      expect(
        fushiCollectionSeriesInfo(own: own, borrowed: () => fail('不该借')),
        same(own),
      );
    });

    test('合集有资料行但没有背景图：资料 / 简介用自己的，背景图借成员的', () {
      final FushiSeriesMeta ownMeta = collectionSeriesMeta(
        scrape: scrape(
          airDate: '2014-04-01',
          rating: 8.8,
          tagsJson: '[{"name":"日常"}]',
        ),
        backdrop: null,
      )!;
      final FushiSeriesInfo merged = fushiCollectionSeriesInfo(
        own: (meta: ownMeta, summary: 'own summary'),
        borrowed: () => lent,
      )!;
      expect(merged.meta.backdrop, same(lentBackdrop));
      expect(merged.meta.backdropHasText, isTrue);
      expect(merged.meta.rating, ownMeta.rating);
      expect(merged.meta.year, 2014);
      expect(merged.summary, 'own summary');
    });

    test('合集没有背景图、借来的也没有：保持自己的', () {
      const FushiSeriesInfo own = (
        meta: FushiSeriesMeta(rating: 5),
        summary: null,
      );
      expect(
        fushiCollectionSeriesInfo(
          own: own,
          borrowed: () =>
              (meta: const FushiSeriesMeta(rating: 1), summary: null),
        ),
        same(own),
      );
      expect(
        fushiCollectionSeriesInfo(own: own, borrowed: () => null),
        same(own),
      );
    });
  });
}
