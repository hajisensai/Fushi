// 首页「待发卡片」小组件（HomeWidgetKind.pendingCards，拍板台 OX0GaMWn7M）：张数 / 空态 /
// 首帧未读到三种内容，点整块进待发卡片列表；M3E 与 Apple 两套外观都要画得出来。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/home_widget_layout.dart';
import 'package:fushi/src/pages/implementations/home_pending_cards_panel.dart';
import 'package:fushi/src/pages/implementations/home_widget_add_sheet.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

Future<List<int>> _pump(
  WidgetTester tester, {
  required int? count,
  required bool apple,
  Size size = const Size(180, 120),
  bool poster = false,
}) async {
  tester.view.physicalSize = const Size(1000, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final List<int> opened = <int>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        textTheme: Typography.material2021().black,
        glass: FushiGlassMaterial.off,
        glassDesign: apple,
      ),
      home: FushiGlassScope(
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: HomePendingCardsPanel(
                count: count,
                onOpen: () => opened.add(1),
                poster: poster,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return opened;
}

const ValueKey<String> _countKey = ValueKey<String>(
  'home-pending-cards-panel-count',
);
const ValueKey<String> _emptyKey = ValueKey<String>(
  'home-pending-cards-panel-empty',
);
const ValueKey<String> _openKey = ValueKey<String>(
  'home-pending-cards-panel-open',
);

void main() {
  test('组件 id 冻结；名字与说明都有文案', () {
    expect(HomeWidgetKind.pendingCards.id, 'pending_cards');
    expect(
      homeWidgetLabel(HomeWidgetKind.pendingCards),
      t.anki_pending_mines_title,
    );
    expect(
      homeWidgetDescription(HomeWidgetKind.pendingCards),
      t.home_widget_desc_pending_cards,
    );
  });

  for (final bool apple in <bool>[false, true]) {
    group(apple ? 'Apple' : 'M3E', () {
      testWidgets('有待发卡：张数大字 + 「等待发送」；点整块进列表', (WidgetTester tester) async {
        final List<int> opened = await _pump(tester, count: 7, apple: apple);
        expect(find.byKey(_countKey), findsOneWidget);
        expect(find.textContaining('7'), findsWidgets);
        expect(find.text(t.anki_pending_mines_status_pending), findsOneWidget);
        expect(find.byKey(_emptyKey), findsNothing);
        await tester.tap(find.byKey(_openKey));
        await tester.pumpAndSettle();
        expect(opened, hasLength(1));
        expect(tester.takeException(), isNull);
      });

      testWidgets('队列为空：一行「没有待发卡片」，仍可点进列表', (WidgetTester tester) async {
        final List<int> opened = await _pump(tester, count: 0, apple: apple);
        expect(find.byKey(_emptyKey), findsOneWidget);
        expect(find.byKey(_countKey), findsNothing);
        await tester.tap(find.byKey(_openKey));
        await tester.pumpAndSettle();
        expect(opened, hasLength(1));
      });

      testWidgets('首帧还没读到：不画数字也不画空态（不先闪一个 0）', (WidgetTester tester) async {
        await _pump(tester, count: null, apple: apple);
        expect(find.byKey(_countKey), findsNothing);
        expect(find.byKey(_emptyKey), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('最矮的格子与海报色块都不溢出', (WidgetTester tester) async {
        await _pump(
          tester,
          count: 128,
          apple: apple,
          size: const Size(150, 96),
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(_countKey), findsOneWidget);
        await _pump(
          tester,
          count: 128,
          apple: apple,
          size: const Size(150, 96),
          poster: true,
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(_countKey), findsOneWidget);
      });
    });
  }
}
