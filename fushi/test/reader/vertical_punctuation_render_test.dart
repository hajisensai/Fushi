@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_vertical_punctuation_font.dart';
import 'package:fushi/src/reader/reader_vertical_quote_font.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/node_runtime.dart';

/// BUG-3606：真 Chrome 跑生产阅读器 CSS，正文字体是一款没有 `vert` 的字体
/// （`fixtures/no_vert_cjk.woff2`）。竖排三种布局下正文的「必须画成标点子集的竖排字形
/// （与只用缺 vert 字体画出的横排「不同）；横排必须原样（不注入子集）。WebKit 一侧要在
/// Mac WKWebView 上另验。
void main() {
  String dataUri(String path) =>
      'data:font/woff2;base64,${base64Encode(File(path).readAsBytesSync())}';

  Future<String> page({
    required String writingMode,
    required String viewMode,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final ReaderSettings settings = ReaderSettings(db);
    await settings.refreshFromDb();
    await settings.setWritingMode(writingMode);
    await settings.setViewMode(ReaderViewMode.fromStored(viewMode));
    final String css =
        ReaderContentStyles.css(
          settings: settings,
          fontFaces:
              '@font-face { font-family: "NoVert"; '
              'src: url("${dataUri('test/reader/fixtures/no_vert_cjk.woff2')}"); }',
          fontFamily: '"NoVert"',
        ).replaceAll(
          ReaderCustomFontCss.resourceUrl(
            ReaderVerticalPunctuationFont.urlPath,
          ),
          dataUri(ReaderVerticalPunctuationFont.assetKey),
        );
    // 探针要看得见：去掉只为翻页准备的视口裁剪与页边距遮罩。
    const String probeCss = '''
body { clip-path: none !important; }
html::before { display: none !important; }
.probe { position: fixed; top: 300px; width: 96px; height: 96px;
  font-size: 64px; line-height: 1; margin: 0; padding: 0; }
''';
    const String fallback =
        '"${ReaderVerticalPunctuationFont.family}", "NoVert"';
    return '<!doctype html><html><head><meta charset="utf-8">'
        '<style>$css</style><style>$probeCss</style></head><body>'
        '<p>「床に」</p>'
        '<div id="t" class="probe" style="left: 400px">「</div>'
        '<div id="ref" class="probe" style=\'left: 600px; '
        'font-family: $fallback !important\'>「</div>'
        '<div id="bad" class="probe" style=\'left: 800px; '
        'font-family: "NoVert" !important\'>「</div>'
        // 反馈 mTof77pMTe：长音符 ー 与「」同属 Tr，缺 vert 时同样画成横线。
        '<div id="t2" class="probe" style="left: 400px; top: 450px">ー</div>'
        '<div id="ref2" class="probe" style=\'left: 600px; top: 450px; '
        'font-family: $fallback !important\'>ー</div>'
        '<div id="bad2" class="probe" style=\'left: 800px; top: 450px; '
        'font-family: "NoVert" !important\'>ー</div>'
        '</body></html>';
  }

  /// 弯引号页：正文链里的 “ ” 必须与标点子集画的 [brackets] 逐像素相同；[enabled] 为 false
  /// 或语言不是中文时必须与不带引号字体时相同。
  Future<Map<String, Object>> quotePage({
    required String name,
    required String viewMode,
    required String language,
    required String brackets,
    bool enabled = true,
    bool replaced = true,
    String orientation = 'mixed',
    bool rotated = false,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final ReaderSettings settings = ReaderSettings(db);
    await settings.refreshFromDb();
    await settings.setWritingMode('vertical-rl');
    await settings.setViewMode(ReaderViewMode.fromStored(viewMode));
    await settings.setVerticalCornerQuotes(enabled);
    await settings.setVerticalTextOrientation(orientation);
    String css = ReaderContentStyles.css(
      settings: settings,
      contentLanguage: language,
      fontFaces:
          '@font-face { font-family: "NoVert"; '
          'src: url("${dataUri('test/reader/fixtures/no_vert_cjk.woff2')}"); }\n'
          // #ref：标点子集里的直角引号本身，度量与引号字体取同一组（em 框），否则引擎按
          // 各自 ascent / descent 的中线对齐，两边差几个像素、比不出字形。
          '@font-face { font-family: "QuoteRef"; '
          'src: url("${dataUri(ReaderVerticalPunctuationFont.assetKey)}"); '
          'unicode-range: U+300C-300F; ascent-override: 88%; '
          'descent-override: 12%; line-gap-override: 0%; }',
      fontFamily: '"NoVert"',
    );
    final Map<String, String> assets = <String, String>{
      ReaderVerticalPunctuationFont.urlPath:
          ReaderVerticalPunctuationFont.assetKey,
      for (final ReaderVerticalQuoteFont font in ReaderVerticalQuoteFont.values)
        font.urlPath: font.assetKey,
    };
    assets.forEach((String path, String asset) {
      css = css.replaceAll(
        ReaderCustomFontCss.resourceUrl(path),
        dataUri(asset),
      );
    });
    // #bad 用正文同一条链去掉引号字体，兜底字体才与正文一致。
    const String important = ' !important';
    final String declared = css
        .split('font-family: ')
        .skip(1)
        .map((String rest) => rest.split(';').first)
        .firstWhere((String value) => value.endsWith(important));
    final String chain = declared.substring(
      0,
      declared.length - important.length,
    );
    String without = chain;
    for (final ReaderVerticalQuoteFont font in ReaderVerticalQuoteFont.values) {
      without = without.replaceAll('"${font.family}", ', '');
    }
    const String probeCss = '''
body { clip-path: none !important; }
html::before { display: none !important; }
.probe { position: fixed; width: 96px; height: 96px;
  font-size: 64px; line-height: 1; margin: 0; padding: 0; }
''';
    final StringBuffer probes = StringBuffer();
    for (int i = 0; i < 2; i++) {
      final int top = 300 + i * 150;
      final String quote = '“”'[i];
      probes
        ..write('<div id="t$i" class="probe" ')
        ..write('style="left: 400px; top: ${top}px')
        // 模拟把 “ ” 当 UAX #50 R 类、整体转 90° 的引擎。
        ..write(rotated ? '; text-orientation: sideways' : '')
        ..write('">$quote</div>')
        ..write('<div id="ref$i" class="probe" style=\'left: 600px; ')
        ..write('top: ${top}px; font-family: "QuoteRef", $without ')
        ..write('!important\'>')
        ..write('${brackets[i]}</div>')
        ..write('<div id="bad$i" class="probe" style=\'left: 800px; ')
        ..write('top: ${top}px; font-family: $without !important\'>')
        ..write('$quote</div>');
    }
    return <String, Object>{
      'name': name,
      'vertical': replaced,
      // 去掉引号字体后画成什么由系统字体定，可能碰巧就是直角引号。
      'systemFallback': true,
      'rotated': rotated,
      'probes': <List<String>>[
        <String>['0', '“'],
        <String>['1', '”'],
      ],
      'html':
          '<!doctype html><html lang="$language"><head><meta charset="utf-8">'
          '<style>$css</style><style>$probeCss</style></head><body>'
          '<p>“床に”</p>$probes</body></html>',
    };
  }

  test(
    'vertical body text uses the vertical form of 「 even with a no-vert font',
    () async {
      final String? nodeExe = resolveNodeExecutable();
      if (nodeExe == null) {
        markTestSkipped('node not found on PATH; skipping JS execution');
        return;
      }
      final List<Map<String, Object>> pages = <Map<String, Object>>[
        for (final String viewMode in <String>['paginated', 'continuous', 'vn'])
          <String, Object>{
            'name': 'vertical-rl/$viewMode',
            'vertical': true,
            'html': await page(writingMode: 'vertical-rl', viewMode: viewMode),
          },
        <String, Object>{
          'name': 'horizontal-tb/paginated',
          'vertical': false,
          'html': await page(
            writingMode: 'horizontal-tb',
            viewMode: 'paginated',
          ),
        },
      ];
      for (final Map<String, Object> p in pages) {
        p['probes'] = <List<String>>[
          <String>['', '「'],
          <String>['2', 'ー'],
        ];
      }
      for (final String viewMode in <String>['paginated', 'continuous', 'vn']) {
        // 只标 zh 的书没写繁简，按「」画。
        for (final (String language, String brackets) in <(String, String)>[
          ('zh-Hant-TW', '「」'),
          ('zh', '「」'),
          ('zh-Hans', '『』'),
        ]) {
          pages.add(
            await quotePage(
              name: 'quotes $language/$viewMode',
              viewMode: viewMode,
              language: language,
              brackets: brackets,
            ),
          );
        }
      }
      pages.addAll(<Map<String, Object>>[
        await quotePage(
          name: 'quotes zh-Hant upright',
          viewMode: 'paginated',
          language: 'zh-Hant',
          brackets: '「」',
          orientation: 'upright',
        ),
        await quotePage(
          name: 'quotes zh-Hant rotated by the engine',
          viewMode: 'paginated',
          language: 'zh-Hant',
          brackets: '「」',
          rotated: true,
        ),
        await quotePage(
          name: 'quotes zh-Hant switch off',
          viewMode: 'paginated',
          language: 'zh-Hant',
          brackets: '「」',
          enabled: false,
          replaced: false,
        ),
        await quotePage(
          name: 'quotes ja',
          viewMode: 'paginated',
          language: 'ja',
          brackets: '「」',
          replaced: false,
        ),
      ]);
      final Map<String, Object> payload = <String, Object>{'pages': pages};
      final NodeHarnessResult run = await runNodeHarness(
        nodeExe,
        'test/reader/vertical_punctuation_render_harness.mjs',
        payload,
        timeout: const Duration(seconds: 100),
      );
      final int exitCode = run.exitCode;
      final String out = run.stdout;
      if (exitCode == 77) {
        markTestSkipped('Chrome unavailable: $out');
        return;
      }
      expect(exitCode, 0, reason: '$out\n${run.stderr}');
      expect(out, contains('PASS ${pages.length} punctuation pages'));
    },
    timeout: const Timeout(Duration(seconds: 150)),
  );
}
