// 单独 pump 顶层 tab 页的测试必须先把 shell tab 切到被测页（[showShellTabForTest]）。
//
// `BaseModuleTabPageState` 的子类按 `isShownToUser` 决定后台到达的库写入是立即上墙
// 还是攒到露出来再落（BUG-4895）：`shellTab` 非 null 时要求本 tab 是当前 shell tab，
// 而 [homeShellTabNotifier] 的初值是 `HomeTab.home`。不切过去，被测页在测试里永远
// 「不在眼前」——「pump 之后写库，再断言墙上没有某项」这类断言会空过（假绿），
// 「写库后应当出现」的断言会假红。产品里这些页只挂在自己的 tab 下，这是夹具前提。
//
// 判据按结构取：从 lib 里找出「State 继承 BaseModuleTabPageState<W>、并覆写
// `HomeTab get shellTab => HomeTab.X`」的页 W（X 不是 notifier 初值），再在 test 里
// 按 AST 找出每一处构造 W 的地方，要求**这一处**被 `showShellTabForTest(HomeTab.X)`
// 覆盖：从构造点往外，经过的某一层回调体（main / group / test / 辅助闭包）顶层有一句
// 无条件的 `setUp(() => showShellTabForTest(HomeTab.X))`（或 setUp 块体顶层的一句），
// 或者同一层顶层、排在构造点之前有一句无条件的 `showShellTabForTest(HomeTab.X)`。
// 构造写在 main 之外的辅助函数里时，调用它的测试在哪个作用域看不出来，按最严的要求：
// main 顶层的 setUp 必须覆盖。按文件判会漏掉「只放进某个 group 的 setUp、另一个
// group 照样直接 pump」。新增这类页或这类测试都自动纳入。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/control_dependence_scan.dart';
import '../helpers/source_guard.dart';

/// [node] 是不是一句（可带 await 的）`showShellTabForTest(HomeTab.<tab>)`。
bool _isShowCall(Expression node, String tab) {
  final Expression e = node is AwaitExpression ? node.expression : node;
  return e is MethodInvocation &&
      e.target == null &&
      e.methodName.name == 'showShellTabForTest' &&
      e.argumentList.arguments.length == 1 &&
      e.argumentList.arguments.single.toSource() == 'HomeTab.$tab';
}

/// 回调体 [body] 里一句无条件的 `showShellTabForTest(HomeTab.<tab>)`：表达式体就是它，
/// 或块体顶层的一条语句；[before] 非 null 时只认整条排在它之前的。
bool _bodyShows(FunctionBody body, String tab, {int? before}) {
  if (body is ExpressionFunctionBody) {
    return before == null && _isShowCall(body.expression, tab);
  }
  if (body is! BlockFunctionBody) return false;
  for (final Statement s in body.block.statements) {
    if (before != null && s.end > before) break;
    if (s is ExpressionStatement &&
        _isShowCall(s.expression, tab) &&
        controlDependencesOf(s.expression, within: body).isEmpty) {
      return true;
    }
  }
  return false;
}

/// 回调体 [scope] 顶层有一句 `setUp(<回调>)`，回调里无条件切到 [tab]。
bool _scopeSetsUp(FunctionBody scope, String tab) {
  if (scope is! BlockFunctionBody) return false;
  for (final Statement s in scope.block.statements) {
    if (s is! ExpressionStatement) continue;
    final Expression e = s.expression;
    if (e is! MethodInvocation ||
        e.target != null ||
        e.methodName.name != 'setUp' ||
        e.argumentList.arguments.isEmpty) {
      continue;
    }
    final Argument arg = e.argumentList.arguments.first;
    if (arg is FunctionExpression && _bodyShows(arg.body, tab)) return true;
  }
  return false;
}

/// [node] 是不是构造了 [widget]（`W(…)`、`W.named(…)`、`const W(…)`、`new W(…)`）。
bool _constructs(AstNode node, String widget) => switch (node) {
  InstanceCreationExpression(:final ConstructorName constructorName) =>
    constructorName.type.name.lexeme == widget,
  MethodInvocation(target: null, :final SimpleIdentifier methodName) =>
    methodName.name == widget,
  MethodInvocation(target: SimpleIdentifier(:final String name)) =>
    name == widget,
  _ => false,
};

