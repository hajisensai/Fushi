// Apple（Cupertino）设计系统里换成 liquid_glass_widgets 1.30 库组件的公共件
// （用户 2026-12-16「液态玻璃新组件都用」）：分组跟随内容层，控件跟随设计系统，
// 表面风格跟画质档位（唯一判据 glassMaterialOf）。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiColorSwatch, FushiColorSwatchShape, FushiColorWell;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassColorWell, GlassSurfaceStyle, SliverGlassGroupedSection;
import 'package:material_ui/material_ui.dart';

ThemeData _theme({
  required bool apple,
  bool eink = false,
  FushiGlassMaterial glass = FushiGlassMaterial.premium,
}) => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: apple ? glass : FushiGlassMaterial.off,
  glassDesign: apple,
  eink: eink,
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  required bool apple,
  bool eink = false,
  FushiGlassMaterial glass = FushiGlassMaterial.premium,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: _theme(apple: apple, glass: glass, eink: eink),
      home: FushiGlassScope(child: Scaffold(body: child)),
    ),
  );
  await tester.pump();
}

void main() {
  late bool Function() originalShaderSupport;
  setUp(() {
    originalShaderSupport = debugShaderFilterSupported;
    debugShaderFilterSupported = () => true;
  });
  tearDown(() => debugShaderFilterSupported = originalShaderSupport);

  group('SliverFushiGroupedList', () {
    Widget list() => CustomScrollView(
      slivers: <Widget>[
        SliverFushiGroupedList(
          itemCount: 200,
          itemMargin: const EdgeInsets.symmetric(horizontal: 16),
          separatorIndent: 64,
          itemBuilder: (BuildContext context, int index) =>
              SizedBox(height: 56, child: Center(child: Text('row $index'))),
        ),
      ],
    );

    for (final bool apple in <bool>[true, false]) {
      testWidgets(
        '${apple ? 'Apple' : 'Fushi'}：库 SliverGlassGroupedSection（实色卡、懒建、separator 起点）',
        (WidgetTester tester) async {
          await _pump(tester, list(), apple: apple);
          final SliverGlassGroupedSection section = tester
              .widget<SliverGlassGroupedSection>(
                find.byType(SliverGlassGroupedSection),
              );
          expect(section.surfaceStyle, GlassSurfaceStyle.solid);
          expect(section.dividerIndent, 64);
          expect(
            section.color,
            appleColorsOf(
              tester.element(find.byType(CustomScrollView)),
            ).secondaryGroupedBackground,
          );
          expect(find.byType(FushiGroupedListItem), findsNothing);
          expect(find.text('row 0'), findsOneWidget);
          // 懒建：屏外的行不建。
          expect(find.text('row 199'), findsNothing);
        },
      );
    }
    testWidgets('墨水屏：每行一张分段卡，不出现库的分组 sliver', (WidgetTester tester) async {
      await _pump(tester, list(), apple: false, eink: true);
      expect(find.byType(SliverGlassGroupedSection), findsNothing);
      expect(find.byType(FushiGroupedListItem), findsWidgets);
      expect(find.text('row 0'), findsOneWidget);
    });
  });

  group('FushiColorWell', () {
    Widget row(VoidCallback onTap) => Center(
      child: InkWell(
        onTap: onTap,
        child: const Padding(
          padding: EdgeInsets.all(8),
          child: FushiColorWell(color: Color(0xFFE53935), size: 28),
        ),
      ),
    );

    testWidgets('Apple：库 GlassColorWell 只做指示（不抢焦点、点按交给所在行）', (
      WidgetTester tester,
    ) async {
      int taps = 0;
      await _pump(tester, row(() => taps++), apple: true);
      final GlassColorWell well = tester.widget<GlassColorWell>(
        find.byType(GlassColorWell),
      );
      expect(well.color, const Color(0xFFE53935));
      expect(well.showGlassPlatter, isFalse);
      expect(well.onPressed, isNull);
      expect(find.byType(FushiColorSwatch), findsNothing);
      await tester.tap(find.byType(GlassColorWell));
      await tester.pump();
      expect(taps, 1);
    });

    testWidgets('MD3：仍是 FushiColorSwatch 色样', (WidgetTester tester) async {
      await _pump(tester, row(() {}), apple: false);
      expect(find.byType(GlassColorWell), findsNothing);
      final FushiColorSwatch swatch = tester.widget<FushiColorSwatch>(
        find.byType(FushiColorSwatch),
      );
      expect(swatch.size, 28);
      expect(swatch.shape, FushiColorSwatchShape.dot);
    });
  });
}
