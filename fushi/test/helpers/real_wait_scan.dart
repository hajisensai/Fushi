/// 测试代码里「等异步结果」写法的语法树判据（纯 Dart，只 import analyzer）。
///
/// 规则与形态说明见 `test/build/real_async_wait_ratchet_guard_test.dart`；那份守卫用这里的
/// 判据扫 `fushi/test` 与 `packages/*/test`。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'ast_receiver.dart';

const Set<String> _realClockWaits = <String>{
  'runAsync',
  'delayed',
  'sleep',
  'pumpEventQueue',
};

const Set<String> _interactions = <String>{
  'tap',
  'tapAt',
  'longPress',
  'drag',
  'dragFrom',
  'fling',
  'flingFrom',
  'sendKeyEvent',
  'sendKeyDownEvent',
  'sendKeyUpEvent',
  'enterText',
  'sendCharacter',
};

/// [source] 里「轮数封顶的真实时钟等待」所在行（1 起算）。
List<int> roundCappedRealWaits(String source) {
  // 每条命中都要从本文件的真实等待调用起步。本地包装也必须有这个源头。
  // 仅排除缺少必要标识符的文件；注释、字符串等多算的候选仍由语法树裁决。
  if (!source.contains('Future') && !_realClockWaits.any(source.contains)) {
    return <int>[];
  }
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final Set<String> waitFunctions = <String>{
    for (final FunctionDeclaration f in _all<FunctionDeclaration>(unit))
      if (_hasDirectRealWait(f)) f.name.lexeme,
    for (final MethodDeclaration m in _all<MethodDeclaration>(unit))
      if (_hasDirectRealWait(m)) m.name.lexeme,
  };
  final _Finder finder = _Finder(waitFunctions);
  unit.accept(finder);
  final List<Statement> hits = <Statement>[...finder.found];
  // 同一种等待包进本地函数（`_settle(tester)` = 定长 `delayed + pump`）：调用语句后面紧跟
  // 正向断言，和直接写循环是一回事（BUG-6055）。
  final Set<String> fixedRoundFunctions = finder.fixedRoundFunctions;
  if (fixedRoundFunctions.isNotEmpty) {
    for (final ExpressionStatement s in _all<ExpressionStatement>(unit)) {
      final Expression raw = s.expression;
      final Expression e = raw is AwaitExpression ? raw.expression : raw;
      if (e is MethodInvocation &&
          isBareCall(e) &&
          fixedRoundFunctions.contains(e.methodName.name) &&
          _positiveExpectFollows(s)) {
        hits.add(s);
      }
    }
  }
  return <int>[
    for (final Statement s in hits)
      unit.lineInfo.getLocation(s.offset).lineNumber,
  ]..sort();
}

class _Finder extends RecursiveAstVisitor<void> {
  _Finder(this.waitFunctions);

  /// 同文件里含真实时钟等待的函数 / 方法名（循环体调它们也算在等真实时钟）。
  final Set<String> waitFunctions;
  final List<Statement> found = <Statement>[];

  /// 体里有「无出口、只有轮数的真实时钟等待」循环的本地函数名（见 [_isRoundsOnly]）。
  final Set<String> fixedRoundFunctions = <String>{};

  void _check(
    Statement loop,
    Expression? condition,
    Set<String> counters,
    Statement body, {
    Set<String> loopVariables = const <String>{},
  }) {
    if (!_waitsOnRealClock(body, waitFunctions)) return;
    if (_isClockBudgeted(condition, body)) {
      found.add(loop);
      return;
    }
    if (condition == null ||
        _drivesSomething(body, waitFunctions, condition) ||
        _stepsThroughItems(body, loopVariables)) {
      return;
    }
    if (_isBudgetCapped(condition, counters, body)) {
      found.add(loop);
    } else if (_isRoundsOnly(condition, counters, body)) {
      if (_positiveExpectFollows(loop)) found.add(loop);
      AstNode? scope = loop.parent;
      while (scope != null &&
          scope is! FunctionDeclaration &&
          scope is! MethodDeclaration) {
        scope = scope.parent;
      }
      switch (scope) {
        case FunctionDeclaration(:final Token name):
          fixedRoundFunctions.add(name.lexeme);
        case MethodDeclaration(:final Token name):
          fixedRoundFunctions.add(name.lexeme);
        default:
          break;
      }
    }
  }

  @override
  void visitForStatement(ForStatement node) {
    final ForLoopParts parts = node.forLoopParts;
    if (parts is ForParts) {
      _check(
        node,
        parts.condition,
        <String>{..._loopVariables(parts), ..._steppedIn(node.body)},
        node.body,
        loopVariables: _loopVariables(parts),
      );
    }
    super.visitForStatement(node);
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    _check(node, node.condition, <String>{
      ..._steppedIn(node.body),
      ..._steppedIn(node.condition),
    }, node.body);
    super.visitWhileStatement(node);
  }

  @override
  void visitDoStatement(DoStatement node) {
    _check(node, node.condition, <String>{
      ..._steppedIn(node.body),
      ..._steppedIn(node.condition),
    }, node.body);
    super.visitDoStatement(node);
  }
}

class _All<T extends AstNode> extends GeneralizingAstVisitor<void> {
  final List<T> found = <T>[];

  @override
  void visitNode(AstNode node) {
    if (node is T) found.add(node);
    super.visitNode(node);
  }
}

List<T> _all<T extends AstNode>(AstNode scope) {
  final _All<T> v = _All<T>();
  scope.accept(v);
  return v.found;
}

