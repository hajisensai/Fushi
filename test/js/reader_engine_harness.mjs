// 阅读器引擎（fushi/assets/reader_engine）的 jsdom 装配与安装工具。
//
// 不重写 Dart 的装配逻辑：装配结构、K 常量、Dart 提供的跨宿主片段、config 的全部键、
// boot 与装章注入批（ReaderInjectionBatch）的外壳都取自 Dart 产出的夹具
// fixtures/reader_engine_dart.json（fushi/test/reader/reader_engine_js_fixture_test.dart
// 核对它与 Dart 现状逐字一致）。这里只把夹具里的占位符换成引擎源码文件，再像 Dart 的
// `_onChapterLoadComplete` 那样一次求值整批注入。
import { readFileSync, readdirSync } from "node:fs";
import { JSDOM } from "jsdom";

export const ENGINE_DIR = new URL("../../fushi/assets/reader_engine/", import.meta.url);

export const DART_FIXTURE = JSON.parse(
  readFileSync(new URL("fixtures/reader_engine_dart.json", import.meta.url), "utf8"),
);

export const MODES = Object.keys(DART_FIXTURE.assembly);

export function readManifest() {
  return JSON.parse(readFileSync(new URL("manifest.json", ENGINE_DIR), "utf8"));
}

export function readEngineFile(name) {
  return readFileSync(new URL(`${name}.js`, ENGINE_DIR), "utf8");
}

export function engineFileNames() {
  return readdirSync(ENGINE_DIR)
    .filter((f) => f.endsWith(".js"))
    .map((f) => f.slice(0, -3));
}

/** Dart `ReaderEngineConstants.values`（夹具原样）。 */
export const ENGINE_CONSTANTS = DART_FIXTURE.constants;

/** 源码里引用到的全部 `K.<名>`。 */
export function referencedEngineConstants() {
  const names = new Set();
  for (const name of engineFileNames()) {
    for (const m of readEngineFile(name).matchAll(/\bK\.([A-Za-z_][A-Za-z0-9_]*)/g)) {
      names.add(m[1]);
    }
  }
  return names;
}

const FILE_PLACEHOLDER = /\/\*@reader-engine-file:([a-z_]+)\*\//g;

/**
 * Dart `ReaderEngineBundle.assemble(mode)` 的产物：夹具里的装配结构 + 引擎源码文件。
 * [modeFiles] 给出时替换该 mode 的模块表（测试构造坏 mode 用）。
 */
export function assembleEngine(mode, { modeFiles } = {}) {
  let skeleton = DART_FIXTURE.assembly[mode];
  if (!skeleton) throw new Error(`fixture has no assembly for mode "${mode}"`);
  if (modeFiles) {
    const head = "window.__fushiEngineModeModules = [\n";
    const start = skeleton.indexOf(head);
    const end = skeleton.indexOf("\n];\n", start);
    skeleton = skeleton.slice(0, start + head.length) +
      modeFiles.map((body) => `function(C, K) {\n${body}\n},`).join("\n") +
      skeleton.slice(end);
  }
  return skeleton.replace(FILE_PLACEHOLDER, (_, name) => readEngineFile(name));
}

/** Dart `ReaderEngineConfig.toJson()`（夹具里该 mode 的那份）+ 覆盖项。 */
export function engineConfig(mode, overrides = {}) {
  return { ...DART_FIXTURE.config[mode], ...overrides };
}

/** Dart `ReaderEngineBundle.boot(config)`：toJsLiteral 在 toJson 之后补 sentenceAudioCues。 */
export function engineBoot(config) {
  const literal = JSON.stringify({ sentenceAudioCues: null, ...config });
  return DART_FIXTURE.boot.replace("/*@config*/", () => literal);
}

/** Dart `ReaderInjectionBatch(segments).script`：只保留给出的段，顺序按 Dart 的段表。 */
export function injectionBatch(segments) {
  let script = DART_FIXTURE.batch;
  for (const m of [...DART_FIXTURE.batch.matchAll(/try \{ \(function\(deferred\) \{\n\/\*@segment:(\w+)\*\/\n\}\)\(deferredFor\("\w+"\)\); ok\["\w+"\] = true; \} catch \(e\) \{ fail\("\w+", e\); \}\n/g)]) {
    const id = m[1];
    script = id in segments
      ? script.replace(`/*@segment:${id}*/`, () => segments[id])
      : script.replace(m[0], "");
  }
  return script;
}

