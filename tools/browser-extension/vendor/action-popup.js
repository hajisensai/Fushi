// TODO-1184：browser-action popup（图标菜单）。展示制卡队列、逐项删除、开始生成/录制。
// 设了 default_popup 后 chrome.action.onClicked 永不触发，「开始生成/录制」这个原本靠点图标
// （activeTab 手势）驱动的入口迁到这里的按钮：按钮点击是用户手势 → chrome.tabs.query 拿当前 tab
// → 发消息给 background 跑原 fushiIconClick（Netflix 就地录 / YouTube 队列生成）。
// 本文件在扩展页上下文运行（有 chrome API），不注入宿主页，故不复用 content.js 的内存镜像，
// 直接读写 chrome.storage.local 的 fushiQueue（跨 content/popup/background 的单一真相源）。

// 界面文案统一走 i18n.js（fushiT）；node 测试没装 i18n 时退回键名（纯函数的断言以键名为准）。
function fushiApT(key, params) {
  const g = typeof self !== 'undefined' ? self : (typeof window !== 'undefined' ? window : globalThis);
  return (g && typeof g.fushiT === 'function') ? g.fushiT(key, params) : key;
}

// 队列状态判据的唯一真源是 ../mine-outcome.js（content / background / popup 共用）：扩展页由
// action-popup.html 先装入它（挂在 self 上），node 测试直接 require。
const fushiApQueueState = (typeof module !== 'undefined' && module.exports && typeof require === 'function')
  ? require('../mine-outcome.js')
  : (typeof self !== 'undefined' ? self : globalThis);

// EMI05fe8RJ：待生成 / 失败分组拆开。失败项（永久失败或反复失败）不参与生成、不计入待生成数，
// 单独列在「失败」分组里给出原因，可手动重试或删除。
function fushiSplitQueue(queue) {
  const list = Array.isArray(queue) ? queue : [];
  const pending = [];
  const failed = [];
  for (const q of list) {
    if (!q) continue;
    if (fushiApQueueState.fushiQueueItemPending(q)) pending.push(q);
    else failed.push(q);
  }
  return { pending, failed };
}

// 纯函数：从队列里剔除指定 id（读-改-写的核心）。抽出来供 node 测试，无 chrome 依赖。
function fushiFilterQueue(queue, removeId) {
  const list = Array.isArray(queue) ? queue : [];
  return list.filter((q) => q && q.id !== removeId);
}

// 队列项主标签：优先「词」(制卡的主体)，无词才回落到句子。
// TODO-1270：原实现优先句子——同一字幕行里查多个词各点「制卡」会入队多条，去重键是「词+句」
// 所以它们是不同卡片，但标签只显示句子 → 队列里多行「句子一模一样」无法区分。改为主标签显词、
// 句子降为下方暗色上下文行(fushiQueueItemContext)，让同句不同词的卡片一眼可辨。
function fushiQueueItemLabel(q) {
  const word = (q && q.fields && (q.fields.expression || q.fields.word || q.fields.term)) || '';
  const raw = String(word).trim() || String((q && q.sentence) || '').trim();
  if (raw) return raw.length > 40 ? raw.slice(0, 40) + '…' : raw;
  return fushiApT('ap_queue_item_empty');
}

// 队列项的上下文句子（主标签下方暗色次要行）。仅当主标签是「词」时才返回句子；无词时主标签已是
// 句子本身，返回 '' 避免重复回显。
function fushiQueueItemContext(q) {
  const word = (q && q.fields && (q.fields.expression || q.fields.word || q.fields.term)) || '';
  if (!String(word).trim()) return '';
  const sent = String((q && q.sentence) || '').trim();
  if (!sent) return '';
  return sent.length > 60 ? sent.slice(0, 60) + '…' : sent;
}

// 开关的缺省值只在 settings-manifest.js（与设置页同一份；页面先于本文件装入，Node 测试经
// require 取），本文件读开关一律经它的 toggle，不写字面回落（架构重构 M3）。
const FUSHI_AP_SETTINGS_MANIFEST = globalThis.FUSHI_SETTINGS_MANIFEST ||
  (typeof require === 'function' ? require('../settings-manifest.js') : null);

// 兼容既有 netflixSubtitlePanel 设置的严格读值函数。原生侧边栏入口会把它设为 true；
// options.js 与字幕控制器继续用同一判据，避免历史字符串值误启用网页内能力。
function fushiReadPanelEnabled(stored) {
  return FUSHI_AP_SETTINGS_MANIFEST.toggle(stored, 'netflixSubtitlePanel');
}

// TODO-1881：队列项能跳回的视频页 URL（Netflix 生成必须在 netflix.com 页面、YouTube 生成要有
// content script——用户在队列里看到卡片却回不去对应页面是流程断点）。无可跳站点返回 ''。
function fushiQueueItemUrl(q) {
  if (q && q.site === 'netflix' && q.netflixId) {
    return 'https://www.netflix.com/watch/' + encodeURIComponent(String(q.netflixId));
  }
  if (q && q.site === 'youtube' && q.youtubeId) {
    return 'https://www.youtube.com/watch?v=' + encodeURIComponent(String(q.youtubeId));
  }
  return '';
}

// TODO-1881：从 tab URL 推断站点。与 content.js fushiSite() 同判据（hostname 后缀），只是输入
// 从 location 换成 URL 字符串（popup 上下文没有宿主页 location）。
function fushiTabSite(url) {
  try {
    const h = new URL(String(url || '')).hostname;
    if (h === 'netflix.com' || h.endsWith('.netflix.com')) return 'netflix';
    if (h === 'youtu.be' || h === 'youtube.com' || h.endsWith('.youtube.com')) return 'youtube';
  } catch (_) { /* 无效 URL（chrome:// 空页等）按 other 处理 */ }
  return 'other';
}

