import 'package:fushi_lints/src/ledger/backup_merge_kernel_tables.dart';
import 'package:fushi_lints/src/ledger/sync_kernel_write_marked.dart';
import 'package:fushi_lints/src/rules/sync_kernel_write_marked.dart';
import 'package:fushi_lints/src/ratchet.dart';
import 'package:test/test.dart' show expect, isNotEmpty, test;

import 'rule_test_base.dart';

/// fushi_core 数据库目录里的文件（规则作用域内）。
const String _dao = 'lib/src/database/dao.dart';

const String _head = r'''
import 'package:fushi_core/fushi_core.dart';

''';

void main() {
  defineRuleTests<SyncKernelWriteMarkedTest>(SyncKernelWriteMarkedTest.new, <
    String,
    RuleCase<SyncKernelWriteMarkedTest>
  >{
    'driftWrite_unmarked_reported': (SyncKernelWriteMarkedTest t) async {
      const String src = '''${_head}class Dao extends Db {
  Future<void> confirm() => into(mediaLinks).go();
}
''';
      await t.check(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'mediaLinks).go', length: 'mediaLinks'.length),
      ]);
    },
    'companion_unmarked_reported': (SyncKernelWriteMarkedTest t) async {
      const String src = '''${_head}Object build() => MediaLinksCompanion();
''';
      await t.check(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'MediaLinksCompanion()'),
      ]);
    },
    'sql_unmarked_reported': (SyncKernelWriteMarkedTest t) async {
      const String src = '''${_head}Future<void> purge(Db db) =>
    db.customStatement('DELETE FROM ' 'media_links WHERE x');
''';
      await t.check(src, <ExpectedDiagnostic>[
        t.lintAt(src, "'DELETE FROM ' 'media_links WHERE x'"),
      ]);
    },
    'transitive_unmarked_reported': (SyncKernelWriteMarkedTest t) async {
      const String src = '''${_head}class Dao extends Db {
  @writesSyncKernelTable
  Future<void> write() => into(mediaLinks).go();

  Future<void> wrapper() async {
    await transaction(() async => write());
  }
}
''';
      await t.check(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'write());', length: 'write'.length),
      ]);
    },
    'marked_writesAndReads_clean': (SyncKernelWriteMarkedTest t) async {
      await t.check('''${_head}class Dao extends Db {
  @writesSyncKernelTable
  Future<void> write() => into(mediaLinks).go();

  @writesSyncKernelTable
  Future<void> batchWrite() => batch((b) => b.insert(tagAssignments, 1));

  @writesSyncKernelTable
  Future<void> viaSql() => customStatement('UPDATE tag_assignments SET a = 1');

  Future<List<int>> read() => select(mediaLinks).get();

  Future<List<int>> readJoin() =>
      select(tagAssignments).join(<Object>[innerJoin(mediaLinks, true)]).get();

  Future<void> readCustom() => customSelect(
    'SELECT * FROM media_links',
    readsFrom: <Object>{mediaLinks},
  );

  Future<void> readColumns() async {
    final t = mediaLinks;
    select(t).where(t.id);
  }

  Object readRow(Row row) => row.readTable(mediaLinks);

  Object watch() => tableUpdates(
    TableUpdateQuery.onAllTables(<Object>[mediaLinks, tagAssignments]),
  );
}
''', const <ExpectedDiagnostic>[]);
    },
    'marked_withoutWrite_reported': (SyncKernelWriteMarkedTest t) async {
      const String src = '''${_head}class Dao extends Db {
  @writesSyncKernelTable
  Future<List<int>> read() => select(mediaLinks).get();
}
''';
      await t.check(src, <ExpectedDiagnostic>[
        t.lintAt(src, '@writesSyncKernelTable'),
      ]);
    },
    'tableObjectHandedToHelper_unmarked_reported':
        (SyncKernelWriteMarkedTest t) async {
          const String src = '''${_head}class Dao extends Db {
  Future<void> helper(Object table) async {}
  Future<void> f() => helper(mediaLinks);
}
''';
          await t.check(src, <ExpectedDiagnostic>[
            t.lintAt(src, 'mediaLinks);', length: 'mediaLinks'.length),
          ]);
        },
    // 第 5 次复审的三个绕过探针：表名经形参交给通用写入 helper、字段初始化式里的闭包、
    // 构造函数体。
    'probe_tableNameViaParameter_callerReported':
        (SyncKernelWriteMarkedTest t) async {
          const String src = '''${_head}class Dao extends Db {
  Future<void> _insertRow(@writtenTableName String table) =>
      customStatement('INSERT OR IGNORE INTO "\$table" (a) VALUES (1)');

  Future<void> restore() => _insertRow('media_links');
}
''';
          await t.check(src, <ExpectedDiagnostic>[
            t.lintAt(src, "'media_links'"),
          ]);
        },
    'probe_fieldInitializerClosure_reported':
        (SyncKernelWriteMarkedTest t) async {
          const String src = '''${_head}class Dao extends Db {
  late final Future<void> Function() purge = () => into(mediaLinks).go();
}
''';
          await t.check(src, <ExpectedDiagnostic>[
            t.lintAt(src, 'mediaLinks).go', length: 'mediaLinks'.length),
          ]);
        },
    'probe_constructorBody_reported': (SyncKernelWriteMarkedTest t) async {
      const String src = '''${_head}class Writer {
  Writer(Db db) {
    db.into(db.mediaLinks).go();
  }
}
''';
      await t.check(src, <ExpectedDiagnostic>[t.lintAt(src, 'db.mediaLinks')]);
    },
    'markedFieldAndConstructor_propagate': (SyncKernelWriteMarkedTest t) async {
      const String src = '''${_head}class Writer {
  @writesSyncKernelTable
  Writer(Db db) : _done = db.into(db.mediaLinks).go();

  final Future<void> _done;
}

class Dao extends Db {
  @writesSyncKernelTable
  late final Future<void> Function() purge = () => into(mediaLinks).go();

  Future<void> run() => purge();

  Object make() => Writer(this);
}
''';
      await t.check(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'purge();', length: 'purge'.length),
        t.lintAt(src, 'Writer(this)', length: 'Writer'.length),
      ]);
    },
    'topLevelInitializer_reported': (SyncKernelWriteMarkedTest t) async {
      const String src = '''${_head}final Future<void> Function(Db) purgeAll =
    (Db db) => db.into(db.mediaLinks).go();
''';
      await t.check(src, <ExpectedDiagnostic>[t.lintAt(src, 'db.mediaLinks')]);
    },
    'dynamicTable_unmarkedHelper_reported':
        (SyncKernelWriteMarkedTest t) async {
          const String src = '''${_head}class Dao extends Db {
  Future<void> put(String table) => customStatement('DELETE FROM \$table');
}
''';
          await t.check(src, <ExpectedDiagnostic>[
            t.lintAt(src, "'DELETE FROM \$table'"),
          ]);
        },
    'dynamicTable_runTimeNameToHelper_reported':
        (SyncKernelWriteMarkedTest t) async {
          const String src = '''${_head}class Dao extends Db {
  Future<void> _insertRow(@writtenTableName String table) =>
      customStatement('INSERT INTO "\$table" (a) VALUES (1)');

  Future<void> replay(Map<String, Object?> m) => _insertRow(m['t'] as String);
}
''';
          await t.check(src, <ExpectedDiagnostic>[
            t.lintAt(src, "m['t'] as String"),
          ]);
        },
    'dynamicTable_forwardedOrMarked_clean':
        (SyncKernelWriteMarkedTest t) async {
          await t.check('''${_head}class Dao extends Db {
  Future<void> _insertRow(@writtenTableName String table) =>
      customStatement('INSERT INTO "\$table" (a) VALUES (1)');

  Future<void> _guarded({@writtenTableName required String table}) =>
      _insertRow(table);

  Future<void> epub() => _guarded(table: 'epub_books');

  @writesSyncKernelTable
  Future<void> replay(Map<String, Object?> m) => _insertRow(m['t'] as String);

  Future<void> otherDynamic(String c) =>
      customStatement('UPDATE epub_books SET \$c = 1');
}
''', const <ExpectedDiagnostic>[]);
        },
    'unneededTableNameMark_reported': (SyncKernelWriteMarkedTest t) async {
      const String src = '''${_head}class Dao extends Db {
  Future<void> f(@writtenTableName String table) =>
      customSelect('SELECT * FROM \$table');
}
''';
      await t.check(src, <ExpectedDiagnostic>[
        t.lintAt(src, '@writtenTableName'),
      ]);
    },
    'tableToKernelTypedCoreParameter_clean':
        (SyncKernelWriteMarkedTest t) async {
          await t.check('''${_head}class Dao extends Db {
  Object _idOf(\$MediaLinksTable t) => t.id;

  Object byId() => _idOf(mediaLinks);
}
''', const <ExpectedDiagnostic>[]);
        },
    'otherTables_clean': (SyncKernelWriteMarkedTest t) async {
      await t.check('''${_head}class Dao extends Db {
  Future<void> f() => into(epubBooks).go();
  Future<void> g() => customStatement('DELETE FROM epub_books');
}
''', const <ExpectedDiagnostic>[]);
    },
    'abstract_clean': (SyncKernelWriteMarkedTest t) async {
      await t.check('''${_head}abstract class Store {
  @writesSyncKernelTable
  Future<void> write();
}
''', const <ExpectedDiagnostic>[]);
    },
    // 第 6 次复审：没说是哪张表的 drift 表对象交给写入口、dynamic 接收者调到带标注成员。
    'unnamedDriftTable_toWriteEntry_reported':
        (SyncKernelWriteMarkedTest t) async {
          const String src = '''${_head}import 'package:drift/drift.dart';

Future<void> purge(Db db) async {
  final TableInfo<Object, dynamic> t = db.allTables.firstWhere((x) => true);
  await db.delete(t).go();
}
''';
          await t.check(src, <ExpectedDiagnostic>[
            t.lintAt(src, 't).go', length: 1),
          ]);
        },
    'unnamedDriftTable_narrowedOrForwarded_clean':
        (SyncKernelWriteMarkedTest t) async {
          await t.check('''${_head}import 'package:drift/drift.dart';

Future<void> create(Db db) async {
  for (final TableInfo<Object, Object?> t in <TableInfo<Object, Object?>>[
    db.epubBooks,
  ]) {
    await db.delete(t).go();
  }
}

Future<void> wipe(Db db, @writtenTableName TableInfo<Object, Object?> t) =>
    db.delete(t).go();

Future<void> wipeBooks(Db db) => wipe(db, db.epubBooks);

int count(Db db) =>
    db.allTables.where((TableInfo<Object, Object?> t) => true).length;
''', const <ExpectedDiagnostic>[]);
        },
    'unnamedDriftTable_toTableNameParameter_reported':
        (SyncKernelWriteMarkedTest t) async {
          const String src = '''${_head}import 'package:drift/drift.dart';

Future<void> wipe(Db db, @writtenTableName TableInfo<Object, Object?> t) =>
    db.delete(t).go();

Future<void> wipeAny(Db db) => wipe(db, db.allTables.first);

@writesSyncKernelTable
Future<void> wipeLinks(Db db) => wipe(db, db.mediaLinks);
''';
          await t.check(src, <ExpectedDiagnostic>[
            t.lintAt(src, 'db.allTables.first'),
          ]);
        },
    // 表名来自 for-in 遍历的字符串常量清单：逐个取值判。
    'loopOverConstTableList_expanded': (SyncKernelWriteMarkedTest t) async {
      const String src =
          '''${_head}const List<String> _plain = <String>['epub_books', 'srt_books'];
const List<String> _withKernel = <String>['epub_books', 'media_links'];

class Dao extends Db {
  Future<void> plain() async {
    for (final String t in _plain) {
      await customStatement('DELETE FROM \$t');
    }
    for (final String t in <String>['a_table', 'b_table']) {
      await customStatement('DELETE FROM \$t');
    }
  }

  Future<void> kernel() async {
    for (final String t in _withKernel) {
      await customStatement('DELETE FROM \$t');
    }
  }
}
''';
      await t.check(src, <ExpectedDiagnostic>[
        t.lintAt(src, "'DELETE FROM \$t'", occurrence: 2),
      ]);
    },
    'loopOverConstTableList_toTableNameParameter': (SyncKernelWriteMarkedTest t) async {
      const String src =
          '''${_head}const List<String> _plain = <String>['epub_books', 'srt_books'];
const List<String> _withKernel = <String>['epub_books', 'media_links'];

class Dao extends Db {
  Future<void> _wipe(@writtenTableName String table) =>
      customStatement('DELETE FROM \$table');

  Future<void> plain() async {
    for (final String t in _plain) {
      await _wipe(t);
    }
  }

  Future<void> kernel() async {
    for (final String t in _withKernel) {
      await _wipe(t);
    }
  }
}
''';
      await t.check(src, <ExpectedDiagnostic>[
        t.lintAt(src, 't);', occurrence: 1, length: 1),
      ]);
    },
    // 数据源表清单（缓存失效监听用）：元素类型是只读结果集接口，写入口收不了。
    'readOnlyResultSetList_clean': (SyncKernelWriteMarkedTest t) async {
      await t.check('''${_head}import 'package:drift/drift.dart';

List<ResultSetImplementation<Object, Object?>> sources(Db db) =>
    <ResultSetImplementation<Object, Object?>>[db.mediaLinks, db.epubBooks];
''', const <ExpectedDiagnostic>[]);
    },
    'tableInfoList_reported': (SyncKernelWriteMarkedTest t) async {
      const String src = '''${_head}import 'package:drift/drift.dart';

List<TableInfo<Object, Object?>> targets(Db db) =>
    <TableInfo<Object, Object?>>[db.mediaLinks];
''';
      await t.check(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'db.mediaLinks]'.substring(0, 13)),
      ]);
    },
    'dynamicReceiver_markedName_reported': (SyncKernelWriteMarkedTest t) async {
      const String src =
          '''${_head}Future<void> f(dynamic db) => db.addToCollection();

Future<void> g(dynamic db) => db.getCollectionItems();

Db? none() => null;
''';
      await t.check(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'db.addToCollection()'),
      ]);
    },
    'outOfScope_clean': (SyncKernelWriteMarkedTest t) async {
      final String path = t.writePackageFile('tool/x.dart', '''${_head}
Future<void> f(Db db) => db.into(db.mediaLinks).go();
''');
      await t.assertNoDiagnosticsInFile(path);
    },
  });

  // 第 6 次复审：fushi_engine / 应用里包一层再写内核表的函数同样要带标注（以前作用域只有
  // fushi_core，备份合并调这种包装就绕过了 fushi_backup_merge_kernel_tables）。
  defineRuleTests<SyncKernelWriteMarkedEngineTest>(
    SyncKernelWriteMarkedEngineTest.new,
    <String, RuleCase<SyncKernelWriteMarkedEngineTest>>{
      'engineWrapper_unmarked_reported':
          (SyncKernelWriteMarkedEngineTest t) async {
            const String src = '''${_head}class BookSeriesGrouper {
  BookSeriesGrouper(this._db);
  final Db _db;

  Future<void> groupAll() => _db.addToCollection();
}
''';
            await t.checkIn(
              'lib/media/collections/grouper.dart',
              src,
              <ExpectedDiagnostic>[
                t.lintAt(src, 'addToCollection();', length: 15),
              ],
            );
          },
      'markedWrappers_clean': (SyncKernelWriteMarkedEngineTest t) async {
        await t.checkIn(
          'lib/sync/landing.dart',
          '''${_head}@writesSyncKernelTable
Future<int> applyCollectionLocalChanges(Db db) async {
  await db.addToCollection();
  return 1;
}

Future<List<int>> loadManifest(Db db) => db.getCollectionItems();
''',
          const <ExpectedDiagnostic>[],
        );
      },
    },
  );
  defineRuleTests<SyncKernelWriteMarkedAppTest>(
    SyncKernelWriteMarkedAppTest.new,
    <String, RuleCase<SyncKernelWriteMarkedAppTest>>{
      'appHelper_unmarked_reported': (SyncKernelWriteMarkedAppTest t) async {
        const String src = '''${_head}Future<void> helper(Db db) async {
  await db.customStatement('DELETE FROM media_links');
  await db.addToCollection();
}
''';
        await t.checkIn(
          'lib/src/sync/mut_helper2.dart',
          src,
          <ExpectedDiagnostic>[t.lintAt(src, "'DELETE FROM media_links'")],
        );
      },
    },
  );

  test('作用域与 BackupMergeKernelTables.markedPackages 一一对应', () {
    final List<String> fromPackages = <String>[
      for (final String uri in BackupMergeKernelTables.markedPackages)
        uri == 'package:fushi/'
            ? 'fushi/lib/'
            : 'packages/${uri.substring('package:'.length, uri.length - 1)}/lib/',
    ];
    expect(SyncKernelWriteMarks.ledger.scope, fromPackages);
  });

  test('只豁免动态表名写入（写内核表的声明没有豁免），且每条都写了理由', () {
    for (final Allowance a in SyncKernelWriteMarks.ledger.allowances) {
      expect(a.kind, SyncKernelWriteMarks.dynamicKind);
      expect(a.reason, isNotEmpty);
    }
  });
}

class SyncKernelWriteMarkedTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_core';

  @override
  void setUp() {
    rule = SyncKernelWriteMarkedRule();
    newPackage('drift').addFile('lib/drift.dart', _driftStub);
    newPackage('fushi_core').addFile('lib/fushi_core.dart', _coreStub);
    super.setUp();
  }

  /// 把 [src] 写成 fushi_core 数据库目录里的文件再查。
  Future<void> check(String src, List<ExpectedDiagnostic> expected) =>
      assertDiagnosticsInFile(writePackageFile(_dao, src), expected);
}

/// fushi_core 之外、能拿到 `FushiDatabase` 的包里的文件。
abstract class SyncKernelWriteMarkedOutsideCoreTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = SyncKernelWriteMarkedRule();
    newPackage('drift').addFile('lib/drift.dart', _driftStub);
    newPackage('fushi_core').addFile('lib/fushi_core.dart', _coreStub);
    super.setUp();
  }

  /// 把 [src] 写成本包内 [inPackage] 的文件再查。
  Future<void> checkIn(
    String inPackage,
    String src,
    List<ExpectedDiagnostic> expected,
  ) => assertDiagnosticsInFile(writePackageFile(inPackage, src), expected);
}

class SyncKernelWriteMarkedEngineTest
    extends SyncKernelWriteMarkedOutsideCoreTest {
  @override
  String get packageDir => 'packages/fushi_engine';
}

