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
    // 派生成别的类型交出（不是原样整份）、原语 tear-off 经实参交给别的对象（边界，规则文档
    // 写明；闭包字面量的同形见 `unknownClosureSources_unbounded`）：不要求标记。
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
  Holder holder() => Holder(repo.getPref);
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
    // 复审 wave1g must-fix：前缀族原语（标记声明 `prefixKey: true`）的实参是键族前缀，
    // 不是确切键。空前缀 = 整表、与门状态键有前缀重叠（`module_`、`mod`）= 读得到门状态，
    // 都要标记；常量 / 局部变量 / 同库 getter / 插值开头 / 枚举字段的同类变体一并覆盖。
    'prefixPrimitive_overlapOrWholeTable_reported':
        (RawPrefAccessTest t) async {
          const String src = '''
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_core/fushi_core.dart';

/// 引入门状态键（`ModuleId`）的作用域。
final List<ModuleId> modules = ModuleId.values;

const String kModulePrefix = 'module_';

enum Family {
  all(''),
  safe('safe_');

  const Family(this.prefix);
  final String prefix;
}

class Prefixed {
  Prefixed(this.db);
  final FushiDatabase db;

  String get _everything => '';

  Future<Map<String, String>> moduleFlags() => db.getPrefsByPrefix('module_');
  Future<Map<String, String>> everything() => db.getPrefsByPrefix('');
  Future<List<PreferenceRow>> allRows() => db.getPrefRowsByPrefix('');
  Future<Map<String, String>> shortPrefix() => db.getPrefsByPrefix('mod');
  Future<Map<String, String>> viaConst() => db.getPrefsByPrefix(kModulePrefix);
  Future<Map<String, String>> viaLocal() {
    final String p = '';
    return db.getPrefsByPrefix(p);
  }
  Future<Map<String, String>> viaGetter() => db.getPrefsByPrefix(_everything);
  Future<Map<String, String>> interpolated(String m) =>
      db.getPrefsByPrefix('module_\$m');
  Future<Map<String, String>> trailingOnly(String m) =>
      db.getPrefsByPrefix('\${m}_enabled');
  Future<Map<String, String>> byFamily(Family f) =>
      db.getPrefsByPrefix(f.prefix);
  Future<Map<String, String>> callerPrefix(String p) => db.getPrefsByPrefix(p);
}
''';
          final String path = t.writePackageFile(
            'lib/src/models/prefixed.dart',
            src,
          );
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'getPrefsByPrefix', occurrence: 0),
            t.lintAt(src, 'getPrefsByPrefix', occurrence: 1),
            t.lintAt(src, 'getPrefRowsByPrefix', occurrence: 0),
            t.lintAt(src, 'getPrefsByPrefix', occurrence: 2),
            t.lintAt(src, 'getPrefsByPrefix', occurrence: 3),
            t.lintAt(src, 'getPrefsByPrefix', occurrence: 4),
            t.lintAt(src, 'getPrefsByPrefix', occurrence: 5),
            t.lintAt(src, 'getPrefsByPrefix', occurrence: 6),
            t.lintAt(src, 'getPrefsByPrefix', occurrence: 7),
            t.lintAt(src, 'getPrefsByPrefix', occurrence: 8),
            t.lintAt(src, 'getPrefsByPrefix', occurrence: 9),
          ]);
        },
    // 前缀族原语读一个与门状态键不相交的非空键族（`kVideoDurationPrefPrefix` 那种）→ 受限，
    // 不要求标记；同一个常量交给确切键原语时仍按确切键判（门状态键 `module_video_enabled`
    // 的前缀 `module_video` 当确切键读不到门状态）。
    'prefixPrimitive_disjointFamily_clean': (RawPrefAccessTest t) async {
      final String path = t.writePackageFile('lib/src/models/disjoint.dart', '''
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_core/fushi_core.dart';

final List<ModuleId> modules = ModuleId.values;

const String kVideoDurationPrefPrefix = 'video_duration_';

class Disjoint {
  Disjoint(this.db);
  final FushiDatabase db;

  Future<Map<String, String>> durations() =>
      db.getPrefsByPrefix(kVideoDurationPrefPrefix);
  Future<List<PreferenceRow>> rows(String id) =>
      db.getPrefRowsByPrefix('online_library_\$id');
  Future<String?> exact() => db.getPref('module_video');
  Future<Map<String, String>> viaLocal() {
    final String p = 'resume_';
    return db.getPrefsByPrefix(p);
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // 覆写前缀族原语的子类：键语义从被覆写成员的标记继承（不在覆写上重打标记也按前缀判）。
    'prefixPrimitive_inheritedSemantics': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_core/fushi_core.dart';

final List<ModuleId> modules = ModuleId.values;

class Sub extends FushiDatabase {
  @override
  Future<Map<String, String>> getPrefsByPrefix(String prefix) async =>
      <String, String>{};
}

class User {
  User(this.db);
  final Sub db;

  Future<Map<String, String>> all() => db.getPrefsByPrefix('');
  Future<Map<String, String>> safe() => db.getPrefsByPrefix('safe_');
}
''';
      final String path = t.writePackageFile('lib/src/models/sub.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'getPrefsByPrefix', occurrence: 1),
      ]);
    },
    // 复审 wave1h must-fix：包装成员的键语义沿值流推导，标记必须与之相等（种类
    // `misdeclared`）。原样转给前缀原语（含经局部变量 / 分支 / 另一层带标记包装）却标确切
    // 键 → 红；转给确切键原语却标前缀 → 红；形参变形后才进键（插值、枚举字段）→ 红；
    // 流进键的形参不是调用处会判的键参数 → 须 opaque；标 opaque 却原样转确切键 → 红；包装
    // opaque 成员并转交形参 → 自己也须 opaque；opaque 成员的调用方一律按不受限算。语义
    // 一致的包装（含经局部函数、全部命名键参数、正确的 opaque）不报。
    'wrapperKeySemantics_mustMatchValueFlow': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_core/fushi_core.dart';

