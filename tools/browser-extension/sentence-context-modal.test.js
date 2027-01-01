const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// 加载真实 content.js；小型 DOM 仅模拟本回归依赖的 capture → target → bubble、
// Shadow DOM retarget 和 once 监听。按钮必须经真实事件链触发，不能直接调用 onclick，
// 否则 document capture 误关底层并吞掉 click 的原始问题会被绕过。
class Element {
  constructor(tag = 'div') {
    this.tagName = tag.toUpperCase();
    this.children = [];
    this.listeners = [];
    this.style = { setProperty() {} };
    this.dataset = {};
    this.classList = { add() {} };
    this.parentNode = null;
  }
  addEventListener(type, fn, options = false) {
    this.listeners.push({ type, fn, capture: options === true || !!options.capture, once: !!options.once });
  }
  removeEventListener(type, fn, options = false) {
    const capture = options === true || !!options.capture;
    this.listeners = this.listeners.filter((l) => l.type !== type || l.fn !== fn || l.capture !== capture);
  }
  appendChild(child) { child.parentNode = this; this.children.push(child); return child; }
  remove() {
    if (this.parentNode) this.parentNode.children = this.parentNode.children.filter((child) => child !== this);
    this.parentNode = null;
  }
  contains(node) { return node === this || this.children.some((child) => child.contains(node)); }
  closest() { return null; }
  setAttribute(name, value) { (this.attrs = this.attrs || new Map()).set(name, String(value)); }
  getAttribute(name) { return this.attrs && this.attrs.has(name) ? this.attrs.get(name) : null; }
  hasAttribute(name) { return !!(this.attrs && this.attrs.has(name)); }
  focus() {}
  attachShadow() { this.shadowRoot = new Element('shadow-root'); this.shadowRoot.host = this; return this.shadowRoot; }
  set textContent(value) {
    this.text = value;
    for (const child of this.children) child.parentNode = null;
    this.children = [];
  }
  get textContent() { return (this.text || '') + this.children.map((child) => child.textContent).join(''); }
}

function dispatch(target, type, extra = {}) {
  const route = [];
  let retargeted = target;
  for (let node = target; node; node = node.parentNode || node.host) {
    route.push({ node, target: retargeted });
    if (node.host) retargeted = node.host;
  }
  const event = {
    type, target, defaultPrevented: false, stopped: false, immediate: false,
    composedPath: () => route.map((step) => step.node),
    stopPropagation() { this.stopped = true; },
    stopImmediatePropagation() { this.stopped = true; this.immediate = true; },
    preventDefault() { this.defaultPrevented = true; },
    ...extra,
  };
  const invoke = (step, capture) => {
    event.target = step.target;
    event.currentTarget = step.node;
    for (const listener of [...step.node.listeners]) {
      if (listener.type !== type || listener.capture !== capture) continue;
      if (listener.once) step.node.removeEventListener(type, listener.fn, capture);
      listener.fn(event);
      if (event.immediate) break;
    }
    if (!capture && !event.immediate && typeof step.node['on' + type] === 'function') {
      step.node['on' + type](event);
    }
  };
  for (const step of [...route].reverse()) {
    invoke(step, true);
    if (event.stopped) return event;
  }
  for (const step of route) {
    invoke(step, false);
    if (event.stopped) break;
  }
  return event;
}

function descendants(node) {
  return node.children.flatMap((child) => [child, ...descendants(child)]);
}

