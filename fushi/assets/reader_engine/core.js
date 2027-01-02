/* global C, K */
// 阅读器引擎 core：三种 view mode（paginated / continuous / vn）共用的那一份。
//
// 每个 mode 文件（mode_*.js）只登记一个 `window.__fushiShells.<mode> = function(C)`
// 工厂，工厂产出 `window.fushiReader`。core 负责三件事：
//   1. 与 mode 无关、只实现一次的能力（文本索引、锚点、重锚、chrome inset、迟到图片锚、
//      搜索、高亮……即 [R.sharedMethods]），分页 / 连续 mode 用 `Object.assign` 并入；
//   2. 初始化时各 mode 共用的步骤（视口 meta、图片归类与防剧透遮罩、初次恢复三选一、
//      load 时 boot）；
//   3. 宿主契约 [R.INTERFACE]：Dart 与引擎其余模块（含 install.js 的手势层）会调用的
//      `window.fushiReader` 方法全表，**三种 mode 一律全部实现**——只在某个 mode 有意义的
//      能力，其它 mode 也给出明确的「不适用」语义（[R.unpagedSemantics] 等）。boot 前逐项
//      核对，缺一个就抛错并走 onRestoreFailed 回报。调用方因此从不 `typeof … ===
//      'function'` 探测、也不读 `C.viewMode` 分叉：mode 相关的行为由 mode 的策略方法
//      （swipeTurnsPage / viewportScrollsNatively / blankTapAdvances …）回答。
//      三种 mode 各装一次核对这张表、并扫描探测写法的测试在
//      test/js/reader_engine_modes.test.mjs。
window.__fushiShells = {};
window.__fushiReaderParts = {};
var R = window.__fushiReaderCore = {};

/**
 * 宿主契约：Dart 与引擎其余模块（caret / 选区 / 有声书桥 / 高亮桥 / 手势层）会调用的
 * `window.fushiReader` 方法，三种 mode 都必须实现。新增一个宿主会调的能力就加在这里，
 * 三个 mode 都得给出语义——不适用的 mode 显式返回「不适用」的值，调用方不探测。
 */
R.INTERFACE = [
  // ── 生命周期 / 恢复 ──
  'initialize',
  'updatePageSize',
  'beginViewportResize',
  'endViewportResize',
  'restoreProgress',
  'restoreToCharOffset',
  'jumpToFragment',
  'notifyRestoreComplete',
  'notifyRestoreFailed',
  'whenInitialRestoreSettled',
  'perfSnapshot',
  // ── 位置 / 进度 ──
  'paginate',
  'isAtEnd',
  'isVertical',
  'calculateProgress',
  'chapterCharTotal',
  'getFirstVisibleCharOffset',
  'getLastVisibleCharOffset',
  'heldReadingAnchorCharOffset',
  'exploredCharsThroughCharOffset',
  'pageInfo',
  // ── 版面变化重锚 ──
  'setChromeInsets',
  'pageMarginsChanged',
  'beginStyleReanchor',
  'commitStyleReanchor',
  'beginUiScaleReanchor',
  'beginRestoreReanchor',
  'commitUiScaleReanchor',
  'reapplyImageLateAnchor',
  'noteUserScroll',
  'noteViewportScroll',
  'noteNativeScrollIntent',
  // ── 文本索引 / 源映射 ──
  'buildNodeOffsets',
  'createWalker',
  'countChars',
  'isMatchableChar',
  'getMatchableOffset',
  'sourceTextOffsetForNode',
  'sourceTextPosition',
  'documentIsScreenClone',
  // ── 搜索 / 揭示 ──
  'scrollToSearchMatch',
  'clearSearchHighlight',
  'revealNode',
  // ── 有声书跟读 ──
  'applySentenceAudioCues',
  'resetSentenceAudioCues',
  'highlightSentenceAudioCue',
  'clearSentenceAudioCue',
  'highlightSelectorCue',
  'revealAudioCue',
  'audioCueSpan',
  'reportTextLeadsScreenCues',
  'audioCuePageSplit',
  'revealAudioCueTail',
  'dropAudioCueTail',
  'cueIdAtPoint',
  'cueIdAtDomPoint',
  // ── 翻页动画 / 跟手 / 卷页 ──
  'whenPageTurnApplied',
  'pageTurnBusy',
  'pendingPageTurnTarget',
  'finishPageTurnAnimation',
  'curlPreview',
  'curlRevert',
  'curlFollowDragEnabled',
  'followDragEnabled',
  'followDragUpdate',
  'followDragEnd',
  'followDragCancel',
  // ── 输入策略（install.js 的手势层与 caret 只问这些，不读 C.viewMode） ──
  'swipeTurnsPage',
  'touchDrivesPointerPan',
  'viewportScrollsNatively',
  'scrollOverflowingScreen',
  'blankTapAdvances',
  'claimBoundaryTurn',
  'tryScrollAlongAxis',
  'caretPagesAtEdge',
];

/**
 * 不分页的 mode（连续 / VN）对分页专有能力的明确语义：没有页、没有翻页动画、没有跟手
 * 与卷页，跨页句不存在。由这两个 mode 在组合时显式并入。
 */
R.unpagedSemantics = function() {
  return {
    pageInfo: function() { return null; },
    // 没有列网格，边距变了不用凑整栏宽。
    pageMarginsChanged: function() {},
    pageTurnBusy: function() { return false; },
    pendingPageTurnTarget: function() { return undefined; },
    finishPageTurnAnimation: function() {},
    curlPreview: function() { return 'limit'; },
    curlRevert: function() { return false; },
    curlFollowDragEnabled: function() { return false; },
    followDragEnabled: function() { return false; },
    followDragUpdate: function() { return false; },
    followDragEnd: function() { return null; },
    followDragCancel: function() {},
    audioCuePageSplit: function() { return null; },
    revealAudioCueTail: function() { return null; },
    dropAudioCueTail: function() {},
    // 几何持锚时进度按锚报：偏移之前的字数，钳到章总数。
    exploredCharsThroughCharOffset: function(charOffset) {
      return Math.min(charOffset, this.chapterCharTotal());
    },
    caretPagesAtEdge: function() { return false; },
  };
};

/**
 * 视口不靠原生滚动的 mode（分页 / VN）对连续滚动专有能力的明确语义：没有缩放 / 恢复
 * 两阶段重锚（-1 / false = 调用方跳过提交阶段）、没有边界拉拽跨章、没有原生滚动意图。
 */
R.nonScrollingSemantics = function() {
  return {
    viewportScrollsNatively: function() { return false; },
    touchDrivesPointerPan: function() { return false; },
    beginUiScaleReanchor: function() { return -1; },
    beginRestoreReanchor: function() { return -1; },
    commitUiScaleReanchor: function() { return false; },
    claimBoundaryTurn: function() { return false; },
    // 不靠原生滚动：没有「沿书写轴试滚」这回事，恒报未移动（调用方只在原生滚动 mode 调它）。
    tryScrollAlongAxis: function() { return {before: 0, after: 0, moved: false}; },
    noteViewportScroll: function() {},
    noteNativeScrollIntent: function() {},
  };
};

/**
 * 整章正文就在 document 里的 mode（分页 / 连续）：没有「屏克隆 → 源章节」映射，位置就是
 * document 里的位置；有声书的选择器 cue 由有声书桥按 querySelector 处理（返回 false =
 * 本 mode 不接管）；没有 VN 的点空白推进；没有「一屏」这个单位，文字领读的当前屏补报
 * 无屏可报（VN 才逐屏把句子首尾报给 Dart）。
 */
R.wholeDocumentSemantics = function() {
  return {
    documentIsScreenClone: function() { return false; },
    sourceTextPosition: function() { return null; },
    sourceTextOffsetForNode: function() { return undefined; },
    getMatchableOffset: function(node, offset) {
      return window.fushiSelection.documentMatchableOffset(node, offset);
    },
    highlightSelectorCue: function() { return false; },
    blankTapAdvances: function() { return false; },
    // 没有「一屏放不下的整块」：滚轮归翻页 / 原生滚动。
    scrollOverflowingScreen: function() { return false; },
    reportTextLeadsScreenCues: function() {},
  };
};

/** 返回 [reader] 作为 mode [modeName] 缺的方法名（空数组 = 齐全）。 */
R.missingInterface = function(reader, modeName) {
  var required = R.INTERFACE;
  var missing = [];
  for (var i = 0; i < required.length; i++) {
    var name = required[i];
    if (!reader || typeof reader[name] !== 'function') missing.push(name);
  }
  return missing;
};

/** 当前 config 选中的 mode 名（与 Dart `ReaderViewMode.storedName` 同一组值）。 */
R.modeName = function(C) {
  return C.viewMode;
};

/**
 * 安装当前 mode：调用 bundle 里登记的那个 mode 工厂。bundle 只装当前 mode 的文件，
 * 工厂不存在说明 Dart 装配出错，直接抛。
 */
window.__fushiInstallShell = function(C) {
  var name = R.modeName(C);
  var build = window.__fushiShells[name];
  if (typeof build !== 'function') {
    throw new Error('[FushiReader] engine bundle has no "' + name + '" mode');
  }
  return build(C);
};

/**
 * 宿主契约核对：缺方法时构造错误、经 onRestoreFailed 回报 Dart（不等 8 秒兜底）并抛出。
 * 由 [R.bootInitializeOnLoad] 在 boot 之前调用——mode 工厂到那时已经把方法全部装好。
 */
R.assertInterface = function(C) {
  var missing = R.missingInterface(window.fushiReader, R.modeName(C));
  if (!missing.length) return;
  var error = new Error('[FushiReader] mode "' + R.modeName(C) + '" is missing: ' + missing.join(', '));
  window.fushiBridge.emit('onRestoreFailed', String(error), C.navigationGeneration);
  throw error;
};

/**
 * 正文文本语义：可匹配字符白名单（有声书 cue 匹配、纯图片章判定、搜索、可匹配偏移的
 * 坐标系）与学习单位计数。三种 mode 只用这一份——分页 / 连续经 [R.sharedMethods] 的
 * `normalizeText` / `isMatchableChar`，VN 的内容流与 `fushiReader` 直接读它。白名单与
 * Dart `AudioTextNormalizer` 同口径（含 ゝ-ゟ、ー-ヿ：ヽ ヾ ヿ ゟ 都算可匹配）。
 */
R.textSemantics = (function() {
  // 不用 `i` 标志：大小写 A-Z / a-z / Ａ-Ｚ / ａ-ｚ 已显式列出，`/iu` 会按 Unicode 大小写折叠
  // 额外吸进 U+017F (ſ) 与 U+212A (K)，与 Rust `fold.rs::is_keepable` 产生偏差。
  var readerRegexNegated = /[^0-9A-Za-z\u{0900}-\u{0963}\u{0966}-\u{096F}\u{0971}-\u{097F}○◯々-〇〻ぁ-ゖゝ-ゟァ-ヺー-ヿ０-９Ａ-Ｚａ-ｚｦ-ﾝ\u{2E80}-\u{2EFF}\u{2F00}-\u{2FDF}\u{3400}-\u{4DBF}\u{4E00}-\u{9FFF}\u{F900}-\u{FAFF}\u{20000}-\u{2A6DF}\u{2A700}-\u{2EBE0}\u{2F800}-\u{2FA1F}\u{30000}-\u{323AF}]+/gu;
  var readerRegex = /[0-9A-Za-z\u{0900}-\u{0963}\u{0966}-\u{096F}\u{0971}-\u{097F}○◯々-〇〻ぁ-ゖゝ-ゟァ-ヺー-ヿ０-９Ａ-Ｚａ-ｚｦ-ﾝ\u{2E80}-\u{2EFF}\u{2F00}-\u{2FDF}\u{3400}-\u{4DBF}\u{4E00}-\u{9FFF}\u{F900}-\u{FAFF}\u{20000}-\u{2A6DF}\u{2A700}-\u{2EBE0}\u{2F800}-\u{2FA1F}\u{30000}-\u{323AF}]/u;
  return Object.freeze({
    readerRegexNegated: readerRegexNegated,
    readerRegex: readerRegex,
    normalizeText: function(text) {
      return String(text || '').replace(readerRegexNegated, '');
    },
    isMatchableChar: function(char) {
      return readerRegex.test(char || '');
    },
    // 统计 / 进度口径：学习单位数（与 Dart countStudyChars 逐样本对拍）。
    countChars: function(text) {
      return window.fushiStudyUnits.count(text);
    },
    countRawChars: function(text) {
      return Array.from(text || '').length;
    },
    // 正文文本节点序列的判据：ruby 注释（`rt` / `rp` / `rtc`）与不渲染的 `script` / `style`
    // 里的文字不是正文。JS 侧只在 selection.js 写一次（选区 / 可匹配偏移
    // `documentMatchableOffset` 也用它，且 selection 先于 core 装、歌词等表面只装 selection），
    // 这里转交；Rust 侧对应 `is_non_body_text`（章节纯文本、章节坐标映射表、全书搜索文本
    // 共用）。两边差一个标签，映射表就与 DOM 失步——R.reconcileTextMap 会报出来，共享夹具
    // 测试在 CI 里就红。
    isNonBodyText: function(node) {
      return window.fushiSelection.isNonBodyText(node);
    },
    // 只回答「是不是 ruby 注释」（ruby 语义用），不是正文判据。
    isFurigana: function(node) {
      return window.fushiSelection.isFurigana(node);
    },
  });
})();

/**
 * 正文文本节点的遍历器：跳过非正文子树（判据 [R.textSemantics.isNonBodyText]）。分页 / 连续
 * 的 `createWalker` 与装章时的映射表对账（[R.countDocumentText]）共用这一个，不各写过滤；
 * 实现只在 selection.js 的 `fushiSelection.bodyTextWalker`。
 */
R.bodyTextWalker = function(root) {
  return window.fushiSelection.bodyTextWalker(root);
};

/**
 * 一个文本节点在章内坐标两个口径上的计数：`{ text, studyUnits, matchableLength }`。
 * 按节点记住、取用时与节点当前文本比对，文本没变就不重数——正文遍历（[R.documentText]、
 * VN 的 contentStream）各走各的序列，但同一段文字只数一次。
 */
R.measureTextNode = (function() {
  var T = R.textSemantics;
  var measured = new WeakMap();
  return function(node) {
    var text = node.textContent || '';
    var m = measured.get(node);
    if (m && m.text === text) return m;
    m = {
      text: text,
      studyUnits: T.countChars(text),
      matchableLength: T.normalizeText(text).length
    };
    measured.set(node, m);
    return m;
  };
})();

