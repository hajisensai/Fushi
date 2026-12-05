// 删书原语 `ReaderFushiSource.deleteBook` 的三处清理缺口（路线图 #3722 c37）：
// - BUG-4979：appModel 可选、多数调用点不传 → override 封面文件不清，同名书重新导入
//   （bookKey = 净化后的书名，同名即同键）后旧封面复活。先在 develop 上复现过一次：
//   不传 appModel 删书 → 同名重导 → resolveOverrideThumbnailFile 非空。
// - BUG-4996：每删一本都跑一次整库 VACUUM + wal_checkpoint，批删 N 本串行 N 次。
// - BUG-5011：「同步删除」的墓碑写入失败被 `catch (_)` 吞掉，无日志。
// 真实内存 Drift 库 + 真实删书原语；VACUUM 计数与墓碑写失败都经 Drift 拦截器观测 /
// 注入，不碰用户库。
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/kavita/kavita_book_binding.dart';
import 'package:fushi/src/media/kavita/kavita_book_service.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show AudiobookStorage, SrtBook, SrtBookRepository;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart' show DeleteScope;
import 'package:fushi_engine/sync/local_library_host_service.dart';

import '../../helpers/test_platform_services.dart';
import '../../support/app_host_test_assembly.dart';

class _ThumbAppModel extends AppModel {
  _ThumbAppModel(this._thumbs) : super(testPlatformServices());
  final Directory _thumbs;
  @override
  Directory get thumbnailsDirectory => _thumbs;
}

/// 记下所有 custom 语句（数 VACUUM），可按需让墓碑表的插入失败。
class _Recorder extends QueryInterceptor {
  final List<String> customStatements = <String>[];
  bool failTombstoneInsert = false;

