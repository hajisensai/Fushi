'use strict';
// 审计报告 #1295 的嵌入协议守卫：side-panel.js EMBED 模式下，宿主 pause/resume 的
// 信任根必须是 **SW 核销过的 token**，不再是 URL 参数自证的 origin。
// 行为信号：embedPaused 生效与否直接反映为 300ms 轮询 tick 是否再向 tabs 发消息。
const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const SIDE_PANEL = fs.readFileSync(path.join(__dirname, 'side-panel.js'), 'utf8');
const DICT_MEDIA = fs.readFileSync(path.join(__dirname, 'vendor', 'dict-media.js'), 'utf8');

const flush = async () => { for (let i = 0; i < 12; i++) await new Promise((r) => setImmediate(r)); };

function makeEl() {
  return {
    id: '', textContent: '', innerHTML: '', hidden: false, disabled: false, value: '',
    dataset: {}, style: { setProperty() {}, removeProperty() {} }, children: [],
    classList: { add() {}, remove() {}, toggle() {} },
    addEventListener() {}, removeEventListener() {},
    appendChild(c) { this.children.push(c); return c; },
    removeChild() {}, remove() {},
    setAttribute() {}, getAttribute() { return null; }, removeAttribute() {},
    attachShadow() { const s = makeEl(); this.shadowRoot = s; return s; },
    scrollIntoView() {}, focus() {}, contains() { return false; },
    querySelector() { return null; }, querySelectorAll() { return []; },
  };
}

function permissive() {
  return new Proxy(function () {}, {
    get(_t, key) {
      if (key === 'then' || key === Symbol.toPrimitive) return undefined;
      if (key === 'addListener' || key === 'removeListener') return function () {};
      return permissive();
    },
    apply() { return Promise.resolve({}); },
  });
}

async function loadEmbedPanel(opts) {
  const o = opts || {};
  const tabSends = [];
  const runtimeSends = [];
  const queryCalls = [];
  let verifyCalls = 0;
  let currentLastError; // 真 chrome 在回调期间才置位；这里照搬这个时序
  const intervals = [];
  const winHandlers = {};
  const els = new Map();
  const created = [];
  const chromeMock = new Proxy({}, {
    get(_t, key) {
      if (key === 'runtime') {
        return {
          id: 'test-ext-id',
          get lastError() { return currentLastError; },
          getURL() { return 'chrome-extension://test/x'; },
          onMessage: { addListener() {} },
          sendMessage(message, callback) {
            runtimeSends.push(message);
            if (message && message.type === 'drawerEmbedVerify' && callback) {
              // 真 SW 的应答形状：origin 只有 token 核销通过才有值；tabId 取自
              // sender.tab.id，与 token 成败无关（默认给 42，用例可覆盖成 null）。
              var base = o.verifyResp || { origin: '' };
              var resp = { origin: base.origin || '' };
              resp.tabId = Object.prototype.hasOwnProperty.call(base, 'tabId') ? base.tabId : 42;
              verifyCalls += 1;
              var dead = !!(o.failFirstVerify && verifyCalls === 1); // SW 正好休眠了
              // 真 chrome.runtime.sendMessage 的回调**永远是异步的**：核销到货之前
              // 面板已经跑过一轮 refresh。同步 mock 会把这段窗口抹掉，让「URL 自证的
              // tabId 被首轮用掉」这类真漏洞在测试里看不见（实测：同步 mock 下该用例
              // 对着有漏洞的实现照样绿）。这里必须跨一个宏任务。
              setImmediate(function () {
                currentLastError = dead ? { message: 'The message port closed' } : undefined;
                try { callback(dead ? undefined : resp); } finally { currentLastError = undefined; }
              });
              return;
            }
            if (callback) callback({});
          },
        };
      }
      if (key === 'tabs') {
        return {
          get(_id, cb) { if (cb) cb({ id: 42 }); return Promise.resolve({ id: 42 }); },
          query(_q, cb) {
            queryCalls.push(_q);
            if (cb) cb([{ id: 42 }]);
            return Promise.resolve([{ id: 42 }]);
          },
          onActivated: { addListener() {} },
          onUpdated: { addListener() {} },
          // chrome.tabs.sendMessage(tabId, message, options?, callback?)：侧边栏带 {frameId:0}。
          sendMessage(tabId, msg, opts, cb) {
            if (typeof opts === 'function') cb = opts;
            tabSends.push({ tabId: tabId, msg: msg, opts: typeof opts === 'function' ? undefined : opts });
            if (cb) cb({ ok: true, data: {} });
            return Promise.resolve({ ok: true });
          },
        };
      }
      if (key === 'storage') {
        return {
          local: {
            get(_keys, cb) { if (cb) cb({}); return Promise.resolve({}); },
            set() { return Promise.resolve(); },
          },
          onChanged: { addListener() {} },
        };
      }
      return permissive();
    },
  });
  const windowObj = {
    addEventListener(type, fn) { (winHandlers[type] = winHandlers[type] || []).push(fn); },
    removeEventListener(type, fn) {
      if (winHandlers[type]) winHandlers[type] = winHandlers[type].filter((f) => f !== fn);
    },
    innerWidth: 400, innerHeight: 800,
    matchMedia: () => ({ matches: false }),
  };
  const sandbox = {
    document: {
      getElementById(id) {
        if (!els.has(id)) { const el = makeEl(); el.id = id; els.set(id, el); }
        return els.get(id);
      },
      createElement() { const el = makeEl(); created.push(el); return el; },
      addEventListener() {},
      querySelector() { return null; }, querySelectorAll() { return []; },
      createRange() { return { setStart() {}, setEnd() {}, getBoundingClientRect() { return null; } }; },
      documentElement: makeEl(),
      body: makeEl(),
    },
    location: { search: o.search || '', href: 'chrome-extension://test/side-panel.html' + (o.search || '') },
    window: windowObj,
    chrome: chromeMock,
    setTimeout(fn) { fn(); return 1; },
    clearTimeout() {},
    setInterval(fn) { intervals.push(fn); return intervals.length; },
    clearInterval() {},
    requestAnimationFrame: () => 0,
    performance: { now: () => 1000, timeOrigin: 1700000000000 },
    console: { log() {}, warn() {}, error() {} },
    navigator: { language: 'zh-CN' },
    URL,
  };
  sandbox.window.window = sandbox.window;
  sandbox.window.self = sandbox.window;
  // 真浏览器里 window.top 恒存在：顶层扩展页 top === self，被网页嵌进 iframe 则不等
  // （跨源时是个读不动的 Window 代理，引用比较仍然成立）。
  sandbox.window.top = o.embeddedFrame ? { name: 'hostile-top' } : sandbox.window;
  sandbox.self = sandbox.window;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  vm.runInContext(DICT_MEDIA, sandbox, { filename: 'vendor/dict-media.js' });
  vm.runInContext(SIDE_PANEL, sandbox, { filename: 'side-panel.js' });
  await flush();
  const dispatch = (origin, data) => {
    for (const fn of (winHandlers.message || []).slice()) fn({ origin, data, source: {} });
  };
  const tick = async () => { for (const fn of intervals.slice()) fn(); await flush(); };
  return { tabSends, runtimeSends, queryCalls, dispatch, tick };
}

