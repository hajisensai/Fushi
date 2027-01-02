// TODO-553 behavior test: paged-mode touch swipe must turn the page.
//
// Regression context: commit 890378f19 folded touch into the pointer drag state
// machine (the pointerdown gate changed from `e.pointerType !== 'mouse'` to
// `_fushiReaderPointerPrimaryButton(e)`, which returns true for touch). In PAGED
// mode that routed touch into the native-text-start suppression path: a >6px
// pointermove cleared `hasStart`, and touchend was swallowed, so the
// touchstart/touchend -> _gestureEnd -> onSwipe page-turn never fired. This test
// EXECUTES the real reader event handlers (extracted verbatim from
// install.js) against a fake DOM and asserts that a paged-mode
// horizontal touch drag emits onSwipe FROM the touchend path, while pointerup
// stays silent. Reverting the TODO-553 fix turns this red.
//
// Source-of-truth detail (the previous false-green): every onSwipe is tagged
// `<direction>@<dispatch event>`. The fake document exposes caretRangeFromPoint
// returning a TEXT_NODE range, so the finger is a real "text hit". In PAGED mode
// _fushiReaderMouseDragStartAllowed then evaluates
// `return !_fushiReaderCaretRangeAtPoint(...)` = `return !range` = FALSE -- the
// native-text-suppression path -- so the fix keeps touch OUT of the pointer drag
// machine and the swipe MUST come from touchend (`left@touchend`). The
// regression drives the pointer machine and (when it fires) emits from pointerup
// (`left@pointerup`); under this body-text caret it loses the swipe entirely
// (`[]`). Without the caret the helper returned null, `!null` = true, and BOTH
// versions emitted a bare `left`, so an assertion that ignored the source went
// green either way -- that was the masked regression.
//
// Run: node fushi/test/reader/reader_paged_touch_swipe_behavior_test.js
// (also driven from reader_paged_touch_swipe_behavior_test.dart so it executes
//  inside `flutter test`).

const assert = require('assert');
const vm = require('vm');
const { readPayload } = require('./reader_harness_support.js');


const { engineFile } = require('../helpers/reader_engine_js.cjs');
const { installEventBridge } = require('../helpers/webview_event_bridge_fake.js');
const source = engineFile('install');

// The handler slice installs the link interceptor alongside the gestures.
// Use the engine module itself so click listeners run in production order.
const linkInterceptor = engineFile('link_interceptor');
const sliceStart = source.indexOf('  // 手势层不读 C.viewMode');
assert.ok(sliceStart >= 0, 'missing handler slice start marker');
const sliceEndMarker = '// 非左键';
const sliceEnd = source.indexOf(sliceEndMarker, sliceStart);
assert.ok(sliceEnd > sliceStart, 'missing handler slice end marker');
const rawSlice = source.substring(sliceStart, sliceEnd);

