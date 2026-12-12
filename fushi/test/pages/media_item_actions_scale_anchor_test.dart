import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/media_item_dialog_page.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:material_ui/material_ui.dart';

/// BUG-6010：`showMediaItemActions` 的右键分支把窗口坐标原样交给菜单路由，由路由在自己
/// 所在的 Overlay 里换算（与 `showFushiMenu` 同一份 `fushiMenuOverlayLocalPosition`）。
/// 整体界面缩放 ≠ 1 时，菜单的一个角必须仍贴在指针的**窗口坐标**上；
/// 调用点自取 Overlay 换算（旧写法）或不换算都会偏出 `scale` 倍。
void main() {
  const Key menuKey = ValueKey<String>('probe-menu');

  Future<Rect> openAt(
    WidgetTester tester, {
    required double scale,
    required Offset pointer,
  }) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (BuildContext context, Widget? child) =>
            FushiAppUiScale(scale: scale, child: child!),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () => showMediaItemActions<void>(
                context: context,
                anchor: pointer,
                builder: (_) =>
                    const SizedBox(key: menuKey, width: 120, height: 80),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(menuKey), findsOneWidget);
    return tester.getRect(find.byKey(menuKey));
  }

  for (final double scale in <double>[1, 1.5, 0.75]) {
    testWidgets('scale $scale：右键菜单的左上角贴在指针窗口坐标上', (WidgetTester tester) async {
      const Offset pointer = Offset(300, 200);
      final Rect rect = await openAt(tester, scale: scale, pointer: pointer);
      expect(rect.topLeft.dx, closeTo(pointer.dx, 1.5));
      expect(rect.topLeft.dy, closeTo(pointer.dy, 1.5));
      expect(tester.takeException(), isNull);
    });
  }
}
