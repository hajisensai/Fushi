// 「侧边栏的查词弹窗跨不出侧边栏」行为守卫。
//
// 用户报：在 Side Panel 的字幕列表里点词，弹窗被那 ~400px 宽的面板夹住，只能挤成一条。
// 根因不是落点逻辑：Chrome 的 side panel 是浏览器自己的一份 web contents，面板内的 DOM
// 不管怎么定位都画不出面板边界——没有 CSS/JS 能突破。唯一的真路径是把词交回宿主页，用
// 页面弹窗（Shadow host）渲染，于是查词请求、暂停/恢复、嵌套查词、发音、查重、制卡全部
// 沿用页面既有链路。本文件守住这条链路的两端：
//   [content.js]  fushiShowLookupFromSidePanel：发查词 + 弹窗贴右缘、纵向跟随侧栏里被点的
//                 那一行；不拿宿主页上一轮的选区当锚点、不把上一处词重新点亮；关窗时定向回
//                 fushiSidePanelLookupGone（页面自己的 Shift 查词关窗不发）；关窗的那一击与
//                 Esc 都不再漏给站点（Netflix 点画面=播放/暂停切换）。
//   [side-panel.js] 默认把词交给宿主页且**不**在面板内渲染；宿主页不可达时回落面板内渲染
//                 （绝不能变成查不了词）；设置关掉时仍走面板内；Esc 关掉页面上那份；点文字
//                 =查词、点行内空白（取不到词）=让这一击冒泡成「跳转到这句」。
const { test } = require('node:test');
const assert = require('node:assert');
const FUSHI_T = require('./scripts/i18n-fixture.js').makeFushiT(); // 文案走 i18n：壳里装 zh-CN 字典
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const CONTENT = fs.readFileSync(path.join(__dirname, 'content.js'), 'utf8');
const SIDE_PANEL = fs.readFileSync(path.join(__dirname, 'side-panel.js'), 'utf8');
// BUG-1718：真实运行时里 vendor/dict-media.js 恒在 content.js / side-panel.js 之前加载。
const DICT_MEDIA = fs.readFileSync(path.join(__dirname, 'vendor', 'dict-media.js'), 'utf8');
// manifest / side-panel.html 里 auto-read.js 与两侧脚本同世界加载（查词后自动朗读）。
const AUTO_READ = fs.readFileSync(path.join(__dirname, 'auto-read.js'), 'utf8');
// auto-read.js 的请求由 vendor/popup.js 的 wordAudioRequestOf 构造（BUG-5946，运行时 popup.js
// 先于 auto-read.js 加载）。本沙箱不加载整份 popup.js（见下方 renderPopup 缺席的用例），只切出
// 这一个函数。
const WORD_AUDIO_REQUEST_OF = (() => {
  const popup = fs.readFileSync(path.join(__dirname, 'vendor', 'popup.js'), 'utf8');
  const start = popup.indexOf('function wordAudioRequestOf(');
  const end = popup.indexOf('\n}\n', start);
  return popup.slice(start, end + 2) + '\nwindow.fushiWordAudioRequestOf = wordAudioRequestOf;\n';
})();
// side-panel.html 里 popup-size.js 排在最前（side-panel.js 的 applyLookupBox 直接调它）。
const POPUP_SIZE = fs.readFileSync(path.join(__dirname, 'popup-size.js'), 'utf8');

const flush = async () => { for (let i = 0; i < 8; i++) await new Promise((r) => setImmediate(r)); };

function makeEl(tag) {
  const el = {
    tagName: (tag || 'div').toUpperCase(),
    _id: '',
    _rect: null,
    className: '',
    innerHTML: '',
    textContent: '',
    isConnected: true,
    hidden: false,
    value: '',
    dataset: {},
    children: [],
    contentWindow: { postMessage() {} },
    parentNode: null,
    handlers: Object.create(null),
    style: { cssText: '', setProperty() {}, removeProperty() {}, getPropertyValue: () => '' },
    classList: { add() {}, remove() {}, toggle() {} },
    setAttribute(k, v) { if (k === 'id') el._id = v; if (k === 'class') el.className = v; },
    getAttribute() { return null; },
    removeAttribute() {},
    addEventListener(type, fn) { (el.handlers[type] = el.handlers[type] || []).push(fn); },
    removeEventListener() {},
    attachShadow() {
      const shadow = makeEl('shadow-root');
      el.shadowRoot = shadow;
      return shadow;
    },
    appendChild(child) { child.parentNode = el; el.children.push(child); return child; },
    insertBefore(child) { child.parentNode = el; el.children.push(child); return child; },
    removeChild(child) {
      const i = el.children.indexOf(child);
      if (i >= 0) el.children.splice(i, 1);
      child.parentNode = null;
      return child;
    },
    remove() { if (el.parentNode) el.parentNode.removeChild(el); },
    contains(x) {
      if (x === el) return true;
      return el.children.some((c) => c.contains && c.contains(x));
    },
    normalize() {},
    scrollIntoView() {}, focus() {},
    querySelector() { return null; }, querySelectorAll() { return []; },
    getBoundingClientRect() {
      return el._rect || { x: 0, y: 0, left: 0, top: 0, right: 0, bottom: 0, width: 0, height: 0 };
    },
  };
  Object.defineProperty(el, 'id', { get: () => el._id, set: (v) => { el._id = v; } });
  return el;
}

