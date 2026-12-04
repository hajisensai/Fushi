/// 按 AST 判一个调用点的**控制依赖**：它在所在函数体里执行与否、何时执行，取决于
/// 哪些分支 / 循环 / 闭包 / 早退。
///
/// 源码守卫常要说「这个调用必须落在某个门内」或「这个调用是无条件的」。词法判据
/// （往外配花括号找 `if (`、看前一个有效字符）只能一种写法补一条：`else` 分支、
/// `catch` 块、循环体、`switch` 的 case、闭包（延后执行）、调用之前的早退
/// （`if (c) return;`）、`c ? f() : null`、`c && f()`、`x?.m(f())` 都能绕过。这里改成
/// 沿语法树从调用点往上走到函数体，**每一层父节点都必须是已知的「透明」结构**
/// （块、表达式语句、实参表、`await`、赋值右侧……），否则就记成一条依赖；不认识的
/// 结构一律记成 [ControlDependenceKind.other]，不会静默放行。块这一层还要看调用点
/// 之前的兄弟语句里有没有能跳出去的 `return` / `throw` / `rethrow` / `break` /
/// `continue`（嵌在闭包 / 局部函数里的不算，循环 / switch 内部自己消化掉的
/// `break` / `continue` 也不算），有就记一条 [ControlDependenceKind.earlyExit]。
///
/// 纯 Dart，不 import flutter_test；源码用 `package:analyzer` 的 [parseString] 解析成
/// 未解析 AST（与 `raw_status_branch_scan.dart` 同一范式）。
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'ast_receiver.dart';

/// 一条控制依赖的种类。
enum ControlDependenceKind {
  /// `if (c) <这里>`（含 `if (x case P)`）：[ControlDependence.condition] 是 `c`。
  ifThen,

  /// `if (c) … else <这里>`：调用点依赖 `!c`。
  ifElse,

  /// 集合字面量里的 `if (c) <这里>` / `else <这里>`。
  collectionIf,

  /// `c ? <这里> : …` / `c ? … : <这里>`。
  conditional,

  /// `a && <这里>`、`a || <这里>`、`a ?? <这里>`、`x ??= <这里>`。
  shortCircuit,

  /// `x?.m(<这里>)`、`x?[<这里>]`、`x?..m(<这里>)`、`...?<这里>`，以及空安全短路
  /// 沿选择子链传下去的位置：`x?.y.m(<这里>)`、`x?.y[<这里>]`、`x?.f!(<这里>)`、
  /// `x?.y = <这里>`（`x` 为 null 时整条链连同实参 / 右值一起跳过）。
  nullAware,

  /// `late` 变量的初始化式：首次读取时才求值（可能永不求值）。
  lateInitializer,

  /// 循环体（`for` / `for-in` / `while` / `do` / 集合 `for`）。
  loop,

  /// `switch` 语句 / 表达式的某个 case。
  switchCase,

  /// `catch` 块。
  catchClause,

  /// `finally` 块（时机挪到 try 体之后）。
  finallyBlock,

  /// 闭包体 / 局部函数体：何时执行由拿到它的人决定。
  closure,

  /// `assert(…)` 里：只在调试构建执行。
  assertion,

  /// 调用点之前的兄弟语句能跳出（`return` / `throw` / `break` / `continue`）。
  /// [ControlDependence.node] 是那条兄弟语句。
  earlyExit,

  /// 不认识的父结构：判据不放行，交给守卫作者决定。
  other,
}

/// 调用点的一条控制依赖。
final class ControlDependence {
  const ControlDependence(this.kind, this.node);

  final ControlDependenceKind kind;

  /// 产生这条依赖的结构（`if` 语句、循环、闭包、早退的那条兄弟语句……）。
  final AstNode node;

  /// `if` 类依赖的条件表达式；别的种类为 null。
  Expression? get condition => switch (node) {
    _ when kind == ControlDependenceKind.earlyExit => null,
    IfStatement(:final Expression expression) => expression,
    IfElement(:final Expression expression) => expression,
    ConditionalExpression(:final Expression condition) => condition,
    _ => null,
  };

  @override
  String toString() => '${kind.name}: ${(condition ?? node).toSource()}';
}

/// 解析 [source]（不因诊断抛错；part 文件同样可解析）。
CompilationUnit parseDartUnit(String source) =>
    parseString(content: source, throwIfDiagnostics: false).unit;

/// 依次解析 [paths]（相对当前目录），返回第一个名为 [name] 的方法 / 顶层函数的
/// 函数体；都找不到返回 null。
FunctionBody? functionBodyInFiles(Iterable<String> paths, String name) {
  for (final String path in paths) {
    final FunctionBody? body = functionBodyNamed(
      parseDartUnit(File(path).readAsStringSync()),
      name,
    );
    if (body != null) return body;
  }
  return null;
}

