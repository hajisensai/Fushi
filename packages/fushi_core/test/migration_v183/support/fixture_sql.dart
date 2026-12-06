// 发版 fixture 的 SQL 文本形态：整库导出（[dumpDatabase]）与还原（[loadDump]）。
//
// 这一份文件有两个使用方，必须只依赖 `dart:` 与 `package:sqlite3`：
// - 测试（`test/migration_v183/**`）把入库冻结的 `test/fixtures/v<N>_release.sql` 还原成
//   真实的磁盘库，再交给当前代码升级；
// - 工具 `tool/db_fixture/dump_release_fixture.dart` 把它连同
//   `release_fixture_runner.dart` 复制进一个用发版 tag 的 `fushi_core` 解析的临时包里，
//   在那边新装库、灌种子、导出。两边用同一份导出 / 还原实现，fixture 的形态只有一个口径。
//
// 导出形态（决定性，同一个库两次导出逐字节相同）：
// 1. 头注释 + `PRAGMA user_version`；
// 2. 一个事务里：按 `sqlite_schema` 的 rowid 顺序建全部普通表（`CREATE TABLE` 原文，列序、
//    约束、默认值逐字保留）→ 逐表按主键顺序插数据 → `sqlite_sequence` → 再建索引、视图、
//    触发器（数据先于触发器落地，还原时不会触发任何触发器）。
// 虚表（FTS 等）没有可逐行还原的形态，遇到直接抛：等哪一版 schema 引入了虚表，再按它的
// 实际形态在这里加一种导出，而不是悄悄漏掉。
import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

/// fixture 文件头第一行，[loadDump] 用它确认拿到的是本工具产出的文本。
const String kFixtureDumpMagic = '-- fushi-db-fixture v1';

/// 把 [db] 整库导出成 SQL 文本。[headerLines] 逐行写进头注释（来源 tag、生成命令等）。
String dumpDatabase(
  Database db, {
  List<String> headerLines = const <String>[],
}) {
  final StringBuffer out = StringBuffer()..writeln(kFixtureDumpMagic);
  for (final String line in headerLines) {
    out.writeln('-- $line');
  }
  final int userVersion =
      db.select('PRAGMA user_version').first.values.first! as int;
  out
    ..writeln('PRAGMA user_version = $userVersion;')
    ..writeln('PRAGMA foreign_keys = OFF;')
    ..writeln('BEGIN;');

  final Map<String, ({String type, bool withoutRowid})> tableList =
      <String, ({String type, bool withoutRowid})>{
        for (final Row row in db.select('PRAGMA main.table_list'))
          row['name'] as String: (
            type: row['type'] as String,
            withoutRowid: (row['wr'] as int) != 0,
          ),
      };

  final List<Row> objects = db.select(
    'SELECT type, name, tbl_name, sql FROM main.sqlite_schema '
    'WHERE sql IS NOT NULL ORDER BY rowid',
  );
  final List<String> tables = <String>[];
  final List<String> later = <String>[];
  for (final Row row in objects) {
    final String type = row['type'] as String;
    final String name = row['name'] as String;
    final String sql = row['sql'] as String;
    if (name.startsWith('sqlite_')) continue;
    switch (type) {
      case 'table':
        final String? listed = tableList[name]?.type;
        if (listed == 'virtual' || listed == 'shadow') {
          throw UnsupportedError(
            'fixture 导出不支持虚表 / 影子表：$name（$listed）。'
            '先在 fixture_sql.dart 里为它加一种可还原的导出形态。',
          );
        }
        tables.add(name);
        out.writeln('$sql;');
      case 'index' || 'view' || 'trigger':
        later.add('$sql;');
      default:
        throw UnsupportedError('未知的 schema 对象类型 $type（$name）');
    }
  }

  for (final String table in tables) {
    _dumpRows(db, out, table, withoutRowid: tableList[table]!.withoutRowid);
  }

  final bool hasSequence = db
      .select("SELECT 1 FROM main.sqlite_schema WHERE name = 'sqlite_sequence'")
      .isNotEmpty;
  if (hasSequence) {
    out.writeln('DELETE FROM sqlite_sequence;');
    for (final Row row in db.select(
      'SELECT name, seq FROM sqlite_sequence ORDER BY name',
    )) {
      out.writeln(
        'INSERT INTO sqlite_sequence(name, seq) VALUES '
        '(${sqlLiteral(row['name'])}, ${sqlLiteral(row['seq'])});',
      );
    }
  }

  later.forEach(out.writeln);
  out.writeln('COMMIT;');
  return out.toString();
}

