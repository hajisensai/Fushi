import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/theme_notifier.dart' show buildEinkColorScheme;
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

Widget _host(Widget child, {bool apple = false, bool eink = false}) =>
    MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        extensions: <ThemeExtension<dynamic>>[
          FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
          if (eink) const FushiEinkTheme(true),
        ],
      ),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

void main() {
  testWidgets('header is one line: title and close, no icon badge', (
    WidgetTester tester,
  ) async {
    bool closed = false;
    await tester.pumpWidget(
      _host(
        ReaderPanelHeader(title: 'Audiobook', onClose: () => closed = true),
      ),
    );
    expect(find.text('Audiobook'), findsOneWidget);
    expect(find.byType(ReaderPanelIconBadge), findsNothing);
    expect(
      tester.getSize(find.byType(ReaderPanelHeader)).height,
      lessThanOrEqualTo(60),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi_side_sheet_close')),
    );
    expect(closed, isTrue);
  });

  for (final bool apple in <bool>[false, true]) {
    testWidgets('hero keeps one shared height whatever it carries '
        '(apple=$apple)', (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          const Column(
            children: <Widget>[
              ReaderPanelHero(
                key: ValueKey<String>('full'),
                cover: ColoredBox(color: Colors.black),
                headline: ReaderPanelHeroTitle(
                  title: 'A very long chapter title that has to wrap twice',
                  subtitle: 'Chapter 3 of 12',
                ),
                trailing: Text('55%'),
                progress: ReaderPanelHeroBar(value: 0.55),
                footer: <Widget>[Text('1 / 2'), Text('0:10')],
              ),
              ReaderPanelHero(
                key: ValueKey<String>('bare'),
                headline: ReaderPanelHeroTitle(title: 'Title'),
              ),
            ],
          ),
          apple: apple,
        ),
      );
      expect(tester.takeException(), isNull);
      for (final String key in <String>['full', 'bare']) {
        expect(
          tester.getSize(find.byKey(ValueKey<String>(key))).height,
          kReaderPanelHeroMinHeight,
          reason: key,
        );
      }
      final BuildContext context = tester.element(find.text('55%'));
      expect(
        ReaderPanelCard.backgroundFor(context, ReaderPanelCardTone.emphasis) ==
            Theme.of(context).colorScheme.primaryContainer,
        !apple,
        reason: 'Apple 不铺彩色卡',
      );
    });
  }

  testWidgets('hero grows instead of overflowing at large text scale', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2)),
        child: _host(
          const ReaderPanelHero(
            headline: ReaderPanelHeroTitle(
              title: 'A very long chapter title that has to wrap twice',
              subtitle: 'Chapter 3 of 12',
            ),
            progress: ReaderPanelHeroBar(value: 0.5),
            footer: <Widget>[Text('12,345 / 67,890'), Text('1:23:45')],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  for (final bool eink in <bool>[false, true]) {
    testWidgets(
      'tabs scroll instead of truncating, selected revealed (eink=$eink)',
      (WidgetTester tester) async {
        Widget host(
          String selected,
          double width, {
          String prefix = 'Category ',
        }) => _host(
          SizedBox(
            width: width,
            child: ReaderPanelTabs<String>(
              tabs: <ReaderPanelTab<String>>[
                for (final String v in <String>['a', 'b', 'c', 'd', 'e', 'f'])
                  ReaderPanelTab<String>(value: v, label: '$prefix$v'),
              ],
              selected: selected,
              onChanged: (_) {},
            ),
          ),
          eink: eink,
        );
        await tester.pumpWidget(host('a', 300));
        await tester.pumpAndSettle();
        for (final String v in <String>['a', 'f']) {
          final RenderParagraph p = tester.renderObject<RenderParagraph>(
            find.text('Category $v'),
          );
          expect(
            p.size.width,
            greaterThanOrEqualTo(p.getMaxIntrinsicWidth(double.infinity) - 0.5),
          );
        }
        expect(find.text('Category f').hitTestable(), findsNothing);
        await tester.pumpWidget(host('f', 300));
        await tester.pumpAndSettle();
        expect(find.text('Category f').hitTestable(), findsOneWidget);

        // 放得下时恰好铺满，不留可滚余量。
        await tester.pumpWidget(host('a', 780, prefix: ''));
        await tester.pumpAndSettle();
        // Fushi 分段放得下时根本没有滚动区；墨水屏的连接式按钮组恒有、但滚不动。
        final Iterable<ScrollableState> scrolls = tester
            .stateList<ScrollableState>(
              find.descendant(
                of: find.byType(ReaderPanelTabs<String>),
                matching: find.byType(Scrollable),
              ),
            );
        expect(scrolls.length, eink ? 1 : 0);
        for (final ScrollableState scroll in scrolls) {
          expect(scroll.position.maxScrollExtent, 0);
        }
      },
    );
  }

  testWidgets('controlled tabs follow and drive the shared TabController', (
    WidgetTester tester,
  ) async {
    final TabController controller = TabController(length: 2, vsync: tester);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _host(
        ReaderPanelControlledTabs(
          controller: controller,
          tabs: const <({String label, Key? key})>[
            (label: 'One', key: null),
            (label: 'Two', key: null),
          ],
        ),
      ),
    );
    await tester.tap(find.text('Two'));
    await tester.pumpAndSettle();
    expect(controller.index, 1);
    controller.animateTo(0);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ReaderPanelTabs<int>>(find.byType(ReaderPanelTabs<int>))
          .selected,
      0,
    );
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

  testWidgets('e-ink progress: track differs from the fill', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: buildEinkColorScheme(Brightness.light),
          textTheme: Typography.material2021().black,
          eink: true,
        ),
        home: const Scaffold(body: ReaderPanelProgress(value: 0.4)),
      ),
    );
    final LinearProgressIndicator bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.backgroundColor, isNot(bar.color));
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
