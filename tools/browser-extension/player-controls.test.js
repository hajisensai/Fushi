// player-controls.js 行为守卫：播放器控制栏里的 Fushi 字幕按钮 + 菜单。
//
// 这个模块的价值全在「不另立一套状态」上，所以测试的重心不是「点了会不会有反应」，而是
//   ① 覆盖层总开关的写法与工具栏弹窗**同一份语义**（交叉比对真实的 action-popup 实现，
//      不是比对一份抄来的期望值——那样两边一起错就一起绿）；
//   ② 隐藏字幕**不自己写盘**（那份状态归 content.js 独占）；
//   ③ 外观改动等于默认时**删键**而不是写等值对象；
//   ④ 外观控件的上下限取自 fushiSubtitleStyle，不在本文件里硬编码。
// 文案走 i18n：壳里装 zh-CN 字典，与仓库既有测试同口径。
const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const FUSHI_T = require('./scripts/i18n-fixture.js').makeFushiT();
const SRC = fs.readFileSync(path.join(__dirname, 'player-controls.js'), 'utf8');
const MANIFEST = require('./manifest.json');
const { fushiOverlayToggleWrite } = require('./vendor/action-popup.js');

// 纯函数面：node 里 window/document 都没有，模块自己在 DOM 段之前 return，require 即可拿到 API。
globalThis.fushiT = FUSHI_T;
const PC = require('./player-controls.js');

// ── 手搓 DOM（无 jsdom，与仓库其余测试同一路数） ────────────────────────────────
function makeEl(tag) {
  const el = {
    tagName: String(tag || 'div').toUpperCase(),
    id: '',
    className: '',
    children: [],
    parentNode: null,
    handlers: {},
    attrs: {},
    dataset: {},
    hidden: false,
    title: '',
    type: '',
    value: '',
    offsetWidth: 288,
    offsetHeight: 300,
    style: {},
    setAttribute(name, value) {
      this.attrs[name] = String(value);
      if (name === 'id') this.id = String(value);
    },
    getAttribute(name) { return Object.prototype.hasOwnProperty.call(this.attrs, name) ? this.attrs[name] : null; },
    removeAttribute(name) { delete this.attrs[name]; },
    addEventListener(type, fn) { (this.handlers[type] = this.handlers[type] || []).push(fn); },
    appendChild(child) {
      if (child.parentNode) child.parentNode.removeChild(child);
      child.parentNode = this;
      this.children.push(child);
      return child;
    },
    insertBefore(child, before) {
      // 真 DOM 的语义是「移动」：已在树上的同一节点先被摘下来再插回去。壳里必须
      // 照做，否则「每秒重插同一个节点」这类 bug 在测试里只会表现成节点变多，
      // 或者干脆看不出来。
      if (child.parentNode) child.parentNode.removeChild(child);
      child.parentNode = this;
      const at = before ? this.children.indexOf(before) : -1;
      if (at < 0) this.children.push(child); else this.children.splice(at, 0, child);
      child.insertCount = (child.insertCount || 0) + 1;
      return child;
    },
    removeChild(child) {
      this.children = this.children.filter((it) => it !== child);
      child.parentNode = null;
    },
    contains(node) {
      if (node === this) return true;
      return (this.children || []).some((c) => c.contains && c.contains(node));
    },
    closest(sel) {
      let cur = this;
      while (cur) {
        if (cur.matches && cur.matches(sel)) return cur;
        cur = cur.parentNode;
      }
      return null;
    },
    matches(sel) {
      const classes = String(this.className || '').split(/\s+/).filter(Boolean);
      return String(sel).split(',').map((s) => s.trim()).some((s) => {
        if (s.startsWith('.')) return classes.includes(s.slice(1));
        if (s.startsWith('[')) {
          const m = /^\[([^=\]]+)="([^"]*)"\]$/.exec(s);
          return !!m && this.attrs[m[1]] === m[2];
        }
        return this.tagName === s.toUpperCase();
      });
    },
    querySelector(sel) { return queryIn(this, sel); },
    querySelectorAll(sel) { return findAll(this, (el) => el !== this && el.matches && el.matches(sel)); },
    getBoundingClientRect() {
      return this.rect || { left: 0, right: 0, top: 0, bottom: 0, width: 0, height: 0 };
    },
    click() { for (const fn of this.handlers.click || []) fn({ stopPropagation() {}, preventDefault() {} }); },
  };
  el.classList = {
    add(name) { if (!el.className.split(/\s+/).includes(name)) el.className = (el.className + ' ' + name).trim(); },
    remove(name) { el.className = el.className.split(/\s+/).filter((c) => c && c !== name).join(' '); },
    contains(name) { return el.className.split(/\s+/).includes(name); },
    toggle(name, on) { if (on) el.classList.add(name); else el.classList.remove(name); },
  };
  // insertBefore(node, parent.firstChild) 是「插到最前」的标准写法，壳里得有这个属性，
  // 否则 before 恒为 undefined、一律追加到末尾，测试会把真实的插入位置测成假的。
  Object.defineProperty(el, 'firstChild', {
    get() { return el.children.length ? el.children[0] : null; },
    configurable: true,
  });
  Object.defineProperty(el, 'nextSibling', {
    get() {
      const sibs = (el.parentNode && el.parentNode.children) || [];
      const at = sibs.indexOf(el);
      return at >= 0 && at + 1 < sibs.length ? sibs[at + 1] : null;
    },
    configurable: true,
  });
  // textContent = '' 是模块清空重绘的手段，必须真的把子节点扔掉。
  Object.defineProperty(el, 'textContent', {
    get() { return el._text || ''; },
    set(v) { el._text = String(v); el.children = []; },
    configurable: true,
  });
  return el;
}

function walk(root, fn) {
  if (fn(root)) return root;
  for (const c of root.children || []) {
    const hit = walk(c, fn);
    if (hit) return hit;
  }
  return null;
}

function queryIn(root, sel) {
  return walk(root, (el) => el !== root && el.matches && el.matches(sel));
}

// 被测模块跑在 vm realm 里，它造的对象原型来自那个 realm，deepStrictEqual 会因此判不等。
// 比较前统一搬回本 realm，只比键值。
function plain(o) { return Object.assign({}, o); }

function findAll(root, pred, out = []) {
  if (pred(root)) out.push(root);
  for (const c of root.children || []) findAll(c, pred, out);
  return out;
}

