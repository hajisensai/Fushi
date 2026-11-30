import 'package:fushi_lints/src/rules/preferences_via_prefs_core.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<
    PreferencesViaPrefsCoreTest
  >(PreferencesViaPrefsCoreTest.new, <
    String,
    RuleCase<PreferencesViaPrefsCoreTest>
  >{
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
    'sql_tableListsAndJoins_reported': (PreferencesViaPrefsCoreTest t) async {
      // 复审变异实测漏网：FROM 的逗号表列表里排第二位以后的 preferences。按 SQL 词法
      // 读表引用（去掉 schema 限定与引号后的表标识符），同类的 JOIN、子查询、触发器 /
      // 索引的 ON、RENAME TO、static final 加括号的 `+` 一并认；一条 SQL 里每个表引用
      // 各算一处。
      const String src = '''
class K {
  static final String t = 'preferences';
}

void f() {
  'SELECT m.id FROM media m, preferences p WHERE p.key = 1';
  'SELECT 1 FROM media AS m, "main"."preferences" AS p, other o';
  'SELECT * FROM media LEFT JOIN main.preferences p ON p.key = media.k';
  'SELECT * FROM (SELECT key FROM preferences) AS s';
  'CREATE TRIGGER tr AFTER UPDATE ON preferences BEGIN SELECT 1; END';
  'CREATE INDEX IF NOT EXISTS i ON preferences (key)';
  'ALTER TABLE preferences_new RENAME TO preferences';
  ('DELETE ' + 'FROM ') + K.t;
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(
          src,
          "'SELECT m.id FROM media m, preferences p WHERE p.key = 1'",
        ),
        t.lintAt(
          src,
          "'SELECT 1 FROM media AS m, \"main\".\"preferences\" AS p, other o'",
        ),
        t.lintAt(
          src,
          "'SELECT * FROM media LEFT JOIN main.preferences p ON p.key = media.k'",
        ),
        t.lintAt(src, "'SELECT * FROM (SELECT key FROM preferences) AS s'"),
        t.lintAt(
          src,
          "'CREATE TRIGGER tr AFTER UPDATE ON preferences BEGIN SELECT 1; END'",
        ),
        t.lintAt(src, "'CREATE INDEX IF NOT EXISTS i ON preferences (key)'"),
        t.lintAt(src, "'ALTER TABLE preferences_new RENAME TO preferences'"),
        t.lintAt(src, "('DELETE ' + 'FROM ') + K.t"),
      ]);
    },
    'sql_tableLists_otherTablesAndQuoted_clean':
        (PreferencesViaPrefsCoreTest t) async {
          // 表列表里的近名表、列名 / 别名叫 preferences、SQL 字符串字面量里的词都不是
          // 这张表的表引用。
          await t.assertNoDiagnostics('''
void f() {
  'SELECT * FROM a, preferences_backup b';
  'SELECT preferences FROM media m, other o WHERE o.x = 1';
  'SELECT * FROM media AS preferences';
  "SELECT * FROM media WHERE note = 'FROM preferences'";
  'UPDATE media SET x = 1 -- FROM preferences';
}
''');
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
    'seedRows_callAndTearOff_reported': (PreferencesViaPrefsCoreTest t) async {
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
    'readyCheck_sources_reported': (PreferencesViaPrefsCoreTest t) async {
      // 复审列的同类分支：`isInitialised ? 偏好 : 默认`、`isInitialised && 开关`、
      // Riverpod select 里的判断、`isDatabaseOpen` 这类原样暴露来源的成员——判据是
      // 元素上的 @loadState，不是成员名。
      t.writePackageFile('lib/src/models/app_model.dart', _appModel);
      const String src = '''
import 'package:test/src/models/app_model.dart';

int f(AppModel app, int Function(bool Function(AppModel)) select) {
  final int a = app.isInitialised ? app.value : 0;
  final bool b = app.isInitialised && app.flag;
  select((AppModel m) => m.isInitialised);
  if (!app.isDatabaseOpen) return 0;
  return a + (b ? 1 : 0);
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'isInitialised', occurrence: 0),
        t.lintAt(src, 'isInitialised', occurrence: 1),
        t.lintAt(src, 'isInitialised', occurrence: 2),
        t.lintAt(src, 'isDatabaseOpen'),
      ]);
    },
    'readyCheck_insideOwner_fieldReads': (PreferencesViaPrefsCoreTest t) async {
      // 来源字段在声明类里：写不算、`?? throw` / `!` 不算、带标记成员的体里不算；
      // `_prefsRepo?.x ?? 默认`（复审列的 AppModel 内部写法）与没带标记的成员体里
      // 的读取都算。放在账本没登记的路径上（真实 app_model.dart 有生命周期门的额度，
      // 同路径的夹具会被判成「额度用不完」）。
      final String path = t.writePackageFile(
        'lib/src/owner/load_owner.dart',
        _appModelOwner,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(_appModelOwner, '_prefs', occurrence: 4),
        t.lintAt(_appModelOwner, '_ready', occurrence: 3),
      ]);
    },
    'readyCheck_localDataFlow_reported': (PreferencesViaPrefsCoreTest t) async {
      // 局部数据流：变量 / 私有字段 / 私有 getter 接了装载状态，读它们的每一处算，
      // 流进去的那次不算；闭包体就地算；集合元素与链式派生同样跟。
      t.writePackageFile('lib/src/models/app_model.dart', _appModel);
      const String src = '''
import 'package:test/src/models/app_model.dart';

class Page {
  Page(this.app);
  final AppModel app;
  bool _cached = false;

  bool get _ready => app.isInitialised;

  int build() {
    final bool ready = app.isInitialised;
    _cached = app.isDatabaseOpen;
    final List<bool> gates = <bool>[app.isInitialised, true];
    final bool Function() check = () => app.isInitialised;
    int n = ready ? app.value : 0;
    if (_ready) n++;
    if (_cached) n++;
    if (gates.first) n++;
    if (check()) n++;
    return ready ? n : 0;
  }
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'isInitialised', occurrence: 3),
        t.lintAt(src, 'ready ?', occurrence: 0, length: 5),
        t.lintAt(src, '_ready)', length: 6),
        t.lintAt(src, '_cached)', length: 7),
        t.lintAt(src, 'gates.first', length: 5),
        t.lintAt(src, 'ready ?', occurrence: 1, length: 5),
      ]);
    },
    'readyCheck_moreVariants_reported': (PreferencesViaPrefsCoreTest t) async {
      // 自拟同类变体：局部函数、派生的派生、switch 表达式、记录字面量、公开转发
      // （体里就地算一处）、`isAppearanceReady` 这类组合来源。
      t.writePackageFile('lib/src/models/app_model.dart', _appModel);
      const String src = '''
import 'package:test/src/models/app_model.dart';

bool get ready => _app.isInitialised;
final AppModel _app = AppModel();

int f(AppModel app) {
  bool loaded() => app.isInitialised;
  final bool open = app.isDatabaseOpen;
  final bool closed = !open;
  final (bool, int) pair = (app.isAppearanceReady, 1);
  final int s = switch (app.isInitialised) { true => app.value, false => 0 };
  return (loaded() ? 1 : 0) + (closed ? 1 : 0) + (pair.\$1 ? s : 0);
}
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'isInitialised', occurrence: 0),
        t.lintAt(src, 'isInitialised', occurrence: 2),
        t.lintAt(src, 'loaded()', occurrence: 1, length: 6),
        t.lintAt(src, 'closed ?', length: 6),
        t.lintAt(src, 'pair.', length: 4),
      ]);
    },
    'readyCheck_sameNamedUnmarked_clean':
        (PreferencesViaPrefsCoreTest t) async {
          // 没带 @loadState 的同名成员（别的类的 isInitialised / isDatabaseReady /
          // isLoaded）不是来源；没带 @throwsUntilLoaded 的同名 getter 在 try 里读也不算。
          // （偏好缓存自己的装载状态已不对外暴露成值：FushiDatabase.prefsCoreOrNull 删了，
          // PrefsCore.isLoaded 收成只抛不答的 requireLoaded()。）
          await t.assertNoDiagnostics('''
class Other {
  bool get isInitialised => true;
  bool get isDatabaseReady => true;
  bool get isLoaded => true;
  Object get prefsRepo => 1;
}

bool f(Other o) {
  try {
    o.prefsRepo;
  } catch (_) {}
  return o.isInitialised && o.isDatabaseReady && o.isLoaded;
}
''');
        },
    'readyCheck_catchNotLoaded_reported':
        (PreferencesViaPrefsCoreTest t) async {
          // 复审变异 MUT_catchNotLoaded：去掉装载前分支以后，同一个问法换成靠异常问——
          // try 里读「没装载就抛」的访问器、catch 住给默认值。catch-all、on 超类型
          // （Object / Error / StateError）、on 专用类型、局部函数与私有成员转发、带标记
          // 的顶层 provider 与 PrefsCore 读入口都算；每次访问只计在最内层接得住它的 try 上。
          t.writePackageFile('lib/src/models/app_model.dart', _appModel);
          const String src = '''
import 'package:fushi_core/src/prefs/load_state.dart';
import 'package:fushi_core/src/prefs/prefs_core.dart';
import 'package:test/src/models/app_model.dart';

@throwsUntilLoaded
final Object prefsCoreProvider = 1;

bool _read(AppModel a) => a.flagPref;

bool a(AppModel app) {
  try {
    return app.flagPref;
  } on StateError {
    return false;
  }
}

bool b(AppModel app) {
  try {
    return app.flagPref;
  } catch (_) {
    return true;
  }
}

Object c(AppModel app) {
  try {
    return app.prefsRepo;
  } on Object {
    return 0;
  }
}

Object d(AppModel app) {
  try {
    return app.prefsRepo;
  } on Error catch (e) {
    return e;
  }
}

Object e(AppModel app) {
  try {
    return app.prefsRepo;
  } on PrefsNotLoadedError {
    return 0;
  }
}

bool f(AppModel app) {
  bool read() => app.flagPref;
  try {
    return read();
  } catch (_) {
    return false;
  }
}

bool g(AppModel app) {
  try {
    return _read(app);
  } catch (_) {
    return false;
  }
}

int h(PrefsCore core) {
  try {
    return core.get('k');
  } on StateError {
    return 0;
  }
}

Object i() {
  try {
    return prefsCoreProvider;
  } catch (_) {
    return 0;
  }
}

bool j(AppModel app) {
  try {
    try {
      return app.flagPref;
    } on FormatException {
      return false;
    }
  } catch (_) {
    return true;
  }
}
''';
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            t.lintAt(src, 'flagPref;', occurrence: 1, length: 8),
            t.lintAt(src, 'flagPref;', occurrence: 2, length: 8),
            t.lintAt(src, 'prefsRepo;', occurrence: 0, length: 9),
            t.lintAt(src, 'prefsRepo;', occurrence: 1, length: 9),
            t.lintAt(src, 'prefsRepo;', occurrence: 2, length: 9),
            t.lintAt(src, 'read();', length: 4),
            t.lintAt(src, '_read(app)', length: 5),
            t.lintAt(src, "get('k')", length: 3),
            t.lintAt(src, 'prefsCoreProvider;', occurrence: 0, length: 17),
            t.lintAt(src, 'flagPref;', occurrence: 4, length: 8),
          ]);
        },
    'readyCheck_catchNotLoaded_boundaries_clean':
        (PreferencesViaPrefsCoreTest t) async {
          // 反例：catch 的是无关类型、try 只有 finally、读在 try 外、闭包体里的读（闭包
          // 不在这里执行）、方法 tear-off（没调用就不抛）、私有成员自己接住了（不再带出）。
          t.writePackageFile('lib/src/models/app_model.dart', _appModel);
          const String src = '''
import 'package:fushi_core/src/prefs/prefs_core.dart';
import 'package:test/src/models/app_model.dart';

bool _safe(AppModel app) {
  try {
    return app.flagPref;
  } on FormatException {
    return false;
  } finally {}
}

bool a(AppModel app) {
  try {
    return app.flagPref;
  } on FormatException {
    return false;
  }
}

bool b(AppModel app) {
  try {
    return app.flagPref;
  } finally {}
}

bool c(AppModel app) => app.flagPref;

Object d(AppModel app) {
  try {
    return () => app.flagPref;
  } catch (_) {
    return 0;
  }
}

Object e(PrefsCore core) {
  try {
    return core.get;
  } catch (_) {
    return 0;
  }
}

bool f(AppModel app) {
  try {
    return _safe(app);
  } on FormatException {
    return false;
  }
}
''';
          await t.assertNoDiagnostics(src);
        },
    'readyCheck_privateCatchesItself_countedInside':
        (PreferencesViaPrefsCoreTest t) async {
          // 私有成员自己接住了：计在它体里那一处，调用它的 try 不再算（失败没带出来）。
          t.writePackageFile('lib/src/models/app_model.dart', _appModel);
          const String src = '''
import 'package:test/src/models/app_model.dart';

bool _orFalse(AppModel app) {
  try {
    return app.flagPref;
  } catch (_) {
    return false;
  }
}

bool f(AppModel app) {
  try {
    return _orFalse(app);
  } catch (_) {
    return true;
  }
}
''';
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            t.lintAt(src, 'flagPref;', length: 8),
          ]);
        },
    'readyCheck_catchForwarder_crossLibrary_reported':
        (PreferencesViaPrefsCoreTest t) async {
          // 复审变异 MUT_forwarder：别的库里不带标记、转读带标记访问器的公开成员（AppModel
          // 上 `bool get x => prefsRepo.x` 一类），调用方 try/catch 它同样是靠异常问。
          // 「没就绪就抛」按调用图跨库派生，不要求转发者带标记。自拟同类：经局部变量 /
          // `this.` / 局部函数转读、两层转发（类型化 getter 读 `_core.get`）、setter 写、
          // 继承来的成员、静态方法、前缀导入的顶层函数、构造函数体、`await` 的 async、
          // 隔一个库的二次转发。
          t.writePackageFile('lib/src/models/app_model.dart', _appModel);
          t.writePackageFile('lib/src/models/forwarders.dart', _forwarders);
          t.writePackageFile('lib/src/models/chain.dart', _chain);
          const String src = '''
import 'package:test/src/models/app_model.dart';
import 'package:test/src/models/chain.dart';
import 'package:test/src/models/forwarders.dart';
import 'package:test/src/models/forwarders.dart' as f;

bool a(Model x) {
  try {
    return x.gapless;
  } catch (_) {
    return true;
  }
}

bool b(Model x) {
  try {
    return x.viaLocal;
  } catch (_) {
    return true;
  }
}

bool c(Model x) {
  try {
    return x.viaThis;
  } on Object {
    return true;
  }
}

int d(Model x) {
  try {
    return x.repoSize;
  } catch (_) {
    return 0;
  }
}

void e(Model x) {
  try {
    x.repoSize = 1;
  } catch (_) {}
}

bool g(Model x) {
  try {
    return x.viaLocalFn;
  } catch (_) {
    return false;
  }
}

bool h(Sub x) {
  try {
    return x.inherited;
  } catch (_) {
    return false;
  }
}

bool j(AppModel app) {
  try {
    return Model.read(app);
  } catch (_) {
    return false;
  }
}

bool k(AppModel app) {
  try {
    return f.topForward(app);
  } catch (_) {
    return false;
  }
}

Future<bool> l(Model x) async {
  try {
    return await x.load();
  } catch (_) {
    return false;
  }
}

Object n(AppModel app) {
  try {
    return Ctor(app);
  } catch (_) {
    return 0;
  }
}

bool o(Model x) {
  try {
    return viaChain(x);
  } catch (_) {
    return false;
  }
}
''';
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            t.lintAt(src, 'gapless;', length: 7),
            t.lintAt(src, 'viaLocal;', length: 8),
            t.lintAt(src, 'viaThis;', length: 7),
            t.lintAt(src, 'repoSize;', length: 8),
            t.lintAt(src, 'repoSize = 1', length: 8),
            t.lintAt(src, 'viaLocalFn;', length: 10),
            t.lintAt(src, 'inherited;', length: 9),
            t.lintAt(src, 'read(app)', length: 4),
            t.lintAt(src, 'topForward(app)', length: 10),
            t.lintAt(src, 'load()', length: 4),
            t.lintAt(src, 'Ctor(app)', length: 4),
            t.lintAt(src, 'viaChain(x)', length: 8),
          ]);
        },
    'readyCheck_catchForwarder_boundaries_clean':
        (PreferencesViaPrefsCoreTest t) async {
          // 反例：转发者自己接住了（不再带出）、async 没 `await`（失败进 Future、不在这里
          // 抛）、生成器（调用时不跑体）、catch 的是无关类型、方法 tear-off、读别的
          // 不抛的成员。
          t.writePackageFile('lib/src/models/app_model.dart', _appModel);
          t.writePackageFile('lib/src/models/forwarders.dart', _forwarders);
          const String src = '''
import 'package:test/src/models/forwarders.dart';

bool a(Model x) {
  try {
    return x.safe;
  } catch (_) {
    return true;
  }
}

Object b(Model x) {
  try {
    return x.load();
  } catch (_) {
    return 0;
  }
}

Object c(Model x) {
  try {
    return x.gen();
  } catch (_) {
    return 0;
  }
}

bool d(Model x) {
  try {
    return x.gapless;
  } on FormatException {
    return false;
  }
}

Object e(Model x) {
  try {
    return x.load;
  } catch (_) {
    return 0;
  }
}

Object g(Model x) {
  try {
    return x.plain;
  } catch (_) {
    return 0;
  }
}
''';
          await t.assertNoDiagnostics(src);
        },
    'readyCheck_catchForwarder_sameLibrary_reported':
        (PreferencesViaPrefsCoreTest t) async {
          // 复审变异 MUT_forwarder 的第二条：同一个文件里的公开转发；连同旧 unmarked-thrower
          // 用例里的形态（直接抛的公开 getter、先 `_require()` 再返回、局部函数抛）——
          // 它们不再要求带标记，调用方 try/catch 它们照样计；自己接住了的、抛别的类型的
          // 不计。
          t.writePackageFile('lib/src/models/app_model.dart', _appModel);
          const String src = '''
import 'package:fushi_core/src/prefs/load_state.dart';
import 'package:test/src/models/app_model.dart';

bool pub(AppModel a) => a.flagPref;

class C {
  Object? _v;

  Object get a => _v ?? (throw PrefsNotLoadedError('x'));

  void _require() {
    if (_v == null) throw PrefsNotLoadedError('x');
  }

  Object get c {
    _require();
    return _v!;
  }

  Object get e {
    try {
      _require();
    } on StateError {
      return 0;
    }
    return 1;
  }

  Object get f => _v ?? (throw StateError('x'));

  Object g() {
    void check() => throw PrefsNotLoadedError('x');
    check();
    return 1;
  }
}

bool x1(AppModel app) {
  try {
    return pub(app);
  } on StateError {
    return true;
  }
}

Object x2(C o) {
  try {
    return <Object>[o.a, o.c, o.g()];
  } catch (_) {
    return 0;
  }
}

Object x3(C o) {
  try {
    return <Object>[o.e, o.f];
  } catch (_) {
    return 0;
  }
}
''';
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            // e 自己在 try 里调 `_require()` 再接住给默认值：它本身就是一处「靠异常问」；
            // 它对外不漏失败，所以 x3 对 o.e 的 try 不计。
            t.lint(src.indexOf('_require();
    } on StateError'), 8),
            t.lintAt(src, 'pub(app)', length: 3),
            t.lint(src.indexOf('o.a,') + 2, 1),
            t.lint(src.indexOf('o.c,') + 2, 1),
            t.lint(src.indexOf('o.g()') + 2, 1),
          ]);
        },
    'unmarkedThrower_blindSpots_reported':
        (PreferencesViaPrefsCoreTest t) async {
          // 不变式：派生看不见执行的地方，标记必须在。虚分派——「没就绪就抛」的成员覆盖了
          // 派生范围内不带标记、自己也派生不出的成员（抽象接口 getter、给默认的基类实现），
          // 计在覆盖方；被覆盖的带了标记就不计，经它的静态访问也就认得出来。延后执行——
          // 顶层 / 静态变量初始化式里的闭包派生出「没就绪就抛」（provider 的创建函数）。
          t.writePackageFile('lib/src/models/app_model.dart', _appModel);
          t.writePackageFile('lib/src/host.dart', _host);
          const String src = '''
import 'package:fushi_core/src/prefs/load_state.dart';
import 'package:test/src/host.dart';
import 'package:test/src/models/app_model.dart';

Object make(Object Function(Object) f) => f;

class Impl implements Host {
  Object? _p;
  Object get prefsRepo => _p ?? (throw PrefsNotLoadedError('x'));
  bool get other => true;
}

class Impl2 implements MarkedHost {
  Object get prefsRepo => throw PrefsNotLoadedError('x');
}

class Derived extends Base {
  Derived(this.app);
  final AppModel app;
  bool get flag => app.flagPref;
}

final Object provider = make((Object ref) => throw PrefsNotLoadedError('p'));

@throwsUntilLoaded
final Object marked = make((Object ref) => throw PrefsNotLoadedError('p'));

final Object safeProvider = make((Object ref) => 1);

class P {
  static final Object sp = make((Object r) => (r as AppModel).flagPref);
}

bool viaHost(Host h) {
  try {
    return h.prefsRepo == 1;
  } catch (_) {
    return false;
  }
}

bool viaMarked(MarkedHost h) {
  try {
    return h.prefsRepo == 1;
  } catch (_) {
    return false;
  }
}
''';
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              "Object get prefsRepo => _p ?? (throw PrefsNotLoadedError('x'));",
            ),
            t.lintAt(src, 'bool get flag => app.flagPref;'),
            t.lintAt(
              src,
              "provider = make((Object ref) => throw PrefsNotLoadedError('p'))",
            ),
            t.lintAt(src, 'sp = make((Object r) => (r as AppModel).flagPref)'),
            t.lintAt(src, 'prefsRepo == 1;', occurrence: 1, length: 9),
          ]);
        },
    'readyCheck_multiPartLibrary_privateFlowsAcrossParts':
        (PreferencesViaPrefsCoreTest t) async {
          // 多文件库里的私有成员同样传播（规则拿得到库的全部编译单元）：part 里的私有
          // getter 读装载状态，计在主文件读它的地方，part 里那次读取不算。
          t.writePackageFile('lib/src/models/app_model.dart', _appModel);
          const String mainSrc = '''
import 'package:test/src/models/app_model.dart';

part 'lib_part.dart';

bool f(AppModel a) => _ready(a) ? true : false;
''';
          final String main = t.writePackageFile(
            'lib/src/lib_main.dart',
            mainSrc,
          );
          final String part = t.writePackageFile('lib/src/lib_part.dart', '''
part of 'lib_main.dart';

bool _ready(AppModel a) => a.isInitialised;
''');
          await t.assertDiagnosticsInFile(main, <ExpectedDiagnostic>[
            t.lintAt(mainSrc, '_ready(a)', length: 6),
          ]);
          await t.assertNoDiagnosticsInFile(part);
        },
    'readyCheck_missingProviderScope_reported':
        (PreferencesViaPrefsCoreTest t) async {
          // 宿主缺席也是装载状态：取不到容器就退回默认值（media_discovery_page /
          // download_notice / asr_transcribe_sheet 的旧写法），不管 catch 怎么写。
          const String src = '''
import 'package:flutter_riverpod/flutter_riverpod.dart';

Object? a(Object context) {
  try {
    return ProviderScope.containerOf(context, listen: false);
  } on Object {
    return null;
  }
}

Object? b(Object context) {
  Object? got;
  try {
    got = ProviderScope.containerOf(context);
  } catch (_) {}
  return got;
}

Object c(Object context) => ProviderScope.containerOf(context);
''';
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            t.lintAt(src, 'containerOf', occurrence: 0),
            t.lintAt(src, 'containerOf', occurrence: 1),
          ]);
        },
    'readyCheck_providerScopeProbe_reported':
        (PreferencesViaPrefsCoreTest t) async {
          // 按祖先探宿主在不在、不在就走默认值（media_collection_detail_page /
          // disc_session_launcher / 二级页签存储的旧写法）：四种按类型找祖先的方法、
          // 两个 riverpod 宿主类都算；探别的组件、探同名的非 riverpod 类不算。
          const String src = '''
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'other.dart' as other;

class Theme {}

Object? a(BuildContext c) =>
    c.getElementForInheritedWidgetOfExactType<UncontrolledProviderScope>();
Object? b(BuildContext c) =>
    c.dependOnInheritedWidgetOfExactType<UncontrolledProviderScope>();
Object? d(BuildContext c) =>
    c.getInheritedWidgetOfExactType<UncontrolledProviderScope>();
Object? e(BuildContext c) => c.findAncestorWidgetOfExactType<ProviderScope>();
bool f(BuildContext c) =>
    c.getElementForInheritedWidgetOfExactType<UncontrolledProviderScope>() != null;
Object? g(BuildContext c) => c.getElementForInheritedWidgetOfExactType<Theme>();
Object? h(BuildContext c) =>
    c.getElementForInheritedWidgetOfExactType<other.UncontrolledProviderScope>();
''';
          t.writePackageFile(
            'lib/other.dart',
            'class UncontrolledProviderScope {}',
          );
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              'getElementForInheritedWidgetOfExactType',
              occurrence: 0,
            ),
            t.lintAt(src, 'dependOnInheritedWidgetOfExactType'),
            t.lintAt(src, 'getInheritedWidgetOfExactType'),
            t.lintAt(src, 'findAncestorWidgetOfExactType'),
            t.lintAt(
              src,
              'getElementForInheritedWidgetOfExactType',
              occurrence: 1,
            ),
          ]);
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
  });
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

