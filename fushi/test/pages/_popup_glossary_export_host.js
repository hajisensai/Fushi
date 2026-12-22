// 制卡导出树的 node 宿主：在真 popup.js 上执行 constructGlossaryFields，把两份输出
// （`{glossary}` 的合并 HTML、`{single-glossary-*}` 的逐词典 HTML）交给测试断言。
//
// 假 DOM 的 innerHTML 不反映子树，所以只把「导出树 → 字符串」这最后一步换成按子树序列化；
// 重定向过滤、链接改写、选区高亮都是 popup.js 自己跑的。
//
// 三个行为测试共用：exported_glossary_anchor_deeplink、glossary_selection_highlight、
// popup_redirect_entry_filter。它们不数源码里的调用点——两个导出字段合成一次生成后调用点只剩
// 一个，行为没变；以后若再拆出第二条导出路径漏掉其中一步，看输出照样抓得到。

const assert = require('node:assert');
const { loadPopup } = require('./_popup_dom_host.js');

function serializeTree(node) {
  if (node.nodeType === 3) return node.textContent;
  const attrs = Object.assign({}, node.attributes);
  if (node.className) attrs.class = node.className;
  const text = Object.keys(attrs)
    .filter((name) => name === 'href' || name === 'class')
    .sort()
    .map((name) => ` ${name}="${attrs[name]}"`)
    .join('');
  const tag = node.tagName.toLowerCase();
  return `<${tag}${text}>${node.childNodes.map(serializeTree).join('')}</${tag}>`;
}

function loadGlossaryExporter(entry) {
  const sandbox = loadPopup({
    window: { lookupEntries: [entry] },
    globals: {
      __serializeTree: (root) => root.childNodes.map(serializeTree).join(''),
    },
    prelude: `
      currentDictionaryMedia = new Map();
      serializeExportedGlossary = function(root) { return __serializeTree(root); };
    `,
    exports: `
      fields: function(spans) {
        lastSelectionSpans = spans || [];
        return constructGlossaryFields(0);
      },
      favorite: function() { return favoriteGlossaryText(0); },
      // 两个旧入口拿到的必须就是 constructGlossaryFields 的那两份，不是各自再渲染一遍。
      viaBuilders: function(sentinel) {
        const original = constructGlossaryFields;
        constructGlossaryFields = function() { return sentinel; };
        try {
          return {
            glossary: constructGlossaryHtml(0),
            singleGlossaries: constructSingleGlossaryHtml(0),
          };
        } finally {
          constructGlossaryFields = original;
        }
      },
    `,
  });
  return sandbox.window.__test;
}

// `{glossary}` 与 `{single-glossary-*}` 的字符串，逐份命名，好让失败信息指出是哪一份。
function exportedOutputs(exporter, dictionary, spans) {
  const fields = exporter.fields(spans);
  return [
    { name: '{glossary}', html: fields.glossary },
    { name: `{single-glossary-${dictionary}}`, html: fields.singleGlossaries[dictionary] },
  ];
}

function assertBuildersDelegate(exporter) {
  const sentinel = { glossary: 'combined', singleGlossaries: { D: 'single' } };
  const got = exporter.viaBuilders(sentinel);
  assert.strictEqual(got.glossary, sentinel.glossary,
    'constructGlossaryHtml must return constructGlossaryFields().glossary');
  assert.strictEqual(got.singleGlossaries, sentinel.singleGlossaries,
    'constructSingleGlossaryHtml must return constructGlossaryFields().singleGlossaries');
}

module.exports = { loadGlossaryExporter, exportedOutputs, assertBuildersDelegate };
