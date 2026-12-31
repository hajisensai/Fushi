// Fushi 浏览器扩展设置：自动连接优先，用户覆盖与字幕偏好存 chrome.storage.local。
const $ = (id) => document.getElementById(id);
// options.html 与 options.js 任何一次不同步（改版删了控件、或旧 HTML 配新 JS）都会让 $()
// 返回 null；顶层直接 .addEventListener 一抛，它后面注册的所有卡片（版本与更新等）全部
// 不执行，整页静默变砖。统一走 on()：控件不在就跳过这一条绑定，其余照常。
const on = (id, type, handler) => {
  const el = $(id);
  if (el) el.addEventListener(type, handler);
  return el;
};
// 自动配置（fushi-defaults.js）。<script> 只在页面打开那一刻读一次；app 改密钥 / 端口后会就地重写
// 磁盘上的这个文件，所以显示占位与「恢复自动配置」前都经 loadAutoDefaults() 重读磁盘当前值。
let D = self.FUSHI_DEFAULTS || { host: '127.0.0.1', port: 19633, token: '' };
// 界面文案统一走 i18n.js（fushiT）。
const tr = (key, params) => (typeof self.fushiT === 'function' ? self.fushiT(key, params) : key);
// 开关 / 下拉的缺省值只在 settings-manifest.js（self.FUSHI_SETTINGS_MANIFEST，本页先于本文件
// 加载）里写一次；app 的「浏览器设置」从同一份生成的 const 表取（架构重构 M3）。
const SETTINGS_MANIFEST = globalThis.FUSHI_SETTINGS_MANIFEST;
const settingDefaults = Object.freeze(Object.fromEntries(
  Object.entries(SETTINGS_MANIFEST.toggles).map(([key, spec]) => [key, spec.default]),
));
const toggleIds = Object.freeze({
  shiftHoverLookup: 'shiftHoverLookup',
  nfSubList: 'netflixSubtitlePanel',
  subtitleOverlayEnabled: 'subtitleOverlayEnabled',
  subtitleDragDropEnabled: 'subtitleDragDropEnabled',
  subtitleAutoScroll: 'subtitleAutoScroll',
  nfHideNext: 'netflixHideNextEpisode',
  subtitlePauseOnLookup: 'subtitlePauseOnLookup',
  subtitleResumeOnLookupLeave: 'subtitleResumeOnLookupLeave',
  subtitleOverlayAutoLookup: 'subtitleOverlayAutoLookup',
  subtitleLookupOnPage: 'subtitleLookupOnPage',
  subtitleOverlayAllTracks: 'subtitleOverlayAllTracks',
  subtitleOverlayBackground: 'subtitleOverlayBackground',
  studyTrackVideo: 'studyTrackVideo',
  subtitleReplaceNative: 'subtitleReplaceNative',
  subtitleMergeAsrSentences: 'subtitleMergeAsrSentences',
  subtitleHidden: 'subtitleHidden',
  touchLookupTap: 'touchLookupTap',
  touchLookupHold: 'touchLookupHold',
  extensionPureBlack: 'extensionPureBlack',
  mobileSubtitleDrawer: 'mobileSubtitleDrawer',
  playerControls: 'playerControls',
  videoShortcutPrevCue: 'videoShortcutPrevCue',
  videoShortcutNextCue: 'videoShortcutNextCue',
  videoShortcutReplayCue: 'videoShortcutReplayCue',
  videoShortcutTogglePanel: 'videoShortcutTogglePanel',
  videoShortcutToggleSubtitleHide: 'videoShortcutToggleSubtitleHide',
  videoShortcutToggleSubtitleMask: 'videoShortcutToggleSubtitleMask',
  videoShortcutOffsetMinus: 'videoShortcutOffsetMinus',
  videoShortcutOffsetPlus: 'videoShortcutOffsetPlus',
  videoShortcutOffsetReset: 'videoShortcutOffsetReset',
  videoShortcutCopyCue: 'videoShortcutCopyCue',
  videoShortcutFavoriteCue: 'videoShortcutFavoriteCue',
  videoShortcutRateDown: 'videoShortcutRateDown',
  videoShortcutRateUp: 'videoShortcutRateUp',
  videoShortcutSeekBack: 'videoShortcutSeekBack',
  videoShortcutSeekForward: 'videoShortcutSeekForward',
  videoShortcutHoldSpeed: 'videoShortcutHoldSpeed',
});
const shortcutKeys = Object.freeze(Object.values(toggleIds).filter((key) => key.startsWith('videoShortcut')));
// 下拉型设置：控件 id → 存储键 → 默认值（控件 id 与存储键同名）。取值说明见 settings-manifest.js。
const selectSettings = Object.freeze(Object.fromEntries(
  Object.entries(SETTINGS_MANIFEST.selects).map(([key, spec]) => [key, Object.freeze({ key, fallback: spec.default })]),
));

let toastTimer = null;
function toast(message) {
  const el = $('status');
  if (!el) return;
  el.textContent = message;
  el.classList.add('is-visible');
  if (toastTimer) clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.remove('is-visible'), 2600);
}

function runtimeMessage(message) {
  return new Promise((resolve) => {
    try {
      chrome.runtime.sendMessage(message, (response) => {
        try {
          if (chrome.runtime.lastError) return resolve(null);
        } catch (_) {
          return resolve(null);
        }
        resolve(response || null);
      });
    } catch (_) {
      resolve(null);
    }
  });
}

// 重读扩展目录里 fushi-defaults.js 的磁盘当前内容（与 background 的 refreshAutoConfigDefaults
// 同一解析器 auto-config.js）。读不到 / 解析不出完整三元组时保持现值。build 不动：它描述的是
// 浏览器当前加载的代码版本。
async function loadAutoDefaults() {
  try {
    const r = await fetch(chrome.runtime.getURL('fushi-defaults.js'), { cache: 'no-store' });
    if (!r.ok) return;
    const fresh = self.FUSHI_AUTO_CONFIG.parseDefaultsSource(await r.text());
    if (fresh) D = Object.assign({}, D, fresh);
  } catch (_) { /* 文件不可读：沿用页面打开时的自动配置 */ }
}

function applyAutoDefaultPlaceholders() {
  $('host').placeholder = D.host || '127.0.0.1';
  showHostDependentPlaceholders();
}

// 端口、密钥两栏的占位 = 留空时真正会用的值，跟着 Host 栏变：https 地址的端口是 443，不是自动配置的
// 端口；自动配置的密钥只用于自动配置的那台机器，换了地址就要自己填。
function showHostDependentPlaceholders() {
  const address = self.FUSHI_ADDRESS.resolve({
    host: $('host').value, port: '', defaultHost: D.host, defaultPort: D.port || 19633,
  });
  $('port').placeholder = String(address.ok ? address.port : D.port || 19633);
  $('token').placeholder = D.token && address.ok && address.autoHost ? tr('opt_token_auto_placeholder') : '';
}

// 「恢复自动配置」：清掉手动保存的 host / port / token，改用 Fushi 写入的自动配置。高级连接设置里的
// #reset 与状态卡里的 #connRestoreAuto 共用这一处理。
async function restoreAutoConfig() {
  await chrome.storage.local.set({ host: '', port: 0, token: '' });
  $('host').value = '';
  $('port').value = '';
  $('token').value = '';
  showAddressError(null);
  await loadAutoDefaults();
  applyAutoDefaultPlaceholders();
  toast(tr('opt_toast_auto_config_restored'));
  await refreshConnection(true);
}

// 输入框里的地址按 connection-address.js 解析（空栏 = 自动配置）：与 background 发请求用的是同一套规则。
function typedAddress() {
  return self.FUSHI_ADDRESS.resolve({
    host: $('host').value, port: $('port').value, defaultHost: D.host, defaultPort: D.port,
  });
}
// background 没回诊断时（刚重载 / 被回收）的兜底显示。
function fallbackConnection() {
  const address = typedAddress();
  return address.ok
    ? { state: 'offline', port: address.port, base: address.base }
    : { state: 'invalid-address', port: null, base: '', reason: address.error };
}

/**
 * 地址栏下方的错误说明；null = 收起。
 * @param {string|null} message
 */
function showAddressError(message) {
  const el = $('addressError');
  if (!el) return;
  el.textContent = message || '';
  el.hidden = !message;
}
// 保存前的检查：解析不出来，或两处定的端口不同（以哪个为准用户看不出来），都不保存。完整地址没写端口也
// 算定了端口（80 / 443）：以前存过的端口还留在 Port 栏里时，新贴进来的地址会被悄悄接上那个旧端口。
function addressProblem() {
  const address = typedAddress();
  if (!address.ok) return self.FUSHI_CONNECTION.addressErrorText(address.error);
  if (address.hostPort !== null && address.hostPort !== address.port) {
    return tr('opt_address_err_port_conflict', { inAddress: address.hostPort, inField: address.port });
  }
  return null;
}

// 连接探测结果（null = 探测中）。文案由 renderConnectionCopy 按当前语言现算：语言包异步到货 /
// 用户在本页换语言后要按新语言重画（见文末 fushiI18n.onChange，BUG-5906 同类）。
let connectionShown = null;
function renderConnectionCopy() {
  const card = $('connectionCard');
  const title = $('connTitle');
  const detail = $('connDetail');
  if (!connectionShown) {
    if (card) card.dataset.tone = 'loading';
    if (title) title.textContent = tr('opt_connTitle_heading');
    if (detail) detail.textContent = tr('opt_connDetail_text');
    return;
  }
  const c = connectionShown;
  const copy = self.FUSHI_CONNECTION.copy(c);
  if (card) card.dataset.tone = copy.tone;
  if (title) title.textContent = copy.title;
  if (detail) detail.textContent = copy.detail;
}

