// 带脚本词典词条在扩展里的两层沙箱（BUG-3762 扩展版，docs/specs/2026-10-23-dictionary-script-sandbox.md）：
//   ① manifest 声明 sandbox 页与两份 CSP（外层扩展页 frame-src 'self'、内层 connect-src 'none'）；
//   ② 外层 dict-frame.js 只认父窗口交来的那一个 port、只把白名单类型转出去；
//   ③ popup.js 在扩展上下文挂外层 frame、经 port 投递文档，不再走 _fushiLockBridge。
//   ④ 两条挂载路径（扩展两层 frame / app 内 srcdoc）共用的两件事：frame 元素声明
//      color-scheme: normal，静态副本留到沙箱报出第一个高度（真浏览器里的画布见
//      fushi/test/pages/popup_dict_sandbox_harness.mjs 场景 14、15）。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// vm 里建的对象原型属于另一个 realm，比结构前先转成本 realm 的普通值。
const eq = (actual, expected, message) =>
  assert.deepEqual(actual === undefined ? undefined : JSON.parse(JSON.stringify(actual)), expected, message);

const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, 'manifest.json'), 'utf8'));

function directives(policy) {
  const map = new Map();
  for (const part of `${policy}`.split(';')) {
    const tokens = part.trim().split(/\s+/).filter(Boolean);
    if (tokens.length) map.set(tokens[0], tokens.slice(1));
  }
  return map;
}

// ---------------------------------------------------------------- manifest

test('manifest：dict-sandbox.html 声明为 sandbox 页，沙箱 CSP 收紧', () => {
  eq(manifest.sandbox && manifest.sandbox.pages, ['dict-sandbox.html']);
  const csp = directives(manifest.content_security_policy.sandbox);
  eq(csp.get('sandbox'), ['allow-scripts'], '只给 allow-scripts，绝不 allow-same-origin');
  eq(csp.get('default-src'), ["'none'"]);
  eq(csp.get('connect-src'), ["'none'"]);
  eq(csp.get('frame-src'), ["'none'"]);
  eq(csp.get('form-action'), ["'none'"]);
  eq(csp.get('base-uri'), ["'none'"]);
  eq(csp.get('script-src'), ["'unsafe-inline'", "'unsafe-eval'"]);
  // 媒体只认父侧内联好的 data:（和沙箱脚本自建的 blob:），不留任何网络来源。
  for (const name of ['img-src', 'font-src', 'media-src', 'style-src']) {
    for (const source of csp.get(name) || []) {
      assert.ok(["'unsafe-inline'", 'data:', 'blob:'].includes(source), `${name} 不得放行 ${source}`);
    }
  }
});

test('manifest：扩展页 CSP 显式写出 MV3 默认 + frame-src self；外层可被网页嵌入', () => {
  const csp = directives(manifest.content_security_policy.extension_pages);
  eq(csp.get('script-src'), ["'self'"]);
  eq(csp.get('object-src'), ["'self'"]);
  eq(csp.get('frame-src'), ["'self'"]);
  const war = manifest.web_accessible_resources.flatMap((entry) => entry.resources);
  assert.ok(war.includes('dict-frame.html'));
  // Chrome 对网页里的嵌套扩展 frame 也查 WAR（headless Chromium 实测不列就 Denying load）。
  assert.ok(war.includes('dict-sandbox.html'));
  const html = fs.readFileSync(path.join(__dirname, 'dict-frame.html'), 'utf8');
  assert.match(html, /<script src="dict-frame\.js"><\/script>/);
  assert.doesNotMatch(html, /<script>(?!<\/script>)/, '扩展页 CSP 不许内联脚本');
});

test('dict-sandbox.html：只收扩展源 parent 的一次 render，document.write 渲染', () => {
  const html = fs.readFileSync(path.join(__dirname, 'dict-sandbox.html'), 'utf8');
  assert.match(html, /event\.source !== window\.parent \|\| event\.origin !== relayOrigin/);
  assert.match(html, /removeEventListener\('message', onMessage\)/);
  assert.match(html, /document\.open\(\);\s*document\.write\(data\.html\);\s*document\.close\(\);/);
});

// ---------------------------------------------------------------- dict-frame.js