final List<ModuleId> modules = ModuleId.values;

class Wrap {
  Wrap(this.db);
  final FushiDatabase db;

  @rawPrefAccess
  Future<Map<String, String>> exactOverPrefix(String arg1) =>
      db.getPrefsByPrefix(arg1);
  @rawPrefPrefixAccess
  Future<String?> prefixOverExact(String arg2) => db.getPref(arg2);
  @rawPrefAccess
  Future<Map<String, String>> viaLocal(String arg3) {
    final String loc3 = arg3;
    return db.getPrefsByPrefix(loc3);
  }
  @rawPrefAccess
  Future<Map<String, String>> viaBranch(String arg4, bool all) =>
      db.getPrefsByPrefix(all ? '' : arg4);
  @rawPrefAccess
  Future<String?> transformed(String arg5) =>
      db.getPref('module_\${arg5}_enabled');
  @rawPrefAccess
  Future<String?> byModule(ModuleId arg6) => db.getPref(arg6.prefKey);
  @rawPrefAccess
  Future<String?> secondKey(String arg7, String arg8) async {
    final String? first = await db.getPref(arg7);
    return first ?? await db.getPref(arg8);
  }
  @rawPrefAccess
  Future<Map<String, String>> overWrapper(String arg9) => goodPrefix(arg9);
  @rawPrefPrefixAccess
  Future<Map<String, String>> goodPrefix(String p) => db.getPrefsByPrefix(p);
  @rawPrefAccess
  Future<String?> goodExact(String k) => db.getPref(k);
  @rawPrefAccess
  Future<String?> goodLocalFn(String outer) {
    Future<String?> read(String k) => db.getPref(k);
    return read(outer);
  }
  @rawPrefAccess
  Future<String?> goodNamed({required String na, required String nb}) async =>
      (await db.getPref(na)) ?? await db.getPref(nb);
  @rawPrefOpaqueAccess
  Future<String?> goodOpaque(ModuleId m) => db.getPref(m.prefKey);
  @rawPrefOpaqueAccess
  Future<String?> opaqueOverExact(String argA) => db.getPref(argA);
  @rawPrefAccess
  Future<String?> overOpaque(ModuleId argB) => goodOpaque(argB);
  Future<String?> callsOpaque() => goodOpaque(ModuleId.video);
}
''';
      final String path = t.writePackageFile('lib/src/models/wraps.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'arg1', occurrence: 1),
        t.lintAt(src, 'arg2', occurrence: 1),
        t.lintAt(src, 'loc3', occurrence: 1),
        // `all` 为真时读整表、与键实参无关（wave1j must-fix 2）：推成 opaque，报在那处读上。
        t.lintAt(src, 'getPrefsByPrefix', occurrence: 2),
        t.lintAt(src, "'module_\${arg5}_enabled'"),
        t.lintAt(src, 'arg6.prefKey'),
        t.lintAt(src, 'arg8', occurrence: 1),
        t.lintAt(src, 'arg9', occurrence: 1),
        t.lintAt(src, 'argA', occurrence: 1),
        t.lintAt(src, 'argB', occurrence: 1),
        // opaque 原语调用处判不了键：常量实参也按不受限算。
        t.lintAt(src, 'goodOpaque', occurrence: 2),
      ]);
    },
    // 前缀语义经包装传递：标对了 `@rawPrefPrefixAccess` 的包装，下一层不带标记的调用方传
    // 空串 / 门状态键前缀 → 红（与直接调前缀原语同一判据）；不相交的键族不报。
    'prefixWrapper_secondLevelCallers': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_core/fushi_core.dart';

final List<ModuleId> modules = ModuleId.values;

class Server {
  Server(this.db);
  final FushiDatabase db;

  @rawPrefPrefixAccess
  Future<Map<String, String>> rawByPrefix(String prefix) =>
      db.getPrefsByPrefix(prefix);

  Future<Map<String, String>> everything() => rawByPrefix('');
  Future<Map<String, String>> moduleFlags() => rawByPrefix('module_');
  Future<Map<String, String>> safe() => rawByPrefix('safe_');
}
''';
      final String path = t.writePackageFile('lib/src/models/server.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'rawByPrefix', occurrence: 1),
        t.lintAt(src, 'rawByPrefix', occurrence: 2),
      ]);
    },
    // 复审 wave1h nit：整体不是常量的键里，分支（条件 / `??` / switch 表达式）上的常量
    // 同样过门状态键判据；各分支都受限时，选分支的条件来自调用方也不算交出。
    'branchConstants_checked': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_core/fushi_core.dart';