// [opts] (GitHub #3088 tap-lookup toggle cases; omitted = the original paged
// harness, byte-for-byte the same fakes):
//   vnMode / vnClickAdvance -- VN view mode with "tap blank to advance";
//   highlightOnTap          -- the tap-gate mirror's `lookup` half;
//   showChrome              -- whether the docked bars are expanded;
//   glyphHit                -- the finger lands INSIDE a real glyph box (caret
//                              range with text + a char rect covering the
//                              point), so `_fushiVnTapIsBlank` says "text";
//   selection               -- install a `window.fushiSelection` stub that
//                              records JS-side direct selectText calls.
function makeHarness(continuousMode, opts) {
  opts = opts || {};
  const handlers = {};
  const vnBlankTaps = [];
  const selects = [];
  // Each onSwipe is recorded as `<direction>@<dispatch event type>` so the test
  // can prove WHICH path fired it. In paged mode the finger lands on body text,
  // so the fixed reader emits the swipe from touchend -> _gestureEnd (recorded
  // `left@touchend`) and pointerup stays silent. The 890378f19 regression
  // instead drives the pointer drag machine and would emit from pointerup
  // (`left@pointerup`) -- distinguishing the source is what catches the bug.
  const swipes = [];
  const taps = [];
  let currentDispatch = null;

  // Controllable clock so tests can model gesture DURATION (hence velocity):
  // _gestureEnd computes `velocity = absDx / elapsed * 1000`. With the real Date
  // every synchronous dispatch has elapsed≈0 → velocity≈infinity, which would
  // make the fast-swipe path fire for any absDx>=fastDist and make a "slow short
  // drag = dead zone" case untestable. advance(ms) between touchstart and
  // touchend sets `elapsed`, so a slow drift stays below the 900px/s fast gate.
  let clockMs = 1000;
  function FakeDate() {}
  FakeDate.now = function () { return clockMs; };

  const body = { writingMode: 'horizontal-tb' };
  const fakeElement = {
    tagName: 'P',
    src: null,
    closest() { return null; },
    setPointerCapture() {},
  };

  const documentElementClassList = {
    _set: new Set(),
    toggle(name, on) { if (on) { this._set.add(name); } else { this._set.delete(name); } },
  };

  // A range whose startContainer is a real TEXT_NODE: models the finger landing
  // on actual reader body text. _fushiReaderCaretRangeAtPoint returns it, so in
  // PAGED mode _fushiReaderMouseDragStartAllowed evaluates
  // `return !_fushiReaderCaretRangeAtPoint(...)` = `return !range` = FALSE
  // (the native-text-suppression path) -- exactly like real reader body text,
  // so paged-mode touch stays OUT of the pointer drag machine. WITHOUT this
  // caret the helper would return null, `!null` = true, and the 890378f19
  // regression would wrongly drive the pointer machine yet still emit a swipe
  // from pointerup, masking the bug (the original false-green).
  const bodyTextRange = opts.glyphHit
    ? {
      startContainer: { nodeType: 3 /* Node.TEXT_NODE */, textContent: 'あいうえお' },
      startOffset: 0,
    }
    : {
      startContainer: { nodeType: 3 /* Node.TEXT_NODE */ },
    };

  const documentObj = {
    documentElement: { classList: documentElementClassList },
    head: { appendChild() {} },
    body,
    getElementById() { return null; },
    createElement() { return { id: '', textContent: '', appendChild() {} }; },
    elementFromPoint() { return fakeElement; },
    addEventListener(name, fn) { (handlers[name] = handlers[name] || []).push(fn); },
    // The finger is on body text: browser hit testing resolves a caret range on
    // a TEXT_NODE. Provide caretRangeFromPoint (caretPositionFromPoint left
    // undefined so the helper takes this branch) returning that text range.
    caretRangeFromPoint() { return bodyTextRange; },
  };
  if (opts.glyphHit) {
    // One char rect covering the whole viewport: any tap lands inside a glyph.
    documentObj.createRange = function () {
      return {
        setStart() {},
        setEnd() {},
        collapse() {},
        getClientRects() { return [{ left: 0, right: 10000, top: 0, bottom: 10000 }]; },
      };
    };
  }

  const windowObj = {
    fushiReader: readerStub(opts.vnMode ? 'vn' : (continuousMode ? 'continuous' : 'paginated'), opts),
    fushiSelection: opts.selection
      ? {
        selectText(x, y) { selects.push([x, y]); return true; },
        rubyForNode() { return null; },
        isFurigana() { return false; },
      }
      : null,
    getSelection() { return { isCollapsed: true, removeAllRanges() {} }; },
    getComputedStyle() { return body; },
    scrollBy() {},
    flutter_inappwebview: {
      callHandler(name, a1) {
        // Tag every swipe with the event currently being dispatched so the test
        // can assert touchend (fix) vs pointerup (regression) as the source.
        if (name === 'onSwipe') { swipes.push(a1 + '@' + (currentDispatch || 'unknown')); }
        if (name === 'onTap') { taps.push(a1); }
        if (name === 'onVnBlankTap') { vnBlankTaps.push(currentDispatch); }
      },
    },
  };
  installEventBridge(windowObj);

  const sandbox = {
    // ELEMENT_NODE 不能少：缺了它，生产代码里
    // `nodeType !== Node.ELEMENT_NODE` 会恒真 → 遍历静默返回空，不抛错。
    Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 },
    Date: FakeDate,
    Math,
    URL,
    document: documentObj,
    window: windowObj,
    getComputedStyle: windowObj.getComputedStyle,
  };

  // BUG-1140 第二阶段①：整段 setup 从「Dart 注入期插值」改成「运行时读 config」，
  // 于是这里不再需要一张字符串替身表——切片本身就是一段读 `C` 的代码，直接把
  // 同名 config 传进去即可（少一层「替身表漏一项就语法报错」的脆弱耦合）。
  // tapSlop 仍是 Dart 编译期常量插值（不随导航变化，故留在源码里），单独替换。
  const config = {
    // TODO-909: VN defaults off here (this harness exercises the paged path).
    viewMode: opts.vnMode ? 'vn' : (continuousMode ? 'continuous' : 'paginated'),
    vnClickAdvance: !!opts.vnClickAdvance,
    hoverAutoLookup: false,
    swipeDistThreshold: SWIPE_DIST,
    swipeFastDistThreshold: SWIPE_FAST_DIST,
    swipeFastVelocity: SWIPE_FAST_VELOCITY,
    scanNonJapaneseText: false,
    // TODO-806: [806-TAP] probe defaults off, matching production.
    debugLogging: false,
    // BUG-712 (1): the tap-gate mirror governs tap-to-lookup, orthogonal to the
    // paged swipe assertion, so neutral values are fine.
    highlightOnTap: opts.highlightOnTap === undefined ? true : !!opts.highlightOnTap,
    showChrome: opts.showChrome !== false,
  };
  const prepared = '(function(C, K){\n'
    + 'const M = { link_interceptor(C, K) {\n' + linkInterceptor + '\n} };\n'
    + rawSlice
    + '\n})(' + JSON.stringify(config) + ', { tapSlopPx: 10 });';

  vm.createContext(sandbox);
  vm.runInContext(prepared, sandbox, { filename: 'reader-handlers.js' });

  function dispatch(name, evt) {
    const list = handlers[name] || [];
    currentDispatch = name;
    try {
      for (const fn of list) { fn(evt); }
    } finally {
      currentDispatch = null;
    }
  }

  function advance(ms) { clockMs += ms; }

  return { dispatch, swipes, taps, advance, vnBlankTaps, selects };
}

