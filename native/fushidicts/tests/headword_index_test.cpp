// headwords.index（hash/headword_index.hpp）+ HeadwordBrowser（fushidicts/headword_browser.hpp）
// 的端到端守卫，spec docs/specs/2026-12-10-mdx-browse-mode.md §9 第 1 批验收 ②–⑤：
//
//   ② 造一本真 MDX（同名多记录、@@@LINK= 别名、`:` 特殊键、同 fold 不同原始键、纯标点键）
//      导入后，前方 / 完全一致的结果与顺序、多词典分组与 1000 封顶计数、相邻窗口、定位、
//      首字分段、按键取全部记录；
//   ③ 别名合并：别名标志与 canonical_rank 指向的规范行、检索结果换成规范行并带来源键；
//   ④ 补建（ensure_headword_index）产物与导入产物逐字节相同；同一份 MDX 导入两次逐字节相同；
//   ⑤ header 失效（format / fold 版本、blobs.bin 大小）后 ensure 重建，之后再调是 0；
//      没有 term 记录的（频率词典）ensure 返回 2、不写文件。
// 附录按通用写法识别并合并别名键；后方 / 部分一致与通配；带读音的词典（Yomitan）按读音成行、
// 用表记也检索得到、纯跳转条目并到目标。
// 第 2 批：付録（特殊键分组）、隐藏前缀（检索 / 窗口 / 分段 / 付録排除，精确查找不受影响，
// 规范行被隐藏时由代表别名顶替）、取消票据、MDX Description → description.html。
// BUG-6053（fold v2）：StripKey MDX 里 C / C++ / C# 经 query_stripped 互查、翻阅完全一致同组，
// 纯 ASCII 符号键（`+` `...`）各自独立；fold v1 时代的存量索引经 ensure 只重建一次。
// 另经真实导出符号（本测试把 fushidicts_ffi.cpp 编进来）走一遍 C ABI。
//
// Usage: headword_index_test  (no args) -> exit 0 PASS.
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "fushidicts/headword_browser.hpp"
#include "fushidicts/importer.hpp"
#include "fushidicts/lookup.hpp"
#include "fushidicts/deinflector.hpp"
#include "fushidicts/query.hpp"
#include "hash/dict_index.hpp"
#include "hash/headword_index.hpp"
#include "mdx_fixture.hpp"
#include "zip_fixture.hpp"

extern "C" {
struct FfiHeadwordRow {
  char* key;
  char* via_alias;
  uint32_t rank;
  uint32_t canonical_rank;
  int32_t record_count;
  int32_t flags;
  char* text;
  char* anchor;
  char* title;
};
struct FfiHeadwordRows {
  FfiHeadwordRow* rows;
  int32_t count;
};
struct FfiHeadwordGroup {
  char* dict_name;
  int32_t total;
  int32_t total_capped;
  FfiHeadwordRow* rows;
  int32_t count;
};
struct FfiHeadwordGroups {
  FfiHeadwordGroup* groups;
  int32_t count;
  int32_t cancelled;
};
struct FfiHeadwordSection {
  char* bucket;
  uint32_t start_rank;
  uint32_t count;
};
struct FfiHeadwordSections {
  FfiHeadwordSection* items;
  int32_t count;
};
struct FfiHeadwordRecords {
  char** glossaries;
  int32_t count;
};
struct FfiSpecialKeyPage {
  char* key;
  uint32_t page;
  uint32_t page_count;
  int32_t record_count;
};
struct FfiSpecialKeyGroup {
  char* name;
  FfiSpecialKeyPage* pages;
  int32_t count;
  int32_t contents;
};
struct FfiSpecialKeyGroups {
  FfiSpecialKeyGroup* groups;
  int32_t count;
};
void* fushidicts_create();
void fushidicts_destroy(void* handle);
void fushidicts_add_term_dict(void* handle, const char* path);
int32_t fushidicts_ensure_headword_index(const char* dir);
int64_t fushidicts_headword_cancel(int32_t channel);
FfiHeadwordGroups fushidicts_headword_search(void* handle, const char* query, int32_t scope, int32_t match, const char** dicts,
                                             int32_t dict_count, const char** hidden_prefixes,
                                             const int32_t* hidden_counts, int32_t rows_per_dict, int32_t channel,
                                             int64_t ticket);
void fushidicts_free_headword_groups(FfiHeadwordGroups* r);
FfiHeadwordRows fushidicts_headword_window(void* handle, const char* dict, uint32_t rank, uint32_t before,
                                           uint32_t after, const char** hidden_prefixes, int32_t hidden_count);
void fushidicts_free_headword_rows(FfiHeadwordRows* r);
int64_t fushidicts_headword_locate(void* handle, const char* dict, const char* key,
                                   const char** hidden_prefixes, int32_t hidden_count);
FfiHeadwordSections fushidicts_headword_sections(void* handle, const char* dict, const char** hidden_prefixes,
                                                 int32_t hidden_count);
FfiSpecialKeyGroups fushidicts_headword_special_keys(void* handle, const char* dict, const char** hidden_prefixes,
                                                     int32_t hidden_count);
void fushidicts_free_special_key_groups(FfiSpecialKeyGroups* r);
char* fushidicts_headword_description(void* handle, const char* dict);
void fushidicts_free_string(char* s);
void fushidicts_free_headword_sections(FfiHeadwordSections* r);
FfiHeadwordRecords fushidicts_headword_records(void* handle, const char* dict, const char* key);
void fushidicts_free_headword_records(FfiHeadwordRecords* r);
int32_t fushidicts_headword_state(void* handle, const char* dict);
uint32_t fushidicts_headword_traits(void* handle, const char* dict);
}

