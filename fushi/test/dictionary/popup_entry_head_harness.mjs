// 词条头一行 + 「⋯」菜单（tools/popup/src/80-entry-head.js）的真 Chrome 行为：加载生产 dict-media.js /
// selection.js / popup.js / popup.css（扩展场景用生成的 content.css，挂在带 zoom 的 shadow 宿主里），
// 真的排版、真的滚动，核对一行里有什么、吸顶与收缩、按钮归谁、放不下的去向、菜单内容、没有词头的
// 状态与宿主驱动的焦点。
//
// 运行：node fushi/test/dictionary/popup_entry_head_harness.mjs（cwd = fushi/）
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { HARNESS_FONT_READY, HARNESS_FONT_STYLE } from './popup_harness_font.mjs';
import { HARNESS_POPUP_SETTLED } from './popup_harness_settle.mjs';

if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}

const here = path.dirname(fileURLToPath(import.meta.url));
const popupDir = path.resolve(here, '..', '..', 'assets', 'popup');
const extDir = path.resolve(here, '..', '..', '..', 'tools', 'browser-extension', 'vendor');
const read = (p) => fs.readFileSync(p, 'utf8');
const esc = (s) => s.replace(/<\/script/gi, '<\\/script');

const CHROME = { close: true, back: false, forward: false, settings: true, actions: [
  { slot: 'favoriteSentence', icon: 'sentFav', label: 'FavSentence', enabled: true },
  { slot: 'playPause', icon: 'play', label: 'Play', enabled: true },
] };

