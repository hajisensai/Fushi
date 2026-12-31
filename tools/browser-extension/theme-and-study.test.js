// 用户 2026-09-18：
//  ① 「扩展支持主题配置、统一颜色」——theme.js 是明暗唯一决议点（extensionTheme：auto 跟系统 /
//     light / dark），扩展页面写根 data-theme，页内浮层按 resolve(fallback)；显式明暗随查词请求
//     colorScheme 提示交给 app 生成同明暗的 --md-*；调色板只在 theme.css，各页 CSS 只别名。
//  ② 「沉浸时间先支持视频」——study-tracker.js 把正片 <video> 的位置样本每秒交给 background，
//     background 原样 POST /api/extension/study；app 侧 VideoWatchTracker 按首次覆盖记账。
const test = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const THEME_SRC = fs.readFileSync(path.join(__dirname, 'theme.js'), 'utf8');
const STUDY_SRC = fs.readFileSync(path.join(__dirname, 'study-tracker.js'), 'utf8');
const BG_SRC = fs.readFileSync(path.join(__dirname, 'background.js'), 'utf8');

function storageMock(stored) {
  const changeListeners = [];
  return {
    local: {
      get: (keys, cb) => {
        const out = {};
        for (const k of [].concat(keys)) if (k in stored) out[k] = stored[k];
        if (cb) { cb(out); return undefined; }
        return Promise.resolve(out);
      },
      set: (patch) => {
        const changes = {};
        for (const k of Object.keys(patch)) { changes[k] = { newValue: patch[k] }; stored[k] = patch[k]; }
        for (const fn of changeListeners) fn(changes, 'local');
        return Promise.resolve();
      },
    },
    onChanged: { addListener: (fn) => changeListeners.push(fn) },
  };
}

// ───────── ① 主题 ─────────

function loadTheme(opts) {
  opts = opts || {};
  const stored = Object.assign({}, opts.stored);
  const rootAttrs = {};
  const sandbox = {
    console,
    location: { protocol: opts.protocol || 'https:' },
    matchMedia: () => ({ matches: !!opts.systemDark, addEventListener() {} }),
    chrome: { storage: storageMock(stored) },
    document: { documentElement: { setAttribute: (k, v) => { rootAttrs[k] = v; }, removeAttribute: (k) => { delete rootAttrs[k]; } } },
  };
  sandbox.window = sandbox;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  vm.runInContext(THEME_SRC, sandbox, { filename: 'theme.js' });
  return { theme: sandbox.fushiTheme, rootAttrs, set: (p) => sandbox.chrome.storage.local.set(p) };
}

test('auto：跟系统；有 fallback（app 的 --fushi-color-scheme）时优先 fallback；显式值压过一切', () => {
  const h = loadTheme({ systemDark: true });
  assert.strictEqual(h.theme.resolve(), 'dark');
  assert.strictEqual(h.theme.resolve('light'), 'light', 'auto 下查词弹窗跟 app');
  assert.strictEqual(h.theme.explicit(), null);
  h.set({ extensionTheme: 'light' });
  assert.strictEqual(h.theme.resolve('dark'), 'light', '显式浅色压过 app 的深色');
  assert.strictEqual(h.theme.explicit(), 'light');
  h.set({ extensionTheme: 'garbage' });
  assert.strictEqual(h.theme.preference, 'auto', '坏值当 auto');
});

test('扩展页面自动把显式值写成根 data-theme；auto 摘掉属性交给 prefers-color-scheme', () => {
  const h = loadTheme({ protocol: 'chrome-extension:', stored: { extensionTheme: 'dark' } });
  assert.strictEqual(h.rootAttrs['data-theme'], 'dark');
  h.set({ extensionTheme: 'auto' });
  assert.strictEqual(h.rootAttrs['data-theme'], undefined);
  const host = loadTheme({ protocol: 'https:', stored: { extensionTheme: 'dark' } });
  assert.strictEqual(host.rootAttrs['data-theme'], undefined, '宿主网页的 <html> 绝不能被改');
});