final List<ModuleId> modules = ModuleId.values;

const String kVideoDurationPrefPrefix = 'video_duration_';

class Branches {
  Branches(this.db);
  final FushiDatabase db;

  Future<Map<String, String>> wholeTable() {
    final bool all = DateTime.now().hashCode.isEven;
    return db.getPrefsByPrefix(all ? '' : kVideoDurationPrefPrefix);
  }
  Future<String?> gateBranch(bool flag) =>
      db.getPref(flag ? 'module_video_enabled' : 'x_key');
  Future<Map<String, String>> nullish(String? cached) =>
      db.getPrefsByPrefix(cached ?? 'safe_');
  Future<String?> switched(int n) =>
      db.getPref(switch (n) { 0 => 'a_key', _ => 'module_video_enabled' });
  Future<String?> bothBounded(bool flag) =>
      db.getPref(flag ? 'a_key' : 'b_key');
  Future<Map<String, String>> localBranch(bool flag) {
    final String p = flag ? 'safe_' : 'resume_';
    return db.getPrefsByPrefix(p);
  }
}
''';
      final String path = t.writePackageFile(
        'lib/src/models/branches.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'getPrefsByPrefix', occurrence: 0),
        // 'getPref' 的第 1 / 3 处（第 0 / 2 处是 getPrefsByPrefix 的开头）。
        t.lintAt(src, 'getPref', occurrence: 1),
        t.lintAt(src, 'getPrefsByPrefix', occurrence: 1),
        t.lintAt(src, 'getPref', occurrence: 3),
      ]);
    },
    // 复审 wave1i must-fix 1：带标记成员的键参数可省略（有默认值）或可空时，省略实参 / 传
    // null 实际读的键（默认值 `''` 整表、默认门状态键、体内 `?? ''` 补上的键）调用处看不到
    // → 声明处报 misdeclared，要求键参数必填且非空（调用处于是总能看到完整的键）。
    // 复审的两条变异原样写进来：`mutDump()` / `mutGate2()` 的读在声明处被拦下。
    'optionalOrNullableKeyParams_misdeclared': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_core/fushi_core.dart';

final List<ModuleId> modules = ModuleId.values;

class Opt {
  Opt(this.db);
  final FushiDatabase db;

  @rawPrefPrefixAccess
  Future<Map<String, String>> mutAll([String pa = '']) =>
      db.getPrefsByPrefix(pa);
  @rawPrefAccess
  Future<String?> mutKey({String pc = 'module_video_enabled'}) =>
      db.getPref(pc);
  @rawPrefPrefixAccess
  Future<Map<String, String>> mutNullable(String? pn) =>
      db.getPrefsByPrefix(pn ?? '');
  @rawPrefAccess
  Future<String?> goodRequired(String pr) => db.getPref(pr);

  Future<Map<String, String>> mutDump() => mutAll();
  Future<String?> mutGate2() => mutKey();
}
''';
      final String path = t.writePackageFile('lib/src/models/opt.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, "String pa = ''"),
        t.lintAt(src, "String pc = 'module_video_enabled'"),
        t.lintAt(src, 'String? pn'),
        // `pn ?? ''` 的 `''` 分支读整表、不由键实参决定（wave1j must-fix 2）→ 推成 opaque。
        t.lintAt(src, 'getPrefsByPrefix', occurrence: 1),
      ]);
    },
    // 复审 wave1i must-fix 2 + nit：值流里来源认不出的局部（复合赋值 `k += …`、模式声明的
    // 变量、交给别处调用的闭包的形参）按「未知 = 不安全」推成 opaque，标确切 / 前缀 → 红；
    // 局部先原样、再在变形式里引用自己（`k = '\${k}_x'`）同样算变形。直接调用的闭包按实参
    // 追（语义一致不报；不带标记的成员经它把调用方的键交出 → 红）。局部函数可选形参的
    // 来源是默认值：默认门状态键 → 红，默认不相交的键 → 不报。正确标 opaque 的包装不报，
    // 它的调用方一律按不受限算。
    'unknownSources_derivedOpaque': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_core/fushi_core.dart';

