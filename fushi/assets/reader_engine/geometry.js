// 视口几何：根元素上那组 `--chrome-*-inset` / `--reader-margin-*` / `--page-*` /
// `--reader-viewport-height` / `--fushi-continuous-height` 的唯一写入口。
//
// 自定义属性可继承，改根上任何一个的值都让整章每个元素重算样式（4.8 万字的章约 30 ms），
// 容器尺寸跟着变时还要整章重排一次。所以几何必须在正文解析之前就写对：这份文件由 Dart 原样
// 内联在章节 HTML 的 <head> 最前面、随即 apply 一次（ReaderChapterHead），文档加载时的首次
// 排版用的就是最终几何；引擎的装配产物里也带着同一份，initialize / updatePageSize 走同样的
// 函数再写一遍——值没变就不碰样式，首次排版的结果原样可用。提示值过期（两边之间窗口变了）时
// 引擎写入的才是准的，只是多付一次重排。
window.__fushiReaderGeometry = window.__fushiReaderGeometry || (function() {
  function setVar(name, value) {
    var style = document.documentElement.style;
    if (style.getPropertyValue(name) !== value) style.setProperty(name, value);
  }
  function percent(value) {
    var n = Number(value);
    return Number.isFinite(n) ? Math.max(0, Math.min(50, n)) : 0;
  }
  function px(value) {
    return (Number(value) || 0) + 'px';
  }
  // 左右（横屏刘海 / 安全区）没给就不动：只有上下栏变化的调用方不必知道它们。
  function insetVars(top, bottom, left, right) {
    var out = [['--chrome-top-inset', px(top)], ['--chrome-bottom-inset', px(bottom)]];
    if (left !== undefined) out.push(['--chrome-left-inset', px(left)]);
    if (right !== undefined) out.push(['--chrome-right-inset', px(right)]);
    return out;
  }
  function chromeInsets(top, bottom, left, right) {
    insetVars(top, bottom, left, right).forEach(function(v) { setVar(v[0], v[1]); });
  }
  function chromeInsetsAre(top, bottom, left, right) {
    var style = document.documentElement.style;
    return insetVars(top, bottom, left, right).every(function(v) {
      return style.getPropertyValue(v[0]) === v[1];
    });
  }
  // BUG-1812: 四个边距百分比按 Dart 给的逻辑视口折成 px，不用裸 vh / vw（WKWebView 会把
  // innerWidth / innerHeight 报成 0，那样边距就塌成 0）。边距取整：分页的列宽 = 视口 − 边距，
  // 带小数的列宽会逐列累积误差（见 pages）。
  function margins(source, width, height) {
    var w = Math.max(0, Number(width) || 0);
    var h = Math.max(0, Number(height) || 0);
    base = {
      width: w,
      left: Math.round(w * percent(source.marginLeft) / 100),
      right: Math.round(w * percent(source.marginRight) / 100)
    };
    setVar('--reader-margin-top', Math.round(h * percent(source.marginTop) / 100) + 'px');
    setVar('--reader-margin-bottom', Math.round(h * percent(source.marginBottom) / 100) + 'px');
    setVar('--reader-margin-left', base.left + 'px');
    setVar('--reader-margin-right', rightMargin() + 'px');
  }
  // 一屏两栏（横排双页 / 竖排对开）时把 (可用宽 − (N−1)·gap) 除以 N 的余数并进右边距，
  // 每栏宽度就是整数。浏览器按 1/64px 取整摆列，getComputedStyle 给的列宽却不是那个取整
  // 后的数，带小数的列宽每列差一点点，整章累积下来后面的页会越翻越偏（Chrome 实测 1000px
  // 宽、边距 50.37px、460 列偏 4.9px，正文被裁进页边）。
  //
  // 栏数与栏距记在这里：margins 每次都直接写最终值，不先写一个没并余数的中间值——中间值
  // 会让整章样式多算一遍。
  var base = null;
  var spread = { count: 1, gap: 0 };
  function rightMargin() {
    if (!(spread.count >= 2)) return base.right;
    var style = document.documentElement.style;
    var insets = (parseFloat(style.getPropertyValue('--chrome-left-inset')) || 0) +
        (parseFloat(style.getPropertyValue('--chrome-right-inset')) || 0);
    var avail = base.width - base.left - base.right - insets - (spread.count - 1) * spread.gap;
    if (!(avail > spread.count)) return base.right;
    return base.right + (avail - Math.floor(avail / spread.count) * spread.count);
  }
  function pages(count, gap) {
    spread = { count: count, gap: gap };
    if (base && base.width > 0) setVar('--reader-margin-right', rightMargin() + 'px');
  }
  // pageHeight 只有翻页模式与视口高不同（多出列底悬挂，TODO-734）。
  function pageBox(width, viewportHeight, pageHeight) {
    if (width > 0) setVar('--page-width', width + 'px');
    if (viewportHeight > 0) {
      setVar('--page-height', pageHeight + 'px');
      setVar('--reader-viewport-height', viewportHeight + 'px');
    }
  }
  function continuousHeight(height) {
    setVar('--fushi-continuous-height', height + 'px');
  }
  // 竖排滚动模式的正文高 = 视口高减水平滚动条（BUG-2013）。正文还没解析，量不到「有没有
  // 滚动条」，按有算：长章一定有；没有滚动条的短章由引擎按实际可视高度改写，重排一章短文
  // 很便宜。不占位的滚动条量出来是 0。
  function horizontalScrollbarGutter() {
    var probe = document.createElement('div');
    probe.style.cssText = 'position:absolute;visibility:hidden;width:50px;height:50px;' +
        'overflow-x:scroll;overflow-y:hidden;scrollbar-width:thin';
    document.documentElement.appendChild(probe);
    var gutter = probe.offsetHeight - probe.clientHeight;
    probe.remove();
    return gutter > 0 ? gutter : 0;
  }
  // 翻页模式正文末尾的占位块（列底悬挂那一截）。横排分栏里往 body 末尾加任何节点都会让整章
  // 重新分栏，所以它也要赶在首次排版之前就位；initialize 再要一次时原样返回。
  var spacer = null;
  function trailingSpacer(height, width) {
    if (spacer && spacer.isConnected) return;
    spacer = document.createElement('div');
    spacer.style.height = height;
    spacer.style.width = width;
    spacer.style.display = 'block';
    spacer.style.breakInside = 'avoid';
    document.body.appendChild(spacer);
  }
  // 章节 <head> 里的那一次。hint 的键与引擎 config 同名；verticalWriting、pagesPerScreen /
  // pageGapPx（引擎侧读正文的计算样式）与 bottomOverlapPx / trailingSpacer*Css（引擎侧取自
  // K）只有这里用。
  function applyHint(hint) {
    var w = Number(hint.dartPageWidth);
    var h = Number(hint.dartPageHeight);
    if (!(w > 0) || !(h > 0)) return;
    chromeInsets(hint.chromeTopInset, hint.chromeBottomInset, hint.chromeLeftInset, hint.chromeRightInset);
    // 竖排对开包在 @supports (column-wrap: wrap) 里，不支持的 WebView 仍是单页。
    var single = hint.verticalWriting && !CSS.supports('column-wrap', 'wrap');
    pages(single ? 1 : hint.pagesPerScreen, hint.pageGapPx);
    margins(hint, w, h);
    if (hint.viewMode === 'continuous') {
      continuousHeight(hint.verticalWriting ? h - horizontalScrollbarGutter() : h);
    } else {
      pageBox(w, h, hint.viewMode === 'paginated' ? h + hint.bottomOverlapPx : h);
    }
    if (hint.viewMode === 'paginated') {
      document.addEventListener('DOMContentLoaded', function() {
        trailingSpacer(hint.trailingSpacerHeightCss, hint.trailingSpacerWidthCss);
      });
    }
  }
  return {
    chromeInsets: chromeInsets,
    chromeInsetsAre: chromeInsetsAre,
    margins: margins,
    pages: pages,
    pageBox: pageBox,
    continuousHeight: continuousHeight,
    trailingSpacer: trailingSpacer,
    applyHint: applyHint
  };
})();