/// [condition] 按顶层 `&&` 拆出的合取项（剥掉包住整项的括号）。`a || b`、三元等
/// 不是合取的结构整体算一项，由调用方按原文比对。
List<Expression> conjunctsOf(Expression condition) {
  final Expression e = condition.unParenthesized;
  if (e is BinaryExpression &&
      e.operator.type == TokenType.AMPERSAND_AMPERSAND) {
    return <Expression>[
      ...conjunctsOf(e.leftOperand),
      ...conjunctsOf(e.rightOperand),
    ];
  }
  return <Expression>[e];
}

/// [unit] 里名为 [name] 的方法 / 顶层函数的函数体；找不到返回 null，同名取首个。
FunctionBody? functionBodyNamed(CompilationUnit unit, String name) {
  final _BodyFinder finder = _BodyFinder(name);
  unit.accept(finder);
  return finder.body;
}

/// [root] 之下所有方法名为 [name] 的调用（`name(…)` / `x.name(…)` / `x?.name(…)`），
/// 按源码顺序。
List<MethodInvocation> invocationsNamed(AstNode root, String name) =>
    invocationsWhere(root, (String n) => n == name);

/// [root] 之下方法名满足 [test] 的调用，按源码顺序。
List<MethodInvocation> invocationsWhere(
  AstNode root,
  bool Function(String name) test,
) {
  final _InvocationFinder finder = _InvocationFinder(test);
  root.accept(finder);
  return finder.found;
}

/// [target] 在函数体 [within] 里的控制依赖，由内向外排列。[target] 不在 [within]
/// 之下时抛 [ArgumentError]。
List<ControlDependence> controlDependencesOf(
  AstNode target, {
  required FunctionBody within,
}) {
  final List<ControlDependence> out = <ControlDependence>[];
  AstNode child = target;
  while (!identical(child, within)) {
    final AstNode? parent = child.parent;
    if (parent == null) {
      throw ArgumentError.value(target, 'target', '不在给定的函数体之下');
    }
    final ControlDependence? dep = _dependenceAt(parent, child);
    if (dep != null) out.add(dep);
    final NodeList<Statement>? siblings = switch (parent) {
      Block(:final NodeList<Statement> statements) => statements,
      SwitchMember(:final NodeList<Statement> statements) => statements,
      _ => null,
    };
    if (siblings != null) {
      final List<ControlDependence> exits = <ControlDependence>[];
      for (final Statement s in siblings) {
        if (identical(s, child)) break;
        if (statementCanExit(s)) {
          exits.add(ControlDependence(ControlDependenceKind.earlyExit, s));
        }
      }
      out.addAll(exits.reversed);
    }
    child = parent;
  }
  return out;
}

/// [target] 之前（源码位置更靠前）在 [within] 里会挂起本函数的 `await` / `await for`；
/// 嵌在闭包 / 局部函数里、且不包住 [target] 的不算（它们挂起的是那个闭包）。
List<AstNode> suspensionsBefore(
  AstNode target, {
  required FunctionBody within,
}) {
  final _AwaitFinder finder = _AwaitFinder();
  within.accept(finder);
  return <AstNode>[
    for (final AstNode a in finder.found)
      if (a.offset < target.offset &&
          identical(a.thisOrAncestorOfType<FunctionBody>(), within))
        a,
  ];
}

