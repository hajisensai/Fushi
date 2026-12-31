import 'package:fushi/src/utils/fushi_touch_tracker_js.dart';
import 'package:material_ui/material_ui.dart';

// TODO-854 M1a-2：查词弹窗「下滑关闭」的注入 JS——单一真相，由桌面/移动两套查词
// 表面共用：
//   * 主 Dart 查词弹窗（DictionaryPopupWebView，桌面经 flutter_inappwebview_windows
//     的 WebView2 渲染）；
//   * Windows 全局查词覆盖窗（bare WebView2，global_lookup_render 注入）。
//
// 根因：旧实现只挂 touch 事件，桌面 WebView2 不触发 touch，故顶部下滑关闭在桌面失效。
// 这里并行挂 touch + pointer/mouse 两套识别：pointerType==='touch' 由 touch 路径处理，
// pointer 路径只接 mouse/pen，避免同一次拖动在两套事件家族同时派发的平台上双触发。
// 两条路径同阈值（顶部下滑 48px）、同 atTop 判定，最终都回调
// `flutter_inappwebview.callHandler('topPullReleased', <指针种类>)`（全局覆盖窗由原生
// shim 把该 callHandler 桥接到 chrome.webview.postMessage）。是否真正关闭由 Dart 侧
// 据用户「滑动关闭弹窗」偏好决定，本脚本只负责手势识别与上报。
//
// BUG-2770：上报时带上指针种类（'touch' / 'pen' / 'mouse'）。Dart 侧据此分流：触摸 /
// 触控笔看 enableTouchSwipeToClose（未设置时所有平台默认开），鼠标仍看
// enableSwipeToClose（Windows/Linux 默认关，BUG-299 框选防线）。判据见
// [popupTopPullDismissAllowed]。
//
// BUG-4925：与横滑脚本同一条选区判据——这一拉改动了选区（长按选字后往下拖、拖选区柄）
// 时不上报；拉之前就留着的旧选区不挡下拉关闭。
const String kPopupTopPullReleaseJs =
    '''
$kFushiTouchTrackerJs
(function(){
  if(window.__fushiTopPullInstalled) return;
  window.__fushiTopPullInstalled = true;
  var T = window.__fushiTouch, tid = null;
  var startY = null;
  var pulled = false;
  var startSel = '';
  function selText(){
    var sel = window.getSelection && window.getSelection();
    return sel && !sel.isCollapsed ? String(sel) : '';
  }
  function atTop(){
    var st = window.scrollY || document.documentElement.scrollTop || document.body.scrollTop || 0;
    return st <= 0;
  }
  function fire(kind){
    var endSel = selText();
    var selecting = endSel !== '' && endSel !== startSel;
    if(pulled && !selecting && window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      window.flutter_inappwebview.callHandler('topPullReleased', kind);
    }
    startY = null;
    pulled = false;
  }
  // Touch (mobile).
  // 单指按 identifier 认，不看 touches.length（滞留的幽灵触点，反馈 EETUnwU_ga）。
  window.addEventListener('touchstart', function(e){
    var t = T.begin(e);
    if(!t) return;
    if(T.multi(e, t.identifier)) { tid = null; startY = null; return; }
    tid = t.identifier;
    startY = t.clientY;
    pulled = false;
    startSel = selText();
  }, {passive: true});
  window.addEventListener('touchmove', function(e){
    T.track(e);
    var t = T.find(e.touches, tid);
    if(startY === null || !t) return;
    if(T.multi(e, tid)) { tid = null; startY = null; return; }
    if(atTop() && t.clientY - startY > 48) {
      pulled = true;
    }
  }, {passive: true});
  window.addEventListener('touchend', function(e){ T.end(e); fire('touch'); }, {passive: true});
  // Pointer / mouse (desktop WebView2 — in-app popup + global overlay). The
  // 'touch' pointerType is already covered by the touch path above; only act on
  // mouse/pen so a single drag never fires twice on platforms that dispatch
  // both event families.
  var pointerActive = false;
  window.addEventListener('pointerdown', function(e){
    if(e.pointerType === 'touch') return;
    if(e.button !== undefined && e.button !== 0) return;
    pointerActive = true;
    startY = e.clientY;
    pulled = false;
    startSel = selText();
  }, {passive: true});
  window.addEventListener('pointermove', function(e){
    if(!pointerActive || e.pointerType === 'touch' || startY === null) return;
    if(atTop() && e.clientY - startY > 48) {
      pulled = true;
    }
  }, {passive: true});
  window.addEventListener('pointerup', function(e){
    if(!pointerActive || e.pointerType === 'touch') return;
    pointerActive = false;
    fire(e.pointerType === 'pen' ? 'pen' : 'mouse');
  }, {passive: true});
  window.addEventListener('pointercancel', function(e){
    if(e.pointerType === 'touch') return;
    pointerActive = false;
    startY = null;
    pulled = false;
  }, {passive: true});
})();
''';

