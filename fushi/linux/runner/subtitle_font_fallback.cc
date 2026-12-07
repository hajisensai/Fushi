#include "subtitle_font_fallback.h"

#include <strings.h>

#include <cstdlib>
#include <utility>

namespace fushi {
namespace subtitle_font_fallback {
namespace {

constexpr int kRequestRegular = 400;  // ASS Bold=0
constexpr int kRequestBold = 700;     // ASS Bold=1

// libass cache_fallbacks 的基底族。
constexpr char kFallbackBaseFamily[] = "sans-serif";

// pattern 的 FC_FAMILY 任一值与 [family] 相同（libass 按 families[] 全部值比较，
// 不分大小写）。
bool HasFamily(FcPattern* pattern, const std::string& family) {
  FcChar8* value = nullptr;
  for (int index = 0;
       FcPatternGetString(pattern, FC_FAMILY, index, &value) == FcResultMatch;
       ++index) {
    if (value != nullptr &&
        strcasecmp(reinterpret_cast<const char*>(value), family.c_str()) == 0) {
      return true;
    }
  }
  return false;
}

std::string FirstFamily(FcPattern* pattern) {
  FcChar8* value = nullptr;
  if (FcPatternGetString(pattern, FC_FAMILY, 0, &value) != FcResultMatch ||
      value == nullptr) {
    return std::string();
  }
  return std::string(reinterpret_cast<const char*>(value));
}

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

int OpenTypeWeightOf(double fc_weight) {
#if FC_VERSION >= 21292
  return static_cast<int>(FcWeightToOpenTypeDouble(fc_weight) + 0.5);
#else
  return static_cast<int>(FcWeightToOpenType(static_cast<int>(fc_weight + 0.5)) +
                          0.5);
#endif
}

Resolver::Resolver() = default;

Resolver::~Resolver() {
  for (Entry& entry : entries_) {
    if (entry.charset != nullptr) {
      FcCharSetDestroy(entry.charset);
    }
  }
  if (fallback_chars_ != nullptr) {
    FcCharSetDestroy(fallback_chars_);
  }
  if (fallbacks_ != nullptr) {
    FcFontSetDestroy(fallbacks_);
  }
  if (config_ != nullptr) {
    FcConfigDestroy(config_);
  }
}

bool Resolver::EnsureConfig() {
  if (config_ != nullptr) {
    return true;
  }
  if (config_failed_) {
    return false;
  }
  config_ = FcInitLoadConfigAndFonts();
  if (config_ == nullptr) {
    config_failed_ = true;
    return false;
  }
  // libass cache_fallbacks。
  FcPattern* pattern = FcPatternCreate();
  if (pattern != nullptr) {
    FcPatternAddString(pattern, FC_FAMILY,
                       reinterpret_cast<const FcChar8*>(kFallbackBaseFamily));
    FcPatternAddBool(pattern, FC_OUTLINE, FcTrue);
    FcConfigSubstitute(config_, pattern, FcMatchPattern);
    FcDefaultSubstitute(pattern);
    FcPatternDel(pattern, FC_LANG);
    FcResult result = FcResultNoMatch;
    fallbacks_ =
        FcFontSort(config_, pattern, FcTrue, &fallback_chars_, &result);
    FcPatternDestroy(pattern);
  }
  return true;
}

std::string Resolver::GetFallback(uint32_t codepoint) {
  if (fallbacks_ == nullptr || fallbacks_->nfont <= 0) {
    return std::string();
  }
  if (codepoint == 0) {
    return FirstFamily(fallbacks_->fonts[0]);
  }
  if (fallback_chars_ == nullptr ||
      !FcCharSetHasChar(fallback_chars_, codepoint)) {
    return std::string();
  }
  for (int index = 0; index < fallbacks_->nfont; ++index) {
    FcPattern* font = fallbacks_->fonts[index];
    FcCharSet* charset = nullptr;
    if (FcPatternGetCharSet(font, FC_CHARSET, 0, &charset) == FcResultMatch &&
        charset != nullptr && FcCharSetHasChar(charset, codepoint)) {
      return FirstFamily(font);
    }
  }
  return std::string();
}

int Resolver::AddFace(const std::string& family) {
  if (family.empty()) {
    return -1;
  }
  for (size_t index = 0; index < entries_.size(); ++index) {
    if (strcasecmp(entries_[index].face.libass_family.c_str(),
                   family.c_str()) == 0) {
      return static_cast<int>(index);
    }
  }
  // libass scan_fonts 收进库的面：轮廓字体，且 FC_SLANT / FC_WEIGHT / FC_INDEX /
  // FC_FILE 都取得到；select_font 再按族名（families[] 任一值）筛。
  FcPattern* pattern = FcPatternCreate();
  FcObjectSet* objects =
      FcObjectSetBuild(FC_FAMILY, FC_WEIGHT, FC_SLANT, FC_INDEX, FC_FILE,
                       FC_CHARSET, FC_OUTLINE, nullptr);
  if (pattern == nullptr || objects == nullptr) {
    if (pattern != nullptr) FcPatternDestroy(pattern);
    if (objects != nullptr) FcObjectSetDestroy(objects);
    return -1;
  }
  FcPatternAddString(pattern, FC_FAMILY,
                     reinterpret_cast<const FcChar8*>(family.c_str()));
  FcPatternAddBool(pattern, FC_OUTLINE, FcTrue);
  FcFontSet* listed = FcFontList(config_, pattern, objects);
  FcObjectSetDestroy(objects);
  FcPatternDestroy(pattern);

  std::vector<FaceTraits> traits;
  std::vector<FcCharSet*> charsets;
  if (listed != nullptr) {
    for (int index = 0; index < listed->nfont; ++index) {
      FcPattern* font = listed->fonts[index];
      FcBool outline = FcFalse;
      if (FcPatternGetBool(font, FC_OUTLINE, 0, &outline) != FcResultMatch ||
          !outline || !HasFamily(font, family)) {
        continue;
      }
      int slant = 0;
      int face_index = 0;
      double weight = 0;
      FcChar8* file = nullptr;
      if (FcPatternGetInteger(font, FC_SLANT, 0, &slant) != FcResultMatch ||
          FcPatternGetInteger(font, FC_INDEX, 0, &face_index) !=
              FcResultMatch ||
          FcPatternGetDouble(font, FC_WEIGHT, 0, &weight) != FcResultMatch ||
          FcPatternGetString(font, FC_FILE, 0, &file) != FcResultMatch) {
        continue;
      }
      FaceTraits face;
      face.weight = OpenTypeWeightOf(weight);
      face.italic = slant >= FC_SLANT_ITALIC;
      face.flagged_bold = false;
      FcCharSet* charset = nullptr;
      FcPatternGetCharSet(font, FC_CHARSET, 0, &charset);
      traits.push_back(face);
      charsets.push_back(charset);
    }
  }
  if (traits.empty()) {
    if (listed != nullptr) FcFontSetDestroy(listed);
    return -1;
  }
  const int regular = PickLibassFace(traits, kRequestRegular, false);
  const int bold = PickLibassFace(traits, kRequestBold, false);
  Entry entry;
  entry.face.family = family;
  entry.face.libass_family = family;
  entry.face.regular_weight = traits[static_cast<size_t>(regular)].weight;
  entry.face.bold_weight = traits[static_cast<size_t>(bold)].weight;
  FcCharSet* regular_charset = charsets[static_cast<size_t>(regular)];
  entry.charset =
      regular_charset != nullptr ? FcCharSetCopy(regular_charset) : nullptr;
  FcFontSetDestroy(listed);
  faces_.push_back(entry.face);
  entries_.push_back(std::move(entry));
  return static_cast<int>(entries_.size() - 1);
}

int Resolver::ResolveOne(uint32_t codepoint) {
  // libass：已有 face 按加入顺序查 cmap，第一个有这个字的就用。
  for (size_t index = 0; index < entries_.size(); ++index) {
    if (entries_[index].charset != nullptr &&
        FcCharSetHasChar(entries_[index].charset, codepoint)) {
      return static_cast<int>(index);
    }
  }
  const std::string family = GetFallback(codepoint);
  if (family.empty()) {
    return -1;
  }
  const int index = AddFace(family);
  if (index < 0) {
    return -1;
  }
  // libass select_font 还要 check_glyph：族里选中的面没有这个字就不用它。
  const FcCharSet* charset = entries_[static_cast<size_t>(index)].charset;
  if (charset == nullptr || !FcCharSetHasChar(charset, codepoint)) {
    return -1;
  }
  return index;
}

std::vector<int> Resolver::Resolve(const std::vector<uint32_t>& codepoints) {
  std::vector<int> out(codepoints.size(), -1);
  if (!EnsureConfig()) {
    return out;
  }
  if (!base_attempted_) {
    // ASS_Font 的第一个 face：get_fallback(…, 0)，即默认 sans-serif 列表之首。
    base_attempted_ = true;
    AddFace(GetFallback(0));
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
