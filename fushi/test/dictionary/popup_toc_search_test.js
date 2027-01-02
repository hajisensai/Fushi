// 查词弹窗「目录 + 内容内搜索」（popup.js 文件末那一段）的行为测试。
//
// 用 Node 真执行 popup.js（vm + 假 DOM，见 ../pages/_popup_dom_host.js），断言：
//   1. 目录三种来源按顺序取：① 结构化词条的词性标签 ② 词典自带锚点 / 内部链接
//      ③ 排版推测（编号 + 加粗 / 着色标签、全大写分类归组计数、独立小标题、有序列表）；
//      推不出就是空目录，不硬造。
//   2. 和原句有关（黄点）：deinflectionTrace 的英文原文说明给出原形词性 → 同词性节点；
//      原句里出现的加粗短语 → 所在义项；默认选中短语命中优先。
//   3. 搜索：大小写不敏感子串、各本词典命中数、范围三档（整个弹窗 / 某词条 / 某本词典）
//      的计数与 n / m、范围外标记、「只看命中」折叠与点开、Esc 关闭后清干净；
//      CSS Custom Highlight 可用时走 ::highlight，user-select:none 的命中退回 <mark>。
//
// 配对驱动：popup_toc_search_guard_test.dart（flutter test 只跑 .dart）。

const assert = require('assert');
const { loadPopup, dispatch } = require('../pages/_popup_dom_host.js');

// ---------- 假 DOM 构造 ----------
let sb = null;

function txt(value) {
  const node = sb.document.createTextNode(value);
  node.splitText = function (offset) {
    if (offset < 0 || offset > this.textContent.length) {
      throw new RangeError('IndexSizeError: splitText offset out of range');
    }
    const rest = sb.document.createTextNode(this.textContent.slice(offset));
    rest.splitText = node.splitText;
    this.textContent = this.textContent.slice(0, offset);
    const parent = this.parentNode;
    if (parent) parent.insertBefore(rest, this.nextSibling);
    return rest;
  };
  return node;
}

// h('div', { id, class, attrs, color, bold, display, userSelect }, ...children)
function h(tag, props, ...children) {
  const node = sb.document.createElement(tag);
  const p = props || {};
  if (p.id) { node.id = p.id; node.setAttribute('id', p.id); }
  if (p.class) node.className = p.class;
  for (const [k, v] of Object.entries(p.attrs || {})) node.setAttribute(k, v);
  if (p.color) node._fakeColor = p.color;
  if (p.bold) node._fakeWeight = '700';
  if (p.display) node._fakeDisplay = p.display;
  if (p.userSelect) node._fakeUserSelect = p.userSelect;
  for (const c of children) node.appendChild(typeof c === 'string' ? txt(c) : c);
  return node;
}

function fakeComputedStyle(node) {
  let color = '';
  for (let n = node; n && !color; n = n.parentNode) color = n._fakeColor || '';
  return {
    display: node._fakeDisplay || '',
    fontWeight: node._fakeWeight || '',
    color: color || 'rgb(0, 0, 0)',
    userSelect: node._fakeUserSelect || '',
    webkitUserSelect: node._fakeUserSelect || '',
    getPropertyValue(name) { return name === '--dict-columns' ? '1' : ''; },
  };
}

function load(extraGlobals, opts) {
  sb = loadPopup({
    globals: Object.assign({ getComputedStyle: fakeComputedStyle }, extraGlobals || {}),
    exports: [
      'buildBody: __fushiTocBuildBody,',
      'applyContext: __fushiTocApplyContext,',
      'defaultNode: __fushiTocDefaultNode,',
      'phraseMatches: __fushiTocPhraseMatches,',
      'lookupPos: __fushiTocLookupPos,',
      'blocks: __fushiTocBlocks,',
      'tocOf: __fushiTocOf,',
      'scanner: __fushiTocScanner,',
      'findOpen: __fushiFindOpen,',
      'findClose: __fushiFindClose,',
      'findState: () => __fushiFind,',
      'findQuery: (q) => { __fushiFind.query = q; __fushiFindRun({ fromStart: true }); },',
      'findMode: (m) => { __fushiFind.mode = m; __fushiFindApplyFolds(); },',
      'findStep: __fushiFindStep,',
      'findScopeCount: __fushiFindScopeCount,',
      'tocReset: __fushiTocReset,',
      'tocSchedule: __fushiTocSchedule,',
      'tipWithKey: __fushiTocTipWithKey,',
      'keyHint: __fushiTocKeyHint,',
    ].join('\n'),
  });
  if (!(opts && opts.keepDefaultDisabled)) {
    sb.window.__fushiTocFeatureEnabled = true;
  }
  return sb.window.__test;
}

// vm 沙盒里造的数组与本 realm 的原型不同：先过一遍 JSON 再比。
const eq = (a, b, msg) => assert.deepStrictEqual(JSON.parse(JSON.stringify(a)), b, msg);
const labels = (nodes) => nodes.map((n) => n.label);

// ---------- 1. 目录来源 ----------
function testTagsSource() {
  const api = load();
  const body = h('div', { attrs: { 'data-dictionary': 'JMdict' } });
  const items = [];
  ['n', 'n', 'vt', 'vt'].forEach((tag, i) => {
    body.appendChild(h('li', {}, h('div', { class: 'glossary-content', attrs: { 'data-fushi-gloss': String(i) } }, 'meaning ' + i)));
    items.push({ glossaryIndex: i, definitionTags: tag });
  });
  for (const c of body.querySelectorAll('.glossary-content')) c.dataset.fushiGloss = c.getAttribute('data-fushi-gloss');
  body.__fushiTocItems = items;
  const toc = api.buildBody(body);
  assert.strictEqual(toc.source, 'tags');
  eq(labels(toc.nodes), ['n', 'vt']);
  eq(toc.nodes.map((n) => n.pos), ['noun', 'verb']);
  eq(toc.nodes.map((n) => n.children.length), [2, 2]);
  assert.strictEqual(toc.flat.length, 6, 'flat = 2 groups + 4 senses');

  // 没有词性标签（全是 ★ 这类非词性标签）：不算来源 ①，往后退。
  const plain = h('div', {}, h('div', { class: 'glossary-content', attrs: { 'data-fushi-gloss': '0' } }, 'a'),
    h('div', { class: 'glossary-content', attrs: { 'data-fushi-gloss': '1' } }, 'b'));
  plain.__fushiTocItems = [{ glossaryIndex: 0, definitionTags: '★' }, { glossaryIndex: 1, definitionTags: '★' }];
  assert.strictEqual(api.buildBody(plain).source, '', 'no POS tags, no layout → no structure');
}