// TODO-1881：「开始生成/录制」按钮状态机（纯函数，供 node 测试）。
// 旧实现是隐形三态：同一个按钮承担「取消卡住的生成 / 开始生成 / 静默无操作」，队列空或站点不对时
// 点击毫无反馈直接关 popup。改为显式状态：
// - cancel：fushiNfBatch.active（生成中/卡住残留）→ 可点，取消并清理（逃生口保留，队列空也可点）。
// - generate：当前 tab 站点与队列中可生成项匹配 → 可点，标签带数量；跨站点剩余量进 hint。
// - empty / unsupported / wrongSite：不可点 + hint 说明原因与下一步（wrongSite 引导点队列条目跳转）。
// YouTube 项不挑页面（用户 2026-10-04「点进去放一会儿视频才能制卡，能不能全自动」）：生成是
// service worker 逐条调 /api/mine、服务端自己解析流，与当前 tab 无关 → 只要不是在 Netflix 页上
// 录 Netflix，任何 tab 都能直接生成。ytBatch = background 回报的 {done,total}（进行中）或 null。
// target 告诉 popup 点击后走哪条：'netflix' 需关 popup 让播放页就地录；'youtube' 留着看进度。
// canRecordTab=false（安卓浏览器没有 tabCapture）：Netflix 项在这里做不了，照实说，不给录制按钮。
function fushiGenButtonState(queue, batchActive, tabSite, ytBatch, canRecordTab = true) {
  const t = fushiApT;
  if (batchActive) {
    return { mode: 'cancel', label: t('ap_gen_cancel'), enabled: true, hint: t('ap_gen_cancel_hint') };
  }
  if (ytBatch && ytBatch.total > 0) {
    return {
      mode: 'running', label: t('gen_progress', { done: ytBatch.done || 0, total: ytBatch.total }),
      enabled: false, hint: '',
    };
  }
  // 当前 tab 还没查到（null）：不知道是不是 Netflix 播放页，点了可能走错分支 → 先禁用。
  if (tabSite == null) return { mode: 'pending', label: t('ap_gen_start'), enabled: false, hint: '' };
  // 失败分组里的项不参与生成（EMI05fe8RJ）：按钮状态只看待生成项。
  const list = fushiSplitQueue(queue).pending;
  const nf = list.filter((q) => q && q.site === 'netflix' && q.netflixId).length;
  const yt = list.filter((q) => q && q.site === 'youtube' && q.youtubeId).length;
  if (!list.length) {
    return { mode: 'empty', label: t('ap_gen_start'), enabled: false, hint: '' };
  }
  if (!nf && !yt) {
    return {
      mode: 'unsupported', label: t('ap_gen_start'), enabled: false,
      hint: t('ap_gen_unsupported_hint'),
    };
  }
  if (nf && !yt && !canRecordTab) {
    return { mode: 'unsupported', label: t('ap_gen_start'), enabled: false, hint: t('ap_gen_no_recording_hint') };
  }
  if (tabSite === 'netflix' && nf && canRecordTab) {
    return {
      mode: 'generate', target: 'netflix', label: t('ap_gen_start_record_n', { n: nf }), enabled: true,
      hint: yt ? t('ap_gen_other_youtube_hint', { n: yt }) : '',
    };
  }
  if (yt) {
    return {
      mode: 'generate', target: 'youtube', label: t('ap_gen_start_n', { n: yt }), enabled: true,
      hint: !nf ? '' : canRecordTab ? t('ap_gen_other_netflix_hint', { n: nf }) : t('ap_gen_no_recording_hint'),
    };
  }
  // 只剩 Netflix 项且不在 Netflix 页：录屏必须在播放页上，引导点队列条目跳过去。
  return {
    mode: 'wrongSite', label: t('ap_gen_start'), enabled: false,
    hint: t('ap_gen_wrong_site_hint', { pending: t('ap_gen_site_count', { site: 'Netflix', n: nf }) }),
  };
}

// BUG-1079：自更新失效提示文案（纯函数供 node 测试）。stale = background 写入
// chrome.storage.local.fushiUpdateStale 的 {remote, local}（remote=app 内置最新指纹，
// local=浏览器中实际加载副本的指纹，reason='wrong-dir' 表示加载的不是 Fushi 维护的目录，
// 重新加载没用、要重新选目录；'packed' 表示从 .crx 安装，要重新安装 .crx）。无 stale（或缺 remote）返回 null（隐藏提示行）。
function fushiUpdateNotice(stale) {
  if (!stale || !stale.remote) return null;
  const short = (s) => String(s || '').slice(0, 8);
  if (stale.reason === 'packed') {
    return { title: fushiApT('upd_packed_stale_title'), detail: fushiApT('upd_packed_stale_detail') };
  }
  const wrongDir = stale.reason === 'wrong-dir';
  return {
    title: fushiApT(wrongDir ? 'upd_wrong_dir_title' : 'ap_update_stale_title'),
    detail: fushiApT(wrongDir ? 'upd_wrong_dir_detail' : 'ap_update_stale_detail', {
      local: short(stale.local) || fushiApT('ap_update_unknown_build'), remote: short(stale.remote),
    }),
  };
}

// 「Fushi 字幕」开关的显示状态（纯函数，供 node 测试）。读 chrome.storage.local 的
// subtitleOverlayEnabled——subtitle-panel.js 自绘覆盖层的总开关（外挂轨 / 替代原生 / 全轨覆盖层
// 都经它出画），与 options 页「在视频上显示外挂字幕」同一个键。判据与
// subtitle-panel.js applySubtitlePreferences 同一判据（settings-manifest.js 的 toggle）：显式布尔优先，缺省取描述表。
// BUG-3145：「开」还必须字幕能力总门 netflixSubtitlePanel 已开（fushiReadPanelEnabled）——
// 总门关着时 subtitle-panel.js 整体 teardown，覆盖层一个字都不画；开关却显示「开」，用户导入
// 字幕后什么都看不到，只能把开关拨关再拨开（那一下 fushiOverlayToggleWrite 顺带写开总门）。
function fushiOverlayToggleState(stored) {
  const on = FUSHI_AP_SETTINGS_MANIFEST.toggle(stored, 'subtitleOverlayEnabled') &&
    fushiReadPanelEnabled(stored);
  return {
    on,
    state: fushiApT(on ? 'ap_toggle_on' : 'ap_toggle_off'),
    title: fushiApT(on ? 'ap_overlay_toggle_title_on' : 'ap_overlay_toggle_title_off'),
  };
}

