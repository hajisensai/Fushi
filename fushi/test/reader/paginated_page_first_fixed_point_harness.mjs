// Runs the production paginated engine shell in real headless Chrome and walks
// every page of a chapter in three geometries: horizontal, vertical (single
// strip, pages stacked along y) and the foldable book-posture vertical spread
// (CSS multicol rows with column-wrap: wrap, right page + left page, pages
// advancing right-to-left along x — the 'xr' turn axis).
//
// On every page: the page's first visible character f, saved and restored with
// restoreToCharOffset(f), must land back on the same page and be drawn on it.
// That is the save -> reopen fixed point: when f starts a soft-wrapped line,
// Chromium puts the collapsed caret at the END of the previous line, which is
// the previous page's last line; aligning that caret dropped every reopen one
// page back (BUG-3431 paged side). The spread additionally checks its axis and
// a backward walk that retraces the forward pages.
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { HARNESS_FONT_READY, HARNESS_FONT_STYLE } from '../dictionary/popup_harness_font.mjs';
import { readPayload } from './reader_harness_support.js';

const payload = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}

const PT = 24, PB = 32, PL = 20, PR = 28;
// The body fills the real viewport, as in production (the reader WebView is the
// viewport). cdp_client's window is not exactly its --window-size once headless
// chrome is subtracted (measured 1258x646), and a body larger or smaller than the
// viewport puts the caret probes and page edges in the wrong place.
const CONFIG = {
  viewMode: 'paginated', perfTraceEnabled: false,
  chromeTopInset: 0, chromeBottomInset: 0, dartPageWidth: 0, dartPageHeight: 0,
  initialFragment: null, initialCharOffset: -1, initialProgress: 0, sentenceAudioCues: null,
};

// One line of the BUG-3651 case: ends on 「。」, starts with a character that may
// begin a line, and has an inner 「。」 so the stop is not only at paragraph ends.
// The case draws in the harness font (every fullwidth glyph exactly 1em): with a
// system fallback the advance depends on the machine and on which text it is
// shaped with, and a line measured alone did not wrap where the chapter did.
const STOP_FONT = 'font-family:"Hiragino Sans";';
const STOP_LINE = 'これはテスト本文です。ページ分割の幾何を検証します。';

// Viewport [width, height] whose line length (the vertical body's content height,
// 100vh - PT - PB) holds exactly one STOP_LINE: at least its measured advance,
// less than that plus one more glyph. Measured in the same
// body CSS the case renders with, so the line ends on the 「。」 on every platform.
async function stopLineViewport(driver, width, fontSize) {
  const html = '<!doctype html><html><head><meta charset="utf-8">' + HARNESS_FONT_STYLE
    + '<style>html,body{margin:0;padding:0}'
    + `body{${STOP_FONT}writing-mode:vertical-rl;font-size:${fontSize}px;line-height:1.8}</style></head>`
    + `<body><span id="a">${STOP_LINE}</span><span id="g">こ</span></body></html>`;
  const m = await driver.evalOnPage(html, HARNESS_FONT_READY + ".then(() => ({ line: document.getElementById('a').getBoundingClientRect().height,"
    + " glyph: document.getElementById('g').getBoundingClientRect().height }))");
  // The viewport is integral, so the line is ceil(advance): STOP_LINE fits (a
  // line it exactly fills still holds it) and the next glyph does not.
  const line = Math.ceil(m.line);
  if (!(m.glyph > 0) || line >= m.line + m.glyph) {
    throw new Error('stop line measure ' + JSON.stringify(m));
  }
  return [width, line + PT + PB];
}

