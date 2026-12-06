/// 「按原始返回码分流后抛」扫描（`ffi_guard_first_guard_test.dart` 的结构约束）。
///
/// 纯 Dart，不 import flutter_test，守卫与临时变异脚本共用同一份判据。源码用
/// `package:analyzer` 的 [parseString] 解析成**未解析 AST**，按语法树走控制流，
/// 不按文本猜分支结构。
///
/// **原始码引用**：一处拿不出自 [NativeCallException] 的值去对 `FfiStatus.<x>` 的引用——
/// 比较（`==` / `!=` / `<` …任一侧）、常量 / 关系模式（`case FfiStatus.x`、
/// `(status: FfiStatus.x, …)`，switch 语句 / 表达式、if-case、解构都算）、或者把
/// `FfiStatus.<x>` 存进别的名字 / 集合（`const bad = FfiStatus.badInput`、
/// `{FfiStatus.x}.contains(s)`；顶层 / 字段常量的名字之后每次引用同样算）。被比较的
/// 那一侧叫什么、是不是别名（`final st = r.status`、记录解构
/// `final (status: int s, …) = r`）都不影响：`FfiStatus.<x>` 只对返回码有意义。
///
/// **分流后的区域**：原始码引用所在的那条语句整条（then / else / case 体 / 三元两支 /
/// 闭包），加上它之后同一块里的后续语句，块走完再接着往外层块的后续语句走（guard-clause
/// 先 return / continue / break 再抛、先 return 再条件抛，都在这里），直到函数体为止；
/// 途中遇到一条把返回码交给 `NativeCalls` 的语句（表达式 / 变量声明 / return 语句里调了
/// `check` / `_check` / `handle` / `callBytes` / `callJson`，失败时它们自己抛带原因的
/// 异常）就停：再往后的代码只在成功时走得到。
///
/// 区域里有一处 `throw`、抛的东西里不带 [NativeCallException] 对象（`throw failed`、
/// `throw X(failed.error)`、`throw X(e.explain(…))` 带着 `<p>_last_error` 的原因），或者调了一个
/// 「调了就抛」的函数、实参里不带 [NativeCallException] 对象（`if (s != FfiStatus.ok)
/// throwStatus(op, s)`：抛被藏进 helper，与就地 `throw` 是同一回事。「调了就抛」按被调函数的体
/// 派生（[_neverNames]：返回 `Never`、`=> throw …`、没有 `return` 且每条路径都以 throw 结束的
/// 块体，`void` / 省略返回类型的都算）；跨文件的由调用方经 `neverHelpers` 传进来（
/// [neverReturningFunctions] 在全部绑定文件的声明表上求同一个不动点），并作本文件不动点的初值：
/// 本文件里只转调跨文件 helper 的私有函数同样认得出），就是按原始返回码分流后抛：原因没人读、
/// 丢了，失败定性也绕开了 `NativeCalls.classify`。要按失败码分流，先
/// `calls.failure(fn, (f) => f(…))`，按 `failed.status` 分支，异常里带上 `failed.error`。
/// 「`badInput` 当作没有：先 `return null`，再 `calls.check`」这种写法不在其列。
///
/// 交给 `NativeCalls` 的「按输入拒收」声明（`calls.failure(fn, (f) => f(…), inputStatuses: {FfiStatus.x})`
/// 等调用的 `inputStatuses:` 实参）不是原始码引用：码交进去由 `NativeCalls.classify` 定性，不是
/// 绑定自己分流。
///
/// 出自 [NativeCallException] 的值（豁免）：类型写成 `NativeCallException` /
/// `NativeCallException?` 的变量、形参、模式变量，由 `….failure(` 赋值的变量，
/// `on NativeCallException catch (e)` 的 `e`，以及由这些变量（或其 `.status`）
/// 赋值的别名；`NativeCallException(status: FfiStatus.x)` 对象模式同样豁免。名字按
/// 文件收集，不分作用域（原始码变量不会被写成 NativeCallException 类型）。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'ast_receiver.dart';