function relayWorld() {
  const windowListeners = {};
  const parent = { name: 'parent' };
  const created = [];
  const body = { children: [], appendChild(child) { this.children.push(child); } };
  const document = {
    body,
    createElement(tag) {
      const element = {
        tag, attrs: {}, style: {}, listeners: {}, removed: false,
        contentWindow: { posted: [], postMessage(data, origin) { this.posted.push({ data, origin }); } },
        setAttribute(k, v) { this.attrs[k] = v; },
        addEventListener(name, handler) { this.listeners[name] = handler; },
        remove() { this.removed = true; },
      };
      created.push(element);
      return element;
    },
  };
  const window = { parent, addEventListener(name, handler) { windowListeners[name] = handler; } };
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'dict-frame.js'), 'utf8'),
    vm.createContext({ window, document, isFinite, Number, String, Math }));
  const sent = [];
  const port = { postMessage(data) { sent.push(data); } };
  const message = (data, source, origin = 'chrome-extension://abc', ports = []) =>
    windowListeners.message({ data, source, origin, ports });
  return { parent, port, sent, created, message, get inner() { return created[0]; } };
}

function connectedRelay() {
  const w = relayWorld();
  w.message({ __fushiDictFrame: 1, type: 'connect' }, w.parent, 'http://host.example', [w.port]);
  w.port.onmessage({ data: { type: 'render', html: '<p>doc</p>' } });
  const inner = w.inner;
  w.message({ __fushiDictSandbox: 1, type: 'ready' }, inner.contentWindow, 'null');
  return { ...w, inner };
}

test('dict-frame：只认来自 parent 的第一份 connect；之后父窗口的 window message 一律不理', () => {
  const w = relayWorld();
  const rogue = { postMessage() { throw new Error('rogue port must not be used'); } };
  w.message({ __fushiDictFrame: 1, type: 'connect' }, { name: 'not-parent' }, 'http://x', [rogue]);
  assert.equal(rogue.onmessage, undefined, '非 parent 来源的 connect 不收');
  w.message({ __fushiDictFrame: 1, type: 'connect' }, w.parent, 'http://host.example', [w.port]);
  assert.equal(typeof w.port.onmessage, 'function');
  w.message({ __fushiDictFrame: 1, type: 'connect' }, w.parent, 'http://host.example', [rogue]);
  assert.equal(rogue.onmessage, undefined, '已连上后不换 port');
  // 父窗口（宿主网页脚本也能发）冒充内层消息：source 不是内层 → 丢。
  w.message({ __fushiDictSandbox: 1, type: 'select', text: 'x' }, w.parent, 'null');
  eq(w.sent, []);
});

test('dict-frame：render 建 sandbox 内层，ready 后只投递一次文档', () => {
  const w = relayWorld();
  w.message({ __fushiDictFrame: 1, type: 'connect' }, w.parent, 'http://host.example', [w.port]);
  w.port.onmessage({ data: { type: 'render', html: '<p>doc</p>' } });
  w.port.onmessage({ data: { type: 'render', html: '<p>second</p>' } });
  assert.equal(w.created.length, 1, '一个中继只建一个内层');
  const inner = w.inner;
  assert.equal(inner.tag, 'iframe');
  assert.equal(inner.src, 'dict-sandbox.html');
  assert.equal(inner.attrs.sandbox, 'allow-scripts');
  w.message({ __fushiDictSandbox: 1, type: 'ready' }, inner.contentWindow, 'null');
  w.message({ __fushiDictSandbox: 1, type: 'ready' }, inner.contentWindow, 'null');
  assert.equal(inner.contentWindow.posted.length, 1, '词典脚本再发 ready 也不会重投');
  eq(inner.contentWindow.posted[0].data, { __fushiDictSandboxRender: 1, html: '<p>doc</p>' });
});

test('dict-frame：中继只收已连接端口的合法明暗，文档加载前的切换不会丢', () => {
  const w = relayWorld();
  w.message({ __fushiDictFrame: 1, type: 'connect' }, w.parent, 'http://host.example', [w.port]);
  w.port.onmessage({ data: { type: 'render', html: '<p>doc</p>' } });
  w.port.onmessage({ data: { type: 'theme', theme: 'dark' } });
  const src = w.inner.contentWindow;
  w.message({ __fushiDictSandbox: 1, type: 'ready' }, src, 'null');
  w.inner.listeners.load();
  eq(src.posted.at(-1).data, { __fushiDictTheme: 1, theme: 'dark' });
  w.port.onmessage({ data: { type: 'theme', theme: 'light', extra: 1 } });
  w.port.onmessage({ data: { type: 'theme', theme: 'auto' } });
  w.message({ type: 'theme', theme: 'dark' }, w.parent);
  eq(src.posted.at(-1).data, { __fushiDictTheme: 1, theme: 'light' });
  assert.equal(src.posted.length, 3);
});

