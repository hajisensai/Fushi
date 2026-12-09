import { test } from "node:test";
import assert from "node:assert/strict";
import { installEngine } from "./reader_engine_harness.mjs";

const BODY = "<p>吾輩は猫である。名前はまだ無い。</p>" +
  "<p>どこで生れたかとんと見当がつかぬ。</p><p>何でも薄暗い所で泣いていた。</p>";

for (const writingMode of ["horizontal-tb", "vertical-rl"]) {
  for (const backwards of [false, true]) {
    for (const lookupActive of [false, true]) {
      test(`${writingMode}/backwards=${backwards}/lookup=${lookupActive}: scrolling preserves and extends the native copy range`, async (t) => {
        const { dom, window, calls, errors } = await installEngine("continuous", { body: BODY });
        t.after(() => dom.window.close());
        assert.deepEqual(errors, []);
        const { document } = window;
        document.body.style.writingMode = writingMode;
        const reader = window.fushiReader;
        const selection = window.getSelection();
        const [first, second, third] = [...document.querySelectorAll("p")].map((p) => p.firstChild);
        selection.setBaseAndExtent(
          backwards ? second : first, backwards ? 8 : 2,
          backwards ? first : second, backwards ? 2 : 8,
        );
        const originalText = selection.toString();
        const anchorNode = selection.anchorNode;
        const anchorOffset = selection.anchorOffset;
        const focusNode = selection.focusNode;
        const focusOffset = selection.focusOffset;
        // A previous lookup can coexist with a native mouse selection. Its UI
        // still expires on scroll, without deleting the independent copy range.
        if (lookupActive) window.fushiSelection.selection = { text: "猫" };
        reader.__selectionViewportScroll = reader._readContinuousScroll();
        const clearedBefore = calls.filter((c) => c[0] === "onSelectionCleared").length;
        for (const position of [40, 90, 130, 80]) {
          if (writingMode === "horizontal-tb") document.documentElement.scrollTop = position;
          else window.scrollX = writingMode === "vertical-rl" ? -position : position;
          document.dispatchEvent(new window.Event("scroll"));
          assert.equal(selection.toString(), originalText);
          assert.equal(selection.anchorNode, anchorNode);
          assert.equal(selection.anchorOffset, anchorOffset);
          assert.equal(selection.focusNode, focusNode);
          assert.equal(selection.focusOffset, focusOffset);
        }
        assert.equal(window.fushiSelection.selection, null);
        assert.ok(calls.filter((c) => c[0] === "onSelectionCleared").length > clearedBefore);
        selection.extend(backwards ? first : third, backwards ? 0 : third.length);
        assert.equal(selection.anchorNode, anchorNode);
        assert.equal(selection.anchorOffset, anchorOffset);
        assert.ok(selection.toString().length > originalText.length);
        // Navigation/dismissal keeps the original full-reset contract.
        window.fushiSelection.clearSelection();
        assert.equal(selection.rangeCount, 0);
      });
    }
  }
}
