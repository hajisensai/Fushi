import 'dart:io';

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:path/path.dart' as p;

import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

/// 第 3 批 H1：视频进度在 `video_progress`，视频库经视图 `video_book_entries` 读。
///
/// - 导出时勾「视频」不勾「进度」，导出副本整表清空 `video_progress`；视图若内连接
///   进度表，覆盖还原后视频库一行都查不到（v182 的进度在行上，不勾进度不会让行消失）。
///   视图左连接：视频照常可见、进度为零。
/// - 逐条选视频导出时，被剪掉的视频连同它的进度行一起剪，包里不留没有视频的进度。
void main() {
  late Directory src;
  late Directory dst;

  setUp(() async {
    src = await Directory.systemTemp.createTemp('bk_vp_src_');
    dst = await Directory.systemTemp.createTemp('bk_vp_dst_');
  });
  tearDown(() async {
    restoreEmptyTestStorageRoots();
    for (final Directory d in <Directory>[src, dst]) {
      try {
        if (d.existsSync()) await cleanupTempDir(d);
      } on PathNotFoundException {
        // Windows 递归清理可能与已删的临时路径竞争。
      }
    }
  });

  Future<({BackupService service, FushiDatabase db})> buildSource() async {
    final String dbDir = p.join(src.path, 'db');
    final String videos = p.join(src.path, 'external_videos');
    Directory(dbDir).createSync(recursive: true);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final VideoProgressStore store = VideoProgressStore.of(db);
    for (final String name in <String>['film', 'other']) {
      final String path = p.join(videos, '$name.mp4');
      File(path)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(name);
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/$name',
          title: name,
          videoPath: rootRegistry.toStored(path),
        ),
      );
      await store.putPosition(
        VideoProgressKey('video/$name'),
        positionMs: 60000,
        at: 1000,
      );
    }
    final BackupService service = BackupService(
      db: db,
      dbDirectory: dbDir,
      appVersion: '1.0.0',
    );
    return (service: service, db: db);
  }

  Future<FushiDatabase> restore(String zip) async {
    final String dstDbDir = p.join(dst.path, 'db');
    Directory(dstDbDir).createSync(recursive: true);
    // 随包视频落到本机 <documents>/videos（备份按存储区域派生落点）。
    registerTestStorageRoots(documents: dst.path, support: dstDbDir);
    await BackupRestoreService.restoreBackup(
      dbDirectory: dstDbDir,
      zipPath: zip,
    );
    final FushiDatabase restored = FushiDatabase.forTestingDirectory(dstDbDir);
    addTearDown(restored.close);
    return restored;
  }

  Future<List<String>> progressUids(FushiDatabase db) async => <String>[
    for (final QueryRow r
        in await db
            .customSelect(
              'SELECT video_uid FROM video_progress ORDER BY video_uid',
            )
            .get())
      r.read<String>('video_uid'),
  ];

  test('勾视频不勾进度：还原后视频行可见、进度为零', () async {
    final built = await buildSource();
    final String zip = p.join(src.path, 'videos_only.zip');
    await built.service.createBackup(
      zip,
      categories: <BackupCategory>{BackupCategory.videos},
    );
    await built.db.close();

    final FushiDatabase restored = await restore(zip);

    expect(await progressUids(restored), isEmpty);
    final List<VideoBookRow> all = await restored.allVideoBooks();
    expect(all.map((VideoBookRow r) => r.bookUid).toSet(), <String>{
      'video/film',
      'video/other',
    });
    final VideoBookRow film = (await restored.getVideoBookByBookUid(
      'video/film',
    ))!;
    expect(film.lastPositionMs, 0);
    expect(film.lastPlayedAt, isNull);
    expect(film.completedAt, isNull);
  });

  test('逐条选视频导出：被剪掉的视频连同进度行一起剪', () async {
    final built = await buildSource();
    final String zip = p.join(src.path, 'film_only.zip');
    await built.service.createBackup(
      zip,
      categories: <BackupCategory>{
        BackupCategory.videos,
        BackupCategory.progress,
      },
      videoKeys: <String>{'video/film'},
    );
    await built.db.close();

    final FushiDatabase restored = await restore(zip);

    expect(await progressUids(restored), <String>['video/film']);
    final VideoBookRow film = (await restored.getVideoBookByBookUid(
      'video/film',
    ))!;
    expect(film.lastPositionMs, 60000);
    expect(film.lastPlayedAt, 1000);
    expect(
      await restored
          .customSelect(
            'SELECT 1 FROM video_books WHERE book_uid = ?',
            variables: <Variable<Object>>[Variable<String>('video/other')],
          )
          .get(),
      isEmpty,
    );
  });
}
