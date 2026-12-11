// BUG-6052 行为测试（jsdom 真实 DOM 事件传播）：沙箱里的 MDX 链接 entry://<键>#<锚>。
//
// 物書堂转换版的词条自带语义索引：`<a href="entry://run%20%2840872%29#mk113-40872-D003">Ⅰ 走る</a>`，
// 键就是本条，锚在本条释义里。MDict / GoldenDict 下点它是滚到本条里的锚。沙箱辅助脚本
// DICT_SANDBOX_HELPER_JS 此前只认 `#id` / `entry://#id` 为页内跳转，带键的形式一律当链接
// 交给父页面回查——回查又拿可见文字（「Ⅰ 走る」）当查询词。修复后：锚在本沙箱文档里就是
// 页内跳转（post scroll），不在才把 href 交给父页面按键回查。
import { test } from "node:test";
import assert from "node:assert/strict";
import { JSDOM } from "jsdom";
import { readFileSync } from "node:fs";

const src = readFileSync(
  new URL("../../fushi/assets/popup/popup.js", import.meta.url),
  "utf8",
);
const literal = src.match(/const DICT_SANDBOX_HELPER_JS = `([\s\S]*?)`;/);
assert.ok(literal, "未能从 popup.js 提取 DICT_SANDBOX_HELPER_JS");
const helperJs = new Function("return `" + literal[1] + "`;")();

/** 在 jsdom 沙箱文档里装上辅助脚本，点第一个 <a>，回收发往父页面的消息。 */
function clickIn(bodyHtml) {
  const dom = new JSDOM(`<!doctype html><html><body>${bodyHtml}</body></html>`, {
    runScripts: "outside-only",
  });
  const { window } = dom;
  const posted = [];
  window.postMessage = (message) => posted.push(JSON.parse(JSON.stringify(message)));
  window.ResizeObserver = class { observe() {} };
  window.eval(helperJs);
  const anchor = window.document.querySelector("a[href]");
  const event = new window.MouseEvent("click", { bubbles: true, cancelable: true });
  anchor.dispatchEvent(event);
  return { posted: posted.filter((m) => m.type !== "height"), prevented: event.defaultPrevented };
}

test("entry://<键>#<锚>：锚在本条释义里 → 页内跳转，不交父页面回查", () => {
  const r = clickIn(
    '<span id="mk113-40872-D003">走る</span>' +
      '<a href="entry://run%20%2840872%29#mk113-40872-D003">Ⅰ 走る</a>',
  );
  assert.equal(r.prevented, true, "必须阻止默认导航");
  assert.deepEqual(r.posted.map((m) => m.type), ["scroll"], JSON.stringify(r.posted));
});

test("entry://<键>#<锚>：锚不在本文档 → 把 href 交父页面按键回查", () => {
  const r = clickIn('<a href="entry://run%20%2840872%29#mk113-40872-D003">run</a>');
  assert.equal(r.prevented, true);
  assert.equal(r.posted.length, 1, JSON.stringify(r.posted));
  assert.equal(r.posted[0].type, "link");
  assert.equal(r.posted[0].href, "entry://run%20%2840872%29#mk113-40872-D003");
});
