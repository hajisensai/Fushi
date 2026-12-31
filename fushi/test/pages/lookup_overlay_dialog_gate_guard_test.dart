// tests-for-changes: fushi/lib/**

import 'package:analyzer/dart/ast/ast.dart'
    show
        AstNode,
        BooleanLiteral,
        ClassDeclaration,
        ClassTypeAlias,
        CollectionElement,
        Comment,
        CompilationUnit,
        EmptyFunctionBody,
        Expression,
        ForElement,
        ForLoop,
        ForParts,
        FunctionBody,
        FunctionDeclaration,
        IfElement,
        InstanceCreationExpression,
        ListLiteral,
        MethodDeclaration,
        MethodInvocation,
        NamedArgument,
        NamedType,
        NodeList,
        PostfixExpression,
        PrefixedIdentifier,
        PropertyAccess,
        SimpleIdentifier,
        SpreadElement,
        TypeAnnotation;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

/// TODO-2584：「查词浮层子项必须接对话框隐藏计数」这条缝的**收口守卫**。
///
/// 历史上同一条缝被分三次发现、每次只补一处，因为每次都拿「当次症状的判据」划范围：
/// - BUG-797 / BUG-1040 修弹窗层（`parkedPopupLayer` 的 `visible`），判据是「**平台视图
///   airspace**」；
/// - BUG-1327 修整屏 dismiss barrier（`shouldShowLookupDismissBarrier`），判据是
///   「**命中测试**」；
/// - BUG-1364 修搜索期占位卡——它既不是平台视图也不是 barrier，前两次的视野都不覆盖它。
///
/// 三个判据互不包含，中间必然漏缝。本守卫改用一个**与症状无关**的判据：
///
///   查词浮层 `Stack` 的**每一个直接子项**，都必须能顺着调用链走到对话框隐藏计数
///   （`_popupHidingDialogDepth` / `lookupPopupHiddenByDialog`）。
///
/// 「能走到」是真的顺着源码语法树求出来的（下面的不动点），不是白名单：
/// 1. 宿主集合由**正向规则**发现——`lib/` 下所有 `with DictionaryPageMixin` 的文件。
///    新加宿主自动进范围，且与「被守的子项集合」无关（不是取反算出来的，不会因为被测
///    范围放宽就缩成空集）。
/// 2. 每个宿主里，浮层 children 列表用**结构锚点**定位：包含 `…entries.length; i++)`
///    这个弹窗层循环的那个 `<Widget>[...]` 列表字面量（每个浮层的存在理由就是画弹窗层）。
/// 3. 按 AST 遍历列表顶层元素，逐个判定：要么它的 `if` 条件引用了计数，要么它调用的
///    构造/方法在不动点里被判为「可达计数」。都不是就红。
///
/// 不用编译期约束（例如让子项走一个必须传入计数的公共基类）的理由：这些子项**必须**用
/// 两套互斥的让位机制——原生平台视图（弹窗层 WebView）无视 `Opacity`/`IgnorePointer`，
/// 只能靠 [parkedPopupLayer] 停到屏外；纯 Flutter 子项（占位卡 / barrier）反过来不能停
/// 屏外（会改变布局槽位），只能 `Visibility` / 不挂。一个"必传计数"的公共基类没法同时
/// 承载这两种让位语义，硬合会退化成"基类只存字段、让位仍靠各子类自觉"，守不住任何东西。
/// 真正的单一入口已经在 `DictionaryPageMixin` 里（PR#688 的占位卡改一处覆盖四宿主），
/// 本守卫钉的是**入口外面**那一层：宿主自己往 Stack 里塞的东西。
///
/// 反例（本守卫必须红）：往任一宿主的浮层 Stack 里加一个不接计数的新子项。
/// 变异实测记录见 PR 描述。
// ---------------------------------------------------------------------------
// 判据里唯一的"魔法字符串"：对话框隐藏计数自身的两个名字。
// ---------------------------------------------------------------------------

/// 计数的私有字段名（`DictionaryPageMixin` 内部）与它的 `@protected` 读取器。
/// 子项的让位条件必须最终引用其中之一。
const Set<String> _kGateTokens = <String>{
  '_popupHidingDialogDepth',
  'lookupPopupHiddenByDialog',
};

/// 必须被发现到的已知宿主（防守卫塌成空集 / 静默漏扫）。
/// 只作**下界**：新宿主自动进范围，不需要往这里加。
const List<String> _kKnownHosts = <String>[
  'lib/src/media/audiobook/floating_lyric_lookup_host.dart',
  'lib/src/pages/implementations/home_dictionary_page.dart',
  'lib/src/pages/implementations/popup_dictionary_page.dart',
  'lib/src/pages/implementations/texthooker_page.dart',
  'lib/src/pages/implementations/video_fushi_page.dart',
];

