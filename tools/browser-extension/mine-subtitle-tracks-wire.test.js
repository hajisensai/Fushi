// 拍板台 design-di6Ket2Np7-web-queue：制卡句时间窗内的主字幕原文随 /api/mine 的
// `subtitleTracks` 上 wire（app 渲染 `{primary-subtitle}`）。没有副字幕时不发 secondary。三条发送路（立即出卡 mine / Netflix 回放 mineClip / YouTube 批量）都只经
// background.js 的 fushiSubtitleTracksBody 拼；这里在 vm 里真跑 background.js 钉住 wire 形状。
const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const flush = async () => { for (let i = 0; i < 6; i++) await new Promise((r) => setImmediate(r)); };

function permissive() {
  return new Proxy(function () {}, {
    get(_t, key) {
      if (key === 'then' || key === Symbol.toPrimitive) return undefined;
      if (key === 'addListener' || key === 'removeListener') return function () {};
      return permissive();
    },
    apply() { return Promise.resolve({}); },
  });
}

function loadBackground() {
  const posts = [];
  const messageListeners = [];
  const chromeMock = new Proxy({}, {
    get(_t, key) {
      if (key === 'runtime') {
        return new Proxy({}, {
          get(_t2, k2) {
            if (k2 === 'onMessage') return { addListener(fn) { messageListeners.push(fn); } };
            return permissive();
          },
        });
      }
      return permissive();
    },
  });
  const sandbox = {
    chrome: chromeMock, console,
    fetch: (url, init) => {
      posts.push({ url, body: init && init.body ? JSON.parse(init.body) : null });
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve({ ok: true }) });
    },
    setTimeout, clearTimeout, setInterval: () => 1, clearInterval,
    URL, TextEncoder, TextDecoder, Promise, Date, Number, String, JSON, Array, Object, Math,
    performance, AbortController, Error, RegExp, Map, Set, Boolean, isNaN, parseInt, parseFloat,
    crypto: require('node:crypto').webcrypto,
    btoa: (s) => Buffer.from(s, 'binary').toString('base64'),
    atob: (s) => Buffer.from(s, 'base64').toString('binary'),
  };
  sandbox.self = sandbox;
  // background 顶层 importScripts 装入的两个真实模块（这个壳不实现 importScripts）。
  sandbox.FUSHI_ADDRESS = require('./connection-address.js');
  sandbox.FUSHI_CONNECTION = require('./connection-diagnostics.js');
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'background.js'), 'utf8'),
      sandbox, { filename: 'background.js' });
  return {
    sandbox,
    posts,
    send(msg) { for (const fn of messageListeners) fn(msg, {}, () => {}); },
  };
}

async function mineBody(msg) {
  const bg = loadBackground();
  bg.send(msg);
  await flush();
  const mine = bg.posts.filter((p) => String(p.url).endsWith('/api/mine'));
  assert.equal(mine.length, 1, '应当只发一次 /api/mine，实际 ' + mine.length);
  return mine[0].body;
}

const base = { fields: { expression: '走る' }, sentence: '彼は走る' };

test('立即出卡 mine：带主字幕原文时发 subtitleTracks.primary，没有就整键不发', async () => {
  const body = await mineBody(Object.assign({ type: 'mine', primarySubtitle: '彼は走る' }, base));
  assert.strictEqual(JSON.stringify(body.subtitleTracks), JSON.stringify({ primary: '彼は走る' }));
  const none = await mineBody(Object.assign({ type: 'mine' }, base));
  assert.ok(!('subtitleTracks' in none), '没有主字幕原文（普通网页）不发');
});

test('Netflix 回放 mineClip：入队冻结的主字幕原文原样上 wire；旧队列项（空串）不发', async () => {
  const clip = { type: 'mineClip', clipBase64: 'AAA', clipDurationMs: 4000 };
  const body = await mineBody(Object.assign({ primarySubtitle: '一行目\n二行目' }, clip, base));
  assert.strictEqual(body.subtitleTracks.primary, '一行目\n二行目');
  assert.ok(!('secondary' in body.subtitleTracks), '扩展没有副字幕流');
  const old = await mineBody(Object.assign({ primarySubtitle: '' }, clip, base));
  assert.ok(!('subtitleTracks' in old));
});

test('YouTube 批量 fushiMineYoutubeItem：队列项的主字幕原文上 wire', async () => {
  const bg = loadBackground();
  await bg.sandbox.fushiMineYoutubeItem({
    fields: base.fields, sentence: base.sentence, youtubeId: 'abc', startV: 1000, endV: 2000,
    primarySubtitle: '彼は走る',
  });
  const mine = bg.posts.filter((p) => String(p.url).endsWith('/api/mine'));
  assert.equal(mine.length, 1);
  assert.strictEqual(mine[0].body.subtitleTracks.primary, '彼は走る');
});

test('逐句字幕时间：三条发送路都放进 subtitleTracks.cues，空表不发', async () => {
  const cues = [{ text: '彼は走る', startMs: 1000, endMs: 2000 }];
  const bg = loadBackground();
  await bg.sandbox.fushiMineYoutubeItem({ ...base, youtubeId: 'abc', startV: 1, endV: 2, subtitleCues: cues });
  for (const body of [await mineBody({ ...base, type: 'mine', subtitleCues: cues }),
      await mineBody({ ...base, type: 'mineClip', clipBase64: 'AAA', clipDurationMs: 4000, subtitleCues: cues }),
      bg.posts.find(p => p.url.endsWith('/api/mine')).body]) {
    assert.strictEqual(JSON.stringify(body.subtitleTracks), JSON.stringify({ cues }));
  }
  assert.ok(!('subtitleTracks' in await mineBody({ ...base, type: 'mine', subtitleCues: [] })));
});

test('content.js：Netflix 回放把队列项的 primarySubtitle 带进 mineClip 消息', () => {
  const src = fs.readFileSync(path.join(__dirname, 'content.js'), 'utf8');
  assert.match(src, /primarySubtitle:\s*q\.primarySubtitle\s*\|\|\s*''/);
});

test('immediate, clip and YouTube carry the selected button and both subtitle tracks', async () => {
  const data = { fields: { miningOverrides: JSON.stringify({ miningButtonId: 'scheme:11' }) },
    primarySubtitle: '入口', secondarySubtitle: 'Entrance' };
  const bg = loadBackground();
  await bg.sandbox.fushiMineYoutubeItem({ ...data, youtubeId: 'abc', startV: 1, endV: 2 });
  for (const body of [await mineBody({ ...data, type: 'mine' }),
      await mineBody({ ...data, type: 'mineClip', clipBase64: 'AAA', clipDurationMs: 4000 }),
      bg.posts.find(p => p.url.endsWith('/api/mine')).body]) {
    assert.equal(body.miningButtonId, 'scheme:11');
    assert.equal(body.subtitleTracks.primary, '入口');
    assert.equal(body.subtitleTracks.secondary, 'Entrance');
  }
});