function loadContent() {
  const document = new Element('document');
  document.documentElement = document.appendChild(new Element('html'));
  document.head = document.documentElement.appendChild(new Element('head'));
  document.body = document.documentElement.appendChild(new Element('body'));
  document.createElement = (tag) => new Element(tag);
  document.createTextNode = (text) => { const node = new Element('text'); node.textContent = text; return node; };
  document.getElementById = (id) => descendants(document).find((node) => node.id === id) || null;
  document.querySelectorAll = () => [];
  const video = {
    paused: true, currentTime: 4.2, textTracks: [], playCalls: 0,
    addEventListener() {}, removeEventListener() {},
    play() { this.playCalls++; this.paused = false; return Promise.resolve(); },
  };
  document.querySelector = (selector) => selector === 'video' ? video : null;
  const window = {
    addEventListener() {}, postMessage() {}, innerWidth: 1200, innerHeight: 800,
    matchMedia: () => ({ matches: false }), getSelection: () => null,
  };
  const ctx = vm.createContext({ FUSHI_SETTINGS_MANIFEST: require('./settings-manifest.js'),
    document, window, video, URL,
    console: { log() {}, warn() {}, error() {} },
    setTimeout: () => 0, clearTimeout() {}, setInterval: () => 0, clearInterval() {},
    performance: { now: () => 0 }, Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 },
    location: { hostname: 'example.com', href: 'https://example.com/watch', pathname: '/watch' },
    chrome: {
      runtime: { id: 'test', lastError: null, onMessage: { addListener() {} }, sendMessage() {} },
      storage: { local: { get() {}, set() {} }, onChanged: { addListener() {} } },
    },
  });
  for (const file of ['mining-draft.js', 'subtitle-adapters.js', 'vendor/dict-media.js', 'popup-size.js', 'subtitle-providers.js', 'content.js']) {
    vm.runInContext(fs.readFileSync(path.join(__dirname, file), 'utf8'), ctx, { filename: file });
  }
  window.fushiActiveFullTrack = () => ({ lang: 'ja', cues: [
    { startMs: 1000, endMs: 2000, text: '第一句' },
    { startMs: 2500, endMs: 3500, text: '第二句' },
    { startMs: 4000, endMs: 5000, text: '当前句' },
    { startMs: 5500, endMs: 6500, text: '第四句' },
    { startMs: 7000, endMs: 8000, text: '第五句' },
  ] });
  // 仅布置已打开的词典宿主；上下文 UI、暂停所有权和关闭逻辑仍使用真实实现。
  vm.runInContext("fushiHost = fushiMarkSessionHost(document.createElement('div')); fushiHost.id = 'fushi-host'; document.body.appendChild(fushiHost); fushiMarkPausedForLookup(video);", ctx);
  const base = document.getElementById('fushi-host');
  const modal = () => document.getElementById('fushi-ctx-modal-host');
  const inModal = () => descendants(modal().shadowRoot);
  // 「例句」页的四个 ± 与底部两个按钮；分页与字段挑选按钮另取。
  const buttons = () => inModal().filter((node) => node.tagName === 'BUTTON'
    && node.getAttribute('role') !== 'tab' && node.getAttribute('aria-pressed') === null);
  const tabs = () => inModal().filter((node) => node.getAttribute('role') === 'tab');
  const pages = () => inModal().filter((node) => node.getAttribute('role') === 'tabpanel');
  const chips = () => inModal().filter((node) => node.getAttribute('aria-pressed') !== null);
  const inputs = () => Object.fromEntries(pages().flatMap(descendants)
    .filter((node) => node.tagName === 'TEXTAREA').map((node) => [node.getAttribute('aria-label'), node]));
  const status = () => inModal().find((node) => node.getAttribute('role') === 'status');
  const clickButton = (index) => {
    const button = buttons()[index];
    assert.equal(button.disabled, false);
    dispatch(button, 'mousedown');
    dispatch(button, 'mouseup');
    return dispatch(button, 'click');
  };
  const preview = () => window.fushiSentenceContextPreview({ matched: '当前' });
  return { ctx, window, document, video, base, modal, buttons, clickButton, preview, tabs, pages, chips, inputs, status };
}

test('上下文四个 ± 经 document capture 点击仍调整句子，保留底层查词和暂停', () => {
  const h = loadContent();
  h.window.fushiOpenSentenceContextModal({ matched: '当前' });
  for (const [index, prev, next] of [[0, 1, 0], [2, 1, 1], [1, 0, 1], [3, 0, 0]]) {
    h.clickButton(index);
    assert.ok(h.document.body.contains(h.base), '上下文按钮不能被当作词典外部点击');
    assert.ok(h.modal(), '调整句数不能导致模态消失');
    assert.equal(h.video.playCalls, 0, '调整句数不能恢复播放');
    assert.equal(h.video.paused, true);
    assert.equal(h.preview().prev.length, prev, 'click 必须到达按钮');
    assert.equal(h.preview().next.length, next, 'click 必须到达按钮');
  }
});

test('连续加减复用全部按钮和预览骨架，不移除焦点所在节点', () => {
  const h = loadContent();
  h.window.fushiOpenSentenceContextModal({ matched: '当前' });
  const buttons = h.buttons();
  const card = buttons[0].parentNode.parentNode;
  const skeleton = [...card.children];
  for (const index of [0, 2, 0, 2, 1, 3, 1, 3]) {
    h.clickButton(index);
    assert.deepEqual(h.buttons(), buttons, '重建按钮会让键盘焦点落回页面');
    assert.deepEqual(card.children, skeleton, '预览更新不得清空整张弹层');
    assert.equal(h.video.playCalls, 0);
  }
});

test('Escape 只取消顶层上下文并还原快照；第二次 Escape 才关闭词典恢复视频', () => {
  const h = loadContent();
  h.window.fushiSetSentenceContext(1, 0);
  h.window.fushiOpenSentenceContextModal({});
  h.window.fushiSetSentenceContext(1, 1);
  dispatch(h.buttons()[0], 'keydown', { key: 'Escape' });
  assert.equal(h.modal(), null);
  assert.ok(h.document.body.contains(h.base));
  assert.equal(h.video.playCalls, 0);
  assert.equal(h.preview().prev.length, 1);
  assert.equal(h.preview().next.length, 0);
  dispatch(h.base, 'keydown', { key: 'Escape' });
  assert.equal(h.document.body.contains(h.base), false);
  assert.equal(h.video.playCalls, 1);
});

