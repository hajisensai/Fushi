import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../helpers/app_prefs_host_context.dart';
import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

/// BUG-780: a "keep this device's settings" (importSettings=false) OVERWRITE
/// import — the DEFAULT for the overwrite mode in the UI — used to run
/// `_restoreSettingsLayer` with `DELETE/INSERT ... WHERE key NOT LIKE
/// 'audiobook_pos_%'`. That wholesale-restored EVERY non-progress pref from THIS
/// device's pre-restore snapshot, including `local_audio_dbs` /
/// `audio_source_configs`. So a backup's audio-source registration was wiped and
/// replaced by this device's (usually empty) one: the imported `.db` FILE landed
/// on disk but no source was registered → local audio silently stopped working.
///
/// The fix restores from bak only the SETTINGS rows (+ device-local `sync_*`),
/// letting the audio-source registry (content) follow the backup. This test
/// exercises the real export→overwrite-import path with importSettings=false.
///
/// 第 3 批 D2-backup 起 `local_audio_dbs` 里的路径存逻辑路径（`fushi-root://support/…`），两台
/// 设备各自登记受管根，库用带 app 偏好登记表的上下文开（写入 / 读出边界按形态换算）。
void main() {
  for (final bool importSettings in <bool>[false, true]) {
    for (final BackupCategory skip in <BackupCategory>[
      BackupCategory.fonts,
      BackupCategory.localAudio,
    ]) {
      test('普通覆盖导入跳过 ${skip.name}，文件与登记同源（导入设置 $importSettings）', () async {
        final Directory tmp = await Directory.systemTemp.createTemp(
          'backup_registry_',
        );
        addTearDown(() => cleanupTempDir(tmp));
        addTearDown(restoreEmptyTestStorageRoots);
        const String fontsKey = 'src:reader_fushi:font_catalog';
        final String zip = p.join(tmp.path, 'backup.zip');
        Future<String> seed(String id, {required bool writeBackup}) async {
          final String docs = p.join(tmp.path, id);
          final String support = p.join(docs, 'db');
          final File audio = File(
            p.join(support, 'local_audio', 'local_audio_$id.db'),
          );
          final File font = File(p.join(docs, 'custom_fonts', '$id.ttf'));
          for (final File file in <File>[audio, font]) {
            await file.parent.create(recursive: true);
            await file.writeAsString(id);
          }
          registerTestStorageRoots(documents: docs, support: support);
          final FushiDatabase db = FushiDatabase(
            support,
            hostContext: appPrefsTestHostContext(),
          );
          try {
            await db.setPref(
              fontsKey,
              jsonEncode(<String, Object?>{
                'version': 1,
                'fonts': <Map<String, String>>[
                  {'id': id, 'name': id, 'path': font.path},
                ],
              }),
            );
            await db.setPref(
              'local_audio_dbs',
              PrefCodec.encode(
                jsonEncode(<Map<String, Object?>>[
                  {'path': audio.path, 'displayName': id, 'enabled': true},
                ]),
              ),
            );
            await db.setPref(
              'audio_source_configs',
              PrefCodec.encode(<Map<String, Object?>>[
                {'kind': 'localAudio', 'path': audio.path, 'enabled': true},
              ]),
            );
            if (writeBackup) {
              await BackupService(
                db: db,
                dbDirectory: support,
                appVersion: '2.0.0',
              ).createBackup(zip);
            }
          } finally {
            await db.close();
          }
          return support;
        }

        await seed('111', writeBackup: true);
        final String dir = await seed('222', writeBackup: false);
        await BackupRestoreService.restoreBackup(
          dbDirectory: dir,
          zipPath: zip,
          importSettings: importSettings,
          categories: BackupCategory.values.toSet()..remove(skip),
        );
        final FushiDatabase db = FushiDatabase(
          dir,
          hostContext: appPrefsTestHostContext(),
        );
        addTearDown(db.close);
        final PrefsCore prefs = db.fixedPrefsCore(await db.getAllPrefs());
        final String expectedFont = skip == BackupCategory.fonts
            ? '222'
            : '111';
        final String expectedAudio = skip == BackupCategory.localAudio
            ? '222'
            : '111';
        final String fontPath = p.join(
          tmp.path,
          '222',
          'custom_fonts',
          '$expectedFont.ttf',
        );
        final String audioPath = p.join(
          dir,
          'local_audio',
          'local_audio_$expectedAudio.db',
        );
        expect(await File(fontPath).readAsString(), expectedFont);
        expect(await File(audioPath).readAsString(), expectedAudio);
        expect(prefs.rawOf(fontsKey), contains('$expectedFont.ttf'));
        for (final String key in <String>[
          'local_audio_dbs',
          'audio_source_configs',
        ]) {
          expect(prefs.rawOf(key), contains('local_audio_$expectedAudio.db'));
          expect(
            prefs.rawOf(key),
            isNot(contains('local_audio_$expectedFont.db')),
          );
        }
        if (skip == BackupCategory.fonts) {
          expect(
            File(
              p.join(tmp.path, '222', 'custom_fonts', '111.ttf'),
            ).existsSync(),
            isFalse,
          );
        } else {
          expect(
            File(p.join(dir, 'local_audio', 'local_audio_111.db')).existsSync(),
            isFalse,
          );
        }
      });
    }
  }

  test(
    'keep-settings overwrite import keeps the BACKUP local-audio registry '
    "(not this device's), while pure settings + sync stay local (BUG-780)",
    () async {
      // ── THIS device: an existing DB with a pure app setting, an EMPTY audio
      //    registry, and its own device-local sync backend. ──
      final Directory dst = await Directory.systemTemp.createTemp(
        'bug780_dst_',
      );
      addTearDown(() => cleanupTempDir(dst));
      addTearDown(restoreEmptyTestStorageRoots);
      final String dstDbDir = p.join(dst.path, 'db');
      Directory(dstDbDir).createSync(recursive: true);
      registerTestStorageRoots(documents: dst.path, support: dstDbDir);

      final FushiDatabase curDb = FushiDatabase(
        dstDbDir,
        hostContext: appPrefsTestHostContext(),
      );
      await curDb.setPref(
        'test_pure_setting',
        'device-value',
      ); // kept from device
      await curDb.setPref(
        'local_audio_dbs',
        PrefCodec.encode('[]'),
      ); // empty registry
      await SyncRepository(curDb).setBackendType(SyncBackendType.webDav);
      await curDb.close();

      // ── A backup from another device: a book + a REGISTERED local-audio db
      //    (with a real file to pack) + a different pure setting. ──
      final Directory src = await Directory.systemTemp.createTemp(
        'bug780_src_',
      );
      addTearDown(() => cleanupTempDir(src));
      final String srcDbDir = p.join(src.path, 'db');
      Directory(srcDbDir).createSync(recursive: true);
      // Internal-copy name so import re-homes it by filename onto this device.
      final String laPath = p.join(
        srcDbDir,
        'local_audio',
        'local_audio_777.db',
      );
      await (File(
        laPath,
      )..parent.createSync(recursive: true)).writeAsString('FORVO-DB-BYTES');
      registerTestStorageRoots(documents: src.path, support: srcDbDir);

      final FushiDatabase srcDb = FushiDatabase(
        srcDbDir,
        hostContext: appPrefsTestHostContext(),
      );
      await srcDb.setPref('test_pure_setting', 'backup-value'); // must NOT win
      await srcDb.setPref(
        'local_audio_dbs',
        PrefCodec.encode(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'path': laPath,
              'displayName': '声優',
              'enabled': true,
            },
          ]),
        ),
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

      final Directory zipDir = await Directory.systemTemp.createTemp(
        'bug780_zip_',
      );
      addTearDown(() => cleanupTempDir(zipDir));
      final String zipPath = p.join(zipDir.path, 'backup.zip');
      // null categories = export EVERYTHING (packs the local-audio file, keeps the
      // settings rows in the DB blob).
      await BackupService(
        db: srcDb,
        dbDirectory: srcDbDir,
        appVersion: '2.0.0',
      ).createBackup(zipPath);
      await srcDb.close();

      // ── Overwrite import KEEPING this device's settings (DB already closed). ──
      // 按生产装配：本机 support 根就是恢复目标的数据库目录。
      registerTestStorageRoots(documents: dst.path, support: dstDbDir);
      await BackupRestoreService.restoreBackup(
        dbDirectory: dstDbDir,
        zipPath: zipPath,
        importSettings: false,
      );

      final FushiDatabase after = FushiDatabase(
        dstDbDir,
        hostContext: appPrefsTestHostContext(),
      );
      addTearDown(after.close);
      // 低层读口交库内形态；读回的库用 app 偏好登记表开、经同一个读出换算按本机路径断言。
      final PrefsCore prefs = after.fixedPrefsCore(await after.getAllPrefs());

      // Pure setting KEPT from THIS device (backup's value rejected).
      expect(prefs.rawOf('test_pure_setting'), 'device-value');

      // Device-local sync config KEPT.
      expect(
        await SyncRepository(after).getBackendType(),
        SyncBackendType.webDav,
      );

      // Content came across from the backup.
      final List<EpubBookRow> books = await after.getAllEpubBooks();
      expect(books.map((EpubBookRow b) => b.title), contains('かがみの孤城'));

      // THE FIX: the audio-source registry FOLLOWS the backup — the imported
      // registration survived instead of being wiped by this device's empty one.
      final List<dynamic> dbs =
          jsonDecode(
                PrefCodec.decode<String>(prefs.rawOf('local_audio_dbs')!, '[]'),
              )
              as List<dynamic>;
      expect(
        dbs,
        hasLength(1),
        reason: "the backup's local-audio registration must survive",
      );
      expect((dbs.single as Map)['displayName'], '声優');
      // And the .db FILE crossed over + the stored path was re-homed onto this device.
      final String homedPath = (dbs.single as Map)['path'] as String;
      expect(
        p.equals(
          homedPath,
          p.join(dstDbDir, 'local_audio', 'local_audio_777.db'),
        ),
        isTrue,
        reason: homedPath,
      );
      expect(File(homedPath).existsSync(), isTrue);
    },
  );
}
