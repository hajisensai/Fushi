import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/app_test_selector.dart';
import '../../tool/test_flow/pre_push_selection.dart';
import '../../tool/tests_for_changes.dart';

/// 选测器按文件名命中的规则（[AppTestSelection.byName]），在临时目录的合成仓库上跑。真实仓库上的
/// 完备性由 test/build/fast_gate_selection_premise_guard_test.dart 核对。
void main() {
  const String java = 'fushi/android/src/reader';
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('app_test_selector_'));
  tearDown(() => root.deleteSync(recursive: true));

  /// [files]：路径 → 正文。目录里另放 100 个文件，超过路径规则的上限。
  AppTestSelection select(Map<String, String> files, String changed) {
    final Map<String, String> all = <String, String>{
      'fushi/pubspec.yaml': '',
      'native/x.txt': '',
      for (int i = 0; i < 100; i++) '$java/Filler$i.java': '',
      ...files,
    };
    all.forEach((String path, String text) {
      File('${root.path}/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
    });
    return AppTestSelector(
      RepoFs(root),
      candidates: <String>[changed],
      tracked: all.keys,
    ).select(<String>[changed], importKeys: <String>{}, hubLimit: 0);
  }

  const String ball = '$java/Ball.java';
  const String t = 'fushi/test/a_test.dart';

  test('directory constant plus file name', () {
    final AppTestSelection s = select(<String, String>{
      ball: '',
      t:
          "const String _dir = 'android/src/reader';\n"
          "String read(String n) => File('\$_dir/\$n').readAsStringSync();\n"
          "void main() => read('Ball.java');",
      'fushi/test/b_test.dart': "const String _dir = 'android/src/reader';",
    }, ball);
    expect(s.byPath, isEmpty, reason: 'the directory is over the budget');
    expect(s.byName, <String, Set<String>>{
      t: <String>{ball},
    });
    expect(s.all, <String>{t});
  });

  test('file name split into stem and extension', () {
    final AppTestSelection s = select(<String, String>{
      ball: '',
      t:
          "for (final String n in <String>['Ball', 'Other']) {\n"
          "  File('\$_dir/\$n.java');\n}",
      'fushi/test/braces_test.dart':
          "f('Ball'); File('\${d.path}/\${n}.java');",
      // The stem alone, or with another extension, names nothing.
      'fushi/test/stem_test.dart': "f('Ball'); File('\$_dir/\$n.kt');",
    }, ball);
    expect(s.byName.keys.toSet(), <String>{t, 'fushi/test/braces_test.dart'});
  });

  test('named by a file in the relative import closure', () {
    final AppTestSelection s = select(<String, String>{
      ball: '',
      t: "import 'helpers/outer.dart';\nvoid main() {}",
      'fushi/test/helpers/outer.dart': "export 'inner.dart';",
      'fushi/test/helpers/inner.dart': "const String x = 'Ball.java';",
      'fushi/test/b_test.dart': "import '../tool/t.dart';",
      'fushi/tool/t.dart': '// like Ball.java\nvoid f() {}',
    }, ball);
    expect(s.byName.keys.toSet(), <String>{t}, reason: 'tool comments do not');
  });

  test('a common file name needs an ancestor directory in the closure', () {
    final Map<String, String> files = <String, String>{
      '$java/README.md': '',
      'native/README.md': '',
      t: "const String d = 'android/src'; f('README.md');",
      'fushi/test/b_test.dart': "f('README.md');",
    };
    expect(select(files, '$java/README.md').byName.keys, <String>[t]);
    expect(select(files, 'native/README.md').byName, isEmpty);
  });

  test('whole names only, imports and declared fixtures left out', () {
    final AppTestSelection s = select(<String, String>{
      ball: '',
      t: "f('SnowBall.java'); f('Ball.javax');",
      'fushi/test/b_test.dart': "import 'Ball.java';",
      'fushi/test/c_test.dart':
          "// tests-for-changes-ignore: $ball\nf('Ball.java');",
      'fushi/test/d_test.dart': '/// See Ball.java.\nvoid main() {}',
    }, ball);
    expect(s.byName.keys, <String>['fushi/test/d_test.dart']);
  });

  test('a deleted file still selects the tests that name it', () {
    final AppTestSelection s = select(<String, String>{
      t: "f('Gone.java');",
    }, '$java/Gone.java');
    expect(s.byName.keys, <String>[t]);
  });

  // The selector answers by its indexes what directImpactTests answers by going
  // through every source: the same tests, for each way to be tied to a file.
  test('what names the changed file itself is what a full scan finds', () {
    const String helper = 'fushi/test/helpers/h.dart';
    final Map<String, String> tests = <String, String>{
      t: "import 'helpers/h.dart';",
      'fushi/test/b_test.dart': "import 'h.dart';",
      'fushi/test/c_test.dart': "import 'other_h.dart'; // helpers/h.dart",
      'fushi/test/h_test.dart': '',
      'fushi/test/sub/h_test.dart': '',
    };
    for (final (String changed, int count) in <(String, int)>[
      (helper, 4),
      ('fushi/lib/h.dart', 2),
      ('fushi/test/h_test.dart', 1),
      ('fushi/test/helpers/gone.dart', 0),
      (ball, 0),
    ]) {
      final Set<String> found = select(<String, String>{
        helper: '',
        ...tests,
      }, changed).byImport;
      expect(
        found,
        directImpactTests(
          changed: <String>[changed],
          testSources: tests,
          importKeys: const <String>{},
        ),
        reason: changed,
      );
      expect(found, hasLength(count), reason: changed);
    }
  });
}
