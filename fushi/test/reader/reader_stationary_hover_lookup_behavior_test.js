'use strict';
// Issue #6274：小说（分页 paginated、连续滚动 continuous、视觉小说 vn 三种阅读模式）
// 鼠标停住再按查词修饰键（Shift / Ctrl / Alt）就地查词；同一位置重复按 / 连按不重复查；
// 鼠标离开视口 / 失焦后不误查；翻页 / 滚动 / VN 切屏 / 关弹窗时鼠标没动，原地再按要查到
// 现在压着的字；键盘光标（caret）模式扩选不受影响。
// Run from any cwd: node <path>/reader_stationary_hover_lookup_behavior_test.js
const assert = require('node:assert/strict');
const vm = require('node:vm');
const { engineFile, engineFiles } = require('../helpers/reader_engine_js.cjs');
const { installEventBridge } = require('../helpers/webview_event_bridge_fake.js');

const selectionSrc = engineFile('selection');
const coreAndModesSrc = engineFiles('core', 'mode_paginated', 'mode_continuous');
const vnSrc = engineFile('mode_vn');

function extractMethod(source, name, occurrence = 0) {
  const marker = `  ${name}: function(`;
  let start = -1;
  for (let i = 0; i <= occurrence; i++) start = source.indexOf(marker, start + 1);
  assert(start >= 0, `missing production method ${name} #${occurrence}`);
  const lineEnd = source.indexOf('\n', start);
  const line = source.slice(start, lineEnd).replace(/,\s*$/, '');
  if (line.endsWith('}')) return line.slice(`  ${name}: `.length);
  const end = source.indexOf('\n  }', start);
  assert(end > start, `missing end of ${name}`);
  return source.slice(start + `  ${name}: `.length, end + 4);
}

function createDocAndWindow(opts = {}) {
  const docListeners = {};
  const winListeners = {};
  const frames = [];
  const calls = { select: [], handler: [] };
  let resolveAck = null;

  const doc = {
    activeElement: null,
    addEventListener(type, fn) {
      (docListeners[type] ||= []).push(fn);
    },
    createElement(tag) {
      return {
        nodeType: 1,
        tagName: String(tag).toUpperCase(),
        className: '',
        children: [],
        appendChild(c) { this.children.push(c); return c; },
      };
    },
  };

  const win = {
    innerWidth: 800,
    innerHeight: 600,
    scrollX: 0,
    scrollY: 0,
    __fushiHostHoverLookup: !!opts.hostLeg,
    __hoverAutoLookup: !!opts.auto,
    __fushiHoverKey: opts.hoverKey || 'shiftKey',
    __fushiHoverKeyName: opts.hoverKeyName,
    __fushiTapGate: { chrome: true, lookup: true, maxLen: 400 },
    fushiCaret: { active: false },
    addEventListener(type, fn) {
      (winListeners[type] ||= []).push(fn);
    },
    getSelection: () => null,
    getComputedStyle: () => ({ writingMode: 'horizontal-tb' }),
    flutter_inappwebview: {
      callHandler(name, ...args) {
        calls.handler.push([name, ...args]);
        return Promise.resolve(null);
      },
    },
  };
  installEventBridge(win);

  const sandbox = vm.createContext({
    window: win,
    document: doc,
    Node: { ELEMENT_NODE: 1, TEXT_NODE: 3 },
    NodeFilter: { SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2, FILTER_SKIP: 3 },
    CSS: { highlights: { set() {}, delete() {} } },
    Highlight: function() {},
    requestAnimationFrame: (fn) => { frames.push(fn); return frames.length; },
    console,
    Date,
    Math,
  });

  vm.runInContext(selectionSrc, sandbox, { filename: 'selection.js' }); // NOSONAR

  // Wrap selectText to observe lookups deterministically while keeping real
  // selection.clearSelection / clearSelectionOnViewportChange intact.
  const realSelection = win.fushiSelection;
  realSelection.hideSelectionHandles = () => {};
  realSelection.clearSelectionRubyHighlights = () => {};
  realSelection.clearHighlightWrappers = () => {};
  realSelection.textSelectedSeq = 0;
  realSelection.lastTextSelectedAck = null;
  realSelection.selectText = function(x, y, maxLen, fromHover) {
    calls.select.push([x, y, maxLen, fromHover]);
    if (opts.noAck) return 'word';
    this.textSelectedSeq++;
    this.lastTextSelectedAck = new Promise((r) => { resolveAck = r; });
    return 'word';
  };

  win.__fushiInstallHoverLookup();

  function fireDoc(type, ev = {}) {
    for (const fn of (docListeners[type] || [])) fn(ev);
  }
  function fireWin(type, ev = {}) {
    for (const fn of (winListeners[type] || [])) fn(ev);
  }
  function move(x, y, mods = {}) {
    fireDoc('mousemove', {
      clientX: x,
      clientY: y,
      shiftKey: !!mods.shiftKey,
      ctrlKey: !!mods.ctrlKey,
      altKey: !!mods.altKey,
      metaKey: !!mods.metaKey,
    });
  }
  function keydown(key, extra = {}) {
    fireDoc('keydown', {
      key,
      repeat: !!extra.repeat,
      isComposing: !!extra.isComposing,
      shiftKey: extra.shiftKey ?? (key === 'Shift'),
      ctrlKey: extra.ctrlKey ?? (key === 'Control'),
      altKey: extra.altKey ?? (key === 'Alt'),
      metaKey: extra.metaKey ?? (key === 'Meta'),
      target: extra.target || null,
    });
  }
  function flushFrames() {
    const list = frames.splice(0);
    for (const fn of list) fn();
    return list.length;
  }
  async function ack() {
    if (!resolveAck) return;
    const r = resolveAck;
    resolveAck = null;
    r(null);
    await Promise.resolve();
    await Promise.resolve();
  }

  return { win, doc, sandbox, calls, fireDoc, fireWin, move, keydown, flushFrames, ack };
}

