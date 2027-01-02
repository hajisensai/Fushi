// 弹窗跳转条（反馈 MDu3nqGVHc；画在弹窗外侧）的真 Chrome 行为：加载生产 dict-media.js /
// selection.js / popup.js / popup.css（扩展场景用生成的 content.css，挂在带 zoom 的 shadow 宿主
// 里），真的排版、真的滚动。三种摆法都跑：网页里单独一行、扩展（同一文档、卡片外）、查词窗（弹窗在
// iframe、跳转条在外层文档）。核对落点、可点状态、直接选词典、滚轮预选、长按连走、换边、不盖正文
// 与被查词，以及全程没有 ResizeObserver 报错。
//
// 运行：node fushi/test/dictionary/popup_nav_buttons_harness.mjs（cwd = fushi/）
// 设 FUSHI_NAV_SHOTS=<目录> 时另存各外观的截图。
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { HARNESS_FONT_READY, HARNESS_FONT_STYLE } from './popup_harness_font.mjs';

if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}

const here = path.dirname(fileURLToPath(import.meta.url));
const popupDir = path.resolve(here, '..', '..', 'assets', 'popup');
const extDir = path.resolve(here, '..', '..', '..', 'tools', 'browser-extension', 'vendor');
const read = (p) => fs.readFileSync(p, 'utf8');
const esc = (s) => s.replace(/<\/script/gi, '<\\/script');

