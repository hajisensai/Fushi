// tests-for-changes: fushi/lib/**
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/ast_receiver.dart';
import '../../helpers/dart_decl_ast.dart';
import '../../helpers/design_predicate_scan.dart';

// 桌面右键 / 上下文菜单统一（反馈 FE1HAf43Nb / LfgX1EKRTa / 1gDCLJDr8C）。
//
// 同一类缺陷的三种显形：
//   1. 右键弹屏幕居中的面板 / 对话框，而不是指针处的菜单（插图册卡片）；
//   2. 菜单锚点由调用点自己 `Overlay.of(context)` + `globalToLocal` 算 RelativeRect，
//      算坐标的 Overlay 与菜单真正压进去的不是同一个、或中间隔着一层界面缩放时菜单
//      偏离指针（字幕查词卡片的「复制 / 全选」、查词弹窗的「搜索 / 复制」）；
//   3. 各页面自拼菜单项（裸文字 / 自绘 Row），右键菜单长得各不一样。
//
// 机制收口：
//   - `showFushiMenu` 只收 `positionBuilder`（锚点由菜单路由在它自己的 Overlay 里换算，
//     见 fushi_glass_overlays.dart「菜单锚点」节）——调用点已经**编译不过**算好的
//     RelativeRect，本守卫再钉住「lib/ 里不再手算 RelativeRect」；
//   - 文本选区菜单的锚点换算收进 `FushiTextContextMenu`（`textContextMenuAnchorsInOverlay`），
//     工具条控件只在 fushi_text_selection.dart 里构造；
//   - 右键入口（`ContextMenuTrigger.onInvoke` / `contextMenuInvoker(…)`）同步可达的
//     执行体里不许直接弹居中面板 / 对话框，除非它按 `activeContextMenuAnchor` 分流
//     （右键在指针处弹 `showFushiContextMenu` / `showMediaItemActions`，长按 / 键盘才走面板）；
//   - `showFushiContextMenu` 的菜单项只收 `FushiPopupMenuItem` / `PopupMenuDivider`（运行期
//     断言 + 本守卫对字面量列表的静态检查）。

const String _overlaysFile =
    'lib/src/utils/components/glass/fushi_glass_overlays.dart';
const String _textSelectionFile =
    'lib/src/utils/components/fushi_text_selection.dart';

/// 居中 / 底部的模态容器：右键入口直接弹它们 = 右键不在指针处出菜单。
const Set<String> _modalPresenters = <String>{
  'adaptiveModalSheet',
  'showAppDialog',
  'showModalBottomSheet',
  'showDialog',
  'showCupertinoModalPopup',
  'showFushiAppleSurface',
  'showAdaptiveDialogSurface',
};

/// 统一的指针处菜单出口：右键入口经它们弹菜单即合规（它们内部按右键锚点定位）。
const Set<String> _menuPresenters = <String>{
  'showFushiContextMenu',
  'showFushiActionMenu',
  'showFushiMenu',
  'showMediaItemActions',
  'showMusicActionMenu',
};

/// 居中 / 底部模态容器：上表的公共入口，加上各页面自起的 `show…Sheet` / `show…Dialog`
/// 包装（跨文件的包装函数不在本单元可达集里，只能按命名约定认）。
bool _isModalPresenter(String name) =>
    _modalPresenters.contains(name) ||
    RegExp(r'^show\w*(Sheet|Dialog)$').hasMatch(name);

/// 文本选区工具条控件：锚点按「Overlay 本地坐标」排版，只能经 `FushiTextContextMenu`
/// 换算后构造。
const Set<String> _textToolbars = <String>{
  'DesktopTextSelectionToolbar',
  'TextSelectionToolbar',
  'CupertinoAdaptiveTextSelectionToolbar',
  'CupertinoDesktopTextSelectionToolbar',
  'CupertinoTextSelectionToolbar',
  'AdaptiveTextSelectionToolbar',
};

/// 调用 / 构造的名字：`f(…)`、`A(…)`、`A.named(…)`、`new A(…)`。
String? _calleeName(AstNode node) => switch (node) {
  MethodInvocation() => node.methodName.name,
  InstanceCreationExpression() => node.constructorName.type.name.lexeme,
  _ => null,
};

ArgumentList? _argsOf(AstNode node) => switch (node) {
  MethodInvocation() => node.argumentList,
  InstanceCreationExpression() => node.argumentList,
  _ => null,
};

/// `A.named(…)` 在未解析语法树里是接收者为 `A` 的 [MethodInvocation]。
String? _constructedType(AstNode node) {
  if (node is InstanceCreationExpression) {
    return node.constructorName.type.name.lexeme;
  }
  if (node is MethodInvocation) {
    if (isBareCall(node)) return node.methodName.name;
    if (receiverOf(node) case SimpleIdentifier(:final String name)) return name;
  }
  return null;
}

