// BUG-4337（反馈 tHFnpAFrX9）：经 Mihon 扩展源（Keiyoushi / Rawkuma）收进书架的在线
// 漫画在云通道「立即同步」恒失败，且用户看不到任何原因。
//
// 根因：在线漫画的 `chaptersJson` 存的是**章节清单**（`OnlineMangaChapter.toJson`，
// 只有 key / name / raw…，没有 `characters`），而 `_syncBookProgress` 不分格式地
// `parseChaptersJson(book.chaptersJson)`，在 `m['characters'] as int` 上抛 TypeError；
// syncBook 把它收进 `SyncBookResult.error`，对比弹窗只 `developer.log`、SnackBar 只报
// 书名就关框——用户日志里没有、界面上也没有原因。
//
// v183（设计 §3.9 L1）起章节式在线漫画没有书级进度（进度只在各章上，云盘的书级进度文件
// 装不下「哪一章」），云通道对它的书级进度不收不发，阅读统计照常交换（方向按统计自己的
// 时刻定）；失败可见性改用本地卷（有书级进度）钉。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/sync/paged_book_sync_position.dart';
import 'package:fushi/src/sync/position_converter.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_compare_dialog.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi/src/sync/sync_manager.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/sync_compare_fixture.dart';

const String _title = 'Mieruko-chan';

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

const List<OnlineMangaChapter> _chapters = <OnlineMangaChapter>[
  OnlineMangaChapter(
    key: '/manga/mieruko-chan/chapter-2',
    name: 'Chapter 2',
    raw: <String, Object?>{'url': '/manga/mieruko-chan/chapter-2'},
  ),
  OnlineMangaChapter(
    key: '/manga/mieruko-chan/chapter-1',
    name: 'Chapter 1',
    raw: <String, Object?>{'url': '/manga/mieruko-chan/chapter-1'},
  ),
];

const OnlineMangaLibraryEntry _entry = OnlineMangaLibraryEntry(
  runtime: OnlineMangaRuntimeKind.mihon,
  extensionPackage: 'eu.kanade.tachiyomi.extension.en.rawkuma',
  sourceId: '1',
  series: OnlineMangaSeries(
    key: '/manga/mieruko-chan',
    title: _title,
    raw: <String, Object?>{},
  ),
  chapters: _chapters,
);

const String _bookKey = 'online-manga-mihon-rawkuma-mieruko';

/// 与 `OnlineMangaLibraryService.add` 写的行同形：format=manga、chaptersJson 是章节
/// 清单、sourceMetadata 是在线条目、extractDir 只有占位 manga.json（无页图）。
Future<EpubBookRow> _insertOnlineManga(FushiDatabase db) async {
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: _bookKey,
      title: _title,
      epubPath: 'manga.json',
      extractDir: rootRegistry.toStored('/nonexistent/online-manga/$_bookKey'),
      chapterCount: _chapters.length,
      chaptersJson: jsonEncode(<Map<String, Object?>>[
        for (final OnlineMangaChapter c in _chapters) c.toJson(),
      ]),
      sourceMetadata: Value<String?>(_entry.encode()),
      importedAt: 1,
      format: Value<String>(BookFormat.manga.dbValue),
    ),
  );
  return (await db.getEpubBook(_bookKey))!;
}

const String _volumeKey = 'local-manga-volume';
const String _volumeTitle = 'Local Volume';

/// 本地漫画卷：单章作品，书级进度是本地卷那一章状态的投影。
Future<EpubBookRow> _insertLocalVolume(FushiDatabase db) async {
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: _volumeKey,
      title: _volumeTitle,
      epubPath: 'manga.json',
      extractDir: StoredPath.external('/nonexistent/manga/$_volumeKey'),
      chapterCount: 20,
      chaptersJson: '[]',
      importedAt: 1,
      format: Value<String>(BookFormat.manga.dbValue),
    ),
  );
  return (await db.getEpubBook(_volumeKey))!;
}