async function refreshConnection(force) {
  const endpoint = $('connEndpoint');
  const button = $('check');
  connectionShown = null;
  renderConnectionCopy();
  if (button) button.disabled = true;

  const response = await runtimeMessage({ type: 'connectionStatus', force: force === true });
  const connection = response && response.connection
    ? response.connection
    : fallbackConnection();
  connectionShown = connection;
  renderConnectionCopy();
  if (endpoint) endpoint.textContent = connection.base || $('host').value.trim();
  if (button) button.disabled = false;
  // 状态卡就地给出解法：只在「恢复自动配置」确实能解决当前状态时出现（用户手动覆盖过连接设置）。
  const restore = $('connRestoreAuto');
  if (restore) {
    restore.hidden = !self.FUSHI_CONNECTION.autoConfigFixable(connection);
  }

  // 解法就在这份表单里的状态直接展开它；手动填的地址连不上也算（多半是地址 / 端口填错）。
  const states = self.FUSHI_CONNECTION.states;
  const manualAddress = self.FUSHI_CONNECTION.targetOf(connection) !== self.FUSHI_CONNECTION.targets.auto;
  if (connection.state === states.unauthorized || connection.state === states.wrongService ||
      connection.state === states.invalidAddress ||
      (manualAddress && (connection.state === states.offline || connection.state === states.noResponse))) {
    $('advancedConnection').open = true;
  }
}

async function loadSettings() {
  await loadAutoDefaults();
  applyAutoDefaultPlaceholders();

  // 旧 subtitleHoverPause / videoShortcutsEnabled 只作一次向后兼容读取：
  // 新键已有显式值时永远优先；旧键不再由 UI 写入。
  const keys = ['host', 'port', 'token', 'subtitleHoverPause', 'videoShortcutsEnabled',
    'popupSizeFromApp', 'extensionPalette'].concat(Object.values(toggleIds))
    .concat(Object.values(selectSettings).map((s) => s.key));
  const saved = await chrome.storage.local.get(keys);
  if (saved.host != null && saved.host !== '') $('host').value = saved.host;
  if (saved.port != null && saved.port !== 0) $('port').value = saved.port;
  if (saved.token != null && saved.token !== '') $('token').value = saved.token;
  showHostDependentPlaceholders();

  for (const [id, key] of Object.entries(toggleIds)) {
    const input = $(id);
    if (!input) continue;
    let value = saved[key];
    if (typeof value !== 'boolean' && key === 'subtitlePauseOnLookup') {
      value = saved.subtitleHoverPause;
    }
    if (typeof value !== 'boolean' && shortcutKeys.includes(key) && settingDefaults[key] !== false) {
      value = saved.videoShortcutsEnabled;
    }
    // 纯黑没写过：旧「纯黑」预设用户缺省开（与 theme.js pureBlackFrom 同律，显示与生效一致）。
    if (typeof value !== 'boolean' && key === 'extensionPureBlack') {
      value = saved.extensionPalette === 'black-theme';
    }
    input.checked = typeof value === 'boolean' ? value : settingDefaults[key];
    input.addEventListener('change', async () => {
      await chrome.storage.local.set({ [key]: input.checked });
      toast(tr('opt_toast_updated', { name: input.closest('.setting-row').querySelector('strong').textContent }));
    });
  }
  for (const [id, spec] of Object.entries(selectSettings)) {
    const select = $(id);
    if (!select) continue;
    const value = SETTINGS_MANIFEST.select(saved, spec.key);
    const known = Array.from(select.options).some((o) => o.value === value);
    select.value = known ? value : spec.fallback;
    select.addEventListener('change', async () => {
      await chrome.storage.local.set({ [spec.key]: select.value });
      toast(tr('opt_toast_updated', { name: select.closest('.setting-row').querySelector('strong').textContent }));
    });
  }
  await loadPopupSize(saved);
  await loadPopupFontSize();
  await loadWordAudioVolume();
  await loadScanDelay();
  await loadShortcutKeys();
}

// ── 查词框大小 ──
// 尺寸真相源是 app 的 `extension_popup_max_width/height` 偏好；写入口只有一条
// `POST /api/extension/popup-size`（弹窗拖拽把手、侧边栏拖拽把手、这里三处共用，
// background.js 的 'popupSize' 消息就是它）。**这里绝不在扩展本地另存一份尺寸**——
// 那会变成第二个真相源，用户在 app 设置页调完发现不生效。
// 回显值来自 content.js 在每次查词时镜像下来的 `popupSizeFromApp`（只读，不参与决策）。
const popupSizeIds = Object.freeze(['popupSizeWidth', 'popupSizeHeight']);

function fillPopupSizeInputs(mirror) {
  const m = mirror && typeof mirror === 'object' ? mirror : null;
  const w = $('popupSizeWidth');
  const h = $('popupSizeHeight');
  // 输入框正被编辑时不覆盖用户正在打的字（镜像会随每次查词更新）。
  if (w && document.activeElement !== w) w.value = m && m.width > 0 ? String(Math.round(m.width)) : '';
  if (h && document.activeElement !== h) h.value = m && m.height > 0 ? String(Math.round(m.height)) : '';
}

async function submitPopupSize() {
  const size = fushiClampPopupSize($('popupSizeWidth').value, $('popupSizeHeight').value);
  if (!size) {
    // 两个都得有值才能提交（端点契约是 {maxWidth, maxHeight} 一对）。清空 = 不改。
    return;
  }
  $('popupSizeWidth').value = String(size.width);   // 让用户当场看到被夹住的值
  $('popupSizeHeight').value = String(size.height);
  const resp = await runtimeMessage(
    { type: 'popupSize', maxWidth: size.width, maxHeight: size.height });
  if (resp && resp.ok) {
    toast(tr('opt_toast_popup_size_saved'));
  } else {
    toast(tr('opt_toast_popup_size_not_saved'));
  }
}

async function loadPopupSize(saved) {
  const store = saved && Object.prototype.hasOwnProperty.call(saved, 'popupSizeFromApp')
    ? saved
    : await chrome.storage.local.get(['popupSizeFromApp']);
  fillPopupSizeInputs(store.popupSizeFromApp);
  for (const id of popupSizeIds) {
    // change（失焦/回车）而非 input：边打字边发请求会把「4」当成 4px 提交上去。
    on(id, 'change', submitPopupSize);
  }
}

// ── 词典字号（只作用于浏览器的可选覆盖，见 popup-size.js FUSHI_POPUP_FONT_SIZE_KEY）──
// 留空 = 跟随 Fushi（删键，不存等值快照）；越界值夹进范围后回显，让用户当场看到实际生效值。
// ── 自定义快捷键（用户群 10-09）──
// 判定 / 规范化 / 显示全在 video-shortcuts.js（页面先于本文件加载，FUSHI_VIDEO_SHORTCUTS），
// 这里只做录入：点键帽 → 按下新组合 → 查重 → 写 videoShortcutKeys（只存改过的动作，
// 改回默认即删项，全删则删键）。Esc 取消，Backspace / Delete 恢复该动作的默认键。
const VS = (typeof self !== 'undefined' && self.FUSHI_VIDEO_SHORTCUTS) || null;
const SHORTCUT_KEYS_SETTING = VS ? VS.KEYS_SETTING : 'videoShortcutKeys';
let shortcutCustom = {};
let shortcutRecording = null; // {button, action, onKey, onBlur}

function shortcutActionName(action) {
  const btn = document.querySelector ? document.querySelector('[data-shortcut-action="' + action + '"]') : null;
  const strong = btn && btn.closest ? btn.closest('.shortcut-row').querySelector('strong') : null;
  return strong ? strong.textContent : action;
}

function renderShortcutKeys() {
  if (!VS || !document.querySelectorAll) return;
  const combos = VS.resolveCombos(shortcutCustom);
  for (const btn of document.querySelectorAll('[data-shortcut-action]')) {
    if (shortcutRecording && shortcutRecording.button === btn) continue;
    const action = btn.dataset.shortcutAction;
    btn.textContent = VS.formatCombo(combos[action]) || '—';
    btn.dataset.custom = shortcutCustom[action] ? '1' : '';
    btn.dataset.recording = '';
  }
}

function stopShortcutRecording() {
  const rec = shortcutRecording;
  if (!rec) return;
  shortcutRecording = null;
  window.removeEventListener('keydown', rec.onKey, true);
  rec.button.removeEventListener('blur', rec.onBlur);
  renderShortcutKeys();
}

async function saveShortcutCustom(next) {
  shortcutCustom = next;
  if (Object.keys(next).length) await chrome.storage.local.set({ [SHORTCUT_KEYS_SETTING]: next });
  else await chrome.storage.local.remove(SHORTCUT_KEYS_SETTING);
}

