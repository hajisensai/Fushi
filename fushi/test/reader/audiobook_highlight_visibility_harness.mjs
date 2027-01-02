// Issue #6279: verify all 4 combinations of (background ON/OFF x textColor ON/OFF)
// across paginated, continuous, and VN modes, including books with author CSS/inline
// colors, <ruby>/<rb>/<rt>, links, both sasayaki (wrap + Range) and selector (.fushi-active)
// cues, live hot-toggling, and lookup priority (BUG-125).
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { readPayload } from './reader_harness_support.js';

const payload = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}

const RUN = String.raw`(async (cfg) => {
  const frames = () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  const restored = await Promise.race([
    window.__fushiRestored.then(() => true),
    new Promise((r) => setTimeout(() => r(false), 30000)),
  ]);
  if (!restored) throw new Error('reader engine never reported onRestoreComplete');
  await frames();

  const R = window.fushiReader;
  const styleEl = document.getElementById('fushi-reader-style');
  const root = () => document.querySelector('.fushi-vn-content') || document.body;

  function parseRgba(str) {
    const m = /rgba?\(([^)]+)\)/.exec(str || '');
    if (!m) return null;
    const parts = m[1].split(/[\s,/]+/).filter(Boolean).map(Number);
    if (parts.length < 3) return null;
    return [parts[0], parts[1], parts[2], parts.length > 3 ? parts[3] : 1];
  }

  function sameRgb(a, b) {
    const pa = parseRgba(a);
    const pb = parseRgba(b);
    if (!pa || !pb) return false;
    return Math.abs(pa[0] - pb[0]) <= 2 && Math.abs(pa[1] - pb[1]) <= 2 && Math.abs(pa[2] - pb[2]) <= 2;
  }

  function laneAlpha() {
    const lanes = [...document.querySelectorAll('fushi-hl-lane[data-hl="fushi-sentence-audio"]')];
    if (!lanes.length) return 0;
    const rgba = parseRgba(getComputedStyle(lanes[0]).backgroundColor);
    return rgba ? rgba[3] : 0;
  }

  function inspectSasayaki(expectedTextRgb) {
    const r = root();
    const p = r.querySelector('#s1');
    const wrappers = [...r.querySelectorAll('.fushi-sentence-audio-cue.fushi-sentence-audio-active')];
    const logicalHl = CSS.highlights && CSS.highlights.get('fushi-sentence-audio');
    const paintedHl = CSS.highlights && HighlightRegistry.prototype.get.call(CSS.highlights, 'fushi-sentence-audio');
    const innerImp = r.querySelector('.inner-imp');
    const authorSpanImp = r.querySelector('.author-span-imp');
    const inlineGreen = r.querySelector('.inline-green');
    const inlineImp = r.querySelector('.inline-imp');
    const link = r.querySelector('a');
    const rb = r.querySelector('rb');

    function effectiveColor(el) {
      if (!el) return null;
      const w = el.querySelector('.fushi-sentence-audio-cue.fushi-sentence-audio-active');
      if (w) return getComputedStyle(w).color;
      if (paintedHl && paintedHl.size > 0) {
        let covered = false;
        const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
        for (let n = walker.nextNode(); n; n = walker.nextNode()) {
          paintedHl.forEach((range) => {
            if (range.intersectsNode(n)) covered = true;
          });
        }
        if (covered) return getComputedStyle(el, '::highlight(fushi-sentence-audio)').color;
      }
      return getComputedStyle(el).color;
    }

    const baseWrapper = wrappers[0] || null;
    const baseColor = baseWrapper
      ? getComputedStyle(baseWrapper).color
      : (paintedHl && paintedHl.size > 0
        ? getComputedStyle(p, '::highlight(fushi-sentence-audio)').color
        : getComputedStyle(p).color);

    return {
      laneAlpha: laneAlpha(),
      wrappers: wrappers.length,
      logicalRanges: logicalHl ? logicalHl.size : 0,
      paintedRanges: paintedHl ? paintedHl.size : 0,
      baseColor,
      baseMatchesExpected: expectedTextRgb ? sameRgb(baseColor, expectedTextRgb) : null,
      innerImpColor: effectiveColor(innerImp),
      innerImpMatches: expectedTextRgb ? sameRgb(effectiveColor(innerImp), expectedTextRgb) : null,
      authorSpanImpColor: effectiveColor(authorSpanImp),
      authorSpanImpMatches: expectedTextRgb ? sameRgb(effectiveColor(authorSpanImp), expectedTextRgb) : null,
      inlineGreenColor: effectiveColor(inlineGreen),
      inlineGreenMatches: expectedTextRgb ? sameRgb(effectiveColor(inlineGreen), expectedTextRgb) : null,
      inlineImpColor: effectiveColor(inlineImp),
      inlineImpMatches: expectedTextRgb ? sameRgb(effectiveColor(inlineImp), expectedTextRgb) : null,
      linkColor: effectiveColor(link),
      linkMatches: expectedTextRgb ? sameRgb(effectiveColor(link), expectedTextRgb) : null,
      rbColor: effectiveColor(rb),
      rbMatches: expectedTextRgb ? sameRgb(effectiveColor(rb), expectedTextRgb) : null,
    };
  }

  async function applyCss(css, useReanchor) {
    if (!useReanchor) {
      styleEl.textContent = css;
      await frames();
      return;
    }
    const off = R.beginStyleReanchor(styleEl, css);
    await frames();
    if (off >= 0) R.commitStyleReanchor();
    await frames();
  }

  const out = {};

  // 1) Start with bg=ON, text=OFF (default)
  R.highlightSentenceAudioCue('c1', true);
  await frames();
  out.combo1_bgOn_textOff = inspectSasayaki(null);

  // 2) Live toggle (direct swap, simulating reanchorWillRun=false) -> bg=OFF, text=OFF (fallback)
  await applyCss(cfg.cssBgOffTextOff, false);
  out.combo2_directSwap = inspectSasayaki(cfg.expectedFallbackRgb);

  // 3) Live toggle (full reanchor) -> bg=OFF, text=OFF (fallback)
  await applyCss(cfg.cssBgOffTextOff, true);
  out.combo2_reanchor = inspectSasayaki(cfg.expectedFallbackRgb);

  // 4) Live toggle -> bg=OFF, text=ON (custom red)
  await applyCss(cfg.cssBgOffTextOn, true);
  out.combo3_bgOff_textOn = inspectSasayaki(cfg.expectedCustomRgb);

  // 5) Live toggle -> bg=ON, text=ON (both background AND custom red)
  await applyCss(cfg.cssBgOnTextOn, true);
  out.combo4_bgOn_textOn = inspectSasayaki(cfg.expectedCustomRgb);

  // 6) Lookup priority (BUG-125): lookup ruby overlapping active audio yields to lookup text color
  {
    const r = root();
    const ruby = r.querySelector('ruby');
    const rb = r.querySelector('rb');
    if (ruby && rb) {
      ruby.classList.add('fushi-selection-ruby-active');
      await frames();
      const w = rb.querySelector('.fushi-sentence-audio-cue.fushi-sentence-audio-active');
      out.lookupYieldColor = getComputedStyle(w || rb).color;
      ruby.classList.remove('fushi-selection-ruby-active');
      await frames();
    }
  }

  // 7) Selector cue (.fushi-active): test bg=OFF, text=ON across author colors + live reanchor survival
  R.clearSentenceAudioCue();
  await applyCss(cfg.cssBgOnTextOff, true);
  if (cfg.mode === 'vn') {
    await R.highlightSelectorCue('[data-cue-id="0"]', true, false, false);
  } else {
    document.querySelector('[data-cue-id="0"]').classList.add('fushi-active');
  }
  await frames();
  // Live toggle bg ON -> OFF while selector cue is active
  await applyCss(cfg.cssBgOffTextOn, true);
  {
    const r = root();
    const p = r.querySelector('#s1');
    const innerImp = r.querySelector('.inner-imp');
    const authorSpanImp = r.querySelector('.author-span-imp');
    const inlineGreen = r.querySelector('.inline-green');
    const inlineImp = r.querySelector('.inline-imp');
    const link = r.querySelector('a');
    const rb = r.querySelector('rb');
    out.selectorCueAfterReanchor = {
      active: !!p && p.classList.contains('fushi-active'),
      laneAlpha: laneAlpha(),
      pColor: p ? getComputedStyle(p).color : null,
      pMatches: p ? sameRgb(getComputedStyle(p).color, cfg.expectedCustomRgb) : false,
      innerImpColor: innerImp ? getComputedStyle(innerImp).color : null,
      innerImpMatches: innerImp ? sameRgb(getComputedStyle(innerImp).color, cfg.expectedCustomRgb) : false,
      inlineGreenColor: inlineGreen ? getComputedStyle(inlineGreen).color : null,
      inlineGreenMatches: inlineGreen ? sameRgb(getComputedStyle(inlineGreen).color, cfg.expectedCustomRgb) : false,
      inlineImpColor: inlineImp ? getComputedStyle(inlineImp).color : null,
      inlineImpMatches: inlineImp ? sameRgb(getComputedStyle(inlineImp).color, cfg.expectedCustomRgb) : false,
      linkColor: link ? getComputedStyle(link).color : null,
      linkMatches: link ? sameRgb(getComputedStyle(link).color, cfg.expectedCustomRgb) : false,
      rbColor: rb ? getComputedStyle(rb).color : null,
      rbMatches: rb ? sameRgb(getComputedStyle(rb).color, cfg.expectedCustomRgb) : false,
    };
  }

  return out;
})`;

