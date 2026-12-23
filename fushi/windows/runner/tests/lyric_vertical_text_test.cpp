#undef NDEBUG

// 台词窗竖排（vertical-rl）的几何，在真实 DirectWrite / Direct2D 上验：换列方向与
// 命中、标点的竖排字形与避头、字距、注音那条留白（列右侧）不压正文。

#include "../lyric_vertical_text.h"

#include <dwrite_1.h>
#include <windows.h>
#include <wrl/client.h>

#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <iostream>
#include <string>
#include <vector>

namespace {
namespace vertical = fushi::lyric_vertical_text;
using Microsoft::WRL::ComPtr;

constexpr float kFontPx = 40.0f;
constexpr float kRubyPx = kFontPx * 0.45f;
constexpr float kLane = kRubyPx * 1.25f;
constexpr int kCanvas = 480;

ComPtr<IDWriteFactory> g_factory;

ComPtr<IDWriteTextFormat> MakeFormat(float size) {
  ComPtr<IDWriteTextFormat> format;
  assert(SUCCEEDED(g_factory->CreateTextFormat(
      L"Yu Gothic", nullptr, DWRITE_FONT_WEIGHT_NORMAL,
      DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, L"",
      format.GetAddressOf())));
  assert(vertical::ApplyDirection(format.Get()));
  return format;
}

ComPtr<IDWriteTextLayout> MakeLayout(const std::wstring& text, float height) {
  auto format = MakeFormat(kFontPx);
  format->SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP);
  ComPtr<IDWriteTextLayout> layout;
  assert(SUCCEEDED(g_factory->CreateTextLayout(
      text.c_str(), static_cast<UINT32>(text.size()), format.Get(),
      static_cast<float>(kCanvas), height, layout.GetAddressOf())));
  return layout;
}

std::vector<DWRITE_LINE_METRICS> Lines(IDWriteTextLayout* layout) {
  UINT32 count = 0;
  layout->GetLineMetrics(nullptr, 0, &count);
  std::vector<DWRITE_LINE_METRICS> lines(count);
  assert(SUCCEEDED(layout->GetLineMetrics(lines.data(), count, &count)));
  return lines;
}

DWRITE_HIT_TEST_METRICS Box(IDWriteTextLayout* layout, UINT32 position) {
  DWRITE_HIT_TEST_METRICS m = {};
  UINT32 count = 0;
  assert(SUCCEEDED(layout->HitTestTextRange(position, 1, 0, 0, &m, 1, &count)));
  return m;
}

// 与台词窗同一种行距写法：行盒与基线都后移 lane，留白落在起边。
void ReserveLane(IDWriteTextLayout* layout, float lane) {
  const DWRITE_LINE_METRICS first = Lines(layout)[0];
  assert(SUCCEEDED(layout->SetLineSpacing(DWRITE_LINE_SPACING_METHOD_UNIFORM,
                                          first.height + lane,
                                          first.baseline + lane)));
}

// 一块 DIB 上的 D2D 画布（与台词窗同一种 DC render target），画黑底白字后读墨迹。
class Canvas {
 public:
  Canvas() {
    dc_ = CreateCompatibleDC(nullptr);
    BITMAPINFO info = {};
    info.bmiHeader.biSize = sizeof(info.bmiHeader);
    info.bmiHeader.biWidth = kCanvas;
    info.bmiHeader.biHeight = -kCanvas;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    void* bits = nullptr;
    bitmap_ = CreateDIBSection(dc_, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    assert(bitmap_ != nullptr);
    pixels_ = static_cast<uint32_t*>(bits);
    old_ = SelectObject(dc_, bitmap_);
    ComPtr<ID2D1Factory> d2d;
    assert(SUCCEEDED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED,
                                       d2d.GetAddressOf())));
    const auto props = D2D1::RenderTargetProperties(
        D2D1_RENDER_TARGET_TYPE_DEFAULT,
        D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,
                          D2D1_ALPHA_MODE_PREMULTIPLIED),
        96.0f, 96.0f);
    assert(SUCCEEDED(d2d->CreateDCRenderTarget(&props, target_.GetAddressOf())));
    const RECT rect = {0, 0, kCanvas, kCanvas};
    assert(SUCCEEDED(target_->BindDC(dc_, &rect)));
    target_->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    assert(SUCCEEDED(target_->CreateSolidColorBrush(
        D2D1::ColorF(D2D1::ColorF::White), brush_.GetAddressOf())));
  }
  ~Canvas() {
    target_.Reset();
    SelectObject(dc_, old_);
    DeleteObject(bitmap_);
    DeleteDC(dc_);
  }
  Canvas(const Canvas&) = delete;
  Canvas& operator=(const Canvas&) = delete;

  void Begin() {
    target_->BeginDraw();
    target_->Clear(D2D1::ColorF(D2D1::ColorF::Black));
  }
  void End() {
    assert(SUCCEEDED(target_->EndDraw()));
    GdiFlush();
  }
  ID2D1DCRenderTarget* target() { return target_.Get(); }
  ID2D1SolidColorBrush* brush() { return brush_.Get(); }

  bool Ink(int x, int y) const {
    return (pixels_[y * kCanvas + x] & 0xFF) > 64;
  }
  // |area| 里墨迹的外接矩形；没有墨迹时 right < left。
  D2D1_RECT_F InkBounds(const D2D1_RECT_F& area) const {
    D2D1_RECT_F out = D2D1::RectF(1e9f, 1e9f, -1.0f, -1.0f);
    for (int y = std::max(0, static_cast<int>(area.top));
         y < std::min(kCanvas, static_cast<int>(area.bottom)); ++y) {
      for (int x = std::max(0, static_cast<int>(area.left));
           x < std::min(kCanvas, static_cast<int>(area.right)); ++x) {
        if (!Ink(x, y)) continue;
        out.left = std::min(out.left, static_cast<float>(x));
        out.top = std::min(out.top, static_cast<float>(y));
        out.right = std::max(out.right, static_cast<float>(x + 1));
        out.bottom = std::max(out.bottom, static_cast<float>(y + 1));
      }
    }
    return out;
  }

 private:
  HDC dc_ = nullptr;
  HBITMAP bitmap_ = nullptr;
  HGDIOBJ old_ = nullptr;
  uint32_t* pixels_ = nullptr;
  ComPtr<ID2D1DCRenderTarget> target_;
  ComPtr<ID2D1SolidColorBrush> brush_;
};
}  // namespace

