// Issue #6351：小说滚动（连续）模式停在非物理像素位置时文字发虚。
// 覆盖横排 / 竖排、多档 devicePixelRatio（1 / 1.25 / 1.5 / 2）、原生滚动停止
// （scrollend 与无 scrollend 的静默尾沿）、小数滚动边界 clamp、触摸拖动/斜滑补位
// 惯性、鼠标滚轮无极缓动、触控板、全部程序化定位/恢复入口、无缝连章补偿、
// 选区不被对齐微调误清，以及翻页 / VN 模式不受影响。
import { test } from "node:test";
import assert from "node:assert/strict";
import { installEngine } from "./reader_engine_harness.mjs";

const PHYS_EPS = 0.05;

function assertPhysicalAligned(pos, dpr, label) {
  const phys = pos * dpr;
  const diff = Math.abs(phys - Math.round(phys));
  assert.ok(
    diff < PHYS_EPS,
    `${label}: expected physical-pixel alignment at dpr=${dpr}, got css=${pos} (phys=${phys})`,
  );
}

/**
 * 为 jsdom 窗口挂上真实可读写、支持小数和边界 clamp 的连续滚动仿真器（横排 / 竖排）。
 * 返回读写句柄与写入计数，用于断言对齐结果与「已对齐不动点零多余写入」。
 */
function attachScrollModel(window, { vertical = false, dpr = 1, maxScroll = 2000 } = {}) {
  const root = window.document.scrollingElement || window.document.documentElement;
  if (typeof window.document.elementFromPoint !== "function") {
    window.document.elementFromPoint = () => window.document.body;
  }
  if (vertical) {
    window.document.body.style.writingMode = "vertical-rl";
  }
  Object.defineProperty(window, "devicePixelRatio", {
    value: dpr,
    configurable: true,
    writable: true,
  });
  let scrollTop = 0;
  let scrollLeft = 0;
  let writes = 0;
  const clampY = (v) => Math.max(0, Math.min(maxScroll, v));
  const clampX = (v) => (vertical
    ? Math.max(-maxScroll, Math.min(0, v))
    : Math.max(0, Math.min(maxScroll, v)));

  const defineProp = (target, prop, get, set) => {
    Object.defineProperty(target, prop, { get, set, configurable: true });
  };
  for (const el of [root, window.document.documentElement, window.document.body]) {
    defineProp(
      el,
      "scrollTop",
      () => scrollTop,
      (v) => {
        if (typeof v === "number" && Number.isFinite(v)) {
          scrollTop = clampY(v);
          writes++;
        }
      },
    );
    defineProp(
      el,
      "scrollLeft",
      () => scrollLeft,
      (v) => {
        if (typeof v === "number" && Number.isFinite(v)) {
          scrollLeft = clampX(v);
          writes++;
        }
      },
    );
  }
  Object.defineProperty(window, "scrollY", { get: () => scrollTop, configurable: true });
  Object.defineProperty(window, "scrollX", { get: () => scrollLeft, configurable: true });
  defineProp(root, "clientHeight", () => window.innerHeight, () => {});
  defineProp(root, "clientWidth", () => window.innerWidth, () => {});
  defineProp(root, "scrollHeight", () => window.innerHeight + maxScroll, () => {});
  defineProp(root, "scrollWidth", () => window.innerWidth + maxScroll, () => {});

  window.scrollTo = (xOrOpts, y) => {
    if (xOrOpts && typeof xOrOpts === "object") {
      if (typeof xOrOpts.left === "number") scrollLeft = clampX(xOrOpts.left);
      if (typeof xOrOpts.top === "number") scrollTop = clampY(xOrOpts.top);
    } else {
      if (typeof xOrOpts === "number") scrollLeft = clampX(xOrOpts);
      if (typeof y === "number") scrollTop = clampY(y);
    }
    writes++;
  };
  window.scrollBy = (xOrOpts, y) => {
    let dx = 0;
    let dy = 0;
    if (xOrOpts && typeof xOrOpts === "object") {
      dx = typeof xOrOpts.left === "number" ? xOrOpts.left : 0;
      dy = typeof xOrOpts.top === "number" ? xOrOpts.top : 0;
    } else {
      dx = typeof xOrOpts === "number" ? xOrOpts : 0;
      dy = typeof y === "number" ? y : 0;
    }
    scrollLeft = clampX(scrollLeft + dx);
    scrollTop = clampY(scrollTop + dy);
    writes++;
  };

  return {
    get pos() { return vertical ? scrollLeft : scrollTop; },
    setRaw(v) {
      if (vertical) scrollLeft = clampX(v);
      else scrollTop = clampY(v);
    },
    get writes() { return writes; },
    resetWrites() { writes = 0; },
    fireScroll() {
      window.document.dispatchEvent(new window.Event("scroll", { bubbles: false }));
    },
    fireScrollEnd() {
      window.document.dispatchEvent(new window.Event("scrollend", { bubbles: false }));
    },
  };
}

