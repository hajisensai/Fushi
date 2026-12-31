const { test } = require('node:test');
const assert = require('node:assert/strict');

const api = require('./site-cookie-export.js');

// BUG-2480：漫画源登录「从浏览器导入」的纯函数契约。
test('parseImportRequest: only a well-formed cookieImport is accepted', () => {
  assert.deepEqual(
    api.parseImportRequest({ app: 'fushi', cookieImport: { host: 'BookWalker.jp ', nonce: 'n1' } }),
    { host: 'bookwalker.jp', nonce: 'n1' },
  );
  assert.equal(api.parseImportRequest({ app: 'fushi' }), null);
  assert.equal(api.parseImportRequest({ cookieImport: { host: '', nonce: 'n' } }), null);
  assert.equal(api.parseImportRequest({ cookieImport: { host: 'a.jp' } }), null);
  assert.equal(api.parseImportRequest(null), null);
});

test('hostBelongsTo: site host or any subdomain, never a lookalike suffix', () => {
  assert.equal(api.hostBelongsTo('bookwalker.jp', 'bookwalker.jp'), true);
  assert.equal(api.hostBelongsTo('member.bookwalker.jp', 'bookwalker.jp'), true);
  assert.equal(api.hostBelongsTo('notbookwalker.jp', 'bookwalker.jp'), false);
  assert.equal(api.hostBelongsTo('bookwalker.jp', 'member.bookwalker.jp'), false);
  assert.equal(api.hostBelongsTo(null, 'bookwalker.jp'), false);
});

test('hostOfUrl: http(s) only', () => {
  assert.equal(api.hostOfUrl('https://Member.BookWalker.jp/login'), 'member.bookwalker.jp');
  assert.equal(api.hostOfUrl('chrome://extensions'), null);
  assert.equal(api.hostOfUrl('not a url'), null);
});

test('toPayload: carries nonce/host and only the fields the app reads', () => {
  const payload = api.toPayload({ host: 'bookwalker.jp', nonce: 'n1' }, [
    { name: 's', value: 'v', domain: '.bookwalker.jp', path: '/', secure: true, httpOnly: true, hostOnly: false, expirationDate: 1800000000.5, storeId: '0' },
    { name: 'h', value: 'x', domain: 'member.bookwalker.jp', path: '/', secure: false, httpOnly: false, hostOnly: true, session: true },
  ]);
  assert.equal(payload.nonce, 'n1');
  assert.equal(payload.host, 'bookwalker.jp');
  assert.deepEqual(payload.cookies[0], {
    name: 's', value: 'v', domain: '.bookwalker.jp', path: '/', secure: true, httpOnly: true, hostOnly: false, expirationDate: 1800000000.5,
  });
  assert.equal(payload.cookies[1].expirationDate, null);
  assert.equal('storeId' in payload.cookies[0], false);
});

// 端到端（真 background）：状态回包处理里任何一步抛错都会被外层 catch 吞掉，用户只看到「导入没反应」。
test('background：登记的站点加载完成 → 取状态、读 cookie、回传给 app', async () => {
  const { permissive, runtimeMock, bootBackground } = require('./background-harness.test.js');
  const onUpdated = [];
  const posts = [];
  const chrome = new Proxy({}, {
    get(_t, key) {
      if (key === 'storage') {
        return {
          local: { get: async () => ({}), set: async () => {}, remove: async () => {} },
          onChanged: { addListener() {} },
        };
      }
      if (key === 'runtime') return runtimeMock([]);
      if (key === 'tabs') return { onUpdated: { addListener(fn) { onUpdated.push(fn); } }, query: async () => [] };
      if (key === 'cookies') return { getAll: async () => [{ name: 'sid', value: 'v', domain: '.example.com', path: '/' }] };
      return permissive();
    },
  });
  bootBackground({
    chrome,
    fetch: async (url, init) => {
      const path = new URL(String(url)).pathname;
      if (path === '/api/extension/site-cookies') posts.push(JSON.parse(init.body));
      const body = { app: 'fushi', ready: true, cookieImport: { host: 'example.com', nonce: 'n1' } };
      return { ok: true, status: 200, headers: { get: () => null }, json: async () => body, text: async () => JSON.stringify(body) };
    },
    defaultsSource: "self.FUSHI_DEFAULTS = { host: '127.0.0.1', port: 19633, token: 'k' };",
  });
  for (const fn of onUpdated) fn(1, { status: 'complete' }, { url: 'https://www.example.com/' });
  for (let i = 0; i < 30 && !posts.length; i++) await new Promise((r) => setTimeout(r, 0));
  assert.equal(posts.length, 1);
  assert.equal(posts[0].nonce, 'n1');
});