async function testStationaryLookupAndDedup() {
  // 1) 鼠标先停在字上（未按 Shift），再按 Shift → 就地查词一次；同位置连按 / repeat / 微抖不重复查。
  const h = createDocAndWindow();
  h.move(120, 80, { shiftKey: false });
  h.flushFrames();
  assert.deepEqual(h.calls.select, [], 'moving without Shift must not look up');

  h.keydown('Shift');
  h.flushFrames();
  assert.deepEqual(h.calls.select, [[120, 80, 400, true]],
    'pressing Shift over stationary pointer must look up at last pointer position');
  await h.ack();

  // repeat: true must not re-lookup
  h.keydown('Shift', { repeat: true });
  h.flushFrames();
  assert.equal(h.calls.select.length, 1, 'auto-repeat Shift keydown must not duplicate lookup');

  // releasing & pressing Shift again at exact same position must not duplicate lookup
  h.keydown('Shift');
  h.flushFrames();
  assert.equal(h.calls.select.length, 1, 'pressing Shift again at same position must not duplicate lookup');

  // host fallback trigger at exact same position must also deduplicate
  assert.equal(typeof h.win.__fushiTriggerHoverLookup, 'function',
    'must expose __fushiTriggerHoverLookup for Flutter-focused host path');
  assert.equal(h.win.__fushiTriggerHoverLookup(), false,
    'host trigger at already-looked-up position must deduplicate');
  h.flushFrames();
  assert.equal(h.calls.select.length, 1);

  // tiny jitter (< 8px) with Shift held must not duplicate lookup
  h.move(122, 81, { shiftKey: true });
  h.flushFrames();
  assert.equal(h.calls.select.length, 1, 'jitter < 8px after Shift lookup must not duplicate');

  // moving to a new word without Shift, then pressing Shift -> looks up new position
  h.move(260, 140, { shiftKey: false });
  h.keydown('Shift');
  h.flushFrames();
  assert.equal(h.calls.select.length, 2);
  assert.deepEqual(h.calls.select[1], [260, 140, 400, true]);
  await h.ack();
}

