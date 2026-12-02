// 阅读器引擎三种 view mode 的宿主契约（G2）：在真 DOM（jsdom）里按生产同构的装配
// 各装一次，断言 core 的契约表齐全、boot 走完、初次恢复回执到达 Dart。
//
// 以前三种 shell 之间只有「隐式接口」，缺方法由调用方 typeof 兜底成静默 no-op
// （BUG-2261 / 2576 / 1688 / 1743 / 2468 都是「某个 shell 没跟上」），守卫是对 Dart
// 字符串做 contains。现在 core 在 boot 前对 R.INTERFACE 逐项核对（三种 mode 同一张表，
// 只在某个 mode 有意义的能力其它 mode 显式给「不适用」），这里对三种 mode 各执行一次；
// 再扫描引擎与 Dart 源码，不许再出现对 fushiReader 方法的 typeof / 真值探测，手势层
// （install.js）也不许再读 C.viewMode。
import { test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  DART_FIXTURE,
  ENGINE_DIR,
  MODES,
  ENGINE_CONSTANTS,
  installEngine,
  readEngineFile,
  readManifest,
  referencedEngineConstants,
} from "./reader_engine_harness.mjs";

for (const mode of MODES) {
  test(`${mode}: installs, satisfies the host contract and reports the initial restore`, async () => {
    const { window, calls, errors } = await installEngine(mode);
    assert.deepEqual(errors, []);
    const R = window.__fushiReaderCore;
    assert.ok(R, "core installed");
    assert.deepEqual([...R.missingInterface(window.fushiReader, mode)], []);
    assert.ok(R.INTERFACE.length > 60);
    assert.equal(R.MODE_INTERFACE, undefined, "one contract for every mode");
    const restore = calls.find((c) => c[0] === "onRestoreComplete" || c[0] === "onRestoreFailed");
    assert.ok(restore, `no restore receipt: ${JSON.stringify(calls)}`);
    assert.equal(restore[0], "onRestoreComplete", JSON.stringify(restore));
  });
}

test("a mode that misses a contract method fails loudly before boot", async () => {
  // 一个只给出部分方法的 mode：core 必须抛错并经 onRestoreFailed 回报，而不是静默 boot。
  const broken = `
    window.__fushiShells.paginated = function(C) {
      var R = window.__fushiReaderCore;
      window.fushiReader = {
        initialize: function() {},
        notifyRestoreFailed: function() {},
      };
      R.bootInitializeOnLoad(C);
    };`;
  const { window, calls, errors, result } = await installEngine("paginated", { modeFiles: [broken] });
  // 注入批接住了 boot 段的异常：求值本身不抛，boot 段记失败并经统一 handler 回报 Dart。
  assert.deepEqual(errors, []);
  assert.deepEqual(result, { bridge: true, engine: true, boot: false });
  const reported = calls.find((c) => c[0] === "onInjectionSegmentFailed");
  assert.ok(reported, JSON.stringify(calls));
  assert.equal(reported[1], "boot");
  assert.match(reported[2], /mode "paginated" is missing: .*updatePageSize/);
  const failed = calls.find((c) => c[0] === "onRestoreFailed");
  assert.ok(failed, JSON.stringify(calls));
  assert.match(failed[1], /is missing/);
  assert.equal(window.fushiReader.didInitialize, undefined);
});

// 手势层与 caret 只问 mode 的策略方法；每种 mode 的回答在这里写死，改了就得改这张表。
const STRATEGY = {
  paginated: {
    swipeTurnsPage: true,
    touchDrivesPointerPan: false,
    viewportScrollsNatively: false,
    blankTapAdvances: false,
    caretPagesAtEdge: true,
    documentIsScreenClone: false,
  },
  continuous: {
    swipeTurnsPage: false,
    touchDrivesPointerPan: true,
    viewportScrollsNatively: true,
    blankTapAdvances: false,
    caretPagesAtEdge: false,
    documentIsScreenClone: false,
  },
  vn: {
    swipeTurnsPage: true,
    touchDrivesPointerPan: false,
    viewportScrollsNatively: false,
    blankTapAdvances: true,
    caretPagesAtEdge: false,
    // 一屏克隆在初次恢复渲染出屏后才成立（rangeMap 建好）。
    documentIsScreenClone: true,
  },
};

for (const mode of MODES) {
  test(`${mode}: input strategy and not-applicable answers are explicit`, async () => {
    const { window } = await installEngine(mode, {
      config: { vnClickAdvance: true, pageTurnAnimation: "curl", pageTurnFollowDrag: true },
    });
    const r = window.fushiReader;
    for (const [name, expected] of Object.entries(STRATEGY[mode])) {
      assert.equal(r[name](), expected, `${mode}.${name}()`);
    }
    // 卷页跟手只在分页成立（这里开了卷页 + 跟手，jsdom 不是墨水屏）。
    assert.equal(r.curlFollowDragEnabled(), mode === "paginated");
    if (mode !== "paginated") {
      assert.equal(r.pageInfo(), null);
      assert.equal(r.pageTurnBusy(), false);
      assert.equal(r.curlPreview("forward"), "limit");
      assert.equal(r.followDragEnabled(), false);
      assert.equal(r.audioCuePageSplit("k"), null);
      assert.equal(r.heldReadingAnchorCharOffset(), -1);
    }
    if (mode !== "continuous") {
      assert.equal(r.beginUiScaleReanchor(), -1);
      assert.equal(r.beginRestoreReanchor(), -1);
      assert.equal(r.commitUiScaleReanchor(), false);
      assert.equal(r.claimBoundaryTurn("forward"), false);
    }
    if (mode !== "vn") {
      assert.equal(r.highlightSelectorCue("#x", true, false, false), false);
      assert.equal(r.sourceTextPosition(window.document.body, 0), null);
      assert.equal(r.sourceTextOffsetForNode(window.document.body), undefined);
    } else {
      assert.equal(r.revealNode(window.document.body), false);
      assert.equal(r.reapplyImageLateAnchor(), false);
    }
    assert.ok(r.chapterCharTotal() >= 0);
  });

  test(`${mode}: a horizontal touch swipe turns the page only where swipeTurnsPage`, async () => {
    const { window, calls } = await installEngine(mode);
    const touch = (type, x, y) => {
      const ev = new window.Event(type, { bubbles: true, cancelable: true });
      ev.touches = type === "touchend" ? [] : [{ clientX: x, clientY: y }];
      ev.changedTouches = [{ clientX: x, clientY: y }];
      window.document.body.dispatchEvent(ev);
    };
    const before = calls.length;
    touch("touchstart", 300, 300);
    touch("touchend", 100, 304);
    const swipes = calls.slice(before).filter((c) => c[0] === "onSwipe");
    if (STRATEGY[mode].swipeTurnsPage) {
      assert.deepEqual(swipes.map((c) => c.slice(0, -1)), [["onSwipe", "left"]]);
    } else {
      assert.deepEqual(swipes, []);
    }
  });
}