Future<void> _setLocalPage(
  FushiDatabase db,
  EpubBookRow book,
  int page, {
  int updatedAt = 2000,
}) => db.putBookPosition(
  BookPosition(
    bookUid: book.uid,
    sectionIndex: page,
    normCharOffset: 0,
    charOffset: 0,
    updatedAt: updatedAt,
  ),
);

/// 单本书的云文件箱。[failProgressUpload] 让进度上传抛错（验证失败可见性）。
class _CloudBackend implements SyncBackend {
  _CloudBackend({this.remotePage, this.failProgressUpload = false});

  final int? remotePage;
  final bool failProgressUpload;
  static const int remoteUpdatedAt = 1000;
  TtuProgress? exported;

  static const String _root = 'root';
  static const String _folder = 'folder1';

  @override
  Future<String> findOrCreateRootFolder() async => _root;
  @override
  String? get cachedRootFolderId => _root;
  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) async => _folder;
  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) async =>
      remotePage == null
      ? const SyncFileTrio()
      : SyncFileTrio(
          progress: SyncFileRef(
            id: 'prog1',
            name: 'progress_1_6_${remoteUpdatedAt}_0.0.json',
          ),
        );
  @override
  Future<TtuProgress> getProgressFile(String fileId) async => TtuProgress(
    dataId: 0,
    exploredCharCount: remotePage!,
    progress: 0,
    lastBookmarkModified: remoteUpdatedAt,
  );
  @override
  Future<void> updateProgressFile({
    required String folderId,
    required String? fileId,
    required TtuProgress progress,
  }) async {
    if (failProgressUpload) throw StateError('progress upload refused');
    exported = progress;
  }

  @override
  void clearCache() {}
  @override
  void restoreCache({
    String? rootFolderId,
    Map<String, String>? titleToFolderId,
  }) {}
  @override
  Map<String, String> get cachedFolderIds => const <String, String>{};
  @override
  void evictFolderId(String folderId) {}
  @override
  void cacheBookFolderIds(List<SyncFileRef> folders) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
    'unexpected backend call: ${invocation.memberName}',
  );
}

/// 章节式漫画的统计交换用：书文件夹里只有一份统计文件（可无），记下读 / 写。
class _StatsBackend extends _CloudBackend {
  _StatsBackend(this.remoteStats);

  /// 远端统计文件内容；空 = 远端没有统计文件。
  final List<TtuStatistics> remoteStats;
  int statsReads = 0;
  List<TtuStatistics>? uploadedStats;

  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) async =>
      remoteStats.isEmpty
      ? const SyncFileTrio()
      : SyncFileTrio(
          statistics: SyncFileRef(
            id: 'stats1',
            name: statisticsFileName(remoteStats),
          ),
        );

  @override
  Future<List<TtuStatistics>> getStatsFile(String fileId) async {
    statsReads++;
    return remoteStats;
  }

  @override
  Future<void> updateStatsFile({
    required String folderId,
    required String? fileId,
    required List<TtuStatistics> stats,
  }) async => uploadedStats = stats;
}

TtuStatistics _stat(String dateKey, int chars, int modified) => TtuStatistics(
  title: _title,
  dateKey: dateKey,
  charactersRead: chars,
  readingTimeSec: chars / 10,
  minReadingSpeed: 0,
  altMinReadingSpeed: 0,
  lastReadingSpeed: 0,
  maxReadingSpeed: 0,
  lastStatisticModified: modified,
);

Future<void> _setLocalStat(FushiDatabase db, TtuStatistics stat) =>
    db.setReadingStatistic(
      ReadingStatisticsCompanion(
        title: Value<String>(stat.title),
        dateKey: Value<String>(stat.dateKey),
        charactersRead: Value<int>(stat.charactersRead),
        readingTimeMs: Value<int>((stat.readingTimeSec * 1000).round()),
        lastStatisticModified: Value<int>(stat.lastStatisticModified),
      ),
    );

