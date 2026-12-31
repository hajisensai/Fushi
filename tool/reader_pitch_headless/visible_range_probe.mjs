// 可见字符区间 [start, end) 的真渲染探针（统计口径「翻走即计 + 覆盖并集」）。
//
// Dart 侧每次进度采样读 `fushiProgressDetails()` 的第三/四段 = 当前可见区间两端
// （章内学习单位偏移）。起点 getFirstVisibleCharOffset 早有；终点 getLastVisibleCharOffset
// 是新增（分页对角 caret 探测 + 二分降级 / 连续末边 walk）。本探针在三种几何下从章首逐页
// / 逐屏翻到 isAtEnd，断言：
//   · 每步 start < end；
//   · 相邻步单调衔接：end_i − 1 <= start_{i+1} <= end_i + 1（允许边界一字误差）；
//   · 首页 start == 0（无前导图）；末页 end == total；
//   · 所有 [start, end) 的并集覆盖 [0, total) 的 >= 99%。
// 连续模式走真实翻屏路径 paginate('forward')（重叠合法，检查无缝和覆盖），
// 另跑整视口高 scrollBy 作对照（信息性，见几何表注释）。
//
// 先生成真引擎产物（CI 跑不到真 WebView，本探针本机跑）：
//   flutter test test/reader/reader_headless_shell_dump_test.dart   # 写引擎到 systemTemp
//   node tool/reader_pitch_headless/visible_range_probe.mjs         # 退出码 0=全绿
import fs from 'node:fs'; import path from 'node:path'; import os from 'node:os'; import puppeteer from 'puppeteer-core';
import { fileURLToPath } from 'node:url';
const CHROME = process.env.CHROME_PATH || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const W = 1000, H = 800, PT = 24, PB = 32, PL = 20, PR = 28;
const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '..', '..');

// fushiProgressDetails 不在引擎产物里（它是 fushi/assets/reader_engine/install.js 的一段），按
// reader_production_js_behavior_test 的切法从源码切出真实协议函数注入，探的就是生产协议。
function progressDetailsSource() {
  const src = fs.readFileSync(path.join(REPO, 'fushi/assets/reader_engine/install.js'), 'utf8').replace(/\r\n/g, '\n');
  const start = src.indexOf('window.fushiProgressDetails = function()');
  const end = src.indexOf('\n  };', start);
  if (start < 0 || end < 0) throw new Error('fushiProgressDetails source not found');
  return src.slice(start, end + 5);
}

const makeParas = (n) => Array.from({length: n}, (_, i) => `<p>P${i} これはテスト本文です。ページ分割の幾何を検証するための十分な長さのダミーテキストを並べています。文章文章文章文章文章文章文章文章。</p>`).join('\n');
const paras = makeParas(70);

