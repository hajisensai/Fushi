#undef NDEBUG

#include "../lyric_continuation_indent.h"

#include <cassert>
#include <cmath>
#include <iostream>
#include <string>
#include <vector>

namespace {
namespace indent = fushi::lyric_continuation_indent;
using Microsoft::WRL::ComPtr;

constexpr float kFontPx = 20.0f;
constexpr float kEps = 0.01f;

bool Near(float a, float b) { return std::fabs(a - b) < kEps; }

ComPtr<IDWriteTextLayout> MakeLayout(IDWriteFactory* factory,
                                     const std::wstring& text, float width,
                                     bool vertical = false) {
  ComPtr<IDWriteTextFormat> format;
  assert(SUCCEEDED(factory->CreateTextFormat(
      L"Yu Gothic UI", nullptr, DWRITE_FONT_WEIGHT_NORMAL,
      DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, kFontPx, L"",
      format.GetAddressOf())));
  format->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING);
  format->SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP);
  if (vertical) {
    assert(SUCCEEDED(
        format->SetReadingDirection(DWRITE_READING_DIRECTION_TOP_TO_BOTTOM)));
    assert(SUCCEEDED(
        format->SetFlowDirection(DWRITE_FLOW_DIRECTION_RIGHT_TO_LEFT)));
  }
  ComPtr<IDWriteTextLayout> layout;
  assert(SUCCEEDED(factory->CreateTextLayout(
      text.c_str(), static_cast<UINT32>(text.size()), format.Get(),
      vertical ? 1000.0f : width, vertical ? width : 1000.0f,
      layout.GetAddressOf())));
  return layout;
}

std::vector<DWRITE_LINE_METRICS> Lines(IDWriteTextLayout* layout) {
  return indent::detail::ReadLines(layout);
}

// 每行第一个字（下标）的字形起边：横排取 x、竖排取 y（矩形已扣掉缩进）。
std::vector<float> LineStarts(IDWriteTextLayout* layout,
                              const std::vector<indent::IndentedPosition>& applied,
                              bool vertical = false) {
  std::vector<float> starts;
  UINT32 position = 0;
  for (const DWRITE_LINE_METRICS& line : Lines(layout)) {
    DWRITE_HIT_TEST_METRICS m = {};
    UINT32 count = 0;
    assert(SUCCEEDED(layout->HitTestTextRange(position, 1, 0, 0, &m, 1,
                                              &count)));
    indent::TrimLeading(applied, vertical, &m);
    starts.push_back(vertical ? m.top : m.left);
    position += line.length;
  }
  return starts;
}

std::vector<UINT32> LineLengths(IDWriteTextLayout* layout) {
  std::vector<UINT32> lengths;
  for (const DWRITE_LINE_METRICS& line : Lines(layout)) {
    lengths.push_back(line.length);
  }
  return lengths;
}
}  // namespace

