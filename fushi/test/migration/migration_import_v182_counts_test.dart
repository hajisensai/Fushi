import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/migration/migration_exporter.dart';
import 'package:fushi/src/migration/migration_importer.dart';
import 'package:fushi/src/migration/migration_manifest.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../../packages/fushi_core/test/migration_v183/support/fixture_sql.dart';
import '../sync/temp_dir_cleanup.dart';

/// 上一个正式版 v3.4.2（schema 182）的入库冻结 fixture（`fushi_core` 的 v183 迁移夹具同一份）。
///
/// 按工作目录（`flutter test` 在 `fushi/` 包根跑）定位：`flutter test` 不支持
/// `Isolate.resolvePackageUriSync`，`fixture_db.dart` 的按包定位在这里用不了。
final File _v182Fixture = File(
  p.join(
    '..',
    'packages',
    'fushi_core',
    'test',
    'fixtures',
    'v182_release.sql',
  ),
);

/// 把 v182 fixture 还原成 `<dir>/fushi.db`（WAL，与生产库一致）。
String _materializeV182(Directory dir) {
  final String path = p.join(dir.path, fushiDatabaseFileName);
  final sqlite.Database db = sqlite.sqlite3.open(path);
  try {
    loadDump(db, _v182Fixture.readAsStringSync());
    db.execute('PRAGMA journal_mode = WAL');
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    db.close();
  }
  return path;
}

/// [dbPath] 里本地卷章状态（`fushi:volume`）的行数。
int _countLocalVolumeStates(String dbPath) {
  final sqlite.Database db = sqlite.sqlite3.open(
    dbPath,
    mode: sqlite.OpenMode.readOnly,
  );
  try {
    return db.select(
          'SELECT COUNT(*) AS c FROM manga_chapter_states '
          'WHERE chapter_key = ?',
          <Object?>[kLocalVolumeChapterKey],
        ).first['c']
        as int;
  } finally {
    db.close();
  }
}

/// 把 [dbPath] 连同备份清单打成批次归档 [zipPath]。
///
/// 清单的 `videoFiles` 列出 fixture 里每个视频的路径：导出方打包了视频文件时合并才导入
/// 这些视频行（TODO-1261，只导可达的视频）。不列的话合并按设计丢掉本地视频行，行数校验
/// 在 `video_books` 上红，与本用例要钉的迁移删行无关。文件本身不放进归档（合并不给视频根
/// 就不拷文件）。
Future<void> _zipBatch({
  required String dbPath,
  required String zipPath,
  required List<String> videoPaths,
}) async {
  final String metaJson = jsonEncode(
    BackupMeta(
      appVersion: '3.4.2',
      schemaVersion: 182,
      createdAt: DateTime.utc(2026, 11, 1),
      bookCount: 0,
      statsCount: 0,
      videoFiles: <String, String>{
        for (final String path in videoPaths)
          path: 'videos/${p.basename(path)}',
      },
    ).toJson(),
  );
  final ZipFileEncoder enc = ZipFileEncoder()..create(zipPath);
  await enc.addFile(File(dbPath), fushiDatabaseFileName);
  final List<int> metaBytes = utf8.encode(metaJson);
  enc.addArchiveFile(
    ArchiveFile('backup_meta.json', metaBytes.length, metaBytes),
  );
  enc.close();
}

