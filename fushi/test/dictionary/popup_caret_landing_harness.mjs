// 查词弹窗里选词光标的落点（assets/reader_engine/caret.js 的 enter / refresh）：真 Chrome 加载生产
// popup.js / popup.css / caret.js，核对打开方要「制卡按钮」时停在 ＋ / ✓、没有制卡按钮时退回默认位置，
// 以及默认打开方式（键盘 / 手柄）的位置不变。
//
// 运行：node fushi/test/dictionary/popup_caret_landing_harness.mjs（cwd = fushi/）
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
const assets = path.resolve(here, '..', '..', 'assets');
const read = (...p) => fs.readFileSync(path.join(assets, ...p), 'utf8');
const esc = (s) => s.replace(/<\/script/gi, '<\\/script');

function page({ cls = 'fushi-m3e', buttons = null, setup = '' }) {
  const data = [0, 1].map((i) => ({
    expression: `見出し${i}`, reading: `みだし${i}`, matched: `見出し${i}`, deinflectionTrace: [],
    frequencies: [], pitches: [], rules: '',
    glossaries: [0, 1].map((d) => ({
      dictionary: `辞書${d}`, definitionTags: '', termTags: '',
      content: JSON.stringify([`釈義${i}の${d}`]),
    })),
  }));
  return `<!doctype html><html class="${cls}" data-theme="light"><head><meta charset="utf-8">${HARNESS_FONT_STYLE}
<style>:root{--background-color:#fff;--text-color:#222}${read('popup', 'popup.css')}</style></head><body>
<div id="entries-container"></div>
<script>
window.__errors = [];
window.addEventListener('error', (e) => window.__errors.push(String(e.message)));
window.__calls = [];
window.__replies = { duplicateCheck: false, favoriteCheck: false };
window.flutter_inappwebview = { callHandler(name, ...args) {
  window.__calls.push(name);
  return Promise.resolve(name in window.__replies ? window.__replies[name] : null);
} };
window.collapseDictionaries = false;
window.audioSources = ['x'];
window.__fushiHeaderButtons = ${JSON.stringify(buttons)};
${setup}
</script>
<script>${esc(read('popup', 'dict-media.js'))}</script>
<script>${esc(read('popup', 'selection.js'))}</script>
<script>${esc(read('popup', 'popup.js'))}</script>
<script>${esc(read('reader_engine', 'caret.js'))}</script>
<script>
window.lookupEntries = ${esc(JSON.stringify(data))};
${HARNESS_FONT_READY}.then(() => window.renderPopup());
</script></body></html>`;
}

const TOOLS = `${HARNESS_POPUP_SETTLED}
const w = window;
const d = document;
const c = w.fushiCaret;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const ready = async () => { await popupSettled(() => d, 2); await sleep(200); };
const glyph = (e) => e.dataset.mineGlyph;
const at = () => {
  const e = c.el || (c.node && c.node.parentElement);
  if (!e) return 'nowhere';
  const entry = [...d.querySelectorAll('.entry')].indexOf(e.closest('.entry'));
  if (c.el && e.matches('.mine-button')) return entry + ':mine ' + glyph(e);
  if (c.el && e.matches('.mine-scheme-button')) return entry + ':scheme ' + e.dataset.miningSlot;
  return entry + ':' + (c.el ? e.className : 'text') + '@' + (c.node ? c.offset : 0) + ':' + e.textContent.trim();
};
const open = (landing) => { c.exit(); const r = landing ? c.enter(landing) : c.enter(); return r.ok ? at() : 'failed'; };
await ready();
`;
const run = (body) => `(async () => { ${TOOLS} ${body} })()`;

const cases = [];
const add = (name, opts, body, check) => cases.push({ name, opts, body, check });
const eq = (a, b, msg) => {
  const [x, y] = [JSON.stringify(a), JSON.stringify(b)];
  if (x !== y) throw new Error(`${msg}: got ${x}, want ${y}`);
};
const ok = (v, msg) => { if (!v) throw new Error(msg); };

for (const cls of ['fushi-m3e', 'fushi-apple', 'eink']) {
  add('plus-and-check-' + cls, { cls }, `
const home = open();
const plus = open('mine');
const byText = open('text');
const mine = d.querySelector('.mine-button');
w.__replies.duplicateCheck = true;
await mine.__fushiRefreshMineState();
const check = open('mine');
w.__calls.length = 0;
c.activate();
await sleep(50);
return { home, plus, byText, check, clicked: w.__calls.length > 0, errors: w.__errors };`,
  (r) => {
    ok(/^0:/.test(r.home) && !/mine/.test(r.home), `默认不停在制卡按钮：${r.home}`);
    eq(r.byText, r.home, '键盘 / 手柄打开的位置与不传落点时一致');
    eq(r.plus, '0:mine add', '停在 ＋');
    eq(r.check, '0:mine mined', '已有卡停在同一位置的 ✓');
    ok(r.clicked, '确认按下的就是这颗按钮');
    eq(r.errors, [], '页面报错');
  });
}