/// 真实时钟等待：`runAsync` / `delayed` / `sleep` / `pumpEventQueue` 调用，
/// `Future<T>.delayed(...)`，以及 `Future(...)` / `Future<T>(...)`（经 `Timer.run` 排到下一
/// 轮事件循环）。
bool _hasDirectRealWait(AstNode scope) =>
    _all<MethodInvocation>(scope).any(
      (MethodInvocation m) =>
          _realClockWaits.contains(m.methodName.name) ||
          (isBareCall(m) && m.methodName.name == 'Future'),
    ) ||
    _all<InstanceCreationExpression>(scope).any(
      (InstanceCreationExpression c) =>
          c.constructorName.name?.name == 'delayed' ||
          (c.constructorName.name == null &&
              c.constructorName.type.name.lexeme == 'Future'),
    );

bool _waitsOnRealClock(Statement body, Set<String> waitFunctions) =>
    _hasDirectRealWait(body) ||
    _all<MethodInvocation>(body).any(
      (MethodInvocation m) =>
          isBareCall(m) && waitFunctions.contains(m.methodName.name),
    );

/// 循环体在驱动被测对象，而不只是在等：
/// - 有交互动作（`tester.tap` / `sendKeyEvent` …）；
/// - 有不带 `await` 的调用语句（模拟外部进程的 `proc.progress(...)`）；
/// - `await` 了等待以外的调用、又把结果丢掉（`await d.sync();` 整条语句）或累加进去
///   （`changed += await d.sync()`），那是一轮同步。结果被拿来用的（`rows = await db.query()`、
///   `if (await n.getProperty('seeking') == 'no')`、`final s = await _json(...)`）只是重查
///   状态，仍算在等。
bool _drivesSomething(
  Statement body,
  Set<String> waitFunctions,
  Expression condition,
) {
  final List<IfStatement> exits = _breaksOnCondition(body);
  final Set<String> judged = <String>{
    for (final AstNode n in <AstNode>[
      condition,
      for (final IfStatement s in exits) s.expression,
    ])
      for (final MethodInvocation m in _all<MethodInvocation>(n))
        m.methodName.name,
  };
  // 跳出分支里的语句（`if (done()) { log(); break; }` 的 `log()`）只在收尾跑一次，
  // 不是每轮的驱动。
  bool onExitPath(AstNode n) =>
      exits.any((IfStatement s) => _isWithin(n, s.thenStatement));
  return _drivesSomethingIn(body, waitFunctions, judged, onExitPath);
}

bool _drivesSomethingIn(
  Statement body,
  Set<String> waitFunctions,
  Set<String> judgedCalls,
  bool Function(AstNode) onExitPath,
) =>
    _all<MethodInvocation>(
      body,
    ).any((MethodInvocation m) => _interactions.contains(m.methodName.name)) ||
    _all<ExpressionStatement>(body).any((ExpressionStatement s) {
      if (onExitPath(s)) return false;
      final Expression e = s.expression;
      return switch (e) {
        MethodInvocation() =>
          !judgedCalls.contains(e.methodName.name) && !_recordsObservation(e),
        FunctionExpressionInvocation() => true,
        _ => false,
      };
    }) ||
    _all<AwaitExpression>(body).any((AwaitExpression a) {
      final Expression e = a.expression;
      final String? name = switch (e) {
        MethodInvocation() => e.methodName.name,
        FunctionExpressionInvocation() => '',
        _ => null,
      };
      if (name == null ||
          _hasDirectRealWait(e) ||
          _fakeClockSteps.contains(name) ||
          waitFunctions.contains(name)) {
        return false;
      }
      final AstNode? parent = a.parent;
      return parent is ExpressionStatement ||
          (parent is AssignmentExpression &&
              parent.operator.lexeme != '=' &&
              parent.rightHandSide == a);
    });

const Set<String> _fakeClockSteps = <String>{
  'pump',
  'pumpAndSettle',
  'pumpFrames',
  'pumpEventQueue',
};

/// `a && b && …` 的各项；`!(a || b)` 按德摩根展开成 `!a && !b`（各项只用来判「读没读
/// 时钟 / 是不是计数器比较」，取反不影响，直接给出 `a`、`b`）。
Iterable<Expression> _andChain(Expression e) sync* {
  final Expression inner = e.unParenthesized;
  if (inner is BinaryExpression && inner.operator.lexeme == '&&') {
    yield* _andChain(inner.leftOperand);
    yield* _andChain(inner.rightOperand);
  } else if (_negatedChain(inner, '||') case final BinaryExpression or?) {
    yield* _andChain(or.leftOperand);
    yield* _andChain(or.rightOperand);
  } else {
    yield inner;
  }
}

/// [e] 是 `!(<a> <op> <b>)` 时返回括号里那个二元表达式。
BinaryExpression? _negatedChain(Expression e, String op) {
  if (e is! PrefixExpression || e.operator.lexeme != '!') return null;
  final Expression operand = e.operand.unParenthesized;
  return operand is BinaryExpression && operand.operator.lexeme == op
      ? operand
      : null;
}

/// `for` 的循环变量（声明的与更新子句里自增自减的）。
Set<String> _loopVariables(ForParts parts) => <String>{
  if (parts is ForPartsWithDeclarations)
    for (final VariableDeclaration v in parts.variables.variables)
      v.name.lexeme,
  for (final Expression u in parts.updaters) ?_steppedName(u),
};

