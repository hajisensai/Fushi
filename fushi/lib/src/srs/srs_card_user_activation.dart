/// 卡面页面的「这一下是不是用户亲手做的」判据（BUG-5626）：卡面里跑的是导入牌组的第三方
/// 模板脚本，凡是页面事件会变成宿主动作的地方（打开外链、跳来源、查词、放大图片……），都只认
/// 真实的用户操作，模板脚本自己合成的 `a.click()` / `dispatchEvent(new MouseEvent(...))`
/// 不算。
///
/// 判据 `window.__fushiSrsUserActivated(e)` 为真当且仅当：
/// - `e.isTrusted`：事件本身就是浏览器因真实输入派发的；或
/// - 此刻正处在一次可信的点按 / 按键派发之中（window 捕获阶段看到可信事件即置位，
///   `setTimeout(0)` 在这次派发全部结束后复位）——同一次点按里模板脚本转手的合成点击
///   （点按钮 → 脚本 `link.click()`）照常放行；或
/// - 浏览器给了瞬时用户激活（`navigator.userActivation.isActive`，HTML 规范的「transient
///   activation」，Chromium 约 5 秒）：模板在用户点按后的异步回调里再开链接，与浏览器
///   弹窗拦截的口径一致。
///
/// 抗篡改：装在外壳 `<head>`（[srsCardShellHtml]，先于任何卡片内容），`navigator.userActivation`
/// 的原生 getter 在装的那一刻取下并绑死（`Function.prototype.call.bind`），判据函数以
/// 不可写、不可重配置的属性挂到 `window` 上——模板脚本之后改 `navigator.userActivation`、
/// `UserActivation.prototype.isActive` 或覆盖 `window.__fushiSrsUserActivated` 都改不动它。
///
/// 同一份判据还拆成两半给卡面别的闸门用（卡面里「是不是用户操作」只有这一处定义）：
/// - `window.__fushiSrsInGesture()`：此刻正处在一次可信点按 / 按键的派发之中。自动播放闸门
///   （srs_card_autoplay.dart 的 `kSrsCardAutoplayGateScript`）只认这一半——瞬时激活有约 5 秒，
///   翻面按键之后模板 `oncanplay` 里的 `play()` 也在窗口内，认它等于没关自动播放；
/// - `window.__fushiSrsTransientActivation()`：绑死的瞬时用户激活（原生播放控件的点按页面看不到，
///   自动播放闸门靠它认「用户点了控件」）。
/// 两个都以不可写、不可重配置的属性挂上，篡改面与 `__fushiSrsUserActivated` 相同。
///
/// 局限（写明，不假装）：卡片脚本与这些判据同在一个 JS 世界里，宿主 JS 桥
/// （`window.flutter_inappwebview.callHandler`）对页面里的任何脚本都开放，执意绕过的脚本可以
/// 不经事件、直接调桥。这里收口的是「合成事件被当成用户操作」这条路；直接调桥的那一半要
/// 宿主侧能拿到页面伪造不了的信号才能堵（见 BUG-5626 的残留项）。
library;

/// 外壳里的用户激活判据（定义 `window.__fushiSrsUserActivated`）。幂等。
const String kSrsCardUserActivationScript = r'''
(function(){
  if (window.__fushiSrsUserActivated) return;
  var later = window.setTimeout;
  var cancel = window.clearTimeout;
  var inGesture = false;
  var timer = null;
  var kinds = ['pointerdown', 'pointerup', 'mousedown', 'mouseup', 'click',
    'dblclick', 'auxclick', 'touchstart', 'touchend', 'keydown', 'keyup'];
  function onGesture(e){
    if (!e || e.isTrusted !== true) return;
    inGesture = true;
    if (timer !== null) cancel(timer);
    timer = later(function(){ inGesture = false; timer = null; }, 0);
  }
  for (var i = 0; i < kinds.length; i++) {
    window.addEventListener(kinds[i], onGesture, true);
  }
  var isActive = null;
  try {
    var nav = window.Navigator && Object.getOwnPropertyDescriptor(
      window.Navigator.prototype, 'userActivation');
    var ua = nav && nav.get ? nav.get.call(window.navigator) : null;
    var proto = ua ? Object.getPrototypeOf(ua) : null;
    var active = proto && Object.getOwnPropertyDescriptor(proto, 'isActive');
    if (active && typeof active.get === 'function') {
      isActive = Function.prototype.call.bind(active.get, ua);
    }
  } catch (err) { isActive = null; }
  function gesture(){ return inGesture; }
  function transient(){
    if (!isActive) return false;
    try { return isActive() === true; } catch (err) { return false; }
  }
  function activated(e){
    if (e && e.isTrusted === true) return true;
    return inGesture || transient();
  }
  function pin(name, fn){
    Object.defineProperty(window, name, {
      value: fn, writable: false, configurable: false, enumerable: false
    });
  }
  pin('__fushiSrsInGesture', gesture);
  pin('__fushiSrsTransientActivation', transient);
  pin('__fushiSrsUserActivated', activated);
})();
''';

/// 页内脚本片段：`userActivated(e)`——外壳判据在就用它，不在（外壳之外的宿主）退回只认
/// `e.isTrusted`。拼进各个转发页面事件的卡面脚本里。
const String kSrsUserActivatedJs = r'''
  function userActivated(e){
    var f = window.__fushiSrsUserActivated;
    if (typeof f === 'function') return f(e) === true;
    return !!e && e.isTrusted === true;
  }
''';
