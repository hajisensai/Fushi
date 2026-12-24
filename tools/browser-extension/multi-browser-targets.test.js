// #5555 单源码多浏览器打包与能力降级（Chrome / Firefox / Safari）。
const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');

const caps = require('./browser-capabilities.js');

const EXT_DIR = __dirname;
const read = (rel) => fs.readFileSync(path.join(EXT_DIR, rel), 'utf8');
const flush = async () => { for (let i = 0; i < 6; i++) await new Promise((r) => setImmediate(r)); };

async function loadBuilder() {
  return import('./scripts/build-targets.mjs');
}

test('extractBackgroundScripts 从 background.js importScripts 提取完整顺序并附加 background.js', async () => {
  const { extractBackgroundScripts } = await loadBuilder();
  const scripts = extractBackgroundScripts(read('background.js'));
  assert.ok(scripts.length > 5, '应解析出多个后台依赖脚本');
  assert.strictEqual(scripts[scripts.length - 1], 'background.js');
  assert.ok(scripts.includes('fushi-defaults.js'));
  assert.ok(scripts.includes('browser-capabilities.js'));
  assert.ok(scripts.includes('i18n.js'));
  for (const rel of scripts) {
    assert.ok(fs.existsSync(path.join(EXT_DIR, rel)), '后台脚本必须存在: ' + rel);
  }
});

test('transformManifest：Chrome 目标与源 manifest.json 完全一致', async () => {
  const { transformManifest } = await loadBuilder();
  const src = JSON.parse(read('manifest.json'));
  const out = transformManifest(src, 'chrome');
  assert.deepStrictEqual(out, src);
});

test('transformManifest：Firefox 目标转成 event page + sidebar_action 并移除 Chrome 独有字段', async () => {
  const { transformManifest, extractBackgroundScripts } = await loadBuilder();
  const src = JSON.parse(read('manifest.json'));
  const bgScripts = extractBackgroundScripts(read('background.js'));
  const out = transformManifest(src, 'firefox', bgScripts);

  assert.deepStrictEqual(out.background, { scripts: bgScripts });
  assert.strictEqual(out.background.service_worker, undefined);
  assert.ok(!out.permissions.includes('tabCapture'));
  assert.ok(!out.permissions.includes('offscreen'));
  assert.ok(!out.permissions.includes('sidePanel'));
  assert.ok(out.permissions.includes('storage'));
  assert.ok(out.permissions.includes('scripting'));
  assert.strictEqual(out.side_panel, undefined);
  assert.strictEqual(out.sidebar_action.default_panel, 'side-panel.html');
  assert.strictEqual(out.sandbox, undefined);
  assert.strictEqual(out.content_security_policy.sandbox, undefined);
  assert.strictEqual(out.browser_specific_settings.gecko.strict_min_version, '128.0');
  assert.ok(out.browser_specific_settings.gecko.id.includes('@'));
  // 确保没改脏源 manifest。
  assert.ok(src.permissions.includes('tabCapture'));
  assert.strictEqual(src.background.service_worker, 'background.js');
});

test('transformManifest：Safari 目标移除不支持权限、sandbox 与 match_origin_as_fallback', async () => {
  const { transformManifest, extractBackgroundScripts } = await loadBuilder();
  const src = JSON.parse(read('manifest.json'));
  const bgScripts = extractBackgroundScripts(read('background.js'));
  const out = transformManifest(src, 'safari', bgScripts);

  assert.deepStrictEqual(out.background, { scripts: bgScripts, persistent: false });
  assert.ok(!out.permissions.includes('tabCapture'));
  assert.ok(!out.permissions.includes('offscreen'));
  assert.ok(!out.permissions.includes('sidePanel'));
  assert.ok(!out.permissions.includes('unlimitedStorage'));
  assert.strictEqual(out.side_panel, undefined);
  assert.strictEqual(out.sidebar_action, undefined);
  assert.strictEqual(out.sandbox, undefined);
  assert.strictEqual(out.content_security_policy.sandbox, undefined);
  for (const cs of out.content_scripts) {
    assert.strictEqual(cs.match_origin_as_fallback, undefined);
  }
});