function page({ host = 'doc', width = 420, height = 520, zoom = 1, cls = 'fushi-m3e', entries = 3,
  dicts = 3, lines = 14, word = '見出し', kanji = false, chrome = CHROME, buttons = null, setup = '' }) {
  const data = Array.from({ length: entries }, (_, i) => ({
    expression: `${word}${i}`, reading: `みだし${i}`, matched: `${word}${i}`,
    deinflectionTrace: [{ name: 'past', description: 'past form' }],
    frequencies: [{ dictionary: 'BCCWJ', frequencies: [{ value: 1200, displayValue: '1200' }] },
      { dictionary: 'JPDB', frequencies: [{ value: 800, displayValue: '800' }] }],
    pitches: [{ dictionary: 'NHK', pitchPositions: [0] }], rules: [],
    glossaries: Array.from({ length: dicts }, (_, d) => ({
      dictionary: `辞書${d}`, definitionTags: '', termTags: '',
      content: JSON.stringify([Array.from({ length: lines }, (_, k) => `釈義${i}-${d}-${k}`).join('\n')]),
    })),
  }));
  const dir = host === 'doc' ? popupDir : extDir;
  const css = read(path.join(dir, host === 'doc' ? 'popup.css' : 'content.css'));
  return `<!doctype html><html class="${host === 'doc' ? cls : ''}" data-theme="light"><head><meta charset="utf-8">${HARNESS_FONT_STYLE}
${host === 'doc' ? `<style>:root{--background-color:#fff;--text-color:#222}${css}</style>` : ''}</head><body>
${host === 'doc' ? '<div id="entries-container"></div>' : '<div id="fushi-popup-host"></div>'}
<script>
window.__errors = [];
window.addEventListener('error', (e) => window.__errors.push(String(e.message)));
window.__calls = [];
window.__replies = { lookupSentence: '前の文。${word}0を読む。', duplicateCheck: false, favoriteCheck: false, favoriteEntry: true };
// 上下文草稿归宿主：页面请求几句，宿主改完把实际句数推回来（app 里是 MiningSentenceDraft）。
window.__draft = { prev: 0, next: 0 };
window.__pushDraft = (draft) => { window.__draft = draft; window.setSentenceContextMirror(draft.prev, draft.next); };
window.flutter_inappwebview = { callHandler(name, ...args) {
  window.__calls.push([name, args]);
  if (name === 'setSentenceContext') window.__pushDraft({ prev: args[0].prev, next: args[0].next });
  if (name === 'clearSentenceDraft') window.__pushDraft({ prev: 0, next: 0 });
  return Promise.resolve(name in window.__replies ? window.__replies[name] : null);
} };
window.collapseDictionaries = false;
window.audioSources = ['x'];
window.sentenceDraftEnabled = true;
window.advancedMiningEnabled = true;
window.__fushiCopySentenceHost = true;
window.__fushiHostChrome = ${JSON.stringify(chrome)};
window.__fushiHeaderButtons = ${JSON.stringify(buttons)};
${host === 'doc' ? `window.__fushiLookupSentenceHost = true; document.documentElement.style.zoom = '${zoom}';` : `
const host = document.getElementById('fushi-popup-host');
host.style.cssText = 'position:fixed;left:0;top:0;width:${width / zoom}px;height:${height / zoom}px;overflow-y:auto;zoom:${zoom};background:#fff';
const shadow = host.attachShadow({ mode: 'open' });
shadow.innerHTML = '<style>' + ${esc(JSON.stringify(css))} + '#entries-container{position:static!important;width:100%!important;max-width:none!important;height:auto!important;max-height:none!important;overflow:visible!important;zoom:1!important}</style><div id="entries-container" class="${cls}"></div>';
window.__fushiRoot = shadow;`}
${setup}
</script>
<script>${esc(read(path.join(dir, 'dict-media.js')))}</script>
<script>${esc(read(path.join(host === 'doc' ? popupDir : extDir, 'selection.js')))}</script>
<script>${esc(read(path.join(dir, 'popup.js')))}</script>
<script>
window.lookupEntries = ${esc(JSON.stringify(data))};
${kanji ? "window.kanjiResults = [{ character: '暗', dictName: 'KANJIDIC2', onyomi: ['アン'], kunyomi: ['くら.い'], meanings: ['darkness'], stats: {}, tags: [] }];" : ''}
${HARNESS_FONT_READY}.then(() => window.renderPopup());
</script></body></html>`;
}

const TOOLS = `${HARNESS_POPUP_SETTLED}
const w = window;
const d = document;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (fn, what) => {
  for (let i = 0; i < 300; i++) { const v = fn(); if (v) return v; await sleep(20); }
  throw new Error('timeout: ' + what);
};
const root = () => w.__fushiRoot || d;
const scroller = () => w.__fushiRoot ? w.__fushiRoot.host : d.scrollingElement;
const entries = () => [...root().querySelectorAll('.entry')];
const heads = () => [...root().querySelectorAll('.entry-header')];
const cs = (e, p) => w.getComputedStyle(e, p);
const seen = (e) => { const r = e.getBoundingClientRect(); return cs(e).visibility === 'visible' && cs(e).display !== 'none' && r.width > 0; };
const slotOf = (b) => b.dataset.headSlot || (b.classList.contains('audio-button') ? 'audio' : [...b.classList].find((c) => /^head-(back|more|stuck-more|close)$/.test(c)) || b.className);
// 这个词条的头露着哪些按钮：第一行，加上两行排法时它下面的工具行。
const tools = (h) => h.__fushiHead.tools && h.__fushiHead.tools.isConnected ? h.__fushiHead.tools : null;
const first = (h) => [...h.querySelectorAll('button')].filter(seen).map(slotOf);
const second = (h) => tools(h) ? [...tools(h).querySelectorAll('button')].filter(seen).map(slotOf) : [];
const row = (h) => [...first(h), ...second(h)];
const moreOf = (h) => [h.querySelector('.head-stuck-more'), h.__fushiHead.more].find(seen);
const slot = (h, sel) => h.querySelector(sel) || (tools(h) && tools(h).querySelector(sel));
const active = () => heads().find((h) => h.classList.contains('is-active'));
const box = (e) => { const r = e.getBoundingClientRect(); return { l: Math.round(r.left), t: Math.round(r.top), r: Math.round(r.right), b: Math.round(r.bottom), w: Math.round(r.width), h: Math.round(r.height) }; };
const menu = () => w.__fushiEntryHeadDebug.menu();
const tiles = () => [...menu().querySelectorAll('.fushi-more-tile')].map((t) => t.dataset.headSlot);
const openMore = async () => { moreOf(active()).click(); await sleep(400); return menu(); };
const scrollY = async (y) => { scroller().scrollTop = y; await sleep(120); };
const hostActions = () => w.__calls.filter((c) => c[0] === 'popupHostAction').map((c) => c[1][0].action);
const ready = async (n) => { await popupSettled(root, n); await sleep(300); };
`;
const run = (body) => `(async () => { ${TOOLS} ${body} })()`;

// FUSHI_HEAD_SHARD=i/n：只跑第 i 片，几片可以同时跑。
const [shard, shards] = (process.env.FUSHI_HEAD_SHARD || '0/1').split('/').map(Number);
let seq = 0;
const cases = [];
const add = (name, opts, body, check) => { if (seq++ % shards === shard) cases.push({ name, opts, body, check }); };
const eq = (a, b, msg) => {
  const [x, y] = [JSON.stringify(a), JSON.stringify(b)];
  if (x !== y) throw new Error(`${msg}: got ${x}, want ${y}`);
};
const ok = (v, msg) => { if (!v) throw new Error(msg); };

for (const cls of ['fushi-m3e', 'fushi-apple', 'eink']) {
  add('rest-' + cls, { cls }, `
await ready(3);
const paint = (b) => cs(b).backgroundColor;
const h = active();
const bare = [...h.querySelectorAll('button'), ...tools(h).querySelectorAll('button')].filter((b) => seen(b) && b.dataset.headSlot !== 'mine')
  .filter((b) => paint(b) !== 'rgba(0, 0, 0, 0)' || cs(b).borderTopWidth !== '0px').map(slotOf);
const mine = h.querySelector('.mine-button');
const filled = paint(mine);
w.__replies.duplicateCheck = true; await mine.__fushiRefreshMineState(); await sleep(600);
const card = cs(entries()[0].querySelector('.glossary-group'));
const edge = heads().map((x) => box(x).r - box([...x.querySelectorAll('.header-buttons > button')].filter(seen).pop()).r);
const mines = heads().map((x) => paint(x.querySelector('.mine-button')));
const word = box(h.querySelector('.expression')), t = tools(h);
const reading = t.querySelector('.head-lead').firstElementChild;
const tile = (b) => { const c = cs(b); return [b.clientWidth - parseFloat(c.paddingLeft) - parseFloat(c.paddingRight), b.clientHeight - parseFloat(c.paddingTop) - parseFloat(c.paddingBottom)]; };
return { rows: heads().map((x) => [first(x), second(x)]), edge, tiles: [...h.querySelectorAll('button'), ...t.querySelectorAll('button')].filter(seen).map(tile), tools: box(t).t - box(h).b, lead: !!reading && reading.matches('.entry-reading, .pitch-section'), mines, bare, filled, mined: paint(mine), top: box(h).t,
  card: [card.borderLeftWidth, card.borderBottomWidth, card.backgroundColor, card.boxShadow],
  tags: [...root().querySelectorAll('.entry-header-meta *')].filter((n) => !n.closest('.frequency-group')).filter((n) => paint(n) !== 'rgba(0, 0, 0, 0)' || cs(n).borderLeftWidth !== '0px').length,
  ruby: root().querySelectorAll('.entry-header ruby').length, errors: w.__errors };`,
  (r) => {
    const own = ['audio', 'favorite', 'head-more'];
    eq(r.rows, [[['mine', 'head-close'], own], [['mine'], own], [['mine'], own]], '第一行只有制卡和关闭（只画一颗），其余在读音那行');
    eq([r.tools, r.lead], [0, true], '工具行紧接第一行，里面是读音');
    ok(r.tiles.every(([a, b]) => a === 32 && b === 32), `按钮看得见的底一样大 ${JSON.stringify(r.tiles)}`);
    eq(new Set(r.edge).size, 1, `每一排都贴着同一条右缘，不留空位 ${r.edge}`);
    if (cls !== 'eink') ok(r.mines[0] !== r.mines[1] && r.mines[1] === r.mines[2], `只有正在看的词条是实心制卡 ${r.mines}`);
    eq(r.bare, [], '静息时除制卡外无底无框');
    ok(r.filled !== 'rgba(0, 0, 0, 0)', '制卡是实心');
    if (cls !== 'eink') ok(r.mined !== 'rgba(0, 0, 0, 0)' && r.mined !== r.filled, `已制卡换成浅底 ${r.mined}`);
    eq(r.top, 0, '第一行贴顶');
    eq(r.card, ['0px', '0px', 'rgba(0, 0, 0, 0)', 'none'], '词典没有卡片');
    eq(r.tags, 0, '第二行除词频外是纯文字');
    eq(r.ruby, 0, '词头不带注音标签，读音是旁边的纯文字');
    eq(r.errors, [], '页面报错');
  });
}

const SCROLL = `
await ready(3);
const z = __Z__;
const h0 = active();
const rest = { font: parseFloat(cs(h0.querySelector('.expression')).fontSize), reading: seen(h0.querySelector('.entry-head-reading')), h: box(h0).h };
const total = scroller().scrollHeight;
await scrollY(200);
const view = w.__fushiRoot ? scroller().getBoundingClientRect().top : 0;
const group = entries()[0].querySelector('.glossary-group');
const label = group.querySelector('.dict-label');
const s = { top: Math.round(box(h0).t - view), stuck: h0.classList.contains('is-stuck'), h: box(h0).h,
  font: parseFloat(cs(h0.querySelector('.expression')).fontSize), reading: seen(h0.querySelector('.entry-head-reading')),
  label: Math.abs(box(label).t - box(h0).b) <= 1, same: scroller().scrollHeight === total };
// 停到第二个词条的正文里：整排按钮换给它。
await scrollY(200 + (entries()[1].getBoundingClientRect().top - view + 60) / (w.__fushiRoot ? z : 1));
w.__calls.length = 0;
const at = heads().indexOf(active());
const rows = heads().map(first);
const stuckMenu = await openMore(); const gone = tiles(); stuckMenu.querySelector('[data-head-slot="favorite"]').click(); await sleep(300);
const fav = w.__calls.filter((c) => c[0] === 'favoriteEntry').map((c) => c[1][0].expression);
// 下一个词条的头刚碰到第一行时，屏上仍有一整排按钮。
await scrollY(scroller().scrollTop + (entries()[2].getBoundingClientRect().top - view - 20) / (w.__fushiRoot ? z : 1));
const closer = active().querySelector('.mine-button');
const handoff = { at: heads().indexOf(active()), top: Math.round(box(closer).t - view) };
await scrollY(0);
return { rest, s, at, rows, gone, fav, handoff, back: heads().indexOf(active()), errors: w.__errors };`;
const checkScroll = (zoom) => (r) => {
  eq(r.rest.reading, false, '静息时读音只在第二行');
  eq([r.s.top, r.s.stuck], [0, true], '吸顶');
  eq(r.s.h, r.rest.h, '收缩不改第一行高度');
  ok(r.s.font < r.rest.font, '词头变小');
  eq(r.s.reading, true, '读音跟在词头后面');
  eq(r.s.label, true, '词典名吸在词条头下面');
  eq(r.s.same, true, '收缩不改正文总高');
  eq(r.at, 1, '按钮换给正在看的词条');
  eq(r.rows, [['mine'], ['head-stuck-more', 'mine', 'head-close'], ['mine']], '关闭跟着正在看的词条；工具行滚走后第一行补一颗 ⋯');
  eq(r.gone.slice(0, 2), ['audio', 'favorite'], '滚走的发音 / 收藏在菜单里点');
  eq(r.fav, ['見出し1'], '收藏作用于正在看的词条');
  eq(r.handoff.at, 2, '交接');
  ok(r.handoff.top >= 0 && r.handoff.top <= 30 * zoom, `交接时按钮完整在屏上 ${r.handoff.top}`);
  eq(r.back, 0, '滚回最顶');
  eq(r.errors, [], '页面报错');
};
add('scroll', {}, SCROLL.replace('__Z__', '1'), checkScroll(1));
add('scroll-zoom', { zoom: 1.5, width: 640 }, SCROLL.replace('__Z__', '1.5'), checkScroll(1.5));
add('scroll-shadow', { host: 'shadow', zoom: 1.25, width: 520 }, SCROLL.replace('__Z__', '1.25'), checkScroll(1.25));

add('more-menu', { height: 640 }, `
await ready(3);
const m = await openMore();
const parts = [...m.children].map((c) => c.className);
const r = { parts, tiles: tiles(), quote: m.querySelector('.fushi-more-quote').textContent, mark: m.querySelector('mark').textContent,
  text: m.textContent, box: box(m), more: box(moreOf(active())), modal: w.__fushiPopupModalDepth };
const plus = m.querySelector('.context-stepper-btn.plus[data-dir="prev"]');
plus.click(); await sleep(60);
r.count = m.querySelector('.context-count[data-dir="prev"]').textContent;
r.clear = !m.querySelector('.clear-draft-button').hidden;
w.__calls.length = 0;
m.querySelector('[data-head-slot="favoriteSentence"]').click(); await sleep(260);
r.closed = !menu(); r.actions = hostActions(); r.modalAfter = w.__fushiPopupModalDepth;
await openMore(); menu().querySelector('.fushi-more-settings').click(); await sleep(60);
await openMore(); menu().querySelector('[data-head-slot="copySentence"]').click(); await sleep(60);
r.copied = w.__calls.some((c) => c[0] === 'copySentence'); r.settings = hostActions();
await openMore(); menu().dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true })); r.esc = !menu();
await openMore(); d.body.dispatchEvent(new w.PointerEvent('pointerdown', { bubbles: true })); r.outside = !menu();
r.errors = w.__errors; return r;`, (r) => {
  eq(r.parts, ['fushi-more-quote', 'fushi-more-adjust', 'fushi-more-grid', 'fushi-more-settings'], '菜单从上到下');
  eq(r.tiles, ['copySentence', 'advanced', 'favoriteSentence', 'playPause'], '「更多」里的按钮连成一片');
  eq([r.quote, r.mark], ['前の文。見出し0を読む。', '見出し0'], '当前原句');
  ok(r.box.w <= 320 && r.box.t >= r.more.b && r.box.r <= 412, `菜单从 ⋯ 下面展开 ${JSON.stringify(r.box)}`);
  eq([r.modal, r.modalAfter], [1, 0], '开着时登记为模态');
  eq([r.count, r.clear], ['1', true], '前后文加减句');
  eq([r.closed, r.actions], [true, ['favoriteSentence']], '点网格 = 点那颗按钮');
  eq([r.settings.slice(-1), r.copied], [['settings'], true], '弹窗设置 / 复制原句');
  eq([r.esc, r.outside], [true, true], 'Esc 与外点关闭');
  eq(r.errors, [], '页面报错');
});

add('more-menu-short', { height: 220 }, `
await ready(3); const m = await openMore(); const b = box(m);
m.scrollTop = 1e6; await sleep(40); const last = box(m.querySelector('.fushi-more-settings'));
return { b, scrolls: m.scrollHeight > m.clientHeight, last };`, (r) => {
  ok(r.b.t >= 0 && r.b.b <= 220, `矮弹窗里不出界 ${JSON.stringify(r.b)}`);
  ok(r.scrolls && r.last.b <= r.b.b, '滚得到最后一项');
});

add('extension', { host: 'shadow', chrome: null, setup: 'window.__fushiLookupSentence = "見出し0だ";' }, `
await ready(3); const rows = heads().map(row); const m = await openMore();
const plus = m.querySelector('.context-stepper-btn.plus[data-dir="next"]'); plus.click(); await sleep(60);
return { rows, tiles: tiles(), quote: m.querySelector('.fushi-more-quote').textContent, settings: !!m.querySelector('.fushi-more-settings'),
  count: m.querySelector('.context-count[data-dir="next"]').textContent, fonts: !!m.querySelector('.fushi-more-font'), errors: w.__errors };`, (r) => {
  eq(r.rows[0], ['mine', 'audio', 'favorite', 'head-more'], '没有宿主控件的表面不画关闭');
  eq(r.settings, false, '到不了设置页就不显示');
  eq([r.quote, r.count], ['見出し0だ', '1'], '菜单挂在弹窗之外也能更新');
  eq(r.errors, [], '页面报错');
});

const TIERS = { order: ['copySentence', 'advanced'], pinned: ['copySentence', 'advanced', 'favorite', 'favoriteSentence', 'playPause'], hidden: ['playPause'],
  schemes: { 'scheme:a': { label: 'LongSchemeName', overrides: {} } } };
add('tiers-wide', { width: 860, buttons: TIERS }, `
await ready(3); const r = { row: row(active()) }; await openMore(); r.tiles = tiles(); return r;`, (r) => {
  eq(r.row, ['audio', 'copySentence', 'advanced', 'favorite', 'favoriteSentence', 'head-more', 'mine', 'head-close'], '按用户排布常驻');
  eq(r.tiles, ['scheme:a'], '更多；隐藏的哪都不出现');
});
add('tiers-narrow', { width: 300, cls: 'fushi-m3e fushi-touch', buttons: TIERS, word: '長い見出し語' }, `
await ready(3); const h = active();
const sizes = [...h.querySelectorAll('button'), ...tools(h).querySelectorAll('button')].filter(seen).filter((b) => b.offsetWidth).map((b) => box(b)).filter((b) => b.w < 40 || b.h < 44);
const r = { row: row(h), over: h.scrollWidth <= h.clientWidth, right: box(h.querySelector('.head-close')).r, sizes, word: box(h.querySelector('.expression-scroll')).w };
const e = h.querySelector('.expression-scroll'); r.whole = e.scrollWidth - e.clientWidth <= 1;
await openMore(); r.tiles = tiles(); r.menu = box(menu());
r.small = [...menu().querySelectorAll('button')].filter((b) => b.offsetWidth).map((b) => box(b)).filter((b) => b.w < 44 || b.h < 44);
menu().querySelector('[data-head-slot="favoriteSentence"]').click(); await sleep(60);
r.adv = hostActions().includes('favoriteSentence'); r.errors = w.__errors; return r;`, (r) => {
  eq(r.row.slice(0, 3), ['mine', 'head-close', 'audio'], '第一行只有制卡和关闭');
  eq(r.row.slice(3, -1).concat(r.tiles).sort(), ['advanced', 'copySentence', 'favorite', 'favoriteSentence', 'scheme:a'], '放不下的常驻按钮进「⋯」，一颗不丢');
  ok(r.tiles.includes('favoriteSentence'), `有按钮让位 ${r.tiles}`);
  ok(r.over && r.right <= 300, `不撑宽 ${r.right}`);
  eq([r.sizes, r.small], [[], []], '触屏命中区');
  ok(r.whole, `长词头整个露出 ${r.word}`);
  ok(r.menu.l >= 0 && r.menu.r <= 300, '菜单不出界');
  eq(r.adv, true, '停驻的按钮照常工作');
  eq(r.errors, [], '页面报错');
});

add('meta-inline', { width: 760 }, `
await ready(3); const meta = () => entries()[0].querySelector('.entry-header-meta');
const r = { inline: meta().parentNode === active(), h: box(active()).h };
const stacked = () => active().classList.contains('is-stacked') && tools(active()).nextElementSibling === [...entries()[0].children].find((n) => n.matches('.entry-header-meta'));
w.dispatchEvent(new w.Event('resize')); d.documentElement.style.width = '360px'; await sleep(200);
r.narrow = stacked(); d.documentElement.style.width = ''; await sleep(200);
r.wide = meta().parentNode === active(); await scrollY(200); r.stuck = seen(meta()); r.errors = w.__errors; return r;`, (r) => {
  eq([r.inline, r.narrow, r.wide], [true, true, true], '宽了并进第一行，窄了落到第二行');
  eq([r.h, r.stuck], [48, false], '并进来不增高，吸住后收起');
  eq(r.errors, [], '改宽度不报 ResizeObserver');
});

// 第二行在第一行里外量出的宽必须一样，否则临界宽度上「放得下 → 并进去 → 量宽了 → 放不下」每帧来回翻。
add('meta-inline-stable', { width: 900 }, `
await ready(3); const flips = []; let inlined = 0; let below = 0;
const metas = entries().map((e) => e.querySelector('.entry-header-meta'));
for (let width = 560; width <= 760; width += 4) {
  d.documentElement.style.width = width + 'px'; await sleep(40);
  let n = 0; const mo = new MutationObserver((l) => { n += l.length; });
  metas.forEach((m) => mo.observe(m, { attributes: true, attributeFilter: ['class'] }));
  await sleep(40); mo.disconnect(); if (n) flips.push([width, n]);
  if (metas[1].parentNode === heads()[1]) inlined++; else below++;
}
return { flips, inlined, below, errors: w.__errors };`, (r) => {
  ok(r.inlined > 5 && r.below > 5, `要扫过临界宽度 ${JSON.stringify(r)}`);
  eq(r.flips, [], '宽度不变时第二行不来回换位置');
  eq(r.errors, [], '页面报错');
});

// 手机宽度：词头不被按钮挤；吸住后不再缩第二遍；换词条时让位动画只给接手的那一条。
add('phone-width', { width: 300, cls: 'fushi-m3e fushi-touch', word: 'そん' }, `
await ready(3); const size = (h) => parseFloat(cs(h.querySelector('.expression')).fontSize);
const r = { rows: heads().map(row), rest: size(heads()[0]), first: heads()[0].classList.contains('is-taking-over') };
r.wrapped = heads()[0].classList.contains('is-wrapped');
const mine = heads()[0].querySelector('.mine-button'), c = cs(mine);
r.disc = [mine.clientWidth - parseFloat(c.paddingLeft) - parseFloat(c.paddingRight), mine.clientHeight - parseFloat(c.paddingTop) - parseFloat(c.paddingBottom)];
await scrollY(120); r.stuck = [heads()[0].classList.contains('is-stuck'), size(heads()[0])]; r.stuckRow = first(heads()[0]);
await scrollY(scroller().scrollTop + box(heads()[1]).t); r.taking = heads().map((h) => h.classList.contains('is-taking-over'));
r.errors = w.__errors; return r;`, (r) => {
  const own = ['audio', 'favorite', 'head-more'];
  eq(r.rows, [['mine', 'head-close', ...own], ['mine', ...own], ['mine', ...own]], '三个词条都有自己的按钮');
  eq(r.stuckRow, ['head-stuck-more', 'mine', 'head-close'], '工具行滚走，第一行补一颗 ⋯');
  eq([r.rest, r.wrapped], [26, false], '词头独占一行，原字号放得下');
  eq(r.stuck, [true, 20], '吸住后是 20px，不叠着缩');
  eq(r.disc, [32, 32], '制卡的底是 32 的圆角方，点按区更大');
  eq([r.first, r.taking], [false, [false, true, false]], '让位动画');
  eq(r.errors, [], '页面报错');
});

// 不是正在看的词条，它头上的按钮也照常能用，作用于它自己。
add('other-entry-buttons', { lines: 2, dicts: 1, height: 640 }, `
await ready(3); const h = heads()[1]; const r = { other: active() !== h };
const hit = (b) => { const x = box(b); return b.contains(root().elementFromPoint((x.l + x.r) / 2, (x.t + x.b) / 2)); };
r.hit = ['.favorite-button', '.mine-button', '.head-more'].map((s) => hit(slot(h, s)));
slot(h, '.favorite-button').click(); await sleep(60);
r.fav = w.__calls.filter((c) => c[0] === 'favoriteEntry').map((c) => c[1][0].expression);
moreOf(h).click(); await sleep(400);
const near = () => Math.abs(box(menu()).t - box(moreOf(h)).b) <= 16;
r.near = near(); r.tiles = tiles(); d.body.style.paddingBottom = '900px'; await scrollY(20); r.follows = !!menu() && near();
await scrollY(700); r.gone = !menu(); r.errors = w.__errors; return r;`, (r) => {
  eq([r.other, r.hit, r.fav], [true, [true, true, true], ['見出し1']], '按钮点得到、作用于自己的词条');
  eq([r.near, r.follows, r.gone], [true, true, true], '菜单贴着自己的 ⋯，跟着滚，滚走就收');
  ok(r.tiles.length > 0, '菜单有内容'); eq(r.errors, [], '页面报错');
});

// BUG-4106：第二行并进 / 落下会改被观察的词条头自身尺寸，写若发生在 ResizeObserver 回调里，每次
// 宽度变化都抛「ResizeObserver loop…」，经 window.onerror 桥灌满错误日志。
add('meta-inline-many', { width: 760, entries: 30, dicts: 1, lines: 1 }, `
await ready(30); const inline = () => entries().filter((e) => e.querySelector('.entry-header .entry-header-meta')).length;
const size = async (v, want) => { d.documentElement.style.width = v; for (let i = 0; i < 100 && inline() !== want; i++) await sleep(20); await sleep(60); return inline(); };
const r = { start: inline() }; r.narrow = await size('360px', 0); r.wide = await size('', r.start); r.again = await size('360px', 0);
r.errors = w.__errors; return r;`, (r) => {
  ok(r.start >= 1, `宽弹窗里并进第一行 ${JSON.stringify(r)}`);
  eq([r.narrow, r.wide, r.again], [0, r.start, 0], '每个词条头都跟着宽度换');
  eq(r.errors, [], '改宽度不报 ResizeObserver');
});

add('meta-interactions', { setup: 'window.harmonicFrequency = true;' }, `
await ready(3); const e = entries()[0]; const rows = e.querySelectorAll('.frequency-section .tag-row');
const vis = () => [...rows].map((x) => cs(x).display !== 'none'); const r = { a: vis() };
rows[1].click(); rows[0].click(); r.b = vis(); [...rows].find((x) => cs(x).display !== 'none').click(); r.c = vis();
e.querySelector('.deinflection-tag').click(); await sleep(60); r.tip = !!root().querySelector('.grammar-tooltip');
w.__calls.length = 0; e.querySelectorAll('.expression .expr-char')[2].click(); r.term = w.__calls.filter((c) => c[0] === 'onLinkClick').map((c) => c[1][0]);
r.pitch = !!e.querySelector('.pitch-section .pronunciation-mora-line'); r.source = e.querySelector('.pitch-dict-label').textContent; return r;`, (r) => {
  ok(JSON.stringify(r.a) !== JSON.stringify(r.b) || JSON.stringify(r.b) !== JSON.stringify(r.c), `词频平均切换 ${JSON.stringify(r)}`);
  eq(r.tip, true, '变形说明'); eq(r.term, ['し0'], '逐字点词头'); eq([r.pitch, r.source], [true, 'NHK'], '音调线与来源');
});

add('bare-empty', { entries: 0 }, `
await until(() => heads().length, 'bare'); await sleep(100); const h = heads()[0]; h.querySelector('.head-close').click();
return { row: row(h), actions: hostActions(), msg: !!root().querySelector('.no-results') };`, (r) => {
  eq(r.row, ['head-more', 'head-close'], '查无结果仍能关'); eq(r.actions, ['close'], '关闭'); eq(r.msg, true, '空态还在');
});
add('bare-kanji', { entries: 0, kanji: true, chrome: { close: true, back: true, actions: [] } }, `
await until(() => heads().length, 'bare'); await sleep(100); const h = heads()[0]; h.querySelector('.head-back').click();
return { row: row(h).filter((x) => x !== 'head-more'), actions: hostActions(), card: !!root().querySelector('.kanji-card-section') };`, (r) => {
  eq(r.row, ['head-back', 'head-close'], '只有汉字卡仍能退能关'); eq(r.actions, ['back'], '后退'); eq(r.card, true, '汉字卡');
});
add('bare-no-chrome', { entries: 0, chrome: null }, `
await until(() => root().querySelector('.no-results'), 'empty'); await sleep(60); return heads().map((h) => cs(h).display);`,
(r) => eq(r, ['none'], '宿主给不出控件就不画空条'));
add('kanji-below-head', { kanji: true }, `
await ready(3); const k = box(root().querySelector('.kanji-card-section')); return { head: box(active()).t, below: k.t >= box(active()).b, once: root().querySelectorAll('.kanji-card-section').length };`,
(r) => eq(r, { head: 0, below: true, once: 1 }, '汉字卡在词条头下面'));

add('host-chrome-updates', {}, `
await ready(3); const r = { back: row(active()).includes('head-back') };
w.fushiSetHostChrome({ close: true, back: true, forward: true, settings: false, actions: [{ slot: 'playPause', icon: 'pause', label: 'Pause', active: true, enabled: false }] }); await sleep(80);
r.after = row(active()); const m = await openMore(); const t = m.querySelector('[data-head-slot="playPause"]');
r.tile = [t.textContent, t.disabled, t.classList.contains('is-on')]; r.tiles = tiles(); r.settings = !!m.querySelector('.fushi-more-settings');
w.fushiSetHostChrome({ close: true, back: true, actions: [{ slot: 'playPause', icon: 'play', label: 'Play', enabled: true }] }); await sleep(40);
r.live = menu().querySelector('[data-head-slot="playPause"]').textContent; r.errors = w.__errors; return r;`, (r) => {
  eq(r.back, false, '没跳转过不显示后退'); eq(r.after[0], 'head-back', '后退在词头左边');
  eq(r.tile, ['Pause', true, true], '宿主状态'); ok(r.tiles.includes('forward'), '前进进「⋯」');
  eq([r.settings, r.live], [false, 'Play'], '菜单开着时跟着更新'); eq(r.errors, [], '页面报错');
});

add('head-nav', {}, `
await ready(3); const focus = () => { const n = root().querySelector('.is-nav-focus') || (menu() && menu().querySelector('.is-nav-focus')); return n && slotOf(n); };
const nav = (c) => { const v = w.fushiPopupHeadNav(c); return [v, focus()]; };
const r = [nav('enter'), nav('left'), nav('right'), nav('right'), nav('right'), nav('right'), nav('activate')]; await sleep(300);
const inMenu = !!menu() && menu().contains(menu().querySelector('.is-nav-focus'));
const down = nav('down'); const closed = nav('back'); await sleep(200); const out = nav('down');
return { r, inMenu, down: down[0], closed, open: !!menu(), out };`, (r) => {
  eq(r.r.slice(0, 6).map((x) => x[1]), ['mine', 'mine', 'head-close', 'audio', 'favorite', 'head-more'], '第一行走完接工具行');
  eq([r.inMenu, r.down], [true, 'head'], '⋯ 打开后焦点进菜单');
  eq([r.closed, r.open], [['head', 'head-more'], false], '返回先关菜单');
  eq(r.out, ['content', null], '向下回正文');
});

// 吸住的词典名底色与词条头同宽，文字不因此挪位。
for (const [name, cols] of [['one', 1], ['three', 3]]) for (const cls of ['fushi-m3e', 'fushi-apple', 'eink']) {
  add('stuck-label-width-' + name + '-' + cls, { cls, width: cols > 1 ? 760 : 412, setup: "document.documentElement.style.setProperty('--dict-columns', '" + cols + "');" }, `
