// 单词发音音量（反馈 X28C4x4Enr：app 里调低的「查词音量」对扩展不起作用，扩展一直按最大音量放）。
//
// 真相源是 app 的「查词音量」偏好，随查词响应的 theme 以 `--fushi-lookup-audio-volume`（0..1）下发；
// 扩展这边多一个**只作用于浏览器**的可选覆盖 `wordAudioVolume`（百分比 0–100，缺省 = 跟随 Fushi，
// 与 popup-size.js 的字号覆盖同一做法：跟随时完全不存值）。连无头服务端（fushi_server）或旧 app 时
// 没有下发值，跟随就是原样音量。
//
// 播放端只认 window.lookupAudioVolume（vendor/popup.js 的 <audio>、bridge-shim.js 交给 offscreen 的
// 音量），本文件是扩展里它的唯一写入点。页面弹窗 / 侧边栏 / 嵌套层都装本文件，下发值经
// vendor/dict-media.js applyFushiPopupDisplayPrefs 交进来。
var FUSHI_WORD_AUDIO_VOLUME_KEY = 'wordAudioVolume';

// 存储值 → 有效百分比；缺省 / 非数 / 越界一律 null（= 跟随 Fushi），越界不静默夹成别的值。
function fushiNormalizeWordAudioVolume(value) {
  if (typeof value !== 'number' || !isFinite(value)) return null;
  var n = Math.round(value);
  return n >= 0 && n <= 100 ? n : null;
}

var fushiWordAudioVolumeOwn = null; // 浏览器自己的百分比；null = 跟随
var fushiWordAudioVolumeApp = 1; // app 最近一次下发的 0..1
function fushiSyncWordAudioVolume() {
  window.lookupAudioVolume = fushiWordAudioVolumeOwn === null
    ? fushiWordAudioVolumeApp : fushiWordAudioVolumeOwn / 100;
}
function fushiSetWordAudioVolume(value) {
  fushiWordAudioVolumeOwn = fushiNormalizeWordAudioVolume(value);
  fushiSyncWordAudioVolume();
}
function fushiApplyAppWordAudioVolume(theme) {
  var v = parseFloat(theme && theme['--fushi-lookup-audio-volume']);
  fushiWordAudioVolumeApp = v >= 0 && v <= 1 ? v : 1;
  fushiSyncWordAudioVolume();
}

(function () {
  if (typeof window === 'undefined') return; // 没有页面（node require 只取纯函数）：没有播放端可写
  fushiSyncWordAudioVolume();
  if (typeof chrome === 'undefined' || !chrome.storage || !chrome.storage.local) return; // node 测试：跟随
  chrome.storage.local.get([FUSHI_WORD_AUDIO_VOLUME_KEY]).then(function (saved) {
    fushiSetWordAudioVolume(saved[FUSHI_WORD_AUDIO_VOLUME_KEY]);
  }, function () { /* 扩展刚重载、上下文失效：跟随 */ });
  chrome.storage.onChanged.addListener(function (changes, area) {
    if (area !== 'local' || !changes[FUSHI_WORD_AUDIO_VOLUME_KEY]) return;
    fushiSetWordAudioVolume(changes[FUSHI_WORD_AUDIO_VOLUME_KEY].newValue);
  });
})();

if (typeof module !== 'undefined' && module.exports) {
  module.exports = { FUSHI_WORD_AUDIO_VOLUME_KEY, fushiNormalizeWordAudioVolume };
}
