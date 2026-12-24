// Text must not be cut in any reader mode (PR #5431). Run by reader_text_clipping_chrome_test.dart:
// production reader CSS + production engine in real Chrome, only the Flutter bridge is a stub.
//
// Every mode: with a safe area on all four sides, text stays between the insets.
// Paginated: furigana above the first line of a page is not covered by the page-edge mask, and
// page N still starts exactly at the page edge at the end of a long chapter (no drift).
// Continuous: "go to the chapter end" leaves the last line above the bottom bar.
// VN: a table too big for the screen can be scrolled with the wheel before the screen turns, and
// the next oversized screen opens at its own start.
// Continuous vertical, mid chapter: a shorter window or a scrollbar that shows up late re-flows
// the text to the new height without moving the reading position.
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { readPayload } from './reader_harness_support.js';

const payload = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}
const H = 640;
const INSET = { top: 30, right: 41, bottom: 52, left: 47 };
const PROSE = '春の朝早くに町を歩くと静かな川の音が聞こえてくる。';
const RUBY = '<ruby>春<rt>はる</rt></ruby>の<ruby>朝<rt>あさ</rt></ruby>早くに町を歩くと静かな川の音が聞こえてくる。';

function chapter(c) {
  let html = '';
  for (let i = 0; i < c.paragraphs; i++) html += `<p>${RUBY.repeat(3)}${PROSE}</p>`;
  if (c.viewMode === 'vn') {
    // One sentence longer than a screen: it has to be split, or its tail is cut.
    html += `<p>${RUBY.replace('。', '、').repeat(30)}</p>`;
    const cell = '<td style="min-width:140px">表の中の文字</td>';
    html += '<table id="big">' + `<tr>${cell.repeat(12)}</tr>`.repeat(40) + '</table>';
    html += '<table id="long">' + `<tr>${cell.repeat(2)}</tr>`.repeat(60) + '</table>';
  }
  return html;
}

function page(c) {
  const config = {
    viewMode: c.viewMode, perfTraceEnabled: false, dartPageWidth: c.width, dartPageHeight: H,
    chromeTopInset: INSET.top, chromeBottomInset: INSET.bottom,
    chromeLeftInset: INSET.left, chromeRightInset: INSET.right,
    marginTop: 4, marginBottom: 4, marginLeft: 5.037, marginRight: 5.037,
    initialCharOffset: -1, initialProgress: 0,
    initialFragment: null, sentenceAudioCues: [], navigationGeneration: 1,
    revealedKeys: [], blurImages: false, vnRevealSpeed: 0, vnSentencesPerScreen: 1,
    vnScreenMode: 'sentences', vnPreserveDialogue: true,
    vnMergeCrossScreenSentenceAudioCues: false, audiobookLineAlignFollow: true,
    audiobookPageLineAdvance: false,
  };
  return '<!doctype html><html><head><meta charset="utf-8"><style>p { margin: 0; }</style>' +
    `<style id="fushi-reader-style">${c.css}</style>` +
    '<script>window.onerror = function(m) { window.__err = m; }; window.onunhandledrejection = function(e) { window.__err = String(e.reason && e.reason.stack || e.reason); };window.__fushiRestored = new Promise(function(r) { window.__fushiMarkRestored = r; });' +
    'window.flutter_inappwebview = { callHandler: function(name) {' +
    ' if (name === "onRestoreComplete") window.__fushiMarkRestored(); return Promise.resolve(null); } };' +
    `</script></head><body>${chapter(c)}${payload.engines[c.viewMode]}` +
    `<script>(function(C) {${payload.margins}\n window.__fushiInstallShell(C); })(${JSON.stringify(config)});</script></body></html>`;
}

