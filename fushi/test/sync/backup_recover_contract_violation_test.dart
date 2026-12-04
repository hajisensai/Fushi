import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

/// 覆盖导入的启动恢复（`recoverPendingRestore`）把失败分两类（d2-backup 复审 nit，与 v183
/// 宿主步骤同一口径，设计 §2.5）：库 / 文件系统故障（`Exception`）留着标记与 bak 下次重来；
/// 确定性的契约违背（`Error`，如 bak 里指向不存在来源的 `fushi-src://`）不当成可重来的故障
/// 吞掉，原样上抛，标记与 bak 原样留着。
void main() {
  late Directory tmp;
  late String support;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_recover_contract_');
    support = p.join(tmp.path, 'support');
    Directory(support).createSync(recursive: true);
    registerTestStorageRoots(
      documents: p.join(tmp.path, 'documents'),
      support: support,
    );
  });

  tearDown(() async {
    restoreEmptyTestStorageRoots();
    await cleanupTempDir(tmp);
  });

  Future<void> createDb(String directory, {String? specPath}) async {
    Directory(directory).createSync(recursive: true);
    final FushiDatabase db = FushiDatabase.forTestingDirectory(directory);
    try {
      await db.customSelect('SELECT 1').get();
      if (specPath != null) {
        await db.customStatement(
          'INSERT INTO video_file_specs (file_path, file_size_bytes, '
          'file_modified_at, probed_at, probe_version) VALUES (?, 1, 1, 1, 1)',
          <Object?>[specPath],
        );
      }
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  test('bak 里有指向不存在来源的 fushi-src：契约违背原样上抛，标记与 bak 都留着', () async {
    // 覆盖前的本机库：一行引用来源 9，而库里没有这条来源（契约不允许出现的值）。
    final String before = p.join(tmp.path, 'before');
    await createDb(before, specPath: 'fushi-src://9/a.mkv');
    final String bakPath = AppStorageArea.preRestoreSnapshot.pathUnder(support);
    await File(AppStorageArea.mainDatabase.pathUnder(before)).copy(bakPath);
    // 换进来的库。
    await createDb(support);
    final File marker = File(
      AppStorageArea.restorePendingMarker.pathUnder(support),
    );
    await marker.writeAsString(
      jsonEncode(<String, Object?>{
        'mode': 'prefs',
        'prefs': <String, String>{},
        'preserveDeviceLocalTables': true,
      }),
    );

    await expectLater(
      BackupRestoreService.recoverPendingRestore(support),
      throwsA(isA<StateError>()),
    );
    expect(marker.existsSync(), isTrue);
    expect(File(bakPath).existsSync(), isTrue);
  });

  test('标记读不懂（字段类型不对）：丢掉标记，bak 留作覆盖前快照，不抛', () async {
    final String before = p.join(tmp.path, 'before');
    await createDb(before);
    final String bakPath = AppStorageArea.preRestoreSnapshot.pathUnder(support);
    await File(AppStorageArea.mainDatabase.pathUnder(before)).copy(bakPath);
    await createDb(support);
    final File marker = File(
      AppStorageArea.restorePendingMarker.pathUnder(support),
    );
    await marker.writeAsString(
      jsonEncode(<String, Object?>{
        'mode': 'prefs',
        'prefs': <String, Object?>{'sync_backend_type': 3},
        'srs': <String, Object?>{'rollback': 7},
      }),
    );

    await BackupRestoreService.recoverPendingRestore(support);

    expect(marker.existsSync(), isFalse);
    expect(
      File(BackupRestoreService.overwriteSnapshotPath(support)).existsSync(),
      isTrue,
    );
  });
}
