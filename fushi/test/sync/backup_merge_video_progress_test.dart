import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_merge/backup_merge_engine.dart';
import 'package:fushi/src/sync/backup_merge_target.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:path/path.dart' as p;

import 'helpers/backup_merge_source.dart';
import 'temp_dir_cleanup.dart';

/// 第 3 批 H1：视频进度搬进 `video_progress` 后，备份合并导入要按
/// `(video_uid, episode_index)` 合并它（断点按 `position_at`、看完标记按
/// `completed_stamp_at` 各自 LWW）。v182 的进度在 `video_books` 的列上随新插入的行
/// 一起过来；搬表后若不合并，新插入的视频只拿到触发器建的零值行，断点与看完标记全丢。
void main() {
  Future<void> addVideo(FushiDatabase db, String uid, String path) =>
      db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: uid,
          title: uid,
          videoPath: rootRegistry.toStored(path),
        ),
      );

  Future<String> buildSrcDb(
    Future<void> Function(FushiDatabase src) seed,
  ) async {
    final Directory dir = await Directory.systemTemp.createTemp('vp_src_');
    addTearDown(() => cleanupTempDir(dir));
    final FushiDatabase src = FushiDatabase(dir.path);
    await seed(src);
    await src.close();
    return p.join(dir.path, 'fushi.db');
  }

  Future<FushiDatabase> buildTarget(
    Future<void> Function(FushiDatabase target) seed,
  ) async {
    final Directory dir = await Directory.systemTemp.createTemp('vp_tgt_');
    final FushiDatabase target = FushiDatabase(dir.path);
    addTearDown(() async {
      await target.close();
      await cleanupTempDir(dir);
    });
    await seed(target);
    return target;
  }

  Future<void> merge(
    FushiDatabase target,
    String srcDbPath, {
    bool fillMissingOnly = false,
  }) async {
    final String safe = srcDbPath.replaceAll(r'\', '/').replaceAll("'", "''");
    await target.customStatement("ATTACH DATABASE '$safe' AS mergesrc");
    await BackupMergeEngine(
      BackupMergeTarget(target),
      source: await mergeSourceOf(target),
      fillMissingOnly: fillMissingOnly,
    ).merge();
    await target.customStatement('DETACH DATABASE mergesrc');
  }

  Future<VideoProgress> progressOf(
    FushiDatabase db,
    String uid, {
    int episode = 0,
  }) => VideoProgressStore.of(
    db,
  ).read(VideoProgressKey(uid, episodeIndex: episode));

  Future<bool> hasRow(FushiDatabase db, String uid) async =>
      (await db
              .customSelect(
                'SELECT 1 FROM video_progress WHERE video_uid = ?',
                variables: <Variable<Object>>[Variable<String>(uid)],
              )
              .get())
          .isNotEmpty;

  test('新插入的视频带上备份里的断点与看完标记（不停在触发器建的零值行）', () async {
    final String src = await buildSrcDb((FushiDatabase db) async {
      await addVideo(db, 'v-new', 'https://example.com/new.m3u8');
      final VideoProgressStore store = VideoProgressStore.of(db);
      await store.putPosition(
        const VideoProgressKey('v-new'),
        positionMs: 5000,
        at: 1000,
      );
      await store.mergeCompleted('v-new', completedAt: 900, stampAt: 900);
    });
    final FushiDatabase target = await buildTarget((_) async {});

    await merge(target, src);

    expect(await target.getVideoBookByBookUid('v-new'), isNotNull);
    final VideoProgress p = await progressOf(target, 'v-new');
    expect(p.positionMs, 5000);
    expect(p.positionAt, 1000);
    expect(p.completedAt, 900);
    expect(p.completedStampAt, 900);
    final VideoBookRow row = (await target.getVideoBookByBookUid('v-new'))!;
    expect(row.lastPositionMs, 5000);
    expect(row.lastPlayedAt, 1000);
  });

  test('既有视频：断点与看完标记各自按戳 LWW；平局取较大位置', () async {
    final String src = await buildSrcDb((FushiDatabase db) async {
      await addVideo(db, 'v-both', 'https://example.com/both.m3u8');
      await addVideo(db, 'v-tie', 'https://example.com/tie.m3u8');
      final VideoProgressStore store = VideoProgressStore.of(db);
      // 断点比本机旧，看完标记比本机新。
      await store.putPosition(
        const VideoProgressKey('v-both'),
        positionMs: 900,
        at: 1000,
      );
      await store.mergeCompleted('v-both', completedAt: 3000, stampAt: 3000);
      await store.putPosition(
        const VideoProgressKey('v-tie'),
        positionMs: 700,
        at: 50,
      );
    });
    final FushiDatabase target = await buildTarget((FushiDatabase db) async {
      await addVideo(db, 'v-both', 'https://example.com/both.m3u8');
      await addVideo(db, 'v-tie', 'https://example.com/tie.m3u8');
      final VideoProgressStore store = VideoProgressStore.of(db);
      await store.putPosition(
        const VideoProgressKey('v-both'),
        positionMs: 100,
        at: 2000,
      );
      await store.mergeCompleted('v-both', completedAt: null, stampAt: 1500);
      await store.putPosition(
        const VideoProgressKey('v-tie'),
        positionMs: 300,
        at: 50,
      );
    });

    await merge(target, src);

    final VideoProgress both = await progressOf(target, 'v-both');
    expect(both.positionMs, 100, reason: '本机断点较新，不被旧备份顶替');
    expect(both.positionAt, 2000);
    expect(both.completedAt, 3000, reason: '备份的看完标记戳较新，落地');
    expect(both.completedStampAt, 3000);
    final VideoProgress tie = await progressOf(target, 'v-tie');
    expect(tie.positionMs, 700, reason: '同戳取较大位置');
    expect(tie.positionAt, 50);
  });

  test('播放时刻随断点胜者走：备份里「标记已看」的断点胜出时带它自己的播放时刻', () async {
    final String src = await buildSrcDb((FushiDatabase db) async {
      await addVideo(db, 'v-mark', 'https://example.com/mark.m3u8');
      final VideoProgressStore store = VideoProgressStore(
        db,
        clock: () => 5000,
      );
      await store.putPosition(
        const VideoProgressKey('v-mark'),
        positionMs: 60000,
        at: 1000,
      );
      // 标记已看：断点归零盖戳 5000，播放时刻仍是 1000。
      await store.setWatched(<String>['v-mark'], watched: true);
    });
    final FushiDatabase target = await buildTarget((FushiDatabase db) async {
      await addVideo(db, 'v-mark', 'https://example.com/mark.m3u8');
      await VideoProgressStore.of(db).putPosition(
        const VideoProgressKey('v-mark'),
        positionMs: 300,
        at: 2000,
      );
    });

    await merge(target, src);

    final VideoProgress p = await progressOf(target, 'v-mark');
    expect(p.positionMs, 0);
    expect(p.positionAt, 5000);
    expect(p.playedAt, 1000, reason: '断点胜出连同它的播放时刻一起落，不拿戳冒充播放时刻');
    expect((await target.getVideoBookByBookUid('v-mark'))!.lastPlayedAt, 1000);
  });

  test('远端条目的进度照并；没落到本机的本地视频不留孤儿进度', () async {
    final String src = await buildSrcDb((FushiDatabase db) async {
      // 本地文件没随备份来：视频行不落，进度也不落。
      await addVideo(db, 'v-unreach', 'D:/videos/unreach.mkv');
      final VideoProgressStore store = VideoProgressStore.of(db);
      await store.putPosition(
        const VideoProgressKey('v-unreach'),
        positionMs: 1234,
        at: 10,
      );
      // 远端条目（本机没有视频行），带集号。
      await store.putPosition(
        const VideoProgressKey('r-remote', episodeIndex: 2),
        positionMs: 4321,
        at: 20,
      );
    });
    final FushiDatabase target = await buildTarget((_) async {});

    await merge(target, src);

    expect(await target.getVideoBookByBookUid('v-unreach'), isNull);
    expect(await hasRow(target, 'v-unreach'), isFalse);
    final VideoProgress remote = await progressOf(
      target,
      'r-remote',
      episode: 2,
    );
    expect(remote.positionMs, 4321);
    expect(remote.positionAt, 20);
  });

  test('只补缺：本机空白行按备份补上，已有进度的行不动', () async {
    final String src = await buildSrcDb((FushiDatabase db) async {
      await addVideo(db, 'v-blank', 'https://example.com/blank.m3u8');
      await addVideo(db, 'v-kept', 'https://example.com/kept.m3u8');
      final VideoProgressStore store = VideoProgressStore.of(db);
      await store.putPosition(
        const VideoProgressKey('v-blank'),
        positionMs: 800,
        at: 5000,
      );
      await store.putPosition(
        const VideoProgressKey('v-kept'),
        positionMs: 999,
        at: 9000,
      );
    });
    final FushiDatabase target = await buildTarget((FushiDatabase db) async {
      await addVideo(db, 'v-blank', 'https://example.com/blank.m3u8');
      await addVideo(db, 'v-kept', 'https://example.com/kept.m3u8');
      await VideoProgressStore.of(
        db,
      ).putPosition(const VideoProgressKey('v-kept'), positionMs: 10, at: 1);
    });

    await merge(target, src, fillMissingOnly: true);

    final VideoProgress blank = await progressOf(target, 'v-blank');
    expect(blank.positionMs, 800);
    expect(blank.positionAt, 5000);
    final VideoProgress kept = await progressOf(target, 'v-kept');
    expect(kept.positionMs, 10, reason: '只补缺不改既有行');
    expect(kept.positionAt, 1);
  });
}
