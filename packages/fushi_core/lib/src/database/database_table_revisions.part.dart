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
//
// 行多、又一条一条写的表（[_kRowJournalKeys]）另记一份「哪些行变过」：同一批触发器把行键与
// 修订号追加进 TEMP 日志，常驻派生状态据此只重读变过的行。日志只留最近
// [kRowJournalCapacity] 条；读方拿着自己上次读到的那一条来问，那一条不在了
// （挤掉了 / 所在事务回滚了 / 连接或触发器重装了）就答「说不清」，读方整份重读。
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

/// 行日志里读到哪了：（序号, 写入时的修订号）。事务回滚后序号会被重新发出，修订号不会，
/// 两个都对上才是同一条。
typedef RowJournalMark = ({int seq, int rev});

/// [FushiDatabase.readRowChanges] 的一次结果。
class RowChanges {
  const RowChanges({required this.mark, required this.keys});

  /// 下一次从这里接着问。
  final RowJournalMark mark;

  /// 这期间插入 / 改过 / 删掉的行键；null = 说不清，整份重读。
  final Set<String>? keys;
}

/// 行日志最多留多少条变更；再多，整份重读比逐行补更便宜。
const int kRowJournalCapacity = 2048;

/// 记行日志的表 → 行键列。
const Map<String, String> _kRowJournalKeys = <String, String>{
  'study_segments': 'uid',
};

/// 统计事实面各来源所在的表：给 [_FushiDbTableRevisions.readTableRevisions] /
/// [_FushiDbTableRevisions.readRowChanges] 点名比修订号用。读行照旧走各自的库方法。
const ({
  String segments,
  String reading,
  String readingHourly,
  String watch,
  String videoHourly,
  String gamePlay,
  String activity,
  String mining,
  String lookup,
  String favoriteSentences,
})
kStatFactTables = (
  segments: 'study_segments',
  reading: 'reading_statistics',
  readingHourly: 'reading_hourly_logs',
  watch: 'video_watch_statistics',
  videoHourly: 'video_hourly_logs',
  gamePlay: 'galgame_sessions',
  activity: 'activity_events',
  mining: 'mining_statistics',
  lookup: 'lookup_mining_counters',
  favoriteSentences: 'favorite_sentences',
);

/// 一个库「有没有变过」的戳：本连接累计改动行数（`total_changes()`，同进程所有 isolate 的
/// 读写都经 drift 后台 isolate 的同一条连接）+ `PRAGMA data_version`（别的连接 / 进程提交过
/// 就变）。两者都不变 = 库内容没变。任何写法都逃不掉，代价是不相干的表也让它变；只关心几张
/// 表的缓存用 [_FushiDbTableRevisions.readTableRevisions]。
@immutable
class DatabaseChangeStamp {
  const DatabaseChangeStamp(this.totalChanges, this.dataVersion);

  final int totalChanges;
  final int dataVersion;

  @override
  bool operator ==(Object other) =>
      other is DatabaseChangeStamp &&
      other.totalChanges == totalChanges &&
      other.dataVersion == dataVersion;

  @override
  int get hashCode => Object.hash(totalChanges, dataVersion);

  @override
  String toString() => 'DatabaseChangeStamp($totalChanges, $dataVersion)';
}

const String _kTableRevisionsTable = 'fushi_table_revisions';
const String _kTableRevisionTriggerPrefix = 'fushi_rev_';
const List<String> _kTableRevisionOps = <String>['insert', 'update', 'delete'];

