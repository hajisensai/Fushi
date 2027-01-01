// 查词弹窗第二批的真 Chrome 行为：弹窗内整页的「弹窗设置」面板（tools/popup/src/87-settings-panel.js）、
// 长按 / 右键「＋」的菜单（85-mine-menu.js）、放不下的按钮换第二排（80-entry-head.js）。加载生产
// popup.js / popup.css（扩展场景用生成的 content.css，挂在带 zoom 的 shadow 宿主里），宿主端由页面里的
// 假宿主扮演：按请求回面板、写入后像真宿主那样重画弹窗。
//
// 运行：node fushi/test/dictionary/popup_settings_panel_harness.mjs（cwd = fushi/）
// 设 FUSHI_PANEL_SHOTS=<目录> 时另存三套外观 × 四页、扩展整页、长按「＋」与第二排的截图。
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

const DARK = '--background-color:#17191d;--text-color:#e6e6ea;--md-primary:#a8c7ff;--md-on-primary:#0b305f;--md-surface-container-high:#2a2d33;--md-surface-container:#22252a;--md-outline-variant:#44474e;--primary-color:#a8c7ff';
const LIGHT = '--background-color:#fbfaff;--text-color:#1b1b21;--md-primary:#3a5f9e;--md-on-primary:#fff;--md-surface-container-high:#e8e7ee;--md-surface-container:#efedf4;--md-outline-variant:#c5c6d0;--primary-color:#3a5f9e';
const EINK = '--background-color:#fff;--text-color:#000;--md-primary:#000;--md-on-primary:#fff;--md-outline-variant:#000;--primary-color:#000';

// 页面里的假宿主：一份设置、一份面板 JSON，形状与 lookup_popup_settings_service.dart 相同，文案照抄
// 设置行的真标题（真宿主直接用设置行的，面板自己不起名字）。
const HOST = `
window.__host = { columns: 3, open: 'bar', left: false, pos: 50, width: 480, height: 420, avg: true, font: 16,
  order: ['audio', 'mine', 'favorite', 'scheme:a', 'openAnki', 'copySentence', 'find', 'advanced', 'srs'],
  tier: { audio: 'pinned', mine: 'pinned', favorite: 'pinned', 'scheme:a': 'more', openAnki: 'more', copySentence: 'more', find: 'more', advanced: 'more', srs: 'hidden' } };
const NAMES = { audio: '单词音频', mine: '制卡', favorite: '收藏', 'scheme:a': '+看动画', openAnki: '在 Anki 中打开', copySentence: '复制当前句', find: '在释义里搜索', advanced: '高级制卡', srs: '复习状态' };
const TIERS = { pinned: '常驻', more: '更多', hidden: '隐藏' };
const slider = (id, title, value, min, max, step, unit, hint) => ({ id, title, hint, type: 'slider', value, min, max, step,
  labels: Array.from({ length: Math.round((max - min) / step) + 1 }, (_, i) => Math.round((min + i * step) * 100) / 100 + unit) });
window.__panel = (screen) => {
  const h = window.__host;
  const preview = window.__preview(screen, h.width, h.height);
  return { title: '弹窗设置', all: '全部查词设置', size: { widthId: 'lookup.popup_max_width', heightId: 'lookup.popup_max_height' }, preview,
    pages: [
      { id: 'buttons', label: '按钮', zones: Object.keys(TIERS).map((tier) => ({ tier, label: TIERS[tier],
        buttons: h.order.filter((s) => h.tier[s] === tier).map((slot) => ({ slot, label: NAMES[slot],
          tiers: slot === 'audio' || slot === 'mine' ? ['pinned'] : Object.keys(TIERS) })) })),
        items: [{ id: 'wrap', title: '常驻按钮放不下时', type: 'choice', value: 'more', options: [{ value: 'more', label: '进「更多」' }, { value: 'wrap', label: '换第二排' }] }] },
      { id: 'jump', label: '跳转', items: [
        { id: 'nav', title: '跳转按钮', type: 'choice', value: h.open, options: [{ value: 'bar', label: '竖条' }, { value: 'tabs', label: '词典书签' }, { value: 'off', label: '不要' }] },
        ...(h.open === 'off' ? [] : [{ id: 'side', title: '跳转按钮放在', type: 'choice', value: h.left ? 'left' : 'right', options: [{ value: 'left', label: '左边' }, { value: 'right', label: '右边' }] },
          slider('lookup.popup_nav_position', '跳转按钮的上下位置', h.pos, 0, 100, 5, '%', '0% 在最上面，100% 在最下面；也可以在弹窗里按住按钮上下拖'),
          { id: 'g1', title: '上、下一本词典', type: 'switch', value: true }])] },
      { id: 'layout', label: '排版', items: [slider('lookup.popup_dictionary_columns', '词典最多列数', h.columns, 1, 4, 1, ''),
        { id: 'font', title: '词典字号', type: 'stepper', value: h.font, min: 0, suffix: '像素' },
        { id: 'avg', title: '词频聚合', type: 'switch', value: h.avg, hint: '多本词频词典合成一个数' }] },
      { id: 'size', label: '大小', items: [slider('lookup.popup_max_width', '查词窗口最大宽度', h.width, 250, 2000, 10, ' px'),
        slider('lookup.popup_max_height', '查词窗口最大高度', h.height, 200, 1600, 10, ' px')] }] };
};
window.__preview = (screen, w, h) => {
  const width = Math.min(w, screen.width - 12); const height = Math.min(h, screen.height * 0.5);
  return { screen, maxWidth: w, maxHeight: h, word: { left: screen.width * 0.28, top: screen.height * 0.36, width: 52, height: 26 },
    popup: { left: screen.width * 0.28, top: screen.height * 0.36 + 32, width: Math.min(width, screen.width * 0.7), height },
    caption: '这块屏幕上实际 ' + Math.round(width) + ' × ' + Math.round(height) };
};
window.__applyHost = () => {
  const h = window.__host;
  document.documentElement.style.setProperty('--dict-columns', String(h.columns));
  window.popupNavButtons = h.open !== 'off'; window.popupNavTabs = h.open === 'tabs';
  window.popupNavLeft = h.left; window.popupNavPosition = h.pos;
  window.__fushiHeaderButtons = { order: h.order, hidden: h.order.filter((s) => h.tier[s] === 'hidden'),
    pinned: h.order.filter((s) => h.tier[s] === 'pinned'), schemes: h.order.includes('scheme:a') ? { 'scheme:a': { label: '看动画', overrides: { deck: 'A' } } } : {} };
};
window.__settings = (r) => {
  const h = window.__host;
  if (r.op === 'read') return window.__panel(r.screen);
  // 只回 / 只换拖过的那一维，夹到设置行的上下限。
  const fit = (v, min, max) => Math.min(max, Math.max(min, Math.round(v)));
  if (r.op === 'preview') return { preview: window.__preview(r.screen,
    r.width === undefined ? h.width : fit(r.width, 250, 2000), r.height === undefined ? h.height : fit(r.height, 200, 1600)) };
  if (r.op === 'all') return {};
  const v = r.value;
  if (r.id === 'card_creation.popup_buttons.list') {
    h.order = h.order.filter((s) => s !== v.slot); h.tier[v.slot] = v.tier;
    const peers = h.order.filter((s) => h.tier[s] === v.tier);
    h.order.splice(v.before ? h.order.indexOf(v.before) : peers.length ? h.order.indexOf(peers[peers.length - 1]) + 1 : h.order.length, 0, v.slot);
  } else if (r.id === 'nav') h.open = v; else if (r.id === 'side') h.left = v === 'left';
  else if (r.id === 'lookup.popup_dictionary_columns') h.columns = v; else if (r.id === 'avg') h.avg = v;
  else if (r.id === 'font') h.font = v;
  else if (r.id === 'lookup.popup_max_width') h.width = v; else if (r.id === 'lookup.popup_max_height') h.height = v;
  else if (r.id === 'lookup.popup_nav_position') h.pos = v; else return null;
  window.__applyHost();
  window.fushiSettingsChanged(!window.__layoutOnly);
  return window.__panel(r.screen);
};`;