function page({ writingMode, spread, paragraphs, fontSize = 22, stopLines = 0 }) {
  const vertical = writingMode === 'vertical-rl';
  const css = 'html,body{margin:0;padding:0}html{overflow:hidden}'
    + `body{${stopLines ? STOP_FONT : ''}width:100vw;height:100vh;box-sizing:border-box;padding:${PT}px ${PR}px ${PB}px ${PL}px;`
    + `writing-mode:${writingMode};`
    + `column-width:${vertical ? `calc(100vh - ${PT + PB}px)` : `calc(100vw - ${PL + PR}px)`};`
    + `column-gap:22px;column-fill:auto;font-size:${fontSize}px;line-height:1.8;overflow:hidden}`
    + (vertical ? 'p{margin:0 1em 0 0}' : 'p{margin:0 0 1em 0}');
  // The trailing 「文章…章。」 matters: 「。」 may not start a line, so the wrap is
  // pushed back before 「章」 and that page-first 「章」 is exactly where the
  // collapsed caret is reported at the previous line's end. Varying the text
  // loses the case (a mutation run of the old caret anchor stayed green).
  // stopLines: each paragraph is STOP_LINE repeated stopLines times, and the
  // case's viewport makes the line exactly one STOP_LINE long (see
  // stopLineViewport), so every line but a paragraph's first starts right after
  // a 「。」 in the same text node, whatever the platform's fonts.
  const body = (i) => (stopLines
    ? STOP_LINE.repeat(stopLines)
    : `P${i} これはテスト本文です。ページ分割の幾何を検証するための十分な長さのダミーテキストを`
      + '並べています。文章文章文章文章文章文章文章文章。');
  const paras = Array.from({ length: paragraphs }, (_, i) => `<p>${body(i)}</p>`).join('\n');
  return `<!doctype html><html><head><meta charset="utf-8">${stopLines ? HARNESS_FONT_STYLE : ''}<style>${css}</style>`
    + (spread ? `<style>${payload.spreadCss}</style>` : '')
    + `</head><body>${paras}\n${payload.engine}\n`
    + `<script>window.__fushiInstallShell(${JSON.stringify(CONFIG)});</script></body></html>`;
}

const check = (expectAxis) => `(async () => {
  const r = window.fushiReader;
  const settle = () => new Promise(res => setTimeout(res, 40));
  const fails = [];
  await settle();
  const ctx0 = r.getScrollContext();
  if (ctx0.axis !== ${JSON.stringify(expectAxis)}) fails.push('axis ' + ctx0.axis);
  // Pages whose first unit directly follows a 「。」 in the same text node: the
  // inverse unit -> text-offset lookup used to stop on that 「。」, which is drawn
  // on the previous page (BUG-3651).
  const followsStop = (f) => {
    const w = r.createWalker();
    let run = 0, n;
    while ((n = w.nextNode())) {
      const c = r.countChars(n.textContent);
      if (run + c > f) {
        const o = window.fushiStudyUnits.unitStartOffset(n.textContent, f - run);
        return o > 0 && n.textContent[o - 1] === '。';
      }
      run += c;
    }
    return false;
  };
  let afterStop = 0;
  const forward = [];
  for (let i = 0; i < 300; i++) {
    const ctx = r.getScrollContext();
    const pos = r.getPagePosition(ctx);
    forward.push(pos);
    const f = r.getFirstVisibleCharOffset();
    if (f > 0) {
      if (followsStop(f)) afterStop++;
      if (!r.charOffsetOnCurrentPage(f)) fails.push('page ' + i + ': first char ' + f + ' not on page');
      await r.restoreToCharOffset(f);
      await settle();
      const back = r.getPagePosition(r.getScrollContext());
      if (Math.abs(back - pos) > 1) fails.push('page ' + i + ': first char ' + f + ' restores to ' + back + ' not ' + pos);
      r.setPagePosition(r.getScrollContext(), pos);
    }
    if (r.paginate('forward') === 'limit') break;
    r.finishPageTurnAnimation();
  }
  const backward = [];
  for (let i = 0; i < 300; i++) {
    backward.push(r.getPagePosition(r.getScrollContext()));
    if (r.paginate('backward') === 'limit') break;
    r.finishPageTurnAnimation();
  }
  backward.reverse();
  if (JSON.stringify(backward.map(Math.round)) !== JSON.stringify(forward.map(Math.round))) {
    fails.push('backward walk ' + JSON.stringify(backward.map(Math.round))
      + ' != forward ' + JSON.stringify(forward.map(Math.round)));
  }
  return { fails, pages: forward.length, pageSize: ctx0.pageSize, afterStop };
})()`;

