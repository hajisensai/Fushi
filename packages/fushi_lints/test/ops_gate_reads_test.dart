import 'package:fushi_lints/src/rules/ops_gate_reads.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<OpsGateReadsTest>(
    OpsGateReadsTest.new,
    <String, RuleCase<OpsGateReadsTest>>{
      'declaredGate_clean': (OpsGateReadsTest t) async {
        final String path = t.writePackageFile(_handler, '''
import 'package:fushi/src/ops/op_gates.dart';

Object f(OpGates gates) => gates.module(1);
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'handlerReadThenThrow_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:fushi/src/models/app_model.dart';

void f(AppModel app) {
  if (!app.moduleVisibility.isEnabled(1)) throw 'off';
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'moduleVisibility'),
        ]);
      },
      'viaLocalVariableAndGatesAlias_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/ops/op_gates.dart';

void f(AppModel app, OpGates gates) {
  final v = app.moduleVisibility;
  final OpGates g = gates;
  final bool Function(int) on = g.isModuleOn;
  if (!v.isEnabled(1) || !on(2) || g.isReadonly) throw 'x';
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'moduleVisibility'),
          t.lintAt(src, 'isModuleOn'),
          t.lintAt(src, 'isEnabled'),
          t.lintAt(src, 'isReadonly'),
        ]);
      },
      // 复审变异 A：经 `gates` 别名与局部布尔转手读只读后拒绝。
      'readonlyViaAliasAndLocalBool_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:fushi/src/ops/op_gates.dart';

void f(OpGates gates) {
  final OpGates g = gates;
  final bool ro = g.isReadonly;
  if (ro) throw 'readonly';
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'isReadonly'),
        ]);
      },
      // 复审变异 B：经偏好仓库直读模块开关后拒绝（手写模块门）。
      'moduleViaPrefsRepo_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';

void f(AppModel app) {
  if (!app.prefsRepo.moduleEnabled(ModuleId.video)) throw 'off';
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'moduleEnabled'),
        ]);
      },
      // 复审变异 C：直读只读偏好后拒绝（手写只读门）——键的字面量、拼出来的键、换名转手
      // 的常量、迁移页的读写口，都按值 / 元素认。
      'readonlyPrefDirectRead_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/migration/migration_readonly.dart';

const String alias = 'migration_' 'readonly_v1';

void f(AppModel app) {
  if (app.prefsRepo.getPref('migration_readonly_v1') == true) throw 'ro';
  if (app.prefsRepo.getPref('migration_readonly_' + 'v1') == true) throw 'ro';
  if (app.prefsRepo.getPref(alias) == true) throw 'ro';
  if (MigrationReadonlyPref.read(app.prefsRepo)) throw 'ro';
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, "'migration_' 'readonly_v1'"),
          t.lintAt(src, 'getPref', occurrence: 0),
          t.lintAt(src, "'migration_readonly_v1'"),
          t.lintAt(src, 'getPref', occurrence: 1),
          t.lintAt(src, "'migration_readonly_' + 'v1'"),
          t.lintAt(src, 'getPref', occurrence: 2),
          t.lintAt(src, 'alias', occurrence: 1),
          t.lint(src.indexOf('.read(') + 1, 'read'.length),
        ]);
      },
      // 模块开关键：字面量与 `ModuleId.prefKey` 拿去 `getPref` 都是手写模块门；
      // `ModuleVisibility` 的成员接在 `moduleVisibility` 之后只记一处。
      'moduleKeyAndVisibilityMembers_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';

void f(AppModel app) {
  if (app.prefsRepo.getPref('module_video_enabled') == false) throw 'off';
  if (app.prefsRepo.getPref(ModuleId.music.prefKey) == false) throw 'off';
  if (!app.moduleVisibility.isEnabled(1)) throw 'off';
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'getPref', occurrence: 0),
          t.lintAt(src, "'module_video_enabled'"),
          t.lintAt(src, 'getPref', occurrence: 1),
          t.lintAt(src, 'prefKey'),
          t.lintAt(src, 'moduleVisibility'),
        ]);
      },
      // 键无论怎么来：常量键也是原语直读（判据的底层来源收口后处理器里不直读偏好）。
      'otherPrefKeys_stillRawPrefRead': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:fushi/src/models/app_model.dart';

Object? f(AppModel app) => app.prefsRepo.getPref('video_volume');
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'getPref'),
        ]);
      },
      // 复审变异 X（wave1e）：非常量插值拼出模块开关键；以及键从 String 参数传进来。
      'nonConstantKeys_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:fushi/src/models/app_model.dart';

void f(AppModel app, String key, String module) {
  final String mx = module;
  if (app.prefsRepo.getPref('module_\${mx}_enabled') == false) throw 'off';
  if (app.prefsRepo.getPref(key) == true) throw 'ro';
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'getPref', occurrence: 0),
          t.lintAt(src, 'getPref', occurrence: 1),
        ]);
      },
      // 复审变异 Y（wave1e）：判据原语经 tear-off 存进局部函数变量再调。
      'moduleEnabledTearOff_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';

void f(AppModel app) {
  final bool Function(ModuleId) on = app.prefsRepo.moduleEnabled;
  if (!on(ModuleId.video)) throw 'off';
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'moduleEnabled'),
        ]);
      },
      // 自拟同类变体：接收者静态类型换成接口、原语 tear-off 进集合再经闭包调、键来自集合
      // 元素与闭包返回值、子类覆写原语——都由「引用解析到原语」同一个判据认。
      'primitiveThroughInterfaceCollectionAndClosure_reported':
          (OpsGateReadsTest t) async {
            const String src = '''
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_engine/foundation/pref_store.dart';

class Holder {
  Holder(this.read);
  final Object? Function(String) read;
}

class ScopedPrefs extends PreferencesRepository {
  @override
  Object? getPref(String key, {Object? defaultValue}) => null;
}

void f(AppModel app, List<String> keys, String a, String b, ScopedPrefs mine) {
  final PrefStore store = app.prefsRepo;
  if (store.getPref(a) == false) throw 'off';
  final List<Object? Function(String)> readers = <Object? Function(String)>[
    app.prefsRepo.getPref,
  ];
  final Holder holder = Holder(readers.first);
  String keyOf() => a + b;
  if (holder.read(keyOf()) == false) throw 'off';
  for (final String k in keys) {
    if (app.prefsRepo.containsKey(k)) throw 'set';
  }
  if (mine.getPref(b) == true) throw 'ro';
}
''';
            final String path = t.writePackageFile(_handler, src);
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, 'getPref', occurrence: 1),
              t.lintAt(src, 'getPref', occurrence: 2),
              t.lintAt(src, 'containsKey'),
              t.lintAt(src, 'getPref', occurrence: 3),
            ]);
          },
      // 自拟同类变体：主库的按键 / 前缀读偏好、偏好表本身；键是门状态键时另记那一类。
      'databasePrefPrimitives_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi_core/fushi_core.dart';

// 门状态键按被分析文件 import 闭包里的声明处取值（键的声明处不在闭包里时只剩原语那一处）。
Future<bool> f(FushiDatabase db, String key, ModuleId module) async {
  final Map<String, String> all = await db.getAllPrefs();
  if (all['module_video_enabled'] == 'false') return false;
  final Future<String?> Function(String) one = db.getPref;
  return await one(key) == null && identical(db.preferences, all);
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'getAllPrefs'),
          t.lintAt(src, "'module_video_enabled'"),
          t.lintAt(src, 'getPref'),
          t.lintAt(src, 'preferences'),
        ]);
      },
      // 复审变异 M1（wave1f）：整份快照按非常量键取模块开关；同类：快照经接口变量 / 字段 /
      // tear-off（getter 没有 tear-off，取 compareAndSetPrefs）/ 计算键转手，compareAndSet
      // 读持久化原值。都由声明处的 `@rawPrefAccess` 派生认出。
      'snapshotAndCompareAndSet_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';

class Box {
  Box(this.repo);
  final PreferencesRepository repo;
}

Future<void> f(AppModel app, String id) async {
  final String mxName = ModuleId.video.name;
  if (app.prefsRepo.prefsSnapshot['module_\${mxName}_enabled'] == 'false') {
    throw 'M1';
  }
  final Box box = Box(app.prefsRepo);
  final Map<String, String> all = box.repo.prefsSnapshot;
  if (all[id + '_enabled'] == 'false') throw 'off';
  final Future<bool> Function({
    required Map<String, String?> expectedRaw,
    required Map<String, Object?> updates,
  }) cas = app.prefsRepo.compareAndSetPrefs;
  if (await cas(expectedRaw: <String, String?>{id: 'false'}, updates: {})) {
    throw 'off';
  }
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'prefsSnapshot', occurrence: 0),
          t.lintAt(src, 'prefsSnapshot', occurrence: 1),
          t.lintAt(src, 'compareAndSetPrefs'),
        ]);
      },
      // 自拟同类变体：ops 外的包装方法带了标记，经它读同样算偏好直读（标记派生、按覆写查）；
      // 带标记的 `[]` 运算符按元素认。
      'annotatedWrapperAndOperator_reported': (OpsGateReadsTest t) async {
        t.writePackageFile('lib/src/models/wrap.dart', '''
import 'package:fushi_core/fushi_core.dart';

abstract class RawReader {
  @rawPrefAccess
  String? read(String key);
  @rawPrefAccess
  String? operator [](String key);
}

class Impl extends RawReader {
  @override
  String? read(String key) => null;
  @override
  String? operator [](String key) => null;
}
''');
        const String src = '''
import '../models/wrap.dart';

void f(Impl r, String k) {
  if (r.read('module_' + k) == 'false') throw 'off';
  if (r['module_' + k] == 'false') throw 'off';
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'read'),
          t.lintAt(src, "r['module_' + k]"),
        ]);
      },
      // 边界（规则文档写明）：`dynamic` 接收者解析不出元素，静态分析认不出；这类手写门
      // 由门回包的行为测试（route_gate_replies_test 对 develop 基线）守住。
      'dynamicReceiver_beyondStaticAnalysis': (OpsGateReadsTest t) async {
        final String path = t.writePackageFile(_handler, '''
import 'package:fushi/src/models/app_model.dart';

Object? f(AppModel app, String key) => (app.prefsRepo as dynamic).getPref(key);
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'readonlyStoreAndPlatform_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'dart:io';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/platform/host_platform.dart';

bool f(AppModel app) =>
    app.database.writeGate.isReadonly ||
    StoreRestrictedCapability.downloads.isAvailable ||
    hostPlatform.isIOS ||
    // ignore: deprecated_member_use (分析器自带的 mock SDK 只有这一个 isXxx)
    Platform.isAndroid;
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          // `writeGate.isReadonly` 是同一次读取，只记前一处。
          t.lintAt(src, 'writeGate'),
          t.lintAt(src, 'isAvailable'),
          t.lintAt(src, 'hostPlatform'),
          t.lintAt(src, 'isAndroid'),
        ]);
      },
      // 平台 / 合规判据的底层来源同样在读取面上（同一类漏网：经 `platformServices`、Flutter
      // 的 `defaultTargetPlatform`、合规文件的顶层判据转手）。
      'platformAndStoreSources_reported': (OpsGateReadsTest t) async {
        const String src = '''
import 'package:flutter/src/foundation/platform.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/platform/platform_services.dart';

void f(PlatformServices services) {
  if (services.isIOS) throw 'ios';
  if (defaultTargetPlatform == 1) throw 'p';
  if (!userConfiguredServersAvailable) throw 'store';
  if (StoreRestrictedCapability.downloads.index == 0) return;
}
''';
        final String path = t.writePackageFile(_handler, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'isIOS'),
          t.lintAt(src, 'defaultTargetPlatform', occurrence: 0),
          t.lintAt(src, 'userConfiguredServersAvailable'),
        ]);
      },
      'opGatesFile_uncounted': (OpsGateReadsTest t) async {
        final String path = t.writePackageFile(
          'lib/src/ops/op_gates.dart',
          _opGates,
        );
        await t.assertNoDiagnosticsInFile(path);
      },
      'outsideOps_notInScope': (OpsGateReadsTest t) async {
        final String path = t.writePackageFile('lib/src/pages/p.dart', '''
import 'package:fushi/src/models/app_model.dart';

bool f(AppModel app) => app.moduleVisibility.isEnabled(1);
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'otherIsAvailable_notCounted': (OpsGateReadsTest t) async {
        final String path = t.writePackageFile(_handler, '''
class OpAvailability {
  bool get isAvailable => true;
}

bool f(OpAvailability a) => a.isAvailable;
''');
        await t.assertNoDiagnosticsInFile(path);
      },
    },
  );
}