// 手势层调到的宿主契约方法（R.INTERFACE）。输入策略按 mode 取值，与引擎三种 mode 的实现
// 一致——那张表由 test/js/reader_engine_modes.test.mjs 在真引擎上逐 mode 断言；这里只给
// 手势层要的那几项，拖动跟手一律关（本 harness 不测跟手）。
function readerStub(mode, opts) {
  return {
    isVertical() { return false; },
    paginate() {},
    swipeTurnsPage() { return mode !== 'continuous'; },
    touchDrivesPointerPan() { return mode === 'continuous'; },
    viewportScrollsNatively() { return mode === 'continuous'; },
    blankTapAdvances() { return mode === 'vn' && !!opts.vnClickAdvance; },
    curlFollowDragEnabled() { return false; },
    followDragEnabled() { return false; },
    followDragUpdate() { return false; },
    followDragEnd() { return null; },
    followDragCancel() {},
    finishPageTurnAnimation() {},
  };
}

function pointerEvt(type, x, y, button, buttons) {
  return {
    pointerType: type,
    pointerId: 1,
    button,
    buttons,
    clientX: x,
    clientY: y,
    target: null,
    preventDefault() {},
  };
}

function touchEvt(x, y) {
  const t = { clientX: x, clientY: y };
  return { touches: [t], changedTouches: [t], target: null, preventDefault() {} };
}

// 阈值由 Dart 侧经 stdin payload 传入，取自 ReaderSettings.swipePageTurnDistThresholds(1.0)
// ——**不在这里另抄一份**。这个 harness 以前硬编码 44/22，于是调整生产阈值时它既不会
// 转红也不再验真正的判据（缺 swipeFastVelocity 时 `velocity >= undefined` 恒 false，
// 快速门那条用例是靠距离门碰巧过的）。
const thresholds = readPayload();
const SWIPE_DIST = Number(thresholds.dist);
const SWIPE_FAST_DIST = Number(thresholds.fastDist);
const SWIPE_FAST_VELOCITY = Number(thresholds.fastVelocity);
const TAP_SLOP = 10;
assert.ok(
  Number.isFinite(SWIPE_DIST) && Number.isFinite(SWIPE_FAST_DIST)
    && Number.isFinite(SWIPE_FAST_VELOCITY),
  'thresholds must be passed in the payload: dist fastDist fastVelocity',
);

