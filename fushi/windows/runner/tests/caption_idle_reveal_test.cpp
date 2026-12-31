// release 也要真断言，见 attached_glyph_transaction_latch_test.cpp。
#undef NDEBUG

#include "../caption_idle_reveal.h"

#include <iostream>

namespace {

bool Expect(bool condition, const char* message) {
  if (condition) return true;
  std::cerr << "caption_idle_reveal_test: " << message << '\n';
  return false;
}

}  // namespace

int main() {
  using fushi::CaptionIdleMode;
  using fushi::CaptionIdleReveal;
  bool ok = true;

  {
    CaptionIdleReveal r;
    r.OnShown(1000);
    ok &= Expect(!r.Update(1000000, false, false), "off never changes");
    ok &= Expect(r.Opacity(1000000) == 1.0f, "off stays fully visible");
  }
  {
    CaptionIdleReveal r;
    r.Configure(CaptionIdleMode::kHide, 100, 200, 1000);
    r.OnShown(1000);
    ok &= Expect(!r.Update(3400, false, false), "intro keeps it on screen");
    ok &= Expect(r.Update(3500, false, false), "hides after the intro");
    ok &= Expect(r.Opacity(3500) == 1.0f, "fade starts from full");
    ok &= Expect(r.Opacity(3600) == 0.5f, "fade is halfway");
    ok &= Expect(r.Animating(3699) && !r.Animating(3700), "fade ends");
    ok &= Expect(r.Opacity(3700) == 0.0f, "hidden means fully transparent");

    ok &= Expect(r.Update(9000, true, false), "cursor brings it back");
    ok &= Expect(r.Opacity(9100) == 1.0f, "revealed");
    ok &= Expect(!r.Update(9590, false, false), "lingers after leaving");
    ok &= Expect(r.Update(9600, false, false), "then hides again");
    // 收到一半鼠标又回来：从当前不透明度接着亮，不跳。
    ok &= Expect(r.Update(9700, true, false), "re-entering mid fade");
    ok &= Expect(r.Opacity(9700) == 0.5f, "continues from the current opacity");
  }
  {
    CaptionIdleReveal r;
    r.Configure(CaptionIdleMode::kDim, 0, 0, 0);
    r.OnShown(0);
    ok &= Expect(!r.Update(60000, false, true), "held: a card is open");
    ok &= Expect(!r.Update(60500, false, false), "lingers once released");
    ok &= Expect(r.Update(60600, false, false), "then dims");
    ok &= Expect(r.Opacity(60600) == CaptionIdleReveal::kDimOpacity,
                 "no animation: jumps to the dim level");
    r.Configure(CaptionIdleMode::kOff, 0, 0, 61000);
    ok &= Expect(r.Update(61000, false, false), "turning it off restores");
    ok &= Expect(r.Opacity(61000) == 1.0f, "fully visible again");
    r.Configure(CaptionIdleMode::kHide, 0, 0, 62000);
    ok &= Expect(!r.Update(64000, false, false),
                 "turning it on shows where the caption is first");
    ok &= Expect(r.Update(64500, false, false), "then hides");
  }
  return ok ? 0 : 1;
}
