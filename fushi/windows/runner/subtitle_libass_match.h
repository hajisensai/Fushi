#ifndef RUNNER_SUBTITLE_LIBASS_MATCH_H_
#define RUNNER_SUBTITLE_LIBASS_MATCH_H_

// ASS 缺字体系统回退里 libass 的「族内选面」纯逻辑（无平台调用）：
// `ass_fontselect.c::font_attributes_similarity` 与 select_font 的取最小分规则。
// Windows（DirectWrite，subtitle_font_fallback.cpp）与 Linux（fontconfig，
// linux/runner/subtitle_font_fallback.cc）共用这一份；macOS 的 Swift 版
// （macos/Runner/FushiSubtitleFontFallback.swift）逐字同式，源码守卫
// test/media/video/subtitle_font_fallback_native_guard_test.dart 钉住三份的系数。

#include <cstdint>
#include <cstdlib>
#include <vector>

namespace fushi {
namespace subtitle_font_fallback {

// 一个候选面在 libass 匹配里需要的属性。
struct FaceTraits {
  int weight = 400;
  bool italic = false;
  // FreeType 的 FT_STYLE_FLAG_BOLD：有 OS/2 表时取 fsSelection bit 5，
  // 否则取 head.macStyle bit 0。fontconfig 提供者的元数据里恒为 false。
  bool flagged_bold = false;
};

// libass `font_attributes_similarity`（越小越像；只含字重与斜体两项，族名已在
// 调用前筛过）。
inline int LibassSimilarity(const FaceTraits& face, int requested_weight,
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

// 在 [faces] 里按 [LibassSimilarity] 选最像的一个，返回下标；同分取先出现的
// （libass 按数据库顺序遍历、严格小于才替换）。[faces] 为空返回 -1。
inline int PickLibassFace(const std::vector<FaceTraits>& faces,
                          int requested_weight, bool requested_italic) {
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

// 码位能不能拿去问系统回退（0、代理区、越界一律不问，答 -1）。
inline bool IsQueryableCodepoint(uint32_t codepoint) {
  return codepoint != 0 && codepoint <= 0x10FFFF &&
         !(codepoint >= 0xD800 && codepoint <= 0xDFFF);
}

}  // namespace subtitle_font_fallback
}  // namespace fushi

#endif  // RUNNER_SUBTITLE_LIBASS_MATCH_H_
