import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/syntactic_entity.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../syntactic_receiver.dart';
import '../ledger/sync_stage_error_boundary.dart';
import '../ratchet.dart';

/// 同步编排的错误边界只有阶段执行器（`SyncStageRunner.execute`）一层。
///
/// 阶段体（声明 `SyncOrchestrator` 的库，即 `fushi/lib/src/sync/sync_orchestrator.dart`
/// 及其 part；作用域是 `fushi/lib/src/sync/`，库按解析出的类认）里，不在逐条目迭代中的
/// catch 就是「整段失败自己接住再返回」：执行器看到的是正常返回，只能按「有条目失败」
/// （partial）记，冷却戳照写——整个维度这一轮没同步，却要等过冷却窗才重试；而且「算
/// aborted 还是 partial」取决于那个 `try` 恰好包到了哪一行。整段失败一律直接抛给执行器。
///
/// **不变式**：阶段体里，一次被接住的失败从接住它的位点「正常离开」的每一条控制流路径，
/// 要么在逐条目迭代里、且这条路径上先经过统一边界 `_noteDimensionError`，要么根本不
/// 存在（这条路径重抛）。
///
/// 三个部件各按语义判，不按写法枚举（返修起因：旧文本守卫只认 catch 后第一句；第二版
/// 把「任何闭包」当逐条目；第三版只看 catch 子句、错误回调按「接收者类型 × 方法名」
/// 列清单、「重抛」只看最后一句——每一版都被新的写法打穿）：
///
/// - **接住失败的位点**：`catch` 子句；以及实参对应的形参（解析出的形参元素）由
///   `dart:async` 声明、并且是失败出口的回调——形参类型是裸 `Function`（`dart:async`
///   只用它声明错误回调：`catchError`、`then(onError:)`、`listen(onError:)`、
///   `handleError`、`StreamSubscription.onError`、`runZoned(onError:)`），或带
///   `StackTrace` 形参的函数类型（`runZonedGuarded`、`FutureExtensions.onError`、
///   `StreamTransformer.fromHandlers(handleError:)`、`ZoneSpecification` 的错误钩子），
///   或 `timeout` 的 `onTimeout`（把超时失败换成正常值）；还有直接吞错、没有回调体的
///   `FutureExtensions.ignore`。
/// - **正常离开的路径**：对位点的体做控制流分析（[_ExitPaths]）——落到末尾、`return`、
///   跳到体外的 `break` / `continue`；`throw` / `rethrow` / 静态类型 `Never` 的表达式
///   终止路径；`if` / `switch` / `try` / 循环 / 标签按分支合流，体内循环自己的
///   `break` / `continue` 不算离开。表达式内部同样按求值路径判：条件表达式两支、
///   `switch` 表达式各支、`&&` / `||` / `??` / `??=` 的右侧、集合 `if` / `for` 元素、
///   `?.` / `?[` / `?..` 短路掉的部分都只是「可能求值」，只有每条求值路径都经过的边界
///   调用才算这条路径记过错。回调体同理（`return` 即把失败换成正常值）；拆下来的回调
///   看不到体，只有返回 `Never` 才算不离开。
/// - **逐条目**：位点在 `for` / `while` / `do` / 集合 `for` 里，或在交给 `Iterable` /
///   `Stream` / `Map` 迭代方法（按解析出的接收者类型）及 `Future.forEach` /
///   `Future.doWhile` 的逐元素回调里；锁闭包、zone、局部函数只是把方法体换个地方写，
///   不改变层级。
///
/// 诊断：
///
/// - `method_catch:<方法>`：不在逐条目里、却有正常离开路径的位点（无论路径上写什么）；
/// - `swallowed:<方法>`：逐条目里，存在一条没先经统一边界就正常离开的路径——那次失败
///   从报告里消失。
///
/// 两种都只能经账本按「文件 × 方法 × 个数」登记。统一边界 = 本库的顶层函数
/// `_noteDimensionError`（解析出的元素；它先放行中止整轮的异常、再记进报告），闭包里的
/// 调用不算（闭包可能根本不被调用）。
///
/// 边界：错误回调按 `dart:async` 的形参元素认，自家包装的「把错误交给回调」的 API
/// 不在判据内——阶段体不写这种包装（错误由执行器统一接）。
class SyncStageErrorBoundaryRule extends RatchetedRule {
  SyncStageErrorBoundaryRule()
    : super(SyncStageErrorBoundary.ledger, description: '同步阶段体不自己接住整段失败');

