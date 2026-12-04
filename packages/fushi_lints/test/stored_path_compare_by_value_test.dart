import 'package:fushi_lints/src/rules/stored_path_compare_by_value.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<StoredPathCompareByValueTest>(
    StoredPathCompareByValueTest.new,
    <String, RuleCase<StoredPathCompareByValueTest>>{
      'textComparisons_onStoredPathColumn_reported':
          (StoredPathCompareByValueTest t) async {
            const String src = '''
import 'package:drift/drift.dart';
import 'package:fushi_core/src/storage/stored_path.dart';

void f(
  GeneratedColumnWithTypeConverter<StoredPath, String> path,
  GeneratedColumnWithTypeConverter<StoredPath?, String> cover,
  String local,
) {
  path.equals(local);
  cover.isIn(<String>[local]);
  cover.isNotIn(<String>[local]);
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'equals'),
              t.lintAt(src, 'isIn'),
              t.lintAt(src, 'isNotIn'),
            ]);
          },
      'tableGetter_inWhereLambda_reported':
          (StoredPathCompareByValueTest t) async {
            // 生产里的写法：`update(db.table)..where((tbl) => tbl.col.equals(x))`，
            // 形参类型由推断得来；按接收者的静态类型认，不看名字。
            const String src = r'''
import 'package:drift/drift.dart';
import 'package:fushi_core/src/storage/stored_path.dart';

class $SpecsTable {
  late final GeneratedColumnWithTypeConverter<StoredPath, String> filePath;
}

void where(Expression<bool> Function($SpecsTable tbl) filter) {}

void f(String local) {
  where((tbl) => tbl.filePath.equals(local));
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'equals'),
            ]);
          },
      'typedResultRead_reported': (StoredPathCompareByValueTest t) async {
        const String src = '''
import 'package:drift/drift.dart';
import 'package:fushi_core/src/storage/stored_path.dart';
import 'package:fushi_core/src/storage/stored_path_values.dart';

void f(
  TypedResult r,
  GeneratedColumnWithTypeConverter<StoredPath?, String> dir,
  GeneratedColumn<String> title,
  GeneratedColumnWithTypeConverter<List<StoredPlaylistEntry>?, String>
      playlistJson,
  GeneratedColumnWithTypeConverter<List<StoredPath>?, String> audioPaths,
  GeneratedColumnWithTypeConverter<StoredSubtitleSource?, String> subtitle,
  GeneratedColumnWithTypeConverter<List<int>?, String> notPaths,
) {
  r.read(dir);
  r.readWithConverter(dir);
  r.read(title);
  r.read(playlistJson);
  playlistJson.equals('[]');
  audioPaths.equals('[]');
  subtitle.equals('off:');
  notPaths.equals('[]');
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'read(dir)', length: 4),
          t.lintAt(src, 'read(playlistJson)', length: 4),
          t.lintAt(src, 'equals'),
          t.lintAt(src, 'equals', occurrence: 1),
          t.lintAt(src, 'equals', occurrence: 2),
        ]);
      },
      'byValue_andOtherColumns_clean': (StoredPathCompareByValueTest t) async {
        // 按值比较；普通文本列；名字叫 equals 但不是 drift 的方法。
        await t.assertNoDiagnostics('''
import 'package:drift/drift.dart';
import 'package:fushi_core/src/storage/stored_path.dart';

class Other {
  bool equals(String s) => true;
}

void f(
  GeneratedColumnWithTypeConverter<StoredPath, String> path,
  GeneratedColumn<String> title,
  StoredPath stored,
  Other other,
) {
  path.equalsValue(stored);
  path.isInValues(<StoredPath>[stored]);
  title.equals('x');
  other.equals('x');
}
''');
      },
      'lookalikeStoredPath_clean': (StoredPathCompareByValueTest t) async {
        // 别处同名的 StoredPath 不算：按声明它的库认。
        await t.assertNoDiagnostics('''
import 'package:drift/drift.dart';

class StoredPath {}

void f(GeneratedColumnWithTypeConverter<StoredPath, String> path) {
  path.equals('x');
}
''');
      },
      'testDirectory_inScope': (StoredPathCompareByValueTest t) async {
        const String src = '''
import 'package:drift/drift.dart';
import 'package:fushi_core/src/storage/stored_path.dart';

void f(GeneratedColumnWithTypeConverter<StoredPath, String> path) {
  path.equals('x');
}
''';
        final String path = t.writePackageFile('test/a_test.dart', src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'equals'),
        ]);
      },
    },
  );
}

class StoredPathCompareByValueTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_engine';

  @override
  void setUp() {
    rule = StoredPathCompareByValue();
    newPackage('fushi_core')
      ..addFile('lib/src/storage/stored_path.dart', _storedPath)
      ..addFile('lib/src/storage/stored_path_values.dart', _storedPathValues);
    newPackage('drift').addFile('lib/drift.dart', _drift);
    super.setUp();
  }
}

const String _storedPath = '''
sealed class StoredPath {}
''';

const String _storedPathValues = '''
sealed class StoredSubtitleSource {}

final class StoredPlaylistEntry {}
''';

const String _drift = '''
abstract class Expression<D extends Object> {
  Expression<bool> equals(D compare) => throw 0;
  Expression<bool> isIn(Iterable<D> values) => throw 0;
  Expression<bool> isNotIn(Iterable<D> values) => throw 0;
}

class GeneratedColumn<T extends Object> extends Expression<T> {}

class TypedResult {
  D? read<D extends Object>(Expression<D> expr) => throw 0;
  D? readWithConverter<D, S extends Object>(
    GeneratedColumnWithTypeConverter<D, S> column,
  ) => throw 0;
}

class GeneratedColumnWithTypeConverter<D, S extends Object>
    extends GeneratedColumn<S> {
  Expression<bool> equalsValue(D? dartValue) => throw 0;
  Expression<bool> isInValues(Iterable<D> values) => throw 0;
  Expression<bool> isNotInValues(Iterable<D> values) => throw 0;
}
''';
