// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**

import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// `CREATE INDEX … WHERE <列> != ''` 的一条部分索引。
typedef _Key = ({String table, String column});

String _camel(String snake) => snake.replaceAllMapped(
  RegExp('_([a-z0-9])'),
  (Match m) => m.group(1)!.toUpperCase(),
);

/// 等值 / 集合比较却没带索引条件的写法（[source] 已去注释）。
///
/// 三种形状：`epubBooks.uid.equals(…)`；`select / update / delete(epubBooks)` 语句里闭包
/// 参数的 `t.uid.equals(…)`；手写 SQL 里 `epub_books [别名]` 之后 `uid` 参与 `=` / `IN`，
/// 同一条语句却没有 `uid != ''`。
List<String> partialIndexOffenders(String source, _Key key) {
  final String table = _camel(key.table);
  final String column = _camel(key.column);
  const String compare =
      r'\.(?:equals|equalsExp|equalsNullable|isValue|isIn|isInKeys)\(';
  final List<String> out = <String>[];
  void add(String shape, String text) =>
      out.add('$shape: ${text.replaceAll(RegExp(r'\s+'), ' ').trim()}');

  for (final Match m in RegExp(
    '\\b$table\\.$column$compare',
  ).allMatches(source)) {
    add('drift', m.group(0)!);
  }
  // 列写在比较的右边（`x.entryKey.equalsExp(epubBooks.uid)`）。
  for (final Match m in RegExp(
    '\\.equalsExp\\(\\s*(?:\\w+\\.)*$table\\.$column\\b',
  ).allMatches(source)) {
    add('drift', m.group(0)!);
  }
  final RegExp closureCompare = RegExp('\\b([a-z]\\w*)\\.$column$compare');
  for (final Match m in RegExp(
    '\\b(?:select|selectOnly|update|delete)\\(\\s*(?:\\w+\\.)*$table,?\\s*\\)',
  ).allMatches(source)) {
    final String statement = _statementFrom(source, m.start);
    for (final Match c in closureCompare.allMatches(statement)) {
      // 显式写了别的表（`srtBooks.uid`）的不是这张表的列。
      if (RegExp(
        '\\(\\s*(?:\\\$\\w+\\s+)?${c.group(1)}\\s*\\)',
      ).hasMatch(statement)) {
        add('drift', c.group(0)!);
      }
    }
  }

  // 相邻字面量拼成的 SQL：去掉引号与换行再看。
  final String sql = source.replaceAll(RegExp(r'''['"]\s*\n\s*r?['"]'''), '');
  for (final Match m in RegExp(
    '\\b(FROM|JOIN|UPDATE)\\s+${key.table}\\b(?:\\s+(?:AS\\s+)?'
    r'(?!WHERE\b|ON\b|SET\b|JOIN\b|ORDER\b|LIMIT\b|LEFT\b|INNER\b|GROUP\b)(\w+))?',
  ).allMatches(sql)) {
    // 赋值（`SET uid = ?`）不是查找。
    final String statement = _statementFrom(
      sql,
      m.start,
    ).replaceFirst(RegExp(r'\bSET\b.*?(?=\bWHERE\b|$)', dotAll: true), '');
    final String? alias = m.group(2);
    final String ref = alias == null
        ? '(?<![\\w.])(?:${key.table}\\.)?${key.column}'
        : '\\b$alias\\.${key.column}';
    final bool compared = RegExp(
      "$ref\\s*(?:=(?!\\s*\\\\?')|IN\\b)|=\\s*$ref\\b",
    ).hasMatch(statement);
    if (compared &&
        !RegExp("$ref\\s*(?:!=|<>)\\s*(?:''|\\\\'\\\\')").hasMatch(statement)) {
      add('sql', statement.substring(0, statement.length.clamp(0, 160)));
    }
  }
  return out;
}

String _statementFrom(String source, int start) {
  final int end = source.indexOf(';', start);
  return source.substring(start, end < 0 ? source.length : end);
}

