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
import { execFileSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { DartLibraryIndex, MAX_VARIANTS, WINDOW, dartStringExpressions, dartStringLiterals } from "./dart_string_literals.mjs";
import {
  DART_FIXTURE,
  ENGINE_DIR,
  MODES,
  ENGINE_CONSTANTS,
  engineConfig,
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

for (const mode of MODES) {
  test(`${mode}: promoted illustrations stay inside their paragraph after an HTML round trip`, async (t) => {
    const { window, dispose } = await installEngine(mode);
    t.after(dispose);
    const { document } = window;
    const p = document.createElement("p");
    p.innerHTML = '前<img src="a.png">中<svg viewBox="0 0 400 300"><image href="b.png"/></svg>後';
    document.body.appendChild(p);
    Object.defineProperties(p.querySelector("img"), {
      complete: { value: true },
      naturalWidth: { value: 400 },
    });
    if (mode === "vn") window.fushiReader.promoteBlockImages(p);
    else window.__fushiReaderCore.initImages(engineConfig(mode));
    assert.equal(p.querySelectorAll(".block-img-wrapper > .block-img").length, 2);
    const copy = new window.DOMParser().parseFromString(p.outerHTML, "text/html");
    assert.equal(copy.body.querySelectorAll("p").length, 1);
    assert.equal(copy.body.firstElementChild.textContent, "前中後");
    assert.equal(copy.querySelectorAll("p > .block-img-wrapper > .block-img").length, 2);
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

test("JS matchable whitelist + foldCodePoint + __fushiIsSkippable match Rust fold.rs over 0..0x10FFFF", async () => {
  const foldRs = readFileSync(
    new URL("../../native/fushi_compute/src/parse/fold.rs", import.meta.url),
    "utf8",
  );
  const digestMatch = foldRs.match(/const\s+FOLD_FNV1A:\s*u32\s*=\s*0x([0-9a-fA-F_]+);/);
  assert.ok(digestMatch, "FOLD_FNV1A constant must exist in fold.rs");
  const expectedDigest = Number.parseInt(digestMatch[1].replaceAll("_", ""), 16) >>> 0;

  const bridgeDart = readFileSync(
    new URL("../../fushi/lib/src/media/audiobook/audiobook_bridge.dart", import.meta.url),
    "utf8",
  );
  const skipMatch = bridgeDart.match(
    /window\.__fushiIsSkippable\s*=\s*function\(c\)\s*\{([\s\S]*?)\n\};/,
  );
  assert.ok(skipMatch, "window.__fushiIsSkippable must exist in audiobook_bridge.dart");
  const isSkippable = new Function("c", skipMatch[1]);

  const { window } = await installEngine("paginated");
  const T = window.__fushiReaderCore.textSemantics;
  const reloc = window.fushiSentenceAudioRelocation;

  let hash = 0x811c9dc5;
  const mixI32 = (v) => {
    const u = v >>> 0;
    for (let k = 0; k < 4; k++) {
      hash ^= (u >>> (8 * k)) & 0xff;
      hash = Math.imul(hash, 0x01000193) >>> 0;
    }
  };

  for (let cp = 0; cp < 0x110000; cp++) {
    const isSurrogate = cp >= 0xd800 && cp <= 0xdfff;
    const ch = isSurrogate ? String.fromCharCode(cp) : String.fromCodePoint(cp);
    const keep = T.isMatchableChar(ch);
    assert.equal(
      !isSkippable(cp),
      keep,
      `__fushiIsSkippable disagrees with core.js readerRegex at U+${cp.toString(16).toUpperCase()}`,
    );
    assert.equal(
      T.normalizeText(ch).length > 0,
      keep,
      `readerRegexNegated disagrees with readerRegex at U+${cp.toString(16).toUpperCase()}`,
    );
    mixI32(keep ? reloc.foldCodePoint(cp) : -1);
  }
  assert.equal(
    hash.toString(16).padStart(8, "0"),
    expectedDigest.toString(16).padStart(8, "0"),
    "JS fold digest over 0..0x10FFFF must match Rust FOLD_FNV1A",
  );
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
/** 自写的非正文标签表（ruby 注释 / 不渲染元素），只许出现在 selection.js。 */
const OWN_NON_BODY_RULE = new RegExp([
  /['"]rt\s*,\s*rp\b/.source,
  /['"]rt['"]\s*,\s*['"]rp['"]/.source,
  /===\s*['"]rp['"]/.source,
  /['"]script\s*,\s*style\b/.source,
  /['"]style\s*,\s*script\b/.source,
  /['"]script['"]\s*,\s*['"]style['"]/.source,
  /['"]style['"]\s*,\s*['"]script['"]/.source,
].join("|"));

test("the non-body text rule is written once in JS (selection.js)", () => {
  const files = readdirSync(ENGINE_DIR).filter((f) => f.endsWith(".js")).map((f) => f.slice(0, -3));
  const writers = files.filter((name) => OWN_NON_BODY_RULE.test(readEngineFile(name)));
  assert.ok(readManifest().modules.includes("selection"));
  assert.deepEqual(writers, ["selection"]);
  const selection = readEngineFile("selection");
  assert.ok(selection.includes("rubyAnnotationSelector: 'rt, rp, rtc',"));
  const unrendered = "script, style, noscript, template, title, noembed, noframes, datalist";
  assert.ok(selection.includes(`unrenderedSelector: '${unrendered}',`));
  assert.ok(selection.includes(`nonBodyTextSelector: 'rt, rp, rtc, ${unrendered}',`));
  // 正文 Dart 脚本同受此约束，见下面的 readerBodyViolations。
});

// 注入阅读器正文文档的脚本不止引擎文件：Dart 里还内嵌着不少（有声书句子标注、收藏高亮桥、
// 阅读页 evaluateJavascript 的片段……）。它们与引擎文件同受下面的约束（非正文判据只写一次、
// TreeWalker 委托唯一判据、ruby 不自判），判据作用在**字符串表达式折叠后的值**上（见
// dart_string_literals.mjs：注入 WebView 的就是这段文本），不在 Dart 源码里找特征。
//
// 默认拒绝：fushi/lib 下每个 Dart 文件都查，只有写明「只注入别的文档」的文件豁免
// （OTHER_DOCUMENT_DART，同时注入正文与别的文档的算正文、不能豁免）。旧做法先用一张
// DOM 访问写法特征表（walker / closest / querySelector / tagName …）挑出「要登记」的文件、
// 只查登记进正文表的那些——特征表没收的写法就整份漏查：复审变异 `n.matches('rt, rp')`
// （配 getSelection / parentElement）不命中任何特征、不必登记，ruby 自判照样过了守卫；而在
// 整份 Dart 源码上找特征又把 package:html 的 Dart DOM、同名 Dart 字段当成 JS。
const FUSHI_LIB = fileURLToPath(new URL("../../fushi/lib/", import.meta.url));
/** 只注入阅读器正文以外文档、需要自己处理 ruby / 文本遍历的 Dart 文件（写明是哪个文档）。 */
const OTHER_DOCUMENT_DART = {
  "src/media/audiobook/lyrics_mode_html.dart": "歌词模式自己生成的歌词文档",
  "src/reader/reader_lyrics_caret_scripts.dart": "歌词文档的光标",
  "src/media/manga/manga_controller_cursor_scripts.dart": "漫画页（OCR 文字框）",
  "src/mining/tyrano_dom/tyrano_dom_observer_script.dart": "TyranoScript 游戏页",
  "src/pages/implementations/srs/srs_card_face.dart": "复习卡面",
  "src/srs/srs_card_translation_blur.dart": "复习卡面",
  "src/web_browser/features/reader_mode/web_reader_mode_document.dart":
    "内置浏览器网页（阅读模式就地换 body）",
  "src/web_browser/features/study/web_study_script.dart": "内置浏览器网页",
  "src/web_browser/tab_view/web_browser_page_scripts.dart": "内置浏览器网页",
};

/**
 * `dir` 下扩展名是 `ext` 的源文件（相对 `dir` 的路径，`/` 分隔）：git 管的源码——已跟踪的，加上
 * 未跟踪但没被忽略的（刚写、还没 add 的照样查）。本文件里扫源码的守卫都从这里取文件。
 * 被 .gitignore 忽略的是构建产物，不是写注入脚本 / 调 fushiReader 的地方：gen_i18n 生成的
 * `lib/i18n/strings.g.dart`（17 种语言 × 1.6 万条文案，各语言类覆盖同一张常量表）有没有、长什么样
 * 取决于本机跑没跑过生成、生成器用哪种输出形态。扫它的话同一个提交的守卫结果随工作区变，生成器
 * 换个形态就能让守卫跑上几十分钟或对翻译文案判红。
 */
function gitSourceFiles(dir, ext, pattern = "*") {
  const listed = execFileSync("git", ["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", `${pattern}${ext}`], {
    cwd: dir,
    encoding: "utf8",
    maxBuffer: 256 * 1024 * 1024,
  });
  // `--cached` 也列出工作区里已删掉的跟踪文件。
  return listed.split("\0").filter((path) => path.length > 0 && existsSync(join(dir, path)));
}

/** `dir` 下的 Dart 源文件（相对路径，见 [gitSourceFiles]）。 */
const sourceDartFiles = (dir) => gitSourceFiles(dir, ".dart");

/**
 * 仓库里别的 Dart 包（`packages/*`、`third_party/*` 里带 pubspec 与 lib/ 的）：`{ 包名: { lib, files } }`。
 * fushi 的注入脚本可能插值引用它们的 const（`package:fushi_core/…`），名字索引要能追过去。
 */
function repoPackageLibs() {
  const out = {};
  for (const group of ["packages", "third_party"]) {
    const root = fileURLToPath(new URL(`../../${group}/`, import.meta.url));
    if (!existsSync(root)) continue;
    // List the workspace once per package root, preserving Git's
    // tracked + non-ignored view. A nested repository needs its own query.
    const byDir = new Map();
    for (const path of gitSourceFiles(root, ".dart", "*/lib/*")) {
      const [dir, folder, ...rest] = path.split("/");
      if (folder !== "lib") continue;
      if (!byDir.has(dir)) byDir.set(dir, []);
      byDir.get(dir).push(rest.join("/"));
    }
    for (const dir of readdirSync(root)) {
      const pubspec = join(root, dir, "pubspec.yaml");
      const lib = join(root, dir, "lib");
      if (!existsSync(pubspec) || !existsSync(lib)) continue;
      const name = /^name:\s*(\S+)/m.exec(readFileSync(pubspec, "utf8"))?.[1];
      if (name === undefined || name === "fushi") continue;
      const nested = existsSync(join(root, dir, ".git")) || existsSync(join(lib, ".git"));
      out[name] = { lib, files: nested ? sourceDartFiles(lib) : (byDir.get(dir) ?? []) };
    }
  }
  return out;
}

/**
 * fushi/lib 下每个 Dart 文件：`[路径, 字符串表达式的值]`（相邻字面量、插值、`+` 拼接、`join`、
 * 字符串方法、`StringBuffer` 已按常量折叠，名字按 import / export / part 追到定义——包括仓库里
 * 别的包，见 dart_string_literals.mjs）。值位置上折叠不了的表达式 `[路径, 原文]` 收进 [unfoldable]。
 */
function libDartLiterals(unfoldable = []) {
  const files = sourceDartFiles(FUSHI_LIB).sort();
  const others = repoPackageLibs();
  const otherFiles = Object.entries(others).flatMap(([name, { files }]) => files.map((p) => `@${name}/${p}`));
  const read = (path) => {
    if (!path.startsWith("@")) return readFileSync(join(FUSHI_LIB, path), "utf8");
    const slash = path.indexOf("/");
    return readFileSync(join(others[path.slice(1, slash)].lib, path.slice(slash + 1)), "utf8");
  };
  const index = new DartLibraryIndex([...files, ...otherFiles], read, "fushi");
  return files.map((path) => {
    const { literals, unfoldable: open } = index.expressionsOf(path);
    for (const text of open) unfoldable.push([path, text]);
    return [path, literals];
  });
}

/** 受正文约束的 Dart 文件（没写明只注入别的文档的一律算），每段字面量单独一项。 */
function readerBodyDartScripts(entries = libDartLiterals()) {
  return entries
    .filter(([path]) => !(path in OTHER_DOCUMENT_DART))
    .flatMap(([path, literals]) => literals.map((js) => [path, js]));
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

/**
 * JS 里相邻字符串字面量的 `+` 拼接按值折叠（`'r' + 't'` → `'rt'`），判据看的是拼出来的值：
 * 不折叠的话把标签名拆成两段就绕过了按字面量判的规则。
 */
function foldJsStringConcat(source) {
  const pair = /(['"])((?:\\.|(?!\1)[^\\\n])*)\1\s*\+\s*(['"])((?:\\.|(?!\3)[^\\\n])*)\3/g;
  let out = source;
  for (let prev = null; prev !== out; ) {
    prev = out;
    out = out.replace(pair, (_, q, a, _q2, b) => `${q}${a}${b}${q}`);
  }
  return out;
}

/** 一段注入脚本违反正文约束的地方（非正文判据自写、walker 不委托、ruby 自判），没有时空数组。 */
function readerBodyViolations(source) {
  const out = [];
  const rule = foldJsStringConcat(source).match(OWN_NON_BODY_RULE);
  if (rule) out.push(`non-body rule: ${rule[0]}`);
  for (const args of treeWalkerCalls(source)) {
    if (/\bisNonBodyText\b|\bisUnrendered\b/.test(args)) continue;
    if (/reader-walker-exempt:\s*\S/.test(args)) out.push(`walker-exempt: ${args}`);
    else out.push(`unfiltered walker: createTreeWalker(${args})`);
  }
  const ruby = ownRubyTagHit(source);
  if (ruby !== null) out.push(`own ruby tag: ${ruby}`);
  return out;
}

/** 可缺元素的个数：组合数（2 的这么多次方）超出候选预算 MAX_VARIANTS。 */
const BEYOND_BUDGET = Math.ceil(Math.log2(MAX_VARIANTS)) + 1;

/**
 * `n` 个各自可缺的集合元素 `if (f0) '<pad>z0', …`（每个都让候选数翻倍）。`pad` 拉长元素：元素比
 * 覆盖集的窗口（WINDOW）长时，一个窗口最多跨两个元素，超出预算也收得下覆盖集。
 */
function optionalTail(n, pad = "") {
  return Array.from({ length: n }, (_, i) => `if (f${i}) '${pad}z${i}'`).join(", ");
}

test("Dart string literals are read back as the runtime text that gets injected", () => {
  const cases = [
    // 相邻字面量拼成一段，判据跨在拆分边界上也看得见。
    [`const k = 'if (n.matches(' \n  // c\n  "'rt, rp')) {}";`, ["if (n.matches('rt, rp')) {}"]],
    // 反转义：\\' → '、\\n → 换行、\\x / \\u / \\u{} 码点、\\$ → $。
    [String.raw`const k = 'a\'b\n\x41B\u{43}\$x';`, ["a'b\nABC$x"]],
    // 原始字符串不反转义、不插值。
    [String.raw`const k = r'\n$x';`, [String.raw`\n$x`]],
    // 三引号可跨行、可含单个同种引号。
    ["const k = '''a\n'b'\nc''';", ["a\n'b'\nc"]],
    ['const k = """x "y" z""";', ['x "y" z']],
    // 运行期值的插值换占位符，插值表达式里的字面量另算一段。
    ["final k = 'a${m['k']}b$c d';", ["k", "a_b_ d"]],
    // 常量折叠：插值里的字符串表达式、追得到定义的名字（同文件 / 类成员）、`+` 拼接都代入值。
    ["final k = \"n.closest('${'RT'}')\";", ["RT", "n.closest('RT')"]],
    ["const s = 'rt'; final k = \"n.closest('$s')\";", ["rt", "n.closest('rt')"]],
    ["class S { static const rt = 'r' + 't'; } final k = \"n.closest('${S.rt}')\";", ["rt", "n.closest('rt')"]],
    // 条件表达式 / `??` 的各分支都是候选值；getter、函数返回值、已知列表的下标都追得到。
    ["final k = \"n.closest('${c ? 'rt' : 'rp'}')\";", ["rt", "rp", "n.closest('rt')", "n.closest('rp')"]],
    ["final k = 'a${x ?? 'b'}';", ["b", "a_", "ab"]],
    ["String get g => 'rt'; final k = 'a${g}';", ["rt", "art"]],
    ["String f(int i) => 'rt'; final k = 'a${f(1)}';", ["rt", "art"]],
    ["const t = ['rt']; final k = 'a${t[0]}';", ["rt", "art"]],
    // join、字符串方法、同一个 StringBuffer 的几次 write 按值拼起来。
    ["final k = ['a', 'b'].join('-');", ["a-b", "a", "b", "-"]],
    ["final k = 'aXXc'.replaceAll('XX', 'b');", ["aXXc", "abc", "XX", "b"]],
    ["void f() { final b = StringBuffer()..write('a')..writeln('b'); b.write('c'); }", ["a", "b", "c", "ab\nc"]],
    [`final k = "n.matches('rt" + ", rp')";`, ["n.matches('rt, rp')"]],
    // 复审（PR #4796 第三轮）：StringBuffer 构造器的初始内容是第一段；writeAll 已知列表名；常量名
    // 作接收者的字符串方法；switch 表达式的各分支；toString / substring / 取元素 / map 取值按值折叠；
    // 认不出的成员（扩展方法）取「接收者或运行期值」两种候选。
    ["void f() { final b = StringBuffer('a')..write('b'); b.write('c'); }", ["a", "b", "c", "abc"]],
    ["const p = ['a', 'b']; void f() { final b = StringBuffer(); b.writeAll(p, '-'); }", ["a", "b", "-", "a-b"]],
    ["const t = 'aXXc'; final k = t.replaceAll('XX', 'b');", ["aXXc", "abc", "XX", "b"]],
    ["final k = 'a${switch (c) { 1 => 'b', _ => 'c' }}';", ["b", "c", "b", "c", "ab", "ac"]],
    ["final k = 'a${'bcd'.substring(0, 2)}${'x'.toString()}';", ["bcd", "bc", "x", "x", "abcx"]],
    ["const m = <String, String>{'k': 'v'}; final k = 'a${m['k']}';", ["k", "v", "k", "av"]],
    ["final k = 'a${['b'].first}';", ["b", "ab"]],
    ["final k = 'a${'b'.nullIfEmpty}';", ["b", "b", "_", "ab", "a_"]],
    // 复审（PR #4796 第四轮）：展开按顺序插入元素；集合 if 没有 else 时可以缺这个元素。
    ["const p = ['a', 'b']; final k = ['x', ...p].join('-');", ["a", "b", "x-a-b", "x", "-"]],
    ["final k = ['a', if (c) 'b', 'c'].join();", ["abc", "ac", "a", "b", "c"]],
    // 注释里的引号不开字面量；块注释可嵌套。
    ["// it's\n/* a /* 'b' */ c' */ final k = 'x';", ["x"]],
  ];
  for (const [src, want] of cases) assert.deepEqual(dartStringLiterals(src), want, src);
  assert.throws(() => dartStringLiterals("final k = 'open;"), /unterminated/);
  // 折叠不了的拼接（运行期值、调用、成员访问、`+=`、追不到定义的名字）单列出来，守卫在作用域内判红。
  assert.deepEqual(
    dartStringExpressions("final a = 'x' + f(); final b = o.p + 'y'; var c = 'a'; c += 'b'; final d = 'm' + kNope;")
      .unfoldable,
    ["'x' + f()", "o.p + 'y'", "c += 'b'", "'m' + kNope"],
  );
  assert.deepEqual(dartStringExpressions("const k = 'a'; final x = [if (c) 'b' + k];").unfoldable, []);
  // 插值、分支、`join`、`write` 与 `+` 同一条判据：值位置上的字面量 / 可追名字折叠不了就判红；
  // 不在值位置的字面量（下标键、任意调用的实参）与运行期值是数据。
  const red = (src) => dartStringExpressions(src).unfoldable.length > 0;
  const bad = "final kBad = 'r' + f();\n";
  for (const src of [
    `${bad}final k = '\${c ? kBad : 'rp'}';`,
    `${bad}final k = '$kBad';`,
    `${bad}final k = '\${kBad ?? ''}';`,
    "String sel() => 'r' + f(); final k = '${sel()}';",
    "final List<String> t = ['r' + f()]; final k = '${t[0]}';",
    "final k = ['a', 'r' + f()].join();",
    "void g() { final b = StringBuffer(); b.write('r' + f()); }",
    "void g() { final b = StringBuffer('r' + f()); }",
    `${bad}void g() { final b = StringBuffer(); b.writeAll([kBad]); }`,
    `${bad}final k = '\${switch (c) { true => kBad, _ => 'rp' }}';`,
    `${bad}final k = kBad.replaceAll('a', 'b');`,
    `${bad}const m = {'k': kBad}; final k = '\${m['k']}';`,
  ]) {
    assert.ok(red(src), src);
  }
  // 候选超出预算、覆盖集也放不下（互不相同的短串：每个都是一个独有的窗口）时判红，不截断成前
  // MAX_VARIANTS 个候选（BUG-5783）。
  const arms = Array.from({ length: MAX_VARIANTS + 1 }, (_, i) => `${i} => 'v${i}'`).join(", ");
  const overflow = dartStringExpressions(`final k = 'a\${switch (c) { ${arms} }}';`);
  assert.deepEqual(overflow.unfoldable, [`'a\${switch (c) { ${arms} }}'`, `switch (c) { ${arms} }`]);
  assert.ok(!overflow.literals.some((v) => v.startsWith("av")));
  // 预算内的同一种写法照常折叠、不判红。
  assert.ok(!red("final k = 'a${switch (c) { 0 => 'v0', 1 => 'v1' }}';"));
  // 可缺的短元素一个挨一个、组合数超出预算：一个窗口里就有好几处取舍，覆盖集也放不下——判红。
  // 元素拉长到窗口以外时同样的组合数收得下覆盖集（见守卫变异表的 absentBeyondBudget）。
  assert.ok(red(`final k = ["if (n.closest('r", if (c) 'x', "t')) return;", ${optionalTail(BEYOND_BUDGET)}].join();`));
  for (const src of [
    "final k = 'a${m['k']}b';",
    "final k = 'a${t('x')}b';",
    "final k = 'a${c ? x : 'y'}b';",
    "final k = [a, b].join(', ');",
    "void g() { final b = StringBuffer(); b.write(x); }",
    "final double w = left + width;",
    "final int n = 'abc'.length + 1;",
    "void f(int c) { switch (c) { case 1: print('a'); } }",
    "final k = 'a${'b'.nullIfEmpty}';",
  ]) {
    assert.ok(!red(src), src);
  }
});

// 取元素：集合形状定死、下标是整数字面量时只取那个槽位（生成的文案常量表 `_literalTable[1104]`
// 取出的就是那一条），不把整张表并起来——表比候选预算长时并集收不下覆盖集，每处引用都判红；
// 并集按定义缓存，同一张表被成千上万处运行期下标引用时只并一次（以前每处引用都把整张表并一遍、
// 再逐窗口收覆盖集，耗时是「表长 × 引用数」，生成的文案表让守卫跑不完）。
test("picking an element reads the slot at a literal index and unions a table once", { timeout: 20_000 }, () => {
  const big = Array.from({ length: MAX_VARIANTS + 1 }, (_, i) => `'entry number ${i} of the table'`).join(", ");
  const table = `const List<String> kT = [${big}];`;
  for (const [use, want] of [
    ["'a${kT[3]}'", "aentry number 3 of the table"],
    ["'a${kT[0x10]}'", "aentry number 16 of the table"],
    ["'a${kT.first}'", "aentry number 0 of the table"],
    [`'a\${kT.last}'`, `aentry number ${MAX_VARIANTS} of the table`],
    ["'a${kT.elementAt(5)}'", "aentry number 5 of the table"],
  ]) {
    const got = dartStringExpressions(`${table} final k = ${use};`);
    assert.deepEqual(got.unfoldable, [], use);
    assert.ok(got.literals.includes(want), use);
    assert.ok(!got.literals.includes("aentry number 1 of the table"), use);
  }
  // 运行期下标、形状随运行期变（集合 if / for、展开运行期集合）照旧取各槽位的并集。
  const union = (src) => dartStringExpressions(src).literals;
  assert.ok(union("const t = ['x', 'y']; final k = 'a${t[i]}';").includes("ay"));
  assert.ok(union("const t = [if (c) 'x', 'y']; final k = 'a${t[0]}';").includes("ay"));
  assert.ok(union("const t = [...?o, 'y']; final k = 'a${t[0]}';").includes("ay"));
  // 形状定死的已知列表展开进来，位置照样算得出。
  const spread = union("const p = ['x', 'y']; const t = ['w', ...p]; final k = 'a${t[2]}';");
  assert.ok(spread.includes("ay") && !spread.includes("ax"), JSON.stringify(spread));
  // 同一张收不下覆盖集的表（互不相同的短串）被几千处运行期下标引用：每处都判红（值看不见），但表
  // 只并一次——实测 0.3 秒；每处引用各并一遍时是 60 秒。
  const shortTable = `const List<String> kS = [${Array.from({ length: 4 * MAX_VARIANTS }, (_, i) => `'v${i}'`).join(", ")}];`;
  const refs = Array.from({ length: 3000 }, (_, i) => `final k${i} = '${i}:\${kS[j]}';`).join("\n");
  const reds = dartStringExpressions(`${shortTable}\n${refs}`).unfoldable.filter((text) => text.endsWith("${kS[j]}'"));
  assert.equal(reds.length, 3000);
});

// 扫源码的守卫只看 git 管的源文件：被忽略的生成物（gen_i18n 的 strings.g.dart）不在里面，
// 刚写还没 add 的源文件在里面。
test("source scans read the files git tracks or would track, not ignored build outputs", () => {
  const files = sourceDartFiles(FUSHI_LIB);
  assert.ok(files.length > 1000, String(files.length));
  assert.ok(files.includes("src/media/audiobook/audiobook_bridge.dart"));
  assert.ok(!files.includes("i18n/strings.g.dart"));
  const ignored = execFileSync("git", ["check-ignore", "--no-index", "-v", "i18n/strings.g.dart"], { cwd: FUSHI_LIB, encoding: "utf8" });
  assert.match(ignored, /strings\.g\.dart/);
});

test("names in Dart string expressions are traced through parts, imports and exports", () => {
  const sources = {
    "a/sel.dart": "export 'more.dart';\nconst String kRt = 'rt';\nclass Sel { static const String rp = 'rp'; }",
    "a/more.dart": "const String kRuby = 'ru' 'by';",
    "b/host.dart": "import '../a/sel.dart';\nimport 'package:fushi/a/sel.dart' as s;\npart 'host_part.dart';",
    "b/host_part.dart":
      "part of 'host.dart';\nfinal String q = \"n.closest('$kRt, ${Sel.rp}, ${s.kRuby}')\" + kRt;",
  };
  const reads = new Set();
  const index = new DartLibraryIndex(Object.keys(sources), (path) => {
    assert.ok(!reads.has(path), `duplicate source read: ${path}`);
    reads.add(path);
    return sources[path];
  }, "fushi");
  const { literals, unfoldable } = index.expressionsOf("b/host_part.dart");
  assert.ok(literals.includes("n.closest('rt, rp, ruby')rt"), JSON.stringify(literals));
  assert.deepEqual(unfoldable, []);
  // 别的包（`@<包名>/<lib 相对路径>`）的 const 经 `package:<包名>/…` 追得过去。
  const cross = {
    "host.dart": "import 'package:fushi_core/sel.dart';\nfinal String q = \"n.closest('$kCoreRt')\";",
    "@fushi_core/sel.dart": "export 'src/inner.dart';",
    "@fushi_core/src/inner.dart": "const String kCoreRt = 'rt';",
  };
  const crossIndex = new DartLibraryIndex(Object.keys(cross), (path) => cross[path], "fushi");
  assert.ok(crossIndex.expressionsOf("host.dart").literals.includes("n.closest('rt')"));
});

test("every Dart script injected into the reader body obeys the reader-body rules", () => {
  // 词法对整个 fushi/lib 都要读得通（字面量不收尾就抛），不然后面的判据看的是错切的文本。
  const unfoldable = [];
  const entries = libDartLiterals(unfoldable);
  // 折叠不了的字符串拼接在作用域内直接判红：拼出来的值看不见，判据就落空（要拼运行期值写插值，
  // 插值里的运行期值按数据处理）。只注入别的文档的文件不在作用域内。
  assert.deepEqual(
    unfoldable.filter(([path]) => !(path in OTHER_DOCUMENT_DART)).map(([path, text]) => `${path}: ${text}`),
    [],
  );
  const scripts = readerBodyDartScripts(entries);
  const violations = scripts.flatMap(([path, js]) =>
    readerBodyViolations(js).map((v) => `${path}: ${v}`),
  );
  assert.deepEqual(violations, []);
  // 判据确实看到了正文脚本（防词法退化成「什么都没读出来」的空绿）：有声书句子标注经
  // fushiSelection 取 ruby，收藏高亮桥同样只走 fushiSelection。
  const seen = (path, needle) => scripts.some(([p, js]) => p === path && js.includes(needle));
  assert.ok(seen("src/media/audiobook/audiobook_bridge.dart", "window.fushiSelection.rubyForNode(textNode)"));
  assert.ok(seen("src/media/audiobook/highlight_bridge.dart", "window.fushiSelection"));
  // 豁免只给真需要的文件：文件还在，且它的脚本确实要自己处理 ruby / 文本遍历（不再需要就
  // 从表里拿掉，免得豁免表变成绕开约束的白名单）。
  const literalsOf = new Map(entries);
  const stale = Object.keys(OTHER_DOCUMENT_DART).filter(
    (path) => !(literalsOf.get(path) ?? []).some((js) => readerBodyViolations(js).length > 0),
  );
  assert.deepEqual(stale, []);
});

// 守卫自身的变异用例：任何一个没写明只注入别的文档的 Dart 文件，字面量里出现 ruby 自判 / 自写
// 非正文判据 / 不带过滤的 walker 都必须红，不论脚本用的是哪种 DOM 访问写法；Dart 代码本身
// （package:html 的 Dart DOM、按键名、CSS 字面量、注释）不得误报。
test("the reader-body Dart guard judges the injected text, not a list of DOM spellings", () => {
  const path = "src/pages/implementations/reader_fushi/zz_mut_a.dart";
  const caught = {
    // 复审变异：matches / getSelection / parentElement 都不在旧特征表里。
    matchesRtRp: `const String k = "(function(){var n = window.getSelection().anchorNode.parentElement; if (n.matches('rt, rp')) return null; return n;})();";`,
    dartEscaped: String.raw`const String k = 'if (el.matches(\'rt\')) {}';`,
    splitLiterals: `const String k = 'var p = n.parentNode; if (p.nodeName === '\n    '"RT") {}';`,
    tripleQuoted: `const String k = '''\n  if (n.tagName.toLowerCase() === 'ruby') {}\n''';`,
    rawString: `const String k = r"document.body.querySelectorAll('rt').forEach(function(e){e.remove();});";`,
    interpolated: `final String k = "if (\${node}.closest('rt')) return;";`,
    walker: `const String k = "var w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);";`,
    nonBodyList: `const String k = "if (n.closest('script, style')) return;";`,
    // 复审变异：Dart 常量插值、Dart `+` 拼接、插值里的字面量、JS 内 `+` 拼接。
    constInterpolated: `const String kRubySel = 'rt';\nfinal String k = "if (n.closest('$kRubySel')) return;";`,
    dartPlus: `const String k = "if (n.matches('rt" + ", rp')) return;";`,
    interpolatedLiteral: `final String k = "if (n.closest('\${'RT'}')) return;";`,
    jsPlus: `const String k = "if (n.closest('r' + 't')) return;";`,
    // 复审变异（PR #4796）：插值里的条件 / `??` 分支、getter、函数、已知列表下标；`+` 拼接里
    // 带括号的条件；StringBuffer 级联与逐句 write、`join`、`replaceAll` 拼出来的注入脚本。
    interpolatedTernary: `final String k = "if (n.closest('\${c ? 'rt' : 'rp'}')) return;";`,
    interpolatedTernaryName: `const String kRt = 'rt';\nfinal String k = "if (n.closest('\${c ? kRt : ''}')) return;";`,
    interpolatedIfNull: `final String k = "if (n.closest('\${kQ ?? 'rt'}')) return;";`,
    interpolatedGetter: `class G { static String get rt => 'rt'; }\nfinal String k = "if (n.closest('\${G.rt}')) return;";`,
    interpolatedFunction: `String rtSel() => 'rt';\nfinal String k = "if (n.closest('\${rtSel()}')) return;";`,
    interpolatedListIndex: `const List<String> kTags = <String>['rt', 'rp'];\nfinal String k = "if (n.closest('\${kTags[0]}')) return;";`,
    plusTernary: `final String k = "if (n.closest('" + (c ? 'rt' : 'rp') + "')) return;";`,
    bufferCascade: `String f() => (StringBuffer()..write("if (n.closest('")..write('rt')..write("')) return;")).toString();`,
    bufferStatements: `String f() {\n  final b = StringBuffer();\n  b.write("if (n.closest('");\n  b.write('rt');\n  b.write("')) return;");\n  return b.toString();\n}`,
    listJoin: `final String k = ["if (n.closest('", 'rt', "')) return;"].join();`,
    replaceAll: `final String k = "if (n.closest('XX')) return;".replaceAll('XX', 'rt');`,
    // 复审变异（PR #4796 第三轮）：带初始内容的 StringBuffer 构造器（逐句 / 级联 write）、writeAll
    // 已知列表名、常量名作接收者的 replaceAll、switch 表达式分支，以及 toString / substring / 取元素 /
    // map 取值 / 扩展方法把字面量换了个写法。
    bufferCtorStatements: `String f() {\n  final StringBuffer b = StringBuffer("if (n.closest('");\n  b.write('rt');\n  b.write("')) return;");\n  return b.toString();\n}`,
    bufferCtorCascade: `String f() => (StringBuffer("if (n.closest('")..write('rt')..write("')) return;")).toString();`,
    writeAllNamedList: `const List<String> kParts = <String>["if (n.closest('", 'rt', "')) return;"];\nString f() {\n  final b = StringBuffer();\n  b.writeAll(kParts);\n  return b.toString();\n}`,
    constReceiverReplaceAll: `const String kTpl = "if (n.closest('XX')) return;";\nfinal String k = kTpl.replaceAll('XX', 'rt');`,
    interpolatedSwitch: `final String k = "if (n.closest('\${switch (c) { true => 'rt', false => 'rp' }}')) return;";`,
    interpolatedToString: `final String k = "if (n.closest('\${'rt'.toString()}')) return;";`,
    interpolatedSubstring: `final String k = "if (n.closest('\${'rtx'.substring(0, 2)}')) return;";`,
    interpolatedListFirst: `final String k = "if (n.closest('\${['rt'].first}')) return;";`,
    interpolatedMapValue: `const Map<String, String> kMap = <String, String>{'a': 'rt'};\nfinal String k = "if (n.closest('\${kMap['a']}')) return;";`,
    interpolatedExtension: `final String k = "if (n.closest('\${'rt'.nullIfEmpty}')) return;";`,
    // 复审变异（PR #4796 第四轮）：集合展开按顺序原样插入元素，集合 if / for 可以一个元素都不出——
    // 序列语义不塌成「所有元素取并集」的一个元素。
    spreadNamedJoin: `const List<String> kParts = <String>["if (n.closest('", 'rt', "')) return;"];\nfinal String k = [...kParts].join();`,
    spreadNamedWriteAll: `const List<String> kParts = <String>["if (n.closest('", 'rt', "')) return;"];\nString f() {\n  final b = StringBuffer();\n  b.writeAll([...kParts]);\n  return b.toString();\n}`,
    spreadInDefinition: `const List<String> _kHead = <String>["if (n.closest('", 'rt'];\nconst List<String> kParts = <String>[..._kHead, "')) return;"];\nfinal String k = kParts.join();`,
    spreadListLiteral: `final String k = [...["if (n.closest('", 'rt'], "')) return;"].join();`,
    collectionIfAbsent: `final String k = ["if (n.closest('", 'r', if (c) 'x', 't', "')) return;"].join();`,
    nullAwareSpreadEmpty: `final String k = ["if (n.closest('", 'r', ...?extra, 't', "')) return;"].join();`,
    collectionForZero: `final String k = ["if (n.closest('r", for (final x in xs) 'x', "t')) return;"].join();`,
    // 复审变异（PR #4796 第五轮）：候选数一多，旧实现按迭代顺序截断——被截掉的正是「前面的 if 取
    // else / 缺席」的组合。截断改成覆盖集（超出预算也不丢窗口），取元素直接按元素取并集。
    ifElseThenIfsJoin: `final String k = ["if (n.closest('", if (c) 'x' else 'rt', "')) return;", ${optionalTail(5)}].join();`,
    ifElseThenIfsPick: `const List<String> kL = <String>[if (c) 'x' else 'rt', ${optionalTail(5)}];\nfinal String k = "if (n.closest('\${kL[0]}')) return;";`,
    // 取元素只看各元素自己的槽位：排列组合多到拼接都收不下覆盖集，取出的元素照样看得见。
    ifElseThenDenseIfsPick: `const List<String> kL = <String>[if (c) 'x' else 'rt', ${optionalTail(BEYOND_BUDGET)}];\nfinal String k = "if (n.closest('\${kL[0]}')) return;";`,
    absentThenRuntimeSpreads: `final String k = ["if (n.closest('r", if (c) 'x', "t')) return;", ...?e0, ...?e1, ...?e2, ...?e3, ...?e4].join();`,
    collectionForThrice: `final String k = ["if (n.closest('r", for (final x in xs) 'x', "t')) return;", for (final a in as) 'a', for (final b in bs) 'b', for (final d in ds) 'd'].join();`,
    // 组合数超出预算（MAX_VARIANTS）也看得见：覆盖集保留每个跨拼接缝的窗口。
    absentBeyondBudget: `final String k = ["if (n.closest('r", if (c) 'x', "t')) return;", ${optionalTail(BEYOND_BUDGET, "-".repeat(WINDOW))}].join();`,
  };
  const missed = Object.entries(caught).filter(
    ([, src]) => readerBodyDartScripts([[path, dartStringLiterals(src)]]).every(([, js]) => readerBodyViolations(js).length === 0),
  );
  assert.deepEqual(missed, []);
  const clean = {
    dartDom: "final List<Element> rts = doc.querySelectorAll('rt'); if (e.localName == 'ruby') {}",
    keyName: "const Map<String, String> k = <String, String>{'RB': 'rightBumper', 'RT': 'rightTrigger'};",
    css: "const String css = 'ruby rt { font-size: 0.5em; } rp { display: none; }';",
    comment: "// el.matches('rt, rp')\n/* document.createTreeWalker(root) */ const int a = 1;",
    api: `const String k = "var r = window.fushiSelection.rubyForNode(n); if (n.closest(window.fushiSelection.rubyAnnotationSelector)) {}";`,
  };
  const falseHits = Object.entries(clean).filter(([, src]) =>
    readerBodyDartScripts([[path, dartStringLiterals(src)]]).some(([, js]) => readerBodyViolations(js).length > 0),
  );
  assert.deepEqual(falseHits, []);
  // 写明只注入别的文档的文件豁免；同一段源码换到豁免路径上不算违规。
  const exemptPath = Object.keys(OTHER_DOCUMENT_DART)[0];
  assert.deepEqual(readerBodyDartScripts([[exemptPath, dartStringLiterals(caught.matchesRtRp)]]), []);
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
  const code = foldJsStringConcat(stripComments(source));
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
  const unfiltered = [];
  const exempt = [];
  const ownRubyRule = [];
  for (const f of readdirSync(ENGINE_DIR).filter((name) => name.endsWith(".js"))) {
    const path = `reader_engine/${f}`;
    const source = readEngineFile(f.slice(0, -3));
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
    manifest.head,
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

/** `dir` 下扩展名是 `ext` 的源文件（绝对路径，见 [gitSourceFiles]）。 */
function sourceFiles(dir, ext) {
  return gitSourceFiles(dir, ext).map((path) => join(dir, path));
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
  if (!text.includes("fushiReader")) return [];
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
  // Unlike probes, every host reference must originate in the global
  // reader, even when an assignment or a getter supplies the alias.
  if (!text.includes("fushiReader")) return [];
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

test("continuous: small trackpad gestures only cross chapters at a real boundary", async () => {
  const { window, calls, dispose } = await installEngine("continuous");
  try {
    const root = window.document.scrollingElement || window.document.documentElement;
    root.scrollTop = 50;
    window.scrollBy = ({ top }) => {
      root.scrollTop = Math.max(0, Math.min(100, Math.round(root.scrollTop + top)));
    };
    let now = window.Date.now();
    window.Date.now = () => now;
    const swipe = (deltaY) => {
      now += 2000;
      window.document.dispatchEvent(new window.WheelEvent("wheel", {
        deltaX: 0.01, deltaY, cancelable: true, bubbles: true,
      }));
    };
    const turns = () => calls.filter(([name]) => name === "onBoundarySwipe").map(([, dir]) => dir);
    swipe(1);
    assert.equal(root.scrollTop, 51);
    swipe(-0.2);
    assert.deepEqual(turns(), []);
    root.scrollTop = 99;
    swipe(3);
    assert.equal(root.scrollTop, 100);
    assert.deepEqual(turns(), []);
    swipe(0.2);
    root.scrollTop = 0;
    swipe(-1);
    assert.deepEqual(turns(), ["forward", "backward"]);
  } finally {
    dispose();
  }
});

test("continuous vertical-rl: small trackpad gestures only cross chapters at a real boundary", async () => {
  const { window, calls, dispose } = await installEngine("continuous");
  try {
    window.document.body.style.writingMode = "vertical-rl";
    assert.equal(window.fushiReader.isVertical(), true, "jsdom must report vertical-rl");
    // vertical-rl：章首 scrollX = 0，往后读为负，章末 = -100。
    let x = -50;
    Object.defineProperty(window, "scrollX", { get: () => x, configurable: true });
    window.scrollBy = ({ left }) => {
      x = Math.max(-100, Math.min(0, Math.round(x + left)));
    };
    let now = window.Date.now();
    window.Date.now = () => now;
    const swipe = (deltaY) => {
      now += 2000;
      window.document.dispatchEvent(new window.WheelEvent("wheel", {
        deltaX: 0.01, deltaY, cancelable: true, bubbles: true,
      }));
    };
    const turns = () => calls.filter(([name]) => name === "onBoundarySwipe").map(([, dir]) => dir);
    swipe(1);
    assert.equal(x, -51, "forward 1px moves toward the chapter end");
    swipe(-0.2);
    assert.deepEqual(turns(), [], "sub-pixel first tick in mid chapter must not cross");
    x = -99;
    swipe(3);
    assert.equal(x, -100);
    assert.deepEqual(turns(), [], "scrolling to the boundary is not crossing it");
    swipe(0.2);
    x = 0;
    swipe(-1);
    assert.deepEqual(turns(), ["forward", "backward"]);
  } finally {
    dispose();
  }
});

test("continuous paginate and wheel share one try-scroll primitive: a 1px step counts as moved", async () => {
  const { window, dispose } = await installEngine("continuous");
  try {
    const root = window.document.scrollingElement || window.document.documentElement;
    root.scrollTop = 99;
    window.scrollBy = ({ top }) => {
      root.scrollTop = Math.max(0, Math.min(100, Math.round(root.scrollTop + top)));
    };
    const tried = window.fushiReader.tryScrollAlongAxis(500);
    assert.deepEqual({ ...tried }, { before: 99, after: 100, moved: true });
    root.scrollTop = 99;
    assert.equal(window.fushiReader.paginate("forward"), "scrolled", "1px left is still a real scroll, not the limit");
    assert.equal(root.scrollTop, 100);
  } finally {
    dispose();
  }
});
