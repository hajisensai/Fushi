// 词头折叠 fold v3（text_processor::headword_fold，spec docs/specs/2026-12-10-mdx-browse-mode.md
// §3.2）的规则表：全半角、大小写、片→平、长音、浊点保留、拉丁变音、空白标点、ASCII 符号、
// 两级纯标点回退、非法 UTF-8；外加与 MDX StripKey 比较形（mdx_strip_key）的不变式：此形
// 相等且非空 ⇒ fold 相等（BUG-6053：`C` / `C++` / `C#`）。翻阅的前方一致与首字分段都建在这套规则上，规则一变 headwords.index 就要抬
// kHeadwordFoldVersion 重建——所以每条规则都钉一个例子。
//
// Usage: headword_fold_test  (no args) -> exit 0 PASS.
#include <cstdio>
#include <string>
#include <utility>
#include <vector>

#include "text_processor.hpp"

namespace {

int g_fail = 0;

void expect_fold(const std::string& in, const std::string& want, bool want_fallback = false) {
  bool fell_back = !want_fallback;
  const std::string got = text_processor::headword_fold(in, &fell_back);
  if (got != want || fell_back != want_fallback) {
    std::fprintf(stderr, "FAIL fold(\"%s\") = \"%s\" (fallback=%d), want \"%s\" (fallback=%d)\n", in.c_str(),
                 got.c_str(), fell_back ? 1 : 0, want.c_str(), want_fallback ? 1 : 0);
    ++g_fail;
  }
}

// StripKey 查词按 fold 在 headwords.index 定位候选、再用 mdx_strip_key 核对：两键 MDict 形
// 相等（非空）而 fold 不等，就互相查不到。
void expect_strip_implies_fold(const std::string& a, const std::string& b) {
  for (const bool case_sensitive : {true, false}) {
    const std::string sa = text_processor::mdx_strip_key(a, case_sensitive);
    const std::string sb = text_processor::mdx_strip_key(b, case_sensitive);
    if (sa != sb || sa.empty()) continue;
    if (text_processor::headword_fold(a) != text_processor::headword_fold(b)) {
      std::fprintf(stderr, "FAIL strip(\"%s\") == strip(\"%s\") (case_sensitive=%d) but folds differ\n", a.c_str(),
                   b.c_str(), case_sensitive ? 1 : 0);
      ++g_fail;
    }
    return;
  }
  std::fprintf(stderr, "FAIL fixture: \"%s\" and \"%s\" are not StripKey-equal\n", a.c_str(), b.c_str());
  ++g_fail;
}

}  // namespace