function findByClassName(el, cls) {
  if (!el) return null;
  if ((el.className || '').split(/\s+/).includes(cls)) return el;
  for (const c of el.children) {
    const hit = findByClassName(c, cls);
    if (hit) return hit;
  }
  return null;
}

function findById(el, id) {
  if (el._id === id) return el;
  for (const c of el.children) {
    const hit = findById(c, id);
    if (hit) return hit;
  }
  return null;
}

// ───────────────────────── content.js（宿主页一侧） ─────────────────────────

function loadContent(lookupExtras, respondOverride) {
  const docListeners = Object.create(null);
  const bridgeCalls = [];
  const sent = [];
  const rafs = [];
  const body = makeEl('body');
  const html = makeEl('html');
  const played = [];
  // 宿主页上一轮 Shift 查词留下的选区：侧栏路径必须先清掉它，否则会拿旧词的 rects 当锚点、
  // 并把页面上那处词重新点亮（用户点的是侧栏里的另一个词）。
  const staleTextNode = { textContent: '前回の言葉', nodeType: 3 };
  const selection = {
    selection: { ranges: [{ node: staleTextNode, start: 0, end: 2 }], text: '前回' },
    cleared: 0,
    getCharacterAtPoint: () => ({ node: staleTextNode, offset: 0 }),
    selectFromPosition: () => '前回',
    getSelectionRect: () => ({ x: 100, y: 120, width: 40, height: 18 }),
    highlightSelection() { return { x: 100, y: 120, width: 40, height: 18 }; },
    clearSelection() { selection.cleared += 1; selection.selection.ranges = []; },
  };
  const sandbox = {
    console: { log() {}, warn() {}, error() {} },
    setTimeout: () => 0,
    clearTimeout() {},
    requestAnimationFrame: (fn) => { rafs.push(fn); return rafs.length; },
    getComputedStyle: () => ({ getPropertyValue: () => '' }),
    URL,
    Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 },
    performance: { now() { return 1000; }, timeOrigin: 1700000000000 },
    location: { hostname: 'example.com', href: 'https://example.com/page', pathname: '/page' },
  };
  sandbox.document = {
    documentElement: html,
    body,
    fullscreenElement: null,
    addEventListener: (t, fn, opts) => {
      (docListeners[t] = docListeners[t] || []).push(fn);
      if (opts === true || (opts && opts.capture)) {
        (docListeners['capture:' + t] = docListeners['capture:' + t] || []).push(fn);
      }
    },
    removeEventListener: (t, fn) => {
      for (const bucket of [docListeners[t], docListeners['capture:' + t]]) {
        if (!bucket) continue;
        const i = bucket.indexOf(fn);
        if (i >= 0) bucket.splice(i, 1);
      }
    },
    getElementById: () => null,
    querySelector: () => null,
    querySelectorAll: () => [],
    createElement: (tag) => makeEl(tag),
    createRange: () => ({
      setStart() {}, setEnd() {},
      getClientRects: () => [{ left: 100, top: 120, right: 140, bottom: 138, width: 40, height: 18 }],
      getBoundingClientRect: () => ({ x: 100, y: 120, left: 100, top: 120, right: 140, bottom: 138, width: 40, height: 18 }),
      extractContents: () => makeEl('span'),
      insertNode() {},
    }),
    createTreeWalker: () => ({ nextNode: () => null }),
  };
  sandbox.chrome = {
    runtime: {
      id: 'test-ext-id',
      getURL: (rel) => 'chrome-extension://test-ext-id/' + rel,
      lastError: null,
      onMessage: { addListener() {} },
      sendMessage: (msg, cb) => {
        sent.push(msg);
        if (!cb) return;
        // respondOverride 让用例造**失败**响应（查词服务没开 / 缺 popupJson）——
        // 默认恒回合法响应意味着 fushiSendLookup 的四个失败出口一行都跑不到。
        if (typeof respondOverride === 'function') { cb(respondOverride(msg)); return; }
        cb({ ok: true, data: Object.assign({
          popupJson: '[{"expression":"世界","reading":"せかい"}]',
          result: { bestLength: 2 },
          audioSources: [],
        }, lookupExtras) });
      },
    },
    storage: { local: { get: async () => ({}), set: async () => {} }, onChanged: { addListener() {} } },
  };
  sandbox.window = {
    fushiT: FUSHI_T,
    addEventListener() {},
    innerWidth: 1200,
    innerHeight: 800,
    matchMedia: () => ({ matches: false }),
    fushiSelection: selection,
    flutter_inappwebview: {
      callHandler(name, args) {
        bridgeCalls.push({ name: name, args: args });
        // resolveWordAudio 走的是点 ♪ 的同一条桥；这里直接给一个可播的 URL。
        return Promise.resolve(name === 'resolveWordAudio' ? 'https://audio/1' : null);
      },
    },
    __fushiPlayWordAudioUrl(url) { played.push(url); return Promise.resolve(true); },
  };
  sandbox.window.window = sandbox.window;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  vm.runInContext(DICT_MEDIA, sandbox, { filename: 'vendor/dict-media.js' });
  vm.runInContext(WORD_AUDIO_REQUEST_OF, sandbox, { filename: 'popup.js#wordAudioRequestOf' });
  vm.runInContext(AUTO_READ, sandbox, { filename: 'auto-read.js' });
  vm.runInContext(POPUP_SIZE, sandbox, { filename: 'popup-size.js' });
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'popup-bridge.generated.js'), 'utf8'), sandbox);
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'nested-popup-host.js'), 'utf8'), sandbox);
  vm.runInContext(CONTENT, sandbox, { filename: 'content.js' });
  return {
    sandbox, docListeners, sent, body, selection, rafs, bridgeCalls, played,
    // 量出真实尺寸后跑落点（rAF 里的 place）。
    runPlacement(width, height) {
      const host = findById(body, 'fushi-popup-host');
      assert.ok(host, '未建出页面弹窗宿主 #fushi-popup-host');
      host._rect = {
        x: 0, y: 0, left: 0, top: 0, right: width, bottom: height, width, height,
      };
      for (const fn of rafs.splice(0)) fn();
      return host;
    },
  };
}