/// BUG-2770：覆盖窗 `topPullReleased` 是否真的关窗——按 JS 上报的指针种类分流。
///
/// [pointerKind] 是 [kPopupTopPullReleaseJs] 传来的第一个参数：'touch' / 'pen' 走触摸
/// 半边 [touchSwipeEnabled]（`enableTouchSwipeToClose`，未设置时所有平台默认开）；
/// 'mouse'、缺省或任何认不出的值一律按鼠标半边 [mouseSwipeEnabled]
/// （`enableSwipeToClose`，Windows/Linux 默认关）——认不出时宁可保守不关，BUG-299
/// 的鼠标框选防线不因旧脚本 / 脏参数被绕过。
bool popupTopPullDismissAllowed({
  required Object? pointerKind,
  required bool mouseSwipeEnabled,
  required bool touchSwipeEnabled,
}) {
  if (pointerKind == 'touch' || pointerKind == 'pen') {
    return touchSwipeEnabled || mouseSwipeEnabled;
  }
  return mouseSwipeEnabled;
}

/// BUG-2770：查词覆盖窗（桌面全局查词 / galgame 游戏内卡片）的**横滑关闭**识别 JS。
///
/// 应用内弹窗的正文横滑由 Flutter 侧 `_BodySwipeDismissDetector` 识别（WebView 在
/// Flutter 指针树里）；覆盖窗是 runner 直接托管的 WebView2，没有 Flutter 指针树，
/// 手机上那种「横着一划就关」只能在页面里认。只注入覆盖窗——应用内弹窗再注入
/// 就会和 Flutter 检测器对同一划各关一层。
///
/// 口径与 `_BodySwipeDismissDetector` 一致：只认单指触摸；位移过 8px 才判轴，
/// |dx| > 1.5|dy| 才算横滑，判成纵向就交还页面滚动、后续偏回横向也不反抢；第二根
/// 手指落下本轮作废。用 Touch Events 而不是 Pointer Events：Chromium 接管平移时会
/// 给指针发 pointercancel，而 touchend 照常到达。这一划改动了选区（长按选字、拖选区
/// 柄）时不上报；划之前就留着的旧选区不挡滑关。只上报 `sideSwipeReleased(种类, dx)`，是否关闭由 Dart 按偏好与灵敏度阈值
/// 判（[popupSideSwipeDismissAllowed]），脚本不持有策略。
const String kPopupTouchSideSwipeReleaseJs = '''
(function(){
  if(window.__fushiSideSwipeInstalled) return;
  window.__fushiSideSwipeInstalled = true;
  var startX = null, startY = null, axis = null, voided = false, startSel = '';
  function reset(){ startX = null; startY = null; axis = null; }
  function selText(){
    var sel = window.getSelection && window.getSelection();
    return sel && !sel.isCollapsed ? String(sel) : '';
  }
  window.addEventListener('touchstart', function(e){
    if(!e.touches || e.touches.length !== 1) { voided = true; reset(); return; }
    voided = false;
    startX = e.touches[0].clientX;
    startY = e.touches[0].clientY;
    axis = null;
    startSel = selText();
  }, {passive: true});
  window.addEventListener('touchmove', function(e){
    if(voided || startX === null || axis !== null) return;
    if(!e.touches || e.touches.length !== 1) { voided = true; reset(); return; }
    var dx = e.touches[0].clientX - startX;
    var dy = e.touches[0].clientY - startY;
    if(dx * dx + dy * dy < 64) return;
    axis = Math.abs(dx) > Math.abs(dy) * 1.5 ? 'x' : 'y';
  }, {passive: true});
  window.addEventListener('touchend', function(e){
    if(e.touches && e.touches.length > 0) return;
    var horizontal = !voided && axis === 'x' && startX !== null;
    var t = e.changedTouches && e.changedTouches[0];
    var dx = horizontal && t ? t.clientX - startX : 0;
    voided = false;
    reset();
    if(!horizontal) return;
    var endSel = selText();
    if(endSel !== '' && endSel !== startSel) return;
    if(window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      window.flutter_inappwebview.callHandler('sideSwipeReleased', 'touch', dx);
    }
  }, {passive: true});
  window.addEventListener('touchcancel', function(){ voided = false; reset(); }, {passive: true});
})();
''';

