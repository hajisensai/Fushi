// 连接失败的文案按「连的是谁」选（connection-diagnostics.js targetOf / copy / failure）：
// 本机 app（自动配置）说「去 Fushi 的本机服务里打开」；fushi_server 与手动填的地址不能把人往那里指。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { makeFushiT, loadEn } = require('./scripts/i18n-fixture.js');
const C = require('./connection-diagnostics.js');
const { fushiMineOutcome } = require('./mine-outcome.js');

// 缺席的键会原样退回键名；这里按键名断言，另有一条用真字典核对「不提本机 app 的设置」。
const NONE = { host: false, port: false, token: false };
const HOST = { host: true, port: false, token: true };
const TOKEN = { host: false, port: false, token: true };
const conn = (o) => {
  const c = { base: 'http://192.168.1.5:38765', port: 38765, manual: HOST, hostKind: null, reason: null, ...o };
  return { ...c, target: C.targetOf(c) };
};
const server = (o) => conn({ hostKind: 'server', ...o });
const auto = (o) => conn({ base: 'http://127.0.0.1:19633', port: 19633, manual: NONE, ...o });

test('targetOf：hostKind 优先；没有 hostKind 时手动填过 host / port 才算 manual', () => {
  assert.equal(server({}).target, 'server');
  assert.equal(auto({ hostKind: 'server' }).target, 'server');
  assert.equal(conn({}).target, 'manual');
  assert.equal(conn({ manual: { ...NONE, port: true } }).target, 'manual');
  assert.equal(conn({ manual: TOKEN }).target, 'auto', '只填了 token：连的仍是本机 app');
  assert.equal(auto({}).target, 'auto');
  assert.equal(C.targetOf(null), 'auto');
});

test('hostKindOf：只认 fushi 状态回包里的 server；没有该字段（app，新旧都是）→ null', () => {
  assert.equal(C.hostKindOf({ app: 'fushi', hostKind: 'server' }), 'server');
  assert.equal(C.hostKindOf({ app: 'fushi', ready: true }), null);
  assert.equal(C.hostKindOf({ app: 'fushi', hostKind: 'toaster' }), null);
  assert.equal(C.hostKindOf({ app: 'other', hostKind: 'server' }), null);
  assert.equal(C.hostKindOf(null), null);
});

test('状态卡：每种状态按 auto / manual / server 与 http / https 选文案', () => {
  const pick = (c) => { const r = C.copy(c); return [r.title, r.detail]; };
  assert.deepEqual(pick(auto({ state: 'connected' })), ['conn_state_connected_title', 'conn_state_connected_detail']);
  assert.deepEqual(pick(server({ state: 'connected' })),
    ['conn_state_connected_server_title', 'conn_state_connected_server_detail']);
  assert.deepEqual(pick(conn({ state: 'connected' })), ['conn_state_connected_title', 'conn_state_connected_detail'],
    '手动地址上的旧 app 没有 hostKind，仍是普通的「已连接」');

  assert.equal(C.copy(auto({ state: 'unauthorized' })).detail, 'conn_state_unauthorized_auto_detail');
  assert.equal(C.copy(conn({ state: 'unauthorized', manual: TOKEN })).detail, 'conn_state_unauthorized_detail');
  assert.equal(C.copy(conn({ state: 'unauthorized' })).detail, 'conn_state_unauthorized_manual_detail');
  assert.equal(C.copy(server({ state: 'unauthorized' })).detail, 'conn_state_unauthorized_server_detail');

  assert.deepEqual(pick(auto({ state: 'offline' })), ['conn_state_offline_title', 'conn_state_offline_detail']);
  assert.deepEqual(pick(conn({ state: 'offline' })), ['conn_state_offline_remote_title', 'conn_state_offline_manual_detail']);
  assert.deepEqual(pick(server({ state: 'offline' })), ['conn_state_offline_remote_title', 'conn_state_offline_server_detail']);
  const https = { state: 'offline', base: 'https://fushi.example.com', port: 443 };
  assert.equal(C.copy(conn(https)).detail, 'conn_state_offline_https_detail');
  assert.equal(C.copy(server(https)).detail, 'conn_state_offline_https_detail');

  assert.equal(C.copy(auto({ state: 'no-response' })).detail, 'conn_state_no_response_detail');
  assert.equal(C.copy(conn({ state: 'no-response' })).detail, 'conn_state_no_response_remote_detail');
  assert.equal(C.copy(auto({ state: 'wrong-service' })).detail, 'conn_state_wrong_service_detail');
  for (const c of [conn({ state: 'wrong-service' }), server({ state: 'wrong-service' })]) {
    assert.deepEqual(pick(c), ['conn_state_wrong_service_remote_title', 'conn_state_wrong_service_remote_detail']);
  }

  assert.equal(C.copy(conn({ state: 'forbidden', reason: 'not-allowed' })).detail,
    'conn_state_forbidden_not_allowed_detail', 'app 的来源地址白名单照旧');
  assert.equal(C.copy(server({ state: 'forbidden' })).detail, 'conn_state_unauthorized_server_detail');
  assert.equal(C.copy(conn({ state: 'forbidden', reason: 'scope' })).detail, 'conn_state_unauthorized_server_detail');

  assert.deepEqual(pick(conn({ state: 'invalid-address', base: '', reason: 'path' })),
    ['conn_state_invalid_address_title', 'opt_address_err_path']);
  assert.equal(C.copy(conn({ state: 'invalid-address', base: '', reason: 'whatever' })).detail, 'opt_address_err_invalid');
});

