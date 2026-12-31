import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/manga_series_page.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/manga_fushi_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/book_detail_page.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart';
import 'package:fushi/src/pages/implementations/tag_filter_sheet.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show JapaneseLanguage;
import 'package:material_ui/material_ui.dart';

import '../helpers/book_stream_overrides.dart';
import '../helpers/shell_layout.dart';
import '../helpers/shortcut_scope.dart';
import '../helpers/test_platform_services.dart';

/// 从书架打开的单本详情页 / 漫画作品页：页面开着时书架侧状态会变（重读、导入或移除
/// 有声书、读几章），也会从「同系列」走到被筛选藏掉的另一卷。这里在真书架页上走完整条
/// 路，钉住页面始终跟着书此刻的样子，而不是打开那一刻的条目。
class _RecordingAppModel extends AppModel {
  _RecordingAppModel() : super(testPlatformServices());

  /// 每次开书的跳转目标章；null = 从保存位置接着读。
  final List<int?> jumps = <int?>[];

  /// 漫画作品页开书时点名的起始页；null = 从保存位置接着读。
  final List<int?> mangaPages = <int?>[];

  @override
  Future<void> openMedia({
    required WidgetRef ref,
    required MediaSource mediaSource,
    bool killOnPop = false,
    bool pushReplacement = false,
    MediaItem? item,
    Bookmark? initialBookmarkJump,
    bool recordHistory = true,
    bool waitUntilClosed = true,
    Widget Function()? launchPageBuilder,
  }) async {
    jumps.add(initialBookmarkJump?.sectionIndex);
    if (launchPageBuilder?.call() case FushiAppUiScaleNeutralizer(
      child: final MangaFushiPage page,
    )) {
      mangaPages.add(page.initialPage);
    }
  }
}

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('fushi_shelf_book_detail');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => tempDir.path,
    );
  });
  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late _RecordingAppModel appModel;
  late Directory storeDir;
  late List<MediaItem> items;
  late List<SrtBook> srtBooks;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    storeDir = Directory.systemTemp.createTempSync('fushi_shelf_detail_store');
    appModel = _RecordingAppModel()
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
    appModel.populateLanguages();
    appModel.populateMediaTypes();
    appModel.populateMediaSources();
    items = <MediaItem>[];
    srtBooks = <SrtBook>[];
  });

  tearDown(() async {
    await db.close();
    if (storeDir.existsSync()) {
      try {
        storeDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  MediaItem itemOf(
    String bookKey,
    String title, {
    int position = 0,
    bool manga = false,
  }) => MediaItem(
    mediaIdentifier: ReaderFushiSource.mediaIdentifierFor(bookKey),
    title: title,
    mediaTypeIdentifier: ReaderFushiSource.instance.mediaType.uniqueKey,
    mediaSourceIdentifier: manga
        ? MangaFushiSource.kUniqueKey
        : ReaderFushiSource.instance.uniqueKey,
    position: position,
    duration: 100,
    canDelete: false,
    canEdit: true,
  );

  /// 一本十章、每章 1000 字的小说（或十页的漫画卷），刮削过 → 点卡进详情页。
  Future<void> seed(String bookKey, String title, {bool manga = false}) async {
    final String uid = 'uid-$bookKey';
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: title,
        epubPath: manga ? 'manga.json' : '$bookKey.epub',
        extractDir: rootRegistry.toStored(tempDir.path),
        chapterCount: 10,
        chaptersJson: manga
            ? '[]'
            : jsonEncode(<Object?>[
                for (int i = 0; i < 10; i++)
                  <String, Object?>{'href': 'c$i.xhtml', 'characters': 1000},
              ]),
        importedAt: 0,
        format: Value<String>(manga ? 'manga' : 'epub'),
        uid: Value<String>(uid),
      ),
    );
    items.add(itemOf(bookKey, title, manga: manga));
    if (manga) return;
    await db.upsertItemScrapeMeta(
      ItemScrapeMetaCompanion.insert(
        mediaType: MediaKind.epub.dbValue,
        entryKey: uid,
        source: 'bangumi',
        title: Value<String>(title),
        scrapedAt: 1,
      ),
    );
  }

  Future<void> readTo(String bookKey, int section, {int norm = 0}) =>
      ReaderProgressStore(db).commit(
        LocalProgressWrite(
          bookUid: 'uid-$bookKey',
          sectionIndex: section,
          normCharOffset: norm,
          charAnchor: ReaderCharAnchor.exact(norm ~/ 10),
        ),
      );

  /// 把 [bookKeys] 收进合集 [name]，再动一下收藏句让开着的页面重读「同系列」。在页面打开
  /// 之后才成组：先成组的话书架上几卷折成一张合集卡，点不到单卷（书名也不写成同一系列
  /// 的卷，书架会自动成组）。
  Future<void> collect(String name, List<String> bookKeys) async {
    final int id = await db.createMediaCollection(name);
    for (final String key in bookKeys) {
      await db.addToCollection(id, MediaKind.epub, 'uid-$key');
    }
    await FavoriteSentenceRepository(db).add(
      FavoriteSentence(
        text: '文',
        bookTitle: name,
        createdAt: DateTime(2026, 12, 1),
        bookKey: bookKeys.first,
      ),
    );
  }

  Future<void> pumpShelf(WidgetTester tester, {bool mangaOnly = false}) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith((ref) => appModel),
          completedEpubBookKeysOneShotOverride(),
          fushiBooksProvider.overrideWith(
            (ref, language) =>
                Future<List<MediaItem>>.value(List<MediaItem>.of(items)),
          ),
          srtBooksProvider.overrideWith(
            (ref) => Future<List<SrtBook>>.value(List<SrtBook>.of(srtBooks)),
          ),
          selectedTagIdsProvider.overrideWith((ref) => const <int>{}),
        ],
        child: TranslationProvider(
          child: withShortcutScope(
            MaterialApp(
              theme: gridShellTheme(),
              home: Scaffold(
                body: ReaderFushiHistoryPage(
                  mangaOnly: mangaOnly,
                  remoteBookSourcesLoader: () async =>
                      const <RemoteBookClient>[],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder card(String bookKey) => find.byKey(
    ValueKey<String>(
      'book_entry_${ReaderFushiSource.mediaIdentifierFor(bookKey)}',
    ),
  );

  Finder volume(String bookKey) =>
      find.byKey(ValueKey<String>('book-detail-volume-$bookKey'));

  /// 屏上最上面那一页里的 [matching]（下面压着的同类页也还在树上）。
  Finder onTopPage(Type page, Finder matching) =>
      find.descendant(of: find.byType(page).last, matching: matching);

  final Finder openButton = find.byKey(
    const ValueKey<String>('book-detail-open'),
  );

  testWidgets('读完后重读到一半：主按钮是「继续阅读」，从保存位置接着读', (WidgetTester tester) async {
    await seed('k', '本');
    await db.setEpubBookCompleted('k', DateTime(2026, 12, 1));
    await readTo('k', 4, norm: 5000);
    // 重读到哪按书架条目带的位置判（真书单由保存位置算出，第 5 章过半 = 45%）。
    items = <MediaItem>[itemOf('k', '本', position: 45)];
    await pumpShelf(tester);
    await tester.tap(card('k'));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: openButton,
        matching: find.text(t.book_continue_reading),
      ),
      findsWidgets,
    );
    expect(find.text(t.book_detail_read_again), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('book-detail-progress')),
        matching: find.textContaining('45%'),
      ),
      findsOneWidget,
      reason: '进度写重读到的位置，不写已读完',
    );
    await tester.tap(openButton);
    await tester.pumpAndSettle();
    expect(appModel.jumps, <int?>[null], reason: '从头开会把第 5 章的位置盖掉');
  });

  testWidgets('刚读完、位置还在末尾：主按钮是「重读」，从头开', (WidgetTester tester) async {
    await seed('k', '本');
    await db.setEpubBookCompleted('k', DateTime(2026, 12, 1));
    await readTo('k', 9, norm: 10000);
    await pumpShelf(tester);
    await tester.tap(card('k'));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: openButton,
        matching: find.text(t.book_detail_read_again),
      ),
      findsWidgets,
    );
    await tester.tap(openButton);
    await tester.pumpAndSettle();
    expect(appModel.jumps, <int?>[0]);
  });

  testWidgets('本地漫画卷：重读到一半接着读，停在最后一屏才从头', (WidgetTester tester) async {
    await seed('m', '漫画 第1巻', manga: true);
    await db.setEpubBookCompleted('m', DateTime(2026, 12, 1));
    await readTo('m', 4);
    await pumpShelf(tester, mangaOnly: true);
    await tester.tap(card('m'));
    await tester.pumpAndSettle();
    final Finder open = find.byKey(
      const ValueKey<String>('manga_series_open_local'),
    );
    expect(
      find.descendant(of: open, matching: find.text(t.book_continue_reading)),
      findsWidgets,
    );
    expect(
      find.text(t.book_detail_progress_page(page: 5, total: 10)),
      findsOneWidget,
    );
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(appModel.mangaPages, <int?>[null]);

    // 双页展开的最后一屏存的是第 9 页（下标 8）：已经在末尾。
    await readTo('m', 8);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: open, matching: find.text(t.book_detail_read_again)),
      findsWidgets,
    );
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(appModel.mangaPages, <int?>[null, 0]);
  });

  testWidgets('「同系列」能打开被阅读状态筛选藏掉的那一卷', (WidgetTester tester) async {
    await seed('v1', '春の巻');
    await seed('v3', '秋の話');
    await db.setEpubBookCompleted('v1', DateTime(2026, 12, 1));
    await prefs.setShelfReadStatusFilterName('unread');
    await pumpShelf(tester);
    expect(card('v1'), findsNothing, reason: '读完的卷被「未读」筛掉');
    await tester.tap(card('v3'));
    await tester.pumpAndSettle();
    await collect('〇〇', <String>['v1', 'v3']);
    await tester.pumpAndSettle();

    await tester.ensureVisible(volume('v1'));
    await tester.pumpAndSettle();
    await tester.tap(volume('v1'));
    await tester.pumpAndSettle();
    expect(
      onTopPage(
        BookDetailPage,
        find.descendant(
          of: find.byKey(const ValueKey<String>('book-detail-progress')),
          matching: find.text(t.media_detail_status_completed),
        ),
      ),
      findsOneWidget,
      reason: '推出来的是读完的那一卷，不是还停在没读的这一卷',
    );
  });

  testWidgets('详情页开着时导入 / 移除有声书：动作与进度跟着换', (WidgetTester tester) async {
    await seed('k', '本');
    await pumpShelf(tester);
    final ProviderContainer container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderFushiHistoryPage)),
    );
    await tester.tap(card('k'));
    await tester.pumpAndSettle();
    expect(find.text(t.audiobook_import), findsOneWidget);

    // 导入：补写配对 srt_books 行，书架随即用有声书卡顶替书卡。
    final File audio = File('${tempDir.path}/k.mp3')
      ..writeAsBytesSync(<int>[1, 2, 3]);
    srtBooks.add(
      SrtBook()
        ..uid = 'srtbook_epub_k'
        ..title = '本'
        ..audioPaths = <String>[audio.path]
        ..srtPath = '${tempDir.path}/k.srt'
        ..importedAt = 1
        ..bookKey = 'k',
    );
    container.invalidate(srtBooksProvider);
    await tester.pumpAndSettle();
    expect(find.text(t.book_detail_audiobook_replace), findsOneWidget);
    expect(find.text(t.audiobook_import), findsNothing);

    // 读了几章：进度照样跟着走。
    items = <MediaItem>[itemOf('k', '本', position: 46)];
    container.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    await tester.pumpAndSettle();
    expect(find.textContaining('46%'), findsOneWidget);

    // 移除：配对行没了，书卡回来。
    srtBooks.clear();
    container.invalidate(srtBooksProvider);
    await tester.pumpAndSettle();
    expect(find.text(t.audiobook_import), findsOneWidget);
    expect(find.text(t.book_detail_audiobook_replace), findsNothing);
  });

  testWidgets('从「同系列」打开的漫画卷同样有「管理本卷」与刮削入口', (WidgetTester tester) async {
    await seed('m1', '春の巻', manga: true);
    await seed('m2', '秋の話', manga: true);
    await pumpShelf(tester, mangaOnly: true);
    await tester.tap(card('m1'));
    await tester.pumpAndSettle();
    await collect('漫画', <String>['m1', 'm2']);
    await tester.pumpAndSettle();

    await tester.ensureVisible(volume('m2'));
    await tester.pumpAndSettle();
    await tester.tap(volume('m2'));
    await tester.pumpAndSettle();
    expect(find.byType(MangaSeriesPage), findsOneWidget);
    for (final String key in const <String>[
      'manga_series_manage_volume',
      'book-detail-unscraped-hint',
    ]) {
      expect(
        onTopPage(MangaSeriesPage, find.byKey(ValueKey<String>(key))),
        findsOneWidget,
        reason: key,
      );
    }
  });
}