/// BUG-2770：覆盖窗 `sideSwipeReleased` 是否真的关窗。
///
/// 只有触摸 / 触控笔上报有效（脚本本就只认触摸；鼠标横拖是框选，BUG-299），开关看
/// 触摸半边 [touchSwipeEnabled]（显式开了鼠标半边也算开），位移 [dx]（CSS px）的绝对值
/// 必须超过 [threshold]——与应用内正文横滑同一个 `swipeDismissThreshold(灵敏度)`。
bool popupSideSwipeDismissAllowed({
  required Object? pointerKind,
  required Object? dx,
  required double threshold,
  required bool mouseSwipeEnabled,
  required bool touchSwipeEnabled,
}) {
  if (pointerKind != 'touch' && pointerKind != 'pen') return false;
  if (!touchSwipeEnabled && !mouseSwipeEnabled) return false;
  return dx is num && dx.isFinite && dx.abs() > threshold;
}

/// 应用内弹窗里鼠标 / 触控板从词头行起手的横拖关闭识别 JS。
///
/// 词头行画在网页里，指针归 WebView 的平台（macOS / Linux 等，`hostOwnsWebViewPointerInput`
/// 为 false）上 Flutter 收不到那一行的鼠标与触控板，只能在页面里认；指针先到 Flutter 的平台
/// 不注入，由 `_BodySwipeDismissDetector` 认，两条路互斥。触摸不在此列：触摸照常进 Flutter
/// 指针树，再认一次就会一划关两层。
///
/// 口径与 `_BodySwipeDismissDetector` 的鼠标半边一致：只认从当前词头行（`.entry-header.is-active`）
/// 起手，位移过 8px 才判轴，|dx| > 1.5|dy| 才算横划，判成纵向后不反悔；这一划改动了选区、或让
/// 词头自己横向滚动了就作废。鼠标用屏幕坐标，不随页面 CSS zoom 变；横向滚轮没有抬手事件，停下
/// 来（含惯性）才算一划结束，免得惯性尾巴落到下一层弹窗上再关一层。只上报
/// `sideSwipeReleased(种类, dx)`，开关与阈值由 [PopupLayoutBridge.onSideSwipeReleased] 的宿主判。
const String kPopupHeadSwipeReleaseJs = '''
(function(){
  if(window.__fushiHeadSwipeInstalled) return;
  window.__fushiHeadSwipeInstalled = true;
  var WHEEL_IDLE_MS = 120;
  var drag = null, wheel = null, wheelTimer = null;
  function selText(){
    var sel = window.getSelection && window.getSelection();
    return sel && !sel.isCollapsed ? String(sel) : '';
  }
  function within(target, selector){
    return !!(target && target.closest && target.closest(selector));
  }
  function begin(kind, e){
    return { kind: kind, dx: 0, dy: 0, axis: null, sel: selText(),
      voided: !within(e.target, '.entry-header.is-active') };
  }
  function moveTo(stroke, dx, dy){
    stroke.dx = dx;
    stroke.dy = dy;
    if(stroke.axis !== null || dx * dx + dy * dy < 64) return;
    stroke.axis = Math.abs(dx) > Math.abs(dy) * 1.5 ? 'x' : 'y';
  }
  function finish(stroke){
    if(stroke.voided || stroke.axis !== 'x') return;
    var sel = selText();
    if(sel !== '' && sel !== stroke.sel) return;
    if(window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      window.flutter_inappwebview.callHandler('sideSwipeReleased', stroke.kind, stroke.dx);
    }
  }
  var options = {capture: true, passive: true};
  window.addEventListener('pointerdown', function(e){
    if(e.pointerType !== 'mouse') return;
    drag = e.button === 0 ? begin('mouse', e) : null;
    if(drag) { drag.x = e.screenX; drag.y = e.screenY; }
  }, options);
  window.addEventListener('pointermove', function(e){
    if(!drag || e.pointerType !== 'mouse') return;
    if(!(e.buttons & 1)) { drag = null; return; }
    moveTo(drag, e.screenX - drag.x, e.screenY - drag.y);
  }, options);
  window.addEventListener('pointerup', function(e){
    if(!drag || e.pointerType !== 'mouse') return;
    var stroke = drag;
    drag = null;
    moveTo(stroke, e.screenX - stroke.x, e.screenY - stroke.y);
    finish(stroke);
  }, options);
  window.addEventListener('pointercancel', function(){ drag = null; }, options);
  window.addEventListener('wheel', function(e){
    if(e.ctrlKey || e.shiftKey || e.deltaMode !== 0) return;
    if(!wheel) wheel = begin('trackpad', e);
    moveTo(wheel, wheel.dx - e.deltaX, wheel.dy - e.deltaY);
    clearTimeout(wheelTimer);
    wheelTimer = setTimeout(function(){
      var stroke = wheel;
      wheel = null;
      finish(stroke);
    }, WHEEL_IDLE_MS);
  }, options);
  document.addEventListener('scroll', function(e){
    if(!within(e.target, '.entry-header')) return;
    if(drag) drag.voided = true;
    if(wheel) wheel.voided = true;
  }, options);
})();
''';