const FALLBACK = `return { home: open(), mine: open('mine'), errors: w.__errors };`;
const checkFallback = (r) => {
  ok(/^0:/.test(r.home), `默认位置在第一个词条：${r.home}`);
  eq(r.mine, r.home, '没有制卡按钮时停在默认位置');
  eq(r.errors, [], '页面报错');
};
// 制卡模块关着 / 用户把 ＋ 藏了：都算没有制卡按钮，也不会跑到第二个词条去。
add('mining-off', { setup: 'window.__fushiMiningEnabled = false;' }, FALLBACK, checkFallback);
add('plus-hidden', { buttons: { hidden: ['mine'], pinned: ['favorite'], order: [] } }, FALLBACK, checkFallback);
add('only-first-entry', {}, `d.querySelector('.mine-button').remove(); ${FALLBACK}`, checkFallback);

const SCHEMES = { kana: { label: '假名', overrides: {} } };
add('scheme-only', { buttons: { hidden: ['mine'], pinned: ['kana'], order: [], schemes: SCHEMES } },
  `return { mine: open('mine'), errors: w.__errors };`, (r) => {
    eq(r.mine, '0:scheme kana', '＋ 藏起来时停在露着的方案按钮');
    eq(r.errors, [], '页面报错');
  });
add('scheme-parked', { buttons: { hidden: ['mine'], pinned: [], order: [], schemes: SCHEMES } }, FALLBACK, checkFallback);

// 卡内原地跳转：同一个弹窗换了内容，落点照打开方的来；内容没换（重排）时光标不动。
add('refresh', {}, `
open('mine');
c.move('down');
const moved = at();
c.refresh('mine');
const relayout = at();
await w.renderPopup();
await ready();
c.refresh('mine');
const replaced = at();
await w.renderPopup();
await ready();
c.move('down');
const steppedAfterReplace = at();
open('text');
const home = at();
await w.renderPopup();
await ready();
c.refresh('text');
return { moved, relayout, replaced, steppedAfterReplace, home, keyboard: at(), errors: w.__errors };`, (r) => {
  ok(!/mine/.test(r.moved), `下移离开制卡按钮：${r.moved}`);
  eq(r.relayout, r.moved, '重排不动光标');
  eq(r.replaced, '0:mine add', '换了内容重新停在 ＋');
  eq(r.steppedAfterReplace, '0:mine add', '还没重新落点就先按了方向也一样');
  eq(r.keyboard, r.home, '键盘换了内容回到默认位置');
  eq(r.errors, [], '页面报错');
});

// 词条头最右一颗（不管是哪颗）往下：停在本词条的第一本词典名上，不跳过释义去下一词条。
add('down-from-rightmost', {}, `
open('mine');
const right = [...d.querySelectorAll('.entry')][0].querySelectorAll('.inline-action-button');
const last = [...right].filter((e) => e.getClientRects().length)
  .sort((a, b) => b.getBoundingClientRect().right - a.getBoundingClientRect().right)[0];
for (let i = 0; i < 4 && c.el !== last; i++) c.move('right');
const from = c.el === last;
c.move('down');
return { from, to: at(), errors: w.__errors };`, (r) => {
  ok(r.from, '光标到了最右一颗');
  ok(/^0:dict-label/.test(r.to), `往下到本词条的词典名：${r.to}`);
  eq(r.errors, [], '页面报错');
});

const driver = await launchChromeDriver({ budgetMs: 150000 });
let failed = 0;
try {
  await driver.send('Emulation.setDeviceMetricsOverride', { width: 420, height: 520, deviceScaleFactor: 1, mobile: false });
  for (const { name, opts, body, check } of cases) {
    try {
      const r = await driver.evalOnPage(page(opts), run(body));
      if (process.env.VERBOSE) console.log(name, JSON.stringify(r));
      check(r);
      console.log(`ok ${name}`);
    } catch (e) {
      failed++;
      console.error(`FAIL ${name}: ${e && e.message ? e.message : e}`);
    }
  }
} finally {
  driver.close();
}
if (failed) process.exit(1);
console.log(`PASS popup caret landing (${cases.length} scenarios)`);