mixin _FushiDbTableRevisions on _$FushiDatabase {
  /// 此刻的 [DatabaseChangeStamp]。
  Future<DatabaseChangeStamp> readChangeStamp() async {
    final QueryRow row = await customSelect(
      'SELECT total_changes() AS c, data_version AS v FROM pragma_data_version()',
    ).getSingle();
    return DatabaseChangeStamp(row.read<int>('c'), row.read<int>('v'));
  }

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

  /// [table]（须在 [_kRowJournalKeys] 里）自 [since] 起变过哪些行；[since] 为 null 只问现在
  /// 记到哪了（整份读取**之前**问，读取期间的写入下一次会再出现）。
  Future<RowChanges> readRowChanges(
    String table, {
    RowJournalMark? since,
  }) async {
    if (!await _tableRevisionsTracked(<String>{table})) {
      await transaction(() => _trackTableRevisions(<String>{table}));
    }
    final String journal = _rowJournalTable(table);
    if (since != null) {
      final List<QueryRow> rows = await customSelect(
        'SELECT seq, rev, "key" FROM temp.$journal WHERE seq >= ? ORDER BY seq',
        variables: <Variable<Object>>[Variable<int>(since.seq)],
      ).get();
      if (rows.isNotEmpty && _journalMark(rows.first) == since) {
        return RowChanges(
          mark: _journalMark(rows.last),
          keys: <String>{
            for (final QueryRow row in rows.skip(1)) row.read<String>('key'),
          },
        );
      }
    }
    return RowChanges(
      mark: _journalMark(
        await customSelect(
          'SELECT seq, rev FROM temp.$journal ORDER BY seq DESC LIMIT 1',
        ).getSingle(),
      ),
      keys: null,
    );
  }

  static RowJournalMark _journalMark(QueryRow row) =>
      (seq: row.read<int>('seq'), rev: row.read<int>('rev'));

  static String _rowJournalTable(String table) => 'fushi_rows_$table';

  /// 触发器体里记行日志的语句（没有行日志的表为空）。
  static String _rowJournalStatements(String table, String op) {
    final String? key = _kRowJournalKeys[table];
    if (key == null) return '';
    final String journal = _rowJournalTable(table);
    String append(String row) =>
        'INSERT INTO $journal ("key", rev) SELECT $row.$key, total_changes()';
    return <String>[
      // 改了行键 = 旧行没了、新行来了。
      if (op == 'update') '${append('OLD')} WHERE OLD.$key <> NEW.$key; ',
      '${append(op == 'delete' ? 'OLD' : 'NEW')}; ',
      'DELETE FROM $journal '
          'WHERE seq < last_insert_rowid() - $kRowJournalCapacity; ',
    ].join();
  }

  /// 日志清空、放一条起始记号：触发器装上之前的变化不可知，旧记号一律对不上。
  Future<void> _resetRowJournal(String table, int installed) async {
    if (!_kRowJournalKeys.containsKey(table)) return;
    final String journal = _rowJournalTable(table);
    await customStatement(
      'CREATE TEMP TABLE IF NOT EXISTS $journal '
      '(seq INTEGER PRIMARY KEY, "key" TEXT NOT NULL, rev INTEGER NOT NULL)',
    );
    await customStatement('DELETE FROM temp.$journal');
    await customStatement(
      'INSERT INTO temp.$journal ("key", rev) VALUES (?, ?)',
      <Object>['', installed],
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
      if (await _tableRevisionsTracked(<String>{table})) continue;
      // 触发器体引用日志表，先建它。
      await _resetRowJournal(table, installed);
      for (final String op in _kTableRevisionOps) {
        final String trigger = _tableRevisionTrigger(table, op);
        final bool exists = (await customSelect(
          'SELECT 1 FROM sqlite_temp_master WHERE name = ?',
          variables: <Variable<Object>>[Variable<String>(trigger)],
        ).get()).isNotEmpty;
        if (exists) continue;
        // 触发器体里不许写库名限定；TEMP 表先于主库解析，指的就是它。
        await customStatement(
          'CREATE TEMP TRIGGER $trigger '
          'AFTER ${op.toUpperCase()} ON main.$table BEGIN '
          '${_rowJournalStatements(table, op)}'
          'UPDATE $_kTableRevisionsTable SET rev = total_changes() '
          "WHERE name = '$table'; END",
        );
      }
      await customStatement(
        'INSERT OR REPLACE INTO temp.$_kTableRevisionsTable (name, rev) '
        'VALUES (?, ?)',
        <Object>[table, installed],
      );
    }
  }
}
