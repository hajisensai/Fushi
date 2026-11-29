import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/seek_landing_guess.dart';
import '../ratchet.dart';

/// 「seek 落地了没有」只听播放后端的事件（架构重构 H4，`SeekTracker`）。
///
/// 原先五套落地猜测（BUG-179 / 378 / 796 / 1288 / 2731 / 3313 / 3488 / 3561 /
/// 4906）都是同一个形状：记下目标，再按**拍数倒计时 / 时间寿命 / 位置离目标多近**
/// 去猜。规则认这几种机制本身，不认名字：
///
/// - [SeekLandingGuess.fieldCountdown]：对字段 / 顶层变量里的 int 做 `--` / `-=`
///   （按拍数倒计时的寿命）；
/// - [SeekLandingGuess.intDistance]：两个 int 之差取 `.abs()`（位置容差）；
/// - [SeekLandingGuess.eventFabrication]：构造 `SeekBackendEvent`——只有后端能宣布
///   收场，页面 / 控制器逻辑不能扮演后端；
/// - [SeekLandingGuess.eventSourceImpl]：实现 `SeekEventSource` 的类。
///
/// 现存命中按「文件 × kind」登记在账本里，每条写明为什么不是猜落地。新功能要知道
/// 「seek 在不在途 / 落没落地」读 `SeekTracker.inFlight`、订阅 `seekSettled` /
/// `framePresented`，不自己记。
class SeekLandingGuessRule extends RatchetedRule {
  SeekLandingGuessRule()
    : super(SeekLandingGuess.ledger, description: 'seek 落地只听后端事件，不猜');

  static const String ruleName = SeekLandingGuess.ruleName;

  static const String _trackerLibrary = '/src/media/video/seek_tracker.dart';

  static const LintCode code = LintCode(
    ruleName,
    'Seek-landing guess shape ({0}): {1}',
    correctionMessage:
        'Whether a seek is in flight / has landed comes from the playback '
        'backend (SeekTracker.inFlight, seekSettled, framePresented). If this '
        'is not about seeks, register it in '
        'packages/fushi_lints/lib/src/ledger/seek_landing_guess.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} site(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/seek_landing_guess.dart.',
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

  static bool isTrackerType(Element? element, String name) =>
      element is InterfaceElement &&
      element.name == name &&
      element.library.uri.path.endsWith(_trackerLibrary);
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitPostfixExpression(PostfixExpression node) {
    if (node.operator.type == TokenType.MINUS_MINUS) {
      _countdown(node, node.writeElement, node.writeType);
    }
    super.visitPostfixExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    if (node.operator.type == TokenType.MINUS_MINUS) {
      _countdown(node, node.writeElement, node.writeType);
    }
    super.visitPrefixExpression(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    if (node.operator.type == TokenType.MINUS_EQ) {
      _countdown(node, node.writeElement, node.writeType);
    }
    super.visitAssignmentExpression(node);
  }

  void _countdown(AstNode node, Element? target, DartType? type) {
    if (type == null || !type.isDartCoreInt) return;
    // 局部变量 / 形参是一次计算里的游标；字段与顶层变量跨帧存活，才是寿命。
    final bool nonLocal = switch (target) {
      SetterElement() => true,
      PropertyAccessorElement() => true,
      FieldElement() || TopLevelVariableElement() => true,
      _ => false,
    };
    if (!nonLocal) return;
    sites.add(
      RuleSite(
        node,
        SeekLandingGuess.fieldCountdown,
        'a stored int counting down across ticks is a lifetime guess.',
      ),
    );
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == 'abs' && node.argumentList.arguments.isEmpty) {
      Expression? target = node.target;
      while (target is ParenthesizedExpression) {
        target = target.expression;
      }
      if (target is BinaryExpression &&
          target.operator.type == TokenType.MINUS &&
          (target.staticType?.isDartCoreInt ?? false)) {
        sites.add(
          RuleSite(
            node,
            SeekLandingGuess.intDistance,
            'comparing how close one int is to another is a position-tolerance '
            'guess.',
          ),
        );
      }
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final Element? owner = node.constructorName.element?.enclosingElement;
    if (SeekLandingGuessRule.isTrackerType(owner, 'SeekBackendEvent')) {
      sites.add(
        RuleSite(
          node,
          SeekLandingGuess.eventFabrication,
          'only a playback backend announces how a seek ended.',
        ),
      );
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final ClassElement? element = node.declaredFragment?.element;
    if (element != null &&
        element.allSupertypes.any(
          (InterfaceType t) =>
              SeekLandingGuessRule.isTrackerType(t.element, 'SeekEventSource'),
        )) {
      sites.add(
        RuleSite(
          node.namePart,
          SeekLandingGuess.eventSourceImpl,
          'seek event sources (backends) are a registered list.',
        ),
      );
    }
    super.visitClassDeclaration(node);
  }
}
