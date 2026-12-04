import 'dart:io';

import 'package:drift/drift.dart' show QueryRow, Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

/// BUG-1575：合并/覆盖导入后 `srt_books` 的四列路径必须解析到本机根。
///
/// 第 3 批 D2-backup 起库里存逻辑路径：源设备上 `<documents>/audiobooks/…` 的值是
/// `fushi-root://documents/audiobooks/…`，有声书树落回本机同一区域，换设备不改写就解析到
/// 本机。用例按两台设备各自登记受管根（导出时源设备的、导入时本机的）。
///
/// 真实故障：用户把互联下载来的 6 本 SRT 有声书经 hibiki → fushi 改名迁移
/// （`MigrationImporter` → `BackupRestoreService.mergeRestoreBackup`）带过来，合并引擎
/// 逐列原样 INSERT `srt_books`，而 `_rebaseContentPaths` 只遍历 `epub_books` /
/// `audiobooks` → srt 行带着**旧数据根**进了新库 = 有字幕没声音（cue 存在
/// `audio_cues`，不带路径）。
void main() {
  late Directory src;
  late Directory dst;

  setUp(() async {
    src = await Directory.systemTemp.createTemp('srtrb_src_');
    dst = await Directory.systemTemp.createTemp('srtrb_dst_');
  });
  tearDown(() async {
    restoreEmptyTestStorageRoots();
    for (final Directory d in <Directory>[src, dst]) {
      if (d.existsSync()) await cleanupTempDir(d);
    }
  });

  Future<void> writeFile(String path, String content) async {
    final File f = File(path);
    f.parent.createSync(recursive: true);
    await f.writeAsString(content);
  }

  /// 造一台「源设备」：audiobooks 根下一本 srt 有声书（音频 + 字幕 + 封面）。
  /// 返回导出好的 zip 路径。
  Future<String> buildSourceBackup({
    required String srcAudio,
    String? audioPathsJsonOverride,
  }) async {
    final String srcDbDir = p.join(src.path, 'db');
    Directory(srcDbDir).createSync(recursive: true);
    registerTestStorageRoots(documents: src.path, support: srcDbDir);
    await writeFile(p.join(srcAudio, 'u1', '01.mp3'), 'MP3-1');
    await writeFile(p.join(srcAudio, 'u1', '02.mp3'), 'MP3-2');
    await writeFile(p.join(srcAudio, 'u1', 'sub.srt'), 'SRT');
    await writeFile(p.join(srcAudio, 'u1', 'cover.jpg'), 'COVER');

    final FushiDatabase srcDb = FushiDatabase.forTestingDirectory(srcDbDir);
    await srcDb.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: 'srtbook_1',
        title: 'Audio Book',
        audioRoot: Value(rootRegistry.toStored(p.join(srcAudio, 'u1'))),
        audioPathsJson: Value<List<StoredPath>?>(
          rootRegistry.toStoredAll(<String>[
            p.join(srcAudio, 'u1', '01.mp3'),
            p.join(srcAudio, 'u1', '02.mp3'),
          ]),
        ),
        srtPath: rootRegistry.toStored(p.join(srcAudio, 'u1', 'sub.srt')),
        coverPath: Value(
          rootRegistry.toStored(p.join(srcAudio, 'u1', 'cover.jpg')),
        ),
        importedAt: 0,
      ),
    );
    if (audioPathsJsonOverride != null) {
      // 坏值只可能来自升级前的存量（写入边界拒收解不开的 JSON），所以绕过边界直接写库。
      await srcDb.customStatement(
        'UPDATE srt_books SET audio_paths_json = ? WHERE uid = ?',
        <Object?>[audioPathsJsonOverride, 'srtbook_1'],
      );
    }
    final String zipPath = p.join(src.path, 'backup.zip');
    final BackupMeta meta = await BackupService(
      db: srcDb,
      dbDirectory: srcDbDir,
      appVersion: '2.0.0',
    ).createBackup(zipPath);
    await srcDb.close();
    expect(meta.audiobooksRoot, isNull, reason: '格式 2 的清单不记内容根');
    // 换到「本机」：导入与断言按本机登记的根。
    registerTestStorageRoots(
      documents: dst.path,
      support: p.join(dst.path, 'db'),
    );
    return zipPath;
  }

  test(
    'merge import rebases all four srt_books path columns onto this device',
    () async {
      final String srcAudio = p.join(src.path, 'audiobooks');
      final String zipPath = await buildSourceBackup(srcAudio: srcAudio);

      final String dstDbDir = p.join(dst.path, 'db');
      final String dstAudio = p.join(dst.path, 'audiobooks');
      Directory(dstDbDir).createSync(recursive: true);

      await BackupRestoreService.mergeRestoreBackup(
        dbDirectory: dstDbDir,
        zipPath: zipPath,
      );

      final FushiDatabase dstDb = FushiDatabase.forTestingDirectory(dstDbDir);
      try {
        final SrtBookRow? row = await dstDb.getSrtBookByUid('srtbook_1');
        expect(row, isNotNull);
        expect(
          rootRegistry.resolveNullable(row!.audioRoot),
          p.join(dstAudio, 'u1'),
        );
        expect(
          rootRegistry.resolveNullable(row.srtPath),
          p.join(dstAudio, 'u1', 'sub.srt'),
        );
        expect(
          rootRegistry.resolveNullable(row.coverPath),
          p.join(dstAudio, 'u1', 'cover.jpg'),
        );
        expect(rootRegistry.localPathsOrEmpty(row.audioPathsJson!), <String>[
          p.join(dstAudio, 'u1', '01.mp3'),
          p.join(dstAudio, 'u1', '02.mp3'),
        ]);
        // 文件也真的落在新根下：rebase 后的路径必须解析得开，否则书架照样断链。
        expect(
          File(rootRegistry.localPathOrEmpty(row.srtPath)).existsSync(),
          isTrue,
        );
        expect(
          File(
            rootRegistry.localPathsOrEmpty(row.audioPathsJson!)[0],
          ).existsSync(),
          isTrue,
        );
      } finally {
        await dstDb.close();
      }
    },
  );

  test('overwrite restore rebases srt_books too', () async {
    final String srcAudio = p.join(src.path, 'audiobooks');
    final String zipPath = await buildSourceBackup(srcAudio: srcAudio);

    final String dstDbDir = p.join(dst.path, 'db');
    final String dstAudio = p.join(dst.path, 'audiobooks');
    Directory(dstDbDir).createSync(recursive: true);

    await BackupRestoreService.restoreBackup(
      dbDirectory: dstDbDir,
      zipPath: zipPath,
    );

    final FushiDatabase dstDb = FushiDatabase.forTestingDirectory(dstDbDir);
    try {
      final SrtBookRow? row = await dstDb.getSrtBookByUid('srtbook_1');
      expect(
        rootRegistry.resolveNullable(row!.srtPath),
        p.join(dstAudio, 'u1', 'sub.srt'),
      );
      expect(
        rootRegistry.resolveNullable(row.audioRoot),
        p.join(dstAudio, 'u1'),
      );
      expect(
        rootRegistry.resolveNullable(row.coverPath),
        p.join(dstAudio, 'u1', 'cover.jpg'),
      );
      expect(rootRegistry.localPathsOrEmpty(row.audioPathsJson!), <String>[
        p.join(dstAudio, 'u1', '01.mp3'),
        p.join(dstAudio, 'u1', '02.mp3'),
      ]);
    } finally {
      await dstDb.close();
    }
  });

  test('malformed audio_paths_json is kept verbatim and does not abort the '
      'import (the other three columns still rebase)', () async {
    final String srcAudio = p.join(src.path, 'audiobooks');
    final String zipPath = await buildSourceBackup(
      srcAudio: srcAudio,
      audioPathsJsonOverride: '{not json at all',
    );

    final String dstDbDir = p.join(dst.path, 'db');
    final String dstAudio = p.join(dst.path, 'audiobooks');
    Directory(dstDbDir).createSync(recursive: true);

    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: dstDbDir,
      zipPath: zipPath,
    );

    final FushiDatabase dstDb = FushiDatabase.forTestingDirectory(dstDbDir);
    try {
      final SrtBookRow? row = await dstDb.getSrtBookByUid('srtbook_1');
      expect(row, isNotNull, reason: '坏 JSON 不得让整次导入失败');
      expect(row!.audioPathsJson, isNull, reason: '整值解不开：模型读成「没有」');
      expect(
        await dstDb
            .customSelect(
              'SELECT audio_paths_json AS v FROM srt_books WHERE uid = ?',
              variables: <Variable<Object>>[
                const Variable<String>('srtbook_1'),
              ],
            )
            .map((QueryRow r) => r.read<String>('v'))
            .getSingle(),
        '{not json at all',
        reason: '坏值原样保留',
      );
      expect(
        rootRegistry.resolveNullable(row.srtPath),
        p.join(dstAudio, 'u1', 'sub.srt'),
      );
      expect(
        rootRegistry.resolveNullable(row.coverPath),
        p.join(dstAudio, 'u1', 'cover.jpg'),
      );
    } finally {
      await dstDb.close();
    }
  });
}