test('dict-frame：内层消息按白名单逐字段重建后转给 port', () => {
  const w = connectedRelay();
  const src = w.inner.contentWindow;
  w.message({ __fushiDictSandbox: 1, type: 'height', value: 99999 }, src, 'null');
  w.message({ __fushiDictSandbox: 1, type: 'select', text: '検索'.repeat(100), rect: { x: 1, y: 'bad' }, extra: 'leak' }, src, 'null');
  w.message({ __fushiDictSandbox: 1, type: 'link', href: 'sound://a.mp3', text: 'a', rect: null }, src, 'null');
  w.message({ __fushiDictSandbox: 1, type: 'callHandler', name: 'updateEntry' }, src, 'null');
  w.message({ __fushiDictSandbox: 1, type: 'select', text: 'origin' }, src, 'chrome-extension://abc');
  w.message({ type: 'select', text: 'no marker' }, src, 'null');
  assert.equal(w.sent.length, 3);
  eq(w.sent[0], { __fushiDictSandbox: 1, type: 'height', value: 20000 });
  assert.equal(w.inner.style.height, '20000px');
  eq(Object.keys(w.sent[1]).sort(), ['__fushiDictSandbox', 'rect', 'text', 'type']);
  assert.equal(w.sent[1].text.length, 64);
  eq(w.sent[1].rect, { x: 1, y: 0, width: 0, height: 0 });
  eq(w.sent[2], { __fushiDictSandbox: 1, type: 'link', href: 'sound://a.mp3', text: 'a',
    rect: { x: 0, y: 0, width: 0, height: 0 } });
});

test('dict-frame：页内跳转的 scroll 消息只转纵坐标并封顶', () => {
  const w = connectedRelay();
  const src = w.inner.contentWindow;
  w.message({ __fushiDictSandbox: 1, type: 'scroll', y: 480, extra: 'leak' }, src, 'null');
  w.message({ __fushiDictSandbox: 1, type: 'scroll', y: 1e9 }, src, 'null');
  w.message({ __fushiDictSandbox: 1, type: 'scroll', y: 'top' }, src, 'null');
  assert.equal(w.sent.length, 2);
  eq(w.sent[0], { __fushiDictSandbox: 1, type: 'scroll', y: 480 });
  eq(w.sent[1], { __fushiDictSandbox: 1, type: 'scroll', y: 20000 });
});

test('dict-frame：渲染后超过两次 load（被导航走）就拆掉内层', () => {
  const w = connectedRelay();
  w.inner.listeners.load(); // dict-sandbox.html
  w.inner.listeners.load(); // document.close 完成
  assert.equal(w.inner.removed, false);
  w.inner.listeners.load(); // 导航（被 frame-src 拦下的错误页也算）
  assert.equal(w.inner.removed, true);
  assert.equal(w.sent.at(-1).type, 'error');
});

// ---------------------------------------------------------------- popup.js

const { popupSource: POPUP, popupBridgeSource } = require('./scripts/popup-source-fixture.js');
const SLICE_START = "const FUSHI_BRIDGE_LOCKED = 'fushi-bridge-locked-v1';";
const SLICE_END = '// 把文本节点里的裸 URL 换成 <a>';

