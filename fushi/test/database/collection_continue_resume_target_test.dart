import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi/src/media/collections/collection_continue.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

/// BUG-1542 DB 层守卫：**真的往库里写多条播放记录**，再按合集成员顺序跑
/// [continueMemberIndex]，断言续播落在「用户最近一次退出的那一集」。
///
/// 为什么守在 DB 层而不是只守纯函数：这个 bug 的根因跨两层——`VideoBooks` 缺时刻
/// 列（数据结构）+ 选条目层只能拿位置当代理（算法）。纯函数单测喂什么就断什么，
/// 证明不了「写进度这个动作真的把时刻落库了」。这里从
/// [VideoProgressStore] 这个**唯一写者**进，出来再读行，把
/// 「写—存—选」整条链焊死：谁把 `lastPlayedAt` 从写入路径里摘掉，这里立刻红。
///
/// `NativeDatabase.memory()` 默认**关**外键，而生产连接经 applyPragmas 开着；
/// 合集成员表对 `media_collections` 有 FK cascade，不开就测不到真实约束。
void main() {
  FushiDatabase openDb() {
    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase.memory(
        setup: (dynamic rawDb) => rawDb.execute('PRAGMA foreign_keys = ON'),
      ),
    );
    addTearDown(db.close);
    return db;
  }

  /// 往库里塞一个 [count] 集的合集，返回按 sortIndex 排好的成员 uid。
  Future<List<String>> seedCollection(
    FushiDatabase db, {
    required int count,
  }) async {
    final int collectionId = await db.createMediaCollection('響け！ユーフォニアム');
    final List<String> uids = <String>[];
    for (int i = 0; i < count; i++) {
      final String uid = 'video/ep$i';
      uids.add(uid);
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>(uid),
          title: Value<String>('第 ${i + 1} 集'),
          videoPath: Value<String>('/abs/ep$i.mkv'),
        ),
      );
      await db.upsertCollectionItemAt(
        collectionId,
        MediaKind.video.dbValue,
        uid,
        i,
      );
    }
    return uids;
  }

  /// 按合集成员顺序读回行，跑真选择器。
  Future<int> resumeIndex(FushiDatabase db, List<String> uids) async {
    final List<CollectionMemberProgress> members = <CollectionMemberProgress>[];
    for (final String uid in uids) {
      final VideoBookRow? row = await db.getVideoBookByBookUid(uid);
      expect(row, isNotNull, reason: '成员 $uid 应在库里');
      members.add(
        CollectionMemberProgress(
          positionMs: row!.lastPositionMs,
          completed: row.completedAt != null,
          lastPlayedAt: row.lastPlayedAt,
        ),
      );
    }
    return continueMemberIndex(members);
  }

  test('写进度即写时刻：断点落 lastPlayedAt', () async {
    final FushiDatabase db = openDb();
    final List<String> uids = await seedCollection(db, count: 3);

    expect(
      (await db.getVideoBookByBookUid(uids[0]))!.lastPlayedAt,
      isNull,
      reason: '从未播放的行不该凭空有时刻',
    );

    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[0]), positionMs: 24000, at: 1700000000);
    final VideoBookRow row = (await db.getVideoBookByBookUid(uids[0]))!;
    expect(row.lastPositionMs, 24000);
    expect(row.lastPlayedAt, 1700000000, reason: '位置与时刻必须成对落库，否则选条目层又只剩位置可猜');
  });

  test('用户实报形状：回头看靠前的一集 → 续播落在刚退出那集，不落末集', () async {
    final FushiDatabase db = openDb();
    // 用户库是 234 集；这里用 8 集复现同一形状（末集有陈旧痕迹）。
    final List<String> uids = await seedCollection(db, count: 8);

    // 很久以前：看完第 1~2 集，并在末集留下一点陈旧进度（旧口径的“锚点”）。
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[0]), positionMs: 1400000, at: 1000);
    await VideoProgressStore.of(
      db,
    ).markCompleted(uids[0], at: (DateTime(2026, 1, 1)).millisecondsSinceEpoch);
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[1]), positionMs: 1400000, at: 2000);
    await VideoProgressStore.of(
      db,
    ).markCompleted(uids[1], at: (DateTime(2026, 1, 2)).millisecondsSinceEpoch);
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[7]), positionMs: 19000, at: 3000);

    // 刚刚：回头点开第 3 集（PV 那种），看到 0:24 就退出。
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[2]), positionMs: 24000, at: 9000000);

    expect(
      await resumeIndex(db, uids),
      2,
      reason: '续播必须落在最近一次退出的那一集，而不是位置最靠后的陈旧痕迹（末集）',
    );
  });

  test('用户实报形状：误点开下一集又退出 → 清除该集进度后续播退回上一集看完后的下一集', () async {
    final FushiDatabase db = openDb();
    final List<String> uids = await seedCollection(db, count: 4);

    // 看完第 1 集；随后误点开第 2、3 集各看了一两秒就退出。
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[0]), positionMs: 1400000, at: 1000);
    await VideoProgressStore.of(
      db,
    ).markCompleted(uids[0], at: (DateTime(2026, 1, 1)).millisecondsSinceEpoch);
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[1]), positionMs: 2000, at: 2000);
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[2]), positionMs: 1000, at: 3000);
    expect(await resumeIndex(db, uids), 2, reason: '最近播放锚点被钉在误点开的第 3 集');

    await VideoProgressStore.of(db).clear(uids[2]);
    expect(await resumeIndex(db, uids), 1, reason: '清掉第 3 集 → 锚点退到第 2 集');

    await VideoProgressStore.of(db).clear(uids[1]);
    expect(
      await resumeIndex(db, uids),
      1,
      reason: '第 2 集也清掉 → 锚点是看完的第 1 集，续播推进到第 2 集（从头开始）',
    );

    final VideoBookRow cleared = (await db.getVideoBookByBookUid(uids[1]))!;
    expect(cleared.lastPositionMs, 0);
    expect(cleared.lastPlayedAt, isNull, reason: '时刻本身就是痕迹，只清位置不清时刻锚点照样钉在这一集');
    expect(cleared.completedAt, isNull);
    expect(videoBookHasWatchTrace(cleared), isFalse);
    expect(
      (await db.getVideoBookByBookUid(uids[0]))!.completedAt,
      isNotNull,
      reason: '只清点名的那一行，其它成员的痕迹不动',
    );
  });

  test('清除观看进度连完成标记一起清：整季看完的集清掉后不再算已看', () async {
    final FushiDatabase db = openDb();
    final List<String> uids = await seedCollection(db, count: 2);
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[0]), positionMs: 1400000, at: 1000);
    await VideoProgressStore.of(
      db,
    ).markCompleted(uids[0], at: (DateTime(2026, 1, 1)).millisecondsSinceEpoch);
    expect(
      videoBookHasWatchTrace((await db.getVideoBookByBookUid(uids[0]))!),
      isTrue,
    );

    await VideoProgressStore.of(db).clear(uids[0]);

    expect(
      videoBookHasWatchTrace((await db.getVideoBookByBookUid(uids[0]))!),
      isFalse,
    );
    expect(await resumeIndex(db, uids), 0, reason: '全无痕迹 → 从第 0 集开始');
  });

  test('最近一次刚好把某集看完 → 推进下一集（收尾语义不被削掉）', () async {
    final FushiDatabase db = openDb();
    final List<String> uids = await seedCollection(db, count: 5);

    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[3]), positionMs: 500, at: 1000);
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[1]), positionMs: 1400000, at: 9000000);
    await VideoProgressStore.of(
      db,
    ).markCompleted(uids[1], at: (DateTime(2026, 1, 2)).millisecondsSinceEpoch);

    expect(await resumeIndex(db, uids), 2);
  });

  test('远端进度回灌用对端时刻：不冒充成本机刚看的', () async {
    final FushiDatabase db = openDb();
    final List<String> uids = await seedCollection(db, count: 4);

    // 本机刚看第 1 集。
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[0]), positionMs: 24000, at: 9000000);
    // 同步把对端三天前的第 4 集进度回灌进来（传的是对端时刻，不是 now）。
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uids[3]), positionMs: 600000, at: 8000000);

    expect(
      await resumeIndex(db, uids),
      0,
      reason: '回灌若戳 now，锚点会被拽到用户根本没在看的那一集',
    );
  });

  test('整个合集从没播过 → 从第 0 集开始', () async {
    final FushiDatabase db = openDb();
    final List<String> uids = await seedCollection(db, count: 4);
    expect(await resumeIndex(db, uids), 0);
  });
}
