const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// TODO-1132 / 1139②：bridge-shim.js 把 popup.js 的 callHandler('resolveWordAudio')
// /('playWordAudio') 垫成扩展逻辑——resolveWordAudio 经 background 向 server 取音频 URL，
// playWordAudio 用 HTML5 Audio 播放。bridge-shim 声明 window.flutter_inappwebview，加载时
// 还有一个读 dict-media 配置的 IIFE（要 chrome.runtime/storage stub）。载入受控 vm context。
const SRC = path.join(__dirname, 'bridge-shim.js');
const src = fs.readFileSync(SRC, 'utf8');

function load({ responder } = {}) {
  const sent = [];
  const played = [];
  const paused = [];
  function FakeAudio(url) {
    this.url = url;
    this._failPlay = url === 'FAIL';
    played.push(url);
  }
  FakeAudio.prototype.play = function () {
    return this._failPlay ? Promise.reject(new Error('play failed')) : Promise.resolve();
  };
  FakeAudio.prototype.pause = function () { paused.push(this.url); };

  const chrome = {
    runtime: {
      sendMessage: (msg, cb) => {
        sent.push(msg);
        const res = responder ? responder(msg) : null;
        if (typeof cb === 'function') cb(res);
        return Promise.resolve(res);
      },
    },
    storage: { onChanged: { addListener: () => {} } },
  };
  const windowObj = {};
  const ctx = { window: windowObj, chrome, Audio: FakeAudio };
  vm.createContext(ctx);
  vm.runInContext(src, ctx);
  return { call: windowObj.flutter_inappwebview.callHandler, sent, played, paused, window: windowObj };
}

test('resolveWordAudio: 发 lookupAudio 消息并返回 server 给的 url', async () => {
  const { call, sent } = load({
    responder: (msg) => msg.type === 'lookupAudio'
      ? { ok: true, url: 'http://127.0.0.1:19633/api/lookup/audio/file?id=abc' }
      : null,
  });
  const url = await call('resolveWordAudio', { expression: '走る', reading: 'はしる' });
  assert.strictEqual(url, 'http://127.0.0.1:19633/api/lookup/audio/file?id=abc');
  const audioMsg = sent.find((m) => m.type === 'lookupAudio');
  assert.ok(audioMsg, 'expected a lookupAudio message');
  assert.strictEqual(audioMsg.request.expression, '走る');
  assert.strictEqual(audioMsg.request.reading, 'はしる');
});

// BUG-5749：popup.js 的 wordAudioRequestOf(entry) 整个转交 background（含词典名与命中原文），
// 不在 shim 里挑字段——挑字段正是词典名一路丢失、TTS 兜底拿不到词典语言的原因。
test('resolveWordAudio / listWordAudioSources: 请求原样转交（含 dictionary / matched）', async () => {
  const { call, sent } = load({ responder: () => ({ ok: true, url: 'u', audioSources: [] }) });
  const request = { expression: '搶', reading: 'qiǎng', matched: '搶', dictionary: '萌典' };
  await call('resolveWordAudio', request);
  await call('listWordAudioSources', request);
  assert.deepStrictEqual(sent.find((m) => m.type === 'lookupAudio').request, request);
  assert.deepStrictEqual(sent.find((m) => m.type === 'lookupAudioList').request, request);
});

test('resolveWordAudio: server 未命中 (url null) → 返回 null', async () => {
  const { call } = load({ responder: () => ({ ok: false, url: null }) });
  const url = await call('resolveWordAudio', { expression: '猫', reading: 'ねこ' });
  assert.strictEqual(url, null);
});

test('resolveWordAudio: background 抛错 (无 responder 抛) → 返回 null（不阻断查词）', async () => {
  const { call } = load({ responder: () => { throw new Error('bg down'); } });
  const url = await call('resolveWordAudio', { expression: 'x', reading: 'y' });
  assert.strictEqual(url, null);
});

// 89294bf4b (land PR#278) 起 playWordAudio 桥已从 bridge-shim 删除：播放收敛进
// vendor/popup.js 的 playWordAudio（三端同一 HTML5 <audio> 路径，导出为
// window.__fushiPlayWordAudioUrl）。以下用源码切片在受控 vm 里断言新契约。
const POPUP_EXPORT = 'window.__fushiPlayWordAudioUrl = playWordAudio;';

function loadPopupPlayer(windowInit = {}) {
  const popupSrc = fs.readFileSync(
    path.join(__dirname, 'vendor', 'popup.js'), 'utf8');
  const start = popupSrc.indexOf('function playWordAudio(');
  const end = popupSrc.indexOf(POPUP_EXPORT);
  assert.ok(start >= 0 && end > start,
    'vendor/popup.js 必须含 playWordAudio 及其 __fushiPlayWordAudioUrl 导出');
  const slice = popupSrc.slice(start, end + POPUP_EXPORT.length);
  const played = [];
  const paused = [];
  function FakeAudio(url) {
    this.url = url;
    this._failPlay = url === 'FAIL';
    played.push(url);
  }
  FakeAudio.prototype.play = function () {
    return this._failPlay
      ? Promise.reject(new Error('play failed')) : Promise.resolve();
  };
  FakeAudio.prototype.pause = function () { paused.push(this.url); };
  const windowObj = Object.assign({}, windowInit);
  const ctx = { window: windowObj, Audio: FakeAudio };
  vm.createContext(ctx);
  vm.runInContext(slice, ctx);
  return { play: windowObj.__fushiPlayWordAudioUrl, played, paused, window: windowObj };
}

