import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transparent_image/transparent_image.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/collections/collection_art_scrape.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/pages/implementations/media_collection_grid_detail_page.dart';
import 'package:fushi/src/utils/components/fushi_series_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/cover_image.dart' show resizedFileImage;
import 'package:path/path.dart' as p;

import '../helpers/pump_real_until.dart';

/// 合集详情页头部（重设计外壳）：有横版背景图时是海报 hero（背景带、斜放封面、标题、
/// 「共 N 项」、胶囊、简介在同一块里）；没有背景图时是平铺的一行资料（用户 2026-12-23
/// 「左边那个直接移除、全部平铺」），宽屏连同搜索 / 视图动作排在一行。
void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.zhCn);
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> pumpDetail(
    WidgetTester tester,
    FushiDatabase db,
    MediaCollectionRow collection, {
    CollectionArtScrape? artScrape,
    ({FushiSeriesMeta meta, String? summary})? Function()?
    collectionSeriesFallback,
    Listenable? memberInfoRefresh,
    Future<bool> Function()? onPickBanner,
    double width = 1400,
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = Size(width, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: theme,
          home: MediaCollectionGridDetailPage(
            database: db,
            collection: collection,
            memberCardBuilder:
                (
                  String mediaType,
                  String entryKey, {
                  VoidCallback? onRemoveFromCollection,
                }) => Text(entryKey),
            onChanged: () {},
            artScrape: artScrape,
            collectionSeriesFallback: collectionSeriesFallback,
            memberInfoRefresh: memberInfoRefresh,
            onPickBanner: onPickBanner,
          ),
        ),
      ),
    );
    // `_reload` 里背景图存在性走真实文件 IO，fakeAsync 里不会完成（加载转圈
    // 一直转，pumpAndSettle 等不到头）：交替推进假时钟（drift 查询）与真实
    // 异步（文件探测），直到合集信息块出现（加载完成）再收尾。
    final Finder hero = find.byKey(
      const ValueKey<String>('collection_detail_poster_hero'),
    );
    await pumpRealUntil(
      tester,
      () => hero.evaluate().isNotEmpty,
      what: 'hero.evaluate().isNotEmpty',
      realStep: const Duration(milliseconds: 20),
      pumpStep: const Duration(milliseconds: 20),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('有背景图 + 刮削资料：背景带 / 封面 / 胶囊 / 简介在同一个海报 hero 里', (
    WidgetTester tester,
  ) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final Directory dir = Directory.systemTemp.createTempSync(
      'fushi_detail_banner',
    );
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final int cid = await db.createMediaCollection('M Series');
    await db.addToCollection(cid, MediaKind.epub, 'u1');
    await db.upsertCollectionScrapeMeta(
      CollectionScrapeMetaCompanion.insert(
        collectionId: Value<int>(cid),
        source: 'bangumi',
        subjectId: '1',
        title: 'M Series',
        summary: const Value<String?>('一段刮削简介。'),
        airDate: const Value<String?>('2014-04-01'),
        rating: const Value<double?>(8.8),
        tagsJson: const Value<String?>(
          '[{"name":"日常","count":9},{"name":"喜剧","count":5}]',
        ),
        scrapedAt: DateTime(2026, 11, 16),
      ),
    );
    final File backdrop = File(p.join(dir.path, 'backdrop.png'))
      ..writeAsBytesSync(kTransparentImage);
    await db.replaceMediaImagesForCollection(cid, <MediaImagesCompanion>[
      MediaImagesCompanion.insert(
        collectionId: Value<int?>(cid),
        kind: MediaImageKind.backdrop.dbValue,
        path: rootRegistry.toStored(p.join(dir.path, 'gone.png')),
      ),
      MediaImagesCompanion.insert(
        collectionId: Value<int?>(cid),
        kind: MediaImageKind.backdrop.dbValue,
        position: const Value<int>(1),
        path: rootRegistry.toStored(backdrop.path),
      ),
    ]);
    final MediaCollectionRow collection = (await db.getMediaCollectionById(
      cid,
    ))!;
    await pumpDetail(tester, db, collection);

    final Finder heroKey = find.byKey(
      const ValueKey<String>('collection_detail_poster_hero'),
    );
    expect(heroKey, findsOneWidget);
    final Finder hero = find.descendant(
      of: heroKey,
      matching: find.byType(MediaPosterDetailHero),
    );
    expect(hero, findsOneWidget);
    // 首张（position 0）文件不在，退到下一张还在的。
    final ImageProvider? art = tester
        .widget<MediaPosterDetailHero>(hero)
        .backdrop;
    expect(art, isA<ResizeImage>());
    final ImageProvider inner = (art! as ResizeImage).imageProvider;
    expect((inner as FileImage).file.path, backdrop.path);
    // 背景带与封面在同一个 hero 里。
    for (final String key in <String>[
      'collection-hero-backdrop',
      'collection_detail_header_cover',
      'collection_detail_hero_meta',
      'collection_detail_edit_tags',
    ]) {
      expect(
        find.descendant(
          of: heroKey,
          matching: find.byKey(ValueKey<String>(key)),
        ),
        findsOneWidget,
        reason: key,
      );
    }
    expect(find.text(t.collection_detail_kicker), findsOneWidget);
    expect(find.text('★ 8.8'), findsOneWidget);
    expect(find.text('2014'), findsOneWidget);
    expect(find.text('日常'), findsOneWidget);
    expect(find.text('喜剧'), findsOneWidget);
    expect(find.textContaining('一段刮削简介。'), findsWidgets);
    // 旧的分开两块已退役。
    expect(
      find.byKey(const ValueKey<String>('collection_detail_scrape_banner')),
      findsNothing,
    );
  });

  testWidgets('没有背景图：平铺头部，不画海报 hero、不重复封面，统计与搜索同一行', (
    WidgetTester tester,
  ) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final int cid = await db.createMediaCollection('Plain');
    await db.addToCollection(cid, MediaKind.epub, 'u1');
    final MediaCollectionRow collection = (await db.getMediaCollectionById(
      cid,
    ))!;
    await pumpDetail(tester, db, collection);

    final Finder header = find.byKey(
      const ValueKey<String>('collection_detail_poster_hero'),
    );
    expect(header, findsOneWidget);
    expect(find.byType(MediaPosterDetailHero), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('collection_detail_header_cover')),
      findsNothing,
    );
    // 宽屏：合集名在页头那一行从一开始就看得见，正文不再重复一行。
    expect(find.text('Plain'), findsOneWidget);
    expect(
      tester
          .widget<Opacity>(
            find
                .ancestor(
                  of: find.text('Plain'),
                  matching: find.byType(Opacity),
                )
                .first,
          )
          .opacity,
      1,
    );
    final Rect stats = tester.getRect(
      find.byKey(const ValueKey<String>('collection_detail_hero_meta')),
    );
    final Rect search = tester.getRect(
      find.byKey(const ValueKey<String>('collection_detail_search')),
    );
    expect(stats.center.dy, moreOrLessEquals(search.center.dy, epsilon: 1));
    expect(
      find.descendant(
        of: header,
        matching: find.byKey(
          const ValueKey<String>('collection_detail_edit_tags'),
        ),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面宽屏资料只有一行但比工具高：搜索与动作仍和资料同一中线', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final int cid = await db.createMediaCollection('Plain');
    await db.addToCollection(cid, MediaKind.epub, 'u1');
    await pumpDetail(
      tester,
      db,
      (await db.getMediaCollectionById(cid))!,
      // 行高撑大，让这一行资料高过工具（40）又不到两行。
      theme: ThemeData(
        textTheme: const TextTheme(
          bodyMedium: TextStyle(fontSize: 14, height: 3.4),
        ),
      ),
    );

    Rect rect(String key) =>
        tester.getRect(find.byKey(ValueKey<String>(key)).first);
    final Rect stats = rect('collection_detail_hero_meta');
    final Rect search = rect('collection_detail_search');
    final Rect select = rect('collection_detail_select');
    expect(
      stats.height,
      greaterThan(math.max(search.height, select.height)),
      reason: '前提：一行资料比工具高',
    );
    expect(search.center.dy, moreOrLessEquals(stats.center.dy, epsilon: 1));
    expect(select.center.dy, moreOrLessEquals(stats.center.dy, epsilon: 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('宽屏标签折成好几行：搜索与动作停在第一行，不悬在半腰', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final int cid = await db.createMediaCollection('Tagged');
    await db.addToCollection(cid, MediaKind.epub, 'u1');
    for (int i = 0; i < 24; i++) {
      final int tag = await db.createTag('一个比较长的标签 $i', 0xFF3F51B5);
      await db.addTagToCollection(cid, tag);
    }
    await pumpDetail(tester, db, (await db.getMediaCollectionById(cid))!);

    Rect rect(String key) =>
        tester.getRect(find.byKey(ValueKey<String>(key)).first);
    final Rect header = rect('collection_detail_poster_hero');
    final Rect stats = rect('collection_detail_hero_meta');
    final Rect search = rect('collection_detail_search');
    final Rect select = rect('collection_detail_select');
    final Rect tags = rect('collection_detail_tag_row');
    expect(tags.height, greaterThan(search.height * 2), reason: '标签要真折了好几行');
    expect(select.top, moreOrLessEquals(stats.top, epsilon: 4));
    expect(search.center.dy, moreOrLessEquals(select.center.dy, epsilon: 1));
    expect(search.bottom, lessThan(header.center.dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏页头合集名省略后，悬停看得到全名；放得下时不挂提示', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    Finder tooltip(String name) => find.byWidgetPredicate(
      (Widget w) => w is FushiTooltip && w.message == name,
    );
    final int shortId = await db.createMediaCollection('Short');
    await db.addToCollection(shortId, MediaKind.epub, 'u1');
    await pumpDetail(tester, db, (await db.getMediaCollectionById(shortId))!);
    expect(tooltip('Short'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    final String name = '很长很长的一个合集名字' * 12;
    final int cid = await db.createMediaCollection(name);
    await db.addToCollection(cid, MediaKind.epub, 'u1');
    await pumpDetail(tester, db, (await db.getMediaCollectionById(cid))!);
    expect(tooltip(name), findsOneWidget);
    expect(find.text(name), findsOneWidget);

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(tooltip(name)));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text(name), findsNWidgets(2), reason: '气泡里是全名');
  });

  testWidgets('页头图片动作与删除在 Apple 外观下各是各的字形', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final int cid = await db.createMediaCollection('Icons');
    await db.addToCollection(cid, MediaKind.epub, 'u1');
    await pumpDetail(
      tester,
      db,
      (await db.getMediaCollectionById(cid))!,
      onPickBanner: () async => false,
      artScrape: CollectionArtScrape(
        database: db,
        thumbnailsDirectory: Directory.systemTemp,
        servicesEnabled: () => true,
      ),
    );
    final List<IconData> glyphs = <IconData>[
      for (final String key in <String>[
        'collection_detail_rename',
        'collection_detail_header_save_order',
        'collection_detail_header_banner',
        'collection_detail_art_scrape',
        'collection_detail_art_clear',
        'collection_detail_delete',
      ])
        fushiAppleIcon(
          tester
              .widget<FushiIconButton>(find.byKey(ValueKey<String>(key)))
              .icon,
        )!,
    ];
    expect(glyphs.toSet(), hasLength(glyphs.length), reason: '$glyphs');
  });

  for (final double width in <double>[360, 600, 760, 1000, 1600]) {
    testWidgets('平铺头部在 $width 宽不溢出，成员铺满整行', (WidgetTester tester) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final int cid = await db.createMediaCollection('很长很长的一个合集名字' * 3);
      for (int i = 0; i < 5; i++) {
        await db.addToCollection(cid, MediaKind.epub, 'u$i');
      }
      final MediaCollectionRow collection = (await db.getMediaCollectionById(
        cid,
      ))!;
      await pumpDetail(tester, db, collection, width: width);
      expect(tester.takeException(), isNull);
      final Rect first = tester.getRect(find.text('u0'));
      expect(first.left, lessThan(60));
    });
  }

  // BUG-6012：「获取各卷封面与横幅」的横幅贴在每卷的背景图上（item_images），合集页
  // 经书架借来的那卷（collectionSeriesFallback）显示，不再另读刮削层的第二份横幅。
  // 书架映射重载后经 memberInfoRefresh 通知，打开着的详情页即时重算。
  group('获取的横幅经借来那卷的背景图显示（单一真相）', () {
    late Directory thumbs;

    setUp(() {
      thumbs = Directory.systemTemp.createTempSync('fushi_detail_art_banner');
    });
    tearDown(() {
      try {
        thumbs.deleteSync(recursive: true);
      } catch (_) {}
    });

    // 没有背景图时头部是平铺资料，没有海报 hero。
    ImageProvider? heroBackdrop(WidgetTester tester) => tester
        .widgetList<MediaPosterDetailHero>(find.byType(MediaPosterDetailHero))
        .firstOrNull
        ?.backdrop;

    String? backdropPath(ImageProvider? image) => image == null
        ? null
        : ((image as ResizeImage).imageProvider as FileImage).file.path;

    Future<MediaCollectionRow> seedCollection(FushiDatabase db) async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'k1',
          uid: const Value<String>('u1'),
          title: 'k1',
          epubPath: '/x/k1.cbz',
          extractDir: rootRegistry.toStored('/x/k1'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1000,
        ),
      );
      final int cid = await db.createMediaCollection('Banner Series');
      await db.addToCollection(cid, MediaKind.epub, 'u1');
      return (await db.getMediaCollectionById(cid))!;
    }

    testWidgets('借来那卷的背景图变了（获取 / 清除后书架重载）：hero 背景带跟着变', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final MediaCollectionRow collection = await seedCollection(db);
      final File banner = File(p.join(thumbs.path, 'epub_shared_banner.png'))
        ..writeAsBytesSync(kTransparentImage);
      String? memberBackdrop;
      final ValueNotifier<int> refresh = ValueNotifier<int>(0);
      addTearDown(refresh.dispose);
      await pumpDetail(
        tester,
        db,
        collection,
        collectionSeriesFallback: () {
          final String? path = memberBackdrop;
          return path == null
              ? null
              : (
                  meta: FushiSeriesMeta(backdrop: resizedFileImage(File(path))),
                  summary: null,
                );
        },
        memberInfoRefresh: refresh,
      );
      expect(heroBackdrop(tester), isNull);

      memberBackdrop = banner.path;
      refresh.value++;
      await tester.pump();
      expect(backdropPath(heroBackdrop(tester)), banner.path);

      memberBackdrop = null;
      refresh.value++;
      await tester.pump();
      expect(heroBackdrop(tester), isNull);
    });

    // BUG-6012 审查：Bangumi 刮过的合集有资料行、没有背景图——获取贴在每卷上的
    // 横幅仍要经借来那卷显示（资料与简介用合集自己的）。
    testWidgets('合集有资料行但没有背景图：背景带借那卷的，简介用自己的', (WidgetTester tester) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final MediaCollectionRow collection = await seedCollection(db);
      await db.upsertCollectionScrapeMeta(
        CollectionScrapeMetaCompanion.insert(
          collectionId: Value<int>(collection.id),
          source: 'bangumi',
          subjectId: '7',
          title: 'Banner Series',
          summary: const Value<String?>('合集自己的简介。'),
          scrapedAt: DateTime(2026, 11, 27),
        ),
      );
      final File banner = File(p.join(thumbs.path, 'epub_shared_banner.png'))
        ..writeAsBytesSync(kTransparentImage);
      await pumpDetail(
        tester,
        db,
        collection,
        collectionSeriesFallback: () => (
          meta: FushiSeriesMeta(backdrop: resizedFileImage(banner)),
          summary: '那一卷的简介。',
        ),
      );
      expect(backdropPath(heroBackdrop(tester)), banner.path);
      expect(find.textContaining('合集自己的简介。'), findsWidgets);
      expect(find.textContaining('那一卷的简介。'), findsNothing);
    });

    testWidgets('合集自己的背景图优先于借来那卷的', (WidgetTester tester) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final MediaCollectionRow collection = await seedCollection(db);
      final File own = File(p.join(thumbs.path, 'own.png'))
        ..writeAsBytesSync(kTransparentImage);
      final File banner = File(p.join(thumbs.path, 'banner.png'))
        ..writeAsBytesSync(kTransparentImage);
      await db.replaceMediaImagesForCollection(
        collection.id,
        <MediaImagesCompanion>[
          MediaImagesCompanion.insert(
            collectionId: Value<int?>(collection.id),
            kind: MediaImageKind.backdrop.dbValue,
            path: rootRegistry.toStored(own.path),
          ),
        ],
      );
      await pumpDetail(
        tester,
        db,
        collection,
        collectionSeriesFallback: () => (
          meta: FushiSeriesMeta(backdrop: resizedFileImage(banner)),
          summary: null,
        ),
      );
      expect(backdropPath(heroBackdrop(tester)), own.path);
    });
  });
}
