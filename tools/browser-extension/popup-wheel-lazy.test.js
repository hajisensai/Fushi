const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// BUG-1078 回归守卫：扩展 content script 曾在**所有网页**常驻一个非 passive 的
// document wheel 监听（popup.js 顶层 addEventListener('wheel', …, {passive:false})）。
// 非 passive wheel 监听一旦存在，浏览器就放弃合成器快速滚动路径，宿主页每次滚轮都要
// 同步等主线程跑完监听（含祖先 getComputedStyle/scrollHeight 布局读取）——用户感知为
// 装了扩展后网页滚动变卡。根因修复：
//   - popup.js 在扩展上下文（chrome.runtime.id 存在）不再挂 document，改为把监听暴露成
//     window.__fushiPopupWheelListener；
//   - content.js 在弹窗 shadow host 创建时（fushiEnsureContainer）把它挂到 host 上
//     （非 passive 只影响弹窗内滚轮），fushiRemoveContainer 销毁时卸载；
//   - 弹窗不在场 ⇒ 宿主页上没有任何 wheel 监听，原生滚动零开销。
// 本测试在受控 vm 里按 manifest 顺序真加载 vendor/popup.js + content.js，驱动真实的
// fushiEnsureContainer / fushiRemoveContainer，断言上述生命周期与弹窗内滚动行为。

const POPUP = path.join(__dirname, 'vendor', 'popup.js');
const CONTENT = path.join(__dirname, 'content.js');
const ADAPTERS = path.join(__dirname, 'subtitle-adapters.js');

// BUG-1718：真实运行时（manifest content_scripts / side-panel.html）里 vendor/dict-media.js
// 恒在 content.js / side-panel.js 之前加载，后者依赖它导出的 applyFushiPopupCss 与
// installDictMediaPlaceholderResolver。测试沙箱必须照同样顺序装，否则跑的是一个真实
// 世界里不存在的、缺半个脚本集的环境。
const FUSHI_DICT_MEDIA = require('node:path').join(__dirname, 'vendor', 'dict-media.js');
function loadFushiDictMedia(ctx) {
  require('node:vm').runInContext(
    require('node:fs').readFileSync(FUSHI_DICT_MEDIA, 'utf8'), ctx,
    { filename: 'vendor/dict-media.js' });
}


function fakeEl(tag) {
  const listeners = Object.create(null);
  const el = {
    tagName: String(tag || 'div').toUpperCase(),
    nodeType: 1,
    style: {},
    dataset: {},
    children: [],
    parentNode: null,
    parentElement: null,
    classList: { add() {}, remove() {}, contains() { return false; } },
    listeners,
    scrollByCalls: [],
    scrollTop: 0,
    addEventListener(type, fn, options) {
      (listeners[type] = listeners[type] || []).push({ fn, options });
    },
    removeEventListener(type, fn) {
      const l = listeners[type];
      if (!l) return;
      const i = l.findIndex((r) => r.fn === fn);
      if (i >= 0) l.splice(i, 1);
    },
    appendChild(c) { c.parentNode = el; el.children.push(c); return c; },
    setAttribute() {},
    getAttribute() { return null; },
    querySelector() { return null; },
    querySelectorAll() { return []; },
    remove() { el.parentNode = null; },
    getBoundingClientRect() { return { left: 0, top: 0, width: 100, height: 100 }; },
    scrollBy(arg) {
      el.scrollByCalls.push(arg);
      el.scrollTop += (arg && typeof arg.top === 'number') ? arg.top : 0;
    },
    attachShadow() {
      const shadow = fakeEl('#shadow-root');
      shadow.host = el;
      el.shadowRoot = shadow;
      shadow.getSelection =
          () => ({ toString() { return ''; }, removeAllRanges() {} });
      return shadow;
    },
  };
  return el;
}

