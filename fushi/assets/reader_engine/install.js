window.__fushiEngine = {
install: function(C) {
  var K = window.__fushiEngineK;
  var M = window.__fushiEngineModules;
  var H = window.__fushiEngineHost;
  // BUG-1017: guarantee the `#fushi-cloak` FOUC guard is always removed, even if
  // any synchronous statement in this setup IIFE throws before the tail reaches
  // its removal (below). Without this a single unhandled sync error anywhere in
  // setup (init / caret / furigana) left `body{visibility:hidden}` stranded =
  // permanent blank book. The microtask runs after this task unwinds whether it
  // completed or threw; the tail removal stays as the fast synchronous path, and
  // this reveal is idempotent (a second remove() on an absent node is a no-op).
  Promise.resolve().then(function() {
    try { var c = document.getElementById('fushi-cloak'); if (c) c.remove(); } catch (_ignored) {}
  });
  window.scanNonJapaneseText = C.scanNonJapaneseText;
  // BUG-1812: WKWebView may report innerWidth/innerHeight as 0 even though
  // Dart has the real logical viewport. Raw vh/vw margins then collapse to
  // zero. Materialize all four percentages into px from the same Dart-sized
  // viewport used by pagination, and expose one resize hook to every shell.
  window.__fushiApplyReaderMargins = function(width, height) {
    var w = Math.max(0, Number(width) || 0);
    var h = Math.max(0, Number(height) || 0);
    // BUG-2471: remember the viewport the margins were sized from so a live
    // margin change (updateLive) can re-materialize without a resize.
    window.__fushiReaderMarginsLast = { w: w, h: h };
    var root = document.documentElement;
    function pct(value) {
      var n = Number(value);
      return Number.isFinite(n) ? Math.max(0, Math.min(50, n)) : 0;
    }
    root.style.setProperty('--reader-margin-top', (h * pct(C.marginTop) / 100) + 'px');
    root.style.setProperty('--reader-margin-bottom', (h * pct(C.marginBottom) / 100) + 'px');
    root.style.setProperty('--reader-margin-left', (w * pct(C.marginLeft) / 100) + 'px');
    root.style.setProperty('--reader-margin-right', (w * pct(C.marginRight) / 100) + 'px');
  };
  window.__fushiApplyReaderMargins(C.dartPageWidth, C.dartPageHeight);
  M.selection(C, K);
  M.study_unit(C, K);
  M.sentence_audio_ownership(C, K);
  M.sentence_audio_relocation(C, K);
  M.core(C, K);
  M.part_ruby_gap(C, K);
  window.__fushiEngineModeModules.forEach(function(run) { run(C, K); });
  window.__fushiInstallShell(C);
  // BUG-2779: WebKit ruby annotations snap to the base by measured font metrics.
  M.ruby_metrics(C, K);
  M.caret(C, K);
  // TODO-975：insetBottom 与 chromeBottomInset 同源 _readerBottomReserve
  // （悬浮 0 / 挤压含底栏），由 Dart 侧算好放进 C。
  window.fushiCaret.init({
    color: C.caretColor,
    insetTop: C.caretInsetTop,
    insetBottom: C.caretInsetBottom,
    scopeSelector: null
  });
  // BUG-239: 连续模式不让 _gestureEnd 回传 onSwipe（交给原生滚动 + 边界 IIFE），
  // 消除横向滑动 90% 跳页与原生滚动的轴向冲突；分页模式照旧水平滑动翻页。
  var fushiContinuousMode = C.viewMode === 'continuous';
  // TODO-909: VN-mode blank-tap advance flag (see Dart above).
  var fushiVnMode = C.viewMode === 'vn';
  var fushiVnClickAdvance = C.vnClickAdvance;
  window.__hoverAutoLookup = C.hoverAutoLookup;
  window.__fushiHoverKey = C.hoverKey || 'shiftKey';
  // BUG-2508：宿主（Flutter）侧接管悬停查词的平台上，本文档的 mousemove 腿整条关掉
  // （一平台一条腿，见 reader_host_hover_lookup.dart）。与 __hoverAutoLookup 同为
  // Dart 单写的只读镜像，live 变更经 _applyHoverAutoLookupLive 改同一全局。
  window.__fushiHostHoverLookup = C.hostHoverLookup;
  var startX = 0, startY = 0, startTime = 0, hasStart = false;
  var gestureExceededTapSlop = false;
  var imageLongPressTimer = null;
  var imageLongPressConsumed = false;
  var imageLongPressStartX = 0, imageLongPressStartY = 0;
  var _fushiReaderMouseDragActive = false;
  var _fushiReaderMouseDragClaimed = false;
  var _fushiReaderMouseNativeTextStart = false;
  var _fushiReaderMouseDragLastX = 0, _fushiReaderMouseDragLastY = 0;
  var _fushiReaderMouseDragPointerId = null;
  var _fushiReaderMouseDragPageDirection = null;
  var _fushiReaderMouseDragSwipeSent = false;
  var _fushiReaderMouseDragIgnoreTouchEnd = false;
  // 翻页动画「拖动跟手」（核心在分页 shell 的 fushiReader.followDrag*，见
  // reader_page_turn_script.dart）。只在分页模式、效果为平移 / 覆盖且开关打开时生效；
  // 触摸横向位移超过 6px 且以横向为主才进入。进入后本次手势不再判 tap / 普通滑动，
  // 松手由 followDragEnd 决定提交（回传 onSwipe，与普通滑动走同一条 Dart 路径）或回弹。
  var _fushiFollowActive = false;
  var _fushiFollowSamples = [];
  // 卷页（C.pageTurnAnimation === 'curl'）的跟手：纸面画在 Flutter 覆盖层
  // （page_curl.dart），这里只把手指位置（视口比例）转发给 Dart 的 onPageCurlDrag，
  // 正文由 Dart 经 fushiReader.curlPreview 瞬时预览到相邻页。移动按 rAF 合并。
  var _fushiFollowCurl = false;
  var _fushiCurlMoveRaf = 0;
  var _fushiCurlLastX = 0, _fushiCurlLastY = 0;
  function _fushiCurlFollowEnabled() {
    var r = window.fushiReader;
    if (fushiContinuousMode || fushiVnMode || !r) return false;
    if (C.pageTurnAnimation !== 'curl' || C.pageTurnFollowDrag !== true) return false;
    if (typeof r.isEinkMode === 'function' && r.isEinkMode()) return false;
    return true;
  }
  function _fushiCurlSend(phase, x, y, velocity) {
    if (!window.flutter_inappwebview || !window.flutter_inappwebview.callHandler) return;
    var w = window.innerWidth || 1, h = window.innerHeight || 1;
    window.flutter_inappwebview.callHandler('onPageCurlDrag', phase,
      x / w, y / h, (velocity || 0) / w, startX / w, startY / h);
  }
  function _fushiCurlMove(x, y) {
    _fushiCurlLastX = x;
    _fushiCurlLastY = y;
    if (_fushiCurlMoveRaf) return;
    _fushiCurlMoveRaf = requestAnimationFrame(function() {
      _fushiCurlMoveRaf = 0;
      if (_fushiFollowActive && _fushiFollowCurl) {
        _fushiCurlSend('move', _fushiCurlLastX, _fushiCurlLastY, 0);
      }
    });
  }
  function _fushiFollowReader() {
    var r = window.fushiReader;
    if (fushiContinuousMode || fushiVnMode || !r) return null;
    if (typeof r.followDragEnabled !== 'function' || !r.followDragEnabled()) return null;
    return r;
  }
  function _fushiFollowSample(x) {
    var now = Date.now();
    _fushiFollowSamples.push({x: x, t: now});
    while (_fushiFollowSamples.length > 2 && now - _fushiFollowSamples[0].t > 100) {
      _fushiFollowSamples.shift();
    }
  }
  // 末段（约 100ms）横向速度，px/ms，带符号。
  function _fushiFollowVelocity(x) {
    var first = _fushiFollowSamples.length ? _fushiFollowSamples[0] : null;
    var elapsed = first ? Date.now() - first.t : 0;
    if (!first || elapsed <= 0) return 0;
    return (x - first.x) / elapsed;
  }
  function _fushiFollowCancel() {
    _fushiFollowActive = false;
    _fushiFollowSamples = [];
    if (_fushiFollowCurl) {
      _fushiFollowCurl = false;
      _fushiCurlSend('cancel', 0, 0, 0);
      return;
    }
    var r = window.fushiReader;
    if (r && typeof r.followDragCancel === 'function') r.followDragCancel();
  }
  function _fushiFollowMove(x, y) {
    if (!hasStart || window.__fushiTextSelectDragActive || imageLongPressConsumed) {
      if (_fushiFollowActive) _fushiFollowCancel();
      return;
    }
    var dx = x - startX;
    var dy = y - startY;
    if (!_fushiFollowActive) {
      if (Math.abs(dx) <= 6 || Math.abs(dx) <= Math.abs(dy)) return;
      _fushiFollowSamples = [];
      if (_fushiCurlFollowEnabled()) {
        _fushiFollowCurl = true;
        _fushiFollowActive = true;
        clearImageLongPressTimer();
        _fushiCurlSend('start', x, y, 0);
      } else {
        var r = _fushiFollowReader();
        if (!r) return;
        if (!r.followDragUpdate(dx)) return;
        _fushiFollowCurl = false;
        _fushiFollowActive = true;
        clearImageLongPressTimer();
      }
    } else if (_fushiFollowCurl) {
      _fushiCurlMove(x, y);
    } else {
      window.fushiReader.followDragUpdate(dx);
    }
    _fushiFollowSample(x);
  }
  function _gestureStart(x, y) {
    hasStart = true;
    startX = x;
    startY = y;
    startTime = Date.now();
    gestureExceededTapSlop = false;
    // TODO-1317: a fresh gesture (touch-start or mouse pointerdown) never
    // inherits a prior drag-select's flag; the drag-select timer re-arms it.
    window.__fushiTextSelectDragActive = false;
  }
  function _gestureTrackMovement(x, y) {
    if (!hasStart || gestureExceededTapSlop) return;
    var tapDx = x - startX;
    var tapDy = y - startY;
    if ((tapDx * tapDx + tapDy * tapDy) > (K.tapSlopPx * K.tapSlopPx)) {
      gestureExceededTapSlop = true;
    }
  }
  // TODO-909: a VN tap is "blank" when the user tapped margin/gap rather than
  // a word (blank -> paginate forward; word -> onTap lookup).
  // BUG-748: caretPositionFromPoint/caretRangeFromPoint CLAMP to the nearest
  // character even when the tap is in the margin. VN centers one short block in a
  // shrink-to-fit .fushi-vn-content, so the whole viewport outside that small box
  // is margin — yet every tap clamps to a text node, so "text node found" alone
  // judged EVERY tap (incl. margins) as a word -> blank-tap advance never fired
  // (a 289-point scan found 0 blank points in centred vertical layout). Fix:
  // after resolving the clamped caret, verify the point actually falls inside the
  // resolved character's client rect; a clamped-but-outside hit is real blank.
  function _fushiVnTapIsBlank(x, y) {
    try {
      var range = _fushiReaderCaretRangeAtPoint(x, y);
      if (!range || !range.startContainer) return true;
      var node = range.startContainer;
      if (node.nodeType !== Node.TEXT_NODE) return true;
      var text = String(node.textContent || '');
      if (!text.trim()) return true;
      // Hit-test the resolved glyph box. caretPositionFromPoint clamps offset to
      // the nearest boundary, so probe the character on each side of the offset
      // and treat the tap as a word only if it lands inside one of their rects.
      var tol = 2;
      var offsets = [range.startOffset, range.startOffset - 1];
      for (var oi = 0; oi < offsets.length; oi++) {
        var start = offsets[oi];
        if (start < 0 || start >= text.length) continue;
        var charRange = document.createRange();
        charRange.setStart(node, start);
        charRange.setEnd(node, start + 1);
        var rects = charRange.getClientRects();
        for (var i = 0; i < rects.length; i++) {
          var r = rects[i];
          if (x >= r.left - tol && x <= r.right + tol &&
              y >= r.top - tol && y <= r.bottom + tol) {
            return false;
          }
        }
      }
      return true;
    } catch (err) {
      return true;
    }
  }
  function _fushiReaderCaretRangeAtPoint(x, y) {
    try {
      var range = null;
      if (document.caretPositionFromPoint) {
        var pos = document.caretPositionFromPoint(x, y);
        if (pos) {
          range = document.createRange();
          range.setStart(pos.offsetNode, pos.offset);
          range.collapse(true);
        }
      } else if (document.caretRangeFromPoint) {
        range = document.caretRangeFromPoint(x, y);
      }
      if (!range || !range.startContainer) return null;
      return range.startContainer.nodeType === Node.TEXT_NODE ? range : null;
    } catch (err) {
      return null;
    }
  }
  function _fushiReaderClearMouseSelection() {
    try {
      var selected = window.getSelection && window.getSelection();
      if (selected && !selected.isCollapsed) selected.removeAllRanges();
    } catch (err) {}
  }
  function _fushiReaderPointerPrimaryButton(e) {
    return e && (e.pointerType === 'touch' || e.button === 0);
  }
  function _fushiReaderPointerStillDown(e) {
    return e && (e.pointerType === 'touch' || (e.buttons & 1) === 1);
  }
  // TODO-553: 触摸只在「连续模式」走 pointer 拖动状态机（8f095de78 的触摸拖滚）；
  // 分页模式下触摸交还给 touchstart/touchend → _gestureEnd → onSwipe 的滑动翻页路径
  // （890378f19 前的行为）。鼠标左键在两种模式都走 pointer 机（拖选/划词/拖动翻页）。
  function _fushiReaderPointerEngages(e) {
    if (!_fushiReaderPointerPrimaryButton(e)) return false;
    if (e.pointerType === 'touch') return fushiContinuousMode;
    return true;
  }
  function _fushiReaderPointerNoSelect(enabled) {
    try {
      var id = 'fushi-reader-pointer-drag-style';
      var style = document.getElementById(id);
      if (!style) {
        style = document.createElement('style');
        style.id = id;
        style.textContent = '.fushi-reader-pointer-dragging, .fushi-reader-pointer-dragging *{-webkit-user-select:none!important;user-select:none!important;}';
        document.head.appendChild(style);
      }
      document.documentElement.classList.toggle('fushi-reader-pointer-dragging', !!enabled);
    } catch (err) {}
  }
  function _fushiReaderMouseDragStartAllowed(e) {
    if (!_fushiReaderPointerPrimaryButton(e)) return false;
    var target = e.target || document.elementFromPoint(e.clientX, e.clientY);
    if (target && target.closest) {
      if (target.closest('a[href], ruby, rt, rp')) return false;
      if (target.closest('input, textarea, select, button, [contenteditable="true"], [data-fushi-clk], #fushi-caret-ring')) return false;
    }
    var selected = window.getSelection && window.getSelection();
    if (selected && !selected.isCollapsed) return false;
    // 砍掉 PC 鼠标左键拖动平移（连续模式）：鼠标左键回归原生选字/划词查词，连续模式
    // 桌面滚动改用滚轮。原来 return true 会让鼠标左键走 JS scrollBy 模拟平移——这是
    // 卡顿（每次 move 触发全文 progress 重算）+「鼠标拖动没到章首就跨章」的来源。
    // 分页模式仍走下方逻辑（鼠标拖动转翻页 BUG-368 不受影响）。
    if (fushiContinuousMode) return false;
    if (window.fushiSelection &&
        window.fushiSelection.getCharacterAtPoint &&
        window.fushiSelection.getCharacterAtPoint(e.clientX, e.clientY)) {
      return false;
    }
    return !_fushiReaderCaretRangeAtPoint(e.clientX, e.clientY);
  }
  function _fushiReaderMouseDragScrollBy(dx, dy) {
    // drag-to-pan「内容跟手」的方向与 writing-mode 无关：鼠标往右拖(dx>0)→内容往右移
    // →scrollLeft 减小→scrollBy({left: -dx})；鼠标往上拖(dy<0)→内容往上→scrollTop 增大
    // →scrollBy({top: -dy})。BUG-338: 旧实现给竖排加了 (vertical-rl ? -1 : 1) 的 sign
    // 翻符号，把 vertical-rl 写成 scrollBy({left: dx}) 致拖动方向反了；删掉该特殊情况。
    var r = window.fushiReader;
    var vertical = !!(r && r.isVertical && r.isVertical());
    if (vertical) {
      window.scrollBy({left: -dx, top: 0, behavior: 'auto'});
    } else {
      window.scrollBy({left: 0, top: -dy, behavior: 'auto'});
    }
  }
  function _fushiReaderMouseDragResolvePageDirection(x, y) {
    var dx = x - startX;
    var dy = y - startY;
    var elapsed = Date.now() - startTime;
    var absDx = Math.abs(dx);
    var absDy = Math.abs(dy);
    var velocity = absDx / Math.max(1, elapsed) * 1000;
    var horizontalEnough = absDx > absDy;
    var distanceEnough =
        absDx >= C.swipeDistThreshold ||
        (absDx >= C.swipeFastDistThreshold && velocity >= C.swipeFastVelocity);
    if (horizontalEnough && distanceEnough) {
      return dx < 0 ? 'left' : 'right';
    }
    return null;
  }
  function _finishFushiReaderMouseDrag(e) {
    var claimed = _fushiReaderMouseDragClaimed;
    var direction = _fushiReaderMouseDragPageDirection;
    _fushiReaderMouseDragActive = false;
    _fushiReaderMouseDragClaimed = false;
    _fushiReaderMouseNativeTextStart = false;
    _fushiReaderMouseDragPointerId = null;
    _fushiReaderMouseDragPageDirection = null;
    _fushiReaderPointerNoSelect(false);
    hasStart = false;
    if (!claimed) return false;
    if (e && e.preventDefault) e.preventDefault();
    if (!fushiContinuousMode && direction) {
      if (_fushiReaderMouseDragSwipeSent) return true;
      _fushiReaderMouseDragSwipeSent = true;
      window.flutter_inappwebview.callHandler('onSwipe', direction);
    }
    return true;
  }
  // Resolve a block illustration under the tap to an absolute image URL, or
  // null when the tap isn't on one. Handles both raster <img> covers/figures
  // and fixed-layout EPUB <svg><image> covers (which are not IMG elements, so
  // their xlink:href must be resolved against document.baseURI).
  function _fushiBlockImageUrl(target) {
    if (!target) return null;
    if (target.tagName === 'IMG' && target.src) return target.src;
    var wrapper = target.closest ? target.closest('.block-img-wrapper') : null;
    if (!wrapper) return null;
    var img = wrapper.querySelector('img.block-img');
    if (img && img.src) return img.src;
    var svg = wrapper.querySelector('svg.block-img');
    if (svg) {
      var im = svg.querySelector('image');
      if (im) {
        var href = im.getAttribute('xlink:href') || im.getAttribute('href');
        if (href) {
          try { return new URL(href, document.baseURI).href; } catch (err) {}
        }
      }
    }
    return null;
  }
  // TODO-861④（移植 Hoshi `f286108`）：若点击落在仍带 `blurred` 类的防剧透大图上，
  // 先「揭开」（移除 blurred 类）并吞掉本次——不触发放大 lightbox；揭开后再点才正常
  // 放大。根因消解「点击=放大」与 iOS「点击=揭开」的语义冲突，无特例分支堆叠。
  function _fushiResolveBlockImageElement(target) {
    if (!target) return null;
    if ((target.tagName === 'IMG' || target.tagName === 'svg') && target.classList && target.classList.contains('block-img')) {
      return target;
    }
    var wrapper = target.closest ? target.closest('.block-img-wrapper') : null;
    if (!wrapper) return null;
    return wrapper.querySelector('img.block-img') || wrapper.querySelector('svg.block-img');
  }
  function _fushiRevealBlurredImage(target) {
    var el = _fushiResolveBlockImageElement(target);
    if (el && el.classList && el.classList.contains('blurred')) {
      el.classList.remove('blurred');
      // TODO-1289：Dart 会话集负责跨文档；JS 活集负责 VN 同一文档内来回切屏。
      if (window.__fushiImageRevealKey) {
        var key = window.__fushiImageRevealKey(el);
        if (key && window.__fushiMarkImageRevealed) {
          window.__fushiMarkImageRevealed(key);
        }
        if (key && window.flutter_inappwebview) {
          window.flutter_inappwebview.callHandler('onImageRevealed', key);
        }
      }
      return true;
    }
    return false;
  }
  function clearImageLongPressTimer() {
    if (imageLongPressTimer) {
      clearTimeout(imageLongPressTimer);
      imageLongPressTimer = null;
    }
  }
  function _imageActionTarget(e) {
    return (e && e.target) || document.elementFromPoint(
      e && typeof e.clientX === 'number' ? e.clientX : startX,
      e && typeof e.clientY === 'number' ? e.clientY : startY
    );
  }
  document.addEventListener('contextmenu', function(e) {
    var target = _imageActionTarget(e);
    var imgUrl = _fushiBlockImageUrl(target);
    if (!imgUrl) return;
    e.preventDefault();
    window.flutter_inappwebview.callHandler(
      'onImageContextMenu',
      imgUrl,
      e.clientX || 0,
      e.clientY || 0
    );
  }, {passive: false});
  // BUG-712 ①：点词门控只读镜像的初始值（chrome 可见性 / highlightOnTap / 选词扫描
  // 上限）。Dart 是唯一写者：本脚本注入时带当前真值，之后 chrome 翻转与设置热更新由
  // _syncTapGateJs 刷新。tap 手势据此在 JS 侧直接 selectText（见 _gestureEnd 的 tap
  // 分支），砍掉 onTap→Dart→evaluateJavascript 的整个来回。
  window.__fushiTapGate = { chrome: C.showChrome, lookup: C.highlightOnTap, maxLen: 400 };
  function _gestureEnd(x, y, e) {
    if (!hasStart) return;
    // TODO-1317: a mobile long-press drag-select owns this gesture (finalized
    // by the drag-select IIFE); suppress tap / swipe / image-tap so there is
    // no double lookup or accidental page turn.
    if (window.__fushiTextSelectDragActive) {
      if (_fushiFollowActive) _fushiFollowCancel();
      clearImageLongPressTimer();
      imageLongPressConsumed = false;
      hasStart = false;
      return;
    }
    clearImageLongPressTimer();
    if (imageLongPressConsumed) {
      if (_fushiFollowActive) _fushiFollowCancel();
      imageLongPressConsumed = false;
      hasStart = false;
      if (e && e.preventDefault) e.preventDefault();
      return;
    }
    // 拖动跟手接管了本次手势：松手由 followDragEnd 按「位移 > 视口宽 × 比例 或 末段速度
    // 够快」判提交，提交即回传 onSwipe（跨章 / 节流 / 统计与普通滑动一致），否则回弹。
    if (_fushiFollowActive) {
      _fushiFollowActive = false;
      hasStart = false;
      var followDx = x - startX;
      var followVelocity = _fushiFollowVelocity(x);
      _fushiFollowSamples = [];
      if (_fushiFollowCurl) {
        // 卷页：提交 / 回卷由 Dart 控制器判（同一组阈值），这里只交出松手。
        _fushiFollowCurl = false;
        if (e && e.preventDefault) e.preventDefault();
        _fushiCurlSend('end', x, y, followVelocity);
        return;
      }
      var followDir = window.fushiReader && window.fushiReader.followDragEnd
        ? window.fushiReader.followDragEnd(followDx, followVelocity) : null;
      if (e && e.preventDefault) e.preventDefault();
      if (followDir) window.flutter_inappwebview.callHandler('onSwipe', followDir);
      return;
    }
    // BUG-iPhone 滑动误查词：必须在 hasStart 清掉前记录松手点，并结合每次
    // touchmove/pointermove 留下的最大轨迹位移。只看最终 dx/dy 会把“已滚动后回到
    // 起点附近”的手势重新判成 tap。
    _gestureTrackMovement(x, y);
    hasStart = false;
    var dx = x - startX;
    var dy = y - startY;
    var elapsed = Date.now() - startTime;
    var absDx = Math.abs(dx);
    var absDy = Math.abs(dy);
    var velocity = absDx / Math.max(1, elapsed) * 1000;
    // BUG-239: 连续模式（fushiContinuousMode）不在此回传 onSwipe——原生滚动沿书写轴
    // 翻屏，到边界由 onBoundarySwipe 跨章；此处的水平 onSwipe 只属分页模式。
    if (!fushiContinuousMode && absDx > absDy && (absDx >= C.swipeDistThreshold || (absDx >= C.swipeFastDistThreshold && velocity >= C.swipeFastVelocity))) {
      if (e && e.preventDefault) e.preventDefault();
      if (dx < 0) {
        window.flutter_inappwebview.callHandler('onSwipe', 'left');
      } else {
        window.flutter_inappwebview.callHandler('onSwipe', 'right');
      }
    } else if (!gestureExceededTapSlop) {
      // BUG-手机翻短了会查词：查词框与翻页距离阈值**解耦**。旧判据把上界取成
      // swipe 距离阈值（72px），于是任何够不到翻页阈值的横滑（如 50px）都落进这里被
      // 当成点词。现在只允许完整触摸轨迹始终停在 10 px 径向半径内：正常手指
      // 抖动仍是 tap；任何 touchmove/pointermove 曾越界都永久归为 pan，即使松手回到
      // 起点附近也不查词。横向主导、够不到翻页阈值的短滑则落到本 if 之外 → 空操作。
      var tapEl = document.elementFromPoint(x, y);
      if (_fushiRevealBlurredImage(tapEl)) {
        if (e && e.preventDefault) e.preventDefault();
        return;
      }
      var imgUrl = _fushiBlockImageUrl(tapEl);
      var shiftTap = !!(e && e.shiftKey);
      var tapGate = window.__fushiTapGate;
      // GitHub #3088：「单击查词」关闭（镜像 lookup === false）且不是 Shift 点击时，
      // 单击正文与点空白同一语义——VN「点击前进」不再只认字面外的点。
      var tapLookupOff = !shiftTap && !!tapGate && tapGate.lookup === false;
      if (imgUrl) {
        window.flutter_inappwebview.callHandler('onImageTap', imgUrl);
      } else if (fushiVnMode && fushiVnClickAdvance &&
          (tapLookupOff || _fushiVnTapIsBlank(x, y)) &&
          window.fushiReader && window.fushiReader.paginate) {
        // TODO-909: VN blank-tap. Only when the tap is NOT over matchable
        // text (so word lookup still wins on text).
        // BUG-1195: 这里**不再**自己 paginate。旧实现直调
        // `window.fushiReader.paginate('forward')` 把每一次空白点都吃掉，而空白点
        // 同时是触屏唯一能唤出控制栏的手势（onTapEmpty）→ VN 下底栏一自动收起就
        // 永远唤不回来。翻页还是唤栏必须由 Dart 判（chrome 可见性只有 Dart 知道：
        // 悬浮态真值是 _chromeTransientVisible，JS 的 __fushiTapGate.chrome 镜像的
        // 是 _showChrome，悬浮态下恒 true，区分不出「已收起」）。见
        // chrome.part.dart 的 _handleVnBlankTap。
        if (e && e.preventDefault) e.preventDefault();
        window.flutter_inappwebview.callHandler('onVnBlankTap');
      } else {
        // TODO-806 [806-TAP] 框选点击坐标取证探针（默认 off，由 DebugLogService 门控：
        // C.debugLogging 为 false 时整段跳过，不打日志）。打印 onTap
        // 实际回传的点击坐标，口径=WebView CSS 视口像素（e.clientX/clientY），**不是** OS
        // 屏幕坐标——差一个 devicePixelRatio + 页面在屏内的偏移，这条标明口径以正本清源。
        // 走 console.log → onConsoleMessage → debugPrint → DebugLogService 环形缓冲。
        if (C.debugLogging) {
          try {
            console.log('[806-TAP] clientX=' + x + ' clientY=' + y
              + ' shift=' + !!(e && e.shiftKey)
              + ' dpr=' + window.devicePixelRatio
              + ' scrollX=' + window.scrollX + ' scrollY=' + window.scrollY);
          } catch (err) {}
        }
        if (tapGate && window.fushiSelection &&
            (shiftTap || (tapGate.chrome && tapGate.lookup))) {
          // BUG-712 ①（查词时延）：门控通过时 JS 直接选词——与旧链 Dart onTap→
          // _selectTextAt→evaluateJavascript(selectText) 跑的是完全同一个 selectText
          // （命中→onTextSelected、空白→onTapEmpty、链接/同字 toggle→静默），只是
          // 砍掉 JS→Dart→JS 一整个跨语言来回（Windows WebView2 单跳 5-15ms）。
          // 门控镜像由 Dart 单写（_syncTapGateJs：chrome 翻转/设置热更新时刷新）；
          // 镜像缺失或 fushiSelection 未就绪时回落旧 onTap 链，行为不变。
          window.fushiSelection.selectText(x, y, tapGate.maxLen || 400, false);
        } else {
          // 视口尺寸给 Dart 侧的点击翻页区域模板归一化坐标（reader_tap_zones.dart）。
          window.flutter_inappwebview.callHandler('onTap', x, y, shiftTap,
            window.innerWidth, window.innerHeight);
        }
      }
    }
  }
  // BUG-117: intercept internal <a> link clicks in JS and route them through
  // Dart's paginated navigation. shouldOverrideUrlLoading does NOT fire for
  // clicks on the flutter_inappwebview_windows fork, so relying on it let link
  // clicks navigate the WebView natively (bypassing pagination → stale chapter
  // → broken page). Capturing the click here + preventDefault works on every
  // platform; a.href is the browser-resolved absolute URL. Selection/tap
  // gestures already skip <a> (selectText bails), so there is no conflict.
  document.addEventListener('click', function(e) {
    var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
    if (!a) return;
    var href = a.getAttribute('href');
    if (!href || href.charAt(0) === ' ') return;
    var lower = href.toLowerCase();
    if (lower.indexOf('javascript:') === 0) return;
    e.preventDefault();
    if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      window.flutter_inappwebview.callHandler('onInternalLink', a.href);
    }
  }, true);
  document.addEventListener('touchstart', function(e) {
    var t = e.touches[0];
    imageLongPressConsumed = false;
    clearImageLongPressTimer();
    if (_fushiFollowActive) _fushiFollowCancel();
    // 按下即结束正在播的翻页动画（落点早已写死）：随后的点词 / 滑动都基于新页几何。
    if (!fushiContinuousMode && !fushiVnMode && window.fushiReader &&
        typeof window.fushiReader.finishPageTurnAnimation === 'function') {
      window.fushiReader.finishPageTurnAnimation();
    }
    _gestureStart(t.clientX, t.clientY);
    var imgUrl = _fushiBlockImageUrl(e.target || document.elementFromPoint(t.clientX, t.clientY));
    if (!imgUrl) return;
    imageLongPressStartX = t.clientX;
    imageLongPressStartY = t.clientY;
    imageLongPressTimer = setTimeout(function() {
      imageLongPressTimer = null;
      imageLongPressConsumed = true;
      // TODO-861④：长按仍带 `blurred` 类的防剧透图时，先揭开（移除类）并吞掉本次——
      // 与单击（_gestureEnd）/键盘·手柄激活（reader_caret_scripts.dart）语义一致：
      // 「揭开优先」，揭开后再长按才弹出图片操作菜单。复用同一 _fushiRevealBlurredImage。
      var pressEl = document.elementFromPoint(imageLongPressStartX, imageLongPressStartY);
      if (_fushiRevealBlurredImage(pressEl)) return;
      window.flutter_inappwebview.callHandler('onImageLongPress', imgUrl);
    }, 550);
  }, {passive: true});
  document.addEventListener('touchmove', function(e) {
    if (!e.touches || !e.touches.length) return;
    var t = e.touches[0];
    // WKWebView 的 PointerEvent 序列不可作为唯一真相；直接从 TouchEvent 记录完整
    // 轨迹，确保连续滚动/短促 flick 都会取消 tap 查词候选。
    _gestureTrackMovement(t.clientX, t.clientY);
    if (e.touches.length === 1) {
      _fushiFollowMove(t.clientX, t.clientY);
    } else if (_fushiFollowActive) {
      _fushiFollowCancel();
    }
    if (!imageLongPressTimer) return;
    var dx = t.clientX - imageLongPressStartX;
    var dy = t.clientY - imageLongPressStartY;
    if ((dx * dx + dy * dy) > 144) clearImageLongPressTimer();
  }, {passive: true});
  document.addEventListener('touchend', function(e) {
    if (_fushiReaderMouseDragIgnoreTouchEnd) {
      _fushiReaderMouseDragIgnoreTouchEnd = false;
      if (e && e.preventDefault) e.preventDefault();
      return;
    }
    var t = e.changedTouches[0]; _gestureEnd(t.clientX, t.clientY, e);
  }, {passive: false});
  document.addEventListener('touchcancel', function(e) {
    if (_fushiFollowActive) _fushiFollowCancel();
    clearImageLongPressTimer();
    imageLongPressConsumed = false;
    _fushiReaderMouseDragIgnoreTouchEnd = false;
    hasStart = false;
  }, {passive: true});
  document.addEventListener('pointerdown', function(e) {
    if (!_fushiReaderPointerEngages(e)) return;
    _fushiReaderMouseDragActive = _fushiReaderMouseDragStartAllowed(e);
    _fushiReaderMouseDragClaimed = false;
    _fushiReaderMouseNativeTextStart = !_fushiReaderMouseDragActive;
    _fushiReaderMouseDragLastX = e.clientX;
    _fushiReaderMouseDragLastY = e.clientY;
    _fushiReaderMouseDragPointerId = e.pointerId;
    _fushiReaderMouseDragPageDirection = null;
    _fushiReaderMouseDragSwipeSent = false;
    _gestureStart(e.clientX, e.clientY);
  }, {passive: true});
  document.addEventListener('pointermove', function(e) {
    _gestureTrackMovement(e.clientX, e.clientY);
    // TODO-553: pointermove 的 button 恒 -1，不能用 _fushiReaderPointerEngages
    // （它查 button===0）；分页模式触摸只需在此直接放行回 touch swipe 路径。
    if (e.pointerType === 'touch' && !fushiContinuousMode) return;
    if (_fushiReaderMouseDragPointerId !== null && e.pointerId !== _fushiReaderMouseDragPointerId) return;
    if (!_fushiReaderPointerStillDown(e) || !hasStart) return;
    var totalDx = e.clientX - startX;
    var totalDy = e.clientY - startY;
    var totalDistSq = totalDx * totalDx + totalDy * totalDy;
    if (_fushiReaderMouseNativeTextStart) {
      // BUG-368: 分页模式下，鼠标在正文上横向拖动应像手机端的「触摸横滑」一样翻页。
      // 旧实现里鼠标拖动起点落在正文（caret range 命中）时一律当作原生选词起点
      // （_fushiReaderMouseNativeTextStart），移动 >6px 就放弃手势交还原生选区，
      // 永不回传 onSwipe → 桌面鼠标在分页模式根本「翻不了页」（只有空白边距能拖、
      // 或全靠滚轮）。触摸路径（touchend→_gestureEnd）早已能在正文上横滑翻页，鼠标
      // 却被这道闸门挡住，造成「鼠标 ≠ 手机」的不对称。这里在仍是分页模式时，先判
      // 定这次拖动是否已构成一次明确的横向翻页手势（横向位移占优且达滑动阈值，与
      // _fushiReaderMouseDragResolvePageDirection / _gestureEnd 同款判据）：是→把
      // 本次手势从「原生选词」转换为「拖动翻页」（清掉已起的选区、接管 pointer、
      // 后续走 _finishFushiReaderMouseDrag 回传 onSwipe）；否→保持原行为（竖向/短拖
      // 交还原生选区，仍可正常划词查词）。
      var ntDir = (!fushiContinuousMode)
          ? _fushiReaderMouseDragResolvePageDirection(e.clientX, e.clientY)
          : null;
      if (ntDir) {
        _fushiReaderMouseNativeTextStart = false;
        _fushiReaderMouseDragActive = true;
        _fushiReaderMouseDragClaimed = true;
        _fushiReaderMouseDragPageDirection = ntDir;
        _fushiReaderPointerNoSelect(true);
        _fushiReaderClearMouseSelection();
        if (e.target && e.target.setPointerCapture) {
          try { e.target.setPointerCapture(e.pointerId); } catch (err) {}
        }
        e.preventDefault();
        return;
      }
      if (totalDistSq > 36) hasStart = false;
      return;
    }
    if (!_fushiReaderMouseDragActive) return;
    if (!_fushiReaderMouseDragClaimed) {
      if (totalDistSq < 36) return;
      _fushiReaderMouseDragClaimed = true;
      if (e.pointerType === 'touch') _fushiReaderMouseDragIgnoreTouchEnd = true;
      _fushiReaderPointerNoSelect(true);
      _fushiReaderClearMouseSelection();
      if (e.target && e.target.setPointerCapture) {
        try { e.target.setPointerCapture(e.pointerId); } catch (err) {}
      }
    }
    var dx = e.clientX - _fushiReaderMouseDragLastX;
    var dy = e.clientY - _fushiReaderMouseDragLastY;
    _fushiReaderMouseDragLastX = e.clientX;
    _fushiReaderMouseDragLastY = e.clientY;
    if (fushiContinuousMode) {
      _fushiReaderMouseDragScrollBy(dx, dy);
    } else {
      _fushiReaderMouseDragPageDirection =
          _fushiReaderMouseDragResolvePageDirection(e.clientX, e.clientY);
    }
    e.preventDefault();
  }, {passive: false});
  document.addEventListener('pointerup', function(e) {
    if (!_fushiReaderPointerEngages(e)) return;
    if (_fushiReaderMouseDragPointerId !== null && e.pointerId !== _fushiReaderMouseDragPointerId) return;
    if (_fushiReaderMouseDragClaimed) {
      if (!fushiContinuousMode && !_fushiReaderMouseDragPageDirection) {
        _fushiReaderMouseDragPageDirection =
            _fushiReaderMouseDragResolvePageDirection(e.clientX, e.clientY);
      }
      _finishFushiReaderMouseDrag(e);
      return;
    }
    if (_fushiReaderMouseNativeTextStart) {
      var nativeDx = e.clientX - startX;
      var nativeDy = e.clientY - startY;
      var nativeMoved = (nativeDx * nativeDx + nativeDy * nativeDy) > 36;
      _fushiReaderMouseNativeTextStart = false;
      _fushiReaderMouseDragActive = false;
      _fushiReaderMouseDragPointerId = null;
      _fushiReaderMouseDragPageDirection = null;
      _fushiReaderPointerNoSelect(false);
      // 只有「本次手势里指针真的移动过」(nativeMoved) 才当作用户在拖动划原生选区，
      // 保留选区供复制 / 桌面 Ctrl+C，不再当作查词 tap。
      // 旧代码还把「残留原生选区未折叠」也塞进这条早退：只要上一轮的选区还在，纯 tap
      //（未移动）也会在此提前 return，跳过 _gestureEnd -> selectText -> clearSelection
      // 整条链——于是残留选区会让之后每一次点击都被吞（查词永远打不开）。桌面细指针鼠标
      // 拖选/右键复制刻意保留原生选区，最容易触发这个死循环。纯 tap 时改为落到下方
      // _gestureEnd：selectText 会先 clearSelection(removeAllRanges) 再查词，既清掉残留
      // 选区又能正常弹词典。BUG-927。
      if (nativeMoved) {
        hasStart = false;
        return;
      }
    } else {
      _fushiReaderMouseDragActive = false;
      _fushiReaderMouseDragPointerId = null;
      _fushiReaderMouseDragPageDirection = null;
      _fushiReaderPointerNoSelect(false);
    }
    _gestureEnd(e.clientX, e.clientY, e);
  }, {passive: false});
  document.addEventListener('pointercancel', function(e) {
    if (e.pointerType === 'touch' && !fushiContinuousMode) return;
    if (_fushiReaderMouseDragPointerId !== null && e.pointerId !== _fushiReaderMouseDragPointerId) return;
    _fushiReaderMouseDragActive = false;
    _fushiReaderMouseDragClaimed = false;
    _fushiReaderMouseNativeTextStart = false;
    _fushiReaderMouseDragPointerId = null;
    _fushiReaderMouseDragPageDirection = null;
    _fushiReaderPointerNoSelect(false);
    hasStart = false;
  }, {passive: true});
  // 非左键（中键/侧键）：上报 Dart，由 resolveMouse 判定是否绑定「seek 到点击句」。
  // mousedown 一定触发，preventDefault 压掉中键自动滚动。触屏合成事件 button 恒 0，
  // 被首行排除，不干扰触摸手势。
  // 按住连发（翻页 / 上一句下一句）：连发走单独的 onReaderMouseHoldRepeat，Dart 回
  // false（不连发 / 宿主已接管指针）即停。
  H.mouseHoldRepeat();
  document.addEventListener('mousedown', function(e) {
    if (e.button === 0) return;
    if (e.button === 2 && _fushiBlockImageUrl(e.target || document.elementFromPoint(e.clientX, e.clientY))) {
      return;
    }
    e.preventDefault();
    var _b = e.button;
    window.flutter_inappwebview.callHandler('onPointerSeek', _b, e.clientX, e.clientY);
    window.__fushiMouseHold.start(_b, function() {
      return window.flutter_inappwebview.callHandler('onReaderMouseHoldRepeat', _b);
    });
  }, {passive: false});
  document.addEventListener('selectstart', function(e) {
    if (hasStart && !_fushiReaderMouseNativeTextStart && (Date.now() - startTime) < 400) e.preventDefault();
  });
  // TODO-1028: 砍掉双击建立的原生框选——它会盖住单击查词、并绊住振假名 dblclick
  // 切换（历史上 'toggle' 分支的 dblclick 整页切换带 `!sel.isCollapsed` 守卫，
  // 该分支已随三态改造删除，本 capture 清选区仍是单击查词不被双击框选盖住的前提）。原生双击选词在
  // mousedown/selectstart 阶段已发生，dblclick 只是结果，preventDefault 拦不住，故改
  // removeAllRanges 清掉既成选区。用 capture 让它先于振假名 handler（bubble 阶段）跑，
  // 从而振假名切换反而恢复正常（守卫不再被双击选区绊住）。单击查词走 onTap/_selectTextAt
  // 自管 CSS Highlight，不产生原生选区，零影响。
  document.addEventListener('dblclick', function() {
    var sel = window.getSelection && window.getSelection();
    if (sel && !sel.isCollapsed) sel.removeAllRanges();
  }, true);
  M.wheel_paged(C, K);
  var _isTrackpadWheel = window.__fushiPagedWheel.isTrackpad;
  var _handlePagedWheelTick = window.__fushiPagedWheel.handleTick;

  // BUG-2015：连续模式的章节边界必须按「手势」而不是 wheel tick 判定。记录正文
  // document 内上一拍时间：从章中滚到末尾的同一段触摸板惯性只能把尾部留白滚完，
  // 只有静默后、起点已经在边界的新手势才表达跨章意图。真正跨 document 的残余惯性
  // 仍由 Dart 的 chapter-turn cooldown 承接。
  var _continuousWheelLastTickAt = 0;
  // 查词弹窗的 barrier 会吃掉「弹窗开着时的第一拍滚轮」（它在 Flutter 侧，滚轮根本
  // 到不了本 document）。那一拍如果不记进手势时间线，紧随其后的惯性 tick 就会被上面
  // 的 startsNewWheelGesture 判成**新手势** —— 章末一次带惯性的滑动会直接跨章，正是
  // BUG-2015 那段 arm-then-fire 要防的。宿主关窗后调这个口子把时间戳补上。
  window.__fushiArmWheelGesture = function() {
    _continuousWheelLastTickAt = Date.now();
  };
  // 滚动（连续）模式鼠标滚轮的「无极滚动」：把每格滚轮的位移交给 rAF 指数缓动。
  //
  // 连续模式的 wheel 监听必须 `preventDefault` 自己滚（竖排要把 deltaY 投影到横轴、
  // 边界要靠同步真试滚判定，TODO-656），于是丢了浏览器原生的平滑滚动：每格一次
  // `scrollBy(behavior:'auto')`，画面一格一格硬跳。这里只接管「提交」那一步：
  //
  // 1. [_smoothWheelPrepare]：缓动进行中就先把位置挪到缓动终点，让本拍试滚从终点
  //    起算（连拨累加），返回试滚前用户看到的位置；
  // 2. 调用方照旧同步 `scrollBy` 试滚、读出 after（浏览器已按内容尽头 clamp）；
  // 3. [_smoothWheelCommit]：把位置还原到可见位置，以 after 为终点逐帧逼近。整段在
  //    同一个任务里完成，不会绘制中间态。
  //
  // 每帧走剩余距离的 0.18、剩 0.5px 内吸附——与 [ReaderPaginationScripts.smoothScrollStep]
  // 同一套常量。位置记在浮点 `_smoothWheelPos` 而不是每帧读回：滚动坐标会被取整，
  // 读回再乘系数在尾段会原地踏步。读回与上一帧写入差出 2px 以上说明有别人（键盘翻页、
  // 恢复定位、拖滚动条）动过位置，缓动立刻让位，不抢回去。
  //
  // 只服务鼠标滚轮；触控板（`prepare(…, false)`）本身就是连续输入，按原样跟手。
  //
  // 同一份常量还管触控板的跨章惯性（`_swallowInheritedTrackpadFling`，BUG-2831）：
  // 每个章节文档装载后，先吞掉上一章滑动带过来的惯性，直到出现新手势。
  // BEGIN CONTINUOUS_WHEEL_SCROLL
  var _smoothWheelTarget = null;  // 缓动终点（沿书写轴的 window 滚动坐标）；null = 空闲
  var _smoothWheelPos = 0;        // 上一帧写入的浮点位置
  var _smoothWheelVertical = false;
  var _smoothWheelRaf = 0;
  function _smoothWheelRead(vertical) {
    return vertical ? window.scrollX : window.scrollY;
  }
  function _smoothWheelWrite(vertical, pos) {
    if (vertical) window.scrollTo(pos, window.scrollY);
    else window.scrollTo(window.scrollX, pos);
  }
  function _smoothWheelStop() {
    if (_smoothWheelRaf) cancelAnimationFrame(_smoothWheelRaf);
    _smoothWheelRaf = 0;
    _smoothWheelTarget = null;
  }
  function _smoothWheelFrame() {
    _smoothWheelRaf = 0;
    if (_smoothWheelTarget === null) return;
    var vertical = _smoothWheelVertical;
    if (Math.abs(_smoothWheelRead(vertical) - _smoothWheelPos) > 2) {
      _smoothWheelTarget = null;
      return;
    }
    var remaining = _smoothWheelTarget - _smoothWheelPos;
    if (Math.abs(remaining) <= 0.5) {
      _smoothWheelWrite(vertical, _smoothWheelTarget);
      _smoothWheelTarget = null;
      return;
    }
    _smoothWheelPos += remaining * 0.18;
    _smoothWheelWrite(vertical, _smoothWheelPos);
    _smoothWheelRaf = requestAnimationFrame(_smoothWheelFrame);
  }
  // smooth=false（触控板）：停掉残余缓动，返回 null 让本拍直接落地。
  function _smoothWheelPrepare(vertical, smooth) {
    vertical = !!vertical;
    var easing = _smoothWheelTarget !== null && _smoothWheelVertical === vertical;
    if (!smooth || !easing) _smoothWheelStop();
    if (!smooth) return null;
    var shown = _smoothWheelRead(vertical);
    if (easing) _smoothWheelWrite(vertical, _smoothWheelTarget);
    return shown;
  }
  // 返回 true = 缓动仍在走向 after，本拍不得按「到边界」处理。
  function _smoothWheelCommit(vertical, shown, after) {
    if (shown === null) return false;
    vertical = !!vertical;
    _smoothWheelWrite(vertical, shown);
    if (Math.abs(after - shown) <= 0.5) {
      _smoothWheelStop();
      return false;
    }
    if (_smoothWheelTarget === null) _smoothWheelPos = shown;
    _smoothWheelTarget = after;
    _smoothWheelVertical = vertical;
    if (!_smoothWheelRaf) _smoothWheelRaf = requestAnimationFrame(_smoothWheelFrame);
    return true;
  }
  // BUG-2831：跨章 = 换 document，上一章那次触控板滑动的系统惯性却还在继续喷 tick，
  // 新章一装好就被它接着往下推（Mac 实测：落到第三章开头又被推下去一屏多，再滑一下
  // 就又跨章，表现为乱跳章节）。手机跨章后新页面没有惯性，要重新划。所以本文档装载起
  // 触控板 tick 一律吞掉（不滚、不判边界），直到出现一次静默间隔 = 新手势。
  var _trackpadInheritedFlingAt = Date.now();  // 非 0 = 仍在吞
  function _swallowInheritedTrackpadFling(tickAt, quietMs) {
    if (!_trackpadInheritedFlingAt) return false;
    if (tickAt - _trackpadInheritedFlingAt < quietMs) {
      _trackpadInheritedFlingAt = tickAt;
      return true;
    }
    _trackpadInheritedFlingAt = 0;
    return false;
  }
  // END CONTINUOUS_WHEEL_SCROLL
  document.addEventListener('wheel', function(e) {
    // BUG-239 / TODO-345 同源门控：连续模式靠浏览器原生滚动（滚动轴 = 书写轴）。
    // 此处一旦在连续模式回传 onSwipe（90% 整屏跳页），就与原生滚动产生轴向冲突。
    var r = window.fushiReader;
    if (fushiContinuousMode) {
      // TODO-345: 横排连续滚动轴 = 纵向（与桌面鼠标滚轮的 deltaY 默认轴一致），
      // 放行原生滚动即可顺滑滚动。竖排连续滚动轴 = 横向（CSS overflow-x 可滚、
      // overflow-y:hidden），但桌面鼠标滚轮只产生 deltaY、不产生 deltaX，浏览器
      // 不会把垂直滚轮可靠地映射到横向可滚轴 → 竖排连续模式滚轮滚不动。故竖排
      // 显式把滚轮的主 delta 投影到横向 scrollBy（沿真实书写轴），方向与
      // fushiReader.paginate 一致（vertical-rl forward 往左 = scrollLeft 减小）。
      // TODO-627: 连续模式滚轮原本只放行/投影原生滚动，到章末/章首滚不出去（边界
      // 跨章原本只有触摸/指针的边界 IIFE 走 onBoundarySwipe，滚轮无此通道）。这里
      // 补滚轮的跨章通道：仅当原生滚动已到该内容轴尽头才回传 onBoundarySwipe，复用
      // 边界 IIFE 同款 atStart/atEnd 判定与 _handlePageTurnLimit；未到底仍放行/投影
      // 正常滚动，不打断滚动手感。统一手势纯谓词 continuousWheelBoundaryDirection。
      var root = document.scrollingElement || document.documentElement;
      var vertical = r && r.isVertical && r.isVertical();
      var wheelTickAt = Date.now();
      var wheelQuietMs = Math.max(150, C.wheelGestureQuietMs || 450);
      var startsNewWheelGesture = _continuousWheelLastTickAt === 0
        || wheelTickAt - _continuousWheelLastTickAt >= wheelQuietMs;
      _continuousWheelLastTickAt = wheelTickAt;
      // delta>0 一律归一化为「沿书写轴前进」：横排向下(deltaY>0)、竖排投影向前都为
      // forward（见纯函数注释）。
      var wheelDelta = Math.abs(e.deltaY) >= Math.abs(e.deltaX) ? e.deltaY : e.deltaX;
      var pointerKind = _isTrackpadWheel(e) ? 'trackpad' : 'wheel';
      var sign = vertical
        ? ((window.getComputedStyle(document.body).writingMode === 'vertical-rl') ? -1 : 1)
        : 1;
      // 触控板 = 手机上的手指滑动：只沿内容轴、按原生方向跟手。横排只认纵向分量（横向
      // 划动在手机上本就不滚）；竖排的横向划动不能再走「主 delta 投影」——那会把
      // vertical-rl 的 deltaX 乘上 sign=-1，内容反着手指走。乘回 sign 后
      // `wheelDelta * sign` 恰是原生 deltaX。竖排的纵向双指滑在手机上没有对应手势，保留投影。
      if (pointerKind === 'trackpad') {
        if (!vertical) wheelDelta = e.deltaY;
        else if (Math.abs(e.deltaX) > Math.abs(e.deltaY)) wheelDelta = e.deltaX * sign;
        if (_swallowInheritedTrackpadFling(wheelTickAt, wheelQuietMs)) {
          e.preventDefault();
          return;
        }
      }
      // TODO-656 真试滚：不再推算「到没到边界」，而是真的朝书写轴 scrollBy 一步、读实际
      // 位移——滚动了就是没到边界（不跨章），真的滚不动了才跨章。横排 scrollBy 纵向
      // (scrollTop)，竖排把 deltaY 投影到横向 scrollLeft（浏览器不会把垂直滚轮自动映射到
      // 横向可滚轴）。同步、权威，不靠 scrollTop<=2 / scrollWidth 几何推算（那套在快速滚 /
      // 图片未撑开 / 竖排负 scrollLeft 下误判 → 横排中部误翻、竖排滚不动）。
      if (wheelDelta === 0) return;
      e.preventDefault();
      var wheelDir = wheelDelta > 0 ? 'forward' : 'backward';
      // 无极滚动：鼠标滚轮这一步交给 rAF 缓动（CONTINUOUS_WHEEL_SCROLL）。试滚
      // 仍是下面同步的真 scrollBy，只是从缓动终点起算（连拨累加），量完立刻还原到可见
      // 位置——同一任务内不绘制，看不到这一跳。触控板本身是连续输入，照旧直接落地。
      var shownPos = _smoothWheelPrepare(vertical, pointerKind === 'wheel');
      // 用与键盘翻页 paginate 同款的已验证原语：window.scrollBy 滚动 + 沿书写轴测量实际
      // 位移（横排 root.scrollTop、竖排 window.scrollX）。此前用 root.scrollBy / root.scrollLeft
      // 在本 WebView 不生效/读不到 → moved 恒 false → 滚轮不滚动、直接翻章。
      var before = vertical ? window.scrollX : root.scrollTop;
      if (vertical) { window.scrollBy({left: wheelDelta * sign, top: 0, behavior: 'auto'}); }
      else { window.scrollBy({left: 0, top: wheelDelta, behavior: 'auto'}); }
      var after = vertical ? window.scrollX : root.scrollTop;
      var moved = Math.abs(after - before) > 1;
      // 缓动还没走到终点（终点就是边界）时，这一拍不算「到边界」：内容得先看得见地滚到头。
      if (_smoothWheelCommit(vertical, shownPos, after)) return;
      // 诊断：仅在「滚不动」时打印，供真机定位为何不动（同时打 window.scrollX 与
      // root.scrollLeft，看哪个真的跟随滚动）。
      if (!moved) {
        console.log('[xchapter] wheel vertical=' + (vertical ? 1 : 0)
          + ' wheelDelta=' + Math.round(wheelDelta) + ' wheelDir=' + wheelDir
          + ' before=' + Math.round(before) + ' after=' + Math.round(after)
          + ' moved=' + (moved ? 1 : 0) + ' kind=' + pointerKind
          + ' newGesture=' + (startsNewWheelGesture ? 1 : 0)
          + ' winX=' + Math.round(window.scrollX) + ' winY=' + Math.round(window.scrollY)
          + ' rootL=' + Math.round(root.scrollLeft) + ' rootT=' + Math.round(root.scrollTop)
          + ' scrollW=' + root.scrollWidth + ' innerW=' + window.innerWidth);
      }
      if (moved) {
        // 真的滚动了 = 没到边界，不跨章。
        return;
      }
      // 触摸板：本手势若从章内一路滚到边界，余下的惯性 tick 全部停在这里；用户
      // 必须松手、静默后再滑一次才跨章。离散滚轮/数位板旋钮：一格通常只有一个
      // WheelEvent，不能再要求 arm-then-fire 的第二拍，否则设备会表现为完全无响应。
      if (pointerKind === 'trackpad' && !startsNewWheelGesture) return;
      // 反馈 R7k887yaJI 重开：文档内换章的所有者（章节无缝衔接）认领了这一侧就由它换章，
      // 不再让 Dart 从（可能已在文档内换过的）章号再跨一章。
      if (r && typeof r.claimBoundaryTurn === 'function' && r.claimBoundaryTurn(wheelDir)) return;
      window.flutter_inappwebview.callHandler(
        'onBoundarySwipe', wheelDir, pointerKind);
      return;
    }
    // BUG-2364: VN uses the same paginate(direction) contract as the regular
    // paged shell, but intentionally has no paginationMetrics (it advances a
    // screen stream rather than a CSS column viewport). The old capability
    // gate therefore discarded every VN wheel event before it reached the
    // shared onWheelPaginate -> _paginate throttle/chapter-turn path.
    if (!r || (!fushiVnMode && !('paginationMetrics' in r))) return;
    // TODO-737: 分页滚轮方向脱钩 invertSwipeDirection——改回传新 handler onWheelPaginate
    // 产「语义意图」(forward/backward)，方向 deltaY>0=forward 对齐连续滚轮(沿书写轴
    // delta>0=前进)，不再经 onSwipe 被 invertSwipeDirection(默认 true) 连坐反向。
    // 节流统一到 Dart 侧 _paginate 入口时间戳闸门（throttleMs: wheelPageTurnInterval），
    // JS 不再自持固定窗口 _wheelTimer；横向触控板 burst 由跨文档 Dart State 聚合，
    // 纵向鼠标滚轮仍走 _paginate 固定窗口。invertSwipeDirection 管触摸/鼠标拖动与
    // 触控板两指滑（BUG-3358），不管鼠标滚轮。
    _handlePagedWheelTick(e);
  }, {passive: false});
  var _shiftHoverLastX = -1, _shiftHoverLastY = -1;
  // 查词卡顿（P0-2）：悬停查词原先三跳——mousemove → onShiftHover 进 Dart → Dart
  // evaluateJavascript(selectText) 回 JS → 选中后 onTextSelected 再进 Dart。宿主那一跳
  // 没有任何门控（onShiftHover 回调只是原样转发 selectText(x, y, 400, true)），所以与
  // 点按快路（BUG-712）一样在 JS 里直接选词，只留 onTextSelected 一跳。
  //
  // 背压：一帧最多选一次（rAF 合并）；onTextSelected 发出后、宿主处理完（callHandler 的
  // Promise 兑现）之前不再发新查词，只记最后一个指针位置；回执到达后若还挂着位置就补发
  // 那一个。同一个词内的移动由 selectText 自己的 fromHover 同词短路吃掉，不占回执。
  //
  // 释放有两条独立的路，按 onTextSelected 的序号（payload.selectedSeq）对账：
  //   ① 回执：callHandler 的 Promise 兑现或拒绝；
  //   ② 宿主显式释放：Dart 的 onTextSelected 回调处理完（成功、失败、异常都在 finally 里）
  //      调 window.__fushiHoverLookupSettled(seq)。
  // 只靠 ①，平台把那个 Promise 弄丢（通道重建、handler 摘除）时悬停查词就永久卡死；有了
  // ②，任一条先到就释放。序号不匹配的释放（上一次的迟到回执）一律忽略，不会放掉新一次。
  var _fushiHoverLookupX = 0, _fushiHoverLookupY = 0;
  var _fushiHoverLookupPending = false;
  var _fushiHoverLookupFrame = false;
  // 正在等的 onTextSelected 序号；0 = 没有在飞的悬停查词。
  var _fushiHoverLookupAwaitSeq = 0;
  function _fushiHoverLookupSchedule() {
    if (_fushiHoverLookupFrame || _fushiHoverLookupAwaitSeq !== 0 || !_fushiHoverLookupPending) return;
    _fushiHoverLookupFrame = true;
    requestAnimationFrame(_fushiHoverLookupFlush);
  }
  function _fushiHoverLookupRelease(seq) {
    if (_fushiHoverLookupAwaitSeq === 0 || seq !== _fushiHoverLookupAwaitSeq) return;
    _fushiHoverLookupAwaitSeq = 0;
    _fushiHoverLookupSchedule();
  }
  window.__fushiHoverLookupSettled = function(seq) {
    _fushiHoverLookupRelease(seq);
  };
  function _fushiHoverLookupFlush() {
    _fushiHoverLookupFrame = false;
    if (_fushiHoverLookupAwaitSeq !== 0 || !_fushiHoverLookupPending) return;
    _fushiHoverLookupPending = false;
    var sel = window.fushiSelection;
    var gate = window.__fushiTapGate;
    var before = sel.textSelectedSeq || 0;
    sel.selectText(_fushiHoverLookupX, _fushiHoverLookupY, (gate && gate.maxLen) || 400, true);
    var fired = sel.textSelectedSeq || 0;
    if (fired === before) return;
    var ack = sel.lastTextSelectedAck;
    if (!ack || typeof ack.then !== 'function') return;
    _fushiHoverLookupAwaitSeq = fired;
    var settle = function() { _fushiHoverLookupRelease(fired); };
    ack.then(settle, settle);
  }
  document.addEventListener('mousemove', function(e) {
    // BUG-2508：宿主腿活着的平台上本腿让路（macOS 上这里本来也收不到事件）。
    if (window.__fushiHostHoverLookup) return;
    // TODO-756b：开了 window.__hoverAutoLookup 则纯悬停即查词（不要求 Shift）；
    // 否则退回 756a 的 Shift 门控。未触发分支仍复位节流锚，使下次进入即触发。
    if (!e[window.__fushiHoverKey || 'shiftKey'] && !window.__hoverAutoLookup) { _shiftHoverLastX = -1; _shiftHoverLastY = -1; return; }
    var dx = e.clientX - _shiftHoverLastX, dy = e.clientY - _shiftHoverLastY;
    if (dx * dx + dy * dy < 64) return;
    _shiftHoverLastX = e.clientX; _shiftHoverLastY = e.clientY;
    if (window.fushiSelection && typeof window.fushiSelection.selectText === 'function') {
      _fushiHoverLookupX = e.clientX; _fushiHoverLookupY = e.clientY;
      _fushiHoverLookupPending = true;
      _fushiHoverLookupSchedule();
      return;
    }
    // 选区脚本未就绪：退回宿主转发链，行为与旧实现一致。
    window.flutter_inappwebview.callHandler('onShiftHover', e.clientX, e.clientY);
  }, {passive: true});
  // TODO-1078：桌面 Windows 阅读器裸 Space 被 WebView2 吞成 Chromium 默认
  // scrollByPage（向下翻屏），而不是走 Flutter 的 Space 覆写（有声书激活→
  // 播放/暂停、否则→翻页）。桥接细节（为何需要、放行哪些情况）见
  // [webViewKeyBridgeScript]；回传的 onSpaceKey 在 Dart 侧经
  // resolveReaderSpaceOverride 统一解析，与 Flutter 焦点路径同款语义。
  H.spaceKeyBridge();
  window.fushiProgressDetails = function() {
    var r = window.fushiReader;
    if (!r) return '';
    var p = r.calculateProgress();
    var m = r.paginationMetrics;
    var total = (m && m.totalChars) ? m.totalChars : 0;
    // VN shell：整章正文被 detach 进游离的 sourceRoot，document 里只剩当前一屏的克隆，
    // 下面的 createWalker() 兜底只会数到**本屏**字数（几十字），于是 round(p × 本屏字数)
    // 恒为 0、progress 恒 0.0，Dart 侧去抖把每一次翻屏都当「没动」丢掉，charOffset
    // 一次也落不了库——退出重开永远回到第 0 屏；打字渐显未完成时 walker 还会剔掉未揭示
    // 节点让 total 归零、整段返空串。VN 在 initialize 里已算好章级 totalChapterChars
    // （contentStream.totalStudyChars），与分页 shell 的 paginationMetrics.totalChars
    // 同口径，这里直接用它，walker 只留给真没有章级计数的 shell。
    if (total <= 0 && typeof r.totalChapterChars === 'number' && r.totalChapterChars > 0) {
      total = r.totalChapterChars;
    }
    // BUG-2903：连续 shell 的章总字数来自缓存的章内文本索引，滚动中逐帧回报不再全章 walk。
    if (total <= 0 && typeof r.chapterCharTotal === 'function') {
      total = r.chapterCharTotal();
    }
    if (total <= 0 && r.createWalker) {
      var walker = r.createWalker();
      var node;
      total = 0;
      while (node = walker.nextNode()) total += r.countChars(node.textContent);
    }
    // 纯图片章没有可匹配字符，但可能仍有多张分页图片。只有真实到达该章物理末端时
    // 才返回一个合成的 1/1 完成快照；中间图片页继续返空，由现有图片进度 UI 兜底，
    // 避免一进纯图片末章就提前标完。
    if (total <= 0) {
      var mediaAtEnd = r.isAtEnd();
      return mediaAtEnd ? '1,1,-1' : '';
    }
    // BUG-162: 第三段 = section 内精确绝对字符偏移（视口首字符），落 DB char_offset
    // 作退出再进的恢复锚（成熟 getFirstVisibleCharOffset/scrollToCharOffset 路径）。
    // caretRangeFromPoint 失败时返 -1 → Dart 当「无精确偏移」回退分数。
    var off = r.getFirstVisibleCharOffset();
    // BUG-1241：阅读进度分数描述的是「视口首字符」，不是「是否到达末页」。
    // 到达分页末页 / 连续物理末端 / VN 末屏时把持久分子钳到 total，使自动完成和
    // 阅读统计都得到明确终态；中间页仍保留原字符级进度。
    var atEnd = r.isAtEnd();
    // 第四段 = 当前可见字符区间的终点 end（半开 [start, end)，与第三段同口径），供
    // 统计「翻走即计 + 覆盖并集」逐次采样记区间；atEnd 时钳到 total。getLastVisibleCharOffset
    // 是宿主契约（core 的 R.INTERFACE，boot 前核对），分页版接受已算好的 start 免二次 caret。
    // BUG-2492：第三段的 start 只保证「尽力」（分页版 caret 落插图 / 空行 / 章容器时走兜底），
    // 是否真在本页由 getLastVisibleCharOffset(start) 校验（不在 → -1 → Dart 不 arrive）；
    // atEnd 的 total 钳位必须在校验之后——末页起点错时 [假起点, total) 同样是整段幻象。
    var end = r.getLastVisibleCharOffset(off);
    if (atEnd && end >= 0) end = total;
    var read = atEnd ? total : Math.round(p * total);
    // 分页持几何锚、而视口没从锚起（系统栏 / inset / 尺寸变化把页挪到了临时排版上）：
    // 读到哪里以锚为准，落库的字符偏移与进度都报锚；这一页是几何补偿不是阅读，不报
    // 可见终点（-1 = Dart 不 arrive）。安卓切后台时系统栏让排版在后台临时缩水，旧实现
    // 把临时页首字落库，进程在后台被回收后重开就退到前一页（BUG-3446）。
    var held = typeof r.heldReadingAnchorCharOffset === 'function'
        ? r.heldReadingAnchorCharOffset() : -1;
    if (held >= 0 && held !== off && !atEnd) {
      off = held;
      read = typeof r.exploredCharsThroughCharOffset === 'function'
          ? r.exploredCharsThroughCharOffset(held) : Math.min(held, total);
      end = -1;
    }
    return read + ',' + total + ',' + off + ',' + end;
  };
  // BUG-213: 章内原生滚动（连续模式 window 滚动 / 分页模式触摸/trackpad/键盘箭头
  // 落 body 的原生滚动）没有进度回传通道，进度条要等 10s 轮询或翻章才更新。这里给
  // 两模式共享的 setup 脚本挂一条统一 scroll → Dart 通道：capture 阶段监听让 window
  // 与 body 内部滚动都进来；程序化重锚期（_reanchorPending）跳过，避免恢复/重排瞬态
  // 误触发（恢复期的 _restoreInFlight / 歌词模式由 Dart 侧 onReaderScroll 再门控一道）。
  //
  // BUG-380: 原实现是「纯尾沿去抖」——每个 scroll 事件都 clearTimeout 把 200ms 定时器
  // 推后，滑动期间永不上报，只在滑动停下 200ms 后才回传一次，进度条/百分比要等滑动
  // settle 才跳一下，不跟手。改成「rAF 节流 + 尾沿补一发」：滑动中每个动画帧最多回传
  // 一次（约 16ms/次，跟随刷新率，肉眼连续），滑停后短尾沿再补发一次最终位置，确保
  // 落点精确。Dart 侧 _refreshProgress 自带 in-flight 守卫（一次 evaluateJavascript
  // 未返回不再发起下一次），避免高频上报把较重的 fushiProgressDetails 调用堆积。
  (function() {
    var _progressScrollRaf = 0;
    var _progressScrollTimer = null;
    // TODO-718（回退式根治·2026-06-25）：原 userDriven 时间戳打点整套已删——它喂的是 798
    // 启发式拦截器（已删），且真机恒真致拦截器失效、与原始 _reanchorPending 机制打架。
    // 抗自发 reflow 归零回到干净的源头屏蔽：reflow 归零的 scroll 在重锚期被 `_reanchorPending`
    // 旗在此 return 挡掉、永不回传落库（见下方）。无需再区分「是否用户驱动」。
    function _reportReaderScroll() {
      var r = window.fushiReader;
      // TODO-151/164 / BUG-225 诊断：默认 off（C.debugLogging 由 DebugLogService
      // 下发），开了才打印。reanchorPending=true 会早返回不回传，
      // hasBridge=false 说明 callHandler 不可用——便于真机定位「滚动了但进度没动」哪一链断。
      // console.log 经 onConsoleMessage → debugPrint → DebugLogService 环形缓冲。
      if (C.debugLogging) {
        console.log('[ReaderDiag] scroll report'
          + ' reanchorPending=' + (r ? r._reanchorPending === true : 'noReader')
          + ' hasBridge=' + !!(window.flutter_inappwebview && window.flutter_inappwebview.callHandler));
      }
      if (r && r._reanchorPending === true) return;
      // 翻页动画回调未落位 / 拖动跟手中（scroll 停在两页之间）：不回传，落定时
      // _applyPageTurn 会主动补一发 onReaderScroll。
      if (r && typeof r.pageTurnBusy === 'function' && r.pageTurnBusy()) return;
      if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
        window.flutter_inappwebview.callHandler('onReaderScroll');
      }
    }
    function _onReaderScrollEvent() {
      // rAF 节流：滑动中每个动画帧最多回传一次（合并同帧内多次 scroll 事件），
      // 让进度边滑边实时跟随而不是每个事件都打桥（BUG-380）。
      if (!_progressScrollRaf) {
        _progressScrollRaf = requestAnimationFrame(function() {
          _progressScrollRaf = 0;
          _reportReaderScroll();
        });
      }
      // 尾沿补一发：滑停 120ms 后再回传一次最终位置，确保 rAF 节流可能漏掉的「最后
      // 一帧之后的停止位置」被精确落点（rAF 节流自身不保证捕捉到最终静止帧）。
      if (_progressScrollTimer) clearTimeout(_progressScrollTimer);
      _progressScrollTimer = setTimeout(function() {
        _progressScrollTimer = null;
        _reportReaderScroll();
      }, 120);
    }
    window.addEventListener('scroll', _onReaderScrollEvent, { passive: true, capture: true });
    document.addEventListener('scroll', _onReaderScrollEvent, { passive: true, capture: true });
  })();
  M.long_press_drag(C, K);
  var cloak = document.getElementById('fushi-cloak');
  if (cloak) cloak.remove();
},
// BUG-2471: hot-update the per-nav config without re-running install. `C`
// inside install() IS window.__fushiReaderConfig (same object), so assigning
// onto it is visible to every closure that reads C.* at use time. Derived
// values that install() materialized once are recomputed here: the four
// margin percentages -> `--reader-margin-*` px (sized from the last viewport
// __fushiApplyReaderMargins saw) and window.scanNonJapaneseText. Returns
// whether the margins changed (the caller then swaps CSS + re-anchors).
updateLive: function(patch) {
  var C = window.__fushiReaderConfig;
  if (!C || !patch) return false;
  var marginKeys = ['marginTop', 'marginBottom', 'marginLeft', 'marginRight'];
  var marginsChanged = false;
  for (var k in patch) {
    if (!Object.prototype.hasOwnProperty.call(patch, k)) continue;
    if (marginKeys.indexOf(k) >= 0 && Number(patch[k]) !== Number(C[k])) {
      marginsChanged = true;
    }
    C[k] = patch[k];
  }
  if (Object.prototype.hasOwnProperty.call(patch, 'scanNonJapaneseText')) {
    window.scanNonJapaneseText = C.scanNonJapaneseText;
  }
  var last = window.__fushiReaderMarginsLast;
  if (marginsChanged && last && window.__fushiApplyReaderMargins) {
    window.__fushiApplyReaderMargins(last.w, last.h);
  }
  return marginsChanged;
}
};
