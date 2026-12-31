// 设置页状态卡就地给「恢复自动配置」：此前 unauthorized 的说明叫用户「点“恢复自动配置”」，但那颗
// 按钮折在「高级 › 高级连接设置」<details> 里，状态卡所在的位置根本看不到。现在状态卡里直接有一颗，
// 与高级连接设置里的 #reset 走同一个 restoreAutoConfig；只在它确实能解决当前状态时出现。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const C = require('./connection-diagnostics.js');
const { makeFushiT } = require('./scripts/i18n-fixture.js');

const flush = () => new Promise((r) => setTimeout(r, 0));
async function settle() { for (let i = 0; i < 20; i++) await flush(); }

const OPTIONS_HTML = fs.readFileSync(path.join(__dirname, 'options.html'), 'utf8');

function fakeElement(id) {
  const listeners = {};
  const base = {
    id, value: '', placeholder: '', hidden: false, checked: false, disabled: false, open: false,
    textContent: '', innerHTML: '', title: '', dataset: {}, style: {}, options: [], children: [],
    listeners,
    classList: { add() {}, remove() {}, toggle() {}, contains() { return false; } },
    addEventListener(type, fn) { (listeners[type] = listeners[type] || []).push(fn); },
    removeEventListener() {},
    querySelector() { return fakeElement(); },
    querySelectorAll() { return []; },
    closest() { return fakeElement(); },
    appendChild(c) { return c; },
  };
  return new Proxy(base, {
    get(t, k) {
      if (k in t) return t[k];
      if (typeof k === 'symbol' || k === 'then') return undefined;
      return function () {};
    },
  });
}

function loadOptions({ saved, disk, statuses }) {
  const els = new Map();
  const getEl = (id) => {
    if (!els.has(id)) els.set(id, fakeElement(id));
    return els.get(id);
  };
  const store = Object.assign({}, saved || {});
  const sets = [];
  const statusRequests = [];
  const queue = statuses.slice();
  const chrome = {
    storage: {
      local: {
        get: async (keys) => {
          const out = {};
          for (const k of [].concat(keys || [])) if (k in store) out[k] = store[k];
          return out;
        },
        set: async (obj) => { sets.push(obj); Object.assign(store, obj); },
        remove: async () => {},
      },
      onChanged: { addListener() {} },
    },
    runtime: {
      lastError: undefined,
      getURL: (p) => 'chrome-extension://ext/' + p,
      getManifest: () => ({ version: '0.1.0' }),
      sendMessage(msg, cb) {
        if (msg && msg.type === 'connectionStatus') {
          statusRequests.push(msg);
          const connection = queue.length > 1 ? queue.shift() : queue[0];
          setTimeout(() => cb({ ok: true, connection }), 0);
        } else if (cb) {
          setTimeout(() => cb(null), 0);
        }
      },
    },
  };
  const document = {
    getElementById: getEl,
    querySelector: () => null,
    querySelectorAll: () => [],
    createElement: () => fakeElement(),
    documentElement: fakeElement('html'),
    head: fakeElement('head'),
    body: fakeElement('body'),
    activeElement: null,
    addEventListener() {},
  };
  const sandbox = {
    chrome, document, console,
    fetch: async (url) => {
      if (String(url) === 'chrome-extension://ext/fushi-defaults.js') {
        return { ok: true, status: 200, text: async () => disk };
      }
      throw new TypeError('Failed to fetch');
    },
    setTimeout, clearTimeout, setInterval: () => 1, clearInterval,
    getComputedStyle: () => ({ getPropertyValue: () => '' }),
    matchMedia: () => ({ matches: false, addEventListener() {} }),
    addEventListener() {}, removeEventListener() {},
    navigator: { clipboard: { writeText: async () => {} }, language: 'zh-CN' },
    URL, Promise, Date, Number, String, JSON, Array, Object, Math, Error, TypeError, RegExp, Map,
    Set, Boolean, isNaN, parseInt, parseFloat,
    fushiT: makeFushiT(),
  };
  sandbox.self = sandbox;
  sandbox.window = sandbox;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  // 装载顺序同 options.html：fushi-defaults.js（页面打开那一刻的旧值）在 auto-config.js 之前。
  vm.runInContext("self.FUSHI_DEFAULTS = { host: '127.0.0.1', port: 19633, token: 'old' };", sandbox);
  for (const f of ['auto-config.js', 'connection-address.js', 'connection-diagnostics.js', 'self-update.js', 'word-audio-volume.js', 'options.js']) {
    vm.runInContext(fs.readFileSync(path.join(__dirname, f), 'utf8'), sandbox, { filename: f });
  }
  return { el: getEl, store, sets, statusRequests };
}

