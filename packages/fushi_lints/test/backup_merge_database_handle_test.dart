import 'package:fushi_lints/src/rules/backup_merge_database_handle.dart';

import 'rule_test_base.dart';

/// 备份合并引擎里的文件（规则作用域内）。
const String _engine = 'lib/src/sync/backup_merge/engine.dart';

/// 引擎整库 import fushi_core（白名单只许按符号 show）。
const String _fushiCoreImport = "import 'package:fushi_core/fushi_core.dart';";

void main() {
  defineRuleTests<BackupMergeDatabaseHandleTest>(
    BackupMergeDatabaseHandleTest.new,
    <String, RuleCase<BackupMergeDatabaseHandleTest>>{
      'facadeOnly_clean': (BackupMergeDatabaseHandleTest t) async {
        await t.check('''
import 'package:fushi/src/sync/backup_merge_target.dart';

class Engine {
  Engine(this._target);
  final BackupMergeTarget _target;

  Future<void> run() => _target.insert('x');
}
''', <ExpectedDiagnostic>[]);
      },
      'databaseField_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

class Engine {
  Engine(this._db);
  final FushiDatabase _db;

  Future<void> run() => _db.customStatement('DELETE FROM media_links');
}
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, _fushiCoreImport),
          t.lintAt(src, 'FushiDatabase _db', length: 'FushiDatabase'.length),
          t.lintAt(src, '_db.custom', length: 3),
        ]);
      },
      'databaseParameter_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) => db.customStatement('x');
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, _fushiCoreImport),
          t.lintAt(src, 'FushiDatabase db', length: 'FushiDatabase'.length),
          t.lintAt(src, 'db.custom', length: 2),
        ]);
      },
      'getterOnOtherObject_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(Holder h) => h.db.customStatement('x');
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, _fushiCoreImport),
          t.lintAt(src, 'h.db'),
        ]);
      },
      'globalAccessor_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f() => globalDatabase.customStatement('x');
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, _fushiCoreImport),
          t.lintAt(src, 'globalDatabase'),
        ]);
      },
      'daoSubtype_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(Holder h) => h.dao.confirmMediaLink(1);
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, _fushiCoreImport),
          t.lintAt(src, 'h.dao'),
        ]);
      },
      'castBack_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(Object o) => (o as FushiDatabase).customStatement('x');
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, _fushiCoreImport),
          t.lintAt(src, '(o as FushiDatabase)'),
          t.lintAt(src, 'FushiDatabase'),
        ]);
      },
      'typeArgument_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

int f(List<FushiDatabase> xs) => xs.length;
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, _fushiCoreImport),
          t.lintAt(src, 'FushiDatabase'),
        ]);
      },
      'dynamicCall_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
Future<void> f(Object o) => (o as dynamic).customStatement('x');
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, "(o as dynamic).customStatement('x')"),
        ]);
      },
      'functionValueCall_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
void f(Function g) => g('DELETE FROM media_links');
''';
        await t.check(src, <ExpectedDiagnostic>[t.lintCall(src, 'g(')]);
      },
      // PR #4747 复审：自己内部持库、对外不露句柄类型的全局入口（整理书库的全局 runner、
      // appOpContext → AppModel），类型上看不出是数据库，只能在 import 这一步拦。
      'appGlobalEntryImport_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
import 'package:fushi/src/media/collections/library_organize_runner.dart';
import 'package:fushi/src/ops/app_op_context.dart';

Future<void> f() async {
  await runAutomaticLibraryOrganize(0);
  final Object? m = appOpContext?.appModel;
  print(m);
}
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(
            src,
            "import 'package:fushi/src/media/collections/"
            "library_organize_runner.dart';",
          ),
          t.lintAt(src, "import 'package:fushi/src/ops/app_op_context.dart';"),
        ]);
      },
      'namedImportShowingListedNames_clean':
          (BackupMergeDatabaseHandleTest t) async {
            await t.check('''
import 'package:fushi/src/models/preference_keys.dart'
    show kProfileFallbackIdPrefKey;

String f() => kProfileFallbackIdPrefKey;
''', <ExpectedDiagnostic>[]);
          },
      'namedImportWithoutShow_reported':
          (BackupMergeDatabaseHandleTest t) async {
            const String src = '''
import 'package:fushi/src/models/preference_keys.dart';

