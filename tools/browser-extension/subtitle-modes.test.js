const { test } = require('node:test');
const assert = require('node:assert');
const FUSHI_T = require('./scripts/i18n-fixture.js').makeFushiT(); // 文案走 i18n：壳里装 zh-CN 字典
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// 字幕行为守卫：全轨读取侧偏移 / 防剧透模糊 / 悬浮字幕自动查词 /
// 全轨覆盖层 / 快捷键执行端（window.fushiSubtitleShortcut）。
// 在受控 vm 里真加载 subtitle-panel.js，store 预置「检测轨」（非外挂），驱动 200ms tick。

const PANEL = path.join(__dirname, 'subtitle-panel.js');

function makeEl(tag) {
  const el = {
    tagName: (tag || 'div').toUpperCase(),
    _id: '', _attrs: {}, className: '', value: '', title: '', type: '',
    accept: '', files: null, children: [], parentNode: null, handlers: {},
    style: { _props: {}, setProperty(k, v) { this._props[k] = v; }, getPropertyValue(k) { return this._props[k] || ''; } },
    setAttribute(k, v) { el._attrs[k] = String(v); if (k === 'id') el._id = String(v); },
    getAttribute(k) { return k in el._attrs ? el._attrs[k] : null; },
    addEventListener(t, fn) { (el.handlers[t] = el.handlers[t] || []).push(fn); },
    fire(t, ev) { for (const fn of el.handlers[t] || []) fn(ev || { stopPropagation() {} }); },
    appendChild(child) {
      if (child.parentNode) child.parentNode.removeChild(child);
      child.parentNode = el; el.children.push(child); return child;
    },
    removeChild(child) {
      const i = el.children.indexOf(child);
      if (i >= 0) el.children.splice(i, 1);
      child.parentNode = null; return child;
    },
    scrollIntoView() {},
    click() {},
  };
  el.classList = {
    _set: new Set(), add(c) { el.classList._set.add(c); }, remove(c) { el.classList._set.delete(c); },
    toggle(c, on) { on ? el.classList._set.add(c) : el.classList._set.delete(c); }, contains(c) { return el.classList._set.has(c); },
  };
  Object.defineProperty(el, 'id', { get: () => el._id, set: (v) => { el._id = v; el._attrs.id = v; } });
  let text = '';
  Object.defineProperty(el, 'textContent', { get: () => text, set: (v) => { text = v; if (v === '') el.children.length = 0; } });
  return el;
}


// 覆盖层根下有「文字层 + 拖柄」两个子节点，正文在 .fushi-subtitle-overlay-text 里。
function overlayText(el) {
  const text = el && el.children && el.children.find((c) => c.className === 'fushi-subtitle-overlay-text');
  return (text || el).textContent;
}
function findByIdDeep(el, id) {
  if (el._id === id) return el;
  for (const c of el.children || []) { const hit = findByIdDeep(c, id); if (hit) return hit; }
  return null;
}
function findByClassDeep(el, cls, out) {
  out = out || [];
  if (el.className === cls) out.push(el);
  for (const c of el.children || []) findByClassDeep(c, cls, out);
  return out;
}
function findBtnByTitle(el, kw, out) {
  out = out || [];
  if (el.tagName === 'BUTTON' && String(el.title || '').indexOf(kw) >= 0) out.push(el);
  for (const c of el.children || []) findBtnByTitle(c, kw, out);
  return out;
}

