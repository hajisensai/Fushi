// 维护者 2026-12-24 拍板（pr5496-look 选 a）：首页「复习」卡保留主题色铺底，其它
// 小组件卡一律中性。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final bool apple in <bool>[false, true]) {
    testWidgets('${apple ? 'Apple' : 'Fushi'}：tinted 卡用 primaryContainer 铺底，'
        '不带 tinted 的是中性卡面', (WidgetTester tester) async {
      final ColorScheme scheme = ColorScheme.fromSeed(seedColor: Colors.teal);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildFushiThemeData(
            scheme: scheme,
            textTheme: Typography.material2021().black,
            glassDesign: apple,
          ),
          builder: (BuildContext context, Widget? child) =>
              FushiGlassScope(child: child!),
          home: Scaffold(
            body: Column(
              children: <Widget>[
                for (final bool tinted in <bool>[true, false])
                  SizedBox(
                    key: ValueKey<bool>(tinted),
                    width: 300,
                    height: 180,
                    child: HomeWidgetFrame(
                      title: 'Review',
                      icon: Icons.repeat,
                      dense: false,
                      tinted: tinted,
                      child: const Text('body'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Color? fill(bool tinted) {
        final AnimatedContainer card = tester.widget<AnimatedContainer>(
          find
              .descendant(
                of: find.descendant(
                  of: find.byKey(ValueKey<bool>(tinted)),
                  matching: find.byType(HomeAppleWidgetCard),
                ),
                matching: find.byType(AnimatedContainer),
              )
              .first,
        );
        return (card.decoration! as ShapeDecoration).color;
      }

      final Color container = Theme.of(
        tester.element(find.byType(Scaffold)),
      ).colorScheme.primaryContainer;
      expect(fill(true), container);
      expect(fill(false), isNot(container));
    });
  }
}
