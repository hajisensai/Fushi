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
      'batchUpsertCall_reported': (VideoRowsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) => db.upsertVideoBooks(1);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'upsertVideoBooks'),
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
      // 复审变异 1：Batch 插入不经 `into`。
      'batchInsert_reported': (VideoRowsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

void f(FushiDatabase db, Batch b) => b.insert(db.videoBooks, 1);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'b.insert(db.videoBooks, 1)'),
        ]);
      },
      // 复审变异 2：TableInfo 扩展上的插入。
      'tableExtensionUpsert_reported': (VideoRowsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<int> f(FushiDatabase db) => db.videoBooks.insertOnConflictUpdate(1);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'db.videoBooks.insertOnConflictUpdate(1)'),
        ]);
      },
      // 复审变异 3：级联与扩展显式覆盖（表在覆盖的实参里，不在调用的实参里）。
      'cascadeAndExtensionOverride_reported': (VideoRowsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  db.videoBooks..insertOne(1);
  await TableStatements(db.videoBooks).insertOne(1);
  await TableStatements(db.videoMarks).insertOne(1);
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, '..insertOne(1)'),
          t.lintAt(src, 'TableStatements(db.videoBooks).insertOne(1)'),
        ]);
      },
      'batchFamily_reported': (VideoRowsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) => db.batch((Batch b) {
  b..insertAll(db.videoBooks, <Object>[1]);
  b.insertAllOnConflictUpdate(db.videoBooks, <Object>[1]);
  b.replace(db.videoBooks, 1);
  b.replaceAll(db.videoBooks, <Object>[1]);
});
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, '..insertAll(db.videoBooks, <Object>[1])'),
          t.lintAt(
            src,
            'b.insertAllOnConflictUpdate(db.videoBooks, <Object>[1])',
          ),
          t.lintAt(src, 'b.replace(db.videoBooks, 1)'),
          t.lintAt(src, 'b.replaceAll(db.videoBooks, <Object>[1])'),
        ]);
      },
      'tableExtensionFamily_reported': (VideoRowsInAppTest t) async {
        const String src = r'''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  final $VideoBooksTable v = db.videoBooks;
  await v.insert().insert(1);
  await v.insertOne(1);
  await v.insertReturning(1);
  await v.insertReturningOrNull(1);
  await v.insertAll(<Object>[1]);
  await v.replaceOne(1);
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'v.insert()'),
          t.lintAt(src, 'v.insertOne(1)'),
          t.lintAt(src, 'v.insertReturning(1)'),
          t.lintAt(src, 'v.insertReturningOrNull(1)'),
          t.lintAt(src, 'v.insertAll(<Object>[1])'),
          t.lintAt(src, 'v.replaceOne(1)'),
        ]);
      },
      'updateReplace_and_upcastTable_reported': (VideoRowsInAppTest t) async {
        const String src = r'''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, Batch b) async {
  await db.update(db.videoBooks).replace(1);
  final TableInfo<$VideoBooksTable, VideoBook> table = db.videoBooks;
  b.insert(table, 1);
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'db.update(db.videoBooks).replace(1)'),
          t.lintAt(src, 'b.insert(table, 1)'),
        ]);
      },
      'subclassTable_reported': (VideoRowsInAppTest t) async {
        const String src = r'''
import 'package:fushi_core/fushi_core.dart';

class Aliased extends $VideoBooksTable {}

Future<int> f(FushiDatabase db) => db.into(Aliased()).insert(1);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'db.into(Aliased())'),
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
  await db.update(db.videoBooks).write(1);
  await db.delete(db.videoBooks).go();
  await db.videoBooks.update().write(1);
  await db.videoBooks.deleteWhere(1);
  await db.videoMarks.insertOnConflictUpdate(1);
  await db.batch((Batch b) {
    b.insert(db.videoMarks, 1);
    b.replace(db.videoMarks, 1);
    b.update(db.videoBooks, 1);
    b.deleteWhere(db.videoBooks, 1);
  });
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
      // 来源扫描（app 与服务端共用的引擎扫描器，E1）的视频落库同样只经入库入口：
      // 扫描器里直接写视频行照报，不因扫描器搬进引擎而漏出规则范围。
      'libraryScanner_directWrites_reported': (VideoRowsInEngineTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  await db.upsertVideoBook(1);
  await db.into(db.videoBooks).insert(1);
}
''';
        final String scanner = t.writePackageFile(
          'lib/media/library_scan/source_library_scanner.dart',
          src,
        );
        await t.assertDiagnosticsInFile(scanner, <ExpectedDiagnostic>[
          t.lintAt(src, 'upsertVideoBook'),
          t.lintAt(src, 'db.into(db.videoBooks)'),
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

const String _backupMerge =
    'lib/src/sync/backup_merge/backup_merge_engine.dart';

/// 假的 drift：只要规则按已解析元素 / 静态类型认得出的写入 API 形状（与 drift 2.33
/// 的签名同构：Batch、`TableStatements` 扩展、Insert / UpdateStatement）。
const String _drift = r'''
abstract class Table {}
abstract class TableInfo<T extends Table, D> implements Table {}
class InsertStatement<T extends Table, D> {
  Future<int> insert(Object row) async => 0;
  Future<int> insertOnConflictUpdate(Object row) async => 0;
}
class UpdateStatement<T extends Table, D> {
  Future<bool> replace(Object row) async => true;
  Future<int> write(Object row) async => 0;
}
class DeleteStatement<T extends Table, D> {
  Future<int> go() async => 0;
}
class Batch {
  void insert<T extends Table, D>(TableInfo<T, D> table, Object row) {}
  void insertAll<T extends Table, D>(TableInfo<T, D> table, Iterable<Object> rows) {}
  void insertAllOnConflictUpdate<T extends Table, D>(
    TableInfo<T, D> table,
    Iterable<Object> rows,
  ) {}
  void replace<T extends Table, D>(TableInfo<T, D> table, Object row) {}
  void replaceAll<T extends Table, D>(TableInfo<T, D> table, List<Object> rows) {}
  void update<T extends Table, D>(TableInfo<T, D> table, Object row) {}
  void deleteWhere<T extends Table, D>(TableInfo<T, D> table, Object filter) {}
}
abstract class GeneratedDatabase {
  InsertStatement<T, D> into<T extends Table, D>(TableInfo<T, D> table) =>
      InsertStatement<T, D>();
  UpdateStatement<T, D> update<T extends Table, D>(TableInfo<T, D> table) =>
      UpdateStatement<T, D>();
  DeleteStatement<T, D> delete<T extends Table, D>(TableInfo<T, D> table) =>
      DeleteStatement<T, D>();
  Future<void> batch(void Function(Batch b) run) async => run(Batch());
}
extension TableStatements<Tbl extends Table, Row> on TableInfo<Tbl, Row> {
  InsertStatement<Tbl, Row> insert() => InsertStatement<Tbl, Row>();
  Future<int> insertOne(Object row) async => 0;
  Future<int> insertOnConflictUpdate(Object row) async => 0;
  Future<Row> insertReturning(Object row) async => throw 0;
  Future<Row?> insertReturningOrNull(Object row) async => null;
  Future<void> insertAll(Iterable<Object> rows) async {}
  UpdateStatement<Tbl, Row> update() => UpdateStatement<Tbl, Row>();
  Future<void> replaceOne(Object row) async {}
  Future<int> deleteWhere(Object filter) async => 0;
}
''';

/// 假的 fushi_core：生成的表类型继承 drift `TableInfo`，数据库继承 `GeneratedDatabase`。
const String _fushiCore = r'''
import 'package:drift/drift.dart';
export 'package:drift/drift.dart';

class VideoBook {}
class VideoMark {}
class $VideoBooksTable extends TableInfo<$VideoBooksTable, VideoBook> {}
class $VideoMarksTable extends TableInfo<$VideoMarksTable, VideoMark> {}
class FushiDatabase extends GeneratedDatabase {
  final $VideoBooksTable videoBooks = $VideoBooksTable();
  final $VideoMarksTable videoMarks = $VideoMarksTable();
  Future<void> upsertVideoBook(Object row) async {}
  Future<void> upsertVideoBooks(Object rows) async {}
  Future<void> updateVideoBookTitle(String title) async {}
}
''';

class VideoRowsInAppTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = VideoRowsViaIntakeRule();
    newPackage('drift').addFile('lib/drift.dart', _drift);
    newPackage('fushi_core').addFile('lib/fushi_core.dart', _fushiCore);
    super.setUp();
  }
}

class VideoRowsInEngineTest extends VideoRowsInAppTest {
  @override
  String get packageDir => 'packages/fushi_engine';
}