function page({ host = 'doc', width = 420, height = 520, zoom = 1, cls = 'fushi-m3e', theme = 'light', entries = 3,
  dicts = 3, lines = 14, kind = 'embed', setup = '', tallPage = false }) {
  const data = Array.from({ length: entries }, (_, i) => ({
    expression: `見出し${i}`, reading: `みだし${i}`, matched: `見出し${i}`,
    deinflectionTrace: [], frequencies: [], pitches: [], rules: '',
    glossaries: Array.from({ length: dicts }, (_, d) => ({
      dictionary: `辞書${d}`, definitionTags: '', termTags: '',
      content: JSON.stringify([Array.from({ length: lines }, (_, k) => `釈義${i}-${d}-${k}`).join('\n')]),
    })),
  }));
  const dir = host === 'doc' ? popupDir : extDir;
  const css = read(path.join(dir, host === 'doc' ? 'popup.css' : 'content.css'));
  const vars = cls.includes('eink') ? EINK : theme === 'dark' ? DARK : LIGHT;
  return `<!doctype html><html class="${host === 'doc' ? cls : ''}" data-theme="${theme}"><head><meta charset="utf-8">${HARNESS_FONT_STYLE}
${host === 'doc' ? `<style>${css}
:root,html[data-theme]{${vars}}</style>` : ''}</head><body>
${host === 'doc' ? '<div id="entries-container"></div>' : '<div id="fushi-popup-host"></div>'}${tallPage ? '<div style="height:4000px"></div>' : ''}
<script>
window.__errors = [];
window.addEventListener('error', (e) => window.__errors.push(String(e.message)));
window.addEventListener('unhandledrejection', (e) => window.__errors.push(String(e.reason)));
window.__calls = [];
${HOST}
window.__replies = { duplicateCheck: false, favoriteCheck: false,
  mineEntry: { status: 'success' }, miningDecks: { decks: ['动画', '小说', '默认'], current: '小说' } };
window.flutter_inappwebview = { callHandler(name, ...args) {
  window.__calls.push([name, args]);
  if (name === 'popupSettings') return new Promise((resolve) => {
    if (!window.__hostDelay) { resolve(window.__settings(args[0])); return; }
    setTimeout(() => resolve(window.__settings(args[0])), window.__hostDelay);
  });
  return Promise.resolve(name in window.__replies ? window.__replies[name] : null);
} };
window.collapseDictionaries = false;
window.audioSources = ['x'];
window.advancedMiningEnabled = true;
window.__fushiCopySentenceHost = true;
window.__fushiPopupSettingsHost = ${JSON.stringify(kind)};
${setup}
window.__applyHost();
${host === 'doc' ? `document.documentElement.style.zoom = '${zoom}';` : `
const host = document.getElementById('fushi-popup-host');
host.style.cssText = 'position:fixed;left:0;top:0;width:${width / zoom}px;height:${height / zoom}px;overflow-y:auto;zoom:${zoom};background:#fff';
const shadow = host.attachShadow({ mode: 'open' });
shadow.innerHTML = '<style>' + ${esc(JSON.stringify(css))} + '#entries-container{position:static!important;width:100%!important;max-width:none!important;height:auto!important;max-height:none!important;overflow:visible!important;zoom:1!important}</style><div id="entries-container" class="${cls}" data-theme="${theme}" style="${vars}"></div>';
window.__fushiRoot = shadow;`}
</script>
<script>${esc(read(path.join(dir, 'dict-media.js')))}</script>
<script>${esc(read(path.join(host === 'doc' ? popupDir : extDir, 'selection.js')))}</script>
<script>${esc(read(path.join(dir, 'popup.js')))}</script>
<script>
window.lookupEntries = ${esc(JSON.stringify(data))};
${HARNESS_FONT_READY}.then(() => window.renderPopup());
</script></body></html>`;
}

