// BUG-6194 真 Chromium 探针：竖排纵中横（text-combine-upright）在「首次布局 → 揭幕 → 换样式」
// 之后是否仍在列内居中。
//
// 起因是反馈 yL-0SNp6Da（GitHub #5147）：称 Chromium 160 里纵中横首次布局居中，之后任何由样式
// 变更触发的重排都会让它贴向行的一侧。这个探针按生产装配把章节跑起来再量字形，量的是
// 「居中」这个行为本身（截图像素），不是某种规避的实现步骤：
//
// - 章节文档与装章产物同形：`#fushi-cloak` 在 head 最前、原书 CSS、viewport meta、
//   `#fushi-reader-style` 是 `ReaderContentStyles.css` 的生产输出；文档加载完后一次求值
//   事件发送口 + 完整引擎源码，再 `__fushiEngine.install(config)`（遮罩由引擎自己移除）。
// - 换样式走生产调用 `beginStyleReanchorInvocation` → `commitStyleReanchorInvocation`，各只差
//   一项设置：字号 / 主题 / 上边距；另有一组视口改尺寸（`updatePageSize`，只改 CSS 变量）。
// - 三种 view mode × 有无 DOCTYPE（EPUB 章节多数没有，即 quirks 模式）各跑一遍。
// - 判据：每个可见的纵中横，其墨迹包围盒在块轴（竖排的横向）上的中点，与同一列里紧邻的
//   参照字「田」的墨迹中点相差不超过 TOLERANCE_EM；贴边时这个差是半个行距余量
//   （(行高 − 1em) / 2，默认排版约 0.32em）。换样式前后都判，另判同一个纵中横换样式前后
//   的偏移之差不超过 DRIFT_PX。
//
//   flutter test test/reader/reader_headless_shell_dump_test.dart --no-pub   # 写夹具到 systemTemp
//   node tool/reader_pitch_headless/tcy_style_change_probe.mjs
// 退出码 0 = 全部居中；1 = 有纵中横偏离列中线（或一个都没量到）。
// CHROME_PATH 指定要验的 Chromium（如 Chrome for Testing 某个版本的 chrome.exe）；OUT_DIR 给出
// 目录时每组存换样式前后的整屏截图。要用完整的 Chrome：chrome-headless-shell 的字形在首次布局
// 时就比参照字偏左 1.5～4.5px（159 与 160 相同，不换样式也在，是那个二进制的字体渲染，不是本
// 探针要查的现象），绝对居中的判据在它上面会红，前后之差的判据照样成立。
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { launchChromeDriver } from './cdp_client.mjs';
import { decodePng, pngPixel } from './png.mjs';

const W = 420, H = 760;
const TOLERANCE_EM = 0.12;
const MODES = ['paginated', 'continuous', 'vn'];
const DRIFT_PX = 1.5;
const OUT_DIR = process.env.OUT_DIR || '';
let viewportHeight = H;

// 常见 EPUB 的纵中横写法（电书协模板的 .tcy）。
const BOOK_CSS = 'p { margin: 0; } ' +
  '.tcy { -webkit-text-combine: horizontal; -epub-text-combine: horizontal; text-combine-upright: all; }';
const TCY_SAMPLES = ['12', '88', '!?', '2024', 'A1'];
const FILLER = '吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。';

function chapterHtml(baseCss, doctype) {
  const marked = TCY_SAMPLES.map((s) =>
    `<p><span class="ref">田</span><span class="tcy">${s}</span>田と書いた。${FILLER}</p>`).join('\n');
  const rest = Array.from({ length: 30 }, (_, k) => `<p>【${k}】${FILLER}${FILLER}</p>`).join('\n');
  return `${doctype ? '<!DOCTYPE html>' : ''}<html lang="ja"><head><meta charset="utf-8"/>
<style id="fushi-cloak">body{visibility:hidden!important}</style>
<style>${BOOK_CSS}</style>
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no"/>
<style id="fushi-reader-style">
${baseCss}
</style></head>
<body>
${marked}
${rest}
</body></html>`;
}

