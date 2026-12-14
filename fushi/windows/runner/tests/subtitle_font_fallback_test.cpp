#undef NDEBUG

#include "../subtitle_font_fallback.h"

#include <wchar.h>

#include <cassert>
#include <cstdint>
#include <iostream>
#include <vector>

namespace {
namespace fallback = fushi::subtitle_font_fallback;

void TestLibassSimilarity() {
  // Yu Gothic UI 的 Win32 族之一「Yu Gothic UI Semibold」只有 600 一个面：
  // 400 / 700 请求都只能落到它（libass 不会跨 Win32 族换面）。
  const std::vector<fallback::FaceTraits> semibold_only = {{600, false, false}};
  assert(fallback::PickLibassFace(semibold_only, 400, false) == 0);
  assert(fallback::PickLibassFace(semibold_only, 700, false) == 0);

  // 常规 + 粗体的 Win32 族：400 → 常规，700 → 粗体。
  const std::vector<fallback::FaceTraits> regular_bold = {
      {400, false, false}, {700, false, true}};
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
  assert(fallback::LibassSimilarity({400, false, true}, 700, false) ==
         (73 * 300) / 256);

  // 同分取先出现的。
  const std::vector<fallback::FaceTraits> tie = {{300, false, false},
                                                 {500, false, false}};
  assert(fallback::PickLibassFace(tie, 400, false) == 0);
  assert(fallback::PickLibassFace({}, 400, false) == -1);
}

void TestResolverAgainstSystemFonts() {
  fallback::Resolver resolver;
  // A、あ、漢、A（重复）。
  const std::vector<uint32_t> codepoints = {0x41, 0x3042, 0x6F22, 0x41};
  const std::vector<int> first = resolver.Resolve(codepoints);
  assert(first.size() == codepoints.size());
  const auto& faces = resolver.faces();
  // 基底 face 是 get_fallback(0) = Arial（Windows 自带）。
  assert(!faces.empty());
  assert(_wcsicmp(faces[0].family.c_str(), L"Arial") == 0);
  assert(_wcsicmp(faces[0].win32_family.c_str(), L"Arial") == 0);
  assert(faces[0].regular_weight == 400);
  assert(faces[0].bold_weight == 700);
  // 拉丁字母留在 Arial；同一码位两次结果一致。
  assert(first[0] == 0);
  assert(first[3] == 0);
  // 假名 / 汉字 Arial 没有，必须落到别的 face（Resolver 只收真有该字的面）。
  assert(first[1] > 0);
  assert(first[2] > 0);
  for (const fallback::FallbackFace& face : faces) {
    assert(!face.family.empty());
    assert(!face.win32_family.empty());
    assert(face.regular_weight >= 100 && face.regular_weight <= 950);
    assert(face.bold_weight >= face.regular_weight);
  }

  // face 列表只追加、下标不变：再问一次同样的码位，结果与第一次一致，
  // 不新增 face。
  const size_t face_count = faces.size();
  const std::vector<int> second = resolver.Resolve(codepoints);
  assert(second == first);
  assert(resolver.faces().size() == face_count);

  // 非法码位（0、代理区、越界）一律 -1，不建 face。
  const std::vector<int> invalid =
      resolver.Resolve({0u, 0xD800u, 0x110000u});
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