const STYLE_STUB = {
  KEY: 'subtitleStyle',
  DEFAULTS: { fontScale: 100, lineHeight: 145, textAlign: 'center', shadow: 'soft', textColor: '', backgroundColor: '', backgroundOpacity: 72, boxAutoFit: true },
  LIMITS: { fontScale: [50, 300], lineHeight: [100, 250], backgroundOpacity: [0, 100] },
  DEFAULT_TEXT_COLOR: '#f7f8f2',
  DEFAULT_BACKGROUND_COLOR: '#0c0f0d',
  normalize(v) {
    const c = Object.assign({}, this.DEFAULTS, v || {});
    for (const k of Object.keys(this.LIMITS)) {
      const [lo, hi] = this.LIMITS[k];
      c[k] = Math.min(hi, Math.max(lo, Number(c[k])));
    }
    return c;
  },
  isDefault(v) {
    const n = this.normalize(v);
    return Object.keys(this.DEFAULTS).every((k) => n[k] === this.DEFAULTS[k]);
  },
};

function load(options = {}) {
  const body = makeEl('body');
  const video = makeEl('video');
  video.rect = options.videoRect || { left: 0, right: 1280, top: 0, bottom: 720, width: 1280, height: 720 };
  video.clientWidth = 1280;
  video.clientHeight = 720;
  video.duration = 600;

  // 站点播放器：<div class="html5-video-player"><video><div class="ytp-right-controls"><button/></div></div>
  const player = makeEl('div');
  player.className = 'html5-video-player';
  const rightControls = makeEl('div');
  rightControls.className = 'ytp-right-controls';
  const siteButton = makeEl('button');
  siteButton.className = 'ytp-settings-button';
  if (options.netflixFullscreenControl) siteButton.setAttribute('data-uia', options.netflixFullscreenControl);
  rightControls.appendChild(siteButton);
  if (options.netflixCanvasRect) {
    const canvas = makeEl('div');
    canvas.setAttribute('data-uia', 'video-canvas');
    canvas.rect = options.netflixCanvasRect;
    canvas.appendChild(video);
    player.appendChild(canvas);
  } else {
    player.appendChild(video);
  }
  player.appendChild(rightControls);
  if (options.site !== 'none') body.appendChild(player);

  const sets = [];
  const removes = [];
  const sent = [];
  const shortcuts = [];
  let hideToggles = 0;
  const picks = [];
  const offsets = [];
  const toasts = [];
  const trackState = options.tracks || { tracks: [], active: null, offsetMs: 0 };
  const storageListeners = [];
  const docListeners = {};
  let timer = null;

  const windowObject = {
    fushiT: FUSHI_T,
    fushiSubtitleStyle: STYLE_STUB,
    fushiEpisodeCues: options.store || {},
    fushiVideoKey() { return 'yt:abc'; },
    fushiSubtitleShortcut(action) { shortcuts.push(action); return true; },
    fushiToggleSubtitleHiding() { hideToggles += 1; return true; },
    fushiSubtitleTrackList() { return trackState; },
    fushiSubtitleSelectTrack(lang) { picks.push(lang); trackState.active = lang; return true; },
    fushiSubtitleSetOffset(ms) {
      if (!trackState.active) return false;
      offsets.push(ms); trackState.offsetMs = ms; return true;
    },
    fushiToast(t) { toasts.push(t); },
    innerWidth: 1280,
    innerHeight: 720,
    addEventListener() {},
  };
  Object.assign(windowObject, options.window || {});
  const documentObject = {
    body,
    fullscreenElement: null,
    documentElement: body,
    addEventListener(type, fn) { (docListeners[type] = docListeners[type] || []).push(fn); },
    createElement: makeEl,
    querySelector(sel) {
      if (sel === 'video') return options.noVideo ? null : video;
      return queryIn(body, sel);
    },
    querySelectorAll(sel) { return body.querySelectorAll(sel); },
  };
  if (options.configurePlayer) options.configurePlayer({ player, rightControls, siteButton, documentObject });
  const sandbox = {
    window: windowObject,
    document: documentObject,
    location: { hostname: options.hostname || 'www.youtube.com' },
    setInterval(fn) { timer = fn; return 1; },
    clearInterval() {},
    setTimeout(fn) { fn(); return 1; },
    clearTimeout() {},
    chrome: {
      runtime: {
        getURL(p) { return 'chrome-extension://x/' + p; },
        sendMessage(m) { sent.push(m); },
      },
      storage: {
        local: {
          get(_keys, cb) { cb(options.stored || {}); },
          set(obj) { sets.push(obj); },
          remove(key) { removes.push(key); },
        },
        onChanged: { addListener(fn) { storageListeners.push(fn); } },
      },
    },
  };
  sandbox.self = sandbox;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.runInNewContext(SRC, sandbox, { filename: 'player-controls.js' });

  const api = sandbox.FUSHI_PLAYER_CONTROLS;
  function button() { return walk(body, (el) => el.id === 'fushi-player-btn'); }
  function menu() { return walk(body, (el) => el.id === 'fushi-player-controls'); }
  function rowFor(id) {
    const m = menu();
    return m ? walk(m, (el) => el.dataset && el.dataset.item === id) : null;
  }
  function changed(obj) {
    const changes = {};
    for (const k of Object.keys(obj)) changes[k] = { newValue: obj[k] };
    for (const fn of storageListeners) fn(changes, 'local');
  }
  return {
    api, body, video, rightControls, siteButton, sets, removes, sent, shortcuts, menu, button, rowFor, changed,
    doc: documentObject,
    hideToggles: () => hideToggles,
    picks, offsets, toasts, trackState,
    tick: () => timer && timer(),
    fire(type, ev) { for (const fn of docListeners[type] || []) fn(ev); },
  };
}

// ── 纯函数 ────────────────────────────────────────────────────────────────────

test('siteOf：只认 YouTube / Netflix，其余走通用路径（不被相似域名骗到）', () => {
  assert.strictEqual(PC.siteOf('www.youtube.com'), 'youtube');
  assert.strictEqual(PC.siteOf('m.youtube.com'), 'youtube');
  assert.strictEqual(PC.siteOf('youtu.be'), 'youtube');
  assert.strictEqual(PC.siteOf('www.netflix.com'), 'netflix');
  assert.strictEqual(PC.siteOf('NETFLIX.COM'), 'netflix');
  // 后缀拼接型假域名：notyoutube.com / netflix.com.evil.example 都不是站点本身。
  assert.strictEqual(PC.siteOf('notyoutube.com'), '');
  assert.strictEqual(PC.siteOf('netflix.com.evil.example'), '');
  assert.strictEqual(PC.siteOf('example.com'), '');
  assert.strictEqual(PC.siteOf(''), '');
});

