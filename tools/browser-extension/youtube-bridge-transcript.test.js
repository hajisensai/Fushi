// 模拟 YouTube 的单轨和多轨 ASR、转写面板和换片，不依赖网络。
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
  const labels = ['日语', '日语 (自动生成)', '英语'];
  const changes = [];
  let selected = opts.selected ?? 2, step = 0;
  if (opts.menu) {
    track.name = { runs: [{ text: labels[1] }] };
    tracks.push({ languageCode: 'ja', name: { simpleText: labels[0] } },
      { languageCode: 'en', name: { simpleText: labels[2] } });
    if (opts.duplicate) tracks.push({ ...track });
  }
  if (opts.twoAsr) {
    labels[2] = '英语 (自动生成)';
    tracks[2] = { ...track, languageCode: 'en', name: { simpleText: labels[2] },
      baseUrl: 'https://www.youtube.com/api/timedtext?lang=en' };
  }
  // 日语自动轨 + 英语人工轨，两条都有自己的 timedtext 地址，运行态与播放器响应一致。
  if (opts.manual) {
    track.name = { simpleText: labels[1] };
    tracks.push({ languageCode: 'en', name: { simpleText: labels[2] },
      baseUrl: 'https://www.youtube.com/api/timedtext?lang=en' });
  }
  if (opts.manualOnly) tracks.shift();
  const response = {
    videoDetails: { videoId: id, lengthSeconds: '12' },
    captions: { playerCaptionsTracklistRenderer: { captionTracks: tracks } },
  };
  let clicks = 0, closes = 0, now = 1000000;
  const urls = [], held = [];
  const events = [];
  const panel = {
    getAttribute: () => 'ENGAGEMENT_PANEL_VISIBILITY_EXPANDED',
    isConnected: true,
    querySelector: sel => sel === 'transcript-segment-view-model' ? true : ({ click() { if (sel.includes('action-button')) step = 1; else closes++; } }),
  };
  const sheet = content => ({ showSheetCommand: { panelLoadingStrategy: {
    inlineContent: { sheetViewModel: { content } },
  } } });
  const menuSheet = {
    offsetHeight: 100,
    querySelector: () => ({ textContent: '语言' + labels[selected], click() { step = 2; } }),
    querySelectorAll: () => labels.map((textContent, i) => ({
      textContent, querySelector: () => i === selected,
      click() {
        changes.push(i);
        step = 0;
        selected = i;
        const before = panel.data.content;
        fill();
        if (opts.stuck) panel.data.content = before;
      },
    })),
  };
  function fill() {
    const entries = [row(opts.stale ? 'wrong' : id, 2.96, opts.menu ? labels[selected] : '前'), row(id, 6.05, '後')];
    panel.data = { content: { sectionListRenderer: {
      contents: [{ itemSectionRenderer: { contents: entries } }],
    } } };
    if (!opts.menu || opts.noMenu) return;
    const listItems = labels.map((content, i) => ({
      listItemViewModel: { title: { content }, isSelected: i === selected },
    }));
    const settingsItems = [{ listItemViewModel: {
      selectionText: { content: labels[selected] },
      rendererContext: { commandContext: { onTap: {
        innertubeCommand: sheet({ listViewModel: { listItems } }),
      } } },
    } }];
    panel.data.header = { engagementPanelTitleHeaderRenderer: { actionButton: {
      buttonRenderer: { command: sheet({ transcriptSettingsViewModel: { settingsItems } }) },
    } } };
  }
  // 点击后展开、但一直没渲染出分段的面板。
  let blankOpen = false;
  const blank = {
    getAttribute: () => 'ENGAGEMENT_PANEL_VISIBILITY_' + (blankOpen ? 'EXPANDED' : 'HIDDEN'),
    querySelector: sel => sel.includes('visibility-button') ? { click() { closes++; blankOpen = false; } } : null,
  };
  const hidden = { getAttribute: () => 'ENGAGEMENT_PANEL_VISIBILITY_HIDDEN', querySelector: () => null };
  if (opts.opened) fill();
  let placeholder = opts.placeholder;
  const root = {
    querySelector(sel) {
      if (sel.includes('target-id')) return opts.hiddenOriginal ? hidden : panel;
      if (sel.includes('visibility=')) {
        if (opts.blank) return blankOpen ? blank : null;
        if (clicks && placeholder) { placeholder = false; return {}; }
        return opts.otherPanel ? {} : opts.opened || clicks ? panel : null;
      }
      if (sel.includes('transcript-section')) return { click() { clicks++; blankOpen = true; fill(); } };
    },
  };
  const player = {
    getPlayerResponse: () => response,
    getAudioTrack: () => ({ captionTracks: opts.twoAsr || opts.manual ? tracks : [track] }),
  };
  const listeners = [];
  const window = {
    __fushiWebVideoGlue: !opts.extension,
    postMessage: m => events.push(m),
    addEventListener(type, fn) { if (type === 'message') listeners.push(fn); },
  };
  if (opts.android) window.ytcfg = { get: key => key === 'INNERTUBE_API_KEY' ? 'KEY' : 'WEB' };
  const document = {
    addEventListener() {},
    querySelectorAll: () => step ? [menuSheet] : [],
    querySelector: s => s === '#movie_player' ? player : root,
  };
  const location = { pathname: '/watch', search: '?v=' + id, href: 'https://www.youtube.com/watch?v=' + id };
  const timers = [];
  // opts.respond(url) → 'ok' / 'empty' / 429；默认一律 429（opts.ok 时一律正常）。
  const respond = opts.respond || (() => opts.ok ? 'ok' : 429);
  vm.runInNewContext(bridge, {
    document, window, location, URL, URLSearchParams, Date: { now: () => now },
    setTimeout: fn => opts.hold ? held.push(fn) : queueMicrotask(fn),
    setInterval: fn => timers.push(fn),
    fetch: async (url, init) => {
      if (init.method === 'POST') {
        const captionTracks = tracks.map(t => ({ ...t, baseUrl: t.baseUrl + '&src=android' }));
        return { ok: true, json: async () => ({
          captions: { playerCaptionsTracklistRenderer: { captionTracks } },
        }) };
      }
      urls.push(url);
      const result = respond(url);
      if (result === 429) return { status: 429, ok: false, headers: { get: () => opts.retryAfter ?? null } };
      const text = url.includes('src=android') ? 'android' : 'native';
      const events = result === 'ok' ? [{ tStartMs: 1500, dDurationMs: 500, segs: opts.segs || [{ utf8: text }] }] : [];
      return { ok: true, json: async () => ({ events }) };
    },
  });
  const select = lang => {
    for (const fn of listeners) fn({ source: window, data: { __fushiStream: 'fetchTrack', videoKey: 'yt-' + id, lang } });
  };
  if (opts.twoAsr) select(labels[2]);
  const settled = () => new Promise(resolve => setImmediate(() => resolve({
    changes, clicks, closes, requests: urls.length, urls,
    tracks: events.filter(x => x.__fushiStream === 'cues'),
    failed: events.filter(x => x.__fushiStream === 'cuesFailed'),
    select(lang) { select(lang); return settled(); },
    advance(ms) { now += ms; for (const fn of timers) fn(); return settled(); },
    release() { opts.hold = false; held.splice(0).forEach(fn => fn()); return settled(); },
  })));
  return settled();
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

