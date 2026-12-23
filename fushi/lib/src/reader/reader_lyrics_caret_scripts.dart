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
  // [ReaderCaretScripts]（window.fushiCaret）各自内联一份——两者注入**不同文档**（本文件=有声书
  // 歌词模式 LyricsModeHtml，reader_caret=分页 reader 页 / 词典弹窗），运行时无共享对象，且两侧
  // source() 都是不可插值的 r"""...""" 原始串，无法经 Dart 常量收敛。下列辅助与 reader_caret 对应
  // 方法**逐字节相同**，改任一侧必须同步另一侧：_segmentsOf / _isDevaConsonant /
  // _isCombiningMark / _devaLinkBefore / _fallbackClusterStart / _clusterStart / _charLen /
  // _prevIndex / _charRect / _applyRingStyle / _rectJson / _hideRing。故意分叉（各自特化，勿强行同步）：_isStop（本文件仅剥空白，无弹窗
  // 标点/scope 门控）、_ensureRing（ring id fushi-lyrics-caret-ring vs fushi-caret-ring）、
  // _drawRing（本文件不做视口 clamp）、_walker（本文件按 cue 子树取 root 参数）。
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
      this._graphemeSegmenter =
        (typeof Intl !== 'undefined' && typeof Intl.Segmenter === 'function')
          ? new Intl.Segmenter(undefined, { granularity: 'grapheme' })
          : null;
    }
    if (!this._graphemeSegmenter) return null;
    if (this._segText !== text) {
      this._segText = text;
      this._segs = this._graphemeSegmenter.segment(text);
    }
    return this._segs;
  },
  _isDevaConsonant: function(cp) {
    return (cp >= 0x0915 && cp <= 0x0939) || (cp >= 0x0958 && cp <= 0x095F);
  },
  _isCombiningMark: function(text, i, step) {
    return /^\p{M}$/u.test(text.slice(i, i + step));
  },
  // UAX #29 GB9c Devanagari conjunct linker immediately before [pos]: returns
  // 1 for halant (U+094D), 2 for halant + ZWJ (U+200D, e.g. र्‍य), or 0.
  // ZWNJ (U+200C) is deliberately excluded so explicit-halant sequences
  // (e.g. क्‌ष) break before the following consonant, matching Intl.Segmenter.
  _devaLinkBefore: function(text, pos) {
    if (pos <= 0) return 0;
    var prev = text.charCodeAt(pos - 1);
    if (prev === 0x094D) return 1;
    if (prev === 0x200D && pos >= 2 && text.charCodeAt(pos - 2) === 0x094D) {
      return 2;
    }
    return 0;
  },
  _fallbackClusterStart: function(text, i) {
    if (i <= 0) return 0;
    if (i >= text.length) return text.length;
    var j = i;
    if (j > 0) {
      var low = text.charCodeAt(j);
      if (low >= 0xDC00 && low <= 0xDFFF) j -= 1;
    }
    while (j > 0) {
      var cp = text.codePointAt(j);
      var step = (cp !== undefined && cp > 0xFFFF) ? 2 : 1;
      if (cp === 0x0A && text.charCodeAt(j - 1) === 0x0D) { j -= 1; continue; }
      if (cp === 0x200C || cp === 0x200D || this._isCombiningMark(text, j, step)) {
        j -= 1;
        if (j > 0) {
          var pc = text.charCodeAt(j);
          if (pc >= 0xDC00 && pc <= 0xDFFF) j -= 1;
        }
        continue;
      }
      if (this._isDevaConsonant(cp)) {
        var link = this._devaLinkBefore(text, j);
        if (link > 0) { j -= link; continue; }
      }
      break;
    }
    return j;
  },
  _clusterStart: function(text, i) {
    if (i <= 0) return 0;
    if (i >= text.length) return text.length;
    var segs = this._segmentsOf(text);
    if (segs) {
      var hit = segs.containing(i);
      if (hit) return hit.index;
    }
    return this._fallbackClusterStart(text, i);
  },
  _charLen: function(text, i) {
    if (i < 0 || i >= text.length) return 0;
    var segs = this._segmentsOf(text);
    if (segs) {
      var hit = segs.containing(i);
      if (hit) return hit.index + hit.segment.length - i;
    }
    var cp0 = text.codePointAt(i);
    var end = i + ((cp0 !== undefined && cp0 > 0xFFFF) ? 2 : 1);
    if (cp0 === 0x0D && end < text.length && text.charCodeAt(end) === 0x0A) {
      return 2;
    }
    while (end < text.length) {
      var cp = text.codePointAt(end);
      var step = (cp !== undefined && cp > 0xFFFF) ? 2 : 1;
      if (cp === 0x200C || cp === 0x200D || this._isCombiningMark(text, end, step)) {
        end += step;
        continue;
      }
      if (this._isDevaConsonant(cp) && this._devaLinkBefore(text, end) > 0) {
        end += step;
        continue;
      }
      break;
    }
    return end - i;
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
