// Paragraphs may cross pages in paginated mode (decision kk19EbWI7h). Run by
// paginated_paragraph_split_test.dart: production reader CSS + production engine in real Chrome,
// only the Flutter bridge is a stub. The window is the reporter's (632x840) with a large font.
//
// Paginated: lines are placed on the engine's own line grid (_flowLineGrid / _flowRowOf), so for
// every column fragment we know which rows hold text. Checked: a fragment followed by a paragraph
// leaves at most the two rows the two-line rule may need; a split paragraph leaves >= N lines in
// each fragment (see the note on 3-line paragraphs below); headings are whole and never the last thing on a page; furigana stays inside the
// content box; page numbers, restore by char offset and audiobook reveal agree with the pages.
// Continuous / VN have no pages: the chapter must lay out rect for rect as it does with the old
// `p { break-inside: avoid }` present, and restore / audiobook reveal must still land.
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { readPayload } from './reader_harness_support.js';

const payload = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}

const H = 840;
// Only glyphs of the fixture font (test/reader/fixtures/eink_cjk_subset.woff2).
const POOL = 'あいうえかがきくしじずそただちつてとなにのはまめもらりるれをん' +
  '中何創包合囲場女姿少尽年彼成抱満狭獣痍立見言身';
const text = (seed, length) => Array.from({ length },
  (_, k) => POOL[(seed * 7 + k * 13 + k * k) % POOL.length]).join('');
const svg = (w, h) => 'data:image/svg+xml,' + encodeURIComponent(
  `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><rect width="${w}" height="${h}" fill="#777"/></svg>`);

function chapter() {
  const cues = [];
  let html = '';
  let start = 0;
  const cue = (value) => {
    cues.push({ id: 'c' + cues.length, text: value, start, length: value.length });
    start += value.length;
  };
  const heading = (level, seed, length) => {
    const value = text(seed, length);
    start += value.length;
    html += `<h${level}>${value}</h${level}>`;
  };
  heading(2, 3, 9);
  // Paragraph lengths sweep 1..9 lines, sentences 20..45 characters; every third one has furigana.
  for (let i = 0; i < 60; i++) {
    if (i === 25) html += `<p><img src="${svg(900, 1300)}" data-name="plate"/></p>`;
    if (i % 11 === 7) heading(3, i, 6 + (i * 5) % 30);
    let body = '';
    const sentences = 1 + (i * 5) % 4;
    for (let s = 0; s < sentences; s++) {
      const value = text(i * 31 + s, 14 + ((i + s) * 17) % 32);
      cue(value);
      body += i % 3 === 0
        ? value.replace(/[一-龠]/g, (c) => `<ruby>${c}<rt>かな</rt></ruby>`)
        : value;
      body += s === 1 && i % 5 === 0 ? `<img src="${svg(20, 20)}" alt=""/>。` : '。';
    }
    html += `<p>${body}</p>`;
  }
  return { html, cues };
}
const CHAPTER = chapter();

function page(c, extraCss = '') {
  const config = {
    viewMode: c.viewMode, perfTraceEnabled: false, dartPageWidth: c.width, dartPageHeight: H,
    chromeTopInset: 0, chromeBottomInset: 0, initialCharOffset: -1, initialProgress: 0,
    initialFragment: null, sentenceAudioCues: CHAPTER.cues, navigationGeneration: 1,
    revealedKeys: [], blurImages: false, vnRevealSpeed: 0, vnSentencesPerScreen: 4,
    vnScreenMode: 'sentences', vnPreserveDialogue: true,
    vnMergeCrossScreenSentenceAudioCues: false, audiobookLineAlignFollow: true,
    audiobookPageLineAdvance: false,
  };
  return '<!doctype html><html><head><meta charset="utf-8">' +
    // The book stylesheet (what the in-app book CSS editor edits) comes before the reader's.
    `<style>p { margin: 0; } h2, h3 { margin: 1em 0; font-size: 1.2em; } ${c.bookCss}</style>` +
    `<style id="fushi-reader-style">${c.css}\n${extraCss}</style>` +
    '<script>window.__fushiRestored = new Promise(function(r) { window.__fushiMarkRestored = r; });' +
    'window.flutter_inappwebview = { callHandler: function(name) {' +
    ' if (name === "onRestoreComplete") window.__fushiMarkRestored(); return Promise.resolve(null); } };' +
    'window.__fushiApplyReaderMargins = function() {};' +
    `window.__cueIds = ${JSON.stringify(CHAPTER.cues.map((q) => q.id))};` +
    `window.__cueStarts = ${JSON.stringify(CHAPTER.cues.map((q) => q.start))};</script></head>` +
    `<body>${CHAPTER.html}${payload.engines[c.viewMode]}` +
    `<script>window.__fushiInstallShell(${JSON.stringify(config)});</script></body></html>`;
}