/// [source] 里按原始返回码分流后抛的原始码引用所在行（1 起算），升序去重。
///
/// [neverHelpers]：别的文件里声明的「调了就抛」的函数名（[neverReturningFunctions] 收集）。它们是
/// 本文件不动点的初值：本文件里转调它们的函数同样按「调了就抛」算。
List<int> rawStatusThrowLines(
  String source, {
  Set<String> neverHelpers = const <String>{},
}) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _Failures failures = _Failures.of(
    unit,
    _neverNames(<CompilationUnit>[unit], seed: neverHelpers),
  );
  final Set<String> codeConstants = _codeConstants(unit, failures);
  final Set<int> lines = <int>{};
  for (final AstNode scope in _scopes(unit)) {
    final _ScopeScan scan = _ScopeScan(failures, codeConstants);
    scope.accept(scan);
    for (final AstNode ref in scan.rawRefs) {
      if (_regionThrows(ref, scope, failures)) {
        lines.add(unit.lineInfo.getLocation(ref.offset).lineNumber);
      }
    }
  }
  return lines.toList()..sort();
}

/// [sources] 里声明的「调了就抛」的函数 / 方法名（顶层与类型成员，判据见 [_neverNames]）。
///
/// 全部源码的声明收成一张表、在整张表上求一个不动点，不按文件各求一次：一个文件里的 helper
/// 转调另一个文件里的 helper，同样收得进来。
Set<String> neverReturningFunctions(Iterable<String> sources) =>
    _neverNames(<CompilationUnit>[
      for (final String source in sources)
        parseString(content: source, throwIfDiagnostics: false).unit,
    ]);

/// 「调了就抛」的函数 / 方法：**按体派生**，不只认字面写成 `Never` 的返回类型。满足任一条：
/// - 返回类型写成 `Never`；
/// - 体是 `=> throw …`（不写返回类型、写成 `void` 都算）；
/// - 同步块体里没有 `return`（不跨闭包 / 局部函数），且块的每条路径都以 throw 结束
///   （[_blockAlwaysThrows]：某条语句一定抛；`if` 两支都一定抛）。
///
/// 调用一个已认出的这类函数与就地 throw 同等（`void _raise(int s) { _fail(s); }`），按不动点收齐。
/// [units] 的声明合成一张表求不动点；[seed] 是已知的「调了就抛」的名字（别处收来的），作初值参与
/// 同一个收敛循环，结果含 [seed]。
Set<String> _neverNames(
  Iterable<CompilationUnit> units, {
  Set<String> seed = const <String>{},
}) {
  bool isNever(TypeAnnotation? t) => t is NamedType && t.name.lexeme == 'Never';
  final List<(String, TypeAnnotation?, FunctionBody)> declarations =
      <(String, TypeAnnotation?, FunctionBody)>[
        for (final CompilationUnit unit in units)
          for (final AstNode scope in _scopes(unit))
            if (scope is FunctionDeclaration)
              (
                scope.name.lexeme,
                scope.returnType,
                scope.functionExpression.body,
              )
            else if (scope is MethodDeclaration)
              (scope.name.lexeme, scope.returnType, scope.body),
      ];
  final Set<String> out = <String>{...seed};
  while (true) {
    final Set<String> next = <String>{
      for (final (String name, TypeAnnotation? type, FunctionBody body)
          in declarations)
        if (!out.contains(name) &&
            (isNever(type) || _bodyAlwaysThrows(body, out)))
          name,
    };
    if (next.isEmpty) return out;
    out.addAll(next);
  }
}

/// 同步函数体 [body] 的每条路径都以 throw（或调用 [throwing] 里的函数）结束。
bool _bodyAlwaysThrows(FunctionBody body, Set<String> throwing) {
  if (body.isAsynchronous || body.isGenerator) return false;
  if (body is ExpressionFunctionBody) {
    return _isThrowExpression(body.expression, throwing);
  }
  if (body is! BlockFunctionBody) return false;
  final _ReturnFinder returns = _ReturnFinder();
  body.block.accept(returns);
  return !returns.found && _blockAlwaysThrows(body.block, throwing);
}

bool _isThrowExpression(Expression e, Set<String> throwing) {
  final Expression x = e.unParenthesized;
  return x is ThrowExpression ||
      x is RethrowExpression ||
      (x is MethodInvocation && throwing.contains(x.methodName.name));
}

