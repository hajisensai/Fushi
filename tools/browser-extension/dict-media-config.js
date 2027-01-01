// 词典媒体（外字、声调图、词典字体）直连用的地址与凭据：页面弹窗、嵌套弹窗、侧边栏三处同一份实现。
//
// 真实浏览器没有 image:// 处理端，词典图片要改写成 GET <base>/api/media/dictionary?…&token=…。向
// background 问当前连接（base + 作用域凭据），存进 window.__fushiDictMedia，供 vendor/dict-media.js
// 同步读取。各 realm（content script、嵌套 iframe、侧边栏页）各加载一次本文件，直接问 background，
// 凭据从不经网页能看到的 postMessage 通道。
//
// 三条规则：
//  - 没问到（Fushi 没开）保持没有；查词前经 __fushiEnsureDictMedia 再问。
//  - 换了连接立刻丢掉旧连接的凭据重取：用户在设置页改（host / port / token），或自动配置变了
//    （background 写 fushiConnectionEpoch）。
//  - 只认最后一次提问的回包：换连接前发出、之后才回来的那份属于旧连接，不得写回。
(function () {
  'use strict';
  let asked = 0;
  function request() {
    const serial = ++asked;
    try {
      chrome.runtime.sendMessage({ type: 'dictMediaConfig' }, function (response) {
        try { void chrome.runtime.lastError; } catch (_) { /* 扩展刚重载，上下文失效 */ }
        if (serial !== asked) return;
        if (!response || !response.ok || !response.base || !response.token) return;
        window.__fushiDictMedia = { base: response.base, token: response.token };
        if (typeof fushiRetryDictionaryFont === 'function') fushiRetryDictionaryFont();
      });
    } catch (_) { /* background 不可达：dict-media.js 回退 image:// */ }
  }
  window.__fushiEnsureDictMedia = function () {
    if (!window.__fushiDictMedia) request();
  };
  window.__fushiDictMedia = null;
  request();
  try {
    chrome.storage.onChanged.addListener(function (changes, area) {
      if (area !== 'local' || !changes) return;
      if (!(changes.host || changes.port || changes.token || changes.fushiConnectionEpoch)) return;
      window.__fushiDictMedia = null;
      request();
    });
  } catch (_) { /* 没有 chrome.storage：不监听 */ }
})();
