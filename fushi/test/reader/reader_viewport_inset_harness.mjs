// A docked reader panel narrows the text area, closing it gives the width back. Run by
// reader_viewport_inset_chrome_test.dart: production reader CSS + production engine in real Chrome,
// only the Flutter bridge is a stub.
//
// Every mode, vertical and horizontal:
// - narrow: the character that was first on the page stays on the page, and is what gets reported;
// - wide again: exactly the same page / line as before, however many times it is toggled;
// - one toggle is one re-layout;
// - the same holds when the host reports the size before the WebView has it;
// - a font change while narrow keeps the anchor, and undoing both gives the old page back;
// - turning a page while narrow drops the anchor: the new page is the place from then on.
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { readPayload } from './reader_harness_support.js';

const payload = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}
const H = 760;
const WIDE = 1200;
const NARROW = 728;
const INSET = { top: 20, bottom: 40 };
const NARROW_INSET = { top: 20, bottom: 64 };
const PROSE = '春の朝早くに町を歩くと静かな川の音が聞こえてくる。';

function chapter(c) {
  let html = '';
  // VN shows one paragraph per screen: only paragraphs longer than a screen are cut by its width.
  const sentences = c.viewMode === 'vn' ? 60 : 1;
  for (let i = 0; i < c.paragraphs; i++) html += `<p>${PROSE.repeat(sentences + (i % 6))}</p>`;
  return html;
}

function page(c) {
  const config = {
    viewMode: c.viewMode, perfTraceEnabled: false, dartPageWidth: WIDE, dartPageHeight: H,
    chromeTopInset: INSET.top, chromeBottomInset: INSET.bottom, chromeLeftInset: 0, chromeRightInset: 0,
    marginTop: 4, marginBottom: 4, marginLeft: 5, marginRight: 5,
    initialCharOffset: -1, initialProgress: 0,
    initialFragment: null, sentenceAudioCues: [], navigationGeneration: 1,
    revealedKeys: [], blurImages: false, vnRevealSpeed: 0, vnSentencesPerScreen: 1,
    vnScreenMode: 'block', vnPreserveDialogue: true,
    vnMergeCrossScreenSentenceAudioCues: false, audiobookLineAlignFollow: true,
    audiobookPageLineAdvance: false,
    ...c.config,
  };
  return '<!doctype html><html><head><meta charset="utf-8"><style>p { margin: 0; }</style>' +
    `<style id="fushi-reader-style">${c.css}</style>` +
    '<script>window.onerror = function(m) { window.__err = m; };' +
    'window.__events = []; window.__fushiRestored = new Promise(function(r) { window.__fushiMarkRestored = r; });' +
    'window.flutter_inappwebview = { callHandler: function(name) { window.__events.push(name);' +
    ' if (name === "onRestoreComplete") window.__fushiMarkRestored(); return Promise.resolve(null); } };' +
    `</script></head><body>${chapter(c)}${payload.engines[c.viewMode]}` +
    `<script>(function(C) {${payload.margins}\n window.__fushiInstallShell(C); })(${JSON.stringify(config)});</script></body></html>`;
}

const settle = 'new Promise((r) => setTimeout(() => requestAnimationFrame(() => requestAnimationFrame(r)), 80))';
const probe = `({
  first: fushiReader.getFirstVisibleCharOffset(), last: fushiReader.getLastVisibleCharOffset(),
  held: fushiReader.heldReadingAnchorCharOffset(), pending: fushiReader._reanchorPending === true,
  page: fushiReader.pageInfo ? JSON.stringify(fushiReader.pageInfo()) : null,
  screens: (fushiReader.screens || []).length,
  screen: fushiReader.currentScreenIndex === undefined ? -1 : fushiReader.currentScreenIndex,
  scroll: fushiReader._readContinuousScroll ? fushiReader._readContinuousScroll() : 0,
  reflows: window.__reflows, err: window.__err || '' })`;

const failures = [];
const driver = await launchChromeDriver();

async function native(width) {
  await driver.send('Emulation.setDeviceMetricsOverride', { width, height: H, deviceScaleFactor: 1, mobile: false });
}
const size = (width) => {
  const i = width === WIDE ? INSET : NARROW_INSET;
  return `fushiReader.updatePageSize(${width}, ${H}, ${i.top}, ${i.bottom}, 0, 0)`;
};
/** What the page does for one panel toggle: capture, resize the WebView, commit the new size. */
async function toggle(width, { begin = true, hostFirst = false } = {}) {
  await driver.evalHere(`(() => { window.__reflows = 0; ${begin ? 'fushiReader.beginViewportResize();' : ''} })()`);
  if (hostFirst) await driver.evalHere(`(() => { ${size(width)}; })()`);
  await native(width);
  const end = begin ? 'fushiReader.endViewportResize();' : '';
  return driver.evalHere(`(async () => { ${hostFirst ? '' : size(width) + ';'} ${end} await ${settle}; return ${probe}; })()`);
}
async function restyle(css) {
  return driver.evalHere(`(async () => {
    fushiReader.beginStyleReanchor(document.getElementById('fushi-reader-style'), ${JSON.stringify(css)});
    await ${settle}; fushiReader.commitStyleReanchor(); await ${settle}; return ${probe}; })()`);
}

