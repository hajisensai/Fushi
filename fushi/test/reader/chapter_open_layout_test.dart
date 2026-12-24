@Tags(<String>['chrome'])
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_chapter_head.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_layout_geometry.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/webview/webview_event_bridge.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/node_runtime.dart';
import '../helpers/reader_engine_js_fixture.dart';

/// 开章只排一次版：真 Chrome 里按生产的下发方式（净化链产物 + [ReaderChapterHead] 填好的
/// `<head>` + `defer` 引擎脚本 + boot）打开一章，三种 view mode × 横竖排。只数次数，不量耗时。
///
///  * 装引擎期间的排版次数是个小常数，与章长、VN 的屏数无关；根元素的内联样式（几何变量）
///    一个字都不变（含左右安全区、取整的边距、双页时并进右边距的列宽余数）；
///  * 窗口在下发之后变过：引擎按 config 的几何改写，不停在 `<head>` 里的旧值；
///  * 图片上限不写在根元素上，但图片读得到；
///  * VN 免实测放行的屏一旦估错，显示时按实测重切，结果与全程实测一致；冲着某个位置来的跳转
///    （章末、字符偏移、往前翻）仍落在目标所在的那一屏，不停在那一段的开头。
void main() {
  const ReaderLayoutGeometry geometry = ReaderLayoutGeometry(
    chromeTopInset: 10,
    chromeBottomInset: 14,
    // 左右不等、和为奇数：双页时可用宽除不尽 2，余数要并进右边距。
    chromeLeftInset: 7,
    chromeRightInset: 4,
    pageWidth: 420,
    pageHeight: 760,
    marginTop: 2,
    marginBottom: 2,
    marginLeft: 3,
    marginRight: 3,
  );
  const ReaderLayoutGeometry resized = ReaderLayoutGeometry(
    chromeTopInset: 10,
    chromeBottomInset: 14,
    // 左右不等、和为奇数：双页时可用宽除不尽 2，余数要并进右边距。
    chromeLeftInset: 7,
    chromeRightInset: 4,
    pageWidth: 420,
    pageHeight: 600,
    marginTop: 2,
    marginBottom: 2,
    marginLeft: 3,
    marginRight: 3,
  );
  final String image =
      'data:image/svg+xml,'
      '${Uri.encodeComponent('<svg xmlns="http://www.w3.org/2000/svg" width="700" height="900"/>')}';
  final String longParagraph =
      '<p>${'何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している。' * 30}</p>';
  final String chapter =
      '<html><head><title>t</title></head><body>'
      '${<String>[for (int i = 0; i < 160; i++) '<p>　$i<ruby>吾輩<rt>わがはい</rt></ruby>は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。</p>'].join('\n')}'
      '<p><img src="$image"/></p>'
      // 一屏装不下的长段：VN 必须真的量、真的拆。
      '$longParagraph<p>短い。</p>$longParagraph'
      '</body></html>';

  Future<Map<String, Object?>> page(
    ReaderViewMode mode,
    String writingMode, [
    ReaderSpreadLayout spread = ReaderSpreadLayout.single,
  ]) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final ReaderSettings settings = ReaderSettings(db);
    await settings.refreshFromDb();
    await settings.setWritingMode(writingMode);
    await settings.setViewMode(mode);
    final String html = utf8.decode(
      ReaderChapterHead.splice(
        ReaderResourceSanitizer.buildChapterHtml(
          utf8.encode(chapter),
          mergedImagesHtml: '',
          headStart: ReaderChapterHead.cachedStart,
          headEnd:
              '<style id="fushi-reader-style">'
              '${ReaderContentStyles.css(settings: settings, spreadLayout: spread)}</style>',
          contentLanguage: 'ja',
        ).bytes,
        ReaderChapterHead.liveScripts(
          mode: mode,
          verticalWriting: writingMode.startsWith('vertical'),
          geometry: geometry,
          spread: spread,
          columnGapPx: ReaderLayoutDefaults.columnGapPx,
          engineUrl:
              'data:text/javascript;base64,'
              '${base64.encode(ReaderEngineBundle.script(mode).bytes)}',
        ),
      ),
    );
    String boot(ReaderLayoutGeometry layout) =>
        ReaderEngineBundle.boot(readerEngineFixtureConfig(mode, layout));
    return <String, Object?>{
      'name':
          '${mode.storedName}/$writingMode${spread.isDouble ? '/double' : ''}',
      'double': spread.isDouble,
      'vn': mode == ReaderViewMode.vn,
      'html': html,
      'bridge': webViewEventBridgeScript(),
      'boot': boot(geometry),
      'bootResized': boot(resized),
      'resizedHeight': resized.pageHeight!.round(),
    };
  }

  test('opening a chapter lays it out once in every view mode', () async {
    final String? nodeExe = resolveNodeExecutable();
    if (nodeExe == null) {
      markTestSkipped('node not found on PATH; skipping JS execution');
      return;
    }
    final NodeHarnessResult run = await runNodeHarness(
      nodeExe,
      'test/reader/chapter_open_layout_harness.mjs',
      <String, Object>{
        'pages': <Object>[
          for (final ReaderViewMode mode in ReaderViewMode.values)
            for (final String writingMode in <String>[
              'vertical-rl',
              'horizontal-tb',
            ])
              await page(mode, writingMode),
          await page(
            ReaderViewMode.paginated,
            'vertical-rl',
            ReaderSpreadLayout.verticalDouble,
          ),
          await page(
            ReaderViewMode.paginated,
            'horizontal-tb',
            ReaderSpreadLayout.horizontalDouble,
          ),
        ],
      },
      timeout: const Duration(seconds: 100),
    );
    if (run.exitCode == 77) {
      markTestSkipped('Chrome unavailable: ${run.stdout}');
      return;
    }
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    expect(run.stdout, contains('PASS 8 pages'));
  }, timeout: const Timeout(Duration(seconds: 150)));
}
