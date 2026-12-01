// fushi_compute 的失败状态码只有一处映射：`throwFfcStatus`（lib/src/fushi_compute_library.dart）。
//
// 各域绑定曾在映射之前自己判状态码再抛（AES 填充非法抛 ArgumentError、galcal 越界抛
// RangeError、整文件哈希取消抛第二种取消类型、archive 把通用的 ioError / cancelled 映射成
// 自己的失败枚举再抛、crypto 的域码 syncIoError 自判自抛……），同一个状态码在不同域里变成
// 不同的失败分类，运行期数据的失败以 Error 冲出 `on Exception` 边界（BUG-5711）。域的细化
// 一律经 `throwFfcStatus` 的参数（`inputFailure` / `inputStatuses` / `domainFailure` / `path`）。
//
// 守的形状（按 AST，不按正文正则）：`lib/` 里 `throwFfcStatus` 之外，任何一个 `throw`，只要
// 同一函数体里在它**之前**出现过「状态码判据」——`Ffc*Status.<码>` 常量（`FfcStatus` /
// `FfcCryptoStatus` / …），或在比较 / 模式里的负整数字面量（裸写的域码）——或者调用过一个
// 「状态码映射函数」（体里有状态码判据、返回非 void 的函数：先映射成失败枚举、稍后再抛的
// 写法），就报。交给 `throwFfcStatus` 的参数（域的回调）不算。
//
// 「抛」按被调函数的体派生，不只看当前函数体里的 `throw`：调用一个本库里返回 `Never`、
// 或体里（`throwFfcStatus` 的实参之外）有 `throw`、或再调这样的函数的 helper，与就地 `throw`
// 同等对待——否则判过码后包一层 `Never _raise(...)` 就绕过了单一映射。
@TestOn('vm')
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:test/test.dart';

final RegExp _statusClass = RegExp(r'^Ffc\w*Status$');

const Set<String> _comparisons = <String>{'==', '!=', '<', '<=', '>', '>='};

/// [n] 是不是「状态码判据」：`Ffc*Status.<码>` 常量，或比较 / 模式里的负整数字面量。
bool _isStatusTest(AstNode n) {
  if (n is PrefixedIdentifier) return _statusClass.hasMatch(n.prefix.name);
  if (n is PrefixExpression &&
      n.operator.type == TokenType.MINUS &&
      n.operand is IntegerLiteral) {
    final AstNode? parent = n.parent;
    return parent is ConstantPattern ||
        parent is RelationalPattern ||
        (parent is BinaryExpression &&
            _comparisons.contains(parent.operator.lexeme));
  }
  return false;
}

/// [n] 是不是在 `throwFfcStatus(...)` 的实参里（域的回调属于映射本身）。
bool _inMappingCall(AstNode n) {
  for (AstNode? p = n.parent; p != null; p = p.parent) {
    if (p is MethodInvocation && p.methodName.name == 'throwFfcStatus') {
      return true;
    }
  }
  return false;
}

/// 状态码判据 [n] 之后（同一函数体里、顺序在后）的代码是不是还处在「失败状态码」里：
/// 非 `ok` 的码都是；`status == FfcStatus.ok`（成功就先返回）之后剩下的是失败；
/// `status != FfcStatus.ok`（失败就交给 throwFfcStatus）之后剩下的是成功，不算。
bool _leavesFailure(AstNode n) {
  if (n is! PrefixedIdentifier || n.identifier.name != 'ok') return true;
  final AstNode? parent = n.parent;
  return parent is BinaryExpression && parent.operator.lexeme == '==';
}

/// [t] 是不是在一个以状态码作判据的分支里（`if` / 条件表达式的条件含状态码判据，含 `ok`）。
bool _guardedBy(AstNode t, FunctionBody body) {
  AstNode child = t;
  for (AstNode? p = t.parent; p != null && p != body; p = p.parent) {
    final Expression? condition = switch (p) {
      IfStatement(:final Expression expression) when child != expression =>
        expression,
      ConditionalExpression(:final Expression condition)
          when child != condition =>
        condition,
      _ => null,
    };
    if (condition != null) {
      final _Collect c = _Collect();
      condition.accept(c);
      if (c.tests.isNotEmpty) return true;
    }
    child = p;
  }
  return false;
}

FunctionBody? _bodyOf(AstNode n) {
  for (AstNode? p = n.parent; p != null; p = p.parent) {
    if (p is FunctionBody) return p;
  }
  return null;
}

