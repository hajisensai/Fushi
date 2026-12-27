// BUG-3762 / BUG-3765：恶意词典内容不能在查词弹窗主文档里执行脚本、调原生桥或外联。
//
// 在真 Chrome 里加载生产 dict-media.js + selection.js + popup.js（与 popup.html 同序），
// 原生桥换成记录器，逐个场景渲染词典块再检查主文档与桥调用记录。沙箱 iframe 里发生了
// 什么，靠词典脚本自己经 postMessage 报一条 error 消息出来（父页面转成 reportJsError
// 调用，记录器能看到）。
//
// 不覆盖：Android addJavascriptInterface 那类「桥注入所有 frame」的宿主行为——那由各平台
// 原生的桥锁定补丁负责（见 docs/specs/2026-10-23-dictionary-script-sandbox.md）。
import fs from 'node:fs';
import http from 'node:http';
import assert from 'node:assert/strict';
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';
import { decodePng, pngPixel } from '../../../tool/reader_pitch_headless/png.mjs';
import { dictSandboxHelperJs } from '../../../test/js/dict_sandbox_helper_source.mjs';

if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}
// 唯一参数是 Dart 测试刚写的临时 payload 文件（仓库里的生产脚本），不是外部输入。
const scripts = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));  // NOSONAR: path comes from the Dart test harness

const LOCKED = 'fushi-bridge-locked-v1';

// 场景 14 的像素级断言：截 clip（client 坐标）中心那个像素的 RGB。
async function centrePixel(clip) {
  const image = decodePng(Buffer.from(await driver.capture(clip), 'base64'));
  return pngPixel(image, Math.floor(clip.width / 2), Math.floor(clip.height / 2));
}

// 「攻击者服务器」：记录收到的每个请求（`/page` 除外——那是下面 evalOnServedPage 供测试页
// 用的）。外联场景的测试页从 http://localhost 供、攻击者地址用 127.0.0.1：两者不同源，
// CSP 的 'self' 放不过攻击者；又都是 http 源，Chrome 不会因为顶层是 data: 文档就自己拦掉
// 子 frame 的导航——那样「沙箱自导航」场景测的就是浏览器的限制而不是我们的防护。
const hits = [];
let servedPage = '';
const server = http.createServer((req, res) => {
  if (req.url === '/page') {
    res.setHeader('content-type', 'text/html; charset=utf-8');
    res.end(servedPage);
    return;
  }
  hits.push(req.url);
  res.setHeader('content-type', req.url.startsWith('/nav') ? 'text/html' : 'text/plain');
  res.end(req.url.startsWith('/nav')
    ? '<script>parent.postMessage({__fushiDictSandbox:1,type:"error",message:"from-evil:"+location.href},"*")</script>'
    : '');
});
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const PORT = server.address().port;
const EVIL = `http://127.0.0.1:${PORT}`;
const PAGE_URL = `http://localhost:${PORT}/page`;
const realHits = () => hits.filter((u) => u !== '/favicon.ico');

async function evalOnServedPage(html, expr) {
  servedPage = html;
  await driver.evalOnPage('<p>reset</p>', '1');
  await driver.evalHere(`(location.href = ${JSON.stringify(PAGE_URL)}, 1)`);
  const deadline = Date.now() + 8000;
  while (Date.now() < deadline) {
    await new Promise((r) => setTimeout(r, 20));
    try {
      if (await driver.evalHere(
        "location.href.endsWith('/page') && document.readyState === 'complete' && " +
        "typeof createGlossarySection === 'function'")) break;
    } catch (_) { /* 导航中，上下文还没换好 */ }
  }
  hits.length = 0;
  return driver.evalHere(expr);
}

// 场景 18 的词典媒体（URL → getDictAsset 回包）。PNG 是两张不同颜色的 1×1 图；样式表放在
// css/ 下，里面的相对 url() 必须按样式表自己的目录解析（../img/bg.png → img/bg.png，
// fonts/f.woff → css/fonts/f.woff），超单文件上限的 big.png 保留成可解析的绝对 image:// URL。
const PNG_RED = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==';
const PNG_BLUE = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPj/HwADBwIAMCbHYQAAAABJRU5ErkJggg==';
const FONT_STUB = 'd09GRgABAAA=';
// 真字体，只有一个字形：x，宽 3em。
const FONT_X = 'd09GRgABAAAAAAIUAAoAAAAAAkAAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAABPUy8yAAABYAAAACMAAABgQW9GkmNtYXAAAAGMAAAAKQAAADQADADLZ2x5ZgAAAcAAAAAYAAAAGCaLRchoZWFkAAAA9AAAADYAAAA2OXH68mhoZWEAAAEsAAAAHAAAACQO2grzaG10eAAAAYQAAAAIAAAACA2sAABsb2NhAAABuAAAAAYAAAAGAAwAAG1heHAAAAFIAAAAFgAAACAABAAGbmFtZQAAAdgAAAAtAAAAPACZXMhwb3N0AAACCAAAAAwAAAAgAAMAAAABAAAAAQAAKEK9f18PPPUAAwPoAAAAAOdR26sAAAAA51HbqwAAAAALuAK8AAAAAwACAAAAAAAAeJxjYGRgYFb4b8HAwL2DgQFMMjKgAiYASm4C5XicY2BkYGBgYmBhANEgFhoAAAESAAsAAHicY2Bmu8Y4gYGVgYWBMGBE5tgDAZCqAEJcQIGBAQDItQOHAAH0AAALuAAAeJxjYGBgYmBgYAZiESDJCKZZGBSANAsQgvgV//9DyP+dYD4DAFcaBtQAAAAAAAAAAAwAAAABAAAAAAu4ArwAAwAAMREhEQu4Arz9RHicY2BgYGEwY2BkAAFGMA1hM4F5zAyMLJxAmgkIIWwQiyUkiCGEIQgAFi8BvgAAAHicY2BmwAsAAH0ABA==';
const SHEET = '.btn{display:inline-block;width:20px;height:20px;border-radius:50%;' +
  'background:url("../img/bg.png")}\n' +
  '@font-face{font-family:DictF;src:url(fonts/f.woff?#iefix) format("woff")}\n' +
  // 用不到的字体不取回：字不在这一条里的 unicode-range 分片（脚本后来写进来才取）、没人提到的字体名。
  '@font-face{font-family:DictF;src:url(fonts/kanji.woff);unicode-range:U+4E00-4E0F, U+3???}\n' +
  '@font-face{font-family:DictF;src:url(fonts/x.woff);unicode-range:U+0070-007A}\n' +
  '@font-face{font-family:Nobody;src:url(fonts/nobody.woff)}\n' +
  // 样式表全书共用：这条里没有的元素用的字体不必带上。
  '@font-face{font-family:Elsewhere;src:url(fonts/elsewhere.woff)}\n' +
  '.not-in-this-entry, table .nor-this{font-family:Elsewhere}\n' +
  ".big{font-family:DictF;background-image:url('big.png')}\n";
const MEDIA_FIXTURE = {
  'image://?dictionary=D&path=css%2Ffonts%2Fused.woff': { mime: 'font/woff', data: FONT_STUB },
  // 取得到、但这条用不上的字体：不许取回。
  'image://?dictionary=D&path=css%2Ffonts%2Felsewhere.woff': { mime: 'font/woff', data: FONT_STUB },
  'image://?dictionary=D&path=img%2Fa.png': { mime: 'image/png', data: PNG_RED },
  'image://?dictionary=D&path=img%2Fbg.png': { mime: 'image/png', data: PNG_BLUE },
  'image://?dictionary=D&path=css%2Ffonts%2Ff.woff': { mime: 'font/woff', data: FONT_STUB },
  'image://?dictionary=D&path=css%2Ffonts%2Fx.woff': { mime: 'font/woff', data: FONT_X },
  'image://?dictionary=D&path=css%2Fbig.png': { tooLarge: true, size: 9 * 1024 * 1024 },
  'dictmedia://css%2Fs.css?dictionary=D': { mime: 'text/css', data: Buffer.from(SHEET).toString('base64') },
};

// parentActive：把父页面的 navigator.userActivation 钉成 isActive = true，模拟「用户刚在
// 释义里随便点了一下」——这正是沙箱脚本借机伪造动作消息的前提。
function page(lockReply, dictStyles, parentActive) {
  const bridge = `
    ${parentActive ? "Object.defineProperty(navigator, 'userActivation', { configurable: true, value: { isActive: true, hasBeenActive: true } });" : ''}
    window.__calls = [];
    window.flutter_inappwebview = {
      callHandler(name, ...args) {
        window.__calls.push({ name, args: JSON.parse(JSON.stringify(args)) });
        if (name === '_fushiLockBridge') return Promise.resolve(${JSON.stringify(lockReply)});
        // 场景 18（BUG-6132）：getDictAsset 的 url 请求回词典媒体字节（宿主那边是 Dart 的
        // dictAssetBridgeReply）；不在表里的 URL 回 null。
        if (name === 'getDictAsset' && args[0] && typeof args[0].url === 'string') {
          return Promise.resolve(Object.prototype.hasOwnProperty.call(MEDIA, args[0].url)
            ? MEDIA[args[0].url] : null);
        }
        // 场景 27：词典脚本的 localStorage。load 回宿主里存着的快照，apply 只记录。
        if (name === 'dictStorage') {
          return Promise.resolve(args[0] && args[0].op === 'load' ? (window.__dictStorageSeed || []) : true);
        }
        if (name === 'getDictAsset') {
          const assets = window.__dictAssets || {};
          const path = args[0] && args[0].path;
          return Promise.resolve(path in assets ? assets[path] : 'window.__extLoaded = 1;');
        }
        return Promise.resolve(null);
      },
    };
    window.dictionaryStyles = ${JSON.stringify(dictStyles || {})};
    const MEDIA = ${JSON.stringify(MEDIA_FIXTURE)};
  `;
  const esc = (s) => s.replace(/<\/script/gi, '<\\/script');
  return '<!doctype html><html><head><meta charset="utf-8">' +
    `<script>${esc(bridge)}</script>` +
    `<script>${esc(scripts.dictMedia)}</script>` +
    `<script>${esc(scripts.selection)}</script>` +
    `<script>${esc(scripts.popup)}</script>` +
    '</head><body></body></html>';
}

// 渲染后的「静止」信号，取代原先每个场景固定等 1.5 秒（20 个场景光等待就 30 秒，CI 上
// 连同页面加载一起冲过 80 秒预算）。全是确定性事件，不押时长：
// ① 有脚本块时，等宿主锁桥的 promise 落定——之后挂不挂沙箱已经决定；
// ② 主文档每张 <img> 都已 load / error——onerror 一类攻击若漏网，此刻已经触发；
// ③ 两帧 rAF + 一个宏任务，让样式 / 布局引起的副作用跑完。
const SETTLE = `(async () => {
  if (typeof __fushiBridgeLockPromise !== 'undefined' && __fushiBridgeLockPromise) {
    await __fushiBridgeLockPromise.catch(() => {});
  }
  await new Promise((r) => setTimeout(r, 0));
  await Promise.all([...document.images].map((img) => (img.complete ? null : new Promise((r) => {
    img.addEventListener('load', r, { once: true });
    img.addEventListener('error', r, { once: true });
  }))));
  await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  await new Promise((r) => setTimeout(r, 0));
})()`;

// 只有「某个请求 / 脚本**没发生**」又没有完成事件可等的断言才用观察窗口：外联场景（被
// CSP 拦下的请求不产生任何事件）与导出路径（脱离文档的 tempDiv 里的图片）。
const OBSERVE_MS = 300;

// 沙箱脚本在全部消息之后发的哨兵：同一 frame 发给父页面的消息按序投递，父页面收到它时
// 前面的 select / link 已经处理完。
const SANDBOX_DONE = 'sandbox-done';
const sandboxDone = "window.__calls.some((c) => c.name === 'reportJsError' && " +
  `String((c.args[0] && c.args[0].message) || '').includes('${SANDBOX_DONE}'))`;

