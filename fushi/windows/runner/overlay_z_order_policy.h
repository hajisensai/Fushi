#ifndef RUNNER_OVERLAY_Z_ORDER_POLICY_H_
#define RUNNER_OVERLAY_Z_ORDER_POLICY_H_

#include <windows.h>

namespace fushi::overlay_z_order {

// Resolves a live ceiling HWND that floating overlay windows must stay below
// (a visible lookup card, or its visible topmost companion shadow).
// A null, dead, or self handle means "no active ceiling".
inline HWND LiveCeiling(HWND self, HWND ceiling, bool ceiling_is_live) {
  if (!ceiling_is_live || ceiling == nullptr || ceiling == self) {
    return nullptr;
  }
  return ceiling;
}

// Standalone toolbar Z-order: always floats above the caption body and the
// game, never follows the body's unpin flag (BUG-951 escape hatch), yet yields
// to a visible lookup card ceiling so the card and toolbar never trade
// HWND_TOPMOST every guard tick (BUG-2365 follow-up / #6283).
inline HWND ToolbarInsertAfter(HWND toolbar_hwnd, HWND ceiling,
                               bool ceiling_is_live) {
  const HWND live_ceiling =
      LiveCeiling(toolbar_hwnd, ceiling, ceiling_is_live);
  return live_ceiling != nullptr ? live_ceiling : HWND_TOPMOST;
}

// Body window Z-order: honours explicit unpin (HWND_NOTOPMOST); otherwise
// yields to a visible ceiling (toolbar or lookup card) or claims HWND_TOPMOST.
inline HWND BodyInsertAfter(bool topmost, HWND body_hwnd, HWND ceiling,
                            bool ceiling_is_live) {
  if (!topmost) {
    return HWND_NOTOPMOST;
  }
  const HWND live_ceiling = LiveCeiling(body_hwnd, ceiling, ceiling_is_live);
  return live_ceiling != nullptr ? live_ceiling : HWND_TOPMOST;
}

// Whether a Z-order sync actually needs SetWindowPos. When a real ceiling HWND
// is active and |hwnd| already sits immediately after it, issuing SetWindowPos
// is redundant and only creates extra window-pos churn.
inline bool NeedsZReorder(HWND hwnd, HWND insert_after,
                          HWND current_next_below_ceiling) {
  if (insert_after == HWND_TOPMOST || insert_after == HWND_NOTOPMOST) {
    return true;
  }
  return current_next_below_ceiling != hwnd;
}

}  // namespace fushi::overlay_z_order

#endif  // RUNNER_OVERLAY_Z_ORDER_POLICY_H_
