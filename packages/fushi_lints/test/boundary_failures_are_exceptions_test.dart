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
        // 抛 Exception、编程错误白名单里的原生库加载失败（继承 fushi_failures 的
        // NativeLibraryUnavailableError）、有静态类型担保的强转（num → int）、转成 Object? 都
        // 不算。（UnimplementedError / AssertionError 的白名单按 dart:core 的声明认，测试用的
        // mock SDK 里没有它们。）
        await t.assertNoDiagnostics('''
import 'package:fushi_failures/src/native_library_unavailable.dart';
import 'package:fushi_failures/src/programming_errors.dart';

final class FushiFooUnavailableError extends NativeLibraryUnavailableError {}

int lifecycle() => throw InvariantError('db before init');
int contract(int n) => n < 0 ? throw ContractError.value(n, 'n') : n;

class PeerSilent implements Exception {}

int a(int x) => x < 0 ? throw PeerSilent() : x;
int d() => throw FushiFooUnavailableError();

Object? boundary(num n, dynamic j) {
  try {
    a(1);
    d();
    lifecycle();
    contract(1);
    final Object? o = j as Object?;
    return (n as int) + (o == null ? 0 : 1);
  } on Exception {
    return null;
  }
}
''');
      },
      'untrustedShapeOps_reported_typedInvariants_clean':
          (BoundaryFailuresTest t) async {
            // 隐式半边按数据来处认：split 结果上可能越界的定位访问、JSON 形状映射 / 进程外映射
            // 的查表结果上的 !、外部输入解析结果上的 !、dynamic 上的 ! 以 Error 失败，计；有类型
            // 的集合上的一般访问（l.first、l[0]、值有类型的映射查表 !、firstWhere）是本进程的
            // 不变式，不计；split 至少给一段，.first / .last / [0] 不计。
            const String src = '''
class Link {
  Map<String, String> get queryParameters => <String, String>{};
}

String boundary(
  Link link,
  String raw,
  List<String> l,
  Map<String, String> typed,
  Map<String, dynamic> json,
  dynamic d,
) {
  try {
    final List<String> parts = raw.split(':');
    final String a = raw.split(':')[1];
    final String b = parts[2];
    final String c = json['k']!;
    final String q = link.queryParameters['q']!;
    final int n = int.tryParse(raw)!;
    final int g = d!;
    final String ok1 = parts.first + parts.last + parts[0];
    final String ok2 = typed['k']! + l.first + l[0];
    final String ok3 = l.firstWhere((String x) => x == raw);
    return '\$a\$b\$c\$q\$n\$g\$ok1\$ok2\$ok3';
  } on Exception {
    return '';
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, "raw.split(':')[1]"),
              t.lintAt(src, 'parts[2]'),
              t.lintAt(src, "json['k']!"),
              t.lintAt(src, "link.queryParameters['q']!"),
              t.lintAt(src, 'int.tryParse(raw)!'),
              t.lintAt(src, 'd!'),
            ]);
          },
      'shapeVariants_var_chain_jsonList_reported':
          (BoundaryFailuresTest t) async {
            // 写法变体绕不过去（PR #4738 复审 nit）：只赋值一次的 `var` 局部变量与 `final` 同样追；
            // split 链上的 toList / where 透传；JSON 形状列表（List<dynamic> / List<Object?>）上的
            // 定位访问与映射对称地算。再被赋值过的局部变量按它的全部取值追：任意一次是 split
            // 链就算（PR #4738 第二次复审 nit：重新赋值不让来源消失）。
            const String src = '''
String boundary(String raw, List<dynamic> jl, List<Object?> ol) {
  try {
    var parts = raw.split(':');
    final String a = parts[1];
    final String b = raw.split(':').toList()[1];
    final String c = raw.split(',').where((String s) => s.isNotEmpty).toList()[2];
    final Object? d = jl[2];
    final Object? e = ol.first;
    var moved = raw.split(';');
    moved = <String>['x', 'y'];
    final String ok = moved[1];
    return '\$a\$b\$c\$d\$e\$ok';
  } on Exception {
    return '';
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'parts[1]'),
              t.lintAt(src, "raw.split(':').toList()[1]"),
              t.lintAt(
                src,
                "raw.split(',').where((String s) => s.isNotEmpty).toList()[2]",
              ),
              t.lintAt(src, 'jl[2]'),
              t.lintAt(src, 'ol.first'),
              t.lintAt(src, 'moved[1]'),
            ]);
          },
      'reassignedOrShadowedGuard_reported': (BoundaryFailuresTest t) async {
        // 段数守卫按指代认同一个变量（PR #4738 第二次复审 nit 的三种绕过写法）：退回另一个
        // 分隔符的再赋值照样是来源；外层判过段数、内层块里同名的新变量不算被校验；判过长度
        // 之后被再赋值的变量，校验作废。对照组：同一变量、没再写过的守卫照常放过。
        const String src = '''
String boundary(String raw, String other, List<dynamic> m) {
  try {
    var p = 'x'.split(':');
    p = raw.split(';');
    final String a = p[1];
    final List<String> q = raw.split(':');
    String b = '';
    if (q.length >= 2) {
      final String kept = q[1];
      {
        final List<String> q = other.split(':');
        b = q[1] + kept;
      }
    }
    List<dynamic> l = <dynamic>[];
    Object? c;
    if (l.length >= 2) {
      l = m;
      c = l[1];
    }
    return '\$a\$b\$c';
  } on Exception {
    return '';
  }
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'p[1]'),
          t.lintAt(src, 'q[1]', occurrence: 1),
          t.lintAt(src, 'l[1]'),
        ]);
      },
      'syncCallbackClosures_inlined_asyncCallbacksNot':
          (BoundaryFailuresTest t) async {
            // PR #4738 第三次复审：交给 SDK 同步回调成员（map / where / fold …）的闭包在调用处
            // 执行，体里的访问并入边界的 try 体；交给它们的函数 / 构造 tear-off 算一次访问；
            // 外面判过段数的校验穿过闭包照样认。交给 Future.then 的回调不在这里抛，不算。
            const String src = '''
class Foo {
  Foo.fromJson(Map<String, dynamic> j) : v = j['v'] as int;
  final int v;
}

class EmptyError extends Error {}

int parse(String s) => s.isEmpty ? throw EmptyError() : 1;

Object? boundary(
  String raw,
  List<dynamic> items,
  List<Map<String, dynamic>> maps,
  Future<int> f,
) {
  try {
    final List<String> parts = raw.split(':');
    final List<String> a = <int>[0].map((int _) => parts[1]).toList();
    final List<String> b = <int>[0].map((int _) => raw.split(':')[1]).toList();
    final List<Object?> c = items.map((e) => e as Map<String, dynamic>).toList();
    final List<int> d = <String>['a'].map(parse).toList();
    final List<Foo> e = maps.map(Foo.fromJson).toList();
    if (parts.length >= 2) {
      final List<String> g = <int>[0].map((int _) => parts[1]).toList();
      a.addAll(g);
    }
    f.then((int _) => parts[1]);
    return '\$a\$b\$c\$d\$e';
  } on Exception {
    return null;
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'parts[1]'),
              t.lintAt(src, "raw.split(':')[1]"),
              t.lintAt(src, 'e as Map<String, dynamic>'),
              t.lintAt(src, 'parse', occurrence: 1),
              t.lintAt(src, 'Foo.fromJson', occurrence: 1),
            ]);
          },
      'syncCallbacks_thirdPartyRegistryAndHigherOrderBodies':
          (BoundaryFailuresTest t) async {
            // PR #4738 第四次复审 + BUG-5748：同步回调不止 SDK。package:collection 登记过的成员
            // （按声明库认，`sortedBy` 这种把回调转交出去、按体认不出来的靠登记表）、
            // `LinkedHashMap.fromIterable`、本仓库 / 别的包里在体内同步调用形参的高阶函数
            // （`f()` / `f.call()`），闭包都并入边界的 try 体。被调方自己 catch 住的、
            // 存起来以后再调的、async 体里调的不算。（动态列表的下标本身也是来源，与强转各报一处。）
            const String src = '''
import 'dart:collection';

import 'package:collection/collection.dart';
import 'package:fushi_engine/guard.dart';

T guard<T>(T Function() body) => body();

T viaCall<T>(T Function() body) {
  return body.call();
}

T? caught<T>(T Function() body) {
  try {
    return body();
  } on Object {
    return null;
  }
}

T? caughtAll<T>(T Function() body) {
  try {
    return body();
  } catch (e) {
    return null;
  }
}

T? caughtError<T>(T Function() body) {
  try {
    return body();
  } on FormatException {
    rethrow;
  } on Error catch (e) {
    throw Exception('wrapped: \$e');
  }
}

T? narrowCatch<T>(T Function() body) {
  try {
    return body();
  } on FormatException {
    return null;
  }
}

T? rethrowCatch<T>(T Function() body) {
  try {
    return body();
  } catch (e) {
    print(e);
    rethrow;
  }
}

T? throwSameCatch<T>(T Function() body) {
  try {
    return body();
  } on Object catch (e) {
    throw e;
  }
}

T? partialRethrowFirst<T>(T Function() body) {
  try {
    return body();
  } on TypeError {
    rethrow;
  } catch (_) {
    return null;
  }
}

class ShapeError extends Error {}

T shapeGuard<T>(T Function() body) {
  try {
    return body();
  } on TypeError {
    throw Exception('shape');
  }
}

final List<Object? Function()> _queue = <Object? Function()>[];

void later(Object? Function() body) {
  _queue.add(body);
}

Future<T> asyncRun<T>(T Function() body) async => body();

Object? boundary(List<dynamic> items) {
  try {
    final Object? a = items.firstWhereOrNull((e) => e as bool);
    final Object b = items.sortedBy((e) => e as num);
    final Object d = LinkedHashMap<String, Object?>.fromIterable(
      items,
      key: (e) => e as String,
    );
    final int f = guard(() => items[0] as int);
    final int g = viaCall(() => items[1] as int);
    final int? h = caught(() => items[2] as int);
    later(() => items[3] as int);
    asyncRun(() => items[4] as int);
    final int i = engineGuard(() => items[5] as int);
    final int? j = caughtAll(() => items[6] as int);
    final int? k = caughtError(() => items[7] as int);
    final int? l = narrowCatch(() => items[8] as int);
    final int? m = rethrowCatch(() => items[9] as int);
    final int? n = throwSameCatch(() => items[10] as int);
    final int? o = partialRethrowFirst(() => items[11] as int);
    final dynamic dyn = items;
    final int p = shapeGuard(() => dyn as int);
    final int q = shapeGuard(() => throw ShapeError());
    final Object? r = shapeGuard(() => items[12]);
    return '\$a\$b\$d\$f\$g\$h\$i\$j\$k\$l\$m\$n\$o\$p\$q\$r';
  } on Exception {
    return null;
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'e as bool'),
              t.lintAt(src, 'e as num'),
              t.lintAt(src, 'e as String'),
              t.lintAt(src, 'items[0] as int'),
              t.lintAt(src, 'items[0]'),
              t.lintAt(src, 'items[1] as int'),
              t.lintAt(src, 'items[1]'),
              t.lintAt(src, 'items[5] as int'),
              t.lintAt(src, 'items[5]'),
              // 被调方的 catch 接不住 Error（只接 Exception 族）、接住后 rethrow / 抛回同一个
              // 失败、或排在前面的只接一部分 Error 的子句 rethrow：失败照样浮到调用处（PR #4738 第五次复审）。
              t.lintAt(src, 'items[8] as int'),
              t.lintAt(src, 'items[8]'),
              t.lintAt(src, 'items[9] as int'),
              t.lintAt(src, 'items[9]'),
              t.lintAt(src, 'items[10] as int'),
              t.lintAt(src, 'items[10]'),
              t.lintAt(src, 'items[11] as int'),
              t.lintAt(src, 'items[11]'),
              // 被调方只接一部分 Error（parseUntrusted 那样按类型接住再翻译）：失败类型全被接住的
              // 形状来源（`dyn as int` 的 TypeError）不计；没接住的（下标的 RangeError）、显式抛的
              // 别的 Error 照计。
              t.lintAt(src, 'throw ShapeError()'),
              t.lintAt(src, 'items[12]'),
            ]);
          },
      'shapeOnlyCallee_helperByKind': (BoundaryFailuresTest t) async {
        // parseUntrusted 型被调方（三种形状类 Error 全接、翻成 Exception）：闭包里调的本仓库 helper
        // 只做强转（经一层转手也一样）时被接住、不报；helper 里显式抛别的 Error 时照报（PR #4738
        // 第六次复审：mock SDK 补上 NoSuchMethodError / RangeError 后这条正向分支才测得到）。
        t.patchSdkForShapeErrors();
        const String src = '''
class HelperError extends Error {}

T parseShape<T>(T Function() body) {
  try {
    return body();
  } on TypeError {
    throw FormatException();
  } on NoSuchMethodError {
    throw FormatException();
  } on RangeError {
    throw FormatException();
  }
}

int castOnly(dynamic v) => v as int;

int castViaHelper(dynamic v) => castOnly(v) + 1;

int explicitError(dynamic v) {
  if (v == null) throw HelperError();
  return 0;
}

int boundary(dynamic v) {
  try {
    final int a = parseShape(() => castViaHelper(v));
    final int b = parseShape(() => explicitError(v));
    return a + b;
  } on Exception {
    return 0;
  }
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'explicitError', occurrence: 1),
        ]);
      },
      'throwWithStackTraceOfCaught_isRethrow': (BoundaryFailuresTest t) async {
        // 被调方 catch 住后 `Error.throwWithStackTrace(e, st)` 原样带出去 = rethrow：闭包里的形状来源
        // 照样浮到调用处；抛的是新造的异常（不是接住的那个）才算接住。
        t.patchSdkForShapeErrors();
        const String src = '''
T passOn<T>(T Function() body) {
  try {
    return body();
  } catch (e, st) {
    Error.throwWithStackTrace(e, st);
  }
}

T translate<T>(T Function() body) {
  try {
    return body();
  } catch (e, st) {
    Error.throwWithStackTrace(FormatException(), st);
  }
}

int boundary(List<dynamic> items) {
  try {
    final int a = passOn(() => items[0] as int);
    final int b = translate(() => items[1] as int);
    return a + b;
  } on Exception {
    return 0;
  }
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'items[0] as int'),
          t.lintAt(src, 'items[0]'),
        ]);
      },
      'syncCallbackRegistry_keyedByDeclaringLibrary':
          (BoundaryFailuresTest t) async {
            // 登记表按声明库认：别的包里同名的 `sortedBy`（把回调存起来，不在调用处调）不算。
            const String src = '''
import 'package:third/sorting.dart';

Object? boundary(List<dynamic> items) {
  try {
    return items.sortedBy((e) => e as num);
  } on Exception {
    return null;
  }
}
''';
            await t.assertNoDiagnostics(src);
          },
      'lengthGuardedSplit_notReported': (BoundaryFailuresTest t) async {
        // 先判过段数、段数够这次下标的定位访问是带校验的解析，不计（PR #4738 复审：
        // `parseProcStatStartTime` 先判 `fields.length < 20` 再取 `fields[19]`）。段数校验不够
        // 下标的、变量下标的照计。
        const String src = '''
int? boundary(String raw) {
  try {
    final List<String> fields = raw.split(' ');
    if (fields.length < 20) {
      throw Exception('short');
    }
    final String a = fields[19];
    final List<String> kv = raw.split('=');
    final String? b = kv.length >= 2 ? kv[1] : null;
    final String? c = kv.length == 2 && kv[1].isNotEmpty ? kv[1] : null;
    final List<String> path = raw.split('/');
    if (path.length > 2) {
      final String d = path[path.length - 2];
      if (d.isEmpty) return null;
    }
    final List<String> one = raw.split('|');
    if (one.isEmpty || one.length < 2) return null;
    final String e = one[1];
    final List<String> weak = raw.split('#');
    if (weak.length < 2) return null;
    final String f = weak[2];
    final int i = raw.length;
    final String g = fields[i];
    return a.length + (b?.length ?? 0) + (c?.length ?? 0) + e.length +
        f.length + g.length;
  } on Exception {
    return null;
  }
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'weak[2]'),
          t.lintAt(src, 'fields[i]'),
        ]);
      },
      'typeCheckedCasts_and_guardedJsonList_notReported':
          (BoundaryFailuresTest t) async {
            // 判过型再转的解码写法不会失败，不算来源；判的不是同一个取值、判的类型不同、或没判
            // 的照算。JSON 形状列表上判过段数的定位访问同样不算；集合字面量里的 `if` 与 `if` 语句一样支配它的分支。
            const String src = '''
String boundary(Map<String, dynamic> m, Object? raw, List<dynamic> args) {
  try {
    final String a = m['t'] is String ? m['t'] as String : '';
    if (raw is! Map || raw['n'] is! String) return '';
    final String b = raw['n'] as String;
    final String? c = m['k'] is String ? m['k'] as String? : null;
    final Object? d = (args.isNotEmpty && args.first is Map) ? args.first as Map : null;
    final int e = m['t'] is String ? m['u'] as int : 0;
    final int f = m['v'] is num ? m['v'] as int : 0;
    final String g = m['w'] as String;
    final Object? h = args.length >= 3 ? args[2] : null;
    final List<String> i = <String>[
      for (final Object? x in args)
        if (x is Map && x['t'] is String) x['t'] as String else '',
      for (final Object? x in args)
        if (x is! Map || x['k'] is! String) '' else x['k'] as String,
      for (final Object? x in args)
        if (x is Map) x['u'] as String,
    ];
    return '\$a\$b\$c\$d\$e\$f\$g\$h\$i';
  } on Exception {
    return '';
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, "m['u'] as int"),
              t.lintAt(src, "m['v'] as int"),
              t.lintAt(src, "m['w'] as String"),
              t.lintAt(src, "x['u'] as String"),
            ]);
          },
      'unavailableByName_notWhitelisted': (BoundaryFailuresTest t) async {
        // 白名单按类型认，不按类名后缀：运行期状态起名 *UnavailableError、却不继承
        // NativeLibraryUnavailableError，照样是运行期 Error；同名的冒牌基类（别的库里声明的
        // NativeLibraryUnavailableError）也不算。
        const String src = '''
class NativeLibraryUnavailableError extends Error {}

class InvariantError extends Error {
  InvariantError(Object? message);
}

final class SrsStoreUnavailableError extends Error {}

int lookalike() => throw InvariantError('not the fushi_failures one');

final class FakeNativeUnavailableError extends NativeLibraryUnavailableError {}

int store() => throw SrsStoreUnavailableError();
int fake() => throw FakeNativeUnavailableError();

int boundary() {
  try {
    return store() + fake() + lookalike();
  } on Exception {
    return 0;
  }
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'store', occurrence: 1),
          t.lintAt(src, 'fake', occurrence: 1),
          t.lintAt(src, 'lookalike', occurrence: 1),
        ]);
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

