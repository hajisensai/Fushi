// 播放器内嵌字幕控制（content script 隔离世界，manifest bundle 里排在 subtitle-panel.js 之后）。
//
// 在视频播放器上挂一颗 Fushi 按钮，点开就是字幕开关 + 字幕外观的就近入口——
// 看片中途想在「Fushi 字幕 ↔ 站点自带字幕」之间切、想把字幕调大一点，此前只有两条路：
// 跑一趟扩展设置页，或者记住快捷键。两条都要求用户离开画面。
//
// 三条不变式：
//  · **不新增任何状态**。每一项都写既有的 chrome.storage.local 键（subtitleOverlayEnabled /
//    subtitleReplaceNative / subtitleMergeAsrSentences / subtitleOverlayAllTracks / subtitleOverlayBackground /
//    subtitleStyle）
//    或调既有执行端（content.js 的 fushiToggleSubtitleHiding、subtitle-panel.js 的
//    fushiSubtitleShortcut）。options 页、工具栏弹窗、本菜单三处看到的永远是同一个值，
//    因为三处都只经 storage.onChanged 回读。覆盖层总开关的写法与工具栏弹窗逐字同构
//    （overlayToggleWrite，守卫 player-controls.test.js 交叉比对 vendor/action-popup.js）。
//  · YouTube 的按钮随原生控制栏显隐；Netflix 优先放在全屏按钮左侧，空间不足时悬浮。
//    菜单挂在 fullscreenElement||body，避开控制栏的 overflow 裁切。
//  · **事件不漏给站点**。播放器把点画面当播放/暂停、把空格方向键当播放控制，所以按钮与菜单上的
//    指针事件与键盘事件一律 stopPropagation（content.js 的弹窗与模态同款）。
//
// 判定与菜单模型是纯函数（node 可测）；DOM 装配在下半段。
(function (root, factory) {
  var api = factory();
  try { if (typeof module !== 'undefined' && module.exports) module.exports = api; } catch (_) { /* no-op */ }
  if (root) root.FUSHI_PLAYER_CONTROLS = api;
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  // 本模块的总开关（options 页「播放器内字幕按钮」）。默认开；关掉后一个节点都不挂。
  var SETTING_KEY = 'playerControls';
  var PANEL_GATE_KEY = 'netflixSubtitlePanel';
  var BTN_ID = 'fushi-player-btn';
  var FS_BTN_ID = 'fushi-player-fs-btn';
  var MENU_ID = 'fushi-player-controls';
  var MENU_GAP = 8;     // 菜单与按钮之间的间隙（px）
  var VIEWPORT_PAD = 8; // 菜单离视口边缘的最小留白（px）
  var MIN_VIDEO_W = 200; // 通用按钮的视频门（与 study-tracker 同口径：挡掉首页悬停预览/预告片）
  var MIN_VIDEO_H = 120;
  var MIN_VIDEO_SEC = 30;
  var FLOAT_BTN_SIZE = 48;  // 通用悬浮按钮边长（与 content-css-overlay.css 的 .is-floating 同值；M3E FAB 触控尺寸）
  var FLOAT_BTN_INSET = 8;  // 通用悬浮按钮离视频画面边缘的留白（px）
  var NETFLIX_FULLSCREEN = '[data-uia="control-fullscreen-enter"], [data-uia="control-fullscreen-exit"]';
  var NETFLIX_CONTROLS_CLASS = 'fushi-netflix-inline-controls';
  var NETFLIX_TITLE_CLASS = 'fushi-netflix-inline-title';

  function tr(key, params) {
    var g = (typeof window !== 'undefined') ? window : (typeof globalThis !== 'undefined' ? globalThis : null);
    return (g && typeof g.fushiT === 'function') ? g.fushiT(key, params) : key;
  }

  // ────────────────────────────── 纯函数区（node 可测） ──────────────────────────────

  // 识别 YouTube 和 Netflix 的域名，供播放器控制逻辑使用。
  function siteOf(hostname) {
    var h = String(hostname || '').toLowerCase();
    if (h === 'youtube.com' || h.endsWith('.youtube.com') || h === 'youtu.be') return 'youtube';
    if (h === 'netflix.com' || h.endsWith('.netflix.com')) return 'netflix';
    return '';
  }

  // 覆盖层总开关的写入内容。**与 vendor/action-popup.js 的 fushiOverlayToggleWrite 必须逐字同义**：
  // 关→开时顺带打开字幕能力总门（覆盖层受它门控，没开过侧边栏的用户单开覆盖层等于什么都不发生），
  // 开→关只翻自己（用户可能还在用侧边栏列表）。守卫在 player-controls.test.js 交叉比对两份实现。
  function overlayToggleWrite(currentlyOn) {
    if (currentlyOn) {
      var off = {};
      off.subtitleOverlayEnabled = false;
      return off;
    }
    var on = {};
    on.subtitleOverlayEnabled = true;
    on[PANEL_GATE_KEY] = true;
    return on;
  }

  // 「在 Fushi 中生成字幕」（拍板台 Cw5paA2akm）交给 app 的深链。格式与 app 侧解析器
  // fushi/lib/src/media/video/subtitle/subtitle_generate_link.dart 逐字对齐（守卫
  // subtitle_generate_link_test.dart 读本文件比对 base 与参数名）：
  //   fushi://subtitles/generate?url=<观看页>&lang=<字幕轨语言>&title=<页面标题>
  // 只认 http(s) 页面（扩展 file:// / about: 页没有可交的地址）→ 否则 null。lang 原样交出
  // （站点给的语言码），认不认由 app 判；title 截到 200 字。
  var SUBTITLE_GENERATE_LINK_BASE = 'fushi://subtitles/generate';
  function generateSubtitlesLink(href, lang, title) {
    var url = String(href || '');
    if (!/^https?:\/\//i.test(url)) return null;
    var out = SUBTITLE_GENERATE_LINK_BASE + '?url=' + encodeURIComponent(url);
    var code = String(lang || '').trim();
    if (code) out += '&lang=' + encodeURIComponent(code);
    var name = String(title || '').replace(/\s+/g, ' ').trim().slice(0, 200);
    if (name) out += '&title=' + encodeURIComponent(name);
    return out;
  }

  // 活动字幕轨的语言码：桥带了语言码的轨（YouTube：轨名是站点显示名）记在
  // fushiTrackLangCodes[key]；没有记录 = 轨的语言段本身就是语言码（`~trackId` 后缀去掉）。
  function trackLanguageCode(videoKey, activeLang, langCodes) {
    if (!activeLang) return '';
    var key = String(videoKey || '') + '|' + activeLang;
    var code = langCodes && typeof langCodes[key] === 'string' ? langCodes[key] : '';
    return code || String(activeLang).split('~')[0];
  }

  // 菜单模型（纯数据，渲染与测试共用）。state:
  //   {overlayOn, replaceNative, allTracks, background, hidden, hasTrack, externalTrack}
  // 三个从属开关在总开关关掉时置灰：它们全部只在覆盖层出画时有意义，亮着会让人以为翻了有用。
  //
  // 文案**一律复用设置页 / 工具栏弹窗既有的键**，不另起一套 pc_ 同义键：同一个开关在三个
  // 表面必须是同一个词（CLAUDE.md「同概念一词」），各写各的迟早分岔成「设置页叫 A、
  // 播放器里叫 B」，而且 17 种语言各多一份要维护的译文。只有这里独有的概念才新增键。
  function menuModel(state) {
    var s = state || {};
    var overlayOn = s.overlayOn !== false;
    var items = [];
    items.push({ id: 'overlay', kind: 'switch', on: overlayOn, label: tr('ap_hp_overlay_toggle_label'), icon: 'subtitles' });
    items.push({ id: 'replaceNative', kind: 'switch', on: !!s.replaceNative, disabled: !overlayOn, label: tr('opt_subtitleReplaceNative_title'), icon: 'closed_caption' });
    // 自动字幕分句整合只对 YouTube 自动字幕有意义（别的站没有 ASR 滚动行），只在 YouTube 出现；
    // 它改的是轨本身（侧边栏 / 查词 / 制卡也用），不随覆盖层置灰。
    if (s.asrMergeAvailable) {
      items.push({ id: 'mergeAsr', kind: 'switch', on: !!s.mergeAsr, label: tr('opt_subtitleMergeAsrSentences_title'), icon: 'text_fields' });
    }
    items.push({ id: 'allTracks', kind: 'switch', on: !!s.allTracks, disabled: !overlayOn, label: tr('opt_subtitleOverlayAllTracks_title'), icon: 'layers' });
    items.push({ id: 'background', kind: 'switch', on: s.background !== false, disabled: !overlayOn, label: tr('opt_subtitleOverlayBackground_title'), icon: 'format_color_fill' });
    items.push({ id: 'hidden', kind: 'switch', on: !!s.hidden, label: tr('opt_subtitleHidden_title'), icon: 'visibility_off' });
    // 伪全屏（仅 App 内浏览器的页面脚本提供 window.fushiPageFullscreen；真浏览器里不出现这一项）。
    if (s.fullscreenAvailable) {
      items.push({
        id: 'fullscreen', kind: 'action',
        label: tr(s.fullscreenActive ? 'pc_fullscreen_exit' : 'pc_fullscreen_enter'),
        icon: s.fullscreenActive ? 'fullscreen_exit' : 'fullscreen',
      });
    }
    // 字幕遮布（subtitle-mask.js，状态与执行端都在那里；这里只读与转发）：盖住画面里的硬字幕，
    // 与 Fushi 字幕覆盖层无关（覆盖层关着也能遮），所以不随总开关置灰。
    items.push({ id: 'mask', kind: 'switch', on: !!s.maskOn, label: tr('opt_subtitleMask_title'), icon: 'layers' });
    items.push({ id: 'maskEdit', kind: 'action', label: tr('pc_mask_edit'), icon: 'tune' });
    // 沉浸统计开关（用户群 10-09：只能去扩展设置里开关很麻烦）。与设置页「网页视频计入学习时长」
    // 同一个键 studyTrackVideo（缺省开），这里只是就近入口。
    items.push({ id: 'study', kind: 'switch', on: s.study !== false, label: tr('opt_studyTrackVideo_title'), icon: 'hourglass_empty' });
    // 「开着却什么都不画」是覆盖层最容易让人误判坏掉的状态：站点自带轨默认不叠覆盖层
    // （subtitle-panel.js updateSubtitleOverlay 的显示门），外挂轨才无条件画。这里如实说出来，
    // 并给一键出路，而不是让用户以为开关坏了。
    if (overlayOn && !s.hidden && s.hasTrack && !s.externalTrack && !s.replaceNative && !s.allTracks) {
      items.push({ id: 'hint', kind: 'hint', label: tr('pc_hint_site_track'), action: 'replaceNative', icon: 'info' });
    }
    // 收藏进 Fushi 收藏夹（反馈 KGC1ifR1a3，执行端 video-favorite.js）：当前句（文本 + 时间点）与
    // 视频本身。与 App 收藏夹是同一份数据；已收藏的显示实心星 / 开关开态，再点即取消收藏。
    // 没有当前句（无 Fushi 字幕 / 字幕间隙之前）时「收藏当前句」置灰。
    var line = typeof s.lineText === 'string' ? s.lineText : '';
    items.push({
      id: 'favLine',
      kind: 'action',
      label: tr(s.lineFavorited ? 'pc_fav_line_remove' : 'pc_fav_line_add'),
      detail: line.length > 40 ? line.slice(0, 40) + '…' : line,
      icon: s.lineFavorited ? 'star_fill' : 'star',
      disabled: !line,
    });
    items.push({ id: 'favVideo', kind: 'switch', on: !!s.videoFavorited, label: tr('pc_fav_video'), icon: 'star' });
    // 在 Fushi 中生成字幕（拍板台 Cw5paA2akm）：把当前页交给本机 Fushi（深链），app 拉这一集的
    // 音频、打开字幕工作台的生成面板。EME 加密（DRM）的视频音频读不出来：置灰并说明原因，不发链接。
    // App 内浏览器（宿主模式）不出这一项：app 自己的播放页就有字幕工作台。
    if (s.generateSubtitlesAvailable) {
      items.push({
        id: 'generateSubtitles',
        kind: 'action',
        label: tr('pc_generate_subtitles'),
        detail: s.mediaEncrypted ? tr('pc_generate_subtitles_drm') : '',
        icon: 'graphic_eq',
        disabled: !!s.mediaEncrypted,
      });
    }
    // 选字幕轨（就地切换，不必开侧边栏）：子页列出这个视频的全部 Fushi 字幕轨。
    items.push({
      id: 'track',
      kind: 'submenu',
      label: tr('sp_track_aria_label'),
      detail: s.trackLabel || tr('pc_track_none'),
      icon: 'translate',
    });
    items.push({ id: 'list', kind: 'action', label: tr('opt_videoShortcutTogglePanel_title'), icon: 'view_sidebar' });
    items.push({
      id: 'offset',
      kind: 'group',
      label: tr('pc_offset_title'),
      icon: 'timer',
      // 按钮面是数字与符号（与侧边栏 offset-row 同形，不进 i18n）；说明文字走 title。
      // 中间是可直接输入的秒数（app 视频页同款「手填偏移」：盗版源片头多出几十秒时 ±0.1 按不过来），
      // 填 0 即复位。
      buttons: [
        { id: 'offset-minus', label: '−0.1', title: tr('opt_videoShortcutOffsetMinus_title') },
        { id: 'offset-value', kind: 'input', value: formatOffsetSeconds(s.offsetMs || 0), title: tr('pc_offset_input_label') },
        { id: 'offset-plus', label: '＋0.1', title: tr('opt_videoShortcutOffsetPlus_title') },
      ],
    });
    // 自动对轴（反馈 0wkJImhZUp，执行端 subtitle-align.js）：听正在播的声音，与当前轨做互相关，
    // 算出整体偏移写进上面同一个 trackOffsets。没有 Fushi 字幕轨时置灰（没东西可对）。
    items.push({ id: 'autoAlign', kind: 'action', label: tr('align_auto_label'), icon: 'auto_awesome', disabled: !s.hasTrack });
    items.push({ id: 'style', kind: 'submenu', label: tr('pc_style_title'), icon: 'style' });
    items.push({ id: 'settings', kind: 'action', label: tr('sp_settings_title'), icon: 'settings' });
    return items;
  }

  // 偏移毫秒 → 输入框里的秒数文字：带符号、最多两位小数、去掉多余的 0（0 显示成 '0'）。
  function formatOffsetSeconds(ms) {
    var n = Number(ms);
    if (!isFinite(n) || n === 0) return '0';
    var sec = Math.round(n / 10) / 100;
    // |偏移| < 5ms 舍入到 0（含 -0）：显示 '0'，不能落到负号分支变成 '-0'。
    if (sec === 0) return '0';
    var text = String(Math.abs(sec));
    return (sec > 0 ? '+' : '-') + text;
  }

  // 输入框文字 → 偏移毫秒；不成立返回 null（调用方回显原值，不静默改成别的）。
  // 接受全角 / 数学减号、逗号小数点、末尾的 s；夹在 ±1 小时内（再大只可能是手滑）。
  var OFFSET_LIMIT_MS = 3600 * 1000;
  function parseOffsetSeconds(text) {
    var t = String(text == null ? '' : text).trim()
      .replace(/[−－–]/g, '-').replace(/＋/g, '+').replace(/[，,]/g, '.').replace(/\s*(s|秒)$/i, '');
    if (!/^[+-]?(\d+(\.\d*)?|\.\d+)$/.test(t)) return null;
    var ms = Math.round(parseFloat(t) * 1000);
    if (!isFinite(ms) || Math.abs(ms) > OFFSET_LIMIT_MS) return null;
    return ms;
  }

  // 字幕外观快捷面板的控件表。字段与取值范围全部取自 fushiSubtitleStyle，本文件不重复定义
  // 任何默认值或上下限——否则设置页与这里迟早分岔（两处各调各的，用户看到两套「默认」）。
  function styleControls(S) {
    if (!S) return [];
    var L = S.LIMITS || {};
    function range(field, step, key) {
      var lim = L[field] || [0, 100];
      return { id: field, kind: 'range', min: lim[0], max: lim[1], step: step, label: tr(key) };
    }
    return [
      range('fontScale', 5, 'opt_subtitleStyleFontScale_title'),
      // 自适应缩放开关（反馈 UAiGljqcTw：只在设置页有，用户和机器人都没找到）。与设置页同一字段
      // boxAutoFit，默认值同样只认 fushiSubtitleStyle.DEFAULTS。
      {
        id: 'boxAutoFit',
        kind: 'switch',
        label: tr('opt_subtitleStyleBoxAutoFit_title'),
        hint: tr('opt_subtitleStyleBoxAutoFit_desc'),
      },
      range('lineHeight', 5, 'opt_subtitleStyleLineHeight_title'),
      {
        id: 'textAlign',
        kind: 'segmented',
        label: tr('opt_subtitleStyleTextAlign_title'),
        options: [
          { value: 'left', label: tr('opt_align_left') },
          { value: 'center', label: tr('opt_align_center') },
          { value: 'right', label: tr('opt_align_right') },
        ],
      },
      {
        id: 'shadow',
        kind: 'segmented',
        label: tr('opt_subtitleStyleShadow_title'),
        options: [
          { value: 'none', label: tr('opt_shadow_none') },
          { value: 'soft', label: tr('opt_shadow_soft') },
          { value: 'strong', label: tr('opt_shadow_strong') },
        ],
      },
      { id: 'textColor', kind: 'color', label: tr('opt_subtitleStyleTextColor_title'), fallback: S.DEFAULT_TEXT_COLOR },
      { id: 'backgroundColor', kind: 'color', label: tr('opt_subtitleStyleBackgroundColor_title'), fallback: S.DEFAULT_BACKGROUND_COLOR },
      range('backgroundOpacity', 1, 'opt_subtitleStyleBackgroundOpacity_title'),
    ];
  }

  // 一次外观改动要落盘什么。与 options.js writeSubtitleStyle 同一条纪律：**等于默认就删键**
  // （不是写一份等值对象），否则「恢复默认」之后存储里仍留着一份快照，将来改了默认值不跟随。
  function stylePatchWrite(current, patch, S) {
    var next = S.normalize(Object.assign({}, S.normalize(current), patch || {}));
    return S.isDefault(next) ? { remove: S.KEY, value: next } : { set: S.KEY, value: next };
  }

  // 菜单落点：右缘对齐按钮右缘、底边压在按钮上方，放不下就翻到按钮下方；再夹进视口。
  // 全屏时视口就是全屏元素，同一套算法两态通用（菜单本身是 position:fixed）。
  function placeMenu(btnRect, menuSize, viewport) {
    var b = btnRect || { left: 0, right: 0, top: 0, bottom: 0 };
    var w = Math.max(0, (menuSize && menuSize.width) || 0);
    var h = Math.max(0, (menuSize && menuSize.height) || 0);
    var vw = Math.max(0, (viewport && viewport.width) || 0);
    var vh = Math.max(0, (viewport && viewport.height) || 0);
    var left = b.right - w;
    var top = b.top - MENU_GAP - h;
    if (top < VIEWPORT_PAD) {
      var below = b.bottom + MENU_GAP;
      // 上方放不下才翻到下方，且下方真放得下才翻——两边都不够时留在上方并夹到顶，
      // 至少菜单头部（开关都在那儿）可见，不至于整块滑出画面。
      if (below + h <= vh - VIEWPORT_PAD) top = below;
    }
    var maxLeft = Math.max(VIEWPORT_PAD, vw - w - VIEWPORT_PAD);
    left = Math.min(Math.max(left, VIEWPORT_PAD), maxLeft);
    var maxTop = Math.max(VIEWPORT_PAD, vh - h - VIEWPORT_PAD);
    top = Math.min(Math.max(top, VIEWPORT_PAD), maxTop);
    return { left: Math.round(left), top: Math.round(top) };
  }

  // 判断视频是否需要悬浮按钮；YouTube 命中原生控制栏时直接挂载。
  // 门与 study-tracker 一致：太小的是悬停预览、太短的是卡片预告片。
  function videoQualifies(v) {
    if (!v) return false;
    var w = v.clientWidth || 0;
    var h = v.clientHeight || 0;
    if (w < MIN_VIDEO_W || h < MIN_VIDEO_H) return false;
    var d = Number(v.duration);
    if (!isFinite(d) || d <= 0) return true; // 直播 / 尚未知时长：放行
    return d >= MIN_VIDEO_SEC;
  }

  // 视口坐标 (x, y) 是否落在视频画面矩形内（通用悬浮按钮的显隐判据，见 onPointer）。
  function pointInVideo(v, x, y) {
    if (!v || typeof v.getBoundingClientRect !== 'function') return false;
    if (typeof x !== 'number' || typeof y !== 'number' || !isFinite(x) || !isFinite(y)) return false;
    var r = v.getBoundingClientRect();
    if (!r || !(r.right > r.left) || !(r.bottom > r.top)) return false;
    return x >= r.left && x <= r.right && y >= r.top && y <= r.bottom;
  }

  var api = {
    SETTING_KEY: SETTING_KEY,
    pointInVideo: pointInVideo,
    BTN_ID: BTN_ID,
    MENU_ID: MENU_ID,
    siteOf: siteOf,
    overlayToggleWrite: overlayToggleWrite,
    menuModel: menuModel,
    generateSubtitlesLink: generateSubtitlesLink,
    trackLanguageCode: trackLanguageCode,
    SUBTITLE_GENERATE_LINK_BASE: SUBTITLE_GENERATE_LINK_BASE,
    styleControls: styleControls,
    stylePatchWrite: stylePatchWrite,
    placeMenu: placeMenu,
    videoQualifies: videoQualifies,
    formatOffsetSeconds: formatOffsetSeconds,
    parseOffsetSeconds: parseOffsetSeconds,
  };

  if (typeof window === 'undefined' || typeof document === 'undefined') return api;
  if (typeof chrome === 'undefined' || !chrome.storage || !chrome.storage.local) return api;

  // ────────────────────────────── DOM 装配 ──────────────────────────────

  // 开关缺省值只在 settings-manifest.js（manifest.json 先于本文件装入）；st.prefs 是读回后
  // 归一成布尔的镜像，下面的读取直接用值，不再写字面回落。
  var SETTINGS = globalThis.FUSHI_SETTINGS_MANIFEST;
  var TOGGLE_PREF_KEYS = [
    'subtitleOverlayEnabled',
    'subtitleReplaceNative',
    'subtitleMergeAsrSentences',
    'subtitleOverlayAllTracks',
    'subtitleOverlayBackground',
    'subtitleHidden',
    'studyTrackVideo',
  ];
  function readPrefs(stored) {
    var prefs = {};
    TOGGLE_PREF_KEYS.forEach(function (key) { prefs[key] = SETTINGS.toggle(stored, key); });
    return prefs;
  }

  var st = {
    enabled: SETTINGS.toggleDefault(SETTING_KEY),
    prefs: readPrefs(null),
    // BUG-3145：字幕能力总门（netflixSubtitlePanel，缺省关）。覆盖层受它门控，「Fushi 字幕」
    // 显示开必须两者都开，否则是一个拨了也不出字的假「开」。
    gate: SETTINGS.toggleDefault(PANEL_GATE_KEY),
    style: null,
    open: false,
    page: 'main',
    hoverVideo: false,
  };
  var btnEl = null;
  var fsBtnEl = null;
  var menuEl = null;
  var mainPageEl = null;
  var stylePageEl = null;
  var tracksPageEl = null;
  var styleWriteTimer = null;
  var site = siteOf(location.hostname);

  function S() { return window.fushiSubtitleStyle || null; }

  // Material Symbols Rounded 图标（icons.js，manifest 里排在本文件之前）。缺席（纯 vm 测试 / 旧缓存）
  // 时回 null，调用方照常只有文字——图标是装饰，不承载任何语义（语义在文字与 aria 上）。
  function iconEl(name, size, cls) {
    if (!name || typeof window.fushiIcon !== 'function') return null;
    try { return window.fushiIcon(name, { size: size || 24, className: cls || '' }); } catch (_) { return null; }
  }

  // 前置图标：插在节点最前（textContent 已写好的按钮也成立——SVG 不带文本节点）。
  function prependIcon(el, name, size, cls) {
    var ic = iconEl(name, size, cls);
    if (ic && el) el.insertBefore(ic, el.firstChild || null);
    return ic;
  }

  // 页内宿主的外观风格（M3E / 液态玻璃）：theme.js 盖 data-style，content.css 按它分流。
  function stamp(el) {
    try { if (el && window.fushiTheme && typeof window.fushiTheme.stampStyle === 'function') window.fushiTheme.stampStyle(el); } catch (_) { /* no-op */ }
  }

  function videoEl() {
    // BUG-3144：正片按 video-target.js 挑（全屏元素 / 可见面积最大、在播优先）。此前取文档里
    // **第一个** <video>：YouTube 恰好是正片，别的站常是预告片 / 广告位 / 缩略图预览，悬浮按钮就
    // 贴到那个元素旁边「乱飞」。契约缺席（单测壳）时回落旧取法。
    try {
      if (typeof window.fushiMainVideo === 'function') {
        var v = window.fushiMainVideo();
        if (v) return v;
      }
      return document.querySelector('video');
    } catch (_) { return null; }
  }

  // 浮层父级里 position:fixed 的坐标系（站点给 body / 全屏容器加 transform 时不是视口）。
  function fixedOriginOf(el) {
    if (el && el.parentNode && typeof window.fushiFixedOrigin === 'function') {
      try { return window.fushiFixedOrigin(el.parentNode); } catch (_) { /* fallthrough */ }
    }
    return { x: 0, y: 0, sx: 1, sy: 1 };
  }

  // 站点控制栏锚点。返回 {parent, before} —— before 为 null 表示追加到末尾。
  // 找不到就返回 null，调用方退回通用悬浮按钮，绝不因为站点改版把按钮整个弄丢。
  function controlAnchor() {
    if (site !== 'youtube') return null;
    var v = videoEl();
    var player = (v && v.closest) ? v.closest('.html5-video-player') : null;
    var right = (player || document).querySelector('.ytp-right-controls');
    // 插在右控件组最前，与 YouTube 的字幕和设置按钮相邻。
    if (right) return { parent: right, before: right.firstChild || null };
    return null;
  }

  function netflixControls(video) {
    var player = video && video.closest ? video.closest('[data-uia="player"]') : null;
    var fullscreenButtons = (player || document).querySelectorAll(NETFLIX_FULLSCREEN);
    for (var i = 0; i < fullscreenButtons.length; i++) {
      var fullscreen = fullscreenButtons[i];
      var rect = fullscreen.getBoundingClientRect();
      if (rect.right <= rect.left || rect.bottom <= rect.top) continue;
      var bar = fullscreen.closest('.watch-video--bottom-controls-container') ||
        fullscreen.closest('[data-uia="controls-standard"], .PlayerControlsNeo__layout');
      if (!bar) continue;
      var group = fullscreen.parentNode;
      var title = bar.querySelector('[data-uia="video-title"]');
      // 标题里可能还包着文字节点。让实际参与横向布局的标题栏收缩。
      while (title && title.parentNode !== bar && !title.parentNode.contains(group)) {
        title = title.parentNode;
      }
      return { bar: bar, group: group, title: title, fullscreen: fullscreen };
    }
    return null;
  }

  var netflixInline = null;
  var netflixOverflow = null;

  function clearNetflixInline() {
    if (!netflixInline) return;
    netflixInline.group.classList.remove(NETFLIX_CONTROLS_CLASS);
    if (netflixInline.title) netflixInline.title.classList.remove(NETFLIX_TITLE_CLASS);
    netflixInline = null;
  }

  // 校验实际渲染结果：换行、重叠或被按钮组、控制栏、视口裁切都不能留在栏内。
  function netflixControlsFit(layout) {
    var bar = layout.bar.getBoundingClientRect();
    var group = layout.group.getBoundingClientRect();
    var button = btnEl.getBoundingClientRect();
    var fullscreen = layout.fullscreen.getBoundingClientRect();
    var left = Math.max(0, group.left, bar.left);
    var top = Math.max(0, group.top, bar.top);
    var right = Math.min(window.innerWidth, group.right, bar.right);
    var bottom = Math.min(window.innerHeight, group.bottom, bar.bottom);
    function fullyVisible(rect) {
      return rect.right > rect.left && rect.bottom > rect.top && rect.left >= left - 1 &&
        rect.top >= top - 1 && rect.right <= right + 1 && rect.bottom <= bottom + 1;
    }
    var overlap = Math.min(button.bottom, fullscreen.bottom) - Math.max(button.top, fullscreen.top);
    return fullyVisible(button) && fullyVisible(fullscreen) && button.right <= fullscreen.left + 1 &&
      overlap > Math.min(button.bottom - button.top, fullscreen.bottom - fullscreen.top) / 2;
  }

  function tryNetflixInline(layout) {
    if (netflixInline && (netflixInline.group !== layout.group || netflixInline.title !== layout.title)) {
      clearNetflixInline();
    }
    var bar = layout.bar.getBoundingClientRect();
    var group = layout.group.getBoundingClientRect();
    var layoutKey = [window.innerWidth, window.innerHeight, bar.left, bar.right, bar.top, bar.bottom,
      group.left, group.right, layout.group.children.length].join(',');
    if (netflixOverflow && netflixOverflow.fullscreen === layout.fullscreen && netflixOverflow.key === layoutKey) {
      return false;
    }
    if (!netflixInline) {
      netflixInline = layout;
      layout.group.classList.add(NETFLIX_CONTROLS_CLASS);
      if (layout.title) layout.title.classList.add(NETFLIX_TITLE_CLASS);
    }
    removeFsButton();
    if (btnEl.classList.contains('is-floating')) {
      btnEl.classList.remove('is-floating');
      clearFloatingPosition();
    }
    if (btnEl.parentNode !== layout.group || btnEl.nextSibling !== layout.fullscreen) {
      layout.group.insertBefore(btnEl, layout.fullscreen);
    }
    if (netflixControlsFit(layout)) {
      netflixOverflow = null;
      return true;
    }
    clearNetflixInline();
    netflixOverflow = { fullscreen: layout.fullscreen, key: layoutKey };
    return false;
  }

  function themeOf() {
    try {
      if (window.fushiTheme && typeof window.fushiTheme.resolve === 'function') return window.fushiTheme.resolve('dark');
    } catch (_) { /* no-op */ }
    return 'dark';
  }

  // 站点把「点画面」当播放/暂停、把空格方向键当播放控制，我们的节点上一律不放行。
  // 不 preventDefault——聚焦、滑杆拖动、颜色选择这些默认行为还要留着。
  function sealEvents(el) {
    var pointer = ['pointerdown', 'pointerup', 'mousedown', 'mouseup', 'click', 'dblclick', 'touchstart', 'touchend', 'wheel'];
    for (var i = 0; i < pointer.length; i++) {
      el.addEventListener(pointer[i], function (e) { e.stopPropagation(); }, false);
    }
    var keys = ['keydown', 'keyup', 'keypress'];
    for (var j = 0; j < keys.length; j++) {
      el.addEventListener(keys[j], function (e) { e.stopPropagation(); }, false);
    }
  }

  // App 内浏览器的页面脚本在主世界暴露 window.fushiPageFullscreen.toggle(videoEl)；缺席（真 Chrome 扩展）回 null。
  function pageFullscreen() {
    try {
      var api = window.fushiPageFullscreen;
      return api && typeof api.toggle === 'function' ? api : null;
    } catch (_) { return null; }
  }

  function toggleFullscreen() {
    var api = pageFullscreen();
    if (!api) return;
    try { api.toggle(videoEl()); } catch (_) { /* no-op */ }
  }

  function paintFsButton() {
    if (!fsBtnEl) return;
    var active = !!document.fullscreenElement;
    var label = tr(active ? 'pc_fullscreen_exit' : 'pc_fullscreen_enter');
    fsBtnEl.title = label;
    fsBtnEl.setAttribute('aria-label', label);
    var ic = iconEl(active ? 'fullscreen_exit' : 'fullscreen', 24);
    fsBtnEl.textContent = '';
    if (ic) fsBtnEl.appendChild(ic);
  }

  function makeFsButton() {
    var b = document.createElement('button');
    b.id = FS_BTN_ID;
    b.type = 'button';
    b.className = 'fushi-pc-fs-btn';
    stamp(b);
    sealEvents(b);
    b.addEventListener('click', function () { toggleFullscreen(); });
    return b;
  }

  function removeFsButton() {
    if (fsBtnEl && fsBtnEl.parentNode) fsBtnEl.parentNode.removeChild(fsBtnEl);
    fsBtnEl = null;
  }

  // 全屏钮只存在于通用悬浮态且页面脚本可用时；位置在品牌按钮左侧，与它同显同隐。
  function placeFsButton(x, y, v, visible) {
    if (!pageFullscreen() || !btnEl || !btnEl.parentNode) return removeFsButton();
    if (!fsBtnEl) { fsBtnEl = makeFsButton(); paintFsButton(); }
    if (fsBtnEl.parentNode !== btnEl.parentNode) btnEl.parentNode.appendChild(fsBtnEl);
    fsBtnEl.dataset.visible = visible ? '1' : '';
    if (!visible) return;
    var fx = x - FLOAT_BTN_SIZE - 8;
    var VA = window.fushiVideoAnchor;
    var placed = false;
    if (VA && typeof VA.placeAt === 'function') {
      try { VA.placeAt(fsBtnEl, fx, y, v); placed = true; } catch (_) { placed = false; }
    }
    if (!placed) {
      var o = fixedOriginOf(fsBtnEl);
      fsBtnEl.style.left = Math.round((fx - o.x) / o.sx) + 'px';
      fsBtnEl.style.top = Math.round((y - o.y) / o.sy) + 'px';
    }
  }

  function makeButton() {
    var b = document.createElement('button');
    b.id = BTN_ID;
    b.type = 'button';
    b.className = 'fushi-pc-btn';
    b.setAttribute('aria-haspopup', 'true');
    b.setAttribute('aria-expanded', 'false');
    stamp(b);
    // 按钮面保留 Fushi 品牌图（站点控制栏里要一眼认出是谁家的按钮）；菜单内才换 Material Symbols。
    var icon = document.createElement('img');
    icon.className = 'fushi-pc-btn-icon';
    icon.alt = '';
    icon.setAttribute('aria-hidden', 'true');
    try { icon.src = chrome.runtime.getURL('icon-32.png'); } catch (_) { /* no-op */ }
    var state = document.createElement('span');
    state.className = 'fushi-pc-btn-state';
    b.appendChild(icon);
    b.appendChild(state);
    sealEvents(b);
    b.addEventListener('click', function () { toggleMenu(); });
    return b;
  }

  function paintButton() {
    if (!btnEl) return;
    var on = overlayEffective() && !st.prefs.subtitleHidden;
    btnEl.dataset.on = on ? '1' : '';
    btnEl.title = tr(on ? 'ap_overlay_toggle_title_on' : 'ap_overlay_toggle_title_off');
    btnEl.setAttribute('aria-label', btnEl.title);
    var state = btnEl.querySelector('.fushi-pc-btn-state');
    if (state) state.textContent = tr(on ? 'ap_toggle_on' : 'ap_toggle_off');
  }

  function clearFloatingPosition() {
    // 悬浮态的定位不能带回站点控制栏。
    try {
      btnEl.style.removeProperty('position');
      btnEl.style.removeProperty('left');
      btnEl.style.removeProperty('top');
    } catch (_) { /* no-op */ }
  }

  // YouTube SPA 导航重建控制栏后按钮会被连根端掉，所以这里是
  // 幂等的「确保在位」而不是「装一次」：节点还在正确容器里就什么都不做。
  function ensureButton() {
    if (!st.enabled) return teardown();
    var anchor = controlAnchor();
    var generic = !anchor;
    if (generic && !videoQualifies(videoEl())) return teardown();
    if (!btnEl) btnEl = makeButton();
    if (site === 'netflix') {
      var netflix = netflixControls(videoEl());
      if (netflix && tryNetflixInline(netflix)) {
        unwatchFloating();
        paintButton();
        return;
      }
      clearNetflixInline();
      if (!netflix) netflixOverflow = null;
    }
    btnEl.classList.toggle('is-floating', generic);
    if (!generic) removeFsButton();
    if (generic) {
      var parent = floatingHost();
      if (parent && btnEl.parentNode !== parent) parent.appendChild(btnEl);
      placeFloatingButton();
      watchFloating();
    } else if (
      btnEl.parentNode !== anchor.parent ||
      (anchor.before && anchor.before !== btnEl && btnEl.nextSibling !== anchor.before)
    ) {
      // `anchor.before !== btnEl` 不能省：YouTube 的锚点是 `right.firstChild`，
      // 按钮插进去之后它自己就是 firstChild，下一拍算出的 before 就是按钮本身。
      // 少了这条判据，每秒都会 insertBefore(btnEl, btnEl)——DOM 对此的语义是
      // 「先把节点摘下来再插回原位」：站点控制栏每秒挨一次 childList 变更、按钮
      // 上的焦点每秒被清一次（Tab 过去就用不了）、hover/transition 每秒重置。
      anchor.parent.insertBefore(btnEl, anchor.before);
    }
    if (!generic) {
      unwatchFloating();
      clearFloatingPosition();
    }
    paintButton();
  }

  // 悬浮按钮的挂载点：与字幕覆盖层同一处（video-target.js 视频锚定：全屏元素，它本身是
  // <video> 时退回 <html>；非全屏 <html>）。契约缺席（单测壳）时回落旧取法：全屏元素或 body，
  // 全屏目标是 <video> 时不能往里塞（媒体元素的子节点是 fallback 内容，永远不渲染）。
  function floatingHost() {
    var VA = window.fushiVideoAnchor;
    if (VA && typeof VA.host === 'function') {
      var h = VA.host();
      if (h) return h;
    }
    var parent = document.fullscreenElement || document.body;
    if (parent && parent.tagName === 'VIDEO') parent = document.body;
    return parent;
  }

  // BUG-3450：悬浮按钮在位期间订阅视频锚定的帧观察——播放器尺寸 / 位置一变（剧场模式、
  // SPA 换片、侧栏收起）下一帧就跟上，不再停在旧位置等 1 秒轮询（用户看到的「按钮乱飘」）。
  var floatingUnwatch = null;
  function watchFloating() {
    if (floatingUnwatch) return;
    var VA = window.fushiVideoAnchor;
    if (!VA || typeof VA.watch !== 'function') return;
    floatingUnwatch = VA.watch(function () {
      if (btnEl && btnEl.parentNode && btnEl.classList.contains('is-floating')) placeFloatingButton();
    });
  }
  function unwatchFloating() {
    if (!floatingUnwatch) return;
    try { floatingUnwatch(); } catch (_) { /* no-op */ }
    floatingUnwatch = null;
  }

  function floatingRegion(video) {
    if (site === 'netflix' && video && video.closest) {
      // Netflix 会把放大的 <video> 居中裁切到 video-canvas 里。
      return video.closest('[data-uia="video-canvas"]') || video;
    }
    return video;
  }

  // Netflix 的窄窗口回退贴进度条上方。原生控件尚未挂载时贴可见区域右侧中部。
  function placeFloatingButton() {
    if (!btnEl || !btnEl.classList.contains('is-floating')) return;
    var v = videoEl();
    var region = floatingRegion(v);
    if (!region || typeof region.getBoundingClientRect !== 'function') return;
    var r = region.getBoundingClientRect();
    var x = r.right - FLOAT_BTN_SIZE - FLOAT_BTN_INSET;
    var y = r.top + FLOAT_BTN_INSET;
    if (site === 'netflix') {
      var left = Math.max(r.left, 0);
      var top = Math.max(r.top, 0);
      var right = Math.min(r.right, window.innerWidth);
      var bottom = Math.min(r.bottom, window.innerHeight);
      x = right - FLOAT_BTN_SIZE - FLOAT_BTN_INSET;
      y = (top + bottom - FLOAT_BTN_SIZE) / 2;
      var controls = netflixControls(v);
      if (controls) {
        var bar = controls.bar.getBoundingClientRect();
        var aboveBar = bar.top - FLOAT_BTN_SIZE - FLOAT_BTN_INSET;
        if (bar.top <= bottom && aboveBar >= top + FLOAT_BTN_INSET) {
          x = Math.min(right, bar.right) - FLOAT_BTN_SIZE - FLOAT_BTN_INSET;
          y = aboveBar;
        }
      }
      if (x < left + FLOAT_BTN_INSET || y < top + FLOAT_BTN_INSET) {
        btnEl.dataset.visible = '';
        if (fsBtnEl) fsBtnEl.dataset.visible = '';
        return;
      }
    }
    var VA = window.fushiVideoAnchor;
    var placed = false;
    if (VA && typeof VA.placeAt === 'function') {
      try { VA.placeAt(btnEl, x, y, v); placed = true; } catch (_) { placed = false; }
    }
    if (!placed) {
      var o = fixedOriginOf(btnEl);
      btnEl.style.left = Math.round((x - o.x) / o.sx) + 'px';
      btnEl.style.top = Math.round((y - o.y) / o.sy) + 'px';
    }
    var shown = !!(st.open || st.hoverVideo);
    btnEl.dataset.visible = shown ? '1' : '';
    placeFsButton(x, y, v, shown);
  }

  function teardown() {
    clearNetflixInline();
    netflixOverflow = null;
    unwatchFloating();
    closeMenu();
    removeFsButton();
    if (btnEl && btnEl.parentNode) btnEl.parentNode.removeChild(btnEl);
    btnEl = null;
  }

  function row(item) {
    var el = document.createElement('div');
    el.className = 'fushi-pc-row';
    el.dataset.item = item.id;
    if (item.disabled) el.dataset.disabled = '1';
    // M3E 菜单项：24px 前置图标（on-surface-variant）+ label-large 文案。
    var lead = iconEl(item.icon, 24, 'fushi-pc-lead');
    if (lead) el.appendChild(lead);
    var copy = document.createElement('span');
    copy.className = 'fushi-pc-copy';
    var title = document.createElement('strong');
    title.textContent = item.label;
    copy.appendChild(title);
    if (item.detail) {
      var d = document.createElement('small');
      d.textContent = item.detail;
      copy.appendChild(d);
    }
    el.appendChild(copy);
    return el;
  }

  // 「Fushi 字幕」此刻是否真在出画：覆盖层开关 + 字幕能力总门（与工具栏弹窗
  // fushiOverlayToggleState 同一判据）。
  function overlayEffective() {
    return st.prefs.subtitleOverlayEnabled && st.gate === true;
  }

  function renderMain() {
    if (!mainPageEl) return;
    mainPageEl.textContent = '';
    var items = menuModel(Object.assign({
      overlayOn: overlayEffective(),
      replaceNative: st.prefs.subtitleReplaceNative,
      asrMergeAvailable: site === 'youtube',
      mergeAsr: st.prefs.subtitleMergeAsrSentences,
      allTracks: st.prefs.subtitleOverlayAllTracks,
      background: st.prefs.subtitleOverlayBackground,
      hidden: st.prefs.subtitleHidden,
      fullscreenAvailable: !!pageFullscreen(),
      fullscreenActive: !!document.fullscreenElement,
      hasTrack: hasTrack(),
      externalTrack: hasExternalTrack(),
      study: st.prefs.studyTrackVideo,
      maskOn: maskOn(),
      trackLabel: activeTrackLabel(),
      offsetMs: trackInfo().offsetMs,
      generateSubtitlesAvailable: !inAppHost(),
      mediaEncrypted: mediaEncrypted(),
    }, favoriteState()));
    for (var i = 0; i < items.length; i++) mainPageEl.appendChild(renderItem(items[i]));
  }

  function renderItem(item) {
    if (item.kind === 'hint') {
      var hint = document.createElement('button');
      hint.type = 'button';
      hint.className = 'fushi-pc-hint';
      hint.dataset.item = item.id;
      hint.textContent = item.label;
      prependIcon(hint, item.icon, 20, 'fushi-pc-hint-icon');
      hint.addEventListener('click', function () { writePrefs({ subtitleReplaceNative: true }); });
      return hint;
    }
    if (item.kind === 'group') {
      var g = row(item);
      g.classList.add('is-group');
      var box = document.createElement('span');
      box.className = 'fushi-pc-seg';
      for (var i = 0; i < item.buttons.length; i++) {
        (function (spec) {
          if (spec.kind === 'input') { box.appendChild(renderOffsetInput(spec)); return; }
          var b = document.createElement('button');
          b.type = 'button';
          b.dataset.action = spec.id;
          // 有图标的段（复位）只画图标，文字符号是缺图标时的回退；说明一律在 title / aria-label。
          var ic = iconEl(spec.icon, 18);
          if (ic) b.appendChild(ic);
          else b.textContent = spec.label;
          if (spec.title) {
            b.title = spec.title;
            b.setAttribute('aria-label', spec.title);
          }
          b.addEventListener('click', function () { runShortcut(spec.id); refreshOffsetValue(); });
          box.appendChild(b);
        })(item.buttons[i]);
      }
      g.appendChild(box);
      return g;
    }
    if (item.kind === 'switch') {
      var s = row(item);
      s.classList.add('is-switch');
      s.setAttribute('role', 'switch');
      s.setAttribute('tabindex', '0');
      s.setAttribute('aria-checked', item.on ? 'true' : 'false');
      // M3E 开关：轨道 + 拇指（::after）；开态拇指里一枚 check 图标。
      var sw = document.createElement('span');
      sw.className = 'fushi-pc-switch';
      sw.dataset.on = item.on ? '1' : '';
      var check = iconEl('check', 16, 'fushi-pc-switch-icon');
      if (check) sw.appendChild(check);
      s.appendChild(sw);
      if (!item.disabled) {
        s.addEventListener('click', function () { flip(item.id); });
        s.addEventListener('keydown', function (e) {
          if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); flip(item.id); }
        });
      }
      return s;
    }
    var a = row(item);
    a.classList.add(item.kind === 'submenu' ? 'is-submenu' : 'is-action');
    if (item.kind === 'submenu') {
      var trail = iconEl('chevron_right', 24, 'fushi-pc-trail');
      if (trail) { a.classList.add('has-trail'); a.appendChild(trail); }
    }
    a.setAttribute('role', 'button');
    a.setAttribute('tabindex', '0');
    function go() {
      if (item.disabled) return;
      if (item.id === 'favLine') toggleFavoriteLine();
      else if (item.id === 'style') showPage('style');
      else if (item.id === 'track') showPage('tracks');
      else if (item.id === 'list') runShortcut('toggle-panel');
      else if (item.id === 'maskEdit') editMask();
      else if (item.id === 'fullscreen') { closeMenu(); toggleFullscreen(); }
      else if (item.id === 'autoAlign') autoAlign();
      else if (item.id === 'generateSubtitles') generateSubtitlesInFushi();
      else if (item.id === 'settings') openOptions();
    }
    a.addEventListener('click', go);
    a.addEventListener('keydown', function (e) {
      if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); go(); }
    });
    return a;
  }

  // App 内浏览器（宿主模式）：宿主运行时在拼装闭包里声明了 __fushiHostAdapter（见 content.js
  // fushiHostAdapter 的说明）；扩展的隔离世界里没有这个绑定。
  function inAppHost() {
    try {
      // eslint-disable-next-line no-undef
      return typeof __fushiHostAdapter === 'object' && !!__fushiHostAdapter;
    } catch (_) {
      return false;
    }
  }

  // 正片是 EME 加密流（已挂 MediaKeys = DRM）：音频只有 CDM 解得开，app 拉不到可识别的音频。
  // 与 app 网页档的判据同一个页面信号（web_video_glue.js 的 encrypted）。
  function mediaEncrypted() {
    try {
      var v = videoEl();
      return !!(v && v.mediaKeys);
    } catch (_) {
      return false;
    }
  }

  // 在 Fushi 中生成字幕：DRM 视频说明原因不发；否则用页面上的锚点点开深链（用户这一下点击
  // 的激活态还在，浏览器弹「打开 Fushi？」确认），App 那头拉音频、开字幕工作台。
  function generateSubtitlesInFushi() {
    closeMenu();
    if (mediaEncrypted()) {
      if (typeof window.fushiToast === 'function') window.fushiToast(tr('pc_generate_subtitles_drm'));
      return;
    }
    var info = trackInfo();
    var videoKey = typeof window.fushiVideoKey === 'function' ? window.fushiVideoKey() : '';
    var link = generateSubtitlesLink(location.href,
      trackLanguageCode(videoKey, info.active, window.fushiTrackLangCodes || null), document.title);
    if (!link) return;
    var a = document.createElement('a');
    a.href = link;
    a.rel = 'noopener';
    a.style.display = 'none';
    (document.body || document.documentElement).appendChild(a);
    try { a.click(); } finally { a.remove(); }
    if (typeof window.fushiToast === 'function') window.fushiToast(tr('pc_generate_subtitles_opening'));
  }

  // 自动对轴：执行端 subtitle-align.js（声音够了立刻算、不够先听，结果与进度都由它 toast）。
  // 关掉菜单让用户继续看片——不够时要接着播放才能攒到声音。
  function autoAlign() {
    var A = window.fushiSubtitleAlign;
    if (!A || typeof A.autoAlign !== 'function') return;
    closeMenu();
    A.autoAlign();
  }

  // 当前视频的 Fushi 字幕轨（subtitle-panel.js 契约；缺席时当没有轨）。
  function trackInfo() {
    try {
      if (typeof window.fushiSubtitleTrackList === 'function') {
        var info = window.fushiSubtitleTrackList();
        if (info && Array.isArray(info.tracks)) return info;
      }
    } catch (_) { /* no-op */ }
    return { tracks: [], active: null, offsetMs: 0 };
  }

  function activeTrackLabel() {
    var info = trackInfo();
    for (var i = 0; i < info.tracks.length; i++) {
      if (info.tracks[i].lang === info.active) return info.tracks[i].label || info.active;
    }
    return null;
  }

  function renderOffsetInput(spec) {
    var input = document.createElement('input');
    input.type = 'text';
    input.className = 'fushi-pc-offset-input';
    input.dataset.action = spec.id;
    input.setAttribute('inputmode', 'decimal');
    input.setAttribute('autocomplete', 'off');
    input.setAttribute('spellcheck', 'false');
    input.value = spec.value;
    if (spec.title) {
      input.title = spec.title;
      input.setAttribute('aria-label', spec.title);
    }
    function commit() {
      var ms = parseOffsetSeconds(input.value);
      var ok = ms !== null && typeof window.fushiSubtitleSetOffset === 'function' &&
        window.fushiSubtitleSetOffset(ms) === true;
      if (!ok && ms !== null && typeof window.fushiToast === 'function') window.fushiToast(tr('pc_track_none'));
      refreshOffsetValue(true);
    }
    input.addEventListener('keydown', function (e) {
      if (e.key === 'Enter') { e.preventDefault(); commit(); if (typeof input.blur === 'function') input.blur(); }
      else if (e.key === 'Escape') { e.preventDefault(); refreshOffsetValue(true); if (typeof input.blur === 'function') input.blur(); }
    });
    input.addEventListener('change', commit);
    input.addEventListener('focus', function () { try { input.select(); } catch (_) { /* no-op */ } });
    return input;
  }

  // 偏移变了（按钮 / 快捷键 / 侧边栏）就把输入框回显成真值；正在输入时不打断，force 除外。
  function refreshOffsetValue(force) {
    if (!mainPageEl) return;
    var input = mainPageEl.querySelector ? mainPageEl.querySelector('.fushi-pc-offset-input') : null;
    if (!input) return;
    if (!force && document.activeElement === input) return;
    input.value = formatOffsetSeconds(trackInfo().offsetMs || 0);
  }

  function renderTracksPage() {
    if (!tracksPageEl) return;
    tracksPageEl.textContent = '';
    var back = document.createElement('button');
    back.type = 'button';
    back.className = 'fushi-pc-back';
    back.textContent = tr('sp_track_aria_label');
    prependIcon(back, 'arrow_back', 24);
    back.addEventListener('click', function () { showPage('main'); });
    tracksPageEl.appendChild(back);
    var info = trackInfo();
    if (!info.tracks.length) {
      var empty = document.createElement('div');
      empty.className = 'fushi-pc-empty';
      empty.textContent = tr('pc_track_none');
      tracksPageEl.appendChild(empty);
      return;
    }
    for (var i = 0; i < info.tracks.length; i++) {
      (function (track) {
        var selected = track.lang === info.active;
        var r = row({
          id: 'track-option',
          // 与侧边栏下拉同形：待加载轨带后缀，已加载轨带（条数）。
          label: (track.label || track.lang) + (track.failed ? tr('sp_track_failed_suffix')
            : track.pending ? tr('sp_track_pending_suffix') : '（' + track.length + '）'),
          icon: selected ? 'check' : null,
        });
        r.classList.add('is-action', 'is-track');
        r.dataset.lang = track.lang;
        r.dataset.selected = selected ? '1' : '';
        r.setAttribute('role', 'menuitemradio');
        r.setAttribute('aria-checked', selected ? 'true' : 'false');
        r.setAttribute('tabindex', '0');
        function pick() {
          if (typeof window.fushiSubtitleSelectTrack === 'function') window.fushiSubtitleSelectTrack(track.lang);
          renderTracksPage();
        }
        r.addEventListener('click', pick);
        r.addEventListener('keydown', function (e) {
          if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); pick(); }
        });
        tracksPageEl.appendChild(r);
      })(info.tracks[i]);
    }
  }

  function renderStylePage() {
    if (!stylePageEl) return;
    var mod = S();
    stylePageEl.textContent = '';
    var back = document.createElement('button');
    back.type = 'button';
    back.className = 'fushi-pc-back';
    back.textContent = tr('pc_style_back');
    prependIcon(back, 'arrow_back', 24);
    back.addEventListener('click', function () { showPage('main'); });
    stylePageEl.appendChild(back);
    if (!mod) return;
    var cur = mod.normalize(st.style);
    var controls = styleControls(mod);
    for (var i = 0; i < controls.length; i++) stylePageEl.appendChild(renderStyleControl(controls[i], cur));
    var foot = document.createElement('div');
    foot.className = 'fushi-pc-foot';
    var reset = document.createElement('button');
    reset.type = 'button';
    reset.className = 'fushi-pc-foot-reset';
    reset.textContent = tr('pc_style_reset');
    prependIcon(reset, 'restart_alt', 18);
    reset.addEventListener('click', function () { writeStyle(mod.DEFAULTS, true); });
    var more = document.createElement('button');
    more.type = 'button';
    more.className = 'fushi-pc-foot-more';
    more.textContent = tr('pc_style_more');
    prependIcon(more, 'settings', 18);
    more.addEventListener('click', openOptions);
    foot.appendChild(reset);
    foot.appendChild(more);
    stylePageEl.appendChild(foot);
  }

  // M3E 滑杆的已选段（主色轨道）长度：CSS 读 --fushi-pc-fill 画渐变（WebKit 没有 ::-moz-range-progress）。
  function paintRangeFill(input, spec) {
    var span = Number(spec.max) - Number(spec.min);
    var pct = span > 0 ? ((Number(input.value) - Number(spec.min)) / span) * 100 : 0;
    pct = Math.min(100, Math.max(0, isFinite(pct) ? pct : 0));
    try {
      if (input.style && typeof input.style.setProperty === 'function') input.style.setProperty('--fushi-pc-fill', pct.toFixed(1) + '%');
    } catch (_) { /* no-op */ }
  }

  function renderStyleControl(spec, cur) {
    var el = document.createElement('div');
    el.className = 'fushi-pc-style-row';
    el.dataset.field = spec.id;
    var label = document.createElement('span');
    label.className = 'fushi-pc-style-label';
    label.textContent = spec.label;
    el.appendChild(label);
    if (spec.kind === 'range') {
      var wrap = document.createElement('span');
      wrap.className = 'fushi-pc-range';
      var input = document.createElement('input');
      input.type = 'range';
      input.min = String(spec.min);
      input.max = String(spec.max);
      input.step = String(spec.step);
      input.value = String(cur[spec.id]);
      var out = document.createElement('output');
      out.textContent = String(cur[spec.id]);
      paintRangeFill(input, spec);
      input.addEventListener('input', function () {
        out.textContent = input.value;
        paintRangeFill(input, spec);
        var patch = {};
        patch[spec.id] = Number(input.value);
        writeStyle(patch, false);
      });
      wrap.appendChild(input);
      wrap.appendChild(out);
      el.appendChild(wrap);
      return el;
    }
    if (spec.kind === 'switch') {
      // 整行就是开关（与主页面的开关行同一套 M3E 轨道 + 拇指），点 / Enter / 空格都翻转。
      var on = !!cur[spec.id];
      el.classList.add('is-switch');
      el.setAttribute('role', 'switch');
      el.setAttribute('tabindex', '0');
      el.setAttribute('aria-checked', on ? 'true' : 'false');
      if (spec.hint) el.title = spec.hint;
      var sw = document.createElement('span');
      sw.className = 'fushi-pc-switch';
      sw.dataset.on = on ? '1' : '';
      var check = iconEl('check', 16, 'fushi-pc-switch-icon');
      if (check) sw.appendChild(check);
      el.appendChild(sw);
      var flipSwitch = function (refocus) {
        var patch = {};
        patch[spec.id] = !on;
        writeStyle(patch, true);
        // 立即提交会重绘整页，键盘用户的焦点跟回同一行，不掉回菜单开头。
        if (refocus && stylePageEl && typeof stylePageEl.querySelector === 'function') {
          var again = stylePageEl.querySelector('[data-field="' + spec.id + '"]');
          if (again && typeof again.focus === 'function') again.focus();
        }
      };
      el.addEventListener('click', function () { flipSwitch(false); });
      el.addEventListener('keydown', function (e) {
        if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); flipSwitch(true); }
      });
      return el;
    }
    if (spec.kind === 'segmented') {
      var seg = document.createElement('span');
      seg.className = 'fushi-pc-seg';
      for (var i = 0; i < spec.options.length; i++) {
        (function (opt) {
          var b = document.createElement('button');
          b.type = 'button';
          b.dataset.value = opt.value;
          b.dataset.on = cur[spec.id] === opt.value ? '1' : '';
          b.textContent = opt.label;
          b.addEventListener('click', function () {
            var patch = {};
            patch[spec.id] = opt.value;
            writeStyle(patch, true);
          });
          seg.appendChild(b);
        })(spec.options[i]);
      }
      el.appendChild(seg);
      return el;
    }
    // color：存的空串 = 跟随主题；<input type="color"> 没有「空」态，所以用默认色回显，
    // 并单给一颗「跟随主题」把值清回空串，不把「没设过」偷偷变成一个具体颜色。
    var colorWrap = document.createElement('span');
    colorWrap.className = 'fushi-pc-color';
    var color = document.createElement('input');
    color.type = 'color';
    color.value = cur[spec.id] || spec.fallback || '#ffffff';
    color.addEventListener('input', function () {
      var patch = {};
      patch[spec.id] = color.value;
      writeStyle(patch, false);
    });
    var auto = document.createElement('button');
    auto.type = 'button';
    auto.className = 'fushi-pc-color-auto';
    auto.dataset.on = cur[spec.id] ? '' : '1';
    auto.textContent = tr('opt_subtitleStyle_follow_theme');
    // M3E 筛选 chip：选中态带前置 check。
    if (!cur[spec.id]) prependIcon(auto, 'check', 18);
    auto.addEventListener('click', function () {
      var patch = {};
      patch[spec.id] = '';
      writeStyle(patch, true);
    });
    colorWrap.appendChild(color);
    colorWrap.appendChild(auto);
    el.appendChild(colorWrap);
    return el;
  }

  function showPage(page) {
    st.page = page;
    if (page === 'style') renderStylePage();
    if (page === 'tracks') renderTracksPage();
    if (page === 'main') renderMain();
    if (mainPageEl) mainPageEl.hidden = page !== 'main';
    if (stylePageEl) stylePageEl.hidden = page !== 'style';
    if (tracksPageEl) tracksPageEl.hidden = page !== 'tracks';
    position();
  }

  function ensureMenu() {
    if (menuEl) return menuEl;
    menuEl = document.createElement('div');
    menuEl.id = MENU_ID;
    menuEl.setAttribute('role', 'menu');
    stamp(menuEl);
    mainPageEl = document.createElement('div');
    mainPageEl.className = 'fushi-pc-page';
    stylePageEl = document.createElement('div');
    stylePageEl.className = 'fushi-pc-page';
    stylePageEl.hidden = true;
    tracksPageEl = document.createElement('div');
    tracksPageEl.className = 'fushi-pc-page';
    tracksPageEl.hidden = true;
    menuEl.appendChild(mainPageEl);
    menuEl.appendChild(stylePageEl);
    menuEl.appendChild(tracksPageEl);
    sealEvents(menuEl);
    return menuEl;
  }

  function applyMenuTheme() {
    // 风格随设置变：已挂在页上的宿主 theme.js applyToHostPage 会按 id 重盖，但菜单关着时可能还没
    // 挂进文档（getElementById 找不到），按钮也可能刚被站点摘下——两者在这里补盖一次。
    stamp(btnEl);
    if (!menuEl) return;
    stamp(menuEl);
    var t = themeOf();
    if (t === 'light' || t === 'dark') menuEl.setAttribute('data-theme', t);
    else menuEl.removeAttribute('data-theme');
  }

  function openMenu() {
    ensureMenu();
    var parent = document.fullscreenElement || document.body;
    // 全屏目标是 <video> 时不能往里塞：媒体元素的子节点是 fallback 内容，永远不渲染
    // （mobile-drawer.js 同一条护栏）。那种页面退回 body——不全屏时本来就对。
    if (parent && parent.tagName === 'VIDEO') parent = document.body;
    if (parent && menuEl.parentNode !== parent) parent.appendChild(menuEl);
    applyMenuTheme();
    st.open = true;
    st.page = 'main';
    var vf = videoFavorite();
    if (vf && typeof vf.refresh === 'function') {
      try { Promise.resolve(vf.refresh(false)).then(rerenderIfOpen, function () {}); } catch (_) { /* no-op */ }
    }
    renderMain();
    if (mainPageEl) mainPageEl.hidden = false;
    if (stylePageEl) stylePageEl.hidden = true;
    if (tracksPageEl) tracksPageEl.hidden = true;
    menuEl.dataset.open = '1';
    if (btnEl) btnEl.setAttribute('aria-expanded', 'true');
    position();
    placeFloatingButton();
  }

  function closeMenu() {
    st.open = false;
    if (menuEl) menuEl.dataset.open = '';
    if (btnEl) btnEl.setAttribute('aria-expanded', 'false');
    placeFloatingButton();
  }

  function toggleMenu() { if (st.open) closeMenu(); else openMenu(); }

  function position() {
    if (!menuEl || !btnEl || !st.open) return;
    var r = btnEl.getBoundingClientRect();
    var size = { width: menuEl.offsetWidth, height: menuEl.offsetHeight };
    var view = { width: window.innerWidth || 0, height: window.innerHeight || 0 };
    var p = placeMenu(r, size, view);
    var o = fixedOriginOf(menuEl);
    menuEl.style.left = Math.round((p.left - o.x) / o.sx) + 'px';
    menuEl.style.top = Math.round((p.top - o.y) / o.sy) + 'px';
  }

  // ────────────────────────────── 动作 ──────────────────────────────

  function hasTrack() {
    try {
      var store = window.fushiEpisodeCues;
      if (!store || typeof window.fushiVideoKey !== 'function') return false;
      var prefix = window.fushiVideoKey() + '|';
      for (var k in store) {
        if (k.indexOf(prefix) === 0 && store[k] && store[k].length) return true;
      }
    } catch (_) { /* no-op */ }
    return false;
  }

  // 外挂轨的 lang 前缀由 subtitle-panel.js 定义，是轨身份的一部分（README「不翻译的东西」）。
  // 这里只做判据，不产生新身份。
  function hasExternalTrack() {
    try {
      var store = window.fushiEpisodeCues;
      if (!store || typeof window.fushiVideoKey !== 'function') return false;
      var prefix = window.fushiVideoKey() + '|';
      for (var k in store) {
        if (k.indexOf(prefix) !== 0 || !store[k] || !store[k].length) continue;
        var lang = k.slice(prefix.length);
        if (lang.indexOf('外挂:') === 0) return true;
      }
    } catch (_) { /* no-op */ }
    return false;
  }

  function writePrefs(obj) {
    Object.assign(st.prefs, obj);
    renderMain();
    paintButton();
    try { chrome.storage.local.set(obj); } catch (_) { /* no-op */ }
  }

  function flip(id) {
    if (id === 'overlay') {
      var write = overlayToggleWrite(overlayEffective());
      if (PANEL_GATE_KEY in write) st.gate = SETTINGS.toggle(write, PANEL_GATE_KEY);
      return writePrefs(write);
    }
    if (id === 'hidden') {
      // 隐藏字幕的状态与 style 注入归 content.js 独占（见那里的所有权注释），这里只转发。
      // 它自己写 subtitleHidden + toast，我们等 storage.onChanged 回读，不抢着写。
      if (typeof window.fushiToggleSubtitleHiding === 'function') window.fushiToggleSubtitleHiding();
      return;
    }
    if (id === 'replaceNative') return writePrefs({ subtitleReplaceNative: !st.prefs.subtitleReplaceNative });
    if (id === 'mergeAsr') return writePrefs({ subtitleMergeAsrSentences: !st.prefs.subtitleMergeAsrSentences });
    if (id === 'allTracks') return writePrefs({ subtitleOverlayAllTracks: !st.prefs.subtitleOverlayAllTracks });
    if (id === 'background') return writePrefs({ subtitleOverlayBackground: !st.prefs.subtitleOverlayBackground });
    if (id === 'study') return writePrefs({ studyTrackVideo: !st.prefs.studyTrackVideo });
    if (id === 'mask') {
      var sm = subtitleMask();
      if (sm) { sm.setEnabled(!sm.state().enabled); renderMain(); }
      return;
    }
    if (id === 'favVideo') {
      var vf = videoFavorite();
      if (vf) Promise.resolve(vf.toggleVideo()).then(rerenderIfOpen, rerenderIfOpen);
    }
  }

  // ── 字幕遮布：状态与执行端都在 subtitle-mask.js（window.fushiSubtitleMask），这里只读与转发 ──
  function subtitleMask() {
    var sm = window.fushiSubtitleMask;
    return sm && typeof sm.state === 'function' && typeof sm.setEnabled === 'function' ? sm : null;
  }
  function maskOn() {
    var sm = subtitleMask();
    try { return !!(sm && sm.state().enabled); } catch (_) { return false; }
  }
  // 「调整遮布」：关菜单（菜单压在画面上会挡住要摆的遮布）再进编辑模式。
  function editMask() {
    var sm = subtitleMask();
    if (!sm || typeof sm.edit !== 'function') return;
    closeMenu();
    sm.edit();
  }

  // ── 收藏（反馈 KGC1ifR1a3）：状态与执行端都在 video-favorite.js，这里只读与转发 ──
  function videoFavorite() {
    var vf = window.fushiVideoFavorite;
    return vf && typeof vf.toggleVideo === 'function' ? vf : null;
  }
  function favoriteState() {
    var vf = videoFavorite();
    if (!vf) return { lineText: '', lineFavorited: false, videoFavorited: false };
    var cue = null;
    try { cue = vf.currentCue(); } catch (_) { cue = null; }
    return {
      lineText: cue && cue.text ? String(cue.text) : '',
      lineFavorited: !!(cue && vf.isCueFavorited(cue)),
      videoFavorited: !!vf.isVideoFavorited(),
    };
  }
  function rerenderIfOpen() {
    if (st.open && st.page === 'main') renderMain();
  }
  function toggleFavoriteLine() {
    var vf = videoFavorite();
    if (!vf) return;
    var cue = vf.currentCue();
    if (!cue) return;
    Promise.resolve(vf.toggleCue(cue)).then(rerenderIfOpen, rerenderIfOpen);
  }

  function runShortcut(action) {
    if (typeof window.fushiSubtitleShortcut !== 'function') return;
    var ok = window.fushiSubtitleShortcut(action) === true;
    if (action === 'toggle-panel' && ok) closeMenu();
  }

  function openOptions() {
    try { chrome.runtime.sendMessage({ type: 'openOptions' }); } catch (_) { /* no-op */ }
    closeMenu();
  }

  // 滑杆拖动期间每一帧都写盘没有意义（覆盖层读的是同一份 storage，120ms 去抖足够跟手），
  // 与 options.js 同一条去抖纪律；离散控件（对齐/描边/跟随主题/恢复默认）立即落盘。
  function writeStyle(patch, immediate) {
    var mod = S();
    if (!mod) return;
    st.style = mod.normalize(Object.assign({}, mod.normalize(st.style), patch));
    if (styleWriteTimer) clearTimeout(styleWriteTimer);
    var commit = function () {
      styleWriteTimer = null;
      var write = stylePatchWrite(st.style, null, mod);
      try {
        if (write.remove) chrome.storage.local.remove(write.remove);
        else chrome.storage.local.set(defineKey(write.set, write.value));
      } catch (_) { /* no-op */ }
    };
    if (immediate) { commit(); renderStylePage(); } else styleWriteTimer = setTimeout(commit, 120);
  }

  function defineKey(key, value) {
    var o = {};
    o[key] = value;
    return o;
  }

  // ────────────────────────────── 装载与同步 ──────────────────────────────

  var PREF_KEYS = [
    SETTING_KEY, PANEL_GATE_KEY, 'subtitleOverlayEnabled', 'subtitleReplaceNative', 'subtitleMergeAsrSentences',
    'subtitleOverlayAllTracks',
    'subtitleOverlayBackground', 'subtitleHidden', 'subtitleStyle', 'studyTrackVideo',
    // 字幕遮布的值归 subtitle-mask.js；这里订阅它只为菜单开着时重绘开关态。
    'subtitleMask',
  ];

  function adoptStored(stored) {
    var s = stored || {};
    st.enabled = SETTINGS.toggle(s, SETTING_KEY);
    st.gate = SETTINGS.toggle(s, PANEL_GATE_KEY);
    st.prefs = readPrefs(s);
    if (Object.prototype.hasOwnProperty.call(s, 'subtitleStyle')) st.style = s.subtitleStyle || null;
  }

  try {
    chrome.storage.local.get(PREF_KEYS, function (r) {
      adoptStored(r || {});
      ensureButton();
      if (st.open) renderMain();
    });
  } catch (_) { /* no-op */ }

  try {
    chrome.storage.onChanged.addListener(function (changes, area) {
      if (area !== 'local' || !changes) return;
      var touched = false;
      for (var i = 0; i < PREF_KEYS.length; i++) {
        if (changes[PREF_KEYS[i]]) {
          var next = {};
          next[PREF_KEYS[i]] = changes[PREF_KEYS[i]].newValue;
          adoptStored(Object.assign({}, snapshot(), next));
          touched = true;
        }
      }
      if (!touched) return;
      ensureButton();
      if (st.open) {
        renderMain();
        if (st.page === 'style') renderStylePage();
      }
    });
  } catch (_) { /* no-op */ }

  function snapshot() {
    var s = {};
    s[SETTING_KEY] = st.enabled;
    s[PANEL_GATE_KEY] = st.gate;
    s.subtitleOverlayEnabled = st.prefs.subtitleOverlayEnabled;
    s.subtitleReplaceNative = st.prefs.subtitleReplaceNative;
    s.subtitleMergeAsrSentences = st.prefs.subtitleMergeAsrSentences;
    s.subtitleOverlayAllTracks = st.prefs.subtitleOverlayAllTracks;
    s.subtitleOverlayBackground = st.prefs.subtitleOverlayBackground;
    s.subtitleHidden = st.prefs.subtitleHidden;
    s.studyTrackVideo = st.prefs.studyTrackVideo;
    s.subtitleStyle = st.style;
    return s;
  }

  // 点菜单外、按 Esc 都关菜单。Esc 在 capture 阶段吞掉这一次按键，站点自己的 Esc 处理
  // （退全屏/关面板）不再同时发生；菜单没开时一概放行，与 content.js 的弹窗同一分工。
  document.addEventListener('pointerdown', function (e) {
    if (!st.open) return;
    var t = e.target;
    if (menuEl && menuEl.contains(t)) return;
    if (btnEl && btnEl.contains(t)) return;
    closeMenu();
  }, true);

  document.addEventListener('keydown', function (e) {
    if (!st.open || e.key !== 'Escape') return;
    closeMenu();
    e.stopPropagation();
  }, true);

  document.addEventListener('fullscreenchange', function () {
    closeMenu();
    ensureButton();
    // 站点在 fullscreenchange 之后才按新尺寸重排播放器：两帧后按落定的几何再摆一次。
    if (typeof requestAnimationFrame === 'function') {
      requestAnimationFrame(function () { requestAnimationFrame(function () { ensureButton(); }); });
    }
  });

  // BUG-3144：悬浮按钮是 fixed 浮层，视频随页面滚动 / 播放器自己挪位时它不会跟着动——此前只在
  // resize、悬停和每秒轮询时重摆，滚动一下按钮就停在原处「飞」离视频。滚动（含内部滚动容器，
  // capture）与尺寸变化都按帧合并重摆。
  var replaceRaf = 0;
  function scheduleReplace() {
    if (replaceRaf) return;
    var run = function () {
      replaceRaf = 0;
      if (site === 'netflix') ensureButton();
      else placeFloatingButton();
      position();
    };
    if (typeof requestAnimationFrame === 'function') replaceRaf = requestAnimationFrame(run);
    else run();
  }
  window.addEventListener('resize', scheduleReplace);
  window.addEventListener('scroll', scheduleReplace, { capture: true, passive: true });

  // 通用悬浮按钮的显隐跟指针：落在视频画面上才出现，与站点控件一个作息。
  // 判据是**几何**（指针坐标在正片矩形内），不是 DOM 包含：几乎所有播放器都在 <video> 上
  // 盖一层控件 / 手势层，它们是 <video> 父容器的兄弟而不是后代（m.youtube.com 的 plasma
  // 播放器：video 独占 .html5-video-container，触控层全在它外面），按 DOM 包含判，指针
  // 永远「不在视频上」，按钮永远 opacity 0（反馈 Mb6qKIhwEm：安卓上看不到换字幕的按钮）。
  // 触屏没有悬停：pointerover 在手指按下时带坐标触发，点一下画面即出现，点画面外即淡出。
  function onPointer(e) {
    if (!btnEl || !btnEl.classList.contains('is-floating')) return;
    var t = e.target;
    var inside = !!((t && btnEl.contains && btnEl.contains(t)) ||
      pointInVideo(floatingRegion(videoEl()), e.clientX, e.clientY));
    if (inside === st.hoverVideo) return;
    st.hoverVideo = inside;
    placeFloatingButton();
  }
  document.addEventListener('pointerover', onPointer, true);
  // 同一层覆盖元素里移动不会再触发 pointerover（控件层常比画面大），移动也要判一次。
  document.addEventListener('pointermove', onPointer, { capture: true, passive: true });

  // 站点 SPA 导航、YouTube 控制栏重建或视频换挂载点后，轮询确认按钮仍在正确容器里。
  setInterval(function () {
    ensureButton();
    if (st.open) {
      position();
      // 偏移可能被快捷键 / 侧边栏改了：菜单开着时回显真值（正在输入时不打断）。
      if (st.page === 'main') refreshOffsetValue(false);
    }
  }, 1000);

  if (window.fushiTheme && typeof window.fushiTheme.onChange === 'function') {
    try { window.fushiTheme.onChange(applyMenuTheme); } catch (_) { /* no-op */ }
  }
  // 收藏状态由 App 回包更新（别的入口收藏了 / 换视频）：菜单开着就跟着重画。
  if (window.fushiVideoFavorite && typeof window.fushiVideoFavorite.onChange === 'function') {
    try { window.fushiVideoFavorite.onChange(rerenderIfOpen); } catch (_) { /* no-op */ }
  }
  if (window.fushiI18n && typeof window.fushiI18n.onChange === 'function') {
    try {
      window.fushiI18n.onChange(function () {
        paintButton();
        paintFsButton();
        if (st.open) { renderMain(); if (st.page === 'style') renderStylePage(); }
      });
    } catch (_) { /* no-op */ }
  }

  // 伪全屏进/退会派发 fullscreenchange：刷新悬浮钮的图标与文案，菜单开着就重画那一行。
  document.addEventListener('fullscreenchange', function () {
    paintFsButton();
    rerenderIfOpen();
  }, true);

  return api;
});
