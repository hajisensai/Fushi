// BUG-2779 behavior test: the WebKit ruby metrics script turns the measured font
// geometry into --fushi-ruby-pull.
//
// Root cause: the Apple ruby rule pulled annotations toward the base by a fixed
// -0.2em, calibrated on Hiragino whose content area is ~1em. With Klee One
// (ascent + descent = 1.45em) the annotation sat 8.3px (ink) away from its own
// column on iOS and hugged the previous one. The fix measures a real <ruby> in the
// page and writes the gap as a multiple of the annotation font size.
//
// BUG-2810: the probe must only trust annotation / base boxes laid out as ONE
// fragment — a page-top annotation split across two columns reports the union of
// both pages and clamped the pull to 1.5 (see the cases at the end).
//
// Executes kReaderRubyMetricsJs verbatim (extracted from
// reader_ruby_metrics_script.dart) on a fake DOM whose rects are the ones measured
// on the iOS 26.5 simulator (22px body, 9.9px annotations).
//
// Run: node fushi/test/reader/reader_ruby_metrics_behavior_test.js
// (driven from reader_ruby_metrics_script_test.dart inside `flutter test`).
'use strict';

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const {
  engineFile,
  installFushiSelection,
  closestByTagList,
} = require('../helpers/reader_engine_js.cjs');
const script = engineFile('ruby_metrics');

// 「哪些文本算正文」与 ruby 元素的取法（isNonBodyText / rubiesIn / rubyTextOf，见 BUG-5742）
// 只在 selection.js 写一次：度量脚本经它们跳过注音找基字。这里用 selection.js 装出来的生产
// 实现（共用 helper，不切原文、不另写标签列表），fake 元素的 closest 按标签名匹配选择器列表。
function tagClosest(el) {
  return (selector) => closestByTagList(el, selector);
}
const productionSelection = installFushiSelection({
  window: {},
  Node: { ELEMENT_NODE: 1, TEXT_NODE: 3 },
});
const fushiSelection = Object.assign(Object.create(productionSelection), {
  // selection.js 的 bodyTextWalker：文档序里 isNonBodyText 之外的文本节点（fake DOM 没有
  // 真 TreeWalker，按同一判据过滤）。
  bodyTextWalker(root) {
    const texts = [];
    const walk = (n) => {
      if (n.nodeType === 3) { if (!this.isNonBodyText(n)) texts.push(n); return; }
      (n.childNodes || []).forEach(walk);
    };
    walk(root);
    let i = 0;
    return { nextNode: () => texts[i++] || null };
  },
});

// One fake <ruby>. `rtRects` / `baseRects` are what getClientRects() returns, so a
// ruby whose annotation was split across two columns (BUG-2810) has two rt rects.
function makeRuby(spec, opts) {
  const rt = {
    nodeType: 1, tagName: 'RT',
    getClientRects: () => spec.rtRects,
  };
  const rtText = { nodeType: 3, nodeValue: 'まれ', parentNode: rt, parentElement: rt };
  rt.childNodes = [rtText];
  rt.closest = tagClosest(rt);
  const baseText = { nodeType: 3, nodeValue: spec.baseText || '稀', baseRects: spec.baseRects };
  const ruby = {
    nodeType: 1, tagName: 'RUBY',
    querySelector: (s) => (s === 'rt' ? rt : null),
  };
  ruby.closest = tagClosest(ruby);
  rt.parentNode = ruby;
  // BUG-2806: the audiobook follow highlight wraps the base text in a span INSIDE
  // the ruby; the probe must still find it.
  if (spec.wrappedBase) {
    const wrapper = { nodeType: 1, tagName: 'SPAN', childNodes: [baseText], parentNode: ruby };
    wrapper.closest = tagClosest(wrapper);
    baseText.parentNode = wrapper;
    baseText.parentElement = wrapper;
    ruby.childNodes = [wrapper, rt];
  } else {
    baseText.parentNode = ruby;
    baseText.parentElement = ruby;
    ruby.childNodes = [baseText, rt];
  }
  return { ruby, rt, baseText, fs: opts.fs, rfs: opts.rfs };
}