test('带 token 的嵌入面板开局向 SW 核销，且只带 token 不带自证 origin', async () => {
  const p = await loadEmbedPanel({
    search: '?fushiEmbed=1&fushiTabId=42&fushiEmbedToken=TK1',
    verifyResp: { origin: 'https://m.test' },
  });
  const verify = p.runtimeSends.filter((m) => m && m.type === 'drawerEmbedVerify');
  assert.strictEqual(verify.length, 1);
  assert.strictEqual(verify[0].token, 'TK1');
});

test('核销成功：验证过的宿主 origin 的 pause 生效（轮询熄火）、resume 复活', async () => {
  const p = await loadEmbedPanel({
    search: '?fushiEmbed=1&fushiTabId=42&fushiEmbedToken=TK1',
    verifyResp: { origin: 'https://m.test' },
  });
  p.dispatch('https://m.test', { source: 'fushi-drawer', type: 'pause' });
  const before = p.tabSends.length;
  await p.tick();
  assert.strictEqual(p.tabSends.length, before, 'pause 被采纳后 tick 不许再向 tabs 发消息');
  await p.tick();
  assert.strictEqual(p.tabSends.length, before, '熄火要持续，不是一次性');
  p.dispatch('https://m.test', { source: 'fushi-drawer', type: 'resume' });
  await flush();
  assert.ok(p.tabSends.length > before, 'resume 必须立刻补一次全量刷新');
});

test('核销成功后，别的 origin 冒充宿主一律丢弃', async () => {
  const p = await loadEmbedPanel({
    search: '?fushiEmbed=1&fushiTabId=42&fushiEmbedToken=TK1',
    verifyResp: { origin: 'https://m.test' },
  });
  p.dispatch('https://evil.test', { source: 'fushi-drawer', type: 'pause' });
  const before = p.tabSends.length;
  await p.tick();
  assert.ok(p.tabSends.length > before, 'evil origin 的 pause 被采纳了——双向校验漏了方向');
});

test('核销失败（伪造 token 兑不出 origin）：宿主消息全数丢弃 = fail-closed', async () => {
  const p = await loadEmbedPanel({
    search: '?fushiEmbed=1&fushiTabId=42&fushiEmbedToken=FORGED',
    verifyResp: { origin: '' },
  });
  p.dispatch('https://evil.test', { source: 'fushi-drawer', type: 'pause' });
  const before = p.tabSends.length;
  await p.tick();
  assert.ok(p.tabSends.length > before, 'token 未核销通过时面板绝不可进入暂停态');
});

