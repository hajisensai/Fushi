#ifndef RUNNER_TRAY_PANEL_LAYOUT_H_
#define RUNNER_TRAY_PANEL_LAYOUT_H_

#include <algorithm>
#include <cmath>
#include <vector>

// 托盘右键面板的排版、落点与键盘移动：纯函数，不碰 HWND / Direct2D，
// 由 tests/tray_panel_layout_test.cpp 在每次 runner 构建时跑一遍。
//
// 单位：ComputeLayout 用 DIP，原点是面板左上角（不含阴影边）；Place 用物理像素。
namespace fushi::tray_panel {

struct Rect {
  double left = 0;
  double top = 0;
  double right = 0;
  double bottom = 0;
  double Width() const { return right - left; }
  double Height() const { return bottom - top; }
  double CenterX() const { return (left + right) / 2; }
  double CenterY() const { return (top + bottom) / 2; }
  bool Contains(double x, double y) const {
    return x >= left && x < right && y >= top && y < bottom;
  }
};

inline constexpr double kWidth = 316;
inline constexpr double kPadding = 8;
inline constexpr double kRadius = 16;
inline constexpr double kItemRadius = 12;
inline constexpr double kShadowPad = 20;
// 面板与托盘图标之间的空隙：弹层不许挡住触发它的图标。
inline constexpr double kAnchorGap = 8;
inline constexpr double kScreenMargin = 8;

inline constexpr double kHeaderHeight = 48;
inline constexpr double kSectionLabelHeight = 28;
inline constexpr double kContinueHeight = 62;
inline constexpr double kBlockGap = 6;
inline constexpr double kToolHeight = 78;
inline constexpr double kToolTallHeight = 94;
inline constexpr double kToolGap = 6;
inline constexpr double kNavHeight = 58;
inline constexpr int kNavColumns = 5;
inline constexpr double kFooterDividerBlock = 13;
inline constexpr double kFooterHeight = 36;

enum class Kind { kHeader, kContinue, kTool, kNav, kFooter };

struct Cell {
  Kind kind = Kind::kHeader;
  // 在各自那一组里的下标。
  int index = 0;
  Rect rect;
};

struct Spec {
  int headers = 1;
  int continues = 0;
  int tools = 0;
  int navs = 0;
  int footers = 0;
  // 有工具标签要折成两行时，整排大按钮一起加高。
  bool tall_tools = false;
  // 工作区给得出的最大高度；放不下就从「继续」的末尾开始减。
  double max_height = 1e9;
};

struct Layout {
  std::vector<Cell> cells;
  double height = 0;
  // < 0 = 没有这个元素。
  double section_label_top = -1;
  double divider_y = -1;
};

inline Layout ComputeLayout(Spec spec) {
  for (;;) {
    Layout out;
    const double left = kPadding;
    const double right = kWidth - kPadding;
    const double inner = right - left;
    double y = kPadding;
    bool first = true;
    auto gap = [&]() {
      if (!first) y += kBlockGap;
      first = false;
    };
    for (int i = 0; i < spec.headers; ++i) {
      gap();
      out.cells.push_back(
          {Kind::kHeader, i, {left, y, right, y + kHeaderHeight}});
      y += kHeaderHeight;
    }
    if (spec.continues > 0) {
      out.section_label_top = y;
      y += kSectionLabelHeight;
      first = false;
      for (int i = 0; i < spec.continues; ++i) {
        out.cells.push_back(
            {Kind::kContinue, i, {left, y, right, y + kContinueHeight}});
        y += kContinueHeight;
      }
    }
    if (spec.tools > 0) {
      gap();
      const double h = spec.tall_tools ? kToolTallHeight : kToolHeight;
      const double w = (inner - kToolGap * (spec.tools - 1)) / spec.tools;
      for (int i = 0; i < spec.tools; ++i) {
        const double x = left + i * (w + kToolGap);
        out.cells.push_back({Kind::kTool, i, {x, y, x + w, y + h}});
      }
      y += h;
    }
    if (spec.navs > 0) {
      gap();
      const int columns = std::min(spec.navs, kNavColumns);
      const double w = inner / columns;
      for (int i = 0; i < spec.navs; ++i) {
        const double x = left + (i % columns) * w;
        const double top = y + (i / columns) * kNavHeight;
        out.cells.push_back(
            {Kind::kNav, i, {x, top, x + w, top + kNavHeight}});
      }
      y += kNavHeight * ((spec.navs + columns - 1) / columns);
    }
    if (spec.footers > 0) {
      out.divider_y = y + 7;
      y += kFooterDividerBlock;
      const double w = inner / spec.footers;
      for (int i = 0; i < spec.footers; ++i) {
        out.cells.push_back({Kind::kFooter,
                             i,
                             {left + i * w, y, left + (i + 1) * w,
                              y + kFooterHeight}});
      }
      y += kFooterHeight;
    }
    out.height = y + kPadding;
    if (out.height <= spec.max_height || spec.continues == 0) return out;
    --spec.continues;
  }
}

inline int HitTest(const Layout& layout, double x, double y) {
  for (size_t i = 0; i < layout.cells.size(); ++i) {
    if (layout.cells[i].rect.Contains(x, y)) return static_cast<int>(i);
  }
  return -1;
}

// 方向键：按几何位置找下一格。上下到头绕回另一端，左右只在同一行里走、不绕。
// [current] < 0（还没有焦点）时，往下 / 右从第一格起，往上 / 左从最后一格起。
inline int MoveFocus(const Layout& layout, int current, int dx, int dy) {
  const int count = static_cast<int>(layout.cells.size());
  if (count == 0) return -1;
  if (current < 0 || current >= count) {
    return (dx > 0 || dy > 0) ? 0 : count - 1;
  }
  const Rect& from = layout.cells[current].rect;
  if (dx != 0) {
    int best = current;
    double best_distance = 1e18;
    for (int i = 0; i < count; ++i) {
      const Rect& r = layout.cells[i].rect;
      const double distance = (r.CenterX() - from.CenterX()) * dx;
      if (std::abs(r.CenterY() - from.CenterY()) > 1 || distance <= 1) continue;
      if (distance < best_distance) {
        best_distance = distance;
        best = i;
      }
    }
    return best;
  }
  // 先找最近的一行，再在那一行里取水平最近的一格。没有更远的行就绕回。
  auto pick = [&](bool wrap) {
    int best = -1;
    double best_row = 1e18;
    double best_x = 1e18;
    for (int i = 0; i < count; ++i) {
      const Rect& r = layout.cells[i].rect;
      double row = (r.CenterY() - from.CenterY()) * dy;
      if (!wrap && row <= 1) continue;
      const double x = std::abs(r.CenterX() - from.CenterX());
      if (row < best_row - 1 || (row < best_row + 1 && x < best_x)) {
        best_row = row;
        best_x = x;
        best = i;
      }
    }
    return best;
  };
  const int next = pick(false);
  return next >= 0 ? next : pick(true);
}

struct Placement {
  double x = 0;
  double y = 0;
  // 面板贴着图标上方：内容变高时往上长，下半截不动。
  bool anchored_bottom = false;
};

// 面板落点。[work] 工作区、[icon] 托盘图标，[width]×[height] 面板本体（不含阴影）。
// 任务栏可能在四条边里的任何一条，图标也可能在溢出弹层里（落在工作区内）。
inline Placement Place(const Rect& work, const Rect& icon, double width,
                       double height, double gap, double margin) {
  auto clamp = [](double v, double lo, double hi) {
    return hi < lo ? lo : std::clamp(v, lo, hi);
  };
  Placement p;
  const double min_x = work.left + margin;
  const double max_x = work.right - margin - width;
  const double min_y = work.top + margin;
  const double max_y = work.bottom - margin - height;
  if (icon.CenterX() < work.left || icon.CenterX() > work.right) {
    const bool taskbar_left = icon.CenterX() < work.left;
    p.x = taskbar_left ? std::max(icon.right, work.left) + gap
                       : std::min(icon.left, work.right) - gap - width;
    p.x = clamp(p.x, min_x, max_x);
    p.y = clamp(icon.bottom - height, min_y, max_y);
    p.anchored_bottom = true;
    return p;
  }
  p.x = clamp(icon.left, min_x, max_x);
  const double above = std::min(icon.top, work.bottom) - gap - height;
  const double below = std::max(icon.bottom, work.top) + gap;
  if (above >= work.top) {
    p.y = above;
    p.anchored_bottom = true;
  } else if (below + height <= work.bottom) {
    p.y = below;
  } else {
    p.y = clamp(above, min_y, max_y);
    p.anchored_bottom = true;
  }
  return p;
}

// 图标所在那一侧能给面板的最大高度（喂给 Spec::max_height）。
inline double AvailableHeight(const Rect& work, const Rect& icon, double gap,
                              double margin) {
  if (icon.CenterX() < work.left || icon.CenterX() > work.right) {
    return work.Height() - 2 * margin;
  }
  const double above = std::min(icon.top, work.bottom) - gap - work.top;
  const double below = work.bottom - std::max(icon.bottom, work.top) - gap;
  return std::max(above, below);
}

}  // namespace fushi::tray_panel

#endif  // RUNNER_TRAY_PANEL_LAYOUT_H_
