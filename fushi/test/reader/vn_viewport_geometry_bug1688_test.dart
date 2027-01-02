import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_engine_sources.dart';

/// BUG-1688 守卫 —— VN view-mode 的可用盒必须与分页/连续 shell 同源。
///
/// 回归形态（已在 macOS live WebView 上复现，见
/// `integration_test/reader_vn_chrome_inset_dom_test.dart`）：VN shell 从不写
/// `--chrome-top-inset / --chrome-bottom-inset / --page-width / --page-height`，
/// `setChromeInsets` 还是个 `return null` 的空壳、`updatePageSize` 整个忽略入参。
/// 于是 `.fushi-vn-stage` 的 `padding: calc(...vh + var(--chrome-*-inset, 0px))`
/// 恒取 0px、量尺 `createScreenMeasurement` 恒退回 `100vw/100vh`，每屏都被切成
/// "刚好填满整个视口" → 首尾行落进顶栏/底栏覆盖区。iOS 上再叠刘海与 home
/// indicator，预留带最厚，所以表现最严重（"VN 模式基本不可用"）。
///
/// headless WebView 在 CI 跑不到，几何行为由上面那条集成测试在真实 WebView 上守；
/// 本文件只锁源码结构不回退——即"这四个变量确实有人写、量尺确实照真实屏盒量"。
void main() {
  late String shell;

  setUpAll(() {
    shell = readerEngineModeJs(ReaderViewMode.vn);
  });

  group('BUG-1688 VN viewport geometry guard', () {
    test('VN rewrites the viewport meta exactly like the other two shells', () {
      // iOS 真机实测：缺这段时 WKWebView 按默认 980 CSS px 布局再整体缩放
      // （innerWidth=980 对 dartPageWidth=375），正文缩到约四成大小、所有按 px
      // 下发的量全被按错单位解释。Android 默认 device-width、桌面窗口普遍 ≥980，
      // 所以这个缺口只在 iOS 上显形——即"iOS 上 VN 不可用"的主因。
      expect(
        shell.contains(readerEngineFile('core')),
        isTrue,
        reason:
            'VN shell must inline the SAME viewport-meta rewrite the '
            'paginated/continuous shells run in their initialize()',
      );
      expect(
        shell.contains('applyViewportMeta: function()'),
        isTrue,
        reason: 'VN shell must own a viewport-meta applier',
      );
      // 必须排在写几何变量之前：meta 改的是 CSS 像素空间本身。
      final int metaAt = shell.indexOf('this.applyViewportMeta();');
      final int varsAt = shell.indexOf('this.applyViewportVars();');
      expect(
        metaAt,
        greaterThan(-1),
        reason: 'initialize must call applyViewportMeta',
      );
      expect(
        metaAt,
        lessThan(varsAt),
        reason:
            'the viewport meta defines the CSS pixel space, so it must '
            'land before any px-valued geometry var is written',
      );
    });

    test(
      'VN initialize applies the chrome insets + page box from the config',
      () {
        expect(
          shell.contains('applyViewportVars: function()'),
          isTrue,
          reason: 'VN shell must own a viewport-var applier',
        );
        for (final String pair in <String>[
          '__fushiReaderGeometry.chromeInsets(\n'
              '        C.chromeTopInset, C.chromeBottomInset, '
              'C.chromeLeftInset, C.chromeRightInset);',
          "['--chrome-top-inset', px(top)]",
          "['--chrome-bottom-inset', px(bottom)]",
          "['--chrome-left-inset', px(left)]",
          "['--chrome-right-inset', px(right)]",
        ]) {
          expect(
            shell.contains(pair),
            isTrue,
            reason:
                'VN must push the Dart-side chrome insets into the document '
                '($pair missing) — otherwise the stage lays out over the chrome',
          );
        }
        expect(
          shell.contains(
            '__fushiReaderGeometry.pageBox(pageWidth, pageHeight, pageHeight);',
          ),
          isTrue,
          reason: 'VN must publish --page-width for the screen measurement',
        );
        expect(
          shell.contains("setVar('--page-height', pageHeight + 'px')"),
          isTrue,
          reason: 'VN must publish --page-height for the screen measurement',
        );
        // 必须排在建舞台/切屏之前：fitScreensToViewport 是按当前屏盒切的。
        final int applyAt = shell.indexOf('this.applyViewportVars();');
        final int stageAt = shell.indexOf('this.ensureStage();');
        final int buildAt = shell.indexOf('this.buildScreens();');
        expect(
          applyAt,
          greaterThan(-1),
          reason: 'initialize must call applyViewportVars',
        );
        expect(
          applyAt,
          lessThan(stageAt),
          reason: 'viewport vars must land before the stage is built',
        );
        expect(
          applyAt,
          lessThan(buildAt),
          reason: 'viewport vars must land before screens are split',
        );
      },
    );

    test('setChromeInsets is a real implementation, not the old no-op stub', () {
      expect(
        shell.contains(
          'setChromeInsets: function(topPx, bottomPx, leftPx, rightPx) { return null; }',
        ),
        isFalse,
        reason:
            'the no-op setChromeInsets stub dropped every inset update '
            'Dart pushed (chrome.part.dart _applyChromeInsets) — VN then laid '
            'out under the top/bottom chrome',
      );
      expect(
        shell.contains(
          '__fushiReaderGeometry.chromeInsets(topPx, bottomPx, leftPx, rightPx);',
        ),
        isTrue,
        reason: 'setChromeInsets must write all four inset variables',
      );
      expect(
        shell.contains('this._refitForGeometry(preserveDockedPosition);') &&
            shell.contains(
              'this.refitScreensToCurrentViewport(undefined, false, hold.charOffset, hold.dockInkStart);',
            ),
        isTrue,
        reason:
            'an inset change resizes the usable box, so the screens must '
            'be re-split — padding alone leaves the old overflowing screen',
      );
    });

    test('updatePageSize consumes its arguments', () {
      expect(
        shell.contains('updatePageSize: function(width, height, '),
        isTrue,
        reason: 'VN must keep the host-compat updatePageSize shim',
      );
      expect(
        shell.contains('var w = Math.round(Number(width) || 0);'),
        isTrue,
        reason:
            'updatePageSize must read its width argument (it used to '
            'ignore both, leaving --page-width unset forever)',
      );
      expect(
        shell.contains('var h = Math.round(Number(height) || 0);'),
        isTrue,
        reason: 'updatePageSize must read its height argument',
      );
    });

    test('the screen measurement mirrors the real .fushi-vn-screen box', () {
      // BUG-2575：量尺与真实屏共用 `.fushi-vn-screen`，样式表里的
      // `width/height: 100% !important` 会压过普通内联值，所以必须以 important
      // 写入（行为级覆盖见 vn_measure_box_restore_progress_behavior_test）。
      expect(
        shell.contains(
          "root.style.setProperty('width', screenBox.width + 'px', 'important');",
        ),
        isTrue,
        reason:
            'the measurement probe must be sized from the live screen rect '
            'with !important priority',
      );
      expect(
        shell.contains(
          "root.style.setProperty('height', screenBox.height + 'px', 'important');",
        ),
        isTrue,
        reason:
            'the measurement probe must be sized from the live screen rect '
            'with !important priority',
      );
      // 兜底分支保留（首屏极早期还没有屏盒），但不能是唯一路径。
      expect(
        shell.contains(
          "root.style.setProperty('width', 'var(--page-width, 100vw)', 'important');",
        ),
        isTrue,
        reason: 'the pre-layout fallback sizing must stay as a fallback',
      );
    });
  });
}
