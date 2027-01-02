#undef NDEBUG

#include "../global_lookup_reveal_policy.h"

#include <iostream>
#include <string>

namespace {

bool Expect(bool condition, const std::string& message) {
  if (condition) {
    return true;
  }
  std::cerr << "FAIL: " << message << '\n';
  return false;
}

}  // namespace

int main() {
  using fushi::global_lookup::CompareRouteOrder;
  using fushi::global_lookup::RevealState;
  using fushi::global_lookup::RouteKey;
  using fushi::global_lookup::RouteOrder;
  using fushi::global_lookup::ShouldHandleCardOrPendingClick;
  using fushi::global_lookup::ShouldHideOnForegroundChange;
  using fushi::global_lookup::ShouldRollbackOnCommitFailure;
  using fushi::global_lookup::ShouldUseEmptyHitRegionWhilePendingCommit;

  bool passed = true;

  // 1. Route ordering rejects stale epochs and same-epoch source mismatches.
  {
    const RouteKey current{"desktop", 0, 5};
    passed &= Expect(
        CompareRouteOrder(current, {"desktop", 0, 4}) == RouteOrder::kStale,
        "older lookup epoch must be stale");
    passed &= Expect(
        CompareRouteOrder(current, {"desktop", 0, 5}) == RouteOrder::kSame,
        "matching route must be same");
    passed &= Expect(
        CompareRouteOrder(current, {"galCard", 0, 5}) == RouteOrder::kMismatch,
        "same epoch with different source must be mismatch");
    passed &= Expect(
        CompareRouteOrder(current, {"desktop", 0, 6}) == RouteOrder::kNewer,
        "higher lookup epoch must be newer");
  }

  // 2. Close before reveal (0..150ms outside click): notifies once, permanently
  //    dismisses the route, and blocks late ShowAt / Reveal.
  {
    RevealState state;
    bool changed = false;
    passed &= Expect(state.BindRoute({"desktop", 0, 1}, &changed) && changed,
                     "first route binds");
    passed &= Expect(state.BeginPendingLookup(false),
                     "ordinary desktop lookup arms pending dismiss");
    passed &= Expect(ShouldHideOnForegroundChange(false, state.pending_reveal,
                                                  false, false),
                     "foreground switch during pending lookup cancels it");
    passed &= Expect(ShouldHandleCardOrPendingClick(false, state.pending_reveal,
                                                    false, false, false),
                     "outside click during pending lookup cancels it");
    passed &= Expect(state.MarkHide(true),
                     "Hide(true) during pending lookup reports hidden once");
    passed &= Expect(!state.MarkHide(true),
                     "duplicate Hide(true) does not double-notify");
    passed &= Expect(!state.BeginShowAt(false),
                     "late ShowAt for dismissed route is rejected");
    passed &= Expect(!state.CanReveal(false),
                     "late Reveal/RevealStack for dismissed route is rejected");
    passed &= Expect(state.BindRoute({"desktop", 0, 2}, &changed) && changed,
                     "newer route binds cleanly");
    passed &= Expect(!state.route_dismissed,
                     "newer route clears prior route dismissal");
    passed &= Expect(!state.BindRoute({"desktop", 0, 1}, &changed) && !changed,
                     "stale route cannot reclaim window after newer route");
  }

  // 3. Hide(notify=false) clears show_armed so a late Reveal cannot resurrect,
  //    while still allowing a fresh ShowAt for between-lookups reset.
  {
    RevealState state;
    state.BindRoute({"desktop", 0, 3});
    passed &= Expect(state.BeginShowAt(false), "ShowAt arms route");
    passed &= Expect(state.CanReveal(false), "Reveal allowed after ShowAt");
    passed &= Expect(!state.MarkHide(false),
                     "non-notifying hide never requests overlayHidden");
    passed &= Expect(!state.CanReveal(false),
                     "late Reveal after Hide(false) is rejected");
    passed &= Expect(state.BeginShowAt(false),
                     "fresh ShowAt after reset Hide(false) still works");
    passed &= Expect(state.CanReveal(false),
                     "Reveal allowed after fresh ShowAt");
    state.MarkRevealed();
    passed &= Expect(!state.pending_reveal,
                     "MarkRevealed exits pending state");
    passed &= Expect(state.CanReveal(false),
                     "nested RevealStack still allowed while card is live");
  }

  // 4. Attached desktop lookup and galCard never arm desktop pending hooks.
  {
    RevealState attached;
    attached.BindRoute({"desktop", 0, 4});
    passed &= Expect(!attached.BeginPendingLookup(true),
                     "attached lookup must not steal mouse hook pre-reveal");
    passed &= Expect(attached.BeginShowAt(true) && !attached.pending_reveal,
                     "attached ShowAt leaves pending_reveal false");

    RevealState gal;
    gal.BindRoute({"galCard", 1, 1});
    passed &= Expect(!gal.BeginPendingLookup(false),
                     "galCard never arms desktop pending dismiss");
    passed &= Expect(gal.BeginShowAt(false) && !gal.pending_reveal,
                     "galCard ShowAt leaves pending_reveal false");
  }

  // 5. Legacy desktop reveal refuses empty geometry; pending commit uses an
  //    empty click-through HRGN and rolls back only when no card is committed.
  {
    RevealState state;
    state.BindRoute({"desktop", 0, 5});
    state.BeginShowAt(false);
    passed &= Expect(!state.CanRevealLegacyDesktop(false, false),
                     "empty desktop legacy Reveal is refused");
    passed &= Expect(state.CanRevealLegacyDesktop(false, true),
                     "desktop legacy Reveal allowed when geometry exists");
    passed &= Expect(
        ShouldUseEmptyHitRegionWhilePendingCommit(false, true, false),
        "first RevealStack uses empty hit region until commitLayerShift ack");
    passed &= Expect(
        !ShouldUseEmptyHitRegionWhilePendingCommit(true, true, false),
        "nested lookup keeps committed parent region alive");
    passed &= Expect(
        !ShouldUseEmptyHitRegionWhilePendingCommit(false, true, true),
        "active resize keeps resize region policy");
    passed &= Expect(ShouldRollbackOnCommitFailure(false, 2, 2, true, false),
                     "failed first commitLayerShift rolls back hidden");
    passed &= Expect(!ShouldRollbackOnCommitFailure(true, 2, 2, true, false),
                     "failed nested commitLayerShift keeps parent card visible");
    passed &= Expect(!ShouldRollbackOnCommitFailure(false, 1, 2, true, false),
                     "superseded epoch failure does not hide newer reveal");
    passed &= Expect(!ShouldRollbackOnCommitFailure(false, 2, 2, false, false),
                     "old route callback does not hide newer route");
    passed &= Expect(!ShouldRollbackOnCommitFailure(false, 2, 2, true, true),
                     "capture-suppressed card is not rolled back");
  }

  // 6. Pinned card ignores foreground switches and outside clicks.
  {
    passed &= Expect(!ShouldHideOnForegroundChange(true, false, true, false),
                     "pinned card ignores foreground change");
    passed &= Expect(!ShouldHandleCardOrPendingClick(true, false, false, true,
                                                     false),
                     "pinned card ignores outside clicks");
    passed &= Expect(!ShouldHideOnForegroundChange(false, true, true, false),
                     "pinned state also suppresses pending foreground hide");
  }

  if (!passed) {
    std::cerr << "global_lookup_reveal_policy_test FAILED\n";
    return 1;
  }
  std::cout << "global_lookup_reveal_policy_test passed\n";
  return 0;
}