void _dumpRows(
  Database db,
  StringBuffer out,
  String table, {
  required bool withoutRowid,
}) {
  final List<Row> info = db.select(
    'SELECT name, pk FROM pragma_table_info(?)',
    <Object?>[table],
  );
  final List<String> columns = <String>[
    for (final Row c in info) c['name'] as String,
  ];
  final String order;
  if (withoutRowid) {
    final List<Row> pk = info.where((Row c) => (c['pk'] as int) > 0).toList()
      ..sort((Row a, Row b) => (a['pk'] as int).compareTo(b['pk'] as int));
    order = pk.map((Row c) => quoteIdentifier(c['name'] as String)).join(', ');
  } else {
    order = 'rowid';
  }
  final String columnList = columns.map(quoteIdentifier).join(', ');
  final ResultSet rows = db.select(
    'SELECT $columnList FROM main.${quoteIdentifier(table)} ORDER BY $order',
  );
  for (final Row row in rows) {
    final String values = <String>[
      for (final String c in columns) sqlLiteral(row[c]),
    ].join(', ');
    out.writeln(
      'INSERT INTO ${quoteIdentifier(table)} ($columnList) VALUES ($values);',
    );
  }
}

/// 把 [dumpDatabase] 产出的文本还原进一个**空**库 [db]。
void loadDump(Database db, String sql) {
  if (!sql.startsWith(kFixtureDumpMagic)) {
    throw FormatException('不是 fushi-db-fixture 文本（缺少首行 $kFixtureDumpMagic）');
  }
  final bool empty = db
      .select("SELECT 1 FROM main.sqlite_schema WHERE name NOT LIKE 'sqlite_%'")
      .isEmpty;
  if (!empty) {
    throw StateError('loadDump 只往空库里还原');
  }
  db.execute(sql);
}

/// SQL 标识符加双引号（内部双引号成对转义）。
String quoteIdentifier(String name) => '"${name.replaceAll('"', '""')}"';

/// 单个值的 SQL 字面量；整数、浮点、文本、BLOB、NULL 都无损往返。
///
/// 含控制字符（换行、回车、制表…）的文本写成 `CAST(X'<UTF-8>' AS TEXT)`：fixture 一行一条
/// 语句，且仓库对文本文件做行尾归一（`.gitattributes` 的 `eol=lf`），字面量里的回车会被吃掉。
String sqlLiteral(Object? value) {
  return switch (value) {
    null => 'NULL',
    final int v => v.toString(),
    final double v when v.isNaN => 'NULL',
    final double v when v == double.infinity => '9e999',
    final double v when v == double.negativeInfinity => '-9e999',
    // Dart 的 double.toString 是最短可往返表示，且总带小数点或指数，SQLite 按 REAL 读回。
    final double v => v.toString(),
    final String v when v.contains(_controlChar) =>
      "CAST(X'${_hex(utf8.encode(v))}' AS TEXT)",
    final String v => "'${v.replaceAll("'", "''")}'",
    final Uint8List v => "X'${_hex(v)}'",
    final List<int> v => "X'${_hex(v)}'",
    _ => throw ArgumentError.value(value, 'value', '不支持的 SQLite 值类型'),
  };
}

final RegExp _controlChar = RegExp(r'[\x00-\x1f\x7f]');

String _hex(List<int> bytes) {
  final StringBuffer b = StringBuffer();
  for (final int x in bytes) {
    b.write(x.toRadixString(16).padLeft(2, '0').toUpperCase());
  }
  return b.toString();
}