test('调色板单一真相源：options.css / side-panel.css 只别名 --fushi-*，不再各自定义颜色', () => {
  const themeCss = fs.readFileSync(path.join(__dirname, 'theme.css'), 'utf8');
  assert.match(themeCss, /:root\[data-theme="dark"\]/);
  assert.match(themeCss, /@media \(prefers-color-scheme: dark\)\s*\{\s*:root:not\(\[data-theme="light"\]\)/);
  for (const f of ['options.css', 'side-panel.css']) {
    const css = fs.readFileSync(path.join(__dirname, f), 'utf8');
    assert.doesNotMatch(css, /@media \(prefers-color-scheme: dark\)/, f + ' 不得再自带一套深色值');
    const root = /:root\s*\{([\s\S]*?)\}/.exec(css)[1];
    for (const line of root.split('\n')) {
      const m = /^\s*(--[a-z-]+):\s*(.+);/.exec(line);
      if (!m || m[1] === '--radius' || m[1] === '--ease' || m[1] === '--subtitle-scale') continue;
      assert.match(m[2], /^var\(--fushi-/, f + ' 的 ' + m[1] + ' 必须别名到 theme.css');
    }
  }
  // 页内浮层：生成的 content.css 里 theme.css 重根到 #fushi-* 宿主，绝不落到宿主页 :root。
  const content = fs.readFileSync(path.join(__dirname, 'vendor', 'content.css'), 'utf8');
  assert.match(content, /:where\(#fushi-drawer, #fushi-subtitle-overlay[^)]*\)\s*\{[^}]*--fushi-bg/);
  assert.doesNotMatch(content, /^:root/m, 'content.css 不得含裸 :root 规则');
  for (const page of ['options.html', 'side-panel.html', 'vendor/action-popup.html', 'nested-popup.html']) {
    assert.match(fs.readFileSync(path.join(__dirname, page), 'utf8'), /theme\.css/, page + ' 要引入 theme.css');
  }
});

test('background：显式明暗随查词请求带 colorScheme；auto 不带', async () => {
  const stored = { extensionTheme: 'dark' };
  const fetches = [];
  const sandbox = {
    console, URL, btoa: (s) => Buffer.from(s).toString('base64'),
    setTimeout, clearTimeout, setInterval: () => 0, clearInterval,
    performance: { now: () => 1, timeOrigin: 0 },
    AbortSignal: { timeout: () => null },
    fetch: (url, init) => {
      fetches.push({ url, body: init && init.body ? JSON.parse(init.body) : null });
      return Promise.resolve({ ok: true, status: 200, headers: { get: () => null }, text: () => Promise.resolve('{"popupJson":"[]"}') });
    },
    importScripts() {},
    chrome: {
      storage: storageMock(stored),
      runtime: { onMessage: { addListener: (fn) => { sandbox._onMessage = fn; } }, onStartup: { addListener() {} }, onInstalled: { addListener() {} }, getURL: (r) => r, id: 'x' },
      alarms: { create() {}, onAlarm: { addListener() {} } },
      action: { setBadgeText() {}, setBadgeBackgroundColor() {}, setTitle() {}, onClicked: { addListener() {} } },
      tabs: { onUpdated: { addListener() {} }, onRemoved: { addListener() {} }, query: () => Promise.resolve([]) },
      webNavigation: { onCompleted: { addListener() {} } },
      sidePanel: { setPanelBehavior: () => Promise.resolve(), setOptions() {} },
      offscreen: { hasDocument: () => Promise.resolve(false) },
      cookies: { getAll: () => Promise.resolve([]) },
    },
  };
  sandbox.self = sandbox;
  sandbox.globalThis = sandbox;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  // background 顶层 importScripts 装入的两个真实模块（这个壳不实现 importScripts）。
  sandbox.FUSHI_ADDRESS = require('./connection-address.js');
  sandbox.FUSHI_CONNECTION = require('./connection-diagnostics.js');
  vm.runInContext(BG_SRC, sandbox, { filename: 'background.js' });
  const ask = (msg) => new Promise((resolve) => { sandbox._onMessage(msg, { tab: { id: 1 } }, resolve); });
  await ask({ type: 'lookup', term: '世界' });
  const lookup = fetches.find((f) => /\/api\/lookup\/dictionary$/.test(f.url));
  assert.strictEqual(lookup.body.colorScheme, 'dark', '显式深色要作为 colorScheme 提示交给 app');
  fetches.length = 0;
  await sandbox.chrome.storage.local.set({ extensionTheme: 'auto' });
  await ask({ type: 'lookup', term: '世界' });
  const lookup2 = fetches.find((f) => /\/api\/lookup\/dictionary$/.test(f.url));
  assert.ok(!('colorScheme' in lookup2.body), 'auto 不带提示（app 按自己当前明暗）');
  assert.ok(!('ruby' in lookup2.body), '消息不带 ruby 时请求体也不带（旧 app 契约不变）');
  // 原文振假名：内容脚本消息带 ruby → 原样进 POST body；空数组不带。
  fetches.length = 0;
  await ask({ type: 'lookup', term: '忙しい', ruby: [{ s: 0, e: 1, r: 'せわ' }] });
  const rubyLookup = fetches.find((f) => /\/api\/lookup\/dictionary$/.test(f.url));
  assert.deepStrictEqual(rubyLookup.body.ruby, [{ s: 0, e: 1, r: 'せわ' }], 'ruby 必须随查词请求交给 app');
  fetches.length = 0;
  await ask({ type: 'lookup', term: '忙しい', ruby: [] });
  const emptyRuby = fetches.find((f) => /\/api\/lookup\/dictionary$/.test(f.url));
  assert.ok(!('ruby' in emptyRuby.body), '空 ruby 不发字段');
  // ② 样本转发 + app 语言记录
  const r = await ask({ type: 'studySample', sample: { mediaKind: 'video', mediaKey: 'web:yt-a', positionMs: 1000, playing: true, speed: 1 } });
  const study = fetches.find((f) => /\/api\/extension\/study$/.test(f.url));
  assert.ok(study && study.body.mediaKey === 'web:yt-a', '样本必须原样 POST /api/extension/study');
  assert.strictEqual(r.ok, true);
});

test('background：app 在 status / 查词响应里下发的语言写进 storage.appLocale（i18n.js 据此跟随）', () => {
  assert.match(BG_SRC, /rememberAppLocale\(data && data\.locale\)/);
  assert.match(BG_SRC, /rememberAppLocale\(data && data\.appLocale\)/);
  assert.match(BG_SRC, /chrome\.storage\.local\.set\(\{ appLocale: tag \}\)/);
});

// ───────── ② 视频沉浸时间 ─────────

function loadStudy(opts) {
  opts = opts || {};
  const stored = Object.assign({ studyTrackVideo: true }, opts.stored);
  const docListeners = Object.create(null);
  const sent = [];
  const intervals = [];
  const videos = [];
  const sandbox = {
    console,
    setInterval: (fn, ms) => { intervals.push({ fn, ms }); return intervals.length; },
    clearInterval: (id) => { if (intervals[id - 1]) intervals[id - 1].fn = null; },
    location: { hostname: 'www.youtube.com', pathname: '/watch', search: '?v=abc' },
    chrome: {
      storage: storageMock(stored),
      runtime: { sendMessage: (msg, cb) => { sent.push(msg); if (cb) cb({ ok: true }); }, lastError: null },
    },
    document: {
      title: '無職転生 第1話 - YouTube',
      addEventListener: (t, fn) => { (docListeners[t] = docListeners[t] || []).push(fn); },
      querySelectorAll: () => videos,
    },
  };
  sandbox.window = sandbox;
  sandbox.window.fushiVideoKey = () => 'yt-abc';
  // 字幕门（subtitle-panel.js 的 fushiSubtitleStudyState）：默认档要求 Fushi / 外挂字幕
  // 正在用，所以壳里默认给「正在用」；验门本身的用例传 opts.subtitle 覆盖，
  // opts.noSubtitleApi 则完全不装这个出口（面板脚本没注入的页面）。
  const subtitle = { value: 'subtitle' in opts ? opts.subtitle : { showing: true, any: true } };
  if (!opts.noSubtitleApi) sandbox.window.fushiSubtitleStudyState = () => subtitle.value;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  vm.runInContext(STUDY_SRC, sandbox, { filename: 'study-tracker.js' });
  const makeVideo = (over) => {
    const listeners = Object.create(null);
    const v = Object.assign({
      tagName: 'VIDEO', isConnected: true, paused: false, ended: false, currentTime: 12.3, duration: 1400, playbackRate: 1,
      getBoundingClientRect: () => ({ width: 1280, height: 720 }),
      addEventListener: (t, fn) => { (listeners[t] = listeners[t] || []).push(fn); },
      removeEventListener: (t, fn) => { const l = listeners[t] || []; const i = l.indexOf(fn); if (i >= 0) l.splice(i, 1); },
      fire: (t) => { for (const fn of (listeners[t] || []).slice()) fn({ target: v }); },
      listeners,
    }, over);
    return v;
  };
  const dispatch = (t, target) => { for (const fn of docListeners[t] || []) fn({ target }); };
  const tick = () => { for (const it of intervals) if (it.fn && it.ms === 1000) it.fn(); };
  const setSubtitle = (value) => { subtitle.value = value; };
  // 还活着的 1 Hz 定时器数（壳里 clearInterval 把 fn 置空）。
  const liveIntervals = () => intervals.filter((it) => it.fn && it.ms === 1000).length;
  const setSetting = (key, value) => { sandbox.chrome.storage.local.set({ [key]: value }); };
  return { sandbox, sent, makeVideo, dispatch, tick, docListeners, setSubtitle, liveIntervals, setSetting, samples: () => sent.filter((m) => m.type === 'studySample').map((m) => m.sample) };
}

test('正片开播：立刻发一个样本，之后每秒一个；mediaKey 带 web: 前缀、身份与字幕轨同一把 key', () => {
  const h = loadStudy();
  const v = h.makeVideo();
  h.dispatch('play', v);
  assert.strictEqual(h.samples().length, 1);
  const s = h.samples()[0];
  assert.strictEqual(s.mediaKind, 'video');
  assert.strictEqual(s.mediaKey, 'web:yt-abc');
  assert.strictEqual(s.title, '無職転生 第1話 - YouTube');
  assert.strictEqual(s.positionMs, 12300);
  assert.strictEqual(s.durationMs, 1400000);
  assert.strictEqual(s.playing, true);
  assert.strictEqual(s.speed, 1);
  assert.strictEqual(s.ended, false);
  v.currentTime = 13.3;
  h.tick();
  assert.strictEqual(h.samples().length, 2);
  assert.strictEqual(h.samples()[1].positionMs, 13300);
});

test('悬停预览 / 小窗 / 短片不追踪；直播（duration=Infinity）追踪且 durationMs=null', () => {
  const h = loadStudy();
  h.dispatch('play', h.makeVideo({ duration: 12 }));
  assert.strictEqual(h.samples().length, 0, '30s 以下的短片不算看片');
  h.dispatch('play', h.makeVideo({ getBoundingClientRect: () => ({ width: 160, height: 90 }) }));
  assert.strictEqual(h.samples().length, 0, '小窗预览不算');
  h.dispatch('play', h.makeVideo({ duration: Infinity }));
  assert.strictEqual(h.samples().length, 1);
  assert.strictEqual(h.samples()[0].durationMs, null);
});

test('暂停发 playing=false 且心跳降频；ended / 页面卸载发 ended=true；关掉设置即停', () => {
  const h = loadStudy();
  const v = h.makeVideo();
  h.dispatch('play', v);
  v.paused = true;
  v.fire('pause');
  assert.strictEqual(h.samples().at(-1).playing, false);
  h.tick();
  assert.strictEqual(h.samples().length, 2, '暂停态不再每秒发');
  v.paused = false;
  v.fire('seeked');
  assert.strictEqual(h.samples().length, 3, 'seek 后立刻补一个样本');
  h.dispatch('pagehide');
  assert.strictEqual(h.samples().at(-1).ended, true, '卸载要给 app 一个停表信号');
  h.tick();
  assert.strictEqual(h.samples().length, 4, '卸载后不再发');
  const h2 = loadStudy();
  const v2 = h2.makeVideo();
  h2.dispatch('play', v2);
  h2.sandbox.chrome.storage.local.set({ studyTrackVideo: false });
  assert.strictEqual(h2.samples().at(-1).ended, true, '关掉设置 = 立刻停表');
  h2.dispatch('play', h2.makeVideo());
  assert.strictEqual(h2.samples().length, 2, '关掉后不再追踪');
});

test('暂停期间每 5 拍一跳心跳；切走 / 切回立刻补发，attending 报人在不在页面前', () => {
  const h = loadStudy();
  const v = h.makeVideo();
  h.dispatch('play', v);
  assert.strictEqual(h.samples()[0].attending, true, '拿不到可见性 / 焦点 API 时当在场');
  v.paused = true;
  v.fire('pause');
  const afterPause = h.samples().length;
  for (let i = 0; i < 4; i++) h.tick();
  assert.strictEqual(h.samples().length, afterPause, '前 4 拍不发');
  h.tick();
  assert.strictEqual(h.samples().length, afterPause + 1, '第 5 拍发一次心跳，app 据此知道会话还活着');
  assert.strictEqual(h.samples().at(-1).playing, false);
  assert.strictEqual(h.samples().at(-1).attending, true);
  // 标签页被切走：立刻补一条 attending=false（app 暂停且人不在即停表）。
  h.sandbox.document.visibilityState = 'hidden';
  h.dispatch('visibilitychange');
  assert.strictEqual(h.samples().length, afterPause + 2);
  assert.strictEqual(h.samples().at(-1).attending, false);
  // 切回但窗口没焦点（焦点在别的 app）：仍不在场。
  h.sandbox.document.visibilityState = 'visible';
  h.sandbox.document.hasFocus = () => false;
  h.dispatch('visibilitychange');
  assert.strictEqual(h.samples().at(-1).attending, false);
  // 本页（含页内查词 iframe）拿回焦点：在场。
  h.sandbox.document.hasFocus = () => true;
  h.dispatch('visibilitychange');
  assert.strictEqual(h.samples().at(-1).attending, true);
  // 播放中照常每秒一条，降频计数清零。
  v.paused = false;
  const beforePlay = h.samples().length;
  h.tick();
  assert.strictEqual(h.samples().length, beforePlay + 1);
  assert.strictEqual(h.samples().at(-1).playing, true);
});

test('样本带上此刻 Fushi 正在出的那一句；没有字幕出口 / 字幕被藏 / ended 时为 null（jk4rTLHPZ_）', () => {
  const h = loadStudy();
  const asked = [];
  h.sandbox.window.fushiSubtitleStudyCue = (posMs) => {
    asked.push(posMs);
    return posMs < 13000 ? { index: 4, startMs: 11000, endMs: 13000, text: 'こんにちは' } : null;
  };
  const v = h.makeVideo();
  h.dispatch('play', v);
  assert.deepStrictEqual(asked, [12300], '按样本自己的位置问');
  assert.strictEqual(JSON.stringify(h.samples()[0].cue),
    JSON.stringify({ index: 4, startMs: 11000, endMs: 13000, text: 'こんにちは' }));
  v.currentTime = 13.3;
  h.tick();
  assert.strictEqual(h.samples().at(-1).cue, null, '句间空隙不带句');
  v.currentTime = 12.5;
  h.sandbox.chrome.storage.local.set({ subtitleHidden: true });
  // 默认档下字幕一藏就停表：最后那条 ended 样本也不带句。
  assert.strictEqual(h.samples().at(-1).ended, true);
  assert.strictEqual(h.samples().at(-1).cue, null);
  const h2 = loadStudy({ stored: { studyTrackVideoCondition: 'always', subtitleHidden: true } });
  h2.sandbox.window.fushiSubtitleStudyCue = () => ({ index: 0, startMs: 0, endMs: 99999, text: 'x' });
  h2.dispatch('play', h2.makeVideo());
  assert.strictEqual(h2.samples()[0].cue, null, '「全都计」档下字幕藏着也不计字');
  const h3 = loadStudy();
  h3.dispatch('play', h3.makeVideo());
  assert.strictEqual(h3.samples()[0].cue, null, '面板没装：不带句');
});

test('同页换视频（key 变）：先给旧视频 ended，再以新 key 开始', () => {
  const h = loadStudy();
  const v = h.makeVideo();
  h.dispatch('play', v);
  h.sandbox.window.fushiVideoKey = () => 'yt-next';
  h.tick();
  const s = h.samples();
  assert.strictEqual(s[1].mediaKey, 'web:yt-abc');
  assert.strictEqual(s[1].ended, true);
  assert.strictEqual(s[2].mediaKey, 'web:yt-next');
  assert.strictEqual(s[2].ended, false);
});

test('manifest 装入顺序：locales/en.js → i18n.js → theme.js 在 content.js 之前，study-tracker.js 在最后', () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, 'manifest.json'), 'utf8'));
  const js = manifest.content_scripts[0].js;
  const idx = (f) => js.indexOf(f);
  assert.ok(idx('locales/en.js') >= 0 && idx('locales/en.js') < idx('i18n.js'));
  assert.ok(idx('i18n.js') < idx('theme.js') && idx('theme.js') < idx('content.js'));
  assert.ok(idx('study-tracker.js') > idx('subtitle-providers.js'), 'study-tracker 依赖 fushiVideoKey');
  assert.ok(idx('study-tracker.js') > idx('subtitle-panel.js'),
    '字幕门读面板的 fushiSubtitleStudyState，面板必须先装');
  const war = manifest.web_accessible_resources.flatMap((r) => r.resources);
  assert.ok(war.includes('locales/*.json'), '各语言字典要能被 content script fetch');
  assert.ok(war.includes('theme.css') && war.includes('i18n.js'), '侧栏被抽屉 iframe 嵌入时要能取到主题/文案脚本');
});

