import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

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
/// 按机制判，不看 catch 写在哪一层语法里、也不看里面调的函数叫什么（返修起因：旧的文本
/// 守卫只认 catch 后第一句是 `_noteDimensionError(`，换成 `report.noteError` /
/// `debugPrint` 就漏过；第二版把「任何闭包里」都当逐条目，套一层 `runExclusive` 锁闭包
/// 再调边界就漏过；只看 catch 子句，`.catchError` 吞错就漏过）：
///
/// - catch 位点 = `catch` 子句，以及按解析出的接收者类型认的错误回调：接收者是
///   `Future` / `Stream`（或其子类型）的 `catchError` / `onError` / `then(onError:)` /
///   `handleError` / `listen(onError:)`，`dart:async` 的 `runZonedGuarded` /
///   `runZoned(onError:)`；
/// - 逐条目 = 在 `for` / `while` / `do` / 集合 `for` 里，或在交给 `Iterable` / `Stream` /
///   `Map` 迭代方法（及 `Future.forEach` / `Future.doWhile`）的逐元素回调里；锁闭包、
///   zone、局部函数只是把方法体换个地方写，不改变层级；
/// - `method_catch:<方法>`：不在逐条目里的 catch 位点——无论里面写什么都算，只能经账本
///   按「文件 × 方法 × 个数」登记；
/// - `swallowed:<方法>`：逐条目里的 catch 位点，既没有以重抛结尾，也没有经统一边界
///   `_noteDimensionError`（解析出的元素：本库的顶层函数，它先放行中止整轮的异常、再记进
///   报告）——失败从报告里消失，同样只能登记。
///
/// 以重抛结尾（最后一句是 `rethrow` / `throw` / 返回 `Never` 的调用；回调是 `=> throw`
/// 或返回 `Never` 的函数）的位点不拦：它不会让失败停在这里。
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
        '_noteDimensionError inside the per-item loop). A catch that really '
        'belongs here is registered in '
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

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.library);

  final LibraryElement? library;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitCatchClause(CatchClause node) {
    super.visitCatchClause(node);
    _judge(
      node,
      endsInThrow: _blockEndsInThrow(node.body),
      callsBoundary: () => _callsBoundary(node.body),
    );
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    super.visitMethodInvocation(node);
    for (final Expression handler in _errorHandlers(node)) {
      _judgeHandler(handler);
    }
  }

  /// 一个错误回调就是一个 catch 位点，按同一套判据；诊断落在回调本身。
  void _judgeHandler(Expression handler) {
    if (handler is FunctionExpression) {
      switch (handler.body) {
        case BlockFunctionBody(:final Block block):
          _judge(
            handler,
            endsInThrow: _blockEndsInThrow(block),
            callsBoundary: () => _callsBoundary(block),
          );
        case ExpressionFunctionBody(:final Expression expression):
          _judge(
            handler,
            endsInThrow: _isThrow(expression),
            callsBoundary: () => _callsBoundary(expression),
          );
        default:
          _judge(handler, endsInThrow: false, callsBoundary: () => false);
      }
      return;
    }
    // 拆下来的函数 / 变量：看不到回调体，只有返回 Never 才算一定重抛。
    final DartType? type = handler.staticType;
    _judge(
      handler,
      endsInThrow: type is FunctionType && type.returnType.isBottom,
      callsBoundary: () => false,
    );
  }

  void _judge(
    AstNode node, {
    required bool endsInThrow,
    required bool Function() callsBoundary,
  }) {
    if (endsInThrow) return;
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
    } else if (!callsBoundary()) {
      sites.add(
        RuleSite(
          node,
          'swallowed:${at.member}',
          'this catch neither rethrows nor goes through '
              '${SyncStageErrorBoundaryRule.boundaryFunction}, so the failure '
              'disappears from the sync report.',
        ),
      );
    }
  }

  /// [node] 这个调用上挂的错误回调实参（不是错误回调的调用返回空）。
  ///
  /// 按解析出的接收者类型认：接收者是 `Future` / `Stream`（或其子类型）时，
  /// `catchError` / `onError`（`FutureExtensions.onError` 这类扩展同样按名字 + 接收者
  /// 类型认）/ `handleError` 的第一个位置实参，`then` / `listen` 的 `onError:`；
  /// `dart:async` 顶层的 `runZonedGuarded` 第二个位置实参、`runZoned` 的 `onError:`。
  static List<Expression> _errorHandlers(MethodInvocation node) {
    final String name = node.methodName.name;
    final Expression? target = node.realTarget;
    final DartType? receiver = target?.staticType;
    if (_isOrImplements(receiver, _isFuture)) {
      if (name == 'catchError' || name == 'onError') {
        return _positional(node, 0);
      }
      if (name == 'then') return _named(node, 'onError');
    }
    if (_isOrImplements(receiver, _isStream)) {
      if (name == 'handleError') return _positional(node, 0);
      if (name == 'listen') return _named(node, 'onError');
    }
    final Element? element = node.methodName.element;
    if (target == null &&
        element is TopLevelFunctionElement &&
        element.library.isDartAsync) {
      if (name == 'runZonedGuarded') return _positional(node, 1);
      if (name == 'runZoned') return _named(node, 'onError');
    }
    return const <Expression>[];
  }

  static List<Expression> _positional(MethodInvocation node, int index) {
    final List<Expression> positional = <Expression>[
      for (final Argument a in node.argumentList.arguments)
        if (a is Expression) a,
    ];
    return index < positional.length
        ? <Expression>[positional[index]]
        : const <Expression>[];
  }

  static List<Expression> _named(MethodInvocation node, String name) {
    return <Expression>[
      for (final Argument a in node.argumentList.arguments)
        if (a is NamedArgument && a.name.lexeme == name) a.argumentExpression,
    ];
  }

  static bool _isFuture(InterfaceType t) => t.isDartAsyncFuture;

  static bool _isStream(InterfaceType t) => t.isDartAsyncStream;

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

  static bool _blockEndsInThrow(Block body) {
    if (body.statements.isEmpty) return false;
    final Statement last = body.statements.last;
    if (last is! ExpressionStatement) return false;
    return _isThrow(last.expression);
  }

  static bool _isThrow(Expression e) {
    return e is ThrowExpression ||
        e is RethrowExpression ||
        (e.staticType?.isBottom ?? false);
  }

  bool _callsBoundary(AstNode body) {
    final _BoundaryCalls finder = _BoundaryCalls(library);
    body.accept(finder);
    return finder.found;
  }
}

class _BoundaryCalls extends RecursiveAstVisitor<void> {
  _BoundaryCalls(this.library);

  final LibraryElement? library;
  bool found = false;

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // 闭包里的调用不算这个 catch 走了边界（闭包可能根本不被调用）。
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final Element? element = node.methodName.element;
    if (element is TopLevelFunctionElement &&
        element.name == SyncStageErrorBoundaryRule.boundaryFunction &&
        library != null &&
        element.library.uri == library!.uri) {
      found = true;
    }
    super.visitMethodInvocation(node);
  }
}