test('覆盖层总开关：与工具栏弹窗是同一份语义（交叉比对真实实现，不是抄来的期望值）', () => {
  for (const currentlyOn of [true, false]) {
    assert.deepStrictEqual(
      PC.overlayToggleWrite(currentlyOn),
      fushiOverlayToggleWrite(currentlyOn),
      '播放器菜单与工具栏弹窗必须写出完全相同的键值，否则同一个开关在两处语义分岔',
    );
  }
  // 关→开要顺带打开能力总门，否则从没开过侧边栏的用户单开覆盖层等于什么都不发生。
  assert.strictEqual(PC.overlayToggleWrite(false).netflixSubtitlePanel, true);
  // 开→关只翻自己，不把总门一起关掉（用户可能还在用侧边栏列表）。
  assert.deepStrictEqual(PC.overlayToggleWrite(true), { subtitleOverlayEnabled: false });
});

test('menuModel：总开关关掉时从属项置灰，隐藏字幕不受影响', () => {
  const on = PC.menuModel({ overlayOn: true });
  assert.deepStrictEqual(
    on.map((i) => i.id),
    ['overlay', 'replaceNative', 'allTracks', 'background', 'hidden', 'mask', 'maskEdit', 'study', 'favLine', 'favVideo', 'track', 'list', 'offset', 'autoAlign', 'style', 'settings'],
  );
  // 「收藏当前句」只在有当前句时可点（KGC1ifR1a3）、「自动对轴」只在有 Fushi 字幕轨时可点
  // （0wkJImhZUp：没轨就没东西可对），其余项开总开关时全可用。
  assert.ok(on.every((i) => i.id === 'favLine' || i.id === 'autoAlign' || !i.disabled));
  const withTrack = Object.fromEntries(PC.menuModel({ overlayOn: true, hasTrack: true }).map((i) => [i.id, i]));
  assert.ok(!withTrack.autoAlign.disabled);
  assert.strictEqual(withTrack.autoAlign.icon, 'auto_awesome');

  const off = PC.menuModel({ overlayOn: false });
  const byId = Object.fromEntries(off.map((i) => [i.id, i]));
  for (const id of ['replaceNative', 'allTracks', 'background']) {
    assert.strictEqual(byId[id].disabled, true, id + ' 只在覆盖层出画时有意义');
  }
  // 隐藏字幕藏的是站点原生字幕，与我们的覆盖层开关无关，任何时候都可用。
  assert.ok(!byId.hidden.disabled);
  assert.ok(!byId.overlay.disabled);
});

test('menuModel：收藏当前句 / 收藏视频反映已收藏状态（KGC1ifR1a3）', () => {
  const byId = (s) => Object.fromEntries(PC.menuModel(s).map((i) => [i.id, i]));
  const none = byId({ overlayOn: true });
  assert.strictEqual(none.favLine.disabled, true, '没有当前句不能收藏');
  assert.strictEqual(none.favLine.icon, 'star');
  assert.strictEqual(none.favVideo.on, false);
  const fav = byId({ overlayOn: true, lineText: '夏が来た', lineFavorited: true, videoFavorited: true });
  assert.strictEqual(fav.favLine.disabled, false);
  assert.strictEqual(fav.favLine.icon, 'star_fill');
  assert.notStrictEqual(fav.favLine.label, none.favLine.label, '已收藏时换成「取消收藏」文案');
  assert.strictEqual(fav.favLine.detail, '夏が来た');
  assert.strictEqual(fav.favVideo.on, true);
  const long = byId({ overlayOn: true, lineText: 'あ'.repeat(50) });
  assert.strictEqual(long.favLine.detail, 'あ'.repeat(40) + '…');
  assert.strictEqual(long.favLine.label, none.favLine.label);
});

test('menuModel：只有「开着却什么都不画」那一种状态才给提示，其余一律不出现', () => {
  const base = { overlayOn: true, hasTrack: true, externalTrack: false, replaceNative: false, allTracks: false, hidden: false };
  const ids = (s) => PC.menuModel(s).map((i) => i.id);
  assert.ok(ids(base).includes('hint'), '站点自带轨 + 未替代 + 未全轨叠加 = 覆盖层确实不出画');
  // 任一条件不成立，提示都是错的（说了用户看不到的事）。
  assert.ok(!ids(Object.assign({}, base, { overlayOn: false })).includes('hint'));
  assert.ok(!ids(Object.assign({}, base, { hasTrack: false })).includes('hint'));
  assert.ok(!ids(Object.assign({}, base, { externalTrack: true })).includes('hint'), '外挂轨无条件出画');
  assert.ok(!ids(Object.assign({}, base, { replaceNative: true })).includes('hint'));
  assert.ok(!ids(Object.assign({}, base, { allTracks: true })).includes('hint'));
  assert.ok(!ids(Object.assign({}, base, { hidden: true })).includes('hint'), '用户主动藏了字幕就不该被劝开');
});

test('placeMenu：默认压在按钮上方右对齐；上方不够翻到下方；两边都不够仍夹在视口内', () => {
  const btn = { left: 1100, right: 1160, top: 600, bottom: 640 };
  const size = { width: 288, height: 300 };
  const view = { width: 1280, height: 720 };
  const above = PC.placeMenu(btn, size, view);
  assert.strictEqual(above.left, 1160 - 288, '右缘对齐按钮右缘');
  assert.strictEqual(above.top, 600 - 8 - 300, '底边压在按钮上方 8px');

  // 按钮贴顶：上方放不下，下方放得下 → 翻到下方。
  const high = PC.placeMenu({ left: 1100, right: 1160, top: 10, bottom: 50 }, size, view);
  assert.strictEqual(high.top, 58);

  // 视口比菜单还矮：两边都放不下，不得滑出画面。
  const tiny = PC.placeMenu({ left: 100, right: 160, top: 10, bottom: 50 }, size, { width: 320, height: 200 });
  assert.ok(tiny.top >= 8 && tiny.left >= 8);
  assert.ok(tiny.left + size.width <= 320 + 288, '左缘被夹住（窄视口下允许右侧溢出，但不许整块跑掉）');

  // 按钮贴左缘时菜单不能算出负数左边距。
  const leftEdge = PC.placeMenu({ left: 0, right: 40, top: 600, bottom: 640 }, size, view);
  assert.strictEqual(leftEdge.left, 8);
});

test('stylePatchWrite：等于默认就删键，不写一份等值对象；越界值经 normalize 夹住', () => {
  const def = PC.stylePatchWrite({ fontScale: 140 }, { fontScale: 100 }, STYLE_STUB);
  assert.strictEqual(def.remove, 'subtitleStyle');
  assert.ok(!def.set);

  const set = PC.stylePatchWrite(null, { fontScale: 140 }, STYLE_STUB);
  assert.strictEqual(set.set, 'subtitleStyle');
  assert.strictEqual(set.value.fontScale, 140);

  const clamped = PC.stylePatchWrite(null, { fontScale: 9999 }, STYLE_STUB);
  assert.strictEqual(clamped.value.fontScale, 300);
});

