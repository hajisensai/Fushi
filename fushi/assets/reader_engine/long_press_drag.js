/* global C, K */
// TODO-1317: 移动端「长按拖选」手势 IIFE（注入进阅读器 setup script）。触屏在正文
// 长按 [delayMs] 毫秒即建立单字选区，继续拖动经
// `window.fushiSelection.updateRangeSelection`
// 扩展 app 自绘选区（CSS Custom Highlight `fushi-selection`，绝不建立原生选区，
// 保住 TODO-1279 触屏无双选区），松手经 `endRangeSelection` 弹选区菜单（复制 / 查词，
// 走 `onSelectionMenu`）—— 选区间(可复制)与查词/制卡共存，不再被强制查词；原地未拖动
// 也保留长按时建立的单字选区，对齐 Hoshi/Android 原生长按选择。移动 > [slop]px
// 未及 [delayMs] 判为滑动/滚动，放弃拖选（长按 vs swipe 消歧）。置全局标志
// `window.__fushiTextSelectDragActive`，翻页（`_gestureEnd`）与边界跨章（`_bEnd`）
// 见到即让路，绝不与拖选争同一次触摸（消除拖选后误翻页 / 双查词）。
//
// 单独一个 IIFE、只挂 document 上的 touch 监听，与图片长按（`onImageLongPress`，
// 550ms，仅命中图片才 arm）按命中元素天然互斥；多指触摸（缩放）直接不 arm。
//
// BUG-2919（长按抢走翻页滑动）：长按与滑动翻页是两个并行识别器，同一次触摸
// 两者都可能接受——长按判据是「[delayMs] 内位移不超过 [slop]」，翻页判据是
// 「松手时位移 ≥ 24px」（**不限时**，慢滑也翻页）。重叠区 = 手指在 [delayMs]
// 内走不出 [slop]：先按住停顿一下再滑、或滑得慢于 slop/delay，计时器先 fire，
// 置 `__fushiTextSelectDragActive` 后翻页让路，于是「翻页变成选中」。BUG-2563
// 把参数从 400/10 放宽到 280/16，重叠速度从 25px/s 抬到 57px/s、停顿窗口缩到
// 280ms（比 Android 平台长按时限 `ViewConfiguration` 400ms 还短），用户翻页
// 时的自然停顿就落进去了。所以：
// * [delayMs] 取 Android 平台长按时限 400ms——用户对「长按」的肌肉记忆就是它。
// * [slop] 取单击判据同一个真值 [ReaderSettings.tapSlopPx]：「没动」只有一个
//   定义，长按不该比单击更宽容地吞掉位移。
// BUG-2563「长按不灵敏」的真根因是命中判定（已另行修复，不受此处影响）。
(function() {
  var LPS_DELAY = K.longPressDelayMs;
  var LPS_SLOP_SQ = K.tapSlopPx * K.tapSlopPx;
  var lpsTimer = null;
  var lpsActive = false;
  var lpsStartX = 0, lpsStartY = 0;
  window.__fushiTextSelectDragActive = false;
  function lpsClearTimer() { if (lpsTimer) { clearTimeout(lpsTimer); lpsTimer = null; } }
  function lpsReset() {
    lpsClearTimer();
    lpsActive = false;
    window.__fushiTextSelectDragActive = false;
  }
  // Arm over any visible glyph, never over links / form controls / caret ring /
  // block images (those own their own gestures). Uses the *selection* hit test,
  // not the lookup one: a long press onto a comma, a full stop or an indent is a
  // perfectly ordinary place to start selecting text, and gating the arm on the
  // lookup test (which rejects scan boundaries) is what made the long press feel
  // dead on exactly those spots. Blank margins still never arm -- the geometry
  // and visibility checks live in the shared lower layer.
  function lpsAllowed(target, x, y) {
    var el = target || document.elementFromPoint(x, y);
    if (el && el.closest &&
        el.closest('a[href], img, .block-img-wrapper, input, textarea, select, button, [contenteditable="true"], [data-fushi-clk], #fushi-caret-ring, [data-fushi-sel-handle]')) {
      return false;
    }
    return !!(window.fushiSelection && window.fushiSelection.getSelectableCharacterAtPoint &&
      window.fushiSelection.getSelectableCharacterAtPoint(x, y));
  }
  document.addEventListener('touchstart', function(e) {
    lpsReset();
    // Only single-finger presses select; a second finger is pinch/zoom.
    if (!e.touches || e.touches.length !== 1) return;
    var t = e.touches[0];
    if (!lpsAllowed(e.target, t.clientX, t.clientY)) return;
    lpsStartX = t.clientX;
    lpsStartY = t.clientY;
    lpsTimer = setTimeout(function() {
      lpsTimer = null;
      if (window.fushiSelection && window.fushiSelection.beginRangeSelection &&
          window.fushiSelection.beginRangeSelection(lpsStartX, lpsStartY)) {
        lpsActive = true;
        // Set BEFORE touchend so tap/swipe (_gestureEnd) and boundary cross-chapter
        // (_bEnd) both bail: the drag-select owns this touch exclusively.
        window.__fushiTextSelectDragActive = true;
      }
    }, LPS_DELAY);
  }, {passive: true});
  document.addEventListener('touchmove', function(e) {
    if (!e.touches || !e.touches.length) return;
    var t = e.touches[0];
    if (lpsActive) {
      // Own the gesture: block native scroll and extend the app-drawn selection.
      if (e.cancelable) e.preventDefault();
      if (window.fushiSelection && window.fushiSelection.updateRangeSelection) {
        window.fushiSelection.updateRangeSelection(t.clientX, t.clientY);
      }
      return;
    }
    if (lpsTimer) {
      var dx = t.clientX - lpsStartX;
      var dy = t.clientY - lpsStartY;
      // Moved past slop before the long-press fired: it is a scroll/swipe, not a
      // select; drop the arm and let the native scroll & swipe paths own it.
      if ((dx * dx + dy * dy) > LPS_SLOP_SQ) lpsClearTimer();
    }
  }, {passive: false});
  document.addEventListener('touchend', function(e) {
    if (!lpsActive) { lpsClearTimer(); return; }
    if (e.cancelable && e.preventDefault) e.preventDefault();
    var t = (e.changedTouches && e.changedTouches[0]) || null;
    var x = t ? t.clientX : lpsStartX;
    var y = t ? t.clientY : lpsStartY;
    if (window.fushiSelection && window.fushiSelection.endRangeSelection) {
      window.fushiSelection.endRangeSelection(x, y);
    }
    // Keep __fushiTextSelectDragActive true until the next touchstart resets it:
    // a trailing compatibility pointerup (order vs touchend varies by WebView)
    // must still see the flag so _gestureEnd bails -> no double lookup.
    lpsClearTimer();
    lpsActive = false;
  }, {passive: false});
  document.addEventListener('touchcancel', function() {
    lpsReset();
    if (window.fushiSelection) window.fushiSelection.dragAnchor = null;
  }, {passive: true});
})();
