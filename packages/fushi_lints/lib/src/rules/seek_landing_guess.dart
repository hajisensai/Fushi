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
/// 去猜。规则认这几种机制的结构（按解析出的元素与静态类型），不认名字、也不认写法：
///
/// - [SeekLandingGuess.fieldCountdown]：跨帧存活的 int（字段 / 顶层变量）往下数——
///   `--`、`-=`、`x = x - k` 都算；
/// - [SeekLandingGuess.fieldTickCounter]：跨帧存活的 int 往上数（`++`、`+=`、
///   `x = x + k`），同一个变量又在本文件里和非零常量比大小——「加到 N 拍就算」；
/// - [SeekLandingGuess.intDistance]：两个量的距离——int / Duration 的差取 `.abs()`
///   （含 `(a - b).inMilliseconds.abs()`），或三元 `a > b ? a - b : b - a`；
/// - [SeekLandingGuess.toleranceWindow]：单侧容差——`pos >= target - tol` 这类
///   「一侧是 `x ± 余量`」的 int 比较：余量是具名的（const、带常量默认值的参数），
///   或是字面量且比较里读了跨帧存活的 int（记下的目标）；和集合长度比的下标边界不算；
/// - [SeekLandingGuess.elapsedLifetime]：时间寿命——`DateTime.difference` /
///   `Stopwatch.elapsed*` / 「现在 − 记下的时间戳」与常量比大小；
/// - [SeekLandingGuess.trackerTargetArithmetic]：拿 `SeekRequest.targetMs` 做算术 /
///   比较（目标只用来发 seek 与显示，落没落地问 tracker）；
/// - [SeekLandingGuess.eventFabrication]：构造 `SeekBackendEvent`——只有后端能宣布
///   收场；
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
    return collector.finish();
  }

  static bool isTrackerType(Element? element, String name) =>
      element is InterfaceElement &&
      element.name == name &&
      element.library.uri.path.endsWith(_trackerLibrary);
}

/// [e] 去掉括号。
Expression _unwrap(Expression e) {
  Expression x = e;
  while (x is ParenthesizedExpression) {
    x = x.expression;
  }
  return x;
}

/// 读 / 写的那个跨帧存活的变量（字段 / 顶层变量，非 const）；局部变量、形参、
/// const、方法返回值返回 null。
PropertyInducingElement? _storedVariable(Element? element) {
  final PropertyInducingElement? variable = switch (element) {
    final PropertyAccessorElement a => a.variable,
    final PropertyInducingElement v => v,
    _ => null,
  };
  if (variable == null || variable.isConst) return null;
  if (variable is! FieldElement && variable is! TopLevelVariableElement) {
    return null;
  }
  return variable;
}

/// 表达式本身读的那个跨帧存活的变量（`_x`、`this._x`、`obj.x`、`prefix.x`）。
PropertyInducingElement? _readStored(Expression e) {
  final Expression x = _unwrap(e);
  return switch (x) {
    SimpleIdentifier() => _storedVariable(x.element),
    PrefixedIdentifier() => _storedVariable(x.identifier.element),
    PropertyAccess() => _storedVariable(x.propertyName.element),
    _ => null,
  };
}

bool _isInt(Expression e) => e.staticType?.isDartCoreInt ?? false;

/// 编译期常量的数值部分（int 字面量、const 变量 / 字段、`const Duration(...)`、取负）。
/// [nonTrivial] 时排除字面量 0 / 1（`length - 1`、`> 0` 这类下标 / 计数判断）。
bool _isConstant(Expression e, {bool nonTrivial = false}) {
  final Expression x = _unwrap(e);
  if (x is IntegerLiteral) {
    final int v = x.value ?? 0;
    return !nonTrivial || (v != 0 && v != 1);
  }
  if (x is DoubleLiteral) return true;
  if (x is PrefixExpression && x.operator.type == TokenType.MINUS) {
    return _isConstant(x.operand, nonTrivial: nonTrivial);
  }
  if (x is InstanceCreationExpression) return x.isConst;
  final Element? element = switch (x) {
    SimpleIdentifier() => x.element,
    PrefixedIdentifier() => x.identifier.element,
    PropertyAccess() => x.propertyName.element,
    _ => null,
  };
  return switch (element) {
    final PropertyAccessorElement a => a.variable.isConst,
    final VariableElement v => v.isConst,
    _ => false,
  };
}