const TOOLS = `${HARNESS_POPUP_SETTLED}
const w = window; const d = document;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (fn, what) => {
  for (let i = 0; i < 300; i++) { const v = fn(); if (v) return v; await sleep(20); }
  throw new Error('timeout: ' + what);
};
const root = () => w.__fushiRoot || d;
const scroller = () => w.__fushiRoot ? w.__fushiRoot.host : d.scrollingElement;
const container = () => root().querySelector('#entries-container');
const entries = () => [...root().querySelectorAll('.entry')];
const ready = async (n) => { await popupSettled(root, n); await sleep(250); };
const panel = () => root().querySelector('.fushi-settings');
const top = (sel) => (d.getElementById('fushi-audio-menu-host') || { shadowRoot: null }).shadowRoot?.querySelector(sel) || root().querySelector(sel);
const openPanel = async () => {
  entries()[0].querySelector('.head-more').click(); await until(() => top('.fushi-more-settings'), 'more'); await sleep(40);
  top('.fushi-more-settings').click(); await until(panel, 'panel'); await sleep(60);
};
const tab = async (i) => { panel().querySelectorAll('[role=tab]')[i].click(); await sleep(60); };
const row = (id) => panel().querySelector('[data-setting-id="' + id + '"]');
const writes = () => w.__calls.filter((c) => c[0] === 'popupSettings' && c[1][0].op === 'write').map((c) => [c[1][0].id, c[1][0].value]);
const chip = (slot) => panel().querySelector('.fushi-settings-chip[data-slot="' + slot + '"]');
const zone = (tier) => [...panel().querySelectorAll('.fushi-settings-zone[data-tier=' + tier + '] .fushi-settings-chip')].map((c) => c.dataset.slot);
const mid = (e) => { const r = e.getBoundingClientRect(); return [(r.left + r.right) / 2, (r.top + r.bottom) / 2]; };
const drag = async (node, to) => {
  const [x, y] = mid(node);
  const send = (t, type, cx, cy) => t.dispatchEvent(new PointerEvent(type, { pointerId: 3, button: 0, clientX: cx, clientY: cy, screenX: cx, screenY: cy, bubbles: true, composed: true, cancelable: true }));
  send(node, 'pointerdown', x, y); send(w, 'pointermove', (x + to[0]) / 2, (y + to[1]) / 2); send(w, 'pointermove', to[0], to[1]); await sleep(40);
  send(w, 'pointerup', to[0], to[1]); await sleep(120);
};
// 拖圆点：每步之间宿主要回一次，等它们都落定。
const drag2 = async (node, to) => { await drag(node, to); await sleep(80); };
const key = (node, k) => { node.focus(); node.dispatchEvent(new KeyboardEvent('keydown', { key: k, bubbles: true, composed: true, cancelable: true })); return sleep(100); };
`;
const run = (body) => `(async () => { ${TOOLS} ${body} })()`;

const cases = [];
const add = (name, opts, body, check) => cases.push({ name, opts, body, check });
const eq = (a, b, msg) => {
  const [x, y] = [JSON.stringify(a), JSON.stringify(b)];
  if (x !== y) throw new Error(`${msg}: got ${x}, want ${y}`);
};
const ok = (v, msg) => { if (!v) throw new Error(msg); };

