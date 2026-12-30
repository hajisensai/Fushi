import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final List<String> hits = <String>[];
  setUp(hits.clear);

  Future<void> pump(
    WidgetTester tester, {
    required double width,
    required AppLocale locale,
    int count = 8,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 700);
    addTearDown(tester.view.reset);
    LocaleSettings.setLocale(locale);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          key: UniqueKey(),
          builder: (BuildContext context, Widget? child) =>
              FushiGlassScope(child: child!),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: BatchActionBar(
                selectedCount: 128,
                onSelectAll: () => hits.add('all'),
                onInvertSelection: () => hits.add('invert'),
                onExit: () => hits.add('exit'),
                actions: <BatchAction>[
                  for (int i = 0; i < count; i++)
                    BatchAction(
                      key: 'a$i',
                      label: '动作 $i',
                      icon: Icons.star,
                      enabled: i != 1,
                      destructive: i == count - 1,
                      onPressed: () => hits.add('a$i'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder k(String key) => find.byKey(ValueKey<String>(key));
  tearDown(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('各宽度、各语言都不溢出；退出、全选、反选一直在外面，命中区 ≥48', (WidgetTester tester) async {
    for (final AppLocale locale in <AppLocale>[
      AppLocale.zhCn,
      AppLocale.en,
      AppLocale.de,
      AppLocale.ru,
    ]) {
      for (final double width in <double>[320, 360, 390, 600, 840, 1280]) {
        await pump(tester, width: width, locale: locale);
        expect(tester.takeException(), isNull, reason: '$locale $width');
        expect(
          tester.getSize(find.byType(BatchActionBar)).height,
          lessThan(80),
          reason: '高度只由按钮决定，不占满父级给的地方',
        );
        hits.clear();
        for (final String key in <String>[
          'batch_exit',
          'batch_select_all',
          'batch_invert_selection',
        ]) {
          final Size size = tester.getSize(k(key));
          expect(size.shortestSide, greaterThanOrEqualTo(48), reason: key);
          await tester.tap(k(key));
        }
        expect(hits, <String>['exit', 'all', 'invert']);
        expect(find.text(t.batch_selected_count(n: 128)), findsOneWidget);
      }
    }
  });

  testWidgets('放不下的从后往前收进「⋯」，在里面照样能点', (WidgetTester tester) async {
    await pump(tester, width: 600, locale: AppLocale.zhCn);
    expect(k('a0'), findsOneWidget);
    expect(k('a7'), findsNothing);
    await tester.tap(k('batch_more'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('动作 7'));
    await tester.pumpAndSettle();
    expect(hits, <String>['a7']);
  });

  testWidgets('宽屏全平铺，数量居中', (WidgetTester tester) async {
    await pump(tester, width: 1280, locale: AppLocale.zhCn);
    expect(k('batch_more'), findsNothing);
    expect(k('a7'), findsOneWidget);
    expect(
      tester.getCenter(find.text(t.batch_selected_count(n: 128))).dx,
      moreOrLessEquals(640, epsilon: 1),
    );
  });

  testWidgets('不可用的动作说得出原因：操作栏里进提示，「⋯」里是第二行', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> pumpAt(double width) async {
      tester.view.physicalSize = Size(width, 700);
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            key: UniqueKey(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: BatchActionBar(
                  selectedCount: 2,
                  onSelectAll: () {},
                  onInvertSelection: () {},
                  actions: <BatchAction>[
                    for (int i = 0; i < 6; i++)
                      BatchAction(
                        key: 'a$i',
                        label: '动作 $i',
                        icon: Icons.star,
                        enabled: i != 5,
                        disabledReason: i >= 4 ? '原因 $i' : null,
                        onPressed: () {},
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pumpAt(1280);
    expect(find.byTooltip('动作 5\n原因 5'), findsOneWidget);
    expect(find.byTooltip('动作 4'), findsOneWidget, reason: '可用时不带原因');

    await pumpAt(390);
    await tester.tap(k('batch_more'));
    await tester.pumpAndSettle();
    expect(find.textContaining('原因 5'), findsOneWidget);
    expect(find.textContaining('原因 4'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