test('styleControls：上下限全部取自 fushiSubtitleStyle，本模块不另存一份', () => {
  const controls = PC.styleControls(STYLE_STUB);
  const byId = Object.fromEntries(controls.map((c) => [c.id, c]));
  assert.deepStrictEqual([byId.fontScale.min, byId.fontScale.max], STYLE_STUB.LIMITS.fontScale);
  assert.deepStrictEqual([byId.lineHeight.min, byId.lineHeight.max], STYLE_STUB.LIMITS.lineHeight);
  assert.deepStrictEqual([byId.backgroundOpacity.min, byId.backgroundOpacity.max], STYLE_STUB.LIMITS.backgroundOpacity);
  // 变异实测：把 LIMITS 改窄，控件必须跟着变窄（否则说明值是硬编码的）。
  // 自适应缩放开关在快捷面板里（反馈 UAiGljqcTw），字段与设置页同一个 boxAutoFit。
  assert.strictEqual(byId.boxAutoFit.kind, 'switch');
  const narrowed = PC.styleControls(Object.assign({}, STYLE_STUB, { LIMITS: { fontScale: [80, 120] } }));
  assert.deepStrictEqual([narrowed[0].min, narrowed[0].max], [80, 120]);
  assert.deepStrictEqual(PC.styleControls(null), []);
});

test('videoQualifies：挡掉首页悬停预览（太小）与卡片预告片（太短），直播放行', () => {
  assert.ok(PC.videoQualifies({ clientWidth: 1280, clientHeight: 720, duration: 600 }));
  assert.ok(!PC.videoQualifies({ clientWidth: 160, clientHeight: 90, duration: 600 }));
  assert.ok(!PC.videoQualifies({ clientWidth: 1280, clientHeight: 720, duration: 12 }));
  assert.ok(PC.videoQualifies({ clientWidth: 1280, clientHeight: 720, duration: NaN }), '直播/未知时长放行');
  assert.ok(!PC.videoQualifies(null));
});

// ── DOM 行为 ──────────────────────────────────────────────────────────────────

test('YouTube：按钮插在右控件组最前，不覆盖站点自己的按钮', () => {
  const t = load({ hostname: 'www.youtube.com' });
  const btn = t.button();
  assert.ok(btn, '控制栏里应该出现 Fushi 按钮');
  assert.strictEqual(btn.parentNode, t.rightControls);
  assert.strictEqual(t.rightControls.children[0], btn, '插在最前，与站点字幕按钮相邻');
  assert.strictEqual(t.rightControls.children.length, 2, '站点原有按钮一个都不能少');
  assert.ok(!btn.classList.contains('is-floating'));
});

test('通用站点：没有已知控制栏时退回浮动按钮，视频不合格则一个节点都不挂', () => {
  const t = load({ hostname: 'example.com', site: 'none' });
  const btn = t.button();
  assert.ok(btn && btn.classList.contains('is-floating'));
  assert.strictEqual(btn.parentNode, t.body);

  const none = load({ hostname: 'example.com', site: 'none', noVideo: true });
  assert.strictEqual(none.button(), null);
});

test('总开关关掉（playerControls=false）：视频页一个节点都不挂', () => {
  const t = load({ stored: { playerControls: false } });
  assert.strictEqual(t.button(), null);
  assert.strictEqual(t.menu(), null);
});

test('点按钮开菜单：菜单挂在 body 而不是控制栏里（控制栏 overflow 会把它裁掉）', () => {
  const t = load();
  t.button().click();
  const menu = t.menu();
  assert.ok(menu, '菜单应该出现');
  assert.strictEqual(menu.parentNode, t.body);
  assert.strictEqual(menu.dataset.open, '1');
  assert.strictEqual(t.button().getAttribute('aria-expanded'), 'true');
  // 再点一次关掉。
  t.button().click();
  assert.strictEqual(t.menu().dataset.open, '');
});

test('菜单里翻「Fushi 字幕」：写的键与工具栏弹窗逐字相同', () => {
  const t = load({ stored: { subtitleOverlayEnabled: true, netflixSubtitlePanel: true } });
  t.button().click();
  t.rowFor('overlay').click();
  assert.deepStrictEqual(plain(t.sets.pop()), fushiOverlayToggleWrite(true));

  const off = load({ stored: { subtitleOverlayEnabled: false } });
  off.button().click();
  off.rowFor('overlay').click();
  assert.deepStrictEqual(plain(off.sets.pop()), fushiOverlayToggleWrite(false));
});

test('「隐藏字幕」只转发给 content.js，绝不自己写 subtitleHidden（那份状态归它独占）', () => {
  const t = load();
  t.button().click();
  t.rowFor('hidden').click();
  assert.strictEqual(t.hideToggles(), 1);
  assert.ok(
    !t.sets.some((s) => Object.prototype.hasOwnProperty.call(s, 'subtitleHidden')),
    '两处各写一次会和 content.js 的 toast/style 注入打架',
  );
});

test('置灰的从属开关点不动（覆盖层关着时翻它没有意义）', () => {
  const t = load({ stored: { subtitleOverlayEnabled: false } });
  t.button().click();
  t.rowFor('replaceNative').click();
  assert.deepStrictEqual(t.sets, []);
});

test('时轴偏移 / 字幕列表：复用 subtitle-panel 的执行端，不另起一条链路', () => {
  const t = load();
  t.button().click();
  const seg = t.rowFor('offset');
  const buttons = findAll(seg, (el) => el.dataset && el.dataset.action);
  assert.deepStrictEqual(buttons.map((b) => b.dataset.action), ['offset-minus', 'offset-value', 'offset-plus']);
  for (const b of buttons) if (b.tagName === 'BUTTON') b.click();
  assert.deepStrictEqual(t.shortcuts, ['offset-minus', 'offset-plus']);

  t.rowFor('list').click();
  assert.strictEqual(t.shortcuts.pop(), 'toggle-panel');
  assert.strictEqual(t.menu().dataset.open, '', '打开字幕列表后菜单让开');
});

test('「扩展设置」经 background 代开（content script 里没有 openOptionsPage）', () => {
  const t = load();
  t.button().click();
  t.rowFor('settings').click();
  assert.deepStrictEqual(plain(t.sent.pop()), { type: 'openOptions' });
});