/**
 * 当前 document 正文的文本索引：章内字数、节点起点与「第几个字在哪个节点」的唯一来源。
 * 装章对账、节点偏移表、进度定位、分页度量、滚动采样都读它，正文不变就只走一趟。
 *
 * BUG-2903：滚动中的进度回报每帧都要「视口边之前有多少字」（onReaderScroll →
 * fushiProgressDetails），旧实现每次对整章做三遍 walk——6000 个文本节点的长章桌面 Chrome
 * 实测一次 150–200ms，体感是「往下滚会卡在某处停一会」。索引只依赖 DOM 文本结构，不依赖几何。
 *
 * 失效：MutationObserver 记账，取用时同步 takeRecords 判脏，不吃异步回调的时序。只有会改变
 * 文本节点序列或其内容的变动才作废（文本改写、增删含文本节点的子树、改「是不是正文」的
 * data-fushi-chrome 标记）；插图包 wrapper、挂空的占位块这类不含文字的增删不影响任何偏移，
 * 索引照用——开章时这些都发生在第一次建索引之后。判据中的标签（isNonBodyText）改不了，
 * 祖先换了则必然是含文本子树的移动。作废即断开观察，下次取用时重建。
 *
 * [index] 的字段：
 * - `all`：全部正文文本节点（文档序，含纯空白 / 零字节点）；
 * - `nodes` / `starts`：有学习单位的文本节点与各自的章内起始字数；
 * - `offsets`：`all` 里每个节点 → 章内起始字数（WeakMap，只读）；
 * - `total` / `matchableLength`：全章两个口径的总数。
 */
R.documentText = (function() {
  var cache = null;
  var observer = null;
  function hasTextNode(node) {
    if (node.nodeType === 3) return true;
    for (var c = node.firstChild; c; c = c.nextSibling) {
      if (hasTextNode(c)) return true;
    }
    return false;
  }
  function anyHasTextNode(nodes) {
    for (var i = 0; i < nodes.length; i++) {
      if (hasTextNode(nodes[i])) return true;
    }
    return false;
  }
  function changesText(record) {
    if (record.type !== 'childList') return true;
    return anyHasTextNode(record.addedNodes) || anyHasTextNode(record.removedNodes);
  }
  function note(records) {
    if (!cache) return;
    for (var i = 0; i < records.length; i++) {
      if (!changesText(records[i])) continue;
      cache = null;
      observer.disconnect();
      return;
    }
  }
  return {
    // [createWalker]：正文遍历器工厂（缺省 [R.bodyTextWalker]；fushiReader 传自己的同名方法）。
    index: function(createWalker) {
      if (cache) note(observer.takeRecords());
      if (cache && cache.body === document.body) return cache;
      if (!observer) observer = new MutationObserver(note);
      observer.disconnect();
      observer.observe(document.body, {
        childList: true, characterData: true, subtree: true,
        attributes: true, attributeFilter: ['data-fushi-chrome']
      });
      var all = [];
      var nodes = [];
      var starts = [];
      var offsets = new WeakMap();
      var total = 0;
      var matchableLength = 0;
      var walker = createWalker ? createWalker() : R.bodyTextWalker(document.body);
      var node;
      while ((node = walker.nextNode())) {
        var m = R.measureTextNode(node);
        all.push(node);
        offsets.set(node, total);
        matchableLength += m.matchableLength;
        if (m.studyUnits <= 0) continue;
        nodes.push(node);
        starts.push(total);
        total += m.studyUnits;
      }
      cache = {
        body: document.body, all: all, nodes: nodes, starts: starts, offsets: offsets,
        total: total, matchableLength: matchableLength
      };
      return cache;
    }
  };
})();

/** 当前 document 正文（[R.bodyTextWalker] 序列）的映射表计数。 */
R.countDocumentText = function() {
  if (!document.body) return { studyUnits: 0, matchableLength: 0 };
  var index = R.documentText.index();
  return { studyUnits: index.total, matchableLength: index.matchableLength };
};

/**
 * 章节坐标映射表对账（G4）。Dart 下发的 `C.textMap` 是 Rust 清洗链在产出本文档 HTML 的
 * 同一次调用里算出的总数（`ChapterTextMap`：学习单位数、可匹配码元数）。引擎里每一条
 * 自建的正文遍历都要在建好时把自己数出的总数报进来（[traversal] 标明是哪一条）：
 * - `'document'`：install 在任何 mode 改动 DOM 之前（VN 搬节点、无缝跨章挂邻章都在 shell
 *   安装之后）建好 [R.documentText] 报上来；分页 / 连续的坐标都出自这份索引。
 * - `'vn-source'`：VN 把章节源节点搬进 sourceRoot 后按自己的 walkTextNodes 建
 *   contentStream，VN 的进度 / cue / 收藏坐标都出自它。
 * 任何一条与映射表不一致都说明它与映射表失步（解析差异、注入改了正文、某条遍历的
 * 「哪些文本算正文」判据漂了），经它换算的坐标都会错，发 `onTextMapMismatch` 让它看得见。
 * `C.textMap` 为 null（这份文档没有映射表）时不对账。
 */
R.reconcileTextMap = function(C, traversal, counted) {
  var expected = C.textMap;
  if (!expected) return;
  if (counted.studyUnits === expected.studyUnits && counted.matchableLength === expected.matchableLength) return;
  window.fushiBridge.emit('onTextMapMismatch',
    expected.studyUnits, counted.studyUnits, expected.matchableLength, counted.matchableLength, traversal);
};

/**
 * 初次恢复回执协议 + 分段计时：三种 mode 都经它拿到同一份实现（分页 / 连续经
 * [R.sharedMethods]，VN 直接合入），不各写一份。
 */
R.restoreProtocol = function(C) {
  return {
  // 跨章分段计时（JS 侧）。Dart 的 [ReaderChapterPerfTrace] 只能测到「setup 脚本注入完成
  // → onRestoreComplete 回来」这一整段（真机 ~30ms），无法区分那段里图片等待 / 字符偏移
  // 建表 / 恢复滚动 / IPC 回传各占多少。perfMark 在这几处打点，perfSnapshot 连同浏览器
  // navigation timing（responseEnd / DOMContentLoaded / load）一起随 onRestoreComplete
  // 回传给 Dart。
  //
  // 开关：`_perfOn` 由各 shell 在注入期由 Dart 侧 [ReaderChapterPerfTrace.enabled]
  // 插值写死（见两个 shell 的对象字面量）。生产路径上它恒为 false，perfMark /
  // perfSnapshot 立即 early-return：不读 performance.now()、不走
  // getEntriesByType('navigation')、不做 JSON.stringify。与 Dart 侧同一个开关，
  // 不存在「采集端常开、只 gate 消费端」的无条件热路径开销。
  _perf: {},
  perfMark: function(name) {
    if (this._perfOn !== true) return;
    try { this._perf[name] = performance.now(); } catch (e) {}
  },
  perfSnapshot: function() {
    if (this._perfOn !== true) return '';
    try {
      var out = { marks: this._perf };
      var entries = performance.getEntriesByType ? performance.getEntriesByType('navigation') : null;
      var nav = entries && entries.length ? entries[0] : null;
      if (nav) {
        out.nav = {
          resp: Math.round(nav.responseEnd),
          dcl: Math.round(nav.domContentLoadedEventEnd),
          load: Math.round(nav.loadEventEnd)
        };
      }
      return JSON.stringify(out);
    } catch (e) { return ''; }
  },
  // gap-readerjs1-2：本文档是否已经给 Dart 发过恢复回执（成功或失败）。初次恢复链
  // 只该有一个结局；notifyRestoreFailed 据此不在成功回执之后再补一条失败回执。
  _restoreReceiptSent: false,
  // 等初次恢复有结局才执行的动作（见 whenInitialRestoreSettled）。
  _initialRestoreWaiters: null,
  // fn 在本文档的初次恢复有结局（成功或失败回执已发出）之后执行；已有结局则立即执行。
  // 装章时 Dart 与引擎同一次注入的「要读落定版面」的动作（光标重锚）经它排到恢复之后，
  // 不依赖两次 evaluateJavascript 之间碰巧隔开的那一个任务。
  whenInitialRestoreSettled: function(fn) {
    if (this._restoreReceiptSent === true) {
      fn();
      return;
    }
    (this._initialRestoreWaiters || (this._initialRestoreWaiters = [])).push(fn);
  },
  _settleInitialRestore: function() {
    var waiters = this._initialRestoreWaiters;
    this._initialRestoreWaiters = null;
    if (!waiters) return;
    for (var i = 0; i < waiters.length; i++) {
      try {
        waiters[i]();
      } catch (waiterError) {
        try { if (window.console && console.error) console.error('[FushiReader] after-restore action failed', waiterError); } catch (_ignored) {}
      }
    }
  },
  // 恢复回执之后预热分页度量；只有分页 mode 有要预热的东西（mode_paginated 覆盖）。
  warmPaginationMetrics: function() {},
  // 没有翻页动画的 mode：没有在途翻页，fn 立即执行。分页 mode 由 part_page_turn 覆盖。
  whenPageTurnApplied: function(fn) {
    fn();
  },
  notifyRestoreComplete: function() {
    this._restoreReceiptSent = true;
    this.perfMark('restoreDone');
    window.fushiBridge.emit(
      'onRestoreComplete',
      this.perfSnapshot(),
      C.navigationGeneration
    );
    this.warmPaginationMetrics();
    this._settleInitialRestore();
  },
  // gap-readerjs1-2：初始化 / 初次恢复链同步抛出时的失败出口。原先异常只让
  // `Promise.all(imagePromises).then(...)` 变成无人处理的 rejected promise，
  // onRestoreComplete 永远不来，Dart 只能干等 8 秒内容就绪兜底。现在发一条带代际的
  // onRestoreFailed，Dart 立刻走与看门狗同一条失败收尾（位置机 RestoreAbandoned）。已发过回执的
  // 文档不再补发：失败只代表「还没落地的那次初次恢复」。
  notifyRestoreFailed: function(error) {
    try { if (window.console && console.error) console.error('[FushiReader] initial restore failed', error); } catch (_ignored) {}
    if (this._restoreReceiptSent === true) return;
    this._restoreReceiptSent = true;
    window.fushiBridge.emit(
      'onRestoreFailed',
      String(error && error.message ? error.message : error),
      C.navigationGeneration
    );
    this._settleInitialRestore();
  },
  // BUG-4975 续：恢复入口把「落定 + 回执」排进 setTimeout 的回调里，回调里抛的异常
  // 既不在入口返回的 promise 里，也不在初次恢复链里，回执永远不来。凡是负责发回执的
  // 延后回调都经它包一层：抛出即改发失败回执（已发过回执的文档只记 console.error）。
  _restoreCallback: function(callback) {
    var self = this;
    return function() {
      try {
        callback();
      } catch (callbackError) {
        self.notifyRestoreFailed(callbackError);
      }
    };
  },
  };
};

