// Real desktop mouse selection -> wheel -> extend -> Ctrl+C, using the complete
// production engine assembly. Also exercises CSS and DOM-wrapper lookup cleanup.
// Setup: npm install --prefix test/js
// Run: CHROME_PATH=<Chrome/Edge executable> node tool/reader_pitch_headless/native_selection_scroll_probe.mjs
import assert from 'node:assert/strict';
import { launchChromeDriver } from './cdp_client.mjs';
import {
  DART_FIXTURE, assembleEngine, engineBoot, engineConfig, injectionBatch,
} from '../../test/js/reader_engine_harness.mjs';

const driver = await launchChromeDriver();
const frame = () => driver.evalHere(
  'new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))',
);
const snapshot = () => driver.evalHere(`({
  text: getSelection().toString(), anchor: getSelection().anchorOffset,
  position: fushiReader._readContinuousScroll(),
})`);
const mouse = (type, point, buttons) => driver.send('Input.dispatchMouseEvent', {
  type, ...point, button: 'left', buttons, clickCount: 1,
});
const paragraphs = Array.from({ length: 40 }, (_, i) =>
  `<p id="p${i}">第${i}段。今日は本を読んでいます。ここから文章を選択して、` +
  `スクロールの後も続きをコピーします。${'読み続けます。'.repeat(4)}</p>`,
).join('');

try {
  await driver.send('Emulation.setDeviceMetricsOverride', {
    width: 1000, height: 650, deviceScaleFactor: 1, mobile: false,
  });
  for (const highlight of ['none', 'css', 'wrapper']) {
    await driver.load(`<!doctype html><html><head><meta charset="utf-8"><style>
      html,body{margin:0;padding:0;writing-mode:horizontal-tb;font:20px/1.8 serif}
      body{width:100vw;overflow-x:clip}p{margin:20px}
      </style></head><body>${paragraphs}</body></html>`);
    const batch = injectionBatch({
      bridge: DART_FIXTURE.bridgeInstall,
      engine: assembleEngine('continuous'),
      boot: engineBoot(engineConfig('continuous', { dartPageWidth: 1000, dartPageHeight: 650 })),
    });
    await driver.evalHere(`(() => {
      window.__calls = [];
      window.flutter_inappwebview = {callHandler: (...args) => {
        __calls.push(args); return Promise.resolve(null);
      }};
      return (0, eval)(${JSON.stringify(batch)});
    })()`);
    await driver.evalHere(`new Promise((resolve, reject) => {
      let frames = 0;
      const tick = () => {
        if (__calls.some(c => c[0] === 'onRestoreComplete')) return resolve(true);
        if (frames++ > 200) return reject('reader restore did not finish');
        requestAnimationFrame(tick);
      }; tick();
    })`);
    if (highlight !== 'none') {
      const lookup = await driver.evalHere(`(() => {
        if (${JSON.stringify(highlight)} === 'wrapper') window.__fushiCssHighlightsSupported = false;
        const s = fushiSelection;
        s.selectFromPosition(document.getElementById('p1').firstChild, 4, 30);
        s.highlightSelection(3);
        return {active: !!s.selection, wrappers: s.highlightWrappers.length,
          css: CSS.highlights.has('fushi-selection')};
      })()`);
      assert.equal(lookup.active, true);
      assert.equal(highlight === 'wrapper' ? lookup.wrappers > 0 : lookup.css, true);
    }
    const { start, end } = await driver.evalHere(`(() => {
      const point = (id, offset) => {
        const node = document.getElementById(id).firstChild;
        const range = document.createRange();
        range.setStart(node, offset); range.setEnd(node, offset + 1);
        const rect = range.getBoundingClientRect();
        return {x: rect.left + rect.width / 3, y: rect.top + rect.height / 2};
      };
      return {start: point('p0', 2), end: point('p2', 10)};
    })()`);
    await driver.send('Input.dispatchMouseEvent', {type: 'mouseMoved', ...start});
    await mouse('mousePressed', start, 1);
    for (let step = 1; step <= 6; step++) {
      await mouse('mouseMoved', {
        x: start.x + (end.x - start.x) * step / 6,
        y: start.y + (end.y - start.y) * step / 6,
      }, 1);
    }
    const before = await snapshot();
    assert.ok(before.text.length > 40, 'real mouse drag must establish a copy range');
    await driver.send('Input.dispatchMouseEvent', {
      type: 'mouseWheel', ...end, deltaX: 0, deltaY: 180, buttons: 1,
    });
    await driver.evalHere(`new Promise((resolve, reject) => {
      let frames = 0;
      const tick = () => {
        if (fushiReader._readContinuousScroll() > 100) return resolve(true);
        if (frames++ > 200) return reject('real wheel did not scroll');
        requestAnimationFrame(tick);
      }; tick();
    })`);
    await frame();
    const after = await snapshot();
    assert.equal(after.text, before.text, 'wheel must preserve the exact copy range');
    assert.equal(after.anchor, before.anchor);
    assert.deepEqual(await driver.evalHere(`({
      lookup: fushiSelection.selection, wrappers: fushiSelection.highlightWrappers.length,
      highlight: CSS.highlights.has('fushi-selection'),
    })`), {lookup: null, wrappers: 0, highlight: false});
    await mouse('mouseMoved', end, 1);
    await frame();
    const extended = await snapshot();
    assert.ok(extended.text.length > before.text.length, 'drag continues from the original anchor');
    await mouse('mouseReleased', end, 0);
    await driver.evalHere(`(() => {
      window.__copied = null;
      document.addEventListener('copy', event => {
        window.__copied = getSelection().toString(); event.preventDefault();
      }, {once: true});
    })()`);
    for (const type of ['rawKeyDown', 'keyUp']) {
      await driver.send('Input.dispatchKeyEvent', {
        type, key: 'c', code: 'KeyC', windowsVirtualKeyCode: 67, modifiers: 2,
      });
    }
    assert.equal(await driver.evalHere('window.__copied'), extended.text);
    // A completed selection must survive scrolling with the mouse button up too.
    await driver.send('Input.dispatchMouseEvent', {
      type: 'mouseWheel', ...end, deltaX: 0, deltaY: 120, buttons: 0,
    });
    await driver.evalHere(`new Promise((resolve, reject) => {
      let frames = 0;
      const tick = () => {
        if (fushiReader._readContinuousScroll() > ${extended.position} + 40) return resolve(true);
        if (frames++ > 200) return reject('second wheel did not scroll');
        requestAnimationFrame(tick);
      }; tick();
    })`);
    assert.equal((await snapshot()).text, extended.text);
    console.log(`PASS ${highlight}: wheel preserved ${before.text.length} chars, extended and copied ${extended.text.length}`);
  }
} finally {
  driver.close();
}