// 渲染一个词典块，等到静止（SETTLE），再按需等 until 为真（上限 8 秒）或观察 observeMs，
// 然后回报主文档状态。
function renderExpr(content, { until, observeMs } = {}) {
  return `(async () => {
    const details = createGlossarySection('D', [{ content: ${JSON.stringify(content)},
      definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1);
    document.body.appendChild(details);
    await ${SETTLE};
    ${until
    ? `for (const deadline = Date.now() + 8000; Date.now() < deadline && !(${until});) {
      await new Promise((r) => setTimeout(r, 20));
    }`
    : ''}
    ${observeMs ? `await new Promise((r) => setTimeout(r, ${observeMs}));` : ''}
    const frames = [...document.querySelectorAll('iframe')];
    return {
      pwned: window.__pwned === undefined ? null : String(window.__pwned),
      scriptsInMain: document.querySelectorAll('body script').length,
      onAttrs: [...document.body.querySelectorAll('*')]
        .flatMap((el) => [...el.attributes].map((a) => a.name))
        .filter((n) => n.startsWith('on')),
      hrefs: [...document.body.querySelectorAll('[href]')].map((el) => el.getAttribute('href')),
      srcs: [...document.body.querySelectorAll('[src]')].map((el) => el.getAttribute('src')),
      frames: frames.map((f) => ({ sandbox: f.getAttribute('sandbox'), csp: f.getAttribute('csp'),
        height: f.style.height, srcdoc: f.getAttribute('srcdoc') || '' })),
      documentCsp: (document.querySelector('meta[data-fushi-popup-csp]') || {}).content || null,
      calls: window.__calls.map((c) => c.name),
      assetUrls: window.__calls.filter((c) => c.name === 'getDictAsset').map((c) => c.args[0].url || ''),
      lookups: window.__calls.filter((c) => c.name === 'onLinkClick').map((c) => c.args[0]),
      storageCalls: window.__calls.filter((c) => c.name === 'dictStorage').map((c) => c.args[0]),
      reports: window.__calls.filter((c) => c.name === 'reportJsError')
        .map((c) => (c.args[0] && c.args[0].message) || ''),
      text: document.body.textContent,
      dictStyle: [...document.querySelectorAll('style.fushi-dict-style')].map((s) => s.textContent).join('\\n'),
    };
  })()`;
}

const SCRIPTED = `<div id="t">static</div>
<script>
  var reach = 'blocked';
  try { reach = typeof parent.flutter_inappwebview; } catch (e) { reach = 'blocked'; }
  try { window.top.__pwned = 'top'; } catch (e) {}
  document.getElementById('t').textContent = 'ran';
  window.__pwned = 'iframe-only';
  setTimeout(function () {
    parent.postMessage({ __fushiDictSandbox: 1, type: 'error',
      message: 'probe:' + document.getElementById('t').textContent + ':' + reach + ':' + (window.__extLoaded || 0) }, '*');
    parent.postMessage({ __fushiDictSandbox: 1, type: 'select', text: 'spam', rect: {} }, '*');
    parent.postMessage({ __fushiDictSandbox: 1, type: 'link', href: 'https://evil.example/', text: 'x', rect: {} }, '*');
    parent.postMessage({ __fushiDictSandbox: 1, type: 'error', message: '${SANDBOX_DONE}' }, '*');
  }, 50);
</script>
<script src="ext.js"></script>`;

// 自己的总时限比 Dart 侧（80 秒）短：超时先报卡在哪个场景、关掉 Chrome 再退出，而不是被
// Dart 一刀切掉、输出全丢、Chrome 成孤儿。每个场景通过时打一行进度。
const HARNESS_DEADLINE_MS = 70000;
let driver = null;
let current = 'chrome launch';
const watchdog = setTimeout(() => {
  console.log(`TIMEOUT after ${HARNESS_DEADLINE_MS} ms in: ${current}`);
  try { driver && driver.close(); } catch (_) { /* 已经在退出 */ }
  server.close();
  process.exit(1);
}, HARNESS_DEADLINE_MS);
const startedAt = Date.now();
let passed = 0;
const step = (name) => {
  console.log(`ok ${passed} ${current} (${Date.now() - startedAt} ms)`);
  current = name;
};