bool _blockAlwaysThrows(Statement s, Set<String> throwing) => switch (s) {
  ExpressionStatement(:final Expression expression) => _isThrowExpression(
    expression,
    throwing,
  ),
  Block(:final NodeList<Statement> statements) => statements.any(
    (Statement t) => _blockAlwaysThrows(t, throwing),
  ),
  IfStatement(
    :final Statement thenStatement,
    :final Statement? elseStatement,
  ) =>
    elseStatement != null &&
        _blockAlwaysThrows(thenStatement, throwing) &&
        _blockAlwaysThrows(elseStatement, throwing),
  _ => false,
};

/// 体里（不跨闭包 / 局部函数）有没有 `return`。
class _ReturnFinder extends RecursiveAstVisitor<void> {
  bool found = false;

  @override
  void visitReturnStatement(ReturnStatement node) {
    found = true;
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {}
}

/// 作用单元：顶层声明，类型声明（class / mixin / enum / extension / extension
/// type）里逐个成员。
Iterable<AstNode> _scopes(CompilationUnit unit) sync* {
  for (final CompilationUnitMember m in unit.declarations) {
    final List<ClassMember>? members = switch (m) {
      ClassDeclaration() => m.body.members,
      MixinDeclaration() => m.body.members,
      EnumDeclaration() => m.body.members,
      ExtensionDeclaration() => m.body.members,
      ExtensionTypeDeclaration() => m.body.members,
      _ => null,
    };
    if (members == null) {
      yield m;
    } else {
      yield* members;
    }
  }
}

/// 顶层变量 / 字段里初值带原始码引用的名字（`const int _bad = FfiStatus.badInput;`）：
/// 之后每次引用这个名字都当原始码引用。
Set<String> _codeConstants(CompilationUnit unit, _Failures failures) {
  final Set<String> out = <String>{};
  for (final AstNode scope in _scopes(unit)) {
    final VariableDeclarationList? list = switch (scope) {
      TopLevelVariableDeclaration() => scope.variables,
      FieldDeclaration() => scope.fields,
      _ => null,
    };
    if (list == null) continue;
    for (final VariableDeclaration v in list.variables) {
      final _ScopeScan scan = _ScopeScan(failures, const <String>{});
      v.initializer?.accept(scan);
      if (scan.rawRefs.isNotEmpty) out.add(v.name.lexeme);
    }
  }
  return out;
}

/// 原始码引用 [ref] 之后的区域（见文件头）里有不带原因的 throw。
bool _regionThrows(AstNode ref, AstNode scope, _Failures failures) {
  final Statement? statement = ref.thisOrAncestorOfType<Statement>();
  if (statement == null || !_within(statement, scope)) {
    return _hasBareThrow(scope, failures);
  }
  if (_hasBareThrow(statement, failures)) return true;
  AstNode cur = statement;
  while (true) {
    final AstNode? parent = cur.parent;
    if (parent == null || identical(parent, scope) || parent is FunctionBody) {
      return false;
    }
    final NodeList<Statement>? siblings = switch (parent) {
      Block() => parent.statements,
      SwitchMember() => parent.statements,
      _ => null,
    };
    if (siblings != null) {
      final int at = siblings.indexWhere((Statement s) => identical(s, cur));
      for (final Statement t in siblings.skip(at + 1)) {
        if (_handsOff(t)) return false;
        if (_hasBareThrow(t, failures)) return true;
      }
    }
    cur = parent;
  }
}

bool _within(AstNode node, AstNode scope) {
  for (AstNode? n = node; n != null; n = n.parent) {
    if (identical(n, scope)) return true;
  }
  return false;
}

/// 把返回码交给 `NativeCalls` 的语句：失败时调用本身抛带原因的异常，之后只剩成功路径。
bool _handsOff(Statement t) {
  if (t is! ExpressionStatement &&
      t is! VariableDeclarationStatement &&
      t is! ReturnStatement) {
    return false;
  }
  final _HandOffFinder f = _HandOffFinder();
  t.accept(f);
  return f.found;
}

class _HandOffFinder extends RecursiveAstVisitor<void> {
  static const Set<String> _names = <String>{
    'check',
    '_check',
    'handle',
    'callBytes',
    'callJson',
  };
  bool found = false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_names.contains(node.methodName.name)) found = true;
    super.visitMethodInvocation(node);
  }
}