function popupWorld({ chrome, lockReply = null } = {}) {
  const start = POPUP.indexOf(SLICE_START);
  const end = POPUP.indexOf(SLICE_END);
  assert.ok(start >= 0 && end > start, 'popup.js 沙箱段落找不到');
  const calls = [];
  const posted = [];
  const channels = [];
  function element(tag) {
    return {
      tag, attrs: {}, style: {}, listeners: {}, isConnected: true, className: '',
      contentWindow: { postMessage(data, origin, transfer) { posted.push({ data, origin, transfer }); } },
      setAttribute(k, v) { this.attrs[k] = v; },
      getAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attrs, k) ? this.attrs[k] : null; },
      hasAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attrs, k); },
      removeAttribute(k) { delete this.attrs[k]; },
      // 与 DOM 的 Element.toggleAttribute 同义：给了 force 就按它设 / 删，返回是否在。
      toggleAttribute(k, force) {
        const on = force === undefined ? !this.hasAttribute(k) : Boolean(force);
        if (on) this.attrs[k] = '';
        else delete this.attrs[k];
        return on;
      },
      // 桩 frame 不在任何释义块里（真实 DOM 的收起逻辑由 popup_dict_sandbox_harness.mjs 覆盖）。
      closest() { return null; },
      addEventListener(name, handler) { this.listeners[name] = handler; },
      remove() { this.isConnected = false; },
      getBoundingClientRect() { return { left: 10, top: 20 }; },
    };
  }
  class MessageChannel {
    constructor() {
      this.port1 = { sent: [], closed: false, postMessage(d) { this.sent.push(d); }, close() { this.closed = true; } };
      this.port2 = { name: 'port2' };
      channels.push(this);
    }
  }
  const windowObj = {
    flutter_inappwebview: {
      callHandler(name, ...args) {
        calls.push([name, ...args]);
        return Promise.resolve(name === '_fushiLockBridge' ? lockReply : null);
      },
    },
    addEventListener() {},
    dictionaryStyles: {},
  };
  // 真实词典块里，静态副本与后挂的 0 高沙箱 frame 并存到沙箱报出第一个高度（__dictSandboxKeepStatic）。
  const wrapper = {
    isConnected: true, nodes: [],
    get children() { return this.nodes; },
    get childNodes() { return this.nodes; },
    replaceChildren(...nodes) { this.nodes = nodes; },
    appendChild(node) { this.nodes.push(node); },
  };
  const staticNode = { static: true, remove() { wrapper.nodes.splice(wrapper.nodes.indexOf(this), 1); } };
  const ctx = {
    window: windowObj,
    document: { createElement: element, activeElement: null },
    navigator: { userActivation: { isActive: true } },
    chrome,
    URL,
    MessageChannel,
    getComputedStyle: () => ({ color: 'red', fontSize: '16px', fontFamily: 'serif' }),
    dictHtmlFragment: () => staticNode,
    dictSandboxHtml: (html) => `${html}`,
    // BUG-6136：app 内沙箱文档的 <base href>（真实实现在 app 的 dict-media.js）。
    dictResourceBaseUrl: (dict) => `image://dict/${encodeURIComponent(dict)}/`,
    fetchDictAsset: async () => null,
    // BUG-6132：沙箱 srcdoc 的媒体 / CSS url() 内联（真实实现在 dict-media.js，两条挂载路径都
    // 无条件调用——缺了就该照常抛错，不能静默退回裂图）。这里原样返回。
    fushiDictInlineBudget: () => ({ remaining: 0 }),
    fushiDictSandboxInlineMedia: async (html) => `${html}`,
    fushiDictSandboxInlineCss: async (css) => `${css}`,
    normalizeDictMediaPath: (p) => p,
    reportDictScriptError: () => {},
    stripDictCssRemoteRefs: (css) => css,
    rewriteDictionaryMediaPath: () => null,
    playWordAudio: () => {},
    isDangerousDictUrl: () => false,
  };
  vm.createContext(ctx);
  // 与扩展生产环境相同，先装 dict-media.js 中唯一的明暗改写器。
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'vendor', 'dict-media.js'), 'utf8'), ctx);
  vm.runInContext(popupBridgeSource + POPUP.slice(start, end), ctx);
  // 沙箱 link 消息按 entry://<键> 回查（BUG-6136）：真实解析函数在 popup.js 主文档链接那段。
  vm.runInContext(POPUP.match(/function dictEntryLinkTarget\(href\) \{[\s\S]*?\n\}/)[0], ctx);
  return { ctx, calls, posted, channels, wrapper, staticNode,
    mount(html) { vm.runInContext('mountDictScriptSandbox', ctx)(wrapper, html, 'NLT'); } };
}

const flush = () => new Promise((resolve) => setImmediate(resolve));

// 两条挂载路径共用的两件事：frame 不带走宿主的 color-scheme（否则深色主题下 Chromium 给子 frame
// 画一层不透明白底），静态副本留到沙箱报出第一个高度。真浏览器里的像素级断言见
// fushi/test/pages/popup_dict_sandbox_harness.mjs 场景 14、15。
const FRAME_STYLE = 'display:block;width:100%;height:0;border:0;background:transparent;color-scheme:normal;';