final class _Collect extends RecursiveAstVisitor<void> {
  final List<AstNode> tests = <AstNode>[];
  final List<ThrowExpression> throws = <ThrowExpression>[];
  final List<MethodInvocation> calls = <MethodInvocation>[];

  /// 体里有状态码判据、返回非 void / Never 的函数名（状态码映射函数）。
  final Set<String> mappers = <String>{};

  /// 函数名 → 返回 `Never`、体里直接（`throwFfcStatus` 实参之外）有 `throw`、体里调用的函数名。
  final Map<String, _Fn> functions = <String, _Fn>{};

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (_isStatusTest(node)) tests.add(node);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    if (_isStatusTest(node)) tests.add(node);
    super.visitPrefixExpression(node);
  }

  @override
  void visitThrowExpression(ThrowExpression node) {
    throws.add(node);
    super.visitThrowExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    calls.add(node);
    super.visitMethodInvocation(node);
  }

  void _noteFunction(String name, TypeAnnotation? returns, FunctionBody body) {
    if (name == 'throwFfcStatus') return;
    final _Collect inner = _Collect();
    body.accept(inner);
    functions[name] = _Fn(
      returnsNever: returns?.toSource() == 'Never',
      throws: inner.throws.any((ThrowExpression t) => !_inMappingCall(t)),
      calls: <String>{
        for (final MethodInvocation m in inner.calls)
          if (m.target == null && !_inMappingCall(m)) m.methodName.name,
      },
    );
  }

  void _noteMapper(String name, TypeAnnotation? returns, FunctionBody body) {
    _noteFunction(name, returns, body);
    final String r = returns?.toSource() ?? '';
    if (r == 'void' || r == 'Never' || name == 'throwFfcStatus') return;
    final _Collect inner = _Collect();
    body.accept(inner);
    if (inner.tests.isNotEmpty) mappers.add(name);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _noteMapper(
      node.name.lexeme,
      node.returnType,
      node.functionExpression.body,
    );
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    _noteMapper(node.name.lexeme, node.returnType, node.body);
    super.visitMethodDeclaration(node);
  }
}

final class _Fn {
  const _Fn({
    required this.returnsNever,
    required this.throws,
    required this.calls,
  });

  final bool returnsNever;
  final bool throws;
  final Set<String> calls;
}

/// 会抛的本库函数名：返回 `Never`、体里有 `throw`，或（闭包到不动点）调用了会抛的函数。
Set<String> _throwers(Map<String, _Fn> functions) {
  final Set<String> out = <String>{
    for (final MapEntry<String, _Fn> e in functions.entries)
      if (e.value.returnsNever || e.value.throws) e.key,
  };
  bool grew = true;
  while (grew) {
    grew = false;
    for (final MapEntry<String, _Fn> e in functions.entries) {
      if (!out.contains(e.key) && e.value.calls.any(out.contains)) {
        out.add(e.key);
        grew = true;
      }
    }
  }
  return out;
}

/// 一组源文件（路径 → 内容）里的违规：`路径:行  throw 片段`。
List<String> statusBranchThrows(Map<String, String> sources) {
  final Map<String, (_Collect, CompilationUnit)> parsed =
      <String, (_Collect, CompilationUnit)>{};
  final Set<String> mappers = <String>{};
  final Map<String, _Fn> functions = <String, _Fn>{};
  for (final MapEntry<String, String> e in sources.entries) {
    final CompilationUnit unit = parseString(
      content: e.value,
      path: e.key,
      throwIfDiagnostics: false,
    ).unit;
    final _Collect c = _Collect();
    unit.accept(c);
    mappers.addAll(c.mappers);
    functions.addAll(c.functions);
    parsed[e.key] = (c, unit);
  }
  final Set<String> throwers = _throwers(functions);
  final List<String> out = <String>[];
  for (final MapEntry<String, (_Collect, CompilationUnit)> e
      in parsed.entries) {
    final (_Collect c, CompilationUnit unit) = e.value;
    final List<AstNode> raises = <AstNode>[
      ...c.throws,
      for (final MethodInvocation m in c.calls)
        if (m.target == null && throwers.contains(m.methodName.name)) m,
    ];
    for (final AstNode t in raises) {
      if (_inMappingCall(t)) continue;
      final FunctionBody? body = _bodyOf(t);
      if (body == null) continue;
      bool before(AstNode n) => n.offset < t.offset && _bodyOf(n) == body;
      final bool tested =
          c.tests.any((AstNode n) => before(n) && _leavesFailure(n)) ||
          _guardedBy(t, body);
      final bool mapped = c.calls.any(
        (MethodInvocation m) =>
            mappers.contains(m.methodName.name) &&
            !identical(m, t) &&
            !_inMappingCall(m) &&
            before(m),
      );
      if (tested || mapped) {
        final int line = unit.lineInfo.getLocation(t.offset).lineNumber;
        out.add('${e.key}:$line  ${t.toSource().split('\n').first}');
      }
    }
  }
  return out;
}