test('字幕样式子页：改字号写 subtitleStyle；恢复默认删键', () => {
  const t = load({ stored: { subtitleStyle: { fontScale: 140 } } });
  t.button().click();
  t.rowFor('style').click();
  const menu = t.menu();
  const scale = walk(menu, (el) => el.dataset && el.dataset.field === 'fontScale');
  assert.ok(scale, '样式子页应该有字号控件');
  const input = walk(scale, (el) => el.type === 'range');
  assert.strictEqual(input.value, '140', '回显当前值');
  input.value = '160';
  for (const fn of input.handlers.input || []) fn({ stopPropagation() {} });
  assert.strictEqual(t.sets.pop().subtitleStyle.fontScale, 160);

  // 「恢复默认」删键而不是写一份等值快照。
  const reset = walk(menu, (el) => el.textContent === FUSHI_T('pc_style_reset'));
  reset.click();
  assert.strictEqual(t.removes.pop(), 'subtitleStyle');
});

test('字幕样式子页：自适应缩放开关（反馈 UAiGljqcTw）回显默认开、翻关写 boxAutoFit:false、翻回删键', () => {
  const t = load();
  t.button().click();
  t.rowFor('style').click();
  const find = () => walk(t.menu(), (el) => el.dataset && el.dataset.field === 'boxAutoFit');
  const row = find();
  assert.ok(row, '快捷面板里应该有自适应缩放开关');
  assert.strictEqual(row.getAttribute('role'), 'switch');
  assert.strictEqual(row.getAttribute('aria-checked'), 'true', '默认开（与 fushiSubtitleStyle.DEFAULTS 一致）');
  row.click();
  assert.strictEqual(t.sets.pop().subtitleStyle.boxAutoFit, false);
  const again = find();
  assert.strictEqual(again.getAttribute('aria-checked'), 'false', '立即重绘，回显关');
  // 键盘：Enter 翻回默认 → 等于默认就删键。
  for (const fn of again.handlers.keydown || []) fn({ key: 'Enter', preventDefault() {}, stopPropagation() {} });
  assert.strictEqual(t.removes.pop(), 'subtitleStyle');
  assert.strictEqual(find().getAttribute('aria-checked'), 'true');
});

test('BUG-3145：总门没开时「Fushi 字幕」显示关，翻开时连总门一起写', () => {
  const t = load({ stored: { subtitleOverlayEnabled: true } });
  assert.strictEqual(t.button().dataset.on, '', '总门关着时覆盖层画不出字，按钮不能显示开');
  t.button().click();
  t.rowFor('overlay').click();
  assert.deepStrictEqual(plain(t.sets.pop()), fushiOverlayToggleWrite(false));
  assert.strictEqual(t.button().dataset.on, '1');
});

test('别处改了设置（options 页 / 工具栏）：菜单与按钮跟着变，不需要刷新页面', () => {
  const t = load({ stored: { subtitleOverlayEnabled: true, netflixSubtitlePanel: true } });
  assert.strictEqual(t.button().dataset.on, '1');
  t.changed({ subtitleOverlayEnabled: false });
  assert.strictEqual(t.button().dataset.on, '');
  t.changed({ playerControls: false });
  assert.strictEqual(t.button(), null, '别处关掉总开关即刻卸载');
});

test('控制栏完好时反复确认不重插按钮（YouTube 的锚点就是按钮自己）', () => {
  // 回归形状：YouTube 的 anchor.before = right.firstChild，按钮插进去后它自己就是
  // firstChild，下一拍 before === btnEl。位置判据若不排除这种情况，每秒都会
  // insertBefore(btnEl, btnEl)——真 DOM 会先摘再插回：站点控制栏每秒挨一次
  // childList 变更、按钮上的焦点每秒被清掉（Tab 过去就用不了）。
  const t = load({ hostname: 'www.youtube.com' });
  const btn = t.button();
  const inserts = btn.insertCount;
  t.tick();
  t.tick();
  assert.strictEqual(btn.insertCount, inserts, '位置没变就一次都不该再插');
  assert.strictEqual(t.rightControls.children[0], btn);
  assert.strictEqual(t.rightControls.children.length, 2, '站点原有按钮一个都不能少');
});

test('通用站点全屏到 <video> 上：按钮退回 body，不塞进媒体元素（塞进去永不渲染）', () => {
  const t = load({ hostname: 'example.com', site: 'none' });
  assert.strictEqual(t.button().parentNode, t.body);
  // 很多站点直接 video.requestFullscreen()，此时 fullscreenElement 就是 <video>。
  t.doc.fullscreenElement = t.video;
  t.tick();
  const btn = t.button();
  assert.ok(btn, '全屏下按钮必须还在——这正是最需要它的时候');
  assert.notStrictEqual(btn.parentNode, t.video, '媒体元素的子节点是 fallback 内容');
  assert.strictEqual(btn.parentNode, t.body);
});

test('站点重建控制栏后按钮自己回去（YouTube SPA 导航把它连根端掉）', () => {
  const t = load();
  const btn = t.button();
  t.rightControls.removeChild(btn);
  assert.strictEqual(t.button(), null);
  t.tick();
  assert.ok(t.button(), '一秒一次的确认应该把按钮补回去');
  assert.strictEqual(t.rightControls.children[0], t.button());
});

test('按 Esc 关菜单并吞掉这一击；菜单没开时一律放行给站点', () => {
  const t = load();
  t.button().click();
  let swallowed = 0;
  t.fire('keydown', { key: 'Escape', stopPropagation() { swallowed += 1; } });
  assert.strictEqual(t.menu().dataset.open, '');
  assert.strictEqual(swallowed, 1);
  // 菜单已关：再按 Esc 不得再吞（否则站点的退全屏/关面板会平白失效）。
  t.fire('keydown', { key: 'Escape', stopPropagation() { swallowed += 1; } });
  assert.strictEqual(swallowed, 1);
});

// ── 源码守卫 ──────────────────────────────────────────────────────────────────

test('manifest：player-controls.js 排在 content.js / subtitle-panel.js 之后（它消费两者的全局）', () => {
  const js = MANIFEST.content_scripts[0].js;
  assert.ok(js.includes('player-controls.js'));
  assert.ok(js.indexOf('player-controls.js') > js.indexOf('content.js'));
  assert.ok(js.indexOf('player-controls.js') > js.indexOf('subtitle-panel.js'));
  assert.ok(js.indexOf('player-controls.js') > js.indexOf('subtitle-style.js'));
  // 按钮图标是从宿主页加载的扩展资源，必须可访问，否则真站点上按钮是个破图。
  const war = MANIFEST.web_accessible_resources.flatMap((e) => e.resources);
  assert.ok(war.includes('icon-32.png'));
});