// 打开 → 改列数与把手 → 弹窗跟着变 → 关掉回到原处。
for (const [name, opts] of [['doc', {}], ['doc-zoom', { zoom: 1.25, width: 520 }], ['shadow', { host: 'shadow', zoom: 1.25, width: 520 }]]) {
  add(`journey-${name}`, opts, `
await ready(3); scroller().scrollTop = 260; await sleep(80); const at = scroller().scrollTop;
await openPanel();
const r = { tabs: panel().querySelectorAll('[role=tab]').length, hidden: getComputedStyle(entries()[0]).display, nav: !!root().querySelector('.fushi-nav'),
  wide: Math.abs(panel().offsetWidth - container().offsetWidth) <= 1, top: scroller().scrollTop, inner: panel().scrollWidth - panel().clientWidth, modal: w.__fushiPopupModalDepth };
await tab(2); const range = row('lookup.popup_dictionary_columns').querySelector('input');
range.value = '1'; range.dispatchEvent(new Event('input')); range.dispatchEvent(new Event('change')); await sleep(150);
r.readout = row('lookup.popup_dictionary_columns').querySelector('.fushi-settings-value').textContent;
await tab(1); row('side').querySelectorAll('button')[0].click(); await sleep(150);
await tab(3); r.mini = panel().querySelectorAll('.fushi-settings-mini-body > span').length;
r.miniLeft = panel().querySelector('.fushi-settings-mini-nav').classList.contains('is-left');
r.writes = writes(); r.stillOpen = !!panel();
panel().querySelector('.fushi-settings-head button').click(); await sleep(400);
r.closed = !panel() && !container().classList.contains('fushi-settings-open'); r.back = Math.abs(scroller().scrollTop - at) <= 1; r.modalAfter = w.__fushiPopupModalDepth;
r.columns = getComputedStyle(d.documentElement).getPropertyValue('--dict-columns'); r.left = root().querySelector('.fushi-nav').classList.contains('is-left');
r.words = entries().length; r.outside = w.__calls.filter((c) => c[0] === 'tapOutside').length; r.errors = w.__errors; return r;`, (r) => {
    eq([r.tabs, r.hidden, r.nav, r.wide, r.top, r.inner, r.modal], [4, 'none', false, true, 0, 0, 1], '整页盖住词条');
    eq([r.readout, r.mini, r.miniLeft, r.stillOpen], ['1', 1, true, true], '缩小图跟着设置走、面板还开着');
    eq(r.writes, [['lookup.popup_dictionary_columns', 1], ['side', 'left']], '写了哪两项');
    eq([r.closed, r.back, r.modalAfter, r.words, r.outside], [true, true, 0, 3, 0], '关掉回到原来的词与滚动位置');
    eq([r.columns.trim(), r.left], ['1', true], '弹窗跟着变'); eq(r.errors, [], '页面报错');
  });
}

add('no-host-support', { kind: null }, `
await ready(3); entries()[0].querySelector('.head-more').click(); await sleep(200);
return { entry: !!top('.fushi-more-settings') };`,
(r) => eq(r, { entry: false }, '改不了设置的宿主不给入口'));

add('all-settings', {}, `
await ready(3); await openPanel(); panel().querySelector('.fushi-more-settings').click(); await sleep(60);
return w.__calls.filter((c) => c[0] === 'popupSettings').map((c) => c[1][0].op);`, (r) => eq(r, ['read', 'all'], '通往全部设置'));

add('short-popup-grows', { entries: 1, dicts: 1, lines: 1 }, `
await ready(1); w.__fushiSetVisibleViewportHeight(150); await sleep(120); w.__calls.length = 0;
const sized = () => w.__calls.filter((c) => c[0] === 'popupRendered').map((c) => c[1][0]);
await openPanel(); await sleep(120); const need = panel().offsetHeight; const asked = Math.max(...sized());
chip('find').click(); await sleep(260); d.body.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); await sleep(300);
const kept = container().offsetHeight >= panel().offsetHeight;
panel().querySelector('.fushi-settings-head button').click(); await sleep(300);
return { need, asked, kept, rest: container().style.minHeight };`, (r) => {
  ok(r.asked >= r.need, `要求长高 ${JSON.stringify(r)}`); eq([r.kept, r.rest], [true, ''], '菜单关了面板不缩、面板关了缩回');
});

add('zones-drag', { height: 760 }, `
await ready(3); await openPanel(); const r = { before: [zone('pinned'), zone('more'), zone('hidden')] };
let leaked = 0; w.addEventListener('pointerdown', () => { leaked++; });
await drag(chip('copySentence'), mid(chip('favorite')).map((v, i) => i ? v : v - 20)); r.pinned = zone('pinned');
await drag(chip('find'), mid(panel().querySelector('.fushi-settings-zone[data-tier=hidden]'))); r.hidden = zone('hidden');
await drag(chip('mine'), mid(panel().querySelector('.fushi-settings-zone[data-tier=hidden]'))); r.fixed = zone('pinned').includes('mine');
r.menu = !!w.__fushiTocDebug.menu(); r.leaked = leaked;
r.head = [...entries()[0].querySelectorAll('.entry-header [data-head-slot]')].map((n) => n.dataset.headSlot); r.errors = w.__errors; return r;`, (r) => {
  eq(r.before, [['audio', 'mine', 'favorite'], ['scheme:a', 'openAnki', 'copySentence', 'find', 'advanced'], ['srs']], '三区');
  eq(r.pinned, ['audio', 'mine', 'copySentence', 'favorite'], '拖进常驻、排在收藏前'); ok(r.hidden.includes('find'), `拖进隐藏 ${r.hidden}`);
  eq([r.fixed, r.menu, r.leaked], [true, false, 0], '固定的拖不走、拖完不弹菜单、不触发下拉关窗'); eq(r.errors, [], '页面报错');
});

