// 查词弹窗滚动后词典标题点击命中精度（#6278 / 反馈 2rHhnz9wXg）的真 Chrome 行为验证：
// 加载生产 dict-media.js / selection.js / popup.js / popup.css（扩展场景用生成的 content.css +
// 带 zoom 的 shadow 宿主），用真 CDP 鼠标点击（Input.dispatchMouseEvent）与 elementFromPoint
// 验证滚动前后、非 100% 缩放、单/多列、内联跳转条、折行搜索条、高行高词头与旧 WebKit 坐标空间下
// 词典标题（summary.dict-label）的命中区与视觉位置一致、不被上方吸顶层遮挡。
//
// 运行：node fushi/test/dictionary/popup_sticky_header_hit_harness.mjs（cwd = 仓库根或 fushi/）
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { HARNESS_FONT_READY, HARNESS_FONT_STYLE } from './popup_harness_font.mjs';
import { HARNESS_POPUP_SETTLED } from './popup_harness_settle.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const popupDir = path.resolve(here, '..', '..', 'assets', 'popup');
const extDir = path.resolve(here, '..', '..', '..', 'tools', 'browser-extension', 'vendor');
const read = (p) => fs.readFileSync(p, 'utf8');
const esc = (s) => s.replace(/<\/script/gi, '<\\/script');