const String _handler = 'lib/src/ops/ctl_x_routes.dart';

/// 标记声明处（与 `packages/fushi_core/lib/src/prefs/raw_pref_access.dart` 同形）。
const String marker = '''
const RawPrefAccess rawPrefAccess = RawPrefAccess._(RawPrefKey.exact);

const RawPrefAccess rawPrefPrefixAccess = RawPrefAccess._(RawPrefKey.prefix);

const RawPrefAccess rawPrefOpaqueAccess = RawPrefAccess._(RawPrefKey.opaque);

enum RawPrefKey { exact, prefix, opaque }

final class RawPrefAccess {
  const RawPrefAccess._(this.key);

  final RawPrefKey key;
}
''';

const String _marker = marker;

/// 偏好仓库桩：原语读取面只由 `@rawPrefAccess` 标出（复审点名漏掉的 `prefsSnapshot`、
/// `compareAndSetPrefs` 也在内），规则里没有成员名单。
const String prefsRepo = '''
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/pref_store.dart';

import 'module_id.dart';

class PreferencesRepository implements PrefStore {
  @override
  Object? getPref(String key, {Object? defaultValue}) => null;
  @override
  Future<void> setPref(String key, Object? value) async {}
  @rawPrefAccess
  bool containsKey(String key) => false;
  @rawPrefAccess
  Map<String, String> get prefsSnapshot => const <String, String>{};
  @rawPrefAccess
  Future<bool> compareAndSetPrefs({
    required Map<String, String?> expectedRaw,
    required Map<String, Object?> updates,
  }) async => false;
  bool moduleEnabled(ModuleId module) => getPref(module.prefKey) == true;
}
''';

