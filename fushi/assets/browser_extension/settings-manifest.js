// 浏览器扩展设置项的唯一描述表（架构重构 M3，审计 browser-ext-settings-handcopied）。
//
// 键名、缺省值、取值表、上下限只在这里写一次：
// - 扩展侧：options.js（开关 / 下拉缺省）、subtitle-style.js（字幕外观缺省 / 上下限 / 字体栈）、
//   video-shortcuts.js（默认组合键、默认关的动作、快退秒数 / 按住倍速取值）都从
//   self.FUSHI_SETTINGS_MANIFEST 取，不再各写一份常量；各运行时脚本（content.js、subtitle-panel.js、
//   player-controls.js、side-panel.js、touch-lookup.js、mobile-drawer.js、study-tracker.js、
//   vendor/action-popup.js）读开关一律经下面的 toggle / toggleDefault，不写字面回落
//   （守卫 settings-manifest-runtime-reads.test.js）；
// - app 侧：fushi/tool/gen_browser_extension_settings.dart 把下面的 JSON 生成成
//   fushi/lib/src/settings/web_browser_extension_settings_manifest.dart（入库），
//   「浏览器设置」里扩展那几组从生成的 const 表取缺省。守卫
//   fushi/test/settings/web_browser_extension_settings_manifest_test.dart 比对「重新生成无差异」。
//
// 以后新增一项只改这里，然后跑 `dart run tool/gen_browser_extension_settings.dart`（在 fushi/ 下）
// 与 `node scripts/sync-mirrors.mjs`。
//
// 格式约束：BEGIN / END 两个标记之间必须是**纯 JSON**（生成器按 JSON 解析，不解析 JS）。
// 说明写在各项的 "note" 里。设置键名同时落在 chrome.storage 与 app 的
// web_browser_extension_storage 偏好里，属冻结的持久化名，一个不改。
//
// 同步、可 importScripts、可 <script>，与 fushi-defaults.js 同一模式；Node 测试经 require 取。
(function (root) {
  'use strict';
  var manifest = /* FUSHI_SETTINGS_MANIFEST_BEGIN */ {
    "toggles": {
      "shiftHoverLookup": { "default": true, "note": "Hold Shift and hover to look up (page text and side-panel cue rows). Off leaves click and the other lookup entries." },
      "netflixSubtitlePanel": { "default": false, "note": "Master gate for subtitle features (Fushi subtitles / cue list)." },
      "subtitleOverlayEnabled": { "default": true, "note": "Fushi subtitle overlay on the video." },
      "subtitleDragDropEnabled": { "default": true, "note": "" },
      "subtitleAutoScroll": { "default": true, "note": "" },
      "netflixHideNextEpisode": { "default": true, "note": "" },
      "subtitlePauseOnLookup": { "default": true, "note": "Matches the app pauseOnLookup default true (TODO-1108); an explicit choice (incl. legacy key) wins." },
      "subtitleResumeOnLookupLeave": { "default": true, "note": "Leaving the cue and popup closes the popup and resumes (matches app resume_on_lookup_leave)." },
      "subtitleOverlayAutoLookup": { "default": false, "note": "" },
      "subtitleLookupOnPage": { "default": true, "note": "Side-panel lookups render on the page: the side panel cannot draw past its own bounds." },
      "subtitleOverlayAllTracks": { "default": false, "note": "" },
      "subtitleOverlayBackground": { "default": true, "note": "Translucent backdrop under video subtitles (off leaves outlined text only)." },
      "studyTrackVideo": { "default": true, "note": "Count web video watch time in Fushi study stats; condition in studyTrackVideoCondition." },
      "subtitleReplaceNative": { "default": false, "note": "Draw whole-sentence cues from the prefetched track and hide native captions (changes the site look, off by default)." },
      "subtitleMergeAsrSentences": { "default": false, "note": "Merge YouTube auto captions into sentences by punctuation / pauses (heuristic, off by default)." },
      "subtitleHidden": { "default": false, "note": "Hidden subtitles is the live display state; whether Shift+H toggles it is a separate shortcut switch." },
      "touchLookupTap": { "default": true, "note": "Tap to look up on touch screens (main mobile entry); touch gestures only." },
      "touchLookupHold": { "default": false, "note": "Long-press to look up (conflicts with the system selection menu, off by default)." },
      "extensionPureBlack": { "default": false, "note": "Pure black page background in dark mode (same as the app pure-black option)." },
      "mobileSubtitleDrawer": { "default": true, "note": "Android has no chrome.sidePanel: cue-list drawer at the video page edge on touch devices." },
      "playerControls": { "default": true, "note": "Fushi subtitle button in the player control bar. Off mounts nothing on video pages." },
      "videoShortcutPrevCue": { "default": true, "note": "" },
      "videoShortcutNextCue": { "default": true, "note": "" },
      "videoShortcutReplayCue": { "default": true, "note": "" },
      "videoShortcutTogglePanel": { "default": true, "note": "" },
      "videoShortcutToggleSubtitleHide": { "default": true, "note": "" },
      "videoShortcutToggleSubtitleMask": { "default": true, "note": "" },
      "videoShortcutOffsetMinus": { "default": true, "note": "" },
      "videoShortcutOffsetPlus": { "default": true, "note": "" },
      "videoShortcutOffsetReset": { "default": true, "note": "" },
      "videoShortcutCopyCue": { "default": true, "note": "" },
      "videoShortcutFavoriteCue": { "default": true, "note": "" },
      "videoShortcutRateDown": { "default": true, "note": "" },
      "videoShortcutRateUp": { "default": true, "note": "" },
      "videoShortcutSeekBack": { "default": true, "note": "" },
      "videoShortcutSeekForward": { "default": true, "note": "" },
      "videoShortcutHoldSpeed": { "default": false, "note": "Bare key E: off by default (videoShortcuts.defaultOff); the legacy videoShortcutsEnabled does not turn it on." }
    },
    "selects": {
      "extensionTheme": { "default": "auto", "note": "Theme (read by theme.js)." },
      "extensionLanguage": { "default": "app", "note": "UI language (read by i18n.js)." },
      "scanModifier": { "default": "shift", "note": "Hover lookup modifier: shift / ctrl / alt / meta / none." },
      "subtitleOverlayBlur": { "default": "none", "options": ["none", "primary", "secondary", "both"], "legacyTrue": "both", "note": "Spoiler blur target on the video overlay: main track, secondary track or both. Used to be an on/off toggle: a stored true reads as legacyTrue, a stored false as the default." },
      "studyTrackVideoCondition": { "default": "fushiSubtitle", "note": "When web video counts as immersion time: fushiSubtitle / anySubtitle / always." },
      "videoSeekSeconds": { "default": "5", "note": "Seek back / forward seconds; options in videoShortcuts.seekSeconds." },
      "videoHoldSpeedRate": { "default": "2", "note": "Hold-to-speed rate; options in videoShortcuts.holdRate." }
    },
    "subtitleStyle": {
      "key": "subtitleStyle",
      "defaults": {
        "fontFamily": "",
        "fontScale": 100,
        "fontWeight": 600,
        "letterSpacing": 1,
        "lineHeight": 145,
        "textAlign": "center",
        "textColor": "",
        "shadow": "soft",
        "outlineWidth": 0,
        "outlineColor": "",
        "backgroundColor": "",
        "backgroundOpacity": 72,
        "borderRadius": 8,
        "padding": 100,
        "boxWidth": 0,
        "boxHeight": 0,
        "boxAutoFit": true
      },
      "limits": {
        "fontScale": [50, 300],
        "fontWeight": [100, 900],
        "letterSpacing": [-5, 30],
        "lineHeight": [100, 250],
        "backgroundOpacity": [0, 100],
        "borderRadius": [0, 32],
        "padding": [0, 300],
        "boxWidth": [0, 100],
        "boxHeight": [0, 60],
        "outlineWidth": [0, 8]
      },
      "boxFloor": { "boxWidth": 20, "boxHeight": 5 },
      "defaultFontFamily": "\"Hiragino Sans\", \"Yu Gothic UI\", sans-serif",
      "defaultTextColor": "#f7f8f2",
      "defaultBackgroundColor": "#0c0f0d",
      "defaultOutlineColor": "#000000",
      "fontSuggestions": [
        "\"Hiragino Sans\", \"Yu Gothic UI\", sans-serif",
        "\"Hiragino Maru Gothic ProN\", \"BIZ UDPGothic\", \"Yu Gothic UI\", sans-serif",
        "\"Hiragino Mincho ProN\", \"Yu Mincho\", serif",
        "\"Noto Sans JP\", \"Noto Sans CJK JP\", sans-serif",
        "\"Noto Serif JP\", \"Noto Serif CJK JP\", serif",
        "system-ui, sans-serif",
        "sans-serif",
        "serif",
        "monospace"
      ]
    },
    "videoShortcuts": {
      "keysSetting": "videoShortcutKeys",
      "defaultCombos": {
        "prev-cue": "ArrowLeft",
        "next-cue": "ArrowRight",
        "replay-cue": "ArrowUp",
        "toggle-panel": "Shift+KeyS",
        "toggle-subtitle-hide": "Shift+KeyH",
        "toggle-subtitle-mask": "Shift+KeyB",
        "offset-minus": "Ctrl+Shift+ArrowLeft",
        "offset-plus": "Ctrl+Shift+ArrowRight",
        "offset-reset": "Ctrl+Shift+ArrowDown",
        "copy-cue": "Ctrl+Shift+KeyZ",
        "favorite-cue": "Ctrl+Shift+KeyF",
        "rate-down": "Ctrl+Shift+BracketLeft",
        "rate-up": "Ctrl+Shift+BracketRight",
        "seek-back": "Shift+ArrowLeft",
        "seek-forward": "Shift+ArrowRight",
        "hold-speed": "KeyE"
      },
      "defaultOff": ["hold-speed"],
      "seekSeconds": { "setting": "videoSeekSeconds", "options": ["1", "2", "3", "5", "10", "15", "30"], "default": "5" },
      "holdRate": { "setting": "videoHoldSpeedRate", "options": ["1.5", "2", "2.5", "3", "4"], "default": "2" }
    }
  } /* FUSHI_SETTINGS_MANIFEST_END */;

  function deepFreeze(value) {
    if (value && typeof value === 'object') {
      Object.keys(value).forEach(function (k) { deepFreeze(value[k]); });
      Object.freeze(value);
    }
    return value;
  }
  // 运行时脚本读开关一律经这两个函数（复审 PR #4724：缺省值不许再以 `x !== false` /
  // `x === true` / 三元回落的形式散落在各脚本里——那样改了上面的 default，设置页和 app
  // 跟着变，网页上的实际行为却不变）。守卫 settings-manifest-runtime-reads.test.js。
  // - toggle(saved, key)：saved[key] 是布尔就取它，否则（没存 / 被删 / 类型不对）回落 default；
  // - toggleDefault(key)：storage 还没读回来之前的初值。
  // 不可枚举、不在 JSON 区块内：生成器与 Object.keys(manifest) 看不到它们。
  function toggleSpec(key) {
    var spec = manifest.toggles[key];
    if (!spec) throw new Error('settings-manifest.js: unknown toggle ' + key);
    return spec;
  }
  function toggleDefault(key) { return toggleSpec(key).default; }
  function toggle(saved, key) {
    var spec = toggleSpec(key);
    var value = saved && typeof saved === 'object' ? saved[key] : undefined;
    return typeof value === 'boolean' ? value : spec.default;
  }
  // 下拉项同理：select(saved, key) 取存着的字符串，描述表列了 options 的还要在取值表内；
  // 由开关改成多选一的键（legacyTrue）存量是布尔：true 读成 legacyTrue，false 即缺省。
  function selectSpec(key) {
    var spec = manifest.selects[key];
    if (!spec) throw new Error('settings-manifest.js: unknown select ' + key);
    return spec;
  }
  function selectDefault(key) { return selectSpec(key).default; }
  function select(saved, key) {
    var spec = selectSpec(key);
    var value = saved && typeof saved === 'object' ? saved[key] : undefined;
    if (value === true && spec.legacyTrue) return spec.legacyTrue;
    if (typeof value !== 'string' || value === '') return spec.default;
    return !spec.options || spec.options.indexOf(value) >= 0 ? value : spec.default;
  }
  Object.defineProperty(manifest, 'select', { value: select });
  Object.defineProperty(manifest, 'selectDefault', { value: selectDefault });
  Object.defineProperty(manifest, 'toggle', { value: toggle });
  Object.defineProperty(manifest, 'toggleDefault', { value: toggleDefault });
  deepFreeze(manifest);
  if (root) root.FUSHI_SETTINGS_MANIFEST = manifest;
  try { if (typeof module !== 'undefined' && module.exports) module.exports = manifest; } catch (_) { /* no-op */ }
})(globalThis);
