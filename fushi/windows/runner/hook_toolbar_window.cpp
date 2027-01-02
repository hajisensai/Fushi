#include "hook_toolbar_window.h"

#include "low_level_mouse_hook.h"
#include "overlay_z_order_policy.h"
#include "window_activation_policy.h"

#include <d2d1helper.h>
#include <dwrite_3.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <utility>
#include <vector>

#pragma comment(lib, "d2d1.lib")
#pragma comment(lib, "dwrite.lib")
// TOOLTIPS_CLASS / InitCommonControlsEx / TTM_* —— 工具条槽位悬停提示。
#pragma comment(lib, "comctl32.lib")
// SetWindowTheme：提示气泡关掉视觉样式后 TTM_SETTIPBKCOLOR 才生效（跟随主题色）。
#pragma comment(lib, "uxtheme.lib")
#include <uxtheme.h>

namespace {

constexpr wchar_t kWindowClassName[] = L"FushiHookToolbarWindow";

// A press must travel this far (physical px at 96 DPI, scaled by the owner via
// Layout::button_px staying proportional) before it becomes an owner drag
// rather than a button-miss. Same idea as the body window's kDragThresholdDip.
constexpr float kDragThresholdPx = 6.0f;

// Opacity of the toolbar while the cursor is elsewhere. Unlike the in-body
// toolbar (which is invisible until hovered, because the body itself is a
// visible bar the user can aim at), this window is the ONLY way out of
// pass-through: an invisible escape hatch over a fully transparent overlay is
// an escape hatch the user cannot find. So it stays dimly visible at rest.
constexpr float kRestOpacity = 0.42f;
constexpr float kHoverOpacity = 1.0f;

std::wstring MaterialSymbolsRoundedFontPath() {
  std::wstring module_path(32768, L'\0');
  const DWORD length = GetModuleFileNameW(
      nullptr, module_path.data(), static_cast<DWORD>(module_path.size()));
  if (length == 0 || length >= module_path.size()) {
    return std::wstring();
  }
  module_path.resize(length);
  const size_t separator = module_path.find_last_of(L"\\/");
  if (separator == std::wstring::npos) {
    return std::wstring();
  }
  module_path.resize(separator + 1);
  module_path.append(
      L"data\\flutter_assets\\assets\\fonts\\MaterialSymbolsRounded.ttf");
  return module_path;
}

// ARGB (0xAARRGGBB) -> D2D1_COLOR_F (straight alpha).
D2D1_COLOR_F ColorFromArgb(uint32_t argb) {
  const float a = ((argb >> 24) & 0xFF) / 255.0f;
  const float r = ((argb >> 16) & 0xFF) / 255.0f;
  const float g = ((argb >> 8) & 0xFF) / 255.0f;
  const float b = (argb & 0xFF) / 255.0f;
  return D2D1::ColorF(r, g, b, a);
}

bool SameLayout(const hook_toolbar::Layout& a, const hook_toolbar::Layout& b) {
  return a.rect.left == b.rect.left && a.rect.top == b.rect.top &&
         a.rect.right == b.rect.right && a.rect.bottom == b.rect.bottom &&
         a.owner_origin.x == b.owner_origin.x &&
         a.owner_origin.y == b.owner_origin.y && a.button_px == b.button_px &&
         a.gap_px == b.gap_px && a.margin_px == b.margin_px &&
         a.slot_px == b.slot_px && a.label_px == b.label_px;
}

bool SameStyle(const hook_toolbar::Style& a, const hook_toolbar::Style& b) {
  return a.button_text_color == b.button_text_color &&
         a.button_bg_color == b.button_bg_color &&
         a.active_color == b.active_color && a.bg_color == b.bg_color &&
         a.surface_color == b.surface_color &&
         a.active_bg_color == b.active_bg_color &&
         a.tooltip_bg_color == b.tooltip_bg_color &&
         a.tooltip_text_color == b.tooltip_text_color;
}

bool SameStates(const hook_toolbar::States& a, const hook_toolbar::States& b) {
  return a.replaying == b.replaying && a.recapturing == b.recapturing &&
         a.speaking == b.speaking && a.auto_speak == b.auto_speak &&
         a.playing == b.playing && a.pass_through == b.pass_through &&
         a.locked == b.locked && a.topmost == b.topmost &&
         a.ocr_paused == b.ocr_paused;
}

}  // namespace

