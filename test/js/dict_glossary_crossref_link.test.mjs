// BUG-767 行为测试（jsdom 真实 DOM）：MDX 词典条目里的交叉引用（類義語 等）点击后
// 面板空白。
//
// 根因：MDX 原始 HTML 的 `<a href="entry://词（読み）">词</a>` 经 innerHTML 注入到
// .glossary-content，既没挂结构化内容那套 onclick，结果 WebView 也没有导航拦截。裸点击 →
// 浏览器对结果框架发起默认导航到无法解析的 entry:// URL → 已渲染词条 DOM 全被销毁 → 白屏。
// 修复：popup.js 的文档点击委托把 glossary 内的锚点统一交给具名函数
// handleGlossaryAnchorClick——preventDefault 阻止默认导航（根因），内部交叉引用用可见词头
// textContent 作查询词转成 onLinkClick 重查。
//
// 为什么用行为测试而非源码扫描：核心不变式是「点击既阻止了默认导航、又用干净词头触发重查」，
// 只有真在 DOM 上执行 handleGlossaryAnchorClick 才能同时验到 preventDefault 与 onLinkClick 的
// 参数。锚文本取自本 bug 的真实样本（大修館 四字熟語辞典 T4jiJuk.mdx）：
//   <a href="entry://一栄一辱（いちえい-いちじょく）">一栄一辱</a><span>…furigana…</span>
// href 带读音噪声、振假名是锚外兄弟 span，故查询词必须来自 textContent（干净词头）而非 href。
import { test } from "node:test";
import assert from "node:assert/strict";
import { JSDOM } from "jsdom";
import { readFileSync } from "node:fs";

// test/js/ → 仓库根 → fushi/assets/popup/popup.js（当前分支真值）。
const POPUP_URL = new URL(
  "../../fushi/assets/popup/popup.js",
  import.meta.url,
);
const src = readFileSync(POPUP_URL, "utf8");
// BUG-1261：sound:// 播放走真实 rewriteDictionaryMediaPath（dict-media.js，app 变体），
// 整段注入以验到最终 image:// URL 的构造，而不是桩出一个假 URL。
const DICT_MEDIA_URL = new URL(
  "../../fushi/assets/popup/dict-media.js",
  import.meta.url,
);
const dictMediaSrc = readFileSync(DICT_MEDIA_URL, "utf8");

// 提取 `function handleGlossaryAnchorClick(...) { ... }` 整段。函数体内的闭合大括号都带缩进
// （`    }` / `    });`），唯一顶格的 `\n}` 是函数收尾，非贪婪匹配到它即止。
function extract(name) {
  const re = new RegExp(
    "function " + name + "\\s*\\([^)]*\\)\\s*\\{[\\s\\S]*?\\n\\}",
  );
  const m = src.match(re);
  assert.ok(m, `未能从 popup.js 提取 ${name}`);
  return m[0];
}

const handlerSrc = extract("handleGlossaryAnchorClick");
// 弹窗 realm 的桥调用都经 popup.js 的能力闸门 __fushiPopupBridge（handler 的真实依赖）：
// 测试页不设 __fushiBridgeCaps，闸门按旧宿主放行，原样转给桩出的 flutter_inappwebview。
const gateStart = src.indexOf("function fushiHasBridge(");
const gateEnd = src.indexOf("window.__fushiReportJsError = function(");
assert.ok(gateStart >= 0 && gateEnd > gateStart, "未能从 popup.js 提取能力闸门");
const gateSrc = src.slice(gateStart, gateEnd);
// BUG-2456：查询词改经 linkVisibleBaseText 取基字（剥 rt/rp/.ruby-rt/.ruby-reserve），
// 与 handler 一起注入——它是 handler 的真实依赖，不桩。
const baseTextSrc = extract("linkVisibleBaseText");
// BUG-5522：页内跳转判定（#id / entry://#id）与滚动同为 handler 的真实依赖，一起注入。
const fragmentSrc = extract("dictFragmentOf");
const scrollSrc = extract("scrollPopupToElementOffset");
// BUG-6136：entry://<键> / bword://<键> 的解析，handler 的真实依赖。
const entryTargetSrc = extract("dictEntryLinkTarget");
// 词典翻阅（spec docs/specs/2026-12-10-mdx-browse-mode.md §6.2）：整条阅读状态决定链接交
// onEntryLink（原始 href）还是 onLinkClick，页内跳转在竖排时横向定位——同为 handler 的真实依赖。
const articleStateSrc = extract("__fushiArticleState");
const articleRevealSrc = extract("__fushiArticleRevealElement");
// 交给宿主的链接框（排向 / zoom 换算，BUG-6797）：同为 handler 的真实依赖。
const linkRectSrc = `${extract("__fushiClientRect")}\n${extract("__fushiLinkRect")}`;