function run(opts) {
  const props = {};
  const specs = opts.rubies || [{
    wrappedBase: opts.wrappedBase,
    rtRects: [opts.rtRect],
    baseRects: [opts.baseRect],
  }];
  const rubies = specs.map((spec) => makeRuby(spec, opts));
  const measured = [];
  const styles = new Map();
  for (let idx = 0; idx < rubies.length; idx++) {
    const r = rubies[idx];
    const spec = specs[idx];
    const rfs = spec.rfs !== undefined ? spec.rfs : opts.rfs;
    const fs = spec.fs !== undefined ? spec.fs : opts.fs;
    const fam = spec.fontFamily || 'X';
    // HXZ2hLIoCi: computed `ruby-position` of the ruby and `margin-block-end` of the
    // rt (px). Left unset by the older cases, which then carry no rect positions either.
    styles.set(r.ruby, {
      fontSize: fs + 'px', writingMode: opts.wm, fontStyle: 'normal', fontWeight: '400', fontFamily: fam,
      getPropertyValue: (k) => (k === 'ruby-position' ? opts.rubyPosition || '' : ''),
    });
    styles.set(r.rt, {
      fontSize: rfs + 'px', writingMode: opts.wm, fontStyle: 'normal', fontWeight: '400', fontFamily: fam,
      getPropertyValue: (k) => {
        if (k !== 'margin-block-end') return '';
        const v = typeof opts.marginEnd === 'function' ? opts.marginEnd() : opts.marginEnd;
        return v === undefined ? '' : v + 'px';
      },
    });
  }
  const root = {
    style: { setProperty: (k, v) => { props[k] = v; } },
  };
  const rafQueue = [];
  // BUG-2810 (VN): which rubies are currently in the body, and the observers the
  // script registered, so a test can drive later screen swaps / style swaps.
  let rubiesInBody = !opts.noRuby;
  let probes = 0;
  let snapReads = 0;
  let frames = 0;
  const observers = [];
  function FakeMutationObserver(cb) {
    this.observe = (target) => observers.push({ target, cb });
  }
  const body = {
    getElementsByTagName: () => { probes++; return rubiesInBody ? rubies.map((r) => r.ruby) : []; },
  };
  if (opts.bodyStyle) {
    styles.set(body, opts.bodyStyle);
  }
  const styleEl = { id: 'fushi-reader-style' };
  const sandbox = {
    window: { MutationObserver: FakeMutationObserver, fushiSelection },
    MutationObserver: FakeMutationObserver,
    document: {
      documentElement: root,
      body,
      createRange: () => {
        const range = {
          setStart(n, i) { range.node = n; range.start = i; },
          setEnd(n, i) {
            assert.strictEqual(n, range.node, 'range must stay inside one text node');
            range.end = i;
          },
          getClientRects() {
            const r = rubies.find((x) => x.baseText === range.node);
            assert.ok(r, 'must measure a ruby base text node');
            measured.push(range.node.nodeValue.slice(range.start, range.end));
            return range.node.baseRects;
          },
        };
        return range;
      },
      createElement: () => ({
        getContext: () => ({
          font: '',
          measureText: function() {
            const size = parseFloat(this.font.split(' ')[2]);
            const k = size / opts.fs;
            return {
              fontBoundingBoxAscent: opts.canvas.ascent * k,
              fontBoundingBoxDescent: opts.canvas.descent * k,
              actualBoundingBoxAscent: opts.canvas.inkAscent * k,
              actualBoundingBoxDescent: opts.canvas.inkDescent * k,
            };
          },
        }),
      }),
      getElementById: (id) => (id === 'fushi-reader-style' && !opts.noStyleElement ? styleEl : null),
      fonts: null,
      createTreeWalker: (root) => {
        const texts = [];
        (function walk(n) {
          if (n.nodeType === 3) { texts.push(n); return; }
          (n.childNodes || []).forEach(walk);
        })(root);
        let i = 0;
        return { nextNode: () => texts[i++] || null };
      },
    },
    NodeFilter: { SHOW_TEXT: 4 },
    getComputedStyle: (el) => {
      if (el === root) {
        return {
          getPropertyValue: (k) => {
            if (k !== '--fushi-ruby-snap') return '';
            snapReads++;
            return opts.snap === false ? '' : ' 1';
          },
        };
      }
      return styles.get(el);
    },
    requestAnimationFrame: (fn) => rafQueue.push(fn),
    isFinite,
    Math,
  };
  vm.createContext(sandbox);
  vm.runInContext(script, sandbox);
  const flush = () => { while (rafQueue.length) { frames++; rafQueue.shift()(); } };
  flush();
  if (opts.measured) opts.measured.push(...measured);
  if (opts.after) {
    const fire = (target) => observers.filter((o) => o.target === target).forEach((o) => o.cb([]));
    opts.after({
      pull: () => props['--fushi-ruby-pull'],
      showRubies: (v) => { rubiesInBody = v; },
      clearPull: () => { delete props['--fushi-ruby-pull']; },
      bodyMutation: () => { fire(body); flush(); },
      styleMutation: () => { fire(styleEl); flush(); },
      probes: () => probes,
      snapReads: () => snapReads,
      frames: () => frames,
    });
  }
  return props['--fushi-ruby-pull'];
}

