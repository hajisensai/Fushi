import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/auto_backup/restore_point_actions.dart';
import 'package:fushi/src/sync/auto_backup/restore_point_catalog.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_guard.dart';

/// 还原点页「导出」：原始库副本（升级前 / 覆盖前 / 检查前）导出前必须剥掉凭据与设备本地数据，
/// 与备份导出同一套规则（[BackupService.writeSanitizedDatabaseCopy]）；原文件不动。
void main() {
  late Directory root;
  late String rawPath;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fushi_rp_export_');
    final String srcDir = p.join(root.path, 'src');
    Directory(srcDir).createSync(recursive: true);
    final FushiDatabase db = FushiDatabase(srcDir);
    await db.setPref('sync_dropbox_token', 's:SECRET_TOKEN');
    await db.setPref('sync_ftp_password', 's:hunter2');
    await db.setPref('reader_font_size', 'i:18');
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    await db.close();
    rawPath = p.join(root.path, 'fushi.db.pre-overwrite.bak');
    File(p.join(srcDir, 'fushi.db')).copySync(rawPath);
  });

  tearDown(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  RestorePointEntry entry() => RestorePointEntry(
    id: 'fushi.db.pre-overwrite.bak',
    source: RestorePointEntrySource.preOverwrite,
    path: rawPath,
    createdAt: DateTime(2026, 12, 1),
    sizeBytes: File(rawPath).lengthSync(),
  );

  Future<FushiDatabase> open(String file, String name) async {
    final Directory d = Directory(p.join(root.path, name))
      ..createSync(recursive: true);
    File(file).copySync(p.join(d.path, 'fushi.db'));
    return FushiDatabase(d.path);
  }

  test(
    'exported raw database copy carries no credentials; original intact',
    () async {
      final List<int> before = File(rawPath).readAsBytesSync();
      final RestorePointExportFile out = await prepareRestorePointExport(
        entry(),
      );
      try {
        expect(out.path, isNot(rawPath));
        final FushiDatabase exported = await open(out.path, 'exported');
        try {
          expect(await exported.getPref('sync_dropbox_token'), isNull);
          expect(await exported.getPref('sync_ftp_password'), isNull);
          expect(await exported.getPref('reader_font_size'), 'i:18');
        } finally {
          await exported.close();
        }
        // 凭据也不能残留在文件字节里（VACUUM 后空闲页已清）。
        final String raw = String.fromCharCodes(
          File(out.path).readAsBytesSync(),
        );
        expect(raw.contains('SECRET_TOKEN'), isFalse);
        expect(raw.contains('hunter2'), isFalse);
      } finally {
        await out.dispose();
      }
      expect(
        File(out.path).existsSync(),
        isFalse,
        reason: 'dispose deletes copy',
      );
      expect(File(rawPath).readAsBytesSync(), before);
    },
  );

  test('an unreadable raw copy fails closed: nothing is handed out', () async {
    File(rawPath).writeAsBytesSync(List<int>.filled(4096, 7));
    await expectLater(prepareRestorePointExport(entry()), throwsA(anything));
  });

  test('page export goes through prepareRestorePointExport only', () {
    final String src = maskCommentsAndStrings(
      File(
        'lib/src/pages/implementations/library_recovery_page.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n'),
    );
    final int at = src.indexOf(
      'Future<bool> export(RestorePointEntry entry) async',
    );
    expect(at, greaterThanOrEqualTo(0));
    final String body = src.substring(at, src.indexOf('orphanRecovery', at));
    expect(body.contains('prepareRestorePointExport('), isTrue);
    expect(body.contains('restorePointExportSource'), isFalse);
    expect(body.contains('File(source)'), isFalse);
  });
}
