import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/backup_path_rebase.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'temp_dir_cleanup.dart';
import '../helpers/app_prefs_host_context.dart';
import '../helpers/test_storage_roots.dart';

/// TODO-1171: after importing a backup on another machine, single-word local
/// audio silently stopped playing because the stored source paths kept the
/// SOURCE machine's absolute prefix. Prefs are PrefCodec-tagged in production
/// (local_audio_dbs -> s:<json>, audio_source_configs -> j:<json>), but the old
/// rebase json-decoded the whole tagged string and silently no-op'd. The fix
/// (a) strips/re-applies the tag and (b) re-homes BOTH prefs by FILENAME.
///
/// 第 3 批 D2-app：副本的落点是本机 support 根下的库目录
/// （`EngineStorageArea.localAudioLibraries`），重挂按根注册表解析，所以测试按生产装配
/// 登记本机 support 根。
void main() {
  group('pure path-normalization helpers', () {
    setUp(() {
      registerTestStorageRoots(
        documents: '/home/b/docs',
        support: '/home/b/support',
      );
    });
    tearDown(restoreEmptyTestStorageRoots);

    String libraryCopy(String name) =>
        p.join('/home/b/support', 'local_audio', name);

    test('normalizeLocalAudioDbsJson re-homes internal copies by filename', () {
      final String body = jsonEncode(<Map<String, Object?>>[
        <String, Object?>{
          'path': r'C:\Users\A\support\local_audio_111.db',
          'displayName': 'Forvo',
          'enabled': true,
        },
        <String, Object?>{
          'path': r'D:\my_dicts\external.db',
          'displayName': 'External',
          'enabled': true,
        },
      ]);
      final List<dynamic> out =
          jsonDecode(normalizeLocalAudioDbsJson(body, '/home/b/support'))
              as List<dynamic>;
      expect(
        p.equals(
          (out[0] as Map)['path'] as String,
          libraryCopy('local_audio_111.db'),
        ),
        isTrue,
        reason: '${(out[0] as Map)['path']}',
      );
      expect((out[1] as Map)['path'], r'D:\my_dicts\external.db');
    });

    test(
      'normalizeAudioSourceConfigsJson only re-homes localAudio entries',
      () {
        final String body = jsonEncode(<Map<String, Object?>>[
          <String, Object?>{'kind': 'fushiRemote', 'enabled': true},
          <String, Object?>{
            'kind': 'remoteAudio',
            'enabled': true,
            'url': 'http://localhost:8765/get?term={term}',
          },
          <String, Object?>{
            'kind': 'localAudio',
            'enabled': true,
            'label': 'Forvo',
            'path': r'C:\Users\A\support\local_audio_222.db',
          },
        ]);
        final List<dynamic> out =
            jsonDecode(normalizeAudioSourceConfigsJson(body, '/home/b/support'))
                as List<dynamic>;
        expect((out[0] as Map)['kind'], 'fushiRemote');
        expect((out[1] as Map)['url'], 'http://localhost:8765/get?term={term}');
        expect(
          p.equals(
            (out[2] as Map)['path'] as String,
            libraryCopy('local_audio_222.db'),
          ),
          isTrue,
          reason: '${(out[2] as Map)['path']}',
        );
      },
    );

    test('malformed bodies are returned verbatim', () {
      expect(normalizeLocalAudioDbsJson('not json', '/x'), 'not json');
      expect(normalizeAudioSourceConfigsJson('{oops', '/x'), '{oops');
    });
  });

  group('cross-machine import (production tagged prefs)', () {
    late Directory src;
    late Directory dst;

    setUp(() async {
      src = await Directory.systemTemp.createTemp('la_port_src_');
      dst = await Directory.systemTemp.createTemp('la_port_dst_');
    });
    tearDown(() async {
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

      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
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
      registerTestStorageRoots(
        documents: p.join(dst.path, 'docs'),
        support: dstDbDir,
      );
      addTearDown(restoreEmptyTestStorageRoots);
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
