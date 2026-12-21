import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_choice_search.dart';

import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:material_ui/material_ui.dart';

/// 选择对话框的搜索框：两套设计系统都要能搜、固定项一直在、对话框不随结果跳动。
void main() {
  const FushiChoiceSearch search = FushiChoiceSearch(
    hintText: 'Search voices',
    emptyText: 'No matching voices',
  );
  final Finder field = find.descendant(
    of: find.byType(FushiSearchBar),
    matching: find.byType(EditableText),
  );

  List<FushiChoiceOption<String>> options(int count) =>
      <FushiChoiceOption<String>>[
        const FushiChoiceOption<String>(
          value: 'inherit',
          label: 'Use default',
          pinned: true,
        ),
        for (int i = 0; i < count; i++)
          FushiChoiceOption<String>(value: 'v$i', label: 'Voice $i'),
        const FushiChoiceOption<String>(
          value: 'hori',
          label: 'Hori',
          searchTerms: <String>['Irodori'],
        ),
        const FushiChoiceOption<String>(
          value: 'add',
          label: 'Add voice',
          pinned: true,
        ),
      ];

  Future<BuildContext> pumpHost(
    WidgetTester tester, {
    required bool glass,
    Size size = const Size(420, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext host;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: <ThemeExtension<dynamic>>[
            FushiGlassTheme(FushiGlassMaterial.off, glassDesign: glass),
          ],
        ),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              host = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    return host;
  }

  for (final bool glass in <bool>[false, true]) {
    final String design = glass ? 'Apple' : 'M3E';

    testWidgets('$design: filters, keeps pinned rows, stays put', (
      WidgetTester tester,
    ) async {
      final BuildContext host = await pumpHost(tester, glass: glass);
      final Future<String?> result = showFushiChoiceDialog<String>(
        context: host,
        title: 'Voice',
        options: options(30),
        search: search,
      );
      await tester.pumpAndSettle();
      expect(field, findsOne);
      final Rect before = tester.getRect(field);

      await tester.enterText(field, 'irodori');
      await tester.pumpAndSettle();
      expect(find.text('Hori'), findsOne);
      expect(find.text('Voice 3'), findsNothing);
      expect(find.text('Use default'), findsOne);
      expect(find.text('Add voice'), findsOne);
      expect(tester.getRect(field).top, moreOrLessEquals(before.top));
      expect(tester.getRect(field).left, moreOrLessEquals(before.left));

      await tester.enterText(field, 'zzz');
      await tester.pumpAndSettle();
      expect(find.text('No matching voices'), findsOne);
      expect(find.text('Add voice'), findsOne);

      await tester.enterText(field, 'hori');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hori'));
      await tester.pumpAndSettle();
      expect(await result, 'hori');
      expect(tester.takeException(), isNull);
    });

    testWidgets('$design: opens scrolled to the current item', (
      WidgetTester tester,
    ) async {
      final BuildContext host = await pumpHost(tester, glass: glass);
      showFushiChoiceDialog<String>(
        context: host,
        title: 'Voice',
        options: options(40),
        selected: 'v35',
        search: search,
      );
      await tester.pumpAndSettle();
      expect(find.text('Voice 35').hitTestable(), findsOne);
    });

    testWidgets('$design: stays at the top when the current item shows', (
      WidgetTester tester,
    ) async {
      final BuildContext host = await pumpHost(tester, glass: glass);
      showFushiChoiceDialog<String>(
        context: host,
        title: 'Voice',
        options: options(40),
        selected: 'v3',
        search: search,
      );
      await tester.pumpAndSettle();
      expect(find.text('Voice 0').hitTestable(), findsOne);
      expect(find.text('Voice 3').hitTestable(), findsOne);
    });

    testWidgets('$design: multi choice keeps picks hidden by the search', (
      WidgetTester tester,
    ) async {
      final BuildContext host = await pumpHost(tester, glass: glass);
      final Future<Set<String>?> result = showFushiMultiChoiceDialog<String>(
        context: host,
        title: 'Retry voices',
        message: 'Tried in order',
        initial: const <String>{'v1'},
        options: options(30),
        search: search,
        confirmLabel: 'Done',
      );
      await tester.pumpAndSettle();
      final Rect before = tester.getRect(field);
      await tester.enterText(field, 'hori');
      await tester.pumpAndSettle();
      expect(find.text('Voice 1'), findsNothing);
      expect(tester.getRect(field).top, moreOrLessEquals(before.top));
      await tester.tap(find.text('Hori'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(await result, <String>{'v1', 'hori'});
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Enter picks the only match, Esc clears before closing', (
    WidgetTester tester,
  ) async {
    final BuildContext host = await pumpHost(tester, glass: false);
    String? picked;
    showFushiChoiceDialog<String>(
      context: host,
      title: 'Voice',
      options: options(30),
      search: search,
    ).then((String? value) => picked = value);
    await tester.pumpAndSettle();

    // 多项命中时回车不替用户挑。
    await tester.enterText(field, 'voice');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(picked, isNull);
    expect(field, findsOne);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(field, findsOne);
    expect(find.text('Voice 1'), findsOne);

    await tester.enterText(field, 'hori');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(picked, 'hori');
  });

  testWidgets('short lists and dialogs without search have no field', (
    WidgetTester tester,
  ) async {
    final BuildContext host = await pumpHost(tester, glass: false);
    showFushiChoiceDialog<String>(
      context: host,
      title: 'Voice',
      options: options(3),
      search: search,
    );
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    Navigator.of(host).pop();
    await tester.pumpAndSettle();
    showFushiChoiceDialog<String>(
      context: host,
      title: 'Voice',
      options: options(30),
    );
    await tester.pumpAndSettle();
    expect(field, findsNothing);
  });

  for (final bool glass in <bool>[false, true]) {
    testWidgets('${glass ? 'Apple' : 'M3E'}: grouped options fold', (
      WidgetTester tester,
    ) async {
      final BuildContext host = await pumpHost(tester, glass: glass);
      final Future<String?> result = showFushiChoiceDialog<String>(
        context: host,
        title: 'Voice',
        selected: 'n3',
        search: search,
        groups: FushiChoiceGroups(
          otherLabel: 'Other',
          preferred: (String group) => group == 'Horimiya',
        ),
        options: <FushiChoiceOption<String>>[
          const FushiChoiceOption<String>(
            value: 'inherit',
            label: 'Use default',
            pinned: true,
          ),
          for (int i = 0; i < 5; i++)
            FushiChoiceOption<String>(value: 'n$i', label: 'Narrator $i'),
          const FushiChoiceOption<String>(
            value: 'cc',
            label: 'C.C.',
            group: 'Code Geass',
          ),
          for (final String name in const <String>['Hori', 'Remi', 'Iura'])
            FushiChoiceOption<String>(
              value: name,
              label: name,
              group: 'Horimiya',
            ),
        ],
      );
      await tester.pumpAndSettle();
      // 当前作品的组排最前并展开，当前项所在的「其他」也展开，其余收起。
      expect(find.text('Hori').hitTestable(), findsOne);
      expect(find.text('Narrator 3'), findsOne);
      expect(find.text('C.C.'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Horimiya')).dy,
        lessThan(tester.getTopLeft(find.text('Code Geass')).dy),
      );
      expect(
        tester.getTopLeft(find.text('Code Geass')).dy,
        lessThan(tester.getTopLeft(find.text('Other')).dy),
      );

      await tester.tap(find.text('Code Geass'));
      await tester.pumpAndSettle();
      expect(find.text('C.C.'), findsOne);

      await tester.enterText(field, 'geass');
      await tester.pumpAndSettle();
      expect(find.text('Hori'), findsNothing);
      expect(find.text('Code Geass'), findsOne, reason: '结果行标出组名');
      await tester.tap(find.text('C.C.'));
      await tester.pumpAndSettle();
      expect(await result, 'cc');
      expect(tester.takeException(), isNull);
    });
  }
}