// ───────── ③ 字幕门（什么情况才算入统计；用户 2026-09-21） ─────────

test('默认档：没有 Fushi / 外挂字幕的视频一条样本都不发，有就照常计', () => {
  const none = loadStudy({ subtitle: { showing: false, any: false } });
  none.dispatch('play', none.makeVideo());
  none.tick();
  assert.strictEqual(none.samples().length, 0, '光有视频在播不算沉浸');

  // 面板脚本根本没装（或旧版本没这个出口）：宁可少计，不能默认全计。
  const missing = loadStudy({ noSubtitleApi: true });
  missing.dispatch('play', missing.makeVideo());
  assert.strictEqual(missing.samples().length, 0);

  // 只有站点原生字幕被采样成 live 伪轨（any 真、showing 假）也不算：
  // 用户读的是站点自己的字幕，没经过 Fushi。
  const live = loadStudy({ subtitle: { showing: false, any: true } });
  live.dispatch('play', live.makeVideo());
  assert.strictEqual(live.samples().length, 0);

  const ok = loadStudy();
  ok.dispatch('play', ok.makeVideo());
  assert.strictEqual(ok.samples().length, 1);
});

test('字幕中途才到：从那一刻开始计，不用等下一次 play', () => {
  const h = loadStudy({ subtitle: { showing: false, any: false } });
  const v = h.makeVideo();
  h.dispatch('play', v);
  h.tick();
  h.tick();
  assert.strictEqual(h.samples().length, 0);
  h.setSubtitle({ showing: true, any: true });   // 整集轨拓到 / 用户拖了外挂字幕
  h.tick();
  const s = h.samples();
  assert.strictEqual(s.length, 1, '门一开就开表');
  assert.strictEqual(s[0].ended, false);
  assert.strictEqual(s[0].mediaKey, 'web:yt-abc');
});

