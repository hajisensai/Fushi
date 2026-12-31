#include "text_processor.hpp"

#include <utf8.h>
#include <utf8proc.h>

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <iterator>
#include <span>
#include <ranges>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>

#include "kanji_standardization_data.h"
#include "opencc_st_data.h"
#include "../scan/word_scan.hpp"

namespace {
// 一个预处理器：[options] 种改写，process(text, 1..options) 各出一种。「不改写」
// 不占编号——process() 里每个变体自己始终留在变体表里（Yomitan 的 option 0 / false）。
struct TextProcessor {
  int options;
  std::u32string (*process)(const std::u32string&, int) = nullptr;
  std::u32string (*process_view)(std::u32string_view, int) = nullptr;
};

// https://github.com/yomidevs/yomitan/blob/81d17d877fb18c62ba826210bf6db2b7f4d4deed/ext/js/language/ja/japanese.js#L21
constexpr uint32_t KATAKANA_SMALL_KA = 0x30f5;
constexpr uint32_t KATAKANA_SMALL_KE = 0x30f6;
constexpr uint32_t KANA_PROLONGED_SOUND_MARK = 0x30fc;
constexpr uint32_t HIRAGANA_SMALL_TSU = 0x3063;
constexpr uint32_t KATAKANA_SMALL_TSU = 0x30c3;

// 上游 30ad52f / 3f0c2d9 / ad0be91：片假名中点（・）。半角 ･（U+FF65）经链首 NFKC 归一成它。
constexpr char32_t KATAKANA_MIDDLE_DOT = 0x30fb;

constexpr uint32_t HIRAGANA_CONVERSION_RANGE_START = 0x3041;
constexpr uint32_t HIRAGANA_CONVERSION_RANGE_END = 0x3096;

constexpr uint32_t KATAKANA_CONVERSION_RANGE_START = 0x30a1;
constexpr uint32_t KATAKANA_CONVERSION_RANGE_END = 0x30f6;

// 上游 9dc93b6：迭代符展开
constexpr char32_t KANJI_ITERATION_MARK = 0x3005;
constexpr char32_t HIRAGANA_ITERATION_MARK = 0x309d;
constexpr char32_t HIRAGANA_VOICED_ITERATION_MARK = 0x309e;
constexpr char32_t KATAKANA_ITERATION_MARK = 0x30fd;
constexpr char32_t KATAKANA_VOICED_ITERATION_MARK = 0x30fe;
constexpr char32_t DAKUTEN = 0x3099;

// https://github.com/yomidevs/yomitan/blob/81d17d877fb18c62ba826210bf6db2b7f4d4deed/ext/js/language/ja/japanese.js#L121
const std::unordered_map<char32_t, std::u32string> VOWEL_TO_KANA{
    {U'a', U"ぁあかがさざただなはばぱまゃやらゎわヵァアカガサザタダナハバパマャヤラヮワヵヷ"},
    {U'i', U"ぃいきぎしじちぢにひびぴみりゐィイキギシジチヂニヒビピミリヰヸ"},
    {U'u', U"ぅうくぐすずっつづぬふぶぷむゅゆるゥウクグスズッツヅヌフブプムュユルヴ"},
    {U'e', U"ぇえけげせぜてでねへべぺめれゑヶェエケゲセゼテデネヘベペメレヱヶヹ"},
    {U'o', U"ぉおこごそぞとどのほぼぽもょよろをォオコゴソゾトドノホボポモョヨロヲヺ"}};

// https://github.com/yomidevs/yomitan/blob/81d17d877fb18c62ba826210bf6db2b7f4d4deed/ext/js/language/ja/japanese.js#L131
std::unordered_map<char32_t, char32_t> build_kana_to_vowel_map() {
  std::unordered_map<char32_t, char32_t> map;
  for (const auto& [vowel, kana_string] : VOWEL_TO_KANA) {
    for (char32_t c : kana_string) {
      map.try_emplace(c, vowel);
    }
  }
  return map;
}

char32_t kana_to_vowel(char32_t kana) {
  static const auto KANA_TO_VOWEL = build_kana_to_vowel_map();
  auto it = KANA_TO_VOWEL.find(kana);
  if (it != KANA_TO_VOWEL.end()) {
    return it->second;
  }
  return 0;
}

// https://github.com/yomidevs/yomitan/blob/81d17d877fb18c62ba826210bf6db2b7f4d4deed/ext/js/language/ja/japanese.js#L155
char32_t get_prolonged_hiragana(char32_t prev) {
  switch (kana_to_vowel(prev)) {
    case U'a':
      return U'あ';
    case U'i':
      return U'い';
    case U'u':
      return U'う';
    case U'e':
      return U'え';
    case U'o':
      return U'う';
    default:
      return 0;
  }
}

bool is_in_range(uint32_t c, uint32_t range_start, uint32_t range_end) { return c >= range_start && c <= range_end; }

// 上游 ad0be91 的字符类（片假名含半角区；中点 U+30FB 不算片假名）。
bool is_hiragana(char32_t c) { return is_in_range(c, 0x3041, 0x309f); }

bool is_katakana(char32_t c) { return is_in_range(c, 0x30a1, 0x30fa) || is_in_range(c, 0xff66, 0xff9f); }

bool is_sokuon(char32_t c) { return c == HIRAGANA_SMALL_TSU || c == KATAKANA_SMALL_TSU; }

// https://github.com/yomidevs/yomitan/blob/81d17d877fb18c62ba826210bf6db2b7f4d4deed/ext/js/language/ja/japanese.js#L472
std::u32string hiragana_to_katakana(const std::u32string& text) {
  std::u32string result;
  result.reserve(text.size());
  const uint32_t offset = (KATAKANA_CONVERSION_RANGE_START - HIRAGANA_CONVERSION_RANGE_START);
  for (char32_t c : text) {
    if (is_in_range(c, HIRAGANA_CONVERSION_RANGE_START, HIRAGANA_CONVERSION_RANGE_END)) {
      c = static_cast<char32_t>(c + offset);
    }
    result += c;
  }
  return result;
}

// https://github.com/yomidevs/yomitan/blob/81d17d877fb18c62ba826210bf6db2b7f4d4deed/ext/js/language/ja/japanese.js#L441
std::u32string katakana_to_hiragana(const std::u32string& text) {
  std::u32string result;
  result.reserve(text.size());
  const uint32_t offset = (HIRAGANA_CONVERSION_RANGE_START - KATAKANA_CONVERSION_RANGE_START);
  for (char32_t c : text) {
    switch (c) {
      case KATAKANA_SMALL_KA:
      case KATAKANA_SMALL_KE:
        break;
      case KANA_PROLONGED_SOUND_MARK:
        if (result.length() > 0) {
          const auto prolonged = get_prolonged_hiragana(result.at(result.length() - 1));
          if (prolonged != 0) {
            c = prolonged;
          }
        }
        break;
      default:
        if (is_in_range(c, KATAKANA_CONVERSION_RANGE_START, KATAKANA_CONVERSION_RANGE_END)) {
          c = static_cast<char32_t>(c + offset);
        }
        break;
    }
    result += c;
  }
  return result;
}

bool is_emphatic(char32_t c) {
  return c == HIRAGANA_SMALL_TSU || c == KATAKANA_SMALL_TSU || c == KANA_PROLONGED_SOUND_MARK;
}

// 上游 aaf75c9：折叠连续强调符（っっ→っ/ーー→ー）。首尾强调符保留。
// https://github.com/yomidevs/yomitan/blob/81d17d877fb18c62ba826210bf6db2b7f4d4deed/ext/js/language/ja/japanese.js#L776
// 上游的 full_collapse 模式（把单个っ/ッ/ー整个删掉）故意不移植：它会把含促音/长音的
// 正常词吞字（ヒットで→ひとで 命中「海星」、きって→きて），且吞字变体消耗的源文本更长、
// 在最长匹配优先排序下必然压过原形精确匹配；Yomitan 侧该模式也是默认关闭的用户选项（BUG-1777）。
std::u32string collapse_emphatic_sequences(const std::u32string& text) {
  ptrdiff_t left = 0;
  while (left < static_cast<ptrdiff_t>(text.size()) && is_emphatic(text[left])) {
    ++left;
  }
  ptrdiff_t right = static_cast<ptrdiff_t>(text.size()) - 1;
  while (right >= 0 && is_emphatic(text[right])) {
    --right;
  }
  if (left > right) {
    return text;
  }

  std::u32string leading_emphatics = text.substr(0, left);
  std::u32string trailing_emphatics = text.substr(right + 1);
  std::u32string middle;
  auto current_collapsed_code_point = static_cast<char32_t>(-1);

  for (ptrdiff_t i = left; i <= right; ++i) {
    char32_t c = text[i];
    if (is_emphatic(c)) {
      if (current_collapsed_code_point != c) {
        current_collapsed_code_point = c;
        middle += c;
      }
    } else {
      current_collapsed_code_point = static_cast<char32_t>(-1);
      middle += c;
    }
  }

  return leading_emphatics + middle + trailing_emphatics;
}

// Unicode 范围小写（码点驱动，无语言门控）。覆盖 18 张 Yomitan 变换表里高频、
// 规则性强的双大小写脚本：ASCII / Latin-1 Supplement / 希腊 / 西里尔。其余脚本字符
// 天然落到 else 保持原样。土耳其 i/İ、立陶宛等特殊 casing 规则不在覆盖内（见计划风险节）。
std::u32string to_lowercase(const std::u32string& text) {
  std::u32string result;
  result.reserve(text.size());
  for (char32_t c : text) {
    if (c >= 0x0041 && c <= 0x005A) {  // ASCII A–Z
      c = static_cast<char32_t>(c + 0x20);
    } else if ((c >= 0x00C0 && c <= 0x00D6) ||  // Latin-1 À–Ö
               (c >= 0x00D8 && c <= 0x00DE)) {   // Latin-1 Ø–Þ
      c = static_cast<char32_t>(c + 0x20);
    } else if ((c >= 0x0391 && c <= 0x03A1) ||  // 希腊 Α–Ρ
               (c >= 0x03A3 && c <= 0x03AB)) {   // 希腊 Σ–Ϋ（跳过未分配的 0x03A2）
      c = static_cast<char32_t>(c + 0x20);
    } else if (c >= 0x0410 && c <= 0x042F) {  // 西里尔 А–Я
      c = static_cast<char32_t>(c + 0x20);
    } else if (c >= 0x0400 && c <= 0x040F) {  // 西里尔 Ѐ–Џ
      c = static_cast<char32_t>(c + 0x50);
    }
    result += c;
  }
  return result;
}

// P2：删除组合记号 / 阿拉伯 harakat·tatweel / 希伯来点。纯删除，对非目标脚本是 no-op。
bool is_combining_to_strip(char32_t c) {
  return (c >= 0x0300 && c <= 0x036F) ||  // 组合变音符
         (c >= 0x064B && c <= 0x065F) ||  // 阿拉伯 harakat 等
         (c == 0x0670) ||                 // 阿拉伯上标 alef
         (c == 0x0640) ||                 // 阿拉伯 tatweel（连接符）
         (c >= 0x0591 && c <= 0x05BD) ||  // 希伯来 cantillation/points
         (c == 0x05BF) || (c == 0x05C1) || (c == 0x05C2) || (c == 0x05C4) ||
         (c == 0x05C5) || (c == 0x05C7);  // 希伯来余项点
}

std::u32string strip_combining(const std::u32string& text) {
  std::u32string result;
  result.reserve(text.size());
  for (char32_t c : text) {
    if (!is_combining_to_strip(c)) {
      result += c;
    }
  }
  return result;
}

// P3：预合成拉丁变音字母 → ASCII 基字母（curated，覆盖 Latin-1 Supplement）。
// 处理“预合成”文本（实际文本主流）；P2 处理“已分解”文本。两者互补、互不依赖。
// 不折叠 ß/Æ/Œ 等会改变长度的连字，保留原样。Latin Extended-A 暂未覆盖（见计划风险节）。
char32_t precomposed_base(char32_t c) {
  switch (c) {
    case 0x00C0: case 0x00C1: case 0x00C2: case 0x00C3: case 0x00C4: case 0x00C5: return U'A';
    case 0x00C7: return U'C';
    case 0x00C8: case 0x00C9: case 0x00CA: case 0x00CB: return U'E';
    case 0x00CC: case 0x00CD: case 0x00CE: case 0x00CF: return U'I';
    case 0x00D1: return U'N';
    case 0x00D2: case 0x00D3: case 0x00D4: case 0x00D5: case 0x00D6: case 0x00D8: return U'O';
    case 0x00D9: case 0x00DA: case 0x00DB: case 0x00DC: return U'U';
    case 0x00DD: return U'Y';
    case 0x00E0: case 0x00E1: case 0x00E2: case 0x00E3: case 0x00E4: case 0x00E5: return U'a';
    case 0x00E7: return U'c';
    case 0x00E8: case 0x00E9: case 0x00EA: case 0x00EB: return U'e';
    case 0x00EC: case 0x00ED: case 0x00EE: case 0x00EF: return U'i';
    case 0x00F1: return U'n';
    case 0x00F2: case 0x00F3: case 0x00F4: case 0x00F5: case 0x00F6: case 0x00F8: return U'o';
    case 0x00F9: case 0x00FA: case 0x00FB: case 0x00FC: return U'u';
    case 0x00FD: case 0x00FF: return U'y';
    default: return c;
  }
}

std::u32string strip_precomposed(const std::u32string& text) {
  std::u32string result;
  result.reserve(text.size());
  for (char32_t c : text) {
    result += precomposed_base(c);
  }
  return result;
}

// P2 + P3 作为两个独立 {0,1} 处理器，靠 process() 的变体扇出自然组合
// （既分解、又预合成的词会得到各自变体）。
std::vector<TextProcessor> get_diacritic_removal_processors() {
  return {
      {.options = 1, .process = [](const std::u32string& text, int opt) -> std::u32string {
         return opt == 1 ? strip_combining(text) : text;
       }},
      {.options = 1, .process = [](const std::u32string& text, int opt) -> std::u32string {
         return opt == 1 ? strip_precomposed(text) : text;
       }},
  };
}

// BUG-2056：撇号有多个码点写法，词形还原规则与词典条目却只认一种。
// 真实 EPUB 的英文缩合形/所有格几乎一律用排版撇号 U+2019（don’t / John’s），而
// assets/transforms/en.json 的五条撇号规则（'s / s' / 'd / in' / "don't "）与绝大
// 多数英文词典的条目键都是 ASCII U+0027。NFKC 帮不上忙——U+2019 没有兼容分解
// （utf8proc_NFKC("’") 仍是 "’"）。所以哪怕扫描层把 don’t 整词送了进来，还原与查
// 表两级仍会全部落空，最终命中的还是修复前那条 "don"。
//
// 折成**一个规范码点**并双向各出一路变体（option 0 保留原文，既有命中一条不丢）：
//   option 1: 所有撇号 -> ASCII '    查询 don’t 命中 ASCII 条目 / ASCII 还原规则
//   option 2: 所有撇号 -> U+2019 ’   查询 don't 命中以排版撇号建键的词典
// 覆盖「文本写法 x 词典写法」四格全部，且无撇号文本 processed == variant，变体集
// 原地折叠、零额外查询。
constexpr char32_t APOSTROPHE_ASCII = U'\'';
constexpr char32_t APOSTROPHE_RIGHT_SINGLE = 0x2019;

bool is_apostrophe_like(char32_t c) {
  return c == APOSTROPHE_ASCII ||     // '  U+0027
         c == 0x2018 ||               // ‘  左单引号（OCR 常把 ’ 认成它）
         c == APOSTROPHE_RIGHT_SINGLE ||  // ’  U+2019
         c == 0x02BC;                 // ʼ  MODIFIER LETTER APOSTROPHE
}

std::u32string normalize_apostrophes(const std::u32string& text, char32_t to) {
  std::u32string result;
  result.reserve(text.size());
  for (char32_t c : text) {
    result += is_apostrophe_like(c) ? to : c;
  }
  return result;
}

// 空格分词文本的排版痕迹归一（英文 EPUB / 字幕）：软连字符、换行断词、空白串。
//
// 词典条目键是干净的拼写，而原文里常夹着三类排版痕迹，不归一则整词 / 短语查不到：
//   · 软连字符 U+00AD：出版社 EPUB 用 &shy; 标可断词点，不可见，但留在 DOM 文本里——
//     un&shy;der&shy;stand 送进来是 "un\u00ADder\u00ADstand"，逐字查表必然落空（实测
//     命中的是 "un" -> UN）。一律删掉。
//   · 行末连字符断词：字幕两行 `well-` / `known`、EPUB 源文件里 `well-\n known`，取词
//     层把换行折成空格后变成 "well- known"。字母 + 连字符 + 空白串 + 字母 这一处各出一路：
//     option 1 留连字符（well-known，复合词本身带连字符）、option 2 去掉连字符
//     （under- stand -> understand，排版断开的普通词）。悬空连字符（pre- and post-war）
//     同样会出这两路变体，但 pre-and / preand 不是词条，查不到也就没有误报。
//   · 空白串：换行 / 制表 / NBSP / 窄 NBSP 等任意空白连写折成一个 U+0020（HTML 渲染
//     本来就把它们显示成一个空格；词典短语键只用单个 ASCII 空格）。
//
// 只对含空格分词类字母的文本生效（判据与 scan/word_scan.cpp 的 is_space_delimited_letter
// 同一个）：纯日文 / 中文查询串原样返回，变体集与此前逐字节相同，max_rewrite 的尾部逐码点
// 对齐前提（见 max_rewrite）在这些文本上照旧成立。
constexpr char32_t SOFT_HYPHEN = 0x00AD;

bool is_reflow_whitespace(char32_t c) {
  return c == 0x20 || (c >= 0x09 && c <= 0x0D) || c == 0xA0 || c == 0x1680 ||
         (c >= 0x2000 && c <= 0x200A) || c == 0x2028 || c == 0x2029 || c == 0x202F || c == 0x205F;
}

bool is_line_break_hyphen(char32_t c) {
  return c == U'-' || c == 0x2010;  // HYPHEN-MINUS / HYPHEN
}

std::u32string reflow_spaced_text(const std::u32string& text, bool keep_hyphen) {
  if (std::ranges::none_of(text, is_space_delimited_letter)) {
    return text;
  }
  std::u32string out;
  out.reserve(text.size());
  for (size_t i = 0; i < text.size(); ++i) {
    const char32_t c = text[i];
    if (c == SOFT_HYPHEN) {
      continue;
    }
    if (is_reflow_whitespace(c)) {
      size_t end = i;
      while (end < text.size() && (is_reflow_whitespace(text[end]) || text[end] == SOFT_HYPHEN)) {
        ++end;
      }
      out += U' ';
      i = end - 1;
      continue;
    }
    if (is_line_break_hyphen(c) && !out.empty() && is_space_delimited_letter(out.back())) {
      size_t end = i + 1;
      while (end < text.size() && (is_reflow_whitespace(text[end]) || text[end] == SOFT_HYPHEN)) {
        ++end;
      }
      if (end > i + 1 && end < text.size() && is_space_delimited_letter(text[end])) {
        if (keep_hyphen) out += c;
        i = end - 1;
        continue;
      }
    }
    out += c;
  }
  return out;
}

std::vector<TextProcessor> get_english_processors() {
  return {
      // 软连字符 / 换行断词 / 空白串归一（见 reflow_spaced_text）。
      {.options = 2,
       .process =
           [](const std::u32string& text, int opt) -> std::u32string {
             switch (opt) {
               case 1:
                 return reflow_spaced_text(text, true);
               case 2:
                 return reflow_spaced_text(text, false);
               default:
                 return text;
             }
           }},
      // BUG-2056：撇号写法归一（见上）。放在 lowercase 之前或之后都一样——两个处理器
      // 互不依赖，变体扇出会把两种组合都算出来。
      {.options = 2,
       .process =
           [](const std::u32string& text, int opt) -> std::u32string {
             switch (opt) {
               case 1:
                 return normalize_apostrophes(text, APOSTROPHE_ASCII);
               case 2:
                 return normalize_apostrophes(text, APOSTROPHE_RIGHT_SINGLE);
               default:
                 return text;
             }
           }},
      // lowercase
      {.options = 1, .process = [](const std::u32string& text, int opt) -> std::u32string {
         if (opt == 1) {
           return to_lowercase(text);
         }
         return text;
       }},
  };
}

// NFKC 兼容分解 + 正则合成（utf8proc）：折叠全角拉丁/数字、合字、上下标等
// 兼容字符到规范形（全角 Ａ -> 半角 A）。失败时回退原文。
//
// 带长调用 utf8proc_map，不用 utf8proc_NFKC：后者是 NULLTERM 模式，查询候选里的
// U+0000 会被当成串尾，`日本語\0日本語` 的 NFKC 变体塌成 `日本語`，命中后
// matched 却仍是整条候选——分词一段吞掉 NUL 和后面的词（HBK-AUDIT-007）。
std::u32string nfkc(const std::u32string& text) {
  const std::string utf8 = utf8::utf32to8(text);
  utf8proc_uint8_t* out = nullptr;
  const utf8proc_ssize_t len =
      utf8proc_map(reinterpret_cast<const utf8proc_uint8_t*>(utf8.data()),
                   static_cast<utf8proc_ssize_t>(utf8.size()), &out,
                   static_cast<utf8proc_option_t>(UTF8PROC_STABLE | UTF8PROC_COMPOSE | UTF8PROC_COMPAT));
  if (len < 0 || !out) {
    if (out) utf8proc_free(out);
    return text;
  }
  std::string result(reinterpret_cast<char*>(out), static_cast<std::size_t>(len));
  utf8proc_free(out);
  return utf8::utf8to32(result);
}

// https://github.com/yomidevs/yomitan/blob/3440451aecb23a43f308857969c890a55ce34a91/ext/js/language/ja/japanese.js#L489
// ASCII 字母数字 -> 全角等价（纯码点位移，无依赖）。与 NFKC 互补，覆盖词典里
// 以全角字母数字收录的条目。
std::u32string alphanumeric_to_fullwidth(const std::u32string& text) {
  std::u32string result;
  result.reserve(text.size());
  for (char32_t c : text) {
    if (is_in_range(c, U'0', U'9')) {
      c = static_cast<char32_t>(c + (0xff10 - 0x30));
    } else if (is_in_range(c, U'A', U'Z')) {
      c = static_cast<char32_t>(c + (0xff21 - 0x41));
    } else if (is_in_range(c, U'a', U'z')) {
      c = static_cast<char32_t>(c + (0xff41 - 0x61));
    }
    result += c;
  }
  return result;
}

// 上游 e7dfdea：异体字（異体字）-> 親字 标准化（来源 yomidevs/kanji-processor，MIT）。
// 上游用 C++23 #embed 嵌 full_list.json + 运行时 glaze 解析建 map；这里换成离线预生成
// 的 char32_t->char32_t 表（kanji_standardization_data.{h,cpp}），运行时零 JSON 解析，
// 且不依赖 MSVC/AppleClang 未必支持的 #embed。逐码点替换：命中变体则换親字，否则原样。
std::u32string standardize_kanji(const std::u32string& text) {
  static const auto map = [] {
    std::unordered_map<char32_t, char32_t> m;
    m.reserve(kanji_standardization::kVariantToParentCount);
    for (std::size_t i = 0; i < kanji_standardization::kVariantToParentCount; ++i) {
      const auto& entry = kanji_standardization::kVariantToParent[i];
      m[entry.variant] = entry.parent;
    }
    return m;
  }();

  std::u32string result;
  result.reserve(text.size());
  for (char32_t c : text) {
    auto it = map.find(c);
    result += it != map.end() ? it->second : c;
  }
  return result;
}

// 上游 9dc93b6：浊音迭代符（ゞ/ヾ）把前一假名 + 结合浊点经 NFC 合成浊音假名（こゞ→こご）。
char32_t add_dakuten(char32_t kana) {
  std::u32string pair = {kana, DAKUTEN};
  std::string utf8 = utf8::utf32to8(pair);
  utf8proc_uint8_t* out = utf8proc_NFC(reinterpret_cast<const utf8proc_uint8_t*>(utf8.c_str()));
  if (!out) {
    return kana;
  }
  std::u32string composed = utf8::utf8to32(std::string(reinterpret_cast<char*>(out)));
  utf8proc_free(out);
  return composed.size() == 1 ? composed.front() : kana;
}

char32_t expand_mark(char32_t prev, char32_t mark) {
  switch (mark) {
    case KANJI_ITERATION_MARK:
    case HIRAGANA_ITERATION_MARK:
    case KATAKANA_ITERATION_MARK:
      return prev;
    case HIRAGANA_VOICED_ITERATION_MARK:
    case KATAKANA_VOICED_ITERATION_MARK:
      return add_dakuten(prev);
    default:
      return 0;
  }
}

// 上游 9dc93b6：迭代符展开（佐々木→佐佐木、こゝ→ここ）。
std::u32string expand_iteration_marks(const std::u32string& text) {
  std::u32string result;
  result.reserve(text.size());
  for (size_t i = 0; i < text.size(); ++i) {
    result += text[i];
    if (i + 1 < text.size()) {
      char32_t expanded = expand_mark(text[i], text[i + 1]);
      if (expanded != 0) {
        result += expanded;
        ++i;
      }
    }
  }
  return result;
}

// 上游 ee0384b：全角数字 → 汉字数字（２→二）。ASCII 数字靠链中更早的
// alphanumeric_to_fullwidth 先转全角，变体扇出组合后同样命中（2月→２月→二月）。
constexpr std::u32string_view KANJI_NUMBERS = U"〇一二三四五六七八九";
std::u32string numbers_to_kanji(const std::u32string& text) {
  std::u32string result;
  result.reserve(text.size());
  for (char32_t c : text) {
    if (is_in_range(c, 0xff10, 0xff19)) {
      result += KANJI_NUMBERS[c - 0xff10];
    } else {
      result += c;
    }
  }
  return result;
}

// 上游 30ad52f + 3f0c2d9：删片假名中点（カルミナ・ブラーナ → カルミナブラーナ）。不少
// 国语辞典把外来语人名 / 复合词收成不带点的写法。只删夹在两个字符之间的点：串首 / 串尾
// 的点删了只会让同一个词条的匹配多吞一个「・」（扫描前缀「カルミナ・」命中カルミナ、
// 高亮却连点一起）。上游 3f0c2d9 的代码只保留了串尾的点，这里按它提交说明的意图把串首
// 的点也留下。
std::u32string strip_middle_dots(const std::u32string& text) {
  std::u32string result;
  result.reserve(text.size());
  for (size_t i = 0; i < text.size(); i++) {
    if (text[i] != KATAKANA_MIDDLE_DOT || i == 0 || i + 1 == text.size()) {
      result += text[i];
    }
  }
  return result;
}

// 上游 ad0be91：原文以「平假名 + 片假名词」收尾时这个片假名词的长度（不含打头的长音
// 符），否则 0。片假名词前面不是平假名（串首、汉字、标点）时同样是 0。
size_t katakana_word_length(const std::u32string& text) {
  size_t start = text.size();
  while (start > 0 && (is_katakana(text[start - 1]) || text[start - 1] == KANA_PROLONGED_SOUND_MARK)) {
    start--;
  }
  while (start < text.size() && text[start] == KANA_PROLONGED_SOUND_MARK) {
    start++;
  }
  return start > 0 && start < text.size() && is_hiragana(text[start - 1]) ? text.size() - start : 0;
}

// 上游 ad0be91：[variant] 允许被变形改写的尾部码点数。从两串末尾对齐往前走，原文里遇到
// 被删字符（っ / 中点）而变体同位置不是促音时停下——再往左的变体文本已经不是原文的样子
// （中点删掉了、っっ 折叠了），不许变形跨过去。
//
// 与上游的差别：一路走完都没停下时返回 SIZE_MAX（不限制）。上游返回走过的长度，对与原文
// 等长或更短的变体两者等价（改写量不会超过变体长度）；但 fork 有比原文**更长**的变体——
// 韩语拆字（부드러운 4 个音节 → 10 个兼容字母），上游的写法会把它的改写量限在音节数，
// ko.json 的长后缀规则就全被误杀。
//
// 前提：除删掉 っ / 中点、折叠 っっ 外，预处理不改变原文与变体尾部的码点对应。将来加入
// 会改长度的处理（上游的单个っ删除、强调序列折叠等）时，尾部逐码点对齐失效，要重写本函数。
// reflow_spaced_text（软连字符 / 断词 / 空白串）也改长度，但只作用于含空格分词类字母的文本，
// 那类文本里没有っ / 中点，本函数一路走完返回 SIZE_MAX，不受错位影响。
size_t max_rewrite(const std::u32string& source, const std::u32string& variant) {
  size_t length = 0;
  for (size_t s = source.size(); s > 0 && length < variant.size(); s--, length++) {
    const bool removable = is_sokuon(source[s - 1]) || source[s - 1] == KATAKANA_MIDDLE_DOT;
    if (removable && !is_sokuon(variant[variant.size() - length - 1])) {
      return length;
    }
  }
  return SIZE_MAX;
}

// TODO: implement rest of preprocessors
std::vector<TextProcessor> get_japanese_processors() {
  return {
      // 上游 1cb9b4b：NFKC 提到链首——半角片假名（ﾒｶﾞﾈ）须先归一成全宽才能被
      // 假名转换识别。仍满足「NFKC 在 english 的 to_lowercase 之前」（japanese 链先于
      // english 链）：全角 Ａ 先折成半角 A，再被 to_lowercase 小写成 a。
      {.options = 1,
       .process = [](const std::u32string& text, int opt) -> std::u32string { return opt == 1 ? nfkc(text) : text; }},
      // https://github.com/yomidevs/yomitan/blob/81d17d877fb18c62ba826210bf6db2b7f4d4deed/ext/js/language/ja/japanese-text-preprocessors.js#L66
      {.options = 2,
       .process =
           [](const std::u32string& text, int opt) -> std::u32string {
             switch (opt) {
               case 1:
                 return katakana_to_hiragana(text);
               case 2:
                 return hiragana_to_katakana(text);
               default:
                 return text;
             }
           }},
      // 上游 aaf75c9：强调折叠在假名转换后、宽度处理前（对齐上游链序）。
      // full_collapse 模式故意不挂链（见 collapse_emphatic_sequences 注释，BUG-1777）。
      {.options = 1,
       .process =
           [](const std::u32string& text, int opt) -> std::u32string {
             return opt == 1 ? collapse_emphatic_sequences(text) : text;
           }},
      {.options = 1,
       .process =
           [](const std::u32string& text, int opt) -> std::u32string {
         return opt == 1 ? alphanumeric_to_fullwidth(text) : text;
       }},
      // 上游 e7dfdea：异体字标准化处理器（独立于 NFKC，顺序无关）。
      {.options = 1,
       .process =
           [](const std::u32string& text, int opt) -> std::u32string {
         return opt == 1 ? standardize_kanji(text) : text;
       }},
      // 上游 9dc93b6 / ee0384b：迭代符展开与全角数字转汉字，按上游链序收尾。
      {.options = 1,
       .process =
           [](const std::u32string& text, int opt) -> std::u32string {
         return opt == 1 ? expand_iteration_marks(text) : text;
       }},
      {.options = 1, .process = [](const std::u32string& text, int opt) -> std::u32string {
         return opt == 1 ? numbers_to_kanji(text) : text;
       }},
      // 上游 30ad52f：删片假名中点，按上游链序挂在日语链尾。
      {.options = 1, .process = [](const std::u32string& text, int opt) -> std::u32string {
         return opt == 1 ? strip_middle_dots(text) : text;
       }}};
}
}  // namespace

