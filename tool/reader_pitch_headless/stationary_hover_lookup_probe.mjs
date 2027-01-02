// 鼠标停住按查词修饰键（GitHub #6274 / PR #6415）：真 Chrome + 完整生产引擎 + 真实鼠标 / 滚轮 /
// 键盘输入。三种阅读模式各走一遍「停住按 Shift → 翻页 / 滚动 / 切屏（鼠标不动）→ 再按
// Shift」，核对查到的是现在压在鼠标下面的字；再走一轮弹窗开关与鼠标离开。
// Setup: npm install --prefix test/js
// Run: CHROME_PATH=<Chrome/Edge executable> node tool/reader_pitch_headless/stationary_hover_lookup_probe.mjs
import assert from 'node:assert/strict';
import { launchChromeDriver } from './cdp_client.mjs';
import {
  DART_FIXTURE, assembleEngine, engineBoot, engineConfig, injectionBatch,
} from '../../test/js/reader_engine_harness.mjs';

const W = 1000, H = 650;
// 鼠标停的那一点：每种模式各自取首屏正文里的一个字。
let AT = { x: 0, y: 0 };
const driver = await launchChromeDriver();
const frames = (n = 4) => driver.evalHere(`new Promise(resolve => {
  let left = ${n}; const tick = () => left-- ? requestAnimationFrame(tick) : resolve(true); tick();
})`);
const shift = async () => {
  for (const type of ['rawKeyDown', 'keyUp']) {
    await driver.send('Input.dispatchKeyEvent', {
      type, key: 'Shift', code: 'ShiftLeft', windowsVirtualKeyCode: 16,
      modifiers: type === 'keyUp' ? 0 : 8,
    });
  }
  await frames();
};
const moves = () => driver.evalHere('window.__moves');
/** 取走自上次以来宿主收到的查词：[{text, x, y}]。 */
const lookups = () => driver.evalHere(`(() => {
  const all = __calls.filter(c => c[0] === 'onTextSelected').map(c => {
    const d = typeof c[1] === 'string' ? JSON.parse(c[1]) : c[1]; return d.text;
  });
  __calls.length = 0; return all;
})()`);
/** 鼠标正下方那个字（生产命中函数），核对查的是「现在这里的字」。 */
const under = () => driver.evalHere(`(() => {
  const hit = fushiSelection.getCharacterAtPoint(${AT.x}, ${AT.y});
  return hit ? hit.node.textContent.slice(hit.offset, hit.offset + 6) : null;
})()`);

const COLUMNS = `width:${W}px;height:${H}px;column-width:${W}px;column-gap:0;column-fill:auto;` +
  'overflow:hidden;box-sizing:border-box;';
const CSS = {
  paginated: `html{overflow:hidden}body{${COLUMNS}}`,
  continuous: 'body{width:100vw;overflow-x:clip}',
  vn: 'html,body{height:100%}',
};
// 每行文字都不同，「查到的字变了」才说明查的是新内容。
const kanji = '一二三四五六七八九十百千万春夏秋冬東西南北山川海空花鳥風月雨雪';
const line = (i) => Array.from({ length: 220 }, (_, k) => kanji[(i * 7 + k * k + k) % kanji.length]).join('');
const paragraphs = Array.from({ length: 60 }, (_, i) => `<p>${line(i)}</p>`).join('');