const CASES = [
  ['horizontal', { writingMode: 'horizontal-tb', spread: false, paragraphs: 71 }, 'x'],
  ['horizontal (longer)', { writingMode: 'horizontal-tb', spread: false, paragraphs: 97 }, 'x'],
  ['vertical', { writingMode: 'vertical-rl', spread: false, paragraphs: 71 }, 'y'],
  ['vertical (longer)', { writingMode: 'vertical-rl', spread: false, paragraphs: 97 }, 'y'],
  ['vertical spread', { writingMode: 'vertical-rl', spread: true, paragraphs: 71 }, 'xr'],
  ['vertical spread (other parity)', { writingMode: 'vertical-rl', spread: true, paragraphs: 75 }, 'xr'],
  // Whether a page starts on a kinsoku-pushed wrap depends on the exact metrics;
  // two more font sizes keep the spread geometry inside the mutation net.
  ['vertical spread 20px', { writingMode: 'vertical-rl', spread: true, paragraphs: 83, fontSize: 20 }, 'xr'],
  ['vertical spread 26px', { writingMode: 'vertical-rl', spread: true, paragraphs: 83, fontSize: 26 }, 'xr'],
  // BUG-3651: pages that start right after a 「。」 drawn on the previous page,
  // where the old unit -> text-offset lookup stopped on that 「。」 and every
  // reopen fell one page back. The premise is built, not hoped for: the
  // viewport height is set from the measured advance of STOP_LINE (see
  // stopLineViewport), so every line ends on its 「。」 and nearly every page
  // starts right after one. Arithmetic on assumed glyph advances (1em per
  // fullwidth code unit, a fixed 1280x586 viewport) held on Windows but not on
  // Linux CI, whose fallback faces drew 0 such pages. requireAfterStop still
  // guards the premise. Must stay last: the viewport override persists for the
  // rest of the run.
  ['vertical spread 20px, lines end on 「。」', { writingMode: 'vertical-rl', spread: true, paragraphs: 40, fontSize: 20, stopLines: 6 }, 'xr',
    { stopLineViewportWidth: 1280, requireAfterStop: true }],
];

const driver = await launchChromeDriver();
let failed = 0;
try {
  const supported = await driver.evalOnPage('<!doctype html><body></body>', "CSS.supports('column-wrap', 'wrap')");
  for (const [name, opts, axis, extra = {}] of CASES) {
    if (opts.spread && !supported) {
      console.log(`skip ${name}: Chrome lacks column-wrap (needs 145+)`);
      continue;
    }
    const viewport = extra.stopLineViewportWidth
      ? await stopLineViewport(driver, extra.stopLineViewportWidth, opts.fontSize)
      : null;
    if (viewport) {
      // snap() is the driver's only Emulation.setDeviceMetricsOverride entry.
      await driver.snap('<!doctype html><body></body>', null, viewport[0], viewport[1]);
    }
    const res = await driver.evalOnPage(page(opts), check(axis));
    if (extra.requireAfterStop && res.afterStop === 0) {
      res.fails.push('no page starts right after 「。」; the case no longer exercises BUG-3651');
    }
    if (res.fails.length) {
      failed++;
      console.log(`FAIL ${name}${viewport ? ` @${viewport.join('x')}` : ''}: ${res.pages} pages, pageSize ${res.pageSize}, ${res.afterStop} after 「。」: ${res.fails.join('; ')}`);
    } else {
      console.log(`ok ${name}${viewport ? ` @${viewport.join('x')}` : ''}: ${res.pages} pages, pageSize ${res.pageSize}, ${res.afterStop} after 「。」`);
    }
  }
} finally {
  await driver.close();
}
if (failed) process.exit(1);
console.log('PASS paginated page-first fixed point');