/**
 * 在 jsdom 页面里注入真实 handleGlossaryAnchorClick + 真实 dict-media.js + 桩，
 * 点击首个 <a>，回收结果。
 * 返回 { prevented, linkCalls, externalCalls, playCalls }。
 */
function clickAnchor(anchorHtml, { article = null } = {}) {
  const dom = new JSDOM(
    `<!DOCTYPE html><body><div class="glossary-content">${anchorHtml}</div></body>`,
    { runScripts: "outside-only" },
  );
  const win = dom.window;
  const results = {
    prevented: false,
    linkCalls: [],
    entryLinkCalls: [],
    externalCalls: [],
    playCalls: [],
  };
  win.__scrolled = [];
  // 桩：记录被调情况。
  win.openExternalLink = (url) => results.externalCalls.push(url);
  win.playWordAudio = (url) => {
    results.playCalls.push(url);
    return Promise.resolve(true);
  };
  win.flutter_inappwebview = {
    callHandler: (name, ...args) => {
      if (name === "onLinkClick") results.linkCalls.push(args);
      if (name === "onEntryLink") results.entryLinkCalls.push(args);
    },
  };
  win.__fushiArticle = article;
  // 把真实函数装进这个 window 作用域（它引用 openExternalLink /
  // rewriteDictionaryMediaPath / playWordAudio / window.flutter_inappwebview 这些全局）。
  win.eval(`${gateSrc}\n${dictMediaSrc}\n${baseTextSrc}\n${fragmentSrc}\n${scrollSrc}\n${entryTargetSrc}\n${articleStateSrc}\n${articleRevealSrc}\n${linkRectSrc}\n${handlerSrc}\nwindow.__handleGlossaryAnchorClick = handleGlossaryAnchorClick;`);
  results.scrolled = [];
  // jsdom 不做布局：记下滚到了哪个元素，证明走的是页内跳转。
  win.eval(`scrollPopupToElementOffset = function (el) { window.__scrolled.push(el.id || el.getAttribute('name')); };`);

  const anchor = win.document.querySelector("a[href]");
  assert.ok(anchor, "测试 fixture 缺少 <a href>");
  const fakeEvent = {
    preventDefault: () => {
      results.prevented = true;
    },
  };
  win.__handleGlossaryAnchorClick(fakeEvent, anchor);
  results.scrolled = win.__scrolled.slice();
  return results;
}

test("BUG-767 类义语交叉引用：阻止默认导航 + 按 entry:// 的键触发 onLinkClick 重查", () => {
  // 真实样本（T4jiJuk.mdx）：振假名在锚外兄弟 span。
  const r = clickAnchor(
    `<a href="entry://一栄一辱（いちえい-いちじょく）">一栄一辱</a>` +
      `<span style="font-size:50%;">いちえい<br/>いちじょく</span>`,
  );
  // 根因守卫：必须 preventDefault，否则结果框架被导走→白屏。
  assert.equal(r.prevented, true, "未 preventDefault——默认导航会把结果框架导走导致白屏");
  // BUG-6136（用户拍板）：entry://<键> 指名的是记录的键，按键回查（MDict / GoldenDict 语义）。
  assert.equal(r.linkCalls.length, 1, "应触发且仅触发一次 onLinkClick 重查");
  assert.equal(r.linkCalls[0][0], "一栄一辱（いちえい-いちじょく）", "查询词应为 entry:// 里的键");
  assert.equal(r.externalCalls.length, 0, "内部引用不应当作外链打开");
});

