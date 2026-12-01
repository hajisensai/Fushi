// BUG-3139 behavior test: the dictionary popup's effective column count on a
// touch (coarse-pointer) device. A phone held in landscape opens the in-video
// lookup popup about 620 logical px wide (feedback device 384x853@2.81); with
// the user's "max columns" at 3 it must lay out two columns, while a portrait
// phone popup (~380 px) keeps a single column. The old coarse floor (2 x 170 =
// 340 px per column) made landscape phones single-column forever.
//
// EXECUTES the real popup.js effectiveDictColumns() in a vm sandbox.
// Run: node fushi/test/pages/popup_dict_columns_coarse_test.js
// (driven from popup_dict_columns_coarse_test.dart inside `flutter test`).

const assert = require('assert');
const { loadPopup } = require('./_popup_dom_host.js');

function columns(opts) {
  const sandbox = loadPopup({
    dictColumns: opts.dictColumns,
    window: {
      innerWidth: opts.innerWidth === undefined ? 1200 : opts.innerWidth,
      // 宿主（dictionary_popup_webview）注入的 Flutter 布局宽度。
      __fushiPopupViewportWidth: opts.viewportWidth,
      matchMedia(query) {
        return { matches: query === '(pointer: coarse)' && opts.coarse === true };
      },
    },
    exports: 'cols: function() { return effectiveDictColumns(); }',
  });
  return sandbox.window.__test.cols();
}

(function run() {
  // Landscape phone, in-video lookup popup ~620 px: 3 configured -> 2 columns.
  assert.strictEqual(
    columns({ coarse: true, viewportWidth: 620, dictColumns: 3 }), 2,
    'coarse landscape popup (620px) must show 2 columns');
  // Same popup with max 2 columns.
  assert.strictEqual(
    columns({ coarse: true, viewportWidth: 620, dictColumns: 2 }), 2,
    'coarse 620px, max 2 -> 2');
  // Portrait phone popup stays single column.
  assert.strictEqual(
    columns({ coarse: true, viewportWidth: 380, dictColumns: 3 }), 1,
    'coarse portrait popup (380px) stays single column');
  // Tablet landscape popup: up to 3 columns.
  assert.strictEqual(
    columns({ coarse: true, viewportWidth: 900, dictColumns: 3 }), 3,
    'coarse tablet popup (900px) -> 3 columns');
  // Fine pointer (desktop) threshold unchanged: 380 px fits 2 columns.
  assert.strictEqual(
    columns({ coarse: false, viewportWidth: 380, dictColumns: 3 }), 2,
    'fine pointer keeps the 170px floor');
  // The user cap always wins.
  assert.strictEqual(
    columns({ coarse: true, viewportWidth: 1400, dictColumns: 1 }), 1,
    'max 1 column stays 1');
  console.log('popup_dict_columns_coarse_test.js: all assertions passed');
})();