int main() {
  assert(SUCCEEDED(DWriteCreateFactory(
      DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
      reinterpret_cast<IUnknown**>(g_factory.GetAddressOf()))));
  int cases = 0;
  const float advance = Box(MakeLayout(L"国", 400.0f).Get(), 0).height;
  assert(advance > 1.0f);

  // 换列：第一列贴右沿，后面的列依次往左；每个字的中心命中的就是它自己。
  {
    const std::wstring text(25, L'国');
    auto layout = MakeLayout(text, advance * 10.5f);
    const auto lines = Lines(layout.Get());
    assert(lines.size() == 3);
    assert(lines[0].length == 10 && lines[1].length == 10);
    assert(Box(layout.Get(), 10).left < Box(layout.Get(), 0).left);
    assert(Box(layout.Get(), 20).left < Box(layout.Get(), 10).left);
    const DWRITE_HIT_TEST_METRICS first = Box(layout.Get(), 0);
    assert(std::fabs(first.left + first.width - kCanvas) < 0.5f);
    for (UINT32 i = 0; i < text.size(); ++i) {
      const DWRITE_HIT_TEST_METRICS box = Box(layout.Get(), i);
      BOOL trailing = FALSE;
      BOOL inside = FALSE;
      DWRITE_HIT_TEST_METRICS hit = {};
      assert(SUCCEEDED(layout->HitTestPoint(box.left + box.width / 2.0f,
                                            box.top + box.height / 2.0f,
                                            &trailing, &inside, &hit)));
      assert(inside && hit.textPosition == i);
    }
    ++cases;
  }

  // 避头：刚好轮到句号起新列时，它不落在列首。
  {
    auto layout = MakeLayout(std::wstring(10, L'国') + L"。国", advance * 10.5f);
    const auto lines = Lines(layout.Get());
    assert(lines.size() == 2);
    assert(lines[0].length != 10);
    ++cases;
  }

  // 标点用竖排字形：「、」「。」的墨迹在字格的右上，不是横排的左下；「ー」是竖的。
  {
    Canvas canvas;
    for (const wchar_t* mark : {L"、", L"。"}) {
      auto layout = MakeLayout(mark, 400.0f);
      const DWRITE_HIT_TEST_METRICS box = Box(layout.Get(), 0);
      canvas.Begin();
      canvas.target()->DrawTextLayout(D2D1::Point2F(0, 0), layout.Get(),
                                      canvas.brush());
      canvas.End();
      const D2D1_RECT_F ink = canvas.InkBounds(
          D2D1::RectF(0, 0, static_cast<float>(kCanvas),
                      static_cast<float>(kCanvas)));
      assert(ink.right > ink.left);
      assert(ink.left > box.left + box.width / 2.0f);
      assert(ink.bottom < box.top + box.height / 2.0f);
    }
    auto dash = MakeLayout(L"ー", 400.0f);
    canvas.Begin();
    canvas.target()->DrawTextLayout(D2D1::Point2F(0, 0), dash.Get(),
                                    canvas.brush());
    canvas.End();
    const D2D1_RECT_F ink = canvas.InkBounds(D2D1::RectF(
        0, 0, static_cast<float>(kCanvas), static_cast<float>(kCanvas)));
    assert(ink.bottom - ink.top > 2.0f * (ink.right - ink.left));
    ++cases;
  }

  // 字距沿阅读方向（向下）加，不改列宽。
  {
    const std::wstring text = L"国国国";
    auto layout = MakeLayout(text, 400.0f);
    const float width = Box(layout.Get(), 0).width;
    ComPtr<IDWriteTextLayout1> layout1;
    assert(SUCCEEDED(layout.As(&layout1)));
    layout1->SetCharacterSpacing(0.0f, 6.0f, 0.0f, {0, 3});
    assert(std::fabs(Box(layout.Get(), 1).top - Box(layout.Get(), 0).top -
                     advance - 6.0f) < 0.05f);
    assert(std::fabs(Box(layout.Get(), 0).width - width) < 0.05f);
    ++cases;
  }

  // 注音：留白在列右侧，断列不变；正文墨迹不进留白，注音墨迹不出留白。
  {
    const std::wstring text(6, L'国');
    const float height = advance * 3.5f;
    auto layout = MakeLayout(text, height);
    const auto before = Lines(layout.Get());
    ReserveLane(layout.Get(), kLane);
    const auto after = Lines(layout.Get());
    assert(before.size() == after.size());
    for (size_t i = 0; i < before.size(); ++i) {
      assert(before[i].length == after[i].length);
    }
    Canvas canvas;
    canvas.Begin();
    canvas.target()->DrawTextLayout(D2D1::Point2F(0, 0), layout.Get(),
                                    canvas.brush());
    canvas.End();
    for (UINT32 i = 0; i < text.size(); ++i) {
      const D2D1_RECT_F lane =
          vertical::RubyLane(Box(layout.Get(), i), true, kLane);
      const D2D1_RECT_F ink = canvas.InkBounds(lane);
      assert(ink.right < ink.left);
    }

    const DWRITE_HIT_TEST_METRICS box = Box(layout.Get(), 0);
    const D2D1_RECT_F lane = vertical::RubyLane(box, true, kLane);
    auto ruby = MakeFormat(kRubyPx);
    ruby->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
    ruby->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
    ruby->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
    canvas.Begin();
    canvas.target()->DrawTextW(L"くに", 2, ruby.Get(), lane, canvas.brush());
    canvas.End();
    const D2D1_RECT_F ink = canvas.InkBounds(D2D1::RectF(
        0, 0, static_cast<float>(kCanvas), static_cast<float>(kCanvas)));
    assert(ink.right > ink.left);
    assert(ink.left >= lane.left - 1.0f && ink.right <= lane.right + 1.0f);
    // 两个假名上下排，不是横着并排。
    assert(ink.bottom - ink.top > ink.right - ink.left);
    ++cases;
  }

  // 注音比字长：居中放宽；在行首 / 行尾整条挪回正文区；比正文区还长时从起边放。
  {
    const auto fit = [](float lo, float hi, float extent) {
      const D2D1_RECT_F h = vertical::FitRubyLane(
          D2D1::RectF(lo, 5.0f, hi, 9.0f), false, extent, 0.0f, 200.0f);
      const D2D1_RECT_F v = vertical::FitRubyLane(
          D2D1::RectF(5.0f, lo, 9.0f, hi), true, extent, 0.0f, 200.0f);
      assert(h.top == 5.0f && h.bottom == 9.0f);
      assert(v.left == 5.0f && v.right == 9.0f);
      assert(h.left == v.top && h.right == v.bottom);
      return h;
    };
    D2D1_RECT_F r = fit(80.0f, 120.0f, 20.0f);
    assert(r.left == 80.0f && r.right == 120.0f);
    r = fit(80.0f, 120.0f, 60.0f);
    assert(r.left == 70.0f && r.right == 130.0f);
    r = fit(0.0f, 40.0f, 100.0f);
    assert(r.left == 0.0f && r.right == 100.0f);
    r = fit(160.0f, 200.0f, 100.0f);
    assert(r.left == 100.0f && r.right == 200.0f);
    r = fit(80.0f, 120.0f, 300.0f);
    assert(r.left == 0.0f && r.right == 300.0f);
    ++cases;
  }

  // 横排的留白仍在字的上方；失败回退把方向恢复成横排默认值。
  {
    DWRITE_HIT_TEST_METRICS box = {};
    box.left = 10.0f;
    box.top = 20.0f;
    box.width = 40.0f;
    box.height = 60.0f;
    const D2D1_RECT_F lane = vertical::RubyLane(box, false, 12.0f);
    assert(lane.left == 10.0f && lane.right == 50.0f);
    assert(lane.top == 20.0f && lane.bottom == 32.0f);
    auto format = MakeFormat(kFontPx);
    vertical::ResetToHorizontal(format.Get());
    assert(format->GetReadingDirection() ==
           DWRITE_READING_DIRECTION_LEFT_TO_RIGHT);
    assert(format->GetFlowDirection() == DWRITE_FLOW_DIRECTION_TOP_TO_BOTTOM);
    assert(!vertical::ApplyDirection(nullptr));
    ++cases;
  }

  std::cout << "lyric_vertical_text_test: " << cases << " cases passed\n";
  return 0;
}