test('侧栏查词交给宿主页：发出查词请求并建出页面弹窗（不是面板内那份窄弹窗）', () => {
  const h = loadContent();
  const ok = h.sandbox.window.fushiShowLookupFromSidePanel('世界', { startMs: 1000, endMs: 2000, text: '世界です' });
  assert.strictEqual(ok, true, '侧栏入口必须回 true，否则侧栏会以为宿主页不可达而回落面板内');
  const lookups = h.sent.filter((m) => m && m.type === 'lookup');
  assert.strictEqual(lookups.length, 1, '必须真的发出 lookup 请求');
  assert.strictEqual(lookups[0].term, '世界', '发出的词必须是侧栏点的那个');
  assert.ok(findById(h.body, 'fushi-popup-host'), '必须在宿主页上建出页面弹窗');
});

test('页面弹窗建立时绑定 ShadowRoot 交互，点击不泄漏给站点播放器', () => {
  const h = loadContent();
  const bound = [];
  h.sandbox.window.__fushiBindPopupInteractions = (root) => bound.push(root);
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', null);
  const host = findById(h.body, 'fushi-popup-host');
  assert.deepStrictEqual(bound, [host.shadowRoot]);
  for (const type of ['mousedown', 'mouseup', 'click', 'dblclick', 'mousemove',
    'pointerdown', 'pointerup', 'touchstart', 'touchend']) {
    const event = { stopped: false, stopPropagation() { this.stopped = true; } };
    for (const handler of host.handlers[type] || []) handler(event);
    assert.strictEqual(event.stopped, true, type + ' 不应触发站点播放/关闭');
  }
  assert.strictEqual(findById(h.body, 'fushi-popup-host'), host);
});

test('正文 textSelected 经真实桥打开子层，保留父层字幕来源与弹窗几何', async () => {
  const h = loadContent();
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', { startMs: 1000, endMs: 2000, text: '世界です' });
  const host = h.runPlacement(400, 300);
  const left = host.style.left, top = host.style.top;
  const root = h.sandbox.window.__fushiRoot;
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'bridge-shim.js'), 'utf8'), h.sandbox);
  // 真实 selection.js 先把选区存进 fushiSelection.selection 再发 textSelected：这次选的是弹窗
  // ShadowRoot 里释义正文的字。
  h.selection.selection = { startNode: { nodeType: 3, textContent: '計画', parentNode: root }, ranges: [], text: '計画' };
  await h.sandbox.window.flutter_inappwebview.callHandler('textSelected', '計画', { x: 20, y: 20 });
  assert.strictEqual(h.sent.filter((m) => m.type === 'lookup').at(-1).term, '計画');
  assert.strictEqual(findById(h.body, 'fushi-popup-host'), host);
  assert.strictEqual(h.sandbox.window.__fushiRoot, root);
  assert.strictEqual(h.body.children.filter(node => node.className === 'fushi-nested-layer' && (node.children || []).some(k => k.tagName === 'IFRAME')).length, 1);
  assert.strictEqual(host.style.left, left);
  assert.strictEqual(host.style.top, top);
  assert.strictEqual(vm.runInContext('fushiPendingCueWindow.text', h.sandbox), '世界です');
  assert.strictEqual(h.sent.some((m) => m.type === 'fushiSidePanelLookupGone'), false);
});

test('页面正文上的选词（Shift 悬停扫描 / 悬浮字幕自动查词）发出的 textSelected 不开子层', async () => {
  // 扩展里页面与弹窗共用同一个 window.fushiSelection：页面扫描调 selectFromPosition 同样会发
  // textSelected。根弹窗在场时若照开子层，按住 Shift 在同一个词上挪几像素就叠出一层同词子层，
  // 悬停离开判定被「子层在场」永远否决，视频一直停着。
  const h = loadContent();
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', null);
  h.runPlacement(400, 300);
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'bridge-shim.js'), 'utf8'), h.sandbox);
  const lookupsBefore = h.sent.filter((m) => m.type === 'lookup').length;
  const pageParagraph = { tagName: 'P', parentNode: h.body };
  h.selection.selection = { startNode: { nodeType: 3, textContent: '世界です', parentNode: pageParagraph }, ranges: [], text: '世界' };
  await h.sandbox.window.flutter_inappwebview.callHandler('textSelected', '世界', { x: 20, y: 20 });
  assert.strictEqual(h.sent.filter((m) => m.type === 'lookup').length, lookupsBefore,
    '页面选词不是弹窗内选词：不得为子层再发一笔查词请求');
  assert.strictEqual(h.body.children.filter(node => node.className === 'fushi-nested-layer' && (node.children || []).some(k => k.tagName === 'IFRAME')).length, 0,
    '页面选词不得叠出子层');
});