/// [node] 里有一处 throw（或对返回 `Never` 的函数的调用），抛的东西 / 实参里不带
/// NativeCallException 对象。
bool _hasBareThrow(AstNode node, _Failures failures) {
  final _ThrowFinder f = _ThrowFinder(failures.objects, failures.neverHelpers);
  node.accept(f);
  return f.found;
}

class _ThrowFinder extends RecursiveAstVisitor<void> {
  _ThrowFinder(this.reasons, this.neverHelpers);

  final Set<String> reasons;
  final Set<String> neverHelpers;
  bool found = false;

  @override
  void visitThrowExpression(ThrowExpression node) {
    final _NameFinder f = _NameFinder(reasons);
    node.expression.accept(f);
    if (!f.found) found = true;
    super.visitThrowExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (neverHelpers.contains(node.methodName.name)) {
      final _NameFinder f = _NameFinder(reasons);
      node.argumentList.accept(f);
      if (!f.found) found = true;
    }
    super.visitMethodInvocation(node);
  }
}

/// 出自 [NativeCallException] 的名字：[objects] 是异常对象本身（抛它带着原因），
/// [derived] 另含由它们（或其 `.status`）赋值的别名（拿来比较不算原始码）。
final class _Failures {
  _Failures(this.objects, this.derived, this.neverHelpers);

  factory _Failures.of(CompilationUnit unit, Set<String> neverHelpers) {
    final _FailureCollector c = _FailureCollector();
    unit.accept(c);
    final Set<String> objects = c.objects;
    final Set<String> derived = <String>{...objects};
    // 别名：`final st = failed.status;` / `final e2 = failed;`，链式收到不动点。
    while (true) {
      final Set<String> next = <String>{
        for (final (String name, Expression init) in c.initializers)
          if (_isDerived(init, derived)) name,
      }..removeAll(derived);
      if (next.isEmpty) break;
      derived.addAll(next);
    }
    return _Failures(objects, derived, neverHelpers);
  }

  final Set<String> objects;
  final Set<String> derived;

  /// 返回 `Never` 的函数名：调用它等于就地 `throw`。
  final Set<String> neverHelpers;

  bool isDerived(Expression e) => _isDerived(e, derived);
}

/// [e] 是 [names] 里的变量，或它的 `.status`（`failed.status` / `failed?.status` /
/// `failed!.status`）。
bool _isDerived(Expression e, Set<String> names) {
  final Expression v = _unwrap(e);
  switch (v) {
    case SimpleIdentifier():
      return names.contains(v.name);
    case PrefixedIdentifier():
      return v.identifier.name == 'status' && names.contains(v.prefix.name);
    case PropertyAccess():
      return v.propertyName.name == 'status' && _isDerived(v.realTarget, names);
    default:
      return false;
  }
}

Expression _unwrap(Expression e) {
  Expression v = e;
  while (true) {
    switch (v) {
      case ParenthesizedExpression():
        v = v.expression;
      case PostfixExpression(operand: final Expression o)
          when v.operator.lexeme == '!':
        v = o;
      case AwaitExpression():
        v = v.expression;
      default:
        return v;
    }
  }
}

bool _isNativeCallException(TypeAnnotation? t) =>
    t is NamedType && t.name.lexeme == 'NativeCallException';

class _FailureCollector extends RecursiveAstVisitor<void> {
  final Set<String> objects = <String>{};