test('真正关闭底层词典时同时撤掉模态，且视频只恢复一次', () => {
  const h = loadContent();
  h.window.fushiOpenSentenceContextModal({});
  h.ctx.fushiRemoveContainer();
  assert.equal(h.modal(), null);
  assert.equal(h.document.body.contains(h.base), false);
  assert.equal(h.video.playCalls, 1);
  h.ctx.fushiRemoveContainer();
  assert.equal(h.video.playCalls, 1);
});

test('模态指针和鼠标事件不冒泡给站点播放器，同时不阻止按钮默认行为', () => {
  const h = loadContent();
  h.window.fushiOpenSentenceContextModal({});
  const leaked = [];
  for (const type of ['pointerdown', 'pointerup', 'mousedown', 'mouseup', 'click', 'dblclick', 'touchstart', 'touchend']) {
    h.document.addEventListener(type, () => leaked.push(type));
    const event = dispatch(h.buttons()[0], type);
    assert.equal(event.defaultPrevented, false, type + ' 应保留聚焦和按钮默认行为');
  }
  assert.deepEqual(leaked, []);
  assert.equal(h.video.playCalls, 0);
});

test('advanced draft changes the sentence but keeps original media boundaries', () => {
  const h = loadContent();
  let confirmed;
  h.window.fushiOpenSentenceContextModal({ onConfirm: () => { confirmed = h.window.fushiMineContext(); } });
  const input = descendants(h.modal().shadowRoot).find(n => n.tagName === 'TEXTAREA');
  assert.equal(input.value, '当前句');
  input.value = '   ';
  input.oninput();
  assert.equal(h.buttons()[5].disabled, true);
  input.value = '修正';
  input.oninput();
  h.clickButton(0);
  h.clickButton(2);
  assert.equal(input.value, '修正');
  assert.ok(descendants(h.modal().shadowRoot).some(n => n.textContent === '第二句\n修正\n第四句'));
  h.clickButton(5);
  assert.equal(confirmed.contextSentence, '第二句\n修正\n第四句');
  assert.equal(confirmed.primarySubtitle, '第二句\n当前句\n第四句');
  assert.equal(confirmed.contextWindow.startV, 2500);
  assert.equal(confirmed.contextWindow.endV, 6500);
  h.window.fushiClearSentenceDraft();
  assert.equal(h.window.fushiMineContext().contextSentence, null);
});

test('page-only draft permits editing without a subtitle track and cancel never writes', () => {
  const h = loadContent();
  h.ctx.fushiSetLookupSource(null, {node: h.base, offset: 0}, '原文');
  h.window.fushiOpenSentenceContextModal({onConfirm: () => assert.fail('not confirmed')});
  const editor = descendants(h.modal().shadowRoot).find(node => node.tagName === 'TEXTAREA');
  assert.equal(editor.value, '原文');
  editor.value = '取消';
  editor.oninput();
  dispatch(h.buttons()[4], 'click');
  assert.equal(h.window.fushiMineContext().contextSentence, null);
});

// ── 「例句」「卡片字段」两页（拍板台 w64VNcTngq-ui 方案 b）──
const FIELDS = [
  { name: 'Expression', value: '楽しい' },
  { name: 'MainDefinition', value: '<b>fun</b>', suggested: true },
  { name: 'Picture', value: '', generatedAtMining: true },
];
const settle = async () => { for (let i = 0; i < 20; i++) await null; };
// reply：主机对 minePreview 的回包（background 转交的形状）；store：chrome.storage.local。
function withHost(h, reply, store = {}) {
  const asked = [];
  h.ctx.chrome.runtime.sendMessage = (msg) => {
    if (msg.type !== 'minePreview') return undefined;
    asked.push(msg);
    return Promise.resolve(typeof reply === 'function' ? reply(msg) : reply);
  };
  h.ctx.chrome.storage.local.get = (_keys, cb) => { if (cb) cb(store); return Promise.resolve(store); };
  h.ctx.chrome.storage.local.set = (patch) => { Object.assign(store, patch); return Promise.resolve(); };
  h.window.FUSHI_CONNECTION = require('./connection-diagnostics.js');
  h.window.fushiPopupBuildMinePayloadByIndex = (index) => Promise.resolve({ expression: '楽しい', index: String(index) });
  return { asked, store };
}
const plain = (value) => JSON.parse(JSON.stringify(value));

