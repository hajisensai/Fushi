import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

/// 等异步结果只看状态，不按「轮数 / 墙钟预算」封顶：
///
/// ```dart
/// for (int i = 0; i < 20 && !done(); i++) {
///   await Future<void>.delayed(const Duration(milliseconds: 5));
/// }
/// expect(done(), isTrue);
/// ```
///
/// 这种写法把「后台工作 N 轮 / N×5ms 内做完」当成了断言的一部分，整机满载（全量跑、远端
/// worker 并发）时后台慢一点就判红，而被测行为并没有错（2026-11-30 animated_avif_image_test、
/// 复审 #4777 music_server_offline_queue_test 都是这一类）。改用：
/// - 有变化信号：`test/helpers/listenable_wait.dart` 的 `untilListenable`（事件驱动）；
/// - `testWidgets` 里等真异步：`test/helpers/pump_real_until.dart` 的 `pumpRealUntil`；
/// - 其余真实时钟：`test/helpers/real_until.dart` 的 `untilReal` / `untilRealAsync`。
/// 三者都只在条件成立时返回，墙钟超时只是挂死兜底，到点报出「哪个条件没满足」。
///
/// 同一件事换个写法——条件只剩轮数上限，把「等到了」挪进循环体的 `if (<cond>) break;`：
///
/// ```dart
/// for (int i = 0; i < 20; i++) {
///   await Future<void>.delayed(const Duration(milliseconds: 5));
///   if (done()) break;
/// }
/// expect(done(), isTrue);
/// ```
///
/// 语义与上面完全相同，一并在列。`while` / `do` 同理：`while (i < N && !done())`、
/// `while (!done() && sw.elapsed < const Duration(seconds: 5))`（墙钟预算）、
/// `while (DateTime.now().isBefore(deadline)) { ...; if (done()) break; }` 都是这一类。
///
/// 判据按语法树，三条同时成立才算：
/// 1. 预算封顶：循环条件（`for` / `while` / `do`）里有一项是**预算**——拿计数器（`for` 的
///    循环变量，或循环体 / 条件里自增自减的变量）跟上限比（`i < N`、`N > i` 等，左右两侧
///    都认），或拿真实时钟读数比（`sw.elapsed…`、`DateTime.now()`、`.isBefore` /
///    `.isAfter`）；并且要么条件是 `&&` 链（还带着「没等到」那一项），要么条件只有预算、
///    循环体里有跳出本循环、以 `break;` 收尾的 `if (<cond>) { ...; break; }`；
/// 2. 循环体里有**真实时钟**等待：`tester.runAsync(...)`、`Future.delayed(...)`、
///    `Future(...)`、`pumpEventQueue()`、`sleep(...)`，或调用了同文件里含这些的函数
///    （`_flush(tester)` 一类本地包装，往里看一层）；
/// 3. 循环体只是在等：没有交互 / 驱动动作（`tester.tap` / `sendKeyEvent` / `drag` …，或不带
///    `await` 的调用语句，如模拟进程的 `proc.progress(...)`）。带动作的是「一步步驱动直到到位」
///    的步进循环，每轮的结果由动作决定，不是在猜后台多久做完。调用的正是循环条件 /
///    跳出条件里那个判定（`done();`）的不算驱动，那只是重查一次状态。
/// 只 `await tester.pump(...)` 的循环推进的是 fake 时钟，结果确定，不在其列。存量已全部
/// 改完，不留豁免表。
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
  return <int>[
    for (final Statement s in finder.found)
      unit.lineInfo.getLocation(s.offset).lineNumber,
  ];
}

class _Finder extends RecursiveAstVisitor<void> {
  _Finder(this.waitFunctions);

  /// 同文件里含真实时钟等待的函数 / 方法名（循环体调它们也算在等真实时钟）。
  final Set<String> waitFunctions;
  final List<Statement> found = <Statement>[];

  void _check(
    Statement loop,
    Expression? condition,
    Set<String> counters,
    Statement body,
  ) {
    if (condition != null &&
        _isBudgetCapped(condition, counters, body) &&
        _waitsOnRealClock(body, waitFunctions) &&
        !_drivesSomething(body, waitFunctions, condition)) {
      found.add(loop);
    }
  }

