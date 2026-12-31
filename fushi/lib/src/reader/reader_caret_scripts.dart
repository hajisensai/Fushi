import 'dart:convert';
import 'dart:ui';

import 'package:fushi/src/reader/reader_engine_bundle.dart';

/// Where the caret starts when a dictionary popup opens under it. The opener
/// says which: the caret itself does not know what device drives it.
enum PopupCaretLanding {
  /// The first text of the result (keyboard, gamepad).
  text('text'),

  /// The entry's card button: ＋, or the ✓ it turns into once the card exists.
  /// Falls back to [text] when the popup shows no card button. Used by the
  /// phone touchpad, where every step costs a drag.
  mineButton('mine');

  const PopupCaretLanding(this.jsName);

  /// The `landing` argument of `window.fushiCaret.enter` / `refresh`.
  final String jsName;
}

/// JavaScript "char caret" for the reader: a single focused character inside the
/// EPUB DOM that the keyboard/gamepad can step character-by-character, with a
/// fixed-position focus ring drawn over it. The caret lives in JS because the
/// text lives in the WebView DOM (Flutter focus can only reach the WebView
/// widget, not a glyph inside it).
///
/// Writing-mode (horizontal vs. vertical-rl) and continuous-vs-paged scrolling
/// are resolved here, against the live computed style / `window.fushiReader`
/// state — the single source of truth. Word lookup reuses
/// `window.fushiSelection.selectFromPosition`, so a caret lookup hits the exact
/// same dictionary pipeline as a tap.
///
/// This Dart class only builds the script and the `evaluateJavascript`
/// invocation strings, and parses the small JSON status payloads returned by
/// [moveInvocation] / [reanchorInvocation] / [enterInvocation].
///
/// Where the caret starts in a dictionary popup is the opener's choice, see
/// [PopupCaretLanding].
class ReaderCaretScripts {
  ReaderCaretScripts._();

  /// Activate the caret (restore remembered position if still visible, else the
  /// first visible character). Returns `{ok, rect}`.
  ///
  /// A dictionary popup's opener may pass another [landing]; it wins over the
  /// remembered position.
  static String enterInvocation({PopupCaretLanding? landing}) =>
      'JSON.stringify(window.fushiCaret.enter(${_landingArgument(landing)}))';

  static String _landingArgument(PopupCaretLanding? landing) =>
      landing == null ? '' : "'${landing.jsName}'";

  /// Deactivate the caret and hide the ring (keeps the remembered position).
  static String exitInvocation() => 'window.fushiCaret.exit()';

  /// Hide the ring but keep the caret active/owned (used when the user switches
  /// to the mouse); [resumeInvocation] re-shows it for keyboard/gamepad.
  static String suspendInvocation() => 'window.fushiCaret.suspend()';
  static String resumeInvocation() =>
      'JSON.stringify(window.fushiCaret.resume())';

  /// Move the caret. [dir] is a physical direction (`up`/`down`/`left`/`right`)
  /// or a logical one (`forward`/`backward`/`lineNext`/`linePrev`). Returns
  /// `{status, rect}` where status ∈ moved | pageForward | pageBackward |
  /// blocked.
  static String moveInvocation(String dir) =>
      "JSON.stringify(window.fushiCaret.move('$dir'))";

  /// Whole-page scroll accelerator (LB/RB) on the active caret surface.
  /// [forward] true scrolls toward reading order. Returns the same
  /// `{status, rect}` shape as [moveInvocation] (popup → moved/blocked,
  /// paged reader → pageForward/pageBackward) so callers reuse [moveStatus].
  static String scrollPageInvocation(bool forward) =>
      'JSON.stringify(window.fushiCaret.scrollPage($forward))';

  /// Jump the popup caret to the next/previous dictionary section header
  /// (`summary.dict-label`), Yomitan-style "go to dictionary". [forward] true
  /// jumps to the next dictionary below the cursor, false to the previous one
  /// above. Returns the same `{status, rect}` shape as [moveInvocation]
  /// (`moved`/`blocked`) so callers reuse [moveStatus] / [rectOf]. Popup-only:
  /// the reader has no dictionary sections, so this no-ops there (`blocked`).
  static String jumpDictInvocation(bool forward) =>
      'JSON.stringify(window.fushiCaret.jumpDict($forward))';

