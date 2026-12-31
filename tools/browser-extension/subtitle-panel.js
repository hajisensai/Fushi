// 通用字幕控制器（content script 隔离世界，manifest bundle 里排在 content.js 之后加载）。
// 它消费 window.fushiEpisodeCues 里按
// `${videoKey}|${lang}` 存档的字幕轨——Netflix 走整集拦截、原生 TextTrack 站点走 textTracks 收割、
// YouTube 优先走 MAIN-world captionTracks 整轨，拿不到时才走 DOM 采样 live 轨
//（provider 全在 content.js/youtube-bridge.js，控制器零站点特例）。
// 字幕列表本身由 manifest 的 side_panel 扩展页面渲染，本文件只提供轨数据与视频控制消息；
// 不再把列表挂到宿主网页 DOM，也不再改播放器宽度。行为：
//   · 时间戳点击 → Netflix（DRM）复用 P1 的 nfSeek（postMessage {__fushiNf:'seek',ms}，走
//     Netflix 官方 player.seek，不触发 M7375，不碰 DRM）；其余站点直接 video.currentTime。
//   · 文本点击 → side-panel.js 在扩展页面内取词，再用消息调用
//     查词请求与词典 UI 均在原生 Side Panel 内；这里只准备精确 cue 窗并承接制卡入队。
//   · 制卡入口 = 上述查词弹窗自带的「制卡」按钮（bridge-shim mineEntry → window.fushiEnqueue，
//     携带真实词 fields + 句子），面板不再另造合成 fields 的行级按钮。行的精确 [startMs,endMs]
//     窗留给 P3（截图剪裁 + 精确窗覆盖 DOM 采样）。
//   · 当前句高亮 + 自动滚动：side-panel.js 轮询标签页时间，对当前轨 cues 二分命中当前句
//     （精确窗，胜过 DOM 文本匹配），高亮对应行并（开启时）滚入视图。
// 控制器只依赖 window.fushiEpisodeCues / Side Panel cue bridge / postMessage，
// Netflix DOM 抖动时列表仍由浏览器侧边栏稳定承载。
(function () {
  'use strict';
  if (typeof window === 'undefined' || typeof document === 'undefined') return;

  // enabled 由扩展 options 的 netflixSubtitlePanel 开关驱动（默认 false）。
  var st = {
    // videoId 初始值是 '' 而非 null：与 videoKey() 的非空字符串契约同型，
    // 首次 tick 仍会因 '' !== <真实 key> 而触发一次 refreshHeadless（语义不变）。
    activeLang: null, videoId: '', cues: [], currentIndex: -1,
    // 按需取轨失败的占位轨：key → 错误（见 requestLazyIfPending）。key 来自页面世界可伪造的
    // postMessage，所以用 Map：'__proto__' / 'constructor' 只是普通键，不碰原型链。
    lazyFailed: new Map(),
    tickTimer: null, enabled: false,
    overlayEnabled: true, dragDropEnabled: true, autoScroll: true,
    // overlayCues：覆盖层此刻要画的**全部**有效 cue（按轨内顺序，空数组 = 不显示）。ASS 常让两位
    // 说话人的台词时间重叠，单条 cue 的模型只能画出其中一句（反馈 -Rbr-U5FNr）。
    // overlaySecondaryCount：overlayCues 末尾有几条来自副字幕轨（tick 按「主轨在前、副轨在后」拼）。
    overlayEl: null, overlayCues: [], overlaySecondaryCount: 0, dropHint: null,
    // 覆盖层的两个子节点：文字层（fushiRenderCueText 只往这里写）与拖柄；overlayRenderedCues
    // 记文字层当前画的是哪几条 cue——tick 每 200ms 重摆位置，但只有 cue 集合换了才重建文本节点，
    // 否则用户刚拖出来的原生选区每 200ms 就被新文本节点冲掉一次（用户报「字幕选不了、复制不了」）。
    // overlayResizeEl：右下角缩放把手（与查词弹窗的 #fushi-popup-resize-grip 同一套交互：
    // 按住拖 = 改底板宽高、松手落盘；双击 = 恢复「随内容」）。
    overlayTextEl: null, overlayGripEl: null, overlayResizeEl: null, overlayRenderedCues: [],
    // 多条 cue 同屏时每条一行（.fushi-subtitle-overlay-line），与 overlayRenderedCues 一一对应，
    // 点击 / 悬浮查词靠它认出指针落在哪一句上。单条时直接画在文字层里，此数组为空。
    overlayLineEls: [],
    // 覆盖层底色（默认有半透明底板；关掉只剩描边文字，像站点原生字幕那样不挡画面）。
    overlayBackground: true,
    // 覆盖层外观（字体 / 大小 / 字重 / 间距 / 行高 / 对齐 / 颜色 / 描边 / 底板色与透明度…），
    // 设置对象原样存，落地经 subtitle-style.js toCssVars → 覆盖层根的 --fushi-sub-* 变量。
    overlayStyle: null,
    // asb 移植：任意轨（检测轨/外挂轨）的读取侧时轴偏移。store 永远存原始 cue，偏移只在
    // Side Panel/覆盖层/快捷键**读取时**套用——provider（textTracks 收割 / live 采样 / 整集拦截）
    // 增量刷新 store 不会与偏移打架。key = `${videoKey}|${lang}`，会话内记忆。
    trackOffsets: Object.create(null),
    // 覆盖层防剧透模糊 / 全轨覆盖层 / 悬浮字幕自动查词。
    overlayAutoLookup: false,
    // overlayBlur：'none' / 'primary' / 'secondary' / 'both'（主副字幕分开模糊，反馈 5--0DoqVYw）。
    overlayBlur: 'none', overlayAllTracks: false,
    overlayHovered: false, autoLookupLastX: -1, autoLookupLastY: -1,
    // 「用 Fushi 字幕替代站点原生字幕」：用预取的整集轨自绘一整句，并藏掉站点原生字幕。
    // 针对 YouTube 自动生成字幕——它是**逐词滚动**渲染的（DOM 里每帧多一个词），
    // 拿它划词/制卡永远只能拿到半句；而 youtube-bridge.js 早就把整集 json3 轨按事件（整句）
    // 预取进 store 了，只是渲染侧默认不用（站点自带轨不叠加，避免双份字幕）。
    // replaceNativeActive = 本轮判定「替代确实生效中」，推给 content.js 决定藏不藏原生。
    replaceNative: false, replaceNativeActive: false,
    // 覆盖层位置：用户拖过后存 {x, y}，都是**视频矩形的分数**（x = 水平中心、y = 底边锚点），
    // 不存像素——全屏/退全屏/窗口缩放/换清晰度时视频盒会变，分数坐标让字幕在画面里的相对
    // 位置不变。null = 没拖过，走默认（居中、底锚 88%）。
    overlayPos: null,
    // 进行中的拖拽会话（null = 没在拖）；overlayDragMoved 记「刚才那次按下确实拖动了」，
    // 用来吞掉松手后浏览器合成的那一次 click——否则每次拖完都会顺手查一次词。
    overlayDrag: null, overlayDragMoved: false,
    // 进行中的缩放会话（null = 没在缩放）。拖拽期间的尺寸 / 位置只活在这里，松手才落盘——
    // 与挪位同构（见 overlayDrag），中途 pointercancel 一律丢弃回原样。
    overlayResize: null,
  };
  var EXT_PREFIX = '外挂:';
  // 界面文案统一走 i18n.js（fushiT）；测试壳没装 i18n 时退回键名。
  function tr(key, params) {
    return (typeof window.fushiT === 'function') ? window.fushiT(key, params) : key;
  }
  var OVERLAY_POS_KEY = 'subtitleOverlayPosition';
  var OVERLAY_STYLE_KEY = 'subtitleStyle';
  var OVERLAY_POS_DEFAULT = { x: 0.5, y: 0.88 };
  // 按下后位移小于这个值仍算点击（查词），超过才进入拖动；与 content.js Shift 悬停的
  // 4px 限流同量级，略放宽以免手指/鼠标微抖把查词变成挪字幕。
  var OVERLAY_DRAG_THRESHOLD = 6;

  // 键名保留旧名以兼容既有用户设置，语义已是启用原生 Side Panel 字幕能力。
  var SETTING_KEY = 'netflixSubtitlePanel';
  // 开关缺省值只在 settings-manifest.js（manifest.json 先于本文件装入）。
  var SETTINGS = globalThis.FUSHI_SETTINGS_MANIFEST;
  function readEnabled(cb) {
    function fromStored(c) { cb(SETTINGS.toggle(c, SETTING_KEY)); }
    function fallback() { cb(SETTINGS.toggleDefault(SETTING_KEY)); }
    try {
      var p = chrome.storage.local.get(SETTING_KEY);
      if (p && typeof p.then === 'function') {
        p.then(fromStored, fallback);
      } else {
        chrome.storage.local.get(SETTING_KEY, fromStored);
      }
    } catch (_) {
      // 扩展被重载 / 更新后旧内容脚本的上下文失效，chrome.storage 同步抛
      // 「Extension context invalidated」；此时读不到存储，按 manifest 缺省值走。
      fallback();
    }
  }
  function teardownAll() {
    endOverlayDrag(false);
    endOverlayResize(false);
    hideSubtitleOverlay();
    hideDropHint();
    // 面板整体被关掉时替代模式也随之失效（replaceNativeEffective 已含 st.enabled），
    // 必须把站点原生字幕放回来——否则用户关掉字幕列表后既没有自绘覆盖层也没有原生字幕。
    syncNativeSubtitleReplacement();
  }
  function applyEnabled(on) {
    st.enabled = !!on;
    sync();
  }

  function sync() {
    if (!st.enabled) { teardownAll(); return; }
    refreshHeadless();
  }

  // 当前视频身份 key：与 content.js 各 provider 写 store 用的同一把 key（window.fushiVideoKey
  // 契约）。契约缺失（加载顺序异常/单测隔离）时本地回落同构实现。
  function videoKey() {
    try {
      if (typeof window.fushiVideoKey === 'function') {
        // 契约：videoKey() 永远返回非空字符串。返回值会直接拼进轨 key
        // （`${videoKey}|${lang}`），漏出 undefined/'' 就会生成 "undefined|ja" 这种脏 key；
        // 而身份比较（videoKey() !== st.videoId）会因两侧类型不同而永远判「换了视频」。
        // 上游给不出有效值时落回下面的通用回落，不把脏值传出去。
        var k = window.fushiVideoKey();
        if (typeof k === 'string' && k) return k;
      }
    } catch (_) {}
    var m = (location.pathname || '').match(/\/watch\/(\d+)/);
    if (/(^|\.)netflix\.com$/.test(location.hostname) && m) return m[1];
    return (location.hostname + location.pathname).replace(/\|/g, '_');
  }
  // 正片 <video>：video-target.js 按全屏元素 / 可见面积挑（BUG-3143/3144：第一个 <video> 常是
  // 预告片、广告位或缩略图预览，浮层贴错元素）。契约缺席（单测壳）时回落旧取法。
  function videoEl() {
    if (typeof window.fushiMainVideo === 'function') {
      var v = window.fushiMainVideo();
      if (v) return v;
    }
    return document.querySelector('video');
  }
  // 覆盖层父级里 position:fixed 的坐标系（BUG-3143：站点给全屏容器 / body 加 transform 时
  // fixed 的包含块不再是视口，视口坐标会整体偏移出屏）。契约缺席时恒等。
  function fixedOriginOf(el) {
    if (el && el.parentNode && typeof window.fushiFixedOrigin === 'function') {
      try { return window.fushiFixedOrigin(el.parentNode); } catch (_) { /* fallthrough */ }
    }
    return { x: 0, y: 0, sx: 1, sy: 1 };
  }
  function videoTimeMs() {
    var v = videoEl();
    return v && typeof v.currentTime === 'number' ? Math.round(v.currentTime * 1000) : 0;
  }
  // 明暗统一走 theme.js（扩展设置 extensionTheme）；缺席时退回系统偏好。
  function resolveTheme() {
    if (window.fushiTheme && typeof window.fushiTheme.resolve === 'function') return window.fushiTheme.resolve();
    return (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) ? 'dark' : 'light';
  }

  // DOM 采样 live 轨的伪语言码（content.js FUSHI_LIVE_LANG）：排序垫底 + 显示中文标签。
  var LIVE_LANG = 'live';
  // 列表次序与活动轨判据是共享纯函数（subtitle-adapters.js，manifest 里先于本文件装入；
  // app 内浏览器的 YouTube 页内字幕也调同一份）。
  // Selection is scoped to the video, not the tab. Read the original track at
  // mining time so that newly fetched cues and per-track offsets are honored.
  var secondaryKey = null;
  function secondaryTrack(tracks) {
    if (!secondaryKey || secondaryKey === activeTrackKey()) return null;
    return (tracks || tracksForVideo()).find(function (track) { return track.key === secondaryKey; });
  }
  function secondaryCues(start, end) {
    var track = secondaryTrack();
    if (!track || !(end > start)) return [];
    var off = trackOffset(track.key);
    return shiftedCues(track.cues.filter(function (cue) {
      return cue.startMs + off < end && cue.endMs + off > start;
    }), off);
  }
  window.fushiSecondarySubtitle = function (range) {
    return secondaryCues(range.startV, range.endV).map(function (cue) { return cue.text; }).join('\n');
  };

  function tracksForVideo() {
    return fushiListSubtitleTracks(window.fushiEpisodeCues || null, videoKey(),
      window.fushiLazyTracks || null, LIVE_LANG);
  }
  // 占位轨被选为活动轨 → 请桥真取（同一 key 5 秒内不重复请求）。
  // 反馈 0RgCNJFQmJ：桥取不到（请求失败 / 空轨）会发 cuesFailed 确定回执，以前扩展这边没有
  // 接收端（fushiSubtitlePanelOnTrackFailed 只有 app 的 glue 实现）——回执被丢掉，轨永远停在
  // 「选中加载」，轮询还每 5 秒替用户再打一次注定失败的请求。现在失败记进 lazyFailed：列表
  // 标「加载失败」、提示一次、不再自动重试；用户再次明确选这条轨（retryLazyTrack）才重取。
  function requestLazyIfPending(track) {
    if (!track || !track.pending || typeof window.fushiRequestLazyTrack !== 'function') return;
    if (st.lazyFailed.has(track.key)) return;
    // 手机遥控的被动轮询只读状态，不替用户去取占位轨（Netflix 取轨会临时切站点字幕）。
    if (remote && remote.passive) return;
    var now = Date.now();
    st.lazyRequestedAt = st.lazyRequestedAt || Object.create(null);
    if (now - (st.lazyRequestedAt[track.key] || 0) < 5000) return;
    st.lazyRequestedAt[track.key] = now;
    try { window.fushiRequestLazyTrack(track.key); } catch (_) {}
  }
  // 用户明确选了这条轨：上次取失败的记录作废，下一次刷新立刻重取（不受 5 秒节流）。
  function retryLazyTrack(lang) {
    var key = videoKey() + '|' + lang;
    if (!st.lazyFailed.has(key)) return;
    st.lazyFailed.delete(key);
    if (st.lazyRequestedAt) delete st.lazyRequestedAt[key];
  }

  // ── asb 移植：读取侧时轴偏移（任意轨，subtitle-controller.ts offset() 的无破坏版） ──
  function activeTrackKey() {
    return st.activeLang ? (videoKey() + '|' + st.activeLang) : null;
  }
  function trackOffset(key) {
    return (key && st.trackOffsets[key]) || 0;
  }
  function shiftedCues(base, off) {
    if (!off) return base;
    var out = [];
    for (var i = 0; i < base.length; i++) {
      var c = base[i];
      out.push({
        startMs: Math.max(0, c.startMs + off),
        endMs: Math.max(0, c.endMs + off),
        text: c.text,
      });
    }
    return out;
  }
  function fmtOffset(ms) {
    return (ms >= 0 ? '+' : '') + (ms / 1000).toFixed(1) + 's';
  }

  // 与 subtitle-adapters.js 的 findCueIndexAt 是同一判据（含「落在字幕间隙返回 -1」）。
  // 这里**有意**保留独立实现而不去调它：本文件被多套测试 harness 单独装进 vm 沙箱，
  // 依赖同世界的其它 content script 会让面板从自包含变成跨文件依赖，harness 漏装一个
  // 就假红。两份都语义封闭，改其一必须同步另一处。
  // 「单句」口径（快捷键跳句 / 复制 / 收藏 / 学习统计 / 制卡默认取句）：此刻有效的 cue 里起点最晚的
  // 那条。字幕轨允许时间重叠（BUG-4719），起点最晚的那条结束了、起点更早的长句还在时要回落到长句，
  // 不能返回 -1；cues 只按 startMs 排序、endMs 无序，所以从最后一条已开始的 cue 往前扫。
  function cueIndexAt(cues, t) {
    var lo = 0, hi = cues.length - 1, last = -1;
    while (lo <= hi) {
      var mid = (lo + hi) >> 1;
      if (cues[mid].startMs <= t) { last = mid; lo = mid + 1; } else { hi = mid - 1; }
    }
    for (var i = last; i >= 0; i--) {
      if (t < cues[i].endMs) return i;
    }
    return -1;
  }

  // 此刻**所有**有效 cue（startMs <= t < endMs）的下标，升序。字幕轨允许时间重叠（ASS 两位说话人
  // 同时开口、交错台词），覆盖层必须全部画出来；cueIndexAt 只看「起点最晚的那条」，同起点只剩
  // 一句、起点更早的长句在短句结束后也查不到。cues 只按 startMs 排序，endMs 无序，所以从
  // 「最后一条已开始的 cue」往前扫整段前缀：每 200ms 一次、整轨几千条的比较，代价可忽略。
  function activeCueIndicesAt(cues, t) {
    var lo = 0, hi = cues.length - 1, last = -1;
    while (lo <= hi) {
      var mid = (lo + hi) >> 1;
      if (cues[mid].startMs <= t) { last = mid; lo = mid + 1; } else { hi = mid - 1; }
    }
    var out = [];
    for (var i = last; i >= 0; i--) {
      if (t < cues[i].endMs) out.push(i);
    }
    return out.reverse();
  }

  // 兜底父级用 <html> 而不是 <body>：浮层写的是视口坐标的 position:fixed，而安卓播放器
  // 进/退全屏常给 body 挂 transform 或 scroll-lock（position:fixed;top:-Npx）——fixed 的
  // 包含块会跟着变成那个带 transform 的祖先，视口坐标落进歪掉的坐标系，每 200ms 重测
  // 一百次也还是歪的（用户报「退出全屏字幕错位」修不尽的根因）。html 自己从不被 transform。
  // BUG-3450：挂载点交给 video-target.js 的视频锚定（全屏元素是 <video> 时也退回 <html>——媒体
  // 元素的子节点永远不渲染）。契约缺席（单测壳）时回落旧取法。
  function parentForOverlay() {
    var VA = window.fushiVideoAnchor;
    if (VA && typeof VA.host === 'function') {
      var h = VA.host();
      if (h) return h;
    }
    return document.fullscreenElement || document.documentElement;
  }

  function seekTo(ms) {
    ms = Math.max(0, Math.round(ms));
    if (/(^|\.)netflix\.com$/.test(location.hostname)) {
      // Netflix（DRM 平台边界）：走主世界 bridge 的官方 player.seek（直接改 currentTime 会触发 M7375）。
      // BUG-769：自投用 targetOrigin '/'，file:// opaque origin 下 location.origin('file://')≠recipient('null') 会抛错。
      try { window.postMessage({ __fushiNf: 'seek', ms: ms }, '/'); } catch (_) {}
      return;
    }
    var v = videoEl();
    if (v) { try { v.currentTime = ms / 1000; } catch (_) {} }
  }

  function applySubtitlePreferences(c) {
    c = c || {};
    st.overlayEnabled = SETTINGS.toggle(c, 'subtitleOverlayEnabled');
    st.dragDropEnabled = SETTINGS.toggle(c, 'subtitleDragDropEnabled');
    st.autoScroll = SETTINGS.toggle(c, 'subtitleAutoScroll');
    st.overlayAutoLookup = SETTINGS.toggle(c, 'subtitleOverlayAutoLookup');
    st.overlayBlur = SETTINGS.select(c, 'subtitleOverlayBlur');
    st.overlayAllTracks = SETTINGS.toggle(c, 'subtitleOverlayAllTracks');
    st.overlayBackground = SETTINGS.toggle(c, 'subtitleOverlayBackground');
    st.replaceNative = SETTINGS.toggle(c, 'subtitleReplaceNative');
    st.overlayPos = normalizeOverlayPos(c[OVERLAY_POS_KEY]);
    st.overlayStyle = (c[OVERLAY_STYLE_KEY] && typeof c[OVERLAY_STYLE_KEY] === 'object') ? c[OVERLAY_STYLE_KEY] : null;
    // 外观变了（字号/行高/底板尺寸/自适应开关…）：下一次重摆必须重算自适应倍率，否则
    // 用户在设置页调完大小，覆盖层还按上一句算出来的倍率缩着。
    overlayFitKey = null;
    // 外观变了就允许重新拉一次字体清单（用户可能刚在设置页下载了新字体）；清单没变不会重写 <style>。
    overlayFontFacesRequested = false;
    if (st.overlayEl) { applyOverlayBackground(st.overlayEl); applyOverlayStyle(st.overlayEl); }
    if (!st.overlayEnabled) hideSubtitleOverlay();
    // 位置变了（另一标签页拖过 / options 页重置）立刻重摆，不等下一个 200ms tick。
    else if (st.overlayCues.length) updateSubtitleOverlay(st.overlayCues, st.overlaySecondaryCount);
    syncNativeSubtitleReplacement();
  }

  // 存储里的位置只认「两个有限数、都落在 [0,1]」的形状；坏值（旧版本写错、手改 storage）
  // 一律当没拖过——绝不能把 NaN 写进 style.left 让字幕直接消失。
  function normalizeOverlayPos(v) {
    if (!v || typeof v !== 'object') return null;
    var x = Number(v.x), y = Number(v.y);
    if (!isFinite(x) || !isFinite(y)) return null;
    return { x: Math.min(1, Math.max(0, x)), y: Math.min(1, Math.max(0, y)) };
  }

  // 当前偏好快照（快捷键 toggle 用：改一个键、其余保持现值，绝不把用户已关的项刷回默认）。
  function prefsSnapshot() {
    return {
      subtitleOverlayEnabled: st.overlayEnabled,
      subtitleDragDropEnabled: st.dragDropEnabled,
      subtitleAutoScroll: st.autoScroll,
      subtitleOverlayAutoLookup: st.overlayAutoLookup,
      subtitleOverlayBlur: st.overlayBlur,
      subtitleOverlayAllTracks: st.overlayAllTracks,
      subtitleOverlayBackground: st.overlayBackground,
      subtitleReplaceNative: st.replaceNative,
      subtitleOverlayPosition: st.overlayPos,
      subtitleStyle: st.overlayStyle,
    };
  }

  // 覆盖层消费的全部偏好键（首读与 storage.onChanged 共用一份，漏一处就是「设置页改了不生效」）。
  var SUBTITLE_PREF_KEYS = [
    'subtitleOverlayEnabled', 'subtitleDragDropEnabled', 'subtitleAutoScroll',
    'subtitleOverlayAutoLookup',
    'subtitleOverlayBlur', 'subtitleOverlayAllTracks', 'subtitleOverlayBackground',
    'subtitleReplaceNative',
    OVERLAY_POS_KEY, OVERLAY_STYLE_KEY,
  ];

  function readSubtitlePreferences() {
    var keys = SUBTITLE_PREF_KEYS;
    try {
      var p = chrome.storage.local.get(keys);
      if (p && typeof p.then === 'function') p.then(applySubtitlePreferences, function () {});
      else chrome.storage.local.get(keys, applySubtitlePreferences);
    } catch (_) {}
  }

  // 替代模式是否**真的**生效。四个条件缺一不可，任何一个不成立都必须放回原生字幕——
  // 「藏了原生、自绘又没内容」= 用户一句字幕都看不到，比不做还糟：
  //   ① 用户开了这个设置；② 覆盖层没被关掉（它就是替代品本身）；
  //   ③ 当前活动轨不是 live 轨（live 轨就是从原生 DOM 逐词采来的，拿它替代原生毫无意义）；
  //   ④ 这条轨真有 cue（整轨还没到 / 抓取失败时保持原生字幕可见）。
  function replaceNativeEffective() {
    return st.enabled && st.replaceNative && st.overlayEnabled &&
      !!st.activeLang && st.activeLang !== LIVE_LANG && st.cues.length > 0;
  }

  // 把判定结果推给 content.js（遮蔽原因 'replace' 的唯一写入点）。幂等：状态没变不发。
  function syncNativeSubtitleReplacement() {
    var active = replaceNativeEffective();
    if (active === st.replaceNativeActive) return;
    st.replaceNativeActive = active;
    try {
      if (typeof window.fushiSetNativeSubtitleReplaced === 'function') {
        window.fushiSetNativeSubtitleReplaced(active);
      }
    } catch (_) {}
  }

  function tick() {
    // 面板被关掉时 tick 直接停手。下面的身份检测会调 refreshHeadless，那是 sync() /
    // fushiSubtitlePanelOnCues 的 enabled 门之外的第三条入口——不挡住的话，关掉的面板仍会
    // 每 200ms 遍历整个 cue store 并拷一份 shiftedCues（整集轨可达数千条 × 多轨）。
    // 注：这是**性能与语义一致性**门，不是正确性门——替代模式的撤销由 replaceNativeEffective
    // 里的 st.enabled 保证，覆盖层的摘除由 teardownAll 保证，故变异掉这一行不会让测试变红。
    if (!st.enabled) return;
    // SPA 换视频先于一切：YouTube 只换 `?v=`，pathname 不变，下面那条 500ms 的 pathname
    // 轮询根本看不见——不在这里认出身份变化，st.cues 会一直留着上一个视频的整轨，
    // 替代模式就会拿旧字幕盖住新视频（且原生字幕已被藏）。refreshHeadless 内部会重跑 tick。
    if (videoKey() !== st.videoId) {
      st.activeLang = null;
      refreshHeadless();
      return;
    }
    // 先同步替代状态再走空轨短路：切视频/换轨导致 cues 清空时，原生字幕必须立刻放回来。
    syncNativeSubtitleReplacement();
    if (!st.cues.length) { hideSubtitleOverlay(); return; }
    var nowMs = videoTimeMs();
    var active = activeCueIndicesAt(st.cues, nowMs);
    // Compose only on the time tick. Reposition and style updates replay the
    // composed frame without duplicating the second line.
    var drawPrimary = isExternalLang(st.activeLang) || st.overlayAllTracks || replaceNativeEffective();
    var visible = drawPrimary ? active.map(function (i) { return st.cues[i]; }) : [];
    var secondary = st.overlayEnabled && secondaryKey && nowMs != null ? secondaryCues(nowMs, nowMs + 1) : [];
    updateSubtitleOverlay(visible.concat(secondary), secondary.length);
    st.currentIndex = active.length ? active[active.length - 1] : -1;
  }

  // 用户是否刚在覆盖层里用鼠标拖出了一段原生选区（准备复制）。这时紧随其后的 click
  // 不能当查词——fushiLookupAtPoint 会 removeAllRanges 把选区清掉，Ctrl+C 就没东西可复制。
  function overlayHasNativeSelection() {
    try {
      var sel = window.getSelection && window.getSelection();
      if (!sel || sel.isCollapsed || !(sel.rangeCount > 0)) return false;
      var node = sel.anchorNode;
      return !!(node && st.overlayEl && st.overlayEl.contains(node));
    } catch (_) { return false; }
  }

  function isOverlayHandleOf(el, target, cls) {
    if (!el || !target) return false;
    if (target === el) return true;
    try { return typeof target.closest === 'function' && target.closest('.' + cls) === el; }
    catch (_) { return false; }
  }
  function isOverlayGrip(target) {
    return isOverlayHandleOf(st.overlayGripEl, target, 'fushi-subtitle-overlay-grip');
  }
  function isOverlayResize(target) {
    return isOverlayHandleOf(st.overlayResizeEl, target, 'fushi-subtitle-overlay-resize');
  }

  function ensureSubtitleOverlay() {
    if (!st.overlayEl) {
      var el = document.createElement('div');
      el.id = 'fushi-subtitle-overlay';
      el.setAttribute('data-theme', resolveTheme());
      // 外观风格（M3E / 液态玻璃）只管拖柄 / 缩放把手这些外框件；字幕文字本身全走 --fushi-sub-*。
      if (window.fushiTheme && typeof window.fushiTheme.stampStyle === 'function') window.fushiTheme.stampStyle(el);
      // 文字层与拖柄分开：fushiRenderCueText 会先清空目标节点再写，若直接写在根节点上，
      // 拖柄每次换句都被抹掉。拖柄用 CSS ::before 画图形，不带文本节点——content.js 的
      // fushiSubtitleCaretAtPoint 会遍历覆盖层下的所有文本节点取词，拖柄不能混进正文。
      var text = document.createElement('span');
      text.className = 'fushi-subtitle-overlay-text';
      var grip = document.createElement('span');
      grip.className = 'fushi-subtitle-overlay-grip';
      grip.setAttribute('title', tr('overlay_grip_title'));
      grip.setAttribute('aria-hidden', 'true');
      // M3E 拖柄图标 drag_indicator（icons.js 内联 SVG：只有 <path>，没有文本节点，取词遍历碰不到）。
      if (typeof window.fushiIcon === 'function') {
        try { grip.appendChild(window.fushiIcon('drag_indicator', { size: 20 })); } catch (_) {}
      }
      // 右下角缩放把手：与拖柄同构（::before 画图形、不带文本节点，取词遍历不会碰到它）。
      var resize = document.createElement('span');
      resize.className = 'fushi-subtitle-overlay-resize';
      resize.setAttribute('title', tr('overlay_resize_title'));
      resize.setAttribute('aria-hidden', 'true');
      el.appendChild(text);
      el.appendChild(grip);
      el.appendChild(resize);
      st.overlayTextEl = text;
      st.overlayGripEl = grip;
      st.overlayResizeEl = resize;
      resize.addEventListener('pointerdown', overlayResizePointerDown);
      // 双击把手 = 恢复「随内容」（拖歪了的唯一就地出路，不必特地开设置页）。
      resize.addEventListener('dblclick', function (e) {
        e.stopPropagation();
        e.preventDefault();
        resetOverlayBox();
      });
      el.addEventListener('pointerdown', overlayPointerDown);
      // 鼠标在字幕文字上按下 = 开始原生拖选（复制用），这一击不交给站点：Netflix/YouTube 把
      // 播放器上的 mousedown 当「点画面」处理，有的还 preventDefault 把选区扼杀在起点。
      el.addEventListener('mousedown', function (e) { e.stopPropagation(); });
      el.addEventListener('click', function (e) {
        e.stopPropagation();
        // 刚拖完字幕松手：这次 click 是拖动的尾巴，不是查词。
        if (st.overlayDragMoved) { st.overlayDragMoved = false; return; }
        // 点在拖柄 / 缩放把手上、刚用鼠标拖出一段选区：都不是查词。
        if (isOverlayGrip(e.target) || isOverlayResize(e.target) || overlayHasNativeSelection()) return;
        var cue = overlayCueForNode(e.target);
        if (cue && typeof window.fushiLookupAtPoint === 'function') {
          window.fushiLookupAtPoint(e.clientX, e.clientY, {
            startMs: cue.startMs, endMs: cue.endMs, text: cue.text,
          });
        }
      });
      el.addEventListener('mouseenter', function () {
        st.overlayHovered = true;
        applyOverlayBlur(el);
      });
      // 悬浮字幕自动查词：只在覆盖层内启用，按与 content.js Shift 悬停同样的 4px 位移阈值
      // 限流；取词、同词去重、在途闸和精确 cue 窗全部复用 fushiLookupAtPoint。
      el.addEventListener('mousemove', function (e) {
        if (!st.overlayAutoLookup || !st.overlayCues.length ||
            typeof window.fushiLookupAtPoint !== 'function') return;
        // 拖动中指针在字幕上划过的每个词都不该被自动查——那是在挪字幕，不是在读。
        if (st.overlayDrag && st.overlayDrag.moved) return;
        if (Math.abs(e.clientX - st.autoLookupLastX) < 4 &&
            Math.abs(e.clientY - st.autoLookupLastY) < 4) return;
        st.autoLookupLastX = e.clientX;
        st.autoLookupLastY = e.clientY;
        var cue = overlayCueForNode(e.target);
        if (!cue) return;
        window.fushiLookupAtPoint(
          e.clientX,
          e.clientY,
          { startMs: cue.startMs, endMs: cue.endMs, text: cue.text },
          { auto: true },
        );
      });
      el.addEventListener('mouseleave', function () {
        st.overlayHovered = false;
        applyOverlayBlur(el);
        st.autoLookupLastX = -1;
        st.autoLookupLastY = -1;
        if (typeof window.fushiResetAutoLookupDedupe === 'function') {
          window.fushiResetAutoLookupDedupe();
        }
      });
      st.overlayEl = el;
    }
    var parent = parentForOverlay();
    if (st.overlayEl.parentNode !== parent) parent.appendChild(st.overlayEl);
    return st.overlayEl;
  }

  // 画面上第 i 条 cue 属于副字幕轨吗（副轨的排在 overlayCues 末尾）。
  function isSecondaryOverlayCue(i) {
    return i >= st.overlayCues.length - st.overlaySecondaryCount;
  }

  // 防剧透模糊——选中的字幕默认糊住，悬停即清晰。画面上的字幕全在模糊范围内时整块（连底板）
  // 一起糊、一起露；只命中一部分时按行打标记，由 CSS（content-css-overlay.css）糊住并在**那一行**
  // 被悬停时放开：在主字幕上悬停查词，不得把还没想出来的译文一起露掉。
  var OVERLAY_LINE_BLUR_CLASS = 'fushi-subtitle-overlay-line-blurred';
  function applyOverlayBlur(el) {
    if (!el || !el.style) return;
    var hits = st.overlayCues.map(function (_, i) {
      return st.overlayBlur === 'both' ||
        st.overlayBlur === (isSecondaryOverlayCue(i) ? 'secondary' : 'primary');
    });
    var whole = hits.length > 0 && hits.every(Boolean);
    try { el.style.filter = whole && !st.overlayHovered ? 'blur(6px)' : ''; } catch (_) {}
    st.overlayLineEls.forEach(function (line, i) {
      line.className = 'fushi-subtitle-overlay-line' + (!whole && hits[i] ? ' ' + OVERLAY_LINE_BLUR_CLASS : '');
    });
  }

  // 底色开关落成 data-bare 属性，样式在 content-css-overlay.css（去底板、去投影，只留描边字）。
  function applyOverlayBackground(el) {
    if (!el) return;
    try {
      if (st.overlayBackground) el.removeAttribute('data-bare');
      else el.setAttribute('data-bare', '');
    } catch (_) {}
  }

  // 外观设置 → 覆盖层根的 --fushi-sub-* 变量（默认项 removeProperty 交还 CSS）。subtitle-style.js
  // 缺席（旧测试壳）时不动样式，CSS 默认值就是旧观感。
  // 每 200ms 的 tick 也会路过这里：同一份设置不重复写 style（避免每 tick 都让浏览器重算样式）。
  var overlayStyleApplied = null;
  function applyOverlayStyle(el) {
    if (!el || !window.fushiSubtitleStyle) return;
    var sig;
    try { sig = JSON.stringify(st.overlayStyle || null); } catch (_) { sig = null; }
    if (sig === overlayStyleApplied && el === overlayStyleAppliedEl) return;
    overlayStyleApplied = sig;
    overlayStyleAppliedEl = el;
    window.fushiSubtitleStyle.applyTo(el, st.overlayStyle);
    ensureOverlayFontFaces();
  }
  var overlayStyleAppliedEl = null;

  // Fushi 字体库：外观里选了字体（fontFamily 非空）时，向 background 要一次 app 的字体清单，
  // 把每条以 @font-face 挂进页面（subtitle-style.js fontFaceCss；浏览器只为真命中的 family 取字节）。
  // app 没开 / 旧 app 没这个端点 → 什么都不挂，覆盖层按本机字体回落。一页只请求一次；失败允许
  // 下次外观变化时重试。
  var overlayFontFacesRequested = false;
  var overlayFontFacesCss = null;
  var OVERLAY_FONT_FACES_ID = 'fushi-subtitle-fontfaces';
  function ensureOverlayFontFaces() {
    var style = st.overlayStyle;
    var fam = (style && typeof style.fontFamily === 'string') ? style.fontFamily.trim() : '';
    if (!fam || overlayFontFacesRequested) return;
    if (typeof chrome === 'undefined' || !chrome.runtime || typeof chrome.runtime.sendMessage !== 'function') return;
    overlayFontFacesRequested = true;
    try {
      chrome.runtime.sendMessage({ type: 'subtitleFonts' }, function (resp) {
        if (chrome.runtime.lastError || !resp || !resp.ok) { overlayFontFacesRequested = false; return; }
        injectOverlayFontFaces(resp.fonts);
      });
    } catch (_) { overlayFontFacesRequested = false; }
  }
  function injectOverlayFontFaces(fonts) {
    if (!window.fushiSubtitleStyle || typeof window.fushiSubtitleStyle.fontFaceCss !== 'function') return;
    var css = window.fushiSubtitleStyle.fontFaceCss(fonts);
    if (!css || css === overlayFontFacesCss) return;
    overlayFontFacesCss = css;
    var el = document.getElementById(OVERLAY_FONT_FACES_ID);
    if (!el) {
      el = document.createElement('style');
      el.id = OVERLAY_FONT_FACES_ID;
      (document.head || document.documentElement).appendChild(el);
    }
    el.textContent = css;
  }

  function sameRenderedCue(a, b) {
    return a === b || (!!a && !!b && a.text === b.text && a.ruby === b.ruby);
  }
  function drawCueText(el, cue) {
    if (typeof window.fushiRenderCueText === 'function') window.fushiRenderCueText(el, cue);
    else el.textContent = cue.text;
  }

  // 只在 cue 集合换了才重建文本节点（见 st.overlayRenderedCues）。同一组 cue 的重复调用是 no-op，
  // 用户在字幕上拖出的原生选区才能活过每 200ms 的 tick。一条 cue 直接画进文字层；同时有效的
  // 多条 cue 各占一个块级行（轨内顺序自上而下），查词按指针所在的行取对应的 cue。
  function renderOverlayCues(cues) {
    var target = st.overlayTextEl || st.overlayEl;
    if (!target) return;
    var prev = st.overlayRenderedCues;
    if (prev.length === cues.length && cues.every(function (c, i) { return sameRenderedCue(prev[i], c); })) return;
    st.overlayRenderedCues = cues.slice();
    st.overlayLineEls = [];
    target.textContent = '';
    if (cues.length === 1) {
      drawCueText(target, cues[0]);
      return;
    }
    for (var i = 0; i < cues.length; i++) {
      var line = document.createElement('div');
      line.className = 'fushi-subtitle-overlay-line';
      drawCueText(line, cues[i]);
      target.appendChild(line);
      st.overlayLineEls.push(line);
    }
  }

  // 指针落点所在那一行的 cue（查词带它的时间窗与整句）。只有一条时就是它；多条时沿父链找行节点，
  // 落在行外（底板内边距）说明没指着任何一句，不查。
  function overlayCueForNode(node) {
    var cues = st.overlayRenderedCues;
    if (cues.length <= 1) return cues[0] || null;
    for (var n = node; n && n !== st.overlayEl; n = n.parentNode) {
      var i = st.overlayLineEls.indexOf(n);
      if (i >= 0) return cues[i];
    }
    return null;
  }

  // content.js 的 Shift 悬停查词命中自绘覆盖层时用：指针所在那一行的 cue 窗。多行同屏（BUG-4719）
  // 时按播放时刻只能取到一句，不带窗会让悬停上一行配上下一行的例句。不在覆盖层里 / 没指着行 → null。
  // 节点是否在自绘覆盖层里（制卡取句判「词在哪个区域」用：覆盖层里的词例句取字幕，覆盖层外的取页面正文）。
  window.fushiSubtitleOverlayContainsNode = function (node) {
    var el = st.overlayEl;
    if (!el || !node) return false;
    for (var n = node; n; n = n.parentNode) {
      if (n === el) return true;
    }
    return false;
  };
  window.fushiSubtitleOverlayCueWindowAt = function (node) {
    if (!window.fushiSubtitleOverlayContainsNode(node)) return null;
    var cue = overlayCueForNode(node);
    return cue ? { text: cue.text, startMs: cue.startMs, endMs: cue.endMs } : null;
  };

  function hideSubtitleOverlay() {
    st.overlayCues = [];
    st.overlaySecondaryCount = 0;
    st.overlayRenderedCues = [];
    st.overlayLineEls = [];
    unwatchOverlay();
    if (st.overlayEl && st.overlayEl.parentNode) st.overlayEl.parentNode.removeChild(st.overlayEl);
  }

  // BUG-3450：覆盖层显示期间订阅视频锚定的帧观察——视频矩形一变（剧场模式、侧栏收起、SPA
  // 换片、播放器自己缩放、内部滚动容器滚动）下一帧就重摆，不等 200ms tick。只重摆，不重渲染。
  var overlayUnwatch = null;
  function watchOverlay() {
    if (overlayUnwatch) return;
    var VA = window.fushiVideoAnchor;
    if (!VA || typeof VA.watch !== 'function') return;
    overlayUnwatch = VA.watch(function () { replaceOverlay(); });
  }
  function unwatchOverlay() {
    if (!overlayUnwatch) return;
    try { overlayUnwatch(); } catch (_) {}
    overlayUnwatch = null;
  }
  function replaceOverlay() {
    var el = st.overlayEl;
    if (!el || !st.overlayCues.length || !el.parentNode) return;
    var video = videoEl();
    if (!video || typeof video.getBoundingClientRect !== 'function') return;
    var rect = video.getBoundingClientRect();
    if (!rect || rect.width <= 0 || rect.height <= 0) return;
    placeOverlay(el, rect, currentOverlayPos());
  }

  // cues：此刻全部有效的 cue（activeCueIndicesAt 的结果，轨内顺序；副字幕轨的排在末尾，共
  // secondaryCount 条）；空数组 = 不显示。
  function updateSubtitleOverlay(cues, secondaryCount) {
    // 外挂轨恒显示；检测轨（站点自带字幕）默认不重复叠字，除非用户开了「全轨覆盖层」
    // （overlayAllTracks，配合防剧透模糊/悬浮字幕自动查词使用）或「替代原生字幕」——
    // 后者本来就是「原生藏掉、这里补上整句」，此时不叠字反而是空屏。
    if (!st.overlayEnabled || !cues.length) {
      hideSubtitleOverlay();
      return;
    }
    var video = videoEl();
    // 先重挂父级再走测量：退出全屏那一刻若 rect 恰好坏掉（播放器挪树/隐藏的瞬间），
    // 浮层节点绝不能滞留在旧 fullscreenElement 里——那正是下一次显示时的错位源。
    if (st.overlayEl) {
      var reparent = parentForOverlay();
      if (st.overlayEl.parentNode !== reparent) reparent.appendChild(st.overlayEl);
    }
    if (!video || typeof video.getBoundingClientRect !== 'function') return;
    var rect = video.getBoundingClientRect();
    if (!rect || rect.width <= 0 || rect.height <= 0) return;
    var el = ensureSubtitleOverlay();
    st.overlayCues = cues;
    st.overlaySecondaryCount = secondaryCount;
    el.setAttribute('data-theme', resolveTheme());
    applyOverlayBackground(el);
    applyOverlayStyle(el);
    renderOverlayCues(cues);
    placeOverlay(el, rect, currentOverlayPos());
    applyOverlayBlur(el);
    watchOverlay();
  }

  // 本刻应生效的位置：拖动中用会话里的实时值（tick 每 200ms 重摆也不会把字幕拽回原位），
  // 否则用持久化的用户位置，没拖过走默认。
  function currentOverlayPos() {
    if (st.overlayDrag && st.overlayDrag.pos) return st.overlayDrag.pos;
    if (st.overlayResize && st.overlayResize.pos) return st.overlayResize.pos;
    return st.overlayPos || OVERLAY_POS_DEFAULT;
  }

  // 本刻应生效的外观：缩放拖拽中用会话里的实时尺寸（tick 每 200ms 重摆也不会把盒子弹回原大小），
  // 否则用持久化的设置。
  function currentOverlayStyle() {
    if (st.overlayResize && st.overlayResize.style) return st.overlayResize.style;
    return st.overlayStyle;
  }

  // 把分数坐标落成像素。x 是水平中心、y 是底边锚点（CSS transform 是 translate(-50%,-100%)）。
  function placeOverlay(el, rect, pos) {
    // 中心贴视频（抽屉拖动跟随的关键；上一版把中心夹到视口中央，就是「字幕不跟拖拉」的病根）；行宽从
    // 中心向两侧屏缘撑开、被较近一侧屏缘夹住：非全屏小播放器左右空 → 撑到近满屏不折行；全屏开
    // 抽屉 → 近侧即屏缘，行宽约等视频盒，永不探进抽屉盖画面（60% 上限保证最窄视频区也 ≥40% 屏）。
    // 用户把字幕拖向屏缘时同一条规则让行宽收窄折行，永远不出视口。
    var vv = window.innerWidth || (rect.left + rect.right);
    var cx = rect.left + rect.width * pos.x;
    var halfToEdge = Math.max(0, Math.min(cx, vv - cx));
    var maxW = Math.max(200, Math.min(vv * 0.94, (halfToEdge - 6) * 2));
    // 底边锚定：文本块从这条线**往上**长。旧版中心锚 84% 时，非全屏矮视频（~200px 高）会垂出
    // 视频底缘压住进度条——底锚后任何视频高度都出不了界。
    var anchorY = rect.top + rect.height * pos.y;
    var origin = setOverlayPoint(el, cx, anchorY);
    el.style.maxWidth = Math.round(maxW / origin.sx) + 'px';
    // 底板宽 / 高（外观设置 boxWidth / boxHeight，视频盒的百分比；0 = 随内容）。是视频盒的比例
    // 而非视口的，所以不能交给 CSS 百分比，随每次重摆按当前 rect 折 px；宽仍被上面的 max-width
    // 夹住，永远不出视口。subtitle-style.js 缺席（旧测试壳）时不写，观感同旧版。
    if (window.fushiSubtitleStyle && typeof window.fushiSubtitleStyle.applyBox === 'function') {
      var style = currentOverlayStyle();
      window.fushiSubtitleStyle.applyBox(el, style, rect);
      fitOverlayText(el, style, rect);
    }
    // BUG-3450：底边锚点不许高到让文本块探出视频顶缘——与拖动时 overlayPosFromPoint 同一条
    // 不变式，但在**摆放**这一层按实测高再守一次。分数坐标是全站共用的一份存档，任何一次在
    // 「盒子实测比设想高」时算出的位置（站点 CSS 把底板撑成满屏高、自适应缩放压到下限仍放不下
    // 的长句）都会把 y 存成 ≈0；不在这里夹，那份坏存档就让之后每个站点的字幕都长在视频上方、
    // 飞出屏幕。只夹显示、不改存档：用户拖动 / 缩放时才写新位置。
    var h = renderedOverlayHeight(el);
    if (h > 0) {
      var minBy = rect.top + Math.min(h, rect.height);
      if (anchorY < minBy) setOverlayPoint(el, cx, minBy);
    }
  }

  // 视口坐标 (x, y) = 覆盖层「水平中心 + 底边」落点。走视频锚定（挂载点 / 定位方式 / 包含块
  // 原点一处定，见 video-target.js）；契约缺席（单测壳）时按旧的 fixed 折算。返回包含块 origin。
  function setOverlayPoint(el, x, y) {
    var VA = window.fushiVideoAnchor;
    if (VA && typeof VA.placeAt === 'function') {
      try { return VA.placeAt(el, x, y, videoEl()).origin; } catch (_) { /* fallthrough */ }
    }
    var origin = fixedOriginOf(el);
    el.style.left = ((x - origin.x) / origin.sx) + 'px';
    el.style.top = ((y - origin.y) / origin.sy) + 'px';
    return origin;
  }

  // 覆盖层在视口坐标里的实测高（含站点包含块缩放）。量不到（测试壳 / 未排版）给 0。
  function renderedOverlayHeight(el) {
    if (!el || typeof el.getBoundingClientRect !== 'function') return 0;
    try {
      var b = el.getBoundingClientRect();
      return b && isFinite(b.height) && b.height > 0 ? b.height : 0;
    } catch (_) {
      return 0;
    }
  }

  // 自适应缩放：把整句缩放到「底板里刚好放下」（实现在 subtitle-style.js fitTextInto，与
  // options 预览共用）。每 200ms 的 tick 都会路过 placeOverlay，所以按「句子 + 底板像素」记忆：
  // 没变就一轮都不跑——每轮都要读 scrollHeight，那是一次强制同步重排。
  var overlayFitKey = null;
  // 节点上当前是否实际写着一个非 1 的倍率。记忆键管「要不要重算」，它管「要不要清」——
  // 两者不能合并：关掉开关走的是 applySubtitlePreferences，那里刚把记忆键置空，再拿记忆键
  // 当「没写过」就会把上一句算出的倍率永久留在节点上；反过来每个 tick 都无条件清一次，又违反了
  // 「同一份设置不重复写 style」。
  var overlayFitApplied = false;
  function fitOverlayText(el, style, frame) {
    var SUB = window.fushiSubtitleStyle;
    var text = st.overlayTextEl;
    if (!el || !text || !SUB || typeof SUB.fitTextInto !== 'function') return;
    if (!SUB.fitEnabled(style)) {
      // 关掉自适应 / 底板改回随内容：把倍率交还 CSS，字号回到用户设的「大小」。
      overlayFitKey = null;
      if (overlayFitApplied) { SUB.applyFit(el, 1); overlayFitApplied = false; }
      return;
    }
    var box = SUB.boxPx(style, frame);
    if (!(box.minHeight > 0)) return;
    var key = st.overlayRenderedCues.map(function (cue) {
      return (cue.text || '') + '|' + (cue.ruby || '');
    }).join('\n') + '|' + box.width + 'x' + box.minHeight;
    if (key === overlayFitKey) return;
    overlayFitKey = key;
    overlayFitApplied = SUB.fitTextInto(el, text, style, frame) !== 1;
  }

  // 把拖到的像素点夹回视频盒内再换算成分数：中心至少离视频左右缘 8px；底边锚不低于视频底缘、
  // 不高于「文本块整个还在视频里」的那条线（块高未知/为 0 时退化为不高于视频顶缘）。
  function overlayPosFromPoint(el, rect, cx, by) {
    var pad = Math.min(8, rect.width / 2);
    cx = Math.min(rect.right - pad, Math.max(rect.left + pad, cx));
    var h = el && typeof el.offsetHeight === 'number' ? el.offsetHeight : 0;
    var minBy = rect.top + Math.min(h, rect.height);
    by = Math.min(rect.bottom, Math.max(minBy, by));
    return { x: (cx - rect.left) / rect.width, y: (by - rect.top) / rect.height };
  }

  // ── 覆盖层拖拽：按住字幕拖动即挪位；松手按视频分数坐标持久化，点击（位移 < 阈值）仍是查词 ──
  // 监听挂 window 而不只靠 setPointerCapture：老内核上 capture 静默失败过（见 mobile-drawer.js），
  // 挂 window 全程收得到 move/up；capture 仍尝试一下，多一层保险。
  function overlayPointerDown(e) {
    if (e.button !== undefined && e.button !== null && e.button !== 0) return;
    // 按在缩放把手上是改尺寸，不是挪位——触屏整块可拖那条路也必须先让开，否则把手在触屏上
    // 永远只会把字幕拖走（用户看到「右下角拉不动，一碰就整条跑了」）。
    if (isOverlayResize(e.target)) return;
    // 鼠标：只有按在拖柄上才是挪字幕，按在文字上是原生拖选（复制）——两者都要，不能让挪位
    // 独占整块。触屏/触控笔没有拖选，整块仍可拖（长按选词由系统菜单管）。
    var touchLike = !!e.pointerType && e.pointerType !== 'mouse';
    if (!touchLike && !isOverlayGrip(e.target)) return;
    if (st.overlayDrag) endOverlayDrag(false);
    st.overlayDragMoved = false;
    var from = st.overlayPos || OVERLAY_POS_DEFAULT;
    st.overlayDrag = {
      id: e.pointerId, x0: e.clientX, y0: e.clientY,
      from: from, pos: null, moved: false,
    };
    window.addEventListener('pointermove', overlayPointerMove);
    window.addEventListener('pointerup', overlayPointerUp);
    window.addEventListener('pointercancel', overlayPointerCancel);
    try { if (st.overlayEl) st.overlayEl.setPointerCapture(e.pointerId); } catch (_) {}
    // 不 preventDefault：让点击/取词的默认链路照常；过阈值进入拖动后才接管。
  }
  function overlayPointerMove(e) {
    var d = st.overlayDrag;
    if (!d || e.pointerId !== d.id) return;
    var dx = e.clientX - d.x0, dy = e.clientY - d.y0;
    if (!d.moved) {
      if (dx * dx + dy * dy < OVERLAY_DRAG_THRESHOLD * OVERLAY_DRAG_THRESHOLD) return;
      d.moved = true;
      if (st.overlayEl) st.overlayEl.setAttribute('data-dragging', '');
      // 过阈值前浏览器可能已经拉出一小段文字选区（覆盖层 user-select:text），拖动一开始就清掉。
      try { window.getSelection().removeAllRanges(); } catch (_) {}
    }
    var video = videoEl();
    if (!video || typeof video.getBoundingClientRect !== 'function') return;
    var rect = video.getBoundingClientRect();
    if (!rect || rect.width <= 0 || rect.height <= 0) return;
    d.pos = overlayPosFromPoint(st.overlayEl, rect,
      rect.left + rect.width * d.from.x + dx, rect.top + rect.height * d.from.y + dy);
    if (st.overlayEl && st.overlayCues.length) placeOverlay(st.overlayEl, rect, d.pos);
    try { e.preventDefault(); } catch (_) {}
  }
  function overlayPointerUp(e) {
    var d = st.overlayDrag;
    if (!d || e.pointerId !== d.id) return;
    endOverlayDrag(true);
  }
  function overlayPointerCancel(e) {
    var d = st.overlayDrag;
    if (!d || e.pointerId !== d.id) return;
    endOverlayDrag(false);
  }
  // commit=true：把会话位置写成用户位置并持久化；false（取消/面板关闭）：丢弃、回到原位。
  function endOverlayDrag(commit) {
    var d = st.overlayDrag;
    if (!d) return;
    st.overlayDrag = null;
    window.removeEventListener('pointermove', overlayPointerMove);
    window.removeEventListener('pointerup', overlayPointerUp);
    window.removeEventListener('pointercancel', overlayPointerCancel);
    if (st.overlayEl) {
      try { st.overlayEl.removeAttribute('data-dragging'); } catch (_) {}
    }
    if (!d.moved) return;
    // 真拖过：紧随其后的那次合成 click 要吞掉（不查词）。下一次 pointerdown 会清这个标记，
    // 所以拖出界没产生 click 也不会误吞后面无关的点击。
    st.overlayDragMoved = true;
    if (commit && d.pos) {
      st.overlayPos = d.pos;
      var patch = {};
      patch[OVERLAY_POS_KEY] = d.pos;
      try { chrome.storage.local.set(patch); } catch (_) {}
    }
    if (st.overlayCues.length) updateSubtitleOverlay(st.overlayCues, st.overlaySecondaryCount);
  }

  // ── 覆盖层缩放：右下角把手拖拽改底板大小（与查词弹窗右下角把手同一手势） ──
  //
  // 锚点约定：覆盖层是「水平中心 + 底边」锚定的（transform: translate(-50%,-100%)），而一个
  // 右下角把手该有的手感是**左上角钉住、右下角跟手**。所以一次拖拽同时改两样东西：尺寸
  // （subtitleStyle.boxWidth/boxHeight，视频盒百分比）和位置（subtitleOverlayPosition，让左上角
  // 停在原处）。两者各自落进自己既有的真相源，不新增第三份尺寸存档。
  //
  // 尺寸的夹取全部走 subtitle-style.js 的 boxFromPx（= options 两根滑杆的同一处 clampBox），
  // 拖拽写不出滑杆写不出的值。
  function overlayResizePointerDown(e) {
    if (e.button !== undefined && e.button !== null && e.button !== 0) return;
    var SUB = window.fushiSubtitleStyle;
    if (!SUB || typeof SUB.boxFromPx !== 'function') return;
    var el = st.overlayEl;
    var video = videoEl();
    if (!el || !video || typeof video.getBoundingClientRect !== 'function') return;
    var rect = video.getBoundingClientRect();
    if (!rect || rect.width <= 0 || rect.height <= 0) return;
    var box = typeof el.getBoundingClientRect === 'function' ? el.getBoundingClientRect() : null;
    if (!box || !(box.width > 0) || !(box.height > 0)) return;
    if (st.overlayDrag) endOverlayDrag(false);
    if (st.overlayResize) endOverlayResize(false);
    st.overlayDragMoved = false;
    st.overlayResize = {
      id: e.pointerId,
      // 钉住的左上角（视口坐标）；拖拽全程不动，尺寸与位置都由它 + 指针算出来。
      left: box.left, top: box.top,
      // 按下点：与挪位拖柄同一条 [OVERLAY_DRAG_THRESHOLD] 位移门用的参照。
      startX: e.clientX, startY: e.clientY,
      style: null, pos: null, moved: false,
    };
    window.addEventListener('pointermove', overlayResizePointerMove);
    window.addEventListener('pointerup', overlayResizePointerUp);
    window.addEventListener('pointercancel', overlayResizePointerCancel);
    try { st.overlayResizeEl.setPointerCapture(e.pointerId); } catch (_) {}
    // 把手上的按下不该冒泡给宿主播放器（Netflix/YouTube 会当「点画面」暂停），也不该让
    // 浏览器顺手拉选区。
    try { e.stopPropagation(); e.preventDefault(); } catch (_) {}
  }

  function overlayResizePointerMove(e) {
    var d = st.overlayResize;
    if (!d || e.pointerId !== d.id) return;
    var SUB = window.fushiSubtitleStyle;
    var video = videoEl();
    if (!SUB || !video || typeof video.getBoundingClientRect !== 'function') return;
    var rect = video.getBoundingClientRect();
    if (!rect || rect.width <= 0 || rect.height <= 0) return;
    if (!d.moved) {
      // 位移门（与挪位拖柄同一条 [OVERLAY_DRAG_THRESHOLD]）：缺了它，「点一下把手」
      // 或触屏上双击复位的每一次按下，都会在第一个 pointermove 上无条件 commit——
      // 把 boxWidth/boxHeight 从「随内容」(0) 静默写成当前实测尺寸。之后长句在这个
      // 固定窄盒里折行，fitTextInto 一路压到下限，用户看到的是「碰了下右下角，字幕
      // 突然变成小蚂蚁」。触屏上把手是唯一的改大小入口，抖动概率更高。
      var ddx = e.clientX - d.startX;
      var ddy = e.clientY - d.startY;
      if (ddx * ddx + ddy * ddy < OVERLAY_DRAG_THRESHOLD * OVERLAY_DRAG_THRESHOLD) {
        return;
      }
      d.moved = true;
      if (st.overlayEl) st.overlayEl.setAttribute('data-resizing', '');
      try { window.getSelection().removeAllRanges(); } catch (_) {}
    }
    // 指针先夹进视频盒：拖到画面外不该换来一个探出画面的底板（宽高自己还有上下限，但那是
    // 百分比上限，落在靠边的位置上照样能探出去）。
    var px = Math.min(rect.right, Math.max(rect.left, e.clientX));
    var py = Math.min(rect.bottom, Math.max(rect.top, e.clientY));
    var box = SUB.boxFromPx(px - d.left, py - d.top, rect);
    if (!box) return;
    var base = st.overlayStyle && typeof st.overlayStyle === 'object' ? st.overlayStyle : {};
    var next = SUB.normalize(Object.assign({}, base, box));
    // 夹取后的真实像素（不是指针位置）才是左上角钉住时该有的中心 / 底边——否则一旦撞上下限，
    // 盒子的实际边缘与用户持续移动的指针就会脱节，松手位置也跟着漂。
    var pxBox = SUB.boxPx(next, rect);
    var wpx = pxBox.width > 0 ? pxBox.width : (px - d.left);
    var hpx = pxBox.minHeight > 0 ? pxBox.minHeight : (py - d.top);
    d.style = next;
    d.pos = clampOverlayPos({
      x: (d.left + wpx / 2 - rect.left) / rect.width,
      y: (d.top + hpx - rect.top) / rect.height,
    });
    if (st.overlayEl && st.overlayCues.length) {
      placeOverlay(st.overlayEl, rect, d.pos);
      // BUG-3450：hpx 只是「设想的」高（min-height）。底板实测可能更高——自适应缩放压到下限
      // 仍放不下的长句、站点 CSS 把它撑高（anichan 全屏的 `.wp-stage.fs>*{height:100%}`）。
      // 底边锚 = 设想高时，多出来的那截全部往上长：每拖一次左上角就上移一截，在全屏里一次就把
      // y 算成负数夹到 0（字幕长在视频顶缘上方、飞出屏幕，而这份位置是全站共用的）。
      // 按实测高把底边重新落到「钉住的左上角 + 真实高」。
      var realH = renderedOverlayHeight(st.overlayEl);
      if (realH > 0 && Math.abs(realH - hpx) > 0.5) {
        d.pos = clampOverlayPos({ x: d.pos.x, y: (d.top + realH - rect.top) / rect.height });
        placeOverlay(st.overlayEl, rect, d.pos);
      }
    }
    try { e.preventDefault(); } catch (_) {}
  }

  function overlayResizePointerUp(e) {
    var d = st.overlayResize;
    if (!d || e.pointerId !== d.id) return;
    endOverlayResize(true);
  }
  function overlayResizePointerCancel(e) {
    var d = st.overlayResize;
    if (!d || e.pointerId !== d.id) return;
    endOverlayResize(false);
  }

  // commit=true：把会话里的尺寸 + 位置写成用户设置并落盘；false（取消/面板关闭）：丢弃回原样。
  function endOverlayResize(commit) {
    var d = st.overlayResize;
    if (!d) return;
    st.overlayResize = null;
    window.removeEventListener('pointermove', overlayResizePointerMove);
    window.removeEventListener('pointerup', overlayResizePointerUp);
    window.removeEventListener('pointercancel', overlayResizePointerCancel);
    if (st.overlayEl) {
      try { st.overlayEl.removeAttribute('data-resizing'); } catch (_) {}
    }
    if (!d.moved) return;
    // 真拖过：吞掉紧随其后的合成 click（否则每次缩放完都顺手查一次词）。
    st.overlayDragMoved = true;
    if (commit && d.style) {
      st.overlayStyle = d.style;
      writeOverlayStyle(d.style);
      if (d.pos) {
        st.overlayPos = d.pos;
        var patch = {};
        patch[OVERLAY_POS_KEY] = d.pos;
        try { chrome.storage.local.set(patch); } catch (_) {}
      }
    }
    overlayFitKey = null; // 尺寸变了（或被撤销）：下一次重摆必须重算自适应倍率
    if (st.overlayCues.length) updateSubtitleOverlay(st.overlayCues, st.overlaySecondaryCount);
  }

  // 双击把手：底板宽高回到「随内容」，位置不动。
  function resetOverlayBox() {
    var SUB = window.fushiSubtitleStyle;
    if (!SUB) return;
    var base = st.overlayStyle && typeof st.overlayStyle === 'object' ? st.overlayStyle : {};
    if (!(SUB.normalize(base).boxWidth > 0) && !(SUB.normalize(base).boxHeight > 0)) return;
    var next = SUB.normalize(Object.assign({}, base, { boxWidth: 0, boxHeight: 0 }));
    st.overlayStyle = next;
    writeOverlayStyle(next);
    overlayFitKey = null;
    if (st.overlayEl) { SUB.applyFit(st.overlayEl, 1); overlayFitApplied = false; }
    if (st.overlayCues.length) updateSubtitleOverlay(st.overlayCues, st.overlaySecondaryCount);
  }

  // 落盘外观设置。与 options 页同一约定：整份回到默认就删键（而不是存一份等值副本），
  // 免得以后改默认值时老用户被旧副本钉住。
  function writeOverlayStyle(style) {
    var SUB = window.fushiSubtitleStyle;
    if (!SUB) return;
    try {
      if (SUB.isDefault(style)) chrome.storage.local.remove(OVERLAY_STYLE_KEY);
      else {
        var patch = {};
        patch[OVERLAY_STYLE_KEY] = style;
        chrome.storage.local.set(patch);
      }
    } catch (_) {}
  }

  // 分数位置的公共夹取（拖拽落点走 overlayPosFromPoint，缩放算出来的锚点走这里）。
  function clampOverlayPos(pos) {
    return {
      x: Math.min(1, Math.max(0, pos.x)),
      y: Math.min(1, Math.max(0, pos.y)),
    };
  }

  function firstCueAfter(ms) {
    var lo = 0, hi = st.cues.length - 1, ans = -1;
    while (lo <= hi) {
      var mid = (lo + hi) >> 1;
      if (st.cues[mid].startMs > ms) { ans = mid; hi = mid - 1; } else { lo = mid + 1; }
    }
    return ans;
  }

  // 侧边栏打不开时给用户的可见出路。chrome.sidePanel.open() 要求瞬态用户激活，而内容脚本
  // 既没有 sidePanel API，用户激活也不随 runtime 消息传到 service worker——页面内的按键/拖放
  // 因此永远开不了原生侧边栏。与其静默什么都不发生，不如直说唯一可用入口。
  var panelHintAt = 0;
  function hintPanelOpen(unsupported) {
    var now = Date.now();
    if (now - panelHintAt < 3000) return; // 同一次操作只提示一次，避免连点刷屏
    panelHintAt = now;
    toast(tr(unsupported ? 'panel_unsupported_hint' : 'panel_open_hint'));
  }

  // notify=true：这是用户显式的「打开侧边栏」动作，失败必须给可见提示。
  // notify 省略：只是顺带刷新（加载外挂字幕、拖放落地），失败不抢占它们自己的 toast。
  // 返回值 = 是否已经把这次交互「办成了」。桌面内容脚本这一侧永远办不成（原因见上）恒 false，
  // video-shortcuts.js 据此不 preventDefault 放行站点；触屏抽屉真开了才返回 true（吞键合理）。
  function showPanel(notify) {
    refreshHeadless();
    // 触屏设备没有 chrome.sidePanel（桌面独有 API）：页内抽屉契约存在（mobile-drawer.js）
    // 就改拉抽屉，并如实返回 true——抽屉确实开了，Shift+S 该吞键。桌面契约恒缺失，原样走。
    try {
      if (typeof window.fushiMobileDrawerOpen === 'function' && window.fushiMobileDrawerOpen()) {
        if (notify) toast(tr('panel_opened'));
        return true;
      }
    } catch (_) {}
    try {
      chrome.runtime.sendMessage({ type: 'openSubtitleSidePanel' }, function (resp) {
        var failed = true;
        try { failed = !!chrome.runtime.lastError || !resp || resp.ok !== true; } catch (_) {}
        // 浏览器根本没有侧边栏（安卓）：指向页内抽屉，别让用户去点一个打不开侧边栏的图标。
        if (failed && notify) hintPanelOpen(!!resp && resp.error === 'side-panel-unavailable');
      });
    } catch (_) { if (notify) hintPanelOpen(); }
    return false;
  }

  // Side Panel 读取的无 DOM 状态刷新。这里保留 live→整集轨自动升级、任意轨偏移和
  // 覆盖字幕逻辑，但不创建列表节点、不修改宿主页面布局。
  function refreshHeadless() {
    if (st.videoId !== videoKey()) secondaryKey = null;
    st.videoId = videoKey();
    if (st.externalRestoredFor !== st.videoId) restoreExternalTracks(st.videoId);
    var tracks = tracksForVideo();
    var active = fushiResolveActiveSubtitleTrack(tracks, st.activeLang, LIVE_LANG);
    st.activeLang = active ? active.lang : null;
    requestLazyIfPending(active);
    if (secondaryKey === activeTrackKey()) secondaryKey = null;
    requestLazyIfPending(secondaryTrack(tracks));
    var off = trackOffset(active ? active.key : null);
    st.cues = active ? shiftedCues(active.cues, off) : [];
    st.currentIndex = -1;
    tick();
    return tracks;
  }

  // ── B（asb 招牌）：加载用户外挂字幕文件 + 时轴偏移微调 ──
  function toast(msg) {
    try { if (typeof window.fushiToast === 'function') window.fushiToast(msg); } catch (_) {}
  }
  function isExternalLang(lang) {
    return typeof lang === 'string' && lang.indexOf(EXT_PREFIX) === 0;
  }

  // ── 外挂字幕持久化（反馈 HlBC5BcpED：「查字幕」/ 拖入 / 选文件装上的外挂轨刷新后消失）──
  // 根因：外挂轨只写进页面内存 window.fushiEpisodeCues（applyExternalSubtitle），页面一刷新
  // content script 重建、store 归空。现按视频身份（videoKey()，与轨 key 同一把）存进
  // chrome.storage.local：账本 EXTERNAL_INDEX_KEY（LRU，规则见 subtitle-adapters.js
  // fushiPlanExternalSubtitleSave）+ 每轨一条正文键；偏移随轨一起记。
  var EXTERNAL_INDEX_KEY = 'externalSubtitleIndex';
  var EXTERNAL_DATA_PREFIX = 'externalSubtitle:';
  var EXTERNAL_LIMITS = { maxEntries: 40, maxBytes: 4 * 1024 * 1024, maxEntryBytes: 1536 * 1024 };
  function storageGet(keys, cb) {
    try {
      var p = chrome.storage.local.get(keys);
      if (p && typeof p.then === 'function') {
        p.then(function (v) { cb(v || {}); }, function () { cb({}); });
      } else {
        chrome.storage.local.get(keys, function (v) { cb(v || {}); });
      }
    } catch (_) { cb({}); }
  }
  function utf8Bytes(text) {
    if (typeof TextEncoder === 'function') return new TextEncoder().encode(text).length;
    return text.length * 3;
  }
  function persistExternalTrack(video, label, cues) {
    if (typeof fushiPlanExternalSubtitleSave !== 'function') return;
    var id = EXTERNAL_DATA_PREFIX + video + '|' + label;
    var json;
    try { json = JSON.stringify(cues); } catch (_) { return; }
    var entry = { id: id, video: video, label: label, bytes: utf8Bytes(json), at: Date.now(), offsetMs: 0 };
    storageGet(EXTERNAL_INDEX_KEY, function (got) {
      var plan = fushiPlanExternalSubtitleSave(got[EXTERNAL_INDEX_KEY], entry, EXTERNAL_LIMITS);
      var patch = {};
      patch[EXTERNAL_INDEX_KEY] = plan.index;
      if (plan.stored) patch[id] = { video: video, label: label, cues: cues };
      try {
        if (plan.evicted.length) chrome.storage.local.remove(plan.evicted);
        chrome.storage.local.set(patch);
      } catch (_) {}
    });
  }
  // 轨 key 的偏移变了：若是已落盘的外挂轨，把偏移写回账本（刷新后连同偏移一起恢复）。
  function persistExternalOffset(key) {
    if (typeof key !== 'string' || key.indexOf('|' + EXT_PREFIX) < 0) return;
    var id = EXTERNAL_DATA_PREFIX + key;
    var value = st.trackOffsets[key] || 0;
    storageGet(EXTERNAL_INDEX_KEY, function (got) {
      var index = got[EXTERNAL_INDEX_KEY];
      if (!Array.isArray(index)) return;
      var hit = false;
      for (var i = 0; i < index.length; i++) {
        if (index[i] && index[i].id === id) { index[i].offsetMs = value; hit = true; }
      }
      if (!hit) return;
      var patch = {};
      patch[EXTERNAL_INDEX_KEY] = index;
      try { chrome.storage.local.set(patch); } catch (_) {}
    });
  }
  // 当前视频的外挂轨从 storage 装回 store；每个视频身份只装一次（refreshHeadless 入口调用）。
  // 装回后若用户还没选外挂轨，切到最近装的那条——刷新前看的就是它。
  function restoreExternalTracks(video) {
    st.externalRestoredFor = video;
    storageGet(EXTERNAL_INDEX_KEY, function (got) {
      var index = Array.isArray(got[EXTERNAL_INDEX_KEY]) ? got[EXTERNAL_INDEX_KEY] : [];
      var mine = [];
      for (var i = 0; i < index.length; i++) {
        var e = index[i];
        if (e && e.video === video && typeof e.id === 'string' && typeof e.label === 'string') mine.push(e);
      }
      if (!mine.length) return;
      storageGet(mine.map(function (e) { return e.id; }), function (data) {
        if (videoKey() !== video) return; // 读盘期间已切走（SPA 换集）
        var store = window.fushiEpisodeCues || (window.fushiEpisodeCues = Object.create(null));
        var restored = null;
        var missing = [];
        var now = Date.now();
        for (var j = 0; j < mine.length; j++) {
          var entry = mine[j];
          var saved = data[entry.id];
          if (!saved || !Array.isArray(saved.cues) || !saved.cues.length) { missing.push(entry.id); continue; }
          var key = video + '|' + entry.label;
          if (!store[key]) store[key] = saved.cues;
          if (typeof entry.offsetMs === 'number' && entry.offsetMs && st.trackOffsets[key] == null) {
            st.trackOffsets[key] = entry.offsetMs;
          }
          entry.at = now;
          restored = entry; // 账本从旧到新：最后一条 = 最近装的
        }
        // 账本自愈 + LRU 续命：正文缺失（写盘失败 / 被外部清掉）的条目剔除，本视频的条目挪到最新端。
        var next = [];
        for (var k = 0; k < index.length; k++) {
          var item = index[k];
          if (!item || item.video === video) continue;
          next.push(item);
        }
        for (var m = 0; m < mine.length; m++) {
          if (missing.indexOf(mine[m].id) < 0) next.push(mine[m]);
        }
        var patch = {};
        patch[EXTERNAL_INDEX_KEY] = next;
        try { chrome.storage.local.set(patch); } catch (_) {}
        if (!restored) return;
        if (!isExternalLang(st.activeLang)) st.activeLang = restored.label;
        if (st.enabled) refreshHeadless();
      });
    });
  }
  function loadSubtitleFile(file) {
    if (file && typeof file.size === 'number' && file.size > 8 * 1024 * 1024) {
      toast(tr('subtitle_file_too_large'));
      return;
    }
    var reader = new FileReader();
    reader.onload = function () {
      var content = String(reader.result || '');
      try {
        chrome.runtime.sendMessage(
          { type: 'parseSubtitle', filename: file.name, content: content },
          function (resp) {
            try {
              if (chrome.runtime.lastError) { toast(tr('subtitle_load_failed_offline')); return; }
              applyExternalSubtitle(file.name, resp);
            } catch (_) {}
          });
      } catch (_) { toast(tr('subtitle_load_failed')); }
    };
    reader.onerror = function () { toast(tr('subtitle_read_failed')); };
    try { reader.readAsText(file); } catch (_) { toast(tr('subtitle_read_failed')); }
  }
  function applyExternalSubtitle(filename, resp) {
    if (!resp || !resp.ok || !resp.data) { toast(connectionFailureText(resp, tr('subtitle_parse_failed'))); return; }
    if (resp.data.error === 'unsupported') { toast(tr('subtitle_unsupported_format')); return; }
    var raw = Array.isArray(resp.data.cues) ? resp.data.cues : [];
    var base = [];
    for (var i = 0; i < raw.length; i++) {
      var c = raw[i];
      if (!c || typeof c.startMs !== 'number' || typeof c.endMs !== 'number') continue;
      var text = String(c.text || '');
      if (!text) continue;
      base.push({ startMs: c.startMs, endMs: c.endMs, text: text });
    }
    if (!base.length) { toast(tr('subtitle_empty')); return; }
    var label = EXT_PREFIX + String(filename).replace(/\|/g, '_');
    var video = videoKey();
    var key = video + '|' + label;
    // 外挂轨与检测轨同构：store 存原始 cue，偏移走统一的读取侧 trackOffsets（重新加载即归零）。
    var store = window.fushiEpisodeCues || (window.fushiEpisodeCues = Object.create(null));
    store[key] = base;
    delete st.trackOffsets[key];
    // 反馈 HlBC5BcpED：store 只是页面内存，刷新即丢——按视频身份落盘，刷新后 refreshHeadless 自动装回。
    persistExternalTrack(video, label, base);
    st.activeLang = label;
    // BUG-3145：装外挂轨 = 用户明确要在这个视频上看 Fushi 字幕。字幕能力总门（SETTING_KEY，
    // 缺省关）没开时 tick() 直接返回、覆盖层一个字都不画——从 Chrome 自己的侧边栏入口或
    // 「查字幕」装轨都会落到这里，用户只看到「已加载 N 条」却什么都不显示，要把「Fushi 字幕」
    // 拨关再拨开（那一下顺带写开总门）才出来。拖放入口（drop 监听）本就先开门，这里补齐其余入口。
    if (!st.enabled) {
      try { var gate = {}; gate[SETTING_KEY] = true; chrome.storage.local.set(gate); } catch (_) {}
      applyEnabled(true);
    }
    showPanel();
    toast(tr('subtitle_external_loaded', { n: base.length }));
  }

  function connectionFailureText(resp, fallback) {
    var f = window.FUSHI_CONNECTION.failure(resp);
    return f ? f.text : fallback;
  }

  function isSubtitleFile(file) {
    return !!(file && /\.(srt|ass|ssa|vtt)$/i.test(String(file.name || '')));
  }

  // 拖放导入的生效判据：这一页确实在放视频。没有 <video> 的普通网页（网盘上传、邮箱附件、
  // 图床）一律不介入——连 dragover 的 preventDefault 都不做，宿主页的拖放行为零改动。
  function dragDropActive() { return st.dragDropEnabled && !!videoEl(); }

  function showDropHint() {
    if (!st.dropHint) {
      st.dropHint = document.createElement('div');
      st.dropHint.id = 'fushi-subtitle-drop-hint';
      st.dropHint.textContent = tr('subtitle_drop_hint');
      if (window.fushiTheme && typeof window.fushiTheme.stampStyle === 'function') window.fushiTheme.stampStyle(st.dropHint);
    }
    if (typeof st.dropHint.setAttribute === 'function') {
      st.dropHint.setAttribute('data-theme', resolveTheme());
      // 外观风格（液态玻璃 / M3E），与 content.js toast 同一判据。
      st.dropHint.setAttribute('data-style', window.fushiTheme && window.fushiTheme.style === 'glass' ? 'glass' : 'm3e');
    }
    var parent = parentForOverlay();
    if (st.dropHint.parentNode !== parent) parent.appendChild(st.dropHint);
  }

  function hideDropHint() {
    if (st.dropHint && st.dropHint.parentNode) st.dropHint.parentNode.removeChild(st.dropHint);
  }

  function filesFromTransfer(dt) {
    var out = [];
    var files = dt && dt.files ? dt.files : [];
    for (var i = 0; i < files.length; i++) if (isSubtitleFile(files[i])) out.push(files[i]);
    return out;
  }

  document.addEventListener('dragover', function (e) {
    if (!dragDropActive() || !e.dataTransfer) return;
    var hasFiles = e.dataTransfer.types && Array.prototype.indexOf.call(e.dataTransfer.types, 'Files') >= 0;
    if (!hasFiles) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = 'copy';
    showDropHint();
  }, true);
  document.addEventListener('dragleave', function (e) {
    if (!e.relatedTarget) hideDropHint();
  }, true);
  document.addEventListener('drop', function (e) {
    if (!dragDropActive()) return;
    var files = filesFromTransfer(e.dataTransfer);
    hideDropHint();
    if (!files.length) return;
    e.preventDefault();
    if (!st.enabled) {
      try { chrome.storage.local.set({ netflixSubtitlePanel: true }); } catch (_) {}
      applyEnabled(true);
    } else {
      showPanel();
    }
    for (var i = 0; i < files.length; i++) loadSubtitleFile(files[i]);
  }, true);
  // ── asb 移植：快捷键执行端 ──
  // video-shortcuts.js（同隔离世界、本文件之后加载）判定按键 → 调这里执行。控制器持有轨/偏移/
  // 模式状态，所以动作收敛在本文件；侧边栏未打开（甚至未启用）时快捷键也要能用——此时隐式选
  // 当前视频的第一条轨。返回 true = 已接管（调用方 preventDefault），false = 放行给站点。
  function lastCueStartBefore(ms) {
    var lo = 0, hi = st.cues.length - 1, ans = -1;
    while (lo <= hi) {
      var mid = (lo + hi) >> 1;
      if (st.cues[mid].startMs < ms) { ans = mid; lo = mid + 1; } else { hi = mid - 1; }
    }
    return ans;
  }
  // 侧边栏没开时 st.cues 可能为空/过期：从 store 重取当前轨（含读取侧偏移）。
  function recomputeShortcutCues() {
    var tracks = tracksForVideo();
    var active = null;
    for (var i = 0; i < tracks.length; i++) if (tracks[i].lang === st.activeLang) active = tracks[i];
    if (!active && tracks.length) { st.activeLang = tracks[0].lang; active = tracks[0]; }
    st.cues = active ? shiftedCues(active.cues, trackOffset(active.key)) : [];
  }
  // 上一句 / 下一句的 seek 锚点（对齐 App 视频页的 _seekTargetCueIndex）：Netflix 的 player.seek /
  // HTML5 的 currentTime 常落在目标句 startMs 前几毫秒；相邻两句首尾相接时，按位置会认成「还在
  // 前一句」，再按上一句就一次跨两句。锚点只在「当前位置紧贴锚句句首之前」时生效，换轨（st.cues
  // 换了数组）即失效。
  var SHORTCUT_SEEK_ANCHOR_SLACK_MS = 200;
  var shortcutSeekAnchor = null;
  function shortcutSeekToCue(i) {
    shortcutSeekAnchor = { cues: st.cues, index: i };
    seekTo(st.cues[i].startMs);
  }
  // 当前所在句：锚点优先，其次按位置；落在句间空隙返回 -1。
  function shortcutCurrentCueIndex(now) {
    var a = shortcutSeekAnchor;
    if (a && a.cues === st.cues && a.index < st.cues.length) {
      var c = st.cues[a.index];
      if (now >= c.startMs - SHORTCUT_SEEK_ANCHOR_SLACK_MS && now < c.endMs) return a.index;
    }
    return cueIndexAt(st.cues, now);
  }
  // 上一句（DudosCydv0）：严格的「当前句的前一条」，与 App 视频页 prevCueIndexFor / 有声书
  // _prevCueIndex 同口径（BUG-3791 撤掉了「已播超过阈值先回句首」的音乐播放器语义）。旧实现
  // lastCueStartBefore(now - 600) 在进句超过 600ms 时命中的是本句自己，回到句首后时间继续走，
  // 两次按键间隔一过 600ms 又只回本句，永远到不了上一句。重播本句走独立的 replay-cue。
  // - 在句 k 内 → k-1；首句内 → 不动作，返回 false 放行给站点；
  // - 句间空隙 → 刚播完的那句（起点早于当前时刻的最后一句）。
  function shortcutSeekPrev() {
    if (!st.cues.length) return false;
    var now = videoTimeMs();
    var cur = shortcutCurrentCueIndex(now);
    var i = cur >= 0 ? cur - 1 : lastCueStartBefore(now);
    if (i < 0) return false;
    shortcutSeekToCue(i);
    return true;
  }
  function shortcutSeekNext() {
    if (!st.cues.length) return false;
    var now = videoTimeMs();
    var cur = shortcutCurrentCueIndex(now);
    var i = cur >= 0 ? cur + 1 : firstCueAfter(now);
    if (i < 0 || i >= st.cues.length) return false;
    shortcutSeekToCue(i);
    return true;
  }
  // 重播本句：回句首**并起播**（Dbd86l4kA-，与 App 视频页同口径：重播类动作一律起播，
  // 只跳不播的是上一句 / 下一句）。
  function shortcutReplay() {
    if (!st.cues.length) return false;
    var now = videoTimeMs();
    var idx = cueIndexAt(st.cues, now);
    if (idx < 0) idx = lastCueStartBefore(now);
    if (idx < 0) return false;
    seekTo(st.cues[idx].startMs);
    var v = videoEl();
    if (v && v.paused) {
      try {
        var played = v.play();
        if (played && typeof played.catch === 'function') played.catch(function () {});
      } catch (_) {}
    }
    return true;
  }
  function shortcutOffset(deltaMs) {
    var key = activeTrackKey();
    if (!key || !st.cues.length) return false;
    if (deltaMs === 0) delete st.trackOffsets[key];
    else st.trackOffsets[key] = (st.trackOffsets[key] || 0) + deltaMs;
    persistExternalOffset(key);
    recomputeShortcutCues();
    toast(tr('subtitle_offset_toast', { offset: fmtOffset(trackOffset(key)) }));
    return true;
  }
  function shortcutCopyCue() {
    if (!st.cues.length) return false;
    var now = videoTimeMs();
    var idx = cueIndexAt(st.cues, now);
    if (idx < 0) idx = lastCueStartBefore(now);
    if (idx < 0) return false;
    var text = st.cues[idx].text;
    if (typeof navigator === 'undefined' || !navigator.clipboard ||
        typeof navigator.clipboard.writeText !== 'function') return false;
    Promise.resolve(navigator.clipboard.writeText(text)).catch(function () {});
    toast(tr('subtitle_copied', { text: text.length > 30 ? text.slice(0, 30) + '…' : text }));
    return true;
  }
  // 当前句（复制 / 收藏共用的取句口径）：正在显示的那句，字幕间隙里取刚过去的上一句。
  // 已应用用户设的时轴偏移（st.cues 是 shiftedCues），所以 startMs 就是画面上的时间点。
  function currentShortcutCue() {
    if (!st.cues.length) recomputeShortcutCues();
    if (!st.cues.length) return null;
    var now = videoTimeMs();
    var idx = cueIndexAt(st.cues, now);
    if (idx < 0) idx = lastCueStartBefore(now);
    if (idx < 0) return null;
    var c = st.cues[idx];
    return { text: c.text, startMs: c.startMs, endMs: c.endMs };
  }
  // 反馈 KGC1ifR1a3：收藏当前句进 Fushi 收藏夹（执行端在 video-favorite.js）。
  function shortcutFavoriteCue() {
    if (!window.fushiVideoFavorite || typeof window.fushiVideoFavorite.toggleCurrentCue !== 'function') return false;
    return window.fushiVideoFavorite.toggleCurrentCue() === true;
  }
  window.fushiSubtitleCurrentCue = function () {
    if (!videoEl()) return null;
    return currentShortcutCue();
  };
  function shortcutTogglePanel() {
    if (!st.enabled) {
      try { chrome.storage.local.set({ netflixSubtitlePanel: true }); } catch (_) {}
      applyEnabled(true);
    }
    // 原实现无条件 return true → video-shortcuts.js 据此 preventDefault：用户按下 Shift+S 后
    // 按键被吃、站点原生快捷键也没了、屏幕上什么都没发生。showPanel(true) 恒返回 false 并在
    // 打开失败时 toast 明确出路，这里如实透传：不吞按键 + 有可见反馈。
    return showPanel(true);
  }
  window.fushiSubtitleShortcut = function (action) {
    if (!videoEl()) return false;
    if (!st.cues.length) recomputeShortcutCues();
    switch (action) {
      case 'prev-cue': return shortcutSeekPrev();
      case 'next-cue': return shortcutSeekNext();
      case 'replay-cue': return shortcutReplay();
      case 'offset-minus': return shortcutOffset(-100);
      case 'offset-plus': return shortcutOffset(100);
      case 'offset-reset': return shortcutOffset(0);
      case 'copy-cue': return shortcutCopyCue();
      case 'favorite-cue': return shortcutFavoriteCue();
      case 'toggle-panel': return shortcutTogglePanel();
      // 隐藏字幕：状态与 style 注入由 content.js 独占（见那里的「所有权」注释）——侧边栏能力
      // 受 netflixSubtitlePanel 门控且默认关，状态放这里会导致「没开侧边栏就不能隐藏字幕」。
      // 这里只做转发，content.js 未就绪时返回 false（不吞按键，站点行为原样）。
      case 'toggle-subtitle-hide':
        return typeof window.fushiToggleSubtitleHiding === 'function'
          ? window.fushiToggleSubtitleHiding() === true
          : false;
    }
    return false;
  };

  // 按秒快退 / 快进（video-shortcuts.js 的 seek-back / seek-forward）：与字幕跳转共用 seekTo，
  // Netflix 因此同样走官方 player.seek。与字幕轨无关——没有 Fushi 字幕也能用。
  // 目标夹在 [0, 时长]（时长未知 / 直播只夹下界）。
  window.fushiSubtitleSeekBy = function (deltaMs) {
    var v = videoEl();
    if (!v || typeof deltaMs !== 'number' || !isFinite(deltaMs)) return false;
    var target = videoTimeMs() + deltaMs;
    var d = Number(v.duration);
    if (isFinite(d) && d > 0) target = Math.min(target, Math.floor(d * 1000));
    seekTo(target);
    return true;
  };

  // 兼容旧 content.js 的批量录制钩子。原生 Side Panel 不属于标签页画面，不再需要改网页宽度。
  window.fushiSubtitlePanelSuspendPush = function () {};
  window.fushiSubtitlePanelResumePush = function () {};

  // 制卡链路（content.js fushiFullTrackWindowAt）按播放时间到整轨取精确窗时要跟面板看到的
  // 是同一份：已应用用户设的时轴偏移，语言也是用户正在读的那条。live 伪轨不对外——它是
  // 降级来源，content.js 自己有 DOM 采样兜底，不需要绕经这里。
  window.fushiActiveFullTrack = function () {
    if (!st.activeLang || st.activeLang === LIVE_LANG) return null;
    if (!st.cues || !st.cues.length) return null;
    return { lang: st.activeLang, cues: st.cues };
  };

  // 学习统计的字幕门（study-tracker.js）唯一的状态来源。网页视频的观看时长默认只在
  // 「Fushi 真的在给用户出字幕」时才计：用户开着站点原生字幕、或者根本没有字幕的视频，
  // 沉浸时间对学习没有意义，混进统计只会把日语沉浸曲线稀释成刷视频曲线。
  //   showing = 当前活动轨是整集轨（Fushi 抓到的站点轨）或外挂字幕轨，且真有 cue。
  //             面板/侧边栏/覆盖层任一在用都会把 activeLang 设上（refreshHeadless），
  //             没打开过 Fushi 字幕的页面这里恒 false —— 这正是默认档要的语义。
  //   any     = 这个视频存在任何一条 Fushi 认得出的轨（含 DOM 采样 live 轨与按需加载的
  //             占位轨），不要求用户已经在读 —— 放宽档用。
  window.fushiSubtitleStudyState = function () {
    var tracks = [];
    try { tracks = tracksForVideo(); } catch (_) { tracks = []; }
    // st.enabled 必须进判据：applyEnabled(false) → sync() → teardownAll() 会撤掉
    // 覆盖层、放回站点原生字幕，但**不清** activeLang / cues（tick 在 !enabled 时
    // 直接 return，留着是为了重开时不用重抓）。不看它，用户看片中途关掉字幕面板后
    // 门仍报 showing=true，沉浸统计会一直计到换视频或刷新。
    var lang = st.enabled ? st.activeLang : null;
    var showing = !!(lang && lang !== LIVE_LANG && st.cues && st.cues.length);
    var any = showing;
    for (var i = 0; !any && i < tracks.length; i++) {
      if ((tracks[i].cues && tracks[i].cues.length) || tracks[i].pending) any = true;
    }
    return {
      showing: showing,
      any: any,
      lang: showing ? lang : null,
      external: showing && isExternalLang(lang),
    };
  };

  // 学习统计的字幕字数（反馈 jk4rTLHPZ_）：study-tracker.js 每条样本带上 [posMs] 这一刻
  // Fushi 正在出的那一句（st.cues 已套过时轴偏移，是视频轴），app 侧 VideoWatchTracker
  // 按与视频页同一道停留门计字。判据与 fushiSubtitleStudyState.showing 相同：只有 Fushi
  // 自己在出字幕时才给；落在句间空隙 / 没有活动轨返回 null。
  window.fushiSubtitleStudyCue = function (posMs) {
    var lang = st.enabled ? st.activeLang : null;
    if (!lang || lang === LIVE_LANG || !st.cues || !st.cues.length) return null;
    if (typeof posMs !== 'number' || !isFinite(posMs)) return null;
    var idx = cueIndexAt(st.cues, posMs);
    if (idx < 0) return null;
    var c = st.cues[idx];
    return { index: idx, startMs: c.startMs, endMs: c.endMs, text: String(c.text || '') };
  };

  window.fushiSubtitlePanelOnCues = function (key) {
    if (key) st.lazyFailed.delete(String(key));
    if (!st.enabled) return;
    refreshHeadless();
  };

  // 桥的 cuesFailed 回执（subtitle-providers.js：YouTube / 通用流媒体桥与 Netflix 同一出口）。
  // 只认还在等 cue 的占位轨；是当前活动轨就明确提示——不再静默停在「选中加载」。
  window.fushiSubtitlePanelOnTrackFailed = function (key, err) {
    key = String(key || '');
    // 只认自有键：继承属性（key='constructor' 之类）不能冒充已登记的占位轨。
    var lazy = window.fushiLazyTracks;
    if (!key || !lazy || !Object.prototype.hasOwnProperty.call(lazy, key) || !lazy[key]) return;
    st.lazyFailed.set(key, String(err || 'error'));
    if (st.lazyRequestedAt) delete st.lazyRequestedAt[key]; // 不再自动重试只由 lazyFailed 决定
    if (key !== activeTrackKey()) return;
    var label = (window.fushiTrackLabels && window.fushiTrackLabels[key]) || key.slice(key.indexOf('|') + 1);
    toast(tr('subtitle_track_load_failed', { track: label }));
  };

  function trackSignature(track) {
    var cues = track && track.cues || [];
    if (!cues.length) return '0';
    var first = cues[0];
    var last = cues[cues.length - 1];
    return [
      cues.length,
      first.startMs, first.endMs, first.text,
      last.startMs, last.endMs, last.text,
    ].join(':');
  }

  function sidePanelState(includeCues) {
    var tracks = refreshHeadless();
    var activeKey = activeTrackKey();
    return {
      ok: true,
      videoKey: videoKey(),
      hasVideo: !!videoEl(),
      // 站点桥报来的「这个视频有没有字幕」（'none' / 'login'），空列表据此说明原因；没报过为空串。
      availability: (window.fushiSubtitleAvailability && window.fushiSubtitleAvailability[videoKey()]) || '',
      activeLang: st.activeLang,
      secondaryLang: (secondaryTrack(tracks) || {}).lang || '',
      currentTimeMs: videoTimeMs(),
      offsetMs: trackOffset(activeKey),
      tracks: tracks.map(function (track) {
        return {
          lang: track.lang,
          label: track.lang === LIVE_LANG ? tr('track_live_label')
            : ((window.fushiTrackLabels && window.fushiTrackLabels[track.key]) || track.lang),
          length: track.cues.length,
          pending: !!track.pending,
          failed: !!(track.pending && st.lazyFailed.has(track.key)),
          signature: trackSignature(track),
        };
      }),
      cues: includeCues ? st.cues : null,
      // 反馈 KGC1ifR1a3：这个视频在 Fushi 收藏夹里的状态（侧边栏画 ☆/★）。
      favorites: (window.fushiVideoFavorite && typeof window.fushiVideoFavorite.snapshot === 'function')
        ? window.fushiVideoFavorite.snapshot() : null,
    };
  }

  // ── 播放器内嵌菜单（player-controls.js）的轨 / 偏移入口（用户群 10-09）──
  // 与 Side Panel 消息同一份状态与执行端：选轨就是 fushiSubtitleSidePanelSelectTrack，偏移就是
  // trackOffsets，不另起一条链路。菜单在视频画面上，所以选轨 / 填偏移是「就地看片」的入口。
  window.fushiSubtitleTrackList = function () {
    var state = sidePanelState(false);
    return {
      tracks: state.tracks,
      active: state.activeLang,
      offsetMs: state.offsetMs,
      hasVideo: state.hasVideo,
    };
  };
  // 选轨 = 用户明确要在这个视频上看这条 Fushi 字幕：总门没开时一并打开（同外挂轨安装）。
  window.fushiSubtitleSelectTrack = function (lang) {
    var wanted = String(lang || '');
    var available = tracksForVideo();
    var found = false;
    for (var i = 0; i < available.length; i++) {
      if (available[i].lang === wanted) { found = true; break; }
    }
    if (!found) return false;
    st.activeLang = wanted;
    retryLazyTrack(wanted);
    if (!st.enabled) {
      try { var gate = {}; gate[SETTING_KEY] = true; chrome.storage.local.set(gate); } catch (_) {}
      applyEnabled(true);
    } else {
      refreshHeadless();
    }
    return true;
  };
  // 绝对偏移（毫秒）：手填数值（app 视频页同款「直接输入」），盗版源片头多出几十秒时不必
  // 按几百下 ±0.1。0 = 复位。没有活动轨时返回 false（调用方提示，不吞）。
  window.fushiSubtitleSetOffset = function (ms) {
    if (!st.activeLang) refreshHeadless(); // 面板 / 侧边栏都没开过：先按同一规则挑出当前轨
    var key = activeTrackKey();
    var value = Math.round(Number(ms));
    if (!key || !isFinite(value)) return false;
    if (value === 0) delete st.trackOffsets[key];
    else st.trackOffsets[key] = value;
    persistExternalOffset(key);
    refreshHeadless();
    toast(tr('subtitle_offset_toast', { offset: fmtOffset(trackOffset(key)) }));
    return true;
  };

  // 当前轨的 cue（**已套读取侧偏移**，与覆盖层 / 侧边栏看到的同一份）。自动对轴（subtitle-align.js）
  // 拿它与听到的声音做互相关，算出的是「在当前偏移上再平移多少」。没有轨返回 []。
  window.fushiSubtitleActiveCues = function () {
    recomputeShortcutCues();
    return st.cues.slice();
  };

  // ── 手机视频遥控（Fushi app 内浏览器宿主专用）──────────────────────────────
  // app 内浏览器把「前台标签页的正片」登记成手机遥控的播放器（`fushiRemote*` 消息，app 侧
  // web_browser_video_remote.dart）。浏览器扩展本身从不发这三条消息，所以扩展里这一节不会
  // 被触发、零开销：视频事件监听只在第一次收到遥控消息时才挂。
  //
  // controlRevision 的语义与 app 原生播放器同（`VideoPlayerController.remoteControlRevision`）：
  // 「有人在电脑前做了一次显式播放控制」（播放 / 暂停 / 拖动）就 +1，手机据此判断「查词暂停后
  // 电脑前有没有人动过」、决定关弹窗时还续不续播。这里只计**不是遥控自己下发**的那部分
  // （遥控下发的那次由 app 侧自己计，见 expectPlaying / expectSeek）；试听播到句尾的自动停下
  // 也不计。
  var remote = {
    // remoteState 读状态期间为 true：见 requestLazyIfPending。
    passive: false,
    revision: 0,
    boundVideo: null,
    handlers: null,
    // 遥控刚下发、尚未在视频事件上兑现的目标播放态 / seek（兑现的那一下不计数）。
    expectPlaying: null,
    expectSeek: false,
    // 正在试听的区间（null = 没在试听）。
    range: null,
  };
  function remotePlaying(v) {
    return !!v && !v.paused && !v.ended;
  }
  function remoteStopRange(pause) {
    var r = remote.range;
    if (!r) return;
    remote.range = null;
    try { clearInterval(r.timer); } catch (_) {}
    if (pause) remoteSetPlaying(videoEl(), false);
  }
  function remoteOnPlayState(playing) {
    if (remote.expectPlaying === playing) { remote.expectPlaying = null; return; }
    remote.expectPlaying = null;
    remote.revision++;
    // 电脑前有人按了播放 / 暂停：试听作废（与原生 playRangeMs「中途控制即放弃」同）。
    remoteStopRange(false);
  }
  function remoteOnSeeking() {
    if (remote.expectSeek) { remote.expectSeek = false; return; }
    remote.revision++;
    remoteStopRange(false);
  }
  function remoteHandlers() {
    if (!remote.handlers) {
      remote.handlers = {
        play: function () { remoteOnPlayState(true); },
        pause: function () { remoteOnPlayState(false); },
        seeking: function () { remoteOnSeeking(); },
      };
    }
    return remote.handlers;
  }
  // 换了正片元素（单页应用换集 / 换清晰度重建 <video>）就把监听挪过去。
  function remoteWatch(v) {
    if (remote.boundVideo === (v || null)) return;
    var h = remoteHandlers();
    var old = remote.boundVideo;
    if (old && typeof old.removeEventListener === 'function') {
      for (var k in h) { try { old.removeEventListener(k, h[k]); } catch (_) {} }
    }
    remote.boundVideo = v || null;
    remote.expectPlaying = null;
    remote.expectSeek = false;
    if (v && typeof v.addEventListener === 'function') {
      for (var t in h) { try { v.addEventListener(t, h[t]); } catch (_) {} }
    }
  }
  function remoteSetPlaying(v, playing) {
    if (!v) return;
    // 只有真要翻转时才登记期望：已经是目标态时事件不会来，留着期望会吞掉下一次真手动操作。
    if (remotePlaying(v) !== playing) remote.expectPlaying = playing;
    try {
      if (playing) {
        var p = v.play();
        if (p && typeof p.catch === 'function') {
          p.catch(function () { if (remote.expectPlaying === true) remote.expectPlaying = null; });
        }
      } else {
        v.pause();
      }
    } catch (_) {
      remote.expectPlaying = null;
    }
  }
  function remoteSeek(ms) {
    // 只有真会触发 seeking 的那次才登记期望：没有正片元素时 seekTo 什么都不做，留着期望会
    // 吞掉下一次电脑前的真手动拖动（与 remoteSetPlaying 同理）。
    if (!videoEl()) return;
    remote.expectSeek = true;
    seekTo(ms);
  }
  // 试听：从 startMs 播到 endMs 自动停（与原生 playRangeMs 同语义）。到点的那次暂停是
  // 试听自己的收尾，不计入 controlRevision。
  function remotePlayRange(startMs, endMs) {
    remoteStopRange(false);
    var v = videoEl();
    if (!v || !(endMs > startMs)) return false;
    remoteSeek(startMs);
    remoteSetPlaying(v, true);
    var r = { start: startMs, end: endMs, landed: false, timer: null };
    r.timer = setInterval(function () {
      if (remote.range !== r) return;
      var now = videoTimeMs();
      // seek 落地前读到的还是旧位置：落进 [start-1s, end) 之后才开始判终点。
      if (!r.landed) {
        if (now >= r.start - 1000 && now < r.end) r.landed = true;
        else return;
      }
      if (now < r.end) return;
      remote.range = null;
      try { clearInterval(r.timer); } catch (_) {}
      var cur = videoEl();
      if (cur && remotePlaying(cur)) {
        remote.expectPlaying = false;
        try { cur.pause(); } catch (_) { remote.expectPlaying = null; }
      }
    }, 40);
    remote.range = r;
    return true;
  }
  function remotePlayback() {
    var v = videoEl();
    remoteWatch(v);
    var duration = v && typeof v.duration === 'number' && isFinite(v.duration) ? v.duration : 0;
    var volume = v && typeof v.volume === 'number' ? (v.muted ? 0 : v.volume) : 0;
    return {
      positionMs: videoTimeMs(),
      durationMs: Math.max(0, Math.round(duration * 1000)),
      playing: remotePlaying(v),
      rate: v && typeof v.playbackRate === 'number' ? v.playbackRate : 1,
      volume: Math.max(0, Math.min(100, Math.round(volume * 100))),
      controlRevision: remote.revision,
      site: typeof fushiSite === 'function' ? fushiSite() : 'other',
      title: typeof fushiPageTitle === 'function' ? fushiPageTitle() : ((typeof document !== 'undefined' && document.title) || ''),
    };
  }
  function remoteState(includeCues) {
    var state;
    remote.passive = true;
    try { state = sidePanelState(includeCues); } finally { remote.passive = false; }
    state.remote = remotePlayback();
    return state;
  }
  function remoteControl(msg) {
    var v = videoEl();
    remoteWatch(v);
    if (!v) return { ok: false, error: 'no-video' };
    var action = String(msg.action || '');
    if (action === 'play') {
      remoteStopRange(false);
      remoteSetPlaying(v, true);
    } else if (action === 'pause') {
      remoteStopRange(false);
      remoteSetPlaying(v, false);
    } else if (action === 'seek') {
      remoteStopRange(false);
      remoteSeek(Math.max(0, Number(msg.ms) || 0));
    } else if (action === 'volume') {
      var n = Math.max(0, Math.min(100, Number(msg.volume) || 0));
      try {
        v.volume = n / 100;
        if (n > 0 && v.muted) v.muted = false;
      } catch (_) {}
    } else if (action === 'playRange') {
      if (!remotePlayRange(Number(msg.startMs) || 0, Number(msg.endMs) || 0)) {
        return { ok: false, error: 'empty-range' };
      }
    } else if (action === 'stopRange') {
      remoteStopRange(true);
    } else if (action === 'selectTrack') {
      // 与侧栏选轨（fushiSubtitleSidePanelSelectTrack）同一语义：只换活动轨，不动总开关。
      var wanted = String(msg.lang || '');
      var found = false;
      var available = tracksForVideo();
      for (var i = 0; i < available.length; i++) {
        if (available[i].lang === wanted) { found = true; break; }
      }
      if (!found) return { ok: false, error: 'track-missing' };
      st.activeLang = wanted;
      retryLazyTrack(wanted);
      // 手机明确选了这条：占位轨此刻去真取（与侧栏选轨后的下一次刷新同一条路）。
      refreshHeadless();
    } else {
      return { ok: false, error: 'unknown-action' };
    }
    return remoteState(false);
  }
  // B 站可裁源的音轨直链（与 background.js 的 fushiResolveBilibili*Playurl 同两条请求）：
  // app 宿主里本文件跑在页面主世界，带用户自己的会话取、只回传响应体。取不到 → null，
  // app 侧按 background.js 同一规则降级（稿件让服务端自己解析、番剧不带可裁源）。
  function remoteBilibiliPlayurl(clip) {
    if (!clip || typeof fetch !== 'function') return Promise.resolve(null);
    var base = 'https://api.bilibili.com';
    var job;
    if (clip.kind === 'bilibili-pgc') {
      job = fetch(base + '/pgc/player/web/playurl?ep_id=' + encodeURIComponent(String(clip.id)) +
        '&fnval=4048&fourk=1', { credentials: 'include' })
        .then(function (r) { return r.ok ? r.text() : null; });
    } else if (clip.kind === 'bilibili') {
      var page = typeof clip.part === 'number' && clip.part >= 1 ? clip.part : 1;
      job = fetch(base + '/x/web-interface/view?bvid=' + encodeURIComponent(String(clip.id)),
        { credentials: 'include' })
        .then(function (r) { return r.ok ? r.json() : null; })
        .then(function (view) {
          if (!view || view.code !== 0 || !view.data) return null;
          var pages = Array.isArray(view.data.pages) ? view.data.pages : [];
          var entry = page <= pages.length ? pages[page - 1] : pages[0];
          var cid = (entry && entry.cid) || view.data.cid;
          if (!cid) return null;
          return fetch(base + '/x/player/playurl?bvid=' + encodeURIComponent(String(clip.id)) +
            '&cid=' + encodeURIComponent(String(cid)) + '&fnval=4048&fourk=1',
          { credentials: 'include' })
            .then(function (r) { return r.ok ? r.text() : null; });
        });
    } else {
      return Promise.resolve(null);
    }
    var timeout = new Promise(function (resolve) { setTimeout(function () { resolve(null); }, 8000); });
    return Promise.race([job.catch(function () { return null; }), timeout]).then(function (body) {
      return typeof body === 'string' && body ? body : null;
    });
  }
  // 遥控制卡要的页面侧素材：可裁原始流的身份（subtitle-providers.js fushiClipSource）、页面标题、
  // 当前解码帧（YouTube / Netflix 不取：前者服务端从流里裁画面，后者 DRM 取不到）、B 站 playurl。
  function remoteMineContext(msg) {
    var clip = typeof fushiClipSource === 'function' ? fushiClipSource() : null;
    var out = {
      ok: true,
      site: typeof fushiSite === 'function' ? fushiSite() : 'other',
      clip: clip,
      title: typeof fushiCardSourceTitle === 'function' ? fushiCardSourceTitle() : '',
    };
    var kind = clip && clip.kind;
    if (kind !== 'youtube' && kind !== 'netflix' && typeof fushiCaptureVideoFrame === 'function') {
      var frame = null;
      try { frame = fushiCaptureVideoFrame(videoEl()); } catch (_) { frame = null; }
      if (frame && frame.base64) out.screenshotBase64 = frame.base64;
    }
    if (kind === 'bilibili' || kind === 'bilibili-pgc') {
      return remoteBilibiliPlayurl(clip).then(function (body) {
        if (body) out.playurlBody = body;
        return out;
      });
    }
    return withPageClip(out, clip, msg.clipStartMs, msg.clipEndMs);
  }
  // YouTube：把页面已缓冲的那一句音画（subtitle-providers.js fushiPageClipFor）一起带回。
  function withPageClip(out, clip, startMs, endMs) {
    if (!clip || clip.kind !== 'youtube') return Promise.resolve(out);
    return fushiPageClipFor(clip.id, startMs, endMs).then(function (page) {
      if (page) out.pageClip = page;
      return out;
    });
  }

  // app 内浏览器：扩展查词交给 app 自己的查词弹窗，弹窗里点制卡时 app 发这条来取「立即出卡」
  // 素材。请求体与扩展页内弹窗同一份拼装（bridge-shim.js 的 `fushiImmediateMineRequest`），
  // 只是强制立即出卡（app 内没有批量队列：YouTube 由 app 按 `clip` 身份从真实视频流直裁）。
  // B 站的 playurl 由页面带用户会话取回（同 background.js / 手机遥控制卡）。扩展里没人发这条。
  function lookupMineContext(msg) {
    if (typeof window.fushiImmediateMineRequest !== 'function') {
      return Promise.resolve({ ok: false });
    }
    var req = window.fushiImmediateMineRequest(
      typeof msg.popupSelectionText === 'string' ? msg.popupSelectionText : '',
      { forceImmediate: true });
    var out = { ok: true, body: req.body, clip: req.clip };
    var kind = req.clip && req.clip.kind;
    if (kind === 'bilibili' || kind === 'bilibili-pgc') {
      return remoteBilibiliPlayurl(req.clip).then(function (body) {
        if (body) out.playurlBody = body;
        return out;
      }, function () { return out; });
    }
    var win = req.body || {};
    return withPageClip(out, req.clip, win.clipStartMs, win.clipEndMs);
  }

  // 浏览器 Side Panel 与当前标签之间的唯一契约。列表 DOM 完全位于扩展页面；这里仅做
  // 序列化、seek、偏移、外挂轨安装和查词命令，不向宿主网页挂字幕列表节点。
  try {
    chrome.runtime.onMessage.addListener(function (msg, _sender, sendResponse) {
      if (!msg || typeof msg.type !== 'string') return false;
      // app 内浏览器的手机视频遥控（见上方「手机视频遥控」一节；扩展里没人发这三条）。
      if (msg.type === 'fushiRemoteState') {
        sendResponse(remoteState(msg.includeCues === true));
        return false;
      }
      if (msg.type === 'fushiRemoteControl') {
        sendResponse(remoteControl(msg));
        return false;
      }
      if (msg.type === 'fushiRemoteMineContext') {
        remoteMineContext(msg).then(sendResponse, function () { sendResponse({ ok: false }); });
        return true;
      }
      if (msg.type === 'fushiLookupMineContext') {
        lookupMineContext(msg).then(sendResponse, function () { sendResponse({ ok: false }); });
        return true;
      }
      if (msg.type === 'fushiSubtitleSidePanelState') {
        sendResponse(sidePanelState(msg.includeCues === true));
        return false;
      }
      if (msg.type === 'fushiSubtitleSidePanelSeek') {
        seekTo(Number(msg.ms) || 0);
        sendResponse({ ok: true, currentTimeMs: videoTimeMs() });
        return false;
      }
      if (msg.type === 'fushiSubtitleSidePanelSelectTrack') {
        var wanted = String(msg.lang || '');
        var available = tracksForVideo();
        var found = false;
        for (var i = 0; i < available.length; i++) {
          if (available[i].lang === wanted) { found = true; break; }
        }
        if (msg.secondary === true) {
          secondaryKey = found && available[i].key !== activeTrackKey() ? available[i].key : null;
          if (secondaryKey) retryLazyTrack(wanted);
        } else if (found) { st.activeLang = wanted; retryLazyTrack(wanted); }
        sendResponse(sidePanelState(true));
        return false;
      }
      if (msg.type === 'fushiSubtitleSidePanelOffset') {
        var key = activeTrackKey();
        if (key) {
          if (msg.reset === true) delete st.trackOffsets[key];
          else if (typeof msg.absoluteMs === 'number' && isFinite(msg.absoluteMs)) {
            // 侧边栏手填偏移（与播放器菜单同一语义）：绝对值，0 = 复位。
            var abs = Math.round(msg.absoluteMs);
            if (abs === 0) delete st.trackOffsets[key];
            else st.trackOffsets[key] = abs;
          } else st.trackOffsets[key] = (st.trackOffsets[key] || 0) + (Number(msg.deltaMs) || 0);
          persistExternalOffset(key);
        }
        sendResponse(sidePanelState(true));
        return false;
      }
      if (msg.type === 'fushiSubtitleSidePanelInstallTrack') {
        applyExternalSubtitle(String(msg.filename || 'subtitle.srt'), {
          ok: true,
          data: { cues: Array.isArray(msg.cues) ? msg.cues : [] },
        });
        sendResponse(sidePanelState(true));
        return false;
      }
      if (msg.type === 'fushiSubtitleSidePanelPrepareLookup') {
        var cue = msg.cue && typeof msg.cue === 'object' ? msg.cue : null;
        var handled = typeof window.fushiPrepareLookupFromSidePanel === 'function' &&
          window.fushiPrepareLookupFromSidePanel(cue) === true;
        sendResponse({ ok: handled });
        return false;
      }
      if (msg.type === 'fushiSubtitleSidePanelShowLookup') {
        // 「跨出面板」：侧栏取好词后交给宿主页渲染页面弹窗（content.js 里的
        // fushiShowLookupFromSidePanel 说明了为什么面板内画不出去）。ok:false 时侧栏
        // 会退回面板内自己渲染——宿主页没有 content.js（chrome:// 等）不能变成查不了词。
        var showCue = msg.cue && typeof msg.cue === 'object' ? msg.cue : null;
        var shown = typeof window.fushiShowLookupFromSidePanel === 'function' &&
          window.fushiShowLookupFromSidePanel(
            String(msg.term || ''), showCue, msg.anchorRatio,
            Array.isArray(msg.ruby) ? msg.ruby : null) === true;
        sendResponse({ ok: shown });
        return false;
      }
      if (msg.type === 'fushiSubtitleSidePanelLookupClosed') {
        // Side Panel 查词面板关闭 → 恢复由查词暂停的视频（content.js 只恢复「确实是查词
        // 暂停的」，用户自己暂停的不动）。
        var closed = typeof window.fushiLookupClosedFromSidePanel === 'function' &&
          window.fushiLookupClosedFromSidePanel() === true;
        sendResponse({ ok: closed });
        return false;
      }
      if (msg.type === 'fushiSubtitleSidePanelCloseLookup') {
        // 侧栏按 Esc：关掉宿主页上那份侧栏交出去的弹窗（面板内那份侧栏自己关）。
        var closedPage = typeof window.fushiCloseLookupFromSidePanel === 'function' &&
          window.fushiCloseLookupFromSidePanel() === true;
        sendResponse({ ok: closedPage });
        return false;
      }
      if (msg.type === 'fushiSubtitleSidePanelMine') {
        var mineCue = msg.cue && typeof msg.cue === 'object' ? msg.cue : null;
        var result = typeof window.fushiMineFromSidePanel === 'function'
          ? window.fushiMineFromSidePanel(msg.fields || {}, mineCue, msg.overwriteNote || null)
          : { ok: false, reason: 'no-queue' };
        // 入队是异步落盘（只在真写进 storage 后才 ok）：等结果再回，异步 sendResponse 要 return true。
        Promise.resolve(result).then(function (r) {
          sendResponse(r || { ok: false });
        }, function (e) {
          sendResponse({ ok: false, reason: 'persist-failed', error: String((e && e.message) || e) });
        });
        return true;
      }
      return false;
    });
  } catch (_) {}

  document.addEventListener('fullscreenchange', function () {
    if (!st.enabled) return;
    // 全屏切换打断进行中的拖动 / 缩放：会话里存的是旧坐标系的点，带进新画面只会把字幕甩飞。
    endOverlayDrag(false);
    endOverlayResize(false);
    sync();
    // 全屏切换后播放器整体挪位（body transform/滚动锁很常见）：立刻重测重摆一次，
    // 不等下一个 200ms tick——重挂父级（fsEl↔html）也在这一步完成。
    if (st.overlayCues.length) updateSubtitleOverlay(st.overlayCues, st.overlaySecondaryCount);
    // BUG-3143：站点常在 fullscreenchange **之后**才按新尺寸重排播放器（resize 回调 / 过渡动画），
    // 这一刻量到的还是旧矩形；再等两帧（布局落定）按新几何重摆，并把覆盖层挪到父级最后一个
    // 子节点——同为最高 z-index 时 DOM 靠后者在上，站点全屏后才插入的控件层不会再盖住缩放把手。
    var settle = function () {
      if (!st.overlayEl || !st.overlayEl.parentNode) return;
      var parent = st.overlayEl.parentNode;
      if (parent.lastElementChild && parent.lastElementChild !== st.overlayEl) parent.appendChild(st.overlayEl);
      if (st.overlayCues.length) updateSubtitleOverlay(st.overlayCues, st.overlaySecondaryCount);
    };
    if (typeof requestAnimationFrame === 'function') {
      requestAnimationFrame(function () { requestAnimationFrame(settle); });
    } else {
      settle();
    }
  });

  var lastPath = location.pathname;
  setInterval(function () {
    if (location.pathname !== lastPath) {
      lastPath = location.pathname;
      st.activeLang = null;
      sync();
    }
  }, 500);

  try {
    chrome.storage.onChanged.addListener(function (changes, area) {
      if (area !== 'local' || !changes) return;
      if (changes[SETTING_KEY]) {
        var gate = {};
        gate[SETTING_KEY] = changes[SETTING_KEY].newValue;
        applyEnabled(SETTINGS.toggle(gate, SETTING_KEY));
      }
      // 以当前值快照为底、只覆盖真正变化的键——单键变更绝不把其它偏好刷回默认。
      var prefs = prefsSnapshot();
      var changed = false;
      var keys = SUBTITLE_PREF_KEYS;
      for (var i = 0; i < keys.length; i++) {
        if (changes[keys[i]]) { prefs[keys[i]] = changes[keys[i]].newValue; changed = true; }
      }
      if (changed) applySubtitlePreferences(prefs);
    });
  } catch (_) {}

  st.tickTimer = setInterval(tick, 200);

  // 默认关：读取开关；打开动作只由用户手势或快捷键触发，浏览器原生侧边栏不会自动弹出。
  readSubtitlePreferences();
  readEnabled(applyEnabled);
})();