function startShortcutRecording(button) {
  if (!VS) return;
  if (shortcutRecording) stopShortcutRecording();
  const action = button.dataset.shortcutAction;
  const onKey = async (e) => {
    e.preventDefault();
    e.stopPropagation();
    const ctrl = e.ctrlKey || e.metaKey;
    if (e.key === 'Escape' && !ctrl && !e.shiftKey && !e.altKey) { stopShortcutRecording(); return; }
    if ((e.key === 'Backspace' || e.key === 'Delete') && !ctrl && !e.shiftKey && !e.altKey) {
      const next = Object.assign({}, shortcutCustom);
      delete next[action];
      stopShortcutRecording();
      await saveShortcutCustom(next);
      renderShortcutKeys();
      toast(tr('opt_toast_shortcut_reset', { name: shortcutActionName(action) }));
      return;
    }
    const combo = VS.comboFromEvent({ key: e.key, code: e.code, ctrl, shift: e.shiftKey, alt: e.altKey });
    if (!combo) return; // 只按了修饰键：继续等主键
    const conflict = VS.conflictOf(VS.resolveCombos(shortcutCustom), action, combo);
    if (conflict) {
      toast(tr('opt_toast_shortcut_conflict', { combo: VS.formatCombo(combo), name: shortcutActionName(conflict) }));
      return; // 留在录入态，换一个组合
    }
    const next = Object.assign({}, shortcutCustom);
    if (combo === VS.DEFAULT_COMBOS[action]) delete next[action];
    else next[action] = combo;
    stopShortcutRecording();
    await saveShortcutCustom(next);
    renderShortcutKeys();
    toast(tr('opt_toast_shortcut_saved', { name: shortcutActionName(action), combo: VS.formatCombo(combo) }));
  };
  const onBlur = () => stopShortcutRecording();
  shortcutRecording = { button, action, onKey, onBlur };
  button.dataset.recording = '1';
  button.textContent = tr('opt_shortcut_recording');
  window.addEventListener('keydown', onKey, true);
  button.addEventListener('blur', onBlur);
}

async function loadShortcutKeys() {
  if (!VS || !document.querySelectorAll) return;
  const store = await chrome.storage.local.get([SHORTCUT_KEYS_SETTING]);
  const raw = store[SHORTCUT_KEYS_SETTING];
  shortcutCustom = raw && typeof raw === 'object' ? Object.assign({}, raw) : {};
  for (const btn of document.querySelectorAll('[data-shortcut-action]')) {
    btn.addEventListener('click', (e) => {
      // 键帽在 <label for=开关> 里：点它是改键，不是翻开关。
      e.preventDefault();
      e.stopPropagation();
      if (shortcutRecording && shortcutRecording.button === btn) stopShortcutRecording();
      else startShortcutRecording(btn);
    });
  }
  renderShortcutKeys();
}

// popup-size.js 在页面里先于本文件加载；node 测试壳只装本文件时按同值回落。
const POPUP_FONT_KEY = typeof FUSHI_POPUP_FONT_SIZE_KEY === 'string' ? FUSHI_POPUP_FONT_SIZE_KEY : 'popupFontSize';
const POPUP_FONT_MIN = typeof FUSHI_POPUP_FONT_SIZE_MIN === 'number' ? FUSHI_POPUP_FONT_SIZE_MIN : 10;
const POPUP_FONT_MAX = typeof FUSHI_POPUP_FONT_SIZE_MAX === 'number' ? FUSHI_POPUP_FONT_SIZE_MAX : 40;
function normalizePopupFontSize(value) {
  if (typeof fushiNormalizePopupFontSize === 'function') return fushiNormalizePopupFontSize(value);
  const n = Math.round(Number(value));
  return typeof value === 'number' && n >= POPUP_FONT_MIN && n <= POPUP_FONT_MAX ? n : null;
}

function fillPopupFontSize(value) {
  const input = $('popupFontSize');
  if (!input || document.activeElement === input) return;
  const px = normalizePopupFontSize(value);
  input.value = px == null ? '' : String(px);
}

async function submitPopupFontSize() {
  const input = $('popupFontSize');
  if (!input) return;
  const raw = String(input.value || '').trim();
  if (!raw) {
    await chrome.storage.local.remove(POPUP_FONT_KEY);
    toast(tr('opt_toast_popup_font_size_follow'));
    return;
  }
  const n = Number(raw);
  if (!isFinite(n)) { input.value = ''; return; }
  const px = Math.min(POPUP_FONT_MAX, Math.max(POPUP_FONT_MIN, Math.round(n)));
  input.value = String(px);
  await chrome.storage.local.set({ [POPUP_FONT_KEY]: px });
  toast(tr('opt_toast_popup_font_size_saved', { size: px }));
}

async function loadPopupFontSize() {
  const store = await chrome.storage.local.get([POPUP_FONT_KEY]);
  fillPopupFontSize(store[POPUP_FONT_KEY]);
  on('popupFontSize', 'change', submitPopupFontSize);
}

// ── 查词音量（只作用于浏览器的可选覆盖，见 word-audio-volume.js）──
function fillWordAudioVolume(value) {
  const input = $('wordAudioVolume');
  if (!input || document.activeElement === input) return;
  const percent = fushiNormalizeWordAudioVolume(value);
  input.value = percent === null ? '' : String(percent);
}

async function submitWordAudioVolume() {
  const input = $('wordAudioVolume');
  const raw = input.value.trim();
  if (raw === '') {
    await chrome.storage.local.remove(FUSHI_WORD_AUDIO_VOLUME_KEY);
  } else {
    const percent = Math.min(100, Math.max(0, Math.round(Number(raw)))); // type=number：raw 必是数
    input.value = String(percent);
    await chrome.storage.local.set({ [FUSHI_WORD_AUDIO_VOLUME_KEY]: percent });
  }
  toast(tr('opt_toast_updated', { name: tr('opt_wordAudioVolume_title') }));
}

async function loadWordAudioVolume() {
  const store = await chrome.storage.local.get([FUSHI_WORD_AUDIO_VOLUME_KEY]);
  fillWordAudioVolume(store[FUSHI_WORD_AUDIO_VOLUME_KEY]);
  on('wordAudioVolume', 'change', submitWordAudioVolume);
}

// ── 悬停扫描延迟（反馈 L4Vhk0hOjM，content.js / side-panel.js fushiNormalizeScanDelay 读）──
// storage.scanDelay：毫秒整数 0–2000，缺省 0（立即查）。只在查词按键为 none 时生效，
// 按键模式下输入框置灰（值保留，切回 none 即恢复）。
const SCAN_DELAY_MAX_MS = 2000;
function normalizeScanDelay(value) {
  if (typeof value !== 'number' || !isFinite(value)) return 0;
  const ms = Math.round(value);
  return ms <= 0 ? 0 : Math.min(SCAN_DELAY_MAX_MS, ms);
}

function fillScanDelay(value) {
  const input = $('scanDelay');
  if (!input || document.activeElement === input) return;
  input.value = String(normalizeScanDelay(value));
}

function syncScanDelayEnabled() {
  const input = $('scanDelay');
  const modifier = $('scanModifier');
  if (!input) return;
  input.disabled = !!modifier && modifier.value !== 'none';
}

async function submitScanDelay() {
  const input = $('scanDelay');
  if (!input) return;
  const raw = String(input.value || '').trim();
  const n = raw ? Number(raw) : 0;
  const ms = normalizeScanDelay(isFinite(n) ? n : 0);
  input.value = String(ms);
  await chrome.storage.local.set({ scanDelay: ms });
  toast(tr('opt_toast_scan_delay_saved', { ms }));
}

async function loadScanDelay() {
  const store = await chrome.storage.local.get(['scanDelay']);
  fillScanDelay(store.scanDelay);
  syncScanDelayEnabled();
  on('scanDelay', 'change', submitScanDelay);
  on('scanModifier', 'change', syncScanDelayEnabled);
}

on('connectionForm', 'submit', async (event) => {
  event.preventDefault();
  const problem = addressProblem();
  showAddressError(problem);
  if (problem) return;
  await chrome.storage.local.set({
    host: $('host').value.trim(),
    port: parseInt($('port').value, 10) || 0,
    token: $('token').value.trim(),
  });
  toast(tr('opt_toast_connection_saved'));
  await refreshConnection(true);
});

for (const id of ['host', 'port']) on(id, 'input', () => showAddressError(null));
on('host', 'input', showHostDependentPlaceholders);

on('reset', 'click', restoreAutoConfig);
on('connRestoreAuto', 'click', restoreAutoConfig);

// 覆盖层位置：拖过的位置存 subtitleOverlayPosition（视频分数坐标）；删键即回默认（居中、底锚 88%），
// 已打开的视频页经 storage.onChanged 立刻重摆。
on('resetSubtitleOverlayPosition', 'click', async () => {
  await chrome.storage.local.remove('subtitleOverlayPosition');
  toast(tr('opt_toast_overlay_position_reset'));
});

// ── 字幕遮布（subtitle-mask.js）：一个对象 subtitleMask 存开关 / 外观 / 强度 / 位置，整份等于默认就删键。
// 纯函数（normalize / writeOf / LIMITS）全部借 subtitle-mask.js，这里不重复任何默认值或上下限。
// 位置只能在视频上调（播放器 Fushi 菜单「调整遮布」或快捷键），这里只给「重置位置」。
const MASK = self.FUSHI_SUBTITLE_MASK || null;
let subtitleMaskCurrent = MASK ? MASK.normalize(null) : null;
let subtitleMaskWriteTimer = null;