async function testHostTriggerWhenFlutterFocused() {
  // 2) 非 macOS 平台焦点在 Flutter（DOM 收不到 keydown）：宿主调 __fushiTriggerHoverLookup 就地查一次。
  const h = createDocAndWindow();
  h.move(180, 220, { shiftKey: false });
  assert.equal(h.win.__fushiTriggerHoverLookup(), true);
  h.flushFrames();
  assert.deepEqual(h.calls.select, [[180, 220, 400, true]]);
  await h.ack();

  // 同一位置再次由宿主触发不重复查
  assert.equal(h.win.__fushiTriggerHoverLookup(), false);
  h.flushFrames();
  assert.equal(h.calls.select.length, 1);
}

async function testConfigurableModifiersAndCombos() {
  // 3) 支持 Alt / Ctrl 配置，组合键和输入框不误查。
  const alt = createDocAndWindow({ hoverKey: 'altKey', hoverKeyName: 'Alt' });
  alt.move(100, 100);
  alt.keydown('Shift');
  alt.flushFrames();
  assert.equal(alt.calls.select.length, 0, 'Shift must not trigger when modifier is Alt');
  // Ctrl+Alt combo must not trigger
  alt.keydown('Alt', { ctrlKey: true, altKey: true });
  alt.flushFrames();
  assert.equal(alt.calls.select.length, 0, 'Ctrl+Alt combo must not trigger lookup');
  alt.keydown('Alt');
  alt.flushFrames();
  assert.deepEqual(alt.calls.select, [[100, 100, 400, true]]);
  await alt.ack();

  const ctrl = createDocAndWindow({ hoverKey: 'ctrlKey' }); // derives Control from ctrlKey
  ctrl.move(140, 90);
  ctrl.keydown('Control');
  ctrl.flushFrames();
  assert.deepEqual(ctrl.calls.select, [[140, 90, 400, true]]);
  await ctrl.ack();

  // Editable target must not trigger
  const ed = createDocAndWindow();
  ed.move(100, 100);
  ed.keydown('Shift', { target: { nodeType: 1, tagName: 'INPUT', parentElement: null } });
  ed.flushFrames();
  assert.equal(ed.calls.select.length, 0, 'Shift inside INPUT must not trigger lookup');
}

async function testPointerInvalidationLeaveBlur() {
  // 4) mouseleave / mouseout(relatedTarget=null) / blur 使坐标失效，不误查。
  for (const invalidate of [
    (h) => h.fireDoc('mouseleave', {}),
    (h) => h.fireDoc('mouseout', { relatedTarget: null }),
    (h) => h.fireWin('blur', {}),
  ]) {
    const h = createDocAndWindow();
    h.move(100, 100);
    invalidate(h);
    h.keydown('Shift');
    assert.equal(h.win.__fushiTriggerHoverLookup(), false);
    h.flushFrames();
    assert.equal(h.calls.select.length, 0, 'must not look up after pointer leaves / window blurs');
  }
}

async function testCaretModeSelectionUnaffected() {
  // 5) 键盘光标模式（caret）激活时，按下 Shift（准备 Shift+方向键扩选）完全不触发查词。
  const h = createDocAndWindow();
  h.move(150, 150);
  h.win.fushiCaret.active = true;

  h.keydown('Shift');
  assert.equal(h.win.__fushiTriggerHoverLookup(), false);
  h.flushFrames();
  assert.equal(h.calls.select.length, 0, 'caret active must block stationary Shift lookup');

  // 退出 caret 模式后，停住再按 Shift 恢复正常。
  h.win.fushiCaret.active = false;
  h.keydown('Shift');
  h.flushFrames();
  assert.deepEqual(h.calls.select, [[150, 150, 400, true]]);
  await h.ack();
}

async function testHostLegYields() {
  // 6) macOS（hostLeg=true）时 JS 腿不触发。
  const h = createDocAndWindow({ hostLeg: true });
  h.move(100, 100);
  h.keydown('Shift');
  assert.equal(h.win.__fushiTriggerHoverLookup(), false);
  h.flushFrames();
  assert.equal(h.calls.select.length, 0);
}