test('中途关掉字幕（含 Shift+H 隐藏）立刻停表，放回来又续上', () => {
  const h = loadStudy();
  const v = h.makeVideo();
  h.dispatch('play', v);
  assert.strictEqual(h.samples().length, 1);
  h.setSubtitle({ showing: false, any: false });
  h.tick();
  assert.strictEqual(h.samples().at(-1).ended, true, '字幕关了 = 给 app 停表信号');
  const afterStop = h.samples().length;
  h.tick();
  assert.strictEqual(h.samples().length, afterStop, '停表后不再刷心跳');
  h.setSubtitle({ showing: true, any: true });
  h.tick();
  assert.strictEqual(h.samples().at(-1).ended, false, '字幕又开了 = 续上');

  // Shift+H 把字幕藏了：Fushi 字幕轨还在，但屏幕上一句也看不到。
  const hidden = loadStudy();
  hidden.dispatch('play', hidden.makeVideo());
  hidden.sandbox.chrome.storage.local.set({ subtitleHidden: true });
  assert.strictEqual(hidden.samples().at(-1).ended, true);
  hidden.sandbox.chrome.storage.local.set({ subtitleHidden: false });
  assert.strictEqual(hidden.samples().at(-1).ended, false, '取消隐藏即续上');
});

test('档位：anySubtitle 只要这页有轨就计；always 回到旧行为；未知值回落默认档', () => {
  const any = loadStudy({
    stored: { studyTrackVideoCondition: 'anySubtitle' },
    subtitle: { showing: false, any: true },
  });
  any.dispatch('play', any.makeVideo());
  assert.strictEqual(any.samples().length, 1, '有轨即可，不要求用户已在读');
  assert.strictEqual(any.sandbox.window.fushiStudyTracker.condition, 'anySubtitle');

  const anyNone = loadStudy({
    stored: { studyTrackVideoCondition: 'anySubtitle' },
    subtitle: { showing: false, any: false },
  });
  anyNone.dispatch('play', anyNone.makeVideo());
  assert.strictEqual(anyNone.samples().length, 0, '连一条轨都没有就不计');

  const always = loadStudy({ stored: { studyTrackVideoCondition: 'always' }, noSubtitleApi: true });
  always.dispatch('play', always.makeVideo());
  assert.strictEqual(always.samples().length, 1, 'always 不问字幕');

  const bogus = loadStudy({ stored: { studyTrackVideoCondition: 'whatever' }, noSubtitleApi: true });
  bogus.dispatch('play', bogus.makeVideo());
  assert.strictEqual(bogus.sandbox.window.fushiStudyTracker.condition, 'fushiSubtitle');
  assert.strictEqual(bogus.samples().length, 0, '写歪的值不得静默变成「全都计」');

  // 改档即时生效：正在计的视频换成严格档马上停表。
  const live = loadStudy({ stored: { studyTrackVideoCondition: 'always' }, subtitle: { showing: false, any: false } });
  live.dispatch('play', live.makeVideo());
  assert.strictEqual(live.samples().length, 1);
  live.sandbox.chrome.storage.local.set({ studyTrackVideoCondition: 'fushiSubtitle' });
  assert.strictEqual(live.samples().at(-1).ended, true);
});