function loadPanel(opts) {
  opts = opts || {};
  const src = fs.readFileSync(PANEL, 'utf8');
  const body = makeEl('body');
  const video = {
    currentTime: 0,
    paused: false,
    playbackRate: 1,
    pauseCount: 0,
    playCount: 0,
    pause() { this.paused = true; this.pauseCount++; },
    play() { this.paused = false; this.playCount++; },
    getBoundingClientRect() { return { left: 100, top: 50, width: 800, height: 450 }; },
  };
  const storageListeners = [];
  const runtimeListeners = [];
  const intervals = [];
  const toasts = [];
  const storageSets = [];
  const clipboard = [];
  const lookups = [];
  let autoLookupResets = 0;
  const windowObj = {
    fushiT: FUSHI_T,
    fushiEpisodeCues: opts.store || {},
    postMessage() {},
    addEventListener() {},
    fushiToast: (m) => toasts.push(m),
    fushiLookupAtPoint: (...args) => lookups.push(args),
    fushiResetAutoLookupDedupe: () => { autoLookupResets++; },
  };
  // 同 external-subtitle.test.js：覆盖层挂在 documentElement 上，fake 补真实树形。
  const htmlRoot = makeEl('html');
  htmlRoot.appendChild(body);
  const documentObj = {
    body,
    documentElement: htmlRoot,
    fullscreenElement: null,
    addEventListener() {},
    getElementById: (id) => findByIdDeep(htmlRoot, id),
    querySelector: (sel) => (sel === 'video' ? video : null),
    querySelectorAll: () => [],
    createElement: (t) => makeEl(t),
    createDocumentFragment: () => makeEl('fragment'),
  };
  const sandbox = {
    window: windowObj,
    document: documentObj,
    location: { hostname: opts.hostname || 'example.com', pathname: opts.pathname || '/video/1', origin: 'https://example.com' },
    setInterval: (fn, ms) => { intervals.push({ fn, ms }); return intervals.length; },
    clearInterval() {},
    navigator: { clipboard: { writeText: (t) => { clipboard.push(t); return { then() {} }; } } },
    chrome: {
      storage: {
        local: {
          get: (key, cb) => { if (typeof cb === 'function') { cb(opts.stored || {}); return undefined; } return { then(res) { res(opts.stored || {}); } }; },
          set: (obj) => { storageSets.push(obj); },
        },
        onChanged: { addListener: (fn) => storageListeners.push(fn) },
      },
      runtime: {
        lastError: null,
        sendMessage() {},
        onMessage: { addListener: (fn) => runtimeListeners.push(fn) },
      },
    },
  };
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'subtitle-adapters.js'), 'utf8'), sandbox, { filename: 'subtitle-adapters.js' }); // manifest：先于 subtitle-panel.js（共享轨判据）
  vm.runInContext(src, sandbox, { filename: 'subtitle-panel.js' });
  function message(payload) {
    let response;
    for (const listener of runtimeListeners) {
      listener(payload, {}, (value) => { response = value; });
      if (response !== undefined) break;
    }
    return response;
  }
  return {
    body, video, windowObj, toasts, storageSets, clipboard, lookups,
    autoLookupResets: () => autoLookupResets,
    panel: () => findByIdDeep(body, 'fushi-subtitle-panel'),
    overlay: () => findByIdDeep(htmlRoot, 'fushi-subtitle-overlay'),
    tick: () => { const t = intervals.find((it) => it.ms === 200); if (t) t.fn(); },
    shortcut: (a) => windowObj.fushiSubtitleShortcut(a),
    message,
  };
}

// 预置「检测轨」（非外挂）：ja 轨两句 1.0–2.0s / 4.0–5.0s。
function jaStore() {
  return {
    'example.com/video/1|ja': [
      { startMs: 1000, endMs: 2000, text: '走り出した' },
      { startMs: 4000, endMs: 5000, text: 'こんにちは' },
    ],
  };
}

test('检测轨也有时轴偏移：读取侧平移，store 不动', () => {
  const h = loadPanel({ stored: { netflixSubtitlePanel: true }, store: jaStore() });
  const state = h.message({ type: 'fushiSubtitleSidePanelOffset', deltaMs: 500 });
  assert.strictEqual(h.windowObj.fushiEpisodeCues['example.com/video/1|ja'][0].startMs, 1000,
    'store 保持原始 cue');
  assert.strictEqual(state.cues[0].startMs, 1500, 'Side Panel 读取偏移后的 cue');
  h.message({ type: 'fushiSubtitleSidePanelSeek', ms: state.cues[0].startMs });
  assert.strictEqual(h.video.currentTime, 1.5, '行 seek 用偏移后的 1500ms');
});

// 反馈 5--0DoqVYw：主副字幕分开模糊。副字幕行单独糊住时，在主字幕上悬停（查词）不得露出译文。
function loadDualSubtitles(blur) {
  const h = loadPanel({
    stored: { netflixSubtitlePanel: true, subtitleOverlayAllTracks: true, subtitleOverlayBlur: blur },
    store: {
      'example.com/video/1|ja': [{ startMs: 1000, endMs: 3000, text: '走り出した' }],
      'example.com/video/1|en': [{ startMs: 1000, endMs: 2000, text: 'I ran' }],
    },
  });
  h.message({ type: 'fushiSubtitleSidePanelSelectTrack', lang: 'ja' });
  h.message({ type: 'fushiSubtitleSidePanelSelectTrack', lang: 'en', secondary: true });
  h.video.currentTime = 1.5;
  h.tick();
  const lines = () => h.overlay().children[0].children.map((line) => ({
    text: line.textContent,
    blurred: line.className.split(' ').includes('fushi-subtitle-overlay-line-blurred'),
  }));
  return { h, lines };
}