// 「短滑」位移：刻意落在 tap slop 与纯距离门**之间**，且不小于快速短滑距离门。
// 两条用例共用它，唯一差别是时长 —— 于是「同样的距离，快的翻页、慢的是死区」直接
// 成为被执行出来的事实，而不是两个各自硬编码的数字。
const SHORT_DX = Math.round((TAP_SLOP + SWIPE_DIST) / 2);
assert.ok(
  SHORT_DX > TAP_SLOP && SHORT_DX < SWIPE_DIST && SHORT_DX >= SWIPE_FAST_DIST,
  'SHORT_DX=' + SHORT_DX + ' must sit between the tap slop and the distance '
    + 'gate, and still clear the fast-swipe distance gate',
);

// Test 1: PAGED mode, leftward horizontal touch swipe over body text -> the
// page turn must come from touchend (the fixed path); pointerup must stay
// silent. Reverting the TODO-553 fix turns this red.
(function () {
  const h = makeHarness(false);
  h.dispatch('pointerdown', pointerEvt('touch', 200, 300, 0, 1));
  h.dispatch('touchstart', touchEvt(200, 300));
  h.dispatch('pointermove', pointerEvt('touch', 150, 300, -1, 1));
  h.dispatch('pointermove', pointerEvt('touch', 80, 300, -1, 1));
  h.dispatch('touchend', touchEvt(80, 300)); // dx = -120 (well past the distance gate)
  h.dispatch('pointerup', pointerEvt('touch', 80, 300, 0, 0));
  // The page turn must come from the touchend path; pointerup must stay silent.
  // Reverting the fix makes touchend emit nothing (swipe lost to the pointer
  // machine's swallowed touchend), so this yields [] and turns red.
  assert.deepStrictEqual(
    h.swipes, ['left@touchend'],
    'paged-mode horizontal touch drag must emit exactly one onSwipe("left") '
      + 'from the touchend path (not pointerup); got ' + JSON.stringify(h.swipes),
  );
})();

// Test 2: PAGED mode, rightward touch swipe -> onSwipe('right') from touchend.
(function () {
  const h = makeHarness(false);
  h.dispatch('pointerdown', pointerEvt('touch', 80, 300, 0, 1));
  h.dispatch('touchstart', touchEvt(80, 300));
  h.dispatch('pointermove', pointerEvt('touch', 160, 300, -1, 1));
  h.dispatch('touchend', touchEvt(220, 300)); // dx = +140
  h.dispatch('pointerup', pointerEvt('touch', 220, 300, 0, 0));
  assert.deepStrictEqual(
    h.swipes, ['right@touchend'],
    'paged-mode rightward touch drag must emit onSwipe("right") from touchend; '
      + 'got ' + JSON.stringify(h.swipes),
  );
})();

// Test 3: PAGED mode, small touch tap -> onTap, no swipe.
(function () {
  const h = makeHarness(false);
  h.dispatch('pointerdown', pointerEvt('touch', 200, 300, 0, 1));
  h.dispatch('touchstart', touchEvt(200, 300));
  h.dispatch('touchend', touchEvt(203, 302));
  h.dispatch('pointerup', pointerEvt('touch', 203, 302, 0, 0));
  assert.deepStrictEqual(h.swipes, [], 'a touch tap must not page-turn');
  assert.deepStrictEqual(h.taps, [203], 'a touch tap must still report onTap');
})();

// Test 4: CONTINUOUS mode, vertical touch drag scrolls, never page-turns.
(function () {
  const h = makeHarness(true);
  h.dispatch('pointerdown', pointerEvt('touch', 200, 300, 0, 1));
  h.dispatch('touchstart', touchEvt(200, 300));
  h.dispatch('pointermove', pointerEvt('touch', 200, 240, -1, 1));
  h.dispatch('pointermove', pointerEvt('touch', 200, 120, -1, 1));
  h.dispatch('touchend', touchEvt(200, 120));
  h.dispatch('pointerup', pointerEvt('touch', 200, 120, 0, 0));
  assert.deepStrictEqual(
    h.swipes, [],
    'continuous-mode touch drag must scroll, never page-turn via onSwipe',
  );
})();

