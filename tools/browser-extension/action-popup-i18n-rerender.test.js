// 工具栏面板（vendor/action-popup.html）的语言包是异步取的（i18n.js 的 loadLocale fetch
// locales/<tag>.json）。此前：
// - 脚本在语言包到之前画的动态文案按内置英文定格（队列标题「Cards to generate」、配置下拉
//   「Follow Fushi」），取到中文后没人重画；
// - 连接行标题带 data-i18n，连接探测先回来、语言包后到时，applyToDocument 把它重写回
//   「正在检测 Fushi…」，面板一直停在「检测中」。
// 这里装真 i18n.js + action-popup.js，按真实页面的顺序走：<script> 在 body 末尾、执行时文档
// 还在 loading，applyToDocument 等 DOMContentLoaded 才跑并订阅语言切换（比 action-popup.js 晚）。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const flush = () => new Promise((r) => setTimeout(r, 0));
async function settle() { for (let i = 0; i < 30; i++) await flush(); }

const HTML = fs.readFileSync(path.join(__dirname, 'vendor', 'action-popup.html'), 'utf8');
const ZH = JSON.parse(fs.readFileSync(path.join(__dirname, 'locales', 'zh-CN.json'), 'utf8'));
const I18N_ATTRS = ['data-i18n', 'data-i18n-html', 'data-i18n-title', 'data-i18n-placeholder', 'data-i18n-aria-label'];

// 页面里带 id 的节点上写着的 data-i18n* 属性（applyToDocument 按它们重写节点）。
function i18nAttrsById() {
  const out = new Map();
  for (const m of HTML.matchAll(/<[a-z]+\b[^>]*>/g)) {
    const tag = m[0];
    const id = /\sid="([^"]+)"/.exec(tag);
    if (!id) continue;
    const attrs = {};
    for (const a of I18N_ATTRS) {
      const v = new RegExp('\\s' + a + '="([^"]+)"').exec(tag);
      if (v) attrs[a] = v[1];
    }
    if (Object.keys(attrs).length) out.set(id[1], attrs);
  }
  return out;
}

class FakeElement {
  constructor(id) {
    this.id = id || '';
    this.children = [];
    this.attrs = {};
    this.dataset = {};
    this.style = {};
    this.hidden = false;
    this.disabled = false;
    this.title = '';
    this.value = '';
    this.className = '';
    this.listeners = {};
    this.classList = { add() {}, remove() {}, toggle() {}, contains() { return false; } };
    this._text = '';
  }
  get textContent() { return this._text + this.children.map((c) => c.textContent).join(''); }
  set textContent(v) { this._text = String(v); this.children = []; }
  get innerHTML() { return this._text; }
  set innerHTML(v) { this._text = String(v); this.children = []; }
  appendChild(c) { this.children.push(c); return c; }
  append(...cs) { for (const c of cs) this.appendChild(typeof c === 'string' ? Object.assign(new FakeElement(), { _text: c }) : c); }
  getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; }
  setAttribute(k, v) { this.attrs[k] = String(v); }
  removeAttribute(k) { delete this.attrs[k]; }
  hasAttribute(k) { return k in this.attrs; }
  addEventListener(type, fn) { (this.listeners[type] = this.listeners[type] || []).push(fn); }
  removeEventListener() {}
  querySelector() { return null; }
  querySelectorAll() { return []; }
  closest() { return null; }
  focus() {}
  getBoundingClientRect() { return { x: 0, y: 0, width: 0, height: 0 }; }
}

const PROFILES_OK = { ok: true, profiles: [{ id: 1, name: 'Default' }], activeProfileId: 1 };