/** 分页 / 连续 mode 共用的状态与方法（原 `_sharedJs`）。每次安装各得一份新状态。 */
R.sharedMethods = function(C) {
  return Object.assign({
  cueWrappers: new Map(),
  cueRangesMap: new Map(),
  cueRubyElements: new Map(),
  activeCueId: null,
  readerRegexNegated: R.textSemantics.readerRegexNegated,
  readerRegex: R.textSemantics.readerRegex,
  nodeStartOffsets: new WeakMap(),
  isVertical: function() {
    return window.getComputedStyle(document.body).writingMode === "vertical-rl";
  },
  // 竖排对开（折叠屏书本姿态，reader_content_styles.dart 的 verticalSpreadCss）：竖排 +
  // multicol 行换行（column-wrap: wrap）。每页 = 一个 multicol 行，行沿块轴（vertical-rl 下
  // 从右往左）排开，一屏右页 + 左页。判据读计算样式：不支持 column-wrap 的 WebView 整条忽略
  // 那组声明，这里随之为 false，几何与翻页轴都退回竖排单条。
  isVerticalSpread: function() {
    var cs = window.getComputedStyle(document.body);
    return cs.writingMode === "vertical-rl" && cs.columnWrap === "wrap";
  },
  // 分页翻页轴：'x' = 横排（页沿 x 左→右）、'y' = 竖排单条（页沿 y 上→下）、'xr' = 竖排对开
  // （页沿 x 右→左）。xr 轴上的坐标一律归一化成「到 body 右缘的距离」、滚动量归一化成
  // −scrollLeft，于是首边 / 末边 / 页网格 / 相位与横排同构，下游算法只有一份。
  pagedAxis: function() {
    if (!this.isVertical()) return 'x';
    return this.isVerticalSpread() ? 'xr' : 'y';
  },
  // 兼容旧入参：布尔 vertical（连续 shell 仍这样传：true→'y'、false→'x'）或已解析的轴。
  pagedAxisOf: function(axisOrVertical) {
    if (axisOrVertical === 'x' || axisOrVertical === 'y' || axisOrVertical === 'xr') {
      return axisOrVertical;
    }
    return axisOrVertical ? 'y' : 'x';
  },
  // rect（client 坐标）在翻页轴上的 [start, end)：x = left/right、y = top/bottom、
  // xr = 到 body 右缘的距离（start 取 rect.right、end 取 rect.left）。
  turnSpan: function(axisOrVertical, rect) {
    var axis = this.pagedAxisOf(axisOrVertical);
    if (axis === 'xr') {
      var right = document.body.getBoundingClientRect().right;
      return { start: right - rect.right, end: right - rect.left };
    }
    return axis === 'y'
      ? { start: rect.top, end: rect.bottom }
      : { start: rect.left, end: rect.right };
  },
  // turnSpan 的批量版：调用方在循环外读好 body 右缘（xr 轴才用得到）传进来，循环内逐矩形
  // 换算不再各读一次 document.body.getBoundingClientRect()。前提是循环期间不滚动、不改
  // 排版（buildPaginationMetrics 满足）。axis 须是已解析的轴；非 xr 轴与 turnSpan 完全相同。
  turnSpanWithin: function(axis, rect, bodyRight) {
    if (axis === 'xr') return { start: bodyRight - rect.right, end: bodyRight - rect.left };
    return this.turnSpan(axis, rect);
  },
  // BUG-493 根因修复：_reanchorPending 的唯一写入口（清旗单点化，_sharedJs 两 shell 共用）。
  // true→false 转换 = 重锚 settle，那一刻 emit('onReanchorSettled')
  // 通知 Dart 补刷一次进度（webview.part.dart 注册），事件驱动替代旧的 Dart 侧 120ms×8
  // 轮询重试——setChromeInsets/updatePageSize/begin·commit 系列任何一处清旗（含 commit
  // 成功之外的逃逸路径）都会通知，进度不再锁死等 10s 轮询。
  _setReanchorPending: function(value) {
    var settled = this._reanchorPending === true && value !== true;
    this._reanchorPending = value === true;
    // 重锚落定 = 排版已按新几何落定：所有高亮的窄条层（__fushiLanes，按文字片段量出的绝对坐标）
    // 按新排版重画。
    if (settled && window.__fushiLanes) window.__fushiLanes.repaint();
    if (settled) window.fushiBridge.emit('onReanchorSettled');
  },
  // BUG-2465：重锚的落定一律排在下一帧（rAF），但页面隐藏时（macOS 窗口不可见 /
  // 隐藏、Chromium 最小化）浏览器冻结 requestAnimationFrame，`_reanchorPending` 就一直
  // 挂着——stableProgress 恒 null、位置永不落库、账本永不 arrive，直到窗口回到前台。
  // 隐藏时改用 setTimeout(0)：没有可见帧可等，布局在隐藏文档里照常可读，立刻落定。
  _reanchorFrame: function(fn) {
    if (document.hidden === true) { setTimeout(fn, 0); return; }
    requestAnimationFrame(fn);
  },
  // wave1 去重：content-box 尺寸探针（body clientWidth/Height 扣 padding）。曾在分页/连续
  // 两 shell 尾部各挂一份逐字相同的 window.fushiReader._contentSize = function(){...}；上移进
  // _sharedJs 作对象字面量属性，两 shell 经 $_sharedJs 各得一份、字节等价（_imageMaxBox 经
  // this._contentSize() 调用，属性先于 initialize 求值，定义先于使用）。
  _contentSize: function() {
    var cs = getComputedStyle(document.body);
    var pl = parseFloat(cs.paddingLeft) || 0;
    var pr = parseFloat(cs.paddingRight) || 0;
    var pt = parseFloat(cs.paddingTop) || 0;
    var pb = parseFloat(cs.paddingBottom) || 0;
    return { w: (document.body.clientWidth || window.innerWidth) - pl - pr, h: (document.body.clientHeight || window.innerHeight) - pt - pb };
  },
  // TODO-1285（图片挤压根因修复）：每页多列(pageColumns>=2)时 multicol 把「turn 轴」
  // （横排=宽 / 竖排=高）切成 N 个子列，但图片 max 约束过去恒用整 content-box（cs.w/cs.h）
  // → 整页插图按整页 turn 轴撑开，远超单个子列 → 溢出本列、盖住相邻列正文（用户报「图片
  // 被挤压」的真相：宽插图横跨两列压字）。修复：turn 轴的图片 max 改用**浏览器 used 子列宽**
  // getComputedStyle(body).columnWidth（与 getScrollContext 读的同一权威真值：横排=子列宽、
  // 竖排=子列高），图片正好落进本列不越界；block 轴（横排=高 / 竖排=宽）仍用整 content-box
  // （每列在 block 轴填满整页），不变。仅当 used 子列明显窄于整轴（真 pageColumns>=2）才夹到
  // 子列；单列 / 连续 / VN（无 column-count → columnWidth=='auto'→NaN，或子列≈整轴）回退整轴、
  // 与旧 cs.w/cs.h 字节等价（零回归，不碰 TODO-729/753/792 分页几何）。ratio 恒作用在宽（与旧同）。
  // BUG-2652：setChromeInsets 的重锚只为补偿「inset 改变 → body padding 改变 → 重排」。
  // 下发的 inset 与已生效的变量逐值相同、图片盒也不变时根本没有重排，采样首字锚
  // 只会读到**尚未落定的视口**：iOS 上同一个 WKWebView 原地换章（切滚动/分页模式等
  // 结构性重载）后，恢复滚动刚写下去的头几帧里原生侧会让 scrollX/scrollY 瞬时读成 0，
  // 此刻采到的锚就是章首，rAF 里 scrollToCharOffset(0) 便把用户钉回章首并落库。
  // 这里判「无变化」，调用方直接返回——不采样、不置旗、不动 metrics。
  _chromeInsetsUnchanged: function(topPx, bottomPx, leftPx, rightPx) {
    return window.__fushiReaderGeometry.chromeInsetsAre(topPx, bottomPx, leftPx, rightPx) &&
        R.imageBox.matches(this._imageMaxBox());
  },
  // 几何 / 样式变了之后按当前 content-box 重算图片上限（写入口见 R.imageBox）。
  _resetImageMaxVars: function() {
    R.imageBox.set(this._imageMaxBox());
  },
  _imageMaxBox: function() {
    var cs = this._contentSize();
    var ratio = (typeof this._imageWidthRatio === 'number') ? this._imageWidthRatio : 1;
    var vertical = this.isVertical();
    var turnFull = vertical ? cs.h : cs.w;
    var usedColW = parseFloat(getComputedStyle(document.body).columnWidth);
    var multicol = usedColW > 0 && usedColW < turnFull - 1;
    // block：一页在块轴上的尺寸（竖排 = 页宽、横排 = 页高），翻页模式的插图页（BUG-6035，
    // ReaderContentStyles.paginatedIllustrationPageCss）用它把插图块撑满一页再居中。与图片
    // 上限同一处推导，对开 / 多栏 / chrome inset 变化时两者一起变。向下取整：撑满的块不得
    // 因亚像素比列大而被挤成两页。
    if (vertical) {
      var h = multicol ? Math.round(usedColW) : cs.h;
      // 竖排对开：一页的宽 = multicol 行的块向尺寸 column-height（半个 content-box 宽），
      // 宽插图按整 content-box 撑开会压过中缝盖到另一页。没有 column-height（未对开 /
      // WebView 不支持 → 'auto' 或 undefined → NaN）时原样用整 content-box 宽。
      var spreadW = parseFloat(getComputedStyle(document.body).columnHeight);
      var w = spreadW > 0 && spreadW < cs.w ? spreadW : cs.w;
      return { w: Math.max(1, Math.floor(w * ratio)), h: Math.max(1, h), block: Math.max(1, Math.floor(w)) };
    }
    var w = multicol ? usedColW : cs.w;
    return { w: Math.max(1, Math.floor(w * ratio)), h: Math.max(1, cs.h), block: Math.max(1, Math.floor(cs.h)) };
  },
  isFurigana: function(node) {
    return R.textSemantics.isFurigana(node);
  },
  normalizeText: function(text) {
    return R.textSemantics.normalizeText(text);
  },
  // 统计 / 进度口径：学习单位数（无空格文字按码点、空格分词文字按连续串）。与 Dart
  // countStudyChars 逐样本对拍（study_char_count_parity_test.dart）。**不要**改回
  // normalizeText——那套白名单是有声书 cue 匹配与纯图片章判定的坐标系，见
  // reader_study_unit_script.dart 的「与匹配 / 归一化的分界」。
  countChars: function(text) {
    return R.textSemantics.countChars(text);
  },
  isMatchableChar: function(char) {
    return R.textSemantics.isMatchableChar(char);
  },
  // TODO-630 / BUG-366：sasayaki 高亮运行期把 cue 原文 needle 在实时 DOM 归一化全文
  // full 里做 full.indexOf(needle) 重定位（BUG-060）。匹配坐标系（Dart
  // AudioTextNormalizer.normalize）除剥非白名单字符外还做**值折叠**（片假名→平假名 /
  // 大小写折叠 / 全角→ASCII / 半角片假名→全角片假名）；JS 这边过去只剥不折，于是
  // 折叠类书（SRT 片假名 vs EPUB 平假名、全角 vs 半角）needle 在 full 里 indexOf 落空
  // → 回落 hint → 高亮看似「不显示/错位」。下面 foldCodePoint 与 AudioTextNormalizer
  // 的值转换严格同口径。所有折叠都是单 BMP 码元→单 BMP 码元（1:1 码元），因此
  // buildSasayakiNormIndex 的逐码元 map 粒度（代理对 push 两条）保持不变。
  // 码点折叠表与实现只在 kSentenceAudioRelocationJs 写一次（VN 的 cue 重定位同用）。
  foldCodePoint: function(cp) {
    return window.fushiSentenceAudioRelocation.foldCodePoint(cp);
  },
  foldNormalize: function(text) {
    return window.fushiSentenceAudioRelocation.foldText(this.normalizeText(text));
  },
  scrollToProgressContinuous: function(progress) {
    var targetNode = this.findNodeAtProgress(progress);
    if (targetNode && targetNode.parentElement) {
      targetNode.parentElement.scrollIntoView({
        block: progress >= 0.999999 ? 'end' : 'start',
        inline: 'nearest',
        behavior: 'instant'
      });
    }
  },
  findNodeAtProgress: function(progress) {
    var index = this._textIndex();
    var nodes = index.nodes;
    var slot = this._textIndexSlot(index, Math.ceil(index.total * progress));
    if (slot < 0) return null;
    // BUG-5015：落点只能取**画出来了**的文本。计数口径（与 calculateProgress / 度量的
    // totalChars 同源）含没有排版盒的文本节点（正文里的 <script> / <style>、书自带
    // display:none 的元素），目标字落在这种节点上时它没有任何矩形：分页 getRect 退回
    // 全零的包围盒，锚 = 0 + 当前滚动量，落点变成「调用前停在哪页」的函数（竖排
    // contentStart > gap 时每落一次还再退一页）；连续的 scrollIntoView 对它是空操作。
    // 进度把这段字算在下一个画出来的节点之前（progressStops 只给有矩形的节点立桩），
    // 所以往后取第一个画出来的节点；后面全都没画出来时取前面最近的一个。
    for (var i = slot; i < nodes.length; i++) {
      if (this.renderedTextStartRect(nodes[i])) return nodes[i];
    }
    for (var j = slot - 1; j >= 0; j--) {
      if (this.renderedTextStartRect(nodes[j])) return nodes[j];
    }
    return null;
  },
  // 文本节点第一个画出来的片段（宽高都 > 0）的 client rect；节点没有排版盒（祖先
  // display:none、<script> / <style> 正文）或只剩塌缩空白时返回 null。与
  // buildPaginationMetrics 给 progressStops 立桩的「节点首片段」同口径。
  renderedTextStartRect: function(node) {
    var range = document.createRange();
    range.selectNodeContents(node);
    var rects = range.getClientRects();
    for (var i = 0; i < rects.length; i++) {
      if (rects[i].width > 0 && rects[i].height > 0) return rects[i];
    }
    return null;
  },
  scrollToProgressPaged: function(context, progress) {
    if (context.pageSize <= 0 || progress <= 0) {
      this.setPagePosition(context, this.contentFirstPageScroll(context));
      return;
    }
    if (progress >= 0.99) {
      this.setPagePosition(context, Math.max(0, this.contentLastPageScroll(context)));
      return;
    }
    var targetNode = this.findNodeAtProgress(progress);
    // BUG-5015：锚取节点第一个画出来的片段，不经 getRect 的包围盒兜底——那个兜底对
    // 没有排版盒的文本给全零矩形，锚就退化成当前滚动量。
    var rect = targetNode ? this.renderedTextStartRect(targetNode) : null;
    if (rect) {
      var scroll = this.getPagePosition(context);
      var anchor = this.turnSpan(context.axis, rect).start + scroll;
      this.setPagePosition(context, this.alignToPage(context, anchor));
    }
  },
  // ── 迟到图片的语义重锚（TODO-1229 案B 的一般化 · BUG-1140 第二轮）─────────
  //
  // 恢复落点由「章内**语义锚**」定义：精确字符偏移（restoreToCharOffset）、粗粒度
  // progress（restoreProgress —— progressStops 同样是字符域）、或 fragment 目标元素。
  // 这三种锚本身与图片是否已 decode 无关，但把锚**换算成 scroll** 的那一步依赖当下
  // 几何：锚之前若有尚未 load 的图（0×0），换算结果就少了那些图的高度。图片随后
  // load、几何后移，冻结的 scroll 便指向别的内容——用户看到的位置漂了，随后
  // onReaderScroll 还会把这个漂掉的读数落库。
  //
  // 修法不是「恢复前等图片」（那正是要消除的整个加载周期），而是**图片 load 后按同一个
  // 语义锚重算一次**：终态与「图片本来就在」等价。仅在恢复落地后、用户尚未翻页的窗口内
  // 有效（paginate 清资格），且只由真正改变几何的 block 图 load 触发。重锚是程序化滚动，
  // 走既有 onReaderScroll 通道把**修正后**的位置落库（既有 >=0.99 章末重锚同一条路）。
  //
  // BUG-2744：锚是「阅读器**当前**正在展示的语义目标」，不是「本章打开时的落点」。程序化
  // 揭示（有声书跟读 highlightSentenceAudioCue → revealElement、跨插图暂停
  // __fushiRevealTarget、搜索命中）一旦把视口带到新目标，目标就换了——分页 scrollToRange /
  // 连续 scrollToTarget 在这里登记 {target}（Range 或元素），替换恢复锚。否则跟读翻过几页后
  // 前方的图才 load，重锚把视口拽回开章那页（横排听书「插图位置闪一下、图被跳过」）；跨图
  // 暂停时滚到尚未 load 的插图（0 尺寸占位），load 后又对齐回那张图而不是停在错页。
  registerImageLateAnchor: function(anchor) {
    this.clearImageLateAnchor();
    if (!anchor) return;
    if (typeof anchor.charOffset === 'number') {
      this.__imgReanchorCharOffset = anchor.charOffset;
      this.__imgReanchorCharOffsetEnd = anchor.endCharOffset;
    } else if (typeof anchor.progress === 'number') {
      this.__imgReanchorProgress = anchor.progress;
    } else if (anchor.fragment) {
      this.__imgReanchorFragment = anchor.fragment;
    } else if (anchor.target) {
      // Range 是活的（DOM 变动后边界自动跟随，迟到的图 load 被包进 .block-img-wrapper 后仍选中
      // 那张图），复制一份避免与调用方共用（搜索把同一个 Range 交给了 CSS.highlights）。
      this.__imgReanchorTarget = typeof anchor.target.cloneRange === 'function'
        ? anchor.target.cloneRange() : anchor.target;
    }
  },
  clearImageLateAnchor: function() {
    // 明确导航替换语义落点；分页的旧几何回调不能再把用户拉回去。
    this._invalidateGeometryReanchor();
    // 锚代际：每次替换 / 清除都 +1。延后执行的回调（分页 _alignRangeToPage 的下一帧复核）
    // 凭它判断「我落页时的那个目标还是不是当前目标」，不是就不再写位置（BUG-4808）。
    this.__imgAnchorGen = (this.__imgAnchorGen || 0) + 1;
    this.__imgReanchorProgress = null;
    this.__imgReanchorCharOffset = null;
    this.__imgReanchorCharOffsetEnd = -1;
    this.__imgReanchorFragment = null;
    this.__imgReanchorTarget = null;
  },
  // BUG-2744 审查：**恢复锚**（BUG-2652 连续 beginRestoreReanchor 读的那一个）与上面的迟到
  // 图片锚分开存。图片锚会被程序化揭示替换（跟读 / 跨图 / 搜索的 {target}），而「播放中恢复
  // 完成」时 Dart 先同步下发跟读揭示（_onRestoreComplete → _updateCurrentCue → highlight
  // evaluateJavascript），之后才调 beginRestoreReanchor——两次 JS 按 FIFO，揭示总是先到。
  // 共用一个字段时揭示把字符锚换成 {target}，begin 退回现场采样，iOS 同一 WKWebView
  // 头几帧 scroll 读 0 → 采到章首 → commit 钉回章首并落库（BUG-2652 回归）。
  // 不变量：只由恢复入口（restoreToCharOffset 精确锚写入；restoreProgress / jumpToFragment /
  // 越界回退写 null）与用户翻页 paginate（写 null）改写；揭示、迟到图片重锚都不碰它。
  _setRestoreCharAnchor: function(charOffset, endCharOffset) {
    this.__restoreCharOffset = typeof charOffset === 'number' ? charOffset : null;
    this.__restoreCharOffsetEnd = endCharOffset;
  },
  // BUG-2748：捕获阶段只认领滚动意图，放弃迟到图片锚与恢复锚。
  // 输入不代表位移：手柄 touchmove、边界 wheel、滚动条 pointerdown 都可能没滚动。
  // 选区只在真实滚动坐标变化或成功翻页后清理，不能在 target 手柄监听前清掉它。
  noteUserScroll: function() {
    this.clearImageLateAnchor();
    this._setRestoreCharAnchor(null);
  },
  // 连续滚动保留活动拖选；显式翻页 / 分页程序化换页则结束旧拖选会话。
  // shell 决定失效语义，selection 模块负责完整清理及 Flutter 通知。
  _clearSelectionOnViewportChange: function(force) {
    // 鼠标没动，只是它下面换了字：只复位悬停查词的去重锚，位置留着。
    if (typeof window.__fushiResetHoverAnchor === 'function') {
      window.__fushiResetHoverAnchor();
    }
    var s = window.fushiSelection;
    if (force && s && typeof s.clearSelection === 'function') {
      s.clearSelection();
    } else if (s && typeof s.clearSelectionOnViewportChange === 'function') {
      s.clearSelectionOnViewportChange();
    }
  },
  reapplyImageLateAnchor: function() {
    // 卷页预览中（正文暂时落在相邻页、用户还没决定翻不翻）：先记下，提交即作废、
    // 回卷后由 curlRevert 补做，不在预览页上把视口拽走。
    if (this._curl) {
      this._curlLateAnchorPending = true;
      return false;
    }
    // 迟到图片按已登记目标重新定位；旧的几何采样锚不再拥有当前位置。
    if (this.__imgReanchorTarget || this.__imgReanchorFragment ||
        (typeof this.__imgReanchorCharOffset === 'number' && this.__imgReanchorCharOffset > 0) ||
        typeof this.__imgReanchorProgress === 'number') {
      this._invalidateGeometryReanchor();
    }
    // BUG-2744：程序化揭示的目标——对齐回这个目标本身（分页落到它起始边所在页；连续按
    // 跟读同一套安全带判据滚回可见），绝不回退到开章落点。怎么落由 mode 的
    // _alignLateAnchor* 回答（分页 / 连续各实现一份）。
    var target = this.__imgReanchorTarget;
    if (target) {
      this._alignLateAnchorTarget(target);
      return true;
    }
    var co = this.__imgReanchorCharOffset;
    if (typeof co === 'number' && co > 0) {
      this._alignLateAnchorCharOffset(co, this.__imgReanchorCharOffsetEnd);
      return true;
    }
    if (this.__imgReanchorFragment) {
      return this.alignToFragmentTarget(this.__imgReanchorFragment);
    }
    var p = this.__imgReanchorProgress;
    if (typeof p !== 'number') return false;
    return this._alignLateAnchorProgress(p);
  },
  createWalker: function(rootNode) {
    return R.bodyTextWalker(rootNode || document.body);
  },
  // 一组行盒里第一个真有面积的；都没有面积时给第一个（折叠 / 不可见的，由调用方按零尺寸处理），
  // 空列表给 undefined。句子从行首起排时，WebKit 会先报一个留在上一行（上一栏 / 上一页）末尾的
  // 零宽矩形，拿它当落点会把听书翻到错的页（反馈 AIm4f112jP）。
  firstPaintedRect: function(rects) {
    for (var i = 0; i < rects.length; i++) {
      if (rects[i].width > 0 && rects[i].height > 0) return rects[i];
    }
    return rects[0];
  },
  getRect: function(target) {
    return this.firstPaintedRect(target.getClientRects()) || target.getBoundingClientRect();
  },
  // 节点偏移表就是章内文本索引的 offsets（正文没变时重复调用不再走章）。
  buildNodeOffsets: function() {
    this.nodeStartOffsets = this._textIndex().offsets;
    if (this.paginationMetrics !== undefined) this.paginationMetrics = null;
  },
  // 章内文本索引（唯一实现 [R.documentText]，失效规则见那里）。
  _textIndex: function() {
    var self = this;
    return R.documentText.index(function() { return self.createWalker(); });
  },
  // 第 charOffset 个学习单位所在节点在 index.nodes 里的下标；越界（含 NaN）返 -1。零字节点
  // 不在 nodes 里，结果与逐节点累加的「第一个 running + 字数 > charOffset 的节点」相同。
  _textIndexSlot: function(index, charOffset) {
    if (!(charOffset < index.total)) return -1;
    var starts = index.starts;
    var lo = 0;
    var hi = starts.length - 1;
    while (lo < hi) {
      var mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= charOffset) lo = mid;
      else hi = mid - 1;
    }
    return lo;
  },
  // BUG-492 (TODO-1053 Bug A) 越界判据（分页/连续共用，_sharedJs）：charOffset 是否落在
  // 本章可匹配字符总数之内。恢复端用它护住旧脏收藏——写入端曾把某句错记成相邻章
  // sectionIndex，恢复加载错章后 charOffset 可能超本章字符总数 → 定位静默失败停错位。
  // 越界即回退章首（确定性落点）而非静默停。与 scrollToCharOffset 的走查同口径
  // （countChars / createWalker，furigana 已 REJECT）。>=0 且在范围内返 true。
  charOffsetInRange: function(charOffset) {
    if (typeof charOffset !== 'number' || charOffset < 0) return false;
    return charOffset < this._textIndex().total;
  },
  // 章内第 charOffset 个学习单位落在哪个文本节点：返 {node, remaining}（remaining = 该节点内
  // 目标单位之前的单位数），越界返 null。分页 scrollToCharOffset 与 charOffsetOnCurrentPage
  // 共用这一份走查（countChars / createWalker 口径，furigana 已 REJECT）——两处各写一份时
  // 只改一处就会让「落页」与「页上校验」对同一个偏移给出不同的字。
  textNodeAtCharOffset: function(charOffset) {
    if (typeof charOffset !== 'number' || charOffset < 0) return null;
    var index = this._textIndex();
    var slot = this._textIndexSlot(index, charOffset);
    if (slot < 0) return null;
    return { node: index.nodes[slot], remaining: charOffset - index.starts[slot] };
  },
  // WebKit vertical text can give a collapsed caret range an all-zero rect,
  // even for an off-screen character. Measure that character instead; treating
  // the empty rect as a real origin restores every saved anchor to chapter start.
  characterAnchorRect: function(range) {
    var rect = range.getBoundingClientRect();
    if (rect.width > 0 || rect.height > 0) return rect;
    return this.characterGlyphRect(range);
  },
  // BUG-3431：量 range 起点那个字本身的字形盒。塌缩光标落在软换行处时，Chromium 把它
  // 算到上一列 / 上一行的末尾；拿它对齐视口首边，恢复就整列落在上一列，重开一次退一列。
  characterGlyphRect: function(range) {
    var node = range.startContainer;
    if (!node || node.nodeType !== 3) return null;
    var text = node.textContent || '';
    var start = range.startOffset;
    if (start >= text.length) return null;
    var glyph = range.cloneRange();
    // A learning-unit boundary can precede collapsed whitespace. Skip its
    // empty boxes, measuring one code point at a time rather than a union rect.
    while (start < text.length) {
      var end = start + (text.codePointAt(start) > 0xFFFF ? 2 : 1);
      glyph.setStart(node, start);
      glyph.setEnd(node, end);
      var rects = glyph.getClientRects();
      for (var i = 0; i < rects.length; i++) {
        if (rects[i].width > 0 && rects[i].height > 0) return rects[i];
      }
      start = end;
    }
    return null;
  },
  // TODO-736 A-1：连续模式进度的「字符级」分子。移植安卓 reader-continuous.js
  // countCharsBeforeViewport（:92-151）：返回本文本节点里**已滚出视口首边**的可匹配字符
  // 数（与 countChars / isMatchableChar 同口径作分子，calculateProgress 总字符作分母）。
  // 旧连续 calculateProgress 是「整节点 in/out」段落级粗粒度——节点只要有一像素还在视口
  // 就把整节点算未读，跨视口的长节点进度按整节点跳变 → 滚动模式进度感觉「没保存/不动」。
  // 这里对整节点先用 getClientRects 的并集矩形做三态短路（全过=满、全未过=0），仅当节点
  // 跨视口首边时才逐字二分定位首个仍可见字符，O(log n) 不全量遍历。空/零尺寸矩形跳过
  // （图片/折叠盒），代理对用 codePointAt/fromCodePoint 迭代（与 buildSasayakiNormIndex
  // 的码元处理一致），createWalker 已排除 rt/rp 振假名（分子分母同套，不重复计数）。
  //
  // 可选 edge（viewport 量纲）：缺省 = 视口**首边**（横排 0 / 竖排 window.innerWidth），
  // 显式传入时 = 任意边（连续 getLastVisibleCharOffset 传末边：横排 window.innerHeight /
  // 竖排 0）。两条边沿同一个连续滚动轴测量。分页的横排沿 x 翻栏、竖排可能沿 y 翻栏，
  // 不可把连续模式的 vertical 当成分页翻栏轴。
  countCharsBeforeViewport: function(node, vertical, edge) {
    var text = node.textContent || '';
    var totalChars = this.countChars(text);
    if (totalChars <= 0) return 0;
    var atFirstEdge = edge === undefined;
    if (atFirstEdge) edge = vertical ? window.innerWidth : 0;
    var range = document.createRange();
    range.selectNodeContents(node);
    var rects = range.getClientRects();
    if (!rects.length) return 0;
    var minStart = Infinity;
    var maxEnd = -Infinity;
    for (var i = 0; i < rects.length; i++) {
      var rect = rects[i];
      if (rect.width <= 0 || rect.height <= 0) continue;
      var start = vertical ? rect.left : rect.top;
      var end = vertical ? rect.right : rect.bottom;
      minStart = Math.min(minStart, start);
      maxEnd = Math.max(maxEnd, end);
    }
    if (vertical) {
      if (minStart >= edge) return totalChars;
      if (maxEnd <= edge || minStart === Infinity) return 0;
    } else {
      if (maxEnd <= edge) return totalChars;
      if (minStart >= edge || minStart === Infinity) return 0;
    }
    var offsets = [];
    var prefixCounts = [0];
    var count = 0;
    var offset = 0;
    while (offset < text.length) {
      offsets.push(offset);
      var char = String.fromCodePoint(text.codePointAt(offset));
      // 学习单位在**串尾**结算，判据吃位置而不是单个字符（见 reader_study_unit_script.dart）。
      if (window.fushiStudyUnits.isUnitEnd(text, offset)) count += 1;
      offset += char.length;
      prefixCounts.push(count);
    }
    var low = 0;
    var high = offsets.length - 1;
    var firstVisible = offsets.length;
    while (low <= high) {
      var mid = Math.floor((low + high) / 2);
      var passed = this.isTextOffsetBeforeViewport(node, offsets[mid], text, vertical, edge);
      if (passed) {
        low = mid + 1;
      } else {
        firstVisible = mid;
        high = mid - 1;
      }
    }
    return prefixCounts[firstVisible];
  },
  // TODO-736 A-1：连续模式单字符是否已完全越过指定边（横排向下，竖排从右往左）。
  // 移植安卓 isTextOffsetBeforeViewport（:142-151）。零尺寸矩形（折叠/不可见）当未过，
  // 让二分把视口首边收敛到首个**真正可见**字符。
  isTextOffsetBeforeViewport: function(node, offset, text, vertical, edge) {
    var char = String.fromCodePoint(text.codePointAt(offset));
    if (!char) return false;
    var range = document.createRange();
    range.setStart(node, offset);
    range.setEnd(node, offset + char.length);
    var rect = this.getRect(range);
    if (!rect || rect.width <= 0 || rect.height <= 0) return false;
    return vertical ? rect.left >= edge : rect.bottom <= edge;
  },
  // TODO-773 P0：分页版 getFirstVisibleCharOffset 的扫描兜底。竖排切字号/字体/主题后
  // 页顶常落 ruby / 图片 / 折叠盒 → caretRangeFromPoint 返 null → 分页版三个失败出口
  // 裸 return -1 → beginStyleReanchor 返 -1 → Dart 跳过 commit → CSS 已换但 scrollTop
  // 停残值不滚回 → 文字漂移。连续版在相同三失败点早已回退 firstVisibleCharOffsetByScan，
  // 但**不能裸抄连续版**：连续版沿书写轴的块方向滚动（横排上下 / 竖排左右），首边是
  // window 量纲的 0 / window.innerWidth；分页是 CSS multicol 沿**翻页轴**排列（与
  // getScrollContext / buildPaginationMetrics 同轴：横排列沿 x 左→右、scrollLeft 翻页；
  // 竖排列沿 y 上→下、scrollTop 翻页），前页在横排的**左侧** / 竖排的**上方**，首边是
  // body content-box 的起点（横排 padding-left / 竖排 padding-top，与分页 caret 探点
  // `pl + 2` / `pt + 2` 同量纲）。
  //
  // BUG-2492：此前这三件套抄了连续版的轴（横排比 rect.bottom<=0、竖排比
  // rect.left>=body.clientWidth），在分页几何下前页永远不满足「在首边之前」→ 逐节点累加
  // 恒为 0 → 兜底把任何页都报成章首 0。重锚路径被 scrollToCharOffset 的 `<=0 → 保当前页`
  // 掩住看不出来；统计接入后（fushiProgressDetails 第三/四段）页首角落在插图 / 空行时
  // 整段 [0, 页尾) 被当成本页可见区间，翻走一次就把几千字前文计成已读。仅分页 shell 调用。
  //
  // 走章内文本索引二分（与连续 shell 的 _charsBeforeEdge 同构，只换成翻页轴）：multicol 里
  // 文本节点按文档序沿翻页轴单调排开，二分出第一个不整段在首边之前的节点，再从它起逐个
  // 累加跨边节点的局部计数，遇到整段在首边之后即止。每次只量 O(log n) 个节点的几何。
  firstVisibleCharOffsetByScanPaged: function() {
    var axis = this.pagedAxis();
    var firstEdge = this.pagedFirstEdge(axis);
    var index = this._textIndex();
    var nodes = index.nodes;
    var n = nodes.length;
    if (n === 0) return 0;
    var lo = 0;
    var hi = n;
    while (lo < hi) {
      var mid = (lo + hi) >> 1;
      var j = mid;
      var side = null;
      while (j < hi && (side = this._textNodeTurnSide(nodes[j], axis, firstEdge)) === null) j++;
      if (side === null || side >= 0) hi = mid;
      else lo = j + 1;
    }
    if (lo >= n) return index.total;
    var explored = index.starts[lo];
    for (var k = lo; k < n; k++) {
      var kSide = this._textNodeTurnSide(nodes[k], axis, firstEdge);
      if (kSide === null) continue;
      if (kSide > 0) break;
      explored += this.countCharsBeforeViewportPaged(nodes[k], axis, firstEdge);
    }
    return explored;
  },
  // 文本节点沿翻页轴相对首边的位置：-1 整段在首边之前 / 0 跨边 / 1 整段在首边之后 /
  // null 无几何。判据与 countCharsBeforeViewportPaged 的两个早返回逐条同口径。
  _textNodeTurnSide: function(node, axis, firstEdge) {
    var range = document.createRange();
    range.selectNodeContents(node);
    var rects = range.getClientRects();
    var minStart = Infinity;
    var maxEnd = -Infinity;
    for (var i = 0; i < rects.length; i++) {
      var rect = rects[i];
      if (rect.width <= 0 || rect.height <= 0) continue;
      var span = this.turnSpan(axis, rect);
      if (span.start < minStart) minStart = span.start;
      if (span.end > maxEnd) maxEnd = span.end;
    }
    if (minStart === Infinity) return null;
    if (maxEnd <= firstEdge) return -1;
    if (minStart >= firstEdge) return 1;
    return 0;
  },
  // 分页翻页轴上「当前页 content-box 起点」（body-relative）：横排 = padding-left、竖排 =
  // padding-top、竖排对开（xr，到 body 右缘的距离）= padding-right。前页的末列在它之前
  // （中间还隔一个列 / 行间距），当前页的首列从它开始。
  // 分页 caret 探点（getFirstVisibleCharOffset 的 `pl + 2` / `pt + 2`）与扫描兜底、
  // 页上校验（charOffsetOnCurrentPage）都以它为首边，三处同量纲。
  // 入参是翻页轴（pagedAxis），兼容旧的布尔 vertical（pagedAxisOf）。
  pagedFirstEdge: function(axisOrVertical) {
    var axis = this.pagedAxisOf(axisOrVertical);
    var cs = getComputedStyle(document.body);
    if (axis === 'xr') return parseFloat(cs.paddingRight) || 0;
    return axis === 'y'
      ? (parseFloat(cs.paddingTop) || 0)
      : (parseFloat(cs.paddingLeft) || 0);
  },
  // 分页翻页轴上「当前页 content-box 终点」（body-relative）：横排 = clientWidth −
  // padding-right、竖排 = clientHeight − padding-bottom、竖排对开（xr）= clientWidth −
  // padding-left（一屏两页的左页左缘，到 body 右缘的距离）。下一页的首列在它之后。
  pagedLastEdge: function(axisOrVertical) {
    var axis = this.pagedAxisOf(axisOrVertical);
    var cs = getComputedStyle(document.body);
    if (axis === 'xr') {
      return document.body.clientWidth - (parseFloat(cs.paddingLeft) || 0);
    }
    return axis === 'y'
      ? document.body.clientHeight - (parseFloat(cs.paddingBottom) || 0)
      : document.body.clientWidth - (parseFloat(cs.paddingRight) || 0);
  },
  // TODO-773 P0：countCharsBeforeViewport 的分页版（body-relative 首边）。与连续版逐字
  // 二分定位同算法，只换轴：分页「在首边之前」= 沿翻页轴落在当前页 content-box 起点之前
  // （turnSpan(axis).end <= firstEdge：横排 rect.right、竖排 rect.bottom、竖排对开到右缘的
  // 距离，BUG-2492），其余三态短路、零尺寸跳过、代理对迭代全部一致。
  countCharsBeforeViewportPaged: function(node, axis, firstEdge) {
    var text = node.textContent || '';
    var totalChars = this.countChars(text);
    if (totalChars <= 0) return 0;
    var range = document.createRange();
    range.selectNodeContents(node);
    var rects = range.getClientRects();
    if (!rects.length) return 0;
    var minStart = Infinity;
    var maxEnd = -Infinity;
    for (var i = 0; i < rects.length; i++) {
      var rect = rects[i];
      if (rect.width <= 0 || rect.height <= 0) continue;
      // 翻页轴：横排 x（列左→右）、竖排 y（列上→下）、竖排对开 xr（页右→左）。
      var span = this.turnSpan(axis, rect);
      minStart = Math.min(minStart, span.start);
      maxEnd = Math.max(maxEnd, span.end);
    }
    if (maxEnd <= firstEdge) return totalChars;
    if (minStart >= firstEdge || minStart === Infinity) return 0;
    var offsets = [];
    var prefixCounts = [0];
    var count = 0;
    var offset = 0;
    while (offset < text.length) {
      offsets.push(offset);
      var char = String.fromCodePoint(text.codePointAt(offset));
      // 学习单位在**串尾**结算，判据吃位置而不是单个字符（见 reader_study_unit_script.dart）。
      if (window.fushiStudyUnits.isUnitEnd(text, offset)) count += 1;
      offset += char.length;
      prefixCounts.push(count);
    }
    var low = 0;
    var high = offsets.length - 1;
    var firstVisible = offsets.length;
    while (low <= high) {
      var mid = Math.floor((low + high) / 2);
      if (this.isTextOffsetBeforeViewportPaged(node, offsets[mid], text, axis, firstEdge)) {
        low = mid + 1;
      } else {
        firstVisible = mid;
        high = mid - 1;
      }
    }
    return prefixCounts[firstVisible];
  },
  // TODO-773 P0：isTextOffsetBeforeViewport 的分页版（body-relative 首边）。沿翻页轴判
  // 该字是否整个落在当前页 content-box 起点之前：横排 rect.right<=firstEdge（=padding-left）、
  // 竖排 rect.bottom<=firstEdge（=padding-top）、竖排对开到右缘的距离 <= firstEdge
  // （=padding-right）（BUG-2492：不是连续版的 bottom<=0 / left>=clientWidth）。
  // axis 兼容布尔 vertical：连续 shell 的 countCharsBeforeViewport 传任意边时仍按布尔调用。
  isTextOffsetBeforeViewportPaged: function(node, offset, text, axis, firstEdge) {
    var char = String.fromCodePoint(text.codePointAt(offset));
    if (!char) return false;
    var range = document.createRange();
    range.setStart(node, offset);
    range.setEnd(node, offset + char.length);
    var rect = this.getRect(range);
    if (!rect || rect.width <= 0 || rect.height <= 0) return false;
    return this.turnSpan(axis, rect).end <= firstEdge;
  },
  // BUG-2492：章内偏移 [charOffset] 处那个学习单位是否画在**当前页**上（沿翻页轴与
  // 当前页 content-box [firstEdge, lastEdge) 相交）。fushiProgressDetails 把
  // getFirstVisibleCharOffset 的结果当可见区间起点喂统计账本，而该函数的三条兜底
  // （caret 失败 / 探点落元素 / 节点基址缺失）各自算出的偏移只保证「尽力」，不保证在
  // 本页；起点若不在本页，[起点, 页尾) 就不是一页而是一整段前文，翻走一次整段入账
  // （iOS 真机一页记了 5172 字）。走 scrollToCharOffset 同款的逐节点走查定位到字、取
  // 其 rect 校验；定位不到 / 零尺寸都按「不在本页」返 false——统计宁可不计。
  charOffsetOnCurrentPage: function(charOffset) {
    if (typeof charOffset !== 'number' || charOffset < 0) return false;
    var located = this.textNodeAtCharOffset(charOffset);
    if (!located) return false;
    var targetNode = located.node;
    var remaining = located.remaining;
    var text = targetNode.textContent;
    // 第 k 个单元结束后的下一个码元未必是第 k+1 个单元的首码元：句读 / 括号（「。」）、
    // 西文分词空格、`<p>\n本文` 的前导折叠空白都落在这里，且软换行处它们可能带着一个落在
    // **前页末行**的非零 rect。unitStartOffset 直接给出目标单元首码点（BUG-3651），再交给
    // characterAnchorRect 跳零尺寸盒（scrollToCharOffset 同款）。
    var textOffset = window.fushiStudyUnits.unitStartOffset(text, remaining);
    if (textOffset >= text.length) return false;
    var cpAt = text.codePointAt(textOffset);
    var range = document.createRange();
    range.setStart(targetNode, textOffset);
    range.setEnd(targetNode, textOffset + (cpAt > 0xFFFF ? 2 : 1));
    var rect = this.characterAnchorRect(range);
    if (!rect || rect.width <= 0 || rect.height <= 0) return false;
    var axis = this.pagedAxis();
    var firstEdge = this.pagedFirstEdge(axis);
    var lastEdge = this.pagedLastEdge(axis);
    var span = this.turnSpan(axis, rect);
    return span.end > firstEdge && span.start < lastEdge;
  },
  buildSentenceAudioNormIndex: function() {
    // 遍历章内文本索引的全部正文文本节点（不含振假名 rt/rp），构建归一化
    // 全文 full 与反查表 map：map[k] = {node,start,end}（第 k 个归一化字符在其
    // 文本节点内的原始 UTF-16 偏移区间）。归一化口径 = isMatchableChar，与
    // normalizeText 同口径（白名单：假名/汉字/字母数字），再经 foldCodePoint
    // 做值折叠（片假名→平假名/大小写/全角→ASCII），与 Dart AudioTextNormalizer 对齐（TODO-630）。
    var nodes = this._textIndex().all;
    var map = [];
    var full = '';
    for (var n = 0; n < nodes.length; n++) {
      var node = nodes[n];
      var text = node.textContent;
      var i = 0;
      var chunk = '';
      while (i < text.length) {
        var ch = String.fromCodePoint(text.codePointAt(i));
        var next = i + ch.length;
        if (this.isMatchableChar(ch)) {
          // full 是 UTF-16 码元串（full.indexOf 返回码元偏移），map 必须与之同粒度：
          // 星平面字符（CJK 扩展 B+，白名单含  0+）占 2 个码元，push 两条
          // 指向同一原始区间的反查项，否则码元偏移索引逐码点 map 会在代理对后错位。
          for (var u = 0; u < ch.length; u++) {
            map.push({ node: node, start: i, end: next });
          }
          // TODO-630/BUG-366：折叠入 full，与 cue needle(foldNormalize) 同口径。
          // 折叠是 1:1 码元，上面 map 的 ch.length 粒度不变。
          chunk += String.fromCodePoint(this.foldCodePoint(text.codePointAt(i)));
        }
        i = next;
      }
      full += chunk;
    }
    return { full: full, map: map };
  },
  rangesForNormSpan: function(map, normStart, normLen) {
    // 把归一化区间 [normStart, normStart+normLen) 映射成按文本节点分组的 DOM
    // 子区间；同一节点内被跨过的非匹配字符（标点等）一并纳入（保持原视觉）。
    var ranges = [];
    if (normLen <= 0 || normStart < 0 || normStart >= map.length) return ranges;
    var endEx = Math.min(normStart + normLen, map.length);
    var curNode = null, curStart = 0, curEnd = 0;
    for (var k = normStart; k < endEx; k++) {
      var e = map[k];
      if (e.node !== curNode) {
        if (curNode) ranges.push({ node: curNode, start: curStart, end: curEnd });
        curNode = e.node; curStart = e.start; curEnd = e.end;
      } else {
        curEnd = e.end;
      }
    }
    if (curNode) ranges.push({ node: curNode, start: curStart, end: curEnd });
    return ranges;
  },
  collectSentenceAudioCueRanges: function(cues) {
    // BUG-060：高亮坐标由实时 DOM 权威定位。匹配时算出的 start/length 仅作
    // 「提示」，运行时用 cue 原文 text 在实时 DOM 的归一化全文里就近、单调地
    // 重新定位 —— 摆脱 package:html(匹配坐标系) 与浏览器 DOM(渲染坐标系) 逐字
    // 不一致导致的累积偏移。不变量：① 游标 cursor 单调不回退（BUG-2204 起允许
    // 回吃前一条命中的尾巴 OVERLAP 字，但不越过其起点）；② 搜索窗口有界
    // (整句 needle + 半径 WINDOW)，不跳远处重复句；③ 紧接前一条命中处
    // （cursor-OVERLAP..cursor+ADJACENT）的「延续」优先，否则窗口内取离 hint
    // 最近者；④ 未命中回落提示偏移，绝不空高亮。与 Dart 影子
    // ReaderPaginationScripts.resolveCueNormSpansForTesting 同算法。
    //
    // BUG-2204：ASR 字幕前句多带下一句首字（「…高い所。と」+「とはいえ、」）时，
    // 前句命中后游标已越过后句真实起点；只按 hint 就近会撞上远处同前缀句（旧数据
    // 的 hint 本身就指着那里），视口跳到下一页、中间十几句无高亮。延续优先 +
    // 回吃尾巴让后句仍在真实位置命中，并把前句的 span 裁到后句起点。
    var out = [];
    if (!cues.length) return out;
    var idx = this.buildSentenceAudioNormIndex();
    var full = idx.full;
    var map = idx.map;
    // 搜索算法（就近 + 单调 + 有界窗口 + 延续优先 + 回落不推进游标）三种 view mode 共用
    // window.fushiSentenceAudioRelocation.resolveSpans（kSentenceAudioRelocationJs）。
    // TODO-630/BUG-366：needle 用 foldNormalize（剥+折叠），与 full(已折叠)、与 Dart
    // matcher 的折叠坐标系对齐，折叠类书才能 indexOf 命中。
    var hints = [];
    for (var ci = 0; ci < cues.length; ci++) {
      var cue = cues[ci];
      hints.push({
        id: cue.id,
        needle: this.foldNormalize(cue.text || ''),
        hint: cue.start,
        length: cue.length
      });
    }
    var spans = window.fushiSentenceAudioRelocation.resolveSpans(full, hints);
    // BUG-2907：句末「。」与句首「「」按 Hoshi 的标点归属并进当前句（只放宽首尾）。
    var isMatchable = this.isMatchableChar.bind(this);
    for (var si = 0; si < spans.length; si++) {
      out.push({ id: spans[si].id, ranges: window.fushiSentenceAudioOwnership.extendSegments(
        this.rangesForNormSpan(map, spans[si].start, spans[si].len), isMatchable) });
    }
    // TODO-630/BUG-366 observability：full 长度 + 多少 cue 算出空 range（全空=路径/折叠未命中）。
    var emptyRanges = 0;
    for (var oi = 0; oi < out.length; oi++) { if (!out[oi].ranges.length) emptyRanges++; }
    try { console.log('[sentence-audio-hl] collectRanges cues=' + cues.length + ' fullLen=' + full.length +
      ' emptyRanges=' + emptyRanges + (out.length ? ' firstNeedleLen=' + (this.foldNormalize(cues[0].text || '').length) : '')); } catch (e) {}
    return out;
  },
  applySentenceAudioCues: function(cues) {
    if (window.fushiSelection) window.fushiSelection.clearSelection();
    this.resetSentenceAudioCues();
    // TODO-630/BUG-366 observability：payload 是否带 cue、CSS highlights 支持与否、
    // sasayaki 背景色变量值（透明/缺失 → 即使 range 命中也看不见）。一次性诊断只打一行。
    try {
      var n = cues && cues.length ? cues.length : 0;
      if (!this.__sentenceAudioDiagLogged) {
        this.__sentenceAudioDiagLogged = true;
        var bg = '';
        try { bg = getComputedStyle(document.documentElement).getPropertyValue('--fushi-sentence-audio-background-color'); } catch (e) {}
        console.log('[sentence-audio-hl] diag cssHighlightsSupported=' + (!!window.__fushiCssHighlightsSupported) +
          ' sentenceAudioBg="' + (bg || '').trim() + '"');
      }
      console.log('[sentence-audio-hl] applySentenceAudioCues payloadCues=' + n);
    } catch (e) {}
    var cueSegments = this.collectSentenceAudioCueRanges(cues);
    // BUG-643：普通正文也不能再走 ::highlight(fushi-sasayaki)。竖排 WebKit 会按
    // line-height 行盒刷背景，导致无振假名的「の顔色が変わった」比 ruby 基字更宽。
    // 改为：ruby 节点继续收集到 cueRubyElements；普通文本包 fushi-sasayaki-cue span，
    // active 时由 CSS 画同一条 1em 正文 lane。倒序包裹，避免先拆前文导致后续 offset 漂移。
    //
    // BUG-2780：同一父节点下**连续**的片段（普通文字 + 整个 <ruby>）合并进同一个 wrapper，
    // 由 wrapper 一次刷背景。旧实现「每段文字一个 span、每个 ruby 各自加 class 刷背景」
    // 拼出整句，长注音（しゃく 比 釈 宽）撑出的间距归谁由引擎决定：iOS 真机上它落在 ruby
    // 背景盒外（高亮在「会|釈|をす」间断开留缝），iOS 26.5 WebKit 又让 ruby 背景盒与后文
    // span 叠 7.7px（半透明色叠深一条）。间距总在父级行内盒里，包进同一个 wrapper 后缝与
    // 叠色都没有了；注音仍在 wrapper 内容区外（BUG-716 的形态不变）。其中「ruby 整颗
    // 包进 wrapper」这一半已被下面的 BUG-2806 取代：ruby 不再移动。
    //
    // BUG-2806：把整颗 <ruby> 移进 wrapper 会**改排版**。WebKit 只在 ruby 与相邻文字同处
    // 一个父级行内盒边缘之外时才让长注音悬挂到邻字上方；ruby 一进 span，悬挂即被取消，
    // 注音撑出的间距回到行内——iOS 模拟器实测「会釈を」+3.9px、「自嘲気味」注音与「気」
    // 叠的 3px 变成 8px 空隙。包裹在章节加载后异步执行（图片就绪之后），用户看到的就是
    // 翻进新章节后正文「突然岔开」。现在 ruby 永远留在原位：ruby 内的基字文本就地包进
    // ruby 内部的 wrapper（排版与原书逐像素一致）。长注音留下的缝不再逐缝补色：底色由窄条层
    // （__fushiLanes）画，同一行里同一句的片段并成一条。
    // 包裹走共享的 wrapSentenceAudioGroup（切开 / 搬移经 __fushiLiveRanges，不用 extractContents）：
    // 收藏 / 搜索高亮等 live Range 不随包裹塌缩。
    //
    // BUG-3518：WebKit 上切开文本节点会丢掉切口处的字距调整、整行后移（句界被「顶开」），
    // 所以那边不包裹：每句登记成 live Range（cueRangesMap），当前句交给 CSS.highlights（见选区脚本
    // window.__fushiCueRanges）。正文 DOM 不动，排版与原书逐像素一致。
    var self = this;
    var cueRanges = window.__fushiCueRanges;
    if (cueRanges && cueRanges.enabled()) {
      this.withLiveRangeBatch(function() {
        for (var c = 0; c < cueSegments.length; c++) {
          var built = cueRanges.build(cueSegments[c].ranges);
          if (built.length) self.cueRangesMap.set(cueSegments[c].id, built);
        }
      });
      cueRanges.track(this.cueRangesMap);
      this._cueLookupIndex = null; // 反查索引作废（见 cueLookupIndex）
      // 让可绘制包裹（BUG-3323，整节点搬进行内元素、不切开）后的文本索引重建。
      this.buildNodeOffsets();
      return;
    }
    this.withLiveRangeBatch(function() {
      for (var i = cueSegments.length - 1; i >= 0; i--) {
        var id = cueSegments[i].id;
        var segments = cueSegments[i].ranges;
        if (!segments.length) continue;
        var items = self.sentenceAudioWrapItems(segments);
        var wrappers = [];
        var rubyElements = [];
        for (var g = items.length - 1; g >= 0; g--) {
          try {
            var wrapper = document.createElement('span');
            wrapper.className = 'fushi-sentence-audio-cue';
            wrappers.push(self.wrapSentenceAudioGroup(items[g], wrapper));
          } catch (e) {
            for (var k = 0; k < items[g].length; k++) {
              var ruby = self.rubyForNode(items[g][k].node);
              if (ruby && rubyElements.indexOf(ruby) < 0) rubyElements.push(ruby);
            }
          }
        }
        wrappers.reverse();
        rubyElements.reverse();
        if (wrappers.length) self.cueWrappers.set(id, wrappers);
        if (rubyElements.length) self.cueRubyElements.set(id, rubyElements);
      }
    });
    this._cueLookupIndex = null; // 反查索引作废（见 cueLookupIndex）
    this.buildNodeOffsets();
  },
  highlightSentenceAudioCue: function(cueId, reveal) {
    this.clearSentenceAudioCue();
    if (window.__fushiCssHighlightsSupported) CSS.highlights.delete('fushi-sentence-audio');
    var wrappers = this.cueWrappers.get(cueId) || [];
    var rubyElements = this.cueRubyElements.get(cueId) || [];
    // BUG-3518：WebKit 上不包裹，当前句是一组 live Range（见 applySentenceAudioCues）。
    var ranges = this.cueRangesMap.get(cueId) || [];
    // TODO-630/BUG-366 observability：本 cue 拿到几个文本 span/ruby；0+0 → 直接 return null（不高亮）。
    try { console.log('[sentence-audio-hl] highlightCue ranges=' + (wrappers.length || ranges.length) + ' ruby=' + rubyElements.length +
      (!wrappers.length && !rubyElements.length && !ranges.length ? ' RETURN_NULL_no_segments' : '')); } catch (e) {}
    if (!wrappers.length && !rubyElements.length && !ranges.length) return null;
    this.activeCueId = cueId;
    if (ranges.length) window.__fushiCueRanges.show(ranges);
    wrappers.forEach(function(wrapper) { wrapper.classList.add('fushi-sentence-audio-active'); });
    // ruby 元素用 class 高亮（避免 ::highlight 对 ruby 双绘，BUG-110）。底色由窄条层（__fushiLanes）
    // 按这些 class 画一个字高的窄条，同一行的片段并成一条（取代逐缝补 box-shadow）。
    rubyElements.forEach(function(ruby) { ruby.classList.add('fushi-sentence-audio-ruby-active'); });
    if (reveal) {
      var target = wrappers.length ? wrappers[0] : (rubyElements.length ? rubyElements[0] : null);
      var targetRange = !target && ranges.length ? ranges[0] : null;
      // 分页 shell：跟读落到相邻页时固定淡入（_alignRangeToPage 读这面旗）。翻页动画
      // 在途时新位置还没写进 DOM，进度按待落定的目标页算（不读几何、不打断动画）。
      this._audioRevealPageTurn = true;
      var revealed = false;
      try {
        // 反馈 tUJsiLpL9d：把整句区间一并交给 mode 的 revealAudioCue（分页量跨页句的
        // 翻页时刻、连续做整行对齐）。
        revealed = !!this.revealAudioCue(cueId, target, targetRange,
          this.audioCueSpan([].concat(wrappers, rubyElements, ranges)));
      } finally {
        this._audioRevealPageTurn = false;
      }
      if (revealed) {
        return this.calculateProgress(this.pendingPageTurnTarget());
      }
    }
    return null;
  },
  // 有声书当前句的整句区间（反馈 tUJsiLpL9d）：一组片段（包裹 span / ruby 元素 / live Range，
  // 顺序不限）并成一个从最早起点到最晚终点的 Range。没有片段回 null。
  audioCueSpan: function(segments) {
    var span = null;
    for (var i = 0; i < segments.length; i++) {
      var seg = segments[i];
      if (!seg) continue;
      var r;
      try {
        if (seg.nodeType === 1) {
          r = document.createRange();
          r.selectNode(seg);
        } else if (typeof seg.cloneRange === 'function') {
          r = seg.cloneRange();
        } else {
          continue;
        }
      } catch (e) {
        continue;
      }
      if (!span) {
        span = r;
        continue;
      }
      if (r.compareBoundaryPoints(Range.START_TO_START, span) < 0) {
        span.setStart(r.startContainer, r.startOffset);
      }
      if (r.compareBoundaryPoints(Range.END_TO_END, span) > 0) {
        span.setEnd(r.endContainer, r.endOffset);
      }
    }
    return span;
  },
  // 整句区间里按文档序列出的可数字符 [文本节点, 偏移, 码元长度]：跳过注音（createWalker 已
  // 排除 rt/rp）、空白与标点（isMatchableChar，与进度字数同口径）——只数念出声的字。
  audioCueChars: function(span) {
    var out = [];
    if (!span) return out;
    var root = span.commonAncestorContainer;
    if (root && root.nodeType === 3) root = root.parentNode;
    if (!root) return out;
    if (root.nodeType === 3 || root.nodeType === 1) {
      var walker = this.createWalker(root);
      var node;
      while ((node = walker.nextNode())) {
        if (!span.intersectsNode(node)) continue;
        var text = node.textContent || '';
        var from = node === span.startContainer ? span.startOffset : 0;
        var to = node === span.endContainer ? span.endOffset : text.length;
        for (var i = from; i < to; ) {
          var len = text.codePointAt(i) > 0xFFFF ? 2 : 1;
          if (this.isMatchableChar(text.substr(i, len))) out.push([node, i, len]);
          i += len;
        }
      }
    }
    return out;
  },
  // 单个可数字符的字形盒（零尺寸盒跳过），量不到回 null。
  audioCueCharRect: function(entry) {
    var r = document.createRange();
    r.setStart(entry[0], entry[1]);
    r.setEnd(entry[0], entry[1] + entry[2]);
    var rects = r.getClientRects();
    for (var i = 0; i < rects.length; i++) {
      if (rects[i].width > 0 && rects[i].height > 0) return rects[i];
    }
    return null;
  },
  // 反查：把屏幕坐标解析到所属 cue 的标识，供中键 seek 用。先认合成书可点的
  // [data-cue-id]（sentenceIndex），否则用 caret 点在 cueRangesMap / cueWrappers
  // （键=textFragmentId）里做包含判定。命中回 JSON.stringify({type,id})，无命中
  // 回 null。复用既有 cue↔DOM 映射，不碰 normChar 反查数学（规避码点代理对错位）。
  cueIdAtPoint: function(x, y) {
    var el = document.elementFromPoint(x, y);
    if (el && el.closest) {
      var sidEl = el.closest('[data-cue-id]');
      if (sidEl) {
        var sid = sidEl.getAttribute('data-cue-id');
        if (sid !== null) return JSON.stringify({ type: 'sid', id: sid });
      }
    }
    if (!window.fushiSelection || !window.fushiSelection.getCaretRange) return null;
    var caret = window.fushiSelection.getCaretRange(x, y);
    if (!caret) return null;
    return this.cueIdAtDomPoint(caret.startContainer, caret.startOffset);
  },
  // Resolve the actual rendered cue, shared by pointer seek and lookup payloads.
  // Study-unit offsets are not subtitle-normalized character offsets.
  //
  // 查词卡顿（P2）：每次查词（buildSelectionPayload）都会调这里。旧实现对三张表逐 cue 线性
  // 判包含（comparePoint / contains），整章几千句时就是几千次 DOM 调用。现在走懒建的反查
  // 索引（cueLookupIndex）：wrapper / ruby 两支沿命中点的祖先链查表（O(树深)），Range 支对
  // 按起点排好序、两两不重叠的 Range 二分（不满足不重叠就退回线性）。返回值与旧线性扫描逐位
  // 相同——同一 cue 的多个候选里仍按 Map 插入序取第一个（见 cueIdAtDomPointLinear，保留作
  // 参照实现与回退）。
  cueIdAtDomPoint: function(node, off) {
    var el = node && node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
    var sidEl = el && el.closest ? el.closest('[data-cue-id]') : null;
    if (sidEl) return JSON.stringify({ type: 'sid', id: sidEl.getAttribute('data-cue-id') });
    var index = this.cueLookupIndex();
    var found = null;
    if (this.cueRangesMap.size) {
      found = index.ranges ? this.cueIdInSortedRanges(index.ranges, node, off) : undefined;
      if (found === undefined) return this.cueIdAtDomPointLinear(node, off);
      if (found) return JSON.stringify({ type: 'frag', id: found });
    }
    if (this.cueRubyElements.size) {
      found = this.cueOwnerOnAncestors(index.rubyOwner, node);
      if (found) return JSON.stringify({ type: 'frag', id: found.id });
    }
    if (this.cueWrappers.size) {
      var best = this.cueOwnerOnAncestors(index.wrapperOwner, node);
      // BUG-2806：点在注音上时按「同一颗 ruby」归属（与线性版同一判据）。
      var pointRuby = this.rubyForNode(node);
      var viaRuby = pointRuby ? index.wrapperRubyOwner.get(pointRuby) : null;
      if (viaRuby && (!best || viaRuby.order < best.order)) best = viaRuby;
      if (best) return JSON.stringify({ type: 'frag', id: best.id });
    }
    return null;
  },
  // 反查索引：三张 cue 表在 applySentenceAudioCues / resetSentenceAudioCues 时整体重建（两处都
  // 直接把 _cueLookupIndex 置空作废本索引）；另按三表 size 自检，防直接改表（测试与旧调用方会 reset 后手工 set）。
  cueLookupIndex: function() {
    var idx = this._cueLookupIndex;
    if (idx && idx.rangesSize === this.cueRangesMap.size &&
        idx.rubySize === this.cueRubyElements.size &&
        idx.wrappersSize === this.cueWrappers.size) {
      return idx;
    }
    var self = this;
    idx = {
      rangesSize: this.cueRangesMap.size,
      rubySize: this.cueRubyElements.size,
      wrappersSize: this.cueWrappers.size,
      ranges: null,
      rubyOwner: new Map(),
      wrapperOwner: new Map(),
      wrapperRubyOwner: new Map()
    };
    var order = 0;
    // 每个元素只记 Map 插入序里第一个拥有它的 cue（= 线性 forEach 先命中的那个）。
    var own = function(map, key, id, rank) {
      if (key && !map.has(key)) map.set(key, { id: id, order: rank });
    };
    this.cueRubyElements.forEach(function(rubyElements, id) {
      var rank = order++;
      for (var i = 0; i < rubyElements.length; i++) own(idx.rubyOwner, rubyElements[i], id, rank);
    });
    order = 0;
    this.cueWrappers.forEach(function(wrappers, id) {
      var rank = order++;
      for (var i = 0; i < wrappers.length; i++) {
        own(idx.wrapperOwner, wrappers[i], id, rank);
        own(idx.wrapperRubyOwner, self.rubyForNode(wrappers[i]), id, rank);
      }
    });
    idx.ranges = this.sortedDisjointCueRanges();
    this._cueLookupIndex = idx;
    return idx;
  },
  // 边界点 (na, oa) 相对 (nb, ob)：-1 在前 / 0 相同 / 1 在后（DOM 边界点序）。
  compareBoundaryPoint: function(na, oa, nb, ob) {
    var probe = document.createRange();
    probe.setStart(nb, ob);
    return probe.comparePoint(na, oa);
  },
  // 全部 cue Range 按起点排序；只有两两不重叠（前一个的终点 <= 后一个的起点）时返回数组，
  // 否则返回 null（让查询退回线性，保住「插入序第一个」的语义）。Live Range 随 DOM 改动
  // 单调移动，排好的序与不重叠性在改动后仍成立。
  sortedDisjointCueRanges: function() {
    if (!this.cueRangesMap.size) return null;
    var all = [];
    this.cueRangesMap.forEach(function(ranges, id) {
      for (var i = 0; i < ranges.length; i++) all.push({ range: ranges[i], id: id });
    });
    var self = this;
    try {
      all.sort(function(a, b) {
        return self.compareBoundaryPoint(a.range.startContainer, a.range.startOffset,
          b.range.startContainer, b.range.startOffset);
      });
      for (var k = 1; k < all.length; k++) {
        var prev = all[k - 1].range, cur = all[k].range;
        if (this.compareBoundaryPoint(prev.endContainer, prev.endOffset,
            cur.startContainer, cur.startOffset) > 0) {
          return null;
        }
      }
    } catch (e) {
      return null;
    }
    return all;
  },
  // 在排好序、不重叠的 Range 里找包含 (node, off) 的那个（start <= p < end，与线性版的
  // 「comparePoint == 0 且不是终点」同一判据）。返回 cue id / null；量不了（跨文档等）返回
  // undefined，调用方退回线性。不重叠保证至多一个 Range 满足，且必是起点 <= p 的最后一个。
  cueIdInSortedRanges: function(sorted, node, off) {
    try {
      var lo = 0, hi = sorted.length - 1, hit = -1;
      while (lo <= hi) {
        var mid = (lo + hi) >> 1;
        var r = sorted[mid].range;
        if (this.compareBoundaryPoint(r.startContainer, r.startOffset, node, off) <= 0) {
          hit = mid; lo = mid + 1;
        } else {
          hi = mid - 1;
        }
      }
      if (hit < 0) return null;
      var range = sorted[hit].range;
      if (range.comparePoint(node, off) === 0 &&
          !(range.endContainer === node && range.endOffset === off)) {
        return sorted[hit].id;
      }
      return null;
    } catch (e) {
      return undefined;
    }
  },
  // 沿 node 的祖先链（含自身）找 owner 表里的元素，返回插入序最靠前的 {id, order}。
  // 等价于线性版的 element.contains(node)：contains 为真 ⇔ 元素是 node 自身或其祖先。
  cueOwnerOnAncestors: function(owners, node) {
    var best = null;
    for (var n = node; n; n = n.parentNode) {
      var owner = owners.get(n);
      if (owner && (!best || owner.order < best.order)) best = owner;
    }
    return best;
  },
  // 旧的线性反查原样保留：Range 支不满足二分前提时的回退，也是一致性测试的参照实现。
  cueIdAtDomPointLinear: function(node, off) {
    var el = node && node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
    var sidEl = el && el.closest ? el.closest('[data-cue-id]') : null;
    if (sidEl) return JSON.stringify({ type: 'sid', id: sidEl.getAttribute('data-cue-id') });
    var found = null;
    if (this.cueRangesMap && this.cueRangesMap.size) {
      this.cueRangesMap.forEach(function(ranges, id) {
        if (found) return;
        for (var i = 0; i < ranges.length; i++) {
          try {
            var r = ranges[i];
            if (r.comparePoint(node, off) === 0 &&
                !(r.endContainer === node && r.endOffset === off)) {
              found = id; break;
            }
          }
          catch (e) {}
        }
      });
      if (found) return JSON.stringify({ type: 'frag', id: found });
    }
    if (this.cueRubyElements && this.cueRubyElements.size) {
      this.cueRubyElements.forEach(function(rubyElements, id) {
        if (found) return;
        for (var i = 0; i < rubyElements.length; i++) {
          if (rubyElements[i].contains(node)) { found = id; break; }
        }
      });
      if (found) return JSON.stringify({ type: 'frag', id: found });
    }
    if (this.cueWrappers && this.cueWrappers.size) {
      // BUG-2806：基字 wrapper 在 ruby 内部，不再包住 rt——点在注音上时按「同一颗 ruby」归属。
      var self = this;
      var pointRuby = this.rubyForNode(node);
      this.cueWrappers.forEach(function(wrappers, id) {
        if (found) return;
        for (var i = 0; i < wrappers.length; i++) {
          if (wrappers[i].contains(node) ||
              (pointRuby && self.rubyForNode(wrappers[i]) === pointRuby)) { found = id; break; }
        }
      });
      if (found) return JSON.stringify({ type: 'frag', id: found });
    }
    return null;
  },
  clearSentenceAudioCue: function() {
    if (!this.activeCueId) return;
    if (window.__fushiCueRanges) window.__fushiCueRanges.hide();
    if (window.__fushiCssHighlightsSupported) CSS.highlights.delete('fushi-sentence-audio');
    var rubyElements = this.cueRubyElements.get(this.activeCueId) || [];
    rubyElements.forEach(function(ruby) { ruby.classList.remove('fushi-sentence-audio-ruby-active'); });
    var wrappers = this.cueWrappers.get(this.activeCueId) || [];
    wrappers.forEach(function(wrapper) { wrapper.classList.remove('fushi-sentence-audio-active'); });
    this.activeCueId = null;
  },
  resetSentenceAudioCues: function() {
    if (window.fushiSelection) window.fushiSelection.clearSelection();
    if (window.__fushiCssHighlightsSupported) CSS.highlights.delete('fushi-sentence-audio');
    this.cueRubyElements.forEach(function(rubyElements) {
      rubyElements.forEach(function(ruby) { ruby.classList.remove('fushi-sentence-audio-ruby-active'); });
    });
    this.cueRubyElements.clear();
    if (window.__fushiCueRanges) {
      window.__fushiCueRanges.hide();
      window.__fushiCueRanges.untrack(this.cueRangesMap);
    }
    this.cueRangesMap.clear();
    var self = this;
    this.withLiveRangeBatch(function() {
      self.cueWrappers.forEach(function(wrappers) { self.unwrap(wrappers); });
    });
    this.cueWrappers.clear();
    this.activeCueId = null;
    this._cueLookupIndex = null; // 反查索引作废（见 cueLookupIndex）
  },
  // BUG-3343：拆包裹与合并文本节点都经 __fushiLiveRanges（定义在选区脚本），查词选区的
  // 「节点 + 偏移」与 live Range 换算到合并后的节点，不随被并掉的节点一起失效。
  unwrap: function(wrappers) {
    var guard = window.__fushiLiveRanges;
    wrappers.forEach(function(wrapper) {
      guard.normalize(guard.unwrap(wrapper));
    });
  },
  scrollToSearchMatch: function(query, hintOffset) {
    if (!query) return null;
    var segments = this._textIndex().all.map(function(node) {
      return { node: node, text: node.textContent };
    });
    var fullText = segments.map(function(s) { return s.text; }).join('');
    var lowerQuery = query.toLowerCase();
    var lowerFull = fullText.toLowerCase();
    var matches = [];
    var searchFrom = 0;
    while (searchFrom <= lowerFull.length) {
      var idx = lowerFull.indexOf(lowerQuery, searchFrom);
      if (idx < 0) break;
      matches.push(idx);
      searchFrom = idx + 1;
    }
    if (!matches.length) return null;
    var bestIdx = matches[0];
    var bestDist = Math.abs(bestIdx - hintOffset);
    for (var m = 1; m < matches.length; m++) {
      var dist = Math.abs(matches[m] - hintOffset);
      if (dist < bestDist) { bestIdx = matches[m]; bestDist = dist; }
    }
    var targetStart = bestIdx;
    var targetEnd = targetStart + query.length;
    var charPos = 0;
    var startNode = null, startOffset = 0, endNode = null, endOffset = 0;
    for (var i = 0; i < segments.length; i++) {
      var seg = segments[i];
      var segEnd = charPos + seg.text.length;
      if (!startNode && targetStart < segEnd) {
        startNode = seg.node;
        startOffset = targetStart - charPos;
      }
      if (targetEnd <= segEnd) {
        endNode = seg.node;
        endOffset = targetEnd - charPos;
        break;
      }
      charPos = segEnd;
    }
    if (!startNode || !endNode) return null;
    // BUG-3323: every text node the match covers must be paintable before the
    // Range exists (see __fushiEnsureHighlightPaintable in the selection script).
    if (window.__fushiCssHighlightsSupported &&
        typeof window.__fushiEnsureHighlightPaintable === 'function') {
      var paintFrom = false;
      for (var segIdx = 0; segIdx < segments.length; segIdx++) {
        if (segments[segIdx].node === startNode) paintFrom = true;
        if (paintFrom) window.__fushiEnsureHighlightPaintable(segments[segIdx].node);
        if (segments[segIdx].node === endNode) break;
      }
    }
    var range = document.createRange();
    range.setStart(startNode, startOffset);
    range.setEnd(endNode, endOffset);
    if (window.__fushiCssHighlightsSupported) {
      CSS.highlights.set('fushi-search', new Highlight(range));
    }
    // 分页落到命中所在页、连续把 Range 滚进视口（TODO-1308 问题② / BUG-696 根因②：直接滚
    // Range，不做 surroundContents 之类的 DOM 手术）。
    this.revealRange(range);
    return this.calculateProgress();
  },
  clearSearchHighlight: function() {
    if (window.__fushiCssHighlightsSupported) {
      CSS.highlights.delete('fushi-search');
    }
  },
  }, R.restoreProtocol(C));
};

