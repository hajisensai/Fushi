import 'package:fushi_lints/src/ledger/process_entry_claims_scratch_session.dart';
import 'package:fushi_lints/src/rules/process_entry_claims_scratch_session.dart';
import 'package:test/test.dart' show expect, isEmpty, test;

import 'rule_test_base.dart';

void main() {
  defineRuleTests<AppEntryTest>(
    AppEntryTest.new,
    <String, RuleCase<AppEntryTest>>{
      'entryPoint_withoutInstaller_reported': (AppEntryTest t) async {
        const String src = '''
@pragma('vm:entry-point')
void popupMain() {}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "@pragma('vm:entry-point')"),
        ]);
      },
      // 入口按解析出的注解常量认：双引号、常量引用、带 options 的写法都是入口。
      'entryPoint_doubleQuoted_reported': (AppEntryTest t) async {
        const String src = '''
@pragma("vm:entry-point")
void popupMain() {}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, '@pragma("vm:entry-point")'),
        ]);
      },
      'entryPoint_constReference_reported': (AppEntryTest t) async {
        const String src = '''
const String kEntry = 'vm:entry-point';
const pragma kEntryPoint = pragma(kEntry);

@kEntryPoint
void popupMain() {}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, '@kEntryPoint'),
        ]);
      },
      'entryPoint_withOptions_reported': (AppEntryTest t) async {
        const String src = '''
@pragma('vm:entry-point', 'call')
void popupMain() {}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "@pragma('vm:entry-point', 'call')"),
        ]);
      },
      'entryPoint_installsInsideClosure_clean': (AppEntryTest t) async {
        await t.assertNoDiagnostics('''
import 'src/engine_bindings.dart';

void runZoned(void Function() body) => body();

@pragma('vm:entry-point')
void popupMain() {
  runZoned(() {
    installEntryPointHostBindings();
  });
}
''');
      },
      'claimAlone_notEnoughInApp': (AppEntryTest t) async {
        // app 的入口要走宿主装配（引擎数据根 / 日志也要装，BUG-4940），只认领不够。
        const String src = '''
import 'package:fushi_core/src/utils/scratch_root.dart';

@pragma('vm:entry-point')
void popupMain() {
  claimScratchSession();
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "@pragma('vm:entry-point')"),
        ]);
      },
      'sameNameOtherLibrary_reported': (AppEntryTest t) async {
        const String src = '''
void installEntryPointHostBindings() {}

@pragma('vm:entry-point')
void popupMain() {
  installEntryPointHostBindings();
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "@pragma('vm:entry-point')"),
        ]);
      },
      'installAfterRunApp_reported': (AppEntryTest t) async {
        const String src = '''
import 'src/engine_bindings.dart';

void runApp(Object app) {}

@pragma('vm:entry-point')
void popupMain() {
  runApp(0);
  installEntryPointHostBindings();
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "@pragma('vm:entry-point')"),
        ]);
      },
      'forwarderToEntryPoint_clean': (AppEntryTest t) async {
        t.writePackageFile('lib/popup_main.dart', '''
import 'src/engine_bindings.dart';

@pragma('vm:entry-point')
void popupMain() {
  installEntryPointHostBindings();
}
''');
        await t.assertNoDiagnostics('''
import '../popup_main.dart' as popup;

@pragma('vm:entry-point')
void popupMain() {
  popup.popupMain();
}
''');
      },
      'mainCallingSharedAppMain_clean': (AppEntryTest t) async {
        t.writePackageFile('lib/app_main.dart', '''
import 'src/engine_bindings.dart';

void runFushiApp() {
  installEntryPointHostBindings();
}
''');
        await t.assertNoDiagnostics('''
import '../app_main.dart';

void prepare() {}

void main() {
  prepare();
  runFushiApp();
}
''');
      },
      'sharedAppMain_withoutInstaller_reported': (AppEntryTest t) async {
        const String src = 'void runFushiApp() {}\n';
        final String path = t.writePackageFile('lib/app_main.dart', src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, '()'),
        ]);
      },
      'mainCallingSameNameElsewhere_reported': (AppEntryTest t) async {
        const String src = '''
void runFushiApp() {}

void main() {
  runFushiApp();
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "()", occurrence: 1),
        ]);
      },
      'forwarderToPlainFunction_reported': (AppEntryTest t) async {
        const String src = '''
void helper() {}

@pragma('vm:entry-point')
void popupMain() {
  helper();
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "@pragma('vm:entry-point')"),
        ]);
      },
      'main_inApp_reported': (AppEntryTest t) async {
        const String src = '''
void main() {}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, '()'),
        ]);
      },
      'otherPragma_and_plainFunction_clean': (AppEntryTest t) async {
        await t.assertNoDiagnostics('''
@pragma('vm:prefer-inline')
void fast() {}

void notAnEntry() {}
''');
      },
      'testDirectory_notInScope': (AppEntryTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
void main() {}
''');
        await t.assertNoDiagnosticsInFile(path);
      },
    },
  );
  defineRuleTests<ServerEntryTest>(
    ServerEntryTest.new,
    <String, RuleCase<ServerEntryTest>>{
      'binMain_withoutClaim_reported': (ServerEntryTest t) async {
        const String src = '''
Future<void> main(List<String> args) async {}
''';
        final String path = t.writePackageFile('bin/fushi_server.dart', src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, '(List<String> args)'),
        ]);
      },
      'binMain_claims_clean': (ServerEntryTest t) async {
        final String path = t.writePackageFile('bin/fushi_server.dart', '''
import 'package:fushi_core/src/utils/scratch_root.dart';

Future<void> main(List<String> args) async {
  claimScratchSession();
}
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'libMain_isNotAProcessEntry': (ServerEntryTest t) async {
        await t.assertNoDiagnostics('''
void main() {}
''');
      },
      'libEntryPoint_needsClaim': (ServerEntryTest t) async {
        const String src = '''
@pragma('vm:entry-point')
void worker() {}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "@pragma('vm:entry-point')"),
        ]);
      },
    },
  );

  test('没有豁免', () {
    expect(ProcessEntries.ledger.allowances, isEmpty);
  });
}

const String _scratchRoot = '''
void claimScratchSession() {}
''';

/// app（`fushi/`）：宿主装配在 `lib/src/engine_bindings.dart`。
class AppEntryTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = ProcessEntryClaimsScratchSession();
    newPackage('fushi_core')
        .addFile('lib/src/utils/scratch_root.dart', _scratchRoot);
    super.setUp();
    writePackageFile(
      'lib/src/engine_bindings.dart',
      'void installEntryPointHostBindings() {}\n',
    );
  }
}

/// 无头服务端（`packages/fushi_server`）。
class ServerEntryTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_server';

  @override
  void setUp() {
    rule = ProcessEntryClaimsScratchSession();
    newPackage('fushi_core')
        .addFile('lib/src/utils/scratch_root.dart', _scratchRoot);
    super.setUp();
  }
}
