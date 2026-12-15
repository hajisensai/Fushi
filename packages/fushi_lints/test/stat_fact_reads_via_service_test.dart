import 'package:fushi_lints/src/ledger/stat_fact_reads_via_service.dart';
import 'package:fushi_lints/src/ratchet.dart' show Allowance;
import 'package:fushi_lints/src/rules/stat_fact_reads_via_service.dart';
import 'package:test/test.dart' show expect, isFalse, isTrue, test;

import 'rule_test_base.dart';

void main() {
  defineRuleTests<StatFactReadsInAppTest>(
    StatFactReadsInAppTest.new,
    <String, RuleCase<StatFactReadsInAppTest>>{
      'call_reported': (StatFactReadsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/src/database/database.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllReadingStatistics();
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'getAllReadingStatistics'),
        ]);
      },
      'mixinMember_viaPublicLibrary_reported':
          (StatFactReadsInAppTest t) async {
            // part 里的 mixin 方法、经导出它的公开库引用，照样认。
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getStudySegments(profileId: 1);
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'getStudySegments'),
            ]);
          },
      'tearOff_and_subclass_reported': (StatFactReadsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

class Mine extends FushiDatabase {}

Future<List<int>> Function() g(Mine db) => db.getAllMiningStatistics;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'getAllMiningStatistics'),
        ]);
      },
      'sameName_elsewhere_and_docComment_clean':
          (StatFactReadsInAppTest t) async {
            await t.assertNoDiagnostics('''
import 'package:fushi_core/fushi_core.dart';

class Other {
  Future<List<int>> getAllReadingStatistics() async => <int>[];
}

/// Unlike [FushiDatabase.getAllReadingStatistics], this is cached.
Future<List<int>> f(Other o) => o.getAllReadingStatistics();
''');
          },
      'statsModule_uncounted': (StatFactReadsInAppTest t) async {
        final String path = t.writePackageFile('lib/src/stats/goals.dart', '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllMiningStatistics();
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'testDirectory_notInScope': (StatFactReadsInAppTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllReadingStatistics();
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_exactCount_clean': (StatFactReadsInAppTest t) async {
        final String path = t.writePackageFile(_compareDialog, '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllReadingStatistics();
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_isPerMethod_and_overCount_reported':
          (StatFactReadsInAppTest t) async {
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllReadingStatistics();
Future<List<int>> g(FushiDatabase db) => db.getAllReadingStatistics();
Future<List<int>> h(FushiDatabase db) => db.getAllVideoHourlyLogs();
''';
            final String path = t.writePackageFile(_compareDialog, src);
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, 'getAllReadingStatistics'),
              t.lintAt(src, 'getAllReadingStatistics', occurrence: 1),
              t.lintAt(src, 'getAllVideoHourlyLogs'),
            ]);
          },
      'extensionAndTopLevelRead_reported': (StatFactReadsInAppTest t) async {
        // 数据库目录里的扩展方法、别的库里的顶层函数，同名就是同一类读取。
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getRecentActivityEvents();
Future<List<int>> g(FushiDatabase db) => getGalgamePlayTotals(db);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'getRecentActivityEvents'),
          t.lintAt(src, 'getGalgamePlayTotals'),
        ]);
      },
      'tableAccessor_reported': (StatFactReadsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Object f(FushiDatabase db) => db.select(db.studySegments);
Object g(FushiDatabase db) => db..select(db..studySegments);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'studySegments'),
          t.lintAt(src, 'studySegments', occurrence: 1),
        ]);
      },
      'sqlText_onePerTablePerString': (StatFactReadsInAppTest t) async {
        // 相邻拼接、插值、`+` 拼接都按最外层整串算；一串里两张表各算一处；拆开写的
        // 表名照样认（括号不改拼接结果）。
        const String adjacent =
            "'SELECT * FROM study_segments s '\n"
            "      'JOIN galgame_sessions g ON 1'";
        const String interpolated = r"'SELECT * FROM $alias.study_segments'";
        const String split = "'FROM study_' 'segments'";
        const String plus = "'FROM study_' + ('segm' + 'ents') + ' s'";
        const String src =
            '''
import 'package:fushi_core/fushi_core.dart';

const String alias = 'src';
Object f(FushiDatabase db) => db.customSelect(
      $adjacent,
    );
Object g(FushiDatabase db) => db.customSelect($interpolated);
Object h(FushiDatabase db) => db.customSelect($split);
Object i(FushiDatabase db) => db.customSelect($plus);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, adjacent),
          t.lintAt(src, adjacent),
          t.lintAt(src, interpolated),
          t.lintAt(src, split),
          t.lintAt(src, plus),
        ]);
      },
      'plusConcat_nonLiteralOperand_breaksText':
          (StatFactReadsInAppTest t) async {
            // `+` 的非字面量操作数值不可知，两侧不拼成表名；数值加法不算字符串。
            await t.assertNoDiagnostics('''
String f(String x) => 'FROM study_' + x + 'segments';
int g(int a) => a + 1;
''');
          },
      'constObject_countsAtUse': (StatFactReadsInAppTest t) async {
        // 表名登记在枚举值 / const 对象的字段里、再经插值拼 SQL：登记处（哪怕设成
        // 不计数）挡不住，引用常量的地方按表计；对象列表同样。一次调用里引用两次
        // 同一常量只算一处。
        t.writePackageFile('lib/src/registry.dart', '''
enum Table {
  hourly('reading_hourly_logs'),
  plain('epub_books');

  const Table(this.sql);
  final String sql;
}

class Entry {
  const Entry(this.table);
  final Table table;
}

const Entry wrapped = Entry(Table.hourly);
const List<Table> all = Table.values;
''');
        const String src = r'''
import 'package:test/src/registry.dart';

void run(Object Function(Table t, String sql) write) {
  write(Table.hourly, 'UPDATE ${Table.hourly.sql} SET x = 1');
  write(Table.plain, 'DELETE FROM epub_books');
}

Object f() => <Object>[wrapped, all];
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'hourly,', length: 'hourly'.length),
          t.lintAt(src, 'wrapped,', length: 'wrapped'.length),
          t.lintAt(src, 'all]', length: 'all'.length),
        ]);
      },
      'constObject_sameCall_once': (StatFactReadsInAppTest t) async {
        // 同一次调用的字面量已经点出这张表：那条语句只算字面量那一处。
        t.writePackageFile('lib/src/registry.dart', '''
enum Table {
  stats('reading_statistics');

  const Table(this.sql);
  final String sql;
}
''');
        const String src = '''
import 'package:test/src/registry.dart';

void run(Object Function(Table t, String sql) write) {
  write(Table.stats, 'INSERT INTO reading_statistics VALUES (1)');
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "'INSERT INTO reading_statistics VALUES (1)'"),
        ]);
      },
      'constString_atDefinition': (StatFactReadsInAppTest t) async {
        // 裸字符串常量（及字符串列表）的字面量在定义处已计；引用它不另算。
        const String src = '''
const String prefKey = 'favorite_sentences';
const List<String> tables = <String>['study_segments'];

Object f() => <Object>[prefKey, tables];
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "'favorite_sentences'"),
          t.lintAt(src, "'study_segments'"),
        ]);
      },
      'tableClass_byType_reported': (StatFactReadsInAppTest t) async {
        // 按 drift 表类取表（类型实参 / 变量类型）与表访问器同样是直接碰表。
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Object f(FushiDatabase db) =>
    db.allTables.whereType<\$GalgameSessionsTable>();
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, '\$GalgameSessionsTable'),
        ]);
      },
      'registryEnumConstant_sameNameAsAccessor_clean':
          (StatFactReadsInAppTest t) async {
            // 数据库目录里的表登记枚举，枚举项和表访问器同名：点名不是读表。
            await t.assertNoDiagnostics('''
import 'package:fushi_core/fushi_core.dart';

Object f() => AnchorTable.studySegments;
Object g() => AnchorTable.values;
''');
          },
      'tableClass_sameNameElsewhere_clean': (StatFactReadsInAppTest t) async {
        await t.assertNoDiagnostics('''
class \$GalgameSessionsTable {}

Object f(List<Object> all) => all.whereType<\$GalgameSessionsTable>();
''');
      },
      'nonTableText_clean': (StatFactReadsInAppTest t) async {
        await t.assertNoDiagnostics('''
// study_segments 只在注释里出现不算。
import 'package:fushi_core/fushi_core.dart';

class Snapshot {
  final List<int> studySegments = <int>[];
}

/// [FushiDatabase.studySegments] in a doc comment.
Object f(Snapshot s) => <Object>[s.studySegments, 'study_segments_archive'];
''');
      },
      'allowance_unused_isStale': (StatFactReadsInAppTest t) async {
        final String path = t.writePackageFile(_compareDialog, '''
void f() {}
''');
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
    },
  );
  defineRuleTests<StatFactReadsInEngineTest>(
    StatFactReadsInEngineTest.new,
    <String, RuleCase<StatFactReadsInEngineTest>>{
      'engineLib_reported': (StatFactReadsInEngineTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getFavoriteSentenceStatRows();
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'getFavoriteSentenceStatRows'),
        ]);
      },
      'engineStats_uncounted': (StatFactReadsInEngineTest t) async {
        final String path = t.writePackageFile('lib/stats/stat_facts.dart', '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllReadingHourlyLogs();
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'engineStats_directTableAccess_stillReported':
          (StatFactReadsInEngineTest t) async {
            // 统计模块只有「统计读取方法」不计数；它自己也不许绕过库方法直接碰表。
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Object f(FushiDatabase db) => db.select(db.studySegments);
''';
            final String path = t.writePackageFile('lib/stats/raw.dart', src);
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, 'studySegments'),
            ]);
          },
    },
  );

  test('账本：每种读取都把统计模块记为不计数，直接碰表只在数据库目录不计数', () {
    for (final String read in StatFactReads.factReads) {
      expect(
        StatFactReads.ledger.isUncounted(
          'packages/fushi_engine/lib/stats/stat_facts.dart',
          read,
        ),
        isTrue,
        reason: read,
      );
    }
    for (final String table in StatFactReads.tableKinds) {
      expect(StatFactReads.ledger.manages(table), isTrue, reason: table);
      expect(
        StatFactReads.ledger.isUncounted(
          'packages/fushi_core/lib/src/database/database_statistics.part.dart',
          table,
        ),
        isTrue,
        reason: table,
      );
      expect(
        StatFactReads.ledger.isUncounted(
          'packages/fushi_engine/lib/stats/stat_facts.dart',
          table,
        ),
        isFalse,
        reason: table,
      );
    }
    expect(
      StatFactReads.ledger.appliesTo('packages/fushi_core/lib/src/a.dart'),
      isTrue,
      reason: 'fushi_core 数据库目录之外也在管',
    );
    for (final Allowance a in StatFactReads.exemptions) {
      expect(StatFactReads.ledger.manages(a.kind), isTrue, reason: a.path);
    }
  });
}