// ─────────────────────────── 谚文拆字 / 合字 ───────────────────────────
//
// 韩语的 transform 表（assets/transforms/ko.json，导自 Yomitan 的
// korean-transforms.js）**整表用 Hangul 兼容字母书写**：`부드러운 → 부드럽다`
// 那条 ㅂ 不规则写成 `{"fromSuffix":"ㅇㅜㄴ","toSuffix":"ㅂㄷㅏ"}`。实测 2682 条
// rule 里 2681 条含兼容字母。而 Deinflector 是**字节级精确查表**
// （deinflector.cpp 的 suffix_transforms_.find），预合成音节串 "부드러운"
// （U+BD80 U+B4DC U+B7EC U+C6B4）里永远不存在 "ㅇㅜㄴ" 那三个码点，于是韩语
// 450 条 transform 一条都点不着火（BUG-2148）。
//
// 上游靠一对处理器把两边编码对齐：`disassembleHangul` 预处理拆字去匹配规则，
// `reassembleHangul` 后处理拼回音节去查词典索引。这里补的就是这一对。
//
// 拆到**简单字母**——复合元音 ㅘ 拆成 ㅗㅏ、复合终声 ㄺ 拆成 ㄹㄱ。这不是选择而是
// 实测：ko.json 的字符表里 ㅘㅙㅚㅝㅞㅟㅢ 与 ㄳㄵㄶㄺㄻㄼㄽㄾㄿㅀㅄ **一个都没有**，
// 表就是按拆到底写的。
namespace {
// 初声 19 个（L 索引 0..18）→ 兼容字母。
constexpr char32_t kLeadCompat[19] = {U'ㄱ', U'ㄲ', U'ㄴ', U'ㄷ', U'ㄸ', U'ㄹ', U'ㅁ',
                                      U'ㅂ', U'ㅃ', U'ㅅ', U'ㅆ', U'ㅇ', U'ㅈ', U'ㅉ',
                                      U'ㅊ', U'ㅋ', U'ㅌ', U'ㅍ', U'ㅎ'};
// 中声 21 个在兼容字母区连续排列，直接算：U+314F + V。
constexpr char32_t kVowelBase = 0x314F;
constexpr char32_t kVowelLast = 0x3163;
// 终声 28 个（T 索引 0 = 无终声）→ 兼容字母。
constexpr char32_t kTailCompat[28] = {0,    U'ㄱ', U'ㄲ', U'ㄳ', U'ㄴ', U'ㄵ', U'ㄶ',
                                      U'ㄷ', U'ㄹ', U'ㄺ', U'ㄻ', U'ㄼ', U'ㄽ', U'ㄾ',
                                      U'ㄿ', U'ㅀ', U'ㅁ', U'ㅂ', U'ㅄ', U'ㅅ', U'ㅆ',
                                      U'ㅇ', U'ㅈ', U'ㅊ', U'ㅋ', U'ㅌ', U'ㅍ', U'ㅎ'};

constexpr char32_t kSyllableFirst = 0xAC00;
constexpr char32_t kSyllableLast = 0xD7A3;
constexpr int kVowelCount = 21;
constexpr int kTailCount = 28;

// 复合字母 ↔ 组成它的两个简单字母。元音与终声共用一张表：两侧值域不相交
// （元音在 U+314F..U+3163，终声簇在 U+3133..U+3144），合成时再按位置校验。
struct JamoPair {
  char32_t complex_jamo;
  char32_t first;
  char32_t second;
};
constexpr JamoPair kComplexJamo[] = {
    {U'ㄳ', U'ㄱ', U'ㅅ'}, {U'ㄵ', U'ㄴ', U'ㅈ'}, {U'ㄶ', U'ㄴ', U'ㅎ'}, {U'ㄺ', U'ㄹ', U'ㄱ'},
    {U'ㄻ', U'ㄹ', U'ㅁ'}, {U'ㄼ', U'ㄹ', U'ㅂ'}, {U'ㄽ', U'ㄹ', U'ㅅ'}, {U'ㄾ', U'ㄹ', U'ㅌ'},
    {U'ㄿ', U'ㄹ', U'ㅍ'}, {U'ㅀ', U'ㄹ', U'ㅎ'}, {U'ㅄ', U'ㅂ', U'ㅅ'}, {U'ㅘ', U'ㅗ', U'ㅏ'},
    {U'ㅙ', U'ㅗ', U'ㅐ'}, {U'ㅚ', U'ㅗ', U'ㅣ'}, {U'ㅝ', U'ㅜ', U'ㅓ'}, {U'ㅞ', U'ㅜ', U'ㅔ'},
    {U'ㅟ', U'ㅜ', U'ㅣ'}, {U'ㅢ', U'ㅡ', U'ㅣ'},
};

bool is_compat_vowel(char32_t c) { return c >= kVowelBase && c <= kVowelLast; }

// 把复合字母摊成组成字母；简单字母原样追加。
void append_decomposed(std::u32string& out, char32_t jamo) {
  for (const auto& pair : kComplexJamo) {
    if (pair.complex_jamo == jamo) {
      out += pair.first;
      out += pair.second;
      return;
    }
  }
  out += jamo;
}

// 两个简单字母能否合成一个复合字母；不能则返回 0。
char32_t compose_pair(char32_t first, char32_t second) {
  for (const auto& pair : kComplexJamo) {
    if (pair.first == first && pair.second == second) return pair.complex_jamo;
  }
  return 0;
}

// 兼容字母 → 初声索引，非初声返回 -1。
int lead_index(char32_t c) {
  for (int i = 0; i < 19; i++) {
    if (kLeadCompat[i] == c) return i;
  }
  return -1;
}

// 兼容字母 → 终声索引，非终声返回 0（= 无终声）。
int tail_index(char32_t c) {
  for (int i = 1; i < kTailCount; i++) {
    if (kTailCompat[i] == c) return i;
  }
  return 0;
}
}  // namespace

