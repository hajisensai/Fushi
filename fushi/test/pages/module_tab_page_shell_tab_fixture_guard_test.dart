// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/test/**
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
// 覆盖，按回调体的角色认两种写法：
// - 从构造点往外经过的某一层**声明体**（main 体或 `group` 回调体）顶层有一句无条件的
//   `setUp(() => showShellTabForTest(HomeTab.X))`（或 setUp 块体顶层的一句）；
// - 构造点所在的**用例体**（`test` / `testWidgets` 回调体）或 `setUp` 回调体顶层、
//   排在构造点之前有一句无条件的 `showShellTabForTest(HomeTab.X)`。
// 只认这两种：`showShellTabForTest` 内部 `addTearDown`，只能在用例 / setUp 运行期间
// 调；直接写在 main / group 体里是声明期调用，会在加载测试文件时抛。setUp 只能在
// 声明期注册，写进用例体同样会抛。辅助闭包 / 辅助函数何时被谁调看不出来，既不算
// 覆盖也不挡路，继续往外找。构造写在 main 之外的辅助函数里时，调用它的测试在哪个
// 作用域看不出来，按最严的要求：main 顶层的 setUp 必须覆盖。按文件判会漏掉「只放进
// 某个 group 的 setUp、另一个 group 照样直接 pump」。新增这类页或这类测试都自动纳入。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/control_dependence_scan.dart';
import '../helpers/dart_decl_ast.dart' show nodesOf, variableInitializerIn;

/// [node] 是不是一句（可带 await 的）`showShellTabForTest(HomeTab.<tab>)`。
bool _isShowCall(Expression node, String tab) {
  final Expression e = node is AwaitExpression ? node.expression : node;
  return e is MethodInvocation &&
      isBareCall(e) &&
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
        !isBareCall(e) ||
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
  MethodInvocation(realTarget: null, :final SimpleIdentifier methodName) =>
    methodName.name == widget,
  MethodInvocation(realTarget: SimpleIdentifier(:final String name)) =>
    name == widget,
  _ => false,
};

/// `HomeTab.<名>` 的名；别的表达式返回 null。
String? _homeTabMemberOf(Expression e) => switch (e) {
  PrefixedIdentifier(
    prefix: SimpleIdentifier(name: 'HomeTab'),
    :final SimpleIdentifier identifier,
  ) =>
    identifier.name,
  _ => null,
};

/// 恰好一个位置实参、且是 `HomeTab.<名>` 时取名。
String? _homeTabMember(ArgumentList args) =>
    args.arguments.length == 1 && args.arguments.single is! NamedArgument
    ? _homeTabMemberOf(args.arguments.single.argumentExpression)
    : null;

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

/// 回调体在 flutter_test 声明结构里的角色。
enum _BodyRole {
  /// main 体或 `group` 回调体：声明期执行，只能注册 setUp / 用例。
  declaration,

  /// `test` / `testWidgets` 回调体：用例运行期执行。
  testCase,

  /// `setUp` 回调体：每个用例运行前执行。
  setUp,

  /// 别的闭包 / 局部函数：何时被谁调看不出来。
  other,
}

const Set<String> _testCaseFunctions = <String>{'test', 'testWidgets'};

/// [body] 的角色：看它是不是直接作为实参交给 `group` / `test` / `testWidgets` /
/// `setUp` 的函数字面量，或就是 main 体。
_BodyRole _roleOf(FunctionBody body, FunctionBody? mainBody) {
  if (identical(body, mainBody)) return _BodyRole.declaration;
  final AstNode? fn = body.parent;
  if (fn is! FunctionExpression) return _BodyRole.other;
  AstNode? arg = fn.parent;
  if (arg is NamedArgument) arg = arg.parent;
  final AstNode? call = arg is ArgumentList ? arg.parent : null;
  if (call is! MethodInvocation || !isBareCall(call)) return _BodyRole.other;
  final String name = call.methodName.name;
  if (name == 'group') return _BodyRole.declaration;
  if (name == 'setUp') return _BodyRole.setUp;
  if (_testCaseFunctions.contains(name)) return _BodyRole.testCase;
  return _BodyRole.other;
}

/// 构造点 [site] 有没有被切到 [tab] 覆盖（见文件头）。
bool _covered(AstNode site, String tab, FunctionBody? mainBody) {
  bool insideMain = false;
  for (AstNode? n = site.parent; n != null; n = n.parent) {
    if (n is! FunctionBody) continue;
    if (identical(n, mainBody)) insideMain = true;
    final bool hit = switch (_roleOf(n, mainBody)) {
      _BodyRole.declaration => _scopeSetsUp(n, tab),
      _BodyRole.testCase ||
      _BodyRole.setUp => _bodyShows(n, tab, before: site.offset),
      _BodyRole.other => false,
    };
    if (hit) return true;
  }
  return !insideMain && mainBody != null && _scopeSetsUp(mainBody, tab);
}

/// [source] 里构造 [page]（切到 `HomeTab.<tab>`）的每一处：行号 → 是否被覆盖。
List<(int, bool)> _constructionSites(String source, String page, String tab) {
  final CompilationUnit unit = parseDartUnit(source);
  final FunctionBody? mainBody = functionBodyNamed(unit, 'main');
  final _ConstructionFinder finder = _ConstructionFinder(page);
  unit.accept(finder);
  return <(int, bool)>[
    for (final AstNode site in finder.found)
      (
        unit.lineInfo.getLocation(site.offset).lineNumber,
        _covered(site, tab, mainBody),
      ),
  ];
}