const String _compareDialog = 'lib/src/sync/sync_compare_dialog.dart';

const String _database = '''
part 'database_statistics.part.dart';

class FushiDatabase with _FushiDbStatistics {
  Future<List<int>> getAllReadingStatistics() async => <int>[];
  Future<List<int>> getAllVideoHourlyLogs() async => <int>[];
  Future<List<int>> getAllReadingHourlyLogs() async => <int>[];
  Future<List<int>> getAllMiningStatistics() async => <int>[];
  Future<List<int>> getFavoriteSentenceStatRows() async => <int>[];
  // drift 生成的表访问器（真实库里在 `_\$FushiDatabase`）。
  Object get studySegments => Object();
  List<Object> get allTables => <Object>[\$GalgameSessionsTable()];
  Object select(Object table) => table;
  Object customSelect(String sql) => sql;
}

/// drift 生成的表类（真实库里在 database.g.dart）。
class \$GalgameSessionsTable {}

/// 表登记枚举：枚举项与表访问器同名，不带表名字符串。
enum AnchorTable { studySegments }

extension FushiDbActivity on FushiDatabase {
  Future<List<int>> getRecentActivityEvents() async => <int>[];
}
''';

/// 数据库目录里的另一个库（真实的 database_check.dart 这类）：顶层函数也算库成员。
const String _databaseHelpers = '''
import 'database.dart';

Future<List<int>> getGalgamePlayTotals(FushiDatabase db) async => <int>[];
''';

const String _statisticsPart = '''
part of 'database.dart';

mixin _FushiDbStatistics {
  Future<List<int>> getStudySegments({int? profileId}) async => <int>[];
}
''';

abstract class _StatFactReadsTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = StatFactReadsViaService();
    newPackage('fushi_core')
      ..addFile(
        'lib/fushi_core.dart',
        "export 'src/database/database.dart';\n"
            "export 'src/database/database_helpers.dart';",
      )
      ..addFile('lib/src/database/database.dart', _database)
      ..addFile('lib/src/database/database_helpers.dart', _databaseHelpers)
      ..addFile(
        'lib/src/database/database_statistics.part.dart',
        _statisticsPart,
      );
    super.setUp();
  }
}

class StatFactReadsInAppTest extends _StatFactReadsTest {}

class StatFactReadsInEngineTest extends _StatFactReadsTest {
  @override
  String get packageDir => 'packages/fushi_engine';
}