function loadPopup({ queue, profiles = PROFILES_OK }) {
  const attrs = i18nAttrsById();
  const els = new Map();
  const getEl = (id) => {
    if (!els.has(id)) {
      const el = new FakeElement(id);
      Object.assign(el.attrs, attrs.get(id) || {});
      els.set(id, el);
    }
    return els.get(id);
  };
  // 带 data-i18n* 的节点全部先建好，applyToDocument 的 querySelectorAll 拿得到。
  for (const id of attrs.keys()) getEl(id);
  const store = { appLocale: 'zh-CN', fushiQueue: queue };
  let releaseLocale;
  const localeGate = new Promise((r) => { releaseLocale = r; });
  const chrome = {
    storage: {
      local: {
        get(keys, cb) {
          const out = {};
          const list = keys == null ? Object.keys(store) : [].concat(keys);
          for (const k of list) if (k in store) out[k] = store[k];
          if (typeof cb === 'function') { setTimeout(() => cb(out), 0); return undefined; }
          return Promise.resolve(out);
        },
        set(obj, cb) { Object.assign(store, obj); if (cb) cb(); return Promise.resolve(); },
        remove(k, cb) { delete store[k]; if (cb) cb(); return Promise.resolve(); },
      },
      onChanged: { addListener() {} },
    },
    runtime: {
      lastError: undefined,
      getURL: (p) => 'chrome-extension://ext/' + p,
      getManifest: () => ({ version: '0.1.0' }),
      openOptionsPage() {},
      onMessage: { addListener() {} },
      sendMessage(msg, cb) {
        if (!cb) return;
        if (msg && msg.type === 'connectionStatus') {
          setTimeout(() => cb({ ok: true, connection: { state: 'connected', port: 19633, manual: null } }), 0);
        } else if (msg && msg.type === 'fushiProfiles') {
          setTimeout(() => cb(profiles), 0);
        } else {
          setTimeout(() => cb(null), 0);
        }
      },
    },
    tabs: { query(_info, cb) { setTimeout(() => cb([{ id: 7, url: 'https://www.youtube.com/watch?v=x' }]), 0); } },
    sidePanel: { open() {}, setOptions() {} },
  };
  const domReady = [];
  const document = {
    readyState: 'loading',
    getElementById: getEl,
    querySelector: () => null,
    querySelectorAll(sel) {
      if (String(sel).includes('data-i18n')) {
        return [...els.values()].filter((el) => I18N_ATTRS.some((a) => el.hasAttribute(a)));
      }
      return [];
    },
    createElement: () => new FakeElement(),
    documentElement: new FakeElement('html'),
    head: new FakeElement('head'),
    body: new FakeElement('body'),
    addEventListener(type, fn) { if (type === 'DOMContentLoaded') domReady.push(fn); },
  };
  const sandbox = {
    chrome, document, console,
    location: { protocol: 'chrome-extension:', href: 'chrome-extension://ext/vendor/action-popup.html' },
    fetch: async (url) => {
      if (String(url) === 'chrome-extension://ext/locales/zh-CN.json') {
        await localeGate;
        return { ok: true, json: async () => ZH };
      }
      throw new TypeError('Failed to fetch');
    },
    setTimeout, clearTimeout, setInterval: () => 1, clearInterval,
    getComputedStyle: () => ({ getPropertyValue: () => '' }),
    matchMedia: () => ({ matches: false, addEventListener() {} }),
    addEventListener() {}, removeEventListener() {}, close() {},
    navigator: { language: 'en-US', languages: ['en-US'] },
    URL, Promise, Date, Number, String, JSON, Array, Object, Math, Error, TypeError, RegExp, Map,
    Set, Boolean, isNaN, parseInt, parseFloat,
  };
  sandbox.self = sandbox;
  sandbox.window = sandbox;
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  // 装载顺序同 action-popup.html 末尾的 <script>（只取本测试涉及的几份）。
  for (const f of ['settings-manifest.js', 'locales/en.js', 'i18n.js', 'connection-diagnostics.js', 'popup-size.js',
    'profile-selection.js', 'mine-outcome.js', 'vendor/action-popup.js']) {
    vm.runInContext(fs.readFileSync(path.join(__dirname, f), 'utf8'), sandbox, { filename: f });
  }
  const fireDomReady = () => { document.readyState = 'interactive'; for (const fn of domReady.splice(0)) fn(); };
  return { el: getEl, releaseLocale, fireDomReady, fushiT: (k, p) => sandbox.fushiT(k, p) };
}

test('连接探测先回来、语言包后到：连接行停在探测结果，不被重写回「正在检测」', async () => {
  const p = loadPopup({ queue: [] });
  await settle(); // 探测已回（英文文案），中文语言包还没到，文档还没 DOMContentLoaded
  assert.equal(p.el('hp-connection').dataset.tone, 'good');
  p.fireDomReady();
  p.releaseLocale();
  await settle();
  const title = p.el('hp-connection-title').textContent;
  assert.equal(title, ZH.conn_state_connected_title);
  assert.equal(p.el('hp-connection-detail').textContent, ZH.conn_state_connected_detail);
  assert.equal(p.el('hp-connection').dataset.tone, 'good');
  // 手动重检（点连接行）后同样停在结果上
  p.el('hp-connection').listeners.click[0]();
  await settle();
  assert.equal(p.el('hp-connection-title').textContent, ZH.conn_state_connected_title);
});

test('语言包到达后，脚本画的队列标题 / 配置下拉按新语言重画', async () => {
  const p = loadPopup({
    queue: [{ id: 'a', word: 'come up with', sentence: 'So trees came up with one…', site: 'youtube', videoId: 'x' }],
  });
  await settle();
  p.fireDomReady();
  p.releaseLocale();
  await settle();
  const listText = p.el('hp-list').textContent;
  assert.ok(listText.includes(p.fushiT('ap_queue_heading', { n: 1 })), listText);
  assert.ok(!listText.includes('Cards to generate'), listText);
  const select = p.el('hp-profile-select').textContent;
  assert.ok(!select.includes('Follow Fushi'), select);
});

test('配置列表取不到：连上了但没有这个端点（服务端 / 旧 app）不说「未连接」；真没连上照旧', async () => {
  const server = { state: 'connected', hostKind: 'server', manual: { host: true } };
  for (const [reply, key] of [
    [{ ok: false, status: 404, connection: server }, 'ap_profile_unsupported'],
    [{ ok: false, status: 403, code: 'credential_scope', connection: server }, 'ap_profile_unsupported'],
    [{ ok: false, status: 404, connection: { state: 'connected', manual: null } }, 'ap_profile_unsupported'],
    [{ ok: false, status: 401, connection: { ...server, state: 'unauthorized' } }, 'ap_profile_unavailable'],
    [{ ok: false, status: 404, connection: { ...server, state: 'wrong-service' } }, 'ap_profile_unavailable'],
    [{ ok: false, error: 'Failed to fetch' }, 'ap_profile_unavailable'],
    [null, 'ap_profile_unavailable'],
  ]) {
    const p = loadPopup({ queue: [], profiles: reply });
    p.fireDomReady();
    p.releaseLocale();
    await settle();
    assert.equal(p.el('hp-profile-status').hidden, false);
    assert.equal(p.el('hp-profile-status').textContent, ZH[key], JSON.stringify(reply));
  }
  const ok = loadPopup({ queue: [] });
  await settle();
  assert.equal(ok.el('hp-profile-status').hidden, true);
});
