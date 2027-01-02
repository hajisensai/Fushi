// release 也要真断言：本文件用自己的 Check()，不靠 assert；仍按同目录约定先取消 NDEBUG，
// 之后有人加 assert 也不会被编成空语句。
#undef NDEBUG
// 托盘右键面板的排版、落点与键盘移动（tray_panel_layout.h）。
#include "../tray_panel_layout.h"

#include <cstdio>

namespace tp = fushi::tray_panel;

namespace {
int failures = 0;
void Check(bool ok, const char* what) {
  if (ok) return;
  ++failures;
  std::fprintf(stderr, "FAIL: %s\n", what);
}

tp::Spec FullSpec() {
  tp::Spec spec;
  spec.continues = 2;
  spec.tools = 3;
  spec.navs = 5;
  spec.footers = 2;
  return spec;
}

int IndexOf(const tp::Layout& l, tp::Kind kind, int index) {
  for (size_t i = 0; i < l.cells.size(); ++i) {
    if (l.cells[i].kind == kind && l.cells[i].index == index) {
      return static_cast<int>(i);
    }
  }
  return -1;
}

bool Overlap(const tp::Rect& a, const tp::Rect& b) {
  return a.left < b.right - 0.01 && b.left < a.right - 0.01 &&
         a.top < b.bottom - 0.01 && b.top < a.bottom - 0.01;
}

void TestLayout() {
  const tp::Layout l = tp::ComputeLayout(FullSpec());
  Check(l.cells.size() == 13, "every item has a cell");
  for (size_t i = 0; i < l.cells.size(); ++i) {
    const tp::Rect& r = l.cells[i].rect;
    Check(r.left >= tp::kPadding - 0.01 &&
              r.right <= tp::kWidth - tp::kPadding + 0.01 &&
              r.bottom <= l.height - tp::kPadding + 0.01,
          "cell inside the panel");
    Check(tp::HitTest(l, r.CenterX(), r.CenterY()) == static_cast<int>(i),
          "cell centre hits itself");
    for (size_t j = i + 1; j < l.cells.size(); ++j) {
      Check(!Overlap(r, l.cells[j].rect), "cells do not overlap");
    }
  }
  Check(tp::HitTest(l, 1, 1) == -1, "padding hits nothing");

  tp::Spec bare;
  bare.footers = 2;
  const tp::Layout b = tp::ComputeLayout(bare);
  Check(b.cells.size() == 3 && b.section_label_top < 0,
        "no continue block: no section label");

  tp::Spec small = FullSpec();
  small.max_height = l.height - 1;
  const tp::Layout one = tp::ComputeLayout(small);
  Check(IndexOf(one, tp::Kind::kContinue, 0) >= 0 &&
            IndexOf(one, tp::Kind::kContinue, 1) < 0,
        "short work area drops the last continue row");
  small.max_height = 10;
  const tp::Layout none = tp::ComputeLayout(small);
  Check(none.section_label_top < 0 && none.cells.size() == 11,
        "actions are never dropped");

  tp::Spec many = FullSpec();
  many.navs = 7;
  const tp::Layout wrapped = tp::ComputeLayout(many);
  Check(wrapped.cells[IndexOf(wrapped, tp::Kind::kNav, 5)].rect.top >
            wrapped.cells[IndexOf(wrapped, tp::Kind::kNav, 4)].rect.top,
        "more than five destinations wrap");
}

void TestFocus() {
  const tp::Layout l = tp::ComputeLayout(FullSpec());
  const int last = static_cast<int>(l.cells.size()) - 1;
  Check(tp::MoveFocus(l, -1, 0, 1) == 0, "first down lands on the first cell");
  Check(tp::MoveFocus(l, -1, 0, -1) == last, "first up lands on the last cell");
  const int tool0 = IndexOf(l, tp::Kind::kTool, 0);
  Check(tp::MoveFocus(l, tool0, 1, 0) == IndexOf(l, tp::Kind::kTool, 1),
        "right stays in the row");
  Check(tp::MoveFocus(l, tool0, -1, 0) == tool0, "left stops at the edge");
  Check(tp::MoveFocus(l, IndexOf(l, tp::Kind::kTool, 2), 0, 1) ==
            IndexOf(l, tp::Kind::kNav, 4),
        "down picks the nearest column");
  Check(tp::MoveFocus(l, last, 0, 1) == 0, "down wraps to the top");
  const int up = tp::MoveFocus(l, 0, 0, -1);
  Check(l.cells[up].kind == tp::Kind::kFooter, "up wraps to the bottom row");
  // 一路向下要能走遍每一行再回到起点。
  int current = 0;
  int steps = 0;
  do {
    current = tp::MoveFocus(l, current, 0, 1);
    ++steps;
  } while (current != 0 && steps < 50);
  Check(steps == 6, "down visits header, 2 continue, tools, nav, footer");
}

void TestPlace() {
  const double w = 316, h = 415, gap = 8, m = 8;
  auto place = [&](tp::Rect work, tp::Rect icon) {
    const tp::Placement p = tp::Place(work, icon, w, h, gap, m);
    const tp::Rect panel{p.x, p.y, p.x + w, p.y + h};
    Check(!Overlap(panel, icon), "panel never covers the tray icon");
    Check(panel.left >= work.left && panel.right <= work.right &&
              panel.top >= work.top && panel.bottom <= work.bottom,
          "panel stays in the work area");
    return p;
  };
  // 任务栏在下 / 上 / 左 / 右，以及图标在溢出弹层里。
  Check(place({0, 0, 1920, 1032}, {1700, 1040, 1724, 1072}).anchored_bottom,
        "bottom taskbar opens upwards");
  Check(!place({0, 48, 1920, 1080}, {1700, 8, 1724, 40}).anchored_bottom,
        "top taskbar opens downwards");
  place({64, 0, 1920, 1080}, {20, 1000, 44, 1024});
  place({0, 0, 1856, 1080}, {1876, 1000, 1900, 1024});
  place({0, 0, 1920, 1032}, {1600, 900, 1640, 940});
  // 副屏在主屏左边（负坐标）。
  place({-1920, 0, 0, 1032}, {-60, 1040, -36, 1072});
}
}  // namespace

int main() {
  TestLayout();
  TestFocus();
  TestPlace();
  if (failures == 0) std::printf("tray_panel_layout: ok\n");
  return failures == 0 ? 0 : 1;
}