/// 具名的容差余量：const 变量 / 字段（非 0 / 1），或默认值是常量的参数
/// （`int toleranceMs = _kTolerance` 这种把容差做成可调参数的纯函数）。
bool _isNamedMargin(Expression e) {
  final Expression x = _unwrap(e);
  if (x is IntegerLiteral || x is DoubleLiteral) return false;
  if (_isConstant(x, nonTrivial: true)) return true;
  final Element? element = x is SimpleIdentifier ? x.element : null;
  return element is FormalParameterElement &&
      element.hasDefaultValue &&
      element.type.isDartCoreInt;
}

/// [e]（或它的加减子项）读了 dart:core / dart:typed_data 里的 `length` /
/// `lengthInBytes`。
bool _readsLength(Expression e) {
  final Expression x = _unwrap(e);
  if (x is BinaryExpression) {
    return _readsLength(x.leftOperand) || _readsLength(x.rightOperand);
  }
  final Element? element = switch (x) {
    PrefixedIdentifier() => x.identifier.element,
    PropertyAccess() => x.propertyName.element,
    _ => null,
  };
  if (element is! PropertyAccessorElement ||
      (element.name != 'length' && element.name != 'lengthInBytes')) {
    return false;
  }
  final Uri uri = element.library.uri;
  return uri.scheme == 'dart' &&
      (uri.path == 'core' ||
          uri.path == 'typed_data' ||
          uri.path.startsWith('_'));
}

bool _isRelational(TokenType t) =>
    t == TokenType.LT ||
    t == TokenType.LT_EQ ||
    t == TokenType.GT ||
    t == TokenType.GT_EQ;

bool _isCoreType(DartType? type, String name) =>
    type is InterfaceType &&
    type.element.name == name &&
    type.element.library.isDartCore;