std::u32string text_processor::disassemble_hangul(const std::u32string& text) {
  // 早退：串里既没有预合成音节也没有兼容字母时原样返回。这个处理器挂在**所有语言**
  // 共用的处理器链上（process() 无语言路由），日/英查询的每个变体都会过一遍它，
  // 而下面的 append_decomposed 对每个字符都要线性扫一遍复合字母表——不早退等于
  // 给非韩语查询白加一份开销。
  bool has_hangul = false;
  for (char32_t c : text) {
    if ((c >= kSyllableFirst && c <= kSyllableLast) || (c >= 0x3130 && c <= 0x318F)) {
      has_hangul = true;
      break;
    }
  }
  if (!has_hangul) return text;

  std::u32string out;
  // 单音节最大展开是 5，不是 3：`곿` = ㄱ + (ㅘ→ㅗㅏ) + (ㄳ→ㄱㅅ)。11172 个音节里
  // 1463 个展开成 5、5054 个展开成 4，按 3 倍预留则绝大多数韩语串都要 realloc。
  out.reserve(text.size() * 5);
  for (char32_t c : text) {
    if (c >= kSyllableFirst && c <= kSyllableLast) {
      const int s = static_cast<int>(c - kSyllableFirst);
      const int lead = s / (kVowelCount * kTailCount);
      const int vowel = (s % (kVowelCount * kTailCount)) / kTailCount;
      const int tail = s % kTailCount;
      append_decomposed(out, kLeadCompat[lead]);
      append_decomposed(out, kVowelBase + static_cast<char32_t>(vowel));
      if (tail != 0) append_decomposed(out, kTailCompat[tail]);
    } else {
      // 已经是兼容字母的复合形（用户直接输入、或词典里就这么写）也拆开，
      // 这样拆字后的串与 ko.json 的书写法完全同域。
      append_decomposed(out, c);
    }
  }
  return out;
}