const NEW_DISK = [
  '// TODO-1087: written by Fushi install helper on extract.',
  'self.FUSHI_DEFAULTS = {',
  '  host: "127.0.0.1",',
  '  port: 19700,',
  '  token: "new",',
  '  build: "b1",',
  '};',
].join('\n');

const unauthorizedManual = {
  state: 'unauthorized', base: 'http://127.0.0.1:19633', port: 19633,
  manual: { host: false, port: false, token: true },
};
const connected = {
  state: 'connected', base: 'http://127.0.0.1:19700', port: 19700,
  manual: { host: false, port: false, token: false },
};

test('状态卡里有「恢复自动配置」按钮（默认隐藏，文案复用 opt_reset_button），且就在 #connectionCard 内', () => {
  const card = OPTIONS_HTML.slice(OPTIONS_HTML.indexOf('id="connectionCard"'),
      OPTIONS_HTML.indexOf('</section>', OPTIONS_HTML.indexOf('id="connectionCard"')));
  assert.match(card, /<button class="text-button connection-restore" id="connRestoreAuto" type="button" hidden data-i18n="opt_reset_button">/);
  assert.match(OPTIONS_HTML, /<script src="fushi-defaults\.js"><\/script>\s*<script src="auto-config\.js"><\/script>/);
});

test('unauthorized（手动 token 过期）：状态卡出现按钮；点击走与 #reset 同一 restoreAutoConfig，清覆盖并用磁盘最新自动配置', async () => {
  const page = loadOptions({ saved: { token: 'stale' }, disk: NEW_DISK, statuses: [unauthorizedManual, connected] });
  await settle();

  const restore = page.el('connRestoreAuto');
  assert.equal(restore.hidden, false, 'unauthorized 且有手动覆盖时状态卡必须给出按钮');
  assert.equal(page.el('connDetail').textContent, makeFushiT()('conn_state_unauthorized_detail'));
  // 页面打开时就重读了磁盘：占位显示的是 app 刚写入的端口，而不是 <script> 读到的旧值。
  assert.equal(page.el('port').placeholder, '19700');

  const resetHandlers = page.el('reset').listeners.click;
  const restoreHandlers = restore.listeners.click;
  assert.equal(restoreHandlers.length, 1);
  assert.equal(restoreHandlers[0], resetHandlers[0], '两颗按钮必须共用同一处理函数');

  page.el('token').value = 'stale';
  const before = page.statusRequests.length;
  await restoreHandlers[0]();
  await settle();
  assert.deepEqual(JSON.parse(JSON.stringify(page.sets[page.sets.length - 1])),
    { host: '', port: 0, token: '' });
  assert.equal(page.el('token').value, '');
  assert.equal(page.el('token').placeholder, makeFushiT()('opt_token_auto_placeholder'));
  assert.equal(page.statusRequests.length, before + 1);
  assert.equal(page.statusRequests[page.statusRequests.length - 1].force, true);
  assert.equal(restore.hidden, true, '恢复后连上了，按钮收起');
  assert.equal(page.el('connTitle').textContent, makeFushiT()('conn_state_connected_title'));
});

test('unauthorized 但没有任何手动覆盖：清空是空操作，不给按钮；说明改指向重新运行安装助手', async () => {
  const page = loadOptions({
    disk: NEW_DISK,
    statuses: [{ state: 'unauthorized', base: 'http://127.0.0.1:19633', port: 19633,
      manual: { host: false, port: false, token: false } }],
  });
  await settle();
  assert.equal(page.el('connRestoreAuto').hidden, true);
  assert.equal(page.el('connDetail').textContent, makeFushiT()('conn_state_unauthorized_auto_detail'));
});

const NONE = { host: false, port: false, token: false };
const fixable = (state, manual, more) => C.autoConfigFixable({ state, manual, hostKind: null, reason: null, ...more });

test('autoConfigFixable 判据：自动配置的地址 + 手填 token 被拒；Yomitan 占端口 / 地址无效 + 手动改过 host 或 port', () => {
  assert.equal(fixable(C.states.unauthorized, { ...NONE, token: true }), true);
  assert.equal(fixable(C.states.unauthorized, NONE), false);
  assert.equal(fixable(C.states.unauthorized, null), false, '旧 SW 不回带 manual：不显示');
  for (const s of [C.states.yomitanConflict, C.states.invalidAddress]) {
    assert.equal(fixable(s, { ...NONE, port: true }), true, s);
    assert.equal(fixable(s, { ...NONE, token: true }), false, s);
  }
  assert.equal(fixable(C.states.connected, { host: true, port: true, token: true }), false);
  assert.equal(C.autoConfigFixable(null), false);
});

