import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart'
    show appleColorsOf;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleRow, FushiM3eShape, kFushiMd3RowInset, kFushiMd3RowRadius;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiDialogScope;

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('pill selected shape renders a rounded inset highlight', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        FushiListItem(
          title: const Text('基础'),
          selected: true,
          selectedShape: FushiListItemSelectedShape.pill,
          onTap: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    final AnimatedContainer container = tester.widget<AnimatedContainer>(
      find.byType(AnimatedContainer),
    );
    final BoxDecoration decoration = container.decoration! as BoxDecoration;
    expect(decoration.borderRadius, isNotNull);
    expect(decoration.color, isNotNull);
    expect(container.margin, isNot(EdgeInsets.zero));

    final InkWell ink = tester.widget<InkWell>(find.byType(InkWell));
    expect(ink.borderRadius, isNotNull);
  });

  testWidgets('tonalPill 在 Apple 内容层也用柔和的 secondaryContainer，不铺强调色实底', (
    WidgetTester tester,
  ) async {
    late ColorScheme scheme;
    late Color accent;
    for (final FushiListItemSelectedShape shape in <FushiListItemSelectedShape>[
      FushiListItemSelectedShape.pill,
      FushiListItemSelectedShape.tonalPill,
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1A3DFF)),
            textTheme: Typography.material2021().black,
          ),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) {
                scheme = Theme.of(context).colorScheme;
                accent = appleColorsOf(context).accent;
                return FushiListItem(
                  title: const Text('検索'),
                  selected: true,
                  selectedShape: shape,
                  onTap: () {},
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final FushiAppleRow row = tester.widget<FushiAppleRow>(
        find.byType(FushiAppleRow),
      );
      expect(
        row.selectedBackground,
        shape == FushiListItemSelectedShape.pill
            ? accent
            : scheme.secondaryContainer,
      );
    }
  });

  testWidgets('对话框里 tonalPill 照样铺底，其余形状是菜单式选中（不铺底）', (
    WidgetTester tester,
  ) async {
    final ThemeData theme = buildFushiThemeData(
      scheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1A3DFF)),
      textTheme: Typography.material2021().black,
    );
    for (final FushiListItemSelectedShape shape
        in FushiListItemSelectedShape.values) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: FushiDialogScope(
              child: FushiListItem(
                title: const Text('検索'),
                selected: true,
                selectedShape: shape,
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FushiAppleRow>(find.byType(FushiAppleRow))
            .selectedBackground,
        shape == FushiListItemSelectedShape.tonalPill
            ? theme.colorScheme.secondaryContainer
            : Colors.transparent,
      );
    }
  });

  testWidgets('default fill shape uses a narrower rounded inset highlight', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        FushiListItem(title: const Text('基础'), selected: true, onTap: () {}),
      ),
    );
    await tester.pumpAndSettle();

    final AnimatedContainer container = tester.widget<AnimatedContainer>(
      find.byType(AnimatedContainer),
    );
    // fill 路径（2026-10-04 卡片 / 列表统一）：MD3 状态层与选中底是内缩的圆角
    // 块，只内缩 4（pill 内缩 8），不再顶到容器边。M3E（2026-10-05）：选中行
    // 形变到 corner-large 16，未选中 / 悬停仍是 12（kFushiMd3RowRadius）。
    final BoxDecoration decoration = container.decoration! as BoxDecoration;
    expect(
      decoration.borderRadius,
      const BorderRadius.all(Radius.circular(FushiM3eShape.listActive)),
    );
    expect(kFushiMd3RowRadius, 12);
    expect(
      container.margin,
      const EdgeInsets.symmetric(horizontal: kFushiMd3RowInset),
    );
  });
}