const GEOMETRIES = [
  {
    name: 'paginated horizontal', engine: 'fushi_engine_paginated.html', continuous: false,
    css: `html,body{margin:0;padding:0;}html{overflow:hidden;}
 body{width:${W}px;height:${H}px;padding:${PT}px ${PR}px ${PB}px ${PL}px;box-sizing:border-box;column-width:${W-PL-PR}px;column-gap:22px;column-fill:auto;font-size:22px;line-height:1.8;overflow:hidden;writing-mode:horizontal-tb;}
 p{margin:0 0 1em 0;}`,
  },
  {
    name: 'paginated vertical', engine: 'fushi_engine_paginated.html', continuous: false,
    // 竖排：列（= 一页的一条横带）沿 Y 轴堆叠，column-width 是列高 = V − pt − pb；行自右向左。
    css: `html,body{margin:0;padding:0;}html{overflow:hidden;}
 body{width:${W}px;height:${H}px;padding:${PT}px ${PR}px ${PB}px ${PL}px;box-sizing:border-box;writing-mode:vertical-rl;column-width:${H-PT-PB}px;column-gap:22px;column-fill:auto;font-size:22px;line-height:1.8;overflow:hidden;}
 p{margin:0 1em 0 0;}`,
  },
  {
    // 竖排对开（折叠屏书本姿态，reader_content_styles.dart 的 verticalSpreadCss）：每页 = 一个
    // multicol 行（column-count:1、列高 = V − pt − pb），行宽 column-height = (content 宽 − 行距)/2，
    // column-wrap:wrap 让行沿块轴从右往左排开——一屏右页 + 左页，翻页轴 = 从右往左的 x（xr）。
    // 行距 40px 模拟书本姿态加宽的铰链缝。需要 Chromium 145+（column-wrap）。
    name: 'paginated vertical spread', engine: 'fushi_engine_paginated.html', continuous: false,
    css: `html,body{margin:0;padding:0;}html{overflow:hidden;}
 body{width:${W}px;height:${H}px;padding:${PT}px ${PR}px ${PB}px ${PL}px;box-sizing:border-box;writing-mode:vertical-rl;column-width:${H-PT-PB}px;column-gap:22px;column-fill:auto;font-size:22px;line-height:1.8;overflow:hidden;
 column-count:1;column-height:${(W-PL-PR-40)/2}px;column-wrap:wrap;row-gap:40px;}
 body::after{content:"";display:block;block-size:1px;break-before:column;}
 p{margin:0 1em 0 0;}`,
  },
  {
    // 同一几何换段落数，让章末页数的奇偶与上一组相反：奇数页时末对开只有右页，靠
    // body::after 补的空页才滚得到；偶数页时补的空页不能变成一次多余的翻页。
    name: 'paginated vertical spread (other parity)', engine: 'fushi_engine_paginated.html', continuous: false, paraCount: 74,
    css: `html,body{margin:0;padding:0;}html{overflow:hidden;}
 body{width:${W}px;height:${H}px;padding:${PT}px ${PR}px ${PB}px ${PL}px;box-sizing:border-box;writing-mode:vertical-rl;column-width:${H-PT-PB}px;column-gap:22px;column-fill:auto;font-size:22px;line-height:1.8;overflow:hidden;
 column-count:1;column-height:${(W-PL-PR-40)/2}px;column-wrap:wrap;row-gap:40px;}
 body::after{content:"";display:block;block-size:1px;break-before:column;}
 p{margin:0 1em 0 0;}`,
  },
  {
    // 真实键盘翻屏路径：连续 shell paginate('forward')。
    // 断言无缝（start_{i+1} <= end_i + 1）+ 并集全覆盖；重叠合法（不查 >= end_i − 1）。
    name: 'continuous horizontal (paginate)', engine: 'fushi_engine_continuous.html', continuous: true, step: 'paginate',
    css: `html,body{margin:0;padding:0;}
 body{padding:${PT}px ${PR}px ${PB}px ${PL}px;font-size:22px;line-height:1.8;writing-mode:horizontal-tb;}
 p{margin:0 0 1em 0;}`,
  },
  // BUG-6959：手机正文首边留白超过视口的 10%。逐屏翻到章末，连一字的缺口也不允许。
  ...['horizontal-tb', 'vertical-rl'].map(wm => ({
    name: 'continuous phone ' + wm, engine: 'fushi_engine_continuous.html',
    width: 393, height: 873, continuous: true, step: 'paginate', fullCoverage: true,
    css: `html,body{margin:0;padding:0;writing-mode:${wm}}
body{font-size:22px;line-height:1.45;padding:${wm === 'vertical-rl' ? '24px 64px 20px 32px' : '105px 8px 115px'}}
p{margin:1em 0;text-indent:1em;overflow-wrap:anywhere}`,
  })),
  {
    // 整视口高 scrollBy —— **信息性**，不参与退出码。这是离散最坏情况（真实路径里不存在：
    // 键盘翻屏保留重叠、滚轮/触摸的 scroll 采样是 rAF 级密集的）：跨底边的半行在
    // end（rect.bottom <= innerHeight，未完整可见不计）与下一屏 start（caret 探
    // y=paddingTop+2，顶栏 inset 之下）之间两头都不算 → 每步最多漏一行（实测 4410 字
    // 8 步漏 125 字 ≈ 2.8%）。要闭合它只能把 end 判据改成「已开始可见」（rect.top < edge），
    // 代价是停读时底部半行被多计一行；口径取舍留给统计域决定，这里只把数字打出来。
    name: 'continuous horizontal (scrollBy H, informational)', engine: 'fushi_engine_continuous.html', continuous: true, step: 'scrollBy', informational: true,
    css: `html,body{margin:0;padding:0;}
 body{padding:${PT}px ${PR}px ${PB}px ${PL}px;font-size:22px;line-height:1.8;writing-mode:horizontal-tb;}
 p{margin:0 0 1em 0;}`,
  },
];

async function openChapter(geom) {
  const engine = fs.readFileSync(path.join(process.env.FUSHI_READER_SHELL_OUT || os.tmpdir(), geom.engine), 'utf8');
  const width = geom.width ?? W, height = geom.height ?? H;
  const CONFIG = {
    viewMode: geom.continuous ? 'continuous' : 'paginated', perfTraceEnabled: false,
    chromeTopInset: 0, chromeBottomInset: 0, dartPageWidth: width, dartPageHeight: height,
    initialFragment: null, initialCharOffset: -1, initialProgress: 0, sentenceAudioCues: null,
  };
  // 安装时会读正文计算样式，等 body 存在后再初始化。
  const install = `<script>document.addEventListener('DOMContentLoaded', () => {
    window.__fushiInstallShell(${JSON.stringify(CONFIG)});
    ${progressDetailsSource()}
  }, {once: true});</script>`;
  // 引擎与安装脚本放 <head>：createWalker 走 document.body 的全部文本节点，脚本正文若在
  // body 里会被数进 totalChars（章总字数虚高、末页 end 跟着虚高）。生产路径引擎经
  // evaluateJavascript 注入、不进 DOM，head 放置与之等价。
  const full = `<!doctype html><html><head><meta charset="utf-8"><style>${geom.css}</style>\n${engine}\n${install}</head><body>${geom.paraCount ? makeParas(geom.paraCount) : paras}</body></html>`;
  const b = await puppeteer.launch({executablePath: CHROME, headless: 'new', args: ['--no-sandbox']});
  const pg = await b.newPage(); await pg.setViewport({width, height});
  await pg.setRequestInterception(true);
  pg.on('request', async q => {
    const u = q.url();
    if (u === 'https://fushi.local/chapter') return q.respond({status:200,contentType:'text/html',body:full});
    if (u.startsWith('https://fushi.local')) return q.respond({status:404,body:''});
    return q.continue();
  });
  pg.on('pageerror', e => console.log('  pageerror:', e.message));
  await pg.goto('https://fushi.local/chapter', {waitUntil:'load', timeout:8000}).catch(()=>{});
  await new Promise(r => setTimeout(r, 500));
  return { b, pg };
}