std::u32string text_processor::reassemble_hangul(const std::u32string& text) {
  std::u32string out;
  out.reserve(text.size());
  const size_t n = text.size();
  size_t i = 0;
  while (i < n) {
    const int lead = lead_index(text[i]);
    if (lead < 0 || i + 1 >= n) {
      out += text[i++];
      continue;
    }
    // 中声：优先按两个简单元音合成复合元音（ㅗ+ㅏ → ㅘ）。
    char32_t vowel = text[i + 1];
    size_t vowel_len = 1;
    if (i + 2 < n) {
      const char32_t merged = compose_pair(text[i + 1], text[i + 2]);
      if (merged != 0 && is_compat_vowel(merged)) {
        vowel = merged;
        vowel_len = 2;
      }
    }
    if (!is_compat_vowel(vowel)) {
      out += text[i++];
      continue;
    }
    size_t j = i + 1 + vowel_len;
    // 终声：**只有后面不跟元音时才收**——这正是「ㅂ 是上一个音节的终声还是下一个
    // 音节的初声」的唯一判据。`ㅂㅜㄷㅡㄹㅓㅂㄷㅏ` 里第二个 ㅂ 后面是 ㄷ 不是元音，
    // 收进 러 得到 럽；`ㅎㅏㄱㅗ` 里 ㄱ 后面是 ㅗ，不收，另起一个音节 고。
    int tail = 0;
    size_t tail_len = 0;
    if (j < n) {
      if (j + 1 < n) {
        const char32_t merged = compose_pair(text[j], text[j + 1]);
        const int merged_tail = merged != 0 ? tail_index(merged) : 0;
        if (merged_tail != 0 && (j + 2 >= n || !is_compat_vowel(text[j + 2]))) {
          tail = merged_tail;
          tail_len = 2;
        }
      }
      if (tail_len == 0) {
        const int single = tail_index(text[j]);
        if (single != 0 && (j + 1 >= n || !is_compat_vowel(text[j + 1]))) {
          tail = single;
          tail_len = 1;
        }
      }
    }
    const int vowel_idx = static_cast<int>(vowel - kVowelBase);
    out += kSyllableFirst +
           static_cast<char32_t>((lead * kVowelCount + vowel_idx) * kTailCount + tail);
    i = j + tail_len;
  }
  return out;
}

