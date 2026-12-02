import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/storage/app_database_host_context.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

/// 第 3 批 D2-backup 复审：导出时没勾「视频」，导出副本里的视频来源被删掉；删之前必须像
/// 运行期 `deleteMediaSource` 一样把它名下的 `fushi-src://<id>/…` 改判（落 `fushi-ext:` 或
/// 受管根），否则不跟视频类目走的行（跟音乐走的 `music_videos.ref`、跟设置走的
/// `video_playback_settings.secondary_subtitle`）带着悬空的来源 id 进包：合并时按值原样插进
/// 本机、解析到本机同号的另一条来源（另一个文件夹），覆盖时解析不到。
///
/// 导入侧按契约把指向不存在来源的 `fushi-src://` 当错误，整次合并在动本机库之前失败。
void main() {
  late Directory tmp;
  late String srcSupport;
  late String srcAnime;
  late String dstDocuments;
  late String dstSupport;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_backup_rehome_');
    srcSupport = p.join(tmp.path, 'src', 'support');
    srcAnime = p.join(tmp.path, 'shared', 'anime');
    dstDocuments = p.join(tmp.path, 'dst', 'documents');
    dstSupport = p.join(tmp.path, 'dst', 'support');
    for (final String dir in <String>[srcSupport, srcAnime, dstSupport]) {
      Directory(dir).createSync(recursive: true);
    }
    BackupRestoreService.debugBackupBlobHostContext =
        (StorageRootTable roots) => DatabaseHostContext.forTests(
          resolveRoots: () async => roots,
          prefRegistry: kFushiPrefRegistry,
          legacyHints: AppDatabaseHostContexts.backupBlobLegacyHints,
        );
  });

  tearDown(() async {
    BackupRestoreService.debugBackupBlobHostContext = null;
    restoreEmptyTestStorageRoots();
    await cleanupTempDir(tmp);
  });

  String srcFile(String rel) =>
      p.joinAll(<String>[srcAnime, ...rel.split('/')]);

  /// 源设备：视频来源 1 = [srcAnime]；一条 MV 绑定与一条副字幕记录指向它下面的文件，外加
  /// [extraMvRef] 这条绑定（模拟契约违背时给）。按 [categories] 导出，返回包路径。
  Future<String> exportFromSource(
    Set<BackupCategory>? categories, {
    String? extraMvRef,
  }) async {
    registerTestStorageRoots(
      documents: p.join(tmp.path, 'src', 'documents'),
      support: srcSupport,
    );
    final FushiDatabase db = FushiDatabase.forTestingDirectory(srcSupport);
    try {
      await db.customStatement(
        'INSERT INTO media_sources '
        '(id, label, media_kind, transport, root_path, created_at) '
        "VALUES (1, 'anime', 'video', 'local', ?, 0)",
        <Object?>[srcAnime],
      );
      Future<void> insertMv(String trackUid, String ref) => db.customStatement(
        'INSERT INTO music_videos (track_uid, kind, ref, updated_at) '
        "VALUES (?, 'local', ?, 1)",
        <Object?>[trackUid, ref],
      );
      await insertMv('t-song', 'fushi-src://1/mv/song.mkv');
      if (extraMvRef != null) await insertMv('t-dangling', extraMvRef);
      await db.customStatement(
        'INSERT INTO video_playback_settings '
        '(video_uid, secondary_subtitle, secondary_subtitle_at, updated_at) '
        "VALUES ('v-ep1', 'fushi-src://1/subs/ep1.ass', 1, 1)",
      );
      final String zip = p.join(tmp.path, 'export.zip');
      await BackupService(
        db: db,
        dbDirectory: srcSupport,
        appVersion: '0.0.0-test',
      ).createBackup(zip, categories: categories);
      return zip;
    } finally {
      await db.close();
    }
  }

  /// 本机：来源 1 是**另一个**视频文件夹（同号 id 指别处）。
  Future<void> createLiveDb() async {
    registerTestStorageRoots(documents: dstDocuments, support: dstSupport);
    final FushiDatabase live = FushiDatabase.forTestingDirectory(dstSupport);
    try {
      await live.customStatement(
        'INSERT INTO media_sources '
        '(id, label, media_kind, transport, root_path, created_at) '
        "VALUES (1, 'other', 'video', 'local', ?, 0)",
        <Object?>[p.join(tmp.path, 'other_videos')],
      );
    } finally {
      await live.close();
    }
  }

  sqlite.ResultSet liveSelect(String sql) {
    final sqlite.Database db = sqlite.sqlite3.open(
      p.join(dstSupport, fushiDatabaseFileName),
      mode: sqlite.OpenMode.readOnly,
    );
    try {
      return db.select(sql);
    } finally {
      db.close();
    }
  }

  String resolvedMvRef() {
    final sqlite.ResultSet rows = liveSelect(
      "SELECT ref FROM music_videos WHERE track_uid = 't-song'",
    );
    expect(rows, hasLength(1));
    final String ref = rows.single['ref'] as String;
    expect(ref, isNot(startsWith(StoredPath.sourcePrefix)), reason: ref);
    return rootRegistry.resolve(StoredPath.parse(ref));
  }

  test('没勾视频、勾了音乐与设置导出，合并进同号来源是另一个文件夹的库：MV 绑定仍解析到原文件', () async {
    final String zip = await exportFromSource(<BackupCategory>{
      BackupCategory.music,
      BackupCategory.settings,
    });
    await createLiveDb();

    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: dstSupport,
      zipPath: zip,
    );

    expect(resolvedMvRef(), srcFile('mv/song.mkv'));
  });

  test('没勾视频、勾了音乐与设置导出，覆盖导入：MV 绑定与副字幕仍解析到原文件', () async {
    final String zip = await exportFromSource(<BackupCategory>{
      BackupCategory.music,
      BackupCategory.settings,
    });
    await createLiveDb();

    await BackupRestoreService.restoreBackup(
      dbDirectory: dstSupport,
      zipPath: zip,
    );

    expect(resolvedMvRef(), srcFile('mv/song.mkv'));
    final sqlite.ResultSet subs = liveSelect(
      'SELECT secondary_subtitle FROM video_playback_settings '
      "WHERE video_uid = 'v-ep1'",
    );
    expect(subs, hasLength(1));
    final String sub = subs.single['secondary_subtitle'] as String;
    expect(sub, isNot(startsWith(StoredPath.sourcePrefix)), reason: sub);
    expect(
      rootRegistry.resolve(StoredPath.parse(sub)),
      srcFile('subs/ep1.ass'),
    );
  });

  test('包内库里指向不存在来源的 fushi-src：合并在动本机库之前报错', () async {
    final String zip = await exportFromSource(
      null,
      extraMvRef: 'fushi-src://9/ghost.mkv',
    );
    await createLiveDb();

    await expectLater(
      BackupRestoreService.mergeRestoreBackup(
        dbDirectory: dstSupport,
        zipPath: zip,
      ),
      throwsA(isA<StateError>()),
    );
    expect(liveSelect('SELECT 1 FROM music_videos'), isEmpty);
  });
}
