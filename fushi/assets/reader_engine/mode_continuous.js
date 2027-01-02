window.__fushiShells.continuous = function(C) {
var R = window.__fushiReaderCore;
var P = window.__fushiReaderParts;
R.installCssHighlightSupport();
window.fushiReader = Object.assign({
  // 跨章分段计时总开关（Dart [ReaderChapterPerfTrace.enabled] → C.perfTraceEnabled）。
  // false = 生产路径，perfMark / perfSnapshot 零开销。
  _perfOn: C.perfTraceEnabled === true,
  // TODO-734：连续模式不用竖排分页几何（无 column），故 initialize/updatePageSize
  // 不注入 --reader-viewport-height、getScrollContext 也不引用它。但属性仍声明 0
  // （补点2 防 stale）：两个 fushiReader 实例属性表保持对齐，避免误读 undefined。
  viewportHeight: 0,
  // BUG-2013：竖排连续模式是**横向**滚动，桌面 WebView2 的水平滚动条是占位式的
  // （移动端是不占位的 overlay，所以这条只在桌面复现），它从视口底部吃掉约 15px。
  // window.innerHeight 与 Dart 传来的 MediaQuery 高度（dartPageHeight /
  // updatePageSize 的 cssHeight）都是**视口外框**高度、不扣这条；而 body 是
  // box-sizing: border-box + height: var(--fushi-continuous-height)
  // （见 reader_content_styles.dart 的 _continuousLayoutCss 竖排分支），于是 body
  // 最底部那 15px 落在滚动条之下，末行文字被裁掉大半——用户截图里每列底部的字
  // 只剩上半个，正是这个。documentElement.clientHeight 是唯一扣掉滚动条的
  // **可视内容**高度。
  //
  // 实测（Chromium 1200x800 + 竖排长文）：innerHeight=705 / clientHeight=690 /
  // 水平滚动条 15px。喂 705 → 文字底 705 > 可视 690（溢出）；改喂 690 → 文字底
  // 690（不溢出）；再量一轮仍 690（不震荡）；内容短到没有滚动条时 clientHeight
  // 回到 705（不误缩）。
  //
  // 不震荡的原因：竖排水平滚动条的有无只由内容宽度（列数）决定，与 body 高度无
  // 关；高度调小只让每列变短、列数变多，滚动条照样在，clientHeight 保持稳定。
  //
  // 刻意**不**改 __fushiApplyReaderMargins / _contH 的入参：那两个要的就是视口外
  // 框高度。本 bug 的根因正是「视口外框高度」和「可视内容高度」被当成同一个数，
  // 修法是把这两个概念分开，而不是把另一处也一起改掉。
  //
  // 夹在 fallback（视口外框高度）以内：可视内容高度按定义不可能超过外框高度。这
  // 不是「保险起见」的兜底，而是这个量的**定义域**——一旦超出就说明读到的不是本
  // 次布局的值：
  //   · iOS：连续 shell 的 initialize 里，共用的 viewport meta 重写（见
  //     sharedInitViewportJs）刚删掉并重建 meta[name=viewport]，隔 5 条语句就读
  //     clientHeight。BUG-1688 实测 WKWebView 在这次重写生效前按
  //     默认 980 CSS px 布局（innerHeight=1743，而 Dart 权威值 667）。若 WebKit 的
  //     重排不是同任务同步生效，这里会量到 1743 → 竖排 body 高度爆到 2.6 倍。而
  //     iOS 是**不占位**的 overlay 滚动条，本修复在 iOS 上收益为零——不能让一个
  //     零收益的平台替桌面的修复背回归。
  // 章节文档恒为标准模式（清洗链无条件前置 `<!DOCTYPE html>`，BUG-6189），所以
  // documentElement.clientHeight 一定是视口量；此前没写 doctype 的书落 quirks、它退
  // 化成 html 自身 padding box 高度的那种情况已不存在。
  // 桌面竖排的正常值 690 <= 705，夹子不改变本 bug 的修复效果。
  _visibleViewportHeight: function(fallback) {
    var visible = document.documentElement.clientHeight;
    return (visible && visible > 0 && visible <= fallback) ? visible : fallback;
  },
  // `--fushi-continuous-height` 的**唯一**写入点（守卫钉死：全 shell 只此一处
  // setProperty 该变量）。调用方三个：initialize / updatePageSize / beginStyleReanchor。
  //
  // 为什么 beginStyleReanchor 也必须写：BUG-2013 之前这个变量只由**视口外框高度**
  // 决定，而外框高度只在 resize 时变，所以两处赋值就够。改取**可视高度**后它变成
  // 内容相关量——水平滚动条的有无由内容宽度（列数）决定，而改字号正是改列数。于是
  // 「首屏内容短 → 无滚动条 → 写 705」的书，用户放大字号后滚动条出现、变量仍是
  // 705，末行照旧被裁，要等下一次 resize 才自愈。写入点必须跟上这个**新出现的**
  // 失效源，否则修复恰好在最常见的「改字号」路径上漏掉。
  _applyContinuousHeight: function(fallback) {
    window.__fushiReaderGeometry.continuousHeight(this._visibleViewportHeight(fallback));
  },
  // 把当前已知的外框高度回喂给唯一写入点 `_applyContinuousHeight`，供滚动条变化
  // （_onScrollbarResized）、图片解码完成与无缝邻章挂载同步 `--fushi-continuous-height`。
  _syncContinuousHeight: function() {
    this._applyContinuousHeight(
        this._contH || C.dartPageHeight || window.innerHeight);
  },
  // 可视高度变了、而排版还没跟上时的唯一入口（ResizeObserver 触发）：字体 / 图片 / 无缝章
  // 晚到引出（或收起）水平滚动条，不跟着改高度竖排末行就被滚动条压住。
  //
  // 窗口本身变高变矮不归这里：那由宿主 50ms 防抖后调 updatePageSize，先在旧排版上采锚再
  // 改高度。这里若抢先改，正文按新高度重排而滚动位不变，宿主随后采到的已是错位后的位置，
  // 于是把错的位置滚回并落库。外框高度与上次宿主同步时一致、或已等于宿主报来的高度
  // （宿主先到、WebView 后变），才说明这次变化只剩滚动条。
  //
  // 改高度就是重排，走与 setChromeInsets 同一条重锚通道：此刻正文高度仍是旧值、版面没动，
  // 采到的锚有效。初次恢复没落地之前没有可采的位置，由 whenInitialRestoreSettled 推后。
  _onScrollbarResized: function() {
    var outer = window.innerHeight;
    if (outer !== this._contInnerH && Math.abs(outer - this._contH) > 1) return;
    this._contInnerH = outer;
    var root = document.documentElement;
    var next = this._visibleViewportHeight(this._contH) + 'px';
    if (root.style.getPropertyValue('--fushi-continuous-height') === next) return;
    var hold = this._reanchorPending === true ? null : this._holdGeometryAnchor();
    this._syncContinuousHeight();
    this._resetImageMaxVars();
    if (hold) this._queueHeldAnchorLanding(hold);
  },
  // ── 换排版时的阅读锚 ────────────────────────────────────────────────────────
  // 视口尺寸 / chrome 预留 / 滚动条让正文重排时，把「读到哪个字」留住，直到视口真的被移动过。
  // 每次重排都从当前视口重采的话，锚字所在行的行首会一轮比一轮靠前（开合侧板每轮退一行）。
  // landed / landedLayout = 上次落定后的滚动位与排版：此刻读到的与它一致就说明没人动过，锚仍有效；用户滚动、
  // 跳转、跟读都会改滚动位，锚随之作废，不需要各入口来通知。
  // scroll + layout = 采锚那一刻的排版与滚动位：排版恰好回到那一份时还原到原像素。
  _geometryHold: null,
  _viewportResizeWaiting: false,
  // 列全每个会让几何重锚发生的量：漏一个，只有它变了的那次重排就会被当成「没离开过采锚时的
  // 排版」，把旧像素写回新排版上。
  _geometryLayoutKey: function() {
    var style = document.documentElement.style;
    return [window.innerWidth, window.innerHeight, this._contW, this._contH].concat([
      '--chrome-top-inset', '--chrome-bottom-inset', '--chrome-left-inset', '--chrome-right-inset',
      '--fushi-continuous-height',
    ].map(function(name) { return style.getPropertyValue(name); }), R.imageBox.applied()).join('|');
  },
  _geometryHoldValid: function() {
    return !!this._geometryHold &&
        Math.abs(this._readContinuousScroll() - this._geometryHold.landed) <= 1;
  },
  _holdGeometryAnchor: function() {
    if (this._geometryHold && (this._viewportResizeWaiting || this._geometryHoldValid())) {
      return this._geometryHold;
    }
    this._geometryHold = null;
    var charOffset = this.getFirstVisibleCharOffset();
    if (charOffset < 0) return null;
    // TODO-1229：滚动位同时是 <=0 章首区二义时的保位依据（不弹回章顶前导）。
    var scroll = this._readContinuousScroll();
    this._geometryHold = {
      charOffset: charOffset, scroll: scroll, landed: scroll,
      layout: this._geometryLayoutKey(), reflowed: false
    };
    this._geometryHold.landedLayout = this._geometryHold.layout;
    return this._geometryHold;
  },
  _landHeldAnchor: function(hold) {
    // 宿主先报尺寸、WebView 后到位时，图片上限是按旧盒算的：按此刻的盒补上再落。
    this._resetImageMaxVars();
    this.scrollToCharOffset(hold.charOffset, undefined, hold.scroll);
    if (hold.layout !== null && hold.layout === this._geometryLayoutKey()) {
      // 排版回到采锚那一份：锚字已在首行，差的只是当时那一行露出了多少。
      var cs = getComputedStyle(document.body);
      var line = parseFloat(cs.lineHeight) || (parseFloat(cs.fontSize) || 16) * 2;
      if (Math.abs(this._readContinuousScroll() - hold.scroll) <= line * 2) {
        this._writeContinuousScroll(hold.scroll);
      }
    }
    hold.landed = this._readContinuousScroll();
    hold.landedLayout = this._geometryLayoutKey();
    hold.reflowed = true;
  },
  _queueHeldAnchorLanding: function(hold) {
    this._viewportResizeWaiting = false;
    this._setReanchorPending(true);
    var self = this;
    this._reanchorFrame(function() {
      try {
        self._landHeldAnchor(hold);
      } finally {
        self._setReanchorPending(false);
      }
    });
  },
  heldReadingAnchorCharOffset: function() {
    return this._geometryHoldValid() && this._geometryHold.reflowed
      ? this._geometryHold.charOffset : -1;
  },
  // 横排正文的行长跟着原生视口走（width: 100vw），WebView 一变宽窄正文就重排，不等宿主来报。
  // resize 事件排在同一帧的 scroll 事件与绘制之前：持着锚就当场落回去，中间不会画出错位的一帧，
  // 也不会把重排引起的滚动当成用户滚动。
  _onNativeViewportResized: function() {
    if (!this._geometryHold || this._reanchorPending === true) return;
    this._landHeldAnchor(this._geometryHold);
  },
  // 宿主要改正文区尺寸（侧板让位）：见分页 shell 同名方法。
  beginViewportResize: function() {
    if (this._reanchorPending === true) return this.heldReadingAnchorCharOffset();
    var hold = this._holdGeometryAnchor();
    if (!hold) return -1;
    this._viewportResizeWaiting = true;
    this._setReanchorPending(true);
    return hold.charOffset;
  },
  endViewportResize: function() {
    if (!this._viewportResizeWaiting) return;
    this._viewportResizeWaiting = false;
    this._setReanchorPending(false);
  },
  // 读取四边 chrome / 安全区 inset（px），供 scrollToChapterEnd / scrollToTarget
  // 把目标落进真实可视正文带而不是埋到顶栏 / 底栏 / 横屏刘海后面。
  _chromeInsets: function() {
    var root = document.documentElement;
    var cs = window.getComputedStyle ? window.getComputedStyle(root) : null;
    function read(prop) {
      var v = (cs && cs.getPropertyValue(prop)) ||
          (root && root.style ? root.style.getPropertyValue(prop) : '');
      var n = parseFloat(v);
      return Number.isFinite(n) && n > 0 ? n : 0;
    }
    return {
      top: read('--chrome-top-inset'),
      bottom: read('--chrome-bottom-inset'),
      left: read('--chrome-left-inset'),
      right: read('--chrome-right-inset')
    };
  },
  // 裸 scrollIntoView(block:'end') 对齐到物理视口边缘，底栏 / 竖排左侧安全区会压住
  // 末行 / 末列；按实际 inset 补滚出来。无缝邻章的章末跳转共用。
  _scrollEndClearOfInsets: function(last) {
    var insets = this._chromeInsets();
    var rect = last.getBoundingClientRect();
    if (this.isVertical()) {
      if (insets.left > 0 && rect.left < insets.left) {
        window.scrollBy({left: rect.left - insets.left, top: 0, behavior: 'instant'});
      }
      this._snapContinuousScroll();
      return;
    }
    var limit = window.innerHeight - insets.bottom;
    if (insets.bottom > 0 && rect.bottom > limit) {
      window.scrollBy({left: 0, top: rect.bottom - limit, behavior: 'instant'});
    }
    this._snapContinuousScroll();
  },

}, R.unpagedSemantics(), R.wholeDocumentSemantics(),
    R.sharedMethods(C), P.rubyGap(C), {
  scrollToChapterStart: function() {
    var root = document.scrollingElement || document.documentElement;
    window.scrollTo(0, 0);
    root.scrollTop = 0;
    root.scrollLeft = 0;
    document.documentElement.scrollTop = 0;
    document.documentElement.scrollLeft = 0;
    document.body.scrollTop = 0;
    document.body.scrollLeft = 0;
  },
  // TODO-1349：连续模式「章末」落点——把正文最后一个可见内容元素对齐到滚动轴末端。
  // 往前翻上一章走 restoreProgress(0.99)（章尾语义，与分页 contentLastPageScroll=maxScroll
  // 对称）。但 scrollToProgressContinuous 只走文本节点（findNodeAtProgress）：纯图片/封面章
  // 无文本节点 → 返 null → 不滚动 → 停在章首（=封面图），而非封面章节的最后部分（用户报
  // 「从目录往前翻会去到封面」的根因）。这里用最后一个可见内容元素 scrollIntoView(block:'end')：
  // block/inline 轴由 writing-mode 自动映射（横排 block=竖直落到内容底；竖排 vertical-rl
  // block=横向 RTL 落到最左列 = 章末），故横排/竖排统一，且天然含尾部插图。无可见内容元素时
  // 兜底滚到滚动轴物理末端（横排底、竖排 rl 最左）。
  scrollToChapterEnd: function() {
    var body = document.body;
    var last = body.lastElementChild;
    while (last) {
      var tag = last.tagName;
      var rect = last.getBoundingClientRect();
      var visible = rect.width > 0 || rect.height > 0;
      if (tag !== 'SCRIPT' && tag !== 'STYLE' && tag !== 'TEMPLATE' && visible) {
        break;
      }
      last = last.previousElementSibling;
    }
    if (last) {
      last.scrollIntoView({block: 'end', inline: 'nearest', behavior: 'instant'});
      this._scrollEndClearOfInsets(last);
    } else {
      this._writeContinuousScroll(this.isVertical() ? -1e9 : 1e9);
      this._snapContinuousScroll();
    }
  },
  // 连续模式滚动停在非物理像素位置时，合成层纹理采样触发双线性插值导致文字发虚
  // （dpr=1 时即整数 CSS px；dpr=1.25/1.5/2/2.75 时物理像素网格为 1/dpr CSS px，
  // 与 Chromium use-zoom-for-dsf 及 WebKit backing store 物理像素步进一致）。
  // 容差 0.05 物理像素吸收 Blink float32 读回误差（如 dpr=1.5 下 151/1.5 读回
  // 100.666664），保证已对齐坐标是不动点、不反复重写。
  _scrollPixelRatio: function() {
    var dpr = window.devicePixelRatio;
    return (typeof dpr === 'number' && Number.isFinite(dpr) && dpr > 0) ? dpr : 1;
  },
  _isScrollPixelAligned: function(pos) {
    if (typeof pos !== 'number' || !Number.isFinite(pos)) return true;
    var dpr = this._scrollPixelRatio();
    var phys = pos * dpr;
    return Math.abs(phys - Math.round(phys)) < 0.05;
  },
  _snapScrollPosition: function(pos) {
    if (typeof pos !== 'number' || !Number.isFinite(pos)) return pos;
    var dpr = this._scrollPixelRatio();
    var phys = pos * dpr;
    var nearest = Math.round(phys);
    if (Math.abs(phys - nearest) < 0.05) return pos === 0 ? 0 : pos;
    return nearest === 0 ? 0 : nearest / dpr;
  },
  _clearScrollPixelSnapTimer: function() {
    if (this._scrollSnapTimer) {
      if (typeof window.clearTimeout === 'function') window.clearTimeout(this._scrollSnapTimer);
      else if (typeof clearTimeout === 'function') clearTimeout(this._scrollSnapTimer);
      this._scrollSnapTimer = 0;
    }
  },
  _canAutoSnapScroll: function() {
    return this._reanchorPending !== true
      && !window.__fushiTextSelectDragActive
      && !this._continuousTouchActive
      && !this._continuousFlingActive
      && !this._continuousScrollbarDrag;
  },
  // 将当前实际滚动位对齐到物理像素网格。若四舍五入撞到小数滚动边界被浏览器 clamp
  // 回原位，改朝内容内侧（0 方向）收 1 个物理像素，保证停在物理像素上且绝不震荡。
  _snapContinuousScroll: function() {
    this._clearScrollPixelSnapTimer();
    var pos = this._readContinuousScroll();
    if (this._isScrollPixelAligned(pos)) {
      this._lastUnalignedSnapPos = null;
      return pos;
    }
    var target = this._snapScrollPosition(pos);
    this._writeContinuousScroll(target);
    var after = this._readContinuousScroll();
    if (!this._isScrollPixelAligned(after)) {
      var dpr = this._scrollPixelRatio();
      var inward = Math.trunc(pos * dpr);
      var fallback = inward === 0 ? 0 : inward / dpr;
      if (fallback !== target) {
        this._writeContinuousScroll(fallback);
        after = this._readContinuousScroll();
      }
    }
    this._lastUnalignedSnapPos = this._isScrollPixelAligned(after) ? null : after;
    // 同步推进视口快照，避免亚像素微调被随后到达的 scroll 事件误判成用户滚动
    // （不误清刚点出的查词选区，也不重复累进墨水屏翻屏距离）。
    this.__selectionViewportScroll = after;
    return after;
  },
  _scheduleScrollPixelSnap: function() {
    this._clearScrollPixelSnapTimer();
    var pos = this._readContinuousScroll();
    if (this._isScrollPixelAligned(pos)) {
      this._lastUnalignedSnapPos = null;
      return;
    }
    if (typeof this._lastUnalignedSnapPos === 'number' && pos === this._lastUnalignedSnapPos) return;
    if (!this._canAutoSnapScroll()) return;
    var st = typeof window.setTimeout === 'function'
      ? window.setTimeout
      : (typeof setTimeout === 'function' ? setTimeout : null);
    if (!st) return;
    var self = this;
    this._scrollSnapTimer = st(function() {
      self._scrollSnapTimer = 0;
      if (!self._canAutoSnapScroll()) return;
      self._snapContinuousScroll();
    }, 120);
  },
  // TODO-1229 (BUG-594 第 6 次复诉·续)：连续模式重锚保位读/写。连续无分页的
  // getScrollContext/getPagePosition（那是分页专属），滚动位就是内容轴 raw scroll：横排
  // 走 scrollTop、竖排走 window.scrollX（与 paginate 的轴判据同源）。重锚在 charOffset<=0
  // （章首区，fvco 二义）时用它保住用户当前滚动位，不弹回章顶前导。
  _readContinuousScroll: function() {
    var root = document.scrollingElement || document.documentElement;
    return this.isVertical() ? window.scrollX : root.scrollTop;
  },
  // 「真试滚」唯一原语：沿书写轴 window.scrollBy 一步（step 为已带书写方向符号的像素量），
  // 读实际位移。是否「移动了」只在这里判（after !== before，章中滚 1px 也算动；亚像素
  // 取整成零的首拍由调用方保底）——滚轮监听与 paginate 共用，不得各写一份阈值。
  tryScrollAlongAxis: function(step) {
    var before = this._readContinuousScroll();
    if (this.isVertical()) {
      window.scrollBy({left: step, top: 0, behavior: 'auto'});
    } else {
      window.scrollBy({left: 0, top: step, behavior: 'auto'});
    }
    var after = this._readContinuousScroll();
    return {before: before, after: after, moved: after !== before};
  },
  // 原生 / 转发 / 程序化滚动都按内容轴实际坐标判定；重复或子元素 scroll 不清选区。
  // 先更新快照，即使正在拖选也不把这次位移留到松手后再补清。
  _onContinuousViewportScroll: function() {
    var position = this._readContinuousScroll();
    var previous = this.__selectionViewportScroll;
    this.__selectionViewportScroll = position;
    // 视口被移走了：换排版的阅读锚作废（重排自己引起的滚动在落定前都挡在 _reanchorPending 里）。
    if (this._reanchorPending !== true && !this._geometryHoldValid()) this._geometryHold = null;
    if (typeof previous === 'number' && position !== previous) {
      this._clearSelectionOnViewportChange();
      this._noteEinkScroll(previous, position);
    }
    this._scheduleScrollPixelSnap();
  },
  // 墨水屏「每 N 页全刷」：连续模式没有「翻页」这个动作，按内容轴累计滚过的距离，
  // 每满一屏回传一次 onEinkScrollPage（Dart 计一页）。一次事件最多算一页：恢复 / 跳转
  // 这类大跳只是一次换屏，不是翻了几十页。恢复在飞期间的回传由 Dart 侧丢弃。
  _noteEinkScroll: function(previous, position) {
    var extent = this.isVertical() ? window.innerWidth : window.innerHeight;
    if (!(extent > 0)) return;
    this.__einkScrollAccum =
      (this.__einkScrollAccum || 0) + Math.abs(position - previous);
    if (this.__einkScrollAccum < extent) return;
    this._noteEinkPage();
  },
  // 回传一页（Dart `onEinkScrollPage` → 计数），并清零拖动累计。
  _noteEinkPage: function() {
    this.__einkScrollAccum = 0;
    window.fushiBridge.emit('onEinkScrollPage');
  },
  _writeContinuousScroll: function(pos) {
    var snapped = this._snapScrollPosition(pos);
    if (this.isVertical()) {
      if (typeof window.scrollTo === 'function') {
        window.scrollTo(snapped, 0);
      } else {
        (document.scrollingElement || document.documentElement).scrollLeft = snapped;
      }
    } else {
      var root = document.scrollingElement || document.documentElement;
      root.scrollTop = snapped;
      document.documentElement.scrollTop = snapped;
      document.body.scrollTop = snapped;
    }
  },
  // TODO-825：连续模式有声书逐句高亮跟随滚动用 behavior:'smooth' 平滑动画（用户要求恢复
  // 动画，禁止砍成 instant——见已撤的 TODO-803）。「滚动结束闪一下屏幕」的根因不是 smooth
  // 动画本身，而是这条**程序化跟随滚动没武装 settle 保护窗**：cue reveal 经 Dart
  // AudiobookBridge.highlight(reveal:true) 触发本函数，但当年只有 恢复/缩放/换样式 三条
  // reanchor commit 武装了 B-3 250ms settle 窗（eaa151581）→ smooth 动画落定那帧 scroll 回弹
  // 回 Dart 触发 _refreshProgress setState 重绘 + 可能命中 TODO-798 非自愿归零判据被反手二次
  // 滚动 = 闪屏。TODO-825 的根因修是在 Dart 跟随滚动调用点（audiobook.part.dart _onCueChanged
  // reveal 分支）开位置机的 settle 窗（ProgrammaticScrollIssued）覆盖这条平滑滚动的落定尾沿，从源头消除二次
  // 反弹——动画保留，闪烁靠 settle 窗治住。分页模式 reveal（scrollToRange）走另一路不受影响。
  scrollToTarget: function(target) {
    // BUG-2744：跟读 / 跨图 / 搜索揭示的目标替换恢复锚，迟到的图 load 后按它重对齐，
    // 而不是把视口拽回开章落点（与分页 scrollToRange 同一不变量）。
    this.registerImageLateAnchor({target: target});
    var rect = this.getRect(target);
    var margin = 0.15;
    var wm = window.getComputedStyle(document.body).writingMode;
    // 墨水屏模式（--fushi-reader-eink-mode: 1，由 ReaderContentStyles 的 eink 覆盖块
    // 注入）：跟随滚动退化为瞬时跳——慢刷新屏上 smooth 补间是一整段残影。普通模式
    // 保持 TODO-825 的 smooth（用户点名要动画，settle 窗治闪屏），零行为变化。
    var behavior = (window.getComputedStyle(document.documentElement)
      .getPropertyValue('--fushi-reader-eink-mode').trim() === '1') ? 'auto' : 'smooth';
    // BUG-2466：跨过一整个视口以上的「跟随」不是跟、是跳（重开书音频在几十页外 /
    // 跨章落地 / 手动 seek）——smooth 补间会连续多帧滚过中间所有页，settle 窗（250ms）
    // 关了之后每次 scroll 回传都把途中视口 arrive 进阅读账本，那些从没读过的页全部
    // 入账 = 字数虚增、字/时爆表。一个视口之内（逐句跟读翻到下一屏）仍走 behavior
    // 变量的 smooth（TODO-825 用户点名要的动画一根毛不动），只有跳才瞬时落地。
    var followBehavior = function(delta, viewport) {
      return Math.abs(delta) > viewport ? 'auto' : behavior;
    };
    var insets = this._chromeInsets();
    var dpr = (typeof window.devicePixelRatio === 'number' &&
      Number.isFinite(window.devicePixelRatio) && window.devicePixelRatio > 0)
      ? window.devicePixelRatio : 1;
    var snapDelta = function(cur, delta) {
      var base = (typeof cur === 'number' && Number.isFinite(cur)) ? cur : 0;
      var phys = (base + delta) * dpr;
      var nearest = Math.round(phys);
      if (Math.abs(phys - nearest) < 0.05) return delta;
      return (nearest === 0 ? 0 : nearest / dpr) - base;
    };
    if (wm.startsWith('vertical')) {
      var vw = window.innerWidth;
      var visibleW = Math.max(1, vw - insets.left - insets.right);
      var safeX = visibleW * margin;
      var leftSafe = insets.left + safeX;
      var rightSafe = vw - insets.right - safeX;
      if (rect.left >= leftSafe && rect.right <= rightSafe) return false;
      var dx = (wm === 'vertical-rl') ? rect.right - rightSafe : rect.left - leftSafe;
      var stepX = snapDelta(window.scrollX, dx);
      window.scrollBy({left: stepX, behavior: followBehavior(dx, vw)});
    } else {
      var vh = window.innerHeight;
      var visibleH = Math.max(1, vh - insets.top - insets.bottom);
      var safeY = visibleH * margin;
      var topSafe = insets.top + safeY;
      var bottomSafe = vh - insets.bottom - safeY;
      if (rect.top >= topSafe && rect.bottom <= bottomSafe) return false;
      var dy = rect.top - topSafe;
      var stepY = snapDelta(window.scrollY, dy);
      window.scrollBy({top: stepY, behavior: followBehavior(dy, vh)});
    }
    return true;
  },
  revealElement: function(element) {
    return this.scrollToTarget(element);
  },
  // BUG-3518：WebKit 上有声书当前句是 Range（不包裹）；getRect 对 Range 同样成立。
  revealRange: function(range) {
    return this.scrollToTarget(range.cloneRange());
  },
  // 有声书跟读揭示（反馈 tUJsiLpL9d 方案 B「整行对齐」，kadoki 的做法）：开关开着
  // （C.audiobookLineAlignFollow，可热更新）时整句在正文带内就不动；否则把句首所在行
  // （竖排 = 列）的行框起始边滚到正文起始边，起始侧不露半行。开关关 = 原来的 15% 边距跟随。
  revealAudioCue: function(key, target, targetRange, span) {
    if (C.audiobookLineAlignFollow === true && span) {
      var aligned = this._lineAlignAudioCue(span, targetRange || target);
      if (aligned !== null) return aligned;
    }
    return targetRange
      ? this.revealRange(targetRange)
      : !!(target && this.revealElement(target));
  },
  // 返回 true = 已滚、false = 整句已在带内不用滚、null = 量不到几何（调用方退回旧跟随）。
  // 「阅读坐标」d 沿阅读方向递增：横排 d = y，竖排 vertical-rl d = −x，vertical-lr d = x。
  _lineAlignAudioCue: function(span, startTarget) {
    var wm = window.getComputedStyle(document.body).writingMode || '';
    var vertical = wm.indexOf('vertical') === 0;
    var rl = wm.indexOf('vertical-rl') === 0;
    var toD = function(rect) {
      if (!vertical) return { s: rect.top, e: rect.bottom };
      return rl ? { s: -rect.right, e: -rect.left } : { s: rect.left, e: rect.right };
    };
    var rects = span.getClientRects();
    var minS = Infinity;
    var maxE = -Infinity;
    for (var i = 0; i < rects.length; i++) {
      if (!(rects[i].width > 0 && rects[i].height > 0)) continue;
      var d = toD(rects[i]);
      if (d.s < minS) minS = d.s;
      if (d.e > maxE) maxE = d.e;
    }
    if (minS === Infinity) return null;
    var cs = window.getComputedStyle(document.body);
    var vw = window.innerWidth;
    var vh = window.innerHeight;
    var bandStart;
    var bandEnd;
    if (!vertical) {
      bandStart = parseFloat(cs.paddingTop) || 0;
      bandEnd = vh - (parseFloat(cs.paddingBottom) || 0);
    } else if (rl) {
      bandStart = -(vw - (parseFloat(cs.paddingRight) || 0));
      bandEnd = -(parseFloat(cs.paddingLeft) || 0);
    } else {
      bandStart = parseFloat(cs.paddingLeft) || 0;
      bandEnd = vw - (parseFloat(cs.paddingRight) || 0);
    }
    if (bandEnd <= bandStart) return null;
    // BUG-2744：跟读目标替换恢复锚（与 scrollToTarget 同一不变量：不滚也登记，迟到的图
    // load 后按当前句重对齐，而不是按上一次滚动时的旧句）。
    if (startTarget) this.registerImageLateAnchor({target: startTarget});
    if (minS >= bandStart && maxE <= bandEnd) return false;
    // 句首所在行的行框起始边 = 首字字形盒起始边 − 半行距（行高 − 字形高）/2。注音落在
    // 行距里，所以对齐行框起始边就把注音一并留在屏内。
    var chars = this.audioCueChars(span);
    var firstRect = chars.length ? this.audioCueCharRect(chars[0]) : null;
    var lineStart = minS;
    if (firstRect) {
      var fd = toD(firstRect);
      var glyph = fd.e - fd.s;
      var host = chars[0][0].parentElement || document.body;
      var lh = parseFloat(window.getComputedStyle(host).lineHeight);
      var halfLeading = lh > glyph ? (lh - glyph) / 2 : 0;
      lineStart = fd.s - halfLeading;
    }
    var delta = lineStart - bandStart;
    if (Math.abs(delta) < 1) return false;
    // 墨水屏瞬时跳；跨过一整屏以上是「跳」不是「跟」，也瞬时落地（BUG-2466 同口径），
    // 其余平滑滚（TODO-825）。
    var eink = window.getComputedStyle(document.documentElement)
      .getPropertyValue('--fushi-reader-eink-mode').trim() === '1';
    var viewport = vertical ? vw : vh;
    var behavior = (eink || Math.abs(delta) > viewport) ? 'auto' : 'smooth';
    var cur = this._readContinuousScroll();
    var signed = !vertical ? delta : (rl ? -delta : delta);
    var step = this._snapScrollPosition(cur + signed) - cur;
    if (!vertical) {
      window.scrollBy({top: step, behavior: behavior});
    } else {
      window.scrollBy({left: step, behavior: behavior});
    }
    return true;
  },
  // ── 宿主契约：连续 mode 的输入策略（R.INTERFACE） ──
  // 视口是原生滚动容器：横滑 / 鼠标拖动不翻页（BUG-239，到边界由 onBoundarySwipe 跨章），
  // 滚轮与鼠标拖动平移沿书写轴原生滚动；触摸走 pointer 拖动状态机（TODO-553）。
  swipeTurnsPage: function() { return false; },
  viewportScrollsNatively: function() { return true; },
  touchDrivesPointerPan: function() { return true; },
  // 原生滚动：内容轴变化时清选区（下方 document scroll 监听转进来）。
  noteViewportScroll: function() {
    this._onContinuousViewportScroll();
  },
  // BUG-2748：原生滚动的输入意图（滚轮 / 触摸 / 滚动条 / 方向键）放弃迟到图片锚与恢复锚。
  noteNativeScrollIntent: function() {
    this.noteUserScroll();
  },
  // 连续 mode 的持锚按滚动位自证有效（_geometryHoldValid），不靠各入口通知作废。
  _invalidateGeometryReanchor: function() {},
  revealNode: function(node) {
    this.revealElement(node);
    return true;
  },
  // 迟到图片锚的三种落法（core 的 reapplyImageLateAnchor 按锚类型分派到这里）。
  _alignLateAnchorTarget: function(target) {
    this.scrollToTarget(target);
  },
  _alignLateAnchorCharOffset: function(charOffset, endCharOffset) {
    this.scrollToCharOffset(charOffset, endCharOffset);
  },
  _alignLateAnchorProgress: function(progress) {
    if (progress >= 0.99) this.scrollToChapterEnd();
    else if (progress <= 0) this.scrollToChapterStart();
    else this.scrollToProgressContinuous(progress);
    return true;
  },
  // TODO-736 A-2：getFirstVisibleCharOffset 的兜底。caretRangeFromPoint 在竖排 / ruby /
  // 图片页 / 视口首边落在折叠盒时返 null → 退化成 -1（落库丢精确锚）。这里返「视口首边之前
  // 的可数字数」= 首个可见字符的绝对字符偏移（与 scrollToCharOffset 同一字符坐标系，逆运算），
  // 不依赖 caret 几何。BUG-2903：走章内文本索引二分，不全章 walk。
  firstVisibleCharOffsetByScan: function() {
    return this._charsBeforeEdge(this.isVertical());
  },
  chapterCharTotal: function() {
    return this._textIndex().total;
  },
  // 文本节点相对视口边的位置：-1 整段在边之前 / 0 跨边 / 1 整段在边之后 / null 无几何。
  // 判据与 countCharsBeforeViewport 的两个早返回逐条同口径（横排沿 top/bottom、竖排
  // vertical-rl 沿 left/right，「之前」在右侧）。
  _textNodeEdgeSide: function(node, vertical, edge) {
    var range = document.createRange();
    range.selectNodeContents(node);
    var rects = range.getClientRects();
    var minStart = Infinity;
    var maxEnd = -Infinity;
    for (var i = 0; i < rects.length; i++) {
      var rect = rects[i];
      if (rect.width <= 0 || rect.height <= 0) continue;
      var start = vertical ? rect.left : rect.top;
      var end = vertical ? rect.right : rect.bottom;
      if (start < minStart) minStart = start;
      if (end > maxEnd) maxEnd = end;
    }
    if (minStart === Infinity) return null;
    if (vertical) {
      if (minStart >= edge) return -1;
      if (maxEnd <= edge) return 1;
    } else {
      if (maxEnd <= edge) return -1;
      if (minStart >= edge) return 1;
    }
    return 0;
  },
  // 视口边（edge 缺省 = 首边，与 countCharsBeforeViewport 同语义）之前的可匹配字符数。
  // 连续模式单栏顺排，文本节点沿书写轴单调：二分出第一个不整段在边之前的节点 k，
  // 结果 = starts[k] + 从 k 起逐个跨边节点的局部计数，遇到整段在边之后即止。每次只
  // 量 O(log n) 个节点的几何，取代逐节点全章累加。无几何的节点（display:none 等）
  // 借其后最近一个有几何的节点判边。
  _charsBeforeEdge: function(vertical, edge) {
    var index = this._textIndex();
    var nodes = index.nodes;
    var n = nodes.length;
    if (n === 0) return 0;
    var probeEdge = edge === undefined ? (vertical ? window.innerWidth : 0) : edge;
    var lo = 0;
    var hi = n;
    while (lo < hi) {
      var mid = (lo + hi) >> 1;
      var j = mid;
      var side = null;
      while (j < hi && (side = this._textNodeEdgeSide(nodes[j], vertical, probeEdge)) === null) j++;
      if (side === null || side >= 0) hi = mid;
      else lo = j + 1;
    }
    if (lo >= n) return index.total;
    var explored = index.starts[lo];
    for (var k = lo; k < n; k++) {
      var kSide = this._textNodeEdgeSide(nodes[k], vertical, probeEdge);
      if (kSide === null) continue;
      if (kSide > 0) break;
      explored += this.countCharsBeforeViewport(nodes[k], vertical, edge);
    }
    return explored;
  },
  calculateProgress: function() {
    // TODO-736 A-1：字符级进度（对齐安卓 reader-continuous.js calculateProgress:529-541）。
    // 分子是「已滚出视口首边的可匹配字符数」（跨视口的长节点按字计，不整节点跳变），
    // 分母是 countChars 总可匹配字符；createWalker 排除 rt/rp，分子分母同套。
    // BUG-2903：两者都走章内文本索引 + 二分，不再逐帧全章 walk。
    var total = this._textIndex().total;
    if (total <= 0) return 0;
    return this._charsBeforeEdge(this.isVertical()) / total;
  },
  // 文档内换章计数与边界换章的认领（反馈 R7k887yaJI 重开：慢拖跨一章落到下下章）。
  // 连续 shell 自己从不在文档内换章，所以默认计数恒 0、从不认领——换章一律交 Dart 整章
  // 重载。章节无缝衔接模块（reader_seamless_chapters_script.dart）装饰这两个方法，成为
  // 文档内换章的唯一所有者。三条「滚到尽头就换章」的通道（触摸边界拉动、滚轮试滚、
  // 按键 paginate 的 limit）发起换章前都先问 claimBoundaryTurn。
  chapterTurnEpoch: function() { return 0; },
  claimBoundaryTurn: function(direction) { return false; },
  // BUG-1241：连续模式同样以视口首字符算 progress，物理滚到底时分数仍可能小于 1。
  // 横排读 scrollTop；竖排 WebView 在 vertical-rl 下 scrollX 为负，因此用绝对位移
  // 与物理最大滚动量比较。
  isAtEnd: function() {
    var root = document.scrollingElement || document.documentElement;
    if (this.isVertical()) {
      var maxX = Math.max(0, root.scrollWidth - root.clientWidth);
      return Math.abs(window.scrollX || root.scrollLeft || 0) >= maxX - 1;
    }
    var maxY = Math.max(0, root.scrollHeight - root.clientHeight);
    return root.scrollTop >= maxY - 1;
  },
  // 连续模式当前视口可见字符区间的终点（半开 end，章内学习单位偏移；口径与
  // calculateProgress 分子同源）。一次 walk 用 countCharsBeforeViewport 传视口**末边**
  // （横排 window.innerHeight / 竖排 0）求「末边之前的字数」；物理到底（isAtEnd）时
  // end = 章总字数。BUG-2903：同走章内文本索引 + 二分。
  getLastVisibleCharOffset: function() {
    var total = this._textIndex().total;
    if (total <= 0) return -1;
    if (this.isAtEnd()) return total;
    var vertical = this.isVertical();
    return this._charsBeforeEdge(vertical, vertical ? 0 : window.innerHeight);
  },
  // 连续模式恢复落点 settle：等一帧让恢复滚动落定后通知 Dart。
  //
  // TODO-perf（跨章）：旧实现是两层嵌套 setTimeout(16)，而且**两层里都不做任何事**，
  // 纯粹空等 32ms 再通知（分页版第一层至少还重设落点）。这里收敛成单层 16ms，与同
  // shell 的章首/章末分支（`单层 16ms + 重发滚动后立即通知`）时序一致。
  _settleAndNotify: function() {
    var self = this;
    setTimeout(this._restoreCallback(function() { self.notifyRestoreComplete(); }), 16);
  },
  restoreProgress: async function(progress) {
    await document.fonts.ready;
    var self = this;
    // 新的恢复覆盖上一次的精确恢复锚：progress 落点没有字符锚，begin 走采样。
    this._setRestoreCharAnchor(null);
    if (progress <= 0) {
      // BUG-1140 第二轮：章首也登记。内容向下增长不移动 scroll 0，重锚
      // scrollToChapterStart 幂等；但章首之前若有前导插图（合并注入 / 封面），图 load
      // 后正文整体下移，不重锚就会停在图与正文之间的错位。
      this.registerImageLateAnchor({progress: 0});
      this.scrollToChapterStart();
      setTimeout(this._restoreCallback(function() {
        self.scrollToChapterStart();
        self.notifyRestoreComplete();
      }), 16);
      return;
    }
    // TODO-1349：progress>=0.99 = 章末（往前翻到上一章的落点），与分页版
    // scrollToProgressPaged 的 `progress>=0.99 → contentLastPageScroll` 对称。走
    // scrollToChapterEnd 落到正文末端（含纯图片/封面章、尾部插图），不再因
    // scrollToProgressContinuous 只走文本节点而在图片章停回章首（封面）。双发一次
    // 再确认对齐（防恢复后自发 reflow 把落点冲回，与 scrollToChapterStart 同构）。
    if (progress >= 0.99) {
      // 登记章末重锚资格：尾图若迟到，load 后由 _sharedInitImages 的 load 回调重锚
      // scrollToChapterEnd（连续分支）落到含尾图的真实章末。
      this.registerImageLateAnchor({progress: progress});
      this.scrollToChapterEnd();
      setTimeout(this._restoreCallback(function() {
        self.scrollToChapterEnd();
        self.notifyRestoreComplete();
      }), 16);
      return;
    }
    // BUG-1140 第二轮：中段 progress 同样登记（理由见分页版 restoreProgress 长注释）。
    this.registerImageLateAnchor({progress: progress});
    this.scrollToProgressContinuous(progress);
    this._settleAndNotify();
  },
  scrollToProgressContinuous: function(progress) {
    var targetNode = this.findNodeAtProgress(progress);
    if (targetNode && targetNode.parentElement) {
      targetNode.parentElement.scrollIntoView({
        block: progress >= 0.999999 ? 'end' : 'start',
        inline: 'nearest',
        behavior: 'instant'
      });
      this._snapContinuousScroll();
    }
  },
  // fragment 落点的纯几何对齐（jumpToFragment 与迟到图片重锚共用），见分页版同名方法。
  alignToFragmentTarget: function(fragment) {
    var rawFragment = (fragment || '').trim();
    var target = rawFragment && (document.getElementById(rawFragment) || document.getElementsByName(rawFragment)[0]);
    if (!target) return false;
    target.scrollIntoView();
    this._snapContinuousScroll();
    return true;
  },
  jumpToFragment: async function(fragment) {
    await document.fonts.ready;
    this._setRestoreCharAnchor(null);
    if (!this.alignToFragmentTarget(fragment)) {
      this.clearImageLateAnchor();
      this.notifyRestoreComplete();
      return false;
    }
    this.registerImageLateAnchor({fragment: fragment});
    this._settleAndNotify();
    return true;
  },
  paginate: function(direction) {
    // TODO-1349（续）：用户翻页即放弃 late-load 重锚资格（镜像分页 paginate），
    // 避免图 load 回调把用户已翻走的位置拽回恢复锚。
    this.clearImageLateAnchor();
    this._setRestoreCharAnchor(null);
    var vertical = this.isVertical();
    // BUG-6959：首字从正文内边距内探测。若只按物理视口的 90% 翻，
    // 上一屏末尾露出的半行可能已经越过下一屏的首字，两个区间都没覆盖它。
    // padding 已含安全区和工具栏。保留原步长上限，同时让正文带至少重叠
    // 一行（竖排一列）；不足两行的小窗最多留一半，保证还能前进。
    var cs = window.getComputedStyle(document.body);
    var extent = vertical ? window.innerWidth : window.innerHeight;
    var leading = parseFloat(vertical ? cs.paddingRight : cs.paddingTop) || 0;
    var trailing = parseFloat(vertical ? cs.paddingLeft : cs.paddingBottom) || 0;
    var band = Math.max(1, extent - leading - trailing);
    var line = parseFloat(cs.lineHeight) || parseFloat(cs.fontSize) || 0;
    var stepLimit = band - Math.min(line, band / 2);
    var amount = Math.max(1, Math.floor(Math.min(extent * 0.9, stepLimit)));
    var forwardSign = vertical && cs.writingMode === 'vertical-rl' ? -1 : 1;
    var step = amount * (direction === "forward" ? forwardSign : -forwardSign);
    var tried = this.tryScrollAlongAxis(step);
    var moved = tried.moved;
    var after = moved ? this._snapContinuousScroll() : tried.after;
    // scroll 事件稍后送达时不再重复清理（其间用户可能已经重新选词）。
    this.__selectionViewportScroll = after;
    if (moved) this._clearSelectionOnViewportChange(true);
    // 墨水屏「每 N 页全刷」：点击区 / 音量键 / 键盘 / 手柄 / 翻页按钮的一步翻页就是
    // 一页。上面已把快照推进到 after，稍后到达的 scroll 事件不会再进 _noteEinkScroll，
    // 所以这里直接计一页并清掉拖动累计（不与半屏拖动叠成两页）。
    if (moved) this._noteEinkPage();
    if (moved) return "scrolled";
    // 滚到文档尽头：文档内换章的所有者（无缝衔接）认领了就由它换章，不再回 limit 让
    // Dart 从（可能已经换过的）章号再跨一章。认领后视口已对齐到新章，按「滚动了」回报。
    return this.claimBoundaryTurn(direction) ? "scrolled" : "limit";
  },
  getFirstVisibleCharOffset: function() {
    var vertical = this.isVertical();
    var cs = getComputedStyle(document.body);
    var pt = parseFloat(cs.paddingTop) || 0;
    var pl = parseFloat(cs.paddingLeft) || 0;
    var pr = parseFloat(cs.paddingRight) || 0;
    var x = vertical ? (window.innerWidth - pr - 2) : (pl + 2);
    var y = pt + 2;
    var range = document.caretRangeFromPoint(x, y);
    // TODO-736 A-2：caretRangeFromPoint 在竖排 / ruby / 图片页 / 折叠盒落点返 null →
    // 旧实现返 -1，落库丢精确字符锚、退化成章节粒度分数（退出再进/重锚回章首附近）。
    // 改走 firstVisibleCharOffsetByScan 全文累加兜底（无 caret 几何依赖，同字符坐标系）。
    if (!range || !range.startContainer) return this.firstVisibleCharOffsetByScan();
    var target = range.startContainer;
    if (target.nodeType !== Node.TEXT_NODE) {
      var walker = this.createWalker(target);
      target = walker.nextNode();
      if (!target) return this.firstVisibleCharOffsetByScan();
    }
    var baseOffset = this.nodeStartOffsets.get(target);
    if (baseOffset === undefined) {
      this.buildNodeOffsets();
      baseOffset = this.nodeStartOffsets.get(target);
      if (baseOffset === undefined) return this.firstVisibleCharOffsetByScan();
    }
    var localChars = 0;
    var text = target.textContent;
    var limit = Math.min(range.startOffset, text.length);
    for (var i = 0; i < limit; i++) {
      var cp = text.codePointAt(i);
      if (window.fushiStudyUnits.isUnitEnd(text, i)) localChars++;
      if (cp > 0xFFFF) i++;
    }
    return baseOffset + localChars;
  },
  // BUG-162: 连续模式按 section 内绝对字符偏移定位（连续滚动语义：把目标字符滚到
  // 视口首边）。抽自原 setChromeInsets 内联体，供 setChromeInsets 重锚与退出再进
  // 恢复共用（DRY）。
  // BUG-461：把章内绝对可匹配字符索引解析成一个塌缩到该字符起始边的 collapsed range。
  // 抽自 scrollToCharOffset 内联体，供「句首锚」与「句尾锚」共用（DRY），返回 null 表示
  // 该偏移落在正文之外（解析失败）。
  // [afterPreviousUnit]（句尾锚用）：句尾偏移是**开区间**终点（句首 + 句长），塌缩到第
  // charOffset 个单元结束之后（即句子最后一个单元之后、句末「。」之前），而不是下一句的
  // 首字——后者可能已换到下一行。省略时（句首锚）塌缩到目标单元首码点（BUG-3651）。
  collapsedRangeAtCharOffset: function(charOffset, afterPreviousUnit) {
    var located = this.textNodeAtCharOffset(charOffset);
    if (!located) return null;
    var targetNode = located.node;
    var remaining = located.remaining;
    var text = targetNode.textContent;
    var textOffset;
    if (afterPreviousUnit) {
      textOffset = 0;
      var charIdx = 0;
      for (var i = 0; i < text.length && charIdx < remaining; i++) {
        var cp = text.codePointAt(i);
        if (window.fushiStudyUnits.isUnitEnd(text, i)) charIdx++;
        if (cp > 0xFFFF) i++;
        textOffset = i + 1;
      }
    } else {
      // BUG-3651：塌缩到目标单元的首码点，不停在它前面的句读 / 空白分隔符上。
      textOffset = window.fushiStudyUnits.unitStartOffset(text, remaining);
    }
    var range = document.createRange();
    range.setStart(targetNode, Math.min(textOffset, text.length));
    range.collapse(true);
    return range;
  },
  // BUG-461：连续模式按章内绝对字符偏移定位（连续滚动语义：把目标字符滚到视口首边）。
  // [endCharOffset]（可选）= 收藏句句尾的绝对字符偏移：传入时把跳转目标当作字符区间
  // [charOffset, endCharOffset]，先把句首贴内容顶，若句尾溢出可见区底沿且整句放得下，
  // 多滚把句尾拉进可见区底沿（continuousFavoriteJumpScrollForTesting 的 JS 实现，整句完整
  // 可见、不被阅读底栏切尾）。不传 endCharOffset（setChromeInsets / 缩放 / 换样式重锚）
  // 时行为与旧版完全一致（句首贴顶，单点锚）。
  scrollToCharOffset: function(charOffset, endCharOffset, hintScroll) {
    // TODO-1229 (BUG-594 第 6 次复诉)：charOffset<=0 == 章节绝对起点区（fvco 归 0）。本函数只走
    // 文本节点（collapsedRangeAtCharOffset→createWalker=SHOW_TEXT），charOffset 0 的 range 落
    // 在**首个文本字符**——若本章以扉页插图开篇，该字符在插图之后，滚到它会跳过前导插图。
    // setChromeInsets / 缩放(commitUiScaleReanchor) / 换样式(commitStyleReanchor) 三条重锚都以
    // getFirstVisibleCharOffset()==0 裸调本函数（restoreToCharOffset 的 <=0 守卫只拦 restore 入口、
    // 拦不到这些 reanchor）→ 初始 restore 落插图页后被它们二次跳到首文本（残留第二跳）。
    //
    // 续修：fvco==0 二义——「用户在章顶前导插图」与「用户在首文本页（char0 正在视口首边）」都
    // 报 0，唯有重锚前采到的滚动位 hintScroll 能判开。裸 scrollToChapterStart 修好了「章顶被弹到
    // 首文本」却把「停在首文本页」的用户弹回章顶前导（headless continuous firstTextPage 守卫）。
    // 故 <=0 时：有正 hint（用户已滚离章顶）→ 保住当前滚动位（重锚只该保位、不移动用户，与分页
    // 版「<=0 保住当前页」同构）；hint 缺席/<=0（章顶前导页 or Dart 直接 scrollToCharOffset(0) 求
    // 章首）→ scrollToChapterStart 滚到顶（含前导图，与 restoreProgress(0) 语义一致）。charOffset>0
    // 精确锚（含收藏句区间 endCharOffset）不变。
    if (charOffset <= 0) {
      // TODO-1308 问题②（BUG-696 根因③）：连续滚动位横排是 scrollTop（>=0），竖排是
      // window.scrollX（vertical-rl 滚离章顶后为**负**，见 _readContinuousScroll /
      // scrollToChapterEnd 的 -1e9）。旧判据 hintScroll > 0 在竖排永假 → TODO-1229 的
      // 「保住当前滚动位」分支在竖排是死代码：任何重锚（setChromeInsets / 缩放 /
      // 换样式）一旦把 fvco 采成 0 就 scrollToChapterStart 把用户钉回章首。轴向归一：
      // 非零即「已滚离章顶」（两轴章顶都是 0），_writeContinuousScroll 原样写回带号位。
      if (typeof hintScroll === 'number' && Math.abs(hintScroll) > 0) {
        this._writeContinuousScroll(hintScroll);
      } else {
        this.scrollToChapterStart();
      }
      return;
    }
    var startRange = this.collapsedRangeAtCharOffset(charOffset);
    if (!startRange) return;
    // BUG-3431：对齐的是目标字自己的字形盒，不是塌缩光标（软换行处光标归上一列末）。
    var rect = this.characterGlyphRect(startRange) ||
        this.characterAnchorRect(startRange);
    if (!rect) return;
    var vertical = this.isVertical();
    var root = document.scrollingElement || document.documentElement;
    var cs = getComputedStyle(document.body);
    if (vertical) {
      var pr = parseFloat(cs.paddingRight) || 0;
      var targetX = window.innerWidth - pr;
      // Align the glyph's right edge with the content band. Aligning its left
      // edge puts the whole glyph outside the viewport after expanding a caret.
      var startScrollV = this._snapScrollPosition(root.scrollLeft + (rect.right - targetX));
      // 竖排可见区在内容宽度轴（chrome-* inset 仍是顶/底 padding 与本轴正交），无「句尾被
      // 底栏切」语义 → 句首贴右沿即可（与旧版一致）。
      root.scrollLeft = startScrollV;
      return;
    }
    var pt = parseFloat(cs.paddingTop) || 0;
    // 句尾区间锚（BUG-461）：仅横排、且调用方给了句尾偏移时启用。
    if (typeof endCharOffset === 'number' && endCharOffset > charOffset) {
      var endRange = this.collapsedRangeAtCharOffset(endCharOffset, true);
      var endRect = endRange ? this.characterAnchorRect(endRange) : null;
      if (endRect) {
        var lineH = parseFloat(cs.lineHeight);
        if (!(lineH > 0)) lineH = (parseFloat(cs.fontSize) || 16) * 1.5;
        // 句尾远边 = 句尾字符底边（含其所在行高），相对句首起始边的尺寸。
        var sentenceExtent = (endRect.top + lineH) - rect.top;
        var rootStyle = getComputedStyle(document.documentElement);
        var topInset = parseFloat(
          rootStyle.getPropertyValue('--chrome-top-inset')) || 0;
        var bottomInset = parseFloat(
          rootStyle.getPropertyValue('--chrome-bottom-inset')) || 0;
        var vh = window.innerHeight;
        var bandTop = topInset;
        var bandBottom = vh - bottomInset;
        var band = bandBottom - bandTop;
        var startAligned = root.scrollTop + (rect.top - pt);
        if (sentenceExtent > 0 && band > 0 && sentenceExtent <= band) {
          var sentenceBottomInViewport = pt + sentenceExtent;
          var overflow = sentenceBottomInViewport - bandBottom;
          if (overflow < 0) overflow = 0;
          var target = startAligned + overflow;
          root.scrollTop = this._snapScrollPosition(target < 0 ? 0 : target);
          return;
        }
        root.scrollTop = this._snapScrollPosition(startAligned < 0 ? 0 : startAligned);
        return;
      }
    }
    root.scrollTop = this._snapScrollPosition(root.scrollTop + (rect.top - pt));
  },
  // BUG-162: 退出再进的精确恢复（连续）。charOffset<0（旧存档）回退章首；调用方在
  // initialCharOffset<0 时改走 restoreProgress（分数）。BUG-461：endCharOffset（可选）=
  // 收藏句句尾偏移，透传给 scrollToCharOffset 做整句区间对齐（不传则单点句首锚）。
  restoreToCharOffset: async function(charOffset, endCharOffset) {
    await document.fonts.ready;
    // TODO-1229 (BUG-594)：charOffset 0 == 章首（0 字已读）。连续模式章首插图同理不得越过，
    // scrollToChapterStart 滚到顶（含前导图），与 restoreProgress 章首语义一致。>0 走精确锚不变。
    if (charOffset <= 0) {
      this.scrollToChapterStart();
      this.registerImageLateAnchor({progress: 0});
      this._setRestoreCharAnchor(null);
    } else {
      // BUG-492 (TODO-1053 Bug A) 越界兜底：护住旧脏收藏记录。写入端曾把某句错记成
      // 相邻章 sectionIndex（_currentChapter 漂移），恢复端忠实加载该错章 DOM 后，本 charOffset
      // 是「另一章」的绝对偏移，在当前（错）章内可能超出本章可匹配字符总数 →
      // collapsedRangeAtCharOffset 返 null → scrollToCharOffset 静默 return，视口停在恢复瞬态
      // 位置（章首附近的 reflow 落点）→ 用户看不到收藏句、且无任何提示。改为越界即回退章首
      // （确定性落点），比静默停错位可诊断。锚在范围内（含新写入 / 已修数据）走精确对齐，行为不变。
      if (!this.charOffsetInRange(charOffset)) {
        this.scrollToChapterStart();
        this.registerImageLateAnchor({progress: 0});
        this._setRestoreCharAnchor(null);
      } else {
        this.scrollToCharOffset(charOffset, endCharOffset);
        // BUG-1140 第二轮：精确字符锚登记重锚资格（理由见分页版 restoreToCharOffset）。
        this.registerImageLateAnchor(
            {charOffset: charOffset, endCharOffset: endCharOffset});
        // BUG-2744 审查：恢复锚另存一份给 beginRestoreReanchor（见 _setRestoreCharAnchor）。
        this._setRestoreCharAnchor(charOffset, endCharOffset);
      }
    }
    this._settleAndNotify();
  },
  setChromeInsets: function(topPx, bottomPx, leftPx, rightPx) {
    // BUG-2652：同分页版——无变化不采样、不重锚（见 _chromeInsetsUnchanged）。
    if (this._chromeInsetsUnchanged(topPx, bottomPx, leftPx, rightPx)) return;
    // See the paginated setChromeInsets: re-anchoring is serialised through the
    // shared _reanchorPending flag so a transiently reset scrollTop (from a
    // previous inset/size change's relayout) is never sampled as the chapter
    // start. The rAF clears the flag in a finally{} so an early return from a
    // failed node lookup can never leave the flag stuck. (HBK-REG-004)
    var hold = this._reanchorPending === true ? null : this._holdGeometryAnchor();
    window.__fushiReaderGeometry.chromeInsets(topPx, bottomPx, leftPx, rightPx);
    // Same as the paginated shell: the insets are part of the body padding, so
    // the image max box must be re-derived from the new content box.
    this._resetImageMaxVars();
    if (hold) this._queueHeldAnchorLanding(hold);
  },
  // TODO-693: appUiScale（整体界面缩放）变化时，连续模式的阅读位置只是裸 window.scrollY，
  // 没有分页模式的 registerSnapScroll/lockRootViewport 保护。FushiAppUiScale 用新 s 重建
  // 两层 FittedBox/SizedBox → WebView 平台视图 box.size 过渡帧抖动 → 击穿 SetSizeDedup →
  // native put_Bounds → WebView2 reflow 把 document scrollY 瞬时归 0，归零后无任何机制拉回，
  // 于是被章内 scroll 回传通道当作真实滚动落库 progress≈0 → 弹回章节开头。
  //
  // 修复镜像 setChromeInsets 的 _reanchorPending 串行契约，但拆成 Dart 编排的两阶段：缩放是
  // FittedBox 逐帧过渡，box.size 要等过渡帧 settle 才稳定，单个 rAF 不保证捕捉到稳定帧，故由
  // Dart 在缩放重建那一帧同步采样锚 + 置旗（挡住 reflow 自发的归零 scroll 经 onReaderScroll
  // 污染落库），再在 postFrame settle 后提交滚动。两阶段共用同一个 _reanchorPending（与
  // setChromeInsets/updatePageSize/reanchorAfterStyleChange 同一串行旗，HBK-REG-004）。
  beginUiScaleReanchor: function() {
    // 已有重锚在飞（setChromeInsets/updatePageSize 等）→ 让既有序列接管，本次不重复采样，
    // 返回 -1 让 Dart 跳过提交（_uiScaleReanchorOffset 不被本次覆盖）。
    if (this._reanchorPending === true) return -1;
    var charOffset = this.getFirstVisibleCharOffset();
    if (charOffset < 0) return -1;
    this._setReanchorPending(true);
    this._uiScaleReanchorOffset = charOffset;
    // TODO-1229：暂存重锚前滚动位，commit 时用作 <=0 章首区保位 hint。
    this._uiScaleReanchorScroll = this._readContinuousScroll();
    return charOffset;
  },
  // BUG-2652：恢复完成重锚（TODO-718，Dart `_reanchorContinuousAfterRestore`）的锚取
  // **恢复自己的语义锚**，不再现场采样视口。恢复刚写下滚动的头几帧，视口还没落定：
  // iOS 上同一个 WKWebView 原地换章（书内切滚动/分页等结构性重载）后，原生侧会让
  // scrollX/scrollY 瞬时读成 0（Mac 模拟器实测：写入 -1047 后 +16ms 读到 0、约 40ms 后
  // 滚动树里仍是 -1047，这之间没有任何 JS 写入）。此刻 getFirstVisibleCharOffset 采到章首，
  // commit 就 scrollToChapterStart——位置被永久钉回章首并落库，而新开书（全新
  // WebView）没有这个瞬时态，所以只在「书内切换」时坏、退出重进又好。
  // 恢复锚是 restoreToCharOffset 另存的 __restoreCharOffset（_setRestoreCharAnchor），**不是**
  // 迟到图片锚：后者会被跟读揭示替换，而播放中恢复完成时揭示先于本入口执行（BUG-2744 审查）。
  // 恢复落地到用户首次翻页之间有效，此刻用户还碰不到正文；只有精确字符锚能这样取，
  // progress / fragment 恢复仍走采样。
  beginRestoreReanchor: function() {
    var co = this.__restoreCharOffset;
    if (typeof co !== 'number' || co <= 0) return this.beginUiScaleReanchor();
    if (this._reanchorPending === true) return -1;
    this._setReanchorPending(true);
    this._uiScaleReanchorOffset = co;
    this._uiScaleReanchorEnd = this.__restoreCharOffsetEnd;
    this._uiScaleReanchorScroll = this._readContinuousScroll();
    return co;
  },
  commitUiScaleReanchor: function() {
    // beginUiScaleReanchor 必须先成功置旗 + 暂存锚；否则（旗未由本入口置/锚无效）整体 no-op，
    // 绝不误清别处的 _reanchorPending（finally 只在本入口确实拥有旗时执行）。
    var off = this._uiScaleReanchorOffset;
    if (off === undefined || off < 0) return false;
    try {
      // 句尾锚只由 beginRestoreReanchor 带入（收藏句跳转的整句对齐，BUG-461）；缩放入口
      // 不设，undefined 与旧行为一致。
      this.scrollToCharOffset(off, this._uiScaleReanchorEnd, this._uiScaleReanchorScroll);
    } finally {
      this._uiScaleReanchorOffset = undefined;
      this._uiScaleReanchorEnd = undefined;
      this._uiScaleReanchorScroll = undefined;
      this._setReanchorPending(false);
    }
    return true;
  },
  // TODO-736 B-1（必补点2）：样式变更专用两阶段重锚的**第一阶段**，由 Dart 在换样式那一
  // 刻调用。与 beginUiScaleReanchor 区别：那对只采锚滚回**不换 CSS**（缩放重建用），改字号
  // 必须在同一入口换 CSS 才能让重排后的 scrollToCharOffset 锚到新排版的真实位置——故新建
  // 这对专入口（不复用 appUiScale 那对）。流程：采锚（getFirstVisibleCharOffset，mode 解析
  // 到分页/连续各自版本，连续含 A-2 兜底）→ 换 CSS + 失效 metrics + 重置 image-max → 置旗
  // _reanchorPending + 暂存 _styleReanchorOffset/_styleReanchorHint。清旗推迟到 commit（由
  // Dart postFrame settle 驱动），挡住 reflow 未落定期的归零 scroll 经 onReaderScroll 污染
  // 落库（翻页多次改字号跳章首的时序根因）。返回采到的偏移；-1 = 无锚/已有重锚在飞 →
  // Dart 跳过 commit。styleEl 由调用方传入（Dart 已 getElementById/createElement 建好）。
  beginStyleReanchor: function(styleEl, css) {
    if (!this.didInitialize) { if (styleEl) styleEl.textContent = css; return -1; }
    // 已有重锚在飞（setChromeInsets/updatePageSize 等）→ 让既有序列接管，只换 CSS 不重采样。
    if (this._reanchorPending === true) {
      if (styleEl) styleEl.textContent = css;
      // BUG-2013：换样式/改字号会改列数 → 改水平滚动条的有无 → 改可视高度。
      // 这里不重写，放大字号后滚动条新出现的书末行照旧被裁，要等 resize 才自愈。
      this._applyContinuousHeight(
          this._contH || C.dartPageHeight || window.innerHeight);
      this._resetImageMaxVars();
      return -1;
    }
    // 正持着锚（侧板开着改字号）就沿用，理由同分页 shell。
    var held = this._geometryHoldValid() ? this._geometryHold : null;
    var charOffset = held ? held.charOffset : this.getFirstVisibleCharOffset();
    // TODO-1229：连续模式采样 raw scroll 作 <=0 章首区保位 hint（getPagePosition 是分页专属，
    // 连续用内容轴 scroll）。charOffset>0 精确锚不用 hint，故仅 <=0 二义时消歧、不影响正段落。
    var hint = this._readContinuousScroll();
    if (styleEl) styleEl.textContent = css;
    if (this.paginationMetrics !== undefined) this.paginationMetrics = null;
    // BUG-2013：换样式/改字号会改列数 → 改水平滚动条的有无 → 改可视高度。
    // 这里不重写，放大字号后滚动条新出现的书末行照旧被裁，要等 resize 才自愈。
    this._applyContinuousHeight(
          this._contH || C.dartPageHeight || window.innerHeight);
    this._resetImageMaxVars();
    if (charOffset < 0) return -1;
    this._setReanchorPending(true);
    this._styleReanchorOffset = charOffset;
    this._styleReanchorHint = hint;
    this._styleReanchorHeld = held;
    return charOffset;
  },
  // TODO-736 B-1：第二阶段——过渡帧 settle 后把暂存锚滚回视口首边并清 _reanchorPending。
  // 仅当 beginStyleReanchor 成功暂存了有效锚时才生效，否则整体 no-op（绝不误清别处的旗，
  // finally 只在本入口确实拥有旗时执行）。TODO-1229：连续 hint=raw scroll，作 3 参 hintScroll
  // 传入（仅 <=0 章首区保位用；off>0 精确锚忽略，endCharOffset 传 undefined 保单点锚语义）。
  commitStyleReanchor: function() {
    var off = this._styleReanchorOffset;
    if (off === undefined || off < 0) return false;
    var hint = this._styleReanchorHint;
    var held = this._styleReanchorHeld;
    try {
      if (held) {
        // 采锚时的像素属于旧样式，不再还原。
        held.layout = null;
        held.scroll = hint;
        this._landHeldAnchor(held);
        this._geometryHold = held;
      } else {
        this.scrollToCharOffset(off, undefined, hint);
      }
    } finally {
      this._styleReanchorOffset = undefined;
      this._styleReanchorHint = undefined;
      this._styleReanchorHeld = undefined;
      this._setReanchorPending(false);
    }
    return true;
  }
}, {
  initialize: function() {
    if (window.fushiReader.didInitialize) return;
    window.fushiReader.didInitialize = true;
    this.perfMark('initStart');
    window.__fushiReaderGeometry.chromeInsets(
        C.chromeTopInset, C.chromeBottomInset, C.chromeLeftInset, C.chromeRightInset);
    R.initViewport();

    // TODO-736 B-1：存图片宽比值供 _resetImageMaxVars 读（_sharedJs 不插值，见那里注释）。
    this._imageWidthRatio = K.imageWidthRatio;
    var dartH = C.dartPageHeight;
    var contHeight = dartH || window.innerHeight;
    var contWidth = C.dartPageWidth || window.innerWidth;
    this._contH = contHeight;
    this._contW = contWidth;
    this._contInnerH = window.innerHeight;
    window.__fushiApplyReaderMargins(contWidth, contHeight);
    // BUG-2013：写进 CSS 的必须是扣掉水平滚动条的可视高度，不是视口外框高度。
    this._applyContinuousHeight(contHeight);
    this._resetImageMaxVars();
    // clientHeight 变了：判断是不是滚动条引起的、要不要重排，都在 _onScrollbarResized。
    if (typeof ResizeObserver === 'function' && !this._continuousHeightObserver) {
      var selfObs = this;
      this._continuousHeightObserver = new ResizeObserver(function() {
        selfObs.whenInitialRestoreSettled(function() { selfObs._onScrollbarResized(); });
      });
      this._continuousHeightObserver.observe(document.documentElement);
    }
    var selfResize = this;
    window.addEventListener('resize', function() { selfResize._onNativeViewportResized(); });
    var imagePromises = R.initImages(C);

    this.perfMark('initSyncDone');
    Promise.all(imagePromises).then(function() {
      window.fushiReader.perfMark('imagesReady');
      window.fushiReader._syncContinuousHeight();
      window.fushiReader._resetImageMaxVars();
      window.fushiReader.buildNodeOffsets();
      window.fushiReader.perfMark('offsetsBuilt');
      // TODO-627：图片可能在初次分页 metrics 建好之后才 decode 完。此前
      // buildPaginationMetrics 枚举到的 <img> 还是 0x0（getBoundingClientRect 全 0），
      // metrics.maxScroll 漏掉图片所占的列 → 偏小 → paginate 在图片页前就误判到末页
      // → _handlePageTurnLimit 跳过插画页跨章。图片 decode 完成后必须失效缓存的
      // paginationMetrics，强制下次 paginate 用纳入图片真实尺寸的几何重建（与
      // updatePageSize / reanchorAfterStyleChange 的 metrics 失效一致）。
      if (window.fushiReader.paginationMetrics !== undefined) {
        window.fushiReader.paginationMetrics = null;
      }
      R.applyInitialSentenceAudioCues(C);
      return R.restoreInitialPosition(C, true);
    }).catch(function(restoreError) {
      window.fushiReader.notifyRestoreFailed(restoreError);
    });
  },
  // 四边 inset 可省；为什么与宽高一次下发见分页 shell。
  updatePageSize: function(cssWidth, cssHeight, topPx, bottomPx, leftPx, rightPx) {
    var newHeight = Math.round(cssHeight);
    var newWidth = Math.round(cssWidth);
    var insetsChanged = topPx !== undefined &&
        !this._chromeInsetsUnchanged(topPx, bottomPx, leftPx, rightPx);
    var changed = (newHeight !== this._contH || newWidth !== this._contW || insetsChanged);
    // Shares _reanchorPending with setChromeInsets (see there): while a re-anchor
    // rAF is in flight, only update the layout and let it restore position.
    // beginViewportResize 置的旗等的就是这一次，不算别的重锚在飞。
    var inFlight = this._reanchorPending === true && !this._viewportResizeWaiting;
    // 锚要在改任何一个几何值之前采：layout 记的是采锚那一刻的排版。
    var hold = (changed || this._viewportResizeWaiting) && !inFlight
      ? this._holdGeometryAnchor() : null;
    // 整章没有可定位的字（-1）时退回按进度比例。
    var progress = (changed && !inFlight && !hold) ? this.calculateProgress() : 0;
    this._contH = newHeight;
    this._contW = newWidth;
    this._contInnerH = window.innerHeight;
    if (insetsChanged) {
      window.__fushiReaderGeometry.chromeInsets(topPx, bottomPx, leftPx, rightPx);
    }
    // BUG-2013：同 initialize——CSS 变量要可视高度，_contH / applyReaderMargins 要外框高度。
    this._applyContinuousHeight(newHeight);
    window.__fushiApplyReaderMargins(newWidth, newHeight);
    this._resetImageMaxVars();
    if (inFlight) return;
    // 采了锚、排版最后却没变：没有要补偿的重排，什么都不写（视口可能还没落定，见
    // _chromeInsetsUnchanged），只放开挡板。
    if (hold && (changed || this._geometryLayoutKey() !== hold.landedLayout)) {
      this._queueHeldAnchorLanding(hold);
      return;
    }
    this.endViewportResize();
    if (progress <= 0) return;
    this._setReanchorPending(true);
    var self = this;
    this._reanchorFrame(function() {
      try {
        self.scrollToProgressContinuous(progress);
      } finally {
        self._setReanchorPending(false);
      }
    });
  }
});
// 反馈 R7k887yaJI：连续模式触摸手势控制器（边界拉动跨章 + 斜滑补位）。一个文档只装一次
// （同一文档可能先后装分页 / 连续 shell，重复注册会让补位滚动翻倍），事件时刻现读
// window.__fushiReaderConfig（updateLive 热更新的同一个对象）与当前 shell。
//  ① 判轴：手势沿主轴（书写轴）的偏离角不超过 MAX_OFF_AXIS_TAN 对应的角度即算主轴手势
//     （纯函数影子 ReaderPaginationScripts.continuousGestureDir），不再是 45° 一刀切——
//     拇指弧线斜着滑也能跨章。
//  ② 斜滑补位：Chromium 对起手偏横向（|dx|>|dy|）的手势按交叉轴锁存，正文整段不滚（真
//     Chromium 探针 tool/reader_pitch_headless/continuous_diagonal_pan_probe.mjs 实测：
//     超过约 52° 一律不动）。原生滚动确实没动、手势又仍在角度阈值内时，由这里按主轴分量
//     接管滚动，松手按速度做惯性（纯函数影子 continuousPanAssistShouldEngage /
//     continuousPanAssistFlingVelocity）。原生已经在滚的手势一概不碰。
//  ③ 跨章阻尼（设置 continuousChapterTurnResistance → C.continuousTurnPullPx /
//     C.continuousTurnPinMidGesture）：正文贴在章首 / 章末之后，手指还要朝同一方向再拉
//     continuousTurnPullPx 才跨章（纯函数影子 continuousBoundaryCrossDir）。标准档只认
//     「手势起点就贴在边界」（TODO-656：从章中滚到边界的那一下不跨章）；低阻尼档允许
//     同一手势里滚到边界后继续推，不必松手再滑一次。
(function() {
  if (window.__fushiContinuousTouchInstalled) return;
  window.__fushiContinuousTouchInstalled = true;
  var TAP_SLOP = 12;
  var MAX_OFF_AXIS_TAN = K.continuousOffAxisTan;
  var ASSIST_MIN_MAIN = K.continuousPanAssistMinMainPx;
  var ASSIST_SETTLE_MS = K.continuousPanAssistSettleMs;
  var FLING_DECAY_PER_MS = K.continuousPanAssistFlingDecayPerMs;
  var FLING_MIN_VELOCITY = K.continuousPanAssistFlingMinVelocity;
  var FLING_MAX_VELOCITY = K.continuousPanAssistFlingMaxVelocity;
  var downX = 0, downY = 0, downSPos = 0, downSMax = 1, hasDown = false;
  var downEpoch = 0;
  var pinFwdAt = null, pinBackAt = null;
  var slopAt = 0, nativeMovedSinceDown = false;
  var assist = false, assistDecided = false, assistLastPos = 0, assistLastMain = 0;
  var samples = [];
  var flingRaf = 0;
  function _reader() {
    var r = window.fushiReader;
    return (r && r.viewportScrollsNatively()) ? r : null;
  }
  function _cfg() { return window.__fushiReaderConfig || {}; }
  function _vertical() { var r = window.fushiReader; return !!(r && r.isVertical()); }
  // 手指沿「前进」方向的坐标：横排前进 = 手指上推（-y），竖排 vertical-rl 前进 = 手指右移（+x）。
  function _fingerMain(x, y, vertical) { return vertical ? x : -y; }
  // 正文沿前进方向的滚动量（横排 scrollTop、竖排 |scrollLeft|）与最大可滚量。
  function _axis(vertical) {
    var root = document.scrollingElement || document.documentElement;
    if (vertical) {
      return {pos: Math.abs(root.scrollLeft), max: Math.max(1, root.scrollWidth - window.innerWidth)};
    }
    return {pos: root.scrollTop, max: Math.max(1, root.scrollHeight - window.innerHeight)};
  }
  function _scrollMain(delta, vertical) {
    // 前进 = 横排 scrollTop 增大；竖排 vertical-rl scrollLeft 减小（与 paginate forwardSign=-1 同约定）。
    if (vertical) window.scrollBy({left: -delta, top: 0, behavior: 'auto'});
    else window.scrollBy({left: 0, top: delta, behavior: 'auto'});
  }
  function _stopFling() {
    if (flingRaf) { cancelAnimationFrame(flingRaf); flingRaf = 0; }
    var r = _reader();
    if (r) r._continuousFlingActive = false;
  }
  function _notePin(fingerMain, ax) {
    if (pinFwdAt === null && ax.pos >= ax.max - 2) pinFwdAt = fingerMain;
    if (pinBackAt === null && ax.pos <= 2) pinBackAt = fingerMain;
  }
  function _bStart(x, y) {
    _stopFling();
    hasDown = true; downX = x; downY = y;
    var vertical = _vertical();
    // TODO-656：记手势起点(touchstart)沿内容轴的滚动量 + 最大可滚量；起点已贴边界时
    // 拉动距离从起点算起（标准档只认这种）。
    var ax = _axis(vertical);
    downSPos = ax.pos;
    downSMax = ax.max;
    var r0 = _reader();
    if (r0) {
      r0._continuousTouchActive = true;
      r0._clearScrollPixelSnapTimer();
    }
    downEpoch = r0 ? r0.chapterTurnEpoch() : 0;
    pinFwdAt = null; pinBackAt = null;
    _notePin(_fingerMain(x, y, vertical), ax);
    slopAt = 0; nativeMovedSinceDown = false;
    assist = false; assistDecided = false;
    samples = [];
  }
  function _bMove(x, y, t) {
    if (!hasDown || window.__fushiTextSelectDragActive) return;
    var vertical = _vertical();
    var fm = _fingerMain(x, y, vertical);
    var ax = _axis(vertical);
    var dx = x - downX, dy = y - downY;
    var main = vertical ? dx : -dy;
    var cross = vertical ? dy : dx;
    if (Math.abs(ax.pos - downSPos) > 1 && !assist) nativeMovedSinceDown = true;
    if (!slopAt && (Math.abs(dx) >= TAP_SLOP || Math.abs(dy) >= TAP_SLOP)) slopAt = t;
    if (assist) {
      // 原生滚动也动起来了（引擎晚一步接管）→ 立刻让出，绝不双份滚动。
      if (Math.abs(ax.pos - assistLastPos) > 2) {
        assist = false;
      } else {
        _scrollMain(fm - assistLastMain, vertical);
        assistLastMain = fm;
        assistLastPos = _axis(vertical).pos;
        samples.push({t: t, m: fm});
        while (samples.length > 1 && t - samples[0].t > 100) samples.shift();
      }
    } else if (!assistDecided && slopAt) {
      var since = t - slopAt;
      if (nativeMovedSinceDown) {
        assistDecided = true;
      } else if (since >= ASSIST_SETTLE_MS) {
        assistDecided = true;
        var r = _reader();
        if (r && Math.abs(main) >= ASSIST_MIN_MAIN && Math.abs(cross) > Math.abs(main)
            && Math.abs(cross) <= Math.abs(main) * MAX_OFF_AXIS_TAN) {
          assist = true;
          // 接管时补上手指已走过的主轴位移，正文与手指对齐。
          _scrollMain(main, vertical);
          assistLastMain = fm;
          assistLastPos = _axis(vertical).pos;
          samples = [{t: t, m: fm}];
        }
      }
    }
    if (_cfg().continuousTurnPinMidGesture === true) _notePin(fm, _axis(vertical));
  }
  function _fling(v, vertical) {
    var rStart = _reader();
    if (rStart) rStart._continuousFlingActive = true;
    var last = 0;
    function step(ts) {
      if (!last) { last = ts; flingRaf = requestAnimationFrame(step); return; }
      var dt = Math.min(48, ts - last);
      last = ts;
      var before = _axis(vertical).pos;
      _scrollMain(v * dt, vertical);
      v = v * Math.pow(FLING_DECAY_PER_MS, dt);
      if (Math.abs(_axis(vertical).pos - before) < 0.5 || Math.abs(v) < FLING_MIN_VELOCITY) {
        flingRaf = 0;
        var rEnd = _reader();
        if (rEnd) {
          rEnd._continuousFlingActive = false;
          rEnd._snapContinuousScroll();
        }
        return;
      }
      flingRaf = requestAnimationFrame(step);
    }
    flingRaf = requestAnimationFrame(step);
  }
  function _bEnd(x, y, src) {
    if (!hasDown) return;
    hasDown = false;
    var vertical = _vertical();
    var fm = _fingerMain(x, y, vertical);
    var rSnap = _reader();
    if (rSnap) rSnap._continuousTouchActive = false;
    var startedFling = false;
    if (assist) {
      assist = false;
      if (samples.length > 1) {
        var a = samples[0], b = samples[samples.length - 1];
        var v = b.t > a.t ? (b.m - a.m) / (b.t - a.t) : 0;
        v = Math.max(-FLING_MAX_VELOCITY, Math.min(FLING_MAX_VELOCITY, v));
        if (Math.abs(v) >= FLING_MIN_VELOCITY) {
          startedFling = true;
          _fling(v, vertical);
        }
      }
      if (!startedFling && rSnap && rSnap._canAutoSnapScroll()) {
        rSnap._snapContinuousScroll();
      }
    } else if (rSnap) {
      rSnap._scheduleScrollPixelSnap();
    }
    // TODO-1317: a mobile long-press drag-select owns this touch; never cross
    // chapters from a selection gesture.
    if (window.__fushiTextSelectDragActive) return;
    if (!_reader()) return;
    var dx = x - downX;
    var dy = y - downY;
    if (Math.abs(dx) < TAP_SLOP && Math.abs(dy) < TAP_SLOP) return;
    var C = _cfg();
    var pullPx = Number(C.continuousTurnPullPx) > 0 ? Number(C.continuousTurnPullPx) : K.continuousTurnPullPx;
    var main = vertical ? dx : -dy;
    var cross = vertical ? dy : dx;
    var gestureDir = null;
    if (Math.abs(main) >= pullPx && Math.abs(cross) <= Math.abs(main) * MAX_OFF_AXIS_TAN) {
      gestureDir = main > 0 ? 'forward' : 'backward';
    }
    if (C.continuousTurnPinMidGesture === true) _notePin(fm, _axis(vertical));
    var downAtStart = downSPos <= 2;
    var downAtEnd = downSPos >= downSMax - 2;
    var dir = null;
    if (gestureDir === 'forward' && pinFwdAt !== null && fm - pinFwdAt >= pullPx) dir = 'forward';
    else if (gestureDir === 'backward' && pinBackAt !== null && pinBackAt - fm >= pullPx) dir = 'backward';
    console.log('[xchapter] bEnd src=' + src + ' vertical=' + (vertical ? 1 : 0)
      + ' gestureDir=' + gestureDir + ' downSPos=' + Math.round(downSPos)
      + ' downSMax=' + Math.round(downSMax)
      + ' downAtStart=' + (downAtStart ? 1 : 0) + ' downAtEnd=' + (downAtEnd ? 1 : 0)
      + ' pull=' + pullPx + ' mid=' + (C.continuousTurnPinMidGesture === true ? 1 : 0)
      + ' dir=' + dir);
    if (!dir) return;
    // 反馈 R7k887yaJI 重开：起点贴边的 pin 记在手势开始那一章的文档几何上。这次手势里
    // 文档内已经换过章（无缝晋升），pin 与距离都不再描述「当前章的边界」，换章已经发生，
    // 这次手势到此为止；否则松手再跨一章就落到下下章。
    var r = _reader();
    if (r.chapterTurnEpoch() !== downEpoch) return;
    if (r.claimBoundaryTurn(dir)) return;
    window.fushiBridge.emit('onBoundarySwipe', dir);
  }
  document.addEventListener('touchstart', function(e) {
    if (e.touches.length !== 1) {
      hasDown = false; assist = false;
      var rm = _reader();
      if (rm) { rm._continuousTouchActive = true; rm._clearScrollPixelSnapTimer(); }
      return;
    }
    _bStart(e.touches[0].clientX, e.touches[0].clientY);
  }, {passive: true});
  document.addEventListener('touchmove', function(e) {
    if (e.touches.length !== 1) { hasDown = false; assist = false; return; }
    _bMove(e.touches[0].clientX, e.touches[0].clientY, e.timeStamp);
  }, {passive: true});
  document.addEventListener('touchend', function(e) {
    if (!e.changedTouches.length) return;
    if (!hasDown) {
      if (!e.touches || e.touches.length === 0) {
        var ru = _reader();
        if (ru) { ru._continuousTouchActive = false; ru._scheduleScrollPixelSnap(); }
      }
      return;
    }
    _bEnd(e.changedTouches[0].clientX, e.changedTouches[0].clientY, 'touch');
  }, {passive: true});
  document.addEventListener('touchcancel', function(e) {
    hasDown = false; assist = false;
    if (!e || !e.touches || e.touches.length === 0) {
      var rc = _reader();
      if (rc) { rc._continuousTouchActive = false; rc._scheduleScrollPixelSnap(); }
    }
  }, {passive: true});
  // 砍掉 PC 鼠标/触控笔(pointer)的边界手势跨章：连续模式鼠标左键已回归原生选字/划词
  // （见 _fushiReaderMouseDragStartAllowed 连续模式返 false），PC 桌面跨章只走滚轮；
  // 边界手势只保留触摸(touchstart/touchend)给手机。鼠标拖动选词到边界不再误跨章。
})();
// 每次安装 shell 都以当前真实滚动位初始化快照；监听按文档装一次、动态读当前 reader。
// document capture 同时覆盖根文档滚动和元素滚动，后者只有内容轴变化才会清选区。
(function() {
  window.fushiReader.__selectionViewportScroll = window.fushiReader._readContinuousScroll();
  if (window.__fushiContinuousViewportScrollInstalled) return;
  window.__fushiContinuousViewportScrollInstalled = true;
  var opts = {capture: true, passive: true};
  document.addEventListener('scroll', function() {
    var r = window.fushiReader;
    if (r) r.noteViewportScroll();
  }, opts);
  // 支持 scrollend 的引擎（Chromium 114+ / WebView2 / Android WebView / 新 WebKit）在
  // 原生滚动、触摸惯性、smooth 动画结束的瞬间零延迟对齐物理像素；不支持的旧引擎由
  // _onContinuousViewportScroll 里的静默尾沿定时器兜底。
  document.addEventListener('scrollend', function(e) {
    var t = e && e.target;
    if (t && t !== document && t !== document.documentElement && t !== document.body && t !== window) return;
    var r = window.fushiReader;
    if (r && r.viewportScrollsNatively() && r._canAutoSnapScroll()) {
      r._snapContinuousScroll();
    }
  }, opts);
  // 拖动桌面滚动条期间不抢占滚动，松手后再对齐物理像素。
  document.addEventListener('pointerdown', function(e) {
    if (e.target !== document.documentElement) return;
    var r = window.fushiReader;
    if (r && r.viewportScrollsNatively()) {
      r._continuousScrollbarDrag = true;
      r._clearScrollPixelSnapTimer();
    }
  }, opts);
  function endScrollbarDrag() {
    var r = window.fushiReader;
    if (r && r.viewportScrollsNatively() && r._continuousScrollbarDrag) {
      r._continuousScrollbarDrag = false;
      r._scheduleScrollPixelSnap();
    }
  }
  if (typeof window.addEventListener === 'function') {
    window.addEventListener('pointerup', endScrollbarDrag, opts);
    window.addEventListener('pointercancel', endScrollbarDrag, opts);
  }
})();
// BUG-2748：连续模式用户滚动的输入入口统一在这里认领，调 noteUserScroll（语义见 _sharedJs）。
// 连续模式的视口由原生滚动驱动，没有分页那种单一 paginate 入口：滚轮（webview 层的 wheel
// 处理器自己 scrollBy）、手机原生触摸滚动、拖滚动条（按下点落在根元素上）、WebView 持焦时
// 方向 / 翻页键的原生滚动。捕获阶段 + passive，只记意图、不改任何既有手势行为。按键里不含
// Space（它被桥接成播放 / 暂停或翻页，翻页已由 paginate 清锚）。一个文档只装一次；切到分页
// shell 后监听仍在，所以按 fushiReader 当下是不是连续 shell 判断。
(function() {
  if (window.__fushiUserScrollIntentInstalled) return;
  window.__fushiUserScrollIntentInstalled = true;
  var SCROLL_KEYS = {
    ArrowUp: 1, ArrowDown: 1, ArrowLeft: 1, ArrowRight: 1,
    PageUp: 1, PageDown: 1, Home: 1, End: 1
  };
  function note() {
    var r = window.fushiReader;
    if (r) r.noteNativeScrollIntent();
  }
  var opts = {capture: true, passive: true};
  document.addEventListener('wheel', note, opts);
  document.addEventListener('touchmove', note, opts);
  document.addEventListener('pointerdown', function(e) {
    if (e.target === document.documentElement) note();
  }, opts);
  document.addEventListener('keydown', function(e) {
    if (SCROLL_KEYS[e.key]) note();
  }, opts);
})();
// 反馈 R7k887yaJI ③：章节无缝衔接（只在 C.seamlessChapters === true 时安装，见
// reader_seamless_chapters_script.dart）。必须在 boot 之前装：初次恢复可能同步完成，
// 装饰过的 notifyRestoreComplete 要在那之前就位。
P.seamlessChapters(C);
R.bootInitializeOnLoad(C);

};