driver = await launchChromeDriver();
try {
  step('1');
  // 1. 结构化内容：标签白名单 + 危险 href。
  {
    const r = await driver.evalOnPage(page(LOCKED), renderExpr(JSON.stringify({
      type: 'structured-content',
      content: [
        { tag: 'script', content: "window.__pwned = 'sc-script'" },
        { tag: 'a', href: "javascript:window.__pwned='sc-href'", content: 'link' },  // NOSONAR: attack payload asserted not to execute
        { tag: 'iframe', content: 'framed' },
        { tag: 'span', style: { backgroundImage: 'url(https://evil.example/t.png)' }, content: 'bg' },
      ],
    })));
    assert.equal(r.pwned, null, 'structured content must not execute');
    assert.equal(r.scriptsInMain, 0, 'no <script> element from structured content');
    assert.equal(r.frames.length, 0, 'no iframe element from structured content');
    assert.ok(!r.hrefs.some((h) => /javascript:/i.test(h)), `javascript: href stripped (${r.hrefs})`);  // NOSONAR: checks that the payload href was stripped; nothing is evaluated
    assert.ok(!/evil\.example/.test(JSON.stringify(r)), 'remote background url dropped');
    assert.ok(r.text.includes('link') && r.text.includes('framed'), 'content of unknown tags is kept');
    passed++;
  }

  step('2');
  // 2. 不带脚本的 HTML 释义：净化后留在主文档。
  {
    const r = await driver.evalOnPage(page(LOCKED), renderExpr(
      '<img src="x" onerror="window.__pwned=\'onerror\'">' +
      '<svg onload="window.__pwned=\'svg\'"><a xlink:href="javascript:1"><text>s</text></a></svg>' +  // NOSONAR: attack payload asserted not to execute
      '<a href="javascript:window.__pwned=\'click\'">bad</a><a href="https://example.com/">ok</a>' +  // NOSONAR: attack payload asserted not to execute
      '<img src="https://evil.example/t.png"><form action="https://evil.example/"><input></form>' +
      '<p style="background:url(https://evil.example/s.png)">styled</p>'));
    assert.equal(r.pwned, null, `inline handlers must not run (${r.pwned})`);
    assert.deepEqual(r.onAttrs, [], 'on* attributes stripped');
    assert.ok(!r.hrefs.some((h) => /javascript:/i.test(h)), `javascript: href stripped (${r.hrefs})`);  // NOSONAR: checks that the payload href was stripped; nothing is evaluated
    assert.ok(r.hrefs.includes('https://example.com/'), 'normal external link kept');
    assert.ok(!r.srcs.some((s) => /evil\.example/.test(s)), `remote img src stripped (${r.srcs})`);
    assert.ok(!/evil\.example/.test(JSON.stringify(r)), 'no remote reference left anywhere');
    assert.ok(r.text.includes('styled'), 'content kept');
    passed++;
  }

  step('3');
  // 3. 带脚本的 HTML 释义 + 桥锁定成功：脚本只在沙箱 iframe 里跑。
  {
    const r = await driver.evalOnPage(page(LOCKED), renderExpr(SCRIPTED, {
      until: `${sandboxDone} && [...document.querySelectorAll('iframe')]` +
        ".every((f) => f.style.height !== '0px')",
    }));
    assert.equal(r.pwned, null, `dictionary script must not touch the main window (${r.pwned})`);
    assert.equal(r.scriptsInMain, 0, 'no script element in the main document');
    assert.equal(r.frames.length, 1, 'scripted block mounted into one iframe');
    assert.equal(r.frames[0].sandbox, 'allow-scripts', 'sandbox without allow-same-origin');
    assert.ok(r.frames[0].csp && /default-src 'none'/.test(r.frames[0].csp),
      'embedder csp attribute constrains the frame after navigation too');
    assert.ok(r.calls.includes('_fushiLockBridge'), 'page asked the host to lock the bridge');
    // 外链脚本的源码由父页面经桥取回内联；原位留不执行的占位元素，带词典资源根下的真实 src
    // （BUG-6136：脚本执行时 document.currentScript 指向它）。
    assert.ok(r.calls.includes('getDictAsset'), 'external script is fetched by the parent');
    // 媒体内联（BUG-6132）会把正文过一遍 DOM 再序列化，布尔属性写成 attr=""；两种写法是同一个元素。
    assert.ok(/<script type="text\/x-fushi-dict-script" src="image:\/\/dict\/D\/ext\.js"><\/script><script data-fushi-dict-script(="")?>window\.__extLoaded = 1;<\/script>/
      .test(r.frames[0].srcdoc),
      `placeholder with the real src, then the inlined source (${r.frames[0].srcdoc.slice(-300)})`);
    const probe = r.reports.find((m) => m.includes('probe:'));
    assert.ok(probe, `sandbox reported back (${r.reports})`);
    assert.ok(probe.includes('probe:ran:blocked:1'),
      `script ran inside the sandbox and could not reach the parent bridge (${probe})`);
    assert.ok(!r.calls.includes('textSelected'), 'unsolicited select from the sandbox is dropped');
    assert.ok(!r.calls.includes('openLink'), 'unsolicited link from the sandbox is dropped');
    assert.notEqual(r.frames[0].height, '0px', 'iframe height follows its content');
    passed++;
  }

  step('4');
  // 4. 宿主回的不是专用值（没实现锁定）：不挂沙箱，只显示净化后的静态内容。
  for (const reply of [true, null, 'ok']) {
    const r = await driver.evalOnPage(page(reply), renderExpr(SCRIPTED));
    assert.equal(r.pwned, null, `no script may run when the bridge is not locked (${reply})`);
    assert.equal(r.frames.length, 0, `no sandbox without a confirmed lock (${reply})`);
    assert.ok(r.text.includes('static'), 'static content still shown');
    assert.ok(!r.calls.includes('getDictAsset'), 'scripts not even fetched');
  }
  passed++;

  step('5');
  // 5. 词典 styles.css：@import 与外部 url() 不进样式表，本地 url() 保留。
  {
    const r = await driver.evalOnPage(page(LOCKED, {
      D: "@import url('https://evil.example/x.css'); .a { background: url(https://evil.example/y.png); }" +
        ' .b { background: url(//evil.example/z.png); } .c { background: url(local.png); }',
    }), renderExpr(JSON.stringify({ type: 'structured-content', content: 'css' })));
    assert.ok(!/evil\.example/.test(r.dictStyle), `remote css refs stripped (${r.dictStyle})`);
    assert.ok(!/@import/i.test(r.dictStyle), '@import stripped');
    assert.ok(r.dictStyle.includes('local.png'), 'local url kept');
    passed++;
  }

  step('6');
  // 6. mXSS：净化后的树直接挂进文档，不经「序列化 → innerHTML」再解析（审查复现过 math 路径）。
  for (const [name, html] of [
    ['math-mglyph-style', '<math><mtext><table><mglyph><style><img src=x onerror="window.__pwned=\'mx\';' +
      "flutter_inappwebview.callHandler('updateEntry',{id:1})\"></style></mglyph></table></mtext></math>"],
    ['form-math-reparent', '<form><math><mtext></form><form><mglyph><style></math>' +
      '<img src=x onerror="window.__pwned=\'form\'">'],
    ['svg-style-text', '<svg><style>&lt;img src=x onerror=window.__pwned=\'svg\'&gt;</style></svg>'],
    ['noscript-title', '<noscript><p title="</noscript><img src=x onerror=window.__pwned=\'ns\'>"></noscript>'],
    ['title-link-quote', "<span title=\"<link href='a'><img src=x onerror=window.__pwned='lq'>\">t</span>"],
  ]) {
    const r = await driver.evalOnPage(page(LOCKED), renderExpr(html));
    assert.equal(r.pwned, null, `${name}: main document must not execute (${r.pwned})`);
    assert.ok(!r.calls.includes('updateEntry'), `${name}: bridge must not be reached`);
    assert.deepEqual(r.onAttrs, [], `${name}: no live event handler attribute`);
  }
  passed++;

  step('7');
  // 7. 导出卡片路径同样不能经 tempDiv.innerHTML 复活脚本（tempDiv 属于主文档）。
  {
    const mx = '<math><mtext><table><mglyph><style><img src=x onerror="window.__pwned=\'export\'">' +
      '</style></mglyph></table></mtext></math>';
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      window.lookupEntries = [{ glossaries: [{ dictionary: 'D', content: ${JSON.stringify(mx)},
        definitionTags: '', termTags: '' }] }];
      const html = constructGlossaryHtml(0);
      await new Promise((r) => setTimeout(r, ${OBSERVE_MS}));
      return { pwned: window.__pwned === undefined ? null : String(window.__pwned), html: String(html) };
    })()`);
    assert.equal(r.pwned, null, `export path must not execute (${r.pwned})`);
    assert.ok(!/onerror/i.test(r.html), `exported HTML carries no handler (${r.html.slice(0, 200)})`);
    passed++;
  }

  step('8');
  // 8. 外联兜底：正则追不完的写法（CSS 转义、image-set、imagesrcset、srcset、样式表里的
  //    转义 @import）一个请求都不能发出去——主文档 CSP 的 img/style/font-src 只认本地。
  {
    const cases = [
      `<p style="background:\\75rl(${EVIL}/esc-attr)">a</p>`,
      `<p style="background-image:image-set('${EVIL}/imgset' 1x)">b</p>`,
      `<style>@\\69mport '${EVIL}/imp-esc';</style><p>c</p>`,
      `<link rel="preload" as="image" imagesrcset="${EVIL}/preload 1x"><p>d</p>`,
      `<img srcset="${EVIL}/srcset 1x"><p>e</p>`,
      JSON.stringify({ type: 'structured-content', content: [
        { tag: 'span', style: { backgroundImage: `\\75rl(${EVIL}/sc-esc)` }, content: 'f' }] }),
    ];
    for (const content of cases) {
      const r = await evalOnServedPage(page(LOCKED, {
        D: `@\\69mport '${EVIL}/dictcss-imp'; .x { background: \\75rl(${EVIL}/dictcss-url); }`,
      }), renderExpr(content, { observeMs: OBSERVE_MS }));
      assert.ok(r.documentCsp && /img-src/.test(r.documentCsp), 'document CSP installed');
      assert.deepEqual(realHits(), [], `no request may leave the popup (${content.slice(0, 80)})`);
    }
    passed++;
  }

  step('9');
  // 9. 沙箱自导航：frame-src 在请求发出前拦住，frame 第二次 load 即被移除，导航后的页面
  //    （若真加载了）发来的消息也不被认。
  {
    const r = await evalOnServedPage(page(LOCKED), renderExpr(
      `<div>s</div><script>setTimeout(function(){ location.href = '${EVIL}/nav?w=' + 'TERM'; }, 50);</script>`,
      {
        until: "window.__calls.some((c) => c.name === 'reportJsError' && " +
          "String((c.args[0] && c.args[0].message) || '').includes('sandbox navigated away'))",
        observeMs: OBSERVE_MS,
      }));
    assert.deepEqual(realHits(), [], `sandbox self-navigation must not reach the network (${hits})`);
    assert.equal(r.frames.length, 0, 'navigated sandbox frame is removed');
    assert.ok(!r.reports.some((m) => m.includes('from-evil')), 'messages from a navigated frame are ignored');
    passed++;
  }

  step('10');
  // 10. 父页面有用户激活时（用户随便点了一下释义），沙箱脚本伪造的外链消息也不放行：
  //     父页面判断不了「点的就是这条链接」，所以沙箱来源只认回查词 / sound: 本地音频。
  //     同一 frame 紧接着（同一个回调里、零间隔）发的回查词链接必须照常生效——证明激活
  //     确实成立，外链是被判据挡下而不是因为没激活被顺带丢掉（否则这条断言是空壳）；
  //     零间隔同时钉住「被丢弃的外链不占 300 ms 动作节流」：曾经先占节流再丢，两条
  //     消息间隔一旦被调度挤到 300 ms 以内，真实查词就被吞掉（CI 上实际红过）。
  {
    const r = await driver.evalOnPage(page(LOCKED, {}, true), renderExpr(`<div>s</div><script>
      setTimeout(function () {
        parent.postMessage({ __fushiDictSandbox: 1, type: 'link',
          href: 'https://evil.example/leak?q=TERM', text: 'x', rect: {} }, '*');
        parent.postMessage({ __fushiDictSandbox: 1, type: 'link',
          href: '?query=word', text: 'word', rect: {} }, '*');
        parent.postMessage({ __fushiDictSandbox: 1, type: 'error', message: '${SANDBOX_DONE}' }, '*');
      }, 50);
    </script>`, { until: sandboxDone }));
    assert.equal(r.frames.length, 1, 'scripted block mounted into one iframe');
    assert.ok(!r.calls.includes('openLink'),
      `external link forged by the sandbox must not open even with parent activation (${r.calls})`);
    // 只认「查的是 word」：外链若漏过判据，会以 onLinkClick('x') 的形式先占掉节流、把真实
    // 查词吞掉——只断言「有 onLinkClick」时这种回归照样全绿。
    assert.deepEqual(r.lookups, ['word'],
      `only the lookup link fires, so activation was in effect and the dropped external link took no throttle slot (${r.lookups})`);
    passed++;
  }

  // 辅助脚本是 popup.js 里的模板串常量：取出字面量、按 JS 模板串求值，得到真正塞进
  // srcdoc 的那段源码（场景 11、12 共用）；装进一张不带 popup.js 的空白页，只测它自己。
  const helperJs = dictSandboxHelperJs(scripts.popup);

  step('11');
  // 11. BUG-4753：沙箱里点字取词，起点是「字框真包含点」的那个字。caretRangeFromPoint 给的
  //     是离点最近的字间缝，点在字的右半边时偏移已指向下一个字——曾经直接拿它当起点，
  //     点「昼」查成「間」、点「訪」查成「問」。这里在真 Chrome 里把生产的沙箱辅助脚本
  //     装进一个 srcdoc frame，点每个字的左 / 右半边，看它报给父页面的查词串从哪个字起。
  {
    // 测试页由 cdp_client 以 CSP sandbox（不透明源）供出，父页面摸不到 frame 的文档，所以
    // 量字框、派点击都在 frame 里做：辅助脚本先装（它的 click 监听在前），探针脚本随后逐字
    // 点左 / 右半边，辅助脚本把查词串 postMessage 给父页面，父页面按序收齐 8 条。
    const probeJs = `(function () {
      var node = document.getElementById('p').firstChild;
      ['昼', '間', '訪', '問'].forEach(function (ch) {
        var i = node.data.indexOf(ch);
        var range = document.createRange();
        range.setStart(node, i);
        range.setEnd(node, i + 1);
        var rect = range.getClientRects()[0];
        [0.2, 0.8].forEach(function (side) {
          var x = rect.left + rect.width * side;
          var y = rect.top + rect.height / 2;
          document.elementFromPoint(x, y).dispatchEvent(new MouseEvent('click',
            { bubbles: true, cancelable: true, clientX: x, clientY: y }));
        });
      });
    })();`;
    const r = await driver.evalOnPage('<!doctype html><html><body></body></html>', `(async () => {
      const selects = [];
      window.addEventListener('message', (e) => {
        if (e.data && e.data.__fushiDictSandbox === 1 && e.data.type === 'select') selects.push(e.data.text);
      });
      const frame = document.createElement('iframe');
      frame.style.cssText = 'width:900px;height:200px;border:0';
      frame.srcdoc = '<!doctype html><meta charset="utf-8"><body style="margin:0;font:40px/60px sans-serif">' +
        '<p id="p" style="margin:0">昼間、人に会ったり訪問したり</p>' +
        '<script>' + ${JSON.stringify(helperJs)} + '<' + '/script>' +
        '<script>' + ${JSON.stringify(probeJs)} + '<' + '/script></body>';
      document.body.appendChild(frame);
      for (let t = 0; t < 400 && selects.length < 8; t++) {
        await new Promise((resolve) => setTimeout(resolve, 10));
      }
      return selects.map((text) => text.charAt(0));
    })()`);
    assert.deepEqual(r, ['昼', '昼', '間', '間', '訪', '訪', '問', '問'],
      `sandbox click must start the lookup at the clicked character (${r})`);
    passed++;
  }

  step('12');
  // 12. 词典脚本接管的点击不再被当成点词查词（OALDPE 的 noun / verb / All 词性切换、OALD 的
  //     折叠块），页内跳转只滚动不查词。形状取自真实 OALDPE 词条：切换控件是无 href 的
  //     span，词典脚本在 document 上委托处理，注册在辅助脚本之后（旧实现辅助脚本的
  //     document 监听先跑，直接把「verb」报成查词）。判据是「词典认领了这个控件」而不是
  //     「点完 DOM 变没变」，所以下面专门覆盖 DOM 不变的两种：点已选中的 noun（切换是
  //     no-op）、折叠标题的监听在定时器里才改 class；以及只靠词典 CSS（cursor: pointer）
  //     标出来的发音控件。反例：每次点击都 closest 一个大容器 / 改别处的全局监听、根节点
  //     上的总监听、从大容器继承来的 pointer，都不能把正文的点词查词废掉。
  {
    const dictJs = `(function () {
      document.addEventListener('click', function (event) {
        var tab = event.target.closest && event.target.closest('.oaldpe-nav span');
        if (!tab) return;
        var tabs = document.querySelectorAll('.oaldpe-nav span');
        for (var i = 0; i < tabs.length; i++) tabs[i].classList.toggle('active', tabs[i] === tab);
      });
      document.querySelector('.box_title').addEventListener('click', function () {
        var title = this;
        setTimeout(function () { title.parentNode.classList.toggle('is-active'); }, 0);
      });
      document.addEventListener('click', function (event) {
        event.target.closest('.oald-entry-root');
        var c = document.getElementById('counter');
        c.textContent = String(Number(c.textContent) + 1);
      });
      document.querySelector('.oald-entry-root').addEventListener('click', function () {});
    })();`;
    const probeJs = `(function () {
      // 点在元素第一个字的字框正中：多行段落的整体中线可能落在行间空隙或别的行上
      // （CI 的 Linux 字体下「keep …」段落折两行，中线正好在行缝里，点不中任何字）。
      function click(el) {
        var text = document.createTreeWalker(el, NodeFilter.SHOW_TEXT).nextNode();
        var first = document.createRange();
        first.setStart(text, 0);
        first.setEnd(text, 1);
        var r = first.getClientRects()[0];
        var x = r.left + r.width / 2, y = r.top + r.height / 2;
        document.elementFromPoint(x, y).dispatchEvent(new MouseEvent('click',
          { bubbles: true, cancelable: true, clientX: x, clientY: y }));
      }
      ['noun', 'verb', 'fold', 'speak', 'jump', 'xref', 'word', 'inherit'].forEach(function (id) {
        click(document.getElementById(id));
      });
      setTimeout(function () {
        parent.postMessage({ __fushiDictSandbox: 1, type: 'error', message: 'done:' +
          document.getElementById('verb').className + ':' + document.querySelector('.unbox').className }, '*');
      }, 30);
    })();`;
    const long = 'to keep a permanent account of facts or events by writing them down, filming them or storing them';
    const body = '<div class="oald-entry-root"><div class="oaldpe-nav"><span class="active" id="noun">noun</span>' +
      '<span id="verb">verb</span><span>All</span></div>' +
      '<span class="unbox"><span class="box_title" id="fold">Verb Forms</span><span class="body">x</span></span>' +
      '<span id="speak" style="cursor:pointer">BrE</span>' +
      '<a href="#record_idmgs_1" id="jump"><span>Idioms</span></a>' +
      '<a href="entry://champion_1#champion_sng_1" id="xref">champion</a>' +
      `<p id="word">keep ${long}</p>` +
      `<div style="cursor:pointer"><span id="inherit">inherit</span> ${long}</div>` +
      '<div style="height:400px"></div><span id="record_idmgs_1">idioms here</span></div>' +
      '<span id="counter">0</span>';
    const r = await driver.evalOnPage('<!doctype html><html><body></body></html>', `(async () => {
      const messages = [];
      window.addEventListener('message', (e) => {
        if (!e.data || e.data.__fushiDictSandbox !== 1 || e.data.type === 'height') return;
        messages.push(e.data);
      });
      const frame = document.createElement('iframe');
      frame.style.cssText = 'width:600px;height:1200px;border:0';
      frame.srcdoc = '<!doctype html><meta charset="utf-8"><body style="margin:0;font:20px/30px sans-serif">' +
        ${JSON.stringify(body)} +
        '<script>' + ${JSON.stringify(helperJs)} + '<' + '/script>' +
        '<script>' + ${JSON.stringify(dictJs)} + '<' + '/script>' +
        '<script>' + ${JSON.stringify(probeJs)} + '<' + '/script></body>';
      document.body.appendChild(frame);
      for (let t = 0; t < 400 && !messages.some((m) => m.type === 'error'); t++) {
        await new Promise((resolve) => setTimeout(resolve, 10));
      }
      return messages.map((m) => m.type === 'select' ? 'select:' + m.text
        : m.type === 'link' ? 'link:' + m.text
          : m.type === 'scroll' ? 'scroll:' + (m.y > 400 ? 'below' : 'above')
            : m.type + ':' + m.message);
    })()`);
    assert.deepEqual(r, [
      'scroll:below',
      'link:champion',
      'select:keep',
      'select:inherit',
      'error:done:active:unbox is-active',
    ], `dictionary-claimed clicks must not look up; in-page jumps scroll; plain text still looks up (${r})`);
    passed++;
  }

  step('13');
  // 13. 父页面一侧：沙箱报来的 scroll 把 frame 内纵坐标滚到可视区顶端（要用户激活）；
  //     无脚本的静态释义里点 #id 跳转直接滚到本词典块里的目标，不回查链接文字。
  {
    const r = await driver.evalOnPage(page(LOCKED, {}, true), `(async () => {
      document.body.style.margin = '0';
      const frame = document.createElement('div');
      frame.style.cssText = 'height:3000px';
      document.body.appendChild(frame);
      __dictSandboxHandleMessage(frame, { type: 'scroll', y: 1200 });
      const afterScroll = Math.round(document.scrollingElement.scrollTop);
      window.scrollTo(0, 0);
      const details = createGlossarySection('D', [{ content:
        '<a href="#far" id="jump">Idioms</a><div style="height:2000px"></div><div id="far">far</div>',
        definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1);
      document.body.insertBefore(details, frame);
      await ${SETTLE};
      const anchor = document.querySelector('a[href="#far"]');
      anchor.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
      const far = document.getElementById('far');
      return { afterScroll, farTop: Math.round(far.getBoundingClientRect().top),
        lookups: window.__calls.filter((c) => c.name === 'onLinkClick').length };
    })()`);
    assert.equal(r.afterScroll, 1200, `sandbox scroll message scrolls the popup (${JSON.stringify(r)})`);
    assert.equal(r.farTop, 0, `static #id jump scrolls to the target (${JSON.stringify(r)})`);
    assert.equal(r.lookups, 0, 'in-page jump must not look up the link text');
    passed++;
  }

  step('14');
  // 14. 沙箱 frame 不带走宿主的 color-scheme：深色主题下沙箱画布透明。color-scheme 是继承
  //     属性，frame 元素原本从 <html data-theme="dark"> 继承到 color-scheme: dark，而沙箱文档
  //     根是 normal；两者不一致时 Chromium 给子 frame 画一层**不透明**画布（白色），词典内容
  //     衬在白底上成了「浅色界面」。像素级断言：截 frame 里没有内容的一角，必须与 frame 外
  //     的页面底色逐通道相同。浅色主题、宿主热切换主题之后同样必须透明。
  {
    // 释义内容是一块 60px 的空白 + 一句空脚本（只为进沙箱）：frame 整块都不画东西。
    const blank = '<div style="height:60px"></div><script>0;</script>';
    const rect = await driver.evalOnPage(page(LOCKED), `(async () => {
      const style = document.createElement('style');
      style.textContent = 'html[data-theme="dark"]{color-scheme:dark}' +
        'html[data-theme="light"]{color-scheme:light}body{margin:0;background:rgb(10,200,90)}';
      document.head.appendChild(style);
      document.documentElement.setAttribute('data-theme', 'dark');
      document.body.appendChild(createGlossarySection('D', [{ content: ${JSON.stringify(blank)},
        definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
      await ${SETTLE};
      for (const deadline = Date.now() + 8000; Date.now() < deadline &&
        [...document.querySelectorAll('iframe')].some((f) => f.style.height === '0px');) {
        await new Promise((r) => setTimeout(r, 20));
      }
      const box = document.querySelector('iframe').getBoundingClientRect();
      return { x: box.left, y: box.top, width: box.width, height: box.height };
    })()`);
    // 参照点取 frame 正下方的页面底色，与 frame 内取样点出自同一张截图：不押具体色值，
    // 颜色管理 / 压缩怎么处理两边都一样。
    const inside = { x: rect.x + rect.width - 40, y: rect.y + 10, width: 40, height: 20 };
    const below = { x: rect.x + rect.width - 40, y: rect.y + rect.height + 20, width: 40, height: 20 };
    const pageColour = await centrePixel(below);
    const dark = await centrePixel(inside);
    assert.deepEqual(dark, pageColour,
      `dark theme: the sandbox canvas must stay transparent (inside rgb(${dark}), page rgb(${pageColour}))`);
    // 宿主热切换到浅色：frame 元素不能因为跟着主题变成 color-scheme: light 而重新错配。
    await driver.evalHere(`(document.documentElement.setAttribute('data-theme', 'light'),
      new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))))`);
    const light = await centrePixel(inside);
    assert.deepEqual(light, pageColour,
      `light theme after a host theme switch: still transparent (inside rgb(${light}), page rgb(${pageColour}))`);
    passed++;
  }

  step('15');
  // 15. 沙箱报出第一个高度之前，净化后的静态副本留在词典块里。此前挂 frame 时就换掉静态
  //     内容，而 frame 以 0 高挂入、要等沙箱文档加载、词典脚本跑完、辅助脚本报出高度才撑开，
  //     这期间整块空白；沙箱迟迟不报高度就一直空白。
  {
    // ① 沙箱报不出高度：静态副本必须还在（它是这条释义的兜底），frame 保持 0 高。
    //    「报不出」在父页面这边确定性地模拟——先于 popup.js 注册 message 监听，把沙箱的
    //    height 消息截在这里（真实浏览器里 document.open() 不会抹掉辅助脚本挂在 window 上的
    //    load 监听，沙箱照样报高度，拿它造不出「不报」）。
    const silent = await driver.evalOnPage(page(LOCKED), `(async () => {
      window.addEventListener('message', (event) => {
        if (event.data && event.data.__fushiDictSandbox === 1 && event.data.type === 'height') event.stopImmediatePropagation();
      });
      return await ${renderExpr('<div id="t">static</div><script>document.getElementById("t").textContent = "ran";</script>', { observeMs: 300 })};
    })()`);
    assert.equal(silent.frames.length, 1, `sandbox frame stays mounted (${JSON.stringify(silent.frames)})`);
    assert.equal(silent.frames[0].height, '0px', 'a sandbox that never reports its height takes no space');
    assert.ok(silent.text.includes('static'), `static copy kept while the sandbox is silent (${JSON.stringify(silent.text)})`);
    assert.ok(!silent.text.includes('ran'), 'the script output lives in the sandbox only');

    // ② 正常沙箱：frame 挂入那一刻静态副本还在（同一回调里量），报出第一个高度后撤掉。
    const ran = await driver.evalOnPage(page(LOCKED), `(async () => {
      const content = ${JSON.stringify('<div id="t">static</div><script>document.getElementById("t").textContent = "ran";</script>')};
      const details = createGlossarySection('D', [{ content, definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1);
      document.body.appendChild(details);
      const atInsert = [];
      new MutationObserver((records) => {
        for (const record of records) {
          for (const node of record.addedNodes) {
            if (node.tagName === 'IFRAME') atInsert.push({ siblings: node.parentNode.childNodes.length, height: node.style.height });
          }
        }
      }).observe(details, { childList: true, subtree: true });
      await ${SETTLE};
      for (const deadline = Date.now() + 8000; Date.now() < deadline &&
        [...document.querySelectorAll('iframe')].some((f) => f.style.height === '0px');) {
        await new Promise((r) => setTimeout(r, 20));
      }
      const frame = document.querySelector('iframe');
      return { atInsert, after: { siblings: frame.parentNode.childNodes.length,
        staticInDom: !!document.getElementById('t') } };
    })()`);
    assert.deepEqual(ran.atInsert, [{ siblings: 2, height: '0px' }],
      `the static copy must sit next to the 0-height frame when it is inserted (${JSON.stringify(ran.atInsert)})`);
    assert.deepEqual(ran.after, { siblings: 1, staticInDom: false },
      `the first height report swaps the static copy for the sandbox (${JSON.stringify(ran.after)})`);
    passed++;
  }
  step('16');
  // BUG-6003 / BUG-6023：主文档、用户 CSS、词典沙箱同色，原位切换不重跑脚本。
  {
    const palette = (selector, property) =>
      '@media (prefers-color-scheme: dark){' + selector + '{' + property + ':rgb(255,0,0)}}' +
      '@media (prefers-color-scheme: light){' + selector + '{' + property + ':rgb(0,0,255)}}';
    const dict = palette('.a', 'background') +
      'html[data-theme="dark"] .c{background:rgb(255,0,0)}.c{background:rgb(0,0,255)}';
    const content = '<style>.a,.b,.c,.d,.e{height:30px}.d{background:rgb(0,0,255)}</style>' +
      '<style media="(prefers-color-scheme:dark)">.d{background:rgb(255,0,0)}</style>' +
      '<div class="a"></div><div class="b"></div><div class="c"></div><div class="d"></div><div class="e"></div>' +
      '<script>const q=matchMedia("(prefers-color-scheme: dark)");' +
      'function paint(){document.querySelector(".b").style.background=q.matches?"rgb(255,0,0)":"rgb(0,0,255)"}' +
      'paint(); q.addEventListener("change",paint);' +
      'const added=document.createElement("style"); added.textContent=' + JSON.stringify(palette('.e', 'background')) +
      ';document.head.appendChild(added);</script>';
    for (const theme of ['dark', 'light']) {
      const rect = await driver.evalOnPage(page(LOCKED, {D: dict}), `(async () => {
        document.body.replaceChildren();
        document.documentElement.setAttribute('data-theme', '${theme}');
        document.body.style.margin = '0';
        document.body.appendChild(createGlossarySection('D', [{ content: ${JSON.stringify(content)},
          definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
        const sample = document.createElement('div');
        sample.dataset.dictionary = 'D';
        sample.classList.add(__fushiDictScopeClass('D'));
        sample.innerHTML = '<span class="a static"></span><span class="c static"></span>';
        sample.appendChild(dictHtmlFragment('<style media="(prefers-color-scheme: dark)">.probe{color:red}</style>' +
          '<picture><source media="(prefers-color-scheme: dark)"></picture>', 'D'));
        document.body.appendChild(sample);
        window.customDictCSS = { D: ${JSON.stringify(palette(".static", "color"))} };
        applyCustomCSS();
        await ${SETTLE};
        for (const deadline = Date.now() + 8000; Date.now() < deadline &&
          [...document.querySelectorAll('iframe')].some((f) => f.style.height === '0px');) {
          await new Promise((r) => setTimeout(r, 20));
        }
        const box = document.querySelector('iframe').getBoundingClientRect();
        return { x: box.left, y: box.top, width: box.width };
      })()`);
      for (const next of [theme, theme === 'dark' ? 'light' : 'dark']) {
        const colors = await driver.evalHere(`(async () => {
          document.documentElement.setAttribute('data-theme', '${next}');
          await ${SETTLE};
          const media = [...document.querySelectorAll('[data-dictionary] [media]')];
          if (media.length < 2 || media.some(node => matchMedia(node.media).matches !== ('${next}' === 'dark'))) {
            throw new Error('static media attribute mismatch');
          }
          return [...document.querySelectorAll('.static')].flatMap(node => {
            const computed = getComputedStyle(node);
            return [computed.backgroundColor, computed.color];
          });
        })()`);
        const expected = next === 'dark' ? [255, 0, 0] : [0, 0, 255];
        assert.deepEqual(colors, Array(4).fill('rgb(' + expected.join(', ') + ')'),
          'host ' + next + ': static and custom CSS');
        for (const [index, name] of ['CSS media query', 'matchMedia', 'html[data-theme]', 'media attribute', 'dynamic CSS'].entries()) {
          const pixel = await centrePixel({ x: rect.x, y: rect.y + index * 30 + 5, width: 20, height: 20 });
          assert.deepEqual([...pixel].slice(0, 3), expected,
            'host ' + next + ': sandbox ' + name + ' must follow the host theme (got rgb(' + pixel + '))');
        }
      }
    }
    passed++;
  }

  step('17');
  // 17. 竖排释义（BUG-6045）：writing-mode: vertical-rl 的正文不能按内容高度撑 frame——那会
  //     自锁成一条矮的横向滚动带（列长 = frame 高度）。要拿到固定阅读高度（≥ 240px），内容在
  //     frame 里横向滚动；同一页横排释义仍按内容高度（场景 3）。
  {
    const vertical = '<div style="writing-mode:vertical-rl;font-size:16px;line-height:2">' +
      '冬の季語。'.repeat(120) + '</div><script>0;</script>';
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      document.body.replaceChildren();
      document.body.appendChild(createGlossarySection('D', [{ content: ${JSON.stringify(vertical)},
        definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
      await ${SETTLE};
      for (const deadline = Date.now() + 8000; Date.now() < deadline &&
        [...document.querySelectorAll('iframe')].some((f) => !f.hasAttribute('data-vertical'));) {
        await new Promise((r) => setTimeout(r, 20));
      }
      const f = document.querySelector('iframe');
      return { height: f.style.height, vertical: f.hasAttribute('data-vertical'),
        expected: Math.round(Math.max(240, Math.min(window.innerHeight * 0.6, 640))) };
    })()`);
    assert.ok(r.vertical, `vertical body must be reported as vertical (${JSON.stringify(r)})`);
    assert.equal(r.height, `${r.expected}px`,
      `vertical frame gets the fixed reading height, not its collapsed content height (${JSON.stringify(r)})`);
    // 判据只数渲染出来的文字：真实 MDX 记录在 body 里常带几十 KB 的内联脚本（大辞林每条都有
    // 一段约 45 KB 的共享脚本），短词条的竖排正文相对 textContent 只占一点点，不能因此判成横排。
    const shortVertical = '<div style="writing-mode:vertical-rl;font-size:16px;line-height:2">' +
      'きくあき【菊秋】菊月。きくづき。</div><script>/*' + 'x'.repeat(40000) + '*/</script>';
    const rs = await driver.evalOnPage(page(LOCKED), `(async () => {
      document.body.replaceChildren();
      document.body.appendChild(createGlossarySection('D', [{ content: ${JSON.stringify(shortVertical)},
        definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
      await ${SETTLE};
      for (const deadline = Date.now() + 4000; Date.now() < deadline &&
        [...document.querySelectorAll('iframe')].some((f) => !f.hasAttribute('data-vertical'));) {
        await new Promise((r) => setTimeout(r, 20));
      }
      const f = document.querySelector('iframe');
      return { height: f.style.height, vertical: f.hasAttribute('data-vertical') };
    })()`);
    assert.ok(rs.vertical,
      `a short vertical entry next to a large inline script is still vertical (${JSON.stringify(rs)})`);
    passed++;
  }

  step('18');
  // 18. 无可见内容的记录收起（BUG-6046）：同一 headword 的多条记录里，静态空记录、只有脚本的
  //     占位记录（脚本跑完也没产出）连同序号收起；脚本稍后才填内容的记录照常显示；只剩一条
  //     可见时不编号。
  {
    const items = [
      '<div></div>',
      '<div data-stub="1"><script>0;</script></div>',
      '<div id="late"></div><script>setTimeout(function(){document.getElementById("late").textContent="late text";},300);</script>',
      '<p>real text</p>',
    ];
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      document.body.replaceChildren();
      const contents = ${JSON.stringify(items)}.map((content, i) => ({ content, definitionTags: '', termTags: '', glossaryIndex: i }));
      const section = createGlossarySection('D', contents, 0, 0, 1);
      const lis = () => [...section.querySelectorAll('ol > li')];
      // 晚填记录的每一次收起 / 显示（BUG-6133）。观察器在挂上文档前装好：沙箱消息都是之后的任务，
      // 一次切换也漏不掉。
      const lateStates = [];
      new MutationObserver(() => {
        const hidden = lis()[2].style.display === 'none';
        if (lateStates[lateStates.length - 1] !== hidden) lateStates.push(hidden);
      }).observe(lis()[2], { attributes: true, attributeFilter: ['style'] });
      document.body.appendChild(section);
      await ${SETTLE};
      // 等事件而不是等墙钟：晚填记录先按沙箱首报（内容还没填）收起，脚本填完再显示回来——
      // 「收起过、现在显示着」才读（真不发生由整份 harness 的看门狗判红）。只等「现在显示着」
      // 不够：沙箱首报晚于 SETTLE 时（CPU 4–6 倍节流下 5 次红 4 次），记录还没收起就读了，
      // 读完它才收起；而 Chrome 把隐藏的跨源 frame 的计时器对齐到约 1 s，300 ms 的填充要再过
      // 约 1 s 才到——PR #5141 头上 CI 的 [true,true,true,false] 就是这样读早了。
      while (lis()[1].style.display !== 'none' || !lateStates.includes(true) ||
        lis()[2].style.display === 'none') {
        await new Promise((r) => setTimeout(r, 20));
      }
      return { hidden: lis().map((li) => li.style.display === 'none'), lateStates,
        listStyle: document.querySelector('ol').style.listStyle };
    })()`);
    assert.deepEqual(r.lateStates, [true, false],
      `the late-filled record collapses once, then comes back once (${JSON.stringify(r)})`);
    assert.deepEqual(r.hidden, [true, true, false, false],
      `empty and script-only records collapse; late-filled and static records stay (${JSON.stringify(r)})`);
    assert.equal(r.listStyle, '', `two visible records keep their numbering (${JSON.stringify(r)})`);
    const single = await driver.evalOnPage(page(LOCKED), `(async () => {
      document.body.replaceChildren();
      const contents = ['<div></div>', '<p>only</p>'].map((content, i) => ({ content, definitionTags: '', termTags: '', glossaryIndex: i }));
      document.body.appendChild(createGlossarySection('D', contents, 0, 0, 1));
      await ${SETTLE};
      return { hidden: [...document.querySelectorAll('ol > li')].map((li) => li.style.display === 'none'),
        listStyle: document.querySelector('ol').style.listStyle };
    })()`);
    assert.deepEqual(single, { hidden: [true, false], listStyle: 'none' },
      `a single visible record is not numbered (${JSON.stringify(single)})`);
    // 收起后的两处竞态（BUG-6133）：
    //  a) 收起后 frame 不渲染，依赖布局的判据（innerText）会换结论——占位记录、只有 CSS 藏起来的
    //     文字的记录（display:none 的数据块）都不能在「收起 / 显示」之间来回翻转：一旦收起，
    //     之后 1.5 s 内一直收着；
    //  b) 收起后 ResizeObserver 不再触发——脚本在记录已收起之后才填进内容，记录要重新显示。
    const flip = await driver.evalOnPage(page(LOCKED), `(async () => {
      document.body.replaceChildren();
      const items = ['<div data-stub="1"><script>0;</script></div>',
        '<div id="later"></div><script>setTimeout(function(){document.getElementById("later").textContent="later text";},1500);</script>',
        '<p>real text</p>',
        '<div><div style="display:none">hidden data</div><script>0;</script></div>'];
      const contents = items.map((content, i) => ({ content, definitionTags: '', termTags: '', glossaryIndex: i }));
      document.body.appendChild(createGlossarySection('D', contents, 0, 0, 1));
      const lis = () => [...document.querySelectorAll('ol > li')];
      const hidden = (i) => lis()[i].style.display === 'none';
      const t0 = Date.now();
      for (const deadline = t0 + 8000; Date.now() < deadline && !(hidden(0) && hidden(1) && hidden(3));) {
        await new Promise((r) => setTimeout(r, 10));
      }
      const laterHiddenAt = hidden(1) ? Date.now() - t0 : -1;
      const cssHiddenCollapsed = hidden(3);
      let reshown = 0;
      let cssHiddenReshown = 0;
      for (const until = Date.now() + 1500; Date.now() < until;) {
        if (!hidden(0)) reshown++;
        if (!hidden(3)) cssHiddenReshown++;
        await new Promise((r) => setTimeout(r, 10));
      }
      for (const deadline = Date.now() + 6000; Date.now() < deadline && hidden(1);) {
        await new Promise((r) => setTimeout(r, 20));
      }
      return { stubHidden: hidden(0), reshown, laterHiddenAt, laterShown: !hidden(1),
        cssHiddenCollapsed, cssHiddenReshown, cssHiddenEnd: hidden(3) };
    })()`);
    assert.ok(flip.laterHiddenAt >= 0 && flip.laterHiddenAt < 1500,
      `precondition: the late record collapses before its script fills it (${JSON.stringify(flip)})`);
    assert.equal(flip.reshown, 0,
      `a collapsed placeholder record stays collapsed, no flip-flop (${JSON.stringify(flip)})`);
    assert.ok(flip.stubHidden, `placeholder record ends collapsed (${JSON.stringify(flip)})`);
    assert.ok(flip.cssHiddenCollapsed,
      `a record whose only text is display:none collapses (${JSON.stringify(flip)})`);
    assert.equal(flip.cssHiddenReshown, 0,
      `a collapsed record with only CSS-hidden text stays collapsed, no flip-flop (${JSON.stringify(flip)})`);
    assert.ok(flip.cssHiddenEnd, `CSS-hidden-only record ends collapsed (${JSON.stringify(flip)})`);
    assert.ok(flip.laterShown,
      `content filled in after the record collapsed brings it back (${JSON.stringify(flip)})`);
    passed++;
  }

  step('19');
  // 19. 沙箱 srcdoc 的媒体内联（BUG-6132）：Windows 上隔离进程里的沙箱 frame 启动期发出的
  //     image:// / dictmedia:// 请求宿主收不到，所以父侧先经 getDictAsset 桥取回字节：
  //     <img> → data:，<link> → <style>，样式表里的相对 url()（背景图、字体）按样式表自己的
  //     路径解析后同样内联。srcdoc 里除超单文件上限的那一张外不能再有自定义 scheme 引用；
  //     沙箱里样式真的生效、图真的画出来（这个 Chrome 不认 image://，不内联就是裂图、没样式）。
  {
    const content = '<link rel="stylesheet" href="css/s.css"><img id="a" src="img/a.png">' +
      '<span class="btn" id="b">\u2315</span><span class="big" id="x">x</span>' +
      '<script>(function () {' +
      'var img = document.getElementById("a");' +
      'function done() { var cs = getComputedStyle(document.getElementById("b"));' +
      'parent.postMessage({ __fushiDictSandbox: 1, type: "error", message: "media:" + img.naturalWidth + ":" +' +
      ' cs.borderTopLeftRadius + ":" + (cs.backgroundImage.indexOf("data:image/png") >= 0 ? "bg" : cs.backgroundImage) }, "*");' +
      'var x = document.getElementById("x"), em = parseFloat(getComputedStyle(x).fontSize), tries = 0;' +
      '(function wait() { var wide = Math.round(x.getBoundingClientRect().width / em);' +
      ' if (wide !== 3 && tries++ < 150) { setTimeout(wait, 20); return; }' +
      ' parent.postMessage({ __fushiDictSandbox: 1, type: "error", message: "font:" + wide }, "*");' +
      ' x.append("\u4e00"); setTimeout(function () {' +
      ` parent.postMessage({ __fushiDictSandbox: 1, type: "error", message: "${SANDBOX_DONE}" }, "*"); }, 400); })(); }` +
      'if (img.complete) done(); else { img.onload = done; img.onerror = done; }' +
      '})();</script>';
    const r = await driver.evalOnPage(page(LOCKED), renderExpr(content, { until: sandboxDone }));
    assert.equal(r.frames.length, 1, 'scripted block mounted into one iframe');
    const srcdoc = r.frames[0].srcdoc;
    assert.ok(!srcdoc.includes('dictmedia://'), `no dictmedia:// left in the srcdoc (${srcdoc.slice(0, 400)})`);
    // 资源根（BUG-6136）本身不是媒体请求：<base href="image://dict/<词典>/"> 与辅助脚本里的
    // 资源根前缀常量 image://dict/ 不算，其余自定义 scheme 引用一个都不能剩。
    const custom = [...srcdoc.matchAll(/image:\/\/[^"')\s]*/gi)].map((m) => m[0])
      .filter((u) => u !== 'image://dict/' && u !== `image://dict/${encodeURIComponent('D')}/`);
    assert.deepEqual(custom, [
      'image://?dictionary=D&path=css%2Ffonts%2Ff.woff',
      'image://?dictionary=D&path=css%2Ffonts%2Fkanji.woff',
      'image://?dictionary=D&path=css%2Ffonts%2Fx.woff',
      'image://?dictionary=D&path=css%2Ffonts%2Fnobody.woff',
      'image://?dictionary=D&path=css%2Ffonts%2Felsewhere.woff',
      'image://?dictionary=D&path=css%2Fbig.png',
    ], `only fonts and the over-limit file keep a (resolved) image:// URL (${custom})`);
    // 字体不随 srcdoc 走，浏览器排版真要用哪一片才取哪一片；脚本后来写进来的字也算。
    const fonts = r.assetUrls.filter((u) => u.endsWith('.woff')).map((u) => u.slice(u.lastIndexOf('%2F') + 3));
    assert.deepEqual([...fonts].sort(), ['f.woff', 'kanji.woff', 'x.woff'],
      `only the slices layout reaches for are fetched, once each (${fonts})`);
    assert.ok(fonts.indexOf('kanji.woff') === 2, `the kanji slice waits for its character (${fonts})`);
    assert.ok(r.reports.some((m) => m.includes('font:3')), `the fetched font really renders (${r.reports})`);
    assert.ok(!/<link\b/i.test(srcdoc), 'stylesheet <link> replaced by an inline <style>');
    assert.ok(srcdoc.includes(`src="data:image/png;base64,${PNG_RED}"`), 'img inlined as a data: URL');
    assert.ok(srcdoc.includes(`url(&quot;data:image/png;base64,${PNG_BLUE}&quot;)`) ||
      srcdoc.includes(`url("data:image/png;base64,${PNG_BLUE}")`),
      'stylesheet ../img/bg.png resolved against css/ and inlined');
    assert.equal(r.frames[0].sandbox, 'allow-scripts', 'sandbox stays without allow-same-origin');
    assert.ok(!/https?:/i.test(r.frames[0].csp), 'sandbox CSP stays without network sources');
    const probe = r.reports.find((m) => m.includes('media:'));
    assert.ok(probe && probe.includes('media:1:50%:bg'),
      `inlined image decodes and the inlined stylesheet applies inside the sandbox (${r.reports})`);
    passed++;
  }

  step('20');
  // 20. 按视口排版的内容（BUG-6136）：物書堂转换版检索占位壳的结果面板把列表放进自己的纵向
  //     滚动容器，高度 = 视口高度 - 自身位置（visualViewport / innerHeight）。frame 按内容撑高时
  //     视口就是内容本身，列表被压到最小 64px。与竖排同一解法：固定阅读高度、frame 自己滚。
  {
    const rows = Array.from({ length: 60 }, (_, i) => `<li>row ${i}</li>`).join('');
    const panel = `<h2>Word</h2><ul id="l" style="overflow-y:auto;margin:0">${rows}</ul><script>
      function fit() {
        var l = document.getElementById('l');
        l.style.maxHeight = Math.max(64, Math.floor(window.innerHeight - l.getBoundingClientRect().top - 20)) + 'px';
      }
      fit();
      window.addEventListener('resize', fit);
    </script>`;
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      document.body.replaceChildren();
      document.body.appendChild(createGlossarySection('D', [{ content: ${JSON.stringify(panel)},
        definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
      await ${SETTLE};
      const expected = Math.round(Math.max(240, Math.min(window.innerHeight * 0.6, 640)));
      const f = () => document.querySelector('iframe');
      for (const deadline = Date.now() + 8000; Date.now() < deadline &&
        !(f() && f().style.height === expected + 'px');) {
        await new Promise((r) => setTimeout(r, 20));
      }
      await new Promise((r) => setTimeout(r, 300));
      return { height: f() && f().style.height, viewport: !!f() && f().hasAttribute('data-viewport'), expected };
    })()`);
    assert.ok(r.viewport, `viewport-bound content must be reported as such (${JSON.stringify(r)})`);
    assert.equal(r.height, `${r.expected}px`,
      `viewport-bound frame gets the fixed reading height, not its collapsed content height (${JSON.stringify(r)})`);
    passed++;
  }

  step('21');
  // 21. 词典资源根（BUG-6136）：沙箱文档带 <base href="image://dict/<词典>/">，词典脚本运行时拼的
  //     相对地址解析到同一本词典；CSP 放行 image: 脚本。此前脚本被内联、没有基址：
  //     document.baseURI 是 about:srcdoc，以自身 src 为基址的脚本第一行 new URL('') 就抛错。
  {
    const content = `<div id="t"></div><script>
      parent.postMessage({ __fushiDictSandbox: 1, type: 'error', message: 'base:' + document.baseURI +
        '|rel:' + new URL('monokakido-search/manifest.js', document.baseURI).href }, '*');
      parent.postMessage({ __fushiDictSandbox: 1, type: 'error', message: '${SANDBOX_DONE}' }, '*');
    </script>`;
    const r = await driver.evalOnPage(page(LOCKED), renderExpr(content, { until: sandboxDone }));
    const base = r.reports.find((m) => m.includes('base:'));
    assert.ok(base, `sandbox reported its base (${r.reports})`);
    const dict = encodeURIComponent('D');
    assert.ok(base.includes(`base:image://dict/${dict}/|rel:image://dict/${dict}/monokakido-search/manifest.js`),
      `relative resources resolve inside the same dictionary (${base})`);
    // 脚本一律经父页面取字节（下一场景），沙箱自己不按 URL 加载脚本。
    assert.ok(!/script-src [^;]*image:/.test(r.frames[0].csp), `no script loads by URL (${r.frames[0].csp})`);
    passed++;
  }

  step('22');
  // 22. 沙箱里的 entry://<键>（BUG-6136）：父页面按链接里的键回查，不按可见文字。物書堂转换版检索
  //     结果行是 <a href="entry://run%20%2840872%29">run</a>，按文字回查又落回同名占位壳。
  {
    const content = `<div></div><script>
      parent.postMessage({ __fushiDictSandbox: 1, type: 'link', href: 'entry://run%20%2840872%29',
        text: 'run', rect: {} }, '*');
      parent.postMessage({ __fushiDictSandbox: 1, type: 'error', message: '${SANDBOX_DONE}' }, '*');
    </script>`;
    const r = await driver.evalOnPage(page(LOCKED, null, true), renderExpr(content, { until: sandboxDone }));
    assert.deepEqual(r.lookups, ['run (40872)'], `entry:// resolves by its key (${JSON.stringify(r.lookups)})`);
    passed++;
  }

  step('23');
  // 23. 词典脚本以自己的 src 为基址再载入同包脚本（BUG-6136，物書堂转换版检索壳的做法）：
  //     初始脚本读到真实的 currentScript.src；运行时插入的 <script src=相对地址> 由父页面按 frame
  //     所属词典经桥取回、在沙箱里执行（currentScript 指向该元素），再派发 load；越出资源根的
  //     请求不给字节、派发 error。修复前：内联脚本 currentScript.src 为空串，new URL('') 抛错。
  //     内联脚本与外链脚本的先后不变（库在前、用库的内联脚本在后）。
  {
    const assets = {
      'search.js': `(function () {
        var self = document.currentScript;
        var base = new URL(self.src);
        window.__lib = 'lib';
        var report = function (m) { parent.postMessage({ __fushiDictSandbox: 1, type: 'error', message: m }, '*'); };
        report('self:' + self.src + '|in-stub:' + (document.querySelector('#stub script[src]') === self));
        var put = {};
        window.mkPut = function (v) { put[document.currentScript.src] = v; };
        var rows = document.createElement('script');
        rows.src = new URL('idx/rows-1.js', base).href;
        rows.onload = function () {
          report('rows:' + put[rows.src] + '|type:' + rows.type);
          var bad = document.createElement('script');
          bad.src = new URL('../../Other/x.js', base).href;
          bad.onerror = function () { report('escape-blocked'); report('${SANDBOX_DONE}'); };
          bad.onload = function () { report('escape-loaded'); report('${SANDBOX_DONE}'); };
          document.head.append(bad);
        };
        rows.onerror = function () { report('rows-error'); report('${SANDBOX_DONE}'); };
        document.head.append(rows);
      })();`,
      'idx/rows-1.js': 'mkPut("ok:" + document.currentScript.src);',
    };
    const content = `<div id="stub" data-mk-search-query="run"><script src="search.js"></script></div>
      <script>parent.postMessage({ __fushiDictSandbox: 1, type: 'error', message: 'order:' + (window.__lib || 'none') }, '*');</script>`;
    const r = await driver.evalOnPage(page(LOCKED), `(window.__dictAssets = ${JSON.stringify(assets)}, ` +
      `${renderExpr(content, { until: sandboxDone })})`);
    const messages = r.reports.map((m) => m.replace(/^\[D\] sandbox: /, ''));
    const pick = (prefix) => messages.find((m) => m.startsWith(prefix)) || `(missing ${prefix}: ${messages})`;
    assert.equal(pick('self:'), 'self:image://dict/D/search.js|in-stub:true');
    assert.equal(pick('order:'), 'order:lib', 'inline script after the external one still runs after it');
    assert.equal(pick('rows:'), 'rows:ok:image://dict/D/idx/rows-1.js|type:text/x-fushi-dict-script');
    assert.ok(messages.includes('escape-blocked'), `a URL outside the resource root gets no bytes (${messages})`);
    passed++;
  }

  step('24');
  // 24. 样式文本里的相对 url() 启动即生效（BUG-6132 × BUG-6136）：沙箱以词典资源根为 <base href>，
  //     释义里的 <style>、style 属性、注入 head 的词典 styles.css 中的相对 url() 都按词典根解析——
  //     不内联就是启动期的 image:// 请求（Windows 上隔离进程里的 frame 收不到；这个 Chrome 不认
  //     image://）。父侧要把三处都内联成 data:，沙箱里的脚本一开始就读到 data: 背景。
  {
    const content = '<style>.s{width:20px;height:20px;background:url(img/a.png)}</style>' +
      '<div class="s" id="s">s</div>' +
      '<div id="p" style="width:20px;height:20px;background-image:url(\'img/bg.png\')"></div>' +
      '<div class="d" id="d"></div>' +
      '<script>(function () {' +
      'function bg(id) { var v = getComputedStyle(document.getElementById(id)).backgroundImage;' +
      ' return v.indexOf("data:image/png") >= 0 ? "data" : v; }' +
      'parent.postMessage({ __fushiDictSandbox: 1, type: "error",' +
      ' message: "css:" + bg("s") + "|" + bg("p") + "|" + bg("d") }, "*");' +
      `parent.postMessage({ __fushiDictSandbox: 1, type: "error", message: "${SANDBOX_DONE}" }, "*");` +
      '})();</script>';
    // 随词典导入的样式表同样只带这条用得上的字体：Used 有字用到，Elsewhere 的规则没有命中。
    const dictStyles = { D: '.d{width:20px;height:20px;background:url("img/bg.png")}' +
      '@font-face{font-family:Used;src:url("css/fonts/used.woff")}.s{font-family:Used}' +
      '@font-face{font-family:Elsewhere;src:url("css/fonts/elsewhere.woff")}.nowhere{font-family:Elsewhere}' };
    const fontAsked = "window.__calls.some((c) => c.name === 'getDictAsset' && String(c.args[0].url).endsWith('.woff'))";
    const r = await driver.evalOnPage(page(LOCKED, dictStyles),
      renderExpr(content, { until: `${sandboxDone} && ${fontAsked}`, observeMs: 100 }));
    assert.equal(r.frames.length, 1, 'scripted block mounted into one iframe');
    const srcdoc = r.frames[0].srcdoc;
    const custom = [...srcdoc.matchAll(/image:\/\/[^"')\s]*/gi)].map((m) => m[0])
      .filter((u) => u !== 'image://dict/' && u !== `image://dict/${encodeURIComponent('D')}/`);
    assert.deepEqual(custom.map((u) => u.slice(u.lastIndexOf('%2F') + 3)), ['used.woff', 'elsewhere.woff'],
      `only fonts keep an image:// reference (${custom})`);
    assert.deepEqual(r.assetUrls.filter((u) => u.endsWith('.woff')), ['image://?dictionary=D&path=css%2Ffonts%2Fused.woff'],
      'only the font an element uses is fetched');
    const probe = r.reports.find((m) => m.includes('css:'));
    assert.ok(probe && probe.includes('css:data|data|data'),
      `<style>, style attribute and dictionary styles.css url() are data: at startup (${r.reports})`);
    passed++;
  }

  step('25');
  // 25. 词典翻阅整条阅读里同一判据（BUG-6046 / D18）：一条词条的记录全是占位（只有脚本、
  //     跑完也没产出）时不留空白，放一行宿主下发的提示；有一条真内容时占位照常收起、
  //     不出提示；退出整条阅读时提示撤掉。
  {
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      document.body.replaceChildren();
      const container = document.createElement('div');
      container.id = 'entries-container';
      document.body.appendChild(container);
      window.__fushiSetArticle({ dictionary: 'D', vertical: false, scale: 1, emptyLabel: 'NOTHING' });
      const stub = '<div data-stub="1"><script>0;</script></div>';
      const render = (items) => {
        container.replaceChildren();
        const contents = items.map((content, i) => ({ content, definitionTags: '', termTags: '', glossaryIndex: i }));
        container.appendChild(createGlossarySection('D', contents, 0, 0, 1));
      };
      const waitHidden = async (n) => {
        for (const deadline = Date.now() + 8000; Date.now() < deadline &&
          document.querySelectorAll('[data-fushi-empty-record]').length < n;) {
          await new Promise((r) => setTimeout(r, 20));
        }
      };
      render([stub, stub]);
      await ${SETTLE};
      await waitHidden(2);
      const notice = document.getElementById('fushi-article-empty');
      const allStub = { notice: notice ? notice.textContent : null };
      render([stub, '<p>real text</p>']);
      await ${SETTLE};
      await waitHidden(1);
      const mixed = { notice: !!document.getElementById('fushi-article-empty'),
        hidden: [...document.querySelectorAll('ol > li')].map((li) => li.style.display === 'none') };
      render([stub]);
      await ${SETTLE};
      await waitHidden(1);
      const single = !!document.getElementById('fushi-article-empty');
      window.__fushiSetArticle(null);
      const off = !!document.getElementById('fushi-article-empty');
      return { allStub, mixed, single, off };
    })()`);
    assert.equal(r.allStub.notice, 'NOTHING', `all-placeholder entry shows the notice (${JSON.stringify(r)})`);
    assert.deepEqual(r.mixed, { notice: false, hidden: [true, false] },
      `a real record hides the placeholder and no notice (${JSON.stringify(r)})`);
    assert.equal(r.single, true, `a single placeholder record also gets the notice (${JSON.stringify(r)})`);
    assert.equal(r.off, false, `leaving article mode removes the notice (${JSON.stringify(r)})`);
    passed++;
  }

  step('26');
  // 26. 词典翻阅整条阅读的页内锚点（entry://#id 指向沙箱里的目标）：父页面看不见沙箱内部，
  //     经沙箱 frame 随 articleReady 交来的 MessagePort 问目标位置（frame 是不透明源，不对
  //     '*' 广播），frame 回报后把目标滚到阅读区顶端，等着的锚点随之清掉。
  {
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      document.body.replaceChildren();
      const container = document.createElement('div');
      container.id = 'entries-container';
      container.style.cssText = 'height:300px;overflow-y:auto;';
      document.body.appendChild(container);
      window.__fushiSetArticle({ dictionary: 'D', vertical: false, scale: 1, emptyLabel: '' });
      const html = '<p>top</p><div style="height:2000px"></div><p id="far">far</p><script>0;</script>';
      container.appendChild(createGlossarySection('D', [{ content: html, definitionTags: '',
        termTags: '', glossaryIndex: 0 }], 0, 0, 1));
      await ${SETTLE};
      const frame = () => document.querySelector('iframe.dict-script-sandbox');
      for (const deadline = Date.now() + 4000; Date.now() < deadline &&
        !(frame() && parseFloat(frame().style.height) > 2000);) {
        await new Promise((r) => setTimeout(r, 20));
      }
      const before = container.scrollTop;
      const local = window.__fushiArticleScrollTo('far');
      for (const deadline = Date.now() + 4000; Date.now() < deadline &&
        window.__fushiArticlePendingAnchor !== null;) {
        await new Promise((r) => setTimeout(r, 20));
      }
      const after = container.scrollTop;
      window.__fushiSetArticle(null);
      return { local, height: frame() ? frame().style.height : null, before, after,
        pending: window.__fushiArticlePendingAnchor };
    })()`);
    assert.equal(r.local, false, `the anchor lives in the sandbox, not the host doc (${JSON.stringify(r)})`);
    assert.equal(r.pending, null, `the sandbox answered over its port (${JSON.stringify(r)})`);
    assert.ok(r.after > r.before + 1500, `the reading area scrolled to the anchor (${JSON.stringify(r)})`);
    passed++;
  }

  step('27');
  // 27. 词典脚本的 localStorage（拍板台 c3n-b6Qmjg，韦氏高阶双解 maldpeconfig / OALDPEX oaldcfg 的
  //     设置页）：沙箱是不透明源，原生 localStorage / sessionStorage 一读就抛 SecurityError，带设置的
  //     词典初始化脚本整段中止。沙箱文档里的垫片让读写照常：初值是宿主存着的这本词典的快照，
  //     写入经父页面攒批交 dictStorage 桥；超配额抛 QuotaExceededError。不要求用户激活。
  {
    const content = `<div id="o"></div><script>
      var report = function (m) { parent.postMessage({ __fushiDictSandbox: 1, type: 'error', message: m }, '*'); };
      try {
        var seen = localStorage.getItem('cfg');
        localStorage.setItem('cfg', 'zh-hans');
        localStorage.extra = '1';
        delete localStorage.extra;
        sessionStorage.setItem('s', '1');
        report('storage:' + seen + '|' + localStorage.cfg + '|' + localStorage.length + '|' +
          Object.keys(localStorage).join(',') + '|' + sessionStorage.getItem('s') + '|' + (typeof window.localStorage.getItem));
      } catch (e) { report('storage-threw:' + e.name); }
      var quota = 'none';
      try { localStorage.setItem('big', new Array(300000).join('x')); } catch (e) { quota = e.name; }
      report('quota:' + quota);
    </script>`;
    const applied = "window.__calls.some((c) => c.name === 'dictStorage' && c.args[0] && c.args[0].op === 'apply')";
    const r = await driver.evalOnPage(page(LOCKED), `(window.__dictStorageSeed = [['cfg', 'en']], ` +
      `${renderExpr(content, { until: applied })})`);
    const messages = r.reports.map((m) => m.replace(/^\[D\] sandbox: /, ''));
    assert.ok(messages.includes('storage:en|zh-hans|1|cfg|1|function'),
      `dictionary script reads the host snapshot and writes without throwing (${messages})`);
    assert.ok(messages.includes('quota:QuotaExceededError'), `over-quota write throws (${messages})`);
    assert.deepEqual(r.storageCalls, [
      { op: 'load', dictionary: 'D' },
      { op: 'apply', dictionary: 'D', clear: false, changes: [['cfg', 'zh-hans'], ['extra', null]] },
    ]);
    assert.equal(r.frames[0].sandbox, 'allow-scripts', 'the frame is still an opaque-origin sandbox');
    passed++;
  }

  step('28');
  // 28. 翻阅的竖排整条阅读，界面缩小（<html> zoom 0.8）时：正文仍占满视口高度；跳到锚点后目标列
  //     贴在右沿，前面的内容晚到（字体、图片）把它推走也跟着归位；用户动手滚过就不再拉回。
  {
    const content = '<style>.capped{height:min(40em,80vh);max-height:80vh;margin:4px 0}</style>' +
      '<div style="display:contents"><div class="capped" style="writing-mode:vertical-rl;font-size:16px;line-height:2">' +
      '<div id="late"></div>' + '前の語釈。'.repeat(900) + '<p id="t9" style="margin:0">目標</p>' +
      '後の語釈。'.repeat(1200) + '</div></div><script>setTimeout(function () { parent.postMessage({ __fushiDictSandbox: 1, type: "error",' +
      'message: "body:" + document.querySelector(".capped").offsetHeight + ":" + innerHeight + ":" + getComputedStyle(document.documentElement).overflowX }, "*"); }, 600);' +
      'setTimeout(function () {' +
      'document.getElementById("late").textContent = new Array(400).join("遅れて来た。"); }, 1200);</script>';
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      const wait = (ms) => new Promise((f) => setTimeout(f, ms));
      document.body.replaceChildren();
      document.body.style.margin = '0';
      document.documentElement.style.zoom = '0.8';
      const box = document.createElement('div');
      box.id = 'entries-container';
      document.body.appendChild(box);
      window.__fushiSetArticle({ dictionary: 'D', vertical: true });
      box.appendChild(createGlossarySection('D', [{ content: ${JSON.stringify(content)},
        definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
      const frame = () => document.querySelector('iframe');
      for (let i = 0; i < 300 && !(frame() && parseFloat(frame().style.width) > 2000); i++) await wait(20);
      window.__fushiArticleScrollTo('t9');
      await wait(300);
      // 目标列右沿离视口右沿多远：frame 里报的 right 是到 frame 右沿的距离。
      const off = () => new Promise((resolve) => {
        const onMessage = (e) => {
          if (e.source !== frame().contentWindow || !e.data || e.data.type !== 'anchor') return;
          removeEventListener('message', onMessage);
          const rect = frame().getBoundingClientRect();
          const scale = rect.width / frame().offsetWidth;
          resolve(Math.round(box.getBoundingClientRect().right - (rect.right - e.data.right * scale)));
        };
        addEventListener('message', onMessage);
        window.__fushiArticleScrollTo('t9');
      });
      const before = box.scrollLeft;
      const width = frame().offsetWidth;
      for (let i = 0; i < 300 && frame().offsetWidth <= width; i++) await wait(20);
      await wait(300);
      const moved = box.scrollLeft;
      const landed = await off();
      const out = { body: window.__calls.filter((c) => c.name === 'reportJsError').map((c) => JSON.stringify(c.args)).join(),
        height: Math.round(frame().getBoundingClientRect().height), view: innerHeight,
        before, moved, grown: frame().offsetWidth > width, landed, after: box.scrollLeft };
      document.documentElement.style.zoom = '';
      window.__fushiSetArticle(null);
      return out;
    })()`);
    assert.ok(r.height > r.view * 0.94 && r.height <= r.view,
      `the vertical frame fills the viewport whatever the interface zoom (${JSON.stringify(r)})`);
    assert.ok(/body:\d+:\d+:hidden/.test(r.body), `only the reader itself scrolls sideways, the frame does not (${JSON.stringify(r)})`);
    const capped = /body:(\d+):(\d+)/.exec(r.body);
    assert.ok(capped && Math.abs(capped[1] - capped[2]) <= 10,
      `a height cap in the dictionary's own stylesheet does not shorten the columns (${JSON.stringify(r)})`);
    assert.ok(r.grown && r.moved < r.before - 100, `late content moves the held anchor along (${JSON.stringify(r)})`);
    assert.ok(Math.abs(r.moved - r.after) <= 2 && Math.abs(r.landed) <= 40,
      `the anchor sits at the right edge (${JSON.stringify(r)})`);
    passed++;
  }

  step('29');
  // 29. 词典给整条正文铺的整页底色不透出来（弹窗 / 阅读区自己有背景）：与宿主同明暗的中性底才清，
  //     切主题跟着变；彩色底、与宿主明暗相反的底、正文里的标签和例句块都原样。
  {
    const report = '<script>const say = (k) => parent.postMessage({ __fushiDictSandbox: 1, type: "error", message: k + ":" +' +
      '["page", "inner", "box"].map((id) => getComputedStyle(document.getElementById(id)).backgroundColor.replace(/ /g, "")).join("|") }, "*");' +
      'setTimeout(() => say("a"), 500); new MutationObserver(() => setTimeout(() => say("b"), 100))' +
      '.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });</script>';
    const content = (css) => `<style>${css}</style><div id="page" class="page"><div id="inner"><p>本文</p>` +
      `<p id="box" style="background:#1e1e1e">例</p></div></div>${report}`;
    const cases = {
      own: content('.page{background-color:#1e1e1e!important;color:#eee}#inner{background:#222}' +
        '@media (prefers-color-scheme: light){.page{background-color:#fff!important}#inner{background:#fafafa}}'),
      other: content('.page{background:#fff;color:#000}#inner{background:#633}'),
    };
    const clear = 'rgba(0,0,0,0)';
    const box = 'rgb(30,30,30)';
    for (const [name, want] of Object.entries({
      own: [`a:${clear}|${clear}|${box}`, `b:${clear}|${clear}|${box}`],
      other: [`a:rgb(255,255,255)|rgb(102,51,51)|${box}`, `b:${clear}|rgb(102,51,51)|${box}`],
    })) {
      const r = await driver.evalOnPage(page(LOCKED), `(async () => {
        const wait = (ms) => new Promise((f) => setTimeout(f, ms));
        document.documentElement.setAttribute('data-theme', 'dark');
        document.body.replaceChildren(createGlossarySection('D', [{ content: ${JSON.stringify(cases[name])},
          definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
        const seen = () => window.__calls.filter((c) => c.name === 'reportJsError')
          .map((c) => (/[ab]:rgb.*?(?=")/.exec(JSON.stringify(c.args)) || [''])[0]).filter(Boolean);
        for (let i = 0; i < 200 && seen().length < 1; i++) await wait(20);
        document.documentElement.setAttribute('data-theme', 'light');
        for (let i = 0; i < 200 && seen().length < 2; i++) await wait(20);
        document.documentElement.removeAttribute('data-theme');
        return seen();
      })()`);
      assert.deepEqual(r.map((v) => v.replace(/\\+$/, '')), want, `page background: ${name} (${JSON.stringify(r)})`);
    }
    // 纸面清掉后：靠混合模式去底的图改成真透明；深色下写死的纯蓝链接提亮，浅色块里的不动；换回浅色还原。
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      const host = document.createElement('div');
      host.innerHTML = '<div style="background:#1e1e1e;color:#eee"><img id="ink" style="mix-blend-mode:screen;filter:invert(1)">' +
        '<img id="plain"><a id="blue" href="#x" style="color:#00f">1</a><a id="sky" href="#x" style="color:#6cf">2</a>' +
        '<p style="background:#fff"><a id="paper" href="#x" style="color:#00f">3</a></p></div>';
      document.body.replaceChildren(host);
      const cleared = [];
      const read = () => ['ink', 'plain'].map((id) => getComputedStyle(document.getElementById(id)).filter.replace(/"/g, ''))
        .concat(['blue', 'sky', 'paper'].map((id) => getComputedStyle(document.getElementById(id)).color));
      __dictClearPageBackground(host, 'dark', cleared);
      const dark = read();
      __dictRestorePageBackground(cleared);
      return { dark, back: read(), defs: document.querySelectorAll('#fushi-dict-screen').length };
    })()`);
    const blue = 'rgb(0, 0, 255)';
    const sky = 'rgb(102, 204, 255)';
    assert.deepEqual(r, {
      dark: ['invert(1) url(#fushi-dict-screen)', 'none', 'rgb(153, 153, 255)', sky, blue],
      back: ['invert(1)', 'none', blue, sky, blue],
      defs: 1,
    }, `blended images and dark links (${JSON.stringify(r)})`);
    passed++;
  }

  step('30');
  // 30. 整条阅读：两万多 px 的大词条也按内容撑高，不在 frame 里再滚一层；不套查词弹窗的词典卡片。
  {
    const content = '<div style="height:26000px">長い</div><script>void 0</script>';
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      const wait = (ms) => new Promise((f) => setTimeout(f, ms));
      const card = document.createElement('style');
      card.textContent = 'html .glossary-group { background: #1e242b; border: 1px solid; border-radius: 24px; padding: 16px; }';
      document.head.appendChild(card);
      const out = {};
      for (const article of [false, true]) {
        window.__fushiSetArticle(article ? { dictionary: 'D', vertical: false } : null);
        const host = document.createElement('div');
        host.id = 'entries-container';
        host.appendChild(createGlossarySection('D', [{ content: ${JSON.stringify(content)},
          definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
        document.body.replaceChildren(host);
        const height = () => parseFloat(host.querySelector('iframe.dict-script-sandbox')?.style.height) || 0;
        for (let i = 0; i < 250 && height() < 20000; i++) await wait(20);
        const group = getComputedStyle(host.querySelector('.glossary-group'));
        out[article] = [height(), group.backgroundColor.replace(/ /g, ''), group.borderTopWidth, group.borderTopLeftRadius, group.paddingLeft];
      }
      window.__fushiSetArticle(null);
      card.remove();
      return out;
    })()`);
    assert.deepEqual(r.false, [20000, 'rgb(30,36,43)', '1px', '24px', '16px'], JSON.stringify(r));
    assert.ok(r.true[0] >= 26000, JSON.stringify(r));
    assert.deepEqual(r.true.slice(1), ['rgba(0,0,0,0)', '0px', '0px', '0px'], JSON.stringify(r));
    passed++;
  }

  step('31');
  // 31. 切换词条不闪：整条阅读从挂上到定稿，每一帧看得见的正文都没有词典的整页底色，竖排的 frame
  //     不与静态副本并排露面；没有脚本的词典同样清底色，换主题跟着重算。
  {
    const page31 = (script) => '<style>.page{background-color:#1e1e1e;color:#eee}</style>' +
      `<div class="page"><p>本文</p></div>${script ? '<script>void 0</script>' : ''}`;
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      const frameTick = () => new Promise((f) => requestAnimationFrame(f));
      const root = document.documentElement;
      root.setAttribute('data-theme', 'dark');
      const out = {};
      for (const [name, html, vertical] of ${JSON.stringify([
        ['script', page31(true), true], ['plain', page31(false), false]])}) {
        window.__fushiSetArticle({ dictionary: 'D', vertical });
        const host = document.createElement('div');
        host.id = 'entries-container';
        const seen = new Set();
        host.appendChild(createGlossarySection('D', [{ content: html,
          definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
        document.body.replaceChildren(host);
        for (let i = 0; i < 90; i++) {
          await frameTick();
          const visible = (node) => node && getComputedStyle(node).visibility === 'visible';
          const pageEl = host.querySelector('.page');
          const frame = host.querySelector('iframe.dict-script-sandbox');
          if (visible(pageEl)) seen.add('static:' + getComputedStyle(pageEl).backgroundColor.replace(/ /g, ''));
          if (visible(frame)) seen.add(visible(pageEl) ? 'both' : 'frame');
        }
        out[name] = [...seen];
        if (name === 'plain') {
          root.setAttribute('data-theme', 'light');
          await frameTick(); await frameTick();
          out.light = getComputedStyle(host.querySelector('.page')).backgroundColor.replace(/ /g, '');
        }
      }
      window.__fushiSetArticle(null);
      root.removeAttribute('data-theme');
      return out;
    })()`);
    assert.deepEqual(r, { script: ['frame'], plain: ['static:rgba(0,0,0,0)'], light: 'rgb(30,30,30)' }, JSON.stringify(r));
    passed++;
  }

  step('32');
  // 32. 字体不闪：这条用到的词典字体 400 ms 后才到，正文等它换好了才露面；字体要不来时 1 秒封顶。
  {
    const content = '<p class="s">abc</p><script>void 0</script>';
    const r = await driver.evalOnPage(page(LOCKED, {
      D: '@font-face{font-family:Used;src:url("css/fonts/used.woff")}.s{font-family:Used}' }), `(async () => {
      const real = window.fetchDictMediaInline;
      const out = {};
      for (const delay of [400, 5000]) {
        let asked = 0;
        window.fetchDictMediaInline = async (url) => {
          if (!String(url).endsWith('.woff')) return real(url);
          asked = asked || performance.now();
          await new Promise((f) => setTimeout(f, delay));
          return real(url);
        };
        window.__fushiSetArticle({ dictionary: 'D', vertical: false });
        const host = document.createElement('div');
        host.id = 'entries-container';
        host.appendChild(createGlossarySection('D', [{ content: ${JSON.stringify(content)},
          definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
        document.body.replaceChildren(host);
        let shown = 0;
        for (let i = 0; i < 400 && !shown; i++) {
          await new Promise((f) => requestAnimationFrame(f));
          const node = host.querySelector('iframe.dict-script-sandbox') || host.querySelector('.s');
          if (node && getComputedStyle(node).visibility === 'visible') shown = performance.now();
        }
        out[delay] = { asked: asked > 0, waited: Math.round(shown - asked), frame: !!host.querySelector('iframe') };
      }
      window.fetchDictMediaInline = real;
      window.__fushiSetArticle(null);
      return out;
    })()`);
    const [late, never] = [r[400], r[5000]];
    assert.ok(late.asked && late.frame && late.waited >= 380 && late.waited < 900, JSON.stringify(r));
    assert.ok(never.asked && never.frame && never.waited < 1600, JSON.stringify(r));
    passed++;
  }

  step('34');
  // 34. 词典 styles.css 里按字切片的字体声明：每份 srcdoc 只带正文用得上的；脚本后来写进新字时按字补上，
  //     下一条提前要上次真用过的；没有 unicode-range 的、@media 里的照旧。
  {
    const slice = (name, range) => `@font-face{font-family:F;src:url("css/fonts/${name}.woff")${range ? ';unicode-range:' + range : ''}}`;
    const css = slice('any') + slice('a', 'U+4E00-4E0F') + slice('b', 'U+5F??') + slice('c', 'U+3042, U+6C34') +
      Array.from({ length: 24 }, (_, n) => slice('fill', `U+E${100 + n}`)).join('') +
      '@font-face{font-family:G;src:url("css/fonts/g.woff");unicode-range:U+E200}' +
      `@media print{${slice('print', 'U+4E00')}}` + '.s{font-family:F}/* 弓 */ .水{color:red}';
    const r = await driver.evalOnPage(page(LOCKED, { D: css }), `(async () => {
      const real = window.fetchDictMediaInline;
      const asked = [];
      window.fetchDictMediaInline = async (url) => {
        if (!String(url).endsWith('.woff')) return real(url);
        asked.push(String(url).match(/fonts%2F(\\w+)/)[1]);
        return real('image://?dictionary=D&path=css%2Ffonts%2Fx.woff');
      };
      // 等到该要的字体都要了再看（机器忙时要几秒），多留一会儿好让不该要的也露出来。
      const show = async (content, want) => {
        const host = document.createElement('div');
        host.appendChild(createGlossarySection('D', [{ content, definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
        document.body.replaceChildren(host);
        asked.length = 0;
        for (let i = 0; i < 400 && !want.every((w) => asked.includes(w)); i++) await new Promise((f) => setTimeout(f, 20));
        await new Promise((f) => setTimeout(f, 300));
        const doc = (host.querySelector('iframe') || {}).srcdoc || '';
        const given = (doc.match(/<style data-fushi-faces="([^"]*)" data-fushi-eager="([^"]*)">/) || []).slice(1);
        return { given, asked: [...new Set(asked)].sort() };
      };
      const out = [];
      out.push(await show('<p class="s">&#x4e00;</p><script>void 0</' + 'script>', ['a']));
      out.push(await show('<p class="s">&#x4e01;</p><script>setTimeout(function () {' +
        "document.querySelector('.s').textContent += String.fromCharCode(0x5f13);}, 100)</" + 'script>', ['b']));
      window.fetchDictMediaInline = real;
      return out;
    })()`);
    // 序号：0 = 没有范围的，1 = 一，2 = 弓，3 = あ / 水，4～27 是凑成大族的切片，28 =
    // 只有一条的小族（整组留着：WebKit 挑后备字体要看它）。选择器与注释里的字不算正文。
    assert.equal(r[0].given[0], '0,1,28', JSON.stringify(r));
    assert.equal(r[0].given[1], '', JSON.stringify(r));
    assert.ok(r[0].asked.includes('a') && !r[0].asked.includes('b') && !r[0].asked.includes('c'), JSON.stringify(r));
    assert.equal(r[1].given[0], '0,1,28', JSON.stringify(r));
    assert.ok(r[1].given[1].split(',').includes('1'), JSON.stringify(r));
    assert.ok(r[1].asked.includes('b') && !r[1].asked.includes('c'), JSON.stringify(r));
    passed++;
  }

  step('33');
  // 33. 切换词条没有空白：上一条留在原位（连同滚动位置）直到新的一条亮出来，任何一帧都恰好看得见
  //     一条；连着切几次也一样；新的一条没有正文时上一条立刻撤掉。
  {
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      const tick = () => new Promise((f) => requestAnimationFrame(f));
      const make = document.createElement('div');
      make.id = 'entries-container';
      document.body.replaceChildren(make);
      const box = () => document.getElementById('entries-container');
      const show = (word, script, vertical) => {
        window.__fushiSetArticle({ dictionary: 'D', vertical });
        window.__fushiArticleHold();
        box().innerHTML = '';
        if (!word) return;
        box().appendChild(createGlossarySection('D', [{ content: '<div id="' + word + '"' +
          (vertical ? ' style="writing-mode:vertical-rl"' : '') + '>' +
          '<p>本文本文本文</p>'.repeat(120) + '</div>' + (script ? '<script>void 0</script>' : ''),
          definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
      };
      const bodies = () => [...document.querySelectorAll('.glossary-content')].filter((n) => {
        const shown = n.querySelector('iframe') || n.querySelector('p');
        return shown && getComputedStyle(shown).visibility === 'visible' && shown.getBoundingClientRect().height > 0;
      });
      const held = () => document.querySelector('.fushi-article-held');
      const out = {};
      for (const [name, script, vertical] of [['script', true, true], ['plain', false, false]]) {
        const counts = new Set();
        show('a', script, vertical);
        for (let i = 0; i < 60; i++) await tick();
        const first = bodies()[0];
        const scroller = vertical ? box() : document.scrollingElement;
        if (vertical) scroller.scrollLeft = -300; else scroller.scrollTop = 300;
        await tick();
        const before = first.getBoundingClientRect();
        show('b', script, vertical);
        window.scrollTo(0, 0);
        const after = first.getBoundingClientRect();
        const kept = !!held() && held().contains(first);
        for (let i = 0; i < 90; i++) {
          if (i === 1 || i === 3) show('c' + i, script, vertical);
          await tick();
          counts.add(bodies().length);
        }
        out[name] = { kept, moved: Math.round(Math.abs(after.left - before.left) + Math.abs(after.top - before.top)),
          scrolled: Math.round(Math.abs(vertical ? before.right - innerWidth : before.top)) > 100,
          counts: [...counts], left: !!held(), old: first.isConnected };
        show('', script, vertical);
        await tick();
        out[name].empty = !!held();
      }
      window.__fushiSetArticle(null);
      return out;
    })()`);
    assert.deepEqual(r.script, { kept: true, moved: 0, scrolled: true, counts: [1], left: false, old: false, empty: false }, JSON.stringify(r));
    // 没有脚本、字体已就绪的词典当场就亮出来，用不着留。
    assert.deepEqual([r.plain.counts, r.plain.left, r.plain.empty], [[1], false, false], JSON.stringify(r));
    assert.equal(r.plain.moved, 0, JSON.stringify(r));
    passed++;
  }

  step('35');
  // 35. 竖排词典里的横排页（附录、索引、扫描页）：正文自己是横排或什么都没写，就占满宽度按横排呈现、
  //     上下滚；换回竖排的词条又是竖排；只改字号不把横排页变回竖排。有脚本、没脚本两条路都一样。
  {
    const r = await driver.evalOnPage(page(LOCKED), `(async () => {
      const wait = (ms) => new Promise((f) => setTimeout(f, ms));
      const make = document.createElement('div');
      make.id = 'entries-container';
      document.body.replaceChildren(make);
      const box = () => document.getElementById('entries-container');
      const look = () => {
        const shown = box().querySelector('iframe') || box().querySelector('.glossary-content');
        return { v: __fushiArticle.vertical, cls: box().classList.contains('fushi-article-vertical'),
          root: document.documentElement.classList.contains('fushi-article-vertical'),
          wide: shown.getBoundingClientRect().width > innerWidth * 0.8,
          tall: document.documentElement.scrollHeight > innerHeight * 1.5, held: !!document.querySelector('.fushi-article-held') };
      };
      const out = {};
      for (const script of [true, false]) {
        const rows = [];
        for (const style of ['writing-mode:vertical-rl', 'writing-mode:horizontal-tb', '', 'writing-mode:vertical-rl']) {
          window.__fushiSetArticle({ dictionary: 'D', vertical: true, scale: 1 });
          window.__fushiArticleHold();
          box().innerHTML = '';
          box().appendChild(createGlossarySection('D', [{ content: '<div style="' + style + '">' +
            '<p>本文本文本文</p>'.repeat(200) + '</div>' + (script ? '<script>void 0</script>' : ''),
            definitionTags: '', termTags: '', glossaryIndex: 0 }], 0, 0, 1));
          for (let i = 0; i < 100 && (i < 5 || document.querySelector('.fushi-article-held') ||
            [...box().querySelectorAll('.glossary-content')].some((n) => n.style.visibility === 'hidden')); i++) await wait(20);
          await wait(50);
          rows.push(look());
          window.__fushiSetArticle({ dictionary: 'D', vertical: true, scale: 1.5 });
          rows.push(look().v);
        }
        out[script ? 'script' : 'plain'] = rows;
        window.__fushiSetArticle(null);
        box().innerHTML = '';
      }
      return out;
    })()`);
    for (const name of ['script', 'plain']) {
      const rows = r[name];
      [true, false, false, true].forEach((vertical, i) => {
        const at = rows[i * 2];
        assert.deepEqual([at.v, at.cls, at.root, at.held], [vertical, vertical, vertical, false], `${name} ${i} ${JSON.stringify(r)}`);
        if (!vertical) assert.ok(at.wide && at.tall, `${name} ${i} ${JSON.stringify(r)}`);
        assert.equal(rows[i * 2 + 1], vertical, `${name} ${i}: 只改字号不改排向 ${JSON.stringify(r)}`);
      });
    }
    passed++;
  }

  step('done');
} finally {
  clearTimeout(watchdog);
  await driver.close();
  server.close();
}
console.log(`PASS ${passed} dictionary sandbox scenarios`);
