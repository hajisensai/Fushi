import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../helpers/app_prefs_host_context.dart';
import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

/// Regression: a MERGE import used to drop the audio-source registry prefs
/// (`audio_source_configs` / `local_audio_dbs`) because "preferences are device
/// settings, kept non-merge". But those are CONTENT config — the local-audio
/// `.db` files they point at DO travel in the backup — so on a merge the files
/// were copied yet left orphaned and "音频来源" silently never restored. The
/// merge now adopts the backup's audio-source prefs when the device has none,
/// and re-homes the embedded paths onto this device's support dir.
///
/// 第 3 批 D2-backup 起两个偏好里的路径存逻辑路径（`fushi-root://support/…`），`.db` 落回本机
/// support 根，换设备不改写就解析到本机。两台设备各自登记受管根，库用带 app 偏好登记表的
/// 上下文开（写入 / 读出边界按形态换算，与生产宿主一致）。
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
    addTearDown(restoreEmptyTestStorageRoots);
    registerTestStorageRoots(
      documents: p.join(srcRoot.path, 'documents'),
      support: srcDbDir,
    );

    final FushiDatabase src = FushiDatabase.forTestingDirectory(
      srcDbDir,
      hostContext: appPrefsTestHostContext(),
    );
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
    registerTestStorageRoots(
      documents: p.join(curRoot.path, 'documents'),
      support: curDbDir,
    );
    final FushiDatabase seed = FushiDatabase.forTestingDirectory(
      curDbDir,
      hostContext: appPrefsTestHostContext(),
    );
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

    final FushiDatabase cur = FushiDatabase.forTestingDirectory(
      curDbDir,
      hostContext: appPrefsTestHostContext(),
    );
    addTearDown(cur.close);
    // 低层读口交库内形态；按本机路径断言经同一个读出换算。
    final PrefsCore prefs = cur.fixedPrefsCore(await cur.getAllPrefs());
    final String? audioCfg = prefs.rawOf('audio_source_configs');
    final String? localAudio = prefs.rawOf('local_audio_dbs');

    // The registry prefs are restored (were empty placeholders before).
    expect(audioCfg, isNotNull);
    expect(localAudio, isNotNull);
    expect(audioCfg, contains('localAudio'));
    // The local-audio DB file travelled and was copied into this device's dir.
    expect(
      File(p.join(curDbDir, 'local_audio', 'local_audio_123.db')).existsSync(),
      isTrue,
    );
    // Paths resolve onto THIS device's local-audio library directory (stored as
    // `fushi-root://support/local_audio/<name>`, read back in local form).
    // Compare slash-agnostically (the pref stores JSON-escaped backslashes).
    String flat(String s) => s.replaceAll(r'\', '/').replaceAll('//', '/');
    final String homed = flat(
      p.join(curDbDir, 'local_audio', 'local_audio_123.db'),
    );
    final String srcName = p.basename(srcRoot.path); // audsrc_src_XXXX
    expect(flat(audioCfg!), contains(homed));
    expect(flat(localAudio!), contains(homed));
    expect(flat(audioCfg), isNot(contains(srcName)));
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
}