/// 父节点 [parent] 对它的子节点 [child] 施加的控制依赖；透明结构返回 null。
ControlDependence? _dependenceAt(AstNode parent, AstNode child) {
  ControlDependence dep(ControlDependenceKind k) =>
      ControlDependence(k, parent);
  switch (parent) {
    case IfStatement():
      if (identical(child, parent.thenStatement)) {
        return dep(ControlDependenceKind.ifThen);
      }
      if (identical(child, parent.elseStatement)) {
        return dep(ControlDependenceKind.ifElse);
      }
      // 条件本身（含 case 子句的模式 / when）照常求值；when 守卫只在模式匹配后求值。
      return identical(child, parent.expression)
          ? null
          : dep(ControlDependenceKind.ifThen);
    case IfElement():
      return identical(child, parent.expression)
          ? null
          : dep(ControlDependenceKind.collectionIf);
    case ConditionalExpression():
      return identical(child, parent.condition)
          ? null
          : dep(ControlDependenceKind.conditional);
    case BinaryExpression():
      final TokenType op = parent.operator.type;
      final bool shorts =
          op == TokenType.AMPERSAND_AMPERSAND ||
          op == TokenType.BAR_BAR ||
          op == TokenType.QUESTION_QUESTION;
      return shorts && identical(child, parent.rightOperand)
          ? dep(ControlDependenceKind.shortCircuit)
          : null;
    case AssignmentExpression():
      final TokenType op = parent.operator.type;
      final bool shorts =
          op == TokenType.QUESTION_QUESTION_EQ ||
          op == TokenType.AMPERSAND_AMPERSAND_EQ ||
          op == TokenType.BAR_BAR_EQ;
      if (!identical(child, parent.rightHandSide)) return null;
      if (shorts) return dep(ControlDependenceKind.shortCircuit);
      // `x?.y = <这里>` / `x?.y.z = <这里>` / `x?[i] = <这里>`：左侧的链短路时右值不求值。
      final Expression lhs = parent.leftHandSide;
      return (lhs is PropertyAccess || lhs is IndexExpression) &&
              _selectorNullShorts(lhs)
          ? dep(ControlDependenceKind.nullAware)
          : null;
    case MethodInvocation():
      return !identical(child, receiverOf(parent)) &&
              _selectorNullShorts(parent)
          ? dep(ControlDependenceKind.nullAware)
          : null;
    case IndexExpression():
      return identical(child, parent.index) && _selectorNullShorts(parent)
          ? dep(ControlDependenceKind.nullAware)
          : null;
    case FunctionExpressionInvocation():
      // `x?.f(<这里>)` 解析成调用 `x?.f` 的结果时，实参同样随链短路。
      return !identical(child, parent.function) &&
              _chainNullShorts(parent.function)
          ? dep(ControlDependenceKind.nullAware)
          : null;
    case PropertyAccess():
      return null; // 唯一的子表达式是 target，照常先求值。
    case CascadeExpression():
      return parent.isNullAware && !identical(child, receiverOf(parent))
          ? dep(ControlDependenceKind.nullAware)
          : null;
    case SpreadElement():
      return parent.isNullAware ? dep(ControlDependenceKind.nullAware) : null;
    case ForStatement():
      return identical(child, parent.body)
          ? dep(ControlDependenceKind.loop)
          : null;
    case ForElement():
      return identical(child, parent.body)
          ? dep(ControlDependenceKind.loop)
          : null;
    case ForParts():
      // 初始化与第一次条件求值照常执行；更新子句只在循环体走完一轮之后执行。
      return parent.updaters.any((Expression u) => identical(u, child))
          ? dep(ControlDependenceKind.loop)
          : null;
    case ForEachParts():
      return null;
    case WhileStatement():
      return identical(child, parent.condition)
          ? null
          : dep(ControlDependenceKind.loop);
    case DoStatement():
      return dep(ControlDependenceKind.loop);
    case SwitchStatement():
    case SwitchExpression():
      return null; // 被分流的表达式照常求值；各 case 由下一层（member / case）记。
    case SwitchMember():
    case SwitchExpressionCase():
      return dep(ControlDependenceKind.switchCase);
    case TryStatement():
      if (identical(child, parent.body)) return null;
      if (identical(child, parent.finallyBlock)) {
        return dep(ControlDependenceKind.finallyBlock);
      }
      return null; // catch 子句由 CatchClause 那一层记。
    case CatchClause():
      return dep(ControlDependenceKind.catchClause);
    case FunctionExpression():
      return dep(ControlDependenceKind.closure);
    case VariableDeclaration():
      // `late` 的初始化式惰性求值：首次读这个变量时才跑，可能永不跑。
      return parent.isLate && identical(child, parent.initializer)
          ? dep(ControlDependenceKind.lateInitializer)
          : null;
    case FunctionDeclaration():
    case FunctionDeclarationStatement():
      return null; // 闭包那一层（FunctionExpression）已记。
    case AssertStatement():
    case AssertInitializer():
      return dep(ControlDependenceKind.assertion);
    case LabeledStatement():
    case Block():
    case BlockFunctionBody():
    case ExpressionFunctionBody():
    case ExpressionStatement():
    case ParenthesizedExpression():
    case AwaitExpression():
    case ArgumentList():
    case NamedArgument():
    case InstanceCreationExpression():
    case VariableDeclarationList():
    case VariableDeclarationStatement():
    case PatternVariableDeclaration():
    case PatternVariableDeclarationStatement():
    case ReturnStatement():
    case YieldStatement():
    case ThrowExpression():
    case PrefixExpression():
    case PostfixExpression():
    case PrefixedIdentifier():
    case AsExpression():
    case IsExpression():
    case ListLiteral():
    case SetOrMapLiteral():
    case MapLiteralEntry():
    case RecordLiteral():
    case InterpolationExpression():
    case StringInterpolation():
      return null;
  }
  return dep(ControlDependenceKind.other);
}

