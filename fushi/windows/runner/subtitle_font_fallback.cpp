#include "subtitle_font_fallback.h"

#include <wchar.h>

#include <cstdlib>
#include <utility>

namespace fushi {
namespace subtitle_font_fallback {
namespace {

using Microsoft::WRL::ComPtr;

// libass `FALLBACK_DEFAULT_FONT`。
constexpr wchar_t kFallbackBaseFamily[] = L"Arial";

constexpr int kRequestRegular = 400;  // ASS Bold=0
constexpr int kRequestBold = 700;     // ASS Bold=1

std::wstring LocalizedString(IDWriteLocalizedStrings* names, UINT32 index) {
  UINT32 length = 0;
  if (names == nullptr || FAILED(names->GetStringLength(index, &length))) {
    return std::wstring();
  }
  std::wstring out(static_cast<size_t>(length) + 1, L'\0');
  if (FAILED(names->GetString(index, out.data(), length + 1))) {
    return std::wstring();
  }
  out.resize(length);
  return out;
}

// Skia 的 DirectWrite 字体管理器按 WWS 族名匹配：取 en-us 名，没有就第一个
// （与 system_font_list.cpp 的 listSystemFonts 同一口径）。
std::wstring WwsFamilyName(IDWriteFontFamily* family) {
  ComPtr<IDWriteLocalizedStrings> names;
  if (family == nullptr || FAILED(family->GetFamilyNames(&names)) ||
      names == nullptr || names->GetCount() == 0) {
    return std::wstring();
  }
  UINT32 index = 0;
  BOOL exists = FALSE;
  if (FAILED(names->FindLocaleName(L"en-us", &index, &exists)) || !exists) {
    index = 0;
  }
  return LocalizedString(names.Get(), index);
}

// libass get_fallback 的命名：先取 DWRITE_INFORMATIONAL_STRING_WIN32_FAMILY_NAMES
// 的第 0 条，没有再取字体族名的第 0 条。
std::wstring Win32FamilyName(IDWriteFont* font) {
  ComPtr<IDWriteLocalizedStrings> names;
  BOOL exists = FALSE;
  if (SUCCEEDED(font->GetInformationalStrings(
          DWRITE_INFORMATIONAL_STRING_WIN32_FAMILY_NAMES, &names, &exists)) &&
      exists && names != nullptr && names->GetCount() > 0) {
    std::wstring name = LocalizedString(names.Get(), 0);
    if (!name.empty()) {
      return name;
    }
  }
  ComPtr<IDWriteFontFamily> family;
  ComPtr<IDWriteLocalizedStrings> family_names;
  if (SUCCEEDED(font->GetFontFamily(&family)) && family != nullptr &&
      SUCCEEDED(family->GetFamilyNames(&family_names)) &&
      family_names != nullptr && family_names->GetCount() > 0) {
    return LocalizedString(family_names.Get(), 0);
  }
  return std::wstring();
}

uint16_t ReadBigEndian16(const void* data, uint32_t size, uint32_t offset) {
  if (data == nullptr || offset + 2 > size) {
    return 0;
  }
  const auto* bytes = static_cast<const uint8_t*>(data) + offset;
  return static_cast<uint16_t>((bytes[0] << 8) | bytes[1]);
}

// FreeType 的 FT_STYLE_FLAG_BOLD：有 OS/2 表时看 fsSelection bit 5，否则看
// head.macStyle bit 0（sfnt_load_face 的同一顺序）。
bool FlaggedBold(IDWriteFont* font) {
  ComPtr<IDWriteFontFace> face;
  if (FAILED(font->CreateFontFace(&face)) || face == nullptr) {
    return false;
  }
  const void* data = nullptr;
  UINT32 size = 0;
  void* context = nullptr;
  BOOL exists = FALSE;
  if (SUCCEEDED(face->TryGetFontTable(DWRITE_MAKE_OPENTYPE_TAG('O', 'S', '/', '2'),
                                      &data, &size, &context, &exists)) &&
      exists) {
    const bool bold = (ReadBigEndian16(data, size, 62) & 0x20) != 0;
    face->ReleaseFontTable(context);
    return bold;
  }
  if (SUCCEEDED(face->TryGetFontTable(DWRITE_MAKE_OPENTYPE_TAG('h', 'e', 'a', 'd'),
                                      &data, &size, &context, &exists)) &&
      exists) {
    const bool bold = (ReadBigEndian16(data, size, 44) & 0x1) != 0;
    face->ReleaseFontTable(context);
    return bold;
  }
  return false;
}

FaceTraits TraitsOf(IDWriteFont* font) {
  FaceTraits traits;
  traits.weight = static_cast<int>(font->GetWeight());
  traits.italic = font->GetStyle() != DWRITE_FONT_STYLE_NORMAL;
  traits.flagged_bold = FlaggedBold(font);
  return traits;
}

// libass FallbackLogTextRenderer：Draw 时只记下 DirectWrite 用来画字形的字体。
class FallbackLogRenderer final : public IDWriteTextRenderer {
 public:
  explicit FallbackLogRenderer(IDWriteFontCollection* collection)
      : collection_(collection) {}