/// `AppModel` 的最小替身：装载状态的来源与原样暴露它的成员带 `@loadState`（规则按
/// 这个标记认，不按名字 / 声明路径）。
const String _appModel = '''
import 'package:fushi_core/src/prefs/load_state.dart';

class AppModel {
  @loadState
  bool _initialised = true;
  @loadState
  bool get isInitialised => _initialised;
  @loadState
  bool get isDatabaseOpen => _initialised;
  @loadState
  bool get isAppearanceReady => _initialised;
  int get value => 1;
  bool get flag => true;
  Object? _prefs;
  @throwsUntilLoaded
  Object get prefsRepo => _prefs ?? (throw PrefsNotLoadedError('x'));
  @throwsUntilLoaded
  bool get flagPref => (_prefs ?? (throw PrefsNotLoadedError('x'))) == 1;
}
''';

/// 别的库里不带标记的转发者（`AppModel` 上的 `=> prefsRepo.x`、类型化仓库 getter 一类）。
const String _forwarders = '''
import 'package:fushi_core/src/prefs/load_state.dart';
import 'package:fushi_core/src/prefs/prefs_core.dart';
import 'package:test/src/models/app_model.dart' as m;

class Repo {
  Repo(this._core);
  final PrefsCore _core;
  int get size => _core.get('size');
  set size(int v) => _core.get('w');
}

class Model {
  Model(this.app, this.repo);
  final m.AppModel app;
  final Repo repo;
  int get plain => 1;
  bool get gapless => app.flagPref;
  bool get viaLocal {
    final m.AppModel a = app;
    return a.flagPref;
  }
  bool get viaThis => this.app.prefsRepo == 1;
  int get repoSize => repo.size;
  set repoSize(int v) => repo.size = v;
  bool get viaLocalFn {
    bool read() => app.flagPref;
    return read();
  }
  bool get safe {
    try {
      return app.flagPref;
    } on StateError {
      return false;
    }
  }
  Future<bool> load() async => app.flagPref;
  Iterable<bool> gen() sync* {
    yield app.flagPref;
  }
  static bool read(m.AppModel a) => a.flagPref;
}

class Sub extends Model {
  Sub(super.app, super.repo);
  bool get inherited => gapless;
}

class Ctor {
  Ctor(m.AppModel app) : v = 1 {
    app.flagPref;
  }
  final int v;
}

bool topForward(m.AppModel a) => a.flagPref;
''';

