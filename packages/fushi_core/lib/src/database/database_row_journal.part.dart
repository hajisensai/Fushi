// 「自某个游标以来哪些行被写过」的逐行变更日志，视频库与音乐库的读缓存共用这一套
// 机制（各自一张日志表、各自的触发器）。
//
// 表级通知（drift `tableUpdates`）只说「这张表变了」，消费方只能整表重读。这里用本连接
// 的 TEMP 表 + TEMP 触发器记下每次写入碰到的键，消费方按游标只取自己上次以来的增量。
// 触发器挂在 SQLite 层，任何写入路径（DAO、customStatement、外键级联、全量清理）都逃不掉，
// 不靠写入方各自记得登记。
//
// - TEMP 对象只活在本连接里、不进 schema、不进备份；库是单连接
//   （`NativeDatabase.createInBackground`，无读连接池；后台 isolate 的
//   `backgroundConnection` 也是同一个 sqlite 句柄），经它的写入都记得到。
// - 连接重开（备份恢复 / 换库）后 TEMP 对象消失：重新安装时换一个新 epoch，旧游标读到
//   null，消费方退回整表重读，不会漏。
// - 只有第一次有消费方要游标时才安装，没人用就零开销。
part of 'database.dart';

/// 日志游标：[epoch] 标识这一份日志（连接重开 / 重装后换新），[seq] 是已消费到的
/// 序号（含）。
class RowJournalCursor {
  const RowJournalCursor({
    required this.epoch,
    required this.seq,
    this.dataVersion,
  });

  final int epoch;
  final int seq;

  /// 取游标时的 `PRAGMA data_version`（只有要认「别的 sqlite 连接写过」的日志才带）：
  /// 别的连接（另一个进程）提交后它会变，那些写入不经过本连接的触发器。
  final int? dataVersion;

  @override
  bool operator ==(Object other) =>
      other is RowJournalCursor &&
      other.epoch == epoch &&
      other.seq == seq &&
      other.dataVersion == dataVersion;

  @override
  int get hashCode => Object.hash(epoch, seq, dataVersion);

  @override
  String toString() => 'RowJournalCursor($epoch, $seq, $dataVersion)';
}

/// 日志最多保留的行数。超出时丢最旧的，并把下限抬上去：游标落在下限之前的
/// 消费方读到 null、退回整表重读（长时间不消费的页面不会让 TEMP 表无限长）。
const int _kRowJournalRetainRows = 50000;

/// 一份日志：表名 + 触发器。状态全在 SQLite 的 TEMP 对象里，本类不存镜像。
final class _RowJournal {
  const _RowJournal({
    required this.table,
    required this.triggerSql,
    this.tracksOtherConnections = false,
  });

  /// TEMP 日志表名：`(seq, kind, int_key, text_key)`。
  final String table;

  /// `CREATE TEMP TRIGGER …` 语句，往 `temp.<table>` 插 `(kind, int_key, text_key)`。
  final List<String> Function(_$FushiDatabase db) triggerSql;

  /// 别的 sqlite 连接提交过也算「增量不完整」。
  final bool tracksOtherConnections;

  String get _meta => '${table}_meta';

  Future<bool> installed(_$FushiDatabase db) async =>
      (await db
              .customSelect(
                "SELECT 1 FROM sqlite_temp_master WHERE type = 'table' AND name = ?",
                variables: <Variable<Object>>[Variable<String>(_meta)],
              )
              .get())
          .isNotEmpty;

  /// 当前日志尾部的游标；日志还没装就先装上。消费方在**发起整表读取之前**取：整表读到
  /// 的快照至少包含这个游标之前的全部写入，之后的由 [readSince] 补上。
  Future<RowJournalCursor> cursor(_$FushiDatabase db) =>
      db.transaction(() async => (await _state(db)).cursor);

  /// 读 [since] 之后、当前尾部之前的增量：[read] 收到 `(since.seq, head]` 这段的条件
  /// 与新游标。日志重装过（epoch 不符）、[since] 之后的行已被裁掉、或别的连接写过时返回
  /// null：增量不完整，消费方必须整表重读。
  Future<T?> readSince<T extends Object>(
    _$FushiDatabase db,
    RowJournalCursor since,
    Future<T> Function(RowJournalCursor head) read,
  ) => db.transaction(() async {
    final ({RowJournalCursor cursor, int floor}) state = await _state(db);
    final RowJournalCursor head = state.cursor;
    if (head.epoch != since.epoch ||
        head.dataVersion != since.dataVersion ||
        since.seq < state.floor) {
      return null;
    }
    final T out = await read(head);
    await _prune(db, head.seq);
    return out;
  });

  /// `(since, head]` 里的不同键；没有新行时不查。
  Future<List<QueryRow>> keys(
    _$FushiDatabase db,
    RowJournalCursor since,
    RowJournalCursor head, {
    String where = '',
  }) async => head.seq <= since.seq
      ? const <QueryRow>[]
      : db
            .customSelect(
              'SELECT DISTINCT kind, int_key, text_key FROM temp.$table '
              'WHERE seq > ? AND seq <= ?$where',
              variables: <Variable<Object>>[
                Variable<int>(since.seq),
                Variable<int>(head.seq),
              ],
            )
            .get();

  Future<({RowJournalCursor cursor, int floor})> _state(
    _$FushiDatabase db,
  ) async {
    if (!await installed(db)) await _install(db);
    // 尾部读 AUTOINCREMENT 的已发号，不读 `MAX(seq)`：表被裁空时游标不能倒退。
    final QueryRow row = await db
        .customSelect(
          'SELECT m.epoch, m.floor, '
          'COALESCE((SELECT seq FROM temp.sqlite_sequence WHERE name = ?), 0) '
          'AS head'
          "${tracksOtherConnections ? ', (SELECT data_version FROM pragma_data_version) AS data_version' : ''}"
          ' FROM temp.$_meta m',
          variables: <Variable<Object>>[Variable<String>(table)],
        )
        .getSingle();
    return (
      cursor: RowJournalCursor(
        epoch: row.read<int>('epoch'),
        seq: row.read<int>('head'),
        dataVersion: tracksOtherConnections
            ? row.read<int>('data_version')
            : null,
      ),
      floor: row.read<int>('floor'),
    );
  }

  Future<void> _install(_$FushiDatabase db) async {
    await db.customStatement(
      'CREATE TEMP TABLE IF NOT EXISTS $table ('
      'seq INTEGER PRIMARY KEY AUTOINCREMENT, '
      'kind INTEGER NOT NULL, int_key INTEGER, text_key TEXT)',
    );
    for (final String sql in triggerSql(db)) {
      await db.customStatement(sql);
    }
    await db.customStatement(
      'CREATE TEMP TABLE $_meta (epoch INTEGER NOT NULL, floor INTEGER NOT NULL)',
    );
    // epoch 取安装时刻（微秒）：同一进程里连接重开后装的新日志必然不同。
    await db.customStatement(
      'INSERT INTO temp.$_meta (epoch, floor) VALUES (?, 0)',
      <Object>[DateTime.now().microsecondsSinceEpoch],
    );
  }

  Future<void> _prune(_$FushiDatabase db, int head) async {
    final int floor = head - _kRowJournalRetainRows;
    if (floor <= 0) return;
    await db.customStatement('DELETE FROM temp.$table WHERE seq <= ?', <Object>[
      floor,
    ]);
    await db.customStatement(
      'UPDATE temp.$_meta SET floor = MAX(floor, ?)',
      <Object>[floor],
    );
  }
}