test('没带位置信息时弹窗贴视口右上（紧邻侧栏那侧，不压底部字幕）', () => {
  const h = loadContent();
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', null);
  const host = h.runPlacement(400, 300);
  // 锚点是视口右缘的零宽矩形：左缘溢出后夹回 vw - pw - 8 = 1200 - 400 - 8。
  assert.strictEqual(host.style.left, '792px', '弹窗未贴视口右缘（应紧邻侧栏那侧）');
  assert.strictEqual(host.style.top, '12px', '无位置信息时应落在顶部（落到底部会压住字幕）');
});

test('侧栏查词不拿宿主页上一轮选区当锚点，也不把上一处词重新点亮', () => {
  const h = loadContent();
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', null);
  assert.ok(h.selection.cleared >= 1, '未清掉宿主页残留选区（会拿旧词 rects 当锚点）');
  assert.strictEqual(findById(h.body, 'fushi-highlight-overlay'), null,
    '把宿主页上一处词重新点亮了——用户点的是侧栏里的词，宿主页上没有对应位置');
  const host = h.runPlacement(400, 300);
  assert.strictEqual(host.style.left, '792px', '落点被旧选区的 rects 带偏（应用侧栏专用锚点）');
});

test('页面弹窗关闭时回 fushiSidePanelLookupGone；页面自身 Shift 查词关窗不发这条', () => {
  const h = loadContent();
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', null);
  h.sent.length = 0;
  assert.strictEqual(h.sandbox.window.fushiCloseLookupFromSidePanel(), true, '侧栏 Esc 必须能关掉页面弹窗');
  assert.ok(h.sent.some((m) => m && m.type === 'fushiSidePanelLookupGone'),
    '关窗未回执 → 侧栏的扫词去重键不复位，鼠标停在同一个字上永远重查不了');

  // 定向性：页面自己的 Shift 悬停查词关窗，不该给侧栏发这条（侧栏那份弹窗与它无关）。
  const p = loadContent();
  for (const fn of (p.docListeners.mousemove || [])) fn({ shiftKey: true, clientX: 300, clientY: 400 });
  assert.ok(findById(p.body, 'fushi-popup-host'), '前置：Shift 悬停应建出页面弹窗');
  p.sent.length = 0;
  const outside = makeEl('div');
  for (const fn of (p.docListeners.mousedown || [])) fn({ target: outside });
  assert.ok(!p.sent.some((m) => m && m.type === 'fushiSidePanelLookupGone'),
    '页面自身查词关窗也发了侧栏回执（会误清侧栏状态）');
});

test('弹窗纵向跟随侧栏里被点的那一行（固定糊在右上角会压住画面里的文字）', () => {
  const top = loadContent();
  top.sandbox.window.fushiShowLookupFromSidePanel('世界', null, 0.05);
  const topHost = top.runPlacement(400, 300);

  const middle = loadContent();
  middle.sandbox.window.fushiShowLookupFromSidePanel('世界', null, 0.6);
  const midHost = middle.runPlacement(400, 300);

  assert.strictEqual(topHost.style.left, '792px', '横向仍应贴右缘（紧邻侧栏）');
  assert.strictEqual(midHost.style.left, '792px', '横向仍应贴右缘（紧邻侧栏）');
  // 视口高 800：点列表上方 → 锚点 y=40，弹窗落其下方 44px；点靠下 → 锚点 y=480，落 484px。
  assert.strictEqual(topHost.style.top, '44px', '点列表上方时弹窗应落在上方');
  assert.strictEqual(midHost.style.top, '484px', '点列表靠下时弹窗应跟着下移');
});

test('点扩展自绘的在页字幕覆盖层：关旧弹窗，但那一击不得被吞（否则每个词要点两次）', () => {
  const h = loadContent();
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', null, 0.2);
  assert.ok(findById(h.body, 'fushi-popup-host'), '前置：页面弹窗应在场');

  // 扩展自绘的在页字幕覆盖层。它的 click 走 subtitle-panel.js 的 fushiLookupAtPoint；
  // document capture 阶段的 stopImmediatePropagation 会连它自己的 target-phase 监听
  // 一起掐掉。
  const onOverlay = makeEl('span');
  onOverlay.closest = (sel) => (sel === '#fushi-subtitle-overlay' ? makeEl('div') : null);

  const before = (h.docListeners['capture:click'] || []).length;
  for (const fn of (h.docListeners['capture:mousedown'] || [])) fn({ target: onOverlay });
  assert.strictEqual(findById(h.body, 'fushi-popup-host'), null,
    '点覆盖层仍应关掉旧弹窗（新词要让位）');
  assert.strictEqual((h.docListeners['capture:click'] || []).length, before,
    '不得为自家在页 UI 装吞击监听——那一击是用来查下一个词的');
});