namespace hook_toolbar {

int SlotCount(Profile profile) {
  switch (profile) {
    case Profile::kAudiobook:
      return kAudiobookSlotCount;
    case Profile::kGalOcr:
      return kGalOcrSlotCount;
    case Profile::kGalHook:
      break;
  }
  return kGalHookSlotCount;
}

const char* SlotAction(Profile profile, int slot) {
  if (slot < 0 || slot >= SlotCount(profile)) {
    return "";
  }
  switch (profile) {
    case Profile::kAudiobook:
      return kAudiobookSlotActions[slot];
    case Profile::kGalOcr:
      return kGalOcrSlotActions[slot];
    case Profile::kGalHook:
      break;
  }
  return kGalHookSlotActions[slot];
}

bool SlotActive(Profile profile, int slot, const States& states) {
  const char* action = SlotAction(profile, slot);
  if (std::strcmp(action, "replayVoice") == 0) return states.replaying;
  if (std::strcmp(action, "recaptureVoice") == 0) return states.recapturing;
  if (std::strcmp(action, "speakLine") == 0) return states.speaking;
  if (std::strcmp(action, "toggleAutoSpeak") == 0) return states.auto_speak;
  // 「跟随」被关掉才高亮：默认态（跟随中）不上色，只有用户暂停了台词更新时才亮，
  // 否则用户永远在看一颗亮着的灯。
  if (std::strcmp(action, "toggleFollow") == 0) return !states.playing;
  if (std::strcmp(action, "togglePassThrough") == 0) return states.pass_through;
  if (std::strcmp(action, "lock") == 0) return states.locked;
  if (std::strcmp(action, "topmost") == 0) return states.topmost;
  // 与「跟随」同一个规矩：识别被暂停了才亮，默认（识别中）不上色。
  if (std::strcmp(action, "toggleOcrPause") == 0) return states.ocr_paused;
  // playPause 不高亮：它的图标本身就在 play / pause 之间切，再上一层色只会
  // 让「正在播放」和「按钮被激活」两件事混在一起。
  return false;
}

const wchar_t* SlotGlyph(Profile profile, int slot, const States& states) {
  const char* action = SlotAction(profile, slot);
  if (std::strcmp(action, "replayVoice") == 0) return L"\uE042";  // replay
  if (std::strcmp(action, "recaptureVoice") == 0) return L"\uE31D";  // mic
  // volume_up / record_voice_over 不在打包字体的极小子集里：显式空串 = 矢量画法。
  if (std::strcmp(action, "speakLine") == 0) return L"";
  if (std::strcmp(action, "toggleAutoSpeak") == 0) return L"";
  if (std::strcmp(action, "toggleFollow") == 0) {
    return states.playing ? L"\uE034" : L"\uE037";  // pause / play_arrow
  }
  if (std::strcmp(action, "playPause") == 0) {
    return states.playing ? L"\uE034" : L"\uE037";  // pause / play_arrow
  }
  if (std::strcmp(action, "togglePassThrough") == 0) return L"\uE323";  // mouse
  if (std::strcmp(action, "toggleTransparency") == 0) {
    return L"\uE91C";  // opacity
  }
  if (std::strcmp(action, "lock") == 0) {
    return states.locked ? L"\uE899" : L"\uE898";  // lock / lock_open
  }
  if (std::strcmp(action, "openWorkbench") == 0) {
    return L"\uE99B";  // dashboard_customize
  }
  if (std::strcmp(action, "topmost") == 0) return L"\uF10D";   // push_pin
  // content_copy 不在打包字体的极小子集里：显式空串 = 逐槽回退矢量画法。
  if (std::strcmp(action, "copyLine") == 0) return L"";
  if (std::strcmp(action, "close") == 0) return L"\uE5CD";     // close
  // previousCue / nextCue 显式声明「没有字体字形」：打包的字体是 11 个码位的极小
  // 子集（skip_previous U+E045 / skip_next U+E044 不在其中），用字体画出来是豆腐
  // 块。空串 = 告诉调用方「这颗没字形」，由它逐槽回退到 DrawSlotIcon 的矢量画法。
  //
  // 为什么要显式写出来、而不是让它们落到末尾那个 return：末尾的 return 同时也是
  // 「这个 action 我不认识」的出口。两件事共用一个出口，拼错的 action 就会静默
  // 变成一颗空按钮，而不是在守卫里当场暴露。
  if (std::strcmp(action, "previousCue") == 0) return L"";
  if (std::strcmp(action, "nextCue") == 0) return L"";
  // OCR 两颗（document_scanner / crop）同样不在子集里：矢量画法是唯一画法。
  if (std::strcmp(action, "toggleOcrPause") == 0) return L"";
  if (std::strcmp(action, "adjustOcrRegion") == 0) return L"";
  return L"";
}

bool LoadMaterialSymbolsRoundedFontCollection(
    IDWriteFactory* factory, IDWriteFontCollection** collection) {
  if (factory == nullptr || collection == nullptr) {
    return false;
  }
  *collection = nullptr;
  const std::wstring path = MaterialSymbolsRoundedFontPath();
  if (path.empty() ||
      GetFileAttributesW(path.c_str()) == INVALID_FILE_ATTRIBUTES) {
    return false;
  }

  Microsoft::WRL::ComPtr<IDWriteFactory5> factory5;
  Microsoft::WRL::ComPtr<IDWriteFontSetBuilder1> builder;
  Microsoft::WRL::ComPtr<IDWriteFontFile> font_file;
  Microsoft::WRL::ComPtr<IDWriteFontSet> font_set;
  Microsoft::WRL::ComPtr<IDWriteFontCollection1> font_collection;
  if (FAILED(factory->QueryInterface(IID_PPV_ARGS(factory5.GetAddressOf()))) ||
      FAILED(factory5->CreateFontSetBuilder(builder.GetAddressOf())) ||
      FAILED(factory5->CreateFontFileReference(path.c_str(), nullptr,
                                               font_file.GetAddressOf())) ||
      FAILED(builder->AddFontFile(font_file.Get())) ||
      FAILED(builder->CreateFontSet(font_set.GetAddressOf())) ||
      FAILED(factory5->CreateFontCollectionFromFontSet(
          font_set.Get(), font_collection.GetAddressOf()))) {
    return false;
  }
  *collection = font_collection.Detach();
  return true;
}

void DrawSlotIcon(ID2D1RenderTarget* target, ID2D1Factory* factory,
                  Profile profile, int slot, const States& states,
                  const D2D1_RECT_F& bounds, ID2D1Brush* brush) {
  if (target == nullptr || factory == nullptr || brush == nullptr) {
    return;
  }
  const float width = bounds.right - bounds.left;
  const float height = bounds.bottom - bounds.top;
  const float size = std::min(width, height);
  if (size <= 0.0f) {
    return;
  }
  const float ox = bounds.left + (width - size) * 0.5f;
  const float oy = bounds.top + (height - size) * 0.5f;
  const float stroke = std::max(1.0f, size * 0.055f);
  auto point = [ox, oy, size](float x, float y) {
    return D2D1::Point2F(ox + size * x, oy + size * y);
  };
  auto rect = [ox, oy, size](float left, float top, float right, float bottom) {
    return D2D1::RectF(ox + size * left, oy + size * top, ox + size * right,
                       oy + size * bottom);
  };

  D2D1_STROKE_STYLE_PROPERTIES stroke_properties = {};
  stroke_properties.startCap = D2D1_CAP_STYLE_ROUND;
  stroke_properties.endCap = D2D1_CAP_STYLE_ROUND;
  stroke_properties.dashCap = D2D1_CAP_STYLE_ROUND;
  stroke_properties.lineJoin = D2D1_LINE_JOIN_ROUND;
  stroke_properties.miterLimit = 10.0f;
  stroke_properties.dashStyle = D2D1_DASH_STYLE_SOLID;
  Microsoft::WRL::ComPtr<ID2D1StrokeStyle> round_stroke;
  factory->CreateStrokeStyle(&stroke_properties, nullptr, 0,
                             round_stroke.GetAddressOf());

  auto draw_path = [&](ID2D1PathGeometry* geometry) {
    if (geometry != nullptr) {
      target->DrawGeometry(geometry, brush, stroke, round_stroke.Get());
    }
  };

  // 与 SlotActive / SlotGlyph 同一条纪律：先取 action 再分支。槽位下标只是这张表
  // 的位置，两个 profile 的同一下标是两件事，按下标画必然错位。
  const char* action = SlotAction(profile, slot);
  auto is = [action](const char* name) {
    return std::strcmp(action, name) == 0;
  };

  if (is("replayVoice")) {  // Replay captured voice.
    {
      Microsoft::WRL::ComPtr<ID2D1PathGeometry> arc;
      if (SUCCEEDED(factory->CreatePathGeometry(arc.GetAddressOf()))) {
        Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
        if (SUCCEEDED(arc->Open(sink.GetAddressOf()))) {
          sink->BeginFigure(point(0.30f, 0.50f), D2D1_FIGURE_BEGIN_HOLLOW);
          sink->AddArc(D2D1::ArcSegment(
              point(0.50f, 0.28f), D2D1::SizeF(size * 0.22f, size * 0.22f),
              0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL));
          sink->AddArc(D2D1::ArcSegment(
              point(0.72f, 0.50f), D2D1::SizeF(size * 0.22f, size * 0.22f),
              0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL));
          sink->AddArc(D2D1::ArcSegment(
              point(0.50f, 0.72f), D2D1::SizeF(size * 0.22f, size * 0.22f),
              0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL));
          sink->EndFigure(D2D1_FIGURE_END_OPEN);
          sink->Close();
          draw_path(arc.Get());
        }
      }
      target->DrawLine(point(0.30f, 0.50f), point(0.29f, 0.32f), brush, stroke,
                       round_stroke.Get());
      target->DrawLine(point(0.30f, 0.50f), point(0.46f, 0.46f), brush, stroke,
                       round_stroke.Get());
    }
  } else if (is("copyLine")) {  // Two stacked sheets (content_copy).
    target->DrawRoundedRectangle(
        D2D1::RoundedRect(rect(0.38f, 0.30f, 0.72f, 0.74f), size * 0.05f,
                          size * 0.05f),
        brush, stroke, round_stroke.Get());
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> back;
    if (SUCCEEDED(factory->CreatePathGeometry(back.GetAddressOf()))) {
      Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
      if (SUCCEEDED(back->Open(sink.GetAddressOf()))) {
        sink->BeginFigure(point(0.28f, 0.64f), D2D1_FIGURE_BEGIN_HOLLOW);
        sink->AddLine(point(0.28f, 0.24f));
        sink->AddLine(point(0.60f, 0.24f));
        sink->EndFigure(D2D1_FIGURE_END_OPEN);
        sink->Close();
        draw_path(back.Get());
      }
    }
  } else if (is("recaptureVoice")) {  // Microphone, not an ambiguous dot.
    {
      target->DrawRoundedRectangle(
          D2D1::RoundedRect(rect(0.43f, 0.24f, 0.57f, 0.56f), size * 0.07f,
                            size * 0.07f),
          brush, stroke, round_stroke.Get());
      Microsoft::WRL::ComPtr<ID2D1PathGeometry> cradle;
      if (SUCCEEDED(factory->CreatePathGeometry(cradle.GetAddressOf()))) {
        Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
        if (SUCCEEDED(cradle->Open(sink.GetAddressOf()))) {
          sink->BeginFigure(point(0.34f, 0.47f), D2D1_FIGURE_BEGIN_HOLLOW);
          sink->AddBezier(D2D1::BezierSegment(
              point(0.34f, 0.70f), point(0.66f, 0.70f), point(0.66f, 0.47f)));
          sink->EndFigure(D2D1_FIGURE_END_OPEN);
          sink->Close();
          draw_path(cradle.Get());
        }
      }
      target->DrawLine(point(0.50f, 0.67f), point(0.50f, 0.76f), brush, stroke,
                       round_stroke.Get());
      target->DrawLine(point(0.41f, 0.76f), point(0.59f, 0.76f), brush, stroke,
                       round_stroke.Get());
    }
  } else if (is("toggleFollow") || is("playPause")) {
    // 跟随开关与播放暂停共用同一组三角 / 双竖线：两者都用 states.playing 表达
    // 「现在是播着的还是停着的」，画法一致，用户不用学两套符号。
    {
      if (states.playing) {
        target->FillRoundedRectangle(
            D2D1::RoundedRect(rect(0.35f, 0.29f, 0.45f, 0.71f), size * 0.02f,
                              size * 0.02f),
            brush);
        target->FillRoundedRectangle(
            D2D1::RoundedRect(rect(0.55f, 0.29f, 0.65f, 0.71f), size * 0.02f,
                              size * 0.02f),
            brush);
      } else {
        Microsoft::WRL::ComPtr<ID2D1PathGeometry> play;
        if (SUCCEEDED(factory->CreatePathGeometry(play.GetAddressOf()))) {
          Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
          if (SUCCEEDED(play->Open(sink.GetAddressOf()))) {
            sink->BeginFigure(point(0.39f, 0.28f), D2D1_FIGURE_BEGIN_FILLED);
            sink->AddLine(point(0.39f, 0.72f));
            sink->AddLine(point(0.70f, 0.50f));
            sink->EndFigure(D2D1_FIGURE_END_CLOSED);
            sink->Close();
            target->FillGeometry(play.Get(), brush);
          }
        }
      }
    }
  } else if (is("togglePassThrough")) {  // A proper pointer silhouette.
    {
      Microsoft::WRL::ComPtr<ID2D1PathGeometry> cursor;
      if (SUCCEEDED(factory->CreatePathGeometry(cursor.GetAddressOf()))) {
        Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
        if (SUCCEEDED(cursor->Open(sink.GetAddressOf()))) {
          sink->BeginFigure(point(0.29f, 0.24f), D2D1_FIGURE_BEGIN_FILLED);
          sink->AddLine(point(0.30f, 0.73f));
          sink->AddLine(point(0.43f, 0.60f));
          sink->AddLine(point(0.53f, 0.78f));
          sink->AddLine(point(0.64f, 0.72f));
          sink->AddLine(point(0.54f, 0.55f));
          sink->AddLine(point(0.73f, 0.53f));
          sink->EndFigure(D2D1_FIGURE_END_CLOSED);
          sink->Close();
          target->FillGeometry(cursor.Get(), brush);
        }
      }
    }
  } else if (is("toggleTransparency")) {  // Background transparency.
    {
      const D2D1_ELLIPSE circle =
          D2D1::Ellipse(point(0.50f, 0.50f), size * 0.23f, size * 0.23f);
      target->PushAxisAlignedClip(rect(0.25f, 0.25f, 0.50f, 0.75f),
                                  D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
      target->FillEllipse(circle, brush);
      target->PopAxisAlignedClip();
      target->DrawEllipse(circle, brush, stroke, round_stroke.Get());
    }
  } else if (is("lock")) {  // Position lock / unlock.
    {
      target->DrawRoundedRectangle(
          D2D1::RoundedRect(rect(0.31f, 0.44f, 0.69f, 0.74f), size * 0.05f,
                            size * 0.05f),
          brush, stroke, round_stroke.Get());
      Microsoft::WRL::ComPtr<ID2D1PathGeometry> shackle;
      if (SUCCEEDED(factory->CreatePathGeometry(shackle.GetAddressOf()))) {
        Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
        if (SUCCEEDED(shackle->Open(sink.GetAddressOf()))) {
          const float left = states.locked ? 0.39f : 0.43f;
          const float right = states.locked ? 0.61f : 0.66f;
          sink->BeginFigure(point(left, 0.44f), D2D1_FIGURE_BEGIN_HOLLOW);
          sink->AddLine(point(left, 0.37f));
          sink->AddBezier(D2D1::BezierSegment(
              point(left, 0.23f), point(right, 0.23f), point(right, 0.37f)));
          if (states.locked) {
            sink->AddLine(point(right, 0.44f));
          } else {
            sink->AddLine(point(right, 0.40f));
          }
          sink->EndFigure(D2D1_FIGURE_END_OPEN);
          sink->Close();
          draw_path(shackle.Get());
        }
      }
    }
  } else if (is("openWorkbench")) {  // Capture workbench / panel.
    {
      target->DrawRoundedRectangle(
          D2D1::RoundedRect(rect(0.27f, 0.28f, 0.73f, 0.72f), size * 0.04f,
                            size * 0.04f),
          brush, stroke, round_stroke.Get());
      target->DrawLine(point(0.28f, 0.41f), point(0.72f, 0.41f), brush, stroke,
                       round_stroke.Get());
      target->DrawLine(point(0.47f, 0.42f), point(0.47f, 0.71f), brush, stroke,
                       round_stroke.Get());
      target->DrawLine(point(0.53f, 0.51f), point(0.66f, 0.51f), brush, stroke,
                       round_stroke.Get());
      target->DrawLine(point(0.53f, 0.60f), point(0.63f, 0.60f), brush, stroke,
                       round_stroke.Get());
    }
  } else if (is("speakLine") || is("toggleAutoSpeak")) {
    // Speaker cone; speakLine adds two sound waves, toggleAutoSpeak an "auto"
    // loop arrow on the right so the two read as related but distinct.
    {
      Microsoft::WRL::ComPtr<ID2D1PathGeometry> cone;
      if (SUCCEEDED(factory->CreatePathGeometry(cone.GetAddressOf()))) {
        Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
        if (SUCCEEDED(cone->Open(sink.GetAddressOf()))) {
          sink->BeginFigure(point(0.24f, 0.42f), D2D1_FIGURE_BEGIN_FILLED);
          sink->AddLine(point(0.34f, 0.42f));
          sink->AddLine(point(0.48f, 0.29f));
          sink->AddLine(point(0.48f, 0.71f));
          sink->AddLine(point(0.34f, 0.58f));
          sink->AddLine(point(0.24f, 0.58f));
          sink->EndFigure(D2D1_FIGURE_END_CLOSED);
          sink->Close();
          target->FillGeometry(cone.Get(), brush);
        }
      }
      if (is("speakLine")) {
        for (const float r : {0.10f, 0.20f}) {
          Microsoft::WRL::ComPtr<ID2D1PathGeometry> wave;
          if (FAILED(factory->CreatePathGeometry(wave.GetAddressOf()))) {
            continue;
          }
          Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
          if (FAILED(wave->Open(sink.GetAddressOf()))) {
            continue;
          }
          sink->BeginFigure(point(0.52f + r * 0.5f, 0.50f - r),
                            D2D1_FIGURE_BEGIN_HOLLOW);
          sink->AddArc(D2D1::ArcSegment(
              point(0.52f + r * 0.5f, 0.50f + r),
              D2D1::SizeF(size * r * 1.1f, size * r), 0.0f,
              D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL));
          sink->EndFigure(D2D1_FIGURE_END_OPEN);
          sink->Close();
          draw_path(wave.Get());
        }
      } else {
        Microsoft::WRL::ComPtr<ID2D1PathGeometry> loop;
        if (SUCCEEDED(factory->CreatePathGeometry(loop.GetAddressOf()))) {
          Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
          if (SUCCEEDED(loop->Open(sink.GetAddressOf()))) {
            sink->BeginFigure(point(0.66f, 0.36f), D2D1_FIGURE_BEGIN_HOLLOW);
            sink->AddArc(D2D1::ArcSegment(
                point(0.62f, 0.62f), D2D1::SizeF(size * 0.14f, size * 0.14f),
                0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_LARGE));
            sink->EndFigure(D2D1_FIGURE_END_OPEN);
            sink->Close();
            draw_path(loop.Get());
          }
        }
        target->DrawLine(point(0.66f, 0.36f), point(0.74f, 0.33f), brush,
                         stroke, round_stroke.Get());
        target->DrawLine(point(0.66f, 0.36f), point(0.68f, 0.44f), brush,
                         stroke, round_stroke.Get());
      }
    }
  } else if (is("topmost")) {  // Always-on-top pin.
    {
      Microsoft::WRL::ComPtr<ID2D1PathGeometry> pin;
      if (SUCCEEDED(factory->CreatePathGeometry(pin.GetAddressOf()))) {
        Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
        if (SUCCEEDED(pin->Open(sink.GetAddressOf()))) {
          sink->BeginFigure(point(0.35f, 0.28f), D2D1_FIGURE_BEGIN_FILLED);
          sink->AddLine(point(0.65f, 0.28f));
          sink->AddLine(point(0.60f, 0.38f));
          sink->AddLine(point(0.58f, 0.51f));
          sink->AddLine(point(0.68f, 0.60f));
          sink->AddLine(point(0.32f, 0.60f));
          sink->AddLine(point(0.42f, 0.51f));
          sink->AddLine(point(0.40f, 0.38f));
          sink->EndFigure(D2D1_FIGURE_END_CLOSED);
          sink->Close();
          target->FillGeometry(pin.Get(), brush);
        }
      }
      target->DrawLine(point(0.50f, 0.60f), point(0.50f, 0.77f), brush, stroke,
                       round_stroke.Get());
    }
  } else if (is("close")) {  // Close.
    {
      target->DrawLine(point(0.31f, 0.31f), point(0.69f, 0.69f), brush, stroke,
                       round_stroke.Get());
      target->DrawLine(point(0.69f, 0.31f), point(0.31f, 0.69f), brush, stroke,
                       round_stroke.Get());
    }
  } else if (is("previousCue")) {
    // ⏮ 竖线 + 左指三角。打包字体子集里没有 skip_previous（U+E045），这条矢量
    // 画法不是兜底而是这颗按钮的唯一画法，见 SlotGlyph 的空串约定。
    target->FillRoundedRectangle(
        D2D1::RoundedRect(rect(0.32f, 0.29f, 0.40f, 0.71f), size * 0.02f,
                          size * 0.02f),
        brush);
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> tri;
    if (SUCCEEDED(factory->CreatePathGeometry(tri.GetAddressOf()))) {
      Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
      if (SUCCEEDED(tri->Open(sink.GetAddressOf()))) {
        sink->BeginFigure(point(0.70f, 0.28f), D2D1_FIGURE_BEGIN_FILLED);
        sink->AddLine(point(0.70f, 0.72f));
        sink->AddLine(point(0.43f, 0.50f));
        sink->EndFigure(D2D1_FIGURE_END_CLOSED);
        sink->Close();
        target->FillGeometry(tri.Get(), brush);
      }
    }
  } else if (is("toggleOcrPause")) {
    // 扫描取景框（四个角），框里是「正在读的字」两行；暂停时换成两根暂停竖条。
    // 不与「跟随」的 play / pause 字形撞形：外框说明这颗管的是 OCR 识别。
    const float lo = 0.24f;
    const float hi = 0.76f;
    const float arm = 0.14f;
    const float corners[4][2] = {{lo, lo}, {hi, lo}, {lo, hi}, {hi, hi}};
    for (const auto& c : corners) {
      const float dx = c[0] < 0.5f ? arm : -arm;
      const float dy = c[1] < 0.5f ? arm : -arm;
      Microsoft::WRL::ComPtr<ID2D1PathGeometry> corner;
      if (SUCCEEDED(factory->CreatePathGeometry(corner.GetAddressOf()))) {
        Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
        if (SUCCEEDED(corner->Open(sink.GetAddressOf()))) {
          sink->BeginFigure(point(c[0] + dx, c[1]), D2D1_FIGURE_BEGIN_HOLLOW);
          sink->AddLine(point(c[0], c[1]));
          sink->AddLine(point(c[0], c[1] + dy));
          sink->EndFigure(D2D1_FIGURE_END_OPEN);
          sink->Close();
          draw_path(corner.Get());
        }
      }
    }
    if (states.ocr_paused) {
      target->FillRoundedRectangle(
          D2D1::RoundedRect(rect(0.40f, 0.38f, 0.46f, 0.62f), size * 0.02f,
                            size * 0.02f),
          brush);
      target->FillRoundedRectangle(
          D2D1::RoundedRect(rect(0.54f, 0.38f, 0.60f, 0.62f), size * 0.02f,
                            size * 0.02f),
          brush);
    } else {
      target->DrawLine(point(0.37f, 0.44f), point(0.63f, 0.44f), brush, stroke,
                       round_stroke.Get());
      target->DrawLine(point(0.37f, 0.56f), point(0.56f, 0.56f), brush, stroke,
                       round_stroke.Get());
    }
  } else if (is("adjustOcrRegion")) {
    // crop：两只交叠的直角尺，表示「重新框台词区域」。
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> crop;
    if (SUCCEEDED(factory->CreatePathGeometry(crop.GetAddressOf()))) {
      Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
      if (SUCCEEDED(crop->Open(sink.GetAddressOf()))) {
        sink->BeginFigure(point(0.36f, 0.22f), D2D1_FIGURE_BEGIN_HOLLOW);
        sink->AddLine(point(0.36f, 0.64f));
        sink->AddLine(point(0.78f, 0.64f));
        sink->EndFigure(D2D1_FIGURE_END_OPEN);
        sink->BeginFigure(point(0.22f, 0.36f), D2D1_FIGURE_BEGIN_HOLLOW);
        sink->AddLine(point(0.64f, 0.36f));
        sink->AddLine(point(0.64f, 0.78f));
        sink->EndFigure(D2D1_FIGURE_END_OPEN);
        sink->Close();
        draw_path(crop.Get());
      }
    }
  } else if (is("nextCue")) {
    // ⏭ 右指三角 + 竖线（previousCue 的镜像，同样没有 skip_next U+E044 字形）。
    Microsoft::WRL::ComPtr<ID2D1PathGeometry> tri;
    if (SUCCEEDED(factory->CreatePathGeometry(tri.GetAddressOf()))) {
      Microsoft::WRL::ComPtr<ID2D1GeometrySink> sink;
      if (SUCCEEDED(tri->Open(sink.GetAddressOf()))) {
        sink->BeginFigure(point(0.30f, 0.28f), D2D1_FIGURE_BEGIN_FILLED);
        sink->AddLine(point(0.30f, 0.72f));
        sink->AddLine(point(0.57f, 0.50f));
        sink->EndFigure(D2D1_FIGURE_END_CLOSED);
        sink->Close();
        target->FillGeometry(tri.Get(), brush);
      }
    }
    target->FillRoundedRectangle(
        D2D1::RoundedRect(rect(0.60f, 0.29f, 0.68f, 0.71f), size * 0.02f,
                          size * 0.02f),
        brush);
  }
}

namespace {

// 一 profile 一张表。共用一张的话，两个浮窗同时在屏上时后 show 的那个会把另一个
// 的提示整表覆盖 —— 表现是「鼠标悬在播放键上，弹出的是『打开捕获工作台』」。
// 按 profile 取一张表（三个 profile 三张，下标各按各的槽表）。
std::vector<std::wstring>& StoreFor(Profile profile,
                                    std::vector<std::wstring>& gal_hook,
                                    std::vector<std::wstring>& gal_ocr,
                                    std::vector<std::wstring>& audiobook) {
  switch (profile) {
    case Profile::kAudiobook:
      return audiobook;
    case Profile::kGalOcr:
      return gal_ocr;
    case Profile::kGalHook:
      break;
  }
  return gal_hook;
}

std::vector<std::wstring>& SlotTooltipStore(Profile profile) {
  static std::vector<std::wstring> gal_hook_store;
  static std::vector<std::wstring> gal_ocr_store;
  static std::vector<std::wstring> audiobook_store;
  return StoreFor(profile, gal_hook_store, gal_ocr_store, audiobook_store);
}

std::vector<std::wstring>& SlotLabelStore(Profile profile) {
  static std::vector<std::wstring> gal_hook_store;
  static std::vector<std::wstring> gal_ocr_store;
  static std::vector<std::wstring> audiobook_store;
  return StoreFor(profile, gal_hook_store, gal_ocr_store, audiobook_store);
}

COLORREF ColorRefFromArgb(uint32_t argb) {
  return RGB((argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF);
}

}  // namespace

void SetSlotTooltips(Profile profile, std::vector<std::wstring> tooltips) {
  SlotTooltipStore(profile) = std::move(tooltips);
}

void SetSlotLabels(Profile profile, std::vector<std::wstring> labels) {
  SlotLabelStore(profile) = std::move(labels);
}

const std::wstring& SlotLabel(Profile profile, int slot) {
  static const std::wstring empty;
  const std::vector<std::wstring>& store = SlotLabelStore(profile);
  if (slot < 0 || slot >= static_cast<int>(store.size())) {
    return empty;
  }
  return store[static_cast<size_t>(slot)];
}

void SlotTooltipHost::SetColors(uint32_t bg_argb, uint32_t text_argb) {
  if (bg_argb == bg_argb_ && text_argb == text_argb_) {
    return;
  }
  bg_argb_ = bg_argb;
  text_argb_ = text_argb;
  ApplyColors();
}

void SlotTooltipHost::ApplyColors() {
  if (!OwnsLiveWindow() || (bg_argb_ >> 24) == 0) {
    return;
  }
  // 视觉样式下 comctl32 忽略自定义底色；关掉本窗的主题，按 M3 plain tooltip
  // 的 inverseSurface / inverseOnSurface 自绘配色。
  SetWindowTheme(hwnd_, L"", L"");
  SendMessageW(hwnd_, TTM_SETTIPBKCOLOR, ColorRefFromArgb(bg_argb_), 0);
  SendMessageW(hwnd_, TTM_SETTIPTEXTCOLOR, ColorRefFromArgb(text_argb_), 0);
  RECT padding = {6, 4, 6, 4};
  SendMessageW(hwnd_, TTM_SETMARGIN, 0, reinterpret_cast<LPARAM>(&padding));
}

const std::wstring& SlotTooltip(Profile profile, int slot) {
  static const std::wstring empty;
  const std::vector<std::wstring>& store = SlotTooltipStore(profile);
  if (slot < 0 || slot >= static_cast<int>(store.size())) {
    return empty;
  }
  return store[static_cast<size_t>(slot)];
}

bool SlotTooltipHost::OwnsLiveWindow() const {
  if (hwnd_ == nullptr || !IsWindow(hwnd_)) {
    return false;
  }
  // IsWindow alone is insufficient because HWND values are recycled. The
  // back-pointer stamped right after CreateWindowExW proves that this handle
  // still names OUR tooltip.
  return reinterpret_cast<const SlotTooltipHost*>(
             GetWindowLongPtr(hwnd_, GWLP_USERDATA)) == this;
}

// 窗口没了以后必须归零的**全部**每窗口状态。只此一份 —— 逐路径手写复位表正是
// BUG-1981 初版漏项的来源。
void SlotTooltipHost::ForgetDeadWindow() {
  if (OwnsLiveWindow()) {
    return;
  }
  hwnd_ = nullptr;
  active_slot_ = -1;
  current_text_.clear();
  tool_ = {};
}

SlotTooltipHost::~SlotTooltipHost() {
  // 先忘掉死句柄：宿主已经把这个 owned popup 带走时，hwnd_ 里躺的可能是被系统
  // 回收给别人的值，无条件 DestroyWindow 就是去拆别人的窗口。
  ForgetDeadWindow();
  if (hwnd_ != nullptr) {
    DestroyWindow(hwnd_);
    hwnd_ = nullptr;
  }
}

bool SlotTooltipHost::EnsureWindow(HWND owner) {
  // 死句柄必须在幂等守卫**之前**忘掉。反过来写（先 `if (hwnd_ != nullptr)
  // return true;`）的话，宿主浮窗被外部 WM_CLOSE / teardown 销毁后系统连带
  // 销毁了这个提示窗，而 hwnd_ 还是旧值，这里从此永久短路 —— 浮窗重建后槽位
  // 提示整会话再也不出（BUG-1981 的同一形状，只是换了个窗口）。
  ForgetDeadWindow();
  if (hwnd_ != nullptr) {
    return true;
  }
  // TOOLTIPS_CLASS 归 comctl32 管；tooltip 与 tab 同属 ICC_TAB_CLASSES。只需
  // 初始化一次（function-local static 保证），失败（极老系统 / 缺 comctl32）
  // 就当没有 tooltip —— 功能静默降级，工具条本身照常可点，绝不崩。
  static const bool common_controls_ready = [] {
    INITCOMMONCONTROLSEX icc = {sizeof(INITCOMMONCONTROLSEX), ICC_TAB_CLASSES};
    return InitCommonControlsEx(&icc) != FALSE;
  }();
  if (!common_controls_ready) {
    return false;
  }
  hwnd_ = CreateWindowExW(WS_EX_TOPMOST | WS_EX_NOACTIVATE, TOOLTIPS_CLASSW,
                          nullptr, WS_POPUP | TTS_ALWAYSTIP | TTS_NOPREFIX,
                          CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT,
                          CW_USEDEFAULT, owner, nullptr,
                          GetModuleHandleW(nullptr), nullptr);
  if (hwnd_ == nullptr) {
    return false;
  }
  // 身份 back-pointer。TOOLTIPS_CLASS 的窗口过程归 comctl32，它把自己的状态
  // 放在窗口 extra bytes 里，GWLP_USERDATA 这一格是留给宿主的，写它安全。
  // OwnsLiveWindow 靠它把「HWND 被系统回收给别人」和「还是我那一个」分开。
  SetWindowLongPtr(hwnd_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
  ApplyColors();
  tool_ = {};
  tool_.cbSize = sizeof(tool_);
  // TTF_TRACK|TTF_ABSOLUTE：位置完全由宿主的 TTM_TRACKPOSITION 决定——宿主窗
  // 是 WS_EX_NOACTIVATE 的自绘分层窗，标准的矩形工具 + 子类化在这里拿不到可靠
  // 的鼠标节奏，手动追踪反而最简单。
  tool_.uFlags = TTF_TRACK | TTF_ABSOLUTE;
  tool_.hwnd = owner;
  tool_.uId = 1;
  current_text_.clear();
  tool_.lpszText = current_text_.data();
  SendMessageW(hwnd_, TTM_ADDTOOLW, 0, reinterpret_cast<LPARAM>(&tool_));
  return true;
}

void SlotTooltipHost::Update(HWND owner, Profile profile, int slot,
                             int screen_x, int screen_y) {
  const std::wstring& text = SlotTooltip(profile, slot);
  if (slot < 0 || text.empty() || owner == nullptr) {
    Hide();
    return;
  }
  if (slot == active_slot_) {
    return;  // 同一颗按钮上抖动不重摆位置，提示钉在初次进入处。
  }
  if (!EnsureWindow(owner)) {
    return;
  }
  active_slot_ = slot;
  // 自持一份文案再指过去：SetSlotTooltips 是整表 move 赋值，指向共享表内部
  // 缓冲的 lpszText 会在下一次下发时变成悬垂指针。
  current_text_ = text;
  tool_.lpszText = current_text_.data();
  SendMessageW(hwnd_, TTM_UPDATETIPTEXTW, 0, reinterpret_cast<LPARAM>(&tool_));
  // TTM_TRACKPOSITION 的 x / y 是**有符号**的：副屏摆在主屏左边或上边时屏幕
  // 坐标为负，直接 static_cast<WORD> 会把 -8 截成 65528，提示被甩到屏幕外几万
  // 像素处。先窄化成 SHORT（保留符号位模式）再取无符号位模式，MAKELPARAM 打包
  // 出来的 16 位才会被 comctl32 按 GET_X_LPARAM 还原成原来的负值。
  SendMessageW(hwnd_, TTM_TRACKPOSITION, 0,
               MAKELPARAM(static_cast<WORD>(static_cast<SHORT>(screen_x)),
                          static_cast<WORD>(static_cast<SHORT>(screen_y))));
  SendMessageW(hwnd_, TTM_TRACKACTIVATE, TRUE,
               reinterpret_cast<LPARAM>(&tool_));
}

void SlotTooltipHost::Hide() {
  active_slot_ = -1;
  ForgetDeadWindow();
  if (hwnd_ == nullptr) {
    return;
  }
  SendMessageW(hwnd_, TTM_TRACKACTIVATE, FALSE,
               reinterpret_cast<LPARAM>(&tool_));
}

}  // namespace hook_toolbar

HookToolbarWindow::HookToolbarWindow() = default;

HookToolbarWindow::~HookToolbarWindow() {
  if (hwnd_ != nullptr) {
    fushi::UnregisterOverlayClickShield(hwnd_);
    DestroyWindow(hwnd_);
    hwnd_ = nullptr;
  }
  if (class_registered_) {
    UnregisterClassW(kWindowClassName, GetModuleHandle(nullptr));
  }
}

void HookToolbarWindow::EnsureWindowClass() {
  if (class_registered_) {
    return;
  }
  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(wc);
  wc.style = CS_HREDRAW | CS_VREDRAW;
  wc.lpfnWndProc = HookToolbarWindow::WndProc;
  wc.hInstance = GetModuleHandle(nullptr);
  wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
  wc.lpszClassName = kWindowClassName;
  RegisterClassExW(&wc);
  class_registered_ = true;
}

bool HookToolbarWindow::EnsureDeviceResources() {
  if (d2d_factory_ == nullptr) {
    if (FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED,
                                 d2d_factory_.GetAddressOf()))) {
      return false;
    }
  }
  if (dwrite_factory_ == nullptr) {
    if (FAILED(DWriteCreateFactory(
            DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
            reinterpret_cast<IUnknown**>(dwrite_factory_.GetAddressOf())))) {
      return false;
    }
  }
  if (icon_font_collection_ == nullptr) {
    hook_toolbar::LoadMaterialSymbolsRoundedFontCollection(
        dwrite_factory_.Get(), icon_font_collection_.GetAddressOf());
  }
  if (render_target_ == nullptr) {
    D2D1_RENDER_TARGET_PROPERTIES props = D2D1::RenderTargetProperties(
        D2D1_RENDER_TARGET_TYPE_DEFAULT,
        D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,
                          D2D1_ALPHA_MODE_PREMULTIPLIED),
        0, 0, D2D1_RENDER_TARGET_USAGE_NONE, D2D1_FEATURE_LEVEL_DEFAULT);
    if (FAILED(d2d_factory_->CreateDCRenderTarget(
            &props, render_target_.GetAddressOf()))) {
      render_target_.Reset();
      return false;
    }
  }
  return true;
}

