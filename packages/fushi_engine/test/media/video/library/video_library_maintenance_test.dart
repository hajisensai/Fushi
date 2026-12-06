import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/library/video_library_maintenance.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart'
    show VideoShelfCoverSignals;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 架构重构 H5：视频库的封面指针维护不挂在页面上（书架读路径不写库）。指针过期而封面
/// 目录里有同名文件的行自愈；封面文件真的没了的行报给封面增强（缺封面抽帧回填本身是
/// 入库后增强队列的作业，见 `library_enrichment/video_cover_enrichment_test.dart`）。
/// 被刮削资料清理的门挡回的那一轮在清理结束后重排，不丢；播放写入不排活。
void main() {
  late Directory temp;
  late Directory coversDir;
  late FushiDatabase db;
  late VideoLibraryMaintenance maintenance;
  late List<Set<String>> reported;
  late StreamSubscription<Set<String>> signals;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('fushi-library-maint-');
    enginePaths = FixedEnginePaths(documents: temp, support: temp, temp: temp);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    maintenance = VideoLibraryMaintenance.of(db);
    reported = <Set<String>>[];
    signals = VideoShelfCoverSignals.unusableCovers(db).listen(reported.add);
  });

  tearDown(() async {
    await signals.cancel();
    VideoLibraryMaintenance.release(db);
    VideoLibraryProjection.release(db);
    await db.close();
    enginePaths = const UninstalledEnginePaths();
    temp.deleteSync(recursive: true);
  });

  Future<Directory> covers() async =>
      coversDir = (await enginePaths.videoCoversDirectory())
        ..createSync(recursive: true);

  Future<void> video(String uid, {String? cover}) async {
    final File file = File(p.join(temp.path, '$uid.mp4'))
      ..writeAsBytesSync(<int>[0]);
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: uid,
        title: uid,
        videoPath: rootRegistry.toStored(file.path),
        coverPath: Value<StoredPath?>(rootRegistry.toStoredNullable(cover)),
      ),
    );
  }

  Future<String?> coverOf(String uid) async => rootRegistry.resolveNullable(
    (await db.getVideoBookByBookUid(uid))?.coverPath,
  );

  /// 等读缓存把写入带到、维护把排进来的轮次跑完。
  Future<void> settle() async {
    for (int i = 0; i < 20; i++) {
      await VideoLibraryProjection.of(db).current();
      await maintenance.idle;
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  test('启动整库一轮：过期指针自愈到封面目录里的同名文件，丢了文件的报给封面增强', () async {
    await covers();
    File(p.join(coversDir.path, 'heal.jpg')).writeAsBytesSync(<int>[1]);
    // 数据根迁移前存下的旧绝对路径，文件已经不在原处。
    await video(
      'heal',
      cover: p.join(temp.path, 'old_root', 'video_covers', 'heal.jpg'),
    );
    // 封面目录内、文件没了。
    await video('lost', cover: p.join(coversDir.path, 'lost.jpg'));
    // 封面还在。
    final String fine = p.join(coversDir.path, 'fine.jpg');
    File(fine).writeAsBytesSync(<int>[2]);
    await video('fine', cover: fine);

    maintenance.start();
    await settle();

    expect(await coverOf('heal'), p.join(coversDir.path, 'heal.jpg'));
    expect(await coverOf('fine'), fine);
    expect(await coverOf('lost'), p.join(coversDir.path, 'lost.jpg'));
    expect(reported.expand((Set<String> s) => s).toSet(), <String>{'lost'});
  });

  test('启动之后写进库的过期指针由数据触发自愈', () async {
    await covers();
    maintenance.start();
    await settle();

    File(p.join(coversDir.path, 'late.jpg')).writeAsBytesSync(<int>[1]);
    await video(
      'late',
      cover: p.join(temp.path, 'old_root', 'video_covers', 'late.jpg'),
    );
    await settle();
    expect(await coverOf('late'), p.join(coversDir.path, 'late.jpg'));
  });

  test('刮削资料清理持门期间挡回的一轮，清理结束后重排', () async {
    await covers();
    File(p.join(coversDir.path, 'heal.jpg')).writeAsBytesSync(<int>[1]);
    await video(
      'heal',
      cover: p.join(temp.path, 'old_root', 'video_covers', 'heal.jpg'),
    );
    final VideoScrapeOperationLease cleanup =
        VideoScrapeOperationGate.tryEnterMaintenance()!;
    maintenance.start();
    // 门被占着时这一轮挂起等清理结束（idle 不会完成），只等一会儿看它没写。
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      await coverOf('heal'),
      p.join(temp.path, 'old_root', 'video_covers', 'heal.jpg'),
    );

    cleanup.release();
    await settle();
    expect(await coverOf('heal'), p.join(coversDir.path, 'heal.jpg'));
  });

  test('断点 / 播放时刻 / 看完写入不排活；换了封面指针才查', () async {
    await covers();
    final String fine = p.join(coversDir.path, 'a.jpg');
    File(fine).writeAsBytesSync(<int>[1]);
    await video('a', cover: fine);
    await video('nocover');
    maintenance.start();
    await settle();
    final int passesAfterStart = maintenance.passCount;

    final VideoProgressStore progress = VideoProgressStore.of(db);
    for (int i = 1; i <= 5; i++) {
      await progress.putPosition(
        const VideoProgressKey('a'),
        positionMs: i * 1000,
        at: i,
      );
      await progress.putPosition(
        const VideoProgressKey('nocover'),
        positionMs: i * 1000,
        at: i,
      );
      await settle();
    }
    await progress.markCompleted('a', at: 10);
    await settle();
    expect(maintenance.passCount, passesAfterStart);

    final String other = p.join(coversDir.path, 'a2.jpg');
    File(other).writeAsBytesSync(<int>[2]);
    await db.updateVideoBookCover('a', rootRegistry.toStored(other));
    await settle();
    expect(maintenance.passCount, passesAfterStart + 1);
    expect(reported, isEmpty);
  });
}
