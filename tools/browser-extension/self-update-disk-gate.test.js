// BUG-6330：app 公布新指纹时磁盘副本可能还没刷好。真装载 background.js，走「status 应答 →
// 读磁盘指纹 → 决策」整条路，断言磁盘没就位时不重载、也不用掉这个 build 唯一的一次机会。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { permissive, runtimeMock, bootBackground } = require('./background-harness.test.js');

const settle = () => new Promise((r) => setTimeout(r, 30));
const defaults = (build) => [
  'self.FUSHI_DEFAULTS = {', '  host: "127.0.0.1",', '  port: 19633,', '  token: "k",',
  `  build: "${build}",`, '};',
].join('\n');

/** 浏览器里加载着 old1；app 公布 [remote]，磁盘上是 [disk]（null = 目录不可读）。 */
function boot({ remote, disk, store }) {
  const state = { remote, disk, reloads: 0, diskReads: [] };
  const alarms = [];
  const runtime = runtimeMock([]);
  const chrome = new Proxy({}, {
    get(_t, key) {
      if (key === 'storage') {
        return {
          local: {
            get: async (keys) => Object.fromEntries(
              [].concat(keys || []).filter((k) => k in store).map((k) => [k, store[k]])),
            set: async (patch) => { Object.assign(store, JSON.parse(JSON.stringify(patch))); },
            remove: async (keys) => { for (const k of [].concat(keys)) delete store[k]; },
          },
          onChanged: { addListener() {} },
        };
      }
      if (key === 'alarms') return { create() {}, onAlarm: { addListener(fn) { alarms.push(fn); } } };
      if (key === 'offscreen') return undefined;
      if (key === 'runtime') {
        return new Proxy({}, {
          get(_r, k) {
            if (k === 'reload') return () => { state.reloads += 1; };
            if (k === 'getContexts') return async () => [];
            return runtime[k];
          },
        });
      }
      return permissive();
    },
  });
  const fetch = async (url, init) => {
    if (String(url) === 'chrome-extension://ext/fushi-defaults.js') {
      state.diskReads.push(init && init.cache);
      if (state.disk == null) throw new TypeError('Failed to fetch');
      return { ok: true, status: 200, text: async () => defaults(state.disk) };
    }
    const body = { app: 'fushi', ready: true, extensionBuild: state.remote };
    return { ok: true, status: 200, headers: { get: () => null },
      json: async () => body, text: async () => JSON.stringify(body) };
  };
  bootBackground({ chrome, fetch, defaultsSource: defaults('old1') });
  return {
    state, store,
    async heartbeat() { for (const fn of alarms) fn({ name: 'fushiHeartbeat' }); await settle(); },
  };
}

test('磁盘还是旧版：不重载、不记「已为它重载过」；磁盘就位后的下一次心跳才重载', async () => {
  const bg = boot({ remote: 'new1', disk: 'old1', store: {} });
  await settle();
  assert.equal(bg.state.reloads, 0, '磁盘没就位时重载只会加载到旧文件');
  assert.equal(bg.store.fushiReloadedForBuild, undefined, '不能消耗唯一一次机会');
  assert.equal(bg.store.fushiUpdateStale, undefined, '刚发现不一致不打扰用户');

  bg.state.disk = 'new1';
  await bg.heartbeat();
  assert.equal(bg.state.reloads, 1);
  assert.equal(bg.store.fushiReloadedForBuild, 'new1');
  assert.ok(bg.state.diskReads.every((cache) => cache === 'no-store'), '必须绕过缓存读磁盘');
});

test('磁盘持续不是新版（含目录不可读）：提示目录不对，仍不重载', async () => {
  for (const disk of ['old1', null]) {
    const store = { fushiDiskPending: { remote: 'new1', since: Date.now() - 10 * 60 * 1000 } };
    const bg = boot({ remote: 'new1', disk, store });
    await settle();
    assert.equal(bg.state.reloads, 0);
    assert.deepEqual(store.fushiUpdateStale, { remote: 'new1', local: 'old1', reason: 'wrong-dir' });
  }
});

test('恢复一致：等待计时与提示一起清掉', async () => {
  const bg = boot({ remote: 'old1', disk: 'old1', store: {
    fushiDiskPending: { remote: 'new1', since: 1 },
    fushiUpdateStale: { remote: 'new1', local: 'old1', reason: 'wrong-dir' },
  } });
  await settle();
  assert.deepEqual(Object.keys(bg.store).filter((k) => /Pending|Stale/.test(k) && k !== 'fushiReinjectPending'), []);
  assert.deepEqual(bg.state.diskReads, [], '一致时不必读磁盘');
});