async function testPaginatedMode() {
  // 7) 小说分页模式（paginated）：翻页（真实 _setPagePositionNow → _clearSelectionOnViewportChange）
  //    后鼠标不动，按 Shift 在同一坐标查新页上的字。
  const h = createDocAndWindow();
  let pagePos = 0;
  const reader = h.win.fushiReader = {
    getPagePosition: () => pagePos,
    assignPagePosition: (_ctx, pos) => { pagePos = pos; },
  };
  reader._clearSelectionOnViewportChange = vm.runInContext(
    `(${extractMethod(coreAndModesSrc, '_clearSelectionOnViewportChange')})`,
    h.sandbox,
  );
  reader._setPagePositionNow = vm.runInContext(
    `(${extractMethod(coreAndModesSrc, '_setPagePositionNow')})`,
    h.sandbox,
  );

  // 第 1 页：停住按 Shift 查词
  h.move(110, 90);
  h.keydown('Shift');
  h.flushFrames();
  assert.deepEqual(h.calls.select, [[110, 90, 400, true]]);
  await h.ack();

  // 翻到第 2 页：鼠标没动，视口坐标照样有效，下面换了新字——原地按 Shift 必须查到它
  reader._setPagePositionNow({ physicalMaxScroll: 2400 }, 800);
  h.keydown('Shift');
  assert.equal(h.win.__fushiTriggerHoverLookup(), false, 'same position after the turn is deduplicated');
  h.flushFrames();
  assert.deepEqual(h.calls.select.slice(1), [[110, 90, 400, true]],
    'paginated page turn keeps the pointer: Shift looks up the new content under it');
  await h.ack();
}

async function testContinuousMode() {
  // 8) 小说连续滚动模式（continuous）：scroll / _onContinuousViewportScroll 后鼠标不动，按
  //    Shift 在同一坐标查滚过来的字。
  const h = createDocAndWindow();
  let scrollPos = 0;
  const reader = h.win.fushiReader = {
    __selectionViewportScroll: 0,
    _reanchorPending: false,
    _geometryHoldValid: () => false,
    _readContinuousScroll: () => scrollPos,
    _noteEinkScroll() {},
  };
  reader._clearSelectionOnViewportChange = vm.runInContext(
    `(${extractMethod(coreAndModesSrc, '_clearSelectionOnViewportChange')})`,
    h.sandbox,
  );
  reader._onContinuousViewportScroll = vm.runInContext(
    `(${extractMethod(coreAndModesSrc, '_onContinuousViewportScroll')})`,
    h.sandbox,
  );

  h.move(200, 120);
  h.keydown('Shift');
  h.flushFrames();
  assert.deepEqual(h.calls.select, [[200, 120, 400, true]]);
  await h.ack();

  // 原生滚轮/拖动滚动
  scrollPos = 350;
  reader._onContinuousViewportScroll();
  h.keydown('Shift');
  h.flushFrames();
  assert.deepEqual(h.calls.select.slice(1), [[200, 120, 400, true]],
    'continuous scroll keeps the pointer: Shift looks up the new content under it');
  await h.ack();

  // DOM scroll 事件本身同口径（包括歌词容器等）
  h.fireDoc('scroll', {});
  h.keydown('Shift');
  h.flushFrames();
  assert.equal(h.calls.select.length, 3, 'DOM scroll event resets only the dedup anchor');
  await h.ack();

  // 还在滚：查词已入队，同一帧里 scroll 先于 rAF 到。照样查一次，不许丢。
  h.fireDoc('scroll', {});
  h.keydown('Shift');
  h.fireDoc('scroll', {});
  h.flushFrames();
  assert.equal(h.calls.select.length, 4, 'a lookup queued while scrolling survives the scroll');
  await h.ack();

  // 鼠标离开才取消已入队的查词。
  h.fireDoc('scroll', {});
  h.keydown('Shift');
  h.fireDoc('mouseleave', {});
  h.flushFrames();
  assert.equal(h.calls.select.length, 4, 'leaving the page cancels the queued lookup');
}