const RUN = String.raw`(async (mode, inset) => {
  const errors = [];
  const ok = (cond, msg) => { if (!cond && errors.length < 12) errors.push(msg); };
  const frames = () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  const restored = await Promise.race([window.__fushiRestored.then(() => true),
    new Promise((r) => setTimeout(() => r(false), 12000))]);
  if (!restored) return { errors: ['the reader engine never reported onRestoreComplete: ' + (window.__err || '')] };
  await frames();
  const R = window.fushiReader;
  const vertical = R.isVertical();
  const safe = { l: inset.left, t: inset.top, r: innerWidth - inset.right, b: innerHeight - inset.bottom };
  const rects = (root, sel) => [...root.querySelectorAll(sel)].map((el) => el.getBoundingClientRect())
    .filter((r) => r.width > 0 && r.right > 0 && r.left < innerWidth && r.bottom > 0 && r.top < innerHeight);
  const inside = (r, slack) => r.left >= safe.l - slack && r.right <= safe.r + slack &&
    r.top >= safe.t - slack && r.bottom <= safe.b + slack;
  let info = '';
  if (mode === 'paginated') {
    const mask = getComputedStyle(document.documentElement, '::before');
    const cs = getComputedStyle(document.body);
    const w = (side) => parseFloat(mask['border' + side + 'Width']) || 0;
    const shown = { l: w('Left'), t: w('Top'), r: innerWidth - w('Right'), b: innerHeight - w('Bottom') };
    const px = (k) => parseFloat(cs[k]) || 0;
    const box = { l: px('paddingLeft'), t: px('paddingTop'), r: innerWidth - px('paddingRight'), b: innerHeight - px('paddingBottom') };
    ok(box.l > inset.left && box.r < innerWidth - inset.right, 'the page ignores the side safe area: ' + JSON.stringify(box));
    ok(shown.l >= inset.left && shown.r <= innerWidth - inset.right, 'text can show under the notch: ' + JSON.stringify(shown));
    const spread = vertical && cs.columnWrap === 'wrap';
    let covered = 0, drift = 0, pages = 0;
    for (; pages < 400; pages++) {
      for (const rt of document.querySelectorAll('rt')) {
        const base = rt.parentElement.getBoundingClientRect();
        if (base.right < box.l || base.left > box.r || base.bottom < box.t || base.top > box.b) continue;
        const cx = (base.left + base.right) / 2, cy = (base.top + base.bottom) / 2;
        if (cx < box.l || cx > box.r || cy < box.t || cy > box.b) continue;
        const r = rt.getBoundingClientRect();
        covered = Math.max(covered, vertical ? r.right - shown.r : shown.t - r.top);
      }
      // The turn axis: the leading glyph edge of a page sits on the content edge.
      let lead = Infinity;
      for (const p of document.querySelectorAll('p')) {
        for (const r of p.getClientRects()) {
          const at = vertical && !spread ? r.top : spread ? innerWidth - r.right : r.left;
          const edge = vertical && !spread ? box.t : spread ? innerWidth - box.r : box.l;
          if (Math.abs(at - edge) < 12) lead = Math.min(lead, at - edge);
        }
      }
      if (lead !== Infinity) drift = Math.max(drift, Math.abs(lead));
      if (R.isAtEnd()) break;
      R.paginate('forward');
      await frames();
    }
    ok(covered < 1, 'furigana of a page edge line is covered by ' + covered.toFixed(1) + 'px');
    ok(drift < 0.6, 'the page grid drifts by ' + drift.toFixed(2) + 'px');
    ok(pages > 8, 'only ' + pages + ' pages');
    info = pages + ' pages, drift ' + drift.toFixed(2) + ', covered ' + covered.toFixed(1);
  } else if (mode === 'continuous') {
    const flow = [...document.querySelectorAll('p')].map((p) => p.getBoundingClientRect());
    if (!vertical) ok(flow.every((r) => r.left >= safe.l && r.right <= safe.r), 'text runs under the side safe area');
    else ok(flow[0].right <= safe.r, 'the first column is under the side safe area');
    R.scrollToChapterEnd();
    await frames();
    const last = [...document.querySelectorAll('p')].pop().getBoundingClientRect();
    if (vertical) ok(last.left >= safe.l - 1, 'chapter end: last column ' + last.left + ' is left of ' + safe.l);
    else ok(last.bottom <= safe.b + 1, 'chapter end: last line ' + last.bottom + ' is below ' + safe.b);
    R.setChromeInsets(inset.top, inset.bottom, inset.left + 20, inset.right);
    await frames();
    ok(parseFloat(getComputedStyle(document.body).paddingLeft) >= inset.left + 20, 'a changed side inset is not applied');
    info = flow.length + ' paragraphs';
  } else {
    let screens = 0, scrolled = false;
    for (; screens < 80; screens++) {
      const table = R.screen.querySelector('td');
      if (table) {
        const before = [R.screen.scrollLeft, R.screen.scrollTop, R.currentScreenIndex];
        const cells = R.screen.querySelectorAll('td');
        const first = cells[0].getBoundingClientRect();
        ok(R.screen.scrollHeight > R.screen.clientHeight || R.screen.scrollWidth > R.screen.clientWidth, 'the big table fits, bad fixture');
        ok(first.top >= safe.t - 1 && first.left >= safe.l - 1 || vertical, 'the start of the table is cut off: ' + JSON.stringify(first));
        ok(R.scrollOverflowingScreen && R.scrollOverflowingScreen({ deltaX: 0, deltaY: 100 }), 'the wheel is not taken by the big table');
        await frames();
        scrolled = R.screen.scrollLeft !== before[0] || R.screen.scrollTop !== before[1];
        for (let i = 0; i < 200 && R.scrollOverflowingScreen && R.scrollOverflowingScreen({ deltaX: 0, deltaY: 200 }); i++);
        ok(!R.scrollOverflowingScreen || !R.scrollOverflowingScreen({ deltaX: 0, deltaY: 100 }), 'the wheel never leaves the table');
        R.paginate('forward');
        await frames();
        const el = R.screen;
        ok(el.querySelector('#long, td'), 'the second table is not the next screen');
        ok(el.scrollLeft === 0 && el.scrollTop === 0, 'the next screen opens scrolled to ' + el.scrollLeft + ',' + el.scrollTop);
        if (vertical) {
          ok(el.scrollHeight <= el.clientHeight + 1, 'the second table must only overflow sideways, bad fixture');
          ok(R.scrollOverflowingScreen({ deltaX: -100, deltaY: 0 }) && el.scrollLeft < 0, 'a sideways swipe toward the text ahead does not scroll there');
        }
        break;
      }
      for (const r of rects(R.screen, 'p, rt')) ok(inside(r, 1), 'screen ' + screens + ' cuts text at ' + JSON.stringify(r));
      if (R.isAtEnd()) break;
      R.paginate('forward');
      await frames();
    }
    ok(scrolled, 'a table bigger than the screen cannot be scrolled');
    info = screens + ' screens';
  }
  return { errors, info };
})`;