namespace {

namespace fs = std::filesystem;

int g_fail = 0;

void fail(const std::string& msg) {
  std::fprintf(stderr, "FAIL: %s\n", msg.c_str());
  ++g_fail;
}

void expect(bool ok, const std::string& what) {
  if (!ok) fail(what);
}

std::string read_all(const std::string& path) {
  std::ifstream in(fs::u8path(path), std::ios::binary);
  return {std::istreambuf_iterator<char>(in), {}};
}

void write_all(const std::string& path, const std::string& bytes) {
  std::ofstream out(fs::u8path(path), std::ios::binary | std::ios::trunc);
  out.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
}

std::string fresh_dir(const std::string& name) {
  const std::string dir = fushi_test::temp_dir() + "/fushi_headword_" + name;
  std::error_code ec;
  fs::remove_all(fs::u8path(dir), ec);
  fs::create_directories(fs::u8path(dir), ec);
  return dir;
}

// MDX 键表顺序：普通条目按此顺序到达，@@@LINK= 别名在之后统一到达（mdx_reader）。
const std::vector<std::pair<std::string, std::string>> kBrowseEntries = {
    {"きく【聞く・聴く】", "<b>kiku</b> listen"},
    {"きく【菊】", "<b>kiku</b> chrysanthemum"},
    {"キク", "@@@LINK=きく【菊】"},
    {"聞く", "@@@LINK=きく【聞く・聴く】"},
    {"聴く", "@@@LINK=きく【聞く・聴く】"},
    {"かき【柿】", "persimmon"},
    {"かき【牡蠣】", "oyster"},
    {"がか【画家】", "painter"},
    {"ラーメン", "noodle soup"},
    {"らあめん", "noodle soup (hiragana entry)"},
    {"Apple", "fruit, capitalised entry"},
    {"apple", "fruit, lowercase entry"},
    {"dup", "first record of dup"},
    {"dup", "second record of dup"},
    {"-", "hyphen entry"},
    {"same1", "identical body"},
    {"same2", "identical body"},
    {":about", "about this dictionary"},
    {":appendix-1", "@@@LINK=Apple"},
};

// 写出 MDX 并导入，返回词典目录（"" = 失败）。[header_attrs]：头部额外属性原文。
std::string import_mdx(const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries,
                       const std::string& out_dir, const std::string& header_attrs = "") {
  const std::vector<uint8_t> mdx = mdx_fixture::build_mdx_with_header(title, entries, header_attrs);
  const std::string src_dir = fresh_dir(title + "_src");
  const std::string mdx_path = src_dir + "/" + title + ".mdx";
  write_all(mdx_path, std::string(mdx.begin(), mdx.end()));
  const ImportResult r = dictionary_importer::import(mdx_path, out_dir);
  if (!r.success) {
    fail("import " + title + ": " + (r.errors.empty() ? std::string("?") : r.errors.front()));
    return {};
  }
  return out_dir + "/" + r.title;
}

std::string index_path(const std::string& dict_dir) { return dict_dir + "/headwords.index"; }

// 直接读索引：rank → (原始键, 行)。
struct dumped {
  std::vector<std::string> keys;
  std::vector<hash::headword_index::row> rows;
  uint32_t special_count = 0;
};
dumped dump(const std::string& dir) {
  dumped out;
  hash::dict_index index;
  if (!index.open(dir)) {
    fail("dump: cannot open dict_index");
    return out;
  }
  memory::shared_mapping mapping;
  hash::headword_index t;
  if (!hash::headword_index::open(dir, index, mapping, t)) {
    fail("dump: headwords.index not valid");
    return out;
  }
  hash::headword_index::cursor c = t.seek(0);
  hash::headword_index::row r;
  while (c.next(r)) {
    hash::term_head head;
    hash::read_term_head(index.blobs(), r.first_record, head);
    out.keys.emplace_back(head.key);
    out.rows.push_back(r);
  }
  expect(out.rows.size() == t.main_count(), "dump: decoded every main row");
  out.special_count = t.special_count();
  return out;
}

uint32_t rank_of(const dumped& d, const std::string& key) {
  for (size_t i = 0; i < d.keys.size(); i++) {
    if (d.keys[i] == key) return static_cast<uint32_t>(i);
  }
  fail("rank_of: no row for " + key);
  return 0xFFFFFFFFu;
}

std::string keys_of(const std::vector<HeadwordRow>& rows) {
  std::string s;
  for (const HeadwordRow& r : rows) {
    if (!s.empty()) s += " | ";
    s += r.key;
    if (!r.via_alias.empty()) s += " <- " + r.via_alias;
  }
  return s;
}

void expect_keys(const std::vector<HeadwordRow>& rows, const std::string& want, const std::string& what) {
  const std::string got = keys_of(rows);
  if (got != want) fail(what + ": got [" + got + "], want [" + want + "]");
}

// ── ② ③ 内容 ─────────────────────────────────────────────────────────

void test_table_and_aliases(const std::string& dir) {
  const dumped d = dump(dir);
  // 主表：不同的非 `:` 键各一行（dup 合成一行），按 (fold, 首条记录偏移) 排序。
  const std::vector<std::string> want_order = {
      "-",          "Apple",       "apple",      "dup",      "same1",     "same2",   "かき【柿】",
      "かき【牡蠣】", "がか【画家】", "キク",        "きく【聞く・聴く】", "きく【菊】", "ラーメン", "らあめん",
      "聞く",        "聴く",
  };
  std::string got;
  for (const std::string& k : d.keys) got += k + " ";
  std::string want;
  for (const std::string& k : want_order) want += k + " ";
  expect(got == want, "main table order: got [" + got + "], want [" + want + "]");
  expect(d.special_count == 2, "two special keys (:about, :appendix-1)");

  const std::map<std::string, std::string> aliases = {
      {"キク", "きく【菊】"}, {"聞く", "きく【聞く・聴く】"}, {"聴く", "きく【聞く・聴く】"}, {"same2", "same1"}};
  for (size_t i = 0; i < d.keys.size(); i++) {
    const auto it = aliases.find(d.keys[i]);
    const auto& r = d.rows[i];
    if (it == aliases.end()) {
      expect(!r.alias(), "not an alias: " + d.keys[i]);
      continue;
    }
    expect(r.alias(), "alias flag: " + d.keys[i]);
    expect(r.canonical_rank == rank_of(d, it->second), "canonical_rank of " + d.keys[i] + " -> " + it->second);
  }
  expect(d.rows[rank_of(d, "dup")].record_count == 2, "dup has two records");
  expect((d.rows[rank_of(d, "-")].flags & hash::headword_index::kFlagFoldFallback) != 0, "'-' fold fell back");
}

void test_browser(const std::string& dir) {
  DictionaryQuery q;
  q.add_term_dict(dir);
  HeadwordBrowser b(q);
  const std::vector<std::string> one = {"Browse"};
  expect(b.state("Browse") == HeadwordIndexState::Ready, "state Ready");
  expect(b.state("NoSuchDict") == HeadwordIndexState::Unsupported, "state Unsupported for an unknown dict");

  auto search = [&](const std::string& query, HeadwordMatch m, uint32_t rows = 50) {
    const auto groups = b.search(query, m, one, rows);
    if (groups.size() != 1) {
      fail("search \"" + query + "\": expected one group, got " + std::to_string(groups.size()));
      return HeadwordGroup{};
    }
    return groups.front();
  };

  // 前方一致：キク 是 きく【菊】 的别名，而规范行本身也在区间里——不重复、不带来源提示。
  HeadwordGroup g = search("きく", HeadwordMatch::Prefix);
  expect_keys(g.rows, "きく【聞く・聴く】 | きく【菊】", "prefix きく");
  expect(g.total == 2 && !g.total_capped, "prefix きく total 2");
  // 片假名查询同样折叠。
  expect_keys(search("キク", HeadwordMatch::Prefix).rows, "きく【聞く・聴く】 | きく【菊】", "prefix キク");
  // 只经别名命中：换成规范行并带来源键。
  expect_keys(search("聞", HeadwordMatch::Prefix).rows, "きく【聞く・聴く】 <- 聞く", "prefix 聞");
  expect_keys(search("聴く", HeadwordMatch::Prefix).rows, "きく【聞く・聴く】 <- 聴く", "prefix 聴く");
  // 清浊是一级差（码点序）：か 的前方一致不含 が。
  expect_keys(search("か", HeadwordMatch::Prefix).rows, "かき【柿】 | かき【牡蠣】", "prefix か");
  expect_keys(search("same", HeadwordMatch::Prefix).rows, "same1", "prefix same (same2 merged into same1)");
  // 完全一致：fold 相等的全部，原始键与查询词逐字节相等的排前。
  expect_keys(search("ラーメン", HeadwordMatch::Exact).rows, "ラーメン | らあめん", "exact ラーメン");
  expect_keys(search("らあめん", HeadwordMatch::Exact).rows, "らあめん | ラーメン", "exact らあめん");
  expect_keys(search("apple", HeadwordMatch::Exact).rows, "apple | Apple", "exact apple");
  expect_keys(search("APPLE", HeadwordMatch::Exact).rows, "Apple | apple", "exact APPLE");
  expect_keys(search("きく", HeadwordMatch::Exact).rows, "きく【菊】 <- キク", "exact きく");
  g = search("dup", HeadwordMatch::Exact);
  expect(g.rows.size() == 1 && g.rows[0].record_count == 2, "exact dup: one row with two records");
  expect(b.search("nothing-here", HeadwordMatch::Prefix, one, 10).empty(), "no hit -> no group");

  // 定位：别名给规范行；特殊键不在主表。
  const dumped d = dump(dir);
  expect(b.locate("Browse", "聞く") == rank_of(d, "きく【聞く・聴く】"), "locate 聞く -> canonical");
  expect(b.locate("Browse", "キク") == rank_of(d, "きく【菊】"), "locate キク -> canonical");
  expect(b.locate("Browse", "がか【画家】") == rank_of(d, "がか【画家】"), "locate がか【画家】");
  expect(!b.locate("Browse", "がか").has_value(), "locate needs the exact raw key");
  expect(!b.locate("Browse", ":about").has_value(), "special keys are not in the main table");

  // 窗口：跳过别名行（キク 不出现）。
  expect_keys(b.window("Browse", rank_of(d, "がか【画家】"), 1, 1), "かき【牡蠣】 | がか【画家】 | きく【聞く・聴く】",
              "window around がか");
  expect_keys(b.window("Browse", rank_of(d, "キク"), 0, 0), "きく【聞く・聴く】", "window centre on an alias row");
  expect_keys(b.window("Browse", 0, 5, 1), "- | Apple", "window at the start");
  expect_keys(b.window("Browse", rank_of(d, "らあめん"), 1, 5), "ラーメン | らあめん", "window at the end");

  // 首字分段：非空桶，计数不含别名。
  std::string sec;
  for (const HeadwordSection& s : b.sections("Browse")) {
    sec += s.bucket + ":" + std::to_string(s.count) + "@" + d.keys[s.start_rank] + " ";
  }
  const std::string want_sec = "symbol:1@- a:2@Apple d:1@dup s:1@same1 か:5@かき【柿】 ら:2@ラーメン ";
  expect(sec == want_sec, "sections: got [" + sec + "], want [" + want_sec + "]");

  // 全部记录：按记录偏移序；别名键给目标内容。
  const auto dup = b.records("Browse", "dup");
  expect(dup.size() == 2 && dup[0] == "first record of dup" && dup[1] == "second record of dup", "records dup");
  const auto kiku = b.records("Browse", "聞く");
  expect(kiku.size() == 1 && kiku[0] == "<b>kiku</b> listen", "records of an alias are the target's");
  const auto about = b.records("Browse", ":about");
  expect(about.size() == 1 && about[0] == "about this dictionary", "records of a special key");
  expect(b.records("Browse", "nope").empty(), "records of a missing key");
}

// 多词典分组 + 1000 封顶计数。
void test_groups_and_cap(const std::string& browse_dir, const std::string& out_dir) {
  std::vector<SimpleEntry> many;
  for (int i = 0; i < 1205; i++) {
    char key[16];
    std::snprintf(key, sizeof(key), "d%04d", i);
    many.push_back({key, std::string("body ") + key});
  }
  const ImportResult r = dictionary_importer::write_simple_dict("Many", many, out_dir);
  if (!r.success) return fail("write_simple_dict Many");
  const std::string many_dir = out_dir + "/" + r.title;

  DictionaryQuery q;
  q.add_term_dict(browse_dir);
  q.add_term_dict(many_dir);
  HeadwordBrowser b(q);
  const std::vector<std::string> dicts = {"Many", "NoSuchDict", "Browse"};
  const auto groups = b.search("d", HeadwordMatch::Prefix, dicts, 3);
  if (groups.size() != 2) return fail("groups: expected Many + Browse, got " + std::to_string(groups.size()));
  expect(groups[0].dict_name == "Many" && groups[1].dict_name == "Browse", "groups follow the caller's order");
  expect(groups[0].total == 1000 && groups[0].total_capped, "Many: counted up to 1000, capped");
  expect_keys(groups[0].rows, "d0000 | d0001 | d0002", "Many: first rows");
  expect(groups[1].total == 1 && !groups[1].total_capped, "Browse: one hit");
  const auto d1 = b.search("d1", HeadwordMatch::Prefix, dicts, 3);
  expect(!d1.empty() && d1[0].total == 205 && !d1[0].total_capped, "Many d1*: 205 uncapped");
}

// ── ④ ⑤ 补建与失效 ───────────────────────────────────────────────────

void test_rebuild_identical(const std::string& dir) {
  const std::string imported = read_all(index_path(dir));
  expect(!imported.empty(), "import wrote headwords.index");
  expect(ensure_headword_index(dir) == 0, "ensure on a fresh import: already up to date");
  std::error_code ec;
  fs::remove(fs::u8path(index_path(dir)), ec);
  expect(ensure_headword_index(dir) == 1, "ensure after delete: built");
  expect(read_all(index_path(dir)) == imported, "rebuilt headwords.index is byte-identical to the imported one");
  expect(ensure_headword_index(dir) == 0, "ensure again: up to date");
}

void test_header_invalidation(const std::string& dir) {
  const std::string original = read_all(index_path(dir));
  if (original.size() < 64) return fail("invalidation: no index to patch");
  for (const size_t field : {size_t{8}, size_t{12}}) {  // format_version, fold_version
    std::string patched = original;
    patched[field] = static_cast<char>(patched[field] + 1);
    write_all(index_path(dir), patched);
    expect(ensure_headword_index(dir) == 1, "ensure rebuilds after a version bump at " + std::to_string(field));
    expect(read_all(index_path(dir)) == original, "rebuild after a version bump restores the same bytes");
  }
  {
    std::string magic = original;
    magic[0] = 'X';
    write_all(index_path(dir), magic);
    expect(ensure_headword_index(dir) == 1, "ensure rebuilds a bad magic");
    std::string truncated = original.substr(0, original.size() / 2);
    write_all(index_path(dir), truncated);
    expect(ensure_headword_index(dir) == 1, "ensure rebuilds a truncated file");
    expect(read_all(index_path(dir)) == original, "rebuild after truncation restores the same bytes");
  }
  // 记录文件变了（大小不符）：旧索引不采信。
  {
    std::ofstream blobs(fs::u8path(dir + "/blobs.bin"), std::ios::binary | std::ios::app);
    blobs.put('\0');
  }
  const uint64_t new_size = fs::file_size(fs::u8path(dir + "/blobs.bin"));
  {
    DictionaryQuery q;
    q.add_term_dict(dir);
    HeadwordBrowser b(q);
    expect(b.state("Browse") == HeadwordIndexState::Missing, "stale index (blobs size) -> Missing");
  }
  expect(ensure_headword_index(dir) == 1, "ensure rebuilds after blobs.bin changed size");
  const std::string rebuilt = read_all(index_path(dir));
  uint64_t recorded = 0;
  if (rebuilt.size() >= 24) std::memcpy(&recorded, rebuilt.data() + 16, sizeof(recorded));
  expect(recorded == new_size, "rebuilt header records the new blobs.bin size");
  expect(rebuilt.size() == original.size() && rebuilt.substr(24) == original.substr(24) &&
             rebuilt.substr(0, 16) == original.substr(0, 16),
         "only the blobs_size field differs");
  expect(ensure_headword_index(dir) == 0, "ensure after the rebuild: up to date");
  {
    DictionaryQuery q;
    q.add_term_dict(dir);
    HeadwordBrowser b(q);
    expect(b.state("Browse") == HeadwordIndexState::Ready, "rebuilt index -> Ready");
  }
}

void test_missing_then_ensure(const std::string& dir) {
  std::error_code ec;
  fs::remove(fs::u8path(index_path(dir)), ec);
  DictionaryQuery q;
  q.add_term_dict(dir);
  HeadwordBrowser b(q);
  expect(b.state("Browse") == HeadwordIndexState::Missing, "no index -> Missing");
  expect(b.search("きく", HeadwordMatch::Prefix, std::vector<std::string>{"Browse"}, 5).empty(),
         "Missing dict yields no group");
  expect(ensure_headword_index(dir) == 1, "ensure while an engine holds the dictionary");
  expect(b.state("Browse") == HeadwordIndexState::Ready, "same browser sees the index after ensure");
}

std::string import_yomitan(const std::string& name, const std::vector<fushi_test::ZipFile>& files,
                           const std::string& out_dir) {
  const ImportResult r = dictionary_importer::import(fushi_test::write_zip(name.c_str(), files), out_dir);
  if (!r.success) {
    fail("import " + name);
    return {};
  }
  return out_dir + "/" + r.title;
}

void test_unsupported(const std::string& out_dir) {
  const std::string dir = import_yomitan(
      "headword_freq",
      {{"index.json", R"({"title":"Freq","format":3,"revision":"1"})"},
       {"term_meta_bank_1.json", R"([["猫","freq",12],["犬","freq",15]])"}},
      out_dir);
  if (dir.empty()) return;
  expect(!fs::exists(fs::u8path(index_path(dir))), "a frequency dict gets no headwords.index");
  expect(ensure_headword_index(dir) == 2, "ensure on a frequency dict: not applicable");
  expect(!fs::exists(fs::u8path(index_path(dir))), "ensure wrote nothing for it");
  expect(ensure_headword_index(out_dir + "/does-not-exist") == -1, "ensure on a missing dir: -1");
}

void test_yomitan(const std::string& out_dir) {
  const std::string dir = import_yomitan(
      "headword_yomi",
      {{"index.json", R"({"title":"Yomi","format":3,"revision":"1","author":"A & B","description":"one\ntwo <x>"})"},
       {"term_bank_1.json", R"J([
         ["生","なま","","",0,["raw"],1,""],
         ["生","き","","",0,["pure"],2,""],
         ["食べる","たべる","","v1",0,["to eat"],3,""],
         ["食べる","たべる","","v1",0,["to live on"],4,""],
         ["食べた","たべた","","",0,[["食べる",["past"]]],5,""],
         ["迷子","まいご","","",0,[["無い語",["gone"]]],6,""],
         ["ねこ","","","",0,["cat"],7,""],
         [":3","","","",0,["a cat face"],7,""],
         ["付録（目次）","","","",-100,["list"],8,""],
         ["凡例（付録）","","","",-100,["how to read"],9,""],
         ["活用表（付録） (2/2)","","","",-100,["verbs two"],10,""],
         ["活用表（付録） (1/2)","","","",-100,["verbs one"],11,""],
         ["凡例","はんれい","","",0,["explanatory notes, a word"],12,""]
       ])J"}},
      out_dir);
  if (dir.empty()) return;
  // Yomitan 词典不进翻阅：导入不建索引、补建不适用、状态是「不能翻阅」，检索也不出组。
  expect(!fs::exists(fs::u8path(index_path(dir))), "a yomitan dict gets no headwords.index");
  expect(ensure_headword_index(dir) == 2, "ensure on a yomitan dict: not applicable");
  expect(!fs::exists(fs::u8path(index_path(dir))), "ensure wrote nothing for it");
  // 没有读音的（英文词典）也一样。
  const std::string english = import_yomitan("headword_yomi_en",
                                             {{"index.json", R"({"title":"YomiEn","format":3,"revision":"1"})"},
                                              {"term_bank_1.json", R"J([["take","","","v",0,["to get"],1,""]])J"}},
                                             out_dir);
  if (english.empty()) return;
  expect(ensure_headword_index(english) == 2, "ensure on a yomitan dict without readings: not applicable");
  DictionaryQuery q;
  q.add_term_dict(dir);
  q.add_term_dict(english);
  const HeadwordBrowser b(q);
  for (const char* name : {"Yomi", "YomiEn"}) {
    expect(b.state(name) == HeadwordIndexState::Unsupported, std::string(name) + ": not browsable");
  }
  expect(b.search("take", HeadwordMatch::Prefix, std::vector<std::string>{"Yomi", "YomiEn"}, 50).empty(),
         "yomitan dictionaries give no groups");
}

// 附录的识别（hash/appendix_keys.hpp）与检索方式：MDX。
void test_appendix_and_match_modes(const std::string& out_dir) {
  std::string page;  // 一整页文字（不可压缩，压缩后也比词条长得多）
  uint32_t x = 12345;
  for (int i = 0; i < 3000; i++) {
    x = x * 1103515245u + 12345u;
    page += static_cast<char>('a' + (x >> 16) % 26);
  }
  const std::string dir = import_mdx("Apx",
                                     {
                                         {"ねこ【猫】", "cat"},
                                         {"猫", "@@@LINK=ねこ【猫】"},
                                         {"やまねこ【山猫】", "wildcat"},
                                         {"ねこじた【猫舌】", "cat tongue"},
                                         {"こねこ", "kitten"},
                                         {"color", "US"},
                                         {"colour", "GB"},
                                         {"cooler", "device"},
                                         {"索引", "a short word entry"},
                                         {"はんれい【凡例】", "the word"},
                                         {"目次", "@@@LINK=はんれい【凡例】"},
                                         {"凡例", "front matter " + page},
                                         {"付録（目次）", "list of pages"},
                                         {"常用漢字表（付録）", "table"},
                                         {"PAGE/あとがき.html", "afterword"},
                                         {":appendix-あとがき", "@@@LINK=PAGE/あとがき.html"},
                                         {":appendix-アトガキ", "@@@LINK=PAGE/あとがき.html"},
                                         {"PAGE/9.html", "how conjugation works"},
                                         {":appendix-活用ノ見方ト表", "@@@LINK=PAGE/9.html"},
                                         {":appendix-活用の見方と表", "@@@LINK=PAGE/9.html"},
                                         {":appendix-活用の見方とテーブル", "@@@LINK=PAGE/9.html"},
                                     },
                                     out_dir);
  if (dir.empty()) return;
  DictionaryQuery q;
  q.add_term_dict(dir);
  HeadwordBrowser b(q);
  std::string groups;
  for (const SpecialKeyGroup& g : b.special_keys("Apx")) groups += g.name + (g.contents ? "*" : "") + " ";
  expect(groups == "付録（目次）* 凡例 常用漢字表（付録） appendix-あとがき appendix-活用の見方とテーブル ",
         "appendix pages: got " + groups);
  expect(!b.locate("Apx", "常用漢字表（付録）").has_value(), "a marked page is not a headword");
  expect(b.locate("Apx", "凡例").has_value(), "a page with a bare name stays in the headword list");

  const std::vector<std::string> one = {"Apx"};
  auto find = [&](const std::string& query, HeadwordMatch match) {
    const auto g = b.search(query, match, one, 50);
    return g.empty() ? std::string() : keys_of(g.front().rows);
  };
  auto want = [&](const std::string& query, HeadwordMatch match, const std::string& rows) {
    const std::string got = find(query, match);
    expect(got == rows, "search '" + query + "': got [" + got + "], want [" + rows + "]");
  };
  want("ねこ", HeadwordMatch::Suffix, "こねこ | ねこ【猫】 | やまねこ【山猫】");
  want("猫", HeadwordMatch::Suffix, "ねこ【猫】 | やまねこ【山猫】");
  want("ねこ", HeadwordMatch::Contains, "こねこ | ねこじた【猫舌】 | ねこ【猫】 | やまねこ【山猫】");
  want("ネコ", HeadwordMatch::Contains, "こねこ | ねこじた【猫舌】 | ねこ【猫】 | やまねこ【山猫】");
  want("col*r", HeadwordMatch::Pattern, "color | colour");
  want("co??er", HeadwordMatch::Pattern, "cooler");
  want("c*r", HeadwordMatch::Prefix, "color | colour | cooler");  // 带通配符时任何方式都按通配走
  want("？？ねこ", HeadwordMatch::Pattern, "やまねこ【山猫】");
  want("ねこ＊", HeadwordMatch::Pattern, "ねこじた【猫舌】 | ねこ【猫】");
  want("color", HeadwordMatch::Pattern, "color");
  want("color?", HeadwordMatch::Prefix, "color");  // `?` 只在通配方式里算
  want("*", HeadwordMatch::Pattern, "");
  want("*zz*", HeadwordMatch::Pattern, "");
  const uint64_t ticket = headword_cancel(77);
  headword_cancel(77);
  const HeadwordCancelToken stale{77, ticket};
  bool cancelled = false;
  expect(b.search("ねこ", HeadwordMatch::Contains, one, 50, {}, &stale, &cancelled).empty() && cancelled,
         "a table scan stops when its ticket is cancelled");
}

// 整本拿编号当正文键的词典：编号不露面，由词头代表；偶尔有个数字词头的普通词典不受影响。
void test_serial_keys(const std::string& out_dir) {
  const std::string dir = import_mdx("Codes",
                                     {
                                         {"AB0180030", "suru"},
                                         {"する", "@@@LINK=AB0180030"},
                                         {"刷", "@@@LINK=AB0180030"},
                                         {"さつ", "@@@LINK=AB0180030"},
                                         {"AB0180030-0010", "renewal"},
                                         {"さっしん", "@@@LINK=AB0180030-0010"},
                                         {"刷新", "@@@LINK=AB0180030-0010"},
                                         {"435", "no way"},
                                         {"すべがない", "@@@LINK=435"},
                                         {"436", "nobody links here"},
                                     },
                                     out_dir);
  const std::string plain = import_mdx("Plain", {{"10", "ten"}, {"ten", "@@@LINK=10"}, {"cat", "c"}, {"dog", "d"}},
                                       out_dir);
  if (dir.empty() || plain.empty()) return;
  DictionaryQuery q;
  q.add_term_dict(dir);
  q.add_term_dict(plain);
  HeadwordBrowser b(q);
  const auto find = [&](const std::string& dict, const std::string& query) {
    const std::vector<std::string> one = {dict};
    const auto g = b.search(query, HeadwordMatch::Prefix, one, 50);
    return g.empty() ? std::string() : keys_of(g.front().rows);
  };
  const auto want = [&](const std::string& dict, const std::string& query, const std::string& rows) {
    const std::string got = find(dict, query);
    expect(got == rows, dict + " '" + query + "': got [" + got + "], want [" + rows + "]");
  };
  want("Codes", "する", "刷 <- する");
  want("Codes", "さつ", "刷 <- さつ");
  want("Codes", "さっしん", "刷新 <- さっしん");
  want("Codes", "すべ", "すべがない");
  want("Codes", "AB", "");
  want("Codes", "43", "436");
  expect(b.records("Codes", "刷") == std::vector<std::string>{"suru"}, "the stand-in opens the numbered entry");
  expect(b.records("Codes", "AB0180030") == std::vector<std::string>{"suru"}, "links to a number still open");
  want("Plain", "ten", "10 <- ten");
}

// ── C ABI ─────────────────────────────────────────────────────────────

void test_ffi(const std::string& dir) {
  expect(fushidicts_ensure_headword_index(dir.c_str()) == 0, "ffi ensure");
  expect(fushidicts_ensure_headword_index(nullptr) == -1, "ffi ensure(null)");
  void* h = fushidicts_create();
  fushidicts_add_term_dict(h, dir.c_str());
  expect(fushidicts_headword_state(h, "Browse") == 0, "ffi state Ready");
  expect(fushidicts_headword_state(h, "Nope") == 2, "ffi state Unsupported");

  const char* dicts[] = {"Browse"};
  FfiHeadwordGroups g = fushidicts_headword_search(h, "聞", 0, 0, dicts, 1, nullptr, nullptr, 10, -1, 0);
  expect(g.count == 1 && g.groups[0].count == 1 && std::string(g.groups[0].rows[0].key) == "きく【聞く・聴く】" &&
             std::string(g.groups[0].rows[0].via_alias) == "聞く" && g.groups[0].total == 1,
         "ffi search 聞");
  fushidicts_free_headword_groups(&g);
  FfiHeadwordGroups none = fushidicts_headword_search(h, "x", 0, 7, dicts, 1, nullptr, nullptr, 10, -1, 0);
  expect(none.count == 0, "ffi search with a bad match mode");
  fushidicts_free_headword_groups(&none);

  const int64_t rank = fushidicts_headword_locate(h, "Browse", "がか【画家】", nullptr, 0);
  expect(rank >= 0, "ffi locate");
  expect(fushidicts_headword_locate(h, "Browse", "nope", nullptr, 0) == -1, "ffi locate miss");
  FfiHeadwordRows w = fushidicts_headword_window(h, "Browse", static_cast<uint32_t>(rank), 1, 1, nullptr, 0);
  expect(w.count == 3 && std::string(w.rows[1].key) == "がか【画家】", "ffi window");
  fushidicts_free_headword_rows(&w);

  FfiHeadwordSections s = fushidicts_headword_sections(h, "Browse", nullptr, 0);
  expect(s.count == 6, "ffi sections");
  fushidicts_free_headword_sections(&s);

  FfiHeadwordRecords rec = fushidicts_headword_records(h, "Browse", "dup");
  expect(rec.count == 2 && std::string(rec.glossaries[1]) == "second record of dup", "ffi records");
  fushidicts_free_headword_records(&rec);
  fushidicts_destroy(h);
}

// ── 第 2 批：付録 / 隐藏前缀 / 取消 / 关于 ─────────────────────────────

// 资源内部键 `MONO:*`：MONO:1 是 きく / 聞く 的 blob 的最早引用者（它们是它的别名）；
// MONO:1000… 占满好几个块（整块隐藏的块要被跳过）；`mono` / `MONOLITH` 不以 `MONO:`
// 开头（区分大小写的字节前缀），不隐藏。
std::vector<std::pair<std::string, std::string>> hide_entries() {
  std::vector<std::pair<std::string, std::string>> e = {
      {"MONO:1", "<p>kiku body</p>"},
      {"MONO:2", "mono two"},
      {"MONO:3", "mono three"},
  };
  for (int i = 1000; i < 1100; i++) e.push_back({"MONO:" + std::to_string(i), "internal " + std::to_string(i)});
  const std::vector<std::pair<std::string, std::string>> rest = {
      {"mono", "real word mono"},
      {"MONOLITH", "monolith"},
      {"mz", "mz entry"},
      {"ねこ", "cat"},
      {"きく", "@@@LINK=MONO:1"},
      {"聞く", "@@@LINK=MONO:1"},
      {":about", "about page"},
      {":app-a (2/2)", "app a two"},
      {":app-a (1/2)", "app a one"},
      {":app-a-b", "app a b"},
      {":MONO:x", "internal special"},
  };
  e.insert(e.end(), rest.begin(), rest.end());
  return e;
}

const std::string kDescriptionAttr =
    " Description=\"&lt;b&gt;About&lt;/b&gt; &amp;amp; &#x3042;&#12354; &bogus; tail\"";
const std::string kDescriptionHtml = "<b>About</b> &amp; \xE3\x81\x82\xE3\x81\x82 &bogus; tail";

void test_special_keys(const std::string& browse_dir, const std::string& hide_dir) {
  DictionaryQuery q;
  q.add_term_dict(browse_dir);
  q.add_term_dict(hide_dir);
  HeadwordBrowser b(q);

  auto render = [](const std::vector<SpecialKeyGroup>& groups) {
    std::string out;
    for (const SpecialKeyGroup& g : groups) {
      out += "[" + g.name + ":";
      for (const SpecialKeyPage& p : g.pages) {
        out += " " + p.key + "#" + std::to_string(p.page) + "/" + std::to_string(p.page_count);
      }
      out += "]";
    }
    return out;
  };
  expect(render(b.special_keys("Browse")) == "[about: :about#0/0][appendix-1: :appendix-1#0/0]",
         "special keys of Browse: " + render(b.special_keys("Browse")));
  const std::string all = render(b.special_keys("Hide"));
  const std::string want_all =
      "[about: :about#0/0][app-a: :app-a (1/2)#1/2 :app-a (2/2)#2/2][app-a-b: :app-a-b#0/0][MONO:x: :MONO:x#0/0]";
  expect(all == want_all, "special keys grouped by name, in file order, pages by n: got " + all);
  const std::vector<std::string> hide_special = {":MONO"};
  const std::string hidden = render(b.special_keys("Hide", hide_special));
  expect(hidden == "[about: :about#0/0][app-a: :app-a (1/2)#1/2 :app-a (2/2)#2/2][app-a-b: :app-a-b#0/0]",
         "hidden special keys are left out: got " + hidden);
  const auto pages = b.special_keys("Hide");
  expect(pages.size() == 4 && pages[2].pages[0].record_count == 1, "special key record count");
  expect(b.records("Hide", ":app-a (2/2)").size() == 1 && b.records("Hide", ":app-a (2/2)")[0] == "app a two",
         "a special page reads through records()");
  expect(b.special_keys("NoSuchDict").empty(), "special keys of an unknown dict");
}

void test_hidden_prefixes(const std::string& dir) {
  DictionaryQuery q;
  q.add_term_dict(dir);
  HeadwordBrowser b(q);
  const dumped d = dump(dir);
  const std::vector<std::string> one = {"Hide"};
  const std::vector<std::string> hide = {"MONO:"};
  const std::vector<std::vector<std::string>> hide_per_dict = {hide};

  auto search = [&](const std::string& query, HeadwordMatch m, bool hidden) {
    const auto groups = hidden ? b.search(query, m, one, 50, hide_per_dict) : b.search(query, m, one, 50);
    return groups.empty() ? HeadwordGroup{} : groups.front();
  };

  // 不隐藏：别名落到规范行 MONO:1；MONO:* 全都在。
  expect_keys(search("きく", HeadwordMatch::Prefix, false).rows, "MONO:1 <- きく", "unhidden: きく -> MONO:1");
  expect(search("mono", HeadwordMatch::Prefix, false).total == 105, "unhidden: 105 rows start with mono");

  // 隐藏 `MONO:`：只剩 mono / MONOLITH；きく 顶替被隐藏的规范行（没有来源提示），聞く 落到 きく。
  HeadwordGroup g = search("mono", HeadwordMatch::Prefix, true);
  expect_keys(g.rows, "mono | MONOLITH", "hidden: prefix mono");
  expect(g.total == 2 && !g.total_capped, "hidden: prefix mono total counts only unhidden rows");
  expect_keys(search("きく", HeadwordMatch::Prefix, true).rows, "きく", "hidden: きく is the representative");
  {
    const HeadwordGroup rep = search("きく", HeadwordMatch::Prefix, true);
    expect(rep.rows.size() == 1 && (rep.rows[0].flags & 1) == 0 && rep.rows[0].canonical_rank == 0xFFFFFFFFu,
           "hidden: the representative is reported as a canonical row");
  }
  expect_keys(search("聞", HeadwordMatch::Prefix, true).rows, "きく <- 聞く", "hidden: 聞く -> representative");
  expect(search("MONO:2", HeadwordMatch::Exact, true).rows.empty(), "hidden: exact match on a hidden key");
  expect_keys(search("MONO:2", HeadwordMatch::Exact, false).rows, "MONO:2", "unhidden: exact MONO:2");
  // 空前缀、`:` 开头的前缀不影响主表。
  const std::vector<std::vector<std::string>> noop = {{"", ":MONO"}};
  expect(b.search("mono", HeadwordMatch::Prefix, one, 50, noop).front().total == 105, "empty / ':' prefixes");

  // 窗口与相邻：被隐藏的行与普通别名都不出现，代表别名出现。
  expect_keys(b.window("Hide", 0, 0, 100, hide), "mono | MONOLITH | mz | きく | ねこ", "hidden: whole window");
  expect_keys(b.window("Hide", rank_of(d, "MONO:1050"), 1, 1, hide), "mono | MONOLITH | mz",
              "hidden: window centred on a hidden row starts at the next visible one");
  expect_keys(b.window("Hide", rank_of(d, "きく"), 1, 1, hide), "mz | きく | ねこ", "hidden: neighbours of きく");
  expect_keys(b.window("Hide", rank_of(d, "mz"), 0, 0), "mz", "unhidden window");
  expect(b.window("Hide", 0, 0, 200).size() == 107, "unhidden: 106 m-rows + ねこ visible (きく is an alias)");

  // 定位：别名落到代表别名；隐藏键自己仍能定位（精确查找不受影响）。
  expect(b.locate("Hide", "聞く", hide) == rank_of(d, "きく"), "hidden: locate 聞く -> きく");
  expect(b.locate("Hide", "きく", hide) == rank_of(d, "きく"), "hidden: locate きく");
  expect(b.locate("Hide", "聞く") == rank_of(d, "MONO:1"), "unhidden: locate 聞く -> MONO:1");
  expect(b.locate("Hide", "MONO:2", hide) == rank_of(d, "MONO:2"), "hidden key still locates");
  expect(b.records("Hide", "MONO:2").size() == 1 && b.records("Hide", "MONO:2")[0] == "mono two",
         "hidden key still has records");
  expect(b.records("Hide", "きく").size() == 1 && b.records("Hide", "きく")[0] == "<p>kiku body</p>",
         "representative alias reads the shared body");

  // 分段：只数可见行。
  auto render = [&](const std::vector<HeadwordSection>& sections) {
    std::string out;
    for (const HeadwordSection& s : sections) {
      out += s.bucket + ":" + std::to_string(s.count) + "@" + d.keys[s.start_rank] + " ";
    }
    return out;
  };
  const std::string hidden_sec = render(b.sections("Hide", hide));
  expect(hidden_sec == "m:3@mono か:1@きく な:1@ねこ ", "hidden sections: got [" + hidden_sec + "]");
  const std::string plain_sec = render(b.sections("Hide"));
  expect(plain_sec == "m:106@mono な:1@ねこ ", "unhidden sections: got [" + plain_sec + "]");

  // 同一份配置第二次走缓存，结果相同。
  expect(render(b.sections("Hide", hide)) == hidden_sec, "hidden sections (cached)");
  // 末尾截断的 UTF-8 前缀：退回整表扫描，仍按字节前缀判——E3 81 是 き / ね 的前两个字节，
  // きく 与 ねこ 都被隐藏；きく 被隐藏后 聞く 顶替 MONO:1。
  const std::vector<std::string> odd = {"MONO:", std::string("\xE3\x81", 2)};
  const std::string odd_sec = render(b.sections("Hide", odd));
  expect(odd_sec == "m:3@mono han:1@聞く ", "byte prefix that cuts a character: got [" + odd_sec + "]");
  expect_keys(b.window("Hide", 0, 0, 100, odd), "mono | MONOLITH | mz | 聞く", "byte prefix window");
  // 前缀全是标点（fold 退回）：同样整表扫描。
  const std::vector<std::string> punct = {"MONO:", "-"};
  expect(render(b.sections("Hide", punct)) == hidden_sec, "all-punctuation prefix");
}

void test_cancel(const std::string& dir) {
  DictionaryQuery q;
  q.add_term_dict(dir);
  HeadwordBrowser b(q);
  const std::vector<std::string> one = {"Browse"};
  const uint64_t t1 = headword_cancel(7);
  const HeadwordCancelToken live{7, t1};
  expect(!live.cancelled(), "fresh ticket is live");
  bool cancelled = true;
  expect(b.search("きく", HeadwordMatch::Prefix, one, 10, {}, &live, &cancelled).size() == 1 && !cancelled,
         "search with a live ticket");
  const uint64_t t2 = headword_cancel(7);
  expect(t2 > t1 && live.cancelled(), "a newer ticket voids the older one");
  expect(b.search("きく", HeadwordMatch::Prefix, one, 10, {}, &live, &cancelled).empty() && cancelled,
         "search with a voided ticket returns at once");
  const HeadwordCancelToken other{8, 0};
  expect(!other.cancelled(), "channels are independent");
  const HeadwordCancelToken none{-1, 0};
  expect(!none.cancelled() && headword_cancel(-1) == 0, "channel < 0 is never cancelled");
}

void test_description(const std::string& browse_dir, const std::string& hide_dir) {
  expect(read_all(hide_dir + "/description.html") == kDescriptionHtml,
         "description.html: one level of XML entities decoded, unknown ones kept: [" +
             read_all(hide_dir + "/description.html") + "]");
  expect(fs::exists(fs::u8path(browse_dir + "/description.html")) && read_all(browse_dir + "/description.html").empty(),
         "no Description -> empty description.html (imported, nothing to say)");
  DictionaryQuery q;
  q.add_term_dict(browse_dir);
  q.add_term_dict(hide_dir);
  HeadwordBrowser b(q);
  expect(b.description("Hide") == kDescriptionHtml, "engine reads description.html");
  expect(b.description("Browse") == std::string(), "no description");
  fs::remove(fs::u8path(browse_dir + "/description.html"));
  expect(!b.description("Browse").has_value(), "imported before descriptions were kept");
  expect(!b.description("Nope").has_value(), "unknown dict has no description");

  // MdxBuilder 的占位说明当没有。
  const std::string out = fresh_dir("out_placeholder");
  const std::string dir = import_mdx(
      "Placeholder", {{"a", "a"}}, out,
      " Description=\"&lt;font size=5 color=red&gt;Paste the description of this product in HTML source code "
      "format here&lt;/font&gt;\"");
  expect(!dir.empty() && read_all(dir + "/description.html").empty(), "placeholder description dropped");
}

void test_ffi_batch2(const std::string& hide_dir) {
  void* h = fushidicts_create();
  fushidicts_add_term_dict(h, hide_dir.c_str());
  const char* dicts[] = {"Hide"};
  const char* hide[] = {"MONO:", ":MONO"};
  const int32_t counts[] = {2};

  const int64_t ticket = fushidicts_headword_cancel(3);
  FfiHeadwordGroups g = fushidicts_headword_search(h, "mono", 0, 0, dicts, 1, hide, counts, 10, 3, ticket);
  expect(g.count == 1 && g.cancelled == 0 && g.groups[0].total == 2 && g.groups[0].count == 2 &&
             std::string(g.groups[0].rows[0].key) == "mono",
         "ffi hidden search");
  fushidicts_free_headword_groups(&g);
  (void)fushidicts_headword_cancel(3);
  FfiHeadwordGroups stale = fushidicts_headword_search(h, "mono", 0, 0, dicts, 1, hide, counts, 10, 3, ticket);
  expect(stale.count == 0 && stale.cancelled == 1, "ffi search with a voided ticket");
  fushidicts_free_headword_groups(&stale);

  FfiHeadwordRows w = fushidicts_headword_window(h, "Hide", 0, 0, 100, hide, 2);
  expect(w.count == 5, "ffi hidden window");
  fushidicts_free_headword_rows(&w);
  FfiHeadwordSections s = fushidicts_headword_sections(h, "Hide", hide, 2);
  expect(s.count == 3 && s.items[0].count == 3, "ffi hidden sections");
  fushidicts_free_headword_sections(&s);
  expect(fushidicts_headword_locate(h, "Hide", "MONO:2", hide, 2) >= 0, "ffi locate a hidden key");

  FfiSpecialKeyGroups sk = fushidicts_headword_special_keys(h, "Hide", hide, 2);
  expect(sk.count == 3 && std::string(sk.groups[1].name) == "app-a" && sk.groups[1].count == 2 &&
             sk.groups[1].pages[1].page == 2 && sk.groups[1].pages[1].page_count == 2 &&
             std::string(sk.groups[1].pages[1].key) == ":app-a (2/2)",
         "ffi special keys");
  fushidicts_free_special_key_groups(&sk);

  char* desc = fushidicts_headword_description(h, "Hide");
  expect(desc && std::string(desc) == kDescriptionHtml, "ffi description");
  fushidicts_free_string(desc);
  expect(fushidicts_headword_description(h, "Nope") == nullptr, "ffi description of an unknown dict");
  fushidicts_destroy(h);
}

}  // namespace

