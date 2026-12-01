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
/// 判据按已解析的类型：类型解析到 `dart:core` 的 `StateError` 本身才算；它的子类、同名的别的类不算。
/// 前缀导入（`core.StateError`）、typedef 别名都按解析后的类型认。算作「接收方」的写法：
/// - `on StateError` catch 子句（[StateErrorReceivers.onKind]）；
/// - 按类型判别（[StateErrorReceivers.isKind]）：`is` / `is!`；Dart 3 模式里的对象模式
///   `StateError()`、声明变量模式 `StateError e`、通配模式 `StateError _`（`switch` 语句 / 表达式、
///   `if (x case …)` 都走这三种模式）；类型字面量 `StateError`（`runtimeType == StateError`、
///   `case StateError:` 常量模式）；泛型调用 / 构造的类型实参是 `StateError`——显式写出的
///   （`whereType<StateError>()`、带类型实参的 tear-off）与靠推断得出的（`future.onError((StateError e,
///   st) => …)`、`guard(() => 1, (StateError e) => 0)`）一样算，按解析后的 `typeArgumentTypes` 判；
///   构造调用（`const Filter<StateError>()`）按构造出来的已解析类型判。
///
/// 不算：构造 / 抛出（`throw StateError(…)`）、子类声明（`extends StateError`）、变量 / 字段 / 参数 /
/// 返回值的类型标注（`Catcher<StateError> c;`、`Iterable<StateError> f()`——标注本身不挑失败，真正按
/// 类型挑的那次调用 / 构造另算）、集合字面量的类型实参——这些不按类型挑出失败。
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

  @override
  void visitObjectPattern(ObjectPattern node) {
    _typeTest(node.type, 'matching StateError() in a pattern');
    super.visitObjectPattern(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    final TypeAnnotation? type = node.type;
    if (type != null) _typeTest(type, 'binding a StateError pattern variable');
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitWildcardPattern(WildcardPattern node) {
    final TypeAnnotation? type = node.type;
    if (type != null) _typeTest(type, 'matching StateError _ in a pattern');
    super.visitWildcardPattern(node);
  }

  @override
  void visitTypeLiteral(TypeLiteral node) {
    _typeTest(node.type, 'comparing against the StateError type literal');
    super.visitTypeLiteral(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    _typeArguments(node.typeArguments, node.typeArgumentTypes, node.methodName);
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    _typeArguments(node.typeArguments, node.typeArgumentTypes, node.function);
    super.visitFunctionExpressionInvocation(node);
  }

  @override
  void visitFunctionReference(FunctionReference node) {
    // `es.whereType<StateError>` 这种带类型实参的 tear-off。
    _typeArguments(node.typeArguments, node.typeArgumentTypes, node);
    super.visitFunctionReference(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    // `const Filter<StateError>()`、`Filter((StateError e) => …)`：按构造出来的已解析类型判。
    final NamedType type = node.constructorName.type;
    final DartType? created = node.staticType;
    _typeArguments(
      type.typeArguments,
      created is InterfaceType ? created.typeArguments : null,
      type,
    );
    super.visitInstanceCreationExpression(node);
  }

  /// 泛型调用 / 构造的类型实参：显式写出的报在那个实参上；推断出来的（`future.onError((StateError e,
  /// st) => …)` 推出 `onError<StateError>`）报在 [inferredAt] 上。
  void _typeArguments(
    TypeArgumentList? explicit,
    List<DartType>? resolved,
    AstNode inferredAt,
  ) {
    if (explicit != null) {
      for (final TypeAnnotation arg in explicit.arguments) {
        _typeTest(arg, 'filtering by the StateError type argument');
      }
      return;
    }
    if (resolved == null || !resolved.any(_isStateError)) return;
    sites.add(
      RuleSite(
        inferredAt,
        StateErrorReceivers.isKind,
        'the StateError type argument (inferred here) binds the receiver to '
        'which Error the thrower happens to use.',
      ),
    );
  }

  void _typeTest(TypeAnnotation type, String what) {
    if (!_isStateError(type.type)) return;
    sites.add(
      RuleSite(
        type,
        StateErrorReceivers.isKind,
        '$what binds the receiver to which Error the thrower happens to use.',
      ),
    );
  }

  /// [type] 是不是 `dart:core` 的 `StateError` 本身（不含子类）。
  static bool _isStateError(DartType? type) =>
      type is InterfaceType &&
      type.element.name == 'StateError' &&
      type.element.library.uri.toString() == 'dart:core';
}
