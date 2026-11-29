import 'package:fushi_lints/src/rules/preferences_via_prefs_core.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<PreferencesViaPrefsCoreTest>(
    PreferencesViaPrefsCoreTest.new,
    <String, RuleCase<PreferencesViaPrefsCoreTest>>{
      'tableGetter_everyDriftShape_reported':
          (PreferencesViaPrefsCoreTest t) async {
            // 变异实测里绕开旧正则守卫的几种写法：all().get() 整表读、batch 写、
            // deleteAll、managers；每次拿到表访问器各算一处，lambda 形参不重复算。
            const String src = '''
import 'package:fushi_core/src/database/database.dart';

Future<void> f(FushiDatabase db) async {
  await db.preferences.all().get();
  await db.batch((Batch b) => b.insert(db.preferences, 1));
  await db.preferences.deleteAll();
  db.managers.preferences;
  db.delete(db.preferences).where((\$PreferencesTable t) => t.key);
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'preferences', occurrence: 0),
              t.lintAt(src, 'preferences', occurrence: 1),
              t.lintAt(src, 'preferences', occurrence: 2),
              t.lintAt(src, 'preferences', occurrence: 3),
              t.lintAt(src, 'preferences', occurrence: 4),
            ]);
          },
      'aliasAndTearOff_reported': (PreferencesViaPrefsCoreTest t) async {
        const String src = '''
import 'package:fushi_core/src/database/database.dart' as d;

Object f(d.FushiDatabase db) {
  final Object Function() get = () => db.preferences;
  return get;
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'preferences'),
        ]);
      },
      'otherTables_andSameNamedThings_clean':
          (PreferencesViaPrefsCoreTest t) async {
            // 同名变量 / 参数 / 别的表都不是这张表的访问器。
            await t.assertNoDiagnostics('''
import 'package:fushi_core/src/database/database.dart';

void f(FushiDatabase db, List<String> preferences) {
  db.profiles;
  preferences.length;
  final Map<String, Object> m = <String, Object>{'preferences': 1};
  m.length;
}
''');
          },
      'sql_reported_perMatch': (PreferencesViaPrefsCoreTest t) async {
        const String src = '''
void f(String k) {
  final String a = 'SELECT value FROM preferences WHERE key = ?';
  final String b = 'REPLACE INTO "preferences" (key) VALUES (\$k)';
  final String c = 'UPDATE OR IGNORE preferences SET value = 1';
  a.length + b.length + c.length;
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "'SELECT value FROM preferences WHERE key = ?'"),
          t.lintAt(src, "'REPLACE INTO \"preferences\" (key) VALUES (\$k)'"),
          t.lintAt(src, "'UPDATE OR IGNORE preferences SET value = 1'"),
        ]);
      },
      'sql_schemaQualified_reported': (PreferencesViaPrefsCoreTest t) async {
        // 复审变异实测漏网的写法：表名前带 schema 限定（裸 / 双引号 / 反引号 / 方括号），
        // 以及运行期的别名（`$alias.preferences`，backup_merge_engine 的现成写法）。
        const String src = '''
void f(String alias) {
  'DELETE FROM main.preferences';
  'UPDATE "main"."preferences" SET value = 1';
  'SELECT * FROM `main` . `preferences`';
  'INSERT INTO [main].[preferences] (key) VALUES (1)';
  'SELECT key FROM \$alias.preferences AS s';
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "'DELETE FROM main.preferences'"),
          t.lintAt(src, "'UPDATE \"main\".\"preferences\" SET value = 1'"),
          t.lintAt(src, "'SELECT * FROM `main` . `preferences`'"),
          t.lintAt(src, "'INSERT INTO [main].[preferences] (key) VALUES (1)'"),
          t.lintAt(src, "'SELECT key FROM \$alias.preferences AS s'"),
        ]);
      },
      'sql_evaluatedAsWholeString_reported':
          (PreferencesViaPrefsCoreTest t) async {
            // 复审变异实测漏网的写法：相邻字面量、const 插值；同类的字符串 `+`、
            // static const 字段、本文件 final 变量的初始化式一并按求值后的整串认。
            // 每个最外层表达式只算一处。
            const String src = '''
const String _t = 'preferences';
const String _del = 'DELETE FROM ';

class K {
  static const String table = 'preferences';
}

void f() {
  'DELETE FROM ' 'preferences';
  'DELETE FROM \$_t';
  _del + _t;
  'SELECT value FROM \${K.table} WHERE key = 1';
  final String local = 'prefer' 'ences';
  'DELETE FROM main.\$local';
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, "'DELETE FROM ' 'preferences'"),
              t.lintAt(src, "'DELETE FROM \$_t'"),
              t.lintAt(src, '_del + _t'),
              t.lintAt(src, "'SELECT value FROM \${K.table} WHERE key = 1'"),
              t.lintAt(src, "'DELETE FROM main.\$local'"),
            ]);
          },
      'sql_runtimeTableName_andOtherShapes_clean':
          (PreferencesViaPrefsCoreTest t) async {
            // 表名本身运行期才知道的不管（规则文档写明）；同名的 Dart 变量插值、
            // 带前缀的别的表名都不是这张表。
            await t.assertNoDiagnostics('''
class P {
  bool einkMode = false;
}

void f(String table, P preferences) {
  'DELETE FROM \$table';
  'mode=\${preferences.einkMode}';
  'SELECT * FROM main.preferences_backup';
  'DELETE FROM ' 'preferences_old';
}
''');
          },
      'sqlWords_inComments_andOtherTables_clean':
          (PreferencesViaPrefsCoreTest t) async {
            await t.assertNoDiagnostics('''
/// Never SELECT FROM preferences here.
void f() {
  // DELETE FROM preferences
  final String a = 'SELECT * FROM preferences_backup';
  final String b = 'user preferences page';
  a.length + b.length;
}
''');
          },
      'allTables_reported': (PreferencesViaPrefsCoreTest t) async {
        const String src = '''
import 'package:fushi_core/src/database/database.dart';

int f(FushiDatabase db) => db.allTables.length;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'allTables'),
        ]);
      },
      'seedRows_callAndTearOff_reported':
          (PreferencesViaPrefsCoreTest t) async {
            const String src = '''
import 'package:fushi_core/src/prefs/prefs_core.dart';

void f(PrefsCore core) {
  core.seedRows(<String, String>{});
  final void Function(Map<String, String>) seed = core.seedRows;
  seed(<String, String>{});
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'seedRows', occurrence: 0),
              t.lintAt(src, 'seedRows', occurrence: 1),
            ]);
          },
      'readyCheck_appModelGetters_reported':
          (PreferencesViaPrefsCoreTest t) async {
            // 「偏好还没装载就走另一条路」的分支点按解析出的 AppModel getter 认：
            // 三元默认值、短路门、Riverpod select 里的判断、prefsCoreOrNull 都算。
            t.writePackageFile('lib/src/models/app_model.dart', _appModel);
            const String src = '''
import 'package:test/src/models/app_model.dart';

int f(AppModel app) {
  final int a = app.isPreferencesReady ? app.value : 0;
  if (!app.isPreferencesReady) return 0;
  final Object? core = app.prefsCoreOrNull;
  return a + (core == null ? 0 : 1);
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'isPreferencesReady', occurrence: 0),
              t.lintAt(src, 'isPreferencesReady', occurrence: 1),
              t.lintAt(src, 'prefsCoreOrNull'),
            ]);
          },
      'readyCheck_sameNamedElsewhere_clean':
          (PreferencesViaPrefsCoreTest t) async {
            // 别的类上同名的 getter（数据库的 prefsCoreOrNull 等）不是 AppModel 的分支点。
            await t.assertNoDiagnostics('''
class Other {
  bool get isPreferencesReady => true;
  Object? get prefsCoreOrNull => null;
}

bool f(Other o) => o.isPreferencesReady && o.prefsCoreOrNull != null;
''');
          },
      'mergeIntoFixed_clean': (PreferencesViaPrefsCoreTest t) async {
        await t.assertNoDiagnostics('''
import 'package:fushi_core/src/prefs/prefs_core.dart';

void f(PrefsCore core) => core.mergeIntoFixed(<String, String>{});
''');
      },
      'testDirectory_notInScope': (PreferencesViaPrefsCoreTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
import 'package:fushi_core/src/prefs/prefs_core.dart';

void f(PrefsCore core) => core.seedRows(<String, String>{});
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_exactCount_clean': (PreferencesViaPrefsCoreTest t) async {
        final String path = t.writePackageFile(_migrationImporter, '''
void f() {
  'INSERT INTO preferences (key) VALUES (1)';
  'SELECT value FROM preferences';
  'INSERT INTO preferences (key) VALUES (2)';
}
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_isPerKind': (PreferencesViaPrefsCoreTest t) async {
        const String src = '''
import 'package:fushi_core/src/database/database.dart';

void f(FushiDatabase db) {
  'INSERT INTO preferences (key) VALUES (1)';
  'SELECT value FROM preferences';
  'INSERT INTO preferences (key) VALUES (2)';
  db.preferences;
}
''';
        final String path = t.writePackageFile(_migrationImporter, src);
        // 只登记了 sql：表访问器没有额度。
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'preferences', occurrence: 3),
        ]);
      },
      'allowance_overBudget_reportsAll': (PreferencesViaPrefsCoreTest t) async {
        const String src = '''
void f() {
  'INSERT INTO preferences (key) VALUES (1)';
  'SELECT value FROM preferences';
  'INSERT INTO preferences (key) VALUES (2)';
  'DELETE FROM preferences';
}
''';
        final String path = t.writePackageFile(_migrationImporter, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, "'INSERT INTO preferences (key) VALUES (1)'"),
          t.lintAt(src, "'SELECT value FROM preferences'"),
          t.lintAt(src, "'INSERT INTO preferences (key) VALUES (2)'"),
          t.lintAt(src, "'DELETE FROM preferences'"),
        ]);
      },
      'allowance_unused_isStale': (PreferencesViaPrefsCoreTest t) async {
        final String path = t.writePackageFile(_migrationImporter, '''
void f() {}
''');
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
    },
  );
  defineRuleTests<PreferencesEntryTest>(
    PreferencesEntryTest.new,
    <String, RuleCase<PreferencesEntryTest>>{
      'entryFile_uncounted': (PreferencesEntryTest t) async {
        // 入口文件按路径整片不计数（真入口是数据库库的 part，这里只验证路径判据）。
        final String path = t.writePackageFile(_entryInPackage, '''
void entry() {
  'DELETE FROM preferences WHERE key = ?';
}
''');
        await t.assertNoDiagnosticsInFile(path);
      },
    },
  );
}

const String _migrationImporter = 'lib/src/migration/migration_importer.dart';

const String _entryInPackage =
    'lib/src/database/database_prefs_media.part.dart';

/// 生成码的最小替身：类名与声明库和真的一致（规则按这两样认）。
const String _database = '''
class Batch {
  void insert(Object table, Object row) {}
}

class TableInfo {
  Future<List<Object>> get() async => <Object>[];
  TableInfo all() => this;
  Future<int> deleteAll() async => 0;
  TableInfo where(Object Function(\$PreferencesTable t) f) => this;
}

class \$PreferencesTable extends TableInfo {
  Object get key => 1;
}

class \$ProfilesTable extends TableInfo {}

class \$\$PreferencesTableTableManager {}

class Managers {
  \$\$PreferencesTableTableManager get preferences =>
      \$\$PreferencesTableTableManager();
}

class FushiDatabase {
  late final \$PreferencesTable preferences = \$PreferencesTable();
  late final \$ProfilesTable profiles = \$ProfilesTable();
  Managers get managers => Managers();
  List<TableInfo> get allTables => <TableInfo>[preferences, profiles];
  Future<void> batch(void Function(Batch b) f) async {}
  TableInfo delete(TableInfo t) => t;
}
''';

/// `AppModel` 的最小替身：类名与声明路径（`src/models/app_model.dart`）和真的一致。
const String _appModel = '''
class AppModel {
  bool get isPreferencesReady => true;
  Object? get prefsCoreOrNull => null;
  int get value => 1;
}
''';

const String _prefsCore = '''
class PrefsCore {
  void seedRows(Map<String, String> rows) {}
  void mergeIntoFixed(Map<String, String> rows) {}
}
''';

class PreferencesViaPrefsCoreTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = PreferencesViaPrefsCoreRule();
    newPackage('fushi_core')
      ..addFile('lib/src/database/database.dart', _database)
      ..addFile('lib/src/prefs/prefs_core.dart', _prefsCore);
    super.setUp();
  }
}

/// 测试包放在 `packages/fushi_core`：入口文件就是它自己库的 part。
class PreferencesEntryTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_core';

  @override
  void setUp() {
    rule = PreferencesViaPrefsCoreRule();
    super.setUp();
  }
}