std::string text_processor::reassemble_hangul_utf8(const std::string& text) {
  // U+3130..U+318F（兼容字母）在 UTF-8 里恒为 E3 84/85/86 xx。扫到这个两字节前缀
  // 才值得做编码转换；扫不到就一定没有可合成的字母，原样返回。判据是**超集**
  // （E3 84.. 还覆盖 U+3000..U+31BF 的别的字符），误判只是多做一次恒等转换，
  // 不会漏掉真正需要合成的串。
  bool maybe_jamo = false;
  for (size_t i = 0; i + 1 < text.size(); i++) {
    const auto b0 = static_cast<unsigned char>(text[i]);
    const auto b1 = static_cast<unsigned char>(text[i + 1]);
    if (b0 == 0xE3 && (b1 == 0x84 || b1 == 0x85 || b1 == 0x86)) {
      maybe_jamo = true;
      break;
    }
  }
  if (!maybe_jamo) return text;
  return utf8::utf32to8(reassemble_hangul(utf8::utf8to32(text)));
}

namespace {
std::vector<TextProcessor> get_korean_processors() {
  return {
      // 拆字（BUG-2148）。对不含谚文的文本是恒等变换，变体表按结果去重，
      // 所以日/英查询不会因为它多出任何一个变体。
      {.options = 1, .process = [](const std::u32string& text, int opt) -> std::u32string {
         return opt == 1 ? text_processor::disassemble_hangul(text) : text;
       }}};
}
}

namespace {
// 简体码点 → OpenCC 候选（STCharacters 全部候选按上游顺序，再接台/港字形；生成器见
// tool/native_gen/gen_opencc_st.py）。表外字符（已是繁體的字、假名、拉丁…）返回空。
std::span<const char32_t> traditional_candidates(char32_t ch) {
  const auto& table = opencc_st::kSimpToTrad;
  // 表里最小的键在 CJK 区，ASCII / 假名等常见字符不用进二分。
  if (ch < table.front().simplified) return {};
  const auto it = std::ranges::lower_bound(table, ch, {}, &opencc_st::SimpToTrad::simplified);
  if (it == table.end() || it->simplified != ch) return {};
  return std::span<const char32_t>(opencc_st::kCandidates).subspan(it->first, it->count);
}

// 繁體码点 → OpenCC TSCharacters 全部简体候选（上游顺序：乾 → 干 / 乾，鍾 → 钟 / 锺）。
// 表外字符（已是简体的字、假名、拉丁…）返回空。
std::span<const char32_t> simplified_candidates(char32_t ch) {
  const auto& table = opencc_st::kTradToSimp;
  if (ch < table.front().traditional) return {};
  const auto it = std::ranges::lower_bound(table, ch, {}, &opencc_st::TradToSimp::traditional);
  if (it == table.end() || it->traditional != ch) return {};
  return std::span<const char32_t>(opencc_st::kSimpCandidates).subspan(it->first, it->count);
}

// 逐字取 [candidates_of] 的全部候选做组合，按「各字所选候选的序号之和」从小到大保留
// 前 [max_variants] 个（首选项组合排第一），不含与 [text] 相同的那一个。简 → 繁、
// 繁 → 简两个方向共用这一份展开，只是候选表不同。
//
// 一字多候选（发 → 發/髮、干 → 幹/乾/干、乾 → 干/乾）只按首选项转会把头发转成
// 「頭發」、关系转成「關系」，词典永远对不上。这里把每个字的全部候选展开成多个拼写，
// 交给词典去认哪个是真词（头发 → 頭發 / 頭髮，只有 頭髮 命中）。
//
// 组合数随歧义字个数指数增长，所以按序号和截断。逐字扩展、每步排序截断即可得到全局
// 最优的前 K 个：一个全局前 K 的组合，它的任何前缀在该步一定也在前 K 内。扫描是逐
// 前缀分别调用的，短前缀（真正的词）组合数小、不会被截断；只有很长、歧义字很多的
// 前缀才会丢掉排序靠后的拼写。
template <typename CandidatesOf>
std::vector<std::u32string> expand_script_variants(const std::u32string& text, std::size_t max_variants,
                                                   CandidatesOf candidates_of) {
  std::vector<std::pair<std::u32string, std::size_t>> combos;
  bool any = false;
  for (std::size_t i = 0; i < text.size(); ++i) {
    const std::span<const char32_t> candidates = candidates_of(text[i]);
    if (candidates.empty()) continue;
    if (!any) {
      combos.emplace_back(text, 0);
      any = true;
    }
    std::vector<std::pair<std::u32string, std::size_t>> next;
    next.reserve(combos.size() * candidates.size());
    for (const auto& [combo, rank] : combos) {
      for (std::size_t c = 0; c < candidates.size(); ++c) {
        std::u32string extended = combo;
        extended[i] = candidates[c];
        next.emplace_back(std::move(extended), rank + c);
      }
    }
    std::ranges::stable_sort(next, {}, &std::pair<std::u32string, std::size_t>::second);
    if (next.size() > max_variants) next.resize(max_variants);
    combos = std::move(next);
  }
  std::vector<std::u32string> out;
  out.reserve(combos.size());
  for (auto& [combo, rank] : combos) {
    if (combo != text) out.push_back(std::move(combo));
  }
  return out;
}
}  // namespace

std::vector<std::u32string> text_processor::simplified_to_traditional_variants(const std::u32string& text,
                                                                               std::size_t max_variants) {
  return expand_script_variants(text, max_variants, traditional_candidates);
}

std::vector<std::u32string> text_processor::traditional_to_simplified_variants(const std::u32string& text,
                                                                               std::size_t max_variants) {
  return expand_script_variants(text, max_variants, simplified_candidates);
}