  static const String ruleName = SyncStageErrorBoundary.ruleName;

  /// 统一边界函数的名字。只在本库（编排器）里按解析出的顶层函数元素认：它是库私有
  /// 的，别的库写同名函数也解析不到这里。
  static const String boundaryFunction = '_noteDimensionError';

  static const LintCode code = LintCode(
    ruleName,
    'Unregistered {0} in the sync orchestrator: {1}',
    correctionMessage:
        'Let the failure propagate to SyncStageRunner.execute (or record it via '
        '_noteDimensionError inside the per-item loop on every path that leaves '
        'the catch). A catch that really belongs here is registered in '
        'packages/fushi_lints/lib/src/ledger/sync_stage_error_boundary.dart '
        'with a reason.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/sync_stage_error_boundary.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    // 阶段体所在的库 = 声明编排器类的库（主文件与它的 part 都是这个库）。
    final LibraryElement? library = context.libraryElement;
    if (library?.getClass(SyncStageErrorBoundary.orchestratorClass) == null) {
      return const <RuleSite>[];
    }
    final _Collector collector = _Collector(library);
    unit.accept(collector);
    return collector.sites;
  }
}

/// 一个接住失败的位点「正常离开」的情况。
typedef _Exits = ({bool leaves, bool leavesUnnoted});

class _Collector extends CodeVisitor {
  _Collector(this.library);

  final LibraryElement? library;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitCatchClause(CatchClause node) {
    super.visitCatchClause(node);
    _judge(node, _blockExits(node.body));
  }

  @override
  void visitArgumentList(ArgumentList node) {
    super.visitArgumentList(node);
    final ExecutableElement? callee = _callee(node.parent);
    int position = 0;
    for (final Argument argument in node.arguments) {
      final FormalParameterElement? parameter = _declaredParameter(
        callee,
        argument,
        argument is NamedArgument ? null : position++,
      );
      if (parameter != null && _isFailureHandler(parameter)) {
        final Expression handler = argument.argumentExpression;
        _judge(handler, _handlerExits(handler));
      }
    }
  }

  static ExecutableElement? _callee(AstNode? invocation) {
    final Element? element = switch (invocation) {
      MethodInvocation(:final SimpleIdentifier methodName) =>
        methodName.element,
      InstanceCreationExpression(:final ConstructorName constructorName) =>
        constructorName.element,
      FunctionExpressionInvocation() => invocation.element,
      _ => null,
    };
    return element is ExecutableElement ? element.baseElement : null;
  }

  /// [argument] 对应的**声明处**形参：泛型方法 / 泛型类成员上，analyzer 给的
  /// `correspondingParameter` 可能是实例化后合成的形参（没有声明它的库），这里按被调
  /// 元素的声明对位（具名按名字、位置按序号），找不到再退回 `correspondingParameter`。
  static FormalParameterElement? _declaredParameter(
    ExecutableElement? callee,
    Argument argument,
    int? position,
  ) {
    if (callee != null) {
      final List<FormalParameterElement> params = callee.formalParameters;
      if (argument is NamedArgument) {
        for (final FormalParameterElement p in params) {
          if (p.isNamed && p.name == argument.name.lexeme) return p;
        }
      } else if (position != null) {
        final List<FormalParameterElement> positional =
            <FormalParameterElement>[
              for (final FormalParameterElement p in params)
                if (p.isPositional) p,
            ];
        if (position < positional.length) return positional[position];
      }
    }
    return argument.correspondingParameter?.baseElement;
  }

