// 正文用切换过渡（AnimatedSwitcher）换内容时，淡出的旧内容还挂着，它的分组不能和
// 新内容的凑成两个：那会让跳转条在过渡期间弹出来又收起。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/settings/settings_kit_core.dart';

void main() {
  Widget page(String shown, List<String> titles) => MaterialApp(
    home: SettingsKitScaffold(
      title: 'Page',
      bodyBuilder: (_, _, _) => AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        child: SingleChildScrollView(
          key: ValueKey<String>(shown),
          primary: false,
          child: Column(
            children: <Widget>[
              for (final String title in titles)
                SettingsSectionAnchor(
                  title: title,
                  child: SizedBox(height: 200, child: Text(title)),
                ),
            ],
          ),
        ),
      ),
    ),
  );
  final Finder bar = find.byType(SettingsSectionJumpBar);

  testWidgets('switching single-section details never shows the bar', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(page('a', <String>['Online']));
    await tester.pumpAndSettle();
    await tester.pumpWidget(page('b', <String>['External']));
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(bar, findsNothing, reason: 'frame $i');
    }
  });

  testWidgets('the bar follows the incoming content', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(page('a', <String>['One', 'Two']));
    await tester.pumpAndSettle();
    expect(bar, findsOne);
    await tester.pumpWidget(page('b', <String>['Three', 'Four']));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester
          .widget<SettingsSectionJumpBar>(bar)
          .sections
          .map(((String, String) s) => s.$2),
      <String>['Three', 'Four'],
    );
  });
}
