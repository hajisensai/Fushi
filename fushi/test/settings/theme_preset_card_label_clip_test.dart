import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/settings/theme_preset_card.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

/// BUG-7083：名称与卡同宽（「跟随系统取色」），卡片按大圆角裁内容时首字下角被切掉。
void main() {
  testWidgets('主题卡的名称不被任何圆角裁切', (WidgetTester tester) async {
    final ColorScheme scheme = ColorScheme.fromSeed(seedColor: Colors.indigo);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: scheme,
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: false,
        ),
        builder: (BuildContext _, Widget? child) =>
            FushiGlassScope(child: child!),
        home: Scaffold(
          body: Center(
            child: FushiThemePresetCard(
              seed: Colors.indigo,
              scheme: scheme,
              label: '跟随系统取色',
              selected: false,
              onTap: () {},
            ),
          ),
        ),
      ),
    );
    final Iterable<Material> around = tester.widgetList<Material>(
      find.ancestor(
        of: find.text('跟随系统取色'),
        matching: find.descendant(
          of: find.byType(FushiThemePresetCard),
          matching: find.byType(Material),
        ),
      ),
    );
    expect(around, isNotEmpty);
    expect(around.map((Material m) => m.clipBehavior), everyElement(Clip.none));
  });
}
