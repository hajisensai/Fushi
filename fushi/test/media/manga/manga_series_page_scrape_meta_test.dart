import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/manga/library/manga_series_page.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/media/source_library/source_scan_activity.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../helpers/test_platform_services.dart';
import '../../helpers/memory_prefs.dart';
import '../../helpers/pump_real_until.dart';

/// 本地漫画作品页显示刮削资料（2026-11-16 所有者「详情页元数据呢，有元数据的都
/// 要有详情页」）：单本刮削资料（或所属合集的作品资料）→ 海报 hero 换横版背景、
/// 原名、评分 / 年份 / 类型 chip、简介、「资料」区块与「查看条目」，与书详情页
/// 同一份展示；没有资料时作品页不变（封面模糊垫底、无资料区块）。
class _TestAppModel extends AppModel {
  _TestAppModel(this._db, Directory root) : super(testPlatformServices()) {
    wireLocalAudioForTesting(
      prefsRepo: PreferencesRepository(_db),
      databaseDirectory: root,
    );
  }

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;
}

/// 1×1 PNG。
final List<int> _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9'
  'awAAAABJRU5ErkJggg==',
);

class _FakeOcrService implements MangaOcrService {
  @override
  bool get isSupportedPlatform => true;

  @override
  Future<MangaOcrModelStatus> modelStatus() async => const MangaOcrModelStatus(
    detectorReady: true,
    recognizerReady: true,
    diskBytes: 1,
    totalBytes: 1,
  );

  @override
  Stream<MangaOcrDownloadEvent> downloadModels() =>
      const Stream<MangaOcrDownloadEvent>.empty();

  @override
  Future<int> deleteModels() async => 0;

  @override
  Stream<MangaOcrVolumeEvent> ocrFolder({
    required String imageDirPath,
    String? volumeTitle,
    int startPage = 0,
  }) => const Stream<MangaOcrVolumeEvent>.empty();
}

const String _bookKey = 'kimetsu vol 1';
const String _bookUid = 'kimetsu-uid-1';

/// 记下刮削资料读取链走完了几次。作品页读资料是「单本资料 → 所属合集」两步，单本
/// 资料为空时以「按本书查所属合集」收尾；读到空资料页面上什么也不变，没有可看的信号，
/// 断言「没有资料时页面不变」之前要等这一步真的答完，否则断言跑在读之前、永远是绿的。
class _ScrapeFallbackReads extends QueryInterceptor {
  int collectionLookups = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final List<Map<String, Object?>> rows = await super.runSelect(
      executor,
      statement,
      args,
    );
    if (statement.contains('media_collection_items') &&
        args.contains(_bookUid)) {
      collectionLookups++;
    }
    return rows;
  }
}

class _Fixture {
  _Fixture(this.db, this.appModel, this.root, this.reads);

  final FushiDatabase db;
  final _ScrapeFallbackReads reads;
  final _TestAppModel appModel;
  final Directory root;

  String get backdropPath => p.join(root.path, 'backdrop.jpg');
}

Future<_Fixture> _setUp(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final _ScrapeFallbackReads reads = _ScrapeFallbackReads();
  final FushiDatabase db = FushiDatabase.forTesting(
    NativeDatabase.memory().interceptWith(reads),
  );
  await db.prefsCore.load();
  addTearDown(db.close);
  final Directory root = Directory.systemTemp.createTempSync(
    'manga_series_scrape_meta_',
  );
  addTearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });
  // 导入的卷落在应用文档目录下：给它一个，否则导入以 MissingPluginException 失败。
  const MethodChannel pathProvider = MethodChannel(
    'plugins.flutter.io/path_provider',
  );
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    pathProvider,
    (MethodCall call) async => switch (call.method) {
      'getApplicationDocumentsDirectory' => p.join(root.path, 'documents'),
      'getTemporaryDirectory' => p.join(root.path, 'systemp'),
      'getApplicationSupportDirectory' => p.join(root.path, 'support'),
      _ => null,
    },
  );
  AppPaths.debugResetDocumentsLayoutCache();
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathProvider,
      null,
    );
    AppPaths.debugResetDocumentsLayoutCache();
  });
  final Directory bookDir = Directory(p.join(root.path, 'book'))..createSync();
  File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(
    jsonEncode(<String, Object?>{
      'pages': <Map<String, Object?>>[
        for (int i = 1; i <= 3; i++)
          <String, Object?>{
            'url': 'images/p$i.jpg',
            'width': 100,
            'height': 150,
            'blocks': <Object?>[],
          },
      ],
    }),
  );
  File(p.join(root.path, 'backdrop.jpg')).writeAsBytesSync(<int>[1, 2, 3]);
  await tester.runAsync(() async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: _bookKey,
        title: '鬼滅の刃 1',
        epubPath: 'manga.json',
        extractDir: rootRegistry.toStored(bookDir.path),
        chapterCount: 3,
        chaptersJson: '[]',
        importedAt: DateTime.now().millisecondsSinceEpoch,
        format: const Value<String>('manga'),
        uid: const Value<String>(_bookUid),
        author: const Value<String>('吾峠呼世晴'),
      ),
    );
  });
  return _Fixture(db, _TestAppModel(db, root), root, reads);
}

