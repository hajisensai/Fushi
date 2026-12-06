#ifndef RUNNER_SUBTITLE_FONT_FALLBACK_H_
#define RUNNER_SUBTITLE_FONT_FALLBACK_H_

// ASS 字幕「作者字体缺失」时的系统回退查询，照 libass 的 DirectWrite 字体提供者
// （`ass_directwrite.c::get_fallback` + `ass_fontselect.c::ass_font_select` /
// `font_attributes_similarity`）实现，让 Fushi 自绘字幕选到的回退字体、字重与
// mpv（libass）同一台机器上选到的一致（拍板台 design-ass-missing-font-fallback）。
//
// libass 的做法：
//   1. 作者字体与默认字体都匹配不到时，调 get_fallback(请求族名, 码位)：以
//      `Arial`、DWRITE_FONT_WEIGHT_MEDIUM、空 locale 建 TextFormat，把这个码位
//      排成单字 TextLayout，用一个只记录字体的 TextRenderer Draw 一遍，取
//      DirectWrite 实际用来画它的字体（码位 > 0 时还要 HasCharacter），返回该字体
//      的 Win32（GDI 兼容）族名。
//   2. ASS_Font 第一次建 face 时码位是 0，于是基底 face 是 DirectWrite 给 U+0000
//      的那个字体——即 Arial 本身；之后每个字形先按加入顺序在已有 face 里找
//      （FreeType cmap），都没有才对这个码位再 get_fallback 并追加新 face。
//   3. 选 face 时在该 Win32 族里按 font_attributes_similarity 取与请求字重 / 斜体
//      最接近的面（ASS Bold=0 → 400，Bold=1 → 700）。
//
// 本模块进程内保留一份「按加入顺序的 face 列表」（对应 libass 每个 ASS_Font 的
// faces[]），对每个新码位重放上面的 2：已有 face 覆盖就用它，否则 get_fallback
// 追加。Skia（Flutter 的 DirectWrite 字体管理器）按 WWS 族名 + 字重匹配，所以
// 每个 face 同时给出 WWS 族名与 libass 在该 Win32 族里对 400 / 700 选中的那个面
// 的字重，Dart 侧以「WWS 族名 + 该字重」请求就落到同一个面上。

#include <dwrite.h>
#include <windows.h>
#include <wrl/client.h>

#include <cstdint>
#include <string>
#include <vector>

namespace fushi {
namespace subtitle_font_fallback {

// 一个候选面在 libass 匹配里需要的属性。
struct FaceTraits {
  int weight = 400;
  bool italic = false;
  // FreeType 的 FT_STYLE_FLAG_BOLD：有 OS/2 表时取 fsSelection bit 5，
  // 否则取 head.macStyle bit 0。
  bool flagged_bold = false;
};

// libass `font_attributes_similarity`（越小越像；只含字重与斜体两项，族名已在
// 调用前筛过）。
int LibassSimilarity(const FaceTraits& face, int requested_weight,
                     bool requested_italic);

// 在 [faces] 里按 [LibassSimilarity] 选最像的一个，返回下标；同分取先出现的
// （libass 按数据库顺序遍历、严格小于才替换）。[faces] 为空返回 -1。
int PickLibassFace(const std::vector<FaceTraits>& faces, int requested_weight,
                   bool requested_italic);

// 一个回退 face（libass faces[] 里的一项）。
struct FallbackFace {
  // WWS 族名（en-us 本地化名，没有就第一个）——Skia DirectWrite 字体管理器
  // 按这个名字匹配，Dart 侧 TextStyle.fontFamily 用它。
  std::wstring family;
  // Win32（GDI 兼容）族名——libass get_fallback 的返回值，诊断与对照 mpv 日志用。
  std::wstring win32_family;
  // libass 在该 Win32 族里对请求字重 400 / 700（非斜体）选中的面的字重。
  int regular_weight = 400;
  int bold_weight = 700;
};

// 进程内的 face 列表与重放逻辑。只在一个线程上用（平台线程）。
class Resolver {
 public:
  Resolver();
  Resolver(const Resolver&) = delete;
  Resolver& operator=(const Resolver&) = delete;

  // 依次解析 [codepoints]（调用方按字幕文本出现顺序给），返回每个码位落到的
  // face 下标（-1 = 系统里没有任何字体能画它，或 DirectWrite 不可用）。
  // 新 face 追加到 [faces] 末尾，已有下标永远不变。
  std::vector<int> Resolve(const std::vector<uint32_t>& codepoints);

  const std::vector<FallbackFace>& faces() const { return faces_; }

 private:
  struct Entry {
    FallbackFace face;
    // libass 用来查 cmap 的那个面（对请求字重 400 选中的面）。
    Microsoft::WRL::ComPtr<IDWriteFont> regular_font;
  };

  bool EnsureFactory();
  // libass get_fallback：返回 DirectWrite 以 Arial/MEDIUM/空 locale 为基底画
  // [codepoint] 时实际用的字体；码位 > 0 时还要求它真有这个字。
  Microsoft::WRL::ComPtr<IDWriteFont> GetFallback(uint32_t codepoint);
  // 把 get_fallback 得到的字体按 libass 规则落成一个 face（同 Win32 族已在列表里
  // 就复用），返回下标；失败 -1。
  int AddFace(IDWriteFont* picked);
  int ResolveOne(uint32_t codepoint);

  Microsoft::WRL::ComPtr<IDWriteFactory> factory_;
  Microsoft::WRL::ComPtr<IDWriteFontCollection> collection_;
  bool factory_failed_ = false;
  bool base_attempted_ = false;
  std::vector<Entry> entries_;
  std::vector<FallbackFace> faces_;
};

}  // namespace subtitle_font_fallback
}  // namespace fushi

#endif  // RUNNER_SUBTITLE_FONT_FALLBACK_H_
