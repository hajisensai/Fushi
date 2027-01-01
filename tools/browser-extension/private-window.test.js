// 隐身窗口：用户在看哪一页（标题、网址、统计身份）不外带。
//
// 扩展发往 Fushi 的请求全部由 background.js 发出。本文件先把它们列全（新端点不登记就红），再用
// 隐身标签页的 sender 逐条发带「秘密」来源的消息，断言请求体里一个字都没有。页面侧（标题 / 网址
// 的取法、制卡队列）见 web-video-mine / mining-queue-persist / subtitle-adapters 三个测试。
const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const BACKGROUND = fs.readFileSync(path.join(__dirname, 'background.js'), 'utf8');
const ADAPTERS = fs.readFileSync(path.join(__dirname, 'subtitle-adapters.js'), 'utf8');
const STUDY = fs.readFileSync(path.join(__dirname, 'study-tracker.js'), 'utf8');
const flush = async () => { for (let i = 0; i < 10; i++) await new Promise((r) => setImmediate(r)); };

// 每个端点在隐身窗口里怎么办：
//   none     请求里没有任何「哪一页」的信息（只有词、设置、连接状态）；
//   stripped 平时会带，隐身时去掉；
//   blocked  隐身时整条不发（videoFavorite 只拦自动查状态，用户点收藏照发）；
//   needed   功能本身就要这份内容（字幕按视频 id 抓、识别这张截图），不含标题与网址。
const ENDPOINTS = {
  '/serverVersion': 'none',
  '/api/extension/status': 'none',
  '/api/extension/profiles': 'none',
  '/api/extension/fonts': 'none',
  '/api/extension/fonts/file': 'none',
  '/api/extension/fonts/download': 'none',
  '/api/extension/popup-size': 'none',
  '/api/extension/popup-settings': 'none',
  '/api/extension/favorite': 'none',
  '/api/lookup/audio': 'none',
  '/api/lookup/audio/list': 'none',
  '/api/lookup/lemmas': 'none',
  '/api/duplicate': 'none',
  '/api/anki/open': 'none',
  '/api/anki/matches': 'none',
  '/api/anki/note/open': 'none',
  '/api/anki/overwrite/undo': 'none',
  '/api/srs/term-status': 'none',
  '/api/srs/term-status-batch': 'none',
  '/api/srs/open': 'none',
  '/api/lookup/dictionary': 'stripped',
  '/api/mine/preview': 'none',
  '/api/mine': 'stripped',
  '/api/anki/overwrite': 'stripped',
  '/api/extension/study': 'blocked',
  '/api/extension/video-favorite': 'blocked',
  '/api/extension/site-cookies': 'blocked',
  '/api/youtube/captions': 'needed',
  '/api/ocr/image': 'needed',
  '/api/subtitle/parse': 'needed',
  '/api/subtitle/align': 'needed',
  '/api/subtitle/search': 'needed',
  '/api/subtitle/fetch': 'needed',
};

