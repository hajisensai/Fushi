import 'package:fushi_lints/src/rules/raw_pref_access.dart';

import 'ops_gate_reads_test.dart' show marker, prefsRepo;
import 'rule_test_base.dart';

void main() {
  defineRuleTests<RawPrefAccessTest>(RawPrefAccessTest.new, <
    String,
    RuleCase<RawPrefAccessTest>
  >{
    // 复审 rootFix：偏好仓库里新加一个交出整份 / 任意键值的成员而不打标记 → 红。
    // 经接口变量、字段、tear-off、计算键、局部函数、整表句柄的同类变体一并覆盖。
    'undeclaredWrappers_reported': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_engine/foundation/pref_store.dart';

class Wrap {
  Wrap(this.repo, this.store);
  final PreferencesRepository repo;
  final PrefStore store;

  Map<String, String> get all => repo.prefsSnapshot;
  Object? viaInterface(String key) => store.getPref(key);
  Object? viaField(String key) => repo.getPref(key);
  Object? Function(String) get tearOff => repo.getPref;
  Object? computed(String a, String b) => repo.getPref(a + b);
  bool has(String key) => repo.containsKey(key);
  Object? localFn(String id) {
    Object? read(String k) => store.getPref(k);
    return read(id);
  }
  Object? Function(String) reader() => (String k) => repo.getPref(k);
  Future<Map<String, String>> copy() async => <String, String>{
    ...repo.prefsSnapshot,
  };
}
''';
      final String path = t.writePackageFile('lib/src/models/wrap.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'prefsSnapshot'),
        t.lintAt(src, 'getPref', occurrence: 0),
        t.lintAt(src, 'getPref', occurrence: 1),
        t.lintAt(src, 'getPref', occurrence: 2),
        t.lintAt(src, 'getPref', occurrence: 3),
        t.lintAt(src, 'containsKey'),
        t.lintAt(src, 'getPref', occurrence: 4),
        t.lintAt(src, 'getPref', occurrence: 5),
        t.lintAt(src, 'prefsSnapshot', occurrence: 1),
      ]);
    },
    // 派生成别的类型交出（不是原样整份）、闭包经实参交给别的对象（边界，规则文档写明）：
    // 不要求标记。
    'derivedAndHandedToOtherObject_clean': (RawPrefAccessTest t) async {
      final String path = t.writePackageFile('lib/src/models/derived.dart', '''
import 'package:fushi/src/models/preferences_repository.dart';

class Holder {
  Holder(this.read);
  final Object? Function(String) read;
}

class Derived {
  Derived(this.repo);
  final PreferencesRepository repo;

  int count() => repo.prefsSnapshot.length;
  List<int> lengths() => <int>[
    for (final String v in repo.prefsSnapshot.values) v.length,
  ];
  Holder holder() => Holder((String k) => repo.getPref(k));
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // 受限的键：固定键、常量前缀的键族、键函数算出的键、枚举字段键、局部函数只被常量键
    // 调用、同库 getter 的常量前缀——都不需要标记；返回 void 的写口也不需要。
    'boundedKeysAndWrites_clean': (RawPrefAccessTest t) async {
      final String path = t.writePackageFile('lib/src/models/typed.dart', '''
import 'package:fushi/src/models/preferences_repository.dart';

enum Kind {
  a('kind_a'),
  b('kind_b');

  const Kind(this.prefKey);
  final String prefKey;
}

String familyKey(String id) => 'family_\$id';

class Typed {
  Typed(this.repo, this.id);
  final PreferencesRepository repo;
  final String id;

  String get _key => 'typed_\$id';

  bool get flag => repo.getPref('flag') == true;
  Object? family(String id) => repo.getPref('family_\$id');
  Object? viaKeyFunction(String id) => repo.getPref(familyKey(id));
  Object? byKind(Kind kind) => repo.getPref(kind.prefKey);
  Object? sameLibraryGetter() => repo.getPref(_key);
  Object? localFn() {
    Object? read(String k) => repo.getPref(k);
    return read('fixed_key');
  }
  Object? snapshotFixed() => repo.prefsSnapshot['fixed_key'];
  Object? suffixFamily(String id) => repo.getPref('\$id/last_picked_file');
  Future<void> write(String key) => repo.setPref(key, 1);
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // 键族前缀是门状态键的前缀（`module_`）、或键是门状态键 → 仍不受限。
    'gateKeyFamilies_reported': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi/src/models/preferences_repository.dart';

class Gate {
  Gate(this.repo);
  final PreferencesRepository repo;

  Object? module(String m) => repo.getPref('module_\${m}_enabled');
  Object? video() => repo.getPref('module_video_enabled');
}
''';
      final String path = t.writePackageFile('lib/src/models/gate.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'getPref', occurrence: 0),
        t.lintAt(src, 'getPref', occurrence: 1),
      ]);
    },
    // 带标记的成员、覆写带标记成员的实现不报；标记只打在实现上、接口成员没带 → 报（经
    // 接口调用会漏数）。
    'annotatedAndContract': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/models/preferences_repository.dart';

abstract class Reader {
  @rawPrefAccess
  Object? read(String key);
  Object? other(String key);
}

class Impl implements Reader {
  Impl(this.repo);
  final PreferencesRepository repo;

  @override
  Object? read(String key) => repo.getPref(key);

  @override
  @rawPrefAccess
  Object? other(String key) => repo.getPref(key);
}
''';
      final String path = t.writePackageFile('lib/src/models/impl.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '@rawPrefAccess', occurrence: 1),
      ]);
    },
    // 整表句柄：交给 `select`（结果是 Selectable）才是读；写入 / 变更通知不是。
    'tableHandle_selectOnly': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';

class Store {
  Store(this.db);
  final FushiDatabase db;

  Future<List<PreferenceRow>> rows() => db.select(db.preferences).get();
  Object notify() => db.watchTable(db.preferences);
  Future<int> remove() => db.delete(db.preferences);
}
''';
      final String path = t.writePackageFile('lib/src/models/store.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'preferences', occurrence: 0),
      ]);
    },
    // 没有位置键参数的原语：键 = 全部 `String` 型命名参数（按参数类型认，不看名字）。
    'namedKeyPrimitive': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';

class Cas {
  Cas(this.db);
  final FushiDatabase db;

  Future<bool> family(String id) =>
      db.runIfUnchanged(stampKey: 'stamp_\$id', expected: 0);
  Future<bool> any(String key) => db.runIfUnchanged(stampKey: key, expected: 0);
}
''';
      final String path = t.writePackageFile('lib/src/models/cas.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'runIfUnchanged', occurrence: 1),
      ]);
    },
    'outsideScope_notChecked': (RawPrefAccessTest t) async {
      final String path = t.writePackageFile('test/x_test.dart', '''
import 'package:fushi/src/models/preferences_repository.dart';

Object? f(PreferencesRepository repo, String key) => repo.getPref(key);
''');
      await t.assertNoDiagnosticsInFile(path);
    },
  });
}

class RawPrefAccessTest extends FushiRuleTest {
  @override
  void setUp() {
    newPackage('drift').addFile('lib/drift.dart', '''
abstract class Selectable<T> {
  Future<List<T>> get();
}

class SimpleSelectStatement<T> implements Selectable<T> {
  @override
  Future<List<T>> get() async => <T>[];
}
''');
    newPackage('fushi_core')
      ..addFile('lib/src/prefs/raw_pref_access.dart', marker)
      ..addFile('lib/src/database/database.dart', '''
import 'package:drift/drift.dart';

import '../prefs/raw_pref_access.dart';

@rawPrefAccess
class Preferences {}

class PreferenceRow {}

class \$PreferencesTable extends Preferences {}

class FushiDatabase {
  final \$PreferencesTable preferences = \$PreferencesTable();
  SimpleSelectStatement<PreferenceRow> select(Object table) =>
      SimpleSelectStatement<PreferenceRow>();
  Object watchTable(Object table) => table;
  Future<int> delete(Object table) async => 0;
  @rawPrefAccess
  Future<String?> getPref(String key) async => null;
  @rawPrefAccess
  Future<bool> runIfUnchanged({
    required String stampKey,
    required int expected,
  }) async => false;
}
''')
      ..addFile('lib/fushi_core.dart', '''
export 'src/database/database.dart';
export 'src/prefs/raw_pref_access.dart';
''');
    newPackage('fushi_engine').addFile('lib/foundation/pref_store.dart', '''
import 'package:fushi_core/fushi_core.dart' show rawPrefAccess;

abstract interface class PrefStore {
  @rawPrefAccess
  Object? getPref(String key, {Object? defaultValue});
  Future<void> setPref(String key, Object? value);
}
''');
    newPackage('fushi')
      ..addFile('lib/src/models/module_id.dart', '''
enum ModuleId {
  video('module_video_enabled');

  const ModuleId(this.prefKey);

  final String prefKey;
}
''')
      ..addFile('lib/src/models/preferences_repository.dart', prefsRepo);
    rule = RawPrefAccessRule();
    super.setUp();
  }
}