/// 同机换包名迁移导入上一个正式版（v182）的导出包：合并后行数校验必须通过。
///
/// 回归点：校验下限曾取清单的 `tableCounts`（导出方按 v182 schema 数）。合并输入却是迁到当前
/// schema 的包内库副本，v183 的段会删行、搬表（L1 把漫画的 `reader_positions` 行搬进
/// `manga_chapter_states`），于是无损迁移被判「表 reader_positions 行数不足」，重传多少次都一样。
/// 用例按迁移页的真实顺序走：清单 → `mergeRestoreBackup`（`onSourceMigrated` 数合并源）→
/// 聚合期望 → 校验活库。
///
/// 第 3 批各段落齐之前，生产开库上下文（`mergeRestoreBackup` 开包内库用的 backupBlob）对
/// 真实旧库抛 `Batch3IncompleteError`。所以交给 `mergeRestoreBackup` 的包内库先用测试开库
/// 上下文（未落地的段按空操作）迁到当前 schema，等同于它第 2 步产出的合并源；清单仍按
/// v182 原样的那份归档算（老包导出时就是这么记的）。PendingSegment 清空后去掉预迁那一步，
/// 直接拿 v182 原包走 `mergeRestoreBackup`（BUG-5795）。
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_migration_v182_counts_');
  });

  tearDown(() => cleanupTempDir(tmp));

  test('v182 导出包：按迁移后合并源计数校验通过（清单旧口径会误判）', () async {
    // 老包导出的 core 批：包里是 v182 发版库原样（含漫画书的 reader_positions 行）。
    final Directory srcDir = Directory(p.join(tmp.path, 'src'))..createSync();
    final String srcDb = _materializeV182(srcDir);
    final sqlite.Database v182 = sqlite.sqlite3.open(srcDb);
    final List<String> videoPaths;
    try {
      videoPaths = <String>[
        for (final sqlite.Row row in v182.select(
          'SELECT video_path FROM video_books',
        ))
          row['video_path'] as String,
      ];
    } finally {
      v182.close();
    }
    final String v182ZipPath = p.join(tmp.path, 'v182_core.zip');
    await _zipBatch(
      dbPath: srcDb,
      zipPath: v182ZipPath,
      videoPaths: videoPaths,
    );
    final MigrationManifest manifest =
        await MigrationManifest.computeForArchive(
          archivePath: v182ZipPath,
          batchName: MigrationBatch.core.name,
          sourcePackage: 'app.hibiki.reader',
          sourceAppVersion: 'v3.4.2',
          nowMs: 1,
          archiveContainsDb: true,
        );
    expect(manifest.sourceSchemaVersion, 182);

    // 同一份库迁到当前 schema（测试开库上下文），再打成交给合并的归档。
    final FushiDatabase migrate = FushiDatabase.forTestingDirectory(
      srcDir.path,
    );
    await migrate.customSelect('SELECT 1').get();
    await migrate.close();
    final sqlite.Database settle = sqlite.sqlite3.open(srcDb);
    try {
      expect(
        settle.select('PRAGMA user_version').first.values.first,
        greaterThan(182),
      );
      settle.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      settle.close();
    }
    final String zipPath = p.join(
      tmp.path,
      MigrationExporter.archiveNameFor(MigrationBatch.core),
    );
    await _zipBatch(dbPath: srcDb, zipPath: zipPath, videoPaths: videoPaths);

    // 新装机器上的活库：当前 schema、空库。
    final Directory dbDir = Directory(p.join(tmp.path, 'support'))
      ..createSync();
    final FushiDatabase live = FushiDatabase.forTestingDirectory(dbDir.path);
    await live.customSelect('SELECT 1').get();
    await live.close();

    final List<Map<String, int>> mergeSourceCounts = <Map<String, int>>[];
    final List<int> sourceVolumeStates = <int>[];
    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: dbDir.path,
      zipPath: zipPath,
      adoptSourcePreferences: true,
      srsConfirmed: true,
      onSourceMigrated: (String migratedSourceDbPath) {
        mergeSourceCounts.add(
          MigrationImporter.countMergeSource(migratedSourceDbPath),
        );
        sourceVolumeStates.add(_countLocalVolumeStates(migratedSourceDbPath));
      },
    );
    expect(mergeSourceCounts, hasLength(1), reason: '每批合并源恰好数一次');

    // 本地卷进度自 v183 落在 manga_chapter_states（`fushi:volume`）：合并源的计数必须
    // 覆盖 v182 原有的章状态 + L1 从 reader_positions 搬过来的本地卷行，否则合并丢了
    // 这些进度也判通过（复审：countedTables 曾不含这张表）。
    final int movedVolumeStates = sourceVolumeStates.single;
    expect(
      movedVolumeStates,
      greaterThan(0),
      reason: 'v182 fixture 应带本地卷的书级进度（L1 搬成 fushi:volume 章状态）',
    );
    final int? v182ChapterStates = manifest.tableCounts['manga_chapter_states'];
    expect(
      v182ChapterStates,
      isNotNull,
      reason: 'v182 已有 manga_chapter_states',
    );
    final Map<String, int> expected = MigrationImporter.aggregateExpectedCounts(
      mergeSourceCounts,
    );
    expect(
      expected['manga_chapter_states'],
      greaterThanOrEqualTo(v182ChapterStates! + movedVolumeStates),
    );

    final String livePath = p.join(dbDir.path, fushiDatabaseFileName);
    expect(
      MigrationImporter.verifyImportedCounts(
        dbPath: livePath,
        expected: expected,
      ),
      isEmpty,
    );
    expect(
      _countLocalVolumeStates(livePath),
      movedVolumeStates,
      reason: '搬过来的本地卷进度合并进活库，一行不少',
    );
    // 这道核对真的覆盖到本地卷进度：活库少一行本地卷章状态就判红。
    final sqlite.Database drop = sqlite.sqlite3.open(livePath);
    try {
      drop.execute(
        'DELETE FROM manga_chapter_states WHERE rowid = '
        '(SELECT rowid FROM manga_chapter_states WHERE chapter_key = ? LIMIT 1)',
        <Object?>[kLocalVolumeChapterKey],
      );
    } finally {
      drop.close();
    }
    expect(
      MigrationImporter.verifyImportedCounts(
        dbPath: livePath,
        expected: expected,
      ),
      contains(startsWith('表 manga_chapter_states 行数不足')),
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
