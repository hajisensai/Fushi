import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/download/manga_download_service.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/models/online_sources_host.dart';
import 'package:fushi/src/media/manga/library/manga_chapter_storage.dart';
import 'package:fushi/src/media/manga/library/manga_series_page.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:path/path.dart' as p;

import '../../helpers/test_platform_services.dart';
import '../../helpers/shortcut_scope.dart';
import '../../helpers/pump_until_state.dart';
import '../../helpers/real_until.dart';

/// 作品页点章（设计稿 2026-09-12 §5 + 2026-09-26 补记：撤回「先下载再读」）：
/// 点未下载的章 → 直接开读（阅读器在线直读）、不入队；点已下载的章 → 开读、不入队；
/// 锁章 → 先弹锁章框，选「仍然下载」才入队、不开读。
class _FakeAdapter implements OnlineMangaRuntimeAdapter {
  @override
  OnlineMangaRuntimeKind get kind => OnlineMangaRuntimeKind.mihon;

  @override
  bool get isSupportedOnThisPlatform => true;

  @override
  Future<String?> sourceLabel(OnlineMangaLibraryEntry entry) async => 'Fake';

  @override
  Future<OnlineMangaRefreshResult> refresh(
    OnlineMangaLibraryEntry entry,
  ) async =>
      OnlineMangaRefreshResult(series: entry.series, chapters: entry.chapters);

  @override
  Future<List<OnlineMangaPageRef>> resolveChapterPages({
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
  }) => throw StateError('the series page must not resolve pages');

  @override
  Future<Uint8List> fetchChapterPage(OnlineMangaPageRef page) =>
      throw StateError('the series page must not fetch pages');

  @override
  Future<List<int>> fetchCover(
    OnlineMangaLibraryEntry entry,
    String url,
  ) async => <int>[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
}

class _TestAppModel extends AppModel {
  _TestAppModel(this._db, this._library, Directory root)
    : super(testPlatformServices()) {
    // 阶段 C 起作品页读 `mangaDownloadAutoOcr`（经 prefsRepo）：把真仓库挂到同一个
    // 内存 DB 上，否则 `prefsRepo!` 在 build 里炸。
    wireLocalAudioForTesting(
      prefsRepo: PreferencesRepository(_db),
      databaseDirectory: root,
    );
  }

  final FushiDatabase _db;
  final OnlineMangaLibraryService _library;
  final List<MediaItem?> opened = <MediaItem?>[];

  @override
  FushiDatabase get database => _db;

  @override
  OnlineSourcesHost createOnlineSources() =>
      _FixedLibraryOnlineSources(this, _library);

  /// 开阅读器的副作用（沉浸模式 / wakelock / audio handler）与本测试无关，只记
  /// 「被调了」。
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
    opened.add(item);
  }
}

/// 记下作品页重查本书任务（= 跑一轮下载状态刷新）的次数（HBK-AUDIT-050）。
class _CountingDownloads extends MangaDownloadService {
  _CountingDownloads({required super.database, required super.serviceFor});

  int jobsForBookCalls = 0;

  @override
  Future<Map<String, MangaDownloadJobRow>> jobsForBook(String bookKey) {
    jobsForBookCalls += 1;
    return super.jobsForBook(bookKey);
  }
}

class _CountingAppModel extends _TestAppModel {
  _CountingAppModel(super.db, super.library, super.root);

  late final _CountingDownloads downloads = _CountingDownloads(
    database: _db,
    serviceFor: (OnlineMangaRuntimeKind runtime) => _library,
  );

  @override
  MangaDownloadService get mangaDownloadService => downloads;
}

Widget _harness(AppModel appModel, String bookKey) => ProviderScope(
  overrides: <Override>[
    platformServicesProvider.overrideWithValue(testPlatformServices()),
    appProvider.overrideWith((ref) => appModel),
  ],
  child: TranslationProvider(
    child: withShortcutScope(
      MaterialApp(
        home: MangaSeriesPage(target: ShelfMangaSeriesTarget(bookKey)),
      ),
    ),
  ),
);

const List<OnlineMangaChapter> _chapters = <OnlineMangaChapter>[
  OnlineMangaChapter(
    key: '/chapter/3',
    name: 'Chapter 3',
    number: 3,
    locked: true,
    raw: <String, Object?>{'url': '/chapter/3'},
  ),
  OnlineMangaChapter(
    key: '/chapter/2',
    name: 'Chapter 2',
    number: 2,
    raw: <String, Object?>{'url': '/chapter/2'},
  ),
  OnlineMangaChapter(
    key: '/chapter/1',
    name: 'Chapter 1',
    number: 1,
    raw: <String, Object?>{'url': '/chapter/1'},
  ),
];