Future<void> _scrapeItem(WidgetTester tester, _Fixture f) =>
    tester.runAsync(() async {
      await f.db.upsertItemScrapeMeta(
        ItemScrapeMetaCompanion.insert(
          mediaType: MediaKind.epub.dbValue,
          entryKey: _bookUid,
          source: 'anilist',
          title: const Value<String>('鬼灭之刃'),
          originalTitle: const Value<String>('Demon Slayer'),
          summary: const Value<String>('炭治郎为让妹妹变回人类而踏上旅途。'),
          airDate: const Value<String>('2016-02-15'),
          rating: const Value<double>(8.4),
          ratingCount: const Value<int>(5321),
          tagsJson: const Value<String>(
            '[{"name":"Action"},{"name":"Supernatural"}]',
          ),
          detailUrl: const Value<String>('https://anilist.co/manga/87216'),
          scrapedAt: 1,
        ),
      );
      await f.db
          .into(f.db.itemImages)
          .insert(
            ItemImagesCompanion.insert(
              mediaType: MediaKind.epub.dbValue,
              entryKey: _bookUid,
              kind: MediaImageKind.backdrop.dbValue,
              path: rootRegistry.toStored(f.backdropPath),
            ),
          );
    });

Widget _harness(_Fixture f, {List<Uri>? opened}) {
  return ProviderScope(
    overrides: <Override>[
      platformServicesProvider.overrideWithValue(testPlatformServices()),
      appProvider.overrideWith((ref) => f.appModel),
      mangaOcrJobRegistryProvider.overrideWithValue(MangaOcrJobRegistry()),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        home: MangaSeriesPage(
          target: const ShelfMangaSeriesTarget(_bookKey),
          openExternal: (Uri uri) async => opened?.add(uri),
          ocrEnginesOverride: MangaOcrWizardEngines(
            service: _FakeOcrService(),
            initialEnginePreference: 'local_onnx',
            initialLensLanguage: 'ja',
            lensLanguageSetter: (_) async {},
          ),
        ),
      ),
    ),
  );
}

/// 不用 `tester.runAsync` 里空 `pump()` 的写法：那样 fake 时钟不走，被测链上万一让出
/// 一次（`runMangaPagesInSlices` 占满 2 ms 时的零延时计时器）就再也等不到。
Future<void> _settle(WidgetTester tester, bool Function() until) async {
  await pumpRealUntil(tester, until, what: 'until()');
  await tester.pump(const Duration(seconds: 1));
}

bool _present(String key) =>
    find.byKey(ValueKey<String>(key)).evaluate().isNotEmpty;

BookDetailLayout _hero(WidgetTester tester) =>
    tester.widget<BookDetailLayout>(find.byType(BookDetailLayout));

