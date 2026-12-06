import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_merge/backup_merge_engine.dart';
import 'package:fushi/src/sync/backup_merge_target.dart';
import 'package:fushi_audio/fushi_audio_core.dart'
    show ReaderProgressLanding, ReaderProgressStore;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';
import 'package:path/path.dart' as p;

import 'helpers/backup_merge_source.dart';
import 'temp_dir_cleanup.dart';

/// BUG-5841：备份合并的漫画章状态只经章状态的所有者落地（章节式作品经
/// `MangaProgressStore` 的按章落地，单章作品那一章经书级进度仓），不再用 SQL 直写
/// `manga_chapter_states`：开着的阅读器会话收到落地广播，关书 flush 不把并进来的更新
/// 章状态盖回去；裁决（较新才落 / 只补缺）、截戳、阅读时刻取大与预览计数同一口径。
void main() {
  String descriptor(String key) => jsonEncode(<String, Object?>{
    'type': 'hibiki-online-manga',
    'version': 3,
    'runtime': 'interconnect',
    'extensionPackage': 'pkg',
    'sourceId': 'src',
    'series': <String, Object?>{
      'key': 'peer-$key',
      'title': key,
      'raw': <String, Object?>{'chaptered': true},
    },
    'chapters': <Object?>[
      <String, Object?>{'key': 'peer-$key', 'name': ''},
    ],
  });

  /// [chaptered] 为 false 时是本地卷（单章作品，那一章的 key 是 [kLocalVolumeChapterKey]）。
  Future<String> addManga(
    FushiDatabase db,
    String key, {
    required bool chaptered,
  }) async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: key,
        epubPath: 'manga.json',
        extractDir: StoredPath.external('/fake/$key'),
        chapterCount: 10,
        chaptersJson: '[]',
        importedAt: 1,
        format: const Value<String>('manga'),
        sourceMetadata: Value<String?>(chaptered ? descriptor(key) : null),
      ),
    );
    return (await db.resolveEpubBookUid(key))!;
  }

  Future<void> put(
    FushiDatabase db,
    String bookKey,
    String chapterKey, {
    required int page,
    required int at,
    int? viewedAt,
    int? pageCount,
    int? readAt,
  }) async => db
      .into(db.mangaChapterStates)
      .insertOnConflictUpdate(
        MangaChapterStatesCompanion.insert(
          bookUid: (await db.resolveEpubBookUid(bookKey))!,
          chapterKey: chapterKey,
          lastPage: Value<int>(page),
          lastFraction: const Value<int>(0),
          pageCount: Value<int?>(pageCount),
          readAt: Value<int?>(readAt),
          updatedAt: at,
          viewedAt: Value<int?>(viewedAt),
        ),
      );

  Future<String> buildSrcDb(
    Future<void> Function(FushiDatabase src) seed,
  ) async {
    final Directory dir = await Directory.systemTemp.createTemp('mcs_src_');
    addTearDown(() => cleanupTempDir(dir));
    final FushiDatabase src = FushiDatabase(dir.path);
    await seed(src);
    await src.close();
    return p.join(dir.path, 'fushi.db');
  }

  Future<FushiDatabase> buildTarget(
    Future<void> Function(FushiDatabase target) seed,
  ) async {
    final Directory dir = await Directory.systemTemp.createTemp('mcs_tgt_');
    final FushiDatabase target = FushiDatabase(dir.path);
    addTearDown(() async {
      await target.close();
      await cleanupTempDir(dir);
    });
    await seed(target);
    return target;
  }

  /// ATTACH 备份库；用例结束时先 DETACH（在删备份库目录之前，Windows 上占着的文件删不掉）。
  Future<void> attach(FushiDatabase target, String srcDbPath) async {
    final String safe = srcDbPath.replaceAll(r'\', '/').replaceAll("'", "''");
    await target.customStatement("ATTACH DATABASE '$safe' AS mergesrc");
    addTearDown(() => target.customStatement('DETACH DATABASE mergesrc'));
  }

  Future<int> preview(
    FushiDatabase target, {
    bool fillMissingOnly = false,
  }) async => (await BackupMergePreviewer(
    BackupMergeReader(target),
    fillMissingOnly: fillMissingOnly,
  ).preview()).updatedReaderPositions;

  Future<void> merge(
    FushiDatabase target, {
    bool fillMissingOnly = false,
  }) async => BackupMergeEngine(
    BackupMergeTarget(target),
    source: await mergeSourceOf(target),
    fillMissingOnly: fillMissingOnly,
  ).merge();

  Future<MangaChapterStateRow?> chapter(
    FushiDatabase db,
    String uid,
    String key,
  ) => db.getMangaChapterState(bookUid: uid, chapterKey: key);

  test('章会话开着时合并导入一条更新的章状态：会话收到落地，关书 flush 不盖回', () async {
    late String uid;
    final FushiDatabase target = await buildTarget((FushiDatabase db) async {
      uid = await addManga(db, 'series', chaptered: true);
      await put(db, 'series', '/c/1', page: 3, at: 1000);
    });
    final String src = await buildSrcDb((FushiDatabase db) async {
      await addManga(db, 'series', chaptered: true);
      await put(db, 'series', '/c/1', page: 7, at: 2000);
    });

    final MangaProgressStore store = MangaProgressStore(target);
    final List<MangaChapterProgress> seen = <MangaChapterProgress>[];
    final MangaChapterSession session = store.openChapterSession(
      bookUid: uid,
      chapterKey: '/c/1',
      opened: await store.chapter(bookUid: uid, chapterKey: '/c/1'),
      fractionOf: (int _) => 0,
      onExternalLanding: seen.add,
    );
    addTearDown(session.close);

    await attach(target, src);
    expect(await preview(target), 1);
    await merge(target);
    await Future<void>.delayed(Duration.zero);
    expect(seen.map((MangaChapterProgress c) => c.page), <int>[7]);

    // 阅读器还停在开章那页、没翻过：关书 flush 被挡下，并进来的第 7 页留在库里。
    final MangaChapterCommitOutcome outcome = await session.commit(
      page: 3,
      fraction: 0,
    );
    expect(outcome, isA<MangaChapterKept>());
    expect((await chapter(target, uid, '/c/1'))?.lastPage, 7);
  });

  test('章节式作品：较新的落、较旧的不盖、缺的章补上，阅读时刻取两边较大的；预览计数一致', () async {
    late String uid;
    final FushiDatabase target = await buildTarget((FushiDatabase db) async {
      uid = await addManga(db, 'series', chaptered: true);
      await put(db, 'series', '/c/1', page: 2, at: 100, viewedAt: 150);
      await put(db, 'series', '/c/2', page: 5, at: 900, viewedAt: 900);
    });
    final String src = await buildSrcDb((FushiDatabase db) async {
      await addManga(db, 'series', chaptered: true);
      // 备份那一份更新（状态维护刷新了戳），但阅读时刻比本机旧。
      await put(db, 'series', '/c/1', page: 9, at: 200, viewedAt: 120);
      await put(db, 'series', '/c/2', page: 1, at: 300, viewedAt: 300);
      await put(db, 'series', '/c/3', page: 4, at: 50, viewedAt: 40);
    });
    await attach(target, src);
    expect(await preview(target), 2);
    await merge(target);

    final MangaChapterStateRow c1 = (await chapter(target, uid, '/c/1'))!;
    expect(c1.lastPage, 9);
    expect(c1.updatedAt, 200);
    expect(c1.viewedAt, 150);
    expect((await chapter(target, uid, '/c/2'))?.lastPage, 5);
    final MangaChapterStateRow c3 = (await chapter(target, uid, '/c/3'))!;
    expect(c3.lastPage, 4);
    expect(c3.viewedAt, 40);
  });

  test('只补缺：本机已有的章一律不动，只落本机没有的', () async {
    late String uid;
    final FushiDatabase target = await buildTarget((FushiDatabase db) async {
      uid = await addManga(db, 'series', chaptered: true);
      await put(db, 'series', '/c/1', page: 2, at: 100);
    });
    final String src = await buildSrcDb((FushiDatabase db) async {
      await addManga(db, 'series', chaptered: true);
      await put(db, 'series', '/c/1', page: 9, at: 200);
      await put(db, 'series', '/c/2', page: 4, at: 50);
    });
    await attach(target, src);
    expect(await preview(target, fillMissingOnly: true), 1);
    await merge(target, fillMissingOnly: true);
    expect((await chapter(target, uid, '/c/1'))?.lastPage, 2);
    expect((await chapter(target, uid, '/c/2'))?.lastPage, 4);
  });

  test('备份里的毒戳不压本机真实的较新值；落地的戳截到未来余量内', () async {
    late String uid;
    final int now = DateTime.now().millisecondsSinceEpoch;
    final int poisoned = now + const Duration(days: 30).inMilliseconds;
    final FushiDatabase target = await buildTarget((FushiDatabase db) async {
      uid = await addManga(db, 'series', chaptered: true);
      await put(db, 'series', '/c/1', page: 2, at: now - 1000);
    });
    final String src = await buildSrcDb((FushiDatabase db) async {
      await addManga(db, 'series', chaptered: true);
      await put(db, 'series', '/c/1', page: 9, at: poisoned);
      await put(db, 'series', '/c/2', page: 4, at: poisoned);
    });
    await attach(target, src);
    await merge(target);
    expect((await chapter(target, uid, '/c/1'))?.lastPage, 2);
    final MangaChapterStateRow c2 = (await chapter(target, uid, '/c/2'))!;
    expect(c2.lastPage, 4);
    expect(
      c2.updatedAt,
      lessThanOrEqualTo(
        DateTime.now().millisecondsSinceEpoch + kSyncFutureStampToleranceMs,
      ),
    );
  });

  test('单章作品：那一章经书级进度仓落地（广播书级落地），篇幅 / 读完标记随同一事务落，'
      '不是它那一章的 key 不收', () async {
    late String uid;
    final FushiDatabase target = await buildTarget((FushiDatabase db) async {
      uid = await addManga(db, 'vol', chaptered: false);
      await put(db, 'vol', kLocalVolumeChapterKey, page: 2, at: 100);
    });
    final String src = await buildSrcDb((FushiDatabase db) async {
      await addManga(db, 'vol', chaptered: false);
      await put(
        db,
        'vol',
        kLocalVolumeChapterKey,
        page: 9,
        at: 200,
        pageCount: 12,
        readAt: 190,
      );
      await put(db, 'vol', 'stray', page: 4, at: 50);
    });
    final List<ReaderProgressLanding> landings = <ReaderProgressLanding>[];
    final StreamSubscription<ReaderProgressLanding> sub = ReaderProgressStore(
      target,
    ).landings.listen(landings.add);
    addTearDown(sub.cancel);

    await attach(target, src);
    expect(await preview(target), 1);
    await merge(target);
    await Future<void>.delayed(Duration.zero);

    expect(
      landings.map((ReaderProgressLanding l) => l.position.sectionIndex),
      <int>[9],
    );
    expect((await target.getBookPosition(uid))!.sectionIndex, 9);
    final MangaChapterStateRow row = (await chapter(
      target,
      uid,
      kLocalVolumeChapterKey,
    ))!;
    expect(row.pageCount, 12);
    expect(row.readAt, 190);
    expect(await chapter(target, uid, 'stray'), isNull);
    expect(await target.getReaderPosition(uid), isNull);
  });

  test('本机没有这本书（书类别没勾 / 没跟着进来）：章状态不落，不留孤儿行', () async {
    final FushiDatabase target = await buildTarget((FushiDatabase _) async {});
    final String src = await buildSrcDb((FushiDatabase db) async {
      await addManga(db, 'series', chaptered: true);
      await put(db, 'series', '/c/1', page: 9, at: 200);
    });
    await attach(target, src);
    expect(await preview(target), 0);
    await BackupMergeEngine(
      BackupMergeTarget(target),
      source: await mergeSourceOf(target),
      enabledCategoryNames: <String>{'progress'},
    ).merge();
    expect(
      (await target
              .customSelect('SELECT COUNT(*) AS c FROM manga_chapter_states')
              .getSingle())
          .read<int>('c'),
      0,
    );
  });

  test('章状态表不在备份合并可直写的表里（只经章状态仓落地）', () {
    expect(
      <String>{for (final BackupMergeTable t in BackupMergeTable.values) t.sql},
      isNot(
        anyOf(contains('manga_chapter_states'), contains('reader_positions')),
      ),
    );
  });
}
