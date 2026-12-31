// 扩展页面的语言包是异步取的（i18n.js loadLocale fetch locales/<tag>.json），用户也能在设置页
// 直接换界面语言。applyToDocument 只重写挂 data-i18n 的静态节点；页面脚本按状态画的文案要自己
// 订阅 fushiI18n.onChange 按新语言重画，否则停在内置英文（BUG-5906：工具栏面板，行为测试见
// action-popup-i18n-rerender.test.js）。这里覆盖同类的另外两个页面（侧边字幕面板、设置页），
// 并加一条目录枚举守卫：新增的扩展页面控制脚本漏订阅就红。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const flush = async () => { for (let i = 0; i < 20; i++) await new Promise(setImmediate); };
// 页面初始化经 chrome 桩的 setTimeout 回调推进：按条件等到初次渲染完成（并行跑整套测试时定时器
// 会被推迟，固定轮数的 setImmediate 不够）。
async function waitFor(pred, what) {
  for (let i = 0; i < 500 && !pred(); i++) await new Promise((r) => setTimeout(r, 1));
  assert.ok(pred(), '初次渲染没完成: ' + what);
}

// 可切换语言的 fushiT + 只收订阅者的 fushiI18n 桩：switchTo(lang) 模拟语言包到货 / 用户换语言。
function makeLocaleStub() {
  let lang = 'en';
  const subscribers = [];
  return {
    fushiT: (key) => lang + ':' + key,
    fushiI18n: { onChange(fn) { subscribers.push(fn); } },
    subscribers,
    switchTo(next) { lang = next; for (const fn of subscribers) fn(next); },
  };
}

function fakeElement(tag) {
  const classes = new Set();
  const attrs = {};
  const el = {
    tagName: tag || 'div', children: [], handlers: {}, dataset: {}, hidden: false, value: '', title: '',
    style: { setProperty() {}, removeProperty() {} },
    classList: {
      add(n) { classes.add(n); }, remove(n) { classes.delete(n); },
      toggle(n, on) { if (on) classes.add(n); else classes.delete(n); }, contains(n) { return classes.has(n); },
    },
    _text: '',
    get textContent() { return this._text + this.children.map((c) => c.textContent).join(''); },
    set textContent(v) { this._text = String(v); this.children = []; },
    innerHTML: '',
    addEventListener(name, fn) { (this.handlers[name] ||= []).push(fn); },
    appendChild(child) { this.children.push(child); return child; },
    insertBefore(child) { this.children.unshift(child); return child; },
    attachShadow() { return fakeElement(); }, querySelector() { return null; },
    querySelectorAll() { return []; }, contains() { return false; },
    setAttribute(k, v) { attrs[k] = String(v); }, getAttribute(k) { return k in attrs ? attrs[k] : null; },
    removeAttribute(k) { delete attrs[k]; },
    scrollIntoView() {},
  };
  return el;
}

function loadSidePanel(panelState, locale) {
  const elements = new Map();
  let poll;
  const document = {
    getElementById(id) { if (!elements.has(id)) elements.set(id, fakeElement()); return elements.get(id); },
    createElement: fakeElement, createDocumentFragment: fakeElement, addEventListener() {},
    querySelector() { return null; }, querySelectorAll() { return []; },
    body: fakeElement('body'), documentElement: fakeElement('html'),
  };
  const listeners = { addListener() {} };
  const context = {
    document,
    window: {
      addEventListener() {}, innerWidth: 400, innerHeight: 800,
      fushiT: locale.fushiT, fushiI18n: locale.fushiI18n,
    },
    chrome: {
      runtime: { getURL: (url) => url, onMessage: listeners, sendMessage(_msg, cb) { if (cb) cb({}); } },
      storage: { local: { get(_key, cb) { cb({}); } }, onChanged: listeners },
      tabs: {
        query(_query, cb) { cb([{ id: 1 }]); },
        sendMessage(_id, msg, opts, cb) {
          if (typeof opts === 'function') cb = opts;
          cb({ ...panelState, cues: msg.includeCues ? panelState.cues : undefined });
        },
        onActivated: listeners, onUpdated: listeners,
      },
    },
    installDictMediaPlaceholderResolver() {}, applyFushiPopupCss() {},
    setInterval(fn) { poll = fn; }, setTimeout() {}, clearTimeout() {},
    requestAnimationFrame() {}, performance: { now: () => 0 },
    navigator: { language: 'en' }, URL, console,
  };
  context.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'side-panel.js'), 'utf8'), context,
    { filename: 'side-panel.js' });
  return { el: (id) => elements.get(id), poll: () => poll() };
}

