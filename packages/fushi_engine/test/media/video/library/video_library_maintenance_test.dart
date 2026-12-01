import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/library/cover_backfill_ledger.dart';
import 'package:fushi_engine/media/video/library/video_library_maintenance.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 架构重构 H5：视频库后台维护不挂在页面上。缺封面的本地行无论由谁写进库
/// （入库、刮削清理置空封面……）都由维护服务按数据补上；被刮削资料清理的门挡回的
/// 那一轮在清理结束后重排，不丢。
void main() {
  late Directory temp;
  late FushiDatabase db;
  late VideoLibraryMaintenance maintenance;
  late List<String> extracted;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('fushi-library-maint-');
    enginePaths = FixedEnginePaths(documents: temp, support: temp, temp: temp);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    extracted = <String>[];
    CoverBackfillLedger.instance.clearAll();
    maintenance = VideoLibraryMaintenance.of(db)
      ..extractCover =
          ({required String videoPath, required String bookUid}) async {
            extracted.add(bookUid);
            final Directory covers = Directory(p.join(temp.path, 'covers'))
              ..createSync(recursive: true);
            final File cover = File(p.join(covers.path, '$bookUid.jpg'))
              ..writeAsBytesSync(<int>[1]);
            return cover.path;
          };
  });

  tearDown(() async {
    VideoLibraryMaintenance.release(db);
    VideoLibraryProjection.release(db);
    await db.close();
    enginePaths = const UninstalledEnginePaths();
    temp.deleteSync(recursive: true);
  });

  Future<String> localVideo(String uid) async {
    final File file = File(p.join(temp.path, '$uid.mp4'))
      ..writeAsBytesSync(<int>[0]);
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: uid,
        title: uid,
        videoPath: file.path,
      ),
    );
    return file.path;
  }

  /// 等读缓存把写入带到、维护把排进来的轮次跑完。
  Future<void> settle() async {
    for (int i = 0; i < 20; i++) {
      await VideoLibraryProjection.of(db).current();
      await maintenance.idle;
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  test('启动整库补一轮；之后新入库的缺封面行由数据触发补上', () async {
    await localVideo('a');
    maintenance.start();
    await settle();
    expect(extracted, <String>['a']);
    expect((await db.getVideoBookByBookUid('a'))!.coverPath, isNotNull);

    await localVideo('b');
    await settle();
    expect(extracted, <String>['a', 'b']);
    expect((await db.getVideoBookByBookUid('b'))!.coverPath, isNotNull);

    // 封面被置空（刮削清理等任意写入方）→ 重新补。
    await db.customStatement(
      "UPDATE video_books SET cover_path = NULL WHERE book_uid = 'a'",
    );
    await settle();
    expect(extracted, <String>['a', 'b', 'a']);
  });

  test('刮削资料清理持门期间挡回的一轮，清理结束后重排', () async {
    final VideoScrapeOperationLease cleanup =
        VideoScrapeOperationGate.tryEnterMaintenance()!;
    await localVideo('a');
    maintenance.start();
    // 门被占着时这一轮挂起等清理结束（idle 不会完成），只等一会儿看它没抽帧。
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(extracted, isEmpty);

    cleanup.release();
    await settle();
    expect(extracted, <String>['a']);
  });

  test('已有可用封面、流 URL 行都不抽帧', () async {
    final File cover = File(p.join(temp.path, 'has.jpg'))
      ..writeAsBytesSync(<int>[1]);
    final File video = File(p.join(temp.path, 'has.mp4'))
      ..writeAsBytesSync(<int>[0]);
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'has',
        title: 'has',
        videoPath: video.path,
        coverPath: Value<String?>(cover.path),
      ),
    );
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'stream',
        title: 'stream',
        videoPath: 'https://example.invalid/stream.m3u8',
      ),
    );
    maintenance.start();
    await settle();
    expect(extracted, isEmpty);
  });
}