class _ConstructionFinder extends RecursiveAstVisitor<void> {
  _ConstructionFinder(this.widget);

  final String widget;
  final List<AstNode> found = <AstNode>[];

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (_constructs(node, widget)) found.add(node);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_constructs(node, widget)) found.add(node);
    super.visitMethodInvocation(node);
  }
}

/// 构造点 [site] 有没有被切到 [tab] 覆盖（见文件头）。
bool _covered(AstNode site, String tab, FunctionBody? mainBody) {
  bool insideMain = false;
  for (AstNode? n = site.parent; n != null; n = n.parent) {
    if (n is! FunctionBody) continue;
    if (identical(n, mainBody)) insideMain = true;
    if (_scopeSetsUp(n, tab) || _bodyShows(n, tab, before: site.offset)) {
      return true;
    }
  }
  return !insideMain && mainBody != null && _scopeSetsUp(mainBody, tab);
}

void main() {
  /// [homeShellTabNotifier] 的初值（`HomeTab.<名>` 里的名）。
  String notifierInitialTab() {
    final String src = maskCommentsAndStrings(
      File('lib/src/models/home_tab.dart').readAsStringSync(),
    );
    final RegExpMatch? m = RegExp(
      r'homeShellTabNotifier\s*=\s*ValueNotifier<HomeTab>\(\s*HomeTab\.(\w+)',
    ).firstMatch(src);
    expect(m, isNotNull, reason: '找不到 homeShellTabNotifier 的初值');
    return m!.group(1)!;
  }

  /// lib 里覆写了 shellTab 的顶层 tab 页：widget 类名 → `HomeTab` 成员名。
  Map<String, String> shellTabPages() {
    final Map<String, String> pages = <String, String>{};
    final RegExp stateDecl = RegExp(
      r'class\s+\w+\s+extends\s+BaseModuleTabPageState<(\w+)>',
    );
    final RegExp shellTab = RegExp(
      r'HomeTab\s+get\s+shellTab\s*=>\s*HomeTab\.(\w+)\s*;',
    );
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String src = maskCommentsAndStrings(
        e.readAsStringSync().replaceAll('\r\n', '\n'),
      );
      for (final RegExpMatch decl in stateDecl.allMatches(src)) {
        final int open = src.indexOf('{', decl.end);
        if (open < 0) continue;
        final String body = methodBody(src, src.substring(decl.start, open));
        final RegExpMatch? tab = shellTab.firstMatch(body);
        if (tab != null) pages[decl.group(1)!] = tab.group(1)!;
      }
    }
    return pages;
  }

  test('单独 pump 顶层 tab 页的测试都经 showShellTabForTest 切到被测页的 tab', () {
    final String initial = notifierInitialTab();
    final Map<String, String> pages = shellTabPages()
      ..removeWhere((String _, String tab) => tab == initial);
    expect(
      pages,
      containsPair('HomeVideoPage', 'video'),
      reason: '解析不出视频库页的 shellTab，判据失效',
    );

    final Map<String, List<String>> missing = <String, List<String>>{};
    int covered = 0;
    for (final FileSystemEntity e in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String text = e.readAsStringSync();
      if (!pages.keys.any(text.contains)) continue;
      final CompilationUnit unit = parseDartUnit(text);
      final FunctionBody? mainBody = functionBodyNamed(unit, 'main');
      for (final MapEntry<String, String> page in pages.entries) {
        final _ConstructionFinder finder = _ConstructionFinder(page.key);
        unit.accept(finder);
        for (final AstNode site in finder.found) {
          covered++;
          if (_covered(site, page.value, mainBody)) continue;
          final int line = unit.lineInfo.getLocation(site.offset).lineNumber;
          (missing[page.key] ??= <String>[]).add(
            '${e.path.replaceAll(r'\', '/')}:$line',
          );
        }
      }
    }
    expect(covered, greaterThan(0), reason: '一个构造被测页的测试都没扫到，判据失效');
    expect(
      missing,
      isEmpty,
      reason:
          '这些构造点所在的作用域没有先 showShellTabForTest 切到被测页的 tab'
          '（被测页永远「不在眼前」，首帧之后的库写入不上墙）',
    );
  });
}