// 加载真 popup.js + 真 content.js（manifest 里 popup.js 先于 content.js），返回可
// 驱动的世界：document wheel 注册记录、window 桩、content.js 的容器函数等。
function loadWorld() {
  const docWheelRegs = [];
  const body = fakeEl('body');
  const documentObj = {
    documentElement: { style: {}, dataset: {}, setAttribute() {} },
    body,
    fullscreenElement: null,
    addEventListener(type, handler, options) {
      if (type === 'wheel') docWheelRegs.push({ handler, options });
    },
    createElement(tag) { return fakeEl(tag); },
    createTextNode(t) { return { nodeType: 3, textContent: String(t) }; },
    getElementById() { return null; },
    querySelector() { return null; },
    querySelectorAll() { return []; },
  };
  const windowScrollBy = [];
  const frames = [];
  const flushFrames = () => {
    for (let guard = 0; frames.length; guard++) {
      if (guard > 1000) throw new Error('rAF never settles');
      frames.splice(0, frames.length).forEach((cb) => cb());
    }
  };
  const windowObj = {
    innerWidth: 1200,
    innerHeight: 800,
    addEventListener() {},
    scrollBy(arg) { windowScrollBy.push(arg); },
    getSelection() { return { toString() { return ''; }, removeAllRanges() {} }; },
    getComputedStyle() { return { overflowY: 'visible', fontSize: '15px' }; },
  };
  windowObj.window = windowObj;

  const sandbox = {
    console: { log() {}, warn() {}, error() {} },
    URL,
    Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 },
    location: {
      hostname: 'example.com',
      href: 'https://example.com/page',
      pathname: '/page',
    },
    performance: { now() { return 1000; } },
    setTimeout() { return 0; },
    clearTimeout() {},
    // BUG-2834: 粗滚轮一格走 rAF 缓动——帧回调排队，flushFrames() 跑到空。
    requestAnimationFrame(cb) { frames.push(cb); return frames.length; },
    cancelAnimationFrame() {},
    DOMParser: class {
      parseFromString() { return { body: {}, querySelectorAll() { return []; } }; }
    },
    Image: class { addEventListener() {} set src(_v) {} },
    document: documentObj,
    window: windowObj,
    getComputedStyle() { return { overflowY: 'visible', fontSize: '15px' }; },
    chrome: {
      runtime: {
        id: 'test-ext-id',
        lastError: null,
        getURL: (p) => 'chrome-extension://test-ext-id/' + p,
        onMessage: { addListener() {} },
        sendMessage(_msg, cb) { if (cb) cb({}); },
      },
      storage: {
        local: { get: async () => ({}), set: async () => {} },
        onChanged: { addListener() {} },
      },
    },
  };
  sandbox.globalThis = sandbox;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(POPUP, 'utf8'), sandbox,
      { filename: 'popup.js' });
  loadFushiDictMedia(sandbox);
  // manifest 里 popup-size.js 排在 content.js 之前（同隔离世界的顶层函数），
  // content.js 的 fushiApplyTheme 直接调它的 fushiResolvePopupBox。
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'popup-size.js'), 'utf8'), sandbox,
    { filename: 'popup-size.js' });
  // manifest 顺序：subtitle-adapters.js 先于 content.js / subtitle-panel.js 加载，两者都靠它
  // 提供的顶层纯函数（parseWebVtt / findCueIndexAt / pickPrimaryCueTrack…）。沙箱漏装它就与
  // 真实运行环境不符，真代码没问题也会假红。
  vm.runInContext(fs.readFileSync(ADAPTERS, 'utf8'), sandbox, { filename: 'subtitle-adapters.js' });
  vm.runInContext(fs.readFileSync(CONTENT, 'utf8'), sandbox,
      { filename: 'content.js' });
  return { sandbox, documentObj, windowObj, docWheelRegs, windowScrollBy, flushFrames };
}

function wheelListenersOf(el) {
  return (el.listeners && el.listeners.wheel) || [];
}

test('扩展上下文加载后 document 上没有任何 wheel 监听，监听以全局暴露待懒装', () => {
  const { docWheelRegs, windowObj } = loadWorld();
  assert.strictEqual(docWheelRegs.length, 0,
      '扩展 content script 不得在 document 上常驻 wheel 监听（BUG-1078 根因）');
  assert.strictEqual(typeof windowObj.__fushiPopupWheelListener, 'function',
      'popup.js 必须暴露 window.__fushiPopupWheelListener 供 content.js 懒装');
});

