// Apple 设计系统下带倒计时的确认框（showFushiConfirmDialog(confirmDelay:)）：
// 倒计时确认键必须与取消键一样是库 GlassDialog 的动作胶囊（两个并排等宽）。
// 曾经倒计时键是另一种组件类型，FushiAlertDialog 的「全是标准按钮」判定不认识
// 它，整组动作退回横排、按钮也画成了普通样式。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassDialog;

void main() {
  Future<BuildContext> pumpHost(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext hostContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: true,
        ),
        builder: (BuildContext context, Widget? child) =>
            FushiGlassScope(child: child!),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              hostContext = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    return hostContext;
  }

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// 库 alert 画出来的动作（标签可点的那一格）。
  Finder actionOf(String label) => find
      .ancestor(
        of: find.descendant(
          of: find.byType(GlassDialog),
          matching: find.text(label),
        ),
        matching: find.byWidgetPredicate(
          (Widget w) => w is Semantics && (w.properties.button ?? false),
        ),
      )
      .first;

  // 测试字体每个字一个 em 宽：'Done (3)' 一半宽里放不下（竖排），'OK (3)' 放得下（并排）。
  for (final (String confirm, bool stacked) in const <(String, bool)>[
    ('OK', false),
    ('Done', true),
  ]) {
    for (final bool destructive in <bool>[false, true]) {
      testWidgets(
        'Apple：倒计时确认框走 alert 排布，倒数前后不换位（$confirm，destructive: $destructive）',
        (WidgetTester tester) async {
          final BuildContext context = await pumpHost(tester);
          final Future<bool> result = showFushiConfirmDialog(
            context: context,
            title: 'Skip?',
            message: 'Body',
            confirmLabel: confirm,
            cancelLabel: 'NO',
            destructive: destructive,
            confirmDelay: const Duration(seconds: 3),
          );
          await settle(tester);

          final Finder cancel = find.text('NO');
          final Finder countdown = find.text('$confirm (3)');
          expect(cancel, findsOneWidget);
          expect(countdown, findsOneWidget);
          // 两个键都由库的 alert 画。
          expect(find.byType(GlassDialog), findsOneWidget);

          // iOS alert 两键：等宽、同高；都放得下就并排，放不下就竖排。
          final Rect a = tester.getRect(actionOf('NO'));
          final Rect b = tester.getRect(actionOf('$confirm (3)'));
          expect(a.width, moreOrLessEquals(b.width, epsilon: 0.5));
          expect(a.height, moreOrLessEquals(b.height, epsilon: 0.5));
          if (stacked) {
            expect(a.left, moreOrLessEquals(b.left, epsilon: 0.5));
            expect(a.bottom, lessThan(b.top));
          } else {
            expect(a.top, moreOrLessEquals(b.top, epsilon: 0.5));
            expect(a.right, lessThan(b.left));
          }

          // 倒计时内点不动；归零后仍是同一格，点了返回 true。
          await tester.tapAt(b.center);
          await tester.pump(const Duration(milliseconds: 100));
          expect(countdown, findsOneWidget);
          await tester.pump(const Duration(seconds: 3));
          expect(find.text(confirm), findsOneWidget);
          // 标签变短后 'Done' 一半宽里放得下了，排布仍不变：键不能在手指底下移位。
          expect(tester.getRect(actionOf(confirm)), b);
          expect(tester.getRect(actionOf('NO')), a);
          await tester.tapAt(b.center);
          await settle(tester);
          expect(await result, isTrue);
        },
      );
    }
  }
}