for (const { vertical, dpr, raw, expected, label } of [
  { vertical: false, dpr: 1, raw: 120.4, expected: 120, label: "horizontal dpr=1 down" },
  { vertical: false, dpr: 1, raw: 120.6, expected: 121, label: "horizontal dpr=1 up" },
  { vertical: true, dpr: 1, raw: -120.4, expected: -120, label: "vertical-rl dpr=1 toward 0" },
  { vertical: true, dpr: 1, raw: -120.6, expected: -121, label: "vertical-rl dpr=1 away from 0" },
  { vertical: false, dpr: 1.25, raw: 100.4, expected: 100.8, label: "horizontal dpr=1.25 half-phys" },
  { vertical: true, dpr: 1.25, raw: -100.4, expected: -100, label: "vertical-rl dpr=1.25 half-phys toward 0" },
  { vertical: true, dpr: 1.25, raw: -100.5, expected: -100.8, label: "vertical-rl dpr=1.25 past half-phys" },
  { vertical: false, dpr: 1.5, raw: 101, expected: 152 / 1.5, label: "horizontal dpr=1.5 odd CSS px = half-phys" },
  { vertical: true, dpr: 1.5, raw: -101, expected: -151 / 1.5, label: "vertical-rl dpr=1.5 odd CSS px = half-phys" },
  { vertical: false, dpr: 2, raw: 100.25, expected: 100.5, label: "horizontal dpr=2 quarter CSS px" },
  { vertical: true, dpr: 2, raw: -100.75, expected: -100.5, label: "vertical-rl dpr=2 three-quarter CSS px" },
]) {
  test(`continuous scrollend snaps fractional position (${label})`, async (t) => {
    const { window, dispose } = await installEngine("continuous");
    t.after(dispose);
    const model = attachScrollModel(window, { vertical, dpr });
    model.setRaw(raw);
    model.fireScroll();
    model.fireScrollEnd();
    assertPhysicalAligned(model.pos, dpr, label);
    assert.ok(
      Math.abs(model.pos - expected) < 1e-6,
      `${label}: expected ${expected}, got ${model.pos}`,
    );
  });
}

test("continuous: already physically aligned positions (including Blink float32 readback) are fixed points", async (t) => {
  for (const { vertical, dpr, aligned } of [
    { vertical: false, dpr: 1, aligned: 250 },
    { vertical: false, dpr: 1.25, aligned: 100.8 },
    { vertical: false, dpr: 1.5, aligned: 100.66666412353516 }, // float32(151 / 1.5)
    { vertical: true, dpr: 1.5, aligned: -664.6666870117188 }, // -float32(997 / 1.5)
    { vertical: false, dpr: 2, aligned: 100.5 },
  ]) {
    const { window, dispose } = await installEngine("continuous");
    t.after(dispose);
    const model = attachScrollModel(window, { vertical, dpr });
    model.setRaw(aligned);
    model.resetWrites();
    model.fireScroll();
    model.fireScrollEnd();
    assert.equal(model.writes, 0, `no redundant write for aligned pos=${aligned} at dpr=${dpr}`);
    assert.equal(model.pos, aligned);
  }
});

test("continuous: falls back to idle timer when scrollend is unavailable (e.g. older WebKit)", async (t) => {
  const { window, dispose } = await installEngine("continuous");
  t.after(dispose);
  const model = attachScrollModel(window, { vertical: false, dpr: 1 });
  model.setRaw(333.4);
  model.fireScroll();
  // Immediately after scroll, position is still untouched while scrolling may continue.
  assert.equal(model.pos, 333.4);
  await new Promise((r) => setTimeout(r, 170));
  assert.equal(model.pos, 333);
  assertPhysicalAligned(model.pos, 1, "idle fallback");
});

test("continuous: fractional maxScroll boundary falls back inward instead of getting stuck unaligned", async (t) => {
  for (const vertical of [false, true]) {
    const { window, dispose } = await installEngine("continuous");
    t.after(dispose);
    const model = attachScrollModel(window, { vertical, dpr: 1, maxScroll: 500.7 });
    model.setRaw(vertical ? -500.7 : 500.7);
    model.fireScroll();
    model.fireScrollEnd();
    assert.equal(model.pos, vertical ? -500 : 500);
    assertPhysicalAligned(model.pos, 1, `fractional maxScroll vertical=${vertical}`);
    assert.equal(window.fushiReader.isAtEnd(), true, "snapped terminal scroll stays at end");
  }
});