// frame 挂入后、沙箱报高度之前调：静态副本与 0 高 frame 并存；reportHeight 之后再量，
// 只剩 frame、高度已撑开。
function assertStaticKeptUntilHeight(w, frame, reportHeight) {
  assert.deepEqual(w.wrapper.nodes, [w.staticNode, frame], 'frame 以 0 高挂入时静态副本还在');
  assert.equal(frame.style.height, undefined);
  reportHeight();
  assert.deepEqual(w.wrapper.nodes, [frame], '沙箱报出第一个高度后撤掉静态副本');
  assert.notEqual(frame.style.height, undefined);
}

test('popup.js（扩展上下文）：挂外层 dict-frame.html，经 port 投递文档，不锁桥', async () => {
  const w = popupWorld({ chrome: { runtime: { id: 'abc', getURL: (p) => `chrome-extension://abc/${p}` } } });
  w.mount('<p>語</p><script>draw()</script>');
  await flush();
  const frame = w.wrapper.children[1];
  assert.equal(w.wrapper.children[0], w.staticNode, '静态副本与 0 高的外层 frame 并存');
  assert.equal(frame.tag, 'iframe');
  assert.equal(frame.src, 'chrome-extension://abc/dict-frame.html');
  assert.equal(frame.style.cssText, FRAME_STYLE);
  assert.equal(frame.attrs.sandbox, undefined, '外层必须是扩展源，不能加 sandbox');
  assert.ok(!w.calls.some((c) => c[0] === '_fushiLockBridge'), '扩展里不走 fushiLockBridge');

  frame.listeners.load();
  assert.equal(w.posted.length, 1);
  eq(w.posted[0].data, { __fushiDictFrame: 1, type: 'connect' });
  assert.equal(w.posted[0].origin, 'chrome-extension://abc');
  assert.equal(w.posted[0].transfer[0], w.channels[0].port2);
  const port = w.channels[0].port1;
  assert.equal(port.sent.length, 1);
  assert.equal(port.sent[0].type, 'render');
  assert.match(port.sent[0].html, /<script>draw\(\)<\/script>/);
  assert.match(port.sent[0].html, /__fushiDictSandbox = 1/, '文档里带 helper');
  assert.match(port.sent[0].html, /connect-src 'none'/, '文档里照旧带沙箱 meta CSP');

  // 回来的消息走同一套处理：高度（撑开的同时撤掉静态副本）、点词查词（加上 frame 偏移）、外链丢弃。
  assertStaticKeptUntilHeight(w, frame, () =>
    port.onmessage({ data: { __fushiDictSandbox: 1, type: 'height', value: 321 } }));
  assert.equal(frame.style.height, '321px');
  port.onmessage({ data: { __fushiDictSandbox: 1, type: 'select', text: '語', rect: { x: 1, y: 2 } } });
  eq(w.calls.at(-1), ['textSelected', '語', { x: 11, y: 22, width: 0, height: 0 }]);
  const before = w.calls.length;
  port.onmessage({ data: { __fushiDictSandbox: 1, type: 'link', href: 'https://evil/?w=x', text: 'x' } });
  assert.equal(w.calls.length, before, '沙箱来的外链一律丢');

  // 外层被换地址（宿主页能改 src）→ 再 load 即拆掉。
  frame.listeners.load();
  assert.equal(frame.isConnected, false);
  assert.equal(port.closed, true);
});

test('popup.js（扩展上下文）：没有用户激活时点词消息不放行', async () => {
  const w = popupWorld({ chrome: { runtime: { id: 'abc', getURL: (p) => `chrome-extension://abc/${p}` } } });
  w.ctx.navigator.userActivation.isActive = false;
  w.mount('<script>x()</script>');
  await flush();
  w.wrapper.children.at(-1).listeners.load();
  w.channels[0].port1.onmessage({ data: { __fushiDictSandbox: 1, type: 'select', text: '語' } });
  assert.ok(!w.calls.some((c) => c[0] === 'textSelected'));
});