function fillSubtitleMaskInputs(raw) {
  if (!MASK) return;
  subtitleMaskCurrent = MASK.normalize(raw);
  const s = subtitleMaskCurrent;
  const enabled = $('subtitleMaskEnabled');
  if (enabled) enabled.checked = s.enabled;
  const appearance = $('subtitleMaskAppearance');
  if (appearance && document.activeElement !== appearance) appearance.value = s.appearance;
  const strength = $('subtitleMaskStrength');
  if (strength) {
    const field = s.appearance === 'solid' ? 'opacity' : 'blur';
    const lim = MASK.LIMITS[field];
    strength.min = String(lim[0]);
    strength.max = String(lim[1]);
    if (document.activeElement !== strength) strength.value = String(s[field]);
    const out = document.querySelector('output[for="subtitleMaskStrength"]');
    if (out) out.dataset.unit = field === 'opacity' ? '%' : 'px';
    formatRangeOutput('subtitleMaskStrength', strength.value);
  }
  const strengthTitle = $('subtitleMaskStrengthTitle');
  if (strengthTitle) {
    strengthTitle.textContent = tr(s.appearance === 'solid' ? 'opt_subtitleMaskOpacity_title' : 'opt_subtitleMaskBlur_title');
  }
}

function writeSubtitleMask(patch, immediate) {
  if (!MASK) return;
  subtitleMaskCurrent = MASK.normalize(Object.assign({}, subtitleMaskCurrent, patch));
  if (subtitleMaskWriteTimer) clearTimeout(subtitleMaskWriteTimer);
  const commit = () => {
    subtitleMaskWriteTimer = null;
    const w = MASK.writeOf(subtitleMaskCurrent);
    if (w.remove) chrome.storage.local.remove(w.remove);
    else chrome.storage.local.set({ [w.set]: w.value });
  };
  // 滑杆拖动期间去抖（与字幕外观同一条纪律），离散控件立即落盘。
  if (immediate) commit();
  else subtitleMaskWriteTimer = setTimeout(commit, 120);
}

async function loadSubtitleMask() {
  if (!MASK) return;
  let got = null;
  try { got = await chrome.storage.local.get(MASK.KEY); } catch (_) { got = null; }
  fillSubtitleMaskInputs(got ? got[MASK.KEY] : null);
  on('subtitleMaskEnabled', 'change', (e) => {
    writeSubtitleMask({ enabled: e.target.checked === true }, true);
    toast(tr('opt_toast_updated', { name: tr('opt_subtitleMask_title') }));
  });
  on('subtitleMaskAppearance', 'change', (e) => {
    writeSubtitleMask({ appearance: e.target.value }, true);
    fillSubtitleMaskInputs(subtitleMaskCurrent);
  });
  const strength = $('subtitleMaskStrength');
  if (strength) {
    const field = () => (subtitleMaskCurrent && subtitleMaskCurrent.appearance === 'solid' ? 'opacity' : 'blur');
    strength.addEventListener('input', () => {
      formatRangeOutput('subtitleMaskStrength', strength.value);
      writeSubtitleMask({ [field()]: Number(strength.value) }, false);
    });
    strength.addEventListener('change', () => {
      writeSubtitleMask({ [field()]: Number(strength.value) }, true);
      strength.value = String(subtitleMaskCurrent[field()]);
    });
  }
  on('resetSubtitleMaskPosition', 'click', () => {
    writeSubtitleMask(MASK.rectOf(MASK.resetRect(subtitleMaskCurrent)), true);
    toast(tr('opt_toast_mask_position_reset'));
  });
}

try {
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area !== 'local' || !MASK || !changes || !changes[MASK.KEY]) return;
    fillSubtitleMaskInputs(changes[MASK.KEY].newValue);
  });
} catch (_) { /* 测试壳没有 onChanged：只少热同步，其余绑定照常 */ }

on('showToken', 'click', () => {
  const token = $('token');
  const visible = token.type === 'text';
  token.type = visible ? 'password' : 'text';
  $('showToken').textContent = tr(visible ? 'opt_showToken_button' : 'opt_hideToken_button');
});

on('check', 'click', () => refreshConnection(true));

let lookupPerfRawLogs = [];

function formatLookupPerfValue(key, value) {
  if (typeof value === 'number') {
    if (key.endsWith('Ms') || key === 'renderMs' || key === 'sinceRequestMs') return value + 'ms';
    if (key === 'responseChars') return Math.round(value / 1024) + 'K chars';
    if (key === 'responseBytes') return Math.round(value / 1024) + 'KiB';
  }
  return String(value);
}

function formatLookupPerfLog(item) {
  const ignored = new Set([
    'at', 'id', 'surface', 'stage', 'term', 'termLength', 'maximumTerms',
    'responseReadyEpochMs',
  ]);
  const time = item.at ? new Date(item.at).toLocaleTimeString([], { hour12: false }) : '--:--:--';
  const parts = [];
  for (const [key, value] of Object.entries(item || {})) {
    if (ignored.has(key) || value == null || value === '') continue;
    parts.push(key + '=' + formatLookupPerfValue(key, value));
  }
  return time + ' [' + String(item.id || '-') + '] ' +
    String(item.surface || '-') + '/' + String(item.stage || '-') +
    (Number.isFinite(item.termLength) ? ' len=' + item.termLength : '') +
    (parts.length ? '\n  ' + parts.join(' · ') : '');
}

async function refreshLookupPerfLogs() {
  const output = $('lookupPerfOutput');
  const summary = $('lookupPerfSummary');
  if (output) output.textContent = tr('opt_perf_reading');
  const response = await runtimeMessage({ type: 'lookupPerfGet' });
  lookupPerfRawLogs = response && Array.isArray(response.logs) ? response.logs : [];
  if (summary) summary.textContent = lookupPerfRawLogs.length
    ? tr('opt_perf_recorded', { n: lookupPerfRawLogs.length })
    : tr('opt_lookupPerfSummary_desc');
  if (!output) return;
  output.textContent = lookupPerfRawLogs.length
    ? lookupPerfRawLogs.map(formatLookupPerfLog).join('\n\n')
    : tr('opt_lookupPerfOutput_text');
  output.scrollTop = output.scrollHeight;
}

// 「这个浏览器不支持的功能」：按能力检测逐条显示，文案由 data-i18n 负责。
function renderCapabilities() {
  const caps = self.FUSHI_CAPABILITIES && self.FUSHI_CAPABILITIES.detect(chrome);
  if (!caps) return;
  const show = (id, on) => { const el = $(id); if (el) el.hidden = !on; };
  show('capabilitySidePanel', !caps.sidePanel);
  show('capabilityTabCapture', !caps.tabCapture);
  show('capabilityCard', !caps.sidePanel || !caps.tabCapture);
}
renderCapabilities();

on('lookupPerfPanel', 'toggle', () => {
  if ($('lookupPerfPanel').open) refreshLookupPerfLogs();
});

on('refreshLookupPerf', 'click', refreshLookupPerfLogs);

on('copyLookupPerf', 'click', async () => {
  try {
    await navigator.clipboard.writeText(JSON.stringify(lookupPerfRawLogs, null, 2));
    toast(tr('opt_toast_perf_copied'));
  } catch (_) {
    toast(tr('opt_toast_perf_copy_failed'));
  }
});

on('clearLookupPerf', 'click', async () => {
  const response = await runtimeMessage({ type: 'lookupPerfClear' });
  if (!response || response.ok !== true) {
    toast(tr('opt_toast_perf_clear_failed'));
    return;
  }
  lookupPerfRawLogs = [];
  const clearedOutput = $('lookupPerfOutput');
  if (clearedOutput) clearedOutput.textContent = tr('opt_lookupPerfOutput_text');
  const clearedSummary = $('lookupPerfSummary');
  if (clearedSummary) clearedSummary.textContent = tr('opt_lookupPerfSummary_desc');
  toast(tr('opt_toast_perf_cleared'));
});

// 「版本与更新」卡片：把自更新链路状态翻成人话（self-update.js describeUpdateState），
// 让「扩展怎么更新、现在是不是最新」在设置页一眼可见，不再只有失效时的角标。
async function refreshUpdateCard() {
  const titleEl = $('updTitle');
  const detailEl = $('updDetail');
  const buildEl = $('updBuild');
  if (!titleEl || !self.FUSHI_SELF_UPDATE) return;
  let stale = null;
  try {
    stale = (await chrome.storage.local.get('fushiUpdateStale')).fushiUpdateStale || null;
  } catch (_) { /* storage 不可用：按无 stale 渲染 */ }
  const packed = await self.FUSHI_SELF_UPDATE.detectPacked(chrome);
  const s = self.FUSHI_SELF_UPDATE.describeUpdateState(self.FUSHI_DEFAULTS, stale, packed);
  titleEl.textContent = tr('opt_updTitle_title') + ' · ' + s.title;
  if (detailEl) detailEl.textContent = s.detail;
  if (buildEl) buildEl.textContent = s.build ? 'build ' + s.build : '';
  // 语义色块（material.css「语义 tonal 色块」）：warn = 自更新失效，其余（ok / neutral）是中性卡。
  const card = $('updateCard');
  if (card) card.dataset.tone = s.tone || 'neutral';
}