const driver = await launchChromeDriver();
const failures = [];
let checked = 0;

function checkRecolored(prefix, res, expectBg) {
  const fail = (msg) => failures.push(`${prefix}: ${msg}`);
  if (expectBg) {
    if (!(res.laneAlpha > 0.05)) fail(`expected visible background lane (alpha=${res.laneAlpha})`);
  } else {
    if (!(res.laneAlpha === 0)) fail(`expected transparent background lane (alpha=${res.laneAlpha})`);
  }
  if (res.wrappers === 0 && res.paintedRanges === 0) {
    fail(`neither wrappers nor painted CSS.highlights ranges (logical=${res.logicalRanges}, painted=${res.paintedRanges})`);
  }
  if (!res.baseMatchesExpected) fail(`base text color mismatch: ${res.baseColor}`);
  if (!res.innerImpMatches) fail(`inner !important span color mismatch: ${res.innerImpColor}`);
  if (!res.authorSpanImpMatches) fail(`author #id span !important wrapper color mismatch: ${res.authorSpanImpColor}`);
  if (!res.inlineGreenMatches) fail(`inline style span color mismatch: ${res.inlineGreenColor}`);
  if (!res.inlineImpMatches) fail(`inline !important span color mismatch: ${res.inlineImpColor}`);
  if (!res.linkMatches) fail(`link color mismatch: ${res.linkColor}`);
  if (!res.rbMatches) fail(`ruby <rb> color mismatch: ${res.rbColor}`);
}