// BUG-手机翻短了会查词: PAGED mode, a SLOW short horizontal drift is an
// under-powered swipe -- it must be a DEAD ZONE (no page turn, and crucially NO
// word lookup). SHORT_DX is beyond the tap slop (so not a tap) yet below the
// pure-distance swipe threshold, and the slow duration keeps velocity under the
// fast gate. Pre-fix the tap box == the swipe threshold, so this fell into the
// tap branch and fired a spurious lookup ("翻短了会查词").
(function () {
  const slowMs = 300;
  assert.ok(
    (SHORT_DX / slowMs) * 1000 < SWIPE_FAST_VELOCITY,
    'the slow case must stay under the fast-swipe velocity gate',
  );
  const h = makeHarness(false);
  h.dispatch('pointerdown', pointerEvt('touch', 200, 300, 0, 1));
  h.dispatch('touchstart', touchEvt(200, 300));
  h.advance(slowMs);
  h.dispatch('pointermove', pointerEvt('touch', 200 + Math.round(SHORT_DX / 2), 305, -1, 1));
  h.dispatch('touchend', touchEvt(200 + SHORT_DX, 308)); // dy = +8
  h.dispatch('pointerup', pointerEvt('touch', 200 + SHORT_DX, 308, 0, 0));
  assert.deepStrictEqual(
    h.swipes, [],
    'a slow short horizontal drift must NOT page-turn (below swipe distance); got '
      + JSON.stringify(h.swipes),
  );
  assert.deepStrictEqual(
    h.taps, [],
    'a slow 30px horizontal drift must be a DEAD ZONE, never a word lookup '
      + '(fixes 翻短了会查词); got ' + JSON.stringify(h.taps),
  );
})();

// A LARGE vertical drag (dy=120) is a scroll/drag gesture, NOT a tap: absDy
// exceeds the 10px tap-slop so the tap branch is skipped, and absDx<absDy keeps
// the swipe branch off -> dead zone, no spurious lookup.
(function () {
  const h = makeHarness(false);
  h.dispatch('pointerdown', pointerEvt('touch', 200, 300, 0, 1));
  h.dispatch('touchstart', touchEvt(200, 300));
  h.dispatch('pointermove', pointerEvt('touch', 205, 240, -1, 1));
  h.dispatch('touchend', touchEvt(208, 180)); // dx = +8, dy = -120 (>28 slop)
  h.dispatch('pointerup', pointerEvt('touch', 208, 180, 0, 0));
  assert.deepStrictEqual(
    h.swipes, [], 'a vertical drag must not page-turn; got '
      + JSON.stringify(h.swipes),
  );
  assert.deepStrictEqual(
    h.taps, [],
    'a large vertical drag is a scroll, not a tap; must NOT emit onTap; got '
      + JSON.stringify(h.taps),
  );
})();

// BUG-手机翻页迟钝: the SAME short distance, flicked FAST, must turn the page via
// the fast-swipe gate (absDx >= fastDist AND velocity >= fastVelocity), so users
// no longer have to drag a long way. SHORT_DX is below the pure-distance
// threshold; only the fast path can make it a page turn -- which is exactly what
// separates this case from the dead-zone one above.
(function () {
  const fastMs = 20;
  assert.ok(
    (SHORT_DX / fastMs) * 1000 >= SWIPE_FAST_VELOCITY,
    'the fast case must clear the fast-swipe velocity gate',
  );
  const h = makeHarness(false);
  h.dispatch('pointerdown', pointerEvt('touch', 200, 300, 0, 1));
  h.dispatch('touchstart', touchEvt(200, 300));
  h.advance(fastMs);
  h.dispatch('pointermove', pointerEvt('touch', 200 - Math.round(SHORT_DX / 2), 300, -1, 1));
  h.dispatch('touchend', touchEvt(200 - SHORT_DX, 300)); // leftward, dy = 0
  h.dispatch('pointerup', pointerEvt('touch', 200 - SHORT_DX, 300, 0, 0));
  assert.deepStrictEqual(
    h.swipes, ['left@touchend'],
    'a fast short flick must page-turn via the fast gate; got '
      + JSON.stringify(h.swipes),
  );
})();