test("continuous: active touch drag is not interrupted; lifting finger allows settle snap", async (t) => {
  const { window, dispose } = await installEngine("continuous");
  t.after(dispose);
  const model = attachScrollModel(window, { vertical: false, dpr: 1 });
  const dispatchTouch = (type, touches, changedTouches) => {
    const ev = new window.Event(type, { bubbles: true, cancelable: true });
    ev.touches = touches;
    ev.changedTouches = changedTouches;
    window.document.dispatchEvent(ev);
  };
  dispatchTouch("touchstart", [{ clientX: 200, clientY: 400 }], [{ clientX: 200, clientY: 400 }]);
  model.setRaw(240.4);
  model.fireScroll();
  await new Promise((r) => setTimeout(r, 170));
  assert.equal(model.pos, 240.4, "must not snap while finger is still down");
  dispatchTouch("touchend", [], [{ clientX: 200, clientY: 360 }]);
  await new Promise((r) => setTimeout(r, 170));
  assert.equal(model.pos, 240, "snaps cleanly after touch ends");
});

test("continuous: scrollbar drag is not interrupted; releasing pointer allows settle snap", async (t) => {
  const { window, dispose } = await installEngine("continuous");
  t.after(dispose);
  const model = attachScrollModel(window, { vertical: false, dpr: 1 });
  const down = new window.Event("pointerdown", { bubbles: true, cancelable: true });
  window.document.documentElement.dispatchEvent(down);
  model.setRaw(310.6);
  model.fireScroll();
  await new Promise((r) => setTimeout(r, 170));
  assert.equal(model.pos, 310.6, "must not snap while dragging scrollbar");
  window.dispatchEvent(new window.Event("pointerup", { bubbles: true }));
  await new Promise((r) => setTimeout(r, 170));
  assert.equal(model.pos, 311, "snaps cleanly after scrollbar pointerup");
});

test("continuous: diagonal pan assist fling snaps on stop", async (t) => {
  const { window, dispose } = await installEngine("continuous");
  t.after(dispose);
  const model = attachScrollModel(window, { vertical: false, dpr: 1 });
  // Trigger diagonal pan assist (>52 deg off-axis, no native movement during settle window).
  const sendTouch = (type, x, y, ts) => {
    const ev = new window.Event(type, { bubbles: true, cancelable: true });
    ev.touches = type === "touchend" ? [] : [{ clientX: x, clientY: y }];
    ev.changedTouches = [{ clientX: x, clientY: y }];
    Object.defineProperty(ev, "timeStamp", { value: ts });
    window.document.dispatchEvent(ev);
  };
  // Set initial fractional position so assist + fling starts off-grid.
  model.setRaw(100.3);
  sendTouch("touchstart", 100, 300, 1000);
  sendTouch("touchmove", 118, 286, 1020); // exceeds TAP_SLOP, sets slopAt
  sendTouch("touchmove", 140, 270, 1120); // settles assist: |main|=30 >= 12, |cross|=40 > 30
  sendTouch("touchmove", 145, 268.4, 1140); // gentle fractional assist step -> short fling
  sendTouch("touchend", 145, 268.4, 1150);
  // Wait until _fling completes naturally.
  for (let waited = 0; window.fushiReader._continuousFlingActive && waited < 1500; waited += 20) {
    await new Promise((r) => setTimeout(r, 20));
  }
  assert.equal(window.fushiReader._continuousFlingActive, false, "fling settled");
  assertPhysicalAligned(model.pos, 1, "after diagonal pan assist fling");
});