const COMMON = String.raw`
  const errors = [];
  const ok = (cond, msg) => { if (!cond && errors.length < 25) errors.push(msg); };
  const frames = () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  const restored = await Promise.race([window.__fushiRestored.then(() => true),
    new Promise((r) => setTimeout(() => r(false), 30000))]);
  if (!restored) return { errors: ['the reader engine never reported onRestoreComplete'] };
  await document.fonts.ready;
  const fixture = [...document.fonts].find((f) => f.family.replace(/["']/g, '') === 'Fushi Split Fixture CJK');
  if (!fixture || fixture.status !== 'loaded') return { errors: ['fixture CJK font not loaded'] };
  await frames();
  const R = window.fushiReader;
  const vertical = getComputedStyle(document.body).writingMode.indexOf('vertical') === 0;
  // Every counted character of the live document in reading order: index == chapter char offset.
  const collect = (root) => {
    const out = [];
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    let node;
    while ((node = walker.nextNode())) {
      const parent = node.parentElement;
      if (!parent || parent.closest('rt, script, style')) continue;
      const block = parent.closest('p, h2, h3');
      if (!block) continue;
      for (let i = 0; i < node.data.length; i++) {
        if (R.countChars(node.data[i]) > 0) out.push({ node, i, block });
      }
    }
    return out;
  };
  const range = document.createRange();
  const rectOf = (c) => { range.setStart(c.node, c.i); range.setEnd(c.node, c.i + 1); return range.getClientRects()[0]; };
`;

