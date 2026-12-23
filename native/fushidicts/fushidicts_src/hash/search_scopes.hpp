#pragma once
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

#include "../memory/memory.hpp"

namespace hash {

// 检索分栏 search_scopes.index：词头表（headwords.index）之外的其余检索范围——慣用句、用例、漢字
// 等。每个范围是一张「检索词 → 行」的倒排表，一行指向词条里的一处（词条键 + 锚点）并带着列表里
// 显示的那句话。只有自带这类索引的词典才有这个文件；数据从哪种来源读出是适配器的事
// （importer_scopes.cpp），这里和更上层都不认识任何一家的格式。
//
// 布局（小端，偏移都相对文件头）：
//   [header 24B] magic "FUSHISCP" | u32 version | u32 fold_version | u32 scope_count | u32 0
//   [范围表]  每项 48B：u32 kind | u32 row_count | u32 key_count | u32 split
//             | u64 rows_table | u64 keys_table | u64 end
//             rows_table：u32[row_count + 1]，行数据相对表尾的偏移；行 = 4 个
//             [varint 长度][字节]：键、读音、锚点、显示文字。行号就是词典给的先后。
//             keys_table：u32[key_count + 1]，同上；键数据 = [varint 长度][fold]
//             [varint 倒排项数][varint…]，倒排项 = (行号差 << 1) | 只在完全一致时算。
//             按 fold 的 UTF-8 字节序。
//   split：检索词是整句里的词，几个词的查询取交集。
inline constexpr std::string_view kSearchScopesFile = "search_scopes.index";

// 数值进 FFI（范围掩码的位号），只增不改。0 留给见出し（headwords.index）。
enum class scope_kind : uint32_t {
  idiom = 1,
  example = 2,
  kanji = 3,
  collocation = 4,
  meaning = 5,
  category = 6,
  fulltext = 7,
  compound = 8,
};
inline constexpr uint32_t kMaxScopeKind = 8;

// 不是检索范围，借同一种表存的「词条键 → 列表里显示的词头」：有的词典给键加了区分用的编号
// （`go (22688)`、`／2／水／`），那是查词用的，不是给人看的。只存与键不同的。不进 kinds()。
// 物書堂的 MDX 总有这张表（可以是空的），据此认出它的键该去编号。
inline constexpr auto kTitleKind = static_cast<scope_kind>(32);

struct scope_source {
  struct row {
    std::string key;
    std::string reading;
    std::string anchor;
    std::string text;
  };
  struct posting {
    std::string term;  // 原样，写入时折叠
    uint32_t row = 0;
    bool exact_only = false;
  };
  scope_kind kind = scope_kind::idiom;
  bool split = true;
  std::vector<row> rows;  // 词典给的先后
  std::vector<posting> postings;
};

class search_scopes {
 public:
  static constexpr uint32_t kFormatVersion = 2;

  // 同目录临时文件写完再改名。没有任何行的范围不写；一个都不剩时不建文件、返回 true。
  static bool build(std::vector<scope_source> sources, const std::string& path);

  // [dir] 里有合法的文件则映射进来。
  static bool open(const std::string& dir, search_scopes& out);

  // 第 kind 位 = 有这个范围。
  uint32_t kinds() const { return kinds_; }

  enum class match { prefix, exact, suffix, contains };
  // 命中的行号：先是有检索词与 [query] 完全一致的，再是其余，各按行号升序。
  std::vector<uint32_t> search(scope_kind kind, std::string_view query, match how) const;
  bool read(scope_kind kind, uint32_t row, scope_source::row& out) const;
  // 键的显示词头（见 kTitleKind）；与键相同时是空串。
  std::string title_of(std::string_view key) const;

 private:
  struct table {
    uint32_t kind = 0;
    uint32_t row_count = 0;
    uint32_t key_count = 0;
    bool split = false;
    const uint8_t* rows = nullptr;
    const uint8_t* keys = nullptr;
    const uint8_t* end = nullptr;
  };
  struct hits;
  const table* find(scope_kind kind) const;
  bool key_at(const table& t, uint32_t i, std::string_view& fold, const uint8_t*& postings, const uint8_t*& end) const;
  hits match_term(const table& t, std::string_view fold, match how) const;

  memory::shared_mapping mapping_;
  std::vector<table> tables_;
  uint32_t kinds_ = 0;
  bool native_ = false;  // 有 kTitleKind 表
};

// headwords.index 里一个键的折叠形（排序、分组、按键定位都用它）。物書堂转换的 MDX 有的键带编号
// （`／2／水／`、`<H>abandon</H> (1103)`），按去掉编号后的词头折叠，不然整本都挤在「0-9」或「H」
// 一组里；其余的键就是 text_processor::headword_fold。
std::string index_fold(std::string_view key, bool* fell_back = nullptr);
// 以 [key] 开头的原始键，其 index_fold 不一定以 [key] 的折叠形开头。
bool index_fold_drops_prefix(std::string_view key);

}  // namespace hash