// ── BUG-6053：fold v2 删 ASCII 符号，StripKey 词典里只差符号的键互相找得到 ──────────

const std::vector<std::pair<std::string, std::string>> kSymbolEntries = {
    {"C", "the letter C"},
    {"C#", "a programming language (sharp)"},
    {"C++", "a programming language (plus plus)"},
    {"+", "plus sign"},
    {"...", "ellipsis"},
    {"dog", "an animal"},
};

// Lookup::lookup（app 走的那条路：query_raw + query_stripped 合并）里整串匹配 [text] 的词条键，
// 排序去重后用 " | " 连起来。不装变形表：只看键比较，不看还原。
std::string whole_matches(DictionaryQuery& q, const std::string& text) {
  Deinflector deinflector;
  Lookup lk(q, deinflector);
  std::vector<std::string> keys;
  for (const LookupResult& r : lk.lookup(text, 32)) {
    if (r.matched == text) keys.push_back(r.term.expression);
  }
  std::sort(keys.begin(), keys.end());
  keys.erase(std::unique(keys.begin(), keys.end()), keys.end());
  std::string s;
  for (const std::string& k : keys) {
    if (!s.empty()) s += " | ";
    s += k;
  }
  return s;
}

void expect_lookup(DictionaryQuery& q, const std::string& text, const std::string& want,
                   const std::string& what) {
  const std::string got = whole_matches(q, text);
  if (got != want) fail(what + ": lookup(\"" + text + "\") got [" + got + "], want [" + want + "]");
}