class SyncKernelWriteMarkedAppTest
    extends SyncKernelWriteMarkedOutsideCoreTest {
  @override
  String get packageDir => 'fushi';
}

const String _driftStub = '''
abstract class ResultSetImplementation<T, D> {}

abstract class TableInfo<T, D> implements ResultSetImplementation<T, D> {}
''';

const String _coreStub = r'''
import 'package:drift/drift.dart';

final class WritesSyncKernelTable {
  const WritesSyncKernelTable();
}

const WritesSyncKernelTable writesSyncKernelTable = WritesSyncKernelTable();

final class WrittenTableName {
  const WrittenTableName();
}

const WrittenTableName writtenTableName = WrittenTableName();

class Table {}

class MediaLinks extends Table {
  int get id => 0;
}

class $MediaLinksTable extends MediaLinks
    implements TableInfo<Object, Object?> {}

class MediaLinksCompanion {}

class TagAssignments extends Table {}

class $TagAssignmentsTable extends TagAssignments {}

class EpubBooks extends Table {}

class $EpubBooksTable extends EpubBooks implements TableInfo<Object, Object?> {}

class Query {
  Query where(Object filter) => this;
  Query join(List<Object> joins) => this;
  Future<List<int>> get() async => <int>[];
  Future<void> go() async {}
}

class Row {
  Object readTable(Object table) => 0;
}

class TableUpdateQuery {
  const TableUpdateQuery();
  factory TableUpdateQuery.onAllTables(List<Object> tables) =>
      const TableUpdateQuery();
}

class Batch {
  void insert(Object table, Object row) {}
}

class Db {
  List<TableInfo<Object, Object?>> get allTables => throw 0;
  Query delete(Object table) => Query();
  @writesSyncKernelTable
  Future<void> addToCollection() async {}
  Future<List<int>> getCollectionItems() async => <int>[];
  $MediaLinksTable get mediaLinks => throw 0;
  $TagAssignmentsTable get tagAssignments => throw 0;
  $EpubBooksTable get epubBooks => throw 0;
  Query into(Object table) => Query();
  Query select(Object table) => Query();
  Object innerJoin(Object table, Object on) => 0;
  Future<void> batch(void Function(Batch) body) async {}
  Future<void> customStatement(String sql) async {}
  Future<void> customSelect(String sql, {Set<Object>? readsFrom}) async {}
  Future<T> transaction<T>(Future<T> Function() body) => body();
  Object tableUpdates(TableUpdateQuery query) => 0;
}
''';
