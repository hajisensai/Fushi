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
          t.lintAt(src, 'isReadonly'),
        ]);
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
          t.lintAt(src, 'writeGate'),
          t.lintAt(src, 'isReadonly'),
          t.lintAt(src, 'isAvailable'),
          t.lintAt(src, 'hostPlatform'),
          t.lintAt(src, 'isAndroid'),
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
    newPackage('fushi')
      ..addFile('lib/src/models/module_id.dart', '''
class ModuleVisibility {
  bool isEnabled(int m) => true;
}
''')
      ..addFile('lib/src/models/app_model.dart', '''
import 'package:fushi_core/fushi_core.dart';
import 'module_id.dart';

class AppModel {
  ModuleVisibility get moduleVisibility => ModuleVisibility();
  FushiDatabase get database => FushiDatabase();
}
''')
      ..addFile('lib/src/models/store_compliance.dart', '''
enum StoreRestrictedCapability {
  downloads;

  bool get isAvailable => true;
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
