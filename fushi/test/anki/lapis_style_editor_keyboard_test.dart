import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'lapis_style_editor_harness.dart';

/// BUG-6298：手机上键盘弹起时保存键跟到键盘上沿，窄屏预览按比例让位、不溢出。
void main() {
  testWidgets('窄屏键盘弹起：保存键可见，预览与控件都留得下', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await pumpEditor(tester, initialCustomCss: '');
    expect(tester.takeException(), isNull);
    tester.view.viewInsets = const FakeViewPadding(bottom: 336);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byIcon(FushiIcons.save)).bottom,
      lessThan(844 - 336),
    );
    expect(tester.takeException(), isNull);
  });
}
