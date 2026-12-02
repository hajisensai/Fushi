import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

String _b64(String s) => base64Encode(utf8.encode(s));

Future<Directory> _tempDir(String prefix) =>
    Directory.systemTemp.createTemp(prefix);

void main() {
  tearDown(restoreEmptyTestStorageRoots);

  test(
    'import preserves this device sync config, takes content from backup',
    () async {
      // ── This device: a configured WebDAV account + behavior flag + cache ──
      final currentDir = await _tempDir('fushi_cur_');
      addTearDown(() => cleanupTempDir(currentDir));
      final curDb = FushiDatabase.forTestingDirectory(currentDir.path);
      final curRepo = SyncRepository(curDb);
      await curRepo.setBackendType(SyncBackendType.webDav);
      await curRepo.setWebDavUrl('https://local.example/dav');
      await curRepo.setWebDavPassword('localpw'); // base64-stored secret
      await curRepo.setAutoSyncEnabled(true); // behavior flag (local)
      await curRepo.setRootFolderId(
        SyncChannelScope.forBackendType(SyncBackendType.webDav),
        'local-root',
      ); // folder cache (local)
      await curDb.close();

      // ── A backup from ANOTHER device with different config + a book ──
      final srcDir = await _tempDir('fushi_src_');
      addTearDown(() => cleanupTempDir(srcDir));
      final srcDb = FushiDatabase.forTestingDirectory(srcDir.path);
      final srcRepo = SyncRepository(srcDb);
      await srcRepo.setBackendType(SyncBackendType.ftp);
      await srcRepo.setWebDavUrl('https://backup.example/dav');
      await srcRepo.setWebDavPassword('backuppw');
      await srcRepo.setAutoSyncEnabled(false); // backup's behavior flag
      await srcRepo.setRootFolderId(
        SyncChannelScope.forBackendType(SyncBackendType.webDav),
        'backup-root',
      );
      await srcDb.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'かがみの孤城',
          title: 'かがみの孤城',
          epubPath: '/fake/kagami.epub',
          extractDir: rootRegistry.toStored('/fake/extract'),
          chapterCount: 12,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      final zipDir = await _tempDir('fushi_zip_');
      addTearDown(() => cleanupTempDir(zipDir));
      final zipPath = '${zipDir.path}/backup.zip';
      await BackupService(
        db: srcDb,
        dbDirectory: srcDir.path,
        appVersion: '2.0.0',
      ).createBackup(zipPath); // strips secrets from the copy
      await srcDb.close();

      // ── Import the backup into this device (DB already closed) ──
      await BackupRestoreService.restoreBackup(
        dbDirectory: currentDir.path,
        zipPath: zipPath,
      );

      final afterDb = FushiDatabase.forTestingDirectory(currentDir.path);
      addTearDown(afterDb.close);
      final afterRepo = SyncRepository(afterDb);

      // Device-local config preserved (NOT the backup's):
      expect(await afterRepo.getBackendType(), SyncBackendType.webDav);
      expect(await afterRepo.getWebDavUrl(), 'https://local.example/dav');
      expect(await afterRepo.getWebDavPassword(), 'localpw'); // secret survived

      // Behavior flag + content come FROM the backup:
      expect(await afterRepo.isAutoSyncEnabled(), isFalse);
      final books = await afterDb.getAllEpubBooks();
      expect(books, hasLength(1));
      expect(books.single.title, 'かがみの孤城');

      // Folder cache cleared (stale, belonged to backup account) → rebuild later:
      expect(await afterDb.getPref('sync_root_folder_id__webDav'), isNull);

      // Sidecar + pre-restore copy cleaned up (no disk leak):
      expect(
        File('${currentDir.path}/fushi.db.sync-preserve.json').existsSync(),
        isFalse,
      );
      expect(
        File('${currentDir.path}/fushi.db.pre-restore.bak').existsSync(),
        isFalse,
      );
    },
  );

  test(
    'recoverPendingRestore re-applies a leftover sidecar then clears it',
    () async {
      final dir = await _tempDir('fushi_recover_');
      addTearDown(() => cleanupTempDir(dir));

      // Simulate a DB whose sync config was wiped by a crashed import.
      final db = FushiDatabase.forTestingDirectory(dir.path);
      await SyncRepository(db).setRootFolderId(
        SyncChannelScope.forBackendType(SyncBackendType.webDav),
        'stale-root',
      );
      await db.close();

      // Sidecar left behind by the crashed import (raw stored values).
      await File('${dir.path}/fushi.db.sync-preserve.json').writeAsString(
        jsonEncode(<String, String>{
          'sync_backend_type': 'dropbox',
          'sync_webdav_password': _b64('recovered'),
        }),
      );

      await BackupRestoreService.recoverPendingRestore(dir.path);

      final db2 = FushiDatabase.forTestingDirectory(dir.path);
      addTearDown(db2.close);
      final repo = SyncRepository(db2);
      expect(await repo.getBackendType(), SyncBackendType.dropbox);
      expect(await repo.getWebDavPassword(), 'recovered');
      expect(
        await db2.getPref('sync_root_folder_id__webDav'),
        isNull,
      ); // cleared
      expect(
        File('${dir.path}/fushi.db.sync-preserve.json').existsSync(),
        isFalse,
      );
    },
  );

  test('BUG-454: overwrite import of a backup WITHOUT dictionaries keeps this '
      "device's dictionaries (rows + resource files)", () async {
    // ── This device: an imported dictionary (metadata row + history + a
    //    resource file on disk) ──
    final currentDir = await _tempDir('fushi_cur_dict_');
    addTearDown(() => cleanupTempDir(currentDir));
    final dictResDirDocs = await _tempDir('fushi_dictres_');
    addTearDown(() => cleanupTempDir(dictResDirDocs));
    final dictResDir = Directory('${dictResDirDocs.path}/dictionaryResources')
      ..createSync();

    final curDb = FushiDatabase.forTestingDirectory(currentDir.path);
    await curDb.upsertDictionaryMeta(
      DictionaryMetadataCompanion.insert(
        name: '大辞泉',
        formatKey: 'yomitan',
        order: 0,
      ),
    );
    await curDb.replaceAllDictionaryHistory(<DictionaryHistoryCompanion>[
      DictionaryHistoryCompanion.insert(position: 0, resultJson: '{"x":1}'),
    ]);
    await curDb.close();
    // A resource file the dictionary engine would query.
    final Directory dictFolder = Directory('${dictResDir.path}/大辞泉')
      ..createSync(recursive: true);
    final File dictFile = File('${dictFolder.path}/index.json')
      ..writeAsStringSync('{"local":true}');

    // ── A backup from another device, exported WITHOUT the dictionary
    //    category (no dictionaryResources/ files, dictionary rows stripped) ──
    final srcDir = await _tempDir('fushi_src_nodict_');
    addTearDown(() => cleanupTempDir(srcDir));
    final srcDictResDirDocs = await _tempDir('fushi_src_dictres_');
    addTearDown(() => cleanupTempDir(srcDictResDirDocs));
    final srcDictResDir = Directory(
      '${srcDictResDirDocs.path}/dictionaryResources',
    )..createSync();
    final srcDb = FushiDatabase.forTestingDirectory(srcDir.path);
    // Source HAS a dictionary, but we export with categories that EXCLUDE it,
    // so the export strips its rows + packs no resource files.
    await srcDb.upsertDictionaryMeta(
      DictionaryMetadataCompanion.insert(
        name: 'source-dict',
        formatKey: 'yomitan',
        order: 0,
      ),
    );
    await srcDb.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'book-from-backup',
        title: 'book-from-backup',
        epubPath: '/fake/b.epub',
        extractDir: rootRegistry.toStored('/fake/extract'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    final zipDir = await _tempDir('fushi_zip_nodict_');
    addTearDown(() => cleanupTempDir(zipDir));
    final zipPath = '${zipDir.path}/backup.zip';
    registerTestStorageRoots(
      documents: srcDictResDirDocs.path,
      support: srcDir.path,
    );
    await BackupService(
      db: srcDb,
      dbDirectory: srcDir.path,
      appVersion: '2.0.0',
    ).createBackup(zipPath, categories: <BackupCategory>{BackupCategory.books});
    await srcDb.close();

    // ── Overwrite-import into this device (DB closed first) ──
    registerTestStorageRoots(
      documents: dictResDirDocs.path,
      support: currentDir.path,
    );
    await BackupRestoreService.restoreBackup(
      dbDirectory: currentDir.path,
      zipPath: zipPath,
    );

    final afterDb = FushiDatabase.forTestingDirectory(currentDir.path);
    addTearDown(afterDb.close);

    // Dictionary metadata + history PRESERVED (this device's, not the backup's
    // — the backup carried none).
    final List<DictionaryMetaRow> dicts = await afterDb
        .getAllDictionaryMetadata();
    expect(dicts, hasLength(1));
    expect(dicts.single.name, '大辞泉');
    final List<DictionaryHistoryRow> history = await afterDb
        .getAllDictionaryHistory();
    expect(history, hasLength(1));

    // Resource files on disk PRESERVED (the directory was never wiped).
    expect(dictFile.existsSync(), isTrue);
    expect(dictFile.readAsStringSync(), '{"local":true}');

    // Content from the backup still came across.
    final books = await afterDb.getAllEpubBooks();
    expect(books, hasLength(1));
    expect(books.single.title, 'book-from-backup');
  });

  test('BUG-454 guard: a backup WITH dictionaries still REPLACES this '
      "device's dictionaries (replace semantics preserved)", () async {
    final currentDir = await _tempDir('fushi_cur_repl_');
    addTearDown(() => cleanupTempDir(currentDir));
    final dictResDirDocs = await _tempDir('fushi_dictres_repl_');
    addTearDown(() => cleanupTempDir(dictResDirDocs));
    final dictResDir = Directory('${dictResDirDocs.path}/dictionaryResources')
      ..createSync();

    // This device has a local-only dictionary.
    final curDb = FushiDatabase.forTestingDirectory(currentDir.path);
    await curDb.upsertDictionaryMeta(
      DictionaryMetadataCompanion.insert(
        name: 'local-only',
        formatKey: 'yomitan',
        order: 0,
      ),
    );
    await curDb.close();
    Directory('${dictResDir.path}/local-only').createSync(recursive: true);

    // Backup WITH a dictionary (resource files present → category included).
    final srcDir = await _tempDir('fushi_src_withdict_');
    addTearDown(() => cleanupTempDir(srcDir));
    final srcDictResDirDocs = await _tempDir('fushi_src_dictres_with_');
    addTearDown(() => cleanupTempDir(srcDictResDirDocs));
    final srcDictResDir = Directory(
      '${srcDictResDirDocs.path}/dictionaryResources',
    )..createSync();
    final srcDb = FushiDatabase.forTestingDirectory(srcDir.path);
    await srcDb.upsertDictionaryMeta(
      DictionaryMetadataCompanion.insert(
        name: 'backup-dict',
        formatKey: 'yomitan',
        order: 0,
      ),
    );
    await srcDb.close();
    // The export's includeDictionary gate requires resource files on disk for
    // every metadata row, so write one for 'backup-dict'.
    Directory('${srcDictResDir.path}/backup-dict').createSync(recursive: true);
    File(
      '${srcDictResDir.path}/backup-dict/index.json',
    ).writeAsStringSync('{"backup":true}');
    final srcDb2 = FushiDatabase.forTestingDirectory(srcDir.path);
    final zipDir = await _tempDir('fushi_zip_withdict_');
    addTearDown(() => cleanupTempDir(zipDir));
    final zipPath = '${zipDir.path}/backup.zip';
    registerTestStorageRoots(
      documents: srcDictResDirDocs.path,
      support: srcDir.path,
    );
    await BackupService(
      db: srcDb2,
      dbDirectory: srcDir.path,
      appVersion: '2.0.0',
    ).createBackup(zipPath); // null categories = everything, includes dict
    await srcDb2.close();

    registerTestStorageRoots(
      documents: dictResDirDocs.path,
      support: currentDir.path,
    );
    await BackupRestoreService.restoreBackup(
      dbDirectory: currentDir.path,
      zipPath: zipPath,
    );

    final afterDb = FushiDatabase.forTestingDirectory(currentDir.path);
    addTearDown(afterDb.close);
    final List<DictionaryMetaRow> dicts = await afterDb
        .getAllDictionaryMetadata();
    // The backup's dictionary replaced the device's local-only one.
    expect(dicts, hasLength(1));
    expect(dicts.single.name, 'backup-dict');
    // And the resource files were swapped to the backup's.
    expect(
      File('${dictResDir.path}/backup-dict/index.json').existsSync(),
      isTrue,
    );
    expect(Directory('${dictResDir.path}/local-only').existsSync(), isFalse);
  });
}
