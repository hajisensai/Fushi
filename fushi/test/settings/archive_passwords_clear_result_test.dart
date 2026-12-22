import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/settings/settings_schema_media_privacy.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:material_ui/material_ui.dart';

/// 「清除已记住的压缩包密码」之后怎么说：有清不掉的文件时不能说「没有记住的密码」。
void main() {
  Future<void> show(
    WidgetTester tester,
    ({int cleared, List<String> kept}) result,
  ) async {
    final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
    FushiToast.navigatorKey = navigator;
    addTearDown(FushiToast.debugReset);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(navigatorKey: navigator, home: const Scaffold()),
      ),
    );
    showArchivePasswordsClearResult(navigator.currentContext!, result);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('清了 0 个、有清不掉的：只列文件', (WidgetTester tester) async {
    await show(tester, (cleared: 0, kept: <String>['/usb/secret.dat']));
    expect(find.textContaining('/usb/secret.dat'), findsOneWidget);
    expect(find.text(t.archive_password_none_remembered), findsNothing);
  });

  testWidgets('清了几个、也有清不掉的：两样都说', (WidgetTester tester) async {
    await show(tester, (cleared: 2, kept: <String>['/usb/secret.dat']));
    expect(find.textContaining('/usb/secret.dat'), findsOneWidget);
    expect(
      find.text(t.archive_password_cleared_toast(count: 2)),
      findsOneWidget,
    );
  });

  testWidgets('确实没有', (WidgetTester tester) async {
    await show(tester, (cleared: 0, kept: const <String>[]));
    expect(find.text(t.archive_password_none_remembered), findsOneWidget);
  });
}