  int get vacuumCount =>
      customStatements.where((String s) => s.trim() == 'VACUUM').length;

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    customStatements.add(statement);
    return super.runCustom(executor, statement, args);
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (failTombstoneInsert && statement.contains('sync_deletion_tombstones')) {
      throw StateError('injected sync tombstone write failure');
    }
    return super.runInsert(executor, statement, args);
  }
}

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Recorder recorder;
  late FushiDatabase db;
  late AppModel app;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('fushi_delete_cleanup');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => root.path,
    );
    recorder = _Recorder();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(recorder),
    );
    await db.prefsCore.load();
    // 先打开并迁移，再开始记录。
    await db.customSelect('SELECT 1').get();
    recorder.customStatements.clear();
    MediaSource.setDatabase(db);
    final Directory thumbs = Directory('${root.path}/thumbs')..createSync();
    app = _ThumbAppModel(thumbs);
  });
  tearDown(() async {
    await db.close();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  EpubBooksCompanion bookRow(String key, {String? sourceMetadata}) =>
      EpubBooksCompanion.insert(
        bookKey: key,
        title: key,
        epubPath: '/tmp/$key.epub',
        extractDir: rootRegistry.toStored('${root.path}/extract/$key'),
        chapterCount: 1,
        chaptersJson: '["ch1"]',
        importedAt: 1,
        sourceMetadata: sourceMetadata == null
            ? const Value<String?>.absent()
            : Value<String?>(sourceMetadata),
      );

  MediaItem itemFor(String bookKey) {
    final ReaderFushiSource src = ReaderFushiSource.instance;
    return MediaItem(
      mediaIdentifier: ReaderFushiSource.mediaIdentifierFor(bookKey),
      title: '',
      mediaTypeIdentifier: src.mediaType.uniqueKey,
      mediaSourceIdentifier: src.uniqueKey,
      position: 0,
      duration: 1,
      canDelete: false,
      canEdit: true,
    );
  }

  /// 给这本书写一个 override 封面文件（与「编辑封面」落盘的规范路径相同）。
  File writeOverrideCover(String bookKey) => File(
    ReaderFushiSource.instance.getOverrideThumbnailFilename(
      appModel: app,
      item: itemFor(bookKey),
    ),
  )..writeAsBytesSync(<int>[1, 2, 3]);

  File? resolvedCover(String bookKey) => ReaderFushiSource.instance
      .resolveOverrideThumbnailFile(appModel: app, item: itemFor(bookKey));

  group('#3722 c37 审查遗留：互联 host 侧删书清 DB 行外资源', () {
    LocalLibraryHostService hostFor() => partialLibraryHost(
      database: () => db,
      dictionaryResourceRoot: root,
      refreshDictionaryCache: () async {},
      runExclusive: (Future<void> Function() body) => body(),
      // 与 AppModel 里的接线同一个调用。
      cleanupBookOnDisk: (EpubBookRow row) =>
          ReaderFushiSource.instance.cleanupBookFilesForHostDelete(
            thumbnailsDirectory: app.thumbnailsDirectory,
            row: row,
          ),
    );

    test('对端删书：override 封面清掉、同名重导不复活；持久目录不由删书路径删（归回收器，BUG-5825）', () async {
      await db.insertEpubBook(bookRow('Hosted'));
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srt/hosted',
          title: 'Hosted',
          srtPath: rootRegistry.toStored('/tmp/hosted.srt'),
          importedAt: 0,
          bookKey: const Value<String>('Hosted'),
        ),
      );
      final Directory bookAudio = await AudiobookStorage.ensurePersistDir(
        'Hosted',
      );
      File('${bookAudio.path}/a.mp3').writeAsBytesSync(<int>[1]);
      final Directory srtAudio = await AudiobookStorage.ensurePersistDir(
        'srt/hosted',
      );
      File('${srtAudio.path}/b.mp3').writeAsBytesSync(<int>[2]);
      final File cover = writeOverrideCover('Hosted');

      await hostFor().deleteBook('Hosted');

      expect(await db.getEpubBook('Hosted'), isNull);
      expect(bookAudio.existsSync(), isTrue, reason: '持久目录只由回收器删');
      expect(srtAudio.existsSync(), isTrue);
      expect(cover.existsSync(), isFalse);
      await db.insertEpubBook(bookRow('Hosted'));
      expect(resolvedCover('Hosted'), isNull);
    });

    test('删行失败：书还在，有声书 / 配对字幕书持久目录与封面一样都不能先没了', () async {
      await db.insertEpubBook(bookRow('HostKept'));
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srt/kept',
          title: 'HostKept',
          srtPath: rootRegistry.toStored('/tmp/kept.srt'),
          importedAt: 0,
          bookKey: const Value<String>('HostKept'),
        ),
      );
      final Directory bookAudio = await AudiobookStorage.ensurePersistDir(
        'HostKept',
      );
      File('${bookAudio.path}/a.mp3').writeAsBytesSync(<int>[1]);
      final Directory srtAudio = await AudiobookStorage.ensurePersistDir(
        'srt/kept',
      );
      File('${srtAudio.path}/b.mp3').writeAsBytesSync(<int>[2]);
      final File cover = writeOverrideCover('HostKept');
      // 删行在 DB 层失败（库忙 / 约束等）：用触发器注入。
      await db.customStatement(
        'CREATE TRIGGER inject_epub_delete_failure BEFORE DELETE ON epub_books '
        "BEGIN SELECT RAISE(ABORT, 'injected delete failure'); END",
      );

      await expectLater(hostFor().deleteBook('HostKept'), throwsA(anything));

      expect(await db.getEpubBook('HostKept'), isNotNull);
      expect(bookAudio.existsSync(), isTrue, reason: '书还在，有声书副本不能先删');
      expect(srtAudio.existsSync(), isTrue);
      expect(cover.existsSync(), isTrue, reason: '书还在，override 封面不能先清');
    });

    test('AppModel 的 host 服务接了这条清理', () {
      final String src = File(
        'lib/src/sync/sync_host_assembly.dart',
      ).readAsStringSync();
      // 宿主依赖在 AppLibraryHost 的 `LibraryHostDependencies(...)` 里给（库服务由 build 拿这一份装），
      // 钩子表与库服务读的是同一份。
      final int start = src.indexOf('dependencies: LibraryHostDependencies(');
      expect(start, isNonNegative);
      final int end = src.indexOf('build: (LibraryHostDependencies', start);
      expect(end, greaterThan(start));
      final String ctor = src.substring(start, end);
      expect(
        ctor,
        contains('bookDiskCleanup: HostProvided<LibraryBookDiskCleanup>('),
      );
      expect(ctor, contains('cleanupBookFilesForHostDelete('));
    });
  });

  group('BUG-4979 删书清 override 封面，同名重导不复活', () {
    test('书架删书后同名书重新导入，没有旧封面', () async {
      await db.insertEpubBook(bookRow('Kokoro'));
      final File cover = writeOverrideCover('Kokoro');

      final DeleteBookResult r = await ReaderFushiSource.instance.deleteBook(
        db: db,
        bookKey: 'Kokoro',
        thumbnailsDirectory: app.thumbnailsDirectory,
      );
      expect(r.deleted, isTrue);
      expect(cover.existsSync(), isFalse);

      // 同名重导 = 同一个 bookKey。
      await db.insertEpubBook(bookRow('Kokoro'));
      expect(resolvedCover('Kokoro'), isNull);
    });

    test('BUG-5825：删书不直接删有声书 / 字幕书持久目录，它们以这本书的受管文件交给回收器', () async {
      await db.insertEpubBook(bookRow('Owned'));
      await db.customStatement(
        'INSERT INTO audiobooks (book_key, alignment_format, alignment_path) '
        "VALUES ('Owned', 'srt', '')",
      );
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srt/owned',
          title: 'Owned',
          srtPath: rootRegistry.toStored('/tmp/owned.srt'),
          importedAt: 0,
          bookKey: const Value<String>('Owned'),
        ),
      );
      final Directory bookAudio = await AudiobookStorage.ensurePersistDir(
        'Owned',
      );
      File('${bookAudio.path}/a.mp3').writeAsBytesSync(<int>[1]);
      final Directory srtAudio = await AudiobookStorage.ensurePersistDir(
        'srt/owned',
      );
      File('${srtAudio.path}/b.mp3').writeAsBytesSync(<int>[2]);

      final DeleteBookResult r = await ReaderFushiSource.instance.deleteBook(
        db: db,
        bookKey: 'Owned',
        thumbnailsDirectory: app.thumbnailsDirectory,
      );
      expect(r.deleted, isTrue);
      expect(bookAudio.existsSync(), isTrue, reason: '删书路径不是删除者');
      expect(srtAudio.existsSync(), isTrue);

      // 账本跟随者排空写行时入队的书键：两个持久目录都登记在删掉的行名下、已待删，
      // 由唯一回收器 ManagedFileKeeper 删（它的删除行为见 managed_file_keeper_test）。
      final ManagedFileLedger ledger = ManagedFileLedger(
        db,
        kAppStorageAreas.managedAreas,
      );
      await ledger.drainIntake();
      for (final String key in <String>['Owned', 'srt/owned']) {
        final ManagedFileRow? row =
            await (db.select(db.managedFiles)..where(
                  ($ManagedFilesTable t) => t.relPath.equals(
                    'audiobooks/${audiobookPersistDirName(key)}',
                  ),
                ))
                .getSingleOrNull();
        expect(row?.state, 'pending_delete', reason: key);
        expect(row?.isDir, isTrue, reason: key);
      }
    });

    test('配对 EPUB 的字幕书卡删除（deleteSrtShelfBook）同样清封面', () async {
      await db.insertEpubBook(bookRow('Paired'));
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srt/paired',
          title: 'Paired',
          srtPath: rootRegistry.toStored('/tmp/paired.srt'),
          importedAt: 0,
          bookKey: const Value<String>('Paired'),
        ),
      );
      final SrtBook paired = (await SrtBookRepository(
        db,
      ).findByUid('srt/paired'))!;
      final File cover = writeOverrideCover('Paired');

      final DeleteBookResult r = await ReaderFushiSource.instance
          .deleteSrtShelfBook(
            db: db,
            book: paired,
            thumbnailsDirectory: app.thumbnailsDirectory,
          );
      expect(r.deleted, isTrue);
      expect(cover.existsSync(), isFalse);
    });

    test('Kavita「移除下载」走生产删书原语，也清封面', () async {
      await db.insertEpubBook(
        bookRow(
          'KavitaBook',
          sourceMetadata: const KavitaBookBinding(
            serverConfigId: 'srv',
            seriesId: 1,
            volumeId: 2,
            chapterId: 3,
            libraryId: 4,
            cachedOnly: false,
          ).encode(),
        ),
      );
      final File cover = writeOverrideCover('KavitaBook');

      final KavitaLocalRemoval outcome = await KavitaBookService(
        db: db,
        appModel: app,
      ).removeDownload('KavitaBook');

      expect(outcome, KavitaLocalRemoval.removed);
      expect(await db.getEpubBook('KavitaBook'), isNull);
      expect(cover.existsSync(), isFalse);
      expect(recorder.vacuumCount, 1, reason: '单本移除下载照旧回收一次');
    });

    test('没给 appModel 的 Kavita 服务实例拒绝删书（不再静默漏清封面）', () async {
      await db.insertEpubBook(
        bookRow(
          'Bound',
          sourceMetadata: const KavitaBookBinding(
            serverConfigId: 'srv',
            seriesId: 1,
            volumeId: 2,
            chapterId: 3,
            libraryId: 4,
            cachedOnly: false,
          ).encode(),
        ),
      );
      await expectLater(
        KavitaBookService(db: db).removeDownload('Bound'),
        throwsStateError,
      );
      expect(await db.getEpubBook('Bound'), isNotNull);
    });
  });

  // HBK-AUDIT-032：Kavita 自动淘汰 / 一键清理走完整删书原语，原语按 bookKey 清掉
  // override 封面与书名；而淘汰判据只保护书签 / CSS / 配对 / 标签 / 合集，漏了用户
  // 自定义的封面与书名——缓存一满，用户改的封面随缓存副本一起没了，重新缓存也取不回。
  // 真实删书原语 + 真实 override 落盘位置，不用桩。
  group('HBK-AUDIT-032 Kavita 缓存淘汰不丢用户自定义封面 / 书名', () {
    Future<void> insertCached(String key, int chapterId, int openedAt) =>
        db.insertEpubBook(
          bookRow(
            key,
            sourceMetadata: KavitaBookBinding(
              serverConfigId: 'srv',
              seriesId: 1,
              volumeId: 2,
              chapterId: chapterId,
              libraryId: 4,
              cachedOnly: true,
              lastOpenedAt: openedAt,
            ).encode(),
          ),
        );

    KavitaBookService kavita({int cacheLimit = 1}) =>
        KavitaBookService(db: db, appModel: app, cacheLimit: cacheLimit);

    test('缓存超限：带自定义封面的最旧副本不淘汰，封面文件还在', () async {
      await insertCached('Covered', 1, 1);
      await insertCached('Plain', 2, 2);
      await insertCached('Newest', 3, 3);
      final File cover = writeOverrideCover('Covered');

      final KavitaCacheCleanup result = await kavita().trimCache();

      expect(await db.getEpubBook('Covered'), isNotNull);
      expect(cover.existsSync(), isTrue, reason: '用户改的封面不能随缓存淘汰消失');
      expect(await db.getEpubBook('Plain'), isNull, reason: '淘汰落到没有自定义的副本');
      expect(await db.getEpubBook('Newest'), isNotNull);
      expect(result.removed, 1);
    });

    test('自定义书名同样算用户数据：不淘汰、不被一键清理，确认框会警告', () async {
      await insertCached('Renamed', 1, 1);
      await insertCached('Plain', 2, 2);
      await ReaderFushiSource.instance.setOverrideTitleFromMediaItem(
        item: itemFor('Renamed'),
        title: '我起的名字',
      );
      final KavitaBookService svc = kavita();

      expect(await svc.cachedBookKeys(), <String>['Plain']);
      expect(await svc.hasLocalUserData('Renamed'), isTrue);
      expect(await svc.hasLocalUserData('Plain'), isFalse);
      final KavitaCacheCleanup result = await svc.clearCache();

      expect(result.removed, 1);
      expect(await db.getEpubBook('Renamed'), isNotNull);
      expect(
        ReaderFushiSource.instance.overrideTitleForBookKey('Renamed'),
        '我起的名字',
      );
    });
  });

  group('BUG-4996 批删只回收一次数据库空间', () {
    test('单删默认照旧 VACUUM 一次', () async {
      await db.insertEpubBook(bookRow('One'));
      await ReaderFushiSource.instance.deleteBook(
        db: db,
        bookKey: 'One',
        thumbnailsDirectory: app.thumbnailsDirectory,
      );
      expect(recorder.vacuumCount, 1);
    });

    test('compactDatabase:false 逐本不回收，批末回收一次', () async {
      for (final String k in <String>['A', 'B', 'C', 'D', 'E']) {
        await db.insertEpubBook(bookRow(k));
      }
      for (final String k in <String>['A', 'B', 'C', 'D', 'E']) {
        final DeleteBookResult r = await ReaderFushiSource.instance.deleteBook(
          db: db,
          bookKey: k,
          thumbnailsDirectory: app.thumbnailsDirectory,
          compactDatabase: false,
        );
        expect(r.deleted, isTrue);
      }
      expect(recorder.vacuumCount, 0);

      await ReaderFushiSource.compactAfterBookDeleteBestEffort(db);
      expect(recorder.vacuumCount, 1);
      expect(recorder.customStatements.last, 'PRAGMA wal_checkpoint(TRUNCATE)');
    });
    // 条目附加图文件不在删书路径里回收：`item_images.path` 带受管文件账本声明（第 3 批
    // D3），行随删书事务删掉后由回收器 `ManagedFileKeeper` 删（见
    // `packages/fushi_engine/test/foundation/managed_file_keeper_test.dart`）。
  });

  group('BUG-5011 同步删除墓碑写入失败留痕', () {
    test('墓碑写失败：书照样删掉，ErrorLogService 有一条记录', () async {
      await ErrorLogService.instance.clear();
      await db.insertEpubBook(bookRow('Synced'));
      recorder.failTombstoneInsert = true;

      final DeleteBookResult r = await ReaderFushiSource.instance.deleteBook(
        db: db,
        bookKey: 'Synced',
        thumbnailsDirectory: app.thumbnailsDirectory,
        scope: DeleteScope.syncEverywhere,
      );

      expect(r.deleted, isTrue, reason: '记账失败不翻转删除结果');
      expect(await db.getEpubBook('Synced'), isNull);
      expect(
        ErrorLogService.instance.entries.map((ErrorLogEntry e) => e.source),
        contains('ReaderFushiSource.deleteBook.syncTombstone'),
      );
    });
  });
}
