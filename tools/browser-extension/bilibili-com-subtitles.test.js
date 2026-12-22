// bilibili.com（大陆站）整条字幕轨自动读取：stream-bridge.js（主世界）旁路读播放器自己的
// `/x/player/(wbi/)v2` 响应 → subtitle-providers.js（隔离世界）入库。两份真脚本装进同一个 vm，
// 走真实的 postMessage 往返。响应形状取自真接口（未登录态），字幕清单条目按站点字段构造。
const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const A = require('./stream-bridge.js');

const read = (name) => fs.readFileSync(path.join(__dirname, name), 'utf8');
const flush = async () => { for (let i = 0; i < 12; i++) await new Promise((r) => setImmediate(r)); };

function playerJson({ bvid = 'BV1Este6wExx', cid = 1, subs = [], login = false } = {}) {
  return {
    code: 0, message: 'OK', ttl: 1,
    data: {
      bvid, cid, page_no: 1, need_login_subtitle: login,
      subtitle: { allow_submit: false, lan: '', lan_doc: '', subtitles: subs },
    },
  };
}
const zhTrack = (file) => ({
  id: 1, lan: 'zh-CN', lan_doc: '中文（中国）', subtitle_url: '//aisubtitle.hdslb.com/' + file,
});
const body = (text) => JSON.stringify({ body: [{ from: 1, to: 2.5, content: text }] });

function world(href, routes) {
  const url = new URL(href);
  const listeners = [];
  const fetched = [];
  const win = {
    addEventListener(type, fn) { if (type === 'message') listeners.push(fn); },
    postMessage(data) {
      const copy = JSON.parse(JSON.stringify(data));
      for (const fn of listeners.slice()) fn({ source: win, origin: win.origin, data: copy });
    },
    origin: url.origin,
    fetch(input) {
      const target = String(input && input.url ? input.url : input);
      fetched.push(target);
      const hit = Object.keys(routes).find((k) => target.includes(k));
      const text = hit === undefined ? '' : routes[hit];
      const response = {
        ok: hit !== undefined,
        status: hit === undefined ? 404 : 200,
        clone() { return response; },
        text: async () => text,
        json: async () => JSON.parse(text),
      };
      return Promise.resolve(response);
    },
  };
  class FakeXhr {
    constructor() { this.handlers = []; }
    addEventListener(type, fn) { if (type === 'load') this.handlers.push(fn); }
    open(_method, target) { this.url = target; }
    send() {
      const hit = Object.keys(routes).find((k) => this.url.includes(k));
      this.response = hit === undefined ? '' : routes[hit];
      this.handlers.forEach((fn) => fn.call(this));
    }
  }
  win.XMLHttpRequest = FakeXhr;
  const ctx = {
    window: win, self: win,
    location: { href, hostname: url.hostname, pathname: url.pathname, search: url.search },
    document: { querySelector: () => null, querySelectorAll: () => [], addEventListener() {} },
    fetch: (...args) => win.fetch(...args),
    setInterval: () => 0, clearInterval() {}, setTimeout: () => 0, clearTimeout() {},
    URL, WeakSet, console: { log() {}, warn() {} },
    MutationObserver: function () { return { observe() {}, disconnect() {} }; },
  };
  win.location = ctx.location;
  vm.createContext(ctx);
  vm.runInContext(read('stream-bridge.js'), ctx);
  const receive = () => {
    vm.runInContext(read('subtitle-adapters.js') + '\n' + read('subtitle-providers.js'), ctx);
  };
  return {
    ctx, win, fetched, receive,
    store: () => win.fushiEpisodeCues || {},
    texts: (key) => Array.from((win.fushiEpisodeCues || {})[key] || [], (c) => c.text),
  };
}

test('bilibiliComPlayerRequest：只认播放器 v2 接口', () => {
  assert.deepStrictEqual(
    A.bilibiliComPlayerRequest('https://api.bilibili.com/x/player/wbi/v2?aid=1&cid=2&ep_id=77&w_rid=x'),
    { epId: '77' });
  assert.deepStrictEqual(A.bilibiliComPlayerRequest('//api.bilibili.com/x/player/v2?cid=2'), { epId: '' });
  assert.strictEqual(A.bilibiliComPlayerRequest('https://api.bilibili.com/x/player/wbi/playurl?cid=2'), null);
  assert.strictEqual(A.bilibiliComPlayerRequest('https://evil.example/x/player/v2?cid=2'), null);
  assert.strictEqual(A.bilibiliComPlayerRequest(undefined), null);
});

test('bilibiliComEpisode：有字幕 / 没有字幕 / 要登录三种状态分开', () => {
  const ok = A.bilibiliComEpisode(playerJson({
    cid: 9,
    subs: [zhTrack('a.json'), { lan: 'ai-ja', lan_doc: '日本語（自動生成）', subtitle_url: 'http://x.hdslb.com/b.json' },
      { lan: 'ai-en', lan_doc: 'English', subtitle_url: '' }],
  }));
  assert.strictEqual(ok.status, 'ok');
  assert.strictEqual(ok.episode, '9');
  assert.deepStrictEqual(ok.tracks, [
    { label: '中文（中国）', languageCode: 'zh-CN', url: 'https://aisubtitle.hdslb.com/a.json', format: 'bbjson' },
    { label: '日本語（自動生成）', languageCode: 'ja', url: 'https://x.hdslb.com/b.json', format: 'bbjson' },
  ], '协议相对 / http 地址升 https；没有地址的轨不列');
  assert.strictEqual(A.bilibiliComEpisode(playerJson()).status, 'none');
  assert.strictEqual(A.bilibiliComEpisode(playerJson({ login: true })).status, 'login');
  assert.strictEqual(A.bilibiliComEpisode({ code: -400, message: '请求错误' }), null);
  assert.strictEqual(A.bilibiliComEpisode(null), null);
});

