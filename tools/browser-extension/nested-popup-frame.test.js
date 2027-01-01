const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

function world() {
  const windowListeners = {}, documentListeners = {}, sent = [];
  function element() {
    return {
      children: [], attrs: {}, style: { values: {}, setProperty(k, v) { this.values[k] = v; } },
      appendChild(child) { this.children.push(child); },
      setAttribute(k, v) { this.attrs[k] = v; },
      listeners: {}, addEventListener(name, handler) { this.listeners[name] = handler; },
    };
  }
  const root = element(), host = element();
  host.attachShadow = () => root;
  const document = {
    documentElement: element(),
    getElementById: id => id === 'fushi-nested-root' ? host : null,
    createElement: element,
    addEventListener(name, handler) { documentListeners[name] = handler; },
  };
  const parent = { postMessage(data, origin) { sent.push({ data, origin }); } };
  const port = { postMessage(data) { sent.push({ data, channel: 'port' }); }, start() {} };
  let renders = 0, cssData = null, displayPrefsTheme = null, mediaRoot = null, autoReadOptions = null, minedIndex = null, minedOverrides = null, highlighted = null;
  const window = {
    parent,
    addEventListener(name, handler) { windowListeners[name] = handler; },
    renderPopup() { renders++; },
    fushiAutoReadFirstEntry(_entries, options) { autoReadOptions = options; },
    fushiPopupMineEntryByIndex(index, overrides) { minedIndex = index; minedOverrides = overrides; },
    fushiPopupBuildMinePayloadByIndex: index => Promise.resolve({ expression: 'e' + index }),
    fushiSelection: { highlightSelection(length) { highlighted = length; } },
  };
  const context = vm.createContext({ window, document, console,
    applyFushiPopupCss(data) { cssData = data; },
    applyFushiPopupDisplayPrefs(theme) { displayPrefsTheme = theme; },
    installDictMediaPlaceholderResolver(value) { mediaRoot = value; },
  });
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'popup-bridge.generated.js'), 'utf8'), context);
  vm.runInContext(fs.readFileSync(path.join(__dirname, 'nested-popup.js'), 'utf8'), context);
  function windowReceive(data, source = parent, ports = []) {
    windowListeners.message({ data: { __fushiPopupFrame: true, ...data }, source, ports });
  }
  function connect() { windowReceive({ type: 'connect' }, parent, [port]); }
  function receive(data, source) {
    if (source) { windowReceive(data, source); return; }
    if (!port.onmessage) connect();
    port.onmessage({ data: { __fushiPopupFrame: true, ...data } });
  }
  return { window, document, root, host, sent, parent, port, connect, windowReceive, receive, documentListeners,
    get renders() { return renders; }, get cssData() { return cssData; },
    get displayPrefsTheme() { return displayPrefsTheme; },
    get mediaRoot() { return mediaRoot; }, get autoReadOptions() { return autoReadOptions; },
    get minedIndex() { return minedIndex; }, get minedOverrides() { return minedOverrides; }, get highlighted() { return highlighted; } };
}

test('frame bootstraps its private root and bridge before shared popup scripts', () => {
  const html = fs.readFileSync(path.join(__dirname, 'nested-popup.html'), 'utf8');
  const scripts = [...html.matchAll(/<script src="([^"]+)"/g)].map(match => match[1]);
  // 文案 / 主题基建（locales/en.js + i18n.js + material-color.js + theme-palette.js + theme.js）先于本层脚本装入；私有 root 与桥仍在共享弹窗脚本之前。
  assert.deepEqual(scripts, ['locales/en.js', 'i18n.js', 'material-color.js', 'theme-palette.js', 'theme.js', 'popup-bridge.generated.js', 'word-audio-volume.js', 'dict-media-config.js', 'nested-popup.js', 'vendor/dict-media.js',
    'vendor/selection.js', 'vendor/popup.js', 'auto-read.js', 'ruby-render.js']);
  const w = world();
  assert.equal(w.window.__fushiBridgeCaps, w.window.__fushiPopupRoutes.nested);
  assert.equal(w.window.__fushiRoot, w.root);
  assert.equal(w.root.children[2].id, 'entries-container');
  assert.equal(w.sent.length, 0);
  w.documentListeners.DOMContentLoaded();
  assert.equal(w.sent[0].data.type, 'ready');
});

test('window messages cannot render, mine or resolve calls; only the first transferred port owns the bridge', async () => {
  const w = world();
  const data = { popupJson: '[{"expression":"親"}]' };
  w.windowReceive({ type: 'render', data });
  assert.equal(w.renders, 0);
  w.windowReceive({ type: 'connect' }, {}, [w.port]);
  assert.equal(w.port.onmessage, undefined);
  w.windowReceive({ type: 'connect' });
  assert.equal(w.port.onmessage, undefined);
  w.connect();
  const attackerPort = { postMessage() {}, start() {} };
  w.windowReceive({ type: 'connect' }, w.parent, [attackerPort]);
  assert.equal(attackerPort.onmessage, undefined);
  w.receive({ type: 'render', data });
  w.windowReceive({ type: 'render', data });
  w.windowReceive({ type: 'mine', entryIndex: 0 });
  assert.equal(w.minedIndex, null);
  assert.equal(w.renders, 1);
  const call = w.window.flutter_inappwebview.callHandler('duplicateCheck', { expression: '親' });
  const message = w.sent.at(-1);
  assert.equal(message.channel, 'port');
  w.windowReceive({ type: 'reply', id: message.data.id, result: true });
  w.receive({ type: 'reply', id: message.data.id, result: false });
  assert.equal(await call, false);
});