  /// 文档注释里的 `[Future.ignore]` 这类引用不是代码。
  @override
  void visitComment(Comment node) {}

  /// `FutureExtensions.ignore`（调用或拆下来）：没有回调体，直接吞错。
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    super.visitSimpleIdentifier(node);
    final Element? element = node.element;
    if (element is MethodElement &&
        element.name == 'ignore' &&
        element.library.isDartAsync &&
        element.enclosingElement is ExtensionElement) {
      _judge(node, (leaves: true, leavesUnnoted: true));
    }
  }

  /// [parameter] 是不是 `dart:async` 里接住失败的回调形参（见类注释「接住失败的位点」）。
  static bool _isFailureHandler(FormalParameterElement parameter) {
    final FormalParameterElement base = parameter.baseElement;
    if (!(base.library?.isDartAsync ?? false)) return false;
    final DartType type = base.type;
    if (type is InterfaceType && type.isDartCoreFunction) return true;
    if (type is FunctionType &&
        type.formalParameters.any(
          (FormalParameterElement p) => _isStackTrace(p.type),
        )) {
      return true;
    }
    final Element? owner = base.enclosingElement;
    return owner is MethodElement &&
        owner.name == 'timeout' &&
        base.name == 'onTimeout';
  }

  static bool _isStackTrace(DartType type) =>
      type is InterfaceType &&
      type.element.name == 'StackTrace' &&
      type.element.library.isDartCore;

  /// 回调体的离开路径；拆下来的函数 / 变量看不到体，只有返回 `Never` 才不离开。
  _Exits _handlerExits(Expression handler) {
    if (handler is FunctionExpression) {
      switch (handler.body) {
        case BlockFunctionBody(:final Block block):
          return _blockExits(block);
        case ExpressionFunctionBody(:final Expression expression):
          final bool? noted = _ExitPaths(
            handler.body,
            _isBoundary,
          ).expression(expression, false);
          if (noted == null) return (leaves: false, leavesUnnoted: false);
          return (leaves: true, leavesUnnoted: !noted);
        default:
          return (leaves: true, leavesUnnoted: true);
      }
    }
    final DartType? type = handler.staticType;
    final bool never = type is FunctionType && type.returnType.isBottom;
    return (leaves: !never, leavesUnnoted: !never);
  }

  _Exits _blockExits(Block body) {
    final _ExitPaths paths = _ExitPaths(body, _isBoundary);
    final bool? end = paths.statement(body, false);
    if (end != null) paths.leave(end);
    return (leaves: paths.leaves, leavesUnnoted: paths.leavesUnnoted);
  }

  void _judge(AstNode node, _Exits exits) {
    if (!exits.leaves) return;
    final ({String member, bool nested}) at = _site(node);
    if (!at.nested) {
      sites.add(
        RuleSite(
          node,
          'method_catch:${at.member}',
          'a method-level catch turns a whole-stage failure into a normal '
              'return (recorded as partial, cooldown stamp still written).',
        ),
      );
    } else if (exits.leavesUnnoted) {
      sites.add(
        RuleSite(
          node,
          'swallowed:${at.member}',
          'a path out of this catch neither rethrows nor goes through '
              '${SyncStageErrorBoundaryRule.boundaryFunction}, so the failure '
              'disappears from the sync report.',
        ),
      );
    }
  }

  static bool _isIterationReceiver(InterfaceType t) =>
      t.isDartCoreIterable || t.isDartAsyncStream || t.isDartCoreMap;

  static bool _isOrImplements(
    DartType? type,
    bool Function(InterfaceType) test,
  ) {
    if (type is! InterfaceType) return false;
    return test(type) || type.allSupertypes.any(test);
  }

  /// catch 位点所在的成员名，以及它是不是在逐条目迭代里。
  static ({String member, bool nested}) _site(AstNode node) {
    bool nested = false;
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      switch (n) {
        case MethodDeclaration(:final Token name):
          return (member: name.lexeme, nested: nested);
        case FunctionDeclaration(:final Token name, :final AstNode? parent)
            when parent is CompilationUnit:
          return (member: name.lexeme, nested: nested);
        case ConstructorDeclaration():
          return (member: n.name?.lexeme ?? 'new', nested: nested);
        case ForStatement() ||
            WhileStatement() ||
            DoStatement() ||
            ForElement():
          nested = true;
        case FunctionExpression() when _isPerElementCallback(n):
          nested = true;
        default:
          break;
      }
    }
    return (member: '?', nested: nested);
  }

  /// [closure] 是不是交给迭代入口、按元素逐个调用的回调：接收者是 `Iterable` /
  /// `Stream` / `Map`（或其子类型）的方法上、带参数的闭包实参（`items.map((item) ...)`），
  /// 或 `Future.forEach` / `Future.doWhile` 的回调。
  static bool _isPerElementCallback(FunctionExpression closure) {
    final AstNode? arg = closure.parent;
    final AstNode? list = arg is NamedArgument ? arg.parent : arg;
    if (list is! ArgumentList) return false;
    final AstNode? invocation = list.parent;
    if (invocation is! MethodInvocation) return false;
    final Element? element = invocation.methodName.element;
    if (element is MethodElement &&
        element.isStatic &&
        element.library.isDartAsync &&
        element.enclosingElement?.name == 'Future' &&
        (element.name == 'forEach' || element.name == 'doWhile')) {
      return true;
    }
    final FormalParameterList? params = closure.parameters;
    if (params == null || params.parameters.isEmpty) return false;
    return _isOrImplements(
      invocation.realTarget?.staticType,
      _isIterationReceiver,
    );
  }

  /// [call] 是不是调本库的统一边界（解析出的顶层函数元素）。
  bool _isBoundary(MethodInvocation call) {
    final Element? element = call.methodName.element;
    return element is TopLevelFunctionElement &&
        element.name == SyncStageErrorBoundaryRule.boundaryFunction &&
        library != null &&
        element.library.uri == library!.uri;
  }
}

