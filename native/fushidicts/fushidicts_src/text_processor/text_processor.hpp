#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

/// 一个查询变体。[min_rewrite] / [max_rewrite] 约束拿它做变形还原时**允许改写的尾部
/// 码点数**（上游 hoshidicts ad0be91）：还原形与变体逐字节比，从第一个不同处到变体
/// 末尾的码点数记为改写量（只在尾部追加不算改写，见 lookup.cpp rewritten_chars）。
///  - 改写量 > max_rewrite 的还原丢弃：原文里的中点 / 被折叠掉的っ 这一处不许被变形
///    跨过——「行・った」删点成「行った」后不得经「った → く」还原成 行く（改写 2 个
///    码点，越过了点）；只改写点右边的部分照常允许（見・た → 見た → 見る 改写 1 个）。
///    原文本身含中点时同样受限（变体「見・た」也只许改写 1 个码点）。
///  - 0 < 改写量 < min_rewrite 的还原丢弃：原文以「平假名 + 片假名词」收尾时，变形
///    要么不动片假名词，要么把整段片假名一起改写（行きマス → 行く 可以，只改写片假名
///    词末尾一两个字不行）。
struct TextVariant {
  std::string text;
  int steps;
  std::size_t min_rewrite = 0;
  std::size_t max_rewrite = SIZE_MAX;
};

namespace text_processor {
/// [chinese_simp_to_trad]：这次查词按中文处理时才置 true，额外产出另一种字形的拼写，
/// **双向**：简体 → 繁體（OpenCC STCharacters 全部候选 + 台/港字形，见
/// simplified_to_traditional_variants）让按繁體建索引的词典命中简体查询；繁體 → 简体
/// （OpenCC TSCharacters 全部候选，见 traditional_to_simplified_variants）让按简体建
/// 索引的词典命中繁體查询（之間 → 之间）。原形变体照常保留，另一种字形是额外的变体，
/// 所以「我们」能命中更长的「我們」，而不是只在原文零结果时才回落。默认 false：非中文
/// （日语的汉字大量有简体 / 繁體形）查询的变体集与耗时都与此前逐字节一致。
/// （字段名沿用历史的 simp_to_trad，语义已是双向。）
///
/// [next_char]：原文里紧跟在 [src] 后面的那个码点（扫描窗口外或串尾传 0）。[src] 以
/// 「平假名 + 片假名词」收尾、而 [next_char] 还在这个片假名词里（片假名或长音符）时，
/// [src] 的结尾落在一个片假名词的中间：只返回原文一个变体、且不许变形还原
/// （max_rewrite = 0），即只认词典里正好这么写的词条——「はテスト」不会在「はテ」
/// 处经平假名化命中「果て」（上游 hoshidicts ad0be91）。
std::vector<TextVariant> process(const std::string& src, bool chinese_simp_to_trad = false,
                                 char32_t next_char = 0);

/// 一次中文查词每个文本变体最多展开的繁體拼写数。
inline constexpr std::size_t kMaxChineseTraditionalVariants = 16;

/// 一次中文查词每个文本变体最多展开的简体拼写数。
inline constexpr std::size_t kMaxChineseSimplifiedVariants = 16;

/// 一次天城文查词最多额外展开的补 nukta（U+093C）变体数。覆盖印地语标准 7 个可带
/// nukta 的辅音（क ख ग ज ड ढ फ），使省略 nukta 的查询（जिंदगी / बाजार / रोज / फिल्म /
/// बाजारों）能双向命中规范带 nukta 的词典词头（ज़िंदगी / बाज़ार / रोज़ / फ़िल्म），同时
/// 保证长串多词扫描不变体爆炸。
inline constexpr std::size_t kMaxDevanagariNuktaVariants = 16;

/// 为天城文串里未带 nukta 的标准七辅音（क ख ग ज ड ढ फ；ड/ढ 跳过词首与 virama 后）
/// 按插入个数从小到大生成补 U+093C 变体（NFC），截断在 [max_variants] 个。
/// 返回 `{变体, 插入的 nukta 个数}`；不含原文；无候选位点时返回空、不分配。单独导出供测试断言。
std::vector<std::pair<std::u32string, int>> devanagari_nukta_insertion_variants(
    const std::u32string& text, std::size_t max_variants = kMaxDevanagariNuktaVariants);

/// 简体 → 繁體的全部拼写（逐字取 OpenCC 候选做组合，一简多繁全展开：头发 →
/// 頭發 / 頭髮；按候选序号和从小到大截到 [max_variants] 个，首选项组合排第一）。
/// 不含与 [text] 相同的那一个；不含表内字符时返回空、不分配。单独导出供测试断言。
std::vector<std::u32string> simplified_to_traditional_variants(
    const std::u32string& text, std::size_t max_variants = kMaxChineseTraditionalVariants);

/// 繁體 → 简体的全部拼写（逐字取 OpenCC TSCharacters 候选做组合：乾燥 → 干燥 / 乾燥
/// 原形除外；之間 → 之间；按候选序号和从小到大截到 [max_variants] 个，首选项组合排
/// 第一）。不含与 [text] 相同的那一个；不含表内字符时返回空、不分配。单独导出供测试。
std::vector<std::u32string> traditional_to_simplified_variants(
    const std::u32string& text, std::size_t max_variants = kMaxChineseSimplifiedVariants);

/// 谚文预合成音节 → Hangul 兼容字母序列（复合字母拆到简单字母：ㅘ → ㅗㅏ，
/// ㄺ → ㄹㄱ）。非谚文字符原样透传。ko.json 的 transform 表就写在这个字母域里，
/// 不拆字则韩语词形还原一条都匹配不上（BUG-2148）。已在 [process] 里注册为一个
/// 预处理器；单独导出是为了给 [reassemble_hangul] 做往返测试。
std::u32string disassemble_hangul(const std::u32string& text);

/// 兼容字母序列 → 预合成音节。词形还原在字母域里做完之后必须拼回音节，否则查不到
/// 词典索引（索引键是预合成的）——这就是 Yomitan `textPostprocessors` 那一段。
/// 非谚文字符与拼不成音节的散字母原样透传。
///
/// 在**完整音节**上是 [disassemble_hangul] 的逆（11172 个音节单字与混排语料实测
/// 往返无损），但不是它在任意输入上的逆：独立的复合字母没有初声打头，
/// `disassemble("ㅘ") == "ㅗㅏ"` 而 `reassemble("ㅗㅏ") == "ㅗㅏ"`（原样透传）。
/// 这不丢结果——查询链里未拆字的原形变体照样精确命中词典里的 `ㅘ` 条目。
std::u32string reassemble_hangul(const std::u32string& text);

/// UTF-8 版 [reassemble_hangul]，带字节级前置判据：串里没有兼容字母时**原样返回，
/// 一次编码转换都不做**。查询侧对每个还原形都要调它，而一次日语查词的还原形是
/// 几十上百个——无条件做 utf8↔utf32 往返是白烧 CPU（弹窗慢有前科，BUG-1868）。
std::string reassemble_hangul_utf8(const std::string& text);
}

