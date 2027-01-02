import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/webview_hover_presence.dart';
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';

/// PR #6415 复核：页内悬停查词要知道「鼠标此刻是否直接压在这块 WebView 上」。Windows 的
/// WebView2 是纹理、不发 `mouseleave`，弹窗关掉 / 换文档时各平台也不补 `mousemove`，由
/// Flutter 命中测试报给页内。
void main() {
  const Offset webViewOrigin = Offset(100, 50);

  Widget app({required WebViewHoverTracker tracker, required bool popup}) =>
      Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: <Widget>[
            Positioned(
              left: webViewOrigin.dx,
              top: webViewOrigin.dy,
              width: 600,
              height: 500,
              child: WebViewHoverPresence(
                tracker: tracker,
                child: const ColoredBox(color: Color(0xFFFFFFFF)),
              ),
            ),
            if (popup) ...<Widget>[
              Positioned.fill(
                child: LookupDismissBarrier(
                  onTapDismiss: (Offset _) {},
                  onSwipeDismiss: () {},
                  swipeEnabled: false,
                  sensitivity: 0.5,
                  shortcutSurface: null,
                ),
              ),
              const Positioned(
                left: 300,
                top: 300,
                width: 200,
                height: 200,
                child: ColoredBox(color: Color(0xFF000000)),
              ),
            ],
          ],
        ),
      );

  testWidgets('进 / 出 / 弹窗开关一轮：不动鼠标也按命中测试报在场与位置（WebView 局部坐标）', (
    WidgetTester tester,
  ) async {
    final List<String> js = <String>[];
    final WebViewHoverTracker tracker = WebViewHoverTracker(
      (String source) async => js.add(source),
    );
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(10, 10));
    addTearDown(mouse.removePointer);
    await tester.pumpWidget(app(tracker: tracker, popup: false));
    expect(js, isEmpty, reason: '鼠标还没到 WebView 上');

    await mouse.moveTo(const Offset(350, 350));
    await tester.pump();
    expect(js, <String>[hoverPointerEnteredJs(const Offset(250, 300))]);

    // 查出弹窗：遮罩盖上来，鼠标没动。
    js.clear();
    await tester.pumpWidget(app(tracker: tracker, popup: true));
    await tester.pump();
    expect(js, <String>[kHoverPointerLeftJs]);

    // 鼠标移进弹窗，关窗：停在哪就报哪。
    js.clear();
    await mouse.moveTo(const Offset(400, 420));
    await tester.pump();
    expect(js, isEmpty);
    await tester.pumpWidget(app(tracker: tracker, popup: false));
    await tester.pump();
    expect(js, <String>[hoverPointerEnteredJs(const Offset(300, 370))]);

    // 移到工具栏（WebView 之外）。
    js.clear();
    await mouse.moveTo(const Offset(10, 10));
    await tester.pump();
    expect(js, <String>[kHoverPointerLeftJs]);
  });

  testWidgets('换了新文档：鼠标还压在上面就补报最后位置；不在就不报', (WidgetTester tester) async {
    final List<String> js = <String>[];
    final WebViewHoverTracker tracker = WebViewHoverTracker(
      (String source) async => js.add(source),
    );
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(200, 200));
    addTearDown(mouse.removePointer);
    await tester.pumpWidget(app(tracker: tracker, popup: false));
    await mouse.moveTo(const Offset(350, 350));
    await mouse.moveTo(const Offset(360, 350));
    await tester.pump();
    js.clear();
    tracker.documentReady();
    expect(js, <String>[hoverPointerEnteredJs(const Offset(260, 300))]);

    await mouse.moveTo(const Offset(10, 10));
    js.clear();
    tracker.documentReady();
    expect(js, isEmpty);
  });

  test('每块带页内悬停查词的 WebView 都接上在场上报与新文档补报', () {
    for (final (String, String) site in <(String, String)>[
      (
        'lib/src/pages/implementations/reader_fushi/webview.part.dart',
        '_bodyHover',
      ),
      (
        'lib/src/pages/implementations/reader_fushi/lyrics.part.dart',
        '_lyricsHover',
      ),
      ('lib/src/media/manga/reader/manga_fushi_page.dart', '_hover'),
      ('lib/src/pages/implementations/srs/srs_card_face.dart', '_hover'),
      ('lib/src/web_browser/tab_view/web_browser_tab_view.dart', '_hover'),
    ]) {
      final String source = File(site.$1).readAsStringSync();
      expect(
        RegExp(
          'WebViewHoverPresence\\(\\s*tracker: ${site.$2},',
        ).hasMatch(source),
        isTrue,
        reason: site.$1,
      );
      expect(source, contains('${site.$2}.documentReady();'), reason: site.$1);
    }
  });

  test('视频页：鼠标离开查词面（进浮层 / 出窗口）时忘掉 Shift 反查用的位置', () {
    final String source = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    expect(
      RegExp(
        r'void _handlePointerLeftLookupSurface\(\) \{[^}]*'
        r'_lastGlobalPointerPos = Offset\.zero;',
      ).hasMatch(source),
      isTrue,
    );
  });
}