// host：'doc' = app 内（文档自己滚），'shadow' = 扩展（带 zoom 的 shadow 宿主在滚）。
// width / height 是弹窗的视觉尺寸；card 给了就把跳转条画在外面：{ x, y, screen:[宽,高], word }。
function page({ host = 'doc', width = 420, height = 520, zoom = 1, cls = 'fushi-m3e', entries = 3,
  dicts = 3, lines = 14, on = true, collapsed = [], prefs = {}, card = null, names = null }) {
  const data = Array.from({ length: entries }, (_, i) => ({
    expression: `見出し${i}`, reading: `みだし${i}`, matched: `見出し${i}`,
    deinflectionTrace: [], frequencies: [], pitches: [], rules: '',
    glossaries: Array.from({ length: dicts }, (_, d) => ({
      dictionary: names ? names[d] : `辞書${d}`, definitionTags: '', termTags: '',
      content: JSON.stringify([Array.from({ length: lines }, (_, k) => `釈義${i}-${d}-${k}`).join('\n')]),
    })),
  }));
  const dir = host === 'doc' ? popupDir : extDir;
  const css = read(path.join(dir, host === 'doc' ? 'popup.css' : 'content.css'));
  const body = host === 'doc'
    ? '<div id="entries-container"></div>'
    : '<div id="fushi-popup-host"></div>';
  const inner = `<!doctype html><html class="${host === 'doc' ? cls : ''}"><head><meta charset="utf-8">${HARNESS_FONT_STYLE}
${host === 'doc' ? `<style>:root{--background-color:#fff;--text-color:#222}${css}</style>` : ''}</head><body>${body}
<script>
window.__errors = [];
window.addEventListener('error', (e) => window.__errors.push(String(e.message)));
window.__calls = [];
window.flutter_inappwebview = { callHandler(name, ...args) { window.__calls.push([name, args]); return Promise.resolve(null); } };
window.popupNavButtons = ${on};
window.collapseDictionaries = false;
Object.assign(window, ${JSON.stringify(prefs)});
window.collapsedDictionaryNames = ${JSON.stringify(collapsed)};
${host === 'doc' ? `document.documentElement.style.zoom = '${zoom}';` : `
const host = document.getElementById('fushi-popup-host');
host.style.cssText = 'position:fixed;left:${(card ? card.x : 0) / zoom}px;top:${(card ? card.y : 0) / zoom}px;width:${width / zoom}px;height:${height / zoom}px;overflow-y:auto;zoom:${zoom};background:#fff';
const shadow = host.attachShadow({ mode: 'open' });
shadow.innerHTML = '<style>#entries-container{--background-color:#fff;--text-color:#222}' + ${esc(JSON.stringify(css))} + '#entries-container{position:static!important;width:100%!important;max-width:none!important;height:auto!important;max-height:none!important;overflow:visible!important;zoom:1!important}</style><div id="entries-container" class="${cls}"></div>';
window.__fushiRoot = shadow;`}
</script>
<script>${esc(read(path.join(dir, 'dict-media.js')))}</script>
<script>${esc(read(path.join(host === 'doc' ? popupDir : extDir, 'selection.js')))}</script>
<script>${esc(read(path.join(dir, 'popup.js')))}</script>
<script>
window.lookupEntries = ${esc(JSON.stringify(data))};
window.popupNavButtons = ${on};
${host === 'shadow' && card ? `
window.__sync = () => {
  const r = window.__fushiRoot.host.getBoundingClientRect();
  return window.fushiNavOutside.sync({ parent: document.body, fixed: true,
    card: { left: r.left, top: r.top, width: r.width, height: r.height },
    area: { left: 0, top: 0, width: innerWidth, height: innerHeight },
    avoid: ${JSON.stringify(card.word || null)}, onChange: window.__sync,
    onYield: (c) => { const h = window.__fushiRoot.host; const z = parseFloat(h.style.zoom) || 1; window.__yielded = c; h.style.top = c.top / z + 'px'; h.style.maxHeight = h.style.height = c.height / z + 'px'; } });
};
window.__sync();` : ''}
${HARNESS_FONT_READY}.then(() => window.renderPopup());
</script></body></html>`;
  if (host !== 'doc' || !card) return inner;
  // 查词窗：弹窗在 iframe 里，跳转条由外层文档给地方。
  return `<!doctype html><html><head><meta charset="utf-8"></head><body style="margin:0;background:#8aa"><div id="layer">
<iframe id="popup" style="position:absolute;border:0;left:${card.x}px;top:${card.y}px;width:${width}px;height:${height}px"></iframe></div>
<script>
const frame = document.getElementById('popup');
window.__sync = () => frame.contentWindow.fushiNavOutside.sync({ parent: document.getElementById('layer'), fixed: false, radius: '10px',
  card: { left: ${card.x}, top: ${card.y}, width: ${width}, height: ${height} },
  area: { left: 0, top: 0, width: innerWidth, height: innerHeight }, avoid: ${JSON.stringify(card.word || null)}, onChange: window.__sync });
frame.addEventListener('load', () => { window.__sync(); });
frame.srcdoc = ${esc(JSON.stringify(inner))};
</script></body></html>`;
}

// 页面里跑的小工具。w / d 是弹窗自己的窗口。
const TOOLS = `
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (fn, what) => {
  for (let i = 0; i < 300; i++) { const v = fn(); if (v) return v; await sleep(20); }
  throw new Error('timeout: ' + what);
};
const frame = document.getElementById('popup');
if (frame) await until(() => frame.contentWindow.renderPopup, 'iframe');
const w = frame ? frame.contentWindow : window;
const d = w.document;
const root = () => w.__fushiRoot || d;
const rails = () => [...root().querySelectorAll('.fushi-nav-rail'), ...(root() === document ? [] : document.querySelectorAll('.fushi-nav-rail'))];
const rail = () => rails()[0];
const q = (s) => rail().shadowRoot.querySelector(s);
const qa = (s) => [...rail().shadowRoot.querySelectorAll(s)];
const scroller = () => w.__fushiRoot ? w.__fushiRoot.host : d.scrollingElement;
const box = () => { const r = rail().getBoundingClientRect(); return [r.left, r.top, r.right, r.bottom].map(Math.round); };
const btn = (a) => q('button[data-nav="' + a + '"]');
const acts = () => qa('button').map((b) => b.dataset.nav);
const off = () => qa('button[aria-disabled="true"]').map((b) => b.dataset.nav);
const label = (a) => btn(a).getAttribute('aria-label');
const groups = () => [...root().querySelectorAll('.glossary-section > .category-body > .glossary-group')];
const entries = () => [...root().querySelectorAll('.entry')];
const settle = async () => { // 平滑滚动停稳；按渲染帧数判，机器忙、帧没跑时不误判成停稳
  let last = -1; let same = 0;
  while (same < 8) { await new Promise((r) => requestAnimationFrame(r)); await sleep(16); const t = scroller().scrollTop; same = t === last ? same + 1 : 0; last = t; }
};
const press = async (a) => { btn(a).click(); await sleep(60); await settle(); };
const headBottom = () => root().querySelector('.entry-header.is-active').getBoundingClientRect().bottom;
const below = (e) => Math.round(e.getBoundingClientRect().top - headBottom());
const wheel = () => scroller().dispatchEvent(new w.WheelEvent('wheel', { bubbles: true, composed: true }));
// 扩展的菜单挂在自己的宿主里。
const menu = () => d.querySelector('.fushi-toc-menu') || ((d.getElementById('fushi-audio-menu-host') || {}).shadowRoot || d).querySelector('.fushi-toc-menu');
const menuRows = () => menu() ? [...menu().querySelectorAll('.fushi-toc-row')] : [];
const ready = async (n) => { await until(() => w.renderPopup && entries().length === n && w._renderInProgress === false, 'render'); await sleep(250); };
`;
const run = (body) => `(async () => { ${TOOLS} ${body} })()`;

// FUSHI_NAV_SHARD=i/n：只跑第 i 份，几份可以同时跑。
const [shard, shards] = (process.env.FUSHI_NAV_SHARD || '0/1').split('/').map(Number);
const cases = [];
let seq = 0;
const add = (name, opts, body, check) => { if (seq++ % shards === shard) cases.push({ name, opts, body, check }); };
const eq = (a, b, msg) => {
  const [x, y] = [JSON.stringify(a), JSON.stringify(b)];
  if (x !== y) throw new Error(`${msg}: got ${x}, want ${y}`);
};
const ok = (v, msg) => { if (!v) throw new Error(msg); };
const SCREEN = [900, 700];
const CARD = { x: 200, y: 100, screen: SCREEN };
const hits = (a, b) => a[0] < b[2] && a[2] > b[0] && a[1] < b[3] && a[3] > b[1];

const JOURNEY = `
await ready(3);
const r = { acts: acts(), startOff: off(), count: [label('dictionaries'), label('entries')], box: box(), tops: [], rails: rails().length };
const head = root().querySelector('.entry-header').getBoundingClientRect(); r.headTop = Math.round(head.top);
await press('dictnext'); r.tops.push(below(groups()[1])); r.after1 = label('dictionaries');
await press('dictnext'); r.tops.push(below(groups()[2]));
await press('dictnext'); r.tops.push(below(groups()[3])); // 跨到下一个词条的第一本
r.marked = entries().findIndex((e) => e.classList.contains('entry-current')); r.crossed = [label('dictionaries'), label('entries')];
await press('dictprev'); r.tops.push(below(groups()[2]));
await press('next'); r.entryMarked = entries().findIndex((e) => e.classList.contains('entry-current'));
w.fushiPopupJump('bottom'); await sleep(60); await settle();
r.bottomGap = Math.round(scroller().scrollHeight - scroller().clientHeight - scroller().scrollTop); r.bottomOff = off();
await press('prev'); r.prevFromBottom = entries().findIndex((e) => e.classList.contains('entry-current'));
w.fushiPopupJump('top'); await sleep(60); await settle(); r.topAt = scroller().scrollTop; r.topOff = off();
r.direct = w.fushiPopupJumpToDictionary(2); await sleep(60); await settle(); r.tops.push(below(groups()[2])); r.beyond = w.fushiPopupJumpToDictionary(3);
// 用户自己滚到第二个词条中间：从看着的位置接着走，不从上次的落点走。
wheel(); scroller().scrollTop += (entries()[1].getBoundingClientRect().top - headBottom()) / (w.__fushiRoot ? parseFloat(w.__fushiRoot.host.style.zoom) : 1) + 80;
await sleep(80); await press('next'); r.afterScroll = entries().findIndex((e) => e.classList.contains('entry-current'));
r.actionEnd = w.fushiPopupRunAction('next'); r.actionTop = w.fushiPopupRunAction('top');
r.errors = w.__errors; return r;`;
const checkJourney = (outside) => (r) => {
  eq(r.rails, 1, '只有一根');
  eq(r.acts, ['dictprev', 'dictionaries', 'dictnext', 'prev', 'entries', 'next'], '两块六格');
  eq(r.startOff, ['dictprev', 'prev'], '最开头往回的方向变淡');
  eq(r.count, ['Dict. 1/3', 'Entry 1/3'], '第几本 / 第几个词条');
  eq(r.after1, 'Dict. 2/3', '跳过去后数字跟着变'); eq(r.crossed, ['Dict. 1/3', 'Entry 2/3'], '跨词条');
  for (const t of r.tops) ok(t >= 0 && t <= 14, `词典标题停在词条头下面，实际 ${JSON.stringify(r.tops)}`);
  eq(r.marked, 1, '跨词条时蓝三角跟过去'); eq(r.entryMarked, 1, '下一个词条');
  ok(r.bottomGap <= 1, `到底：还差 ${r.bottomGap}`); eq(r.bottomOff, ['dictnext', 'next'], '到底后往下的方向变淡');
  eq(r.prevFromBottom, 1, '到底后上一个词条 = 倒数第二个'); eq(r.topAt, 0, '到顶'); eq(r.topOff, ['dictprev', 'prev'], '到顶后');
  eq([r.direct, r.beyond], [true, false], '按序号跳'); eq(r.afterScroll, 2, '自己滚动后从看着的词条接着走');
  eq(r.actionEnd, false, '到头的动作交还页面'); eq(r.actionTop, true, '动作 id 与按钮同一执行体'); eq(r.errors, [], '页面报错');
  if (outside) ok(r.box[0] === 200 + 420 + 8 && r.box[2] - r.box[0] === 44, `贴在卡片右外侧：${r.box}`);
  else ok(r.box[3] <= r.headTop, `单独一行，不盖词条头：${r.box} / ${r.headTop}`);
};
add('inline-doc', {}, JOURNEY, checkJourney(false));
add('inline-doc-zoom', { zoom: 1.5, width: 560 }, JOURNEY, checkJourney(false));
add('inline-shadow-zoom', { host: 'shadow', zoom: 1.25, width: 520 }, JOURNEY, checkJourney(false));
add('outside-page', { host: 'shadow', card: CARD }, JOURNEY, checkJourney(true));
add('outside-page-zoom', { host: 'shadow', zoom: 1.25, card: CARD }, JOURNEY, checkJourney(true));
add('outside-window', { card: CARD }, JOURNEY, checkJourney(true));

const PRESENT = 'await ready(EN); return { has: rails().length > 0, spacer: !!root().querySelector(".fushi-nav-spacer"), errors: w.__errors };';
const present = (name, opts, want) => add(name, opts, PRESENT.replace('EN', opts.entries), (r) => {
  eq(r, { has: want, spacer: false, errors: [] }, '跳转条是否出现');
});
present('single-short', { entries: 1, dicts: 1, lines: 2 }, false);
present('single-long', { entries: 1, dicts: 2, lines: 40 }, true);
present('single-short-outside', { host: 'shadow', entries: 1, dicts: 1, lines: 2, card: CARD }, false);
present('switched-off', { entries: 3, on: false }, false);
present('switched-off-outside', { entries: 3, on: false, card: CARD }, false);
present('groups-all-hidden', { entries: 3, prefs: { popupNavHiddenGroups: ['dictionary', 'entry', 'end'] } }, false);
// 正文刚好放得下时，跳转条自己那一行不能反过来让它「放不下」。
add('row-does-not-justify-itself', { entries: 1, dicts: 1, lines: 2 }, `
await ready(1); const pad = d.body.appendChild(d.createElement('div')); const rest = d.body.offsetHeight; const out = [];
for (const total of [w.innerHeight - 10, w.innerHeight + 30, 0]) {
  pad.style.height = Math.max(0, total - rest) + 'px'; w.__fushiNavUpdate(); await sleep(60); w.__fushiNavUpdate(); await sleep(60); out.push(rails().length);
}
return out;`, (r) => eq(r, [0, 1, 0], '出现与消失'));

add('switched-off-actions', { on: false }, `
await ready(3); const a = w.fushiPopupRunAction('dictnext'); await sleep(80); await settle(); return { a, top: below(groups()[1]) };`, (r) => {
  eq(r.a, true, '跳转条关着，快捷键动作照常'); ok(r.top >= 0 && r.top <= 14, `落点 ${r.top}`);
});
add('collapsed-stay-collapsed', { collapsed: ['辞書1'] }, `
await ready(3); const before = groups()[1].open; await press('dictnext'); return { before, after: groups()[1].open };`,
(r) => eq(r, { before: false, after: false }, '折起的词典不自动展开'));

// ── 摆放 ──
const PLACE = 'await ready(3); return { box: box(), vertical: q(".rail").classList.contains("v"), cls: q(".rail").className, n: rails().length, errors: w.__errors };';
const CARDBOX = [200, 100, 620, 620];
add('place-left', { host: 'shadow', card: CARD, prefs: { popupNavLeft: true } }, PLACE, (r) => eq(r.box[2], 192, '用户选左边'));
add('place-flip', { host: 'shadow', card: { x: 470, y: 100, screen: SCREEN } }, PLACE, (r) => eq(r.box[2], 462, '右边放不下换左边'));
add('place-above', { host: 'shadow', width: 880, height: 480, card: { x: 10, y: 200, screen: SCREEN } }, PLACE, (r) => {
  eq(r.vertical, false, '横排'); eq(r.box[3], 192, '上沿外');
});
add('place-avoid-word', { host: 'shadow', width: 880, height: 480, card: { x: 10, y: 100, screen: SCREEN, word: { left: 600, top: 60, width: 200, height: 30 } } }, PLACE, (r) => {
  eq(r.vertical, false, '横排'); ok(!hits(r.box, [600, 60, 800, 90]), `不盖被查的词 ${r.box}`);
});
// 四面都没地方：弹窗在背着被查的词的那一头让出一条，跳转条仍在外面；弹窗太矮让不出才画进去。
for (const [name, word, zoom] of [['top', null, 1], ['bottom', { left: 300, top: 0, width: 40, height: 4 }, 1], ['zoom', null, 1.25]]) {
  add('place-yields-' + name, { host: 'shadow', zoom, width: 890, height: 690, card: { x: 5, y: 5, screen: SCREEN, word } }, `
await ready(3); await window.__sync(); await sleep(60); const c = scroller().getBoundingClientRect(); const r = { box: box(), card: [c.left, c.top, c.right, c.bottom].map(Math.round), n: rails().length };
window.__sync(); await sleep(60); const again = scroller().getBoundingClientRect(); r.again = Math.round(again.height - c.height); r.errors = w.__errors; return r;`, (r) => {
    eq([r.n, r.again, r.errors], [1, 0, []], '只有一根，弹窗不会越让越矮');
    ok(!hits(r.box, r.card), `在弹窗外面 ${JSON.stringify(r)}`); ok(r.box[1] >= 0 && r.box[3] <= 700, `不出屏 ${r.box}`);
    ok(name === 'bottom' ? r.box[1] >= r.card[3] : r.box[3] <= r.card[1], `在背着词的那一头 ${JSON.stringify(r)}`);
  });
}
add('place-too-short', { host: 'shadow', width: 890, height: 190, card: { x: 5, y: 5, screen: [900, 200] } }, PLACE, (r) => {
  eq(r.n, 1, '改画在弹窗里'); ok(r.box[1] >= 5 && r.box[3] <= 60, `正文上方一行 ${r.box}`);
});
add('rail-capsules', { host: 'shadow', card: CARD }, `await ready(3); const s = getComputedStyle(q('.seg')); return [s.boxShadow !== 'none', qa('.seg').length, s.backgroundColor];`, (r) => {
  eq(r.slice(0, 2), [true, 2], '两块胶囊，带阴影'); ok(r[2] !== 'rgba(0, 0, 0, 0)', `胶囊有底 ${r[2]}`);
});
for (const host of ['doc', 'shadow']) {
  add(`place-clear-of-text-${host}`, { host, card: CARD, prefs: { popupNavTabs: true } }, PLACE, (r) => ok(!hits(r.box, CARDBOX), `不压卡片 ${r.box}`));
}
add('position', { host: 'shadow', card: CARD, prefs: { popupNavPosition: 0 } }, `
await ready(3); const top = box()[1]; w.popupNavPosition = 100; w.fushiSettingsChanged(false); await sleep(60); return { top, bottom: box()[3] };`,
(r) => eq(r, { top: 100, bottom: 620 }, '两端对齐卡片'));
// ── 大小 ──
const SIZE = `
await ready(3); await settle(); const dims = (r) => [r.width, r.height].map(Math.round);
const b = btn('dictprev').getBoundingClientRect(); const r = rail().getBoundingClientRect();
return { rail: dims(r), button: dims(b), left: Math.round(r.left), inside: b.left >= r.left - 1 && b.right <= r.right + 1, errors: w.__errors };`;
for (const host of ['doc', 'shadow']) {
  let base = null;
  for (const size of [100, 70, 150]) {
    add(`size-${size}-${host}`, { host, card: CARD, prefs: { popupNavSize: size } }, SIZE, (r) => {
      eq([r.inside, r.errors], [true, []], '按钮在条里');
      if (size === 100) base = r;
      if (base) ok(Math.abs(r.rail[0] - base.rail[0] * size / 100) <= 1 && Math.abs(r.button[1] - base.button[1] * size / 100) <= 1 && r.left === base.left,
        `按比例缩放、离卡片的距离不变 ${JSON.stringify([base, r])}`);
      ok(Math.abs(r.rail[0] - 44 * size / 100) <= 1, `条宽 ${r.rail}`);
    });
  }
}
add('size-small-touch', { card: CARD, cls: 'fushi-m3e fushi-touch', prefs: { popupNavSize: 70 } }, SIZE,
  (r) => ok(r.button[0] >= 47 && r.button[1] >= 47, `触屏点按区不缩 ${r.button}`));
add('size-live', { card: CARD }, `
await ready(3); await settle(); const a = rail().getBoundingClientRect().width; w.popupNavSize = 200; w.fushiSettingsChanged(false); await sleep(80); return rail().getBoundingClientRect().width / a;`,
(r) => ok(r > 1.5, `改了立刻生效 ${r}`));
add('groups-hidden', { card: CARD, prefs: { popupNavHiddenGroups: ['entry', 'end'] } }, 'await ready(3); btn("dictionaries").click(); await sleep(50); return { a: acts(), n: menuRows().length };',
  (r) => eq(r, { a: ['dictprev', 'dictionaries', 'dictnext'], n: 3 }, '只留词典一组'));

// ── 直接选词典 ──
const MANY = Array.from({ length: 36 }, (_, i) => `第${i}辞典`);
for (const [name, opts] of [['page', { host: 'shadow' }], ['window', {}]]) {
  // 词条列表：每个词条一行（词、读音、几本、第一条释义），点了就跳；两张列表在一个菜单里切换。
  add(`entry-list-${name}`, { ...opts, entries: 4, dicts: 2, card: CARD }, `
await ready(4); w.lookupEntries[2].reading = 'よみ'; await press('next');
const sel = () => [...menu().querySelectorAll('.fushi-nav-tab')].map((t) => t.getAttribute('aria-selected')); const text = (s) => menuRows().map((m) => (m.querySelector(s) || {}).textContent || '');
btn('entries').click(); await sleep(260); const r = { open: btn('entries').classList.contains('open'), sel: sel(), tabs: [...menu().querySelectorAll('.fushi-nav-tab')].map((t) => t.textContent) };
r.terms = text('.fushi-toc-label'); r.notes = text('.fushi-toc-note'); r.meta = text('.fushi-toc-meta'); r.gloss = text('.fushi-toc-detail').map((t) => t.length > 0 && t.length <= 61 && !t.includes('【辞書'));
r.now = menuRows().findIndex((m) => m.classList.contains('is-current')); r.filter = !!menu().querySelector('.fushi-nav-filter');
const key = (k) => (menu().getRootNode().activeElement || menu()).dispatchEvent(new w.KeyboardEvent('keydown', { key: k, bubbles: true, composed: true, cancelable: true }));
key('ArrowRight'); r.dictRows = text('.fushi-toc-label'); r.sel2 = sel(); key('ArrowLeft'); r.back = menuRows().length;
menuRows()[3].click(); await sleep(260); await settle(); r.at = label('entries'); r.marked = entries().findIndex((e) => e.classList.contains('entry-current')); r.closed = [!!menu(), btn('entries').classList.contains('open')];
btn('entries').click(); await sleep(60); btn('entries').click(); await sleep(260); r.toggled = !menu();
btn('entries').click(); await sleep(60); menuRows()[0].click(); await sleep(260); await settle(); r.top = scroller().scrollTop;
btn('entries').click(); await sleep(60); r.ends = [...menu().querySelectorAll('.fushi-nav-end')].map((b) => b.disabled); menu().querySelectorAll('.fushi-nav-end')[1].click(); await sleep(260); await settle();
r.bottom = Math.round(scroller().scrollHeight - scroller().clientHeight - scroller().scrollTop); r.beyond = w.fushiPopupJumpToEntry(4); r.errors = w.__errors; return r;`, (r) => {
    eq([r.open, r.sel, r.tabs], [true, ['false', 'true'], ['Dict 2', 'Entry 4']], '点词条开的是词条');
    eq(r.terms.length, 4, '每个词条一行'); eq(new Set(r.terms).size, 4, '列的是各自的词'); eq(r.notes[2], 'よみ', '读音');
    eq(r.meta, Array(4).fill('2 dict.'), '几本词典'); eq(r.gloss, Array(4).fill(true), '第一条释义');
    eq([r.now, r.filter], [1, false], '当前那条；不多就没有筛选框');
    eq([r.dictRows, r.sel2, r.back], [['辞書0', '辞書1'], ['true', 'false'], 4], '左右键换列表');
    eq([r.at, r.marked, r.closed], ['Entry 4/4', 3, [false, false]], '点哪条跳哪条，菜单收起'); eq(r.toggled, true, '再点收起');
    eq([r.top, r.ends], [0, [true, false]], '第一条 = 到顶，到了就不可点'); ok(r.bottom <= 1, `到底 ${r.bottom}`);
    eq([r.beyond, r.errors], [false, []], '越界不跳');
  });
  add(`many-${name}`, { ...opts, entries: 2, dicts: 36, lines: 3, names: MANY, card: CARD }, `
await ready(2); w.fushiPopupJumpToDictionary(20); await sleep(60); await settle();
const r = { count: label('dictionaries') }; btn('dictionaries').click(); await sleep(260);
const list = menu().querySelector('.fushi-toc-list'); const lr = list.getBoundingClientRect();
const cur = list.querySelector('.is-current').getBoundingClientRect(); r.seen = cur.top >= lr.top - 1 && cur.bottom <= lr.bottom + 1; r.rows = list.children.length;
r.columns = new Set([...list.children].map((e) => Math.round(e.getBoundingClientRect().left))).size;
const f = menu().querySelector('.fushi-nav-filter'); f.value = '第3'; f.dispatchEvent(new w.Event('input', { bubbles: true })); r.left = [...list.children].filter((e) => !e.hidden).length;
f.value = '第31'; f.dispatchEvent(new w.Event('input', { bubbles: true })); f.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
await sleep(260); await settle(); r.after = label('dictionaries'); r.menu = !!menu();
btn('dictionaries').click(); await sleep(60); btn('dictionaries').click(); await sleep(260); r.toggled = !menu();
r.errors = w.__errors; return r;`, (r) => {
    eq(r.count, 'Dict. 21/36', '第几本'); eq(r.seen, true, '打开时当前那本在视野里'); eq(r.rows, 36, '每本一行'); ok(r.columns >= 2, `分列 ${r.columns}`);
    eq(r.left, 7, '边打边筛（3、30～35）'); eq(r.after, 'Dict. 32/36', '回车跳第一个'); eq([r.menu, r.toggled], [false, true], '关菜单'); eq(r.errors, [], '页面报错');
  });
}
add('wheel-preview', { card: CARD, dicts: 8 }, `
await ready(3); const b = btn('dictionaries'); const at = scroller().scrollTop;
for (let i = 0; i < 3; i++) b.dispatchEvent(new WheelEvent('wheel', { deltaY: 100, bubbles: true, cancelable: true }));
const r = { preview: label('dictionaries'), still: scroller().scrollTop === at, tip: d.querySelector('.fushi-nav-tip.on').textContent };
await sleep(400); await settle(); r.top = below(groups()[3]); return r;`, (r) => {
  eq([r.preview, r.still, r.tip], ['Dict. 4/8', true, '辞書3'], '滚轮只预选'); ok(r.top >= 0 && r.top <= 14, `停下才跳 ${r.top}`);
});
add('hold-repeats', { card: CARD, dicts: 8 }, `
await ready(3); const b = btn('dictnext'); b.dispatchEvent(new PointerEvent('pointerdown', { button: 0, bubbles: true, composed: true })); await sleep(420 + 170 * 2 + 90);
b.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, composed: true })); b.click(); await sleep(300); const a = label('dictionaries'); await sleep(400); return [a, label('dictionaries')];`,
(r) => { ok(/^Dict\. [3-5]\/8$/.test(r[0]), `按住连走 ${r}`); eq(r[0], r[1], '松手停住'); });
add('tip-names-target', { host: 'shadow', card: CARD }, `
await ready(3); btn('dictnext').dispatchEvent(new PointerEvent('pointerenter', { pointerType: 'mouse' })); return q('.tip.on').textContent;`, (r) => eq(r, 'Next: 辞書1', '提示写下一本的名字'));

// ── 词典书签 ──
add('tabs', { host: 'shadow', card: CARD, lines: 5, dicts: 6, prefs: { popupNavTabs: true } }, `
await ready(3); const tabs = () => qa('.tab').map((t) => t.className.replace('tab', '').trim());
const r = { names: qa('.tab').map((t) => t.textContent), before: tabs() }; await press('dict:4'); r.after = tabs(); r.top = below(groups()[4]);
await press('next'); r.entry = label('entries'); qa('.end')[0].click(); await sleep(60); r.end = menuRows().length; r.errors = w.__errors; return r;`, (r) => {
  eq(r.names.length, 6, '一本一张'); eq(r.before[0], 'now', '当前'); ok(r.before.includes('seen') && r.before.includes(''), `在屏幕里 / 没滚到 ${r.before}`);
  eq(r.after[4], 'now', '点哪本亮哪本'); eq(r.entry, 'Entry 2/3', '词条块'); eq(r.end, 2, '到顶 / 到底'); eq(r.errors, [], '页面报错');
});
add('tabs-many', { card: CARD, dicts: 36, lines: 2, names: MANY, prefs: { popupNavTabs: true } }, `
await ready(3); w.fushiPopupJumpToDictionary(30); await sleep(80); await settle(); const l = q('.list').getBoundingClientRect(); const t = q('.tab.now').getBoundingClientRect();
return { box: box(), seen: t.top >= l.top && t.bottom <= l.bottom };`, (r) => { ok(r.box[3] - r.box[1] <= 520, `不比卡片长 ${r.box}`); eq(r.seen, true, '当前那本自动进视野'); });

// ── 拖动：跟手、存成比例、不算点按；宿主改不了设置就拖不动 ──
const DRAG = `
await ready(3); const b = btn('dictnext'); const y0 = box()[1];
const send = (type, y) => (type === 'pointerdown' ? b : window).dispatchEvent(new PointerEvent(type,
  { pointerId: 7, button: 0, screenX: 0, screenY: y, bubbles: true, composed: true, cancelable: true }));
