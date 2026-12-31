// background.js 端到端（真模块）：连 fushi_server / 手动地址时的请求地址、hostKind 的记忆与失效、失败回包带的诊断。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { permissive, runtimeMock, bootBackground, sendToBackground } = require('./background-harness.test.js');

const flush = () => new Promise((r) => setTimeout(r, 0));
async function settle() { for (let i = 0; i < 25; i++) await flush(); }

const DEFAULTS = "self.FUSHI_DEFAULTS = {\n  host: '127.0.0.1',\n  port: 19633,\n  token: 'auto',\n};\n";

/**
 * @param {object} saved chrome.storage.local 里用户填的 host / port / token
 * @param {(url: URL, token: string) => object} reply 按请求回 {status, body}；抛错 = 连不上
 */
function boot(saved, reply) {
  const listeners = [];
  const storageListeners = [];
  const store = { ...saved };
  const urls = [];
  const state = { reply };
  const chrome = new Proxy({}, {
    get(_t, key) {
      if (key === 'storage') {
        return {
          local: {
            get: async (keys) => {
              const out = {};
              for (const k of [].concat(keys || [])) if (k in store) out[k] = store[k];
              return out;
            },
            set: async (obj) => { Object.assign(store, obj); },
            remove: async (keys) => { for (const k of [].concat(keys)) delete store[k]; },
          },
          onChanged: { addListener(fn) { storageListeners.push(fn); } },
        };
      }
      if (key === 'runtime') return runtimeMock(listeners);
      return permissive();
    },
  });
  const fetchMock = async (raw, init) => {
    const text = String(raw);
    if (text.startsWith('chrome-extension://ext/fushi-defaults.js')) {
      return { ok: true, status: 200, text: async () => DEFAULTS };
    }
    urls.push(text);
    const url = new URL(text); // 拼坏的地址在这里直接抛
    const auth = (init && init.headers && init.headers.Authorization) || '';
    const token = Buffer.from(auth.replace('Basic ', ''), 'base64').toString('utf8').replace(/^fushi:/, '');
    const { status, body } = state.reply(url, token);
    const payload = typeof body === 'string' ? body : JSON.stringify(body === undefined ? null : body);
    return {
      ok: status >= 200 && status < 300, status, headers: { get: () => null },
      text: async () => payload, json: async () => JSON.parse(payload),
    };
  };
  bootBackground({ chrome, fetch: fetchMock, defaultsSource: DEFAULTS });
  return {
    urls, state, store,
    send: (msg) => sendToBackground(listeners, msg, settle),
    save(patch) {
      Object.assign(store, patch);
      const changes = Object.fromEntries(Object.entries(patch).map(([k, v]) => [k, { newValue: v }]));
      for (const fn of storageListeners) fn(changes, 'local');
    },
  };
}

const down = () => { throw new TypeError('Failed to fetch'); };
/** 一台 fushi_server：token 'ext' 有效，routes 给业务端点的回包（缺省 404）。 */
const server = (routes = {}, valid = 'ext') => (url, token) => {
  if (token !== valid) return { status: 401, body: { error: 'unauthorized' } };
  if (url.pathname === '/api/extension/status') {
    return { status: 200, body: { app: 'fushi', ready: true, port: 38765, hostKind: 'server' } };
  }
  return routes[url.pathname] || { status: 404, body: { error: 'not_available' } };
};
const app = (routes = {}) => (url) => (url.pathname === '/api/extension/status'
  ? { status: 200, body: { app: 'fushi', ready: true } }
  : routes[url.pathname] || { status: 404, body: 'Not found' });

test('Host 栏填完整地址：http 带端口、https 不带端口都能连上，诊断报真实端口', async () => {
  const lan = boot({ host: 'http://192.168.1.5:38765', token: 'ext' }, server());
  const a = (await lan.send({ type: 'connectionStatus', force: true })).connection;
  assert.deepEqual([a.state, a.base, a.port, a.hostKind, a.target],
    ['connected', 'http://192.168.1.5:38765', 38765, 'server', 'server']);

  const tls = boot({ host: 'https://fushi.example.com', token: 'ext' }, server());
  const b = (await tls.send({ type: 'connectionStatus', force: true })).connection;
  assert.deepEqual([b.state, b.base, b.port], ['connected', 'https://fushi.example.com', 443]);
  assert.ok(tls.urls.length > 0 && tls.urls.every((u) => u.startsWith('https://fushi.example.com/api/')), tls.urls.join());
  const media = await tls.send({ type: 'dictMediaConfig' });
  assert.equal(media.base, 'https://fushi.example.com', '词典图片 / 字体的地址用同一个 base');
});

