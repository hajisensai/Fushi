import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/debug_log_page.dart';
import 'package:fushi/src/pages/implementations/error_log_page.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/log_exporter.dart';

// 守住「桌面端日志页有『另存为』按钮、移动端没有（仍有现成分享）」这条
// 不变式。`showSaveLogAction` 读 dart:io 的 host 平台，无法在 widget 测试
// 里 override，因此断言跟随当前 host：桌面 host 应渲染该按钮，移动 host 不应。
// FushiIconButton 用 Semantics(label) 而非 Tooltip，故按图标定位。
const IconData _kSaveIcon = FushiIcons.save;
const IconData _kShareIcon = FushiIcons.share;

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  Widget wrap(Widget child) {
    return TranslationProvider(child: MaterialApp(home: child));
  }

  testWidgets('DebugLogPage shows save-as action iff on desktop', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(wrap(DebugLogPage(sendWithFeedback: (_) async {})));
    await tester.pumpAndSettle();

    expect(
      find.byIcon(_kSaveIcon),
      showSaveLogAction ? findsOneWidget : findsNothing,
    );
    // 现有分享按钮始终在，未被破坏。
    expect(find.byIcon(_kShareIcon), findsOneWidget);
  });

  testWidgets('ErrorLogPage shows save-as action iff on desktop', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(wrap(ErrorLogPage(sendWithFeedback: (_) async {})));
    await tester.pumpAndSettle();

    expect(
      find.byIcon(_kSaveIcon),
      showSaveLogAction ? findsOneWidget : findsNothing,
    );
    expect(find.byIcon(_kShareIcon), findsOneWidget);
  });

  // 日志交给开发者只走应用内反馈：两页的「附带日志提交反馈」按钮调的是注入的回调
  // （设置页注入 openFeedbackWithLogs），不再有独立上传端。
  for (final (String name, Widget Function(Future<void> Function(BuildContext)))
      page
      in <(String, Widget Function(Future<void> Function(BuildContext)))>[
        ('DebugLogPage', (f) => DebugLogPage(sendWithFeedback: f)),
        ('ErrorLogPage', (f) => ErrorLogPage(sendWithFeedback: f)),
      ]) {
    testWidgets(
      '${page.$1} send-with-feedback button calls the injected opener',
      (WidgetTester tester) async {
        int calls = 0;
        await tester.pumpWidget(
          wrap(
            page.$2((BuildContext _) async {
              calls++;
            }),
          ),
        );
        await tester.pumpAndSettle();
        final Finder button = find.byIcon(FushiIcons.forum);
        expect(button, findsOneWidget);
        expect(find.byIcon(FushiIcons.cloudUpload), findsNothing);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(calls, 1);
      },
    );
  }
}
