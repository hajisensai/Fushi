// release 也要真断言，见 attached_glyph_transaction_latch_test.cpp。
#undef NDEBUG

#include "../overlay_z_order_policy.h"

#include <cstdint>
#include <iostream>

namespace {

HWND FakeHwnd(uintptr_t value) { return reinterpret_cast<HWND>(value); }

bool Expect(bool condition, const char* message) {
  if (condition) return true;
  std::cerr << "overlay_z_order_policy_test: " << message << '\n';
  return false;
}

}  // namespace

int main() {
  using fushi::overlay_z_order::BodyInsertAfter;
  using fushi::overlay_z_order::LiveCeiling;
  using fushi::overlay_z_order::NeedsZReorder;
  using fushi::overlay_z_order::ToolbarInsertAfter;

  const HWND body = FakeHwnd(0x1001);
  const HWND toolbar = FakeHwnd(0x1002);
  const HWND card = FakeHwnd(0x1003);
  const HWND shadow = FakeHwnd(0x1004);
  const HWND other = FakeHwnd(0x1005);

  bool ok = true;

  // LiveCeiling rejects null, dead, and self handles.
  ok &= Expect(LiveCeiling(toolbar, nullptr, true) == nullptr,
               "null ceiling ignored");
  ok &= Expect(LiveCeiling(toolbar, card, false) == nullptr,
               "dead ceiling ignored");
  ok &= Expect(LiveCeiling(toolbar, toolbar, true) == nullptr,
               "self ceiling ignored");
  ok &= Expect(LiveCeiling(toolbar, card, true) == card,
               "live foreign ceiling returned");

  // Toolbar yields to a live ceiling (card or shadow), falls back to
  // HWND_TOPMOST otherwise, and has no dependency on body unpin state.
  ok &= Expect(ToolbarInsertAfter(toolbar, nullptr, false) == HWND_TOPMOST,
               "toolbar claims HWND_TOPMOST without ceiling");
  ok &= Expect(ToolbarInsertAfter(toolbar, card, false) == HWND_TOPMOST,
               "toolbar claims HWND_TOPMOST when ceiling is dead");
  ok &= Expect(ToolbarInsertAfter(toolbar, toolbar, true) == HWND_TOPMOST,
               "toolbar never inserts after itself");
  ok &= Expect(ToolbarInsertAfter(toolbar, card, true) == card,
               "toolbar yields below visible lookup card");
  ok &= Expect(ToolbarInsertAfter(toolbar, shadow, true) == shadow,
               "toolbar yields below visible lookup card shadow");

  // Body respects explicit unpin even when a ceiling exists, otherwise yields
  // to the live ceiling or claims HWND_TOPMOST.
  ok &= Expect(BodyInsertAfter(false, body, nullptr, false) == HWND_NOTOPMOST,
               "unpinned body stays non-topmost without ceiling");
  ok &= Expect(BodyInsertAfter(false, body, card, true) == HWND_NOTOPMOST,
               "unpinned body stays non-topmost with ceiling");
  ok &= Expect(BodyInsertAfter(true, body, nullptr, false) == HWND_TOPMOST,
               "pinned body claims HWND_TOPMOST without ceiling");
  ok &= Expect(BodyInsertAfter(true, body, body, true) == HWND_TOPMOST,
               "pinned body never inserts after itself");
  ok &= Expect(BodyInsertAfter(true, body, card, false) == HWND_TOPMOST,
               "pinned body ignores dead ceiling");
  ok &= Expect(BodyInsertAfter(true, body, card, true) == card,
               "pinned body yields below live card ceiling");
  ok &= Expect(BodyInsertAfter(true, body, toolbar, true) == toolbar,
               "pinned body yields below live toolbar ceiling");

  // NeedsZReorder skips redundant SetWindowPos only when a real ceiling is
  // already directly above the target window.
  ok &= Expect(NeedsZReorder(toolbar, HWND_TOPMOST, toolbar),
               "pseudo HWND_TOPMOST always reasserts");
  ok &= Expect(NeedsZReorder(body, HWND_NOTOPMOST, body),
               "pseudo HWND_NOTOPMOST always reasserts");
  ok &= Expect(!NeedsZReorder(toolbar, shadow, toolbar),
               "toolbar already immediately below shadow needs no reorder");
  ok &= Expect(NeedsZReorder(toolbar, shadow, body),
               "toolbar displaced below body needs reorder");
  ok &= Expect(NeedsZReorder(toolbar, shadow, other),
               "toolbar displaced behind another window needs reorder");
  ok &= Expect(NeedsZReorder(toolbar, shadow, nullptr),
               "toolbar with no window below shadow needs reorder");

  return ok ? 0 : 1;
}