try {
  await driver.send('Emulation.setDeviceMetricsOverride', {
    width: W, height: H, deviceScaleFactor: 1, mobile: false,
  });
  for (const mode of ['paginated', 'continuous', 'vn']) {
    await driver.load(`<!doctype html><html><head><meta charset="utf-8"><style>
      html,body{margin:0;padding:0;writing-mode:horizontal-tb;font:20px/1.8 serif}
      p{margin:0}${CSS[mode]}</style></head><body>${paragraphs}</body></html>`);
    // 上一种模式留下的鼠标先挪开，新文档从「没见过鼠标」开始。
    await driver.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: 5, y: 5 });
    const batch = injectionBatch({
      bridge: DART_FIXTURE.bridgeInstall,
      engine: assembleEngine(mode),
      boot: engineBoot(engineConfig(mode, { dartPageWidth: W, dartPageHeight: H })),
    });
    await driver.evalHere(`(() => {
      window.__calls = []; window.__moves = 0;
      document.addEventListener('mousemove', () => { window.__moves++; }, true);
      window.flutter_inappwebview = {callHandler: (...args) => {
        __calls.push(args); return Promise.resolve(null);
      }};
      return (0, eval)(${JSON.stringify(batch)});
    })()`);
    await driver.evalHere(`new Promise((resolve, reject) => {
      let n = 0; const tick = () => {
        if (__calls.some(c => c[0] === 'onRestoreComplete')) return resolve(true);
        if (n++ > 300) return reject('reader restore did not finish');
        requestAnimationFrame(tick);
      }; tick();
    })`);
    await frames(10);
    AT = await driver.evalHere(`(() => {
      for (let y = 60; y < ${H} - 60; y += 7) for (let x = 300; x < ${W} - 60; x += 9) {
        if (fushiSelection.getCharacterAtPoint(x, y)) return { x: x + 2, y };
      }
      return { x: -1, y: -1 };
    })()`);

    await driver.send('Input.dispatchMouseEvent', { type: 'mouseMoved', ...AT });
    await frames();
    await lookups();
    const first = await under();
    assert.ok(first, `${mode}: pointer must rest on text`);
    await shift();
    const a = await lookups();
    assert.equal(a.length, 1, `${mode}: stationary Shift looks up once`);
    assert.ok(a[0].startsWith(first), `${mode}: ${a[0]} vs ${first}`);
    await shift();
    assert.deepEqual(await lookups(), [], `${mode}: repeated Shift is deduplicated`);

    // 换内容，鼠标不动：滚动模式真滚轮，另两种走生产翻页入口。
    const moved = await moves();
    if (mode === 'continuous') {
      await driver.send('Input.dispatchMouseEvent', {
        type: 'mouseWheel', ...AT, deltaX: 0, deltaY: 330,
      });
    } else {
      await driver.evalHere(`fushiReader.paginate('forward')`);
    }
    // 等滚动 / 翻页动画停稳：鼠标下的字已换、且连续 20 帧不再变。
    for (let i = 0, still = 0, last = first; i < 400 && still < 20; i++) {
      const now = await under();
      still = now !== first && now === last ? still + 1 : 0;
      last = now;
      await frames(1);
    }
    if (mode === 'vn') await driver.evalHere('fushiReader.completeCurrentReveal && fushiReader.completeCurrentReveal()');
    const second = await under();
    assert.ok(second && second !== first, `${mode}: content under the pointer must change`);
    const silent = (await moves()) === moved;
    await lookups();
    await shift();
    const b = await lookups();
    assert.equal(b.length, 1, `${mode}: Shift after the content moved, pointer untouched`);
    assert.ok(b[0].startsWith(second), `${mode}: ${b[0]} vs ${second}`);

    // 弹窗一轮：遮罩盖上（宿主报离开）不查；关窗（清选区 + 复位锚 + 报回位置）原地重查同一个词。
    await driver.evalHere('__fushiHoverPointerLeft()');
    await shift();
    assert.deepEqual(await lookups(), [], `${mode}: covered page does not look up`);
    await driver.evalHere(`(() => {
      fushiSelection.clearSelection(); __fushiResetHoverAnchor();
      __fushiHoverPointerEntered(${AT.x}, ${AT.y});
    })()`);
    await shift();
    assert.deepEqual(await lookups(), b, `${mode}: same word again after the popup closed`);

    // 滚轮刚拨、页面还在滚就按：不等停稳也要查到。
    if (mode === 'continuous') {
      await driver.send('Input.dispatchMouseEvent', {
        type: 'mouseWheel', ...AT, deltaX: 0, deltaY: 330,
      });
      await shift();
      assert.ok((await lookups()).length >= 1, `${mode}: Shift while still scrolling`);
    }

    console.log(`PASS ${mode}: ${first} -> ${second}` +
      ` (mousemove after content change: ${silent ? 'none' : 'synthesized by Chrome'})`);
  }
} finally {
  driver.close();
}
