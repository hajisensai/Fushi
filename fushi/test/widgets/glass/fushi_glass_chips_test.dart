import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

// 标签包装契约：MD3 下是原 Material chip；Apple 下标签是内容层实色胶囊（不是
// 玻璃）：可交互未选中 tertiaryFill、选中强调色实底 + 反色字、不画 M3 前导
// 对勾，可 Tab 聚焦、Enter 激活；纯展示标签是 systemFill 灰胶囊；界面里没有
// RawChip。

/// [text] 所在的可交互胶囊：库的实色 [GlassButton]。
Finder _pill(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(GlassButton));

Color? _pillColor(WidgetTester tester, String text) {
  final GlassButton button = tester.widget<GlassButton>(_pill(text));
  expect(button.surfaceStyle, GlassSurfaceStyle.solid, reason: '$text 是实色');
  return button.color;
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  required bool glass,
}) async {
  final ThemeData theme = buildFushiThemeData(
    scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
    textTheme: Typography.material2021().black,
    glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
    glassDesign: glass,
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: FushiGlassScope(
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _tabThenEnter(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  group('MD3 builds the original chips', () {
    testWidgets('ChoiceChip / FilterChip / ActionChip / InputChip / Chip', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        Wrap(
          children: <Widget>[
            FushiChoiceChip(
              label: const Text('choice'),
              selected: true,
              onSelected: (_) {},
            ),
            FushiFilterChip(label: const Text('filter'), onSelected: (_) {}),
            FushiActionChipControl(
              label: const Text('action'),
              onPressed: () {},
            ),
            FushiInputChip(label: const Text('input'), onPressed: () {}),
            const FushiChip(label: Text('plain')),
          ],
        ),
        glass: false,
      );
      expect(find.byType(ChoiceChip), findsOneWidget);
      expect(find.byType(FilterChip), findsOneWidget);
      expect(find.byType(ActionChip), findsOneWidget);
      expect(find.byType(InputChip), findsOneWidget);
      expect(find.byType(Chip), findsOneWidget);
      expect(find.byType(GlassChip), findsNothing);
    });
  });

  group('MD3 choice chip selected state is unmistakable', () {
    testWidgets('selected = tonal fill + leading check; opt-out respected', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        Wrap(
          children: <Widget>[
            FushiChoiceChip(
              key: const ValueKey<String>('selected'),
              label: const Text('selected'),
              selected: true,
              onSelected: (_) {},
            ),
            FushiChoiceChip(
              key: const ValueKey<String>('unselected'),
              label: const Text('unselected'),
              selected: false,
              onSelected: (_) {},
            ),
            FushiChoiceChip(
              key: const ValueKey<String>('opt-out'),
              label: const Text('opt-out'),
              selected: true,
              showCheckmark: false,
              onSelected: (_) {},
            ),
            FushiChoiceChip(
              key: const ValueKey<String>('avatar'),
              avatar: const Icon(Icons.star),
              label: const Text('avatar'),
              selected: true,
              onSelected: (_) {},
            ),
          ],
        ),
        glass: false,
      );
      ChoiceChip chip(String key) => tester.widget<ChoiceChip>(
        find.descendant(
          of: find.byKey(ValueKey<String>(key)),
          matching: find.byType(ChoiceChip),
        ),
      );
      // 全局 chipTheme 关了对勾，FushiChoiceChip 仍按 M3 filter chip 画前导对勾。
      expect(chip('selected').showCheckmark, isTrue);
      expect(chip('unselected').showCheckmark, isTrue);
      expect(chip('opt-out').showCheckmark, isFalse);
      // 有前导图标：对勾原位替换图标（不走 RawChip 的深色 scrim）。
      expect(chip('avatar').showCheckmark, isFalse);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('avatar')),
          matching: find.byKey(
            const ValueKey<String>('fushi-chip-leading-check'),
          ),
        ),
        findsOneWidget,
      );
      // 选中底是 tonal 容器（chipTheme.selectedColor = secondaryContainer）。
      final BuildContext ctx = tester.element(find.text('selected'));
      expect(
        ChipTheme.of(ctx).selectedColor,
        Theme.of(ctx).colorScheme.secondaryContainer,
      );
      // 选中时 RawChip 真把对勾画进前导槽：选中项比未选项宽出对勾槽。
      final double selectedWidth = tester
          .getSize(find.byKey(const ValueKey<String>('selected')))
          .width;
      final double optOutWidth = tester
          .getSize(find.byKey(const ValueKey<String>('opt-out')))
          .width;
      expect(selectedWidth, greaterThan(optOutWidth));
    });

    testWidgets('Tab + Enter selects with the check shown', (
      WidgetTester tester,
    ) async {
      bool selected = false;
      await _pump(
        tester,
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) =>
              FushiChoiceChip(
                label: const Text('toggle'),
                selected: selected,
                onSelected: (bool value) => setState(() => selected = value),
              ),
        ),
        glass: false,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(selected, isTrue);
      expect(
        tester.widget<ChoiceChip>(find.byType(ChoiceChip)).selected,
        isTrue,
      );
      expect(
        tester.widget<ChoiceChip>(find.byType(ChoiceChip)).showCheckmark,
        isTrue,
      );
    });
  });

  group('glass', () {
    testWidgets('renders solid Cupertino capsules, no Material chip / glass', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        Wrap(
          children: <Widget>[
            FushiChoiceChip(
              label: const Text('choice'),
              selected: true,
              onSelected: (_) {},
            ),
            FushiFilterChip(
              label: const Text('filter'),
              selected: true,
              onSelected: (_) {},
            ),
            FushiActionChipControl(
              label: const Text('action'),
              onPressed: () {},
            ),
            FushiInputChip(label: const Text('input'), onPressed: () {}),
            const FushiChip(label: Text('plain')),
          ],
        ),
        glass: true,
      );
      expect(find.byType(RawChip), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
      // 标签是内容层实色胶囊：没有任何玻璃渲染层。
      expect(find.byType(GlassChip), findsNothing);
      expect(find.byType(GlassButton), findsNWidgets(4));
      expect(find.byType(AdaptiveGlass), findsNothing);
      // 选中的 ChoiceChip / FilterChip 都靠强调色实底表达，不画对勾。
      expect(find.byIcon(Icons.check), findsNothing);
      expect(find.byIcon(CupertinoIcons.checkmark), findsNothing);
      // 选中胶囊 = 强调色实底 + 反色字；未选 = tertiaryFill；展示 = fill。
      final BuildContext ctx = tester.element(find.text('choice'));
      final FushiAppleColors apple = appleColorsOf(ctx);
      expect(_pillColor(tester, 'choice'), apple.accent);
      expect(_pillColor(tester, 'filter'), apple.accent);
      expect(DefaultTextStyle.of(ctx).style.color, Colors.white);
      expect(_pillColor(tester, 'action'), apple.tertiaryFill);
      expect(_pillColor(tester, 'input'), apple.tertiaryFill);
      // 纯展示标签不是按钮，是同一形状的实色容器。
      expect(_pill('plain'), findsNothing);
      final GlassContainer plain = tester.widget<GlassContainer>(
        find
            .ancestor(
              of: find.text('plain'),
              matching: find.byType(GlassContainer),
            )
            .first,
      );
      expect(solidSurface(plain), isTrue);
      expect(plain.color, apple.fill);
      // 高 32（移动端）。
      expect(tester.getSize(_pill('action')).height, 32);
    });

    testWidgets('ChoiceChip toggles on tap and on Tab + Enter', (
      WidgetTester tester,
    ) async {
      final List<bool> events = <bool>[];
      await _pump(
        tester,
        FushiChoiceChip(
          label: const Text('choice'),
          selected: false,
          onSelected: events.add,
        ),
        glass: true,
      );
      await tester.tap(find.text('choice'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(events, <bool>[true]);

      await _tabThenEnter(tester);
      expect(events, <bool>[true, true]);
    });

    testWidgets('FilterChip reports !selected and ActionChip presses', (
      WidgetTester tester,
    ) async {
      final List<bool> filter = <bool>[];
      int pressed = 0;
      await _pump(
        tester,
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FushiFilterChip(
              label: const Text('filter'),
              selected: true,
              onSelected: filter.add,
            ),
            FushiActionChipControl(
              label: const Text('action'),
              avatar: const Icon(Icons.add),
              onPressed: () => pressed++,
            ),
          ],
        ),
        glass: true,
      );
      await tester.tap(find.text('filter'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(filter, <bool>[false]);

      // Tab 依次经过 filter、action；第二个 Tab 落到 action 后 Enter。
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await _tabThenEnter(tester);
      expect(pressed, 1);
    });

    testWidgets('InputChip toggles selection then presses, and deletes', (
      WidgetTester tester,
    ) async {
      final List<String> log = <String>[];
      await _pump(
        tester,
        FushiInputChip(
          label: const Text('input'),
          onSelected: (bool v) => log.add('select:$v'),
          onPressed: () => log.add('press'),
          onDeleted: () => log.add('delete'),
        ),
        glass: true,
      );
      await tester.tap(find.text('input'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(log, <String>['select:true', 'press']);
      await tester.tap(find.byIcon(CupertinoIcons.xmark_circle_fill));
      await tester.pump(const Duration(milliseconds: 300));
      expect(log.last, 'delete');
    });

    testWidgets('disabled ChoiceChip is not focusable', (
      WidgetTester tester,
    ) async {
      final FocusNode node = FocusNode();
      addTearDown(node.dispose);
      await _pump(
        tester,
        FushiChoiceChip(
          label: const Text('off'),
          selected: false,
          focusNode: node,
          onSelected: null,
        ),
        glass: true,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(node.hasFocus, isFalse);
    });

    testWidgets('non-Text label renders the same capsule and activates', (
      WidgetTester tester,
    ) async {
      int pressed = 0;
      await _pump(
        tester,
        FushiActionChipControl(
          label: const Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[Text('a'), Text('b')],
          ),
          onPressed: () => pressed++,
        ),
        glass: true,
      );
      expect(find.byType(RawChip), findsNothing);
      expect(_pillColor(tester, 'a'), isNotNull);
      expect(find.byType(GlassButton), findsOneWidget);
      expect(find.text('a'), findsOneWidget);
      await _tabThenEnter(tester);
      expect(pressed, 1);
    });
  });
}

/// 库的容器不公开自己的 surfaceStyle，读它传给子树的那一份。
bool solidSurface(GlassContainer container) =>
    (find
                .descendant(
                  of: find.byWidget(container),
                  matching: find.byType(InheritedGlassSurfaceStyle),
                )
                .evaluate()
                .first
                .widget
            as InheritedGlassSurfaceStyle)
        .surfaceStyle ==
    GlassSurfaceStyle.solid;
