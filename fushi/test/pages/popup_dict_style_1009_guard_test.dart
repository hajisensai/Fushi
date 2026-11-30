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
/// - 弹窗图片不经 CSS 遮罩绘制（BUG-5650：跨源 image:// 遮罩被拦，SVG 小图整类消失）；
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
    final String body = ruleBody('html.fushi-m3e .dict-label > .dict-name');
    expect(body.contains('text-overflow: ellipsis'), isFalse);
    expect(body.contains('white-space: nowrap'), isFalse);
    expect(body.contains('white-space: normal'), isTrue);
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

  // BUG-5650：mask-image 按 CORS 模式取图，image:// 与弹窗文档不同源、响应不带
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
      expect(
        sheet.contains('mask-image'),
        isFalse,
        reason: '$path：跨源 image:// 的遮罩取不到，图片会整张消失',
      );
    }
    const String start = 'function createDefinitionImage(';
    final int fnAt = js.indexOf(start);
    expect(fnAt, isNonNegative);
    final int popupAt = js.indexOf('if (!exporting) {', fnAt);
    final int exportAt = js.indexOf(
      '} else {',
      js.indexOf('img.src = imageUrl;', popupAt),
    );
    expect(popupAt, isNonNegative);
    expect(exportAt, greaterThan(popupAt));
    final String popupBranch = js
        .substring(popupAt, exportAt)
        .split('\n')
        .where((String line) => !line.trimLeft().startsWith('//'))
        .join('\n');
    expect(popupBranch.contains('mask'), isFalse);
    expect(popupBranch.contains('opacity'), isFalse);
    expect(js.contains('fushiSvgIcon'), isFalse);
  });

  test('frequency / pitch rows sit in the header meta column', () {
    expect(js.contains("className: 'entry-header-main'"), isTrue);
    expect(js.contains("className: 'entry-header-meta'"), isTrue);
    const String start = 'function buildEntryElement(';
    final String fn = js.substring(
      js.indexOf(start),
      js.indexOf('function appendNextDeferredGlossaryBlock('),
    );
    expect(fn.contains('entryDiv.appendChild(freqSection)'), isFalse);
    expect(fn.contains('entryDiv.appendChild(pitchSection)'), isFalse);
    final String meta = ruleBody('.entry-header-meta');
    expect(
      meta.contains('flex: 1 1 14em'),
      isTrue,
      reason: '放不下时整列换到词头下方（自适应），而不是挤压词头',
    );
    expect(
      ruleBody('.entry-header.no-ruby .expression'),
      contains('padding-top: 0'),
    );
  });

  // 用户 10-23：元数据列换到词头下方时铺满整行（含按钮组下方），词形标签也收进这一列。
  // 判据的行为测试见 test/dictionary/popup_header_meta_stacked_test.js。
  test('stacked header meta column spans the full header row', () {
    expect(
      ruleBody('.entry-header.meta-stacked > .entry-header-main'),
      contains('display: contents'),
      reason: '拆掉左簇，元数据列才能越过按钮组下方那一截',
    );
    expect(
      ruleBody('.entry-header.meta-stacked .entry-header-meta'),
      contains('flex: 1 1 100%'),
    );
    expect(ruleBody('.entry-header.meta-stacked'), contains('flex-wrap: wrap'));
    final String fn = js.substring(
      js.indexOf('function buildEntryElement('),
      js.indexOf('function appendNextDeferredGlossaryBlock('),
    );
    expect(fn.contains('observeEntryHeaderMetaLayout('), isTrue);
    expect(fn.contains('meta.appendChild(exprTags)'), isTrue);
    expect(fn.contains('entryDiv.appendChild(exprTags)'), isFalse);
    expect(
      js.contains('__fushiHeaderMetaObserver.disconnect()'),
      isTrue,
      reason: '换代时断开旧词条的观察，热槽 WebView 不攒脱离文档的子树',
    );
  });

  // BUG-3320（反馈 ICrzgr8FsV）：窄弹窗里按钮组压住词头。左簇 flex-basis 0 让换行判定永远
  // 「放得下」，按钮组从不换行；min-content 下限恢复「放不下就整组换到下一行」，长词头由
  // 词头行自身宽度（容器单位）封顶、仍横向滚动。前后对比截图见 PR。
  // BUG-3782：这三件当初只写在 html.fushi-m3e 层，墨水屏 / Apple 设计系统走基础层，窄弹窗
  // 里词头照样被压进滚动盒裁掉右半截——所以锁的是**基础层**规则（选择器锚到行首，不让
  // `html.fushi-m3e .entry-header` / `.entry-current .entry-header` 冒充）。
  test(
    'narrow popup wraps the header buttons instead of covering the headword',
    () {
      expect(
        ruleBody('\n.entry-header-main'),
        contains('min-width: min-content'),
        reason: '左簇要有「词头放得下」的下限，换行判定才会把按钮组挤到下一行',
      );
      final String header = ruleBody('\n.entry-header');
      expect(header, contains('flex-wrap: wrap'));
      expect(
        header,
        contains('container-type: inline-size'),
        reason: '100cqw 要按词头行自身宽度解析',
      );
      expect(
        ruleBody('\n.entry-header-main > .expression-scroll'),
        contains('max-width: 100cqw'),
        reason: '超长词头封顶在整行宽，不把卡片撑出横向溢出',
      );
    },
  );

  test('pitch source list is not a native title tooltip', () {
    final String fn = js.substring(
      js.indexOf('function createPitchGroup('),
      js.indexOf('function createExpressionTagsSection('),
    );
    expect(fn.contains('title:'), isFalse);
    expect(fn.contains("'data-sources'"), isTrue);
    expect(css.contains('.pitch-dict-count[data-sources]::after'), isTrue);
  });

  test('zoom step relayouts dictionary columns against the layout width', () {
    expect(js.contains('function __fushiRelayoutPopupColumns()'), isTrue);
    final String cols = js.substring(
      js.indexOf('function effectiveDictColumns()'),
      js.indexOf('function __fushiDocumentZoom()'),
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

  test('collapsed dictionary rows are compact; press layer follows the card '
      'shape (user 10-09 / 11-27)', () {
    // 11-27：桌面标题行 28px（收起 / 展开同高），触屏（html.fushi-touch）保留 36px。
    expect(
      ruleBody('html.fushi-m3e .dict-label'),
      contains('min-height: 28px'),
      reason: '桌面紧凑行',
    );
    expect(
      ruleBody('html.fushi-m3e.fushi-touch .dict-label'),
      contains('min-height: 36px'),
      reason: '触屏保点按区',
    );
    expect(
      css.contains('html.fushi-m3e .glossary-group:not([open]) > .dict-label'),
      isFalse,
      reason: '收起行不再单独加高，与展开行同高',
    );
    expect(js.contains('function masonryCollapsedRowGap()'), isTrue);
    expect(
      js.contains('item.open === false ? masonryCollapsedRowGap() : gap'),
      isTrue,
    );
    final String label = ruleBody('html.fushi-m3e .dict-label');
    // summary 在扁平树里的父节点是 details 影子树的 slot，inherit 拿到 0（直角按压层）。
    expect(label.contains('border-radius: inherit'), isFalse);
    expect(label.contains('margin: 0 -16px'), isTrue);
    expect(css.contains('html.fushi-m3e .dict-label:active {'), isTrue);
    expect(
      css.contains(
        'html.fushi-m3e .glossary-section > .category-body > '
        '.glossary-group:first-child > .dict-label {',
      ),
      isTrue,
    );
  });
}