void main() {
  test('自检：认得出各种「判状态码后自己抛」的写法，放过不抛的分支与映射本身', () {
    const String bad = '''
void a(int code) {
  if (code == FfcStatus.badInput) {
    throw ArgumentError('pad');
  }
}
void b(int status) {
  if (status == FfcStatus.cancelled) throw FfcCancelledException(path);
}
int c(int status) {
  final x = switch (status) { FfcStatus.ioError => throw FileSystemException('x'), _ => 1 };
  return x;
}
void d(int code) {
  if (code == FfcCryptoStatus.syncIoError) throw FileSystemException('sync');
}
void e(int code) {
  if (code == -30) throw FileSystemException('sync');
}
Failure? _failureOf(int status) => switch (status) {
  FfcStatus.ok => null,
  -20 => Failure.passwordRequired,
  _ => null,
};
void f(int status, String path) {
  final Failure? failure = _failureOf(status);
  if (failure != null) throw FailureException(failure, path);
}
int g(int status) {
  if (status == FfcStatus.ok) return 1;
  throw StateError('after a failed status');
}
void h(int status) {
  if (status != FfcStatus.ok) throw StateError('not ok');
}
Never _raise(int code, String path) => throw StateError('code \$code');
void i(int status, String path) {
  if (status == FfcStatus.ioError) _raise(status, path);
}
void _fail(String path) {
  _raise(-1, path);
}
void j(int status, String path) {
  if (status != FfcStatus.ok) _fail(path);
}
''';
    expect(
      statusBranchThrows(<String, String>{'bad.dart': bad}),
      hasLength(10),
    );
    const String good = '''
void b(int status) {
  if (status == FfcStatus.badInput) return null;
  if (status != FfcStatus.ok) {
    throwFfcStatus('sym', status, inputFailure: (_) => const FormatException('x'));
  }
  // if (status == FfcStatus.badInput) throw ArgumentError('comment');
}
void c(List<int> keys, int code) {
  if (keys.isEmpty) throw ArgumentError('empty');
  if (code != FfcStatus.ok) throwFfcStatus('sym', code);
}
Failure? _domainOf(int status) => switch (status) { -20 => Failure.passwordRequired, _ => null };
void d(int status, String path) {
  if (status == FfcStatus.ok) return;
  throwFfcStatus('sym', status, domainFailure: (int s) => switch (_domainOf(s)) {
    final Failure f => FailureException(f, path, s),
    null => null,
  });
}
Element f(int status) {
  if (status != FfcStatus.ok) {
    throwFfcStatus('sym', status);
  }
  for (final Element e in elements) {
    if (e.isRoot) return e;
  }
  throw InvariantError('no root element');
}
Outcome e(int code) => switch (code) {
  FfcStatus.ok => Outcome.ok,
  -20 => Outcome.clear,
  _ => throwFfcStatus('sym', code),
};
''';
    expect(statusBranchThrows(<String, String>{'good.dart': good}), isEmpty);
  });

  test('lib/ 里失败状态码只经 throwFfcStatus 映射', () {
    final Map<String, String> sources = <String, String>{
      for (final File f in Directory(
        'lib',
      ).listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') &&
            // 映射本身：throwFfcStatus 的定义在这里。
            !f.path
                .replaceAll(r'\', '/')
                .endsWith('fushi_compute_library.dart'))
          f.path.replaceAll(r'\', '/'): f.readAsStringSync(),
    };
    expect(sources.length, greaterThan(20), reason: '扫描面塌了守卫就是假绿');
    expect(
      statusBranchThrows(sources),
      isEmpty,
      reason:
          '这些 throw 在判过状态码（或调过状态码映射函数）之后：改成 '
          'throwFfcStatus(symbol, status, …)，域的细化走它的 inputFailure / '
          'inputStatuses / domainFailure / path 参数',
    );
  });
}
