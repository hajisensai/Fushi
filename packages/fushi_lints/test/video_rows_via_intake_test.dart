import 'package:fushi_lints/src/ledger/video_rows_via_intake.dart';
import 'package:fushi_lints/src/ratchet.dart' show Allowance;
import 'package:fushi_lints/src/rules/video_rows_via_intake.dart';
import 'package:test/test.dart' show expect, test;

import 'rule_test_base.dart';

void main() {
  defineRuleTests<VideoRowsInAppTest>(
    VideoRowsInAppTest.new,
    <String, RuleCase<VideoRowsInAppTest>>{
      'upsertCall_reported': (VideoRowsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) => db.upsertVideoBook(1);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'upsertVideoBook'),
        ]);
      },
      'tearOff_and_prefix_reported': (VideoRowsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart' as core;

Object f(core.FushiDatabase db) => db.upsertVideoBook;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'upsertVideoBook'),
        ]);
      },
      'subclassCall_reported': (VideoRowsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

class Db extends FushiDatabase {
  Future<void> seed() => upsertVideoBook(1);
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'upsertVideoBook'),
        ]);
      },
      'tableInsert_reported': (VideoRowsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) => db.into(db.videoBooks).insert(1);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'db.into(db.videoBooks)'),
        ]);
      },
      'rawSql_reported': (VideoRowsInAppTest t) async {
        const String src = r'''
const String a = 'INSERT OR IGNORE INTO video_books (x) VALUES (1)';
String b(String cols) => 'insert into "video_books" ($cols) SELECT 1';
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "'INSERT OR IGNORE INTO video_books (x) VALUES (1)'"),
          t.lintAt(src, r"""'insert into "video_books" ($cols) SELECT 1'"""),
        ]);
      },
      'otherTables_updates_comments_clean': (VideoRowsInAppTest t) async {
        await t.assertNoDiagnostics(r'''
import 'package:fushi_core/fushi_core.dart';

/// Unlike [FushiDatabase.upsertVideoBook], this one only updates a column.
Future<void> f(FushiDatabase db) async {
  await db.into(db.videoMarks).insert(1);
  await db.updateVideoBookTitle('x');
}

const String a = 'INSERT INTO video_books_fts (x) VALUES (1)';
const String b = 'UPDATE video_books SET title = ?';
''');
      },
      'testDirectory_notInScope': (VideoRowsInAppTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) => db.upsertVideoBook(1);
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'backupMerge_allowance_exact_clean': (VideoRowsInAppTest t) async {
        final String path = t.writePackageFile(_backupMerge, r'''
String f(String cols) => 'INSERT INTO video_books ($cols) SELECT 1';
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'backupMerge_allowance_exceeded': (VideoRowsInAppTest t) async {
        const String src = r'''
String f(String cols) => 'INSERT INTO video_books ($cols) SELECT 1';
const String g = 'INSERT INTO video_books (x) VALUES (1)';
''';
        final String path = t.writePackageFile(_backupMerge, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, r"'INSERT INTO video_books ($cols) SELECT 1'"),
          t.lintAt(src, "'INSERT INTO video_books (x) VALUES (1)'"),
        ]);
      },
      'backupMerge_allowance_unused_isStale': (VideoRowsInAppTest t) async {
        final String path = t.writePackageFile(_backupMerge, '''
void f() {}
''');
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
    },
  );
  defineRuleTests<VideoRowsInEngineTest>(
    VideoRowsInEngineTest.new,
    <String, RuleCase<VideoRowsInEngineTest>>{
      'intakeFile_uncounted_restOfEngine_reported':
          (VideoRowsInEngineTest t) async {
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) => db.upsertVideoBook(1);
''';
            final String intake = t.writePackageFile(
              'lib/media/video/video_library_intake.dart',
              src,
            );
            final String other = t.writePackageFile(
              'lib/media/video/video_book_repository.dart',
              src,
            );
            await t.assertNoDiagnosticsInFile(intake);
            await t.assertDiagnosticsInFile(other, <ExpectedDiagnostic>[
              t.lintAt(src, 'upsertVideoBook'),
            ]);
          },
      'intakeFile_tableInsert_stillReported': (VideoRowsInEngineTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) => db.into(db.videoBooks).insert(1);
''';
        final String intake = t.writePackageFile(
          'lib/media/video/video_library_intake.dart',
          src,
        );
        await t.assertDiagnosticsInFile(intake, <ExpectedDiagnostic>[
          t.lintAt(src, 'db.into(db.videoBooks)'),
        ]);
      },
    },
  );

  test('入口与写入原语就是账里登记的那两处，别处没有豁免', () {
    expect(VideoRowsViaIntake.ledger.uncounted, <String, List<String>>{
      VideoRowsViaIntake.upsertKind: <String>[VideoRowsViaIntake.intakeFile],
      VideoRowsViaIntake.tableInsertKind: <String>[
        VideoRowsViaIntake.primitiveFile,
      ],
    });
    expect(
      VideoRowsViaIntake.ledger.allowances.map((Allowance a) => a.kind),
      <String>[VideoRowsViaIntake.sqlInsertKind],
    );
  });
}

const String _backupMerge = 'lib/src/sync/backup_merge_engine.dart';

/// 假的 fushi_core：只要规则按元素 / 静态类型认得出的那几个成员。
const String _fushiCore = r'''
class $VideoBooksTable {}
class $VideoMarksTable {}
class InsertStatement {
  Future<void> insert(Object row) async {}
}
class FushiDatabase {
  final $VideoBooksTable videoBooks = $VideoBooksTable();
  final $VideoMarksTable videoMarks = $VideoMarksTable();
  InsertStatement into(Object table) => InsertStatement();
  Future<void> upsertVideoBook(Object row) async {}
  Future<void> updateVideoBookTitle(String title) async {}
}
''';

class VideoRowsInAppTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = VideoRowsViaIntakeRule();
    newPackage('fushi_core').addFile('lib/fushi_core.dart', _fushiCore);
    super.setUp();
  }
}

class VideoRowsInEngineTest extends VideoRowsInAppTest {
  @override
  String get packageDir => 'packages/fushi_engine';
}
