import 'package:fushi_lints/src/ledger/source_root_via_registry.dart';
import 'package:fushi_lints/src/rules/source_root_via_registry.dart';
import 'package:test/test.dart' show expect, isEmpty, test;

import 'rule_test_base.dart';

void main() {
  defineRuleTests<SourceRootInServerTest>(SourceRootInServerTest.new, <
    String,
    RuleCase<SourceRootInServerTest>
  >{
    // BUG-5857 的原形：服务端恢复 / 布局步骤直接改来源根。
    'rawRootUpdate_reported': (SourceRootInServerTest t) async {
      const String src = r'''
const String a = 'UPDATE media_sources SET root_path = ? WHERE id = ?';
const String b = 'update "media_sources" set label = ?, transport = ?';
String c(String col) => 'UPDATE media_sources SET root_path = $col';
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, "'UPDATE media_sources SET root_path = ? WHERE id = ?'"),
        t.lintAt(
          src,
          "'update \"media_sources\" set label = ?, transport = ?'",
        ),
        t.lintAt(src, r"'UPDATE media_sources SET root_path = $col'"),
      ]);
    },
    'rawRowWrites_reported': (SourceRootInServerTest t) async {
      const String src = r'''
const String a = 'INSERT INTO media_sources (root_path) VALUES (?)';
const String b = 'INSERT OR REPLACE INTO media_sources (id) VALUES (1)';
const String c = 'REPLACE INTO media_sources (id) VALUES (1)';
const String d = 'DELETE FROM media_sources WHERE id = 1';
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, "'INSERT INTO media_sources (root_path) VALUES (?)'"),
        t.lintAt(src, "'INSERT OR REPLACE INTO media_sources (id) VALUES (1)'"),
        t.lintAt(src, "'REPLACE INTO media_sources (id) VALUES (1)'"),
        t.lintAt(src, "'DELETE FROM media_sources WHERE id = 1'"),
      ]);
    },
    'driftRootWrites_reported': (SourceRootInServerTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, MediaSourcesCompanion opaque) async {
  await db.update(db.mediaSources).write(MediaSourcesCompanion(rootPath: 'x'));
  await db.update(db.mediaSources).write(
    const MediaSourcesCompanion(transport: 'local'),
  );
  await db.update(db.mediaSources).write(opaque);
  await db.into(db.mediaSources).insert(1);
  await db.mediaSources.insertOnConflictUpdate(1);
  await db.delete(db.mediaSources).go();
  await db.batch((Batch b) {
    b.update(db.mediaSources, MediaSourcesCompanion(rootPath: 'x'));
    b.replace(db.mediaSources, 1);
  });
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(
          src,
          "db.update(db.mediaSources).write(MediaSourcesCompanion(rootPath: 'x'))",
        ),
        t.lintAt(src, '''db.update(db.mediaSources).write(
    const MediaSourcesCompanion(transport: 'local'),
  )'''),
        t.lintAt(src, 'db.update(db.mediaSources).write(opaque)'),
        t.lintAt(src, 'db.into(db.mediaSources)'),
        t.lintAt(src, 'db.mediaSources.insertOnConflictUpdate(1)'),
        t.lintAt(src, 'db.delete(db.mediaSources)'),
        t.lintAt(
          src,
          "b.update(db.mediaSources, MediaSourcesCompanion(rootPath: 'x'))",
        ),
        t.lintAt(src, 'b.replace(db.mediaSources, 1)'),
      ]);
    },
    'otherColumns_otherTables_clean': (SourceRootInServerTest t) async {
      await t.assertNoDiagnostics(r'''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  await db.update(db.mediaSources).write(MediaSourcesCompanion(label: 'x'));
  await db.mediaSources.update().write(MediaSourcesCompanion(label: 'x'));
  await db.into(db.videoMarks).insert(1);
  await db.relocateMediaSourceRoot(1, '/new');
}

const String a =
    "UPDATE media_sources SET last_scan_id = 1 WHERE transport = 'local'";
const String b = 'SELECT root_path, transport FROM media_sources';
const String c = 'INSERT INTO media_sources_x (root_path) VALUES (1)';
''');
    },
    'testDirectory_notInScope': (SourceRootInServerTest t) async {
      final String path = t.writePackageFile(
        'test/a_test.dart',
        "const String a = 'UPDATE media_sources SET root_path = ?';\n",
      );
      await t.assertNoDiagnosticsInFile(path);
    },
  });
  defineRuleTests<SourceRootInCoreTest>(
    SourceRootInCoreTest.new,
    <String, RuleCase<SourceRootInCoreTest>>{
      'primitiveFile_driftUncounted_rawSqlStillReported':
          (SourceRootInCoreTest t) async {
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  await db.into(db.mediaSources).insert(1);
  await db.update(db.mediaSources).write(MediaSourcesCompanion(rootPath: 'x'));
  await db.customStatement('UPDATE media_sources SET root_path = ?');
}
''';
            final String path = t.writePackageFile(
              'lib/src/database/database_library.part.dart',
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, "'UPDATE media_sources SET root_path = ?'"),
            ]);
          },
      'restOfCore_reported': (SourceRootInCoreTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) =>
    db.update(db.mediaSources).write(MediaSourcesCompanion(rootPath: 'x'));
''';
        final String path = t.writePackageFile('lib/src/other.dart', src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(
            src,
            "db.update(db.mediaSources).write(MediaSourcesCompanion(rootPath: 'x'))",
          ),
        ]);
      },
    },
  );

  test('写入口所在文件是唯一不计 drift 写的地方，没有豁免额度', () {
    expect(SourceRootViaRegistry.ledger.uncounted, <String, List<String>>{
      SourceRootViaRegistry.driftKind: <String>[
        SourceRootViaRegistry.primitiveFile,
      ],
    });
    expect(SourceRootViaRegistry.ledger.allowances, isEmpty);
  });
}