/** BUG-3343：旧 Blink 竖排 `::highlight` 画错位置，判据唯一出处见 kReaderCssHighlightsSupportedJs。 */
R.installCssHighlightSupport = function() {
window.__fushiCssHighlightsSupported = (!!(window.CSS && CSS.highlights && window.Highlight) && !(function(){var ua=typeof navigator!=="undefined"&&navigator.userAgent||"";var m=/Chrome\/(\d+)\./.exec(ua);return !!m && +m[1] < 120;})());
};

/**
 * 图片上限（`--fushi-image-max-width` / `-height`）与翻页模式插图页的块向尺寸
 * （`--fushi-page-block-size`，BUG-6035，只有翻页模式的样式读它）的唯一写入口。
 *
 * 这三个值要量过正文盒才知道，写的时候整章已经排好版。它们只被图片与插图块读，所以落在只
 * 命中这几类元素的一条规则上，重算样式只涉及图片；写在根元素上会让整章每个元素重算一遍。
 * 图片在别的 shadow root 里的，由那一方用 alsoFor 把宿主元素加进来，图片经它继承。样式元素随
 * 章节 HTML 下发（ReaderChapterHead），不是我们下发的文档在这里补建。
 */
R.imageBox = (function() {
  var ID = '__fushi-image-box';
  var targets = ['img', 'svg', '.block-img-wrapper'];
  function style() {
    var el = document.getElementById(ID);
    if (!el) {
      el = document.createElement('style');
      el.id = ID;
      document.head.appendChild(el);
    }
    var sheet = el.sheet;
    if (!sheet) return null;
    if (!sheet.cssRules.length) {
      sheet.insertRule(targets.join(', ') + ' {}', 0);
    }
    return sheet.cssRules[0].style;
  }
  function entries(box) {
    var out = [['--fushi-image-max-width', box.w + 'px'], ['--fushi-image-max-height', box.h + 'px']];
    if (box.block !== undefined) out.push(['--fushi-page-block-size', box.block + 'px']);
    return out;
  }
  return {
    // 在第一次写上限之前调用（mode 的模块安装时）。
    alsoFor: function(selector) {
      if (targets.indexOf(selector) < 0) targets.push(selector);
    },
    matches: function(box) {
      var target = style();
      return !target || entries(box).every(function(e) { return target.getPropertyValue(e[0]) === e[1]; });
    },
    // 已生效的上限，按固定顺序。
    applied: function() {
      var target = style();
      return !target ? [] : ['--fushi-image-max-width', '--fushi-image-max-height']
          .map(function(name) { return target.getPropertyValue(name); });
    },
    set: function(box) {
      var target = style();
      if (!target) return;
      entries(box).forEach(function(e) {
        if (target.getPropertyValue(e[0]) !== e[1]) target.setProperty(e[0], e[1]);
      });
    }
  };
})();

