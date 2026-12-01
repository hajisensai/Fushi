import 'package:fushi_lints/src/ledger/backup_merge_kernel_tables.dart';
import 'package:fushi_lints/src/ratchet.dart' show Allowance;
import 'package:fushi_lints/src/rules/backup_merge_kernel_tables.dart';
import 'package:test/test.dart' show expect, isNotEmpty, test;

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
      'dao_constructorAndRunTimeTableName_reported':
          (BackupMergeKernelTablesTest t) async {
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, String table) async {
  KernelWriter(db);
  await db.insertRow(table);
  await db.insertRow('epub_books');
}
''';
            await t.check(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'KernelWriter(db)', length: 'KernelWriter'.length),
              t.lintAt(src, 'table);', length: 'table'.length),
            ]);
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
      // 第 4 次复审的变异：名字对不上任何「写 DAO」形状、但确实写内核表（定义处带标注）的
      // 真实 DAO 名，一律报。
      'dao_markedWhateverTheName_reported':
          (BackupMergeKernelTablesTest t) async {
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  await db.confirmMediaLink(1);
  await db.removeEntryFromAllCollections('video', 'v');
  await db.adoptRemoteCollectionMembers(1);
  await db.replaceCollectionTombstonesFor('n', 'collection');
}
''';
            await t.check(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'confirmMediaLink'),
              t.lintAt(src, 'removeEntryFromAllCollections'),
              t.lintAt(src, 'adoptRemoteCollectionMembers'),
              t.lintAt(src, 'replaceCollectionTombstonesFor'),
            ]);
          },
      'dao_overrideWithoutMark_reported':
          (BackupMergeKernelTablesTest t) async {
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

class Sneaky extends FushiDatabase {
  @override
  Future<void> confirmMediaLink(int id) async {}
}

Future<void> f(Sneaky db) => db.confirmMediaLink(1);
''';
            await t.check(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'confirmMediaLink', occurrence: 1),
            ]);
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

  test('豁免只在备份合并引擎上，且每条都写了理由', () {
    for (final Allowance a in BackupMergeKernelTables.ledger.allowances) {
      expect(
        a.path,
        'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      );
      expect(a.reason, isNotEmpty);
    }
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

final class WritesSyncKernelTable {
  const WritesSyncKernelTable();
}

const WritesSyncKernelTable writesSyncKernelTable = WritesSyncKernelTable();

final class WrittenTableName {
  const WrittenTableName();
}

const WrittenTableName writtenTableName = WrittenTableName();

class KernelWriter {
  @writesSyncKernelTable
  KernelWriter(FushiDatabase db);
}

class FushiDatabase {
  Future<void> insertRow(@writtenTableName String table) async {}
  $MediaLinksTable get mediaLinks => throw 0;
  $TagAssignmentsTable get tagAssignments => throw 0;
  void into(Object table) {}
  Future<void> customStatement(String sql) async {}
  @writesSyncKernelTable
  Future<void> removeMediaLinkBetween(String key) async {}
  @writesSyncKernelTable
  Future<void> addTagToBook(String key) async {}
  @writesSyncKernelTable
  Future<void> confirmMediaLink(int id) async {}
  @writesSyncKernelTable
  Future<void> removeEntryFromAllCollections(String t, String k) async {}
  @writesSyncKernelTable
  Future<void> adoptRemoteCollectionMembers(int id) async {}
  @writesSyncKernelTable
  Future<void> replaceCollectionTombstonesFor(String n, String t) async {}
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
