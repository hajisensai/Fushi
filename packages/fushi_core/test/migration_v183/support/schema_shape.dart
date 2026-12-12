// 库结构的「语义形状」：结构等价守卫（设计 §7.2）比的就是它。
//
// 升级出来的库与 `onCreate` 新装的库，`sqlite_schema.sql` 文本必然不同（`ADD COLUMN` 追加在
// 表尾、`DROP COLUMN` 改写建表语句、迁移里手写的 DDL 与 drift 生成的引号 / 空白不同），所以
// 不比文本，比 SQLite 自己报告的结构：
// - 表：`PRAGMA table_list`（WITHOUT ROWID / STRICT）+ `table_xinfo`（列名、声明类型、非空、
//   默认值、主键位、隐藏 / 生成列）。列按名字比，不比列序；
// - 列与表上的 `CHECK` 约束、列的 `COLLATE`：pragma 不报告，只能从建表语句里切出来——按顶层
//   逗号把列定义切开，只取 `CHECK (...)` 与 `COLLATE x` 两种片段（规范化空白与引号），
//   其余文本差异（引号风格、显式 `NULL`）不算差异；
// - 索引：`index_list`（唯一、来源 c/u/pk、部分索引）+ `index_xinfo`（键列、顺序、排序规则）
//   + 部分索引的 `WHERE` 子句。`sqlite_autoindex_*` 的名字取决于约束书写顺序，按内容比；
// - 外键：`foreign_key_list`，按 (from 列组, 目标表, to 列组, ON UPDATE, ON DELETE, MATCH) 比；
// - 触发器、视图：按名字比规范化后的语句文本（它们只能整条建，不存在 ALTER 带来的文本漂移）。
import 'package:sqlite3/sqlite3.dart';

/// 一个库的结构形状。两个形状 `==` 当且仅当 [diff] 为空。
final class SchemaShape {
  SchemaShape._(this.tables, this.triggers, this.views);

  /// 从打开的库读出形状（只读）。内部表（`sqlite_*`）不算。
  factory SchemaShape.read(Database db) {
    final Map<String, TableShape> tables = <String, TableShape>{};
    for (final Row t in db.select(
      'SELECT name, type, wr, strict FROM pragma_table_list '
      "WHERE schema = 'main' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' "
      'ORDER BY name',
    )) {
      final String name = t['name'] as String;
      final String type = t['type'] as String;
      if (type == 'view') continue;
      final String? createSql =
          db.select(
                'SELECT sql FROM main.sqlite_schema WHERE type = ? AND name = ?',
                <Object?>[type == 'virtual' ? 'table' : type, name],
              ).firstOrNull?['sql']
              as String?;
      tables[name] = TableShape._read(
        db,
        name,
        kind: type,
        withoutRowid: (t['wr'] as int) != 0,
        strict: (t['strict'] as int) != 0,
        createSql: createSql ?? '',
      );
    }
    final Map<String, String> triggers = <String, String>{
      for (final Row r in db.select(
        "SELECT name, sql FROM main.sqlite_schema WHERE type = 'trigger'",
      ))
        r['name'] as String: normalizeSql(r['sql'] as String),
    };
    final Map<String, String> views = <String, String>{
      for (final Row r in db.select(
        "SELECT name, sql FROM main.sqlite_schema WHERE type = 'view'",
      ))
        r['name'] as String: normalizeSql(r['sql'] as String),
    };
    return SchemaShape._(tables, triggers, views);
  }

  final Map<String, TableShape> tables;
  final Map<String, String> triggers;
  final Map<String, String> views;

  /// [this]（期望，通常是新装库）与 [actual]（通常是升级出来的库）的全部差异，一行一条；
  /// 空列表 = 结构等价。
  List<String> diff(SchemaShape actual) {
    final List<String> out = <String>[];
    _diffKeys(out, 'table', tables, actual.tables, (
      String name,
      TableShape e,
      TableShape a,
    ) {
      e._diff(out, 'table $name', a);
    });
    _diffKeys(out, 'trigger', triggers, actual.triggers, (
      String name,
      String e,
      String a,
    ) {
      if (e != a) out.add('trigger $name: 期望 `$e`，实际 `$a`');
    });
    _diffKeys(out, 'view', views, actual.views, (
      String name,
      String e,
      String a,
    ) {
      if (e != a) out.add('view $name: 期望 `$e`，实际 `$a`');
    });
    return out;
  }