add('zones-keyboard-and-menu', { height: 760 }, `
await ready(3); await openPanel(); const r = {};
await key(chip('openAnki'), 'ArrowLeft'); r.left = zone('more'); await key(chip('openAnki'), 'ArrowRight'); r.right = zone('more');
await key(chip('openAnki'), 'ArrowUp'); r.up = zone('pinned'); r.focus = d.activeElement.dataset.slot;
chip('openAnki').click(); await sleep(200); const rows = [...w.__fushiTocDebug.menu().menu.querySelectorAll('.fushi-toc-row')]; r.rows = rows.map((n) => n.textContent.trim());
rows[2].click(); await sleep(150); r.hidden = zone('hidden'); return r;`, (r) => {
  eq(r.left.slice(0, 2), ['openAnki', 'scheme:a'], '左移'); eq(r.right.slice(0, 2), ['scheme:a', 'openAnki'], '右移');
  eq([r.up.at(-1), r.focus], ['openAnki', 'openAnki'], '上换到常驻，焦点还在它身上');
  eq(r.rows, ['常驻', '更多', '隐藏'], '点一下选档'); ok(r.hidden.includes('openAnki'), '选了隐藏');
});

add('preview-only-on-size-page', { height: 760 }, `
await ready(3); await openPanel(); const r = []; for (const i of [0, 1, 2, 3]) { await tab(i); r.push(!!panel().querySelector('.fushi-settings-preview')); } return r;`,
  (r) => eq(r, [false, false, false, true], '缩小图只在「大小」页'));

add('resize-by-preview', { height: 760 }, `
await ready(3); await openPanel(); await tab(3); const g = panel().querySelector('.fushi-settings-grip'); const [x, y] = mid(g);
const live = panel().querySelector('.fushi-settings-preview .fushi-settings-hint').textContent;
const p = drag(g, [x - 30, y - 10]); await sleep(30); await p;
return { live, now: panel().querySelector('.fushi-settings-preview .fushi-settings-hint').textContent, writes: writes().map((c) => c[0]),
  smaller: w.__host.width < 480 && w.__host.height <= 420 };`, (r) => {
  eq(r.writes, ['lookup.popup_max_width', 'lookup.popup_max_height'], '松手写宽高'); ok(r.smaller && r.live !== r.now, JSON.stringify(r));
});

// 只上下拖：宽度不写（上限可能比屏幕还大，不能顺手改成此刻画出来的宽）；拖过头停在设置行的上下限。
add('resize-one-axis-and-limits', { height: 760 }, `
await ready(3); await openPanel(); await tab(3); const grip = () => panel().querySelector('.fushi-settings-grip'); const r = {};
let [x, y] = mid(grip()); await drag2(grip(), [x + 2, y - 30]); r.vertical = writes(); w.__calls.length = 0; r.width = w.__host.width;
[x, y] = mid(grip()); await drag2(grip(), [x + 9000, y + 9000]); r.big = writes(); w.__calls.length = 0;
[x, y] = mid(grip()); await drag2(grip(), [x - 9000, y - 9000]); r.small = writes(); w.__calls.length = 0;
[x, y] = mid(grip()); await drag2(grip(), [x + 2, y + 2]); r.none = writes(); r.errors = w.__errors; return r;`, (r) => {
  eq([r.vertical.length, r.vertical[0][0], r.width], [1, 'lookup.popup_max_height', 480], '只写高'); ok(r.vertical[0][1] < 420, `变矮 ${r.vertical}`);
  eq(r.big, [['lookup.popup_max_width', 2000], ['lookup.popup_max_height', 1600]], '拖过头停在上限');
  eq(r.small, [['lookup.popup_max_width', 250], ['lookup.popup_max_height', 200]], '拖过头停在下限');
  eq([r.none, r.errors], [[], []], '没拖动不写');
});

// 宿主回得慢：连点每一下都从新值算起；回包到了也不换掉手底下正拖着的滑杆。
add('slow-host-steps-and-slider', { height: 760, setup: 'window.__hostDelay = 120;' }, `
await ready(3); await openPanel(); await tab(2); const r = {}; const more = row('font').querySelectorAll('button')[1];
for (let i = 0; i < 4; i++) more.click(); r.shown = row('font').querySelector('.fushi-settings-value').textContent; r.same = more.isConnected;
await until(() => w.__host.font === 20, 'four steps'); await sleep(200); r.after = row('font').querySelector('.fushi-settings-value').textContent;
await tab(3); const width = row('lookup.popup_max_width').querySelector('input'); const height = row('lookup.popup_max_height').querySelector('input');
width.value = '600'; width.dispatchEvent(new Event('input')); width.dispatchEvent(new Event('change'));
height.dispatchEvent(new PointerEvent('pointerdown', { pointerId: 5, bubbles: true, composed: true })); height.value = '700'; height.dispatchEvent(new Event('input'));
await until(() => w.__host.width === 600, 'width written'); await sleep(200); r.held = height.isConnected && height.value === '700';
w.dispatchEvent(new PointerEvent('pointerup', { pointerId: 5 })); height.dispatchEvent(new Event('change'));
await until(() => w.__host.height === 700, 'height written'); await sleep(200);
r.end = [row('lookup.popup_max_width'), row('lookup.popup_max_height')].map((n) => n.querySelector('.fushi-settings-value').textContent); r.errors = w.__errors; return r;`, (r) => {
  eq([r.shown, r.same, r.after], ['20 像素', true, '20 像素'], '连点四下加四'); eq(r.held, true, '拖着的滑杆没被换掉');
  eq([r.end, r.errors], [['600 px', '700 px'], []], '两条都写到了');
});

