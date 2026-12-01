// 基础设施：表/列存在性探测与幂等索引（God 类拆分 2026-08）。
part of 'database.dart';

mixin _FushiDbInfra on _$FushiDatabase {
  static final RegExp _identifierRe = RegExp(r'^[a-zA-Z_]\w*$');

  Future<bool> _columnExists(String tableName, String columnName) async {
    if (!_identifierRe.hasMatch(tableName)) {
      throw ArgumentError.value(
        tableName,
        'tableName',
        'not a valid identifier',
      );
    }
    if (!_identifierRe.hasMatch(columnName)) {
      throw ArgumentError.value(
        columnName,
        'columnName',
        'not a valid identifier',
      );
    }
    final rows = await customSelect('PRAGMA table_info($tableName)').get();
    return rows.any((row) => row.read<String>('name') == columnName);
  }

  /// 当前连接上 `PRAGMA foreign_keys` 的取值。迁移里要临时关外键时用它记住进入
  /// 时的状态，收尾按原值恢复 —— 无条件置 ON 会把调用方显式关掉的外键悄悄打开。
  Future<bool> _foreignKeysEnabled() async {
    final QueryRow row = await customSelect('PRAGMA foreign_keys').getSingle();
    return row.read<int>('foreign_keys') == 1;
  }

  /// 表上是否还挂着任何外键约束（`PRAGMA foreign_key_list` 非空）。迁移里去掉
  /// 内联 FK 要重建表，用它做幂等守卫。
  Future<bool> _hasForeignKeys(String tableName) async {
    if (!_identifierRe.hasMatch(tableName)) {
      throw ArgumentError.value(
        tableName,
        'tableName',
        'not a valid identifier',
      );
    }
    final List<QueryRow> rows = await customSelect(
      'PRAGMA foreign_key_list($tableName)',
    ).get();
    return rows.isNotEmpty;
  }

  /// 表上是否还有一条**只**覆盖 [columnName] 的唯一索引（列级 `.unique()` 生成
  /// 的 `sqlite_autoindex_*` 也算）。迁移里去掉列级 UNIQUE 要重建表，用它做幂等
  /// 守卫：fresh 建出的新 shape 没有这条索引就短路。
  Future<bool> _hasUniqueIndexOnColumn(
    String tableName,
    String columnName,
  ) async {
    if (!_identifierRe.hasMatch(tableName)) {
      throw ArgumentError.value(
        tableName,
        'tableName',
        'not a valid identifier',
      );
    }
    if (!_identifierRe.hasMatch(columnName)) {
      throw ArgumentError.value(
        columnName,
        'columnName',
        'not a valid identifier',
      );
    }
    final List<QueryRow> indexes = await customSelect(
      'PRAGMA index_list($tableName)',
    ).get();
    for (final QueryRow index in indexes) {
      if (index.read<int>('unique') != 1) continue;
      final String name = index.read<String>('name');
      if (!_identifierRe.hasMatch(name)) continue;
      final List<QueryRow> columns = await customSelect(
        'PRAGMA index_info($name)',
      ).get();
      if (columns.length == 1 &&
          columns.single.read<String>('name') == columnName) {
        return true;
      }
    }
    return false;
  }

  Future<bool> _tableExists(String tableName) async {
    if (!_identifierRe.hasMatch(tableName)) {
      throw ArgumentError.value(
        tableName,
        'tableName',
        'not a valid identifier',
      );
    }
    final rows = await customSelect(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      variables: [Variable<String>(tableName)],
    ).get();
    return rows.isNotEmpty;
  }

  /// [tableName] 在 sqlite_master 里的建表 SQL 原文；表不存在返回空串。迁移步据此
  /// 判断内联 CHECK 是不是已是新值域（v155）。
  Future<String> _tableCreateSql(String tableName) async {
    if (!_identifierRe.hasMatch(tableName)) {
      throw ArgumentError.value(
        tableName,
        'tableName',
        'not a valid identifier',
      );
    }
    final rows = await customSelect(
      "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
      variables: [Variable<String>(tableName)],
    ).get();
    if (rows.isEmpty) return '';
    return rows.single.read<String?>('sql') ?? '';
  }

  /// v118 迁移：把 [tableName] 里尚未记录的 `local_added_at` 回填成
  /// `imported_at`（理由见迁移步注释）。只碰 NULL 行，重跑幂等。没有
  /// `imported_at` 列的表（阶梯上的合成 / 残缺库，与其它加列步的 `_columnExists`
  /// 守卫同形）无从回填，保持 NULL = 时刻未知。
  Future<void> _backfillLocalAddedAt(String tableName) async {
    if (!_identifierRe.hasMatch(tableName)) {
      throw ArgumentError.value(
        tableName,
        'tableName',
        'not a valid identifier',
      );
    }
    if (!await _columnExists(tableName, 'imported_at')) return;
    await customStatement(
      'UPDATE $tableName SET local_added_at = imported_at '
      'WHERE local_added_at IS NULL',
    );
  }

  /// 本库这次开库时 [_reconcileSchemaShape] 补过的东西（`table x` / `column t.c` /
  /// `index i` / `index i (redefined)`），形状与生成的 schema 一致时为空。守卫测试据此
  /// 断言「从最老真实库升上来的库不需要任何补齐」（漂移只能由阶梯本身的缺陷造成）。
  List<String> get schemaShapeRepairs =>
      List<String>.unmodifiable(_schemaShapeRepairs);
  final List<String> _schemaShapeRepairs = <String>[];

  /// 库里每张表现有的列名（`pragma_table_info` 一条查询读全库）。
  Future<Map<String, Set<String>>> _liveColumnsByTable() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT m.name AS t, p.name AS c FROM sqlite_master AS m '
      "JOIN pragma_table_info(m.name) AS p WHERE m.type = 'table'",
    ).get();
    final Map<String, Set<String>> byTable = <String, Set<String>>{};
    for (final QueryRow row in rows) {
      (byTable[row.read<String>('t')] ??= <String>{}).add(
        row.read<String>('c'),
      );
    }
    return byTable;
  }

  /// 已声明（`@TableIndex`，F8）的索引：所在表与它用到的列都已存在时建上。
  ///
  /// 索引的唯一来源是表类上的注解——新装库由 `createAll` 建全；迁移台阶在建表 / 加列
  /// 之后调它（取代原先各台阶手写的 `_ensure*Index` 清单），每次开库的
  /// [_reconcileSchemaShape] 再以 [replaceDiffering] 调一次兜住其余情况。列存在性按
  /// 实时 schema 判：早期台阶上列还没加的索引留给之后的台阶 / 开库对账。
  ///
  /// [replaceDiffering]：同名索引定义与声明不一致（存量库上的旧定义）时先删再按声明
  /// 重建；台阶内不做（台阶只补缺）。返回动过的索引描述。
  Future<List<String>> _createDeclaredIndexes({
    bool replaceDiffering = false,
  }) async {
    final Map<String, Set<String>> live = await _liveColumnsByTable();
    final Map<String, String> liveIndexes = <String, String>{
      for (final QueryRow row in await customSelect(
        "SELECT name, sql FROM sqlite_master WHERE type = 'index' "
        'AND sql IS NOT NULL',
      ).get())
        row.read<String>('name'): row.read<String>('sql'),
    };
    final Map<String, Set<String>> declaredColumns = <String, Set<String>>{
      for (final TableInfo<Table, Object?> table in allTables)
        table.actualTableName: <String>{
          for (final GeneratedColumn<Object> c in table.$columns) c.name,
        },
    };
    final List<String> touched = <String>[];
    for (final Index index in allSchemaEntities.whereType<Index>()) {
      final String sql = index.createStatementsByDialect[SqlDialect.sqlite]!;
      final _DeclaredIndexTarget target = _declaredIndexTargetOf(
        sql,
        declaredColumns,
      );
      final Set<String>? present = live[target.table];
      if (present == null || !present.containsAll(target.columns)) continue;
      final String? existing = liveIndexes[index.entityName];
      if (existing != null) {
        if (!replaceDiffering ||
            _normalizeIndexSql(existing) == _normalizeIndexSql(sql)) {
          continue;
        }
        await customStatement('DROP INDEX "${index.entityName}"');
        touched.add('index ${index.entityName} (redefined)');
      } else {
        touched.add('index ${index.entityName}');
      }
      await customStatement(sql);
    }
    return touched;
  }

  /// 开库形状对账（F8，迁移阶梯之外的通用兜底）：按生成的 schema 补齐缺表、缺列、
  /// 缺失或走样的已声明索引。
  ///
  /// 阶梯只认 `user_version`，不认库的真实形状；版本号与形状对不上的库（并行迁移史
  /// 撞号、版本号先被写高）走不到对应台阶。此前每发现一例就在 beforeOpen 里加一条
  /// 专项补丁（BUG-2335 的 `_ensureDictionaryExpandedLanguagesColumn`），这里一次覆盖
  /// 这一类。只做 additive 修补：多出来的表 / 列不动（删列有丢数据风险），改名 / 改
  /// 类型 / 按值修数据仍归迁移台阶。`NOT NULL` 且无默认值的缺列加不上，只记下来。
  ///
  /// 补过的东西记进 [schemaShapeRepairs] 并打日志——它掩盖的是迁移台阶本身的缺陷，
  /// 守卫测试（`schema_upgrade_equivalence_test.dart`）断言从最老真实库升上来的库
  /// 这里一项都不补：台阶出错在测试里当场红，不靠这里兜。
  Future<void> _reconcileSchemaShape(Migrator m) async {
    final List<String> repairs = <String>[];
    final Map<String, Set<String>> live = await _liveColumnsByTable();
    for (final TableInfo<Table, Object?> table in allTables) {
      final String name = table.actualTableName;
      final Set<String>? present = live[name];
      if (present == null) {
        await m.createTable(table);
        repairs.add('table $name');
        continue;
      }
      for (final GeneratedColumn<Object> column in table.$columns) {
        if (present.contains(column.name)) continue;
        if (!column.$nullable && column.defaultValue == null) {
          repairs.add(
            'column $name.${column.name} (NOT NULL without default, not added)',
          );
          continue;
        }
        await m.addColumn(table, column);
        repairs.add('column $name.${column.name}');
      }
    }
    repairs.addAll(await _createDeclaredIndexes(replaceDiffering: true));
    _schemaShapeRepairs
      ..clear()
      ..addAll(repairs);
    if (repairs.isNotEmpty) {
      fushiDebugPrint(
        '[fushi-db] schema shape reconciled (${repairs.length}): '
        '${repairs.join(', ')}',
      );
    }
  }
}