bool HookToolbarWindow::Show(hook_toolbar::Profile profile,
                             const hook_toolbar::Layout& layout,
                             const hook_toolbar::Style& style,
                             const hook_toolbar::States& states,
                             HWND topmost_ceiling) {
  const int width = layout.rect.right - layout.rect.left;
  const int height = layout.rect.bottom - layout.rect.top;
  if (width <= 0 || height <= 0) {
    return false;
  }
  EnsureWindowClass();
  if (!EnsureDeviceResources()) {
    return false;
  }
  if (hwnd_ == nullptr) {
    // Deliberately WITHOUT WS_EX_TRANSPARENT: this window is the escape hatch
    // out of pass-through and must be clickable at every instant. WS_EX_LAYERED
    // for per-pixel alpha (rounded pill over the game), WS_EX_TOPMOST to float
    // above both the game and the overlay body, WS_EX_NOACTIVATE so clicking a
    // button never steals keyboard focus from the game, WS_EX_TOOLWINDOW to
    // stay out of the taskbar / Alt+Tab.
    hwnd_ = CreateWindowExW(
        WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
        kWindowClassName, L"Fushi Hook Toolbar", WS_POPUP, layout.rect.left,
        layout.rect.top, width, height, nullptr, nullptr,
        GetModuleHandle(nullptr), this);
    if (hwnd_ == nullptr) {
      return false;
    }
  }
  profile_ = profile;
  layout_ = layout;
  style_ = style;
  states_ = states;
  has_layout_ = true;
  tooltip_.SetColors(style.tooltip_bg_color, style.tooltip_text_color);
  const HWND insert_after = fushi::overlay_z_order::ToolbarInsertAfter(
      hwnd_, topmost_ceiling,
      topmost_ceiling != nullptr && IsWindow(topmost_ceiling));
  const bool needs_reorder = fushi::overlay_z_order::NeedsZReorder(
      hwnd_, insert_after,
      insert_after != HWND_TOPMOST && insert_after != HWND_NOTOPMOST
          ? GetWindow(insert_after, GW_HWNDNEXT)
          : nullptr);
  SetWindowPos(hwnd_, insert_after, layout.rect.left, layout.rect.top, width,
               height, SWP_NOACTIVATE | (needs_reorder ? 0u : SWP_NOZORDER));
  ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  visible_ = true;
  // BUG-2613 — 工具条压在游戏上、按钮又是可点的：点按钮的物理左键同样得对采样型
  // 引擎隐藏。每次 Show 都登记（幂等，顺带刷新绑定的游戏 HWND）。
  fushi::RegisterOverlayClickShield(hwnd_);
  Render();
  return true;
}