function testAnchorsSource() {
  const api = load();
  const body = h('div', {},
    h('div', { class: 'nav' },
      h('a', { attrs: { href: 'entry://#s1' } }, '1 position'),
      ' ',
      h('a', { attrs: { href: '#s2' } }, '2 arrange')),
    h('div', { id: 's1' }, 'the position where something is'),
    h('div', { id: 's2' }, 'to arrange things'),
    h('span', { id: 'unlinked' }, 'ids without links do not count'));
  const toc = api.buildBody(body);
  assert.strictEqual(toc.source, 'anchors');
  eq(labels(toc.nodes), ['1 position', '2 arrange']);
  assert.strictEqual(toc.nodes[0].el.id, 's1');

  // 没有内部链接：只认 <a name> 空锚点，标签取它所在块的行首。
  const named = h('div', {},
    h('div', {}, h('a', { attrs: { name: 'v' } }), 'VERB uses'),
    h('div', {}, h('a', { attrs: { name: 'n' } }), 'NOUN uses'));
  const toc2 = api.buildBody(named);
  assert.strictEqual(toc2.source, 'anchors');
  eq(labels(toc2.nodes), ['VERB uses', 'NOUN uses']);
}

// LDOCE 形态：词头行（加粗词头 + 着色词性）下面挂「编号 + 加粗标签 + 释义」。
function ldoceBody() {
  return h('div', { attrs: { 'data-dictionary': 'LDOCE5++' } },
    h('div', { class: 'hw' }, h('b', { bold: true }, 'place¹'), ' ', h('span', { color: 'green' }, 'noun')),
    h('div', { class: 'sense' }, h('span', {}, '1'), ' ', h('span', { color: 'blue', bold: true }, 'position'),
      ' the position where something is or happens'),
    h('div', { class: 'sense' }, '2 ', h('b', { bold: true }, 'area'), ' a particular area of a city',
      h('div', { class: 'ex' }, h('b', { bold: true }, 'in place of'), ' instead of someone or something')),
    // 同形词编号用 <sup>（LDOCE 的真实写法）：目录读作上标「²」。
    h('div', { class: 'hw' }, h('b', { bold: true }, 'place', h('sup', {}, '2')), ' ', h('span', { color: 'green' }, 'verb')),
    h('div', { class: 'sense' }, '1 ', h('b', { bold: true }, 'put'), ' to put something somewhere carefully'),
    h('div', { class: 'sense' }, '2 ', h('b', { bold: true }, 'arrange'), ' to arrange for something to happen'));
}

function testLayoutSource() {
  const api = load();
  const toc = api.buildBody(ldoceBody());
  assert.strictEqual(toc.source, 'layout');
  eq(labels(toc.nodes), ['place¹ noun', 'place² verb']);
  eq(toc.nodes.map((n) => n.pos), ['noun', 'verb']);
  eq(labels(toc.nodes[0].children), ['1 position', '2 area']);
  eq(labels(toc.nodes[1].children), ['1 put', '2 arrange']);
  eq(toc.nodes.map((n) => n.count), [2, 2]);
  // flat 按文档序：组在前、子在后。
  eq(labels(toc.flat), ['place¹ noun', '1 position', '2 area', 'place² verb', '1 put', '2 arrange']);
}

// COBUILD 形态：编号 + 全大写语法标签，按出现的标签归组并计数。
function testCapsCategories() {
  const api = load();
  const body = h('div', {},
    h('div', {}, '1 N-COUNT A ', h('b', { bold: true }, 'place'), ' is any point, building, area, town, or country.'),
    h('div', {}, '2 N-COUNT A place is the position where something belongs.'),
    h('div', {}, '3 VERB If you place something somewhere, you put it there.'),
    h('div', {}, '4 PHRASE If something takes place, it happens.'));
  const toc = api.buildBody(body);
  assert.strictEqual(toc.source, 'layout');
  eq(labels(toc.nodes), ['N-COUNT', 'VERB', 'PHRASE']);
  eq(toc.nodes.map((n) => n.count), [2, 1, 1]);
  eq(toc.nodes.map((n) => n.pos), ['noun', 'verb', '']);
  assert.ok(toc.nodes.every((n) => n.category === true));
  // 句中加粗的词头不是义项标签：标签取分类标签之后的正文开头。
  assert.strictEqual(toc.nodes[0].children[0].label, '1 A place is any point, building, are…');
}

function testHeadingsAndLists() {
  const api = load();
  // 方括号小标题独立成行。
  const brackets = h('div', {},
    h('div', {}, '【文法】'), h('div', {}, '動詞の連用形に付く。'),
    h('div', {}, '【類語】'), h('div', {}, '置く・据える'));
  const t1 = api.buildBody(brackets);
  assert.strictEqual(t1.source, 'layout');
  eq(labels(t1.nodes), ['【文法】', '【類語】']);

  // 顶层有序列表（编号由 CSS 画）：按项序编号。
  const ol = h('div', {}, h('ol', {},
    h('li', {}, 'first meaning of the word'),
    h('li', {}, 'second meaning of the word'),
    h('li', {}, 'third meaning of the word')));
  const t2 = api.buildBody(ol);
  assert.strictEqual(t2.source, 'layout');
  eq(labels(t2.nodes), ['1 first meaning of the word', '2 second meaning of the word', '3 third meaning of the word']);

  // 推不出来：只有一段正文 → 空目录（只显示词典名那一级），不硬造。
  const flat = h('div', {}, h('p', {}, 'A single paragraph of explanation with no structure at all.'));
  const t3 = api.buildBody(flat);
  assert.strictEqual(t3.source, '');
  assert.strictEqual(t3.nodes.length, 0);
}

// ---------- 2. 黄点 ----------
function testContext() {
  const api = load();
  const pos = api.lookupPos({ deinflectionTrace: [{ name: '三单', description: '动词第三人称单数', sourceDescription: 'Third person singular present tense of a verb' }] });
  assert.strictEqual(pos, 'verb');
  assert.strictEqual(api.lookupPos({ deinflectionTrace: [{ name: 'plural', description: 'Plural form of a noun' }] }), 'noun',
    'old hosts without sourceDescription fall back to description');
  assert.strictEqual(api.lookupPos({ deinflectionTrace: [] }), '');

  const toc = api.buildBody(ldoceBody());
  api.applyContext(toc, { pos: 'verb', sentence: '', forms: ['place', 'places'] });
  eq(toc.flat.filter((n) => n.ctx).map((n) => n.label), ['place² verb']);
  assert.strictEqual(api.defaultNode(toc).label, 'place² verb');

  api.applyContext(toc, { pos: 'verb', sentence: 'she went in place of her brother.', forms: ['place'] });
  const ctx = toc.flat.filter((n) => n.ctx).map((n) => n.label);
  eq(ctx, ['2 area', 'place² verb']);
  assert.strictEqual(api.defaultNode(toc).label, '2 area', 'phrase hit beats POS hit');
  assert.strictEqual(toc.nodes[0].ctxChild, true);

  // 短语比对：占位成分切段、词头认屈折形、词边界、单词 / 词头本身不算。
  assert.ok(api.phraseMatches('take place', 'the meeting took place yesterday', ['take', 'took']));
  assert.ok(!api.phraseMatches('take place', 'the meeting took place yesterday', ['take']));
  assert.ok(api.phraseMatches('put sb in their place', 'he put her in her place', ['put']) === false,
    'parts must appear in order with exact words except the headword');
  assert.ok(api.phraseMatches('put sb in place', 'he put the chairs in place', ['put']));
  assert.ok(!api.phraseMatches('in place', 'the workplace is open', ['place']), 'word boundary');
  assert.ok(!api.phraseMatches('place', 'in place of', ['place']), 'single word is not a phrase');
  assert.ok(api.phraseMatches('手を置く', '机に手を置く', ['置く']));
}

