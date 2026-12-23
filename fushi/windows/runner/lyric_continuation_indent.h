#ifndef RUNNER_LYRIC_CONTINUATION_INDENT_H_
#define RUNNER_LYRIC_CONTINUATION_INDENT_H_

// 台词窗的「续行缩进」（拍板台 OX0GaMWn7M-ask1 方案 a）：同一段台词自动折出来的
// 第二行起整体相对第一行右移 indent_px（负值 = 第一行相对续行右移，即续行比第一行
// 靠左）。用台词窗盖住游戏原字幕时，很多游戏把续行缩进一个字（「 开头的台词让续行
// 对齐到引号里面），窗里第二行原本贴着左沿，必然对不上。
//
// DirectWrite 没有悬挂缩进 / 首行缩进。这里不另起断行器、也不往文本里插占位字符，
// 而是给需要缩进的那一行的**首字**加 leading spacing（IDWriteTextLayout1::
// SetCharacterSpacing）：
//   * 文本一个 code unit 都不变，CharIndexAt / 高亮 / 注音 / 当前句 dim 共用的
//     UTF-16 下标契约原样成立；
//   * 行几何全部仍由同一份 IDWriteTextLayout 给出，断行、滚动、竖排、注音定位都
//     自动跟着缩进后的行走，不存在两套排版各说各话。
//
// 正缩进逐行推进：第 k 行从哪个字开始只取决于第 0..k-1 行的内容，给第 k 行首字加
// 宽不会改变它自己的起点（它本来就放不进上一行），只可能让第 k 行在更早处折行，
// 所以每加一行就重新读一次行信息、再处理下一行，结果与真正的悬挂缩进逐字一致。
// 负缩进等价于「段首行缩进 |indent|」：段首由硬换行决定，与折行无关，一次加完。
//
// 「续行」只指同一段里自动折出来的行；硬换行开始的新段的第一行不缩进（与 CSS
// hanging indent 同义：有声书多句上下文、台词里自带的换行都是新段落）。
//
// leading spacing 落在首字的字元里，所以 HitTestTextRange 回来的首字矩形会把缩进
// 那一截一起算进去；画高亮框 / 注音时用 TrimLeading() 把那一截切掉，框才贴着字；
// 点字命中（CharIndexAt）走 HitTestChar()，点在缩进空白里不算点在字上。

#include <dwrite_1.h>
#include <windows.h>
#include <wrl/client.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <vector>

