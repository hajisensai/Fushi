// 页面媒体分片留存（youtube-media-tap.js）：YouTube 判 bot 时服务端取不到流，制卡改用页面播放器
// 已经拿到的分片。这里断言：任意大小的喂入都能切出完整分片且时间正确、复位后不拼错位字节、
// 有缺口 / 跨画质时宁可不给、超限先丢离播放点最远的、hook 不改变页面自己的调用结果。
const { test } = require('node:test');
const assert = require('node:assert');
const { StreamCutter, SourceStore, install } = require('./youtube-media-tap.js');

const cat = (...a) => Uint8Array.from(a.flatMap((x) => (typeof x === 'number' ? [x] : [...x])));
const be = (v, n) => Array.from({ length: n }, (_, i) => Math.floor(v / 2 ** (8 * (n - 1 - i))) % 256);
const box = (type, ...body) => { const b = cat(...body); return cat(be(b.length + 8, 4), Buffer.from(type), b); };
const el = (id, ...body) => { const b = cat(...body); return cat(id, 0x10 | (b.length >> 24), be(b.length % 2 ** 24, 3), b); };

const TIMESCALE = 1000;
const mp4Init = (tag = 0) => cat(
  box('ftyp', [tag]),
  box('moov',
    box('trak', box('mdia', box('mdhd', be(0, 12), be(TIMESCALE, 4), be(0, 8)))),
    box('mvex', box('trex', be(0, 4), be(1, 4), be(1, 4), be(40, 4), be(0, 8)))));
// 每片 50 帧 × 40ms = 2 秒。
const mp4Seg = (startMs, fill = 7) => cat(
  box('moof', box('traf',
    box('tfhd', be(0x020000, 4), be(1, 4)),
    box('tfdt', be(0x01000000, 4), be(startMs, 8)),
    box('trun', be(0, 4), be(50, 4)))),
  box('mdat', new Array(300).fill(fill)));
const webmInit = () => cat(
  el([0x1a, 0x45, 0xdf, 0xa3], [1]),
  [0x18, 0x53, 0x80, 0x67, 0x10, 0x20, 0, 0],
  el([0x15, 0x49, 0xa9, 0x66], el([0x2a, 0xd7, 0xb1], be(1000000, 3))),
  el([0x16, 0x54, 0xae, 0x6b], [9, 9]));
const webmSeg = (startMs) => el([0x1f, 0x43, 0xb6, 0x75],
  el([0xe7], be(startMs, 4)),
  ...Array.from({ length: 100 }, (_, i) => el([0xa3], [0x81], be(i * 20, 2), [0x80, 1, 2])));

function cut(mime, bytes, step) {
  const out = [];
  const c = new StreamCutter(mime, (s) => out.push(s));
  for (let i = 0; i < bytes.length; i += step) c.push(bytes.slice(i, i + step));
  return { out, c };
}
const times = (segs) => segs.map((s) => [s.start, s.end].map((x) => Math.round(x * 1000)));

test('fMP4 / WebM 按任意块大小喂入都切出同样的完整分片', () => {
  const mp4 = cat(mp4Init(), box('sidx', [0, 0]), mp4Seg(4000), mp4Seg(6000));
  const webm = cat(webmInit(), webmSeg(4000), webmSeg(6000));
  for (const step of [1, 7, 100, 1 << 20]) {
    const a = cut('video/mp4; codecs="av01"', mp4, step).out;
    assert.deepStrictEqual(times(a), [[4000, 6000], [6000, 8000]], 'mp4 step ' + step);
    assert.deepStrictEqual(Buffer.from(a[0].bytes), Buffer.from(mp4Seg(4000)));
    assert.deepStrictEqual(Buffer.from(a[0].init), Buffer.from(mp4Init()));
    const b = cut('audio/webm; codecs="opus"', webm, step).out;
    assert.deepStrictEqual(times(b), [[4000, 6000], [6000, 8000]], 'webm step ' + step);
    assert.deepStrictEqual(Buffer.from(b[1].bytes), Buffer.from(webmSeg(6000)));
  }
});

test('seek（abort）丢掉半截分片，之后从新分片继续', () => {
  const { out, c } = cut('video/mp4', cat(mp4Init(), mp4Seg(0).slice(0, 200)), 64);
  assert.strictEqual(out.length, 0);
  c.reset();
  c.push(mp4Seg(60000));
  assert.deepStrictEqual(times(out), [[60000, 62000]]);
});

function store(videoStarts, audioStarts, videoInit) {
  const s = new SourceStore();
  const vi = mp4Init();
  const ai = webmInit();
  for (const t of videoStarts) {
    s.add('video', { init: videoInit ? videoInit(t) : vi, start: t, end: t + 2, bytes: new Uint8Array(10) });
  }
  for (const t of audioStarts) s.add('audio', { init: ai, start: t, end: t + 2, bytes: new Uint8Array(5) });
  return s;
}