// ---------- 3. 搜索 ----------
function buildEntries() {
  const container = h('div', { id: 'entries-container' });
  sb.document.body.appendChild(container);
  const entry = (idx, dicts) => {
    const entryEl = h('div', { class: 'entry' });
    entryEl.dataset.fushiEntryIdx = String(idx);
    const body = h('div', { class: 'category-body' });
    for (const [name, content] of dicts) {
      const details = h('details', { class: 'glossary-group' },
        h('summary', { class: 'dict-label' }, h('span', { class: 'dict-name' }, name)));
      details.open = true;
      const wrapper = h('div', { attrs: { 'data-dictionary': name } }, ...content);
      details.appendChild(wrapper);
      body.appendChild(details);
    }
    entryEl.appendChild(h('div', { class: 'glossary-section' }, body));
    container.appendChild(entryEl);
  };
  entry(0, [
    ['LDOCE', [
      h('div', {}, '1 position: the Place where something is or happens, a place to stay'),
      h('div', {}, '2 area: a particular area of a city that has nothing relevant at all'),
      h('div', {}, '3 home: the house or flat where someone lives, a nice place'),
    ]],
    ['COBUILD', [
      h('div', {}, '1 N-COUNT A place is any point, building, area, town, or country.'),
      h('div', {}, '2 N-COUNT Something that is somewhere else entirely, nothing to see here.'),
      h('div', {}, '3 VERB If you put something somewhere, you lay it there carefully.'),
    ]],
  ]);
  entry(1, [
    ['LDOCE', [h('div', {}, 'placement: the act of putting someone in a job or school')],
    ],
  ]);
  sb.window.lookupEntries = [{ expression: 'place', deinflectionTrace: [] }, { expression: 'placement', deinflectionTrace: [] }];
  return container;
}

function testFindScopesAndCounts() {
  const highlights = new Map();
  class FakeHighlight { constructor(...ranges) { this.ranges = ranges; } }
  const api = load({
    CSS: { highlights: { set(k, v) { highlights.set(k, v); }, delete(k) { highlights.delete(k); } } },
    Highlight: FakeHighlight,
  });
  sb.document.createRange = () => ({
    setStart(n, o) { this.sn = n; this.so = o; },
    setEnd(n, o) { this.en = n; this.eo = o; },
    getBoundingClientRect() { return { top: 10, bottom: 20, left: 0, right: 10, width: 10, height: 10 }; },
  });
  buildEntries();

  // 从「在本词典中搜索」进入：范围 = 词条 0 的 COBUILD。
  assert.strictEqual(api.findOpen({ kind: 'dict', entryIdx: 0, dictName: 'COBUILD' }), true);
  api.findQuery('PLACE');
  const find = api.findState();
  const byKey = new Map(find.blocks.map((b) => [b.entryIdx + ':' + b.dictName, b]));
  assert.strictEqual(byKey.get('0:LDOCE').hitCount, 3, 'case-insensitive substring');
  assert.strictEqual(byKey.get('0:COBUILD').hitCount, 1);
  assert.strictEqual(byKey.get('1:LDOCE').hitCount, 1, 'substring hits inside longer words too');
  assert.strictEqual(find.hits.length, 5);
  assert.strictEqual(find.countEl.textContent, '1 / 1', 'counter counts only the scope');
  assert.strictEqual(find.hits[find.index].block.dictName, 'COBUILD');
  assert.strictEqual(api.findScopeCount({ kind: 'all' }), 5);
  assert.strictEqual(api.findScopeCount({ kind: 'entry', entryIdx: 0 }), 4);
  assert.strictEqual(api.findScopeCount({ kind: 'dict', entryIdx: 1, dictName: 'LDOCE' }), 1);
  // 范围外的栏变暗，但标题行仍显示自己的命中数。
  assert.ok(byKey.get('0:LDOCE').groupEl.classList.contains('fushi-find-out'));
  assert.ok(!byKey.get('0:COBUILD').groupEl.classList.contains('fushi-find-out'));
  const badge = byKey.get('0:LDOCE').summaryEl.querySelector('.fushi-find-count');
  assert.ok(badge && /3/.test(badge.textContent) && /Not in scope/.test(badge.textContent), badge && badge.textContent);
  // ::highlight：当前命中单独一层，其余在另一层。
  assert.ok(highlights.has('fushi-find-current'));
  assert.strictEqual(highlights.get('fushi-find').ranges.length, 4);

  // 换到整个弹窗：n / m 跟着变，Enter 在范围内循环。
  find.scope = { kind: 'all' };
  api.findQuery('place');
  assert.strictEqual(find.countEl.textContent, '1 / 5');
  api.findStep(-1);
  assert.strictEqual(find.countEl.textContent, '5 / 5', 'Shift+Enter wraps to the last match');
  assert.ok(!byKey.get('0:LDOCE').groupEl.classList.contains('fushi-find-out'));

  // 无命中。
  api.findQuery('zzzz');
  assert.strictEqual(find.countEl.textContent, 'No matches');
  assert.ok(find.bar.classList.contains('is-empty'));
}