const klee = { ascent: 26, descent: 7, inkAscent: 17.484375, inkDescent: 1.796875 };
const hira = { ascent: 20, descent: 3, inkAscent: 18.421875, inkDescent: 1.6875 };

// Vertical, Klee One: base content area 33px, rt box 15px (simulator rects).
assert.strictEqual(run({
  wm: 'vertical-rl', fs: 22, rfs: 9.9, canvas: klee,
  baseRect: { width: 33, height: 22 }, rtRect: { width: 15, height: 22 },
}), '0.813', 'Klee One vertical: (5.5 + 2.55) / 9.9');

// BUG-2806: base text wrapped by the audiobook follow highlight inside the ruby.
assert.strictEqual(run({
  wrappedBase: true, wm: 'vertical-rl', fs: 22, rfs: 9.9, canvas: klee,
  baseRect: { width: 33, height: 22 }, rtRect: { width: 15, height: 22 },
}), '0.813', 'base text inside a highlight wrapper is still measured');

// Vertical, Hiragino: stays at the legacy ~0.1 (default of the CSS var).
assert.strictEqual(run({
  wm: 'vertical-rl', fs: 22, rfs: 9.9, canvas: hira,
  baseRect: { width: 23, height: 22 }, rtRect: { width: 11, height: 22 },
}), '0.106', 'Hiragino vertical keeps the BUG-2724 calibration');

// Horizontal uses canvas ink centre for the em box: Klee pulls far more than Hiragino.
const hk = Number(run({
  wm: 'horizontal-tb', fs: 22, rfs: 9.9, canvas: klee,
  baseRect: { width: 22, height: 33 }, rtRect: { width: 22, height: 15 },
}));
const hh = Number(run({
  wm: 'horizontal-tb', fs: 22, rfs: 9.9, canvas: hira,
  baseRect: { width: 22, height: 23 }, rtRect: { width: 22, height: 11 },
}));
assert.ok(hk > 0.7 && hk < 1.0, 'Klee One horizontal pull ' + hk);
assert.ok(hh > 0.05 && hh < 0.2, 'Hiragino horizontal pull ' + hh);