/// [e] 是对一个变量的 `++` / `--` / `+=` / `-=` 时返回变量名。
String? _steppedName(Expression e) => switch (e) {
  PostfixExpression(operand: SimpleIdentifier(:final String name)) => name,
  PrefixExpression(
    operator: Token(lexeme: '++' || '--'),
    operand: SimpleIdentifier(:final String name),
  ) =>
    name,
  AssignmentExpression(
    operator: Token(lexeme: '+=' || '-='),
    leftHandSide: SimpleIdentifier(:final String name),
  ) =>
    name,
  _ => null,
};

/// [scope] 里自增自减的变量（计数器）。
Set<String> _steppedIn(AstNode scope) => <String>{
  for (final Expression e in _all<Expression>(scope)) ?_steppedName(e),
};

/// 墙钟预算（判法见文件头）：出口里有一项读真实时钟，且出口不止这一项。
bool _isClockBudgeted(Expression? condition, Statement body) {
  final List<Expression> exits = <Expression>[
    if (condition != null && condition.unParenthesized is! BooleanLiteral)
      ..._andChain(condition),
    for (final IfStatement s in _breaksOnCondition(body))
      ..._orChain(s.expression),
  ];
  return exits.length >= 2 && exits.any(_readsClock);
}

Iterable<Expression> _orChain(Expression e) sync* {
  final Expression inner = e.unParenthesized;
  if (inner is BinaryExpression && inner.operator.lexeme == '||') {
    yield* _orChain(inner.leftOperand);
    yield* _orChain(inner.rightOperand);
  } else if (_negatedChain(inner, '&&') case final BinaryExpression and?) {
    yield* _orChain(and.leftOperand);
    yield* _orChain(and.rightOperand);
  } else {
    yield inner;
  }
}

/// 只是在记录 / 断言观测值的调用语句：`print` / `debugPrint` / `log` 与 `expect`，或往
/// 测试自己声明的集合 / 缓冲（列表、集合、映射字面量，`StringBuffer` / `List` / `Set` /
/// `Map` / `Queue`，或声明成这些类型的变量；在哪一层闭包里声明的都算，往外找到声明它的
/// 作用域为止）里 `add` / `addAll` / `insert` / `insertAll` / `write` / `writeln` /
/// `writeAll`。往 `StreamController` 之类别的对象里 `add` 是在喂被测对象，算驱动。
bool _recordsObservation(MethodInvocation m) {
  final Expression? target = receiverOf(m);
  if (target == null) {
    return const <String>{
      'print',
      'debugPrint',
      'log',
      'expect',
    }.contains(m.methodName.name);
  }
  if (target is! SimpleIdentifier ||
      !const <String>{
        'add',
        'addAll',
        'insert',
        'insertAll',
        'write',
        'writeln',
        'writeAll',
      }.contains(m.methodName.name)) {
    return false;
  }
  final VariableDeclaration? declaration = _declarationOf(target);
  return declaration != null && _isObservationBuffer(declaration);
}

const Set<String> _bufferTypes = <String>{
  'List',
  'Set',
  'Map',
  'StringBuffer',
  'Queue',
  'ListQueue',
};

bool _isObservationBuffer(VariableDeclaration v) {
  final AstNode? list = v.parent;
  final TypeAnnotation? type = list is VariableDeclarationList
      ? list.type
      : null;
  if (type is NamedType && _bufferTypes.contains(type.name.lexeme)) {
    return true;
  }
  return switch (v.initializer?.unParenthesized) {
    TypedLiteral() => true,
    InstanceCreationExpression(:final ConstructorName constructorName) =>
      _bufferTypes.contains(constructorName.type.name.lexeme),
    MethodInvocation(realTarget: null, :final SimpleIdentifier methodName) =>
      _bufferTypes.contains(methodName.name),
    MethodInvocation(realTarget: SimpleIdentifier(:final String name)) =>
      _bufferTypes.contains(name),
    _ => false,
  };
}

/// [id] 的声明：从引用点往外逐层找（各层函数体，最后是文件顶层），取最近的同名声明。
VariableDeclaration? _declarationOf(SimpleIdentifier id) {
  for (AstNode? p = id.parent; p != null; p = p.parent) {
    if (p is! FunctionBody && p is! CompilationUnit) continue;
    for (final VariableDeclaration v in _all<VariableDeclaration>(p)) {
      if (v.name.lexeme == id.name) return v;
    }
  }
  return null;
}

bool _isBudgetCapped(
  Expression condition,
  Set<String> counters,
  Statement body,
) {
  final List<Expression> terms = _andChain(condition).toList();
  if (!terms.any((Expression t) => _isBudget(t, counters))) return false;
  return terms.length >= 2 || _breaksOnCondition(body).isNotEmpty;
}

/// 无出口、只有轮数上限的循环（`for (i < 10) { delayed; pump }`）：不带「没等到」那一项，
/// 循环体里也没有跳出的 `if`。要不要算预算，看后面接的是什么（[_positiveExpectFollows]）。
bool _isRoundsOnly(Expression condition, Set<String> counters, Statement body) {
  final List<Expression> terms = _andChain(condition).toList();
  return terms.length == 1 &&
      _isBudget(terms.single, counters) &&
      !_readsClock(terms.single) &&
      _breaksOnCondition(body).isEmpty;
}