test('两个页内宿主进了主题 token 清单与生成的 content.css（否则菜单在宿主页上没有颜色）', () => {
  const theme = fs.readFileSync(path.join(__dirname, 'theme.js'), 'utf8');
  const gen = fs.readFileSync(path.join(__dirname, 'scripts', 'generate-content-css.mjs'), 'utf8');
  const css = fs.readFileSync(path.join(__dirname, 'vendor', 'content.css'), 'utf8');
  for (const id of ['#fushi-player-btn', '#fushi-player-controls']) {
    assert.ok(theme.includes(id), 'theme.js IN_PAGE_HOSTS 缺 ' + id);
    assert.ok(gen.includes(id), 'generate-content-css.mjs 的清单缺 ' + id);
    assert.ok(css.includes(id), 'content.css 未重新生成？缺 ' + id);
  }
});

test('本模块不自己定义字幕外观的默认值或上下限（真源只有 subtitle-style.js）', () => {
  const body = SRC.replace(/\/\/[^\n]*/g, ''); // 注释里出现这些词不算
  for (const forbidden of ['fontScale: 100', 'lineHeight: 145', 'backgroundOpacity: 72', "shadow: 'soft'"]) {
    assert.ok(!body.includes(forbidden), '外观默认值不得在 player-controls.js 里复制一份：' + forbidden);
  }
});

// ── 用户群 10-09：菜单里的沉浸统计开关 / 选字幕轨 / 手填偏移 ───────────────────────

test('沉浸统计开关：写设置页同一个键 studyTrackVideo（缺省开），别处改了菜单跟着变', () => {
  const t = load({ stored: { netflixSubtitlePanel: true } });
  t.button().click();
  const row = t.rowFor('study');
  assert.ok(row, '菜单里要有沉浸统计开关');
  assert.strictEqual(row.getAttribute('aria-checked'), 'true', '缺省 = 开（与 study-tracker.js 同）');
  row.click();
  assert.deepStrictEqual(plain(t.sets.pop()), { studyTrackVideo: false });
  assert.strictEqual(t.rowFor('study').getAttribute('aria-checked'), 'false');
  t.changed({ studyTrackVideo: true });
  assert.strictEqual(t.rowFor('study').getAttribute('aria-checked'), 'true');
});

test('选字幕轨：子页列出全部轨，点一条经 subtitle-panel 的选轨执行端切过去', () => {
  const t = load({
    tracks: {
      tracks: [
        { lang: 'ja', label: 'ja', length: 320 },
        { lang: '外挂:ep01.srt', label: '外挂:ep01.srt', length: 300 },
      ],
      active: 'ja',
      offsetMs: 0,
    },
  });
  t.button().click();
  const entry = t.rowFor('track');
  assert.ok(entry);
  assert.ok(findAll(entry, (el) => el.tagName === 'SMALL' && el.textContent === 'ja').length, '主页上直接显示当前轨');
  entry.click();
  const rows = findAll(t.menu(), (el) => el.dataset && el.dataset.lang);
  assert.deepStrictEqual(rows.map((r) => r.dataset.lang), ['ja', '外挂:ep01.srt']);
  assert.strictEqual(rows[0].getAttribute('aria-checked'), 'true');
  rows[1].click();
  assert.deepStrictEqual(t.picks, ['外挂:ep01.srt']);
  const after = findAll(t.menu(), (el) => el.dataset && el.dataset.lang);
  assert.strictEqual(after[1].getAttribute('aria-checked'), 'true', '选中后就地刷新');
});

test('选字幕轨：这个视频还没有轨时如实说，不给一张空列表', () => {
  const t = load();
  t.button().click();
  t.rowFor('track').click();
  const empty = walk(t.menu(), (el) => el.className === 'fushi-pc-empty');
  assert.ok(empty);
  assert.strictEqual(empty.textContent, FUSHI_T('pc_track_none'));
});

test('手填偏移：输入秒数回车即设绝对偏移（0 = 复位），坏输入不动、回显原值', () => {
  const t = load({ tracks: { tracks: [{ lang: 'ja', label: 'ja', length: 1 }], active: 'ja', offsetMs: 1500 } });
  t.button().click();
  const input = walk(t.menu(), (el) => el.dataset && el.dataset.action === 'offset-value');
  assert.ok(input, '偏移组中间是输入框');
  assert.strictEqual(input.value, '+1.5', '回显当前偏移');
  const enter = (v) => {
    input.value = v;
    for (const fn of input.handlers.keydown || []) fn({ key: 'Enter', preventDefault() {} });
  };
  enter('-42');
  assert.deepStrictEqual(t.offsets, [-42000]);
  assert.strictEqual(input.value, '-42');
  enter('abc');
  assert.deepStrictEqual(t.offsets, [-42000], '坏输入不写');
  assert.strictEqual(input.value, '-42', '回显真值');
  enter('０');
  enter('0');
  assert.deepStrictEqual(t.offsets, [-42000, 0]);
});

test('手填偏移：没有活动轨时提示，不假装成功', () => {
  const t = load();
  t.button().click();
  const input = walk(t.menu(), (el) => el.dataset && el.dataset.action === 'offset-value');
  input.value = '3';
  for (const fn of input.handlers.keydown || []) fn({ key: 'Enter', preventDefault() {} });
  assert.deepStrictEqual(t.offsets, []);
  assert.deepStrictEqual(t.toasts, [FUSHI_T('pc_track_none')]);
  assert.strictEqual(input.value, '0');
});

test('parseOffsetSeconds / formatOffsetSeconds', () => {
  const P = PC.parseOffsetSeconds;
  assert.strictEqual(P('1.5'), 1500);
  assert.strictEqual(P('+90'), 90000);
  assert.strictEqual(P('−12.25'), -12250, '数学减号');
  assert.strictEqual(P('－3'), -3000, '全角减号');
  assert.strictEqual(P('2,5'), 2500, '逗号小数点');
  assert.strictEqual(P('7s'), 7000);
  assert.strictEqual(P('7 秒'), 7000);
  for (const bad of ['', 'abc', '1.2.3', '--1', '3601', null]) assert.strictEqual(P(bad), null, String(bad));
  const F = PC.formatOffsetSeconds;
  assert.strictEqual(F(0), '0');
  assert.strictEqual(F(1500), '+1.5');
  assert.strictEqual(F(-42000), '-42');
  assert.strictEqual(F(123), '+0.12');
  // 审查遗留：|偏移| < 5ms 舍入到 0，不能显示成 '-0'。
  for (const tiny of [4, -4, 1, -1, -4.9]) assert.strictEqual(F(tiny), '0', String(tiny));
});