/// [e] 递归地读了跨帧存活的 int（只看表达式本身与它的算术子项）。
bool _readsStoredInt(Expression e) {
  final Expression x = _unwrap(e);
  if (_readStored(x) != null && _isInt(x)) return true;
  if (x is BinaryExpression) {
    return _readsStoredInt(x.leftOperand) || _readsStoredInt(x.rightOperand);
  }
  return false;
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  /// 往上数的跨帧 int：变量 → 写入点。
  final Map<PropertyInducingElement, List<AstNode>> _increments =
      <PropertyInducingElement, List<AstNode>>{};

  /// 在本文件里和非零常量比过大小的跨帧 int。
  final Set<PropertyInducingElement> _comparedToConstant =
      <PropertyInducingElement>{};

  List<RuleSite> finish() {
    for (final MapEntry<PropertyInducingElement, List<AstNode>> e
        in _increments.entries) {
      if (!_comparedToConstant.contains(e.key)) continue;
      for (final AstNode node in e.value) {
        sites.add(
          RuleSite(
            node,
            SeekLandingGuess.fieldTickCounter,
            'a stored int counted up and compared with a constant is a '
            'tick-lifetime guess.',
          ),
        );
      }
    }
    return sites;
  }

  @override
  void visitComment(Comment node) {}

  @override
  void visitPostfixExpression(PostfixExpression node) {
    _step(node, node.operator.type, node.writeElement, node.writeType);
    super.visitPostfixExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    _step(node, node.operator.type, node.writeElement, node.writeType);
    super.visitPrefixExpression(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final TokenType op = node.operator.type;
    if (op == TokenType.MINUS_EQ || op == TokenType.PLUS_EQ) {
      _step(node, op, node.writeElement, node.writeType);
    } else if (op == TokenType.EQ) {
      // `x = x - k` / `x = x + k`：右边是以被写变量本身为一侧的加减。
      final Expression rhs = _unwrap(node.rightHandSide);
      final PropertyInducingElement? written = _storedVariable(
        node.writeElement,
      );
      if (written != null &&
          rhs is BinaryExpression &&
          (rhs.operator.type == TokenType.MINUS ||
              rhs.operator.type == TokenType.PLUS) &&
          (identical(_readStored(rhs.leftOperand), written) ||
              (rhs.operator.type == TokenType.PLUS &&
                  identical(_readStored(rhs.rightOperand), written)))) {
        _step(
          node,
          rhs.operator.type == TokenType.MINUS
              ? TokenType.MINUS_MINUS
              : TokenType.PLUS_PLUS,
          node.writeElement,
          node.writeType,
        );
      }
    }
    super.visitAssignmentExpression(node);
  }

  void _step(AstNode node, TokenType op, Element? target, DartType? type) {
    if (type == null || !type.isDartCoreInt) return;
    final PropertyInducingElement? variable = _storedVariable(target);
    if (variable == null) return;
    if (op == TokenType.MINUS_MINUS || op == TokenType.MINUS_EQ) {
      sites.add(
        RuleSite(
          node,
          SeekLandingGuess.fieldCountdown,
          'a stored int counting down across ticks is a lifetime guess.',
        ),
      );
    } else if (op == TokenType.PLUS_PLUS || op == TokenType.PLUS_EQ) {
      (_increments[variable] ??= <AstNode>[]).add(node);
    }
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    final TokenType op = node.operator.type;
    if (_isRelational(op)) _relational(node);
    if (op == TokenType.MINUS || op == TokenType.PLUS || _isRelational(op)) {
      for (final Expression side in <Expression>[
        node.leftOperand,
        node.rightOperand,
      ]) {
        if (_isTrackerTarget(side)) {
          sites.add(
            RuleSite(
              side,
              SeekLandingGuess.trackerTargetArithmetic,
              'a seek target is for issuing the seek, not for judging whether '
              'it landed.',
            ),
          );
        }
      }
    }
    super.visitBinaryExpression(node);
  }

  void _relational(BinaryExpression node) {
    final Expression left = _unwrap(node.leftOperand);
    final Expression right = _unwrap(node.rightOperand);
    // 往上数的计数器和常量比。
    for (final (Expression a, Expression b) in <(Expression, Expression)>[
      (left, right),
      (right, left),
    ]) {
      final PropertyInducingElement? stored = _readStored(a);
      if (stored != null && _isConstant(b, nonTrivial: true)) {
        _comparedToConstant.add(stored);
      }
    }
    // 时间寿命：一侧是常量，另一侧是「经过了多久」。
    for (final (Expression a, Expression b) in <(Expression, Expression)>[
      (left, right),
      (right, left),
    ]) {
      if (_isConstant(b) && _isElapsed(a)) {
        sites.add(
          RuleSite(
            node,
            SeekLandingGuess.elapsedLifetime,
            'comparing elapsed time with a constant is a time-lifetime guess.',
          ),
        );
        return;
      }
    }
    // 单侧容差：一侧是 `x ± 常量`，比较里读了记下的 int。和集合 / 字节缓冲的长度比
    // （`offset + 8 <= bytes.length`）是下标边界，不是位置容差。
    if (!_isInt(left) || !_isInt(right)) return;
    if (_readsLength(left) || _readsLength(right)) return;
    for (final (Expression a, Expression b) in <(Expression, Expression)>[
      (left, right),
      (right, left),
    ]) {
      if (a is BinaryExpression &&
          (a.operator.type == TokenType.MINUS ||
              a.operator.type == TokenType.PLUS) &&
          !_isConstant(a.leftOperand) &&
          !_isConstant(b) &&
          // 具名的余量（const 常量、带常量默认值的参数）本身就宣告「这是容差」；
          // 字面量余量还要比较里读了记下的 int 才算。
          (_isNamedMargin(a.rightOperand) ||
              (_isConstant(a.rightOperand, nonTrivial: true) &&
                  (_readsStoredInt(a.leftOperand) || _readsStoredInt(b))))) {
        sites.add(
          RuleSite(
            node,
            SeekLandingGuess.toleranceWindow,
            'checking whether a position is within a margin of a remembered '
            'target is a position-tolerance guess.',
          ),
        );
        return;
      }
    }
  }

  /// [e] 是「经过了多久」：`DateTime.difference(..)` / `Stopwatch.elapsed` 的
  /// Duration（或其 `in*`）、`Stopwatch.elapsed*` 的 int、或「x − 记下的时间戳」。
  static bool _isElapsed(Expression e) {
    final Expression x = _unwrap(e);
    // 属性读：按解析出的 getter 所属的 dart:core 类认（不靠接收者的静态类型——
    // `_sw.elapsed` 这种前缀标识符的前缀不一定带类型）。
    final (Expression? target, Element? property) = switch (x) {
      PropertyAccess() => (x.target, x.propertyName.element),
      PrefixedIdentifier() => (x.prefix, x.identifier.element),
      _ => (null, null),
    };
    if (property is PropertyAccessorElement) {
      final Element? owner = property.enclosingElement;
      final String name = property.name ?? '';
      final bool core = owner is InterfaceElement && owner.library.isDartCore;
      if (core && owner.name == 'Stopwatch' && name.startsWith('elapsed')) {
        return true;
      }
      if (core &&
          owner.name == 'Duration' &&
          name.startsWith('in') &&
          target != null) {
        return _isElapsed(target);
      }
    }
    if (x is MethodInvocation &&
        x.methodName.name == 'difference' &&
        _isCoreType(x.target?.staticType, 'DateTime')) {
      return true;
    }
    if (x is BinaryExpression &&
        x.operator.type == TokenType.MINUS &&
        _isInt(x) &&
        !_isConstant(x.leftOperand) &&
        _readStored(x.rightOperand) != null) {
      return true;
    }
    return false;
  }

  static bool _isTrackerTarget(Expression e) {
    final Expression x = _unwrap(e);
    final Element? element = switch (x) {
      PrefixedIdentifier() => x.identifier.element,
      PropertyAccess() => x.propertyName.element,
      _ => null,
    };
    if (element is! PropertyAccessorElement || element.name != 'targetMs') {
      return false;
    }
    return SeekLandingGuessRule.isTrackerType(
      element.enclosingElement,
      'SeekRequest',
    );
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == 'abs' && node.argumentList.arguments.isEmpty) {
      final Expression? target = node.target;
      if (target != null) {
        if (_isDifference(target)) _distance(node);
      }
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    // `a > b ? a - b : b - a`：两支是同一对 int 互换次序的差。
    final Expression t = _unwrap(node.thenExpression);
    final Expression f = _unwrap(node.elseExpression);
    if (t is BinaryExpression &&
        f is BinaryExpression &&
        t.operator.type == TokenType.MINUS &&
        f.operator.type == TokenType.MINUS &&
        _isInt(t) &&
        _isInt(f) &&
        _sameRead(t.leftOperand, f.rightOperand) &&
        _sameRead(t.rightOperand, f.leftOperand)) {
      _distance(node);
    }
    super.visitConditionalExpression(node);
  }

  /// [e] 是两个量的差：int 相减、Duration 相减，或 Duration 差取 `in*`
  /// （`(position - pending).inMilliseconds`）。
  static bool _isDifference(Expression e) {
    final Expression x = _unwrap(e);
    if (x is BinaryExpression && x.operator.type == TokenType.MINUS) {
      return _isInt(x) || _isCoreType(x.staticType, 'Duration');
    }
    if (x is PropertyAccess && x.propertyName.name.startsWith('in')) {
      final Expression inner = _unwrap(x.target!);
      return inner is BinaryExpression &&
          inner.operator.type == TokenType.MINUS &&
          _isCoreType(inner.staticType, 'Duration');
    }
    return false;
  }

  static bool _sameRead(Expression a, Expression b) {
    final Expression x = _unwrap(a);
    final Expression y = _unwrap(b);
    final Element? ex = switch (x) {
      SimpleIdentifier() => x.element,
      PrefixedIdentifier() => x.identifier.element,
      PropertyAccess() => x.propertyName.element,
      _ => null,
    };
    final Element? ey = switch (y) {
      SimpleIdentifier() => y.element,
      PrefixedIdentifier() => y.identifier.element,
      PropertyAccess() => y.propertyName.element,
      _ => null,
    };
    if (ex != null && ey != null) return identical(ex, ey);
    return x.toSource() == y.toSource();
  }

  void _distance(AstNode node) {
    sites.add(
      RuleSite(
        node,
        SeekLandingGuess.intDistance,
        'comparing how close one int is to another is a position-tolerance '
        'guess.',
      ),
    );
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
