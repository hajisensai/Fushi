// 基础设施：表/列存在性探测与幂等索引（God 类拆分 2026-08）。
part of 'database.dart';

mixin _FushiDbInfra on _$FushiDatabase {
  static final RegExp _identifierRe = RegExp(r'^[a-zA-Z_]\w*$');

  /// 在调用方的事务里先拿库的写锁，等价 `BEGIN IMMEDIATE`：一条不改任何行的写语句也
  /// 会让 SQLite 开写事务。WAL 下延迟事务「先读后升级写锁」会撞上旧快照窗口——读到的
  /// 值在升级前已被别的连接改掉；先拿锁再读，比较与写入之间别的连接写不进来。
  ///
  /// 写锁是整库的，借哪张表无关紧要；「先拿写锁」**只有这一个实现**（守卫
  /// `write_lock_single_impl_guard_test.dart`），条件还原 / 回收核对等 CAS 入口一律用
  /// 它或 [writeLockedTransaction]，不各写一条空 UPDATE。
  Future<void> acquireWriteLock() => _lockViaPreferences(this);

  /// 开一个一开始就持写锁的事务（[acquireWriteLock] + [body]），见上。
  Future<T> writeLockedTransaction<T>(Future<T> Function() body) =>
      transaction<T>(() async {
        await acquireWriteLock();
        return runZoned<Future<T>>(
          body,
          zoneValues: <Object?, Object?>{_writeLockZoneKey(this): true},
        );
      });

  /// 此刻是否在本库的 [writeLockedTransaction] 里面：已经拿着写锁，之后不会再等锁。
  bool get holdsWriteLock => Zone.current[_writeLockZoneKey(this)] == true;

  /// 每个库实例各自的 zone 键（两个库互不冒充）。
  static (String, Object) _writeLockZoneKey(Object db) =>
      ('fushi-write-lock', db);

  /// 落盘屏障：返回之后，此前已提交的全部事务都已写到盘上，断电也不会丢。
  ///
  /// 主库以 `synchronous=NORMAL` 打开（见 `_applyOpenPragmas`），提交成功不等于已落盘。
  /// 凡是「库里先放手 / 改指向，再删掉旧文件」的地方，删之前必须调一次：否则断电后库退回到
  /// 仍引用那个文件的状态，文件却已经没了，补不回来。反过来的顺序（先动文件、后写库，断电
  /// 后可重做）不需要。落盘失败直接抛，调用方不得继续删。
  ///
  /// 直接刷 `-wal`，而不是把那次提交切成 `synchronous=FULL`：
  /// - 要保住的通常不是删文件那个事务，而是更早由任意属主写下的「释放引用」；刷 `-wal`
  ///   把它们一并保住，加固单次提交要求每个释放方都记得加固；
  /// - `PRAGMA synchronous` 在事务里改不动，又是整条共享连接的状态，前台与后台 isolate
  ///   会互相影响；刷文件不改连接状态，事务内也能调（保住的是事务开始前的提交）。
  /// 已经被检查点搬进主库的提交，检查点自己 fsync 过；`-wal` 不存在时没有待落盘的提交。
  /// 内存库无事可做。
  ///
  /// 一次等一次盘（毫秒级）：按批调，不要放进逐条写库的热循环。
  Future<void> flushCommitsToDisk() async {
    // 问 sqlite 要路径：它解析过符号链接，`-wal` 就在这个路径旁边。
    final String databasePath =
        (await customSelect('PRAGMA database_list').get())
            .firstWhere((QueryRow r) => r.read<String>('name') == 'main')
            .readNullable<String>('file') ??
        '';
    if (databasePath.isEmpty) return;
    final String wal = '$databasePath-wal';
    if (!await File(wal).exists()) return;
    await flushFileToDisk(wal);
  }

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
  /// 之后调它（取代原先各台阶手写的 `_ensure*Index` 清单），阶梯收尾以
  /// [replaceDiffering] 再调一次把索引与声明对齐；每次开库的 [_reconcileSchemaShape]
  /// 同样调一次，只给版本号与形状对不上的漂移库兜底。列存在性按实时 schema 判：早期
  /// 台阶上列还没加的索引留给之后的台阶 / 阶梯收尾。
  ///
  /// [replaceDiffering]：同名索引定义与声明不一致（存量库上的旧定义）时先删再按声明
  /// 重建；中间台阶不做（只补缺）。返回动过的索引（连同所在表）。
  Future<List<_SchemaRepair>> _createDeclaredIndexes({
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
    final List<_SchemaRepair> touched = <_SchemaRepair>[];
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
        touched.add((
          table: target.table,
          what: 'index ${index.entityName} (redefined)',
        ));
      } else {
        touched.add((table: target.table, what: 'index ${index.entityName}'));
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
  /// 补过的东西记进 [schemaShapeRepairs] 并打日志——它掩盖的是迁移台阶本身的缺陷。
  /// 测试态（[schemaDriftPolicy] 为 [SchemaDriftPolicy.failOnExistingTableDrift]）下
  /// **已存在的表**缺列、缺索引或索引走样一律抛 [SchemaShapeDriftError] 列出全部补项：
  /// 逐版本迁移测试从此测得出台阶缺失（v76 之后新建的表在老库路径上由 createTable
  /// 按当前形状建出，它们后续的加列台阶只有这些逐版本测试走得到）。整表缺失暂不算——
  /// 迁移测试手搭局部表的夹具（BUG-5688）还在，第 3 批单次迁移收掉后再一并收紧。
  Future<void> _reconcileSchemaShape(Migrator m) async {
    final List<_SchemaRepair> repairs = <_SchemaRepair>[];
    final Set<String> createdTables = <String>{};
    final Map<String, Set<String>> live = await _liveColumnsByTable();
    for (final TableInfo<Table, Object?> table in allTables) {
      final String name = table.actualTableName;
      final Set<String>? present = live[name];
      if (present == null) {
        await m.createTable(table);
        createdTables.add(name);
        repairs.add((table: name, what: 'table $name'));
        continue;
      }
      for (final GeneratedColumn<Object> column in table.$columns) {
        if (present.contains(column.name)) continue;
        if (!column.$nullable && column.defaultValue == null) {
          repairs.add((
            table: name,
            what:
                'column $name.${column.name} '
                '(NOT NULL without default, not added)',
          ));
          continue;
        }
        await m.addColumn(table, column);
        repairs.add((table: name, what: 'column $name.${column.name}'));
      }
    }
    repairs.addAll(await _createDeclaredIndexes(replaceDiffering: true));
    final List<String> described = <String>[
      for (final _SchemaRepair r in repairs) r.what,
    ];
    _schemaShapeRepairs
      ..clear()
      ..addAll(described);
    if (described.isEmpty) return;
    fushiDebugPrint(
      '[fushi-db] schema shape reconciled (${described.length}): '
      '${described.join(', ')}',
    );
    if (schemaDriftPolicy == SchemaDriftPolicy.failOnExistingTableDrift) {
      final List<String> drift = <String>[
        for (final _SchemaRepair r in repairs)
          if (!createdTables.contains(r.table)) r.what,
      ];
      if (drift.isNotEmpty) throw SchemaShapeDriftError(drift);
    }
  }
}

/// 开库形状对账补过的一项：落在哪张表、补了什么（[_FushiDbInfra._reconcileSchemaShape]
/// 据表名区分「整表新建」与「已存在的表漂移」）。
typedef _SchemaRepair = ({String table, String what});

/// 开库形状对账遇到已存在表的漂移（缺列 / 缺索引 / 索引走样）时怎么处置（F8）。
enum SchemaDriftPolicy {
  /// 生产：补齐并记日志（版本号与真实形状对不上的用户库照常能开）。
  repairAndLog,

  /// 测试：补完后抛 [SchemaShapeDriftError] 列出全部补项——漂移只可能来自迁移台阶
  /// 本身的缺陷，在测试里必须当场红，不能被兜底悄悄补上。
  failOnExistingTableDrift,
}

/// 测试显式指定的漂移处置；null 时按 [schemaDriftPolicy] 的测试态判据。只给专测
/// 对账补齐行为本身的测试（同版本漂移库，BUG-2335 / BUG-2162 一类）切到
/// [SchemaDriftPolicy.repairAndLog]，并在 tearDown 还原成 null。生产代码从不设置它。
SchemaDriftPolicy? debugSchemaDriftPolicyOverride;

/// 本次开库的漂移处置：测试态严格，其余（app、服务端）补齐。测试态的判据不靠各测试
/// 入口自己记得打开——`flutter test` 设 `FLUTTER_TEST`；`dart test`（heavy / dist 跑
/// 纯 Dart 包时用它）没有这个变量，但测试体都跑在 test_api 的 `#test.invoker` zone 里
/// （flutter_test 同样建在 test_api 上）。对账在发起开库的 isolate 里执行（drift 的
/// 迁移回调跑在客户端，开库 isolate 只持有连接），所以读到的就是调用方的 zone 与覆盖值。
SchemaDriftPolicy get schemaDriftPolicy =>
    debugSchemaDriftPolicyOverride ??
    (Platform.environment.containsKey('FLUTTER_TEST') ||
            Zone.current[#test.invoker] != null
        ? SchemaDriftPolicy.failOnExistingTableDrift
        : SchemaDriftPolicy.repairAndLog);

/// 测试态开库对账发现已存在的表漂移（见 [SchemaDriftPolicy.failOnExistingTableDrift]）。
class SchemaShapeDriftError extends Error {
  SchemaShapeDriftError(this.repairs);

  /// 已存在的表上被补的每一项（`column t.c` / `index i` / `index i (redefined)`）。
  final List<String> repairs;

  @override
  String toString() =>
      'SchemaShapeDriftError: 迁移台阶没把已存在的表升到生成的 schema，开库对账补了 '
      '${repairs.length} 项（去修对应台阶，不要放宽对账）：${repairs.join(', ')}';
}

/// 一条已声明索引落在哪张表、用到哪些列（[_FushiDbInfra._createDeclaredIndexes] 据此
/// 判断能不能在当前形状上建）。
typedef _DeclaredIndexTarget = ({String table, Set<String> columns});

final RegExp _indexOnHeadRe = RegExp(
  r'\bON\s+"?(\w+)"?\s*\(',
  caseSensitive: false,
);
final RegExp _indexWhereRe = RegExp(
  r'^\s*WHERE\s+(.*)$',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _sqlIdentifierRe = RegExp(r'[A-Za-z_]\w*');

/// 从 `CREATE [UNIQUE] INDEX … ON t (项1 [DESC], …) [WHERE …]` 取出表名与用到的列。
/// 索引项可以是列，也可以是表达式（`lower(torrent_hash)`，v184）：括号按配对切出整段
/// 列表，每项里出现的 [declaredColumns] 中该表的列名都算用到（函数名、关键字不算）；
/// 该表没有登记列时退回取每项的首个标识符。部分索引的 WHERE 同样只认该表的列名。
_DeclaredIndexTarget _declaredIndexTargetOf(
  String createIndexSql,
  Map<String, Set<String>> declaredColumns,
) {
  final String sql = createIndexSql.trim();
  final RegExpMatch? head = _indexOnHeadRe.firstMatch(sql);
  int? close;
  if (head != null) {
    int depth = 1;
    for (int i = head.end; i < sql.length; i++) {
      if (sql[i] == '(') depth++;
      if (sql[i] == ')' && --depth == 0) {
        close = i;
        break;
      }
    }
  }
  final RegExpMatch? where = close == null
      ? null
      : _indexWhereRe.firstMatch(sql.substring(close + 1));
  if (head == null ||
      close == null ||
      (sql.substring(close + 1).trim().isNotEmpty && where == null)) {
    throw FormatException('not a CREATE INDEX statement', createIndexSql);
  }
  final String table = head.group(1)!;
  final Set<String> known = declaredColumns[table] ?? const <String>{};
  final List<String> items = <String>[];
  int depth = 0;
  int itemStart = head.end;
  for (int i = head.end; i < close; i++) {
    if (sql[i] == '(') depth++;
    if (sql[i] == ')') depth--;
    if (sql[i] == ',' && depth == 0) {
      items.add(sql.substring(itemStart, i));
      itemStart = i + 1;
    }
  }
  items.add(sql.substring(itemStart, close));
  final Set<String> columns = <String>{};
  for (final String item in items) {
    final List<String> words = <String>[
      for (final RegExpMatch token in _sqlIdentifierRe.allMatches(
        item.replaceAll('"', ''),
      ))
        token.group(0)!,
    ];
    final Iterable<String> used = words.where(known.contains);
    columns.addAll(used.isNotEmpty ? used : words.take(1));
  }
  if (where != null) {
    for (final RegExpMatch token in _sqlIdentifierRe.allMatches(
      where.group(1)!,
    )) {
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