// BUG-3144：通用悬浮按钮跟 video-target.js 挑出的正片走，并按父级包含块折算 fixed 坐标。
test('悬浮按钮：贴正片右上角（不是第一个 <video>），坐标按父级包含块折算', () => {
  const main = makeEl('video');
  main.rect = { left: 200, right: 1000, top: 100, bottom: 550, width: 800, height: 450 };
  main.clientWidth = 800;
  main.clientHeight = 450;
  main.duration = 1400;
  const t = load({
    hostname: 'anichan.to',
    site: 'none',
    window: {
      fushiMainVideo: () => main,
      // body 被站点 transform: translate(30px, 20px)。
      fushiFixedOrigin: () => ({ x: 30, y: 20, sx: 1, sy: 1 }),
    },
  });
  const btn = t.button();
  assert.ok(btn && btn.classList.contains('is-floating'));
  assert.strictEqual(btn.style.left, (1000 - 48 - 8 - 30) + 'px');
  assert.strictEqual(btn.style.top, (100 + 8 - 20) + 'px');
});

// 反馈 Mb6qKIhwEm：m.youtube.com（安卓应用内浏览器）的 plasma 播放器没有 .ytp-right-controls，
// 走通用悬浮按钮；它的 <video> 独占 .html5-video-container，触控 / 控件层是容器的兄弟。
// 旧判据「target 在 video.parentNode 里」在这种结构下永远为假，按钮永远 opacity 0。
test('悬浮按钮：指针落在画面上就出现——盖在 <video> 上的控件层（不是 video 父容器的后代）也算', () => {
  const t = load({ hostname: 'm.youtube.com', site: 'none' });
  // plasma 播放器：.html5-video-player > .html5-video-container > video，控件层是容器的兄弟；
  // 没有 .ytp-right-controls。
  t.video.parentNode.removeChild(t.rightControls);
  t.video.parentNode.removeChild(t.video);
  const container = makeEl('div');
  container.className = 'html5-video-container';
  container.appendChild(t.video);
  const controlsLayer = makeEl('div');
  controlsLayer.className = 'player-controls-background';
  const player = makeEl('div');
  player.className = 'html5-video-player';
  player.appendChild(container);
  player.appendChild(controlsLayer);
  t.body.appendChild(player);
  t.tick();
  const btn = t.button();
  assert.ok(btn && btn.classList.contains('is-floating'), 'm.youtube.com 无控制栏锚点，退回悬浮按钮');
  assert.notStrictEqual(btn.dataset.visible, '1', '初始不显示');

  t.fire('pointerover', { target: controlsLayer, clientX: 640, clientY: 360, pointerType: 'touch' });
  assert.strictEqual(btn.dataset.visible, '1', '点到画面上的控件层：按钮出现');

  t.fire('pointerover', { target: t.body, clientX: 640, clientY: 900, pointerType: 'touch' });
  assert.strictEqual(btn.dataset.visible, '', '点到画面外：按钮淡出');

  // 同一层控件里移动进画面（不会再有 pointerover）：pointermove 也要判。
  t.fire('pointermove', { target: t.body, clientX: 100, clientY: 100, pointerType: 'mouse' });
  assert.strictEqual(btn.dataset.visible, '1');
});

test('Netflix：进入或退出全屏的原生控件不被插入 Fushi 按钮，字幕菜单仍可打开', () => {
  for (const control of ['control-fullscreen-enter', 'control-fullscreen-exit']) {
    const t = load({ hostname: 'www.netflix.com', netflixFullscreenControl: control });
    assert.strictEqual(t.rightControls.children.length, 1, `${control} 保持原生按钮数量`);
    assert.strictEqual(t.rightControls.firstChild, t.siteButton);

    const btn = t.button();
    assert.ok(btn && btn.classList.contains('is-floating'));
    t.fire('pointerover', { target: t.video, clientX: 640, clientY: 360 });
    assert.strictEqual(btn.dataset.visible, '1');
    btn.click();
    assert.ok(t.menu());
  }
});

test('Netflix：全屏旁有位时同排，缩窄后退到进度条上方，拉宽再回位', () => {
  let width = 1000;
  const title = makeEl('span');
  title.setAttribute('data-uia', 'video-title');
  const t = load({
    hostname: 'www.netflix.com',
    netflixFullscreenControl: 'control-fullscreen-enter',
    configurePlayer({ player, rightControls, siteButton, documentObject }) {
      const bar = makeEl('div');
      bar.setAttribute('data-uia', 'controls-standard');
      bar.getBoundingClientRect = () => ({ left: 0, top: 610, right: width, bottom: 700 });
      const hiddenFullscreen = makeEl('button');
      hiddenFullscreen.setAttribute('data-uia', 'control-fullscreen-enter');
      bar.appendChild(hiddenFullscreen);
      bar.appendChild(title);
      bar.appendChild(rightControls);
      player.appendChild(bar);
      rightControls.getBoundingClientRect = () => ({ left: width - 144, top: 652, right: width, bottom: 700 });
      siteButton.getBoundingClientRect = () => ({ left: width - 48, top: 652, right: width, bottom: 700 });
      documentObject.createElement = (tag) => {
        const el = makeEl(tag);
        if (tag === 'button') {
          el.getBoundingClientRect = () => width >= 400
            ? { left: width - 96, top: 652, right: width - 48, bottom: 700 }
            : { left: width - 30, top: 652, right: width + 18, bottom: 700 };
        }
        return el;
      };
    },
  });
  const btn = t.button();
  assert.strictEqual(btn.nextSibling, t.siteButton);
  assert.ok(!btn.classList.contains('is-floating'));

  width = 350;
  t.tick();
  assert.deepStrictEqual(t.rightControls.children, [t.siteButton]);
  assert.ok(btn.classList.contains('is-floating'));
  assert.strictEqual(btn.style.top, '554px');

  width = 1000;
  t.tick();
  assert.strictEqual(t.button(), btn);
  assert.strictEqual(btn.nextSibling, t.siteButton);

  t.siteButton.setAttribute('data-uia', 'control-fullscreen-exit');
  t.fire('fullscreenchange');
  assert.strictEqual(btn.nextSibling, t.siteButton);

  t.changed({ playerControls: false });
  assert.ok(!t.button());
  assert.deepStrictEqual(t.rightControls.children, [t.siteButton]);
  assert.strictEqual(title.className, '');
});