// Small finger jitter (dx=6, dy=4, within the 10px radial slop) is still a word
// lookup. The gate rejects scroll intent without requiring a perfectly motionless
// finger.
(function () {
  const h = makeHarness(false);
  h.dispatch('pointerdown', pointerEvt('touch', 200, 300, 0, 1));
  h.dispatch('touchstart', touchEvt(200, 300));
  h.advance(300); // slow, so the fast-swipe gate never fires
  h.dispatch('touchend', touchEvt(206, 304)); // radial distance ≈7.2px (<10)
  h.dispatch('pointerup', pointerEvt('touch', 206, 304, 0, 0));
  assert.deepStrictEqual(h.swipes, [], 'a small tap must not page-turn');
  assert.deepStrictEqual(
    h.taps, [206],
    'small (<10px) finger jitter must still report onTap (word lookup); got '
      + JSON.stringify(h.taps),
  );
})();

// BUG-iPhone-scroll-lookup: endpoint-only classification is insufficient.
// WKWebView can deliver touch events without the PointerEvent move sequence that
// previously happened to clear `hasStart`. A finger may move far enough to begin
// scrolling and then finish near its starting point; its final dx/dy looks like a
// tap even though the full path was a pan. Once any touchmove exceeds the 10px
// radial slop, releasing near the origin must not look up a word.
(function () {
  const h = makeHarness(true);
  h.dispatch('touchstart', touchEvt(200, 300));
  h.dispatch('touchmove', touchEvt(200, 284)); // 16px pan excursion (>10)
  h.dispatch('touchend', touchEvt(203, 298)); // ends near origin (old code: tap)
  assert.deepStrictEqual(h.swipes, [], 'continuous pan must not page-turn');
  assert.deepStrictEqual(
    h.taps, [],
    'a touch path that crossed pan slop must never become lookup just because '
      + 'touchend returned near its origin; got ' + JSON.stringify(h.taps),
  );
})();

// GitHub #3088 (feedback 6UvuZxRQkW): "Look up words on tap" switched OFF must
// make a tap on body text behave exactly like a tap on blank space -- the JS
// must neither select the word itself nor keep VN "tap to advance" limited to
// blank spots. (Dart's onTap then routes the tap into the blank-tap handler.)

// Lookup ON (control): paged, finger on a glyph, selection ready -> JS selects
// the word directly (BUG-712 fast path), no onTap round-trip.
(function () {
  const h = makeHarness(false, { glyphHit: true, selection: true, highlightOnTap: true });
  h.dispatch('touchstart', touchEvt(200, 300));
  h.advance(120);
  h.dispatch('touchend', touchEvt(201, 300));
  assert.deepStrictEqual(h.selects, [[201, 300]], 'lookup on: tap on text selects the word');
  assert.deepStrictEqual(h.taps, [], 'lookup on: the JS fast path owns the tap');
})();

// Lookup OFF: same tap -> no JS selection; the tap goes to Dart's onTap (which
// treats it as a blank tap: tap zones / floating chrome reveal).
(function () {
  const h = makeHarness(false, { glyphHit: true, selection: true, highlightOnTap: false });
  h.dispatch('touchstart', touchEvt(200, 300));
  h.advance(120);
  h.dispatch('touchend', touchEvt(201, 300));
  assert.deepStrictEqual(h.selects, [], 'lookup off: a tap on text must never select/look up');
  assert.deepStrictEqual(h.taps, [201], 'lookup off: the tap is handed to Dart onTap');
  assert.deepStrictEqual(h.swipes, [], 'a tap never page-turns via onSwipe');
})();

// VN + tap-to-advance, lookup ON (control): a tap on a glyph is a lookup, not
// an advance.
(function () {
  const h = makeHarness(false, {
    vnMode: true, vnClickAdvance: true, glyphHit: true, selection: true, highlightOnTap: true,
  });
  h.dispatch('touchstart', touchEvt(200, 300));
  h.advance(120);
  h.dispatch('touchend', touchEvt(201, 300));
  assert.deepStrictEqual(h.vnBlankTaps, [], 'lookup on: text tap in VN is not an advance');
  assert.deepStrictEqual(h.selects, [[201, 300]], 'lookup on: text tap in VN looks up');
})();