/// 一条已声明索引落在哪张表、用到哪些列（[_FushiDbInfra._createDeclaredIndexes] 据此
/// 判断能不能在当前形状上建）。
typedef _DeclaredIndexTarget = ({String table, Set<String> columns});

final RegExp _indexOnRe = RegExp(
  r'\bON\s+"?(\w+)"?\s*\(([^)]*)\)(?:\s+WHERE\s+(.*))?$',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _sqlIdentifierRe = RegExp(r'[A-Za-z_]\w*');

/// 从 `CREATE [UNIQUE] INDEX … ON t (c1 [DESC], …) [WHERE …]` 取出表名与用到的列：
/// 索引列取每项的首个标识符；部分索引的 WHERE 里只认 [declaredColumns] 中该表的列名
/// （关键字、字面量不算）。
_DeclaredIndexTarget _declaredIndexTargetOf(
  String createIndexSql,
  Map<String, Set<String>> declaredColumns,
) {
  final RegExpMatch? m = _indexOnRe.firstMatch(createIndexSql.trim());
  if (m == null) {
    throw FormatException('not a CREATE INDEX statement', createIndexSql);
  }
  final String table = m.group(1)!;
  final Set<String> known = declaredColumns[table] ?? const <String>{};
  final Set<String> columns = <String>{
    for (final String part in m.group(2)!.split(','))
      _sqlIdentifierRe.firstMatch(part.replaceAll('"', ''))!.group(0)!,
  };
  final String? where = m.group(3);
  if (where != null) {
    for (final RegExpMatch token in _sqlIdentifierRe.allMatches(where)) {
      final String word = token.group(0)!;
      if (known.contains(word)) columns.add(word);
    }
  }
  return (table: table, columns: columns);
}

/// 比较索引定义用的规范形：去掉 `IF NOT EXISTS`、引号与末尾分号，空白折叠，括号与
/// 逗号两侧不留空白，大小写不敏感（SQLite 存进 sqlite_master 的是原文，各台阶手写的
/// 空白与声明生成的不一定逐字一致）。
String _normalizeIndexSql(String sql) => sql
    .replaceAll('"', '')
    .replaceAll(RegExp(r'\bIF\s+NOT\s+EXISTS\b', caseSensitive: false), '')
    .replaceAllMapped(RegExp(r'\s*([(),])\s*'), (Match m) => m.group(1)!)
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll(RegExp(r';\s*$'), '')
    .trim()
    .toLowerCase();
