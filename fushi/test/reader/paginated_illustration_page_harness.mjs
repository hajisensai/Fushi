// BUG-6035 (feedback 9XCCWWj6qw): block illustrations are pages in paginated mode. Run by
// paginated_illustration_page_test.dart with the production reader CSS (one per layout) and the
// production paginated engine on stdin; only the Flutter bridge is a stub.
//
// The chapter opens like a light novel after "merge image pages": cover, a landscape two-page
// colour spread, a colour plate and the table-of-contents image (each a `.fushi-merged-image`
// injected by webview.part.dart), then prose with a book-native `<p><img></p>` illustration and an
// `<svg><image>` plate in the middle. Walking the whole chapter forward, every illustration must
//   - be reached (none is turned past together with a neighbour),
//   - sit alone on its page: no other illustration and no prose in that page slot,
//   - be centred in its page slot on both axes (before the fix a vertical-rl cover hugged the
//     right edge of the page and left the left part blank).
// A page slot is the content box (single page), one of the two columns (horizontal double) or
// one of the two multicol rows (vertical-rl spread: right page, then left page).
//
// Books wrap illustrations in <p>/<div> with block margins, padding, borders and a trailing <br>
// (and the reader's paragraph-spacing setting adds `p { margin-* !important }`). Margins after a
// forced break are kept, so without R.markIllustrationPageHosts those offsets pushed the
// page-filling illustration off its page and left a page holding nothing (asserted below: no
// page may show neither an illustration nor prose).
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { readPayload } from './reader_harness_support.js';

const payload = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}

const W = 1280;
const H = 800;
const svgData = (w, h, color) => 'data:image/svg+xml,' + encodeURIComponent(
  `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><rect width="${w}" height="${h}" fill="${color}"/></svg>`);
const merged = [
  ['cover', 1072, 1500, '#c33'],
  ['spread', 2144, 1500, '#36c'],
  ['plate', 1072, 1500, '#393'],
  ['toc', 1072, 1500, '#963'],
].map(([name, w, h, color]) =>
  `<div class="fushi-merged-image"><img src="${svgData(w, h, color)}" class="block-img" data-name="${name}"/></div>`).join('');
const prose = (from, count) => Array.from({ length: count }, (_, i) =>
  `<p>第${from + i}段　これは挿絵ページの検証用の本文です。文章が続きます。</p>`).join('');
const body = merged + prose(0, 6) +
  `<p style="margin-block: 2em; padding-block: 1em; border-block: 2px solid #888">` +
  `<img src="${svgData(900, 1300, '#555')}" alt="" data-name="inline"/><br/></p>` +
  prose(6, 3) +
  `<div style="margin-block: 1.5em; padding-block: 1em"><p style="margin-block: 1em">` +
  `<img src="${svgData(1072, 1500, '#a3a')}" data-name="pairA"/></p></div>` +
  `<div style="padding-block-start: 0.5em"><p><img src="${svgData(1500, 1072, '#3aa')}" data-name="pairB"/></p></div>` +
  prose(9, 3) +
  '<div><svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="100%" height="100%" viewBox="0 0 1072 1500">' +
  `<image width="1072" height="1500" href="${svgData(1072, 1500, '#777')}" data-name="svg"/></svg></div>` +
  prose(12, 10);
const ILLUSTRATIONS = ['cover', 'spread', 'plate', 'toc', 'inline', 'pairA', 'pairB', 'svg'];

function page(css) {
  const config = {
    viewMode: 'paginated', perfTraceEnabled: false, dartPageWidth: W, dartPageHeight: H,
    chromeTopInset: 0, chromeBottomInset: 0, initialCharOffset: -1, initialProgress: 0,
    initialFragment: null, sentenceAudioCues: [], navigationGeneration: 1, revealedKeys: [],
    blurImages: false,
  };
  return '<!doctype html><html><head><meta charset="utf-8">' +
    `<style id="fushi-reader-style">${css}</style>` +
    '<script>window.__fushiRestored = new Promise(function(r) { window.__fushiMarkRestored = r; });' +
    'window.flutter_inappwebview = { callHandler: function(name) {' +
    ' if (name === "onRestoreComplete") window.__fushiMarkRestored(); return Promise.resolve(null); } };' +
    'window.__fushiApplyReaderMargins = function() {};</script>' +
    payload.engine +
    `<script>window.__fushiInstallShell(${JSON.stringify(config)});</script>` +
    `</head><body>${body}</body></html>`;
}

