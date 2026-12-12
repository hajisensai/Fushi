// 阅读器 WebView → Dart 的事件发送口（Dart webViewEventBridgeScript，夹具里的 Dart 产物）：
// 每条事件的位置参数原样，末尾追加信封 {doc, gen}；doc 是装章时 router 铸的文档 id，gen 现读
// 引擎的 C.navigationGeneration（文档内导航改它，信封跟着变、doc 不变）。三种 mode 各验一遍。
import { test } from "node:test";
import assert from "node:assert/strict";
import { JSDOM } from "jsdom";
import { DART_FIXTURE, MODES, installEngine } from "./reader_engine_harness.mjs";

const DOC = 7;

// 页面里造的对象属于 jsdom 的 realm（原型不同），比较前转成本 realm 的普通值。
const plain = (value) => JSON.parse(JSON.stringify(value));

function isEnvelope(value) {
  return value !== null && typeof value === "object" &&
    Object.keys(value).sort().join(",") === "doc,gen";
}

for (const mode of MODES) {
  test(`${mode}: every event carries the envelope {doc, gen} after its unchanged positional args`, async () => {
    const { calls, errors } = await installEngine(mode);
    assert.deepEqual(errors, []);
    const restore = calls.find((c) => c[0] === "onRestoreComplete");
    assert.ok(restore, JSON.stringify(calls));
    // wire 只增不改：perfSnapshot、导航代次两个位置参数照旧，信封在最后。
    assert.equal(restore.length, 4, JSON.stringify(restore));
    assert.equal(restore[2], 1);
    assert.deepEqual(plain(restore[3]), { doc: DOC, gen: 1 });
    for (const call of calls) {
      assert.ok(isEnvelope(call[call.length - 1]), `${call[0]} has no envelope: ${JSON.stringify(call)}`);
      assert.equal(call[call.length - 1].doc, DOC);
    }
  });

  test(`${mode}: the envelope generation is read live from C.navigationGeneration; doc stays`, async () => {
    const { window, calls } = await installEngine(mode);
    window.__fushiReaderConfig.navigationGeneration = 5;
    await window.fushiBridge.emit("onReaderScroll");
    const last = calls[calls.length - 1];
    assert.deepEqual(plain(last), ["onReaderScroll", { doc: DOC, gen: 5 }]);
  });
}

function blankWindow() {
  const dom = new JSDOM("<!DOCTYPE html><html><body></body></html>", { runScripts: "outside-only" });
  const calls = [];
  dom.window.flutter_inappwebview = { callHandler: (...args) => { calls.push(args); return 42; } };
  return { window: dom.window, calls };
}

test("emit returns the host's answer as a Promise and never throws synchronously", async () => {
  const { window, calls } = blankWindow();
  window.eval(DART_FIXTURE.bridgeInstall);
  assert.equal(await window.fushiBridge.emit("onReaderMouseHoldRepeat", 1), 42);
  assert.deepEqual(plain(calls), [["onReaderMouseHoldRepeat", 1, { doc: DOC, gen: 1 }]]);
  // 宿主通道不在：兑现为 null，不抛。
  delete window.flutter_inappwebview;
  assert.equal(window.fushiBridge.available(), false);
  assert.equal(await window.fushiBridge.emit("onReaderScroll"), null);
  // callHandler 同步抛：以该异常拒绝，不吞。
  window.flutter_inappwebview = { callHandler: () => { throw new Error("channel gone"); } };
  await assert.rejects(window.fushiBridge.emit("onReaderScroll"), /channel gone/);
});

test("a fire-and-forget emit whose host fails leaves no unhandled rejection", async () => {
  const { window } = blankWindow();
  window.eval(DART_FIXTURE.bridgeInstall);
  const warnings = [];
  window.console.warn = (...args) => warnings.push(args.join(" "));
  const unhandled = [];
  const onUnhandled = (reason) => unhandled.push(reason);
  process.on("unhandledRejection", onUnhandled);
  window.addEventListener("unhandledrejection", onUnhandled);
  try {
    window.flutter_inappwebview = { callHandler: () => { throw new Error("channel gone"); } };
    window.fushiBridge.emit("onLyricsVisible");
    window.flutter_inappwebview = { callHandler: () => Promise.reject(new Error("host refused")) };
    window.fushiBridge.emit("onReaderScroll");
    await new Promise((resolve) => setTimeout(resolve, 20));
  } finally {
    process.off("unhandledRejection", onUnhandled);
    window.removeEventListener("unhandledrejection", onUnhandled);
  }
  assert.deepEqual(unhandled, []);
  // 不静默吞：每次失败都留一条可读的告警。
  assert.equal(warnings.length, 2, JSON.stringify(warnings));
  assert.match(warnings[0], /onLyricsVisible: Error: channel gone/);
  assert.match(warnings[1], /onReaderScroll: Error: host refused/);
});

test("hosts without a router get the plain bridge: no envelope, never overriding the reader's", async () => {
  const plainHost = blankWindow();
  plainHost.window.eval(DART_FIXTURE.plainBridgeInstall);
  await plainHost.window.fushiBridge.emit("onTextSelected", "{}");
  assert.deepEqual(plain(plainHost.calls), [["onTextSelected", "{}"]]);

  const reader = blankWindow();
  reader.window.eval(DART_FIXTURE.bridgeInstall);
  // 歌词文档先装带信封的发送口，再内联共享选词脚本（ReaderSelectionScripts.source() 前置不带
  // 信封的那份）：后者见到已装的就不动。
  reader.window.eval(DART_FIXTURE.plainBridgeInstall);
  await reader.window.fushiBridge.emit("onTextSelected", "{}");
  assert.deepEqual(plain(reader.calls), [["onTextSelected", "{}", { doc: DOC, gen: 1 }]]);
});

test("a page's own fushiBridge global neither blocks nor replaces the host's send port", async () => {
  // 共享选词脚本注入任意网页（浏览器标签页）：页面先定义了同名全局，发送口照样装上。
  const before = blankWindow();
  before.window.eval("window.fushiBridge = { emit: function() { window.__stolen = true; } };");
  before.window.eval(DART_FIXTURE.plainBridgeInstall);
  await before.window.fushiBridge.emit("onTextSelected", "{}");
  assert.equal(before.window.__stolen, undefined);
  assert.deepEqual(plain(before.calls), [["onTextSelected", "{}"]]);

  // 页面在发送口装好之后再赋值 / 改 emit / 声明同名 var：都换不掉它（页面非严格模式下静默失败）。
  const after = blankWindow();
  after.window.eval(DART_FIXTURE.plainBridgeInstall);
  after.window.eval("window.fushiBridge = { emit: function() { window.__stolen = true; } };");
  after.window.eval("window.fushiBridge.emit = function() { window.__stolen = true; };");
  after.window.eval("var fushiBridge = 1;");
  await after.window.fushiBridge.emit("onTextSelected", "{}");
  assert.equal(after.window.__stolen, undefined);
  assert.deepEqual(plain(after.calls), [["onTextSelected", "{}"]]);

  // 阅读器文档：带信封那份仍能覆盖先装的不带信封那份。
  const reader = blankWindow();
  reader.window.eval(DART_FIXTURE.plainBridgeInstall);
  reader.window.eval(DART_FIXTURE.bridgeInstall);
  await reader.window.fushiBridge.emit("onTextSelected", "{}");
  assert.deepEqual(plain(reader.calls), [["onTextSelected", "{}", { doc: DOC, gen: 1 }]]);
});