test('发往 Fushi 的端点全部登记了隐身窗口怎么办', () => {
  // 认路径字面量，不认 `base + '…'` 的写法：端点也会先存进表 / 变量再拼（fushiMineEndpoint、FUSHI_CARD_PATHS）。
  const used = new Set([...BACKGROUND.matchAll(/'(\/(?:api\/|serverVersion)[^'?]*)/g)].map((m) => m[1]));
  assert.deepStrictEqual([...used].sort(), Object.keys(ENDPOINTS).sort());
});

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
  const listeners = [];
  const updated = [];
  const over = (map) => new Proxy({}, { get: (_t, key) => (key in map ? map[key] : permissive()) });
  const sandbox = {
    console, importScripts() {},
    chrome: over({
      runtime: over({ onMessage: { addListener(fn) { listeners.push(fn); } } }),
      tabs: over({ onUpdated: { addListener(fn) { updated.push(fn); } } }),
    }),
    fetch: (url, init) => {
      posts.push({ path: new URL(String(url)).pathname, body: init && init.body ? JSON.parse(init.body) : null });
      return Promise.resolve({
        ok: true, status: 200, headers: { get: () => null },
        text: () => Promise.resolve('{"popupJson":"[]"}'),
        json: () => Promise.resolve({ result: 'success', video: false, sentences: [] }),
      });
    },
    setTimeout, clearTimeout, setInterval: () => 1, clearInterval,
    URL, TextEncoder, TextDecoder, performance, AbortController, AbortSignal: { timeout: () => null },
    crypto: require('node:crypto').webcrypto,
    btoa: (s) => Buffer.from(s, 'binary').toString('base64'),
    atob: (s) => Buffer.from(s, 'base64').toString('binary'),
  };
  sandbox.self = sandbox;
  // background 顶层 importScripts 装入的两个真实模块（这个壳不实现 importScripts）。
  sandbox.FUSHI_ADDRESS = require('./connection-address.js');
  sandbox.FUSHI_CONNECTION = require('./connection-diagnostics.js');
  vm.createContext(sandbox);
  vm.runInContext(BACKGROUND, sandbox, { filename: 'background.js' });
  return {
    posts, sandbox, updated,
    async send(msg, incognito) {
      const replies = [];
      const sender = { tab: { id: 7, incognito, url: 'https://secret.example/' } };
      for (const fn of listeners) fn(msg, sender, (r) => replies.push(r));
      await flush();
      return replies[0];
    },
    of: (p) => posts.filter((x) => x.path === p).map((x) => x.body),
  };
}

const SECRET = '秘密';
const STUDY_ID = { mediaKey: 'web:secret', title: SECRET };
const SOURCE = { documentTitle: SECRET, sourceUrl: 'https://secret.example/v' };
const SAMPLE = { type: 'studySample', sample: { ...STUDY_ID, positionMs: 1, playing: true } };
const LOOKUP = { type: 'lookup', term: '猫', record: true };
const MINE = { type: 'mine', fields: { expression: '猫' }, sentence: '猫だ', ...SOURCE };
const CLIP = { type: 'mineClip', fields: { expression: '猫' }, sentence: '猫だ', clipBase64: 'AAA', clipDurationMs: 9, ...SOURCE };
const FAVORITE = { type: 'videoFavorite', kind: 'video', url: 'https://secret.example/v', title: SECRET };

test('隐身标签页：统计样本不上报也不留身份；查词、制卡、剪辑、收藏状态都不带来源', async () => {
  const bg = loadBackground();
  assert.strictEqual((await bg.send(SAMPLE, true)).error, 'incognito');
  const overwrite = { ...MINE, overwriteNote: { noteId: 77, noteCollection: 'c' } };
  for (const msg of [LOOKUP, MINE, CLIP, overwrite, { ...FAVORITE, op: 'state' }]) await bg.send(msg, true);
  assert.deepStrictEqual(bg.of('/api/extension/study'), []);
  assert.deepStrictEqual(bg.of('/api/extension/video-favorite'), []);
  const [lookup] = bg.of('/api/lookup/dictionary');
  assert.strictEqual(lookup.term, '猫');
  assert.strictEqual(lookup.record, false, '不进查词历史');
  assert.strictEqual('study' in lookup, false);
  const mines = [...bg.of('/api/mine'), ...bg.of('/api/anki/overwrite')];
  assert.strictEqual(mines.length, 3, '新制、剪辑、覆写各一条');
  for (const body of mines) {
    assert.strictEqual(body.privateSource, true);
    for (const key of ['documentTitle', 'sourceUrl', 'study']) assert.strictEqual(key in body, false, key);
  }
  assert.ok(!/秘密|secret/.test(JSON.stringify(bg.posts)));
  await bg.send({ ...FAVORITE, op: 'toggle' }, true);
  assert.strictEqual(bg.of('/api/extension/video-favorite').length, 1, '用户点收藏是主动保存');
});