Future<Map<String, int>> _localCharsByDay(FushiDatabase db) async =>
    <String, int>{
      for (final ReadingStatisticRow row
          in await db.getReadingStatisticsForTitle(_title))
        row.dateKey: row.charactersRead,
    };

Future<SyncBookResult> _syncStats(
  FushiDatabase db,
  SyncBackend backend,
  EpubBookRow book, {
  StatisticsSyncMode mode = StatisticsSyncMode.merge,
  SyncDirection? direction,
}) => SyncManager(db: db, backend: backend).syncBook(
  book: book,
  direction: direction,
  syncStats: true,
  statsSyncMode: mode,
  syncAudioBook: false,
);

/// 对比弹窗用：远端没有这本书（「No data」），进度上传被拒。
class _FailingUploadCompareBackend extends FakeCompareBackend {
  _FailingUploadCompareBackend() : super(<String, RemoteBookFixture>{});

  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) async => 'f-new';

  @override
  Future<void> updateProgressFile({
    required String folderId,
    required String? fileId,
    required TtuProgress progress,
  }) async => throw StateError('progress upload refused');
}

Future<SyncBookResult> _sync(
  FushiDatabase db,
  SyncBackend backend,
  EpubBookRow book,
  SyncDirection? direction,
) => SyncManager(db: db, backend: backend).syncBook(
  book: book,
  direction: direction,
  syncStats: false,
  statsSyncMode: StatisticsSyncMode.merge,
  syncAudioBook: false,
);