test('只模糊副字幕 / 只模糊主字幕：按行糊住，在另一行悬停不露出来', () => {
  for (const target of ['secondary', 'primary']) {
    const { h, lines } = loadDualSubtitles(target);
    const expected = [
      { text: '走り出した', blurred: target === 'primary' },
      { text: 'I ran', blurred: target === 'secondary' },
    ];
    assert.deepStrictEqual(lines(), expected, target);
    assert.strictEqual(h.overlay().style.filter, '', '整块不糊');
    h.overlay().fire('mouseenter');
    assert.deepStrictEqual(lines(), expected, '指针进了覆盖层但没落在被糊的那一行：仍糊着（行自己的 :hover 才放开）');
  }
  assert.match(fs.readFileSync(path.join(__dirname, 'vendor/content.css'), 'utf8'),
    /overlay-line-blurred \{\s*filter: blur\(6px\);\s*\}[\s\S]*?overlay-line-blurred:hover \{\s*filter: none;/);
});

test('只模糊主字幕：副字幕先结束、画面只剩主字幕时整块仍糊着；只模糊副字幕则整块清晰', () => {
  for (const [target, filter] of [['primary', 'blur(6px)'], ['secondary', '']]) {
    const { h } = loadDualSubtitles(target);
    h.video.currentTime = 2.5;
    h.tick();
    assert.strictEqual(overlayText(h.overlay()), '走り出した');
    assert.strictEqual(h.overlay().style.filter, filter, target);
  }
});

test('主副都模糊 / 都不模糊：整块一个状态，行上不打标记', () => {
  for (const [target, filter] of [['both', 'blur(6px)'], [true, 'blur(6px)'], ['none', ''], [false, ''], ['bogus', '']]) {
    const { h, lines } = loadDualSubtitles(target);
    assert.deepStrictEqual(lines().map((l) => l.blurred), [false, false], String(target));
    assert.strictEqual(h.overlay().style.filter, filter, String(target));
  }
});

test('全轨覆盖层 + 防剧透模糊 + 悬浮字幕自动查词', () => {
  const off = loadPanel({ stored: { netflixSubtitlePanel: true }, store: jaStore() });
  off.video.currentTime = 1.5;
  off.tick();
  assert.strictEqual(off.overlay(), null, '未开全轨覆盖层时检测轨不叠字');

  const h = loadPanel({
    stored: {
      netflixSubtitlePanel: true, subtitleOverlayAllTracks: true,
      // 存量布尔 true（旧开关）读成「主字幕和副字幕」。
      subtitleOverlayBlur: true, subtitleOverlayAutoLookup: true,
    },
    store: jaStore(),
  });
  h.video.currentTime = 1.5;
  h.tick();
  const overlay = h.overlay();
  assert.ok(overlay, '开启全轨覆盖层后检测轨应叠字');
  assert.strictEqual(overlayText(overlay), '走り出した');
  assert.strictEqual(overlay.style.filter, 'blur(6px)', '防剧透默认模糊');
  overlay.fire('mouseenter');
  assert.strictEqual(overlay.style.filter, '', '悬停即清晰');
  assert.strictEqual(h.video.paused, false, '只悬停不得暂停，暂停已改为查词时触发');
  overlay.fire('mousemove', { clientX: 300, clientY: 400 });
  assert.strictEqual(h.lookups.length, 1, '悬浮字幕内移动应自动查词');
  assert.strictEqual(h.lookups[0][2].startMs, 1000);
  assert.strictEqual(h.lookups[0][2].endMs, 2000);
  assert.strictEqual(h.lookups[0][2].text, '走り出した');
  assert.strictEqual(h.lookups[0][3].auto, true,
    '自动查词应携带当前 cue 精确窗与 auto 去重标记');
  overlay.fire('mousemove', { clientX: 302, clientY: 402 });
  assert.strictEqual(h.lookups.length, 1, '4px 内抖动不得重复查词');
  overlay.fire('mouseleave');
  assert.strictEqual(overlay.style.filter, 'blur(6px)', '移开重新模糊');
  assert.strictEqual(h.autoLookupResets(), 1, '移开应复位自动查词同词去重');
});

test('快捷键执行端：上一句/下一句/重播/复制/偏移', () => {
  const h = loadPanel({ stored: { netflixSubtitlePanel: true }, store: jaStore() });
  // 下一句：0ms → 句 1 句首。
  assert.strictEqual(h.shortcut('next-cue'), true);
  assert.strictEqual(h.video.currentTime, 1);
  // 上一句：严格「当前句的前一条」（DudosCydv0，与 App BUG-3791 同口径）——句 2 中后段 → 句 1 句首，
  // 不因已进句超过某阈值而先回本句句首。
  h.video.currentTime = 4.8;
  assert.strictEqual(h.shortcut('prev-cue'), true);
  assert.strictEqual(h.video.currentTime, 1);
  // 重播本句：句内任意位置回句首。
  h.video.currentTime = 1.8;
  assert.strictEqual(h.shortcut('replay-cue'), true);
  assert.strictEqual(h.video.currentTime, 1);
  // 复制当前句到剪贴板（Fushi 剪贴板监看联动）。
  h.video.currentTime = 1.5;
  assert.strictEqual(h.shortcut('copy-cue'), true);
  assert.deepStrictEqual(h.clipboard, ['走り出した']);
  // 偏移快捷键：+100ms 两次 → 行 seek 用 1200ms。
  assert.strictEqual(h.shortcut('offset-plus'), true);
  assert.strictEqual(h.shortcut('offset-plus'), true);
  const state = h.message({ type: 'fushiSubtitleSidePanelState', includeCues: true });
  h.message({ type: 'fushiSubtitleSidePanelSeek', ms: state.cues[0].startMs });
  assert.strictEqual(h.video.currentTime, 1.2);
  assert.ok(h.toasts.some((t) => t.indexOf('+0.2s') >= 0), '偏移量应有 toast 反馈');
});

test('Dbd86l4kA-：暂停时按「重播本句」起播，上一句 / 下一句保持暂停', () => {
  const h = loadPanel({ stored: { netflixSubtitlePanel: true }, store: jaStore() });
  h.video.paused = true;
  h.video.currentTime = 4.5;
  assert.strictEqual(h.shortcut('prev-cue'), true);
  assert.strictEqual(h.video.paused, true, '上一句只跳不播');
  assert.strictEqual(h.shortcut('next-cue'), true);
  assert.strictEqual(h.video.paused, true, '下一句只跳不播');
  h.video.currentTime = 1.8;
  assert.strictEqual(h.shortcut('replay-cue'), true);
  assert.strictEqual(h.video.currentTime, 1);
  assert.strictEqual(h.video.paused, false, '重播本句一律起播');
  assert.strictEqual(h.video.playCount, 1);
  // 本来就在播：不重复调 play()。
  h.video.currentTime = 1.5;
  assert.strictEqual(h.shortcut('replay-cue'), true);
  assert.strictEqual(h.video.playCount, 1);
});

function threeCueStore() {
  return {
    'example.com/video/1|ja': [
      { startMs: 1000, endMs: 2000, text: '一' },
      { startMs: 2000, endMs: 4000, text: '二' }, // 与句一首尾相接
      { startMs: 5000, endMs: 6000, text: '三' },
    ],
  };
}

test('上一句是严格的前一条：句内任意位置、句间空隙、首句内（DudosCydv0）', () => {
  const h = loadPanel({ stored: { netflixSubtitlePanel: true }, store: threeCueStore() });
  // 句三里已播 900ms（旧实现 now-600 命中句三自己 → 只回本句句首）。
  h.video.currentTime = 5.9;
  assert.strictEqual(h.shortcut('prev-cue'), true);
  assert.strictEqual(h.video.currentTime, 2, '应到句二句首，而不是回句三句首');
  // 刚进句三 100ms：同样到句二。
  h.video.currentTime = 5.1;
  assert.strictEqual(h.shortcut('prev-cue'), true);
  assert.strictEqual(h.video.currentTime, 2);
  // 句二与句三之间的空隙（4.5s）：上一句 = 刚播完的句二。
  h.video.currentTime = 4.5;
  assert.strictEqual(h.shortcut('prev-cue'), true);
  assert.strictEqual(h.video.currentTime, 2);
  // 首句中段：没有上一句，放行给站点。
  h.video.currentTime = 1.5;
  assert.strictEqual(h.shortcut('prev-cue'), false);
  assert.strictEqual(h.video.currentTime, 1.5);
});

test('seek 落在目标句句首前几毫秒，再按上一句仍只退一句（锚点）', () => {
  const h = loadPanel({ stored: { netflixSubtitlePanel: true }, store: threeCueStore() });
  h.video.currentTime = 5.5;
  assert.strictEqual(h.shortcut('prev-cue'), true);
  assert.strictEqual(h.video.currentTime, 2);
  // 播放器把 seek 落在句二 startMs 前 5ms——按位置那是句一（首尾相接）。
  h.video.currentTime = 1.995;
  assert.strictEqual(h.shortcut('prev-cue'), true);
  assert.strictEqual(h.video.currentTime, 1, '应只退到句一，不能因落点偏早而被当成已在句一');
  // 下一句同样认锚点：落在句一句首前 5ms 时按下一句到句二，不重复跳回句一。
  h.video.currentTime = 0.995;
  assert.strictEqual(h.shortcut('next-cue'), true);
  assert.strictEqual(h.video.currentTime, 2);
});