test('普通标签页照旧：统计上报，查词 / 制卡带来源与身份', async () => {
  const bg = loadBackground();
  for (const msg of [SAMPLE, LOOKUP, MINE, CLIP]) await bg.send(msg, false);
  assert.strictEqual(bg.of('/api/extension/study').length, 1);
  assert.deepStrictEqual(bg.of('/api/lookup/dictionary')[0].study, STUDY_ID);
  for (const body of bg.of('/api/mine')) {
    assert.strictEqual(body.documentTitle, SECRET);
    assert.strictEqual(body.sourceUrl, SOURCE.sourceUrl);
    assert.deepStrictEqual(body.study, STUDY_ID);
    assert.strictEqual('privateSource' in body, false);
  }
});

test('批量生成以队列项记下的来源为准，与此刻在哪个窗口无关', async () => {
  const bg = loadBackground();
  await bg.send({ ...CLIP, privateSource: true, study: STUDY_ID }, false);
  await bg.send({ ...CLIP, privateSource: false }, true);
  const [secret, normal] = bg.of('/api/mine');
  assert.strictEqual(secret.privateSource, true);
  assert.ok(!/秘密|secret/.test(JSON.stringify(secret)));
  assert.strictEqual(normal.documentTitle, SECRET);
  assert.strictEqual('privateSource' in normal, false);
});

test('YouTube / bilibili：隐身时另带站名，旧版 app 不会再按视频 id 查回标题', async () => {
  const bg = loadBackground();
  const item = { fields: { expression: '猫' }, youtubeId: 'v', startV: 1, endV: 2, study: STUDY_ID, sourceUrl: SOURCE.sourceUrl };
  await bg.sandbox.fushiMineYoutubeItem({ ...item, privateSource: true });
  await bg.sandbox.fushiMineYoutubeItem(item);
  await bg.send({ ...MINE, clipSourceKind: 'bilibili', clipSourceId: 'BV1' }, true);
  const [secret, normal, bilibili] = bg.of('/api/mine');
  assert.strictEqual(secret.privateSource, true);
  assert.strictEqual(secret.documentTitle, 'YouTube');
  assert.ok(!/秘密|secret/.test(JSON.stringify(secret)));
  assert.strictEqual('documentTitle' in normal, false, '普通窗口仍由服务端解析标题');
  assert.deepStrictEqual(normal.study, STUDY_ID);
  assert.strictEqual(bilibili.privateSource, true);
  assert.strictEqual(bilibili.documentTitle, 'bilibili');
});

test('隐身标签页加载完不触发站点 cookie 导出', () => {
  const bg = loadBackground();
  const seen = [];
  bg.sandbox.maybeExportSiteCookies = (url) => { seen.push(url); };
  for (const incognito of [true, false]) {
    for (const fn of bg.updated) fn(1, { status: 'complete' }, { url: 'https://a.example/' + incognito, incognito });
  }
  assert.deepStrictEqual(seen, ['https://a.example/false']);
});

test('study-tracker：隐身窗口里不追踪，没有样本也没有身份', () => {
  for (const incognito of [false, true]) {
    const sent = [];
    const video = {
      tagName: 'VIDEO', addEventListener() {}, removeEventListener() {}, paused: false, ended: false, isConnected: true, duration: 600, currentTime: 5, playbackRate: 1,
      getBoundingClientRect: () => ({ width: 800, height: 450 }),
    };
    const store = { studyTrackVideoCondition: 'always' };
    const sandbox = {
      console, setInterval: () => 1, clearInterval() {},
      FUSHI_SETTINGS_MANIFEST: require('./settings-manifest.js'),
      location: { hostname: 'secret.example', pathname: '/v' },
      window: { addEventListener() {} },
      document: { title: SECRET, addEventListener() {}, querySelectorAll: () => [video] },
      chrome: {
        extension: { inIncognitoContext: incognito },
        storage: { local: { get: (_k, cb) => { cb(store); } }, onChanged: { addListener() {} } },
        runtime: { sendMessage: (m) => { sent.push(m); } },
      },
    };
    vm.createContext(sandbox);
    vm.runInContext(ADAPTERS, sandbox);
    vm.runInContext(STUDY, sandbox);
    assert.strictEqual(sent.length > 0, !incognito);
    assert.strictEqual(sandbox.window.fushiStudyTracker.identity() === null, incognito);
  }
});
