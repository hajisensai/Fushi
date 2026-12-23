// 「哪几张表变过」的修订号：按表失效的读缓存（统计事实面）据此只在自己读过的表变化时
// 作废。`total_changes()` 只说「这条连接写过点什么」，偏好 / 阅读位置这类与统计无关的写入
// 也会让它变，靠它失效的缓存在 app 用着的时候几乎留不住。
//
// 与视频库日志（`database_video_scrape_journal.part.dart`）同一手法：本连接的 TEMP 表 +
// TEMP 触发器。触发器挂在 SQLite 层，任何写入路径（DAO、customStatement、外键级联、
// ATTACH 合并）都逃不掉，不靠写出口打点；TEMP 对象不进 schema、不进备份。
//
// 修订号取写入时的 `total_changes()`，不是自增计数：TEMP 表的内容随事务回滚，
// 自增号回滚后会被下一次写入重新发出，事务里读走的未提交内容就会冒充新内容；
// `total_changes()` 不回滚、每条写语句都往前走，同一个号只对应一份内容。
//
// 别的连接 / 进程（Android 查词弹窗、复习写入宿主）的写入不经过这条连接的触发器，
// SQLite 只给得出「有人提交过」（`PRAGMA data_version`），不知道是哪张表，变了就当
// 全部表都变了。
part of 'database.dart';

/// [FushiDatabase.readTableRevisions] 的一次结果。
class TableRevisions {
  const TableRevisions({
    required this.epoch,
    required this.dataVersion,
    required this.byTable,
  });

  /// 这一份修订号的身份：连接重开后 TEMP 对象重装、`total_changes()` 从头计，换新。
  final int epoch;

  /// 别的连接 / 进程提交过就变。
  final int dataVersion;

  /// 表名 → 修订号。
  final Map<String, int> byTable;

  /// 从 [other] 到这一次之间，[tables] 是否一张都没变过。没跟踪到的表当作变过。
  bool unchangedSince(TableRevisions other, Iterable<String> tables) =>
      epoch == other.epoch &&
      dataVersion == other.dataVersion &&
      tables.every((String table) {
        final int? revision = byTable[table];
        return revision != null && revision == other.byTable[table];
      });

  @override
  String toString() => 'TableRevisions($epoch, $dataVersion, $byTable)';
}

const String _kTableRevisionsTable = 'fushi_table_revisions';
const String _kTableRevisionTriggerPrefix = 'fushi_rev_';
const List<String> _kTableRevisionOps = <String>['insert', 'update', 'delete'];

mixin _FushiDbTableRevisions on _$FushiDatabase {
  /// [tables] 此刻的修订号；还没跟踪的表先装上触发器（装上之前的变化不可知，按变过算）。
  ///
  /// 消费方在**发起读取之前**取：读取期间的写入会让下一次比对不等，不会漏。
  Future<TableRevisions> readTableRevisions(Set<String> tables) async {
    if (!await _tableRevisionsTracked(tables)) {
      await transaction(() => _trackTableRevisions(tables));
    }
    int epoch = 0;
    int dataVersion = 0;
    final Map<String, int> byTable = <String, int>{};
    for (final QueryRow row in await customSelect(
      'SELECT name, rev, v.data_version AS dv '
      'FROM temp.$_kTableRevisionsTable, pragma_data_version() AS v',
    ).get()) {
      dataVersion = row.read<int>('dv');
      final String name = row.read<String>('name');
      final int rev = row.read<int>('rev');
      if (name.isEmpty) {
        epoch = rev;
      } else {
        byTable[name] = rev;
      }
    }
    return TableRevisions(
      epoch: epoch,
      dataVersion: dataVersion,
      byTable: byTable,
    );
  }

  /// 每张表的三个触发器都在。按触发器认而不是按登记行认：表被重建
  /// （`DROP` + `RENAME`）时 SQLite 连带删掉它的触发器，那之后登记行就不再更新了。
  Future<bool> _tableRevisionsTracked(Set<String> tables) async {
    final Set<String> present = <String>{
      for (final QueryRow row in await customSelect(
        "SELECT name FROM sqlite_temp_master WHERE type = 'trigger' "
        "AND name GLOB '$_kTableRevisionTriggerPrefix*'",
      ).get())
        row.read<String>('name'),
    };
    return tables.every(
      (String table) => _kTableRevisionOps.every(
        (String op) => present.contains(_tableRevisionTrigger(table, op)),
      ),
    );
  }

  static String _tableRevisionTrigger(String table, String op) =>
      '$_kTableRevisionTriggerPrefix${table}_$op';

  Future<void> _trackTableRevisions(Set<String> tables) async {
    await customStatement(
      'CREATE TEMP TABLE IF NOT EXISTS $_kTableRevisionsTable '
      '(name TEXT PRIMARY KEY, rev INTEGER NOT NULL) WITHOUT ROWID',
    );
    // 装上的时刻（微秒）：重装 / 重开连接后必然不同，且取负不与触发器写下的
    // `total_changes()` 相撞。
    final int installed = -DateTime.now().microsecondsSinceEpoch;
    await customStatement(
      'INSERT OR IGNORE INTO temp.$_kTableRevisionsTable (name, rev) '
      "VALUES ('', ?)",
      <Object>[installed],
    );
    for (final String table in tables) {
      assert(
        allTables.any(
          (TableInfo<Table, Object?> t) => t.actualTableName == table,
        ),
        'unknown table $table',
      );
      bool complete = true;
      for (final String op in _kTableRevisionOps) {
        final String trigger = _tableRevisionTrigger(table, op);
        final bool exists = (await customSelect(
          'SELECT 1 FROM sqlite_temp_master WHERE name = ?',
          variables: <Variable<Object>>[Variable<String>(trigger)],
        ).get()).isNotEmpty;
        if (exists) continue;
        complete = false;
        // 触发器体里不许写库名限定；TEMP 表先于主库解析，指的就是它。
        await customStatement(
          'CREATE TEMP TRIGGER $trigger '
          'AFTER ${op.toUpperCase()} ON main.$table BEGIN '
          'UPDATE $_kTableRevisionsTable SET rev = total_changes() '
          "WHERE name = '$table'; END",
        );
      }
      if (complete) continue;
      await customStatement(
        'INSERT OR REPLACE INTO temp.$_kTableRevisionsTable (name, rev) '
        'VALUES (?, ?)',
        <Object>[table, installed],
      );
    }
  }
}