test('playWordAudio(popup): 用 HTML5 Audio 播放并返回 true', async () => {
  const { play, played } = loadPopupPlayer();
  assert.strictEqual(await play('http://h/file?id=1'), true);
  assert.deepStrictEqual(played, ['http://h/file?id=1']);
});

test('playWordAudio(popup): interrupt 模式先掐掉上一段', async () => {
  const { play, paused } = loadPopupPlayer();
  await play('http://h/a');
  await play('http://h/b');
  assert.deepStrictEqual(paused, ['http://h/a']);
});

test('playWordAudio(popup): 空 url → false 且不构造 Audio', async () => {
  const { play, played } = loadPopupPlayer();
  assert.strictEqual(await play(''), false);
  assert.strictEqual(played.length, 0);
});

test('playWordAudio(popup): play() 失败 → false（不抛）', async () => {
  const { play } = loadPopupPlayer();
  assert.strictEqual(await play('FAIL'), false);
});

// BUG-3311：Android app 内宿主注入 __fushiWordAudioViaHost=true 时，单词音频交宿主
// 原生播放器（不申请音频焦点）——WebView <audio> 会以 GAIN_TRANSIENT_MAY_DUCK 抢焦点，
// 部分 ROM 据此把 app 自己的视频压低。宿主报失败才回落 <audio>。
function hostBridge(result) {
  const calls = [];
  return {
    calls,
    flutter_inappwebview: {
      callHandler(name, url) {
        calls.push([name, url]);
        return typeof result === 'function' ? result() : Promise.resolve(result);
      },
    },
  };
}

test('playWordAudio(popup): 宿主原生播放开启时不构造 Audio、交 playWordAudioNative', async () => {
  const bridge = hostBridge(true);
  const { play, played } = loadPopupPlayer({
    __fushiWordAudioViaHost: true,
    flutter_inappwebview: bridge.flutter_inappwebview,
  });
  assert.strictEqual(await play('data:audio/mpeg;base64,AAAA'), true);
  assert.deepStrictEqual(bridge.calls,
    [['playWordAudioNative', 'data:audio/mpeg;base64,AAAA']]);
  assert.strictEqual(played.length, 0, '原生播放成功时绝不能再让 WebView <audio> 出声');
});

test('playWordAudio(popup): 宿主原生播放失败 → 回落 HTML5 Audio', async () => {
  const bridge = hostBridge(false);
  const { play, played } = loadPopupPlayer({
    __fushiWordAudioViaHost: true,
    flutter_inappwebview: bridge.flutter_inappwebview,
  });
  assert.strictEqual(await play('http://h/a'), true);
  assert.deepStrictEqual(played, ['http://h/a']);
});

test('playWordAudio(popup): 宿主桥抛错 → 回落 HTML5 Audio', async () => {
  const bridge = hostBridge(() => Promise.reject(new Error('bridge gone')));
  const { play, played } = loadPopupPlayer({
    __fushiWordAudioViaHost: true,
    flutter_inappwebview: bridge.flutter_inappwebview,
  });
  assert.strictEqual(await play('http://h/a'), true);
  assert.deepStrictEqual(played, ['http://h/a']);
});

test('playWordAudio(popup): 未注入开关（扩展/桌面）照旧走 HTML5 Audio、不碰宿主桥', async () => {
  const bridge = hostBridge(true);
  const { play, played } = loadPopupPlayer({
    flutter_inappwebview: bridge.flutter_inappwebview,
  });
  assert.strictEqual(await play('http://h/a'), true);
  assert.deepStrictEqual(played, ['http://h/a']);
  assert.strictEqual(bridge.calls.length, 0);
});

// PR #2105 审查：宿主原生播放器对远端源（404 / 断网 / 编码不支持）只在真的 start 后才回
// true，失败回 false。此时回落的 <audio> 若也失败，必须如实回 false 并留下原因（调用方据此
// showAudioError），不能像宿主「先回 true」时那样静默哑掉、还把 LastError 清空。
test('playWordAudio(popup): 宿主原生失败且回落 Audio 也失败 → false 并保留失败原因', async () => {
  const bridge = hostBridge(false);
  const { play, played, window: w } = loadPopupPlayer({
    __fushiWordAudioViaHost: true,
    flutter_inappwebview: bridge.flutter_inappwebview,
    __fushiWordAudioLastError: '',
  });
  assert.strictEqual(await play('FAIL'), false);
  assert.deepStrictEqual(bridge.calls, [['playWordAudioNative', 'FAIL']]);
  assert.deepStrictEqual(played, ['FAIL']);
  assert.ok(w.__fushiWordAudioLastError, '失败原因必须留在 __fushiWordAudioLastError');
});

// sound:// 词典发音链接改写成 image://?dictionary=&path= 后同样交宿主原生播放器（与 ♪ 同一
// 入口、同一停止语义），宿主能播时绝不再让 WebView <audio> 出声叠播。
test('playWordAudio(popup): image:// 词典媒体 URL 同样只走宿主桥', async () => {
  const bridge = hostBridge(true);
  const url = 'image://?dictionary=MDX&path=snd%2Fa.spx';
  const { play, played } = loadPopupPlayer({
    __fushiWordAudioViaHost: true,
    flutter_inappwebview: bridge.flutter_inappwebview,
  });
  assert.strictEqual(await play(url), true);
  assert.deepStrictEqual(bridge.calls, [['playWordAudioNative', url]]);
  assert.strictEqual(played.length, 0);
});