await ready(3); await scrollY(150); const head = box(active());
const labels = [...entries()[0].querySelectorAll('.dict-label.fushi-stuck')]; const b = labels.map(box);
return { n: labels.length, left: Math.min(...b.map((x) => x.l)) - head.l, right: head.r - Math.max(...b.map((x) => x.r)),
  shift: labels.map((l) => box(l.querySelector('.dict-name')).l - box(l.parentNode).l), over: scroller().scrollWidth - scroller().clientWidth, errors: w.__errors };`, (r) => {
    eq([r.n, r.left, r.right], [cols, 0, 0], '底色铺满整行');
    eq(r.shift, Array(cols).fill(0), '词典名仍与释义对齐');
    eq([r.over, r.errors], [0, []], '不撑出横向滚动');
  });
}

add('columns', { width: 760, setup: "document.documentElement.style.setProperty('--dict-columns', '3');" }, `
await ready(3); const g = [...entries()[0].querySelectorAll('.glossary-group')]; const body = g[0].parentNode;
const b = g.map(box); w.scrollTo(0, 150); await sleep(120);
return { lefts: new Set(b.map((x) => x.l)).size, gap: b[1].l - b[0].r, line: cs(body).backgroundImage.includes('linear-gradient'), cols: body.style.getPropertyValue('--fushi-cols'),
  first: g.map((x) => x.dataset.columnFirst !== undefined), stuck: g.map((x) => box(x.querySelector('.dict-label')).t), head: box(active()).b, errors: w.__errors };`, (r) => {
  eq([r.lefts, r.gap, r.line, r.cols], [3, 24, true, '3'], '三列与列间竖线');
  eq(r.first, [true, true, true], '每列第一本没有上边线');
  for (const t of r.stuck) ok(Math.abs(t - r.head) <= 1, `每列词典名吸在词条头下 ${r.stuck} / ${r.head}`);
  eq(r.errors, [], '页面报错');
});

// 缩字号 → 折两行 → 横滚（只剩折了没法读的拉丁词），每一步都先用尽前一步。
for (const [name, width, word] of [['short', 420, '暗'], ['shrinks', 312, '取り乱していた'], ['wraps', 312, '居ても立ってもいられない'], ['scrolls', 312, 'counterintuitiveness']]) {
  add('headword-fit-' + name, { width, word, chrome: { ...CHROME, back: true } }, `
