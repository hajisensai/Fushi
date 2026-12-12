import { test } from "node:test";
import assert from "node:assert/strict";
import { installEngine, MODES } from "./reader_engine_harness.mjs";

for (const mode of MODES) {
  test(mode + ": paragraph illustrations survive HTML serialization", async () => {
    const { window, errors } = await installEngine(mode);
    assert.deepEqual(errors, []);
    const { document } = window;
    for (const image of ['<img alt="cover">', '<svg><image width="500"></image></svg>']) {
      const section = document.createElement("section");
      section.innerHTML = '<p>前<a href="#figure">' + image + '</a>後</p>';
      const element = section.querySelector("img, svg");
      const parent = element.parentNode;
      const wrapper = window.__fushiReaderCore.wrapBlockImage(element);
      assert.equal(wrapper.parentNode, parent);
      assert.equal(wrapper.firstElementChild, element);
      assert.equal(wrapper.localName, "span");
      const reloaded = document.createElement("section");
      reloaded.innerHTML = section.innerHTML;
      assert.equal(reloaded.querySelectorAll("p").length, 1);
      assert.equal(reloaded.querySelector("p").textContent, "前後");
      assert.ok(reloaded.querySelector("p > a > span.block-img-wrapper > " + element.localName));
    }
  });
}