// VN + tap-to-advance, lookup OFF: the same tap on a glyph advances like a
// blank tap (onVnBlankTap), and never looks up.
(function () {
  const h = makeHarness(false, {
    vnMode: true, vnClickAdvance: true, glyphHit: true, selection: true, highlightOnTap: false,
  });
  h.dispatch('touchstart', touchEvt(200, 300));
  h.advance(120);
  h.dispatch('touchend', touchEvt(201, 300));
  assert.deepStrictEqual(h.vnBlankTaps, ['touchend'], 'lookup off: text tap in VN advances');
  assert.deepStrictEqual(h.selects, [], 'lookup off: text tap in VN never looks up');
  assert.deepStrictEqual(h.taps, [], 'lookup off: VN advance owns the tap (no onTap)');
})();

// GitHub #6444: a collapsed dock must not intercept a text lookup. The
// production gesture listeners share this dispatch across all three modes.
// The selection stub records whether the dispatcher reached selectText;
// that function owns the actual text/blank hit test and onTapEmpty event.
for (const mode of ['paginated', 'continuous', 'vn']) {
  const modeOptions = { vnMode: mode === 'vn', vnClickAdvance: mode === 'vn' };
  for (const showChrome of [false, true]) {
    for (const highlightOnTap of [true, false]) {
      const h = makeHarness(mode === 'continuous', {
        ...modeOptions, showChrome, highlightOnTap, glyphHit: true, selection: true,
      });
      const label = mode + ', chrome=' + showChrome + ', lookup=' + highlightOnTap;
      h.dispatch('touchstart', touchEvt(200, 300));
      h.advance(120);
      h.dispatch('touchend', touchEvt(201, 300));
      assert.deepStrictEqual(h.selects, highlightOnTap ? [[201, 300]] : [], label);
      assert.deepStrictEqual(h.taps,
        !highlightOnTap && mode !== 'vn' ? [201] : [], label + ': onTap fallback');
      assert.deepStrictEqual(h.vnBlankTaps,
        !highlightOnTap && mode === 'vn' ? ['touchend'] : [], label + ': VN advance');
      assert.deepStrictEqual(h.swipes, [], label + ': never swipe on a tap');
    }
  }

  const shift = makeHarness(mode === 'continuous', {
    ...modeOptions, showChrome: false, highlightOnTap: false, glyphHit: true, selection: true,
  });
  shift.dispatch('pointerdown', { ...pointerEvt('mouse', 200, 300, 0, 1), shiftKey: true });
  shift.dispatch('pointerup', { ...pointerEvt('mouse', 200, 300, 0, 0), shiftKey: true });
  assert.deepStrictEqual(shift.selects, [[200, 300]], mode + ': Shift still selects text');
  assert.deepStrictEqual(shift.taps, [], mode + ': Shift bypasses onTap');
  assert.deepStrictEqual(shift.vnBlankTaps, [], mode + ': Shift bypasses VN advance on text');

  // Missing selection module: preserve the Dart onTap fallback even if the
  // dock is collapsed. Dart must still apply the lookup preference.
  const fallback = makeHarness(mode === 'continuous', {
    ...modeOptions, showChrome: false, highlightOnTap: true, glyphHit: true,
    selection: false,
  });
  fallback.dispatch('touchstart', touchEvt(200, 300));
  fallback.advance(120);
  fallback.dispatch('touchend', touchEvt(201, 300));
  assert.deepStrictEqual(fallback.taps, [201], mode + ': fallback delivered');

  // Normal blank taps must reach selectText for its onTapEmpty hit-test;
  // VN with click-to-advance still uses the dedicated onVnBlankTap route.
  const blank = makeHarness(mode === 'continuous', {
    ...modeOptions, showChrome: false, highlightOnTap: true, selection: true,
    glyphHit: false,
  });
  blank.dispatch('touchstart', touchEvt(200, 300));
  blank.advance(120);
  blank.dispatch('touchend', touchEvt(201, 300));
  assert.deepStrictEqual(blank.selects, mode === 'vn' ? [] : [[201, 300]],
    mode + ': blank hit path');
  assert.deepStrictEqual(blank.vnBlankTaps, mode === 'vn' ? ['touchend'] : [],
    mode + ': VN blank route');
  assert.deepStrictEqual(blank.taps, [], mode + ': blank not duplicated');
}

console.log('reader_paged_touch_swipe_behavior_test.js: all assertions passed');
