// 竖排纵中横贴边规避（install.js 的 __fushiRelayoutCombineUpright）：Chromium 里样式变更
// 触发的重排会让 text-combine-upright 元素贴向行的一侧，引擎在 head 里任一 <style> 变更后
// 把纵中横叶子元素的该属性压成 none、强制布局、再还原。jsdom 不算 text-combine-upright，
// 这里桩掉 getComputedStyle 并记录对元素 style 的写入，只验证触发与还原契约。
import { test } from "node:test";
import assert from "node:assert/strict";
import { MODES, installEngine } from "./reader_engine_harness.mjs";

for (const mode of MODES) {
  test(`${mode}: a head style change re-lays out combine-upright leaves and restores them`, async () => {
    const { window } = await installEngine(mode);
    const doc = window.document;
    const tcy = doc.createElement("span");
    tcy.textContent = "12";
    tcy.setAttribute("data-tcy", "1");
    const plain = doc.createElement("span");
    plain.textContent = "ab";
    const long = doc.createElement("span");
    long.textContent = "x".repeat(20);
    long.setAttribute("data-tcy", "1");
    doc.body.append(tcy, plain, long);
    const realGcs = window.getComputedStyle.bind(window);
    window.getComputedStyle = (el, p) => {
      const cs = realGcs(el, p);
      return {
        getPropertyValue: (name) =>
          name === "text-combine-upright"
            ? (el.getAttribute && el.getAttribute("data-tcy") ? "all" : "none")
            : cs.getPropertyValue(name),
      };
    };
    const writes = [];
    const set = tcy.style.setProperty.bind(tcy.style);
    tcy.style.setProperty = (n, v, pr) => { writes.push([n, v, pr]); set(n, v, pr); };
    const plainWrites = [];
    const setPlain = plain.style.setProperty.bind(plain.style);
    plain.style.setProperty = (n, v, pr) => { plainWrites.push(n); setPlain(n, v, pr); };

    const style = doc.getElementById("fushi-reader-style") || doc.head.appendChild(doc.createElement("style"));
    style.textContent = "body{color:red}";
    await new Promise((r) => setTimeout(r, 0));

    assert.deepEqual(writes, [["text-combine-upright", "none", "important"]]);
    assert.equal(tcy.style.getPropertyValue("text-combine-upright"), "", "restored to no inline value");
    assert.equal(tcy.getAttribute("style"), null, "no stray empty style attribute");
    assert.deepEqual(plainWrites, [], "non combine-upright elements are untouched");
    assert.equal(long.style.getPropertyValue("text-combine-upright"), "", "long text is not a combine candidate");
  });
}

test("an inline text-combine-upright value survives the re-layout", async () => {
  const { window } = await installEngine("paginated");
  const doc = window.document;
  const el = doc.createElement("span");
  el.textContent = "34";
  el.style.setProperty("text-combine-upright", "all");
  doc.body.append(el);
  window.getComputedStyle = () => ({ getPropertyValue: () => "all" });
  assert.equal(window.__fushiRelayoutCombineUpright(doc), 1);
  assert.equal(el.style.getPropertyValue("text-combine-upright"), "all");
});
