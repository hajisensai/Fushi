import 'package:fushi_lints/src/rules/no_state_error_receiver.dart';

import 'rule_test_base.dart';

/// 账里登记了一处 `on StateError` 的文件（额度 2）。
const String _allowed = 'lib/sync/game_stream/game_stream_service.dart';

void main() {
  defineRuleTests<NoStateErrorReceiverTest>(
    NoStateErrorReceiverTest.new,
    <String, RuleCase<NoStateErrorReceiverTest>>{
      'onStateError_reported': (NoStateErrorReceiverTest t) async {
        const String src = '''
void f(void Function() body) {
  try {
    body();
  } on StateError {
    return;
  }
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'StateError'),
        ]);
      },
      'onStateErrorCatch_reported': (NoStateErrorReceiverTest t) async {
        const String src = '''
String f(void Function() body) {
  try {
    body();
  } on StateError catch (e) {
    return e.message;
  }
  return '';
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'StateError'),
        ]);
      },
      'isAndIsNot_reported': (NoStateErrorReceiverTest t) async {
        const String src = '''
bool a(Object e) => e is StateError;
bool b(Object e) => e is! StateError;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'StateError'),
          t.lintAt(src, 'StateError', occurrence: 1),
        ]);
      },
      'prefixImport_reported': (NoStateErrorReceiverTest t) async {
        const String src = '''
import 'dart:core' as core;

core.bool f(core.Object e) => e is core.StateError;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'core.StateError'),
        ]);
      },
      'typedefAlias_reported': (NoStateErrorReceiverTest t) async {
        const String src = '''
typedef Se = StateError;

void f(void Function() body) {
  try {
    body();
  } on Se {
    return;
  }
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'Se', occurrence: 1),
        ]);
      },
      'objectPattern_switch_reported': (NoStateErrorReceiverTest t) async {
        const String src = '''
String f(Object e) => switch (e) {
  StateError() => 'state',
  _ => 'other',
};

String g(Object e) {
  switch (e) {
    case StateError(:final message):
      return message;
  }
  return '';
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'StateError'),
          t.lintAt(src, 'StateError', occurrence: 1),
        ]);
      },
      'declaredVariablePattern_ifCase_reported':
          (NoStateErrorReceiverTest t) async {
            const String src = '''
String f(Object e) {
  if (e case StateError s) return s.message;
  if (e case final StateError s2) return s2.message;
  return '';
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'StateError'),
              t.lintAt(src, 'StateError', occurrence: 1),
            ]);
          },
      'wildcardPattern_reported': (NoStateErrorReceiverTest t) async {
        const String src = '''
bool f(Object e) {
  if (e case StateError _) return true;
  return false;
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'StateError'),
        ]);
      },
      'typeLiteral_runtimeType_reported': (NoStateErrorReceiverTest t) async {
        const String src = '''
bool f(Object e) => e.runtimeType == StateError;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'StateError'),
        ]);
      },
      'typeArgument_whereType_and_tearOff_reported':
          (NoStateErrorReceiverTest t) async {
            const String src = '''
int f(List<Object> es) => es.whereType<StateError>().length;

Iterable<StateError> Function() g(List<Object> es) => es.whereType<StateError>;
''';
            // 返回类型标注 `Iterable<StateError>` 不算（不按类型挑失败）。
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'StateError'),
              t.lintAt(src, 'StateError', occurrence: 2),
            ]);
          },
      'inferredTypeArgument_reported': (NoStateErrorReceiverTest t) async {
        const String src = '''
T guard<T, E extends Object>(T Function() body, T Function(E e) onError) =>
    body();

int a() => guard(() => 1, (StateError e) => 0);

int b() => (guard)(() => 1, (StateError e) => 0);

// 与 dart:async 的 `Future.onError` 同形（测试 SDK 没有它）。
extension OnError<T> on Future<T> {
  Future<T> onError<E extends Object>(T Function(E e, StackTrace st) handle) =>
      this;
}

Future<int> c(Future<int> f) => f.onError((StateError e, StackTrace st) => 0);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'guard', occurrence: 1),
          t.lintAt(src, '(guard)'),
          t.lintAt(src, 'onError', occurrence: 3),
        ]);
      },
      'instanceCreationTypeArgument_reported':
          (NoStateErrorReceiverTest t) async {
            const String src = '''
class Filter<E extends Object> {
  const Filter();
  bool test(Object e) => e is E;
}

class Pred<E extends Object> {
  Pred(this.f);
  final bool Function(E e) f;
}

bool a(Object e) => const Filter<StateError>().test(e);

Object b() => Pred((StateError s) => true);
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'StateError', occurrence: 0),
              t.lintAt(src, 'Pred', occurrence: 2),
            ]);
          },
      'typeAnnotationOnly_clean': (NoStateErrorReceiverTest t) async {
        // 变量 / 字段 / 参数 / 返回值的类型标注不挑失败，不算接收方。
        await t.assertNoDiagnostics('''
class Catcher<E extends Object> {}

Catcher<StateError>? field;

Catcher<StateError>? f(Catcher<StateError> c) {
  final Catcher<StateError> local = c;
  return local;
}
''');
      },
      'producerTypeArguments_clean': (NoStateErrorReceiverTest t) async {
        // 类型形参直接是值形参类型 / 只在回调返回位置：拿进 / 造出 StateError 值，不是接收方。
        await t.assertNoDiagnostics('''
class Box<T> {
  Box(this.v);
  final T v;
}

Object a() => Box(StateError('x'));

Future<Object> b() => Future.value(StateError('x'));

Iterable<Object> c(List<int> xs) => xs.map((int x) => StateError('\$x'));

List<Object> d() => List.filled(1, StateError('x'));
''');
      },
      'constructorTearOff_dotShorthand_extends_reported':
          (NoStateErrorReceiverTest t) async {
            const String src = '''
class Filter<E extends Object> {
  const Filter();
  bool test(Object e) => e is E;
}

Filter<StateError> Function() a() => Filter<StateError>.new;

Filter<StateError> b() => .new();

class StateFilter extends Filter<StateError> {}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'StateError', occurrence: 1),
              t.lintAt(src, 'new', occurrence: 1),
              t.lintAt(src, 'StateError', occurrence: 3),
            ]);
          },
      'extensionOverride_reported': (NoStateErrorReceiverTest t) async {
        const String src = '''
extension G<T extends Object> on Object {
  bool matches() => this is T;
}

bool a(Object e) => G<StateError>(e).matches();
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'StateError'),
        ]);
      },
      'cascade_and_implicitTearOff_reported':
          (NoStateErrorReceiverTest t) async {
            const String src = '''
List<Object> a(List<Object> xs) => xs..whereType<StateError>();

Iterable<StateError> Function() b(List<Object> xs) => xs.whereType;
''';
            // 返回类型标注里的 StateError 不算；隐式实例化的 tear-off 报在 `xs.whereType` 上。
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'StateError'),
              t.lintAt(src, 'xs.whereType'),
            ]);
          },
      'producerClassesAndFold_clean': (NoStateErrorReceiverTest t) async {
        // 类型形参同时在值位置与回调参数位置（fold）、类把它当值收（Completer.complete / Bag.add）：生产方。
        await t.assertNoDiagnostics('''
import 'dart:async';

T fold<T>(List<int> xs, T initial, T Function(T acc, int e) combine) =>
    initial;

class Bag<T> {
  void add(T v) {}
}

Object a(List<int> xs) =>
    fold<StateError>(xs, StateError('a'), (StateError acc, int e) => acc);

Completer<StateError> b() => Completer<StateError>();

Bag<StateError> c() => Bag();
''');
      },
      'withAndImplements_reported': (NoStateErrorReceiverTest t) async {
        const String src = '''
mixin FilterMixin<E extends Object> {
  bool test(Object e) => e is E;
}

abstract class Filter<E extends Object> {
  bool test(Object e);
}

class A with FilterMixin<StateError> {}

class B implements Filter<StateError> {
  @override
  bool test(Object e) => false;
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'StateError'),
          t.lintAt(src, 'StateError', occurrence: 1),
        ]);
      },
      'typedException_subclass_and_throw_clean':
          (NoStateErrorReceiverTest t) async {
            // 接具体异常、接 StateError 的具名子类（带名字的契约）、抛 StateError、同名的别的类都不算。
            await t.assertNoDiagnostics('''
final class StoreClosed implements Exception {}

class PrefsNotLoadedError extends StateError {
  PrefsNotLoadedError(super.message);
}

void f(void Function() body) {
  try {
    body();
  } on StoreClosed {
    return;
  } on PrefsNotLoadedError {
    return;
  }
  throw StateError('x');
}

bool g(Object e) => e is PrefsNotLoadedError;
''');
          },
      'sameNameElsewhere_clean': (NoStateErrorReceiverTest t) async {
        final String path = t.writePackageFile('lib/src/own.dart', '''
import 'dart:core' hide StateError;

class StateError implements Exception {}

bool f(Object e) => e is StateError;
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'testDirectory_notInScope': (NoStateErrorReceiverTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
bool f(Object e) => e is StateError;
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_exactCount_clean': (NoStateErrorReceiverTest t) async {
        final String path = t.writePackageFile(_allowed, '''
void f(void Function() body, void Function() other) {
  try {
    body();
  } on StateError {
    return;
  }
  try {
    other();
  } on StateError catch (e) {
    throw ArgumentError(e.message);
  }
}
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_exceeded_reportsAll': (NoStateErrorReceiverTest t) async {
        const String src = '''
void f(void Function() body) {
  try {
    body();
  } on StateError {
    return;
  }
  try {
    body();
  } on StateError {
    return;
  }
  try {
    body();
  } on StateError {
    return;
  }
}
''';
        final String path = t.writePackageFile(_allowed, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'StateError'),
          t.lintAt(src, 'StateError', occurrence: 1),
          t.lintAt(src, 'StateError', occurrence: 2),
        ]);
      },
      'allowance_unused_isStale': (NoStateErrorReceiverTest t) async {
        final String path = t.writePackageFile(_allowed, '''
void f() {}
''');
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
    },
  );
}

class NoStateErrorReceiverTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_engine';

  @override
  void setUp() {
    rule = NoStateErrorReceiver();
    super.setUp();
    patchSdkForStateError();
  }
}
