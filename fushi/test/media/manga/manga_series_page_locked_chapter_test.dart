import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/models/online_sources_host.dart';
import 'package:fushi/src/media/manga/library/manga_series_page.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/media/manga/mihon/mihon_web_login.dart';

import '../../helpers/test_platform_services.dart';
import '../../helpers/shortcut_scope.dart';
import '../../helpers/pump_until_state.dart';

/// BUG-2479：锁定章（源站要登录并购买）点了不能默默入队然后必败——先弹引导。
///
/// - 点锁定章 → 弹「章节已锁定」，**不**入队；
/// - 「仍然下载」→ 入队；取消 → 不入队；
/// - 适配器给得出登录目标时才有「登录」按钮；
/// - 「下载全部」跳过锁定章。
class _FakeAdapter implements OnlineMangaRuntimeAdapter {
  @override
  OnlineMangaRuntimeKind get kind => OnlineMangaRuntimeKind.mihon;

  @override
  bool get isSupportedOnThisPlatform => true;

  @override
  Future<String?> sourceLabel(OnlineMangaLibraryEntry entry) async => 'Fake';

  /// 非 null 时进页的后台刷新等它放行：把「刷新在途」这段窗口钉住，不靠墙钟赌
  /// 刷新已经跑完。
  Completer<void>? refreshGate;

  @override
  Future<OnlineMangaRefreshResult> refresh(
    OnlineMangaLibraryEntry entry,
  ) async {
    await refreshGate?.future;
    return OnlineMangaRefreshResult(
      series: entry.series,
      chapters: entry.chapters,
    );
  }

  @override
  Future<List<OnlineMangaPageRef>> resolveChapterPages({
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
  }) => throw StateError('the series page must not resolve pages');

  @override
  Future<Uint8List> fetchChapterPage(OnlineMangaPageRef page) =>
      throw StateError('the series page must not fetch pages');

  /// 非 null 时入库取封面等它放行：把「正在入库」这段窗口钉住。
  Completer<void>? coverGate;
  int coverFetches = 0;

  @override
  Future<List<int>> fetchCover(
    OnlineMangaLibraryEntry entry,
    String url,
  ) async {
    coverFetches++;
    await coverGate?.future;
    return <int>[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  }
}

/// 能登录的适配器：登录目标指向一个「浏览器持有 cookie」的运行时。
class _LoginAdapter extends _FakeAdapter implements OnlineMangaLoginCapable {
  _LoginAdapter({this.loginUnlocksChapters = true});

  /// false = 源能登录，但登录解不开任何一章（BUG-2514 quirk 章的形态）。
  final bool loginUnlocksChapters;

  @override
  OnlineMangaLoginTarget? loginTarget(OnlineMangaLibraryEntry entry) => (
    runtime: _BrowserCookieRuntime(),
    sourceName: 'Fake',
    baseUrl: 'https://example.org',
  );

  @override
  OnlineMangaLoginTarget? loginTargetForChapter(
    OnlineMangaLibraryEntry entry,
    OnlineMangaChapter chapter,
  ) => loginUnlocksChapters ? loginTarget(entry) : null;