async function walk(pg, geom) {
  const steps = [];
  for (let i = 0; i < 400; i++) {
    const s = await pg.evaluate(() => {
      const r = window.fushiReader;
      const d = window.fushiProgressDetails();
      const parts = d.split(',').map(Number);
      return { raw: d, current: parts[0], total: parts[1], start: parts[2], end: parts.length >= 4 ? parts[3] : -1, atEnd: r.isAtEnd() };
    });
    steps.push(s);
    if (s.atEnd) break;
    const moved = await pg.evaluate((step, H) => {
      if (step === 'scrollBy') {
        const before = window.scrollY;
        window.scrollBy({left: 0, top: H, behavior: 'auto'});
        return window.scrollY !== before ? 'scrolled' : 'limit';
      }
      return window.fushiReader.paginate('forward');
    }, geom.step || 'paginate', H);
    await new Promise(r => setTimeout(r, 60));
    if (moved === 'limit') {
      const tail = await pg.evaluate(() => {
        const d = window.fushiProgressDetails(); const p = d.split(',').map(Number);
        return { raw: d, current: p[0], total: p[1], start: p[2], end: p.length >= 4 ? p[3] : -1, atEnd: window.fushiReader.isAtEnd() };
      });
      steps.push(tail);
      break;
    }
  }
  return steps;
}

function check(geom, steps) {
  const name = geom.name;
  const problems = [];
  const info = [];
  const total = steps[0]?.total ?? 0;
  if (!(total > 0)) problems.push('total <= 0');
  const covered = new Uint8Array(Math.max(0, total));
  steps.forEach((s, i) => {
    if (s.raw.split(',').length !== 4) problems.push(`step ${i}: protocol has ${s.raw.split(',').length} parts (${s.raw})`);
    if (!(s.start >= 0 && s.start < s.end)) problems.push(`step ${i}: start ${s.start} !< end ${s.end}`);
    if (s.end > total) problems.push(`step ${i}: end ${s.end} > total ${total}`);
    if (i > 0) {
      const prev = steps[i - 1];
      const gap = s.start - prev.end;
      if (gap > 1) (geom.informational ? info : problems).push(`step ${i}: gap ${gap} chars (start ${s.start} > end_{i-1}=${prev.end} + 1)`);
      // 分页：相邻页严格衔接（end 不得越过下一页页首超过一字）；连续：重叠合法。
      if (!geom.continuous && gap < -1) problems.push(`step ${i}: overlap ${-gap} chars (start ${s.start} < end_{i-1}=${prev.end} − 1)`);
    }
    for (let k = Math.max(0, s.start); k < Math.min(total, s.end); k++) covered[k] = 1;
  });
  if (steps[0].start !== 0) problems.push(`first start ${steps[0].start} != 0`);
  const last = steps[steps.length - 1];
  if (!last.atEnd) problems.push('walk did not reach isAtEnd');
  if (last.end !== total) problems.push(`last end ${last.end} != total ${total}`);
  let n = 0; for (let k = 0; k < total; k++) n += covered[k];
  const ratio = total > 0 ? n / total : 0;
  if (geom.fullCoverage && n !== total) problems.push(`missing ${total - n} chars`);
  if (ratio < 0.99) (geom.informational ? info : problems).push(`union coverage ${(ratio*100).toFixed(2)}% < 99%`);
  console.log(`${name}: steps=${steps.length} total=${total} coverage=${(ratio*100).toFixed(2)}% ${problems.length ? 'FAIL' : (geom.informational ? 'INFO' : 'OK')}`);
  steps.forEach((s, i) => console.log(`  #${String(i).padStart(3)} start=${String(s.start).padStart(5)} end=${String(s.end).padStart(5)} current=${String(s.current).padStart(5)}${s.atEnd ? ' atEnd' : ''}`));
  info.forEach(p => console.log('  (info) ' + p));
  problems.forEach(p => console.log('  <-- ' + p));
  return problems.length === 0;
}

let fail = 0;
for (const geom of GEOMETRIES) {
  const { b, pg } = await openChapter(geom);
  try {
    const steps = await walk(pg, geom);
    if (!check(geom, steps)) fail = 1;
  } finally {
    await b.close();
  }
}
process.exit(fail ? 1 : 0);