  /// 全部 `名字 = 初值`（变量声明），给别名收集用。
  final List<(String, Expression)> initializers = <(String, Expression)>[];

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final AstNode? list = node.parent;
    final Expression? init = node.initializer;
    if (list is VariableDeclarationList && _isNativeCallException(list.type)) {
      objects.add(node.name.lexeme);
    }
    if (init != null) {
      final Expression v = _unwrap(init);
      if (v is MethodInvocation && v.methodName.name == 'failure') {
        objects.add(node.name.lexeme);
      }
      initializers.add((node.name.lexeme, init));
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitRegularFormalParameter(RegularFormalParameter node) {
    if (_isNativeCallException(node.type) && node.name != null) {
      objects.add(node.name!.lexeme);
    }
    super.visitRegularFormalParameter(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    if (_isNativeCallException(node.type)) objects.add(node.name.lexeme);
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    final CatchClauseParameter? e = node.exceptionParameter;
    if (e != null && _isNativeCallException(node.exceptionType)) {
      objects.add(e.name.lexeme);
    }
    super.visitCatchClause(node);
  }
}

/// 一个作用单元里的原始码引用。
class _ScopeScan extends RecursiveAstVisitor<void> {
  _ScopeScan(this.failures, this.codeConstants);

  final _Failures failures;

  /// 初值带原始码引用的顶层变量 / 字段名（[_codeConstants]）。
  final Set<String> codeConstants;

  /// 拿不出自 NativeCallException 的值去对 `FfiStatus.<x>`（或 [codeConstants]）的引用处。
  final List<AstNode> rawRefs = <AstNode>[];

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.prefix.name == 'FfiStatus' && !_exempt(node)) rawRefs.add(node);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    // `prefix.FfiStatus.x`（带 import 前缀）。
    final Expression? t = receiverOf(node);
    if (t is PrefixedIdentifier &&
        t.identifier.name == 'FfiStatus' &&
        !_exempt(node)) {
      rawRefs.add(node);
    }
    super.visitPropertyAccess(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final AstNode? parent = node.parent;
    final bool isMember =
        (parent is PrefixedIdentifier && identical(parent.identifier, node)) ||
        (parent is PropertyAccess && identical(parent.propertyName, node)) ||
        (parent is MethodInvocation && identical(parent.methodName, node));
    if (!isMember && codeConstants.contains(node.name) && !_exempt(node)) {
      rawRefs.add(node);
    }
    super.visitSimpleIdentifier(node);
  }

  /// 这一处是拿出自 NativeCallException 的值比较 / 匹配，或是交给 `NativeCalls` 的
  /// `inputStatuses:` 声明。
  bool _exempt(Expression ref) {
    for (AstNode? n = ref.parent; n != null && n is! Statement; n = n.parent) {
      if (n is NamedArgument && n.name.lexeme == 'inputStatuses') {
        return true;
      }
    }
    final AstNode? parent = ref.parent;
    if (parent is BinaryExpression &&
        (parent.operator.type.isRelationalOperator ||
            parent.operator.type.isEqualityOperator)) {
      final Expression other = identical(parent.leftOperand, ref)
          ? parent.rightOperand
          : parent.leftOperand;
      return failures.isDerived(other);
    }
    if (parent is SwitchCase) {
      // 3.0 之前的 `case <常量>:` 写法。
      final AstNode? s = parent.parent;
      return s is SwitchStatement && failures.isDerived(s.expression);
    }
    if (parent is ConstantPattern || parent is RelationalPattern) {
      // 往上穿过模式找被匹配的值；经过 `NativeCallException(…)` 对象模式即豁免。
      AstNode? n = parent;
      while (n is DartPattern ||
          n is PatternField ||
          n is GuardedPattern ||
          n is SwitchPatternCase ||
          n is SwitchExpressionCase ||
          n is CaseClause) {
        if (n is ObjectPattern && n.type.name.lexeme == 'NativeCallException') {
          return true;
        }
        n = n!.parent;
      }
      final Expression? subject = switch (n) {
        SwitchStatement() => n.expression,
        SwitchExpression() => n.expression,
        IfStatement() => n.expression,
        IfElement() => n.expression,
        PatternVariableDeclaration() => n.expression,
        PatternAssignment() => n.expression,
        _ => null,
      };
      return subject != null && failures.isDerived(subject);
    }
    return false;
  }
}

/// 表达式里有没有 [names] 里的标识符。
class _NameFinder extends RecursiveAstVisitor<void> {
  _NameFinder(this.names);

  final Set<String> names;
  bool found = false;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (names.contains(node.name)) found = true;
  }
}