// 页面内：每个在视口里可见的纵中横，配上同一列里离它最近的参照字。坐标是客户区坐标。
const COLLECT = `(() => {
  const vw = window.innerWidth, vh = window.innerHeight;
  const visible = (r) => r.width > 0 && r.height > 0 && r.right > 0 && r.left < vw && r.bottom > 0 && r.top < vh;
  const box = (r) => ({ x: r.left, y: r.top, w: r.width, h: r.height });
  const refs = Array.from(document.querySelectorAll('.ref')).map((e) => e.getBoundingClientRect()).filter(visible);
  const out = [];
  for (const el of document.querySelectorAll('.tcy')) {
    const r = el.getBoundingClientRect();
    if (!visible(r)) continue;
    const cs = getComputedStyle(el);
    if (cs.visibility !== 'visible') continue;
    const cx = r.left + r.width / 2;
    let best = null;
    for (const f of refs) {
      if (cx < f.left || cx > f.right) continue;
      const d = Math.abs(f.bottom - r.top);
      if (!best || d < best.d) best = { d, f };
    }
    if (!best) continue;
    out.push({
      text: el.textContent, tcy: box(r), ref: box(best.f),
      combine: cs.textCombineUpright, fontSize: parseFloat(cs.fontSize),
    });
  }
  return out;
})()`;

const FRAMES = 'new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// 截取以 centerX 为中线、宽 2*half 的一条，返回墨迹（与背景色差明显的像素）包围盒在横向上的
// 中点相对 centerX 的偏移（px）；没有墨迹返回 null。
async function inkCenterOffset(driver, centerX, half, top, height) {
  // 贴着视口边的列（竖排首列在最右）截取范围收进视口，字形本身不会画到视口外。
  const x0 = Math.max(0, Math.round(centerX - half));
  const x1 = Math.min(W, Math.round(centerX + half));
  const y0 = Math.max(0, Math.floor(top));
  const y1 = Math.min(viewportHeight, Math.ceil(top + height));
  if (x1 <= x0 || y1 <= y0) return null;
  const clip = { x: x0, y: y0, width: x1 - x0, height: y1 - y0 };
  const image = decodePng(Buffer.from(await driver.capture(clip), 'base64'));
  const bg = pngPixel(image, 0, 0);
  let min = Infinity, max = -Infinity;
  for (let y = 0; y < image.height; y++) {
    for (let x = 0; x < image.width; x++) {
      const p = pngPixel(image, x, y);
      const diff = Math.abs(p[0] - bg[0]) + Math.abs(p[1] - bg[1]) + Math.abs(p[2] - bg[2]);
      if (diff > 120) { if (x < min) min = x; if (x > max) max = x; }
    }
  }
  if (max < 0) return null;
  return (min + max + 1) / 2 - (centerX - clip.x);
}

async function measure(driver) {
  const items = await driver.evalHere(COLLECT);
  const out = [];
  for (const it of items) {
    // 参照字的盒中线就是列中线；截取宽度取纵中横自己的行内盒宽（竖排下是它占的列宽），
    // 不会碰到相邻列。
    const center = it.ref.x + it.ref.w / 2;
    const half = Math.max(8, Math.floor(Math.max(it.ref.w, it.fontSize) / 2) + 3);
    const tcyInk = await inkCenterOffset(driver, center, half, it.tcy.y, it.tcy.h);
    const refInk = await inkCenterOffset(driver, center, half, it.ref.y, it.ref.h);
    if (tcyInk === null || refInk === null) continue;
    out.push({
      text: it.text, combine: it.combine, fontSize: it.fontSize,
      offset: +(tcyInk - refInk).toFixed(2),
      boxOffset: +((it.tcy.x + it.tcy.w / 2) - center).toFixed(2),
    });
  }
  return out;
}

async function shot(driver, name) {
  if (!OUT_DIR) return;
  fs.mkdirSync(OUT_DIR, { recursive: true });
  const png = await driver.send('Page.captureScreenshot', { format: 'png' });
  fs.writeFileSync(path.join(OUT_DIR, name + '.png'), Buffer.from(png.data, 'base64'));
}