final List<ModuleId> modules = ModuleId.values;

class Unk {
  Unk(this.db);
  final FushiDatabase db;

  @rawPrefAccess
  Future<String?> mutEnabled(String pb) {
    String kb = pb;
    kb += '_enabled';
    return db.getPref(kb);
  }
  Future<String?> mutGate() => mutEnabled('module_video');
  @rawPrefAccess
  Future<String?> mutPattern(String pp) {
    final (String kp, int _) = (pp, 0);
    return db.getPref(kp);
  }
  @rawPrefAccess
  Future<String?> mutSelf(String ps) {
    String ks = ps;
    ks = '\${ks}_enabled';
    return db.getPref(ks);
  }
  @rawPrefPrefixAccess
  Iterable<Future<Map<String, String>>> mutMapped(String pm) =>
      <String>[pm].map((String km) => db.getPrefsByPrefix(km));
  @rawPrefAccess
  Future<String?> goodIife(String pi) => ((String ki) => db.getPref(ki))(pi);
  Future<String?> iifeUnmarked(String qi) =>
      ((String kq) => db.readKey(kq))(qi);
  Future<String?> localDefault() {
    Future<String?> read([String kd = 'module_video_enabled']) =>
        db.readKey(kd);
    return read();
  }
  Future<String?> localDefaultSafe() {
    Future<String?> read([String ke = 'safe_key']) => db.readKey(ke);
    return read();
  }
  @rawPrefOpaqueAccess
  Future<String?> goodCompound(String pg) {
    String kg = pg;
    kg += '_enabled';
    return db.getPref(kg);
  }
  Future<String?> callsGoodCompound() => goodCompound('module_video');
}
''';
      final String path = t.writePackageFile('lib/src/models/unk.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'kb', occurrence: 2),
        t.lintAt(src, 'kp', occurrence: 1),
        t.lintAt(src, 'ks', occurrence: 3),
        t.lintAt(src, 'km', occurrence: 1),
        // 交给 `.map` 的闭包自己也是交出面（外层带标记照查）：km 来源认不出 → 不受限。
        t.lintAt(src, 'getPrefsByPrefix', occurrence: 0),
        t.lintAt(src, 'readKey', occurrence: 0),
        t.lintAt(src, 'readKey', occurrence: 1),
        t.lintAt(src, 'goodCompound', occurrence: 1),
      ]);
    },
    // 复审 wave1j must-fix 1：闭包形参的实参看不到（交给 `.map(...)`、存进局部再调用、交给
    // 别的对象）时，两遍分析走同一张来源表、同一个「认不出 = 不安全」判据：未标注成员按
    // 不受限报（复审变异 zBulk / zVar 原样写进来），带标记成员推成 opaque。常量列表上的
    // `.map` 同样报——已知误报，闭包实参看不到，宁严勿漏（改读固定键或打标记）。同类：
    // 函数字面量自己就是交出面，外层是 void 成员 / 构造函数也照样报；键受限、只在本体内
    // 按常量调用的局部函数不报。
    'unknownClosureSources_unbounded': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';

class Holder {
  Holder(this.read);
  final Future<String?> Function(String) read;
}

class Clo {
  Clo(this.db);
  final FushiDatabase db;
  static const List<String> kConstList = <String>['safe_a', 'safe_b'];

  Future<List<Map<String, String>>> zBulk(List<String> qs) =>
      Future.wait(qs.map((String k1) => db.getPrefsByPrefix(k1)));
  Future<String?> zVar(String q2) {
    final Future<String?> Function(String) g = (String k2) => db.readKey(k2);
    return g(q2);
  }
  Holder zHolder() => Holder((String k3) => db.readKey(k3));
  Iterable<Future<String?>> zConst() =>
      kConstList.map((String k4) => db.readKey(k4));
  @rawPrefAccess
  Future<String?> zVarMarked(String q5) {
    final Future<String?> Function(String) h = (String k5) => db.readKey(k5);
    return h(q5);
  }
  void zVoidAttach(List<Holder> sink) {
    sink.add(Holder((String k6) => db.readKey(k6)));
  }
  void zVoidBounded(List<Holder> sink) {
    sink.add(Holder((String k8) => db.readKey('safe_k')));
  }
  void zVoidLocalOnly() {
    Future<String?> r(String k9) => db.readKey(k9);
    r('safe_x');
  }
}

class Wired {
  Wired(FushiDatabase db) : reader = Holder((String k7) => db.readKey(k7));
  final Holder reader;
}
''';
      final String path = t.writePackageFile('lib/src/models/clo.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'getPrefsByPrefix'),
        t.lintAt(src, 'readKey', occurrence: 0),
        t.lintAt(src, 'readKey', occurrence: 1),
        t.lintAt(src, 'readKey', occurrence: 2),
        t.lintAt(src, 'k5', occurrence: 1),
        // 外层带标记不豁免字面量：存进局部的闭包按自己的交出面同样报。
        t.lintAt(src, 'readKey', occurrence: 3),
        // 外层成员返回 void / 是构造函数也一样：闭包本身经实参 / 字段交出去。
        t.lintAt(src, 'readKey', occurrence: 4),
        t.lintAt(src, 'readKey', occurrence: 7),
      ]);
    },
    // 复审 wave1j must-fix 2：带标记成员有键参数时调用处只按键实参判它，体内键不由形参决定
    // 的读（整表前缀 `''`、门状态键、实例成员）调用处看不到 → 推成 opaque，标确切 / 前缀 →
    // misdeclared（复审变异 zIgnore 原样写进来）。标 opaque 的同形成员（`exportAll`）不报，
    // 它的常量调用方按不受限报。体内另读受限常量键、整份快照只在内部按形参取一项的不报。
    'markedNonParameterReads_derivedOpaque': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/models/preferences_repository.dart';