// BUG-6136：MDX 链接指名的是键，不是可见文字。物書堂转换版检索结果 / 语义索引的真实形态：
// 可见文字是词头（run / 菖蒲），键是 `run (40872)` / `あやめ【菖蒲】`。按可见文字回查会落回
// 同名占位壳，点了等于没点。
test("BUG-6136 entry://<键>：按解码后的键回查，不按可见文字", () => {
  const r = clickAnchor(
    `<div data-dictionary="G6"><a href="entry://run%20%2840872%29">run</a></div>`,
  );
  assert.equal(r.prevented, true);
  assert.deepEqual(r.linkCalls.map((c) => c[0]), ["run (40872)"]);
});

test("BUG-6136 bword://<键>（GoldenDict 惯例）同样按键回查", () => {
  const r = clickAnchor(
    `<a href="bword://${encodeURIComponent("あやめ【菖蒲】")}">菖蒲</a>`,
  );
  assert.deepEqual(r.linkCalls.map((c) => c[0]), ["あやめ【菖蒲】"]);
});

test("BUG-6136 entry://<键>#<锚>：锚在被点的这块释义里 → 页内跳转，不回查", () => {
  const r = clickAnchor(
    `<div data-dictionary="G6"><span id="mk113-40872-D003">走る</span>` +
      `<a href="entry://run%20%2840872%29#mk113-40872-D003">Ⅰ 走る</a></div>`,
  );
  assert.equal(r.prevented, true);
  assert.deepEqual(r.scrolled, ["mk113-40872-D003"]);
  assert.equal(r.linkCalls.length, 0, "页内跳转不应回查");
});

test("BUG-6136 entry://<键>#<锚>：锚不在本块 → 按键回查", () => {
  const r = clickAnchor(
    `<div data-dictionary="G6"><a href="entry://run%20%2840872%29#mk113-40872-D003">run</a></div>` +
      `<div data-dictionary="other"><span id="mk113-40872-D003"></span></div>`,
  );
  assert.deepEqual(r.scrolled, []);
  assert.deepEqual(r.linkCalls.map((c) => c[0]), ["run (40872)"]);
});

test("BUG-2456 带振假名的交叉引用：查询词只取基字，不混入 rt 读音", () => {
  // 真实形态（明鏡国語辞典 第三版 逆引き 列出的惯用句）：锚内每个汉字都带 <ruby>/<rt>。
  // 裸 textContent = 「足あしが棒ぼうになる」→ Dart 前缀扫描只能命中首字「足」→ 汉字卡，
  // 用户症状「惯用句开头是汉字就进不去、被重定向到那个汉字」。
  const r = clickAnchor(
    `<a href="足が棒になる_1">` +
      `<ruby>足<rt>あし</rt></ruby>が<ruby>棒<rt>ぼう</rt></ruby>になる</a>`,
  );
  assert.equal(r.prevented, true);
  assert.equal(r.linkCalls.length, 1);
  assert.equal(r.linkCalls[0][0], "足が棒になる", "查询词必须剥掉 <rt> 振假名");
});

test("BUG-2456 postProcessRuby 之后的 DOM：.ruby-reserve 孪生体与 .ruby-rt 一并剥掉", () => {
  // 点击发生在 postProcessRuby 已跑过的 DOM 上：每个基字被包成 .ruby-unit，rt 挪进
  // .ruby-rt，另克隆一份读音 .ruby-reserve 插在基字**前面**。裸 textContent 此时是
  // 「あし足あしが…」——连首字都不是汉字了，前缀扫描落到「あし」。
  const r = clickAnchor(
    `<a href="足が棒になる_1">` +
      `<ruby><span class="ruby-unit"><span class="ruby-reserve" aria-hidden="true">あし</span>足` +
      `<span class="ruby-rt"><rt>あし</rt></span></span></ruby>が` +
      `<ruby><span class="ruby-unit"><span class="ruby-reserve" aria-hidden="true">ぼう</span>棒` +
      `<span class="ruby-rt"><rt>ぼう</rt></span></span></ruby>になる</a>`,
  );
  assert.equal(r.linkCalls.length, 1);
  assert.equal(r.linkCalls[0][0], "足が棒になる", "reserve 孪生体与 .ruby-rt 都不是查询词的一部分");
});