chrome.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local') return;
  for (const [id, key] of Object.entries(toggleIds)) {
    if (!changes[key]) continue;
    const input = $(id);
    if (input) input.checked = changes[key].newValue === true;
  }
  for (const [id, spec] of Object.entries(selectSettings)) {
    if (!changes[spec.key]) continue;
    const select = $(id);
    if (select) select.value = SETTINGS_MANIFEST.select({ [spec.key]: changes[spec.key].newValue }, spec.key);
  }
  if (changes.popupSizeFromApp) fillPopupSizeInputs(changes.popupSizeFromApp.newValue);
  if (changes[FUSHI_WORD_AUDIO_VOLUME_KEY]) fillWordAudioVolume(changes[FUSHI_WORD_AUDIO_VOLUME_KEY].newValue);
  if (changes[POPUP_FONT_KEY]) fillPopupFontSize(changes[POPUP_FONT_KEY].newValue);
  if (changes.scanDelay) fillScanDelay(changes.scanDelay.newValue);
  if (changes.scanModifier) syncScanDelayEnabled();
  if (changes[SHORTCUT_KEYS_SETTING]) {
    const v = changes[SHORTCUT_KEYS_SETTING].newValue;
    shortcutCustom = v && typeof v === 'object' ? Object.assign({}, v) : {};
    renderShortcutKeys();
  }
  if (changes.fushiUpdateStale) refreshUpdateCard();
});

// BUG-1036：选项页每次打开都应报告当前真状态，不能复用 background 最多 5 秒的离线缓存；
// 手动“重新检测”本来就是 force=true，首次自动检测保持同一语义。
loadSettings().then(() => refreshConnection(true));
refreshUpdateCard();

// 语言包是异步取的（i18n.js loadLocale），用户也能在本页直接换界面语言：applyToDocument 只重写挂
// data-i18n 的静态节点，脚本按当前状态画的文案（连接卡、自动配置占位、更新卡、性能日志摘要、配色格）
// 要自己按新语言重画（BUG-5906 同类；字幕字体下拉在 loadSubtitleStyle 里另行订阅）。
if (self.fushiI18n && typeof self.fushiI18n.onChange === 'function') {
  self.fushiI18n.onChange(() => {
    applyAutoDefaultPlaceholders();
    renderConnectionCopy();
    refreshUpdateCard();
    const perfPanel = $('lookupPerfPanel');
    if (perfPanel && perfPanel.open) refreshLookupPerfLogs();
    renderPaletteGrid();
  });
}

// ── 配色主题（与 Fushi 本体同一套：跟随 Fushi / 预设 / 自定义，见 theme-palette.js / theme.js）──
// 选中项写 extensionPalette；自定义主题列表写 extensionCustomThemes（每项 {id, name, seed,
// surface, text, neutral}）。编辑器里每一次输入都直接落库——theme.js 的 storage 监听立刻把整页
// 重着色，所见即所得；不设「保存」按钮（与 app 的自定义主题页一致）。
const PALETTE = self.fushiThemePalette || null;
const THEME = self.fushiTheme || null;
let paletteState = { palette: (PALETTE && PALETTE.DEFAULT_PALETTE) || 'app', customThemes: [], appMirror: null };

function paletteLabel(id) {
  if (id === 'app') return tr('theme_palette_app');
  if (id.indexOf('custom:') === 0) {
    const t = paletteState.customThemes.find((x) => 'custom:' + x.id === id);
    return (t && t.name) || tr('theme_custom_untitled');
  }
  const p = PALETTE && PALETTE.presetFor(id);
  return p ? tr(p.labelKey) : id;
}

// 一张主题卡的预览色：页面底 / 顶栏 / 文字 / 强调色（当前明暗下）。
function swatchColors(id) {
  if (!PALETTE || !THEME) return null;
  // 按当前明暗预览：预设只决定配色家族，不决定明暗（用户 2026-10-06「切换主题时如果我是深色就要
  // 继续保持深色」），选中哪款页面明暗都不变。
  const scheme = THEME.resolve();
  let tokens = null;
  if (id === 'app') {
    tokens = PALETTE.tokensFromAppTheme(paletteState.appMirror && paletteState.appMirror[scheme], scheme);
    if (!tokens) return null;
  } else {
    // 预设 / 自定义按当前明暗与「纯黑深色背景」派生（与生效主题同一份算法），所见即所得。
    const spec = PALETTE.specFor(id, paletteState.customThemes);
    tokens = spec ? PALETTE.derive(spec, scheme, { pureBlack: !!(THEME && THEME.pureBlack) }) : null;
  }
  const pick = (name) => {
    if (tokens && tokens[name]) return tokens[name];
    // 派生不可用（material-color.js 缺席）：theme.css 的值经计算样式取，预览与页面同源。
    return getComputedStyle(document.documentElement).getPropertyValue(name).trim();
  };
  return {
    primary: pick('--fushi-primary'),
    surface: pick('--fushi-surface'),
    bg: pick('--fushi-bg'),
    bar: pick('--fushi-surface-strong'),
    text: pick('--fushi-text'),
  };
}

// 微缩界面预览（与 app 设置页 FushiSchemeSwatch / _SchemeMiniUiPainter 同一画法）：页面底 +
// 顶栏（带强调色小圆点）+ 两条文字线 + 强调色胶囊按钮。
function paletteMiniPreview(colors) {
  const pv = document.createElement('span');
  pv.className = 'palette-preview';
  pv.setAttribute('aria-hidden', 'true');
  if (!colors) {
    pv.classList.add('is-pending');
    return pv;
  }
  pv.style.setProperty('--sw-bg', colors.bg || colors.surface);
  pv.style.setProperty('--sw-bar', colors.bar || colors.surface);
  pv.style.setProperty('--sw-text', colors.text);
  pv.style.setProperty('--sw-primary', colors.primary);
  for (const part of ['pv-bar', 'pv-line pv-line-1', 'pv-line pv-line-2', 'pv-pill']) {
    const s = document.createElement('span');
    s.className = part;
    pv.appendChild(s);
  }
  return pv;
}

function paletteCheckBadge() {
  const b = document.createElement('span');
  b.className = 'palette-check';
  b.setAttribute('aria-hidden', 'true');
  appendIcon(b, 'check', 14);
  return b;
}

// Material Symbols Rounded 图标（icons.js）；脚本缺席时退回一个文字字形，不崩。
function appendIcon(parent, name, size, fallbackText) {
  if (typeof self.fushiIcon === 'function') {
    const svg = self.fushiIcon(name, { size });
    if (svg) { parent.appendChild(svg); return; }
  }
  if (fallbackText) parent.textContent = fallbackText;
}

// 主题卡网格的键盘：roving tabindex（Tab 只进出一次，落在选中项上），方向键移动焦点（上下按
// 实际排版的行列），Home/End 到首尾，Enter / 空格选中（button 原生行为）。
function paletteGridItems(grid) {
  return Array.prototype.slice.call(grid.querySelectorAll('.palette-swatch'));
}

function onPaletteGridKeydown(e) {
  const grid = e.currentTarget;
  const items = paletteGridItems(grid);
  const cur = items.indexOf(document.activeElement);
  if (cur < 0) return;
  let next = -1;
  if (e.key === 'ArrowRight') next = Math.min(items.length - 1, cur + 1);
  else if (e.key === 'ArrowLeft') next = Math.max(0, cur - 1);
  else if (e.key === 'Home') next = 0;
  else if (e.key === 'End') next = items.length - 1;
  else if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
    const rect = items[cur].getBoundingClientRect();
    const cx = rect.left + rect.width / 2;
    const down = e.key === 'ArrowDown';
    let best = -1, bestRow = Infinity, bestDx = Infinity;
    items.forEach((it, i) => {
      const r = it.getBoundingClientRect();
      const dy = down ? r.top - rect.top : rect.top - r.top;
      if (dy < 4) return; // 同一行或反方向
      const dx = Math.abs(r.left + r.width / 2 - cx);
      if (dy < bestRow - 4 || (Math.abs(dy - bestRow) <= 4 && dx < bestDx)) {
        best = i; bestRow = dy; bestDx = dx;
      }
    });
    next = best >= 0 ? best : cur;
  } else {
    return;
  }
  e.preventDefault();
  if (next === cur) return;
  items.forEach((it, i) => { it.tabIndex = i === next ? 0 : -1; });
  items[next].focus();
}