  @override
  void visitForStatement(ForStatement node) {
    final ForLoopParts parts = node.forLoopParts;
    if (parts is ForParts) {
      _check(node, parts.condition, <String>{
        ..._loopVariables(parts),
        ..._steppedIn(node.body),
      }, node.body);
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
          (m.target == null && m.methodName.name == 'Future'),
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
          m.target == null && waitFunctions.contains(m.methodName.name),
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
        MethodInvocation() => !judgedCalls.contains(e.methodName.name),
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

Iterable<Expression> _andChain(Expression e) sync* {
  final Expression inner = e is ParenthesizedExpression ? e.unParenthesized : e;
  if (inner is BinaryExpression && inner.operator.lexeme == '&&') {
    yield* _andChain(inner.leftOperand);
    yield* _andChain(inner.rightOperand);
  } else {
    yield inner;
  }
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

bool _isBudgetCapped(
  Expression condition,
  Set<String> counters,
  Statement body,
) {
  final List<Expression> terms = _andChain(condition).toList();
  if (!terms.any((Expression t) => _isBudget(t, counters))) return false;
  return terms.length >= 2 || _breaksOnCondition(body).isNotEmpty;
}

/// [t] 是一项预算：拿计数器跟上限比（`i < N` / `N > i` …），或拿真实时钟读数比 /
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
bool _readsClock(Expression e) =>
    _all<SimpleIdentifier>(e).any(
      (SimpleIdentifier i) =>
          i.name.startsWith('elapsed') && i.parent is! MethodInvocation,
    ) ||
    _all<MethodInvocation>(
      e,
    ).any((MethodInvocation m) => m.methodName.name == 'now');

/// [node] 在 [scope] 子树里（含 [scope] 自身）。
bool _isWithin(AstNode node, AstNode scope) {
  for (AstNode? p = node; p != null; p = p.parent) {
    if (identical(p, scope)) return true;
  }
  return false;
}

/// 循环体里跳出**本**循环的 `if (<cond>) ... break;`：then 分支是 `break;` 或以 `break;`
/// 收尾的块（不算嵌套循环 / switch 里的 break，也不算带标签跳到外层的 break）。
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
    if (last is BreakStatement && last.label == null) found.add(node);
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

void main() {
  test('判据自检：认得预算轮询，不误伤 fake 时钟循环与普通循环', () {
    const String src = '''
Future<void> a(bool Function() done) async {
  for (int i = 0; i < 20 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
Future<void> b(dynamic tester, bool Function() done) async {
  for (int round = 0; round < 200 && (round < 5 || !done()); round++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 20));
  }
}
Future<void> c(dynamic tester, bool Function() done) async {
  for (int i = 0; i < 20 && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}
Future<void> d(List<int> xs) async {
  for (int i = 0; i < xs.length; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
Future<void> _flush(dynamic tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
}
Future<void> e(dynamic tester, bool Function() ready) async {
  for (int i = 0; i < 80 && !ready(); i++) {
    await _flush(tester);
  }
}
Future<void> f(dynamic tester, bool Function() reached, dynamic proc) async {
  for (int i = 0; i < 40 && !reached(); i++) {
    await tester.sendKeyEvent(1);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  for (int i = 0; i < 200 && !proc.exited; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    proc.progress(i);
  }
  int quiet = 0;
  for (int round = 0; round < 30 && quiet < 2; round++) {
    await Future<void>.delayed(Duration.zero);
    quiet += await proc.sync();
  }
  List<int> rows = const <int>[];
  for (int i = 0; i < 200 && rows.isEmpty; i++) {
    await Future<void>.delayed(Duration.zero);
    rows = await proc.query();
  }
}
Future<void> g(dynamic tester, bool Function() done, List<int> xs) async {
  for (int i = 0; i < 20; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (done()) break;
  }
  for (int i = 0; 30 > i; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    if (done()) {
      break;
    }
  }
  for (int i = 0; 20 > i && !done(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  for (int i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  for (int i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
    for (final int x in xs) {
      if (x == i) break;
    }
  }
  for (int i = 0; i < 40; i++) {
    await tester.sendKeyEvent(1);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    if (done()) break;
  }
}
Future<void> h(dynamic tester, bool Function() done) async {
  int i = 0;
  while (i < 20 && !done()) { // HIT
    i++;
    await Future<void>.delayed(Duration.zero);
  }
  final Stopwatch sw = Stopwatch()..start();
  while (!done() && sw.elapsed < const Duration(seconds: 5)) { // HIT
    await Future<void>(() {});
  }
  final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) { // HIT
    await pumpEventQueue();
    if (done()) {
      print('done');
      break;
    }
  }
  do { // HIT
    await Future<void>.delayed(Duration.zero);
    done();
  } while (!done() && sw.elapsedMilliseconds < 5000);
  for (int i = 0; i < 20 && !done(); i++) { // HIT
    await Future<void>.delayed(Duration.zero);
    done();
  }
  while (!done()) {
    if (sw.elapsed > const Duration(seconds: 20)) throw StateError('hang');
    await Future<void>.delayed(Duration.zero);
  }
  while (sw.elapsed < const Duration(seconds: 1)) {
    await Future<void>.delayed(Duration.zero);
  }
  while (!done() && sw.elapsed < const Duration(seconds: 5)) {
    await Future<void>.delayed(Duration.zero);
    tester.poke();
  }
}
''';
    expect(roundCappedRealWaits(src), <int>[
      2,
      7,
      26,
      45,
      51,
      55,
      62,
      82,
      87,
      91,
      98,
      102,
    ]);
  });

  test('test/ 下没有轮数 / 墙钟预算封顶的真实时钟等待', () {
    final List<String> offenders = <String>[];
    for (final FileSystemEntity e in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String path = e.path.replaceAll(r'\', '/');
      for (final int line in roundCappedRealWaits(e.readAsStringSync())) {
        offenders.add('$path:$line');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '下列循环按轮数封顶地在真实时钟上等，满载会伪红。改用 untilListenable（有变化'
          '信号）/ pumpRealUntil（testWidgets）/ untilReal（其余），只看状态：\n'
          '${offenders.join('\n')}',
    );
  });
}