send('pointerdown', 300); send('pointermove', 303); send('pointermove', 360); const at = box()[1] - y0; send('pointerup', 360); b.click(); await sleep(40);
return { at, count: label('dictionaries'), calls: w.__calls.filter((c) => c[0] === 'popupSettings').map((c) => [c[1][0].op, c[1][0].id, c[1][0].value]) };`;
for (const host of ['doc', 'shadow']) {
  add(`drag-${host}`, { host, card: CARD, prefs: { __fushiPopupSettingsHost: 'app' } }, DRAG, (r) => {
    ok(Math.abs(r.at - 60) <= 1, `跟手 ${r.at}`); eq(r.count, 'Dict. 1/3', '拖完不跳'); eq(r.calls.length, 1, '松手存一次');
    eq(r.calls[0].slice(0, 2), ['write', 'lookup.popup_nav_position'], '写哪一项'); ok(r.calls[0][2] > 50 && r.calls[0][2] <= 100, `比例 ${r.calls[0][2]}`);
  });
}
add('drag-unsupported', { card: CARD }, DRAG, (r) => { eq(r.at, 0, '不动'); eq(r.calls, [], '不写'); });

// ── app：状态报给 Flutter ──
add('state-for-app', {}, `
await ready(3); w.fushiNavSetPlacement('outside'); await sleep(40); const inline = rails().length;
await (async () => { w.fushiPopupJump('dictnext'); await sleep(60); await settle(); })();
const sent = w.__calls.filter((c) => c[0] === 'popupNavState').map((c) => c[1][0]); return { inline, s: sent[sent.length - 1] };`, (r) => {
  eq(r.inline, 0, '画在外面时网页里不画'); const { dicts, ...s } = r.s;
  eq(s, { visible: true, dictIndex: 1, dictTotal: 3, entryIndex: 0, entryTotal: 3, can: { dictprev: true, dictnext: true, prev: true, next: true, top: true, bottom: true }, prevDict: '辞書0', nextDict: '辞書2' }, '状态');
  eq(dicts.map((x) => x.name), ['辞書0', '辞書1', '辞書2'], '词典名');
});

// 手机查词页：悬浮底栏盖住 WebView 底部一截，正文末尾垫得出来——跳转条不出现时同样要垫。
for (const on of [true, false]) {
  add(`covered-bottom-${on}`, { on }, `