/// 假的 drift：与 drift 2.33 的写入 API 同构（Batch、`TableStatements` 扩展、Insert /
/// Update / DeleteStatement）。
const String _drift = r'''
abstract class Table {}
abstract class TableInfo<T extends Table, D> implements Table {}
class InsertStatement<T extends Table, D> {
  Future<int> insert(Object row) async => 0;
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
  void replace<T extends Table, D>(TableInfo<T, D> table, Object row) {}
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
  Future<void> customStatement(String sql) async {}
}
extension TableStatements<Tbl extends Table, Row> on TableInfo<Tbl, Row> {
  Future<int> insertOnConflictUpdate(Object row) async => 0;
  UpdateStatement<Tbl, Row> update() => UpdateStatement<Tbl, Row>();
}
''';

/// 假的 fushi_core：来源表与它的 companion。
const String _fushiCore = r'''
import 'package:drift/drift.dart';
export 'package:drift/drift.dart';

class MediaSourceRow {}
class VideoMark {}
class MediaSourcesCompanion {
  const MediaSourcesCompanion({this.rootPath, this.transport, this.label});
  final String? rootPath;
  final String? transport;
  final String? label;
}
class $MediaSourcesTable extends TableInfo<$MediaSourcesTable, MediaSourceRow> {}
class $VideoMarksTable extends TableInfo<$VideoMarksTable, VideoMark> {}
class FushiDatabase extends GeneratedDatabase {
  final $MediaSourcesTable mediaSources = $MediaSourcesTable();
  final $VideoMarksTable videoMarks = $VideoMarksTable();
  Future<bool> relocateMediaSourceRoot(int id, String rootPath) async => true;
}
''';

class SourceRootInServerTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_server';

  @override
  void setUp() {
    rule = SourceRootViaRegistryRule();
    newPackage('drift').addFile('lib/drift.dart', _drift);
    newPackage('fushi_core').addFile('lib/fushi_core.dart', _fushiCore);
    super.setUp();
  }
}

class SourceRootInCoreTest extends SourceRootInServerTest {
  @override
  String get packageDir => 'packages/fushi_core';
}