test('https 上字幕字体的文件地址也是 https', async () => {
  const bg = boot({ host: 'https://fushi.example.com', token: 'ext' }, server({
    '/api/extension/fonts': { status: 200, body: { fonts: [{ id: 'f1', name: 'Klee', family: 'Klee', ext: 'ttf' }] } },
  }));
  const r = await bg.send({ type: 'subtitleFonts' });
  assert.equal(r.fonts[0].url, 'https://fushi.example.com/api/extension/fonts/file?id=f1&token=ext');
});

test('裸主机照旧：没填端口用自动配置的端口；没有 hostKind 的 host 不当成服务端', async () => {
  const bg = boot({ host: '192.168.1.9' }, app());
  const c = (await bg.send({ type: 'connectionStatus', force: true })).connection;
  assert.deepEqual([c.state, c.base, c.port, c.hostKind, c.target],
    ['connected', 'http://192.168.1.9:19633', 19633, null, 'manual']);
  assert.deepEqual({ ...c.manual }, { host: true, port: false, token: false });
});

test('手填了别的机器、没填密钥：不把本机 Fushi 的密钥发过去', async () => {
  const seen = [];
  const record = (url, token) => { seen.push(token); return { status: 401, body: { error: 'unauthorized' } }; };
  for (const host of ['192.168.1.9', 'http://192.168.1.5:38765', 'https://fushi.example.com', '127.evil.example']) {
    const bg = boot({ host }, record);
    const c = (await bg.send({ type: 'connectionStatus', force: true })).connection;
    assert.equal(c.state, 'unauthorized', host);
  }
  assert.ok(seen.length >= 4 && seen.every((t) => t === ''), JSON.stringify(seen));

  // 本机换个写法仍用自动配置的密钥。
  seen.length = 0;
  await boot({ host: 'localhost' }, record).send({ type: 'connectionStatus', force: true });
  assert.ok(seen.length > 0 && seen.every((t) => t === 'auto'), JSON.stringify(seen));
});

test('没有任何手动设置：base、端口、target 与改动前一致', async () => {
  const bg = boot({ host: '', port: 0, token: '' }, app());
  const c = (await bg.send({ type: 'connectionStatus', force: true })).connection;
  assert.deepEqual([c.base, c.port, c.target], ['http://127.0.0.1:19633', 19633, 'auto']);
});

test('hostKind 记在地址上：token 被吊销 / 服务端停了之后仍按服务端说', async () => {
  const bg = boot({ host: 'http://192.168.1.5:38765', token: 'ext' }, server());
  await settle();
  bg.state.reply = server({}, 'other');
  const revoked = (await bg.send({ type: 'connectionStatus', force: true })).connection;
  assert.deepEqual([revoked.state, revoked.target], ['unauthorized', 'server']);
  bg.state.reply = down;
  const stopped = (await bg.send({ type: 'connectionStatus', force: true })).connection;
  assert.deepEqual([stopped.state, stopped.target], ['offline', 'server']);
});

test('hostKind 跨 SW 重启：被回收后重启的 SW 只拿得到 401 / 连不上 / 502，仍按服务端说', async () => {
  const first = boot({ host: 'http://192.168.1.5:38765', token: 'ext' }, server());
  await settle();
  for (const [reply, state] of [[server({}, 'other'), 'unauthorized'], [down, 'offline'],
    [() => ({ status: 502, body: 'Bad Gateway' }), 'wrong-service'], [down, 'offline']]) {
    const again = boot(first.store, reply); // 同一份 storage、全新的 SW 内存
    await settle();
    const c = (await again.send({ type: 'connectionStatus', force: true })).connection;
    assert.deepEqual([c.state, c.hostKind, c.target], [state, 'server', 'server']);
    Object.assign(first.store, again.store);
    assert.equal(JSON.stringify(first.store.fushiHostKind).includes('ext'), false, '只存地址和种类');
  }
});