const String _kMixinPath =
    'lib/src/pages/implementations/dictionary_page_mixin.dart';
const String _kPopupLayerPath =
    'lib/src/pages/implementations/dictionary_popup_layer.dart';

bool _mixesInDictionaryPageMixin(CompilationUnit unit) {
  bool hasMixin(NodeList<NamedType>? types) =>
      types?.any((NamedType t) => t.name.lexeme == 'DictionaryPageMixin') ??
      false;
  for (final ClassDeclaration cls in nodesOf<ClassDeclaration>(unit)) {
    if (hasMixin(cls.withClause?.mixinTypes)) return true;
  }
  for (final ClassTypeAlias alias in nodesOf<ClassTypeAlias>(unit)) {
    if (hasMixin(alias.withClause.mixinTypes)) return true;
  }
  return false;
}

/// `lib/` 下所有 `with DictionaryPageMixin` 的文件（正斜杠相对路径，已排序）。
List<String> _discoverHosts() {
  final List<String> hits = <String>[];
  for (final SourceFile e in dartSourcesUnder('lib')) {
    if (!e.text.contains('DictionaryPageMixin')) continue;
    if (!_mixesInDictionaryPageMixin(e.unit)) continue;
    hits.add(e.path);
  }
  hits.sort();
  return hits;
}

bool _isWidgetOrWidgetListType(TypeAnnotation? type) {
  if (type is! NamedType) return false;
  final String name = type.name.lexeme;
  if (name == 'Widget') return true;
  if (name != 'List') return false;
  final NodeList<TypeAnnotation>? args = type.typeArguments?.arguments;
  if (args == null || args.length != 1) return false;
  final TypeAnnotation inner = args.single;
  return inner is NamedType && inner.name.lexeme == 'Widget';
}

/// 名字 → `Widget` / `List<Widget>` 方法 / 函数体的 AST 节点。同名取首个声明。
Map<String, FunctionBody> _widgetMethodBodies(CompilationUnit unit) {
  final Map<String, FunctionBody> bodies = <String, FunctionBody>{};
  for (final MethodDeclaration m in nodesOf<MethodDeclaration>(unit)) {
    if (!_isWidgetOrWidgetListType(m.returnType)) continue;
    if (m.body is EmptyFunctionBody) continue;
    bodies.putIfAbsent(m.name.lexeme, () => m.body);
  }
  for (final FunctionDeclaration f in nodesOf<FunctionDeclaration>(unit)) {
    if (!_isWidgetOrWidgetListType(f.returnType)) continue;
    final FunctionBody body = f.functionExpression.body;
    if (body is EmptyFunctionBody) continue;
    bodies.putIfAbsent(f.name.lexeme, () => body);
  }
  return bodies;
}

bool _containsGateToken(AstNode scope) => nodesOf<SimpleIdentifier>(scope).any(
  (SimpleIdentifier id) =>
      id.thisOrAncestorOfType<Comment>() == null &&
      _kGateTokens.contains(id.name),
);

Iterable<String> _directCalleeNames(AstNode scope) sync* {
  for (final MethodInvocation call in nodesOf<MethodInvocation>(scope)) {
    if (isBareCall(call)) {
      yield call.methodName.name;
    }
  }
}

/// 不动点：方法体里直接出现计数 ⇒ 可达；调用了另一个可达的方法 ⇒ 也可达。
///
/// 这一步是本守卫**不是白名单**的关键：`_buildNestedPopupLayer` 这类宿主薄转发器之所以
/// 算过，是因为它真的调到了带计数的 `buildNestedPopupLayer`，而不是因为名字被登记过。
Set<String> _gateReachable(Map<String, FunctionBody> bodies) {
  final Set<String> reachable = <String>{
    for (final MapEntry<String, FunctionBody> e in bodies.entries)
      if (_containsGateToken(e.value)) e.key,
  };
  bool changed = true;
  while (changed) {
    changed = false;
    for (final MapEntry<String, FunctionBody> e in bodies.entries) {
      if (reachable.contains(e.key)) continue;
      for (final String callee in _directCalleeNames(e.value)) {
        if (callee == e.key || !reachable.contains(callee)) continue;
        reachable.add(e.key);
        changed = true;
        break;
      }
    }
  }
  return reachable;
}

