// 反馈 X28C4x4Enr：扩展里单词发音的音量。默认跟随 app 随查词响应下发的「查词音量」；扩展里可以另设，
// 另设后压过 app 的值；app 没下发（fushi_server / 旧 app）时跟随 = 原样音量。真装模块 + 真解码入口
// （vendor/dict-media.js）执行，最后核对页面弹窗把这个值带给 offscreen。
'use strict';
const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { popupAudioSource } = require('./scripts/popup-source-fixture.js');

const read = (f) => fs.readFileSync(path.join(__dirname, f), 'utf8');
const settle = () => new Promise((resolve) => setImmediate(resolve));

async function loadRealm(store = {}) {
  let onChanged = null;
  const sent = [];
  const windowObj = {
    __fushiPopupRoutes: require('./scripts/popup-bridge-fixture.js')(),
    addEventListener() {}, matchMedia: () => ({ matches: false, addEventListener() {} }),
  };
  const ctx = {
    window: windowObj,
    document: { addEventListener() {}, documentElement: {}, getElementById: () => null },
    URL, console,
    chrome: {
      runtime: {
        sendMessage(msg) { sent.push(msg); return Promise.resolve({ ok: true }); },
      },
      storage: {
        local: { get: () => Promise.resolve({ ...store }) },
        onChanged: { addListener(fn) { onChanged = fn; } },
      },
    },
  };
  vm.createContext(ctx);
  for (const f of ['word-audio-volume.js', 'vendor/dict-media.js']) vm.runInContext(read(f), ctx, { filename: f });
  await settle();
  return {
    ctx, sent,
    volume: () => windowObj.lookupAudioVolume,
    theme: (v) => ctx.applyFushiPopupDisplayPrefs(v === undefined ? {} : { '--fushi-lookup-audio-volume': v }),
    change: (newValue) => onChanged({ wordAudioVolume: { newValue } }, 'local'),
  };
}

test('跟随：取 app 下发值；没下发（fushi_server / 旧 app）或坏值 = 原样音量', async () => {
  const realm = await loadRealm();
  assert.equal(realm.volume(), 1, '还没查过词');
  realm.theme('0.35');
  assert.equal(realm.volume(), 0.35);
  realm.theme('0.00');
  assert.equal(realm.volume(), 0, 'app 里调成静音');
  for (const bad of [undefined, '', 'abc', '-1', '3']) {
    realm.theme('0.35');
    realm.theme(bad);
    assert.equal(realm.volume(), 1, String(bad));
  }
});

test('扩展另设：压过 app 的值；改动即时生效；清空回到跟随', async () => {
  const realm = await loadRealm({ wordAudioVolume: 20 });
  assert.equal(realm.volume(), 0.2);
  realm.theme('0.90');
  assert.equal(realm.volume(), 0.2, '查词不得把用户自己的音量盖回 app 的');
  realm.change(0);
  assert.equal(realm.volume(), 0);
  realm.change(undefined);
  assert.equal(realm.volume(), 0.9, '清空 = 跟随 app 最近一次下发的值');
  realm.change(150);
  assert.equal(realm.volume(), 0.9, '越界不静默夹成别的值');
});

test('页面弹窗播放：合成后的音量随消息交给 offscreen', async () => {
  const realm = await loadRealm({ wordAudioVolume: 30 });
  for (const code of [read('bridge-shim.js'), popupAudioSource]) vm.runInContext(code, realm.ctx);
  realm.theme('1.00');
  await realm.ctx.window.__fushiPlayWordAudioUrl('http://127.0.0.1:1/a');
  assert.equal(realm.sent.find((m) => m.type === 'playWordAudio').volume, 0.3);
});

test('装配：页面弹窗 / 侧边栏 / 嵌套层 / 设置页都在消费者之前装本模块；页内嵌入侧边栏能取到它', () => {
  const manifest = JSON.parse(read('manifest.json'));
  const order = (list, before, after) => {
    assert.ok(list.includes(before), before);
    assert.ok(list.indexOf(before) < list.indexOf(after), before + ' 要在 ' + after + ' 之前');
  };
  order(manifest.content_scripts[0].js, 'word-audio-volume.js', 'vendor/dict-media.js');
  const scripts = (f) => [...read(f).matchAll(/<script src="([^"]+)"/g)].map((m) => m[1]);
  order(scripts('side-panel.html'), 'word-audio-volume.js', 'vendor/dict-media.js');
  order(scripts('nested-popup.html'), 'word-audio-volume.js', 'vendor/dict-media.js');
  order(scripts('options.html'), 'word-audio-volume.js', 'options.js');
  const panel = manifest.web_accessible_resources.find((r) => r.resources.includes('side-panel.html'));
  assert.ok(panel.resources.includes('word-audio-volume.js'));
  assert.match(read('options.html'), /id="wordAudioVolume" type="number" min="0" max="100"/);
});
