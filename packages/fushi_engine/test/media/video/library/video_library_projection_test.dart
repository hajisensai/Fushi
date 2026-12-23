import 'dart:async';

import 'package:drift/drift.dart'
    show
        ApplyInterceptor,
        QueryExecutor,
        QueryInterceptor,
        ResultSetImplementation,
        TableUpdate,
        TableUpdateQuery,
        Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:test/test.dart';

/// 数落到书库行视图 video_book_entries 上的整表读（不带 WHERE 的 SELECT）。
class _FullReadCounter extends QueryInterceptor {
  int fullReads = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (statement.contains('FROM "video_book_entries"') &&
        !statement.contains('WHERE')) {
      fullReads++;
    }
    return executor.runSelect(statement, args);
  }
}

VideoBooksCompanion _book(String uid) => VideoBooksCompanion.insert(
  bookUid: uid,
  title: uid,
  videoPath: StoredPath.external('/abs/$uid.mp4'),
);

final StoredPath _cover = StoredPath.external('/abs/a.jpg');

/// 本机播放留下的断点（进度只在 `video_progress`，写口是 [VideoProgressStore]）。
Future<void> _played(FushiDatabase db, String uid, int positionMs, int at) =>
    VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uid), positionMs: positionMs, at: at);

/// 架构重构 H5：视频库行读缓存。任意写入路径（DAO / 裸 SQL）落库后按 uid 增量
/// 带到（BUG-793 入库自动出现、BUG-3610 别处播放的进度跟上——进度在 `video_progress`，
/// 它的写入同样按 uid 带到），播放每秒一次的断点写入不再触发整表重读，空写不发新快照。
void main() {
  late _FullReadCounter counter;
  late FushiDatabase db;

  setUp(() {
    counter = _FullReadCounter();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
  });

  tearDown(() async {
    VideoLibraryProjection.release(db);
    await db.close();
  });

  test('rowsTouched 与直接挂表级监听同时到，早于 changes 的重读', () async {
    await db.upsertVideoBook(_book('a'));
    await VideoLibraryProjection.of(db).current();
    final List<String> order = <String>[];
    final Completer<void> reread = Completer<void>();
    // 对照：入库批从前自己挂的那条监听（两张表一条订阅）。
    final StreamSubscription<void> direct = db
        .tableUpdates(
          TableUpdateQuery.onAllTables(
            <ResultSetImplementation<dynamic, dynamic>>[
              db.videoBooks,
              db.sourceEntries,
            ],
          ),
        )
        .listen((_) {
          order.add('direct');
          // 同一轮微任务里 rowsTouched 也必须到了，不许拖到后面的事件循环。
          scheduleMicrotask(() => order.add('after direct'));
        });
    final StreamSubscription<Set<TableUpdate>> touched =
        VideoLibraryProjection.rowsTouched(
          db,
          alsoTables: <ResultSetImplementation<dynamic, dynamic>>[
            db.sourceEntries,
          ],
        ).listen((_) => order.add('touched'));
    final StreamSubscription<VideoLibrarySnapshot> changes =
        VideoLibraryProjection.of(db).changes().listen((_) {
          order.add('changes');
          reread.complete();
        });
    addTearDown(direct.cancel);
    addTearDown(touched.cancel);
    addTearDown(changes.cancel);

    await db.upsertVideoBook(_book('b'));
    await reread.future;
    expect(order, <String>['direct', 'touched', 'after direct', 'changes']);
  });

  test('首载整表读一次；之后的增删改按 uid 增量，不再整表重读', () async {
    await db.upsertVideoBook(_book('a'));
    await db.upsertVideoBook(_book('b'));
    final VideoLibraryProjection projection = VideoLibraryProjection.of(db);

    final VideoLibrarySnapshot first = await projection.current();
    expect(first.rows.map((VideoBookRow r) => r.bookUid), <String>['a', 'b']);
    expect(first.changedUids, isNull);
    expect(counter.fullReads, 1);

    await _played(db, 'a', 5000, 1700);
    final VideoLibrarySnapshot progressed = await projection.current();
    expect(progressed.byUid['a']!.lastPositionMs, 5000);
    expect(progressed.byUid['a']!.lastPlayedAt, 1700);
    expect(progressed.changedUids, <String>{'a'});
    expect(progressed.uidSetChanged, isFalse);
    expect(
      identical(progressed.byUid['b'], first.byUid['b']),
      isTrue,
      reason: '没被写到的行原样复用',
    );

    // 看完标记同样是进度表的写入。
    await VideoProgressStore.of(db).markCompleted('b', at: 1800000);
    expect((await projection.current()).byUid['b']!.completedAt, isNotNull);

    // 远端视频的分集进度（本机没有行、不是第 0 集）不碰书库行。
    final int revision = (await projection.current()).revision;
    await VideoProgressStore.of(db).putPosition(
      const VideoProgressKey('remote/x', episodeIndex: 2),
      positionMs: 1,
      at: 1,
    );
    expect((await projection.current()).revision, revision);

    // 裸 SQL（不经 DAO）删除与插入同样带到。
    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'b'");
    await db.upsertVideoBook(_book('c'));
    final VideoLibrarySnapshot changed = await projection.current();
    expect(changed.rows.map((VideoBookRow r) => r.bookUid), <String>['a', 'c']);
    expect(changed.changedUids, <String>{'b', 'c'});
    expect(changed.uidSetChanged, isTrue);

    expect(counter.fullReads, 1, reason: '增量只按 uid 读');
  });

  test('watch 先发当前快照，之后每次写入发一份；空写不发', () async {
    await db.upsertVideoBook(_book('a'));
    final List<VideoLibrarySnapshot> seen = <VideoLibrarySnapshot>[];
    final StreamSubscription<VideoLibrarySnapshot> sub =
        VideoLibraryProjection.of(db).watch().listen(seen.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(seen, hasLength(1));
    expect(seen.single.rows.single.bookUid, 'a');

    await db.updateVideoBookCover('a', _cover);
    await pumpEventQueue();
    expect(seen, hasLength(2));
    expect(seen.last.byUid['a']!.coverPath, _cover);

    // 同值重写：日志记了 uid，但行没变，不发新快照。
    await db.updateVideoBookCover('a', _cover);
    await pumpEventQueue();
    expect(seen, hasLength(2));

    // 后来的订阅者立即拿到最新快照。
    final List<VideoLibrarySnapshot> late = <VideoLibrarySnapshot>[];
    final StreamSubscription<VideoLibrarySnapshot> sub2 =
        VideoLibraryProjection.of(db).watch().listen(late.add);
    addTearDown(sub2.cancel);
    await pumpEventQueue();
    expect(late.first.revision, seen.last.revision);
  });

  test('快照带变更前的行：changedWhere 只对关心的列起反应', () async {
    await db.upsertVideoBook(_book('a'));
    final VideoLibraryProjection projection = VideoLibraryProjection.of(db);
    final VideoLibrarySnapshot first = await projection.current();
    expect(first.previousByUid, isEmpty);
    expect(first.changedWhere((_, _) => false), isTrue, reason: '整表重读一律算变');

    bool coverChanged(VideoBookRow? before, VideoBookRow? after) =>
        before?.coverPath != after?.coverPath;

    await _played(db, 'a', 1000, 1);
    final VideoLibrarySnapshot progressed = await projection.current();
    expect(progressed.previousByUid['a']!.lastPositionMs, 0);
    expect(progressed.changedWhere(coverChanged), isFalse);

    await db.updateVideoBookCover('a', _cover);
    expect((await projection.current()).changedWhere(coverChanged), isTrue);

    await db.upsertVideoBook(_book('b'));
    final VideoLibrarySnapshot added = await projection.current();
    expect(added.previousByUid.containsKey('b'), isFalse, reason: '新增行没有前值');
    expect(
      added.changedWhere((VideoBookRow? before, _) => before == null),
      isTrue,
    );
  });

  test('changes 不重放当前快照，只发订阅之后的变化', () async {
    await db.upsertVideoBook(_book('a'));
    final VideoLibraryProjection projection = VideoLibraryProjection.of(db);
    await projection.current();
    final List<VideoLibrarySnapshot> seen = <VideoLibrarySnapshot>[];
    final StreamSubscription<VideoLibrarySnapshot> sub = projection
        .changes()
        .listen(seen.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(seen, isEmpty);

    await _played(db, 'a', 1000, 1);
    await pumpEventQueue();
    expect(seen.single.changedUids, <String>{'a'});
  });

  test('一次碰到的行太多时整表重读（结果与整表读一致）', () async {
    final VideoLibraryProjection projection = VideoLibraryProjection.of(db);
    await projection.current();
    await db.transaction(() async {
      for (int i = 0; i <= VideoLibraryProjection.maxPatchUids; i++) {
        await db.upsertVideoBook(_book('v$i'));
      }
    });
    final VideoLibrarySnapshot snapshot = await projection.current();
    expect(snapshot.changedUids, isNull);
    expect(snapshot.rows, hasLength(VideoLibraryProjection.maxPatchUids + 1));
    expect(counter.fullReads, 2);
  });

  test('release 后同一连接再取得到新的投影，旧订阅收到完成', () async {
    final VideoLibraryProjection first = VideoLibraryProjection.of(db);
    final Completer<void> done = Completer<void>();
    final StreamSubscription<VideoLibrarySnapshot> sub = first.watch().listen(
      (_) {},
      onDone: done.complete,
    );
    addTearDown(sub.cancel);
    await pumpEventQueue();
    VideoLibraryProjection.release(db);
    expect(identical(VideoLibraryProjection.of(db), first), isFalse);
    await db.upsertVideoBook(
      _book('x').copyWith(title: const Value<String>('X')),
    );
    expect(
      (await VideoLibraryProjection.of(db).current()).byUid['x']!.title,
      'X',
    );
    await done.future;
  });
}
