import 'package:flutter/gestures.dart';
import 'package:flutter_inappwebview_linux/flutter_inappwebview_linux.dart'
    show LinuxWebViewPointerScrollInterceptor;
import 'package:flutter_inappwebview_windows/flutter_inappwebview_windows.dart'
    show WebViewPointerScrollInterceptor;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_field_value_view.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_inappwebview_platform.dart';

/// #6277 之后 Windows / Linux 的 WebView 会先认领滚轮。字段预览高度跟内容走、自己不滚，
/// 必须把滚轮让给外层列表，否则鼠标停在预览上整页滚不动。
void main() {
  setUpAll(installFakeInAppWebViewPlatform);

  testWidgets('字段预览不认领滚轮', (WidgetTester tester) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: const MaterialApp(
          home: Scaffold(
            body: AnkiFieldValueView(
              label: 'Meaning',
              value: '<b>library</b>',
              mode: AnkiFieldViewMode.preview,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final BuildContext web = tester.element(
      find.byKey(const ValueKey<String>('anki-field-web-Meaning')),
    );
    const PointerScrollEvent event = PointerScrollEvent(
      scrollDelta: Offset(0, 100),
    );
    expect(WebViewPointerScrollInterceptor.maybeConsume(web, event), isTrue);
    expect(
      LinuxWebViewPointerScrollInterceptor.maybeConsume(web, event),
      isTrue,
    );
  });
}