test('覆盖才给；缺口、缺一条轨、句中换画质都不给半份', () => {
  const ok = store([0, 2, 4], [1, 3, 5]).clip(2500, 4500, 100);
  assert.strictEqual(ok.mediaStartMs, 1000); // 音轨那片起得更早
  assert.strictEqual(ok.video.length, mp4Init().length + 20);
  assert.strictEqual(store([0, 4], [0, 2, 4]).clip(1000, 5000, 100), null);
  assert.strictEqual(store([0, 2, 4], []).clip(1000, 5000, 100), null);
  const low = mp4Init(1);
  const high = mp4Init(2);
  assert.strictEqual(store([0, 2, 4], [0, 2, 4], (t) => (t < 2 ? low : high)).clip(1000, 5000, 100), null);
  // 句尾边距越过片尾：到片尾为止就算覆盖。
  assert.ok(store([0, 2], [0, 2]).clip(3000, 4200, 4));
});

test('超过上限先丢离播放点最远的', () => {
  const s = store([0, 2, 4, 100], [0, 2, 4, 100]);
  s.evict(3, 45);
  assert.deepStrictEqual(s.tracks.video.map((x) => x.start), [0, 2, 4]);
  assert.deepStrictEqual(s.tracks.audio.map((x) => x.start), [0, 2, 4]);
});

test('挂到页面上：透传 append，按视频 id 应答，广告中不给', () => {
  class SourceBuffer { constructor() { this.timestampOffset = 0; } appendBuffer(d) { this.last = d; return 'r'; } abort() {} changeType() {} }
  class MediaSource { addSourceBuffer() { return new SourceBuffer(); } }
  const URLMock = { createObjectURL: () => 'blob:1' };
  const listeners = [];
  const posted = [];
  const video = { currentSrc: 'blob:1', currentTime: 1, duration: 100 };
  let ad = false;
  const player = { classList: { contains: () => ad }, getVideoData: () => ({ video_id: 'vid' }) };
  const win = {
    MediaSource, SourceBuffer, URL: URLMock,
    location: { origin: 'https://www.youtube.com' },
    document: { querySelector: (q) => (/video/.test(q) ? video : player) },
    addEventListener: (_t, fn) => listeners.push(fn),
    postMessage: (m, target) => { assert.strictEqual(target, '/'); posted.push(m); },
  };
  install(win);
  const ms = new win.MediaSource();
  win.URL.createObjectURL(ms);
  const v = ms.addSourceBuffer('video/mp4');
  const a = ms.addSourceBuffer('audio/webm');
  const data = cat(mp4Init(), mp4Seg(0), mp4Seg(2000));
  assert.strictEqual(v.appendBuffer(data), 'r');
  assert.strictEqual(v.last, data);
  a.appendBuffer(cat(webmInit(), webmSeg(0), webmSeg(2000)).buffer);
  const ask = (videoId) => {
    listeners[0]({ source: win, origin: win.location.origin, data: { __fushiYoutubeMedia: 'request', id: 'q', videoId, windows: [{ key: 'k', startMs: 500, endMs: 3000 }, { key: 'far', startMs: 50000, endMs: 51000 }] } });
    return posted.pop().clips.map((c) => c.key);
  };
  assert.deepStrictEqual(ask('vid'), ['k']);
  assert.deepStrictEqual(ask('other'), []);
  ad = true;
  assert.deepStrictEqual(ask('vid'), []);
});

// Safari：ManagedMediaSource / ManagedSourceBuffer 继承普通版；iPhone 上普通版不暴露给页面。
for (const exposed of [true, false]) {
  test(`ManagedMediaSource 继承 MediaSource（父类${exposed ? '' : '不'}暴露）：每块数据只喂一遍`, () => {
    class SourceBuffer { constructor() { this.timestampOffset = 0; } appendBuffer() {} abort() {} changeType() {} }
    class MediaSource { addSourceBuffer() { return new ManagedSourceBuffer(); } }
    class ManagedSourceBuffer extends SourceBuffer {}
    class ManagedMediaSource extends MediaSource {}
    const listeners = [];
    const posted = [];
    const video = { srcObject: null, currentSrc: '', currentTime: 1, duration: 100 };
    const player = { classList: { contains: () => false }, getVideoData: () => ({ video_id: 'vid' }) };
    const win = {
      ManagedMediaSource, ManagedSourceBuffer, ...(exposed ? { MediaSource, SourceBuffer } : {}),
      URL: { createObjectURL: () => 'blob:1' }, location: { origin: 'https://www.youtube.com' },
      document: { querySelector: (q) => (/video/.test(q) ? video : player) },
      addEventListener: (_t, fn) => listeners.push(fn),
      postMessage: (m) => posted.push(m),
    };
    install(win);
    const ms = new ManagedMediaSource();
    video.srcObject = ms;
    const v = ms.addSourceBuffer('video/mp4');
    const a = ms.addSourceBuffer('audio/webm');
    // 分块喂：包两层时每半块都会重复一次，切片就错位了。
    for (const [sb, d] of [[v, cat(mp4Init(), mp4Seg(0), mp4Seg(2000))], [a, cat(webmInit(), webmSeg(0), webmSeg(2000))]]) {
      sb.appendBuffer(d.slice(0, 15));
      sb.appendBuffer(d.slice(15));
    }
    listeners[0]({ source: win, origin: win.location.origin, data: { __fushiYoutubeMedia: 'request', id: 'q', videoId: 'vid', windows: [{ key: 'k', startMs: 500, endMs: 3000 }] } });
    assert.deepStrictEqual(posted.pop().clips.map((c) => c.key), ['k']);
  });
}