void test_symbol_fold(const std::string& out_dir) {
  const std::string dir =
      import_mdx("Sym", kSymbolEntries, out_dir, R"( Stripkey="Yes" KeyCaseSensitive="No")");
  if (dir.empty()) return;
  const std::string imported = read_all(index_path(dir));
  if (imported.size() < 64) return fail("Sym: import wrote no headwords.index");
  {
    DictionaryQuery q;
    q.add_term_dict(dir);
    // 查词（StripKey）：C / C++ / C# 互查。
    expect_lookup(q, "C++", "C | C# | C++", "C++ finds C and C#");
    expect_lookup(q, "C", "C | C# | C++", "C finds C# and C++");
    expect_lookup(q, "C#", "C | C# | C++", "C# finds C and C++");
    // 纯 ASCII 符号的查询：MDict 形为空，不做 StripKey 匹配（`+` 不连带 `...`），原样仍命中。
    expect_lookup(q, "+", "+", "pure-symbol query '+': itself only");
    expect_lookup(q, "...", "...", "pure-symbol query '...': itself only");

    // 翻阅：完全一致按 fold，C++ / C# / C 同一 fold；纯符号键各自独立（退回原形）。
    HeadwordBrowser b(q);
    const std::vector<std::string> one = {"Sym"};
    auto exact = [&](const std::string& query) {
      const auto groups = b.search(query, HeadwordMatch::Exact, one, 50);
      return groups.size() == 1 ? keys_of(groups.front().rows) : std::string("(no group)");
    };
    expect(exact("C++") == "C++ | C | C#", "browse exact C++: got [" + exact("C++") + "]");
    expect(exact("C") == "C | C# | C++", "browse exact C: got [" + exact("C") + "]");
    expect(exact("+") == "+", "browse exact '+': got [" + exact("+") + "]");
    expect(exact("...") == "...", "browse exact '...': got [" + exact("...") + "]");
  }

  // 存量：fold v1 时代写的 headwords.index（文件头 fold_version = 1）。维护流程重建一次，
  // 之后就是最新；重建产物与新导入的逐字节相同。
  std::string legacy = imported;
  legacy[12] = 1;
  legacy[13] = legacy[14] = legacy[15] = 0;
  write_all(index_path(dir), legacy);
  {
    DictionaryQuery q;
    q.add_term_dict(dir);
    // 旧版本索引不装载：StripKey 查词按原键匹配（与修复前同），翻阅显示缺索引。
    expect_lookup(q, "C++", "C++", "legacy fold v1 index is not used");
    expect(HeadwordBrowser(q).state("Sym") == HeadwordIndexState::Missing, "legacy fold v1 index -> Missing");
  }
  expect(ensure_headword_index(dir) == 1, "legacy fold v1 index: ensure rebuilds");
  expect(ensure_headword_index(dir) == 0, "after the rebuild: up to date (rebuilt only once)");
  expect(ensure_headword_index(dir) == 0, "third ensure: still up to date");
  expect(read_all(index_path(dir)) == imported, "rebuilt fold v2 index is byte-identical to a fresh import");
  {
    DictionaryQuery q;
    q.add_term_dict(dir);
    expect_lookup(q, "C++", "C | C# | C++", "after the rebuild: C++ finds C and C#");
  }
  // 存量：fold v2 时代写的 headwords.index（文件头 fold_version = 2）。维护流程重建一次，
  // 之后就是最新（v3）；重建产物与新导入的逐字节相同。
  std::string legacy_v2 = imported;
  legacy_v2[12] = 2;
  legacy_v2[13] = legacy_v2[14] = legacy_v2[15] = 0;
  write_all(index_path(dir), legacy_v2);
  {
    DictionaryQuery q;
    q.add_term_dict(dir);
    expect(HeadwordBrowser(q).state("Sym") == HeadwordIndexState::Missing, "legacy fold v2 index -> Missing");
  }
  expect(ensure_headword_index(dir) == 1, "legacy fold v2 index: ensure rebuilds");
  expect(read_all(index_path(dir)) == imported, "rebuilt fold v3 index is byte-identical to a fresh import");
}

