// Behaviour harness for linux_webview_scroll_rest_alignment_test.dart: runs the
// real script from scroll_rest_alignment_js.h against a model of how WebKit
// 2.52 (WPE / GTK) scrolls. The rules below were read from its source and
// confirmed in the real engine by tool/reader_pitch_headless/
// webkitgtk_scroll_rest_probe.py:
//   - the page reads an integer position, the compositor keeps its own float;
//   - scrollBy() sends the raw delta to the compositor, scrollTo() the integer;
//   - scrollTo() the current position reaches the compositor for the document,
//     and is dropped for an element;
//   - every scroll that moved the page ends in `scrollend` (not bubbling on
//     elements), programmatic ones included.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createContext, runInContext } from 'node:vm';

const { script } = JSON.parse(readFileSync(0, 'utf8'));

function realm({ readyState = 'complete' } = {}) {
  const queue = [];
  // CSSOM View keeps the pending scrollend targets as a set.
  const enqueue = (scroller) => { if (!queue.includes(scroller)) queue.push(scroller); };
  const captured = []; // document capture listeners for scrollend
  const windowListeners = [];
  const MAX = 1000;
  const clamp = (v) => Math.min(MAX, Math.max(0, v));

  class Scroller {
    constructor(isDocument) {
      this.isDocument = isDocument;
      this.page = { x: 0, y: 0 };
      this.compositor = { x: 0, y: 0 };
      this.ends = 0;
    }
    moveTo(x, y, delta) {
      const next = { x: Math.trunc(clamp(x)), y: Math.trunc(clamp(y)) };
      const same = next.x === this.page.x && next.y === this.page.y;
      if (same && !this.isDocument) return;
      this.compositor = delta
        ? { x: clamp(this.compositor.x + delta.x), y: clamp(this.compositor.y + delta.y) }
        : { ...next };
      this.page = next;
      if (!same) enqueue(this);
    }
  }

  class Element {
    constructor() { this.scroller = new Scroller(false); }
    get scrollLeft() { return this.scroller.page.x; }
    get scrollTop() { return this.scroller.page.y; }
    scrollTo(o) { this.scroller.moveTo(o.left, o.top); }
    scrollBy(dx, dy) {
      this.scroller.moveTo(this.scrollLeft + dx, this.scrollTop + dy, { x: dx, y: dy });
    }
  }

  const root = new Scroller(true);
  const document = {
    readyState,
    addEventListener(type, fn, options) {
      assert.equal(type, 'scrollend');
      assert.equal(options.capture, true, 'element scrollend does not bubble');
      captured.push(fn);
    },
  };
  const window = {
    get scrollX() { return root.page.x; },
    get scrollY() { return root.page.y; },
    scrollTo(o) {
      assert.equal(o.behavior, 'instant', 'page CSS may ask for smooth scrolling');
      root.moveTo(o.left, o.top);
    },
    scrollBy(dx, dy) { root.moveTo(root.page.x + dx, root.page.y + dy, { x: dx, y: dy }); },
    addEventListener(type, fn) { windowListeners.push([type, fn]); },
  };
  const context = createContext({ window, document, Element, Reflect, WeakMap });
  runInContext(script, context);

  return {
    window, document, Element, root,
    // Wheel / touch / kinetic scrolling handled by the compositor alone.
    native(scroller, dy) {
      scroller.compositor.y = clamp(scroller.compositor.y + dy);
      scroller.page = { x: Math.trunc(scroller.compositor.x), y: Math.trunc(scroller.compositor.y) };
      enqueue(scroller);
    },
    settle(elements = []) {
      for (let guard = 0; queue.length; guard++) {
        assert.ok(guard < 50, 'aligning keeps re-triggering itself');
        const scroller = queue.shift();
        scroller.ends++;
        const target = scroller.isDocument
          ? document : elements.find((el) => el.scroller === scroller);
        for (const fn of captured) fn({ target });
      }
    },
    load() {
      document.readyState = 'complete';
      for (const [type, fn] of windowListeners) if (type === 'load') fn();
    },
  };
}

const scenarios = {
  'document scrollBy rests on the grid'() {
    const r = realm();
    r.window.scrollBy(0, 79.5);
    assert.equal(r.root.compositor.y, 79.5, 'the model reproduces the blur');
    r.settle();
    assert.deepEqual([r.root.page.y, r.root.compositor.y, r.root.ends], [79, 79, 1]);
  },
  'document native scroll rests on the grid'() {
    const r = realm();
    r.native(r.root, 120.3);
    r.settle();
    assert.deepEqual([r.root.page.y, r.root.compositor.y, r.root.ends], [120, 120, 1]);
  },
  'element rests on the grid without looping, also at its end'() {
    for (const [start, dy] of [[0, 79.5], [1000, -0.5], [900, 99.5]]) {
      const r = realm();
      const el = new r.Element();
      if (start) { el.scrollTo({ left: 0, top: start }); r.settle([el]); }
      const before = el.scroller.ends;
      r.native(el.scroller, dy);
      const page = el.scrollTop;
      r.settle([el]);
      assert.equal(el.scrollTop, page, 'the page must not see a move');
      assert.equal(el.scroller.compositor.y, page);
      assert.equal(el.scroller.ends - before, 2, 'the scroll and its one alignment');
    }
  },
  'a second element scroll is aligned too'() {
    const r = realm();
    const el = new r.Element();
    for (const want of [79, 158]) {
      el.scrollBy(0, 79.5);
      r.settle([el]);
      assert.deepEqual([el.scrollTop, el.scroller.compositor.y], [want, want]);
    }
  },
  'a loading page keeps its fragment target, then aligns'() {
    const r = realm({ readyState: 'interactive' });
    r.native(r.root, 40.5);
    r.settle();
    assert.equal(r.root.compositor.y, 40.5, 'no programmatic scroll while loading');
    r.load();
    assert.equal(r.root.compositor.y, 40);
  },
  'page overrides are not used'() {
    const r = realm();
    r.window.scrollTo = () => assert.fail('page override called');
    r.Element.prototype.scrollTo = () => assert.fail('page override called');
    const el = new r.Element();
    r.window.scrollBy(0, 10.5);
    el.scrollBy(0, 10.5);
    r.settle([el]);
    assert.deepEqual([r.root.compositor.y, el.scroller.compositor.y], [10, 10]);
  },
};

for (const [name, run] of Object.entries(scenarios)) {
  run();
  console.log(`ok ${name}`);
}
console.log(`PASS ${Object.keys(scenarios).length}`);