namespace text_processor {
/// 词头表（hash/headword_index.hpp，`headwords.index`）的检索键折叠规则版本。规则一改
/// 就抬它：文件头里记着它，版本不符的索引全部当作没有、由 ensure_headword_index 重建
/// （启动期维护流程逐本补建，每本只重建一次：重建后头部就是新版本）。
///   v1：删 Unicode Z* / P*；
///   v2：再删全部 ASCII 非字母数字（[mdx_strip_removes]，含 `$+<=>^`|~` 符号与控制字符），
///       与 MDX StripKey 同一判据（BUG-6053：StripKey 词典里 `C` 与 `C++` 互相定位不到）；
///   v3：第 4 步不再无差别删全 Unicode Mn，只删拉丁/希腊/西里尔/希伯来/阿拉伯的可选变音符与
///       元音点，保留天城文等婆罗米系元音附标文字构词必需的 Mn（halant ् / 元音符 ु ू ृ े ै /
///       鼻化符 ं ँ / nukta ़）以及假名浊点 U+3099 / U+309A。
inline constexpr uint32_t kHeadwordFoldVersion = 3;

/// MDX `StripKey="Yes"` 删掉的字符：ASCII 里一切非字母数字（空白、标点、符号、控制字符）。
/// 这是唯一的判据：[mdx_key_form] 的 strip 与 [headword_fold] 第 6 步都调它，不各写一份。
/// 非 ASCII（含全角 / CJK 标点）不在内。
constexpr bool mdx_strip_removes(char32_t c) {
  return c < 0x80 && !((c >= U'0' && c <= U'9') || (c >= U'A' && c <= U'Z') || (c >= U'a' && c <= U'z'));
}

/// 词头折叠 fold v3（翻阅的前方 / 完全一致与首字分段用的检索键，也是 StripKey 查词按
/// headwords.index 定位候选的键；spec docs/specs/2026-12-10-mdx-browse-mode.md §3.2）。
/// 对任何语言的词典都是同一套规则：
///   1. 非法 UTF-8 按 U+FFFD 参与折叠；
///   2. NFKC（全半角、兼容字统一）；
///   3. Unicode 大小写折叠（utf8proc CASEFOLD）；
///   4. 去可选变音符并删 ASCII 非字母数字：NFD 后删可选变音符 / 元音点（Combining Diacritical
///      Marks、希伯来 niqqud / cantillation、阿拉伯 harakat / tashkil，保留天城文等元音附标
///      文字必需的 Mn 与假名浊点 U+3099 / U+309A）与 [mdx_strip_removes] 的字符，再 NFC。ASCII
///      非字母数字在合成与第 5 步之前删，删掉后两侧按「本来就没有它」处理（`ラ.ー` 同 `ラー`）；
///      `C++` / `C#` / `C` 同为 `c`，全角 `＋` 经 NFKC 成 `+` 后同样删；
///   5. 片假名 → 平假名（长音符折成前一假名的元音：ラーメン → らあめん）；
///   6. 删除空白与标点（Unicode Z* / P* 类，`【】・　` 等非 ASCII 的在这一步删）；
///   7. 结果为空（键里没有字母数字以外的「实字」）时退回：对 `mdx_strip_key(key, true)`
///      （删掉 ASCII 非字母数字、其余原样）做第 1–3 步；它也为空（键只由 ASCII 非字母数字
///      组成，如 `+` `...` `$`）时对整个键做第 1–3 步。两种退回都把 [fell_back] 置真。
///
/// 第 7 步的两级退回保证：两键的 `mdx_strip_key` 相等且非空 ⇒ fold 相等（`。` 与 `。!`
/// 都退回成 `。`），StripKey 查词按 fold 定位候选不漏。`mdx_strip_key` 为空的键（纯 ASCII
/// 符号）MDict 下全都「相等」，那没有区分意义：query_stripped 不对它做 StripKey 匹配，
/// 它的 fold 保留原形（`+` 与 `...` 在翻阅里各自独立、归「記号」段）。
/// 第 2–4 步一次做：NFKD + 大小写折叠 → 删 Mn → NFC（NFD(NFKC(x)) 即 NFKD(x)）。
std::string headword_fold(std::string_view key, bool* fell_back = nullptr);

/// MDX `StripKey="Yes"` 的键比较形（util/mdx_key_compare.hpp）：删掉 [mdx_strip_removes]
/// 的字符，[case_sensitive] 为假（头部 `KeyCaseSensitive="No"`）时再逐码点转小写；非 ASCII
/// 字符（含全角 / CJK 标点）原样保留。这是 MDict 的比较语义：StripKey 词典的键表正是按
/// 「此形的 UTF-8 字节序」排的（G6.EJ / G5.JE / OALD10 逆序对 0）。不做 NFKC / 去变音 /
/// 假名折叠。非法 UTF-8 按 U+FFFD。
///
/// 与 [headword_fold] 的关系：此形相等且非空 ⇒ fold 相等（fold 第 4 步删的正是此形删的
/// 字符，第 7 步退回走的就是此形）。query_stripped 先按 fold 在 headwords.index 找候选、再用此
/// 形核对；此形为空（查询词只有 ASCII 符号 / 空白）时不做 StripKey 匹配。
std::string mdx_strip_key(std::string_view key, bool case_sensitive);

/// MDX 键表的排序形：[strip] 为真同 [mdx_strip_key]，为假只按 [case_sensitive] 转小写
/// （没声明 StripKey 的词典的排序形）。ensure_mdx_key_rules 拿它比对存量词典的键序。
std::string mdx_key_form(std::string_view key, bool strip, bool case_sensitive);
}  // namespace text_processor
