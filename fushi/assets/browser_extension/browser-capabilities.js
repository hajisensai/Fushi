// 当前浏览器给不给某项扩展能力：只看 API 在不在，不按浏览器名字 / UA 猜。
//
// 起因（反馈 Y--0lfv6YP）：Edge 安卓版（Canary 可从 .crx 安装扩展）没有 sidePanel、tabCapture、
// windows、commands、contextMenus，其余本扩展用到的 API 都有（微软官方对照表：
// learn.microsoft.com/microsoft-edge/extensions/developer-guide/api-support 的 Platforms 列）。
// 缺的能力要么有替代面（侧边栏 → 页内字幕抽屉 mobile-drawer.js），要么在入口处直说做不了
// （Netflix 录制）；不许点了没反应。
//
// 只能在扩展页面 / service worker 里判断：内容脚本里 chrome 命名空间本来就不全。
(function (root, factory) {
  var api = factory();
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  if (root) root.FUSHI_CAPABILITIES = api;
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  /** @returns {{sidePanel: boolean, tabCapture: boolean}} */
  function detect(api) {
    var c = api || {};
    return {
      sidePanel: !!(c.sidePanel && typeof c.sidePanel.open === 'function'),
      // Netflix 制卡要录标签页；没有就只剩服务端直接裁流的站点。
      tabCapture: !!(c.tabCapture && typeof c.tabCapture.getMediaStreamId === 'function'),
    };
  }

  /** Firefox 侧边栏（sidebarAction / browser.sidebarAction）：有则返回该对象，否则 null。 */
  function sidebarAction(api) {
    var c = api || {};
    if (c.sidebarAction && typeof c.sidebarAction.open === 'function') return c.sidebarAction;
    if (typeof browser !== 'undefined' && browser && browser.sidebarAction && typeof browser.sidebarAction.open === 'function') {
      return browser.sidebarAction;
    }
    return null;
  }

  /** 是否有 offscreen 文档 API（Firefox / Safari 没有，单词发音回落页面 <audio>）。 */
  function hasOffscreen(api) {
    var c = api || {};
    return !!(c.offscreen && typeof c.offscreen.createDocument === 'function');
  }

  /** 是否安卓（chrome.runtime.getPlatformInfo，不看 UA：桌面版网站模式会改 UA）。 */
  function isAndroid(api) {
    return new Promise(function (resolve) {
      try {
        api.runtime.getPlatformInfo(function (info) {
          try { void api.runtime.lastError; } catch (_) {}
          resolve(!!info && info.os === 'android');
        });
      } catch (_) { resolve(false); }
    });
  }

  return { detect: detect, sidebarAction: sidebarAction, hasOffscreen: hasOffscreen, isAndroid: isAndroid };
});
