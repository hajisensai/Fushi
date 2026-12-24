// BUG-6391 Linux 端到端：竖排正文的长音符、句号必须画成竖排形。
//
// Linux 的阅读器正文是 WPE WebView。它在竖排里不自动开字体的 `vert`，修复前 ー 是一条
// 横线、。 落在字格左下。本测走生产路径开书（竖排 × 翻页 / 滚动 / VN），在正文里插两个
// 继承正文样式的大字格，截 WebView 真像素量墨迹：ー 必须竖长，。 必须在右上。
// 同一张图里再放一个 `font-feature-settings: normal` 的 ー 作对照，只打印不断言：它哪天
// 也变成竖长，就是引擎修好了，`VerticalGlyphFeatures` 的 Linux 分支可以删。
//
// Docker（Xvfb，从仓库根）：
//   bash tool/linux/itest_in_docker.sh integration_test/linux_reader_vertical_glyphs_itest.dart
// 容器里要有「文档」目录（`xdg-user-dir DOCUMENTS` 有输出，否则 app 起不来）和一套带 `vert`
// 的日文字体（没有就画成方框，断言会红）；`fushi-linux-build:trixie` 两样都没带。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show ReaderFushiPage;
import 'package:fushi/src/reader/reader_view_mode.dart';

import 'helpers/library_fixture.dart'
    show openBookViaProductionPath, seedReaderBook;
import 'helpers/observe_capture.dart';
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const Key _kContentReadyKey = ValueKey<String>('fushi_content_ready');
const String _tag = '[linux-vertical-glyphs]';
const int _cell = 100;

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

bool _readerGone() => find.byType(ReaderFushiPage).evaluate().isEmpty;

Future<void> _closeReader(WidgetTester tester) async {
  if (_readerGone()) return;
  Navigator.of(tester.element(find.byType(ReaderFushiPage))).pop();
  await _waitFor(tester, _readerGone, 'reader closed', maxPolls: 40);
  await tester.pump(const Duration(seconds: 1));
}

/// 白底黑字的字格，其余样式全继承正文；返回视口宽与 body 的特性值。
const String _probeJs =
    '''
(function() {
  function cell(id, ch, left, extra) {
    var e = document.createElement('div');
    e.id = id; e.textContent = ch;
    e.style.cssText = 'position:fixed;top:200px;left:' + left + 'px;width:${_cell}px;' +
      'height:${_cell}px;margin:0;padding:0;font-size:${_cell}px;line-height:1;text-indent:0;' +
      'background:#fff;color:#000;z-index:2147483647;visibility:visible;' + extra;
    document.body.appendChild(e);
  }
  cell('vg-bar', '\u30fc', 200, '');
  cell('vg-stop', '\u3002', 320, '');
  cell('vg-plain', '\u30fc', 440, 'font-feature-settings:normal;');
  var body = getComputedStyle(document.body);
  return JSON.stringify({width: window.innerWidth, mode: body.writingMode,
    features: body.fontFeatureSettings});
})()
''';

/// 字格里暗像素的包围盒（CSS 像素，相对字格左上角）。
Rect _ink(ByteData rgba, int imageWidth, double scale, int left) {
  double minX = double.infinity, minY = double.infinity, maxX = -1, maxY = -1;
  final int size = (_cell * scale).floor();
  final int x0 = (left * scale).ceil();
  final int y0 = (200 * scale).ceil();
  for (int y = 0; y < size - 1; y++) {
    for (int x = 0; x < size - 1; x++) {
      if (rgba.getUint8(((y0 + y) * imageWidth + x0 + x) * 4) > 110) continue;
      if (x < minX) minX = x.toDouble();
      if (x > maxX) maxX = x.toDouble();
      if (y < minY) minY = y.toDouble();
      if (y > maxY) maxY = y.toDouble();
    }
  }
  if (maxX < 0) return Rect.zero;
  return Rect.fromLTRB(
    minX / scale,
    minY / scale,
    (maxX + 1) / scale,
    (maxY + 1) / scale,
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'BUG-6391: Linux vertical reader paints vertical glyph forms',
    timeout: const Timeout(Duration(minutes: 12)),
    (WidgetTester tester) async {
      if (!Platform.isLinux) return;
      await runFushiItest(
        label: 'linux-vertical-glyphs',
        body: () async {
          await launchFushiTestApp();
          expect(await waitForHome(tester), isTrue, reason: 'home must render');
          await tester.pump(const Duration(seconds: 2));
          final String bookKey = await seedReaderBook(
            tester,
            fileName: 'bug6391_linux_vertical_glyphs.epub',
          );
          final ReaderFushiSource source = ReaderFushiSource.instance;
          final List<String> failures = <String>[];

          for (final String mode in <String>['paginated', 'continuous', 'vn']) {
            await source.setReaderWritingMode('vertical-rl');
            await source.setReaderViewMode(ReaderViewMode.fromStored(mode));
            await tester.pump(const Duration(seconds: 1));
            await openBookViaProductionPath(tester, bookKey);
            await _waitFor(
              tester,
              () => find.byKey(_kContentReadyKey).evaluate().isNotEmpty,
              '$mode reader content',
            );
            await _waitFor(tester, readerWebViewReady, '$mode debug hooks');
            await tester.pump(const Duration(seconds: 2));

            final Object? raw = await ReaderFushiPage.debugEvaluateJavascript!(
              _probeJs,
            );
            final Map<String, dynamic> info =
                jsonDecode(raw.toString()) as Map<String, dynamic>;
            debugPrint('$_tag $mode $info');
            await tester.pump(const Duration(seconds: 1));
            await captureReaderWebView('vertical-glyphs-$mode');
            final Uint8List? png = await ReaderFushiPage.debugCaptureWebView!();
            expect(png, isNotNull, reason: '$mode: WebView capture');
            final ui.Image image = (await (await ui.instantiateImageCodec(
              png!,
            )).getNextFrame()).image;
            final ByteData rgba = (await image.toByteData())!;
            final double scale = image.width / (info['width'] as num);
            final Rect bar = _ink(rgba, image.width, scale, 200);
            final Rect stop = _ink(rgba, image.width, scale, 320);
            final Rect plain = _ink(rgba, image.width, scale, 440);
            image.dispose();
            debugPrint('$_tag $mode bar=$bar stop=$stop control=$plain');

            if (info['mode'] != 'vertical-rl') {
              failures.add('$mode: not laid out vertically');
            }
            if (bar.isEmpty || bar.height < bar.width * 2) {
              failures.add('$mode: U+30FC is not a vertical bar ($bar)');
            }
            if (stop.isEmpty ||
                stop.center.dx < _cell / 2 ||
                stop.center.dy > _cell / 2) {
              failures.add('$mode: U+3002 is not at the top right ($stop)');
            }
            await _closeReader(tester);
          }
          expect(failures, isEmpty);
        },
      );
    },
  );
}
