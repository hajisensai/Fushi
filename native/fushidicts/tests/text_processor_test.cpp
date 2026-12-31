// 通用文本归一化守卫（补全 Yomitan 多语言查词召回）：
//   P1 Unicode 范围小写（ASCII/Latin-1/希腊/西里尔）
//   P2 组合记号 / 阿拉伯 harakat / 希伯来点 删除
//   P3 预合成拉丁变音字母 -> 基字母
// text_processor::process() 必须在变体集合中产出归一化形（option-1 变体）。
//
// Usage: text_processor_test   (无参，纯内存断言)  Exit 0=PASS, 非零=FAIL
#include <utf8.h>

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "text_processor.hpp"

static bool has_variant(const std::vector<TextVariant>& vs, const char* utf8) {
  for (const auto& v : vs) {
    if (v.text == utf8) return true;
  }
  return false;
}

static int g_fail = 0;
static void expect(const char* name, const std::string& src, const char* want) {
  std::vector<TextVariant> vs = text_processor::process(src);
  if (!has_variant(vs, want)) {
    std::fprintf(stderr, "FAIL %s: no variant '%s' for src '%s' (got %zu variants)\n", name, want,
                 src.c_str(), vs.size());
    ++g_fail;
  }
}

// 负向断言：变体集**不得**含 forbidden。守卫吞字类处理器（BUG-1777 full_collapse）不被重新挂链。
static void expect_absent(const char* name, const std::string& src, const char* forbidden) {
  std::vector<TextVariant> vs = text_processor::process(src);
  if (has_variant(vs, forbidden)) {
    std::fprintf(stderr, "FAIL %s: forbidden variant '%s' present for src '%s'\n", name, forbidden,
                 src.c_str());
    ++g_fail;
  }
}

