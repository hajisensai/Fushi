// BUG-4394：词典媒体 <img> 的 query 凭据。host 在 /api/extension/status 里报
// dictionaryMediaKey: 'fmk1' 时，扩展改发由 token 派生的作用域 key（吊销签发凭据即失效、
// 不把主凭据原值拼进 URL）；host 答了话但没有这个能力位（旧 host / FushiApiServer）照旧发原 token；
// 没问到（连不上 / 出错）时什么凭据都不给。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const nodeCrypto = require('node:crypto');
const DMK = require('./dict-media-key.js');
const { permissive, runtimeMock, bootBackground, sendToBackground } = require('./background-harness.test.js');

const flush = () => new Promise((r) => setTimeout(r, 0));
async function settle() { for (let i = 0; i < 20; i++) await flush(); }

// 与 packages/fushi_engine/lib/sync/fushi_sync_server.dart 的 dictionaryMediaKeyFor 同一定义，
// 这里用 node:crypto 独立实现一遍做对照（Dart 侧的逐字节对照在
// fushi/test/build/browser_extension_dict_media_key_test.dart）。
function expectedKey(token) {
  return 'fmk1.' + nodeCrypto.createHmac('sha256', Buffer.from(token, 'utf8'))
    .update('fushi-dictionary-media-v1', 'utf8').digest('base64url');
}

test('derive：fmk1. + 无填充 base64url(HMAC-SHA256(token, 常量))', async () => {
  for (const t of ['k', '', 'a"b\\cé鍵 x']) {
    assert.equal(await DMK.derive(t), expectedKey(t));
  }
});

/**
 * @param {object} o
 * @param {(n:number) => object|null|number} o.status 第 n 次（从 1 起）status 请求的回包体；null = 500，
 *   数字 = 该 HTTP 状态码，抛错 = 连不上
 * @param {object} [o.lookup] /api/lookup/dictionary 的回包体（旧 app 的探测），缺省 {}
 */
function loadBackground({ status, lookup }) {
  const listeners = [];
  const calls = [];
  const chromeMock = new Proxy({}, {
    get(_t, key) {
      if (key === 'storage') {
        return {
          local: { get: async () => ({}), set: async () => {}, remove: async () => {} },
          onChanged: { addListener() {} },
        };
      }
      if (key === 'runtime') return runtimeMock(listeners);
      return permissive();
    },
  });
  const fetchMock = async (url) => {
    url = String(url);
    if (url.startsWith('chrome-extension://')) return { ok: false, status: 404, text: async () => '' };
    const path = new URL(url).pathname;
    calls.push(path);
    let body = {};
    let code = 200;
    if (path === '/api/extension/status') {
      body = status(calls.filter((p) => p === path).length);
      if (body == null) code = 500;
      else if (typeof body === 'number') { code = body; body = null; }
    } else if (path === '/api/lookup/dictionary' && lookup) {
      body = lookup;
    }
    return {
      ok: code === 200, status: code,
      headers: { get: () => null },
      json: async () => body, text: async () => JSON.stringify(body),
    };
  };
  bootBackground({
    chrome: chromeMock,
    fetch: fetchMock,
    defaultsSource: "self.FUSHI_DEFAULTS = { host: '127.0.0.1', port: 19633, token: 'k', build: 'b1' };",
  });
  return {
    statusCalls: () => calls.filter((p) => p === '/api/extension/status').length,
    send: (msg) => sendToBackground(listeners, msg, settle),
  };
}

test('status 报 fmk1：dictMediaConfig 回派生 key，不再回原 token', async () => {
  const bg = loadBackground({ status: () => ({ app: 'fushi', ready: true, dictionaryMediaKey: 'fmk1' }) });
  await settle();
  const r = await bg.send({ type: 'dictMediaConfig' });
  assert.equal(r.ok, true);
  assert.equal(r.base, 'http://127.0.0.1:19633');
  assert.equal(r.token, expectedKey('k'));
});

