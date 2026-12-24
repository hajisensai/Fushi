// 章节文档的结构与引擎下发失败（见 chapter_engine_missing_test.dart）：真 Chrome 里打开每一页，
// 依次执行 steps 里的脚本，把每步的返回值原样交回 Dart 断言。
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { readPayload } from './reader_harness_support.js';

const payload = readPayload();
if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}
const driver = await launchChromeDriver();
const results = {};
try {
  for (const page of payload.pages) {
    await driver.load(page.html);
    results[page.name] = [];
    for (const step of page.steps) results[page.name].push(await driver.evalHere(step));
  }
} finally {
  driver.close();
}
console.log(`RESULT ${JSON.stringify(results)}`);
