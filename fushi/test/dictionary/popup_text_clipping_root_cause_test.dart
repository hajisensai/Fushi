import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/dictionary/dict_style_rules.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_widgets.dart';
import 'package:fushi/src/pages/implementations/dictionary_manager_panels.dart';
import 'package:fushi/src/pages/implementations/lookup_history_row.dart';
import 'package:fushi/src/reader/dictionary_style_css.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/source_guard.dart';
import '../pages/dict_browse/fake_dict_browse_engine.dart';

/// 查词弹窗 / 全局查词 / 扩展弹窗 / 词典 Dart UI「文字显示不全」回归守卫（PR #5431）。
void main() {
  const List<String> popupCssMirrors = <String>[
    'assets/popup/popup.css',
    'assets/browser_extension/vendor/popup.css',
    '../tools/browser-extension/vendor/popup.css',
    'assets/browser_extension/vendor/content.css',
    '../tools/browser-extension/vendor/content.css',
  ];

  String? ruleBody(String css, String selector) => RegExp(
    '(?:^|\n)${RegExp.escape(selector)}\\s*\\{([^}]*)\\}',
  ).firstMatch(css)?.group(1);

  String? decl(String body, String property) => RegExp(
    '(?:^|[;{\\s])${RegExp.escape(property)}\\s*:\\s*([^;]+);',
  ).firstMatch(body)?.group(1)?.trim();

  group('C3 / C4 CSS 根因不变量', () {
    test('.expression-scroll 顶部留出对称升部/变音符缓冲且零布局偏移（全镜像）', () {
      for (final String path in popupCssMirrors) {
        final String css = maskCssComments(File(path).readAsStringSync());
        final String? body = ruleBody(css, '.expression-scroll');
        expect(body, isNotNull, reason: '$path 缺少 .expression-scroll 规则');
        final String? paddingTop = decl(body!, 'padding-top');
        final String? marginTop = decl(body, 'margin-top');
        expect(paddingTop, isNotNull, reason: '$path 缺少顶部升部缓冲 padding-top');
        expect(marginTop, isNotNull, reason: '$path 缺少抵消负 margin-top');
        expect(paddingTop, contains('var(--fushi-headword-size)'));
        final RegExpMatch? p = RegExp(
          r'\*\s*([0-9.]+)\)$',
        ).firstMatch(paddingTop!);
        final RegExpMatch? m = RegExp(
          r'\*\s*-([0-9.]+)\)$',
        ).firstMatch(marginTop!);
        expect(p, isNotNull, reason: '$path padding-top 形如 calc(var(...) * k)');
        expect(m, isNotNull, reason: '$path margin-top 形如 calc(var(...) * -k)');
        expect(
          m!.group(1),
          p!.group(1),
          reason: '$path 顶部 padding 与负 margin 等量',
        );
        expect(
          double.parse(p.group(1)!),
          greaterThanOrEqualTo(0.2),
          reason: '$path 顶部缓冲需容得下大写变音符 / 泰语上标',
        );
      }
    });

    test('释义 .ruby-rt 对称居中，pre 横向可滚、释义正文自己不成滚动容器', () {
      final String css = maskCssComments(
        File('assets/popup/popup.css').readAsStringSync(),
      );
      final String? rubyRt = RegExp(
        r':where\([^)]*glossary-content[^)]*\)\s*\.ruby-rt\s*\{([^}]*)\}',
      ).firstMatch(css)?.group(1);
      expect(rubyRt, isNotNull);
      expect(decl(rubyRt!, 'left'), '50%');
      expect(decl(rubyRt, 'transform'), 'translateX(-50%)');
      expect(rubyRt, contains('max-content'));

      final String? gloss = ruleBody(css, '.glossary-content');
      expect(gloss, isNotNull);
      expect(decl(gloss!, 'max-width'), '100%');
      expect(decl(gloss, 'overflow-x'), isNull);

      final String? pre = ruleBody(css, '.glossary-content pre');
      expect(pre, isNotNull);
      expect(decl(pre!, 'overflow-x'), 'auto');
      expect(decl(pre, 'max-width'), '100%');
    });

    test('Apple 词典卡不再硬裁 overflow: clip，芯片与目录标题行可收缩换行', () {
      final String css = maskCssComments(
        File('assets/popup/popup.css').readAsStringSync(),
      );
      final String? appleCard = ruleBody(
        css,
        'html.fushi-apple:not(.eink) .glossary-group',
      );
      expect(appleCard, isNotNull);
      expect(appleCard!.contains('overflow: clip'), isFalse);

      final String? m3eChips = ruleBody(
        css,
        'html.fushi-m3e .expr-tag,\n'
        'html.fushi-m3e .deinflection-tag,\n'
        'html.fushi-m3e .frequency-group,\n'
        'html.fushi-m3e .pitch-dict-label',
      );
      expect(m3eChips, isNotNull);
      expect(decl(m3eChips!, 'min-height'), '24px');
      expect(decl(m3eChips, 'height'), isNull);
      expect(decl(m3eChips, 'max-width'), '100%');

      final String? appleChips = ruleBody(
        css,
        'html.fushi-apple:not(.eink) .expr-tag,\n'
        'html.fushi-apple:not(.eink) .deinflection-tag,\n'
        'html.fushi-apple:not(.eink) .frequency-group,\n'
        'html.fushi-apple:not(.eink) .pitch-dict-label',
      );
      expect(appleChips, isNotNull);
      expect(decl(appleChips!, 'min-height'), '22px');
      expect(decl(appleChips, 'height'), isNull);
      expect(decl(appleChips, 'max-width'), '100%');

      final String? crumb = ruleBody(css, '.fushi-toc-crumb');
      expect(crumb, isNotNull);
      expect(decl(crumb!, 'flex'), '1 1 0', reason: '位置条只占剩余空间');
      for (final String selector in <String>[
        'html.fushi-m3e .fushi-toc-crumb',
        'html.fushi-apple:not(.eink) .fushi-toc-crumb',
      ]) {
        final String? skin = ruleBody(css, selector);
        expect(skin, isNotNull);
        expect(decl(skin!, 'flex'), isNull, reason: '伸缩规则只有基础层一份');
      }
      final String? name = RegExp(
        r'\.fushi-toc-labelled > \.dict-name \{([^}]*)\}',
      ).firstMatch(css)?.group(1);
      expect(name, isNotNull);
      expect(decl(name!, 'flex'), '0 1 auto', reason: '还放不下时词典名收缩换行');
    });
  });

  group('C4 振假名字号缩放同步预留带', () {
    test(
      'DictStylePart.ruby 自定义 fontScale 同时输出 .ruby-unit 与 .ruby-reserve',
      () {
        final String css = buildGlobalDictStyleCss(<DictStyleRule>[
          const DictStyleRule(
            part: DictStylePart.ruby,
            props: DictStyleProps(fontScale: 1.2),
          ),
        ]);
        expect(css, contains('.ruby-rt { font-size: 1.2em !important }'));
        expect(css, contains('.ruby-unit { padding-top: 1.32em !important; }'));
        expect(css, contains('.ruby-reserve { font-size: 1.2em !important; }'));
      },
    );

    test('DictStylePart.ruby 未设 fontScale 时不额外输出 .ruby-unit 规则', () {
      final String css = buildGlobalDictStyleCss(<DictStyleRule>[
        const DictStyleRule(
          part: DictStylePart.ruby,
          props: DictStyleProps(textColor: 0xFF336699),
        ),
      ]);
      expect(css, isNot(contains('.ruby-unit')));
      expect(css, isNot(contains('.ruby-reserve')));
    });
  });

  group('C2 / C3 / C5 JS 行为验证（Node 真执行）', () {
    test('popup.js / global_lookup_host.js / definition.js 根因行为全过', () async {
      final String? nodeExe = _resolveNode();
      if (nodeExe == null) {
        markTestSkipped('node not found on PATH; skipping JS behavior tests');
        return;
      }
      final Directory dir = Directory.systemTemp.createTempSync(
        'track_c_root_cause_',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final File harness = File('${dir.path}${Platform.pathSeparator}run.js')
        ..writeAsStringSync(_jsBehaviorHarness);
      final ProcessResult result = await Process.run(nodeExe, <String>[
        harness.path,
        Directory.current.path,
      ]);
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
      expect(result.stdout.toString(), contains('track_c_js_ok'));
    });
  });

  group('C6 Flutter 词典 UI 2.0x 大字号与窄宽不裁切不溢出', () {
    setUp(() => LocaleSettings.setLocale(AppLocale.en));

    testWidgets('_SectionCell 在 textScaler 2.0 下自动撑大、无溢出异常', (
      WidgetTester tester,
    ) async {
      final _SectionsFakeEngine engine = _SectionsFakeEngine(
        <String, List<String>>{
          'DAIJIRIN': <String>['あいう', 'カタカナ'],
        },
        sectionList: const <HeadwordSection>[
          HeadwordSection(bucket: 'あ', startRank: 0, count: 1),
          HeadwordSection(bucket: 'katakana', startRank: 1, count: 1),
        ],
      );
      final DictBrowseController controller = DictBrowseController(
        engine: engine,
        groupOf: (_) => const <DictBrowseDictionary>[
          DictBrowseDictionary(
            name: 'DAIJIRIN',
            displayName: '大辞林',
            language: 'ja',
          ),
        ],
        hiddenPrefixesOf: (_) => const <String>[],
      );
      addTearDown(controller.dispose);
      await tester.runAsync(controller.refreshGroup);
      // 索引栏刷新后接着异步取分段（加载态有不定进度动画），等一轮异步落定后再 pump，不用 pumpAndSettle。
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));

      await tester.pumpWidget(
        TranslationProvider(
          child: MediaQuery(
            data: const MediaQueryData(
              size: Size(420, 800),
              textScaler: TextScaler.linear(2.0),
            ),
            child: MaterialApp(
              home: Scaffold(
                body: DictBrowseIndexPane(
                  controller: controller,
                  onOpenHeadword: (String _, HeadwordRow _) {},
                  onOpenSpecial: (String _, SpecialKeyPage _) {},
                  onOpenOutline: (_, _) {},
                  onOpenAbout: (String _) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final Finder katakanaSection = find.byKey(
        const ValueKey<String>('dict_browse_section:katakana:1'),
      );
      expect(katakanaSection, findsOneWidget);
      final Size cellSize = tester.getSize(katakanaSection);
      expect(
        cellSize.height,
        greaterThan(44),
        reason: '2.0x 字号下 _SectionCell 必须突破原 44px 固定高度',
      );
      expect(
        cellSize.width,
        greaterThan(72),
        reason: '2.0x 字号下长标签 _SectionCell 必须突破原 72px 固定宽度',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('_buildCountPill 在 textScaler 2.0 下自动增高、无溢出异常', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        TranslationProvider(
          child: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 400),
              textScaler: TextScaler.linear(2.0),
            ),
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 300,
                  child: LookupHistoryCollageRow(
                    term: '辞書',
                    subtitle: 'じしょ',
                    dictionaryCount: 12,
                    selected: false,
                    onOpen: () {},
                    onFavorite: () {},
                    onRemove: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Finder pill = find.byKey(
        const ValueKey<String>('lookup_history_row_count'),
      );
      expect(pill, findsOneWidget);
      expect(
        tester.getSize(pill).height,
        greaterThan(20),
        reason: '2.0x 字号下 _buildCountPill 必须突破原 20px 固定高度',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('DictionaryServerSourcesStrip 在窄宽 + 2.0x 字号下安全换行不溢出', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        TranslationProvider(
          child: MediaQuery(
            data: const MediaQueryData(
              size: Size(300, 600),
              textScaler: TextScaler.linear(2.0),
            ),
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 280,
                  child: DictionaryServerSourcesStrip(
                    cards: const <DictionaryServerSourceCard>[
                      DictionaryServerSourceCard(
                        hostId: 'h1',
                        name: 'Home Desktop Dictionary Server',
                        status: 'Online · synced just now',
                        enabled: 8,
                        total: 12,
                        lookupEnabled: true,
                        olderHost: false,
                        refreshing: false,
                      ),
                    ],
                    onLookupChanged: (String _, bool _) {},
                    onRefresh: (String _) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('dict-server-source-h1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dict-server-source-lookup-h1')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });
}

const String _jsBehaviorHarness = r'''
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const fushiRoot = process.argv[2];
const popupSrc = fs.readFileSync(path.join(fushiRoot, 'assets/popup/popup.js'), 'utf8');
const hostSrc = fs.readFileSync(path.join(fushiRoot, 'assets/popup/global_lookup_host.js'), 'utf8');
const defSrc = fs.readFileSync(path.join(fushiRoot, 'assets/popup/definition.js'), 'utf8');
const domHost = require(path.join(fushiRoot, 'test/pages/_popup_dom_host.js'));

// 1. popup.js: __fushiScrollHeight, __fushiColumnLayoutWidth, zoom overlays,
//    __dictSandboxVerticalHeight, raw <table> wrapping, MDict sandbox rules.
{
  const sb = domHost.loadPopup({
    exports: `
      scrollHeight: () => __fushiScrollHeight(),
      colWidth: () => __fushiColumnLayoutWidth(),
      verticalHeight: () => __dictSandboxVerticalHeight(),
      positionOverlay: (el, anchor, opts) => __fushiPositionAnchoredOverlay(el, anchor, opts),
      wrapRawTables: (root) => __fushiWrapRawTables(root),
      sandboxDoc: (html, css, host, base, storage) => __dictSandboxDocument(html, css, host, base, storage),
      sandboxHelperJs: DICT_SANDBOX_HELPER_JS,
      applyScStyle: (el, style) => setStructuredContentElementStyle(el, style),
    `,
  });

  // __fushiScrollHeight: document mode includes sibling find-bar/source-strip
  // via body.scrollHeight, ignores viewport floor (docScroll <= docClient).
  const container = sb.document.createElement('div');
  container.id = 'entries-container';
  container.scrollHeight = 160;
  sb.document.body.appendChild(container);
  sb.document.body.scrollHeight = 228; // 160 + 48px find-bar + 20px padding
  sb.document.body.offsetHeight = 228;
  sb.document.documentElement.clientHeight = 500;
  sb.document.documentElement.scrollHeight = 500;
  assert.strictEqual(sb.window.__test.scrollHeight(), 228,
    'document mode must include sibling bars/padding and not pin to clientHeight');
  sb.document.documentElement.scrollHeight = 640;
  assert.strictEqual(sb.window.__test.scrollHeight(), 228,
    'documentElement.scrollHeight is already zoomed and must not leak into layout px');

  // Shadow-root extension mode keeps container.scrollHeight (ignores host body).
  sb.window.__fushiRoot = {
    host: { style: { width: '100%', zoom: '' } },
    querySelector: (sel) => (sel === '#entries-container' ? container : null),
  };
  assert.strictEqual(sb.window.__test.scrollHeight(), 160,
    'shadow-root mode keeps container.scrollHeight');

  // __fushiColumnLayoutWidth rejects '100%' instead of collapsing to 100px.
  sb.window.innerWidth = 420;
  sb.window.__fushiPopupViewportWidth = 420;
  sb.document.documentElement.style.zoom = '1';
  assert.strictEqual(sb.window.__test.colWidth(), 420,
    'nested extension host width: 100% must not collapse to 100px');
  sb.window.__fushiRoot.host.style.width = '360px';
  assert.strictEqual(sb.window.__test.colWidth(), 360,
    'explicit px host width is respected');
  sb.window.__fushiRoot = null;

  // __dictSandboxVerticalHeight divides innerHeight by zoom.
  sb.window.innerHeight = 900;
  sb.document.documentElement.style.zoom = '1.5';
  assert.strictEqual(sb.window.__test.verticalHeight(), 360,
    'vertical sandbox height must divide viewport by content zoom');
  sb.document.documentElement.style.zoom = '1';

  // __fushiPositionAnchoredOverlay converts visual px -> style px under zoom=1.5.
  const zoom = 1.5;
  const overlay = sb.document.createElement('div');
  overlay.getBoundingClientRect = () => {
    const l = overlay.style.right === '0px' ? 400 - 120 : (parseFloat(overlay.style.left) || 0) * zoom;
    const t = overlay.style.bottom === '0px' ? 300 - 30 : (parseFloat(overlay.style.top) || 0) * zoom;
    return { left: l, top: t, right: l + 120, bottom: t + 30, width: 120, height: 30 };
  };
  sb.window.innerWidth = 400;
  sb.window.innerHeight = 300;
  sb.window.__test.positionOverlay(
    overlay,
    { left: 300, top: 20, right: 336, bottom: 56, width: 36, height: 36 },
    { prefer: 'below', gap: 6, margin: 4, maxStyleWidth: 240 },
  );
  // Visual left = 300 + 18 - 60 = 258; style left = 258 / 1.5 = 172.
  assert.strictEqual(parseFloat(overlay.style.left), 172,
    'overlay style.left must divide visual px by zoom');
  // Visual top = 56 + 6 = 62; style top = 62 / 1.5.
  assert.ok(Math.abs(parseFloat(overlay.style.top) - 62 / 1.5) < 0.01,
    'overlay style.top must divide visual px by zoom');

  // Raw HTML <table> wrapping: wraps top-level table, skips nested table.
  const frag = sb.document.createElement('div');
  const outerTable = sb.document.createElement('table');
  const tr = sb.document.createElement('tr');
  const td = sb.document.createElement('td');
  const innerTable = sb.document.createElement('table');
  td.appendChild(innerTable);
  tr.appendChild(td);
  outerTable.appendChild(tr);
  frag.appendChild(outerTable);
  sb.window.__test.wrapRawTables(frag);
  assert.strictEqual(frag.children.length, 1);
  assert.strictEqual(frag.children[0].className, 'gloss-sc-table-container',
    'top-level table must be wrapped in .gloss-sc-table-container');
  assert.strictEqual(frag.children[0].children[0], outerTable);
  assert.strictEqual(innerTable.parentNode, td,
    'nested table must not be double-wrapped');

  // MDict sandbox CSS & helper behavior.
  const docHtml = sb.window.__test.sandboxDoc('<p>hi</p>', '', sb.document.body, null, null);
  assert.ok(docHtml.includes('overflow-x:auto;overflow-y:hidden;'),
    'sandbox document must allow horizontal scroll instead of overflow:hidden');
  assert.ok(!docHtml.includes('overflow:hidden;'),
    'sandbox document must not hard-clip horizontal overflow');
  const helper = sb.window.__test.sandboxHelperJs;
  assert.ok(helper.includes('height > maxFrameHeight') && helper.includes(': 20000;') &&
    helper.includes("overflowY = 'auto'"),
    'sandbox helper enables overflow-y:auto when exceeding the frame height cap (20000px in lookups)');
  assert.ok(helper.includes('ro.observe(document.documentElement)') &&
    helper.includes('ro.observe(document.body)'),
    'sandbox ResizeObserver observes both documentElement and body');

  // setStructuredContentElementStyle clamps block width/minWidth and gives nowrap block overflow-x:auto.
  const wideDiv = sb.document.createElement('div');
  sb.window.__test.applyScStyle(wideDiv, { width: '520px', minWidth: '400px', whiteSpace: 'nowrap' });
  assert.strictEqual(wideDiv.style.maxWidth, '100%');
  assert.strictEqual(wideDiv.style.minWidth, 'min(100%, 400px)');
  assert.strictEqual(wideDiv.style.overflowX, 'auto');
}

// 2. global_lookup_host.js: desktop post-ready re-measure, manualHeightFloor,
//    under CSS zoom.
{
  const hostPosts = [];
  const resizeObservers = [];
  const mutationObservers = [];

  function makeHostEl(tag) {
    const classes = new Set();
    const el = {
      tagName: tag.toUpperCase(),
      children: [],
      parentNode: null,
      style: {
        setProperty(k, v) { this[k] = v; },
      },
      attributes: {},
      _listeners: {},
      className: '',
      id: '',
      classList: {
        add(c) { classes.add(c); },
        remove(c) { classes.delete(c); },
        contains(c) { return classes.has(c); },
      },
      appendChild(child) {
        child.parentNode = el;
        el.children.push(child);
        return child;
      },
      removeChild(child) {
        const i = el.children.indexOf(child);
        if (i >= 0) el.children.splice(i, 1);
        child.parentNode = null;
        return child;
      },
      setAttribute(k, v) { el.attributes[k] = String(v); },
      getAttribute(k) { return k in el.attributes ? el.attributes[k] : null; },
      hasAttribute(k) { return k in el.attributes; },
      addEventListener(type, fn) {
        (el._listeners[type] = el._listeners[type] || []).push(fn);
        if (type === 'load' && el.tagName === 'IFRAME' && el.parentNode) fn();
      },
    };
    if (tag === 'iframe') {
      const body = { scrollHeight: 160, offsetHeight: 160 };
      const docElClasses = new Set();
      const docEl = {
        scrollHeight: 160,
        clientHeight: 160,
        style: { zoom: '1.8', setProperty(k, v) { this[k] = v; } },
        classList: {
          add(c) { docElClasses.add(c); },
          remove(c) { docElClasses.delete(c); },
          contains(c) { return docElClasses.has(c); },
        },
        appendChild() {},
      };
      const doc = {
        body,
        head: { appendChild() {} },
        documentElement: docEl,
        createElement: (t) => makeHostEl(t),
        getElementById: () => null,
        querySelector: (sel) => (sel === '.glossary-content' ? { tagName: 'DIV' } : null),
      };
      const win = {
        document: doc,
        eval() {},
        chrome: { webview: { postMessage() {} } },
        getComputedStyle() {
          return {
            backgroundColor: 'rgb(255, 255, 255)',
            borderTopWidth: '1px',
            borderTopStyle: 'solid',
            borderTopColor: 'rgb(209, 209, 214)',
            borderTopLeftRadius: '10px',
          };
        },
      };
      doc.defaultView = win;
      el.contentWindow = win;
      el.contentDocument = doc;
    }
    return el;
  }

  const byId = {};
  const body = makeHostEl('body');
  const head = makeHostEl('head');
  const origAppend = body.appendChild;
  body.appendChild = (c) => { if (c.id) byId[c.id] = c; return origAppend(c); };
  const origHeadAppend = head.appendChild;
  head.appendChild = (c) => { if (c.id) byId[c.id] = c; return origHeadAppend(c); };
  const doc = {
    body,
    head,
    documentElement: makeHostEl('html'),
    createElement: makeHostEl,
    getElementById: (id) => byId[id] || null,
  };
  class FakeRO {
    constructor(cb) { this.cb = cb; this.targets = []; this.disconnected = false; resizeObservers.push(this); }
    observe(t) { this.targets.push(t); }
    disconnect() { this.disconnected = true; }
  }
  class FakeMO {
    constructor(cb) { this.cb = cb; this.targets = []; this.disconnected = false; mutationObservers.push(this); }
    observe(t) { this.targets.push(t); }
    disconnect() { this.disconnected = true; }
  }
  const win = {
    document: doc,
    innerWidth: 360,
    innerHeight: 480,
    devicePixelRatio: 1,
    ResizeObserver: FakeRO,
    MutationObserver: FakeMO,
    chrome: { webview: { postMessage(m) { hostPosts.push(m); } } },
  };
  win.top = win;
  win.self = win;
  const ctx = {
    window: win, document: doc,
    Map, Set, WeakMap, WeakSet, Math, Array, parseFloat, isFinite, console,
  };
  vm.runInNewContext(hostSrc, ctx);
  const host = win.__globalLookupHost;
  host.beginLookup('root', { source: 'desktop', routeEpoch: 1, lookupEpoch: 1 });
  host.renderStack({
    popups: [{
      id: 'root',
      parentIndex: -1,
      frame: { left: 0, top: 0, width: 360, height: 480 },
      settingsJs: '/* init */',
    }],
  });
  const shell = doc.getElementById('global-lookup-host-layer').children
    .find((c) => c.className === 'global-lookup-frame-shell');
  const iframe = shell.children.find((c) => c.tagName === 'IFRAME');

  // Post-ready ResizeObserver grows shell when modal / details expands content.
  const desktopRo = resizeObservers.find((o) => !o.disconnected && o.targets.includes(iframe.contentDocument.body));
  assert.ok(desktopRo, 'desktop route must keep post-ready ResizeObserver on iframe body');
  iframe.contentDocument.body.scrollHeight = 250;
  iframe.contentDocument.body.offsetHeight = 250;
  hostPosts.length = 0;
  desktopRo.cb();
  const resizedBox = hostPosts.filter((m) => m.handler === 'overlaySize').pop();
  assert.ok(resizedBox, 'post-ready body growth must emit overlaySize');
  assert.strictEqual(shell.style.height, Math.ceil(250 * 1.8) + 'px');

  // Modal class toggle on documentElement also triggers desktop re-measure.
  const desktopMo = mutationObservers.find(
    (o) => !o.disconnected && o.targets.includes(iframe.contentDocument.documentElement),
  );
  assert.ok(desktopMo, 'desktop route must observe modal classes on documentElement');
  iframe.contentDocument.documentElement.classList.add('crossapp-audio-open');
  iframe.contentDocument.body.scrollHeight = 260;
  iframe.contentDocument.body.offsetHeight = 260;
  hostPosts.length = 0;
  desktopMo.cb();
  assert.ok(hostPosts.some((m) => m.handler === 'overlaySize'),
    'opening modal class must trigger overlaySize re-measure');

  // Manual drag-resize floor prevents unexpected shrinking below user height.
  win.innerWidth = 360;
  win.innerHeight = 480;
  assert.strictEqual(host.beginLiveResize(), true);
  win.innerHeight = 460; // delta -20 -> nextH = 468 - 20 = 448
  assert.strictEqual(host.handleWindowResize(), true);
  host.endLiveResize();
  iframe.contentDocument.body.scrollHeight = 100;
  iframe.contentDocument.body.offsetHeight = 100;
  desktopRo.cb();
  assert.ok(parseFloat(shell.style.height) >= 448,
    'user-dragged height floor must not shrink unexpectedly on remeasure');
}

// 3. definition.js: ResizeObserver, image load, details toggle, fonts.ready,
//    raw HTML <table> wrapping, overflow-wrap: anywhere.
{
  const reportedHeights = [];
  const ros = [];
  const docListeners = {};
  let resolveFonts;
  const fontsReady = new Promise((r) => { resolveFonts = r; });

  function makeDefEl(tag) {
    const classes = new Set();
    const el = {
      tagName: tag.toUpperCase(),
      style: {},
      dataset: {},
      children: [],
      childNodes: [],
      parentNode: null,
      parentElement: null,
      attributes: {},
      _listeners: {},
      classList: {
        add(...cs) { cs.forEach((c) => classes.add(c)); },
        contains(c) { return classes.has(c); },
      },
      setAttribute(k, v) { el.attributes[k] = String(v); },
      getAttribute(k) { return k in el.attributes ? el.attributes[k] : null; },
      hasAttribute(k) { return k in el.attributes; },
      addEventListener(type, fn) { (el._listeners[type] = el._listeners[type] || []).push(fn); },
      appendChild(c) {
        if (c.parentNode) {
          const i = c.parentNode.children.indexOf(c);
          if (i >= 0) c.parentNode.children.splice(i, 1);
        }
        c.parentNode = el;
        c.parentElement = el;
        el.children.push(c);
        el.childNodes.push(c);
        return c;
      },
      insertBefore(newNode, refNode) {
        const i = el.children.indexOf(refNode);
        newNode.parentNode = el;
        newNode.parentElement = el;
        if (i >= 0) el.children.splice(i, 0, newNode);
        else el.children.push(newNode);
        return newNode;
      },
      closest(sel) {
        for (let cur = el; cur; cur = cur.parentElement) {
          if (sel === 'table' && cur.tagName === 'TABLE') return cur;
          if (sel === '.gloss-sc-table-container' && cur.classList.contains('gloss-sc-table-container')) return cur;
        }
        return null;
      },
      querySelectorAll(sel) {
        const out = [];
        const walk = (n) => {
          for (const c of n.children || []) {
            if (sel === 'table' && c.tagName === 'TABLE') out.push(c);
            if (sel === 'img' && c.tagName === 'IMG') out.push(c);
            walk(c);
          }
        };
        walk(el);
        return out;
      },
    };
    Object.defineProperty(el, 'innerHTML', {
      get() { return el._html || ''; },
      set(v) {
        el._html = v;
        el.children = [];
        el.childNodes = [];
        if (String(v).includes('<table')) {
          const t = makeDefEl('table');
          el.appendChild(t);
        }
        if (String(v).includes('<img')) {
          const img = makeDefEl('img');
          el.appendChild(img);
        }
      },
    });
    return el;
  }

  const contentEl = makeDefEl('div');
  contentEl.id = 'content';
  const bodyEl = makeDefEl('body');
  bodyEl.scrollHeight = 120;
  const docEl = makeDefEl('html');
  docEl.style.setProperty = () => {};
  const document = {
    documentElement: docEl,
    body: bodyEl,
    fonts: { ready: fontsReady },
    getElementById: (id) => (id === 'content' ? contentEl : null),
    createElement: makeDefEl,
    createTextNode: (t) => ({ nodeType: 3, textContent: t }),
    addEventListener(type, fn) { (docListeners[type] = docListeners[type] || []).push(fn); },
  };
  const window = {
    innerWidth: 400,
    devicePixelRatio: 1,
    flutter_inappwebview: {
      callHandler(name, val) {
        if (name === 'contentHeight') reportedHeights.push(val);
      },
    },
  };
  class DefRO {
    constructor(cb) { this.cb = cb; this.targets = []; ros.push(this); }
    observe(t) { this.targets.push(t); }
  }
  const ctx = {
    window,
    document,
    ResizeObserver: DefRO,
    requestAnimationFrame: (cb) => { cb(); return 0; },
    rewriteDictLinks: (html) => html,
    applyDictTreeTheme: () => {},
    hostedDictCss: (css) => css,
    rewriteDictionaryMediaPath: () => null,
    console: { log() {}, warn() {}, error() {} },
    Set, Array, Object, String, Number, Math, RegExp, JSON, URLSearchParams,
    Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 },
    NodeFilter: { SHOW_TEXT: 4 },
  };
  vm.runInNewContext(defSrc, ctx);

  window.renderDefinition('<table><tr><td>wide</td></tr></table><img src="a.png">', 'MDX', '', 16, false);
  assert.strictEqual(contentEl.style.overflowWrap, 'anywhere');
  assert.strictEqual(reportedHeights.at(-1), 120);
  // Raw table wrapped in .gloss-sc-table-container.
  const wrapper = contentEl.children[0];
  assert.strictEqual(wrapper.style.overflowWrap, 'anywhere');
  assert.ok(wrapper.children.some((c) => c.classList.contains('gloss-sc-table-container')),
    'definition.js must wrap raw HTML <table> in .gloss-sc-table-container');

  // ResizeObserver installed on document.body and triggers height re-report.
  assert.strictEqual(ros.length, 1);
  assert.deepStrictEqual(ros[0].targets, [bodyEl]);
  bodyEl.scrollHeight = 240;
  ros[0].cb();
  assert.strictEqual(reportedHeights.at(-1), 240);

  // Image load triggers height re-report.
  const img = wrapper.querySelectorAll('img')[0];
  assert.ok(img && img._listeners.load && img._listeners.load.length > 0);
  bodyEl.scrollHeight = 310;
  img._listeners.load[0]();
  assert.strictEqual(reportedHeights.at(-1), 310);

  // <details> toggle triggers height re-report.
  assert.ok(docListeners.toggle && docListeners.toggle.length > 0);
  bodyEl.scrollHeight = 420;
  docListeners.toggle[0]();
  assert.strictEqual(reportedHeights.at(-1), 420);

  // document.fonts.ready triggers height re-report.
  bodyEl.scrollHeight = 460;
  resolveFonts();
  Promise.resolve().then(() => Promise.resolve()).then(() => {
    assert.strictEqual(reportedHeights.at(-1), 460);
    console.log('track_c_js_ok');
  });
}
''';

class _SectionsFakeEngine extends FakeDictBrowseEngine {
  _SectionsFakeEngine(super.keys, {required this.sectionList});

  final List<HeadwordSection> sectionList;

  @override
  Future<List<HeadwordSection>> sections(
    String dictionary, {
    required List<String> hiddenKeyPrefixes,
  }) async => sectionList;
}

String? _resolveNode() {
  final List<String> candidates = Platform.isWindows
      ? <String>['node.exe', 'node']
      : <String>['node'];
  for (final String name in candidates) {
    try {
      final ProcessResult probe = Process.runSync(name, <String>['--version']);
      if (probe.exitCode == 0) return name;
    } on ProcessException {
      // try next candidate
    }
  }
  return null;
}