await ready(3); const h = active(), sc = h.querySelector('.expression-scroll'), ex = sc.querySelector('.expression'); const size = () => parseFloat(cs(ex).fontSize);
const lines = () => Math.round(ex.getBoundingClientRect().height / parseFloat(cs(ex).lineHeight));
const r = { size: size(), lines: lines(), over: sc.scrollWidth - sc.clientWidth, clipped: sc.classList.contains('is-clipped'), h: box(h).h, inside: box(ex).t >= box(h).t && box(ex).b <= box(h).b };
let changes = 0; const mo = new MutationObserver((l) => { changes += l.length; }); mo.observe(sc, { attributes: true }); mo.observe(h, { attributes: true });
for (let i = 0; i < 6; i++) { w.__fushiEntryHeadDebug.layout(); await sleep(40); }
r.changes = changes; r.again = size(); mo.disconnect(); sc.scrollLeft = 9999; await sleep(120); r.end = sc.classList.contains('is-clipped');
await scrollY(150); r.stuck = [lines(), box(h).h]; r.errors = w.__errors; return r;`, (r) => {
    eq([r.again, r.changes, r.errors], [r.size, 0, []], '重排之后不来回跳');
    eq([r.h, r.inside, r.stuck], [48, true, [1, 48]], '第一行高度恒定、字不出框，吸住后一行');
    if (name === 'short') eq([r.size, r.lines, r.over, r.clipped], [26, 1, 0, false], '放得下就是原字号');
    if (name === 'shrinks') { ok(r.size < 26 && r.size >= 20, `缩了字号 ${r.size}`); ok(r.over <= 1, `缩完整个露出 ${r.over}`); eq([r.lines, r.clipped], [1, false], '还是一行'); }
    if (name === 'wraps') eq([r.size, r.lines, r.over, r.clipped], [20, 2, 0, false], '折两行，整个露出');
    if (name === 'scrolls') { eq([r.size, r.lines, r.clipped, r.end], [18, 1, true, false], '到下限后淡出，滚到头不淡'); ok(r.over > 0, '还能横滚'); }
  });
}
add('more-grows-short-popup', { entries: 1, dicts: 1, lines: 1, height: 520 }, `
await ready(1); const sized = () => w.__calls.filter((c) => c[0] === 'popupContentResized').map((c) => c[1][0]);
w.__fushiSetVisibleViewportHeight(150); await sleep(120); const rest = d.getElementById('entries-container').offsetHeight; w.__calls.length = 0;
const m = await openMore(); const asked = sized().pop() || 0; const cut = m.scrollHeight - m.clientHeight;
w.__fushiSetVisibleViewportHeight(asked); await sleep(200); const fits = m.scrollHeight - m.clientHeight; const bottom = box(m).b; const again = sized().length;
w.__fushiSetVisibleViewportHeight(asked); await sleep(200); const settled = sized().length === again;
moreOf(active()).click(); await sleep(300);
return { bottom, asked, cut, fits, settled, back: sized().pop() < asked, rest: d.getElementById('entries-container').offsetHeight === rest, errors: w.__errors };`, (r) => {
  // 装不下时菜单里有滚动条占宽、行会多折，那时的内容高不等于长高后要的高度：量长高以后的菜单底边。
  ok(r.cut > 0 && r.asked > 150 && r.bottom <= r.asked, `矮弹窗要求长高到放得下整个菜单 ${JSON.stringify(r)}`);
  eq([r.fits, r.settled, r.back, r.rest, r.errors], [0, true, true, true, []], '长高后放得下、不来回伸缩、关掉缩回');
});
add('more-adjust-groups', {}, `
await ready(3); await openMore(); const m = menu(); const rows = [...m.querySelectorAll('.fushi-more-adjust .context-row')].map(box);
return { same: rows[0].t === rows[1].t, gap: rows[1].l - rows[0].r, inner: m.scrollWidth - m.clientWidth };`, (r) => {
  eq([r.same, r.inner], [true, 0], '前后两组同一行、不撑宽'); ok(r.gap >= 12, `两组之间要拉开 ${r.gap}`);
});

// 弹窗宽度一档一档变：日文词头缩字号或折行，任何一档都整个露出、不淡出也不横滚。
for (const cls of ['fushi-m3e', 'fushi-m3e fushi-touch']) add('headword-fit-sweep' + (cls.includes('touch') ? '-touch' : ''), { cls, width: 460, word: '取り乱してしまった' }, `
await ready(3); const sc = active().querySelector('.expression-scroll'); const out = [];
for (let width = 240; width <= 440; width += 4) {
  d.documentElement.style.width = width + 'px'; await sleep(50); w.__fushiEntryHeadDebug.layout(); await sleep(30);
  out.push({ width, size: parseFloat(cs(sc.querySelector('.expression')).fontSize), over: sc.scrollWidth - sc.clientWidth, clipped: sc.classList.contains('is-clipped'), wrapped: active().classList.contains('is-wrapped') });
}
return { out, errors: w.__errors };`, (r) => {
  const shrunk = r.out.filter((x) => x.size > 20 && x.size < 26);
  ok(shrunk.length >= 5 && r.out.some((x) => x.wrapped) && r.out.some((x) => x.size === 26), `要扫过原字号、缩字号、折行三档 ${JSON.stringify(r.out)}`);
  eq(r.out.filter((x) => x.over > 1 || x.clipped), [], '词头整个露出');
  eq(r.errors, [], '页面报错');
});

// 上下文计数只显示宿主的草稿：制卡没成（失败 / 取消）草稿还在，计数就还在；宿主推什么就显示什么。
add('sentence-context-follows-host', { height: 640, setup: 'window.audioSources = [];' }, `
await ready(3); w.__replies.mineEntry = { ankiConnect: false, message: 'Anki offline' };
const counts = () => ['prev', 'next'].map((dir) => menu().querySelector('.context-count[data-dir="' + dir + '"]').textContent);
await openMore();
for (const dir of ['prev', 'prev', 'next']) { menu().querySelector('.context-stepper-btn.plus[data-dir="' + dir + '"]').click(); await sleep(60); }
const r = { added: counts() }; menu().dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true })); await sleep(260);
active().querySelector('.mine-button').click(); await until(() => w.__calls.some((c) => c[0] === 'mineEntry'), 'mine'); await sleep(200);
await openMore(); r.failed = counts(); r.clear = !menu().querySelector('.clear-draft-button').hidden; r.draft = w.__draft;
menu().dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true })); await sleep(260);
w.renderPopup(); await sleep(100); await ready(3);
await openMore(); r.repushed = counts(); w.__pushDraft({ prev: 1, next: 0 }); r.pushed = counts();
menu().querySelector('.clear-draft-button').click(); await sleep(60); r.cleared = counts(); r.errors = w.__errors; return r;`, (r) => {
  eq(r.added, ['2', '1'], '加句');
  eq([r.failed, r.clear, r.draft], [['2', '1'], true, { prev: 2, next: 1 }], '制卡失败不丢上下文，计数与宿主草稿一致');
  eq(r.repushed, ['2', '1'], '重画词条不改计数');
  eq([r.pushed, r.cleared], [['1', '0'], ['0', '0']], '菜单开着时跟着宿主走');
  eq(r.errors, [], '页面报错');
});

// 词条头第二行里点开 / 收起的东西（词频平均值 → 各本、音调来源名单）会改这一行要的宽：装得下才留在
// 第一行，装不下就换到第二行折行，收起来再并回去；哪一步都不许伸到按钮底下。
const META_MANY = `
w.lookupEntries.forEach((e) => {
  e.frequencies = Array.from({ length: 12 }, (_, i) => ({ dictionary: '頻度辞書' + i, frequencies: [{ value: 1200 + i, displayValue: String(1200 + i) }] }));
  e.pitches = ['NHK日本語発音アクセント新辞典', '大辞泉アクセント', '三省堂国語辞典アクセント', '新明解アクセント辞典', '日本国語大辞典アクセント'].map((dictionary) => ({ dictionary, pitchPositions: [0] }));
});
w.harmonicFrequency = true; w.renderPopup(); await sleep(100); await until(() => w._renderInProgress === false, 'rerender'); await sleep(300);
const snap = () => {
  const h = active(), metas = [...h.parentNode.querySelectorAll('.entry-header-meta')], meta = metas[0], pill = h.parentNode.querySelector('.entry-header-meta .pitch-dict-count');
  const inline = meta.parentNode === h, limit = inline ? box(h.querySelector('.header-buttons')).l : w.innerWidth;
  const shown = metas.flatMap((m) => [...m.querySelectorAll('.frequency-group, .pitch-entries, .pitch-dict-label')]).filter((n) => n.getBoundingClientRect().width > 0);
  return { inline, close: box(h.querySelector('.head-close')).r <= w.innerWidth, over: shown.filter((n) => box(n).r > limit || box(n).l < 0).length,
    pill: seen(pill) && d.elementFromPoint((box(pill).l + box(pill).r) / 2, (box(pill).t + box(pill).b) / 2) === pill, groups: h.parentNode.querySelectorAll('.entry-header-meta .frequency-group').length };
};
`;
// 词频是色块，颜色跟主题走；墨水屏是黑白框。
// 固定字距不随字号缩：按比例算出的字号还宽出几像素，要按实际排出来的宽再收。
for (const [word, width] of [['見出し語の長', 300], ['見出し語の長い', 340], ['見出し語の長い例', 380]]) add(`fit-uneven-${width}`, { word, width,
  setup: "document.head.insertAdjacentHTML('beforeend', '<style>.entry-header .expression{letter-spacing:5px!important}</style>');" }, `