add('slider-pointer-cancel', { height: 760 }, `
await ready(3); await openPanel(); await tab(3);
const slider = () => row('lookup.popup_max_height').querySelector('input');
const h = slider();
h.dispatchEvent(new PointerEvent('pointerdown', { pointerId: 5, bubbles: true, composed: true }));
h.value = '700'; h.dispatchEvent(new Event('input'));
w.dispatchEvent(new PointerEvent('pointercancel', { pointerId: 6 }));
const other = h.value;
w.dispatchEvent(new PointerEvent('pointercancel', { pointerId: 5 }));
const cancelled = h.value;
w.fushiSettingsChanged(false);
return [other, cancelled, slider() !== h, writes(), w.__errors];`, (r) =>
  eq(r, ['700', '420', true, [], []], '只响应本次手势的取消，复原数值并允许宿主刷新'));

// 拖把手 / 拖圆点写的是任意整数，滑杆按 step 吸附着画。按一下没拖：值没变、浏览器不发 change，
// 手松开面板就得照常按宿主回包重画。
add('slider-off-step-press', { height: 760, setup: 'window.__host.pos = 37;' }, `
await ready(3); await openPanel(); await tab(1); const range = row('lookup.popup_nav_position').querySelector('input'); const shown = range.value;
range.dispatchEvent(new PointerEvent('pointerdown', { pointerId: 5, bubbles: true, composed: true }));
w.dispatchEvent(new PointerEvent('pointerup', { pointerId: 5 }));
row('nav').querySelectorAll('button')[2].click(); await sleep(150);
return { shown, side: !!row('side'), position: !!row('lookup.popup_nav_position'), writes: writes(), pos: w.__host.pos, errors: w.__errors };`, (r) =>
  eq(r, { shown: '35', side: false, position: false, writes: [['nav', 'off']], pos: 37, errors: [] }, '按一下不锁住面板，也不改原值'));

add('refused-write-snaps-back', {}, `
await ready(3); await openPanel(); await tab(2); w.__settings = ((real) => (q) => q.op === 'write' ? null : real(q))(w.__settings);
const b = row('avg').querySelector('[role=switch]'); b.click(); await sleep(150);
return { value: row('avg').querySelector('[role=switch]').getAttribute('aria-checked'), open: !!panel() };`,
(r) => eq(r, { value: 'true', open: true }, '写不进去回到真正的值'));

// 改设置之后还是同一次查词：手动开合、长按选中的词典、加减句、滚动位置都在。
for (const [name, opts] of [['doc', {}], ['shadow', { host: 'shadow', zoom: 1.25, width: 520, tallPage: true }]]) {
  add(`keeps-lookup-state-${name}`, opts, `
await ready(3); const groups = () => [...root().querySelectorAll('.glossary-group')]; const r = {};
groups()[1].open = false; await sleep(60);
const s = groups()[2].querySelector('summary'); selectedDictionaries[0] = { name: groups()[2].__fushiViewKey.slice(2), label: s }; s.classList.add('selected');
sentenceCtxPrev = 2; scroller().scrollTop = 320; await sleep(80); const at = scroller().scrollTop; const first = entries()[0];
w.fushiSettingsChanged(true); await until(() => entries()[0] !== first, 'redrawn'); await ready(3);
r.redrawn = !first.isConnected; r.open = groups().slice(0, 3).map((g) => g.open);
r.selected = selectedDictionaries[0] && selectedDictionaries[0].label === groups()[2].querySelector('summary') && groups()[2].querySelector('summary').classList.contains('selected');
r.prev = sentenceCtxPrev; r.off = Math.round(scroller().scrollTop - at);
// 真换词：一切从头。
w.renderPopup(); await ready(3); r.fresh = [groups()[1].open, !!root().querySelector('summary.selected')]; r.errors = w.__errors; return r;`, (r) => {
    eq([r.redrawn, r.open, r.selected, r.prev], [true, [true, false, true], true, 2], '状态留住'); ok(Math.abs(r.off) <= 1, `滚动 ${r.off}`);
    eq([r.fresh, r.errors], [[true, false], []], '换词不留');
  });
}

