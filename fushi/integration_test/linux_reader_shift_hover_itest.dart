// BUG-6385 Linux 端到端：阅读器按住 Shift 悬停查词。
//
// Linux 的阅读器正文是 WPE WebView（packages/flutter_inappwebview_linux），悬停查词走
// JS 腿：页面 `mousemove` 看 `e.shiftKey`（`window.__fushiHoverKey`）。键盘留在 Flutter
// （WebView `autofocus: false`），WebView 没焦点时 Shift 键事件到不了原生侧；修复前
// 修饰键只随按键同步，指针事件一律 `shiftKey=false`，按住 Shift 悬停永远不查词。
//
// 本测走用户的真实路径：词典 + 书入库 → 生产路径开书 → 焦点留在阅读器（不点进
// WebView）→ 按住 Shift → 鼠标横扫 testword。证据：
//   ① DOM 侧 `mousemove` 带 `shiftKey=true` 的计数 > 0（根因层）；
//   ② 弹窗出现且释义含 testword（用户看到的结果）；
//   ③ 松开 Shift 再扫一遍：DOM 收到 mousemove 但 shiftKey 全 false，不出弹窗（门控没被打穿）。
//
// Docker（Xvfb，从仓库根）：
//   bash tool/linux/itest_in_docker.sh integration_test/linux_reader_shift_hover_itest.dart
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show ReaderFushiPage;

import 'helpers/library_fixture.dart'
    show openBookViaProductionPath, seedDictionary, seedReaderBook;
import 'helpers/observe_capture.dart';
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const Key _kWebViewKey = ValueKey<String>('fushi_webview');
const Key _kContentReadyKey = ValueKey<String>('fushi_content_ready');
const String _tag = '[linux-shift-hover]';

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() ready,
  String label, {
  int maxPolls = 120,
}) async {
  for (int i = 0; i < maxPolls; i++) {
    if (ready()) return;
    await tester.pump(const Duration(milliseconds: 500));
  }
  fail('timed out waiting for $label');
}

/// 顶层弹窗是否可见且释义里含 [needle]。
Future<bool> _popupShows(String needle) async {
  final Future<dynamic> Function(String)? evalTop =
      ReaderFushiPage.debugEvaluateTopPopup;
  if (evalTop == null) return false;
  try {
    final dynamic raw = await evalTop(
      "(document.body && document.body.innerText || '').indexOf('$needle') >= 0",
    );
    return raw == true || raw == 'true' || raw == 1;
  } catch (_) {
    return false;
  }
}

Future<bool> _waitPopup(
  WidgetTester tester,
  String needle, {
  int maxPolls = 24,
}) async {
  for (int i = 0; i < maxPolls; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    if (await _popupShows(needle)) return true;
  }
  return false;
}

int _asInt(dynamic raw) => raw is num ? raw.toInt() : int.parse('$raw');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'BUG-6385: Linux reader Shift-hover lookup without WebView focus',
    timeout: const Timeout(Duration(minutes: 12)),
    (WidgetTester tester) async {
      if (!Platform.isLinux) return;
      await runFushiItest(
        label: 'linux-shift-hover',
        body: () async {
          await launchFushiTestApp();
          expect(await waitForHome(tester), isTrue, reason: 'home must render');
          await tester.pump(const Duration(seconds: 2));

          expect(
            await seedDictionary(tester),
            isTrue,
            reason: 'generated test dictionary must be installed',
          );
          final String bookKey = await seedReaderBook(
            tester,
            fileName: 'bug6370_linux_shift_hover.epub',
          );
          await openBookViaProductionPath(tester, bookKey);
          await _waitFor(
            tester,
            () => find.byKey(_kWebViewKey).evaluate().isNotEmpty,
            'reader WebView',
          );
          await _waitFor(
            tester,
            () => find.byKey(_kContentReadyKey).evaluate().isNotEmpty,
            'reader content',
          );
          await _waitFor(
            tester,
            readerWebViewReady,
            'reader debug hooks',
            maxPolls: 20,
          );
          await tester.pump(const Duration(seconds: 2));

          final Future<dynamic> Function(String)? runJs =
              ReaderFushiPage.debugEvaluateJavascript;
          expect(runJs, isNotNull, reason: 'reader must expose the JS hook');
          await _drive(tester, runJs!);
        },
      );
    },
  );
}