void HookToolbarWindow::CancelPointerGesture() {
  pressed_ = false;
  dragging_ = false;
  if (hwnd_ != nullptr && GetCapture() == hwnd_) {
    ReleaseCapture();
  }
}

void HookToolbarWindow::Hide() {
  visible_ = false;
  hovered_ = false;
  hovered_slot_ = -1;
  tracking_mouse_leave_ = false;
  // 隐藏后收不到 WM_MOUSELEAVE：提示留着就是一块浮在桌面上的孤儿。
  tooltip_.Hide();
  CancelPointerGesture();
  if (hwnd_ != nullptr) {
    fushi::UnregisterOverlayClickShield(hwnd_);
    ShowWindow(hwnd_, SW_HIDE);
  }
}

bool HookToolbarWindow::IsShowing() const {
  return visible_ && hwnd_ != nullptr && IsWindowVisible(hwnd_);
}

void HookToolbarWindow::Sync(hook_toolbar::Profile profile,
                             const hook_toolbar::Layout& layout,
                             const hook_toolbar::Style& style,
                             const hook_toolbar::States& states,
                             HWND topmost_ceiling) {
  if (hwnd_ == nullptr || !visible_) {
    return;
  }
  const HWND insert_after = fushi::overlay_z_order::ToolbarInsertAfter(
      hwnd_, topmost_ceiling,
      topmost_ceiling != nullptr && IsWindow(topmost_ceiling));
  const bool needs_reorder = fushi::overlay_z_order::NeedsZReorder(
      hwnd_, insert_after,
      insert_after != HWND_TOPMOST && insert_after != HWND_NOTOPMOST
          ? GetWindow(insert_after, GW_HWNDNEXT)
          : nullptr);
  const bool moved = !has_layout_ || !SameLayout(layout, layout_);
  // profile 也是重绘判据：槽表换了而几何 / 配色 / 状态恰好没变时，不重绘就会一直
  // 画着上一张表的图标（按钮位置对、图标全错），这是最难查的一类「没反应」。
  const bool repaint = moved || profile != profile_ ||
                       !SameStyle(style, style_) || !SameStates(states, states_);
  if (!repaint) {
    // Still re-assert Z: the body window raises itself to HWND_TOPMOST on show
    // / clamp / DPI change, which would otherwise tint this pill from above.
    // Yield to |topmost_ceiling| (visible lookup card + shadow) so the card
    // and toolbar never trade HWND_TOPMOST every guard tick (#6283).
    //
    // 🔴 **不要**把这里改成跟随 states_.topmost。看着像「药丸和正文脱钩了」，实际
    // 是 BUG-951 的不变式：穿透态下这个独立小窗是用户**唯一**点得到的东西，跟着
    // 取消置顶一起沉到游戏底下就是彻底失联。守卫在
    // gal_overlay_shift_hover_pin_guard_test.dart「置顶只作用于正文窗」。
    if (needs_reorder) {
      SetWindowPos(hwnd_, insert_after, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    }
    return;
  }
  profile_ = profile;
  layout_ = layout;
  style_ = style;
  states_ = states;
  has_layout_ = true;
  tooltip_.SetColors(style.tooltip_bg_color, style.tooltip_text_color);
  if (moved) {
    SetWindowPos(hwnd_, insert_after, layout.rect.left, layout.rect.top,
                 layout.rect.right - layout.rect.left,
                 layout.rect.bottom - layout.rect.top,
                 SWP_NOACTIVATE | (needs_reorder ? 0u : SWP_NOZORDER));
  } else if (needs_reorder) {
    SetWindowPos(hwnd_, insert_after, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
  }
  Render();
}

int HookToolbarWindow::SlotAt(float x, float y) const {
  if (!has_layout_ || layout_.button_px <= 0.0f) {
    return -1;
  }
  const float top = layout_.margin_px;
  if (y < top || y > top + layout_.button_px + layout_.label_px) {
    return -1;
  }
  const float pitch =
      layout_.slot_px > 0.0f ? layout_.slot_px : layout_.button_px;
  for (int slot = 0; slot < hook_toolbar::SlotCount(profile_); ++slot) {
    const float bx = layout_.margin_px + slot * (pitch + layout_.gap_px);
    if (x >= bx && x <= bx + pitch) {
      return slot;
    }
  }
  return -1;
}

LRESULT CALLBACK HookToolbarWindow::WndProc(HWND hwnd, UINT message,
                                            WPARAM wparam,
                                            LPARAM lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto* create = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(hwnd, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    auto* self = static_cast<HookToolbarWindow*>(create->lpCreateParams);
    self->hwnd_ = hwnd;
    return DefWindowProc(hwnd, message, wparam, lparam);
  }
  auto* self =
      reinterpret_cast<HookToolbarWindow*>(GetWindowLongPtr(hwnd, GWLP_USERDATA));
  if (self != nullptr) {
    return self->HandleMessage(message, wparam, lparam);
  }
  return DefWindowProc(hwnd, message, wparam, lparam);
}

LRESULT HookToolbarWindow::HandleMessage(UINT message, WPARAM wparam,
                                         LPARAM lparam) noexcept {
  switch (message) {
    // BUG-2889 — 同划词条：鼠标与触摸 / 触控笔按下都不激活，工具条永不抢游戏前台。
    case WM_POINTERACTIVATE:
    case WM_MOUSEACTIVATE:
      return OverlayNoActivateReply(message);
    case WM_MOUSEMOVE: {
      const int next_hovered_slot =
          SlotAt(static_cast<float>(GET_X_LPARAM(lparam)),
                 static_cast<float>(GET_Y_LPARAM(lparam)));
      const bool slot_changed = next_hovered_slot != hovered_slot_;
      hovered_slot_ = next_hovered_slot;
      if (!hovered_) {
        hovered_ = true;
        Render();
      } else if (slot_changed && !dragging_) {
        Render();
      }
      if (!tracking_mouse_leave_) {
        TRACKMOUSEEVENT tme = {};
        tme.cbSize = sizeof(tme);
        tme.dwFlags = TME_LEAVE;
        tme.hwndTrack = hwnd_;
        if (TrackMouseEvent(&tme)) {
          tracking_mouse_leave_ = true;
        }
      }
      if (dragging_) {
        POINT cursor;
        GetCursorPos(&cursor);
        if (on_drag_) {
          on_drag_(cursor.x - owner_drag_anchor_.x,
                   cursor.y - owner_drag_anchor_.y);
        }
        return 0;
      }
      if (pressed_) {
        POINT cursor;
        GetCursorPos(&cursor);
        const int dx = cursor.x - press_origin_.x;
        const int dy = cursor.y - press_origin_.y;
        if (dx * dx + dy * dy >=
            static_cast<int>(kDragThresholdPx * kDragThresholdPx)) {
          dragging_ = true;
        }
        return 0;
      }
      {
        // 槽位悬停提示：摆在光标右下（不遮按钮本身）。文案表与正文内工具条
        // 共用（hook_toolbar::SlotTooltip），空文案 / 空槽自动隐藏。
        POINT cursor;
        GetCursorPos(&cursor);
        tooltip_.Update(hwnd_, profile_, hovered_slot_, cursor.x + 12,
                        cursor.y + 22);
      }
      return 0;
    }
    case WM_MOUSELEAVE: {
      tracking_mouse_leave_ = false;
      tooltip_.Hide();
      if (hovered_ && !dragging_) {
        hovered_ = false;
        hovered_slot_ = -1;
        Render();
      }
      return 0;
    }
    case WM_LBUTTONDOWN: {
      // 按下即操作：提示的活儿到此为止，留着会盖在刚变过状态的按钮上。
      tooltip_.Hide();
      const float x = static_cast<float>(GET_X_LPARAM(lparam));
      const float y = static_cast<float>(GET_Y_LPARAM(lparam));
      const int slot = SlotAt(x, y);
      if (slot >= 0) {
        // Buttons fire on press, exactly like the in-body toolbar, so the
        // escape hatch responds to the same gesture the user already knows.
        if (on_action_) {
          on_action_(hook_toolbar::SlotAction(profile_, slot));
        }
        return 0;
      }
      // A press on the pill background starts a move of the OWNER window: while
      // pass-through is on the body takes no mouse input at all, so this is the
      // only remaining way to reposition the overlay.
      POINT cursor;
      GetCursorPos(&cursor);
      pressed_ = true;
      dragging_ = false;
      press_origin_ = cursor;
      // Anchor on the OWNER's top-left, which the owner pushes down with the
      // layout. Anchoring on the toolbar rect instead would make the first drag
      // move jump the body by the (centred-row) toolbar offset — several
      // hundred px — which also yanks the pill out from under the cursor and
      // kills the drag, since a WS_EX_NOACTIVATE window only gets background
      // capture while the cursor is over it.
      owner_drag_anchor_.x = cursor.x - layout_.owner_origin.x;
      owner_drag_anchor_.y = cursor.y - layout_.owner_origin.y;
      SetCapture(hwnd_);
      return 0;
    }
    // BUG-1471: capture revoked out from under us (foreground window changed).
    // The button-up will never arrive; end the gesture here or `pressed_` stays
    // true and every later move is treated as an owner-drag.
    case WM_CAPTURECHANGED: {
      CancelPointerGesture();
      return 0;
    }
    case WM_LBUTTONUP: {
      const bool was_dragging = dragging_;
      CancelPointerGesture();
      if (was_dragging && on_drag_end_) {
        on_drag_end_();
      }
      return 0;
    }
    case WM_NCHITTEST:
      // Everything is client area: this window has no resize grip and never
      // hands anything to the system loops. It also never returns
      // HTTRANSPARENT — that is precisely the cross-process no-op this whole
      // window exists to replace.
      return HTCLIENT;
    default:
      return DefWindowProc(hwnd_, message, wparam, lparam);
  }
}

void HookToolbarWindow::Render() {
  if (hwnd_ == nullptr || !has_layout_ || !EnsureDeviceResources()) {
    return;
  }
  RECT rc;
  GetClientRect(hwnd_, &rc);
  const int width = rc.right - rc.left;
  const int height = rc.bottom - rc.top;
  if (width <= 0 || height <= 0) {
    return;
  }

  HDC screen_dc = GetDC(nullptr);
  HDC mem_dc = CreateCompatibleDC(screen_dc);
  BITMAPINFO bmi = {};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = width;
  bmi.bmiHeader.biHeight = -height;  // top-down
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;
  void* bits = nullptr;
  HBITMAP dib =
      CreateDIBSection(mem_dc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
  HBITMAP old_bmp = static_cast<HBITMAP>(SelectObject(mem_dc, dib));

  RECT bind_rect = {0, 0, width, height};
  if (FAILED(render_target_->BindDC(mem_dc, &bind_rect))) {
    SelectObject(mem_dc, old_bmp);
    DeleteObject(dib);
    DeleteDC(mem_dc);
    ReleaseDC(nullptr, screen_dc);
    return;
  }

  const float opacity = hovered_ ? kHoverOpacity : kRestOpacity;
  // M3E theme palette pushed from Dart (see hook_toolbar::Style::surface_color).
  const bool m3e = (style_.surface_color >> 24) != 0;
  const float corner = m3e ? static_cast<float>(height) / 2.0f
                           : std::max(2.0f, layout_.margin_px * 1.5f);

  render_target_->BeginDraw();
  render_target_->Clear(D2D1::ColorF(0, 0, 0, 0));

  // Pill background. The alpha comes from the overlay's own background colour
  // so the escape hatch matches the caption bar the user configured; it is
  // floored to a visible value because a fully transparent escape hatch over a
  // fully transparent overlay cannot be found.
  uint32_t pill = m3e ? style_.surface_color : style_.bg_color;
  if ((pill >> 24) < 0x99) {
    pill = 0x99000000u | (pill & 0x00FFFFFFu);
  }
  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> pill_brush;
  render_target_->CreateSolidColorBrush(ColorFromArgb(pill),
                                        pill_brush.GetAddressOf());
  if (pill_brush != nullptr) {
    pill_brush->SetOpacity(opacity);
    render_target_->FillRoundedRectangle(
        D2D1::RoundedRect(D2D1::RectF(0, 0, static_cast<float>(width),
                                      static_cast<float>(height)),
                          corner, corner),
        pill_brush.Get());
  }

  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> btn_bg;
  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> btn_fg;
  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> btn_active;
  render_target_->CreateSolidColorBrush(ColorFromArgb(style_.button_bg_color),
                                        btn_bg.GetAddressOf());
  render_target_->CreateSolidColorBrush(ColorFromArgb(style_.button_text_color),
                                        btn_fg.GetAddressOf());
  render_target_->CreateSolidColorBrush(ColorFromArgb(style_.active_color),
                                        btn_active.GetAddressOf());
  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> btn_active_bg;
  if (m3e) {
    render_target_->CreateSolidColorBrush(
        ColorFromArgb(style_.active_bg_color), btn_active_bg.GetAddressOf());
  }
  if (btn_bg != nullptr) btn_bg->SetOpacity(opacity);
  if (btn_fg != nullptr) btn_fg->SetOpacity(opacity);
  if (btn_active != nullptr) btn_active->SetOpacity(opacity);
  if (btn_active_bg != nullptr) btn_active_bg->SetOpacity(opacity);
  // M3E icon buttons are full circles inside the full-round pill.
  const float cell_corner =
      m3e ? layout_.button_px / 2.0f : corner * 0.65f;

  const float btn = layout_.button_px;
  const float pitch = layout_.slot_px > 0.0f ? layout_.slot_px : btn;
  const bool labelled = layout_.label_px > 0.0f;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> label_format;
  if (labelled && dwrite_factory_ != nullptr) {
    dwrite_factory_->CreateTextFormat(
        L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_SEMI_BOLD,
        DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
        layout_.label_px * 0.78f, L"", label_format.GetAddressOf());
    if (label_format != nullptr) {
      label_format->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
      label_format->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
      label_format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
      DWRITE_TRIMMING trimming = {DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0};
      Microsoft::WRL::ComPtr<IDWriteInlineObject> ellipsis;
      dwrite_factory_->CreateEllipsisTrimmingSign(label_format.Get(),
                                                  ellipsis.GetAddressOf());
      label_format->SetTrimming(&trimming, ellipsis.Get());
    }
  }
  Microsoft::WRL::ComPtr<IDWriteTextFormat> icon_format;
  if (icon_font_collection_ != nullptr) {
    dwrite_factory_->CreateTextFormat(
        L"Material Symbols Rounded", icon_font_collection_.Get(),
        DWRITE_FONT_WEIGHT_NORMAL, DWRITE_FONT_STYLE_NORMAL,
        DWRITE_FONT_STRETCH_NORMAL, btn * 0.68f, L"",
        icon_format.GetAddressOf());
    if (icon_format != nullptr) {
      icon_format->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
      icon_format->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
    }
  }
  for (int slot = 0; slot < hook_toolbar::SlotCount(profile_); ++slot) {
    const float sx = layout_.margin_px + slot * (pitch + layout_.gap_px);
    const float bx = sx + (pitch - btn) / 2.0f;
    const float by = layout_.margin_px;
    // 图标格（字形 / 矢量图标画在这里）。带文字时激活指示器是图标后面一颗
    // 加宽胶囊（M3E 导航栏形态），文字在其下。
    const D2D1_RECT_F glyph_cell = D2D1::RectF(bx, by, bx + btn, by + btn);
    const float indicator_w = labelled ? std::min(pitch, btn * 1.6f) : btn;
    const float ix = sx + (pitch - indicator_w) / 2.0f;
    const D2D1_RECT_F cell = D2D1::RectF(ix, by, ix + indicator_w, by + btn);
    const bool active = hook_toolbar::SlotActive(profile_, slot, states_);
    if (m3e && active && btn_active_bg != nullptr) {
      render_target_->FillRoundedRectangle(
          D2D1::RoundedRect(cell, cell_corner, cell_corner),
          btn_active_bg.Get());
      if (slot == hovered_slot_ && btn_bg != nullptr) {
        render_target_->FillRoundedRectangle(
            D2D1::RoundedRect(cell, cell_corner, cell_corner), btn_bg.Get());
      }
    } else if (m3e && slot == hovered_slot_ && btn_bg != nullptr) {
      render_target_->FillRoundedRectangle(
          D2D1::RoundedRect(cell, cell_corner, cell_corner), btn_bg.Get());
    } else if (active && btn_active != nullptr) {
      btn_active->SetOpacity(opacity * 0.16f);
      render_target_->FillRoundedRectangle(
          D2D1::RoundedRect(cell, corner * 0.65f, corner * 0.65f),
          btn_active.Get());
      btn_active->SetOpacity(opacity);
    } else if (slot == hovered_slot_ && btn_bg != nullptr) {
      btn_bg->SetOpacity(opacity * 0.55f);
      render_target_->FillRoundedRectangle(
          D2D1::RoundedRect(cell, corner * 0.65f, corner * 0.65f),
          btn_bg.Get());
      btn_bg->SetOpacity(opacity);
    }
    ID2D1SolidColorBrush* brush = active ? btn_active.Get() : btn_fg.Get();
    if (brush != nullptr) {
      // 逐槽回退，不是整条工具条二选一：打包字体是 11 个码位的极小子集，
      // previousCue / nextCue 在里面没有字形。整条按「字体加载成功就全用字体」
      // 分流的话，这两颗会画成豆腐块——空串 glyph 必须逐颗落到矢量画法。
      const wchar_t* glyph = hook_toolbar::SlotGlyph(profile_, slot, states_);
      if (icon_format != nullptr && glyph[0] != L'\0') {
        render_target_->DrawTextW(glyph, 1, icon_format.Get(), glyph_cell,
                                  brush);
      } else {
        hook_toolbar::DrawSlotIcon(render_target_.Get(), d2d_factory_.Get(),
                                   profile_, slot, states_, glyph_cell, brush);
      }
    }
    if (label_format != nullptr && btn_fg != nullptr) {
      const std::wstring& label = hook_toolbar::SlotLabel(profile_, slot);
      if (!label.empty()) {
        const D2D1_RECT_F label_cell =
            D2D1::RectF(sx, by + btn + layout_.label_px * 0.08f, sx + pitch,
                        by + btn + layout_.label_px);
        render_target_->DrawTextW(label.c_str(),
                                  static_cast<UINT32>(label.size()),
                                  label_format.Get(), label_cell, btn_fg.Get());
      }
    }
  }

  render_target_->EndDraw();

  POINT dst = {layout_.rect.left, layout_.rect.top};
  POINT src = {0, 0};
  SIZE size = {width, height};
  BLENDFUNCTION blend = {};
  blend.BlendOp = AC_SRC_OVER;
  blend.SourceConstantAlpha = 255;
  blend.AlphaFormat = AC_SRC_ALPHA;
  UpdateLayeredWindow(hwnd_, screen_dc, &dst, &size, mem_dc, &src, 0, &blend,
                      ULW_ALPHA);

  SelectObject(mem_dc, old_bmp);
  DeleteObject(dib);
  DeleteDC(mem_dc);
  ReleaseDC(nullptr, screen_dc);
}