test('连 app 从不写 hostKind；同一地址换成 app / 别的服务后，存着的种类一并清掉', async () => {
  const plain = boot({}, app());
  await plain.send({ type: 'connectionStatus', force: true });
  assert.equal('fushiHostKind' in plain.store, false);
  for (const reply of [app(), () => ({ status: 200, body: '<html>router</html>' })]) {
    const bg = boot({ host: 'http://192.168.1.5:38765', token: 'ext' }, server());
    await settle();
    assert.deepEqual({ ...bg.store.fushiHostKind }, { base: 'http://192.168.1.5:38765', kind: 'server' });
    bg.state.reply = reply;
    await bg.send({ type: 'connectionStatus', force: true });
    assert.equal('fushiHostKind' in bg.store, false);
  }
});

test('配置列表：服务端没有这个端点 → 回包带诊断，菜单据此不说「未连接」', async () => {
  const bg = boot({ host: 'http://192.168.1.5:38765', token: 'ext' }, server());
  const r = await bg.send({ type: 'fushiProfiles' });
  assert.deepEqual([r.ok, r.status, r.connection.state, r.connection.target], [false, 404, 'connected', 'server']);
});

test('换地址后不再沿用旧地址的 hostKind', async () => {
  const bg = boot({ host: 'http://192.168.1.5:38765', token: 'ext' }, server());
  await settle();
  bg.state.reply = down;
  bg.save({ host: '192.168.1.77' });
  const c = (await bg.send({ type: 'connectionStatus', force: false })).connection;
  assert.deepEqual([c.state, c.base, c.hostKind, c.target], ['offline', 'http://192.168.1.77:19633', null, 'manual']);
});

test('同一地址换成了 app（状态回包没有 hostKind）→ 立即改按 app 说', async () => {
  const bg = boot({ host: 'http://192.168.1.5:38765', token: 'ext' }, server());
  await settle();
  bg.state.reply = app();
  await bg.send({ type: 'connectionStatus', force: true });
  bg.state.reply = down;
  const c = (await bg.send({ type: 'connectionStatus', force: true })).connection;
  assert.deepEqual([c.hostKind, c.target], [null, 'manual']);
});

test('制卡 404：回包带 target=server；app 的 404 是 auto', async () => {
  const onServer = boot({ host: 'http://192.168.1.5:38765', token: 'ext' }, server());
  const a = await onServer.send({ type: 'mine', fields: { expression: '猫' } });
  assert.deepEqual([a.ok, a.status, a.code, a.connection.state, a.connection.target],
    [false, 404, 'not_available', 'connected', 'server']);
  const onApp = boot({}, app());
  const b = await onApp.send({ type: 'mine', fields: { expression: '猫' } });
  assert.deepEqual([b.status, b.connection.target], [404, 'auto']);
});

test('制卡 notConfigured（HTTP 200）也带诊断；制成功的不多打一次状态请求', async () => {
  const routes = { '/api/mine': { status: 200, body: { result: 'notConfigured' } } };
  const bg = boot({ host: 'http://192.168.1.5:38765', token: 'ext' }, server(routes));
  const r = await bg.send({ type: 'mine', fields: { expression: '猫' } });
  assert.deepEqual([r.ok, r.data.result, r.connection.target], [true, 'notConfigured', 'server']);
  routes['/api/mine'] = { status: 200, body: { result: 'success' } };
  bg.urls.length = 0;
  const done = await bg.send({ type: 'mineClip', fields: { expression: '猫' } });
  assert.equal(done.connection, undefined);
  assert.equal(bg.urls.length, 1);
});

test('403 越界码原样带给页面', async () => {
  const bg = boot({ host: 'http://192.168.1.5:38765', token: 'ext' },
    server({ '/api/subtitle/parse': { status: 403, body: { error: 'credential_scope', message: 'x' } } }));
  const r = await bg.send({ type: 'parseSubtitle', filename: 'a.srt', content: '' });
  assert.deepEqual([r.status, r.code, r.connection.state], [403, 'credential_scope', 'connected']);
});

test('存着的地址解析不出来：不发请求，诊断报 invalid-address', async () => {
  const bg = boot({ host: 'http://192.168.1.5/admin', token: 'ext' }, server());
  await settle();
  const c = (await bg.send({ type: 'connectionStatus', force: true })).connection;
  assert.deepEqual([c.state, c.reason, c.base], ['invalid-address', 'path', '']);
  const r = await bg.send({ type: 'duplicate', expression: '猫' });
  assert.deepEqual([r.ok, r.connection.state], [false, 'invalid-address']);
  assert.equal((await bg.send({ type: 'dictMediaConfig' })).ok, false);
  assert.deepEqual(bg.urls, []);
});
