// BUG-5652 守卫：按需取轨（fetchTrack）不能在 acquire() 的来源仲裁结束前下失败结论。
//
// 回归形状：acquire() 逐路回退（运行态 captionTracks → Android Innertube → player response），每一路
// 一拿到清单就先发 'tracks'。面板立刻把活动轨（占位）发 fetchTrack 来要，桥用**当时这一路**的轨去取——
// 运行态 URL 在缺 PO token 的环境（headless Chrome 实测）回空正文 → 发 cuesFailed → 面板弹
// 「字幕轨 英语 加载失败」；几秒后 Android 那一路取到整轨、覆盖层照常出字。这里用假 fetch 把
// Android 请求挂住，在窗口里发 fetchTrack，钉住「先等仲裁落定，再按最终来源取」，以及真失败仍要回执。
const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const SOURCE = fs.readFileSync(path.join(__dirname, 'youtube-bridge.js'), 'utf8');
const VID = 'vid';
const KEY = 'yt-' + VID;

function track(lang, label, src) {
  return {
    languageCode: lang,
    name: { simpleText: label },
    baseUrl: `https://www.youtube.com/api/timedtext?v=${VID}&lang=${lang}&src=${src}`,
  };
}

const JSON3 = {
  events: [
    { tStartMs: 0, dDurationMs: 1000, segs: [{ utf8: 'Trees are weird' }] },
    { tStartMs: 1000, dDurationMs: 1000, segs: [{ utf8: 'So trees came up' }] },
  ],
};

// opts.android: 'tracks'（Android 返回整份清单、轨能取到）/ 'none'（Android 没有字幕清单）。
// 运行态 captionTracks 的 URL 一律回空正文（headless 缺 PO token 的形态）。
function loadBridge(opts) {
  const posted = [];
  const fetches = [];
  const winListeners = {};
  let releaseAndroid;
  const androidGate = new Promise((resolve) => { releaseAndroid = resolve; });

  const player = {
    getVideoData() { return { video_id: VID }; },
    getAudioTrack() {
      return { captionTracks: [track('en', '英语', 'runtime'), track('ko', '韩语', 'runtime')] };
    },
  };
  const windowObject = {
    ytcfg: { get(key) { return key === 'INNERTUBE_API_KEY' ? 'FAKE_KEY' : 'en'; } },
    addEventListener(type, fn) { (winListeners[type] = winListeners[type] || []).push(fn); },
    postMessage(message) { posted.push(message); },
  };
  const sandbox = {
    window: windowObject,
    document: {
      querySelector(sel) { return sel === '#movie_player' ? player : null; },
      addEventListener() {},
    },
    location: {
      pathname: '/watch',
      search: '?v=' + VID,
      href: 'https://www.youtube.com/watch?v=' + VID,
    },
    URL, URLSearchParams, Date,
    setInterval() { return 1; },
    clearInterval() {},
    async fetch(url, init) {
      const u = String(url);
      fetches.push(u);
      if (init && init.method === 'POST') {
        await androidGate;
        if (opts.android === 'none') return { ok: false, status: 403 };
        return {
          ok: true,
          async json() {
            return { captions: { playerCaptionsTracklistRenderer: {
              captionTracks: [track('en', '英语', 'android'), track('ko', '韩语', 'android')],
            } } };
          },
        };
      }
      if (/src=runtime/.test(u)) return { ok: true, async json() { return {}; } };
      if (/src=android/.test(u)) return { ok: true, async json() { return JSON3; } };
      return { ok: false, status: 404 };
    },
  };
  windowObject.window = windowObject;
  vm.runInNewContext(SOURCE, sandbox, { filename: 'youtube-bridge.js' });

  const flush = async () => { for (let i = 0; i < 10; i++) await new Promise((r) => setImmediate(r)); };
  return {
    posted,
    fetches,
    flush,
    releaseAndroid,
    requestTrack(lang) {
      for (const fn of winListeners.message || []) {
        fn({ source: windowObject, data: { __fushiStream: 'fetchTrack', videoKey: KEY, lang } });
      }
    },
    of(kind, lang) { return posted.filter((m) => m.__fushiStream === kind && (!lang || m.lang === lang)); },
  };
}

test('运行态轨取空、Android 还在路上时按需取活动轨：不发 cuesFailed，等仲裁落定后交出整轨', async () => {
  const h = loadBridge({ android: 'tracks' });
  await h.flush();
  // 运行态这一路的清单已发（面板据此登记占位轨），急取回了空正文，acquire 正等 Android。
  assert.ok(h.of('tracks').length >= 1, '运行态清单应已发出');
  assert.strictEqual(h.of('cues').length, 0);

  h.requestTrack('英语');
  await h.flush();
  assert.deepStrictEqual(h.of('cuesFailed'), [], '来源仲裁没结束前不得回执失败（回归时这里是 no cues）');

  h.releaseAndroid();
  await h.flush();
  assert.deepStrictEqual(h.of('cuesFailed'), [], 'Android 取到了整轨，全程不得有失败回执');
  const cues = h.of('cues', '英语');
  assert.ok(cues.length >= 1, '活动轨的整轨 cue 必须送达');
  assert.strictEqual(cues[cues.length - 1].cues.length, 2);
});

test('非急取的轨在仲裁期间被选中：落定后用最终来源（Android）的轨去取，而不是已被放弃的运行态 URL', async () => {
  const h = loadBridge({ android: 'tracks' });
  await h.flush();
  h.requestTrack('韩语');
  await h.flush();
  assert.deepStrictEqual(h.of('cuesFailed'), []);
  h.releaseAndroid();
  await h.flush();
  assert.deepStrictEqual(h.of('cuesFailed'), []);
  assert.strictEqual(h.of('cues', '韩语').length, 1, '韩语整轨应由按需取轨送达');
  assert.ok(h.fetches.some((u) => /lang=ko&src=android/.test(u)), '应按 Android 来源的 URL 取韩语轨');
  assert.ok(!h.fetches.some((u) => /lang=ko&src=runtime/.test(u)), '不应再拿运行态 URL 去取');
});

test('三路都取不到时按需取轨仍明确回执失败（真失败照样提示）', async () => {
  const h = loadBridge({ android: 'none' });
  await h.flush();
  h.requestTrack('英语');
  await h.flush();
  assert.deepStrictEqual(h.of('cuesFailed'), [], '仲裁没结束前先不下结论');
  h.releaseAndroid();
  await h.flush();
  const failed = h.of('cuesFailed', '英语');
  assert.strictEqual(failed.length, 1, '来源都试完仍取空必须发 cuesFailed');
  assert.strictEqual(failed[0].err, 'no cues');
  assert.strictEqual(h.of('cues').length, 0);
});
