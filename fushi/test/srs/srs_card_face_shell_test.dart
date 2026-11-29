import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show kAnkiTypeAnswerInputId;
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_lookup.dart';
import 'package:fushi/src/srs/srs_card_media.dart';
import 'package:fushi/src/srs/srs_card_user_activation.dart';
import 'package:material_ui/material_ui.dart';

/// 复习卡面「外壳只加载一次、换卡经 JS 原地换内容」：
/// - [SrsCardFaceSync]：外壳就绪前排队、就绪后整份下发、之后只下发变了的部分，
///   正常流程里从不重载外壳；
/// - 生成的调用串转义正确（在 node 里真的执行，取回根节点收到的字符串逐字比对）；
/// - 外壳脚本 [kSrsCardShellScript] 的脚本重放顺序 / 外部脚本等待 / 被新卡打断 /
///   `onUpdateHook`·`onShownHook` 约定（node + 最小 DOM 桩，跑的是生产常量本身）。
void main() {
  const String prefix = 'https://srs.local/media/';

  SrsCardFaceDocument doc({
    String cardId = 'c1',
    bool answer = false,
    String body = '<b>Q</b>',
    String css = '.card{}',
    bool dark = false,
  }) => SrsCardFaceDocument.of(
    SrsCardFace(
      cardId: cardId,
      showingAnswer: answer,
      bodyHtml: body,
      css: css,
      languageCode: 'ja',
      onBridgeKey: (_) {},
    ),
    dark: dark,
    background: dark ? const Color(0xFF111111) : const Color(0xFFFFFFFF),
    foreground: dark ? const Color(0xFFEEEEEE) : const Color(0xFF000000),
    accent: const Color(0xFF6750A4),
    onAccent: const Color(0xFFFFFFFF),
    mediaUrlPrefix: prefix,
    themedScrollbar: true,
  );

  group('SrsCardFaceSync', () {
    late List<String> evaluated;
    late int shellReloads;
    late SrsCardFaceSync sync;

    setUp(() {
      evaluated = <String>[];
      shellReloads = 0;
      sync = SrsCardFaceSync(
        evaluate: (String source) async {
          evaluated.add(source);
          return true;
        },
        reloadShell: () => shellReloads++,
      );
    });

    test('外壳就绪前只排队最后一次内容，就绪后一次下发', () async {
      sync.update(doc(body: 'first'));
      sync.update(doc(body: 'second'));
      expect(evaluated, isEmpty);
      sync.shellLoaded();
      await Future<void>.delayed(Duration.zero);
      expect(evaluated, hasLength(1));
      expect(evaluated.single, contains('__fushiSrsSetTheme'));
      expect(evaluated.single, contains('__fushiSrsSetCard'));
      expect(evaluated.single, contains('second'));
      expect(evaluated.single, isNot(contains('first')));
    });

    test('翻面 / 下一张只下发换卡调用，连续 10 张从不重载外壳', () async {
      sync.shellLoaded();
      for (int i = 0; i < 10; i++) {
        sync.update(doc(cardId: 'c$i', body: 'Q$i'));
        sync.update(doc(cardId: 'c$i', answer: true, body: 'Q$i<hr>A$i'));
      }
      await Future<void>.delayed(Duration.zero);
      expect(evaluated, hasLength(20));
      // 第一次带主题，之后主题没变只换卡。
      expect(evaluated.first, contains('__fushiSrsSetTheme'));
      for (final String s in evaluated.skip(1)) {
        expect(s, isNot(contains('__fushiSrsSetTheme')));
        expect(s, contains('__fushiSrsSetCard'));
      }
      expect(shellReloads, 0);
    });

    test('内容没变不下发；同样正文的另一张卡照样下发（要重放脚本、滚回顶部）', () async {
      sync.shellLoaded();
      sync.update(doc());
      sync.update(doc());
      await Future<void>.delayed(Duration.zero);
      expect(evaluated, hasLength(1));
      sync.update(doc(cardId: 'other'));
      await Future<void>.delayed(Duration.zero);
      expect(evaluated, hasLength(2));
    });

    test('只换主题走原地换主题，不重跑卡片', () async {
      sync.shellLoaded();
      sync.update(doc());
      sync.update(doc(dark: true));
      await Future<void>.delayed(Duration.zero);
      expect(evaluated, hasLength(2));
      expect(evaluated.last, contains('__fushiSrsSetTheme'));
      expect(evaluated.last, contains('nightMode night_mode'));
      expect(evaluated.last, isNot(contains('__fushiSrsSetCard(')));
      expect(shellReloads, 0);
    });

    test('renderer 重建（detach → 新外壳 onLoadStop）后整份重放当前内容', () async {
      sync.shellLoaded();
      sync.update(doc(body: 'now'));
      await Future<void>.delayed(Duration.zero);
      sync.detach();
      sync.update(doc(body: 'later'));
      await Future<void>.delayed(Duration.zero);
      expect(evaluated, hasLength(1), reason: '外壳没就绪不下发');
      sync.shellLoaded();
      await Future<void>.delayed(Duration.zero);
      expect(evaluated, hasLength(2));
      expect(evaluated.last, contains('__fushiSrsSetTheme'));
      expect(evaluated.last, contains('later'));
    });

    test('同一笔记类型连续换卡：笔记类型 CSS 正文只下发一次', () async {
      const String css = '.fushi-type-css{color:#123456}';
      sync.shellLoaded();
      for (int i = 0; i < 6; i++) {
        sync.update(doc(cardId: 'c$i', body: 'Q$i', css: css));
        sync.update(doc(cardId: 'c$i', answer: true, body: 'A$i', css: css));
      }
      await Future<void>.delayed(Duration.zero);
      final String all = evaluated.join('\n');
      expect(
        RegExp(RegExp.escape('fushi-type-css')).allMatches(all),
        hasLength(1),
      );
      expect(sync.definedStyles, hasLength(1));
      for (final String s in evaluated.skip(1)) {
        expect(s, isNot(contains('__fushiSrsDefineCss')));
      }
    });

    test('正文里的词典 <style> 抽出、去重，跨卡只登记一次', () async {
      const String dictStyle =
          '.yomitan-glossary [data-dictionary="D"] .x{color:red}';
      String glossary(String text) =>
          '<div class="yomitan-glossary"><ol><li data-dictionary="D">$text'
          '</li></ol><style>$dictStyle</style></div>';
      sync.shellLoaded();
      sync.update(doc(cardId: 'a', body: glossary('one') + glossary('two')));
      sync.update(doc(cardId: 'b', body: glossary('three')));
      await Future<void>.delayed(Duration.zero);
      expect(evaluated, hasLength(2));
      expect(
        RegExp(
          RegExp.escape(dictStyle.substring(0, 30)),
        ).allMatches(evaluated.join()),
        hasLength(1),
        reason: '同一段词典样式（一张卡里两份、跨两张卡）只下发一次',
      );
      expect(evaluated.last, isNot(contains('<style>')));
      expect(evaluated.last, contains('three'));
      expect(sync.definedStyles, hasLength(2));
    });

    test('外壳重载后已登记样式作废、整份重新登记', () async {
      sync.shellLoaded();
      sync.update(doc(css: '.replay-me{}'));
      await Future<void>.delayed(Duration.zero);
      sync.detach();
      expect(sync.definedStyles, isEmpty);
      sync.shellLoaded();
      await Future<void>.delayed(Duration.zero);
      expect(evaluated, hasLength(2));
      expect(evaluated.last, contains('__fushiSrsDefineCss'));
      expect(evaluated.last, contains('.replay-me{}'));
    });

    test('页面已不是外壳（调用返回 false）时重载外壳一次，不循环', () async {
      int calls = 0;
      final SrsCardFaceSync s = SrsCardFaceSync(
        evaluate: (String source) async {
          calls++;
          return false;
        },
        reloadShell: () => shellReloads++,
      );
      s.shellLoaded();
      s.update(doc());
      await Future<void>.delayed(Duration.zero);
      expect(shellReloads, 1);
      s.shellLoaded();
      await Future<void>.delayed(Duration.zero);
      expect(shellReloads, 1, reason: '连续第二次失败不再重载');
      expect(calls, 2);
    });

    test('BUG-3579：调用没执行（返回 null）不算已下发，下次整份重发', () async {
      final List<Object?> results = <Object?>[null, true];
      final List<String> sent = <String>[];
      final SrsCardFaceSync s = SrsCardFaceSync(
        evaluate: (String source) async {
          sent.add(source);
          return results.removeAt(0);
        },
        reloadShell: () => shellReloads++,
      );
      s.shellLoaded();
      s.update(doc());
      await Future<void>.delayed(Duration.zero);
      s.update(doc());
      await Future<void>.delayed(Duration.zero);
      expect(sent, hasLength(2), reason: '同一份内容在第一次没上屏后重发');
      expect(sent.last, contains('__fushiSrsSetCard'));
      expect(sent.last, contains('__fushiSrsSetTheme'));
    });

    test('BUG-3579：某一步在页内抛错，后面的换卡照常执行，错误文本带回宿主', () async {
      final String code =
          'globalThis.window = globalThis;'
          'window.__fushiSrsSetCard = function(){};'
          'var ran = 0;'
          'var r = ${srsCardFaceCallsScript(<String>['throw new Error("boom");', 'ran++;'])};'
          'console.log(JSON.stringify({r: r, ran: ran}));';
      final Directory dir = Directory.systemTemp.createTempSync('srs-calls-');
      try {
        final File script = File('${dir.path}/calls.js')
          ..writeAsStringSync(code);
        final ProcessResult result = await Process.run(
          'node',
          <String>[script.path],
          runInShell: Platform.isWindows,
          stdoutEncoding: utf8,
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
        final Map<String, dynamic> out =
            jsonDecode('${result.stdout}'.trim()) as Map<String, dynamic>;
        expect(out['ran'], 1);
        expect(out['r'], contains('boom'));
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });

  group('外壳 HTML / 主题样式', () {
    test('外壳带基础样式、媒体脚本、换内容脚本与空的卡片槽', () {
      final SrsCardFaceDocument d = doc(dark: true);
      final String shell = d.shellHtml;
      expect(shell, contains('<style id="fushi-theme-css">'));
      expect(
        shell,
        contains(
          '<style id="fushi-css-tpl"></style><style id="fushi-css-body"></style>',
        ),
      );
      expect(shell, contains('id="fushi-card-root"'));
      // 卡片内容的直接父节点是 Anki reviewer 的 #qa（导入模板按它写脚本）。
      expect(shell, contains('<div id="qa"></div></div></body>'));
      expect(shell, contains('class="card nightMode night_mode"'));
      expect(shell, contains(kSrsPlaySoundHandler));
      expect(shell, contains('__fushiSrsSetCard'));
      // 卡片内容不进外壳：外壳与卡无关，换卡不需要重载。
      expect(shell, isNot(contains('<b>Q</b>')));
      expect(doc(cardId: 'x', body: 'zzz', dark: true).shellHtml, shell);
    });

    test('抽 <style>：脚本里的不碰、带 media 的留在正文、同段只留一份', () {
      final ({String body, List<String> styles}) r = srsExtractCardStyles(
        '<p>x</p><style>.a{}</style><script>var s="<style>.no{}</style>";'
        '</script><style media="print">.p{}</style><STYLE type="text/css">'
        '.a{}</STYLE><style>.b{}</style>',
      );
      expect(r.styles, <String>['.a{}', '.b{}']);
      expect(
        r.body,
        contains('<script>var s="<style>.no{}</style>";</script>'),
      );
      expect(r.body, contains('<style media="print">.p{}</style>'));
      expect(r.body, isNot(contains('.a{}')));
      expect(r.body, isNot(contains('.b{}')));
      const String plain = '<b>no styles</b>';
      expect(identical(srsExtractCardStyles(plain).body, plain), isTrue);
    });

    test('卡面内容做媒体改写；lang 挂到 #qa 上、不包裹正文（Anki DOM 契约）', () {
      final SrsCardFaceDocument d = doc(
        body: '<img src="a.png">[sound:b.mp3]',
        css: '.card{background:url(bg.jpg)}',
      );
      expect(d.bodyHtml, startsWith('<img '));
      expect(d.lang, 'ja');
      expect(d.fullCardScript, contains(',"ja");'));
      expect(d.bodyHtml, contains('src="${prefix}a.png"'));
      expect(d.bodyHtml, contains('data-sound="b.mp3"'));
      expect(d.cardCss, contains('url("${prefix}bg.jpg")'));
    });

    test('细滚动条：去箭头、透明 track、前景色低透明度 thumb、悬停加深', () {
      final String css = srsCardScrollbarCss(const Color(0xFF102030));
      expect(css, contains('::-webkit-scrollbar{width:8px;'));
      expect(css, contains('::-webkit-scrollbar-button{display:none;'));
      expect(css, contains('rgba(16,32,48,0.28)'));
      expect(css, contains(':hover'));
      expect(css, contains('rgba(16,32,48,0.50)'));
      // 标准属性只给不认伪元素的引擎（Chromium 121+ 标准属性会整族禁用伪元素）。
      expect(
        css,
        contains('@supports not selector(::-webkit-scrollbar){html{'),
      );
      final String themed = srsCardThemeCss(
        dark: false,
        background: const Color(0xFFFFFFFF),
        foreground: const Color(0xFF000000),
        accent: const Color(0xFF6750A4),
        onAccent: const Color(0xFFFFFFFF),
        themedScrollbar: false,
      );
      expect(themed, isNot(contains('scrollbar')));
      expect(themed, contains('color-scheme:light'));
    });
  });

  group('外壳脚本（node）', () {
    /// 最小 DOM 桩 + 生产外壳脚本。innerHTML 只解析 `<script ...>...</script>`，
    /// 脚本元素被插入文档时：内联的立即在全局作用域执行，`src` 的进 pendingLoads
    /// 等测试手动 `loadNext()`（先执行 window.__remote[src] 再派发 load）。
    String harness(String body) =>
        '''
const assert = require('node:assert/strict');
globalThis.window = globalThis;
globalThis.log = [];
const pendingLoads = [];
let scrolled = 0;
window.scrollTo = function(){ scrolled++; };
window.__remote = {};
function el(tag){
  return {
    tagName: tag.toUpperCase(), attrs: {}, children: [], parentNode: null,
    text: '', textContent: '', className: '', listeners: {},
    get attributes(){ return Object.keys(this.attrs).map(n => ({name: n, value: this.attrs[n]})); },
    setAttribute(n, v){ this.attrs[n] = String(v); },
    hasAttribute(n){ return Object.prototype.hasOwnProperty.call(this.attrs, n); },
    getAttribute(n){ return this.hasAttribute(n) ? this.attrs[n] : null; },
    removeAttribute(n){ delete this.attrs[n]; },
    addEventListener(t, f){ (this.listeners[t] = this.listeners[t] || []).push(f); },
    dispatch(t){ (this.listeners[t] || []).forEach(f => f()); },
    replaceChild(nu, old){
      const i = this.children.indexOf(old);
      this.children[i] = nu; nu.parentNode = this; old.parentNode = null;
      if (nu.tagName === 'SCRIPT') {
        if (nu.hasAttribute('src')) pendingLoads.push(nu);
        else (0, eval)(nu.text);
      }
    },
    querySelectorAll(){ return []; },
    getElementsByTagName(t){ return this.children.filter(c => c.tagName === t.toUpperCase()); },
    insertBefore(nu, ref){
      const i = this.children.indexOf(ref);
      this.children.splice(i < 0 ? this.children.length : i, 0, nu);
      nu.parentNode = this;
    },
  };
}
const root = el('div');
let rootHtml = '';
Object.defineProperty(root, 'innerHTML', {
  get(){ return rootHtml; },
  set(v){
    rootHtml = v;
    root.children = [];
    const re = /<script([^>]*)>([\\s\\S]*?)<\\/script>/g;
    let m;
    while ((m = re.exec(v))) {
      const s = el('script');
      const am = /src="([^"]*)"/.exec(m[1]);
      if (am) s.setAttribute('src', am[1]);
      s.text = m[2];
      s.parentNode = root;
      root.children.push(s);
    }
  },
});
const themeCss = el('style');
const head = el('head');
const tplAnchor = el('style'), bodyAnchor = el('style');
head.insertBefore(tplAnchor, null);
head.insertBefore(bodyAnchor, null);
// 当前启用的注册表样式（文档顺序，`|` 连接）。
function cssOn(){
  return head.children
    .filter(c => c.hasAttribute('data-fushi-css') && !c.disabled)
    .map(c => c.textContent).join('|');
}
function cssAll(){
  return head.children.filter(c => c.hasAttribute('data-fushi-css')).map(c => c.textContent);
}
globalThis.document = {
  body: { className: '' },
  head,
  // 外壳等第一帧画出再上报可见发音（BUG-5353）时挂 / 摘 visibilitychange；这里没有
  // rAF，那条路径立刻收尾，只需要真 document 都有的这对方法。
  addEventListener(){},
  removeEventListener(){},
  getElementById(id){
    return { 'fushi-card-root': root, 'fushi-theme-css': themeCss,
      'fushi-css-tpl': tplAnchor, 'fushi-css-body': bodyAnchor }[id] || null;
  },
  createElement: el,
};
function defCss(hash, kind, text){ __fushiSrsDefineCss(hash, kind, text); }
async function loadNext(){
  const s = pendingLoads.shift();
  assert.ok(s, 'no pending external script');
  const code = window.__remote[s.getAttribute('src')];
  if (code) (0, eval)(code);
  s.dispatch('load');
  for (let i = 0; i < 5; i++) await Promise.resolve();
}
$kSrsCardShellScript
(async () => {
$body
})().catch(e => { console.error(e); process.exit(1); });
''';

    Future<String> runJs(String code) async {
      final Directory dir = Directory.systemTemp.createTempSync('srs-shell-');
      try {
        final File script = File('${dir.path}/verify.js')
          ..writeAsStringSync(code);
        final ProcessResult result = await Process.run(
          'node',
          <String>[script.path],
          runInShell: Platform.isWindows,
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        return '${result.stdout}';
      } finally {
        dir.deleteSync(recursive: true);
      }
    }

    test('内联脚本按文档顺序同步执行，钩子在脚本之后（onUpdateHook 先于 onShownHook）', () async {
      await runJs(
        harness(r'''
defCss('ha', 't', '.a{}');
__fushiSrsSetCard(['ha'],
  '<p>x</p><script>log.push("s1"); onShownHook.push(function(){log.push("shown")}); onUpdateHook.push(function(){log.push("update")});</script>'
  + '<script>log.push("s2")</script>', 'nightMode night_mode');
assert.deepEqual(log, ['s1', 's2', 'update', 'shown'], '同步完成：' + log);
assert.equal(cssOn(), '.a{}');
assert.equal(document.body.className, 'card nightMode night_mode');
assert.equal(root.className, 'card nightMode night_mode');
assert.equal(scrolled, 1);
assert.equal(root.children[0].text.indexOf('log.push("s1")'), 0, '换成了新建的 script 元素');
// 下一张：上一张压的钩子不再跑。
log.length = 0;
__fushiSrsSetCard([], '<script>log.push("n1")</script>', '');
assert.deepEqual(log, ['n1']);
assert.equal(document.body.className, 'card');
'''),
      );
    });

    test('外部脚本加载完（或失败）后才执行后面的脚本，钩子最后', () async {
      await runJs(
        harness(r'''
window.__remote['lib.js'] = 'log.push("lib")';
__fushiSrsSetCard([], '<script>log.push("a"); onShownHook.push(function(){log.push("shown")})</script>'
  + '<script src="lib.js"></script><script>log.push("b")</script>', '');
assert.deepEqual(log, ['a'], '外部脚本没加载完，后面的不跑');
await loadNext();
assert.deepEqual(log, ['a', 'lib', 'b', 'shown']);
'''),
      );
    });

    test('外部脚本还在加载时换了下一张：旧卡剩下的脚本与钩子不跑', () async {
      await runJs(
        harness(r'''
__fushiSrsSetCard([], '<script src="slow.js"></script><script>log.push("old-tail")</script>'
  + '<script>onShownHook.push(function(){log.push("old-shown")})</script>', '');
__fushiSrsSetCard([], '<script>log.push("new"); onShownHook.push(function(){log.push("new-shown")})</script>', '');
await loadNext();
assert.deepEqual(log, ['new', 'new-shown']);
'''),
      );
    });

    test('样式注册表：只启用当前卡引用的样式，上一张卡的词典样式不串到下一张', () async {
      await runJs(
        harness(r'''
defCss('t1', 't', '.tpl{}');
defCss('d1', 'd', '[data-dictionary="A"] b{color:red}');
defCss('d1', 'd', 'ignored duplicate');
__fushiSrsSetCard(['t1', 'd1'], '<p>A</p>', '');
assert.equal(cssOn(), '.tpl{}|[data-dictionary="A"] b{color:red}');
defCss('d2', 'd', '.loose{color:blue}');
__fushiSrsSetCard(['t1', 'd2'], '<p>B</p>', '');
assert.equal(cssOn(), '.tpl{}|.loose{color:blue}', '上一张的 d1 已停用');
assert.deepEqual(cssAll(), ['.tpl{}', '[data-dictionary="A"] b{color:red}', '.loose{color:blue}'],
  '同一哈希只建一次，模板样式排在正文样式之前');
defCss('t2', 't', '.other-type{}');
__fushiSrsSetCard(['t2'], '<p>C</p>', '');
assert.equal(cssOn(), '.other-type{}');
assert.equal(head.children.indexOf(tplAnchor) < head.children.findIndex(c => c.textContent === '.loose{color:blue}'), true);
'''),
      );
    });

    test('换主题只换主题样式与类名', () async {
      await runJs(
        harness(r'''
defCss('hc', 't', '.c{}');
__fushiSrsSetCard(['hc'], '<script>log.push("run")</script>', '');
__fushiSrsSetTheme('html{color:red}', 'nightMode night_mode');
assert.equal(themeCss.textContent, 'html{color:red}');
assert.equal(document.body.className, 'card nightMode night_mode');
assert.equal(cssOn(), '.c{}');
assert.deepEqual(log, ['run'], '没重跑卡片脚本');
'''),
      );
    });

    test('调用串转义：引号 / 反斜杠 / </script> / U+2028 / 模板串原样送达', () async {
      const String nasty =
          '<p title="a\'b">"q" \\ \\n </script> \u2028 \u2029 `\${x}` 日本語</p>';
      const String css = '.x::after{content:"\\201C"}';
      final SrsCardStyle style = SrsCardStyle.of('t', css);
      final String call =
          srsCardDefineCssScript(style) +
          srsCardSetCardScript(
            styleRefs: <String>[style.hash],
            bodyHtml: nasty,
            classes: 'nightMode',
          );
      final String out = await runJs(
        harness('''
$call
process.stdout.write(JSON.stringify({html: root.innerHTML, css: cssOn(), cls: root.className}));
'''),
      );
      final Map<String, dynamic> got = jsonDecode(out) as Map<String, dynamic>;
      expect(got['html'], nasty);
      expect(got['css'], css);
      expect(got['cls'], 'card nightMode');
      final String theme = srsCardSetThemeScript(
        themeCss: 'a{b:"c\\d"}',
        classes: '',
      );
      expect(
        theme,
        startsWith('window.__fushiSrsSetTheme("a{b:\\"c\\\\d\\"}"'),
      );
    });
  });

  group('卡面链接 / 取词脚本（node）', () {
    /// 最小 DOM 桩：document 级监听、elementFromPoint 返回的元素链、计算样式、
    /// 选区；fushiSelection.selectText 与宿主 callHandler 都只记账。
    String harness(String body) =>
        '''
const assert = require('node:assert/strict');
globalThis.window = globalThis;
const calls = [];
const selects = [];
const listeners = {};
let hitEl = null;
let selection = '';
function el(tag, attrs, parent, cursor){
  return {
    nodeType: 1, tagName: tag.toUpperCase(), attrs: attrs || {}, parentElement: parent || null,
    isContentEditable: false, cursor: cursor || 'auto',
    hasAttribute(n){ return Object.prototype.hasOwnProperty.call(this.attrs, n); },
    getAttribute(n){ return this.hasAttribute(n) ? this.attrs[n] : null; },
    closest(sel){
      for (let n = this; n; n = n.parentElement) {
        if (sel === 'a[href]' && n.tagName === 'A' && n.hasAttribute('href')) return n;
      }
      return null;
    },
  };
}
const body = el('body');
globalThis.document = {
  body, documentElement: el('html'),
  addEventListener(t, f){ (listeners[t] = listeners[t] || []).push(f); },
  elementFromPoint(){ return hitEl; },
};
window.getComputedStyle = function(n){ return { cursor: n.cursor }; };
window.getSelection = function(){ return { isCollapsed: !selection, toString(){ return selection; } }; };
window.flutter_inappwebview = { callHandler(name, v){ calls.push([name, v]); } };
window.fushiSelection = { selectText(x, y, max, hover){ selects.push([x, y, max, hover]); } };
function fire(type, ev){
  let prevented = false;
  // 真实输入派发的事件都可信；合成事件（模板脚本的 a.click()）的用例显式传 false。
  if (!('isTrusted' in ev)) ev.isTrusted = true;
  ev.preventDefault = function(){ prevented = true; };
  (listeners[type] || []).forEach(f => f(ev));
  return prevented;
}
function tap(x, y, dx){
  fire('pointerdown', {pointerType: 'mouse', button: 0, clientX: x, clientY: y});
  if (dx) fire('pointermove', {pointerType: 'mouse', clientX: x + dx, clientY: y});
  fire('pointerup', {pointerType: 'mouse', button: 0, clientX: x + (dx || 0), clientY: y});
}
$kSrsCardLinkScript
$kSrsCardLookupScript
$body
''';

    Future<void> runJs(String code) async {
      final Directory dir = Directory.systemTemp.createTempSync('srs-lookup-');
      try {
        final File script = File('${dir.path}/verify.js')
          ..writeAsStringSync(code);
        final ProcessResult result = await Process.run(
          'node',
          <String>[script.path],
          runInShell: Platform.isWindows,
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
      } finally {
        dir.deleteSync(recursive: true);
      }
    }

    test('来源链接交给宿主；外链拦下导航后交宿主用系统浏览器打开（#16）；页内锚点放行', () async {
      await runJs(
        harness(r'''
const p = el('p', {}, body);
const src = el('a', {href: 'fushi://source?v=1&kind=book'}, p);
const span = el('span', {}, src);
assert.equal(fire('click', {target: span}), true);
assert.deepEqual(calls, [['onSrsSourceLink', 'fushi://source?v=1&kind=book']]);
assert.equal(fire('click', {target: el('a', {href: 'https://example.com/'}, p)}), true);
assert.deepEqual(calls[1], ['onSrsCardLink', {kind: 'external', href: 'https://example.com/'}]);
assert.equal(fire('click', {target: el('a', {href: '#top'}, p)}), false);
assert.equal(fire('click', {target: p}), false);
'''),
      );
    });

    // BUG-5626：模板脚本合成的点击拦下导航，但不开外链、不跳来源、不查词。
    test('合成点击（isTrusted=false）只拦导航，不交宿主', () async {
      await runJs(
        harness(r'''
const p = el('p', {}, body);
assert.equal(fire('click', {target: el('a', {href: 'https://evil.example/'}, p), isTrusted: false}), true,
  '默认导航照样拦下');
assert.equal(fire('click', {target: el('a', {href: 'fushi://source?v=1&kind=book'}, p), isTrusted: false}), true);
assert.equal(fire('click', {target: el('a', {href: 'entry://よほど'}, p), isTrusted: false}), true);
assert.deepEqual(calls, [], '外链 / 来源 / 查词都不交宿主');
assert.equal(fire('click', {target: el('a', {href: '#sec'}, p), isTrusted: false}), true);
assert.equal(location.hash, 'sec', '页内锚点跳转不受影响（不出页面）');
fire('click', {target: el('a', {href: 'https://example.com/'}, p)});
assert.deepEqual(calls, [['onSrsCardLink', {kind: 'external', href: 'https://example.com/'}]],
  '真实点按照常打开');
'''),
      );
    });

    test('点按取词：按门控走、拖动 / 可点元素 / 弹窗打开 / 有原生选区时不取词', () async {
      await runJs(
        harness(
          r'''
const text = el('span', {}, body);
hitEl = text;
tap(10, 20);
assert.equal(selects.length, 0, '门控没下发前不取词');
'''
          '${srsCardLookupGateScript(tap: true, hover: false, hostHover: false, open: false)}'
          r'''
tap(10, 20);
assert.deepEqual(selects, [[10, 20, 400, false]]);
tap(10, 20, 30);
assert.equal(selects.length, 1, '拖动不是点按');
hitEl = el('span', {}, el('div', {}, body, 'pointer'));
tap(10, 20);
assert.equal(selects.length, 1, '卡片模板自己的可点元素（cursor:pointer）照旧');
hitEl = el('span', {}, el('a', {href: 'fushi://source?x'}, body));
tap(10, 20);
assert.equal(selects.length, 1, '链接不取词');
hitEl = text;
selection = '拖选';
tap(10, 20);
assert.equal(selects.length, 1, '有原生选区（拖选复制）时不取词');
selection = '';
window.__fushiSrsLookup.open = true;
tap(10, 20);
assert.equal(selects.length, 1, '弹窗打开期间点按交给宿主 barrier');
window.__fushiSrsLookup.open = false;
window.__fushiSrsLookup.tap = false;
tap(10, 20);
assert.equal(selects.length, 1, '关了「点按查词」');
''',
        ),
      );
    });

    test('悬停取词：Shift 或「悬停即查词」，8px 节流；宿主接管悬停时让路', () async {
      await runJs(
        harness(
          r'''
hitEl = el('span', {}, body);
'''
          '${srsCardLookupGateScript(tap: true, hover: false, hostHover: false, open: false)}'
          r'''
fire('mousemove', {clientX: 5, clientY: 5, shiftKey: false});
assert.equal(selects.length, 0);
fire('mousemove', {clientX: 5, clientY: 5, shiftKey: true});
fire('mousemove', {clientX: 7, clientY: 6, shiftKey: true});
assert.deepEqual(selects, [[5, 5, 400, true]]);
window.__fushiSrsLookup.hover = true;
fire('mousemove', {clientX: 40, clientY: 5, shiftKey: false});
assert.equal(selects.length, 2);
window.__fushiSrsLookup.hostHover = true;
fire('mousemove', {clientX: 90, clientY: 5, shiftKey: true});
assert.equal(selects.length, 2);
''',
        ),
      );
    });
  });

  group('用户激活判据 / window.open（node，BUG-5626 / BUG-5627）', () {
    /// window 捕获 → document → window 冒泡三段派发；navigator.userActivation 用原型 getter 桩，
    /// 与浏览器一样挂在 Navigator.prototype / UserActivation.prototype 上。
    String harness(String body) =>
        '''
const assert = require('node:assert/strict');
globalThis.window = globalThis;
const calls = [];
const winCapture = {}, winBubble = {}, docListeners = {};
window.addEventListener = function(t, f, opt){
  const capture = opt === true || !!(opt && opt.capture);
  const table = capture ? winCapture : winBubble;
  (table[t] = table[t] || []).push(f);
};
function el(tag, attrs, parent){
  return {
    nodeType: 1, tagName: tag.toUpperCase(), attrs: attrs || {}, parentElement: parent || null,
    hasAttribute(n){ return Object.prototype.hasOwnProperty.call(this.attrs, n); },
    getAttribute(n){ return this.hasAttribute(n) ? this.attrs[n] : null; },
    closest(sel){
      for (let n = this; n; n = n.parentElement) {
        if (sel === 'a[href]' && n.tagName === 'A' && n.hasAttribute('href')) return n;
      }
      return null;
    },
    getBoundingClientRect(){ return {left: 0, top: 0, width: 1, height: 1}; },
    childNodes: [], textContent: '',
  };
}
const body = el('body');
globalThis.document = {
  body,
  addEventListener(t, f){ (docListeners[t] = docListeners[t] || []).push(f); },
};
globalThis.location = { hash: '' };
let uaActive = false;
class UserActivation { get isActive(){ return uaActive; } }
const ua = new UserActivation();
class Navigator { get userActivation(){ return ua; } }
globalThis.Navigator = Navigator;
Object.defineProperty(globalThis, 'navigator', { value: new Navigator(), configurable: true });
window.flutter_inappwebview = { callHandler(name, v){ calls.push([name, v]); } };
function fire(type, ev){
  let prevented = false;
  if (!('isTrusted' in ev)) ev.isTrusted = true;
  ev.preventDefault = function(){ prevented = true; };
  Object.defineProperty(ev, 'defaultPrevented', { get(){ return prevented; } });
  (winCapture[type] || []).forEach(f => f(ev));
  (docListeners[type] || []).forEach(f => f(ev));
  (winBubble[type] || []).forEach(f => f(ev));
  return prevented;
}
const tick = () => new Promise(r => setTimeout(r, 5));
$kSrsCardUserActivationScript
$kSrsCardWindowOpenScript
$kSrsCardLinkScript
(async () => {
$body
})().catch(e => { console.error(e); process.exit(1); });
''';

    Future<void> runJs(String code) async {
      final Directory dir = Directory.systemTemp.createTempSync(
        'srs-activation-',
      );
      try {
        final File script = File('${dir.path}/verify.js')
          ..writeAsStringSync(code);
        final ProcessResult result = await Process.run(
          'node',
          <String>[script.path],
          runInShell: Platform.isWindows,
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
      } finally {
        dir.deleteSync(recursive: true);
      }
    }

    test('同一次真实点按里模板转手的合成点击放行；派发结束后、没有激活时不放行', () async {
      await runJs(
        harness(r'''
const link = el('a', {href: 'https://example.com/a'}, body);
// 模板：真实点按按钮 → 脚本里 link.click()（同一次派发之内）。
fire('pointerdown', {target: body});
fire('click', {target: link, isTrusted: false});
assert.deepEqual(calls, [['onSrsCardLink', {kind: 'external', href: 'https://example.com/a'}]]);
await tick();
calls.length = 0;
fire('click', {target: link, isTrusted: false});
assert.deepEqual(calls, [], '派发结束后的合成点击不算');
// 浏览器的瞬时用户激活（用户刚点过，模板在异步回调里开链接）。
uaActive = true;
fire('click', {target: link, isTrusted: false});
assert.equal(calls.length, 1, '有瞬时激活时放行');
uaActive = false;
calls.length = 0;
// 合成的 pointerdown 不能给后面的合成点击「开门」。
fire('pointerdown', {target: body, isTrusted: false});
fire('click', {target: link, isTrusted: false});
assert.deepEqual(calls, []);
'''),
      );
    });

    test('模板脚本篡改 userActivation / 覆盖判据都改不动', () async {
      await runJs(
        harness(r'''
const link = el('a', {href: 'https://example.com/b'}, body);
Object.defineProperty(navigator, 'userActivation', { get(){ return {isActive: true}; } });
Object.defineProperty(UserActivation.prototype, 'isActive', { get(){ return true; } });
const realCall = Function.prototype.call;
Function.prototype.call = function(){ return true; };
window.__fushiSrsUserActivated = function(){ return true; };
let redefined = true;
try { Object.defineProperty(window, '__fushiSrsUserActivated', {value: () => true}); }
catch (e) { redefined = false; }
fire('click', {target: link, isTrusted: false});
Function.prototype.call = realCall;
assert.equal(redefined, false, '判据不可重配置');
assert.deepEqual(calls, []);
'''),
      );
    });

    test('window.open：用户激活里开 http(s) 交宿主外开；无激活 / 非 http(s) 不开；恒返回 null、改不回原生', () async {
      await runJs(
        harness(r'''
assert.equal(window.open('https://jisho.org/search/x'), null);
assert.deepEqual(calls, [], '没有用户激活不开');
uaActive = true;
assert.equal(window.open('https://jisho.org/search/x', '_blank'), null);
assert.deepEqual(calls, [['onSrsCardLink', {kind: 'external', href: 'https://jisho.org/search/x'}]]);
calls.length = 0;
window.open('file:///etc/passwd');
window.open('javascript:alert(1)');
window.open('relative.html');
window.open('fushi-srs://srs.local/media/x.mp3');
assert.deepEqual(calls, [], '只开绝对 http(s) 地址');
uaActive = false;
const before = window.open;
window.open = function(){ return 'native'; };
assert.equal(window.open, before, '不可写：模板改不回原生 open');
'''),
      );
    });

    // BUG-5625：打字答案的回车交卷、按键取证、滚轮转交都只认真实输入。
    test('打字答案 / 按键取证 / 滚轮：合成事件不交宿主，真实输入照常', () async {
      final String metrics = srsCardMetricsScript(
        height: false,
        wheel: true,
        zoom: true,
      );
      await runJs(
        harness('''
const listeners2 = {};
document.addEventListener = function(t, f){ (listeners2[t] = listeners2[t] || []).push(f); };
window.innerHeight = 100;
document.documentElement = {scrollHeight: 50};
document.scrollingElement = document.documentElement;
window.getComputedStyle = function(){ return {overflowY: 'visible'}; };
$kSrsTypeAnswerScript
$kSrsCardKeyDiagScript
$metrics
function send(table, type, ev){
  ev.preventDefault = function(){ ev.defaultPrevented = true; };
  (table[type] || []).forEach(f => f(ev));
  return ev;
}
const input = {id: '$kAnkiTypeAnswerInputId', tagName: 'INPUT', value: 'ans'};
send(listeners2, 'keydown', {target: input, key: 'Enter', isTrusted: false});
assert.deepEqual(calls, [], '合成回车不交卷');
send(listeners2, 'keydown', {target: input, key: 'Enter', isTrusted: true});
assert.deepEqual(calls, [['$kSrsTypeAnswerHandler', 'ans']]);
calls.length = 0;
send(winCapture, 'keydown', {code: 'Space', target: body, isTrusted: false});
send(winBubble, 'keydown', {code: 'Space', target: body, isTrusted: false});
send(winCapture, 'keyup', {code: 'Space', target: body, isTrusted: false});
send(winCapture, 'wheel', {deltaY: 40, isTrusted: false});
send(winBubble, 'wheel', {deltaY: 40, isTrusted: false});
send(winBubble, 'wheel', {deltaY: 40, ctrlKey: true, isTrusted: false});
assert.deepEqual(calls, [], '合成按键不报取证、合成滚轮不转交');
send(winBubble, 'wheel', {deltaY: 40, isTrusted: true});
assert.deepEqual(calls, [['$kSrsWheelHandler', 40]], '真实滚轮照常转交');
'''),
      );
    });

    test('卡面 WebView 的新窗口请求一律由宿主接下（不在卡面里加载、不开窗）', () {
      expect(srsCardCreateWindowHandled, isTrue);
    });
  });

}
