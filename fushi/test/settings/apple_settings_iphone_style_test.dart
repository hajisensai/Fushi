import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/settings/glass_settings_renderer.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/settings/settings_schema_appearance.dart';
import 'package:fushi/src/settings/shell_style_preview.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:material_ui/material_ui.dart';

// Apple 设计系统的设置页以 iPhone「设置」为准（用户 2026-12-22「以 iphone 为准」）。

Widget _host(Widget child, {required bool apple}) => TranslationProvider(
  child: MaterialApp(
    theme: buildFushiThemeData(
      scheme: ColorScheme.fromSeed(seedColor: Colors.blue),
      textTheme: const TextTheme(),
      glassDesign: apple,
    ),
    home: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  test('外观页每组只放同一件事', () {
    final Map<String?, List<String>> groups = <String?, List<String>>{
      for (final SettingsSection s in buildAppearanceDestination().sections)
        s.id: <String>[for (final SettingsItem i in s.items) i.id],
    };
    expect(groups['appearance.section.reader_paper'], <String>[
      'appearance.reader_paper_light',
      'appearance.reader_paper_dark',
    ]);
    expect(
      groups['appearance.section.eink'],
      everyElement(startsWith('appearance.eink_')),
    );
    expect(
      groups['appearance.section.second_screen'],
      everyElement(startsWith('appearance.second_screen_')),
    );
    expect(
      groups['appearance.section.layout'],
      contains('appearance.shell_smooth_corners'),
    );
    expect(
      groups['appearance.section.interface']!.length,
      lessThanOrEqualTo(5),
    );
  });

  testWidgets('分类列表每行带彩色图标', (WidgetTester tester) async {
    final List<SettingsDestination> destinations = <SettingsDestination>[
      buildAppearanceDestination(),
    ];
    await tester.pumpWidget(
      _host(
        apple: true,
        SizedBox(
          width: 240,
          child: GlassSettingsSidebarList(
            destinations: destinations,
            selectedDestinationId: SettingsDestinationId.appearance,
            onDestinationSelected: (_) {},
          ),
        ),
      ),
    );
    final SettingsAppleCategoryIcon icon = tester.widget(
      find.byType(SettingsAppleCategoryIcon),
    );
    expect(icon.icon, destinations.single.icon);
    // 色块是正方形，不被列表行的行首最小宽度拉宽。
    final Size tile = tester.getSize(
      find.descendant(
        of: find.byType(SettingsAppleCategoryIcon),
        matching: find.byType(DecoratedBox),
      ),
    );
    expect(tile, const Size.square(20));
    expect(tester.takeException(), isNull);
  });

  for (final bool apple in <bool>[true, false]) {
    testWidgets('选中的预览块：apple=$apple', (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          apple: apple,
          ShellChoiceTile(
            label: 'A',
            preview: const SizedBox.expand(),
            selected: true,
            onTap: () {},
          ),
        ),
      );
      // Apple 只给示意图描边，不再铺卡底；Fushi 照旧是选中卡。
      expect(find.byType(FushiCard), apple ? findsNothing : findsOneWidget);
      if (apple) {
        final AnimatedContainer frame = tester.widget(
          // 第一个是外层行的按压底色，示意图的描边框在它里面。
          find.byType(AnimatedContainer).last,
        );
        final BoxDecoration box = frame.decoration! as BoxDecoration;
        expect(
          (box.border! as Border).top.color,
          Theme.of(tester.element(find.text('A'))).colorScheme.primary,
        );
      }
    });
  }
}
