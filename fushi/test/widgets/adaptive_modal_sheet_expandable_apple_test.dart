import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

/// Apple 窄屏的可展开弹层（AI 助手、会话列表、遥控布局编辑器）：先停在半屏，上拉
/// 展开到约 92% 屏高，下拉收回、再下拉关闭；软键盘弹出时自动展开。
void main() {
  const Size window = Size(400, 800);
  const Key bodyKey = ValueKey<String>('sheet-body');

  Future<void> open(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = window;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: true,
        ).copyWith(platform: TargetPlatform.iOS),
        home: FushiGlassScope(
          child: Scaffold(
            body: Builder(
              builder: (BuildContext context) => Center(
                child: TextButton(
                  onPressed: () => adaptiveModalSheet<void>(
                    context: context,
                    expandable: true,
                    // 与真实调用点同形：自带半屏高的内容。
                    builder: (BuildContext _) => const SizedBox(
                      key: bodyKey,
                      height: 440,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Text('footer'),
                      ),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(bodyKey), findsOneWidget);
  }

  /// 弹层上沿 = 内容上沿往上让出拖动条的 22。
  double sheetTop(WidgetTester tester) =>
      tester.getRect(find.byKey(bodyKey)).top - 22;

  Offset handle(WidgetTester tester) =>
      Offset(window.width / 2, sheetTop(tester) + 8);

  testWidgets('上拉展开到 92% 屏高，内容跟着撑满；下拉收回，再下拉关闭', (WidgetTester tester) async {
    await open(tester);
    expect(sheetTop(tester), closeTo(window.height * 0.45, 12));

    await tester.dragFrom(handle(tester), const Offset(0, -260));
    await tester.pumpAndSettle();
    expect(sheetTop(tester), closeTo(window.height * 0.08, 12));
    expect(tester.getRect(find.byKey(bodyKey)).height, greaterThan(650));

    await tester.dragFrom(handle(tester), const Offset(0, 260));
    await tester.pumpAndSettle();
    expect(sheetTop(tester), closeTo(window.height * 0.45, 12));

    await tester.dragFrom(handle(tester), const Offset(0, 340));
    await tester.pumpAndSettle();
    expect(find.byKey(bodyKey), findsNothing);
  });

  testWidgets('软键盘弹出：自动展开，内容整块留在键盘上方', (WidgetTester tester) async {
    await open(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(sheetTop(tester), closeTo(window.height * 0.08, 12));
    expect(
      tester.getRect(find.text('footer')).bottom,
      lessThanOrEqualTo(window.height - 300 + 0.5),
    );
  });
}