int main() {
  // P2: 阿拉伯 harakat 去除  كَتَبَ -> كتب
  expect("ar-harakat", "\xD9\x83\xD9\x8E\xD8\xAA\xD9\x8E\xD8\xA8\xD9\x8E", "\xD9\x83\xD8\xAA\xD8\xA8");
  // P1: Latin-1 大写小写  Ü -> ü
  expect("latin1-lower", "\xC3\x9C", "\xC3\xBC");
  // P1: 希腊大写小写  Λ -> λ
  expect("greek-lower", "\xCE\x9B", "\xCE\xBB");
  // P1: 西里尔大写小写  Д -> д
  expect("cyrillic-lower", "\xD0\x94", "\xD0\xB4");
  // P3: 预合成去变音  café -> cafe
  expect("latin-strip", "caf\xC3\xA9", "cafe");
  // 回归：纯 ASCII 大写仍小写  Gehen -> gehen
  expect("ascii-lower", "Gehen", "gehen");
  // P2 Latin 分解记号路径（0x0300–036F）：e + U+0301 组合锐音 -> e   cafe
  expect("latin-combining", "caf\x65\xCC\x81", "cafe");
  // P2 希伯来点（0x0591–05BD）：ב + sheva(U+05B0) -> ב
  expect("hebrew-point", "\xD7\x91\xD6\xB0", "\xD7\x91");
  // BUG-6202 reflow_spaced_text：软连字符删除 / 行末连字符断词两路 / 空白串折一个空格。
  expect("shy-strip", "un\xC2\xAD" "der\xC2\xAD" "stand", "understand");
  expect("hyphen-break-keep", "well- known", "well-known");
  expect("hyphen-break-drop", "under-\n stand", "understand");
  expect("ws-run", "look \n\tforward\xC2\xA0to", "look forward to");
  // 纯日文不动：全角空格 / 连写空白不折（变体集与此前逐字节相同）。
  expect_absent("ja-ws-untouched", "\xE6\x97\xA5  \xE6\x9C\xAC", "\xE6\x97\xA5 \xE6\x9C\xAC");
  // 连字符后不是字母（悬空在串尾 / 后接数字）不拼接。
  expect_absent("hyphen-no-letter-after", "pre- 1990", "pre1990");
  // 身份不变：纯日语原文必须始终作为变体存在（option-0 恒等，不被处理器破坏）
  expect("ja-identity", "\xE6\x97\xA5\xE6\x9C\xAC", "\xE6\x97\xA5\xE6\x9C\xAC");

  // NFKC：全角拉丁 Ａ(U+FF21) 折半角 -> A。验 utf8proc 接进链路（非恒真）。
  expect("nfkc-fullwidth-A", "\xEF\xBC\xA1", "A");
  // 顺序关键：全角大写 Ａ 先经 NFKC 折成 A，再被 to_lowercase 小写成 a。
  // 若 NFKC 排在 to_lowercase 之后，则永远产不出 'a' 这个变体。
  expect("nfkc-then-lower", "\xEF\xBC\xA1", "a");
  // NFKC 串：ＡＢＣ(全角) -> abc（折半角 + 小写组合变体）。
  expect("nfkc-fullwidth-abc", "\xEF\xBC\xA1\xEF\xBC\xA2\xEF\xBC\xA3", "abc");
  // alphanumeric_to_fullwidth：半角 abc -> 全角 ａｂｃ(U+FF41..43)。
  expect("ascii-to-fullwidth", "abc", "\xEF\xBD\x81\xEF\xBD\x82\xEF\xBD\x83");

  // standardize_kanji（上游 e7dfdea，异体字 -> 親字，来源 kanji-processor MIT）。
  // 方向（README "Convert 異体字 to 親字"）：itaiji 變體 -> oyaji 親字。非恒真。
  // 國(U+570B itaiji) -> 国(U+56FD oyaji)。
  expect("kanji-kuni-itaiji", "\xE5\x9C\x8B", "\xE5\x9B\xBD");
  // 學(U+5B78 itaiji) -> 学(U+5B66 oyaji)。
  expect("kanji-gaku-itaiji", "\xE5\xAD\xB8", "\xE5\xAD\xA6");
  // 體(U+9AD4 itaiji) -> 体(U+4F53 oyaji)。
  expect("kanji-tai-itaiji", "\xE9\xAB\x94", "\xE4\xBD\x93");

  // 上游 9dc93b6 迭代符展开：佐々木 -> 佐佐木（々 U+3005 复读前一码点）。
  expect("iter-kanji", "\xE4\xBD\x90\xE3\x80\x85\xE6\x9C\xA8", "\xE4\xBD\x90\xE4\xBD\x90\xE6\x9C\xA8");
  // こゝ(U+309D) -> ここ；こゞ(U+309E 浊音版) -> こご（NFC 合成浊点）。
  expect("iter-hira", "\xE3\x81\x93\xE3\x82\x9D", "\xE3\x81\x93\xE3\x81\x93");
  expect("iter-hira-dakuten", "\xE3\x81\x93\xE3\x82\x9E", "\xE3\x81\x93\xE3\x81\x94");

  // 上游 ee0384b 全角数字 -> 汉字：２(U+FF12) -> 二。
  expect("num-fullwidth", "\xEF\xBC\x92", "\xE4\xBA\x8C");
  // 链组合：ASCII 2 先经 alphanumeric_to_fullwidth 变 ２ 再变 二（2月 -> 二月）。
  expect("num-ascii-chain", "2\xE6\x9C\x88", "\xE4\xBA\x8C\xE6\x9C\x88");

  // 上游 aaf75c9 强调折叠：すっっごい -> すっごい（连续强调符折成一个）。
  expect("emphatic-collapse-1", "\xE3\x81\x99\xE3\x81\xA3\xE3\x81\xA3\xE3\x81\x94\xE3\x81\x84",
         "\xE3\x81\x99\xE3\x81\xA3\xE3\x81\x94\xE3\x81\x84");
  // 长音符同理：ラーーメン -> ラーメン。
  expect("emphatic-prolonged", "\xE3\x83\xA9\xE3\x83\xBC\xE3\x83\xBC\xE3\x83\xA1\xE3\x83\xB3",
         "\xE3\x83\xA9\xE3\x83\xBC\xE3\x83\xA1\xE3\x83\xB3");

  // BUG-1777：full_collapse（删单个っ/ッ/ー）故意不挂链——它把正常词吞字后产生的幻影
  // 匹配消耗的源文本更长，在最长匹配优先排序下压过原形精确匹配。
  // 原始失败路径：字幕「ヒットでしたね」查「ヒット」，ヒットで 经かな转换→ひっとで，
  // 若再被全删促音就成 ひとで 命中「海星」并排到「ヒット」之上。
  expect("emphatic-no-full-collapse-src", "\xE3\x83\x92\xE3\x83\x83\xE3\x83\x88\xE3\x81\xA7",
         "\xE3\x81\xB2\xE3\x81\xA3\xE3\x81\xA8\xE3\x81\xA7");  // ヒットで 必须产出 ひっとで（促音保留）
  expect_absent("emphatic-no-full-collapse", "\xE3\x83\x92\xE3\x83\x83\xE3\x83\x88\xE3\x81\xA7",
                "\xE3\x81\xB2\xE3\x81\xA8\xE3\x81\xA7");  // ヒットで 不得产出 ひとで
  expect_absent("emphatic-no-full-collapse-run", "\xE3\x81\x99\xE3\x81\xA3\xE3\x81\xA3\xE3\x81\x94\xE3\x81\x84",
                "\xE3\x81\x99\xE3\x81\x94\xE3\x81\x84");  // すっっごい 不得产出 すごい

  // 上游 1cb9b4b 链序修复：NFKC 必须在假名转换之前——半角片假名 ﾒｶﾞﾈ 先归一成
  // メガネ 才能被 katakana_to_hiragana 转成 めがね。旧链序（NFKC 在假名转换后）
  // 永远产不出这个变体。
  expect("halfwidth-kana-chain", "\xEF\xBE\x92\xEF\xBD\xB6\xEF\xBE\x9E\xEF\xBE\x88",
         "\xE3\x82\x81\xE3\x81\x8C\xE3\x81\xAD");

  // BUG-2056 撇号归一：en.json 的五条撇号规则与绝大多数英文词典条目键都是 ASCII
  // U+0027，而真实 EPUB 写的是排版撇号 U+2019；U+2019 没有兼容分解，NFKC 折不动它
  // （下面 nfkc-keeps-rsquo 就是这条事实的负向钉子）。所以扫描层把 don’t 整词送进来
  // 之后，必须由这里产出 ASCII 变体，还原/查表才可能命中。
  //   don’t (U+2019) -> don't
  expect("apos-rsquo-to-ascii", "don\xE2\x80\x99t", "don't");
  //   canʼt (U+02BC) -> can't
  expect("apos-modifier-to-ascii", "can\xCA\xBCt", "can't");
  //   don‘t (U+2018，OCR 常把 ’ 认成它) -> don't
  expect("apos-lsquo-to-ascii", "don\xE2\x80\x98t", "don't");
  //   与 lowercase 组合：John’s -> john's（en.json possessive 规则吃的就是这个形）
  expect("apos-with-lowercase", "John\xE2\x80\x99s", "john's");
  //   反向：ASCII 查询串必须也能命中以排版撇号建键的词典条目。
  expect("apos-ascii-to-rsquo", "don't", "don\xE2\x80\x99t");
  //   恒等一路仍在：原文任何时候都是变体之一。
  expect("apos-identity", "don\xE2\x80\x99t", "don\xE2\x80\x99t");
  //   裸撇号也归一（NFKC 单独做不到这件事：U+2019 无兼容分解，
  //   utf8proc_NFKC("’") 仍是 "’"——所以这条只可能由本处理器产出）。
  expect("apos-bare-rsquo-to-ascii", "\xE2\x80\x99", "'");
  //   撇号归一不得改动无撇号文本（负向：don 不得凭空长出撇号变体）。
  expect_absent("apos-no-phantom", "don", "don'");

  // HBK-AUDIT-007：内嵌 U+0000 是正文，NFKC 不得把它当串尾把候选截成前半段
  // （日本語\0日本語 -> 日本語 会让查词命中「日本語」却报 matched = 整条候选）。
  const std::string nul_mid("\xE6\x97\xA5\xE6\x9C\xAC\xE8\xAA\x9E\0\xE6\x97\xA5\xE6\x9C\xAC\xE8\xAA\x9E", 19);
  expect_absent("nfkc-keeps-embedded-nul", nul_mid, "\xE6\x97\xA5\xE6\x9C\xAC\xE8\xAA\x9E");
  {
    bool identity = false;
    for (const auto& v : text_processor::process(nul_mid)) identity = identity || v.text == nul_mid;
    if (!identity) {
      std::fprintf(stderr, "FAIL nfkc-keeps-embedded-nul: identity variant missing\n");
      ++g_fail;
    }
  }

  // 上游 30ad52f + 3f0c2d9：删夹在两个字符之间的片假名中点；串首 / 串尾的点保留。
  expect("middle-dot-stripped", "カルミナ・ブラーナ", "カルミナブラーナ");
  expect("middle-dot-halfwidth", "カルミナ･ブラーナ", "カルミナブラーナ");  // ･ 经 NFKC 成 ・
  expect_absent("middle-dot-trailing-kept", "カルミナ・", "カルミナ");
  expect_absent("middle-dot-leading-kept", "・カルミナ", "カルミナ");

  // 上游 ad0be91：变体的改写上限 / 下限。
  auto find = [](const std::vector<TextVariant>& vs, const std::string& text) -> const TextVariant* {
    for (const auto& v : vs) {
      if (v.text == text) return &v;
    }
    return nullptr;
  };
  auto check = [](const char* name, bool ok) {
    if (!ok) {
      std::fprintf(stderr, "FAIL %s\n", name);
      ++g_fail;
    }
  };
  {
    // 变形不许跨过原文里的点：「見・た」与删点后的「見た」都只允许改写尾部 1 个码点。
    const auto vs = text_processor::process("見・た");
    const TextVariant* stripped = find(vs, "見た");
    check("rewrite-cap-after-dot", stripped && stripped->max_rewrite == 1);
    const TextVariant* original = find(vs, "見・た");
    check("rewrite-cap-original-with-dot", original && original->max_rewrite == 1);
    // 不含点 / っ 的原文不受限。
    const auto plain_vs = text_processor::process("見た");
    const TextVariant* plain = find(plain_vs, "見た");
    check("rewrite-uncapped-plain", plain && plain->max_rewrite == SIZE_MAX);
  }
  {
    // 折叠掉的っ：「行っった」→「行った」允许改写到「った」为止。
    const auto vs = text_processor::process("行っった");
    const TextVariant* collapsed = find(vs, "行った");
    check("rewrite-cap-after-collapsed-sokuon", collapsed && collapsed->max_rewrite == 2);
  }
  {
    // 比原文长的变体（韩语拆字）不受限，否则 ko.json 的长后缀规则全被误杀。
    bool all_uncapped = true;
    for (const auto& v : text_processor::process("부드러운")) all_uncapped = all_uncapped && v.max_rewrite == SIZE_MAX;
    check("rewrite-uncapped-hangul", all_uncapped);
  }
  {
    // 「平假名 + 片假名词」收尾：min_rewrite = 片假名词长度（打头的长音符不算）。
    const auto vs = text_processor::process("行きマス");
    const TextVariant* hira = find(vs, "行きます");
    check("min-rewrite-katakana-tail", hira && hira->min_rewrite == 2);
    const auto katakana_only = text_processor::process("テスト");
    const TextVariant* katakana_hira = find(katakana_only, "てすと");
    check("min-rewrite-no-hiragana-before", katakana_hira && katakana_hira->min_rewrite == 0);
  }
  {
    // 结尾落在片假名词中间：只出原文一个变体，且不许还原。
    const auto vs = text_processor::process("はテ", false, U'ス');
    check("katakana-boundary-single-variant", vs.size() == 1 && vs[0].text == "はテ" && vs[0].max_rewrite == 0);
    // 下一个字不再是片假名（词已结束）时照常展开。
    check("katakana-boundary-word-ended", text_processor::process("はテスト", false, U'を').size() > 1);
    // 长音符也算还在片假名词里。
    check("katakana-boundary-prolonged", text_processor::process("はケ", false, U'ー').size() == 1);
    // 片假名词前面不是平假名（串首）时不受影响。
    check("katakana-boundary-at-start", text_processor::process("テス", false, U'ト').size() > 1);
  }

  // 天城文（印地语）预处理：早退零开销、原文始终 steps = 0、双向 nukta / 鼻音 / chandrabindu / joiners。
  {
    // 普通天城文（无 nukta 可补辅音 / 鼻音 / chandrabindu / joiner）：不凭空多出变体。
    const auto plain = text_processor::process("लड़का");  // ड़ 含 nukta，应有去 nukta 变体
    check("hi-nukta-plain-original-steps-0",
          find(plain, "लड़का") && find(plain, "लड़का")->steps == 0);
    const auto no_marks = text_processor::process("समय");
    check("hi-no-trigger-single-variant", no_marks.size() == 1 && no_marks[0].text == "समय" &&
                                              no_marks[0].steps == 0);
    // 1. ZWJ / ZWNJ 剥离，且与鼻音归一组合生效（हिन्‌दी → हिन्दी → हिंदी）。
    expect("hi-strip-zwj", "क\xE0\xA5\x8D\xE2\x80\x8Dष", "क्ष");
    expect("hi-strip-zwnj-chain-nasal", "हिन\xE0\xA5\x8D\xE2\x80\x8C" "दी", "हिंदी");
    // 2. nukta 双向：去点回落 + 反向补 nukta（标准 7 辅音 क ख ग ज ड ढ फ）+ 预组合互转。
    expect("hi-nukta-strip-nfc", "क़िताब", "किताब");
    expect("hi-nukta-strip-z", "ज़रूरत", "जरूरत");
    expect("hi-nukta-strip-f", "फ़ैसला", "फैसला");
    expect("hi-nukta-strip-zindagi", "ज़िंदगी", "जिंदगी");
    expect("hi-nukta-strip-bazaar", "बाज़ार", "बाजार");
    expect("hi-nukta-strip-roz", "रोज़", "रोज");
    expect("hi-nukta-strip-film", "फ़िल्म", "फिल्म");
    // 反向补 nukta：无 nukta 查询命中规范带 nukta 词头（含单点、双点与同部位鼻音组合）。
    expect("hi-nukta-insert-zindagi", "जिंदगी", "ज़िंदगी");
    expect("hi-nukta-insert-zindagi-half-nasal", "जिंदगी", "ज़िन्दगी");
    expect("hi-nukta-insert-zindagi-from-half-nasal", "जिन्दगी", "ज़िंदगी");
    expect("hi-nukta-insert-bazaar", "बाजार", "बाज़ार");
    expect("hi-nukta-insert-bazaaron", "बाजारों", "बाज़ारों");
    expect("hi-nukta-insert-roz", "रोज", "रोज़");
    expect("hi-nukta-insert-film", "फिल्म", "फ़िल्म");
    expect("hi-nukta-insert-filmon", "फिल्मों", "फ़िल्मों");
    expect("hi-nukta-insert-qitaab", "किताब", "क़िताब");
    expect("hi-nukta-insert-khush", "खुश", "ख़ुश");
    expect("hi-nukta-insert-galat", "गलत", "ग़लत");
    expect("hi-nukta-insert-ladka", "लडका", "लड़का");
    expect("hi-nukta-insert-padhna", "पढना", "पढ़ना");
    expect("hi-nukta-insert-double-fark", "फर्क", "फ़र्क़");
    expect("hi-nukta-insert-double-kagaz", "कागज", "काग़ज़");
    // 步数优先级：原文 steps = 0 < 单点补 nukta (steps = 1) < 双点补 nukta (steps = 2)。
    {
      const auto fark = text_processor::process("फर्क");
      const TextVariant* v0 = find(fark, "फर्क");
      const TextVariant* v1 = find(fark, "फ़र्क");
      const TextVariant* v2 = find(fark, "फ़र्क़");
      check("hi-nukta-steps-order", v0 && v1 && v2 && v0->steps == 0 && v1->steps == 1 && v2->steps == 2);
    }
    // 卷舌闪音 ड़ / ढ़ 不在词首、非字母之后（।॥॰०-९）或 virama 后补 nukta（डर / पण्डित 不产生伪变体）。
    expect_absent("hi-nukta-skip-initial-dda", "डर", "ड़र");
    expect_absent("hi-nukta-skip-initial-ddha", "ढंग", "ढ़ंग");
    expect_absent("hi-nukta-skip-post-virama-dda", "पण्डित", "पण्ड़ित");
    expect_absent("hi-nukta-skip-after-danda-dda", "।डर", "।ड़र");
    expect_absent("hi-nukta-skip-after-digit-dda", "०ड", "०ड़");
    expect_absent("hi-nukta-skip-after-abbrev-dda", "॰ड", "॰ड़");
    // 预组合 U+0958 (क़) 经 NFKC 归一为规范 क+़，同时反向也能命中预组合键。
    expect("hi-nukta-precomposed-to-nfc", "\xE0\xA5\x98\xE0\xA4\xBF\xE0\xA4\xA4\xE0\xA4\xBE\xE0\xA4\xAC",
           "क़िताब");
    expect("hi-nukta-nfc-to-precomposed", "क़िताब",
           "\xE0\xA5\x98\xE0\xA4\xBF\xE0\xA4\xA4\xE0\xA4\xBE\xE0\xA4\xAC");
    // 3. 五类同部位鼻音 ↔ anusvara。
    expect("hi-nasal-dental-to-anusvara", "हिन्दी", "हिंदी");
    expect("hi-nasal-dental-to-half", "हिंदी", "हिन्दी");
    expect("hi-nasal-multi-to-anusvara", "सम्बन्ध", "संबंध");
    expect("hi-nasal-multi-to-half", "संबंध", "सम्बन्ध");
    expect("hi-nasal-mixed-to-anusvara", "संबन्ध", "संबंध");
    expect("hi-nasal-mixed-to-half", "संबन्ध", "सम्बन्ध");
    expect("hi-nasal-velar", "शङ्का", "शंका");
    expect("hi-nasal-velar-rev", "शंका", "शङ्का");
    expect("hi-nasal-palatal", "पञ्च", "पंच");
    expect("hi-nasal-palatal-rev", "पंच", "पञ्च");
    expect("hi-nasal-retroflex", "पण्डित", "पंडित");
    expect("hi-nasal-retroflex-rev", "पंडित", "पण्डित");
    expect("hi-nasal-labial", "कम्पनी", "कंपनी");
    expect("hi-nasal-labial-rev", "कंपनी", "कम्पनी");
    // 负向：叠鼻音 / 非同部位复辅音 / 擦音前 / 词尾 anusvara 不误改。
    expect_absent("hi-nasal-keep-geminate-nn", "अन्न", "अंन");
    expect_absent("hi-nasal-keep-geminate-mm", "अम्मा", "अंमा");
    expect_absent("hi-nasal-keep-nonhomorganic-nm", "जन्म", "जंम");
    expect_absent("hi-nasal-keep-nonhomorganic-ny", "अन्य", "अंय");
    expect_absent("hi-nasal-keep-before-sibilant", "संस्कृत", "सन्स्कृत");
    expect_absent("hi-nasal-keep-before-h", "सिंह", "सिन्ह");
    expect_absent("hi-nasal-keep-word-final", "किताबें", "किताबेन्");
    // 4. chandrabindu ↔ anusvara（ं → ँ 避开顶线上方元音/元音符 ि ी े ै ो ौ ॅ ॆ ॉ ॊ ई ऐ ओ औ ऑ ऒ）。
    expect("hi-chandra-to-anusvara", "गाँव", "गांव");
    expect("hi-anusvara-to-chandra", "गांव", "गाँव");
    expect("hi-chandra-to-anusvara-h", "हँसना", "हंसना");
    expect("hi-anusvara-to-chandra-h", "हंसना", "हँसना");
    expect("hi-anusvara-to-chandra-inflected-gaavon", "गांवों", "गाँवों");
    expect_absent("hi-anusvara-no-chandra-after-o-matra", "गांवों", "गाँवोँ");
    expect("hi-anusvara-to-chandra-inflected-aankhen", "आंखें", "आँखें");
    expect_absent("hi-anusvara-no-chandra-after-e-matra-aankhen", "आंखें", "आँखेँ");
    expect("hi-anusvara-to-chandra-inflected-hansenge", "हंसेंगे", "हँसेंगे");
    expect("hi-anusvara-to-chandra-inflected-pahunchenge", "पहुंचेंगे", "पहुँचेंगे");
    expect("hi-anusvara-to-chandra-after-independent-e", "महिलाएं", "महिलाएँ");
    expect_absent("hi-anusvara-no-chandra-kitaaben", "किताबें", "किताबेँ");
    expect_absent("hi-anusvara-no-chandra-men", "में", "मेँ");
    expect_absent("hi-anusvara-no-chandra-hain", "हैं", "हैँ");
    expect_absent("hi-anusvara-no-chandra-ladkon", "लड़कों", "लड़कोँ");
    // 扇出有界：四类特征同时出现、多可补位点长串、以及 32 码点全特征压力串均受上界约束。
    const auto heavy = text_processor::process("क़िन्\xE2\x80\x8C" "दी गाँव");
    check("hi-fanout-bounded-heavy", heavy.size() <= 40);
    const auto many_nukta_sites = text_processor::process("कागज फर्क बाजार फिल्म लडका पढना");
    check("hi-fanout-bounded-many-nuktas",
          many_nukta_sites.size() == 1 + text_processor::kMaxDevanagariNuktaVariants);
    const std::string torture32 = "क़िन्\xE2\x80\x8C" "दी गाँवों बाजार फर्क फिल्म पण्डित";
    const auto torture = text_processor::process(torture32);
    const TextVariant* torture_orig = find(torture, torture32);
    check("hi-fanout-bounded-torture32",
          utf8::distance(torture32.begin(), torture32.end()) >= 32 && torture_orig != nullptr &&
              torture_orig->steps == 0 && torture.size() <= 128);
  }

  if (g_fail) {
    std::fprintf(stderr, "%d FAIL\n", g_fail);
    return 1;
  }
  std::printf("PASS\n");
  return 0;
}
