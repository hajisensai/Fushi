#ifndef RUNNER_SUBTITLE_FONT_FALLBACK_H_
#define RUNNER_SUBTITLE_FONT_FALLBACK_H_

// ASS 字幕「作者字体缺失」时的系统回退查询，照 libass 的 fontconfig 字体提供者
// （`ass_fontconfig.c::get_fallback` / `cache_fallbacks` / `scan_fonts` +
// `ass_fontselect.c::font_attributes_similarity`）实现，让 Fushi 自绘字幕选到的
// 回退字体、字重与同机 mpv（libass）一致（拍板台 design-ass-font-fallback-mac-linux；
// Windows 的 DirectWrite 版见 `windows/runner/subtitle_font_fallback.h`，三端同一
// 通道契约 `resolveFallbackFaces`）。
//
// libass 的做法：
//   1. 回退列表只建一次：`sans-serif` + FC_OUTLINE 的 pattern，过
//      FcConfigSubstitute / FcDefaultSubstitute，删掉 FC_LANG（不让 locale 影响
//      排序），FcFontSort(trim = true)，同时得到全部字体字符集的并集。
//   2. get_fallback(…, 0) 返回列表第一个字体的 FC_FAMILY[0]；码位 > 0 时并集里没有
//      就 NULL，否则按列表顺序取第一个 FC_CHARSET 含它的字体的 FC_FAMILY[0]。
//   3. ASS_Font 的第一个 face 码位是 0（基底 = 默认 sans-serif），之后每个字形先按
//      加入顺序在已有 face 里查 cmap，都没有才 get_fallback 并追加新 face。
//   4. 选 face 时在 FC_FAMILY 任一值等于该族名的全部轮廓字体里按
//      font_attributes_similarity 取最像的（ASS Bold=0 → 400，Bold=1 → 700）；
//      字重 = FcWeightToOpenTypeDouble(FC_WEIGHT) + 0.5，斜体 = FC_SLANT ≥ ITALIC，
//      fontconfig 提供者不给粗体标志（只靠字重）。
//
// libass 与 Skia（Flutter 的 fontconfig 字体管理器）都各自 FcInitLoadConfig 一份
// 配置，不看进程「当前」配置（悬浮歌词往当前配置里注册的应用字体两边都看不到），
// 这里同样自建一份。族名就是 FC_FAMILY[0]：Skia 按族名 + 字重匹配时落到同一个面。

#include <fontconfig/fontconfig.h>

#include <cstdint>
#include <string>
#include <vector>

namespace fushi {
namespace subtitle_font_fallback {

// 一个候选面在 libass 匹配里需要的属性。
struct FaceTraits {
  int weight = 400;
  bool italic = false;
  // FreeType 的 FT_STYLE_FLAG_BOLD。fontconfig 提供者的元数据里恒为 false。
  bool flagged_bold = false;
};

// libass `font_attributes_similarity`（越小越像；只含字重与斜体两项，族名已在
// 调用前筛过）。与 Windows / macOS 实现逐字同式。
int LibassSimilarity(const FaceTraits& face, int requested_weight,
                     bool requested_italic);

// 在 [faces] 里按 [LibassSimilarity] 选最像的一个，返回下标；同分取先出现的。
// [faces] 为空返回 -1。
int PickLibassFace(const std::vector<FaceTraits>& faces, int requested_weight,
                   bool requested_italic);

// FC_WEIGHT → libass 用的 OpenType 字重（FcWeightToOpenTypeDouble + 0.5 取整）。
int OpenTypeWeightOf(double fc_weight);

// 一个回退 face（libass faces[] 里的一项）。
struct FallbackFace {
  // Skia 匹配用的族名（= FC_FAMILY[0]）。
  std::string family;
  // libass get_fallback 的返回值（fontconfig 上与 [family] 相同，诊断用）。
  std::string libass_family;
  // libass 在该族里对请求字重 400 / 700（非斜体）选中的面的字重。
  int regular_weight = 400;
  int bold_weight = 700;
};

// 进程内的 face 列表与重放逻辑。只在一个线程上用（平台线程）。
class Resolver {
 public:
  Resolver();
  ~Resolver();
  Resolver(const Resolver&) = delete;
  Resolver& operator=(const Resolver&) = delete;

  // 依次解析 [codepoints]（调用方按字幕文本出现顺序给），返回每个码位落到的
  // face 下标（-1 = 系统里没有任何字体能画它，或 fontconfig 不可用）。
  // 新 face 追加到 [faces] 末尾，已有下标永远不变。
  std::vector<int> Resolve(const std::vector<uint32_t>& codepoints);

  const std::vector<FallbackFace>& faces() const { return faces_; }

 private:
  struct Entry {
    FallbackFace face;
    // libass 用来查 cmap 的那个面（对请求字重 400 选中的面）的字符集（自有拷贝）。
    FcCharSet* charset = nullptr;
  };

  bool EnsureConfig();
  // libass get_fallback：返回族名，没有就空串。
  std::string GetFallback(uint32_t codepoint);
  // 把 get_fallback 得到的族按 libass 规则落成一个 face（同族已在列表里就复用），
  // 返回下标；失败 -1。
  int AddFace(const std::string& family);
  int ResolveOne(uint32_t codepoint);

  FcConfig* config_ = nullptr;
  bool config_failed_ = false;
  // libass cache_fallbacks 的结果：排好序的回退字体与它们字符集的并集。
  FcFontSet* fallbacks_ = nullptr;
  FcCharSet* fallback_chars_ = nullptr;
  bool base_attempted_ = false;
  std::vector<Entry> entries_;
  std::vector<FallbackFace> faces_;
};

}  // namespace subtitle_font_fallback
}  // namespace fushi

#endif  // RUNNER_SUBTITLE_FONT_FALLBACK_H_