test('Netflix：视频超出播放区域时，按钮仍留在可见画面内并避开上下两行原生控件', () => {
  const t = load({
    hostname: 'www.netflix.com',
    netflixFullscreenControl: 'control-fullscreen-enter',
    videoRect: { left: 0, right: 1400, top: -72, bottom: 792, width: 1400, height: 864 },
    netflixCanvasRect: { left: 0, right: 1150, top: 0, bottom: 720, width: 1150, height: 720 },
  });
  const btn = t.button();
  t.fire('pointerover', { target: t.video, clientX: 650, clientY: 360 });
  assert.strictEqual(btn.dataset.visible, '1');
  assert.strictEqual(btn.style.left, '1094px');
  assert.strictEqual(btn.style.top, '336px');

  t.fire('pointermove', { target: t.body, clientX: 1220, clientY: 360 });
  assert.strictEqual(btn.dataset.visible, '', '被播放器裁掉的区域不能触发浮动按钮');
});

test('pointInVideo：只认画面矩形内的有限坐标', () => {
  const v = { getBoundingClientRect: () => ({ left: 10, right: 110, top: 20, bottom: 80 }) };
  assert.ok(PC.pointInVideo(v, 10, 20));
  assert.ok(PC.pointInVideo(v, 60, 50));
  assert.ok(!PC.pointInVideo(v, 9, 50));
  assert.ok(!PC.pointInVideo(v, 60, 81));
  assert.ok(!PC.pointInVideo(v, NaN, 50));
  assert.ok(!PC.pointInVideo(v, undefined, 50));
  assert.ok(!PC.pointInVideo({ getBoundingClientRect: () => ({ left: 0, right: 0, top: 0, bottom: 0 }) }, 0, 0));
  assert.ok(!PC.pointInVideo(null, 1, 1));
});

test('menuModel：全屏项只在页面脚本可用时出现，且紧跟隐藏字幕之后', () => {
  for (const state of [{}, { fullscreenAvailable: false }, { fullscreenAvailable: undefined, fullscreenActive: true }]) {
    assert.ok(!PC.menuModel(state).some((i) => i.id === 'fullscreen'), '不可用时不出现');
  }
  const items = PC.menuModel({ fullscreenAvailable: true });
  const ids = items.map((i) => i.id);
  assert.strictEqual(ids.indexOf('fullscreen'), ids.indexOf('hidden') + 1);
  const fs = items[ids.indexOf('fullscreen')];
  assert.strictEqual(fs.kind, 'action');
  assert.strictEqual(fs.label, FUSHI_T('pc_fullscreen_enter'));
  assert.strictEqual(fs.icon, 'fullscreen');
});

test('menuModel：全屏项随 fullscreenActive 切换文案与图标', () => {
  const on = PC.menuModel({ fullscreenAvailable: true, fullscreenActive: true }).find((i) => i.id === 'fullscreen');
  assert.strictEqual(on.label, FUSHI_T('pc_fullscreen_exit'));
  assert.strictEqual(on.icon, 'fullscreen_exit');
  assert.notStrictEqual(on.label, FUSHI_T('pc_fullscreen_enter'));
});

test('menuModel：「自动字幕分句整合」只在 YouTube 出现，不随覆盖层置灰（97pds8EODm）', () => {
  const ids = (s) => PC.menuModel(s).map((i) => i.id);
  assert.ok(!ids({ overlayOn: true }).includes('mergeAsr'), '非 YouTube 没有 ASR 滚动行，不出现');
  const yt = PC.menuModel({ overlayOn: false, asrMergeAvailable: true, mergeAsr: true });
  const byId = Object.fromEntries(yt.map((i) => [i.id, i]));
  assert.strictEqual(byId.mergeAsr.kind, 'switch');
  assert.strictEqual(byId.mergeAsr.on, true);
  assert.ok(!byId.mergeAsr.disabled, '改的是轨本身（侧边栏 / 查词 / 制卡也用），覆盖层关了照样有意义');
  assert.strictEqual(yt.map((i) => i.id).indexOf('mergeAsr'), yt.map((i) => i.id).indexOf('replaceNative') + 1);
});

test('在 Fushi 中生成字幕（Cw5paA2akm）：深链格式与 app 解析器对齐，只交 http(s) 页面', () => {
  assert.strictEqual(PC.SUBTITLE_GENERATE_LINK_BASE, 'fushi://subtitles/generate');
  assert.strictEqual(
    PC.generateSubtitlesLink('https://www.youtube.com/watch?v=abc&t=10', 'ja', '  Foo \n Bar  '),
    'fushi://subtitles/generate?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3Dabc%26t%3D10&lang=ja&title=Foo%20Bar',
  );
  // 没有活动轨 / 没有标题：对应参数整个不带。
  assert.strictEqual(
    PC.generateSubtitlesLink('https://tver.jp/episodes/x', '', ''),
    'fushi://subtitles/generate?url=https%3A%2F%2Ftver.jp%2Fepisodes%2Fx',
  );
  assert.strictEqual(PC.generateSubtitlesLink('file:///C:/a.mp4', 'ja', 't'), null);
  assert.strictEqual(PC.generateSubtitlesLink('about:blank', 'ja', 't'), null);
  assert.strictEqual(PC.generateSubtitlesLink('https://a.example/v', '', 'x'.repeat(300)).length,
    'fushi://subtitles/generate?url=https%3A%2F%2Fa.example%2Fv&title='.length + 200);
});

test('在 Fushi 中生成字幕：轨语言码优先取桥记下的 languageCode，否则用语言段（去 ~trackId）', () => {
  assert.strictEqual(PC.trackLanguageCode('vk', 'English [CC]', { 'vk|English [CC]': 'en' }), 'en');
  assert.strictEqual(PC.trackLanguageCode('vk', 'ja~123', null), 'ja');
  assert.strictEqual(PC.trackLanguageCode('vk', 'ko', {}), 'ko');
  assert.strictEqual(PC.trackLanguageCode('vk', null, {}), '');
});

test('menuModel：生成字幕项只在扩展里出现；DRM 视频置灰并说明原因', () => {
  const byId = (s) => Object.fromEntries(PC.menuModel(s).map((i) => [i.id, i]));
  assert.strictEqual(byId({ overlayOn: true }).generateSubtitles, undefined, 'App 内浏览器（宿主模式）不出这一项');
  const ok = byId({ overlayOn: true, generateSubtitlesAvailable: true }).generateSubtitles;
  assert.strictEqual(ok.kind, 'action');
  assert.strictEqual(ok.disabled, false);
  assert.strictEqual(ok.label, '在 Fushi 中生成字幕');
  assert.strictEqual(ok.detail, '');
  const drm = byId({ overlayOn: true, generateSubtitlesAvailable: true, mediaEncrypted: true }).generateSubtitles;
  assert.strictEqual(drm.disabled, true);
  assert.strictEqual(drm.detail, '受 DRM 保护的视频读不到音频，无法生成字幕');
});