OnlineMangaLibraryEntry _otherEntry() => const OnlineMangaLibraryEntry(
  runtime: OnlineMangaRuntimeKind.mihon,
  extensionPackage: 'org.example.fixture',
  sourceId: '1',
  series: OnlineMangaSeries(
    key: '/series/other',
    title: 'Other series',
    raw: <String, Object?>{'url': '/series/other'},
  ),
  chapters: _chapters,
);

OnlineMangaLibraryEntry _entry() => const OnlineMangaLibraryEntry(
  runtime: OnlineMangaRuntimeKind.mihon,
  extensionPackage: 'org.example.fixture',
  sourceId: '1',
  series: OnlineMangaSeries(
    key: '/series/fixture',
    title: 'Fixture series',
    raw: <String, Object?>{'url': '/series/fixture'},
  ),
  chapters: _chapters,
);

Future<void> _writeDownloadedChapter(String bookDir, String chapterKey) async {
  final Directory chapterDir = mangaChapterDirectory(bookDir, chapterKey);
  final Directory images = mangaChapterImagesDirectory(chapterDir);
  await images.create(recursive: true);
  await File(p.join(images.path, 'page-000001.jpg')).writeAsBytes(<int>[1]);
  await mangaChapterJsonFile(chapterDir).writeAsString(
    jsonEncode(<String, Object?>{
      'pages': <Map<String, Object?>>[
        <String, Object?>{
          'url': 'images/page-000001.jpg',
          'width': 100,
          'height': 150,
          'blocks': <Object?>[],
        },
      ],
    }),
  );
}

Future<void> _pumpUntil(WidgetTester tester, Finder finder) => untilRealAsync(
  () async {
    if (finder.evaluate().isNotEmpty) return true;
    await tester.pump();
    return finder.evaluate().isNotEmpty;
  },
  what: 'finder 出现',
  interval: const Duration(milliseconds: 20),
);

