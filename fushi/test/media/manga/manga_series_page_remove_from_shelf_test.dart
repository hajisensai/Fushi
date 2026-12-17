import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/online_sources_host.dart';
import 'package:fushi/src/media/manga/library/manga_chapter_storage.dart';
import 'package:fushi/src/media/manga/library/manga_series_page.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_reshelf.dart';
import 'package:fushi/src/media/manga/library/online_manga_shelf_sidecar.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;

import '../../helpers/test_platform_services.dart';
import '../../helpers/pump_until_state.dart';

/// 作品页「移出漫画书架」（用户 2026-09-13：加入书架应可取消，取消并删除这本
/// 书）：在库态按钮变成「移出」，确认后 DB 行 + 解压目录（含已下载章节）+ 章节
/// 状态一起消失，页面退回未入库态、可再次加入。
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

Widget _harness(AppModel appModel, String bookKey) => ProviderScope(
  overrides: <Override>[
    platformServicesProvider.overrideWithValue(testPlatformServices()),
    appProvider.overrideWith((ref) => appModel),
  ],
  child: TranslationProvider(
    child: MaterialApp(
      home: MangaSeriesPage(target: ShelfMangaSeriesTarget(bookKey)),
    ),
  ),
);

const List<OnlineMangaChapter> _chapters = <OnlineMangaChapter>[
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

// 页面发起的读盘和数据库事务在 runAsync 里运行。逐帧推进弹窗动画，
// 控件入树后还要等命中测试通过，不能只等文字出现。
Future<void> _pumpUntil(WidgetTester tester, Finder finder) async {
  await pumpUntilFound(tester, finder, step: const Duration(milliseconds: 16));
}

Future<void> _tapReady(WidgetTester tester, Finder finder) async {
  final Finder target = finder.hitTestable();
  await _pumpUntil(tester, target);
  await tester.tap(target);
}

void main() {
  late Directory root;
  late FushiDatabase db;
  late OnlineMangaLibraryService library;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    root = await Directory.systemTemp.createTemp('manga_series_rm_');
    EpubStorage.debugBaseDirectoryOverride = root.path;
    // deleteBook 的尾活会经 path_provider 找有声书持久目录；测试里没有插件实现
    // 会抛 MissingPluginException，把同一个 try 里后面的解压目录清理一起带掉。
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (MethodCall call) async => p.join(root.path, call.method),
        );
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    EpubStorage.debugBaseDirectoryOverride = null;
    await db.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('最终侧车写出后、删行前，另一连接不能抢到 WAL 写锁', () async {
    final String path = p.join(root.path, 'shelf.db');
    final FushiDatabase disk = FushiDatabase.atFile(path);
    try {
      final OnlineMangaLibraryService shelf = OnlineMangaLibraryService(
        database: disk,
        rootDirectory: Directory(p.join(root.path, 'disk-books')),
        adapter: _FakeAdapter(),
      );
      final EpubBookRow row = await shelf.add(_entry());
      final raw.Database other = raw.sqlite3.open(path);
      try {
        other.execute('PRAGMA busy_timeout = 0');
        expect(other.select('PRAGMA journal_mode').single.values.single, 'wal');
        final int count = await removeOnlineMangaKeepingDownloads(
          disk,
          row.bookKey,
          () async {
            expect(
              () => other.execute('BEGIN IMMEDIATE'),
              throwsA(
                isA<raw.SqliteException>().having(
                  (raw.SqliteException error) => error.resultCode,
                  'SQLITE_BUSY',
                  5,
                ),
              ),
            );
            return disk.deleteEpubBook(row.bookKey, tombstone: true);
          },
        );
        expect(count, 1);
        other.execute('BEGIN IMMEDIATE');
        other.execute('ROLLBACK');
      } finally {
        other.close();
      }
    } finally {
      await disk.close();
    }
  });

  test('移出期间排队的后台刷新不得覆盖保留下载的最终侧车', () async {
    final OnlineMangaLibraryEntry entry = _entry();
    final EpubBookRow row = await library.add(entry);
    final String dir = rootRegistry.localPathOrEmpty(row.extractDir);
    final Completer<void> ready = Completer<void>();
    final Completer<void> release = Completer<void>();
    await library.setSubscription(
      bookKey: row.bookKey,
      entry: entry,
      subscribed: true,
      autoDownload: false,
    );
    final Future<int> removal = removeOnlineMangaKeepingDownloads(
      db,
      row.bookKey,
      () async {
        ready.complete();
        await release.future;
        return db.deleteEpubBook(row.bookKey, tombstone: true);
      },
    );
    await Future.any<void>(<Future<void>>[
      ready.future,
      removal.then<void>((int _) {
        if (!ready.isCompleted) fail('移出时未调用删行回调');
      }),
    ]);
    final Future<OnlineMangaLibraryEntry?> refresh = library.refresh(
      bookKey: row.bookKey,
      existing: entry,
      series: entry.series,
      chapters: entry.chapters.reversed.toList(),
    );
    final Future<void> queued = writeOnlineMangaShelfSidecar(db, row.bookKey);
    release.complete();
    expect(await removal, 1);
    await refresh;
    await queued;
    expect(await db.getEpubBook(row.bookKey), isNull);
    final OnlineMangaShelfSidecar? latest = await OnlineMangaShelfSidecar.read(
      dir,
    );
    expect(latest!.entry.subscribed, isTrue);
    expect(latest.entry.chapters.first.key, entry.chapters.first.key);
    expect(latest.uid, row.uid);
  });

  testWidgets('在库态按钮是「移出」；确认后书、下载目录、章节状态一起删，页面退回未入库', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final _TestAppModel appModel = _TestAppModel(db, library, root);

    late String bookKey;
    late String bookUid;
    late String extractDir;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      bookUid = row.uid;
      extractDir = rootRegistry.localPathOrEmpty(row.extractDir);
      await _writeDownloadedChapter(
        rootRegistry.localPathOrEmpty(row.extractDir),
        '/chapter/1',
      );
      await db.saveMangaChapterState(
        bookUid: row.uid,
        chapterKey: '/chapter/1',
        lastPage: 3,
        readAt: 1,
      );
      await tester.pumpWidget(_harness(appModel, bookKey));
      await _pumpUntil(
        tester,
        find.byKey(
          const ValueKey<String>('manga_series_remove_from_bookshelf'),
        ),
      );
      // 删前先确认「已下载」状态位真的渲染出来了，删后的 findsNothing 才有意义。
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
      );
    });
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
      findsOneWidget,
    );
    // 刷新事务横跨侧车文件 IO；不能在没有推进真实事件循环的 fake zone 里排队查库。
    await tester.runAsync(() async {
      expect(await db.getMangaChapterStates(bookUid), isNotEmpty);
    });
    expect(
      find.byKey(const ValueKey<String>('manga_series_remove_from_bookshelf')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_series_add_to_bookshelf')),
      findsNothing,
      reason: '在库态不再显示「加入」',
    );

    await tester.runAsync(() async {
      await _tapReady(
        tester,
        find.byKey(
          const ValueKey<String>('manga_series_remove_from_bookshelf'),
        ),
      );
      // 与书架长按删除同一个确认框：披露 + 「删除」。「保留已下载章节」默认勾上，
      // 这条用例验「连目录一起删」，先取消勾选。
      await _pumpUntil(tester, find.text(t.dialog_delete));
      await _tapReady(
        tester,
        find.byKey(const ValueKey<String>('delete-keep-downloads')),
      );
      await tester.pump();
      await _tapReady(tester, find.text(t.dialog_delete));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_series_add_to_bookshelf')),
      );
    });

    await tester.runAsync(() async {
      expect(await db.getEpubBook(bookKey), isNull, reason: 'DB 行已删');
      expect(
        await db.getMangaChapterStates(bookUid),
        isEmpty,
        reason: '章节状态随书级联删',
      );
    });
    expect(
      Directory(extractDir).existsSync(),
      isFalse,
      reason: '解压目录（含已下载章节）已删',
    );
    expect(
      find.byKey(const ValueKey<String>('manga_series_add_to_bookshelf')),
      findsOneWidget,
      reason: '页面退回未入库态，可再次加入',
    );
    // 章节列表还在：条目本身没丢，只是不在库了。
    expect(find.text('Chapter 1'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
      findsNothing,
      reason: '下载状态位随删除清空',
    );
  });

  testWidgets('默认保留已下载章节：只删书架行，目录与侧车留在下载根，可原样重新入库', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final _TestAppModel appModel = _TestAppModel(db, library, root);

    late String bookKey;
    late String bookUid;
    late String extractDir;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      bookUid = row.uid;
      extractDir = rootRegistry.localPathOrEmpty(row.extractDir);
      await _writeDownloadedChapter(
        rootRegistry.localPathOrEmpty(row.extractDir),
        '/chapter/1',
      );
      await tester.pumpWidget(_harness(appModel, bookKey));
      await _pumpUntil(
        tester,
        find.byKey(
          const ValueKey<String>('manga_series_remove_from_bookshelf'),
        ),
      );
      await _tapReady(
        tester,
        find.byKey(
          const ValueKey<String>('manga_series_remove_from_bookshelf'),
        ),
      );
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('delete-keep-downloads')),
      );
      await _tapReady(tester, find.text(t.dialog_delete));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_series_add_to_bookshelf')),
      );
    });

    await tester.runAsync(() async {
      expect(await db.getEpubBook(bookKey), isNull, reason: '书架行已删');
    });
    expect(
      p.isWithin(p.join(root.path, 'anime_downloads', 'content'), extractDir),
      isTrue,
      reason: '在线漫画书目录住在下载根里',
    );
    expect(Directory(extractDir).existsSync(), isTrue, reason: '目录保留');
    expect(
      File(p.join(extractDir, kOnlineMangaShelfSidecarFileName)).existsSync(),
      isTrue,
      reason: '侧车写好了，重新入库才认得出来源',
    );

    await tester.runAsync(() async {
      final OnlineMangaReshelf reshelf = OnlineMangaReshelf(database: db);
      final OnlineMangaReshelfScan scan = await reshelf.scan();
      expect(
        scan.recoverable.map((RecoverableOnlineManga r) => r.bookKey),
        <String>[bookKey],
      );
      expect(scan.recoverable.single.downloadedChapterCount, 1);
      final EpubBookRow back = await reshelf.reshelve(scan.recoverable.single);
      expect(back.bookKey, bookKey, reason: 'bookKey 不变');
      expect(back.uid, bookUid, reason: 'uid 不变：卡片来源先按 uid 找书');
      expect(rootRegistry.resolveNullable(back.extractDir), extractDir);
      expect((await reshelf.scan()).recoverable, isEmpty);
    });
  });

  testWidgets('确认框点取消：什么都不删', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final _TestAppModel appModel = _TestAppModel(db, library, root);

    late String bookKey;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      await tester.pumpWidget(_harness(appModel, bookKey));
      await _pumpUntil(
        tester,
        find.byKey(
          const ValueKey<String>('manga_series_remove_from_bookshelf'),
        ),
      );
      await _tapReady(
        tester,
        find.byKey(
          const ValueKey<String>('manga_series_remove_from_bookshelf'),
        ),
      );
      await _pumpUntil(tester, find.text(t.dialog_cancel));
      await _tapReady(tester, find.text(t.dialog_cancel));
      // 取消不会等待进页时的自动刷新，写侧车结束后才能释放临时目录。
      await pumpUntilGone(
        tester,
        find.byKey(const ValueKey<String>('manga_series_refreshing')),
        step: const Duration(milliseconds: 16),
      );
      // 取消 = 关弹窗：等弹窗真的关了（关闭动画走 fake 时钟），再断言书还在、按钮还在。
      await pumpUntilGone(
        tester,
        find.text(t.dialog_cancel),
        step: const Duration(milliseconds: 50),
      );
    });
    await tester.runAsync(() async {
      expect(await db.getEpubBook(bookKey), isNotNull);
    });
    expect(
      find.byKey(const ValueKey<String>('manga_series_remove_from_bookshelf')),
      findsOneWidget,
    );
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