await ready(3); w.__fushiSetBottomCover(90); await sleep(80); scroller().scrollTop = 1e6; await sleep(60);
return Math.round(groups().pop().getBoundingClientRect().bottom);`, (r) => ok(r <= 430, `末尾被底栏盖住 ${r}`));
}
// 触底才加载的后续结果：到底之后内容变长，继续跟到新的底；用户滚动后不再跟。
add('follow-loaded', {}, `
await ready(3); w.fushiPopupJump('bottom'); await sleep(60); await settle();
const more = w.lookupEntries.concat(JSON.parse(JSON.stringify(w.lookupEntries)).map((e, i) => Object.assign(e, { expression: '追加' + i })));
w.lookupEntries = more; w.updatePopupIncremental(); await until(() => entries().length === 6, 'more'); await sleep(200); await settle();
const gap = Math.round(scroller().scrollHeight - scroller().clientHeight - scroller().scrollTop);
wheel(); scroller().scrollTop = 0; await sleep(80); w.__fushiNavUpdate(); await settle();
return { gap, after: scroller().scrollTop, count: label('entries'), bars: rails().length, errors: w.__errors };`, (r) => {
  ok(r.gap <= 1, `追加后没跟到底，差 ${r.gap}`); eq([r.after, r.count, r.bars, r.errors], [0, 'Entry 1/6', 1, []], '用户滚走后不再拉回');
});
// 与内容内搜索条同时在：两行上下排，词条头让到下面。
for (const host of ['doc', 'shadow']) {
  add(`with-find-bar-${host}`, { host }, `