/** 三种 shell 共用的视口 meta 重写（BUG-1688 / BUG-2639，唯一值 K.viewportContent）。 */
R.initViewport = function() {
  var viewport = document.querySelector('meta[name="viewport"]');
  if (viewport) { viewport.remove(); }
  var newViewport = document.createElement('meta');
  newViewport.name = 'viewport';
  newViewport.content = K.viewportContent;
  document.head.appendChild(newViewport);
};

/**
 * 图片防剧透：本次阅读会话已揭开的 key 活集 + 稳定 reveal key（TODO-1289 / BUG-898）。
 * 返回 `{blur, key}`：blur(element) 按活集决定是否加 `blurred`，key(element) 是稳定 key。
 */
R.imageReveal = function(C) {
  var _fushiRevealedKeys = Object.create(null);
  if (C.blurImages) {
    var __fushiKeys = C.revealedKeys;
    if (__fushiKeys && __fushiKeys.length) {
      for (var i = 0; i < __fushiKeys.length; i++) { _fushiRevealedKeys[__fushiKeys[i]] = true; }
    }
  }
  // TODO-1367：暴露给有声书桥接（audiobook_bridge）——音频跟随读过某张图时把它的稳定
  // reveal key 登记进本活集，日后该图（含尚未 load 的图）真正 load 走 _fushiBlurImage
  // 时命中 key 跳过遮罩，与点击 / 手柄揭开同一套「已揭开不再遮罩」真相源（会话内存活集）。
  if (C.blurImages) {
    window.__fushiMarkImageRevealed = function(key) {
      if (key) _fushiRevealedKeys[key] = true;
    };
    // 插图册的「恢复遮罩」反向：把 key 移出活集，正文里这张图下次 load（或宿主
    // 立刻补的 classList.add）就重新遮上。没有它，撤销只改了 Drift 与网格，当前
    // 这次阅读会话的正文仍然记得「已揭开」，重载章节照样不遮 —— 两端对同一张图
    // 给出相反答案。
    window.__fushiUnmarkImageRevealed = function(key) {
      if (key) delete _fushiRevealedKeys[key];
    };
  }
  // BUG-898：稳定 reveal key 归一到「extractDir 相对、decode、正斜杠」路径（如
  // OEBPS/images/foo.jpg），与图片库磁盘 File 的相对路径、Dart ImageRevealKey.normalize
  // 完全一致 —— 三端（阅读器 WebView / 图片库 / Drift 持久表）共享同一 key，才能双向同步。
  // 用 new URL(raw, baseURI) 折叠 ../ 并解析相对 src → 剥 fushi.local 的 /epub/ 前缀 +
  // decodeURIComponent → 相对路径。host 非本资源域（不该发生）时回退原始串。
  // BUG-6206：decodeURIComponent 解不开（`%FF` 这类非法 UTF-8 / 坏转义）时回传**解析后的
  // 整条资源 URL**，交 Dart `ImageRevealKey.normalize` 经引擎的 decodeEpubHrefComponent
  // 解（坏转义退回原文，与解析器侧同口径）；回传书里的相对 src 原文会被当成解压根相对
  // 路径，key 与解析器侧对不上。
  function _fushiImageRevealKey(element) {
    if (!element) return '';
    var raw = '';
    if (element.tagName === 'IMG') {
      raw = element.getAttribute('src') || element.src || '';
    } else if (element.querySelector) {
      var im = element.querySelector('image');
      if (im) raw = im.getAttribute('xlink:href') || im.getAttribute('href') || '';
    }
    if (!raw) return '';
    var u;
    try { u = new URL(raw, document.baseURI); } catch (e) { return raw; }
    if (u.host !== 'fushi.local') return raw;
    var path;
    try { path = decodeURIComponent(u.pathname); } catch (e) { return u.href; }
    var pfx = '/epub/';
    var i = path.indexOf(pfx);
    if (i < 0) return raw;
    return path.substring(i + pfx.length);
  }
  if (C.blurImages) {
    window.__fushiImageRevealKey = _fushiImageRevealKey;
  }
  function _fushiBlurImage(element) {
    var key = _fushiImageRevealKey(element);
    if (key && _fushiRevealedKeys[key]) return;
    element.classList.add('blurred');
  }
  return { blur: _fushiBlurImage, key: _fushiImageRevealKey };
};