test('toast：连不上 / 密钥错按对象区分，解法在扩展设置页的才可点', () => {
  const f = (c, o) => { const r = C.failure({ ok: false, ...o, connection: c }); return r && [r.text, r.settings]; };
  assert.deepEqual(f(auto({ state: 'offline' })), ['conn_api_off', false]);
  assert.deepEqual(f(conn({ state: 'offline' })), ['conn_offline_remote', true]);
  assert.deepEqual(f(server({ state: 'offline', base: 'https://nas' })), ['conn_offline_https', true]);
  assert.deepEqual(f(auto({ state: 'unauthorized' })), ['conn_unauthorized', true]);
  assert.deepEqual(f(conn({ state: 'unauthorized' })), ['conn_unauthorized_manual', true]);
  assert.deepEqual(f(server({ state: 'unauthorized' })), ['conn_unauthorized_server', true]);
  assert.deepEqual(f(conn({ state: 'forbidden', reason: 'local-only' })), ['conn_forbidden', false]);
  assert.deepEqual(f(server({ state: 'forbidden' })), ['conn_unauthorized_server', true]);
  assert.deepEqual(f(auto({ state: 'no-response' })), ['conn_no_response', false]);
  assert.deepEqual(f(conn({ state: 'no-response' })), ['conn_no_response_remote', true]);
  assert.deepEqual(f(auto({ state: 'wrong-service' })), ['conn_wrong_service', true]);
  // 反向代理后面的服务端没开时代理回 502，也落在这个状态：地址是对的，不能说「连到了其他服务」。
  assert.deepEqual(f(conn({ state: 'wrong-service' })), ['conn_wrong_service_remote', true]);
  assert.deepEqual(f(server({ state: 'wrong-service' })), ['conn_wrong_service_remote', true]);
  assert.deepEqual(f(auto({ state: 'yomitan-conflict' })), ['conn_yomitan_conflict', false]);
  assert.deepEqual(f(conn({ state: 'invalid-address', base: '' })), ['conn_invalid_address', true]);
  assert.equal(C.failure({ ok: false }), null);
  assert.equal(C.failure(null), null);
});

test('连得上但这次请求失败：服务端没有的功能 / 越界码 / 5xx；其余交回调用方', () => {
  const f = (c, o) => { const r = C.failure({ ok: false, ...o, connection: c }); return r && r.text; };
  assert.equal(f(server({ state: 'connected' }), { status: 404 }), 'conn_feature_unavailable_server');
  assert.equal(f(server({ state: 'connected' }), { status: 405 }), 'conn_feature_unavailable_server');
  assert.equal(f(server({ state: 'connected' }), { status: 403, code: 'credential_scope' }), 'conn_feature_unavailable_server');
  assert.equal(f(server({ state: 'connected' }), { status: 503 }), 'conn_server_error');
  assert.equal(f(auto({ state: 'connected' }), { status: 500 }), 'conn_app_error', '不再报成「API 未开启」');
  assert.equal(f(auto({ state: 'connected' }), { status: 404 }), null);
  assert.equal(f(server({ state: 'connected' }), {}), null);
});