test("continuous: mouse wheel smooth scroll settles on physical pixel; trackpad stays smooth then snaps", async (t) => {
  const { window, dispose } = await installEngine("continuous");
  t.after(dispose);
  const model = attachScrollModel(window, { vertical: false, dpr: 1.5 });
  // Discrete mouse wheel (integer deltaY=101 -> 151.5 physical px at dpr=1.5) uses smooth ease.
  model.setRaw(0);
  let now = window.Date.now();
  window.Date.now = () => now;
  now += 1000;
  window.document.dispatchEvent(new window.WheelEvent("wheel", {
    deltaX: 0, deltaY: 101, deltaMode: 0, cancelable: true, bubbles: true,
  }));
  await new Promise((r) => setTimeout(r, 550));
  assert.ok(Math.abs(model.pos - 152 / 1.5) < 1e-6, `wheel settled to 152/1.5, got ${model.pos}`);
  assertPhysicalAligned(model.pos, 1.5, "mouse wheel smooth ease end");

  // Trackpad subpixel ticks keep moving 1:1 during gesture, then snap after stop.
  const beforeTrackpad = model.pos;
  now += 1000;
  window.document.dispatchEvent(new window.WheelEvent("wheel", {
    deltaX: 0.01, deltaY: 0.4, deltaMode: 0, cancelable: true, bubbles: true,
  }));
  assert.ok(
    Math.abs(model.pos - (beforeTrackpad + 1)) < 1e-6 || model.pos > beforeTrackpad,
    "trackpad first subpixel tick still moves",
  );
  now += 16;
  window.document.dispatchEvent(new window.WheelEvent("wheel", {
    deltaX: 0.01, deltaY: 0.35, deltaMode: 0, cancelable: true, bubbles: true,
  }));
  model.fireScroll();
  model.fireScrollEnd();
  assertPhysicalAligned(model.pos, 1.5, "trackpad gesture settled");
});

test("continuous: mouse wheel smooth scroll clamps cleanly onto physical pixel at fractional maxScroll", async (t) => {
  const { window, dispose } = await installEngine("continuous");
  t.after(dispose);
  const model = attachScrollModel(window, { vertical: false, dpr: 1, maxScroll: 500.7 });
  model.setRaw(450);
  let now = window.Date.now();
  window.Date.now = () => now;
  now += 1000;
  window.document.dispatchEvent(new window.WheelEvent("wheel", {
    deltaX: 0, deltaY: 120, deltaMode: 0, cancelable: true, bubbles: true,
  }));
  await new Promise((r) => setTimeout(r, 450));
  assert.equal(model.pos, 500, "wheel easing into fractional maxScroll settles inward onto 500");
});

test("continuous seamless chapters: viewport anchor alignment lands on physical pixel", async (t) => {
  const { window, dispose } = await installEngine("continuous", {
    config: {
      seamlessChapters: true,
      seamlessChapterIndex: 1,
      seamlessChapterOrder: [
        { index: 0, url: "https://fushi.local/epub/OEBPS/ch0.xhtml" },
        { index: 1, url: "https://fushi.local/epub/OEBPS/ch1.xhtml" },
        { index: 2, url: "https://fushi.local/epub/OEBPS/ch2.xhtml" },
      ],
    },
  });
  t.after(dispose);
  const model = attachScrollModel(window, { vertical: false, dpr: 1.5 });
  const S = window.__fushiSeamless;
  assert.ok(S, "seamless module installed");
  const prevHost = window.document.createElement("fushi-seamless-chapter");
  prevHost.__fushiSeamless = { chapter: 0, body: window.document.createElement("div") };
  prevHost.getBoundingClientRect = () => ({ top: 0, bottom: 245.4, left: 0, right: 400, width: 400, height: 245.4 });
  window.document.body.insertBefore(prevHost, window.document.body.firstChild);
  model.setRaw(100.1);
  assert.equal(S.alignActiveStart(), true);
  assertPhysicalAligned(model.pos, 1.5, "seamless alignActiveStart");
});