test('fushiEnsureContainer 把非 passive wheel 监听挂到 shadow host，且复用不重复挂', () => {
  const { sandbox, windowObj } = loadWorld();
  sandbox.fushiEnsureContainer();
  const host = windowObj.__fushiRoot && windowObj.__fushiRoot.host;
  assert.ok(host, 'fushiEnsureContainer 必须建出 shadow host');
  const regs = wheelListenersOf(host);
  assert.strictEqual(regs.length, 1, 'host 上必须恰好挂一个 wheel 监听');
  assert.strictEqual(regs[0].fn, windowObj.__fushiPopupWheelListener,
      '挂的必须是 popup.js 暴露的同一个监听');
  assert.ok(regs[0].options && regs[0].options.passive === false,
      '弹窗滚轮监听必须 {passive:false}（它要 preventDefault 接管弹窗滚动）');
  // 弹窗打开期间再次 ensure（host 复用路径）不得重复挂监听。
  sandbox.fushiEnsureContainer();
  assert.strictEqual(wheelListenersOf(host).length, 1,
      'host 复用路径不得重复挂 wheel 监听');
});

test('弹窗内滚轮行为不变：preventDefault + 滚 shadow host，不碰 window', () => {
  const { sandbox, windowObj, windowScrollBy, flushFrames } = loadWorld();
  sandbox.fushiEnsureContainer();
  const host = windowObj.__fushiRoot.host;
  const inner = { nodeType: 1, parentElement: null };
  let prevented = false;
  const evt = {
    ctrlKey: false,
    deltaY: 100,
    deltaX: 0,
    deltaMode: 0,
    target: inner,
    composedPath() { return [inner, host]; },
    preventDefault() { prevented = true; },
    stopPropagation() {},
  };
  for (const r of wheelListenersOf(host)) r.fn(evt);
  assert.strictEqual(prevented, true, '弹窗内滚轮必须 preventDefault（接管滚动）');
  flushFrames(); // 粗滚轮一格分帧缓动到位（BUG-2834）
  assert.ok(host.scrollByCalls.length >= 1, '弹窗内滚轮必须滚 shadow host');
  const step = host.scrollTop;
  assert.ok(step > 0 && step <= 120,
      '滚动步长必须是缩放/钳制后的值，got ' + step);
  assert.strictEqual(windowScrollBy.length, 0, '弹窗内滚轮不得滚宿主页 window');
});

test('弹窗内不接管的滚轮（Ctrl / 横滚）也不冒泡到宿主页（反馈 UIF7NkYCjL）', () => {
  // b 站播放器在祖先上监听 wheel 调音量：弹窗早退放行原生滚动时，事件不能继续冒到站点。
  const { sandbox, windowObj } = loadWorld();
  sandbox.fushiEnsureContainer();
  const host = windowObj.__fushiRoot.host;
  const inner = { nodeType: 1, parentElement: null };
  for (const extra of [{ ctrlKey: true, deltaX: 0 }, { ctrlKey: false, deltaX: 400 }]) {
    let prevented = false;
    let stopped = false;
    const evt = {
      deltaY: 100,
      deltaMode: 0,
      ...extra,
      target: inner,
      composedPath() { return [inner, host]; },
      preventDefault() { prevented = true; },
      stopPropagation() { stopped = true; },
    };
    for (const r of wheelListenersOf(host)) r.fn(evt);
    assert.strictEqual(stopped, true, '弹窗内滚轮必须截住向宿主页的冒泡');
    assert.strictEqual(prevented, false, '不接管的滚轮不得 preventDefault（原生滚动照常）');
  }
});

test('fushiRemoveContainer 随弹窗卸载 wheel 监听', () => {
  const { sandbox, windowObj } = loadWorld();
  sandbox.fushiEnsureContainer();
  const host = windowObj.__fushiRoot.host;
  assert.strictEqual(wheelListenersOf(host).length, 1);
  sandbox.fushiRemoveContainer();
  assert.strictEqual(wheelListenersOf(host).length, 0,
      '关弹窗必须卸载 host 上的 wheel 监听（弹窗不在场 ⇒ 页面零 wheel 监听）');
  assert.strictEqual(windowObj.__fushiRoot, null,
      '关弹窗必须清 __fushiRoot');
});