test('status 无能力位（旧 host）：回原 token', async () => {
  const bg = loadBackground({ status: () => ({ app: 'fushi', ready: true }) });
  await settle();
  const r = await bg.send({ type: 'dictMediaConfig' });
  assert.equal(r.token, 'k');
  // 启动检查已写入缓存：dictMediaConfig 不再额外查 status。
  assert.equal(bg.statusCalls(), 1);
});

test('启动检查失败：dictMediaConfig 自己查一次 status（单飞），之后命中缓存', async () => {
  const bg = loadBackground({
    status: (n) => (n === 1 ? null : { app: 'fushi', ready: true, dictionaryMediaKey: 'fmk1' }),
  });
  await settle();
  assert.equal(bg.statusCalls(), 1);
  const [a, b] = await Promise.all([
    bg.send({ type: 'dictMediaConfig' }),
    bg.send({ type: 'dictMediaConfig' }),
  ]);
  assert.equal(a.token, expectedKey('k'));
  assert.equal(b.token, expectedKey('k'));
  assert.equal(bg.statusCalls(), 2);
  await bg.send({ type: 'dictMediaConfig' });
  assert.equal(bg.statusCalls(), 2);
});

const down = () => { throw new TypeError('Failed to fetch'); };
for (const [name, status] of [
  ['500', () => null], ['代理 502', () => 502], ['连不上', down], ['401', () => 401],
  ['200 但不是 Fushi', () => ({ hello: 'portal' })], ['404 且查词端点也不是 Fushi 的', () => 404],
]) {
  test('能力位没问到（' + name + '）：不给任何凭据、不写缓存，下次再查', async () => {
    const bg = loadBackground({ status });
    await settle();
    const r = await bg.send({ type: 'dictMediaConfig' });
    assert.deepEqual({ ...r }, { ok: false, base: '', token: '' });
    const before = bg.statusCalls();
    await bg.send({ type: 'dictMediaConfig' });
    assert.ok(bg.statusCalls() > before);
  });
}

test('没有状态端点的旧 app（查词端点认得出是 Fushi）：回原 token', async () => {
  const bg = loadBackground({ status: () => 404, lookup: { type: 'dictionaryResult' } });
  await settle();
  const r = await bg.send({ type: 'dictMediaConfig' });
  assert.deepEqual([r.ok, r.token], [true, 'k']);
});

// ── 页面侧：没问到时不留旧值，每次查词前再问 ──
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

/** 真 dict-media-config.js；replies 是 dictMediaConfig 依次的回包（用完停在最后一个），null = 回包由用例自己交。 */
function loadConfig(replies) {
  const asked = [];
  const callbacks = [];
  const storageListeners = [];
  const window = { addEventListener() {} };
  const sandbox = {
    window, console, setTimeout, clearTimeout, URL, Promise,
    document: { addEventListener() {}, documentElement: {} },
    chrome: {
      runtime: {
        sendMessage(msg, cb) {
          if (msg.type !== 'dictMediaConfig') return;
          asked.push(msg);
          if (replies) cb(replies.length > 1 ? replies.shift() : replies[0]);
          else callbacks.push(cb);
        },
        onMessage: { addListener() {} },
      },
      storage: { onChanged: { addListener(fn) { storageListeners.push(fn); } }, local: { get: async () => ({}) } },
    },
  };
  sandbox.self = window;
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'dict-media-config.js'), 'utf8'), sandbox, { filename: 'dict-media-config.js' });
  return { window, asked, callbacks, storageChanged: (changes = { host: {} }) => storageListeners.forEach((fn) => fn(changes, 'local')) };
}