/// 一段位点体（catch 体 / 回调体）的控制流出口分析。
///
/// [statement] / [expression] 返回求值之后的状态：`null` = 那之后不可达；否则 = 到达
/// 那里的**每一条**路径上是否都已调过统一边界。正常离开整段体的路径（`return`、跳到
/// 体外的 `break` / `continue`；末尾由调用方按落空记）经 [leave] 记下。体内跳转（循环 /
/// `switch` / 标签自己的 `break` / `continue`）记在目标上，到目标语句处合流。表达式
/// 内部的条件求值（见类注释）同样分支合流。
class _ExitPaths {
  _ExitPaths(this.root, this.isBoundary);

  final AstNode root;
  final bool Function(MethodInvocation) isBoundary;

  bool leaves = false;
  bool leavesUnnoted = false;
  final Map<AstNode, List<bool>> _jumps = <AstNode, List<bool>>{};

  void leave(bool noted) {
    leaves = true;
    if (!noted) leavesUnnoted = true;
  }

  static bool? _merge(bool? a, bool? b) =>
      a == null ? b : (b == null ? a : a && b);

  bool? _jumpsTo(AstNode target) {
    bool? merged;
    for (final bool noted in _jumps.remove(target) ?? const <bool>[]) {
      merged = _merge(merged, noted);
    }
    return merged;
  }

  bool _inside(AstNode node) {
    for (AstNode? n = node; n != null; n = n.parent) {
      if (identical(n, root)) return true;
    }
    return false;
  }

  void _jump(AstNode? target, bool noted) {
    if (target != null && _inside(target)) {
      (_jumps[target] ??= <bool>[]).add(noted);
    } else {
      leave(noted);
    }
  }

  bool? statements(Iterable<Statement> list, bool noted) {
    bool? state = noted;
    for (final Statement s in list) {
      if (state == null) return null;
      state = statement(s, state);
    }
    return state;
  }

