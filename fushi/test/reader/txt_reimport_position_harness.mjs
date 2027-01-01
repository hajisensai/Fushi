// 见 txt_reimport_position_test.dart：按存着的章内字数打开一章，核对屏上就是那一句。
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { readPayload } from './reader_harness_support.js';

const payload = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}

const FRAMES = 'new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))';
const failures = [];
const driver = await launchChromeDriver();
try {
  await driver.send('Emulation.setDeviceMetricsOverride',
    { width: 420, height: 760, deviceScaleFactor: 1, mobile: false });
  for (const page of payload.pages) {
    await driver.load(page.html);
    const restored = await driver.evalHere(`(async () => {
      await document.fonts.ready;
      const done = new Promise((r) => { window.flutter_inappwebview = { callHandler: (name) => {
        if (name === 'onRestoreComplete') r(true); return Promise.resolve(null); } }; });
      ${payload.bridge}
      ${page.boot}
      const ok = await Promise.race([done, new Promise((r) => setTimeout(() => r(false), 20000))]);
      await ${FRAMES};
      return ok; })()`);
    if (restored !== true) failures.push(`${page.name}: the engine never reported onRestoreComplete`);
    const seen = await driver.evalHere(`(() => {
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      for (let n = walker.nextNode(); n; n = walker.nextNode()) {
        const at = n.data.indexOf(${JSON.stringify(payload.marker)});
        if (at < 0) continue;
        const range = document.createRange();
        range.setStart(n, at);
        range.setEnd(n, at + 1);
        const r = range.getBoundingClientRect();
        if (r.width > 0 && r.left >= 0 && r.right <= innerWidth && r.top >= 0 && r.bottom <= innerHeight) return 'visible';
        return JSON.stringify(r);
      }
      return 'absent'; })()`);
    if (seen !== 'visible') failures.push(`${page.name}: the saved sentence is not on screen (${seen})`);
  }
} finally {
  driver.close();
}
if (failures.length) {
  console.log(failures.join('\n'));
  process.exit(1);
}
console.log(`PASS ${payload.pages.length} modes`);
