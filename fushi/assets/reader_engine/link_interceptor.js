/* global C, K */
// 正文的链接点击拦截（BUG-117 起所有平台都靠它跳书内链接：Windows fork 的
// shouldOverrideUrlLoading 不为点击触发，放任原生导航会绕过分页 → 章号过期 → 页面坏掉）。
// 捕获阶段拦下每个 <a href> 点击的默认导航（javascript: 除外），a.href 是浏览器解析好的
// 绝对地址；选词 / 点按手势本来就跳过 <a>（selectText 直接返回），两者不冲突。
//
// BUG-5635：EPUB 正文是不可信内容，书内脚本 a.click() / dispatchEvent 合成的点击也会走到
// 这里。只有 trusted 点击才转发；转发经 fushiBridge.emit，onInternalLink 是网关事件
// （ReaderJsEvent.specs 登记 WebViewBridgeGate.activation）：文档起始的能力闭包核过一次
// 用户激活才用秘密名字交宿主，每次激活只放行一次。宿主收到即视为带用户激活的请求
// （webview_escape_policy.dart），书内跳转与拉起外部应用都由它判。
document.addEventListener('click', function(e) {
  var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
  if (!a) return;
  var href = a.getAttribute('href');
  if (!href || href.charAt(0) === ' ') return;
  var lower = href.toLowerCase();
  if (lower.indexOf('javascript:') === 0) return;
  e.preventDefault();
  if (e.isTrusted !== true) return;
  window.fushiBridge.emit('onInternalLink', a.href);
}, true);