namespace {
// ─────────────────────────── 天城文（印地语）预处理 ───────────────────────────
// 挂在通用处理器链上、靠早退判据实现非天城文零开销（零分配、零变体）。原文始终以
// steps = 0 保留在变体表里。
constexpr char32_t kDevanagariChandrabindu = 0x0901;  // ँ
constexpr char32_t kDevanagariAnusvara = 0x0902;      // ं
constexpr char32_t kDevanagariVisarga = 0x0903;       // ः
constexpr char32_t kDevanagariNukta = 0x093C;         // ़
constexpr char32_t kDevanagariVirama = 0x094D;        // ्

bool is_devanagari_cp(char32_t c) {
  return (c >= 0x0900 && c <= 0x097F) || (c >= 0x1CD0 && c <= 0x1CFF) || (c >= 0xA8E0 && c <= 0xA8FF);
}

bool is_devanagari_letter(char32_t c) { return is_devanagari_cp(c) && is_space_delimited_letter(c); }

bool has_devanagari(std::u32string_view text) { return std::ranges::any_of(text, is_devanagari_cp); }

// 1. 剥离天城文里的零宽非连接/连接符（U+200C / U+200D，如 क्‍ष / र्‍य / श्रीमान्‌ / हिन्‌दी）。
// 排在鼻音规则前，使剥离后的 `हिन्दी` 仍可继续参与同部位鼻音 ↔ anusvara 归一化。
std::u32string strip_devanagari_joiners(std::u32string_view text) {
  const bool has_joiner = std::ranges::any_of(text, [](char32_t c) { return c == 0x200C || c == 0x200D; });
  if (!has_joiner || !has_devanagari(text)) return std::u32string(text);

  std::u32string out;
  out.reserve(text.size());
  for (char32_t c : text) {
    if (c != 0x200C && c != 0x200D) out.push_back(c);
  }
  return out;
}

char32_t devanagari_precomposed_nukta_base(char32_t c) {
  switch (c) {
    case 0x0929: return 0x0928;  // ऩ → न
    case 0x0931: return 0x0930;  // ऱ → र
    case 0x0934: return 0x0933;  // ऴ → ळ
    case 0x0958: return 0x0915;  // क़ → क
    case 0x0959: return 0x0916;  // ख़ → ख
    case 0x095A: return 0x0917;  // ग़ → ग
    case 0x095B: return 0x091C;  // ज़ → ज
    case 0x095C: return 0x0921;  // ड़ → ड
    case 0x095D: return 0x0922;  // ढ़ → ढ
    case 0x095E: return 0x092B;  // फ़ → फ
    case 0x095F: return 0x092F;  // य़ → य
    default: return 0;
  }
}

char32_t devanagari_precompose_nukta(char32_t base) {
  switch (base) {
    case 0x0915: return 0x0958;  // क + ़ → क़
    case 0x0916: return 0x0959;  // ख + ़ → ख़
    case 0x0917: return 0x095A;  // ग + ़ → ग़
    case 0x091C: return 0x095B;  // ज + ़ → ज़
    case 0x0921: return 0x095C;  // ड + ़ → ड़
    case 0x0922: return 0x095D;  // ढ + ़ → ढ़
    case 0x092B: return 0x095E;  // फ + ़ → फ़
    case 0x092F: return 0x095F;  // य + ़ → य़
    default: return 0;
  }
}

char32_t precomposed_nukta_at(std::u32string_view text, std::size_t i) {
  if (i + 1 >= text.size() || text[i + 1] != kDevanagariNukta) return 0;
  return devanagari_precompose_nukta(text[i]);
}

// 2a. 去 nukta 回落（क़ → क、ज़ → ज、फ़ → फ 等，含规范分解 U+093C 与预组合码位）。
std::u32string strip_devanagari_nukta(std::u32string_view text) {
  const bool any = std::ranges::any_of(
      text, [](char32_t c) { return c == kDevanagariNukta || devanagari_precomposed_nukta_base(c) != 0; });
  if (!any) return std::u32string(text);

  std::u32string out;
  out.reserve(text.size());
  for (char32_t c : text) {
    if (c == kDevanagariNukta) continue;
    const char32_t base = devanagari_precomposed_nukta_base(c);
    out.push_back(base != 0 ? base : c);
  }
  return out;
}

// 2b. 预组合 nukta（NFC `base + U+093C` → U+0958..U+095F），补充链首 nfkc（反方向）
// 以便 NFC 查询也能命中按旧版预组合码位建索引的词典。
std::u32string precompose_devanagari_nukta(std::u32string_view text) {
  bool any = false;
  for (std::size_t i = 0; i + 1 < text.size(); ++i) {
    if (precomposed_nukta_at(text, i) != 0) {
      any = true;
      break;
    }
  }
  if (!any) return std::u32string(text);

  std::u32string out;
  out.reserve(text.size());
  std::size_t i = 0;
  while (i < text.size()) {
    if (const char32_t pre = precomposed_nukta_at(text, i); pre != 0) {
      out.push_back(pre);
      i += 2;
    } else {
      out.push_back(text[i]);
      ++i;
    }
  }
  return out;
}

// 2c. 反向补 nukta（U+093C）：印地语真实语料（EPUB / 字幕 / OCR）常省略 nukta
// （जिंदगी / बाजार / रोज / फिल्म / फर्क），而规范词典（Wiktionary / WTY）词头带 nukta
// （ज़िंदगी / बाज़ार / रोज़ / फ़िल्म / फ़र्क़）。仅针对印地语标准 7 辅音（क ख ग ज ड ढ फ）
// 展开，且卷舌闪音 ड़/ढ़ 在印地语中不出现在词首、非字母之后（।॥॰०-९）或 virama 后
// （पण्डित / अड्डा），故跳过这两类位置。
bool is_devanagari_nukta_base(char32_t c) {
  switch (c) {
    case 0x0915:  // क → क़
    case 0x0916:  // ख → ख़
    case 0x0917:  // ग → ग़
    case 0x091C:  // ज → ज़
    case 0x0921:  // ड → ड़
    case 0x0922:  // ढ → ढ़
    case 0x092B:  // फ → फ़
      return true;
    default:
      return false;
  }
}

bool is_devanagari_nukta_insert_site(std::u32string_view text, std::size_t i) {
  const char32_t c = text[i];
  if (!is_devanagari_nukta_base(c)) return false;
  if (i + 1 < text.size() && text[i + 1] == kDevanagariNukta) return false;
  if ((c == 0x0921 || c == 0x0922) &&
      (i == 0 || !is_devanagari_letter(text[i - 1]) || text[i - 1] == kDevanagariVirama)) {
    return false;
  }
  return true;
}

std::u32string insert_nuktas_at(std::u32string_view text, const std::vector<std::size_t>& chosen) {
  std::u32string out;
  out.reserve(text.size() + chosen.size());
  std::size_t next_pick = 0;
  for (std::size_t i = 0; i < text.size(); ++i) {
    out.push_back(text[i]);
    if (next_pick < chosen.size() && i == chosen[next_pick]) {
      out.push_back(kDevanagariNukta);
      ++next_pick;
    }
  }
  return out;
}

void emit_nukta_combinations(std::u32string_view text, const std::vector<std::size_t>& sites, std::size_t start,
                             std::size_t target_k, std::size_t max_variants, std::vector<std::size_t>& chosen,
                             std::vector<std::pair<std::u32string, int>>& out) {
  if (out.size() >= max_variants) return;
  if (chosen.size() == target_k) {
    out.emplace_back(insert_nuktas_at(text, chosen), static_cast<int>(target_k));
    return;
  }
  const std::size_t remaining = target_k - chosen.size();
  std::size_t i = start;
  while (i + remaining <= sites.size() && out.size() < max_variants) {
    chosen.push_back(sites[i]);
    emit_nukta_combinations(text, sites, i + 1, target_k, max_variants, chosen, out);
    chosen.pop_back();
    ++i;
  }
}

// 3. 五类同部位鼻音（varga）与 anusvara（ं）双向归一：
//    软腭 {क ख ग घ क़ ख़ ग़} ↔ ङ+्，硬腭 {च छ ज झ ज़} ↔ ञ+्，卷舌 {ट ठ ड ढ ड़ ढ़} ↔ ण+्，
//    齿音 {त थ द ध} ↔ न+्，双唇 {प फ ब भ फ़} ↔ म+्。
// 仅对同部位塞音生效，不误改叠鼻音（अन्न/अम्मा/सम्मान）、非同部位复辅音（जन्म/अन्य），
// 也不展开擦音/半元音/词尾前的 anusvara（संस्कृत/सिंह/किताबें/मैं）。
char32_t homorganic_nasal_for_stop(char32_t stop) {
  switch (stop) {
    case 0x0915: case 0x0916: case 0x0917: case 0x0918:  // क ख ग घ
    case 0x0958: case 0x0959: case 0x095A:               // क़ ख़ ग़
      return 0x0919;  // ङ
    case 0x091A: case 0x091B: case 0x091C: case 0x091D:  // च छ ज झ
    case 0x095B:                                         // ज़
      return 0x091E;  // ञ
    case 0x091F: case 0x0920: case 0x0921: case 0x0922:  // ट ठ ड ढ
    case 0x095C: case 0x095D:                            // ड़ ढ़
      return 0x0923;  // ण
    case 0x0924: case 0x0925: case 0x0926: case 0x0927:  // त थ द ध
      return 0x0928;  // न
    case 0x092A: case 0x092B: case 0x092C: case 0x092D:  // प फ ब भ
    case 0x095E:                                         // फ़
      return 0x092E;  // म
    default:
      return 0;
  }
}

bool can_precede_anusvara(char32_t c) {
  return is_devanagari_letter(c) && c != kDevanagariVirama && c != kDevanagariAnusvara &&
         c != kDevanagariChandrabindu && c != kDevanagariVisarga;
}

bool is_homorganic_nasal_at(std::u32string_view text, std::size_t i) {
  return i > 0 && i + 2 < text.size() && text[i + 1] == kDevanagariVirama &&
         can_precede_anusvara(text[i - 1]) && text[i] == homorganic_nasal_for_stop(text[i + 2]);
}

std::u32string homorganic_nasal_to_anusvara(std::u32string_view text) {
  bool any = false;
  for (std::size_t i = 1; i + 2 < text.size(); ++i) {
    if (is_homorganic_nasal_at(text, i)) {
      any = true;
      break;
    }
  }
  if (!any) return std::u32string(text);

  std::u32string out;
  out.reserve(text.size());
  std::size_t i = 0;
  while (i < text.size()) {
    if (is_homorganic_nasal_at(text, i)) {
      out.push_back(kDevanagariAnusvara);
      i += 2;  // 跳过 virama
    } else {
      out.push_back(text[i]);
      ++i;
    }
  }
  return out;
}

std::u32string anusvara_to_homorganic_nasal(std::u32string_view text) {
  bool any = false;
  for (std::size_t i = 0; i + 1 < text.size(); ++i) {
    if (text[i] == kDevanagariAnusvara && homorganic_nasal_for_stop(text[i + 1]) != 0) {
      any = true;
      break;
    }
  }
  if (!any) return std::u32string(text);

  std::u32string out;
  out.reserve(text.size() + 4);
  for (std::size_t i = 0; i < text.size(); ++i) {
    if (text[i] == kDevanagariAnusvara && i + 1 < text.size()) {
      const char32_t nasal = homorganic_nasal_for_stop(text[i + 1]);
      if (nasal != 0) {
        out.push_back(nasal);
        out.push_back(kDevanagariVirama);
        continue;
      }
    }
    out.push_back(text[i]);
  }
  return out;
}

// 4. chandrabindu（ँ）↔ anusvara（ं）双向变体（गाँव ↔ गांव、आँख ↔ आंख、हँसना ↔ हंसना）。
// 顶线（shirorekha）上方带笔画的元音/元音符后，天城文正字法只写 anusvara（ं）不写
// chandrabindu（ँ），反向 ं → ँ 必须跳过这些位置（गांवों → गाँवों 而非 *गाँवोँ；
// किताबें / में / हैं / लड़कों 不产伪变体）。
bool is_devanagari_above_shirorekha_vowel(char32_t c) {
  switch (c) {
    case 0x0908:  // ई
    case 0x0910:  // ऐ
    case 0x0911:  // ऑ
    case 0x0912:  // ऒ
    case 0x0913:  // ओ
    case 0x0914:  // औ
    case 0x093F:  // ि
    case 0x0940:  // ी
    case 0x0945:  // ॅ
    case 0x0946:  // ॆ
    case 0x0947:  // े
    case 0x0948:  // ै
    case 0x0949:  // ॉ
    case 0x094A:  // ॊ
    case 0x094B:  // ो
    case 0x094C:  // ौ
      return true;
    default:
      return false;
  }
}

std::u32string convert_devanagari_chandrabindu_to_anusvara(std::u32string_view text) {
  if (!text.contains(kDevanagariChandrabindu)) return std::u32string(text);
  std::u32string out(text);
  for (char32_t& c : out) {
    if (c == kDevanagariChandrabindu) c = kDevanagariAnusvara;
  }
  return out;
}

std::u32string convert_devanagari_anusvara_to_chandrabindu(std::u32string_view text) {
  if (!text.contains(kDevanagariAnusvara)) return std::u32string(text);
  auto convertible = [text](std::size_t i) {
    return i > 0 && text[i] == kDevanagariAnusvara && can_precede_anusvara(text[i - 1]) &&
           !is_devanagari_above_shirorekha_vowel(text[i - 1]);
  };
  bool any = false;
  for (std::size_t i = 1; i < text.size(); ++i) {
    if (convertible(i)) {
      any = true;
      break;
    }
  }
  if (!any) return std::u32string(text);

  std::u32string out(text);
  for (std::size_t i = 1; i < out.size(); ++i) {
    if (convertible(i)) out[i] = kDevanagariChandrabindu;
  }
  return out;
}

std::vector<TextProcessor> get_devanagari_processors() {
  return {
      {.options = 1,
       .process_view = [](std::u32string_view text, int opt) {
         return opt == 1 ? strip_devanagari_joiners(text) : std::u32string(text);
       }},
      {.options = 2,
       .process_view = [](std::u32string_view text, int opt) {
         if (opt == 1) return strip_devanagari_nukta(text);
         if (opt == 2) return precompose_devanagari_nukta(text);
         return std::u32string(text);
       }},
      {.options = 2,
       .process_view = [](std::u32string_view text, int opt) {
         if (opt == 1) return homorganic_nasal_to_anusvara(text);
         if (opt == 2) return anusvara_to_homorganic_nasal(text);
         return std::u32string(text);
       }},
      {.options = 2,
       .process_view = [](std::u32string_view text, int opt) {
         if (opt == 1) return convert_devanagari_chandrabindu_to_anusvara(text);
         if (opt == 2) return convert_devanagari_anusvara_to_chandrabindu(text);
         return std::u32string(text);
       }},
  };
}
}  // namespace

