import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../flow/value_flow.dart';
import '../ledger/seek_landing_guess.dart';
import '../ledger/seek_target_unwrap.dart';
import '../ratchet.dart';

/// 「seek 落地了没有」只听播放后端的事件（架构重构 H4，`SeekTracker`）。
///
/// **不变式**：作用域里，「这次 seek 到没到」不能从**跨帧记下的状态**推出来——不能有
/// 跨帧存活的数按常量步进去计寿命，也不能拿「位置 / 时间与记下的目标的差」或「记下的
/// 目标 ± 余量」去和别的量比。
///
/// 墙钟时刻（`*SinceEpoch` 毫秒、服务器的 `lastUpdate`）一律按 `DateTime` 比
/// （`a.isBefore(b.subtract(kSkew))`），不写成 int 毫秒相减再和余量比：int 时间戳与
/// 播放位置同为 `int`，「记下的时刻 ± 时钟偏差」在结构上就是「记下的目标 ± 余量」，
/// 规则分不开（[SeekLandingGuess.toleranceWindow] 会报）；`DateTime` 的比较不是
/// 关系运算，类型本身就说明了它是时刻。
///
/// 原先五套落地猜测（BUG-179 / 378 / 796 / 1288 / 2731 / 3313 / 3488 / 3561 /
/// 4906 / 5630）都是同一个形状：记下目标，再按**拍数倒计时 / 时间寿命 / 位置离目标
/// 多近**去猜。规则认这几种机制的结构（按解析出的元素与静态类型），不认名字、也不认
/// 写法。所有判据都作用在表达式的**值来源**上（[_ValueSources]，底下是各规则共用的
/// 局部值流 [LibraryValueFlow]）：局部变量按它得到过的每一个值（初始化、每次 `=`
/// 赋值、pattern 绑定，含在闭包里写的）展开，私有函数的形参按本库调用点的实参展开；
/// 本对象 / 全局的字段与顶层变量保留读本身，再按它在**整个库**（含各 part）里得到过
/// 的每个值展开；条件 / switch 表达式展开成各支，`dart:math` 的 `max` / `min` 与
/// `num.clamp` 展开成参与比较的那几个量。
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
/// - [SeekLandingGuess.trackerTargetArithmetic]：拿在途 seek 的目标做 `==` / `!=`。
///   目标是 fushi_core 的 `SeekTargetMs`（`SeekRequest.targetMs`、有声书
///   `AudioSeekInFlight.target`），不是 `int`：算术、关系比较、`compareTo`、包进
///   `Duration` 在编译期就写不出来，这里不追任何写法；`==` 来自 `Object`、类型挡
///   不住，单独认（按操作数的静态类型）。取目标本身的数只经
///   `SeekTargetMs.issuedPosition`，每一处读由同库的 [SeekTargetUnwrapRule]
///   （`fushi_seek_target_unwrap`，作用域是挂了插件的全部包）登记；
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
/// 流动——目标以形参传进**公开**纯函数（`reached(posMs, targetMs, {tol = k})`，
/// 调用点可能在别的库）、`bool landed(int a, int b) => near(a, b)` 里 `near` 的实现
/// 在别的库——以及经集合元素流动（[LibraryValueFlow] 的边界），规则只看到调用点；字段在**别的库**里被写（值来源只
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
    final _Collector collector = _Collector(
      _ValueSources(
        LibraryValueFlow.of(<CompilationUnit>[
          for (final RuleContextUnit u in context.allUnits) u.unit,
        ]),
      ),
    );
    unit.accept(collector);
    return collector.finish();
  }

  static bool isTrackerType(Element? element, String name) =>
      element is InterfaceElement &&
      element.name == name &&
      element.library.uri.path.endsWith(_trackerLibrary);
}

bool _isInt(Expression e) => e.staticType?.isDartCoreInt ?? false;

