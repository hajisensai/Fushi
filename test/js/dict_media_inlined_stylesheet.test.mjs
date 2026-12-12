// BUG-6136 行为测试：导入时已内联进 styles.css 的样式表，释义里的 <link> 不再去取。
//
// MDX 导入把 `<link href="style.css">` 指向的、.mdx 旁的散 css 内联进作用域化的 styles.css，
// 媒体库里没有它；弹窗却把每个 <link> 改写成 dictmedia:// 去取 → 每次查词一条 404（moopoint
// 物書堂转换版 G6.EJ 每条正文都带）。原生导入（及存量迁移）在 styles.css 第一行写
// `/* fushi-inlined-stylesheets: [...] */`，dict-media.js 改写链接时丢掉名单里的 <link>；名单外
// 的（MDD 里真有的 monokakido-search/shortcut.css）照旧改写。app 与浏览器扩展两份
// dict-media.js 同一语义。
import { test } from "node:test";
import assert from "node:assert/strict";
import { JSDOM } from "jsdom";
import { readFileSync } from "node:fs";

const APP = readFileSync(
  new URL("../../fushi/assets/popup/dict-media.js", import.meta.url),
  "utf8",
);
const EXTENSION = readFileSync(
  new URL("../../tools/browser-extension/vendor/dict-media.js", import.meta.url),
  "utf8",
);

// 与原生导入写出的形状逐字一致：JSON 里的 `/` 写成 `\/`，注释里不会出现 `*/`。
const STYLES =
  '/* fushi-inlined-stylesheets: ["style.css","sub\\/Extra.css"] */\n' +
  ".monokakido{color:red}";
const ENTRY =
  '<link rel="stylesheet" href="monokakido-search/shortcut.css">' +
  '<link rel="stylesheet" type="text/css" href="style.css"/>' +
  '<link rel="stylesheet" href="./sub/extra.css?v=2">' +
  '<div class="monokakido">run</div>';

function rewriteInTree(source, styles) {
  const dom = new JSDOM("<!doctype html><body></body>", { runScripts: "outside-only" });
  const { window } = dom;
  window.dictionaryStyles = { G6: styles };
  window.eval(source);
  const template = window.document.createElement("template");
  template.innerHTML = ENTRY;
  window.rewriteDictLinksInTree(template.content, "G6");
  return [...template.content.querySelectorAll("link")].map((l) => l.getAttribute("href"));
}

for (const [label, source] of [["app", APP], ["extension", EXTENSION]]) {
  test(`${label}: 名单里的 <link> 丢掉，名单外的照旧改写成 dictmedia://`, () => {
    assert.deepEqual(rewriteInTree(source, STYLES), [
      "dictmedia://monokakido-search%2Fshortcut.css?dictionary=G6",
    ]);
  });

  test(`${label}: 没有标记（未内联任何样式表）→ 一个都不跳过`, () => {
    assert.equal(rewriteInTree(source, ".monokakido{color:red}").length, 3);
    assert.equal(rewriteInTree(source, undefined).length, 3);
  });
}

test("app: 字符串版 rewriteDictLinks（definition.js）同一语义", () => {
  const dom = new JSDOM("<!doctype html><body></body>", { runScripts: "outside-only" });
  dom.window.eval(APP);
  const out = dom.window.rewriteDictLinks(ENTRY, "G6", STYLES);
  assert.ok(!/style\.css/.test(out), out);
  assert.ok(!/extra\.css/i.test(out), out);
  assert.ok(out.includes("dictmedia://monokakido-search%2Fshortcut.css?dictionary=G6"), out);
});
