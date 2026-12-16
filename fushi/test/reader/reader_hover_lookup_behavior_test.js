const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { engineFile } = require('../helpers/reader_engine_js.cjs');
const { installEventBridge } = require('../helpers/webview_event_bridge_fake.js');
const source = engineFile('selection');
const window = { CSS: {}, getSelection: () => null };
installEventBridge(window);
// 夹具里每个词各占一个段落、段内只有这一个文本节点：树遍历器前后都走不到别的文本节点。
// 词首回退（BUG-6169 contractionHeadStart → scanCharStep）在节点头尾会跨相邻文本节点找撇号，
// 走的是生产的 createWalker（document.createTreeWalker + NodeFilter），这里照浏览器契约给。
const document = { elementFromPoint: () => null, createRange: () => ({
  setStart() {}, setEnd() {}, getClientRects: () => [],
}), createTreeWalker: (root) => ({
  root, currentNode: root, nextNode: () => null, previousNode: () => null,
}) };
const NodeFilter = { SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2, FILTER_SKIP: 3 };
// 浏览器全局 Node：highlightSelection 自 BUG-3665（d71855469d）起经 isVerticalTextNode 读 Node.TEXT_NODE。
vm.runInNewContext(source, { window, document, Node: { ELEMENT_NODE: 1, TEXT_NODE: 3 }, NodeFilter, CSS: { highlights: { set() {}, delete() {} } }, Highlight: function() {} });
const s = window.fushiSelection;
const text = (textContent) => ({ nodeType: 3, textContent, parentElement: { closest: () => null } });
let hit, lookups = 0;
s.getCharacterAtPoint = () => hit;
s.hideSelectionHandles = () => {};
s.clearSelectionRubyHighlights = () => {};
s.rubyForNode = () => null;
s.selectFromPosition = function(node, offset) {
  lookups++;
  while (offset > 0 && !this.isCodePointJapanese(node.textContent.codePointAt(offset)) && !this.isScanBoundary(node.textContent[offset - 1])) offset--;
  this.selection = {startNode: node, startOffset: offset, ranges: [{node, start: offset, end: node.textContent.length}]};
};
window.__fushiCssHighlightsSupported = true;
const latin = text('hello world');
hit = {node: latin, offset: 2};
s.selectText(0, 0, 400, true);
for (const offset of [2, 3, 4, 0, 1]) { hit.offset = offset; s.selectText(0, 0, 400, true); }
assert.equal(lookups, 1, 'pending Latin lookup deduplicates normalized word');
hit.offset = 6; s.selectText(0, 0, 400, true);
assert.equal(lookups, 2, 'next Latin word remains queryable');
s.clearSelection();
const ja = text('日本語学校');
hit = {node: ja, offset: 0}; s.selectText(0, 0, 400, true);
s.highlightSelection(3);
for (const offset of [0, 1, 2, 1]) { hit.offset = offset; s.selectText(0, 0, 400, true); }
assert.equal(lookups, 3, 'matched Japanese word deduplicates every character');
hit.offset = 3; s.selectText(0, 0, 400, true);
assert.equal(lookups, 4, 'scan tail must not count as matched word');
const inline = text('語学校');
s.selection = {startNode: ja, startOffset: 0, ranges: [{node: ja, start: 0, end: 2}, {node: inline, start: 0, end: 3}]};
s.highlightSelection(3);
hit = {node: inline, offset: 0}; s.selectText(0, 0, 400, true);
assert.equal(lookups, 4, 'same match spans inline nodes');
hit.offset = 1; s.selectText(0, 0, 400, true);
assert.equal(lookups, 5, 'end offset is exclusive');
s.clearSelection();
hit = {node: ja, offset: 0}; s.selectText(0, 0, 400, true);
assert.equal(lookups, 6, 'dismiss permits looking up again');
s.selectText(0, 0, 400, false);
assert.equal(s.selection, null, 'real click retains toggle behavior');
s.selectText(0, 0, 400, true);
const wrapper = {};
s.highlightWrappers = [wrapper];
hit = {node: {textContent: '日本語', parentElement: {closest: () => wrapper}}, offset: 1};
s.selectText(0, 0, 400, true);
assert.equal(lookups, 7, 'DOM wrapper fallback preserves word identity');
console.log('all assertions passed (8 hover scenarios)');