int main() {
  ComPtr<IDWriteFactory> factory;
  assert(SUCCEEDED(DWriteCreateFactory(
      DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
      reinterpret_cast<IUnknown**>(factory.GetAddressOf()))));
  int cases = 0;

  // 先量一个字的步进（与字体无关：UI 字体的假名不一定正好 1em），再按「一行
  // 10 个字、留半字余量」定宽：25 个字折成 10 / 10 / 5。
  const std::wstring text(25, L'あ');
  float advance = 0.0f;
  {
    auto probe = MakeLayout(factory.Get(), text, 10000.0f);
    DWRITE_HIT_TEST_METRICS m = {};
    UINT32 count = 0;
    assert(SUCCEEDED(probe->HitTestTextRange(0, 1, 0, 0, &m, 1, &count)));
    advance = m.width;
    assert(advance > 1.0f);
  }
  const float width = advance * 10.5f;
  // 缩进取一个字的步进：续行恰好少放一个字。
  const float one_char = advance;

  // 0 缩进：不碰排版，返回空表。
  {
    auto layout = MakeLayout(factory.Get(), text, width);
    const auto before = LineLengths(layout.Get());
    const auto applied =
        indent::Apply(layout.Get(), static_cast<UINT32>(text.size()), 0.0f,
                      0.0f);
    assert(applied.empty());
    assert(LineLengths(layout.Get()) == before);
    ++cases;
  }

  // 正缩进 1 字：第一行仍 10 字、贴左沿；续行首字起边在 1 字处，且每行少放一个
  // 字（与游戏「续行缩进一个字」的悬挂缩进逐字一致）。
  {
    auto layout = MakeLayout(factory.Get(), text, width);
    const auto applied = indent::Apply(
        layout.Get(), static_cast<UINT32>(text.size()), one_char, 0.0f);
    const auto lengths = LineLengths(layout.Get());
    assert((lengths == std::vector<UINT32>{10, 9, 6}));
    assert(applied.size() == 2);
    assert(applied[0].position == 10 && applied[1].position == 19);
    const auto starts = LineStarts(layout.Get(), applied);
    assert(Near(starts[0], 0.0f));
    assert(Near(starts[1], one_char));
    assert(Near(starts[2], one_char));
    // 扣掉缩进后的首字框宽 = 一个字宽（高亮 / 注音不会把缩进那截画进去）。
    DWRITE_HIT_TEST_METRICS m = {};
    UINT32 count = 0;
    assert(SUCCEEDED(layout->HitTestTextRange(10, 1, 0, 0, &m, 1, &count)));
    indent::TrimLeading(applied, false, &m);
    assert(Near(m.width, advance));
    // 点字命中：缩进留出的空白不算字（点击穿给游戏、不查行首字）；点在字上命中
    // 行首字，回来的字框已切掉缩进那一截（查词卡锚在字上）。
    const float line1_y = m.top + m.height / 2.0f;
    DWRITE_HIT_TEST_METRICS hit = {};
    assert(!indent::HitTestChar(layout.Get(), applied, false, one_char / 2.0f,
                                line1_y, &hit));
    assert(indent::HitTestChar(layout.Get(), applied, false,
                               one_char + advance / 2.0f, line1_y, &hit));
    assert(hit.textPosition == 10);
    assert(Near(hit.left, one_char) && Near(hit.width, advance));
    // 没缩进的第一行：行首字照常命中。
    assert(indent::HitTestChar(layout.Get(), applied, false, advance / 2.0f,
                               line1_y - m.height, &hit));
    assert(hit.textPosition == 0);
    ++cases;
  }

  // 被缩进的字保留调用方的字距（trailing spacing）：续行第二个字的起边 = 缩进 +
  // 一个字宽 + 字距。
  {
    const float spacing = 2.0f;
    auto layout = MakeLayout(factory.Get(), text, width * 2);
    ComPtr<IDWriteTextLayout1> layout1;
    assert(SUCCEEDED(layout.As(&layout1)));
    layout1->SetCharacterSpacing(0.0f, spacing, 0.0f,
                                 {0, static_cast<UINT32>(text.size())});
    const auto applied = indent::Apply(
        layout.Get(), static_cast<UINT32>(text.size()), one_char, spacing);
    assert(!applied.empty());
    const UINT32 first = applied[0].position;
    DWRITE_HIT_TEST_METRICS m = {};
    UINT32 count = 0;
    assert(SUCCEEDED(
        layout->HitTestTextRange(first + 1, 1, 0, 0, &m, 1, &count)));
    assert(Near(m.left, one_char + advance + spacing));
    ++cases;
  }

  // 硬换行开始的新段第一行不缩进；同段折出来的行才缩进。
  {
    const std::wstring para =
        std::wstring(15, L'あ') + L"\n" + std::wstring(5, L'い');
    auto layout = MakeLayout(factory.Get(), para, width);
    const auto applied = indent::Apply(
        layout.Get(), static_cast<UINT32>(para.size()), one_char, 0.0f);
    assert(applied.size() == 1);
    assert(applied[0].position == 10);
    const auto starts = LineStarts(layout.Get(), applied);
    assert(starts.size() == 3);
    assert(Near(starts[0], 0.0f));
    assert(Near(starts[1], one_char));
    assert(Near(starts[2], 0.0f));
    ++cases;
  }

  // 负缩进 = 段首行右移：第一行起边在 1 字处、少放一个字，续行贴左沿。
  {
    auto layout = MakeLayout(factory.Get(), text, width);
    const auto applied = indent::Apply(
        layout.Get(), static_cast<UINT32>(text.size()), -one_char, 0.0f);
    assert(applied.size() == 1 && applied[0].position == 0);
    assert((LineLengths(layout.Get()) == std::vector<UINT32>{9, 10, 6}));
    const auto starts = LineStarts(layout.Get(), applied);
    assert(Near(starts[0], one_char));
    assert(Near(starts[1], 0.0f));
    assert(Near(starts[2], 0.0f));
    ++cases;
  }

  // 竖排：缩进沿阅读方向（向下）。竖排字形的纵向步进与横排步进不一定相同，
  // 单独量。
  {
    float v_advance = 0.0f;
    {
      auto probe =
          MakeLayout(factory.Get(), text, 10000.0f, /*vertical=*/true);
      DWRITE_HIT_TEST_METRICS m = {};
      UINT32 count = 0;
      assert(SUCCEEDED(probe->HitTestTextRange(0, 1, 0, 0, &m, 1, &count)));
      v_advance = m.height;
      assert(v_advance > 1.0f);
    }
    auto layout = MakeLayout(factory.Get(), text, v_advance * 10.5f,
                             /*vertical=*/true);
    const auto applied = indent::Apply(
        layout.Get(), static_cast<UINT32>(text.size()), v_advance, 0.0f);
    assert((LineLengths(layout.Get()) == std::vector<UINT32>{10, 9, 6}));
    const auto starts = LineStarts(layout.Get(), applied, /*vertical=*/true);
    assert(Near(starts[0], 0.0f));
    assert(Near(starts[1], v_advance));
    assert(Near(starts[2], v_advance));
    // 竖排点字命中：缩进沿阅读方向（向下）留出的空白不算字。
    DWRITE_HIT_TEST_METRICS col = {};
    UINT32 col_count = 0;
    assert(SUCCEEDED(layout->HitTestTextRange(10, 1, 0, 0, &col, 1,
                                              &col_count)));
    const float col_x = col.left + col.width / 2.0f;
    DWRITE_HIT_TEST_METRICS hit = {};
    assert(!indent::HitTestChar(layout.Get(), applied, true, col_x,
                                v_advance / 2.0f, &hit));
    assert(indent::HitTestChar(layout.Get(), applied, true, col_x,
                               v_advance * 1.5f, &hit));
    assert(hit.textPosition == 10 && Near(hit.top, v_advance));
    ++cases;
  }

  // 「一个字宽」= 全角空格的步进：正文字体 Yu Gothic 是 1em；界面字体 Yu Gothic UI
  // 的假名被压窄，但全角空格仍是全角档，不随假名变窄。
  {
    for (const wchar_t* family : {L"Yu Gothic", L"Yu Gothic UI"}) {
      ComPtr<IDWriteTextFormat> format;
      assert(SUCCEEDED(factory->CreateTextFormat(
          family, nullptr, DWRITE_FONT_WEIGHT_NORMAL, DWRITE_FONT_STYLE_NORMAL,
          DWRITE_FONT_STRETCH_NORMAL, kFontPx, L"", format.GetAddressOf())));
      assert(Near(indent::FullWidthAdvance(factory.Get(), format.Get(), false),
                  kFontPx));
    }
    assert(indent::FullWidthAdvance(factory.Get(), nullptr, false) == 0.0f);
    ++cases;
  }

  // 只有一行 / 空行不加缩进。
  {
    const std::wstring short_text = L"あい";
    auto layout = MakeLayout(factory.Get(), short_text, width);
    assert(indent::Apply(layout.Get(), 2, one_char, 0.0f).empty());
    ++cases;
  }

  // 窄窗下大缩进会被钳制到 max(0, max_extent - min_remaining_px)，不把续行推出右缘。
  {
    const float narrow = one_char * 4.5f;
    auto layout = MakeLayout(factory.Get(), text, narrow);
    const auto applied = indent::Apply(
        layout.Get(), static_cast<UINT32>(text.size()),
        /*indent_px=*/narrow * 2.0f, 0.0f, text.c_str(), narrow, one_char * 2.0f);
    assert(!applied.empty());
    const float expected_max = narrow - one_char * 2.0f;
    for (const indent::IndentedPosition& entry : applied) {
      assert(entry.leading <= expected_max + kEps);
    }
    ++cases;
  }

  // UTF-16 代理对（CJK 扩展 B / Emoji）位于续行首时不拆半码点。
  {
    std::wstring surrogate_text(10, L'あ');
    surrogate_text.push_back(static_cast<wchar_t>(0xD840));
    surrogate_text.push_back(static_cast<wchar_t>(0xDC0B));
    surrogate_text += std::wstring(6, L'あ');
    auto layout = MakeLayout(factory.Get(), surrogate_text, width);
    const auto applied = indent::Apply(
        layout.Get(), static_cast<UINT32>(surrogate_text.size()), one_char,
        0.0f, surrogate_text.c_str());
    assert(!applied.empty());
    assert(applied[0].position == 10);
    // 验证缩进落在代理对整体（低代理下标 11 与高代理下标 10 拥有同一前导字距）。
    ComPtr<IDWriteTextLayout1> layout1;
    assert(SUCCEEDED(layout.As(&layout1)));
    float leading_hi = 0.0f, trailing_hi = 0.0f, min_hi = 0.0f;
    float leading_lo = 0.0f, trailing_lo = 0.0f, min_lo = 0.0f;
    assert(SUCCEEDED(
        layout1->GetCharacterSpacing(10, &leading_hi, &trailing_hi, &min_hi)));
    assert(SUCCEEDED(
        layout1->GetCharacterSpacing(11, &leading_lo, &trailing_lo, &min_lo)));
    assert(Near(leading_hi, one_char) && Near(leading_lo, one_char));
    ++cases;
  }

  std::cout << "lyric_continuation_indent_test: " << cases << " cases passed\n";
  return 0;
}
