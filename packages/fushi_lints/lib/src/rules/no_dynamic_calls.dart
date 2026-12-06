import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/no_dynamic_calls.dart';
import '../ratchet.dart';

/// 不在 `dynamic`（或裸 `Function`）上调用成员：语义同 linter 的 `avoid_dynamic_calls`，做成
/// 按文件计数的棘轮版本（存量登记在账，新增一律报）。
///
/// BUG-5765：本插件的规则都按**解析出的元素 / 静态类型**判（`reader_position_single_writer`
/// 认 `upsertReaderPosition`、`ReaderProgressStore.commit` 的元素……）。`dynamic` 接收者上的
/// 成员访问没有元素，运行期按名字查找：`final dynamic d = db; d.upsertReaderPosition(row);`
/// 在每条按元素判的规则面前都是零报。这条规则让「转成 dynamic 绕开别的规则」写不出来——
/// 也顺带堵住 dynamic 调用本身的运行期 NoSuchMethodError。
///
/// 算一处的写法（接收者 / 被调者的静态类型是 `dynamic`，或被调者是裸 `Function`）：
/// - 方法调用 `d.m()`、级联 `d..m()`、可空调用 `d?.m()`；调用一个 `dynamic` / `Function`
///   类型的值 `f()`、`(expr)()`；
/// - 读写属性 `d.p` / `d?.p` / `d.p = v`、下标 `d[k]` / `d[k] = v`；
/// - 可重载的运算符：二元（`d + 1`、`d < x`，`==` 除外）、一元（`-d`、`~d`）、自增自减、
///   复合赋值（`d += 1`）。
///
/// 不算（与 `avoid_dynamic_calls` 一致）：`Object` 上人人都有的 `toString()` /
/// `hashCode` / `runtimeType` / `noSuchMethod(…)`；`==` / `!=`；`is` / `as`、`!` 断言（先把值
/// 转成静态类型再调就不是 dynamic 调用了——这正是改法）。
///
/// 存量（JSON 解码结果上的下标、跨 isolate 消息……）按「文件 × kind」记在
/// `lib/src/ledger/no_dynamic_calls.dart`，改成带类型的读法一处就把数字调小。
class NoDynamicCallsRule extends RatchetedRule {
  NoDynamicCallsRule()
    : super(DynamicCalls.ledger, description: '不在 dynamic 上调用成员');

  static const String ruleName = DynamicCalls.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Dynamic {0}: {1}',
    correctionMessage:
        'Give the receiver a static type first (a typed variable, a pattern, '
        'or an `as`/`is` check); dynamic member access has no element, so the '
        "repo's element-based lints cannot see it (BUG-5765).",
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0}(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/no_dynamic_calls.dart.',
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

/// `Object` 上任何值都有的成员：在 dynamic 上用它们不会因为「没有这个成员」而失败。
const Set<String> _objectGetters = <String>{'hashCode', 'runtimeType'};

bool _isDynamic(DartType? type) => type is DynamicType;

/// 被调者的类型是 dynamic 或裸 `Function`（调用它没有签名可查）。
bool _isUntypedCallee(DartType? type) =>
    type is DynamicType || (type is InterfaceType && type.isDartCoreFunction);

class _Collector extends CodeVisitor {
  final List<RuleSite> sites = <RuleSite>[];

  void _add(AstNode node, String detail) =>
      sites.add(RuleSite(node, DynamicCalls.callKind, detail));

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    final Expression? target = node.realTarget;
    if (target == null) {
      // `f()`：f 是 dynamic / Function 类型的变量、字段、参数或 getter。
      final Element? element = node.methodName.element;
      final DartType? calleeType = switch (element) {
        VariableElement(:final DartType type) => type,
        GetterElement(:final DartType returnType) => returnType,
        _ => null,
      };
      if (_isUntypedCallee(calleeType)) {
        _add(node.methodName, 'calling `$name`, whose type has no signature.');
      }
    } else if (_isDynamic(target.staticType) &&
        !_isObjectMethodCall(name, node.argumentList)) {
      _add(node.methodName, 'calling `.$name(…)` on a dynamic receiver.');
    } else if (name == 'call' && _isUntypedCallee(target.staticType)) {
      _add(node.methodName, 'calling `.call(…)` on an untyped function.');
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    if (_isUntypedCallee(node.function.staticType)) {
      _add(node.function, 'invoking a value whose type has no signature.');
    }
    super.visitFunctionExpressionInvocation(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    final String name = node.propertyName.name;
    if (_isDynamic(node.realTarget.staticType) &&
        !_objectGetters.contains(name)) {
      _add(node.propertyName, 'accessing `.$name` on a dynamic receiver.');
    }
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    final String name = node.identifier.name;
    if (node.prefix.element is! PrefixElement &&
        _isDynamic(node.prefix.staticType) &&
        !_objectGetters.contains(name)) {
      _add(node.identifier, 'accessing `.$name` on a dynamic receiver.');
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    if (_isDynamic(node.realTarget.staticType)) {
      _add(node, 'indexing a dynamic receiver.');
    }
    super.visitIndexExpression(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    final TokenType op = node.operator.type;
    if (op.isUserDefinableOperator &&
        op != TokenType.EQ_EQ &&
        _isDynamic(node.leftOperand.staticType)) {
      _add(node, 'operator `${op.lexeme}` on a dynamic operand.');
    }
    super.visitBinaryExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    final TokenType op = node.operator.type;
    if (op != TokenType.BANG &&
        _isDynamic(node.readType ?? node.operand.staticType)) {
      _add(node, 'operator `${op.lexeme}` on a dynamic operand.');
    }
    super.visitPrefixExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    final TokenType op = node.operator.type;
    if (op != TokenType.BANG &&
        _isDynamic(node.readType ?? node.operand.staticType)) {
      _add(node, 'operator `${op.lexeme}` on a dynamic operand.');
    }
    super.visitPostfixExpression(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final TokenType op = node.operator.type;
    if (op != TokenType.EQ &&
        op != TokenType.QUESTION_QUESTION_EQ &&
        _isDynamic(node.readType)) {
      _add(node, 'compound assignment on a dynamic value.');
    }
    super.visitAssignmentExpression(node);
  }
}

/// `toString()` / `noSuchMethod(invocation)`：`Object` 上人人都有的方法。
bool _isObjectMethodCall(String name, ArgumentList args) =>
    (name == 'toString' && args.arguments.isEmpty) ||
    (name == 'noSuchMethod' &&
        args.arguments.length == 1 &&
        args.arguments.first is! NamedArgument);
