import 'package:fushi_lints/src/rules/boundary_failures_are_exceptions.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<BoundaryFailuresTest>(
    BoundaryFailuresTest.new,
    <String, RuleCase<BoundaryFailuresTest>>{
      'explicitStateError_downstream_reportedAtBoundaryAccess':
          (BoundaryFailuresTest t) async {
            // BUG-5657：收窄成 on Exception 的边界，下游以 StateError 抛出的运行期失败穿过它。
            const String src = '''
class PeerSilentError extends Error {}

int deep(int x) {
  if (x < 0) throw PeerSilentError();
  return x;
}

int mid(int x) => deep(x) + 1;

int boundary(int x) {
  try {
    return mid(x);
  } on Exception {
    return 0;
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'mid', occurrence: 1),
            ]);
          },
      'directThrowAndCast_inBoundaryBody_reported':
          (BoundaryFailuresTest t) async {
            const String src = '''
class MissingError extends Error {}

String boundary(Object? raw, dynamic json) {
  try {
    if (raw == null) throw MissingError();
    final String a = raw as String;
    final int b = json!;
    return '\$a\$b';
  } on Exception {
    return '';
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'throw MissingError()'),
              t.lintAt(src, 'raw as String'),
              t.lintAt(src, 'json!'),
            ]);
          },
      'exceptionsWhitelistAndTypedCasts_clean': (BoundaryFailuresTest t) async {
        // 抛 Exception、编程错误白名单里的原生库加载失败（*UnavailableError）、有静态类型
        // 担保的强转（num → int）、转成 Object? 都不算。（UnimplementedError / AssertionError
        // 的白名单按 dart:core 的声明认，测试用的 mock SDK 里没有它们。）
        await t.assertNoDiagnostics('''
final class FushiFooUnavailableError extends Error {}

class PeerSilent implements Exception {}

int a(int x) => x < 0 ? throw PeerSilent() : x;
int d() => throw FushiFooUnavailableError();

Object? boundary(num n, dynamic j) {
  try {
    a(1);
    d();
    final Object? o = j as Object?;
    return (n as int) + (o == null ? 0 : 1);
  } on Exception {
    return null;
  }
}
''');
      },
      'catchAllOrInnerCatch_notBoundaryOrHandled':
          (BoundaryFailuresTest t) async {
            // catch-all 不是收窄边界；边界里面的 try 接住了、同一函数里外层 try 接住了，都有人处理；
            // 只经 rethrow 离开的 on Exception 不是边界。
            await t.assertNoDiagnostics('''
class ClosedError extends Error {}

int deep() => throw ClosedError();

int all() {
  try {
    return deep();
  } catch (e) {
    return 0;
  }
}

int inner() {
  try {
    try {
      return deep();
    } on Error {
      return 1;
    }
  } on Exception {
    return 0;
  }
}

int outer() {
  try {
    try {
      return deep();
    } on Exception {
      return 1;
    }
  } catch (_) {
    return 0;
  }
}

int rethrows() {
  try {
    return deep();
  } on Exception {
    rethrow;
  }
}
''');
          },
      'async_onlyWhenAwaited_nestedOnlyInnermost':
          (BoundaryFailuresTest t) async {
            const String src = '''
class ClosedError extends Error {}

Future<int> load() async => throw ClosedError();

Future<int> boundary() async {
  try {
    load();
    try {
      return await load();
    } on Exception {
      return 1;
    }
  } on Exception {
    return 0;
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'load', occurrence: 2),
            ]);
          },
      'crossLibrary_repoPackageDerived_thirdPartyNot':
          (BoundaryFailuresTest t) async {
            // 跨库按解析树派生：本仓库的包（fushi_*）里的 StateError、下标上的强转都算；第三方
            // 包的 Error 是它的契约，不往里派生。
            const String src = '''
import 'package:fushi_engine/codec.dart';
import 'package:third/third.dart';

Object boundary(Map<String, dynamic> m) {
  try {
    decode(m);
    open();
    third();
    return 0;
  } on Exception {
    return 1;
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'decode', occurrence: 0),
              t.lintAt(src, 'open', occurrence: 0),
            ]);
          },
      'generatedLibrary_notDerived_misnamedHandwrittenIs':
          (BoundaryFailuresTest t) async {
            // 生成库（文件名合生成模式、文件头带生成标记）里的 Error 是生成器的契约，不往里派生；
            // 手写文件起名 *.g.dart、头上没有生成标记的照样派生。
            const String src = '''
import 'package:fushi_engine/strings.g.dart';
import 'package:fushi_engine/fake.g.dart';

Object boundary() {
  try {
    generated();
    handwritten();
    return 0;
  } on Exception {
    return 1;
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'handwritten', occurrence: 0),
            ]);
          },
    },
  );
}

const String _generated = '''
// GENERATED CODE - DO NOT MODIFY BY HAND
class LookupError extends Error {}

String generated() => throw LookupError();
''';

const String _fakeGenerated = '''
class HandError extends Error {}

void handwritten() {
  throw HandError();
}
''';

const String _codec = '''
class ClosedError extends Error {}

String decode(Map<String, dynamic> json) => json['name'] as String;

void open() {
  throw ClosedError();
}
''';

const String _third = '''
class ContractError extends Error {}

void third() {
  throw ContractError();
}
''';

class BoundaryFailuresTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = BoundaryFailuresAreExceptions();
    newPackage('fushi_engine')
      ..addFile('lib/codec.dart', _codec)
      ..addFile('lib/strings.g.dart', _generated)
      ..addFile('lib/fake.g.dart', _fakeGenerated);
    newPackage('third').addFile('lib/third.dart', _third);
    super.setUp();
  }
}