test('拒绝上一视频的文稿，缺少名称的多轨与翻译轨不自动套用文稿', async () => {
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

test('多轨从英语或同语言人工稿切到日语自动字幕，再恢复原选择', async () => {
  for (const selected of [0, 2]) {
    const r = await setup({ menu: true, selected, opened: true });
    assert.deepEqual(r.changes, [1, selected]);
    assert.equal(r.tracks[0].cues[0].text, '日语 (自动生成)');
    assert.equal(r.closes, 0);
  }
});

test('已选中对应自动字幕时直接读取，不操作菜单', async () => {
  const r = await setup({ menu: true, selected: 1 });
  assert.deepEqual(r.changes, []);
  assert.equal(r.tracks.length, 1);
  assert.equal(r.closes, 1);
});

test('同语言自动轨有歧义或只有菜单更新时不发布旧字幕', async () => {
  assert.equal((await setup({ menu: true, duplicate: true })).clicks, 0);
  assert.equal((await setup({ menu: true, stuck: true })).tracks.length, 0);
});

test('打开时先出现临时占位面板，等文稿加载后再切轨', async () => {
  const r = await setup({ menu: true, placeholder: true });
  assert.deepEqual(r.changes, [1, 2]);
  assert.deepEqual([r.clicks, r.closes, r.tracks.length], [1, 1, 1]);
});

test('站点保留隐藏面板时，从无 target-id 的活动文稿切轨', async () => {
  const r = await setup({ menu: true, hiddenOriginal: true });
  assert.deepEqual(r.changes, [1, 2]);
  assert.equal(r.tracks[0].cues[0].text, '日语 (自动生成)');
  assert.equal(r.closes, 1);
});

test('同一视频的日英自动轨不会共享另一语言的读取结果', async () => {
  const r = await setup({ menu: true, twoAsr: true, opened: true });
  assert.deepEqual(r.tracks.map(t => [t.languageCode, t.cues[0].text]), [
    ['ja', '日语 (自动生成)'], ['en', '英语 (自动生成)'],
  ]);
});

test('合并面板没有语言选项时不把默认稿当作目标轨', async () => {
  const r = await setup({ menu: true, noMenu: true, hiddenOriginal: true });
  assert.deepEqual([r.closes, r.tracks.length], [1, 0]);
});

test('运行态字幕取空而 Android 有字幕时，直接用 Android 的 JSON3，不点开文稿', async () => {
  const r = await setup({ android: true, respond: url => url.includes('src=android') ? 'ok' : 'empty' });
  assert.equal(r.clicks, 0);
  assert.deepEqual(r.tracks.map(t => t.cues[0].text), ['android']);
});

test('运行态取空或 429 时用 Android 的 JSON3，词级时间照样保留', async () => {
  for (const runtime of ['empty', 429]) {
    const r = await setup({
      android: true,
      segs: [{ utf8: '前' }, { utf8: '後', tOffsetMs: 400 }],
      respond: url => url.includes('src=android') ? 'ok' : runtime,
    });
    assert.deepEqual([r.clicks, r.requests, r.tracks.length], [0, 2, 1]);
    assert.deepEqual(Array.from(r.tracks[0].cues[0].words, w => [w.offsetMs, w.text]), [[0, '前'], [400, '後']]);
  }
});

test('所有来源的 JSON3 都取空后才点开一次文稿', async () => {
  const r = await setup({ android: true, respond: () => 'empty' });
  assert.ok(r.urls.some(url => url.includes('src=android')));
  assert.deepEqual([r.clicks, r.closes, r.tracks.length], [1, 1, 1]);
  assert.equal(r.tracks[0].cues[0].text, '前');
});

test('读取文稿期间点选人工轨立即取轨，不等文稿读完；轮询也不重入', async () => {
  let r = await setup({ manual: true, blank: true, hold: true, respond: url => url.includes('lang=en') ? 'ok' : 'empty' });
  assert.equal(r.clicks, 1);
  const before = r.requests;
  r = await r.advance(60000);
  assert.equal(r.requests, before);
  r = await r.select('英语');
  assert.deepEqual(r.tracks.map(t => t.languageCode), ['en']);
  assert.equal(r.failed.length, 0);
  assert.equal((await r.release()).closes, 1);
});

test('自动轨 429 后点选人工轨仍会请求并显示', async () => {
  let r = await setup({ manual: true, otherPanel: true, retryAfter: '3600', respond: url => url.includes('lang=en') ? 'ok' : 429 });
  assert.equal(r.tracks.length, 0);
  r = await r.select('英语');
  assert.deepEqual(r.tracks.map(t => t.languageCode), ['en']);
  assert.equal(r.failed.length, 0);
});

test('只有人工轨且运行态 429 时，仍请求 Android 的字幕地址', async () => {
  const r = await setup({ manual: true, manualOnly: true, android: true, respond: url => url.includes('src=android') ? 'ok' : 429 });
  assert.deepEqual(r.tracks.map(t => t.cues[0].text), ['android']);
  assert.equal(r.clicks, 0);
});

test('返回过 429 的地址在 Retry-After 到期前不再请求，到期后恢复', async () => {
  let r = await setup({ otherPanel: true, retryAfter: '90' });
  assert.equal(r.requests, 1);
  r = await r.select('ja (自动)');
  assert.deepEqual([r.requests, r.failed.length], [1, 1]);
  r = await r.advance(89000);
  assert.equal(r.requests, 1);
  r = await r.advance(4000);
  assert.equal(r.requests, 2);
});

test('自己打开的面板始终没有分段时也收起', async () => {
  const r = await setup({ hiddenOriginal: true, blank: true });
  assert.deepEqual([r.clicks, r.closes, r.tracks.length], [1, 1, 0]);
});