  /// Toggle popup caret scrolling between the default browser movement and
  /// explicit instant movement for e-ink screens.
  ///
  /// BUG-2284: guarded. This is spliced into the middle of the big per-lookup
  /// injection in [DictionaryPopupWebViewState._pushResults], which can run in
  /// the window between `onLoadStop` setting `_ready` and the caret source
  /// actually landing. A bare call on an undefined `window.fushiCaret` throws
  /// and aborts EVERY statement after it in that same script — including
  /// `__fushiRenderToken` and `renderPopup()`, i.e. a blank popup. Every other
  /// cross-surface call in that injection is guarded the same way.
  static String instantScrollInvocation(bool enabled) =>
      'window.fushiCaret && window.fushiCaret.setInstantScroll($enabled)';

  /// After a page turn, place the caret at the entering edge of the new page
  /// ([edge] = `forward` → first visible char, `backward` → last visible char).
  static String reanchorInvocation(String edge) =>
      "JSON.stringify(window.fushiCaret.reanchor('$edge'))";

  /// Look up the word at the caret (reuses the tap dictionary pipeline).
  ///
  /// A controller lookup passes its [token] (> 0): the one `onTextSelected`
  /// payload this call sends carries it as `controllerLookup`
  /// ([controllerLookupSelectJs]), so the page claims exactly the lookup it
  /// asked for, never a tap / hover lookup that lands in between.
  static String lookupInvocation({int token = 0}) => token > 0
      ? 'window.fushiCaret.lookup($token)'
      : 'window.fushiCaret.lookup()';

  /// JS function expression `(selection, node, offset, token)` shared by the
  /// book caret and the lyrics caret ([ReaderLyricsCaretScripts]): selects from
  /// the caret like a tap (`selectFromPosition`, 400 chars) and, with a
  /// non-zero `token`, stamps it as `controllerLookup` on the payload this one
  /// synchronous call builds (the ruby-snap alternative selection included);
  /// the payload builder is restored before returning. Same stamp as the manga
  /// controller cursor (`MangaControllerCursorScripts.place`).
  static const String controllerLookupSelectJs = r'''
(function(s, node, offset, token) {
  if (!token) return s.selectFromPosition(node, offset, 400);
  var build = s.buildSelectionPayload;
  s.buildSelectionPayload = function() {
    var payload = build.apply(this, arguments);
    if (payload) {
      payload.controllerLookup = token;
      if (payload.rubySnap && payload.rubySnap.selection) {
        payload.rubySnap.selection.controllerLookup = token;
      }
    }
    return payload;
  };
  try {
    return s.selectFromPosition(node, offset, 400);
  } finally {
    s.buildSelectionPayload = build;
  }
})''';

  /// Context "click" at the caret: follow a hyperlink, click an interactive
  /// control (popup audio/expand buttons), or — on plain text — look up the
  /// word. Returns `'link'` | `'activated'` | `'lookup'` | `'none'`.
  static String activateInvocation() => 'window.fushiCaret.activate()';

  /// The hyperlink [activateInvocation] would follow at the caret, as an
  /// absolute URL, or null (BUG-6140: the reader follows caret links in Dart).
  static String linkHrefInvocation() => 'window.fushiCaret.linkHref()';

  /// Long-press at the caret. Used by gamepad hold-A for actions that are not
  /// the same as short activation, such as marking a popup dictionary summary
  /// without toggling its disclosure row.
  static String longPressInvocation() => 'window.fushiCaret.longPress()';

  /// Re-measure the ring after a relayout; re-anchors if the node detached.
  /// A popup re-anchors at [landing] when its content was replaced.
  static String refreshInvocation({PopupCaretLanding? landing}) =>
      'JSON.stringify(window.fushiCaret.refresh(${_landingArgument(landing)}))';

  /// Configure the ring colour and the chrome insets used for the
  /// "is on the current page" viewport test. [scopeSelector] (a CSS selector)
  /// restricts the cursor to text inside matching elements — the dictionary
  /// popup passes `.glossary-content`; the reader omits it (whole document).
  static String initInvocation({
    required String color,
    required double insetTop,
    required double insetBottom,
    String? scopeSelector,
  }) {
    final String scope = scopeSelector == null ? 'null' : "'$scopeSelector'";
    return "window.fushiCaret.init({color:'$color',insetTop:$insetTop,"
        'insetBottom:$insetBottom,scopeSelector:$scope})';
  }

