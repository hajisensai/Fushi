/// SRS 的存储装配：Rust 独占的库目录（`<数据库目录>`，新代库 `srs4.db` 在它里面；
/// docs/specs/2026-10-23-srs-rust-store.md、docs/specs/2026-11-15-srs-gen4-handoff.md §8.1）。一个进程一份，所有
/// profile 共用。读写一律是内核命令：写见 `SrsDbStore`，读见 srs_reads.dart。
library;

import 'dart:io';

import 'package:drift/drift.dart'
    show DatabaseConnectionUser, QueryRow, Variable;
import 'package:fushi_core/fushi_core.dart' show kLegacySrsTableDdl;
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/srs/srs_core_workers.dart';

// 两个库文件的名字定义在登记表旁边（`EngineStorageArea.srsDatabase` /
// `srsLegacyDatabase` 的落点就是它们），这里转出给既有的引用方。
export 'package:fushi_engine/foundation/storage_area.dart'
    show
        kSrsDatabaseFileName,
        kSrsGen4DatabaseFileName,
        kSrsGen4RollbackCopyPrefix;

/// 主库 `fushi.db` 里还留着协议 1 的 SRS 表（`srs_entities` 等）且有用户数据，库目录里却从没有过 SRS 库：这份数据还没
/// 搬进复习库。存储不打开（不建空库把它藏起来），由迁移页给「开始升级」：先 [srsImportLegacyMainDatabase]（导成协议 3
/// 库、逐表对拍、成功后删主库的表），再走换代迁移。导入成功之前主库里的表一行不动。
final class SrsLegacyMainDatabasePending implements Exception {
  const SrsLegacyMainDatabasePending();

  @override
  String toString() =>
      'SrsLegacyMainDatabasePending: fushi.db still holds protocol 1 SRS '
      'data that has not been imported yet; start the upgrade on the review '
      'page in the main window to import and migrate it';
}

/// 协议 1 主库表的导出文件（库目录里，[srsImportLegacyMainDatabase] 建、交给内核读、用完即删）。
const String kSrsProto1ExportFileName = 'srs1-export.db';

/// 协议 1 主库表 → 复习库（拍板 design-srs-proto1-main-db-import）：主库里有待搬的协议 1 数据
/// （[srsLegacyMainDatabasePending]）时，把 9 张表原样导出成 [kSrsProto1ExportFileName]（在 [db] 的连接上 ATTACH
/// 导出，SQLite 里流式复制，行按 rowid 顺序；Rust 绝不打开主库），交内核 `gen4_proto1_import` 分页写成目录里的协议 3
/// `srs.db` 并逐表对拍（[SrsGen4Migration.importProtocol1]，store/gen4/proto1.rs），提交之后一个事务删掉主库的表。
/// 之后目录处在「要迁移」，调用方接着跑换代迁移（它补完协议 3 的收尾、做自己的对拍）。
///
/// 回这次是否真的导入了（false = 没有待搬的数据：没有旧表、只有空表 / 内置行（顺手删表），或目录里已有 SRS 库）。
/// 内核报错（对拍不过、目录里已有库、换代锁被别人拿着）原样抛出，主库的表不动、导出文件删掉。
Future<bool> srsImportLegacyMainDatabase({
  required DatabaseConnectionUser db,
  required String directory,
  String? libraryPath,
}) async {
  if (!await srsLegacyMainDatabasePending(db: db, directory: directory)) {
    return false;
  }
  final String export = p.join(directory, kSrsProto1ExportFileName);
  _deleteDatabaseFiles(export);
  try {
    await _exportLegacyMainTables(db, export);
    await SrsGen4Migration.importProtocol1(
      directory,
      source: export,
      libraryPath: libraryPath,
    );
  } finally {
    _deleteDatabaseFiles(export);
  }
  await _dropLegacyMainTables(db);
  return true;
}

/// 把 [db] 里协议 1 的表（[kLegacySrsTableDdl] 登记的、实际存在的）原样复制进新文件 [path]：表名、列名与值不变，
/// 行按主库 rowid 顺序。
Future<void> _exportLegacyMainTables(
  DatabaseConnectionUser db,
  String path,
) async {
  const String alias = 'srs1_export';
  await db.customStatement('ATTACH DATABASE ? AS $alias', <Object?>[path]);
  try {
    for (final String table in kLegacySrsTableDdl.keys) {
      if (!await _tableExists(db, table)) continue;
      await db.customStatement(
        'CREATE TABLE $alias.$table AS SELECT * FROM main.$table ORDER BY rowid',
      );
    }
  } finally {
    await db.customStatement('DETACH DATABASE $alias');
  }
}

/// 删掉 SQLite 文件 [path] 与它的 -wal / -shm / -journal（不在的跳过）。
void _deleteDatabaseFiles(String path) {
  for (final String suffix in const <String>['', '-wal', '-shm', '-journal']) {
    final File f = File('$path$suffix');
    if (f.existsSync()) f.deleteSync();
  }
}

/// 打开的 SRS 存储。
class SrsStorage {
  SrsStorage._(this.core, this.directory);

  /// Rust 侧句柄（连接、事务、全部读写命令）。
  final SrsCore core;

  /// 库目录（`<数据库目录>`）。
  final String directory;

  Future<void>? _closing;

  /// [directory] 下的协议 3 库路径（封存的旧库 / 迁移来源）。
  static String legacyPathIn(String directory) =>
      EngineStorageArea.srsLegacyDatabase.pathUnder(directory);

  /// [directory] 下的新代库路径。
  static String gen4PathIn(String directory) =>
      EngineStorageArea.srsDatabase.pathUnder(directory);