Expression? _namedArg(ArgumentList args, String name) {
  for (final Argument a in args.arguments) {
    if (a is NamedArgument && a.name.lexeme == name) {
      return a.argumentExpression;
    }
  }
  return null;
}

/// 本编译单元里按名字索引的函数 / 方法体（同名多处一并收，保守）。
Map<String, List<AstNode>> _declarations(CompilationUnit unit) {
  final Map<String, List<AstNode>> decls = <String, List<AstNode>>{};
  for (final FunctionDeclaration f in nodesOf<FunctionDeclaration>(unit)) {
    decls
        .putIfAbsent(f.name.lexeme, () => <AstNode>[])
        .add(f.functionExpression);
  }
  for (final MethodDeclaration m in nodesOf<MethodDeclaration>(unit)) {
    decls.putIfAbsent(m.name.lexeme, () => <AstNode>[]).add(m.body);
  }
  return decls;
}

/// 从右键入口 [root] 出发、沿本单元内的同名声明（调用与函数引用）可达的节点。
List<AstNode> _reachable(AstNode root, Map<String, List<AstNode>> decls) {
  final List<AstNode> reached = <AstNode>[root];
  final Set<AstNode> seen = <AstNode>{root};
  for (int i = 0; i < reached.length && i < 64; i++) {
    for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(reached[i])) {
      final List<AstNode>? bodies = decls[id.name];
      if (bodies == null) continue;
      for (final AstNode body in bodies) {
        if (seen.add(body)) reached.add(body);
      }
    }
  }
  return reached;
}

/// 违规清单（`路径:行 说明`）。
List<String> contextMenuOffenders(String path, String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final List<String> offenders = <String>[];
  int lineOf(AstNode n) => unit.lineInfo.getLocation(n.offset).lineNumber;

  // 1. 手算 RelativeRect（菜单锚点只能交给 positionBuilder 族）。
  if (path != _overlaysFile) {
    for (final AstNode n in <AstNode>[
      ...nodesOf<MethodInvocation>(unit),
      ...nodesOf<InstanceCreationExpression>(unit),
      ...nodesOf<PrefixedIdentifier>(unit),
    ]) {
      final bool relative = switch (n) {
        PrefixedIdentifier() => n.prefix.name == 'RelativeRect',
        _ => _constructedType(n) == 'RelativeRect',
      };
      if (relative) {
        offenders.add(
          '$path:${lineOf(n)} 手算 RelativeRect — 菜单锚点用 '
          'fushiMenuAnchorPosition / fushiMenuBoxPosition / fushiMenuPointerPosition '
          '/ fushiMenuGlobalRectPosition，或右键直接 showFushiContextMenu',
        );
      }
    }
  }

  // 2. 文本选区工具条只在 fushi_text_selection.dart 里构造。
  if (path != _textSelectionFile) {
    for (final AstNode n in <AstNode>[
      ...nodesOf<MethodInvocation>(unit),
      ...nodesOf<InstanceCreationExpression>(unit),
    ]) {
      final String? type = _constructedType(n);
      if (type != null && _textToolbars.contains(type)) {
        offenders.add(
          '$path:${lineOf(n)} 直接构造 $type — 文本选区菜单走 FushiTextContextMenu'
          '（锚点在那里换算到菜单所在 Overlay）',
        );
      }
    }
  }

  // 3. 右键入口不直接弹居中面板 / 对话框。
  final Map<String, List<AstNode>> decls = _declarations(unit);
  final List<Expression> roots = <Expression>[];
  for (final AstNode n in <AstNode>[
    ...nodesOf<MethodInvocation>(unit),
    ...nodesOf<InstanceCreationExpression>(unit),
  ]) {
    final ArgumentList? args = _argsOf(n);
    if (args == null) continue;
    if (_constructedType(n) == 'ContextMenuTrigger') {
      final Expression? invoke = _namedArg(args, 'onInvoke');
      if (invoke != null) roots.add(invoke);
    } else if (n is MethodInvocation &&
        isBareCall(n) &&
        n.methodName.name == 'contextMenuInvoker' &&
        args.arguments.isNotEmpty) {
      roots.add(args.arguments.first.argumentExpression);
    }
  }
  for (final Expression root in roots) {
    final List<AstNode> reached = _reachable(root, decls);
    // 可达处读了右键锚点、或经统一菜单出口弹菜单的入口合规：菜单选中某项后再弹的
    // 确认框 / 编辑框是后续步骤，不是「右键弹居中面板」。
    final bool menuBased = reached.any(
      (AstNode r) =>
          nodesOf<SimpleIdentifier>(r).any(
            (SimpleIdentifier id) => id.name == 'activeContextMenuAnchor',
          ) ||
          nodesOf<MethodInvocation>(r).any(
            (MethodInvocation c) => _menuPresenters.contains(_calleeName(c)),
          ),
    );
    if (menuBased) continue;
    for (final AstNode r in reached) {
      for (final MethodInvocation call in nodesOf<MethodInvocation>(r)) {
        final String? name = _calleeName(call);
        if (name == null || !_isModalPresenter(name)) continue;
        offenders.add(
          '$path:${lineOf(root)} 右键入口直达 $name（第 ${lineOf(call)} 行）— '
          '右键在指针处弹统一右键菜单（showFushiActionMenu / showFushiContextMenu），'
          '长按 / 键盘才走面板',
        );
      }
    }
  }

  // 4. showFushiContextMenu 的字面量菜单项只收 FushiPopupMenuItem / PopupMenuDivider。
  for (final MethodInvocation call in nodesOf<MethodInvocation>(unit)) {
    if (call.methodName.name != 'showFushiContextMenu') continue;
    final Expression? items = _namedArg(call.argumentList, 'items');
    if (items is! ListLiteral) continue;
    for (final AstNode n in <AstNode>[
      ...nodesOf<MethodInvocation>(items),
      ...nodesOf<InstanceCreationExpression>(items),
    ]) {
      final String? type = _constructedType(n);
      if (type == 'PopupMenuItem' || type == 'CheckedPopupMenuItem') {
        offenders.add(
          '$path:${lineOf(n)} showFushiContextMenu 里的 $type — 右键菜单项用 '
          'FushiPopupMenuItem（图标 + 文字的统一菜单行）',
        );
      }
    }
  }
  return offenders.toSet().toList();
}