test('总开关关掉时，字幕门再怎么变也不重新开表', () => {
  const h = loadStudy({ stored: { studyTrackVideo: false } });
  h.dispatch('play', h.makeVideo());
  assert.strictEqual(h.samples().length, 0);
  h.setSubtitle({ showing: true, any: true });
  h.tick();
  assert.strictEqual(h.samples().length, 0);
});

test('总开关关掉后不再空转每秒定时器；门关着时仍保留（门重开只能靠轮询发现）', () => {
  const h = loadStudy();
  h.dispatch('play', h.makeVideo());
  assert.strictEqual(h.liveIntervals(), 1, '开表时有一个 1 Hz 定时器');
  h.setSubtitle({ showing: false, any: false });
  h.tick();
  assert.strictEqual(h.liveIntervals(), 1, '门关着要留着定时器：门重开不发任何事件');
  h.setSetting('studyTrackVideo', false);
  assert.strictEqual(h.liveIntervals(), 0, '总开关关掉后不留空转定时器');
  const before = h.samples().length;
  h.setSubtitle({ showing: true, any: true });
  h.setSetting('studyTrackVideo', true);
  assert.strictEqual(h.liveIntervals(), 1, '重开靠 storage 事件把表续上（候选还在）');
  assert.ok(h.samples().length > before, '续上后立刻发样本');
});