test('侧边字幕面板：语言切换后状态行、选轨后缀、行提示按新语言重画（选轨指纹不再挡住重建）', async () => {
  const locale = makeLocaleStub();
  const panelState = {
    ok: true, hasVideo: true, videoKey: 'v', activeLang: 'ja', currentTimeMs: 0,
    tracks: [{ lang: 'ja', label: 'Japanese', signature: 's', length: 1 },
      { lang: 'en', label: 'English', signature: 's2', length: 0, pending: true }],
    cues: [{ startMs: 1000, endMs: 2000, text: 'hello' }],
  };
  const h = loadSidePanel(panelState, locale);
  await flush();
  assert.equal(h.el('video-status').textContent, 'en:sp_status_connected');
  const pendingOption = () => h.el('track').children.find((o) => o.value === 'en');
  assert.match(pendingOption().textContent, /en:sp_track_pending_suffix$/);

  locale.switchTo('zh');
  assert.equal(h.el('video-status').textContent, 'zh:sp_status_connected');
  assert.match(pendingOption().textContent, /zh:sp_track_pending_suffix$/,
    '选轨下拉只在指纹变时重建，换语言必须清掉指纹');
  const row = h.el('list').children[0].children[0]; // list > fragment > row
  const timestamp = row.children.find((c) => c.className === 'timestamp');
  assert.equal(timestamp.title, 'zh:sp_row_seek_title');

  // 之后的常规轮询不会把文案刷回旧语言。
  h.poll();
  await flush();
  assert.match(pendingOption().textContent, /zh:sp_track_pending_suffix$/);
});

test('侧边字幕面板：没有字幕时的空列表提示也跟着换语言', async () => {
  const locale = makeLocaleStub();
  const h = loadSidePanel({
    ok: true, hasVideo: true, videoKey: 'v', activeLang: '', currentTimeMs: 0, tracks: [], cues: [],
  }, locale);
  await flush();
  assert.equal(h.el('list').textContent, 'en:sp_empty_no_subtitles');
  locale.switchTo('zh');
  assert.equal(h.el('list').textContent, 'zh:sp_empty_no_subtitles');
});

test('侧边字幕面板：站点说没有字幕 / 要登录时，空列表照实说', async () => {
  const locale = makeLocaleStub();
  const panelState = {
    ok: true, hasVideo: true, videoKey: 'v', activeLang: '', currentTimeMs: 0, tracks: [], cues: [],
    availability: 'none',
  };
  const h = loadSidePanel(panelState, locale);
  await flush();
  assert.equal(h.el('list').textContent, 'en:sp_empty_site_has_none');
  panelState.availability = 'login';
  h.poll();
  await flush();
  assert.equal(h.el('list').textContent, 'en:sp_empty_login_required');
});