function renderPaletteGrid() {
  const grid = $('paletteGrid');
  if (!grid || !PALETTE) return;
  // 选中会触发 storage → 整格重建；记住焦点所在的卡，重建后还给它（否则键盘焦点掉回 body）。
  const active = document.activeElement;
  const refocus = active && grid.contains(active) ? (active.dataset.palette || active.id || '') : '';
  // 跟随 Fushi + 与 app 同一组 M3 经典预设 + 自定义。
  const ids = ['app'].concat(PALETTE.PRESETS.map((p) => p.key))
    .concat(paletteState.customThemes.map((t) => 'custom:' + t.id));
  grid.textContent = '';
  if (!grid.__fushiKeys) {
    grid.addEventListener('keydown', onPaletteGridKeydown);
    grid.__fushiKeys = true;
  }
  for (const id of ids) {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'palette-swatch';
    btn.dataset.palette = id;
    btn.setAttribute('role', 'radio');
    const selected = id === paletteState.palette;
    btn.setAttribute('aria-checked', selected ? 'true' : 'false');
    btn.tabIndex = selected ? 0 : -1;
    if (selected) btn.classList.add('is-selected');
    const colors = swatchColors(id);
    const name = document.createElement('span');
    name.className = 'palette-name';
    name.textContent = paletteLabel(id);
    btn.appendChild(paletteMiniPreview(colors));
    btn.appendChild(name);
    btn.appendChild(paletteCheckBadge());
    if (id === 'app' && !colors) btn.title = tr('theme_palette_app_pending');
    btn.addEventListener('click', () => selectPalette(id));
    grid.appendChild(btn);
  }
  const add = document.createElement('button');
  add.type = 'button';
  add.className = 'palette-swatch palette-add';
  add.id = 'paletteAdd';
  add.tabIndex = -1;
  const plus = document.createElement('span');
  plus.className = 'palette-preview';
  plus.setAttribute('aria-hidden', 'true');
  appendIcon(plus, 'add', 28, '+');
  const label = document.createElement('span');
  label.className = 'palette-name';
  label.textContent = tr('theme_custom_new');
  add.appendChild(plus);
  add.appendChild(label);
  add.addEventListener('click', createCustomTheme);
  grid.appendChild(add);
  // 当前选中项不在列表里（旧存储里的失效 id）时，让第一张卡可 Tab 进入。
  const items = paletteGridItems(grid);
  if (!items.some((it) => it.tabIndex === 0) && items.length) items[0].tabIndex = 0;
  if (refocus) {
    const back = items.find((it) => (it.dataset.palette || it.id) === refocus);
    if (back) {
      items.forEach((it) => { it.tabIndex = it === back ? 0 : -1; });
      back.focus();
    }
  }
  renderCustomThemeEditor();
}

async function selectPalette(id) {
  if (!PALETTE) return;
  // 只写调色板，绝不碰明暗设置：明暗由明暗设置单独决定（以前选「深邃 / 纯黑 / 灰暗」会把明暗强改成
  // 深色、选「米色 / 水色…」强改成浅色）。
  const patch = { extensionPalette: PALETTE.normalizePaletteId(id) };
  await chrome.storage.local.set(patch);
  toast(tr('opt_toast_updated', { name: paletteLabel(patch.extensionPalette) }));
}

function currentCustomTheme() {
  const id = paletteState.palette;
  if (id.indexOf('custom:') !== 0) return null;
  return paletteState.customThemes.find((t) => 'custom:' + t.id === id) || null;
}

async function createCustomTheme() {
  if (!PALETTE) return;
  const base = currentCustomTheme();
  const entry = PALETTE.normalizeCustomTheme({
    id: PALETTE.newThemeId(),
    name: base ? (base.name || tr('theme_custom_untitled')) + ' 2' : '',
    seed: base ? base.seed : PALETTE.DEFAULT_SEED,
    surface: base ? base.surface : null,
    text: base ? base.text : null,
    neutral: base ? base.neutral : false,
  });
  const list = paletteState.customThemes.concat([entry]);
  await chrome.storage.local.set({ extensionCustomThemes: list, extensionPalette: 'custom:' + entry.id });
  toast(tr('theme_custom_created'));
  const name = $('customThemeName');
  if (name) name.focus();
}

async function deleteCustomTheme() {
  const cur = currentCustomTheme();
  if (!cur) return;
  if (!confirm(tr('theme_custom_delete_confirm', { name: cur.name || tr('theme_custom_untitled') }))) return;
  const list = paletteState.customThemes.filter((t) => t.id !== cur.id);
  await chrome.storage.local.set({ extensionCustomThemes: list, extensionPalette: PALETTE.DEFAULT_PALETTE });
  toast(tr('theme_custom_deleted'));
}

// 编辑器控件 → 当前自定义主题条目；每次输入直接落库。
let customThemeWriteTimer = null;
function writeCustomThemeFromEditor() {
  const cur = currentCustomTheme();
  if (!cur || !PALETTE) return;
  const next = PALETTE.normalizeCustomTheme({
    id: cur.id,
    name: $('customThemeName').value,
    seed: $('customThemeSeed').value,
    surface: $('customThemeSurfaceAuto').checked ? null : $('customThemeSurface').value,
    text: $('customThemeTextAuto').checked ? null : $('customThemeText').value,
    neutral: $('customThemeNeutral').checked,
  });
  const list = paletteState.customThemes.map((t) => (t.id === cur.id ? next : t));
  // 本地先行：预览立刻跟手，落库合并到下一拍（颜色拾取器拖动时事件很密）。
  paletteState.customThemes = list;
  renderCustomThemePreview(next);
  if (customThemeWriteTimer) clearTimeout(customThemeWriteTimer);
  customThemeWriteTimer = setTimeout(() => {
    customThemeWriteTimer = null;
    chrome.storage.local.set({ extensionCustomThemes: list });
  }, 120);
}

function renderCustomThemePreview(entry) {
  const wrap = $('customThemePreview');
  if (!wrap || !PALETTE) return;
  for (const box of wrap.querySelectorAll('.theme-preview')) {
    const tokens = PALETTE.derive(entry, box.dataset.scheme, { pureBlack: !!(THEME && THEME.pureBlack) });
    for (const k in tokens) box.style.setProperty(k, tokens[k]);
  }
}

function renderCustomThemeEditor() {
  const editor = $('customThemeEditor');
  if (!editor) return;
  const cur = currentCustomTheme();
  if (!cur) { editor.hidden = true; return; }
  editor.hidden = false;
  const focused = document.activeElement;
  const setIfIdle = (el, value) => { if (el && el !== focused) el.value = value; };
  setIfIdle($('customThemeName'), cur.name);
  setIfIdle($('customThemeSeed'), cur.seed);
  const surfaceAuto = !cur.surface;
  $('customThemeSurfaceAuto').checked = surfaceAuto;
  $('customThemeSurface').disabled = surfaceAuto;
  setIfIdle($('customThemeSurface'), cur.surface || PALETTE.derive(cur, THEME ? THEME.resolve() : 'light')['--fushi-bg']);
  const textAuto = !cur.text;
  $('customThemeTextAuto').checked = textAuto;
  $('customThemeText').disabled = textAuto;
  setIfIdle($('customThemeText'), cur.text || PALETTE.derive(cur, THEME ? THEME.resolve() : 'light')['--fushi-text']);
  $('customThemeNeutral').checked = cur.neutral === true;
  renderCustomThemePreview(cur);
}

function bindCustomThemeEditor() {
  if (!$('customThemeEditor')) return;
  on('customThemeName', 'input', writeCustomThemeFromEditor);
  on('customThemeSeed', 'input', writeCustomThemeFromEditor);
  on('customThemeSurface', 'input', writeCustomThemeFromEditor);
  on('customThemeText', 'input', writeCustomThemeFromEditor);
  on('customThemeNeutral', 'change', writeCustomThemeFromEditor);
  on('customThemeSurfaceAuto', 'change', () => {
    $('customThemeSurface').disabled = $('customThemeSurfaceAuto').checked;
    writeCustomThemeFromEditor();
  });
  on('customThemeTextAuto', 'change', () => {
    $('customThemeText').disabled = $('customThemeTextAuto').checked;
    writeCustomThemeFromEditor();
  });
  on('customThemeDuplicate', 'click', createCustomTheme);
  on('customThemeDelete', 'click', deleteCustomTheme);
}

async function loadPalette() {
  if (!PALETTE) return;
  const saved = await chrome.storage.local.get(['extensionPalette', 'extensionCustomThemes', 'appThemeMirror']);
  paletteState = {
    palette: PALETTE.normalizePaletteId(saved.extensionPalette),
    customThemes: PALETTE.normalizeCustomThemes(saved.extensionCustomThemes),
    appMirror: saved.appThemeMirror && typeof saved.appThemeMirror === 'object' ? saved.appThemeMirror : null,
  };
  bindCustomThemeEditor();
  renderPaletteGrid();
  // 明暗切换后色块要按新明暗重画（theme.js 已在 storage 变化后 notify）。
  if (THEME && typeof THEME.onChange === 'function') THEME.onChange(() => renderPaletteGrid());
}

chrome.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local' || !PALETTE) return;
  let dirty = false;
  if (changes.extensionPalette) { paletteState.palette = PALETTE.normalizePaletteId(changes.extensionPalette.newValue); dirty = true; }
  if (changes.extensionCustomThemes) { paletteState.customThemes = PALETTE.normalizeCustomThemes(changes.extensionCustomThemes.newValue); dirty = true; }
  if (changes.appThemeMirror) { paletteState.appMirror = changes.appThemeMirror.newValue || null; dirty = true; }
  if (dirty) renderPaletteGrid();
});