test('同一页换成另一个 <video> 播：追踪跟过去，不锁死在旧元素上', () => {
  const h = loadStudy();
  const first = h.makeVideo();
  h.dispatch('play', first);
  assert.strictEqual(h.samples().length, 1);
  const second = h.makeVideo({ currentTime: 40 });
  h.dispatch('play', second);
  const s = h.samples();
  assert.strictEqual(s.at(-2).ended, true, '旧的先停表');
  assert.strictEqual(s.at(-1).positionMs, 40000, '新的从它自己的位置开始');
  second.currentTime = 41;
  h.tick();
  assert.strictEqual(h.samples().at(-1).positionMs, 41000, '心跳认的是新那个');
});

// ───────── 反馈 PtsjrnVmH9：网页视频的查词 / 制卡进统计 ─────────

test('study-tracker：identity() 给出正在统计的视频（标题在开表时冻结），停表后为 null', () => {
  const h = loadStudy();
  assert.strictEqual(h.sandbox.window.fushiStudyTracker.identity(), null, '没在统计时不给身份');
  const v = h.makeVideo();
  h.dispatch('play', v);
  h.sandbox.document.title = '(1) 無職転生 第1話 - YouTube';
  assert.deepStrictEqual(
    JSON.parse(JSON.stringify(h.sandbox.window.fushiStudyTracker.identity())),
    { mediaKey: 'web:yt-abc', title: '無職転生 第1話 - YouTube' },
  );
  h.dispatch('pagehide');
  assert.strictEqual(h.sandbox.window.fushiStudyTracker.identity(), null);
});

