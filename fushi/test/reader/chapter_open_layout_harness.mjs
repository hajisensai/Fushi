// 开章只排一次版（见 chapter_open_layout_test.dart）：真 Chrome 里打开生产下发的章节文档、
// 装引擎，用 Performance.getMetrics 的 LayoutCount 数排版次数。
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { readPayload } from './reader_harness_support.js';

const payload = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}

const FRAMES = 'new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))';
// 装引擎允许的排版次数：读滚动位置 / 首屏核实 / 屏内墨迹居中这类与章长无关的少数几次。
const MAX_LAYOUTS = 12;
const failures = [];
const driver = await launchChromeDriver();

async function layouts() {
  const { metrics } = await driver.send('Performance.getMetrics', {});
  return metrics.find((m) => m.name === 'LayoutCount').value;
}

async function open(page, boot) {
  await driver.load(page.html);
  await driver.evalHere(`(async () => { await document.fonts.ready; await ${FRAMES}; return 0; })()`);
  await driver.evalHere(`(() => { window.__restored = new Promise((r) => { window.__markRestored = r; });
    window.flutter_inappwebview = { callHandler: (name) => {
      if (name === 'onRestoreComplete') window.__markRestored(true); return Promise.resolve(null); } };
    ${page.bridge}
    return 0; })()`);
  const style = await driver.evalHere("document.documentElement.getAttribute('style')");
  const before = await layouts();
  const restored = await driver.evalHere(`(async () => { ${boot}
    return Promise.race([window.__restored, new Promise((r) => setTimeout(() => r(false), 20000))]); })()`);
  const count = (await layouts()) - before;
  const after = await driver.evalHere("document.documentElement.getAttribute('style')");
  return { restored, count, style, after };
}

try {
  await driver.send('Performance.enable', {});
  await driver.send('Emulation.setDeviceMetricsOverride',
    { width: 420, height: 760, deviceScaleFactor: 1, mobile: false });
  for (const page of payload.pages) {
    const ok = (cond, msg) => { if (!cond) failures.push(`${page.name}: ${msg}`); };
    const opened = await open(page, page.boot);
    ok(opened.restored === true, 'the engine never reported onRestoreComplete');
    // 长段那几屏必须实测，屏数由正文决定；其余 160 段不许逐屏量。
    const budget = page.vn ? MAX_LAYOUTS + await driver.evalHere(
      '12 * window.fushiReader.screens.filter((s) => !s.standalone && ' +
      'window.fushiReader.screenEndRawCount(s) - window.fushiReader.screenStartRawCount(s) > 80).length')
      : MAX_LAYOUTS;
    ok(opened.count <= budget, `installing the engine laid the chapter out ${opened.count} times (> ${budget})`);
    ok(opened.style === opened.after,
      `the engine rewrote the geometry the head had set:\n  ${opened.style}\n  ${opened.after}`);
    // 420 − 13 − 13 − 7 − 4 − 22 = 361：双页除不尽，右边距多 1；单页就是取整后的边距。
    ok(opened.style.includes(`--reader-margin-right: ${page.double ? 14 : 13}px`),
      `unexpected right margin: ${opened.style}`);
    const image = await driver.evalHere(`(() => { const v = '--fushi-image-max-width';
      return { img: getComputedStyle(document.querySelector('img')).getPropertyValue(v),
        root: getComputedStyle(document.documentElement).getPropertyValue(v) }; })()`)
      .catch(() => null);
    // VN 只有显示到那一屏时图片才在文档里。
    if (!page.vn) {
      ok(/^\d/.test(image.img), `images do not see their size limit (${image.img})`);
      ok(image.root === '', 'the image limit is back on the root element');
    }
    if (page.vn) {
      const refit = await driver.evalHere(`(() => { const r = window.fushiReader;
        const table = () => r.screens.map((s) => [r.screenStartRawCount(s), r.screenEndRawCount(s)].join('-')).join(' ');
        const assumed = r.screens.filter((s) => s.fitAssumed).length;
        const right = table();
        r.sourceFitBasis.spans.forEach((s) => { s.extent = 0.01; });
        r.refitScreens();
        const wrong = table();
        const long = r.screens.findIndex((s) => r.screenEndRawCount(s) - r.screenStartRawCount(s) > 400);
        if (long >= 0) r.renderScreen(long);
        const shown = { root: r.screen, content: r.screen.firstElementChild };
        return { assumed, long, corrected: table() === right, differed: wrong !== right,
          fits: r.measuredContentFits(shown), left: r.screens.filter((s) => s.fitAssumed).length }; })()`);
      ok(refit.assumed > 100, `only ${refit.assumed} screens skipped measuring`);
      ok(refit.differed && refit.long >= 0, 'the poisoned estimate did not merge the long paragraph (test is vacuous)');
      ok(refit.corrected && refit.fits && refit.left === 0,
        `a wrong estimate survived being displayed: ${JSON.stringify(refit)}`);
      // 估错的屏表里两个长段各占一屏：跳转后必须停在实测屏表里目标所在的那一屏。
      const landed = await driver.evalHere(`(async () => { const r = window.fushiReader;
        const exact = r.screens;
        const start = (s) => r.screenStartCharCount(s), raw = (s) => r.screenStartRawCount(s);
        const last = exact.length - 1;
        const short = exact.findIndex((s, i) => i > 160 && r.screenEndRawCount(s) - raw(s) < 10);
        const poison = () => {
          r.sourceFitBasis = { blocks: [{}], spans: [{ startRaw: 0, endRaw: 1e9, extent: 0.01, evenText: false }],
            inlineSize: 1000, type: r.typeSizeOf(document.body) };
          r.refitScreens(); return r.screens.length < exact.length; };
        const out = { vacuous: [], short };
        const at = async (name, want, go) => { if (!poison()) out.vacuous.push(name); await go();
          out[name] = [r.currentScreenIndex, want]; };
        await at('chapterEnd', last, () => r.restoreProgress(0.99));
        await at('charOffset', last - 1, () => r.restoreToCharOffset(start(exact[last - 1]) + 3));
        await at('back', short - 1, () => { r.currentScreenIndex = r.screens.findIndex((s) => raw(s) === raw(exact[short]));
          r.paginate('backward'); });
        return out; })()`);
      ok(landed.short > 160 && landed.vacuous.length === 0, `the jump cases are vacuous: ${JSON.stringify(landed)}`);
      for (const name of ['chapterEnd', 'charOffset', 'back']) {
        ok(landed[name][0] === landed[name][1],
          `${name}: a wrong estimate moved the landing screen to ${landed[name][0]}, expected ${landed[name][1]}`);
      }
    }
    const stale = await open(page, page.bootResized);
    ok(stale.restored === true, 'the engine never reported onRestoreComplete after a resize');
    const height = await driver.evalHere(`(() => { const s = document.documentElement.style;
      return { page: parseFloat(s.getPropertyValue('--reader-viewport-height')),
        margin: parseFloat(s.getPropertyValue('--reader-margin-top')) }; })()`);
    ok(height.margin === page.resizedHeight * 0.02, `margin kept the head's stale height: ${height.margin}`);
    if (!page.name.startsWith('continuous')) {
      ok(height.page === page.resizedHeight, `page height kept the head's stale value: ${height.page}`);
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