test('词典媒体凭据：加载时没问到 → 不设凭据；查词前再问，拿到后不再重复问', () => {
  const p = loadConfig([{ ok: false, base: '', token: '' }, { ok: true, base: 'http://h:1', token: 'fmk1.x' }]);
  assert.equal(p.window.__fushiDictMedia, null);
  p.window.__fushiEnsureDictMedia();
  assert.deepEqual({ ...p.window.__fushiDictMedia }, { base: 'http://h:1', token: 'fmk1.x' });
  p.window.__fushiEnsureDictMedia();
  assert.equal(p.asked.length, 2);
});

test('词典媒体凭据：换了连接而新连接问不到 → 丢掉上一个连接的地址与凭据', () => {
  const p = loadConfig([{ ok: true, base: 'http://old:1', token: 'fmk1.x' }, { ok: false, base: '', token: '' }]);
  p.storageChanged();
  assert.equal(p.window.__fushiDictMedia, null);
});

test('页面弹窗 / 侧边栏 / 嵌套层都在查词（渲染）前补问', () => {
  const src = (f) => fs.readFileSync(path.join(__dirname, f), 'utf8');
  const before = (text, a, b) => { const i = text.indexOf(a); assert.ok(i >= 0, a); assert.ok(text.indexOf(b, i) > i, b); };
  before(src('content.js'), 'window.__fushiEnsureDictMedia();', "sendMessage({ type: 'lookup'");
  before(src('side-panel.js'), 'window.__fushiEnsureDictMedia();', 'sendRuntime(lookupMessage)');
  before(src('nested-popup.js'), 'window.__fushiEnsureDictMedia();', 'window.renderPopup();');
});

test('换了连接之后才回来的旧连接回包不写回', () => {
  const p = loadConfig(null);
  p.storageChanged({ port: {} });
  assert.equal(p.callbacks.length, 2, '换连接立刻重取');
  p.callbacks[1]({ ok: true, base: 'http://new:2', token: 'fmk1.new' });
  p.callbacks[0]({ ok: true, base: 'http://old:1', token: 'fmk1.old' });
  assert.deepEqual({ ...p.window.__fushiDictMedia }, { base: 'http://new:2', token: 'fmk1.new' });
});

test('自动配置换了连接（只有连接代号变）：丢掉旧的重取', () => {
  const p = loadConfig([{ ok: true, base: 'http://h:1', token: 'fmk1.x' }, { ok: true, base: 'http://h:2', token: 'fmk1.y' }]);
  p.storageChanged({ fushiConnectionEpoch: {} });
  assert.deepEqual({ ...p.window.__fushiDictMedia }, { base: 'http://h:2', token: 'fmk1.y' });
});

test('与连接无关的设置变化不丢凭据、不重问', () => {
  const p = loadConfig([{ ok: true, base: 'http://h:1', token: 'fmk1.x' }]);
  p.storageChanged({ scanDelay: {} });
  assert.equal(p.asked.length, 1);
  assert.equal(p.window.__fushiDictMedia.base, 'http://h:1');
});

test('三处页面都加载同一份实现，且没有人自己再问一遍', () => {
  const src = (f) => fs.readFileSync(path.join(__dirname, f), 'utf8');
  for (const html of ['nested-popup.html', 'side-panel.html']) {
    assert.ok(src(html).includes('<script src="dict-media-config.js"></script>'), html);
  }
  const top = JSON.parse(src('manifest.json')).content_scripts.find((c) => c.js.includes('content.js'));
  assert.ok(top.js.indexOf('dict-media-config.js') >= 0 &&
    top.js.indexOf('dict-media-config.js') < top.js.indexOf('content.js'));
  const askers = fs.readdirSync(__dirname).filter((f) => f.endsWith('.js') && !f.endsWith('.test.js') &&
    src(f).includes("sendMessage({ type: 'dictMediaConfig' }") || f.endsWith('.js') && !f.endsWith('.test.js') &&
    src(f).includes("sendRuntime({ type: 'dictMediaConfig' }"));
  assert.deepEqual(askers, ['dict-media-config.js']);
});