namespace fushi::lyric_continuation_indent {

// 被加了 leading spacing 的一个字：文本下标 + 加了多少（物理 px，>0）。
struct IndentedPosition {
  UINT32 position = 0;
  float leading = 0.0f;
};

namespace detail {

inline std::vector<DWRITE_LINE_METRICS> ReadLines(IDWriteTextLayout* layout) {
  UINT32 count = 0;
  layout->GetLineMetrics(nullptr, 0, &count);
  std::vector<DWRITE_LINE_METRICS> lines(count);
  if (count == 0 ||
      FAILED(layout->GetLineMetrics(lines.data(), count, &count))) {
    return {};
  }
  lines.resize(count);
  return lines;
}

// 第 index 行有没有可缩进的字（不是只剩换行符的空行）。
inline bool LineHasText(const DWRITE_LINE_METRICS& line) {
  return line.length > line.newlineLength;
}

}  // namespace detail

// 在 |layout| 上施加续行缩进。|trailing_spacing| 是调用方已经对全文施加的字距
// （SetCharacterSpacing 的 trailing 参数）：被缩进的字要保留它，不然那一个字的
// 字距会被这次设置覆盖掉。|indent_px| == 0、layout 不支持 IDWriteTextLayout1 时
// 什么都不做、返回空表（排版逐像素不变）。
//
// 可选参数（向后兼容 4 参调用方）：
//   * |text|：UTF-16 源文本，用于识别代理对（高代理 + 低代理 → range length 2），
//     避免把 CJK 扩展 B / Emoji 拆成半个码点；
//   * |max_extent| / |min_remaining_px|：钳制 |indent_px| 不超过
//     max(0, max_extent - min_remaining_px)，窄窗下至少给正文留出可读宽度。
inline std::vector<IndentedPosition> Apply(IDWriteTextLayout* layout,
                                           UINT32 text_length,
                                           float indent_px,
                                           float trailing_spacing,
                                           const wchar_t* text = nullptr,
                                           float max_extent = 0.0f,
                                           float min_remaining_px = 0.0f) {
  std::vector<IndentedPosition> applied;
  if (layout == nullptr || text_length == 0 || indent_px == 0.0f) {
    return applied;
  }
  const bool vertical =
      layout->GetReadingDirection() == DWRITE_READING_DIRECTION_TOP_TO_BOTTOM;
  const float layout_extent =
      max_extent > 0.0f
          ? max_extent
          : (vertical ? layout->GetMaxHeight() : layout->GetMaxWidth());
  if (std::isfinite(layout_extent) && layout_extent > 0.0f) {
    const float reserve = min_remaining_px > 0.0f
                              ? min_remaining_px
                              : std::min(layout_extent * 0.25f, 24.0f);
    const float max_indent = std::max(0.0f, layout_extent - reserve);
    if (indent_px > 0.0f) {
      indent_px = std::min(indent_px, max_indent);
    } else {
      indent_px = -std::min(-indent_px, max_indent);
    }
    if (indent_px == 0.0f) {
      return applied;
    }
  }
  Microsoft::WRL::ComPtr<IDWriteTextLayout1> layout1;
  if (FAILED(layout->QueryInterface(IID_PPV_ARGS(layout1.GetAddressOf())))) {
    return applied;
  }
  auto range_length_at = [&](UINT32 position) -> UINT32 {
    if (text != nullptr && position + 1 < text_length &&
        text[position] >= 0xD800 && text[position] <= 0xDBFF &&
        text[position + 1] >= 0xDC00 && text[position + 1] <= 0xDFFF) {
      return 2;
    }
    return 1;
  };
  auto indent_at = [&](UINT32 position, float leading) -> bool {
    const DWRITE_TEXT_RANGE range = {position, range_length_at(position)};
    if (FAILED(layout1->SetCharacterSpacing(leading, trailing_spacing, 0.0f,
                                            range))) {
      return false;
    }
    applied.push_back({position, leading});
    return true;
  };

  std::vector<DWRITE_LINE_METRICS> lines = detail::ReadLines(layout);
  if (indent_px < 0.0f) {
    // 负缩进 = 每段第一行右移 |indent_px|。段首只由硬换行决定，与折行无关。
    const float leading = -indent_px;
    UINT32 start = 0;
    for (size_t k = 0; k < lines.size() && start < text_length; ++k) {
      const bool paragraph_start = k == 0 || lines[k - 1].newlineLength > 0;
      if (paragraph_start && detail::LineHasText(lines[k])) {
        indent_at(start, leading);
      }
      start += lines[k].length;
    }
    return applied;
  }

  // 正缩进：逐行推进，每缩进一行就重读行信息；每轮从最新 lines[0..k-1] 重新累加
  // start，避免重排后增量累加产生偏移。
  for (size_t k = 1; k < lines.size(); ++k) {
    UINT32 start = 0;
    for (size_t j = 0; j < k; ++j) {
      start += lines[j].length;
    }
    if (start >= text_length) break;
    if (lines[k - 1].newlineLength == 0 && detail::LineHasText(lines[k])) {
      if (!indent_at(start, indent_px)) break;
      lines = detail::ReadLines(layout);
    }
  }
  return applied;
}

// 「一个字宽」的物理 px：|format| 下全角空格 U+3000 沿阅读方向的步进（横排取宽、
// 竖排取高）。游戏给续行缩进用的就是全角空格，而且它在比例字体（Yu Gothic UI 的
// 假名只有 0.84em）里也是 1em 档的全角步进，所以拿它当单位，「缩进 1 字」才与
// 窗里的一个全角字对齐。量不出来时返回 0，由调用方退回字号。
inline float FullWidthAdvance(IDWriteFactory* factory,
                              IDWriteTextFormat* format, bool vertical) {
  if (factory == nullptr || format == nullptr) return 0.0f;
  static constexpr wchar_t kIdeographicSpace[] = L"　";
  Microsoft::WRL::ComPtr<IDWriteTextLayout> probe;
  if (FAILED(factory->CreateTextLayout(kIdeographicSpace, 1, format, 100000.0f,
                                       100000.0f, probe.GetAddressOf()))) {
    return 0.0f;
  }
  DWRITE_HIT_TEST_METRICS m = {};
  UINT32 count = 0;
  if (FAILED(probe->HitTestTextRange(0, 1, 0, 0, &m, 1, &count)) ||
      count == 0) {
    return 0.0f;
  }
  return vertical ? m.height : m.width;
}

// 首字矩形里扣掉缩进那一截：|metrics| 的起点正好是被缩进的字时，把矩形的起边沿
// 阅读方向推进 leading（横排推 left、竖排推 top），宽 / 高同步减掉。
inline void TrimLeading(const std::vector<IndentedPosition>& indented,
                        bool vertical, DWRITE_HIT_TEST_METRICS* metrics) {
  if (metrics == nullptr) return;
  for (const IndentedPosition& entry : indented) {
    if (entry.position != metrics->textPosition) continue;
    if (vertical) {
      const float cut = entry.leading < metrics->height ? entry.leading
                                                        : metrics->height;
      metrics->top += cut;
      metrics->height -= cut;
    } else {
      const float cut =
          entry.leading < metrics->width ? entry.leading : metrics->width;
      metrics->left += cut;
      metrics->width -= cut;
    }
    return;
  }
}

// 点字命中（CharIndexAt 横排 / 竖排两条路径共用）：|x|、|y| 是 layout 局部坐标。
// HitTestPoint 把缩进留出的空白算进续行首字的字元（leading spacing 属于那个字），
// 不切掉的话点空白会查到行首字、点击也不再穿给游戏，查词卡还锚在含空白的框上。
// 这里与高亮框 / 注音用同一个 TrimLeading：点在被切掉的那一截里 = 没点在字上，
// 返回 false；命中时 |out| 拿到的是切过的字框。
inline bool HitTestChar(IDWriteTextLayout* layout,
                        const std::vector<IndentedPosition>& indented,
                        bool vertical, float x, float y,
                        DWRITE_HIT_TEST_METRICS* out) {
  if (layout == nullptr) return false;
  BOOL is_trailing = FALSE;
  BOOL is_inside = FALSE;
  DWRITE_HIT_TEST_METRICS metrics = {};
  if (FAILED(layout->HitTestPoint(x, y, &is_trailing, &is_inside, &metrics)) ||
      !is_inside) {
    return false;
  }
  TrimLeading(indented, vertical, &metrics);
  if (vertical ? y < metrics.top : x < metrics.left) return false;
  if (out != nullptr) *out = metrics;
  return true;
}

}  // namespace fushi::lyric_continuation_indent

#endif  // RUNNER_LYRIC_CONTINUATION_INDENT_H_