bool _hasVisibleBoolArg(AstNode scope, bool expected) =>
    nodesOf<NamedArgument>(scope).any(
      (NamedArgument a) =>
          a.name.lexeme == 'visible' &&
          a.argumentExpression is BooleanLiteral &&
          (a.argumentExpression as BooleanLiteral).value == expected,
    );

/// 第二个不动点：**恒不可见**的层构建方法。
///
/// 为什么需要它：BUG-2039 ③ 的停驻 realm 层必须**一直留在树里**——把它从 children
/// 摘掉（对话框门就是干这个的）等于键背后的 WebView element 当帧销毁，下一次嵌套查词
/// 退回冷建，正是这层机制存在的理由。给它硬加一个对话框门是**反向**破坏。
///
/// 但它也不需要门：`parkedPopupLayer(visible: false, …)` 恒不可见、不参与命中测试、
/// 停在屏外 `screen.width + 8`，对话框打开时它本来就没在挡任何东西——「让位」这条
/// 不变式对它天然成立。
///
/// 判据仍然是**求出来的**而不是白名单：方法体里出现 `visible: false` 才算种子，
/// 出现任何 `visible: true` 一律出局；调用链沿裸调用传播，同样要求沿途
/// 没有 `visible: true`。把 `parkedRealmPopupLayer` 的 `visible: false` 改成 `true`，
/// 或者让它多铺一个可见层，这条路径当场断掉、宿主重新变红。
Set<String> _alwaysHiddenLayers(Map<String, FunctionBody> bodies) {
  bool clean(FunctionBody body) => !_hasVisibleBoolArg(body, true);
  final Set<String> hidden = <String>{
    for (final MapEntry<String, FunctionBody> e in bodies.entries)
      if (_hasVisibleBoolArg(e.value, false) && clean(e.value)) e.key,
  };
  bool changed = true;
  while (changed) {
    changed = false;
    for (final MapEntry<String, FunctionBody> e in bodies.entries) {
      if (hidden.contains(e.key) || !clean(e.value)) continue;
      for (final String callee in _directCalleeNames(e.value)) {
        if (callee == e.key || !hidden.contains(callee)) continue;
        hidden.add(e.key);
        changed = true;
        break;
      }
    }
  }
  return hidden;
}

bool _hasEntriesLengthAccess(AstNode scope) {
  for (final PropertyAccess p in nodesOf<PropertyAccess>(scope)) {
    if (p.propertyName.name != 'length') continue;
    final Expression? recv = receiverOf(p);
    final bool isEntries = switch (recv) {
      PrefixedIdentifier(:final SimpleIdentifier identifier) =>
        identifier.name == 'entries',
      PropertyAccess(:final SimpleIdentifier propertyName) =>
        propertyName.name == 'entries',
      _ => false,
    };
    if (isEntries) return true;
  }
  return false;
}

bool _isEntriesLengthLoop(ForLoop<AstNode> loop) {
  final Object parts = loop.forLoopParts;
  if (parts is! ForParts) return false;
  final Expression? cond = parts.condition;
  if (cond == null || !_hasEntriesLengthAccess(cond)) return false;
  return parts.updaters.any(
    (Expression u) =>
        u is PostfixExpression &&
        u.operator.lexeme == '++' &&
        u.operand is SimpleIdentifier &&
        (u.operand as SimpleIdentifier).name == 'i',
  );
}

bool _isWidgetListLiteral(ListLiteral list) {
  final NodeList<TypeAnnotation>? args = list.typeArguments?.arguments;
  if (args == null || args.length != 1) return false;
  final TypeAnnotation inner = args.single;
  return inner is NamedType && inner.name.lexeme == 'Widget';
}

/// 定位宿主的浮层 children 列表：包含弹窗层循环、且写成 `<Widget>[` 的列表字面量。
///
/// 只认显式 `<Widget>[`（五个宿主今天全是这个写法）。这既排掉了非 widget 列表里同名的
/// `.entries.length` 循环，也让"漏认"变成**红**而不是静默跳过：宿主一个都没匹配上会
/// 直接 fail，不会悄悄扫了 0 个子项还全绿。
List<ListLiteral> _overlayLists(CompilationUnit unit, String label) {
  final List<ListLiteral> lists = <ListLiteral>[];
  final Set<int> seenOffsets = <int>{};
  bool sawLoop = false;
  // 语句形态的循环（`children.add(...)` 逐层加）也算：它不在列表字面量里，
  // 直接 fail，不能静默漏掉那个浮层。
  for (final ForLoop<AstNode> loop in nodesOf<ForLoop<AstNode>>(unit)) {
    if (!_isEntriesLengthLoop(loop)) continue;
    sawLoop = true;
    final ListLiteral? list = loop.thisOrAncestorOfType<ListLiteral>();
    if (list == null) {
      fail('$label：弹窗层循环不在任何列表字面量里');
    }
    if (_isWidgetListLiteral(list) && seenOffsets.add(list.offset)) {
      lists.add(list);
    }
  }
  if (lists.isEmpty) {
    fail(
      '$label：找不到浮层 children 列表（包含 `…entries.length; i++)` 的 '
      '`<Widget>[` 字面量${sawLoop ? "；有循环但外层列表不是 `<Widget>[`" : ""}）。'
      '查词浮层的存在理由就是画弹窗层，找不到说明宿主结构变了——必须调整本守卫的锚点，'
      '而不是让它静默跳过这个宿主',
    );
  }
  return lists;
}