test('buildTarget 产出三套完整包：排除测试与脚本、保留许可文件、manifest 引用文件全部存在', async () => {
  const { buildTarget, TARGETS } = await loadBuilder();
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'fushi-ext-targets-'));
  try {
    for (const target of TARGETS) {
      const res = buildTarget({ target, outRoot: tmp });
      assert.ok(res.fileCount > 20);
      assert.ok(fs.existsSync(path.join(res.outDir, 'THIRD_PARTY_LICENSES.md')));
      assert.ok(!fs.existsSync(path.join(res.outDir, 'README.md')));
      assert.ok(!fs.existsSync(path.join(res.outDir, 'scripts')));
      assert.ok(!fs.existsSync(path.join(res.outDir, 'i18n.test.js')));
      if (target === 'chrome') {
        assert.strictEqual(
          fs.readFileSync(path.join(res.outDir, 'manifest.json'), 'utf8'),
          read('manifest.json'),
          'Chrome manifest 必须与源逐字节一致'
        );
      } else {
        for (const rel of res.manifest.background.scripts) {
          assert.ok(fs.existsSync(path.join(res.outDir, rel)), `${target} 缺后台脚本 ${rel}`);
        }
      }
      for (const cs of res.manifest.content_scripts || []) {
        for (const rel of [...(cs.js || []), ...(cs.css || [])]) {
          assert.ok(fs.existsSync(path.join(res.outDir, rel)), `${target} 缺 content script ${rel}`);
        }
      }
    }
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('browser-capabilities：保持 detect 形状不变，同时提供 sidebarAction 与 hasOffscreen 探测', () => {
  assert.deepStrictEqual(caps.detect({}), { sidePanel: false, tabCapture: false });
  assert.strictEqual(caps.hasOffscreen({}), false);
  assert.strictEqual(caps.hasOffscreen({ offscreen: { createDocument() {} } }), true);
  assert.strictEqual(caps.sidebarAction({}), null);
  const sa = { open() {} };
  assert.strictEqual(caps.sidebarAction({ sidebarAction: sa }), sa);
});

test('Firefox action-popup：没有 sidePanel 时同步调 sidebarAction.open()，不误退回抽屉', async () => {
  const els = new Map();
  const makeEl = () => ({
    handlers: {}, dataset: {}, style: {}, hidden: true, children: [], textContent: '',
    classList: { add() {}, remove() {}, toggle() {} },
    addEventListener(type, fn) { this.handlers[type] = fn; },
    setAttribute() {}, appendChild() {}, querySelector: () => null,
  });
  const el = (id) => { if (!els.has(id)) els.set(id, makeEl()); return els.get(id); };
  let sidebarOpened = 0;
  let drawerSent = 0;
  let closed = 0;
  const listener = { addListener() {} };
  const chrome = {
    sidebarAction: { open() { sidebarOpened += 1; return Promise.resolve(); } },
    runtime: {
      getURL: (p) => 'moz-extension://ext/' + p,
      getPlatformInfo: (cb) => cb({ os: 'linux' }),
      openOptionsPage() {},
      sendMessage(_msg, cb) { if (cb) cb(undefined); },
      onMessage: listener,
    },
    storage: { local: { get(_k, cb) { cb({}); }, set() {}, remove() {} }, onChanged: listener },
    tabs: {
      query(_q, cb) { cb([{ id: 9, url: 'https://www.youtube.com/watch?v=abc' }]); },
      sendMessage(_id, msg, _opts, cb) {
        if (msg.type === 'fushiOpenSubtitleDrawer') drawerSent += 1;
        if (cb) cb({ ok: false });
      },
    },
  };
  const window = { close() { closed += 1; }, addEventListener() {}, location: { href: '' } };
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
  await flush();
  el('hp-nf-sublist').handlers.click();
  assert.strictEqual(sidebarOpened, 1, '必须在点击同步栈里调 sidebarAction.open()');
  assert.strictEqual(drawerSent, 0, '有原生侧栏时不该退回页内抽屉');
  await flush();
  assert.strictEqual(closed, 1);
});

test('background：无 chrome.offscreen 时 playWordAudioOffscreen 与 isOffscreenRecording 安全降级不抛异常', async () => {
  const bg = read('background.js');
  const start = bg.indexOf('function hasOffscreenApi()');
  const end = bg.indexOf('// SW 启动 / 点图标前');
  assert.ok(start > 0 && end > start);
  const snippet = bg.slice(start, end);
  const sandbox = {
    chrome: { action: { setBadgeBackgroundColor() {}, setBadgeText() {}, setTitle() {} } },
    self: { FUSHI_CAPABILITIES: caps },
    offscreenCreating: null,
    captureActive: false,
    bgT: (k) => k,
    refreshUpdateBadge() {},
  };
  vm.runInNewContext(snippet, sandbox);
  const audioRes = await sandbox.playWordAudioOffscreen('http://127.0.0.1:19633/a.mp3', 1);
  assert.strictEqual(audioRes.ok, false);
  assert.strictEqual(audioRes.error, 'offscreen-unavailable');
  assert.strictEqual(await sandbox.isOffscreenRecording(), false);
});
