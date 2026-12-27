import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_action_menu.dart';
import 'package:material_ui/material_ui.dart';

// 动作菜单的条数由调用方的数据决定（词典、合集……）：比屏幕长时要能滚，不能溢出。
void main() {
  testWidgets('长清单在矮窗口里可滚、不溢出', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () => showFushiActionMenu<int>(
                context: context,
                title: 'menu',
                actions: <FushiMenuAction<int>>[
                  for (int i = 0; i < 40; i++)
                    FushiMenuAction<int>(
                      value: i,
                      icon: Icons.book,
                      label: 'item $i',
                    ),
                ],
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.text('item 39'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('item 39').hitTestable(), findsOneWidget);
  });
}
