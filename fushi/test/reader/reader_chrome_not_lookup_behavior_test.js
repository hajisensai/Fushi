// Fushi 界面文字（歌词模式「跟随音频」胶囊等）不能被查词命中：selection.js 的
// isNonBodyText 把 data-fushi-chrome 子树一律判成非正文，命中链 / walker 都经它。
// Run: node fushi/test/reader/reader_chrome_not_lookup_behavior_test.js
// (driven from reader_chrome_not_lookup_test.dart inside `flutter test`).
'use strict';
const assert = require('assert');
const { installFushiSelection } = require('../helpers/reader_engine_js.cjs');

const sel = installFushiSelection({
  window: {},
  Node: { ELEMENT_NODE: 1, TEXT_NODE: 3 },
});

// fake 元素：tag + 属性 + 父链；closest 支持「标签列表」与「[attr]」两种选择器项。
function el(tag, attrs, parent) {
  const e = { nodeType: 1, tag, attrs: attrs || {}, parentElement: parent || null };
  e.closest = (selector) => {
    const items = selector.split(',').map((s) => s.trim());
    for (let n = e; n; n = n.parentElement) {
      for (const it of items) {
        const m = /^\[([\w-]+)\]$/.exec(it);
        if (m ? m[1] in n.attrs : it === n.tag) return n;
      }
    }
    return null;
  };
  return e;
}
const text = (parent) => ({ nodeType: 3, parentElement: parent });

const body = el('body');
const cue = el('div', {}, body);
const pill = el('button', { 'data-fushi-chrome': '' }, body);
const pillInner = el('span', {}, pill);

assert.strictEqual(sel.isNonBodyText(text(cue)), false, 'body text stays lookup-able');
assert.strictEqual(sel.isNonBodyText(text(pill)), true, 'chrome text is not body');
assert.strictEqual(sel.isNonBodyText(text(pillInner)), true, 'chrome subtree is not body');
assert.strictEqual(sel.isNonBodyText(pill), true, 'chrome element itself is not body');
assert.strictEqual(sel.isNonBodyText(text(el('rt', {}, body))), true, 'ruby annotation unchanged');
console.log('all assertions passed');
