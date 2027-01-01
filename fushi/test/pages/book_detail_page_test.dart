import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/item_scrape_detail.dart';
import 'package:fushi/src/media/detail/book_detail_data.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/book_detail_source.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/media/source_library/source_scan_activity.dart';
import 'package:fushi/src/pages/implementations/book_detail_page.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

/// 书 / 漫画 / 字幕书元数据详情页（2026-11-16 所有者「刮削的还得做个像视频一样的
/// 详情页展示元数据」）：与视频作品详情同一套海报面板。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  const String backdropPath = '/fixtures/book-backdrop.jpg';

  ItemScrapeMetaRow scrapedMeta() => const ItemScrapeMetaRow(
    mediaType: 'epub',
    entryKey: 'uid-1',
    source: 'bangumi',
    subjectId: '42',
    title: '魔女之旅',
    originalTitle: '魔女の旅々',
    summary: '旅人伊蕾娜周游诸国的故事。',
    airDate: '2016-11-15',
    rating: 7.8,
    ratingCount: 1234,
    tagsJson: '[{"name":"奇幻"},{"name":"冒险"},{"name":"轻小说"}]',
    detailUrl: 'https://bgm.tv/subject/42',
    scrapedAt: 1,
  );

  Future<void> pump(
    WidgetTester tester, {
    required ItemScrapeDetail detail,
    BookDetailSnapshot snapshot = const BookDetailSnapshot(
      title: '魔女之旅 1',
      author: '白石定规',
    ),
    Future<void> Function()? onOpen,
    Future<void> Function()? onScrape,
    Future<void> Function()? onBanner,
    Future<void> Function(int)? onOpenSection,
    Future<BookDetailExtras> Function()? loadExtras,
    BookDetailShelfActions Function()? shelfActions,
    Future<void> Function(MediaSourceRow)? onRescanSource,
    Future<void> Function(MediaSourceRow)? onShowSource,
    Size size = const Size(1280, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: BookDetailPage(
            snapshot: () => snapshot,
            loadDetail: () async => detail,
            onOpen: onOpen ?? () async {},
            onScrape: onScrape,
            onBanner: onBanner,
            onOpenSection: onOpenSection,
            loadExtras: loadExtras,
            shelfActions: shelfActions,
            onRescanSource: onRescanSource,
            onShowSource: onShowSource,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('已刮削：背景图 / 评分 / 类型 / 简介 / 资料行都在海报面板里', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      detail: ItemScrapeDetail(meta: scrapedMeta(), backdropPath: backdropPath),
      onScrape: () async {},
    );

    // 真横幅清晰地铺在顶部；不再走放大模糊垫底的 hero。
    expect(find.byType(MediaPosterDetailHero), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('book-detail-backdrop')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('book-detail-rating')),
        matching: find.textContaining('7.8', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('1234 人评分', findRichText: true),
      findsOneWidget,
      reason: '评分与人数只写一次',
    );
    expect(find.text('奇幻'), findsOneWidget);
    expect(find.text('冒险'), findsOneWidget);
    expect(find.text('2016'), findsOneWidget);
    expect(find.text('魔女の旅々'), findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('book-detail-summary')),
        matching: find.textContaining('旅人伊蕾娜'),
      ),
      findsWidgets,
    );
    // 卷号拆到书名下一行，和作者写在一起；资料里不再重复作者。
    expect(find.text('魔女之旅'), findsWidgets);
    expect(find.text('第 1 卷 · 白石定规'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('book-detail-facts')), findsOne);
    // 来源 + 查看条目外链；已刮削给「重新刮削」，不出未刮削提示。
    expect(
      find.byKey(const ValueKey<String>('book-detail-source-link')),
      findsOneWidget,
    );
    // 动作都带文字，不用悬停去猜。
    expect(find.text(t.book_detail_rescrape_action), findsOneWidget);
    expect(find.text('${t.book_detail_source_open} · Bangumi'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('book-detail-unscraped-hint')),
      findsNothing,
    );
  });

  testWidgets('从来源扫进来的书：写出位置，能重新扫描（扫描中转圈）和查看来源', (WidgetTester tester) async {
    const MediaSourceRow source = MediaSourceRow(
      id: 9007,
      label: 'NAS',
      mediaKind: 'book',
      transport: 'webdav',
      rootPath: 'https://me:secret@nas.example/books',
      configJson: '{"host":"nas.example","username":"me"}',
      mediaCount: 1,
      recursive: true,
      videoGroupingMode: 'series',
      isPrivate: false,
      autoScan: false,
      sortOrder: 0,
      createdAt: 1,
      lastScanId: 1,
    );
    final List<String> calls = <String>[];
    Future<void> show({BookLibrarySource? library}) => pump(
      tester,
      detail: ItemScrapeDetail.empty,
      loadExtras: () async => BookDetailExtras(librarySource: library),
      onRescanSource: (MediaSourceRow s) async => calls.add('rescan ${s.id}'),
      onShowSource: (MediaSourceRow s) async => calls.add('show ${s.id}'),
    );
    const Key rescan = ValueKey<String>('book-detail-library-source-rescan');
    const Key view = ValueKey<String>('book-detail-library-source-view');

    await show();
    expect(find.byKey(rescan), findsNothing);
    expect(find.byKey(view), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await show(
      library: const BookLibrarySource(source: source, relPath: '白石/魔女.epub'),
    );
    expect(
      find.text('WEBDAV · nas.example  https://nas.example/books/白石/魔女.epub'),
      findsOneWidget,
      reason: '账号密码都不进画面',
    );
    await tester.ensureVisible(find.byKey(view));
    await tester.tap(find.byKey(rescan));
    await tester.tap(find.byKey(view));
    await tester.pump();
    expect(calls, <String>['rescan 9007', 'show 9007']);

    // 别处（自动扫描 / 来源页）正在扫同一个来源：转圈、点不了，扫完恢复。
    final Completer<void> scan = Completer<void>();
    final Future<void> running = sourceScanActivity.run(
      9007,
      () => scan.future,
    );
    await tester.pump();
    await tester.tap(find.byKey(rescan));
    expect(calls, hasLength(2));
    scan.complete();
    await running;
    await tester.pump();
    await tester.tap(find.byKey(rescan));
    expect(calls.last, 'rescan 9007');
    expect(calls, hasLength(3));
  });

  testWidgets('未刮削：照常显示书名 / 作者，给刮削行动点并能回调', (WidgetTester tester) async {
    int scrapes = 0;
    await pump(
      tester,
      detail: ItemScrapeDetail.empty,
      onScrape: () async => scrapes++,
    );

    expect(find.text('第 1 卷 · 白石定规'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('book-detail-backdrop')),
      findsNothing,
      reason: '没有横版图就不出横幅，也不拿封面垫',
    );
    expect(
      find.byKey(const ValueKey<String>('book-detail-unscraped-hint')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('book-detail-source-link')),
      findsNothing,
    );
    final Finder cta = find.byKey(const ValueKey<String>('book-detail-scrape'));
    expect(cta, findsOneWidget);
    await tester.tap(cta);
    await tester.pump();
    expect(scrapes, 1);
  });

  testWidgets('「横幅…」：给了回调才出这一项，点了回调', (WidgetTester tester) async {
    int banners = 0;
    await pump(
      tester,
      detail: ItemScrapeDetail(meta: scrapedMeta()),
      onBanner: () async => banners++,
    );
    final Finder item = find.byKey(
      const ValueKey<String>('book-detail-banner'),
    );
    expect(item, findsOneWidget);
    expect(find.text(t.media_banner_action), findsOneWidget);
    await tester.tap(item);
    await tester.pump();
    expect(banners, 1);
  });

  testWidgets('没给横幅回调：不出「横幅…」', (WidgetTester tester) async {
    await pump(tester, detail: ItemScrapeDetail(meta: scrapedMeta()));
    expect(
      find.byKey(const ValueKey<String>('book-detail-banner')),
      findsNothing,
    );
  });

  testWidgets('刮削不可用（在线服务模块关）：不出刮削按钮与提示', (WidgetTester tester) async {
    await pump(tester, detail: ItemScrapeDetail.empty);
    expect(
      find.byKey(const ValueKey<String>('book-detail-scrape')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('book-detail-unscraped-hint')),
      findsNothing,
    );
  });

  testWidgets('主按钮 = 打开回调；有进度写「继续阅读」', (WidgetTester tester) async {
    int opens = 0;
    await pump(
      tester,
      detail: ItemScrapeDetail.empty,
      snapshot: const BookDetailSnapshot(title: '魔女之旅 1', progress: 0.46),
      onOpen: () async => opens++,
    );

    final Finder open = find.byKey(const ValueKey<String>('book-detail-open'));
    expect(open, findsOneWidget);
    expect(
      find.descendant(of: open, matching: find.text(t.book_continue_reading)),
      findsWidgets,
    );
    expect(find.text(t.book_read_progress(percent: 46)), findsOneWidget);
    await tester.tap(open);
    await tester.pump();
    expect(opens, 1);
  });

  testWidgets('读完的书：主按钮写「重读」并从头打开', (WidgetTester tester) async {
    final List<int> sections = <int>[];
    int opens = 0;
    await pump(
      tester,
      detail: ItemScrapeDetail.empty,
      snapshot: const BookDetailSnapshot(
        title: '魔女之旅 1',
        progress: 1,
        completed: true,
      ),
      onOpen: () async => opens++,
      onOpenSection: (int s) async => sections.add(s),
    );
    final Finder open = find.byKey(const ValueKey<String>('book-detail-open'));
    expect(
      find.descendant(of: open, matching: find.text(t.book_detail_read_again)),
      findsWidgets,
    );
    await tester.tap(open);
    await tester.pump();
    expect(sections, <int>[0]);
    expect(opens, 0);
  });

  testWidgets('标过读完但保存位置在中间：主按钮续读，不从头盖掉', (WidgetTester tester) async {
    final List<int> sections = <int>[];
    int opens = 0;
    await pump(
      tester,
      detail: ItemScrapeDetail.empty,
      snapshot: BookDetailSnapshot.fromShelf(
        title: '魔女之旅 1',
        markedRead: true,
        position: 4600,
        duration: 10000,
      ),
      onOpen: () async => opens++,
      onOpenSection: (int s) async => sections.add(s),
    );
    final Finder open = find.byKey(const ValueKey<String>('book-detail-open'));
    expect(
      find.descendant(of: open, matching: find.text(t.book_continue_reading)),
      findsWidgets,
    );
    expect(find.text(t.book_detail_read_again), findsNothing);
    expect(find.text(t.book_read_progress(percent: 46)), findsOneWidget);
    await tester.tap(open);
    await tester.pump();
    expect(opens, 1);
    expect(sections, isEmpty);
  });

  const BookDetailExtras extras = BookDetailExtras(
    stats: BookReadingStats(
      totalMs: 4 * 3600000,
      dayKeys: <String>['2026-12-24', '2026-12-25'],
      dayMs: <int>[0, 1800000],
      lookups: 163,
      cards: 28,
      perHour: 12000,
    ),
    remaining: Duration(hours: 3),
    totalCharacters: 148000,
    currentSectionTitle: '第六話',
    toc: <BookTocEntry>[
      BookTocEntry(
        title: '第五話',
        sectionIndex: 4,
        characters: 15000,
        state: BookTocState.read,
      ),
      BookTocEntry(
        title: '第六話',
        sectionIndex: 5,
        characters: 13000,
        state: BookTocState.current,
      ),
      BookTocEntry(
        title: '第七話',
        sectionIndex: 7,
        characters: 14000,
        state: BookTocState.unread,
      ),
    ],
  );

  // 三种版式（三栏 / 两栏 / 手机）内容齐全、不溢出（溢出会让用例直接失败）。
  for (final Size size in const <Size>[
    Size(1840, 1000),
    Size(1100, 900),
    Size(390, 844),
  ]) {
    testWidgets('${size.width.toInt()} 宽：阅读记录、目录、有声书与追踪都在', (
      WidgetTester tester,
    ) async {
      final List<int> sections = <int>[];
      final List<String> ran = <String>[];
      await pump(
        tester,
        size: size,
        detail: ItemScrapeDetail(meta: scrapedMeta()),
        snapshot: const BookDetailSnapshot(
          title: '無職転生 ～異世界行ったら本気だす～ 24【電子限定特典付き】',
          author: '理不尽な孫の手',
          progress: 0.62,
        ),
        loadExtras: () async => extras,
        onOpenSection: (int s) async => sections.add(s),
        shelfActions: () => BookDetailShelfActions(
          importAudio: () => ran.add('import'),
          hasAudio: false,
          makeAudio: () => ran.add('make'),
          track: () => ran.add('track'),
          manage: () async => ran.add('manage'),
        ),
      );
      expect(find.byType(BookDetailLayout), findsOneWidget);
      expect(find.text('62% · 第六話'), findsOneWidget);
      for (final (String key, String name) in const <(String, String)>[
        ('book-detail-import-audio', 'import'),
        ('book-detail-make-audio', 'make'),
        ('book-detail-track', 'track'),
        ('book-detail-manage', 'manage'),
      ]) {
        final Finder tile = find.byKey(ValueKey<String>(key));
        await tester.ensureVisible(tile);
        await tester.pump();
        await tester.tap(tile);
        await tester.pump(const Duration(milliseconds: 300));
        expect(ran.last, name);
      }
      final Finder chapter = find.text('第七話');
      await tester.scrollUntilVisible(
        chapter,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text(t.book_detail_toc_here), findsOneWidget);
      await tester.tap(chapter);
      await tester.pump();
      expect(sections, <int>[7]);
    });
  }

  for (final Size size in const <Size>[Size(1840, 1000), Size(390, 844)]) {
    testWidgets('${size.width.toInt()} 宽：目录按卷折叠，读到的那一卷默认展开', (
      WidgetTester tester,
    ) async {
      final List<int> sections = <int>[];
      BookTocEntry entry(
        String title,
        int section,
        int depth,
        BookTocState s,
      ) => BookTocEntry(
        title: title,
        sectionIndex: section,
        characters: 100,
        state: s,
        depth: depth,
      );
      await pump(
        tester,
        size: size,
        detail: ItemScrapeDetail(meta: scrapedMeta()),
        snapshot: const BookDetailSnapshot(title: '本', author: 'A'),
        loadExtras: () async => BookDetailExtras(
          toc: <BookTocEntry>[
            entry('第一卷', 0, 0, BookTocState.read),
            for (int i = 1; i <= 20; i++) entry('前$i', i, 1, BookTocState.read),
            entry('第二卷', 21, 0, BookTocState.current),
            entry('后1', 22, 1, BookTocState.current),
            entry('后2', 23, 1, BookTocState.unread),
          ],
        ),
        onOpenSection: (int s) async => sections.add(s),
      );
      await tester.scrollUntilVisible(
        find.text('后2'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      // 第一卷收着，第二卷展开；「读到这里」只在读到的那一章。
      expect(find.text('前1'), findsNothing);
      expect(find.text(t.book_detail_toc_here), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('后1')).dx,
        greaterThan(tester.getTopLeft(find.text('第二卷')).dx),
      );
      await tester.tap(find.text('后2'));
      await tester.pump();
      expect(sections, <int>[23]);

      // 收起第二卷：章不见了，卷名自己成为「读到这里」。
      Future<void> fold(int section) async {
        final Finder button = find.byKey(
          ValueKey<String>('book-detail-toc-fold-$section'),
        );
        await tester.ensureVisible(button);
        await tester.pump();
        await tester.tap(button);
        await tester.pump(const Duration(seconds: 1));
      }

      await fold(21);
      expect(find.text('后1'), findsNothing);
      expect(find.text(t.book_detail_toc_here), findsOneWidget);
      expect(sections, <int>[23], reason: '点箭头不跳章');

      // 展开第一卷：行数超过一屏，给「全部 N 章」，N 只数章。
      await fold(0);
      expect(find.text(t.book_detail_toc_show_all(n: 22)), findsOneWidget);
      await fold(0);
      expect(find.text('前1'), findsNothing);
      expect(find.text(t.book_detail_toc_show_all(n: 22)), findsNothing);
    });
  }

  test('itemScrapeSourceLabel：书 / 游戏源显示品牌名，手动写入不显示', () {
    expect(itemScrapeSourceLabel('bangumi'), 'Bangumi');
    expect(itemScrapeSourceLabel('dlsite'), 'DLsite');
    expect(itemScrapeSourceLabel('bgm'), 'Bangumi');
    expect(itemScrapeSourceLabel('vndb'), 'VNDB');
    expect(itemScrapeSourceLabel('manual'), isNull);
    expect(itemScrapeSourceLabel(''), isNull);
  });
}