/// 隔一个库的二次转发。
const String _chain = '''
import 'package:test/src/models/forwarders.dart';

bool viaChain(Model m) => m.gapless;
''';

/// 接口与基类（派生范围内：导入了标记声明库）。
const String _host = '''
import 'package:fushi_core/src/prefs/load_state.dart';

abstract class Host {
  Object get prefsRepo;
  bool get other;
}

abstract class MarkedHost {
  @throwsUntilLoaded
  Object get prefsRepo;
}

class Base {
  bool get flag => false;
}
''';

/// 来源字段在声明类里的读写形态。
const String _appModelOwner = '''
import 'package:fushi_core/src/prefs/load_state.dart';

class AppModel {
  @loadState
  Object? _prefs;
  @loadState
  bool _ready = false;

  void adopt(Object p) {
    _prefs = p;
    _ready = true;
  }

  Object get prefs => _prefs ?? (throw 'x');

  Object get core => _prefs!;

  @loadState
  bool get isReady => _ready;

  int get scale => _prefs?.hashCode ?? 1;

  void close() {
    if (_ready) _ready = false;
  }
}
''';

const String _loadState = '''
final class LoadState {
  const LoadState();
}

const LoadState loadState = LoadState();

final class ThrowsUntilLoaded {
  const ThrowsUntilLoaded();
}

const ThrowsUntilLoaded throwsUntilLoaded = ThrowsUntilLoaded();

// 测试用的 SDK 替身没有 StateError：在这里补一个（真库里是 dart:core 的那个）。
class StateError extends Error {
  StateError(this.message);
  final String message;
}

class PrefsNotLoadedError extends StateError {
  PrefsNotLoadedError(super.message);
}
''';

