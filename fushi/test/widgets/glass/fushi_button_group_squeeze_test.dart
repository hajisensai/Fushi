import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';

// 反馈 orCq_DE1i7：按下右边的按钮，左边的「分享主题」被挤到比单行还窄、折成两行。
// 契约：按压反馈是按钮自己鼓起，组里谁的布局尺寸都不变。
void main() {
  Future<void> pumpGroup(
    WidgetTester tester, {
    required bool expanded,
    double width = 600,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: false,
        ),
        home: FushiGlassScope(
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FushiButtonGroup(
                    expanded: expanded,
                    children: <Widget>[
                      FushiFilledButton.tonal(
                        key: const ValueKey<String>('left'),
                        onPressed: () {},
                        child: const Text('分享主题'),
                      ),
                      FushiFilledButton.tonal(
                        key: const ValueKey<String>('right'),
                        onPressed: () {},
                        child: const Text('更多'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<TestGesture> pressRight(WidgetTester tester) async {
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey<String>('right'))),
    );
    // 弹簧走完（fast spatial 远短于 1 秒）。
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return gesture;
  }

  for (final bool expanded in <bool>[false, true]) {
    testWidgets('按住一颗按钮，组里两颗的尺寸都不变（expanded: $expanded）', (
      WidgetTester tester,
    ) async {
      await pumpGroup(tester, expanded: expanded);
      Size size(String key) =>
          tester.getSize(find.byKey(ValueKey<String>(key)));
      final Size left = size('left');
      final Size right = size('right');
      final TestGesture gesture = await pressRight(tester);
      expect(size('left'), left);
      expect(size('right'), right);
      await gesture.up();
      await tester.pump(const Duration(seconds: 1));
      expect(size('left'), left);
    });
  }

  testWidgets('撑满整行：放不下时等比收窄、不溢出', (WidgetTester tester) async {
    await pumpGroup(tester, expanded: true, width: 150);
    expect(tester.takeException(), isNull);
  });
}