/// 编译期常量的数值部分（int 字面量、const 变量 / 字段、`const Duration(...)`、取负，
/// 以及常量 `Duration` 的读数 `kSettle.inMilliseconds`——同一个值写成字面量还是写成
/// 常量时长的读数，判定一样，BUG-5794）。
/// [nonTrivial] 时排除字面量 0 / 1 与 `Duration.zero`（`length - 1`、`> 0`、
/// `relative < 0 ? 0 : …` 这类下标 / 计数 / 夹取的符号判断）。
bool _isConstant(Expression e, {bool nonTrivial = false}) {
  final Expression x = unwrapValue(e);
  final Expression? reading = _durationReadingReceiver(x);
  if (reading != null) return _isConstant(reading, nonTrivial: nonTrivial);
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

/// [x] 是 `Duration` 的整数读数（`inMilliseconds` / `inSeconds` …）时返回接收者。
Expression? _durationReadingReceiver(Expression x) {
  final (Expression? receiver, Element? property) = switch (x) {
    PropertyAccess() => (x.realTarget, x.propertyName.element),
    PrefixedIdentifier() => (x.prefix, x.identifier.element),
    _ => (null, null),
  };
  if (receiver == null || property is! PropertyAccessorElement) return null;
  final Element? owner = property.enclosingElement;
  final String name = property.name ?? '';
  return owner is InterfaceElement &&
          owner.name == 'Duration' &&
          owner.library.isDartCore &&
          name.startsWith('in')
      ? receiver
      : null;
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
  final Expression x = unwrapValue(e);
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
  final Expression x = unwrapValue(e);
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

/// 表达式的值来源：去括号；局部变量换成它得到过的每个值；本对象 / 全局的跨帧变量
/// 保留读本身，再加上它在本库里得到过的每个值（字段在写的时候就加了余量、在别的方法
/// 里比，与写在一处同样认）；条件表达式换成两支；`dart:math` 的 `max` / `min` 换成
/// 参数；`num.clamp` 换成接收者。递归展开，每个变量只展开一次（自引用的赋值不会
/// 转圈）。
class _ValueSources {
  _ValueSources(this._flow);

  final LibraryValueFlow _flow;

  /// [e] 读了时钟：某个值来源是 `DateTime.now()`、`DateTime` 的 `*SinceEpoch`、
  /// `Stopwatch.elapsed*`、在时钟读数上 `add` / `subtract` 出来的 `DateTime`，或调用 /
  /// 读取本库里声明的、返回值读了时钟的函数 / 方法 / getter
  /// （`_nowMs() => DateTime.now().millisecondsSinceEpoch`）。
  bool readsClock(Expression e) => _readsClock(e, <Element>{});

  bool _readsClock(Expression e, Set<Element> seen) =>
      _of(e, seen).any((Expression s) {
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
            _isCoreType(s.realTarget?.staticType, 'DateTime')) {
          return _readsClock(s.realTarget!, seen);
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
        final List<Expression>? body = element == null
            ? null
            : _flow.returns[element.baseElement];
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
        _isCoreType(s.realTarget?.staticType, 'DateTime') &&
        s.argumentList.arguments.length == 1) {
      return readsClock(s.realTarget!) &&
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
  List<Expression> _of(Expression e, Set<Element> seen) => <Expression>[
    for (final FlowSource source in _flow.sources(
      e,
      stored: StoredExpansion.selfWrites,
      transparent: _comparedParts,
      seen: seen,
    ))
      source.at,
  ];

  /// 值就是其中某个参与比较的量的调用：`dart:math` 的 `max` / `min` 换成参数，
  /// `num.clamp` 换成接收者。
  static Iterable<Expression>? _comparedParts(Expression x) {
    if (x is! MethodInvocation) return null;
    final Element? callee = x.methodName.element;
    final String name = x.methodName.name;
    if ((name == 'max' || name == 'min') &&
        callee is TopLevelFunctionElement &&
        callee.library.uri.toString() == 'dart:math') {
      return <Expression>[
        for (final Argument a in x.argumentList.arguments) a.argumentExpression,
      ];
    }
    final Expression? target = x.realTarget;
    if (name == 'clamp' &&
        target != null &&
        (target.staticType?.isDartCoreInt == true ||
            target.staticType?.isDartCoreNum == true ||
            target.staticType?.isDartCoreDouble == true)) {
      return <Expression>[target];
    }
    return null;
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
          PropertyAccess() => s.realTarget,
          _ => null,
        };
        if (receiver == null ||
            receiver is ThisExpression ||
            receiver is SuperExpression) {
          return readStored(s) != null;
        }
        final Element? receiverElement = receiver is Identifier
            ? receiver.element
            : null;
        if (receiverElement is InterfaceElement ||
            receiverElement is PrefixElement) {
          return readStored(s) != null;
        }
        // 从记下的对象上取的属性本身也得是状态（字段 / 可赋值属性 / 记录字段）：
        // `_controller.positionMs` 这种 getter 是现读的实时值，不是记下的目标。
        final bool stateProperty =
            readStored(s) != null || receiver.staticType is RecordType;
        return stateProperty && _remembered(receiver, seen);
      });
}

class _Collector extends CodeVisitor {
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
      _step(
        node,
        op,
        node.writeElement,
        node.writeType,
        step: node.rightHandSide,
      );
    } else if (op == TokenType.EQ) {
      // `x = x - k` / `x = x + k`，含经局部变量 / 条件 / max / min / clamp 流过来的
      // （`x = x > 0 ? x - 1 : 0`）：右边的某个值来源是以被写变量本身为一侧的加减。
      final PropertyInducingElement? written = storedVariable(
        node.writeElement,
      );
      if (written != null) {
        for (final Expression rhs in _sources.of(node.rightHandSide)) {
          if (rhs is! BinaryExpression ||
              (rhs.operator.type != TokenType.MINUS &&
                  rhs.operator.type != TokenType.PLUS)) {
            continue;
          }
          final Expression? step =
              identical(readStored(rhs.leftOperand), written)
              ? rhs.rightOperand
              : rhs.operator.type == TokenType.PLUS &&
                    identical(readStored(rhs.rightOperand), written)
              ? rhs.leftOperand
              : null;
          if (step != null) {
            _step(
              node,
              rhs.operator.type == TokenType.MINUS
                  ? TokenType.MINUS_EQ
                  : TokenType.PLUS_EQ,
              node.writeElement,
              node.writeType,
              step: step,
            );
            break;
          }
        }
      }
    }
    super.visitAssignmentExpression(node);
  }

  /// [step] 是 `+=` / `-=` / `x = x ± step` 的步长；`++` / `--` 为 null（步长 1）。
  void _step(
    AstNode node,
    TokenType op,
    Element? target,
    DartType? type, {
    Expression? step,
  }) {
    if (type == null || !type.isDartCoreInt) return;
    final PropertyInducingElement? variable = storedVariable(target);
    if (variable == null) return;
    if (op == TokenType.MINUS_MINUS || op == TokenType.MINUS_EQ) {
      sites.add(
        RuleSite(
          node,
          SeekLandingGuess.fieldCountdown,
          'a stored int counting down across ticks is a lifetime guess.',
        ),
      );
    } else if ((op == TokenType.PLUS_PLUS || op == TokenType.PLUS_EQ) &&
        (step == null || !_isMeasuredDelta(step))) {
      (_increments[variable] ??= <AstNode>[]).add(node);
    }
  }

  /// 往上数的步长是「两个非时钟的实测量相减」（`_playedMs += pos - last`：累计后端
  /// 回报的实测位置差，到定值才下结论）：这是实测进度、不是按拍数猜寿命，不算
  /// （BUG-5794 拍板只排除这一种）。判据是黑名单：步长的**每个**值来源都是两侧都
  /// 不读时钟、都不是常量的减法才排除；其余一律算拍数——常量（`+= 1`、`+= _kStep`）、
  /// 非常量的局部变量 / 字段 / 参数（`+= k`、`+= _step`、`+= frames`）、经过的时间
  /// （`+= now - last`、`+= sw.elapsedMilliseconds`）。
  bool _isMeasuredDelta(Expression step) {
    final List<Expression> sources = _sources.of(step);
    return sources.isNotEmpty &&
        sources.every(
          (Expression s) =>
              s is BinaryExpression &&
              s.operator.type == TokenType.MINUS &&
              !_isConstant(s.leftOperand) &&
              !_isConstant(s.rightOperand) &&
              !_sources.readsClock(s.leftOperand) &&
              !_sources.readsClock(s.rightOperand) &&
              !_isElapsed(s),
        );
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    final TokenType op = node.operator.type;
    if (_isRelational(op)) _relational(node);
    if ((op == TokenType.EQ_EQ || op == TokenType.BANG_EQ) &&
        (isSeekTargetType(node.leftOperand.staticType) ||
            isSeekTargetType(node.rightOperand.staticType))) {
      sites.add(
        RuleSite(
          node,
          SeekLandingGuess.trackerTargetArithmetic,
          'a seek target is for issuing the seek, not for judging whether '
          'it landed.',
        ),
      );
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
      final PropertyInducingElement? stored = readStored(a);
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
    final Expression x = unwrapValue(e);
    // 属性读：按解析出的 getter 所属的 dart:core 类认（不靠接收者的静态类型——
    // `_sw.elapsed` 这种前缀标识符的前缀不一定带类型）。
    final (Expression? target, Element? property) = switch (x) {
      PropertyAccess() => (x.realTarget, x.propertyName.element),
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
        _isCoreType(x.realTarget?.staticType, 'DateTime')) {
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
      final Expression? target = node.realTarget;
      if (target != null && _sources.any(target, _isDifference)) {
        _distance(node);
      }
    }
    // `DateTime.now().isAfter(_deadline)`：DateTime 的比较方法，一边是截止时刻、另一边
    // 是时钟读数，与关系运算同一条判据。
    final Expression? target = node.realTarget;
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
    final Expression awaited = unwrapValue(node.expression);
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
    final Expression cb = unwrapValue(callback);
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
    final Expression x = unwrapValue(e);
    if (x is BinaryExpression && x.operator.type == TokenType.MINUS) {
      return _isInt(x) || _isCoreType(x.staticType, 'Duration');
    }
    if (x is PropertyAccess && x.propertyName.name.startsWith('in')) {
      return _sources.any(
        x.realTarget,
        (Expression inner) =>
            inner is BinaryExpression &&
            inner.operator.type == TokenType.MINUS &&
            _isCoreType(inner.staticType, 'Duration'),
      );
    }
    return false;
  }

  static bool _sameRead(Expression a, Expression b) {
    final Expression x = unwrapValue(a);
    final Expression y = unwrapValue(b);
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
class _StoredNumberWrites extends CodeVisitor {
  bool found = false;

  void _write(Element? element) {
    final PropertyInducingElement? v = storedVariable(element);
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

/// fushi_core 里在途 seek 目标的值类型所在的库。
const String _seekTargetLibrary =
    'package:fushi_core/src/utils/seek_target.dart';

/// [type] 是 fushi_core 的 `SeekTargetMs`（可空也算）。
bool isSeekTargetType(DartType? type) =>
    type is InterfaceType && _isSeekTargetClass(type.element);

bool _isSeekTargetClass(Element? element) =>
    element is InterfaceElement &&
    element.name == 'SeekTargetMs' &&
    element.library.uri.toString() == _seekTargetLibrary;

/// 在途 seek 目标的取数出口只经登记（架构重构 H4）。
///
/// **不变式**：在途 seek 的目标是 fushi_core 的 `SeekTargetMs`，不是 `int`——不能和
/// 位置做算术 / 比较，这一半由类型在编译期保证（`seek_target_type_test.dart` 断言那些
/// 写法编不过），规则不追任何写法。类型表达不了的有两件，都按解析出的元素认、不按写法：
///
/// 1. 谁能读唯一的取数出口 `SeekTargetMs.issuedPosition`：Dart 没有按调用方限制
///    getter 的手段。每一处读（属性读、撕下、pattern 解构
///    `SeekTargetMs(:final issuedPosition)`）记成 [SeekTargetUnwrap.issuedPositionRead]，
///    按文件登记在账上（棘轮：只减不增）。
/// 2. `SeekTracker` 的最佳已知位置出口（`reconcile` / `peek` / `bestKnownPosition`）
///    在途时报的**就是目标本身**，返回普通 `int`（它是全应用的播放位置：字幕活动集、
///    播放条、落库、A-B 端点都按它算，换成别的类型也得在这些地方取回 `int`，洞照样在）。
///    所以「最佳已知位置 vs 同一播放器的实时位置」（`live >= tracker.peek() - 300`、
///    `(live - tracker.bestKnownPosition()).abs() < k`、`peek() == live`）在编译期写得
///    出来。本规则在**同一个库里**认这个形状，记成
///    [SeekTargetUnwrap.bestKnownVsLive]：关系比较、`==` / `!=`、相减或 `compareTo` 的
///    一侧的某个值来源是最佳已知出口的调用（经局部变量、私有函数形参、本库字段 / getter /
///    私有函数的返回值、算术、`Duration` 包装与换算流过来的都算），另一侧的某个值来源
///    读的是**实时位置**——本库里某个 `SeekTracker` 构造时绑定的 `livePositionMs` 返回
///    的那个读（按属性元素链认：`_player.positionMs`、`player.state.position
///    .inMilliseconds`、隐式 `this` 的 `positionMs`），或喂给 `reconcile` 的那个位置流
///    值。
///
/// 塞哨兵换回在途目标也按元素认，同记 [SeekTargetUnwrap.issuedPositionRead]：
/// - `reconcile` 是位置流的入口，在途时不看实参、直接报目标：实参的某个值来源是编译期
///   常量（`reconcile(-1)`、经局部变量 / 条件流过来的常量），或把它撕下来（之后传什么
///   看不到）；
/// - `peek` / `bestKnownPosition` 的实时位置来自构造时绑定的 `livePositionMs`：它返回
///   的某个值来源是常量或 `null`（`SeekTracker<int?>(livePositionMs: () => null)` 之后
///   `bestKnownPosition()` 非空就是目标、`livePositionMs: () => -1` 之后
///   `peek() != -1` 同理），或绑的不是函数字面量 / 本库函数（看不到返回什么）。
///
/// **边界**：最佳已知位置经**公开** getter 出了本库（`VideoPlayerController
/// .resumePositionMs` / `subtitleClockMs`，与实时的 `positionMs` 同在一个公开类型上），
/// 在别的库里拿两者相比，本规则看不到——值流只求本库，别的库里认不出哪个 `int` getter
/// 背后是最佳已知出口。漫画有声驱动不再公开播放器端口（实时位置留在库内）、有声书协调器
/// 只公开 `effectivePosition` 一个读口（实时位置是私有的播放事实），这两处没有可比的
/// 一对；视频控制器两者都得公开（播放页要实时位置画进度、要最佳已知位置做相对 seek 的
/// 基准），这是本规则够不着、由行为测试（`seek_tracker_test.dart`、
/// `skip_to_cue_transient_seek_test.dart`）守住的剩余部分。另：哨兵经与实时读混算后
/// 再变成常量（`reconcile(live * 0 - 1)`）不认。
///
/// 作用域是挂了插件的全部包（看得到 `SeekTargetMs` 的包都挂了），声明它的
/// fushi_core 库自己不算。经 `dynamic` 的读（`(t as dynamic).issuedPosition`）解析不出
/// 元素、认不到，与别的规则同一个边界。
class SeekTargetUnwrapRule extends RatchetedRule {
  SeekTargetUnwrapRule()
    : super(SeekTargetUnwrap.ledger, description: '在途 seek 目标的取数只经登记');

  static const String ruleName = SeekTargetUnwrap.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Reads the in-flight seek target ({0}): {1}',
    correctionMessage:
        'Use SeekTracker.reconcile (with a position-stream value) / peek / '
        'bestKnownPosition for the best known position, and never compare it '
        'with the live position; whether a seek landed comes from the backend. '
        'If this only reports / issues the target, register it in '
        'packages/fushi_lints/lib/src/ledger/seek_target_unwrap.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} site(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/seek_target_unwrap.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    if (unit.declaredFragment?.source.uri.toString() == _seekTargetLibrary) {
      return const <RuleSite>[];
    }
    final List<CompilationUnit> units = <CompilationUnit>[
      for (final RuleContextUnit u in context.allUnits) u.unit,
    ];
    final _ValueSources sources = _ValueSources(LibraryValueFlow.of(units));
    // 实时位置的读按整个库（含各 part）收：tracker 在一个 part 里构造、在另一个里比。
    final _LiveReads live = _LiveReads(sources);
    for (final CompilationUnit u in units) {
      u.accept(live);
    }
    final _IssuedPositionReads reads = _IssuedPositionReads(
      sources,
      live.keys,
      live.exits,
    );
    unit.accept(reads);
    return reads.sites;
  }
}

/// [element] 是 `SeekTracker` 的某个成员。
bool _isTrackerMember(Element? element, Set<String> names) {
  final Element? base = element?.baseElement;
  return base is ExecutableElement &&
      names.contains(base.name) &&
      SeekLandingGuessRule.isTrackerType(base.enclosingElement, 'SeekTracker');
}

/// 最佳已知位置出口：在途时报目标，否则报位置。
const Set<String> _bestKnownExits = <String>{
  'reconcile',
  'peek',
  'bestKnownPosition',
};

/// 一个读的键：属性元素链（由外向内，`_player.state.position` 为
/// `[position, state, _player]`），根是局部变量 / 形参时按它的值来源换成来源的键
/// （`final p = _player; p.positionMs` 与 `_player.positionMs` 同键），隐式 / 显式
/// `this` 上的读不含根（`positionMs` 为 `[positionMs]`）。根认不出（调用结果之类）时
/// 不出键。
List<List<Element>> _readKeys(_ValueSources sources, Expression e) =>
    _keysOf(sources, e, <Element>[], <Element>{});

List<List<Element>> _keysOf(
  _ValueSources sources,
  Expression e,
  List<Element> outer,
  Set<Element> seen,
) {
  final List<Element> chain = <Element>[...outer];
  Expression x = unwrapValue(e);
  while (true) {
    switch (x) {
      case PropertyAccess():
        final Element? p = x.propertyName.element?.baseElement;
        if (p == null) return const <List<Element>>[];
        chain.add(p);
        final Expression target = unwrapValue(x.realTarget);
        if (target is ThisExpression) return <List<Element>>[chain];
        x = target;
      case PrefixedIdentifier():
        final Element? p = x.identifier.element?.baseElement;
        if (p == null) return const <List<Element>>[];
        chain.add(p);
        x = x.prefix;
      case SimpleIdentifier():
        final Element? root = x.element?.baseElement;
        if (root == null) return const <List<Element>>[];
        if (root is InterfaceElement || root is PrefixElement) {
          return <List<Element>>[chain];
        }
        if ((root is LocalVariableElement || root is FormalParameterElement) &&
            seen.add(root)) {
          final List<Expression> values = sources.of(x);
          final bool opaque =
              values.length == 1 &&
              values.single is SimpleIdentifier &&
              (values.single as SimpleIdentifier).element?.baseElement == root;
          if (!opaque) {
            return <List<Element>>[
              for (final Expression v in values)
                ..._keysOf(sources, v, chain, seen),
            ];
          }
        }
        return <List<Element>>[
          <Element>[...chain, root],
        ];
      default:
        return const <List<Element>>[];
    }
  }
}

bool _sameKey(List<Element> a, List<Element> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (!identical(a[i], b[i])) return false;
  }
  return true;
}

/// [s] 本身就是在途目标或最佳已知位置：`SeekTracker` 的最佳已知出口调用，或
/// `SeekTargetMs.issuedPosition` 的读（本库里返回它的 getter / 函数经 [_derived] 的
/// 返回值展开认出——有声书协调器的 `effectivePosition` 就是这样一个出口）。
bool _isTargetLeaf(Expression s) {
  if (s is MethodInvocation) {
    return _isTrackerMember(s.methodName.element, _bestKnownExits);
  }
  final Element? property = switch (s) {
    PropertyAccess() => s.propertyName.element,
    PrefixedIdentifier() => s.identifier.element,
    _ => null,
  };
  return _IssuedPositionReads._isIssuedPosition(property);
}

/// [e] 的某个值来源满足 [leaf]，或由满足它的值算出来：算术的任一操作数、数 /
/// `Duration` / 记录上的方法与属性（`.abs()`、`.inMilliseconds`、`.positionMs`）
/// 的接收者、`Duration(...)` 的实参，以及本库里 getter / 函数 / 方法的返回值。
///
/// [opaque] 里的可调用体不按返回值展开（本库的「在途报目标、否则报位置」出口：它
/// 两支都有，按实时位置看它会把目标那一支也算进来）。
bool _derived(
  _ValueSources sources,
  Expression e,
  Set<Element> seen,
  bool Function(Expression) leaf, {
  Set<Element> opaque = const <Element>{},
}) => sources._of(e, seen).any((Expression s) {
  if (leaf(s)) return true;
  switch (s) {
    case BinaryExpression() when _arithmetic.contains(s.operator.type):
      return _derived(sources, s.leftOperand, seen, leaf, opaque: opaque) ||
          _derived(sources, s.rightOperand, seen, leaf, opaque: opaque);
    case PrefixExpression():
      return _derived(sources, s.operand, seen, leaf, opaque: opaque);
    case InstanceCreationExpression()
        when _isCoreType(s.staticType, 'Duration'):
      return s.argumentList.arguments.any(
        (Argument a) =>
            _derived(sources, a.argumentExpression, seen, leaf, opaque: opaque),
      );
    default:
      break;
  }
  final Expression? receiver = switch (s) {
    MethodInvocation() => s.realTarget,
    PropertyAccess() => s.realTarget,
    PrefixedIdentifier() => s.prefix,
    _ => null,
  };
  if (receiver != null &&
      _isValueCarrier(receiver.staticType) &&
      _derived(sources, receiver, seen, leaf, opaque: opaque)) {
    return true;
  }
  final Element? callee = switch (s) {
    MethodInvocation() => s.methodName.element,
    PropertyAccess() => s.propertyName.element,
    PrefixedIdentifier() => s.identifier.element,
    SimpleIdentifier() => s.element,
    _ => null,
  };
  final Element? base = callee?.baseElement;
  final List<Expression>? body = base == null || opaque.contains(base)
      ? null
      : sources._flow.returns[base];
  if (body == null || !seen.add(base!)) return false;
  return body.any(
    (Expression r) => _derived(sources, r, seen, leaf, opaque: opaque),
  );
});

const Set<TokenType> _arithmetic = <TokenType>{
  TokenType.PLUS,
  TokenType.MINUS,
  TokenType.STAR,
  TokenType.SLASH,
  TokenType.TILDE_SLASH,
  TokenType.PERCENT,
};

/// 值从接收者算出来的类型：数、`Duration`、记录（`(fileIndex:, positionMs:)`）。
bool _isValueCarrier(DartType? type) =>
    type != null &&
    (type.isDartCoreInt ||
        type.isDartCoreDouble ||
        type.isDartCoreNum ||
        _isCoreType(type, 'Duration') ||
        type is RecordType);

/// 本库里的实时位置读（各按值来源展开到叶子）：每个 `SeekTracker(livePositionMs: ...)`
/// 绑定的返回值、每次 `reconcile(<位置>)` 的实参，以及本库里「在途报目标、否则报位置」
/// 的出口（某个返回值来源是在途目标，[_isTargetLeaf]）的其余返回值——有声书协调器
/// `effectivePosition` 的 `(fileIndex: _facts.fileIndex, positionMs: _facts.positionMs)`。
class _LiveReads extends CodeVisitor {
  _LiveReads(this._sources) {
    for (final MapEntry<Element, List<Expression>> entry
        in _sources._flow.returns.entries) {
      final List<Expression> values = <Expression>[
        for (final Expression r in entry.value) ..._sources.of(r),
      ];
      final List<bool> target = <bool>[
        for (final Expression v in values)
          _derived(_sources, v, <Element>{}, _isTargetLeaf),
      ];
      if (!target.contains(true) || !target.contains(false)) continue;
      exits.add(entry.key);
      for (int i = 0; i < values.length; i++) {
        if (!target[i]) _add(values[i]);
      }
    }
  }

  final _ValueSources _sources;
  final List<List<Element>> keys = <List<Element>>[];

  /// 本库里「在途报目标、否则报位置」的出口（返回值两支都有）。
  final Set<Element> exits = <Element>{};

  void _add(Expression e) {
    for (final Expression s in _sources.of(e)) {
      final Expression x = unwrapValue(s);
      if (x is RecordLiteral) {
        // 出口报的是记录（文件下标 + 文件内毫秒）：各字段分别是实时读。
        for (final RecordLiteralField field in x.fields) {
          _add(field.fieldExpression);
        }
        continue;
      }
      for (final List<Element> key in _readKeys(_sources, x)) {
        if (!keys.any((List<Element> k) => _sameKey(k, key))) keys.add(key);
      }
    }
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final List<Expression>? returns = _liveBindingReturns(node, _sources._flow);
    returns?.forEach(_add);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final List<Argument> args = node.argumentList.arguments;
    if (_isTrackerMember(node.methodName.element, const <String>{
          'reconcile',
        }) &&
        args.length == 1) {
      _add(args.single.argumentExpression);
    }
    super.visitMethodInvocation(node);
  }
}

/// [node] 是 `SeekTracker(livePositionMs: f)` 时 `f` 的值表达式；不是 tracker 构造时
/// 为 null。
Expression? _liveBinding(InstanceCreationExpression node) {
  final ConstructorElement? ctor = node.constructorName.element;
  if (!SeekLandingGuessRule.isTrackerType(
    ctor?.enclosingElement,
    'SeekTracker',
  )) {
    return null;
  }
  for (final Argument a in node.argumentList.arguments) {
    if (a is NamedArgument && a.name.lexeme == 'livePositionMs') {
      return a.argumentExpression;
    }
  }
  return null;
}

/// `livePositionMs` 绑定返回的表达式：函数字面量的返回值，或本库函数 / 方法的 tear-off
/// 的返回值。看不到（绑的是变量、别的库的函数）时为空列表；不是 tracker 构造时为 null。
List<Expression>? _liveBindingReturns(
  InstanceCreationExpression node,
  LibraryValueFlow flow,
) {
  final Expression? binding = _liveBinding(node);
  if (binding == null) return null;
  final Expression f = unwrapValue(binding);
  if (f is FunctionExpression) return returnedExpressions(f.body);
  final Element? torn = switch (f) {
    SimpleIdentifier() => f.element,
    PrefixedIdentifier() => f.identifier.element,
    PropertyAccess() => f.propertyName.element,
    _ => null,
  };
  if (torn is ExecutableElement) {
    return flow.returns[torn.baseElement] ?? const <Expression>[];
  }
  return const <Expression>[];
}

class _IssuedPositionReads extends CodeVisitor {
  _IssuedPositionReads(this._sources, this._liveKeys, this._exits);

  final _ValueSources _sources;
  final List<List<Element>> _liveKeys;
  final Set<Element> _exits;
  final List<RuleSite> sites = <RuleSite>[];

  static bool _isIssuedPosition(Element? element) =>
      element is PropertyAccessorElement &&
      element.name == 'issuedPosition' &&
      _isSeekTargetClass(element.enclosingElement);

  void _add(AstNode node) => sites.add(
    RuleSite(
      node,
      SeekTargetUnwrap.issuedPositionRead,
      'the in-flight seek target is read as plain numbers.',
    ),
  );

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (_isIssuedPosition(node.element)) _add(node);
    // 撕下 `tracker.reconcile`：之后传什么实参看不到，按一次取数记。
    final AstNode? parent = node.parent;
    if (_isTrackerMember(node.element, const <String>{'reconcile'}) &&
        !(parent is MethodInvocation && identical(parent.methodName, node))) {
      _addSentinel(node);
    }
    super.visitSimpleIdentifier(node);
  }

  /// `SeekTracker.reconcile(<常量>)`：在途时它不看实参、直接报目标，传哨兵（含经局部
  /// 变量 / 条件流过来的常量）就是绕开类型读目标。`compareTo` 的一侧是最佳已知位置、
  /// 另一侧是实时位置：见 [_bestKnownVsLive]。
  @override
  void visitMethodInvocation(MethodInvocation node) {
    final List<Argument> args = node.argumentList.arguments;
    if (_isTrackerMember(node.methodName.element, const <String>{
          'reconcile',
        }) &&
        args.length == 1 &&
        _isSentinel(args.single.argumentExpression)) {
      _addSentinel(node);
    }
    final Expression? receiver = node.realTarget;
    if (node.methodName.name == 'compareTo' &&
        receiver != null &&
        args.length == 1) {
      _bestKnownVsLive(node, receiver, args.single.argumentExpression);
    }
    super.visitMethodInvocation(node);
  }

  /// `SeekTracker(livePositionMs: ...)`：绑定返回的某个值来源是常量 / `null`，或看不到
  /// 它返回什么——之后 `peek` / `bestKnownPosition` 报出的非哨兵值就是在途目标。
  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final List<Expression>? returns = _liveBindingReturns(node, _sources._flow);
    if (returns != null && (returns.isEmpty || returns.any(_isSentinel))) {
      sites.add(
        RuleSite(
          _liveBinding(node)!,
          SeekTargetUnwrap.issuedPositionRead,
          'binding SeekTracker.livePositionMs to a sentinel (or to something '
          'whose value cannot be seen) turns peek / bestKnownPosition into a '
          'read of the in-flight seek target.',
        ),
      );
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    switch (node.operator.type) {
      case TokenType.LT ||
          TokenType.LT_EQ ||
          TokenType.GT ||
          TokenType.GT_EQ ||
          TokenType.EQ_EQ ||
          TokenType.BANG_EQ ||
          TokenType.MINUS:
        _bestKnownVsLive(node, node.leftOperand, node.rightOperand);
      default:
        break;
    }
    super.visitBinaryExpression(node);
  }

  /// 一侧是最佳已知位置、另一侧是同一播放器的实时位置：在途时就是「位置 vs 目标」。
  void _bestKnownVsLive(AstNode node, Expression a, Expression b) {
    if (_pure(a, b) || _pure(b, a)) {
      sites.add(
        RuleSite(
          node,
          SeekTargetUnwrap.bestKnownVsLive,
          'the best known position is the seek target while a seek is in '
          'flight; comparing it with the live position guesses whether the '
          'seek landed.',
        ),
      );
    }
  }

  /// [bestKnown] 只来自最佳已知位置、[live] 只来自实时位置。两侧都混着两种来源的
  /// （同一个形参既收调和后的位置又收实时位置，`posMs ~/ 1000 == _lastSavedSec` 的整秒
  /// 节流）是按位置记账，不是拿位置去对目标。
  bool _pure(Expression bestKnown, Expression live) =>
      _readsBestKnown(bestKnown) &&
      !_readsLive(bestKnown) &&
      _readsLive(live) &&
      !_readsBestKnown(live);

  /// [e] 的某个值来源是最佳已知位置：`SeekTracker` 的出口、`issuedPosition` 的读，
  /// 或本库里两支都有的出口（[_LiveReads.exits]）。
  bool _readsBestKnown(Expression e) =>
      _derived(_sources, e, <Element>{}, (Expression s) {
        if (_isTargetLeaf(s)) return true;
        final Element? callee = switch (s) {
          MethodInvocation() => s.methodName.element,
          PropertyAccess() => s.propertyName.element,
          PrefixedIdentifier() => s.identifier.element,
          SimpleIdentifier() => s.element,
          _ => null,
        };
        return callee != null && _exits.contains(callee.baseElement);
      }, opaque: _exits);

  /// [e] 的某个值来源读的是实时位置（[_LiveReads.keys]）。
  bool _readsLive(Expression e) => _derived(
    _sources,
    e,
    <Element>{},
    (Expression s) => _readKeys(_sources, s).any(
      (List<Element> key) =>
          _liveKeys.any((List<Element> k) => _sameKey(k, key)),
    ),
    opaque: _exits,
  );

  /// [arg] 可能是哨兵：某个值来源是常量或 `null`（直写、const、经局部变量 / 条件的一支），
  /// 字段 / 顶层变量的**声明初值**除外（`int _lastPos = 0;` 是「还没收到位置」，之后由
  /// 位置流改写）；但一个跨帧变量若除初值外也只被写成常量（从没收到过位置），照样是
  /// 哨兵。
  bool _isSentinel(Expression arg) {
    final List<Expression> sources = _sources.of(arg);
    if (sources.any(
      (Expression s) =>
          (_isConstant(s) || unwrapValue(s) is NullLiteral) &&
          !_isFieldInitial(s),
    )) {
      return true;
    }
    final List<Expression> values = <Expression>[
      for (final Expression s in sources)
        if (readStored(s) == null) s,
    ];
    return values.isNotEmpty && values.every(_isConstant);
  }

  /// [s] 是字段 / 顶层变量声明上的初值。
  static bool _isFieldInitial(Expression s) {
    AstNode node = s;
    AstNode? up = node.parent;
    while (up is ParenthesizedExpression) {
      node = up;
      up = node.parent;
    }
    final AstNode? parent = up;
    return parent is VariableDeclaration &&
        identical(parent.initializer, node) &&
        parent.declaredFragment?.element is PropertyInducingElement;
  }

  void _addSentinel(AstNode node) => sites.add(
    RuleSite(
      node,
      SeekTargetUnwrap.issuedPositionRead,
      'feeding SeekTracker.reconcile a sentinel instead of a position-stream '
      'value reads the in-flight seek target.',
    ),
  );

  @override
  void visitPatternField(PatternField node) {
    // `SeekTargetMs(:final issuedPosition)` / `SeekTargetMs(issuedPosition: final p)`：
    // 字段名是记号、不是标识符节点，按解析出的成员认。
    if (_isIssuedPosition(node.element)) _add(node);
    super.visitPatternField(node);
  }
}
