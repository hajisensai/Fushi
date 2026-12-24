import 'package:fushi_lints/src/rules/partial_index_lookup.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<PartialIndexInAppTest>(PartialIndexInAppTest.new, <
    String,
    RuleCase<PartialIndexInAppTest>
  >{
    for (final (String name, String body, String at)
        in <(String, String, String)>[
          ('accessor', 'f(epubBooks.uid.equals(x));', 'epubBooks.uid'),
          (
            'equalsExp_rightSide',
            'f(srtBooks.uid.equalsExp(this.epubBooks.uid));',
            'this.epubBooks.uid',
          ),
          (
            'select_closure',
            '(select(epubBooks)..where((t) => t.uid.equals(x)));',
            't.uid',
          ),
          (
            'delete_closure_isInKeys',
            '(delete(\n  this.epubBooks,\n)..where((t) => t.uid.isInKeys(k)));',
            't.uid',
          ),
          (
            'typed_closure',
            r'(select(epubBooks)..where(($EpubBooksTable b) => b.uid.equals(x)));',
            'b.uid',
          ),
          (
            'alias_table',
            "final b = epubBooks.alias('b'); f(b.uid.isIn(k));",
            'b.uid',
          ),
          (
            'cascade_and_parens',
            'f((epubBooks.uid)..equals(x));',
            '(epubBooks.uid)',
          ),
          (
            'other_partial_key',
            'f(audiobooks.audiobookId.equals(x));',
            'audiobooks.audiobookId',
          ),
          (
            'condition_on_other_column',
            'f(epubBooks.uid.equals(x) & profiles.uid.isNonEmptyKey);',
            'epubBooks.uid',
          ),
          (
            'condition_only_in_or',
            'f(epubBooks.uid.equals(x) | epubBooks.uid.isNonEmptyKey);',
            'epubBooks.uid',
          ),
        ])
      'drift_${name}_reported': (PartialIndexInAppTest t) async {
        final String src = _drift(body);
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[t.lintAt(src, at)]);
      },
    'drift_correct_clean': (PartialIndexInAppTest t) async {
      await t.assertNoDiagnostics(
        _drift('''
f(epubBooks.uid.equalsIndexedKey(x));
f(epubBooks.uid.isInIndexedKeys(k));
f(srtBooks.uid.equalsExp(epubBooks.uid) & epubBooks.uid.isNonEmptyKey);
f(epubBooks.bookKey.equals(x) & (epubBooks.uid.isNonEmptyKey & epubBooks.uid.equals(x)));
(select(srtBooks)..where((t) => t.uid.equals(x)));
(select(epubBooks)..where((t) => t.bookKey.equals(x)));
(select(epubBooks)..where((t) => t.uid.isInIndexedKeys(k)));
f(epubBooks.uid);
'''),
      );
    },
    for (final (int i, String sql) in <String>[
      "'SELECT 1 FROM epub_books b WHERE b.uid = ?'",
      "'SELECT a.x FROM a '\n  'JOIN epub_books b ON b.uid = a.local_uid'",
      "'SELECT a.x FROM a JOIN epub_books b ON a.local_uid = b.uid'",
      "'SELECT title FROM epub_books WHERE uid = ?'",
      "'SELECT title FROM epub_books WHERE uid IN (1)'",
      "'SELECT title FROM src.epub_books AS e WHERE e.uid == ?'",
      "'select title from \"epub_books\" where epub_books.uid = 1'",
      "'SELECT 1 FROM a, epub_books b WHERE a.k = 1 AND b.uid = a.u'",
      "'DELETE FROM epub_books WHERE uid = ' + x",
      "'UPDATE epub_books SET uid = 1 WHERE uid = ?'",
      "'UPDATE a SET k = (SELECT b.book_key FROM epub_books b WHERE b.uid = a.u)'",
      r"'SELECT 1 FROM epub_books b WHERE b.uid = $x'",
      r"'SELECT 1 FROM epub_books $x WHERE $x.uid = 1'",
      "'SELECT 1 FROM audiobooks WHERE audiobook_id = ?'",
      "'SELECT 1 FROM profiles WHERE uid = ?'",
      // 条件写在别的一层 / 另一半复合查询 / 别的表上，帮不到这一处。
      "'SELECT 1 FROM epub_books b WHERE b.uid = ? AND EXISTS '\n"
          "  '(SELECT 1 FROM s WHERE s.uid != \\'\\')'",
      "\"SELECT 1 FROM epub_books WHERE uid = ? \"\n"
          "  \"UNION SELECT 1 FROM epub_books WHERE uid != ''\"",
      "\"SELECT 1 FROM epub_books b JOIN s ON s.uid != '' AND s.uid = b.uid\"",
    ].indexed)
      'sql_bad_${i}_reported': (PartialIndexInAppTest t) async {
        final String src = _sql(sql);
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, sql),
        ]);
      },
    for (final (int i, String sql) in <String>[
      "\"SELECT 1 FROM epub_books b WHERE b.uid = ? AND b.uid != ''\"",
      "\"SELECT 1 FROM epub_books b WHERE b.uid <> '' AND b.uid = ?\"",
      "'SELECT uid FROM epub_books WHERE book_key = ?'",
      "'UPDATE epub_books SET uid = ? WHERE book_key = ?'",
      r"'SELECT id FROM epub_books WHERE uid = \'\''",
      "\"SELECT id FROM epub_books WHERE uid = ''\"",
      "'SELECT s.x FROM epub_books b JOIN s ON s.uid = b.book_key'",
      "'SELECT 1 FROM epub_books WHERE book_key IN '\n"
          "  '(SELECT book_key FROM srt_books WHERE uid = ?)'",
      "'SELECT 1 FROM epub_books_old WHERE uid = ?'",
      "'INSERT INTO epub_books (uid) VALUES (1)'",
      "\"SELECT 1 FROM epub_books WHERE uid != ?\"",
    ].indexed)
      'sql_good_${i}_clean': (PartialIndexInAppTest t) async {
        await t.assertNoDiagnostics(_sql(sql));
      },
    'sql_condition_viaFinalVariable_clean': (PartialIndexInAppTest t) async {
      await t.assertNoDiagnostics('''
String f() {
  final String cond = "AND b.uid != ''";
  return 'SELECT 1 FROM epub_books b WHERE b.uid = ? \$cond';
}
''');
    },
    'testDirectory_notInScope': (PartialIndexInAppTest t) async {
      final String path = t.writePackageFile(
        'test/a_test.dart',
        _sql("'SELECT 1 FROM epub_books WHERE uid = ?'"),
      );
      await t.assertNoDiagnosticsInFile(path);
    },
  });
  defineRuleTests<PartialIndexInCoreTest>(
    PartialIndexInCoreTest.new,
    <String, RuleCase<PartialIndexInCoreTest>>{
      'migrations_uncounted_restOfDatabaseDir_reported':
          (PartialIndexInCoreTest t) async {
            const String sql = "'SELECT 1 FROM epub_books WHERE uid = ?'";
            final String src = _sql(sql);
            for (final String frozen in <String>[
              'lib/src/database/database.dart',
              'lib/src/database/migrations/v1.dart',
            ]) {
              await t.assertNoDiagnosticsInFile(
                t.writePackageFile(frozen, src),
              );
            }
            await t.assertDiagnosticsInFile(
              t.writePackageFile('lib/src/database/a.dart', src),
              <ExpectedDiagnostic>[t.lintAt(src, sql)],
            );
          },
    },
  );
}

