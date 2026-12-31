import 'package:fushi/src/reader/reader_caret_scripts.dart';

/// JavaScript "line caret" for the audiobook **lyrics mode** (`LyricsModeHtml`).
///
/// Lyrics mode is a separate, continuously-scrolled document whose lines are the
/// discrete `.cue` divs. Unlike the paginated reader's [ReaderCaretScripts]
/// (which walks every glyph in the whole DOM and forces a layout per character —
/// far too heavy for a whole-book lyrics document), this caret keeps its stops
/// inside the **current cue** only: Up/Down hop between cue rows by
/// `data-cue-index` (reusing the document's own `__lyricsScrollToCue` to centre
/// the row), Left/Right step character-by-character within the focused cue. Word
/// lookup reuses `window.fushiSelection.selectFromPosition`, so a caret lookup
/// hits the exact same dictionary pipeline as a tap, with `__lyricsCueContext`
/// set so the favourite/sentence metadata matches the click path.
///
/// Status payloads ({status, rect} / {ok, rect}) are parsed by the generic
/// [ReaderCaretScripts.moveStatus] / [ReaderCaretScripts.rectOf] on the Dart side.
class ReaderLyricsCaretScripts {
  ReaderLyricsCaretScripts._();

  /// Activate the caret on the current playing cue. Returns `{ok, rect}`.
  static String enterInvocation() =>
      'JSON.stringify(window.fushiLyricsCaret.enter())';

  /// Deactivate the caret and hide the ring.
  static String exitInvocation() => 'window.fushiLyricsCaret.exit()';

  /// Hide the ring but keep the caret active (mouse switch); [resumeInvocation]
  /// re-shows it for keyboard/gamepad.
  static String suspendInvocation() => 'window.fushiLyricsCaret.suspend()';
  static String resumeInvocation() =>
      'JSON.stringify(window.fushiLyricsCaret.resume())';

  /// Move the caret. `up`/`down` hop cue rows; `left`/`right` (and logical
  /// `forward`/`backward`) step characters within the focused cue. Returns
  /// `{status, rect}` with status ∈ moved | blocked.
  static String moveInvocation(String dir) =>
      "JSON.stringify(window.fushiLyricsCaret.move('$dir'))";

  /// Whole-page accelerator (LB/RB): jump several cue rows. Same `{status, rect}`
  /// shape as [moveInvocation] (moved/blocked).
  static String scrollPageInvocation(bool forward) =>
      'JSON.stringify(window.fushiLyricsCaret.scrollPage($forward))';

  /// Re-measure the ring after a relayout; re-anchors to the current cue if the
  /// node detached.
  static String refreshInvocation() =>
      'JSON.stringify(window.fushiLyricsCaret.refresh())';

  /// Look up the word at the caret (reuses the tap dictionary pipeline). A
  /// controller lookup passes its [token] (> 0), stamped on the payload as
  /// `controllerLookup` ([ReaderCaretScripts.lookupInvocation]).
  static String lookupInvocation({int token = 0}) => token > 0
      ? 'window.fushiLyricsCaret.lookup($token)'
      : 'window.fushiLyricsCaret.lookup()';

  /// A/Enter at the caret — lyrics rows are plain text, so this looks up the word.
  static String activateInvocation() => 'window.fushiLyricsCaret.activate()';

  /// Gamepad hold-A at the caret — also a lookup in lyrics mode.
  static String longPressInvocation() => 'window.fushiLyricsCaret.longPress()';

  /// Configure the ring colour and viewport insets.
  static String initInvocation({
    required String color,
    required double insetTop,
    required double insetBottom,
  }) =>
      "window.fushiLyricsCaret.init({color:'$color',insetTop:$insetTop,"
      'insetBottom:$insetBottom})';