const PAGINATED = String.raw`(async (expectFlow) => {
  ${COMMON}
  for (let i = 0; i < 100 && !document.querySelector('.block-img-wrapper'); i++) {
    await new Promise((r) => setTimeout(r, 50));
  }
  await frames();
  const context = () => R.getScrollContext();
  const pos = () => R.getPagePosition(context());
  const minimum = expectFlow === 'three' ? 3 : 2;
  const chars = collect(document.body);
  let ctx = context();
  const grid = R._flowLineGrid(ctx, document.querySelector('p'));
  const scroll0 = pos();
  const blocks = [...document.querySelectorAll('p, h2, h3')].map((el) => ({ el, rows: new Set(), lines: new Set() }));
  const byEl = new Map(blocks.map((b) => [b.el, b]));
  const fragOf = (row) => Math.floor(row / grid.rows);
  for (const c of chars) {
    const rect = rectOf(c);
    c.row = R._flowRowOf(ctx, grid, rect, scroll0);
    // Rows are clamped to the grid, so count lines by where they really start.
    c.line = fragOf(c.row) + ':' + Math.round(vertical ? rect.right : rect.top);
    byEl.get(c.block).rows.add(c.row);
    byEl.get(c.block).lines.add(c.line);
  }
  let split = 0;
  blocks.forEach((b, i) => {
    const heading = b.el.tagName !== 'P';
    const rows = [...b.rows].sort((x, y) => x - y);
    if (!rows.length) return;
    b.first = rows[0]; b.last = rows[rows.length - 1];
    const parts = new Map();
    b.lines.forEach((line) => {
      const f = Number(line.split(':')[0]);
      parts.set(f, (parts.get(f) || 0) + 1);
    });
    if (parts.size < 2) return;
    ok(!heading, 'heading ' + i + ' is cut across pages');
    split++;
    // Blink honours orphans first: a paragraph too short for both (3 lines with 2 + 2) breaks as
    // 2 + 1 instead of moving whole. Everything longer must keep the minimum on both sides.
    const last = Math.max(...parts.keys());
    const tooShort = b.lines.size < 2 * minimum;
    parts.forEach((n, f) => ok(n >= minimum || (tooShort && f === last),
      'paragraph ' + i + ' (' + b.lines.size + ' lines) leaves ' + n + ' line(s) in column ' + f));
  });
  const textBlocks = blocks.filter((b) => b.rows.size);
  textBlocks.forEach((b, i) => {
    const next = textBlocks[i + 1];
    if (b.el.tagName !== 'P' && next && b.el.nextElementSibling === next.el) {
      ok(fragOf(next.first) === fragOf(b.last), 'heading "' + b.el.textContent.slice(0, 6) + '" is stranded at the page end');
    }
  });
  if (expectFlow === 'whole') ok(split === 0, split + ' paragraphs split although the book CSS forbids it');
  else ok(split >= 5, 'only ' + split + ' paragraphs cross a page');
  // Fill: only when what comes next is a plain paragraph (headings / the plate may leave room).
  let worst = 0;
  const lastFrag = Math.max(...textBlocks.map((b) => fragOf(b.last)));
  for (let f = 0; f < lastFrag; f++) {
    const rows = chars.filter((c) => fragOf(c.row) === f).map((c) => c.row % grid.rows);
    if (!rows.length) continue;
    const next = chars.find((c) => fragOf(c.row) > f);
    const last = chars.filter((c) => fragOf(c.row) === f).pop();
    if (next.block.tagName !== 'P') continue;
    if (next.block !== last.block && last.block.nextElementSibling !== next.block) continue;
    const blank = grid.rows - 1 - Math.max(...rows);
    worst = Math.max(worst, blank);
    if (expectFlow !== 'whole') ok(blank <= minimum, 'column ' + f + ' leaves ' + blank + ' of ' + grid.rows + ' rows blank');
  }
  if (expectFlow === 'whole') ok(worst > 2, 'the whole-paragraph fixture should leave large gaps, worst ' + worst);
  // Walk the chapter: page numbers, first char, furigana inside the content box.
  const cs = getComputedStyle(document.body);
  const px = (v) => parseFloat(v) || 0;
  const box = { l: px(cs.paddingLeft), r: innerWidth - px(cs.paddingRight), t: px(cs.paddingTop), b: innerHeight - px(cs.paddingBottom) };
  const visible = (r) => { const x = (r.left + r.right) / 2, y = (r.top + r.bottom) / 2; return x > box.l && x < box.r && y > box.t && y < box.b; };
  const rts = [...document.querySelectorAll('rt')];
  let rubyOut = 0;
  const pages = [];
  for (let step = 0; step < 200; step++) {
    const first = R.getFirstVisibleCharOffset();
    const info = R.pageInfo();
    ok(info && info.currentPage === step + 1, 'page ' + (step + 1) + ' reports ' + JSON.stringify(info));
    const shown = chars.findIndex((c) => visible(rectOf(c)));
    pages.push({ scroll: pos(), first, text: shown >= 0 });
    if (shown >= 0) ok(first === shown, 'page ' + (step + 1) + ' starts at char ' + shown + ', engine says ' + first);
    for (const rt of rts) {
      const base = rt.parentElement.getBoundingClientRect();
      if (!visible(base)) continue;
      const r = rt.getBoundingClientRect();
      rubyOut = Math.max(rubyOut, vertical ? r.right - box.r : box.t - r.top);
    }
    if (R.isAtEnd()) { ok(info && info.totalPages === step + 1, 'total pages ' + JSON.stringify(info) + ' after ' + (step + 1)); break; }
    R.paginate('forward');
    await frames();
  }
  // The first line of a page keeps its furigana: the annotation box may poke out by the few pixels
  // of empty box above the kana (as it did when only whole paragraphs started a page), no more.
  ok(rubyOut < 0.15 * px(cs.fontSize), 'furigana sticks ' + rubyOut + 'px out of the page');
  // Restore by character offset (what the saved position holds): every page start and characters
  // in the middle of split paragraphs land on the page that shows them.
  // (A page holding only the plate has no character of its own to restore to.)
  for (const p of pages.filter((q) => q.text)) {
    R.scrollToCharOffset(0); R.scrollToCharOffset(p.first);
    ok(Math.abs(pos() - p.scroll) < 2, 'restore to page start ' + p.first + ' went to ' + pos() + ', not ' + p.scroll);
  }
  for (let o = 5; o < chars.length; o += 61) {
    R.scrollToCharOffset(0); R.scrollToCharOffset(o);
    ok(visible(rectOf(chars[o])), 'restore to char ' + o + ' does not show it');
  }
  // Audiobook follow: every cue start is on the page it turns to.
  for (let i = 0; i < window.__cueIds.length; i++) {
    R.highlightSentenceAudioCue(window.__cueIds[i], true);
    const live = collect(document.body);
    ok(live.length === chars.length, 'highlighting changed the text');
    ok(visible(rectOf(live[window.__cueStarts[i]])), 'cue ' + i + ' is highlighted off the page');
  }
  return { errors, info: pages.length + ' pages, ' + split + ' split, worst gap ' + worst + '/' + grid.rows + ', ruby overhang ' + rubyOut.toFixed(1) };
})`;