function testFoldAndClose() {
  const api = load();
  const container = buildEntries();
  api.findOpen({ kind: 'entry', entryIdx: 0 });
  api.findQuery('place');
  api.findMode('hits');
  const find = api.findState();
  const cobuild = find.blocks.find((b) => b.entryIdx === 0 && b.dictName === 'COBUILD');
  const ldoce = find.blocks.find((b) => b.entryIdx === 0 && b.dictName === 'LDOCE');
  // COBUILD 里 2、3 两个义项没命中 → 合成一行虚线提示；LDOCE 第 2 义项单独一行。
  const folds = cobuild.bodyEl.querySelectorAll('.fushi-find-fold');
  assert.strictEqual(folds.length, 1);
  assert.strictEqual(folds[0].textContent, '2 sections without matches');
  assert.strictEqual(cobuild.bodyEl.querySelectorAll('.fushi-find-folded').length, 2);
  assert.strictEqual(ldoce.bodyEl.querySelectorAll('.fushi-find-fold').length, 1);
  assert.strictEqual(ldoce.bodyEl.querySelectorAll('.fushi-find-folded').length, 1);
  // 范围外（词条 1）不折。
  const other = find.blocks.find((b) => b.entryIdx === 1);
  assert.strictEqual(other.bodyEl.querySelectorAll('.fushi-find-fold').length, 0);

  // 点开虚线行：恢复原块、占位消失。
  dispatch(folds[0], 'click', { preventDefault() {}, stopPropagation() {} });
  assert.strictEqual(cobuild.bodyEl.querySelectorAll('.fushi-find-fold').length, 0);
  assert.strictEqual(cobuild.bodyEl.querySelectorAll('.fushi-find-folded').length, 0);

  // 不支持 ::highlight 的宿主（这里没有 CSS）：命中包 <mark>，当前那处加 is-current。
  const marks = container.querySelectorAll('mark.fushi-find-mark');
  assert.strictEqual(marks.length, 5, 'out-of-scope hits stay painted (dimmed column still shows them)');
  assert.strictEqual(container.querySelectorAll('mark.is-current').length, 1);
  for (const mark of marks) {
    assert.strictEqual(mark.textContent.toLowerCase(), 'place', 'every wrapped <mark> must match the query text');
  }

  // Esc：关闭，折叠 / 标记 / 计数徽章 / 变暗全部清掉，正文文字原样。
  const before = ldoce.bodyEl.textContent;
  dispatch(find.input, 'keydown', { key: 'Escape', preventDefault() {}, stopPropagation() {} });
  assert.strictEqual(api.findState(), null);
  assert.strictEqual(container.querySelectorAll('mark').length, 0);
  assert.strictEqual(container.querySelectorAll('.fushi-find-fold').length, 0);
  assert.strictEqual(container.querySelectorAll('.fushi-find-folded').length, 0);
  assert.strictEqual(container.querySelectorAll('.fushi-find-count').length, 0);
  assert.strictEqual(container.querySelectorAll('.fushi-find-out').length, 0);
  assert.strictEqual(ldoce.bodyEl.textContent, before.replace('2 sections without matches', '').replace('1 sections without matches', ''));
  assert.strictEqual(sb.window.__fushiPopupModalDepth, 0);
}

// user-select:none 的命中：即便支持 ::highlight，也退回 <mark>（WebKit 不画，BUG-2607）。
function testUserSelectNoneFallsBackToMark() {
  const highlights = new Map();
  const api = load({
    CSS: { highlights: { set(k, v) { highlights.set(k, v); }, delete(k) { highlights.delete(k); } } },
    Highlight: class { constructor(...r) { this.ranges = r; } },
  });
  sb.document.createRange = () => ({ setStart() {}, setEnd() {}, getBoundingClientRect() { return null; } });
  const container = h('div', { id: 'entries-container' });
  sb.document.body.appendChild(container);
  const entryEl = h('div', { class: 'entry' });
  entryEl.dataset.fushiEntryIdx = '0';
  const details = h('details', { class: 'glossary-group' }, h('summary', {}, h('span', { class: 'dict-name' }, 'D')));
  details.appendChild(h('div', { attrs: { 'data-dictionary': 'D' } },
    h('div', { userSelect: 'none' }, 'locked place'),
    h('div', {}, 'free place')));
  entryEl.appendChild(h('div', { class: 'glossary-section' }, h('div', { class: 'category-body' }, details)));
  container.appendChild(entryEl);
  sb.window.lookupEntries = [{ expression: 'place' }];
  api.findOpen({ kind: 'all' });
  api.findQuery('place');
  assert.strictEqual(container.querySelectorAll('mark.fushi-find-mark').length, 1, 'only the user-select:none hit is wrapped');
  const ranges = (highlights.get('fushi-find') ? highlights.get('fushi-find').ranges.length : 0) +
    (highlights.get('fushi-find-current') ? highlights.get('fushi-find-current').ranges.length : 0);
  assert.strictEqual(ranges, 1, 'the other hit is painted with ::highlight');
}

// BUG-6257：同一文本节点内多处命中走 <mark> 时从后往前 splitText（不抛 IndexSizeError），
// 且 start === 0 包进 <mark> 后 keepPosition 关闭仍能回退到连通的宿主元素。
function testMultipleMarksInSameTextNodeAndCloseAnchor() {
  const highlights = new Map();
  const api = load({
    CSS: { highlights: { set(k, v) { highlights.set(k, v); }, delete(k) { highlights.delete(k); } } },
    Highlight: class { constructor(...r) { this.ranges = r; } },
  });
  sb.document.createRange = () => ({ setStart() {}, setEnd() {}, getBoundingClientRect() { return null; } });
  const container = h('div', { id: 'entries-container' });
  sb.document.body.appendChild(container);
  const entryEl = h('div', { class: 'entry' });
  entryEl.dataset.fushiEntryIdx = '0';
  const details = h('details', { class: 'glossary-group' }, h('summary', {}, h('span', { class: 'dict-name' }, 'D')));
  const lockedRow = h('div', { userSelect: 'none' }, 'Place one and another place here');
  const spanLocked = h('span', { userSelect: 'none' }, 'pl');
  const sharedText = txt('ace and place');
  const mixedRow = h('div', {}, spanLocked, sharedText);
  details.appendChild(h('div', { attrs: { 'data-dictionary': 'D' } }, lockedRow, mixedRow));
  entryEl.appendChild(h('div', { class: 'glossary-section' }, h('div', { class: 'category-body' }, details)));
  container.appendChild(entryEl);
  sb.window.lookupEntries = [{ expression: 'place' }];

  // 监测 __fushiFindClose({ keepPosition: true }) 是否对连通的 lockedRow 触发滚动定位。
  let scrolledEl = null;
  lockedRow.getBoundingClientRect = () => {
    scrolledEl = lockedRow;
    return { top: 200, bottom: 220, left: 0, right: 100, width: 100, height: 20 };
  };
  Object.defineProperty(lockedRow, 'isConnected', {
    get() { return !!this.parentNode; },
    configurable: true,
  });

  api.findOpen({ kind: 'all' });
  api.findQuery('place');
  const lockedMarks = lockedRow.querySelectorAll('mark.fushi-find-mark');
  assert.strictEqual(lockedMarks.length, 2, 'both hits in same user-select:none text node are wrapped');
  eq(Array.from(lockedMarks).map((m) => m.textContent.toLowerCase()), ['place', 'place']);
  // 跨节点命中（首段 user-select:none、尾段普通节点）与同普通节点里的第 2 处命中一起走 <mark>，
  // 不给被 splitText 切开的节点留下失效 Range。
  const mixedMarks = mixedRow.querySelectorAll('mark.fushi-find-mark');
  assert.strictEqual(mixedMarks.length, 3, 'cross-node hit (2 marks) + sibling hit on shared node (1 mark)');
  eq(Array.from(mixedMarks).map((m) => m.textContent.toLowerCase()), ['pl', 'ace', 'place']);
  assert.strictEqual(highlights.get('fushi-find') ? highlights.get('fushi-find').ranges.length : 0, 0);

  // 切到下一处再切回 start === 0 的第 1 处，再 keepPosition 关闭。
  api.findStep(1);
  assert.ok(lockedMarks[1].classList.contains('is-current'));
  api.findStep(-1);
  assert.ok(lockedMarks[0].classList.contains('is-current'));
  scrolledEl = null;
  api.findClose({ keepPosition: true });
  assert.strictEqual(container.querySelectorAll('mark').length, 0);
  assert.strictEqual(lockedRow.textContent, 'Place one and another place here');
  assert.strictEqual(scrolledEl, lockedRow, 'keepPosition close climbs out of <mark> to the connected host element');
}