/**
 * All image paths, including shadow chapters and VN, keep the original
 * paragraph/link intact. A span is phrasing content even when its CSS layout
 * box is block-level flex. A div inside a p would split it on HTML reparse.
 */
R.wrapBlockImage = function(element) {
  var wrapper = document.createElement('span');
  wrapper.className = 'block-img-wrapper';
  element.parentNode.insertBefore(wrapper, element);
  wrapper.appendChild(element);
  return wrapper;
};

/**
 * 插图页的宿主标记（BUG-6035 复审）：翻页模式让 `.block-img-wrapper` 前后强制分页、块向撑满
 * 一页（ReaderContentStyles.paginatedIllustrationPageCss）。插图常包在 `<p>` / `<div>` 里，
 * 这些祖先在插图一侧的块向外边距 / 内边距 / 边框会和插图挤进同一页：强制分页后的外边距按
 * 规范保留（段距设置 `p { margin-* !important }`、书自带段距），撑满一页的插图被挤出本页，
 * 剩下只有这截边距的空白页；内边距（WebKit 分页的注音预留 `p { padding-block-start }`）
 * 则在相邻两张插图之间单独占一页。`<p><img><br></p>` 的尾随 `<br>` 在插图后另起一行，
 * 同样是一页空白。
 *
 * 这里沿 wrapper 往上标出「插图是它块首 / 块尾第一个有内容的东西」的祖先（到 body 为止），
 * CSS 在翻页模式把这些祖先对应一侧的块向偏移清零，并隐藏插图与祖先边界之间的空 `<br>`，
 * 让插图页上只剩插图。只加 class、不改文字节点，字符偏移不受影响；连续 / VN 不发这段 CSS。
 */
