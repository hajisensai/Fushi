import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 用户 10-09 查词弹窗外观一批修复的源码守卫（popup.css / popup.js 跑在 WebView 里，
/// headless 测不到真实绘制，故锁 CSS / JS 契约；视觉证据见 PR 里的 headless Chrome
/// 前后对比截图）。
///
/// - 安卓展开词典前闪一下蓝光：Chromium 安卓默认 tap highlight，根上设透明；
/// - 展开动画砍掉（用户确认），`::details-content` 高度过渡与 interpolate-size 不再出现；
/// - 词典名放不下换行，不再省略号截断；
/// - 释义里的振假名不进选区 / 复制；
/// - 弹窗图片不经 CSS 遮罩绘制（BUG-5901：跨源 image:// 遮罩被拦，SVG 小图整类消失）；
/// - 频率 / 音调挪进词头右侧的元数据列；无注音词头不留注音预留带；
/// - 「N 本辞典」不用原生 title（WebView2 原生提示残留）；
/// - A−/A+ 后按新布局宽度重算列数并重铺（缩放时词条横向溢出）。
void main() {
  final String css = maskCssComments(
    File('assets/popup/popup.css').readAsStringSync(),
  );
  final String js = File('assets/popup/popup.js').readAsStringSync();

  String ruleBody(String selector) {
    final int at = css.indexOf('$selector {');
    expect(at, isNonNegative, reason: '缺少规则：$selector');
    final int open = css.indexOf('{', at);
    return css.substring(open + 1, css.indexOf('}', open));
  }

  test('Android tap highlight is transparent on the document root', () {
    expect(
      ruleBody('html').contains('-webkit-tap-highlight-color: transparent') ||
          css.contains(
            'html {\n    -webkit-tap-highlight-color: transparent;\n}',
          ),
      isTrue,
    );
  });

  test('dictionary expand is instant (no details-content animation)', () {
    expect(css.contains('::details-content'), isFalse);
    expect(css.contains('interpolate-size'), isFalse);
  });

  test('dictionary name wraps instead of being ellipsised', () {
    final String body = ruleBody('.dict-label > .dict-name');
    expect(body.contains('text-overflow: ellipsis'), isFalse);
    expect(body.contains('white-space: nowrap'), isFalse);
    expect(body.contains('overflow-wrap: anywhere'), isTrue);
  });

  test('glossary furigana is not selectable / copyable', () {
    final String body = ruleBody(
      ':where(.glossary-group, .glossary-content) :where(.ruby-rt, rt, rp)',
    );
    expect(body.contains('user-select: none'), isTrue);
    expect(js.contains('function __fushiSelectionPlainText('), isTrue);
    expect(js.contains("document.addEventListener('copy'"), isTrue);
    final String webview = File(
      'lib/src/pages/implementations/dictionary_popup_webview.dart',
    ).readAsStringSync();
    expect(
      webview.contains('win.__fushiSelectionPlainText'),
      isTrue,
      reason: '右键「复制 / 搜索」取选区文本也要剔注音',
    );
  });

  // BUG-5901：mask-image 按 CORS 模式取图，image:// 与弹窗文档不同源、响应不带
  // Access-Control-Allow-Origin，遮罩被拦；10-09 把「图标尺寸」SVG 的 <img> 设透明、
  // 改用遮罩重涂，结果整类 SVG 小图（三省堂「由来」徽标等）完全不显示。弹窗里图片颜色
  // 只听词典声明的 appearance（monochrome 走 canvas，不依赖跨源读取）。
  test('popup never paints dictionary images through a CSS mask', () {
    for (final String path in <String>[
      'assets/popup/popup.css',
      'assets/browser_extension/vendor/popup.css',
      'assets/browser_extension/vendor/content.css',
    ]) {
      final String sheet = maskCssComments(File(path).readAsStringSync());
      // 渐变遮罩不取图，不受 CORS 影响（长词头右缘淡出用它）；凡要取图的一律不许。
      final List<String> fetched = <String>[
        for (final RegExpMatch m in RegExp(
          r'(?<![\w-])(?:-webkit-)?mask(?:-image)?\s*:\s*([^;}]*)',
        ).allMatches(sheet))
          if (!m.group(1)!.trim().startsWith('linear-gradient(') ||
              m.group(1)!.contains('url('))
            m.group(0)!,
      ];
      expect(fetched, isEmpty, reason: '$path：跨源 image:// 的遮罩取不到，图片会整张消失');
    }
    final String fn = methodBody(
      js,
      'function createDefinitionImage(',
      lexicon: SourceLexicon.js,
    );
    final int popupAt = fn.indexOf('if (!exporting) {');
    expect(popupAt, isNonNegative);
    final String popupBranch = balancedBlockFrom(
      fn,
      popupAt,
      lexicon: SourceLexicon.js,
    );
    expect(popupBranch.contains('mask'), isFalse);
    expect(popupBranch.contains('opacity'), isFalse);
    expect(js.contains('fushiSvgIcon'), isFalse);
  });

  // 词头行的布局行为（读音 / 词频在第二行、宽了并进第一行、窄弹窗不压词头）在真 Chrome 里
  // 跑生产脚本与样式验：test/dictionary/popup_entry_head_harness.mjs。
  test('pitch source list is not a native title tooltip', () {
    final String fn = methodBody(
      js,
      'function createPitchGroup(',
      lexicon: SourceLexicon.js,
    );
    expect(fn.contains('title:'), isFalse);
    expect(fn.contains("'data-sources'"), isTrue);
    expect(css.contains('.pitch-dict-count[data-sources]::after'), isTrue);
  });

  test('zoom step relayouts dictionary columns against the layout width', () {
    expect(js.contains('function __fushiRelayoutPopupColumns()'), isTrue);
    expect(
      methodBody(
        js,
        'function effectiveDictColumns(',
        lexicon: SourceLexicon.js,
      ).contains('__fushiColumnLayoutWidth()'),
      isTrue,
      reason: '列数必须按布局宽度（__fushiColumnLayoutWidth）算',
    );
    final String cols = methodBody(
      js,
      'function __fushiColumnLayoutWidth(',
      lexicon: SourceLexicon.js,
    );
    expect(
      cols.contains('__fushiViewportWidth() / __fushiDocumentZoom()'),
      isTrue,
    );
    final String webview = File(
      'lib/src/pages/implementations/dictionary_popup_webview.dart',
    ).readAsStringSync();
    final int apply = webview.indexOf(
      'window.__fushiApplyPopupViewport = function(){',
    );
    expect(apply, isNonNegative);
    final String applyBody = webview.substring(
      apply,
      webview.indexOf('window.__fushiApplyPopupViewport();', apply),
    );
    expect(applyBody.contains('window.__fushiRelayoutPopupColumns'), isTrue);
  });

  test('dictionary rows are compact on desktop, 44 on touch', () {
    expect(ruleBody('.dict-label'), contains('min-height: 32px'));
    expect(
      ruleBody('html.fushi-touch .dict-label'),
      contains('min-height: 44px'),
      reason: '触屏保点按区',
    );
  });
}
