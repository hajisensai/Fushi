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
/// [backupCategoryRulesSince]），否则窥探：包内库先用导入同一个开库入口迁到当前 schema，
/// 再按本版口径现数（复审第 5 轮：不迁就数不到 v183 才从偏好键搬进表的有声书 / 朗读进度）。
///
/// 摘要走 v182 原包两遍：生产开库上下文（第 3 批各段落齐之前拒绝升级真实旧库 → 窥探失败
/// → 未知按存在处理）与测试开库上下文（迁移成功 → 按本版口径现数）。覆盖导入那一步交给
/// `restoreBackup` 的包内库先用测试开库上下文迁到当前 schema（与
/// `migration_import_v182_counts_test.dart` 同一处理，PendingSegment 清空后去掉预迁那一步，
/// 见 BUG-5795）。
/// v3.4.2 的 table_rules 里跟「进度」走的表（导出不勾进度时整表清空）。
const List<String> _v182ProgressTables = <String>[
  'bookmarks',
  'media_open_history',
  'reader_positions',
  'web_browser_bookmarks',
  'web_browser_history',
];

/// 在 [dir] 下用 v182 fixture 建一份 v182 形状的主库，执行 [shape] 改成某种导出形态。
String _buildV182Db(Directory dir, void Function(sqlite.Database db) shape) {
  dir.createSync(recursive: true);
  final String dbPath = p.join(dir.path, fushiDatabaseFileName);
  final sqlite.Database db = sqlite.sqlite3.open(dbPath);
  try {
    loadDump(db, _v182Fixture.readAsStringSync());
    shape(db);
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    db.close();
  }
  return dbPath;
}

/// v182 清单：各类别行数齐全（不触发「字段缺失」的窥探），progressCount 由调用方按 v3.4.2
/// 口径给。
BackupMeta _v182Meta(String dbPath, {required int progressCount}) {
  final sqlite.Database db = sqlite.sqlite3.open(dbPath);
  try {
    return BackupMeta(
      appVersion: '3.4.2',
      schemaVersion: 182,
      createdAt: DateTime.utc(2026, 11, 1),
      bookCount: _count(db, 'SELECT COUNT(*) FROM epub_books'),
      statsCount: 0,
      videoBookCount: _count(db, 'SELECT COUNT(*) FROM video_books'),
      audiobookCount: _count(db, 'SELECT COUNT(*) FROM audiobooks'),
      gameCount: _count(db, 'SELECT COUNT(*) FROM galgames'),
      progressCount: progressCount,
      srsNoteCount: 0,
      musicCount: 0,
    );
  } finally {
    db.close();
  }
}

/// 把 [dbPath] 与 [meta] 打成备份包（带一个书目录树，摘要按目录出「书」开关）。
Future<String> _zip(String zipPath, String dbPath, BackupMeta meta) async {
  final ZipFileEncoder enc = ZipFileEncoder()..create(zipPath);
  await enc.addFile(File(dbPath), fushiDatabaseFileName);
  final List<int> metaBytes = utf8.encode(jsonEncode(meta.toJson()));
  enc.addArchiveFile(
    ArchiveFile('backup_meta.json', metaBytes.length, metaBytes),
  );
  final List<int> page = utf8.encode('<html></html>');
  enc.addArchiveFile(
    ArchiveFile('fushi_books/B1/text/ch0.html', page.length, page),
  );
  enc.close();
  return zipPath;
}

/// 用测试开库上下文把 [dbPath] 就地迁到当前 schema，返回本版规则里跟「进度」走的各表行数。
Future<Map<String, int>> _migrateAndCountProgress(String dbPath) async {
  final FushiDatabase migrate = FushiDatabase.forTestingDirectory(
    p.dirname(dbPath),
  );
  await migrate.customSelect('SELECT 1').get();
  await migrate.close();
  final sqlite.Database db = sqlite.sqlite3.open(dbPath);
  try {
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    return <String, int>{
      for (final String t in backupTablesFollowing(BackupCategory.progress))
        t: _count(db, 'SELECT COUNT(*) FROM $t'),
    };
  } finally {
    db.close();
  }
}