test('render forwards shared CSS, audio, theme and queue state without changing another realm', () => {
  const w = world(), other = world();
  const data = { popupJson: '[{"expression":"子"}]', queuedExpressions: ['子'],
    theme: { '--dict-columns': '3', '--fushi-color-scheme': 'light', '--fushi-wheel-speed': '2' },
    audioSources: ['source'], autoReadOnLookup: true, sentenceContextPreviewEnabled: true, popupZoom: 1.25,
    dictionaryStyles: { dictionary: 'css' }, i18nCtx: { title: '上下文' } };
  w.receive({ type: 'render', data });
  assert.equal(w.window.lookupEntries[0].expression, '子');
  assert.equal(w.cssData, data);
  // BUG-4935：嵌套层是独立 realm，弹窗显示偏好（自动展开 / 折叠 / 词频聚合…）要按同一份 theme 自己落。
  assert.equal(w.displayPrefsTheme, data.theme);
  assert.equal(w.mediaRoot, w.root);
  assert.equal(w.window.fushiIsEntryQueued({ expression: '子' }), true);
  assert.equal(other.window.fushiIsEntryQueued({ expression: '子' }), false);
  assert.equal(w.document.documentElement.style.values['--dict-columns'], '3');
  assert.equal(w.root.children[2].attrs['data-theme'], 'light');
  assert.equal(w.window.sentenceContextPreviewEnabled, true);
  assert.equal(w.autoReadOptions.enabled, true);
  assert.equal(w.host.style.zoom, '1.25');
  assert.equal(w.host.style.width, '100%');
  assert.equal(w.host.style.height, '100%');
  w.receive({ type: 'hasChild', value: true });
  assert.equal(w.window.__hasChildPopup, true);
  assert.equal(w.renders, 1);
  w.receive({ type: 'hasChild', value: false });
  assert.equal(w.window.__hasChildPopup, false);
  assert.equal(w.renders, 1);
});

test('bridge keeps structured nested-selection arguments and updates queued membership on success', async () => {
  const w = world();
  w.connect();
  const rect = { left: 10, top: 20, width: 30, height: 40 };
  const lookup = w.window.flutter_inappwebview.callHandler('textSelected', '孫', rect);
  let message = w.sent.at(-1).data;
  assert.equal(message.name, 'textSelected');
  assert.equal(message.args[1], rect);
  w.receive({ type: 'reply', id: message.id, result: null });
  await lookup;
  const mine = w.window.flutter_inappwebview.callHandler('mineEntry', { expression: '孫' });
  message = w.sent.at(-1).data;
  assert.equal(w.window.fushiIsEntryQueued({ expression: '孫' }), false);
  w.receive({ type: 'reply', id: message.id, result: { queued: true } });
  assert.equal((await mine).queued, true);
  assert.equal(w.window.fushiIsEntryQueued({ expression: '孫' }), true);
  const failed = w.window.flutter_inappwebview.callHandler('openSentenceContextModal', { entryIndex: 2 });
  message = w.sent.at(-1).data;
  w.receive({ type: 'reply', id: message.id, error: '失败' });
  await assert.rejects(failed, /失败/);
});

test('frame activation, Escape and modal mine dispatch do not rerender the dictionary', () => {
  const w = world();
  w.connect();
  w.documentListeners.pointerdown();
  assert.equal(w.sent.at(-1).data.type, 'activate');
  let prevented = false, stopped = false;
  w.documentListeners.keydown({ key: 'Escape', preventDefault() { prevented = true; },
    stopPropagation() { stopped = true; } });
  assert.equal(prevented && stopped, true);
  assert.equal(w.sent.at(-1).data.type, 'close');
  w.receive({ type: 'mine', entryIndex: 2 });
  assert.equal(w.minedIndex, 2);
  w.receive({ type: 'mine', entryIndex: -1 });
  assert.equal(w.minedIndex, 2);
  assert.equal(w.renders, 0);
});

test('「调整制卡」问这一层的制卡载荷、带着改过的字段确认', async () => {
  const w = world();
  w.receive({ type: 'minePayload', entryIndex: 3 });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(w.sent.at(-1).channel, 'port');
  assert.deepEqual(JSON.parse(JSON.stringify(w.sent.at(-1).data)),
    { __fushiPopupFrame: true, type: 'minePayload', payload: { expression: 'e3' } });
  const overrides = { fields: { Hint: '手改' } };
  w.receive({ type: 'mine', entryIndex: 3, miningOverrides: overrides });
  assert.equal(w.minedIndex, 3);
  assert.equal(w.minedOverrides, overrides);
});