void main() {
  test('桌面右键 / 上下文菜单只走统一入口（锚点、容器、菜单项）', () {
    final Map<String, String> sources = readLibSources();
    final List<String> offenders = <String>[
      for (final String path in sources.keys)
        ...contextMenuOffenders(path, sources[path]!),
    ];
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  group('守卫自检', () {
    test('手算 RelativeRect 红，positionBuilder 绿', () {
      expect(
        contextMenuOffenders(
          'lib/src/pages/x.dart',
          'void f() => showFushiMenu(context: c, position: '
              'RelativeRect.fromRect(a, b), items: i);',
        ),
        hasLength(1),
      );
      expect(
        contextMenuOffenders(
          'lib/src/pages/x.dart',
          'void f() => showFushiMenu(context: c, positionBuilder: '
              'fushiMenuPointerPosition(p), items: i);',
        ),
        isEmpty,
      );
    });

    test('页面里直接构造文本工具条红', () {
      expect(
        contextMenuOffenders(
          'lib/src/pages/x.dart',
          'Widget f() => DesktopTextSelectionToolbar(anchor: a, children: c);',
        ),
        hasLength(1),
      );
    });

    test('右键入口经同文件方法直达居中面板红；按锚点分流绿', () {
      const String sheet = '''
Widget b() => ContextMenuTrigger(
  onInvoke: contextMenuInvoker(() => _menu()),
  child: c,
);
Future<void> _menu() async {
  await adaptiveModalSheet<void>(context: context, builder: b);
}
''';
      expect(contextMenuOffenders('lib/src/pages/x.dart', sheet), hasLength(1));
      const String tearOff = '''
Widget b() => ContextMenuTrigger(onInvoke: (Offset _) => _menu(), child: c);
void _menu() { showAppDialog<void>(context: context, builder: b); }
''';
      expect(
        contextMenuOffenders('lib/src/pages/x.dart', tearOff),
        hasLength(1),
      );
      const String aware = '''
Widget b() => ContextMenuTrigger(
  onInvoke: contextMenuInvoker(_menu),
  child: c,
);
Future<void> _menu() async {
  final Offset? p = activeContextMenuAnchor;
  if (p != null) {
    await showFushiContextMenu<int>(context: context, globalPosition: p, items: i);
  } else {
    await adaptiveModalSheet<void>(context: context, builder: b);
  }
}
''';
      expect(contextMenuOffenders('lib/src/pages/x.dart', aware), isEmpty);
    });

    test('showFushiContextMenu 里的裸 PopupMenuItem 红', () {
      expect(
        contextMenuOffenders(
          'lib/src/pages/x.dart',
          'void f() => showFushiContextMenu<int>(context: c, globalPosition: p, '
              'items: <PopupMenuEntry<int>>[PopupMenuItem<int>(value: 1, '
              'child: Text("a"))]);',
        ),
        hasLength(1),
      );
    });
  });
}