test('查词失败（服务没开）也要给侧栏发关窗回执，否则同一个词再也点不动', () => {
  const h = loadContent(null, () => ({ ok: false }));
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', null, 0.2);

  assert.strictEqual(findById(h.body, 'fushi-popup-host'), null,
    '前置：查词失败时页面弹窗不该建出来');
  assert.ok(
    h.sent.some((m) => m && m.type === 'fushiSidePanelLookupGone'),
    '失败出口必须发关窗回执：不发的话侧栏 pageLookupOpen 停在 true，'
    + '扫词去重闸会把同一个词的再次点击一并吞掉，用户零反馈',
  );
});

test('关掉弹窗的那一击不再传给站点（Netflix 点画面=播放/暂停切换）', () => {
  const h = loadContent();
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', null, 0.2);
  assert.ok(findById(h.body, 'fushi-popup-host'), '前置：页面弹窗应在场');

  const outside = makeEl('div');
  for (const fn of (h.docListeners['capture:mousedown'] || [])) fn({ target: outside });
  assert.strictEqual(findById(h.body, 'fushi-popup-host'), null, '点弹窗外应关窗');

  let stopped = 0;
  const clickEvent = {
    target: outside,
    stopPropagation() { stopped += 1; },
    stopImmediatePropagation() { stopped += 1; },
  };
  const clickCaptors = h.docListeners['capture:click'] || [];
  assert.ok(clickCaptors.length >= 1, '关窗后必须截住紧随其后的那一次 click');
  for (const fn of clickCaptors) fn(clickEvent);
  assert.ok(stopped >= 1, '关窗的这一击仍传给了站点（视频会被连带暂停/播放）');
});

test('Esc 关掉页面弹窗，并截住这次按键不让站点再处理', () => {
  const h = loadContent();
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', null, 0.2);
  let stopped = 0;
  const esc = {
    key: 'Escape',
    defaultPrevented: false,
    stopPropagation() { stopped += 1; },
    stopImmediatePropagation() { stopped += 1; },
  };
  for (const fn of (h.docListeners['capture:keydown'] || [])) fn(esc);
  assert.strictEqual(findById(h.body, 'fushi-popup-host'), null, 'Esc 没关掉页面弹窗');
  assert.ok(stopped >= 1, 'Esc 未被截住，站点自己的 Esc 处理会同时发生');
});

// ───────────────────────── side-panel.js（侧边栏一侧） ─────────────────────────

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

