#pragma once
#include <cstdint>
#include <glaze/glaze.hpp>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

struct Index {
  std::string_view title;
  int format = 3;
  std::string_view revision;
  // TODO-1075: 默认 false——源 index.json 缺 isUpdatable 时不留未初始化 bool（否则
  // glaze 会回写不确定值，可能误标不可更新的包为可更新）。
  bool isUpdatable = false;
  std::string_view indexUrl;
  std::string_view downloadUrl;
  // Fushi 本地改动（上游 Index 没有）：Yomitan index.json v3 的词头 / 释义语言。
  // 导入时原样写回输出目录的 index.json——app / fushi_server 从输出目录读来源
  // metadata（parseSourceMetadataFromIndexJson），丢了它词典就没有语言、词典管理
  // 无法按语言分组。缺字段或空串时为 nullopt，写盘省略该键（老词典输出逐字节不变）。
  std::optional<std::string> sourceLanguage;
  std::optional<std::string> targetLanguage;
};

// index.json 里给人看的那几项。单独一个结构：[Index] 会原样写回词典目录，这些不该跟着进去。
struct IndexAbout {
  std::string description;
  std::string author;
  std::string attribution;
  std::string url;
  std::string revision;
  std::string writingMode;  // "vertical-rl"：正文按竖排排版
};

struct Term {
  std::string_view expression;
  std::string_view reading;
  std::optional<std::string_view> definition_tags;
  std::string_view rules;
  double score = 0;
  glz::raw_json_view glossary;
  int64_t sequence = 0;
  std::string_view term_tags;
};

struct Meta {
  std::string_view expression;
  std::string_view mode;
  glz::raw_json_view data;
};

struct Tag {
  std::string_view name;
  std::string_view category;
  int order = 0;
  std::string_view notes;
  int score = 0;
};

// Yomitan kanji_bank_*.json entry: a 6-tuple
//   [character, onyomi, kunyomi, tags, meanings[], stats{}]
// where onyomi/kunyomi/tags are space-separated strings, meanings is an array
// of strings, and stats is an object that (by KANJIDIC convention) may carry a
// "radical"/"rad..." key and a stroke-count field. We keep onyomi/kunyomi/tags
// as raw strings (zero-copy) and capture meanings + the raw stats blob so the
// importer can pull radical/strokes out of it.
struct Kanji {
  std::string_view character;
  std::string_view onyomi;
  std::string_view kunyomi;
  std::string_view tags;
  std::vector<std::string_view> meanings;
  glz::raw_json_view stats;
};

struct ParsedFrequency {
  std::string_view reading;
  int value;
  std::string display_value;
};

// 上游 79c55c2：pitch accent 完整规格。position 为数字时 pattern 为空；为字符串
// pattern（"heiban" 等）时 position 无意义（保持 0）。nasal/devoice 是鼻浊音/清化
// 的 mora 下标（Yomitan 规格里数字或数组，归一成数组）。
struct ParsedAccent {
  int position = 0;
  std::string pattern;
  std::vector<int> nasal;
  std::vector<int> devoice;
};

struct ParsedPitch {
  std::string_view reading;
  std::vector<ParsedAccent> pitches;
  std::vector<std::string_view> transcriptions;
};

namespace yomitan_parser {
bool parse_index(std::string_view content, Index& out);
bool parse_term_bank(std::string_view content, std::vector<Term>& out);
bool parse_meta_bank(std::string_view content, std::vector<Meta>& out);
bool parse_tag_bank(std::string_view content, std::vector<Tag>& out);
bool parse_frequency(std::string_view content, ParsedFrequency& out);
bool parse_pitch(std::string_view content, ParsedPitch& out);
bool parse_ipa(std::string_view content, ParsedPitch& out);
// Entries are parsed one by one (BUG-2952): a single malformed record -- a
// number where a string belongs, a non-array meanings list -- used to fail the
// whole bank and silently drop every other kanji in it. Malformed entries are
// skipped and counted in [skipped]; false only when the bank itself is not a
// JSON array.
bool parse_kanji_bank(std::string_view content, std::vector<Kanji>& out, size_t* skipped = nullptr);
};
