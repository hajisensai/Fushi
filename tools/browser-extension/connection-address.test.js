// Fushi 地址解析（connection-address.js）：裸主机保持老行为，完整 http / https 地址可用，
// 带用户名、路径、其它协议的写法拒绝并给出错误码。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const A = require('./connection-address.js');

const AUTO = { defaultHost: '127.0.0.1', defaultPort: 19633 };
const base = (host, port) => {
  const r = A.resolve({ host, port, ...AUTO });
  return r.ok ? r.base : 'ERR ' + r.error;
};

test('已保存的老设置拼出来的地址与改动前逐字相同（http://host:port）', () => {
  assert.equal(base('', 0), 'http://127.0.0.1:19633');
  assert.equal(base(undefined, undefined), 'http://127.0.0.1:19633');
  assert.equal(base('localhost', 0), 'http://localhost:19633');
  assert.equal(base('192.168.1.5', 38765), 'http://192.168.1.5:38765');
  assert.equal(base('', 19700), 'http://127.0.0.1:19700');
  assert.equal(base('nas', 80), 'http://nas:80');
  assert.equal(base('nas', 443), 'http://nas:443');
});

test('完整地址：带端口用它，不带端口按协议取 80 / 443，不套自动配置的端口', () => {
  assert.equal(base('http://192.168.1.5:38765', 0), 'http://192.168.1.5:38765');
  assert.equal(base('https://fushi.example.com', 0), 'https://fushi.example.com');
  assert.equal(base('http://nas', 0), 'http://nas');
  assert.equal(base('https://fushi.example.com:8443', 0), 'https://fushi.example.com:8443');
  assert.equal(base('HTTPS://fushi.example.com:443', 0), 'https://fushi.example.com');
});

test('Port 栏填了就以它为准', () => {
  assert.equal(base('https://fushi.example.com', 8443), 'https://fushi.example.com:8443');
  assert.equal(base('http://nas:1000', 2000), 'http://nas:2000');
  assert.equal(base('nas:1000', '2000'), 'http://nas:2000');
});

test('host:port、结尾斜杠、首尾空白', () => {
  assert.equal(base('nas:38765', 0), 'http://nas:38765');
  assert.equal(base('  http://nas:38765/  ', 0), 'http://nas:38765');
  assert.equal(base('192.168.1.5/', 0), 'http://192.168.1.5:19633');
  assert.equal(base('https://fushi.example.com//', 0), 'https://fushi.example.com');
});

test('IPv6：裸地址补方括号，方括号写法可带端口', () => {
  assert.equal(base('::1', 0), 'http://[::1]:19633');
  assert.equal(base('fd00::5', 38765), 'http://[fd00::5]:38765');
  assert.equal(base('[::1]:38765', 0), 'http://[::1]:38765');
  assert.equal(base('https://[fd00::5]', 0), 'https://[fd00::5]');
});

test('拒绝：其它协议 / 用户名密码 / 路径 / 坏端口 / 不是主机', () => {
  assert.equal(base('ftp://nas', 0), 'ERR scheme');
  assert.equal(base('chrome-extension://abc', 0), 'ERR scheme');
  assert.equal(base('https://fushi:secret@nas', 0), 'ERR userinfo');
  assert.equal(base('fushi:secret@nas', 0), 'ERR userinfo');
  assert.equal(base('http://nas:38765/admin', 0), 'ERR path');
  assert.equal(base('nas/admin', 0), 'ERR path');
  assert.equal(base('http://nas/?token=x', 0), 'ERR path');
  assert.equal(base('http://nas\\share', 0), 'ERR path');
  assert.equal(base('nas:99999', 0), 'ERR port');
  assert.equal(base('nas:abc', 0), 'ERR port');
  assert.equal(base('nas', 70000), 'ERR port');
  assert.equal(base('http://', 0), 'ERR invalid');
  assert.equal(base('my nas', 0), 'ERR invalid');
  assert.equal(base('http://a b', 0), 'ERR invalid');
  assert.equal(base('::zz::', 0), 'ERR invalid');
});

test('hostPort / ownsPort：设置页据此查两处端口冲突，诊断据此判断端口归谁管', () => {
  const r = (host, port) => A.resolve({ host, port, ...AUTO });
  assert.deepEqual([r('nas', 0).hostPort, r('nas', 0).ownsPort], [null, false]);
  assert.deepEqual([r('nas:1', 0).hostPort, r('nas:1', 0).ownsPort], [1, true]);
  // 完整地址没写端口也定了端口：Port 栏里留着旧端口时要能查出冲突。
  assert.deepEqual([r('https://nas', 0).hostPort, r('https://nas', 0).ownsPort], [443, true]);
  assert.deepEqual([r('http://nas', 38765).hostPort, r('http://nas', 38765).ownsPort], [80, false]);
  assert.deepEqual([r('http://nas:1', 2).hostPort, r('http://nas:1', 2).ownsPort], [1, false]);
});

test('autoHost：只有自动配置的那台机器才算，自动配置的密钥据此决定发不发', () => {
  const auto = (host, defaultHost = '127.0.0.1') => A.resolve({ host, port: 0, defaultHost, defaultPort: 19633 }).autoHost;
  for (const host of ['', '127.0.0.1', '127.0.0.1:19700', 'localhost', 'LOCALHOST', 'http://localhost:19633', '::1', 'http://127.0.0.1/']) {
    assert.equal(auto(host), true, host);
  }
  for (const host of ['192.168.1.9', 'http://192.168.1.5:38765', 'https://fushi.example.com', '127.0.0.1.example.com', 'localhost.example.com', '127.evil.example']) {
    assert.equal(auto(host), false, host);
  }
  assert.equal(auto('NAS', 'nas'), true);
  assert.equal(auto('127.0.0.1', 'nas'), false);
});

test('portOf：443 / 80 时 URL.port 是空串，也要报出真实端口', () => {
  assert.equal(A.portOf('https://fushi.example.com'), 443);
  assert.equal(A.portOf('http://nas'), 80);
  assert.equal(A.portOf('http://nas:80'), 80);
  assert.equal(A.portOf('http://127.0.0.1:19633'), 19633);
  assert.equal(A.portOf(''), null);
});