// fold v3：天城文构词必需的 Mn（halant / matra / nukta / anusvara）不再被剥掉；
// 翻阅的前方一致与完全一致能正确区分 हिन्दी / किताबें / सज़ा vs सजा。
void test_devanagari_fold_v3(const std::string& out_dir) {
  const std::vector<std::pair<std::string, std::string>> entries = {
      {"हिन्दी", "Hindi"},
      {"किताब", "book"},
      {"किताबें", "books"},
      {"सज़ा", "punishment"},
      {"सजा", "decorated"},
      {"मेरा", "my"},
  };
  const std::string dir = import_mdx("HiBrowse", entries, out_dir);
  if (dir.empty()) return;
  DictionaryQuery q;
  q.add_term_dict(dir);
  HeadwordBrowser b(q);
  const std::vector<std::string> one = {"HiBrowse"};
  auto exact = [&](const std::string& query) {
    const auto groups = b.search(query, HeadwordMatch::Exact, one, 50);
    return groups.size() == 1 ? keys_of(groups.front().rows) : std::string("(no group)");
  };
  expect(exact("हिन्दी") == "हिन्दी", "devanagari exact हिन्दी: got [" + exact("हिन्दी") + "]");
  expect(exact("किताबें") == "किताबें", "devanagari exact किताबें: got [" + exact("किताबें") + "]");
  expect(exact("किताब") == "किताब", "devanagari exact किताब: got [" + exact("किताब") + "]");
  expect(exact("सज़ा") == "सज़ा", "devanagari exact सज़ा stays distinct from सजा: got [" + exact("सज़ा") + "]");
  expect(exact("सजा") == "सजा", "devanagari exact सजा: got [" + exact("सजा") + "]");
  expect(exact("मेरा") == "मेरा", "devanagari exact मेरा: got [" + exact("मेरा") + "]");
  // 旧 fold v2 会把 किताबें 折成 किताब，导致 किताब 的精确匹配混进 किताबें；v3 下严格独立。
  const auto prefix = b.search("किताब", HeadwordMatch::Prefix, one, 50);
  expect(prefix.size() == 1 && keys_of(prefix.front().rows) == "किताब | किताबें",
         "devanagari prefix किताब returns both किताब and किताबें");
}