std::vector<std::pair<std::u32string, int>> text_processor::devanagari_nukta_insertion_variants(
    std::u32string_view text, std::size_t max_variants) {
  if (max_variants == 0) return {};
  std::vector<std::size_t> sites;
  for (std::size_t i = 0; i < text.size(); ++i) {
    if (is_devanagari_nukta_insert_site(text, i)) sites.push_back(i);
  }
  if (sites.empty()) return {};

  std::vector<std::pair<std::u32string, int>> out;
  const std::size_t max_possible =
      sites.size() <= 16 ? ((std::size_t{1} << sites.size()) - 1) : max_variants;
  out.reserve(std::min(max_variants, max_possible));
  std::vector<std::size_t> chosen;
  // 按编辑距离 k = 1, 2, ... 逐层展开，单点补 nukta 永远优先于多点组合。
  std::size_t k = 1;
  while (k <= sites.size() && out.size() < max_variants) {
    chosen.clear();
    chosen.reserve(k);
    emit_nukta_combinations(text, sites, 0, k, max_variants, chosen, out);
    ++k;
  }
  return out;
}

namespace {
// 整条预处理链，进程内只拼一次（此前每次 process() 都重建这张表：十几个
// std::function 加各自的 option 列表，一次查词要建十几遍）。
const std::vector<TextProcessor>& all_processors() {
  static const std::vector<TextProcessor> processors = [] {
    std::vector<TextProcessor> all = get_japanese_processors();
    auto append = [&all](std::vector<TextProcessor> more) {
      all.insert(all.end(), std::make_move_iterator(more.begin()), std::make_move_iterator(more.end()));
    };
    append(get_english_processors());
    append(get_diacritic_removal_processors());
    append(get_devanagari_processors());
    // 韩语拆字**必须挂在链尾**，这是一条隐式但要命的顺序不变式：链首附近的 nfkc
    // （get_japanese_processors 里那条）会把兼容字母兼容分解再规范合成回预合成音节，
    // NFKC("ㅂㅜㄷㅡ") == "부드"。把 get_korean_processors 前移到 nfkc 之前，拆字会被
    // 静默撤销、BUG-2148 原样复发，且端到端测试之外的任何单测都照绿。
    // 守卫见 korean_hangul_lookup_test 的「链序」一组。
    //
    // 反向也靠这个顺序：NFD 形式的韩语（U+1100 组合字母块，macOS 文件名/字幕常见）
    // disassemble_hangul 的早退范围认不出，靠链首 nfkc 先归一成预合成音节，韩语处理器
    // 在链尾正好接住。
    append(get_korean_processors());
    return all;
  }();
  return processors;
}

using VariantList = std::vector<std::pair<std::u32string, int>>;

// 按拼写升序排，同一拼写只留步数最少的一条。
void normalize_variants(VariantList& variants) {
  std::ranges::sort(variants, [](const auto& a, const auto& b) {
    const int order = a.first.compare(b.first);
    return order != 0 ? order < 0 : a.second < b.second;
  });
  const auto dup = std::ranges::unique(variants, {}, &VariantList::value_type::first);
  variants.erase(dup.begin(), dup.end());
}

bool has_precomposed_nukta(std::u32string_view s) {
  return std::ranges::any_of(s, [](char32_t c) { return devanagari_precomposed_nukta_base(c) != 0; });
}

// 天城文反向补 nukta 展开（जिंदगी → ज़िंदगी、बाजार → बाज़ार、फर्क → फ़र्क़、
// बाजारों → बाज़ारों → बाज़ार）：挂在固定处理器链之后，按总步数（基础变体步数 +
// 插入 nukta 个数）从小到大收集并去重，总新增数受 kMaxDevanagariNuktaVariants 封顶，
// 既与同部位鼻音 / joiner 变体自然组合（जिन्दगी → ज़िन्दगी / ज़िंदगी），又避免与
// 处理器链乘性爆炸。原文始终保持 steps = 0。
void append_devanagari_nukta_variants(VariantList& variants) {
  VariantList nukta_candidates;
  for (const auto& [base_text, base_steps] : variants) {
    if (has_precomposed_nukta(base_text)) continue;
    for (auto& [expanded, added] :
         text_processor::devanagari_nukta_insertion_variants(base_text,
                                                             text_processor::kMaxDevanagariNuktaVariants)) {
      nukta_candidates.emplace_back(std::move(expanded), base_steps + added);
    }
  }
  if (nukta_candidates.empty()) return;

  normalize_variants(nukta_candidates);
  std::erase_if(nukta_candidates, [&variants](const auto& cand) {
    const auto it = std::ranges::lower_bound(variants, cand.first, {}, &VariantList::value_type::first);
    return it != variants.end() && it->first == cand.first && it->second <= cand.second;
  });
  if (nukta_candidates.empty()) return;

  if (nukta_candidates.size() > text_processor::kMaxDevanagariNuktaVariants) {
    std::ranges::stable_sort(nukta_candidates, [](const auto& a, const auto& b) {
      return a.second != b.second ? a.second < b.second : a.first < b.first;
    });
    nukta_candidates.resize(text_processor::kMaxDevanagariNuktaVariants);
  }
  for (auto& cand : nukta_candidates) variants.push_back(std::move(cand));
  normalize_variants(variants);
}
}  // namespace

// https://github.com/yomidevs/yomitan/blob/81d17d877fb18c62ba826210bf6db2b7f4d4deed/ext/js/language/translator.js#L564
std::vector<TextVariant> text_processor::process(const std::string& src, bool chinese_simp_to_trad,
                                                 char32_t next_char) {
  const std::u32string source = utf8::utf8to32(src);
  // 上游 ad0be91：结尾落在片假名词中间（见头文件 [next_char]）——只认原文、不许还原。
  const size_t katakana_word = katakana_word_length(source);
  if (katakana_word > 0 && (is_katakana(next_char) || next_char == KANA_PROLONGED_SOUND_MARK)) {
    return {TextVariant{.text = src, .steps = 0, .max_rewrite = 0}};
  }

  // 变体表：按拼写升序、同一拼写只留步数最少的一条。结果的顺序会一路带进
  // lookup 的同长度取舍（先到先得，见 lookup.cpp merge_terms），所以这里的次序是
  // 行为的一部分：码点字典序，与此前用 std::map<u32string, int> 时逐字节相同。
  VariantList variants;
  variants.emplace_back(source, 0);

  for (const TextProcessor& processor : all_processors()) {
    // 「不改写」的产物就是 variants 里已有的那些（见 TextProcessor）；改写的产物与
    // 原串相同时同理（步数不加、条目已在）。绝大多数查询串在绝大多数处理器上都是
    // 这种情况，整轮不新增条目也就不必重排。
    const std::size_t base = variants.size();
    for (std::size_t i = 0; i < base; ++i) {
      for (int option = 1; option <= processor.options; ++option) {
        std::u32string processed = processor.process_view ? processor.process_view(variants[i].first, option)
                                                          : processor.process(variants[i].first, option);
        if (processed == variants[i].first) continue;
        const int steps = variants[i].second + 1;
        variants.emplace_back(std::move(processed), steps);
      }
    }
    if (variants.size() != base) normalize_variants(variants);
  }

  // 天城文反向补 nukta 展开（非天城文直接跳过，零开销；原文始终保持 steps = 0）。
  if (has_devanagari(source)) {
    append_devanagari_nukta_variants(variants);
  }

  // 简繁双向只在调用方判定这次按中文处理时展开（引擎无语言路由，由 LookupOptions
  // 传入；非中文查询的变体集与此前逐字节一致）。挂在链尾、对每个已有变体两个方向各
  // 展开一次：原形变体始终保留，另一种字形的拼写是额外多出的若干个（steps + 1，同长度
  // 时排在原形之后）。两个方向都要：词典按简体建索引时繁體查询（之間 → 之间）要靠
  // 繁 → 简，按繁體建索引时简体查询（之间 → 之間）要靠简 → 繁（反馈 3FY6vTqwV-）；
  // 简繁混排的文本（头髮）各自朝一种字形收敛（頭髮 / 头发）。
  if (chinese_simp_to_trad) {
    const std::size_t base = variants.size();
    for (std::size_t i = 0; i < base; ++i) {
      const int steps = variants[i].second + 1;
      for (auto& traditional : simplified_to_traditional_variants(variants[i].first)) {
        variants.emplace_back(std::move(traditional), steps);
      }
      for (auto& simplified : traditional_to_simplified_variants(variants[i].first)) {
        variants.emplace_back(std::move(simplified), steps);
      }
    }
    if (variants.size() != base) normalize_variants(variants);
  }

  return variants | std::views::transform([&source, katakana_word](const auto& v) {
           return TextVariant{.text = utf8::utf32to8(v.first),
                              .steps = v.second,
                              .min_rewrite = katakana_word,
                              .max_rewrite = max_rewrite(source, v.first)};
         }) |
         std::ranges::to<std::vector>();
}

