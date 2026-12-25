import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:material_ui/material_ui.dart';

/// 页头大字顶栏的 [FushiFloatingChromeBar.secondaryInline]：宽窗放得下时二级页签跟在
/// 一级切换后面同一行，省掉第二行；放不下、手机、或没要求时照旧排在下方。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  Future<({Rect tabs, Rect secondary, double inset})> pump(
    WidgetTester tester, {
    required double width,
    required bool inline,
    double secondaryWidth = 300,
  }) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final FushiFloatingChromeController controller =
        FushiFloatingChromeController();
    addTearDown(controller.dispose);
    final FushiShellActionsSlot slot = FushiShellActionsSlot();
    addTearDown(slot.dispose);
    double inset = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FushiShellTitleScope(
            title: '',
            child: FushiFloatingChromeScope(
              controller: controller,
              child: FushiFloatingChromeOverlay(
                masthead: true,
                chrome: FushiFloatingChromeBar(
                  tabs: const SizedBox(
                    key: ValueKey<String>('tabs'),
                    width: 200,
                    height: 48,
                  ),
                  slot: slot,
                  secondaryInline: inline,
                  secondary: SizedBox(
                    key: const ValueKey<String>('secondary'),
                    width: secondaryWidth,
                    height: 48,
                  ),
                ),
                child: Builder(
                  builder: (BuildContext context) {
                    inset = FushiFloatingChromeInset.of(context);
                    return const SizedBox.expand();
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (
      tabs: tester.getRect(find.byKey(const ValueKey<String>('tabs'))),
      secondary: tester.getRect(
        find.byKey(const ValueKey<String>('secondary')),
      ),
      inset: inset,
    );
  }

  testWidgets('宽窗放得下：同一行、内容让位变小', (WidgetTester tester) async {
    final below = await pump(tester, width: 1400, inline: false);
    expect(below.secondary.top, greaterThanOrEqualTo(below.tabs.bottom));
    final inline = await pump(tester, width: 1400, inline: true);
    expect(inline.secondary.left, greaterThan(inline.tabs.right));
    expect(inline.secondary.top, lessThan(inline.tabs.bottom));
    expect(inline.inset, lessThan(below.inset));
  });

  testWidgets('放不下或手机：照旧排在下方', (WidgetTester tester) async {
    final tight = await pump(
      tester,
      width: 1000,
      inline: true,
      secondaryWidth: 900,
    );
    expect(tight.secondary.top, greaterThanOrEqualTo(tight.tabs.bottom));
    final phone = await pump(tester, width: 390, inline: true);
    expect(phone.secondary.top, greaterThanOrEqualTo(phone.tabs.bottom));
  });
}