/// 覆盖导入 [zipPath]（勾 [cats]）到新目录，返回 [tables] 各表落地行数。
Future<Map<String, int>> _importAndCount(
  Directory tmp,
  String name,
  String zipPath,
  Set<BackupCategory> cats,
  Iterable<String> tables,
) async {
  final Directory dbDir = Directory(p.join(tmp.path, name))..createSync();
  await BackupRestoreService.restoreBackup(
    dbDirectory: dbDir.path,
    zipPath: zipPath,
    categories: cats,
  );
  final FushiDatabase cur = FushiDatabase.forTestingDirectory(dbDir.path);
  try {
    return <String, int>{
      for (final String t in tables)
        t:
            (await cur.customSelect('SELECT COUNT(*) c FROM $t').getSingle())
                    .data['c']
                as int,
    };
  } finally {
    await cur.close();
  }
}

int _sum(Map<String, int> counts) =>
    counts.values.fold<int>(0, (int a, int b) => a + b);

int _prefixCount(sqlite.Database db, String prefix) =>
    db
            .select(
              'SELECT COUNT(*) FROM preferences '
              'WHERE substr(key, 1, length(?1)) = ?1',
              <Object?>[prefix],
            )
            .first
            .values
            .first
        as int;

/// 读包摘要，包内库按测试开库上下文迁（[BackupRestoreService.debugBackupBlobHostContext]，与
/// 覆盖 / 合并导入同一个换上下文的口子）：第 3 批各段落齐前生产上下文拒绝升级真实旧库，借它
/// 走通迁移成功的分支。
Future<BackupContentSummary> _summarizeWithTestContext(String zipPath) async {
  BackupRestoreService.debugBackupBlobHostContext = (StorageRootTable _) =>
      DatabaseHostContext.forTests();
  try {
    return await BackupRestoreService.summarizeBackupFile(zipPath);
  } finally {
    BackupRestoreService.debugBackupBlobHostContext = null;
  }
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_v182_chapter_states_');
  });

  tearDown(() => cleanupTempDir(tmp));

  test('v182 不勾进度的包：摘要出「进度」开关，默认覆盖导入保留章状态', () async {
    // v182 不勾「进度」的导出：跟进度走的表被清空，章状态随「书」留在包里。
    final String srcDb = _buildV182Db(Directory(p.join(tmp.path, 'src')), (
      sqlite.Database db,
    ) {
      for (final String table in _v182ProgressTables) {
        db.execute('DELETE FROM $table');
      }
    });
    final sqlite.Database probe = sqlite.sqlite3.open(srcDb);
    final int v182States;
    try {
      v182States = _count(probe, 'SELECT COUNT(*) FROM manga_chapter_states');
    } finally {
      probe.close();
    }
    expect(v182States, greaterThan(0), reason: 'fixture 必须带章状态');
    // v182 口径的 progressCount 只数 reader_positions / bookmarks（= 0），不数章状态。
    final BackupMeta meta = _v182Meta(srcDb, progressCount: 0);
    final String rawZip = await _zip(p.join(tmp.path, 'v182.zip'), srcDb, meta);

    // 生产开库上下文：迁移成功则现数，段未齐被拒则按未知处理——两种结果都必须出开关。
    final BackupContentSummary summary =
        await BackupRestoreService.summarizeBackupFile(rawZip);
    expect(
      summary.has(BackupCategory.progress),
      isTrue,
      reason: 'v182 清单的 progressCount 不是本版口径，不能当成「没有进度」',
    );
    final Set<BackupCategory> preset = backupImportPresetCategories(
      const BackupImportPreset(mode: BackupImportMode.overwrite),
      summary,
    );
    expect(preset, contains(BackupCategory.progress));

    // 同一份库迁到当前 schema（测试开库上下文），再打成交给覆盖导入的包。
    final Map<String, int> migrated = await _migrateAndCountProgress(srcDb);
    final int migratedStates = migrated['manga_chapter_states']!;
    expect(migratedStates, greaterThan(0));

    // 测试开库上下文窥探：迁移走通，按本版口径现数（= 迁移后跟进度走的各表合计）。
    final BackupContentSummary counted = await _summarizeWithTestContext(
      rawZip,
    );
    expect(counted.countFor(BackupCategory.progress), _sum(migrated));

    final String migratedZip = await _zip(
      p.join(tmp.path, 'v182_migrated.zip'),
      srcDb,
      meta,
    );
    const List<String> states = <String>['manga_chapter_states'];
    expect(
      await _importAndCount(tmp, 'kept', migratedZip, preset, states),
      <String, int>{'manga_chapter_states': migratedStates},
      reason: '默认勾选下覆盖导入必须保留包里的章状态（v182 覆盖导入原样保留）',
    );
    // 对照：用户主动不勾「进度」时剥掉——证明剥离路径确实生效，上面的保留不是空跑。
    expect(
      await _importAndCount(
        tmp,
        'stripped',
        migratedZip,
        preset.difference(<BackupCategory>{BackupCategory.progress}),
        states,
      ),
      <String, int>{'manga_chapter_states': 0},
    );
  });

  test('v182 只有偏好键进度的包：窥探迁库后数到有声书 / 朗读进度，默认覆盖导入完整保留', () async {
    // 复审第 5 轮：纯有声书 / 朗读用户的 v182 进度只在偏好键（audiobook_pos_* / tts_resume_*）
    // 里，v183 才搬进 audiobook_progress / tts_resume_points。窥探若拿本版表名去数没迁的
    // 旧库就数到 0 → 不出开关 → 覆盖导入把迁出来的进度表整表剥掉。
    int abPosKeys = 0;
    int ttsKeys = 0;
    final String srcDb = _buildV182Db(Directory(p.join(tmp.path, 'src')), (
      sqlite.Database db,
    ) {
      for (final String table in <String>[
        ..._v182ProgressTables,
        'manga_chapter_states',
      ]) {
        db.execute('DELETE FROM $table');
      }
      abPosKeys = _prefixCount(db, 'audiobook_pos_');
      ttsKeys = _prefixCount(db, 'tts_resume_');
    });
    expect(abPosKeys, greaterThan(0), reason: 'fixture 必须带有声书位置键');
    expect(ttsKeys, greaterThan(0), reason: 'fixture 必须带朗读续读键');
    // v3.4.2 导出侧 _countProgressRows 把 audiobook_pos_% 算进 progressCount。
    final BackupMeta meta = _v182Meta(srcDb, progressCount: abPosKeys);
    final String rawZip = await _zip(p.join(tmp.path, 'v182.zip'), srcDb, meta);

    final BackupContentSummary summary =
        await BackupRestoreService.summarizeBackupFile(rawZip);
    expect(summary.has(BackupCategory.progress), isTrue);
    final Set<BackupCategory> preset = backupImportPresetCategories(
      const BackupImportPreset(mode: BackupImportMode.overwrite),
      summary,
    );
    expect(preset, contains(BackupCategory.progress));

    final Map<String, int> migrated = await _migrateAndCountProgress(srcDb);
    expect(migrated['audiobook_progress'], greaterThan(0));
    expect(migrated['tts_resume_points'], greaterThan(0));

    final BackupContentSummary counted = await _summarizeWithTestContext(
      rawZip,
    );
    expect(
      counted.countFor(BackupCategory.progress),
      _sum(migrated),
      reason: '窥探必须先把包内库迁到当前 schema，再按本版口径数',
    );

    final String migratedZip = await _zip(
      p.join(tmp.path, 'v182_migrated.zip'),
      srcDb,
      meta,
    );
    const List<String> moved = <String>[
      'audiobook_progress',
      'tts_resume_points',
    ];
    expect(
      await _importAndCount(tmp, 'kept', migratedZip, preset, moved),
      <String, int>{
        'audiobook_progress': migrated['audiobook_progress']!,
        'tts_resume_points': migrated['tts_resume_points']!,
      },
      reason: '默认勾选下覆盖导入必须完整保留迁出来的有声书 / 朗读进度',
    );
    expect(
      await _importAndCount(
        tmp,
        'stripped',
        migratedZip,
        preset.difference(<BackupCategory>{BackupCategory.progress}),
        moved,
      ),
      <String, int>{'audiobook_progress': 0, 'tts_resume_points': 0},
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