const CHAPTER_BODY = "<p>吾輩は猫である。名前はまだ無い。</p><p>どこで生れたかとんと見当がつかぬ。</p>";

/**
 * 建一个已加载完的章节文档，像装章那样一次求值注入批（引擎 + boot + [segments] 里的
 * 其余段，第一段照 Dart 装好带信封的事件发送口）。返回 `{ dom, window, calls, errors, result, dispose }`（结束时调用 dispose 释放章节）：
 * calls 是经 `fushiBridge.emit` → `callHandler` 发给 Dart 的全部消息（`[name, ...args, 信封]`），errors 是求值本身抛出的异常（注入批把每段的异常
 * 都接住并回报，正常应为空），result 是 evaluate 的返回值（各段成败表）。
 */
export async function installEngine(
  mode,
  { config = {}, body = CHAPTER_BODY, modeFiles, segments = {}, beforeInstall } = {},
) {
  const dom = new JSDOM(`<!DOCTYPE html><html><head></head><body>${body}</body></html>`, {
    runScripts: "outside-only",
    pretendToBeVisual: true,
    url: "https://fushi.local/epub/OEBPS/ch1.xhtml",
  });
  const { window } = dom;
  // 真机上引擎在 onLoadStop 之后注入：文档已 complete。
  if (window.document.readyState !== "complete") {
    await new Promise((resolve) => window.addEventListener("load", resolve, { once: true }));
  }
  // jsdom 的 close 会先清空 body，再销毁 document。仍订阅 body 的观察器会在
  // 之后的微任务里收到这次清空，并给已销毁的窗口安排新一帧。随章节一起退订。
  const observers = new Set();
  window.MutationObserver = class extends window.MutationObserver {
    observe(...args) {
      super.observe(...args);
      observers.add(this);
    }
    disconnect() {
      super.disconnect();
      observers.delete(this);
    }
  };
  function dispose() {
    for (const observer of observers) observer.disconnect();
    window.close();
  }
  const calls = [];
  window.flutter_inappwebview = {
    callHandler: (...args) => {
      calls.push(args);
      return Promise.resolve(null);
    },
  };
  // jsdom 没有 FontFaceSet；引擎在恢复前等 `document.fonts.ready`。
  if (!window.document.fonts) {
    Object.defineProperty(window.document, "fonts", { value: { ready: Promise.resolve() } });
  }
  // jsdom 不做布局、没有滚动：滚动调用成为无副作用的空操作。
  window.scrollTo = () => {};
  window.scrollBy = () => {};
  const zeroRect = () => ({ x: 0, y: 0, top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0 });
  if (!window.Range.prototype.getClientRects) window.Range.prototype.getClientRects = () => [];
  if (!window.Range.prototype.getBoundingClientRect) window.Range.prototype.getBoundingClientRect = zeroRect;
  // 原生 console 噪音不进测试输出（错误另由 errors 断言）。
  window.console.log = () => {};
  window.console.warn = () => {};
  window.console.error = () => {};
  // 求值注入批之前对窗口做的准备（挂计数器等）。
  if (beforeInstall) beforeInstall(window);
  const errors = [];
  let result = null;
  const C = engineConfig(mode, config);
  try {
    result = JSON.parse(window.eval(injectionBatch({
      bridge: DART_FIXTURE.bridgeInstall,
      engine: assembleEngine(mode, { modeFiles }),
      boot: engineBoot(C),
      ...segments,
    })));
  } catch (e) {
    errors.push(e);
  }
  // 等初次恢复回执（onRestoreComplete / onRestoreFailed），最多 2 秒。
  const settled = () => calls.some((c) => c[0] === "onRestoreComplete" || c[0] === "onRestoreFailed");
  for (let waited = 0; !settled() && waited < 2000; waited += 20) {
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  return { dom, window, calls, errors, result, dispose };
}
