// VideoProgressStore（第 3 批 H1，设计 §3.6）：视频进度的唯一写者。
//
// - 播放写入按后端取门槛（本机片源每拍都记、远端流近起点不记、直播频道不记），同一条目
//   在途时合并成「一个在途 + 一个待写」；
// - 对端落地按戳 LWW（严格较新者胜，平局取较大位置），看完标记按自己的戳；
// - 标记已看 / 清除进度归零断点并盖新戳，撤销原样恢复；
// - 视频行的插入触发器补零值进度行，读模型视图跟着变。
import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:test/test.dart';

/// 闭包只捕获 [connection]（可发送）。
Future<void> _writeFromIsolate(FushiSharedConnection connection) =>
    runIsolateWithRoots<void>(() async {
      final FushiDatabase db = await connection.open();
      try {
        await VideoProgressStore(db).putPosition(
          const VideoProgressKey('from-isolate'),
          positionMs: 1,
          at: 1,
        );
      } finally {
        await db.close();
      }
    });

void main() {
  late FushiDatabase db;
  late int now;
  late VideoProgressStore store;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    now = 1000000;
    store = VideoProgressStore(db, clock: () => now);
  });

  tearDown(() => db.close());

  const VideoProgressKey key = VideoProgressKey('v1');

  test('没有记录读回零值', () async {
    final VideoProgress p = await store.read(key);
    expect(p.positionMs, 0);
    expect(p.positionAt, 0);
    expect(p.completedAt, isNull);
    expect(p.isCompleted, isFalse);
    expect(p.position, (positionMs: 0, updatedAtMs: 0));
  });

  group('record（播放写入）', () {
    test('本机片源每拍都记，戳 = 现在，片长随写', () async {
      expect(
        await store.record(
          key,
          1200,
          source: VideoProgressSource.localPlayback,
          durationMs: 60000,
        ),
        now,
      );
      final VideoProgress p = await store.read(key);
      expect(p.position, (positionMs: 1200, updatedAtMs: now));
      expect(p.durationMs, 60000);
    });

    test('远端流近起点不记（BUG-996），过了下限照记', () async {
      expect(
        await store.record(
          key,
          kRemoteProgressMinMeaningfulMs - 1,
          source: VideoProgressSource.remotePlayback,
        ),
        isNull,
      );
      expect((await store.read(key)).positionAt, 0);
      expect(
        await store.record(
          key,
          kRemoteProgressMinMeaningfulMs,
          source: VideoProgressSource.remotePlayback,
        ),
        now,
      );
      expect(
        (await store.read(key)).positionMs,
        kRemoteProgressMinMeaningfulMs,
      );
    });

    test('直播频道一律不记', () async {
      expect(
        await store.record(
          key,
          999999,
          source: VideoProgressSource.liveChannel,
        ),
        isNull,
      );
      expect((await store.readAll()), isEmpty);
    });

    test('直播频道播出来：只记播放时刻，没有断点也不动断点戳', () async {
      await store.recordLivePlay(key);
      final VideoProgress p = await store.read(key);
      expect(p.playedAt, now);
      expect(p.position, (positionMs: 0, updatedAtMs: 0));
      expect(p.completedAt, isNull);
    });

    test('直播频道播出来：旧版本误记的断点归零并盖新戳', () async {
      await store.putPosition(key, positionMs: 45000, at: 500);
      now = 2000000;
      await store.recordLivePlay(key);
      final VideoProgress p = await store.read(key);
      expect(p.position, (positionMs: 0, updatedAtMs: 2000000));
      expect(p.playedAt, 2000000);
    });

    test('同一条目连拍：在途时只保留最新的待写值，最终落最后一拍', () async {
      final List<Future<int?>> writes = <Future<int?>>[
        for (int i = 1; i <= 5; i++)
          store.record(
            key,
            i * 1000,
            source: VideoProgressSource.localPlayback,
          ),
      ];
      await Future.wait(writes);
      await store.flush();
      expect((await store.read(key)).positionMs, 5000);
    });

    test('在途期间被顶替的一拍返回 null，只有落库的那几拍返回自己的戳', () async {
      final List<Future<int?>> writes = <Future<int?>>[];
      for (int i = 1; i <= 5; i++) {
        now = 1000000 + i;
        writes.add(
          store.record(
            key,
            i * 1000,
            source: VideoProgressSource.localPlayback,
          ),
        );
      }
      // 第 1 拍立即起写；第 2–4 拍在途期间依次被顶替；第 5 拍最后落库。
      expect(await Future.wait(writes), <int?>[
        1000001,
        null,
        null,
        null,
        1000005,
      ]);
      expect((await store.read(key)).position, (
        positionMs: 5000,
        updatedAtMs: 1000005,
      ));
    });

    test('集号区分条目', () async {
      await store.record(
        const VideoProgressKey('v1', episodeIndex: 3),
        7000,
        source: VideoProgressSource.localPlayback,
      );
      expect((await store.read(key)).positionMs, 0);
      expect(
        (await store.read(
          const VideoProgressKey('v1', episodeIndex: 3),
        )).positionMs,
        7000,
      );
    });

    test('播放头没动过的 flush 不算又看了一次：戳与播放时刻不动', () async {
      await store.record(key, 4000, source: VideoProgressSource.localPlayback);
      now = 9000000;
      expect(
        await store.record(
          key,
          4000,
          source: VideoProgressSource.localPlayback,
          durationMs: 60000,
        ),
        1000000,
        reason: '返回库里这条断点的戳，上报给对端的与本机一致',
      );
      final VideoProgress p = await store.read(key);
      expect(p.position, (positionMs: 4000, updatedAtMs: 1000000));
      expect(p.playedAt, 1000000);
      expect(p.durationMs, 60000, reason: '片长是文件事实，照补');

      expect(
        await store.record(
          key,
          4001,
          source: VideoProgressSource.localPlayback,
        ),
        9000000,
      );
      expect((await store.read(key)).playedAt, 9000000);
    });

    test('停在片头、从没播过的条目第一次写照记', () async {
      await store.record(key, 0, source: VideoProgressSource.localPlayback);
      expect((await store.read(key)).playedAt, now);
    });

    test('第一次看完记时刻，重看不覆盖', () async {
      await store.markCompleted('v1', at: 500);
      await store.markCompleted('v1', at: 900);
      final VideoProgress p = await store.read(key);
      expect(p.completedAt, 500);
      expect(p.completedStampAt, 500);
    });
  });

  group('对端落地', () {
    test('断点：严格较新者胜，平局取较大位置，旧的不回退', () async {
      await store.putPosition(key, positionMs: 3000, at: 100);
      expect(
        await store.mergePosition(key, (positionMs: 1000, updatedAtMs: 50)),
        (positionMs: 3000, updatedAtMs: 100),
      );
      expect(
        await store.mergePosition(key, (positionMs: 4000, updatedAtMs: 100)),
        (positionMs: 4000, updatedAtMs: 100),
      );
      expect(
        await store.mergePosition(key, (positionMs: 10, updatedAtMs: 200)),
        (positionMs: 10, updatedAtMs: 200),
      );
      expect((await store.read(key)).position, (
        positionMs: 10,
        updatedAtMs: 200,
      ));
    });

    test('断点：两侧毒戳按 0——对端毒戳不落，本机已存毒戳被可信值换掉（BUG-3367）', () async {
      final int poison = now + kSyncFutureStampToleranceMs + 1;
      await store.putPosition(key, positionMs: 3000, at: 100);
      expect(
        await store.mergePosition(key, (positionMs: 9000, updatedAtMs: poison)),
        (positionMs: 3000, updatedAtMs: 100),
      );
      await store.putPosition(key, positionMs: 3000, at: poison);
      expect(
        await store.mergePosition(key, (positionMs: 10, updatedAtMs: 50)),
        (positionMs: 10, updatedAtMs: 50),
      );
      expect((await store.read(key)).position, (
        positionMs: 10,
        updatedAtMs: 50,
      ));
    });

    test('带前置条件的落地：戳变了就不写', () async {
      await store.putPosition(key, positionMs: 3000, at: 100);
      expect(
        await store.putPositionIfStampUnchanged(
          key,
          next: (positionMs: 5000, updatedAtMs: 300),
          expectedAt: 99,
        ),
        isFalse,
      );
      expect(
        await store.putPositionIfStampUnchanged(
          key,
          next: (positionMs: 5000, updatedAtMs: 300),
          expectedAt: 100,
        ),
        isTrue,
      );
      expect((await store.read(key)).position, (
        positionMs: 5000,
        updatedAtMs: 300,
      ));
    });

    test('看完标记按自己的戳：较新的取消也落地，旧的不落', () async {
      expect(
        await store.mergeCompleted('v1', completedAt: 700, stampAt: 700),
        isTrue,
      );
      expect(
        await store.mergeCompleted('v1', completedAt: null, stampAt: 600),
        isFalse,
      );
      expect((await store.read(key)).completedAt, 700);
      expect(
        await store.mergeCompleted('v1', completedAt: null, stampAt: 800),
        isTrue,
      );
      final VideoProgress p = await store.read(key);
      expect(p.completedAt, isNull);
      expect(p.completedStampAt, 800);
    });

    test('远端条目落成本机行时接上 host 的看完标记（旧 host 不带戳按看完时刻）', () async {
      await store.adoptRemoteCompleted('v1', completedAt: 900, markedAt: 0);
      final VideoProgress p = await store.read(key);
      expect(p.completedAt, 900);
      expect(p.completedStampAt, 900);
    });
  });

  group('用户操作', () {
    test('标记已看：断点归零、两个戳都是现在；撤销原样恢复', () async {
      await store.putPosition(key, positionMs: 4200, at: 10);
      final ({int changed, List<VideoWatchState> before}) r = await store
          .setWatched(<String>['v1'], watched: true);
      expect(r.changed, 1);
      expect(r.before, <VideoWatchState>[
        (videoUid: 'v1', completedAt: null, positionMs: 4200),
      ]);
      VideoProgress p = await store.read(key);
      expect(p.position, (positionMs: 0, updatedAtMs: now));
      expect(p.completedAt, now);
      expect(p.completedStampAt, now);

      // 已看过的再标已看保留原完成时刻。
      now += 10;
      final ({int changed, List<VideoWatchState> before}) again = await store
          .setWatched(<String>['v1'], watched: true);
      expect(again.changed, 0);
      expect((await store.read(key)).completedAt, now - 10);

      now += 10;
      await store.restoreWatchState(r.before.single);
      p = await store.read(key);
      expect(p.position, (positionMs: 4200, updatedAtMs: now));
      expect(p.completedAt, isNull);
      expect(p.completedStampAt, now);
    });

    test('清除进度：断点与看完标记清掉、盖新戳，片长保留', () async {
      await store.record(
        key,
        3000,
        source: VideoProgressSource.localPlayback,
        durationMs: 90000,
      );
      await store.markCompleted('v1');
      now += 5;
      await store.clear('v1');
      final VideoProgress p = await store.read(key);
      expect(p.position, (positionMs: 0, updatedAtMs: now));
      expect(p.completedAt, isNull);
      expect(p.completedStampAt, now);
      expect(p.durationMs, 90000);
    });
  });

  group('读', () {
    test('readMany 一次读齐多条（含各集），knownDurationsMs 只取集号 0', () async {
      await store.record(
        key,
        1,
        source: VideoProgressSource.localPlayback,
        durationMs: 111,
      );
      await store.record(
        const VideoProgressKey('v1', episodeIndex: 2),
        2,
        source: VideoProgressSource.localPlayback,
        durationMs: 222,
      );
      await store.record(
        const VideoProgressKey('v2'),
        3,
        source: VideoProgressSource.localPlayback,
      );
      final Map<VideoProgressKey, VideoProgress> many = await store.readMany(
        <String>['v1', 'v2', 'absent'],
      );
      expect(many.keys.toSet(), <VideoProgressKey>{
        key,
        const VideoProgressKey('v1', episodeIndex: 2),
        const VideoProgressKey('v2'),
      });
      expect(await store.knownDurationsMs(), <String, int>{'v1': 111});
    });

    test('resumePoint：读本机断点，与对端快照取较新戳', () async {
      await store.putPosition(key, positionMs: 1000, at: 10);
      expect(
        await store.resumePoint(
          key,
          remoteSnapshot: (positionMs: 9000, updatedAtMs: 20),
        ),
        (positionMs: 9000, updatedAtMs: 20),
      );
      expect(
        await store.resumePoint(
          key,
          remoteSnapshot: (positionMs: 9000, updatedAtMs: 5),
        ),
        (positionMs: 1000, updatedAtMs: 10),
      );
      // 平局取较大位置，保留本机的戳（与 resolvePositionLww 同一份规则）。
      expect(
        await store.resumePoint(
          key,
          remoteSnapshot: (positionMs: 4000, updatedAtMs: 10),
        ),
        (positionMs: 4000, updatedAtMs: 10),
      );
      expect(await store.resumePoint(key), (positionMs: 1000, updatedAtMs: 10));
      // 本机没有这一行：对端快照照样胜出。
      expect(
        await store.resumePoint(
          const VideoProgressKey('none'),
          remoteSnapshot: (positionMs: 7, updatedAtMs: 1),
        ),
        (positionMs: 7, updatedAtMs: 1),
      );
    });

    test('resumePoint：对端快照的毒戳按 0，压不过本机真实的较新断点（BUG-3367）', () async {
      await store.putPosition(key, positionMs: 1000, at: 10);
      final int poison = now + kSyncFutureStampToleranceMs + 1;
      expect(
        await store.resumePoint(
          key,
          remoteSnapshot: (positionMs: 9000, updatedAtMs: poison),
        ),
        (positionMs: 1000, updatedAtMs: 10),
      );
    });

    test('changes：按 uid 发出，任一集、任一写入路径都到，不读进度表', () async {
      final List<Set<String>?> seen = <Set<String>?>[];
      final StreamSubscription<VideoProgressChange> sub = store
          .changes()
          .listen((VideoProgressChange c) => seen.add(c.videoUids));
      addTearDown(sub.cancel);
      addTearDown(() => VideoLibraryProjection.release(db));
      await pumpEventQueue();
      expect(seen, isEmpty, reason: '订阅只登记游标，不重放');

      // 本机没有行的远端视频，非首集。
      await store.putPosition(
        const VideoProgressKey('remote/x', episodeIndex: 3),
        positionMs: 1,
        at: 1,
      );
      await pumpEventQueue();
      expect(seen, <Set<String>?>[
        <String>{'remote/x'},
      ]);

      // 别的写口（同步落库 / 另一个 store 实例）不经这个对象，一批只发一次。
      final VideoProgressStore other = VideoProgressStore(db);
      await db.transaction(() async {
        await other.putPosition(key, positionMs: 5, at: 5);
        await other.markCompleted('v2', at: 6);
      });
      await pumpEventQueue();
      expect(seen, hasLength(2));
      expect(seen.last, <String>{'v1', 'v2'});

      // 清除进度也是变化。
      await store.clear('v1');
      await pumpEventQueue();
      expect(seen.last, <String>{'v1'});
    });

    test('changes：后台 isolate 经共享连接写的同样按 uid 到', () async {
      final Directory dir = Directory.systemTemp.createTempSync('fushi_vp_');
      final FushiDatabase shared = FushiDatabase.forTesting(
        NativeDatabase(File('${dir.path}/a.db')),
      );
      addTearDown(() async {
        VideoLibraryProjection.release(shared);
        await shared.close();
        dir.deleteSync(recursive: true);
      });
      final List<Set<String>?> seen = <Set<String>?>[];
      final StreamSubscription<VideoProgressChange> sub = VideoProgressStore.of(
        shared,
      ).changes().listen((VideoProgressChange c) => seen.add(c.videoUids));
      addTearDown(sub.cancel);
      await pumpEventQueue();
      final FushiSharedConnection connection = await shared
          .backgroundConnection();
      await _writeFromIsolate(connection);
      // 写入与通知隔着 isolate 端口：等到为止（超时由测试框架判红）。
      while (seen.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(seen, <Set<String>?>[
        <String>{'from-isolate'},
      ]);
      // 磁盘上建整库再起 isolate 写，慢盘的机器上会超过默认 30 秒。
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('changes：日志重装后说不清是哪些，按全部发一次', () async {
      final List<VideoProgressChange> seen = <VideoProgressChange>[];
      final StreamSubscription<VideoProgressChange> sub = store
          .changes()
          .listen(seen.add);
      addTearDown(sub.cancel);
      addTearDown(() => VideoLibraryProjection.release(db));
      await pumpEventQueue();
      await db.customStatement(
        'UPDATE temp.fushi_video_scrape_journal_meta SET epoch = epoch + 1',
      );
      await store.putPosition(key, positionMs: 1, at: 1);
      await pumpEventQueue();
      expect(seen.single.videoUids, isNull);
      expect(seen.single.touches('anything'), isTrue);
      const VideoProgressChange one = VideoProgressChange(<String>{'a'});
      expect(one.merge(seen.single).videoUids, isNull);
      expect(
        one.merge(const VideoProgressChange(<String>{'b'})).videoUids,
        <String>{'a', 'b'},
      );
      expect(one.touches('b'), isFalse);
    });
  });

  group('视频行与读模型视图', () {
    Future<void> insertBook(String uid) => db
        .into(db.videoBooks)
        .insert(
          VideoBooksCompanion.insert(
            bookUid: uid,
            title: uid,
            videoPath: rootRegistry.toStored('/v/$uid.mkv'),
          ),
        );

    test('插入视频行补零值进度行；同 uid 已有进度原样接上', () async {
      await store.putPosition(key, positionMs: 4000, at: 77);
      await insertBook('v1');
      await insertBook('v2');
      final VideoBookRow? v1 = await db.getVideoBookByBookUid('v1');
      final VideoBookRow? v2 = await db.getVideoBookByBookUid('v2');
      expect(v1?.lastPositionMs, 4000);
      expect(v1?.lastPlayedAt, 77);
      expect(v2?.lastPositionMs, 0);
      expect(v2?.lastPlayedAt, isNull);
      expect((await store.read(const VideoProgressKey('v2'))).positionAt, 0);
    });

    test('视图投影：断点归零不留观看时刻，看完时刻按秒口径还原成 DateTime', () async {
      await insertBook('v1');
      await store.setWatched(<String>['v1'], watched: true, at: 1700000000000);
      final VideoBookRow row = (await db.getVideoBookByBookUid('v1'))!;
      expect(row.lastPositionMs, 0);
      expect(row.lastPlayedAt, isNull);
      expect(
        row.completedAt,
        DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );
    });

    test('片长随视图行给出', () async {
      await insertBook('v1');
      await store.record(
        key,
        10,
        source: VideoProgressSource.localPlayback,
        durationMs: 1234,
      );
      expect((await db.getVideoBookByBookUid('v1'))!.durationMs, 1234);
    });

    test('删视频行不删进度（重新入库接着看）', () async {
      await insertBook('v1');
      await store.putPosition(key, positionMs: 500, at: 5);
      await db.deleteVideoBooks(<String>['v1']);
      expect((await store.read(key)).positionMs, 500);
    });
  });
}
