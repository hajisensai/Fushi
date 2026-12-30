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
  const response = {
    videoDetails: { videoId: id, lengthSeconds: '12' },
    captions: { playerCaptionsTracklistRenderer: { captionTracks: tracks } },
  };
  let clicks = 0, closes = 0, requests = 0;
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
  if (opts.opened) fill();
  let placeholder = opts.placeholder;
  const root = {
    querySelector(sel) {
      if (sel.includes('target-id')) return opts.hiddenOriginal ? {} : panel;
      if (sel.includes('visibility=')) {
        if (clicks && placeholder) { placeholder = false; return {}; }
        return opts.otherPanel ? {} : opts.opened || clicks ? panel : null;
      }
      if (sel.includes('transcript-section')) return { click() { clicks++; fill(); } };
    },
  };
  const player = {
    getPlayerResponse: () => response,
    getAudioTrack: () => ({ captionTracks: opts.twoAsr ? tracks : [track] }),
  };
  const listeners = [];
  const window = {
    __fushiWebVideoGlue: !opts.extension,
    postMessage: m => events.push(m),
    addEventListener(type, fn) { if (type === 'message') listeners.push(fn); },
  };
  if (opts.android) {
    window.ytcfg = { get: key => ({ INNERTUBE_API_KEY: 'k', INNERTUBE_CLIENT_NAME: 'WEB' })[key] };
  }
  const document = {
    addEventListener() {},
    querySelectorAll: () => step ? [menuSheet] : [],
    querySelector: s => s === '#movie_player' ? player : root,
  };
  const location = { pathname: '/watch', search: '?v=' + id, href: 'https://www.youtube.com/watch?v=' + id };
  vm.runInNewContext(bridge, {
    document, window, location, URL, URLSearchParams,
    setTimeout: fn => queueMicrotask(fn), setInterval() {},
    fetch: async (url) => {
      if (opts.android && String(url).includes('/youtubei/v1/player')) {
        const captionTracks = [{ ...track, baseUrl: 'https://www.youtube.com/api/timedtext?lang=ja&from=android' }];
        return { ok: true, json: async () => ({
          captions: { playerCaptionsTracklistRenderer: { captionTracks } },
        }) };
      }
      requests++;
      if (opts.android && String(url).includes('from=android')) {
        if (opts.android === 'empty') return { ok: true, json: async () => ({}) };
        const segs = [{ utf8: '前' }, { utf8: '後', tOffsetMs: 400 }];
        return { ok: true, json: async () => ({ events: [{ tStartMs: 1500, dDurationMs: 900, segs }] }) };
      }
      if (opts.runtimeEmpty) return { ok: true, json: async () => ({}) };
      if (!opts.ok) return { status: 429, ok: false };
      const events = [{ tStartMs: 1500, dDurationMs: 500, segs: [{ utf8: 'native' }] }];
      return { ok: true, json: async () => ({ events }) };
    },
  });
  if (opts.twoAsr) for (const fn of listeners) {
    fn({ source: window, data: { __fushiStream: 'fetchTrack', videoKey: 'yt-' + id, lang: labels[2] } });
  }
  return new Promise(resolve => setImmediate(() => resolve({
    changes, clicks, closes, requests, tracks: events.filter(x => x.__fushiStream === 'cues'),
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

test('运行态取空或 429 时先走 Android 来源，不点开面板且保留词级时间', async () => {
  for (const runtimeEmpty of [true, false]) {
    const r = await setup({ android: true, runtimeEmpty });
    assert.deepEqual([r.clicks, r.requests, r.tracks.length], [0, 2, 1]);
    assert.deepEqual(Array.from(r.tracks[0].cues[0].words, w => [w.offsetMs, w.text]), [[0, '前'], [400, '後']]);
  }
});

test('各路来源都取空后才读转写文稿，且只点开一次', async () => {
  const r = await setup({ android: 'empty', runtimeEmpty: true });
  assert.deepEqual([r.clicks, r.closes, r.tracks.length], [1, 1, 1]);
  assert.equal(r.tracks[0].cues[0].startMs, 2960);
});
