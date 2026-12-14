import 'package:fushi_lints/src/rules/stored_path_untyped_leak.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<StoredPathUntypedLeakTest>(
    StoredPathUntypedLeakTest.new,
    <String, RuleCase<StoredPathUntypedLeakTest>>{
      'untypedSinks_reported': (StoredPathUntypedLeakTest t) async {
        const String src = '''
import 'package:fushi_core/src/storage/stored_path.dart';

void sink(Object? value) {}

void f(
  StoredPath path,
  RootedPath rooted,
  StoredPath? cover,
  bool flag,
  Set<String> localPaths,
  Map<String, int> byLocal,
) {
  final String s = 'at \$path';
  sink(rooted);
  localPaths.contains(rooted);
  byLocal[rooted];
  <StoredPath?>[cover].whereType<String>();
  final bool b = cover is String;
  final Map<String, Object?> manifest = <String, Object?>{
    'coverPath': cover,
    if (flag) 'p2': path,
  };
  final List<Object?> fingerprint = <Object?>[cover];
  final String t = path.toString();
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "path';", length: 4),
          t.lintAt(src, 'rooted);', length: 6),
          t.lintAt(src, 'rooted);', occurrence: 1, length: 6),
          t.lintAt(src, 'rooted];', length: 6),
          t.lintAt(src, 'whereType'),
          t.lintAt(src, 'String;', length: 6),
          t.lintAt(src, 'cover,\n    if', length: 5),
          t.lintAt(src, 'path,\n  };', length: 4),
          t.lintAt(src, 'cover];', length: 5),
          t.lintAt(src, 'toString'),
        ]);
      },
      'typedUses_clean': (StoredPathUntypedLeakTest t) async {
        await t.assertNoDiagnostics('''
import 'package:fushi_core/src/storage/stored_path.dart';

void take(StoredPath path) {}

void f(
  StoredPath path,
  String local,
  Set<StoredPath> known,
  Map<StoredPath, int> byPath,
) {
  take(path);
  known.contains(path);
  <StoredPath?>[path].whereType<StoredPath>();
  final bool b = path is RootedPath;
  byPath.remove(path);
  byPath[path];
  final Map<String, Object?> manifest = <String, Object?>{
    'coverPath': path.encode(),
    'local': local,
  };
  final List<StoredPath> all = <StoredPath>[path];
  final Set<StoredPath> seen = <StoredPath>{path};
  final int h = Object.hash(path, local);
  final String s = 'at \${path.encode()}';
}
''');
      },
      'testDirectory_notInScope': (StoredPathUntypedLeakTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
import 'package:fushi_core/src/storage/stored_path.dart';

void f(StoredPath path) {
  print(path);
}
''');
        await t.assertNoDiagnosticsInFile(path);
      },
    },
  );
}

class StoredPathUntypedLeakTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_engine';

  @override
  void setUp() {
    rule = StoredPathUntypedLeak();
    newPackage('fushi_core')
        .addFile('lib/src/storage/stored_path.dart', _storedPath);
    super.setUp();
  }
}

const String _storedPath = '''
sealed class StoredPath {
  String encode() => '';
}

final class RootedPath extends StoredPath {}
''';
