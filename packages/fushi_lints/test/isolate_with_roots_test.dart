import 'package:analyzer/error/error.dart' show DiagnosticCode;
// mock SDK 缺成员时要忽略的那条诊断只在实现库里有名字。
// ignore: implementation_imports
import 'package:analyzer/src/diagnostic/diagnostic.dart' as diag;
import 'package:fushi_lints/src/ledger/isolate_with_roots.dart';
import 'package:fushi_lints/src/rules/isolate_with_roots.dart';
import 'package:test/test.dart' show expect, isFalse, isTrue, test;

import 'rule_test_base.dart';

void main() {
  defineRuleTests<IsolateWithRootsAppTest>(
    IsolateWithRootsAppTest.new,
    <String, RuleCase<IsolateWithRootsAppTest>>{
      'isolateRun_call_reported': (IsolateWithRootsAppTest t) async {
        const String src = '''
import 'dart:isolate';

Future<int> f() => Isolate.run(() => 1);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'run'),
        ]);
      },
      'isolateRun_tearOff_reported': (IsolateWithRootsAppTest t) async {
        const String src = '''
import 'dart:isolate';

Object f() => Isolate.run;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'run'),
        ]);
      },
      'isolateSpawn_prefixed_reported': (IsolateWithRootsAppTest t) async {
        const String src = '''
import 'dart:isolate' as iso;

void entry(Object? _) {}
Future<Object> f() => iso.Isolate.spawn(entry, null);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'spawn'),
        ]);
      },
      'isolateSpawnUri_resolved_reported': (IsolateWithRootsAppTest t) async {
        const String src = '''
import 'dart:isolate';

Future<Isolate> f() => Isolate.spawnUri(Uri(), <String>[], null);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'spawnUri'),
        ]);
      },
      'flutterCompute_reported': (IsolateWithRootsAppTest t) async {
        const String src = '''
import 'package:flutter/foundation.dart';

int square(int x) => x * x;
Future<int> f() => compute(square, 3);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'compute'),
        ]);
      },
      'runIsolateJob_call_reported': (IsolateWithRootsAppTest t) async {
        const String src = '''
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';

int job(int x, void Function(Object?) emit) => x;
Future<int> f() => runIsolateJob(job, 1);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'runIsolateJob'),
        ]);
      },
      'localRunIsolateJob_clean': (IsolateWithRootsAppTest t) async {
        await t.assertNoDiagnostics('''
int runIsolateJob(int x) => x;
int f() => runIsolateJob(1);
''');
      },
      'localCompute_and_otherRun_clean': (IsolateWithRootsAppTest t) async {
        await t.assertNoDiagnostics('''
class Runner {
  static int run(int Function() f) => f();
}

int compute(int x) => x;
int f() => Runner.run(() => compute(1));
''');
      },
      'docComment_and_show_clean': (IsolateWithRootsAppTest t) async {
        await t.assertNoDiagnostics('''
// ignore: unused_import
import 'package:flutter/foundation.dart' show compute;

/// Unlike [Isolate.run] and [compute], this registers the roots.
void f() {}
''');
      },
      'testDirectory_inScope_reported': (IsolateWithRootsAppTest t) async {
        const String src = '''
import 'dart:isolate';

Future<int> f() => Isolate.run(() => 1);
''';
        final String path = t.writePackageFile('test/a_test.dart', src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'run'),
        ]);
      },
      'prePubBootstrap_run_uncounted': (IsolateWithRootsAppTest t) async {
        final String path = t.writePackageFile('tool/patched_pub.dart', '''
import 'dart:isolate';

Future<int> f() => Isolate.run(() => 1);
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'prePubBootstrap_spawn_stillReported': (IsolateWithRootsAppTest t) async {
        const String src = '''
import 'dart:isolate';

void entry(Object? _) {}
Future<Object> f() => Isolate.spawn(entry, null);
''';
        final String path = t.writePackageFile('tool/patched_pub.dart', src);
        // 不计数按 kind 给：引导脚本只放行 Isolate.run。
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'spawn'),
        ]);
      },
    },
  );

  defineRuleTests<IsolateWithRootsCoreTest>(
    IsolateWithRootsCoreTest.new,
    <String, RuleCase<IsolateWithRootsCoreTest>>{
      'runEntry_uncounted': (IsolateWithRootsCoreTest t) async {
        final String path = t.writePackageFile(
          'lib/src/storage/root_registry.dart',
          '''
import 'dart:isolate';

Future<int> f() => Isolate.run(() => 1);
''',
        );
        await t.assertNoDiagnosticsInFile(path);
      },
      'runEntry_runIsolateJob_uncounted': (IsolateWithRootsCoreTest t) async {
        final String path = t.writePackageFile(
          'lib/src/storage/root_registry.dart',
          '''
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';

int job(int x, void Function(Object?) emit) => x;
Future<int> f() => runIsolateJob(job, 1);
''',
        );
        await t.assertNoDiagnosticsInFile(path);
      },
      'spawnEntry_uncounted': (IsolateWithRootsCoreTest t) async {
        final String path = t.writePackageFile(
          'lib/src/utils/owned_isolate.dart',
          '''
import 'dart:isolate';

void entry(Object? _) {}
Future<Object> f() => Isolate.spawn(entry, null);
''',
        );
        await t.assertNoDiagnosticsInFile(path);
      },
      'otherCoreFile_reported': (IsolateWithRootsCoreTest t) async {
        const String src = '''
import 'dart:isolate';

Future<int> f() => Isolate.run(() => 1);
''';
        final String path = t.writePackageFile('lib/src/database/a.dart', src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'run'),
        ]);
      },
    },
  );

  defineRuleTests<IsolateWithRootsOutsideTest>(
    IsolateWithRootsOutsideTest.new,
    <String, RuleCase<IsolateWithRootsOutsideTest>>{
      'packageWithoutCore_notInScope': (IsolateWithRootsOutsideTest t) async {
        await t.assertNoDiagnostics('''
import 'dart:isolate';

Future<int> f() => Isolate.run(() => 1);
''');
      },
    },
  );

  test('作用域盖住 app 与 fushi_core 闭包里每个包的整个包目录（含 test / tool）', () {
    for (final String path in <String>[
      'fushi/lib/a.dart',
      'fushi/test/a_test.dart',
      'fushi/tool/a.dart',
      'fushi/integration_test/a_test.dart',
      'packages/fushi_core/lib/a.dart',
      'packages/fushi_engine/test/a_test.dart',
      'packages/fushi_server/bin/a.dart',
    ]) {
      expect(IsolateWithRoots.ledger.appliesTo(path), isTrue, reason: path);
    }
    expect(
      IsolateWithRoots.ledger.appliesTo('packages/fushi_srs/lib/a.dart'),
      isFalse,
    );
  });
}

const String _flutterIsolates = '''
import 'dart:async';

typedef ComputeCallback<M, R> = FutureOr<R> Function(M message);

Future<R> compute<M, R>(ComputeCallback<M, R> callback, M message,
        {String? debugLabel}) async =>
    callback(message);
''';

const String _isolateReply = '''
import 'dart:async';

Future<R> runIsolateJob<A, R>(
  FutureOr<R> Function(A argument, void Function(Object? progress) emit) job,
  A argument, {
  String debugName = 'isolate-job',
}) async =>
    job(argument, (Object? _) {});
''';

/// 测试用的 mock SDK 里 `Isolate` 只有 `spawnUri`：`run` / `spawn` 解析不出元素，分析器另报
/// 一条「没有这个静态成员」（这里忽略它），规则靠限定它的 `Isolate` 认出来（真实 SDK 上两条
/// 路都通，`spawnUri` 用例走元素那条）。
abstract class _IsolateTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = IsolateWithRootsRule();
    newPackage('flutter')
      ..addFile('lib/src/foundation/isolates.dart', _flutterIsolates)
      ..addFile(
        'lib/foundation.dart',
        "export 'src/foundation/isolates.dart';",
      );
    newPackage('fushi_isolate_reply')
        .addFile('lib/fushi_isolate_reply.dart', _isolateReply);
    super.setUp();
  }

  @override
  List<DiagnosticCode> get ignoredDiagnosticCodes => <DiagnosticCode>[
    ...super.ignoredDiagnosticCodes,
    diag.undefinedStaticMemberReadNotFound,
  ];
}

class IsolateWithRootsAppTest extends _IsolateTest {}

class IsolateWithRootsCoreTest extends _IsolateTest {
  @override
  String get packageDir => 'packages/fushi_core';
}

class IsolateWithRootsOutsideTest extends _IsolateTest {
  @override
  String get packageDir => 'packages/fushi_srs';
}