// 目录登记：词条块经 data-fushi-entry-idx 找回词条，标题行插入目录按钮。
function testBlocksAndButton() {
  const api = load();
  const container = buildEntries();
  const blocks = api.blocks();
  assert.strictEqual(blocks.length, 3);
  eq(blocks.map((b) => b.term), ['place', 'place', 'placement']);
  const toc = api.tocOf(blocks[1]);
  assert.strictEqual(toc.source, 'layout');
  assert.ok(blocks[1].summaryEl.querySelector('.fushi-toc-button'), 'contents button is added to the dictionary title row');
  // 切设计系统时 __fushiRefreshIcons 只重画带 data-icon 的按钮。
  assert.strictEqual(blocks[1].summaryEl.querySelector('.fushi-toc-button').dataset.icon, 'toc');
  assert.strictEqual(api.tocOf(blocks[1]), toc, 'built once per block');
  // 推不出结构的那本不加目录按钮。
  const toc2 = api.tocOf(blocks[2]);
  assert.strictEqual(toc2.nodes.length, 0);
  assert.strictEqual(blocks[2].summaryEl.querySelector('.fushi-toc-button'), null);
  api.tocReset();
  assert.ok(container);
}

// 变形匹配：正文词形去重后一批问宿主（popupLemmas），按「查询词原形 ∩ 正文词元原形」命中，
// 高亮落在真实词形整词上；宿主给不出时只做子串匹配。
async function testLemmaMatching() {
  const api = load();
  const container = h('div', { id: 'entries-container' });
  sb.document.body.appendChild(container);
  const entryEl = h('div', { class: 'entry' });
  entryEl.dataset.fushiEntryIdx = '0';
  const body = h('div', { class: 'category-body' });
  const details = h('details', { class: 'glossary-group' },
    h('summary', { class: 'dict-label' }, h('span', { class: 'dict-name' }, 'D')));
  details.open = true;
  details.appendChild(h('div', { attrs: { 'data-dictionary': 'D' } },
    h('div', {}, 'She took it. It was taken away. Taking part. Takeaway food.'),
    h('div', {}, '猫がした。犬がする。')));
  body.appendChild(details);
  entryEl.appendChild(h('div', { class: 'glossary-section' }, body));
  container.appendChild(entryEl);
  sb.window.lookupEntries = [{ expression: 'take', deinflectionTrace: [] }];

  const LEMMAS = { took: 'take', taken: 'take', Taking: 'take', take: 'take', Takeaway: 'takeaway', She: 'she', it: 'it', It: 'it', was: 'be', away: 'away', part: 'part', Part: 'part', food: 'food', する: 'する' };
  const calls = [];
  sb.window.flutter_inappwebview = {
    callHandler(name, arg) {
      if (name !== 'popupLemmas') return Promise.resolve(false);
      calls.push(arg.texts.slice());
      const tokens = arg.texts.map((t) => {
        if (t === '猫がした') return [[0, 1, '猫'], [2, 2, 'する']];
        if (t === '犬がする') return [[0, 1, '犬'], [2, 2, 'する']];
        return LEMMAS[t] ? [[0, t.length, LEMMAS[t]]] : [];
      });
      return Promise.resolve({ tokens });
    },
  };
  const flush = () => new Promise((r) => setTimeout(r, 0));

  api.findOpen({ kind: 'all' });
  const find = api.findState();
  api.findQuery('take');
  // 原形还没回来：先给子串结果（taken / Takeaway 里的 take；taking 不含 take）。
  assert.strictEqual(find.hits.length, 2, 'substring first');
  assert.strictEqual(calls.length, 1, 'query and all body units go in ONE batch');
  assert.ok(calls[0].includes('take') && calls[0].includes('took') && calls[0].includes('猫がした'));
  assert.strictEqual(new Set(calls[0]).size, calls[0].length, 'units are deduplicated');
  await flush();
  const text = find.blocks[0].bodyEl.textContent;
  const words = find.hits.map((x) => text.slice(x.start, x.end));
  eq(words, ['took', 'taken', 'Taking', 'Take'], 'whole inflected forms are highlighted; Takeaway keeps a substring hit');
  assert.strictEqual(find.countEl.textContent.split(' / ')[1], '4');

  // 同一次弹窗里换查询词：正文单元已缓存，只补问查询词本身。
  api.findQuery('する');
  assert.strictEqual(calls.length, 2);
  eq(calls[1], ['する']);
  await flush();
  eq(find.hits.map((x) => text.slice(x.start, x.end)), ['した', 'する'], 'した matches する by lemma');

  // 宿主给不出（预览 / 旧 app）：只做子串，且本次弹窗不再问。
  api.tocReset();
  sb.window.flutter_inappwebview = { callHandler() { calls.push('x'); return Promise.resolve(null); } };
  api.findOpen({ kind: 'all' });
  const find2 = api.findState();
  api.findQuery('took');
  await flush();
  api.findQuery('taken');
  await flush();
  assert.strictEqual(calls.filter((c) => c === 'x').length, 1, 'gives up after one failed batch');
  assert.strictEqual(find2.hits.length, 1);
}

// 全部候选原形与短语（BUG-6226）：宿主每个词元回候选原形数组（saw → [saw, see]），命中判据是
// 「查询原形集合 ∩ 正文词元原形集合」；多词查询逐词还原，正文里按词序连续（中间只隔空白 /
// 连字符）且逐位相交才算短语命中，高亮从首词起点到末词终点。
async function testLemmaCandidatesAndPhrases() {
  const api = load();
  const container = h('div', { id: 'entries-container' });
  sb.document.body.appendChild(container);
  const entryEl = h('div', { class: 'entry' });
  entryEl.dataset.fushiEntryIdx = '0';
  const body = h('div', { class: 'category-body' });
  const details = h('details', { class: 'glossary-group' },
    h('summary', { class: 'dict-label' }, h('span', { class: 'dict-name' }, 'D')));
  details.open = true;
  details.appendChild(h('div', { attrs: { 'data-dictionary': 'D' } },
    h('div', {}, 'I saw it. The meeting took place. It took the place. Take-places now.')));
  body.appendChild(details);
  entryEl.appendChild(h('div', { class: 'glossary-section' }, body));
  container.appendChild(entryEl);
  sb.window.lookupEntries = [{ expression: 'see', deinflectionTrace: [] }];

  const LEMMAS = {
    I: ['i'], saw: ['saw', 'see'], see: ['see'], it: ['it'], It: ['it'], The: ['the'], the: ['the'],
    meeting: ['meeting', 'meet'], took: ['take'], take: ['take'], Take: ['take'], place: ['place'],
    places: ['place'], now: ['now'],
  };
  const calls = [];
  sb.window.flutter_inappwebview = {
    callHandler(name, arg) {
      if (name !== 'popupLemmas') return Promise.resolve(false);
      calls.push(arg.texts.slice());
      return Promise.resolve({
        tokens: arg.texts.map((t) => (LEMMAS[t] ? [[0, t.length, LEMMAS[t]]] : [])),
      });
    },
  };
  const flush = () => new Promise((r) => setTimeout(r, 0));

  api.findOpen({ kind: 'all' });
  const find = api.findState();
  api.findQuery('see');
  await flush();
  const text = find.blocks[0].bodyEl.textContent;
  const words = () => find.hits.map((x) => text.slice(x.start, x.end));
  eq(words(), ['saw'], 'see matches saw through its second candidate lemma');

  // 多词查询：查询词逐词交宿主还原（take、place 各自一个单元），不是整串一个。
  api.findQuery('take place');
  // place 已随正文问过（缓存），只补问 take。
  eq(calls[calls.length - 1], ['take'], 'query words are lemmatized one by one');
  assert.ok(!calls.some((c) => c.includes('take place')), 'the phrase is not sent as one unit');
  await flush();
  eq(words(), ['took place', 'Take-places'],
    'phrase hit spans first word start → last word end; a word in between (took the place) breaks it');

  // 单词查询行为不变：took 的原形 take 命中每个 take 词形。
  api.findQuery('take');
  await flush();
  eq(words(), ['took', 'took', 'Take']);
}