// No snap marker (Blink CSS) or no ruby in the chapter → nothing written.
assert.strictEqual(run({
  snap: false, wm: 'vertical-rl', fs: 22, rfs: 9.9, canvas: klee,
  baseRect: { width: 33, height: 22 }, rtRect: { width: 15, height: 22 },
}), undefined, 'without --fushi-ruby-snap the script must stay inert');
assert.strictEqual(run({
  noRuby: true, wm: 'vertical-rl', fs: 22, rfs: 9.9, canvas: klee,
  baseRect: { width: 33, height: 22 }, rtRect: { width: 15, height: 22 },
}), undefined, 'no ruby → keep the CSS default');

// BUG-2810: in paginated multicol the annotation of a ruby on a page's first line
// can stick out past the column top and get split into the previous column. Its
// rt then has two client rects and the bounding box is the union of both pages
// (iOS simulator, real Oregairu chapter at 42px: 385.9 x 818). Measuring that
// clamped the pull to 1.5 and pushed every annotation of the chapter into its
// base glyphs. The split ruby must be skipped and the next one measured.
// Rects below are the simulator's at 42px (rt 18.9px): base 62, whole rt 28.
const split = { rtRects: [{ width: 7, height: 42 }, { width: 21, height: 42 }], baseRects: [{ width: 62, height: 42 }] };
const whole = { rtRects: [{ width: 28, height: 42 }], baseRects: [{ width: 62, height: 42 }] };
assert.strictEqual(run({
  wm: 'vertical-rl', fs: 42, rfs: 18.9, canvas: klee, rubies: [split, whole],
}), '0.770', 'a column-split annotation is skipped; the next ruby gives (10 + 4.55) / 18.9');
assert.strictEqual(run({
  wm: 'vertical-rl', fs: 42, rfs: 18.9, canvas: klee, rubies: [split, split],
}), undefined, 'every candidate split → keep the previous value instead of writing a union');

// A base whose Range is not one box is skipped the same way.
assert.strictEqual(run({
  wm: 'vertical-rl', fs: 42, rfs: 18.9, canvas: klee,
  rubies: [{ rtRects: whole.rtRects, baseRects: [{ width: 62, height: 20 }, { width: 62, height: 22 }] }, whole],
}), '0.770', 'a base split into two boxes is skipped');

// Only the first non-blank character of the base is measured (content area is the
// same for every glyph of the font); a leading surrogate pair stays whole.
const measured = [];
assert.strictEqual(run({
  wm: 'vertical-rl', fs: 42, rfs: 18.9, canvas: klee, measured,
  rubies: [{ ...whole, baseText: '\n　平塚' }],
}), '0.770');
run({
  wm: 'vertical-rl', fs: 42, rfs: 18.9, canvas: klee, measured,
  rubies: [{ ...whole, baseText: '\u{20BB7}野' }],
});
assert.deepStrictEqual(measured, ['平', '\u{20BB7}'], 'first non-blank code point of the base');

// BUG-2810 (VN): VN moves the chapter into a detached source root and the body
// only ever holds the current screen. When the reader opens on a screen without
// furigana nothing can be measured at install time, and before the fix the probe
// never ran again — on the iOS simulator the variable stayed unset in VN mode and
// Klee One annotations sat 0.98em from their base. Body mutations (screen swaps)
// must retry until one measurement succeeds, then stop costing anything.
run({
  noRuby: true, wm: 'vertical-rl', fs: 42, rfs: 18.9, canvas: klee, rubies: [whole],
  after(ctl) {
    assert.strictEqual(ctl.pull(), undefined, 'first VN screen has no furigana → nothing yet');
    ctl.bodyMutation();
    assert.strictEqual(ctl.pull(), undefined, 'still no furigana on the next screen');
    ctl.showRubies(true);
    ctl.bodyMutation();
    assert.strictEqual(ctl.pull(), '0.770', 'a screen with furigana gets measured');
    const probes = ctl.probes();
    ctl.clearPull();
    ctl.bodyMutation();
    assert.strictEqual(ctl.probes(), probes, 'once measured, screen swaps do not re-probe');
    assert.strictEqual(ctl.pull(), undefined);
    // A live style / font swap invalidates the value: re-measure, and keep
    // retrying on screen swaps if the current screen has no furigana.
    ctl.showRubies(false);
    ctl.styleMutation();
    assert.strictEqual(ctl.pull(), undefined);
    ctl.showRubies(true);
    ctl.bodyMutation();
    assert.strictEqual(ctl.pull(), '0.770', 'after a style swap the next furigana screen re-measures');
  },
});