R.markIllustrationPageHosts = function(wrapper) {
  function isTrivial(node) {
    if (node.nodeType === 3 || node.nodeType === 4) return !/\S/.test(node.nodeValue);
    if (node.nodeType !== 1) return true;
    var tag = node.tagName.toLowerCase();
    if (tag === 'script' || tag === 'style' || tag === 'template') return true;
    if (/\S/.test(node.textContent)) return false;
    return !node.querySelector('img, svg, image, video, canvas, iframe, object, embed, math, hr');
  }
  // el 一侧（dir = 'previousSibling' / 'nextSibling'）到父边界之间是否全是空东西；是就把其中
  // 的元素（<br>、空 span）标成要隐藏。
  function edgeClear(el, dir) {
    var trivial = [];
    for (var n = el[dir]; n; n = n[dir]) {
      if (!isTrivial(n)) return false;
      if (n.nodeType === 1) trivial.push(n);
    }
    trivial.forEach(function(t) { t.classList.add('fushi-illust-page-filler'); });
    return true;
  }
  var atStart = true;
  var atEnd = true;
  var el = wrapper;
  while (atStart || atEnd) {
    var parent = el.parentElement;
    if (!parent || parent === document.body || parent === document.documentElement) break;
    atStart = atStart && edgeClear(el, 'previousSibling');
    atEnd = atEnd && edgeClear(el, 'nextSibling');
    if (atStart) parent.classList.add('fushi-illust-page-host-start');
    if (atEnd) parent.classList.add('fushi-illust-page-host-end');
    el = parent;
  }
};

