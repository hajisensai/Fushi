import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../helpers/app_prefs_host_context.dart';
import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

/// TODO-1171: after importing a backup on another machine, single-word local
/// audio silently stopped playing because the stored source paths kept the
/// SOURCE machine's absolute prefix. Prefs are PrefCodec-tagged in production
/// (local_audio_dbs -> s:<json>, audio_source_configs -> j:<json>), but the old
/// rebase json-decoded the whole tagged string and silently no-op'd. The fix
/// (a) strips/re-applies the tag and (b) re-homes BOTH prefs by FILENAME.
///
/// 第 3 批 D2-backup 起两个偏好里的路径存逻辑路径，写入边界按 `PrefKey.pathShape` 换算，换设备
/// 不改写就解析到本机；D2-app 起副本的落点是本机 support 根下的库目录
/// （`EngineStorageArea.localAudioLibraries`，`fushi-root://support/local_audio/<文件名>`），恢复
/// 直接解进库目录。用例按两台设备各自登记受管根，库用带 app 偏好登记表的上下文开。
void main() {
  group('cross-machine import (production tagged prefs)', () {
    late Directory src;
    late Directory dst;

    setUp(() async {
      src = await Directory.systemTemp.createTemp('la_port_src_');
      dst = await Directory.systemTemp.createTemp('la_port_dst_');
    });
    tearDown(() async {
      restoreEmptyTestStorageRoots();
      for (final Directory d in <Directory>[src, dst]) {
        try {
          if (d.existsSync()) await cleanupTempDir(d);
        } on PathNotFoundException {
          // Windows temp cleanup race.
        }
      }
    });

    Future<void> writeFile(String path, String content) async {
      final File f = File(path);
      f.parent.createSync(recursive: true);
      await f.writeAsString(content);
    }

    test('both local_audio_dbs AND audio_source_configs re-homed by filename '
        'and stay PrefCodec-tagged', () async {
      final String srcDbDir = p.join(src.path, 'db');
      Directory(srcDbDir).createSync(recursive: true);
      final String laPath = p.join(
        srcDbDir,
        'local_audio',
        'local_audio_111.db',
      );
      await writeFile(laPath, 'FORVO');
      await writeFile('$laPath-wal', 'WAL');
      registerTestStorageRoots(documents: src.path, support: srcDbDir);

      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
        hostContext: appPrefsTestHostContext(),
      );
      await db.setPref(
        'local_audio_dbs',
        PrefCodec.encode(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'path': laPath,
              'displayName': 'Forvo',
              'enabled': true,
            },
          ]),
        ),
      );
      await db.setPref(
        'audio_source_configs',
        PrefCodec.encode(<Map<String, Object?>>[
          <String, Object?>{'kind': 'fushiRemote', 'enabled': false},
          <String, Object?>{
            'kind': 'localAudio',
            'enabled': true,
            'label': 'Forvo',
            'path': laPath,
          },
        ]),
      );

      final BackupService service = BackupService(
        db: db,
        dbDirectory: srcDbDir,
        appVersion: '1.0.0',
      );
      final String zip = p.join(src.path, 'la.zip');
      await service.createBackup(zip, categories: {BackupCategory.localAudio});
      await db.close();

      final String dstDbDir = p.join(dst.path, 'db');
      Directory(dstDbDir).createSync(recursive: true);
      registerTestStorageRoots(documents: dst.path, support: dstDbDir);
      await BackupRestoreService.restoreBackup(
        dbDirectory: dstDbDir,
        zipPath: zip,
      );

      final String dstCopy = p.join(
        dstDbDir,
        'local_audio',
        'local_audio_111.db',
      );
      expect(File(dstCopy).existsSync(), isTrue);
      expect(
        File(p.join(dstDbDir, 'local_audio_111.db')).existsSync(),
        isFalse,
      );

      final FushiDatabase restored = FushiDatabase.forTestingDirectory(
        dstDbDir,
        hostContext: appPrefsTestHostContext(),
      );
      try {
        // 低层读口交库内形态；读回的库用 app 偏好登记表开、经同一个读出换算按本机路径断言。
        final PrefsCore prefs = restored.fixedPrefsCore(
          await restored.getAllPrefs(),
        );
        expect(prefs.rawOf('local_audio_dbs')!, startsWith('s:'));
        expect(prefs.rawOf('audio_source_configs')!, startsWith('j:'));

        final List<dynamic> dbs =
            jsonDecode(
                  PrefCodec.decode<String>(
                    prefs.rawOf('local_audio_dbs')!,
                    '[]',
                  ),
                )
                as List<dynamic>;
        final String dbsPath = (dbs.single as Map)['path'] as String;
        expect(p.equals(dbsPath, dstCopy), isTrue, reason: dbsPath);
        expect(File(dbsPath).existsSync(), isTrue);

        final List<dynamic> cfgs =
            jsonDecode(prefs.rawOf('audio_source_configs')!.substring(2))
                as List<dynamic>;
        final Map<String, dynamic> local = cfgs
            .cast<Map<String, dynamic>>()
            .firstWhere((Map<String, dynamic> e) => e['kind'] == 'localAudio');
        expect(
          local['path'],
          dbsPath,
          reason: 'typed config path must match local_audio_dbs after import',
        );
      } finally {
        await restored.close();
      }
    });

    test('BUG-816: unticking localAudio strips the local_audio_dbs registry from '
        'the export (paths are personal) — a fresh import has none', () async {
      final String srcDbDir = p.join(src.path, 'db');
      Directory(srcDbDir).createSync(recursive: true);
      final String laPath = p.join(
        srcDbDir,
        'local_audio',
        'local_audio_333.db',
      );
      await writeFile(laPath, 'NHK');

      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      await db.setPref(
        'local_audio_dbs',
        PrefCodec.encode(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'path': laPath,
              'displayName': 'NHK',
              'enabled': true,
            },
          ]),
        ),
      );

      final BackupService service = BackupService(
        db: db,
        dbDirectory: srcDbDir,
        appVersion: '1.0.0',
      );
      final String zip = p.join(src.path, 'books_only.zip');
      // Empty set = every category unticked, including localAudio → the
      // local-audio registry (which holds this device's absolute `.db` paths)
      // must be stripped from the exported DB copy (BUG-816).
      await service.createBackup(zip, categories: <BackupCategory>{});
      await db.close();

      final String dstDbDir = p.join(dst.path, 'db');
      Directory(dstDbDir).createSync(recursive: true);
      // Fresh device (no current DB), so there is nothing to preserve from bak;
      // the imported registry is simply absent.
      await BackupRestoreService.restoreBackup(
        dbDirectory: dstDbDir,
        zipPath: zip,
      );

      final FushiDatabase restored = FushiDatabase.forTestingDirectory(
        dstDbDir,
      );
      try {
        final Map<String, String> prefs = await restored.getAllPrefs();
        expect(
          prefs.containsKey('local_audio_dbs'),
          isFalse,
          reason: 'localAudio unticked → registry paths never leave the device',
        );
      } finally {
        await restored.close();
      }
    });
  });
}
