// 应用外覆盖窗根卡源文本条的**行为**测试（jsdom 真 DOM，拍板 design-clipboard-overlay-whole）。
//
// 契约：分字、点字取后缀、高亮跨度全在 Dart（SourceLookupStrip）；popup.js 只按宿主写进
// window.__fushiSourceStrip 的 chars 逐字渲染、把被点的字素簇下标交回宿主
// （callHandler('sourceStripLookup', index)）。这里把 popup.js 里那一段真源码切出来执行，
// 直接对着 DOM 断言「渲染了什么、点哪个字回报什么、没有描述时条被摘掉」。切片锚点都有
// 断言，源码重排会让本测试红而不是静默失效。
import { test } from "node:test";
import assert from "node:assert/strict";
import { JSDOM } from "jsdom";
import { readFileSync } from "node:fs";

const POPUP_URL = new URL("../../fushi/assets/popup/popup.js", import.meta.url);

function sliceStripCode() {
  const src = readFileSync(POPUP_URL, "utf8");
  const start = src.indexOf("const FUSHI_SOURCE_STRIP_ID =");
  assert.ok(start >= 0, "切片锚失效：找不到 FUSHI_SOURCE_STRIP_ID");
  const end = src.indexOf("window.renderPopup = function() {", start);
  assert.ok(end > start, "切片锚失效：找不到 renderPopup");
  const slice = src.slice(start, end);
  assert.ok(slice.includes("function __fushiRenderSourceStrip(container)"));
  // renderPopup 真的在换词条之前调了它。
  const render = src.slice(end, end + 6000);
  assert.ok(
    render.includes("__fushiRenderSourceStrip(container);"),
    "renderPopup 没有渲染源文本条",
  );
  return slice;
}

const STRIP_CODE = sliceStripCode();

// 宿主桥调用都经 popup.js 的能力闸门 __fushiPopupBridge / fushiHasBridge。这里切出真源码
// 一起注入：测试页不设 __fushiBridgeCaps，闸门按旧宿主放行，再转给桩出的 flutter_inappwebview。
function sliceGateCode() {
  const src = readFileSync(POPUP_URL, "utf8");
  const start = src.indexOf("function fushiHasBridge(");
  const end = src.indexOf("window.__fushiReportJsError = function(", start);
  assert.ok(start >= 0 && end > start, "切片锚失效：找不到能力闸门");
  return src.slice(start, end);
}

const GATE_CODE = sliceGateCode();

function setup(desc) {
  const dom = new JSDOM(
    '<!DOCTYPE html><body><div id="entries-container"></div></body>',
    { runScripts: "outside-only" },
  );
  const win = dom.window;
  const calls = [];
  win.flutter_inappwebview = {
    callHandler: (...args) => {
      calls.push(args);
      return Promise.resolve(null);
    },
  };
  win.__fushiSourceStrip = desc;
  win.eval(`
    function el(tag, props = {}) {
      const element = document.createElement(tag);
      for (const [key, value] of Object.entries(props)) {
        if (key in element) element[key] = value; else element.setAttribute(key, value);
      }
      return element;
    }
    ${GATE_CODE}
    function __fushiEventTarget(e) { return e.target; }
    function __fushiClickEndsTextSelection(e) { return false; }
    function __fushiScheduleContentResizeReport() {}
    ${STRIP_CODE}
    window.__render = () => __fushiRenderSourceStrip(document.getElementById('entries-container'));
    window.__inStrip = (target) => __fushiInSourceStrip({ target });
  `);
  win.__render();
  return { win, doc: win.document, calls };
}

function stripChars(doc) {
  return [...doc.querySelectorAll(".fushi-source-strip-char")];
}

test("renders the host-provided chars before the entries container, highlight included", () => {
  const { doc } = setup({
    chars: ["猫", "が", "好", "き"],
    highlight: { start: 0, length: 1 },
  });
  const strip = doc.getElementById("fushi-source-strip");
  assert.ok(strip, "条没有渲染");
  assert.equal(strip.nextElementSibling.id, "entries-container");
  const chars = stripChars(doc);
  assert.deepEqual(chars.map((n) => n.textContent), ["猫", "が", "好", "き"]);
  assert.deepEqual(
    chars.map((n) => n.classList.contains("fushi-dict-highlight")),
    [true, false, false, false],
  );
});

test("clicking a char reports its index to the host and moves the highlight", () => {
  const { win, doc, calls } = setup({
    chars: ["猫", "が", "好", "き"],
    highlight: { start: 0, length: 1 },
  });
  const target = stripChars(doc)[2];
  const bubbled = [];
  doc.addEventListener("click", () => bubbled.push("document"));
  target.dispatchEvent(new win.MouseEvent("click", { bubbles: true, detail: 1 }));
  assert.deepEqual(calls, [["sourceStripLookup", 2]]);
  assert.deepEqual(
    stripChars(doc).map((n) => n.classList.contains("fushi-dict-highlight")),
    [false, false, true, false],
  );
  // 条上的点击不冒泡到文档级点击处理（否则会被当成「点了卡片外」）。
  assert.deepEqual(bubbled, []);
  assert.equal(win.__inStrip(target), true);
  assert.equal(win.__inStrip(doc.getElementById("entries-container")), false);
});

test("text is inserted as text, never parsed as markup", () => {
  const { doc } = setup({ chars: ["<", "b", ">"], highlight: null });
  assert.equal(doc.querySelectorAll("b").length, 0);
  assert.equal(
    stripChars(doc).map((n) => n.textContent).join(""),
    "<b>",
  );
});

test("a render without a strip descriptor removes the previous strip", () => {
  const { win, doc } = setup({ chars: ["猫"], highlight: { start: 0, length: 1 } });
  assert.ok(doc.getElementById("fushi-source-strip"));
  win.__fushiSourceStrip = null;
  win.__render();
  assert.equal(doc.getElementById("fushi-source-strip"), null);
  win.__fushiSourceStrip = { chars: ["犬", "だ"], highlight: { start: 1, length: 1 } };
  win.__render();
  assert.equal(doc.querySelectorAll("#fushi-source-strip").length, 1);
  assert.deepEqual(stripChars(doc).map((n) => n.textContent), ["犬", "だ"]);
});
