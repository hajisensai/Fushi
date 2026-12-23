import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_theme_cross_fade.dart';
import 'package:material_ui/material_ui.dart';

/// 换主题只重建一次、旧画面淡出；关着时直接切。
void main() {
  Future<int Function()> pump(
    WidgetTester tester, {
    required bool enabled,
  }) async {
    int builds = 0;
    final Widget child = Builder(
      builder: (BuildContext context) {
        builds++;
        return ColoredBox(color: Theme.of(context).colorScheme.surface);
      },
    );
    Widget app(Brightness b) => Theme(
      data: ThemeData(brightness: b),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: FushiThemeCrossFade(enabled: enabled, child: child),
      ),
    );
    await tester.pumpWidget(app(Brightness.light));
    await tester.pumpWidget(app(Brightness.dark));
    return () => builds;
  }

  testWidgets('换主题：子树只重建一次，淡变期间不再重建', (WidgetTester tester) async {
    final int Function() builds = await pump(tester, enabled: true);
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(builds(), 2);
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('关着（墨水屏 / 首帧）：直接切，没有动画', (WidgetTester tester) async {
    await pump(tester, enabled: false);
    expect(tester.hasRunningAnimations, isFalse);
  });
}