// 点击后要写入 storage 的键（纯函数）。关→开时顺带把字幕能力总门 netflixSubtitlePanel 打开：
// 覆盖层受它门控（subtitle-panel.js st.enabled=false 时 teardownAll），用户从没开过字幕侧边栏
// 就单开覆盖层等于什么都不发生。开→关只翻自己，不动总门（用户可能还在用侧边栏列表）。
function fushiOverlayToggleWrite(currentlyOn) {
  return currentlyOn
    ? { subtitleOverlayEnabled: false }
    : { subtitleOverlayEnabled: true, netflixSubtitlePanel: true };
}

// 工具栏菜单的其余快捷开关（只放最高频的几个；其余设置一律进设置页）：直接读写设置页同一把
// 存储键。
const FUSHI_AP_QUICK_KEYS = Object.freeze(['subtitleHidden', 'shiftHoverLookup']);

// 某个快捷开关当前是否开（纯函数）：只认显式布尔，缺省回落到设置页同一个默认值。
function fushiQuickToggleOn(key, stored) {
  return FUSHI_AP_SETTINGS_MANIFEST.toggle(stored, key);
}

// 词典字号步进（纯函数）：current = 存储里的覆盖（null/缺省 = 跟随 Fushi），delta = ±1。
// 从「跟随」起步时以 16px（app 词典字号缺省、zoom = 1 的那个基准）为起点；夹进 10–40。
// 返回要写的新字号（数字）。范围与 popup-size.js 的 FUSHI_POPUP_FONT_SIZE_MIN/MAX 同值
// （action-popup 页面也加载 popup-size.js，运行时取那边的常量，这里只是 node 测试的回落）。
function fushiFontSizeStep(current, delta) {
  const min = typeof FUSHI_POPUP_FONT_SIZE_MIN === 'number' ? FUSHI_POPUP_FONT_SIZE_MIN : 10;
  const max = typeof FUSHI_POPUP_FONT_SIZE_MAX === 'number' ? FUSHI_POPUP_FONT_SIZE_MAX : 40;
  const cur = typeof current === 'number' && isFinite(current) ? current : 16;
  return Math.min(max, Math.max(min, Math.round(cur + (Number(delta) || 0))));
}

// node 单测导出（浏览器里 module 未定义，直接跳过）。
if (typeof module !== 'undefined' && module.exports) {
  module.exports = {
    fushiFilterQueue, fushiSplitQueue, fushiQueueItemLabel, fushiQueueItemContext, fushiReadPanelEnabled,
    fushiQueueItemUrl, fushiTabSite, fushiGenButtonState, fushiUpdateNotice,
    fushiOverlayToggleState, fushiOverlayToggleWrite, fushiQuickToggleOn,
    FUSHI_AP_QUICK_KEYS, fushiFontSizeStep,
  };
}

