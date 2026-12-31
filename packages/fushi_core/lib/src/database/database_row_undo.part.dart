// 一段库写入的逐行撤销日志：记下它实际改掉的每一行（删 / 改 / 加，含外键级联与库触发器的
// 连带写入），之后按记录放回。
//
// 删一条视频要连带清十来张表（标签、分栏指定、刮削资料、合集成员、移空的合集……），撤销方
// 若自己列一遍这些表，删除路径每多清一张就漏一张。这里用本连接的 TEMP 触发器在 SQLite 层
// 记，漏不掉；TEMP 触发器的前提（库是单连接）见 `database_row_journal.part.dart`。
part of 'database.dart';

/// 撤销日志里的一次行写入。
enum RowUndoOp { insert, update, delete }

/// 一行的一次写入：[before] / [after] 按表的列序放编码后的列值（见 [RowUndoLog]）。
class RowUndoEntry {
  const RowUndoEntry(this.op, this.table, {this.before, this.after});

  factory RowUndoEntry.fromJson(List<Object?> json) => RowUndoEntry(
    RowUndoOp.values.byName(json[0]! as String),
    json[1]! as String,
    before: (json[2] as Map<Object?, Object?>?)?.cast<String, Object?>(),
    after: (json[3] as Map<Object?, Object?>?)?.cast<String, Object?>(),
  );

  final RowUndoOp op;
  final String table;

  /// 列名 → 写入前的值；[RowUndoOp.insert] 没有。
  final Map<String, Object?>? before;

  /// 列名 → 写入后的值；[RowUndoOp.delete] 没有。
  final Map<String, Object?>? after;

  List<Object?> toJson() => <Object?>[op.name, table, before, after];
}

/// [FushiDatabase.recordRowUndo] 的结果，按写入先后排列；可 JSON 编码。
///
/// 列值按 SQLite 存储类型编码：整数 / 文本 / null 原样，浮点 `{"r": "<17 位十进制>"}`，
/// 二进制 `{"b": "<十六进制>"}`。
class RowUndoLog {
  const RowUndoLog(this.entries);

  factory RowUndoLog.fromJson(List<Object?> json) => RowUndoLog(<RowUndoEntry>[
    for (final Object? e in json) RowUndoEntry.fromJson(e! as List<Object?>),
  ]);

  final List<RowUndoEntry> entries;

  List<Object?> toJson() => <Object?>[
    for (final RowUndoEntry e in entries) e.toJson(),
  ];
}

/// [FushiDatabase.applyRowUndo] 的结果：放回去的，和之后又变过 / 位置已被占而没动的。
class RowUndoResult {
  const RowUndoResult({required this.applied, required this.skipped});

  final List<RowUndoEntry> applied;
  final List<RowUndoEntry> skipped;
}

const String _kRowUndoTable = 'fushi_row_undo_log';