// Blink never gets the snap marker, so nothing can ever be measured there. Before
// the fix `pending` stayed set forever and every body mutation (each VN screen swap,
// each highlight wrap) scheduled a frame just to count rubies. Without the marker the
// first measurement settles: later body mutations schedule nothing.
run({
  snap: false, wm: 'vertical-rl', fs: 42, rfs: 18.9, canvas: klee, rubies: [whole],
  after(ctl) {
    const frames = ctl.frames();
    const probes = ctl.probes();
    assert.strictEqual(ctl.snapReads(), 1, 'the marker is read once');
    ctl.bodyMutation();
    ctl.bodyMutation();
    assert.strictEqual(ctl.frames(), frames, 'no marker -> body mutations schedule no frame');
    assert.strictEqual(ctl.probes(), probes, 'no marker -> rubies are never counted again');
    assert.strictEqual(ctl.pull(), undefined);
    // A live style swap may bring the marker in: the script must look again.
    ctl.styleMutation();
    assert.strictEqual(ctl.snapReads(), 2, 'a style swap re-reads the marker');
    ctl.bodyMutation();
    assert.strictEqual(ctl.snapReads(), 2, 'and settles again');
  },
});
// The reading only counts once the reader stylesheet is in the document: without it
// "no marker" may just mean "not styled yet", so the script keeps waiting.
run({
  snap: false, noStyleElement: true, wm: 'vertical-rl', fs: 42, rfs: 18.9, canvas: klee, rubies: [whole],
  after(ctl) {
    const reads = ctl.snapReads();
    ctl.bodyMutation();
    assert.strictEqual(ctl.snapReads(), reads + 1, 'no reader stylesheet yet -> keep checking');
  },
});
// With the marker, a pending page without furigana reads the marker once, not per mutation.
run({
  noRuby: true, wm: 'vertical-rl', fs: 42, rfs: 18.9, canvas: klee, rubies: [whole],
  after(ctl) {
    ctl.bodyMutation();
    ctl.bodyMutation();
    assert.strictEqual(ctl.snapReads(), 1, 'the marker reading is cached while pending');
  },
});