// storedSettings：chrome.storage.local 的初值；tabReply：宿主页对 side panel 消息的回复
// （null = 页面不可达，如 chrome:// 或没有内容脚本的页面）。
function loadSidePanel(storedSettings, tabReply, lookupReply) {
  const els = new Map();
  const created = [];
  const runtimeMessages = [];
  const tabMessages = [];
  const docListeners = Object.create(null);
  const runtimeListeners = [];
  const chromeMock = new Proxy({}, {
    get(_t, key) {
      if (key === 'runtime') {
        return {
          id: 'test-ext-id',
          lastError: undefined,
          getURL() { return 'chrome-extension://test/x'; },
          onMessage: { addListener(fn) { runtimeListeners.push(fn); } },
          sendMessage(message, callback) {
            runtimeMessages.push(message);
            if (message && message.type === 'lookup') {
              // 默认留在途（本文件多数用例不关心查词结果）；给了 lookupReply 才走渲染路径。
              if (lookupReply && callback) callback(lookupReply);
              return;
            }
            if (callback) callback(undefined);
          },
          openOptionsPage() {},
        };
      }
      if (key === 'storage') {
        return {
          local: {
            get(_keys, cb) { if (cb) cb(storedSettings || {}); return Promise.resolve(storedSettings || {}); },
            set() { return Promise.resolve(); },
          },
          onChanged: { addListener() {} },
        };
      }
      if (key === 'tabs') {
        return {
          query(_q, cb) { cb([{ id: 7, title: '测试页' }]); },
          get(_id, cb) { cb({ id: 7, title: '测试页' }); },
          // chrome.tabs.sendMessage(tabId, message, options?, callback?)：侧边栏带 {frameId:0}。
          sendMessage(_tabId, message, opts, cb) {
            if (typeof opts === 'function') cb = opts;
            tabMessages.push(message);
            if (cb) cb(tabReply ? tabReply(message) : undefined);
          },
          onActivated: { addListener() {} },
          onUpdated: { addListener() {} },
        };
      }
      return permissive();
    },
  });
  // 字幕行里被“点”的那个文字元素（elementFromPoint 的命中目标）。
  let hitEl = null;
  let nextTerm = '世界'; // 置空 = 点在行内空白，取不到词
  const cueTextNode = { textContent: '世界です', nodeType: 3 };
  const windowObj = {
    fushiT: FUSHI_T,
    addEventListener() {},
    innerWidth: 400,
    innerHeight: 800,
    getSelection: () => ({ isCollapsed: true }),
    // 侧栏里的取词（与宿主页同一套 selection.js）：命中一个字、扩成词。
    fushiSelection: {
      getCharacterAtPoint: () => (nextTerm ? { node: cueTextNode, offset: 0 } : null),
      selectFromPosition: () => nextTerm,
    },
  };
  const sandbox = {
    document: {
      getElementById(id) {
        if (!els.has(id)) { const el = makeEl(); el.id = id; els.set(id, el); }
        return els.get(id);
      },
      createElement() { const el = makeEl(); created.push(el); return el; },
      createDocumentFragment() { return makeEl('fragment'); },
      elementFromPoint() { return hitEl; },
      addEventListener(type, fn) { (docListeners[type] = docListeners[type] || []).push(fn); },
      querySelector() { return null; },
      querySelectorAll() { return []; },
      createRange() { return { setStart() {}, setEnd() {}, getBoundingClientRect() { return null; } }; },
      body: makeEl(),
    },
    window: windowObj,
    chrome: chromeMock,
    setTimeout(fn) { return 0; },
    clearTimeout() {},
    setInterval: () => 1,
    clearInterval() {},
    requestAnimationFrame: () => 0,
    performance: { now: () => 1000, timeOrigin: 1700000000000 },
    console: { log() {}, warn() {}, error() {} },
    navigator: { language: 'zh-CN' },
    URL,
  };
  sandbox.window.window = sandbox.window;
  sandbox.self = sandbox.window;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  vm.runInContext(POPUP_SIZE, sandbox, { filename: 'popup-size.js' });
  vm.runInContext(DICT_MEDIA, sandbox, { filename: 'vendor/dict-media.js' });
  vm.runInContext(SIDE_PANEL, sandbox, { filename: 'side-panel.js' });
  vm.runInContext(WORD_AUDIO_REQUEST_OF, sandbox, { filename: 'popup.js#wordAudioRequestOf' });
  vm.runInContext(AUTO_READ, sandbox, { filename: 'auto-read.js' });
  const container = created.find((el) => el.id === 'entries-container');
  assert.ok(container, 'side-panel.js 必须建出 #entries-container 查词容器');
  return {
    windowObj, container, runtimeMessages, tabMessages, docListeners, runtimeListeners,
    pane: els.get('lookup-pane'),
    lookup(term) { windowObj.flutter_inappwebview.callHandler('onLinkClick', term); },
    // 用户在字幕行里点词（asbplayer 同款单击查词）——截图里那个操作的真实路径。
    // term 为空 = 点在文字右侧的行内空白（取不到词）；未被 stopPropagation 时按真实 DOM 那样
    // 继续冒泡到 row 的 click（点空白=跳转到这句）。
    clickCueWord(term) {
      nextTerm = term === undefined ? '世界' : term;
      const text = findByClassName(els.get('list'), 'subtitle-text');
      assert.ok(text, '字幕列表里没有渲染出可点的字幕文字');
      hitEl = text;
      let stopped = false;
      const event = {
        clientX: 40, clientY: 60, shiftKey: false, target: text,
        stopPropagation() { stopped = true; },
      };
      for (const fn of (text.handlers.click || [])) fn(event);
      if (!stopped) {
        const row = text.parentNode;
        assert.ok(row, '字幕文字必须挂在行里（点空白要冒泡到行的 seek）');
        for (const fn of (row.handlers.click || [])) fn(event);
      }
      return stopped;
    },
    pressEscape() {
      for (const fn of (docListeners.keydown || [])) fn({ key: 'Escape' });
    },
    deliver(message) { for (const fn of runtimeListeners) fn(message); },
  };
}

// 宿主页一切正常：状态查询回一条带字幕的状态，其余命令回 {ok:true}。
const OK_REPLY = (message) => {
  if (!message || !message.type) return undefined;
  if (message.type === 'fushiSubtitleSidePanelState') {
    return {
      ok: true,
      videoKey: 'v1',
      hasVideo: true,
      activeLang: 'ja',
      currentTimeMs: 0,
      offsetMs: 0,
      tracks: [{ lang: 'ja', label: 'ja', length: 1, signature: 's1' }],
      cues: [{ startMs: 1000, endMs: 2000, text: '世界です' }],
    };
  }
  return { ok: true };
};

test('默认把词交给宿主页渲染：不在面板内查词、不显示面板内弹窗', async () => {
  const h = loadSidePanel({}, OK_REPLY);
  await flush();
  h.lookup('世界');
  await flush();
  const shown = h.tabMessages.filter((m) => m && m.type === 'fushiSubtitleSidePanelShowLookup');
  assert.strictEqual(shown.length, 1, '必须把词交给宿主页（否则弹窗永远只有侧边栏那么宽）');
  assert.strictEqual(shown[0].term, '世界', '交出去的词不对');
  assert.strictEqual(h.runtimeMessages.filter((m) => m && m.type === 'lookup').length, 0,
    '词已交给宿主页，侧栏不该再自己发一份查词请求');
  assert.strictEqual(h.pane.hidden, true, '面板内那份窄弹窗不该出现');
  assert.doesNotMatch(h.container.innerHTML, /正在查词/, '面板内不该显示查词内容');
});