/// BUG-4925：应用内查词弹窗的「选区变了」上报脚本。
///
/// 应用内弹窗的正文横滑由 Flutter 侧 `_BodySwipeDismissDetector` 只看指针轨迹识别，
/// 它看不到 WebView 里的选区：用户长按选字后拖选区柄调整范围，那一划横向位移过阈值，
/// 抬手就被当成滑动关闭。覆盖窗的 [kPopupTouchSideSwipeReleaseJs] 早有「这一划改动了
/// 选区就不上报」的防线，这里把同一条判据交给 Dart：文档选区每变成一段**新的非空**
/// 选区就 `callHandler('popupSelectionChanged')`，WebView 宿主据此冒泡
/// [PopupSelectionChangedNotification]，检测器把当前这一划作废。选区折叠（点空白清掉
/// 选区）不上报——划之前就留着的旧选区不挡滑关，与覆盖窗口径一致。
///
/// 只监听 `selectionchange`，不挂 touch 事件：Android WebView 拖选区柄由 Chromium 原生
/// 处理，页面里不一定收到 touchmove，但选区变化一定派发 selectionchange。
///
/// 同一条作废通道也报「页面自己把这一划用来横向滚动了」（长词头、宽表格）：词头行归网页
/// 之后，横滚词头与滑动关闭起手在同一处，滚动真的动了就不该再关弹窗。滚到头后再划不再派发
/// scroll，照常滑关。
const String kPopupSelectionChangeReportJs = '''
(function(){
  if(window.__fushiSelectionReportInstalled) return;
  window.__fushiSelectionReportInstalled = true;
  var last = '';
  document.addEventListener('selectionchange', function(){
    var sel = window.getSelection && window.getSelection();
    var text = sel && !sel.isCollapsed ? String(sel) : '';
    if(text === last) return;
    last = text;
    if(text === '') return;
    if(window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      window.flutter_inappwebview.callHandler('popupSelectionChanged');
    }
  });
  var scrolled = new WeakMap();
  var reportedAt = -1000;
  document.addEventListener('scroll', function(e){
    var box = e && e.target;
    if(!box || box === document || typeof box.scrollLeft !== 'number') return;
    var before = scrolled.has(box) ? scrolled.get(box) : 0;
    if(box.scrollLeft === before) return;
    scrolled.set(box, box.scrollLeft);
    if(e.timeStamp - reportedAt < 100) return;
    reportedAt = e.timeStamp;
    if(window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      window.flutter_inappwebview.callHandler('popupSelectionChanged');
    }
  }, true);
})();
''';

/// BUG-4925：查词弹窗 WebView 的选区变成一段新的非空选区、或页面自己横向滚动时向上冒泡的
/// 通知。
///
/// 由 `DictionaryPopupWebView` 收到 [kPopupSelectionChangeReportJs] 的
/// `popupSelectionChanged` 后在自身 context 上派发；祖先 `_BodySwipeDismissDetector`
/// 据此把正在进行的这一划作废（不滑关），与覆盖窗横滑脚本同一条选区判据。
class PopupSelectionChangedNotification extends Notification {
  /// 创建一条选区变化通知。
  const PopupSelectionChangedNotification();
}
