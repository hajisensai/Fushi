#ifndef RUNNER_LYRIC_VERTICAL_TEXT_H_
#define RUNNER_LYRIC_VERTICAL_TEXT_H_

// 台词窗 / 悬浮字幕竖排（vertical-rl）里与窗口状态无关的那部分几何，抽成纯函数，
// 由 tests/lyric_vertical_text_test.cpp 在真实 DirectWrite / Direct2D 上验。
//
// 竖排只改 IDWriteTextFormat 的两个方向，文本一个 code unit 都不变：断行、标点
// 避头尾、竖排字形（OpenType vert / vrt2）、命中测试都仍由同一份 IDWriteTextLayout
// 给出，CharIndexAt / 高亮 / 注音共用的 UTF-16 下标契约原样成立。

#include <d2d1.h>
#include <d2d1helper.h>
#include <dwrite.h>

#include <algorithm>
#include <cmath>

namespace fushi::lyric_vertical_text {

// 字从上往下、列从右往左。任一步失败都把两个方向恢复成横排并返回 false，绝不留下
// 半套方向（那会让建 layout 报 DWRITE_E_FLOWDIRECTIONCONFLICTS）。
inline void ResetToHorizontal(IDWriteTextFormat* format) {
  if (format == nullptr) return;
  format->SetReadingDirection(DWRITE_READING_DIRECTION_LEFT_TO_RIGHT);
  format->SetFlowDirection(DWRITE_FLOW_DIRECTION_TOP_TO_BOTTOM);
}

inline bool ApplyDirection(IDWriteTextFormat* format) {
  if (format == nullptr) return false;
  if (SUCCEEDED(format->SetReadingDirection(
          DWRITE_READING_DIRECTION_TOP_TO_BOTTOM)) &&
      SUCCEEDED(
          format->SetFlowDirection(DWRITE_FLOW_DIRECTION_RIGHT_TO_LEFT))) {
    return true;
  }
  ResetToHorizontal(format);
  return false;
}

// 注音那条留白在基准字行盒 |box| 里的位置（layout 局部坐标）。SetLineSpacing 把
// 行盒加高 |lane|、基线同样后移 |lane|，多出来的空间落在行进方向的**起边**：横排是
// 行的上方，竖排（列从右往左）是列的右侧——正是日文竖排注音的位置。
inline D2D1_RECT_F RubyLane(const DWRITE_HIT_TEST_METRICS& box, bool vertical,
                            float lane) {
  const float right = box.left + box.width;
  const float bottom = box.top + box.height;
  return vertical ? D2D1::RectF(right - lane, box.top, right, bottom)
                  : D2D1::RectF(box.left, box.top, right, box.top + lane);
}

// 注音沿阅读方向的长度 |ruby_extent| 可以比它底下的字长。把留白 |lane| 居中放宽到
// 放得下注音，再整条挪进正文区 [|begin|, |end|]（layout 局部坐标，横排是左右、竖排
// 是上下）；比正文区还长时从起边开始放。
inline D2D1_RECT_F FitRubyLane(D2D1_RECT_F lane, bool vertical,
                               float ruby_extent, float begin, float end) {
  float& lo = vertical ? lane.top : lane.left;
  float& hi = vertical ? lane.bottom : lane.right;
  const float length = std::max(hi - lo, std::ceil(ruby_extent));
  const float centered = (lo + hi - length) * 0.5f;
  lo = std::max(begin, std::min(centered, end - length));
  hi = lo + length;
  return lane;
}

}  // namespace fushi::lyric_vertical_text

#endif  // RUNNER_LYRIC_VERTICAL_TEXT_H_