// 长词条分块渲染：搜索条开着时后续分块到齐（往已有词典块里追加），命中按新正文重算。
function testFindRerunsWhenChunksArrive() {
  const api = load();
  buildEntries();
  api.findOpen({ kind: 'all' });
  api.findQuery('place');
  const find = api.findState();
  const before = find.hits.length;
  const block = find.blocks[0];
  block.bodyEl.appendChild(h('div', {}, '4 a late chunk mentions place twice: place'));
  api.tocSchedule();
  assert.strictEqual(find.hits.length, before + 2, 'appended chunk text is searched after render completes');
  api.tocReset();
}

// 目录 / 搜索键的唯一消费者：app 内宿主注入 __fushiPopupKeyBindings = null（Dart 经分派计划
// 的弹窗覆盖层派发，键桥把按键交回 Flutter），JS 监听一下都不能动，否则同一次 T 开关两次；
// app 外查词窗 / 扩展（未注入 → 内置默认 T / Ctrl+F / ⌘F）由 JS 自己处理。
function testTocFindKeyOwnership() {
  const key = (k, mods, target) => Object.assign({
    key: k, ctrlKey: false, metaKey: false, altKey: false, shiftKey: false,
    isComposing: false, repeat: false, target: target || sb.document.body,
    defaultPrevented: false,
    preventDefault() { this.defaultPrevented = true; },
    stopPropagation() {},
  }, mods || {});
  const press = (ev) => { (sb.document.listeners.keydown || []).slice().forEach((fn) => fn(ev)); return ev; };

  // app 内：null → T / Ctrl+F 都不碰，留给 Dart。
  load();
  sb.window.__fushiPopupKeyBindings = null;
  buildEntries();
  let ev = press(key('t'));
  assert.ok(sb.window.__fushiTocDebug.menu() === null, 'host-owned: T must not toggle the TOC in JS');
  assert.strictEqual(ev.defaultPrevented, false);
  ev = press(key('f', { ctrlKey: true }));
  assert.ok(sb.window.__fushiTocDebug.find() === null, 'host-owned: Ctrl+F must not open find in JS');
  assert.strictEqual(sb.window.__fushiTocKeyListener, undefined, 'no second key listener for T / Ctrl+F');
  // Dart 走的统一执行体照常可用。
  assert.strictEqual(sb.window.fushiPopupRunAction('toc'), true);
  assert.ok(sb.window.__fushiTocDebug.menu(), 'runAction(toc) opens the contents menu');
  assert.strictEqual(sb.window.fushiPopupRunAction('toc'), true);
  assert.ok(sb.window.__fushiTocDebug.menu() === null, 'runAction(toc) closes it again');
  assert.strictEqual(sb.window.fushiPopupRunAction('find'), true);
  assert.ok(sb.window.__fushiTocDebug.find(), 'runAction(find) opens the search bar');
  sb.window.__test.findClose();

  // 扩展（未注入）：内置默认，T 开关目录、Ctrl+F / ⌘F 打开搜索；输入框里不抢。
  load();
  buildEntries();
  ev = press(key('t'));
  assert.ok(sb.window.__fushiTocDebug.menu(), 'default T opens the contents menu');
  assert.strictEqual(ev.defaultPrevented, true);
  press(key('t'));
  assert.ok(sb.window.__fushiTocDebug.menu(), 'menu open: keys belong to the menu, T does not close it here');
  sb.window.fushiPopupToggleToc();
  assert.ok(sb.window.__fushiTocDebug.menu() === null);
  const input = h('input', {});
  sb.document.body.appendChild(input);
  ev = press(key('t', {}, input));
  assert.ok(sb.window.__fushiTocDebug.menu() === null, 'typing T in a field is left alone');
  ev = press(key('f', { metaKey: true }));
  assert.ok(sb.window.__fushiTocDebug.find(), 'default ⌘F opens find');
  assert.strictEqual(ev.defaultPrevented, true);
  sb.window.__test.findClose();
  ev = press(key('f', { ctrlKey: true, shiftKey: true }));
  assert.ok(sb.window.__fushiTocDebug.find() === null, 'modifiers must match exactly');

  // app 外查词窗：用户改键后吃注入表；清空 = 关掉。
  load();
  sb.window.__fushiPopupKeyBindings = { mine: [], next: [], prev: [], audio: [], toc: [{ key: 'o', mods: [] }], find: [] };
  buildEntries();
  press(key('t'));
  assert.ok(sb.window.__fushiTocDebug.menu() === null, 'rebound: T no longer toggles');
  press(key('o'));
  assert.ok(sb.window.__fushiTocDebug.menu(), 'rebound key toggles the TOC');
  sb.window.fushiPopupToggleToc();
  press(key('f', { ctrlKey: true }));
  assert.ok(sb.window.__fushiTocDebug.find() === null, 'cleared find binding stays off');
}

// 目录 / 搜索键的提示跟着注册表走：宿主注入当前绑定，清空 = 不写键（连括号一起去掉）。
function testKeyHints() {
  const api = load();
  assert.strictEqual(api.keyHint('toc'), 'T', 'extension default');
  sb.window.__fushiPopupTocKeys = { toc: 'O', find: '' };
  assert.strictEqual(api.keyHint('toc'), 'O');
  assert.strictEqual(api.keyHint('find'), '');
  assert.strictEqual(api.tipWithKey('Contents ({key})', 'O'), 'Contents (O)');
  assert.strictEqual(api.tipWithKey('Contents ({key})', ''), 'Contents');
  assert.strictEqual(api.tipWithKey('目录（{key}）', ''), '目录');
}