function loadBackgroundForStudy(opts) {
  opts = opts || {};
  const fetches = [];
  const tabRemoved = [];
  // 浏览器侧的事实：侧边栏上下文（runtime.getContexts）与各窗口的活动标签页（tabs.query）。
  const browser = { contexts: [], activeByWindow: new Map() };
  const sandbox = {
    console, URL, btoa: (s) => Buffer.from(s).toString('base64'),
    setTimeout, clearTimeout, setInterval: () => 0, clearInterval,
    performance: { now: () => 1, timeOrigin: 0 },
    AbortSignal: { timeout: () => null },
    fetch: (url, init) => {
      fetches.push({ url, body: init && init.body ? JSON.parse(init.body) : null });
      return Promise.resolve({
        ok: true, status: 200, headers: { get: () => null },
        text: () => Promise.resolve('{"popupJson":"[]"}'),
        json: () => Promise.resolve({ result: 'success' }),
      });
    },
    importScripts() {},
    chrome: {
      storage: storageMock({}),
      runtime: {
        onMessage: { addListener: (fn) => { sandbox._onMessage = fn; } }, onStartup: { addListener() {} }, onInstalled: { addListener() {} },
        getURL: (r) => 'chrome-extension://x/' + r, id: 'x',
        ...(opts.noGetContexts ? {} : {
          getContexts: (filter) => Promise.resolve(browser.contexts.filter((c) =>
            (!filter.contextTypes || filter.contextTypes.includes(c.contextType)) &&
            (!filter.documentIds || filter.documentIds.includes(c.documentId)))),
        }),
      },
      alarms: { create() {}, onAlarm: { addListener() {} } },
      action: { setBadgeText() {}, setBadgeBackgroundColor() {}, setTitle() {}, onClicked: { addListener() {} } },
      tabs: { onUpdated: { addListener() {} }, onRemoved: { addListener: (fn) => { tabRemoved.push(fn); } }, query: (q) => Promise.resolve(
        q && q.active === true && browser.activeByWindow.has(q.windowId) ? [{ id: browser.activeByWindow.get(q.windowId) }] : []) },
      webNavigation: { onCompleted: { addListener() {} } },
      sidePanel: { setPanelBehavior: () => Promise.resolve(), setOptions() {} },
      offscreen: { hasDocument: () => Promise.resolve(false) },
      cookies: { getAll: () => Promise.resolve([]) },
    },
  };
  sandbox.self = sandbox;
  sandbox.globalThis = sandbox;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  // background 顶层 importScripts 装入的两个真实模块（这个壳不实现 importScripts）。
  sandbox.FUSHI_ADDRESS = require('./connection-address.js');
  sandbox.FUSHI_CONNECTION = require('./connection-diagnostics.js');
  vm.runInContext(BG_SRC, sandbox, { filename: 'background.js' });
  const ask = (msg, tabId) => new Promise((resolve) => {
    sandbox._onMessage(msg, tabId == null ? {} : { tab: { id: tabId } }, resolve);
  });
  // 按 sender 原样发（侧边栏这类扩展页没有 sender.tab，带 id / url / documentId）。
  const askFrom = (msg, sender) => new Promise((resolve) => { sandbox._onMessage(msg, sender, resolve); });
  const last = (re) => fetches.filter((f) => re.test(f.url)).at(-1);
  const sample = (over) => Object.assign({ mediaKind: 'video', mediaKey: 'web:yt-a', title: 'A 第1話', positionMs: 1000, playing: true, speed: 1 }, over);
  return { ask, askFrom, last, sample, browser, removeTab: (id) => { for (const fn of tabRemoved) fn(id); } };
}

test('background：查词 / 制卡带上本标签页正在统计的视频；别的标签页、停表后、关页后都不带', async () => {
  const b = loadBackgroundForStudy();
  const LOOKUP = /\/api\/lookup\/dictionary$/;
  const MINE = /\/api\/mine$/;
  await b.ask({ type: 'lookup', term: '世界' }, 1);
  assert.ok(!('study' in b.last(LOOKUP).body), '没有在统计的视频时不带 study（旧 app 契约不变）');

  await b.ask({ type: 'studySample', sample: b.sample() }, 1);
  // 标题中途变了（通知数前缀）：身份仍是第一条样本的标题，计数不分叉。
  await b.ask({ type: 'studySample', sample: b.sample({ title: '(1) A 第1話' }) }, 1);
  await b.ask({ type: 'lookup', term: '世界' }, 1);
  assert.deepStrictEqual(b.last(LOOKUP).body.study, { mediaKey: 'web:yt-a', title: 'A 第1話' });
  await b.ask({ type: 'mine', fields: { expression: '世界' }, sentence: '世界' }, 1);
  assert.deepStrictEqual(b.last(MINE).body.study, { mediaKey: 'web:yt-a', title: 'A 第1話' });

  await b.ask({ type: 'lookup', term: '世界' }, 2);
  assert.ok(!('study' in b.last(LOOKUP).body), '在别的标签页查的不记到这条视频');
  await b.ask({ type: 'lookup', term: '世界' });
  assert.ok(!('study' in b.last(LOOKUP).body), '无 sender.tab 又无侧边栏背书的消息不归属');

  // 消息显式带的身份（批量队列项入队时冻结）优先。
  await b.ask({ type: 'mineClip', fields: {}, sentence: 's', clipBase64: 'AA==', clipDurationMs: 1000, study: { mediaKey: 'web:nf-9', title: 'N' } }, 1);
  assert.deepStrictEqual(b.last(MINE).body.study, { mediaKey: 'web:nf-9', title: 'N' });

  await b.ask({ type: 'studySample', sample: b.sample({ ended: true }) }, 1);
  await b.ask({ type: 'lookup', term: '世界' }, 1);
  assert.ok(!('study' in b.last(LOOKUP).body), '停表（ended）后不再归属');

  await b.ask({ type: 'studySample', sample: b.sample({ mediaKey: 'web:yt-b', title: 'B' }) }, 3);
  b.removeTab(3);
  await b.ask({ type: 'lookup', term: '世界' }, 3);
  assert.ok(!('study' in b.last(LOOKUP).body), '标签页关了即清');
});

