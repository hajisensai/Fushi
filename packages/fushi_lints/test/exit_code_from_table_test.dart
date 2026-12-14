import 'package:fushi_lints/src/rules/exit_code_from_table.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<ExitCodeFromTableTest>(
    ExitCodeFromTableTest.new,
    <String, RuleCase<ExitCodeFromTableTest>>{
      'asCast_reported': (ExitCodeFromTableTest t) async {
        const String src = '''
import 'package:fushi_cli/cli_output.dart';

ExitCode f(int x) => x as ExitCode;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'ExitCode', occurrence: 1),
        ]);
      },
      'aliasAndPrefix_reported': (ExitCodeFromTableTest t) async {
        const String src = '''
import 'package:fushi_cli/cli_output.dart' as cli;

typedef EC = cli.ExitCode;

cli.ExitCode f(Object x) => x as EC;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'EC;', length: 2),
        ]);
      },
      'nestedCast_reported': (ExitCodeFromTableTest t) async {
        const String src = '''
import 'package:fushi_cli/cli_output.dart';

List<ExitCode> f(Object x) => x as List<ExitCode>;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'List<ExitCode>;', length: 'List<ExitCode>'.length),
        ]);
      },
      'isPromotion_pattern_and_catch_reported':
          (ExitCodeFromTableTest t) async {
            const String src = '''
import 'package:fushi_cli/cli_output.dart';

ExitCode a(Object x) {
  if (x is ExitCode) return x;
  return kExitOk;
}

ExitCode b(Object x) => switch (x) {
  ExitCode c => c,
  _ => kExitOk,
};

ExitCode c() {
  try {
    throw 70;
  } on ExitCode catch (e) {
    return e;
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'ExitCode', occurrence: 1),
              t.lintAt(src, 'ExitCode', occurrence: 3),
              t.lintAt(src, 'ExitCode', occurrence: 5),
            ]);
          },
      'listFrom_explicitAndInferred_reported': (ExitCodeFromTableTest t) async {
        const String src = '''
import 'package:fushi_cli/cli_output.dart';

List<ExitCode> f(List<int> xs) => List<ExitCode>.from(xs);
List<ExitCode> g(List<int> xs) => List.from(xs);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'ExitCode', occurrence: 1),
          t.lintAt(src, 'List.from', length: 'List'.length),
        ]);
      },
      'whereType_castFrom_mapCast_reported': (ExitCodeFromTableTest t) async {
        const String src = '''
import 'package:fushi_cli/cli_output.dart';

Iterable<ExitCode> f(List<int> xs) => xs.whereType<ExitCode>();
Set<ExitCode> g(Set<int> xs) => Set.castFrom<int, ExitCode>(xs);
Map<String, ExitCode> h(Map<String, int> m) => m.cast<String, ExitCode>();
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'ExitCode', occurrence: 1),
          t.lintAt(src, 'ExitCode', occurrence: 3),
          t.lintAt(src, 'ExitCode', occurrence: 5),
        ]);
      },
      'genericIdentity_declarationExplicitAndInferred_reported':
          (ExitCodeFromTableTest t) async {
            const String src = '''
import 'package:fushi_cli/cli_output.dart';

T _id<T>(Object? x) => x as T;

ExitCode f() => _id<ExitCode>(70);
ExitCode g() => _id(70);
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'T;', length: 1),
              t.lintAt(src, 'ExitCode', occurrence: 1),
              t.lintAt(src, '_id', occurrence: 2),
            ]);
          },
      'decoySeed_uncheckedConversionToTypeParameter_reported':
          (ExitCodeFromTableTest t) async {
            // 调用点拿进了 ExitCode 值（T 被 seed 当值喂到），判不出来；体内的转换在声明处判。
            const String src = '''
import 'package:fushi_cli/cli_output.dart';

T launder<T>(T seed, Object y) => <Object?>{y}.cast<T>().first;

class Box<T> {
  Box(this.seed);
  final T seed;
  T forge(Object y) => <Object?>{y}.cast<T>().first;
}

List<T> a<T>(T seed, List<Object?> ys) => List<T>.from(ys);
List<T> a2<T>(T seed, List<Object?> ys) => List.from(ys);
Set<T> b<T>(T seed, Set<Object?> ys) => Set.castFrom<Object?, T>(ys);
Iterable<T> c<T>(T seed, List<Object?> ys) => ys.whereType<T>();

ExitCode f() => launder<ExitCode>(kExitOk, 70);
ExitCode g() => Box<ExitCode>(kExitOk).forge(70);
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'T>().first', length: 1),
              t.lintAt(src, 'T>().first', occurrence: 1, length: 1),
              t.lintAt(src, 'T>.from', length: 1),
              t.lintAt(src, 'List.from', length: 'List'.length),
              t.lintAt(src, 'T>(ys)', length: 1),
              t.lintAt(src, 'T>();', length: 1),
            ]);
          },
      'typeParameterFedAsValue_clean': (ExitCodeFromTableTest t) async {
        await t.assertNoDiagnostics('''
class Slot<T> {
  Slot(this.value);
  final T value;
}

Slot<T> wrap<T>(T v) => Slot<T>(v);
Future<T> later<T>(T v) => Future<T>.value(v);
Iterable<T> each<T>(List<T> xs) => xs.map((T x) => x);
Future<T> serial<T>(Future<void> tail, Future<T> Function() body) =>
    tail.then((_) => body());
''');
      },
      'sdkEmptyContainers_clean': (ExitCodeFromTableTest t) async {
        // SDK 的空容器：元素以后只能经 T 类型的入口（complete / add）写进来，不是转换。
        // 给了回调的 fromIterable 由回调交出 V，同样不算。
        await t.assertNoDiagnostics('''
import 'dart:async';

import 'package:fushi_cli/cli_output.dart';

Completer<T> pending<T>() => Completer<T>();
Completer<T> pendingSync<T>() => Completer<T>.sync();
List<T> none<T>() => List<T>.empty(growable: true);
Completer<ExitCode> exitLater() => Completer<ExitCode>();
Map<int, ExitCode> fed(List<int> xs) =>
    Map<int, ExitCode>.fromIterable(xs, value: (Object? _) => kExitOk);
Iterable<ExitCode> noCodes() => Iterable<ExitCode>.empty();
Map<int, ExitCode> byIdentity() => Map<int, ExitCode>.identity();
Future<ExitCode> failed() => Future<ExitCode>.error(0);
Future<ExitCode> fedLater(Duration d) =>
    Future<ExitCode>.delayed(d, () => kExitOk);
''');
      },
      'sdkUnlisted_failClosed_reported': (ExitCodeFromTableTest t) async {
        // SDK 被调方不在空容器表里就按签名判（fail-closed）：交出来的 T 没有任何 T 类型的入参喂，
        // 照样报——不论名字是不是 cast / from 那一族（真 SDK 的 `Stream.eventTransformed`、
        // `StreamTransformer.fromHandlers` 同理；mock SDK 里没有它们，用同形状的成员钉住）。
        const String src = '''
import 'dart:async';

import 'package:fushi_cli/cli_output.dart';

Future<ExitCode> a(Duration d) => Future<ExitCode>.delayed(d);
Future<ExitCode> b(StreamSubscription<int> s) => s.asFuture<ExitCode>();
Future<T> c<T>() => Future<T>.value();
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'ExitCode>.delayed', length: 8),
          t.lintAt(src, 'ExitCode>()', length: 8),
          t.lintAt(src, 'T>.value', length: 1),
        ]);
      },
      'sdkIdentityDefaults_reported': (ExitCodeFromTableTest t) async {
        // 省掉回调时 SDK 按恒等未检查地转；List.unmodifiable 收不带元素类型的 Iterable。
        const String src = '''
import 'package:fushi_cli/cli_output.dart';

Map<int, ExitCode> a(List<int> xs) => Map<int, ExitCode>.fromIterable(xs);
List<ExitCode> b(List<int> xs) => List<ExitCode>.unmodifiable(xs);
Map<int, T> c<T>(List<int> xs) => Map<int, T>.fromIterable(xs);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'ExitCode', occurrence: 1),
          t.lintAt(src, 'ExitCode', occurrence: 3),
          t.lintAt(src, 'T>.fromIterable', length: 1),
        ]);
      },
      'processExit_bareInt_reported': (ExitCodeFromTableTest t) async {
        const String src = '''
import 'dart:io';

import 'package:fushi_cli/cli_output.dart';

void a(ExitCode c) {
  exitCode = 3;
  exitCode = c;
}

void b(ExitCode c) => exit(c.value);

void d(ExitCode c) => exit(c);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, '3'),
          t.lintAt(src, 'c.value'),
        ]);
      },
      'tableValuesAndCheckedGenerics_clean': (ExitCodeFromTableTest t) async {
        await t.assertNoDiagnostics('''
import 'package:fushi_cli/cli_output.dart';

Future<ExitCode> a() async => kExitOk;
Future<ExitCode> b() => Future<ExitCode>.value(kExitOk);
List<ExitCode> c() => <ExitCode>[kExitOk];
Iterable<ExitCode> d(List<int> xs) => xs.map((int _) => kExitOk);
Future<ExitCode> e(Future<int> f) => f.then((int _) => kExitOk);
ExitCode Function() g() => () => kExitOk;
(ExitCode, String) r() => (kExitOk, '');

ExitCode h() {
  final (ExitCode code, String _) = r();
  return switch (code) {
    ExitCode c when c == kExitOk => c,
    _ => kExitOk,
  };
}
''');
      },
      'testDirectory_notInScope': (ExitCodeFromTableTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
import 'package:fushi_cli/cli_output.dart';

ExitCode f(int x) => x as ExitCode;
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'binDirectory_inScope': (ExitCodeFromTableTest t) async {
        const String src = '''
import 'dart:io';

void main() {
  exitCode = 2;
}
''';
        final String path = t.writePackageFile('bin/server.dart', src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, '2'),
        ]);
      },
    },
  );
}

const String _cliOutput = '''
extension type const ExitCode._(int value) implements int {}

const ExitCode kExitOk = ExitCode._(0);
''';

class ExitCodeFromTableTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_server';

  @override
  void setUp() {
    rule = ExitCodeFromTableRule();
    newPackage('fushi_cli')
      ..addFile('lib/src/cli_output.dart', _cliOutput)
      ..addFile('lib/cli_output.dart', "export 'src/cli_output.dart';");
    super.setUp();
  }
}
