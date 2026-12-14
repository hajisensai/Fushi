import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart'
    show InvariantError, createScratchTemp, parseContract, runIsolateWithRoots;
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// 跨包名迁移（Hibiki → Fushi）单批次清单。
///
/// 设计（改名迁移计划 P1-2）：导出侧为每个批次归档生成一份 JSON 清单，导入侧
/// （Fushi）在解包前后据此逐项校验，**任一项不符即判该批失败、保留中转文件、
/// 绝不进入卸载流程**。
///
/// v1 完整性模型（对计划的显式偏差，理由见迁移计划 §P1-2 更新）：
/// - 归档级 `size` + `sha256`（防中转目录截断/损坏/被第三方改动）——不做逐
///   entry 哈希：archive 3.x 逐 entry 取 content 需整块载入内存，书籍/有声书
///   批次可达 GB 级；整档哈希对传输完整性的防护等价。
/// - DB 批次另带 [tableCounts]（对计划列出的 14 张表逐表 COUNT，导出方 schema 口径）；
///   导入合并后的行数校验按迁到当前 schema 的合并源现数（见 [tableCounts]）。
class MigrationManifest {
  const MigrationManifest({
    required this.version,
    required this.batch,
    required this.sourcePackage,
    required this.sourceAppVersion,
    required this.sourceSchemaVersion,
    required this.createdAt,
    required this.archiveSize,
    required this.archiveSha256,
    required this.tableCounts,
  });

  /// 清单格式版本；当前恒为 [currentVersion]。
  final int version;

  /// 批次名（`MigrationBatch.name`）。
  final String batch;

  /// 导出方包名（`app.fushi.reader`；用于导入侧甄别来源）。
  final String sourcePackage;

  /// 导出方 app 版本字符串。
  final String sourceAppVersion;

  /// 导出方 DB schema 版本；不含 DB 的批次为 null。
  final int? sourceSchemaVersion;

  /// 导出完成时刻（epoch 毫秒）。
  final int createdAt;

  /// 归档字节数。
  final int archiveSize;

  /// 归档整文件 SHA-256（十六进制小写）。
  final String archiveSha256;

  /// DB 内受核对表的行数（仅含 DB 的批次非空），按**导出方 schema**（[sourceSchemaVersion]）数。
  ///
  /// 只是导出方的记录，导入侧不拿它当合并后的下限：合并输入是迁到当前 schema 的副本，
  /// 迁移会删行、搬表，下限按那份副本现数（`MigrationImporter.aggregateExpectedCounts`）。
  final Map<String, int> tableCounts;

  static const int currentVersion = 1;