// ── 设置页：连接状态卡 ──────────────────────────────────────────────────────────
function loadOptions(locale, connection) {
  const els = new Map();
  const getEl = (id) => {
    if (!els.has(id)) {
      const e = fakeElement();
      e.placeholder = '';
      e.open = false;
      e.options = [];
      e.closest = () => fakeElement();
      els.set(id, e);
    }
    return els.get(id);
  };
  const chrome = {
    storage: {
      local: { get: async () => ({}), set: async () => {}, remove: async () => {} },
      onChanged: { addListener() {} },
    },
    runtime: {
      lastError: undefined,
      getURL: (p) => 'chrome-extension://ext/' + p,
      getManifest: () => ({ version: '0.1.0' }),
      sendMessage(msg, cb) {
        if (msg && msg.type === 'connectionStatus') setTimeout(() => cb({ ok: true, connection }), 0);
        else if (cb) setTimeout(() => cb(null), 0);
      },
    },
  };
  const sandbox = {
    chrome, console,
    document: {
      getElementById: getEl, querySelector: () => null, querySelectorAll: () => [],
      createElement: () => fakeElement(), documentElement: fakeElement('html'), head: fakeElement('head'),
      body: fakeElement('body'), activeElement: null, addEventListener() {},
    },
    fetch: async () => { throw new TypeError('Failed to fetch'); },
    setTimeout, clearTimeout, setInterval: () => 1, clearInterval,
    getComputedStyle: () => ({ getPropertyValue: () => '' }),
    matchMedia: () => ({ matches: false, addEventListener() {} }),
    addEventListener() {}, removeEventListener() {},
    navigator: { clipboard: { writeText: async () => {} }, language: 'en' },
    URL, Promise, Date, Number, String, JSON, Array, Object, Math, Error, TypeError, RegExp, Map,
    Set, Boolean, isNaN, parseInt, parseFloat,
    fushiT: locale.fushiT, fushiI18n: locale.fushiI18n,
  };
  sandbox.self = sandbox;
  sandbox.window = sandbox;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  vm.runInContext("self.FUSHI_DEFAULTS = { host: '127.0.0.1', port: 19633, token: 'k' };", sandbox);
  for (const f of ['auto-config.js', 'connection-address.js', 'connection-diagnostics.js', 'self-update.js', 'word-audio-volume.js', 'options.js']) {
    vm.runInContext(fs.readFileSync(path.join(__dirname, f), 'utf8'), sandbox, { filename: f });
  }
  return { el: getEl };
}

test('设置页：连接探测先回来、语言后到时，状态卡按探测结果的新语言文案重画，不回到「检测中」', async () => {
  const locale = makeLocaleStub();
  const page = loadOptions(locale, { state: 'connected', base: 'http://127.0.0.1:19633', port: 19633 });
  await waitFor(() => page.el('connectionCard').dataset.tone === 'good', 'connection card');
  assert.equal(page.el('connTitle').textContent, 'en:conn_state_connected_title');
  locale.switchTo('zh');
  assert.equal(page.el('connTitle').textContent, 'zh:conn_state_connected_title');
  assert.equal(page.el('connectionCard').dataset.tone, 'good');
});

// ── 目录枚举守卫 ────────────────────────────────────────────────────────────────
// 载入 i18n.js 的扩展页面，其同名控制脚本只要用 fushiT 画文案就必须订阅 fushiI18n.onChange。
// 豁免必须写明为什么不会停在旧语言。
const EXEMPT = {
  // 嵌套查词弹窗：文案只在父页面每次投递查词结果时现画（每条消息整块重画），不留常驻的脚本文案。
  'nested-popup.js': 'per-message render',
};

test('载入 i18n.js 的页面控制脚本都订阅 fushiI18n.onChange（或登记豁免理由）', () => {
  const pages = [];
  for (const dir of ['.', 'vendor']) {
    for (const name of fs.readdirSync(path.join(__dirname, dir))) {
      if (!name.endsWith('.html')) continue;
      const html = fs.readFileSync(path.join(__dirname, dir, name), 'utf8');
      if (!/<script[^>]+src="[^"]*\bi18n\.js"/.test(html)) continue;
      pages.push(path.join(dir, name.replace(/\.html$/, '.js')));
    }
  }
  assert.ok(pages.length >= 4, '没枚举到扩展页面，判据失效: ' + pages.join(', '));
  const missing = [];
  for (const rel of pages) {
    const file = path.join(__dirname, rel);
    if (!fs.existsSync(file)) continue;
    const src = fs.readFileSync(file, 'utf8');
    if (!/fushiT\b/.test(src)) continue;
    if (EXEMPT[path.basename(rel)]) continue;
    if (!/fushiI18n\.onChange\(/.test(src)) missing.push(rel);
  }
  assert.deepEqual(missing, [], '这些页面脚本画的文案在语言包到货 / 换语言后会停在旧语言');
  for (const name of Object.keys(EXEMPT)) {
    assert.ok(pages.some((p) => path.basename(p) === name), '豁免项已不是 i18n 页面，删掉: ' + name);
  }
});