try {
  for (const tc of payload.cases) {
    const res = await driver.evalOnPage(tc.html, `(${RUN})(${JSON.stringify(tc.cfg)})`);
    const pfx = tc.name;

    // Combo 1: bg ON, text OFF -> visible background lane, book inline green color preserved!
    if (!(res.combo1_bgOn_textOff.laneAlpha > 0.05)) {
      failures.push(`${pfx} combo1: expected visible background lane (alpha=${res.combo1_bgOn_textOff.laneAlpha})`);
    }
    if (res.combo1_bgOn_textOff.inlineGreenColor !== 'rgb(0, 119, 0)') {
      failures.push(`${pfx} combo1: expected book inline green preserved, got ${res.combo1_bgOn_textOff.inlineGreenColor}`);
    }

    // Combo 2 (direct swap & reanchor): bg OFF, text OFF -> transparent lane + fallback color everywhere
    checkRecolored(`${pfx} combo2-directSwap`, res.combo2_directSwap, false);
    checkRecolored(`${pfx} combo2-reanchor`, res.combo2_reanchor, false);

    // Combo 3: bg OFF, text ON -> transparent lane + custom color everywhere
    checkRecolored(`${pfx} combo3-bgOff-textOn`, res.combo3_bgOff_textOn, false);

    // Combo 4: bg ON, text ON -> visible background lane + custom color everywhere
    checkRecolored(`${pfx} combo4-bgOn-textOn`, res.combo4_bgOn_textOn, true);

    // Lookup priority (BUG-125): when selectionTextColor is set (white), lookup ruby yields to white
    if (tc.expectedLookupYieldRgb && res.lookupYieldColor !== tc.expectedLookupYieldRgb) {
      failures.push(`${pfx} lookupYield: expected ${tc.expectedLookupYieldRgb}, got ${res.lookupYieldColor}`);
    }

    // Selector cue (.fushi-active): survives reanchor in VN AND recolors all author-colored descendants
    const sel = res.selectorCueAfterReanchor;
    if (!sel.active) failures.push(`${pfx} selectorCue: .fushi-active lost after style reanchor`);
    if (!(sel.laneAlpha === 0)) failures.push(`${pfx} selectorCue: expected transparent lane (alpha=${sel.laneAlpha})`);
    if (!sel.pMatches) failures.push(`${pfx} selectorCue: p color mismatch: ${sel.pColor}`);
    if (!sel.innerImpMatches) failures.push(`${pfx} selectorCue: inner !important color mismatch: ${sel.innerImpColor}`);
    if (!sel.inlineGreenMatches) failures.push(`${pfx} selectorCue: inline green color mismatch: ${sel.inlineGreenColor}`);
    if (!sel.inlineImpMatches) failures.push(`${pfx} selectorCue: inline !important color mismatch: ${sel.inlineImpColor}`);
    if (!sel.linkMatches) failures.push(`${pfx} selectorCue: link color mismatch: ${sel.linkColor}`);
    if (!sel.rbMatches) failures.push(`${pfx} selectorCue: ruby <rb> color mismatch: ${sel.rbColor}`);

    checked++;
  }
} finally {
  driver.close();
}

if (failures.length) {
  console.log('FAIL\n' + failures.join('\n'));
  process.exit(1);
}
console.log(`PASS ${checked} audiobook highlight visibility cases`);