test('endpointMissing：404 / 405 / 越界码；别的 403 不算', () => {
  assert.equal(C.endpointMissing({ status: 404 }), true);
  assert.equal(C.endpointMissing({ status: 405 }), true);
  assert.equal(C.endpointMissing({ status: 403, code: 'credential_scope' }), true);
  assert.equal(C.endpointMissing({ status: 403 }), false);
  assert.equal(C.endpointMissing({ status: 500 }), false);
  assert.equal(C.endpointMissing(null), false);
});

test('remoteFailureText：本机 app 沿用功能自己的说明，别的对象换成诊断原因', () => {
  assert.equal(C.remoteFailureText({ status: 404, connection: auto({ state: 'connected' }) }, 'own'), 'own');
  assert.equal(C.remoteFailureText({ connection: auto({ state: 'offline' }) }, 'own'), 'own');
  assert.equal(C.remoteFailureText({ status: 404, connection: server({ state: 'connected' }) }, 'own'),
    'conn_feature_unavailable_server');
  assert.equal(C.remoteFailureText({ connection: conn({ state: 'offline' }) }, 'own'), 'conn_offline_remote');
  assert.equal(C.remoteFailureText(null, 'own'), 'own');
});

test('说给服务端用户的每一句都不提 app 的「本机服务」设置（中英文真字典）', () => {
  const cards = ['connected', 'unauthorized', 'forbidden', 'offline', 'no-response', 'wrong-service'];
  for (const [t, banned] of [[makeFushiT(), /本机服务|Fushi 设置|API 服务器/],
    [(k, p) => loadEn()[k].replace(/\{(\w+)\}/g, (_, n) => String((p || {})[n])), /Local services|Fushi Settings|Fushi API server/]]) {
    globalThis.fushiT = t;
    globalThis.FUSHI_CONNECTION = C;
    try {
      for (const base of ['http://192.168.1.5:38765', 'https://fushi.example.com']) {
        for (const state of cards) {
          const c = server({ state, base });
          const card = C.copy(c);
          assert.doesNotMatch(card.title + card.detail, banned, state);
          assert.doesNotMatch(card.title + card.detail, /\{\w+\}|undefined/, state);
          for (const status of [0, 401, 403, 404, 503]) {
            const resp = { ok: false, ...(status ? { status } : {}), data: null, connection: c };
            const f = C.failure(resp);
            if (f) assert.doesNotMatch(f.text, banned, state + status);
          }
        }
      }
      for (const status of [401, 404, 503]) {
        const state = status === 401 ? 'unauthorized' : 'connected';
        const o = fushiMineOutcome({ ok: false, status, data: null, connection: server({ state }) }, t);
        assert.doesNotMatch(o.notice, banned, 'mine ' + status);
      }
    } finally { delete globalThis.fushiT; delete globalThis.FUSHI_CONNECTION; }
  }
});

test('接受证书警告不够用：https 连不上的说明必须写明', () => {
  assert.match(loadEn().conn_state_offline_https_detail, /accepting the warning in a tab is not enough/);
  assert.match(makeFushiT()('conn_state_offline_https_detail'), /不够/);
});

test('页面 toast、字幕面板、侧边栏、对轴、收藏都用同一判据，不各写一份状态分支', () => {
  const src = (f) => fs.readFileSync(path.join(__dirname, f), 'utf8');
  for (const f of ['content.js', 'subtitle-panel.js']) {
    assert.match(src(f), /FUSHI_CONNECTION\.failure\(resp\)/, f);
  }
  for (const f of ['side-panel.js', 'subtitle-align.js', 'video-favorite.js', 'bridge-shim.js']) {
    assert.match(src(f), /FUSHI_CONNECTION\.remoteFailureText\(/, f);
  }
  for (const f of ['content.js', 'subtitle-panel.js', 'side-panel.js', 'bridge-shim.js', 'subtitle-align.js',
    'video-favorite.js', 'mine-outcome.js']) {
    assert.doesNotMatch(src(f), /['"]conn_(?!request_failed|api_off)\w+['"]/, f + ' 不直接挑连接文案');
  }
  const manifest = JSON.parse(src('manifest.json')).content_scripts[0].js;
  assert.ok(manifest.indexOf('connection-diagnostics.js') >= 0);
  assert.ok(manifest.indexOf('connection-diagnostics.js') < manifest.indexOf('content.js'));
  assert.match(src('side-panel.html'), /connection-diagnostics\.js/);
});
