// 阅读器引擎（fushi/assets/reader_engine）的 jsdom 装配与安装工具。
//
// 按与 Dart `ReaderEngineBundle.assemble` 相同的清单（manifest.json）与相同的结构装配
// 引擎，再像 Dart 的 `_onChapterLoadComplete` 那样一次求值「引擎 + boot」。Dart 侧的
// 跨宿主片段（host）在这里换成空函数，K 用下面的固定值——K 的键集合由
// `referencedEngineConstants` 从源码里收，测试断言这里覆盖了全部被引用的键。
import { readFileSync, readdirSync } from "node:fs";
import { JSDOM } from "jsdom";

export const ENGINE_DIR = new URL("../../fushi/assets/reader_engine/", import.meta.url);

export const MODES = ["paginated", "continuous", "vn"];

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

// Dart `ReaderEngineConstants.values` 的测试替身（值只需合理，键必须齐）。
export const TEST_CONSTANTS = {
  viewportContent: "width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no",
  imageWidthRatio: 0.95,
  bottomOverlapPx: 22,
  trailingSpacerHeightCss: "calc(0vh + 22px)",
  trailingSpacerWidthCss: "0",
  continuousOffAxisTan: 2.1445,
  continuousPanAssistMinMainPx: 8,
  continuousPanAssistSettleMs: 48,
  continuousPanAssistFlingDecayPerMs: 0.998,
  continuousPanAssistFlingMinVelocity: 0.05,
  continuousPanAssistFlingMaxVelocity: 8,
  continuousTurnPullPx: 72,
  tapSlopPx: 10,
  longPressDelayMs: 400,
  seamlessPromoteHysteresisPx: 24,
  seamlessTapSlopPx: 12,
  seamlessChapterHostTag: "fushi-seamless-chapter",
  pageTurnMaxAnimatedDistance: 1,
  pageTurnFollowCommitFraction: 0.25,
  pageTurnFollowFlingVelocity: 0.6,
};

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

/** 与 Dart `ReaderEngineBundle.assemble` 同构的装配。 */
export function assembleEngine(mode, { modeFiles } = {}) {
  const manifest = readManifest();
  const lines = [];
  lines.push(`window.__fushiEngineK = ${JSON.stringify(TEST_CONSTANTS)};`);
  lines.push("window.__fushiEngineHost = {");
  for (const name of manifest.host) lines.push(`${JSON.stringify(name)}: function() {},`);
  lines.push("};");
  lines.push("window.__fushiEngineModules = {");
  for (const name of manifest.modules) {
    lines.push(`${JSON.stringify(name)}: function(C, K) {`, readEngineFile(name), "},");
  }
  lines.push("};");
  lines.push("window.__fushiEngineModeModules = [");
  for (const body of modeFiles ?? manifest.modes[mode].map(readEngineFile)) {
    lines.push("function(C, K) {", body, "},");
  }
  lines.push("];");
  lines.push(readEngineFile(manifest.entry));
  return lines.join("\n");
}

/** 一份完整的引擎 config（Dart `ReaderEngineConfig.toJson` 的全部键）。 */
export function engineConfig(mode, overrides = {}) {
  return {
    navigationGeneration: 1,
    documentId: "doc-1",
    viewMode: mode,
    vnClickAdvance: true,
    scanNonJapaneseText: false,
    hoverAutoLookup: false,
    hoverKey: "shiftKey",
    hostHoverLookup: false,
    highlightOnTap: true,
    showChrome: true,
    debugLogging: false,
    swipeDistThreshold: 50,
    swipeFastDistThreshold: 20,
    swipeFastVelocity: 300,
    wheelGestureQuietMs: 120,
    continuousTurnPullPx: 72,
    continuousTurnPinMidGesture: false,
    pageTurnAnimation: "none",
    pageTurnDurationMs: 0,
    pageTurnFollowDrag: false,
    furiganaMode: "show",
    caretColor: "rgba(255,138,0,0.98)",
    caretInsetTop: 0,
    caretInsetBottom: 0,
    initialProgress: 0,
    initialCharOffset: -1,
    initialCharOffsetEnd: -1,
    initialFragment: null,
    chromeTopInset: 0,
    chromeBottomInset: 0,
    dartPageWidth: 400,
    dartPageHeight: 700,
    marginTop: 0,
    marginBottom: 0,
    marginLeft: 0,
    marginRight: 0,
    blurImages: false,
    revealedKeys: [],
    perfTraceEnabled: false,
    vnRevealSpeed: 0,
    vnScreenMode: "fill",
    vnSentencesPerScreen: 1,
    vnPreserveDialogue: true,
    vnMergeCrossScreenSentenceAudioCues: false,
    audiobookLineAlignFollow: false,
    seamlessChapters: false,
    seamlessChapterIndex: 0,
    seamlessChapterOrder: [],
    sentenceAudioCues: null,
    ...overrides,
  };
}

const CHAPTER_BODY = "<p>吾輩は猫である。名前はまだ無い。</p><p>どこで生れたかとんと見当がつかぬ。</p>";

/**
 * 建一个已加载完的章节文档，装上引擎并执行 boot（同一次 eval）。
 * 返回 `{ dom, window, calls, errors }`：calls 是经 `callHandler` 发给 Dart 的全部消息
 * （`[name, ...args]`），errors 是 eval 抛出的异常。
 */
export async function installEngine(mode, { config = {}, body = CHAPTER_BODY, modeFiles } = {}) {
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
  const errors = [];
  const C = engineConfig(mode, config);
  try {
    window.eval(
      assembleEngine(mode, { modeFiles }) +
        `\nwindow.__fushiReaderConfig = ${JSON.stringify(C)};` +
        "window.__fushiEngine.install(window.__fushiReaderConfig);",
    );
  } catch (e) {
    errors.push(e);
  }
  // 等初次恢复回执（onRestoreComplete / onRestoreFailed），最多 2 秒。
  const settled = () => calls.some((c) => c[0] === "onRestoreComplete" || c[0] === "onRestoreFailed");
  for (let waited = 0; !settled() && waited < 2000; waited += 20) {
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  return { dom, window, calls, errors };
}