const String _riverpod = '''
class ProviderScope {
  static Object containerOf(Object context, {bool listen = true}) => 1;
}

class UncontrolledProviderScope {}
''';

const String _flutterWidgets = '''
abstract class BuildContext {
  Object? getElementForInheritedWidgetOfExactType<T>();
  T? dependOnInheritedWidgetOfExactType<T>();
  T? getInheritedWidgetOfExactType<T>();
  T? findAncestorWidgetOfExactType<T>();
}
''';

const String _prefsCore = '''
import 'package:fushi_core/src/prefs/load_state.dart';

class PrefsCore {
  void seedRows(Map<String, String> rows) {}
  void mergeIntoFixed(Map<String, String> rows) {}
  @throwsUntilLoaded
  int get(String key) => throw PrefsNotLoadedError(key);
}
''';

class PreferencesViaPrefsCoreTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = PreferencesViaPrefsCoreRule();
    newPackage('fushi_core')
      ..addFile('lib/src/database/database.dart', _database)
      ..addFile('lib/src/prefs/prefs_core.dart', _prefsCore)
      ..addFile('lib/src/prefs/load_state.dart', _loadState);
    newPackage('flutter_riverpod')
        .addFile('lib/flutter_riverpod.dart', _riverpod);
    newPackage('flutter').addFile('lib/widgets.dart', _flutterWidgets);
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
