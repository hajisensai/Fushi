import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/sync_stage_error_boundary.dart';
import '../ratchet.dart';

/// 同步编排的错误边界只有阶段执行器（`SyncStageRunner.execute`）一层。
///
/// 阶段体（声明 `SyncOrchestrator` 的库，即 `fushi/lib/src/sync/sync_orchestrator.dart`
/// 及其 part；作用域是 `fushi/lib/src/sync/`，库按解析出的类认）里，方法体里不在
/// 循环 / 闭包中的 `catch` 就是「整段失败自己接住再返回」：执行器看到的是正常返回，
/// 只能按「有条目失败」（partial）记，冷却戳照写——整个维度这一轮没同步，却要等过
/// 冷却窗才重试；而且「算 aborted 还是 partial」取决于那个 `try` 恰好包到了哪一行。
/// 整段失败一律直接抛给执行器。
///
/// 按结构判，不看 catch 里写了什么、调了哪个函数（返修起因：旧的文本守卫只认 catch 后
/// 第一句是 `_noteDimensionError(`，换成 `report.noteError` / `debugPrint` 就漏过）：
///
/// - `method_catch:<方法>`：方法体里不在循环 / 闭包中的 catch 子句——无论里面写什么都
///   算，只能经账本按「文件 × 方法 × 个数」登记；
/// - `swallowed:<方法>`：循环 / 闭包里（逐条目）的 catch 子句，既没有以重抛结尾，也没有
///   经统一边界 `_noteDimensionError`（解析出的元素：本库的顶层函数，它先放行中止整轮的
///   异常、再记进报告）——失败从报告里消失，同样只能登记。
///
/// 以重抛结尾（最后一句是 `rethrow` / `throw` / 返回 `Never` 的调用）的 catch 不拦：它
/// 不会让失败停在这里。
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
    if (_endsInThrow(node.body)) return;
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
    } else if (!_callsBoundary(node.body)) {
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

  /// catch 所在的成员名，以及它是不是在循环 / 闭包里（逐条目）。
  static ({String member, bool nested}) _site(CatchClause node) {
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
        case FunctionExpression(:final AstNode? parent)
            when parent is! FunctionDeclaration ||
                parent.parent is! CompilationUnit:
          nested = true;
        default:
          break;
      }
    }
    return (member: '?', nested: nested);
  }

  static bool _endsInThrow(Block body) {
    if (body.statements.isEmpty) return false;
    final Statement last = body.statements.last;
    if (last is! ExpressionStatement) return false;
    final Expression e = last.expression;
    return e is ThrowExpression ||
        e is RethrowExpression ||
        (e.staticType?.isBottom ?? false);
  }

  bool _callsBoundary(Block body) {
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