// ── 字幕外观（subtitle-style.js：字体 / 大小 / 字重 / 间距 / 行高 / 对齐 / 颜色 / 阴影 / 描边 / 底板）──
// 设置整体存 chrome.storage.local.subtitleStyle；控件 id → 字段名。预览与视频上的覆盖层走同一份
// toCssVars（预览节点的默认值在 options.css 里与 content-css-overlay.css 同一组 --fushi-sub-*）。
const SUB = self.fushiSubtitleStyle || null;
const subtitleStyleFields = Object.freeze({
  subtitleStyleFontFamily: { field: 'fontFamily', kind: 'font' },
  subtitleStyleFontScale: { field: 'fontScale', kind: 'range' },
  subtitleStyleFontWeight: { field: 'fontWeight', kind: 'select' },
  subtitleStyleLetterSpacing: { field: 'letterSpacing', kind: 'range' },
  subtitleStyleLineHeight: { field: 'lineHeight', kind: 'range' },
  subtitleStyleTextAlign: { field: 'textAlign', kind: 'select' },
  subtitleStyleTextColor: { field: 'textColor', kind: 'color' },
  subtitleStyleShadow: { field: 'shadow', kind: 'select' },
  subtitleStyleOutlineWidth: { field: 'outlineWidth', kind: 'range' },
  subtitleStyleOutlineColor: { field: 'outlineColor', kind: 'color' },
  subtitleStyleBackgroundColor: { field: 'backgroundColor', kind: 'color' },
  subtitleStyleBackgroundOpacity: { field: 'backgroundOpacity', kind: 'range' },
  subtitleStyleBorderRadius: { field: 'borderRadius', kind: 'range' },
  subtitleStylePadding: { field: 'padding', kind: 'range' },
  subtitleStyleBoxWidth: { field: 'boxWidth', kind: 'range' },
  subtitleStyleBoxHeight: { field: 'boxHeight', kind: 'range' },
  subtitleStyleBoxAutoFit: { field: 'boxAutoFit', kind: 'check' },
});
// 颜色控件的「跟随主题」态：<input type=color> 没有空值，这里用 data-auto 记住并显示主题默认色。
const subtitleColorDefaults = SUB ? {
  subtitleStyleTextColor: SUB.DEFAULT_TEXT_COLOR,
  subtitleStyleBackgroundColor: SUB.DEFAULT_BACKGROUND_COLOR,
  // 描边色的「默认」不是主题色而是纯黑（app 同值），按钮文案因此是「默认」而非「跟随主题」。
  subtitleStyleOutlineColor: SUB.DEFAULT_OUTLINE_COLOR,
} : {};
let subtitleStyleCurrent = SUB ? SUB.normalize(null) : null;

// M3E 滑杆的活动段：--fill = 当前值在 [min, max] 里的百分比（material.css 用它画轨道渐变）。
function paintRangeFill(el) {
  if (!el || !el.style || typeof el.style.setProperty !== 'function') return;
  const min = Number(el.min || 0);
  const max = Number(el.max || 100);
  const pct = max > min ? Math.min(100, Math.max(0, ((Number(el.value) - min) / (max - min)) * 100)) : 0;
  el.style.setProperty('--fill', pct.toFixed(2) + '%');
}

function formatRangeOutput(id, value) {
  paintRangeFill($(id));
  const out = document.querySelector('output[for="' + id + '"]');
  if (!out) return;
  const unit = out.dataset.unit || '';
  // data-zero：0 有专门含义（底板宽 / 高的「随内容」），显示文案而不是「0%」。
  if (out.dataset.zero && Number(value) === 0) out.textContent = tr(out.dataset.zero);
  else if (unit === 'em') out.textContent = (Number(value) / 100).toFixed(2) + ' em';
  else out.textContent = String(value) + unit;
}

// 底板宽 / 高落到预览节点：预览舞台的盒充当「视频盒」（覆盖层按 video 盒同一算法 applyBox）。
// 舞台宽随窗口变，所以窗口 resize 也要重算一次。
function applySubtitlePreviewBox() {
  if (!SUB) return;
  const preview = $('subtitleStylePreviewCue');
  const stage = $('subtitleStylePreview');
  if (!preview || !stage) return;
  const frame = typeof stage.getBoundingClientRect === 'function' ? stage.getBoundingClientRect() : null;
  SUB.applyBox(preview, subtitleStyleCurrent, frame);
  // 自适应缩放也进预览：预览与网页覆盖层共用 fitTextInto，所见即所得（否则用户在这里调好
  // 的底板大小，到了视频上字号又是另一回事）。
  if (typeof SUB.fitTextInto === 'function') {
    SUB.fitTextInto(preview, preview.firstElementChild || preview, subtitleStyleCurrent, frame);
  }
}

function fillSubtitleStyleInputs(style) {
  if (!SUB) return;
  const s = SUB.normalize(style);
  subtitleStyleCurrent = s;
  const focused = document.activeElement;
  for (const [id, spec] of Object.entries(subtitleStyleFields)) {
    const el = $(id);
    if (!el) continue;
    const v = s[spec.field];
    if (spec.kind === 'color') {
      const auto = !v;
      el.dataset.auto = auto ? '1' : '0';
      if (el !== focused) el.value = auto ? subtitleColorDefaults[id] : v;
      const reset = $(id + 'Reset');
      if (reset) reset.disabled = auto;
      continue;
    }
    // 字体下拉的选项集随字体库变化，回显交给 fillFontFamilySelect（当前值不在任何组里会挂到「自定义」组）。
    if (spec.kind === 'font') { fillFontFamilySelect(); continue; }
    if (spec.kind === 'check') { el.checked = !!v; continue; }
    if (el !== focused) el.value = String(v);
    if (spec.kind === 'range') formatRangeOutput(id, v);
  }
  const preview = $('subtitleStylePreviewCue');
  if (preview) {
    SUB.applyTo(preview, s);
    applySubtitlePreviewBox();
    // 底板开关同步进预览（与覆盖层 data-bare 同义）。
    const bg = $('subtitleOverlayBackground');
    if (bg) { if (bg.checked) preview.removeAttribute('data-bare'); else preview.setAttribute('data-bare', ''); }
  }
}

function readSubtitleStyleInputs() {
  const out = Object.assign({}, subtitleStyleCurrent || {});
  for (const [id, spec] of Object.entries(subtitleStyleFields)) {
    const el = $(id);
    if (!el) continue;
    if (spec.kind === 'color') { out[spec.field] = el.dataset.auto === '1' ? '' : el.value; continue; }
    if (spec.kind === 'check') { out[spec.field] = !!el.checked; continue; }
    out[spec.field] = el.value;
  }
  return SUB.normalize(out);
}

let subtitleStyleWriteTimer = null;
function writeSubtitleStyle(immediate) {
  if (!SUB) return;
  const s = readSubtitleStyleInputs();
  fillSubtitleStyleInputs(s);
  if (subtitleStyleWriteTimer) clearTimeout(subtitleStyleWriteTimer);
  const commit = () => {
    subtitleStyleWriteTimer = null;
    if (SUB.isDefault(s)) chrome.storage.local.remove('subtitleStyle');
    else chrome.storage.local.set({ subtitleStyle: s });
  };
  if (immediate) commit(); else subtitleStyleWriteTimer = setTimeout(commit, 120);
}

// ── 字体下拉 + Fushi 字体库（用户 2026-09-20：「不要手填而是下拉框并且可以下载字体」）──
// 下拉三组：本机字体栈（FONT_SUGGESTIONS）/ Fushi 字体库（app /api/extension/fonts 的目录字体，
// 值 = `"family"`，网页覆盖层经 @font-face 挂进去）/ 自定义（只为回显旧版手填过的值，用户换了就消失）。
// 字体库列表 = app 的推荐字体表，未安装的一键下载（app 自己跑多源回退下载并入目录，与 app 内视频字幕共用）。
const fontLibrary = { fonts: [], recommended: [], online: false, fetchedAt: 0, pending: new Set() };

function fillFontFamilySelect() {
  const sel = $('subtitleStyleFontFamily');
  if (!sel || !SUB) return;
  const current = subtitleStyleCurrent ? subtitleStyleCurrent.fontFamily : '';
  const sys = $('subtitleFontSystemGroup');
  const fushi = $('subtitleFontFushiGroup');
  const custom = $('subtitleFontCustomGroup');
  if (!sys || !fushi || !custom) return;
  sys.label = tr('opt_subtitleStyleFontFamily_group_system');
  fushi.label = tr('opt_subtitleStyleFontFamily_group_fushi');
  custom.label = tr('opt_subtitleStyleFontFamily_group_custom');
  sys.textContent = ''; fushi.textContent = ''; custom.textContent = '';
  let matched = current === '';
  for (const stack of SUB.FONT_SUGGESTIONS) {
    const o = document.createElement('option');
    o.value = stack;
    o.textContent = SUB.fontStackLabel(stack);
    if (stack === current) { o.selected = true; matched = true; }
    sys.appendChild(o);
  }
  for (const f of fontLibrary.fonts) {
    const value = SUB.fontFamilyValueOf(f.family);
    if (!value) continue;
    const o = document.createElement('option');
    o.value = value;
    o.textContent = f.name || f.family;
    if (SUB.matchesFushiFont(current, f.family)) { o.selected = true; matched = true; }
    fushi.appendChild(o);
  }
  fushi.hidden = fushi.childElementCount === 0;
  if (!matched) {
    const o = document.createElement('option');
    o.value = current;
    o.textContent = current;
    o.selected = true;
    custom.appendChild(o);
  }
  custom.hidden = custom.childElementCount === 0;
  if (matched && current === '') sel.value = '';
}

