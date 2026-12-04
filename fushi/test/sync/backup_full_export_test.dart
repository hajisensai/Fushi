import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

/// Full-data backup: export packs the fushi_books + audiobooks trees and the
/// db; import (on a DIFFERENT set of roots) restores the files and the books
/// resolve on the new device. (Task 4 + 5.)
///
/// 第 3 批 D2-backup 起库里的路径列存逻辑路径：源设备 documents 下的值是
/// `fushi-root://documents/…`，树落回本机同一区域，换设备不改写就解析到本机。用例按两台
/// 设备各自登记受管根（导出时源设备的、导入时本机的）。
void main() {
  late Directory src; // source "device" app layout
  late Directory dst; // destination "device" app layout

  setUp(() async {
    src = await Directory.systemTemp.createTemp('bk_src_');
    dst = await Directory.systemTemp.createTemp('bk_dst_');
  });
  tearDown(() async {
    restoreEmptyTestStorageRoots();
    for (final d in [src, dst]) {
      if (d.existsSync()) await cleanupTempDir(d);
    }
  });

  Future<void> writeFile(String path, String content) async {
    final f = File(path);
    f.parent.createSync(recursive: true);
    await f.writeAsString(content);
  }

  test(
    'export includes trees + meta roots; import restores files and rebases',
    () async {
      // ── SOURCE device layout ───────────────────────────────────────────────
      final String srcDbDir = p.join(src.path, 'db');
      final String srcBooks = p.join(src.path, 'fushi_books');
      final String srcAudio = p.join(src.path, 'audiobooks');
      Directory(srcDbDir).createSync(recursive: true);
      registerTestStorageRoots(documents: src.path, support: srcDbDir);

      // One book on disk + DB row pointing at source-absolute paths.
      await writeFile(p.join(srcBooks, 'Bk', 'original.epub'), 'EPUB-BYTES');
      await writeFile(p.join(srcBooks, 'Bk', 'item', 'ch1.xhtml'), '<p>hi</p>');
      await writeFile(p.join(srcBooks, 'Bk', 'cover.jpg'), 'COVER');
      // One audiobook on disk + DB row.
      await writeFile(p.join(srcAudio, 'h', 'a.mp3'), 'MP3');
      await writeFile(p.join(srcAudio, 'h', 'align.srt'), 'SRT');

      final srcDb = FushiDatabase.forTestingDirectory(srcDbDir);
      await srcDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'Bk',
          title: 'Bk',
          epubPath: p.join(srcBooks, 'Bk', 'original.epub'),
          extractDir: rootRegistry.toStored(p.join(srcBooks, 'Bk')),
          chapterCount: 1,
          chaptersJson: '["c"]',
          importedAt: 0,
          coverPath: Value(p.join(srcBooks, 'Bk', 'cover.jpg')),
        ),
      );
      await srcDb.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: 'Bk',
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(
            p.join(srcAudio, 'h', 'align.srt'),
          ),
          audioRoot: Value(rootRegistry.toStored(p.join(srcAudio, 'h'))),
          // 路径列表列存逻辑路径文本的 JSON 数组（与写入边界一致）。
          audioPathsJson: Value<List<StoredPath>?>(
            rootRegistry.toStoredAll(<String>[
              rootRegistry.toStored(p.join(srcAudio, 'h', 'a.mp3')).encode(),
            ]),
          ),
        ),
      );

      // ── Export ─────────────────────────────────────────────────────────────
      final service = BackupService(
        db: srcDb,
        dbDirectory: srcDbDir,
        appVersion: '1.0.0',
      );
      final String zipPath = p.join(src.path, 'backup.zip');
      final meta = await service.createBackup(zipPath);
      await srcDb.close();

      // 格式 2 的清单不记源设备根（库里是逻辑路径）；zip 照样带着两棵树。
      expect(meta.formatVersion, kBackupFormatVersion);
      expect(meta.booksRoot, isNull);
      expect(meta.audiobooksRoot, isNull);
      final input = InputFileStream(zipPath);
      final archive = ZipDecoder().decodeBuffer(input);
      expect(archive.findFile('fushi_books/Bk/original.epub'), isNotNull);
      expect(archive.findFile('fushi_books/Bk/cover.jpg'), isNotNull);
      expect(archive.findFile('audiobooks/h/a.mp3'), isNotNull);
      expect(archive.findFile('audiobooks/h/align.srt'), isNotNull);
      await input.close();

      // ── Import onto the DESTINATION device (different roots, fresh install) ──
      final String dstDbDir = p.join(dst.path, 'db');
      final String dstBooks = p.join(dst.path, 'fushi_books');
      final String dstAudio = p.join(dst.path, 'audiobooks');
      Directory(dstDbDir).createSync(recursive: true);
      registerTestStorageRoots(documents: dst.path, support: dstDbDir);

      await BackupRestoreService.restoreBackup(
        dbDirectory: dstDbDir,
        zipPath: zipPath,
      );

      // Files landed under the destination roots.
      expect(
        File(p.join(dstBooks, 'Bk', 'original.epub')).existsSync(),
        isTrue,
      );
      expect(File(p.join(dstBooks, 'Bk', 'cover.jpg')).existsSync(), isTrue);
      expect(File(p.join(dstAudio, 'h', 'a.mp3')).existsSync(), isTrue);
      expect(File(p.join(dstAudio, 'h', 'align.srt')).existsSync(), isTrue);

      // DB paths resolve onto the destination roots AND exist on disk.
      final dstDb = FushiDatabase.forTestingDirectory(dstDbDir);
      try {
        final book = await dstDb.getEpubBook('Bk');
        final String? extractDir = rootRegistry.resolveNullable(
          book!.extractDir,
        );
        expect(extractDir, p.join(dstBooks, 'Bk'));
        expect(
          File(p.join(extractDir!, 'original.epub')).existsSync(),
          isTrue,
          reason: '打开书只认 extract_dir：它在新设备上必须解析到落地的书目录',
        );

        final ab = await dstDb.getAudiobookByBookKey('Bk');
        expect(
          rootRegistry.resolveNullable(ab!.audioRoot),
          p.join(dstAudio, 'h'),
        );
        expect(
          rootRegistry.resolveNullable(ab.alignmentPath),
          p.join(dstAudio, 'h', 'align.srt'),
        );
        final List<dynamic> audioPaths = rootRegistry.localPathsOrEmpty(
          ab.audioPathsJson!,
        );
        // 仓库读口已按本机根换算成本机路径。
        expect(audioPaths, <String>[p.join(dstAudio, 'h', 'a.mp3')]);
      } finally {
        await dstDb.close();
      }
    },
  );

  test('atomic tree restore leaves the existing tree intact when the backup '
      'carries no files under that prefix', () async {
    // A db-only backup (no roots) must NOT wipe the destination's books tree.
    final String srcDbDir = p.join(src.path, 'db');
    Directory(srcDbDir).createSync(recursive: true);
    registerTestStorageRoots(documents: src.path, support: srcDbDir);
    final srcDb = FushiDatabase.forTestingDirectory(srcDbDir);
    final zipPath = p.join(src.path, 'dbonly.zip');
    await BackupService(
      db: srcDb,
      dbDirectory: srcDbDir,
      appVersion: '1.0.0',
    ).createBackup(zipPath);
    await srcDb.close();

    final String dstDbDir = p.join(dst.path, 'db');
    final String dstBooks = p.join(dst.path, 'fushi_books');
    Directory(dstDbDir).createSync(recursive: true);
    registerTestStorageRoots(documents: dst.path, support: dstDbDir);
    await writeFile(p.join(dstBooks, 'Existing', 'keep.epub'), 'KEEP');

    await BackupRestoreService.restoreBackup(
      dbDirectory: dstDbDir,
      zipPath: zipPath,
    );

    expect(
      File(p.join(dstBooks, 'Existing', 'keep.epub')).existsSync(),
      isTrue,
      reason: 'empty-prefix backup must not delete the existing tree',
    );
  });

  test('import clears stale .import-old/.import-tmp leftovers from a prior '
      'crashed import (W1)', () async {
    // Make a real full backup with one book.
    final String srcDbDir = p.join(src.path, 'db');
    final String srcBooks = p.join(src.path, 'fushi_books');
    Directory(srcDbDir).createSync(recursive: true);
    registerTestStorageRoots(documents: src.path, support: srcDbDir);
    await writeFile(p.join(srcBooks, 'Bk', 'original.epub'), 'EPUB');
    final srcDb = FushiDatabase.forTestingDirectory(srcDbDir);
    await srcDb.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'Bk',
        title: 'Bk',
        epubPath: p.join(srcBooks, 'Bk', 'original.epub'),
        extractDir: rootRegistry.toStored(p.join(srcBooks, 'Bk')),
        chapterCount: 1,
        chaptersJson: '["c"]',
        importedAt: 0,
      ),
    );
    final zipPath = p.join(src.path, 'backup.zip');
    await BackupService(
      db: srcDb,
      dbDirectory: srcDbDir,
      appVersion: '1.0.0',
    ).createBackup(zipPath);
    await srcDb.close();

    // Destination has stale leftovers from a previously-crashed import.
    final String dstDbDir = p.join(dst.path, 'db');
    final String dstBooks = p.join(dst.path, 'fushi_books');
    Directory(dstDbDir).createSync(recursive: true);
    registerTestStorageRoots(documents: dst.path, support: dstDbDir);
    await writeFile(
      '$dstBooks.import-old${Platform.pathSeparator}junk.txt',
      'x',
    );
    await writeFile(
      '$dstBooks.import-tmp${Platform.pathSeparator}junk.txt',
      'x',
    );

    await BackupRestoreService.restoreBackup(
      dbDirectory: dstDbDir,
      zipPath: zipPath,
    );

    // Book restored; both stale leftover dirs are gone.
    expect(File(p.join(dstBooks, 'Bk', 'original.epub')).existsSync(), isTrue);
    expect(Directory('$dstBooks.import-old').existsSync(), isFalse);
    expect(Directory('$dstBooks.import-tmp').existsSync(), isFalse);
  });
}
