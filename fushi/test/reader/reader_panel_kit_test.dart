import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

Widget _host(Widget child, {bool apple = false}) => MaterialApp(
  theme: ThemeData(
    useMaterial3: true,
    extensions: <ThemeExtension<dynamic>>[
      FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
    ],
  ),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  testWidgets('header shows cookie badge, title, subtitle and close', (
    WidgetTester tester,
  ) async {
    bool closed = false;
    await tester.pumpWidget(
      _host(
        ReaderPanelHeader(
          title: 'Audiobook',
          subtitle: 'Chapter 3',
          icon: Icons.headphones,
          onClose: () => closed = true,
        ),
      ),
    );
    expect(find.text('Audiobook'), findsOneWidget);
    expect(find.text('Chapter 3'), findsOneWidget);
    final DecoratedBox badge = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('fushi_side_sheet_icon')),
        matching: find.byType(DecoratedBox),
      ),
    );
    final ShapeDecoration deco = badge.decoration as ShapeDecoration;
    expect(deco.shape, isA<MaterialShapeBorder>(), reason: '官方 M3E 形状库');
    final ColorScheme cs = Theme.of(
      tester.element(find.text('Audiobook')),
    ).colorScheme;
    expect(deco.color, cs.primaryContainer);
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi_side_sheet_close')),
    );
    expect(closed, isTrue);
  });

  testWidgets('tabs switch selection through the connected group', (
    WidgetTester tester,
  ) async {
    String selected = 'a';
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) =>
              ReaderPanelTabs<String>(
                tabs: const <ReaderPanelTab<String>>[
                  ReaderPanelTab<String>(value: 'a', label: 'Contents'),
                  ReaderPanelTab<String>(value: 'b', label: 'Bookmarks'),
                ],
                selected: selected,
                onChanged: (String v) => setState(() => selected = v),
              ),
        ),
      ),
    );
    await tester.tap(find.text('Bookmarks'));
    await tester.pumpAndSettle();
    expect(selected, 'b');
  });

  testWidgets('material progress is the expressive wavy bar', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(_host(const ReaderPanelProgress(value: 0.4)));
    expect(find.byType(FushiWavyLinearProgress), findsOneWidget);
  });

  testWidgets('quote card, list item current state and empty state', (
    WidgetTester tester,
  ) async {
    int taps = 0;
    await tester.pumpWidget(
      _host(
        Column(
          children: <Widget>[
            ReaderQuoteCard(
              text: '吾輩は猫である。',
              meta: '12.5%',
              current: true,
              onTap: () => taps++,
            ),
            ReaderPanelListItem(
              title: 'Chapter 1',
              current: true,
              onTap: () => taps++,
            ),
            const ReaderPanelEmpty(
              icon: Icons.bookmark_border,
              message: 'No bookmarks yet',
            ),
            const ReaderStatNumber(value: '42', unit: '%', label: 'Book'),
          ],
        ),
      ),
    );
    await tester.tap(find.text('吾輩は猫である。'));
    await tester.tap(find.text('Chapter 1'));
    expect(taps, 2);
    expect(find.byIcon(FushiIcons.play), findsOneWidget);
    expect(find.text('No bookmarks yet'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (Widget w) => w is Semantics && w.properties.selected == true,
      ),
      findsNWidgets(2),
    );
  });

  for (final bool apple in <bool>[false, true]) {
    testWidgets('shape badge: M3E shape library / Apple rounded square '
        '(apple=$apple)', (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          const ReaderShapeBadge(
            icon: Icons.star,
            size: 40,
            shape: ReaderBadgeShape.flower,
          ),
          apple: apple,
        ),
      );
      final DecoratedBox box = tester.widget<DecoratedBox>(
        find.descendant(
          of: find.byType(ReaderShapeBadge),
          matching: find.byType(DecoratedBox),
        ),
      );
      final ShapeBorder shape = (box.decoration as ShapeDecoration).shape;
      expect(
        shape,
        apple ? isA<RoundedRectangleBorder>() : isA<MaterialShapeBorder>(),
      );
    });
  }

  testWidgets('quote card: overline, highlight, meta row actions', (
    WidgetTester tester,
  ) async {
    int deletes = 0;
    await tester.pumpWidget(
      _host(
        ReaderQuoteCard(
          overline: 'p. 12',
          text: 'abcdef',
          highlight: const TextRange(start: 2, end: 4),
          meta: '3 min ago',
          onTap: () {},
          actions: <Widget>[
            TextButton(onPressed: () => deletes++, child: const Text('Del')),
          ],
        ),
      ),
    );
    expect(find.text('p. 12'), findsOneWidget);
    expect(find.text('3 min ago'), findsOneWidget);
    expect(find.text('abcdef', findRichText: true), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('reader_quote_card_rail')),
      findsOneWidget,
    );
    await tester.tap(find.text('Del'));
    expect(deletes, 1);
    expect(tester.takeException(), isNull);
  });
}
