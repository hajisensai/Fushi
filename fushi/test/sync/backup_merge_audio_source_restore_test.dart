import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_layout_step.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'temp_dir_cleanup.dart';
import '../helpers/app_prefs_host_context.dart';
import '../helpers/test_storage_roots.dart';

/// Regression: a MERGE import used to drop the audio-source registry prefs
/// (`audio_source_configs` / `local_audio_dbs`) because "preferences are device
/// settings, kept non-merge". But those are CONTENT config — the local-audio
/// `.db` files they point at DO travel in the backup — so on a merge the files
/// were copied yet left orphaned and "音频来源" silently never restored. The
/// merge now adopts the backup's audio-source prefs when the device has none,
/// and re-homes the embedded paths onto this device's support dir.
void main() {
  test('MERGE restores audio-source prefs + re-homes their paths', () async {
    // ── source "device": one local-audio DB + its registry prefs ──────
    final Directory srcRoot = await Directory.systemTemp.createTemp(
      'audsrc_src_',
    );
    addTearDown(() => cleanupTempDir(srcRoot));
    final String srcDbDir = p.join(srcRoot.path, 'support');
    Directory(srcDbDir).createSync(recursive: true);
    final String srcLadb = p.join(
      srcDbDir,
      'local_audio',
      'local_audio_123.db',
    );
    File(srcLadb)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('LADB');
    final String srcLadbJson = srcLadb.replaceAll(r'\', r'\\');

    final FushiDatabase src = FushiDatabase.forTestingDirectory(srcDbDir);
    await src.setPref(
      'local_audio_dbs',
      's:[{"path":"$srcLadbJson","displayName":"x","enabled":true}]',
    );
    await src.setPref(
      'audio_source_configs',
      'j:[{"kind":"localAudio","enabled":true,"label":"x","path":"$srcLadbJson"}]',
    );
    final Directory zipDir = await Directory.systemTemp.createTemp(
      'audsrc_zip_',
    );
    addTearDown(() => cleanupTempDir(zipDir));
    final String zip = p.join(zipDir.path, 'b.zip');
    await BackupService(
      db: src,
      dbDirectory: srcDbDir,
      appVersion: '2.0.0',
    ).createBackup(zip);
    await src.close();

    // ── fresh target "device": an empty-placeholder registry (like a
    //    freshly-started app) — the bare NOT-EXISTS-on-key guard would have
    //    left this untouched, so the empty-list case must be handled. ──
    final Directory curRoot = await Directory.systemTemp.createTemp(
      'audsrc_cur_',
    );
    addTearDown(() => cleanupTempDir(curRoot));
    final String curDbDir = p.join(curRoot.path, 'support');
    Directory(curDbDir).createSync(recursive: true);
    final FushiDatabase seed = FushiDatabase.forTestingDirectory(curDbDir);
    await seed.setPref('local_audio_dbs', 's:[]');
    await seed.setPref('audio_source_configs', 'j:[]');
    await seed.close();

    // 按生产装配：本机 support 根就是合并目标的数据库目录（重挂按根注册表解析）。
    registerTestStorageRoots(
      documents: p.join(curRoot.path, 'docs'),
      support: curDbDir,
    );
    addTearDown(restoreEmptyTestStorageRoots);
    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: curDbDir,
      zipPath: zip,
    );

    final FushiDatabase cur = FushiDatabase.forTestingDirectory(curDbDir);
    addTearDown(cur.close);
    final String? audioCfg = await cur.getPref('audio_source_configs');
    final String? localAudio = await cur.getPref('local_audio_dbs');

    // The registry prefs are restored (were empty placeholders before).
    expect(audioCfg, isNotNull);
    expect(localAudio, isNotNull);
    expect(audioCfg, contains('localAudio'));
    // The local-audio DB file travelled and was copied into this device's dir.
    expect(
      File(p.join(curDbDir, 'local_audio', 'local_audio_123.db')).existsSync(),
      isTrue,
    );
    // Paths are re-homed onto THIS device's local-audio library directory: the
    // stored value is the logical path under this device's support root.
    const String homed = 'fushi-root://support/local_audio/local_audio_123.db';
    final String srcName = p.basename(srcRoot.path); // audsrc_src_XXXX
    expect(audioCfg, contains(homed));
    expect(localAudio, contains(homed));
    expect(audioCfg, isNot(contains(srcName)));
  });

  test('MERGE keeps the device\'s own non-empty audio-source list', () async {
    // Device already has its own audio source → merge must not clobber it.
    final Directory srcRoot = await Directory.systemTemp.createTemp(
      'audkeep_src_',
    );
    addTearDown(() => cleanupTempDir(srcRoot));
    final String srcDbDir = p.join(srcRoot.path, 'support');
    Directory(srcDbDir).createSync(recursive: true);
    final FushiDatabase src = FushiDatabase.forTestingDirectory(srcDbDir);
    await src.setPref(
      'audio_source_configs',
      'j:[{"kind":"localAudio","label":"FROM_BACKUP"}]',
    );
    final Directory zipDir = await Directory.systemTemp.createTemp(
      'audkeep_zip_',
    );
    addTearDown(() => cleanupTempDir(zipDir));
    final String zip = p.join(zipDir.path, 'b.zip');
    await BackupService(
      db: src,
      dbDirectory: srcDbDir,
      appVersion: '2.0.0',
    ).createBackup(zip);
    await src.close();

    final Directory curRoot = await Directory.systemTemp.createTemp(
      'audkeep_cur_',
    );
    addTearDown(() => cleanupTempDir(curRoot));
    final String curDbDir = p.join(curRoot.path, 'support');
    Directory(curDbDir).createSync(recursive: true);
    final FushiDatabase seed = FushiDatabase.forTestingDirectory(curDbDir);
    await seed.setPref(
      'audio_source_configs',
      'j:[{"kind":"localAudio","label":"DEVICE_OWN"}]',
    );
    await seed.close();

    // 按生产装配：本机 support 根就是合并目标的数据库目录（重挂按根注册表解析）。
    registerTestStorageRoots(
      documents: p.join(curRoot.path, 'docs'),
      support: curDbDir,
    );
    addTearDown(restoreEmptyTestStorageRoots);
    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: curDbDir,
      zipPath: zip,
    );

    final FushiDatabase cur = FushiDatabase.forTestingDirectory(curDbDir);
    addTearDown(cur.close);
    final String? audioCfg = await cur.getPref('audio_source_configs');
    expect(audioCfg, contains('DEVICE_OWN'));
    expect(audioCfg, isNot(contains('FROM_BACKUP')));
  });

  test('d2/layout_app 做完后再合并一份 v182 形态的包：副本落库目录、登记指库目录，'
      '重启（步骤 finish 再跑）后仍能解析到文件', () async {
    // ── 源：v182 的登记形态——路径指源设备 support 顶层（包里条目 localAudio/<名> 与
    //    v182 包同形）。──
    final Directory srcRoot = await Directory.systemTemp.createTemp(
      'aud182_src_',
    );
    addTearDown(() => cleanupTempDir(srcRoot));
    final String srcDbDir = p.join(srcRoot.path, 'support');
    final String srcLadb = p.join(
      srcDbDir,
      'local_audio',
      'local_audio_123.db',
    );
    File(srcLadb)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('LADB');
    final String v182Path = p.join(srcDbDir, 'local_audio_123.db');
    final FushiDatabase src = FushiDatabase.forTestingDirectory(srcDbDir);
    await src.setPref(
      'local_audio_dbs',
      PrefCodec.encode(
        jsonEncode(<Map<String, Object?>>[
          <String, Object?>{
            'path': v182Path,
            'displayName': 'x',
            'enabled': true,
          },
        ]),
      ),
    );
    await src.setPref(
      'audio_source_configs',
      PrefCodec.encode(<Map<String, Object?>>[
        <String, Object?>{
          'kind': 'localAudio',
          'enabled': true,
          'label': 'x',
          'path': v182Path,
        },
      ]),
    );
    final String zip = p.join(srcRoot.path, 'b.zip');
    await BackupService(
      db: src,
      dbDirectory: srcDbDir,
      appVersion: '2.0.0',
    ).createBackup(zip);
    await src.close();

    // ── 本机：布局步骤已做完（自己的副本在库目录，登记是逻辑路径）。──
    final Directory curRoot = await Directory.systemTemp.createTemp(
      'aud182_cur_',
    );
    addTearDown(() => cleanupTempDir(curRoot));
    final String curDbDir = p.join(curRoot.path, 'support');
    final String libDir = p.join(curDbDir, 'local_audio');
    final String own = p.join(libDir, 'local_audio_999.db');
    File(own)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('OWN');
    registerTestStorageRoots(
      documents: p.join(curRoot.path, 'docs'),
      support: curDbDir,
    );
    addTearDown(restoreEmptyTestStorageRoots);
    final FushiDatabase seed = FushiDatabase.forTestingDirectory(
      curDbDir,
      hostContext: appPrefsTestHostContext(),
    );
    await seed.setPref(
      'local_audio_dbs',
      PrefCodec.encode(
        jsonEncode(<Map<String, Object?>>[
          <String, Object?>{'path': own, 'displayName': 'own', 'enabled': true},
        ]),
      ),
    );
    await seed.close();

    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: curDbDir,
      zipPath: zip,
    );

    // 重启：执行器对已完成的宿主步骤只调 finish。
    await AppLayoutStep(
      supportDirectory: Directory(curDbDir),
      platformSupportDirectory: Directory(p.join(curRoot.path, 'platform')),
      removeRetiredIconPathPref: () async {},
    ).finish();

    expect(
      File(p.join(libDir, 'local_audio_123.db')).readAsStringSync(),
      'LADB',
    );
    expect(
      Directory(
        curDbDir,
      ).listSync().whereType<File>().map((File f) => p.basename(f.path)),
      isNot(contains(startsWith('local_audio_'))),
      reason: 'support 顶层不再有副本',
    );
    final FushiDatabase cur = FushiDatabase.forTestingDirectory(
      curDbDir,
      hostContext: appPrefsTestHostContext(),
    );
    addTearDown(cur.close);
    final PrefsCore prefs = cur.fixedPrefsCore(await cur.getAllPrefs());
    final List<String> paths = <String>[
      for (final dynamic e
          in jsonDecode(
                PrefCodec.decode<String>(prefs.rawOf('local_audio_dbs')!, '[]'),
              )
              as List<dynamic>)
        (e as Map<String, dynamic>)['path'] as String,
    ];
    expect(paths.map(p.basename), <String>[
      'local_audio_999.db',
      'local_audio_123.db',
    ]);
    for (final String path in paths) {
      expect(p.equals(p.dirname(path), libDir), isTrue, reason: path);
      expect(File(path).existsSync(), isTrue, reason: path);
    }
    final List<dynamic> cfgs =
        jsonDecode(prefs.rawOf('audio_source_configs')!.substring(2))
            as List<dynamic>;
    final String cfgPath =
        cfgs.cast<Map<String, dynamic>>().firstWhere(
              (Map<String, dynamic> e) => e['kind'] == 'localAudio',
            )['path']
            as String;
    expect(
      p.equals(cfgPath, p.join(libDir, 'local_audio_123.db')),
      isTrue,
      reason: cfgPath,
    );
  });
}
