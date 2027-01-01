import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// 条目菜单里收着一组动作的行（「编辑信息 ›」「排序 ›」「更多 ›」、工作台子菜单）。
const List<String> _clusterRows = <String>[
  'item_menu_workbench',
  'item_menu_edit_group',
  'item_menu_sort_group',
  'item_menu_more',
];

/// 让已打开的条目菜单露出 [label]：第一层就有则不动，否则逐个展开收着动作的行，
/// 停在有它的那一页。哪儿都没有时收回到第一层并返回 false——断言「菜单里没有这一项」
/// 要先调它，否则只证明了第一层没有。
Future<bool> revealItemMenuAction(WidgetTester tester, String label) async {
  if (find.text(label).evaluate().isNotEmpty) return true;
  for (final String key in _clusterRows) {
    final Finder row = find.byKey(ValueKey<String>(key));
    // 工作台可以有几行，也可以只是一个直接动作；只有子菜单行才展开。
    if (row.evaluate().length != 1 ||
        row.evaluate().single.widget.runtimeType.toString() !=
            '_ItemSubmenuRow') {
      continue;
    }
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    if (find.text(label).evaluate().isNotEmpty) return true;
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  }
  return false;
}