String _drift(String body) =>
    '''
import 'package:fushi_core/fushi_core.dart';

class Repo extends FushiDatabase {
  void f(Object? o) {}
  void g(String x, List<String> k) {
    $body
  }
}
''';

String _sql(String literal) => 'String q(String x) => $literal;\n';

const String _database = r'''
class Expression<T> {
  Expression<bool> equals(T v) => throw 0;
  Expression<bool> equalsExp(Expression<T> v) => throw 0;
  Expression<bool> isIn(Iterable<T> v) => throw 0;
}

extension Bools on Expression<bool> {
  Expression<bool> operator &(Expression<bool> o) => throw 0;
  Expression<bool> operator |(Expression<bool> o) => throw 0;
}

extension Keys on Expression<String> {
  Expression<bool> isInKeys(Iterable<String> v) => throw 0;
  Expression<bool> get isNonEmptyKey => throw 0;
  Expression<bool> equalsIndexedKey(String v) => throw 0;
  Expression<bool> isInIndexedKeys(Iterable<String> v) => throw 0;
}

class EpubBooks {
  Expression<String> get uid => throw 0;
  Expression<String> get bookKey => throw 0;
}

class $EpubBooksTable extends EpubBooks {
  @override
  late final Expression<String> uid = throw 0;
  @override
  late final Expression<String> bookKey = throw 0;
  $EpubBooksTable alias(String a) => this;
}

class $SrtBooksTable {
  late final Expression<String> uid = throw 0;
}

class $AudiobooksTable {
  late final Expression<String> audiobookId = throw 0;
}

class $ProfilesTable {
  late final Expression<String> uid = throw 0;
}

class Statement<T> {
  void where(Expression<bool> Function(T t) filter) {}
}

class FushiDatabase {
  late final $EpubBooksTable epubBooks = throw 0;
  late final $SrtBooksTable srtBooks = throw 0;
  late final $AudiobooksTable audiobooks = throw 0;
  late final $ProfilesTable profiles = throw 0;
  Statement<T> select<T>(T table) => throw 0;
  Statement<T> delete<T>(T table) => throw 0;
}
''';

class PartialIndexInAppTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = PartialIndexLookupRule();
    newPackage('fushi_core')
      ..addFile('lib/fushi_core.dart', "export 'src/database/database.dart';\n")
      ..addFile('lib/src/database/database.dart', _database);
    super.setUp();
  }
}

class PartialIndexInCoreTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_core';

  @override
  void setUp() {
    rule = PartialIndexLookupRule();
    super.setUp();
  }
}
