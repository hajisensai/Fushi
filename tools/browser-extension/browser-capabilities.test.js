// 移动端浏览器（反馈 Y--0lfv6YP，Edge 安卓版）：能力检测、缺能力时的降级与说明、触屏查词手势。
const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (name) => fs.readFileSync(path.join(__dirname, name), 'utf8');
const flush = async () => { for (let i = 0; i < 6; i++) await new Promise((r) => setImmediate(r)); };
const caps = require('./browser-capabilities.js');
globalThis.fushiT = require('./scripts/i18n-fixture.js').makeFushiT();
const { fushiGenButtonState } = require('./vendor/action-popup.js');

test('能力只看 API 在不在', () => {
  assert.deepStrictEqual(caps.detect({}), { sidePanel: false, tabCapture: false });
  assert.deepStrictEqual(caps.detect(undefined), { sidePanel: false, tabCapture: false });
  assert.deepStrictEqual(
    caps.detect({ sidePanel: { open() {} }, tabCapture: { getMediaStreamId() {} } }),
    { sidePanel: true, tabCapture: true });
});

test('安卓判定走 getPlatformInfo，拿不到按非安卓', async () => {
  const api = (os) => ({ runtime: { getPlatformInfo: (cb) => cb({ os }) } });
  assert.strictEqual(await caps.isAndroid(api('android')), true);
  assert.strictEqual(await caps.isAndroid(api('win')), false);
  assert.strictEqual(await caps.isAndroid({}), false);
});

test('不能录标签页：Netflix 队列不给录制按钮并说明，YouTube 队列照常可生成', () => {
  const nf = { id: 'a', site: 'netflix', netflixId: '1' };
  const yt = { id: 'b', site: 'youtube', youtubeId: 'x' };
  const only = fushiGenButtonState([nf], false, 'netflix', null, false);
  assert.strictEqual(only.enabled, false);
  assert.strictEqual(only.hint, globalThis.fushiT('ap_gen_no_recording_hint'));
  const mixed = fushiGenButtonState([nf, yt], false, 'netflix', null, false);
  assert.strictEqual(mixed.target, 'youtube');
  assert.strictEqual(mixed.enabled, true);
  assert.strictEqual(mixed.hint, globalThis.fushiT('ap_gen_no_recording_hint'));
  assert.strictEqual(fushiGenButtonState([nf], false, 'netflix', null, true).target, 'netflix');
});

// ── 工具栏菜单：真加载 action-popup.js ──
function loadPopup({ android, drawerOk }) {
  const els = new Map();
  const makeEl = () => ({
    handlers: {}, dataset: {}, style: {}, hidden: true, children: [], textContent: '',
    classList: { add() {}, remove() {}, toggle() {} },
    addEventListener(type, fn) { this.handlers[type] = fn; },
    setAttribute() {}, appendChild() {}, querySelector: () => null,
  });
  const el = (id) => { if (!els.has(id)) els.set(id, makeEl()); return els.get(id); };
  const calls = { sent: [], options: 0, closed: 0 };
  const listener = { addListener() {} };
  const chrome = {
    runtime: {
      getURL: (p) => 'chrome-extension://ext/' + p,
      getPlatformInfo: (cb) => cb({ os: android ? 'android' : 'win' }),
      openOptionsPage() { calls.options += 1; },
      sendMessage(_msg, cb) { if (cb) cb(undefined); },
      onMessage: listener,
    },
    storage: { local: { get(_k, cb) { cb({}); }, set() {}, remove() {} }, onChanged: listener },
    tabs: {
      query(_q, cb) { cb([{ id: 7, url: 'https://www.bilibili.com/video/BV1Este6wExx' }]); },
      sendMessage(id, msg, opts, cb) { calls.sent.push({ id, type: msg.type, opts }); cb({ ok: drawerOk }); },
    },
  };
  const window = { close() { calls.closed += 1; }, addEventListener() {}, location: { href: '' } };
  const sandbox = {
    chrome, window, fushiT: (k) => k, FUSHI_CAPABILITIES: caps,
    FUSHI_SETTINGS_MANIFEST: require('./settings-manifest.js'),
    document: {
      getElementById: el, createElement: makeEl, addEventListener() {},
      querySelector: () => null, querySelectorAll: () => [],
    },
    setTimeout, clearTimeout, setInterval: () => 1, clearInterval() {}, console, URL,
  };
  sandbox.self = sandbox;
  vm.runInNewContext(read('mine-outcome.js'), sandbox);
  vm.runInNewContext(read('vendor/action-popup.js'), sandbox, { filename: 'action-popup.js' });
  return { el, calls, window };
}