class Ign {
  Ign(this.db, this.repo);
  final FushiDatabase db;
  final PreferencesRepository repo;
  String current = 'x';

  @rawPrefAccess
  Future<Map<String, String>> zIgnore(String p3) => db.getPrefsByPrefix('');
  Future<Map<String, String>> zIgnoreCaller() => zIgnore('safe_x');
  @rawPrefPrefixAccess
  Future<String?> zGateKey(String p4) => db.readKey('module_video_enabled');
  @rawPrefAccess
  Future<String?> zField(String p5) async =>
      (await db.readKey(p5)) ?? await db.readKey(current);
  @rawPrefOpaqueAccess
  Future<Map<String, String>> exportAll(String format) =>
      db.getPrefsByPrefix('');
  Future<Map<String, String>> exportCaller() => exportAll('json');
  @rawPrefAccess
  Future<String?> goodSafeConst(String p6) async =>
      (await db.readKey(p6)) ?? await db.readKey('safe_default');
  @rawPrefAccess
  String? goodSnapshot(String p7) {
    final Map<String, String> all = repo.prefsSnapshot;
    return all[p7];
  }
  // 复审 wave1k nit：经别的接收者直接查整表不是最底层原语，照算 → 推成 opaque。
  @rawPrefPrefixAccess
  Future<List<PreferenceRow>> zForeignTable(String p8) =>
      db.select(db.preferences).get();
}