  bool? statement(Statement s, bool noted) {
    switch (s) {
      case Block(:final NodeList<Statement> statements):
        return this.statements(statements, noted);
      case ExpressionStatement(:final Expression expression):
        return this.expression(expression, noted);
      case ReturnStatement(:final Expression? expression):
        final bool? out = this.expression(expression, noted);
        if (out != null) leave(out);
        return null;
      case BreakStatement():
        _jump(s.target, noted);
        return null;
      case ContinueStatement():
        _jump(s.target, noted);
        return null;
      case IfStatement():
        final bool? c = expression(s.expression, noted);
        if (c == null) return null;
        final bool? matched = expression(
          s.caseClause?.guardedPattern.whenClause?.expression,
          c,
        );
        final bool? then = matched == null
            ? null
            : statement(s.thenStatement, matched);
        final Statement? otherwise = s.elseStatement;
        return _merge(then, otherwise == null ? c : statement(otherwise, c));
      case TryStatement():
        bool? out = statement(s.body, noted);
        for (final CatchClause clause in s.catchClauses) {
          out = _merge(out, statement(clause.body, noted));
        }
        final Block? fin = s.finallyBlock;
        if (fin == null) return out;
        final bool? afterFinally = statement(fin, noted);
        if (afterFinally == null || out == null) return null;
        return out || afterFinally;
      case LabeledStatement(:final Statement statement):
        return _merge(
          this.statement(statement, noted),
          _merge(_jumpsTo(s), _jumpsTo(statement)),
        );
      case SwitchStatement():
        final bool? c = expression(s.expression, noted);
        if (c == null) return null;
        bool? out;
        bool hasDefault = false;
        for (final SwitchMember member in s.members) {
          if (member is SwitchDefault) hasDefault = true;
          if (member.statements.isEmpty) continue;
          out = _merge(out, statements(member.statements, c));
        }
        out = _merge(out, _jumpsTo(s));
        return hasDefault ? out : _merge(out, c);
      case ForStatement(:final ForLoopParts forLoopParts):
        final bool? c = _loopEntry(forLoopParts, noted);
        if (c == null) return null;
        final bool infinite = switch (forLoopParts) {
          ForParts(:final Expression? condition) =>
            condition == null || _isTrue(condition),
          _ => false,
        };
        statement(s.body, c);
        return _merge(infinite ? null : c, _jumpsTo(s));
      case WhileStatement(:final Expression condition):
        final bool? c = expression(condition, noted);
        if (c == null) return null;
        statement(s.body, c);
        return _merge(_isTrue(condition) ? null : c, _jumpsTo(s));
      case DoStatement():
        final bool? body = statement(s.body, noted);
        final bool? afterCondition = body == null
            ? null
            : expression(s.condition, body);
        return _merge(
          _isTrue(s.condition) ? null : afterCondition,
          _jumpsTo(s),
        );
      case AssertStatement():
        // 断言在发布构建里不求值。
        return noted;
      default:
        return expression(s, noted);
    }
  }

  /// 进循环体前必经的求值：`for` 的初始化与条件、`for-in` 的迭代对象（更新子句在
  /// 体之后、可能一次都不跑，不算）。
  bool? _loopEntry(ForLoopParts parts, bool noted) => switch (parts) {
    ForPartsWithDeclarations(
      :final VariableDeclarationList variables,
      :final Expression? condition,
    ) =>
      expression(condition, expression(variables, noted)),
    ForPartsWithExpression(
      :final Expression? initialization,
      :final Expression? condition,
    ) =>
      expression(condition, expression(initialization, noted)),
    ForPartsWithPattern(
      :final PatternVariableDeclaration variables,
      :final Expression? condition,
    ) =>
      expression(condition, expression(variables, noted)),
    ForEachParts(:final Expression iterable) => expression(iterable, noted),
  };