  @override
  bool operator ==(Object other) => other is SchemaShape && diff(other).isEmpty;

  @override
  int get hashCode => Object.hashAllUnordered(tables.keys);
}

/// 一张表的形状。
final class TableShape {
  TableShape._({
    required this.kind,
    required this.withoutRowid,
    required this.strict,
    required this.columns,
    required this.tableChecks,
    required this.indexes,
    required this.foreignKeys,
  });

  factory TableShape._read(
    Database db,
    String table, {
    required String kind,
    required bool withoutRowid,
    required bool strict,
    required String createSql,
  }) {
    final _CreateTableParts parts = _CreateTableParts.parse(createSql);
    final Map<String, ColumnShape> columns = <String, ColumnShape>{};
    for (final Row c in db.select(
      'SELECT name, type, "notnull", dflt_value, pk, hidden '
      'FROM pragma_table_xinfo(?)',
      <Object?>[table],
    )) {
      final String name = c['name'] as String;
      final String def = parts.columnDefs[name.toLowerCase()] ?? '';
      columns[name] = ColumnShape(
        type: (c['type'] as String).toUpperCase(),
        notNull: (c['notnull'] as int) != 0,
        defaultValue: c['dflt_value'] as String?,
        primaryKeyPosition: c['pk'] as int,
        hidden: c['hidden'] as int,
        checks: _extractChecks(def),
        collation: _extractCollation(def),
      );
    }

    final Map<String, IndexShape> indexes = <String, IndexShape>{};
    for (final Row i in db.select(
      'SELECT name, "unique", origin, partial FROM pragma_index_list(?)',
      <Object?>[table],
    )) {
      final String name = i['name'] as String;
      // 自动索引（UNIQUE / 主键约束）没有建索引语句，也不会有表达式键。
      final String? indexSql =
          db.select(
                "SELECT sql FROM main.sqlite_schema WHERE type = 'index' "
                'AND name = ?',
                <Object?>[name],
              ).firstOrNull?['sql']
              as String?;
      final List<Row> keyRows = <Row>[
        for (final Row k in db.select(
          'SELECT seqno, cid, name, "desc", coll, "key" '
          'FROM pragma_index_xinfo(?) ORDER BY seqno',
          <Object?>[name],
        ))
          if ((k['key'] as int) != 0) k,
      ];
      // 表达式键（cid = -2）pragma 只报 `NULL` 名，表达式文本要从建索引语句里切：键条目
      // 与 xinfo 的键行按书写顺序一一对应。
      final List<String>? keyItems = keyRows.any((Row k) => k['cid'] == -2)
          ? _indexKeyItems(indexSql!)
          : null;
      final List<String> keys = <String>[
        for (int n = 0; n < keyRows.length; n++)
          '${keyRows[n]['cid'] == -2 ? 'expr(${_expressionKeyText(keyItems![n])})' : keyRows[n]['name']}'
              '${(keyRows[n]['desc'] as int) != 0 ? ' DESC' : ''}'
              ' COLLATE ${keyRows[n]['coll']}',
      ];
      String? where;
      if ((i['partial'] as int) != 0) where = _partialWhere(indexSql!);
      final IndexShape shape = IndexShape(
        unique: (i['unique'] as int) != 0,
        origin: i['origin'] as String,
        keys: keys,
        where: where,
      );
      // 自动索引的名字随约束书写顺序编号，按内容作键。
      final String key = name.startsWith('sqlite_autoindex_')
          ? '<auto ${shape.origin}>(${keys.join(', ')})'
          : name;
      indexes[key] = shape;
    }

    final Map<int, List<Row>> fkById = <int, List<Row>>{};
    for (final Row f in db.select(
      'SELECT id, seq, "table", "from", "to", on_update, on_delete, "match" '
      'FROM pragma_foreign_key_list(?) ORDER BY id, seq',
      <Object?>[table],
    )) {
      fkById.putIfAbsent(f['id'] as int, () => <Row>[]).add(f);
    }
    final List<String> foreignKeys = <String>[
      for (final List<Row> rows in fkById.values)
        '(${rows.map((Row r) => r['from']).join(', ')}) -> '
            '${rows.first['table']}(${rows.map((Row r) => r['to'] ?? '<pk>').join(', ')}) '
            'ON UPDATE ${rows.first['on_update']} '
            'ON DELETE ${rows.first['on_delete']} '
            'MATCH ${rows.first['match']}',
    ]..sort();

    return TableShape._(
      kind: kind,
      withoutRowid: withoutRowid,
      strict: strict,
      columns: columns,
      tableChecks: parts.tableChecks,
      indexes: indexes,
      foreignKeys: foreignKeys,
    );
  }