test("continuous: programmatic landings (charOffset, target, lineAlign, fragment, progress, chapterEnd, paginate) align to physical pixels", async (t) => {
  for (const { vertical, dpr } of [
    { vertical: false, dpr: 1 },
    { vertical: false, dpr: 1.5 },
    { vertical: true, dpr: 1 },
    { vertical: true, dpr: 1.25 },
  ]) {
    const { window, dispose } = await installEngine("continuous");
    t.after(dispose);
    const model = attachScrollModel(window, { vertical, dpr });
    const r = window.fushiReader;

    // 1. scrollToCharOffset (positive offset with fractional glyph rect)
    model.setRaw(vertical ? -300.3 : 300.3);
    r.collapsedRangeAtCharOffset = () => ({
      startContainer: window.document.body.firstChild.firstChild,
      startOffset: 0,
      getBoundingClientRect: () => ({ left: 100.3, right: 120.3, top: 245.4, bottom: 265.4, width: 20, height: 20 }),
      cloneRange() {
        return {
          setStart() {},
          setEnd() {},
          getClientRects: () => [{ left: 100.3, right: 120.3, top: 245.4, bottom: 265.4, width: 20, height: 20 }],
        };
      },
    });
    r.scrollToCharOffset(5);
    assertPhysicalAligned(model.pos, dpr, `scrollToCharOffset vertical=${vertical} dpr=${dpr}`);

    // 2. scrollToCharOffset(<=0, undefined, fractional hintScroll)
    r.scrollToCharOffset(0, undefined, vertical ? -250.37 : 250.37);
    assertPhysicalAligned(model.pos, dpr, `scrollToCharOffset(0, hint) vertical=${vertical} dpr=${dpr}`);

    // 3. scrollToTarget (fractional rect + 0.15 margin)
    model.setRaw(vertical ? -100.2 : 100.2);
    r.getRect = () => (vertical
      ? { left: -210.3, right: -190.3, top: 40, bottom: 60, width: 20, height: 20 }
      : { left: 20, right: 200, top: 912.37, bottom: 940.37, width: 180, height: 28 });
    r.scrollToTarget({});
    assertPhysicalAligned(model.pos, dpr, `scrollToTarget vertical=${vertical} dpr=${dpr}`);

    // 4. _lineAlignAudioCue (fractional rect + fractional halfLeading)
    model.setRaw(vertical ? -150.2 : 150.2);
    const fakeSpan = {
      getClientRects: () => [
        vertical
          ? { left: -50.3, right: -28.3, top: 10, bottom: 200, width: 22, height: 190 }
          : { left: 20, right: 220, top: 940.35, bottom: 962.35, width: 200, height: 22 },
      ],
    };
    r.audioCueChars = () => [];
    r._lineAlignAudioCue(fakeSpan, null);
    assertPhysicalAligned(model.pos, dpr, `_lineAlignAudioCue vertical=${vertical} dpr=${dpr}`);

    // 5. alignToFragmentTarget (scrollIntoView lands on fractional position)
    const p = window.document.querySelector("p");
    p.id = "frag-1";
    p.scrollIntoView = () => { model.setRaw(vertical ? -412.37 : 412.37); };
    assert.equal(r.alignToFragmentTarget("frag-1"), true);
    assertPhysicalAligned(model.pos, dpr, `alignToFragmentTarget vertical=${vertical} dpr=${dpr}`);

    // 6. scrollToProgressContinuous (scrollIntoView lands on fractional position)
    r.findNodeAtProgress = () => ({ parentElement: { scrollIntoView: () => model.setRaw(vertical ? -518.63 : 518.63) } });
    r.scrollToProgressContinuous(0.5);
    assertPhysicalAligned(model.pos, dpr, `scrollToProgressContinuous vertical=${vertical} dpr=${dpr}`);

    // 7. scrollToChapterEnd (scrollIntoView + inset clearance lands on fractional position)
    const last = window.document.body.lastElementChild;
    last.getBoundingClientRect = () => ({ left: 10.3, right: 300.3, top: 700.3, bottom: 750.3, width: 290, height: 50 });
    last.scrollIntoView = () => { model.setRaw(vertical ? -620.43 : 620.43); };
    r.scrollToChapterEnd();
    assertPhysicalAligned(model.pos, dpr, `scrollToChapterEnd vertical=${vertical} dpr=${dpr}`);

    // 8. paginate from an unaligned offset lands aligned
    model.setRaw(vertical ? -100.37 : 100.37);
    assert.equal(r.paginate("forward"), "scrolled");
    assertPhysicalAligned(model.pos, dpr, `paginate vertical=${vertical} dpr=${dpr}`);
  }
});

test("continuous: snapping does not falsely clear an active lookup selection", async (t) => {
  const { window, dispose } = await installEngine("continuous");
  t.after(dispose);
  const model = attachScrollModel(window, { vertical: false, dpr: 1 });
  let cleared = 0;
  window.fushiReader._clearSelectionOnViewportChange = () => { cleared++; };
  model.setRaw(200.4);
  model.fireScroll();
  cleared = 0; // simulate user tapping a word right after scroll stops
  model.fireScrollEnd();
  assert.equal(model.pos, 200);
  // Deliver the async scroll event caused by the snap write itself.
  model.fireScroll();
  assert.equal(cleared, 0, "subpixel snap must not clear a fresh selection");
});

for (const mode of ["paginated", "vn"]) {
  test(`${mode}: unaffected by continuous scroll pixel snapping`, async (t) => {
    const { window, errors, dispose } = await installEngine(mode);
    t.after(dispose);
    assert.deepEqual(errors, []);
    let scrollToCalls = 0;
    window.scrollTo = () => { scrollToCalls++; };
    window.document.dispatchEvent(new window.Event("scroll", { bubbles: false }));
    window.document.dispatchEvent(new window.Event("scrollend", { bubbles: false }));
    await new Promise((r) => setTimeout(r, 150));
    assert.equal(scrollToCalls, 0, `${mode} must not trigger continuous snap writes`);
    assert.equal(window.fushiReader.viewportScrollsNatively(), false);
  });
}