namespace text_processor {

namespace {

bool is_fold_removed(char32_t c) {
  switch (utf8proc_category(static_cast<utf8proc_int32_t>(c))) {
    case UTF8PROC_CATEGORY_ZS:
    case UTF8PROC_CATEGORY_ZL:
    case UTF8PROC_CATEGORY_ZP:
    case UTF8PROC_CATEGORY_PC:
    case UTF8PROC_CATEGORY_PD:
    case UTF8PROC_CATEGORY_PS:
    case UTF8PROC_CATEGORY_PE:
    case UTF8PROC_CATEGORY_PI:
    case UTF8PROC_CATEGORY_PF:
    case UTF8PROC_CATEGORY_PO:
      return true;
    default:
      return false;
  }
}

// 元音附标文字（婆罗米系，外加元音必写的它拿那）：元音符、halant、鼻化符、声调都是 Mn，
// 却是词本身的拼写，删掉就成了另一个词。按 Unicode 区块列，区间按码位升序。
constexpr std::pair<char32_t, char32_t> kSpellingMarkBlocks[] = {
    {0x0780, 0x07BF},    // Thaana
    {0x0900, 0x109F},    // Devanagari … Sinhala、Thai、Lao、Tibetan、Myanmar
    {0x1700, 0x17FF},    // Tagalog、Hanunoo、Buhid、Tagbanwa、Khmer
    {0x1900, 0x19DF},    // Limbu、Tai Le、New Tai Lue
    {0x1A00, 0x1AAF},    // Buginese、Tai Tham
    {0x1B00, 0x1C4F},    // Balinese、Sundanese、Batak、Lepcha
    {0x1CD0, 0x1CFF},    // Vedic Extensions
    {0xA800, 0xA82F},    // Syloti Nagri
    {0xA880, 0xA95F},    // Saurashtra、Devanagari Extended、Kayah Li、Rejang
    {0xA980, 0xAADF},    // Javanese、Myanmar Extended-A/B、Cham、Tai Viet
    {0xAAE0, 0xAAFF},    // Meetei Mayek Extensions
    {0xABC0, 0xABFF},    // Meetei Mayek
    {0x11000, 0x11FFF},  // 辅助平面的婆罗米系文字
};

// 词头折叠第 4 步要删的组合附加符：默认删全部 Mn（变音符、元音点、变体选择符 / IVS、蒙古文
// 自由变体选择符……都不改变词的身份），只留构词必需的——假名浊点 / 半浊点与
// kSpellingMarkBlocks。新的可选附加符不用登记就会被删，要登记的是「删了会变成另一个词」的。
bool is_fold_stripped_mark(char32_t c) {
  if (utf8proc_category(static_cast<utf8proc_int32_t>(c)) != UTF8PROC_CATEGORY_MN) return false;
  if (c == 0x3099 || c == 0x309A) return false;
  return std::ranges::none_of(kSpellingMarkBlocks,
                              [c](const auto& block) { return c >= block.first && c <= block.second; });
}

// 第 2–3 步：NFKD + 大小写折叠（未合成）。[text] 已是合法 UTF-8。失败（不该发生：
// 输入已清洗）时返回空，调用方按「原文」处理。
std::u32string fold_decompose(std::string_view text) {
  constexpr auto kOptions =
      static_cast<utf8proc_option_t>(UTF8PROC_STABLE | UTF8PROC_DECOMPOSE | UTF8PROC_COMPAT | UTF8PROC_CASEFOLD);
  const auto* str = reinterpret_cast<const utf8proc_uint8_t*>(text.data());
  const auto len = static_cast<utf8proc_ssize_t>(text.size());
  std::u32string out(text.size() + 8, U'\0');
  for (int attempt = 0; attempt < 2; attempt++) {
    const utf8proc_ssize_t n = utf8proc_decompose(str, len, reinterpret_cast<utf8proc_int32_t*>(out.data()),
                                                  static_cast<utf8proc_ssize_t>(out.size()), kOptions);
    if (n < 0) return utf8::utf8to32(text);
    if (static_cast<size_t>(n) <= out.size()) {
      out.resize(static_cast<size_t>(n));
      return out;
    }
    out.assign(static_cast<size_t>(n), U'\0');
  }
  return utf8::utf8to32(text);
}

// NFC 合成（就地）。
void fold_compose(std::u32string& text) {
  if (text.empty()) return;
  const utf8proc_ssize_t n =
      utf8proc_normalize_utf32(reinterpret_cast<utf8proc_int32_t*>(text.data()),
                               static_cast<utf8proc_ssize_t>(text.size()),
                               static_cast<utf8proc_option_t>(UTF8PROC_STABLE | UTF8PROC_COMPOSE));
  if (n >= 0) text.resize(static_cast<size_t>(n));
}

void append_utf8(std::string& out, const std::u32string& text) {
  utf8::utf32to8(text.begin(), text.end(), std::back_inserter(out));
}

}  // namespace

std::string mdx_strip_key(std::string_view key, bool case_sensitive) { return mdx_key_form(key, true, case_sensitive); }

std::string mdx_key_form(std::string_view key, bool strip, bool case_sensitive) {
  std::string valid;
  if (!utf8::is_valid(key.begin(), key.end())) {
    utf8::replace_invalid(key.begin(), key.end(), std::back_inserter(valid), 0xFFFD);
    key = valid;
  }
  std::string out;
  out.reserve(key.size());
  for (auto it = key.begin(); it != key.end();) {
    char32_t c = utf8::next(it, key.end());
    // MDict 只删 ASCII 里非字母数字的字符（空白、标点、符号、控制字符）；全角 / CJK
    // 标点照留。实测 86 本 StripKey MDX 的键序与此逐对一致（见 util/mdx_key_compare.hpp）。
    if (strip && mdx_strip_removes(c)) continue;
    if (!case_sensitive) c = static_cast<char32_t>(utf8proc_tolower(static_cast<utf8proc_int32_t>(c)));
    utf8::append(c, std::back_inserter(out));
  }
  return out;
}

std::string headword_fold(std::string_view key, bool* fell_back) {
  if (fell_back) *fell_back = false;
  // ASCII 快路：NFKC / 去变音 / 假名对 ASCII 都是恒等，ASCII 的 Z* / P* 都在
  // mdx_strip_removes 里，所以只剩「留字母数字、转小写」（与慢路同一判据）。大词典里几十万条
  // 拉丁键走这里，省掉 utf8proc 往返。第 7 步：留下的为空时，键里全是 ASCII 非字母数字，
  // 删掉它们的那一级退回也为空，直接退回整个键（只转小写）。
  const bool ascii = std::all_of(key.begin(), key.end(), [](char c) { return static_cast<unsigned char>(c) < 0x80; });
  if (ascii) {
    std::string out;
    out.reserve(key.size());
    for (char c : key) {
      if (mdx_strip_removes(static_cast<unsigned char>(c))) continue;
      out.push_back(c >= 'A' && c <= 'Z' ? static_cast<char>(c - 'A' + 'a') : c);
    }
    if (!out.empty() || key.empty()) return out;
    if (fell_back) *fell_back = true;
    out.reserve(key.size());
    for (char c : key) out.push_back(c >= 'A' && c <= 'Z' ? static_cast<char>(c - 'A' + 'a') : c);
    return out;
  }

  // 1. 非法字节 → U+FFFD。
  std::string valid;
  if (!utf8::is_valid(key.begin(), key.end())) {
    utf8::replace_invalid(key.begin(), key.end(), std::back_inserter(valid), 0xFFFD);
    key = valid;
  }
  // 2–3. NFKD + 大小写折叠。
  const std::u32string decomposed = fold_decompose(key);
  // 4. 删不构词的组合附加符（is_fold_stripped_mark）与 ASCII 非字母数字（mdx_strip_removes），NFC。
  std::u32string text;
  text.reserve(decomposed.size());
  for (char32_t c : decomposed) {
    if (mdx_strip_removes(c)) continue;
    if (is_fold_stripped_mark(c)) continue;
    text.push_back(c);
  }
  fold_compose(text);
  // 5. 片假名 → 平假名。
  text = katakana_to_hiragana(text);
  // 6. 删 Z* / P*。
  std::erase_if(text, [](char32_t c) { return is_fold_removed(c); });

  std::string out;
  if (!text.empty()) {
    append_utf8(out, text);
    return out;
  }
  // 7. 没有实字：退回 1–3 步（NFKC + 大小写折叠）。先对删掉 ASCII 非字母数字的形做
  // （与 mdx_strip_key 同形，StripKey 下相等的键退回结果也相等：`。` 与 `。!`）；那也为空
  // （只剩 ASCII 符号 / 空白，如 `+` `...`）才对整个键做。
  if (fell_back) *fell_back = true;
  const std::string stripped = mdx_strip_key(key, /*case_sensitive=*/true);
  std::u32string base = fold_decompose(stripped.empty() ? key : std::string_view(stripped));
  fold_compose(base);
  append_utf8(out, base);
  return out;
}

}  // namespace text_processor