  ComPtr<IDWriteFont> TakeFont() { return std::move(font_); }

  // IUnknown：对象只活在栈上，引用计数不管理生命周期。
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** object) override {
    if (object == nullptr) {
      return E_POINTER;
    }
    if (riid == __uuidof(IDWriteTextRenderer) ||
        riid == __uuidof(IDWritePixelSnapping) || riid == __uuidof(IUnknown)) {
      *object = static_cast<IDWriteTextRenderer*>(this);
      return S_OK;
    }
    *object = nullptr;
    return E_NOINTERFACE;
  }
  ULONG STDMETHODCALLTYPE AddRef() override { return 1; }
  ULONG STDMETHODCALLTYPE Release() override { return 1; }

  // IDWritePixelSnapping
  HRESULT STDMETHODCALLTYPE IsPixelSnappingDisabled(void*,
                                                    BOOL* disabled) override {
    *disabled = TRUE;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE GetCurrentTransform(
      void*, DWRITE_MATRIX* transform) override {
    *transform = DWRITE_MATRIX{1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f};
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE GetPixelsPerDip(void*, FLOAT* pixels) override {
    *pixels = 1.0f;
    return S_OK;
  }

  // IDWriteTextRenderer
  HRESULT STDMETHODCALLTYPE DrawGlyphRun(
      void*, FLOAT, FLOAT, DWRITE_MEASURING_MODE,
      const DWRITE_GLYPH_RUN* glyph_run, const DWRITE_GLYPH_RUN_DESCRIPTION*,
      IUnknown*) override {
    if (glyph_run == nullptr || glyph_run->fontFace == nullptr) {
      return E_FAIL;
    }
    ComPtr<IDWriteFont> font;
    if (FAILED(collection_->GetFontFromFontFace(glyph_run->fontFace, &font)) ||
        font == nullptr) {
      return E_FAIL;
    }
    font_ = std::move(font);
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE DrawUnderline(void*, FLOAT, FLOAT,
                                          const DWRITE_UNDERLINE*,
                                          IUnknown*) override {
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE DrawStrikethrough(void*, FLOAT, FLOAT,
                                              const DWRITE_STRIKETHROUGH*,
                                              IUnknown*) override {
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE DrawInlineObject(void*, FLOAT, FLOAT,
                                             IDWriteInlineObject*, BOOL, BOOL,
                                             IUnknown*) override {
    return S_OK;
  }

 private:
  IDWriteFontCollection* collection_;
  ComPtr<IDWriteFont> font_;
};

}  // namespace

int LibassSimilarity(const FaceTraits& face, int requested_weight,
                     bool requested_italic) {
  int score = 0;
  if (requested_italic && !face.italic) {
    score += 1;
  } else if (!requested_italic && face.italic) {
    score += 4;
  }
  int face_weight = face.weight;
  // 作者要的比面粗出 150 以上、面又没标粗体：libass 会合成加粗，按加粗后的
  // 视觉字重（+120）计距离。
  if (requested_weight > face_weight + 150 && !face.flagged_bold) {
    face_weight += 120;
  }
  score += (73 * std::abs(face_weight - requested_weight)) / 256;
  return score;
}

int PickLibassFace(const std::vector<FaceTraits>& faces, int requested_weight,
                   bool requested_italic) {
  int best = -1;
  int best_score = 0;
  for (size_t index = 0; index < faces.size(); ++index) {
    const int score =
        LibassSimilarity(faces[index], requested_weight, requested_italic);
    if (best < 0 || score < best_score) {
      best = static_cast<int>(index);
      best_score = score;
    }
  }
  return best;
}

Resolver::Resolver() = default;

bool Resolver::EnsureFactory() {
  if (factory_ != nullptr) {
    return true;
  }
  if (factory_failed_) {
    return false;
  }
  if (FAILED(DWriteCreateFactory(
          DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
          reinterpret_cast<IUnknown**>(factory_.GetAddressOf()))) ||
      factory_ == nullptr ||
      FAILED(factory_->GetSystemFontCollection(&collection_, FALSE)) ||
      collection_ == nullptr) {
    factory_.Reset();
    collection_.Reset();
    factory_failed_ = true;
    return false;
  }
  return true;
}

ComPtr<IDWriteFont> Resolver::GetFallback(uint32_t codepoint) {
  ComPtr<IDWriteTextFormat> format;
  if (FAILED(factory_->CreateTextFormat(
          kFallbackBaseFamily, nullptr, DWRITE_FONT_WEIGHT_MEDIUM,
          DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, 1.0f, L"",
          &format)) ||
      format == nullptr) {
    return nullptr;
  }
  wchar_t text[2] = {0, 0};
  UINT32 length = 1;
  if (codepoint >= 0x10000) {
    const uint32_t value = codepoint - 0x10000;
    text[0] = static_cast<wchar_t>(0xD800 + (value >> 10));
    text[1] = static_cast<wchar_t>(0xDC00 + (value & 0x3FF));
    length = 2;
  } else {
    text[0] = static_cast<wchar_t>(codepoint);
  }
  ComPtr<IDWriteTextLayout> layout;
  if (FAILED(factory_->CreateTextLayout(text, length, format.Get(), 0.0f, 0.0f,
                                        &layout)) ||
      layout == nullptr) {
    return nullptr;
  }
  FallbackLogRenderer renderer(collection_.Get());
  if (FAILED(layout->Draw(nullptr, &renderer, 0.0f, 0.0f))) {
    return nullptr;
  }
  ComPtr<IDWriteFont> font = renderer.TakeFont();
  if (font == nullptr) {
    return nullptr;
  }
  if (codepoint > 0) {
    BOOL has = FALSE;
    if (FAILED(font->HasCharacter(codepoint, &has)) || !has) {
      return nullptr;
    }
  }
  return font;
}

int Resolver::AddFace(IDWriteFont* picked) {
  const std::wstring win32_family = Win32FamilyName(picked);
  if (win32_family.empty()) {
    return -1;
  }
  for (size_t index = 0; index < entries_.size(); ++index) {
    if (_wcsicmp(entries_[index].face.win32_family.c_str(),
                 win32_family.c_str()) == 0) {
      return static_cast<int>(index);
    }
  }
  ComPtr<IDWriteFontFamily> family;
  if (FAILED(picked->GetFontFamily(&family)) || family == nullptr) {
    return -1;
  }
  // libass 的 select_font 只在这个 Win32 族里挑面；Win32 族是 WWS 族的子集，
  // 在 WWS 族里按 Win32 族名筛出成员。
  std::vector<ComPtr<IDWriteFont>> members;
  std::vector<FaceTraits> traits;
  const UINT32 count = family->GetFontCount();
  for (UINT32 index = 0; index < count; ++index) {
    ComPtr<IDWriteFont> font;
    if (FAILED(family->GetFont(index, &font)) || font == nullptr) {
      continue;
    }
    if (font->GetSimulations() != DWRITE_FONT_SIMULATIONS_NONE) {
      continue;
    }
    if (_wcsicmp(Win32FamilyName(font.Get()).c_str(), win32_family.c_str()) !=
        0) {
      continue;
    }
    traits.push_back(TraitsOf(font.Get()));
    members.push_back(std::move(font));
  }
  if (members.empty()) {
    traits.push_back(TraitsOf(picked));
    members.emplace_back(picked);
  }
  const int regular = PickLibassFace(traits, kRequestRegular, false);
  const int bold = PickLibassFace(traits, kRequestBold, false);
  Entry entry;
  entry.face.family = WwsFamilyName(family.Get());
  entry.face.win32_family = win32_family;
  entry.face.regular_weight = traits[static_cast<size_t>(regular)].weight;
  entry.face.bold_weight = traits[static_cast<size_t>(bold)].weight;
  entry.regular_font = members[static_cast<size_t>(regular)];
  if (entry.face.family.empty()) {
    return -1;
  }
  faces_.push_back(entry.face);
  entries_.push_back(std::move(entry));
  return static_cast<int>(entries_.size() - 1);
}

int Resolver::ResolveOne(uint32_t codepoint) {
  // libass：已有 face 按加入顺序查 cmap，第一个有这个字的就用。
  for (size_t index = 0; index < entries_.size(); ++index) {
    BOOL has = FALSE;
    if (SUCCEEDED(entries_[index].regular_font->HasCharacter(codepoint,
                                                             &has)) &&
        has) {
      return static_cast<int>(index);
    }
  }
  ComPtr<IDWriteFont> picked = GetFallback(codepoint);
  if (picked == nullptr) {
    return -1;
  }
  return AddFace(picked.Get());
}

std::vector<int> Resolver::Resolve(const std::vector<uint32_t>& codepoints) {
  std::vector<int> out(codepoints.size(), -1);
  if (!EnsureFactory()) {
    return out;
  }
  if (!base_attempted_) {
    // ASS_Font 的第一个 face：get_fallback(…, 0)，即 Arial 自身。
    base_attempted_ = true;
    ComPtr<IDWriteFont> base = GetFallback(0);
    if (base != nullptr) {
      AddFace(base.Get());
    }
  }
  for (size_t index = 0; index < codepoints.size(); ++index) {
    const uint32_t codepoint = codepoints[index];
    if (codepoint == 0 || codepoint > 0x10FFFF ||
        (codepoint >= 0xD800 && codepoint <= 0xDFFF)) {
      continue;
    }
    out[index] = ResolveOne(codepoint);
  }
  return out;
}

}  // namespace subtitle_font_fallback
}  // namespace fushi