/// 一个顶层元素的判定结果。
class _ChildVerdict {
  const _ChildVerdict({required this.ok, required this.why});

  final bool ok;
  final String why;
}

String _leadingIdentifierName(Expression expr) => switch (expr) {
  MethodInvocation() =>
    isBareCall(expr)
        ? expr.methodName.name
        : switch (receiverOf(expr)) {
            SimpleIdentifier(:final String name) => name,
            _ => '<非标识符表达式>',
          },
  InstanceCreationExpression() => constructedNameOf(expr).type,
  SimpleIdentifier(:final String name) => name,
  PrefixedIdentifier(:final SimpleIdentifier prefix) => prefix.name,
  _ => '<非标识符表达式>',
};

/// 剥掉 `if (...)` / `for (...)` 头部，收集 `if` 条件，判定剩下的 widget 表达式。
_ChildVerdict _judgeChild(
  CollectionElement element,
  Set<String> reachable,
  Set<String> alwaysHidden,
) {
  final List<Expression> conditions = <Expression>[];
  CollectionElement current = element;
  while (true) {
    if (current is IfElement) {
      conditions.add(current.expression);
      current = current.thenElement;
      continue;
    }
    if (current is ForElement) {
      current = current.body;
      continue;
    }
    break;
  }
  for (final Expression cond in conditions) {
    if (_containsGateToken(cond)) {
      return const _ChildVerdict(ok: true, why: '显示条件引用了对话框隐藏计数');
    }
  }
  // 展开运算符是普通子项的写法之一，不是"非标识符表达式"：不剥掉它，任何
  // `...builderReturningLayers()` 都会被判成不可解析而恒红（实测踩到过）。
  final Expression? expr = switch (current) {
    SpreadElement(:final Expression expression) => expression,
    Expression() => current,
    _ => null,
  };
  final String name = expr == null ? '<非标识符表达式>' : _leadingIdentifierName(expr);
  if (reachable.contains(name)) {
    return _ChildVerdict(ok: true, why: '`$name` 顺调用链接到对话框隐藏计数');
  }
  if (alwaysHidden.contains(name)) {
    return _ChildVerdict(
      ok: true,
      why:
          '`$name` 铺的是恒不可见（`visible: false`）的屏外层：它不挡任何东西，'
          '而且**不能**被对话框门摘掉——摘掉 = 停驻的 WebView 当帧销毁',
    );
  }
  return _ChildVerdict(
    ok: false,
    why:
        '`$name` 既没在显示条件里引用对话框隐藏计数，'
        '其调用链也走不到 ${_kGateTokens.join(" / ")}，也不是恒不可见的屏外层',
  );
}

