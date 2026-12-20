// game.scrape.apply 的撤销快照往返：先前无该源 / 先前有该源 / 先前有封面三种形态，
// 撤销后库与封面文件精确回到执行前；执行后又被改过的报 superseded、不动。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/item_scrape/item_scrape_store.dart';
import 'package:fushi_engine/mining/metadata/galgame_scrape_snapshot.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late FushiDatabase db;
  late Directory root;
  late Directory covers;
  late Directory backups;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    root = await Directory.systemTemp.createTemp('galgame_scrape_snapshot');
    covers = Directory(p.join(root.path, 'covers'))..createSync();
    backups = Directory(p.join(root.path, 'backups'));
    await db.upsertGalgame(
      GalgamesCompanion.insert(
        id: 'g1',
        name: 'game',
        exePath: rootRegistry.toStored(r'C:\g\game.exe'),
        workdir: rootRegistry.toStored(r'C:\g'),
        addedAt: 1,
      ),
    );
  });

  tearDown(() async {
    await db.close();
    if (root.existsSync()) await root.delete(recursive: true);
  });

  /// 照 `applyGalgameScrapeCandidate` 的落库形状：写源行 + 两列，封面先删全部旧图再落新图。
  Future<GalgameScrapeAfter> apply({
    required String source,
    required String externalId,
    String? newCoverExt,
  }) async {
    await db.upsertGalgameSource(
      GalgameSourcesCompanion.insert(
        gameId: 'g1',
        source: source,
        externalId: Value<String?>(externalId),
        dataJson: '{"id":"$externalId"}',
        fetchedAt: 99,
      ),
    );
    await db.setGalgameScrapeResult(
      'g1',
      primarySource: source,
      releaseDate: '2020-01-01',
    );
    if (newCoverExt != null) {
      for (final FileSystemEntity f in covers.listSync()) {
        if (p.basenameWithoutExtension(f.path) == 'g1') f.deleteSync();
      }
      final String path = p.join(covers.path, 'g1$newCoverExt');
      File(path).writeAsStringSync('new-cover-$externalId');
      await db.setGalgameCover(
        'g1',
        path: rootRegistry.toStored(path),
        origin: GalgameCoverOrigin.scrapePicked,
      );
    }
    final GalgameRow row = (await db.getGalgame('g1'))!;
    return GalgameScrapeAfter(
      primarySource: row.primarySource,
      releaseDate: row.releaseDate,
      coverPath: rootRegistry.resolveNullable(row.coverPath),
      coverStamp: galgameCoverStamp(
        rootRegistry.resolveNullable(row.coverPath),
      ),
      externalId: externalId,
      sourceRow: GalgameScrapeSourceRow.fromRow(
        (await db.getGalgameSources(
          'g1',
        )).singleWhere((row) => row.source == source),
      ),
      coverOrigin: row.coverOrigin,
    );
  }

  Future<GalgameScrapeSnapshot> roundTrip(GalgameScrapeSnapshot s) async =>
      GalgameScrapeSnapshot.fromJson(s.toJson());

  test('BUG-5812：先前的封面本机解析不了，撤销把原逻辑路径写回，不抹成没有', () async {
    // 来源 999 本机没有登记。
    final StoredPath foreign = StoredPath.inSource(999, 'covers/g1.png');
    await db.setGalgameCover(
      'g1',
      path: foreign,
      origin: GalgameCoverOrigin.userFile,
    );
    final GalgameScrapeSnapshot snap = await roundTrip(
      await captureGalgameScrapeSnapshot(
        db,
        gameId: 'g1',
        source: 'vndb',
        backupDirectory: backups,
      ),
    );
    expect(snap.cover, foreign);
    expect(snap.coverPath, isNull);
    final GalgameScrapeAfter after = await apply(
      source: 'vndb',
      externalId: 'v1',
      newCoverExt: '.jpg',
    );
    final GalgameScrapeRevertResult r = await revertGalgameScrape(
      db,
      snap,
      after: after,
    );
    expect(r.status, GalgameScrapeRevertStatus.restored);
    expect((await db.getGalgame('g1'))!.coverPath, foreign);
    expect(File(after.coverPath!).existsSync(), isFalse, reason: '这次下载的新图删掉');
  });

  test('换成逻辑路径之前写下的载荷（记本机路径）照样读得回', () {
    final String local = p.join(covers.path, 'g1.png');
    final GalgameScrapeSnapshot snap = GalgameScrapeSnapshot.fromJson(
      <String, Object?>{'gameId': 'g1', 'source': 'vndb', 'coverPath': local},
    );
    expect(snap.cover, rootRegistry.toStored(local));
    expect(snap.coverPath, local);
  });

  test('先前没有该源：撤销删掉源行、两列回到原值', () async {
    final GalgameScrapeSnapshot snap = await roundTrip(
      await captureGalgameScrapeSnapshot(
        db,
        gameId: 'g1',
        source: 'vndb',
        backupDirectory: backups,
      ),
    );
    expect(snap.sourceRow, isNull);
    final GalgameScrapeAfter after = await apply(
      source: 'vndb',
      externalId: 'v1',
    );
    final GalgameScrapeRevertResult r = await revertGalgameScrape(
      db,
      snap,
      after: after,
    );
    expect(r.status, GalgameScrapeRevertStatus.restored);
    expect(await db.getGalgameSources('g1'), isEmpty);
    final GalgameRow row = (await db.getGalgame('g1'))!;
    expect(row.primarySource, isNull);
    expect(row.releaseDate, isNull);
    expect(row.coverPath, isNull);
  });

  test('先前有该源：撤销把旧行整行写回', () async {
    await db.upsertGalgameSource(
      GalgameSourcesCompanion.insert(
        gameId: 'g1',
        source: 'bgm',
        externalId: const Value<String?>('b0'),
        dataJson: '{"old":true}',
        score: const Value<double?>(7.5),
        rank: const Value<int?>(12),
        fetchedAt: 5,
      ),
    );
    await db.setGalgameScrapeResult(
      'g1',
      primarySource: 'bgm',
      releaseDate: '2001-02-03',
    );
    final GalgameScrapeSnapshot snap = await roundTrip(
      await captureGalgameScrapeSnapshot(
        db,
        gameId: 'g1',
        source: 'bgm',
        backupDirectory: backups,
      ),
    );
    final GalgameScrapeAfter after = await apply(
      source: 'bgm',
      externalId: 'b1',
    );
    expect(
      (await revertGalgameScrape(db, snap, after: after)).status,
      GalgameScrapeRevertStatus.restored,
    );
    final GalgameSourceRow back = (await db.getGalgameSources('g1')).single;
    expect(back.externalId, 'b0');
    expect(back.dataJson, '{"old":true}');
    expect(back.score, 7.5);
    expect(back.rank, 12);
    expect(back.fetchedAt, 5);
    final GalgameRow row = (await db.getGalgame('g1'))!;
    expect(row.primarySource, 'bgm');
    expect(row.releaseDate, '2001-02-03');
  });

  test('先前有封面：换了扩展名的新图被删、旧图从备份拷回；备份修改时间是建立时刻', () async {
    final String oldCover = p.join(covers.path, 'g1.png');
    File(oldCover).writeAsStringSync('old-cover');
    // 原图很老：备份不能继承这个修改时间（BUG-4844）。
    await File(oldCover).setLastModified(DateTime(2000));
    await db.setGalgameCover(
      'g1',
      path: rootRegistry.toStored(oldCover),
      origin: GalgameCoverOrigin.userFile,
    );
    final DateTime captured = DateTime.now();
    final GalgameScrapeSnapshot snap = await roundTrip(
      await captureGalgameScrapeSnapshot(
        db,
        gameId: 'g1',
        source: 'vndb',
        backupDirectory: backups,
      ),
    );
    expect(snap.coverBackup, isNotNull);
    final DateTime backupTime = File(snap.coverBackup!).lastModifiedSync();
    expect(
      backupTime.isAfter(captured.subtract(const Duration(minutes: 1))),
      isTrue,
    );
    final GalgameScrapeAfter after = await apply(
      source: 'vndb',
      externalId: 'v1',
      newCoverExt: '.jpg',
    );
    expect(File(oldCover).existsSync(), isFalse);
    expect(
      (await revertGalgameScrape(db, snap, after: after)).status,
      GalgameScrapeRevertStatus.restored,
    );
    expect(File(oldCover).readAsStringSync(), 'old-cover');
    expect(File(p.join(covers.path, 'g1.jpg')).existsSync(), isFalse);
    expect(
      rootRegistry.resolveNullable((await db.getGalgame('g1'))!.coverPath),
      oldCover,
    );
    expect(File(snap.coverBackup!).existsSync(), isFalse);
  });

  test('同路径换图：旧图拷回原路径', () async {
    final String oldCover = p.join(covers.path, 'g1.jpg');
    File(oldCover).writeAsStringSync('old');
    await db.setGalgameCover(
      'g1',
      path: rootRegistry.toStored(oldCover),
      origin: GalgameCoverOrigin.userFile,
    );
    final GalgameScrapeSnapshot snap = await captureGalgameScrapeSnapshot(
      db,
      gameId: 'g1',
      source: 'vndb',
      backupDirectory: backups,
    );
    final GalgameScrapeAfter after = await apply(
      source: 'vndb',
      externalId: 'v1',
      newCoverExt: '.jpg',
    );
    expect(
      (await revertGalgameScrape(db, snap, after: after)).status,
      GalgameScrapeRevertStatus.restored,
    );
    expect(File(oldCover).readAsStringSync(), 'old');
    expect(covers.listSync(), hasLength(1));
    // 来源与指针成对回退：写回的是用户挑的图，不能挂着这次刮削的来源。
    expect(
      (await db.getGalgame('g1'))!.coverOrigin,
      GalgameCoverOrigin.userFile,
    );
  });

  test('先前没有封面、这次下了新图：撤销删掉新图、封面列回到 null', () async {
    final GalgameScrapeSnapshot snap = await captureGalgameScrapeSnapshot(
      db,
      gameId: 'g1',
      source: 'vndb',
      backupDirectory: backups,
    );
    final GalgameScrapeAfter after = await apply(
      source: 'vndb',
      externalId: 'v1',
      newCoverExt: '.jpg',
    );
    await revertGalgameScrape(db, snap, after: after);
    expect(covers.listSync(), isEmpty);
    expect((await db.getGalgame('g1'))!.coverPath, isNull);
  });

  test('同一源同一外部 id 的二次刮削也必须判为 superseded', () async {
    final snap = await captureGalgameScrapeSnapshot(
      db,
      gameId: 'g1',
      source: 'vndb',
      backupDirectory: backups,
    );
    final after = await apply(source: 'vndb', externalId: 'v1');
    await db.upsertGalgameSource(
      GalgameSourcesCompanion.insert(
        gameId: 'g1',
        source: 'vndb',
        externalId: const Value<String?>('v1'),
        dataJson: '{"changed":true}',
        fetchedAt: 100,
      ),
    );
    expect(
      (await revertGalgameScrape(
        db,
        snap,
        after: GalgameScrapeAfter.fromJson(after.toJson()),
      )).status,
      GalgameScrapeRevertStatus.superseded,
    );
    expect(
      (await db.getGalgameSources('g1')).single.dataJson,
      '{"changed":true}',
    );
  });

  test('只有外部 id 的历史记录不能确认当前来源版本，安全跳过', () async {
    final snap = await captureGalgameScrapeSnapshot(
      db,
      gameId: 'g1',
      source: 'vndb',
      backupDirectory: backups,
    );
    final after = await apply(source: 'vndb', externalId: 'v1');
    final old = GalgameScrapeAfter.fromJson(
      after.toJson()..remove('sourceRow'),
    );
    expect(
      (await revertGalgameScrape(db, snap, after: old)).status,
      GalgameScrapeRevertStatus.superseded,
    );
    expect((await db.getGalgameSources('g1')).single.externalId, 'v1');
  });

  test('两份相同撤销并发提交，只有一个可以还原', () async {
    final snap = await captureGalgameScrapeSnapshot(
      db,
      gameId: 'g1',
      source: 'vndb',
      backupDirectory: backups,
    );
    final after = await apply(source: 'vndb', externalId: 'v1');
    final results = await Future.wait([
      revertGalgameScrape(db, snap, after: after),
      revertGalgameScrape(db, snap, after: after),
    ]);
    expect(
      results.map((r) => r.status),
      unorderedEquals([
        GalgameScrapeRevertStatus.restored,
        GalgameScrapeRevertStatus.superseded,
      ]),
    );
  });

  test('执行后又被改过（再刮一次 / 换封面）：superseded，什么都不动', () async {
    final GalgameScrapeSnapshot snap = await captureGalgameScrapeSnapshot(
      db,
      gameId: 'g1',
      source: 'vndb',
      backupDirectory: backups,
    );
    final GalgameScrapeAfter after = await apply(
      source: 'vndb',
      externalId: 'v1',
    );
    await apply(source: 'vndb', externalId: 'v2');
    expect(
      (await revertGalgameScrape(db, snap, after: after)).status,
      GalgameScrapeRevertStatus.superseded,
    );
    expect((await db.getGalgameSources('g1')).single.externalId, 'v2');

    final GalgameScrapeSnapshot snap2 = await captureGalgameScrapeSnapshot(
      db,
      gameId: 'g1',
      source: 'bgm',
      backupDirectory: backups,
    );
    final GalgameScrapeAfter after2 = await apply(
      source: 'bgm',
      externalId: 'b1',
      newCoverExt: '.png',
    );
    // 用户手动换了封面（同路径不同内容）。
    File(after2.coverPath!).writeAsStringSync('user picked a different one');
    await File(
      after2.coverPath!,
    ).setLastModified(DateTime.now().add(const Duration(seconds: 5)));
    expect(
      (await revertGalgameScrape(db, snap2, after: after2)).status,
      GalgameScrapeRevertStatus.superseded,
    );
    expect(
      File(after2.coverPath!).readAsStringSync(),
      'user picked a different one',
    );
  });

  test('BUG-6266：游戏横版背景随刮削快照备份与撤销（已有恢复、新增清除、后改判 superseded）', () async {
    final Directory itemImages = Directory(p.join(root.path, 'item_images'))
      ..createSync(recursive: true);
    List<int> jpeg(int seed) => <int>[
      0xFF,
      0xD8,
      0xFF,
      0xE0,
      ...List<int>.filled(16, seed & 0xFF),
      0xFF,
      0xD9,
    ];
    final ItemScrapeStore itemStore = ItemScrapeStore(
      db,
      imagesDirectory: itemImages,
      downloadImage: (String url) async {
        final int seed = url.hashCode & 0xFF;
        final File f = File(
          p.join(root.path, 'dl_${DateTime.now().microsecondsSinceEpoch}.jpg'),
        )..writeAsBytesSync(jpeg(seed));
        return f;
      },
    );
    final ItemScrapeKey gameKey = ItemScrapeKey(MediaKind.game, 'g1');

    // (1) 先前已有横幅 → 覆盖写新横幅 → 撤销精确恢复原横幅内容与 sourceUrl。
    final File oldBanner = File(p.join(root.path, 'old_banner.jpg'))
      ..writeAsBytesSync(jpeg(11));
    await itemStore.writeScrapedImageFromFile(
      gameKey,
      MediaImageKind.backdrop,
      oldBanner,
      sourceUrl: 'https://img/old_11.jpg',
    );

    final GalgameScrapeJournal journal1 = GalgameScrapeJournal(backups);
    await journal1.beforeMetadata(db, 'g1', 'vndb');
    await apply(source: 'vndb', externalId: 'v10');
    journal1.metadataWritten(
      GalgameScrapeSourceRow.fromRow((await db.getGalgameSources('g1')).single),
      'vndb',
      '2020-01-01',
    );
    final ({bool hadBackdrop, ItemImageBackup? backup}) prev1 = await journal1
        .beforeBackdrop(itemStore, 'g1');
    final String? written1 = await itemStore.writeScrapedImageFromUrl(
      gameKey,
      MediaImageKind.backdrop,
      'https://img/new_22.jpg',
    );
    expect(written1, isNotNull);
    journal1.backdropWritten(
      hadBackdrop: prev1.hadBackdrop,
      backup: prev1.backup,
      writtenPath: written1!,
      sourceUrl: 'https://img/new_22.jpg',
    );

    final Map<String, Object?> raw1 = journal1.toJson();
    final GalgameScrapeRevertResult r1 = await revertGalgameScrape(
      db,
      GalgameScrapeSnapshot.fromJson(raw1['snapshot']),
      after: GalgameScrapeAfter.fromJson(raw1['after']),
      itemScrapeStore: itemStore,
    );
    expect(r1.status, GalgameScrapeRevertStatus.restored);
    final ItemImageRow? restored1 = await itemStore.firstImage(
      gameKey,
      MediaImageKind.backdrop,
    );
    expect(restored1, isNotNull);
    expect(restored1!.sourceUrl, 'https://img/old_11.jpg');
    expect(
      File(rootRegistry.resolve(restored1.path)).readAsBytesSync(),
      jpeg(11),
    );

    // (2) 先前没有横幅 → 新增横幅 → 撤销清除横幅。
    await itemStore.clearUserImage(gameKey, MediaImageKind.backdrop);
    final GalgameScrapeJournal journal2 = GalgameScrapeJournal(backups);
    await journal2.beforeMetadata(db, 'g1', 'vndb');
    await apply(source: 'vndb', externalId: 'v11');
    journal2.metadataWritten(
      GalgameScrapeSourceRow.fromRow((await db.getGalgameSources('g1')).single),
      'vndb',
      '2020-01-01',
    );
    final ({bool hadBackdrop, ItemImageBackup? backup}) prev2 = await journal2
        .beforeBackdrop(itemStore, 'g1');
    final String? written2 = await itemStore.writeScrapedImageFromUrl(
      gameKey,
      MediaImageKind.backdrop,
      'https://img/new_33.jpg',
    );
    journal2.backdropWritten(
      hadBackdrop: prev2.hadBackdrop,
      backup: prev2.backup,
      writtenPath: written2!,
      sourceUrl: 'https://img/new_33.jpg',
    );
    final Map<String, Object?> raw2 = journal2.toJson();
    final GalgameScrapeRevertResult r2 = await revertGalgameScrape(
      db,
      GalgameScrapeSnapshot.fromJson(raw2['snapshot']),
      after: GalgameScrapeAfter.fromJson(raw2['after']),
      itemScrapeStore: itemStore,
    );
    expect(r2.status, GalgameScrapeRevertStatus.restored);
    expect(
      await itemStore.firstImage(gameKey, MediaImageKind.backdrop),
      isNull,
    );

    // (3) 写完横幅后用户手动换了横幅 → 撤销判 superseded、不覆盖用户横幅。
    final GalgameScrapeJournal journal3 = GalgameScrapeJournal(backups);
    await journal3.beforeMetadata(db, 'g1', 'vndb');
    await apply(source: 'vndb', externalId: 'v12');
    journal3.metadataWritten(
      GalgameScrapeSourceRow.fromRow((await db.getGalgameSources('g1')).single),
      'vndb',
      '2020-01-01',
    );
    final ({bool hadBackdrop, ItemImageBackup? backup}) prev3 = await journal3
        .beforeBackdrop(itemStore, 'g1');
    final String? written3 = await itemStore.writeScrapedImageFromUrl(
      gameKey,
      MediaImageKind.backdrop,
      'https://img/new_44.jpg',
    );
    journal3.backdropWritten(
      hadBackdrop: prev3.hadBackdrop,
      backup: prev3.backup,
      writtenPath: written3!,
      sourceUrl: 'https://img/new_44.jpg',
    );
    final File userBanner = File(p.join(root.path, 'user_banner.jpg'))
      ..writeAsBytesSync(jpeg(99));
    await itemStore.setUserImageFromFile(
      gameKey,
      MediaImageKind.backdrop,
      userBanner,
      sourceUrl: 'https://img/user_99.jpg',
    );
    final Map<String, Object?> raw3 = journal3.toJson();
    final GalgameScrapeRevertResult r3 = await revertGalgameScrape(
      db,
      GalgameScrapeSnapshot.fromJson(raw3['snapshot']),
      after: GalgameScrapeAfter.fromJson(raw3['after']),
      itemScrapeStore: itemStore,
    );
    expect(r3.status, GalgameScrapeRevertStatus.superseded);
    final ItemImageRow? kept = await itemStore.firstImage(
      gameKey,
      MediaImageKind.backdrop,
    );
    expect(kept?.userChosen, isTrue);
    expect(kept?.sourceUrl, 'https://img/user_99.jpg');
  });
}
