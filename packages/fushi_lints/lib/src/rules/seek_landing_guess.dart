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
/// **不变式**：作用域里，「这次 seek 到没到」不能从**跨帧记下的状态**推出来——不能有
/// 跨帧存活的数按常量步进去计寿命，也不能拿「位置 / 时间与记下的目标的差」或「记下的
/// 目标 ± 余量」去和别的量比。
///
/// 原先五套落地猜测（BUG-179 / 378 / 796 / 1288 / 2731 / 3313 / 3488 / 3561 /
/// 4906 / 5630）都是同一个形状：记下目标，再按**拍数倒计时 / 时间寿命 / 位置离目标
/// 多近**去猜。规则认这几种机制的结构（按解析出的元素与静态类型），不认名字、也不认
/// 写法。所有判据都作用在表达式的**值来源**上（[_ValueSources]）：局部变量按它在本
/// 函数里得到过的每一个值（初始化与每次 `=` 赋值）展开；本对象 / 全局的字段与顶层
/// 变量保留读本身，再按它在**整个库**（含各 part）里得到过的每个值展开；条件表达式
/// 展开成两支，`dart:math` 的 `max` / `min` 与 `num.clamp` 展开成参与比较的那几个量。
/// 于是 `final d = pos - target; d.abs()`、`final lo = target - tol; pos >= lo`、
/// 写字段时就加了余量再到别的方法里比（`_lo = target - 300;` …… `pos >= _lo`）、
/// `_n = _n > 0 ? _n - 1 : 0`、`_n = max(0, _n - 1)` 与直接写在一处的形状由同一条
/// 判据认出，不按写法逐个加分支。时间按类型认：时钟读数是 `DateTime.now()`、
/// `DateTime` 的 `*SinceEpoch`、`Stopwatch.elapsed*`、在时钟读数上 `add` /
/// `subtract` 出的 `DateTime` 与本库里返回它们的函数；截止时刻是「时钟读数 ± 常量」。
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
/// - [SeekLandingGuess.deadlineLifetime]：截止时刻——「时钟 ± 常量」（可经字段）与
///   时钟读数比（关系运算，或 `DateTime.isAfter` / `isBefore` / `compareTo`）；
/// - [SeekLandingGuess.timedLifetime]：定时改写——以常量时长构造的 `Timer` /
///   `Future.delayed` 在回调里、或 `await Future.delayed(常量)` 之后在同一块里改写
///   跨帧存活的数（int / double / `Duration` / `DateTime`）；
/// - [SeekLandingGuess.trackerTargetArithmetic]：拿 `SeekRequest.targetMs` 做算术 /
///   比较（目标只用来发 seek 与显示，落没落地问 tracker）；
/// - [SeekLandingGuess.eventFabrication]：构造 `SeekBackendEvent`——只有后端能宣布
///   收场；
/// - [SeekLandingGuess.eventSourceImpl]：实现 `SeekEventSource` 的类。
///
/// 现存命中按「文件 × kind」登记在账本里，每条写明为什么不是猜落地。新功能要知道
/// 「seek 在不在途 / 落没落地」读 `SeekTracker.inFlight`、订阅 `seekSettled` /
/// `framePresented`，不自己记；后端的 seek 命令 Future 恰在落地时完成的，用
/// `SeekTracker.awaitCommand`。
///
/// **边界**（静态分析够不着、由行为测试守住的）：值经别的函数的返回值 / 参数跨函数
/// 流动——目标以形参传进纯函数（`reached(posMs, targetMs, {tol = k})`，记下的目标在
/// 调用方）、`bool landed(int a, int b) => near(a, b)` 里 `near` 的实现在别的库——
/// 以及经集合元素或闭包捕获流动，规则只看到调用点；字段在**别的库**里被写（值来源只
/// 求本库）；时钟由别的库的对象给出（`_clock.nowMs`，非 `DateTime` / `Stopwatch`）也
/// 认不出是时钟；计时器到点只改写布尔量（`_seeking = false`）——布尔量与界面的显隐
/// 计时器在结构上分不开，与按拍数倒计时只认 int 同理。共用的「到没到」判定一律收在
/// `SeekTracker` 一处，有声书 / 漫画有声 / 视频的 seek 行为测试
/// （`skip_to_cue_transient_seek_test.dart`、`seek_tracker_test.dart` 等）按平台
/// 回报驱动，断言落地前的位置不推进任何状态。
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
    // 值来源按整个库（含各 part）求：字段在一个文件里写、在另一个 part 里比是常态。
    final _LibraryValues values = _LibraryValues();
    for (final RuleContextUnit u in context.allUnits) {
      u.unit.accept(values);
    }
    final _Collector collector = _Collector(
      _ValueSources(values.values, values.returns, values.stored),
    );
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