test('autoConfigFixable：手填的地址连不上 / 密钥被拒 / 答话的不是 Fushi 时不给——恢复只会换一台连并清掉 token', () => {
  for (const s of [C.states.unauthorized, C.states.offline, C.states.wrongService, C.states.noResponse]) {
    for (const m of [{ ...NONE, host: true, token: true }, { ...NONE, port: true }]) {
      assert.equal(fixable(s, m), false, s);
    }
  }
});

test('autoConfigFixable：连的是 fushi_server 时任何状态都不给（token 只显示一次，清了找不回来）', () => {
  const all = { host: true, port: true, token: true };
  for (const s of Object.values(C.states)) {
    assert.equal(fixable(s, all, { hostKind: 'server' }), false, s);
    assert.equal(fixable(s, { ...NONE, token: true }, { hostKind: 'server' }), false, s);
  }
  assert.equal(fixable(C.states.forbidden, all, { reason: 'scope' }), false, '越界码只有服务端会回');
});

// ── 403：Fushi 按来源地址拒绝（网络访问策略），与密钥无关 ──

test('classify：403 是 forbidden，不再并进 unauthorized；401 仍是 unauthorized', () => {
  assert.equal(C.classify({ status: 403 }), C.states.forbidden);
  assert.equal(C.classify({ status: 404 }, { status: 403 }), C.states.forbidden);
  assert.equal(C.classify({ status: 401 }), C.states.unauthorized);
  assert.notEqual(C.states.forbidden, C.states.unauthorized);
});

test('forbiddenReason 按 app 的三种 403 文案区分，认不出给 null', () => {
  const r = (text) => C.forbiddenReason({ status: 403, text });
  assert.equal(r('Fushi API only accepts requests from this device until an API key is set'), 'no-key');
  assert.equal(r('This address is not in the Fushi API allowed networks'), 'not-allowed');
  assert.equal(r('Fushi API only accepts requests from this device'), 'local-only');
  assert.equal(r('Forbidden'), null);
  assert.equal(C.forbiddenReason({ status: 401, text: 'Unauthorized' }), null);
});

test('forbidden 文案：标题独立于「密钥不匹配」，四种原因各有说明且都指向 Fushi 的「本机服务」', () => {
  const t = makeFushiT();
  globalThis.fushiT = t;
  try {
    const details = [null, 'no-key', 'not-allowed', 'local-only'].map((reason) => {
      const c = C.copy({ state: C.states.forbidden, port: 19633, reason });
      assert.equal(c.title, t('conn_state_forbidden_title'));
      assert.notEqual(c.title, t('conn_state_unauthorized_title'));
      assert.match(c.detail, /本机服务/);
      assert.match(c.detail, /允许连接|API 密钥/);
      return c.detail;
    });
    assert.equal(new Set(details).size, 4);
    assert.equal(details[0], t('conn_state_forbidden_detail'));
    assert.equal(details[1], t('conn_state_forbidden_no_key_detail'));
    assert.equal(details[2], t('conn_state_forbidden_not_allowed_detail'));
    assert.equal(details[3], t('conn_state_forbidden_local_only_detail'));
  } finally { delete globalThis.fushiT; }
});

test('autoConfigFixable(forbidden)：只有手动改过 host 才能靠恢复自动配置解决（自动配置指向本机回环，恒放行）', () => {
  assert.equal(fixable(C.states.forbidden, { ...NONE, host: true }), true);
  assert.equal(fixable(C.states.forbidden, { ...NONE, port: true, token: true }), false);
  assert.equal(fixable(C.states.forbidden, null), false);
});

test('设置页：forbidden + 手动 host → 状态卡给按钮并按原因显示说明；无手动 host → 不给按钮', async () => {
  const forbidden = (manual, reason) => ({
    state: 'forbidden', base: 'http://192.168.1.20:19633', port: 19633, manual, reason,
  });
  const withHost = loadOptions({ saved: { host: '192.168.1.20' }, disk: NEW_DISK,
    statuses: [forbidden({ host: true, port: false, token: false }, 'no-key')] });
  await settle();
  assert.equal(withHost.el('connRestoreAuto').hidden, false);
  assert.equal(withHost.el('connTitle').textContent, makeFushiT()('conn_state_forbidden_title'));
  assert.equal(withHost.el('connDetail').textContent, makeFushiT()('conn_state_forbidden_no_key_detail'));

  const noHost = loadOptions({ saved: { token: 'x' }, disk: NEW_DISK,
    statuses: [forbidden({ host: false, port: false, token: true }, 'not-allowed')] });
  await settle();
  assert.equal(noHost.el('connRestoreAuto').hidden, true);
  assert.equal(noHost.el('connDetail').textContent, makeFushiT()('conn_state_forbidden_not_allowed_detail'));
});