test('没有 sidePanel：字幕侧边栏按钮改拉页内抽屉，成功后关菜单', async () => {
  const p = loadPopup({ android: true, drawerOk: true });
  await flush();
  p.el('hp-nf-sublist').handlers.click();
  assert.deepStrictEqual(JSON.parse(JSON.stringify(p.calls.sent)),
    [{ id: 7, type: 'fushiOpenSubtitleDrawer', opts: { frameId: 0 } }]);
  assert.strictEqual(p.calls.closed, 1);
});

test('抽屉也拉不开：菜单留着并显示说明，不静默关闭', async () => {
  const p = loadPopup({ android: true, drawerOk: false });
  await flush();
  p.el('hp-nf-sublist').handlers.click();
  assert.strictEqual(p.calls.closed, 0);
  assert.strictEqual(p.el('hp-panel-hint').hidden, false);
});

test('安卓上设置页在菜单窗口里就地打开；桌面仍走 openOptionsPage', async () => {
  const phone = loadPopup({ android: true });
  await flush();
  phone.el('hp-open-options').handlers.click();
  assert.strictEqual(phone.window.location.href, 'chrome-extension://ext/options.html');
  assert.strictEqual(phone.calls.options, 0);
  const desktop = loadPopup({ android: false });
  await flush();
  desktop.el('hp-open-options').handlers.click();
  assert.strictEqual(desktop.calls.options, 1);
});

// ── 触屏查词（touch-lookup.js）──
function loadTouch(saved) {
  const handlers = {};
  const lookups = [];
  const timers = [];
  const sandbox = {
    window: { fushiLookupAtPoint: (x, y) => lookups.push([x, y]) },
    document: { addEventListener(type, fn) { handlers[type] = fn; } },
    chrome: {
      storage: { local: { get(_k, cb) { cb(saved || {}); } }, onChanged: { addListener() {} } },
    },
    setTimeout(fn) { timers.push(fn); return timers.length; },
    clearTimeout(id) { timers[id - 1] = null; },
  };
  sandbox.globalThis = sandbox;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.runInNewContext(read('touch-lookup.js'), sandbox);
  const target = (hit) => ({ nodeType: 1, closest: (sel) => (hit && sel.includes(hit) ? {} : null) });
  const fire = (type, x, y, extra) => handlers[type]({
    pointerType: 'touch', isPrimary: true, pointerId: 1, clientX: x, clientY: y, target: target(), ...extra,
  });
  return { lookups, fire, target, runTimers: () => timers.forEach((fn) => fn && fn()) };
}

test('触屏单点即查词（默认开），鼠标与拖动不触发', () => {
  const t = loadTouch();
  t.fire('pointerdown', 10, 20); t.fire('pointerup', 12, 21);
  assert.deepStrictEqual(t.lookups, [[10, 20]]);
  t.fire('pointerdown', 10, 20); t.fire('pointermove', 10, 60); t.fire('pointerup', 10, 60);
  t.fire('pointerdown', 10, 20, { pointerType: 'mouse' }); t.fire('pointerup', 10, 20);
  assert.strictEqual(t.lookups.length, 1);
});

test('点链接 / 扩展自己的界面不查词', () => {
  const t = loadTouch();
  for (const hit of ['[role="link"]', '[id^="fushi-"]']) {
    t.fire('pointerdown', 1, 1, { target: t.target(hit) }); t.fire('pointerup', 1, 1);
  }
  assert.deepStrictEqual(t.lookups, []);
});

test('长按查词打开时：到点查一次，抬手不再重复', () => {
  const t = loadTouch({ touchLookupHold: true });
  t.fire('pointerdown', 5, 6); t.runTimers(); t.fire('pointerup', 5, 6);
  assert.deepStrictEqual(t.lookups, [[5, 6]]);
});