test('宿主页不可达（无内容脚本）：回落面板内渲染，绝不能变成查不了词', async () => {
  const h = loadSidePanel({}, () => undefined); // sendMessage 回 undefined = 页面没有内容脚本
  await flush();
  h.lookup('世界');
  await flush();
  assert.ok(h.tabMessages.some((m) => m && m.type === 'fushiSubtitleSidePanelShowLookup'),
    '仍应先尝试交给宿主页');
  assert.strictEqual(h.runtimeMessages.filter((m) => m && m.type === 'lookup').length, 1,
    '宿主页不可达时必须回落到面板内自己查词');
  assert.strictEqual(h.pane.hidden, false, '回落后面板内弹窗必须显示');
  assert.match(h.container.innerHTML, /正在查词/, '回落后应进入面板内 loading');
});

test('设置关掉「查词结果显示在网页上」：仍走面板内渲染', async () => {
  const h = loadSidePanel({ subtitleLookupOnPage: false }, OK_REPLY);
  await flush();
  h.lookup('世界');
  await flush();
  assert.ok(!h.tabMessages.some((m) => m && m.type === 'fushiSubtitleSidePanelShowLookup'),
    '设置已关，不该把词交给宿主页');
  assert.strictEqual(h.runtimeMessages.filter((m) => m && m.type === 'lookup').length, 1,
    '设置关掉后必须在面板内查词');
  assert.strictEqual(h.pane.hidden, false, '设置关掉后面板内弹窗必须显示');
});

test('面板内渲染：词典组件没就绪时必须显示提示，而不是一片空白', async () => {
  // BUG-1942 的自动朗读块插进来之后，`else lookupContainer.innerHTML = '…尚未就绪…'`
  // 曾经绑到了 `if (typeof window.fushiAutoReadFirstEntry === 'function')` 上：这个沙箱
  // 不加载 vendor/popup.js（renderPopup 恒 undefined）却加载 auto-read.js
  // （fushiAutoReadFirstEntry 恒存在），于是永远走进 if、else 一次都不执行 —— 词典组件
  // 真没就绪时用户只看到空白，而 auto-read.js 缺席时反倒会把渲染好的内容覆盖成提示。
  const h = loadSidePanel({ subtitleLookupOnPage: false }, OK_REPLY, {
    ok: true,
    data: {
      popupJson: '[{"expression":"世界","reading":"せかい"}]',
      audioSources: [],
      theme: {},
    },
  });
  await flush();
  assert.notStrictEqual(typeof h.windowObj.renderPopup, 'function',
    '前置：本沙箱不加载 vendor/popup.js，renderPopup 必须缺席');
  h.clickCueWord('世界');
  await flush();
  assert.match(h.container.innerHTML, /词典组件尚未就绪/,
    'renderPopup 缺席时必须落到提示分支（else 绑错 if 就会是一片空白）');
});

test('侧栏按 Esc 关掉页面上那份弹窗（否则页面弹窗只能回页面上关）', async () => {
  const h = loadSidePanel({}, OK_REPLY);
  await flush();
  h.lookup('世界');
  await flush();
  h.tabMessages.length = 0;
  h.pressEscape();
  await flush();
  assert.ok(h.tabMessages.some((m) => m && m.type === 'fushiSubtitleSidePanelCloseLookup'),
    'Esc 没有关掉页面上那份弹窗');
});

test('点字幕行里的词：交给宿主页；弹窗还开着时同一个词不重复发请求', async () => {
  const h = loadSidePanel({}, OK_REPLY);
  await flush();
  h.clickCueWord();
  await flush();
  const first = h.tabMessages.filter((m) => m && m.type === 'fushiSubtitleSidePanelShowLookup');
  assert.strictEqual(first.length, 1, '点字幕行里的词必须把词交给宿主页');
  assert.strictEqual(first[0].term, '世界', '交出去的词不对');
  assert.deepStrictEqual(first[0].cue, { startMs: 1000, endMs: 2000, text: '世界です' },
    '必须带上该行的精确时间窗（制卡要用它取媒体）');

  h.clickCueWord();
  await flush();
  assert.strictEqual(
    h.tabMessages.filter((m) => m && m.type === 'fushiSubtitleSidePanelShowLookup').length, 1,
    '页面弹窗还开着，同一个词不该重复发请求（去重判据得认页面上那份弹窗）');
});

test('页面弹窗关窗回执到达后，同一个词能重新查（去重键已复位）', async () => {
  const h = loadSidePanel({}, OK_REPLY);
  await flush();
  h.clickCueWord();
  await flush();
  h.deliver({ type: 'fushiSidePanelLookupGone' }); // 用户在页面上把弹窗关了
  h.clickCueWord();
  await flush();
  assert.strictEqual(
    h.tabMessages.filter((m) => m && m.type === 'fushiSubtitleSidePanelShowLookup').length, 2,
    '页面弹窗已关，同词必须能重新查（否则用户得先移到别的词上再回来）');
});

test('点行内空白（取不到词）跳转到这句，而不是只弹一条「未识别到可查词文字」', async () => {
  const h = loadSidePanel({}, OK_REPLY);
  await flush();
  const stopped = h.clickCueWord(''); // 文字右侧的空白：取不到词
  await flush();
  assert.strictEqual(stopped, false, '取不到词时不该吞掉这一击（行的 seek 就在冒泡路径上）');
  assert.ok(h.tabMessages.some((m) => m && m.type === 'fushiSubtitleSidePanelSeek'),
    '点行内空白没有跳转到这句');
  assert.ok(!h.tabMessages.some((m) => m && m.type === 'fushiSubtitleSidePanelShowLookup'),
    '取不到词却发起了查词');
});