  /// `table` / `virtual` / `shadow`。
  final String kind;
  final bool withoutRowid;
  final bool strict;
  final Map<String, ColumnShape> columns;

  /// 表级 `CHECK` 约束（规范化文本，排序）。
  final List<String> tableChecks;
  final Map<String, IndexShape> indexes;

  /// 外键（规范化描述，排序）。
  final List<String> foreignKeys;

  void _diff(List<String> out, String t, TableShape a) {
    if (kind != a.kind) out.add('$t: 表类型 期望 $kind，实际 ${a.kind}');
    if (withoutRowid != a.withoutRowid) {
      out.add('$t: WITHOUT ROWID 期望 $withoutRowid，实际 ${a.withoutRowid}');
    }
    if (strict != a.strict) out.add('$t: STRICT 期望 $strict，实际 ${a.strict}');
    _diffKeys(out, '$t column', columns, a.columns, (
      String name,
      ColumnShape e,
      ColumnShape c,
    ) {
      for (final String d in e._diff(c)) {
        out.add('$t.$name: $d');
      }
    });
    if (!_listEq(tableChecks, a.tableChecks)) {
      out.add('$t: 表级 CHECK 期望 $tableChecks，实际 ${a.tableChecks}');
    }
    _diffKeys(out, '$t index', indexes, a.indexes, (
      String name,
      IndexShape e,
      IndexShape c,
    ) {
      if (e != c) out.add('$t index $name: 期望 $e，实际 $c');
    });
    if (!_listEq(foreignKeys, a.foreignKeys)) {
      out.add('$t: 外键 期望 $foreignKeys，实际 ${a.foreignKeys}');
    }
  }
}

/// 一列的形状。
final class ColumnShape {
  const ColumnShape({
    required this.type,
    required this.notNull,
    required this.defaultValue,
    required this.primaryKeyPosition,
    required this.hidden,
    required this.checks,
    required this.collation,
  });

  final String type;
  final bool notNull;

  /// `table_xinfo.dflt_value` 原文（表达式文本，如 `0`、`'live'`、`NULL`）。
  final String? defaultValue;

  /// 0 = 不是主键；否则是在主键里的位置（从 1 起）。
  final int primaryKeyPosition;

  /// 0 普通列；1 虚表隐藏列；2 / 3 生成列（VIRTUAL / STORED）。
  final int hidden;
  final List<String> checks;
  final String? collation;

  List<String> _diff(ColumnShape a) => <String>[
    if (type != a.type) '类型 期望 $type，实际 ${a.type}',
    if (notNull != a.notNull) 'NOT NULL 期望 $notNull，实际 ${a.notNull}',
    if (defaultValue != a.defaultValue)
      'DEFAULT 期望 $defaultValue，实际 ${a.defaultValue}',
    if (primaryKeyPosition != a.primaryKeyPosition)
      '主键位 期望 $primaryKeyPosition，实际 ${a.primaryKeyPosition}',
    if (hidden != a.hidden) 'hidden 期望 $hidden，实际 ${a.hidden}',
    if (!_listEq(checks, a.checks)) 'CHECK 期望 $checks，实际 ${a.checks}',
    if (collation != a.collation) 'COLLATE 期望 $collation，实际 ${a.collation}',
  ];
}

