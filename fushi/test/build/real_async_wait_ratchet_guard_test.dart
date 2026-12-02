import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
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
/// 判据按语法树，三条同时成立才算：
/// 1. `for` 的条件是 `&&` 链、其中一项拿循环变量跟上限比（`i < N`）——轮数封顶；
/// 2. 循环体里有**真实时钟**等待：`tester.runAsync(...)`、`Future.delayed(...)`、`sleep(...)`，
///    或调用了同文件里含这些的函数（`_flush(tester)` 一类本地包装，往里看一层）；
/// 3. 循环体只是在等：没有交互 / 驱动动作（`tester.tap` / `sendKeyEvent` / `drag` …，或不带
///    `await` 的调用语句，如模拟进程的 `proc.progress(...)`）。带动作的是「一步步驱动直到到位」
///    的步进循环，每轮的结果由动作决定，不是在猜后台多久做完。
/// 只 `await tester.pump(...)` 的循环推进的是 fake 时钟，结果确定，不在其列。存量已全部
/// 改完，不留豁免表。
const Set<String> _realClockWaits = <String>{'runAsync', 'delayed', 'sleep'};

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
    for (final ForStatement s in finder.found)
      unit.lineInfo.getLocation(s.offset).lineNumber,
  ];
}

class _Finder extends RecursiveAstVisitor<void> {
  _Finder(this.waitFunctions);

  /// 同文件里含真实时钟等待的函数 / 方法名（循环体调它们也算在等真实时钟）。
  final Set<String> waitFunctions;
  final List<ForStatement> found = <ForStatement>[];

  @override
  void visitForStatement(ForStatement node) {
    final ForLoopParts parts = node.forLoopParts;
    if (parts is ForParts &&
        _isRoundCapped(parts) &&
        _waitsOnRealClock(node.body, waitFunctions) &&
        !_drivesSomething(node.body, waitFunctions)) {
      found.add(node);
    }
    super.visitForStatement(node);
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

bool _hasDirectRealWait(AstNode scope) =>
    _all<MethodInvocation>(scope).any(
      (MethodInvocation m) => _realClockWaits.contains(m.methodName.name),
    ) ||
    _all<InstanceCreationExpression>(scope).any(
      (InstanceCreationExpression c) =>
          c.constructorName.name?.name == 'delayed',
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
/// - `await` 了等待以外的调用，且结果不是原样 `=` 赋给变量（`changed += await d.sync()`
///   是一轮同步；`rows = await db.query()` 只是重查状态，仍算在等）。
bool _drivesSomething(Statement body, Set<String> waitFunctions) =>
    _all<MethodInvocation>(
      body,
    ).any((MethodInvocation m) => _interactions.contains(m.methodName.name)) ||
    _all<ExpressionStatement>(body).any((ExpressionStatement s) {
      final Expression e = s.expression;
      return e is MethodInvocation || e is FunctionExpressionInvocation;
    }) ||
    _all<AwaitExpression>(body).any((AwaitExpression a) {
      final Expression e = a.expression;
      final String? name = switch (e) {
        MethodInvocation() => e.methodName.name,
        FunctionExpressionInvocation() => '',
        _ => null,
      };
      if (name == null ||
          _realClockWaits.contains(name) ||
          _fakeClockSteps.contains(name) ||
          waitFunctions.contains(name)) {
        return false;
      }
      final AstNode? parent = a.parent;
      return !(parent is AssignmentExpression &&
          parent.operator.lexeme == '=' &&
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

bool _isRoundCapped(ForParts parts) {
  final Expression? condition = parts.condition;
  if (condition == null) return false;
  final List<Expression> terms = _andChain(condition).toList();
  if (terms.length < 2) return false;
  final Set<String> loopVars = <String>{
    if (parts is ForPartsWithDeclarations)
      for (final VariableDeclaration v in parts.variables.variables)
        v.name.lexeme,
    for (final Expression u in parts.updaters)
      if (u case PostfixExpression(
        operand: SimpleIdentifier(:final String name),
      ))
        name
      else if (u case PrefixExpression(
        operand: SimpleIdentifier(:final String name),
      ))
        name,
  };
  return terms.any(
    (Expression t) =>
        t is BinaryExpression &&
        (t.operator.lexeme == '<' || t.operator.lexeme == '<=') &&
        t.leftOperand is SimpleIdentifier &&
        loopVars.contains((t.leftOperand as SimpleIdentifier).name),
  );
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
''';
    expect(roundCappedRealWaits(src), <int>[2, 7, 26, 45]);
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