  // 互指注释（参照本仓 _jsStringLiteral 双实现先例）：本对象的字符模型 / 焦点环 JS 辅助与
  // [ReaderCaretScripts]（`fushi/assets/reader_engine/caret.js`，window.fushiCaret）各自
  // 维护一份——两者注入**不同文档**（本文件=有声书歌词模式 LyricsModeHtml，内联原始串；
  // reader_caret=分页 reader 页 / 词典弹窗，经 ReaderEngineAssets.script('caret') 载入独立
  // JS 资产），运行时无共享对象。下列辅助与 caret.js 对应方法**逐字节相同**（由
  // `reader_caret_viewport_behavior_test.dart` 守卫），改任一侧必须同步另一侧：_segmentsOf /
  // _initSegmenter / _cpStep / _isTrailSurrogate / _prevCpIndex / _isDevaConsonant /
  // _isCombiningMark / _isClusterExtender / _isDevaConjunctExtend / _devaLinkBefore /
  // _canMergeDevaAt / _fallbackStepBack / _fallbackClusterStart / _fallbackClusterEnd /
  // _segClusterStart / _segClusterEnd / _clusterStart / _charLen / _prevIndex / _charRect /
  // _applyRingStyle / _rectJson / _hideRing。故意分叉（各自特化，勿强行同步）：_isStop
  // （本文件仅剥空白，无弹窗标点/scope 门控）、_ensureRing（ring id fushi-lyrics-caret-ring
  // vs fushi-caret-ring）、_drawRing（本文件不做视口 clamp）、_walker（本文件按 cue 子树取
  // root 参数）。
  static String source() =>
      r"""
window.fushiLyricsCaret = {
  active: false,
  cueIndex: -1,
  node: null,
  offset: 0,
  ringColor: 'rgba(255,138,0,0.98)',
  insetTop: 0,
  insetBottom: 0,
  _ring: null,
  _graphemeSegmenter: undefined,
  _segHasGb9c: false,
  _segText: null,
  _segs: null,

  init: function(opts) {
    opts = opts || {};
    if (opts.color) this.ringColor = opts.color;
    if (opts.insetTop != null) this.insetTop = opts.insetTop;
    if (opts.insetBottom != null) this.insetBottom = opts.insetBottom;
    this._applyRingStyle();
    if (this.active) {
      var r = this._anchorRect();
      if (r) this._drawRing(r);
    }
    return true;
  },

  _cues: function() { return document.querySelectorAll('.cue'); },
  _walker: function(root) {
    if (window.fushiSelection && typeof window.fushiSelection.createWalker === 'function') {
      return window.fushiSelection.createWalker(root);
    }
    return document.createTreeWalker(root, NodeFilter.SHOW_TEXT, null);
  },
  _segmentsOf: function(text) {
    if (this._graphemeSegmenter === undefined) {
      this._initSegmenter();
    }
    if (!this._graphemeSegmenter) return null;
    if (this._segText !== text) {
      this._segText = text;
      this._segs = this._graphemeSegmenter.segment(text);
    }
    return this._segs;
  },
  _initSegmenter: function() {
    if (typeof Intl === 'undefined' || typeof Intl.Segmenter !== 'function') {
      this._graphemeSegmenter = null;
      this._segHasGb9c = false;
      return;
    }
    this._graphemeSegmenter = new Intl.Segmenter(undefined, { granularity: 'grapheme' });
    var probe = this._graphemeSegmenter.segment('\u0915\u094D\u0937').containing(0);
    this._segHasGb9c = !!(probe && probe.segment.length === 3);
  },
  _cpStep: function(cp) {
    return (cp !== undefined && cp > 0xFFFF) ? 2 : 1;
  },
  _isTrailSurrogate: function(text, j) {
    if (j <= 0 || j >= text.length) return false;
    var lo = text.codePointAt(j);
    return lo >= 0xDC00 && lo <= 0xDFFF && text.codePointAt(j - 1) > 0xFFFF;
  },
  _prevCpIndex: function(text, j) {
    var prev = j - 1;
    return this._isTrailSurrogate(text, prev) ? prev - 1 : prev;
  },
  _isDevaConsonant: function(cp) {
    return (cp >= 0x0915 && cp <= 0x0939) || (cp >= 0x0958 && cp <= 0x095F);
  },
  _isCombiningMark: function(text, i, step) {
    return /^\p{M}$/u.test(text.slice(i, i + step));
  },
  _isClusterExtender: function(text, i, cp, step) {
    return cp === 0x200C || cp === 0x200D || this._isCombiningMark(text, i, step);
  },
  _isDevaConjunctExtend: function(text, i, cp, step) {
    return cp === 0x200D || /^[\p{Mn}\p{Me}]$/u.test(text.slice(i, i + step));
  },
  // UAX #29 GB9c Devanagari conjunct linker immediately before [pos]: scans
  // backward across InCB=Extend/Linker (ZWJ U+200D and Mn/Me marks, including
  // halant U+094D and nukta/Vedic marks) and returns the UTF-16 distance back
  // to the earliest halant if one is present, or 0. ZWNJ (U+200C) and spacing
  // matras (Mc) are excluded so explicit-halant sequences (e.g. क्‌ष) break.
  _devaLinkBefore: function(text, pos) {
    var cur = pos;
    var linkStart = -1;
    while (cur > 0) {
      var prev = this._prevCpIndex(text, cur);
      var cp = text.codePointAt(prev);
      var step = cur - prev;
      if (!this._isDevaConjunctExtend(text, prev, cp, step)) break;
      if (cp === 0x094D) linkStart = prev;
      cur = prev;
    }
    return linkStart >= 0 ? pos - linkStart : 0;
  },
  _canMergeDevaAt: function(text, pos) {
    return pos > 0 && pos < text.length &&
      this._isDevaConsonant(text.codePointAt(pos)) &&
      this._devaLinkBefore(text, pos) > 0;
  },
  _fallbackStepBack: function(text, j) {
    var cp = text.codePointAt(j);
    var step = this._cpStep(cp);
    if (cp === 0x0A && text.codePointAt(j - 1) === 0x0D) return j - 1;
    if (this._isClusterExtender(text, j, cp, step)) {
      return this._prevCpIndex(text, j);
    }
    if (this._isDevaConsonant(cp)) {
      var link = this._devaLinkBefore(text, j);
      if (link > 0) return j - link;
    }
    return -1;
  },
  _fallbackClusterStart: function(text, i) {
    if (i <= 0) return 0;
    if (i >= text.length) return text.length;
    var j = this._isTrailSurrogate(text, i) ? i - 1 : i;
    while (j > 0) {
      var next = this._fallbackStepBack(text, j);
      if (next < 0) break;
      j = next;
    }
    return j;
  },
  _fallbackClusterEnd: function(text, i) {
    var cp0 = text.codePointAt(i);
    var end = i + this._cpStep(cp0);
    if (cp0 === 0x0D && end < text.length && text.codePointAt(end) === 0x0A) {
      return i + 2;
    }
    while (end < text.length) {
      var cp = text.codePointAt(end);
      var step = this._cpStep(cp);
      var extendsCluster = this._isClusterExtender(text, end, cp, step) ||
        (this._isDevaConsonant(cp) && this._devaLinkBefore(text, end) > 0);
      if (!extendsCluster) break;
      end += step;
    }
    return end;
  },
  _segClusterStart: function(text, segs, i) {
    var hit = segs.containing(i);
    if (!hit) return -1;
    var start = hit.index;
    while (!this._segHasGb9c && this._canMergeDevaAt(text, start)) {
      var prev = segs.containing(start - 1);
      if (!prev) break;
      start = prev.index;
    }
    return start;
  },
  _segClusterEnd: function(text, segs, i) {
    var hit = segs.containing(i);
    if (!hit) return -1;
    var end = hit.index + hit.segment.length;
    while (!this._segHasGb9c && this._canMergeDevaAt(text, end)) {
      var next = segs.containing(end);
      if (!next) break;
      end = next.index + next.segment.length;
    }
    return end;
  },
  _clusterStart: function(text, i) {
    if (i <= 0) return 0;
    if (i >= text.length) return text.length;
    var segs = this._segmentsOf(text);
    if (segs) {
      var start = this._segClusterStart(text, segs, i);
      if (start >= 0) return start;
    }
    return this._fallbackClusterStart(text, i);
  },
  _charLen: function(text, i) {
    if (i < 0 || i >= text.length) return 0;
    var segs = this._segmentsOf(text);
    if (segs) {
      var end = this._segClusterEnd(text, segs, i);
      if (end >= 0) return end - i;
    }
    return this._fallbackClusterEnd(text, i) - i;
  },
  _prevIndex: function(text, i) {
    if (i <= 0) return -1;
    var probe = Math.min(i, text.length) - 1;
    return this._clusterStart(text, probe);
  },
  _isStop: function(node, offset) {
    var text = node.textContent;
    if (offset < 0 || offset >= text.length) return false;
    if (/^[\s　]$/.test(text[offset])) return false;
    return true;
  },
  _charRect: function(node, offset) {
    var len = this._charLen(node.textContent, offset);
    var range = document.createRange();
    range.setStart(node, offset);
    range.setEnd(node, offset + len);
    var rects = range.getClientRects();
    if (rects && rects.length) {
      for (var i = 0; i < rects.length; i++) {
        if (rects[i].width > 0 && rects[i].height > 0) return rects[i];
      }
    }
    return range.getBoundingClientRect();
  },
  _firstStopInCue: function(cueEl) {
    if (!cueEl) return null;
    var walker = this._walker(cueEl);
    var node;
    while (node = walker.nextNode()) {
      var text = node.textContent;
      for (var i = 0; i < text.length;) {
        if (this._isStop(node, i)) return { node: node, offset: i };
        i += this._charLen(text, i);
      }
    }
    return null;
  },
  _stepInCue: function(forward) {
    var cueEl = this._cues()[this.cueIndex];
    if (!cueEl || !this.node) return null;
    var walker = this._walker(cueEl);
    walker.currentNode = this.node;
    var node = this.node, text = node.textContent, i;
    if (forward) {
      i = this.offset + this._charLen(text, this.offset);
      while (true) {
        while (i < text.length) {
          if (this._isStop(node, i)) return { node: node, offset: i };
          i += this._charLen(text, i);
        }
        var n = walker.nextNode();
        if (!n) return null;
        node = n; text = node.textContent; i = 0;
      }
    } else {
      i = this._prevIndex(text, this.offset);
      while (true) {
        while (i >= 0) {
          if (this._isStop(node, i)) return { node: node, offset: i };
          i = this._prevIndex(text, i);
        }
        var p = walker.previousNode();
        if (!p) return null;
        node = p; text = node.textContent; i = this._prevIndex(text, text.length);
      }
    }
  },

  _applyRingStyle: function() {
    if (!this._ring) return;
    var color = this.ringColor || 'rgba(255,138,0,0.98)';
    this._ring.style.border = '2px solid ' + color;
    this._ring.style.boxShadow = '0 0 0 2px rgba(0,0,0,0.28), 0 0 6px ' + color;
  },
  _ensureRing: function() {
    if (this._ring && this._ring.isConnected) return this._ring;
    var r = document.getElementById('fushi-lyrics-caret-ring');
    if (!r) {
      r = document.createElement('div');
      r.id = 'fushi-lyrics-caret-ring';
      r.style.cssText = 'position:absolute;pointer-events:none;z-index:2147483646;' +
        'box-sizing:border-box;border-radius:3px;display:none;';
      r.setAttribute('aria-hidden', 'true');
    }
    this._ring = r;
    this._applyRingStyle();
    return r;
  },
  _drawRing: function(rect) {
    // Share the scrolling container's spring and the cue's scaling transform.
    var cue = this.node && this.node.parentElement.closest('.cue');
    if (!cue || !cue.offsetWidth || !cue.offsetHeight) { this._hideRing(); return; }
    var bounds = cue.getBoundingClientRect();
    var sx = bounds.width / cue.offsetWidth, sy = bounds.height / cue.offsetHeight;
    if (!sx || !sy) { this._hideRing(); return; }
    var r = this._ensureRing();
    if (r.parentNode !== cue) cue.appendChild(r);
    r.style.display = 'block';
    r.style.left = ((rect.left - bounds.left) / sx - cue.clientLeft - 1) + 'px';
    r.style.top = ((rect.top - bounds.top) / sy - cue.clientTop - 1) + 'px';
    r.style.width = (rect.width / sx + 2) + 'px';
    r.style.height = (rect.height / sy + 2) + 'px';
  },
  _hideRing: function() {
    if (this._ring) this._ring.style.display = 'none';
  },
  _rectJson: function(rect) {
    return { x: rect.left, y: rect.top, width: rect.width, height: rect.height };
  },
  _anchorRect: function() {
    if (this.node && document.contains(this.node)) return this._charRect(this.node, this.offset);
    return null;
  },
  _place: function(stop) {
    this.node = stop.node; this.offset = stop.offset;
    var rect = stop.rect || this._charRect(stop.node, stop.offset);
    this._drawRing(rect);
    return rect;
  },

  isActive: function() { return !!this.active; },

  enter: function() {
    this._ensureRing();
    var cues = this._cues();
    if (!cues.length) { this.active = false; return { ok: false }; }
    var idx = -1;
    if (typeof window.__lyricsGetCurrentIndex === 'function') {
      idx = window.__lyricsGetCurrentIndex();
    }
    if (idx < 0 || idx >= cues.length) idx = 0;
    var pos = this._firstStopInCue(cues[idx]);
    while (!pos && idx < cues.length - 1) { idx++; pos = this._firstStopInCue(cues[idx]); }
    if (!pos) { this.active = false; return { ok: false }; }
    this.active = true;
    this.cueIndex = idx;
    var rect = this._place(pos);
    return { ok: true, rect: this._rectJson(rect) };
  },

  exit: function() { this.active = false; this._segText = null; this._segs = null; this._hideRing(); return true; },
  suspend: function() { this._hideRing(); return true; },
  resume: function() {
    if (!this.active) return { ok: false };
    var r = this._anchorRect();
    if (r) { this._drawRing(r); return { ok: true, rect: this._rectJson(r) }; }
    return this.refresh();
  },

  _lineMove: function(forward) {
    var cues = this._cues();
    var next = forward ? this.cueIndex + 1 : this.cueIndex - 1;
    var pos = null;
    while (next >= 0 && next < cues.length) {
      pos = this._firstStopInCue(cues[next]);
      if (pos) break;
      next = forward ? next + 1 : next - 1;
    }
    if (!pos) return { status: 'blocked' };
    this.cueIndex = next;
    if (typeof window.__lyricsScrollToCue === 'function') window.__lyricsScrollToCue(next);
    var rect = this._place(pos);
    return { status: 'moved', rect: this._rectJson(rect) };
  },

  move: function(dir) {
    if (!this.active || !this.node) return { status: 'blocked' };
    if (!document.contains(this.node)) {
      var re = this.refresh();
      if (!re.ok) return { status: 'blocked' };
    }
    // 竖排歌词（vertical-rl）：句子是右起左排的列、字自上而下——方向键随之转 90°：
    // ←/→ 换句（左 = 下一句），↑/↓ 在句内逐字。
    if (window.__lyricsVertical === true) {
      dir = dir === 'left' ? 'down' : dir === 'right' ? 'up'
          : dir === 'down' ? 'right' : dir === 'up' ? 'left' : dir;
    }
    if (dir === 'up') return this._lineMove(false);
    if (dir === 'down') return this._lineMove(true);
    var forward = (dir === 'right' || dir === 'forward');
    var target = this._stepInCue(forward);
    if (!target) return { status: 'blocked' };
    var rect = this._place(target);
    return { status: 'moved', rect: this._rectJson(rect) };
  },

  scrollPage: function(forward) {
    if (!this.active) return { status: 'blocked' };
    var cues = this._cues();
    var STEP = 5;
    var target = forward ? Math.min(cues.length - 1, this.cueIndex + STEP)
                         : Math.max(0, this.cueIndex - STEP);
    var pos = this._firstStopInCue(cues[target]);
    while (!pos && target > 0 && target < cues.length - 1) {
      target = forward ? target + 1 : target - 1;
      pos = this._firstStopInCue(cues[target]);
    }
    if (!pos) return { status: 'blocked' };
    this.cueIndex = target;
    if (typeof window.__lyricsScrollToCue === 'function') window.__lyricsScrollToCue(target);
    var rect = this._place(pos);
    return { status: 'moved', rect: this._rectJson(rect) };
  },

  refresh: function() {
    if (!this.active) return { ok: false };
    if (this.node && document.contains(this.node) && this._isStop(this.node, this.offset)) {
      var rect = this._charRect(this.node, this.offset);
      this._drawRing(rect);
      return { ok: true, rect: this._rectJson(rect) };
    }
    var cues = this._cues();
    var pos = (this.cueIndex >= 0 && this.cueIndex < cues.length)
      ? this._firstStopInCue(cues[this.cueIndex]) : null;
    if (!pos) { this._hideRing(); return { ok: false }; }
    var r = this._place(pos);
    return { ok: true, rect: this._rectJson(r) };
  },

  _setCueContext: function() {
    var cueEl = this._cues()[this.cueIndex];
    if (cueEl) {
      window.__lyricsCueContext = {
        textFragmentId: cueEl.getAttribute('data-text-fragment-id'),
        cueIndex: parseInt(cueEl.getAttribute('data-cue-index'), 10)
      };
    } else {
      window.__lyricsCueContext = null;
    }
  },
  lookup: function(token) {
    if (!this.active || !this.node) return false;
    var s = window.fushiSelection;
    if (!s || typeof s.selectFromPosition !== 'function') return false;
    this._setCueContext();
    if (typeof s.clearSelection === 'function') s.clearSelection();
    var text = (""" +
      ReaderCaretScripts.controllerLookupSelectJs +
      r""")(s, this.node, this.offset, token || 0);
    return !!text;
  },
  activate: function() { return this.lookup() ? 'lookup' : 'none'; },
  longPress: function() { return this.lookup() ? 'lookup' : 'none'; }
};
""";
}