await ready(3); w.__fushiTocFeatureEnabled = true; w.fushiPopupOpenFind(); await sleep(300); scroller().scrollTop = 200; await sleep(80);
const f = root().querySelector('.fushi-find-bar').getBoundingClientRect(); const n = root().querySelector('.fushi-nav').getBoundingClientRect();
return [n.top, n.bottom - f.top, f.bottom - root().querySelector('.entry-header.is-active').getBoundingClientRect().top].map(Math.round);`, (r) => eq(r, [0, 0, 0], '跳转条、搜索条、词条头首尾相接'));
}
add('icons-flip', { card: CARD }, `
await ready(3); const a = btn('next').innerHTML; d.documentElement.className = 'fushi-apple'; await sleep(80);
return { changed: a !== btn('next').innerHTML, cls: q('.rail').classList.contains('apple') };`, (r) => eq(r, { changed: true, cls: true }, 'Apple 字形'));

const driver = await launchChromeDriver({ budgetMs: 170000 });
// 查词窗的外层文档要摸得到弹窗 iframe：公用的页面服务带 sandbox（来源恒为 null），这里自己起一个。
let served = '';
const server = http.createServer((req, res) => { res.setHeader('content-type', 'text/html; charset=utf-8'); res.end(served); });
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
let visit = 0;
let failed = 0;
const evalCase = async (opts, body) => {
  const [width, height] = opts.card ? opts.card.screen : [opts.width || 420, opts.height || 520];
  await driver.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false });
  if (!opts.card || opts.host === 'shadow') return driver.evalOnPage(page(opts), run(body));
  served = page(opts);
  await driver.navigate(`http://127.0.0.1:${server.address().port}/${++visit}`);
  return driver.evalHere(run(body));
};
try {
  for (const c of cases) {
    try {
      const r = await evalCase(c.opts, c.body);
      c.check(r);
      console.log(`ok ${c.name}`);
    } catch (e) {
      failed++;
      console.error(`FAIL ${c.name}: ${e && e.message ? e.message : e}`);
    }
  }
  const shots = process.env.FUSHI_NAV_SHOTS;
  if (shots) {
    const names = ['大辞泉', '新明解', '大辞林', '明鏡', '三省堂', '日中辞典', '漢字源', 'NHK', 'JMdict', '広辞苑'];
    const base = { host: 'shadow', card: CARD, dicts: 10, lines: 4, names };
    for (const [name, opts, act] of [
      ['bar-m3e', base], ['bar-apple', { ...base, cls: 'fushi-apple' }], ['bar-eink', { ...base, cls: 'eink' }],
      ['tabs-m3e', { ...base, prefs: { popupNavTabs: true } }], ['tabs-apple', { ...base, cls: 'fushi-apple', prefs: { popupNavTabs: true } }],
      ['tabs-eink', { ...base, cls: 'eink', prefs: { popupNavTabs: true } }],
      ['bar-window', { ...base, host: 'doc' }], ['tabs-window', { ...base, host: 'doc', prefs: { popupNavTabs: true } }],
      ['list', { ...base, dicts: 36, names: MANY }, "btn('dictionaries').click();"],
      ['inline', { dicts: 10, lines: 4, names }], ['inline-tabs', { dicts: 10, lines: 4, names, prefs: { popupNavTabs: true } }]]) {
      await evalCase(opts, `await ready(3); w.fushiPopupJumpToDictionary(1); await sleep(80); await settle(); ${act || ''} await sleep(1500); return 1;`);
      const [width, height] = opts.card ? SCREEN : [420, 520];
      fs.writeFileSync(path.join(shots, `nav-${name}.png`), Buffer.from(await driver.capture({ x: 0, y: 0, width, height }), 'base64'));
    }
  }
} finally {
  driver.close();
  server.closeAllConnections();
  server.close();
}
if (failed) process.exit(1);
console.log(`PASS popup nav buttons (${cases.length} scenarios)`);