  /// Status field of a [moveInvocation] / [reanchorInvocation] / [enterInvocation]
  /// result; defaults to `blocked` when the payload is missing/unparseable.
  static String moveStatus(Object? raw) {
    final Map<String, dynamic>? data = _decode(raw);
    if (data == null) return 'blocked';
    final Object? status = data['status'];
    if (status is String) return status;
    // enter()/reanchor() return {ok:bool,...}; treat ok as moved/blocked.
    final Object? ok = data['ok'];
    if (ok is bool) return ok ? 'moved' : 'blocked';
    return 'blocked';
  }

  /// Caret rect from a result payload, if present.
  static Rect? rectOf(Object? raw) {
    final Map<String, dynamic>? data = _decode(raw);
    if (data == null) return null;
    final Object? r = data['rect'];
    if (r is! Map) return null;
    final Map<String, dynamic> rect = Map<String, dynamic>.from(r);
    final num? x = rect['x'] as num?;
    final num? y = rect['y'] as num?;
    final num? w = rect['width'] as num?;
    final num? h = rect['height'] as num?;
    if (x == null || y == null || w == null || h == null) return null;
    if (w <= 0 || h <= 0) return null;
    return Rect.fromLTWH(
      x.toDouble(),
      y.toDouble(),
      w.toDouble(),
      h.toDouble(),
    );
  }

  static Map<String, dynamic>? _decode(Object? raw) {
    if (raw == null) return null;
    try {
      if (raw is Map) return Map<String, dynamic>.from(raw);
      if (raw is String) {
        final String trimmed = raw.trim();
        if (trimmed.isEmpty || trimmed == 'null') return null;
        final Object? decoded = jsonDecode(trimmed);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  // 互指注释（参照本仓 _jsStringLiteral 双实现先例）：`fushi/assets/reader_engine/caret.js`
  // （window.fushiCaret，经 ReaderEngineAssets.script('caret') 载入）的字符模型 / 焦点环 JS
  // 辅助与 [ReaderLyricsCaretScripts]（window.fushiLyricsCaret，内联原始串）各自维护一份——
  // 两者注入**不同文档**、运行时无共享对象。下列辅助与 reader_lyrics_caret 对应方法**逐字节
  // 相同**（由 `reader_caret_viewport_behavior_test.dart` 守卫），改任一侧必须同步另一侧：
  // _segmentsOf / _initSegmenter / _cpStep / _isTrailSurrogate / _prevCpIndex /
  // _isDevaConsonant / _isCombiningMark / _isClusterExtender / _isDevaConjunctExtend /
  // _devaLinkBefore / _canMergeDevaAt / _fallbackStepBack / _fallbackClusterStart /
  // _fallbackClusterEnd / _segClusterStart / _segClusterEnd / _clusterStart / _charLen /
  // _prevIndex / _charRect / _applyRingStyle / _rectJson / _hideRing。故意分叉（各自特化，
  // 勿强行同步）：_isStop（本文件含弹窗标点/scope/clickable 门控）、_ensureRing（ring id
  // fushi-caret-ring vs fushi-lyrics-caret-ring）、_drawRing（本文件做视口 clamp）、_walker
  // （本文件走 document.body 全文）。
  static String source() => ReaderEngineAssets.script('caret');
}

/// 把正文光标放到 [edge]（`'forward'` / `'backward'`）一侧的入场边缘。
///
/// 翻页动画：新位置在 View Transition 的 update 回调里才写进 DOM（旧页快照之后），
/// 光标必须落在新页上——经 `whenPageTurnApplied` 排到落位之后（宿主契约方法，没有
/// 翻页动画的 mode 立即执行）。没有正文引擎的文档（spread 等）直接重锚。
String readerCaretReanchorScript(String edge) {
  final String reanchor = ReaderCaretScripts.reanchorInvocation(edge);
  return 'window.fushiReader ? window.fushiReader.whenPageTurnApplied(function() '
      '{ $reanchor; }) : ($reanchor);';
}
