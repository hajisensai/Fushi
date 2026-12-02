import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../../packages/fushi_core/test/migration_v183/support/fixture_sql.dart';
import 'temp_dir_cleanup.dart';

/// 上一个正式版 v3.4.2（schema 182）的入库冻结 fixture（与 `fushi_core` 的 v183 迁移夹具同一份）。
/// `flutter test` 在 `fushi/` 包根跑，按工作目录定位。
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

int _count(sqlite.Database db, String sql) =>
    db.select(sql).first.values.first as int;

/// 覆盖导入 v182「只勾书、不勾进度」导出的包：包里随「书」走的漫画章状态必须落地。
///
/// 回归点（复审第 4 轮）：v183 起 `manga_chapter_states` 改随「进度」。v182 导出时它随「书」
/// 走，不勾「进度」的包照样带着章状态，清单 `progressCount` 却只数 reader_positions /
/// bookmarks（= 0）。导入若信这个 0：不出「进度」开关 → 预设 / 确认框选不到进度 → 覆盖导入
/// `stripProgress` 把章状态整表删掉；v182 覆盖导入时这些行原样保留，属于旧数据有损回归。
/// 修法是清单行数只在按本版类别口径数出时才算数（[BackupMeta.currentRuleRowCount] /
/// [backupCategoryRulesSince]），否则窥探包内库按本版口径现数。
///
/// 摘要走 v182 原包（窥探读的就是旧 schema 的库）。覆盖导入那一步交给 `restoreBackup` 的
/// 包内库先用测试开库上下文迁到当前 schema：第 3 批各段落齐之前，生产开库上下文对真实旧库
/// 抛 `Batch3IncompleteError`（与 `migration_import_v182_counts_test.dart` 同一处理，
/// PendingSegment 清空后去掉预迁那一步，见 BUG-5795）。
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_v182_chapter_states_');
  });

  tearDown(() => cleanupTempDir(tmp));

  test('v182 不勾进度的包：摘要出「进度」开关，默认覆盖导入保留章状态', () async {
    // v182 不勾「进度」的导出：跟进度走的表被清空，章状态随「书」留在包里。
    final Directory srcDir = Directory(p.join(tmp.path, 'src'))..createSync();
    final String srcDb = p.join(srcDir.path, fushiDatabaseFileName);
    final int v182States;
    final BackupMeta meta;
    final sqlite.Database v182 = sqlite.sqlite3.open(srcDb);
    try {
      loadDump(v182, _v182Fixture.readAsStringSync());
      // v3.4.2 的 table_rules 里跟「进度」走的表（导出不勾进度时整表清空）。
      for (final String table in <String>[
        'bookmarks',
        'media_open_history',
        'reader_positions',
        'web_browser_bookmarks',
        'web_browser_history',
      ]) {
        v182.execute('DELETE FROM $table');
      }
      v182States = _count(v182, 'SELECT COUNT(*) FROM manga_chapter_states');
      // v182 清单：各类别行数齐全（不触发「字段缺失」的窥探），progressCount 按 v182 口径 = 0。
      meta = BackupMeta(
        appVersion: '3.4.2',
        schemaVersion: 182,
        createdAt: DateTime.utc(2026, 11, 1),
        bookCount: _count(v182, 'SELECT COUNT(*) FROM epub_books'),
        statsCount: 0,
        videoBookCount: _count(v182, 'SELECT COUNT(*) FROM video_books'),
        audiobookCount: _count(v182, 'SELECT COUNT(*) FROM audiobooks'),
        gameCount: _count(v182, 'SELECT COUNT(*) FROM galgames'),
        progressCount: 0,
        srsNoteCount: 0,
        musicCount: 0,
      );
      v182.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      v182.close();
    }
    expect(v182States, greaterThan(0), reason: 'fixture 必须带章状态');

    Future<String> zip(String name) async {
      final String zipPath = p.join(tmp.path, name);
      final ZipFileEncoder enc = ZipFileEncoder()..create(zipPath);
      await enc.addFile(File(srcDb), fushiDatabaseFileName);
      final List<int> metaBytes = utf8.encode(jsonEncode(meta.toJson()));
      enc.addArchiveFile(
        ArchiveFile('backup_meta.json', metaBytes.length, metaBytes),
      );
      // 勾了「书」的包带着书目录树（摘要按目录出「书」开关）。
      final List<int> page = utf8.encode('<html></html>');
      enc.addArchiveFile(
        ArchiveFile('fushi_books/B1/text/ch0.html', page.length, page),
      );
      enc.close();
      return zipPath;
    }

    final BackupContentSummary summary =
        await BackupRestoreService.summarizeBackupFile(await zip('v182.zip'));
    expect(
      summary.countFor(BackupCategory.progress),
      v182States,
      reason: 'v182 清单的 progressCount 不是本版口径，必须窥探包内库现数章状态',
    );
    final Set<BackupCategory> preset = backupImportPresetCategories(
      const BackupImportPreset(mode: BackupImportMode.overwrite),
      summary,
    );
    expect(preset, contains(BackupCategory.progress));

    // 同一份库迁到当前 schema（测试开库上下文），再打成交给覆盖导入的包。
    final FushiDatabase migrate = FushiDatabase.forTestingDirectory(
      srcDir.path,
    );
    await migrate.customSelect('SELECT 1').get();
    await migrate.close();
    final int migratedStates;
    final sqlite.Database settled = sqlite.sqlite3.open(srcDb);
    try {
      migratedStates = _count(
        settled,
        'SELECT COUNT(*) FROM manga_chapter_states',
      );
      settled.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      settled.close();
    }
    expect(migratedStates, greaterThan(0));
    final String migratedZip = await zip('v182_migrated.zip');

    Future<int> importAndCount(String name, Set<BackupCategory> cats) async {
      final Directory dbDir = Directory(p.join(tmp.path, name))..createSync();
      await BackupRestoreService.restoreBackup(
        dbDirectory: dbDir.path,
        zipPath: migratedZip,
        categories: cats,
      );
      final FushiDatabase cur = FushiDatabase.forTestingDirectory(dbDir.path);
      try {
        return (await cur
                    .customSelect('SELECT COUNT(*) c FROM manga_chapter_states')
                    .getSingle())
                .data['c']
            as int;
      } finally {
        await cur.close();
      }
    }

    expect(
      await importAndCount('kept', preset),
      migratedStates,
      reason: '默认勾选下覆盖导入必须保留包里的章状态（v182 覆盖导入原样保留）',
    );
    // 对照：用户主动不勾「进度」时剥掉——证明剥离路径确实生效，上面的保留不是空跑。
    expect(
      await importAndCount(
        'stripped',
        preset.difference(<BackupCategory>{BackupCategory.progress}),
      ),
      0,
    );
  });

  test('清单行数只在按本版类别口径数出时算数', () {
    BackupMeta metaAt(int schemaVersion) => BackupMeta(
      appVersion: '1',
      schemaVersion: schemaVersion,
      createdAt: DateTime.utc(2026),
      bookCount: 0,
      statsCount: 0,
      videoBookCount: 0,
      audiobookCount: 0,
      gameCount: 0,
      progressCount: 0,
      srsNoteCount: 0,
      musicCount: 0,
    );
    final int since = backupCategoryRulesSince[BackupCategory.progress]!;

    // 旧口径的 0 不算数：窥探到的章状态照样出开关。
    final BackupContentSummary stale =
        BackupRestoreService.summarizeBackupEntries(
          const <String>['fushi.db'],
          metaAt(since - 1),
          dbProgressCount: 4,
        );
    expect(stale.countFor(BackupCategory.progress), 4);
    // 旧口径 + 窥探失败：未知按存在处理，覆盖导入不会把它当成未勾剥掉。
    final BackupContentSummary staleFailed =
        BackupRestoreService.summarizeBackupEntries(
          const <String>['fushi.db'],
          metaAt(since - 1),
          peekFailed: true,
        );
    expect(staleFailed.present, contains(BackupCategory.progress));
    // 本版口径的 0 是权威：不出开关，也不受窥探值影响。
    final BackupContentSummary current =
        BackupRestoreService.summarizeBackupEntries(
          const <String>['fushi.db'],
          metaAt(since),
          dbProgressCount: 4,
          peekFailed: true,
        );
    expect(current.has(BackupCategory.progress), isFalse);
    // 类别口径没变过的行数照旧信清单。
    expect(metaAt(1).currentRuleRowCount(BackupCategory.games), 0);
    expect(
      metaAt(since - 1).currentRuleRowCount(BackupCategory.progress),
      null,
    );
  });
}