test('两页：先看例句，翻到字段页才问主机；切页不重建、窗口高度固定', async () => {
  const h = loadContent();
  const host = withHost(h, { ok: true, status: 200, data: { fields: FIELDS } });
  h.window.fushiOpenSentenceContextModal({ matched: '当前', entryIndex: 2 });
  assert.deepEqual(h.pages().map((p) => p.hidden), [false, true]);
  assert.equal(host.asked.length, 0);
  const css = h.modal().shadowRoot.children[0].textContent;
  assert.match(css, /\.card\{[^}]*[;{]height:min\(620px,88vh\)/);
  assert.match(css, /\.pages\{[^}]*overflow:auto/);

  const skeleton = h.modal().shadowRoot.children[1].children[0].children;
  const before = [...skeleton];
  dispatch(h.tabs()[1], 'click');
  await settle();
  assert.deepEqual([...skeleton], before);
  assert.deepEqual(h.pages().map((p) => p.hidden), [true, false]);
  assert.deepEqual(h.tabs().map((n) => n.getAttribute('aria-selected')), ['false', 'true']);
  assert.equal(host.asked.length, 1);
  assert.deepEqual(plain(host.asked[0].fields), { expression: '楽しい', index: '2' });
  assert.equal(host.asked[0].sentence, '当前句');

  // 没挑过：只默认显示释义；媒体字段不给输入框。
  assert.deepEqual(h.chips().map((c) => [c.textContent, c.getAttribute('aria-pressed')]),
    [['Expression', 'false'], ['MainDefinition', 'true'], ['Picture', 'false']]);
  assert.equal(h.inputs().MainDefinition.value, '<b>fun</b>');
  assert.equal(h.inputs().Picture, undefined);

  // 没改句子来回切页不重问；改了才重问，改过的字段保留、没改的跟着换。
  h.inputs().MainDefinition.value = '手改';
  dispatch(h.tabs()[0], 'click');
  dispatch(h.tabs()[1], 'click');
  await settle();
  assert.equal(host.asked.length, 1);
  dispatch(h.tabs()[0], 'click');
  h.clickButton(0);
  h.ctx.chrome.runtime.sendMessage = ((old) => (msg) => {
    void old(msg);
    return Promise.resolve({ ok: true, status: 200, data: { fields: FIELDS.map((f) => ({ ...f, value: f.value && f.value + '2' })) } });
  })(h.ctx.chrome.runtime.sendMessage);
  dispatch(h.tabs()[1], 'click');
  await settle();
  assert.equal(host.asked[1].sentence, '第二句\n当前句');
  assert.equal(h.inputs().MainDefinition.value, '手改');
  assert.equal(h.inputs().Expression.value, '楽しい2');
});

test('字段页：只带显示着且改过的字段，挑的字段记住', async () => {
  const h = loadContent();
  const host = withHost(h, { ok: true, status: 200, data: { fields: FIELDS } });
  let got = 'none';
  const open = async () => {
    h.window.fushiOpenSentenceContextModal({ matched: '当前', onConfirm: (_i, overrides) => { got = overrides; } });
    dispatch(h.tabs()[1], 'click');
    await settle();
  };
  await open();
  dispatch(h.chips()[0], 'click');
  assert.deepEqual(plain(host.store.fushiCtxVisibleFields), ['Expression', 'MainDefinition']);
  h.inputs().Expression.value = 'たのしい';
  h.inputs().MainDefinition.value = '100%+1';
  dispatch(h.chips()[1], 'click');
  dispatch(h.buttons()[5], 'click');
  assert.deepEqual(plain(got), { fields: { Expression: 'たのしい' } }, '收起来的字段不带');

  await open();
  assert.deepEqual(h.chips().map((c) => c.getAttribute('aria-pressed')), ['true', 'false', 'false']);
  assert.equal(h.inputs().Expression.value, '楽しい', '上一张卡的改动不留到下一张');
  h.inputs().Expression.value = '  ';
  dispatch(h.buttons()[5], 'click');
  assert.equal(got, null, '清空 = 照映射自动填');
});

test('字段页：旧版 Fushi、取不到、没设字段各说各的，例句照常能制卡', async () => {
  for (const [reply, key] of [
    [{ ok: false, status: 404 }, 'ctx_fields_unavailable'],
    [{ ok: true, status: 200, data: { fields: null } }, 'ctx_fields_failed'],
    [null, 'ctx_fields_failed'],
    [{ ok: true, status: 200, data: { fields: [] } }, 'ctx_fields_unmapped'],
  ]) {
    const h = loadContent();
    h.window.fushiT = (k) => k;
    withHost(h, reply);
    let confirmed = false;
    h.window.fushiOpenSentenceContextModal({ onConfirm: (_i, overrides) => { confirmed = overrides === null; } });
    dispatch(h.tabs()[1], 'click');
    await settle();
    assert.equal(h.status().textContent, key);
    dispatch(h.buttons()[5], 'click');
    assert.equal(confirmed, true);
  }
});