function page({
  host = 'doc',
  width = 420,
  height = 520,
  zoom = 1,
  cls = 'fushi-m3e',
  cols = 1,
  entries = 2,
  dicts = 4,
  lines = 26,
  word = '見出し',
  nav = false,
  find = false,
  extraCss = '',
  pageZoom = 1,
}) {
  const data = Array.from({ length: entries }, (_, i) => ({
    expression: `${word}${i}`,
    reading: `みだし${i}`,
    matched: `${word}${i}`,
    deinflectionTrace: [{ name: 'past', description: 'past form' }],
    frequencies: [{ dictionary: 'BCCWJ', frequencies: [{ value: 1200, displayValue: '1200' }] }],
    pitches: [{ dictionary: 'NHK', pitchPositions: [0] }],
    rules: [],
    glossaries: Array.from({ length: dicts }, (_, d) => ({
      dictionary: `辞書${i}-${d}`,
      definitionTags: '',
      termTags: '',
      content: JSON.stringify([
        Array.from({ length: lines }, (_, k) => `釈義 line ${i}-${d}-${k} sample`).join('\n'),
      ]),
    })),
  }));
  const dir = host === 'doc' ? popupDir : extDir;
  const css = read(path.join(dir, host === 'doc' ? 'popup.css' : 'content.css'));
  const hostSetup = host === 'doc'
    ? `document.documentElement.style.zoom = '${zoom}';`
    : `document.documentElement.style.zoom = '${pageZoom}';
       const host = document.getElementById('fushi-popup-host');
       host.style.cssText = 'position:fixed;left:${20 / zoom}px;top:${30 / zoom}px;width:${width / zoom}px;height:${height / zoom}px;overflow-y:auto;zoom:${zoom};background:#fff';
       const shadow = host.attachShadow({ mode: 'open' });
       const st = document.createElement('style');
       st.textContent = '#entries-container{--background-color:#fff;--text-color:#222}' + ${esc(JSON.stringify(css + extraCss))} + '#entries-container{position:static!important;width:100%!important;max-width:none!important;height:auto!important;max-height:none!important;overflow:visible!important;zoom:1!important}';
       const container = document.createElement('div');
       container.id = 'entries-container';
       container.className = ${JSON.stringify(cls)};
       shadow.append(st, container);
       window.__fushiRoot = shadow;`;
  return `<!doctype html><html class="${host === 'doc' ? cls : ''}" data-theme="light"><head><meta charset="utf-8">${HARNESS_FONT_STYLE}
${host === 'doc' ? `<style>:root{--background-color:#fff;--text-color:#222}${css}${extraCss}</style>` : '<style>body{margin:0;height:2000px;}</style>'}
</head><body>
${host === 'doc' ? '<div id="entries-container"></div>' : '<div id="fushi-popup-host"></div>'}
<script>
window.__errors = [];
window.addEventListener('error', (e) => window.__errors.push(String(e.message)));
window.flutter_inappwebview = { callHandler() { return Promise.resolve(null); } };
window.popupNavButtons = ${nav};
window.collapseDictionaries = false;
window.__fushiTocFeatureEnabled = ${find};
document.documentElement.style.setProperty('--dict-columns', '${cols}');
${hostSetup}
</script>
<script>${esc(read(path.join(dir, 'dict-media.js')))}</script>
<script>${esc(read(path.join(dir, 'selection.js')))}</script>
<script>${esc(read(path.join(dir, 'popup.js')))}</script>
<script>
window.lookupEntries = ${esc(JSON.stringify(data))};
${HARNESS_FONT_READY}.then(() => window.renderPopup());
</script></body></html>`;
}

const HELPERS = `${HARNESS_POPUP_SETTLED}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const frames = async (n = 4) => {
  for (let i = 0; i < n; i++) await new Promise((r) => requestAnimationFrame(r));
};
const settleScroll = async () => {
  let last = -1;
  let same = 0;
  while (same < 6) {
    await new Promise((r) => requestAnimationFrame(r));
    await sleep(16);
    const t = scroller().scrollTop;
    same = t === last ? same + 1 : 0;
    last = t;
  }
};
const root = () => window.__fushiRoot || document;
const scroller = () => (window.__fushiRoot ? window.__fushiRoot.host : document.scrollingElement);
const deepHit = (x, y) => {
  let hit = document.elementFromPoint(x, y);
  while (hit && hit.shadowRoot) {
    const inner = hit.shadowRoot.elementFromPoint(x, y);
    if (!inner || inner === hit) break;
    hit = inner;
  }
  return hit;
};
const scanLabelHit = (label, x) => {
  const r = label.getBoundingClientRect();
  const topY = Math.ceil(r.top);
  const botY = Math.floor(r.bottom);
  let blockedTop = 0;
  let firstBlocker = null;
  for (let y = topY; y < botY; y++) {
    const hit = deepHit(x, y);
    if (hit && (hit === label || label.contains(hit))) break;
    blockedTop++;
    if (!firstBlocker) firstBlocker = hit ? (hit.tagName + '.' + hit.className) : 'null';
  }
  return {
    top: +r.top.toFixed(2),
    bottom: +r.bottom.toFixed(2),
    left: +r.left.toFixed(2),
    width: +r.width.toFixed(2),
    height: +r.height.toFixed(2),
    blockedTop,
    firstBlocker,
  };
};
`;

// 旧 WebKit（< 26.4，BUG-4753）：getBoundingClientRect 报的是 (client + scroll) / zoom − scroll，
// zoom 是节点自己的有效 CSS zoom。换上它跑 fn，origRect 仍给真正的客户区框。
const LEGACY_WEBKIT = `
const origRect = Element.prototype.getBoundingClientRect;
const withLegacyRects = async (fn) => {
  const origRectsZoomed = window.fushiSelection.rectsZoomed;
  window.fushiSelection.rectsZoomed = false;
  Element.prototype.getBoundingClientRect = function () {
    const r = origRect.call(this);
    const zoom = window.fushiSelection.effectiveZoomOf(this);
    const toLegacy = (v, s) => (v + s) / zoom - s;
    const left = toLegacy(r.left, window.scrollX), right = toLegacy(r.right, window.scrollX);
    const top = toLegacy(r.top, window.scrollY), bottom = toLegacy(r.bottom, window.scrollY);
    return { left, top, right, bottom, x: left, y: top, width: right - left, height: bottom - top };
  };
  try { return await fn(); } finally {
    Element.prototype.getBoundingClientRect = origRect;
    window.fushiSelection.rectsZoomed = origRectsZoomed;
  }
};
`;

async function runStickyHeaderHitSuite(driver) {
  let passed = 0;
  let failed = 0;

  function ok(cond, msg) {
    if (!cond) throw new Error(msg);
  }

  async function clickAt(x, y) {
    await driver.send('Input.dispatchMouseEvent', {
      type: 'mouseMoved', x, y, button: 'none', clickCount: 0,
    });
    await driver.send('Input.dispatchMouseEvent', {
      type: 'mousePressed', x, y, button: 'left', clickCount: 1,
    });
    await driver.send('Input.dispatchMouseEvent', {
      type: 'mouseReleased', x, y, button: 'left', clickCount: 1,
    });
  }

  async function verifyClickPoints(labelExpr, expectedInitialOpen, tag) {
    const box = await driver.evalHere(`(() => {
      const root = window.__fushiRoot || document;
      const lb = ${labelExpr};
      const r = lb.getBoundingClientRect();
      return {
        x: r.left + Math.min(36, r.width * 0.25),
        top: r.top,
        bottom: r.bottom,
        open: lb.parentElement.open,
      };
    })()`);
    ok(box.open === expectedInitialOpen, `${tag}: initial open=${box.open}, want ${expectedInitialOpen}`);
    let expected = box.open;
    for (const [edgeName, y] of [
      ['top+2', box.top + 2],
      ['center', (box.top + box.bottom) / 2],
      ['bottom-2', box.bottom - 2],
    ]) {
      await clickAt(box.x, y);
      expected = !expected;
      const after = await driver.evalHere(`(async () => {
        await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
        const root = window.__fushiRoot || document;
        const lb = ${labelExpr};
        return { open: lb.parentElement.open, top: lb.getBoundingClientRect().top };
      })()`);
      ok(after.open === expected, `${tag} (${edgeName} @ y=${y.toFixed(1)}): click did not toggle dict (open=${after.open}, want ${expected})`);
      ok(Math.abs(after.top - box.top) <= 1.5, `${tag} (${edgeName}): header jumped from ${box.top.toFixed(1)} to ${after.top.toFixed(1)}`);
    }
    // Restore open state if needed so subsequent checks start open.
    if (expected !== expectedInitialOpen) {
      await clickAt(box.x, (box.top + box.bottom) / 2);
      await driver.evalHere('new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))');
    }
  }

  async function runCase(name, opts, fn) {
    try {
      const vw = opts.host === 'shadow' ? (opts.width || 420) + 60 : (opts.width || 420);
      const vh = opts.host === 'shadow' ? (opts.height || 520) + 60 : (opts.height || 520);
      await driver.send('Emulation.setDeviceMetricsOverride', {
        width: vw, height: vh, deviceScaleFactor: opts.dpr || 1, mobile: !!opts.mobile,
      });
      await driver.evalOnPage(page(opts), `(async () => {
        ${HELPERS}
        await popupSettled(root, ${opts.entries || 2});
        await frames(4);
      })()`);
      await fn();
      const errors = await driver.evalHere('window.__errors');
      ok(errors.length === 0, `page errors: ${JSON.stringify(errors)}`);
      passed++;
      console.log(`ok ${name}`);
    } catch (e) {
      failed++;
      console.error(`FAIL ${name}: ${e && e.message ? e.message : e}`);
    }
  }
  // 1. 滚动前后 + 非 100% 缩放 + 单/多列 + 扩展 shadow 宿主：点标题上缘 / 中央 / 下缘都准。
  for (const [name, opts] of [
    ['baseline-doc-z1-c1', { host: 'doc', width: 420, height: 520, zoom: 1, cols: 1 }],
    ['baseline-doc-z1.25-c2', { host: 'doc', width: 640, height: 520, zoom: 1.25, cols: 2, dpr: 2 }],
    ['baseline-doc-z0.85-c1', { host: 'doc', width: 420, height: 520, zoom: 0.85, cols: 1 }],
    ['baseline-shadow-z1.25-c2', { host: 'shadow', width: 600, height: 460, zoom: 1.25, cols: 2 }],
    ['baseline-shadow-z1.5-apple', { host: 'shadow', width: 480, height: 460, zoom: 1.5, cols: 1, cls: 'fushi-apple' }],
  ]) {
    await runCase(name, opts, async () => {
      const lbExpr = 'root.querySelector(".glossary-group > .dict-label")';
      // Before scroll
      const before = await driver.evalHere(`(() => { ${HELPERS}
        const lb = root().querySelector('.glossary-group > .dict-label');
        return scanLabelHit(lb, lb.getBoundingClientRect().left + 30);
      })()`);
      ok(before.blockedTop === 0, `unscrolled top blocked by ${before.blockedTop}px (${before.firstBlocker})`);
      await verifyClickPoints(lbExpr, true, `${name}/unscrolled`);

      // After scroll (dict-label stuck directly below entry-header)
      const after = await driver.evalHere(`(async () => { ${HELPERS}
        scroller().scrollTop = 240;
        await frames(6);
        const eh = root().querySelector('.entry-header.is-active');
        const lb = root().querySelector('.glossary-group > .dict-label');
        const ehr = eh.getBoundingClientRect();
        const scan = scanLabelHit(lb, lb.getBoundingClientRect().left + 30);
        return { ehBot: +ehr.bottom.toFixed(2), stuck: lb.classList.contains('fushi-stuck'), scan };
      })()`);
      ok(after.stuck, 'dict-label should carry .fushi-stuck after scrolling');
      ok(Math.abs(after.scan.top - after.ehBot) <= 0.6,
        `dict-label top ${after.scan.top} misaligned with entry-header bottom ${after.ehBot}`);
      ok(after.scan.blockedTop === 0,
        `scrolled top blocked by ${after.scan.blockedTop}px (${after.scan.firstBlocker})`);
      await verifyClickPoints(lbExpr, true, `${name}/scrolled`);
    });
  }

  // 2. 内联跳转条（.fushi-nav）在非 100% 缩放下滚动后，按钮排不得向下溢出侵占词条头/标题命中区；
  //    动态改缩放（Ctrl+滚轮 / A−A+）后内联跳转条高度与 --fushi-nav-row 同步更新。
  for (const [name, opts] of [
    ['inline-nav-scroll-doc-z1.5', { host: 'doc', width: 480, height: 520, zoom: 1.5, nav: true }],
    ['inline-nav-scroll-shadow-z1.5', { host: 'shadow', width: 480, height: 460, zoom: 1.5, nav: true }],
    ['inline-nav-scroll-touch-z1.25', { host: 'doc', width: 440, height: 520, zoom: 1.25, nav: true, cls: 'fushi-m3e fushi-touch', mobile: true }],
  ]) {
    await runCase(name, opts, async () => {
      const state = await driver.evalHere(`(async () => { ${HELPERS}
        scroller().scrollTop = 260;
        await frames(6);
        const nav = root().querySelector('.fushi-nav');
        const rail = root().querySelector('.fushi-nav-rail');
        const eh = root().querySelector('.entry-header.is-active');
        const lb = root().querySelector('.glossary-group > .dict-label');
        const navR = nav.getBoundingClientRect();
        const railR = rail.getBoundingClientRect();
        const ehR = eh.getBoundingClientRect();
        const ehHit = deepHit(railR.left + railR.width / 2, ehR.top + 2);
        const scan = scanLabelHit(lb, lb.getBoundingClientRect().left + 30);
        return {
          navTop: +navR.top.toFixed(2),
          navBot: +navR.bottom.toFixed(2),
          railTop: +railR.top.toFixed(2),
          railBot: +railR.bottom.toFixed(2),
          ehTop: +ehR.top.toFixed(2),
          ehBot: +ehR.bottom.toFixed(2),
          ehHitOnHeader: !!(ehHit && (ehHit === eh || eh.contains(ehHit))),
          ehHitDesc: ehHit ? (ehHit.tagName + '.' + ehHit.className) : 'null',
          scan,
        };
      })()`);
      ok(state.railBot <= state.navBot + 0.5,
        `inline nav rail bottom ${state.railBot} overflows .fushi-nav bottom ${state.navBot}`);
      ok(state.railTop >= state.navTop - 0.5,
        `inline nav rail top ${state.railTop} overflows .fushi-nav top ${state.navTop}`);
      ok(Math.abs(state.ehTop - state.navBot) <= 0.6,
        `entry-header top ${state.ehTop} misaligned with nav bottom ${state.navBot}`);
      ok(state.ehHitOnHeader,
        `top of entry-header blocked by ${state.ehHitDesc} instead of .entry-header`);
      ok(Math.abs(state.scan.top - state.ehBot) <= 0.6,
        `dict-label top ${state.scan.top} misaligned with entry-header bottom ${state.ehBot}`);
      ok(state.scan.blockedTop === 0,
        `dict-label top blocked by ${state.scan.blockedTop}px (${state.scan.firstBlocker})`);
      await verifyClickPoints('root.querySelector(".glossary-group > .dict-label")', true, `${name}/scrolled`);
    });
  }

  await runCase('inline-nav-dynamic-zoom', { host: 'doc', width: 480, height: 520, zoom: 1, nav: true }, async () => {
    const state = await driver.evalHere(`(async () => { ${HELPERS}
      document.documentElement.style.zoom = '1.5';
      window.__fushiRelayoutPopupColumns();
      await frames(6);
      scroller().scrollTop = 260;
      await frames(6);
      const nav = root().querySelector('.fushi-nav');
      const rail = root().querySelector('.fushi-nav-rail');
      const eh = root().querySelector('.entry-header.is-active');
      const lb = root().querySelector('.glossary-group > .dict-label');
      const navR = nav.getBoundingClientRect();
      const railR = rail.getBoundingClientRect();
      const ehR = eh.getBoundingClientRect();
      const scan = scanLabelHit(lb, lb.getBoundingClientRect().left + 30);
      return {
        navBot: +navR.bottom.toFixed(2),
        railBot: +railR.bottom.toFixed(2),
        ehTop: +ehR.top.toFixed(2),
        ehBot: +ehR.bottom.toFixed(2),
        scan,
      };
    })()`);
    ok(state.railBot <= state.navBot + 0.5,
      `after dynamic zoom, nav rail bottom ${state.railBot} overflows nav bottom ${state.navBot}`);
    ok(Math.abs(state.ehTop - state.navBot) <= 0.6,
      `after dynamic zoom, entry-header top ${state.ehTop} != nav bottom ${state.navBot}`);
    ok(Math.abs(state.scan.top - state.ehBot) <= 0.6,
      `after dynamic zoom, dict-label top ${state.scan.top} != entry-header bottom ${state.ehBot}`);
    ok(state.scan.blockedTop === 0,
      `after dynamic zoom, dict-label top blocked by ${state.scan.blockedTop}px (${state.scan.firstBlocker})`);
    await verifyClickPoints('root.querySelector(".glossary-group > .dict-label")', true, 'inline-nav-dynamic-zoom');
  });

  // 3. 内容内搜索条（.fushi-find-bar）在窄窗 / 折行 / 非 100% 缩放 / 与跳转条同显 / 改宽与动态缩放下：
  //    --fushi-sticky-top 必须跟踪真实折行高度，绝不盖住词条头与词典标题。
  for (const [name, opts] of [
    ['find-bar-wrap-doc-z1.25-m3e', { host: 'doc', width: 320, height: 520, zoom: 1.25, find: true }],
    ['find-bar-wrap-doc-z1.25-apple', { host: 'doc', width: 360, height: 520, zoom: 1.25, find: true, cls: 'fushi-apple' }],
    ['find-bar-wrap-shadow-z1.5', { host: 'shadow', width: 380, height: 480, zoom: 1.5, find: true }],
    ['find-bar-with-nav-z1.25', { host: 'doc', width: 360, height: 540, zoom: 1.25, nav: true, find: true }],
  ]) {
    await runCase(name, opts, async () => {
      const state = await driver.evalHere(`(async () => { ${HELPERS}
        window.fushiPopupOpenFind();
        await frames(4);
        scroller().scrollTop = 260;
        await frames(6);
        const checkNow = () => {
          const nav = root().querySelector('.fushi-nav');
          const find = root().querySelector('.fushi-find-bar');
          const eh = root().querySelector('.entry-header.is-active');
          const lb = root().querySelector('.glossary-group > .dict-label');
          const navR = nav ? nav.getBoundingClientRect() : null;
          const findR = find.getBoundingClientRect();
          const ehR = eh.getBoundingClientRect();
          const scan = scanLabelHit(lb, lb.getBoundingClientRect().left + 30);
          return {
            navBot: navR ? +navR.bottom.toFixed(2) : null,
            findTop: +findR.top.toFixed(2),
            findBot: +findR.bottom.toFixed(2),
            ehTop: +ehR.top.toFixed(2),
            ehBot: +ehR.bottom.toFixed(2),
            scan,
          };
        };
        const beforeQuery = checkNow();
        const inp = root().querySelector('.fushi-find-input');
        inp.value = 'line';
        inp.dispatchEvent(new Event('input', { bubbles: true }));
        await sleep(180);
        await settleScroll();
        scroller().scrollTop = 260;
        await frames(6);
        const afterQuery = checkNow();
        return { beforeQuery, afterQuery };
      })()`);
      for (const [phase, s] of [['open', state.beforeQuery], ['query', state.afterQuery]]) {
        if (s.navBot !== null) {
          ok(Math.abs(s.findTop - s.navBot) <= 0.8,
            `${phase}: find bar top ${s.findTop} misaligned with nav bottom ${s.navBot}`);
        }
        ok(s.findBot <= s.ehTop + 0.6,
          `${phase}: find bar bottom ${s.findBot} overlaps entry-header top ${s.ehTop}`);
        ok(Math.abs(s.ehTop - s.findBot) <= 1.0,
          `${phase}: entry-header top ${s.ehTop} drifted from find bar bottom ${s.findBot}`);
        ok(Math.abs(s.scan.top - s.ehBot) <= 0.6,
          `${phase}: dict-label top ${s.scan.top} misaligned with entry-header bottom ${s.ehBot}`);
        ok(s.scan.blockedTop === 0,
          `${phase}: dict-label top blocked by ${s.scan.blockedTop}px (${s.scan.firstBlocker})`);
      }
      await verifyClickPoints('root.querySelector(".glossary-group > .dict-label")', true, name);
    });
  }

  await runCase('find-bar-resize-and-zoom', { host: 'doc', width: 560, height: 520, zoom: 1, find: true }, async () => {
    await driver.evalHere(`(async () => { ${HELPERS}
      window.fushiPopupOpenFind();
      await frames(4);
      scroller().scrollTop = 260;
      await frames(4);
    })()`);
    // Shrink viewport & bump zoom so find bar wraps from 1 row to multi-row
    await driver.send('Emulation.setDeviceMetricsOverride', {
      width: 320, height: 520, deviceScaleFactor: 1, mobile: false,
    });
    const state = await driver.evalHere(`(async () => { ${HELPERS}
      document.documentElement.style.zoom = '1.35';
      window.__fushiRelayoutPopupColumns();
      await frames(8);
      const find = root().querySelector('.fushi-find-bar');
      const eh = root().querySelector('.entry-header.is-active');
      const lb = root().querySelector('.glossary-group > .dict-label');
      const findR = find.getBoundingClientRect();
      const ehR = eh.getBoundingClientRect();
      const scan = scanLabelHit(lb, lb.getBoundingClientRect().left + 30);
      return { findBot: +findR.bottom.toFixed(2), ehTop: +ehR.top.toFixed(2), ehBot: +ehR.bottom.toFixed(2), scan };
    })()`);
    ok(state.findBot <= state.ehTop + 0.6,
      `after resize+zoom, find bar bottom ${state.findBot} overlaps entry-header top ${state.ehTop}`);
    ok(state.scan.blockedTop === 0,
      `after resize+zoom, dict-label top blocked by ${state.scan.blockedTop}px (${state.scan.firstBlocker})`);
    await verifyClickPoints('root.querySelector(".glossary-group > .dict-label")', true, 'find-bar-resize-and-zoom');
  });

  // 4. 词头高行高（自定义字体 / 印地语等）：.expression-scroll 的下行部负外边距留量（BUG-6138）
  //    在吸顶词条头里不得向下逸出盖住词典标题上缘。
  await runCase('stuck-entry-header-tall-expression-z1.25', {
    host: 'doc',
    width: 420,
    height: 520,
    zoom: 1.25,
    word: 'a',
    extraCss: '\n.expression { line-height: 2.2 !important; }',
  }, async () => {
    const state = await driver.evalHere(`(async () => { ${HELPERS}
      scroller().scrollTop = 240;
      await frames(6);
      const eh = root().querySelector('.entry-header.is-active');
      const es = eh.querySelector('.expression-scroll');
      const lb = root().querySelector('.glossary-group > .dict-label');
      const esR = es.getBoundingClientRect();
      const scan = scanLabelHit(lb, esR.left + Math.min(20, esR.width / 2));
      return { stuck: eh.classList.contains('is-stuck'), scan };
    })()`);
    ok(state.stuck, 'entry-header should be stuck');
    ok(state.scan.blockedTop === 0,
      `tall expression overflow blocked top ${state.scan.blockedTop}px of dict-label (${state.scan.firstBlocker})`);
    await verifyClickPoints('root.querySelector(".glossary-group > .dict-label")', true, 'tall-expression');
  });

  // 5. 旧 WebKit（< 26.4，BUG-4753）坐标系：getBoundingClientRect 除过 zoom 时，吸顶判据与
  //    点击粘顶标题后的滚动补偿都走 __fushiClientRect（视觉 px），不混用两套坐标。
  await runCase('legacy-webkit-rect-space-zoom-1.5', {
    host: 'doc',
    width: 480,
    height: 520,
    zoom: 1.5,
    cols: 1,
  }, async () => {
    const res = await driver.evalHere(`(async () => { ${HELPERS} ${LEGACY_WEBKIT}
      scroller().scrollTop = 240;
      await frames(6);
      const eh = root().querySelector('.entry-header.is-active');
      const card = root().querySelector('.glossary-group');
      const lb = card.querySelector('summary.dict-label');
      const realHeadH = eh.getBoundingClientRect().height;
      const realLbTop = lb.getBoundingClientRect().top;
      return withLegacyRects(() => {
        const reportedHeadH = __fushiHeadHeight();
        __fushiUpdateStuckHeaders();
        const stuckBefore = lb.classList.contains('fushi-stuck');
        const toggled = __fushiToggleStuckDictionary(card, lb);
        const afterTop = origRect.call(lb).top;
        return {
          realHeadH: +realHeadH.toFixed(2),
          reportedHeadH: +reportedHeadH.toFixed(2),
          stuckBefore,
          toggled,
          openAfter: card.open,
          realLbTop: +realLbTop.toFixed(2),
          afterTop: +afterTop.toFixed(2),
        };
      });
    })()`);
    ok(Math.abs(res.reportedHeadH - res.realHeadH) <= 0.5,
      `legacy WebKit __fushiHeadHeight=${res.reportedHeadH}, want ${res.realHeadH}`);
    ok(res.stuckBefore === true, 'legacy WebKit dict-label should stay .fushi-stuck');
    ok(res.toggled === true && res.openAfter === false,
      `legacy WebKit __fushiToggleStuckDictionary failed: ${JSON.stringify(res)}`);
    ok(Math.abs(res.afterTop - res.realLbTop) <= 1.5,
      `legacy WebKit collapse drifted dict-label from ${res.realLbTop} to ${res.afterTop}`);
  });

  // 6. 旧 WebKit：MDX 页内跳转的落点、内容内搜索命中框、交给宿主的嵌套查词锚点都是客户区坐标。
  for (const [name, opts] of [
    ['legacy-webkit-jump-doc-z1.5', { host: 'doc', width: 480, height: 520, zoom: 1.5 }],
    ['legacy-webkit-jump-shadow-z1.5', { host: 'shadow', width: 480, height: 460, zoom: 1.5 }],
  ]) await runCase(name, opts, async () => {
    const res = await driver.evalHere(`(async () => { ${HELPERS} ${LEGACY_WEBKIT}
      const calls = [];
      const bridge = window.flutter_inappwebview.callHandler;
      window.flutter_inappwebview.callHandler = (...args) => { calls.push(args); return bridge(...args); };
      const target = root().querySelectorAll('.glossary-group')[2].querySelector('.glossary-content');
      const jumped = await withLegacyRects(async () => {
        scrollPopupToElementOffset(target, 40);
        await settleScroll();
        return {
          line: __fushiStickyLine(),
          head: origRect.call(root().querySelector('.entry-header.is-active')).bottom,
          top: origRect.call(target).top + 40 * 1.5,
        };
      });
      const expression = root().querySelector('.entry-header.is-active .expression');
      const real = origRect.call(expression);
      const walker = document.createTreeWalker(target, NodeFilter.SHOW_TEXT);
      const range = document.createRange();
      range.selectNodeContents(walker.nextNode());
      const realRange = range.getBoundingClientRect();
      const rangeRect = Range.prototype.getBoundingClientRect;
      const anchored = await withLegacyRects(async () => {
        Range.prototype.getBoundingClientRect = () => {
          const t = (v, s) => (v + s) / 1.5 - s;
          const left = t(realRange.left, scrollX), right = t(realRange.right, scrollX);
          const top = t(realRange.top, scrollY), bottom = t(realRange.bottom, scrollY);
          return { left, top, right, bottom, x: left, y: top, width: right - left, height: bottom - top };
        };
        try {
          expression.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
          const r = __fushiClientRangeRect(range);
          return { x: r.left - realRange.left, y: r.top - realRange.top };
        } finally { Range.prototype.getBoundingClientRect = rangeRect; }
      });
      const link = calls.find((c) => c[0] === 'onLinkClick');
      return { jumped, anchored, link: link && { dx: link[2].x - real.left, dy: link[2].y - real.top } };
    })()`);
    ok(Math.abs(res.jumped.line - res.jumped.head) <= 0.6, `sticky line ${JSON.stringify(res.jumped)}`);
    ok(Math.abs(res.jumped.top - res.jumped.line) <= 1.5,
      `page jump landed at ${res.jumped.top}, want ${res.jumped.line}`);
    ok(Math.abs(res.anchored.x) <= 0.5 && Math.abs(res.anchored.y) <= 0.5, `range rect off ${JSON.stringify(res.anchored)}`);
    ok(res.link && Math.abs(res.link.dx) <= 0.5 && Math.abs(res.link.dy) <= 0.5, `lookup anchor off ${JSON.stringify(res.link)}`);
  });

  // 7. 扩展弹窗挂在网页 <body> 下：网页自己写了 CSS zoom、或入场动画还在缩放时，条的布局高与
  //    粘顶线仍按元素实际画出来的比例换算。
  for (const pageZoom of [1.2, 0.8]) {
    await runCase(`host-page-zoom-${pageZoom}-find-bar`,
      { host: 'shadow', width: 480, height: 460, zoom: 1.25, find: true, pageZoom }, async () => {
      const s = await driver.evalHere(`(async () => { ${HELPERS}
        window.fushiPopupOpenFind();
        await frames(4);
        scroller().scrollTop = 260;
        await frames(6);
        const bar = root().querySelector('.fushi-find-bar');
        const layout = parseFloat(getComputedStyle(bar).height);
        const r = {
          layout, measured: __fushiElementLayoutHeight(bar),
          barBottom: bar.getBoundingClientRect().bottom, line: __fushiHeadLine(),
          head: root().querySelector('.entry-header.is-active').getBoundingClientRect().top,
        };
        const drawn = bar.getBoundingClientRect().height;
        bar.style.setProperty('animation', 'none', 'important');
        bar.style.setProperty('transition', 'none', 'important');
        bar.style.setProperty('transform', 'scale(0.9)', 'important');
        r.shrunk = bar.getBoundingClientRect().height / drawn;
        r.scaled = __fushiElementLayoutHeight(bar);
        return r;
      })()`);
      ok(Math.abs(s.measured - s.layout) <= 0.3, `layout height ${s.measured}, want ${s.layout}`);
      ok(Math.abs(s.shrunk - 0.9) <= 0.02, `bar did not scale: ${s.shrunk}`);
      ok(Math.abs(s.scaled - s.layout) <= 0.3, `layout height under scale ${s.scaled}, want ${s.layout}`);
      ok(Math.abs(s.line - s.barBottom) <= 0.8, `head line ${s.line}, want ${s.barBottom}`);
      ok(Math.abs(s.head - s.barBottom) <= 0.8, `entry header ${s.head}, want ${s.barBottom}`);
    });
  }
  return { passed, failed };
}

if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}
const driver = await launchChromeDriver();
let result;
try {
  result = await runStickyHeaderHitSuite(driver);
} finally {
  driver.close();
}
if (result.failed) process.exit(1);
console.log(`PASS popup sticky header hit (${result.passed} scenarios)`);