const WALK = String.raw`(async () => {
  const frames = () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  const restored = await Promise.race([window.__fushiRestored.then(() => true),
    new Promise((r) => setTimeout(() => r(false), 30000))]);
  if (!restored) return { fatal: 'the reader engine never reported onRestoreComplete' };
  // Images classify (and get their .block-img-wrapper) when they load.
  for (let i = 0; i < 100 && document.querySelectorAll('.block-img-wrapper').length < 8; i++) {
    await new Promise((r) => setTimeout(r, 50));
  }
  await frames();
  for (const wrapper of document.querySelectorAll('.block-img-wrapper')) {
    if (wrapper.localName !== 'span' || getComputedStyle(wrapper).display !== 'flex') {
      return { fatal: 'illustration wrapper must be phrasing content with flex layout' };
    }
  }
  const inline = document.querySelector('[data-name="inline"]');
  if (!inline.closest('p > span.block-img-wrapper')) {
    return { fatal: 'illustration moved out of its paragraph' };
  }
  const R = window.fushiReader;
  const bodyEl = document.body;
  const cs = getComputedStyle(bodyEl);
  const pl = parseFloat(cs.paddingLeft), pr = parseFloat(cs.paddingRight);
  const pt = parseFloat(cs.paddingTop), pb = parseFloat(cs.paddingBottom);
  const left = pl, right = bodyEl.clientWidth - pr, top = pt, bottom = bodyEl.clientHeight - pb;
  const vertical = cs.writingMode.indexOf('vertical') === 0;
  const colW = parseFloat(cs.columnWidth);
  const colH = parseFloat(cs.columnHeight);
  let slots;
  if (vertical) {
    const yEnd = top + colW;
    if (colH > 0 && colH < right - left - 1) {
      const gap = parseFloat(cs.rowGap) || 0;
      slots = [
        { l: right - colH, r: right, t: top, b: yEnd },
        { l: right - 2 * colH - gap, r: right - colH - gap, t: top, b: yEnd },
      ];
    } else {
      slots = [{ l: left, r: right, t: top, b: yEnd }];
    }
  } else if (colW > 0 && colW < right - left - 1) {
    const gap = parseFloat(cs.columnGap) || 0;
    slots = [
      { l: left, r: left + colW, t: top, b: bottom },
      { l: left + colW + gap, r: left + 2 * colW + gap, t: top, b: bottom },
    ];
  } else {
    slots = [{ l: left, r: right, t: top, b: bottom }];
  }
  const overlaps = (a, s) => Math.min(a.right, s.r) - Math.max(a.left, s.l) > 1 &&
    Math.min(a.bottom, s.b) - Math.max(a.top, s.t) > 1;
  const pages = [];
  for (let step = 0; step < 60; step++) {
    const shot = { illustrations: [], problems: [] };
    const media = Array.from(document.querySelectorAll('[data-name]'));
    const visible = media.map((el) => ({ name: el.dataset.name, rect: el.getBoundingClientRect() }))
      .filter((m) => m.rect.width > 0 && m.rect.height > 0 &&
        m.rect.right > 0 && m.rect.left < innerWidth && m.rect.bottom > 0 && m.rect.top < innerHeight);
    const textRects = [];
    const walker = document.createTreeWalker(bodyEl, NodeFilter.SHOW_TEXT);
    const range = document.createRange();
    let node;
    while ((node = walker.nextNode())) {
      if (!node.textContent.trim()) continue;
      const tag = node.parentElement && node.parentElement.tagName;
      if (tag === 'SCRIPT' || tag === 'STYLE') continue;
      range.selectNodeContents(node);
      for (const r of range.getClientRects()) if (r.width > 0 && r.height > 0) textRects.push(r);
    }
    for (const m of visible) {
      const cx = (m.rect.left + m.rect.right) / 2, cy = (m.rect.top + m.rect.bottom) / 2;
      const slot = slots.find((s) => cx >= s.l && cx <= s.r && cy >= s.t && cy <= s.b);
      const where = m.name + ' at x=' + Math.round(m.rect.left) + '..' + Math.round(m.rect.right) +
        ' y=' + Math.round(m.rect.top) + '..' + Math.round(m.rect.bottom);
      if (!slot) { shot.problems.push(where + ' is in no page slot ' + JSON.stringify(slots)); continue; }
      shot.illustrations.push(m.name);
      const fully = m.rect.left >= slot.l - 2 && m.rect.right <= slot.r + 2 &&
        m.rect.top >= slot.t - 2 && m.rect.bottom <= slot.b + 2;
      if (!fully) shot.problems.push(where + ' overflows its page ' + JSON.stringify(slot));
      const dx = cx - (slot.l + slot.r) / 2, dy = cy - (slot.t + slot.b) / 2;
      if (Math.abs(dx) > 2 || Math.abs(dy) > 2) {
        shot.problems.push(where + ' is off-centre in its page by dx=' + dx.toFixed(1) + ' dy=' + dy.toFixed(1) +
          ' ' + JSON.stringify(slot));
      }
      const others = visible.filter((o) => o !== m && overlaps(o.rect, slot)).map((o) => o.name);
      if (others.length) shot.problems.push(where + ' shares its page with ' + others.join(','));
      if (textRects.some((r) => overlaps(r, slot))) shot.problems.push(where + ' shares its page with prose');
    }
    shot.text = textRects.some((r) => r.right > 0 && r.left < innerWidth && r.bottom > 0 && r.top < innerHeight);
    if (!shot.illustrations.length && !shot.text) shot.problems.push('blank page: no illustration and no prose');
    pages.push(shot);
    if (R.isAtEnd()) break;
    R.paginate('forward');
    await frames();
  }
  return { pages };
})()`;

const driver = await launchChromeDriver();
const failures = [];
try {
  await driver.snap('<!doctype html><html></html>', null, W, H);
  for (const c of payload.cases) {
    const result = await driver.evalOnPage(page(c.css), WALK);
    if (result.fatal) { failures.push(c.name + ': ' + result.fatal); continue; }
    const seen = new Set();
    result.pages.forEach((p, i) => {
      p.illustrations.forEach((n) => seen.add(n));
      p.problems.forEach((msg) => failures.push(`${c.name} page ${i}: ${msg}`));
    });
    for (const name of ILLUSTRATIONS) {
      if (!seen.has(name)) failures.push(`${c.name}: illustration ${name} was never shown while turning pages`);
    }
    console.log(`${c.name}: ${result.pages.length} pages, ` +
      result.pages.map((p) => p.illustrations.join('+') || (p.text ? 'text' : 'BLANK')).join(' | '));
  }
} finally {
  driver.close();
}
if (failures.length) {
  console.log('FAIL\n' + failures.join('\n'));
  process.exit(1);
}
console.log(`PASS ${payload.cases.length} paginated layouts`);