Iterable<ErrorLogEntry> _syncLogEntriesFor(String bookKey) => ErrorLogService
    .instance
    .entries
    .where((ErrorLogEntry e) => e.error.contains('book=$bookKey'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('根因：在线漫画的章节清单不是字符表，同步走 syncChapterCharTable 不解析', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _insertOnlineManga(db);

    // 旧路径：按字符表解析章节清单必抛（这就是「立即同步」恒失败的那一下）。
    expect(
      () => parseChaptersJson(book.chaptersJson),
      throwsA(isA<TypeError>()),
    );
    expect(syncChapterCharTable(book), isEmpty);
    expect(syncBookSourceKind(book), 'online-manga:mihon');
  });

  test('章节式在线漫画：云通道不收不发书级进度，章状态原样', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _insertOnlineManga(db);
    expect(book.progressShape.hasBookLevel, isFalse);
    await db.saveMangaChapterState(
      bookUid: book.uid,
      chapterKey: _chapters.first.key,
      lastPage: 4,
    );
    for (final SyncDirection? direction in <SyncDirection?>[
      SyncDirection.exportToTtu,
      SyncDirection.importFromTtu,
      null,
    ]) {
      final _CloudBackend backend = _CloudBackend(remotePage: 7);
      final SyncBookResult result = await _sync(db, backend, book, direction);
      expect(result.error, isNull, reason: '$direction');
      expect(result.direction, SyncResult.skipped, reason: '$direction');
      expect(backend.exported, isNull, reason: '$direction');
    }
    expect(
      (await db.getMangaChapterState(
        bookUid: book.uid,
        chapterKey: _chapters.first.key,
      ))!.lastPage,
      4,
    );
    expect(await db.getBookPosition(book.uid), isNull);
  });

  group('章节式在线漫画：阅读统计照常交换（不借书级进度的方向）', () {
    test('merge：两端各有对方没有的日子 → 一轮并成并集，两端都补齐', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final EpubBookRow book = await _insertOnlineManga(db);
      await _setLocalStat(db, _stat('2026-11-02', 300, 3000));
      final _StatsBackend backend = _StatsBackend(<TtuStatistics>[
        _stat('2026-11-01', 100, 2000),
      ]);

      final SyncBookResult result = await _syncStats(db, backend, book);

      expect(result.error, isNull);
      expect(result.direction, SyncResult.exported);
      expect(await _localCharsByDay(db), <String, int>{
        '2026-11-01': 100,
        '2026-11-02': 300,
      });
      expect(
        <String>{
          for (final TtuStatistics s in backend.uploadedStats!) s.dateKey,
        },
        <String>{'2026-11-01', '2026-11-02'},
      );
      expect(backend.exported, isNull, reason: '书级进度仍不发');
      expect(await db.getBookPosition(book.uid), isNull);
    });

    test('merge：远端较新且本地是它的子集 → 只落库、不上传', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final EpubBookRow book = await _insertOnlineManga(db);
      await _setLocalStat(db, _stat('2026-11-01', 100, 2000));
      final _StatsBackend backend = _StatsBackend(<TtuStatistics>[
        _stat('2026-11-01', 100, 2000),
        _stat('2026-11-02', 300, 3000),
      ]);

      final SyncBookResult result = await _syncStats(db, backend, book);

      expect(result.direction, SyncResult.imported);
      expect(backend.uploadedStats, isNull);
      expect(await _localCharsByDay(db), <String, int>{
        '2026-11-01': 100,
        '2026-11-02': 300,
      });
    });

    test('两端统计时刻相同 → 判一致，不读远端文件', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final EpubBookRow book = await _insertOnlineManga(db);
      await _setLocalStat(db, _stat('2026-11-01', 100, 2000));
      final _StatsBackend backend = _StatsBackend(<TtuStatistics>[
        _stat('2026-11-01', 100, 2000),
      ]);

      final SyncBookResult result = await _syncStats(db, backend, book);

      expect(result.direction, SyncResult.synced);
      expect(backend.statsReads, 0);
      expect(backend.uploadedStats, isNull);
    });

    test('replace：时刻较新的一端整份为准', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final EpubBookRow book = await _insertOnlineManga(db);
      await _setLocalStat(db, _stat('2026-11-01', 100, 2000));
      final _StatsBackend newerRemote = _StatsBackend(<TtuStatistics>[
        _stat('2026-11-01', 250, 4000),
      ]);

      final SyncBookResult imported = await _syncStats(
        db,
        newerRemote,
        book,
        mode: StatisticsSyncMode.replace,
      );
      expect(imported.direction, SyncResult.imported);
      expect(newerRemote.uploadedStats, isNull);
      expect(await _localCharsByDay(db), <String, int>{'2026-11-01': 250});

      await _setLocalStat(db, _stat('2026-11-01', 400, 9000));
      final _StatsBackend olderRemote = _StatsBackend(<TtuStatistics>[
        _stat('2026-11-01', 999, 5000),
      ]);
      final SyncBookResult exported = await _syncStats(
        db,
        olderRemote,
        book,
        mode: StatisticsSyncMode.replace,
      );
      expect(exported.direction, SyncResult.exported);
      expect(olderRemote.uploadedStats!.single.charactersRead, 400);
      expect(await _localCharsByDay(db), <String, int>{'2026-11-01': 400});
    });

    test('手动「用远端」只落库、不上传', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final EpubBookRow book = await _insertOnlineManga(db);
      await _setLocalStat(db, _stat('2026-11-02', 300, 3000));
      final _StatsBackend backend = _StatsBackend(<TtuStatistics>[
        _stat('2026-11-01', 100, 2000),
      ]);

      final SyncBookResult imported = await _syncStats(
        db,
        backend,
        book,
        direction: SyncDirection.importFromTtu,
      );
      expect(imported.direction, SyncResult.imported);
      expect(backend.uploadedStats, isNull);
      expect(await _localCharsByDay(db), <String, int>{
        '2026-11-01': 100,
        '2026-11-02': 300,
      });
    });

    test('变更门的本地戳：统计行按书名取最新修改时刻', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      await _setLocalStat(db, _stat('2026-11-01', 100, 2000));
      await _setLocalStat(db, _stat('2026-11-02', 300, 3000));

      expect(
        await db.getReadingStatisticsLatestModifiedByTitle(),
        <String, int>{_title: 3000},
      );
    });
  });

  test('本地漫画卷：用本地导出页码，用远端时页码原样落地', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _insertLocalVolume(db);
    await _setLocalPage(db, book, 1);
    final _CloudBackend backend = _CloudBackend();
    final SyncBookResult exported = await _sync(
      db,
      backend,
      book,
      SyncDirection.exportToTtu,
    );
    expect(exported.error, isNull);
    expect(exported.direction, SyncResult.exported);
    expect(backend.exported!.exploredCharCount, 1);

    await _setLocalPage(db, book, 0, updatedAt: 500);
    final SyncBookResult imported = await _sync(
      db,
      _CloudBackend(remotePage: 7),
      book,
      SyncDirection.importFromTtu,
    );
    expect(imported.error, isNull);
    expect(imported.direction, SyncResult.imported);
    expect((await db.getBookPosition(book.uid))!.sectionIndex, 7);
    expect(await db.getReaderPosition(book.uid), isNull);
  });

  test('syncBook 失败进 app 日志：带书 key、来源类型与阶段', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _insertLocalVolume(db);
    await _setLocalPage(db, book, 1);
    final int before = _syncLogEntriesFor(_volumeKey).length;

    final SyncBookResult result = await _sync(
      db,
      _CloudBackend(failProgressUpload: true),
      book,
      SyncDirection.exportToTtu,
    );

    expect(result.error, contains('progress upload refused'));
    expect(classifySyncApply(result), SyncApplyOutcome.failed);
    final List<ErrorLogEntry> logged = _syncLogEntriesFor(
      _volumeKey,
    ).skip(before).toList();
    expect(logged, hasLength(1));
    expect(logged.single.source, 'SyncManager.syncBook');
    expect(logged.single.error, contains('source=manga'));
    expect(logged.single.error, contains('stage=progress'));
    expect(logged.single.error, contains('progress upload refused'));
    expect(logged.single.stackTrace, isNotNull);
  });

  test('applySyncCompareChoices 把失败原因带回给调用方', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final EpubBookRow book = await _insertLocalVolume(db);
    await _setLocalPage(db, book, 1);
    final _FailingUploadCompareBackend backend = _FailingUploadCompareBackend();
    final List<SyncCompareEntry> entries = await fetchCompareDataForTest(
      db,
      backend,
    );
    final SyncCompareEntry entry = entries.singleWhere(
      (SyncCompareEntry e) => e.title == _volumeTitle,
    );

    final SyncCompareApplyResult result = await applySyncCompareChoices(
      db: db,
      backend: backend,
      actionable: <SyncCompareEntry>[entry],
      choices: <String, SyncChoice>{_volumeTitle: SyncChoice.useLocal},
      tempDir: Directory.systemTemp,
    );

    expect(result.applied, 0);
    expect(result.errors, <String>[_volumeTitle]);
    expect(
      result.failureReasons[_volumeTitle],
      contains('progress upload refused'),
    );
    expect(result.describeFailures(), startsWith('$_volumeTitle: '));
  });

  group('对比弹窗', () {
    setUp(() => LocaleSettings.setLocale(AppLocale.en));

    testWidgets('「立即同步」失败：弹窗不关，框内显示书名与失败原因', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final EpubBookRow book = await _insertLocalVolume(db);
      await _setLocalPage(db, book, 1);

      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: SyncCompareDialog(
                db: db,
                backend: _FailingUploadCompareBackend(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Finder apply = find.text(t.sync_compare_apply(count: 1));
      expect(apply, findsOneWidget);

      await tester.tap(apply);
      await tester.pumpAndSettle();

      // 弹窗还在（不再「SnackBar 只报书名就关框」），失败原因显示在框里。
      expect(find.byType(SyncCompareDialog), findsOneWidget);
      expect(
        find.textContaining('$_volumeTitle: ', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('progress upload refused', findRichText: true),
        findsOneWidget,
      );
    });
  });
}