  /// 打开 [directory] 的新代库（[mode] 缺省 Primary：全新安装时建空库）。打开本身一律在后台 isolate（见
  /// [SrsCore.openInBackground]）。
  ///
  /// 库目录处在某个代际状态（要迁移 / 别的进程在迁移 / 旁边有没迁移的旧库）时抛 [SrsStoreOpenBlocked] 的子类，
  /// 由调用方给迁移页 / 恢复页（交接说明 §8.1），这里不自动迁移。
  ///
  /// [legacy]（只有主进程传）：主库连接。主库里还留着协议 1 的 SRS 数据、而库目录里从没有过 SRS 库时抛
  /// [SrsLegacyMainDatabasePending]（不建空库把那些数据藏起来；导入由迁移页的「开始升级」做，
  /// [srsImportLegacyMainDatabase]）。
  static Future<SrsStorage> open({
    required String directory,
    SrsOpenMode mode = SrsOpenMode.primary,
    DatabaseConnectionUser? legacy,
  }) async {
    if (legacy != null &&
        await srsLegacyMainDatabasePending(db: legacy, directory: directory)) {
      throw const SrsLegacyMainDatabasePending();
    }
    final SrsCore core = await SrsCore.openInBackground(directory, mode: mode);
    try {
      // 查询道的 worker 上限 = 内核只读连接池的上限（按核数算，只在 Rust 里算一次；这一下只读一个数，不碰库）。
      SrsCoreWorkers.of(
        core.libraryPath,
      ).setQueryConcurrency(core.readConcurrency);
      return SrsStorage._(core, directory);
    } on Object {
      await _closeCore(core);
      rethrow;
    }
  }

  /// 关 Rust 连接（幂等）。调用那一刻起之后到达的命令（含已经排队的 worker 命令）报「已关闭」，在途命令被取消
  /// （批次边界退出、整笔回滚、报「已关闭」）；等它们退出、关连接在后台 isolate 里做（[SrsCore.close]），Future
  /// 完成时连接已关。
  Future<void> close() => _closing ??= _closeCore(core);

  /// 关 Rust 连接，并让内核命令 worker 丢掉为这个句柄包的 [SrsCore]（srs_core_workers.dart：换 profile / 覆盖恢复
  /// 反复开关库时不越攒越多）。
  static Future<void> _closeCore(SrsCore core) async {
    final int address = core.address;
    final String? libraryPath = core.libraryPath;
    await core.close();
    SrsCoreWorkers.of(libraryPath).forget(address);
  }

  bool get isClosed => _closing != null;
}

/// 主库里还留着协议 1 的 SRS 表（`srs_entities`），而库目录里既没有协议 3 的 `srs.db` 也没有新代库：这份数据从没
/// 搬进过 SRS 库。搬迁（旧版本的，与 [srsImportLegacyMainDatabase]）成功后会删掉主库里的表；搬过、只是删表没成功的，
/// 目录里一定有 `srs.db`（搬迁标记与数据同一个事务提交进去，导入的提交点是改名成 `srs.db`）。
///
/// 只有旧表里**真有用户数据**（笔记 / 卡片 / 复习记录）才算待搬。主库迁移阶梯在 `from < 117` 时给每个老库都建出
/// 这些表（fushi_core `kLegacySrsV117Tables`），从没用过复习的用户表是空的，至多有引擎按 profile uid 派生的内置行
/// （profile / 牌组 / 笔记类型，不算用户数据，与备份的 `srsUserNoteCount` 同一判据）；旧版搬迁入口删掉之后，这类
/// 用户会被永远挡在复习外面（BUG-5834，反馈 6Hgyqg-wwm）。没有用户数据时这里直接删掉旧表（旧版搬迁对这种库做的也是
/// 「标记无数据 + 删表」），返回 false 让新代照常建库。
Future<bool> srsLegacyMainDatabasePending({
  required DatabaseConnectionUser db,
  required String directory,
}) async {
  if (File(SrsStorage.legacyPathIn(directory)).existsSync() ||
      File(SrsStorage.gen4PathIn(directory)).existsSync()) {
    return false;
  }
  final List<QueryRow> rows = await db
      .customSelect(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'srs_entities'",
      )
      .get();
  if (rows.isEmpty) return false;
  if (await _legacyMainHoldsUserData(db)) return true;
  await _dropLegacyMainTables(db);
  return false;
}

/// 协议 1 旧表里有没有用户数据：`note` / `card` 实体或任何一条复习记录。
Future<bool> _legacyMainHoldsUserData(DatabaseConnectionUser db) async {
  final bool hasLogs = await _tableExists(db, 'srs_review_logs');
  final List<QueryRow> rows = await db
      .customSelect(
        "SELECT 1 FROM srs_entities WHERE kind IN ('note', 'card') "
        '${hasLogs ? 'UNION ALL SELECT 1 FROM srs_review_logs ' : ''}'
        'LIMIT 1',
      )
      .get();
  return rows.isNotEmpty;
}

Future<bool> _tableExists(DatabaseConnectionUser db, String name) async =>
    (await db
            .customSelect(
              "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
              variables: <Variable<Object>>[Variable<String>(name)],
            )
            .get())
        .isNotEmpty;

/// 删掉主库里协议 1 的全部 SRS 表（[kLegacySrsTableDdl] 登记的那 9 张，连同索引），一个事务。
Future<void> _dropLegacyMainTables(DatabaseConnectionUser db) =>
    db.transaction(() async {
      for (final String table in kLegacySrsTableDdl.keys) {
        await db.customStatement('DROP TABLE IF EXISTS $table');
      }
    });
