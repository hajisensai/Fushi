(function () {
  'use strict';
  // 界面文案统一走 i18n.js（fushiT）；测试壳没装 i18n 时退回键名。
  function tr(key, params) {
    return (typeof window.fushiT === 'function') ? window.fushiT(key, params) : key;
  }

  var listEl = document.getElementById('list');
  var secondaryEl = document.getElementById('secondary-track');
  var trackEl = document.getElementById('track');
  var offsetEl = document.getElementById('offset');
  var offsetValueEl = document.getElementById('offset-value');
  var statusEl = document.getElementById('video-status');
  var fileEl = document.getElementById('subtitle-file');
  var autoButton = document.getElementById('auto-scroll');
  var favVideoButton = document.getElementById('fav-video');
  var toastEl = document.getElementById('toast');
  var lookupPaneEl = document.getElementById('lookup-pane');
  // 与宿主页 Shift 查词使用同一种 Shadow DOM host 结构；Side Panel 进一步让它在面板
  // 生命周期内常驻，提前完成 stylesheet/renderer 初始化，首次查词只替换数据。
  var lookupShadow = lookupPaneEl.attachShadow({ mode: 'open' });
  var lookupStyles = document.createElement('link');
  lookupStyles.rel = 'stylesheet';
  lookupStyles.href = chrome.runtime.getURL('vendor/content.css');
  var lookupOverrides = document.createElement('style');
  lookupOverrides.textContent =
    '#entries-container{width:100%!important;max-width:none!important;max-height:none!important;' +
    'overflow:visible!important;zoom:1!important;}';
  var lookupContainer = document.createElement('div');
  lookupContainer.id = 'entries-container';
  lookupShadow.appendChild(lookupStyles);
  lookupShadow.appendChild(lookupOverrides);
  lookupShadow.appendChild(lookupContainer);
  window.__fushiRoot = lookupShadow;
  installDictMediaPlaceholderResolver(lookupShadow); // BUG-1718：兑现词条内图片/样式表占位
  var currentTabId = null;
  // 抽屉嵌入模式（mobile-drawer.js 的 iframe 打开，?fushiEmbed=1）：
  //   · 绑定来源页 tabId——网页内扩展 iframe 里 tabs.query 的 currentWindow 解析不可靠，
  //     以 background drawerSelfTab 如实回报的 sender.tab.id 为准（缺参数仍走 queryActiveTab）；
  //   · 不挂 tabs.onActivated：抽屉只服务这一页，「跟着切的标签页走」语义在这里不存在；
  //   · 抽屉收起时宿主 postMessage pause → 暂停 300ms 轮询（省电），拉开立刻补一次；
  //   · html 根挂 .fushi-embed 类，side-panel.css 按触屏规格放大控件、补安全区。
  // typeof 守卫：vm 行为测试沙箱里没有全局 location，扩展页里永远有——两不耽误。
  var EMBED_SEARCH = typeof location === 'undefined' ? '' : String(location.search || '');
  // BUG-2426：「这份文档是不是被嵌进了别人的页面」是浏览器的客观事实，不能由
  // URL 参数声明。旧判据只看 `?fushiEmbed=1`，于是 #1295 那一整套「宿主 origin 与
  // 目标 tabId 一律不许自证」的加固，被恶意站点**省略这个参数**就能整个绕过：
  // EMBED=false ⇒ queryActiveTab() 落回 chrome.tabs.query({active,currentWindow})，
  // 把用户此刻真正在看的标签页交给嵌入方当靶子（跨源读不到内容，但足够点击劫持
  // 借用户的手去跳转/制卡）。判据改成帧嵌套这一浏览器事实；同源比较不会抛，真抛了
  // 也按「被嵌入」fail-closed。URL 参数保留只为兼容合法抽屉路径，不再是唯一来源。
  var EMBED = (function () {
    try {
      // 真浏览器里 window.top 恒存在：顶层页 top === self，被嵌入则不等（跨源时它是
      // 一个不可读的 Window 代理，但引用比较照样成立）。`window.top &&` 只为挡住
      // 行为测试沙箱里没有 top 的情形，浏览器里永远走不到那条回退。
      if (typeof window !== 'undefined' && window.top && window.top !== window.self) {
        return true;
      }
    } catch (_) {
      return true; // 连比较都被拒 = 必然嵌在别人的页面里，fail-closed
    }
    return /[?&]fushiEmbed=1/.test(EMBED_SEARCH);
  })();
  // 目标标签 id 不从 URL 取：?fushiTabId= 是自证参数，嵌入方填谁的号都行。
  // 改由 SW 在 drawerEmbedVerify 应答里按 sender.tab.id 背书（见文件末尾 EMBED 块），
  // 背书到货前保持 null —— 那期间 queryActiveTab 一律给空，fail-closed。
  var EMBED_TAB_ID = null;
  var embedPaused = false;
  if (EMBED) document.documentElement.classList.add('fushi-embed');
  // 嵌入（手机抽屉）模式头部原本叠了标题+工具排+选轨+时轴偏移三四行，把列表挤得没法看。
  // 加一个折叠钮：折叠后只留工具排（＋J A− A＋ AS ⚙），列表近乎占满；再点恢复。
  var renderFoldLabels = null; // 折叠钮的 title / aria-label（只有 embed 有），换语言时重画
  if (EMBED) {
    var foldTitleRow = document.querySelector('.title-row');
    if (foldTitleRow) {
      var foldBtn = document.createElement('button');
      foldBtn.type = 'button';
      foldBtn.className = 'hdr-fold';
      renderFoldLabels = function () {
        foldBtn.title = tr('sp_fold_title');
        foldBtn.setAttribute('aria-label', tr('sp_fold_aria_label'));
      };
      renderFoldLabels();
      // 折叠钮字形：Material Symbols Rounded（icons.js 先于本文件装入）；拿不到时退回文字三角。
      var setFoldGlyph = function (folded) {
        var glyph = typeof window.fushiIcon === 'function'
          ? window.fushiIcon(folded ? 'chevron_right' : 'expand_more', { size: 18 }) : null;
        foldBtn.textContent = glyph ? '' : (folded ? '▸' : '▾');
        if (glyph) foldBtn.appendChild(glyph);
      };
      setFoldGlyph(false);
      var applyFold = function (folded) {
        document.body.classList.toggle('hdr-folded', folded);
        setFoldGlyph(folded);
      };
      foldBtn.addEventListener('click', function () {
        var folded = !document.body.classList.contains('hdr-folded');
        applyFold(folded);
        // 折叠状态跨会话记忆：抽屉每次重开都摊着四行工具区是反体验。此键只有 embed
        // 读写（desktop 无此守卫、CSS 全挂 html.fushi-embed），不污染侧板。
        try { localStorage.setItem('fushiHdrFolded', folded ? '1' : '0'); } catch (_) {}
      });
      // 新会话默认折叠（尽量省空间）：只有用户显式展开过（存 '0'）才记住展开；
      // 无存档=首次，直接收成一行工具排。
      var savedFold = null;
      try { savedFold = localStorage.getItem('fushiHdrFolded'); } catch (_) {}
      if (savedFold !== '0') applyFold(true);
      foldTitleRow.insertBefore(foldBtn, foldTitleRow.firstChild);
    }
  }
  var currentState = null;
  var cues = [];
  var rows = [];
  // 反馈 KGC1ifR1a3：这个视频在 Fushi 收藏夹里的状态（来自标签页 video-favorite.js 的快照）。
  var favoriteKeys = Object.create(null);
  var favoriteVideo = false;
  var favoriteRev = -1;
  var currentIndices = [];
  var scrollIndex = -1;
  var stateSignature = '';
  var autoScroll = true;
  var fontStep = 1;
  var refreshBusy = false;
  var toastTimer = null;
  var currentLookupCue = null;
  var currentLookupAnchor = null;
  var lookupRequestId = 0;
  var lookupPerfSequence = 0;
  var currentLookupPerfContext = null;
  var lookupCache = new Map();
  var lookupCacheChars = 0;
  var lookupInFlight = new Map();
  var lookupBaseMaxHeight = '360px';
  var lastPointer = null;
  var scheduledPointer = null;
  var scanFrame = null;
  var activeScanKey = '';
  // pointer 扫词在途闸（对齐 content.js 的 fushiPending/fushiPendingSince，BUG-1024 同款防洪）：
  // 有词典请求在途时暂缓 pointermove 触发的新查词——横扫一行 20 个字不再瞬间打出 20 个请求把
  // 本地服务与 6 连接上限灌满。0=无在途；带截止时间兜底，任何异常都不会永久闸死。
  var lookupPendingSince = 0;
  var LOOKUP_PENDING_TIMEOUT_MS = 1500;
  // 用户拖过查词面板尺寸（CSS resize 把手）后置 true：本会话内主题下发/落点重算不再覆盖
  // 用户宽高；拖拽结果经 popupSize 回写 app（与页面弹窗同一把「拖即解锁」尺寸键）。
  var lookupUserResized = false;
  var lookupResizeSnapshot = null;
  // 「查词结果显示在网页上」。Chrome side panel 是浏览器自己的一份 web contents，面板内的
  // 弹窗永远只能有面板那么宽——DOM 画不出面板边界，这是浏览器边界不是落点逻辑。开启后侧栏
  // 点词把词交给宿主页，用页面弹窗渲染（详见 content.js 的 fushiShowLookupFromSidePanel）；
  // 关掉、或宿主页没有内容脚本时，回落到面板内渲染（下面 lookupTerm 的两条路径）。
  var lookupOnPage = globalThis.FUSHI_SETTINGS_MANIFEST.toggleDefault('subtitleLookupOnPage');
  // 侧栏交出去的那轮页面弹窗是否还开着。用于扫词去重：弹窗还在就别对同一个字重复发请求，
  // 弹窗没了（页面点空白/Esc/手动播放，content.js 回 fushiSidePanelLookupGone）就得放行。
  var pageLookupOpen = false;
  try {
    chrome.storage.local.get('subtitleLookupOnPage', function (saved) {
      try { if (chrome.runtime.lastError) return; } catch (_) { return; }
      lookupOnPage = globalThis.FUSHI_SETTINGS_MANIFEST.toggle(saved, 'subtitleLookupOnPage');
    });
    chrome.storage.onChanged.addListener(function (changes, area) {
      if (area !== 'local' || !changes || !changes.subtitleLookupOnPage) return;
      lookupOnPage = globalThis.FUSHI_SETTINGS_MANIFEST.toggle(
        { subtitleLookupOnPage: changes.subtitleLookupOnPage.newValue },
        'subtitleLookupOnPage'
      );
      // 切换即收拾另一侧的残留：切到页面渲染时关面板内弹窗，切回面板时关页面上那份。
      if (lookupOnPage) closeLookup();
      else closePageLookup();
    });
  } catch (_) { /* storage 不可用：按默认（页面渲染）走 */ }
  // 「按住 Shift 悬停查词」总开关（与 content.js 同一个 storage.shiftHoverLookup，默认开）。
  // 关掉后字幕行上的 Shift 悬停与「按下 Shift 立即查」都不再触发；点击查词不受影响。
  var shiftHoverLookup = globalThis.FUSHI_SETTINGS_MANIFEST.toggleDefault('shiftHoverLookup');
  // 触发键（反馈 ulS75hVkAK）：与 content.js 同一个 storage.scanModifier。下面三个函数是
  // content.js 同名函数的副本（扩展页不装 content.js），scan-modifier.test.js 逐例交叉比对。
  var scanModifier = 'shift';
  var FUSHI_SCAN_MODIFIER_KEYS = { shift: 'Shift', ctrl: 'Control', alt: 'Alt', meta: 'Meta' };
  function fushiNormalizeScanModifier(value) {
    return value === 'none' || Object.prototype.hasOwnProperty.call(FUSHI_SCAN_MODIFIER_KEYS, value) ? value : 'shift';
  }
  function fushiScanModifierHeld(event, modifier) {
    if (!event) return false;
    var mod = fushiNormalizeScanModifier(modifier);
    if (mod === 'none') return true;
    return event[mod + 'Key'] === true;
  }
  function fushiScanModifierKeydown(event, modifier) {
    if (!event || event.repeat) return false;
    var mod = fushiNormalizeScanModifier(modifier);
    if (mod === 'none' || event.key !== FUSHI_SCAN_MODIFIER_KEYS[mod]) return false;
    var others = Object.keys(FUSHI_SCAN_MODIFIER_KEYS);
    for (var i = 0; i < others.length; i++) {
      if (others[i] !== mod && event[others[i] + 'Key'] === true) return false;
    }
    return true;
  }
  function fushiScanModifierKeyup(event, modifier) {
    var mod = fushiNormalizeScanModifier(modifier);
    return !!(event && mod !== 'none' && event.key === FUSHI_SCAN_MODIFIER_KEYS[mod]);
  }
  // 悬停扫描延迟（反馈 L4Vhk0hOjM）：与 content.js 同一个 storage.scanDelay，只在 none 模式生效；
  // 下面两个函数是 content.js 同名函数的副本，shift-hover.test.js 交叉比对。
  var scanDelayMs = 0;
  var scanDelayTimer = null;
  var FUSHI_SCAN_DELAY_MAX_MS = 2000;
  function fushiNormalizeScanDelay(value) {
    if (typeof value !== 'number' || !isFinite(value)) return 0;
    var ms = Math.round(value);
    return ms <= 0 ? 0 : Math.min(FUSHI_SCAN_DELAY_MAX_MS, ms);
  }
  function fushiEffectiveScanDelay(modifier, delay) {
    return fushiNormalizeScanModifier(modifier) === 'none' ? fushiNormalizeScanDelay(delay) : 0;
  }
  function cancelScanDelay() {
    if (scanDelayTimer === null) return;
    clearTimeout(scanDelayTimer);
    scanDelayTimer = null;
  }
  // 侧栏里的查词弹窗（同 realm 的 vendor/popup.js）认同一个触发键与扫描延迟（反馈 r4tpeIzVuD）；
  // 没有这两个钩子时 popup.js 退回「Shift、立即扫」，与设置不符。
  window.__fushiScanModifierHeld = function (e) { return fushiScanModifierHeld(e, scanModifier); };
  window.__fushiScanDelayMs = function () { return fushiEffectiveScanDelay(scanModifier, scanDelayMs); };
  try {
    chrome.storage.local.get(['shiftHoverLookup', 'scanModifier', 'scanDelay'], function (saved) {
      try { if (chrome.runtime.lastError) return; } catch (_) { return; }
      shiftHoverLookup = globalThis.FUSHI_SETTINGS_MANIFEST.toggle(saved, 'shiftHoverLookup');
      if (saved && typeof saved.scanModifier === 'string') {
        scanModifier = fushiNormalizeScanModifier(saved.scanModifier);
      }
      if (saved && Object.prototype.hasOwnProperty.call(saved, 'scanDelay')) {
        scanDelayMs = fushiNormalizeScanDelay(saved.scanDelay);
      }
    });
    chrome.storage.onChanged.addListener(function (changes, area) {
      if (area !== 'local' || !changes) return;
      if (changes.shiftHoverLookup) {
        shiftHoverLookup = globalThis.FUSHI_SETTINGS_MANIFEST.toggle(
          { shiftHoverLookup: changes.shiftHoverLookup.newValue },
          'shiftHoverLookup'
        );
      }
      if (changes.scanModifier) scanModifier = fushiNormalizeScanModifier(changes.scanModifier.newValue);
      if (changes.scanDelay) scanDelayMs = fushiNormalizeScanDelay(changes.scanDelay.newValue);
      if (changes.scanModifier || changes.scanDelay) cancelScanDelay();
    });
  } catch (_) { /* storage 不可用：按默认（开、Shift）走 */ }
  // 复杂词的 popupJson 可超过 2 MB，解析后的对象树通常还会膨胀数倍。只按“48 个词”
  // 淘汰会让 Side Panel 很快常驻数百 MB，并在后续查词时触发秒级 GC。双门槛保留常用
  // 小词，同时让超大结果最多只占少量槽位；最新一条即使单独超预算也保留以支持复查。
  var LOOKUP_CACHE_LIMIT = 12;
  var LOOKUP_CACHE_CHAR_LIMIT = 8 * 1024 * 1024;
  var FONT_STEPS = [0.85, 1, 1.15, 1.3];

  // BUG-1024 孪生（Side Panel 版）：MV3 service worker 在消息在途时被系统回收，sendMessage
  // 回调**永不触发**——没有兜底的话这里的 Promise 永久 pending：「正在查词…」永久停留，且
  // fetchLookup 的同词在途复用（BUG-1525）会把这个死 Promise 缓存起来，同一个词从此永久卡死。
  // 超时竞速保证 Promise 一定 settle（值取 > app 冷查询 P99；超时按失败处理，UI 显示可重试的
  // 失败文案而不是无限转圈）。
  var RUNTIME_MESSAGE_TIMEOUT_MS = 8000;
  // 复习模块关着（/api/srs/term-status 404）后的退避截止时刻。
  var srsDisabledUntil = 0;
  function sendRuntime(message) {
    return new Promise(function (resolve) {
      var settled = false;
      var timer = null;
      var finish = function (value) {
        if (settled) return;
        settled = true;
        if (timer !== null) clearTimeout(timer);
        resolve(value);
      };
      timer = setTimeout(function () { finish(null); }, RUNTIME_MESSAGE_TIMEOUT_MS);
      try {
        chrome.runtime.sendMessage(message, function (response) {
          try { if (chrome.runtime.lastError) return finish(null); } catch (_) { return finish(null); }
          finish(response || null);
        });
      } catch (_) { finish(null); }
    });
  }

  function reportLookupPerf(entry) {
    try {
      chrome.runtime.sendMessage({ type: 'lookupPerf', entry: entry }, function () {
        try { void chrome.runtime.lastError; } catch (_) {}
      });
    } catch (_) { /* 扩展重载/关闭时静默 */ }
  }

  function bindPopupPerfContext(ctx) {
    // popup.js 会捕获这一个函数再异步上报；闭包固定本轮 ctx，换词/关窗后
    // cancelled/error 也不会串到下一次 lookup id。
    window.__fushiOnPopupPerf = function (metrics) {
      if (!ctx) return;
      reportLookupPerf({
        id: ctx.id,
        surface: 'side-panel',
        stage: 'popup-' + String(metrics && metrics.phase || 'unknown'),
        term: ctx.term,
        maximumTerms: ctx.maximumTerms,
        cacheHit: ctx.cacheHit === true,
        sinceRequestMs: Number((performance.now() - ctx.clientStartedAt).toFixed(1)),
        ...(metrics || {}),
      });
    };
  }
  bindPopupPerfContext(null);

  function reportLookupVisibleAfterPaint(ctx) {
    if (!ctx || ctx.visibleReported || ctx.visibleReportScheduled) return;
    ctx.visibleReportScheduled = true;
    // 调用点在设置 visibility 的 rAF 内；再等一帧意味着浏览器至少有一次 paint
    // 机会，区别于 popup.js 的“首卡 DOM 已构建”。
    requestAnimationFrame(function () {
      if (lookupPaneEl.hidden || lookupPaneEl.style.visibility !== 'visible') return;
      ctx.visibleReported = true;
      reportLookupPerf({
        id: ctx.id,
        surface: 'side-panel',
        stage: 'visible-after-paint',
        term: ctx.term,
        maximumTerms: ctx.maximumTerms,
        cacheHit: ctx.cacheHit === true,
        sinceRequestMs: Number((performance.now() - ctx.clientStartedAt).toFixed(1)),
      });
    });
  }

  // 只收起面板内那份弹窗：推进请求代际让在途查词的渲染失效，清空内容。**不动 activeScanKey**
  // ——那是扫词去重键，只在「这一轮查词真的没了」时才该复位（closeLookup / 页面弹窗关窗回执）。
  function hideLookupPane() {
    // 收窗即作废在途的自动朗读（弹窗没了不该再响）。
    if (typeof window.fushiCancelAutoRead === 'function') window.fushiCancelAutoRead();
    lookupRequestId += 1;
    if (Number.isInteger(window._renderGeneration)) window._renderGeneration += 1;
    window._renderInProgress = false;
    lookupPaneEl.hidden = true;
    lookupPaneEl.style.visibility = 'hidden';
    lookupContainer.textContent = '';
    currentLookupAnchor = null;
    currentLookupPerfContext = null;
  }

  // 关掉页面上那份（侧栏交出去的）弹窗。面板内那份由 closeLookup 管，两者互不代管。
  function closePageLookup() {
    if (!pageLookupOpen) return;
    pageLookupOpen = false;
    activeScanKey = '';
    sendToTab({ type: 'fushiSubtitleSidePanelCloseLookup' });
  }

  function closeLookup() {
    var wasOpen = !lookupPaneEl.hidden;
    hideLookupPane();
    currentLookupCue = null;
    activeScanKey = '';
    // 面板真关掉时通知视频页：由查词暂停的视频该恢复了（content 侧只恢复「确实是查词
    // 暂停的」，用户自己暂停的不动）。「手动播放→content 反向 dismiss→这里 close」的
    // 环路安全：那时暂停标记已被 play 监听清掉，恢复是 no-op。
    if (wasOpen) sendToTab({ type: 'fushiSubtitleSidePanelLookupClosed' });
  }

  function positionLookup(anchor) {
    if (anchor) currentLookupAnchor = anchor;
    anchor = currentLookupAnchor;
    if (!anchor || lookupPaneEl.hidden) return;
    var requestId = lookupRequestId;
    var firstPlacement = lookupPaneEl.style.visibility !== 'visible';
    if (firstPlacement) {
      lookupPaneEl.style.visibility = 'hidden';
      lookupPaneEl.style.left = '0px';
      lookupPaneEl.style.top = '0px';
    }
    // lookupBaseMaxHeight 已由 applyLookupBox 按「视口 80% ÷ zoom」折算成基准尺度 px，
    // 这里不能再套一层 `min(..., 80vh)`：vh 不随 zoom 缩放，zoom>1 时那个上限会被放大到
    // 视口之外，等于没夹（正是弹窗纵向超出侧边栏的原因）。
    if (!lookupUserResized) lookupPaneEl.style.maxHeight = lookupBaseMaxHeight;
    requestAnimationFrame(function () {
      if (requestId !== lookupRequestId || lookupPaneEl.hidden) return;
      var gap = 4;
      var margin = 8;
      var zoom = parseFloat(lookupPaneEl.style.zoom) || 1;
      var rect = lookupPaneEl.getBoundingClientRect();
      var below = Math.max(0, window.innerHeight - anchor.bottom - margin);
      var above = Math.max(0, anchor.top - margin);
      var top;
      var maxHeight = null;
      if (rect.height + gap <= below) {
        top = anchor.bottom + gap;
      } else if (rect.height + gap <= above) {
        top = anchor.top - gap - rect.height;
      } else if (below >= above) {
        top = anchor.bottom + gap;
        maxHeight = Math.max(64, below - gap);
      } else {
        maxHeight = Math.max(64, above - gap);
        top = Math.max(margin, anchor.top - gap - maxHeight);
      }
      if (maxHeight !== null) {
        lookupPaneEl.style.maxHeight = (maxHeight / zoom) + 'px';
        rect = lookupPaneEl.getBoundingClientRect();
      }
      var left = Math.max(margin, Math.min(anchor.left,
        window.innerWidth - rect.width - margin));
      top = Math.max(margin, Math.min(top, window.innerHeight - rect.height - margin));
      lookupPaneEl.style.left = (left / zoom) + 'px';
      lookupPaneEl.style.top = (top / zoom) + 'px';
      lookupPaneEl.style.visibility = 'visible';
      reportLookupVisibleAfterPaint(currentLookupPerfContext);
    });
  }

  function applyLookupTheme(theme) {
    if (!theme || typeof theme !== 'object') return;
    Object.keys(theme).forEach(function (key) {
      if (typeof theme[key] === 'string') lookupContainer.style.setProperty(key, theme[key]);
    });
    // 扩展主题显式 light/dark 压过 app 的值（theme.js；查词请求已带同一个 colorScheme 提示）。
    var scheme = theme['--fushi-color-scheme'];
    if (window.fushiTheme && typeof window.fushiTheme.resolve === 'function') {
      scheme = window.fushiTheme.resolve(scheme);
    }
    if (scheme === 'dark' || scheme === 'light') lookupContainer.setAttribute('data-theme', scheme);
    // 预设 / 自定义调色板下弹窗颜色项按扩展主题覆盖（见 content.js fushiApplyTheme）。
    if (window.fushiTheme && typeof window.fushiTheme.applyPopupPalette === 'function') {
      window.fushiTheme.applyPopupPalette(lookupContainer, scheme, theme);
    }
    // M3E 视觉层（与页面弹窗同一开关，见 theme.js applyPopupStyle）。
    if (window.fushiTheme && typeof window.fushiTheme.applyPopupStyle === 'function') {
      window.fushiTheme.applyPopupStyle(lookupContainer, theme['--fushi-glass'] === '0');
    }
    var columns = theme['--dict-columns'];
    if (typeof columns === 'string' && columns) {
      document.documentElement.style.setProperty('--dict-columns', columns);
    }
    var wheelSpeed = parseFloat(theme['--fushi-wheel-speed']);
    window.__fushiPopupWheelSpeed = isFinite(wheelSpeed) && wheelSpeed > 0 ? wheelSpeed : 1;
    // BUG-2284：墨水屏「瞬时滚动」随主题下发（app popupInstantScroll），popup.js 的 wheel
    // 监听读同名全局改走固定步长瞬跳。缺该 key = 旧 app，保持关闭。
    window.__fushiPopupInstantScroll = theme['--fushi-instant-scroll'] === '1';
    // 瞬时滚动的滚轮步长（占视口比例）同通道下发，popup.js 非法/缺失回退自身常量。
    var instantStep = parseFloat(theme['--fushi-instant-scroll-wheel-step']);
    window.__fushiPopupInstantScrollWheelStep =
      isFinite(instantStep) && instantStep > 0 ? instantStep : undefined;
    // BUG-4935：弹窗显示偏好（自动展开行数、折叠、词频聚合、音调去重……）与页面弹窗同一解码点。
    applyFushiPopupDisplayPrefs(theme);
    // 用户拖过尺寸（lookupUserResized）后，本会话内不再让主题下发的宽高盖掉用户的选择；
    // 拖拽结果经 popupSize 回写 app，下次会话由主题带回来。
    lookupThemeForBox = theme;
    applyLookupBox();
  }

  // 侧边栏弹窗的尺寸盒。与页面弹窗（content.js fushiApplyTheme）同一个决策器，额外把
  // **本文档视口**交给它做夹取——侧边栏可以窄到 300px，而主题宽度是按 app 窗口定的
  // （400~600px），且这些 px 长度写在 CSS `zoom` 之下：zoom=1.4 时 400px 渲染成 560px，
  // 连 `max-width: calc(100vw - 16px)` 这个上限本身也一起被 zoom 放大，根本拦不住 →
  // 弹窗横向溢出，被 `.lookup-pane{overflow-x:hidden}` 硬切掉右半边（用户看到「查词框被切了」）。
  // fushiResolvePopupBox 把上限折回基准尺度；压到最窄可读宽度仍放不下时改压 zoom，
  // 让整窗等比缩小而不是切内容。
  var lookupThemeForBox = null;
  // 扩展字号覆盖（popup-size.js）变化：已打开的侧边栏弹窗就地按新 zoom 重算尺寸盒。
  if (typeof fushiOnPopupFontSizeChange === 'function') {
    fushiOnPopupFontSizeChange(function () { if (lookupThemeForBox) applyLookupBox(); });
  }
  function applyLookupBox() {
    var box = fushiResolvePopupBox(
      lookupThemeForBox, { width: window.innerWidth, height: window.innerHeight });
    // 「用户手动拖过尺寸」只锁**宽高两项**——那才是拖把手拖出来的东西，本会话内不再
    // 被主题下发的值盖掉（拖拽结果经 popupSize 回写 app，下次会话由主题带回来）。
    // zoom 不在此列：它由 app 的「词典字号」下发（--fushi-popup-zoom =
    // dictionaryFontSize/16），拖把手根本改不到它。整个函数早退会让用户拖过一次之后，
    // 本会话内再去 app 里改字号，侧边栏弹窗的缩放永远不跟——这是行为回归。
    if (!lookupUserResized) {
      lookupPaneEl.style.width = box.width + 'px';
      lookupBaseMaxHeight = box.maxHeight + 'px';
      lookupPaneEl.style.maxHeight = lookupBaseMaxHeight;
    }
    lookupPaneEl.style.maxWidth = 'calc(100vw - 16px)';
    lookupPaneEl.style.zoom = String(box.zoom);
  }

  function renderLookupData(value, data, cacheHit) {
    var basePerf = data && data.perf || {};
    currentLookupPerfContext = {
      id: cacheHit
        ? 'side-cache-' + Date.now().toString(36) + '-' + (++lookupPerfSequence).toString(36)
        : (basePerf.id || 'side-' + Date.now().toString(36) + '-' + (++lookupPerfSequence).toString(36)),
      term: value,
      maximumTerms: basePerf.maximumTerms || 10,
      clientStartedAt: cacheHit ? performance.now() : (basePerf.clientStartedAt || performance.now()),
      cacheHit: cacheHit === true,
      visibleReported: false,
      visibleReportScheduled: false,
    };
    bindPopupPerfContext(currentLookupPerfContext);
    if (cacheHit) {
      reportLookupPerf({
        id: currentLookupPerfContext.id,
        surface: 'side-panel',
        stage: 'cache-hit',
        term: value,
        maximumTerms: currentLookupPerfContext.maximumTerms,
      });
    }
    window.__fushiHeaderButtons = data.headerButtons || null;
    window.lookupEntries = Array.isArray(data.entries) ? data.entries : [];
    window.audioSources = Array.isArray(data.audioSources) ? data.audioSources : [];
    window.needsAudio = true;
    window._noResultsMessage = tr('lookup_no_results');
    applyLookupTheme(data.theme);
    // 花括号是必需的：BUG-1942 的自动朗读块插进来之后，这个 else 曾经绑到了下面那个
    // `if (typeof window.fushiAutoReadFirstEntry === 'function')` 上 —— 于是词典组件
    // 真没就绪时不再显示提示（一片空白），而 auto-read.js 没加载时反倒会把已经渲染好
    // 的弹窗内容覆盖成「词典组件尚未就绪」。
    if (typeof window.renderPopup === 'function') {
      window.renderPopup();
    } else {
      lookupContainer.innerHTML = '<div class="no-results">' + tr('lookup_component_not_ready') + '</div>';
    }
    // 查词后自动朗读：与页面弹窗共用 auto-read.js 那一份（开关同为 app 全局偏好）。
    if (typeof window.fushiAutoReadFirstEntry === 'function') {
      window.fushiAutoReadFirstEntry(window.lookupEntries, {
        enabled: data.autoReadOnLookup === true,
        audioSources: window.audioSources,
      });
    }
    if (lookupPaneEl.style.visibility === 'visible' &&
        currentLookupPerfContext && !currentLookupPerfContext.visibleReported) {
      reportLookupVisibleAfterPaint(currentLookupPerfContext);
    }
  }

  function rememberLookup(value, data) {
    var previous = lookupCache.get(value);
    if (previous) {
      lookupCacheChars -= Number(previous.estimatedChars) || 0;
      lookupCache.delete(value);
    }
    lookupCacheChars += Number(data && data.estimatedChars) || 0;
    lookupCache.set(value, data);
    while ((lookupCache.size > LOOKUP_CACHE_LIMIT ||
            lookupCacheChars > LOOKUP_CACHE_CHAR_LIMIT) && lookupCache.size > 1) {
      var oldestKey = lookupCache.keys().next().value;
      var oldest = lookupCache.get(oldestKey);
      lookupCacheChars -= Number(oldest && oldest.estimatedChars) || 0;
      lookupCache.delete(oldestKey);
    }
    lookupCacheChars = Math.max(0, lookupCacheChars);
  }

  function cachedLookup(value) {
    var cached = lookupCache.get(value);
    if (!cached) return null;
    lookupCache.delete(value);
    lookupCache.set(value, cached);
    return cached;
  }

  // 原文自带振假名随查词带给 app（引擎按读音排同长度候选；只用来源自带的读音，不推断）。
  // selection.js 把 `[{s,e,r}]` 放在 fushiSelection.selection.rubyReadings（以 selection.text
  // 为坐标系）；与 content.js 的 fushiAlignLookupRuby 同一规则：按裁掉的句首空白平移，越界 /
  // 被截断的段丢弃，term 不是原文去句首空白后的前缀就整份不用。
  function alignLookupRuby(raw, term, ruby) {
    if (!Array.isArray(ruby) || !ruby.length) return null;
    var source = String(raw == null ? '' : raw);
    var value = String(term == null ? '' : term);
    if (!value) return null;
    var lead = source.length - source.replace(/^\s+/, '').length;
    if (source.substr(lead, value.length) !== value) return null;
    var out = [];
    for (var i = 0; i < ruby.length; i++) {
      var span = ruby[i];
      if (!span || typeof span.r !== 'string' || !span.r.trim()) continue;
      var s = Number(span.s);
      var e = Number(span.e);
      if (!Number.isInteger(s) || !Number.isInteger(e) || e <= s) continue;
      if (s < lead || e > lead + value.length) continue;
      out.push({ s: s - lead, e: e - lead, r: span.r.trim() });
    }
    return out.length ? out : null;
  }

  // 刚由 selectFromPosition 选出的词的原文振假名（对齐到 term）；必须紧跟选词同步读。
  function selectionRuby(term) {
    try {
      var sel = window.fushiSelection && window.fushiSelection.selection;
      if (!sel || !Array.isArray(sel.rubyReadings)) return null;
      return alignLookupRuby(typeof sel.text === 'string' ? sel.text : term, term, sel.rubyReadings);
    } catch (_) {
      return null;
    }
  }

  // 带 ruby 的查词结果排序不同，缓存 / 在途去重必须单独成键（无 ruby 时键就是词本身）。
  function lookupKey(value, ruby) {
    return ruby && ruby.length ? value + '\u0000ruby:' + JSON.stringify(ruby) : value;
  }

  function escapeText(text) {
    return String(text).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }
  // 最近一次查词失败的说明（连的不是本机 app 时是诊断出的原因）。fetchLookup 只回数据或 null，
  // 显示失败的那次按键取回自己的说明。
  var lookupFailure = { key: '', text: '' };
  function fetchLookup(value, ruby) {
    var key = lookupKey(value, ruby);
    var cached = cachedLookup(key);
    if (cached) return Promise.resolve(cached);
    if (lookupInFlight.has(key)) return lookupInFlight.get(key);
    var clientStartedAt = performance.now();
    var clientSentEpochMs = performance.timeOrigin + clientStartedAt;
    var lookupMessage = {
      type: 'lookup', term: value, clientSentEpochMs: clientSentEpochMs,
    };
    if (ruby && ruby.length) lookupMessage.ruby = ruby;
    ensureDictMedia();
    var request = sendRuntime(lookupMessage).then(function (response) {
      var responseAt = performance.now();
      var responseEpochMs = performance.timeOrigin + responseAt;
      if (!response || response.ok !== true || !response.data ||
          typeof response.data.popupJson !== 'string') {
        var failedPerf = response && response.lookupPerf || {};
        reportLookupPerf({
          id: failedPerf.id || 'side-error-' + Date.now().toString(36) + '-' + (++lookupPerfSequence).toString(36),
          surface: 'side-panel',
          stage: 'client-error',
          term: value,
          maximumTerms: failedPerf.maximumTerms || 10,
          messageRoundTripMs: Number((responseAt - clientStartedAt).toFixed(1)),
          ...(typeof failedPerf.responseReadyEpochMs === 'number' ? {
            deliveryAfterReadyMs: Number(
              Math.max(0, responseEpochMs - failedPerf.responseReadyEpochMs).toFixed(1)),
          } : {}),
          error: String(response && response.error || 'empty lookup response'),
        });
        lookupFailure = { key: key, text: window.FUSHI_CONNECTION.remoteFailureText(response, tr('lookup_failed_service')) };
        return null;
      }
      var data = response.data;
      // BUG-1718：词典自带 CSS + 用户自定义 CSS 是全局（非按词）的，随每次真实响应刷新即可，
      // 不进 prepared 缓存（缓存 48 个词，没必要每条都挂一份数百 KB 的引用）。
      applyFushiPopupCss(data);
      var prepared = {
        headerButtons: data.headerButtons,
        audioSources: data.audioSources,
        autoReadOnLookup: data.autoReadOnLookup === true,
        theme: data.theme,
        entries: [],
        estimatedChars: data.popupJson.length,
      };
      var servicePerf = response.lookupPerf || {};
      var parseStartedAt = performance.now();
      var parseError = null;
      try { prepared.entries = JSON.parse(data.popupJson); }
      catch (error) {
        prepared.entries = [];
        parseError = String(error && error.message || error);
      }
      var parseFinishedAt = performance.now();
      if (parseError) {
        reportLookupPerf({
          id: servicePerf.id || 'side-parse-' + Date.now().toString(36) + '-' + (++lookupPerfSequence).toString(36),
          surface: 'side-panel',
          stage: 'client-error',
          term: value,
          maximumTerms: servicePerf.maximumTerms || 10,
          innerJsonParseMs: Number((parseFinishedAt - parseStartedAt).toFixed(1)),
          error: 'inner JSON parse: ' + parseError,
        });
        return null;
      }
      prepared.perf = {
        id: servicePerf.id || 'side-' + Date.now().toString(36) + '-' + (++lookupPerfSequence).toString(36),
        maximumTerms: servicePerf.maximumTerms || 10,
        clientStartedAt: clientStartedAt,
      };
      reportLookupPerf({
        id: prepared.perf.id,
        surface: 'side-panel',
        stage: 'client-response',
        term: value,
        maximumTerms: prepared.perf.maximumTerms,
        messageRoundTripMs: Number((responseAt - clientStartedAt).toFixed(1)),
        ...(typeof servicePerf.responseReadyEpochMs === 'number' ? {
          deliveryAfterReadyMs: Number(
            Math.max(0, responseEpochMs - servicePerf.responseReadyEpochMs).toFixed(1)),
        } : {}),
        innerJsonParseMs: Number((parseFinishedAt - parseStartedAt).toFixed(1)),
        parsedEntryCount: prepared.entries.length,
        responseChars: servicePerf.responseChars || data.popupJson.length,
      });
      rememberLookup(key, prepared);
      return prepared;
    }).finally(function () {
      lookupInFlight.delete(key);
    });
    lookupInFlight.set(key, request);
    return request;
  }

  async function lookupTerm(term, cue, anchor, ruby) {
    var value = String(term || '').trim();
    if (!value) return;
    var valueRuby = alignLookupRuby(term, value, ruby);
    var shouldPosition = !!anchor;
    if (lookupOnPage) {
      // 「跨出面板」路径：只负责把词递给宿主页，查词请求、暂停/恢复、嵌套查词、发音、查重、
      // 制卡全部在页面侧走既有链路（与 Shift 划词同源）。
      if (!lookupPaneEl.hidden) hideLookupPane(); // 刚从「面板内」切过来的残留
      currentLookupCue = cue || currentLookupCue;
      var shown = await sendToTab({
        type: 'fushiSubtitleSidePanelShowLookup', term: value, cue: currentLookupCue,
        // 侧栏与宿主页是两个视口，绝对坐标没有意义；交纵向比例，页面按自己的视口还原，
        // 弹窗就落在被点那一行的高度上（贴右缘=紧邻侧栏），不再固定糊在右上角挡内容。
        anchorRatio: lookupAnchorRatio(anchor),
        ...(valueRuby ? { ruby: valueRuby } : {}),
      });
      if (shown && shown.ok === true) {
        pageLookupOpen = true;
        return;
      }
      // 宿主页不可达（无内容脚本的页面、标签已关或正在跳转）：绝不能变成查不了词——
      // 落回下面的面板内渲染。
      pageLookupOpen = false;
    }
    var requestId = ++lookupRequestId;
    currentLookupCue = cue || currentLookupCue;
    lookupPaneEl.hidden = false;
    // 与 Yomitan 的主动修饰键扫描一致：host 已驻留，Shift 按下立即走查询；cue 准备与
    // 词典请求并行，同词的在途请求和已解析结果都复用，避免重复 IPC、JSON.parse 与 DOM 构建。
    sendToTab({ type: 'fushiSubtitleSidePanelPrepareLookup', cue: currentLookupCue });
    var cached = cachedLookup(lookupKey(value, valueRuby));
    if (cached) {
      renderLookupData(value, cached, true);
      if (shouldPosition) positionLookup(anchor);
      return;
    }
    lookupContainer.innerHTML = '<div class="no-results">' + tr('lookup_in_progress') + '</div>';
    if (shouldPosition) positionLookup(anchor);
    // try/finally 锁死两条不变式：①「正在查词…」绝不永久停留——fetchLookup 无论 resolve /
    // reject（内部处理回调抛错）都必须落到成功或失败文案；② pointer 扫词在途闸一定被复位。
    var data = null;
    try {
      lookupPendingSince = Date.now();
      data = await fetchLookup(value, valueRuby);
    } catch (_) {
      data = null;
    } finally {
      lookupPendingSince = 0;
    }
    if (requestId !== lookupRequestId) return;
    if (!data) {
      // 说明里带用户手填的地址：转义后再进 innerHTML。
      var failedText = lookupFailure.key === lookupKey(value, valueRuby)
        ? lookupFailure.text : tr('lookup_failed_service');
      lookupContainer.innerHTML = '<div class="no-results">' + escapeText(failedText) + '</div>';
      if (shouldPosition) positionLookup(anchor);
      // 失败后复位扫描去重键：不复位的话鼠标停在同一个字上永远触发不了重试。
      activeScanKey = '';
      return;
    }
    renderLookupData(value, data, false);
    if (shouldPosition) positionLookup(anchor);
  }

  // 被点词在侧栏视口里的纵向比例（0=顶、1=底）。没有锚点（嵌套查词等）时沿用上一次的位置。
  var lastAnchorRatio = 0.15;
  function lookupAnchorRatio(anchor) {
    var height = window.innerHeight || 0;
    if (anchor && height > 0 && typeof anchor.top === 'number') {
      var ratio = anchor.top / height;
      lastAnchorRatio = Math.min(1, Math.max(0, ratio));
    }
    return lastAnchorRatio;
  }

  function anchorForHit(hit, x, y) {
    try {
      var node = hit && hit.node;
      var offset = hit && hit.offset;
      var content = node && node.textContent || '';
      if (!node || !Number.isInteger(offset) || offset < 0 || offset >= content.length) throw new Error();
      var codePoint = content.codePointAt(offset);
      var end = Math.min(content.length, offset + (codePoint > 0xFFFF ? 2 : 1));
      var range = document.createRange();
      range.setStart(node, offset);
      range.setEnd(node, end);
      var rect = range.getBoundingClientRect();
      if (rect && rect.height > 0) {
        return {
          left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom,
          width: rect.width, height: rect.height,
        };
      }
    } catch (_) {}
    return { left: x, top: y, right: x + 1, bottom: y + 1, width: 1, height: 1 };
  }

  // explicit：用户显式手势（点击 / 按下 Shift），永远放行在途闸；announceMissing：取不到词时
  // 是否提示。两者曾是同一个参数，于是「点击」被迫既放行在途闸又必须弹 toast——而点行内空白
  // 本就取不到词，那条 toast 挡住的正是用户想要的跳转。返回 true 表示这一击真的发起了查词。
  function lookupAtPointer(pointer, options) {
    var explicit = !!(options && options.explicit);
    var announceMissing = !!(options && options.announceMissing);
    if (!pointer || !pointer.textEl || !pointer.textEl.isConnected) return false;
    var hovered = document.elementFromPoint(pointer.x, pointer.y);
    if (!hovered || (hovered !== pointer.textEl && !pointer.textEl.contains(hovered))) return false;
    var term = '';
    var termRuby = null;
    var hit = null;
    try {
      hit = window.fushiSelection && window.fushiSelection.getCharacterAtPoint
        ? window.fushiSelection.getCharacterAtPoint(pointer.x, pointer.y) : null;
      if (hit && window.fushiSelection.selectFromPosition) {
        term = window.fushiSelection.selectFromPosition(
          hit.node, hit.offset, 12, pointer.x, pointer.y,
        );
        termRuby = selectionRuby(term);
      }
    } catch (_) { term = ''; }
    if (!term) {
      if (announceMissing) toast(tr('lookup_no_text_at_point'));
      return false;
    }
    var scanKey = pointer.index + '\u0000' + term;
    if (scanKey === activeScanKey && (pageLookupOpen || !lookupPaneEl.hidden)) return true;
    // 在途闸只拦 pointermove 自动扫词；显式手势（点击 / Shift）永远放行。
    // 超过截止时间的在途视为已死（SW 被回收等），放行新查词——死锁不可复活。
    if (!explicit && lookupPendingSince &&
        Date.now() - lookupPendingSince < LOOKUP_PENDING_TIMEOUT_MS) {
      return false;
    }
    activeScanKey = scanKey;
    // 扫词即发即忘：lookupTerm 自己收尾（在途闸 / 错误态），这里不等它。
    void lookupTerm(term, pointer.cue, anchorForHit(hit, pointer.x, pointer.y), termRuby);
    return true;
  }

  function schedulePointerLookup(pointer) {
    scheduledPointer = pointer;
    if (scanFrame !== null) return;
    scanFrame = requestAnimationFrame(function () {
      scanFrame = null;
      var next = scheduledPointer;
      scheduledPointer = null;
      lookupAtPointer(next, {}); // pointermove 自动扫词：受在途闸约束、不提示
    });
  }

  // popup.js 与 app 内 WebView 共用。Side Panel 自己承接嵌套查词、发音与查重；只有制卡
  // 需要把字段和精确字幕时间窗发给当前视频页，词典 UI 从不回到宿主网页。
  if (window.__fushiPopupRoutes) window.__fushiBridgeCaps = window.__fushiPopupRoutes.side;
  window.flutter_inappwebview = {
    callHandler: function (name) {
      if (window.__fushiPopupRoutes && window.__fushiPopupRoutes.side[name] !== true) return Promise.resolve(null);
      var args = Array.prototype.slice.call(arguments, 1);
      if (name === 'textSelected' || name === 'popupRendered') return Promise.resolve(null);
      if (name === 'onLinkClick') {
        lookupTerm(args[0], currentLookupCue, null);
        return Promise.resolve(null);
      }
      if (name === 'tapOutside') {
        closeLookup();
        return Promise.resolve(null);
      }
      if (name === 'openLink') {
        try { window.open(args[0], '_blank'); } catch (_) {}
        return Promise.resolve(null);
      }
      if (name === 'duplicateCheck') {
        var duplicate = args[0] || {};
        return sendRuntime({
          ...(duplicate.overrides && duplicate.overrides.miningButtonId ? { miningButtonId: duplicate.overrides.miningButtonId } : {}),
          type: 'duplicate', expression: duplicate.expression || '', reading: duplicate.reading || '',
        }).then(window.fushiMinedCards.duplicateReply);
      }
      // 已有卡片的查看 / 撤销覆写：与网页弹窗同一份实现（mined-cards.js）。
      if (name === 'findMinedMatches') return window.fushiMinedCards.find(sendRuntime, args[0]);
      if (name === 'openMinedNote') return window.fushiMinedCards.open(sendRuntime, args[0]);
      if (name === 'undoUpdateEntry') return window.fushiMinedCards.undo(sendRuntime, args[0]);
      if (name === 'srsTermStatus') {
        // Fushi 复习词状态（与 bridge-shim 同契约）：回 null 或状态对象；app 的复习模块关着
        // 时服务端 404 → 记住一段时间不再问。
        if (Date.now() < srsDisabledUntil) return Promise.resolve(null);
        var srsReq = args[0] || {};
        return sendRuntime({
          type: 'srsTermStatus', expression: srsReq.expression || '', reading: srsReq.reading || '',
        }).then(function (response) {
          if (window.FUSHI_CONNECTION.endpointMissing(response)) {
            srsDisabledUntil = Date.now() + 60000;
            return null;
          }
          var status = response && response.ok && response.data ? response.data.status : null;
          return status && typeof status === 'object' ? status : null;
        });
      }
      if (name === 'srsTermStatusBatch') {
        // 批量版（与 bridge-shim 同契约）：退避期回等长全 null；失败 / 老 app 回 null →
        // popup.js 退回逐条。
        var srsTerms = args[0] && Array.isArray(args[0].terms) ? args[0].terms : null;
        if (!srsTerms) return Promise.resolve(null);
        if (Date.now() < srsDisabledUntil) {
          return Promise.resolve({ statuses: srsTerms.map(function () { return null; }) });
        }
        return sendRuntime({
          type: 'srsTermStatusBatch',
          terms: srsTerms.map(function (t) {
            return { expression: (t && t.expression) || '', reading: (t && t.reading) || '' };
          }),
        }).then(function (response) {
          var statuses = response && response.ok && response.data ? response.data.statuses : null;
          if (!Array.isArray(statuses) || statuses.length !== srsTerms.length) return null;
          return {
            statuses: statuses.map(function (s) { return s && typeof s === 'object' ? s : null; }),
          };
        });
      }
      if (name === 'srsOpenCard') {
        var srsOpen = args[0] || {};
        return sendRuntime({
          type: 'srsOpenCard', cardId: srsOpen.cardId || '', noteId: srsOpen.noteId || '',
        }).then(function (response) {
          return !!(response && response.ok && response.data && response.data.opened === true);
        });
      }
      if (name === 'openInAnki') {
        // Issue #1409：与 bridge-shim 同契约——回 'opened' / 'noMatch' / 'failed'，绝不回 null
        // （null = 宿主没接这根桥）；background 超时/失败/旧 app 无端点 → 'failed'。
        var openReq = args[0] || {};
        return sendRuntime({
          type: 'openInAnki', expression: openReq.expression || '', reading: openReq.reading || '',
        }).then(function (response) {
          var outcome = response && response.ok && response.data ? response.data.outcome : null;
          // fushi_server 上没有 Anki 程序可开（与 bridge-shim 同一处理）。
          if (response && response.connection &&
              window.FUSHI_CONNECTION.targetOf(response.connection) === 'server') {
            toast('⚠ ' + (response.ok ? tr('open_in_anki_server')
              : window.FUSHI_CONNECTION.remoteFailureText(response, tr('open_in_anki_server'))));
          }
          return (outcome === 'opened' || outcome === 'noMatch') ? outcome : 'failed';
        });
      }
      if (name === 'favoriteEntry' || name === 'favoriteCheck') {
        // BUG-3141：与 bridge-shim 同契约——回处理后的收藏态；失败 fail-soft 成 false（☆），
        // 切换失败时 toast，用户点了收藏没收藏上必须看得见。
        var favToggle = name === 'favoriteEntry';
        var favReq = args[0] || {};
        return sendRuntime({
          type: 'favorite',
          toggle: favToggle,
          expression: favReq.expression || '',
          reading: favReq.reading || '',
          glossary: favToggle ? (favReq.glossary || '') : '',
          sentence: favToggle && currentLookupCue && currentLookupCue.text ? String(currentLookupCue.text) : '',
        }).then(function (response) {
          if (response && response.ok && response.data && typeof response.data.favorite === 'boolean') {
            return response.data.favorite;
          }
          if (favToggle) {
            toast('✗ ' + window.FUSHI_CONNECTION.remoteFailureText(response,
              tr(response && response.status === 404 ? 'favorite_failed_old_app' : 'favorite_failed')));
          }
          return false;
        });
      }
      // 单词音频请求（popup.js 的 wordAudioRequestOf(entry)，BUG-5946）原样转交 background。
      if (name === 'resolveWordAudio') {
        return sendRuntime({
          type: 'lookupAudio', request: args[0] || {},
        }).then(function (response) { return response && response.ok ? response.url || null : null; });
      }
      if (name === 'listWordAudioSources') {
        return sendRuntime({
          type: 'lookupAudioList', request: args[0] || {},
        }).then(function (response) {
          return response && response.ok && Array.isArray(response.audioSources) ? response.audioSources : [];
        });
      }
      if (name === 'popupLemmas') {
        // 「内容内搜索」变形匹配：与 bridge-shim 同一条 background 消息（/api/lookup/lemmas）。
        const payload = args[0] || {};
        return sendRuntime({
          type: 'lookupLemmas', texts: Array.isArray(payload.texts) ? payload.texts : [],
        }).then(function (response) {
          return { tokens: response && response.ok && Array.isArray(response.tokens) ? response.tokens : null };
        });
      }
      if (name === 'mineEntry') {
        return mineInTab(args[0] || {}, null);
      }
      if (name === 'updateEntry') {
        // 覆写已有的卡：与制卡同一条路，由视频页入队，生成时写进那张卡。
        var target = window.fushiMinedCards.noteOf(args[0]);
        if (!target) return Promise.resolve({ ankiConnect: false });
        return mineInTab(args[0].fields || {}, target).then(function (ok) {
          return { ankiConnect: false, queued: ok };
        });
      }
      return Promise.resolve(null);
    },
  };

  // 把字段交给视频页入队（overwriteNote 非空 = 生成时覆写那张已有的卡），并把结果说给用户。
  function mineInTab(fields, overwriteNote) {
    return sendToTab({
      type: 'fushiSubtitleSidePanelMine', fields: fields, cue: currentLookupCue,
      ...(overwriteNote ? { overwriteNote: overwriteNote } : {}),
    }).then(function (response) {
      if (response && response.ok) {
        toast('✓ ' + tr(response.duplicate ? 'mine_already_queued' : 'mine_queued'));
        return true;
      }
      // 页面收到了但写盘失败：如实说「入队失败」，别冒充页面不可用。
      if (response && response.reason === 'persist-failed') {
        toast('✗ ' + tr('mine_enqueue_storage_failed', { error: response.error || '?' }));
        return false;
      }
      toast('✗ ' + tr('mine_failed_page_unavailable'));
      return false;
    });
  }

  // 词典图片仍走 Fushi 本地媒体端点，不依赖宿主页面。没问到（Fushi 没开）时 fetchLookup 在下次查词前再问；
  // 换了连接就丢掉旧连接的凭据重取。
  function ensureDictMedia() {
    if (window.__fushiDictMedia) return;
    sendRuntime({ type: 'dictMediaConfig' }).then(function (response) {
      if (response && response.ok && response.base && response.token) {
        window.__fushiDictMedia = { base: response.base, token: response.token };
        if (typeof fushiRetryDictionaryFont === 'function') fushiRetryDictionaryFont();
      }
    });
  }
  ensureDictMedia();
  try {
    chrome.storage.onChanged.addListener(function (changes, area) {
      if (area !== 'local' || !(changes.host || changes.port || changes.token)) return;
      window.__fushiDictMedia = null;
      ensureDictMedia();
    });
  } catch (_) { /* no chrome.storage: skip */ }

  function toast(message) {
    toastEl.textContent = String(message || '');
    toastEl.classList.add('is-visible');
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { toastEl.classList.remove('is-visible'); }, 2400);
  }

  function queryActiveTab() {
    // 嵌入态只认 SW 背书的那一页；没背书到就不给（宁可空一轮也不去 tabs.query 猜——
    // 页内扩展 iframe 里 currentWindow 解析本就不可靠，那正是当初要问 SW 的原因）。
    if (EMBED) return Promise.resolve(EMBED_TAB_ID != null ? { id: EMBED_TAB_ID } : null);
    return new Promise(function (resolve) {
      chrome.tabs.query({ active: true, currentWindow: true }, function (tabs) {
        try { if (chrome.runtime.lastError) return resolve(null); } catch (_) { return resolve(null); }
        resolve(tabs && tabs[0] || null);
      });
    });
  }

  function sendToTab(message) {
    return new Promise(function (resolve) {
      if (!Number.isInteger(currentTabId)) return resolve(null);
      try {
        // 只问顶层 frame：内嵌 UI frame（asbplayer 对话框，按需注入）里没有视频，抢答会把列表清空。
        chrome.tabs.sendMessage(currentTabId, message, { frameId: 0 }, function (response) {
          try { if (chrome.runtime.lastError) return resolve(null); } catch (_) { return resolve(null); }
          resolve(response || null);
        });
      } catch (_) { resolve(null); }
    });
  }

  function fmtTs(ms) {
    var total = Math.max(0, Math.floor((Number(ms) || 0) / 1000));
    var h = Math.floor(total / 3600);
    var m = Math.floor((total % 3600) / 60);
    var s = total % 60;
    var ss = s < 10 ? '0' + s : String(s);
    if (!h) return m + ':' + ss;
    return h + ':' + (m < 10 ? '0' + m : m) + ':' + ss;
  }

  // 此刻全部有效 cue（startMs <= t < endMs）的下标，升序。轨允许时间重叠（BUG-4719：ASS 两位
  // 说话人同时开口），高亮要覆盖每一条；items 只按 startMs 排序、endMs 无序，从最后一条已开始的
  // cue 往前扫。
  function activeCueIndices(items, timeMs) {
    var lo = 0, hi = items.length - 1, last = -1;
    while (lo <= hi) {
      var mid = (lo + hi) >> 1;
      if (items[mid].startMs <= timeMs) { last = mid; lo = mid + 1; } else { hi = mid - 1; }
    }
    var out = [];
    for (var i = last; i >= 0; i--) {
      if (timeMs < items[i].endMs) out.push(i);
    }
    return out.reverse();
  }
  // 单句口径：有效 cue 里起点最晚的那条，没有返回 -1。
  function cueIndexAt(items, timeMs) {
    var active = activeCueIndices(items, timeMs);
    return active.length ? active[active.length - 1] : -1;
  }

  function metadataSignature(state) {
    return [
      state.videoKey || '', state.secondaryLang || '', state.activeLang || '', Number(state.offsetMs) || 0,
      state.hasVideo ? 1 : 0, state.availability || '',
      (state.tracks || []).map(function (track) {
        return [track.lang, track.signature].join('=');
      }).join('|'),
    ].join('::');
  }

  var trackSig = '~';
  function renderTracks(state) {
    var tracks = Array.isArray(state.tracks) ? state.tracks : [];
    // 每 300ms 刷新都清空重建 option，会把展开中的系统级下拉一次一次销毁——
    // 安卓抽屉里「选轨窗口一直闪烁」就是这么来的（桌面同理）。无变化 = DOM 一律不碰；
    // 指纹含 activeLang，所以切轨后选中值照样落得下去。偏移读数是纯文本，放闸外常刷。
    // 指纹还必须含 pending：懒加载轨从「（选中加载）」变成「（N）」时，
    // 只有它在变（lang/label/signature 都原样）——漏了就永远停在旧标签上。
    var sig = (state.secondaryLang || '') + '\u0004' + (state.activeLang || '') + '\u0003' + tracks.map(function (t) {
      return [t.lang, t.label, t.length, t.signature, t.pending ? 1 : 0, t.failed ? 1 : 0].join('\u0001');
    }).join('\u0002');
    if (sig !== trackSig) {
      trackSig = sig;
      trackEl.textContent = '';
      function trackText(track) {
        return track.label + (track.failed ? tr('sp_track_failed_suffix')
          : track.pending ? tr('sp_track_pending_suffix') : '（' + track.length + '）');
      }
      // 反馈 0RgCNJFQmJ：活动轨取失败时它本来就是选中值，下拉里再点同一项浏览器不发 change，
      // 「重新选择可重试」就落空。失败的活动轨改由一个隐藏、禁用的占位项承担显示（文字照旧是
      // 「xx（加载失败）」），select 的值不再等于这条轨——用户在下拉里选它就是一次真正的 change。
      var failedActive = null;
      tracks.forEach(function (track) {
        if (track.failed && track.lang === state.activeLang) failedActive = track;
      });
      if (failedActive) {
        var placeholder = document.createElement('option');
        placeholder.value = '';
        placeholder.disabled = true;
        placeholder.hidden = true;
        placeholder.textContent = trackText(failedActive);
        trackEl.appendChild(placeholder);
      }
      tracks.forEach(function (track) {
        var option = document.createElement('option');
        option.value = track.lang;
        option.textContent = trackText(track);
        trackEl.appendChild(option);
      });
      if (secondaryEl) {
        secondaryEl.textContent = '';
        var off = document.createElement('option');
        off.value = '';
        off.textContent = tr('sp_secondary_track') + ' · ' + tr('ap_toggle_off');
        secondaryEl.appendChild(off);
        tracks.forEach(function (track) {
          if (track.lang === state.activeLang) return;
          var option = document.createElement('option');
          option.value = track.lang;
          option.textContent = tr('sp_secondary_track') + ' · ' + trackText(track);
          secondaryEl.appendChild(option);
        });
        secondaryEl.hidden = tracks.length < 2;
        secondaryEl.value = state.secondaryLang || '';
      }
      trackEl.hidden = tracks.length === 0;
      trackEl.value = failedActive ? '' : (state.activeLang || '');
      offsetEl.hidden = tracks.length === 0;
    }
    // 正在手填时不打断（state 每秒刷新一次）。
    if (document.activeElement !== offsetValueEl) offsetValueEl.value = formatOffsetSeconds(state.offsetMs);
  }

  // 空列表说什么：站点明确说没有字幕 / 要登录时照实说，其余沿用通用提示。
  function emptyListTextKey(state) {
    if (!state || !state.hasVideo) return 'sp_empty_no_video';
    if (state.availability === 'login') return 'sp_empty_login_required';
    if (state.availability === 'none') return 'sp_empty_site_has_none';
    return 'sp_empty_no_subtitles';
  }

  function renderCues() {
    listEl.textContent = '';
    rows = [];
    currentIndices = [];
    scrollIndex = -1;
    if (!cues.length) {
      var empty = document.createElement('div');
      empty.className = 'empty';
      empty.textContent = tr(emptyListTextKey(currentState));
      listEl.appendChild(empty);
      return;
    }
    var fragment = document.createDocumentFragment();
    cues.forEach(function (cue, index) {
      var row = document.createElement('div');
      row.className = 'subtitle-row';
      row.dataset.index = String(index);
      var timestamp = document.createElement('button');
      timestamp.className = 'timestamp';
      timestamp.type = 'button';
      timestamp.textContent = fmtTs(cue.startMs);
      timestamp.title = tr('sp_row_seek_title');
      timestamp.addEventListener('click', function (event) {
        event.stopPropagation();
        sendToTab({ type: 'fushiSubtitleSidePanelSeek', ms: cue.startMs });
      });
      var text = document.createElement('div');
      text.className = 'subtitle-text';
      // 有振假名就画真正的 <ruby>（读音在正文上方），没有就一个文本节点——与覆盖层共用
      // 同一份渲染，见 ruby-render.js。
      if (typeof window.fushiRenderCueText === 'function') window.fushiRenderCueText(text, cue);
      else text.textContent = cue.text;
      text.title = tr('sp_row_text_title');
      text.addEventListener('click', function (event) {
        // 行内文字单击=查词（asbplayer 同款；8-11 迁原生 Side Panel 时随旧 UI 层一起丢了，
        // 用户报「点击查词不见了，只能 Shift 查」）。拖选/双击形成的选区在场时不查，
        // 保住「双击选择文本」。
        try {
          var clickSel = window.getSelection && window.getSelection();
          if (clickSel && !clickSel.isCollapsed) return;
        } catch (_) {}
        // 文字块占满整行宽度，点文字右侧的空白也落在这里：取到词才算「点文字=查词」并吞掉
        // 这一击；取不到词就让它继续冒泡到 row 的 seek（点空白=跳转到这句），而不是只留下
        // 一条「未识别到可查词文字」——那时用户既查不了词也跳不了。
        var started = lookupAtPointer({
          x: event.clientX, y: event.clientY, cue: cue, index: index, textEl: text,
        }, { explicit: true });
        if (started) event.stopPropagation();
      });
      function rememberPointer(event) {
        lastPointer = {
          x: event.clientX, y: event.clientY, cue: cue, index: index, textEl: text,
        };
        cancelScanDelay();
        if (!shiftHoverLookup || !fushiScanModifierHeld(event, scanModifier)) return;
        // none 模式的扫描延迟：指针停稳到点才扫这次的坐标，期间再动就重新计时。
        var delay = fushiEffectiveScanDelay(scanModifier, scanDelayMs);
        if (delay <= 0) { schedulePointerLookup(lastPointer); return; }
        var pending = lastPointer;
        scanDelayTimer = setTimeout(function () {
          scanDelayTimer = null;
          schedulePointerLookup(pending);
        }, delay);
      }
      text.addEventListener('pointerenter', rememberPointer, { passive: true });
      text.addEventListener('pointermove', rememberPointer, { passive: true });
      text.addEventListener('pointerleave', function () {
        if (lastPointer && lastPointer.textEl === text) { lastPointer = null; cancelScanDelay(); }
      });
      row.addEventListener('click', function (event) {
        if (event.shiftKey) return;
        // 对齐 asbplayer：拖选/双击形成的原生选区属于本行时不跳转，也绝不清选区；
        // 无选区的普通单击才 seek。正文无需等待浏览器的 dblclick 判定窗口。
        try {
          var selection = window.getSelection && window.getSelection();
          var anchorNode = selection && selection.anchorNode;
          var anchorElement = anchorNode && anchorNode.nodeType === Node.ELEMENT_NODE
            ? anchorNode : anchorNode && anchorNode.parentElement;
          if (selection && !selection.isCollapsed && anchorElement && row.contains(anchorElement)) return;
        } catch (_) {}
        sendToTab({ type: 'fushiSubtitleSidePanelSeek', ms: cue.startMs });
      });
      row.appendChild(timestamp);
      row.appendChild(text);
      row.appendChild(cueFavoriteButton(cue));
      rows[index] = row;
      fragment.appendChild(row);
    });
    listEl.appendChild(fragment);
    updateCurrent(currentState && currentState.currentTimeMs);
  }

  // ── 收藏进 Fushi 收藏夹（反馈 KGC1ifR1a3）──
  // 执行端在标签页的 video-favorite.js（它知道页面地址 / 标题，并持有收藏状态缓存）；这里只画
  // ☆/★ 并经 tab 消息转发点击。身份口径与它同一个 cueKey（起点毫秒 + 文本）。
  function favoriteCueKey(cue) {
    var mod = window.FUSHI_VIDEO_FAVORITE;
    return mod && typeof mod.cueKey === 'function' ? mod.cueKey(cue.text, cue.startMs) : '';
  }
  function paintCueFavorite(button, on) {
    button.classList.toggle('is-favorited', on);
    button.setAttribute('aria-pressed', on ? 'true' : 'false');
    var label = tr(on ? 'sp_fav_line_remove_title' : 'sp_fav_line_add_title');
    button.title = label;
    button.setAttribute('aria-label', label);
    button.textContent = '';
    var glyph = typeof window.fushiIcon === 'function' ? window.fushiIcon(on ? 'star_fill' : 'star', { size: 18 }) : null;
    if (glyph) button.appendChild(glyph);
    else button.textContent = on ? '★' : '☆';
  }
  function cueFavoriteButton(cue) {
    var button = document.createElement('button');
    button.type = 'button';
    button.className = 'cue-fav';
    button.dataset.favKey = favoriteCueKey(cue);
    paintCueFavorite(button, !!favoriteKeys[button.dataset.favKey]);
    button.addEventListener('click', function (event) {
      event.stopPropagation(); // 不触发整行的 seek
      sendToTab({
        type: 'fushiVideoFavoriteToggleCue',
        cue: { text: cue.text, startMs: cue.startMs, endMs: cue.endMs },
      }).then(function (response) {
        if (response && response.ok) applyFavorites(response.favorites, true);
      });
    });
    return button;
  }
  function applyFavorites(snapshot, force) {
    if (!snapshot || typeof snapshot !== 'object') return;
    if (!force && snapshot.rev === favoriteRev) return;
    favoriteRev = snapshot.rev;
    favoriteKeys = Object.create(null);
    var keys = Array.isArray(snapshot.keys) ? snapshot.keys : [];
    for (var i = 0; i < keys.length; i++) favoriteKeys[keys[i]] = true;
    favoriteVideo = snapshot.video === true;
    for (var r = 0; r < rows.length; r++) {
      var button = rows[r] && typeof rows[r].querySelector === 'function' ? rows[r].querySelector('.cue-fav') : null;
      if (button) paintCueFavorite(button, !!favoriteKeys[button.dataset.favKey]);
    }
    paintVideoFavorite();
  }
  function paintVideoFavorite() {
    if (!favVideoButton) return;
    favVideoButton.classList.toggle('is-on', favoriteVideo);
    favVideoButton.setAttribute('aria-pressed', favoriteVideo ? 'true' : 'false');
    var label = tr(favoriteVideo ? 'sp_fav_video_remove_title' : 'sp_fav_video_title');
    favVideoButton.title = label;
    favVideoButton.setAttribute('aria-label', label);
    var slot = favVideoButton.querySelector('.msr-slot') || favVideoButton;
    var glyph = typeof window.fushiIcon === 'function' ? window.fushiIcon(favoriteVideo ? 'star_fill' : 'star', { size: 20 }) : null;
    if (glyph) { slot.textContent = ''; slot.appendChild(glyph); }
  }
  if (favVideoButton) {
    favVideoButton.addEventListener('click', function () {
      sendToTab({ type: 'fushiVideoFavoriteToggleVideo' }).then(function (response) {
        if (response && response.ok) applyFavorites(response.favorites, true);
      });
    });
  }

  // 高亮只属于正在显示的字幕；列表定位还需覆盖字幕间隙、片头和片尾。
  function nearestCueIndex(items, timeMs) {
    var active = cueIndexAt(items, timeMs);
    if (active >= 0 || !items.length) return active;
    var lo = 0, hi = items.length;
    while (lo < hi) {
      var mid = (lo + hi) >> 1;
      if (items[mid].startMs <= timeMs) lo = mid + 1;
      else hi = mid;
    }
    if (lo === 0) return 0;
    if (lo === items.length) return lo - 1;
    return timeMs - items[lo - 1].endMs <= items[lo].startMs - timeMs ? lo - 1 : lo;
  }

  function updateCurrent(timeMs) {
    // 初始取轨可能先于播放状态到达，不能把尚未知的时间当作 0 消耗首次定位。
    if (!cues.length || typeof timeMs !== 'number' || !Number.isFinite(timeMs)) return;
    var next = activeCueIndices(cues, timeMs);
    if (next.join(',') !== currentIndices.join(',')) {
      currentIndices.forEach(function (i) {
        if (rows[i] && next.indexOf(i) < 0) rows[i].classList.remove('is-current');
      });
      next.forEach(function (i) { if (rows[i]) rows[i].classList.add('is-current'); });
      currentIndices = next;
    }
    var nearest = nearestCueIndex(cues, timeMs);
    if (autoScroll && nearest !== scrollIndex && rows[nearest]) {
      var behavior = scrollIndex < 0 ? 'instant' : 'smooth';
      scrollIndex = nearest;
      try { rows[nearest].scrollIntoView({ block: 'center', behavior: behavior }); }
      catch (_) { rows[nearest].scrollIntoView(); }
    }
  }

  function applyState(state, includesCues) {
    currentState = state;
    if (includesCues) favoriteRev = -1; // 行重建后按最新快照重画一遍星

    statusEl.textContent = tr(state.hasVideo
      ? ((state.tracks || []).length ? 'sp_status_connected' : 'sp_status_waiting_subtitles')
      : 'sp_status_no_video');
    renderTracks(state);
    if (includesCues) {
      cues = Array.isArray(state.cues) ? state.cues : [];
      renderCues();
    } else {
      updateCurrent(state.currentTimeMs);
    }
    applyFavorites(state.favorites, false);
  }

  async function refresh(forceCues) {
    if (embedPaused) return; // 抽屉收起：不空转消息，resume 时立即补一次全量
    if (refreshBusy) return;
    refreshBusy = true;
    try {
      var tab = await queryActiveTab();
      if (!tab || !Number.isInteger(tab.id)) {
        currentTabId = null;
        statusEl.textContent = tr('sp_status_no_tab');
        return;
      }
      if (currentTabId !== tab.id) {
        currentTabId = tab.id;
        stateSignature = '';
        forceCues = true;
      }
      var state = await sendToTab({
        type: 'fushiSubtitleSidePanelState',
        includeCues: forceCues === true,
      });
      if (!state || !state.ok) {
        statusEl.textContent = tr('sp_status_not_connected');
        if (stateSignature !== 'offline') {
          stateSignature = 'offline'; cues = []; currentState = null; renderCues();
        }
        return;
      }
      var signature = metadataSignature(state);
      if (!forceCues && signature !== stateSignature) {
        state = await sendToTab({ type: 'fushiSubtitleSidePanelState', includeCues: true });
        if (!state || !state.ok) return;
        signature = metadataSignature(state);
        forceCues = true;
      }
      stateSignature = signature;
      applyState(state, forceCues === true);
    } finally {
      refreshBusy = false;
    }
  }

  if (secondaryEl) secondaryEl.addEventListener('change', async function () {
    var state = await sendToTab({ type: 'fushiSubtitleSidePanelSelectTrack', secondary: true, lang: secondaryEl.value });
    if (state && state.ok) {
      stateSignature = metadataSignature(state);
      applyState(state, true);
    }
  });

  trackEl.addEventListener('change', async function () {
    if (!trackEl.value) return; // 失败轨的占位项（禁用）不是可选的轨
    var state = await sendToTab({ type: 'fushiSubtitleSidePanelSelectTrack', lang: trackEl.value });
    if (state && state.ok) {
      stateSignature = metadataSignature(state);
      applyState(state, true);
    }
  });

  offsetEl.addEventListener('click', async function (event) {
    var button = event.target.closest('button[data-offset]');
    if (!button) return;
    var state = await sendToTab({
      type: 'fushiSubtitleSidePanelOffset',
      deltaMs: Number(button.dataset.offset) || 0,
    });
    if (state && state.ok) { stateSignature = metadataSignature(state); applyState(state, true); }
  });

  // 手填偏移（用户群 10-09）：输入秒数回车 = 绝对偏移，0 = 复位；解析规则与播放器菜单
  // （player-controls.js parseOffsetSeconds）一致，守卫 side-panel-offset-input.test.js 交叉比对。
  function formatOffsetSeconds(ms) {
    var n = Number(ms);
    if (!isFinite(n) || n === 0) return '0';
    var sec = Math.round(n / 10) / 100;
    // |偏移| < 5ms 舍入到 0（含 -0）：显示 '0'，不能落到负号分支变成 '-0'。
    if (sec === 0) return '0';
    return (sec > 0 ? '+' : '-') + String(Math.abs(sec));
  }
  function parseOffsetSeconds(text) {
    var t = String(text == null ? '' : text).trim()
      .replace(/[−－–]/g, '-').replace(/＋/g, '+').replace(/[，,]/g, '.').replace(/\s*(s|秒)$/i, '');
    if (!/^[+-]?(\d+(\.\d*)?|\.\d+)$/.test(t)) return null;
    var ms = Math.round(parseFloat(t) * 1000);
    if (!isFinite(ms) || Math.abs(ms) > 3600 * 1000) return null;
    return ms;
  }
  async function commitOffsetInput() {
    var ms = parseOffsetSeconds(offsetValueEl.value);
    if (ms === null) {
      offsetValueEl.value = formatOffsetSeconds(currentState ? currentState.offsetMs : 0);
      return;
    }
    var state = await sendToTab({ type: 'fushiSubtitleSidePanelOffset', absoluteMs: ms });
    if (state && state.ok) { stateSignature = metadataSignature(state); applyState(state, true); }
    offsetValueEl.value = formatOffsetSeconds(state && state.ok ? state.offsetMs : ms);
  }
  // 回车 = 失焦提交（失焦触发 change）；文本框不在 <form> 里，回车 / Esc 本就没有默认动作。
  offsetValueEl.addEventListener('keydown', function (event) {
    if (event.key === 'Enter') offsetValueEl.blur();
    else if (event.key === 'Escape') {
      offsetValueEl.value = formatOffsetSeconds(currentState ? currentState.offsetMs : 0);
      offsetValueEl.blur();
    }
  });
  offsetValueEl.addEventListener('change', commitOffsetInput);
  offsetValueEl.addEventListener('focus', function () { try { offsetValueEl.select(); } catch (_) {} });

  document.getElementById('offset-reset').addEventListener('click', async function () {
    var state = await sendToTab({ type: 'fushiSubtitleSidePanelOffset', reset: true });
    if (state && state.ok) { stateSignature = metadataSignature(state); applyState(state, true); }
  });

  // ── 自动对轴 / 波形对轴（反馈 0wkJImhZUp）──────────────────────────────────
  // 听声音、算偏移都在页面里的 subtitle-align.js（只有它拿得到 <video>）；这里只画与发命令。
  // 偏移仍走既有 fushiSubtitleSidePanelOffset（与 ±0.1 按钮、手填秒数同一份 trackOffsets）。
  var alignAutoButton = document.getElementById('align-auto');
  var alignWaveButton = document.getElementById('align-wave');
  var alignPaneEl = document.getElementById('align-pane');
  var alignCanvas = document.getElementById('align-canvas');
  var alignStatusEl = document.getElementById('align-status');
  var ALIGN_ERROR_KEYS = {
    unsupported: 'align_err_unsupported',
    'cross-origin': 'align_err_cross_origin',
    silent: 'align_err_silent',
    'needs-gesture': 'align_err_needs_gesture',
  };
  // span：画布横跨的媒体时长（滚轮缩放 4–40 秒）；state：最近一次 fushiSubtitleAlignState 回应，
  // at：收到它的 performance.now()（播放中按倍速外推播放头，画面不跟着 300ms 轮询一跳一跳）。
  var wave = { open: false, span: 12000, state: null, at: 0, drag: null, raf: 0, polling: false };
  var ALIGN_SPAN_RANGE = [4000, 40000];

  function waveNowMs() {
    var s = wave.state;
    if (!s) return currentState ? Number(currentState.currentTimeMs) || 0 : 0;
    var t = Number(s.currentTimeMs) || 0;
    if (!s.paused) t += (performance.now() - wave.at) * (Number(s.rate) || 1);
    return t;
  }

  // 状态 → 波形下方那行字：错误态如实说读不到声音的原因；在听 / 待算时报还差几秒。
  function alignStatusText(s) {
    if (!s) return { text: '', error: false };
    var errKey = ALIGN_ERROR_KEYS[s.status];
    if (errKey) return { text: tr(errKey), error: true };
    var heardMs = Number(s.heardMs) || 0;
    if (s.pending || s.inflight) {
      var left = Math.max(0, Math.ceil(((Number(s.needMs) || 0) - heardMs) / 1000));
      return { text: tr('align_toast_listening', { seconds: String(left) }), error: false };
    }
    if (!(heardMs > 0)) return { text: tr('align_status_idle'), error: false };
    return { text: tr('align_status_heard', { seconds: String(Math.floor(heardMs / 1000)) }), error: false };
  }

  function cssVar(name, fallback) {
    try {
      var v = getComputedStyle(document.documentElement).getPropertyValue(name).trim();
      return v || fallback;
    } catch (_) { return fallback; }
  }

  function drawWave() {
    var c = alignCanvas;
    if (!c || !wave.open || typeof c.getContext !== 'function') return;
    var w = c.clientWidth, h = c.clientHeight;
    if (!w || !h) return;
    var dpr = window.devicePixelRatio || 1;
    if (c.width !== Math.round(w * dpr) || c.height !== Math.round(h * dpr)) {
      c.width = Math.round(w * dpr);
      c.height = Math.round(h * dpr);
    }
    var g2 = c.getContext('2d');
    if (!g2) return;
    g2.setTransform(dpr, 0, 0, dpr, 0, 0);
    g2.clearRect(0, 0, w, h);
    var accent = cssVar('--fushi-primary', '#386a20');
    var muted = cssVar('--fushi-muted', '#6f7a6b');
    var ink = cssVar('--fushi-text', '#1a1c18');
    var now = waveNowMs();
    var from = now - wave.span / 2;
    var pxPerMs = w / wave.span;
    var waveH = Math.round(h * 0.6);
    var laneTop = waveH + 4;
    var laneH = h - laneTop - 6;
    var deltaMs = wave.drag ? wave.drag.deltaMs : 0;

    // 音量柱：可见范围内按 [min, max] dB 归一（与 app 波形视图一样抹平整体响度差；下限夹在 -70dB，
    // 静音段不会被拉成满格噪声）。没听过的格不画，只留一条虚线基线。
    var s = wave.state;
    g2.strokeStyle = muted;
    g2.globalAlpha = 0.35;
    g2.setLineDash([2, 4]);
    g2.beginPath(); g2.moveTo(0, waveH / 2); g2.lineTo(w, waveH / 2); g2.stroke();
    g2.setLineDash([]);
    g2.globalAlpha = 1;
    if (s && Array.isArray(s.peaks) && s.peaks.length) {
      var lo = Infinity, hi = -Infinity, i, v, t;
      for (i = 0; i < s.peaks.length; i++) {
        v = s.peaks[i];
        if (v === null || v === undefined) continue;
        t = s.fromMs + i * s.binMs;
        if (t + s.binMs < from || t > from + wave.span) continue;
        if (v < lo) lo = v;
        if (v > hi) hi = v;
      }
      if (lo < -70) lo = -70;
      if (hi - lo < 6) hi = lo + 6;
      var barW = Math.max(1, s.binMs * pxPerMs - 0.6);
      g2.fillStyle = muted;
      for (i = 0; i < s.peaks.length; i++) {
        v = s.peaks[i];
        if (v === null || v === undefined) continue;
        t = s.fromMs + i * s.binMs;
        var x = (t - from) * pxPerMs;
        if (x + barW < 0 || x > w) continue;
        var norm = Math.max(0, Math.min(1, (v - lo) / (hi - lo)));
        var bh = Math.max(1, norm * (waveH - 8));
        g2.fillRect(x, waveH / 2 - bh / 2, barW, bh);
      }
    }

    // 字幕条（已套当前偏移；拖动中再加拖动量）：下方轨道画实条 + 文字，上方波形区画淡色投影，
    // 一眼看出「说话处」和「字幕出现处」差多少。
    g2.font = '11px system-ui, sans-serif';
    g2.textBaseline = 'middle';
    for (var k = 0; k < cues.length; k++) {
      var cue = cues[k];
      var cs = cue.startMs + deltaMs, ce = cue.endMs + deltaMs;
      if (ce < from || cs > from + wave.span) continue;
      var x0 = (cs - from) * pxPerMs, x1 = (ce - from) * pxPerMs;
      g2.fillStyle = accent;
      g2.globalAlpha = 0.12;
      g2.fillRect(x0, 2, Math.max(1, x1 - x0), waveH - 4);
      g2.globalAlpha = wave.drag ? 0.5 : 0.32;
      g2.fillRect(x0, laneTop, Math.max(2, x1 - x0), laneH);
      g2.globalAlpha = 1;
      g2.strokeStyle = accent;
      g2.strokeRect(x0 + 0.5, laneTop + 0.5, Math.max(1, x1 - x0 - 1), laneH - 1);
      if (x1 - x0 > 24) {
        g2.save();
        g2.beginPath(); g2.rect(x0 + 3, laneTop, x1 - x0 - 6, laneH); g2.clip();
        g2.fillStyle = ink;
        g2.fillText(String(cue.text || '').replace(/\s+/g, ' '), x0 + 4, laneTop + laneH / 2);
        g2.restore();
      }
    }

    // 播放头（画布正中）。
    g2.strokeStyle = ink;
    g2.lineWidth = 1.5;
    g2.beginPath(); g2.moveTo(w / 2, 0); g2.lineTo(w / 2, h); g2.stroke();
    g2.lineWidth = 1;
  }

  function waveLoop() {
    wave.raf = 0;
    if (!wave.open) return;
    drawWave();
    wave.raf = requestAnimationFrame(waveLoop);
  }

  async function pollWave() {
    if (!wave.open || wave.polling) return;
    wave.polling = true;
    try {
      var now = waveNowMs();
      // 两侧各多要两秒：外推播放头的那几百毫秒里画面边缘不会空一截。
      var s = await sendToTab({
        type: 'fushiSubtitleAlignState',
        listen: true,
        fromMs: Math.max(0, now - wave.span / 2 - 2000),
        toMs: now + wave.span / 2 + 2000,
      });
      if (!wave.open) return;
      if (s && s.ok) {
        wave.state = s;
        wave.at = performance.now();
      }
      var line = alignStatusText(s && s.ok ? s : null);
      alignStatusEl.textContent = line.text;
      alignStatusEl.classList.toggle('is-error', line.error);
      alignAutoButton.classList.toggle('is-busy', !!(s && (s.pending || s.inflight)));
      var off = currentState ? Number(currentState.offsetMs) || 0 : 0;
      alignCanvas.setAttribute('aria-valuenow', String(Math.round(off / 100) / 10));
      alignCanvas.setAttribute('aria-valuetext', formatOffsetSeconds(off) + 's');
    } finally {
      wave.polling = false;
    }
  }

  function setWaveOpen(open) {
    wave.open = !!open;
    alignPaneEl.hidden = !wave.open;
    alignWaveButton.classList.toggle('is-on', wave.open);
    alignWaveButton.setAttribute('aria-pressed', wave.open ? 'true' : 'false');
    if (wave.open) {
      pollWave();
      if (!wave.raf) wave.raf = requestAnimationFrame(waveLoop);
    } else {
      if (wave.raf) { cancelAnimationFrame(wave.raf); wave.raf = 0; }
      wave.drag = null;
      // 关掉波形：告诉页面不必为它继续听（有待算的自动对轴时页面会听完再停）。
      sendToTab({ type: 'fushiSubtitleAlignStop' });
    }
  }

  alignWaveButton.addEventListener('click', function () { setWaveOpen(!wave.open); });

  alignAutoButton.addEventListener('click', async function () {
    alignAutoButton.classList.add('is-busy');
    var r = await sendToTab({ type: 'fushiSubtitleAlignAuto' });
    if (!r) { alignAutoButton.classList.remove('is-busy'); toast(tr('sp_status_not_connected')); return; }
    if (!r.pending) alignAutoButton.classList.remove('is-busy');
    // 结果（含「再听 N 秒」）由页面 toast；这里立刻刷一次，偏移读数与字幕条跟上。
    refresh(false);
  });

  async function commitWaveOffset(absoluteMs) {
    var state = await sendToTab({ type: 'fushiSubtitleSidePanelOffset', absoluteMs: absoluteMs });
    if (state && state.ok) { stateSignature = metadataSignature(state); applyState(state, true); }
  }

  // 拖字幕条：横向位移按当前缩放折成毫秒（10ms 取整），松手按「拖之前的偏移 + 拖动量」写绝对值。
  alignCanvas.addEventListener('pointerdown', function (event) {
    if (event.button !== 0 || !currentState || !cues.length) return;
    var w = alignCanvas.clientWidth || 1;
    wave.drag = {
      id: event.pointerId,
      x0: event.clientX,
      msPerPx: wave.span / w,
      base: Number(currentState.offsetMs) || 0,
      deltaMs: 0,
    };
    alignCanvas.classList.add('is-dragging');
    try { alignCanvas.setPointerCapture(event.pointerId); } catch (_) {}
  });
  alignCanvas.addEventListener('pointermove', function (event) {
    if (!wave.drag || event.pointerId !== wave.drag.id) return;
    wave.drag.deltaMs = Math.round((event.clientX - wave.drag.x0) * wave.drag.msPerPx / 10) * 10;
  });
  function endWaveDrag(event, commit) {
    if (!wave.drag || event.pointerId !== wave.drag.id) return;
    var d = wave.drag;
    wave.drag = null;
    alignCanvas.classList.remove('is-dragging');
    try { alignCanvas.releasePointerCapture(event.pointerId); } catch (_) {}
    if (commit && d.deltaMs !== 0) {
      // 先把本地字幕条挪过去，免得等回应的那一帧弹回原位再跳过来。
      cues = cues.map(function (c) {
        return { startMs: c.startMs + d.deltaMs, endMs: c.endMs + d.deltaMs, text: c.text };
      });
      commitWaveOffset(d.base + d.deltaMs);
    }
  }
  alignCanvas.addEventListener('pointerup', function (event) { endWaveDrag(event, true); });
  alignCanvas.addEventListener('pointercancel', function (event) { endWaveDrag(event, false); });
  // 方向键：每次 0.1 秒（Shift 0.5 秒），与偏移行按钮同一条消息。画布在不滚动的头部里，
  // 方向键 / 滚轮没有要拦的默认滚动；拖动的选区与触屏手势由 CSS（touch-action / user-select）挡住。
  alignCanvas.addEventListener('keydown', async function (event) {
    var step = event.shiftKey ? 500 : 100;
    var delta = event.key === 'ArrowLeft' ? -step : (event.key === 'ArrowRight' ? step : 0);
    if (!delta) return;
    var state = await sendToTab({ type: 'fushiSubtitleSidePanelOffset', deltaMs: delta });
    if (state && state.ok) { stateSignature = metadataSignature(state); applyState(state, true); }
  });
  // 滚轮缩放时间窗（向上放大看细节、向下缩小看全局）。
  alignCanvas.addEventListener('wheel', function (event) {
    if (!event.deltaY) return;
    var next = wave.span * (event.deltaY > 0 ? 1.25 : 0.8);
    wave.span = Math.max(ALIGN_SPAN_RANGE[0], Math.min(ALIGN_SPAN_RANGE[1], next));
  }, { passive: true });

  document.getElementById('load').addEventListener('click', function () { fileEl.click(); });
  fileEl.addEventListener('change', async function () {
    var files = Array.from(fileEl.files || []);
    for (var i = 0; i < files.length; i++) {
      var file = files[i];
      if (file.size > 8 * 1024 * 1024) { toast(tr('subtitle_file_too_large')); continue; }
      var content = await file.text();
      var parsed = await new Promise(function (resolve) {
        chrome.runtime.sendMessage(
          { type: 'parseSubtitle', filename: file.name, content: content },
          function (response) {
            try { if (chrome.runtime.lastError) return resolve(null); } catch (_) { return resolve(null); }
            resolve(response || null);
          },
        );
      });
      if (!parsed || !parsed.ok || !parsed.data || !Array.isArray(parsed.data.cues)) {
        toast(window.FUSHI_CONNECTION.remoteFailureText(parsed, tr('subtitle_parse_failed_app')));
        continue;
      }
      var state = await sendToTab({
        type: 'fushiSubtitleSidePanelInstallTrack',
        filename: file.name,
        cues: parsed.data.cues,
      });
      if (state && state.ok) {
        stateSignature = metadataSignature(state);
        applyState(state, true);
        toast(tr('subtitle_external_loaded', { n: parsed.data.cues.length }));
      }
    }
    fileEl.value = '';
  });

  // ── 查字幕（asb 式云端字幕）：搜索框 → server /api/subtitle/search → 点候选下载解析 →
  // 复用外挂字幕的 InstallTrack 落地（与本地文件同一条轨/偏移/覆盖层链路）。
  //
  // 来源不再写死 Jimaku：server 那边扇出**用户在 app 里配好的全部在线字幕来源**
  // （Jimaku / OpenSubtitles / AJATT），与视频页的「找字幕」看到同一批。AJATT 零配置，
  // 所以没填任何 key 的用户在这里也有结果——此前他们点开只会看到「请先填 API key」。
  var subsRowEl = document.getElementById('subs-row');
  var subsQueryEl = document.getElementById('subs-query');
  var subsEpEl = document.getElementById('subs-ep');
  var subsResultsEl = document.getElementById('subs-results');
  // 来源展示名：server 下发的是 provider id，列表里要让用户一眼看出这条来自哪家
  // （同一部作品三家都可能有，质量与语言差别很大）。未知 id 原样显示，不吞。
  var SUBTITLE_PROVIDER_LABELS = {
    jimaku: 'Jimaku',
    opensubtitles: 'OpenSubtitles',
    subdl: 'SubDL',
    ajatt: 'AJATT',
  };
  function providerLabel(id) {
    if (!id) return '';
    return SUBTITLE_PROVIDER_LABELS[id] || String(id);
  }
  function subsErrorText(data, response) {
    var error = data && data.error;
    if (error === 'no-provider') return tr('subs_err_no_provider');
    // 旧版 app（还只有 jimaku 端点）会回这个码。
    if (error === 'no-api-key') return tr('subs_err_no_api_key');
    if (error === 'unauthorized') return tr('subs_err_unauthorized');
    if (error === 'rate-limited') return tr('subs_err_rate_limited');
    if (error === 'missing-query') return tr('subs_err_missing_query');
    if (!response || response.ok !== true) {
      return window.FUSHI_CONNECTION.remoteFailureText(response, tr('subs_err_search_failed'));
    }
    return tr('subs_err_unavailable');
  }
  // 部分来源挂了但另一些答了：结果照出，同时说清楚少了谁——把它们混成一个「没找到」，
  // 用户只会一遍遍换搜索词（app 内「找字幕」也是这么处理的）。
  function failedProviderNames(data) {
    var failures = data && Array.isArray(data.failures) ? data.failures : [];
    var names = [];
    failures.forEach(function (failure) {
      var name = providerLabel(failure && failure.provider);
      if (name && names.indexOf(name) < 0) names.push(name);
    });
    return names;
  }
  async function subsInstall(candidate) {
    toast(tr('subs_downloading', { name: candidate.fileName }));
    var response = await sendRuntime({ type: 'subtitleFetch', handle: candidate.handle });
    var data = response && response.data;
    if (!response || response.ok !== true || !data || data.ok !== true ||
        !Array.isArray(data.cues) || !data.cues.length) {
      toast(data && data.error === 'unknown-handle'
        ? tr('subs_err_stale_candidate')
        : (data && data.error === 'unsupported' ? tr('subs_err_unsupported') : subsErrorText(data, response)));
      return;
    }
    var state = await sendToTab({
      type: 'fushiSubtitleSidePanelInstallTrack',
      filename: data.filename || candidate.fileName,
      cues: data.cues,
    });
    if (state && state.ok) {
      stateSignature = metadataSignature(state);
      applyState(state, true);
      subsResultsEl.hidden = true;
      subsResultsEl.textContent = '';
      var providerName = providerLabel(data.provider || candidate.provider);
      toast(tr('subs_loaded', { provider: providerName ? providerName + ' ' : '', n: data.cues.length }));
    }
  }
  // 查字幕的结果提示（无结果 / 只列了前 N 条）：语义 info 色块 + 左侧图标，与工具栏菜单 / 设置页的
  // 提示条同一套 .fushi-notice（material.css「语义 tonal 色块」）。
  function subsNotice(text) {
    var notice = document.createElement('div');
    notice.className = 'subs-empty fushi-notice';
    notice.setAttribute('data-tone', 'info');
    notice.setAttribute('role', 'status');
    var glyph = typeof window.fushiIcon === 'function' ? window.fushiIcon('info', { size: 20 }) : null;
    if (glyph) {
      var slot = document.createElement('span');
      slot.className = 'msr-slot';
      slot.setAttribute('aria-hidden', 'true');
      slot.appendChild(glyph);
      notice.appendChild(slot);
    }
    var copy = document.createElement('span');
    copy.textContent = text;
    notice.appendChild(copy);
    return notice;
  }
  // 结果文件名里的集号（反馈 auJaOKXl3W：超长番名把「- 01」挤出可视区，用户分不清哪条是哪集）。
  // 认 ` - 01`、`[01]`、`E01` / `EP01` / `S01E01`、`第1話/集/话`、`#01`；返回 {episode, index}
  // （index = 集号标记在原串里的起点，供中段省略保住它及其后的 [WebRip 1080p] 等关键信息）。
  function findSubsEpisode(name) {
    var text = String(name == null ? '' : name);
    var patterns = [
      /[\s_]-[\s_]*(\d{1,4}(?:\.\d)?)(?:v\d)?(?=[\s_\[\(.]|$)/,
      /S\d{1,2}[\s_.]*E[Pp]?(\d{1,4})/i,
      /(?:^|[\s_.\[\(])EP?[\s_.]?(\d{1,4})(?=[\s_\]\).v]|$)/i,
      /第\s*(\d{1,4})\s*[話话集回]/,
      /\[(\d{1,4})(?:v\d)?\]/,
      /#(\d{1,4})(?!\d)/,
    ];
    for (var i = 0; i < patterns.length; i++) {
      var m = patterns[i].exec(text);
      if (m) return { episode: String(Number(m[1])), index: m.index };
    }
    return null;
  }
  // 超长文件名做中段省略：保留开头（字幕组 + 番名起头）与集号起的整段尾巴，中间用 … 代替。
  // 认不出集号时保留末尾 24 个字符（扩展名 + 版本标签通常在那）。完整名放 title 提示里。
  function compactSubsName(name, maxChars) {
    var text = String(name == null ? '' : name);
    var limit = maxChars > 0 ? maxChars : 72;
    if (text.length <= limit) return text;
    var hit = findSubsEpisode(text);
    var tailStart = hit ? hit.index : text.length - 24;
    var tail = text.slice(tailStart);
    var headLen = Math.max(12, limit - tail.length - 1);
    if (headLen >= tailStart) return text;
    return text.slice(0, headLen).replace(/[\s_.\-]+$/, '') + '…' + tail;
  }
  function renderSubsResults(candidates, truncated) {
    subsResultsEl.textContent = '';
    if (!candidates.length) {
      subsResultsEl.appendChild(subsNotice(tr('subs_no_results')));
      subsResultsEl.hidden = false;
      return;
    }
    candidates.forEach(function (candidate) {
      var row = document.createElement('button');
      row.type = 'button';
      row.className = 'subs-item';
      var name = document.createElement('span');
      name.className = 'subs-item-name';
      name.textContent = compactSubsName(candidate.fileName, 72);
      row.title = String(candidate.fileName || '');
      var meta = document.createElement('span');
      meta.className = 'subs-item-meta';
      // 集号放在 meta 行最前、单独成块（不随番名换行 / 省略被挤掉）：来源给了用来源的，
      // 没给就从文件名里认。
      var hit = candidate.episode != null ? null : findSubsEpisode(candidate.fileName);
      var episode = candidate.episode != null ? candidate.episode : (hit ? hit.episode : null);
      if (episode != null) {
        var ep = document.createElement('span');
        ep.className = 'subs-item-ep';
        ep.textContent = tr('subs_episode_label', { n: episode });
        row.appendChild(ep);
      }
      var parts = [];
      var label = providerLabel(candidate.provider);
      if (label) parts.push(label);
      if (candidate.entryName) parts.push(candidate.entryName);
      if (candidate.language) parts.push(candidate.language);
      // 机翻档与人工档并排时质量差一个数量级，来源既然标了就得显示出来。
      if (candidate.aiTranslated === true) parts.push(tr('subs_machine_translated'));
      meta.textContent = parts.join(' · ');
      row.appendChild(name);
      row.appendChild(meta);
      row.addEventListener('click', function () { subsInstall(candidate); });
      subsResultsEl.appendChild(row);
    });
    if (truncated) subsResultsEl.appendChild(subsNotice(tr('subs_truncated')));
    subsResultsEl.hidden = false;
  }
  var subsSearching = false;
  async function subsSearch() {
    if (subsSearching) return;
    var query = String(subsQueryEl.value || '').trim();
    if (!query) { toast(tr('subs_err_missing_query')); return; }
    var episode = parseInt(subsEpEl.value, 10);
    subsSearching = true;
    toast(tr('subs_searching'));
    try {
      var response = await sendRuntime({
        type: 'subtitleSearch',
        query: query,
        ...(Number.isInteger(episode) && episode > 0 ? { episode: episode } : {}),
      });
      var data = response && response.data;
      if (!response || response.ok !== true || !data || data.ok !== true) {
        toast(subsErrorText(data, response));
        return;
      }
      renderSubsResults(Array.isArray(data.candidates) ? data.candidates : [],
        data.truncated === true);
      var failed = failedProviderNames(data);
      if (failed.length) toast(tr('subs_partial_failures', { names: failed.join(', ') }));
    } finally {
      subsSearching = false;
    }
  }
  document.getElementById('subs').addEventListener('click', function () {
    var show = subsRowEl.hidden;
    subsRowEl.hidden = !show;
    if (!show) { subsResultsEl.hidden = true; return; }
    // 预填当前标签页标题（长显示名命中率低，用户可改成日文原名——placeholder 已提示）。
    if (!subsQueryEl.value && currentTabId != null) {
      try {
        chrome.tabs.get(currentTabId, function (tab) {
          try { if (chrome.runtime.lastError) return; } catch (_) { return; }
          if (tab && tab.title && !subsQueryEl.value) subsQueryEl.value = tab.title;
        });
      } catch (_) {}
    }
    subsQueryEl.focus();
  });
  document.getElementById('subs-go').addEventListener('click', function () { subsSearch(); });
  subsQueryEl.addEventListener('keydown', function (event) {
    if (event.key === 'Enter') subsSearch();
  });

  document.getElementById('smaller').addEventListener('click', function () {
    fontStep = Math.max(0, fontStep - 1);
    document.documentElement.style.setProperty('--subtitle-scale', String(FONT_STEPS[fontStep]));
  });
  document.getElementById('larger').addEventListener('click', function () {
    fontStep = Math.min(FONT_STEPS.length - 1, fontStep + 1);
    document.documentElement.style.setProperty('--subtitle-scale', String(FONT_STEPS[fontStep]));
  });
  autoButton.addEventListener('click', function () {
    autoScroll = !autoScroll;
    autoButton.classList.toggle('is-on', autoScroll);
    autoButton.setAttribute('aria-pressed', autoScroll ? 'true' : 'false');
    if (autoScroll) { scrollIndex = -1; updateCurrent(currentState && currentState.currentTimeMs); }
  });
  document.getElementById('settings').addEventListener('click', function () {
    chrome.runtime.openOptionsPage();
  });
  document.addEventListener('keydown', function (event) {
    if (event.key === 'Escape') {
      closeLookup();
      closePageLookup();
      return;
    }
    // Yomitan 的 modifier-on-keydown 路径：指针已经停在词上时，按下 Shift 就用最后
    // 一次 pointer 坐标立即查，不要求用户再晃动鼠标，也不 preventDefault。
    if (lastPointer && shiftHoverLookup && fushiScanModifierKeydown(event, scanModifier)) {
      lookupAtPointer(lastPointer, { explicit: true, announceMissing: true });
    }
  }, true);
  document.addEventListener('keyup', function (event) {
    if (fushiScanModifierKeyup(event, scanModifier)) activeScanKey = '';
  }, true);
  document.addEventListener('mousedown', function (event) {
    // 按着触发键点下去是在继续扫词，不关面板（none 模式无键可按，照常关）。
    var scanKeyDown = scanModifier !== 'none' && fushiScanModifierHeld(event, scanModifier);
    if (!scanKeyDown && !lookupPaneEl.hidden &&
        event.target !== lookupPaneEl && !lookupPaneEl.contains(event.target)) {
      closeLookup();
    }
  });
  // 「popup 不好关」的补齐三路：①content.js 在用户手动播放视频时反向推送 dismiss（页面弹窗
  // 与本面板一起关）；②焦点离开 Side Panel（点回网页/播放器）即关；③滚动字幕列表（锚点行
  // 已滚走，浮窗不该原地留着）即关。均幂等，重复触发无副作用。
  try {
    chrome.runtime.onMessage.addListener(function (msg) {
      if (!msg || typeof msg.type !== 'string') return;
      if (msg.type === 'fushiLookupDismiss') {
        closeLookup();
        pageLookupOpen = false;
      } else if (msg.type === 'fushiSidePanelLookupGone') {
        // 交出去的那份页面弹窗关了（点页面空白 / Esc / 手动播放）：复位去重键，鼠标停在
        // 同一个字上也能立刻重查。
        pageLookupOpen = false;
        activeScanKey = '';
      }
    });
  } catch (_) {}
  window.addEventListener('blur', function () { closeLookup(); });
  listEl.addEventListener('wheel', function () { closeLookup(); }, { passive: true });
  listEl.addEventListener('touchmove', function () { closeLookup(); }, { passive: true });
  // 用户主动翻阅后停止跟随，点击跟随按钮才重新定位；普通状态轮询不会抢回视口。
  function stopAutoScroll() {
    autoScroll = false;
    autoButton.classList.toggle('is-on', false);
    autoButton.setAttribute('aria-pressed', 'false');
  }
  listEl.addEventListener('wheel', stopAutoScroll, { passive: true });
  listEl.addEventListener('touchmove', stopAutoScroll, { passive: true });
  // 查词面板拖拽调整大小（CSS resize 把手在右下角）：pointerdown 落在右下角 20px 内时快照
  // 尺寸，松手时尺寸真变了才算「用户拖过」——置 lookupUserResized + 回写 app 尺寸键
  // （app clamp 后按「拖即解锁」持久化，下次查词/会话经主题带回来）。
  lookupPaneEl.addEventListener('pointerdown', function (event) {
    try {
      var rect = lookupPaneEl.getBoundingClientRect();
      lookupResizeSnapshot =
        (rect.right - event.clientX <= 20 && rect.bottom - event.clientY <= 20)
          ? { w: rect.width, h: rect.height }
          : null;
    } catch (_) { lookupResizeSnapshot = null; }
  }, { passive: true });
  window.addEventListener('pointerup', function () {
    if (!lookupResizeSnapshot) return;
    var snap = lookupResizeSnapshot;
    lookupResizeSnapshot = null;
    var rect;
    try { rect = lookupPaneEl.getBoundingClientRect(); } catch (_) { return; }
    if (Math.abs(rect.width - snap.w) < 3 && Math.abs(rect.height - snap.h) < 3) return;
    lookupUserResized = true;
    var zoom = parseFloat(lookupPaneEl.style.zoom) || 1;
    lookupBaseMaxHeight = Math.round(rect.height / zoom) + 'px';
    lookupPaneEl.style.maxHeight = '';
    sendRuntime({
      type: 'popupSize',
      maxWidth: Math.round(rect.width / zoom),
      maxHeight: Math.round(rect.height / zoom),
    });
  }, { passive: true });
  window.addEventListener('load', function () {
    // popup.js 在扩展上下文只暴露监听器；与 content.js 的 Shift host 一样，把它
    // 限定挂在常驻 shadow host，避免污染整个 Side Panel 的滚动快速路径。
    if (typeof window.__fushiPopupWheelListener === 'function') {
      lookupPaneEl.addEventListener('wheel', window.__fushiPopupWheelListener, { passive: false });
    }
  }, { once: true });

  // 侧边栏宽度是用户随时可拖的：变窄后原尺寸盒必然溢出被裁。视口一变就按新可用空间
  // 重算尺寸盒，并对开着的弹窗重跑落点（positionLookup 内部自带 hidden 守卫）。
  window.addEventListener('resize', function () {
    applyLookupBox();
    if (!lookupPaneEl.hidden) positionLookup();
  });


  try {
    if (!EMBED) chrome.tabs.onActivated.addListener(function () { refresh(true); });
    chrome.tabs.onUpdated.addListener(function (tabId, changeInfo) {
      if (tabId === currentTabId && changeInfo.status === 'complete') refresh(true);
    });
  } catch (_) {}

  // 抽屉宿主（mobile-drawer.js）的可见性协议：收起=暂停轮询，拉开=立刻全量刷新。
  // 审计报告 #1295：宿主 origin 的来源从「URL 参数自证」（任意网站可伪造）改为
  // 「持 SW 签发的 token 回 SW 核销」——SW 绑定签发 tab、TTL 过期，伪造的 token 兑不出
  // origin。核销前 EMBED_HOST_ORIGIN 保持初始 sentinel（永不等于任何真实 origin），
  // 天然 fail-closed：兑不到就一直不收宿主消息。
  var requestEmbedAttestation = null; // EMBED 时装上；见下（轮询要复用它重试）
  if (EMBED) {
    var EMBED_HOST_ORIGIN = 'fushi-unverified-pending'; // 未核销前的哨兵，绝不匹配任何 origin
    var hostMsg = function (ev) {
      if (ev.origin !== EMBED_HOST_ORIGIN) return;
      var d = ev && ev.data;
      if (!d || d.source !== 'fushi-drawer') return;
      if (d.type === 'pause') embedPaused = true;
      else if (d.type === 'resume') { embedPaused = false; refresh(true); }
    };
    window.addEventListener('message', hostMsg);
    var embedTok = '';
    var embedTokMatch = /[?&]fushiEmbedToken=([^&]*)/.exec(EMBED_SEARCH);
    if (embedTokMatch) {
      try { embedTok = decodeURIComponent(embedTokMatch[1]); } catch (_) { embedTok = ''; }
    }
    var embedVerifyBusy = false;
    // 有没有 token 都要问：origin 要 token 才兑得出（宿主 pause/resume 通道），而 tabId
    // 只看 sender.tab.id、SW 无条件如实给。两者信任根不同，别合成一个判断。
    // 做成**幂等可重试**而不是开局一发：SW 是会被浏览器随时休眠/重启的，那一次 sendMessage
    // 撞上 lastError 就永远拿不到 tabId 了 —— 而 tabId 现在是驱动本页的唯一来源，
    // 一次哑火 = 抽屉永久停在「找不到当前标签页」。轮询里补请求，最多 300ms 自愈。
    requestEmbedAttestation = function () {
      if (embedVerifyBusy || EMBED_TAB_ID != null) return;
      embedVerifyBusy = true;
      try {
        chrome.runtime.sendMessage({ type: 'drawerEmbedVerify', token: embedTok }, function (resp) {
          embedVerifyBusy = false;
          try { if (chrome.runtime.lastError) return; } catch (_) { return; }
          if (!resp) return;
          var o = typeof resp.origin === 'string' ? resp.origin : '';
          if (o) EMBED_HOST_ORIGIN = o; // 只有核销成功才把哨兵换成真 origin
          if (Number.isInteger(resp.tabId)) {
            EMBED_TAB_ID = resp.tabId;
            refresh(true); // 背书到货之前 queryActiveTab 是空的，这一刻才是真正的开局刷新
          }
        });
      } catch (_) { embedVerifyBusy = false; /* 保持哨兵 + 空 tab = fail-closed */ }
    };
    requestEmbedAttestation();
  }

  // 语言包是异步取的（i18n.js loadLocale）：脚本按状态画的文案（状态行、选轨后缀、空列表提示、
  // 行 title、收藏钮、折叠钮）在到货前按内置英文画完，选轨与行只在状态变时重建，会一直停在英文。
  // 语言一变按当前状态整体重画（与工具栏面板同一做法，BUG-5906 同类）。
  if (window.fushiI18n && typeof window.fushiI18n.onChange === 'function') {
    window.fushiI18n.onChange(function () {
      if (renderFoldLabels) renderFoldLabels();
      paintVideoFavorite();
      renderCues();
      if (!currentState) return;
      trackSig = '~'; // 选轨指纹不含语言：清掉才会按新语言重建 option
      favoriteRev = -1; // 行重建后按最新快照重画星与收藏钮
      applyState(currentState, false);
    });
  }

  refresh(true);
  setInterval(function () {
    if (requestEmbedAttestation) requestEmbedAttestation(); // 背书没到手就一直补请求
    refresh(false);
    if (wave.open) pollWave();
  }, 300);
})();
