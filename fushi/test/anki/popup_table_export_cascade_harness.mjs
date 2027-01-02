// 词典表格写进 Anki 卡片后的层叠结果（#6284 / #6394 审查）：真 Chrome 里跑生产 dict-media.js /
// popup.js 的三条导出路径，把产出的字段 HTML 放进一张没有我们样式表的空白卡片，读计算样式。
// 词典自己的 CSS 必须赢过表格默认外观；词典没写时默认外观在；窄卡片上表格在自己的容器里横滚。
//
// 运行：node fushi/test/anki/popup_table_export_cascade_harness.mjs
import assert from 'node:assert/strict';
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
const read = (name) => fs.readFileSync(path.join(popupDir, name), 'utf8').replace(/<\/script/gi, '<\\/script');

const page = `<!doctype html><html><head><meta charset="utf-8"></head><body>
<div id="entries-container"></div><div id="card" style="width:200px"></div>
<script>window.flutter_inappwebview = { callHandler() { return Promise.resolve(null); } };</script>
<script>${read('dict-media.js')}</script>
<script>${read('selection.js')}</script>
<script>${read('popup.js')}</script>
</body></html>`;

const DICT_CSS = 'td{border:none;padding:0;vertical-align:bottom} th{font-weight:normal} table{border-collapse:separate}';
const ROWS = '<thead><tr><th>見出し</th><th>例</th></tr></thead>' +
  '<tbody><tr><td>甲</td><td>乙</td></tr></tbody>';
const HTML_TABLE = `<table class="nlt">${ROWS}</table>`;
const GLOSS_TABLE = '<div class="gloss-sc-table-container"><table class="gloss-sc-table">' +
  ROWS.replace(/<(thead|th|td)>/g, '<$1 class="gloss-sc-$1">') + '</table></div>';

// 每个用例：html 是产出字段的表达式，返回卡片上 table / th / td 的计算样式。
const probe = (setup, html) => `(() => {
  window.embedMedia = false;
  ${setup}
  const card = document.getElementById('card');
  card.innerHTML = ${html};
  const look = (sel) => {
    const cs = getComputedStyle(card.querySelector(sel));
    return { border: cs.borderTopStyle, padding: cs.paddingTop, weight: cs.fontWeight, valign: cs.verticalAlign };
  };
  const table = card.querySelector('table');
  const box = table.parentElement;
  return { th: look('th'), td: look('td'), collapse: getComputedStyle(table).borderCollapse,
    boxWidth: box.getBoundingClientRect().width, cardOverflow: card.scrollWidth - card.clientWidth,
    boxOverflow: box.scrollWidth - box.clientWidth };
})()`;
const entrySetup = (css, table) => `window.dictionaryStyles = ${JSON.stringify({ 辞典: css })};
  window.lookupEntries = [{ expression: 'x', reading: '', frequencies: [], pitches: [], glossaries: [
    { dictionary: '辞典', definitionTags: '', termTags: '', content: ${JSON.stringify(table)} }] }];`;
const selectionSetup = (css, table) => `window.dictionaryStyles = ${JSON.stringify({ 辞典: css })};
  const tpl = document.createElement('template'); tpl.innerHTML = ${JSON.stringify(table)};`;
const SELECTION = "serializeSelectionHtml([{ fragment: tpl.content, dictName: '辞典' }])";

const DEFAULT = { border: 'solid', weight: '700', valign: 'top' };
const pick = ({ border, weight, valign }) => ({ border, weight, valign });

const cases = [];
for (const [name, setup, html, table] of [
  ['{glossary} HTML/MDX', entrySetup, 'constructGlossaryHtml(0)', HTML_TABLE],
  ['{single-glossary} HTML/MDX', entrySetup, "constructSingleGlossaryHtml(0)['辞典']", HTML_TABLE],
  ['{popup-selection-html} structured', selectionSetup, SELECTION, GLOSS_TABLE],
]) {
  cases.push([`${name}：词典 CSS 覆盖默认外观`, probe(setup(DICT_CSS, table), html), (r) => {
    assert.deepEqual({ border: r.td.border, padding: r.td.padding, valign: r.td.valign },
      { border: 'none', padding: '0px', valign: 'bottom' });
    assert.equal(r.th.weight, '400');
    assert.equal(r.collapse, 'separate');
  }]);
  cases.push([`${name}：词典没写时有默认外观`, probe(setup('', table), html), (r) => {
    assert.deepEqual(pick(r.th), DEFAULT);
    assert.deepEqual(pick(r.td), { ...DEFAULT, weight: '400' });
    assert.notEqual(r.td.padding, '0px');
    assert.equal(r.collapse, 'collapse');
  }]);
}
// 弹窗里 HTML/MDX 表格没有默认边框（popup.css 只给 .gloss-sc-*），选中进卡也不该多出来。
cases.push(['{popup-selection-html} HTML/MDX：与弹窗一样没有默认边框',
  probe(selectionSetup('', HTML_TABLE), SELECTION), (r) => assert.equal(r.td.border, 'none')]);
// 默认外观只认 HTML/MDX 表格自己的容器，不碰同一张卡片上别的表格。
cases.push(['默认外观不波及卡片上别的表格', `(() => {
  ${entrySetup('', HTML_TABLE)}
  const card = document.getElementById('card');
  card.innerHTML = '<table id="other"><tr><td>x</td></tr></table>' + constructGlossaryHtml(0);
  return getComputedStyle(card.querySelector('#other td')).borderTopStyle;
})()`, (r) => assert.equal(r, 'none')]);
// 宽度护栏：撑不下的表格在自己的容器里横滚，不撑宽卡片。
const WIDE = HTML_TABLE.replace('<td>甲</td>', '<td><div style="width:600px">甲</div></td>');
cases.push(['窄卡片：表格在容器里横滚', probe(entrySetup(DICT_CSS, WIDE), 'constructGlossaryHtml(0)'), (r) => {
  assert.equal(r.cardOverflow, 0);
  assert.ok(r.boxOverflow > 300 && r.boxWidth <= 200, JSON.stringify(r));
}]);

const driver = await launchChromeDriver();
let failed = 0;
try {
  for (const [name, expression, check] of cases) {
    try {
      check(await driver.evalOnPage(page, expression));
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
console.log(`PASS popup table export cascade (${cases.length} scenarios)`);