Future<void> _drive(
  WidgetTester tester,
  Future<dynamic> Function(String) runJs,
) async {
  // 前提：键盘焦点不在 WebView（用户不点正文、直接按 Shift 悬停的场景）。
  final String? focused = FocusManager.instance.primaryFocus?.debugLabel;
  debugPrint('$_tag primary focus=$focused');
  expect(
    focused,
    isNot(contains('flutter_inappwebview_linux')),
    reason: 'the WebView must not hold keyboard focus for this scenario',
  );

  await runJs('''
    window.__mm = 0; window.__mmShift = 0;
    document.addEventListener('mousemove', function(e) {
      window.__mm++; if (e.shiftKey) window.__mmShift++;
    }, true);
    'ok'
  ''');

  final dynamic rectRaw = await runJs('''
    (function() {
      var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      var n; while ((n = walker.nextNode())) {
        var i = n.textContent.indexOf('testword');
        if (i >= 0) {
          var r = document.createRange();
          r.setStart(n, i); r.setEnd(n, i + 8);
          var b = r.getBoundingClientRect();
          if (b.width > 0 && b.height > 0)
            return JSON.stringify({x: b.left, y: b.top, w: b.width, h: b.height});
        }
      }
      return null;
    })()
  ''');
  debugPrint('$_tag testword rect=$rectRaw');
  expect(rectRaw, isNotNull, reason: 'testword must be laid out on screen');
  final RegExp numRe = RegExp(r'"(x|y|w|h)":\s*(-?[\d.]+)');
  final Map<String, double> rect = <String, double>{
    for (final Match m in numRe.allMatches(rectRaw.toString()))
      m.group(1)!: double.parse(m.group(2)!),
  };
  final Offset webViewTopLeft = tester.getTopLeft(find.byKey(_kWebViewKey));
  final double wordY = webViewTopLeft.dy + rect['y']! + rect['h']! / 2;
  final double wordX0 = webViewTopLeft.dx + rect['x']! + 2;
  final double wordX1 = webViewTopLeft.dx + rect['x']! + rect['w']! - 2;

  await tester.sendEventToBinding(
    PointerAddedEvent(
      kind: PointerDeviceKind.mouse,
      position: Offset(wordX0 - 40, wordY),
    ),
  );

  Future<void> sweep() async {
    for (double x = wordX0 - 24; x <= wordX1; x += 6) {
      await tester.sendEventToBinding(
        PointerHoverEvent(
          kind: PointerDeviceKind.mouse,
          position: Offset(x, wordY),
        ),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    await tester.pump(const Duration(milliseconds: 300));
  }

  // ── ③ 先做对照：不按 Shift 横扫 → DOM 收到 mousemove、shiftKey 全 false、不查词 ──
  expect(await _popupShows('testword'), isFalse, reason: '起点无弹窗');
  await sweep();
  final int plainMoves = _asInt(await runJs('window.__mm'));
  final int plainShift = _asInt(await runJs('window.__mmShift'));
  final bool plainPopup = await _waitPopup(tester, 'testword', maxPolls: 8);
  debugPrint(
    '$_tag no-shift sweep: domMoves=$plainMoves shiftMoves=$plainShift popup=$plainPopup',
  );
  expect(plainMoves, greaterThan(0), reason: 'hover must reach the page DOM');
  expect(plainShift, 0);
  expect(plainPopup, isFalse, reason: 'plain hover must not look up');

  // ── ①② 按住 Shift（键盘焦点仍在阅读器）横扫 ──
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  try {
    await sweep();
    final int shiftMoves = _asInt(await runJs('window.__mmShift'));
    final bool popup = await _waitPopup(tester, 'testword');
    final ObserveShot shot = await captureFlutterFrame(
      tester,
      'linux_shift_hover_popup',
      settle: false,
    );
    debugPrint(
      '$_tag shift sweep: shiftMoves=$shiftMoves popup=$popup shot=${shot.path}',
    );
    expect(
      shiftMoves,
      greaterThan(0),
      reason: 'mousemove under a held Shift must carry shiftKey=true',
    );
    expect(popup, isTrue, reason: 'Shift-hover over testword must look it up');
  } finally {
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  }
}
