#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_SCROLL_REST_ALIGNMENT_JS_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_SCROLL_REST_ALIGNMENT_JS_H_

// Standalone on purpose (standard library only): the in-app WPE web views and
// the WebKitGTK lookup card process (fushi/linux/lookup_card) inject the same
// script.

namespace flutter_inappwebview_plugin {

/**
 * Puts a scroller that has come to rest back on the pixel grid (issue #6351).
 *
 * Temporary compatibility layer for an upstream regression. WebKit keeps two
 * scroll positions: the integer one the page reads, and the compositor's, which
 * places the painted tiles. Since 2.52 (WebKit 309315@main, bug 309252) the
 * WPE / GTK compositor no longer rounds its copy, so wheel, touch, kinetic,
 * keyboard, smooth and `scrollBy()` scrolling can all stop at e.g. 79.5 while
 * the page reads 79. The tiles are then sampled half way between two pixels and
 * the text stays blurred for as long as the page rests there.
 *
 * An absolute scroll to the integer position the page already has hands that
 * position to the compositor. It runs when the scroll has ended, so the
 * fractions stay intact while scrolling, which is what the upstream change is
 * for.
 *
 * Scope: Linux web views. A scroller inside a shadow tree is not covered: its
 * `scrollend` does not leave the tree. On WebKit older than 2.52 it changes
 * nothing visible. Remove once the WebKit we ship and the distributions'
 * versions round the resting position again; tool/reader_pitch_headless/
 * webkitgtk_scroll_rest_probe.py shows whether they do.
 */
inline constexpr char kScrollRestAlignmentJs[] = R"JS(
(function() {
  'use strict';
  // Captured before any page script runs: pages may replace these.
  var apply = Reflect.apply;
  var windowScrollTo = window.scrollTo;
  var elementScrollTo = Element.prototype.scrollTo;

  function alignDocument() {
    // WebKit forwards this even though the position is unchanged; the page sees
    // no scroll event.
    apply(windowScrollTo, window,
      [{left: window.scrollX, top: window.scrollY, behavior: 'instant'}]);
  }

  // A scroll to the unchanged position is dropped for elements, so step one
  // pixel aside and back. Both happen in this task, before the page can observe
  // or the engine can paint the detour.
  function alignElement(el) {
    var left = el.scrollLeft;
    var top = el.scrollTop;
    var steps = [[0, 1], [0, -1], [1, 0], [-1, 0]];
    for (var i = 0; i < steps.length; i++) {
      apply(elementScrollTo, el,
        [{left: left + steps[i][0], top: top + steps[i][1], behavior: 'instant'}]);
      if (el.scrollLeft !== left || el.scrollTop !== top) {
        apply(elementScrollTo, el, [{left: left, top: top, behavior: 'instant'}]);
        return {left: left, top: top};
      }
    }
    return null;
  }

  // Element -> the position its own alignment scroll will report as ended.
  var aligned = new WeakMap();
  var waitingForLoad = false;

  document.addEventListener('scrollend', function(e) {
    var target = e.target;
    if (target === document) {
      if (document.readyState === 'complete') {
        alignDocument();
      } else if (!waitingForLoad) {
        // While loading, WebKit keeps a #fragment target in place as content
        // arrives above it; a programmatic scroll would switch that off.
        waitingForLoad = true;
        window.addEventListener('load', alignDocument, {once: true});
      }
      return;
    }
    if (!(target instanceof Element)) return;
    var own = aligned.get(target);
    aligned.delete(target);
    if (own && own.left === target.scrollLeft && own.top === target.scrollTop) return;
    var position = alignElement(target);
    if (position) aligned.set(target, position);
  }, {capture: true, passive: true});
})();
)JS";

}  // namespace flutter_inappwebview_plugin

#endif  // FLUTTER_INAPPWEBVIEW_PLUGIN_SCROLL_REST_ALIGNMENT_JS_H_
