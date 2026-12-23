import 'dart:io';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:fushi_lints/src/code_visitor.dart';
import 'package:fushi_lints/src/ledger/partial_index_lookup.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// [PartialIndexLookups.keys] 与真实仓库的索引声明对齐：数据库目录全部手写文件里的
/// `CREATE INDEX … WHERE <列> != ''`（`@TableIndex.sql` 注解或手写 DDL）恰好就是那份清单，
/// 冻结的迁移除外。新声明一条部分索引而不登记，规则管不到它，这里红。
void main() {
  final Directory repoRoot = Directory.current.parent.parent;

  test('键列清单 = 数据库目录里声明的 != \'\' 部分索引', () {
    final _IndexDeclarations found = _IndexDeclarations();
    int files = 0;
    for (final FileSystemEntity e in Directory(
      p.join(repoRoot.path, PartialIndexLookups.databaseDir),
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      if (e.path.endsWith('.g.dart')) continue;
      final String path = p
          .relative(e.path, from: repoRoot.path)
          .replaceAll(r'\', '/');
      if (PartialIndexLookups.ledger.isUncounted(
        path,
        PartialIndexLookups.keys.first.kind,
      )) {
        continue;
      }
      files++;
      parseString(
        content: e.readAsStringSync(),
        featureSet: FeatureSet.latestLanguageVersion(),
        throwIfDiagnostics: false,
      ).unit.accept(found);
    }
    expect(files, greaterThan(10), reason: '数据库目录没扫到');
    expect(found.keys, <String>{
      for (final PartialIndexKey k in PartialIndexLookups.keys)
        '${k.tableClass}.${k.getter} = ${k.kind}',
    });
  });

  test('声明扫描认得注解与手写 DDL，放过别的部分索引', () {
    final _IndexDeclarations found = _IndexDeclarations();
    parseString(
      content: r'''
@TableIndex.sql(
  'CREATE UNIQUE INDEX i ON my_books (my_uid) '
  "WHERE my_uid IS NOT NULL AND my_uid != ''",
)
@TableIndex.sql('CREATE INDEX j ON my_books (hash) WHERE hash IS NOT NULL')
class MyBooks extends Table {}

const String ddl =
    "CREATE INDEX IF NOT EXISTS k ON other_books (uid) WHERE uid <> ''";
String f(String t) => "CREATE INDEX l ON $t (uid) WHERE uid != ''";
''',
    ).unit.accept(found);
    expect(found.keys, <String>{
      'MyBooks.myUid = my_books.my_uid',
      'OtherBooks.uid = other_books.uid',
      '?.uid = ?.uid',
    });
  });
}

/// 收 `CREATE INDEX … ON <表> … WHERE … <列> != ''` 的（表类, getter, 表, 列）。注解挂在
/// 表类上就用那个类名，手写 DDL 按 drift 的命名规则推。
class _IndexDeclarations extends CodeVisitor {
  final Set<String> keys = <String>{};

  static final RegExp _index = RegExp(
    r'\bCREATE\s+(?:UNIQUE\s+)?INDEX\b[\s\S]*?\bON\s+"?([\w?]+)"?\s*\([\s\S]*?\bWHERE\b([\s\S]*)',
    caseSensitive: false,
  );
  static final RegExp _nonEmpty = RegExp(r"(\w+)\s*(?:!=|<>)\s*''");

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) =>
      _add(node, node.value);

  @override
  void visitAdjacentStrings(AdjacentStrings node) => _add(
    node,
    <String>[for (final StringLiteral s in node.strings) _text(s)].join(),
  );

  @override
  void visitStringInterpolation(StringInterpolation node) {
    _add(node, _text(node));
    super.visitStringInterpolation(node);
  }

  static String _text(StringLiteral s) => switch (s) {
    SimpleStringLiteral() => s.value,
    AdjacentStrings() => s.strings.map(_text).join(),
    StringInterpolation() => <String>[
      for (final InterpolationElement e in s.elements)
        e is InterpolationString ? e.value : '?',
    ].join(),
  };

  void _add(AstNode node, String sql) {
    final RegExpMatch? index = _index.firstMatch(sql);
    if (index == null) return;
    final String table = index[1]!;
    final AstNode? annotated = node.thisOrAncestorOfType<Annotation>()?.parent;
    final String tableClass = annotated is ClassDeclaration
        ? annotated.namePart.typeName.lexeme
        : _pascal(table);
    for (final RegExpMatch c in _nonEmpty.allMatches(index[2]!)) {
      final String pascal = _pascal(c[1]!);
      final String getter = pascal[0].toLowerCase() + pascal.substring(1);
      keys.add('$tableClass.$getter = $table.${c[1]}');
    }
  }

  static String _pascal(String snake) => <String>[
    for (final String s in snake.split('_'))
      if (s.isNotEmpty) s[0].toUpperCase() + s.substring(1),
  ].join();
}
