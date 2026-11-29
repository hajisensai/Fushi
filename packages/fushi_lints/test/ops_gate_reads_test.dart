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
          t.lintAt(src, "'migration_readonly_v1'"),
          t.lintAt(src, "'migration_readonly_' + 'v1'"),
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
          t.lintAt(src, "'module_video_enabled'"),
          t.lintAt(src, 'prefKey'),
          t.lintAt(src, 'moduleVisibility'),
        ]);
      },
      'otherPrefKeys_notCounted': (OpsGateReadsTest t) async {
        final String path = t.writePackageFile(_handler, '''
import 'package:fushi/src/models/app_model.dart';

Object? f(AppModel app) => app.prefsRepo.getPref('video_volume');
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
      ..addFile('lib/src/database/storage_write_gate.dart', '''
class StorageWriteGate {
  bool get isReadonly => false;
}
''')
      ..addFile('lib/src/database/database.dart', '''
import 'storage_write_gate.dart';

class FushiDatabase {
  final StorageWriteGate writeGate = StorageWriteGate();
}
''')
      ..addFile('lib/fushi_core.dart', '''
export 'src/database/database.dart';
export 'src/database/storage_write_gate.dart';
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
      ..addFile('lib/src/models/preferences_repository.dart', '''
import 'module_id.dart';

class PreferencesRepository {
  Object? getPref(String key) => null;
  bool moduleEnabled(ModuleId module) => getPref(module.prefKey) == true;
}
''')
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
