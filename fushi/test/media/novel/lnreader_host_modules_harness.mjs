// Loads the real lnreader_libs.js + lnreader_host.js in node and loads plugins through the
// host's public `load`, the way the WebView does. Payload on stdin: { libs, host }.
// Exit codes: 0 = all checks passed, otherwise an assertion message on stderr.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const { libs, host } = JSON.parse(fs.readFileSync(0, 'utf8'));

let reply = { status: 200, url: '', body: '' };
globalThis.flutter_inappwebview = {
  callHandler: async (name) => {
    assert.equal(name, 'fushiLnFetch');
    return { status: reply.status, url: reply.url, headers: {}, body: btoa(reply.body) };
  },
};
vm.runInThisContext(libs, { filename: 'lnreader_libs.js' });
vm.runInThisContext(host, { filename: 'lnreader_host.js' });
const api = globalThis.__fushiLnReader;

// Every module the official plugin index requires (build output of lnreader-plugins v3.0.0).
const MODULES = [
  'cheerio', 'htmlparser2', 'dayjs', 'urlencode', '@libs/aes', '@libs/defaultCover',
  '@libs/fetch', '@libs/filterInputs', '@libs/isAbsoluteUrl', '@libs/novelStatus',
  '@libs/pluginError', '@libs/storage', '@libs/utils',
];
const source = (body) => `
  var e = require('@libs/pluginError'); var f = require('@libs/fetch');
  exports.default = { id: 'p', name: 'p', site: 'https://site.example/', version: '1.0.0',
    popularNovels: async function () { ${body} } };`;
api.load('modules', `${MODULES.map((m) => `if (!require('${m}')) throw new Error('${m}');`).join('\n')}${source('return [];')}`, null, 1);

async function thrown(body, response) {
  reply = { url: 'https://site.example/list', body: '', ...response };
  api.load('p', source(body), null, 1);
  try {
    await api.popular('p', 1, false, null);
  } catch (error) {
    return error;
  }
  return null;
}

const CHECK = `var r = await f.fetchApi('https://site.example/list'); e.checkResponse(r); return [];`;
assert.equal(await thrown(CHECK, { status: 200 }), null);
for (const [status, message] of [
  [401, 'Authentication required. Please log in via WebView.'],
  [403, 'Cloudflare is blocking requests. Try again later.'],
  [404, 'Content not found (404), it may have been removed from this source.'],
  [429, 'Too many requests (429). Please try again later.'],
  [500, 'Could not reach site (500), please try to open in webview.'],
]) {
  const error = await thrown(CHECK, { status });
  assert.equal(error.name, 'PluginError');
  assert.equal(error.status, status);
  assert.equal(error.message, message);
}
assert.equal(
  (await thrown(`var r = await f.fetchApi('https://site.example/list'); e.checkResponse(r, { notFoundCode: e.PluginError.NovelNotFound }); return [];`, { status: 404 })).code,
  'Novel not found (404), it may have been removed from this source.',
);
assert.equal(
  await thrown(`var r = await f.fetchApi('https://site.example/list'); e.checkResponse(r, { search: true }); return [];`, { status: 404 }),
  null,
);

const CHALLENGE = `var r = await f.fetchApi('https://site.example/list'); e.assertNoChallenge(await r.text(), 'https://site.example/list', r.url); return [];`;
const captcha = 'Captcha error, please open in webview';
assert.equal((await thrown(CHALLENGE, { status: 200, body: '<title>Just a moment...</title>' })).code, captcha);
assert.equal((await thrown(CHALLENGE, { status: 200, url: 'https://parked.example/', body: '<title>x</title>' })).code, captcha);
assert.equal(await thrown(CHALLENGE, { status: 200, url: 'https://www.site.org/list', body: '<title>List</title>' }), null);
assert.equal(
  (await thrown(CHALLENGE, { status: 200, url: 'https://play.google.com/store', body: '' })).code,
  'Invalid response from source.',
);
assert.equal(
  (await thrown(`try { throw e.httpError(429); } catch (x) { if (!e.isPluginError(x) || e.isPluginError(new Error('x'))) throw new Error('isPluginError'); } throw new Error('done');`, { status: 200 })).message,
  'done',
);
console.log('MODULES_OK');
