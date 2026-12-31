import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:path/path.dart' as p;

import 'fake_asset_store.dart';
import 'sync_orchestrator_test.dart' show FakeSyncBackend;
import 'temp_dir_cleanup.dart';

/// BUG-2421 回归测试：收藏单词跨端同步与备份的四个缺口。
///
/// 1. 缺口 A + createdAt：wire（[FavoriteWordRecord]）保留 `bookKey` / `title` 与
///    peer `createdAt`，同时向后兼容缺少这些字段的老快照 JSON；
/// 2. 缺口 B：云通道收藏同步（`sync_favorites_enabled` / [SyncToggle.favorites]）
///    与统计开关（`sync_stats_enabled` / [SyncToggle.statistics]）解绑，且缺行时
///    继承旧 `sync_stats_enabled`（不复位存量用户）；
/// 3. 缺口 C：`favorite_words` 归 [BackupCategory.books]（与 `favorite_sentences`
///    同档），不勾统计导出/合并导入不删不漏，不勾书覆盖导入保留本机收藏词。
void main() {
  group('缺口 A + createdAt：FavoriteWordRecord 跨端保留归属与时间戳', () {
    test('JSON round-trip 保留 bookKey / title / sentence，且向后兼容老快照', () {
      const FavoriteWordRecord full = FavoriteWordRecord(
        expression: '吾輩',
        reading: 'わがはい',
        glossary: 'I; myself',
        sourceType: 'book',
        dateKey: '2026-09-10',
        createdAt: 1700000123456,
        bookKey: 'epub::wagahai',
        title: '吾輩は猫である',
        sentence: '吾輩は猫である。名前はまだ無い。',
      );
      final Map<String, Object?> wire = full.toJson();
      expect(wire['bookKey'], 'epub::wagahai');
      expect(wire['title'], '吾輩は猫である');
      expect(wire['createdAt'], 1700000123456);

      final FavoriteWordRecord? parsed = FavoriteWordRecord.fromJson(wire);
      expect(parsed, isNotNull);
      expect(parsed!.bookKey, 'epub::wagahai');
      expect(parsed.title, '吾輩は猫である');
      expect(parsed.sentence, '吾輩は猫である。名前はまだ無い。');
      expect(parsed.createdAt, 1700000123456);

      // 老端发来的 6 字段 JSON（无 bookKey / title / sentence）照常解析不报错。
      final FavoriteWordRecord? legacy =
          FavoriteWordRecord.fromJson(const <String, Object?>{
            'expression': '猫',
            'reading': 'ねこ',
            'glossary': 'cat',
            'sourceType': 'book',
            'dateKey': '2026-09-10',
            'createdAt': 1700000000000,
          });
      expect(legacy, isNotNull);
      expect(legacy!.bookKey, isNull);
      expect(legacy.title, '');
      expect(legacy.sentence, '');
      expect(legacy.createdAt, 1700000000000);
      expect(legacy.toJson().containsKey('bookKey'), isFalse);
      expect(legacy.toJson().containsKey('title'), isFalse);
    });

    test(
      '云同步跨端 round-trip 保留 bookKey / title / peer createdAt，且二次同步收敛',
      () async {
        final FushiDatabase dbA = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        final FushiDatabase dbB = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(dbA.close);
        addTearDown(dbB.close);

        const int peerCreatedAt = 1725926400123;
        await dbA.addFavoriteWord(
          expression: '夏目',
          reading: 'なつめ',
          glossary: 'Natsume',
          sourceType: 'book',
          dateKey: '2026-09-10',
          bookKey: 'book-uid-42',
          title: 'こころ',
          sentence: '私はその人を常に先生と呼んでいた。',
          createdAt: peerCreatedAt,
        );

        final FakeAssetStore store = FakeAssetStore();
        final AggregateSyncService syncA = AggregateSyncService(dbA);
        final AggregateSyncService syncB = AggregateSyncService(dbB);

        expect(await syncA.sync(store: store, deviceId: 'dev-a'), isTrue);
        expect(await syncB.sync(store: store, deviceId: 'dev-b'), isTrue);

        final FavoriteWordRow landed = (await dbB.getAllFavoriteWords()).single;
        expect(landed.expression, '夏目');
        expect(landed.bookKey, 'book-uid-42');
        expect(landed.title, 'こころ');
        expect(landed.sentence, '私はその人を常に先生と呼んでいた。');
        expect(
          landed.createdAt,
          peerCreatedAt,
          reason: '回灌不得用本机 now 覆写 peer 的 createdAt',
        );

        // 第二轮两端都已收敛：不重传、不改时间戳。
        expect(await syncB.sync(store: store, deviceId: 'dev-b'), isFalse);
        expect(
          (await dbB.getAllFavoriteWords()).single.createdAt,
          peerCreatedAt,
        );
      },
    );

    test('本地 addFavoriteWord 不传 createdAt 仍默认写入当前时间戳', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final int before = DateTime.now().millisecondsSinceEpoch;
      await db.addFavoriteWord(
        expression: '風',
        reading: 'かぜ',
        glossary: 'wind',
        sourceType: 'book',
        dateKey: '2026-09-10',
      );
      final int after = DateTime.now().millisecondsSinceEpoch;
      final FavoriteWordRow row = (await db.getAllFavoriteWords()).single;
      expect(row.createdAt, inInclusiveRange(before, after));
    });
  });

  group('缺口 B：云通道收藏同步与统计开关解绑', () {
    late Directory tmp;
    late FushiDatabase db;
    late SyncRepository repo;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('bug2421_flags_');
      final String dbDir = p.join(tmp.path, 'db');
      Directory(dbDir).createSync(recursive: true);
      db = FushiDatabase(dbDir);
      repo = SyncRepository(db);
    });

    tearDown(() async {
      await db.close();
      await cleanupTempDir(tmp);
    });

    test('存量兼容：新键缺失时继承 sync_stats_enabled，不复位关过统计的用户', () async {
      // 全新用户：默认双开。
      expect(await db.getPref('sync_favorites_enabled'), isNull);
      final ChannelSyncFlags fresh = await resolveChannelSyncFlags(
        repo,
        isInterconnect: false,
      );
      expect(fresh.syncStats, isTrue);
      expect(fresh.syncFavorites, isTrue);

      // 存量用户：只关过 sync_stats_enabled，新键从未写过 → 仍继承 false。
      await repo.setSyncStatsEnabled(false);
      expect(await db.getPref('sync_favorites_enabled'), isNull);
      final ChannelSyncFlags legacyOff = await resolveChannelSyncFlags(
        repo,
        isInterconnect: false,
      );
      expect(legacyOff.syncStats, isFalse);
      expect(legacyOff.syncFavorites, isFalse);
    });

    test('显式打开云收藏、关掉云统计：只同步收藏，不同步统计（上下行双向隔离）', () async {
      await repo.setSyncStatsEnabled(false);
      await repo.setSyncFavoritesEnabled(true);
      final ChannelSyncFlags flags = await resolveChannelSyncFlags(
        repo,
        isInterconnect: false,
      );
      expect(flags.syncStats, isFalse);
      expect(flags.syncFavorites, isTrue);
      expect(flags.toggles, contains(SyncToggle.favorites));
      expect(flags.toggles, isNot(contains(SyncToggle.statistics)));

      // 准备本机与云端对端：两边各有统计 + 收藏词。
      await db.addFavoriteWord(
        expression: '本机词',
        reading: 'ほんき',
        glossary: 'local',
        sourceType: 'book',
        dateKey: '2026-09-10',
        bookKey: 'bk-local',
        title: '本机书',
        createdAt: 1000,
      );
      await db.setReadingStatistic(
        ReadingStatisticsCompanion.insert(
          dateKey: '2026-09-10',
          title: '本机统计书',
          readingTimeMs: 60000,
          charactersRead: 500,
          lastStatisticModified: 100,
        ),
      );

      final FakeAssetStore store = FakeAssetStore();
      final String ns = await store.ensureNamespace(kSyncAggregateNamespace);
      await store.putJsonAsset(
        ns,
        'peer.fushiaggregate',
        const AggregateSnapshot(
          readingStats: <ReadingStatRecord>[
            ReadingStatRecord(
              title: '对端统计书',
              dateKey: '2026-09-10',
              readingTimeMs: 90000,
              charactersRead: 999,
              lastStatisticModified: 200,
            ),
          ],
          favoriteWords: <FavoriteWordRecord>[
            FavoriteWordRecord(
              expression: '对端词',
              reading: 'たいがん',
              glossary: 'remote',
              sourceType: 'book',
              dateKey: '2026-09-10',
              createdAt: 2000,
              bookKey: 'bk-remote',
              title: '对端书',
            ),
          ],
        ).toJson(),
      );

      final SyncOrchestrator orchestrator = SyncOrchestrator(
        db: db,
        backend: FakeSyncBackend(store),
        dictionaryResourceRoot: tmp,
        audioDatabaseRoot: tmp,
        tempDir: tmp,
        deviceId: 'dev-local',
        enabled: flags.toggles,
      );
      final SyncRunReport report = await orchestrator.run();
      expect(report.errors, isEmpty);

      // 对端收藏词带着归属与时间戳落地本机，本机统计未吸收对端统计。
      final List<FavoriteWordRow> words = await db.getAllFavoriteWords();
      expect(
        words.map((FavoriteWordRow w) => (w.expression, w.bookKey, w.title)),
        unorderedEquals(<(String, String?, String)>[
          ('本机词', 'bk-local', '本机书'),
          ('对端词', 'bk-remote', '对端书'),
        ]),
      );
      final List<ReadingStatisticRow> stats = await db
          .getAllReadingStatistics();
      expect(stats.map((ReadingStatisticRow s) => s.title), <String>[
        '本机统计书',
      ], reason: '关统计时不得吸收对端统计');

      // 上传到云端的本机快照：带收藏词、不带本机统计。
      final List<AssetEntry> files = await store.listChildren(ns);
      final AssetEntry own = files.singleWhere(
        (AssetEntry e) => e.name == 'dev-local.fushiaggregate',
      );
      final AggregateSnapshot pushed = AggregateSnapshot.fromJson(
        await store.getJsonAsset(own.id),
      );
      expect(
        pushed.favoriteWords.map((FavoriteWordRecord w) => w.expression),
        containsAll(<String>['本机词', '对端词']),
      );
      expect(pushed.readingStats, isEmpty, reason: '关统计时不得上传本机统计');
    });

    test('显式关掉云收藏、打开云统计：只同步统计，不同步收藏', () async {
      await repo.setSyncStatsEnabled(true);
      await repo.setSyncFavoritesEnabled(false);
      final ChannelSyncFlags flags = await resolveChannelSyncFlags(
        repo,
        isInterconnect: false,
      );
      expect(flags.syncStats, isTrue);
      expect(flags.syncFavorites, isFalse);

      await db.addFavoriteWord(
        expression: '私密词',
        reading: '',
        glossary: 'private',
        sourceType: 'book',
        dateKey: '2026-09-10',
        createdAt: 1000,
      );
      await db.setReadingStatistic(
        ReadingStatisticsCompanion.insert(
          dateKey: '2026-09-10',
          title: '统计书',
          readingTimeMs: 30000,
          charactersRead: 300,
          lastStatisticModified: 100,
        ),
      );

      final FakeAssetStore store = FakeAssetStore();
      await AggregateSyncService(db).sync(
        store: store,
        deviceId: 'dev-a',
        shareStats: flags.syncStats,
        shareFavorites: flags.syncFavorites,
      );
      final String ns = await store.ensureNamespace(kSyncAggregateNamespace);
      final AssetEntry own = (await store.listChildren(
        ns,
      )).singleWhere((AssetEntry e) => e.name == 'dev-a.fushiaggregate');
      final AggregateSnapshot pushed = AggregateSnapshot.fromJson(
        await store.getJsonAsset(own.id),
      );
      expect(pushed.readingStats, hasLength(1));
      expect(pushed.favoriteWords, isEmpty);
    });
  });

  group('缺口 C：备份中 favorite_words 归 books 而非 statistics', () {
    late Directory work;
    int seq = 0;

    setUp(() async {
      work = await Directory.systemTemp.createTemp('bug2421_backup_');
    });

    tearDown(() async {
      if (work.existsSync()) await cleanupTempDir(work);
    });

    Future<FushiDatabase> openExportedDb(String zipPath) async {
      final Archive archive = ZipDecoder().decodeBytes(
        await File(zipPath).readAsBytes(),
      );
      final Directory out = Directory(p.join(work.path, 'ex_${seq++}'))
        ..createSync(recursive: true);
      File(
        p.join(out.path, 'fushi.db'),
      ).writeAsBytesSync(archive.findFile('fushi.db')!.content as List<int>);
      return FushiDatabase(out.path);
    }

    test('导出时取消勾选 statistics（勾选 books）：统计表被剥离，favorite_words 完整保留', () async {
      final String dbDir = p.join(work.path, 'src_${seq++}');
      Directory(dbDir).createSync(recursive: true);
      final FushiDatabase db = FushiDatabase(dbDir);
      await db.addFavoriteWord(
        expression: '桜',
        reading: 'さくら',
        glossary: 'cherry blossom',
        sourceType: 'book',
        dateKey: '2026-09-10',
        bookKey: 'bk-sakura',
        title: '桜の森の満開の下',
        createdAt: 1700000001234,
      );
      await db.setReadingStatistic(
        ReadingStatisticsCompanion.insert(
          dateKey: '2026-09-10',
          title: '桜の森の満開の下',
          readingTimeMs: 120000,
          charactersRead: 1000,
          lastStatisticModified: 100,
        ),
      );
      final String zip = p.join(work.path, 'no_stats.zip');
      await BackupService(
        db: db,
        dbDirectory: dbDir,
        appVersion: '1.0.0',
      ).createBackup(
        zip,
        categories: BackupCategory.values
            .where((BackupCategory c) => c != BackupCategory.statistics)
            .toSet(),
      );
      await db.close();

      final FushiDatabase exported = await openExportedDb(zip);
      addTearDown(exported.close);
      expect(await exported.getAllReadingStatistics(), isEmpty);
      final FavoriteWordRow kept =
          (await exported.getAllFavoriteWords()).single;
      expect(kept.expression, '桜');
      expect(kept.bookKey, 'bk-sakura');
      expect(kept.title, '桜の森の満開の下');
      expect(kept.createdAt, 1700000001234);
    });

    test('不勾 books 导出的备份在覆盖导入时保留本机 favorite_words，不清空', () async {
      final String srcDir = p.join(work.path, 'src_${seq++}');
      Directory(srcDir).createSync(recursive: true);
      final FushiDatabase srcDb = FushiDatabase(srcDir);
      await srcDb.addFavoriteWord(
        expression: '远端词',
        reading: '',
        glossary: 'src',
        sourceType: 'book',
        dateKey: '2026-09-10',
        createdAt: 100,
      );
      final String zip = p.join(work.path, 'no_books.zip');
      await BackupService(
        db: srcDb,
        dbDirectory: srcDir,
        appVersion: '1.0.0',
      ).createBackup(
        zip,
        categories: BackupCategory.values
            .where((BackupCategory c) => c != BackupCategory.books)
            .toSet(),
      );
      await srcDb.close();

      // 验证包里确实已随 books 剥离 favorite_words。
      final FushiDatabase exported = await openExportedDb(zip);
      expect(await exported.getAllFavoriteWords(), isEmpty);
      await exported.close();

      // 目标设备已有本地收藏词，覆盖导入这个不含 books 的备份后本机收藏词应被回灌保留。
      final String dstDir = p.join(work.path, 'dst_${seq++}');
      Directory(dstDir).createSync(recursive: true);
      final FushiDatabase dstDb = FushiDatabase(dstDir);
      await dstDb.addFavoriteWord(
        expression: '本机收藏词',
        reading: 'ほんき',
        glossary: 'keep me',
        sourceType: 'book',
        dateKey: '2026-09-10',
        bookKey: 'bk-local',
        title: '本机书',
        createdAt: 999,
      );
      await dstDb.close();

      await BackupRestoreService.restoreBackup(
        zipPath: zip,
        dbDirectory: dstDir,
      );

      final FushiDatabase after = FushiDatabase(dstDir);
      addTearDown(after.close);
      final FavoriteWordRow preserved =
          (await after.getAllFavoriteWords()).single;
      expect(preserved.expression, '本机收藏词');
      expect(preserved.bookKey, 'bk-local');
      expect(preserved.title, '本机书');
    });

    test('旧口径的包（没勾书籍、勾着统计，带着收藏词）覆盖导入：恢复包里的收藏词', () async {
      final String srcDir = p.join(work.path, 'legacy_src_${seq++}');
      Directory(srcDir).createSync(recursive: true);
      final FushiDatabase srcDb = FushiDatabase(srcDir);
      final String zip = p.join(work.path, 'legacy_no_books.zip');
      await BackupService(
        db: srcDb,
        dbDirectory: srcDir,
        appVersion: '1.0.0',
      ).createBackup(
        zip,
        categories: BackupCategory.values
            .where((BackupCategory c) => c != BackupCategory.books)
            .toSet(),
      );
      await srcDb.close();

      // 当时收藏词归「统计」，这样导出的包里仍有它：把一行写回包内的库。
      final Archive archive = ZipDecoder().decodeBytes(
        File(zip).readAsBytesSync(),
      );
      final ArchiveFile dbEntry = archive.files.singleWhere(
        (ArchiveFile f) => p.extension(f.name) == '.db',
      );
      final Directory packed = Directory(p.join(work.path, 'packed_${seq++}'))
        ..createSync();
      final File packedDb = File(p.join(packed.path, p.basename(dbEntry.name)))
        ..writeAsBytesSync(dbEntry.content);
      final FushiDatabase legacy = FushiDatabase.forTesting(
        NativeDatabase(packedDb),
      );
      await legacy.addFavoriteWord(
        expression: '包里的词',
        reading: '',
        glossary: 'src',
        sourceType: 'book',
        dateKey: '2026-09-10',
        createdAt: 100,
      );
      await legacy.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
      await legacy.close();
      final Archive repacked = Archive();
      for (final ArchiveFile f in archive.files) {
        final List<int> bytes = f.name == dbEntry.name
            ? packedDb.readAsBytesSync()
            : f.content as List<int>;
        repacked.addFile(ArchiveFile(f.name, bytes.length, bytes));
      }
      File(zip).writeAsBytesSync(ZipEncoder().encode(repacked)!);

      final String dstDir = p.join(work.path, 'legacy_dst_${seq++}');
      Directory(dstDir).createSync(recursive: true);
      final FushiDatabase dstDb = FushiDatabase(dstDir);
      await dstDb.addFavoriteWord(
        expression: '本机收藏词',
        reading: '',
        glossary: 'local',
        sourceType: 'book',
        dateKey: '2026-09-10',
        createdAt: 999,
      );
      await dstDb.close();

      await BackupRestoreService.restoreBackup(
        zipPath: zip,
        dbDirectory: dstDir,
      );

      final FushiDatabase after = FushiDatabase(dstDir);
      addTearDown(after.close);
      expect((await after.getAllFavoriteWords()).single.expression, '包里的词');
    });

    test('合并导入取消勾选 statistics 时仍并入备份里的 favorite_words', () async {
      final String srcDir = p.join(work.path, 'msrc_${seq++}');
      Directory(srcDir).createSync(recursive: true);
      final FushiDatabase srcDb = FushiDatabase(srcDir);
      await srcDb.addFavoriteWord(
        expression: '合并词',
        reading: 'ごうへい',
        glossary: 'merged',
        sourceType: 'book',
        dateKey: '2026-09-10',
        bookKey: 'bk-merge',
        title: '合并书',
        createdAt: 5000,
      );
      await srcDb.setReadingStatistic(
        ReadingStatisticsCompanion.insert(
          dateKey: '2026-09-10',
          title: '不该并入的统计书',
          readingTimeMs: 50000,
          charactersRead: 200,
          lastStatisticModified: 100,
        ),
      );
      final String zip = p.join(work.path, 'merge.zip');
      await BackupService(
        db: srcDb,
        dbDirectory: srcDir,
        appVersion: '1.0.0',
      ).createBackup(zip);
      await srcDb.close();

      final String curDir = p.join(work.path, 'mcur_${seq++}');
      Directory(curDir).createSync(recursive: true);
      final FushiDatabase curDb = FushiDatabase(curDir);
      await curDb.close();

      await BackupRestoreService.mergeRestoreBackup(
        dbDirectory: curDir,
        zipPath: zip,
        categories: BackupCategory.values
            .where((BackupCategory c) => c != BackupCategory.statistics)
            .toSet(),
      );

      final FushiDatabase after = FushiDatabase(curDir);
      addTearDown(after.close);
      expect(await after.getAllReadingStatistics(), isEmpty);
      final FavoriteWordRow merged = (await after.getAllFavoriteWords()).single;
      expect(merged.expression, '合并词');
      expect(merged.bookKey, 'bk-merge');
      expect(merged.title, '合并书');
      expect(merged.createdAt, 5000);
    });
  });
}