test("text semantics are core's single copy: ヽ ヾ ゟ ヿ match in every mode", async () => {
  const sample = "こゝろヽヾゟヿ、テスト。";
  const results = [];
  for (const mode of MODES) {
    const { window } = await installEngine(mode);
    const r = window.fushiReader;
    results.push(r.normalizeText ? r.normalizeText(sample) : window.__fushiReaderCore.textSemantics.normalizeText(sample));
    for (const ch of ["ヽ", "ヾ", "ゟ", "ヿ"]) {
      assert.equal(r.isMatchableChar(ch), true, `${mode}: ${ch}`);
    }
    assert.equal(r.isMatchableChar("、"), false);
  }
  assert.deepEqual(results, results.map(() => "こゝろヽヾゟヿテスト"));
  assert.ok(!readEngineFile("mode_vn").includes("readerRegex"), "VN keeps no regex copy");
});

// 章节坐标映射表对账（G4）：引擎里每条自建的正文遍历建好时都把自己的总数报进
// R.reconcileTextMap——install 在任何 mode 改动 DOM 之前按 core 的文本节点序列
// （R.bodyTextWalker，跳过 ruby 注释与 script / style，判据 selection.js isNonBodyText；分页 / 连续的坐标都出自
// 它）数一遍（traversal 'document'），VN 的 contentStream 建好时按它自己的
// walkTextNodes / isIgnoredNode（同样委托 isNonBodyText）再数一遍（'vn-source'）；与 Dart 下发的 C.textMap 不一致就发
// onTextMapMismatch。期望总数来自跨语言共享夹具 fixtures/chapter_text_map_cases.json：由
// Rust 映射表算出（Dart 的 chapter_text_map_test 钉住夹具与映射表逐字一致，Rust 测试钉住
// 映射表与有声书匹配器的章节纯文本同口径）。这里三种 mode 各装一遍，除了「不发失步」，
// 还直接断言 mode 自己回答的总数等于夹具值——JS 与 Rust 任一侧、任一条 mode 自建遍历改了
// 「哪些文本算正文」或计数规则，这里就红。
const TEXT_MAP_CASES = JSON.parse(
  readFileSync(new URL("fixtures/chapter_text_map_cases.json", import.meta.url), "utf8"),
).cases;
// 每种 mode 的坐标出自哪几条遍历（对账事件的 traversal，按发出顺序）。
const TEXT_MAP_TRAVERSALS = {
  paginated: ["document"],
  continuous: ["document"],
  vn: ["document", "vn-source"],
};

/** mode 自己回答的章级总数：学习单位走契约 chapterCharTotal；VN 另有 contentStream 的可匹配总数。 */
async function modeTextMapTotals(mode, window) {
  const r = window.fushiReader;
  if (mode === "vn") {
    await r.ensureReady();
    return { studyUnits: r.chapterCharTotal(), matchableLength: r.contentStream.totalMatchable };
  }
  return { studyUnits: r.chapterCharTotal() };
}

for (const mode of MODES) {
  test(`${mode}: every text traversal reconciles the shared chapter text map fixture`, async () => {
    assert.ok(TEXT_MAP_CASES.length >= 8);
    for (const c of TEXT_MAP_CASES) {
      const ok = await installEngine(mode, {
        body: c.body,
        config: { textMap: { studyUnits: c.studyUnits, matchableLength: c.matchableLength } },
      });
      assert.deepEqual(ok.errors, [], c.name);
      const totals = await modeTextMapTotals(mode, ok.window);
      assert.equal(totals.studyUnits, c.studyUnits, `${mode} ${c.name}: chapterCharTotal`);
      if (totals.matchableLength !== undefined) {
        assert.equal(totals.matchableLength, c.matchableLength, `${mode} ${c.name}: matchable total`);
      }
      assert.deepEqual(ok.calls.filter((call) => call[0] === "onTextMapMismatch"), [], c.name);
    }

    const sample = TEXT_MAP_CASES[0];
    const off = await installEngine(mode, {
      body: sample.body,
      config: { textMap: { studyUnits: sample.studyUnits + 1, matchableLength: sample.matchableLength - 1 } },
    });
    await modeTextMapTotals(mode, off.window);
    const mismatch = off.calls.filter((c) => c[0] === "onTextMapMismatch");
    assert.deepEqual(mismatch.map((c) => c[5]), TEXT_MAP_TRAVERSALS[mode], JSON.stringify(off.calls));
    for (const m of mismatch) {
      assert.deepEqual(m.slice(1, 5), [
        sample.studyUnits + 1, sample.studyUnits, sample.matchableLength - 1, sample.matchableLength,
      ]);
    }

    const none = await installEngine(mode, { body: sample.body, config: { textMap: null } });
    await modeTextMapTotals(mode, none.window);
    assert.deepEqual(none.calls.filter((c) => c[0] === "onTextMapMismatch"), []);
  });
}

