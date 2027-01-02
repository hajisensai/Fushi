#ifndef RUNNER_GLOBAL_LOOKUP_REVEAL_POLICY_H_
#define RUNNER_GLOBAL_LOOKUP_REVEAL_POLICY_H_

#include <cstdint>
#include <string>
#include <utility>

#include "window_activation_policy.h"

namespace fushi::global_lookup {

struct RouteKey {
  std::string source = "desktop";
  int64_t route_epoch = 0;
  int64_t lookup_epoch = 0;
};

enum class RouteOrder {
  kStale,
  kSame,
  kNewer,
  kMismatch,
};

inline RouteKey NormalizeRouteKey(std::string source, int64_t route_epoch,
                                  int64_t lookup_epoch) {
  if (source != "desktop" && source != "galCard") {
    source = "desktop";
  }
  if (route_epoch < 0) route_epoch = 0;
  if (lookup_epoch < 0) lookup_epoch = 0;
  return {std::move(source), route_epoch, lookup_epoch};
}

inline RouteOrder CompareRouteOrder(const RouteKey& current,
                                    const RouteKey& incoming) {
  if (incoming.route_epoch < current.route_epoch ||
      (incoming.route_epoch == current.route_epoch &&
       incoming.lookup_epoch < current.lookup_epoch)) {
    return RouteOrder::kStale;
  }
  if (incoming.route_epoch == current.route_epoch &&
      incoming.lookup_epoch == current.lookup_epoch) {
    return incoming.source == current.source ? RouteOrder::kSame
                                             : RouteOrder::kMismatch;
  }
  return RouteOrder::kNewer;
}

inline bool IsSameRouteKey(const RouteKey& a, const RouteKey& b) {
  return a.source == b.source && a.route_epoch == b.route_epoch &&
         a.lookup_epoch == b.lookup_epoch;
}

// Route-scoped lifecycle / visibility state machine for GlobalLookupWindow.
//
// Invariants (issue #6309):
//   - Stale routes (older epoch) or same-epoch source mismatches are rejected
//     without mutating state.
//   - Hide(notify=true) permanently dismisses the current route so any late
//     ShowAt / RenderJson / Reveal / RevealStack / ResizeTo for that route can
//     never resurrect the window.
//   - Hide(notify=false) clears show_armed and pending_reveal so an in-flight
//     Reveal / RevealStack cannot resurrect a hidden window, while still
//     allowing a fresh ShowAt for a between-lookups reset on the same route.
//   - Pending desktop lookups (between trigger/ShowAt and Reveal) participate
//     in outside-click / foreground dismissal and report hidden exactly once
//     when canceled before reveal.
struct RevealState {
  bool bound = false;
  RouteKey route;
  bool route_dismissed = false;
  bool show_armed = false;
  bool pending_reveal = false;

  bool BindRoute(RouteKey incoming, bool* route_changed = nullptr) {
    incoming = NormalizeRouteKey(std::move(incoming.source),
                                 incoming.route_epoch, incoming.lookup_epoch);
    if (bound) {
      const RouteOrder order = CompareRouteOrder(route, incoming);
      if (order == RouteOrder::kStale || order == RouteOrder::kMismatch) {
        if (route_changed != nullptr) *route_changed = false;
        return false;
      }
      if (order == RouteOrder::kSame) {
        if (route_changed != nullptr) *route_changed = false;
        return true;
      }
    }
    route = std::move(incoming);
    bound = true;
    route_dismissed = false;
    show_armed = false;
    pending_reveal = false;
    if (route_changed != nullptr) *route_changed = true;
    return true;
  }

  // Arms outside-click / foreground cancellation before ShowAt (covers the
  // 0..150ms capture / search gap on ordinary desktop lookups).
  bool BeginPendingLookup(bool has_outside_click_owner) {
    if (route_dismissed || has_outside_click_owner ||
        route.source != "desktop") {
      return false;
    }
    pending_reveal = true;
    return true;
  }

  // Records a ShowAt attempt. Returns false if the current route was already
  // dismissed so a late ShowAt cannot re-park or re-arm a closed lookup.
  bool BeginShowAt(bool has_outside_click_owner) {
    if (route_dismissed) {
      return false;
    }
    show_armed = true;
    pending_reveal = (route.source == "desktop" && !has_outside_click_owner);
    return true;
  }

  bool CanReveal(bool capture_suppressed) const {
    return !capture_suppressed && !route_dismissed && show_armed;
  }

  // Desktop legacy Reveal (kCursorSingleCard) must never show an empty
  // full-window hit-testable HWND.
  bool CanRevealLegacyDesktop(bool capture_suppressed,
                              bool has_card_geometry) const {
    return CanReveal(capture_suppressed) && has_card_geometry;
  }

  void MarkRevealed() { pending_reveal = false; }

  // Clears active show / pending flags and returns whether a pending desktop
  // lookup was genuinely canceled (so Dart receives overlayHidden even when
  // the card never became visible).
  bool MarkHide(bool notify) {
    const bool was_pending = pending_reveal;
    pending_reveal = false;
    show_armed = false;
    if (notify) {
      route_dismissed = true;
    }
    return notify && was_pending;
  }
};

// First RevealStack runs before commitLayerShift acknowledges the card origin.
// Install an empty hit region while waiting so an invisible full-window box
// cannot swallow clicks underneath the lookup card.
inline bool ShouldUseEmptyHitRegionWhilePendingCommit(
    bool has_committed_shell_rects, bool shell_geometry_pending,
    bool resizing) {
  return !has_committed_shell_rects && shell_geometry_pending && !resizing;
}

// Roll back (hide) a RevealStack when commitLayerShift fails or returns false,
// only if no card geometry has ever been committed for the current route and no
// newer geometry epoch has superseded this callback.
inline bool ShouldRollbackOnCommitFailure(bool has_committed_shell_rects,
                                          int64_t callback_epoch,
                                          int64_t latest_epoch,
                                          bool same_route,
                                          bool capture_suppressed) {
  return same_route && !capture_suppressed && !has_committed_shell_rects &&
         callback_epoch >= latest_epoch;
}

inline bool ShouldHideOnForegroundChange(bool is_showing, bool pending_reveal,
                                         bool pinned, bool same_hwnd) {
  return !pinned && (is_showing || pending_reveal) && !same_hwnd;
}

inline bool ShouldHandleCardOrPendingClick(bool is_showing, bool pending_reveal,
                                           bool context_menu_active,
                                           bool pinned,
                                           bool text_input_active) {
  return ShouldHandleGlobalCardClick(is_showing || pending_reveal,
                                     context_menu_active, pinned,
                                     text_input_active);
}

}  // namespace fushi::global_lookup

#endif  // RUNNER_GLOBAL_LOOKUP_REVEAL_POLICY_H_
