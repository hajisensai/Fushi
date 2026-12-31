import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

bool _isBareVoidReturn(Statement stmt) => switch (stmt) {
  ReturnStatement(:final Expression? expression) => expression == null,
  Block(:final NodeList<Statement> statements) =>
    statements.length == 1 && _isBareVoidReturn(statements.single),
  _ => false,
};

/// [node] 为真时整个条件 [root] 必真：从 [node] 到 [root] 一路只经过括号与 `||`。
/// 经过 `&&` 或取反的不算（`相等 && 别的条件` 比中了也未必 return）。
bool _impliesCondition(AstNode node, Expression root) {
  for (AstNode? p = node; p != null; p = p.parent) {
    if (p == root) return true;
    final AstNode? up = p.parent;
    if (up is ParenthesizedExpression) continue;
    if (up is BinaryExpression && up.operator.lexeme == '||') continue;
    return false;
  }
  return false;
}

/// BUG-1049 的静态守卫：捕获目标的窗口选择器必须把 **Fushi 自己启动的游戏**当成
/// 已选中的那一项。
///
/// 用户实测：从 Fushi 启动游戏后点「捕获目标」条，弹出的窗口列表把游戏和一屏无关
/// 窗口平铺在一起、没有任何预选，等于让用户替 app 认它刚拉起来的进程。
///
/// 这条路径没法用 widget 测试可移植地覆盖：选择器首行就是 `Platform.isWindows` 门
/// （非 Windows CI 直接短路），窗口列表来自静态 `WindowCaptureChannel`，会话又是
/// 单例。故在源码层锁住修复结构。
///
/// **锚点为什么不写死方法名**：「列窗口给用户挑」与「挑完之后怎么处置」一度挤在
/// `_pickExternalWindow` 一个方法里；「附着到已在运行的游戏」（PR#724）要用同一份
/// 列表配另一种处置，选择器 UI 因此被提到独立的 `_showExternalWindowPicker`。守卫
/// 原先焊在 `_pickExternalWindow` 的方法体上，这次拆分一落地三条断言就整体飘进只剩
/// 处置逻辑的旧方法里，全部转红——看起来像功能坏了，实际是守卫塌了。所以两处窗口
/// 都改用**语义判据**认，拆分前后两种结构都守得住：
/// - 选择器 = 真的建了 `showAppDialog<ExternalWindowInfo>` 的那个方法；
/// - 处置 = 真的调 `_session.bindWindow(` 的那个方法。
/// 认不出来一律 `fail`，绝不静默锚到别处。
void main() {
  final DartSource source = DartSource.library(
    'lib/src/pages/implementations/texthooker_page.dart',
  );

  /// 候选方法名按「拆分后 → 拆分前」排，命中后还要用语义判据复核，序号本身不作数。
  const List<String> pickerCandidates = <String>[
    '_showExternalWindowPicker',
    '_pickExternalWindow',
  ];

  bool showsExternalWindowDialog(FunctionBody body) =>
      nodesOf<MethodInvocation>(body).any((MethodInvocation call) {
        if (call.methodName.name != 'showAppDialog') return false;
        final NodeList<TypeAnnotation>? args = call.typeArguments?.arguments;
        return args != null &&
            args.length == 1 &&
            args.single is NamedType &&
            (args.single as NamedType).name.lexeme == 'ExternalWindowInfo';
      });

  /// 窗口选择器 UI 所在方法的方法体（惰性求值：`expect` / `fail` 只能在 test 里调）。
  FunctionBody pickerBody() {
    for (final String name in pickerCandidates) {
      for (final AstNode decl in source.functionsNamed(name)) {
        final FunctionBody body = switch (decl) {
          MethodDeclaration() => decl.body,
          FunctionDeclaration() => decl.functionExpression.body,
          _ => fail('意外的声明类型：${decl.runtimeType}'),
        };
        if (showsExternalWindowDialog(body)) return body;
      }
    }
    fail(
      '找不到承载窗口选择器对话框（showAppDialog<ExternalWindowInfo>）的方法。'
      '候选方法：${pickerCandidates.join(' / ')}。'
      '选择器又被挪走了就把新方法名加进候选表，别删断言。',
    );
  }

  /// 「挑完窗口之后怎么处置」所在方法的方法体：绑定意图那一路。
  FunctionBody bindIntentBody() {
    final FunctionBody body = source.body('_pickExternalWindow');
    final bool callsBindWindow = nodesOf<MethodInvocation>(body).any(
      (MethodInvocation call) =>
          call.methodName.name == 'bindWindow' &&
          sameCode(receiverOf(call)?.toSource() ?? '', '_session'),
    );
    expect(
      callsBindWindow,
      isTrue,
      reason:
          '_pickExternalWindow 必须是把选择结果交给 bindWindow 的那一路，'
          '否则下面的 no-op 判据锚错了对象',
    );
    return body;
  }

  test('窗口列表按会话 gamePid 把当前游戏排到最前', () {
    final FunctionBody body = pickerBody();
    expect(
      nodesOf<Expression>(
        body,
      ).any((Expression e) => sameCode(e.toSource(), '_session.state.gamePid')),
      isTrue,
      reason: '会话已经知道自己启动的游戏 pid，选择器必须用上它',
    );
    // 列表是「命中 gamePid 的一段」+「其余」两段拼起来的，且命中的那段必须在前。
    // 断言关在 `ordered` 变量的初始化式里，不被同方法里其它 `window.pid == gamePid` 喂成假绿。
    final Expression orderedInit = variableInitializerIn(body, 'ordered');
    final String ordering = source.code(orderedInit);
    final int matching = ordering.indexOf('pid == gamePid');
    final int rest = ordering.indexOf('pid != gamePid');
    expect(
      matching,
      isNonNegative,
      reason: '排序语句里必须有一段按 `pid == gamePid` 挑出当前游戏的窗口',
    );
    expect(
      rest,
      isNonNegative,
      reason: '排序语句里必须有互补的一段按 `pid != gamePid` 收尾其余窗口',
    );
    expect(
      matching,
      lessThan(rest),
      reason: 'Fushi 启动的游戏窗口应排在列表最前，命中段必须拼在其余段之前',
    );
  });

  test('当前游戏那一项预置焦点（打开即选中、回车即绑）', () {
    // 只断言「出现过 autofocus:」不够：把它写成常量 false 或挂到无关那一行，
    // 焦点驱动照样丢。这里取实参表达式本身，要求它由会话认定的游戏 pid 决定。
    final List<Expression> values = namedArgumentNodes(
      pickerBody(),
      'autofocus',
    );
    expect(
      values,
      isNotEmpty,
      reason: 'BUG-1049：列表项必须有 autofocus，打开即落在正确窗口上、回车就绑',
    );
    expect(
      values.any((Expression v) => identifiersIn(v).contains('gamePid')),
      isTrue,
      reason:
          '预置焦点必须落在会话认定的游戏窗口那一行，而不是列表第一项或某个常量；'
          '实参现在是：${values.map((Expression v) => v.toSource()).join(' | ')}',
    );
  });

  test('选回已绑定的窗口是 no-op，不重启会话', () {
    // bindWindow 在捕获模式下会 startAttachedCapture 重启整条会话（launch 会话
    // 会退化成 attach，正在跑的 engine hook 与已收台词一起丢）。
    final FunctionBody body = bindIntentBody();
    // 判据是「和当前已绑定窗口的 hwnd 比中了就直接 return」，与写成局部变量还是
    // 直接读会话无关：`) return;` 与 `) { return; }` 两种落地形态都认。
    Expression? boundExpr;
    for (final IfStatement ifStmt in nodesOf<IfStatement>(body)) {
      if (!_isBareVoidReturn(ifStmt.thenStatement)) continue;
      for (final BinaryExpression bin in nodesOf<BinaryExpression>(
        ifStmt.expression,
      )) {
        if (bin.operator.lexeme != '==' ||
            !_impliesCondition(bin, ifStmt.expression)) {
          continue;
        }
        if (sameCode(bin.leftOperand.toSource(), 'picked.hwnd')) {
          boundExpr = bin.rightOperand;
          break;
        }
        if (sameCode(bin.rightOperand.toSource(), 'picked.hwnd')) {
          boundExpr = bin.leftOperand;
          break;
        }
      }
      if (boundExpr != null) break;
    }
    expect(
      boundExpr,
      isNotNull,
      reason: '选回已绑定窗口必须立刻 return，不能落到 _session.bindWindow(',
    );
    final Expression rhs = boundExpr!;
    bool readsSessionBound = sameCode(
      rhs.toSource(),
      '_session.state.boundWindow?.hwnd',
    );
    if (!readsSessionBound && rhs is SimpleIdentifier) {
      readsSessionBound = nodesOf<VariableDeclaration>(body).any(
        (VariableDeclaration v) =>
            v.name.lexeme == rhs.name &&
            v.initializer != null &&
            sameCode(
              v.initializer!.toSource(),
              '_session.state.boundWindow?.hwnd',
            ),
      );
    }
    expect(
      readsSessionBound,
      isTrue,
      reason:
          '比较的右侧必须真的是会话当前已绑定窗口的 hwnd，'
          '现在比的是 `${rhs.toSource()}`',
    );
  });
}
