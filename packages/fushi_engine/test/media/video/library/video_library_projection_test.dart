import 'dart:async';

import 'package:drift/drift.dart'
    show QueryExecutor, QueryInterceptor, ApplyInterceptor, Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:test/test.dart';

/// 数落到 video_books 上的整表读（不带 WHERE 的 SELECT）。
class _FullReadCounter extends QueryInterceptor {
  int fullReads = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (statement.contains('FROM "video_books"') &&
        !statement.contains('WHERE')) {
      fullReads++;
    }
    return executor.runSelect(statement, args);
  }
}

VideoBooksCompanion _book(String uid) => VideoBooksCompanion.insert(
  bookUid: uid,
  title: uid,
  videoPath: '/abs/$uid.mp4',
);

/// 架构重构 H5：视频库行读缓存。任意写入路径（DAO / 裸 SQL）落库后按 uid 增量
/// 带到（BUG-793 入库自动出现、BUG-3610 别处播放的进度跟上），播放每秒一次的断点
/// 写入不再触发整表重读，空写不发新快照。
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

  test('首载整表读一次；之后的增删改按 uid 增量，不再整表重读', () async {
    await db.upsertVideoBook(_book('a'));
    await db.upsertVideoBook(_book('b'));
    final VideoLibraryProjection projection = VideoLibraryProjection.of(db);

    final VideoLibrarySnapshot first = await projection.current();
    expect(first.rows.map((VideoBookRow r) => r.bookUid), <String>['a', 'b']);
    expect(first.changedUids, isNull);
    expect(counter.fullReads, 1);

    await db.updateVideoBookPosition('a', 5000, playedAt: 1700);
    final VideoLibrarySnapshot progressed = await projection.current();
    expect(progressed.byUid['a']!.lastPositionMs, 5000);
    expect(progressed.changedUids, <String>{'a'});
    expect(progressed.uidSetChanged, isFalse);
    expect(
      identical(progressed.byUid['b'], first.byUid['b']),
      isTrue,
      reason: '没被写到的行原样复用',
    );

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

    await db.updateVideoBookCover('a', '/abs/a.jpg');
    await pumpEventQueue();
    expect(seen, hasLength(2));
    expect(seen.last.byUid['a']!.coverPath, '/abs/a.jpg');

    // 同值重写：日志记了 uid，但行没变，不发新快照。
    await db.updateVideoBookCover('a', '/abs/a.jpg');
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

    await db.updateVideoBookPosition('a', 1000, playedAt: 1);
    final VideoLibrarySnapshot progressed = await projection.current();
    expect(progressed.previousByUid['a']!.lastPositionMs, 0);
    expect(progressed.changedWhere(coverChanged), isFalse);

    await db.updateVideoBookCover('a', '/abs/a.jpg');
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

    await db.updateVideoBookPosition('a', 1000, playedAt: 1);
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
