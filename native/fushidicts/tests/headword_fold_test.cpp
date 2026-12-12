// 词头折叠 fold v1（text_processor::headword_fold，spec docs/specs/2026-12-10-mdx-browse-mode.md
// §3.2）的规则表：全半角、大小写、片→平、长音、浊点保留、拉丁变音、空白标点、纯标点回退、
// 非法 UTF-8。翻阅的前方一致与首字分段都建在这套规则上，规则一变 headwords.index 就要抬
// kHeadwordFoldVersion 重建——所以每条规则都钉一个例子。
//
// Usage: headword_fold_test  (no args) -> exit 0 PASS.
#include <cstdio>
#include <string>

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
  // 符号（S* 类）不是标点，留下。
  expect_fold("$100", "$100");
  expect_fold("a+b", "a+b");
  // 7. 全是标点：退回 1–3 步。
  expect_fold("-", "-", true);
  expect_fold("&", "&", true);
  expect_fold("・", "・", true);
  expect_fold("（）", "()", true);
  expect_fold("！？", "!?", true);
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