// 辅助守卫（对齐的保证是上面的共享夹具）：「哪些文本算正文」的选择器（ruby 注释
// rt / rp / rtc 与不渲染的 script / style）只在 selection.js 写一次，其余引擎文件一律经
// fushiSelection.isNonBodyText / isFurigana / isUnrendered，不另写 rt / rp 列表，也不另立
// script / style 的忽略选择器或标签集合（VN 曾自带 ignoredTags = ['script', 'style']，与
// 映射表、分页 / 连续成了两套判据，见 BUG-5742）。
test("the non-body text rule is written once in JS (selection.js)", () => {
  const ownRule = new RegExp([
    /['"]rt\s*,\s*rp\b/.source,
    /['"]rt['"]\s*,\s*['"]rp['"]/.source,
    /===\s*['"]rp['"]/.source,
    /['"]script\s*,\s*style\b/.source,
    /['"]style\s*,\s*script\b/.source,
    /['"]script['"]\s*,\s*['"]style['"]/.source,
    /['"]style['"]\s*,\s*['"]script['"]/.source,
  ].join("|"));
  const files = readdirSync(ENGINE_DIR).filter((f) => f.endsWith(".js")).map((f) => f.slice(0, -3));
  const writers = files.filter((name) => ownRule.test(readEngineFile(name)));
  assert.ok(readManifest().modules.includes("selection"));
  assert.deepEqual(writers, ["selection"]);
  const selection = readEngineFile("selection");
  assert.ok(selection.includes("rubyAnnotationSelector: 'rt, rp, rtc',"));
  const unrendered = "script, style, noscript, template, title, noembed, noframes, datalist";
  assert.ok(selection.includes(`unrenderedSelector: '${unrendered}',`));
  assert.ok(selection.includes(`nonBodyTextSelector: 'rt, rp, rtc, ${unrendered}',`));
  for (const [path, source] of readerBodyDartSources()) {
    assert.ok(!ownRule.test(source), `${path} writes its own non-body tag list`);
  }
});

// 注入阅读器正文文档的脚本不止引擎文件：Dart 里还内嵌着不少（有声书句子标注、收藏高亮桥、
// 阅读页 evaluateJavascript 的片段……）。fushi/lib 下每个去掉注释后仍有 DOM 访问特征
// （DOM_SCRIPT_MARKER：TreeWalker、closest / querySelector(All) / getElementsBy*、nodeName /
// tagName / localName、document.body / documentElement、window.fushiSelection / fushiReader）
// 的 Dart 文件都要按**注入目标文档**在这里登记，不按「是否含 walker」登记：注入阅读器
// 正文文档的进 READER_BODY_DART（与引擎文件同受下面的约束：非正文判据、TreeWalker 过滤、
// ruby 不自判），注入别的文档的写明是哪个文档（同时注入正文与别的文档的算正文），特征来自
// Dart 代码本身（package:html 的 Dart DOM、同名 Dart 字段）而不注入任何 WebView 的进
// NOT_INJECTED_DART 并写明理由。
// 新文件没登记就红，免得又冒出一段绕开唯一判据的正文脚本（`__fushiAnnotate` 曾按 nodeName
// 自判 ruby、不跳过 style，把 <style> 的文字包进 span 让整张样式表失效）。特征必须覆盖最常用的
// DOM 查询写法：只认 walker / closest / nodeName 时，正文脚本写 `querySelectorAll('rt')` 就能
// 不登记、从而不受 ruby 约束（复审变异实测过）。
const FUSHI_LIB = fileURLToPath(new URL("../../fushi/lib/", import.meta.url));
const READER_BODY_DART = [
  "src/media/audiobook/audiobook_bridge.dart",
  "src/media/audiobook/highlight_bridge.dart",
  // 键盘 / 鼠标桥：经 reader_engine_bundle 与 navigation.part 注入正文，也注入漫画页、词典弹窗、
  // 复习卡面、内置浏览器等（同时注入正文与别的文档的算正文）。
  "src/focus/webview_key_bridge.dart",
  "src/pages/implementations/reader_fushi/audiobook.part.dart",
  "src/pages/implementations/reader_fushi/caret.part.dart",
  "src/pages/implementations/reader_fushi/chrome.part.dart",
  "src/pages/implementations/reader_fushi/jump_history.part.dart",
  "src/pages/implementations/reader_fushi/navigation.part.dart",
  "src/pages/implementations/reader_fushi/page_curl.part.dart",
  "src/pages/implementations/reader_fushi/seamless.part.dart",
  "src/pages/implementations/reader_fushi/webview.part.dart",
  "src/pages/implementations/reader_fushi_page.dart",
  "src/reader/reader_caret_scripts.dart",
  "src/reader/reader_controller_word_step_scripts.dart",
  "src/reader/reader_located_range_script.dart",
  "src/reader/reader_pagination_scripts.dart",
  "src/reader/reader_selection_scripts.dart",
];
const OTHER_DOCUMENT_DART = {
  "src/media/audiobook/lyrics_mode_html.dart": "歌词模式自己生成的歌词文档",
  // 歌词模式的 evaluateJavascript 全部打在 _lyricsController（歌词 WebView）上。
  "src/pages/implementations/reader_fushi/lyrics.part.dart": "歌词文档",
  "src/reader/reader_lyrics_caret_scripts.dart": "歌词文档的光标",
  "src/media/audiobook/audiobook_clip_webview_render.dart": "有声书片段导出的离屏竖排渲染文档",
  "src/media/manga/manga_bubble_focus_js.dart": "漫画页（气泡聚焦）",
  "src/media/manga/manga_bubble_zoom_js.dart": "漫画页（气泡放大）",
  "src/media/manga/manga_controller_cursor_scripts.dart": "漫画页（OCR 文字框）",
  "src/media/manga/manga_overlay_html.dart": "漫画页（OCR 叠加层）",
  "src/media/manga/reader/manga_fushi_page.dart": "漫画页（OCR 框重绘 / 显隐）",
  "src/media/novel/web/web_novel_page_fetcher.dart": "网络小说源网页（无头抓取）",
  "src/mining/tyrano_dom/tyrano_dom_observer_script.dart": "TyranoScript 游戏页",
  "src/pages/implementations/dictionary_popup_webview.dart": "词典弹窗",
  "src/pages/implementations/popup_settings_injection.dart": "词典弹窗（设置注入）",
  "src/reader/popup_swipe_close_script.dart": "词典弹窗（下滑关闭）",
  "src/utils/misc/webview_scroll_notification_bridge.dart": "词典弹窗（滚动转交宿主）",
  "src/pages/implementations/dict_style_preview.dart": "词典样式预览",
  "src/pages/implementations/srs/srs_card_face.dart": "复习卡面",
  "src/pages/implementations/srs/srs_card_lookup.dart": "复习卡面（取词）",
  "src/srs/srs_card_autoplay.dart": "复习卡面（自动播放）",
  "src/srs/srs_card_defs_layout.dart": "复习卡面（释义排版）",
  "src/srs/srs_card_design_skin.dart": "复习卡面（设计皮肤）",
  "src/srs/srs_card_dict_style.dart": "复习卡面（词典样式）",
  "src/srs/srs_card_media.dart": "复习卡面（媒体）",
  "src/srs/srs_card_remote_audio.dart": "复习卡面（远程音频）",
  "src/srs/srs_card_translation_blur.dart": "复习卡面",
  "src/sync/browser_extension_test_page.dart": "浏览器扩展连通测试页",
  "src/web_adblock/web_adblock_wiring.dart": "内置浏览器网页（广告拦截）",
  "src/web_browser/features/open_in_fushi/web_page_content.dart": "内置浏览器网页",
  "src/web_browser/features/page_visibility/web_browser_page_visibility_feature.dart":
    "内置浏览器网页",
  "src/web_browser/features/play_in_fushi/play_in_fushi_feature.dart": "内置浏览器网页",
  "src/web_browser/features/play_in_fushi/web_browser_media_hold_scripts.dart": "内置浏览器网页",
  "src/web_browser/features/reader_mode/web_reader_mode_document.dart":
    "内置浏览器网页（阅读模式就地换 body）",
  "src/web_browser/features/study/web_study_script.dart": "内置浏览器网页",
  "src/web_browser/tab_view/web_browser_load_errors.dart": "内置浏览器网页（加载失败探测）",
  "src/web_browser/tab_view/web_browser_page_scripts.dart": "内置浏览器网页",
  "src/web_browser/tab_view/web_browser_page_settings.dart": "内置浏览器网页（配色探测）",
};
/** 命中 DOM 特征但特征来自 Dart 代码本身、不注入任何 WebView 的文件（写明理由）。 */
const NOT_INJECTED_DART = {
  "src/anki/anki_video_template_page.dart": "package:html 在 Dart 侧解析模板",
  "src/srs/srs_html_card.dart": "package:html 在 Dart 侧解析卡面",
  "src/srs/srs_html_card_css.dart": "package:html 的 Dart DOM 做 CSS 选择器匹配",
  "src/srs/srs_native_template.dart": "package:html 的 Dart DOM（原生卡面降级判断）",
  "src/pages/implementations/tag_management_page.dart": "Dart 字段 tagName",
};
/** 去掉注释后仍有 DOM 访问特征（登记的触发条件）：遍历、查询、节点名、文档根、阅读器全局。 */
const DOM_SCRIPT_MARKER = new RegExp(
  [
    String.raw`createTreeWalker\(`,
    String.raw`\.closest\(`,
    String.raw`\.querySelector(?:All)?\(`,
    String.raw`\.getElementsBy\w+\(`,
    String.raw`\.(?:nodeName|tagName|localName)\b`,
    String.raw`\bdocument\.(?:body|documentElement)\b`,
    String.raw`window\.fushiSelection\b`,
    String.raw`window\.fushiReader\b`,
  ].join("|"),
);
const REGISTERED_DART = [
  ...READER_BODY_DART,
  ...Object.keys(OTHER_DOCUMENT_DART),
  ...Object.keys(NOT_INJECTED_DART),
];

/** `[路径, 源码]` 里有 DOM 特征却没登记的路径。 */
function unregisteredDomScripts(entries, registered = REGISTERED_DART) {
  return entries
    .filter(([path, source]) => DOM_SCRIPT_MARKER.test(stripComments(source)) && !registered.includes(path))
    .map(([path]) => path);
}

function dartFilesUnder(dir, rel = "") {
  const out = [];
  for (const name of readdirSync(join(dir, rel))) {
    const relPath = rel ? `${rel}/${name}` : name;
    if (statSync(join(dir, relPath)).isDirectory()) out.push(...dartFilesUnder(dir, relPath));
    else if (name.endsWith(".dart")) out.push(relPath);
  }
  return out;
}

function readerBodyDartSources() {
  return READER_BODY_DART.map((path) => [path, readFileSync(join(FUSHI_LIB, path), "utf8")]);
}

/** `createTreeWalker(` 每次调用的实参原文（按括号配对截取）。 */
function treeWalkerCalls(source) {
  const calls = [];
  const head = "createTreeWalker(";
  for (let at = source.indexOf(head); at >= 0; at = source.indexOf(head, at + head.length)) {
    let depth = 0;
    let end = at + head.length - 1;
    for (; end < source.length; end++) {
      if (source[end] === "(") depth++;
      else if (source[end] === ")" && --depth === 0) break;
    }
    calls.push(source.slice(at + head.length, end));
  }
  return calls;
}

test("every Dart file with DOM-touching JS says which document it is injected into", () => {
  const entries = dartFilesUnder(FUSHI_LIB)
    .sort()
    .map((path) => [path, readFileSync(join(FUSHI_LIB, path), "utf8")]);
  assert.deepEqual(unregisteredDomScripts(entries), []);
  // 登记表不留过期项（文件删了 / 不再碰 DOM 就从表里拿掉），也不重复登记。
  const domScripts = unregisteredDomScripts(entries, []);
  assert.deepEqual(REGISTERED_DART.filter((path) => !domScripts.includes(path)), []);
  assert.equal(new Set(REGISTERED_DART).size, REGISTERED_DART.length);
});

// 守卫自身的变异用例：未登记的 Dart 文件里出现任何一种常用 DOM 访问写法都必须要求登记（登记进
// 正文表后才受 ruby / walker 约束）；只有注释里提到、或与 DOM 无关的代码不算。
test("the DOM-script registration trigger covers every common DOM access spelling", () => {
  const path = "src/pages/implementations/reader_fushi/__mutant.part.dart";
  const caught = {
    querySelectorAllRt: `const String kMutRt = "(function(){document.body.querySelectorAll('rt').forEach(function(e){e.remove();});})();";`,
    querySelector: `const String k = "el.querySelector('p')";`,
    getElementsByTagName: `const String k = "root.getElementsByTagName('rt')";`,
    tagName: `const String k = "if (n.tagName === 'P') {}";`,
    localName: `const String k = "if (n.localName === 'p') {}";`,
    documentBody: `const String k = "document.body.classList.toggle('x')";`,
    documentElement: `const String k = "document.documentElement.scrollTop";`,
    closest: `const String k = "e.target.closest('a')";`,
    nodeName: `const String k = "n.nodeName";`,
    walker: `const String k = "document.createTreeWalker(root)";`,
    fushiReader: `const String k = "window.fushiReader.ensureReady()";`,
  };
  const missed = Object.entries(caught).filter(
    ([, source]) => unregisteredDomScripts([[path, source]]).length !== 1,
  );
  assert.deepEqual(missed, []);
  const clean = {
    comment: "// document.body.querySelectorAll('rt')\nconst int a = 1;",
    blockComment: "/* el.closest('rt') */ const int a = 1;",
    unrelated: "final String name = tag.name; final int n = list.length;",
  };
  const falseHits = Object.entries(clean).filter(
    ([, source]) => unregisteredDomScripts([[path, source]]).length !== 0,
  );
  assert.deepEqual(falseHits, []);
  // 登记进正文表后，querySelectorAll('rt') 立刻落到 ruby 自判守卫上。
  assert.notEqual(ownRubyTagHit(caught.querySelectorAllRt), null);
});

// 阅读器正文文档里的 TreeWalker 一律问唯一判据：过滤器里委托 isNonBodyText（正文）或
// isUnrendered（量几何、要连振假名一起算），通常直接用 fushiSelection 的 bodyTextWalker /
// createWalker / renderedTextWalker。不带过滤的 walker 会把 rt 与 <style> 的文字当正文（VN 的
// 屏内搜索高亮曾这样把「東<rt>とう</rt>京」拼成「東とう京」）。唯一的例外是 caret.js 的回退：
// ReaderCaretScripts 也注入词典弹窗文档，那里没有 fushiSelection，需在实参里写明
// `reader-walker-exempt:` 理由（集成方拍板：这是唯一豁免）。ruby 的语义同样只经 fushiSelection
// （rubyForNode / rubiesIn / containsRuby / rubyTextOf / rubyAnnotationSelector / isFurigana），
// selection.js 以外不按标签名自判 ruby 与注释：源码里只要出现作标签名用的 ruby / rt / rp /
// rtc / rb 字面量就算自判——nodeName / tagName 比对、closest / querySelector /
// getElementsByTagName 的选择器、标签集合，以及把 'ruby' 当参数传给自写的祖先查找（VN 曾有
// closestAncestor(node, root, 'ruby')，旧守卫只认「tagName === 'ruby'」这种写法，漏了它）。
const ownRubyTagRules = [
  // 引号里恰好是一个 ruby 标签名（Dart 内嵌 JS 里引号可能带反斜杠转义）：'ruby'、"RT"、\'rt\'。
  /\\?(['"`])(?:ruby|rt|rp|rtc|rb)\\?\1/i,
  // 选择器里排在别的片段后面的 ruby 标签，组合子含后代（空白）：'a[href], ruby, rt'、'p > rt'、
  // 'p rt'、':scope rt'、'[lang] ruby'、':not(p) > rt'。前面必须已有一个选择器片段（词、`]`、
  // `)`、`*`），后面必须是选择器的延续或字面量结尾。
  /['"`][^'"`\n]*[\w\])*][,>+~\s]+(?:ruby|rt|rp|rtc|rb)(?=[\s,>+~'"`\\.:[#]|$)/im,
  // 以 ruby 标签开头的选择器：'ruby rt'、'rt, rp'、'ruby.x'。
  /['"`](?:ruby|rt|rp|rtc|rb)\s*[,>+~ .:[]/i,
  // 正则字面量里的标签名分支：/^(ruby|rt)$/i.test(n.nodeName)、/(?:rt|rp)/。
  /\/\^?\((?:\?:)?(?:ruby|rt|rp|rtc|rb)\|/i,
  // 按节点名比对，不论字面量大小写。
  /(?:nodeName|tagName|localName)\b[^;\n]{0,40}[!=]==?\s*\\?['"`](?:ruby|rt|rp|rtc|rb)\b/i,
];

/** 去掉块注释与 `//` 行注释（注释里的说明文字不算自判；`://` 不当注释）。 */
function stripComments(source) {
  return source.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|[^:\\])\/\/.*$/gm, "$1");
}

/** 源码里第一处按标签名自判 ruby 的片段，没有时 null。 */
function ownRubyTagHit(source) {
  const code = stripComments(source);
  for (const rule of ownRubyTagRules) {
    const hit = code.match(rule);
    if (hit) return hit[0];
  }
  return null;
}

// 守卫自身的变异用例：这些写法都在按标签名自判 ruby，必须被抓到；对照组是正文脚本里合法出现
// 的写法（经 fushiSelection 的 API、名字里带 ruby 的标识符、注释、无关的选择器），不得误报。
test("the own-ruby-tag guard catches every selector and comparison spelling", () => {
  const caught = {
    closestUpper: "x.closest('RUBY')",
    descendant: "root.querySelectorAll('p rt')",
    scopeDescendant: "el.querySelector(':scope rt')",
    attrDescendant: "el.closest('[lang] ruby')",
    descendantChain: "el.querySelectorAll('div ruby span')",
    notChild: "el.closest(':not(p) > rt')",
    list: "target.closest('a[href], ruby, rt, rp')",
    leading: "el.querySelectorAll('ruby rt')",
    dartEscaped: String.raw`var r = el.closest(\'ruby\');`,
    switchCase: "switch (n.localName) { case 'rt': return 1; }",
    tagArray: "['RUBY','RT'].indexOf(n.nodeName)",
    nodeNameCompare: "if (n.nodeName === 'RT') {}",
    regexAlternation: "if (/^(ruby|rt)$/i.test(n.nodeName)) return n;",
    regexNonCapturing: "if (/(?:rt|rp)/i.test(n.localName)) return n;",
    ancestorHelper: "return closestAncestor(node, this.root, 'ruby');",
    afterUrlLiteral: "var u = 'https://x'; el.closest('rt');",
  };
  const missed = Object.entries(caught).filter(([, code]) => ownRubyTagHit(code) === null);
  assert.deepEqual(missed, []);
  const clean = {
    api: "const r = window.fushiSelection.rubyForNode(node);",
    selectorConst: "el.closest(window.fushiSelection.rubyAnnotationSelector)",
    identifiers: "const rubyText = rubyTextOf(ruby); if (containsRuby(root)) {}",
    comment: "// skip <ruby> and closest('rt')\n/* querySelector('p rt') */ const a = 1;",
    otherSelector: "doc.querySelectorAll('p span.word, div > a')",
    logicalOr: "if (x || rt) return rt;",
    prose: "const label = 'Hide furigana';",
  };
  const falseHits = Object.entries(clean)
    .map(([name, code]) => [name, ownRubyTagHit(code)])
    .filter(([, hit]) => hit !== null);
  assert.deepEqual(falseHits, []);
});

test("every reader-body text walker delegates to the single non-body rule", () => {
  const sources = [
    ...readdirSync(ENGINE_DIR)
      .filter((f) => f.endsWith(".js"))
      .map((f) => [`reader_engine/${f}`, readEngineFile(f.slice(0, -3))]),
    ...readerBodyDartSources(),
  ];
  const unfiltered = [];
  const exempt = [];
  const ownRubyRule = [];
  for (const [path, source] of sources) {
    for (const args of treeWalkerCalls(source)) {
      if (/\bisNonBodyText\b|\bisUnrendered\b/.test(args)) continue;
      if (/reader-walker-exempt:\s*\S/.test(args)) exempt.push(path);
      else unfiltered.push(`${path}: createTreeWalker(${args})`);
    }
    if (path === "reader_engine/selection.js") continue;
    const hit = ownRubyTagHit(source);
    if (hit !== null) ownRubyRule.push(`${path}: ${hit}`);
  }
  assert.deepEqual(unfiltered, []);
  assert.deepEqual(exempt, ["reader_engine/caret.js"]);
  assert.deepEqual(ownRubyRule, []);
});

// 有声书本章没有 cue 时装章注入会并进 `__fushiAnnotate`（按句末标点把正文文本包进
// data-fushi-sid span）。只包正文：<style> 的文字一被包进 span，样式表就整张失效；script /
// title 的文字与 ruby 注释也不该编上句号。
test("__fushiAnnotate wraps body text only and keeps the stylesheet working", async () => {
  const annotate = `${DART_FIXTURE.audiobookAnnotate}\nwindow.__fushiAnnotate("ch1.xhtml");`;
  const { window, errors, result } = await installEngine("paginated", {
    body: "<style>p{color:red}</style><p>猫。犬。<ruby>東<rt>とう</rt></ruby>京</p>" +
      "<script>var a = 1;</script><title>題</title>",
    segments: { audiobookBridge: annotate },
  });
  assert.deepEqual(errors, []);
  assert.equal(result.audiobookBridge, true, JSON.stringify(result));
  const doc = window.document;
  const style = doc.body.querySelector("style");
  assert.equal(style.childNodes.length, 1);
  assert.equal(style.firstChild.nodeType, window.Node.TEXT_NODE);
  assert.equal(style.sheet.cssRules.length, 1);
  assert.equal(window.getComputedStyle(doc.querySelector("p")).color, "rgb(255, 0, 0)");
  const wrapped = [...doc.querySelectorAll("[data-fushi-sid]")].map((el) => el.textContent);
  assert.deepEqual(wrapped, ["猫。", "犬。", "京"]);
  assert.equal(doc.querySelector("rt").textContent, "とう");
  assert.equal(doc.querySelector("rt").children.length, 0);
  assert.equal(doc.body.querySelector("script").children.length, 0);
  assert.equal(doc.body.querySelector("title").children.length, 0);
});

// VN 屏内搜索高亮按当前屏克隆的文本拼接坐标建 Range：克隆里照常保留 rt，拼接必须与
// contentStream 同口径（跳过非正文），命中词跨在注音基字上才找得到。
test("vn: the on-screen search highlight skips ruby annotations like the content stream", async () => {
  const { window, errors } = await installEngine("vn", {
    body: "<p>今日は<ruby>東<rt>とう</rt></ruby><ruby>京<rt>きょう</rt></ruby>へ行く。</p>",
  });
  assert.deepEqual(errors, []);
  const registry = new Map();
  window.CSS = window.CSS || {};
  window.CSS.highlights = registry;
  window.Highlight = function Highlight(range) { this.range = range; };
  window.__fushiCssHighlightsSupported = true;
  const r = window.fushiReader;
  await r.ensureReady();
  r.scrollToSearchMatch("東京");
  const highlight = registry.get("fushi-search");
  assert.ok(highlight, "search highlight was built");
  const range = highlight.range;
  assert.equal(range.startContainer.textContent, "東");
  assert.equal(range.endContainer.textContent, "京");
});

test("every K.<name> the engine references has a constant", () => {
  const missing = [...referencedEngineConstants()].filter((k) => !(k in ENGINE_CONSTANTS));
  assert.deepEqual(missing, []);
});

test("manifest lists every engine file exactly once and nothing else", () => {
  const manifest = readManifest();
  const listed = [
    ...manifest.modules,
    ...Object.values(manifest.modes).flat(),
    manifest.entry,
  ];
  assert.equal(new Set(listed).size, listed.length, "duplicate entry");
  const onDisk = readdirSync(ENGINE_DIR).filter((f) => f.endsWith(".js")).map((f) => f.slice(0, -3));
  assert.deepEqual([...onDisk].sort(), [...listed].sort());
  assert.deepEqual(Object.keys(manifest.modes).sort(), [...MODES].sort());
  for (const name of listed) assert.ok(readEngineFile(name).length > 0, name);
});

test("work queued with whenInitialRestoreSettled runs once, after the restore receipt", async () => {
  // 装章那一次注入里的光标重锚经它排到初次恢复之后（以前靠两次 evaluate 之间碰巧隔开）。
  const { window, calls } = await installEngine("paginated");
  const R = window.__fushiReaderCore;
  const protocol = R.restoreProtocol({ navigationGeneration: 9 });
  const order = [];
  protocol.whenInitialRestoreSettled(() => order.push("queued"));
  assert.deepEqual(order, []);
  const before = calls.length;
  protocol.notifyRestoreComplete();
  assert.deepEqual(order, ["queued"]);
  assert.equal(calls[before][0], "onRestoreComplete");
  protocol.notifyRestoreComplete();
  assert.deepEqual(order, ["queued"], "waiters run once");
  protocol.whenInitialRestoreSettled(() => order.push("late"));
  assert.deepEqual(order, ["queued", "late"], "after the receipt it runs immediately");
});

// ── 源码守卫：不探测 fushiReader 的方法、手势层不读 view mode ──

const FUSHI = fileURLToPath(new URL("../../fushi/", import.meta.url));

function sourceFiles(dir, ext) {
  const out = [];
  for (const name of readdirSync(dir)) {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) out.push(...sourceFiles(path, ext));
    else if (name.endsWith(ext)) out.push(path);
  }
  return out;
}

/** 三种 mode 下 `window.fushiReader` 上全部方法名的并集（运行时解析，不靠手抄）。 */
async function readerMethodNames() {
  const names = new Set();
  for (const mode of MODES) {
    const { window } = await installEngine(mode);
    const r = window.fushiReader;
    for (const key of Object.getOwnPropertyNames(r)) {
      if (typeof r[key] === "function") names.add(key);
    }
  }
  return names;
}

// 指向阅读器对象的写法，探测扫描与宿主调用扫描共用这一套（isReaderRef）：
// - `window.fushiReader` / `fushiReader`；
// - 由它赋值得到的别名（`var r = window.fushiReader;`）与返回它的取值函数
//   （`function reader() { return window.fushiReader; }` → `reader()`），作用域是声明处到
//   所在块结束——宿主注入的 JS 主要这样写，只认字面 `fushiReader.x(` 就看不到 `r.x(`；
//   同一文件里别处的同名变量（core.js 里的 `r` 多是 Range）不受牵连；
// - 探测扫描另加 `this` / `r` / `reader` / `self`：mode / core 方法体与诊断脚本里不经
//   赋值拿到阅读器的惯用名。宿主调用扫描不加：引擎里 core / part_* 对自己内部对象的
//   `this.x()` / `r.x()` 不是宿主调用。
const GLOBAL_READER = String.raw`(?:window\.)?\bfushiReader\b`;
const PROBE_ONLY_READERS = new Set(["this", "r", "reader", "self"]);
const IDENT = String.raw`[A-Za-z_$][\w$]*`;
// 候选的阅读器写法：全局名，或任意标识符 / 无参调用（是不是阅读器由 isReaderRef 按位置判）。
const REF = String.raw`(?<ref>${GLOBAL_READER}|(?<![\w$.])${IDENT}(?:\s*\(\s*\))?)`;
// 成员：`.x` / `?.x` / `['x']` / `?.['x']`（Dart 字符串里引号可能带反斜杠转义）。
const MEMBER =
  String.raw`(?:(?:\?\.|\.)\s*(?<dot>\w+)|(?:\?\.)?\[\s*\\?['"](?<key>\w+)\\?['"]\s*\])`;
const memberName = (m) => m.groups.dot ?? m.groups.key;

// 别名只认「整个右值就是阅读器」（`var r = window.fushiReader;`），
// `var d = window.fushiReader && …` 之类不是别名。
const ALIAS_VAR = new RegExp(
  String.raw`(?<![\w$.])(?:(?:var|let|const)\s+)?(${IDENT})\s*=\s*${GLOBAL_READER}` +
    String.raw`(?=\s*(?:[;,)\n'"]|\|\||$))`,
  "g",
);
const ALIAS_FN = new RegExp(
  String.raw`function\s+(${IDENT})\s*\(\s*\)\s*\{\s*return\s+${GLOBAL_READER}\s*;?\s*\}`,
  "g",
);

/** 从 `from` 起到所在块的右花括号（不含），找不到就到文本末尾。 */
function enclosingBlockEnd(text, from) {
  let depth = 0;
  for (let i = from; i < text.length; i++) {
    if (text[i] === "{") depth++;
    else if (text[i] === "}" && depth-- === 0) return i;
  }
  return text.length;
}

/** `text` 里的阅读器别名：`{name, start, end}`，取值函数的 name 带 `()`。 */
export function readerAliases(text) {
  const aliases = [];
  for (const [re, suffix] of [[ALIAS_VAR, ""], [ALIAS_FN, "()"]]) {
    for (const m of text.matchAll(re)) {
      aliases.push({ name: m[1] + suffix, start: m.index, end: enclosingBlockEnd(text, m.index) });
    }
  }
  return aliases;
}

function isReaderRef(m, aliases, probe) {
  const ref = m.groups.ref.replace(/\s+/g, "");
  if (/(?:^|\.)fushiReader$/.test(ref)) return true;
  if (probe && PROBE_ONLY_READERS.has(ref)) return true;
  const at = m.indices.groups.ref[0];
  return aliases.some((a) => a.name === ref && at >= a.start && at <= a.end);
}

const PROBES = [
  // typeof r.x === 'function' / !== "function"
  new RegExp(String.raw`typeof\s+${REF}\s*${MEMBER}\s*[!=]==?\s*\\?['"]function`, "gd"),
  // r.x && … / r.x ? … : …（真值探测；排除可选链 ?. 与调用结果）
  new RegExp(String.raw`${REF}\s*${MEMBER}\s*(?:&&|\?(?![.?]))`, "gd"),
  // if (r && r.x) r.x(); / if (r.x) { … }（条件里最后一项是方法本身）
  new RegExp(String.raw`${REF}\s*${MEMBER}\s*\)\s*(?=[{\w$])`, "gd"),
  // r.x?.() / r['x']?.()：可选调用是换了写法的 typeof 兜底，缺方法时静默成 no-op
  new RegExp(String.raw`${REF}\s*${MEMBER}\s*\?\.\s*\(`, "gd"),
  // 'x' in fushiReader
  new RegExp(String.raw`\\?['"](?<key>\w+)\\?['"]\s+in\s+${REF}`, "gd"),
];
// 宿主调用：r.x( / r.x?.( / r['x'](（可选调用另由 PROBES 判红）。
const HOST_CALL = new RegExp(String.raw`${REF}\s*${MEMBER}\s*(?:\?\.)?\s*\(`, "gd");

/**
 * Dart 源码里一段注入 JS 常被拆成相邻的字符串字面量（`'…fushiReader' '.x…'`，中间
 * 常隔着换行与缩进），拼接后才是 WebView 里真正执行的文本；扫描前先把相邻字面量接
 * 起来，不然拆在字面量边界上的探测 / 调用就漏掉了。
 */
export function joinAdjacentDartLiterals(text) {
  return text.replace(/'\s+'/g, "").replace(/"\s+"/g, "");
}

/** 扫描用的源码文本：去掉整行注释；Dart 再接上相邻字符串字面量。 */
function scannableSource(file) {
  const text = readFileSync(file, "utf8")
    .split("\n")
    .filter((line) => !line.trim().startsWith("//"))
    .join("\n");
  return file.endsWith(".dart") ? joinAdjacentDartLiterals(text) : text;
}

export function findReaderProbes(text, methodNames) {
  const aliases = readerAliases(text);
  const hits = [];
  for (const re of PROBES) {
    for (const m of text.matchAll(re)) {
      if (methodNames.has(memberName(m)) && isReaderRef(m, aliases, true)) hits.push(m[0]);
    }
  }
  return hits;
}

test("no source probes fushiReader methods with typeof / truthiness", async () => {
  // 产品代码（引擎 + lib/ 里注入的 JS）：任何 mode 上的任何方法都不许探测。
  const methods = await readerMethodNames();
  // 集成测试 / 工具里的诊断脚本会读某个 mode 的内部状态（getScrollContext、renderScreen…），
  // 那是诊断不是宿主调用；但宿主契约（R.INTERFACE）的方法三种 mode 都有，同样不许探测。
  const { window } = await installEngine("paginated");
  const contract = new Set(window.__fushiReaderCore.INTERFACE);
  const scopes = [
    [methods, sourceFiles(join(FUSHI, "assets", "reader_engine"), ".js")],
    [methods, sourceFiles(join(FUSHI, "lib"), ".dart")],
    [contract, sourceFiles(join(FUSHI, "integration_test"), ".dart")],
    [contract, sourceFiles(join(FUSHI, "test_driver"), ".dart")],
    [contract, sourceFiles(join(FUSHI, "tool"), ".dart")],
  ];
  const offenders = [];
  for (const [names, files] of scopes) {
    for (const file of files) {
      const hits = findReaderProbes(scannableSource(file), names);
      if (hits.length) offenders.push(`${file.slice(FUSHI.length)}: ${hits.join(" | ")}`);
    }
  }
  assert.deepEqual(offenders, [], "contract methods are called directly; " +
    "a mode that does not apply answers explicitly (R.unpagedSemantics etc.)");
});

test("the probe scanner catches the mutations it exists for", async () => {
  const methods = await readerMethodNames();
  for (const mutation of [
    "if (typeof window.fushiReader.curlPreview === 'function') {}",
    `'(window.fushiReader&&typeof window.fushiReader.audioCuePageSplit===\\"function\\")?'`,
    "if (typeof this.reportTextLeadsScreenCues === 'function') this.reportTextLeadsScreenCues(false);",
    "var held = typeof r.heldReadingAnchorCharOffset === 'function' ? r.heldReadingAnchorCharOffset() : -1;",
    "if (r && r.noteUserScroll) r.noteUserScroll();",
    "var d = window.fushiReader.followDragEnd ? window.fushiReader.followDragEnd(1, 2) : null;",
    "return !!(window.fushiReader && ('paginationMetrics' in window.fushiReader) && 'pageInfo' in fushiReader);",
    // 可选调用 / 方括号访问 / 赋值得到的别名，同样是探测。
    "window.fushiReader.renderScreen?.(true, false);",
    "window.fushiReader['renderScreen']?.(2);",
    "if (typeof r[\"curlPreview\"] === 'function') {}",
    "var rd = window.fushiReader; if (rd.noteUserScroll) rd.noteUserScroll();",
    "function rdr() { return window.fushiReader; } rdr().followDragEnd?.(1, 2);",
  ]) {
    assert.notDeepEqual(findReaderProbes(mutation, methods), [], mutation);
  }
  // Dart 里拆在相邻字符串字面量边界上的探测：接上字面量后照样抓到。
  const split = "source:\n  'if(window.fushiReader&&typeof window.fushiReader'\n" +
    "  '.reportTextLeadsScreenCues===\"function\")'\n" +
    "  'window.fushiReader.reportTextLeadsScreenCues(true,$adopt);',";
  assert.notDeepEqual(findReaderProbes(joinAdjacentDartLiterals(split), methods), [], split);
  // 直接调用、属性读取不算探测。
  for (const fine of [
    "if (r) r.noteUserScroll();",
    "window.fushiReader ? window.fushiReader.pageInfo() : null",
    "var m = r.paginationMetrics;",
    "var rd = window.fushiReader; rd.noteUserScroll();",
  ]) {
    assert.deepEqual(findReaderProbes(fine, methods), [], fine);
  }
});

// 宿主（Dart 注入的 JS、引擎里 mode 以外的模块）对 `fushiReader` 的调用一律是契约方法：
// 只在某个 mode 上存在的方法，换到别的 mode 就是 TypeError，或者被人补一个 typeof 兜底
// 变成静默 no-op。mode 文件自己调自己（this.x）不算宿主调用。指向阅读器的写法与探测
// 扫描同一套（isReaderRef：字面量 + 块内赋值别名 + 取值函数）；可选调用 `x?.()` 在探测
// 扫描里判红，这里照样按方法名核对契约。
export function findNonContractCalls(text, contract) {
  const aliases = readerAliases(text);
  return [...text.matchAll(HOST_CALL)]
    .filter((m) => !contract.has(memberName(m)) && isReaderRef(m, aliases, false))
    .map((m) => m[0]);
}

test("hosts call only contract methods on fushiReader", async () => {
  const { window } = await installEngine("paginated");
  const contract = new Set(window.__fushiReaderCore.INTERFACE);
  const files = [
    ...sourceFiles(join(FUSHI, "assets", "reader_engine"), ".js")
      .filter((f) => !/[\\/]mode_\w+\.js$/.test(f)),
    ...sourceFiles(join(FUSHI, "lib"), ".dart"),
  ];
  const offenders = [];
  for (const file of files) {
    const hits = findNonContractCalls(scannableSource(file), contract);
    if (hits.length) offenders.push(`${file.slice(FUSHI.length)}: ${hits.join(" | ")}`);
  }
  assert.deepEqual(offenders, [], "add the method to R.INTERFACE and give every mode an answer");
  // 扫描器本身：拆在字面量边界上的非契约调用照样抓到，契约方法放行。
  assert.deepEqual(
    findNonContractCalls(joinAdjacentDartLiterals("'window.fushiReader'\n  '.vnOnlyThing(1);'"), contract),
    ["window.fushiReader.vnOnlyThing("],
  );
  // 别名、取值函数、方括号、可选调用写法下的非契约调用同样抓到。
  for (const [mutation, hit] of [
    ["var r=window.fushiReader;r.renderScreen(1);", "r.renderScreen("],
    ["var reader = window.fushiReader;\n  reader['renderScreen'](2);", "reader['renderScreen']("],
    ["window.fushiReader[\\\"renderScreen\\\"](2);", "window.fushiReader[\\\"renderScreen\\\"]("],
    ["window.fushiReader.renderScreen?.(true);", "window.fushiReader.renderScreen?.("],
    ["function reader() { return window.fushiReader; }\nreader().renderScreen(3);", "reader().renderScreen("],
  ]) {
    assert.deepEqual(findNonContractCalls(mutation, contract), [hit], mutation);
  }
  assert.deepEqual(findNonContractCalls("window.fushiReader.reportTextLeadsScreenCues(true,false);", contract), []);
  assert.deepEqual(findNonContractCalls("var r = window.fushiReader; r.reportTextLeadsScreenCues(true);", contract), []);
});

test("only core maps C.viewMode to a mode; nothing else in the engine reads it", () => {
  const readers = [];
  for (const file of sourceFiles(join(FUSHI, "assets", "reader_engine"), ".js")) {
    const text = readFileSync(file, "utf8");
    for (const line of text.split("\n")) {
      if (/\bC\.viewMode\b/.test(line) && !line.trim().startsWith("//")) {
        readers.push(`${file.slice(FUSHI.length)}: ${line.trim()}`);
      }
    }
  }
  assert.deepEqual(readers, [`${join("assets", "reader_engine", "core.js")}: return C.viewMode;`]);
});