void main() {
  late Directory root;
  late FushiDatabase db;
  late OnlineMangaLibraryService library;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    root = await Directory.systemTemp.createTemp('manga_series_dl_');
    EpubStorage.debugBaseDirectoryOverride = root.path;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    MediaSource.setDatabase(db);
    library = OnlineMangaLibraryService(
      database: db,
      rootDirectory: Directory(p.join(root.path, 'legacy')),
      adapter: _FakeAdapter(),
    );
  });

  tearDown(() async {
    EpubStorage.debugBaseDirectoryOverride = null;
    await db.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  testWidgets('点未下载的章 → 直接开读（在线直读），不入队', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final _TestAppModel appModel = _TestAppModel(db, library, root);

    late String bookKey;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      await tester.pumpWidget(_harness(appModel, bookKey));
      await _pumpUntil(tester, find.text('Chapter 1'));
      expect(find.text('Chapter 1'), findsOneWidget);
      // 三章都没下载：状态位全是「未下载」（下载入口照旧在）。
      expect(
        find.byKey(
          const ValueKey<String>('manga_chapter_download_notDownloaded'),
        ),
        findsNWidgets(3),
      );

      await tester.tap(find.text('Chapter 1'));
      await pumpUntilState(
        tester,
        () async => appModel.opened.isNotEmpty,
        what: '点章后开读',
      );
    });

    expect(appModel.opened, hasLength(1), reason: '未下载也直接开读（在线直读）');
    expect(await db.listMangaDownloadJobs(), isEmpty, reason: '点章不再隐式入队');
    final EpubBookRow after = (await db.getEpubBook(bookKey))!;
    expect(
      OnlineMangaLibraryEntry.tryParse(
        after.sourceMetadata,
      )!.currentChapter?.key,
      '/chapter/1',
      reason: '开读前记下「选了这一章」，阅读器据此定位',
    );
  });

  testWidgets('点未下载的锁章 → 先弹锁章框；选「仍然下载」入队、不开读', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final _TestAppModel appModel = _TestAppModel(db, library, root);

    late String bookKey;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      await tester.pumpWidget(_harness(appModel, bookKey));
      await _pumpUntil(tester, find.text('Chapter 3'));
      await tester.tap(find.text('Chapter 3'));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_locked_dialog')),
      );
      expect(
        find.byKey(const ValueKey<String>('manga_chapter_locked_dialog')),
        findsOneWidget,
      );
      await tester.tap(find.text(t.manga_chapter_locked_download_anyway));
      await pumpUntilState(
        tester,
        () async =>
            await db.findMangaDownloadJob(
              kind: MangaDownloadJobKind.chapter,
              bookKey: bookKey,
              chapterKey: '/chapter/3',
            ) !=
            null,
        what: '锁章选下载后入队',
      );
      // 入队只是点章处理的一半：回归若去掉 `return`，开读发生在入队之后。等整个点章处理
      // 结束（`_busy` 复位，「继续阅读」按钮重新可点）再断言 opened，才抓得到。
      await pumpUntilState(
        tester,
        () async =>
            tester
                .widget<FushiFilledButton>(
                  find.byKey(const ValueKey<String>('manga_series_continue')),
                )
                .onPressed !=
            null,
        what: '点章处理结束（_busy 复位）',
      );
    });

    final MangaDownloadJobRow? job = await db.findMangaDownloadJob(
      kind: MangaDownloadJobKind.chapter,
      bookKey: bookKey,
      chapterKey: '/chapter/3',
    );
    expect(job, isNotNull);
    expect(job!.status, MangaDownloadJobStatus.queued);
    expect(appModel.opened, isEmpty, reason: '锁章选下载就只入队');
  });

  testWidgets('点已下载的章 → 开读、不入队', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final _TestAppModel appModel = _TestAppModel(db, library, root);

    late String bookKey;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      await _writeDownloadedChapter(
        rootRegistry.localPathOrEmpty(row.extractDir),
        '/chapter/1',
      );
      await tester.pumpWidget(_harness(appModel, bookKey));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
      );
      expect(
        find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
        findsOneWidget,
      );

      await tester.tap(find.text('Chapter 1'));
      await pumpUntilState(
        tester,
        () async => appModel.opened.isNotEmpty,
        what: '点章后开读',
      );
    });

    expect(appModel.opened, hasLength(1), reason: '已下载 → 直接开读');
    expect(await db.listMangaDownloadJobs(), isEmpty, reason: '已下载不入队');
    final EpubBookRow after = (await db.getEpubBook(bookKey))!;
    expect(
      OnlineMangaLibraryEntry.tryParse(
        after.sourceMetadata,
      )!.currentChapter?.key,
      '/chapter/1',
      reason: '开读前记下「选了这一章」，阅读器据此定位',
    );
  });

  // HBK-AUDIT-050：作品页只订本书的任务行；别的书逐页写进度不该让它重查任务、
  // 重判章节、重建。
  testWidgets('别的书下载写进度不刷新本页；本书任务变了照常刷新', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final _CountingAppModel appModel = _CountingAppModel(db, library, root);
    final _CountingDownloads downloads = appModel.downloads;

    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      await library.add(_otherEntry());
      await tester.pumpWidget(_harness(appModel, row.bookKey));
      await _pumpUntil(tester, find.text('Chapter 1'));
      Future<void> settle() async {
        for (int i = 0; i < 6; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
      }

      // 先等首轮读任务表真的发生，再给在途的初始刷新一段落地的时间，之后的次数才是基线。
      await pumpUntilState(
        tester,
        () async => downloads.jobsForBookCalls > 0,
        what: '作品页首轮读任务表',
      );
      await settle();
      final int baseline = downloads.jobsForBookCalls;

      final MangaDownloadJobRow otherJob = await downloads.enqueueChapter(
        entry: _otherEntry(),
        chapter: _chapters.last,
        autoOcr: false,
      );
      for (int done = 1; done <= 5; done++) {
        await db.updateMangaDownloadJobProgress(
          otherJob.jobId,
          pagesDone: done,
          pagesTotal: 5,
          updatedAt: done,
        );
        await settle();
      }
      expect(
        downloads.jobsForBookCalls,
        baseline,
        reason: '别的书入队 + 5 次进度写入，本页一轮都不该重算',
      );

      await downloads.enqueueChapter(
        entry: _entry(),
        chapter: _chapters.last,
        autoOcr: false,
      );
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_download_queued')),
      );
      expect(
        find.byKey(const ValueKey<String>('manga_chapter_download_queued')),
        findsOneWidget,
      );
      expect(downloads.jobsForBookCalls, greaterThan(baseline));
      await tester.pumpWidget(const SizedBox.shrink());
      await settle();
      downloads.dispose();
    });
  });
}

/// 在线源域替身：书架服务一律给测试那份。
class _FixedLibraryOnlineSources extends OnlineSourcesHost {
  _FixedLibraryOnlineSources(super.context, this._library);

  final OnlineMangaLibraryService _library;

  @override
  OnlineMangaLibraryService onlineMangaLibraryService(
    OnlineMangaRuntimeKind runtime,
  ) => _library;
}