test("BUG-2456 <rp> 括号回退与内部空白：不进查询词，词间空格折叠为单个", () => {
  const r = clickAnchor(
    `<a href="x_1"><ruby>漢<rp>(</rp><rt>かん</rt><rp>)</rp></ruby>字\n  <span>  熟語 </span></a>`,
  );
  assert.equal(r.linkCalls.length, 1);
  assert.equal(r.linkCalls[0][0], "漢字 熟語");
});

test("BUG-767 外链：交给 openExternalLink，不误当查词", () => {
  const r = clickAnchor(`<a href="https://example.com/x">出典</a>`);
  assert.equal(r.prevented, true);
  assert.equal(r.externalCalls.length, 1);
  assert.equal(r.externalCalls[0], "https://example.com/x");
  assert.equal(r.linkCalls.length, 0, "外链不应触发 onLinkClick");
});

test("BUG-1261 发音媒体节点 sound://：阻止导航、不查词，经词典媒体通道播放", () => {
  // 真实形态（OALD）：发音锚点在 data-dictionary 词典容器内（popup.js 渲染 MDX
  // 释义时必设，见 dictWrapper.setAttribute('data-dictionary', ...)）。
  const r = clickAnchor(
    `<div data-dictionary="OALD"><a href="sound://uk/apple.mp3">🔊</a></div>`,
  );
  assert.equal(r.prevented, true, "sound:// 也必须阻止默认导航");
  assert.equal(r.linkCalls.length, 0, "发音节点不是查词目标");
  assert.equal(r.externalCalls.length, 0);
  // 播放守卫：剥掉 sound:// 前缀 → rewriteDictionaryMediaPath → app 内 image://
  // 词典媒体 scheme（与 <img>/gaiji 同一字节通道，四个宿主表面均已注册）。
  assert.equal(r.playCalls.length, 1, "sound:// 点击必须触发一次播放");
  assert.equal(
    r.playCalls[0],
    "image://?dictionary=OALD&path=uk%2Fapple.mp3",
    "播放 URL 应是 image:// 词典媒体 scheme + 编码后的资源路径",
  );
});

test("BUG-1261 sound:// 缺 data-dictionary 容器：只阻止导航，不播放不崩", () => {
  const r = clickAnchor(`<a href="sound://word.mp3">🔊</a>`);
  assert.equal(r.prevented, true);
  assert.equal(r.playCalls.length, 0, "无词典归属时不该盲播");
  assert.equal(r.linkCalls.length, 0);
  assert.equal(r.externalCalls.length, 0);
});

test("BUG-767 空词头（href='#'）：阻止导航，不发空查询", () => {
  const r = clickAnchor(`<a href="#"> </a>`);
  assert.equal(r.prevented, true);
  assert.equal(r.linkCalls.length, 0, "空词头不应触发 onLinkClick");
});

test("词典翻阅整条阅读：交叉引用交原始 href 给 onEntryLink，不走 onLinkClick", () => {
  const r = clickAnchor(
    `<div data-dictionary="大辞林"><a href="entry://きく【菊】#mk1">きく</a></div>`,
    { article: { dictionary: "大辞林", vertical: false, scale: 1 } },
  );
  assert.equal(r.prevented, true);
  assert.equal(r.linkCalls.length, 0, "整条阅读里不按可见文字重查");
  assert.equal(r.entryLinkCalls.length, 1, "应交一次 onEntryLink");
  assert.equal(r.entryLinkCalls[0][0], "entry://きく【菊】#mk1", "交原始 href（含锚点）");
  assert.equal(r.entryLinkCalls[0][1], "きく", "可见文字作退路");
  assert.equal(r.entryLinkCalls[0][2].vertical, false, "链接框带上排向");
});

test("词典翻阅横排整条阅读：页内 #id 仍在本块里纵向跳转，不交宿主", () => {
  const r = clickAnchor(
    `<div data-dictionary="大辞林"><a href="#sec2">二</a><p id="sec2">二</p></div>`,
    { article: { dictionary: "大辞林", vertical: false, scale: 1 } },
  );
  assert.equal(r.prevented, true);
  assert.equal(r.entryLinkCalls.length, 0);
  assert.equal(r.linkCalls.length, 0);
});