async function testVisualNovelMode() {
  // 9) 小说视觉小说模式（vn）：切屏（真实 renderScreen）后鼠标不动，按 Shift 查新屏上的字。
  const h = createDocAndWindow();
  const screenEl = {
    scrollTop: 0,
    scrollLeft: 0,
    children: [],
    replaceChildren() { this.children = []; },
    appendChild(c) { this.children.push(c); return c; },
  };
  const vnReader = h.win.fushiReader = {
    screens: [
      { render: () => ({ nodeType: 1, text: 'screen0' }) },
      { render: () => ({ nodeType: 1, text: 'screen1' }) },
    ],
    currentScreenIndex: 0,
    screen: screenEl,
    revealSpeed: 0,
    revealComplete: true,
    clearRevealTimer() {},
    clearRevealRange() {},
    clearCurrentSentenceAudioScreenTargets() {},
    confirmScreenFits: () => true,
    prewrapScreenSentenceAudioCues() {},
    _updateScreenScrollable() {},
    centerScreenInk() {},
    setupReaderImages() {},
    buildNodeOffsets() {},
    applyCurrentScreenHighlights() {},
    refreshSentenceAudioCuePresentation() {},
    reportTextLeadsScreenCues() {},
    applyActiveSelectorCue() {},
  };
  vnReader.renderScreen = vm.runInContext(
    `(${extractMethod(vnSrc, 'renderScreen')})`,
    h.sandbox,
  );

  // 第 0 屏停住按 Shift 查词
  h.move(160, 260);
  h.keydown('Shift');
  h.flushFrames();
  assert.deepEqual(h.calls.select, [[160, 260, 400, true]]);
  await h.ack();

  // 切到第 1 屏：鼠标没动，原地按 Shift 查新屏
  vnReader.renderScreen(1, true);
  h.keydown('Shift');
  h.flushFrames();
  assert.deepEqual(h.calls.select.slice(1), [[160, 260, 400, true]],
    'VN screen switch keeps the pointer: Shift looks up the new screen');
  await h.ack();
}

async function testViewportChangeKeepsQueuedLookup() {
  // 10) 翻页 / 滚动时那次悬停查词还没发出：它记的是视口坐标，鼠标还在那里，照常查新内容。
  const h = createDocAndWindow();
  h.move(110, 90, { shiftKey: true });
  h.win.__fushiResetHoverAnchor();
  h.flushFrames();
  assert.deepEqual(h.calls.select, [[110, 90, 400, true]],
    'a queued lookup survives the content change');
}

async function testPopupSession() {
  // 11) 弹窗开关一轮（宿主通知的真实顺序）：遮罩盖上 = 鼠标离开本页；关窗复位锚并报回位置。
  const h = createDocAndWindow();
  h.move(150, 150);
  h.keydown('Shift');
  h.flushFrames();
  await h.ack();
  assert.equal(h.calls.select.length, 1);

  // 遮罩盖上来。WebView2 的 mousemove 按帧对齐，可能比「离开」通知晚到：不得复活位置。
  h.win.__fushiHoverPointerLeft();
  h.move(152, 150);
  h.keydown('Shift');
  assert.equal(h.win.__fushiTriggerHoverLookup(), false);
  h.flushFrames();
  assert.equal(h.calls.select.length, 1, 'covered page must not look up at the stale position');

  // 宿主从遮罩转来一次查词：只推进去重锚，不冒充鼠标位置。
  h.win.__fushiSyncHoverAnchor(400, 300);

  // 弹窗关掉：鼠标没动，同一个词原地再按 Shift 要能重查。
  h.win.__fushiResetHoverAnchor();
  h.win.__fushiHoverPointerEntered(150, 150);
  h.keydown('Shift');
  h.flushFrames();
  assert.deepEqual(h.calls.select.slice(1), [[150, 150, 400, true]],
    'same word is looked up again after the popup closes');
  await h.ack();
  assert.equal(h.win.__fushiTriggerHoverLookup(), false, 'and is deduplicated again');
}

(async () => {
  await testStationaryLookupAndDedup();
  await testHostTriggerWhenFlutterFocused();
  await testConfigurableModifiersAndCombos();
  await testPointerInvalidationLeaveBlur();
  await testCaretModeSelectionUnaffected();
  await testHostLegYields();
  await testPaginatedMode();
  await testContinuousMode();
  await testVisualNovelMode();
  await testViewportChangeKeepsQueuedLookup();
  await testPopupSession();
  console.log('OK 11 reader stationary hover scenarios (paginated/continuous/vn)');
})().catch((err) => {
  console.error(err && err.stack || err);
  process.exit(1);
});