// 用户 2026-10-04：查词弹窗不要右上角的关闭钮。本层只靠 Esc / 点本层外 / 鼠标离开逐层关闭。
test('nested layer has no visible close button; Escape and tap-outside still close only this layer', () => {
  const html = fs.readFileSync(path.join(__dirname, 'nested-popup.html'), 'utf8');
  assert.doesNotMatch(html, /fushi-nested-close|<button/);
  const w = world();
  w.connect();
  w.window.__fushiOnTapOutside();
  assert.equal(w.sent.at(-1).data.type, 'close');
  w.documentListeners.keydown({ key: 'Escape', preventDefault() {}, stopPropagation() {} });
  assert.equal(w.sent.at(-1).data.type, 'close');
});

test('parent highlight uses shared selection state', () => {
  const w = world();
  w.connect();
  w.receive({ type: 'highlight', length: 2 });
  assert.equal(w.highlighted, 2);
  w.receive({ type: 'highlight', length: -1 });
  assert.equal(w.highlighted, 2);
  w.receive({ type: 'highlight', length: 5 }, {});
  assert.equal(w.highlighted, 2);
  assert.equal(w.renders, 0);
});

// 2026-10-04 录屏：子层「半透明却不模糊」。半透明填充只在宿主握手确认外框正在模糊时才挂。
test('translucent glass fill only when the host confirms its backdrop blur', () => {
  const container = (w) => w.root.children[2];
  const classes = (w) => {
    const set = new Set();
    container(w).classList = { toggle(name, on) { if (on) set.add(name); else set.delete(name); } };
    return set;
  };
  const theme = { '--fushi-color-scheme': 'light' };
  const confirmed = world(), cs1 = classes(confirmed);
  confirmed.receive({ type: 'render', data: { popupJson: '[]', theme, glassBackdrop: true } });
  assert.equal(cs1.has('fushi-glass'), true);
  const legacy = world(), cs2 = classes(legacy);
  legacy.receive({ type: 'render', data: { popupJson: '[]', theme } });
  assert.equal(cs2.has('fushi-glass'), false, '旧宿主不给模糊握手：保持不透明');
  const eink = world(), cs3 = classes(eink);
  eink.receive({ type: 'render', data: { popupJson: '[]', theme: { ...theme, '--fushi-glass': '0' }, glassBackdrop: true } });
  assert.equal(cs3.has('fushi-glass'), false);
});

// 嵌套层的有效填充必须与第一层完全一致：iframe 文档里只有 #entries-container.fushi-glass 那一层
// 填充（与第一层 shadow 同一份 vendor/content.css），html / body / 宿主根一律透明，没有第二层底色
// 叠在 0.72 填充之上（用户 2026-10-05：「每一层都和第一层一样」）。
test('nested frame document adds no background of its own: the only fill is the first layer content.css rule', () => {
  const html = fs.readFileSync(path.join(__dirname, 'nested-popup.html'), 'utf8');
  const inline = [...html.matchAll(/<style>([\s\S]*?)<\/style>/g)].map(m => m[1]).join('\n');
  assert.match(inline, /html,body\{[^}]*background:transparent/);
  const backgrounds = [...inline.matchAll(/background(?:-color)?\s*:\s*([^;}]+)/g)].map(m => m[1].trim());
  assert.deepEqual(backgrounds, ['transparent'], 'iframe 文档内联样式只允许透明底');
  const sheets = [...html.matchAll(/<link[^>]+href="([^"]+)"/g)].map(m => m[1]);
  assert.deepEqual(sheets, ['theme.css']);
  const themeCss = fs.readFileSync(path.join(__dirname, 'theme.css'), 'utf8');
  let rootBlocks = 0;
  for (const block of themeCss.matchAll(/(^|\})\s*([^{}@]*?)\{([^{}]*)\}/g)) {
    const selector = block[2];
    if (/(^|[\s,])(:root|html|body)\b/.test(selector)) {
      rootBlocks++;
      assert.doesNotMatch(block[3], /(^|;|\s)background(-color)?\s*:/, 'theme.css 不给 iframe 根画底：' + selector.trim());
    }
  }
  assert.ok(rootBlocks >= 2, '扫到了 theme.css 的 :root 规则');
  // iframe 里的弹窗与第一层吃同一份 content.css（同一条 0.72 / 0.62 填充规则）。
  const nestedJs = fs.readFileSync(path.join(__dirname, 'nested-popup.js'), 'utf8');
  assert.match(nestedJs, /stylesheet\.href = 'vendor\/content\.css'/);
  const w = world();
  w.receive({ type: 'render', data: { popupJson: '[]', theme: { '--fushi-color-scheme': 'light' }, glassBackdrop: true } });
  assert.equal(w.document.documentElement.style.values['background'], undefined);
  assert.equal(w.document.documentElement.style.values['background-color'], undefined);
});