/// 读 / 写的那个跨帧存活的变量（字段 / 顶层变量 / 可赋值的属性，非 const）；局部
/// 变量、形参、const、方法返回值、只读属性（`String.length` 这类只有 getter 的）
/// 返回 null。能赋值的属性（`ValueNotifier.value`）算状态。
PropertyInducingElement? _storedVariable(Element? element) {
  final PropertyInducingElement? variable = switch (element) {
    final PropertyAccessorElement a => a.variable,
    final PropertyInducingElement v => v,
    _ => null,
  };
  if (variable == null ||
      variable.isConst ||
      (variable.isOriginGetterSetter && variable.setter == null)) {
    return null;
  }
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
/// [nonTrivial] 时排除字面量 0 / 1 与 `Duration.zero`（`length - 1`、`> 0`、
/// `relative < 0 ? 0 : …` 这类下标 / 计数 / 夹取的符号判断）。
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
  final VariableElement? variable = switch (element) {
    final PropertyAccessorElement a => a.variable,
    final VariableElement v => v,
    _ => null,
  };
  if (variable == null || !variable.isConst) return false;
  // `Duration.zero` 与字面量 0 同属「符号判断」。
  return !nonTrivial || !_isDurationZero(variable);
}

bool _isDurationZero(VariableElement variable) {
  final Element? owner = variable.enclosingElement;
  return variable.name == 'zero' &&
      owner is InterfaceElement &&
      owner.name == 'Duration' &&
      owner.library.isDartCore;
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

/// 库里每个局部变量在它所在函数里得到过的值、每个跨帧存活的变量（字段 / 顶层变量）
/// 在本库里得到过的值：声明时的初始化与每次 `=` 赋值的右边。
class _LibraryValues extends RecursiveAstVisitor<void> {
  final Map<Element, List<Expression>> values = <Element, List<Expression>>{};

  /// 字段 / 顶层变量 → 本库里写给它的每个值。
  final Map<PropertyInducingElement, List<Expression>> stored =
      <PropertyInducingElement, List<Expression>>{};

  /// 本库里声明的函数 / 方法 / getter 的返回表达式（箭头体或 `return` 语句）。
  final Map<Element, List<Expression>> returns = <Element, List<Expression>>{};

  void _body(Element? element, FunctionBody body) {
    if (element == null) return;
    final List<Expression> out = returns[element] ??= <Expression>[];
    if (body is ExpressionFunctionBody) {
      out.add(body.expression);
    } else if (body is BlockFunctionBody) {
      body.block.accept(_Returns(out));
    }
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    _body(node.declaredFragment?.element, node.body);
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _body(node.declaredFragment?.element, node.functionExpression.body);
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    final Expression? init = node.initializer;
    if (init != null) {
      if (element is LocalVariableElement) {
        (values[element] ??= <Expression>[]).add(init);
      } else if (_storedVariable(element)
          case final PropertyInducingElement v) {
        (stored[v] ??= <Expression>[]).add(init);
      }
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Element? element = node.writeElement;
    if (node.operator.type == TokenType.EQ) {
      if (element is LocalVariableElement) {
        (values[element] ??= <Expression>[]).add(node.rightHandSide);
      } else if (_storedVariable(element)
          case final PropertyInducingElement v) {
        (stored[v] ??= <Expression>[]).add(node.rightHandSide);
      }
    }
    super.visitAssignmentExpression(node);
  }
}

/// 一个函数体自己的 `return` 表达式（不进嵌套函数）。
class _Returns extends RecursiveAstVisitor<void> {
  _Returns(this.out);

  final List<Expression> out;

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? e = node.expression;
    if (e != null) out.add(e);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

/// [x] 经隐式 / `this` / 静态 / 导入前缀读的跨帧存活变量（本对象或全局的状态）；从
/// 别的对象上取的字段返回 null（那是那个对象的状态，由 [_ValueSources.remembered]
/// 按接收者另判）。
PropertyInducingElement? _selfStoredRead(Expression x) {
  final Expression? receiver = switch (x) {
    PrefixedIdentifier() => x.prefix,
    PropertyAccess() => x.target,
    _ => null,
  };
  if (receiver != null &&
      receiver is! ThisExpression &&
      receiver is! SuperExpression) {
    final Element? receiverElement = receiver is Identifier
        ? receiver.element
        : null;
    if (receiverElement is! InterfaceElement &&
        receiverElement is! PrefixElement) {
      return null;
    }
  }
  return _readStored(x);
}

/// 表达式的值来源：去括号；局部变量换成它得到过的每个值；本对象 / 全局的跨帧变量
/// 保留读本身，再加上它在本库里得到过的每个值（字段在写的时候就加了余量、在别的方法
/// 里比，与写在一处同样认）；条件表达式换成两支；`dart:math` 的 `max` / `min` 换成
/// 参数；`num.clamp` 换成接收者。递归展开，每个变量只展开一次（自引用的赋值不会
/// 转圈）。
class _ValueSources {
  _ValueSources(this._locals, this._returns, this._stored);

  final Map<Element, List<Expression>> _locals;
  final Map<Element, List<Expression>> _returns;
  final Map<PropertyInducingElement, List<Expression>> _stored;

  /// [e] 读了时钟：某个值来源是 `DateTime.now()`、`DateTime` 的 `*SinceEpoch`、
  /// `Stopwatch.elapsed*`、在时钟读数上 `add` / `subtract` 出来的 `DateTime`，或调用 /
  /// 读取本库里声明的、返回值读了时钟的函数 / 方法 / getter
  /// （`_nowMs() => DateTime.now().millisecondsSinceEpoch`）。
  bool readsClock(Expression e) => _readsClock(e, <Element>{});

  bool _readsClock(Expression e, Set<Element> seen) => _of(e, seen).any((
    Expression s,
  ) {
    if (s is InstanceCreationExpression) {
      final ConstructorElement? ctor = s.constructorName.element;
      final Element? owner = ctor?.enclosingElement;
      return ctor?.name == 'now' &&
          owner is InterfaceElement &&
          owner.name == 'DateTime' &&
          owner.library.isDartCore;
    }
    if (s is MethodInvocation &&
        (s.methodName.name == 'add' || s.methodName.name == 'subtract') &&
        _isCoreType(s.target?.staticType, 'DateTime')) {
      return _readsClock(s.target!, seen);
    }
    final Element? element = switch (s) {
      PropertyAccess() => s.propertyName.element,
      PrefixedIdentifier() => s.identifier.element,
      SimpleIdentifier() => s.element,
      MethodInvocation() => s.methodName.element,
      _ => null,
    };
    if (element is PropertyAccessorElement) {
      final Element? owner = element.enclosingElement;
      final String name = element.name ?? '';
      if (owner is InterfaceElement && owner.library.isDartCore) {
        if (owner.name == 'DateTime' && name.endsWith('SinceEpoch')) {
          return true;
        }
        if (owner.name == 'Stopwatch' && name.startsWith('elapsed')) {
          return true;
        }
      }
    }
    final List<Expression>? body = element == null ? null : _returns[element];
    if (body == null || !seen.add(element!)) return false;
    return body.any((Expression r) => _readsClock(r, seen));
  });

  /// [e] 的某个值来源是**截止时刻**：时钟读数 ± 常量时长 / 常量毫秒（`now + 800`、
  /// `DateTime.now().add(const Duration(...))`、`clock.subtract(_kGrace)`）。按值的来源与
  /// 静态类型认（int / `DateTime`），不按变量名。
  bool isDeadline(Expression e) => of(e).any((Expression s) {
    if (s is BinaryExpression &&
        (s.operator.type == TokenType.PLUS ||
            s.operator.type == TokenType.MINUS)) {
      return (readsClock(s.leftOperand) &&
              _isConstant(s.rightOperand, nonTrivial: true)) ||
          (s.operator.type == TokenType.PLUS &&
              readsClock(s.rightOperand) &&
              _isConstant(s.leftOperand, nonTrivial: true));
    }
    if (s is MethodInvocation &&
        (s.methodName.name == 'add' || s.methodName.name == 'subtract') &&
        _isCoreType(s.target?.staticType, 'DateTime') &&
        s.argumentList.arguments.length == 1) {
      return readsClock(s.target!) &&
          _isConstant(
            s.argumentList.arguments.single.argumentExpression,
            nonTrivial: true,
          );
    }
    return false;
  });

  List<Expression> of(Expression e) => _of(e, <Element>{});

  /// 与 [of] 相同，但沿用调用方的「已展开局部变量」集合：跨层递归（经接收者、
  /// 经函数返回值）共用一份，`node = node.next` 这类自引用不会转圈。
  List<Expression> _of(Expression e, Set<Element> seen) {
    final List<Expression> out = <Expression>[];
    _expand(e, out, seen);
    return out;
  }

  void _expand(Expression e, List<Expression> out, Set<Element> seen) {
    final Expression x = _unwrap(e);
    if (x is SimpleIdentifier) {
      final Element? element = x.element;
      final List<Expression>? values = element is LocalVariableElement
          ? _locals[element]
          : null;
      if (values != null) {
        if (!seen.add(element!)) return;
        for (final Expression v in values) {
          _expand(v, out, seen);
        }
        return;
      }
    }
    final PropertyInducingElement? stored = _selfStoredRead(x);
    final List<Expression>? storedValues = stored == null
        ? null
        : _stored[stored];
    if (storedValues != null) {
      // 读本身也是来源（它是记下的状态，计数器 / 记下的目标那几条判据要看见它）。
      out.add(x);
      if (!seen.add(stored!)) return;
      for (final Expression v in storedValues) {
        _expand(v, out, seen);
      }
      return;
    }
    if (x is ConditionalExpression) {
      _expand(x.thenExpression, out, seen);
      _expand(x.elseExpression, out, seen);
      return;
    }
    if (x is MethodInvocation) {
      final Element? callee = x.methodName.element;
      final String name = x.methodName.name;
      if ((name == 'max' || name == 'min') &&
          callee is TopLevelFunctionElement &&
          callee.library.uri.toString() == 'dart:math') {
        for (final Argument a in x.argumentList.arguments) {
          _expand(a.argumentExpression, out, seen);
        }
        return;
      }
      final Expression? target = x.target;
      if (name == 'clamp' &&
          target != null &&
          (target.staticType?.isDartCoreInt == true ||
              target.staticType?.isDartCoreNum == true ||
              target.staticType?.isDartCoreDouble == true)) {
        _expand(target, out, seen);
        return;
      }
    }
    out.add(x);
  }

  /// [e] 的某个值来源满足 [test]。
  bool any(Expression e, bool Function(Expression source) test) =>
      of(e).any(test);

  /// [e] 的值来自这段代码记下的状态：某个值来源读了本对象（隐式 / `this`）或
  /// 静态 / 顶层的跨帧变量，或是从记下的对象 / 记录上取的属性
  /// （`final t = _restore; t.positionMs`），或是含这类子项的加减。从形参 / 局部值
  /// 对象上读的字段（`b.normCharStart`）不算——那是传进来的数据，不是记下的目标；
  /// 记下的对象上的只读 getter（`_controller.positionMs`）也不算——那是实时值。
  bool remembered(Expression e) => _remembered(e, <Element>{});

  bool _remembered(Expression e, Set<Element> seen) =>
      _of(e, seen).any((Expression s) {
        if (s is BinaryExpression &&
            (s.operator.type == TokenType.PLUS ||
                s.operator.type == TokenType.MINUS)) {
          return _remembered(s.leftOperand, seen) ||
              _remembered(s.rightOperand, seen);
        }
        final Expression? receiver = switch (s) {
          PrefixedIdentifier() => s.prefix,
          PropertyAccess() => s.target,
          _ => null,
        };
        if (receiver == null ||
            receiver is ThisExpression ||
            receiver is SuperExpression) {
          return _readStored(s) != null;
        }
        final Element? receiverElement = receiver is Identifier
            ? receiver.element
            : null;
        if (receiverElement is InterfaceElement ||
            receiverElement is PrefixElement) {
          return _readStored(s) != null;
        }
        // 从记下的对象上取的属性本身也得是状态（字段 / 可赋值属性 / 记录字段）：
        // `_controller.positionMs` 这种 getter 是现读的实时值，不是记下的目标。
        final bool stateProperty =
            _readStored(s) != null || receiver.staticType is RecordType;
        return stateProperty && _remembered(receiver, seen);
      });
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this._sources);

  final _ValueSources _sources;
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
      // `x = x - k` / `x = x + k`，含经局部变量 / 条件 / max / min / clamp 流过来的
      // （`x = x > 0 ? x - 1 : 0`）：右边的某个值来源是以被写变量本身为一侧的加减。
      final PropertyInducingElement? written = _storedVariable(
        node.writeElement,
      );
      if (written != null) {
        for (final Expression rhs in _sources.of(node.rightHandSide)) {
          if (rhs is BinaryExpression &&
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
            break;
          }
        }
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
    // 两侧按值来源展开（`final lo = target - tol; pos >= lo`、字段在别处写成
    // `_lo = target - tol`），每一对来源按同一套判据看；一处比较最多记一次。
    // 比较的某一侧本身读了记下的状态（字段在写时就加了余量）也算「记下的目标」。
    final bool rememberedSide =
        _sources.remembered(node.leftOperand) ||
        _sources.remembered(node.rightOperand);
    for (final Expression left in _sources.of(node.leftOperand)) {
      for (final Expression right in _sources.of(node.rightOperand)) {
        if (_relationalPair(node, left, right, rememberedSide)) return;
      }
    }
  }

  /// 一对值来源上的判据；记了一处返回 true。
  bool _relationalPair(
    BinaryExpression node,
    Expression left,
    Expression right,
    bool rememberedSide,
  ) {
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
    // 时间寿命：一侧是非零常量，另一侧是「经过了多久」（和 0 比是符号判断）。
    for (final (Expression a, Expression b) in <(Expression, Expression)>[
      (left, right),
      (right, left),
    ]) {
      if (_isConstant(b, nonTrivial: true) && _sources.any(a, _isElapsed)) {
        sites.add(
          RuleSite(
            node,
            SeekLandingGuess.elapsedLifetime,
            'comparing elapsed time with a constant is a time-lifetime guess.',
          ),
        );
        return true;
      }
    }
    // 截止时刻：一侧是「时钟读数 ± 常量」形成的截止值，另一侧是时钟读数
    // （`nowMs > _deadlineMs`，`_deadlineMs = nowMs + 800` 可以在别的方法里写）。
    for (final (Expression a, Expression b) in <(Expression, Expression)>[
      (left, right),
      (right, left),
    ]) {
      if (_sources.isDeadline(a) && _sources.readsClock(b)) {
        _deadline(node);
        return true;
      }
    }
    // 差与余量比：`target - pos < 300`——记下的目标减去别的量，和常量比（「x − 记下
    // 的量」那一向是上面的时间寿命）。
    for (final (Expression a, Expression b) in <(Expression, Expression)>[
      (left, right),
      (right, left),
    ]) {
      if (a is BinaryExpression &&
          a.operator.type == TokenType.MINUS &&
          _isInt(a) &&
          _sources.remembered(a.leftOperand) &&
          !_isConstant(a.rightOperand) &&
          _isConstant(b, nonTrivial: true)) {
        sites.add(
          RuleSite(
            node,
            SeekLandingGuess.toleranceWindow,
            'comparing the gap between a remembered target and a position with '
            'a margin is a position-tolerance guess.',
          ),
        );
        return true;
      }
    }
    // 单侧容差：一侧是 `x ± 余量`，且比较的某一侧来自记下的状态（「记下的目标 ±
    // 余量」）。（`|a − b|` / 互换次序的三元差不要求记下的一侧：对称的「两者多近」本身
    // 就是猜测的签名，不会与游标算术混淆，见 [_distance]。）余量是非零常量或带常量默认值的参数；光有余量不够——`end + chunk >
    // total` 的 chunk 与 `target - tol` 的 tol 在结构上分不开，分得开的是有没有记下
    // 的目标。和集合 / 字节缓冲的长度比（`offset + 8 <= bytes.length`）是下标边界。
    if (!_isInt(left) || !_isInt(right)) return false;
    if (_readsLength(left) || _readsLength(right)) return false;
    for (final (Expression a, Expression b) in <(Expression, Expression)>[
      (left, right),
      (right, left),
    ]) {
      if (a is BinaryExpression &&
          (a.operator.type == TokenType.MINUS ||
              a.operator.type == TokenType.PLUS) &&
          !_isConstant(a.leftOperand) &&
          !_isConstant(b) &&
          (_isNamedMargin(a.rightOperand) ||
              _isConstant(a.rightOperand, nonTrivial: true)) &&
          (rememberedSide ||
              _sources.remembered(a.leftOperand) ||
              _sources.remembered(b))) {
        sites.add(
          RuleSite(
            node,
            SeekLandingGuess.toleranceWindow,
            'checking whether a position is within a margin of a remembered '
            'target is a position-tolerance guess.',
          ),
        );
        return true;
      }
    }
    return false;
  }

  /// [e] 是「经过了多久」：`DateTime.difference(..)` / `Stopwatch.elapsed` 的
  /// Duration（或其 `in*`）、`Stopwatch.elapsed*` 的 int、或「时钟读数 − 记下的
  /// 时间戳」（被减数读了时钟，见 [_ValueSources.readsClock]；两个位置 / 字数相减
  /// 不是时间）。
  bool _isElapsed(Expression e) {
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
        return _sources.any(target, _isElapsed);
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
        _sources.readsClock(x.leftOperand) &&
        _sources.remembered(x.rightOperand)) {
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

  void _deadline(AstNode node) {
    sites.add(
      RuleSite(
        node,
        SeekLandingGuess.deadlineLifetime,
        'comparing the clock with a deadline (clock + constant) is a '
        'time-lifetime guess.',
      ),
    );
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    if (name == 'abs' && node.argumentList.arguments.isEmpty) {
      final Expression? target = node.target;
      if (target != null && _sources.any(target, _isDifference)) {
        _distance(node);
      }
    }
    // `DateTime.now().isAfter(_deadline)`：DateTime 的比较方法，一边是截止时刻、另一边
    // 是时钟读数，与关系运算同一条判据。
    final Expression? target = node.target;
    if ((name == 'isAfter' || name == 'isBefore' || name == 'compareTo') &&
        target != null &&
        _isCoreType(target.staticType, 'DateTime') &&
        node.argumentList.arguments.length == 1) {
      final Expression other =
          node.argumentList.arguments.single.argumentExpression;
      if ((_sources.isDeadline(target) && _sources.readsClock(other)) ||
          (_sources.isDeadline(other) && _sources.readsClock(target))) {
        _deadline(node);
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
    // `Timer(const Duration(...), () => _pendingTarget = null)` /
    // `Future.delayed(_kGrace, () { _landedMs = null; })`：以常量时长计时、到点改写
    // 记下的数（int / double / Duration / DateTime）——按时间给记下的目标定寿命。
    final List<Argument> args = node.argumentList.arguments;
    if (_isAsyncType(owner, 'Timer') &&
        node.constructorName.name == null &&
        args.length == 2) {
      _timedWrite(node, args[0].argumentExpression, args[1].argumentExpression);
    } else if (_isAsyncType(owner, 'Future') &&
        node.constructorName.name?.name == 'delayed' &&
        args.length == 2) {
      _timedWrite(node, args[0].argumentExpression, args[1].argumentExpression);
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitAwaitExpression(AwaitExpression node) {
    // `await Future.delayed(const Duration(...)); _pendingTarget = null;`：同一段代码里
    // 等常量时长之后改写记下的数，与回调写法同一条判据。
    final Expression awaited = _unwrap(node.expression);
    if (awaited is InstanceCreationExpression &&
        _isAsyncType(
          awaited.constructorName.element?.enclosingElement,
          'Future',
        ) &&
        awaited.constructorName.name?.name == 'delayed' &&
        awaited.argumentList.arguments.length == 1 &&
        _isConstant(
          awaited.argumentList.arguments.single.argumentExpression,
          nonTrivial: true,
        )) {
      AstNode? statement = node.parent;
      while (statement != null && statement is! Statement) {
        statement = statement.parent;
      }
      final AstNode? block = statement?.parent;
      if (statement is Statement && block is Block) {
        final _StoredNumberWrites writes = _StoredNumberWrites();
        bool after = false;
        for (final Statement s in block.statements) {
          if (after) s.accept(writes);
          if (identical(s, statement)) after = true;
        }
        if (writes.found) _timedLifetime(node);
      }
    }
    super.visitAwaitExpression(node);
  }

  void _timedWrite(AstNode node, Expression duration, Expression callback) {
    if (!_isConstant(duration, nonTrivial: true)) return;
    final Expression cb = _unwrap(callback);
    if (cb is! FunctionExpression) return;
    final _StoredNumberWrites writes = _StoredNumberWrites();
    cb.body.accept(writes);
    if (writes.found) _timedLifetime(node);
  }

  void _timedLifetime(AstNode node) {
    sites.add(
      RuleSite(
        node,
        SeekLandingGuess.timedLifetime,
        'rewriting a remembered number after a constant delay is a '
        'time-lifetime guess.',
      ),
    );
  }

  static bool _isAsyncType(Element? owner, String name) =>
      owner is InterfaceElement &&
      owner.name == name &&
      owner.library.uri.toString() == 'dart:async';

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    // `a > b ? a - b : b - a`：两支（按值来源展开）是同一对 int 互换次序的差。
    bool swapped(Expression t, Expression f) =>
        t is BinaryExpression &&
        f is BinaryExpression &&
        t.operator.type == TokenType.MINUS &&
        f.operator.type == TokenType.MINUS &&
        _isInt(t) &&
        _isInt(f) &&
        _sameRead(t.leftOperand, f.rightOperand) &&
        _sameRead(t.rightOperand, f.leftOperand);
    final List<Expression> thens = _sources.of(node.thenExpression);
    final List<Expression> elses = _sources.of(node.elseExpression);
    if (thens.any(
      (Expression t) => elses.any((Expression f) => swapped(t, f)),
    )) {
      _distance(node);
    }
    super.visitConditionalExpression(node);
  }

  /// [e] 是两个量的差：int 相减、Duration 相减，或 Duration 差取 `in*`
  /// （`(position - pending).inMilliseconds`）。
  bool _isDifference(Expression e) {
    final Expression x = _unwrap(e);
    if (x is BinaryExpression && x.operator.type == TokenType.MINUS) {
      return _isInt(x) || _isCoreType(x.staticType, 'Duration');
    }
    if (x is PropertyAccess && x.propertyName.name.startsWith('in')) {
      return _sources.any(
        x.target!,
        (Expression inner) =>
            inner is BinaryExpression &&
            inner.operator.type == TokenType.MINUS &&
            _isCoreType(inner.staticType, 'Duration'),
      );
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

/// 改写跨帧存活的数（int / double / num / `Duration` / `DateTime`，可空也算）：`=`、
/// 复合赋值、`++` / `--`。
class _StoredNumberWrites extends RecursiveAstVisitor<void> {
  bool found = false;

  void _write(Element? element) {
    final PropertyInducingElement? v = _storedVariable(element);
    if (v == null) return;
    final DartType type = v.type;
    if (type.isDartCoreInt ||
        type.isDartCoreDouble ||
        type.isDartCoreNum ||
        _isCoreType(type, 'Duration') ||
        _isCoreType(type, 'DateTime')) {
      found = true;
    }
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    _write(node.writeElement);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    _write(node.writeElement);
    super.visitPostfixExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    _write(node.writeElement);
    super.visitPrefixExpression(node);
  }
}