test('popup.js（app 内 srcdoc 沙箱）：桥锁定后挂 frame，静态副本留到沙箱报出第一个高度', async () => {
  const w = popupWorld({ lockReply: 'fushi-bridge-locked-v1' });
  w.mount('<p>語</p><script>draw()</script>');
  await flush();
  const frame = w.wrapper.children[1];
  assert.equal(frame.tag, 'iframe');
  assert.equal(frame.attrs.sandbox, 'allow-scripts');
  assert.match(frame.srcdoc, /<script>draw\(\)<\/script>/);
  // BUG-6136：沙箱文档以词典资源根为基址；脚本字节一律经父页面取，CSP 不放行按 URL 加载脚本。
  assert.ok(frame.srcdoc.includes('<base href="image://dict/NLT/">'), frame.srcdoc.slice(0, 400));
  assert.doesNotMatch(frame.attrs.csp, /script-src [^;]*image:/);
  assert.equal(frame.style.cssText, FRAME_STYLE);
  assertStaticKeptUntilHeight(w, frame, () => vm.runInContext('__dictSandboxOnMessage', w.ctx)({
    data: { __fushiDictSandbox: 1, type: 'height', value: 200 },
    origin: 'null',
    source: frame.contentWindow,
  }));
  assert.equal(frame.style.height, '200px');
  assert.equal(frame.hasAttribute('data-vertical'), false);

  // 竖排释义（BUG-6045）：不跟内容高度，给固定阅读高度（视口六成、夹在 240–640）并打标记；
  // 转回横排撤标记、重新跟内容高度。
  const onMessage = vm.runInContext('__dictSandboxOnMessage', w.ctx);
  const send = (data) => onMessage({
    data: { __fushiDictSandbox: 1, type: 'height', ...data }, origin: 'null', source: frame.contentWindow,
  });
  w.ctx.window.innerHeight = 800;
  send({ value: 30, vertical: true });
  assert.equal(frame.hasAttribute('data-vertical'), true);
  assert.equal(frame.style.height, '480px');
  send({ value: 150, vertical: false });
  assert.equal(frame.hasAttribute('data-vertical'), false);
  assert.equal(frame.style.height, '150px');
  // 按视口排版的内容（BUG-6136）：同样给固定阅读高度并打标记。
  send({ value: 139, viewport: true });
  assert.equal(frame.hasAttribute('data-viewport'), true);
  assert.equal(frame.style.height, '480px');
});

// 沙箱段落须自洽（本文件按 SLICE_START ～ SLICE_END 截出来单独执行）：词典翻阅的整条阅读
// 状态下，沙箱文档带呈现标记、frame 回报的宽度与锚点都在段内处理；父页面问锚点只经 frame
// 随 articleReady 交来的 port，不对不透明源的 frame 用 window.postMessage 广播。
test('popup.js（app 内 srcdoc 沙箱）：整条阅读状态下挂载、宽度与锚点回报只在沙箱段内处理', async () => {
  const w = popupWorld({ lockReply: 'fushi-bridge-locked-v1' });
  w.ctx.window.__fushiArticle = { dictionary: 'NLT', vertical: true, scale: 1, emptyLabel: '' };
  w.ctx.window.__fushiArticlePendingAnchor = 'mk1';
  w.mount('<p>語</p><script>draw()</script>');
  await flush();
  const frame = w.wrapper.children[1];
  assert.equal(frame.tag, 'iframe');
  assert.match(frame.srcdoc, /^<!doctype html><html[^>]*data-fushi-article="vertical"/);
  const onMessage = vm.runInContext('__dictSandboxOnMessage', w.ctx);
  const send = (data, ports) => onMessage({
    data: { __fushiDictSandbox: 1, ...data }, origin: 'null', source: frame.contentWindow, ports,
  });
  send({ type: 'width', value: 1700 });
  assert.equal(frame.style.width, '1700px');
  const port = { sent: [], postMessage(d) { this.sent.push(d); } };
  send({ type: 'articleReady' }, [port]);
  eq(port.sent, [{ type: 'fushi-article-anchor', id: 'mk1' }], '经 frame 交来的 port 问锚点');
  eq(w.posted, [], '不对沙箱 frame 用 window.postMessage');
});

test('popup.js（非扩展 / 非 chrome-extension 地址）：仍走原生桥锁定路径', async () => {
  for (const chrome of [undefined, { runtime: { id: 'x', getURL: (p) => `fushi-ext://asset/${p}` } }]) {
    const w = popupWorld({ chrome });
    w.mount('<script>x()</script>');
    await flush();
    assert.ok(w.calls.some((c) => c[0] === '_fushiLockBridge'));
    eq(w.wrapper.children, [{ static: true }], '未锁定 → 只留静态内容');
  }
});