/// 迁移步骤是按当时的 schema 写死的一次性 SQL，不走运行期索引。
bool _isFrozenMigration(String path) =>
    path.contains('/database/migrations/') ||
    path.endsWith('/database/database.dart');

void main() {
  Future<Set<_Key>> partialKeys() async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    try {
      return <_Key>{
        for (final QueryRow r
            in await db
                .customSelect(
                  "SELECT tbl_name, sql FROM sqlite_master WHERE type = 'index' "
                  "AND sql LIKE '% WHERE %'",
                )
                .get())
          for (final Match m in RegExp(
            r"(\w+)\s*(?:!=|<>)\s*''",
          ).allMatches(r.read<String>('sql')))
            (table: r.read<String>('tbl_name'), column: m.group(1)!),
      };
    } finally {
      await db.close();
    }
  }

  test('部分索引的键列做等值查询必须带索引条件', () async {
    final Set<_Key> keys = await partialKeys();
    expect(keys, contains((table: 'epub_books', column: 'uid')));
    expect(keys, contains((table: 'audiobooks', column: 'audiobook_id')));

    final List<SourceFile> files = productDartSources();
    expect(files.length, greaterThan(100), reason: '扫描根找错了');
    final List<String> offenders = <String>[
      for (final SourceFile f in files)
        if (!f.path.endsWith('.g.dart') && !_isFrozenMigration(f.path))
          for (final _Key key in keys)
            for (final String o in partialIndexOffenders(
              maskComments(f.text),
              key,
            ))
              '${f.path}: $o',
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          "SQLite 从 `uid = ?` 推不出 `uid != ''`，部分索引用不上、整表扫。drift 用 "
          "equalsIndexedKey / isInIndexedKeys，手写 SQL 补 `AND <列> != ''`",
    );
  });

  test('守卫认得出每一种坏写法，放过正确写法', () {
    const _Key uid = (table: 'epub_books', column: 'uid');
    for (final String bad in <String>[
      'x..where(epubBooks.uid.equals(uid));',
      'innerJoin(epubBooks, a.localUid.equalsExp(db.epubBooks.uid));',
      '(select(epubBooks)..where((t) => t.uid.equals(uid))).get();',
      '(_db.update(\n  _db.epubBooks,\n)..where((t) => t.uid.isInKeys(k))).go();',
      r'(select(epubBooks)..where(($EpubBooksTable b) => b.uid.equals(u))).get();',
      "q('SELECT 1 FROM epub_books b WHERE b.uid = ?');",
      "q('SELECT a.x FROM a '\n  'JOIN epub_books b ON b.uid = a.local_uid');",
      "q('SELECT a.x FROM a JOIN epub_books b ON a.local_uid = b.uid');",
      "q('SELECT title FROM epub_books WHERE uid = ?');",
      "q('SELECT title FROM epub_books WHERE uid IN (1)');",
    ]) {
      expect(partialIndexOffenders(bad, uid), isNotEmpty, reason: bad);
    }
    for (final String good in <String>[
      'x..where(epubBooks.uid.equalsIndexedKey(uid));',
      '(select(srtBooks)..where((t) => t.uid.equals(uid))).get();',
      '(select(epubBooks)..where((t) => t.bookKey.equals(k))).get();',
      '(select(epubBooks)..where((t) => t.uid.isInIndexedKeys(k))).get();',
      "q(\"SELECT 1 FROM epub_books b WHERE b.uid = ? AND b.uid != ''\");",
      "q('SELECT uid FROM epub_books WHERE book_key = ?');",
      "q('UPDATE epub_books SET uid = ? WHERE book_key = ?');",
      r"q('SELECT id FROM epub_books WHERE uid = \'\'');",
      'q("SELECT id FROM epub_books WHERE uid = \'\'");',
      "q('SELECT s.x FROM epub_books b JOIN s ON s.uid = b.book_key');",
    ]) {
      expect(partialIndexOffenders(good, uid), isEmpty, reason: good);
    }
  });
}