/// [statement] 之后紧随（中间只隔着 [_isPassThrough]）的断言是正向的：定长等一会儿、再断言
/// 某事发生了，满载时等不到就伪红，和带「没等到」项的轮数预算同一回事（BUG-6055）。
/// 紧跟「没发生」断言（[_isNegativeMatcher]）的才是「给它一段时间、断言某事没发生」，不在其列。
bool _positiveExpectFollows(Statement statement) {
  final MethodInvocation? expectCall = _followingExpect(statement);
  if (expectCall == null) return false;
  final List<Expression> args = <Expression>[
    for (final Argument a in expectCall.argumentList.arguments)
      a.argumentExpression,
  ];
  return args.length >= 2 && !_isNegativeMatcher(args[1]);
}

/// 「没发生」类匹配器：`isEmpty` / `isNull` / `isFalse` / `isZero` / `findsNothing` /
/// `hasLength(0)` / `equals(0|false|null|[])`；`isNot(m)` 取反。
bool _isNegativeMatcher(Expression m) {
  final Expression e = m.unParenthesized;
  if (e is SimpleIdentifier) {
    return const <String>{
      'isEmpty',
      'isNull',
      'isFalse',
      'isZero',
      'findsNothing',
    }.contains(e.name);
  }
  if (e is MethodInvocation && isBareCall(e)) {
    final List<Expression> args = <Expression>[
      for (final Argument a in e.argumentList.arguments) a.argumentExpression,
    ];
    final String name = e.methodName.name;
    if (name == 'isNot' && args.length == 1) {
      return !_isNegativeMatcher(args.single);
    }
    if (args.length == 1 && (name == 'hasLength' || name == 'equals')) {
      final Expression a = args.single.unParenthesized;
      return a is IntegerLiteral && a.value == 0 ||
          a is BooleanLiteral && !a.value ||
          a is NullLiteral ||
          (a is ListLiteral && a.elements.isEmpty);
    }
  }
  return false;
}

/// [t] 是一项预算：拿计数器跟上限比（`i < N` / `N > i` / `i != N` …），或拿真实时钟读数比 /
/// 判先后（`sw.elapsed < d`、`sw.elapsedMilliseconds < 5000`、
/// `DateTime.now().isBefore(deadline)`）。`!` 取反的同样算。
bool _isBudget(Expression t, Set<String> counters) {
  final Expression e = t.unParenthesized;
  bool isCounter(Expression x) =>
      x.unParenthesized is SimpleIdentifier &&
      counters.contains((x.unParenthesized as SimpleIdentifier).name);
  return switch (e) {
    PrefixExpression(operator: Token(lexeme: '!'), :final Expression operand) =>
      _isBudget(operand, counters),
    BinaryExpression(
      operator: Token(lexeme: '!='),
      :final Expression leftOperand,
      :final Expression rightOperand,
    ) =>
      isCounter(leftOperand) || isCounter(rightOperand),
    BinaryExpression(
      operator: Token(lexeme: '<' || '<=' || '>' || '>='),
      :final Expression leftOperand,
      :final Expression rightOperand,
    ) =>
      isCounter(leftOperand) ||
          isCounter(rightOperand) ||
          _readsClock(leftOperand) ||
          _readsClock(rightOperand),
    MethodInvocation(
      methodName: SimpleIdentifier(name: 'isBefore' || 'isAfter'),
    ) =>
      _readsClock(e),
    _ => false,
  };
}

/// [e] 里读了真实时钟：`Stopwatch` 的 `elapsed…`，或 `DateTime.now()` / `clock.now()`。
/// 往里追一层：[e] 里的局部变量（`final int ms = sw.elapsedMilliseconds;` 之后的 `ms > 5000`）
/// 看它的初值，调用的同文件本地函数 / 闭包（`bool expired() => sw.elapsed > d;`）看它的体。
bool _readsClock(Expression e) =>
    _readsClockDirectly(e) ||
    _all<SimpleIdentifier>(e).any((SimpleIdentifier i) {
      final AstNode? parent = i.parent;
      if (parent is PropertyAccess && identical(parent.propertyName, i) ||
          parent is PrefixedIdentifier && identical(parent.identifier, i)) {
        return false;
      }
      if (parent is MethodInvocation &&
          identical(parent.methodName, i) &&
          isBareCall(parent)) {
        if (_localFunctionBodies(i).any(_readsClockDirectly)) return true;
      }
      final Expression? init = _declarationOf(i)?.initializer;
      return init != null && _readsClockDirectly(init);
    });

bool _readsClockDirectly(AstNode e) =>
    _all<SimpleIdentifier>(e).any(
      (SimpleIdentifier i) =>
          i.name.startsWith('elapsed') && i.parent is! MethodInvocation,
    ) ||
    _all<MethodInvocation>(
      e,
    ).any((MethodInvocation m) => m.methodName.name == 'now');

/// 本文件里名为 [id] 的函数声明（顶层或函数体里的本地函数）的体。
List<FunctionBody> _localFunctionBodies(SimpleIdentifier id) {
  AstNode root = id;
  while (root.parent != null) {
    root = root.parent!;
  }
  return <FunctionBody>[
    for (final FunctionDeclaration f in _all<FunctionDeclaration>(root))
      if (f.name.lexeme == id.name) f.functionExpression.body,
  ];
}

/// [node] 在 [scope] 子树里（含 [scope] 自身）。
bool _isWithin(AstNode node, AstNode scope) {
  for (AstNode? p = node; p != null; p = p.parent) {
    if (identical(p, scope)) return true;
  }
  return false;
}