void main() {
  final DartSource mixinSource = DartSource.file(_kMixinPath);
  final Map<String, FunctionBody> mixinBodies = _widgetMethodBodies(
    mixinSource.unit,
  );
  // 共享层原语（`parkedRealmPopupLayer(s)` / `parkedPopupLayer` …）是顶层函数，
  // 住在 layer 文件里；不把它们并进方法表，恒不可见的判定就只能靠猜名字。
  final DartSource layerSource = DartSource.file(_kPopupLayerPath);
  final Map<String, FunctionBody> layerBodies = _widgetMethodBodies(
    layerSource.unit,
  );

  group('查词浮层子项 × 对话框隐藏计数（TODO-2584 收口守卫）', () {
    final List<String> hosts = _discoverHosts();

    test('宿主发现规则不得塌成空集', () {
      for (final String known in _kKnownHosts) {
        expect(
          hosts,
          contains(known),
          reason:
              '正向发现规则（`with DictionaryPageMixin`）漏掉了已知宿主 $known；'
              '守卫范围一旦缩水，后面每条断言都会静默变成"没什么可查"',
        );
      }
    });

    test('每个宿主的浮层 children 逐项都能走到对话框隐藏计数', () {
      int totalChildren = 0;
      final List<String> failures = <String>[];
      for (final String host in hosts) {
        final DartSource hostSource = DartSource.file(host);
        final CompilationUnit unit = hostSource.unit;
        final Map<String, FunctionBody> bodies = <String, FunctionBody>{
          ...layerBodies,
          ...mixinBodies,
          // 宿主自身的方法优先（薄转发器 `_buildNestedPopupLayer` 等同名覆盖）。
          ..._widgetMethodBodies(unit),
        };
        final Set<String> reachable = _gateReachable(bodies);
        final Set<String> alwaysHidden = _alwaysHiddenLayers(bodies);
        for (final ListLiteral list in _overlayLists(unit, host)) {
          final List<CollectionElement> children = list.elements;
          expect(children, isNotEmpty, reason: '$host：浮层 children 列表被切成空');
          totalChildren += children.length;
          for (final CollectionElement child in children) {
            final _ChildVerdict verdict = _judgeChild(
              child,
              reachable,
              alwaysHidden,
            );
            if (verdict.ok) continue;
            final String head = hostSource
                .code(child)
                .split('\n')
                .map((String l) => l.trim())
                .firstWhere(
                  (String l) => l.isNotEmpty,
                  orElse: () => child.toSource(),
                );
            failures.add('$host\n    子项: $head\n    原因: ${verdict.why}');
          }
        }
      }
      expect(
        failures,
        isEmpty,
        reason:
            '查词浮层子树整体排在 `showAppDialog` 推的路由之上（根 Overlay / 根 '
            'builder），对话框打开期间**每个**子项都必须让位——漏一个就是 BUG-797 / '
            '1040 / 1327 / 1364 再来一次。修法二选一：\n'
            '  ① 把子项收进 `DictionaryPageMixin` 的构建方法，在那里与 '
            '`_popupHidingDialogDepth == 0` 相与（占位卡 / 弹窗层的做法）；\n'
            '  ② 子项的显示条件里显式与 `!lookupPopupHiddenByDialog` 相与'
            '（barrier 的做法）。\n未通过项：\n${failures.join("\n")}',
      );
      expect(
        totalChildren,
        greaterThanOrEqualTo(10),
        reason:
            '五个宿主今天共 12 个浮层子项；切出的子项数骤降说明列表锚点漂了，'
            '守卫在对着空气跑',
      );
    });

    test('不动点真的解析出了两个共享构建方法（否则"可达"是假的）', () {
      final Set<String> reachable = _gateReachable(mixinBodies);
      expect(
        reachable,
        contains('buildNestedPopupLayer'),
        reason: '弹窗层构建方法必须自带 `_popupHidingDialogDepth` 判据',
      );
      expect(
        reachable,
        contains('buildPopupLoadingPlaceholder'),
        reason:
            '搜索期占位卡构建方法必须自带 `_popupHidingDialogDepth` 判据'
            '（BUG-1364）',
      );
    });

    test('恒不可见不动点真的解析出了停驻层（否则那条豁免是假的）', () {
      final Set<String> hidden = _alwaysHiddenLayers(<String, FunctionBody>{
        ...layerBodies,
        ...mixinBodies,
      });
      expect(
        hidden,
        contains('parkedRealmPopupLayer'),
        reason: '停驻层原语必须自带 `visible: false`——它是整条豁免的根据',
      );
      expect(
        hidden,
        contains('parkedRealmPopupLayers'),
        reason: '共享复数原语必须顺调用链继承「恒不可见」',
      );
      expect(
        hidden,
        contains('buildParkedRealmLayers'),
        reason: 'mixin 侧薄封装同上',
      );
      // 自校验：可见的弹窗层不许混进来，否则这条豁免就成了万能通行证。
      expect(
        hidden,
        isNot(contains('buildNestedPopupLayer')),
        reason: '真正会挡住对话框的可见层绝不能落进恒不可见集',
      );
      expect(hidden, isNot(contains('buildPopupLoadingPlaceholder')));
    });

    test('barrier 判据函数真的用了传进去的 hiddenByDialog', () {
      // 宿主侧只证明"计数被传进去了"，用没用得看被调函数自己——不补这条，
      // 把 `shouldShowLookupDismissBarrier` 的实现改成忽略该参数，上面全绿。
      final FunctionBody body = layerSource.body(
        'shouldShowLookupDismissBarrier',
      );
      expect(
        countExpressions(body, '!hiddenByDialog'),
        greaterThan(0),
        reason: 'BUG-1327：对话框打开时一律不挂 barrier',
      );
    });
  });
}