await ready(3); await sleep(200);
const e = active().querySelector('.expression-scroll'); const before = parseFloat(cs(e.querySelector('.expression')).fontSize);
w.dispatchEvent(new Event('resize')); __fushiLayoutEntryHeads(heads()); await sleep(100);
return { over: e.scrollWidth - e.clientWidth, fit: active().__fushiHead.fit, wrapped: active().classList.contains('is-wrapped'),
  steady: parseFloat(cs(e.querySelector('.expression')).fontSize) === before, errors: w.__errors };`, (r) => {
  ok(r.wrapped || r.over <= 0, `没裁掉 ${JSON.stringify(r)}`); eq([r.steady, r.errors], [true, []], '再排一次不变');
});
for (const cls of ['fushi-m3e', 'fushi-apple', 'fushi-m3e eink']) add('frequency-chip-' + cls.split(' ').pop(), { cls, width: 420 }, `
await ready(3); ${META_MANY}
const rootStyle = d.documentElement.style; const chip = () => cs(active().parentNode.querySelector('.harmonic-frequency'));
const at = (bg, accent) => { rootStyle.setProperty('--md-tertiary-container', bg); rootStyle.setProperty('--fa-accent', accent); return chip().backgroundColor; };
const a = at('rgb(250, 216, 253)', 'rgb(0, 122, 255)'), b = at('rgb(200, 236, 210)', 'rgb(20, 160, 60)'); return { a, b, border: parseFloat(chip().borderTopWidth), errors: w.__errors };`, (r) => {
  if (cls.includes('eink')) eq([r.a, r.b, r.border], ['rgba(0, 0, 0, 0)', 'rgba(0, 0, 0, 0)', 1], '黑白框');
  else ok(r.a !== r.b && r.a !== 'rgba(0, 0, 0, 0)', `底色跟着主题变 ${JSON.stringify(r)}`);
  eq(r.errors, [], '页面报错');
});
for (const [what, open, close] of [
  ['freq', '.harmonic-frequency', '.frequency-section .tag-row:not([style*="none"])'],
  ['pitch', '.pitch-dict-count', '.pitch-dict-count'],
]) for (const width of [1100, 420]) add(`meta-toggle-${what}-${width}`, { width, height: 700 }, `
await ready(3); ${META_MANY}
const click = async (sel) => { active().parentNode.querySelector('.entry-header-meta ' + sel).click(); await sleep(250); return snap(); };
return { rest: snap(), open: await click('${open}'), closed: await click('${close}'), errors: w.__errors };`, (r) => {
  const wide = width > 900;
  eq([r.rest.inline, r.rest.over, r.rest.pill], [wide, 0, true], '静息');
  eq([r.open.inline, r.open.close, r.open.over, r.open.pill], [false, true, 0, true], '展开后整份露出');
  eq(r.closed, r.rest, '收起后回到原样');
  eq(r.errors, [], '页面报错');
});

const driver = await launchChromeDriver({ budgetMs: 170000 });
let failed = 0;
const evalCase = async (opts, body) => {
  await driver.send('Emulation.setDeviceMetricsOverride',
    { width: opts.width || 420, height: opts.height || 520, deviceScaleFactor: 1, mobile: false });
  return driver.evalOnPage(page(opts), run(body));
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
} finally {
  driver.close();
}
if (failed) process.exit(1);
console.log(`PASS popup entry head (${cases.length} scenarios)`);
