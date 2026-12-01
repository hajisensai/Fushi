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

// 指向阅读器对象的写法：`this.`（mode / core 方法体）、`r.` / `reader.` / `self.`（引擎与
// Dart 注入脚本里的局部别名）、`window.fushiReader.` / `fushiReader.`。
const READER = String.raw`(?:\bthis|\br|\breader|\bself|(?:window\.)?\bfushiReader)`;
const PROBES = [
  // typeof r.x === 'function' / !== "function"（Dart 字符串里引号可能带反斜杠转义）
  new RegExp(String.raw`typeof\s+${READER}\.(\w+)\s*[!=]==?\s*\\?['"]function`, "g"),
  // r.x && … / r.x ? … : …（真值探测；排除可选链 ?. 与调用结果）
  new RegExp(String.raw`${READER}\.(\w+)\s*(?:&&|\?(?![.?]))`, "g"),
  // if (r && r.x) r.x(); / if (r.x) { … }（条件里最后一项是方法本身）
  new RegExp(String.raw`${READER}\.(\w+)\s*\)\s*(?=[{\w$])`, "g"),
  // 'x' in fushiReader
  new RegExp(String.raw`'(\w+)'\s+in\s+(?:window\.)?fushiReader\b`, "g"),
];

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
  const hits = [];
  for (const re of PROBES) {
    for (const m of text.matchAll(re)) {
      if (methodNames.has(m[1])) hits.push(m[0]);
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
  ]) {
    assert.deepEqual(findReaderProbes(fine, methods), [], fine);
  }
});

// 宿主（Dart 注入的 JS、引擎里 mode 以外的模块）对 `fushiReader` 的调用一律是契约方法：
// 只在某个 mode 上存在的方法，换到别的 mode 就是 TypeError，或者被人补一个 typeof 兜底
// 变成静默 no-op。mode 文件自己调自己（this.x）不算宿主调用。
const HOST_CALL = /\bfushiReader\??\.(\w+)\s*\(/g;

export function findNonContractCalls(text, contract) {
  return [...text.matchAll(HOST_CALL)].filter((m) => !contract.has(m[1])).map((m) => m[0]);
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
    ["fushiReader.vnOnlyThing("],
  );
  assert.deepEqual(findNonContractCalls("window.fushiReader.reportTextLeadsScreenCues(true,false);", contract), []);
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