test('YouTube 批量制卡：队列项入队时冻结的 study 随 /api/mine 发出；content 入队与 Netflix 回放都带它', () => {
  assert.match(BG_SRC, /youtubeVideoId: q\.youtubeId,[\s\S]{0,900}study: q\.study &&[^\n]*\n\s*\? \{ mediaKey: q\.study\.mediaKey/);
  const CONTENT_SRC = fs.readFileSync(path.join(__dirname, 'content.js'), 'utf8');
  assert.match(CONTENT_SRC, /tracker\.identity\(\)/, 'fushiEnqueue 要在点击那一刻冻结统计身份');
  assert.match(CONTENT_SRC, /\.\.\.\(study \? \{ study: study \} : \{\}\)/);
  assert.match(CONTENT_SRC, /\.\.\.\(q\.study \? \{ study: q\.study \} : \{\}\)/, 'Netflix 回放生成要透传队列项的 study');
});

test('独立侧边栏查词：按浏览器背书的侧栏窗口 → 该窗口活动标签页归属（拍板 PtsjrnVmH9-sidepanel）', async () => {
  const b = loadBackgroundForStudy();
  const LOOKUP = /\/api\/lookup\/dictionary$/;
  const panel = { id: 'x', url: 'chrome-extension://x/side-panel.html', documentId: 'doc-panel' };
  const lookupFrom = async (sender, extra) => {
    await b.askFrom(Object.assign({ type: 'lookup', term: '世界' }, extra), sender);
    return b.last(LOOKUP).body;
  };
  await b.ask({ type: 'studySample', sample: b.sample() }, 1);
  await b.ask({ type: 'studySample', sample: b.sample({ mediaKey: 'web:yt-b', title: 'B' }) }, 2);
  b.browser.contexts.push({ contextType: 'SIDE_PANEL', documentId: 'doc-panel', windowId: 7, tabId: -1 });
  b.browser.activeByWindow.set(7, 1);

  assert.deepStrictEqual((await lookupFrom(panel)).study, { mediaKey: 'web:yt-a', title: 'A 第1話' },
    '全窗口侧栏：记到所在窗口的活动标签页正在统计的视频');
  b.browser.activeByWindow.set(7, 2);
  assert.deepStrictEqual((await lookupFrom(panel)).study, { mediaKey: 'web:yt-b', title: 'B' },
    '切标签页后以浏览器此刻的活动标签页为准');
  b.browser.activeByWindow.set(7, 5);
  assert.ok(!('study' in await lookupFrom(panel)), '活动标签页没在统计视频就不归属');

  // 侧边栏不许自报：消息里塞 tabId 不起作用。
  assert.ok(!('study' in await lookupFrom(panel, { tabId: 1 })), '自报的 tabId 一律不认');

  // 按标签页打开的侧栏：浏览器给的上下文自带 tabId，直接用它。
  b.browser.contexts.push({ contextType: 'SIDE_PANEL', documentId: 'doc-tab', windowId: 7, tabId: 1 });
  assert.deepStrictEqual((await lookupFrom(Object.assign({}, panel, { documentId: 'doc-tab' }))).study,
    { mediaKey: 'web:yt-a', title: 'A 第1話' });

  b.browser.activeByWindow.set(7, 1);
  assert.ok(!('study' in await lookupFrom(Object.assign({}, panel, { documentId: 'doc-gone' }))),
    '找不到这份侧栏上下文（已关 / 伪造 documentId）不归属');
  assert.ok(!('study' in await lookupFrom(Object.assign({}, panel, { url: 'chrome-extension://x/options.html' }))),
    '只认 side-panel.html 文档');
  assert.ok(!('study' in await lookupFrom(Object.assign({}, panel, { id: 'other-ext' }))),
    '别的扩展发来的不认');
  b.browser.contexts.push({ contextType: 'TAB', documentId: 'doc-tabctx', windowId: 7, tabId: 1 });
  assert.ok(!('study' in await lookupFrom(Object.assign({}, panel, { documentId: 'doc-tabctx' }))),
    '上下文类型不是 SIDE_PANEL 不认');
  // 嵌进网页的侧边栏有 sender.tab：只认那一页，不走窗口活动页。
  await b.askFrom({ type: 'lookup', term: '世界' }, Object.assign({}, panel, { tab: { id: 2 } }));
  assert.deepStrictEqual(b.last(LOOKUP).body.study, { mediaKey: 'web:yt-b', title: 'B' });
});

test('独立侧边栏查词：浏览器没有 runtime.getContexts 时不归属（不猜）', async () => {
  const b = loadBackgroundForStudy({ noGetContexts: true });
  await b.ask({ type: 'studySample', sample: b.sample() }, 1);
  b.browser.activeByWindow.set(7, 1);
  await b.askFrom({ type: 'lookup', term: '世界' },
    { id: 'x', url: 'chrome-extension://x/side-panel.html', documentId: 'doc-panel' });
  assert.ok(!('study' in b.last(/\/api\/lookup\/dictionary$/).body));
});