void main() {
  group('判据自检', () {
    /// 只有一处构造时它是否被判成覆盖。
    bool coveredIn(String source) {
      final List<(int, bool)> sites = _constructionSites(
        source,
        'HomeVideoPage',
        'video',
      );
      expect(sites, hasLength(1), reason: source);
      return sites.single.$2;
    }

    const String show = 'showShellTabForTest(HomeTab.video)';
    const String pump = 'await tester.pumpWidget(const HomeVideoPage());';

    test('认：声明体里的 setUp、用例体 / setUp 体里构造之前的直接调用', () {
      for (final String source in <String>[
        'void main() { setUp(() => $show); testWidgets("t", (tester) async { $pump }); }',
        'void main() { setUp(() { $show; }); testWidgets("t", (tester) async { $pump }); }',
        'void main() { group("g", () { setUp(() => $show); testWidgets("t", (tester) async { $pump }); }); }',
        'void main() { testWidgets("t", (tester) async { $show; $pump }); }',
        'void main() { testWidgets("t", (tester) async { $show; await run(() => tester.pumpWidget(const HomeVideoPage())); }); }',
        'late Widget w; void main() { setUp(() { $show; w = const HomeVideoPage(); }); }',
        'Widget build() => const HomeVideoPage(); void main() { setUp(() => $show); }',
      ]) {
        expect(coveredIn(source), isTrue, reason: source);
      }
    });

    test('不认：main / group 体里直接调（声明期 addTearDown 会抛）', () {
      for (final String source in <String>[
        'void main() { $show; testWidgets("t", (tester) async { $pump }); }',
        'void main() { group("g", () { $show; testWidgets("t", (tester) async { $pump }); }); }',
      ]) {
        expect(coveredIn(source), isFalse, reason: source);
      }
    });

    test('不认：用例体里注册 setUp、构造之后才切、有条件地切、辅助闭包里切、别的 group 的 setUp', () {
      for (final String source in <String>[
        'void main() { testWidgets("t", (tester) async { setUp(() => $show); $pump }); }',
        'void main() { testWidgets("t", (tester) async { $pump $show; }); }',
        'void main() { testWidgets("t", (tester) async { if (c) $show; $pump }); }',
        'void main() { Future<void> go(WidgetTester tester) async { $show; $pump } testWidgets("t", go); }',
        'void main() { group("a", () { setUp(() => $show); }); group("b", () { testWidgets("t", (tester) async { $pump }); }); }',
        'Widget build() => const HomeVideoPage(); void main() { group("g", () { setUp(() => $show); }); }',
      ]) {
        expect(coveredIn(source), isFalse, reason: source);
      }
    });
  });

  /// [homeShellTabNotifier] 的初值（`HomeTab.<名>` 里的名），按语法树取构造实参。
  String notifierInitialTab() {
    final Expression init = variableInitializerIn(
      parseDartUnit(File('lib/src/models/home_tab.dart').readAsStringSync()),
      'homeShellTabNotifier',
    );
    final String? tab = switch (init) {
      InstanceCreationExpression(:final ArgumentList argumentList) ||
      MethodInvocation(
        :final ArgumentList argumentList,
      ) => _homeTabMember(argumentList),
      _ => null,
    };
    expect(tab, isNotNull, reason: '找不到 homeShellTabNotifier 的初值：$init');
    return tab!;
  }

  /// lib 里覆写了 shellTab 的顶层 tab 页：widget 类名 → `HomeTab` 成员名。
  /// 按语法树认「State 类 extends BaseModuleTabPageState<W>」与它的
  /// `HomeTab get shellTab => HomeTab.X;`，注释掉的声明不是 AST 节点。
  Map<String, String> shellTabPages() {
    final Map<String, String> pages = <String, String>{};
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String text = e.readAsStringSync();
      if (!text.contains('BaseModuleTabPageState')) continue;
      for (final ClassDeclaration c in nodesOf<ClassDeclaration>(
        parseDartUnit(text),
      )) {
        final NamedType? superclass = c.extendsClause?.superclass;
        final List<TypeAnnotation>? typeArgs =
            superclass?.typeArguments?.arguments;
        if (superclass?.name.lexeme != 'BaseModuleTabPageState' ||
            typeArgs == null ||
            typeArgs.length != 1 ||
            typeArgs.single is! NamedType) {
          continue;
        }
        for (final ClassMember m in c.body.members) {
          if (m is! MethodDeclaration ||
              !m.isGetter ||
              m.name.lexeme != 'shellTab') {
            continue;
          }
          final FunctionBody body = m.body;
          final String? tab = body is ExpressionFunctionBody
              ? _homeTabMemberOf(body.expression)
              : null;
          if (tab != null) {
            pages[(typeArgs.single as NamedType).name.lexeme] = tab;
          }
        }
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
      for (final MapEntry<String, String> page in pages.entries) {
        for (final (int line, bool ok) in _constructionSites(
          text,
          page.key,
          page.value,
        )) {
          covered++;
          if (ok) continue;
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