/// `for` 的循环变量在循环体里被当数据读（`keys[i ~/ n]`、`cards[i % n]`、`emit(i)`）：
/// 这是在逐项走一张工作清单，上限是清单长度，不是等待预算（srs_write_lock_order_test
/// 在长写入期间逐张卡插写入）。只在「跳出本循环的 if 条件」里读（`if (i >= 4 && done())`，
/// 最少轮数）、或直接记进观测缓冲（`samples.add(i)`，最近一层调用就是记录）不算——那仍是在等。
bool _stepsThroughItems(Statement body, Set<String> loopVariables) {
  if (loopVariables.isEmpty) return false;
  final List<Expression> exitConditions = <Expression>[
    for (final IfStatement s in _breaksOnCondition(body)) s.expression,
  ];
  for (final SimpleIdentifier id in _all<SimpleIdentifier>(body)) {
    if (!loopVariables.contains(id.name)) continue;
    if (exitConditions.any((Expression c) => _isWithin(id, c))) continue;
    final MethodInvocation? call = id.thisOrAncestorOfType<MethodInvocation>();
    if (call != null && _isWithin(call, body) && _recordsObservation(call)) {
      continue;
    }
    return true;
  }
  return false;
}

/// 循环体里跳出**本**循环的 `if (<cond>) ... break;`：then 分支是 `break;` / `return`，或以
/// 它们收尾的块（不算嵌套循环 / switch 里的 break，也不算带标签跳到外层的 break）。
List<IfStatement> _breaksOnCondition(Statement body) {
  final _ConditionalBreakFinder finder = _ConditionalBreakFinder();
  body.accept(finder);
  return finder.found;
}

class _ConditionalBreakFinder extends RecursiveAstVisitor<void> {
  final List<IfStatement> found = <IfStatement>[];

  @override
  void visitIfStatement(IfStatement node) {
    final Statement then = node.thenStatement;
    final Statement? last = then is Block
        ? (then.statements.isEmpty ? null : then.statements.last)
        : then;
    if (last is BreakStatement && last.label == null ||
        last is ReturnStatement) {
      found.add(node);
    }
    super.visitIfStatement(node);
  }

  // 嵌套循环 / switch 里的 break 跳的是它们自己，不往里看。
  @override
  void visitForStatement(ForStatement node) {}

  @override
  void visitWhileStatement(WhileStatement node) {}

  @override
  void visitDoStatement(DoStatement node) {}

  @override
  void visitSwitchStatement(SwitchStatement node) {}

