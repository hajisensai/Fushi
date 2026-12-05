/// 「按文本锚切片」的语法树判据：`src.substring(start, src.indexOf('\n  void next', start))`
/// 这一类——切片的**右边界**由一次文本查找（`indexOf` / `lastIndexOf` 一个字面量、
/// `RegExp` 或别的模式）决定。
///
/// 这种右边界钉的是「被测成员后面紧挨着谁」：被测成员一挪文件、邻居一改名、中间插进一个
/// 新成员，切片就切错（切短 = 要求型断言假红，切长 = 禁止型断言读到邻居而假红 / 被邻居
/// 喂绿）。架构重构第二轮收口修了 11 个提交的这类红（BUG-5876）。按声明取节点用
/// `test/helpers/dart_decl_ast.dart` 的 [DartSource]（Dart 源码，跨 `part` 文件、按「类型 +
/// 成员名」或顶层名找，找不到就红并给出可能的新落点）；非 Dart 语料（JS / Kotlin / Swift /
/// C++）用 `test/helpers/source_guard.dart` 的 `methodBody`（花括号配对定边界）。
///
/// 判据（只认结构，纯 analyzer AST，守卫与盘点脚本共用）：
/// - 两参的 `x.substring(start, end)`；
/// - `end` 表达式里有一次「文本查找」：`indexOf` / `lastIndexOf` 调用，首参不是整数字面量、
///   也不是单字符的串（`'\n'` 取到行尾、`'/'` 切路径、`';'` 取到语句尾是按词法记号切，
///   不是按邻居成员切）；
/// - 或者 `end` 里读了一个局部变量，而该变量（按词法作用域就近找到的声明的初值，以及同一
///   作用域里对它的赋值）同样来自文本查找——往里追，带环检测。
///
/// 追变量时不追左边界 `start` 里读过的变量：`start + 800`（固定窗口）、
/// `indexOf('\n', start)`（取到行尾）、从 `start` 起配对花括号得到的 `close` 都只是借了左边界
/// 的位置，右边界并不由「下一个成员」决定。
///
/// 左边界不在判据里：左边界锚在被测成员自己的签名上，挪走时找不到就红，不会静默切错。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// [source] 里按文本锚切片的 `substring` 调用所在行（1 起算），源码顺序。
List<int> literalAnchoredSliceLines(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _SubstringCollector collector = _SubstringCollector();
  unit.accept(collector);
  return <int>[
    for (final MethodInvocation call in collector.found)
      if (_anchoredByTextSearch(
        call.argumentList.arguments[1].argumentExpression,
        call,
        _readsOf(call.argumentList.arguments[0].argumentExpression).locals,
      ))
        unit.lineInfo.getLocation(call.offset).lineNumber,
  ];
}

class _SubstringCollector extends RecursiveAstVisitor<void> {
  final List<MethodInvocation> found = <MethodInvocation>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final NodeList<Argument> args = node.argumentList.arguments;
    if (node.methodName.name == 'substring' &&
        args.length == 2 &&
        args.every((Argument a) => a is! NamedArgument)) {
      found.add(node);
    }
    super.visitMethodInvocation(node);
  }
}

/// [expr] 的值（部分）来自一次文本查找。[site] 是 [expr] 所在位置，用来按词法作用域
/// 找局部变量的声明；[seen] 防止 `a = f(b); b = g(a);` 这类互相赋值转圈。
bool _anchoredByTextSearch(Expression expr, AstNode site, Set<String> seen) {
  final _Reads reads = _readsOf(expr);
  if (reads.textSearch) return true;
  for (final String name in reads.locals) {
    if (!seen.add(name)) continue;
    for (final Expression source in _valuesOf(name, site)) {
      if (_anchoredByTextSearch(source, source, seen)) return true;
    }
  }
  return false;
}

_Reads _readsOf(Expression expr) {
  final _Reads reads = _Reads();
  expr.accept(reads);
  return reads;
}