// 默认关闭（BUG-6244）：未显式开启 __fushiTocFeatureEnabled 时，不扫描构建目录、不挂
// 目录按钮 / fushi-toc-enabled 类，目录与内容内搜索入口均直接返回 false。
function testDisabledByDefault() {
  const api = load(null, { keepDefaultDisabled: true });
  const container = h('div', { id: 'entries-container' });
  sb.document.body.appendChild(container);
  const body = h('div', { class: 'glossary-body' },
    h('div', { class: 'gloss-block' }, h('span', { bold: true }, '1'), ' sense one'));
  const summary = h('summary', { class: 'dict-label' }, h('span', { class: 'dict-name' }, 'Dict'));
  const group = h('details', { class: 'glossary-group', attrs: { open: '' } }, summary, body);
  group.open = true;
  const entry = h('div', { class: 'entry', attrs: { 'data-fushi-entry-idx': '0' } },
    h('div', { class: 'glossary-section' }, h('div', { class: 'category-body' }, group)));
  container.appendChild(entry);

  api.tocSchedule();
  assert.strictEqual(group.__fushiToc, undefined, 'tocSchedule must not build TOC when disabled');
  assert.strictEqual(summary.querySelector('.fushi-toc-button'), null, 'no button injected when disabled');
  assert.strictEqual(sb.document.documentElement.classList.contains('fushi-toc-enabled'), false, 'no fushi-toc-enabled class when disabled');
  assert.strictEqual(sb.window.fushiPopupToggleToc(), false, 'fushiPopupToggleToc returns false when disabled');
  assert.strictEqual(sb.window.fushiPopupOpenFind(), false, 'fushiPopupOpenFind returns false when disabled');
  assert.strictEqual(sb.window.fushiPopupRunAction('toc'), false, 'toc action returns false when disabled');
  assert.strictEqual(sb.window.fushiPopupRunAction('find'), false, 'find action returns false when disabled');
}

// 性能约束（BUG-6244 的后续）：① 扫描可以在块边界停下，分步与一次扫完结果相同，且扫描
// 本身不写 DOM；② 粘顶偏移写在标题上，不写在会继承给整页的词条容器上；③ 高亮用
// StaticRange，量几何复用同一个活 Range；④ user-select 按父元素只读一次。
function testPerformanceContracts() {
  const reads = new Map();
  const highlights = new Map();
  class FakeStaticRange { constructor(init) { Object.assign(this, init); } }
  const api = load({
    getComputedStyle(node) { reads.set(node, (reads.get(node) || 0) + 1); return fakeComputedStyle(node); },
    CSS: { highlights: { set(k, v) { highlights.set(k, v); }, delete(k) { highlights.delete(k); } } },
    Highlight: class { constructor(...r) { this.ranges = r; } },
    StaticRange: FakeStaticRange,
  });
  let live = 0;
  sb.document.createRange = () => {
    live++;
    return { setStart() {}, setEnd() {}, getBoundingClientRect() { return { top: 1, bottom: 2, width: 1, height: 1 }; } };
  };
  const container = buildEntries();
  const block = api.blocks()[1];
  const whole = api.buildBody(block.bodyEl);
  const scanner = api.scanner(block.bodyEl);
  let steps = 1;
  while (!scanner.step(() => false)) steps++;
  assert.ok(steps > 3, 'scan stops at every block when out of budget');
  assert.strictEqual(block.summaryEl.querySelector('.fushi-toc-button'), null, 'scanning does not write to the DOM');
  const sliced = api.buildBody(block.bodyEl, scanner);
  assert.strictEqual(sliced.source, whole.source);
  const digest = (toc) => JSON.stringify(toc.flat.map((n) => [n.label, n.order]));
  assert.strictEqual(digest(sliced), digest(whole));

  const written = [];
  for (const node of [container, ...api.blocks().map((b) => b.summaryEl)]) {
    node.style.setProperty = (name, val) => { written.push([node, name, val]); };
  }
  api.findOpen({ kind: 'all' });
  const sticky = written.filter(([, name]) => name === '--fushi-sticky-top').map(([node]) => node);
  assert.ok(sticky.length > 0 && !sticky.includes(container), 'sticky offset goes on the headers only');

  // 搜索条高度随范围文案 / 计数折行变大时，__fushiFindUpdateBar 必须在写入文案后再同步 --fushi-sticky-top（#6278）。
  const find = api.findState();
  Object.defineProperty(find.bar, 'offsetHeight', {
    configurable: true,
    get() {
      const scopeText = find.scopeBtn.querySelector('.fushi-find-scope-text').textContent || '';
      const countText = find.countEl.textContent || '';
      return scopeText && countText ? 112 : 52;
    },
  });
  written.length = 0;
  api.findQuery('place');
  const syncedVals = written.filter(([, name]) => name === '--fushi-sticky-top').map(([, , val]) => val);
  assert.ok(syncedVals.length > 0 && syncedVals.every((v) => v === '112px'),
    'sticky top must reflect post-update wrapped height, got ' + JSON.stringify(syncedVals));

  const textParent = h('div', {}, 'place place place place');
  block.bodyEl.appendChild(textParent);
  api.findState().flowGen++;
  reads.clear();
  api.findQuery('place');
  assert.strictEqual(reads.get(textParent), 1, 'user-select is read once per parent element');
  const painted = highlights.get('fushi-find').ranges;
  assert.ok(painted.length >= 4 && painted.every((r) => r instanceof FakeStaticRange), 'hits are painted with StaticRange');
  api.findStep(1);
  api.findStep(1);
  assert.ok(live <= 1, 'one live Range is reused for measuring, got ' + live);
  api.findClose();
}

// 总目录菜单不等目录建完：点开那一下不扫正文，没建好的行先占位（可点），后台补齐后与
// 建好再打开的菜单逐行相同；用户已经动过菜单就不替他展开、挪焦点。
function testMenuOpensBeforeBuild() {
  const open = (touch) => {
    let reads = 0;
    const jobs = [];
    load({
      getComputedStyle(node) { reads++; return fakeComputedStyle(node); },
      setTimeout(fn) { jobs.push(fn); return jobs.length; },
      clearTimeout() {},
      requestIdleCallback(fn) { jobs.push(fn); return jobs.length; },
      MessageChannel: undefined,
    });
    buildEntries();
    const menuState = () => sb.window.__fushiTocDebug.menu();
    const rows = () => Array.from(menuState().menu.querySelectorAll('.fushi-toc-row'));
    const shape = () => rows().map((r) => [r.className, r.getAttribute('aria-expanded'), r.textContent]);
    const drain = () => { for (let i = 0; i < 500 && jobs.length; i++) jobs.shift()(); };
    assert.strictEqual(sb.window.fushiPopupToggleToc(), true);
    const bodyReads = reads;
    const waiting = rows().filter((r) => r.__fushiSpec.pendingGroup);
    assert.strictEqual(waiting.length, 3, 'every unbuilt dictionary is listed right away');
    assert.ok(waiting.every((r) => typeof r.__fushiActivate === 'function'), 'placeholder rows still jump');
    for (const g of sb.document.body.querySelectorAll('.glossary-group')) {
      assert.strictEqual(g.__fushiToc, undefined, 'opening the menu must not build any TOC');
    }
    if (touch) dispatchTo(menuState().menu, 'keydown', { key: 'End', preventDefault() {}, stopPropagation() {} });
    const focused = menuState().focused;
    drain();
    assert.ok(reads > bodyReads, 'the scan ran after opening');
    assert.strictEqual(rows().filter((r) => r.__fushiSpec.pendingGroup).length, 0, 'all rows are filled in');
    const filled = shape();
    const after = menuState().focused;
    sb.window.fushiPopupToggleToc();
    sb.window.fushiPopupToggleToc();
    return { filled, fresh: shape(), freshFocus: menuState().focused.textContent, focused, after };
  };
  const idle = open(false);
  eq(idle.filled, JSON.parse(JSON.stringify(idle.fresh)), 'filled menu equals one opened after the build');
  assert.strictEqual(idle.after.textContent, idle.freshFocus);
  const busy = open(true);
  assert.strictEqual(busy.after.__fushiSpec.label, busy.focused.__fushiSpec.label, 'focus stays on the row the user chose');
  assert.ok(busy.filled.every((r) => r[1] !== 'true'), 'nothing is expanded under the user');
}