  // 闭包里不可能 break 外层循环。
  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

/// 只看状态的等待 helper：判据之外的参数（`tester` / `what` / 超时）都不是函数字面量。
const Set<String> _stateWaits = <String>{
  'pumpRealUntil',
  'untilReal',
  'pumpRealUntilAsync',
  'untilRealAsync',
  'untilListenable',
  'pollUntil',
};

/// [source] 里把**恒值判据**交给只看状态的等待的调用所在行（1 起算）：`() => false`、
/// `() async => true`、`() { return false; }` 这类函数字面量，直接交给 [_stateWaits]，或交给
/// 同文件里把参数转交给它们的本地包装（`settle(tester, () => false)`，包装套包装也认）。
///
/// 恒 false 必然等到兜底超时判红；恒 true 是「转满 minRounds 轮 / 立刻返回」，又回到按
/// 轮数猜对方该好了。两者都说明这一步没有可等的状态——要么找出被测对象真实的完成信号
/// （存储队列空了、请求答完了、回调答复了、路由出栈了），要么这一步本不该等。2026-12-02
/// 把轮数封顶的 `settle` 改成只看状态时，旧调用里「`() => false` = 转满上限」的写法原样
/// 留了下来，十几处必然超时（feedback_draft / feedback_pages / manga_series_page_local_ocr_entry …）。
List<int> constantConditionWaits(String source) {
  if (!_stateWaits.any(source.contains)) return <int>[];
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  // 本地包装：名字 → 它转交给等待的参数位置（位置参数记下标，命名参数记名字）。
  final Map<String, Set<Object>> wrappers = <String, Set<Object>>{};
  final List<(String, FormalParameterList?, FunctionBody)> functions =
      <(String, FormalParameterList?, FunctionBody)>[
        for (final FunctionDeclaration f in _all<FunctionDeclaration>(unit))
          (
            f.name.lexeme,
            f.functionExpression.parameters,
            f.functionExpression.body,
          ),
        for (final MethodDeclaration m in _all<MethodDeclaration>(unit))
          (m.name.lexeme, m.parameters, m.body),
      ];
  for (bool grew = true; grew;) {
    grew = false;
    for (final (String name, FormalParameterList? params, FunctionBody body)
        in functions) {
      if (params == null) continue;
      final Set<String> forwarded = <String>{
        for (final MethodInvocation call in _all<MethodInvocation>(body))
          if (_isStateWait(call, wrappers))
            for (final Argument arg in call.argumentList.arguments)
              for (final SimpleIdentifier id in _all<SimpleIdentifier>(arg))
                id.name,
      };
      final Set<Object> slots = <Object>{};
      int positional = 0;
      for (final FormalParameter p in params.parameters) {
        final String? param = p.name?.lexeme;
        final Object slot = p.isNamed ? (param ?? '') : positional++;
        if (param != null && forwarded.contains(param)) slots.add(slot);
      }
      if (slots.isEmpty) continue;
      final Set<Object> known = wrappers[name] ?? <Object>{};
      if (!known.containsAll(slots)) {
        wrappers[name] = <Object>{...known, ...slots};
        grew = true;
      }
    }
  }
  final List<int> lines = <int>[];
  for (final MethodInvocation call in _all<MethodInvocation>(unit)) {
    if (!_isStateWait(call, wrappers)) continue;
    final Set<Object>? slots = wrappers[call.methodName.name];
    int positional = 0;
    for (final Argument arg in call.argumentList.arguments) {
      final Object slot = arg is NamedArgument ? arg.name.lexeme : positional++;
      final Expression value = arg.argumentExpression;
      final bool watched =
          _stateWaits.contains(call.methodName.name) ||
          (slots?.contains(slot) ?? false);
      if (watched && _isConstantPredicate(value)) {
        lines.add(unit.lineInfo.getLocation(arg.offset).lineNumber);
      }
    }
  }
  return lines;
}

bool _isStateWait(MethodInvocation call, Map<String, Set<Object>> wrappers) =>
    isBareCall(call) &&
    (_stateWaits.contains(call.methodName.name) ||
        wrappers.containsKey(call.methodName.name));

/// `() => false` / `() async => true` / `() { return false; }`：不看任何状态的判据。
bool _isConstantPredicate(Expression e) {
  final Expression inner = e.unParenthesized;
  if (inner is! FunctionExpression) return false;
  final FunctionBody body = inner.body;
  final Expression? result = switch (body) {
    ExpressionFunctionBody(:final Expression expression) => expression,
    BlockFunctionBody(
      block: Block(
        statements: [ReturnStatement(:final Expression? expression)],
      ),
    ) =>
      expression,
    _ => null,
  };
  return result?.unParenthesized is BooleanLiteral;
}

// ---------------------------------------------------------------------------
// BUG-5855：等待写对了 helper 还不够——等的必须是随后断言依赖的那份状态，testWidgets 里
// 也不能用只在当前 zone 里 `Future.delayed` 的等待。

/// 只看状态的等待 helper 的判据参数位置（位置参数下标）。
const Map<String, int> _predicateSlot = <String, int>{
  'pumpRealUntil': 1,
  'pumpRealUntilAsync': 1,
  'untilReal': 0,
  'untilRealAsync': 0,
  'untilListenable': 1,
  'pollUntil': 0,
};

/// 两轮之间在**当前 zone** 里 `Future.delayed` 的等待：testWidgets 的 fake zone 里没人推进
/// fake 时钟，判据第一次不成立就挂到框架超时。
const Set<String> _currentZoneWaits = <String>{'untilReal', 'untilRealAsync'};

/// [arg] 的参数位置：命名参数记名字，位置参数记下标（[positional] 是它之前的位置参数数）。
Object _slotOf(Argument arg, int positional) =>
    arg is NamedArgument ? arg.name.lexeme : positional;

/// 同文件的本地包装：名字 → 流进等待判据的参数位置（包装套包装也认）。
Map<String, Set<Object>> _predicateWrappers(CompilationUnit unit) {
  final Map<String, Set<Object>> wrappers = <String, Set<Object>>{};
  final List<(String, FormalParameterList?, FunctionBody)> functions =
      <(String, FormalParameterList?, FunctionBody)>[
        for (final FunctionDeclaration f in _all<FunctionDeclaration>(unit))
          (
            f.name.lexeme,
            f.functionExpression.parameters,
            f.functionExpression.body,
          ),
        for (final MethodDeclaration m in _all<MethodDeclaration>(unit))
          (m.name.lexeme, m.parameters, m.body),
      ];
  for (bool grew = true; grew;) {
    grew = false;
    for (final (String name, FormalParameterList? params, FunctionBody body)
        in functions) {
      if (params == null) continue;
      final Set<String> flowing = <String>{
        for (final MethodInvocation call in _all<MethodInvocation>(body))
          for (final Expression p in _predicatesOf(call, wrappers))
            for (final SimpleIdentifier id in _all<SimpleIdentifier>(p))
              id.name,
      };
      final Set<Object> slots = <Object>{};
      int positional = 0;
      for (final FormalParameter p in params.parameters) {
        final String? param = p.name?.lexeme;
        final Object slot = p.isNamed ? (param ?? '') : positional++;
        if (param != null && flowing.contains(param)) slots.add(slot);
      }
      if (slots.isEmpty) continue;
      final Set<Object> known = wrappers[name] ?? <Object>{};
      if (!known.containsAll(slots)) {
        wrappers[name] = <Object>{...known, ...slots};
        grew = true;
      }
    }
  }
  return wrappers;
}

/// [call] 交给等待的判据实参；不是等待（也不是本地包装）就是空。
List<Expression> _predicatesOf(
  MethodInvocation call,
  Map<String, Set<Object>> wrappers,
) {
  if (!isBareCall(call)) return const <Expression>[];
  final int? direct = _predicateSlot[call.methodName.name];
  final Set<Object>? slots = wrappers[call.methodName.name];
  if (direct == null && slots == null) return const <Expression>[];
  final List<Expression> predicates = <Expression>[];
  int positional = 0;
  for (final Argument arg in call.argumentList.arguments) {
    final Object slot = _slotOf(arg, positional);
    if (arg is! NamedArgument) positional++;
    if (slot == direct || (slots?.contains(slot) ?? false)) {
      predicates.add(arg.argumentExpression);
    }
  }
  return predicates;
}

/// [f] 是 widget 测试体：交给 `testWidgets(...)` 的回调，或首个参数声明成 `WidgetTester`
/// 的回调（`testWidgets` 的本地包装）。
bool _isWidgetTestBody(FunctionExpression f) {
  final AstNode? args = f.parent;
  final AstNode? call = args is ArgumentList ? args.parent : null;
  if (call is! MethodInvocation) return false;
  if (call.methodName.name == 'testWidgets') return true;
  final NodeList<FormalParameter>? params = f.parameters?.parameters;
  if (params == null || params.isEmpty) return false;
  final TypeAnnotation? type = params.first.type;
  return type is NamedType && type.name.lexeme == 'WidgetTester';
}

/// [node] 落在 [scope] 里某个 `runAsync(...)` 的实参内（真实事件循环里）。
bool _insideRunAsync(AstNode node, AstNode scope) {
  for (AstNode? p = node.parent; p != null && p != scope; p = p.parent) {
    if (p is MethodInvocation && p.methodName.name == 'runAsync') return true;
  }
  return false;
}

/// [source] 里在 widget 测试体中、`tester.runAsync(...)` 之外调用 `untilReal` /
/// `untilRealAsync`（或同文件里在 `runAsync` 外调它们的本地函数，包装套包装也认）的行。
///
/// 它们两轮之间的 `Future.delayed` 排在 testWidgets 的 fake zone 里，没人推进 fake 时钟
/// 就永不触发：判据第一次不成立就挂到框架的 10 分钟超时（2026-12-05 首页封面收尾在三台
/// 机器上都这样挂死）。testWidgets 里等真异步用 `pumpRealUntil` / `pumpRealUntilAsync`，
/// 或整段放进 `tester.runAsync(...)`。
List<int> currentZoneWaitsInWidgetTests(String source) {
  if (!_currentZoneWaits.any(source.contains)) return <int>[];
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final Set<String> waits = <String>{..._currentZoneWaits};
  final List<FunctionDeclaration> functions = _all<FunctionDeclaration>(unit);
  for (bool grew = true; grew;) {
    grew = false;
    for (final FunctionDeclaration f in functions) {
      if (waits.contains(f.name.lexeme)) continue;
      if (_all<MethodInvocation>(f).any(
        (MethodInvocation m) =>
            isBareCall(m) &&
            waits.contains(m.methodName.name) &&
            !_insideRunAsync(m, f),
      )) {
        waits.add(f.name.lexeme);
        grew = true;
      }
    }
  }
  final Set<int> lines = <int>{};
  for (final FunctionExpression body in _all<FunctionExpression>(unit)) {
    if (!_isWidgetTestBody(body)) continue;
    for (final MethodInvocation m in _all<MethodInvocation>(body)) {
      if (isBareCall(m) &&
          waits.contains(m.methodName.name) &&
          !_insideRunAsync(m, body)) {
        lines.add(unit.lineInfo.getLocation(m.offset).lineNumber);
      }
    }
  }
  return lines.toList()..sort();
}

/// 读控件树的根：查找器、tester。整棵控件树按一份状态算——同一次 pump 建出来，任何
/// 模型状态都投影到它上面，所以等待 / 断言里有一边读控件树就不比对。
const Set<String> _widgetTreeRoots = <String>{'find', 'tester'};

/// 不代表被测状态的根名：文案表、this。
const Set<String> _neutralRoots = <String>{'t', 'this'};

/// 控件树这份状态的键。
const String _widgetTree = '<widget tree>';

/// [expr] 读到的状态：选择子链的根标识符（`service.entries.single` → `service`；
/// `find.*` / `tester.*` 记成整棵控件树）；表达式内部声明的闭包参数不算。根是本地变量 /
/// 本地函数时往它最近一层的初始化式 / 函数体里追 [depth] 层（读 `player` 也就读了
/// `final player = platform.player!` 里的 `platform`）。
Set<String> _stateKeys(AstNode expr, {int depth = 2}) {
  final Set<String> declared = <String>{
    for (final FormalParameter p in _all<FormalParameter>(expr))
      if (p.name != null) p.name!.lexeme,
    for (final VariableDeclaration v in _all<VariableDeclaration>(expr))
      v.name.lexeme,
  };
  final Set<String> keys = <String>{};
  for (final SimpleIdentifier id in _all<SimpleIdentifier>(expr)) {
    if (!_isRootRead(id)) continue;
    final String name = id.name;
    if (declared.contains(name) || _neutralRoots.contains(name)) continue;
    if (_widgetTreeRoots.contains(name)) {
      keys.add(_widgetTree);
      continue;
    }
    keys.add(name);
    if (depth > 0) {
      for (final AstNode definition in _visibleLocal(id)) {
        keys.addAll(_stateKeys(definition, depth: depth - 1));
      }
    }
  }
  return keys;
}

/// [id] 是一条选择子链的根（不是 `.x` 成员、不是带接收者调用的方法名、不是类型名）。
bool _isRootRead(SimpleIdentifier id) {
  final AstNode? p = id.parent;
  if (p is PropertyAccess && p.propertyName == id) return false;
  if (p is PrefixedIdentifier && p.identifier == id) return false;
  if (p is MethodInvocation && p.methodName == id && !isBareCall(p)) {
    return false;
  }
  return p is! Label && p is! NamedType && p is! ConstructorName;
}

/// [id] 所在作用域里最近一层同名本地变量的初始化式 / 本地函数的函数体。
List<AstNode> _visibleLocal(SimpleIdentifier id) {
  for (AstNode? scope = id.parent; scope != null; scope = scope.parent) {
    if (scope is! Block) continue;
    final List<AstNode> found = <AstNode>[
      for (final Statement s in scope.statements)
        if (s is VariableDeclarationStatement)
          for (final VariableDeclaration v in s.variables.variables)
            if (v.name.lexeme == id.name && v.initializer != null)
              v.initializer!
            else
              ...<AstNode>[]
        else if (s is FunctionDeclarationStatement &&
            s.functionDeclaration.name.lexeme == id.name)
          s.functionDeclaration.functionExpression.body,
    ];
    if (found.isNotEmpty) return found;
  }
  return const <AstNode>[];
}

/// 等待之后、断言之前不改变「断言紧跟着等待」的语句：读状态的局部变量、冲刷 fake 时钟
/// 的 `tester.pump` / `pumpAndSettle`、冲一轮真实队列的 `Future.delayed` / `pumpEventQueue`。
bool _isPassThrough(Statement s) {
  if (s is VariableDeclarationStatement) return true;
  if (s is! ExpressionStatement) return false;
  final Expression raw = s.expression;
  final Expression e = raw is AwaitExpression ? raw.expression : raw;
  if (e is InstanceCreationExpression) {
    return e.constructorName.name?.name == 'delayed';
  }
  if (e is! MethodInvocation) return false;
  final Expression? target = receiverOf(e);
  final String name = e.methodName.name;
  if (target is SimpleIdentifier && target.name == 'tester') {
    return name == 'pump' || name == 'pumpAndSettle';
  }
  return name == 'pumpEventQueue' || name == 'delayed';
}

/// [wait] 语句之后紧随的那条 `expect(...)` 的被测值（中间只隔着 [_isPassThrough]）。等待是
/// `runAsync` 闭包体的最后一句时，接着看闭包所在语句之后。
Expression? _followingExpectActual(Statement wait) =>
    _followingExpect(wait)?.argumentList.arguments.first.argumentExpression;

/// [wait] 语句之后紧随的那条 `expect(...)` 调用（规则同 [_followingExpectActual]）。
MethodInvocation? _followingExpect(Statement wait) {
  Statement current = wait;
  while (true) {
    final AstNode? block = current.parent;
    if (block is! Block) return null;
    final List<Statement> statements = block.statements;
    for (int i = statements.indexOf(current) + 1; i < statements.length; i++) {
      final Statement s = statements[i];
      if (s is ExpressionStatement) {
        final Expression e = s.expression;
        if (e is MethodInvocation &&
            isBareCall(e) &&
            e.methodName.name == 'expect' &&
            e.argumentList.arguments.isNotEmpty) {
          return e;
        }
      }
      if (!_isPassThrough(s)) return null;
    }
    final AstNode? body = block.parent;
    final AstNode? closure = body?.parent;
    final AstNode? args = closure?.parent;
    final AstNode? call = args?.parent;
    if (body is! BlockFunctionBody ||
        closure is! FunctionExpression ||
        call is! MethodInvocation ||
        call.methodName.name != 'runAsync') {
      return null;
    }
    AstNode? outer = call;
    while (outer != null && outer is! Statement) {
      outer = outer.parent;
    }
    if (outer is! Statement) return null;
    current = outer;
  }
}

/// 等待语句前的注释里写了 `屏障：<理由>`：等的是断言那份状态「之前一定已发生」的标志。
bool _isDeclaredBarrier(Statement s) {
  for (Token? c = s.beginToken.precedingComments; c != null; c = c.next) {
    final int at = c.lexeme.indexOf('屏障：');
    if (at >= 0 && c.lexeme.substring(at + '屏障：'.length).trim().isNotEmpty) {
      return true;
    }
  }
  return false;
}

/// [source] 里「等待判据读的状态与紧随其后那条 expect 读的状态不相交」的等待所在行。
///
/// 等到的条件过早成立（等的是中间状态 / 另一个对象），紧随的断言就读到没收尾的状态，
/// 宿主快时能过、满载时红；条件永远不成立（等的是正确实现不会出现的状态）就挂到超时
/// （BUG-5855：b906b2a46b 机械改写出的这两类错位）。所以紧随等待的第一条断言必须读等待
/// 判据读过的状态（根标识符有交集，本地变量 / 本地函数往里追；读控件树的一边不比对）。
/// 等的确实是断言那份状态「之前一定已发生」的标志（屏障行上屏、gate 卡住时请求已发出）
/// 时，在等待语句前用 `// 屏障：<为什么等到它，断言的状态就已落定>` 写明。
List<int> mismatchedWaitAssertions(String source) {
  if (!_predicateSlot.keys.any(source.contains)) return <int>[];
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final Map<String, Set<Object>> wrappers = _predicateWrappers(unit);
  final List<int> lines = <int>[];
  for (final MethodInvocation call in _all<MethodInvocation>(unit)) {
    final List<Expression> predicates = _predicatesOf(call, wrappers);
    if (predicates.isEmpty) continue;
    final AstNode? parent = call.parent;
    final AstNode? statement = parent is AwaitExpression
        ? parent.parent
        : parent;
    if (statement is! ExpressionStatement || _isDeclaredBarrier(statement)) {
      continue;
    }
    final Expression? actual = _followingExpectActual(statement);
    if (actual == null) continue;
    final Set<String> waited = <String>{
      for (final Expression p in predicates) ..._stateKeys(p),
    };
    final Set<String> asserted = _stateKeys(actual);
    if (waited.isEmpty ||
        asserted.isEmpty ||
        waited.contains(_widgetTree) ||
        asserted.contains(_widgetTree)) {
      continue;
    }
    if (waited.intersection(asserted).isEmpty) {
      lines.add(unit.lineInfo.getLocation(call.offset).lineNumber);
    }
  }
  return lines;
}