// 扩展里拖卡片外的跳转条：弹窗滚到哪还在哪，网页一动不动——不论宿主那次要不要重画词条。
for (const layoutOnly of [true, false]) {
  add(`shadow-drag-keeps-scroll-${layoutOnly ? 'relayout' : 'redraw'}`, { host: 'shadow', zoom: 1.25, width: 520, tallPage: true, setup: `window.__layoutOnly = ${layoutOnly};` }, `
await ready(3); w.scrollTo(0, 700); scroller().style.width = '280px'; w.fushiRelayoutDictionaries();
const sync = () => { const c = scroller().getBoundingClientRect(); return w.fushiNavOutside.sync({ parent: document.body, fixed: true,
  card: { left: c.left, top: c.top, width: c.width, height: c.height }, area: { left: 0, top: 0, width: innerWidth, height: innerHeight }, avoid: null, onChange: sync }); };
sync(); await sleep(200); scroller().scrollTop = 300; await sleep(100); const at = scroller().scrollTop; const first = entries()[0];
const b = document.querySelector('.fushi-nav-rail').shadowRoot.querySelector('button[data-nav=dictnext]'); const [x, y] = mid(b); await drag(b, [x, y + 60]); await sleep(400); await ready(3);
return { writes: writes().map((c) => c[0]), moved: Math.round(scroller().scrollTop - at), at, page: w.scrollY, redrawn: !first.isConnected, errors: w.__errors };`, (r) => {
    eq(r.writes, ['lookup.popup_nav_position'], '写了位置'); ok(r.at > 200, `先滚下去 ${r.at}`);
    eq([Math.abs(r.moved) <= 1, r.page, r.redrawn, r.errors], [true, 700, !layoutOnly, []], '弹窗与网页都没滚');
  });
}

add('escape-closes-panel-only', {}, `
await ready(3); await openPanel(); await key(panel().querySelector('[role=tab]'), 'ArrowRight');
const page2 = panel().querySelectorAll('[role=tab]')[1].getAttribute('aria-selected');
await key(panel().querySelector('[role=tab]'), 'Escape'); return { page2, open: !!panel(), focus: d.activeElement.className.includes('head-more') };`,
(r) => eq(r, { page2: 'true', open: false, focus: true }, '方向键换页，Esc 只关面板'));

// 扩展用的是从 popup.css 生成的 content.css，两份都要够大。
// 制卡方案的名字由用户起，可以只有一个字：命中宽度不能靠文字撑。
for (const host of ['doc', 'shadow']) {
  add(`touch-targets-${host}`, { host, cls: 'fushi-m3e fushi-touch', height: 760, setup: "NAMES['scheme:a'] = 'i';" }, `
await ready(3); await openPanel(); const small = [];
for (let i = 0; i < 4; i++) { await tab(i); for (const b of panel().querySelectorAll('button, input')) { const r = b.getBoundingClientRect();
  const after = getComputedStyle(b, '::after').inset === '-7px 0px' ? 14 : 0; if (r.height + after < 43.5 || r.width < 43.5) small.push(b.className + ' ' + r.width + 'x' + r.height); } }
return small;`, (r) => eq(r, [], '触屏命中区不小于 44'));
}

// ── 长按 / 右键「＋」──
const plus = "entries()[0].querySelector('.mine-button:not(.mine-scheme-button)')";
const MENU = `const rows = [...w.__fushiTocDebug.menu().menu.querySelectorAll('.fushi-toc-row')]; const texts = rows.map((n) => n.textContent.trim());`;
add('mine-menu', {}, `
await ready(3); const b = ${plus}; const e = new MouseEvent('contextmenu', { bubbles: true, cancelable: true }); b.dispatchEvent(e);
await until(() => w.__fushiTocDebug.menu(), 'menu'); await sleep(60); ${MENU}
const current = rows.filter((n) => n.classList.contains('is-current')).map((n) => n.textContent.trim());
rows[0].click(); await until(() => w.__calls.some((c) => c[0] === 'mineEntry'), 'mine');
const sent = w.__calls.find((c) => c[0] === 'mineEntry')[1][0]; return { stopped: e.defaultPrevented, texts, current, deck: JSON.stringify(sent).includes('动画'), menu: !!w.__fushiTocDebug.menu(), errors: w.__errors };`, (r) => {
  eq([r.stopped, r.current, r.deck, r.menu], [true, ['小说'], true, false], '选牌组直接制到那里');
  eq(r.texts, ['动画', '小说', '默认', '看动画', r.texts[4]], '牌组、方案、高级制卡'); ok(r.texts.length === 5, '五行'); eq(r.errors, [], '页面报错');
});
// 触屏长按：有的内核抬手后根本不补发 click，选了就得真制出来；随后的真点按也不能被吃掉。
for (const [name, pick, call] of [['deck', 0, 'mineEntry'], ['advanced', 4, 'openAdvancedMining']]) {
  add(`mine-menu-touch-${name}`, { cls: 'fushi-m3e fushi-touch' }, `
await ready(3); const b = ${plus}; const [x, y] = mid(b);
const send = (t) => b.dispatchEvent(new PointerEvent(t, { pointerId: 9, pointerType: 'touch', button: 0, clientX: x, clientY: y, bubbles: true, composed: true }));
send('pointerdown'); await until(() => w.__fushiTocDebug.menu(), 'menu'); await sleep(60); send('pointerup'); ${MENU}
rows[${pick}].click(); await until(() => w.__calls.some((c) => c[0] === '${call}'), 'called'); await sleep(100);
const sent = w.__calls.filter((c) => c[0] === '${call}');
return { n: sent.length, body: JSON.stringify(sent[0][1]), errors: w.__errors };`, (r) => {
    eq([r.n, r.errors], [1, []], '选了就制'); if (name === 'deck') ok(r.body.includes('动画'), `带上牌组 ${r.body}`);
  });
}
add('mine-menu-touch-release-click', { cls: 'fushi-m3e fushi-touch' }, `
await ready(3); const b = ${plus}; const [x, y] = mid(b);
b.dispatchEvent(new PointerEvent('pointerdown', { pointerId: 9, pointerType: 'touch', button: 0, clientX: x, clientY: y, bubbles: true, composed: true }));
await until(() => w.__fushiTocDebug.menu(), 'menu'); b.dispatchEvent(new MouseEvent('click', { detail: 1, bubbles: true, cancelable: true })); await sleep(120);
return w.__calls.filter((c) => c[0] === 'mineEntry').length;`, (r) => eq(r, 0, '抬手补发的 click 不制卡'));
add('mine-menu-nothing', { setup: "window.__replies.miningDecks = { decks: [], current: null }; window.advancedMiningEnabled = false; window.__host.order = ['audio', 'mine', 'favorite']; " }, `
await ready(3); const b = ${plus}; b.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true })); await sleep(250);
const e = new MouseEvent('contextmenu', { bubbles: true, cancelable: true }); b.dispatchEvent(e); await sleep(100);
return { stopped: e.defaultPrevented, menu: !!w.__fushiTocDebug.menu() };`, (r) => eq(r.menu, false, '没东西可选不弹空菜单'));