// BUG-4936 (feedback HXZ2hLIoCi): iOS 18.2 (WebKit 18) pushed every annotation into its base. The
// model above assumes WebKit 26+, where the BUG-2472 `margin-block-start: -2em` only
// cancels the annotation's in-flow height. WebKit 18 also applies it to the
// annotation's position: the rt lands 2em (22px at rfs 11) inside the base. Rects
// below are Playwright WebKit 18.2 / 27.2 on the reporter's own chapter (22px, Apple
// ruby rule, rt 11px), measured with the CSS default pull 0.1 (margin-block-end
// -0.2em = -2.2px). The script must measure where the annotation really sits and
// subtract the engine's extra shift; on WebKit 26+ the extra shift is 0.
const vrect = (left, width) => ({ left, right: left + width, top: 502.3, bottom: 524.3, width, height: 22 });
const hrect = (top, height) => ({ left: 138, right: 160, top, bottom: top + height, width: 22, height });
// WebKit 18.2, vertical: rt [362.9, +12] sits on top of base [363, +25] (gap -25.1).
assert.strictEqual(run({
  wm: 'vertical-rl', fs: 22, rfs: 11, canvas: hira, marginEnd: -2.2,
  rubies: [{ rtRects: [vrect(362.9, 12)], baseRects: [vrect(363, 25)] }],
}), '-1.818', 'WebKit 18: (1.5 + 0.5) / 11 minus the 2em the engine adds');
// WebKit 27.2, vertical: annotation right where margin-block-end puts it (gap -2.2).
assert.strictEqual(run({
  wm: 'vertical-rl', fs: 22, rfs: 11, canvas: hira, marginEnd: -2.2,
  rubies: [{ rtRects: [vrect(385.2, 15)], baseRects: [vrect(362.4, 25)] }],
}), '0.318', 'WebKit 26+: no extra shift, same value as the pure font-metrics model');
// Re-measuring with the written value applied must give the same value (no drift):
// WebKit 18 with pull -1.818 → margin-block-end = +18.898px, rt back 3.102px into base.
assert.strictEqual(run({
  wm: 'vertical-rl', fs: 22, rfs: 11, canvas: hira, marginEnd: 18.898,
  rubies: [{ rtRects: [vrect(381, 12)], baseRects: [vrect(359.102, 25)] }],
}), '-1.818', 'WebKit 18 re-measure is stable');
// Horizontal on WebKit 18: rt bottom 65.2 inside base [41, +25] (gap -24.2).
const h18 = Number(run({
  wm: 'horizontal-tb', fs: 22, rfs: 11, canvas: hira, marginEnd: -2.2,
  rubies: [{ rtRects: [hrect(53.2, 12)], baseRects: [hrect(41, 25)] }],
}));
const h27 = Number(run({
  wm: 'horizontal-tb', fs: 22, rfs: 11, canvas: hira, marginEnd: -2.2,
  rubies: [{ rtRects: [hrect(41 - 15 + 2.2, 15)], baseRects: [hrect(41, 25)] }],
}));
assert.ok(Math.abs(h18 - (Number(run({
  wm: 'horizontal-tb', fs: 22, rfs: 11, canvas: hira,
  rubies: [{ rtRects: [hrect(53.2, 12)], baseRects: [hrect(41, 25)] }],
})) - 2)) < 1e-9, 'WebKit 18 horizontal: 2em taken back ' + h18);
assert.ok(h27 > 0 && h27 < 0.5, 'WebKit 26+ horizontal keeps the model value ' + h27);
// An annotation placed under the base is outside the model: no correction.
assert.strictEqual(run({
  wm: 'vertical-rl', fs: 22, rfs: 11, canvas: hira, marginEnd: -2.2, rubyPosition: 'under',
  rubies: [{ rtRects: [vrect(362.9, 12)], baseRects: [vrect(363, 25)] }],
}), '0.182', 'ruby-position under → model value only');

// B7: prefer body-prose <ruby> matching body's computed font-family & font-size
// over an earlier <h1> / decorative-font heading <ruby>.
{
  const heading = {
    fs: 36, rfs: 16.2, fontFamily: 'HeadingDisplay',
    rtRects: [{ width: 30, height: 36 }],
    baseRects: [{ width: 60, height: 36 }],
  };
  const prose = {
    fs: 22, rfs: 9.9, fontFamily: 'BodyMincho',
    rtRects: [{ width: 11, height: 22 }],
    baseRects: [{ width: 23, height: 22 }],
  };
  assert.strictEqual(run({
    wm: 'vertical-rl', fs: 22, rfs: 9.9, canvas: hira,
    bodyStyle: { fontFamily: 'BodyMincho', fontSize: '22px' },
    rubies: [heading, prose],
  }), '0.106', 'must calibrate from body-prose ruby, not heading display ruby');
  // Falls back to the first valid ruby when none match body.
  assert.strictEqual(run({
    wm: 'vertical-rl', fs: 22, rfs: 9.9, canvas: hira,
    bodyStyle: { fontFamily: 'OtherBody', fontSize: '22px' },
    rubies: [prose],
  }), '0.106', 'falls back to first valid ruby when no body-matching ruby exists');
}

console.log('all assertions passed');