mixin _FushiDbRowUndo on _$FushiDatabase {
  /// 受管文件账本不记：它的行由属主表自己的触发器随放回的属主行重新登记，照旧值写回反而
  /// 会登记两遍。偏好表也不记：设置不属于被撤销的操作，绕过偏好入口按行写回还会让内存里的
  /// 偏好与库对不上。
  late final Set<String> _rowUndoExcluded = <String>{
    managedFiles.actualTableName,
    managedFileRefs.actualTableName,
    managedFileIntake.actualTableName,
    preferences.actualTableName,
  };

  static List<String> _rowUndoColumns(TableInfo<Table, Object?> table) =>
      <String>[
        for (final GeneratedColumn<Object> c in table.$columns)
          if (c.generatedAs == null) c.name,
      ];

  /// 在一个事务里跑 [body]，返回它的结果与它改掉的每一行。[body] 抛错时连同已写的一起
  /// 回滚。不能嵌套（内层会记进外层那一份）。
  Future<(T, RowUndoLog)> recordRowUndo<T>(
    Future<T> Function() body,
  ) => transaction(() async {
    final List<TableInfo<Table, Object?>> tables = <TableInfo<Table, Object?>>[
      for (final TableInfo<Table, Object?> t in allTables)
        if (!_rowUndoExcluded.contains(t.actualTableName)) t,
    ];
    await customStatement(
      'CREATE TEMP TABLE $_kRowUndoTable (seq INTEGER PRIMARY KEY, '
      'op TEXT NOT NULL, tbl TEXT NOT NULL, before TEXT, after TEXT)',
    );
    final List<String> triggers = <String>[];
    for (final TableInfo<Table, Object?> t in tables) {
      final String name = t.actualTableName;
      final List<String> columns = _rowUndoColumns(t);
      for (final RowUndoOp op in RowUndoOp.values) {
        final String trigger = 'fushi_row_undo_${name}_${op.name}';
        final String before = op == RowUndoOp.insert
            ? 'NULL'
            : _rowUndoJson('OLD', columns);
        final String after = op == RowUndoOp.delete
            ? 'NULL'
            : _rowUndoJson('NEW', columns);
        // 同值重写不算改动。
        final String when = op == RowUndoOp.update
            ? 'WHEN ${columns.map((String c) => 'OLD."$c" IS NOT NEW."$c"').join(' OR ')} '
            : '';
        await customStatement(
          'CREATE TEMP TRIGGER "$trigger" AFTER ${op.name.toUpperCase()} '
          'ON main."$name" ${when}BEGIN '
          'INSERT INTO temp.$_kRowUndoTable (op, tbl, before, after) '
          "VALUES ('${op.name}', '$name', $before, $after); END",
        );
        triggers.add(trigger);
      }
    }
    final T result = await body();
    // 先摘触发器：触发器是本连接共用的，留着会把之后别人的写入也记进来。
    for (final String trigger in triggers) {
      await customStatement('DROP TRIGGER temp."$trigger"');
    }
    final Map<String, List<String>> columnsOf = <String, List<String>>{
      for (final TableInfo<Table, Object?> t in tables)
        t.actualTableName: _rowUndoColumns(t),
    };
    Map<String, Object?>? row(String table, String? raw) => raw == null
        ? null
        : Map<String, Object?>.fromIterables(
            columnsOf[table]!,
            (jsonDecode(raw) as List<Object?>),
          );
    final RowUndoLog log = RowUndoLog(<RowUndoEntry>[
      for (final QueryRow r in await customSelect(
        'SELECT op, tbl, before, after FROM temp.$_kRowUndoTable ORDER BY seq',
      ).get())
        RowUndoEntry(
          RowUndoOp.values.byName(r.read<String>('op')),
          r.read<String>('tbl'),
          before: row(r.read<String>('tbl'), r.readNullable<String>('before')),
          after: row(r.read<String>('tbl'), r.readNullable<String>('after')),
        ),
    ]);
    await customStatement('DROP TABLE temp.$_kRowUndoTable');
    return (result, log);
  });

  /// 倒序放回 [log] 记下的写入（一个事务）。每一行各自核对，只动此刻仍是那次写入留下的样子
  /// 的行：
  /// - 删掉的行：主键 / 唯一键没被别的行占着、外键指向的行都还在，才插回去；
  /// - 改过的列：那几列此刻仍是改后的值，才改回去；
  /// - 加进来的行：整行此刻仍是加进来时的样子，才删掉。
  ///
  /// 日志里的表 / 列在这个版本的库里已经没有时抛 [FormatException]，什么都不动。
  Future<RowUndoResult> applyRowUndo(RowUndoLog log) => transaction(() async {
    final Map<String, TableInfo<Table, Object?>> tables =
        <String, TableInfo<Table, Object?>>{
          for (final TableInfo<Table, Object?> t in allTables)
            if (!_rowUndoExcluded.contains(t.actualTableName))
              t.actualTableName: t,
        };
    final Map<String, List<({String column, String table, String target})>>
    parents = <String, List<({String column, String table, String target})>>{};
    for (final RowUndoEntry e in log.entries) {
      final TableInfo<Table, Object?>? table = tables[e.table];
      final Set<String> columns = <String>{
        if (table != null) ..._rowUndoColumns(table),
      };
      final Iterable<String> used = <String>[
        ...?e.before?.keys,
        ...?e.after?.keys,
      ];
      if (table == null || used.isEmpty || !columns.containsAll(used)) {
        throw FormatException('row undo: ${e.table}');
      }
      parents[e.table] ??= await _rowUndoParents(e.table);
    }
    final List<RowUndoEntry> applied = <RowUndoEntry>[];
    final List<RowUndoEntry> skipped = <RowUndoEntry>[];
    for (final RowUndoEntry e in log.entries.reversed) {
      final TableInfo<Table, Object?> table = tables[e.table]!;
      final int changed = await switch (e.op) {
        RowUndoOp.delete => _reinsertRow(table, e.before!, parents[e.table]!),
        RowUndoOp.update => _revertColumns(table, e.before!, e.after!),
        RowUndoOp.insert => _removeInsertedRow(table, e.after!),
      };
      (changed > 0 ? applied : skipped).add(e);
    }
    return RowUndoResult(applied: applied, skipped: skipped);
  });

  Future<List<({String column, String table, String target})>> _rowUndoParents(
    String table,
  ) async => <({String column, String table, String target})>[
    for (final QueryRow r in await customSelect(
      'SELECT "from" AS col, "table" AS parent, "to" AS target '
      'FROM pragma_foreign_key_list(?)',
      variables: <Variable<Object>>[Variable<String>(table)],
    ).get())
      (
        column: r.read<String>('col'),
        table: r.read<String>('parent'),
        // 省略目标列 = 父表的主键列；本库的外键都是单列。
        target:
            r.readNullable<String>('target') ??
            allTables
                .firstWhere(
                  (TableInfo<Table, Object?> t) =>
                      t.actualTableName == r.read<String>('parent'),
                )
                .$primaryKey
                .single
                .name,
      ),
  ];

  Future<int> _reinsertRow(
    TableInfo<Table, Object?> table,
    Map<String, Object?> row,
    List<({String column, String table, String target})> parents,
  ) {
    final List<String> columns = row.keys.toList(growable: false);
    final List<Variable<Object>> variables = <Variable<Object>>[
      for (final String c in columns) _rowUndoValue(row[c]),
    ];
    final List<String> conditions = <String>[];
    for (final ({String column, String table, String target}) p in parents) {
      if (row[p.column] == null) continue;
      conditions.add(
        'EXISTS (SELECT 1 FROM main."${p.table}" WHERE "${p.target}" = ?)',
      );
      variables.add(_rowUndoValue(row[p.column]));
    }
    return customUpdate(
      'INSERT OR IGNORE INTO main."${table.actualTableName}" '
      '(${columns.map((String c) => '"$c"').join(', ')}) '
      'SELECT ${columns.map((_) => '?').join(', ')} '
      'WHERE ${conditions.isEmpty ? '1' : conditions.join(' AND ')}',
      variables: variables,
      updates: <ResultSetImplementation<dynamic, dynamic>>{table},
      updateKind: UpdateKind.insert,
    );
  }

  Future<int> _revertColumns(
    TableInfo<Table, Object?> table,
    Map<String, Object?> before,
    Map<String, Object?> after,
  ) {
    final List<String> changed = <String>[
      for (final String c in after.keys)
        if (jsonEncode(before[c]) != jsonEncode(after[c])) c,
    ];
    final Set<String> matched = <String>{
      ..._rowUndoKey(table, after),
      ...changed,
    };
    return customUpdate(
      'UPDATE OR IGNORE main."${table.actualTableName}" '
      'SET ${changed.map((String c) => '"$c" = ?').join(', ')} '
      'WHERE ${matched.map((String c) => '"$c" IS ?').join(' AND ')}',
      variables: <Variable<Object>>[
        for (final String c in changed) _rowUndoValue(before[c]),
        for (final String c in matched) _rowUndoValue(after[c]),
      ],
      updates: <ResultSetImplementation<dynamic, dynamic>>{table},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> _removeInsertedRow(
    TableInfo<Table, Object?> table,
    Map<String, Object?> row,
  ) => customUpdate(
    'DELETE FROM main."${table.actualTableName}" '
    'WHERE ${row.keys.map((String c) => '"$c" IS ?').join(' AND ')}',
    variables: <Variable<Object>>[
      for (final Object? value in row.values) _rowUndoValue(value),
    ],
    updates: <ResultSetImplementation<dynamic, dynamic>>{table},
    updateKind: UpdateKind.delete,
  );

  /// 认行用的列：主键；没有主键的表用整行。
  static Iterable<String> _rowUndoKey(
    TableInfo<Table, Object?> table,
    Map<String, Object?> row,
  ) => table.$primaryKey.isEmpty
      ? row.keys
      : table.$primaryKey.map((GeneratedColumn<Object> c) => c.name);

  /// 触发器里把一行编码成 JSON 数组文本。逐列拼接而不用 `json_array(...)`：列数多的表会超过
  /// SQLite 的函数参数个数上限，`json_array` 也收不了二进制。
  static String _rowUndoJson(String row, List<String> columns) {
    String encode(String column) {
      final String v = '$row."$column"';
      return "CASE typeof($v) WHEN 'null' THEN 'null' "
          "WHEN 'integer' THEN CAST($v AS TEXT) "
          "WHEN 'real' THEN '{\"r\":\"' || printf('%!.17g', $v) || '\"}' "
          "WHEN 'blob' THEN '{\"b\":\"' || hex($v) || '\"}' "
          'ELSE json_quote($v) END';
    }

    return "'[' || ${columns.map(encode).join(" || ',' || ")} || ']'";
  }

  static Variable<Object> _rowUndoValue(Object? value) => switch (value) {
    null => const Variable<Object>(null),
    final int v => Variable<int>(v),
    final String v => Variable<String>(v),
    {'r': final String text} => Variable<double>(double.parse(text)),
    {'b': final String hex} => Variable<Uint8List>(
      Uint8List.fromList(<int>[
        for (int i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ]),
    ),
    _ => throw FormatException('row undo value: ${value.runtimeType}'),
  };
}