/**
 * 分页 / 连续 mode 的图片归类（block-img、svg 封面、迟到图片重锚），返回初次恢复要等的
 * promise 列表（TODO-1074：只等已完成的图，恒为空数组）。
 */
R.initImages = function(C) {
  var _fushiBlurImage = R.imageReveal(C).blur;

  Array.from(document.querySelectorAll('svg')).forEach(function(svg) {
    var svgImage = svg.querySelector('image');
    if (!svgImage) return;
    if (svg.getAttribute('preserveAspectRatio') === 'none') {
      svg.setAttribute('preserveAspectRatio', 'xMidYMid meet');
    }
    if (svg.classList.contains('gaiji') || svg.classList.contains('gaiji-line')) return;
    // Fixed-layout EPUB covers/illustrations ship as <svg><image> instead of
    // <img>. Give large ones the same block treatment as <img> below (centre
    // via .block-img-wrapper + tap-to-zoom) so they don't fall through as
    // inline content that drifts to the page edge in vertical-rl reflow.
    var iw = parseFloat(svgImage.getAttribute('width')) || 0;
    var ih = parseFloat(svgImage.getAttribute('height')) || 0;
    if (iw <= 256 && ih <= 256) {
      var vb = (svg.getAttribute('viewBox') || '').split(/[ ,]+/);
      iw = parseFloat(vb[2]) || iw;
      ih = parseFloat(vb[3]) || ih;
    }
    if ((iw > 256 || ih > 256) && !svg.closest('.block-img-wrapper')) {
      svg.classList.add('block-img');
      R.markIllustrationPageHosts(R.wrapBlockImage(svg));
      if (C.blurImages) _fushiBlurImage(svg);
    }
  });
  // TODO-1074（根因 A）：restore 不再被「所有 <img> 都 decode 完」阻塞——
  // decoding="async" 让解码离主线程；已完成的图同步分类 block-img，未完成的图不 gate
  // restore，等它 load 后补做归类并失效 paginationMetrics、按语义锚重锚。
  // 不加 loading="lazy"：章节几何要计入每张图的真实尺寸，分页远列的懒图永远进不了
  // 视口、保持 0 尺寸，章节被算短，还没翻完插图就会跨到下一章。
  // 竖排 SVG 封面（<svg><image>）走上面 querySelectorAll('svg') 的同步分支（尺寸取
  // 属性/viewBox，无需 onload）→ BUG-025 行为不变。
  function _fushiClassifyBlockImg(img) {
    var isGaiji = img.classList.contains('gaiji') || img.classList.contains('gaiji-line');
    if (isGaiji) return false;
    if (img.naturalWidth > 256 || img.naturalHeight > 256) {
      if (img.closest('.block-img-wrapper')) return false;
      img.classList.add('block-img');
      R.markIllustrationPageHosts(R.wrapBlockImage(img));
      if (C.blurImages) _fushiBlurImage(img);
      return true;
    }
    return false;
  }
  Array.from(document.querySelectorAll('img')).forEach(function(img) {
    img.setAttribute('decoding', 'async');
    if (img.complete && img.naturalWidth > 0) {
      _fushiClassifyBlockImg(img);
    } else {
      // 未完成：restore 不等它。真正 load 后补做 block-img 归类并失效 metrics。
      img.addEventListener('load', function() {
        _fushiClassifyBlockImg(img);
        // 任何图 load 都会改变章节几何（不只是 block 图），缓存的 metrics 一律作废。
        var r = window.fushiReader;
        if (r && r.paginationMetrics !== undefined) r.paginationMetrics = null;
        // TODO-1229 案B / BUG-1140 第二轮：迟到的图 load 后整章几何后移，冻结的
        // restore scrollTop 错位（Chromium 只在 scrollTop=0 自愈）。按本次恢复登记的
        // **语义锚**（char / progress / fragment）重算一次落点，终态与「图片本来就在」
        // 等价。属程序化滚动，不污染 TODO-798 userDriven 因果门；有用户输入
        // （paginate 已 clearImageLateAnchor）则不动。三种锚的分派见 reapplyImageLateAnchor。
        if (r) r.reapplyImageLateAnchor();
      });
    }
  });
  // TODO-1074：restore/buildNodeOffsets 只等已完成的图（几乎瞬时），未完成图不 gate。
  var imagePromises = [];
  return imagePromises;
};

/**
 * 有声书 cue 下发（gap-readerjs1-2）：cue 应用抛错只影响跟读，不连带吞掉位置恢复。
 */
R.applyInitialSentenceAudioCues = function(C) {
    if (C.sentenceAudioCues !== null && C.sentenceAudioCues !== undefined) {
      try {
        window.fushiReader.applySentenceAudioCues(C.sentenceAudioCues);
      } catch (cueError) {
        try { if (window.console && console.error) console.error('[FushiReader] applySentenceAudioCues failed', cueError); } catch (_ignored) {}
      }
    }
};

/**
 * 初次恢复三选一（BUG-1140 第二阶段①）：fragment > charOffset >= 0 > progress。
 * [withEnd] 为真（连续 mode）时多一条 BUG-461 的句尾区间对齐分支。返回恢复函数的
 * promise（BUG-4975：异步失败要走得到调用方链尾的失败回执）。
 */
R.restoreInitialPosition = function(C, withEnd) {
  if (withEnd) {
    if (C.initialFragment !== null && C.initialFragment !== undefined) {
      return window.fushiReader.jumpToFragment(C.initialFragment);
    } else if (C.initialCharOffset >= 0) {
      if (C.initialCharOffsetEnd > C.initialCharOffset) {
        return window.fushiReader.restoreToCharOffset(C.initialCharOffset, C.initialCharOffsetEnd);
      } else {
        return window.fushiReader.restoreToCharOffset(C.initialCharOffset);
      }
    } else {
      return window.fushiReader.restoreProgress(C.initialProgress);
    }
  }
    if (C.initialFragment !== null && C.initialFragment !== undefined) {
      return window.fushiReader.jumpToFragment(C.initialFragment);
    } else if (C.initialCharOffset >= 0) {
      return window.fushiReader.restoreToCharOffset(C.initialCharOffset);
    } else {
      return window.fushiReader.restoreProgress(C.initialProgress);
    }
};

/**
 * load 时 boot（BUG-1017）：先核对宿主契约，再 initialize；initialize 同步抛出时发失败
 * 回执让 Dart 立刻收尾（gap-readerjs1-2）。[afterInitialize] 是 mode 在 initialize 之后
 * 要做的额外一步（VN 在这里跑初次恢复），它返回的 promise 被拒同样回报失败。
 */
R.bootInitializeOnLoad = function(C, afterInitialize) {
  R.assertInterface(C);
  function boot() {
    try {
      window.fushiReader.initialize();
      if (afterInitialize) {
        Promise.resolve(afterInitialize()).catch(function(restoreError) {
          try { if (window.console && console.error) console.error('[FushiReader] initial restore failed', restoreError); } catch (_ignored) {}
          window.fushiReader.notifyRestoreFailed(restoreError);
        });
      }
    } catch (e) {
      try { if (window.console && console.error) console.error('[FushiReader] boot initialize failed', e); } catch (_ignored) {}
      try { window.fushiReader.notifyRestoreFailed(e); } catch (_ignored) {}
    }
  }
  window.addEventListener('load', boot);
  if (document.readyState === 'complete') boot();
};