/// 选择子 [e]（方法调用 / 属性访问 / 下标）本身是 `?.` / `?[`，或它的接收者链上
/// 有一环是（空安全短路沿整条选择子链传到 [e]）。
///
/// 级联段的 `isNullAware` 报的是外层级联的 `?..`，那一层由 [CascadeExpression] 的分支
/// 记，这里不再记一次（否则 `x?..f(<这里>)` 记两条 nullAware）；级联段的链上一环是
/// null（[chainReceiverOf]：级联截断选择子链）。
bool _selectorNullShorts(Expression e) => switch (e) {
  MethodInvocation(:final bool isNullAware, :final bool isCascaded) ||
  PropertyAccess(:final bool isNullAware, :final bool isCascaded) ||
  IndexExpression(
    :final bool isNullAware,
    :final bool isCascaded,
  ) => (isNullAware && !isCascaded) || _chainNullShorts(chainReceiverOf(e)),
  _ => false,
};

/// 表达式 [e] 作为接收者时，它所在的选择子链里有没有 `?.` / `?[` 会把后续选择子
/// 一起短路。链只经方法调用、属性访问、下标、函数值调用与后缀 `!` 延续；括号、
/// 级联等会截断短路，在那里停下。
bool _chainNullShorts(Expression? e) {
  for (Expression? cur = e; cur != null;) {
    switch (cur) {
      case MethodInvocation() || PropertyAccess() || IndexExpression():
        if (_selectorNullShorts(cur)) return true;
        return false; // _selectorNullShorts 已沿 target 递归到底。
      case FunctionExpressionInvocation(:final Expression function):
        cur = function;
      case PostfixExpression(:final Token operator, :final Expression operand)
          when operator.type == TokenType.BANG:
        cur = operand;
      default:
        return false;
    }
  }
  return false;
}

/// 语句 [s] 能不能让控制流跳过它后面的兄弟语句：其中有 `return` / `throw` /
/// `rethrow`，或目标在 [s] 之外的 `break` / `continue`（闭包 / 局部函数里的不算）。
bool statementCanExit(Statement s) {
  final _ExitFinder finder = _ExitFinder(s);
  s.accept(finder);
  return finder.exits;
}

class _ExitFinder extends RecursiveAstVisitor<void> {
  _ExitFinder(this.root);

  final Statement root;
  bool exits = false;

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {}

  @override
  void visitReturnStatement(ReturnStatement node) {
    exits = true;
  }

  @override
  void visitThrowExpression(ThrowExpression node) {
    exits = true;
  }

  @override
  void visitRethrowExpression(RethrowExpression node) {
    exits = true;
  }

  @override
  void visitBreakStatement(BreakStatement node) {
    if (!_targetsInside(node, node.label?.name.lexeme, breakable: true)) {
      exits = true;
    }
  }

  @override
  void visitContinueStatement(ContinueStatement node) {
    if (!_targetsInside(node, node.label?.name.lexeme, breakable: false)) {
      exits = true;
    }
  }

  /// `break` / `continue` 的目标（最近的循环 / switch，或同名标签）在 [root] 之内。
  bool _targetsInside(AstNode node, String? label, {required bool breakable}) {
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      if (label == null) {
        if (n is ForStatement ||
            n is WhileStatement ||
            n is DoStatement ||
            (breakable && n is SwitchStatement)) {
          return true;
        }
      } else if (n is LabeledStatement &&
          n.labels.any((Label l) => l.name.lexeme == label)) {
        return true;
      }
      if (identical(n, root)) return false;
    }
    return false;
  }
}

class _AwaitFinder extends RecursiveAstVisitor<void> {
  final List<AstNode> found = <AstNode>[];

  @override
  void visitAwaitExpression(AwaitExpression node) {
    found.add(node);
    super.visitAwaitExpression(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    if (node.awaitKeyword != null) found.add(node);
    super.visitForStatement(node);
  }

  @override
  void visitForElement(ForElement node) {
    if (node.awaitKeyword != null) found.add(node);
    super.visitForElement(node);
  }
}

class _BodyFinder extends RecursiveAstVisitor<void> {
  _BodyFinder(this.name);

  final String name;
  FunctionBody? body;

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (body == null && node.name.lexeme == name) body = node.body;
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (body == null && node.name.lexeme == name) {
      body = node.functionExpression.body;
    }
    super.visitFunctionDeclaration(node);
  }
}

class _InvocationFinder extends RecursiveAstVisitor<void> {
  _InvocationFinder(this.test);

  final bool Function(String name) test;
  final List<MethodInvocation> found = <MethodInvocation>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (test(node.methodName.name)) found.add(node);
    super.visitMethodInvocation(node);
  }
}