function renderFontLibrary() {
  const list = $('subtitleFontLibraryList');
  const note = $('subtitleFontLibraryNote');
  if (!list || !note) return;
  note.hidden = fontLibrary.online;
  list.textContent = '';
  if (!fontLibrary.online) return;
  for (const rec of fontLibrary.recommended) {
    const li = document.createElement('li');
    li.className = 'font-library-item';
    const copy = document.createElement('span');
    copy.className = 'font-library-copy';
    const name = document.createElement('strong');
    name.textContent = rec.name + (rec.nameJa && rec.nameJa !== rec.name ? ' · ' + rec.nameJa : '');
    const meta = document.createElement('small');
    meta.textContent = [rec.description, rec.license].filter(Boolean).join(' · ');
    copy.appendChild(name); copy.appendChild(meta);
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'text-button';
    const pending = fontLibrary.pending.has(rec.name);
    btn.disabled = rec.installed || pending;
    btn.textContent = tr(rec.installed ? 'opt_subtitleFontLibrary_installed'
      : pending ? 'opt_subtitleFontLibrary_downloading' : 'opt_subtitleFontLibrary_download');
    if (!rec.installed && !pending) btn.addEventListener('click', () => downloadLibraryFont(rec.name));
    li.appendChild(copy); li.appendChild(btn);
    list.appendChild(li);
  }
}

async function refreshFontLibrary(force) {
  if (!SUB || !$('subtitleStyleFontFamily')) return;
  if (!force && Date.now() - fontLibrary.fetchedAt < 10000) return;
  fontLibrary.fetchedAt = Date.now();
  const resp = await runtimeMessage({ type: 'subtitleFonts' });
  fontLibrary.online = !!(resp && resp.ok);
  fontLibrary.fonts = fontLibrary.online && Array.isArray(resp.fonts) ? resp.fonts : [];
  fontLibrary.recommended = fontLibrary.online && Array.isArray(resp.recommended) ? resp.recommended : [];
  // 预览块要真画出库字体：与网页覆盖层同一份 @font-face（subtitle-panel.js 注入的那份）。
  const css = SUB.fontFaceCss(fontLibrary.fonts);
  let faces = $('subtitleFontFaces');
  if (!faces) {
    faces = document.createElement('style');
    faces.id = 'subtitleFontFaces';
    document.head.appendChild(faces);
  }
  if (faces.textContent !== css) faces.textContent = css;
  fillFontFamilySelect();
  renderFontLibrary();
}

async function downloadLibraryFont(name) {
  if (fontLibrary.pending.has(name)) return;
  fontLibrary.pending.add(name);
  renderFontLibrary();
  const resp = await runtimeMessage({ type: 'subtitleFontDownload', name });
  fontLibrary.pending.delete(name);
  if (!resp || !resp.ok) {
    toast(tr('opt_toast_font_download_failed', { name, error: (resp && resp.error) || 'offline' }));
    renderFontLibrary();
    return;
  }
  await refreshFontLibrary(true);
  // 下载完就选中它（用户点下载的意图就是用它）：用 app 回的条目 family，没有就按同名找目录。
  const added = Array.isArray(resp.fonts) && resp.fonts.length ? resp.fonts[0]
    : fontLibrary.fonts.find((f) => f.name === name);
  const value = added ? SUB.fontFamilyValueOf(added.family) : '';
  const sel = $('subtitleStyleFontFamily');
  if (value && sel) {
    fillFontFamilySelect();
    sel.value = value;
    writeSubtitleStyle(true);
  }
  toast(tr('opt_toast_font_downloaded', { name }));
}

async function loadSubtitleStyle() {
  if (!SUB || !$('subtitleStylePreviewCue')) return;
  const saved = await chrome.storage.local.get(['subtitleStyle']);
  fillSubtitleStyleInputs(saved.subtitleStyle);
  refreshFontLibrary(true);
  // 展开下拉前刷一次清单（app 可能刚启动 / 刚在 app 里加了字体）；10s 内不重复拉。
  on('subtitleStyleFontFamily', 'focus', () => { refreshFontLibrary(false); });
  // 换语言：optgroup 标签与列表按钮文案是 JS 写的，不经 data-i18n，自己重绘。
  if (self.fushiI18n && typeof self.fushiI18n.onChange === 'function') {
    self.fushiI18n.onChange(() => { fillSubtitleStyleInputs(subtitleStyleCurrent); renderFontLibrary(); });
  }
  for (const [id, spec] of Object.entries(subtitleStyleFields)) {
    const el = $(id);
    if (!el) continue;
    if (spec.kind === 'color') {
      el.addEventListener('input', () => { el.dataset.auto = '0'; writeSubtitleStyle(false); });
      el.addEventListener('change', () => { el.dataset.auto = '0'; writeSubtitleStyle(true); });
      on(id + 'Reset', 'click', () => { el.dataset.auto = '1'; writeSubtitleStyle(true); });
      continue;
    }
    el.addEventListener('input', () => {
      if (spec.kind === 'range') paintRangeFill(el);
      writeSubtitleStyle(false);
    });
    el.addEventListener('change', () => {
      writeSubtitleStyle(true);
      // 松手后把滑杆对齐到夹过的值：拖动中 fill 不碰有焦点的控件，底板宽 / 高有「非 0 下限」
      // （5% → 20%），不对齐的话滑杆停在 5、文案却是 20%。
      if (spec.kind === 'range' && subtitleStyleCurrent) el.value = String(subtitleStyleCurrent[spec.field]);
      toast(tr('opt_toast_updated', { name: el.closest('.setting-row').querySelector('strong').textContent }));
    });
  }
  on('subtitleOverlayBackground', 'change', () => fillSubtitleStyleInputs(subtitleStyleCurrent));
  window.addEventListener('resize', applySubtitlePreviewBox);
  on('resetSubtitleStyle', 'click', async () => {
    await chrome.storage.local.remove('subtitleStyle');
    fillSubtitleStyleInputs(null);
    toast(tr('opt_toast_subtitle_style_reset'));
  });
}

chrome.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local' || !SUB) return;
  if (changes.subtitleStyle) fillSubtitleStyleInputs(changes.subtitleStyle.newValue);
  if (changes.subtitleOverlayBackground) fillSubtitleStyleInputs(subtitleStyleCurrent);
});

loadPalette();
loadSubtitleStyle();
void loadSubtitleMask();

// ── 节导航：左侧（窄屏为顶部横条）链接随滚动高亮当前节（aria-current="true"）。
// 只是锚点 + 视觉提示，键盘 Tab 到链接回车即跳；没有 IntersectionObserver 的环境（vm 测试）跳过。
function bindSectionNav() {
  if (typeof IntersectionObserver !== 'function' || typeof document.querySelectorAll !== 'function') return;
  const links = Array.from(document.querySelectorAll('#sectionNav .section-link'));
  if (!links.length) return;
  const byId = new Map(links.map((a) => [a.getAttribute('href').slice(1), a]));
  const visible = new Map();
  const mark = (id) => {
    for (const [key, a] of byId) {
      if (key === id) a.setAttribute('aria-current', 'true');
      else a.removeAttribute('aria-current');
    }
    // 窄屏横条：把当前项滚进横条可视区（只滚横条自身，不动页面滚动）。
    const active = byId.get(id);
    const bar = active && active.parentElement;
    if (bar && bar.scrollWidth > bar.clientWidth) {
      bar.scrollLeft = active.offsetLeft - (bar.clientWidth - active.offsetWidth) / 2;
    }
  };
  const io = new IntersectionObserver((entries) => {
    for (const e of entries) visible.set(e.target.id, e.isIntersecting ? e.intersectionRatio : 0);
    for (const id of byId.keys()) {
      if ((visible.get(id) || 0) > 0) { mark(id); return; }
    }
  }, { rootMargin: '-15% 0px -60% 0px', threshold: [0, 0.01] });
  for (const id of byId.keys()) {
    const sec = document.getElementById(id);
    if (sec) io.observe(sec);
  }
  mark(links[0].getAttribute('href').slice(1));
}
bindSectionNav();

// ── 外观风格（extensionStyle：M3E 缺省 / 液态玻璃；theme.js 读同一把键写根 data-style）──
// 两张单选卡（原生 radio，键盘方向键切换）；与配色正交，切换只换形状 / 材质 / 动效。
function bindStyleChoice() {
  if (typeof document.querySelectorAll !== 'function') return;
  const radios = Array.from(document.querySelectorAll('input[name="extensionStyle"]'));
  if (!radios.length) return;
  const sync = (v) => {
    const value = v === 'glass' ? 'glass' : 'm3e';
    for (const r of radios) r.checked = r.value === value;
  };
  chrome.storage.local.get(['extensionStyle']).then((s) => sync(s && s.extensionStyle), () => sync(null));
  for (const r of radios) {
    r.addEventListener('change', async () => {
      if (!r.checked) return;
      await chrome.storage.local.set({ extensionStyle: r.value });
      const card = r.closest('.style-card');
      const name = card && card.querySelector('strong');
      toast(tr('opt_toast_updated', { name: name ? name.textContent : r.value }));
    });
  }
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area === 'local' && changes.extensionStyle) sync(changes.extensionStyle.newValue);
  });
}
bindStyleChoice();

// ── 「更多选项」折叠：记住每个折叠的展开状态（只是本机浏览器里的阅读便利，读写失败按收起）──
function bindMoreToggles() {
  if (typeof document.querySelectorAll !== 'function') return;
  for (const d of document.querySelectorAll('details.more[id]')) {
    const key = 'fushiOptMore:' + d.id;
    try { if (localStorage.getItem(key) === '1') d.open = true; } catch (_) { /* 存储不可用：保持收起 */ }
    d.addEventListener('toggle', () => {
      try { localStorage.setItem(key, d.open ? '1' : '0'); } catch (_) { /* 忽略 */ }
    });
  }
}
bindMoreToggles();
