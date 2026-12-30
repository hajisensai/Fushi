// 书自带样式 × 阅读器设置（author_styles.js）的真 Chrome 行为测试跑手，由
// reader_author_ink_test.dart / reader_author_typography_test.dart 执行，payload 经 stdin 送入。
//
// 每页按生产的下发方式打开一章（净化链产物 + 阅读器样式 + 引擎 + boot），然后依次执行 steps：
// 有 css 的先经引擎的换样式入口（beginStyleReanchor → commitStyleReanchor）换样式，再逐个元素读
// 计算样式与期望比对。VN 逐屏克隆，元素不在当前屏时翻到它那一屏；`章号:id` 指无缝衔接的邻章。
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { readPayload } from './reader_harness_support.js';

const payload = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}

const LIBRARY = `
  window.__frames = () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  window.__host = (chapter) => Array.from(document.querySelectorAll('fushi-seamless-chapter'))
    .find((h) => h.getAttribute('data-chapter') === String(chapter));
  window.__find = (name) => {
    const at = name.indexOf(':');
    if (at > 0) {
      const chapter = Number(name.slice(0, at));
      if (window.__fushiSeamless.activeChapter === chapter) return document.getElementById(name.slice(at + 1));
      const host = __host(chapter);
      return host && host.shadowRoot.getElementById(name.slice(at + 1));
    }
    let el = document.getElementById(name);
    const r = window.fushiReader;
    for (let i = 0; !el && r.renderScreen && i < r.screens.length; i++) {
      r.renderScreen(i);
      el = document.getElementById(name);
    }
    return el;
  };
  window.__read = (names, prop) => names.map((name) => {
    const el = __find(name);
    if (!el) return 'missing';
    if (prop === 'advance') {
      const range = document.createRange();
      range.selectNodeContents(el);
      return String(Math.round(range.getBoundingClientRect().width));
    }
    return getComputedStyle(el).getPropertyValue(prop);
  });
  window.__restyle = async (css) => {
    const r = window.fushiReader;
    r.beginStyleReanchor(document.getElementById('fushi-reader-style'), css);
    await __frames();
    r.commitStyleReanchor();
    await __frames();
  };
  window.__until = async (test) => {
    for (let i = 0; i < 400 && !test(); i++) await new Promise((r) => setTimeout(r, 10));
    return test();
  };`;

const failures = [];
const driver = await launchChromeDriver();
try {
  await driver.send('Emulation.setDeviceMetricsOverride',
    { width: 420, height: 760, deviceScaleFactor: 1, mobile: false });
  for (const page of payload.pages) {
    await driver.load(page.html);
    const restored = await driver.evalHere(`(async () => {
      const files = ${JSON.stringify(page.files || {})};
      window.fetch = (url) => Promise.resolve(files[url] === undefined
        ? new Response('', { status: 404 }) : new Response(files[url], { status: 200 }));
      const done = new Promise((r) => { window.__restored = r; });
      window.flutter_inappwebview = { callHandler: (name) => {
        if (name === 'onRestoreComplete') window.__restored(true); return Promise.resolve(null); } };
      ${page.bridge}
      ${LIBRARY}
      ${page.boot}
      return Promise.race([done, new Promise((r) => setTimeout(() => r(false), 20000))]); })()`);
    if (restored !== true) failures.push(`${page.name}: the engine never reported onRestoreComplete`);
    for (const step of page.steps) {
      const at = `${page.name} / ${step.name}`;
      if (step.css) await driver.evalHere(`(async () => { await __restyle(${JSON.stringify(step.css)}); return 0; })()`);
      if (step.mounted !== undefined) {
        const ok = await driver.evalHere(`__until(() => !!__host(${step.mounted}))`);
        if (!ok) failures.push(`${at}: chapter ${step.mounted} never mounted`);
      }
      if (step.promote !== undefined) {
        const ok = await driver.evalHere(`(async () => { const host = __host(${step.promote});
          const done = window.__fushiSeamless.promote(host); await __frames();
          return done && window.__fushiSeamless.activeChapter === ${step.promote}; })()`);
        if (!ok) failures.push(`${at}: chapter ${step.promote} was not promoted`);
      }
      const toggle = (on) => driver.evalHere(`(() => {
        for (const [name, cls] of Object.entries(${JSON.stringify(step.classes || {})})) __find(name).classList.toggle(cls, ${on});
        return 0; })()`);
      if (step.classes) await toggle(true);
      for (const [prop, expected] of Object.entries(step.expect || {})) {
        const names = Object.keys(expected);
        const got = await driver.evalHere(`__read(${JSON.stringify(names)}, ${JSON.stringify(prop)})`);
        names.forEach((name, i) => {
          if (got[i] !== expected[name]) {
            failures.push(`${at}: ${name} ${prop} = ${got[i]}, expected ${expected[name]}`);
          }
        });
      }
      if (step.classes) await toggle(false);
    }
  }
} finally {
  driver.close();
}
if (failures.length) {
  console.log(failures.join('\n'));
  process.exit(1);
}
console.log(`PASS ${payload.pages.length} pages`);