String f() => kProfileFallbackIdPrefKey;
''';
            await t.check(src, <ExpectedDiagnostic>[
              t.lintAt(
                src,
                "import 'package:fushi/src/models/preference_keys.dart';",
              ),
            ]);
          },
      'namedImportWithHide_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
import 'package:fushi/src/models/preference_keys.dart'
    hide kWorkProfileSessionPrefKey;

String f() => kProfileFallbackIdPrefKey;
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(
            src,
            "import 'package:fushi/src/models/preference_keys.dart'\n"
            '    hide kWorkProfileSessionPrefKey;',
          ),
        ]);
      },
      'namedImportShowingUnlistedName_reported':
          (BackupMergeDatabaseHandleTest t) async {
            const String src = '''
import 'package:fushi/src/models/preference_keys.dart'
    show kProfileFallbackIdPrefKey, kUnlistedPrefKey;

String f() => kProfileFallbackIdPrefKey + kUnlistedPrefKey;
''';
            await t.check(src, <ExpectedDiagnostic>[
              t.lintAt(
                src,
                "import 'package:fushi/src/models/preference_keys.dart'\n"
                '    show kProfileFallbackIdPrefKey, kUnlistedPrefKey;',
              ),
            ]);
          },
      'dartIoImport_reported': (BackupMergeDatabaseHandleTest t) async {
        const String src = '''
import 'dart:io';

Object f() => File('fushi.db');
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, "import 'dart:io';"),
        ]);
      },
      'partOfOutsideLibrary_reported': (BackupMergeDatabaseHandleTest t) async {
        t.writePackageFile('lib/src/sync/host.dart', '''
import 'package:fushi/src/ops/app_op_context.dart';

part 'backup_merge/engine.dart';
''');
        const String src = '''
part of '../host.dart';

Object? f() => appOpContext;
''';
        await t.check(src, <ExpectedDiagnostic>[
          t.lintAt(src, "part of '../host.dart';"),
        ]);
      },
      'outsideScope_clean': (BackupMergeDatabaseHandleTest t) async {
        final String path = t.writePackageFile('lib/src/sync/other.dart', '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) => db.customStatement('x');
''');
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[]);
      },
    },
  );
}

class BackupMergeDatabaseHandleTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = BackupMergeDatabaseHandleRule();
    newPackage('drift').addFile('lib/drift.dart', '''
abstract class DatabaseConnectionUser {
  Future<void> customStatement(String sql) async {}
}

abstract class GeneratedDatabase extends DatabaseConnectionUser {}

abstract class DatabaseAccessor<T> extends DatabaseConnectionUser {}
''');
    newPackage('fushi_core').addFile('lib/fushi_core.dart', '''
import 'package:drift/drift.dart';

export 'package:drift/drift.dart';

class FushiDatabase extends GeneratedDatabase {}

class LinksDao extends DatabaseAccessor<FushiDatabase> {
  Future<void> confirmMediaLink(int id) async {}
}

class Holder {
  FushiDatabase get db => throw 0;
  LinksDao get dao => throw 0;
}

FushiDatabase get globalDatabase => throw 0;
''');
    newPackage('fushi')
      ..addFile('lib/src/sync/backup_merge_target.dart', '''
import 'package:fushi_core/fushi_core.dart';

final class BackupMergeTarget {
  BackupMergeTarget(this._db);
  final FushiDatabase _db;

  Future<void> insert(String rest) => _db.customStatement(rest);
}
''')
      ..addFile('lib/src/models/preference_keys.dart', '''
const String kProfileFallbackIdPrefKey = 'a';
const String kWorkProfileSessionPrefKey = 'b';
const String kUnlistedPrefKey = 'c';
''')
      ..addFile('lib/src/media/collections/library_organize_runner.dart', '''
Future<Set<int>> runAutomaticLibraryOrganize(int domain) async => <int>{};
''')
      ..addFile('lib/src/ops/app_op_context.dart', '''
class AppOpContext {
  Object get appModel => throw 0;
}

AppOpContext? get appOpContext => null;
''');
    super.setUp();
  }

  /// 把 [src] 写成备份合并引擎里的文件再查。
  Future<void> check(String src, List<ExpectedDiagnostic> expected) =>
      assertDiagnosticsInFile(writePackageFile(_engine, src), expected);
}
