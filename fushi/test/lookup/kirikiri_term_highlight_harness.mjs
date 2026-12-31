// 从 kirikiri_adapter.inc 抽出真正注入游戏的高亮 TJS 函数，做词法转换后在 node 里执行，
// 图层换成只记住「现在画着哪一段」的假对象。改这些函数时行为不对就红。
// 用法：node <本文件> <kirikiri_adapter.inc>
import fs from 'node:fs';

const src = fs
  .readFileSync(process.argv[2], 'utf8')
  .replace(/\)TJS" LR"TJS\(/g, '');
const names = [
  'QueueHighlightErase',
  'FlushPendingHighlightErase',
  'UnbindTerm',
  'ClearEntryBinding',
  'PaintHighlight',
  'ClearHover',
  'RepaintHighlight',
  'LeaveHover',
  'DismissNow',
  'FlushVisualWork',
  'Dismiss',
  'ApplyHighlight',
  'HandOffCard',
  'SuppressForCapture',
  'Report',
];
const g = {};
globalThis.global = g;
function body(n) {
  const i = src.indexOf(`global.fushiLookup${n} = function`);
  if (i < 0) throw Error(`缺函数 fushiLookup${n}`);
  let j = src.indexOf('{', i),
    d = 0,
    k = j;
  for (; ; k++) {
    if (src[k] == '{') d++;
    if (src[k] == '}' && --d == 0) break;
  }
  return src.slice(i, k + 1) + ';';
}
const js = (s) =>
  s
    .replace(/\/\/.*$/gm, '')
    .replace(/%\[([^\]]*)\]/g, '({$1})')
    .replace(/\bvoid\b/g, 'undefined')
    .replace(/isvalid (\w+)/g, '($1!=null)')
    .replace(/= int /g, '= Math.trunc')
    .replace(
      /Math\.trunc(\([^;]*\)|[\w.]+)/g,
      (m, a) => `Math.trunc(${a.replace(/^\(|\)$/g, '')})`,
    )
    .replace(/\bint (\([^)]*\))/g, '$1');
let painted = null;
const layer = {
  visible: false,
  imageWidth: 2000,
  imageHeight: 2000,
  fillRect() {
    painted = null;
  },
  colorRect(x, y, w, h) {
    painted = [x, y, w, h];
  },
  update() {},
};
Object.assign(g, {
  kag: { primaryLayer: { width: 1280, height: 720 } },
  fushiLookupHighlightLayer: layer,
  fushiLookupEnsureHighlight: () => layer,
  fushiLookupFault() {
    throw Error('fault');
  },
  fushiLookupNoteError() {},
  fushiLookupRefreshSentenceSurface() {},
  fushiLookupAdvanceDismissFence() {},
  fushiLookupHoverKey: '',
  fushiLookupHitSeq: 0,
  fushiLookupNotify: 0,
  fushiLookupTermLine: '',
  fushiLookupTermStart: 0,
  fushiLookupTermLen: 0,
  fushiLookupSlots: Object.assign([], { count: 0 }),
  fushiLookupPendingHighlightEraseSeq: 0,
  fushiLookupCardSeq: 0,
});
for (const n of names) {
  const c = js(body(n));
  (0, eval)(c);
}
const mk = (l) => {
  const gl = [...l].map((_, i) => ({ x: i * 10, y: 0, w: 10, h: 20 }));
  gl.count = gl.length;
  return { line: l, glyphs: gl };
};
const vis = () =>
  layer.visible && painted ? `${painted[0] / 10}+${painted[2] / 10}` : '-';
const e = mk('お兄ちゃんが好き'),
  f = mk('別の行です');
const rep = (en, i, s) => g.fushiLookupReport(en, i, 0, 0, s, 0, 0);
const leave = () => {
  g.fushiLookupLeaveHover();
  g.fushiLookupFlushVisualWork();
};
const res = [];
const t = (n, want) => res.push([n, vis(), want]);
rep(e, 1, true);
t('点击', '1+1');
g.fushiLookupHandOffCard(0, 5);
t('直连帧', '0+5');
rep(e, 1, false);
t('同字移动', '0+5');
rep(e, 3, false);
t('词内移动', '0+5');
rep(e, 6, false);
t('词外悬停', '6+1');
rep(e, 2, false);
t('回到词内', '0+5');
rep(e, 6, false);
leave();
t('离开台词', '0+5');
leave();
t('再次离开', '0+5');
g.fushiLookupSuppressForCapture(9);
t('截图抑制', '-');
g.fushiLookupHandOffCard(0, 5);
t('截图后恢复', '0+5');
g.fushiLookupClearEntryBinding(e);
g.fushiLookupFlushVisualWork();
t('renderer 重建', '-');
const e2 = mk(e.line);
rep(e2, 2, false);
t('同句新 renderer', '0+5');
g.fushiLookupDismiss();
t('收卡', '-');
rep(e2, 2, false);
t('收卡后悬停', '2+1');
leave();
t('收卡后离开', '-');
rep(e2, 1, true);
rep(e2, 3, false);
g.fushiLookupHandOffCard(0, 5);
t('呈现前鼠标已挪', '0+5');
rep(f, 1, true);
t('点另一行', '1+1');
leave();
t('无结果离开', '-');
const bad = res.filter((r) => r[1] !== r[2]);
for (const r of bad) console.error(`${r[0]}: 画着 ${r[1]}，应为 ${r[2]}`);
console.log(`${res.length - bad.length}/${res.length} steps ok`);
process.exit(bad.length ? 1 : 0);
