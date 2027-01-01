// 弹窗侧边跳转按钮排（反馈 MDu3nqGVHc）的真 Chrome 行为：加载生产 dict-media.js /
// selection.js / popup.js / popup.css（扩展场景用生成的 content.css，挂在带 zoom 的 shadow 宿主
// 里），真的排版、真的滚动，核对出现条件、每颗按钮的落点、可点状态、窄 / 矮视口的收起方式、
// 触底加载后继续跟到底，以及全程没有 ResizeObserver 报错。
//
// 运行：node fushi/test/dictionary/popup_nav_buttons_harness.mjs（cwd = fushi/）
// 设 FUSHI_NAV_SHOTS=<目录> 时另存各外观的截图。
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

// host：'doc' = app 内（文档自己滚），'shadow' = 扩展（带 zoom 的 shadow 宿主在滚）。
// width / height 是弹窗的视觉尺寸（视口）。
function page({ host = 'doc', width = 420, height = 520, zoom = 1, cls = 'fushi-m3e', entries = 3,
  dicts = 3, lines = 14, on = true, pending = false, collapsed = [], prefs = {}, idleDelay = 0 }) {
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
${idleDelay ? `window.requestIdleCallback = (fn) => setTimeout(() => fn({ didTimeout: true, timeRemaining: () => 0 }), ${idleDelay});` : ''}
Object.assign(window, ${JSON.stringify(prefs)});
window.collapsedDictionaryNames = ${JSON.stringify(collapsed)};
${host === 'doc' ? `document.documentElement.style.zoom = '${zoom}';` : `
const host = document.getElementById('fushi-popup-host');
host.style.cssText = 'position:fixed;left:0;top:0;width:${width / zoom}px;height:${height / zoom}px;overflow-y:auto;zoom:${zoom};background:#fff';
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
${HARNESS_FONT_READY}.then(() => window.renderPopup());
</script></body></html>`;
  return inner;
}

// 页面里跑的小工具。
const TOOLS = `${HARNESS_POPUP_SETTLED}
const w = window;
const d = document;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (fn, what) => {
  for (let i = 0; i < 300; i++) { const v = fn(); if (v) return v; await sleep(20); }
  throw new Error('timeout: ' + what);
};
const root = () => w.__fushiRoot || d;
const bar = () => root().querySelector('.fushi-nav');
const scroller = () => w.__fushiRoot ? w.__fushiRoot.host : d.scrollingElement;
const pill = () => root().querySelector('.fushi-nav-pill').getBoundingClientRect();
// 看得见的那条的宽（命中区可能更宽）。
const visible = () => Math.round(pill().width - (parseFloat(bar().style.getPropertyValue('--fushi-nav-bleed-left')) + parseFloat(bar().style.getPropertyValue('--fushi-nav-bleed-right'))) * (w.__fushiRoot ? parseFloat(scroller().style.zoom) : parseFloat(d.documentElement.style.zoom) || 1));
const box = () => { const c = root().querySelector('#entries-container'); return [c.offsetWidth, c.offsetHeight, groups()[0].offsetWidth]; };
const open = async () => { btn('expand').click(); await sleep(80); };
const btn = (a) => root().querySelector('.fushi-nav-btn[data-nav="' + a + '"]');
const shown = () => [...root().querySelectorAll('.fushi-nav-btn')]
  .filter((b) => w.getComputedStyle(b).display !== 'none').map((b) => b.dataset.nav);
const off = () => [...root().querySelectorAll('.fushi-nav-btn[aria-disabled="true"]')].map((b) => b.dataset.nav);
const groups = () => [...root().querySelectorAll('.glossary-section > .category-body > .glossary-group')];
const entries = () => [...root().querySelectorAll('.entry')];
const settle = async () => { // 平滑滚动停稳；按渲染帧数判，机器忙、帧没跑时不误判成停稳
  let last = -1; let same = 0;
  while (same < 8) { await new Promise((r) => w.requestAnimationFrame(r)); await sleep(16); const t = scroller().scrollTop; same = t === last ? same + 1 : 0; last = t; }
};
const press = async (a) => { btn(a).click(); await sleep(60); await settle(); };
const topOf = (e) => Math.round(e.getBoundingClientRect().top);
// 词典标题停在吸顶的词条头下面：量它到词条头底边的距离。
const headBottom = () => root().querySelector('.entry-header.is-active').getBoundingClientRect().bottom;
const below = (e) => Math.round(e.getBoundingClientRect().top - headBottom());
const wheel = () => scroller().dispatchEvent(new w.WheelEvent('wheel', { bubbles: true, composed: true }));
const ready = async (n) => { await popupSettled(root, n); await sleep(250); };
`;
const run = (body) => `(async () => { ${TOOLS} ${body} })()`;

const cases = [];
const add = (name, opts, body, check) => cases.push({ name, opts, body, check });
const eq = (a, b, msg) => {
  const [x, y] = [JSON.stringify(a), JSON.stringify(b)];
  if (x !== y) throw new Error(`${msg}: got ${x}, want ${y}`);
};
const ok = (v, msg) => { if (!v) throw new Error(msg); };

const JOURNEY = `
await ready(3);
const plain = box();
const r = { folded: shown(), foldedWidth: visible(), tops: [] };
await open();
r.shown = shown(); r.startOff = off(); r.floats = JSON.stringify(plain) === JSON.stringify(box()) && root().querySelector('#entries-container').style.paddingRight === '';
const view = w.__fushiRoot ? scroller().getBoundingClientRect() : { top: 0, bottom: w.innerHeight };
r.center = Math.round((pill().top + pill().bottom - view.top - view.bottom) / 2);
r.right = Math.round((w.__fushiRoot ? view.left + scroller().clientWidth * parseFloat(scroller().style.zoom) : d.documentElement.clientWidth) - pill().right);
r.size = [Math.round(pill().width), Math.round(pill().height)];
r.bg = w.getComputedStyle(bar()).backgroundColor;
await press('dictnext'); r.tops.push(below(groups()[1]));
await press('dictnext'); r.tops.push(below(groups()[2]));
await press('dictnext'); r.tops.push(below(groups()[3])); // 跨到下一个词条的第一本
r.marked = entries().findIndex((e) => e.classList.contains('entry-current'));
await press('dictprev'); r.tops.push(below(groups()[2]));
await press('next'); r.entryTop = topOf(entries()[1]);
r.entryMarked = entries().findIndex((e) => e.classList.contains('entry-current'));
await press('bottom');
r.bottomGap = Math.round(scroller().scrollHeight - scroller().clientHeight - scroller().scrollTop);
r.bottomOff = off();
r.endCenter = Math.round((pill().top + pill().bottom - view.top - view.bottom) / 2);
await press('prev'); r.prevFromBottom = entries().findIndex((e) => e.classList.contains('entry-current'));
await press('top'); r.topAt = scroller().scrollTop; r.topOff = off();
// 用户自己滚到第二个词条中间：从看着的位置接着走，不从上次的落点走。
wheel(); scroller().scrollTop += (entries()[1].getBoundingClientRect().top - view.top) / (w.__fushiRoot ? parseFloat(w.__fushiRoot.host.style.zoom) : 1) + 40;
await sleep(80);
await press('next'); r.afterScroll = entries().findIndex((e) => e.classList.contains('entry-current'));
r.actionEnd = w.fushiPopupRunAction('next');
r.actionTop = w.fushiPopupRunAction('top');
r.errors = w.__errors;
return r;`;
const checkJourney = (r) => {
  eq(r.folded, ['expand'], '默认只有一个小把手');
  eq(r.foldedWidth, 24, '把手的宽');
  eq(r.floats, true, '展开不改变正文宽高，也不让位');
  eq(r.shown, ['dictprev', 'dictnext', 'prev', 'next', 'top', 'bottom'], '点开是六颗按钮');
  eq(r.startOff, ['dictprev', 'prev', 'top'], '最开头三个往回的方向变淡');
  ok(Math.abs(r.center) <= 1 && Math.abs(r.endCenter) <= 1, `胶囊上下居中，滚到底也不动：${r.center} / ${r.endCenter}`);
  ok(Math.abs(r.right - 2) <= 1, `胶囊贴右边：${r.right}`);
  eq(r.size, [36, 242], '尺寸不随弹窗缩放');
  eq(r.bg, 'rgba(0, 0, 0, 0)', '外层不铺底色');
  for (const t of r.tops) ok(t >= 0 && t <= 14, `词典标题停在词条头下面，实际 ${JSON.stringify(r.tops)}`);
  eq(r.marked, 1, '跨词条时蓝三角跟过去');
  ok(r.entryTop >= 0 && r.entryTop <= 24, `词条开头停在顶边，实际 ${r.entryTop}`);
  eq(r.entryMarked, 1, '下一个词条');
  ok(r.bottomGap <= 1, `到底：还差 ${r.bottomGap}`);
  eq(r.bottomOff, ['dictnext', 'next', 'bottom'], '到底后往下的方向变淡');
  eq(r.prevFromBottom, 1, '到底后上一个词条 = 倒数第二个');
  eq(r.topAt, 0, '到顶');
  eq(r.topOff, ['dictprev', 'prev', 'top'], '到顶后');
  eq(r.afterScroll, 2, '自己滚动后从看着的词条接着走');
  eq(r.actionEnd, false, '到头的动作交还页面');
  eq(r.actionTop, true, '动作 id 与按钮同一执行体');
  eq(r.errors, [], '页面报错');
};
add('doc-journey', {}, JOURNEY, checkJourney);
add('doc-zoom', { zoom: 1.5, width: 560 }, JOURNEY, checkJourney);
add('shadow-journey', { host: 'shadow' }, JOURNEY, checkJourney);
// 机器忙时空闲回调来得晚：尾批词条的预估高度要过一阵才换成真实高度，量尺寸要等它换完。
add('shadow-late-idle', { host: 'shadow', idleDelay: 300 }, JOURNEY, checkJourney);
add('shadow-zoom', { host: 'shadow', zoom: 1.25, width: 520 }, JOURNEY, checkJourney);

const PRESENT = 'await ready(EN); return { has: !!bar(), spacer: !!root().querySelector(".fushi-nav-spacer"), errors: w.__errors };';
const present = (name, opts, want) => add(name, opts, PRESENT.replace('EN', opts.entries), (r) => {
  eq(r.has, want, '按钮排是否出现');
  eq(r.spacer, false, '不留空白');
  eq(r.errors, [], '页面报错');
});
present('single-short', { entries: 1, dicts: 1, lines: 2 }, false);
present('single-long', { entries: 1, dicts: 2, lines: 40 }, true);
present('single-short-shadow', { host: 'shadow', entries: 1, dicts: 1, lines: 2 }, false);
present('switched-off', { entries: 3, on: false }, false);

add('switched-off-actions', { on: false }, `
await ready(3); const a = w.fushiPopupRunAction('dictnext'); await sleep(80); await settle();
return { a, top: below(groups()[1]) };`, (r) => {
  eq(r.a, true, '按钮排关着，快捷键动作照常'); ok(r.top >= 0 && r.top <= 14, `落点 ${r.top}`);
});

add('collapsed-stay-collapsed', { collapsed: ['辞書1'] }, `
await ready(3); const before = groups()[1].open; await press('dictnext');
return { before, after: groups()[1].open };`, (r) => eq(r, { before: false, after: false }, '折起的词典不自动展开'));

add('narrow', { height: 270, cls: 'fushi-m3e fushi-touch' }, `
await ready(3); const f = btn('expand').getBoundingClientRect(); const fw = visible(); await open(); const s = shown(); const vw = visible(); const h = btn('next').getBoundingClientRect();
btn('more').click(); await sleep(260);
const rows = [...root().querySelectorAll('.fushi-toc-menu .fushi-toc-row')];
const n = rows.length; rows[1].click(); await sleep(60); await settle();
return { s, n, fw, vw, fold: [Math.round(f.width), Math.round(f.height)], size: [Math.round(h.width), Math.round(h.height)],
  gap: Math.round(scroller().scrollHeight - scroller().clientHeight - scroller().scrollTop), menu: !!w.__fushiTocDebug.menu() };`,
(r) => {
  eq(r.s, ['dictprev', 'dictnext', 'prev', 'next', 'more'], '高度不够六颗：收起到顶 / 到底');
  eq(r.n, 2, '菜单两项'); ok(r.gap <= 1, '菜单里的到底'); eq(r.menu, false, '点完关菜单');
  eq([r.fw, r.fold], [24, [48, 56]], '触屏把手：看着细，命中区外扩'); eq([r.vw, r.size], [40, [48, 48]], '触屏展开：条细，命中区外扩');
});

add('short', { height: 130 }, `
await ready(3); const folded = shown(); await open(); const all = shown(); const row = [Math.round(pill().width), Math.round(pill().height)];
wheel(); await sleep(120); return { folded, row, open: all, again: shown(), errors: w.__errors };`, (r) => {
  eq(r.folded, ['expand'], '默认收起');
  eq(r.open.length, 6, '点开整排'); eq(r.row, [242, 36], '竖着放不下就横着展开'); eq(r.again, ['expand'], '滚动后收回'); eq(r.errors, [], '页面报错');
});

// app 内外壳比 WebView 矮：按可见高度居中，不落进被裁掉的那一段。
add('clipped-shell', {}, `
await ready(3); w.__fushiSetVisibleViewportHeight(400); await sleep(60);
return { center: Math.round((pill().top + pill().bottom) / 2) };`, (r) => eq(r.center, 200, '可见区中点'));

// 手机查词页：悬浮底栏盖住 WebView 底部一截。按钮排在它上边那一截里居中，正文末尾也垫得出来——
// 按钮排不出现时（单词条且放得下 / 开关关着）同样要垫。
add('covered-bottom', {}, `
await ready(3); w.__fushiSetBottomCover(90); await sleep(80); const a = Math.round((pill().top + pill().bottom) / 2);
await press('bottom'); return { a, last: Math.round(groups().pop().getBoundingClientRect().bottom) };`,
(r) => { eq(r.a, 215, '底栏上边居中'); ok(r.last <= 430, `末尾被盖住 ${r.last}`); });
add('covered-bottom-off', { on: false }, `
await ready(3); w.__fushiSetBottomCover(90); await sleep(80); scroller().scrollTop = 1e6; await sleep(60);
return { bar: !!bar(), last: Math.round(groups().pop().getBoundingClientRect().bottom) };`,
(r) => { eq(r.bar, false, '开关关着'); ok(r.last <= 430, `末尾被底栏盖住 ${r.last}`); });

// 键盘点开：把手隐藏后焦点落到第一颗能走的按钮。
add('keyboard-open', { host: 'shadow' }, `
await ready(3); btn('expand').focus(); await open();
return root().activeElement && root().activeElement.dataset.nav;`, (r) => eq(r, 'dictnext', '焦点'));

// 触底才加载的后续结果：到底之后内容变长，继续跟到新的底；用户滚动后不再跟。
add('follow-loaded', {}, `
await ready(3); await press('bottom');
const more = w.lookupEntries.concat(JSON.parse(JSON.stringify(w.lookupEntries)).map((e, i) => Object.assign(e, { expression: '追加' + i })));
w.lookupEntries = more; w.updatePopupIncremental(); await until(() => entries().length === 6, 'more'); await sleep(200); await settle();
const gap = Math.round(scroller().scrollHeight - scroller().clientHeight - scroller().scrollTop);
wheel(); scroller().scrollTop = 0; await sleep(80);
w.__fushiNavUpdate(); await settle();
return { gap, after: scroller().scrollTop, bars: root().querySelectorAll('.fushi-nav').length, errors: w.__errors };`, (r) => {
  ok(r.gap <= 1, `追加后没跟到底，差 ${r.gap}`); eq(r.after, 0, '用户滚走后不再拉回'); eq(r.bars, 1, '只有一排');
  eq(r.errors, [], '页面报错');
});
add('follow-loaded-shadow', { host: 'shadow' }, `
await ready(3); w.lookupEntries = w.lookupEntries.concat(JSON.parse(JSON.stringify(w.lookupEntries)));
w.updatePopupIncremental(); await until(() => entries().length === 6, 'more'); await sleep(200);
return { last: root().querySelector('#entries-container').lastElementChild === bar(), errors: w.__errors };`,
(r) => { eq(r.last, true, '增量追加后按钮排仍在最后'); eq(r.errors, [], '页面报错'); });

// ── 自定义：左右、一直展开、分组、位置 ──
const SIDE = `
await ready(3);
const c = root().querySelector('#entries-container').getBoundingClientRect();
const r = { shown: shown(), closed: [c.left, c.right].map(Math.round), bar: [pill().left, pill().right].map(Math.round) };
const g = groups()[0].getBoundingClientRect(); r.text = [g.left, g.right].map(Math.round);
const h = root().querySelector('.entry-header').getBoundingClientRect(); r.head = Math.round(h.left);
r.errors = w.__errors; return r;`;
for (const host of ['doc', 'shadow']) {
  add(`left-folded-${host}`, { host, prefs: { popupNavLeft: true } }, SIDE, (r) => {
    eq(r.shown, ['expand'], '仍是把手'); ok(r.bar[0] <= 3, `贴左边 ${r.bar}`); eq(r.errors, [], '页面报错');
  });
  add(`always-open-${host}`, { host, prefs: { popupNavAlwaysOpen: true } }, SIDE, (r) => {
    eq(r.shown.length, 6, '不用点就是六颗'); ok(r.text[1] <= r.bar[0], `正文让出右边：${r.text} / ${r.bar}`);
    eq(r.errors, [], '页面报错');
  });
  add(`always-open-left-${host}`, { host, prefs: { popupNavAlwaysOpen: true, popupNavLeft: true } }, SIDE, (r) => {
    ok(r.text[0] >= r.bar[1], `正文让出左边：${r.text} / ${r.bar}`); ok(r.head <= 16, `词头不缩 ${r.head}`);
  });
}
add('always-open-too-short', { height: 130, prefs: { popupNavAlwaysOpen: true } }, SIDE,
  (r) => eq(r.shown, ['expand'], '矮到竖着放不下：退回把手'));
add('groups-hidden', { prefs: { popupNavHiddenGroups: ['entry', 'end'] } }, `
await ready(3); await open(); return { s: shown(), h: Math.round(pill().height) };`,
(r) => eq(r, { s: ['dictprev', 'dictnext'], h: 80 }, '只留上下词典'));
add('groups-all-hidden', { prefs: { popupNavHiddenGroups: ['dictionary', 'entry', 'end'] } },
  'await ready(3); return !!bar();', (r) => eq(r, false, '三组都关 = 没有按钮'));
// 大小可调：调小不挡内容，触屏命中区不跟着缩；调到放不下时按放得下的最大值画，不伸出弹窗。
const SIZE = `
await ready(3); const e = btn('expand').getBoundingClientRect(); const fold = [visible(), Math.round(e.height), Math.round(e.width)];
await open(); const p = pill(); const view = w.__fushiRoot ? scroller().getBoundingClientRect() : { top: 0, left: 0, right: w.innerWidth, bottom: w.innerHeight };
const shownButtons = shown().map((a) => btn(a).getBoundingClientRect()); const b = shownButtons[0];
return { fold, button: [Math.round(b.width), Math.round(b.height)], row: bar().classList.contains('is-row'),
  inside: shownButtons.every((q) => q.top >= view.top - 1 && q.bottom <= view.bottom + 1 && q.left >= view.left - 1 && q.right <= view.right + 1)
    && p.left >= view.left - 1, errors: w.__errors };`;
for (const host of ['doc', 'shadow']) {
  add(`size-small-${host}`, { host, prefs: { popupNavSize: 70 } }, SIZE, (r) => {
    eq(r.fold, [17, 34, 32], '把手缩小，命中区留 32'); eq(r.button, [25, 25], '按钮缩小'); eq([r.inside, r.errors], [true, []], '不出界');
  });
  add(`size-large-${host}`, { host, height: 700, prefs: { popupNavSize: 150 } }, SIZE, (r) => {
    eq(r.fold, [36, 72, 36], '把手放大'); eq(r.button, [54, 54], '按钮放大'); eq([r.inside, r.errors], [true, []], '不出界');
  });
}
add('size-small-touch', { cls: 'fushi-m3e fushi-touch', prefs: { popupNavSize: 70 } }, SIZE,
  (r) => eq([r.fold, r.button[0]], [[17, 48, 48], 48], '触屏缩小后命中区仍有 48'));
add('size-max-cramped', { width: 320, height: 260, cls: 'fushi-m3e fushi-touch', prefs: { popupNavSize: 200 } }, SIZE,
  (r) => eq([r.inside, r.errors], [true, []], '小弹窗调到最大也不伸出去'));
add('size-live', {}, `
await ready(3); const a = visible(); w.popupNavSize = 200; w.fushiSettingsChanged(false); await sleep(60); return [a, visible()];`,
(r) => eq(r, [24, 48], '改了立刻生效'));
add('position', { prefs: { popupNavPosition: 0 } }, `
await ready(3); const top = Math.round(pill().top); w.popupNavPosition = 100; w.fushiSettingsChanged(false); await sleep(60);
return { top, bottom: Math.round(w.innerHeight - pill().bottom) };`,
(r) => ok(r.top <= 4 && r.bottom <= 4, `两端贴边 ${JSON.stringify(r)}`));
// 拖把手：跟手、存成比例、不算点按；宿主改不了设置就拖不动。
const DRAG = `
await ready(3); const b = btn('expand'); const p = pill(); const x = (p.left + p.right) / 2; const y = (p.top + p.bottom) / 2;
const send = (type, cy) => (type === 'pointerdown' ? b : w).dispatchEvent(new PointerEvent(type,
  { pointerId: 7, button: 0, clientX: x, clientY: cy, bubbles: true, composed: true, cancelable: true }));
let leaked = 0; w.addEventListener('pointerdown', () => { leaked++; });
send('pointerdown', y); send('pointermove', y + 3); send('pointermove', y + 90); const at = Math.round((pill().top + pill().bottom) / 2 - y);
send('pointerup', y + 90); b.click(); await sleep(40);
return { at, leaked, shown: shown(), calls: w.__calls.filter((c) => c[0] === 'popupSettings').map((c) => [c[1][0].op, c[1][0].id, c[1][0].value]) };`;
add('drag-handle', { prefs: { __fushiPopupSettingsHost: 'app' } }, DRAG, (r) => {
  ok(Math.abs(r.at - 90) <= 1, `跟手 ${r.at}`); eq(r.shown, ['expand'], '拖完不展开'); eq(r.leaked, 0, '不触发下拉关窗');
  eq(r.calls.length, 1, '松手存一次'); eq(r.calls[0].slice(0, 2), ['write', 'lookup.popup_nav_position'], '写哪一项');
  ok(r.calls[0][2] > 60 && r.calls[0][2] < 80, `比例 ${r.calls[0][2]}`);
});
add('drag-handle-unsupported', {}, DRAG, (r) => { eq(r.at, 0, '不动'); eq(r.calls, [], '不写'); });

// 换设计系统：字形跟着换（文档宿主里按钮排在词条容器之外）。
add('icons-flip', {}, `
await ready(3); const a = btn('top').innerHTML; d.documentElement.className = 'fushi-apple'; await sleep(80);
return { changed: a !== btn('top').innerHTML, sf: !!btn('top').querySelector('.fushi-sf-icon') };`,
(r) => eq(r, { changed: true, sf: true }, 'Apple 字形'));

// 反馈 fypA6aWBRE：跳转按钮不许再铺一条整宽白底。外层透明、不接点击，只有胶囊自己有底色、接点击，
// 胶囊旁边的正文点得到；M3E 与墨水屏、收起与展开都一样。
const SKIN_CHECK = `
await ready(3);
const look = () => {
  const p = bar().querySelector('.fushi-nav-pill');
  const r = p.getBoundingClientRect();
  const hit = (x, y) => { const e = root().elementFromPoint(x, y); return !!e && bar().contains(e); };
  const y = (r.top + r.bottom) / 2;
  return {
    bar: [w.getComputedStyle(bar()).backgroundColor, w.getComputedStyle(bar()).borderTopWidth],
    solid: w.getComputedStyle(p, '::before').backgroundColor !== 'rgba(0, 0, 0, 0)',
    inside: hit((r.left + r.right) / 2, y), beside: hit(r.left - 12, y), above: hit((r.left + r.right) / 2, r.top - 12),
  };
};
const folded = look(); await open(); return { folded, opened: look() };`;
for (const host of ['doc', 'shadow']) {
  for (const cls of ['fushi-m3e', 'eink']) {
    add(`no-full-width-bar-${cls}-${host}`, { host, cls, width: 420 }, SKIN_CHECK, (r) => {
      const want = { bar: ['rgba(0, 0, 0, 0)', '0px'], solid: true, inside: true, beside: false, above: false };
      eq(r.folded, want, '收起'); eq(r.opened, want, '展开');
    });
  }
}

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
  const shots = process.env.FUSHI_NAV_SHOTS;
  if (shots) {
    for (const [name, opts] of [
      ['m3e', {}], ['apple', { cls: 'fushi-apple' }], ['eink', { cls: 'eink' }],
      ['touch', { cls: 'fushi-m3e fushi-touch' }], ['shadow', { host: 'shadow' }]]) {
      for (const state of ['folded', 'open']) {
        await evalCase(opts, `await ready(3); ${state === 'open' ? 'await open();' : ''} await sleep(300); return 1;`);
        fs.writeFileSync(path.join(shots, `nav-${name}-${state}.png`), Buffer.from(await driver.capture({ x: 0, y: 0, width: 420, height: 520 }), 'base64'));
      }
    }
  }
} finally {
  driver.close();
}
if (failed) process.exit(1);
console.log(`PASS popup nav buttons (${cases.length} scenarios)`);