void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  testWidgets('单本有刮削资料：横版背景 / 原名 / 评分·年份·类型 / 简介 / 资料区块 / 查看条目', (
    WidgetTester tester,
  ) async {
    final _Fixture f = await _setUp(tester);
    await _scrapeItem(tester, f);
    final List<Uri> opened = <Uri>[];
    await tester.pumpWidget(_harness(f, opened: opened));
    await _settle(tester, () => _present('manga-series-rating'));

    final BookDetailLayout hero = _hero(tester);
    final ImageProvider? backdrop = hero.backdrop;
    expect(backdrop, isA<ResizeImage>());
    final ImageProvider inner = (backdrop! as ResizeImage).imageProvider;
    expect(inner, isA<FileImage>());
    expect((inner as FileImage).file.path, f.backdropPath);
    expect(hero.originalTitle, 'Demon Slayer');
    expect(hero.synopsis, '炭治郎为让妹妹变回人类而踏上旅途。');
    expect(find.byKey(const ValueKey<String>('manga-series-rating')), findsOne);
    expect(find.text('2016'), findsOne);
    expect(find.text('Action'), findsOne);
    expect(find.text('Supernatural'), findsOne);

    // 作者与评分写在书名下，资料区块不再重复。
    expect(find.text('第 1 卷 · 吾峠呼世晴'), findsOne);
    final Finder facts = find.byKey(
      const ValueKey<String>('manga-series-facts'),
    );
    expect(
      find.descendant(of: facts, matching: find.text('吾峠呼世晴')),
      findsNothing,
    );
    expect(
      find.descendant(of: facts, matching: find.text('2016-02-15')),
      findsOne,
    );
    expect(
      find.descendant(of: facts, matching: find.textContaining('8.4')),
      findsNothing,
    );

    // 来源写显示名（AniList），不是原始 key。
    expect(
      find.descendant(of: facts, matching: find.text('AniList')),
      findsOne,
    );
    // 页数在资料区块里。
    expect(
      find.descendant(of: facts, matching: find.text(t.book_detail_length)),
      findsOne,
    );

    // 原有本地卷功能都在：识别本卷 / OCR 设置，与刮削 / 查看条目同一张动作表。
    expect(_present('manga_series_ocr_volume'), isTrue);
    expect(_present('manga_series_ocr_settings'), isTrue);
    expect(find.text('${t.book_detail_source_open} · AniList'), findsOne);

    final Finder link = find.byKey(
      const ValueKey<String>('manga-series-source-link'),
    );
    expect(link, findsOne);
    await tester.tap(link);
    await tester.pump();
    expect(opened, <Uri>[Uri.parse('https://anilist.co/manga/87216')]);
  });

  testWidgets('从文件夹来源扫进来的卷：写出位置；「重新扫描来源」真的把新卷扫进库', (WidgetTester tester) async {
    final _Fixture f = await _setUp(tester);
    final Directory comics = Directory(p.join(f.root.path, 'comics'));
    final int sourceId = (await tester.runAsync(() async {
      final Directory volume = Directory(p.join(comics.path, '新しい巻'))
        ..createSync(recursive: true);
      for (int i = 0; i < 3; i++) {
        File(p.join(volume.path, 'p$i.png')).writeAsBytesSync(_png);
      }
      final int id = await f.db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'comics',
          mediaKind: SourceLibraryKind.manga.dbValue,
          rootPath: normalizeSourceRootPath(comics.path, transport: 'local'),
          createdAt: 1,
        ),
      );
      await (f.db.update(f.db.epubBooks)
            ..where(($EpubBooksTable t) => t.bookKey.equals(_bookKey)))
          .write(EpubBooksCompanion(sourceId: Value<int?>(id)));
      return id;
    }))!;
    await tester.pumpWidget(_harness(f));
    await _settle(tester, () => _present('manga_series_library_source_rescan'));

    expect(
      find.text(normalizeSourceRootPath(comics.path, transport: 'local')),
      findsOne,
    );
    expect(_present('manga_series_library_source_view'), isTrue);

    final Finder rescan = find.byKey(
      const ValueKey<String>('manga_series_library_source_rescan'),
    );
    await tester.ensureVisible(rescan);
    await tester.tap(rescan);
    // 等的是「这一轮扫完了」，不是「新卷进库了」：导入失败时后者永远不成立，只会等到
    // 超时，看不见扫描记下的原因。
    MediaSourceRow? scanned;
    await pumpRealUntilAsync(tester, () async {
      scanned = await tester.runAsync<MediaSourceRow?>(
        () => f.db.getMediaSourceById(sourceId),
      );
      return scanned?.lastScannedAt != null &&
          !sourceScanActivity.isScanning(sourceId);
    }, what: 'the rescan to finish');
    expect(scanned!.lastScanError, isNull);
    final List<EpubBookRow> books = (await tester.runAsync(
      f.db.getAllEpubBooks,
    ))!;
    expect(
      books.where(
        (EpubBookRow b) => b.sourceId == sourceId && b.bookKey != _bookKey,
      ),
      hasLength(1),
    );
    // 提示的计时器走完。
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('单本没刮削、所属合集有作品资料：退到合集资料', (WidgetTester tester) async {
    final _Fixture f = await _setUp(tester);
    await tester.runAsync(() async {
      final int cid = await f.db.createMediaCollection('鬼滅の刃');
      await f.db.addToCollection(cid, MediaKind.epub, _bookUid);
      await f.db.upsertCollectionScrapeMeta(
        CollectionScrapeMetaCompanion.insert(
          collectionId: Value<int>(cid),
          source: 'bangumi',
          subjectId: '1',
          title: '鬼灭之刃',
          summary: const Value<String>('作品简介'),
          rating: const Value<double>(7.9),
          tagsJson: const Value<String>('[{"name":"热血"}]'),
          scrapedAt: DateTime(2026),
        ),
      );
    });
    await tester.pumpWidget(_harness(f));
    await _settle(tester, () => _present('manga-series-rating'));

    expect(_hero(tester).synopsis, '作品简介');
    expect(find.byKey(const ValueKey<String>('manga-series-rating')), findsOne);
    expect(find.text('热血'), findsOne);
  });

  testWidgets('单本只有用户选的横幅、所属合集有作品资料：资料取合集，横幅取单本', (WidgetTester tester) async {
    final _Fixture f = await _setUp(tester);
    await tester.runAsync(() async {
      final int cid = await f.db.createMediaCollection('鬼滅の刃');
      await f.db.addToCollection(cid, MediaKind.epub, _bookUid);
      await f.db.upsertCollectionScrapeMeta(
        CollectionScrapeMetaCompanion.insert(
          collectionId: Value<int>(cid),
          source: 'bangumi',
          subjectId: '1',
          title: '鬼灭之刃',
          summary: const Value<String>('作品简介'),
          scrapedAt: DateTime(2026),
        ),
      );
      // 「横幅…」只给单本写了一张用户横幅，没有单本资料行。
      await f.db.replaceItemImageSlot(
        mediaType: MediaKind.epub,
        entryKey: _bookUid,
        kind: MediaImageKind.backdrop,
        images: <({StoredPath path, String? sourceUrl})>[
          (path: rootRegistry.toStored(f.backdropPath), sourceUrl: null),
        ],
        userChosen: true,
        yieldToUserChosen: false,
      );
    });
    await tester.pumpWidget(_harness(f));
    await _settle(
      tester,
      () =>
          find.byType(BookDetailLayout).evaluate().isNotEmpty &&
          _hero(tester).synopsis != null,
    );

    final BookDetailLayout hero = _hero(tester);
    expect(hero.synopsis, '作品简介', reason: '选了横幅不该把合集的作品资料挤掉');
    final ImageProvider inner = (hero.backdrop! as ResizeImage).imageProvider;
    expect((inner as FileImage).file.path, f.backdropPath);
  });

  testWidgets('没有刮削资料：不出横幅、资料只剩页数、无评分 / 外链', (WidgetTester tester) async {
    final _Fixture f = await _setUp(tester);
    await tester.pumpWidget(_harness(f));
    await _settle(tester, () => _present('manga_series_open_local'));
    // 让刮削资料的异步读也走完（读空）：等它的收尾那一步答完。
    await _settle(tester, () => f.reads.collectionLookups >= 1);

    final BookDetailLayout hero = _hero(tester);
    expect(hero.backdrop, isNull);
    expect(hero.originalTitle, isNull);
    expect(hero.synopsis, isNull);
    // 资料区块只剩页数一行（书架侧事实），没有刮削来的发行日期 / 评分 / 来源。
    final Finder facts = find.byKey(
      const ValueKey<String>('manga-series-facts'),
    );
    expect(facts, findsOne);
    expect(
      find.descendant(of: facts, matching: find.text(t.book_detail_length)),
      findsOne,
    );
    expect(
      find.descendant(
        of: facts,
        matching: find.text(t.book_detail_field_source),
      ),
      findsNothing,
    );
    expect(_present('manga-series-rating'), isFalse);
    expect(_present('manga-series-source-link'), isFalse);
    // 书架以外的入口没给刮削回调：不出刮削按钮。
    expect(_present('manga-series-scrape'), isFalse);
    expect(_present('manga_series_ocr_volume'), isTrue);
  });
}