/// 一个索引的形状。
final class IndexShape {
  const IndexShape({
    required this.unique,
    required this.origin,
    required this.keys,
    required this.where,
  });

  final bool unique;

  /// `c`（CREATE INDEX）/ `u`（UNIQUE 约束）/ `pk`（主键）。
  final String origin;
  final List<String> keys;
  final String? where;

  @override
  bool operator ==(Object other) =>
      other is IndexShape &&
      unique == other.unique &&
      origin == other.origin &&
      _listEq(keys, other.keys) &&
      where == other.where;

  @override
  int get hashCode => Object.hash(unique, origin, Object.hashAll(keys), where);

  @override
  String toString() =>
      '${unique ? 'UNIQUE ' : ''}[$origin](${keys.join(', ')})'
      '${where == null ? '' : ' WHERE $where'}';
}

/// 规范化 SQL 文本：去掉 `IF NOT EXISTS`、标识符引号，空白折叠成一个空格，括号内侧不留空白。
/// 只用于触发器 / 视图 / CHECK / 部分索引条件这类「整段书写、不被 ALTER 改写」的片段。
String normalizeSql(String sql) {
  String s = sql.replaceAll(RegExp(r'\s+'), ' ').trim();
  s = s.replaceAll(RegExp(r'IF NOT EXISTS ', caseSensitive: false), '');
  s = s.replaceAllMapped(
    RegExp(r'"([^"]*)"|`([^`]*)`|\[([^\]]*)\]'),
    (Match m) => m.group(1) ?? m.group(2) ?? m.group(3)!,
  );
  s = s.replaceAll('( ', '(').replaceAll(' )', ')');
  if (s.endsWith(';')) s = s.substring(0, s.length - 1).trimRight();
  return s;
}

void _diffKeys<V>(
  List<String> out,
  String what,
  Map<String, V> expected,
  Map<String, V> actual,
  void Function(String name, V expected, V actual) both,
) {
  final List<String> names = <String>{...expected.keys, ...actual.keys}.toList()
    ..sort();
  for (final String name in names) {
    final V? e = expected[name];
    final V? a = actual[name];
    if (e == null) {
      out.add('$what $name: 新装库没有，升级库多出来');
    } else if (a == null) {
      out.add('$what $name: 新装库有，升级库缺');
    } else {
      both(name, e, a);
    }
  }
}

