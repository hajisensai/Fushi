import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

// 焦点驱动的 widget 测试用：不点坐标，聚焦控件再按 Enter。
//
// 被测页面的控件多半不暴露自己的 FocusNode（公共组件内部持有），这里按「焦点节点
// 挂在目标子树里」去找。

/// [target] 子树里能拿到键盘焦点的节点（禁用的控件没有）。
List<FocusNode> focusNodesIn(WidgetTester tester, Finder target) {
  final Element host = tester.element(target);
  bool inside(BuildContext? context) {
    if (context == null) return false;
    if (context == host) return true;
    bool found = false;
    context.visitAncestorElements((Element ancestor) {
      found = ancestor == host;
      return !found;
    });
    return found;
  }

  return <FocusNode>[
    for (final FocusNode node
        in FocusManager.instance.rootScope.traversalDescendants)
      if (inside(node.context)) node,
  ];
}

/// 聚焦 [node] 并按 Enter，再把按压 / 勾选动画走完。
Future<void> pressEnterOn(WidgetTester tester, FocusNode node) async {
  node.requestFocus();
  await tester.pump();
  expect(node.hasFocus, isTrue, reason: '$node 应能拿到焦点');
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// 聚焦 [target] 里的控件并按 Enter；[target] 里没有可聚焦的控件就判失败。
Future<void> activateByFocus(WidgetTester tester, Finder target) async {
  final List<FocusNode> nodes = focusNodesIn(tester, target);
  expect(nodes, isNotEmpty, reason: '$target 里没有可聚焦的控件');
  await pressEnterOn(tester, nodes.first);
}

/// 对着 [target] 把键盘能做的都做一遍（禁用的控件可能根本拿不到焦点，那就什么
/// 都不做）。用来断言「怎么按都不改变状态」。
Future<void> tryActivateByFocus(WidgetTester tester, Finder target) async {
  for (final FocusNode node in focusNodesIn(tester, target)) {
    await pressEnterOn(tester, node);
  }
}
