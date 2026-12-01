import 'package:fushi_lints/src/ledger/backup_merge_kernel_tables.dart';
import 'package:fushi_lints/src/rules/backup_merge_kernel_tables.dart';
import 'package:test/test.dart' show expect, isEmpty, test;

import 'rule_test_base.dart';

/// 备份合并代码里的文件（规则作用域内）。
const String _engine = 'lib/src/sync/backup_merge/engine.dart';

void main() {
  defineRuleTests<BackupMergeKernelTablesTest>(
    BackupMergeKernelTablesTest.new,
    <String, RuleCase<BackupMergeKernelTablesTest>>{
      // ── SQL 字符串 ──
      'sql_adjacentLiterals_reported': (BackupMergeKernelTablesTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) =>
    db.customStatement('DELETE FROM ' 'media_links');
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, "'DELETE FROM ' 'media_links'"),
        ]);
      },
      'sql_plusConcat_reported': (BackupMergeKernelTablesTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) =>
    db.customStatement('DELETE FROM ' + 'media_' + 'links');
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, "'DELETE FROM ' + 'media_' + 'links'"),
        ]);
      },
      'sql_unknownInterpolation_reported':
          (BackupMergeKernelTablesTest t) async {
            const String src = r'''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, String t) =>
    db.customStatement('DELETE FROM ${t}_links');
''';
            await t.check(src, <ExpectedDiagnostic>[
              t.lintAt(src, r"'DELETE FROM ${t}_links'"),
            ]);
          },
      'sql_constAndFinalLocal_evaluated':
          (BackupMergeKernelTablesTest t) async {
            const String src = r'''
import 'package:fushi_core/fushi_core.dart';

const String _kind = 'tag';

Future<void> f(FushiDatabase db) {
  final String head = '${_kind}_';
  return db.customStatement('DELETE FROM $head' 'assignments');
}
''';
            await t.check(src, <ExpectedDiagnostic>[
              t.lintAt(src, r"'DELETE FROM $head' 'assignments'"),
            ]);
          },
      'sql_upperCaseQuoted_reported': (BackupMergeKernelTablesTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) =>
    db.customStatement('SELECT * FROM "MEDIA_LINKS"');
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, '\'SELECT * FROM "MEDIA_LINKS"\''),
        ]);
      },
      'sql_otherTablesAndWords_clean': (BackupMergeKernelTablesTest t) async {
        await t.check(r'''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, String x) async {
  await db.customStatement('DELETE FROM study_segments');
  await db.customStatement('SELECT * FROM media_linkset');
  await db.customStatement('SELECT ${x}s FROM ${x}');
  await db.customStatement('SELECT * FROM ${x}_tags_v2');
}
''', const <ExpectedDiagnostic>[]);
      },

      // ── drift 表对象 / Companion ──
      'tableObject_viaAlias_reported': (BackupMergeKernelTablesTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

void f(FushiDatabase db) {
  final FushiDatabase target = db;
  target.into(target.mediaLinks);
  final Object t = db.tagAssignments;
  db.into(t);
}
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'target.mediaLinks'),
          t.lintAt(src, 'db.tagAssignments'),
        ]);
      },
      'tableObject_typedLocal_reported': (BackupMergeKernelTablesTest t) async {
        const String src = r'''
import 'package:fushi_core/fushi_core.dart';

void f(FushiDatabase db) {
  final $TagAssignmentsTable t = db.tagAssignments;
  db.into(t);
}
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'db.tagAssignments'),
          t.lint(src.indexOf('into(t)') + 'into('.length, 1),
        ]);
      },
      'companion_reported': (BackupMergeKernelTablesTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Object f() => MediaLinksCompanion();
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'MediaLinksCompanion()'),
        ]);
      },

      // ── 写内核表的 DAO ──
      'dao_viaAliasAndSubclass_reported':
          (BackupMergeKernelTablesTest t) async {
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, TestDatabase sub) async {
  final FushiDatabase d2 = db;
  await d2.removeMediaLinkBetween('a');
  await sub.addTagToBook('b');
  db..addTagToBook('c');
}
''';
            await t.check(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'removeMediaLinkBetween'),
              t.lintAt(src, 'addTagToBook'),
              t.lintAt(src, 'addTagToBook', occurrence: 1),
            ]);
          },
      'dao_tearOff_reported': (BackupMergeKernelTablesTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Object f(FushiDatabase db) => db.addTagToBook;
''';
        await t.check(src, <ExpectedDiagnostic>[t.lintAt(src, 'addTagToBook')]);
      },
      'dao_readsAndOtherReceivers_clean':
          (BackupMergeKernelTablesTest t) async {
            await t.check('''
import 'package:fushi_core/fushi_core.dart';

class Other {
  Future<void> addTagToBook(String key) async {}
}

Future<void> f(FushiDatabase db, Other other) async {
  await db.allMediaLinks();
  await other.addTagToBook('x');
}
''', const <ExpectedDiagnostic>[]);
          },

      // ── 作用域 ──
      'outOfScope_clean': (BackupMergeKernelTablesTest t) async {
        final String path = t.writePackageFile('lib/src/sync/other.dart', '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  await db.customStatement('DELETE FROM media_links');
  await db.addTagToBook('x');
}
''');
        await t.assertNoDiagnosticsInFile(path);
      },
    },
  );

  test('没有豁免', () {
    expect(BackupMergeKernelTables.ledger.allowances, isEmpty);
  });
}

class BackupMergeKernelTablesTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = BackupMergeKernelTablesRule();
    newPackage('fushi_core').addFile('lib/fushi_core.dart', r'''
class Table {}

class MediaLinks extends Table {}

class $MediaLinksTable extends MediaLinks {}

class MediaLinksCompanion {}

class TagAssignments extends Table {}

class $TagAssignmentsTable extends TagAssignments {}

class FushiDatabase {
  $MediaLinksTable get mediaLinks => throw 0;
  $TagAssignmentsTable get tagAssignments => throw 0;
  void into(Object table) {}
  Future<void> customStatement(String sql) async {}
  Future<void> removeMediaLinkBetween(String key) async {}
  Future<void> addTagToBook(String key) async {}
  Future<List<int>> allMediaLinks() async => <int>[];
}

class TestDatabase extends FushiDatabase {}
''');
    super.setUp();
  }

  /// 把 [src] 写成备份合并引擎里的文件再查。
  Future<void> check(String src, List<ExpectedDiagnostic> expected) =>
      assertDiagnosticsInFile(writePackageFile(_engine, src), expected);
}
