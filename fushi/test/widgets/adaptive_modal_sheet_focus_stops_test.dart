import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

/// BUG-7007：窄屏玻璃弹层的外壳曾是一个看不见的 Tab 停靠点，停在上面按 Enter 没反应。
void main() {
  for (final bool expandable in <bool>[false, true]) {
    testWidgets('弹层里 Tab 只停在真正的控件上（expandable: $expandable）', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 800);
      addTearDown(tester.view.reset);
      final List<String> pressed = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: true,
          ).copyWith(platform: TargetPlatform.android),
          home: FushiGlassScope(
            child: Scaffold(
              body: Builder(
                builder: (BuildContext context) => TextButton(
                  autofocus: true,
                  onPressed: () => adaptiveModalSheet<void>(
                    context: context,
                    expandable: expandable,
                    builder: (BuildContext _) => Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        TextButton(
                          onPressed: () => pressed.add('close'),
                          child: const Text('close'),
                        ),
                        TextButton(
                          autofocus: true,
                          onPressed: () => pressed.add('confirm'),
                          child: const Text('confirm'),
                        ),
                      ],
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('confirm'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      // 绕两圈：每一站按 Enter 都要有反应，中间没有空站。
      for (int i = 0; i < 4; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
      }
      expect(pressed, <String>[
        'confirm',
        'close',
        'confirm',
        'close',
        'confirm',
      ]);
    });
  }
}
