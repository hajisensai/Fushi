import 'package:fushi_lints/src/rules/storage_write_access.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<StorageWriteAccessTest>(
    StorageWriteAccessTest.new,
    <String, RuleCase<StorageWriteAccessTest>>{
      'gatedOpen_clean': (StorageWriteAccessTest t) async {
        await t.assertNoDiagnostics('''
import 'package:fushi_core/fushi_core.dart';

FushiDatabase f(StorageReadonlyAuthority a) =>
    FushiDatabase.open('d', access: StorageWriteAccess.gated(a));
''');
      },
      'exemptOpen_reported': (StorageWriteAccessTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

FushiDatabase f() =>
    FushiDatabase.openFile('d', access: const StorageWriteAccess.exempt('x'));
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'FushiDatabase.openFile'),
        ]);
      },
      'accessViaVariable_reported': (StorageWriteAccessTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

FushiDatabase f(StorageReadonlyAuthority a) {
  final StorageWriteAccess access = StorageWriteAccess.gated(a);
  return FushiDatabase.openExecutor(Object(), access: access);
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'FushiDatabase.openExecutor'),
        ]);
      },
      'dotShorthandExempt_reported': (StorageWriteAccessTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

FushiDatabase f() => .open('d', access: .exempt('x'));
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, ".open('d', access: .exempt('x'))"),
        ]);
      },
      'tearOff_reported': (StorageWriteAccessTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Object open = FushiDatabase.open;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'FushiDatabase.open'),
        ]);
      },
      'testConstructors_reportedEvenWithAllowance':
          (StorageWriteAccessTest t) async {
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Object a() => FushiDatabase('d');
Object b() => FushiDatabase.atFile('f');
Object c = FushiDatabase.forTesting;
''';
            final String path = t.writePackageFile(_oneExemptOpen, src);
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, 'FushiDatabase'),
              t.lintAt(src, 'FushiDatabase.atFile'),
              t.lintAt(src, 'FushiDatabase.forTesting'),
              t.staleAllowance(),
            ]);
          },
      'authorityAndInstall_reported': (StorageWriteAccessTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Object f() {
  final StorageReadonlyAuthority a = StorageReadonlyAuthority(() => false);
  ManagedFileWrites.install(a);
  return ManagedFileWrites.install;
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'StorageReadonlyAuthority', occurrence: 1),
          t.lintAt(src, 'install'),
          t.lintAt(src, 'install', occurrence: 1),
        ]);
      },
      'allowance_exactCount_clean': (StorageWriteAccessTest t) async {
        final String path = t.writePackageFile(_oneExemptOpen, '''
import 'package:fushi_core/fushi_core.dart';

FushiDatabase f() =>
    FushiDatabase.open('d', access: const StorageWriteAccess.exempt('x'));
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_exceeded_reportsEach': (StorageWriteAccessTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

const StorageWriteAccess x = StorageWriteAccess.exempt('x');
FushiDatabase f() => FushiDatabase.open('d', access: x);
FushiDatabase g() => FushiDatabase.open('e', access: x);
''';
        final String path = t.writePackageFile(_oneExemptOpen, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'FushiDatabase.open'),
          t.lintAt(src, 'FushiDatabase.open', occurrence: 1),
        ]);
      },
      'allowance_unused_isStale': (StorageWriteAccessTest t) async {
        final String path = t.writePackageFile(_oneExemptOpen, 'void f() {}\n');
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
      'testDirectory_notInScope': (StorageWriteAccessTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
import 'package:fushi_core/fushi_core.dart';

Object a() => FushiDatabase('d');
''');
        await t.assertNoDiagnosticsInFile(path);
      },
    },
  );
}

/// 账里登记了恰好一处 exemptOpen 的文件（推荐包导出：独占自己新建的库文件）。
const String _oneExemptOpen = 'tool/pack/export_recommended_pack.dart';

const String _database = '''
import 'storage_write_gate.dart';

class FushiDatabase {
  FushiDatabase.open(String d, {required StorageWriteAccess access});
  FushiDatabase.openFile(String f, {required StorageWriteAccess access});
  FushiDatabase.openExecutor(Object e, {required StorageWriteAccess access});
  FushiDatabase(String d)
    : this.open(d, access: const StorageWriteAccess.exempt('t'));
  FushiDatabase.atFile(String f)
    : this.openFile(f, access: const StorageWriteAccess.exempt('t'));
  FushiDatabase.forTesting(Object e)
    : this.openExecutor(e, access: const StorageWriteAccess.exempt('t'));
}
''';

const String _gate = '''
class StorageReadonlyAuthority {
  StorageReadonlyAuthority(bool Function() isReadonly);
}

sealed class StorageWriteAccess {
  const StorageWriteAccess();
  const factory StorageWriteAccess.gated(StorageReadonlyAuthority a) = _Gated;
  const factory StorageWriteAccess.exempt(String reason) = _Exempt;
}

final class _Gated extends StorageWriteAccess {
  const _Gated(this.a);
  final StorageReadonlyAuthority a;
}

final class _Exempt extends StorageWriteAccess {
  const _Exempt(this.reason);
  final String reason;
}

abstract final class ManagedFileWrites {
  static void install(StorageReadonlyAuthority authority) {}
}
''';

class StorageWriteAccessTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = StorageWriteAccessRule();
    newPackage('fushi_core')
      ..addFile('lib/src/database/database.dart', _database)
      ..addFile('lib/src/database/storage_write_gate.dart', _gate)
      ..addFile('lib/fushi_core.dart', '''
export 'src/database/database.dart';
export 'src/database/storage_write_gate.dart';
''');
    super.setUp();
  }
}