test('设置页：服务端的 token 被拒 / 停机 / 代理 502 时状态卡不给「恢复自动配置」', async () => {
  for (const state of ['unauthorized', 'offline', 'wrong-service', 'no-response']) {
    const page = loadOptions({ saved: { host: 'http://192.168.1.5:38765', token: 'once' }, disk: NEW_DISK,
      statuses: [{ state, base: 'http://192.168.1.5:38765', port: 38765, hostKind: 'server',
        manual: { host: true, port: true, token: true } }] });
    await settle();
    assert.equal(page.el('connRestoreAuto').hidden, true, state);
    assert.equal(page.store.token, 'once');
  }
});

test('页面内提示（查词 toast / 字幕面板 / 工具栏菜单）对 forbidden 有专门文案，不再显示「密钥不匹配」', () => {
  assert.equal(C.failure({ status: 403, connection: { state: 'forbidden' } }).text, 'conn_forbidden');
  const popup = fs.readFileSync(path.join(__dirname, 'vendor', 'action-popup.js'), 'utf8');
  assert.match(popup, /FUSHI_CONNECTION\.copy\(c\)/);
});

// ── 地址栏：保存前检查（connection-address.js 与 background 同一套规则） ──

async function submitAddress(page, host, port) {
  page.el('host').value = host;
  page.el('port').value = port;
  const before = page.sets.length;
  await page.el('connectionForm').listeners.submit[0]({ preventDefault() {} });
  await settle();
  return page.sets.slice(before);
}

test('保存：完整地址原样存进 host，不要求填端口', async () => {
  const page = loadOptions({ disk: NEW_DISK, statuses: [connected] });
  await settle();
  const saved = await submitAddress(page, ' https://fushi.example.com/ ', '');
  assert.deepEqual(JSON.parse(JSON.stringify(saved)), [{ host: 'https://fushi.example.com/', port: 0, token: '' }]);
  assert.equal(page.el('addressError').hidden, true);
});

test('保存：带用户名密码 / 路径 / 别的协议 / 两处端口不同 → 不保存并在地址栏下说明；改动输入即收起', async () => {
  const t = makeFushiT();
  for (const [host, port, message] of [
    ['http://me:pw@nas:38765', '', t('opt_address_err_userinfo')],
    ['https://fushi.example.com/admin', '', t('opt_address_err_path')],
    ['ftp://nas', '', t('opt_address_err_scheme')],
    ['nas:99999', '', t('opt_address_err_port')],
    ['http://nas:38765', '19633', t('opt_address_err_port_conflict', { inAddress: 38765, inField: 19633 })],
    // 以前存过的端口还在 Port 栏里，贴进来的地址没写端口：不能悄悄连到 fushi.example.com:38765。
    ['https://fushi.example.com', '38765', t('opt_address_err_port_conflict', { inAddress: 443, inField: 38765 })],
  ]) {
    const page = loadOptions({ disk: NEW_DISK, statuses: [connected] });
    await settle();
    assert.deepEqual(await submitAddress(page, host, port), [], host);
    assert.equal(page.el('addressError').hidden, false, host);
    assert.equal(page.el('addressError').textContent, message);
    page.el('host').listeners.input[0]();
    assert.equal(page.el('addressError').hidden, true);
  }
});

test('Port 栏与地址说的是同一个端口：照常保存', async () => {
  const page = loadOptions({ disk: NEW_DISK, statuses: [connected] });
  await settle();
  assert.equal((await submitAddress(page, 'https://fushi.example.com', '443')).length, 1);
  assert.equal((await submitAddress(page, 'nas', '38765')).length, 1);
});

test('Port 栏的占位是留空时真正会用的端口，跟着 Host 栏变', async () => {
  const page = loadOptions({ saved: { host: 'https://fushi.example.com' }, disk: NEW_DISK, statuses: [connected] });
  await settle();
  assert.equal(page.el('port').placeholder, '443', '打开页面时按已存的地址显示');
  for (const [host, shown] of [['nas', '19700'], ['http://nas', '80'], ['nas:38765', '38765'], ['ftp://nas', '19700'], ['', '19700']]) {
    page.el('host').value = host;
    for (const fn of page.el('host').listeners.input) fn();
    assert.equal(page.el('port').placeholder, shown, host);
  }
});

test('地址栏的说明元素在表单里，且读屏能播报', () => {
  assert.match(OPTIONS_HTML, /id="addressError"[^>]*role="alert"|role="alert"[^>]*id="addressError"/);
  assert.match(OPTIONS_HTML, /<script src="connection-address\.js"><\/script>/);
});