test('点文字仍是查词，且不冒泡成跳转', async () => {
  const h = loadSidePanel({}, OK_REPLY);
  await flush();
  const stopped = h.clickCueWord('世界');
  await flush();
  assert.strictEqual(stopped, true, '取到词必须吞掉这一击，否则会连带跳转');
  assert.ok(h.tabMessages.some((m) => m && m.type === 'fushiSubtitleSidePanelShowLookup'),
    '点文字没有查词');
  assert.ok(!h.tabMessages.some((m) => m && m.type === 'fushiSubtitleSidePanelSeek'),
    '查词的同时还跳转了（视频会被拉走）');
});

// ─────────────────── 查词后自动朗读的两侧接线（模块本身见 auto-read.test.js） ───────────────────

// app 下发「查词后自动朗读」偏好 + 一个已启用的音频源。
const AUTO_READ_ON = { autoReadOnLookup: true, audioSources: ['jpod101'] };

test('页面弹窗：渲染后按 app 下发的偏好自动朗读首条词', async () => {
  const h = loadContent(AUTO_READ_ON);
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', null, 0.2);
  await flush();
  const audio = h.bridgeCalls.filter((c) => c.name === 'resolveWordAudio');
  assert.strictEqual(audio.length, 1, '没有解析首条词的发音（用户报「查词不会自动播放」）');
  assert.strictEqual(audio[0].args.expression, '世界', '解析的不是弹窗顶部那条词');
  assert.strictEqual(h.played.join('|'), 'https://audio/1', '解析到的发音没有播出来');
});

test('页面弹窗：偏好没下发时不朗读（app 侧开关关着）', async () => {
  const h = loadContent({ audioSources: ['jpod101'] });
  h.sandbox.window.fushiShowLookupFromSidePanel('世界', null, 0.2);
  await flush();
  assert.strictEqual(h.bridgeCalls.filter((c) => c.name === 'resolveWordAudio').length, 0,
    '偏好关着却仍去解析发音');
  assert.strictEqual(h.played.length, 0);
});

test('面板内渲染路径同样自动朗读（两个表面不得漂开）', async () => {
  const h = loadSidePanel({}, (message) => {
    if (message.type === 'fushiSubtitleSidePanelState') return OK_REPLY(message);
    if (message.type === 'fushiSubtitleSidePanelShowLookup') return { ok: false }; // 宿主页不可达
    return { ok: true };
  }, {
    ok: true,
    data: {
      popupJson: '[{"expression":"世界","reading":"せかい"}]',
      audioSources: ['jpod101'],
      autoReadOnLookup: true,
      theme: {},
    },
  });
  await flush();
  h.clickCueWord('世界');
  await flush();
  assert.ok(h.runtimeMessages.some((m) => m && m.type === 'lookupAudio'),
    '面板内渲染路径没有自动朗读（页面弹窗有、这边没有=同一个开关两个表面行为漂开）');
});

// 原文自带振假名：侧栏取词（selection.js 把 `[{s,e,r}]` 放在 selection.rubyReadings）随词一起
// 交给宿主页 / 面板内查词请求；只用来源自带的读音。
function withRubySelection(h) {
  h.windowObj.fushiSelection.selectFromPosition = function () {
    this.selection = { text: '忙しい', rubyReadings: [{ s: 0, e: 1, r: 'せわ' }] };
    return '忙しい';
  };
}

test('点字幕词带原文振假名：交给宿主页的消息携带 ruby', async () => {
  const h = loadSidePanel({}, OK_REPLY);
  await flush();
  withRubySelection(h);
  h.clickCueWord('忙しい');
  await flush();
  const shown = h.tabMessages.filter((m) => m && m.type === 'fushiSubtitleSidePanelShowLookup');
  assert.strictEqual(shown.length, 1);
  assert.strictEqual(shown[0].term, '忙しい');
  assert.deepStrictEqual(JSON.parse(JSON.stringify(shown[0].ruby)), [{ s: 0, e: 1, r: 'せわ' }]);
});

test('面板内查词：lookup 请求同样携带 ruby；无 ruby 的词不带该字段', async () => {
  const h = loadSidePanel({ subtitleLookupOnPage: false }, OK_REPLY);
  await flush();
  withRubySelection(h);
  h.clickCueWord('忙しい');
  await flush();
  const lookups = h.runtimeMessages.filter((m) => m && m.type === 'lookup');
  assert.strictEqual(lookups.length, 1);
  assert.deepStrictEqual(JSON.parse(JSON.stringify(lookups[0].ruby)), [{ s: 0, e: 1, r: 'せわ' }]);

  h.lookup('世界');
  await flush();
  const plain = h.runtimeMessages.filter((m) => m && m.type === 'lookup' && m.term === '世界');
  assert.strictEqual(plain.length, 1);
  assert.ok(!('ruby' in plain[0]), '没有原文振假名时不得带 ruby 字段');
});