class _Reads extends RecursiveAstVisitor<void> {
  bool textSearch = false;
  final Set<String> locals = <String>{};

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_isTextSearch(node)) textSearch = true;
    super.visitMethodInvocation(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final AstNode? parent = node.parent;
    final bool isMemberName =
        (parent is MethodInvocation && parent.methodName == node) ||
        (parent is PropertyAccess && parent.propertyName == node) ||
        (parent is PrefixedIdentifier && parent.identifier == node);
    if (!isMemberName) locals.add(node.name);
    super.visitSimpleIdentifier(node);
  }

  // 闭包里的读不是 `end` 的值。
  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

bool _isTextSearch(MethodInvocation node) {
  final String name = node.methodName.name;
  if (name != 'indexOf' && name != 'lastIndexOf') return false;
  final NodeList<Argument> args = node.argumentList.arguments;
  if (args.isEmpty) return false;
  final Expression pattern = args.first.argumentExpression;
  if (pattern is IntegerLiteral) return false;
  if (pattern is SimpleStringLiteral && pattern.value.length == 1) return false;
  return true;
}

/// 局部变量 [name] 在 [site] 处可见的取值来源：按词法作用域就近找到的那个声明（块里在
/// [site] 之前的局部量、`for` 的循环变量、顶层量）的初值，加上该作用域里 `name = …` 的
/// 赋值右侧。就近一层里 [name] 是形参、或一路往外都没有声明（字段 / 别处的名字）时为空。
List<Expression> _valuesOf(String name, AstNode site) {
  for (AstNode? p = site.parent; p != null; p = p.parent) {
    if (p is FunctionBody && _hasParameter(p, name)) {
      return const <Expression>[];
    }
    final List<VariableDeclaration> declared = switch (p) {
      Block(:final NodeList<Statement> statements) => <VariableDeclaration>[
        for (final Statement s in statements)
          if (s is VariableDeclarationStatement && s.offset < site.offset)
            ...s.variables.variables,
      ],
      ForStatement(
        forLoopParts: ForPartsWithDeclarations(
          :final VariableDeclarationList variables,
        ),
      ) =>
        variables.variables,
      CompilationUnit(:final NodeList<CompilationUnitMember> declarations) =>
        <VariableDeclaration>[
          for (final CompilationUnitMember m in declarations)
            if (m is TopLevelVariableDeclaration) ...m.variables.variables,
        ],
      _ => const <VariableDeclaration>[],
    };
    final Iterable<VariableDeclaration> named = declared.where(
      (VariableDeclaration v) => v.name.lexeme == name,
    );
    if (named.isEmpty) {
      if (p is CompilationUnit) return const <Expression>[];
      continue;
    }
    final _Assignments assignments = _Assignments(name);
    p.accept(assignments);
    return <Expression>[
      if (named.last.initializer case final Expression init) init,
      ...assignments.values,
    ];
  }
  return const <Expression>[];
}

bool _hasParameter(FunctionBody body, String name) {
  final FormalParameterList? params = switch (body.parent) {
    FunctionExpression(:final FormalParameterList? parameters) => parameters,
    MethodDeclaration(:final FormalParameterList? parameters) => parameters,
    ConstructorDeclaration(:final FormalParameterList parameters) => parameters,
    _ => null,
  };
  return params?.parameters.any(
        (FormalParameter f) => f.name?.lexeme == name,
      ) ??
      false;
}

/// 子树里全部 `name = …` 赋值的右侧。
class _Assignments extends RecursiveAstVisitor<void> {
  _Assignments(this.name);

  final String name;
  final List<Expression> values = <Expression>[];

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression lhs = node.leftHandSide;
    if (lhs is SimpleIdentifier && lhs.name == name) {
      values.add(node.rightHandSide);
    }
    super.visitAssignmentExpression(node);
  }
}
