// 模拟 YouTube 的单轨 ASR、转写面板和换片，不依赖网络。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const bridge = fs.readFileSync(__dirname + '/youtube-bridge.js', 'utf8');
const id = 'ABCDEFGHIJK';

function row(videoId, seconds, text) {
  return { macroMarkersPanelItemViewModel: {
    item: { timelineItemViewModel: {
      contentItems: [{ transcriptSegmentViewModel: { simpleText: text } }],
    } },
    onTap: { innertubeCommand: { watchEndpoint: { videoId, startTimeSeconds: seconds } } },
  } };
}

function setup(opts = {}) {
  const track = {
    baseUrl: 'https://www.youtube.com/api/timedtext?lang=ja' + (opts.translated ? '&tlang=en' : ''),
    languageCode: 'ja', kind: 'asr',
  };
  const tracks = opts.multiple ? [track, { ...track, languageCode: 'en' }] : [track];
  const response = {
    videoDetails: { videoId: id, lengthSeconds: '12' },
    captions: { playerCaptionsTracklistRenderer: { captionTracks: tracks } },
  };
  let clicks = 0, closes = 0, requests = 0;
  const events = [];
  const panel = {
    getAttribute: () => 'ENGAGEMENT_PANEL_VISIBILITY_EXPANDED',
    querySelector: () => ({ click() { closes++; } }),
  };
  function fill() {
    const entries = [row(opts.stale ? 'wrong' : id, 2.96, '前'), row(id, 6.05, '後')];
    panel.data = { content: { sectionListRenderer: {
      contents: [{ itemSectionRenderer: { contents: entries } }],
    } } };
  }
  if (opts.opened) fill();
  const root = {
    querySelector(sel) {
      if (sel.includes('target-id')) return panel;
      if (sel.includes('visibility=')) return opts.otherPanel ? {} : opts.opened ? panel : null;
      if (sel.includes('transcript-section')) return { click() { clicks++; fill(); } };
    },
  };
  const player = {
    getPlayerResponse: () => response,
    getAudioTrack: () => ({ captionTracks: [track] }),
  };
  const window = {
    __fushiWebVideoGlue: !opts.extension,
    postMessage: m => events.push(m),
    addEventListener() {},
  };
  const document = {
    addEventListener() {},
    querySelector: s => s === '#movie_player' ? player : root,
  };
  const location = { pathname: '/watch', search: '?v=' + id, href: 'https://www.youtube.com/watch?v=' + id };
  vm.runInNewContext(bridge, {
    document, window, location, URL, URLSearchParams,
    setTimeout: fn => queueMicrotask(fn), setInterval() {},
    fetch: async () => {
      requests++;
      if (!opts.ok) return { status: 429, ok: false };
      const events = [{ tStartMs: 1500, dDurationMs: 500, segs: [{ utf8: 'native' }] }];
      return { ok: true, json: async () => ({ events }) };
    },
  });
  return new Promise(resolve => setImmediate(() => resolve({
    clicks, closes, requests, tracks: events.filter(x => x.__fushiStream === 'cues'),
  })));
}

test('429 时单条自动字幕用转写文稿，保留小数时间并收起自己打开的面板', async () => {
  const r = await setup();
  assert.deepEqual([r.clicks, r.closes, r.requests, r.tracks.length], [1, 1, 1, 1]);
  const t = r.tracks[0];
  assert.equal(t.languageCode, 'ja');
  assert.equal(t.asr, true);
  assert.equal(t.cues[0].startMs, 2960);
  assert.equal(t.cues[0].endMs, 6050);
  assert.equal(t.cues[1].endMs, 12000);
});

test('不关闭用户打开的文稿，也不替换其它已打开的面板', async () => {
  const r = await setup({ opened: true });
  assert.deepEqual([r.clicks, r.closes, r.tracks.length], [0, 0, 1]);
  assert.equal((await setup({ otherPanel: true })).clicks, 0);
});

test('拒绝上一视频的文稿，多轨与翻译轨不自动套用文稿', async () => {
  assert.equal((await setup({ stale: true })).tracks.length, 0);
  assert.equal((await setup({ multiple: true })).clicks, 0);
  assert.equal((await setup({ translated: true })).clicks, 0);
});

test('普通扩展和正常返回的 JSON3 均不打开文稿', async () => {
  assert.equal((await setup({ extension: true })).clicks, 0);
  const r = await setup({ ok: true });
  assert.equal(r.clicks, 0);
  assert.equal(r.tracks[0].cues[0].text, 'native');
});
