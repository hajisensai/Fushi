import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/migration/migration_exporter.dart';
import 'package:fushi/src/migration/migration_importer.dart';
import 'package:fushi/src/migration/migration_manifest.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../../../packages/fushi_core/test/migration_v183/support/fixture_db.dart';
import '../sync/temp_dir_cleanup.dart';

/// 同机换包名迁移导入上一个正式版（v182）的导出包：合并后行数校验必须通过。
///
/// 回归点：校验下限曾取清单的 `tableCounts`（导出方按 v182 schema 数）。合并输入却是迁到当前
/// schema 的包内库副本，v183 的段会删行、搬表（L1 把漫画的 `reader_positions` 行搬进
/// `manga_chapter_states`），于是无损迁移被判「表 reader_positions 行数不足」，重传多少次都一样。
/// 用例按迁移页的真实顺序走：清单 → `mergeRestoreBackup`（`onSourceMigrated` 数合并源）→
/// 聚合期望 → 校验活库。
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_migration_v182_counts_');
  });

  tearDown(() => cleanupTempDir(tmp));

  test('v182 导出包：按迁移后合并源计数校验通过（清单旧口径会误判）', () async {
    // 老包导出的 core 批：包里是 v182 发版库原样（含漫画书的 reader_positions 行）。
    final Directory srcDir = Directory(p.join(tmp.path, 'src'))..createSync();
    final String srcDb = materializeFixture(ReleaseFixture.v182, srcDir);
    final String zipPath = p.join(
      tmp.path,
      MigrationExporter.archiveNameFor(MigrationBatch.core),
    );
    final ZipFileEncoder enc = ZipFileEncoder()..create(zipPath);
    await enc.addFile(File(srcDb), fushiDatabaseFileName);
    enc.close();
    final MigrationManifest manifest =
        await MigrationManifest.computeForArchive(
          archivePath: zipPath,
          batchName: MigrationBatch.core.name,
          sourcePackage: 'app.hibiki.reader',
          sourceAppVersion: ReleaseFixture.v182.releaseTag,
          nowMs: 1,
          archiveContainsDb: true,
        );
    expect(manifest.sourceSchemaVersion, ReleaseFixture.v182.schemaVersion);

    // 新装机器上的活库：当前 schema、空库。
    final Directory dbDir = Directory(p.join(tmp.path, 'support'))
      ..createSync();
    final FushiDatabase live = FushiDatabase.forTestingDirectory(dbDir.path);
    await live.customSelect('SELECT 1').get();
    await live.close();

    final List<Map<String, int>> mergeSourceCounts = <Map<String, int>>[];
    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: dbDir.path,
      zipPath: zipPath,
      adoptSourcePreferences: true,
      srsConfirmed: true,
      onSourceMigrated: (String migratedSourceDbPath) => mergeSourceCounts.add(
        MigrationImporter.countMergeSource(migratedSourceDbPath),
      ),
    );
    expect(mergeSourceCounts, hasLength(1), reason: '每批合并源恰好数一次');

    final String livePath = p.join(dbDir.path, fushiDatabaseFileName);
    expect(
      MigrationImporter.verifyImportedCounts(
        dbPath: livePath,
        expected: MigrationImporter.aggregateExpectedCounts(mergeSourceCounts),
      ),
      isEmpty,
    );

    // 夹具确实覆盖了「迁移删行」：清单（v182 口径）的 reader_positions 多于迁移后的合并源，
    // 拿清单当下限就会误判。这条不成立时上面的通过不说明任何事。
    expect(
      manifest.tableCounts['reader_positions']!,
      greaterThan(mergeSourceCounts.single['reader_positions']!),
      reason: 'v182 fixture 应带漫画书的 reader_positions 行（v183 L1 搬进章状态）',
    );
    expect(
      MigrationImporter.verifyImportedCounts(
        dbPath: livePath,
        expected: manifest.tableCounts,
      ),
      contains(startsWith('表 reader_positions 行数不足')),
    );
  });
}