if (typeof document !== 'undefined' && typeof chrome !== 'undefined' && chrome.storage) {
  // 浏览器能力（browser-capabilities.js）。安卓版 Edge 从 .crx 装上后，菜单里新开标签页 / 打开
  // 设置页不起作用（第三方实测），所以安卓上改成就地打开：设置页用菜单自己的窗口，视频页用当前标签页。
  const fushiApCaps = self.FUSHI_CAPABILITIES;
  const fushiApCanRecordTab = !fushiApCaps || fushiApCaps.detect(chrome).tabCapture;
  let fushiApAndroid = false;
  if (fushiApCaps) fushiApCaps.isAndroid(chrome).then((android) => { fushiApAndroid = android; });
  const listEl = document.getElementById('hp-list');
  const countEl = document.getElementById('hp-count');
  const genEl = document.getElementById('hp-gen');
  // 按钮里是「状态图标 + 文字」两块（图标随 data-mode 由 CSS 切换），文案只写进文字块，
  // 不整颗按钮 textContent 覆盖——否则 Material Symbols 图标会被一并抹掉。
  const genLabelEl = document.getElementById('hp-gen-label') || genEl;
  const genHintEl = document.getElementById('hp-gen-hint');

  // 点扩展图标就能看见连接状态；离线/密钥错/Yomitan 占端口均给可执行提示，齿轮进完整设置。
  const connEl = document.getElementById('hp-connection');
  const connTitleEl = document.getElementById('hp-connection-title');
  const connDetailEl = document.getElementById('hp-connection-detail');
  // BUG-1036：popup 生命周期很短，每次打开都要新探测；否则会把上次瞬时离线缓存继续显示成
  // “Fushi API 未开启”，直到用户进完整设置手动重检。
  // TODO-1881：探测抽成函数——连接状态行本身可点，点击即强制重检（原来重试只能进 options 页）。
  // 探测结果存成状态、文案每次现算：语言包取到后要按新语言重画（见文末 fushiI18n.onChange）。
  // 连接行三处文案（标题 / 说明 / title）只归这里写，HTML 上**不挂 data-i18n**：脚本在页面末尾、
  // 文档还在 loading，applyToDocument 要到 DOMContentLoaded 才执行并订阅语言切换，比这里晚——
  // 挂着 data-i18n 就会在探测回来之后把标题重写回「正在检测」（BUG-5906）。
  let connection = null; // null = 探测中
  function renderConnection() {
    if (!connection) {
      if (connEl) connEl.dataset.tone = 'loading';
      if (connTitleEl) connTitleEl.textContent = fushiApT('ap_connection_checking');
      if (connDetailEl) connDetailEl.textContent = fushiApT('ap_connection_detail');
      if (connEl) connEl.title = fushiApT('ap_connection_recheck_title');
      return;
    }
    const c = connection;
    const copy = self.FUSHI_CONNECTION.copy(c);
    if (connEl) connEl.dataset.tone = copy.tone;
    if (connTitleEl) connTitleEl.textContent = copy.title;
    if (connDetailEl) connDetailEl.textContent = copy.detail;
    if (connEl) connEl.title = copy.detail + fushiApT('ap_connection_recheck_suffix');
  }
  function refreshConnection() {
    connection = null;
    renderConnection();
    try {
      chrome.runtime.sendMessage({ type: 'connectionStatus', force: true }, (resp) => {
        try { if (chrome.runtime.lastError) return; } catch (_) { return; }
        connection = resp && resp.connection ? resp.connection : { state: 'offline', port: 19633 };
        renderConnection();
      });
    } catch (_) {}
  }
  refreshConnection();
  if (connEl) connEl.addEventListener('click', () => refreshConnection());

  // BUG-1079：自更新失效提示行。background 检测到「已 reload 过仍与 app 内置指纹不一致」
  // 时写 fushiUpdateStale；这里渲染「需到 chrome://extensions 手动重新加载」并随 storage
  // 变化实时显隐（恢复一致时 background 清除该键 → 提示消失）。
  const updateEl = document.getElementById('hp-update');
  const updateTitleEl = document.getElementById('hp-update-title');
  const updateDetailEl = document.getElementById('hp-update-detail');
  let updateStale = null;
  function renderUpdateNotice(stale) {
    updateStale = stale;
    if (!updateEl) return;
    const notice = fushiUpdateNotice(stale);
    updateEl.hidden = !notice;
    if (!notice) return;
    if (updateTitleEl) updateTitleEl.textContent = notice.title;
    if (updateDetailEl) updateDetailEl.textContent = notice.detail;
  }
  try {
    chrome.storage.local.get(['fushiUpdateStale'], (r) => {
      renderUpdateNotice(r && r.fushiUpdateStale);
    });
  } catch (_) {}
  try {
    chrome.storage.onChanged.addListener((changes, area) => {
      if (area === 'local' && changes.fushiUpdateStale) {
        renderUpdateNotice(changes.fushiUpdateStale.newValue);
      }
    });
  } catch (_) {}
  // 反馈 biLEesNqWb：「Fushi 配置」下拉。列表经 background `fushiProfiles`（同时按最新列表校正
  // 保存的选择：被删 → 回退跟随 Fushi，改名 → 更新名字，两者都写 fushiProfileNotice）；选中经
  // `fushiSelectProfile` 持久化。纯逻辑在 ../profile-selection.js（FUSHI_PROFILE）。
  const profileApi = (typeof window !== 'undefined' && window.FUSHI_PROFILE) || null;
  const profileSelectEl = document.getElementById('hp-profile-select');
  const profileStatusEl = document.getElementById('hp-profile-status');
  const profileNoticeEl = document.getElementById('hp-profile-notice');
  const profileNoticeTextEl = document.getElementById('hp-profile-notice-text');
  const profileNoticeCloseEl = document.getElementById('hp-profile-notice-close');
  let profileList = null;
  let profileSelection = null;
  function renderProfileSelect() {
    if (!profileApi || !profileSelectEl) return;
    const view = profileApi.fushiProfileOptions(profileList, profileSelection);
    profileSelectEl.textContent = '';
    for (const o of view.options) {
      const opt = document.createElement('option');
      opt.value = o.value;
      opt.textContent = o.label;
      profileSelectEl.appendChild(opt);
    }
    profileSelectEl.value = view.value;
  }
  let profileNotice = null;
  function renderProfileNotice(notice) {
    profileNotice = notice;
    if (!profileApi || !profileNoticeEl) return;
    const text = profileApi.fushiProfileNoticeText(notice);
    profileNoticeEl.hidden = !text;
    if (profileNoticeTextEl) profileNoticeTextEl.textContent = text;
  }
  let profilesLoaded = false;
  // 连上了，但这个 Fushi 没有配置列表端点（fushi_server、旧 app）：不能说成「未连接」。
  let profilesUnsupported = false;
  function renderProfileStatus() {
    if (!profileStatusEl || !profilesLoaded) return;
    profileStatusEl.hidden = !!profileList;
    profileStatusEl.textContent = profileList ? ''
      : fushiApT(profilesUnsupported ? 'ap_profile_unsupported' : 'ap_profile_unavailable');
  }
  function loadProfiles() {
    if (!profileApi || !profileSelectEl) return;
    try {
      chrome.runtime.sendMessage({ type: 'fushiProfiles' }, (resp) => {
        try { void chrome.runtime.lastError; } catch (_) {}
        profileSelection = profileApi.fushiNormalizeProfileSelection(resp && resp.selection);
        profileList = resp && resp.ok
          ? { profiles: resp.profiles || [], activeProfileId: resp.activeProfileId }
          : null;
        const states = self.FUSHI_CONNECTION.states;
        const state = resp && resp.connection && resp.connection.state;
        profilesUnsupported = (state === states.connected || state === states.legacy) &&
          self.FUSHI_CONNECTION.endpointMissing(resp);
        profilesLoaded = true;
        renderProfileStatus();
        renderProfileSelect();
      });
    } catch (_) {}
  }
  if (profileApi && profileSelectEl) {
    const selKey = profileApi.FUSHI_PROFILE_SELECTION_KEY;
    const noticeKey = profileApi.FUSHI_PROFILE_NOTICE_KEY;
    try {
      chrome.storage.local.get([selKey, noticeKey], (r) => {
        profileSelection = profileApi.fushiNormalizeProfileSelection(r && r[selKey]);
        renderProfileSelect();
        renderProfileNotice(r && r[noticeKey]);
        loadProfiles();
      });
    } catch (_) {}
    profileSelectEl.addEventListener('change', () => {
      const id = Number(profileSelectEl.value);
      const hit = profileList && profileList.profiles.find((p) => p.id === id);
      const profile = hit ? { id: hit.id, name: hit.name }
        : (profileSelection && profileSelection.id === id ? profileSelection : null);
      profileSelection = profile;
      try {
        chrome.runtime.sendMessage({ type: 'fushiSelectProfile', profile }, () => {
          try { void chrome.runtime.lastError; } catch (_) {}
        });
      } catch (_) {}
    });
    if (profileNoticeCloseEl) {
      profileNoticeCloseEl.addEventListener('click', () => {
        renderProfileNotice(null);
        try { chrome.storage.local.remove(noticeKey); } catch (_) {}
      });
    }
    try {
      chrome.storage.onChanged.addListener((changes, area) => {
        if (area !== 'local') return;
        if (changes[selKey]) {
          profileSelection = profileApi.fushiNormalizeProfileSelection(changes[selKey].newValue);
          renderProfileSelect();
        }
        if (changes[noticeKey]) renderProfileNotice(changes[noticeKey].newValue);
      });
    } catch (_) {}
  }

  // 「⚙ 扩展设置」按钮已从连接行内移到页脚独立成行（见 action-popup.html 的注释），
  // 不再嵌在可点的连接行里，故不需要 stopPropagation 去防误判成「重新检测」。
  const optionsEl = document.getElementById('hp-open-options');
  if (optionsEl) {
    optionsEl.addEventListener('click', () => {
      if (fushiApAndroid) { window.location.href = chrome.runtime.getURL('options.html'); return; }
      chrome.runtime.openOptionsPage();
    });
  }

  function readQueue() {
    return new Promise((resolve) => {
      try {
        chrome.storage.local.get(['fushiQueue'], (r) => {
          resolve(Array.isArray(r && r.fushiQueue) ? r.fushiQueue : []);
        });
      } catch (_) { resolve([]); }
    });
  }

  // 逐项删除：storage 读-改-写（不覆盖并发入队），与 content.js fushiRemoveQueued 一致的安全模型。
  async function removeItem(id) {
    const fresh = await readQueue();
    const remaining = fushiFilterQueue(fresh, id);
    try { await chrome.storage.local.set({ fushiQueue: remaining }); } catch (_) {}
    render(remaining);
  }

  // 失败分组的「重试」：清掉失败标记，回到待生成（下次点生成时重新制）。
  async function retryItem(id) {
    const next = fushiApQueueState.fushiQueueRetryFailed(await readQueue(), id);
    try { await chrome.storage.local.set({ fushiQueue: next }); } catch (_) {}
    render(next);
  }

  // TODO-1881：清空队列（原来 N 条要点 N 次 ×）。二次确认：首点变「确认清空？」，3 秒内再点才清。
  let clearConfirmTimer = null;
  async function clearQueue() {
    try { await chrome.storage.local.set({ fushiQueue: [] }); } catch (_) {}
    render([]);
  }

  // ── TODO-1881：生成按钮状态机接线 ──
  // popup 打开时 query 一次当前 tab（popup 绑定于当前窗口活动 tab，生命周期内不变）；
  // 队列/批量状态经 storage.onChanged 实时驱动重算。
  let genTab = null; // {id,url}；query 回来前按 other 站点渲染（按钮先禁用，回来后立即修正）
  // YouTube 批量进度：background 内存态是唯一真相源（SW 被杀 = 没有批量在跑），打开时问一次，
  // 之后跟 fushiYtBatchProgress 广播走。
  let ytBatch = null;
  let genTabKnown = false; // tabs.query 回来前 tabSite=null → 按钮禁用
  function updateGenButton(queue, batch) {
    if (!genEl) return;
    const state = fushiGenButtonState(
      queue, !!(batch && batch.active), genTabKnown ? fushiTabSite(genTab && genTab.url) : null, ytBatch,
      fushiApCanRecordTab);
    if (genLabelEl) genLabelEl.textContent = state.label;
    genEl.disabled = !state.enabled;
    genEl.dataset.mode = state.mode;
    genEl.dataset.target = state.target || '';
    if (genHintEl) {
      genHintEl.textContent = state.hint;
      genHintEl.hidden = !state.hint;
    }
  }
  function refreshGenButton(queue) {
    try {
      chrome.storage.local.get(['fushiNfBatch'], (r) => {
        updateGenButton(queue, r && r.fushiNfBatch);
      });
    } catch (_) { updateGenButton(queue, null); }
  }

  function render(queue) {
    const all = Array.isArray(queue) ? queue : [];
    const split = fushiSplitQueue(all);
    const list = split.pending;
    if (countEl) countEl.textContent = list.length ? String(list.length) : '';
    refreshGenButton(all);
    if (!listEl) return;
    listEl.textContent = '';
    if (!list.length && !split.failed.length) {
      const empty = document.createElement('div');
      empty.className = 'hp-empty';
      empty.textContent = fushiApT('ap_queue_empty');
      listEl.appendChild(empty);
      return;
    }
    // TODO-1222：给队列列表加一行标题头（与顶部应用标题区分：这里标注下方是「待生成的卡片」）。
    const heading = document.createElement('div');
    heading.className = 'hp-list-title';
    const headingText = document.createElement('span');
    headingText.textContent = fushiApT('ap_queue_heading', { n: list.length });
    heading.appendChild(headingText);
    // TODO-1881：清空按钮（二次确认）挂在标题行右侧。
    const clearBtn = document.createElement('button');
    clearBtn.className = 'hp-clear';
    clearBtn.type = 'button';
    clearBtn.textContent = fushiApT('ap_queue_clear');
    clearBtn.addEventListener('click', () => {
      if (clearBtn.dataset.confirm === '1') {
        if (clearConfirmTimer) { clearTimeout(clearConfirmTimer); clearConfirmTimer = null; }
        clearQueue();
        return;
      }
      clearBtn.dataset.confirm = '1';
      clearBtn.textContent = fushiApT('ap_queue_clear_confirm');
      if (clearConfirmTimer) clearTimeout(clearConfirmTimer);
      clearConfirmTimer = setTimeout(() => {
        clearBtn.dataset.confirm = '';
        clearBtn.textContent = fushiApT('ap_queue_clear');
      }, 3000);
    });
    heading.appendChild(clearBtn);
    listEl.appendChild(heading);
    for (const q of list) listEl.appendChild(buildRow(q, false));
    if (split.failed.length) {
      const failedHeading = document.createElement('div');
      failedHeading.className = 'hp-list-title hp-list-title-failed';
      const failedText = document.createElement('span');
      failedText.textContent = fushiApT('ap_queue_failed_heading', { n: split.failed.length });
      failedHeading.appendChild(failedText);
      listEl.appendChild(failedHeading);
      for (const q of split.failed) listEl.appendChild(buildRow(q, true));
    }
  }

  // 一行队列项。failed=true：失败分组——次要行显示失败原因（lastError），多一个「重试」按钮。
  function buildRow(q, failed) {
    const row = document.createElement('div');
    row.className = failed ? 'hp-row hp-row-failed' : 'hp-row';
    if (q && q.site && q.site !== 'other') {
      const site = document.createElement('span');
      site.className = 'hp-row-site';
      site.textContent = q.site === 'netflix' ? 'NF' : (q.site === 'youtube' ? 'YT' : q.site);
      row.appendChild(site);
    }
    // TODO-1270：主标签(词) + 下方暗色上下文句子；同一字幕行不同词的卡片靠「词」区分，不再一模一样。
    const main = document.createElement('div');
    main.className = 'hp-row-main';
    const text = document.createElement('span');
    text.className = 'hp-row-text';
    const label = fushiQueueItemLabel(q);
    text.textContent = label;
    main.appendChild(text);
    const context = failed ? String((q && q.lastError) || '') : fushiQueueItemContext(q);
    if (context) {
      const sub = document.createElement('span');
      sub.className = 'hp-row-sub';
      sub.textContent = context;
      main.appendChild(sub);
    }
    // TODO-1881：条目可点击跳回对应视频页（Netflix 生成必须在其页面；wrongSite hint 引导到这里）。
    const jumpUrl = fushiQueueItemUrl(q);
    if (jumpUrl) {
      main.dataset.url = jumpUrl;
      main.title = (context ? (label + ' — ' + context) : label) + '\n' + fushiApT('ap_queue_open_video_hint');
      main.addEventListener('click', () => {
        try {
          if (fushiApAndroid && genTab && Number.isInteger(genTab.id)) chrome.tabs.update(genTab.id, { url: jumpUrl });
          else chrome.tabs.create({ url: jumpUrl });
        } catch (_) {}
      });
    } else {
      main.title = context ? (label + ' — ' + context) : label;
    }
    row.appendChild(main);
    const id = q && q.id;
    if (failed) {
      const retry = document.createElement('button');
      retry.className = 'hp-del hp-retry';
      retry.type = 'button';
      const retryIcon = typeof self.fushiIcon === 'function' ? self.fushiIcon('refresh', { size: 18 }) : null;
      if (retryIcon) retry.appendChild(retryIcon);
      else retry.textContent = '\u21bb';
      retry.title = fushiApT('ap_queue_retry_title');
      retry.setAttribute('aria-label', retry.title);
      retry.addEventListener('click', () => { if (id) retryItem(id); });
      row.appendChild(retry);
    }
    const del = document.createElement('button');
    del.className = 'hp-del';
    del.type = 'button';
    // Material Symbols Rounded「close」（icons.js 在扩展页已装入）；node 测试壳里没有它，退回 ×。
    const delIcon = typeof self.fushiIcon === 'function' ? self.fushiIcon('close', { size: 18 }) : null;
    if (delIcon) del.appendChild(delIcon);
    else del.textContent = '×';
    del.title = fushiApT('ap_queue_remove_title');
    del.setAttribute('aria-label', del.title);
    del.addEventListener('click', () => { if (id) removeItem(id); });
    row.appendChild(del);
    return row;
  }

  // 「开始生成/录制」：按钮点击=用户手势 → 拿当前 tab → 让 background 跑 fushiIconClick。
  // Netflix：background 就地起录屏（复用本次 action 授予的 activeTab）；YouTube：background 自己
  // 跑队列（服务端裁剪，不需要视频页），popup 留着显示进度。
  if (genEl) {
    genEl.addEventListener('click', () => {
      // Netflix 就地录需当前页可见 → 关 popup；YouTube 在 SW 里跑，留着看「生成中 x/y」。
      const keepOpen = genEl.dataset.target === 'youtube';
      try {
        chrome.tabs.query({ active: true, currentWindow: true }, (tabs) => {
          const tab = tabs && tabs[0];
          if (!tab || tab.id == null) { window.close(); return; }
          try {
            chrome.runtime.sendMessage(
              { type: 'fushiIconAction', tab: { id: tab.id, url: tab.url || '' } },
              () => { try { void chrome.runtime.lastError; } catch (_) {} });
          } catch (_) {}
          if (!keepOpen) window.close();
        });
      } catch (_) { window.close(); }
    });
  }
  function applyYtBatch(batch) {
    ytBatch = batch && batch.total > 0 ? batch : null;
    readQueue().then((q) => refreshGenButton(q));
  }
  function queryYtBatch() {
    try {
      chrome.runtime.sendMessage({ type: 'fushiYtBatchStatus' }, (resp) => {
        try { if (chrome.runtime.lastError) return; } catch (_) { return; }
        applyYtBatch(resp && resp.batch);
      });
    } catch (_) {}
  }
  try {
    chrome.runtime.onMessage.addListener((msg) => {
      if (msg && msg.type === 'fushiYtBatchProgress') applyYtBatch(msg.batch);
    });
  } catch (_) {}
  queryYtBatch();
  // running 态回问：SW 中途被杀就不会再有「结束」广播；重启后的 SW 内存态为 null → 解锁按钮。
  setInterval(() => { if (ytBatch) queryYtBatch(); }, 3000);

  // 浏览器原生 Side Panel 入口。**这是全扩展唯一真正能开侧边栏的路径**（popup 在扩展上下文里，
  // 点击带瞬态用户激活），所以它必须一次都不能失手。
  //
  // 原实现把 open() 放进 chrome.tabs.query 的回调、且前面还 await 了 setOptions：回调和 await 的
  // resolve 都已经是新的任务，click 那一刻的瞬态激活到那时早已过期，必然抛
  // "sidePanel.open() may only be called in response to a user gesture"。
  // 改法：① 当前 tab 在 popup 打开时就查好了（下方 genTab），click 时同步拿；② open() 是 click
  // 同步栈的第一句，前面不放任何 await；③ setOptions / storage.set 都不需要激活，挪到 open() 之后
  // （manifest 的 side_panel.default_path 已足以让 open() 用对页面）；④ 只有连 tabId 都没拿到时才
  // 回落给 service worker——SW 侧同样没有激活，那条路只是聊胜于无的兜底。
  //
  // 浏览器没有 sidePanel（安卓）：改叫当前页拉开字幕抽屉（mobile-drawer.js）；拉不开就在按钮下说明。
  const nfToggle = document.getElementById('hp-nf-sublist');
  const panelHintEl = document.getElementById('hp-panel-hint');
  function openSubtitleDrawer(tabId) {
    const done = (opened) => {
      if (opened) { window.close(); return; }
      if (panelHintEl) panelHintEl.hidden = false;
    };
    if (tabId == null) { done(false); return; }
    try {
      chrome.tabs.sendMessage(tabId, { type: 'fushiOpenSubtitleDrawer' }, { frameId: 0 }, (resp) => {
        let failed = true;
        try { failed = !!chrome.runtime.lastError; } catch (_) {}
        done(!failed && !!resp && resp.ok === true);
      });
    } catch (_) { done(false); }
  }
  if (nfToggle) {
    nfToggle.addEventListener('click', () => {
      const tabId = genTab && Number.isInteger(genTab.id) ? genTab.id : null;
      const sidebar = fushiApCaps && typeof fushiApCaps.sidebarAction === 'function'
        ? fushiApCaps.sidebarAction(chrome)
        : null;
      let opening = null;
      if (tabId != null && chrome.sidePanel && typeof chrome.sidePanel.open === 'function') {
        try { opening = chrome.sidePanel.open({ tabId }); } catch (_) { opening = null; }
      } else if (sidebar) {
        // Firefox sidebarAction.open() 同样要求用户手势：在 click 同步栈第一句调用。
        try { opening = sidebar.open(); } catch (_) { opening = null; }
      }
      try { chrome.storage.local.set({ netflixSubtitlePanel: true }); } catch (_) {}
      if (!opening && fushiApCaps && !fushiApCaps.detect(chrome).sidePanel) {
        openSubtitleDrawer(tabId);
        return;
      }
      if (!opening) {
        try {
          const fallback = { type: 'openSubtitleSidePanel' };
          if (tabId != null) fallback.tabId = tabId;
          chrome.runtime.sendMessage(fallback, () => { try { void chrome.runtime.lastError; } catch (_) {} });
        } catch (_) {}
        window.close();
        return;
      }
      // 等 open() 落地再关 popup：popup 关闭会销毁本上下文，过早 close 有可能把请求一起带走。
      Promise.resolve(opening).then(
        () => {
          if (tabId != null && chrome.sidePanel && typeof chrome.sidePanel.setOptions === 'function') {
            try { chrome.sidePanel.setOptions({ tabId, path: 'side-panel.html', enabled: true }); } catch (_) {}
          }
        },
        () => {}).then(() => window.close(), () => window.close());
    });
  }

  // 「Fushi 字幕」开关：翻 subtitleOverlayEnabled，subtitle-panel.js 的 storage.onChanged 会
  // 立即在视频页藏/显自绘覆盖层（替代原生模式下站点字幕随之放回/藏掉）。popup 不关——
  // 用户要看到状态翻过去；写盘失败也不会留下假状态，因为下面 onChanged 只认真正落盘的值。
  const overlayEl = document.getElementById('hp-overlay-toggle');
  const overlayStateEl = document.getElementById('hp-overlay-toggle-state');
  let overlayOn = true;
  let overlayStored = {};
  function renderOverlayToggle(stored) {
    const s = fushiOverlayToggleState(stored);
    overlayOn = s.on;
    if (!overlayEl) return;
    overlayEl.dataset.on = s.on ? '1' : '';
    overlayEl.setAttribute('aria-pressed', s.on ? 'true' : 'false');
    overlayEl.title = s.title;
    if (overlayStateEl) overlayStateEl.textContent = s.state;
  }
  try {
    chrome.storage.local.get(['subtitleOverlayEnabled', 'netflixSubtitlePanel'], (r) => {
      overlayStored = r || {};
      renderOverlayToggle(overlayStored);
    });
  } catch (_) { renderOverlayToggle({}); }
  if (overlayEl) {
    overlayEl.addEventListener('click', () => {
      const write = fushiOverlayToggleWrite(overlayOn);
      overlayStored = Object.assign({}, overlayStored, write);
      renderOverlayToggle(overlayStored); // 先按目标态画（点击即反馈），落盘后 onChanged 再对一次
      try { chrome.storage.local.set(write); } catch (_) {}
    });
  }

  // 词典字号步进器：写 popupFontSize（与设置页同键）；点中间的值 = 删键回到跟随 Fushi。
  // 已打开的查词弹窗经 popup-size.js 的 storage 监听就地换 zoom，不必重新查词。
  const fontValueEl = document.getElementById('hp-font-value');
  const fontDecEl = document.getElementById('hp-font-dec');
  const fontIncEl = document.getElementById('hp-font-inc');
  const fontKey = typeof FUSHI_POPUP_FONT_SIZE_KEY === 'string' ? FUSHI_POPUP_FONT_SIZE_KEY : 'popupFontSize';
  let fontPx = null;
  function renderFont(value) {
    fontPx = typeof fushiNormalizePopupFontSize === 'function' ? fushiNormalizePopupFontSize(value) : null;
    if (!fontValueEl) return;
    fontValueEl.textContent = fontPx == null ? fushiApT('ap_font_follow') : String(fontPx);
    fontValueEl.dataset.follow = fontPx == null ? '1' : '';
    if (fontDecEl) fontDecEl.disabled = fontPx != null && fontPx <= fushiFontSizeStep(fontPx, -1000);
    if (fontIncEl) fontIncEl.disabled = fontPx != null && fontPx >= fushiFontSizeStep(fontPx, 1000);
  }
  if (fontValueEl) {
    try { chrome.storage.local.get([fontKey], (r) => renderFont(r && r[fontKey])); } catch (_) { renderFont(null); }
    const step = (delta) => {
      const next = fushiFontSizeStep(fontPx, delta);
      renderFont(next);
      try { chrome.storage.local.set({ [fontKey]: next }); } catch (_) {}
    };
    if (fontDecEl) fontDecEl.addEventListener('click', () => step(-1));
    if (fontIncEl) fontIncEl.addEventListener('click', () => step(1));
    fontValueEl.addEventListener('click', () => {
      renderFont(null);
      try { chrome.storage.local.remove(fontKey); } catch (_) {}
    });
    try {
      chrome.storage.onChanged.addListener((changes, area) => {
        if (area === 'local' && changes[fontKey]) renderFont(changes[fontKey].newValue);
      });
    } catch (_) {}
  }

  // 其余快捷开关（隐藏字幕 / Shift 悬停查词）：翻转即写设置页同一把键，popup 不关——用户要看到
  // 状态翻过去；渲染只认 storage 的真值（点击先按目标态画，落盘后 onChanged 再对一次）。
  const quickEls = typeof document.querySelectorAll === 'function'
    ? Array.prototype.slice.call(document.querySelectorAll('.hp-quick-toggle[data-key]'))
    : [];
  const quickState = {};
  function renderQuick(stored) {
    for (const el of quickEls) {
      const key = el.dataset.key;
      if (!FUSHI_AP_QUICK_KEYS.includes(key)) continue;
      if (stored && !(key in stored) && key in quickState) continue;
      const on = fushiQuickToggleOn(key, stored);
      quickState[key] = on;
      el.dataset.on = on ? '1' : '';
      el.setAttribute('aria-pressed', on ? 'true' : 'false');
    }
  }
  if (quickEls.length) {
    try {
      chrome.storage.local.get([...FUSHI_AP_QUICK_KEYS], (r) => renderQuick(r || {}));
    } catch (_) { renderQuick({}); }
    for (const el of quickEls) {
      el.addEventListener('click', () => {
        const key = el.dataset.key;
        if (!FUSHI_AP_QUICK_KEYS.includes(key)) return;
        const patch = { [key]: !quickState[key] };
        renderQuick(patch);
        try { chrome.storage.local.set(patch); } catch (_) {}
      });
    }
    try {
      chrome.storage.onChanged.addListener((changes, area) => {
        if (area !== 'local') return;
        const patch = {};
        for (const key of FUSHI_AP_QUICK_KEYS) {
          if (changes[key]) patch[key] = changes[key].newValue;
        }
        if (Object.keys(patch).length) renderQuick(patch);
      });
    } catch (_) {}
  }

  // 队列在别处（content 入队 / 生成出队 / 别的标签）变化时，popup 若还开着就实时刷新。
  // TODO-1881：fushiNfBatch 变化（生成开始/结束/取消）也要刷新按钮状态（取消↔生成切换）。
  try {
    chrome.storage.onChanged.addListener((changes, area) => {
      if (area !== 'local') return;
      if (changes.subtitleOverlayEnabled || changes.netflixSubtitlePanel) {
        const patch = {};
        if (changes.subtitleOverlayEnabled) patch.subtitleOverlayEnabled = changes.subtitleOverlayEnabled.newValue;
        if (changes.netflixSubtitlePanel) patch.netflixSubtitlePanel = changes.netflixSubtitlePanel.newValue;
        overlayStored = Object.assign({}, overlayStored, patch);
        renderOverlayToggle(overlayStored);
      }
      if (changes.fushiQueue) {
        render(Array.isArray(changes.fushiQueue.newValue) ? changes.fushiQueue.newValue : []);
      } else if (changes.fushiNfBatch) {
        readQueue().then((q) => updateGenButton(q, changes.fushiNfBatch.newValue));
      }
    });
  } catch (_) {}

  // TODO-1881：先渲染（按钮按 other 站点保守禁用），tab query 回来后立即按真实站点修正。
  readQueue().then(render);
  try {
    chrome.tabs.query({ active: true, currentWindow: true }, (tabs) => {
      genTab = (tabs && tabs[0]) || null;
      genTabKnown = true;
      readQueue().then((q) => refreshGenButton(q));
    });
  } catch (_) {}

  // 语言包是异步取的（i18n.js loadLocale fetch locales/<tag>.json），面板打开时上面这些动态文案
  // 多半已按内置英文画完：此前取到中文后只有 data-i18n 的静态节点被 applyToDocument 重写，
  // 脚本画的队列标题 / 配置下拉 / 字号「跟随」停在英文（「Cards to generate」「Follow Fushi」）；
  // 连接行的标题又带着 data-i18n，探测先回来时会被重写回「正在检测 Fushi…」并一直停在那里。
  // 语言一变就把脚本画的部分按当前状态全部重画。这些节点都不挂 data-i18n，与 applyToDocument
  // 谁先谁后无关。
  try {
    if (self.fushiI18n && typeof self.fushiI18n.onChange === 'function') {
      self.fushiI18n.onChange(() => {
        renderConnection();
        renderUpdateNotice(updateStale);
        renderOverlayToggle(overlayStored);
        renderProfileStatus();
        renderProfileSelect();
        renderProfileNotice(profileNotice);
        renderFont(fontPx);
        readQueue().then(render);
      });
    }
  } catch (_) {}
}