test('bilibiliComPaths：地址栏还是上一个视频时按响应自己的身份算路径', () => {
  assert.deepStrictEqual(A.bilibiliComPaths('/video/BV1Este6wExx/', { bvid: 'BV1Este6wExx' }), ['/video/BV1Este6wExx/']);
  assert.deepStrictEqual(A.bilibiliComPaths('/video/BV1Este6wExx', { bvid: 'BV1GJ411x7h7' }),
    ['/video/BV1GJ411x7h7/', '/video/BV1GJ411x7h7']);
  assert.deepStrictEqual(A.bilibiliComPaths('/bangumi/play/ss12', { bvid: 'BV1GJ411x7h7', epId: '34' }),
    ['/bangumi/play/ss12', '/bangumi/play/ep34']);
  assert.deepStrictEqual(A.bilibiliComPaths('/bangumi/play/ep33', { epId: '34' }), ['/bangumi/play/ep34']);
  assert.deepStrictEqual(A.bilibiliComPaths('/list/watchlater', { bvid: 'BV1GJ411x7h7' }), ['/list/watchlater']);
});

test('fetch 通道：播放器请求一发出，整条字幕轨就进字幕列表，站点拿到的响应不变', async () => {
  const w = world('https://www.bilibili.com/video/BV1Este6wExx?p=1', {
    '/x/player/wbi/v2': JSON.stringify(playerJson({ subs: [zhTrack('one.json')] })),
    'one.json': body('第一句'),
  });
  w.receive();
  const site = await (await w.win.fetch('https://api.bilibili.com/x/player/wbi/v2?cid=1')).json();
  assert.strictEqual(site.data.bvid, 'BV1Este6wExx');
  await flush();
  const key = 'www.bilibili.com/video/BV1Este6wExx|中文（中国）';
  assert.deepStrictEqual(JSON.parse(JSON.stringify(w.store()[key])), [{ startMs: 1000, endMs: 2500, text: '第一句' }]);
  assert.strictEqual(w.ctx.fushiVideoKey() + '|中文（中国）', key, 'key 与面板用的视频身份同一把');
  assert.strictEqual(w.win.fushiTrackLangCodes[key], 'zh-CN');
  assert.strictEqual(w.win.fushiSubtitleAvailability['www.bilibili.com/video/BV1Este6wExx'], 'ok');
});

test('XHR 通道 + 接收端晚于桥就绪：存档重放后同样入库', async () => {
  const w = world('https://www.bilibili.com/video/BV1Este6wExx', {
    '/x/player/v2': JSON.stringify(playerJson({ subs: [zhTrack('one.json')] })),
    'one.json': body('第一句'),
  });
  const xhr = new w.win.XMLHttpRequest();
  xhr.open('GET', 'https://api.bilibili.com/x/player/v2?cid=1');
  xhr.send();
  await flush();
  w.receive();
  assert.deepStrictEqual(w.texts('www.bilibili.com/video/BV1Este6wExx|中文（中国）'), ['第一句']);
});

test('换分 P：没有字幕的那一 P 不再显示上一 P 的字幕；切回来重新出现且不重复下载', async () => {
  const routes = {
    'cid=1': JSON.stringify(playerJson({ cid: 1, subs: [zhTrack('one.json')] })),
    'cid=2': JSON.stringify(playerJson({ cid: 2 })),
    'one.json': body('第一 P'),
  };
  const w = world('https://www.bilibili.com/video/BV1Este6wExx', routes);
  w.receive();
  const vid = 'www.bilibili.com/video/BV1Este6wExx';
  const key = vid + '|中文（中国）';
  const external = vid + '|ext:mine.srt';
  w.store()[external] = [{ startMs: 0, endMs: 1, text: '外挂' }];
  const play = async (cid) => {
    await w.win.fetch('https://api.bilibili.com/x/player/wbi/v2?cid=' + cid);
    await flush();
  };
  await play(1);
  assert.deepStrictEqual(w.texts(key), ['第一 P']);
  await play(2);
  assert.strictEqual(w.store()[key], undefined);
  assert.strictEqual(w.win.fushiSubtitleAvailability[vid], 'none');
  assert.deepStrictEqual(w.texts(external), ['外挂'], '用户自己的外挂轨不受影响');
  await play(1);
  assert.deepStrictEqual(w.texts(key), ['第一 P']);
  assert.strictEqual(w.fetched.filter((u) => u.includes('one.json')).length, 1);
});

test('要登录才给的字幕：如实标成 login，不额外请求任何接口', async () => {
  const w = world('https://www.bilibili.com/video/BV1Este6wExx', {
    '/x/player/wbi/v2': JSON.stringify(playerJson({ login: true })),
  });
  w.receive();
  await w.win.fetch('https://api.bilibili.com/x/player/wbi/v2?cid=1');
  await flush();
  assert.strictEqual(w.win.fushiSubtitleAvailability['www.bilibili.com/video/BV1Este6wExx'], 'login');
  assert.strictEqual(w.fetched.length, 1);
});
