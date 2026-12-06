import 'package:fushi_lints/src/rules/stored_path_expect_mismatch.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<StoredPathExpectMismatchTest>(
    StoredPathExpectMismatchTest.new,
    <String, RuleCase<StoredPathExpectMismatchTest>>{
      'storedPathAgainstString_reported':
          (StoredPathExpectMismatchTest t) async {
            final String src = '''
import 'package:fushi_core/src/storage/stored_path.dart';
import 'package:matcher/matcher.dart';

void f(StoredPath path, StoredPath? cover, String local, List<StoredPath> all) {
  expect(path, '/a.mkv');
  expect(cover, endsWith('.jpg'));
  expect(local, cover);
  expect(cover, isNot(equals(local)));
  expect(all, <String>['/a.mkv']);
  expect(all, contains(local));
}
''';
            final String path = t.writePackageFile('test/a_test.dart', src);
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, 'path, ', length: 4, occurrence: 1),
              t.lintAt(src, 'cover, endsWith', length: 5),
              t.lintAt(src, 'local, cover', length: 5),
              t.lintAt(src, 'cover, isNot', length: 5),
              t.lintAt(src, 'all, <String>', length: 3),
              t.lintAt(src, 'all, contains', length: 3),
            ]);
          },
      'pathValueModelAgainstString_reported':
          (StoredPathExpectMismatchTest t) async {
            // 编码 / JSON 路径列的类型化模型（清单、字幕来源）同样不能拿字符串比。
            final String src = '''
import 'package:fushi_core/src/storage/stored_path.dart';
import 'package:fushi_core/src/storage/stored_path_values.dart';
import 'package:matcher/matcher.dart';

void f(List<StoredPath>? paths, StoredSubtitleSource? source, String raw) {
  expect(paths, '{not json');
  expect(source, '/a.ass');
  expect(raw, equals(source));
  expect(paths, isNull);
  expect(source, source);
}
''';
            final String path = t.writePackageFile('test/c_test.dart', src);
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, "paths, '{not json'", length: 5),
              t.lintAt(src, "source, '/a.ass'", length: 6),
              t.lintAt(src, 'raw, equals', length: 3),
            ]);
          },
      'likeWithLike_clean': (StoredPathExpectMismatchTest t) async {
        final String path = t.writePackageFile('test/b_test.dart', '''
import 'package:fushi_core/src/storage/stored_path.dart';
import 'package:matcher/matcher.dart';

void f(StoredPath path, StoredPath other, String local, List<StoredPath> all) {
  expect(path, other);
  expect(path, isNull);
  expect(local, '/a.mkv');
  expect(local, endsWith('.mkv'));
  expect(all, contains(path));
  expect(all, hasLength(1));
}
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'libDirectory_alsoChecked': (StoredPathExpectMismatchTest t) async {
        // lib 也在作用域里（门按 lib 取挂载点探针）；生产代码不调 expect，调了照样报。
        const String src = '''
import 'package:fushi_core/src/storage/stored_path.dart';
import 'package:matcher/matcher.dart';

void f(StoredPath path) {
  expect(path, '/a.mkv');
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'path, ', length: 4),
        ]);
      },
    },
  );
}

class StoredPathExpectMismatchTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_engine';

  @override
  void setUp() {
    rule = StoredPathExpectMismatch();
    newPackage('fushi_core')
      ..addFile('lib/src/storage/stored_path.dart', _storedPath)
      ..addFile('lib/src/storage/stored_path_values.dart', _storedPathValues);
    newPackage('matcher').addFile('lib/matcher.dart', _matcher);
    super.setUp();
  }
}

const String _storedPath = '''
sealed class StoredPath {}
''';

const String _storedPathValues = '''
sealed class StoredSubtitleSource {}
''';

const String _matcher = '''
class Matcher {
  const Matcher();
}
void expect(dynamic actual, dynamic matcher, {String? reason}) {}
Matcher equals(Object? expected) => Matcher();
Matcher endsWith(String suffix) => Matcher();
Matcher contains(Object? expected) => Matcher();
Matcher isNot(Object? matcher) => Matcher();
Matcher hasLength(Object? matcher) => Matcher();
const Matcher isNull = Matcher();
''';