// 最底层原语：经 `this` 把自己类上的整表句柄交给 `select`，按什么键查写在 SQL 构造式里，
// 静态判不了（规则文档的边界，由数据库层的行为用例守），语义就是它的标记。
class OwnDb extends FushiDatabase {
  @rawPrefPrefixAccess
  Future<List<PreferenceRow>> bottomImplicit(String p9) =>
      select(preferences).get();
  @rawPrefPrefixAccess
  Future<List<PreferenceRow>> bottomExplicit(String p10) =>
      select(this.preferences).get();
}
''';
      final String path = t.writePackageFile('lib/src/models/ign.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'getPrefsByPrefix', occurrence: 0),
        t.lintAt(src, 'readKey', occurrence: 0),
        t.lintAt(src, 'readKey', occurrence: 2),
        t.lintAt(src, 'exportAll', occurrence: 1),
        t.lintAt(src, 'preferences', occurrence: 1),
      ]);
    },
    // 复审 wave1k must-fix：带标记成员体内的函数字面量同样是交出面——外层标记只约束外层的
    // 调用处，经交出的闭包发生的读调用处数不到。复审变异 zMV0（无形参的标记成员把任意键
    // 闭包交给字段）、zMW（标记成员把交出整份快照的闭包交给字段）原样写进来，均报。字面量
    // 只读受限常量键、或只转外层带标记成员自己的键形参的不报。
    'markedLiteralSurfaces_checked': (RawPrefAccessTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/models/preferences_repository.dart';

class Holder {
  Holder(this.read);
  final Future<String?> Function(String) read;
}

class Mk {
  Mk(this.db, this.repo);
  final FushiDatabase db;
  final PreferencesRepository repo;
  final List<Holder> sink = <Holder>[];
  final List<Map<String, String> Function()> sink2 =
      <Map<String, String> Function()>[];
  final List<Future<String?> Function()> sink3 =
      <Future<String?> Function()>[];

  @rawPrefAccess
  Future<String?> zMV0() {
    sink.add(Holder((String kb) => db.readKey(kb)));
    return db.readKey('safe_y');
  }
  @rawPrefAccess
  Future<String?> zMW(String p) {
    sink2.add(() => repo.prefsSnapshot);
    return db.readKey(p);
  }
  @rawPrefAccess
  Future<String?> goodConstLiteral(String q) {
    sink3.add(() => db.readKey('safe_z'));
    return db.readKey(q);
  }
  @rawPrefAccess
  Future<String?> goodForwardOwnKey(String r) {
    sink3.add(() => db.readKey(r));
    return db.readKey(r);
  }
}
''';
      final String path = t.writePackageFile('lib/src/models/mk.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'readKey', occurrence: 0),
        t.lintAt(src, 'prefsSnapshot', occurrence: 0),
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
  Future<String?> readKey(String key) async => null;
  @rawPrefPrefixAccess
  Future<Map<String, String>> getPrefsByPrefix(String prefix) async =>
      <String, String>{};
  @rawPrefPrefixAccess
  Future<List<PreferenceRow>> getPrefRowsByPrefix(String prefix) async =>
      <PreferenceRow>[];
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
