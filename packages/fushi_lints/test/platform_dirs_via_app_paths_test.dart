import 'package:analyzer/error/error.dart' show DiagnosticCode;
// mock SDK 缺成员时要忽略的那条诊断只在实现库里有名字。
// ignore: implementation_imports
import 'package:analyzer/src/diagnostic/diagnostic.dart' as diag;
import 'package:fushi_lints/src/ledger/platform_dirs_via_app_paths.dart';
import 'package:fushi_lints/src/ratchet.dart' show Allowance;
import 'package:fushi_lints/src/rules/platform_dirs_via_app_paths.dart';
import 'package:test/test.dart' show expect, isEmpty, test;

import 'rule_test_base.dart';

void main() {
  defineRuleTests<PlatformDirsViaAppPathsTest>(
    PlatformDirsViaAppPathsTest.new,
    <String, RuleCase<PlatformDirsViaAppPathsTest>>{
      'call_reported': (PlatformDirsViaAppPathsTest t) async {
        const String src = '''
import 'package:path_provider/path_provider.dart';

Future<Object> f() => getTemporaryDirectory();
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'getTemporaryDirectory();'.replaceAll('();', '')),
        ]);
      },
      'tearOff_and_prefix_reported': (PlatformDirsViaAppPathsTest t) async {
        const String src = '''
import 'package:path_provider/path_provider.dart' as pp;

Future<Object> Function() resolver = pp.getApplicationDocumentsDirectory;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'getApplicationDocumentsDirectory'),
        ]);
      },
      'showCombinator_docComment_clean': (PlatformDirsViaAppPathsTest t) async {
        await t.assertNoDiagnostics('''
// ignore: unused_import
import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;

/// Unlike [getTemporaryDirectory], this follows the data root.
void f() {}
''');
      },
      'testDirectory_notInScope': (PlatformDirsViaAppPathsTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
import 'package:path_provider/path_provider.dart';

Future<Object> f() => getTemporaryDirectory();
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_exactCount_clean': (PlatformDirsViaAppPathsTest t) async {
        final String path = t.writePackageFile(_platformFallback, '''
import 'package:path_provider/path_provider.dart';

Future<Object> Function()? resolver;
void install() => resolver ??= getApplicationDocumentsDirectory;
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_isPerFunction': (PlatformDirsViaAppPathsTest t) async {
        const String src = '''
import 'package:path_provider/path_provider.dart';

Future<Object> Function()? resolver;
void install() => resolver ??= getApplicationDocumentsDirectory;
Future<Object> temp() => getTemporaryDirectory();
''';
        final String path = t.writePackageFile(_platformFallback, src);
        // 只登记了 getApplicationDocumentsDirectory：别的函数没有额度。
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'getTemporaryDirectory'),
        ]);
      },
      'allowance_unused_isStale': (PlatformDirsViaAppPathsTest t) async {
        final String path = t.writePackageFile(_platformFallback, '''
void install() {}
''');
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
    },
  );
  defineRuleTests<PlatformDirsInPackagesTest>(
    PlatformDirsInPackagesTest.new,
    <String, RuleCase<PlatformDirsInPackagesTest>>{
      'packageLib_notInScope': (PlatformDirsInPackagesTest t) async {
        await t.assertNoDiagnostics('''
import 'package:path_provider/path_provider.dart';

Future<Object> f() => getTemporaryDirectory();
''');
      },
    },
  );
  defineRuleTests<SystemTempInAppTest>(
    SystemTempInAppTest.new,
    <String, RuleCase<SystemTempInAppTest>>{
      'prefixedAccess_reported': (SystemTempInAppTest t) async {
        const String src = '''
import 'dart:io';

Object f() => Directory.systemTemp;
''';
        await t.assertSystemTempReported(src, 'systemTemp');
      },
      'importPrefix_reported': (SystemTempInAppTest t) async {
        const String src = '''
import 'dart:io' as io;

Object f() => io.Directory.systemTemp;
''';
        await t.assertSystemTempReported(src, 'systemTemp');
      },
      'docComment_and_otherMember_clean': (SystemTempInAppTest t) async {
        await t.assertNoDiagnostics('''
import 'dart:io';

class Paths {
  static Object get systemTemp => 0;
}

/// Not [Directory.systemTemp]: this one belongs to Fushi.
Object f() => Paths.systemTemp;
Object g() => Directory('x');
''');
      },
    },
  );
  defineRuleTests<SystemTempInEngineTest>(
    SystemTempInEngineTest.new,
    <String, RuleCase<SystemTempInEngineTest>>{
      'enginePackage_inScope': (SystemTempInEngineTest t) async {
        const String src = '''
import 'dart:io';

Object f() => Directory.systemTemp;
''';
        await t.assertSystemTempReported(src, 'systemTemp');
      },
    },
  );
  defineRuleTests<SystemTempEntryTest>(
    SystemTempEntryTest.new,
    <String, RuleCase<SystemTempEntryTest>>{
      'entryFile_uncounted_restOfPackage_reported':
          (SystemTempEntryTest t) async {
            const String src = '''
import 'dart:io';

Object f() => Directory.systemTemp;
''';
            final String entry = t.writePackageFile(
              'lib/src/utils/scratch_root.dart',
              src,
            );
            final String other = t.writePackageFile(
              'lib/src/utils/other.dart',
              src,
            );
            await t.assertSystemTempReportedInFile(entry, src, null);
            await t.assertSystemTempReportedInFile(other, src, 'systemTemp');
          },
    },
  );

  test('入口文件就是账里登记的那一个，且不带豁免额度', () {
    expect(PlatformDirs.ledger.uncounted[PlatformDirs.systemTempKind], <String>[
      PlatformDirs.systemTempEntry,
    ]);
    expect(
      PlatformDirs.exemptions.where(
        (Allowance a) => a.kind == PlatformDirs.systemTempKind,
      ),
      isEmpty,
      reason: 'Directory.systemTemp 没有豁免：临时文件一律落专属临时根',
    );
  });
}

const String _platformFallback =
    'lib/src/media/audiobook/audiobook_storage_platform.dart';

const String _pathProvider = '''
class Directory {}
Future<Directory> getTemporaryDirectory() async => Directory();
Future<Directory> getApplicationDocumentsDirectory() async => Directory();
''';

class PlatformDirsViaAppPathsTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = PlatformDirsViaAppPaths();
    newPackage('path_provider')
        .addFile('lib/path_provider.dart', _pathProvider);
    super.setUp();
  }
}

/// 测试用的 mock SDK 里 `Directory` 没有 `systemTemp`：分析器会另报一条
/// 「没有这个静态成员」（这里忽略它），规则靠限定它的 `Directory` 认出来（真实 SDK 上
/// 两条路都通）。
abstract class _SystemTempTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = PlatformDirsViaAppPaths();
    super.setUp();
  }

  @override
  List<DiagnosticCode> get ignoredDiagnosticCodes => <DiagnosticCode>[
    ...super.ignoredDiagnosticCodes,
    diag.undefinedStaticMemberReadNotFound,
  ];

  Future<void> assertSystemTempReported(String src, String needle) =>
      assertDiagnostics(src, <ExpectedDiagnostic>[lintAt(src, needle)]);

  /// [needle] 为 null = 这个文件里不报规则诊断。
  Future<void> assertSystemTempReportedInFile(
    String path,
    String src,
    String? needle,
  ) => assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
    if (needle != null) lintAt(src, needle),
  ]);
}

class SystemTempInAppTest extends _SystemTempTest {}

class SystemTempInEngineTest extends _SystemTempTest {
  @override
  String get packageDir => 'packages/fushi_engine';
}

class SystemTempEntryTest extends _SystemTempTest {
  @override
  String get packageDir => 'packages/fushi_core';
}

class PlatformDirsInPackagesTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_platform';

  @override
  void setUp() {
    rule = PlatformDirsViaAppPaths();
    newPackage('path_provider')
        .addFile('lib/path_provider.dart', _pathProvider);
    super.setUp();
  }
}
