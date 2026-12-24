// 首页小组件外框 / 周柱 / 大数字在 Cupertino（isGlassDesign）下不混 M3E 组件：
// 外框是 [HomeAppleWidgetCard]（无 InkWell 墨水、无 M3E 圆角 Material），周柱挂
// Swift Charts 式星期首字母，大数字是 Apple label 色。首页小组件属于内容层
// （`usesAppleContentLayer`，2026-12-15 用户）：Fushi 设计（非玻璃、非墨水屏）也是
// 这套 Apple 外框；M3E 原样（InkWell 分区卡、不画星期行）只剩墨水屏。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/home_dashboard_widgets.dart';
import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  ThemeData theme({required bool apple, bool eink = false}) =>
      buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        textTheme: Typography.material2021().black,
        glass: FushiGlassMaterial.off,
        glassDesign: apple,
        eink: eink,
      );

  const List<String> axis = <String>['M', 'T', 'W', 'T', 'F', 'S', 'S'];
  int taps = 0;

  Widget app({required bool apple, bool eink = false}) => MaterialApp(
    theme: theme(apple: apple, eink: eink),
    builder: (BuildContext context, Widget? child) =>
        FushiGlassScope(child: child!),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 300,
          height: 200,
          child: HomeWidgetFrame(
            title: 'Past week',
            icon: FushiIcons.barChart,
            dense: false,
            onTap: () => taps++,
            tapKey: const ValueKey<String>('frame-tap'),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                HomeWidgetFigure(value: '226', unit: 'chars'),
                SizedBox(height: 8),
                HomeWeekBars(
                  values: <int>[0, 3, 0, 5, 1, 0, 9],
                  labels: <String>['a', 'b', 'c', 'd', 'e', 'f', 'g'],
                  semanticLabel: 'week',
                  height: 60,
                  axisLabels: axis,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets('Cupertino：外框 / 周柱 / 大数字不混 M3E', (WidgetTester tester) async {
    taps = 0;
    await tester.pumpWidget(app(apple: true));
    await tester.pumpAndSettle();

    expect(find.byType(HomeAppleWidgetCard), findsOneWidget);
    expect(find.byType(InkWell), findsNothing);
    // 外框底色是 secondarySystemGroupedBackground。
    final BuildContext ctx = tester.element(find.byType(HomeAppleWidgetCard));
    final FushiAppleColors a = appleColorsOf(ctx);
    final ShapeDecoration deco =
        tester
                // 第一个是外框自己，后面的是周柱。
                .widget<AnimatedContainer>(
                  find
                      .descendant(
                        of: find.byType(HomeAppleWidgetCard),
                        matching: find.byType(AnimatedContainer),
                      )
                      .first,
                )
                .decoration!
            as ShapeDecoration;
    expect(deco.color, a.secondaryGroupedBackground);
    expect(deco.shape, isA<RoundedSuperellipseBorder>());
    // 小标题各卡统一次级灰，不是 M3E sectionLabel、也不按类别着色。
    final Text header = tester.widget<Text>(find.text('Past week'));
    expect(header.style?.color, a.secondaryLabel);
    // Swift Charts 式星期首字母。
    expect(find.text('M'), findsOneWidget);
    expect(find.text('T'), findsNWidgets(2));
    // 大数字取 Apple label。
    final RichText figure = tester.widget<RichText>(
      find.descendant(
        of: find.byType(HomeWidgetFigure),
        matching: find.byType(RichText),
      ),
    );
    // Text.rich 会在外面再包一层带 DefaultTextStyle 的根 span，所以按文字找数字那段，
    // 不按 children 下标取（下标取到的是无 style 的包装层）。
    TextSpan? valueSpan;
    figure.text.visitChildren((InlineSpan span) {
      if (span is TextSpan && span.text == '226') {
        valueSpan = span;
        return false;
      }
      return true;
    });
    expect(valueSpan, isNotNull);
    expect(valueSpan!.style?.color, a.label);

    await tester.tap(find.byKey(const ValueKey<String>('frame-tap')));
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets('Fushi 设计（非玻璃）：同样是 Apple 外框与星期行', (WidgetTester tester) async {
    taps = 0;
    await tester.pumpWidget(app(apple: false));
    await tester.pumpAndSettle();

    expect(find.byType(HomeAppleWidgetCard), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (Widget w) =>
            w is InkWell && w.key == const ValueKey<String>('frame-tap'),
      ),
      findsNothing,
    );
    expect(find.text('M'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('frame-tap')));
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets('墨水屏：仍是 InkWell 分区卡、不画星期行', (WidgetTester tester) async {
    taps = 0;
    await tester.pumpWidget(app(apple: false, eink: true));
    await tester.pumpAndSettle();

    expect(find.byType(HomeAppleWidgetCard), findsNothing);
    expect(
      find.byWidgetPredicate(
        (Widget w) =>
            w is InkWell && w.key == const ValueKey<String>('frame-tap'),
      ),
      findsOneWidget,
    );
    expect(find.text('M'), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('frame-tap')));
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  for (final bool eink in <bool>[false, true]) {
    testWidgets('随内容高的卡（新手引导）与网格卡同一卡面、同一小标题；'
        '${eink ? '墨水屏有描边' : 'Fushi'}', (WidgetTester tester) async {
      Widget frame(String title, {required bool shrinkWrap}) => HomeWidgetFrame(
        title: title,
        icon: FushiIcons.flag,
        dense: false,
        shrinkWrap: shrinkWrap,
        trailing: shrinkWrap ? const SizedBox.square(dimension: 48) : null,
        child: const SizedBox(height: 60),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: theme(apple: false, eink: eink),
          builder: (BuildContext context, Widget? child) =>
              FushiGlassScope(child: child!),
          home: Scaffold(
            body: ListView(
              children: <Widget>[
                frame('Guide', shrinkWrap: true),
                SizedBox(height: 200, child: frame('Grid', shrinkWrap: false)),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester.widget<Text>(find.text('Guide')).style,
        tester.widget<Text>(find.text('Grid')).style,
      );
      // 卡面（底色 + 形状 + 描边）逐项相同。
      (Color?, ShapeBorder?) face(int index) {
        final Finder frameFinder = find.byType(HomeWidgetFrame).at(index);
        if (eink) {
          final Material m = tester.widget<Material>(
            find
                .descendant(of: frameFinder, matching: find.byType(Material))
                .first,
          );
          return (m.color, m.shape);
        }
        final ShapeDecoration d =
            tester
                    .widget<AnimatedContainer>(
                      find
                          .descendant(
                            of: find.descendant(
                              of: frameFinder,
                              matching: find.byType(HomeAppleWidgetCard),
                            ),
                            matching: find.byType(AnimatedContainer),
                          )
                          .first,
                    )
                    .decoration!
                as ShapeDecoration;
        return (d.color, d.shape);
      }

      expect(face(0), face(1));
      if (eink) {
        expect((face(0).$2! as OutlinedBorder).side.style, BorderStyle.solid);
      }
      // 高度 = 内边距 16×2 + 行尾控件 48 + 小标题间距 + 内容 60，不撑满。
      expect(
        tester.getSize(find.byType(HomeWidgetFrame).first).height,
        inInclusiveRange(140, 160),
      );
    });
  }
}
