// Discord 动态隐私闸的重读触发：播放断点每秒一写不重读三份快照；条目增删、来源 / 片名
// 变化、标记变化照旧重读（少一条就会把刚标私密的作品继续发出去）。
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/presence/presence_privacy.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

void main() {
  test('断点写入不重读；快照读到的列变了才重读', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() async {
      VideoLibraryProjection.release(db);
      await db.close();
    });
    Future<void> video(String uid) => db.upsertVideoBook(
      VideoBooksCompanion.insert(bookUid: uid, title: uid, videoPath: null),
    );
    await video('v1');
    final int sourceId = await db
        .into(db.mediaSources)
        .insert(
          MediaSourcesCompanion.insert(
            label: 'Local videos',
            mediaKind: 'video',
            rootPath: '/v',
            createdAt: 1,
          ),
        );

    int reloads = 0;
    final StreamSubscription<void> sub = presencePrivacyReloadTriggers(
      db,
    ).listen((_) => reloads++);
    addTearDown(sub.cancel);
    await pumpEventQueue();
    // 订阅时先发一次；音乐库的日志接上那一刻也算一次（之前的写入由订阅方补读）。
    final int atStart = reloads;
    expect(atStart, isPositive);

    for (int i = 1; i <= 10; i++) {
      await VideoProgressStore.of(
        db,
      ).putPosition(const VideoProgressKey('v1'), positionMs: i * 1000, at: i);
      await pumpEventQueue();
    }
    expect(reloads, atStart);

    Future<void> expectReload(Future<void> Function() write) async {
      final int before = reloads;
      await write();
      await pumpEventQueue();
      expect(reloads, before + 1);
    }

    await expectReload(() => video('v2'));
    await expectReload(
      () => (db.update(db.videoBooks)..where((t) => t.bookUid.equals('v2')))
          .write(const VideoBooksCompanion(title: Value<String>('renamed'))),
    );
    await expectReload(
      () => (db.update(db.videoBooks)..where((t) => t.bookUid.equals('v2')))
          .write(VideoBooksCompanion(sourceId: Value<int?>(sourceId))),
    );
    await expectReload(
      () => db
          .into(db.mediaPrivacyFlags)
          .insert(
            MediaPrivacyFlagsCompanion.insert(
              mediaKind: MediaKind.video.dbValue,
              entryKey: 'v2',
              privateAt: const Value<int?>(1),
            ),
          ),
    );
  });
}