  /// 计划 P1-2 点名的行数核对表（SQL 表名）。导出方 schema 缺某表时跳过该表
  /// （老版本升级路径），导入侧只比对双方都有的键。
  ///
  /// 只增不减：旧包的清单缺新加的表不受影响（[diffTableCounts] 只比双方都有的键），
  /// 导入侧的下限按迁移后的合并源现数。进度落在哪张表，哪张表就得在这里——
  /// `manga_chapter_states` 自 v183 起承载全部漫画进度（L1 把本地卷的书级
  /// `reader_positions` 行搬成 `fushi:volume` 章状态），不核对它，合并丢了漫画进度也判通过。
  static const List<String> countedTables = <String>[
    'epub_books',
    'video_books',
    'reader_positions',
    'manga_chapter_states',
    'bookmarks',
    'reading_statistics',
    'reading_hourly_logs',
    'video_watch_statistics',
    'mining_statistics',
    'mined_sentences',
    'favorite_words',
    'profiles',
    'profile_settings',
    'media_type_profiles',
    'book_profiles',
    'language_profiles',
  ];

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'batch': batch,
    'sourcePackage': sourcePackage,
    'sourceAppVersion': sourceAppVersion,
    'sourceSchemaVersion': sourceSchemaVersion,
    'createdAt': createdAt,
    'archiveSize': archiveSize,
    'archiveSha256': archiveSha256,
    'tableCounts': tableCounts,
  };

  factory MigrationManifest.fromJson(Map<String, Object?> json) {
    final Object? counts = json['tableCounts'];
    return MigrationManifest(
      version: (json['version'] as num).toInt(),
      batch: json['batch'] as String,
      sourcePackage: json['sourcePackage'] as String,
      sourceAppVersion: json['sourceAppVersion'] as String,
      sourceSchemaVersion: (json['sourceSchemaVersion'] as num?)?.toInt(),
      createdAt: (json['createdAt'] as num).toInt(),
      archiveSize: (json['archiveSize'] as num).toInt(),
      archiveSha256: json['archiveSha256'] as String,
      tableCounts: counts is Map
          ? counts.map(
              (Object? k, Object? v) =>
                  MapEntry<String, int>(k as String, (v as num).toInt()),
            )
          : const <String, int>{},
    );
  }

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());

  static MigrationManifest decode(String text) =>
      MigrationManifest.fromJson(json.decode(text) as Map<String, Object?>);

  /// 流式计算文件 SHA-256（十六进制小写），不整块载入内存。
  ///
  /// 在后台 isolate 里算：纯 Dart 的 SHA-256 对一份 11 GB 的库归档要跑好几分钟
  /// （导入侧注释实测 ~7 分钟），留在 UI isolate 上就是整段时间界面无响应。
  /// 路径与结果都是字符串，可跨 isolate 传。
  static Future<String> sha256OfFile(File file) {
    final String path = file.path;
    return runIsolateWithRoots(() => ffcSha256FileSync(path));
  }

  /// 对归档做完整性校验（size + sha256）；一致返回空列表，否则返回人类可读的
  /// 差异描述（导入侧直接展示/记日志）。
  Future<List<String>> verifyArchive(File archive) async {
    final List<String> problems = <String>[];
    if (!archive.existsSync()) {
      return <String>['归档不存在: ${archive.path}'];
    }
    final int size = await archive.length();
    if (size != archiveSize) {
      problems.add('归档字节数不符: 期望 $archiveSize 实际 $size');
    }
    final String digest = await sha256OfFile(archive);
    if (digest != archiveSha256) {
      problems.add('归档 SHA-256 不符: 期望 $archiveSha256 实际 $digest');
    }
    return problems;
  }

  /// 与导入后重算的行数逐键比对（只比双方都有的表，见 [countedTables] 说明）；
  /// 一致返回空列表。
  List<String> diffTableCounts(Map<String, int> actual) {
    final List<String> problems = <String>[];
    for (final MapEntry<String, int> e in tableCounts.entries) {
      final int? got = actual[e.key];
      if (got == null) continue;
      if (got != e.value) {
        problems.add('表 ${e.key} 行数不符: 期望 ${e.value} 实际 $got');
      }
    }
    return problems;
  }

  /// 打开一个 SQLite 库并对 [countedTables] 里存在的表逐表 COUNT。
  ///
  /// [dbPath] 必须是**未被占用**的库文件（导出复制件 / 导入落地件）。
  static Map<String, int> countTablesInDb(String dbPath) {
    final sqlite.Database db = sqlite.sqlite3.open(
      dbPath,
      mode: sqlite.OpenMode.readOnly,
    );
    try {
      final Set<String> existing = db
          .select("SELECT name FROM sqlite_master WHERE type='table'")
          .map(
            (sqlite.Row r) => parseContract(
              'sqlite_master.name',
              r,
              (reply) => reply['name'] as String,
            ),
          )
          .toSet();
      final Map<String, int> counts = <String, int>{};
      for (final String table in countedTables) {
        if (!existing.contains(table)) continue;
        final sqlite.ResultSet rs = db.select(
          'SELECT COUNT(*) AS c FROM "$table"',
        );
        counts[table] = _singleInt(rs, 'COUNT(*) of $table');
      }
      return counts;
    } finally {
      db.dispose();
    }
  }

  /// 只有一行一列整数的查询结果（`COUNT(*)`、`PRAGMA user_version`）：SQLite 恒给出这一形状，
  /// 不符是驱动契约破了（编程错误）。按行的形状取，不用 `.first`（空结果是 `StateError`，
  /// 解析层接不住）。
  static int _singleInt(sqlite.ResultSet rs, String what) => switch (rs.rows) {
    [[final int value]] => value,
    _ => throw InvariantError('$what: expected one integer, got ${rs.rows}'),
  };

  /// 读取 SQLite 库的 `PRAGMA user_version`（Drift schema 版本落在这里）。
  static int schemaVersionOfDb(String dbPath) {
    final sqlite.Database db = sqlite.sqlite3.open(
      dbPath,
      mode: sqlite.OpenMode.readOnly,
    );
    try {
      return _singleInt(
        db.select('PRAGMA user_version'),
        'PRAGMA user_version',
      );
    } finally {
      db.dispose();
    }
  }

  /// 归档里主库条目的候选名：Fushi 侧新归档（复用 BackupService.createBackup）
  /// 条目名是 `fushi.db`；老 Hibiki app 导出的迁移归档条目名是 `hibiki.db`
  /// （老包已发布、wire 冻结，属「读旧数据的迁移代码」豁免）。新名优先。
  static const List<String> _dbEntryNames = <String>['fushi.db', 'hibiki.db'];

  /// 从批次归档提取 DB（若含）并计算行数/版本。返回 (tableCounts,
  /// schemaVersion)；归档不含任何 [_dbEntryNames] 条目时返回空表 + null。
  ///
  /// 单独解出 DB entry 到临时目录再打开（DB 通常几十 MB，可接受）。
  static Future<(Map<String, int>, int?)> countsFromArchive(
    String archivePath,
  ) async {
    final InputFileStream input = InputFileStream(archivePath);
    Directory? tmp;
    try {
      final Archive zip = ZipDecoder().decodeBuffer(input);
      final ArchiveFile? entry = zip.files.cast<ArchiveFile?>().firstWhere(
        (ArchiveFile? f) => _dbEntryNames.contains(f!.name),
        orElse: () => null,
      );
      if (entry == null) return (const <String, int>{}, null);
      tmp = await createScratchTemp('fushi_migration_manifest_');
      final String dbPath = p.join(tmp.path, entry.name);
      final OutputFileStream out = OutputFileStream(dbPath);
      writeZipEntryStreaming(entry, out);
      await out.close();
      return (countTablesInDb(dbPath), schemaVersionOfDb(dbPath));
    } finally {
      await input.close();
      if (tmp != null) {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// 为已写好的批次归档生成清单（真相来自归档本身，不依赖导出时活库状态）。
  static Future<MigrationManifest> computeForArchive({
    required String archivePath,
    required String batchName,
    required String sourcePackage,
    required String sourceAppVersion,
    required int nowMs,
    bool archiveContainsDb = false,
  }) async {
    final File archive = File(archivePath);
    final int size = await archive.length();
    final String digest = await sha256OfFile(archive);
    Map<String, int> counts = const <String, int>{};
    int? schemaVersion;
    if (archiveContainsDb) {
      (counts, schemaVersion) = await countsFromArchive(archivePath);
    }
    return MigrationManifest(
      version: currentVersion,
      batch: batchName,
      sourcePackage: sourcePackage,
      sourceAppVersion: sourceAppVersion,
      sourceSchemaVersion: schemaVersion,
      createdAt: nowMs,
      archiveSize: size,
      archiveSha256: digest,
      tableCounts: counts,
    );
  }
}