const FLOWING = String.raw`(async (isVn) => {
  ${COMMON}
  const shot = [];
  const screens = new Set();
  for (let i = 0; i < window.__cueIds.length; i += isVn ? 1 : 5) {
    const start = window.__cueStarts[i];
    R.highlightSentenceAudioCue(window.__cueIds[i], true);
    await frames();
    const first = R.getFirstVisibleCharOffset();
    const live = collect(document.body);
    // VN clones only the current screen, so locate the character through the screen's own offset.
    const c = isVn ? live[start - first] : live[start];
    ok(!!c, 'cue ' + i + ' has no text on screen (first ' + first + ', start ' + start + ')');
    if (!c) continue;
    const r = rectOf(c);
    const x = (r.left + r.right) / 2, y = (r.top + r.bottom) / 2;
    ok(x > 0 && x < innerWidth && y > 0 && y < innerHeight, 'cue ' + i + ' is off screen');
    screens.add(first);
    // Positions relative to the first character: where the text sits, not where it is scrolled to.
    const origin = rectOf(live[0]);
    shot.push([isVn ? first : 0, live.length, Math.round(r.left - origin.left),
      Math.round(r.top - origin.top)].join(','));
    if (!isVn) {
      R.scrollToCharOffset(1); R.scrollToCharOffset(start);
      const s = rectOf(c);
      const cx = (s.left + s.right) / 2, cy = (s.top + s.bottom) / 2;
      ok(cx > 0 && cx < innerWidth && cy > 0 && cy < innerHeight, 'restore to char ' + start + ' does not show it');
    }
  }
  shot.push(document.body.scrollWidth + 'x' + document.body.scrollHeight);
  return { errors, shot: shot.join(';'), info: screens.size + ' positions' };
})`;

const failures = [];
const driver = await launchChromeDriver();
try {
  for (const c of payload.cases) {
    await driver.snap('<!doctype html><html></html>', null, c.width, H);
    let result;
    if (c.viewMode === 'paginated') {
      result = await driver.evalOnPage(page(c), `${PAGINATED}(${JSON.stringify(c.expectFlow)})`);
    } else {
      const run = `${FLOWING}(${c.viewMode === 'vn'})`;
      result = await driver.evalOnPage(page(c), run);
      const before = await driver.evalOnPage(page(c, 'p { break-inside: avoid !important; }'), run);
      if (result.shot !== before.shot) result.errors.push('layout differs from the one with the old page-break rule');
    }
    console.log(`${c.name}: ${result.info || ''}`);
    result.errors.forEach((e) => failures.push(`${c.name}: ${e}`));
  }
} finally {
  driver.close();
}
if (failures.length) {
  console.log('FAIL\n' + failures.join('\n'));
  process.exit(1);
}
console.log(`PASS ${payload.cases.length} layouts`);
