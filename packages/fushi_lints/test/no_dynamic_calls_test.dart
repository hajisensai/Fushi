import 'package:fushi_lints/src/ledger/no_dynamic_calls.dart';
import 'package:fushi_lints/src/ratchet.dart';
import 'package:fushi_lints/src/rules/no_dynamic_calls.dart';
import 'package:test/test.dart' show expect, greaterThan, test;

import 'rule_test_base.dart';

/// 账里登记了 dynamic 调用的一个 fushi/lib 文件，以及它的额度（从账本读，不另抄一份）。
const String _allowedRepoPath =
    'fushi/lib/src/pages/implementations/video_remote_page.dart';
final String _allowed = _allowedRepoPath.substring('fushi/'.length);
final int _quota = DynamicCalls.exemptions
    .where((Allowance a) => a.path == _allowedRepoPath)
    .fold<int>(0, (int s, Allowance a) => s + a.count);

/// [n] 处 dynamic 下标（每行一处）。
String _indexing(int n) => <String>[
  'Object? f(dynamic d) {',
  for (int i = 0; i < n; i++) "  d['k$i'];",
  '  return null;',
  '}',
  '',
].join('\n');

void main() {
  defineRuleTests<NoDynamicCallsTest>(
    NoDynamicCallsTest.new,
    <String, RuleCase<NoDynamicCallsTest>>{
      'methodCall_reported': (NoDynamicCallsTest t) async {
        const String src = '''
void f(dynamic d) {
  d.save(1);
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'save'),
        ]);
      },
      // BUG-5765 的原形：转成 dynamic 绕开按元素判的规则。
      'castToDynamicThenCall_reported': (NoDynamicCallsTest t) async {
        const String src = '''
class Db {
  Future<void> upsertReaderPosition(Object? row) async {}
}

Future<void> f(Db db) async {
  final dynamic d = db;
  await d.upsertReaderPosition(null);
  await (db as dynamic).upsertReaderPosition(null);
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'upsertReaderPosition', occurrence: 1),
          t.lintAt(src, 'upsertReaderPosition', occurrence: 2),
        ]);
      },
      'nullAwareAndCascade_reported': (NoDynamicCallsTest t) async {
        const String src = '''
void f(dynamic d) {
  d?.close();
  d
    ..open()
    ..size;
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'close'),
          t.lintAt(src, 'open'),
          t.lintAt(src, 'size'),
        ]);
      },
      'propertyReadAndWrite_reported': (NoDynamicCallsTest t) async {
        const String src = '''
void f(dynamic d, List<dynamic> xs) {
  print(d.name);
  d.name = 'x';
  print(xs.first.length);
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'name'),
          t.lintAt(src, 'name', occurrence: 1),
          t.lintAt(src, 'length'),
        ]);
      },
      'indexAndOperators_reported': (NoDynamicCallsTest t) async {
        const String src = '''
void f(dynamic d) {
  print(d['k']);
  d['k'] = 1;
  print(d + 1);
  print(-d);
  d += 1;
  d++;
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "d['k']"),
          t.lintAt(src, "d['k']", occurrence: 1),
          t.lintAt(src, 'd + 1'),
          t.lintAt(src, '-d'),
          t.lintAt(src, 'd += 1'),
          t.lintAt(src, 'd++'),
        ]);
      },
      'untypedFunction_reported': (NoDynamicCallsTest t) async {
        const String src = '''
void f(Function cb, dynamic g) {
  cb(1);
  g(2);
  (g)(3);
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'cb(1)', length: 'cb'.length),
          t.lintAt(src, 'g(2)', length: 'g'.length),
          t.lintAt(src, '(g)'),
        ]);
      },
      // 与 avoid_dynamic_calls 一致：Object 成员、==、先给静态类型再调都不算。
      'typedOrObjectMembers_clean': (NoDynamicCallsTest t) async {
        const String src = '''
class Box {
  int get size => 1;
  void open() {}
}

void f(dynamic d, Object? o, Box b, void Function(int) cb) {
  print(d.toString());
  print(d.hashCode);
  print(d.runtimeType);
  print(d == 1);
  print(d is Box);
  (d as Box).open();
  if (d case Box(:final int size)) print(size);
  print(o?.hashCode);
  b.open();
  cb(1);
  print(!(d as bool));
}
''';
        await t.assertNoDiagnostics(src);
      },
      'testsOutsideScope_clean': (NoDynamicCallsTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
void f(dynamic d) {
  d.save(1);
}
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowanceUsedExactly_clean': (NoDynamicCallsTest t) async {
        final String path = t.writePackageFile(_allowed, _indexing(_quota));
        await t.assertNoDiagnosticsInFile(path);
      },
      'overAllowance_everySiteReported': (NoDynamicCallsTest t) async {
        final String src = _indexing(_quota + 1);
        final String path = t.writePackageFile(_allowed, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          for (int i = 0; i <= _quota; i++) t.lintAt(src, "d['k$i']"),
        ]);
      },
      'underAllowance_stale': (NoDynamicCallsTest t) async {
        final String path = t.writePackageFile(_allowed, _indexing(_quota - 1));
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
    },
  );

  test('the allowance fixture file is really in the ledger', () {
    expect(_quota, greaterThan(0));
  });
}

class NoDynamicCallsTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = NoDynamicCallsRule();
    super.setUp();
  }
}