async function openChapter(driver, fixture, doctype) {
  viewportHeight = H;
  await driver.send('Emulation.setDeviceMetricsOverride', { width: W, height: H, deviceScaleFactor: 1, mobile: false });
  await driver.load(chapterHtml(fixture.baseCss, doctype));
  // 首次布局发生在遮罩下、引擎装上之前：与装章时「文档先渲染、引擎随后注入」同序。
  await driver.evalHere(FRAMES);
  await driver.evalHere(`(() => {
    window.__calls = [];
    window.flutter_inappwebview = { callHandler: function(name) { window.__calls.push(name); return Promise.resolve(null); } };
  })()`);
  const config = { ...fixture.config, dartPageWidth: W, dartPageHeight: H };
  await driver.evalHere(`(() => { (0, eval)(${JSON.stringify(fixture.bridge + '\n' + fixture.engine)}); ` +
    `window.__fushiEngine.install(${JSON.stringify(config)}); })()`);
  for (let i = 0; i < 80; i++) {
    const ready = await driver.evalHere(
      "!document.getElementById('fushi-cloak') && window.__calls.indexOf('onRestoreComplete') >= 0");
    if (ready) break;
    if (i === 79) throw new Error('reader did not finish restoring (no onRestoreComplete / cloak still present)');
    await sleep(100);
  }
  await driver.evalHere(FRAMES);
  await sleep(150);
}

const CHANGES = {
  font: (fixture) => fixture.changes.font,
  theme: (fixture) => fixture.changes.theme,
  margin: (fixture) => fixture.changes.margin,
  // 视口改尺寸：不换样式表，只经 updatePageSize 改根元素上的 CSS 变量。
  resize: null,
};

let failures = 0;
let measured = 0;
function judge(label, rows) {
  for (const row of rows) {
    measured++;
    const limit = TOLERANCE_EM * row.fontSize;
    const ok = row.combine !== 'none' && Math.abs(row.offset) <= limit;
    if (!ok) failures++;
    console.log(`${ok ? 'OK  ' : 'FAIL'} ${label} "${row.text}" inkOffset=${row.offset}px ` +
      `boxOffset=${row.boxOffset}px limit=${limit.toFixed(2)}px combine=${row.combine}`);
  }
}

const driver = await launchChromeDriver();
try {
  console.log('UA ' + await driver.evalOnPage('<html></html>', 'navigator.userAgent'));
  for (const mode of MODES) {
    const fixture = JSON.parse(fs.readFileSync(
      path.join(os.tmpdir(), `fushi_style_change_vertical_${mode}.json`), 'utf8'));
    for (const doctype of [false, true]) {
      for (const [change, invocation] of Object.entries(CHANGES)) {
        const label = `${mode}/${doctype ? 'standards' : 'quirks'}/${change}`;
        await openChapter(driver, fixture, doctype);
        const before = await measure(driver);
        await shot(driver, label.replace(/\//g, '_') + '_before');
        if (before.length === 0) {
          failures++;
          console.log(`FAIL ${label} no visible tcy measured before the change`);
          continue;
        }
        judge(label + ' before', before);
        if (invocation) {
          const offset = await driver.evalHere(invocation(fixture));
          await driver.evalHere(FRAMES);
          await driver.evalHere(fixture.commit);
          console.log(`     ${label} beginStyleReanchor -> ${offset}`);
        } else {
          viewportHeight = H - 80;
          await driver.send('Emulation.setDeviceMetricsOverride',
            { width: W, height: H - 80, deviceScaleFactor: 1, mobile: false });
          await driver.evalHere(`window.fushiReader.updatePageSize(${W}, ${H - 80})`);
        }
        await driver.evalHere(FRAMES);
        await sleep(200);
        const after = await measure(driver);
        await shot(driver, label.replace(/\//g, '_') + '_after');
        if (after.length === 0) {
          failures++;
          console.log(`FAIL ${label} no visible tcy measured after the change`);
          continue;
        }
        judge(label + ' after ', after);
        // 反馈说的就是这一条：同一个纵中横，换样式之后相对列中线挪了位置。
        for (const row of after) {
          const was = before.find((b) => b.text === row.text);
          if (!was) continue;
          const drift = +(row.offset - was.offset).toFixed(2);
          const ok = Math.abs(drift) <= DRIFT_PX;
          if (!ok) failures++;
          console.log(`${ok ? 'OK  ' : 'FAIL'} ${label} drift  "${row.text}" ${drift}px (limit ${DRIFT_PX}px)`);
        }
      }
    }
  }
} finally {
  driver.close();
}
console.log(`measured=${measured} failures=${failures}`);
process.exit(failures === 0 && measured > 0 ? 0 : 1);