bool _listEq(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 建表语句括号内的顶层条目：列定义（按小写列名）与表级 CHECK。
final class _CreateTableParts {
  _CreateTableParts(this.columnDefs, this.tableChecks);

  factory _CreateTableParts.parse(String sql) {
    final Map<String, String> columns = <String, String>{};
    final List<String> checks = <String>[];
    final int open = sql.indexOf('(');
    final int close = sql.lastIndexOf(')');
    if (open < 0 || close <= open) return _CreateTableParts(columns, checks);
    for (final String item in _splitTopLevel(sql.substring(open + 1, close))) {
      final String trimmed = item.trim();
      final String upper = trimmed.toUpperCase();
      // 约束条目 = 关键字后跟空白或括号；不带引号、以这些词开头的列名（`checked_at`、
      // `unique_key`）是列定义。
      if (_tableCheckItem.hasMatch(upper)) {
        checks.addAll(_extractChecks(trimmed));
      } else if (_tableConstraintItem.hasMatch(upper)) {
        // 主键 / 唯一 / 外键由 pragma 报告；具名 CONSTRAINT 里的 CHECK 仍要收。
        if (upper.contains('CHECK')) checks.addAll(_extractChecks(trimmed));
      } else {
        final String name = _leadingIdentifier(trimmed);
        columns[name.toLowerCase()] = trimmed;
      }
    }
    checks.sort();
    return _CreateTableParts(columns, checks);
  }

  final Map<String, String> columnDefs;
  final List<String> tableChecks;
}

final RegExp _tableCheckItem = RegExp(r'^CHECK\s*\(');
final RegExp _tableConstraintItem = RegExp(
  r'^(?:CONSTRAINT\s|PRIMARY\s+KEY\s*\(|UNIQUE\s*\(|FOREIGN\s+KEY\s*\()',
);

/// 按顶层逗号切分（跳过括号、引号内的逗号）。
List<String> _splitTopLevel(String body) {
  final List<String> out = <String>[];
  int depth = 0;
  String? quote;
  int start = 0;
  for (int i = 0; i < body.length; i++) {
    final String ch = body[i];
    if (quote != null) {
      if (ch == quote) quote = null;
      continue;
    }
    switch (ch) {
      case "'" || '"' || '`':
        quote = ch;
      case '[':
        quote = ']';
      case '(':
        depth++;
      case ')':
        depth--;
      case ',' when depth == 0:
        out.add(body.substring(start, i));
        start = i + 1;
    }
  }
  out.add(body.substring(start));
  return out;
}

String _leadingIdentifier(String def) {
  final String first = def[0];
  final String? end = switch (first) {
    '"' => '"',
    '`' => '`',
    '[' => ']',
    _ => null,
  };
  if (end != null) {
    final int close = def.indexOf(end, 1);
    return def.substring(1, close);
  }
  return def.split(RegExp(r'\s')).first;
}

/// 片段里全部 `CHECK (...)`（括号配平），规范化后排序。
List<String> _extractChecks(String def) {
  final List<String> out = <String>[];
  final RegExp kw = RegExp(r'\bCHECK\s*\(', caseSensitive: false);
  for (final RegExpMatch m in kw.allMatches(def)) {
    int depth = 0;
    String? quote;
    for (int i = m.end - 1; i < def.length; i++) {
      final String ch = def[i];
      if (quote != null) {
        if (ch == quote) quote = null;
        continue;
      }
      if (ch == "'" || ch == '"') {
        quote = ch;
      } else if (ch == '(') {
        depth++;
      } else if (ch == ')') {
        depth--;
        if (depth == 0) {
          out.add(normalizeSql(def.substring(m.start, i + 1)));
          break;
        }
      }
    }
  }
  return out..sort();
}

String? _extractCollation(String def) {
  final RegExpMatch? m = RegExp(
    r'\bCOLLATE\s+"?([A-Za-z0-9_]+)"?',
    caseSensitive: false,
  ).firstMatch(def);
  return m?.group(1)?.toUpperCase();
}

/// 建索引语句 `ON <表> (…)` 括号内的顶层键条目（原文）。
List<String> _indexKeyItems(String createIndexSql) {
  final RegExpMatch m = RegExp(
    r'\bON\s+(?:"[^"]*"|`[^`]*`|\[[^\]]*\]|[^\s(]+)\s*\(',
    caseSensitive: false,
  ).firstMatch(createIndexSql)!;
  int depth = 0;
  String? quote;
  for (int i = m.end - 1; i < createIndexSql.length; i++) {
    final String ch = createIndexSql[i];
    if (quote != null) {
      if (ch == quote) quote = null;
      continue;
    }
    if (ch == "'" || ch == '"' || ch == '`') {
      quote = ch;
    } else if (ch == '(') {
      depth++;
    } else if (ch == ')') {
      depth--;
      if (depth == 0) {
        return _splitTopLevel(createIndexSql.substring(m.end, i));
      }
    }
  }
  throw FormatException('建索引语句括号不配平', createIndexSql);
}

/// 表达式键条目去掉尾部的排序方向与 COLLATE（这两项由 pragma 单独报告），规范化。
String _expressionKeyText(String item) => normalizeSql(
  item.trim().replaceFirst(
    RegExp(r'(\s+COLLATE\s+\S+)?(\s+(ASC|DESC))?$', caseSensitive: false),
    '',
  ),
);

String _partialWhere(String createIndexSql) {
  final RegExpMatch? m = RegExp(
    r'\bWHERE\b',
    caseSensitive: false,
  ).firstMatch(createIndexSql);
  return m == null ? '' : normalizeSql(createIndexSql.substring(m.end));
}