async function run(c) {
  const fail = (m) => failures.push(`${c.name}: ${m}`);
  await driver.snap('<!doctype html><html></html>', null, WIDE, H);
  const start = await driver.evalOnPage(page(c), `(async () => {
    await window.__fushiRestored; await ${settle};
    const R = fushiReader;
    // A mid-chapter place that is not where a narrow page happens to start.
    for (let i = 0; i < ${c.turns}; i++) { R.paginate('forward'); await ${settle}; }
    window.__reflows = 0;
    const count = (name) => { const real = R[name]; R[name] = function() { window.__reflows++; return real.apply(this, arguments); }; };
    count(${JSON.stringify(c.viewMode)} === 'vn' ? 'refitScreensToCurrentViewport' : '_reanchorFrame');
    return ${probe}; })()`);
  if (start.err) fail('page error ' + start.err);
  if (!(start.first > 200)) fail('bad fixture, starts at ' + JSON.stringify(start));
  const samePlace = (now, what) => {
    if (now.pending) fail(what + ': still waiting for a re-anchor');
    if (now.first !== start.first || now.last !== start.last || now.page !== start.page ||
        now.screen !== start.screen || Math.abs(now.scroll - start.scroll) > 1) {
      fail(`${what}: moved from ${JSON.stringify(start)} to ${JSON.stringify(now)}`);
    }
  };
  const keepsAnchor = (now, what) => {
    if (now.pending) fail(what + ': still waiting for a re-anchor');
    if (now.held !== start.first) fail(`${what}: reports ${now.held} instead of ${start.first}`);
    if (!(now.first <= start.first && start.first < now.last)) {
      fail(`${what}: ${start.first} is not shown: ${JSON.stringify(now)}`);
    }
  };
  const once = (now, what) => { if (now.reflows !== 1) fail(`${what}: ${now.reflows} re-layouts`); };
  for (let i = 0; i < 4; i++) {
    const narrow = await toggle(NARROW);
    keepsAnchor(narrow, `narrow #${i}`);
    once(narrow, `narrow #${i}`);
    // VN: the start screen can be the short tail of a paragraph (font metrics decide), which fits a
    // narrow screen whole; the chapter being cut into more screens is what shows the box shrank.
    const smaller = c.viewMode === 'vn'
      ? narrow.screens > start.screens : narrow.last - narrow.first < start.last - start.first;
    if (i === 0 && !smaller) fail('the text area did not get smaller');
    const wide = await toggle(WIDE);
    samePlace(wide, `wide #${i}`);
    once(wide, `wide #${i}`);
  }
  keepsAnchor(await toggle(NARROW, { hostFirst: true }), 'host first, narrow');
  samePlace(await toggle(WIDE, { hostFirst: true }), 'host first, wide');
  // Dragging the window while the panel is open: no begin call.
  await toggle(NARROW);
  for (const width of [640, 860, NARROW]) keepsAnchor(await toggle(width, { begin: false }), 'window dragged to ' + width);
  samePlace(await toggle(WIDE), 'wide after a window drag');
  // A toggle that ends up not changing anything must let go of the progress gate.
  const noop = await driver.evalHere(`(async () => { fushiReader.beginViewportResize(); ${size(WIDE)}; fushiReader.endViewportResize(); await ${settle}; return ${probe}; })()`);
  samePlace(noop, 'no-op toggle');
  // Font size changed while the panel is open.
  await toggle(NARROW);
  for (const css of [c.bigCss, c.css, c.bigCss]) keepsAnchor(await restyle(css), 'font change');
  keepsAnchor(await toggle(WIDE), 'closing after a font change');
  const back = await restyle(c.css);
  if (c.viewMode === 'continuous') keepsAnchor(back, 'font size restored');
  else samePlace(back, 'font size restored');
  // Turning a page while narrow.
  await toggle(NARROW);
  const turned = await driver.evalHere(`(async () => { fushiReader.paginate('forward'); await ${settle}; return ${probe}; })()`);
  if (turned.held >= 0) fail('the anchor outlives a page turn');
  if (!(turned.first > start.first)) fail(`the page did not turn: ${turned.first}`);
  const after = await toggle(WIDE);
  if (!(after.first <= turned.first && turned.first < after.last)) fail(`closing lost the turned page: ${turned.first} not in ${JSON.stringify(after)}`);
  console.log(`${c.name}: start ${start.first}..${start.last}`);
}

/** Auto two-page became one page: the chapter is reloaded at the held anchor and must keep holding it. */
async function runReload(c) {
  const fail = (m) => failures.push(`${c.name} (reload): ${m}`);
  await driver.snap('<!doctype html><html></html>', null, WIDE, H);
  const anchor = 3333;
  const start = await driver.evalOnPage(page({ ...c, config: { initialCharOffset: anchor, initialAnchorHeld: true } }),
    `(async () => { await window.__fushiRestored; await ${settle}; return ${probe}; })()`);
  if (start.held !== anchor) fail(`the restored anchor is not held: ${JSON.stringify(start)}`);
  for (const width of [NARROW, WIDE, NARROW, WIDE]) {
    const now = await toggle(width);
    if (now.held !== anchor || !(now.first <= anchor && anchor < now.last)) fail(`width ${width}: ${JSON.stringify(now)}`);
  }
}

try {
  for (const c of payload.cases) {
    await run(c);
    if (c.viewMode === 'paginated') await runReload(c);
  }
} finally {
  driver.close();
}
if (failures.length) {
  console.log('FAIL\n' + failures.join('\n'));
  process.exit(1);
}
console.log(`PASS ${payload.cases.length} layouts`);