  /// 求值 [node]（表达式，或语句 / 声明里只含表达式的部分）之后的状态：`null` = 每条
  /// 求值路径都终止（`throw` / `rethrow` / `Never`）；否则 = 每条正常完成的求值路径上
  /// 是否都已调过统一边界。只可能求值的部分（条件两支、短路右侧、`?.` 之后……）与
  /// 没求值的路径合流；闭包体不求值。
  bool? expression(AstNode? node, bool? noted) {
    if (node == null || noted == null) return noted;
    switch (node) {
      case FunctionExpression():
        return noted;
      case ConditionalExpression():
        final bool? c = expression(node.condition, noted);
        if (c == null) return null;
        return _merge(
          expression(node.thenExpression, c),
          expression(node.elseExpression, c),
        );
      case BinaryExpression(:final Token operator)
          when operator.type == TokenType.AMPERSAND_AMPERSAND ||
              operator.type == TokenType.BAR_BAR ||
              operator.type == TokenType.QUESTION_QUESTION:
        final bool? left = expression(node.leftOperand, noted);
        if (left == null) return null;
        return _merge(left, expression(node.rightOperand, left));
      case AssignmentExpression(:final Token operator)
          when operator.type == TokenType.QUESTION_QUESTION_EQ:
        final bool? left = expression(node.leftHandSide, noted);
        if (left == null) return null;
        return _merge(left, expression(node.rightHandSide, left));
      case SwitchExpression():
        final bool? c = expression(node.expression, noted);
        if (c == null) return null;
        bool? out;
        for (final SwitchExpressionCase arm in node.cases) {
          final bool? matched = expression(
            arm.guardedPattern.whenClause?.expression,
            c,
          );
          out = _merge(out, expression(arm.expression, matched));
        }
        return out;
      case IfElement():
        final bool? c = expression(node.expression, noted);
        if (c == null) return null;
        final bool? matched = expression(
          node.caseClause?.guardedPattern.whenClause?.expression,
          c,
        );
        final CollectionElement? otherwise = node.elseElement;
        return _merge(
          expression(node.thenElement, matched),
          otherwise == null ? c : expression(otherwise, c),
        );
      case ForElement():
        final bool? c = _loopEntry(node.forLoopParts, noted);
        if (c == null) return null;
        expression(node.body, c);
        return c;
      case CascadeExpression():
        final bool? target = expression(node.target, noted);
        if (target == null) return null;
        final bool? out = _children(node, noted);
        return node.isNullAware ? _merge(target, out) : out;
      case MethodInvocation():
        final bool? done = _children(node, noted);
        final bool? out = done == null || _isBottom(node)
            ? null
            : done || isBoundary(node);
        return _nullShorting(node) ? _merge(noted, out) : out;
      case PropertyAccess() || IndexExpression():
        final bool? out = _children(node, noted);
        return _nullShorting(node as Expression) ? _merge(noted, out) : out;
      default:
        final bool? out = _children(node, noted);
        return out == null || _isBottom(node) ? null : out;
    }
  }

  /// 按源码顺序依次求值 [node] 的子节点。
  bool? _children(AstNode node, bool noted) {
    bool? state = noted;
    for (final SyntacticEntity child in node.childEntities) {
      if (child is! AstNode) continue;
      state = expression(child, state);
      if (state == null) return null;
    }
    return state;
  }

  /// `throw` / `rethrow` / 静态类型 `Never`：求值到这里路径就终止。
  static bool _isBottom(AstNode node) =>
      node is ThrowExpression ||
      node is RethrowExpression ||
      (node is Expression && (node.staticType?.isBottom ?? false));

  /// [node] 是不是可能被 `?.` / `?[` 短路掉（它自己或同一条成员链上更早的一环是
  /// null-aware）。
  static bool _nullShorting(Expression node) {
    for (Expression? n = node; n != null;) {
      switch (n) {
        case MethodInvocation():
          if (n.isNullAware) return true;
          n = syntacticReceiver(n);
        case PropertyAccess():
          if (n.isNullAware) return true;
          n = syntacticReceiver(n);
        case IndexExpression():
          if (n.isNullAware) return true;
          n = syntacticReceiver(n);
        default:
          return false;
      }
    }
    return false;
  }

  static bool _isTrue(Expression e) => e is BooleanLiteral && e.value;
}
