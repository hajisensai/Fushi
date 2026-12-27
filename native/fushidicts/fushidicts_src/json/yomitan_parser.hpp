#pragma once
#include <cstdint>
#include <glaze/glaze.hpp>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

// JSON 字符串字段。没有转义时零拷贝指向原 JSON（绝大多数词典都是），有反斜杠时持有解码
// 后的文字。Yomitan 的字段一律用它，不用 std::string_view：glaze 读进 string_view 的是没
// 解码的 JSON 原文，`\u732b` 会原样成为词头。写出时按 JSON 规则转义。
class JsonText {
 public:
  JsonText() = default;
  JsonText(std::string_view text) : view_(text) {}

  // [raw]：引号之间的 JSON 原文，零拷贝时返回值指向它。坏转义（如落单的代理对）解不出来，
  // 保留原文，不让整个 bank 因为一项作废。
  static JsonText from_raw(std::string_view raw);

  std::string_view view() const { return view_; }
  operator std::string_view() const { return view_; }
  size_t size() const { return view_.size(); }
  bool empty() const { return view_.empty(); }
  friend bool operator==(const JsonText& a, std::string_view b) { return a.view_ == b; }

 private:
  std::string_view view_;
  // 放堆上：对象在 vector 里搬家时 view_ 仍然有效（std::string 的短串内联存储会失效）。
  std::unique_ptr<const std::string> owned_;
};

template <>
struct glz::from<glz::JSON, JsonText> {
  template <auto Opts>
  static void op(JsonText& value, is_context auto&& ctx, auto&& it, auto end) {
    std::string_view raw;
    from<JSON, std::string_view>::template op<Opts>(raw, ctx, it, end);
    value = JsonText::from_raw(raw);
  }
};

template <>
struct glz::to<glz::JSON, JsonText> {
  template <auto Opts>
  static void op(const JsonText& value, is_context auto&& ctx, auto&&... args) {
    // 控制字符也要转义，否则写出的 index.json 不是合法 JSON，Dart 侧整份读不出来。
    to<JSON, std::string_view>::template op<opt_true<Opts, escape_control_characters_opt_tag{}>>(value.view(), ctx,
                                                                                                 args...);
  }
};

struct Index {
  JsonText title;
  int format = 3;
  JsonText revision;
  // TODO-1075: 默认 false——源 index.json 缺 isUpdatable 时不留未初始化 bool（否则
  // glaze 会回写不确定值，可能误标不可更新的包为可更新）。
  bool isUpdatable = false;
  JsonText indexUrl;
  JsonText downloadUrl;
  // Fushi 本地改动（上游 Index 没有）：Yomitan index.json v3 的词头 / 释义语言。
  // 导入时原样写回输出目录的 index.json——app / fushi_server 从输出目录读来源
  // metadata（parseSourceMetadataFromIndexJson），丢了它词典就没有语言、词典管理
  // 无法按语言分组。缺字段或空串时为 nullopt，写盘省略该键（老词典输出逐字节不变）。
  std::optional<std::string> sourceLanguage;
  std::optional<std::string> targetLanguage;
};

// 词典目录 [dir] 是不是「简单词典」（MDX / StarDict / DSL 导入的）：它们没有版本号，导入端写空
// revision；Yomitan 的 index.json 必有。读不了 index.json 时 false。
bool is_simple_dict(const std::string& dir);

struct Term {
  JsonText expression;
  JsonText reading;
  std::optional<JsonText> definition_tags;
  JsonText rules;
  double score = 0;
  glz::raw_json_view glossary;
  int64_t sequence = 0;
  JsonText term_tags;
};

struct Meta {
  JsonText expression;
  JsonText mode;
  glz::raw_json_view data;
};

struct Tag {
  JsonText name;
  JsonText category;
  int order = 0;
  JsonText notes;
  int score = 0;
};

// Yomitan kanji_bank_*.json entry: a 6-tuple
//   [character, onyomi, kunyomi, tags, meanings[], stats{}]
// where onyomi/kunyomi/tags are space-separated strings, meanings is an array
// of strings, and stats is an object that (by KANJIDIC convention) may carry a
// "radical"/"rad..." key and a stroke-count field. We keep onyomi/kunyomi/tags
// as strings and capture meanings + the raw stats blob so the
// importer can pull radical/strokes out of it.
struct Kanji {
  JsonText character;
  JsonText onyomi;
  JsonText kunyomi;
  JsonText tags;
  std::vector<JsonText> meanings;
  glz::raw_json_view stats;
};

struct ParsedFrequency {
  JsonText reading;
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
  JsonText reading;
  std::vector<ParsedAccent> pitches;
  std::vector<JsonText> transcriptions;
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