int main() {
  // 1. 非法 UTF-8 按 U+FFFD 参与折叠（U+FFFD 是 So 类，不删）。
  expect_fold("\xFF" "a", "\xEF\xBF\xBD" "a");
  expect_fold("x\xC3", "x\xEF\xBF\xBD");
  // 2. NFKC：全角拉丁 / 数字、半角片假名、兼容字。
  expect_fold("ＡＢＣ", "abc");
  expect_fold("１２３", "123");
  expect_fold("ｶﾞｷﾞ", "がぎ");
  expect_fold("ﾊﾟﾝ", "ぱん");
  expect_fold("Ⅻ", "xii");
  expect_fold("㍿", "株式会社");
  // 3. 大小写折叠（不止 ASCII）。
  expect_fold("Apple", "apple");
  expect_fold("ΣΟΦΙΑ", "σοφια");
  expect_fold("Straße", "strasse");
  expect_fold("ДОМ", "дом");
  // 4. 去拉丁变音，保留假名浊点 / 半浊点。
  expect_fold("café", "cafe");
  expect_fold("e\xCC\x81t\xC3\xA9", "ete");  // 组合字符形式 + 预组合形式
  expect_fold("Ñandú", "nandu");
  expect_fold("が", "が");
  expect_fold("ぱ", "ぱ");
  expect_fold("ガ", "が");
  expect_fold("ヴ", "ゔ");
  // 5. 片假名 → 平假名；长音符折成前一假名的元音。
  expect_fold("カタカナ", "かたかな");
  expect_fold("ラーメン", "らあめん");
  expect_fold("キク", "きく");
  // 6. 删空白与标点。
  expect_fold("きく【聞く・聴く】", "きく聞く聴く");
  expect_fold("a-b c", "abc");
  expect_fold("(ぜろ)金融", "ぜろ金融");
  expect_fold("MONOKAKIDO:80:ABC", "monokakido80abc");
  expect_fold("　全角 空白", "全角空白");
  // v2：ASCII 非字母数字全删（符号 S* 与控制字符也删，同 MDX StripKey 的判据）。
  expect_fold("$100", "100");
  expect_fold("a+b", "ab");
  expect_fold("C++", "c");
  expect_fold("C#", "c");
  expect_fold("C", "c");
  expect_fold("a\x01" "b", "ab");
  expect_fold("x<=y", "xy");
  // 全角符号经 NFKC 成 ASCII 后同样删；非 ASCII 的符号（S*）不是标点，留下。
  expect_fold("Ｃ＋＋", "c");
  expect_fold("＄１００", "100");
  expect_fold("€100", "€100");
  expect_fold("a→b", "a→b");
  // ASCII 非字母数字在合成与片→平之前删：两侧按「本来没有它」处理。
  expect_fold("ラ.ー", "らあ");
  // 7. 没有实字：先退回「删掉 ASCII 非字母数字」那一形的 1–3 步……
  expect_fold("・", "・", true);
  expect_fold("（）", "()", true);
  expect_fold("！？", "!?", true);
  expect_fold("。", "。", true);
  expect_fold("。!", "。", true);
  expect_fold("- ・ -", "・", true);
  // ……那一形也为空（纯 ASCII 符号 / 空白）时退回整个键的 1–3 步：各自独立、互不相等。
  expect_fold("-", "-", true);
  expect_fold("&", "&", true);
  expect_fold("+", "+", true);
  expect_fold("...", "...", true);
  expect_fold("A+", "a");
  expect_fold("+-", "+-", true);
  expect_fold(" ", " ", true);
  // 与 StripKey 比较形的不变式：MDict 形相等（非空）⇒ fold 相等。
  const std::vector<std::pair<std::string, std::string>> strip_equal = {
      {"C", "C++"},        {"C", "C#"},           {"C++", "C#"},         {"Ph.D.", ", Ph.D."},
      {"PhD", "P.h.D."},   {"US", "U.S."},        {"$100", "100"},       {"a+b", "ab"},
      {"x<=y", "x y"},     {"。", "。!"},          {"（）", "(（）)"},     {"・", "-・-"},
      {"ラー", "ラ.ー"},    {"MR", "Mr."},         {"きく【菊】", "きく【菊】."},
      {"a\x01" "b", "ab"}, {"ΣΟΦΙΑ", "σοφια!"},
  };
  for (const auto& [a, b] : strip_equal) expect_strip_implies_fold(a, b);

  // v3：保留天城文构词必需的 Mn（halant ् / 元音符 ु ू ृ े ै / 鼻化符 ं ँ / nukta ़），
  // 同时仍剥离拉丁 / 希腊 / 希伯来 / 阿拉伯的可选变音符与元音点。
  expect_fold("हिन्दी", "हिन्दी");
  expect_fold("किताबें", "किताबें");
  expect_fold("मेरा", "मेरा");
  expect_fold("कृपया", "कृपया");
  expect_fold("गाँव", "गाँव");
  expect_fold("ज़रूरत", "ज़रूरत");
  expect_fold("सज़ा", "सज़ा");
  expect_fold("सजा", "सजा");
  if (text_processor::headword_fold("सज़ा") == text_processor::headword_fold("सजा")) {
    std::fprintf(stderr, "FAIL devanagari nukta minimal pair collapsed\n");
    ++g_fail;
  }
  // 预组合 nukta U+0958 (क़) 经 NFKD→NFC 归一为规范 `क + ़`，与规范输入折叠一致。
  expect_fold("\xE0\xA5\x98\xE0\xA4\xBF\xE0\xA4\xA4\xE0\xA4\xBE\xE0\xA4\xAC", "क़िताब");
  // 天城文标点 । / ॥ / ॰ 是 Po 类，第 6 步照常剥离。
  expect_fold("शांति।", "शांति");
  expect_fold("शांति॥", "शांति");
  expect_fold("डॉ॰", "डॉ");
  // 希伯来 niqqud 与阿拉伯 harakat 仍正常剥离。
  expect_fold("\xD7\x91\xD6\xB0", "\xD7\x91");
  expect_fold("\xD9\x83\xD9\x8E\xD8\xAA\xD9\x8E\xD8\xA8\xD9\x8E", "\xD9\x83\xD8\xAA\xD8\xA8");

  // 其他元音附标文字同样保留元音符与声调（泰文、高棉文、缅文）。
  expect_fold("ที่นี่", "ที่นี่");
  expect_fold("ភូមិ", "ភូមិ");
  expect_fold("မြို့", "မြို့");
  // 元音附标文字以外的 Mn 照 v2 全删：变体选择符（日文 / 中文 IVS、emoji）、蒙古文自由变体
  // 选择符、西里尔组合符——带不带都是同一个词头。
  expect_fold("葛\xF3\xA0\x84\x80城", "葛城");      // U+E0100
  expect_fold("辻\xF3\xA0\x84\x81", "辻");          // U+E0101
  expect_fold("邊\xF3\xA0\x87\xAF", "邊");          // U+E01EF
  expect_fold("神\xEF\xB8\x80", "神");              // U+FE00
  expect_fold("\xE2\x9D\xA4\xEF\xB8\x8F", "\xE2\x9D\xA4");  // U+2764 U+FE0F
  expect_fold("\xE1\xA0\xA0\xE1\xA0\x8B", "\xE1\xA0\xA0");  // U+1820 U+180B
  expect_fold("а\xD2\x83", "а");                    // U+0483
  expect_fold("й", "и");
  expect_fold("ệ", "e");

  // 不需要折叠的保持原样。
  expect_fold("", "");
  expect_fold("한국어", "한국어");
  expect_fold("漢字", "漢字");
  expect_fold("ひらがな", "ひらがな");

  if (g_fail) {
    std::fprintf(stderr, "headword_fold_test: %d failure(s)\n", g_fail);
    return 1;
  }
  std::printf("headword_fold_test: PASS\n");
  return 0;
}