test('URL 无 token：照样核销（要拿 tabId），但宿主消息通道保持关死', async () => {
  // token 与 tabId 是两个信任根：前者决定「收不收宿主 pause/resume」，后者决定
  // 「驱动哪一页」。签不出 token 的页面（file:// 之类取不到 origin）仍必须能驱动本页，
  // 所以核销请求无条件发；能拿回的只有 tabId，origin 为空 → 哨兵不换 → 通道仍关。
  const p = await loadEmbedPanel({ search: '?fushiEmbed=1' });
  const verify = p.runtimeSends.filter((m) => m && m.type === 'drawerEmbedVerify');
  assert.strictEqual(verify.length, 1);
  assert.strictEqual(verify[0].token, '', '没 token 就送空串，别把请求整个吞掉');
  p.dispatch('https://m.test', { source: 'fushi-drawer', type: 'pause' });
  const before = p.tabSends.length;
  await p.tick();
  assert.ok(p.tabSends.length > before, '无 token 的宿主通道必须整条关死');
});

test('URL 里的 fushiTabId 不作数：只驱动 SW 背书的那一页', async () => {
  // 攻击形状：任意网站嵌 side-panel.html?fushiEmbed=1&fushiTabId=<受害者标签号>。
  // 面板跨源读不到内容，但点击劫持能借用户的手点选轨/跳转——所以目标页也不能自证。
  const p = await loadEmbedPanel({
    search: '?fushiEmbed=1&fushiTabId=999&fushiEmbedToken=TK1',
    verifyResp: { origin: 'https://m.test', tabId: 42 },
  });
  await p.tick();
  assert.ok(p.tabSends.length > 0, '背书到货后应当正常驱动');
  for (const s of p.tabSends) {
    assert.strictEqual(s.tabId, 42, 'URL 自证的 999 被采信了——tabId 必须只认 SW 背书');
  }
});

test('SW 背书不出 tabId：一条消息都不许发（fail-closed）', async () => {
  const p = await loadEmbedPanel({
    search: '?fushiEmbed=1&fushiTabId=999&fushiEmbedToken=TK1',
    verifyResp: { origin: 'https://m.test', tabId: null },
  });
  await p.tick();
  await p.tick();
  assert.strictEqual(p.tabSends.length, 0, '拿不到背书就不许回落去猜标签页');
});

test('开局核销撞上 SW 休眠（lastError）：下一次轮询补请求并自愈', async () => {
  // tabId 现在是驱动本页的唯一来源（URL 自证的路已拆），所以「问 SW」这一步不能是
  // 开局一发定生死 —— service worker 本就会被浏览器随时休眠/重启。一次哑火之后，
  // 抽屉必须能自己爬起来，而不是永久停在「找不到当前标签页」。
  const p = await loadEmbedPanel({
    search: '?fushiEmbed=1&fushiEmbedToken=TK1',
    verifyResp: { origin: 'https://m.test', tabId: 42 },
    failFirstVerify: true,
  });
  assert.strictEqual(p.tabSends.length, 0, '核销哑火期间不许凭空驱动任何标签页');
  await p.tick();
  assert.ok(p.tabSends.length > 0, 'SW 一次哑火就让抽屉永久停摆 = 用参数换来了更脆的东西');
  for (const s of p.tabSends) {
    assert.strictEqual(s.tabId, 42, '自愈后仍然只认背书的那一页');
  }
});

// ---------------------------------------------------------------------------
// BUG-2426：「是不是被嵌入」不能由 URL 参数自证
// ---------------------------------------------------------------------------
// 上面每一条守的都是「已经进了 EMBED 分支之后不许自证身份」。但进不进那个分支，
// 旧实现只看 `?fushiEmbed=1` —— 那也是嵌入方说了算的。恶意站点把参数一省，
// EMBED 就是 false，queryActiveTab() 落回 chrome.tabs.query({active,currentWindow})，
// 上面所有加固一并作废：面板拿到的是用户此刻真正在看的标签页。

test('BUG-2426 被嵌入但 URL 不带 fushiEmbed：仍须走嵌入分支，绝不回落 tabs.query', async () => {
  const p = await loadEmbedPanel({
    search: '', // 攻击者当然不会替你加这个参数
    embeddedFrame: true,
    verifyResp: { origin: '', tabId: null }, // SW 不给背书
  });
  const verify = p.runtimeSends.filter((m) => m && m.type === 'drawerEmbedVerify');
  assert.strictEqual(verify.length, 1, '帧嵌套是浏览器事实，必须据此进入嵌入分支');
  await p.tick();
  await p.tick();
  assert.strictEqual(
    p.queryCalls.length, 0,
    'chrome.tabs.query 被调用了：省掉 URL 参数就能把用户当前标签页交出去',
  );
  assert.strictEqual(p.tabSends.length, 0, '没背书就不许驱动任何标签页');
});

test('BUG-2426 顶层扩展页（top === self）不受影响：照常按当前标签工作', async () => {
  // 负向对照：判据收紧不得误伤 chrome.sidePanel 打开的正常顶层面板。
  const p = await loadEmbedPanel({ search: '', embeddedFrame: false });
  const verify = p.runtimeSends.filter((m) => m && m.type === 'drawerEmbedVerify');
  assert.strictEqual(verify.length, 0, '顶层页不该去核销嵌入凭证');
  await p.tick();
  assert.ok(p.queryCalls.length > 0, '顶层面板本来就该用 tabs.query 找当前标签页');
});