// ── 放不下换第二排 ──
const PIN = "for (const s of ['scheme:a', 'copySentence', 'find', 'advanced']) window.__host.tier[s] = 'pinned'; window.popupHeaderOverflowWrap = true;";
add('second-row', { width: 300, setup: PIN }, `
await ready(3); return entries().map((e) => { const row = e.querySelector('.head-overflow'); const h = e.querySelector('.entry-header').getBoundingClientRect();
  const r = row && row.getBoundingClientRect(); return { on: !!r && r.height > 0, under: !!r && r.top >= h.bottom - 1, inside: !!r && [...row.children].every((n) => n.getBoundingClientRect().right <= w.innerWidth), n: row ? row.querySelectorAll('button').length : 0 }; });`, (r) => {
  for (const e of r) { ok(e.on && e.under && e.inside && e.n >= 1, `每个词条都有第二排 ${JSON.stringify(r)}`); }
});
add('second-row-not-needed', { width: 900, setup: PIN }, `
await ready(3); return entries().map((e) => { const row = e.querySelector('.head-overflow'); return !!row && row.getBoundingClientRect().height > 0; });`,
(r) => eq(r, [false, false, false], '放得下就一排'));

const driver = await launchChromeDriver({ budgetMs: 170000 });
let failed = 0;
const evalCase = async (opts, body) => {
  await driver.send('Emulation.setDeviceMetricsOverride',
    { width: opts.width || 420, height: opts.height || 520, deviceScaleFactor: opts.scale || 1, mobile: false });
  return driver.evalOnPage(page(opts), run(body));
};
try {
  const only = process.env.FUSHI_PANEL_ONLY;
  for (const c of cases) {
    if (only && !c.name.includes(only)) continue;
    try {
      const r = await evalCase(c.opts, c.body);
      c.check(r);
      console.log(`ok ${c.name}`);
    } catch (e) {
      failed++;
      console.error(`FAIL ${c.name}: ${e && e.message ? e.message : e}`);
    }
  }
  const shots = process.env.FUSHI_PANEL_SHOTS;
  if (shots) {
    const shoot = async (name, opts, body) => {
      const o = { width: 400, height: 720, scale: 2, ...opts };
      await evalCase(o, `await ready(${o.entries || 3}); ${body} await sleep(500); return 1;`);
      fs.writeFileSync(path.join(shots, `${name}.png`), Buffer.from(await driver.capture({ x: 0, y: 0, width: o.width, height: o.height }), 'base64'));
    };
    const skins = [['m3e', {}], ['m3e-dark', { theme: 'dark' }], ['apple', { cls: 'fushi-apple' }], ['eink', { cls: 'eink' }]];
    for (const [skin, opts] of skins) {
      for (const [i, p] of ['buttons', 'jump', 'layout', 'size'].entries()) await shoot(`panel-${skin}-${p}`, opts, `await openPanel(); await tab(${i});`);
      const context = `${plus}.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true })); await until(() => w.__fushiTocDebug.menu(), 'menu');`;
      await shoot(`mine-menu-${skin}`, { ...opts, height: 520 }, context);
      await shoot(`nav-left-tabs-${skin}`, { ...opts, height: 520, setup: "window.__host.left = true; window.__host.open = 'tabs';" }, '');
      await shoot(`nav-right-tabs-${skin}`, { ...opts, height: 520, setup: "window.__host.open = 'tabs';" }, '');
      await shoot(`nav-left-bar-${skin}`, { ...opts, height: 520, setup: 'window.__host.left = true;' }, '');
      await shoot(`second-row-${skin}`, { ...opts, width: 300, height: 420, setup: PIN }, '');
    }
    await shoot('panel-extension', { host: 'shadow', zoom: 1.1 }, 'await openPanel();');
    await shoot('panel-touch', { cls: 'fushi-m3e fushi-touch' }, 'await openPanel();');
  }
} finally {
  driver.close();
}
if (failed) process.exit(1);
console.log(`PASS popup settings panel (${cases.length} scenarios)`);
