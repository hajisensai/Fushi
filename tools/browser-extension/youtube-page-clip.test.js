// 页面媒体素材的公共取法（subtitle-providers.js）与 app 内两个入口（subtitle-panel.js 的弹窗制卡 /
// 手机遥控）都带上它。
const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (f) => fs.readFileSync(path.join(__dirname, f), 'utf8');
function cut(src, from, to) {
  const a = src.indexOf(from);
  const b = src.indexOf(to, a);
  assert.ok(a >= 0 && b > a, from);
  return src.slice(a, b);
}

function providers(answer) {
  const listeners = new Set();
  const asked = [];
  const window = {
    addEventListener: (_t, fn) => listeners.add(fn),
    removeEventListener: (_t, fn) => listeners.delete(fn),
    postMessage(m) {
      asked.push(m);
      const clips = answer(m);
      if (clips) for (const fn of [...listeners]) fn({ source: window, origin: 'https://www.youtube.com', data: { __fushiYoutubeMedia: 'response', id: m.id, clips } });
    },
  };
  class FileReader {
    readAsDataURL(blob) {
      blob.arrayBuffer().then((b) => { this.result = 'data:;base64,' + Buffer.from(b).toString('base64'); this.onload(); });
    }
  }
  const ctx = vm.createContext({ window, location: { origin: 'https://www.youtube.com' }, FileReader, Blob, setTimeout: (fn) => setTimeout(fn, 5), clearTimeout, console });
  vm.runInContext(cut(read('subtitle-providers.js'), 'let fushiPageClipSeq', '// bilibili.com 的可裁身份：'), ctx);
  return { ctx, asked, listeners };
}
const bytes = (...b) => new Uint8Array(b).buffer;

test('有素材 → 制卡请求的 pageClip 字段', async () => {
  const h = providers(() => [{ key: 'now', audio: bytes(1), video: bytes(2), mediaStartMs: 900 }]);
  assert.deepStrictEqual({ ...await h.ctx.fushiPageClipFor('vid', 1000, 2000) }, { audioBase64: 'AQ==', videoBase64: 'Ag==', mediaStartMs: 900 });
  assert.strictEqual(h.asked[0].videoId, 'vid');
  assert.deepStrictEqual({ ...h.asked[0].windows[0] }, { key: 'now', startMs: 1000, endMs: 2000 });
  assert.strictEqual(h.listeners.size, 0);
});

test('没缓冲到 / 主世界没有回应 / 没有时间窗 → null', async () => {
  assert.strictEqual(await providers(() => []).ctx.fushiPageClipFor('vid', 1000, 2000), null);
  const silent = providers(() => null);
  assert.strictEqual(await silent.ctx.fushiPageClipFor('vid', 1000, 2000), null);
  assert.strictEqual(silent.listeners.size, 0);
  const none = providers(() => { throw new Error('不该问'); });
  assert.strictEqual(await none.ctx.fushiPageClipFor('vid', undefined, undefined), null);
});

function panel(kind) {
  const src = read('subtitle-panel.js');
  const asked = [];
  const clip = { kind, id: 'x1' };
  const ctx = vm.createContext({
    window: { fushiImmediateMineRequest: () => ({ body: { clipStartMs: 10, clipEndMs: 20 }, clip }) },
    fushiClipSource: () => clip,
    fushiPageClipFor: async (...a) => { asked.push(a); return { mediaStartMs: 5 }; },
    remoteBilibiliPlayurl: async () => 'body',
    videoEl: () => null,
  });
  vm.runInContext(cut(src, '  function remoteMineContext(', '  // 浏览器 Side Panel 与当前标签之间的唯一契约'), ctx);
  return { ctx, asked };
}

test('弹窗制卡按请求体的窗、手机遥控按 app 给的窗取素材', async () => {
  const p = panel('youtube');
  assert.strictEqual((await p.ctx.lookupMineContext({})).pageClip.mediaStartMs, 5);
  assert.strictEqual((await p.ctx.remoteMineContext({ clipStartMs: 30, clipEndMs: 40 })).pageClip.mediaStartMs, 5);
  assert.deepStrictEqual(p.asked, [['x1', 10, 20], ['x1', 30, 40]]);
});

test('别的站点不取', async () => {
  const p = panel('bilibili');
  assert.strictEqual((await p.ctx.lookupMineContext({})).pageClip, undefined);
  assert.deepStrictEqual(p.asked, []);
});
