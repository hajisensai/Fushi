import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/no_state_error_receiver.dart';
import '../ratchet.dart';

/// 不按 `StateError` 接运行期失败：`on StateError` catch 子句与 `is StateError` 判别都算一处。
///
/// BUG-5724：#4680 把一批运行期状态的抛出点（关库、配置行不在……）从 `throw StateError(…)` 改成类型化异常
/// （`SrsCoreClosedException`、`ProfileNotFoundException`），沿调用链靠 `on StateError` 接住它们的接收方
/// 静默漏接——远程复习关库从 409 变成 500，换背景图时配置行不在整个失败。漏接在编译期、测试期都不报，
/// 只有沿调用链逐个核对才看得出。根因在接收方：`StateError` 是 [Error]（编程错误），用它承载「运行期
/// 状态」这一分支，接收方就绑在了抛出方「恰好抛的是哪种 Error」上。所以只许接具体的异常类型
/// （`implements Exception`，或 `StateError` 的具名子类如 `PrefsNotLoadedError`——那是带名字的契约）。
///
/// 判据按已解析的类型：子句 / `is` 右边的类型解析到 `dart:core` 的 `StateError` 本身才算；它的子类、
/// 同名的别的类不算。`is!` 同样算（同一个判别）。
///
/// 边界：规则管的是「新增接收方」，不能跨库读被调方的函数体，所以判不了「这个 try 体里到底会不会抛
/// StateError」。存量接收方记在账里（`lib/src/ledger/no_state_error_receiver.dart`，每条写明它接的是谁
/// 明写的 StateError）：改抛出类型的人要对着账把那几处一并改接新类型；改完一处账就往下调。
class NoStateErrorReceiver extends RatchetedRule {
  NoStateErrorReceiver()
    : super(StateErrorReceivers.ledger, description: '不按 StateError 接运行期失败');

  static const String ruleName = StateErrorReceivers.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't receive failures as {0}: {1}",
    correctionMessage:
        'Have the thrower throw a typed exception (implements Exception) and '
        'catch that type; StateError is an Error, and a receiver bound to it '
        'silently stops catching once the thrower is typed (BUG-5724).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} receiver(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/no_state_error_receiver.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Collector collector = _Collector();
    unit.accept(collector);
    return collector.sites;
  }
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitCatchClause(CatchClause node) {
    final TypeAnnotation? type = node.exceptionType;
    if (type != null && _isStateError(type.type)) {
      sites.add(
        RuleSite(
          type,
          StateErrorReceivers.onKind,
          'this stops catching as soon as the thrower switches to a typed '
          'exception.',
        ),
      );
    }
    super.visitCatchClause(node);
  }

  @override
  void visitIsExpression(IsExpression node) {
    if (_isStateError(node.type.type)) {
      sites.add(
        RuleSite(
          node.type,
          StateErrorReceivers.isKind,
          'branching on StateError binds the receiver to which Error the '
          'thrower happens to use.',
        ),
      );
    }
    super.visitIsExpression(node);
  }

  /// [type] 是不是 `dart:core` 的 `StateError` 本身（不含子类）。
  static bool _isStateError(DartType? type) =>
      type is InterfaceType &&
      type.element.name == 'StateError' &&
      type.element.library.uri.toString() == 'dart:core';
}