// Desktop WebViews reserve space for scrollbars; force that where Chrome would overlay them.
// Chrome ignores ::-webkit-scrollbar while the reader CSS's standard properties are set, and then
// macOS draws its overlay scrollbar, so those go back to auto here.
const CLASSIC_SCROLLBAR = '<style>html { scrollbar-width: auto !important; scrollbar-color: auto !important; }' +
  '::-webkit-scrollbar { width: 15px; height: 15px; }</style>';

// Mid chapter in vertical continuous mode. The host reports a new window size 50 ms after the
// window changed (its debounce), so the page first lives with the new viewport on its own.
async function checkContinuousResize(c) {
  await driver.snap('<!doctype html><html></html>', null, c.width, H);
  const probe = `({ offset: fushiReader.getFirstVisibleCharOffset(), client: document.documentElement.clientHeight,
    inner: innerHeight, scroll: scrollX, pending: fushiReader._reanchorPending === true,
    height: document.documentElement.style.getPropertyValue('--fushi-continuous-height') })`;
  const settle = 'new Promise((r) => setTimeout(() => requestAnimationFrame(() => requestAnimationFrame(r)), 60))';
  const start = await driver.evalOnPage(page({ ...c, paragraphs: 160 }).replace('</head>', CLASSIC_SCROLLBAR + '</head>'), `(async () => {
    await window.__fushiRestored;
    fushiReader.scrollToProgressContinuous(0.5);
    await ${settle};
    return ${probe}; })()`);
  // One column of text is about 25 characters; the bug moved the text by several paragraphs.
  const near = (now, what) => {
    if (Math.abs(now.offset - start.offset) > 60) {
      failures.push(`${c.name}: ${what} moved the text from ${start.offset} to ${now.offset}`);
    }
    if (now.height !== now.client + 'px') failures.push(`${c.name}: ${what}: body ${now.height}, visible ${now.client}px`);
  };
  if (start.client >= start.inner) failures.push(`${c.name}: no classic scrollbar, bad fixture`);
  for (const height of [H - 220, H]) {
    await driver.send('Emulation.setDeviceMetricsOverride', { width: c.width, height, deviceScaleFactor: 1, mobile: false });
    const now = await driver.evalHere(`(async () => {
      await ${settle};
      fushiReader.updatePageSize(${c.width}, ${height});
      await ${settle};
      return ${probe}; })()`);
    near(now, `window height ${height}`);
  }
  // A scrollbar that shows up late takes height without any window change. Growing first
  // (no scrollbar) and shrinking after must both keep the place.
  for (const overflow of ['hidden', 'scroll']) {
    const now = await driver.evalHere(`(async () => {
      document.documentElement.style.setProperty('overflow-x', '${overflow}', 'important');
      await ${settle};
      return ${probe}; })()`);
    if ((overflow === 'hidden') !== (now.client === now.inner)) failures.push(`${c.name}: scrollbar toggle did nothing, bad fixture`);
    near(now, `scrollbar ${overflow}`);
  }
}

const failures = [];
const driver = await launchChromeDriver();
try {
  for (const c of payload.cases) {
    await driver.snap('<!doctype html><html></html>', null, c.width, H);
    const result = await driver.evalOnPage(page(c), `${RUN}(${JSON.stringify(c.viewMode)}, ${JSON.stringify(INSET)})`);
    console.log(`${c.name}: ${result.info || ''}`);
    result.errors.forEach((e) => failures.push(`${c.name}: ${e}`));
    if (c.name === 'vertical-rl/continuous/single') await checkContinuousResize(c);
  }
} finally {
  driver.close();
}
if (failures.length) {
  console.log('FAIL\n' + failures.join('\n'));
  process.exit(1);
}
console.log(`PASS ${payload.cases.length} layouts`);
