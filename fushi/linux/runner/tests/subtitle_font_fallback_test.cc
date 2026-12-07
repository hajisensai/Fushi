#undef NDEBUG

#include "../subtitle_font_fallback.h"

#include <strings.h>

#include <cassert>
#include <cstdint>
#include <iostream>
#include <vector>

namespace {
namespace fallback = fushi::subtitle_font_fallback;

void TestLibassSimilarity() {
  // 只有一个面的族：400 / 700 请求都只能落到它（libass 不会跨族换面）。
  const std::vector<fallback::FaceTraits> single = {{600, false, false}};
  assert(fallback::PickLibassFace(single, 400, false) == 0);
  assert(fallback::PickLibassFace(single, 700, false) == 0);

  // 常规 + 粗体：400 → 常规，700 → 粗体（fontconfig 不给粗体标志，700 面
  // 照样按字重距离胜出）。
  const std::vector<fallback::FaceTraits> regular_bold = {
      {400, false, false}, {700, false, false}};
  assert(fallback::PickLibassFace(regular_bold, 400, false) == 0);
  assert(fallback::PickLibassFace(regular_bold, 700, false) == 1);

  // 斜体面对非斜体请求罚 4，对斜体请求的非斜体面罚 1。
  const std::vector<fallback::FaceTraits> italic_first = {
      {400, true, false}, {400, false, false}};
  assert(fallback::PickLibassFace(italic_first, 400, false) == 1);
  assert(fallback::LibassSimilarity({400, false, false}, 400, true) == 1);
  assert(fallback::LibassSimilarity({400, true, false}, 400, false) == 4);

  // 合成加粗偏移：700 请求遇到没标粗体的 400 面，按 520 计距离。
  assert(fallback::LibassSimilarity({400, false, false}, 700, false) ==
         (73 * 180) / 256);

  // 同分取先出现的。
  const std::vector<fallback::FaceTraits> tie = {{300, false, false},
                                                 {500, false, false}};
  assert(fallback::PickLibassFace(tie, 400, false) == 0);
  assert(fallback::PickLibassFace({}, 400, false) == -1);

  // FC_WEIGHT → OpenType 字重（libass scan_fonts 同式）。
  assert(fallback::OpenTypeWeightOf(FC_WEIGHT_REGULAR) == 400);
  assert(fallback::OpenTypeWeightOf(FC_WEIGHT_BOLD) == 700);
}

void TestResolverAgainstSystemFonts() {
  fallback::Resolver resolver;
  // A、あ、A（重复）。
  const std::vector<uint32_t> codepoints = {0x41, 0x3042, 0x41};
  const std::vector<int> first = resolver.Resolve(codepoints);
  assert(first.size() == codepoints.size());
  const auto& faces = resolver.faces();
  if (faces.empty()) {
    // 构建机一个轮廓字体都没有：只能验证「答不上来就全 -1」。
    assert(first == std::vector<int>({-1, -1, -1}));
    std::cout << "subtitle_font_fallback_test: no outline fonts, "
                 "system checks skipped"
              << std::endl;
    return;
  }
  // 基底 face 是 get_fallback(0) = 默认 sans-serif 列表之首；拉丁字母留在它上面，
  // 同一码位两次结果一致。
  assert(first[0] == 0);
  assert(first[2] == 0);
  // 假名：落到某个 face，或系统里没有日文字体时 -1（基底本身带假名时就是 0）。
  assert(first[1] >= -1 && first[1] < static_cast<int>(faces.size()));
  std::cout << "subtitle_font_fallback_test: A/あ -> " << first[0] << "/"
            << first[1] << std::endl;
  for (const fallback::FallbackFace& face : faces) {
    std::cout << "  face " << face.family << " " << face.regular_weight << "/"
              << face.bold_weight << std::endl;
    assert(!face.family.empty());
    assert(strcasecmp(face.family.c_str(), face.libass_family.c_str()) == 0);
    assert(face.regular_weight >= 100 && face.regular_weight <= 1000);
    assert(face.bold_weight >= face.regular_weight);
  }

  // face 列表只追加、下标不变：再问一次同样的码位，结果与第一次一致，不新增 face。
  const size_t face_count = faces.size();
  const std::vector<int> second = resolver.Resolve(codepoints);
  assert(second == first);
  assert(resolver.faces().size() == face_count);

  // 非法码位（0、代理区、越界）一律 -1，不建 face。
  const std::vector<int> invalid = resolver.Resolve({0u, 0xD800u, 0x110000u});
  assert(invalid == std::vector<int>({-1, -1, -1}));
  assert(resolver.faces().size() == face_count);
}

}  // namespace

int main() {
  TestLibassSimilarity();
  TestResolverAgainstSystemFonts();
  std::cout << "subtitle_font_fallback_test: ok" << std::endl;
  return 0;
}