  @override
  Future<bool> logIn(BuildContext context, OnlineMangaLoginTarget target) =>
      openMihonWebLogin(
        context,
        runtime: target.runtime,
        sourceName: target.sourceName,
        baseUrl: target.baseUrl,
      );
}

/// 分语言、能去别的源搜的适配器。
class _CapableAdapter extends _FakeAdapter
    implements OnlineMangaLanguageScoped, OnlineMangaSourceSearchCapable {
  final List<String> searched = <String>[];

  @override
  OnlineMangaSourceLanguageScope? languageScope(
    OnlineMangaLibraryEntry entry,
  ) => const OnlineMangaSourceLanguageScope(
    language: 'ja',
    siblings: <OnlineMangaSiblingSource>[],
  );

  @override
  Future<({OnlineMangaRuntimeAdapter adapter, OnlineMangaLibraryEntry seed})>
  siblingOf(OnlineMangaLibraryEntry entry, OnlineMangaSiblingSource sibling) =>
      throw UnimplementedError();

  @override
  bool hasOtherSources(OnlineMangaLibraryEntry entry) => true;

  @override
  Future<void> searchOtherSources(BuildContext context, String title) async =>
      searched.add(title);
}

class _BrowserCookieRuntime implements BrowserCookieMihonRuntime {}

class _TestAppModel extends AppModel {
  _TestAppModel(this._db, this._library, Directory root)
    : super(testPlatformServices()) {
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
    key: '/chapter/2',
    name: '\u{1F512} Chapter 2',
    number: 2,
    locked: true,
    raw: <String, Object?>{'url': '/chapter/2'},
  ),
  OnlineMangaChapter(
    key: '/chapter/1',
    name: 'Chapter 1',
    number: 1,
    raw: <String, Object?>{'url': '/chapter/1'},
  ),
];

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

void main() {
  late Directory root;
  late FushiDatabase db;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    root = await Directory.systemTemp.createTemp('manga_series_locked_');
    EpubStorage.debugBaseDirectoryOverride = root.path;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    MediaSource.setDatabase(db);
  });

  tearDown(() async {
    EpubStorage.debugBaseDirectoryOverride = null;
    await db.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  OnlineMangaLibraryService library(OnlineMangaRuntimeAdapter adapter) =>
      OnlineMangaLibraryService(
        database: db,
        rootDirectory: Directory(p.join(root.path, 'legacy')),
        adapter: adapter,
      );

  Future<MangaDownloadJobRow?> jobFor(String bookKey, String chapterKey) =>
      db.findMangaDownloadJob(
        kind: MangaDownloadJobKind.chapter,
        bookKey: bookKey,
        chapterKey: chapterKey,
      );

  const ValueKey<String> dialogKey = ValueKey<String>(
    'manga_chapter_locked_dialog',
  );
  const ValueKey<String> loginKey = ValueKey<String>(
    'manga_chapter_locked_login',
  );
  const ValueKey<String> appBarLoginKey = ValueKey<String>(
    'manga_series_login',
  );
  const ValueKey<String> refreshingKey = ValueKey<String>(
    'manga_series_refreshing',
  );

  /// 最近一次 [openPage] 用的 app：断言「开读」要看它的 `opened`。
  late _TestAppModel openedModel;

  /// 点章处理结束（`_busy` 复位，「继续阅读」按钮重新可点）。
  Future<bool> idle(WidgetTester tester) async =>
      tester
          .widget<FushiFilledButton>(
            find.byKey(const ValueKey<String>('manga_series_continue')),
          )
          .onPressed !=
      null;

  Future<String> openPage(
    WidgetTester tester,
    OnlineMangaRuntimeAdapter adapter,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final OnlineMangaLibraryService service = library(adapter);
    final _TestAppModel appModel = _TestAppModel(db, service, root);
    openedModel = appModel;
    final EpubBookRow row = await service.add(_entry());
    await tester.pumpWidget(_harness(appModel, row.bookKey));
    await pumpUntilFound(tester, find.text('Chapter 1'));
    expect(find.text('Chapter 1'), findsOneWidget);
    return row.bookKey;
  }

  testWidgets('点锁定章 → 弹引导、不入队；取消后仍不入队', (WidgetTester tester) async {
    late String bookKey;
    await tester.runAsync(() async {
      bookKey = await openPage(tester, _FakeAdapter());
      await tester.tap(find.text('\u{1F512} Chapter 2'));
      await pumpUntilFound(tester, find.byKey(dialogKey));
      expect(find.byKey(dialogKey), findsOneWidget);
      // 适配器不给登录目标：没有「登录」按钮。
      expect(find.byKey(loginKey), findsNothing);
      expect(await jobFor(bookKey, '/chapter/2'), isNull);

      await tester.tap(find.text(t.dialog_cancel));
      await pumpUntilGone(tester, find.byKey(dialogKey));
      await pumpUntilState(tester, () => idle(tester), what: '取消后点章处理结束');
      expect(find.byKey(dialogKey), findsNothing);
      expect(await jobFor(bookKey, '/chapter/2'), isNull);
    });
  });

  testWidgets('「仍然下载」→ 入队', (WidgetTester tester) async {
    late String bookKey;
    await tester.runAsync(() async {
      bookKey = await openPage(tester, _FakeAdapter());
      await tester.tap(find.text('\u{1F512} Chapter 2'));
      await pumpUntilFound(
        tester,
        find.text(t.manga_chapter_locked_download_anyway),
      );
      await tester.tap(find.text(t.manga_chapter_locked_download_anyway));
      await pumpUntilState(
        tester,
        () async => await jobFor(bookKey, '/chapter/2') != null,
        what: '「仍然下载」后入队',
      );
    });
    final MangaDownloadJobRow? job = await jobFor(bookKey, '/chapter/2');
    expect(job, isNotNull);
    expect(job!.status, MangaDownloadJobStatus.queued);
  });

  testWidgets('适配器给得出登录目标 → 弹窗带「登录」按钮', (WidgetTester tester) async {
    await tester.runAsync(() async {
      await openPage(tester, _LoginAdapter());
      await tester.tap(find.text('\u{1F512} Chapter 2'));
      await pumpUntilFound(tester, find.byKey(dialogKey));
      expect(find.byKey(dialogKey), findsOneWidget);
      expect(find.byKey(loginKey), findsOneWidget);
    });
  });

  // BUG-2514：源能登录、但这一章登录也解不开 → 弹窗不给「登录」、提示说清楚；
  // AppBar 的登录按钮（按源）照常在。
  testWidgets('登录解不开这一章 → 弹窗无「登录」按钮、提示换成不支持解锁', (WidgetTester tester) async {
    await tester.runAsync(() async {
      await openPage(tester, _LoginAdapter(loginUnlocksChapters: false));
      expect(find.byKey(appBarLoginKey), findsOneWidget);
      await tester.tap(find.text('\u{1F512} Chapter 2'));
      await pumpUntilFound(tester, find.byKey(dialogKey));
      expect(find.byKey(dialogKey), findsOneWidget);
      expect(find.byKey(loginKey), findsNothing);
      expect(
        find.textContaining(t.manga_chapter_locked_login_unsupported_hint),
        findsOneWidget,
      );
      expect(find.textContaining(t.manga_chapter_locked_hint), findsNothing);
    });
  });

  // BUG-2497：登录入口要在作品页 AppBar 上直接可见，不能只藏在锁章弹窗里。
  // 按钮在刷新途中是禁用的（刷新与登录都要动源的会话）。旧写法在章节一出现就断言
  // 「可点」，等于赌后台刷新已经落库——高并发下刷新慢一拍就红。这里把刷新钉住，
  // 先验「在途禁用」，放行后等刷新条消失再验「可点」。
  testWidgets('适配器给得出登录目标 → 有「登录」动作，刷新途中禁用、刷新完可点', (WidgetTester tester) async {
    VoidCallback? loginPressed() =>
        tester.widget<BookDetailTap>(find.byKey(appBarLoginKey)).onTap;
    await tester.runAsync(() async {
      final _LoginAdapter adapter = _LoginAdapter()
        ..refreshGate = Completer<void>();
      await openPage(tester, adapter);
      expect(find.byKey(appBarLoginKey), findsOneWidget);
      expect(find.byKey(refreshingKey), findsOneWidget);
      expect(loginPressed(), isNull, reason: '刷新在途时禁用');

      adapter.refreshGate!.complete();
      await pumpUntilGone(tester, find.byKey(refreshingKey));
      expect(find.byKey(refreshingKey), findsNothing);
      expect(find.byKey(appBarLoginKey), findsOneWidget);
      expect(loginPressed(), isNotNull);
    });
  });

  testWidgets('适配器不给登录目标 → 没有「登录」动作', (WidgetTester tester) async {
    await tester.runAsync(() async {
      await openPage(tester, _FakeAdapter());
      expect(find.byKey(appBarLoginKey), findsNothing);
    });
  });

  // #1659（2026-09-26 所有者撤回设计稿 2026-09-12 §1.1「先下载再读」）：点未锁定
  // 的未下载章是开读（在线直读），不再入队；单章下载走章节行溢出菜单的「下载」
  // （见 manga_series_page_phase_c_test）。锁定章仍先弹引导（上面几条）。
  testWidgets('未锁定章不弹窗、开读而不入队', (WidgetTester tester) async {
    late String bookKey;
    await tester.runAsync(() async {
      bookKey = await openPage(tester, _FakeAdapter());
      await tester.tap(find.text('Chapter 1'));
      await pumpUntilState(
        tester,
        () async => openedModel.opened.isNotEmpty,
        what: '点章后开读',
      );
      expect(find.byKey(dialogKey), findsNothing);
    });
    expect(
      await jobFor(bookKey, '/chapter/1'),
      isNull,
      reason: '点章节是开读；入队只走菜单「下载」/「下载全部」',
    );
  });

  testWidgets('在线作品页：右栏资料与下载范围、换个来源、多选入口', (WidgetTester tester) async {
    late String bookKey;
    final _CapableAdapter adapter = _CapableAdapter();
    await tester.runAsync(() async {
      bookKey = await openPage(tester, adapter);
      await pumpUntilFound(
        tester,
        find.byKey(const ValueKey<String>('manga-series-facts')),
      );
    });
    // 资料：来源与语言各一行；锁定章不算进可下数量。
    final Finder facts = find.byKey(
      const ValueKey<String>('manga-series-facts'),
    );
    expect(
      find.descendant(of: facts, matching: find.text('Fake')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: facts, matching: find.text('Japanese')),
      findsOneWidget,
    );
    expect(find.text(t.online_work_download_manga(n: 1)), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('manga_series_change_source')),
    );
    expect(adapter.searched, <String>['Fixture series']);

    final Finder select = find.byKey(
      const ValueKey<String>('manga_series_select'),
    );
    await tester.tap(select);
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_selection_bar')),
      findsOneWidget,
    );
    await tester.tap(select);
    await tester.pump(const Duration(seconds: 1));

    await tester.runAsync(() async {
      final Finder start = find.byKey(
        const ValueKey<String>('work-download-range-start'),
      );
      await tester.ensureVisible(start);
      await tester.pump();
      await tester.tap(start);
      await pumpUntilState(
        tester,
        () async => await jobFor(bookKey, '/chapter/1') != null,
        what: '「下载范围」后入队',
      );
    });
    expect(await jobFor(bookKey, '/chapter/2'), isNull);
  });

  /// 从源浏览页打开一部还没入库的作品。
  Future<void> openFromSource(
    WidgetTester tester,
    OnlineMangaRuntimeAdapter adapter, {
    OnlineMangaLibraryEntry? seed,
  }) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final OnlineMangaLibraryService service = library(adapter);
    final _TestAppModel appModel = _TestAppModel(db, service, root);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((ref) => appModel),
        ],
        child: TranslationProvider(
          child: withShortcutScope(
            MaterialApp(
              home: MangaSeriesPage(
                target: SourceMangaSeriesTarget(
                  adapter: adapter,
                  seed: seed ?? _entry(),
                  service: service,
                  sourceLabel: 'Fake',
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await pumpUntilFound(tester, find.text('Chapter 1'));
    expect(await db.select(db.epubBooks).get(), isEmpty);
  }

  Finder downloadButton(String chapterKey) =>
      find.byKey(ValueKey<String>('manga_chapter_download_button_$chapterKey'));

  testWidgets('未入库的作品点下载：先入库再入队', (WidgetTester tester) async {
    await tester.runAsync(() async {
      await openFromSource(tester, _FakeAdapter());
      await tester.tap(downloadButton('/chapter/1'));
      await pumpUntilState(tester, () async {
        final List<EpubBookRow> books = await db.select(db.epubBooks).get();
        return books.isNotEmpty &&
            await jobFor(books.single.bookKey, '/chapter/1') != null;
      }, what: '入库并入队');
    });
  });

  testWidgets('入库还没完就点第二章的下载：等同一次入库，两章都入队', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final _FakeAdapter adapter = _FakeAdapter()
        ..coverGate = Completer<void>();
      final OnlineMangaLibraryEntry base = _entry();
      await openFromSource(
        tester,
        adapter,
        seed: base.copyWith(
          series: const OnlineMangaSeries(
            key: '/series/fixture',
            title: 'Fixture series',
            coverUrl: 'https://example.org/cover.png',
            raw: <String, Object?>{'url': '/series/fixture'},
          ),
          chapters: const <OnlineMangaChapter>[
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
          ],
        ),
      );
      // 页面自己也会取封面来画：只看点下载之后新起的那次。
      final int shown = adapter.coverFetches;
      await tester.tap(downloadButton('/chapter/1'));
      await pumpUntilState(
        tester,
        () async => adapter.coverFetches > shown,
        what: '入库在取封面',
      );
      expect(await db.select(db.epubBooks).get(), isEmpty);
      await tester.tap(downloadButton('/chapter/2'));
      await tester.pump();
      adapter.coverGate!.complete();
      await pumpUntilState(tester, () async {
        final List<EpubBookRow> books = await db.select(db.epubBooks).get();
        return books.isNotEmpty &&
            await jobFor(books.single.bookKey, '/chapter/1') != null &&
            await jobFor(books.single.bookKey, '/chapter/2') != null;
      }, what: '两章都入队');
      expect(await db.select(db.epubBooks).get(), hasLength(1));
    });
  });

  testWidgets('「下载全部」跳过锁定章', (WidgetTester tester) async {
    late String bookKey;
    await tester.runAsync(() async {
      bookKey = await openPage(tester, _FakeAdapter());
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_download_all')),
      );
      await pumpUntilState(
        tester,
        () async => await jobFor(bookKey, '/chapter/1') != null,
        what: '「下载全部」后入队',
      );
    });
    expect(
      (await jobFor(bookKey, '/chapter/1'))?.status,
      MangaDownloadJobStatus.queued,
    );
    expect(await jobFor(bookKey, '/chapter/2'), isNull, reason: '锁定章不入队');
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