std::string scope_rows(const std::vector<HeadwordGroup>& groups) {
  std::string out;
  for (const HeadwordGroup& g : groups) {
    out += g.dict_name + "(" + std::to_string(g.total) + ")";
    for (const HeadwordRow& r : g.rows) {
      out += " " + r.text + "<" + r.key + "#" + r.anchor + ">";
      if (r.rank == 0xFFFFFFFFu) out += "!";
    }
  }
  return out;
}

// 见出し以外的检索范围：MDX 媒体库里的 monokakido-search/ 写成 search_scopes.index；竖排声明。
std::string stub(const std::string& what) {
  return "<div data-mk-search-" + what + "><script src=\"monokakido-search.js\"></script></div>";
}

void test_search_scopes(const std::string& out_dir) {
  const std::string src = fresh_dir("Scoped_src");
  const std::vector<uint8_t> mdx = mdx_fixture::build_mdx_with_header(
      "Scoped",
      {{"MONOKAKIDO:1:ArticleList:1", stub("route=\"a-0\"")},
       {":monokakido-search",
        "<link rel=\"stylesheet\" href=\"style.css\"/><div data-mk-dynamic-command=\"X\"><script "
        "src=\"monokakido-search.js\"></script></div>\r\n<script src=\"monokakido-settings.js\"></script>"},
       {"ぬすびと", stub("query=\"ぬすびと\"")},
       {"ぬすびと【盗人】", "<b>thief</b>"},
       {"ぬすびと【偸人】", "<b>other</b>"},
       {"盗人", stub("query=\"盗人\"")},
       {"盗人", "@@@LINK=ぬすびと【盗人】"},
       {"盗人にも三分の理", stub("query=\"盗人にも三分の理\" data-mk-search-route=\"t-4\"")},
       {"盗", stub("query=\"盗\"")},
       {"／8／12・をか／形", "<b>oka</b>"},
       {"泥棒", stub("query=\"泥棒\"")},
       {"偸人", stub("query=\"偸人\"")},
       {"偸人", "@@@LINK=ぬすびと【盗人】"},
       {"go", stub("query=\"go\"")},
       {"go well[exclamation]", "<b>go well</b>"},
       {"X:1:File:a", "<b>page</b>"},
       {"XYZ:7:Contents", "<b>contents</b>"},
       {"chart", "@@@LINK=XYZ:7:Contents"},
       {"／2／水／", "<b>water</b>"},
       {"<H>quay</H> (1103)", "<b>quay</b>"},
       {"XYZ3.J: Contents", "@@@LINK=XYZ:7:Contents"},
       {":appendix-A", "@@@LINK=X:1:File:a"},
       {"X:1:File:a.html", "@@@LINK=X:1:File:a"},
       {"go[verb]",
        "<link rel=\"stylesheet\" href=\"monokakido-search/shortcut.css\"><div class=\"mk-article-search\"><a "
        "href=\"entry://:monokakido-search\"><span>x</span></a></div><b>go</b>"}},
      "");
  write_all(src + "/Scoped.mdx", std::string(mdx.begin(), mdx.end()));
  write_all(src + "/settings.ini", "[Writing]\r\ndirection = vertical\r\n");
  const std::vector<std::pair<std::string, std::string>> media = {
      {"\\monokakido-search\\manifest.js",
       R"J(monokakidoSearch.put({"version":1,"tabs":[
         ["Word",["starts"],[],true,null,{"split":false,"ranges":[["a","z","native-0-0"]]}],
         ["English",["starts"],[],true,null,{"split":true,"ranges":[["a","z","native-0-1"]]}],
         ["Idiom",["starts"],[],false,null,{"split":true,"lemmaShard":"native-1-lemmas","ranges":[["a","z","native-1-0"],["あ","ん","native-1-1"]]}],
         ["Example",["starts"],[["a","z","terms-2-0"]],false],
         ["JC",["starts"],[["a","z","terms-3-0"]],true],
         ["Unknown",["starts"],[],false,null,{"ranges":[["a","z","native-9-0"]]}]
       ],"rowSize":2});)J"},
      // 排在前面的行给了更大的先后号；48 = 只供通配，不收；64 = 只在完全一致时算。
      {"\\monokakido-search\\native-0-0.js",
       R"J(monokakidoSearch.put([["ぬすびと",[3,5,63,2,4,63,9,3,1]],["盗",[2,4,59]],["偸人",[3,5,63,4,4,63]]]);)J"},
      {"\\monokakido-search\\native-0-1.js",
       R"J(monokakidoSearch.put([["go",[1,6,63,2,7,63]]]);)J"},
      {"\\monokakido-search\\native-1-0.js",
       R"J(monokakidoSearch.put([["go",[900,1,7,100,2,7]],["go away",[100,2,7]],["goal",[-281473715208192,3,7]],["gone",[960,0,48]],["away",[100,2,71]]]);)J"},
      {"\\monokakido-search\\native-1-1.js",
       R"J(monokakidoSearch.put([["三分の理",[2000,4,7]],["ぬすびとにも",[2000,4,7],"ヌスビトにも"]]);)J"},
      {"\\monokakido-search\\terms-2-0.js",
       R"J(monokakidoSearch.put([["come",[1]],["go",[1,3]],["goal",[3]]]);)J"},
      {"\\monokakido-search\\terms-3-0.js", R"J(monokakidoSearch.put([["泥棒",[4]],["泥棒猫",[5]]]);)J"},
      {"\\monokakido-search\\native-1-lemmas.js", R"J(monokakidoSearch.put({"went":"go"});)J"},
      {"\\monokakido-search\\rows-0.js",
       R"J(monokakidoSearch.put([["x","","x","","x"],["go[verb]","a1","<i>go</i> &amp; come","","a"]]);)J"},
      {"\\monokakido-search\\rows-1.js",
       R"J(monokakidoSearch.put([["go[verb]","a2","go\u200b away","","a"],["go[verb]","a3","a goal","","a"]]);)J"},
      {"\\monokakido-search\\rows-2.js",
       R"J(monokakidoSearch.put([["ぬすびと【盗人】","b1","盗人にも三分の理","","b"],["ぬすびと【偸人】","","","",""]]);)J"},
      {"\\monokakido-search\\rows-3.js",
       R"J(monokakidoSearch.put([["go[verb]","","go <i class='p'>verb</i>","",""],["go well[exclamation]","","go well <i>exclamation</i>","",""]]);)J"},
  };
  const std::vector<uint8_t> mdd = mdx_fixture::build_mdd_plain("Scoped", media);
  write_all(src + "/Scoped.mdd", std::string(mdd.begin(), mdd.end()));
  const ImportResult r = dictionary_importer::import(src + "/Scoped.mdx", out_dir);
  if (!r.success) return fail("import Scoped");
  const std::string dir = out_dir + "/" + r.title;
  const std::string scopes_file = dir + "/search_scopes.index";
  const std::string built = read_all(scopes_file);
  expect(!built.empty(), "importing writes search_scopes.index");
  {
    DictionaryQuery query;
    query.add_term_dict(dir);
    HeadwordBrowser browser(query);
    const auto records = [&](const char* key) { return browser.records(r.title, key); };
    expect(records("ぬすびと") == std::vector<std::string>({"<b>thief</b>", "<b>other</b>"}),
           "a search stub becomes every entry it exactly names, in dictionary order");
    expect(records("盗人") == std::vector<std::string>({"<b>thief</b>"}), "a stub next to a link adds nothing");
    expect(records("盗人にも三分の理") == std::vector<std::string>({"<b>thief</b>"}),
           "a stub for a phrase becomes the entry the phrase is in");
    expect(records("泥棒") == std::vector<std::string>({"<b>thief</b>"}),
           "a stub resolved through a tab that only has plain shards");
    expect(records("盗").empty(), "a stub that names no entry is not a headword");
    expect(records(":monokakido-search").empty() && records("MONOKAKIDO:1:ArticleList:1").empty(),
           "the search page itself is not imported");
    expect(records("go[verb]") == std::vector<std::string>({"<b>go</b>"}), "the search button is stripped");
    expect(records("偸人") == std::vector<std::string>({"<b>other</b>", "<b>thief</b>"}),
           "a stub adds what the link left out, in the dictionary's order");
    expect(records("go") == std::vector<std::string>({"<b>go</b>"}), "word-split tabs only count whole headwords");
    const auto special = browser.special_keys(r.title);
    expect(special.size() == 1 && special[0].name == "appendix-A", "the search page is not an appendix");
    size_t rows = 0;
    for (const auto& section : browser.sections(r.title)) rows += section.count;
    const auto chart = browser.locate(r.title, "chart");
    expect(records("chart") == std::vector<std::string>({"<b>contents</b>"}) && chart.has_value(),
           "a word that leads to an internal page still opens");
    for (const char* key : {"／2／水／", "<H>quay</H> (1103)"}) {
      expect(browser.locate(r.title, key).has_value(), "a numbered key is located by its raw form");
    }
    const std::vector<std::string> numbered = {"／2／"};
    uint32_t visible = 0;
    for (const auto& section : browser.sections(r.title, numbered)) visible += section.count;
    expect(visible == rows - 1, "a prefix still hides numbered keys");
    for (const auto& section : browser.sections(r.title)) {
      expect(section.bucket != "0-9" && section.bucket != "h", "numbered keys are grouped by their headword");
    }
    expect(rows == 8, "only the entries are listed: not aliases, not an appendix page's internal id");
  }

  DictionaryQuery q;
  q.add_term_dict(dir);
  const HeadwordBrowser b(q);
  const std::vector<std::string> both = {"Scoped"};
  const auto idiom = [&](const std::string& query, HeadwordMatch match) {
    return scope_rows(b.search_scope(query, match, 1, both, 10));
  };
  const auto same = [&](const std::string& got, const std::string& want, const std::string& what) {
    expect(got == want, what + ": [" + got + "]");
  };
  same(idiom("go", HeadwordMatch::Prefix), "Scoped(3) go away<go[verb]#a2> go & come<go[verb]#a1> a goal<go[verb]#a3>",
       "scope prefix: whole-word hits first, dictionary order inside");
  same(idiom("go", HeadwordMatch::Exact), "Scoped(2) go away<go[verb]#a2> go & come<go[verb]#a1>", "scope exact");
  same(idiom("went", HeadwordMatch::Prefix), "Scoped(2) go away<go[verb]#a2> go & come<go[verb]#a1>",
       "scope: an inflected form finds its base form");
  same(idiom("go away", HeadwordMatch::Prefix), "Scoped(1) go away<go[verb]#a2>", "scope: words are intersected");
  same(idiom("awa", HeadwordMatch::Prefix), "", "scope: whole-spelling-only posting needs the whole spelling");
  same(idiom("gone", HeadwordMatch::Prefix), "", "scope: pattern-only postings are not indexed");
  same(idiom("*goal*", HeadwordMatch::Prefix), "Scoped(1) a goal<go[verb]#a3>", "scope: wildcard");
  same(idiom("ヌスビト", HeadwordMatch::Prefix), "Scoped(1) 盗人にも三分の理<ぬすびと【盗人】#b1>", "scope: folded kana");
  same(scope_rows(b.search_scope("go", HeadwordMatch::Prefix, 3, std::vector<std::string>{"Scoped"}, 10)), "",
       "a scope the dictionary lacks gives no group");
  // 出版社没给索引的栏：只有「词 → 行号」。
  const auto example = [&](const char* query) {
    return scope_rows(b.search_scope(query, HeadwordMatch::Exact, 2, std::vector<std::string>{"Scoped"}, 10));
  };
  same(example("go"), "Scoped(2) go & come<go[verb]#a1> a goal<go[verb]#a3>", "plain shards");
  same(example("go goal"), "Scoped(1) a goal<go[verb]#a3>", "plain shards: every word has to be in the row");
  expect(b.traits("Scoped") == (HeadwordBrowser::kTraitVertical | 1u << 1 | 1u << 2), "traits: idiom + example + vertical");
  expect(b.traits("none") == 0, "traits of an unknown dictionary");

  // 键带着区分用的标注时，列表显示词典自己给的词头；指不到这个键的写法（偸人）不算。
  const auto title = [&](const char* key) {
    const auto at = b.locate("Scoped", key);
    const auto rows = at ? b.window("Scoped", *at, 0, 0) : std::vector<HeadwordRow>();
    return rows.empty() ? std::string("?") : rows[0].key + "=" + rows[0].title;
  };
  same(title("go[verb]"), "go[verb]=go", "display headword from the dictionary's own index");
  same(title("go well[exclamation]"), "go well[exclamation]=go well", "display headword keeps inner spaces");
  same(title("／8／12・をか／形"), "／8／12・をか／形=をか 形", "numbering is stripped from a key without a display headword");
  same(title("ぬすびと【偸人】"), "ぬすびと【偸人】=", "no display headword: the key is shown");
  expect(b.search_scope("go away", HeadwordMatch::Prefix, 1, both, 10).at(0).rows.at(0).title == "go",
         "a sentence row carries its entry's display headword");

  // 存量词典（导入时还没有这份索引）由启动期补建补上，产物相同；坏文件 / 旧 fold v2 均重建。
  std::string legacy_scopes_v2 = built;
  expect(legacy_scopes_v2.size() >= 16 && static_cast<uint8_t>(legacy_scopes_v2[12]) == 3,
         "search_scopes.index header offset 12 records fold v3");
  legacy_scopes_v2[12] = 2;
  for (const std::string& bad : {std::string(), built.substr(0, built.size() / 2), legacy_scopes_v2}) {
    const std::string copy = fresh_dir("Scoped_copy") + "/Scoped";
    fs::copy(fs::u8path(dir), fs::u8path(copy), fs::copy_options::recursive);
    fs::remove(fs::u8path(copy + "/search_scopes.index"));
    if (!bad.empty()) write_all(copy + "/search_scopes.index", bad);
    if (bad == legacy_scopes_v2) {
      DictionaryQuery stale_q;
      stale_q.add_term_dict(copy);
      const HeadwordBrowser stale_b(stale_q);
      expect(stale_b.traits("Scoped") == HeadwordBrowser::kTraitVertical &&
                 stale_b.search_scope("go", HeadwordMatch::Prefix, 1, both, 10).empty(),
             "legacy fold v2 search_scopes.index is rejected on open");
    }
    expect(ensure_headword_index(copy) == 0 && read_all(copy + "/search_scopes.index") == built,
           "ensure rebuilds search_scopes.index");
    if (bad == legacy_scopes_v2) {
      DictionaryQuery rebuilt_q;
      rebuilt_q.add_term_dict(copy);
      const HeadwordBrowser rebuilt_b(rebuilt_q);
      expect(rebuilt_b.traits("Scoped") == (HeadwordBrowser::kTraitVertical | 1u << 1 | 1u << 2) &&
                 !rebuilt_b.search_scope("go", HeadwordMatch::Prefix, 1, both, 10).empty(),
             "rebuilt fold v3 search_scopes.index restores scope search");
    }
  }
  // headwords.index 与 search_scopes.index 同为旧 fold v2 时，单次 ensure_headword_index 一次重建两者。
  {
    const std::string copy = fresh_dir("Scoped_v2_both") + "/Scoped";
    fs::copy(fs::u8path(dir), fs::u8path(copy), fs::copy_options::recursive);
    const std::string built_hw = read_all(index_path(dir));
    std::string legacy_hw_v2 = built_hw;
    legacy_hw_v2[12] = 2;
    write_all(index_path(copy), legacy_hw_v2);
    write_all(copy + "/search_scopes.index", legacy_scopes_v2);
    expect(ensure_headword_index(copy) == 1 && read_all(index_path(copy)) == built_hw &&
               read_all(copy + "/search_scopes.index") == built,
           "ensure rebuilds both legacy fold v2 headwords.index and search_scopes.index");
  }

  void* h = fushidicts_create();
  fushidicts_add_term_dict(h, dir.c_str());
  const char* dicts[] = {"Scoped"};
  FfiHeadwordGroups g = fushidicts_headword_search(h, "goal", 1, 0, dicts, 1, nullptr, nullptr, 10, -1, 0);
  expect(g.count == 1 && g.groups[0].count == 1 && std::string(g.groups[0].rows[0].text) == "a goal" &&
             std::string(g.groups[0].rows[0].anchor) == "a3",
         "ffi scope row carries text + anchor");
  fushidicts_free_headword_groups(&g);
  expect(fushidicts_headword_traits(h, "Scoped") == (0x80000000u | 2u | 4u), "ffi traits");
  fushidicts_destroy(h);
}

