window.__fushiShells.paginated = function(C) {
var R = window.__fushiReaderCore;
var P = window.__fushiReaderParts;
R.installCssHighlightSupport();
window.fushiReader = Object.assign({
  // 跨章分段计时总开关（Dart [ReaderChapterPerfTrace.enabled] → C.perfTraceEnabled）。
  // false = 生产路径，perfMark / perfSnapshot 零开销。
  _perfOn: C.perfTraceEnabled === true,
  pageHeight: 0,
  pageWidth: 0,
  // TODO-734：纯视口高 V（不含 bottomOverlap=O）。竖排列高几何唯一用它（见
  // getScrollContext），与 CSS --reader-viewport-height 成对。必须先声明 0，否则
  // 首帧读到 undefined→NaN→pageStep 退化成 1。initialize/updatePageSize 会赋为 V。
  viewportHeight: 0,
  paginationMetrics: null,

}, R.nonScrollingSemantics(), R.wholeDocumentSemantics(),
    R.sharedMethods(C), P.rubyGap(C), P.pageTurn(C), {
  revealElement: function(element) {
    var range = document.createRange();
    range.selectNodeContents(element);
    return this.scrollToRange(range);
  },
  // BUG-3518：WebKit 上有声书当前句是 Range（不包裹），跟读揭示直接按它定位。
  revealRange: function(range) {
    return this.scrollToRange(range.cloneRange());
  },
  // ── 有声书跨页句（反馈 tUJsiLpL9d 方案 A「读到页边就翻」）──────────────────
  // 跟读揭示当前句都走 revealAudioCue（highlightSentenceAudioCue 与 bridge 的
  // __fushiHighlight 两条路）。跨页分界在**翻页之前**量：翻页淡入在途时 getScrollContext
  // 会同步落位、打断动画，所以落点页按 _alignRangeToPage 同一判据（起始边锚 +
  // alignToPage）先算出来，再数整句里落在「落点页及之前」的字，结果存进 _audioCueSplit。
  // Dart 揭示后取走（audioCuePageSplit），按字数比例换成音频时刻挂在播放 tick 上，声音
  // 到达下一页第一个字时调 revealAudioCueTail 翻过去。页仍是整页，页码 / 恢复 / 动效不变。
  _audioCueSplit: null,
  // 已翻到后半截的那句（key + 翻页锚字的 Range）：同一句再次被揭示（暂停后续播等）时
  // 停在后半截所在页，不翻回句首页。换句、或 Dart 判定音频已回到分界之前
  // （dropAudioCueTail）时作废。
  _audioTail: null,
  revealAudioCue: function(key, target, targetRange, span) {
    this._audioCueSplit = null;
    var tail = this._audioTail && this._audioTail.key === key ? this._audioTail : null;
    if (!tail) this._audioTail = null;
    var startRange = null;
    if (tail) {
      startRange = tail.range.cloneRange();
    } else if (targetRange) {
      startRange = targetRange.cloneRange();
    } else if (target) {
      // selectNode 取元素自身盒（与 __fushiRevealTarget 同口径）：bridge 那条路的 cue
      // 元素可能是空的 img，selectNodeContents 对它取不到 rect。
      startRange = document.createRange();
      startRange.selectNode(target);
    }
    if (!startRange) return false;
    // 「按行推进」（拍板 WAOxWX1qp3）：整句放得进本页就只挪行、不翻整页；分界在挪完之后的
    // 排版上量（_advanceAudioCueLines 自己量），只有一屏装不下的长句才会剩分界。量不到
    // 行几何（null）时走下面的整页路径。
    var advanced = this._advanceAudioCueLines(key, span, startRange);
    if (advanced !== null) return advanced;
    try {
      this._audioCueSplit = this._measureAudioCueSplit(key, span, startRange);
    } catch (e) {
      this._audioCueSplit = null;
    }
    return this.scrollToRange(startRange);
  },
  // ── 有声书「按行推进」（拍板 WAOxWX1qp3，GitHub #3300 后续）──────────────────
  // 页网格一格不动（alignToPage / 相位 / 吸附 / 页步全部照旧），动的是**正文流相对页网格的
  // 起点**：在正文流里垫一段空白（前导块 #fushi-flow-lead，块向尺寸 = --fushi-flow-lead），
  // 它后面的正文整体往后让 k 行。k 每减一行，后面每一页的页界就往后让一行——当前页的
  // 第一行退到上一页页尾，下一页的第一行补进当前页页尾，视口仍停在整页网格线上。所以页码、
  // 恢复位置（按字符偏移）、翻页动效、手动翻页、跨页句分界（_measureAudioCueSplit）都还是
  // 在一份合法的分页上工作，不需要第二套页几何。
  //
  // 前导块垫在第一次挪行时「新页首行」所在块的前面（_flowLeadHost）：它之前的页一页不变，
  // 强制分页（插图页）之后的正文也照样挪得动——垫在章首的话，强制分页后的正文永远从栏顶
  // 起排，前导对它无效。之后的挪行只改这一块的尺寸；只有锚字跑到它前面（往回跳）或改了
  // 尺寸排版却没变（中间又隔了强制分页）时才拆掉重垫。
  //
  // 垫的行数 _flowLeadRows 取值 [0, 一屏行数)：减到负数就绕回一屏（多垫将近一屏，视口
  // 跟到锚字所在屏）。
  //
  // 前提是正文按行填页：Dart 在选了这种跟读方式时下发「段落可跨页、孤行寡行不控制」的
  // 分页样式（ReaderContentStyles.css 的 paginatedLineFlow）。行数只在行距均匀时精确；
  // 标题、段间距、插图都会让某一页少排几行，所以每挪一次都按新排版重量，句尾还没进屏
  // 且锚字还没顶到屏首就再挪；连着几步都没有进展（不可分割的块）就拆掉前导、退回整页翻。
  //
  // 状态只活在本章文档里：不落库，换章 / 重开书从 0 起，位置按字符偏移恢复，与垫了几行无关。
  _flowLeadRows: 0,
  _flowLeadEl: null,
  _ensureFlowLeadStyle: function() {
    var id = 'fushi-flow-lead-style';
    if (document.getElementById(id)) return;
    var style = document.createElement('style');
    style.id = id;
    style.textContent = '#fushi-flow-lead{display:block!important;margin:0!important;' +
      'padding:0!important;border:0!important;float:none!important;position:static!important;' +
      'break-inside:auto!important;inline-size:auto!important;' +
      'block-size:var(--fushi-flow-lead,0px)!important;}';
    (document.head || document.documentElement).appendChild(style);
  },
  // 一屏的行网格：pitch = 行距，rows = 每栏行数，fragments = 一屏栏数，fragTurn = 栏在翻页
  // 轴上的周期。量不到（行高不是长度、栏放不下两行）回 null。
  _flowLineGrid: function(context, hostNode) {
    var host = hostNode && hostNode.nodeType === 3 ? hostNode.parentElement : hostNode;
    var pitch = parseFloat(window.getComputedStyle(host || document.body).lineHeight);
    if (!(pitch > 0) || !(context.pageSize > 0)) return null;
    var body = document.body;
    var cs = window.getComputedStyle(body);
    var gap = context.columnGap || 0;
    var bodyRect = body.getBoundingClientRect();
    var pt = parseFloat(cs.paddingTop) || 0;
    var pb = parseFloat(cs.paddingBottom) || 0;
    var pl = parseFloat(cs.paddingLeft) || 0;
    var pr = parseFloat(cs.paddingRight) || 0;
    var fragTurn;
    var fragBlock;
    if (context.axis === 'xr') {
      fragBlock = parseFloat(cs.columnHeight);
      if (!(fragBlock > 0)) return null;
      fragTurn = fragBlock + gap;
    } else {
      var columnWidth = parseFloat(cs.columnWidth);
      fragTurn = columnWidth > 0 ? columnWidth + gap : context.pageSize;
      fragBlock = context.axis === 'y'
        ? bodyRect.width - pl - pr
        : bodyRect.height - pt - pb;
    }
    var fragments = Math.max(1, Math.round(context.pageSize / fragTurn));
    fragTurn = context.pageSize / fragments;
    var rows = Math.floor((fragBlock + 0.5) / pitch);
    if (rows < 2) return null;
    return {
      pitch: pitch,
      rows: rows,
      fragments: fragments,
      screenRows: rows * fragments,
      fragTurn: fragTurn,
      // 栏内块向坐标的原点（client 坐标）：横排 = 正文框上缘，竖排单条 = 正文框右缘。
      blockTop: bodyRect.top + pt,
      blockRight: bodyRect.right - pr
    };
  },
  // rect 所在行的全局行号（从页网格原点数起，跨栏连续）。按字形盒中心取行：行高小于字形
  // 高时字形盒起始边会探出行框，中心不会。
  _flowRowOf: function(context, grid, rect, scroll) {
    var span = this.turnSpan(context.axis, rect);
    var turn = span.start + scroll - (context.contentStart || 0);
    var fragment = Math.max(0, Math.floor((turn + (context.columnGap || 0)) / grid.fragTurn));
    var block;
    if (context.axis === 'xr') {
      block = (span.start + span.end) / 2 + scroll - (context.contentStart || 0)
        - fragment * grid.fragTurn;
    } else if (context.axis === 'y') {
      block = grid.blockRight - (rect.left + rect.right) / 2;
    } else {
      block = (rect.top + rect.bottom) / 2 - grid.blockTop;
    }
    var row = Math.min(grid.rows - 1, Math.max(0, Math.floor(block / grid.pitch)));
    return fragment * grid.rows + row;
  },
  _setFlowLeadRows: function(grid, leadRows) {
    this._flowLeadRows = leadRows;
    // 让出四分之一像素：行框整体早四分之一像素，栏底那一行不会因为亚像素取整被挤到下一栏。
    var px = leadRows > 0 ? leadRows * grid.pitch - 0.25 : 0;
    document.body.style.setProperty('--fushi-flow-lead', px + 'px');
    // 页 ↔ 正文的对应关系变了：分页度量（页数 / 进度停靠点）作废。
    this.paginationMetrics = null;
  },
  _dropFlowLead: function() {
    var el = this._flowLeadEl;
    this._flowLeadEl = null;
    this._flowLeadRows = 0;
    if (el && el.parentNode) el.parentNode.removeChild(el);
    document.body.style.removeProperty('--fushi-flow-lead');
    this.paginationMetrics = null;
  },
  // node 所在的最近块级盒（行内、注音、contents 这些不自成一块的一路往上）。到 body 为止回 null。
  _flowBlockOf: function(node) {
    var el = node && node.nodeType === 1 ? node : (node ? node.parentElement : null);
    while (el && el !== document.body) {
      var display = window.getComputedStyle(el).display || '';
      if (/^(block|flow-root|list-item|table|flex|grid)/.test(display)) return el;
      el = el.parentElement;
    }
    return null;
  },
  // 前导块垫在哪个块前面：从锚字所在块往回找，第一个起点不晚于 topRow（新屏首行）的块。
  // 它之后、新屏首行之前的行跟着一起让到上一屏屏尾，新屏正好从 topRow 那一行起。
  _flowLeadHost: function(context, grid, anchorNode, topRow, scroll) {
    var block = this._flowBlockOf(anchorNode);
    for (var guard = 0; block && guard < 400; guard++) {
      var range = document.createRange();
      range.selectNodeContents(block);
      var rect = range.getClientRects()[0];
      if (rect && rect.width > 0 && rect.height > 0 &&
          this._flowRowOf(context, grid, rect, scroll) <= topRow) {
        return block;
      }
      var prev = block.previousElementSibling;
      while (prev && prev === this._flowLeadEl) prev = prev.previousElementSibling;
      if (prev) {
        block = prev;
      } else {
        block = block.parentElement;
        if (block === document.body || !block) return null;
      }
    }
    return null;
  },
  // rect 塌成它的块向起始边（前导块自己可能高好几行，取行号要按它从哪一行起）。
  _flowStartEdge: function(context, rect) {
    if (context.axis === 'x') {
      return { left: rect.left, right: rect.right, top: rect.top, bottom: rect.top };
    }
    return { left: rect.right, right: rect.right, top: rect.top, bottom: rect.bottom };
  },
  // 一步：按当前排版算出要让出几行。返回 {moved, grid, topRow, chars, gap, relocated,
  // wrapped}（wrapped = 前导绕回了一屏）；
  // moved = 0 表示不用挪（整段已在本屏，或锚字已在屏首、再挪就看不见它了）；gap = 句尾
  // 超出本屏的行数（复核有没有进展用）。apply = true 时同时改前导（排版在下一次读几何时
  // 生效）；relocated = 这一步只是把垫错位置的前导拆了，调用方重新落位后再走一步。
  // 量不到几何回 null。调用前视口必须已在锚字所在屏或它的前一屏。
  _flowLeadStep: function(context, span, anchorRange, apply) {
    var anchorRect = this.getRect(anchorRange);
    if (!anchorRect || !(anchorRect.width > 0 && anchorRect.height > 0)) return null;
    var chars = this.audioCueChars(span);
    var endRect = null;
    for (var k = chars.length - 1; k >= 0 && !endRect; k--) {
      endRect = this.audioCueCharRect(chars[k]);
    }
    if (!endRect) return null;
    var grid = this._flowLineGrid(context, anchorRange.startContainer);
    if (!grid) return null;
    var scroll = this.getPagePosition(context);
    var viewRow = Math.round(scroll / context.pageSize) * grid.screenRows;
    var anchorRow = this._flowRowOf(context, grid, anchorRect, scroll);
    var endRow = Math.max(anchorRow, this._flowRowOf(context, grid, endRect, scroll));
    if (anchorRow < viewRow) return null;
    // 句尾要落在屏内最后一行：屏首行 = 句尾行 − 一屏行数 + 1；但不能越过锚字所在行。
    var topRow = Math.min(anchorRow, endRow - grid.screenRows + 1);
    var moved = Math.max(0, topRow - viewRow);
    var result = {
      moved: moved, grid: grid, topRow: topRow, chars: chars,
      gap: endRow - viewRow - grid.screenRows + 1, relocated: false, wrapped: false
    };
    if (!(moved > 0 && apply)) return result;
    var el = this._flowLeadEl;
    var anchorNode = anchorRange.startContainer;
    if (el && el.parentNode) {
      // 前导块必须排在新屏首行之前才挪得动整屏：往回跳到了它前面、或它落在新屏首行之后
      // （它上面的行不会跟着动）就拆掉，下一步重垫。
      var following = (el.compareDocumentPosition(anchorNode) & 4) !== 0; // DOCUMENT_POSITION_FOLLOWING
      var leadRect = el.getClientRects()[0] || el.getBoundingClientRect();
      if (!following ||
          this._flowRowOf(context, grid, this._flowStartEdge(context, leadRect), scroll) > topRow) {
        this._dropFlowLead();
        result.relocated = true;
        return result;
      }
    } else {
      var host = this._flowLeadHost(context, grid, anchorNode, topRow, scroll);
      if (!host) return null;
      this._ensureFlowLeadStyle();
      el = document.createElement('div');
      el.id = 'fushi-flow-lead';
      el.setAttribute('aria-hidden', 'true');
      host.parentNode.insertBefore(el, host);
      this._flowLeadEl = el;
      this._flowLeadRows = 0;
    }
    var lead = ((this._flowLeadRows - moved) % grid.screenRows + grid.screenRows)
      % grid.screenRows;
    result.wrapped = lead > this._flowLeadRows;
    this._setFlowLeadRows(grid, lead);
    return result;
  },
  // 挪行之前按旧排版预估挪完后的跨页分界：屏首行定在 topRow 以后，句中第一个落在
  // topRow + 一屏行数 及之后的字就是下一屏的第一个字（字的行号沿文档序单调，二分）。
  // 动画在途时新排版还没生效，Dart 紧接着就要取分界挂句内观察，只能先给这份；落位后
  // settle 再按真实排版量一遍换掉。整句放得下回 null。
  _predictSplitAfterAdvance: function(context, key, span, step) {
    var chars = step.chars;
    var scroll = this.getPagePosition(context);
    var limit = step.topRow + step.grid.screenRows;
    var self = this;
    var lo = 0;
    var hi = chars.length;
    while (lo < hi) {
      var mid = (lo + hi) >> 1;
      var rect = self.audioCueCharRect(chars[mid]);
      if (!rect || self._flowRowOf(context, step.grid, rect, scroll) < limit) lo = mid + 1;
      else hi = mid;
    }
    if (lo <= 0 || lo >= chars.length) return null;
    var tail = document.createRange();
    tail.setStart(chars[lo][0], chars[lo][1]);
    tail.setEnd(chars[lo][0], chars[lo][1] + chars[lo][2]);
    return { key: key, span: span, before: lo, total: chars.length, tail: tail };
  },
  // 锚字所在屏的滚动坐标（与 _alignRangeToPage 同一判据：起始边锚 + alignToPage）。
  _flowAnchorScroll: function(context, anchorRange) {
    var rect = this.getRect(anchorRange);
    return this.alignToPage(context,
      this.turnSpan(context.axis, rect).start + this.getPagePosition(context));
  },
  // 把视口带到「anchorRange 起、整句 span 止」这一段：整段在本屏就不动；否则让出最少的
  // 行数使句尾进屏（锚字所在行至多顶到屏首）。返回 true = 动了，false = 没动，null = 量不到
  // 行几何 / 卷页预览中 / 没开这种跟读方式（调用方走整页路径）。跨页分界（_audioCueSplit）
  // 在这里量好，供 Dart 挂句内观察。
  _advanceAudioCueLines: function(key, span, anchorRange) {
    if (C.audiobookPageLineAdvance !== true) {
      // 这种跟读方式关掉了（热更新）：前导块不再有人管，拆掉，回到不垫行的分页。
      if (this._flowLeadEl) this._dropFlowLead();
      return null;
    }
    if (!span || this._curl) return null;
    var context = this.getScrollContext();
    if (!(context.pageSize > 0)) return null;
    if (!this.getRect(anchorRange)) return null;
    if (!this._flowLineGrid(context, anchorRange.startContainer)) return null;
    var self = this;
    var scroll = this.getPagePosition(context);
    var anchorScroll = this._flowAnchorScroll(context, anchorRange);
    var screens = Math.round((anchorScroll - scroll) / context.pageSize);
    // 锚字在视口之前、或在下一屏之后：这是「跳」不是「跟」，先瞬时落到锚字所在屏（与整页
    // 路径相同），再看这一屏里句子放不放得下。
    var jumped = false;
    if (screens < 0 || screens > 1) {
      this.registerImageLateAnchor({target: anchorRange});
      this.setPagePosition(context, anchorScroll);
      jumped = true;
    }
    var first = this._flowLeadStep(context, span, anchorRange, false);
    if (first === null) {
      if (!jumped) return null;
      this._measureSplitQuietly(key, span, anchorRange);
      return true;
    }
    this.registerImageLateAnchor({target: anchorRange});
    if (first.moved <= 0) {
      this._measureSplitQuietly(key, span, anchorRange);
      return jumped;
    }
    var anchorGen = this.__imgAnchorGen;
    var movedRows = 0;
    var settle = function() {
      var ctx = self.getScrollContext();
      // 上一步之后句尾还超出本屏几行；这一步量出来没有变小 = 上一步白挪了。行距不齐（段
      // 间距、标题）时让出一行不一定真有一行补进来，再让一行通常就够；连着三步都白挪才是
      // 这一段挪不动（不可分割的块 / 中间隔着强制分页）：拆掉前导，落到锚字所在屏——等于
      // 整页翻。
      var gap = Infinity;
      var stalls = 0;
      var resynced = false;
      for (var round = 0; round < 8; round++) {
        var before = self.getPagePosition(ctx);
        var step = self._flowLeadStep(ctx, span, anchorRange, true);
        if (!step) {
          // 锚字不在本屏 / 下一屏了（上一步挪过了头）：落到锚字所在屏再量一次。
          if (resynced) break;
          resynced = true;
          self._setPagePositionNow(ctx, self._flowAnchorScroll(ctx, anchorRange));
          continue;
        }
        if (step.moved <= 0) break;
        if (step.relocated) {
          gap = Infinity;
          stalls = 0;
          ctx = self.getScrollContext();
          self._setPagePositionNow(ctx, self._flowAnchorScroll(ctx, anchorRange));
          continue;
        }
        stalls = step.gap >= gap ? stalls + 1 : 0;
        if (stalls >= 3) {
          self._dropFlowLead();
          movedRows = 0;
          break;
        }
        movedRows += step.moved;
        gap = step.gap;
        ctx = self.getScrollContext();
        // 前导减行：页号不变，正文往前让；绕回一屏：正文往后推了将近一屏，视口跟到下一屏。
        // 不按锚字所在屏落位——这一步白挪时锚字还留在下一屏，跟过去就成了整页翻。
        if (step.wrapped) self._setPagePositionNow(ctx, before + ctx.pageSize);
      }
      // 收尾：锚字必须在屏内（挪不动 / 轮数用完时等于整页翻到它所在屏）。
      ctx = self.getScrollContext();
      var landing = self._flowAnchorScroll(ctx, anchorRange);
      if (Math.abs(landing - self.getPagePosition(ctx)) >= 1) {
        self._setPagePositionNow(ctx, landing);
      }
      // 同一页号上换了内容：滚动坐标可能没变，选区 / 高亮窄条都要按新排版重来。
      self._clearSelectionOnViewportChange(true);
      if (window.__fushiLanes) window.__fushiLanes.repaint();
      self._measureSplitQuietly(key, span, anchorRange);
      return movedRows;
    };
    var animated = !jumped && this._audioRevealPageTurn === true &&
      this.pageTurnEffect() !== 'none' && this.pageTurnAnimationSupported();
    if (animated) {
      this._audioCueSplit = this._predictSplitAfterAdvance(context, key, span, first);
      // 只有一栏的屏挪行是正文整体平移，播「行移」；多栏 / 对开时正文跨栏回流，不是平移，淡入。
      this.turnLinesAnimated(context, settle,
        first.grid.fragments === 1 ? first.grid.pitch : 0);
      this.whenPageTurnApplied(function() {
        requestAnimationFrame(function() {
          self._realignRevealTarget(anchorRange, anchorGen, true);
        });
      });
    } else {
      this.finishPageTurnAnimation();
      settle();
      window.fushiBridge.emit('onReaderScroll');
      requestAnimationFrame(function() {
        self._realignRevealTarget(anchorRange, anchorGen, false);
      });
    }
    return true;
  },
  _measureSplitQuietly: function(key, span, anchorRange) {
    try {
      this._audioCueSplit = this._measureAudioCueSplit(key, span, anchorRange);
    } catch (e) {
      this._audioCueSplit = null;
    }
  },
  // 以 anchorRange 的起始边所在页为落点页，量整句 span 在落点页之后的第一个字。
  // 返回 {key, span, before, total, tail}：before = 落点页及之前的可数字数，tail = 下一页
  // 第一个字的 Range；整句都在落点页内（或量不到）回 null。字的页号沿文档序单调，二分。
  _measureAudioCueSplit: function(key, span, anchorRange) {
    if (!span) return null;
    var context = this.getScrollContext();
    if (context.pageSize <= 0) return null;
    var currentScroll = this.getPagePosition(context);
    var anchorRect = this.getRect(anchorRange);
    if (!anchorRect) return null;
    var landing = this.alignToPage(context,
      this.turnSpan(context.axis, anchorRect).start + currentScroll);
    var chars = this.audioCueChars(span);
    if (!chars.length) return null;
    var self = this;
    var pageOf = function(k) {
      var rect = self.audioCueCharRect(chars[k]);
      if (!rect) return null;
      return self.alignToPage(context,
        self.turnSpan(context.axis, rect).start + currentScroll);
    };
    var lo = 0;
    var hi = chars.length;
    while (lo < hi) {
      var mid = (lo + hi) >> 1;
      var page = pageOf(mid);
      if (page === null || page <= landing) lo = mid + 1;
      else hi = mid;
    }
    if (lo <= 0 || lo >= chars.length) return null;
    var entry = chars[lo];
    var tail = document.createRange();
    tail.setStart(entry[0], entry[1]);
    tail.setEnd(entry[0], entry[1] + entry[2]);
    return { key: key, span: span, before: lo, total: chars.length, tail: tail };
  },
  // Dart 取本句的跨页分界：JSON {before, total}；不是这句 / 不跨页回 null。
  audioCuePageSplit: function(key) {
    var split = this._audioCueSplit;
    if (!split || split.key !== key) return null;
    return JSON.stringify({ before: split.before, total: split.total });
  },
  // 声音到达下一页第一个字：翻到那一页（跟读淡入），记下后半截，并按新落点页量下一个
  // 分界（一句跨三页时接着挂观察）。返回新分界（同 audioCuePageSplit）或 null。
  revealAudioCueTail: function(key) {
    var split = this._audioCueSplit;
    if (!split || split.key !== key || !split.tail) return null;
    var tail = split.tail;
    this._audioTail = { key: key, range: tail };
    this._audioCueSplit = null;
    this._audioRevealPageTurn = true;
    try {
      // 「按行推进」：后半截也只让出装得下它的行数（一屏装不下的长句每到页边挪一屏以内）。
      if (this._advanceAudioCueLines(key, split.span, tail.cloneRange()) === null) {
        this._measureSplitQuietly(key, split.span, tail);
        this.scrollToRange(tail.cloneRange());
      }
    } finally {
      this._audioRevealPageTurn = false;
    }
    return this.audioCuePageSplit(key);
  },
  dropAudioCueTail: function() {
    this._audioTail = null;
  },
  getScrollContext: function() {
    // 翻页动画：update 回调还没落位（旧页快照未截）时有人读几何，先同步落位并跳过这次
    // 动画——读方拿到的必须是新页，绝不能是旧位置（见 reader_page_turn_script.dart）。
    this._flushPendingPageTurn();
    // TODO-729：单一量纲（对齐安卓 reader-paginated.js getScrollContext）。
    // 列周期 = column-width + column-gap。CSS column-width 已等于 content-box
    // （reader_content_styles.dart 按书写轴分支扣 turn 轴 padding），单列正好填满
    // content-box，故真实列周期 == content-box + gap == pageStep。pageStep 是唯一的
    // 「整页步进 / 对齐 / maxScroll 减项」量纲，废除旧的「步进量与可视区减项」双量。
    // maxScroll = totalSize - pageStep（安卓 totalSize - pageSize 同形）：减项与对齐量
    // 同源，末页 floor 边界与真实最后一列严格对齐，杜绝「翻一半跳章」（旧实现减项用
    // 含 padding 的可视区，与对齐量差 padding-gap → 末页错位 ±gap）。
    var vertical = this.isVertical();
    var scrollEl = document.body;
    var cs = getComputedStyle(scrollEl);
    // 竖排对开（xr 轴）是另一种页几何，单独成段，竖排单条 / 横排的推导一行不动。
    if (vertical && cs.columnWrap === 'wrap') return this._spreadScrollContext(scrollEl, cs);
    var contentBox;
    // TODO-753/792（横排 + 竖排亚像素 pageStep 统一）：列周期 = used column-width +
    // column-gap。直接取 getComputedStyle(scrollEl).columnWidth —— 浏览器对 CSS
    // column-width（横排 `calc(page-width − <ml>vw − <mr>vw)`、竖排
    // `max(F, calc(V − margins − F − chrome))`，两轴都解析成亚像素 used 列宽/列高）的
    // 单次解析结果，与 column-gap 一起就是真实列周期。令 JS 翻页网格步距 pageStep ==
    // 浏览器真实列周期，paginate 的 N×pageStep 绝对网格与真实列严格对齐，残差恒 0：
    //   · 横排（TODO-753 真机取证）：消除整数化 scrollEl.clientWidth（CSSOM client* 被
    //     规范取整成 1265，真实列宽 1265.33）泄漏的 δ≈0.33px/页。
    //   · 竖排（TODO-792/773）：消除「injectedV − 双 parseFloat(padding) 重建」与浏览器
    //     「单次 calc 解析 column-width」之间的亚像素失配 —— body padding 的 used 值按设备
    //     像素网格独立 snap，重建路径与 column-width 解析的取整粒度不同 → 每页同号 δ 经
    //     N×pageStep 网格累积 → 竖排文字越翻越向下偏。读 used columnWidth 让 contentBox
    //     按定义恒等于浏览器列周期分量（CSS 端 columnWidth==contentBox 由
    //     reader_vertical_pitch_invariant_test 代数证明，这里读权威的那个，消重建残差）。
    // 只有 columnWidth 解析失败（'auto'/空 → NaN）才按轴回退旧路径，绝不引入双量纲。
    var resolvedColumnWidth = parseFloat(cs.columnWidth);
    if (resolvedColumnWidth > 0) {
      contentBox = resolvedColumnWidth;
    } else if (vertical) {
      // 竖排兜底：注入纯视口高 V − 上下 padding（TODO-734 与 --reader-viewport-height 成对）。
      var pt = parseFloat(cs.paddingTop) || 0;
      var pb = parseFloat(cs.paddingBottom) || 0;
      contentBox = (this.viewportHeight || scrollEl.clientHeight || window.innerHeight) - pt - pb;
    } else {
      // 横排兜底：整数 clientWidth − 左右 padding（仅 columnWidth 不可用时）。
      var pl = parseFloat(cs.paddingLeft) || 0;
      var pr = parseFloat(cs.paddingRight) || 0;
      contentBox = (scrollEl.clientWidth || this.pageWidth || window.innerWidth) - pl - pr;
    }
    // TODO-743（P0 坍塌地板）：CSS column-width 在 cT+cB+F≥V 坍塌区夹了
    // max(Fpx, calc(...)) 地板（reader_content_styles.dart 的 verticalColumnWidthCss），这里
    // 必须用同一个字号地板，否则坍塌区 contentBox 仍归 1 → pageStep 与浏览器真实列
    // 周期失配复活「翻一半跳章」。fontSize 用 getComputedStyle(scrollEl).fontSize ——
    // 即 CSS `body { font-size: <settings.fontSize>px }` 应用到正文的同一运行时值，
    // 保证 CSS 地板 == JS 地板（不靠注入常量、不会漂）。
    var fontFloor = parseFloat(cs.fontSize) || 1;
    contentBox = Math.max(fontFloor, contentBox);
    var gap = parseFloat(cs.columnGap) || 0;
    // TODO-1285（每页列数根因修复）：一页含 N 列（CSS column-count），页步 =
    // N × 真实列周期(used column-width + gap)。N 从 getComputedStyle(body).columnCount
    // 直接读——与上面读 column-width/column-gap 同一权威真值源（CSS 由
    // reader_content_styles 按 pageColumns 成对发 column-count:N + 子列宽 column-width），
    // 无需注入 state、绝不与 CSS 失步。pageColumns=0（自动/无 column-count）→ columnCount
    // = 'auto' → parseInt → NaN → columns=1 → pageStep = contentBox + gap，与旧单列字节
    // 等价（零行为变化）。子列宽 contentBox 由浏览器亚像素解析，N×(contentBox+gap) 恒等
    // 整页 content-box + gap，翻页网格仍落真实列边界，无 TODO-753/792 亚像素漂移。
    // TODO-1285 健壮化根因修复（「相邻页/上下页内容全露出来」复诉）：pageStep 曾直接乘
    // parseInt(cs.columnCount)，若回读到有效数字才对；但 column-count 与 column-width 并存时，
    // 个别 WebView 会把 getComputedStyle(body).columnCount 回读成 'auto'（parseInt→NaN）。
    // 旧兜底 `if(!(columns>0)) columns=1` 此时把 columns 塌成 1 → pageStep = contentBox+gap
    // = **单列步长**，而 CSS 仍渲染 N 列 → 每次翻页只前进一列、视口内 N−1 列与上一页重叠
    // 露出（正是复诉的「上一页和下一页内容全露出来」）。根因：pageStep 不该脆弱依赖单个
    // columnCount 回读。columnCount 读不到有效数字时**绝不塌成 1**，改从真实几何反推 N——
    // 一页恒等于整 content-box（turn 轴），故 N = round((整 content-box + gap)/(used 子列宽 +
    // gap))，代数上 == 名义列数且不依赖 columnCount。整 content-box 从 turn 轴亚像素读：横排
    // getBoundingClientRect().width−左右 padding（分数精度，避开 TODO-753 的整数 clientWidth），
    // 竖排 this.viewportHeight−上下 padding（与上面竖排 contentBox 兜底同源）。columnCount 正常
    // 回读为数字时仍走原快路径、字节不变（Chromium/WebView2 实测回读 == N，零回归）；pageColumns=0
    // 单列(columnCount='auto')反推得 N=1、pageStep 退回 contentBox+gap，与旧单列字节等价。不改
    // contentBox（仍是 used columnWidth），TODO-753/792 亚像素列周期原样保留。
    var columns = parseInt(cs.columnCount, 10);
    if (!(columns > 0)) {
      var fullTurnBox = vertical
        ? ((this.viewportHeight || scrollEl.clientHeight || window.innerHeight)
            - (parseFloat(cs.paddingTop) || 0) - (parseFloat(cs.paddingBottom) || 0))
        : ((scrollEl.getBoundingClientRect().width || scrollEl.clientWidth
              || this.pageWidth || window.innerWidth)
            - (parseFloat(cs.paddingLeft) || 0) - (parseFloat(cs.paddingRight) || 0));
      columns = Math.max(1, Math.round((fullTurnBox + gap) / (contentBox + gap)));
    }
    var pageStep = columns * (contentBox + gap);
    // TODO-792（竖排「文字向下偏移」根因修复·已下沉到 CSS）：曾一度在这里给竖排 pageStep += O
    // 补偿「列被 V+O 容器拉伸」造成的 realPitch>pageStep，但那只治页间累积、治不了页内逐列斜置
    // （斜置同源于列拉伸）。根因修法是让多列容器 body 高 == 纯 V（reader_content_styles.dart 的
    // `body{height:var(--reader-viewport-height)}`）→ 列不再拉伸、used 列高回 793、realPitch 回
    // 815 == 名义 pageStep。故这里**不再补偿**：contentBox+gap 已等于真实列周期，加 O 反会过冲。
    var totalSize = vertical ? scrollEl.scrollHeight : scrollEl.scrollWidth;
    var maxScroll = Math.max(0, totalSize - pageStep);
    // maxScroll 是分页网格的逻辑尾界（仍以唯一 pageStep 为减项）；浏览器实际能赋给
    // scrollTop/scrollLeft 的终点则由 scroll extent - client extent 决定。chrome inset
    // 会让 pageStep 小于 client extent，两者因此可相差半页。物理尾界不是第二套步长，
    // 只用于最后一张无法整页对齐的 terminal clamp。
    var viewportExtent = vertical ? scrollEl.clientHeight : scrollEl.clientWidth;
    var physicalMaxScroll = Math.max(0, totalSize - viewportExtent);
    // BUG-1764（有声书下一页第一句不翻页）/ BUG-875（竖排行尾单字凭空前翻）的共同根因：
    // 分页网格的**相位**。滚动坐标原点是 body 的 padding box 起始边，而列内容从 content box
    // 起始边开始 —— 两者恰差一个 turn 轴起始 padding。故列 j 的起始滚动坐标恒为
    // contentStart + j*pageStep，而不是 j*pageStep。判「某个 anchor 属于第几列」必须先减掉
    // contentStart 再除 pageStep（见 alignToPage）。turn 轴由 vertical 决定：竖排（vertical-rl
    // 的 inline 轴竖直、列向下堆叠、滚 scrollTop）取 paddingTop，横排取 paddingLeft，与
    // getPagePosition / 各落页锚的起始边取轴严格同源。
    var contentStart = vertical
      ? (parseFloat(cs.paddingTop) || 0)
      : (parseFloat(cs.paddingLeft) || 0);
    return {
      vertical: vertical,
      axis: vertical ? 'y' : 'x',
      scrollEl: scrollEl,
      pageSize: pageStep,
      maxScroll: maxScroll,
      physicalMaxScroll: physicalMaxScroll,
      viewportExtent: viewportExtent,
      contentStart: contentStart,
      // BUG-2325：列间距。alignToPage 拿它当「落页网格的下侧容差」——gap 带里没有任何
      // 内容，落进去的锚只可能是后一列列顶被网格漂移带到线下的字。见 alignToPage。
      columnGap: gap
    };
  },
  // 竖排对开的分页几何（xr 轴，见 isVerticalSpread）。与横排两栏同构：一屏 = N 个 multicol
  // 行（N = 2：右页 + 左页），页步 = N ×（行的块向尺寸 column-height + 行距 row-gap）=
  // content-box 宽 + 行距。两个量都从计算样式回读（CSS 端 verticalSpreadCss 同源），与横排
  // 读 used column-width / column-gap 同理：网格步距 == 浏览器真实行周期。滚动坐标归一化为
  // −scrollLeft（vertical-rl 的滚动原点在右缘、向左为负），contentStart = padding-right
  // （首页内容从右侧页边距内开始）。
  _spreadScrollContext: function(scrollEl, cs) {
    var pl = parseFloat(cs.paddingLeft) || 0;
    var pr = parseFloat(cs.paddingRight) || 0;
    var fullTurnBox = (scrollEl.getBoundingClientRect().width || scrollEl.clientWidth
        || this.pageWidth || window.innerWidth) - pl - pr;
    var gap = parseFloat(cs.rowGap) || 0;
    var fontFloor = parseFloat(cs.fontSize) || 1;
    var pageBox = parseFloat(cs.columnHeight);
    if (!(pageBox > 0)) pageBox = Math.max(fontFloor, (fullTurnBox - gap) / 2);
    pageBox = Math.max(fontFloor, pageBox);
    var pages = Math.max(1, Math.round((fullTurnBox + gap) / (pageBox + gap)));
    var pageStep = pages * (pageBox + gap);
    var totalSize = scrollEl.scrollWidth;
    var viewportExtent = scrollEl.clientWidth;
    return {
      vertical: true,
      axis: 'xr',
      scrollEl: scrollEl,
      pageSize: pageStep,
      maxScroll: Math.max(0, totalSize - pageStep),
      physicalMaxScroll: Math.max(0, totalSize - viewportExtent),
      viewportExtent: viewportExtent,
      contentStart: pr,
      columnGap: gap
    };
  },
  getPagePosition: function(context) {
    if (context.axis === 'xr') return 0 - context.scrollEl.scrollLeft;
    return context.vertical ? context.scrollEl.scrollTop : context.scrollEl.scrollLeft;
  },
  lockRootViewport: function() {
    var root = document.documentElement;
    var didScroll = false;
    if (root.scrollTop !== 0) {
      root.scrollTop = 0;
      didScroll = true;
    }
    if (root.scrollLeft !== 0) {
      root.scrollLeft = 0;
      didScroll = true;
    }
    if (window.scrollX !== 0 || window.scrollY !== 0) {
      window.scrollTo(0, 0);
      didScroll = true;
    }
    return didScroll;
  },
  assignPagePosition: function(context, position) {
    if (context.axis === 'xr') {
      context.scrollEl.scrollLeft = 0 - position;
    } else if (context.vertical) {
      context.scrollEl.scrollTop = position;
    } else {
      context.scrollEl.scrollLeft = position;
    }
    this.lockRootViewport();
  },
  // 瞬时定位的唯一入口（恢复 / 跳转 / 重锚 / 搜索 / 有声书跨多页）：先结束正在播的翻页
  // 动画（落点已写死），再瞬时赋值。只有相邻翻页经 turnPageAnimated 播动画。
  setPagePosition: function(context, position) {
    this.finishPageTurnAnimation();
    return this._setPagePositionNow(context, position);
  },
  _setPagePositionNow: function(context, position) {
    var before = this.getPagePosition(context);
    var clamped = Math.min(Math.max(0, position), context.physicalMaxScroll);
    window.lastPageScroll = clamped;
    this.assignPagePosition(context, clamped);
    // paginate、进度 / 字符 / fragment 恢复、音频定位共用此收口。
    // 同位置的 settle / rAF 重写不清，避免清掉落点后新建的选区。
    if (this.getPagePosition(context) !== before) {
      this._clearSelectionOnViewportChange(true);
    }
    return clamped;
  },
  registerSnapScroll: function(initialScroll) {
    if (window.snapScrollRegistered) return;
    window.snapScrollRegistered = true;
    window.lastPageScroll = initialScroll;
    this.lockRootViewport();
    window.addEventListener('scroll', () => {
      if (this.lockRootViewport()) {
        requestAnimationFrame(() => this.lockRootViewport());
      }
    }, { passive: true });
    document.body.addEventListener('scroll', () => {
      this.lockRootViewport();
      // 拖动跟手 / 松手待翻 / 回弹期间 scroll 本就停在两页之间，不得被吸回旧页。
      if (this._followDrag || this._followDragRelease || this._followRebound) return;
      var context = this.getScrollContext();
      if (context.pageSize <= 0) return;
      var currentScroll = this.getPagePosition(context);
      var snappedScroll = Math.round(currentScroll / context.pageSize) * context.pageSize;
      snappedScroll = Math.min(Math.max(0, snappedScroll), context.physicalMaxScroll);
      if (Math.abs(currentScroll - snappedScroll) > 1) {
        this.assignPagePosition(context, window.lastPageScroll || 0);
      } else {
        window.lastPageScroll = snappedScroll;
      }
    }, { passive: true });
  },
  alignToPage: function(context, offset) {
    // 相位修正（BUG-1764/BUG-875 同源根因）：列 j 的起始滚动坐标 = contentStart + j*pageSize
    // （见 getScrollContext 的 contentStart），所以列号 = floor((anchor − contentStart)/pageSize)。
    // 裸 floor(anchor/pageSize) 相当于把网格整体平移了 contentStart：
    //   · contentStart > gap 时，每列末尾 (contentStart − gap) 那段内容被判进下一列 → 落页前翻
    //     一页（BUG-875 竖排行尾单字凭空翻页的真正来源）；
    //   · 反过来下一列开头那段被判成仍属本列 → 该翻不翻（BUG-1764）。
    // 减相位后 alignToPage 就是精确的列号函数，两个方向的错判同时消失，不需要任何可见性特例。
    // 返回值仍落在 j*pageSize 的滚动网格上（页对齐后内容起始边露出 contentStart 的页边距，
    // 与 paginate / pageStepPosition / minScroll 的网格严格同源，网格本身零变化）。
    //
    // BUG-2325（真机 HiBreak 竖排：有声书跟随读到「句首恰在列顶」的句子时退回前一页，下
    // 一句又翻回来）：列号函数还必须带**下侧容差**，否则它在列边界上是零余量的等号判据。
    // 根因是 pageStep 与浏览器真实列周期之间存在**每页累积**的亚像素差：
    //   · pageStep 由 `parseFloat(getComputedStyle(body).columnWidth)` 推出，而 CSSOM 把
    //     used 值序列化成 3 位小数字符串；
    //   · 浏览器内部把 used 列宽量化到 LayoutUnit（1/64 px）再排版。
    //   两者只有在列宽恰好是 1/64 的整数倍时才相等。真机 824x1648@300dpi → DPR 1.875 →
    //   CSS 视口高 878.9333…px（小数！）→ used 列宽 832.9333…px 被量化成 832.921875px，
    //   而 JS 读到 "832.933px" → pageStep 每页比真实列周期大 0.0111px。第 j 列的真实起始
    //   坐标因此比网格线 j*pageStep 低 j*0.0111px：第 9 页起就低过 0.1px，第 89 页低近 1px。
    //   列顶首字的 anchor 恰好等于该列真实起始坐标，于是 floor 把它判进**前一列** → 视口
    //   退回上一页；下一句 cue 不在列顶，anchor 远离网格线，又翻回来。整数 CSS 视口（列宽
    //   本就是 1/64 倍数）零漂移，所以这条只在小数 DPR 设备上现形。
    // 网格线之前恰好是 column-gap 那一段，**没有任何内容**（前一列内容盒在 gap 之前就结束
    // 了），所以落进 gap 带的锚只可能是后一列被漂移带下来的列顶字。列号按「gap 归属后一列」
    // 定义即可，容差用的是几何真值 gap(22px)，不是拍脑袋的 ε：按上面的漂移率能兜住约 1900
    // 页，且列内任意位置（含列末最后一像素，anchor−phase+gap < (j+1)*pageSize）仍落本列，
    // BUG-875 / BUG-1764 两个方向都不受影响。
    // 不去改 pageStep 本身（把它量化到 1/64 是 Blink 实现细节、跨引擎不成立；改列周期口径
    // 会动到 paginate/minScroll/restore 全部落页路径，见 TODO-753/792 的历史）。
    var phase = context.contentStart || 0;
    var gapTolerance = context.columnGap || 0;
    return Math.floor(Math.max(0, offset - phase + gapTolerance) / context.pageSize) * context.pageSize;
  },
  alignContentStartToPage: function(context, offset) {
    // TODO-1179：章首落点只能向下偏置到「包含首行内容边」的那一页。firstContentEdge
    // 恰落在页边界下方 <1px（k*pageStep-ε，sub-pixel）时旧 Math.round 会向上取整到页 k，
    // 但首行内容边实际在页 k-1 → minScroll 抬到页 k、手动前进跳章 progress=0 落第二页、
    // 整页首行被跳。内容起始边恒属于它所在页(floor)，floor 对边界上/下方 sub-pixel 都落
    // 「含首行」那页，绝不跳过首行（宁可多显示半列 padding）。与 scrollToCharOffset /
    // scrollToProgressPaged 的 floor(alignToPage) 落页锚同量纲；此函数只被 minScroll
    // 一处调用，无其它场景受影响。
    // BUG-2325：alignToPage 起带 gap 下侧容差（列顶字不再被网格漂移判进前一列）；章首落点
    // **不吃**这条容差——这里的语义是「绝不跳过首行」，首行内容边真落在前一列末时必须留在
    // 前一列，吃了容差反而会把它推进下一列、跳过首行。故保留裸相位 floor。
    var phase = context.contentStart || 0;
    return Math.floor(Math.max(0, offset - phase) / context.pageSize) * context.pageSize;
  },
  pageStepPosition: function(currentScroll, pitch) {
    if (pitch <= 0) return currentScroll;
    var nearestPage = Math.round(currentScroll / pitch) * pitch;
    return Math.abs(currentScroll - nearestPage) <= 1 ? nearestPage : currentScroll;
  },
  scrollToRange: function(range) {
    // BUG-2744：揭示的目标即阅读器此刻的语义落点，替换恢复锚（见 registerImageLateAnchor）。
    // 不论这次是否真的翻页都要登记：跨图暂停滚到尚未 load 的插图时，0 尺寸占位常还在当前
    // 页（不翻），load 撑开后插图才挪到下一页，得靠这个锚把视口带过去。
    this.registerImageLateAnchor({target: range});
    return this._alignRangeToPage(range);
  },
  _alignRangeToPage: function(range) {
    // BUG-5650：卷页预览中（curlPreview 把正文瞬时落到相邻页，Flutter 覆盖层正盖着截下的
    // 原页卷动）页位置归卷页所有。有声书跟读每换一句就揭示一次，旧实现在预览期间照样
    // 落页，把正文写回当前句所在的原页——卷起的纸下面露出的不是下一页而是同一页，看上去
    // 和上一页叠在一起。与 reapplyImageLateAnchor / _realignRevealTarget 同一处理：只记
    // pending，回卷后 curlRevert 按 scrollToRange 已登记的揭示目标补做，提交翻页则作废。
    if (this._curl) {
      this._curlLateAnchorPending = true;
      return false;
    }
    var context = this.getScrollContext();
    if (context.pageSize <= 0) return false;
    var rect = this.getRect(range);
    var currentScroll = this.getPagePosition(context);
    // BUG-4808：下面「落页后下一帧再落一次」的回调按**当时仍登记着的揭示目标**重算，不写
    // 这里捕获的像素值。锚代际在回调前变了（用户翻页 / 新的恢复或揭示替换了目标）= 位置已
    // 归别人所有，回调不动；没变则重量一次 range（迟到图片在这一帧里把目标顶到别的页时，
    // 跟到目标的新页而不是把视口拽回旧页）。
    var anchorGen = this.__imgAnchorGen;
    // TODO-881：落页锚取起始边（竖排 rect.top、横排 rect.left），与
    // restoreToCharOffset / jumpToFragment / scrollToCharOffset 统一。
    // 旧实现用首段 rect 的几何中点（top/bottom 或 left/right 取中），句首落列后
    // 半段时中点越界相邻列 → floor 前翻，下一句又翻回 = 有声书自动读翻页抖动。
    // 起始边锚恒落「句子起点所在页」，不越界。轴向语义已被起始边路径锁定，不自创轴向。
    // 竖排对开（xr 轴）的起始边是 rect.right（归一化到 body 右缘，见 turnSpan）。
    var startEdge = this.turnSpan(context.axis, rect).start;
    var anchor = startEdge + currentScroll;
    var targetScroll = this.alignToPage(context, anchor);
    // BUG-1764（有声书跟随读到下一页第一句时不翻页）：这里曾有一条
    // `if (startEdge >= 0 && startEdge < context.viewportExtent) return false;` 的
    // 「已可见即不翻」短路，是 BUG-875（竖排行尾单字凭空前翻）的旧修法。它用 client 视口
    // extent 当可见判据，而 client 视口比一页真正的内容（contentBox）宽出 turn 轴两侧 padding：
    // 只要**结束边** padding > column-gap（横排 W>1100px 的宽屏、竖排字号>22 或底栏占位 /
    // 移动端系统 inset），下一页开头那段就落在 [pageStep, viewportExtent) 带内被判成「本页可见」
    // → 该翻不翻，要等到再下一句才翻，表现为「下一页第一句不自动翻页」。
    // 而 BUG-875 的行尾单字与本 bug 的下一页首句在 startEdge / targetScroll 上取值完全相同，
    // 单一阈值结构上区分不了两者 —— 说明判据维度本身就错了。真正的根因是 alignToPage 缺列
    // 网格相位（见那里的注释）：补上相位后，`targetScroll === currentScroll` 已经精确表达
    // 「句首就在本页」，两个方向的错判同时消失，这条特例短路不再需要，删除。
    if (targetScroll === currentScroll) return false;
    var self = this;
    // 有声书跟读（highlightSentenceAudioCue 揭示期间才置 _audioRevealPageTurn）落到**相邻页**
    // 时固定淡入；跨多页、搜索命中、插图揭示等其余 reveal 一律瞬时。
    if (this._audioRevealPageTurn === true && this.pageTurnEffect() !== 'none' &&
        Math.round(Math.abs(targetScroll - currentScroll) / context.pageSize) === 1) {
      this.turnPageAnimated(context, targetScroll, targetScroll > currentScroll, 'fade');
      this.whenPageTurnApplied(function() {
        requestAnimationFrame(function() {
          self._realignRevealTarget(range, anchorGen, true);
        });
      });
      return true;
    }
    this.setPagePosition(context, targetScroll);
    requestAnimationFrame(function() {
      self._realignRevealTarget(range, anchorGen, false);
    });
    return true;
  },
  // _alignRangeToPage 落页后下一帧的复核：揭示目标仍是当前语义锚（代际未变）才按它**现在**
  // 的几何重新落页。keepPageTurn = 正在播跟读淡入，只在位置不符时瞬时改写、不打断动画
  // （与旧实现同）；否则经 setPagePosition 无条件重设（防 reflow 把 scroll 归零）。
  // 卷页预览中（curlPreview 不换锚代际，正文暂时落在相邻页）与 reapplyImageLateAnchor 同样
  // 处理：不在预览页上写位置（否则正文被写回揭示页，而 _curl.base / target 仍指着预览），
  // 记 pending，回卷后由 curlRevert 按仍登记着的揭示目标补做，提交翻页则作废。
  _realignRevealTarget: function(range, anchorGen, keepPageTurn) {
    if (this.__imgAnchorGen !== anchorGen) return;
    if (this._curl) {
      this._curlLateAnchorPending = true;
      return;
    }
    var context = this.getScrollContext();
    if (context.pageSize <= 0) return;
    var anchor = this.turnSpan(context.axis, this.getRect(range)).start
      + this.getPagePosition(context);
    var targetScroll = this.alignToPage(context, anchor);
    if (!keepPageTurn) {
      this.setPagePosition(context, targetScroll);
    } else if (this.getPagePosition(context) !== targetScroll) {
      this._setPagePositionNow(context, targetScroll);
    }
  },
  contentLastPageScroll: function(context) {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    return metrics.maxScroll;
  },
  contentFirstPageScroll: function(context) {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    return metrics.minScroll;
  },
  warmPaginationMetrics: function() {
    if (this.paginationMetrics) return;
    var run = () => {
      if (this.paginationMetrics) return;
      this.buildPaginationMetrics();
    };
    if (window.requestIdleCallback) {
      window.requestIdleCallback(run, { timeout: 1000 });
    } else {
      setTimeout(run, 200);
    }
  },
  buildPaginationMetrics: function() {
    var context = this.getScrollContext();
    var currentScroll = this.getPagePosition(context);
    // TODO-1179：context.maxScroll = totalSize − pageStep，单一量纲下应恰为末列页的
    // 整页倍数；但竖排 vh/chrome-inset sub-pixel 使 totalSize 比 numCols*pageStep 少
    // 零点几 px → 裸 floor 把 P*pageStep−ε 砍成 (P−1)*pageStep，末列整页(含末行)不可达
    // → 手动后退跳章 progress=0.99 落 maxScroll 停在倒数第二页、末行被跳。加 1px 容差吸收
    // sub-pixel 下溢（要真多一页需近乎一整列真实尾随空间，容差绝不越界；下方 maxScroll 仍
    // 被 lastContentScroll 上限夹住不越过末内容页，setPagePosition 再 clamp 到
    // context.physicalMaxScroll，绝不 overscroll）。与 pageStepPosition / alignContentStartToPage
    // 的 1px sub-pixel 归一同口径。
    var maxAlignedScroll = Math.floor((context.maxScroll + 1) / context.pageSize) * context.pageSize;
    if (context.pageSize <= 0) {
      var emptyMetrics = { minScroll: 0, maxScroll: 0, totalChars: 0, progressStops: [] };
      this.paginationMetrics = emptyMetrics;
      return emptyMetrics;
    }
    var lastContentEdge = 0;
    var firstContentEdge = null;
    var progressStops = [];
    // 章内字数与节点序列取自文本索引，这里只量几何：每个有字的节点一次 getClientRects，
    // 全程复用一个 Range（每节点新建会在回收前留下上千个 live Range，拖慢其后的 DOM 变动）。
    var index = this._textIndex();
    var nodes = index.nodes;
    var totalChars = index.total;
    var range = document.createRange();
    // 竖排对开（xr 轴）的坐标要减 body 右缘；整个度量循环不滚动、不改样式，右缘不变，
    // 循环外读一次（turnSpan 每次调用都读一遍，全章逐矩形就是上万次重复读）。
    var bodyRight = context.axis === 'xr' ? document.body.getBoundingClientRect().right : 0;
    for (var n = 0; n < nodes.length; n++) {
      range.selectNodeContents(nodes[n]);
      // 每节点只量一次矩形：落点矩形与 getRect(range) 同一判据（firstPaintedRect，没有矩形才
      // 退回包围盒），不再让 getRect 重量一遍。
      var rects = range.getClientRects();
      var progressRect = this.firstPaintedRect(rects) || range.getBoundingClientRect();
      var nodeStartEdge = progressRect && progressRect.width > 0 && progressRect.height > 0
        ? this.turnSpanWithin(context.axis, progressRect, bodyRight).start + currentScroll
        : null;
      for (var i = 0; i < rects.length; i++) {
        var rect = rects[i];
        if (rect.width <= 0 || rect.height <= 0) continue;
        var span = this.turnSpanWithin(context.axis, rect, bodyRight);
        var startEdge = span.start + currentScroll;
        var endEdge = span.end + currentScroll;
        firstContentEdge = firstContentEdge === null ? startEdge : Math.min(firstContentEdge, startEdge);
        lastContentEdge = Math.max(lastContentEdge, endEdge);
      }
      if (nodeStartEdge !== null) {
        progressStops.push({ scroll: nodeStartEdge, exploredChars: n + 1 < nodes.length ? index.starts[n + 1] : totalChars });
      }
    }
    var media = document.querySelectorAll('img, svg, image, video, canvas');
    for (var j = 0; j < media.length; j++) {
      var mediaRect = media[j].getBoundingClientRect();
      if (mediaRect.width <= 0 || mediaRect.height <= 0) continue;
      var mediaSpan = this.turnSpanWithin(context.axis, mediaRect, bodyRight);
      var mediaStart = mediaSpan.start + currentScroll;
      var mediaEnd = mediaSpan.end + currentScroll;
      firstContentEdge = firstContentEdge === null ? mediaStart : Math.min(firstContentEdge, mediaStart);
      lastContentEdge = Math.max(lastContentEdge, mediaEnd);
    }
    var startAlignedScroll = firstContentEdge === null ? 0 : this.alignContentStartToPage(context, firstContentEdge);
    // BUG-2819：末页 = 最后内容边所在的那一列，列号同样要先减相位 contentStart（与
    // alignToPage / alignContentStartToPage 同源：列 j 的内容从 contentStart + j*pageSize
    // 开始）。裸 floor 把每列末尾 (contentStart − gap) 那段判进下一格——末行接近满行时
    // lastContentScroll 多算一页。旧几何下它被 maxAligned 盖住；WebKit 分页末尾补一栏后
    // maxAligned 跟着变大，末页就被推到补出来的那一栏的空白上。
    var lastContentPhase = context.contentStart || 0;
    var lastContentScroll = lastContentEdge <= 0 ? 0 : Math.floor(Math.max(0, lastContentEdge - 1 - lastContentPhase) / context.pageSize) * context.pageSize;
    var maxScroll = Math.min(maxAlignedScroll, lastContentScroll);
    // The real browser scroll endpoint can fall between two absolute
    // page-grid lines. BUG-2819: WebKit's scroll extent omits the multicol
    // body's inline-end padding (right margin / bottom margin + chrome inset),
    // so the last aligned page was out of reach and every chapter's last page
    // rendered shifted by that margin; the Apple paginated CSS now pads the
    // flow with one trailing column (_webKitPaginatedScrollEndCss), and this
    // branch is only a fallback. If content continues beyond the last
    // reachable aligned line, expose exactly that physical endpoint as one
    // partial terminal page. This keeps every intermediate turn on N*pitch,
    // makes the final turn finite, and never creates a blank page after the
    // actual last-content grid line. A <=1px physical shortfall retains the
    // aligned value so existing sub-pixel boundary normalization still works.
    if (maxScroll > context.physicalMaxScroll + 1) {
      maxScroll = context.physicalMaxScroll;
    }
    if (lastContentScroll > maxScroll + 1 &&
        context.physicalMaxScroll > maxScroll + 1) {
      maxScroll = Math.min(lastContentScroll, context.physicalMaxScroll);
    }
    var minScroll = Math.min(maxScroll, startAlignedScroll);
    progressStops.sort(function(a, b) { return a.scroll - b.scroll; });
    var metrics = {
      minScroll: minScroll,
      maxScroll: maxScroll,
      totalChars: totalChars,
      progressStops: progressStops
    };
    this.paginationMetrics = metrics;
    return metrics;
  },
  // 可选 atScroll：按任意页位置求进度（默认当前页）。getLastVisibleCharOffset 的降级
  // 路径传 `getPagePosition + pageSize`（下一页页首）得「下一页页首之前的累计字数」——
  // 节点粒度、随 scroll 单调，无需临时 setPagePosition 探测（那会触发 snap 监听 /
  // scroll 回传递归 / 闪屏）。
  calculateProgress: function(atScroll) {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    if (metrics.totalChars <= 0) return 0;
    return this.exploredCharsBeforeScroll(metrics, atScroll) / metrics.totalChars;
  },
  // progressStops 二分：起始边 <= scroll 的最后一个文本节点的累计字数（含该节点全部）。
  // atScroll 缺省取当前页位置。
  exploredCharsBeforeScroll: function(metrics, atScroll) {
    var scroll = atScroll === undefined
      ? this.getPagePosition(this.getScrollContext())
      : atScroll;
    var stops = metrics.progressStops;
    var low = 0;
    var high = stops.length - 1;
    var exploredChars = 0;
    while (low <= high) {
      var mid = Math.floor((low + high) / 2);
      if (stops[mid].scroll <= scroll) {
        exploredChars = stops[mid].exploredChars;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return exploredChars;
  },
  // 与 exploredCharsBeforeScroll 同口径（节点粒度、含锚字所在节点全部），但按章内
  // 字符偏移查而不按滚动位置：几何锚持有期间进度要描述锚，不描述临时排版的页
  // （BUG-3446）。progressStops 按滚动序排列，exploredChars 单调不减。
  exploredCharsThroughCharOffset: function(charOffset) {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    var stops = metrics.progressStops;
    for (var i = 0; i < stops.length; i++) {
      if (stops[i].exploredChars > charOffset) return stops[i].exploredChars;
    }
    return metrics.totalChars;
  },
  // BUG-1241：最后一页的 progress 是「视口首字符 / 全章字符」，只要末页还能显示多行，
  // 它就天然停在 0.99 左右，不能拿来判断用户是否真的到达章末。末页判定必须读分页
  // 几何的 terminal clamp；fushiProgressDetails 会在此为 true 时把持久进度钳到 100%。
  isAtEnd: function() {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    var context = this.getScrollContext();
    return this.getPagePosition(context) >= metrics.maxScroll - 1;
  },
  // 分页 caret 探点 → 章内学习单位偏移（与 getFirstVisibleCharOffset 同口径：
  // nodeStartOffsets 基址 + 节点内 isUnitEnd 累加）。返回 { offset, node, index }
  // （offset = caret 位置之前的单位数，node/index = caret 落点，供调用方判该字是否在页内），
  // caret 失败 / 落点无文本节点 / 基址缺失返 null——调用方各自决定降级路径。
  //
  // textOnly：探点落在**元素**上（插图 `<p><img>` / 空行 / 章容器 / body）也算失败。此时
  // caret 的 startOffset 是子节点下标不是字符下标，取元素子树首个文本节点会在章容器上算出
  // 章首附近的假偏移（BUG-2492）；页首探点（getFirstVisibleCharOffset）必须把它当失败去走
  // 几何扫描。页尾探点（getLastVisibleCharOffset）不传：落在元素上时取子树首个文本节点，
  // 算不准由 `end <= start` 的二分降级兜住。
  _charOffsetAtPoint: function(x, y, textOnly) {
    var range = document.caretRangeFromPoint(x, y);
    if (!range || !range.startContainer) return null;
    var target = range.startContainer;
    if (target.nodeType !== Node.TEXT_NODE) {
      if (textOnly) return null;
      var walker = this.createWalker(target);
      target = walker.nextNode();
      if (!target) return null;
    }
    var baseOffset = this.nodeStartOffsets.get(target);
    if (baseOffset === undefined) {
      this.buildNodeOffsets();
      baseOffset = this.nodeStartOffsets.get(target);
      if (baseOffset === undefined) return null;
    }
    var localChars = 0;
    var text = target.textContent;
    var limit = Math.min(range.startOffset, text.length);
    for (var i = 0; i < limit; i++) {
      var cp = text.codePointAt(i);
      if (window.fushiStudyUnits.isUnitEnd(text, i)) localChars++;
      if (cp > 0xFFFF) i++;
    }
    return { offset: baseOffset + localChars, node: target, index: limit };
  },
  // caret 落点处的那个字是否覆盖探点（沿行轴：横排 x 落在字的 [left,right]、竖排 y 落在
  // [top,bottom]）。caretRangeFromPoint 在探点落于字左半时返「该字之前」、落于右半 / 行尾
  // 空白时返「该字之后」；末字偏移只有前者需要 +1，后者 caret 之前的单位数已是半开区间 end。
  _caretCharCoversPoint: function(caret, x, y, vertical) {
    var text = caret.node.textContent;
    if (caret.index >= text.length) return false;
    var cp = text.codePointAt(caret.index);
    var range = document.createRange();
    range.setStart(caret.node, caret.index);
    range.setEnd(caret.node, caret.index + (cp > 0xFFFF ? 2 : 1));
    var rect = this.getRect(range);
    if (!rect || rect.width <= 0 || rect.height <= 0) return false;
    return vertical
      ? (rect.top <= y && rect.bottom >= y)
      : (rect.left <= x && rect.right >= x);
  },
  // 当前页可见字符区间的终点（半开 [start, end) 的 end，章内学习单位偏移）。统计口径
  // 「翻走即计 + 覆盖并集」需要每次进度采样同时拿到可见区间两端；起点是
  // getFirstVisibleCharOffset（页首角 caret），这里探页尾角：竖排（列自上而下堆叠、行自右
  // 向左）末字在左下 (paddingLeft+2, clientHeight−paddingBottom−2)，横排末字在右下
  // (clientWidth−paddingRight−2, clientHeight−paddingBottom−2)。探边量纲与
  // getFirstVisibleCharOffset 同为 body-relative（分页 body 填满视口左上角）。
  // 降级：caret 失败或算出 end <= start 时走 exploredCharsBeforeScroll(下一页页首)
  // （节点粒度、单调，见 calculateProgress 注释）；isAtEnd 时 end = 章总字数。
  // 不用 countCharsBeforeViewportPaged：它比较的轴（竖排 rect.left）与分页滚动轴（竖排 y）
  // 不一致，算不出页尾；不用临时 setPagePosition 探测再滚回（snap 监听 / scroll 回传递归 /
  // 闪屏）。startOffset 可选：调用方已算好 getFirstVisibleCharOffset 时传入免二次 caret。
  getLastVisibleCharOffset: function(startOffset) {
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    if (metrics.totalChars <= 0) return -1;
    // BUG-2492：调用方传入的起点必须真的画在本页，否则 [起点, 页尾) 不是本页可见区间、
    // 不能交给统计（返 -1 → Dart 不 arrive）。先于 isAtEnd 短路：末页起点错时钳到
    // total 同样是整段幻象。
    if (typeof startOffset === 'number' && startOffset >= 0
        && !this.charOffsetOnCurrentPage(startOffset)) {
      return -1;
    }
    if (this.isAtEnd()) return metrics.totalChars;
    var context = this.getScrollContext();
    var start = (typeof startOffset === 'number' && startOffset >= 0)
      ? startOffset
      : this.getFirstVisibleCharOffset();
    var cs = getComputedStyle(document.body);
    var pl = parseFloat(cs.paddingLeft) || 0;
    var pr = parseFloat(cs.paddingRight) || 0;
    var pb = parseFloat(cs.paddingBottom) || 0;
    var x = context.vertical ? (pl + 2) : (document.body.clientWidth - pr - 2);
    var y = document.body.clientHeight - pb - 2;
    var end = -1;
    var caret = this._charOffsetAtPoint(x, y);
    if (caret) {
      end = caret.offset
        + (this._caretCharCoversPoint(caret, x, y, context.vertical) ? 1 : 0);
    }
    if (end <= start) {
      end = this.exploredCharsBeforeScroll(
        metrics, this.getPagePosition(context) + context.pageSize);
    }
    if (end > metrics.totalChars) end = metrics.totalChars;
    return end > start ? end : -1;
  },
  pageInfo: function() {
    // Page numbers only make sense once layout has settled. During a
    // pending re-anchor rAF (page-size / chrome-inset transition) getPagePosition
    // can read a transiently reset scrollTop (see setChromeInsets / HBK-REG-004),
    // which would mis-report page 1 — so bail and let the caller show no page.
    if (this._reanchorPending === true) return null;
    var context = this.getScrollContext();
    if (context.pageSize <= 0) return null;
    // Intermediate pages remain on the absolute pitch grid. The final page may
    // be a physical terminal clamp between grid lines when chrome insets make
    // the next full line unreachable, so count it as one additional page.
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    var span = Math.max(0, metrics.maxScroll - metrics.minScroll);
    var alignedTurns = Math.floor((span + 1) / context.pageSize);
    var alignedEnd = metrics.minScroll + alignedTurns * context.pageSize;
    var hasPartialTerminal = metrics.maxScroll - alignedEnd > 1;
    var totalPages = alignedTurns + 1 + (hasPartialTerminal ? 1 : 0);
    var currentScroll = this.getPagePosition(context);
    var page = hasPartialTerminal && currentScroll >= metrics.maxScroll - 1
      ? totalPages
      : Math.round((currentScroll - metrics.minScroll) / context.pageSize) + 1;
    if (page < 1) page = 1;
    if (page > totalPages) page = totalPages;
    return { currentPage: page, totalPages: totalPages };
  },
  // 恢复/跳锚共用的落点 settle：等一帧让恢复滚动引发的 reflow 落定，重设落点 + 注册
  // snap 基线，然后立刻通知 Dart 恢复完成。
  //
  // TODO-perf（跨章）：旧实现是两层嵌套 setTimeout(16)——第一层重设落点（有实义），
  // **第二层什么都不做**，只为再拖 16ms 才通知 Dart。真机分段计时（[chapter-perf]
  // js.restore 35~44ms vs 跨章总耗时 ~96ms）显示这两层固定延迟占了跨章耗时的三分之一。
  // 落点在第一层回调里已被 setPagePosition 同步写死，Dart 收到通知后读到的就是这个
  // 位置；再空等一帧不改变任何落点，只是让「内容就绪」晚 16ms、遮罩多留一帧。故删掉
  // 第二层，保留第一层的「等一帧再重设」防 reflow 语义。
  //
  // BUG-4808：「重设」的是**语义锚**，不是 16ms 前读到的像素值。旧实现把入口捕获的
  // (context, pos) 原样写回：这 16ms 内若有迟到的图 load（reapplyImageLateAnchor 已按语义锚
  // 把视口挪到正确页）、或程序化揭示换了目标，回调就把旧像素位置盖回去，之后没有第二张图
  // load 就再没人纠正，随后的进度回传还会把错位置落库。现在回调按已登记的锚重算一次
  // （reapplyImageLateAnchor：字符 / progress / fragment / 揭示目标，与图片 load 同一条路，
  // 对稳定排版幂等，等价于「重设落点」）；锚已被清（用户翻页 / 滚动意图）说明位置已归别人
  // 所有，不再写位置。snap 基线一律取**此刻**的真实位置。
  //
  // 重算只在**位置被动过**时做：入口刚落定的位置（landed）只用来比较、绝不写回。位置原封
  // 未动 = 这 16ms 里没有 reflow 把 scroll 归零、也没有别人改写，「重设落点」没有可做的事；
  // 而重算并不便宜——字符锚要从章首走到锚字、progress 锚要两遍全章计数，都排在通知 Dart
  // 之前（实测 11 万字 / 8400 个文本节点的章，桌面 Chromium 上章末字符锚 ~100 ms、progress
  // 中段 ~60 ms，与入口落点本身同量级）。排版在窗口内变了而位置没变的情形各有自己的所有者：
  // 图片 load 监听自己调 reapplyImageLateAnchor（load 事件还在队列里时也一样，轮到它就
  // 重锚）；几何 / 样式变化走各自的重锚 token。
  _settleAndNotify: function() {
    var self = this;
    var landed = this.getPagePosition(this.getScrollContext());
    setTimeout(this._restoreCallback(function() {
      if (self.getPagePosition(self.getScrollContext()) !== landed) {
        self.reapplyImageLateAnchor();
      }
      self.registerSnapScroll(self.getPagePosition(self.getScrollContext()));
      self.notifyRestoreComplete();
    }), 16);
  },
  restoreProgress: async function(progress) {
    this._invalidateGeometryReanchor();
    await document.fonts.ready;
    var context = this.getScrollContext();
    this.scrollToProgressPaged(context, progress);
    // BUG-1140 第二轮：登记本次 progress 落点供迟到的图 load 后语义重锚，**含中段**。
    // progressStops 是字符域，按同一 progress 重算 = 落回同一批字符所在页，严格优于停在
    // 被图片顶走的 scroll 上。任一用户翻页(paginate)清资格。
    this.registerImageLateAnchor({progress: progress});
    this._settleAndNotify();
  },
  // BUG-162: 退出再进的精确恢复——按 section 内绝对字符偏移落到该字符真实所在页
  // （成熟 scrollToCharOffset 路径，是「存→取」不动点），替代粗粒度
  // restoreProgress/scrollToProgressPaged（alignToPage 取整落相邻页）。charOffset<0
  // （旧存档无精确锚）回退章首；调用方在 initialCharOffset<0 时改走 restoreProgress。
  restoreToCharOffset: async function(charOffset) {
    this._invalidateGeometryReanchor();
    await document.fonts.ready;
    var context = this.getScrollContext();
    // BUG-492 (TODO-1053 Bug A) 越界兜底：旧脏收藏 charAnchor 属于相邻错章，恢复加载
    // 本章后可能超本章字符总数 → scrollToCharOffset 静默 no-op 停在页 1 附近。越界回退
    // 章首（scrollToProgressPaged 0），比静默停错位可诊断。范围内走精确定位，行为不变。
    // TODO-1229 (BUG-594)：charOffset 0 == 章节绝对起点（0 字已读）。若本章以插图页开篇，
    // 首个文本字符位于插图之后的下一页，而 scrollToCharOffset 只走文本节点（createWalker）
    // 会落到「首个文本页」跳过插图页。章首语义必须与 restoreProgress(0) 一致——scrollToProgressPaged(0)
    // 走 minScroll，buildPaginationMetrics 的 firstContentEdge 已含前导 block 图，落点即插图页。
    // 故 <=0 一律走 minScroll，绝不越过章首插图（跨章 renav / _syncPageSize 宽变重导以 charOffset 0
    // 重锚时不再跳页）。>0 的精确锚行为不变。
    if (charOffset <= 0 || !this.charOffsetInRange(charOffset)) {
      this.scrollToProgressPaged(context, 0);
      this.registerImageLateAnchor({progress: 0});
    } else {
      this.scrollToCharOffset(charOffset);
      // BUG-1140 第二轮：字符锚是**布局无关**的真相，迟到图片 load 后按同一个 charOffset
      // 重算即回到「图片本来就在」的落点。旧实现在这里什么都不登记 → 精确锚恢复（退出重进 /
      // 收藏跳转 / 有声书 seek 落中段）在图文混排章完全裸奔，位置漂了还会被落库。
      this.registerImageLateAnchor({charOffset: charOffset});
      this._holdRestoredAnchor(charOffset);
    }
    this._settleAndNotify();
  },
  // fragment 落点的纯几何对齐（jumpToFragment 与迟到图片重锚共用同一份换算，避免
  // 重锚复制一份会漂开的算法）。命中返 true 并已 setPagePosition，未命中返 false。
  alignToFragmentTarget: function(fragment) {
    var context = this.getScrollContext();
    var rawFragment = (fragment || '').trim();
    var target = rawFragment && (document.getElementById(rawFragment) || document.getElementsByName(rawFragment)[0]);
    if (context.pageSize <= 0 || !target) return false;
    var rect = this.getRect(target);
    var currentScroll = this.getPagePosition(context);
    var anchor = this.turnSpan(context.axis, rect).start + currentScroll;
    this.setPagePosition(context, this.alignToPage(context, anchor));
    return true;
  },
  jumpToFragment: async function(fragment) {
    this._invalidateGeometryReanchor();
    await document.fonts.ready;
    var context = this.getScrollContext();
    if (!this.alignToFragmentTarget(fragment)) {
      this.clearImageLateAnchor();
      this.registerSnapScroll(this.getPagePosition(context));
      this.notifyRestoreComplete();
      return false;
    }
    // BUG-1140 第二轮：目录/内链跳转同样在图片 decode 之前落点，登记 fragment 锚让迟到
    // 图片 load 后按同一个目标元素重新对齐。
    this.registerImageLateAnchor({fragment: fragment});
    this._settleAndNotify();
    return true;
  },
  paginate: function(direction) {
    // 卷页（Flutter 覆盖层，page_curl.dart）已经把正文预览到了相邻页：这次 paginate 是
    // 它的提交，消费预览、不再多翻一页。方向对不上就先撤销预览再照常翻。
    var curl = this._curl;
    if (curl) {
      this._curl = null;
      this._curlLateAnchorPending = false;
      if (curl.direction === direction) {
        // 卷页提交 = 用户真翻了页：这里才放弃图片 late-load 重锚资格（预览不放弃）。
        this.clearImageLateAnchor();
        // 先回原位再经 setPagePosition 落到目标：清选区等收口按「真换了页」照常
        // 触发一次。两次赋值在同一个 JS 任务里，中间不会画出原页。
        this.assignPagePosition(curl.context, curl.base);
        this.setPagePosition(curl.context, curl.target);
        return "scrolled";
      }
      this.assignPagePosition(curl.context, curl.base);
    }
    var step = this.adjacentPageStep(direction);
    // TODO-1229 案B：用户翻页即放弃图片 late-load 重锚资格——避免把用户已翻走的位置
    // 拽回恢复锚（重锚只在恢复落地后、用户尚未翻页的窗口内有效）。放在
    // adjacentPageStep 之后：它先落定待决的几何重锚，清资格会把待决 token 一并作废。
    this.clearImageLateAnchor();
    if (!step) return "limit";
    this.turnPageAnimated(step.context, step.target, direction === "forward");
    return "scrolled";
  },
  // 卷页预览：正文瞬时落到相邻页，不记账、不广播进度（pageTurnBusy 期间进度采样
  // 返 null）。返回 'limit' = 那个方向没有相邻页（章首 / 章末）。
  curlPreview: function(direction) {
    this.finishPageTurnAnimation();
    this._resetFollowDragVisual();
    this.curlRevert();
    var step = this.adjacentPageStep(direction);
    if (!step) return "limit";
    this._curl = {
      context: step.context,
      base: this.getPagePosition(step.context),
      target: step.target,
      direction: direction
    };
    this.assignPagePosition(step.context, step.target);
    return "ok";
  },
  curlRevert: function() {
    var curl = this._curl;
    if (!curl) return;
    this._curl = null;
    this.assignPagePosition(curl.context, curl.base);
    // 预览期间到达的迟到图片重锚：回到原页后补做（用户没翻页，资格仍在）。
    if (this._curlLateAnchorPending) {
      this._curlLateAnchorPending = false;
      this.reapplyImageLateAnchor();
    }
  },
  // 相邻整页的落点（paginate 与卷页预览共用）。null = 那个方向已到章首 / 章末。
  // 只算落点、不记翻页账：放弃图片 late-load 重锚资格属于「用户真翻了页」，在
  // paginate 里做，卷页预览后回卷不能把资格弄丢。
  adjacentPageStep: function(direction) {
    // 相对翻页先落定自己的几何补偿；reflow 若暂时把 scroll 归零，不能从章首翻。
    this._settleGeometryReanchor();
    var context = this.getScrollContext();
    if (context.pageSize <= 0) return null;
    var currentScroll = this.getPagePosition(context);
    var metrics = this.paginationMetrics || this.buildPaginationMetrics();
    var minAlignedScroll = metrics.minScroll;
    var maxAlignedScroll = metrics.maxScroll;
    var pitch = context.pageSize;
    var stepScroll = this.pageStepPosition(currentScroll, pitch);
    var pageCoordinate = stepScroll / pitch;
    var nearestPage = Math.round(pageCoordinate);
    if (Math.abs(pageCoordinate - nearestPage) * pitch <= 1) {
      pageCoordinate = nearestPage;
    }
    // BUG-169：从可能未对齐的 currentScroll 出发先算「严格相邻整页边界」再 clamp，
    // 是否真翻页由 clamp 后的 target 与当前位置比较得出（共用同一 target，首/末页
    // 判定与步长计算一致）。pageCoordinate 延续 1px 页边界契约先规范化近整数商；
    // forward 取 floor(pageCoordinate)+1、backward 取 ceil(pageCoordinate)-1：
    // 对齐时与「当前页 ±1」等价、错位时永远只走一页，
    // 不会像旧 round((cur±pitch)/pitch) 那样把当前页算成相邻页跳 2 页。1px 内的
    // WebView sub-pixel 漂移先经 pageStepPosition 归一化到最近整页，避免连续 backward
    // 把 17955.33 → 17955 误判成 limit。与 Dart 影子 resolvePaginateStepForTesting
    // 同算法。
    //
    // TODO-729：单一量纲（pageStep == 真实列周期 == maxScroll 减项）后，metrics 的
    // max/minScroll 与对齐量同源、永不被低估，安卓式「翻不动即 return "limit" 跨章」
    // 是结构性正确的——不再需要旧的二次 settle 复核（那是双量纲下 maxScroll 低估的
    // 补救，根因消除后即多余）。安卓 reader-paginated.js paginate(814-840) 即直接
    // return "limit"。
    // 相邻翻页落点经 turnPageAnimated（快照动画，reader_page_turn_script.dart）；不支持 /
    // 墨水屏 / 效果为无时退化为与原来逐字等价的瞬时 setPagePosition。
    if (direction === "forward") {
      var targetForward = (Math.floor(pageCoordinate) + 1) * pitch;
      if (targetForward > maxAlignedScroll) targetForward = maxAlignedScroll;
      if (targetForward < minAlignedScroll) targetForward = minAlignedScroll;
      if (targetForward <= stepScroll + 1) return null;
      return { context: context, target: targetForward };
    }
    var targetBack = (Math.ceil(pageCoordinate) - 1) * pitch;
    if (targetBack < minAlignedScroll) targetBack = minAlignedScroll;
    if (targetBack > maxAlignedScroll) targetBack = maxAlignedScroll;
    if (targetBack >= stepScroll - 1) return null;
    return { context: context, target: targetBack };
  },
  getFirstVisibleCharOffset: function() {
    var context = this.getScrollContext();
    var cs = getComputedStyle(document.body);
    var pt = parseFloat(cs.paddingTop) || 0;
    var pl = parseFloat(cs.paddingLeft) || 0;
    var pr = parseFloat(cs.paddingRight) || 0;
    var x = context.vertical ? (document.body.clientWidth - pr - 2) : (pl + 2);
    var y = pt + 2;
    // 三个失败出口——caret 返 null（TODO-773 P0：竖排切字号 / 字体 / 主题后页顶落 ruby /
    // 图片 / 折叠盒；旧实现裸返负一 → beginStyleReanchor 也返负一 → Dart 跳过 commit → CSS
    // 已换但 scrollTop 停残值不滚回 → 文字漂移）、探点落在元素上（BUG-2492，见
    // _charOffsetAtPoint 的 textOnly）、节点基址缺失——都由 _charOffsetAtPoint 返 null 表达，
    // 这里统一回退 firstVisibleCharOffsetByScanPaged 全文累加兜底（body-relative 首边、沿翻页
    // 轴，与分页 caret 探边同量纲；不裸抄连续版 window 量纲的 firstVisibleCharOffsetByScan）。
    // 三出口的行为由 paged_first_visible_scan_axis_behavior_test 用 Node 真跑钉住。
    var caret = this._charOffsetAtPoint(x, y, true);
    // 第四个出口：caret 命中了字，但那个字不在本页。段落跨页后页首常是段落中间的一行（拍板
    // kk19EbWI7h），探点落在这一行的上半 leading 里，WebKit 把它判给上一行——上一页的末行；
    // 照用就是把页首报早一行，恢复 / 重锚退回上一页，统计起点也不在本页。
    return caret && this.charOffsetOnCurrentPage(caret.offset)
      ? caret.offset
      : this.firstVisibleCharOffsetByScanPaged();
  },
  scrollToCharOffset: function(charOffset, hintScroll) {
    // TODO-1229 (BUG-594 第 6 次复诉)：charOffset<=0 == 章首区（fvco 归 0：可能是「用户在前导
    // 插图页」也可能是「用户在首文本页、char0 正在本页顶」——两者语义不同，唯有 hint 能判开）。
    // 本函数只走文本节点（createWalker=SHOW_TEXT），下方 >0 逻辑对 charOffset 0 会算出**首个文本
    // 字符所在页**（前导插图之后）→ 重锚越过插图。旧的 ±1 page-stable hint 只在「前导内容恰占 1
    // 页」时兜住（charPage 与 origPage 差 1）；前导跨 ≥2 页（如扉页图+标题页、多张图）时差 ≥2、
    // ±1 失效 → 越过整段前导跳到首文本（headless 证 2 张前导图 jumped=2）。根治：<=0 时**保住用户
    // 当前页**（有 hint 走 origPage；无 hint 落 minScroll=章首含前导图），绝不按字符页跳——重锚本就
    // 该保位，char0 的文本页不是用户所在页。>0 精确锚 + ±1 hint 逻辑不变。裸落章首会把「在首文本
    // 页」的用户弹回插图页，故必须走 origPage（headless midChapter 守卫）。连续版无 hint，见那里
    // 的 <=0→scrollToChapterStart 归一。
    if (charOffset <= 0) {
      var ctx0 = this.getScrollContext();
      if (ctx0.pageSize > 0 && hintScroll !== undefined) {
        this.setPagePosition(
          ctx0, Math.round(hintScroll / ctx0.pageSize) * ctx0.pageSize);
      } else {
        this.setPagePosition(ctx0, this.contentFirstPageScroll(ctx0));
      }
      return;
    }
    var located = this.textNodeAtCharOffset(charOffset);
    if (!located) return;
    var targetNode = located.node;
    var remaining = located.remaining;
    var text = targetNode.textContent;
    // BUG-3651：落到目标单元的首码点，不是「前一单元结束后的下一码元」——后者可能是句读 /
    // 空白分隔符；页首字紧跟在前一页末行的「。」之后时，量到的是那个「。」的字形，整页
    // 退回前一页（与 charOffsetOnCurrentPage / collapsedRangeAtCharOffset 同一个逆映射）。
    var textOffset = window.fushiStudyUnits.unitStartOffset(text, remaining);
    var range = document.createRange();
    range.setStart(targetNode, Math.min(textOffset, text.length));
    range.collapse(true);
    // BUG-3431（分页侧补齐）：落页对齐的是目标字自己的字形盒，不是塌缩光标——目标字恰是软换行
    // 处的行首时，Chromium 把塌缩光标算到**上一行行尾**；那一行是上一页（竖排单条的上一条、
    // 横排的上一列、竖排对开的上一对开左页）的末行时，光标锚把整页判进前一页，冷启动恢复没有
    // hint（BUG-2205 的 ±1 保原页只在重锚时有）兜，于是每次重开退一页。量不到字形（偏移在节点
    // 末尾等）才退回光标几何。连续 shell 同一处早已如此。
    var rect = this.characterGlyphRect(range) || this.characterAnchorRect(range);
    if (!rect) return;
    var context = this.getScrollContext();
    var scrollOffset = this.getPagePosition(context) + this.turnSpan(context.axis, rect).start;
    // BUG-2325：字符落页走同一个列号函数 alignToPage（减相位 + gap 下侧容差）。旧的裸
    // floor(scrollOffset/pageSize) 既漏了相位 contentStart，也吃不住上面那条每页累积的
    // 网格漂移：精确锚恢复 / 样式重锚 commit 落到「页首字」时同样会退回前一列。
    var charPage = Math.round(this.alignToPage(context, scrollOffset) / context.pageSize);
    var aligned;
    if (hintScroll !== undefined) {
      // Page-stable hint: if the target char is within one page of where we
      // started, keep the original page so a ±1-column repagination doesn't
      // visibly shift the reader; otherwise jump to the char's actual page.
      var origPage = Math.round(hintScroll / context.pageSize);
      if (Math.abs(charPage - origPage) <= 1) {
        aligned = origPage * context.pageSize;
        // BUG-2205：±1 保原页只该兜「页边界舍入抖动」（同一布局下锚字恰在页首、collapsed
        // range 被算到上一列末）。缩字号 / 减边距 / 减行高 / 挤压态藏底栏这类**让每页
        // 装更多字**的重排会把锚字真的推到前一页：仍保原页 = 新页首字越过锚字 = 用户
        // 丢掉锚字到新页首这段正文（缩一步丢一页），且随后的进度刷新把这段当「新读到」
        // 计进统计（分页 progress 按节点粒度、水位只升不降 → 单向棘轮，反复缩放每次多计
        // 一页）。判据不用像素容差（横排末行 collapsed range 的 x 可落在整列任意处），
        // 而是落页后**实测页首字**：原页页首字 > 锚字即锚已丢，改落锚字所在页。
        // 放大字号（charPage > origPage）保原页只会让页首字 ≤ 锚字（多看到已读的几行），
        // 不丢正文、不推进度，维持原行为。
        if (charPage < origPage) {
          this.setPagePosition(context, aligned);
          var firstOnOrig = this.getFirstVisibleCharOffset();
          if (firstOnOrig > charOffset) aligned = charPage * context.pageSize;
        }
      } else {
        aligned = charPage * context.pageSize;
      }
    } else {
      aligned = charPage * context.pageSize;
    }
    this.setPagePosition(context, aligned);
  },
  // 几何变化保留“读到哪里”，直到明确导航或样式变更。不能在每个已落定的
  // inset 事件重新采页首：临时安全区往返会先把锚量化到临时页首，
  // 再把临时页首量化回原排版，形成每轮退一页。字符锚和原逻辑页必须一起保留；
  // 只保其中一个仍会被 scrollToCharOffset 的 ±1 页 hint 再次量化。
  _captureGeometryReanchorAnchor: function() {
    if (this._geometryReanchorAnchor) return this._geometryReanchorAnchor;
    var charOffset = this.getFirstVisibleCharOffset();
    if (charOffset < 0) return null;
    var context = this.getScrollContext();
    var scroll = this.getPagePosition(context);
    // 尾部插图页的扫描锚可能等于全文字数，没有对应文本节点；保留其页面/章尾语义。
    var hasTextAnchor = charOffset <= 0 || this.charOffsetInRange(charOffset);
    this._geometryReanchorAnchor = {
      charOffset: charOffset,
      hasTextAnchor: hasTextAnchor,
      atEnd: !hasTextAnchor && this.isAtEnd(),
      page: context.pageSize > 0 ? Math.round(scroll / context.pageSize) : null,
      scroll: scroll
    };
    return this._geometryReanchorAnchor;
  },
  // 持锚期间「读到哪里」的唯一真值（-1 = 没有可用的文字锚）。几何事件把视口挪到
  // 临时排版上时页首字不是用户读到的位置：安卓切后台时系统栏出现让排版临时缩水，
  // 此刻落库的若是临时页首字，进程在后台被回收后重开就退到前一页。进度组装
  // （fushiProgressDetails）据此上报锚而不是临时页首字。
  heldReadingAnchorCharOffset: function() {
    var anchor = this._geometryReanchorAnchor;
    if (!anchor || !anchor.hasTextAnchor || !(anchor.charOffset >= 0)) return -1;
    return anchor.charOffset;
  },
  _invalidateGeometryReanchor: function() {
    this._geometryReanchorAnchor = null;
    // token 与长期锚分开：取消旧回调只能清自己拥有的 pending，不能清样式重锚的旗。
    if (this._geometryReanchorToken) {
      this._geometryReanchorToken = null;
      this._setReanchorPending(false);
    }
  },
  _settleGeometryReanchor: function() {
    var token = this._geometryReanchorToken;
    if (!token) return;
    var anchor = token.anchor;
    try {
      var context = this.getScrollContext();
      var hint = anchor.page !== null && context.pageSize > 0
        ? anchor.page * context.pageSize : anchor.scroll;
      if (!anchor.hasTextAnchor) {
        this.setPagePosition(context,
          anchor.atEnd ? this.contentLastPageScroll(context) : hint);
      } else {
        // 保留 BUG-2205 防跳字校验，不能靠强留页号把锚字跳过去。
        this._landOnHeldAnchor(anchor.charOffset, hint);
      }
    } finally {
      if (this._geometryReanchorToken === token) {
        this._geometryReanchorToken = null;
        this._setReanchorPending(false);
      }
    }
  },
  // 持锚字落页。hint 的「差一页以内保原页」只兜页边界舍入抖动；侧板让位、拖窗口会让每页字数
  // 差很多，保下来的那一页可能根本不含锚字，这时按锚字自己所在的页落。
  _landOnHeldAnchor: function(charOffset, hint) {
    this.scrollToCharOffset(charOffset, hint);
    if (charOffset > 0 && !this.charOffsetOnCurrentPage(charOffset)) {
      this.scrollToCharOffset(charOffset);
    }
  },
  // 为了换排版而重载的文档（C.initialAnchorHeld，如侧板开合让自动双页变成单页）：恢复锚就是
  // 上一份文档的持锚，接着持有，否则下一次换排版会从临时页首重新采样、每轮退一点。
  _holdRestoredAnchor: function(charOffset) {
    if (C.initialAnchorHeld !== true || charOffset !== C.initialCharOffset) return;
    var context = this.getScrollContext();
    var scroll = this.getPagePosition(context);
    this._geometryReanchorAnchor = {
      charOffset: charOffset, hasTextAnchor: true, atEnd: false,
      page: context.pageSize > 0 ? Math.round(scroll / context.pageSize) : null,
      scroll: scroll
    };
  },
  // 宿主要改正文区尺寸（侧板让位）：在旧排版上先采锚并挡住进度回传，随后 WebView 变宽窄，
  // 再由 updatePageSize 一次落定。尺寸最终没变时用 endViewportResize 放开。
  beginViewportResize: function() {
    if (this._reanchorPending === true) return this.heldReadingAnchorCharOffset();
    var anchor = this._captureGeometryReanchorAnchor();
    if (!anchor) return -1;
    this._geometryReanchorToken = { anchor: anchor, waiting: true };
    this._setReanchorPending(true);
    return anchor.hasTextAnchor ? anchor.charOffset : -1;
  },
  endViewportResize: function() {
    var token = this._geometryReanchorToken;
    if (!token || !token.waiting) return;
    this._geometryReanchorToken = null;
    this._setReanchorPending(false);
  },
  _queueGeometryReanchor: function(anchor) {
    if (!anchor) return;
    var token = { anchor: anchor };
    this._geometryReanchorToken = token;
    this._setReanchorPending(true);
    var self = this;
    this._reanchorFrame(function() {
      if (self._geometryReanchorToken === token) self._settleGeometryReanchor();
    });
  },
  pageMarginsChanged: function() {
    this._snapMultiColumnMargin();
  },
  // 把正文此刻真正排出的栏数与栏距交给几何写入口，由它把右边距并到每栏整数宽（geometry.js
  // 的 pages）。竖排对开只在 WebView 支持 column-wrap 时成立，所以读计算样式。
  _snapMultiColumnMargin: function() {
    var cs = getComputedStyle(document.body);
    var isSpread = this.isVertical() && cs.columnWrap === 'wrap';
    window.__fushiReaderGeometry.pages(
        isSpread ? 2 : (parseInt(cs.columnCount, 10) || 1),
        parseFloat(isSpread ? cs.rowGap : cs.columnGap) || 0);
  },
  setChromeInsets: function(topPx, bottomPx, leftPx, rightPx) {
    // 无几何变化时不采样、不重锚（BUG-2652）。已有回调负责串行重排，期间不读瞬态页首。
    if (this._chromeInsetsUnchanged(topPx, bottomPx, leftPx, rightPx)) return;
    var inFlight = this._reanchorPending === true;
    var anchor = inFlight ? null : this._captureGeometryReanchorAnchor();
    window.__fushiReaderGeometry.chromeInsets(topPx, bottomPx, leftPx, rightPx);
    // Chrome insets participate in the paginated column-width/pageStep CSS.
    // Cached min/max bounds were built against the previous pitch; retaining
    // them can stop pagination before the final columns after the bottom bar
    // changes. Invalidate even when a re-anchor is already in flight.
    this.paginationMetrics = null;
    this._snapMultiColumnMargin();
    // The image max box (--fushi-image-max-width/height) is the body content
    // box, which the chrome insets just shrank/grew. initialize() sized it
    // against the initial insets (before the bottom bar / header occupied
    // layout), and only style/page-size re-anchors re-derived it — so after the
    // first-load inset re-send (or a squeeze-mode bar toggle) a full-page
    // illustration stayed one chrome height taller than the column and Blink
    // sliced the monolithic <img> across three columns: a strip at the bottom
    // of the previous page, the middle on its own page, a strip at the top of
    // the next. Re-derive it here, before the re-anchor samples the new layout.
    this._resetImageMaxVars();
    if (inFlight) return;
    this._queueGeometryReanchor(anchor);
  },
  // TODO-736 B-1 续（分页缺席根因修复，BUG-849）：样式变更两阶段重锚在分页 shell 曾整体
  // 缺席，导致 beginStyleReanchorInvocation 恒走 `:-1` 兜底、CSS 从不换 → 分页模式下改
  // 字号/边距/主题等纯 CSS 设置不实时生效、必须重开书。补齐与连续 shell 同语义的三方法，
  // 用分页原生 hint 原语：reflow 前记 getPagePosition(getScrollContext())（分页 ±1 列保持
  // 原页，与 setChromeInsets 的成熟重锚同源），配分页 2 参 scrollToCharOffset(off, hint)。
  // 连续 shell 的对应版本另用 _readContinuousScroll（内容轴 raw scroll），各自 this 解析。
  beginStyleReanchor: function(styleEl, css) {
    if (!this.didInitialize) { if (styleEl) styleEl.textContent = css; return -1; }
    if (this._reanchorPending === true) {
      if (styleEl) styleEl.textContent = css;
      this._snapMultiColumnMargin();
      this._resetImageMaxVars();
      return -1;
    }
    // 正持着几何锚（侧板开着改字号）就沿用它：临时页首比用户读到的位置靠前，逐次重采会
    // 每改一档退一点。逻辑页属于旧样式，换完由 commit 按新排版重记。
    var held = this._geometryReanchorAnchor;
    if (held && !held.hasTextAnchor) held = null;
    this._geometryReanchorAnchor = null;
    var charOffset = held ? held.charOffset : this.getFirstVisibleCharOffset();
    // reflow 前记页内位置作 hint：分页 ±1 列时 scrollToCharOffset 保持原页
    // （getPagePosition 是分页专属；连续 shell 版改用内容轴 scroll）。
    var hint = this.getPagePosition(this.getScrollContext());
    if (styleEl) styleEl.textContent = css;
    if (this.paginationMetrics !== undefined) this.paginationMetrics = null;
    this._snapMultiColumnMargin();
    this._resetImageMaxVars();
    if (charOffset < 0) return -1;
    this._setReanchorPending(true);
    this._styleReanchorOffset = charOffset;
    this._styleReanchorHint = hint;
    this._styleReanchorHeld = held;
    return charOffset;
  },
  commitStyleReanchor: function() {
    var off = this._styleReanchorOffset;
    if (off === undefined || off < 0) return false;
    var hint = this._styleReanchorHint;
    var held = this._styleReanchorHeld;
    try {
      if (held) {
        this._landOnHeldAnchor(off, hint);
        var context = this.getScrollContext();
        held.scroll = this.getPagePosition(context);
        held.page = context.pageSize > 0 ? Math.round(held.scroll / context.pageSize) : null;
        this._geometryReanchorAnchor = held;
      } else {
        this.scrollToCharOffset(off, hint);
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
  // ── 宿主契约：分页 mode 的输入策略与章级量（R.INTERFACE） ──
  // 触摸横滑 / 鼠标拖动 / 滚轮都翻页；触摸走 touchstart/touchend 的滑动路径，不进 pointer
  // 拖动状态机（R.nonScrollingSemantics）；caret 走到页边就翻页。
  swipeTurnsPage: function() { return true; },
  caretPagesAtEdge: function() { return true; },
  // 卷页跟手：效果是卷页、开了拖动跟手、且不是墨水屏（墨水屏一律无动画）。
  curlFollowDragEnabled: function() {
    return C.pageTurnAnimation === 'curl' && C.pageTurnFollowDrag === true &&
      !this.isEinkMode();
  },
  // 章级学习单位总数：分页度量里那份（度量没建好时 0，宿主在 document 上现数）。
  chapterCharTotal: function() {
    var m = this.paginationMetrics;
    return (m && m.totalChars) ? m.totalChars : 0;
  },
  // 把节点揭示到视口：body overflow:hidden 下原生 scrollIntoView 不滚动，按页对齐。用
  // selectNode 取节点自身盒（img / svg / 文本都成立；selectNodeContents 对空 img 取不到 rect）。
  revealNode: function(node) {
    try {
      var range = document.createRange();
      range.selectNode(node);
      this.scrollToRange(range);
    } catch (e) {
      this.revealElement(node);
    }
    return true;
  },
  // 迟到图片锚的三种落法（core 的 reapplyImageLateAnchor 按锚类型分派到这里）。
  _alignLateAnchorTarget: function(target) {
    this._alignRangeToPage(target);
  },
  _alignLateAnchorCharOffset: function(charOffset) {
    this.scrollToCharOffset(charOffset);
    this._holdRestoredAnchor(charOffset);
  },
  _alignLateAnchorProgress: function(progress) {
    var rctx = this.getScrollContext();
    if (!rctx || rctx.pageSize <= 0) return false;
    this.scrollToProgressPaged(rctx, progress);
    return true;
  },
  initialize: function() {
    if (window.fushiReader.didInitialize) return;
    window.fushiReader.didInitialize = true;
    this.perfMark('initStart');
    window.__fushiReaderGeometry.chromeInsets(
        C.chromeTopInset, C.chromeBottomInset, C.chromeLeftInset, C.chromeRightInset);
    R.initViewport();

    // TODO-736 B-1：存图片宽比值供 _resetImageMaxVars 读（_sharedJs 不插值，见那里注释）。
    this._imageWidthRatio = K.imageWidthRatio;
    var dartW = C.dartPageWidth;
    var dartH = C.dartPageHeight;
    var pageWidth = dartW || window.innerWidth;
    // TODO-734：viewportHeight = 纯视口高 V（不加 bottomOverlap）。pageHeight = V + O
    // 仍供图片虚高/scrollHeight 用。竖排列高几何（CSS column-width + JS contentBox）
    // 成对只用 V，杜绝列底边漏出 (O−F) 进底栏。
    var viewportHeight = dartH || window.innerHeight;
    var pageHeight = viewportHeight + K.bottomOverlapPx;
    window.__fushiApplyReaderMargins(pageWidth, viewportHeight);
    this._snapMultiColumnMargin();
    console.log('[FushiInit] dartW=' + dartW + ' dartH=' + dartH
      + ' innerW=' + window.innerWidth + ' innerH=' + window.innerHeight
      + ' usedW=' + pageWidth + ' usedH=' + pageHeight + ' viewportH=' + viewportHeight);
    window.__fushiReaderGeometry.pageBox(pageWidth, viewportHeight, pageHeight);
    this._resetImageMaxVars();
    window.fushiReader.pageHeight = pageHeight;
    window.fushiReader.viewportHeight = viewportHeight;
    window.fushiReader.pageWidth = pageWidth;
    var imagePromises = R.initImages(C);

    window.__fushiReaderGeometry.trailingSpacer(K.trailingSpacerHeightCss, K.trailingSpacerWidthCss);
    this.perfMark('initSyncDone');
    Promise.all(imagePromises).then(function() {
      window.fushiReader.perfMark('imagesReady');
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
      return R.restoreInitialPosition(C, false);
    }).catch(function(restoreError) {
      window.fushiReader.notifyRestoreFailed(restoreError);
    });
  },
  // 宽、高与四边 inset（可省）在同一次调用里写完，只重排一次：宽窄变了，底栏形态（读数并不
  // 并进播放条）和它的预留往往跟着变，分两次下发就是两次重排。
  updatePageSize: function(cssWidth, cssHeight, topPx, bottomPx, leftPx, rightPx) {
    // TODO-734：newViewportHeight = 纯 V（Math.round(cssHeight)），newHeight = V + O。
    var newViewportHeight = Math.round(cssHeight);
    var newHeight = newViewportHeight + K.bottomOverlapPx;
    var newWidth = Math.round(cssWidth);
    if (newHeight === this.pageHeight && newWidth === this.pageWidth &&
        (topPx === undefined || this._chromeInsetsUnchanged(topPx, bottomPx, leftPx, rightPx))) {
      this.endViewportResize();
      return;
    }
    // 与 inset 变化共用精确语义锚，不能退回节点粒度 progress（高度往返会再量化）。
    // beginViewportResize 置的旗等的就是这一次，不算别的重锚在飞。
    var token = this._geometryReanchorToken;
    var inFlight = this._reanchorPending === true && !(token && token.waiting);
    var anchor = inFlight ? null : this._captureGeometryReanchorAnchor();
    if (topPx !== undefined) {
      window.__fushiReaderGeometry.chromeInsets(topPx, bottomPx, leftPx, rightPx);
    }
    window.__fushiReaderGeometry.pageBox(newWidth, newViewportHeight, newHeight);
    window.__fushiApplyReaderMargins(newWidth, newViewportHeight);
    this._snapMultiColumnMargin();
    this._resetImageMaxVars();
    this.pageHeight = newHeight;
    this.viewportHeight = newViewportHeight;
    this.pageWidth = newWidth;
    this.paginationMetrics = null;
    if (inFlight) return;
    this._queueGeometryReanchor(anchor);
  }
});
R.bootInitializeOnLoad(C);

};