const String _programmingErrors = '''
// 测试用 mock SDK 没有 StateError / ArgumentError，按类型认的白名单只看声明库 + 类名，
// 继承链换成 Error 不影响判定。
final class InvariantError extends Error {
  InvariantError(Object? message);
}

final class ContractError extends Error {
  ContractError(Object? message, [String? name]);

  ContractError.value(Object? value, [String? name, Object? message]);
}
''';

const String _codec = '''
class ClosedError extends Error {}

String decode(Map<String, dynamic> json) => json['name'] as String;

void open() {
  throw ClosedError();
}
''';

/// 本仓库别的包里的同步高阶函数（按体派生，BUG-5748）。
const String _engineGuard = '''
T engineGuard<T>(T Function() body) {
  final T out = body();
  return out;
}
''';

/// package:collection 的最小替身：`firstWhereOrNull` 在体内直接调用回调（按体也认得出），
/// `sortedBy` 把回调转交给 `sortBy`（只有登记表认得出）。
const String _collection = '''
extension IterableExtension<T> on Iterable<T> {
  T? firstWhereOrNull(bool Function(T element) test) {
    for (final T element in this) {
      if (test(element)) return element;
    }
    return null;
  }

  List<T> sortedBy<K extends Comparable<K>>(K Function(T element) keyOf) {
    final List<T> elements = toList();
    elements.sortBy<K>(keyOf);
    return elements;
  }
}

extension ListExtensions<E> on List<E> {
  void sortBy<K extends Comparable<K>>(K Function(E element) keyOf) {}
}
''';

/// 第三方包里与登记成员同名、但把回调存起来的 `sortedBy`。
const String _thirdSorting = '''
final List<Object?> _keys = <Object?>[];

extension ThirdSorting<T> on Iterable<T> {
  List<T> sortedBy<K>(K Function(T element) keyOf) {
    _keys.add(keyOf);
    return toList();
  }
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
      ..addFile('lib/fake.g.dart', _fakeGenerated)
      ..addFile('lib/guard.dart', _engineGuard);
    newPackage('third')
      ..addFile('lib/third.dart', _third)
      ..addFile('lib/sorting.dart', _thirdSorting);
    newPackage('collection').addFile('lib/collection.dart', _collection);
    newPackage('fushi_failures')
      ..addFile('lib/src/programming_errors.dart', _programmingErrors)
      ..addFile(
        'lib/src/native_library_unavailable.dart',
        'abstract class NativeLibraryUnavailableError extends Error {}\n',
      );
    super.setUp();
  }
}