int main() {
  const std::string out_a = fresh_dir("out_a");
  const std::string out_b = fresh_dir("out_b");
  const std::string dir_a = import_mdx("Browse", kBrowseEntries, out_a);
  const std::string dir_b = import_mdx("Browse", kBrowseEntries, out_b);
  if (dir_a.empty() || dir_b.empty()) {
    std::fprintf(stderr, "headword_index_test: import failed\n");
    return 1;
  }
  expect(read_all(index_path(dir_a)) == read_all(index_path(dir_b)) && !read_all(index_path(dir_a)).empty(),
         "importing the same MDX twice gives byte-identical headwords.index");

  test_table_and_aliases(dir_a);
  test_browser(dir_a);
  test_groups_and_cap(dir_a, out_a);
  test_ffi(dir_a);
  test_rebuild_identical(dir_a);
  test_missing_then_ensure(dir_a);
  test_header_invalidation(dir_b);
  test_unsupported(fresh_dir("out_freq"));
  test_yomitan(fresh_dir("out_yomi"));
  test_appendix_and_match_modes(fresh_dir("out_apx"));
  test_serial_keys(fresh_dir("out_codes"));

  const std::string out_h = fresh_dir("out_hide");
  const std::string dir_h = import_mdx("Hide", hide_entries(), out_h, kDescriptionAttr);
  if (dir_h.empty()) {
    std::fprintf(stderr, "headword_index_test: import Hide failed\n");
    return 1;
  }
  test_special_keys(dir_a, dir_h);
  test_hidden_prefixes(dir_h);
  test_cancel(dir_a);
  test_description(dir_a, dir_h);
  test_ffi_batch2(dir_h);
  test_symbol_fold(fresh_dir("out_sym"));
  test_search_scopes(fresh_dir("out_scopes"));
  test_devanagari_fold_v3(fresh_dir("out_hi_browse"));

  if (g_fail) {
    std::fprintf(stderr, "headword_index_test: %d failure(s)\n", g_fail);
    return 1;
  }
  std::printf("headword_index_test: PASS\n");
  return 0;
}