function dispatchTo(node, type, event) {
  for (const fn of (node.listeners && node.listeners[type]) || []) fn(event);
}

// 编号又从 1 数起 = 上面还有一层：组名取这一串所在范围开头的那一行，不要求它加粗
// （日国 / 国語例解 / 大辞泉这类词典原来全堆成一串重复的 1、2、3）。
function testGroupingLevels() {
  const api = load();
  // 汉字数字分组「一 …」「二 …」。
  const kanji = api.buildBody(h('div', {},
    h('div', {}, '一 自分のものとして持つ。'), h('div', {}, '1 手に持つ。'), h('div', {}, '2 使う。'),
    h('div', {}, '二 引き離す。'), h('div', {}, '1 除き去る。'), h('div', {}, '2 脱ぐ。')));
  eq(labels(kanji.nodes), ['一 自分のものとして持つ。', '二 引き離す。']);
  eq(kanji.nodes.map((n) => n.count), [2, 2]);

  // 每个词头各数各的：词头行 + 「〔名〕」两行合成一组，前一个词头末尾的小标题不抢义项。
  const entry = (title, a, b) => h('section', { display: 'block' },
    h('div', {}, title), h('div', {}, h('span', { color: 'red' }, '〔名〕')),
    h('div', {}, h('b', { bold: true }, '(1)'), a), h('div', {}, h('b', { bold: true }, '(2)'), b));
  const homographs = api.buildBody(h('div', {},
    entry('こと', '仕掛け。', '発動機船。'), h('div', {}, '【方言】'), entry('こと【琴】', '弦楽器の総称。', '箏の通称。')));
  const filled = homographs.nodes.filter((n) => n.children.length);
  eq(labels(filled), ['こと 〔名〕', 'こと【琴】 〔名〕']);
  eq(filled.map((n) => n.count), [2, 2]);

  // 大类 ① ② 之后的短语动词照样分组，不全堆进最后一个大类。
  const cobuild = api.buildBody(h('div', {},
    h('div', {}, '① NOUN USES'), h('div', {}, '1 A set of things.'), h('div', {}, '2 In tennis, a set.'),
    h('div', {}, '② VERB USES'), h('div', {}, '1 If you set something.'), h('div', {}, '2 When you set a clock.'),
    h('div', {}, h('b', { bold: true }, 'set off')), h('div', {}, '1 When you set off, you start.'), h('div', {}, '2 If it sets off.')));
  eq(labels(cobuild.nodes), ['① NOUN USES', '② VERB USES', 'set off']);
  eq(cobuild.nodes.map((n) => n.count), [2, 2, 2]);
}

// 标签取释义本身：语法 / 语域标注（含双语译名）、数量、参见行、空装饰都不是标签。
function testLabelsAreMeanings() {
  const api = load();
  const oald = api.buildBody(h('div', {},
    h('div', {}, h('b', { bold: true }, '①'), ' ', h('span', { color: 'gray' }, 'transitive'), h('span', { color: 'gray' }, ' 及物'), ' to go with somebody'),
    h('div', {}, h('b', { bold: true }, '②'), ' ', h('span', { color: 'gray' }, 'informal 非正式用语'), ' to steal something')));
  eq(labels(oald.nodes), ['① to go with somebody', '② to steal something']);

  // 「8 画」是数量；开头都是词头的「Good means …」用整句。
  const same = api.buildBody(h('div', {},
    h('div', {}, '8 画'),
    h('div', {}, '1 ', h('b', { bold: true }, 'Good'), ' means pleasant.'),
    h('div', {}, '2 ', h('b', { bold: true }, 'Good'), ' means of high quality.')));
  eq(labels(same.nodes), ['1 Good means pleasant.', '2 Good means of high quality.']);

  // 释义夹在行内元素里、排在编号块后面（大辞泉）。
  const nested = api.buildBody(h('div', {},
    h('span', {}, h('div', {}, '1'), '目で存在をとらえる。'),
    h('span', {}, h('div', {}, '2'), '見物する。')));
  eq(labels(nested.nodes), ['1 目で存在をとらえる。', '2 見物する。']);
}

// 只靠 <br> 换行的词典（JLPT 文法、どんなとき）：一行一条，不当成一整段。
function testBrLines() {
  const api = load();
  const toc = api.buildBody(h('div', {}, '[意味]', h('br'), '① 途中まで', h('br'), '② しそうになる', h('br'), '[接続]', h('br'), 'Vます+かける'));
  eq(labels(toc.nodes), ['[意味]', '[接続]']);
  eq(labels(toc.nodes[0].children), ['① 途中まで', '② しそうになる']);
}

// 搭配词典：全大写行是组名，加粗的搭配是组员。
function testCollocationGroups() {
  const api = load();
  const b = (t) => h('div', {}, h('b', { bold: true }, t));
  const toc = api.buildBody(h('div', {}, b('ADVERB'), b('well'), b('badly'), b('seriously'), b('PREPOSITION'), b('as'), b('from')));
  eq(labels(toc.nodes), ['ADVERB', 'PREPOSITION']);
  eq(labels(toc.nodes[0].children), ['well', 'badly', 'seriously']);
}

testDisabledByDefault();
testPerformanceContracts();
testMenuOpensBeforeBuild();
testTagsSource();
testAnchorsSource();
testLayoutSource();
testCapsCategories();
testHeadingsAndLists();
testGroupingLevels();
testLabelsAreMeanings();
testBrLines();
testCollocationGroups();
testContext();
testFindScopesAndCounts();
testFoldAndClose();
testUserSelectNoneFallsBackToMark();
testMultipleMarksInSameTextNodeAndCloseAnchor();
testBlocksAndButton();
testFindRerunsWhenChunksArrive();
testTocFindKeyOwnership();
testKeyHints();
testLemmaMatching().then(testLemmaCandidatesAndPhrases).then(() => {
  console.log('popup toc/search: all assertions passed');
}, (e) => {
  console.error(e);
  process.exitCode = 1;
});