const String _prefsRepo = prefsRepo;

const String _opGates = '''
import 'package:fushi/src/models/app_model.dart';

class OpGates {
  OpGates(this.app);
  final AppModel app;
  bool isModuleOn(int m) => app.moduleVisibility.isEnabled(m);
  bool get isReadonly => app.database.writeGate.isReadonly;
  Object module(int m) => m;
}
''';

class OpsGateReadsTest extends FushiRuleTest {
  @override
  void setUp() {
    newPackage('fushi_core')
      ..addFile('lib/src/prefs/raw_pref_access.dart', _marker)
      ..addFile('lib/src/database/storage_write_gate.dart', '''
class StorageWriteGate {
  bool get isReadonly => false;
}
''')
      ..addFile('lib/src/database/database.dart', '''
import '../prefs/raw_pref_access.dart';
import 'storage_write_gate.dart';

@rawPrefAccess
class Preferences {}

class \$PreferencesTable extends Preferences {}

abstract class _\$FushiDatabase {
  final \$PreferencesTable preferences = \$PreferencesTable();
}

mixin _PrefsPart on _\$FushiDatabase {
  @rawPrefAccess
  Future<String?> getPref(String key) async => null;
  @rawPrefAccess
  Future<Map<String, String>> getAllPrefs() async => <String, String>{};
  Future<void> setPref(String key, String value) async {}
}

class FushiDatabase extends _\$FushiDatabase with _PrefsPart {
  final StorageWriteGate writeGate = StorageWriteGate();
}
''')
      ..addFile('lib/fushi_core.dart', '''
export 'src/database/database.dart';
export 'src/database/storage_write_gate.dart';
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
    newPackage('flutter').addFile('lib/src/foundation/platform.dart', '''
int get defaultTargetPlatform => 0;
''');
    newPackage('fushi')
      ..addFile('lib/src/models/module_id.dart', '''
enum ModuleId {
  video('module_video_enabled'),
  music('module_music_enabled');

  const ModuleId(this.prefKey);

  final String prefKey;
}

class ModuleVisibility {
  bool isEnabled(int m) => true;
}
''')
      ..addFile('lib/src/models/preferences_repository.dart', _prefsRepo)
      ..addFile('lib/src/migration/migration_readonly.dart', '''
import 'package:fushi/src/models/preferences_repository.dart';

const String _kMigrationReadonlyPrefKey = 'migration_readonly_v1';

abstract final class MigrationReadonlyPref {
  static bool read(PreferencesRepository prefs) =>
      prefs.getPref(_kMigrationReadonlyPrefKey) == true;
}
''')
      ..addFile('lib/src/models/app_model.dart', '''
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/migration/migration_readonly.dart';
import 'module_id.dart';
import 'preferences_repository.dart';

class AppModel {
  ModuleVisibility get moduleVisibility => ModuleVisibility();
  FushiDatabase get database => FushiDatabase();
  PreferencesRepository get prefsRepo => PreferencesRepository();
  bool get migrationReadonly => MigrationReadonlyPref.read(prefsRepo);
}
''')
      ..addFile('lib/src/models/store_compliance.dart', '''
enum StoreRestrictedCapability {
  downloads;

  bool get isAvailable => true;
}

bool get userConfiguredServersAvailable => true;
''')
      ..addFile('lib/src/platform/platform_services.dart', '''
class PlatformServices {
  final bool isIOS = false;
}
''')
      ..addFile('lib/src/platform/host_platform.dart', '''
class HostPlatform {
  bool get isIOS => false;
}

HostPlatform get hostPlatform => HostPlatform();
''')
      ..addFile('lib/src/ops/op_gates.dart', _opGates);
    rule = OpsGateReadsRule();
    super.setUp();
  }
}
