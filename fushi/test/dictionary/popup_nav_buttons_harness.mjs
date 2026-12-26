// 弹窗底部跳转按钮排（反馈 MDu3nqGVHc 方案 A）的真 Chrome 行为：加载生产 dict-media.js /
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
  dicts = 3, lines = 14, on = true, pending = false, collapsed = [] }) {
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
  const inner = `<!doctype html><html class="${host === 'doc' ? cls : ''}"><head><meta charset="utf-8">
${host === 'doc' ? `<style>:root{--background-color:#fff;--text-color:#222}${css}</style>` : ''}</head><body>${body}
<script>
window.__errors = [];
window.addEventListener('error', (e) => window.__errors.push(String(e.message)));
window.__calls = [];
window.flutter_inappwebview = { callHandler(name, ...args) { window.__calls.push([name, args]); return Promise.resolve(null); } };
window.popupNavButtons = ${on};
window.collapseDictionaries = false;
window.collapsedDictionaryNames = ${JSON.stringify(collapsed)};
${host === 'doc' ? `document.documentElement.style.zoom = '${zoom}';` : `
const host = document.getElementById('fushi-popup-host');
host.style.cssText = 'position:fixed;left:0;top:0;width:${width / zoom}px;height:${height / zoom}px;overflow-y:auto;zoom:${zoom};background:#fff';
const shadow = host.attachShadow({ mode: 'open' });
shadow.innerHTML = '<style>' + ${esc(JSON.stringify(css))} + '#entries-container{position:static!important;width:100%!important;max-width:none!important;height:auto!important;max-height:none!important;overflow:visible!important;zoom:1!important}</style><div id="entries-container" class="${cls}"></div>';
window.__fushiRoot = shadow;`}
</script>
<script>${esc(read(path.join(dir, 'dict-media.js')))}</script>
<script>${esc(read(path.join(host === 'doc' ? popupDir : extDir, 'selection.js')))}</script>
<script>${esc(read(path.join(dir, 'popup.js')))}</script>
<script>
window.lookupEntries = ${esc(JSON.stringify(data))};
window.popupNavButtons = ${on};
window.renderPopup();
</script></body></html>`;
  return inner;
}

// 页面里跑的小工具。
const TOOLS = `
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
const btn = (a) => root().querySelector('.fushi-nav-btn[data-nav="' + a + '"]');
const shown = () => [...root().querySelectorAll('.fushi-nav-btn')]
  .filter((b) => w.getComputedStyle(b).display !== 'none').map((b) => b.dataset.nav);
const off = () => [...root().querySelectorAll('.fushi-nav-btn[aria-disabled="true"]')].map((b) => b.dataset.nav);
const groups = () => [...root().querySelectorAll('.glossary-section > .category-body > .glossary-group')];
const entries = () => [...root().querySelectorAll('.entry')];
const settle = async () => { // 平滑滚动停稳
  let last = -1; let same = 0;
  while (same < 8) { await sleep(25); const t = scroller().scrollTop; same = t === last ? same + 1 : 0; last = t; }
};
const press = async (a) => { btn(a).click(); await sleep(60); await settle(); };
const topOf = (e) => Math.round(e.getBoundingClientRect().top);
const wheel = () => scroller().dispatchEvent(new w.WheelEvent('wheel', { bubbles: true, composed: true }));
const ready = async (n) => { await until(() => w.renderPopup && entries().length === n && w._renderInProgress === false, 'render'); await sleep(250); };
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
const r = { shown: shown(), startOff: off(), tops: [], barBottom: 0 };
const view = w.__fushiRoot ? scroller().getBoundingClientRect() : { top: 0, bottom: w.innerHeight };
r.barBottom = Math.round(bar().getBoundingClientRect().bottom - view.bottom);
r.btn = Math.round(btn('next').getBoundingClientRect().height);
await press('dictnext'); r.tops.push(topOf(groups()[1]));
await press('dictnext'); r.tops.push(topOf(groups()[2]));
await press('dictnext'); r.tops.push(topOf(groups()[3])); // 跨到下一个词条的第一本
r.marked = entries().findIndex((e) => e.classList.contains('entry-current'));
await press('dictprev'); r.tops.push(topOf(groups()[2]));
await press('next'); r.entryTop = topOf(entries()[1]);
r.entryMarked = entries().findIndex((e) => e.classList.contains('entry-current'));
await press('bottom');
r.bottomGap = Math.round(scroller().scrollHeight - scroller().clientHeight - scroller().scrollTop);
r.bottomOff = off();
r.lastClear = Math.round(bar().getBoundingClientRect().top - groups().pop().getBoundingClientRect().bottom);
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
  eq(r.shown, ['dictprev', 'dictnext', 'prev', 'next', 'top', 'bottom'], '六颗按钮');
  eq(r.startOff, ['dictprev', 'prev', 'top'], '最开头三个往回的方向变淡');
  eq(r.barBottom, 0, '按钮排贴可见底边');
  for (const t of r.tops) ok(t >= 0 && t <= 14, `词典标题停在顶边，实际 ${JSON.stringify(r.tops)}`);
  eq(r.marked, 1, '跨词条时蓝三角跟过去');
  ok(r.entryTop >= 0 && r.entryTop <= 24, `词条开头停在顶边，实际 ${r.entryTop}`);
  eq(r.entryMarked, 1, '下一个词条');
  ok(r.bottomGap <= 1, `到底：还差 ${r.bottomGap}`);
  eq(r.bottomOff, ['dictnext', 'next', 'bottom'], '到底后往下的方向变淡');
  ok(r.lastClear >= 0, `最后一本词典被按钮排盖住 ${r.lastClear}`);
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
add('shadow-zoom', { host: 'shadow', zoom: 1.25, width: 520 }, JOURNEY, checkJourney);

const PRESENT = 'await ready(EN); return { has: !!bar(), spacer: !!root().querySelector(".fushi-nav-spacer"), errors: w.__errors };';
const present = (name, opts, want) => add(name, opts, PRESENT.replace('EN', opts.entries), (r) => {
  eq(r.has, want, '按钮排是否出现');
  if (!want) eq(r.spacer, false, '不出现时不留空白');
  eq(r.errors, [], '页面报错');
});
present('single-short', { entries: 1, dicts: 1, lines: 2 }, false);
present('single-long', { entries: 1, dicts: 2, lines: 40 }, true);
present('single-short-shadow', { host: 'shadow', entries: 1, dicts: 1, lines: 2 }, false);
present('switched-off', { entries: 3, on: false }, false);

add('switched-off-actions', { on: false }, `
await ready(3); const a = w.fushiPopupRunAction('dictnext'); await sleep(80); await settle();
return { a, top: topOf(groups()[1]) };`, (r) => {
  eq(r.a, true, '按钮排关着，快捷键动作照常'); ok(r.top >= 0 && r.top <= 14, `落点 ${r.top}`);
});

add('collapsed-stay-collapsed', { collapsed: ['辞書1'] }, `
await ready(3); const before = groups()[1].open; await press('dictnext');
return { before, after: groups()[1].open };`, (r) => eq(r, { before: false, after: false }, '折起的词典不自动展开'));

add('narrow', { width: 280, cls: 'fushi-m3e fushi-touch' }, `
await ready(3); const s = shown(); const h = btn('next').getBoundingClientRect();
btn('more').click(); await sleep(260);
const rows = [...root().querySelectorAll('.fushi-toc-menu .fushi-toc-row')];
const n = rows.length; rows[1].click(); await sleep(60); await settle();
return { s, n, size: [Math.round(h.width), Math.round(h.height)],
  gap: Math.round(scroller().scrollHeight - scroller().clientHeight - scroller().scrollTop), menu: !!w.__fushiTocDebug.menu() };`,
(r) => {
  eq(r.s, ['dictprev', 'dictnext', 'prev', 'next', 'more'], '窄屏收起到顶 / 到底');
  eq(r.n, 2, '菜单两项'); ok(r.gap <= 1, '菜单里的到底'); eq(r.menu, false, '点完关菜单');
  ok(r.size[0] >= 48 && r.size[1] >= 48, `触屏命中区 ${r.size}`);
});

add('short', { height: 260 }, `
await ready(3); const folded = shown(); btn('expand').click(); await sleep(80); const open = shown();
wheel(); await sleep(120); return { folded, open, again: shown(), errors: w.__errors };`, (r) => {
  eq(r.folded, ['expand'], '矮视口只留一颗');
  eq(r.open.length, 6, '点开整排'); eq(r.again, ['expand'], '滚动后收回'); eq(r.errors, [], '页面报错');
});

// app 内外壳比 WebView 矮：按钮排贴可见底边，不落进被裁掉的那一段。
add('clipped-shell', {}, `
await ready(3); w.__fushiSetVisibleViewportHeight(400); await sleep(60);
return { bottom: Math.round(bar().getBoundingClientRect().bottom) };`, (r) => eq(r.bottom, 400, '可见底边'));

// 手机查词页：悬浮底栏盖住 WebView 底部一截。按钮排抬到它上边，正文末尾也垫得出来——
// 按钮排不出现时（单词条且放得下 / 开关关着）同样要垫。
add('covered-bottom', {}, `
await ready(3); w.__fushiSetBottomCover(90); await sleep(80); const a = Math.round(bar().getBoundingClientRect().bottom);
await press('bottom'); return { a, last: Math.round(groups().pop().getBoundingClientRect().bottom - bar().getBoundingClientRect().top) };`,
(r) => { eq(r.a, 430, '抬到底栏上边'); ok(r.last <= 0, `末尾被盖住 ${r.last}`); });
add('covered-bottom-off', { on: false }, `
await ready(3); w.__fushiSetBottomCover(90); await sleep(80); scroller().scrollTop = 1e6; await sleep(60);
return { bar: !!bar(), last: Math.round(groups().pop().getBoundingClientRect().bottom) };`,
(r) => { eq(r.bar, false, '开关关着'); ok(r.last <= 430, `末尾被底栏盖住 ${r.last}`); });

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

// 换设计系统：字形跟着换（文档宿主里按钮排在词条容器之外）。
add('icons-flip', {}, `
await ready(3); const a = btn('top').innerHTML; d.documentElement.className = 'fushi-apple'; await sleep(80);
return { changed: a !== btn('top').innerHTML, sf: !!btn('top').querySelector('.fushi-sf-icon') };`,
(r) => eq(r, { changed: true, sf: true }, 'Apple 字形'));

// 反馈 fypA6aWBRE：Fushi（M3E）下外层 .fushi-nav 必须透明且穿透事件（不铺整宽白底、两侧不留白边），
// 悬浮胶囊 .fushi-nav-pill 接事件并带 M3E 阴影；墨水屏维持不透明实底加顶线。
const SKIN_CHECK = `
await ready(3);
const b = bar();
const p = b.querySelector('.fushi-nav-pill');
const bs = w.getComputedStyle(b);
const ps = w.getComputedStyle(p);
const br = b.getBoundingClientRect();
const pr = p.getBoundingClientRect();
const sideX = Math.max(2, Math.floor((br.left + pr.left) / 2));
const sideY = Math.floor((br.top + br.bottom) / 2);
const pillX = Math.floor((pr.left + pr.right) / 2);
const pillY = Math.floor((pr.top + pr.bottom) / 2);
const hitSide = (w.__fushiRoot ? w.__fushiRoot : d).elementFromPoint(sideX, sideY);
const hitPill = (w.__fushiRoot ? w.__fushiRoot : d).elementFromPoint(pillX, pillY);
return {
  barBg: bs.backgroundColor,
  barPe: bs.pointerEvents,
  barBorderTop: bs.borderTopWidth,
  pillBg: ps.backgroundColor,
  pillPe: ps.pointerEvents,
  pillShadow: ps.boxShadow,
  sideHitBar: !!hitSide && (hitSide === b || b.contains(hitSide)),
  pillHitInside: !!hitPill && (hitPill === p || p.contains(hitPill)),
  sideSpace: Math.round(pr.left - br.left),
};`;
const checkM3eFloating = (r) => {
  eq(r.barBg, 'rgba(0, 0, 0, 0)', 'M3E 外层透明，不再铺整宽白底');
  eq(r.barPe, 'none', 'M3E 外层事件穿透，不拦胶囊两侧正文');
  eq(r.pillPe, 'auto', 'M3E 胶囊接收点击');
  ok(r.pillBg !== 'rgba(0, 0, 0, 0)', `M3E 胶囊保持实色底: ${r.pillBg}`);
  ok(r.pillShadow && r.pillShadow !== 'none', `M3E 胶囊带浮动投影: ${r.pillShadow}`);
  ok(r.sideSpace > 10, `测试窗口需在胶囊两侧留出空位以验穿透，实际 ${r.sideSpace}`);
  eq(r.sideHitBar, false, '点击胶囊左侧穿透到正文，不命中 .fushi-nav');
  eq(r.pillHitInside, true, '点击胶囊本体命中 .fushi-nav-pill');
};
add('m3e-floating-pill-doc', { cls: 'fushi-m3e', width: 420 }, SKIN_CHECK, checkM3eFloating);
add('m3e-floating-pill-shadow', { host: 'shadow', cls: 'fushi-m3e', width: 420 }, SKIN_CHECK, checkM3eFloating);
add('eink-solid-bar', { cls: 'eink', width: 420 }, SKIN_CHECK, (r) => {
  ok(r.barBg !== 'rgba(0, 0, 0, 0)', `墨水屏外层保持不透明实底: ${r.barBg}`);
  eq(r.barPe, 'auto', '墨水屏实底条保持 pointer-events: auto');
  eq(r.barBorderTop, '1px', '墨水屏顶边 1px 实线');
  eq(r.pillShadow, 'none', '墨水屏无投影');
});
add('eink-folded-transparent', { cls: 'eink', width: 420, height: 260 }, SKIN_CHECK, (r) => {
  eq(r.barBg, 'rgba(0, 0, 0, 0)', '墨水屏折叠态外层透明');
  eq(r.barPe, 'none', '墨水屏折叠态外层穿透');
  eq(r.pillPe, 'auto', '墨水屏折叠态单钮接点击');
});

const timer = setTimeout(() => { console.error('harness timed out after 170 s'); process.exit(2); }, 170000);
const driver = await launchChromeDriver();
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
      ['m3e-touch', { cls: 'fushi-m3e fushi-touch' }], ['narrow', { width: 280, cls: 'fushi-m3e fushi-touch' }],
      ['short', { height: 260 }], ['shadow', { host: 'shadow' }]]) {
      await evalCase(opts, "await ready(3); await sleep(300); return 1;");
      fs.writeFileSync(path.join(shots, `nav-${name}.png`), Buffer.from(await driver.capture({ x: 0, y: 0, width: opts.width || 420, height: opts.height || 520 }), 'base64'));
    }
  }
} finally {
  driver.close();
  clearTimeout(timer);
}
if (failed) process.exit(1);
console.log(`PASS popup nav buttons (${cases.length} scenarios)`);
