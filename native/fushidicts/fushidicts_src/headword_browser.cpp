#include "fushidicts/headword_browser.hpp"

#include <xxh3.h>

#include <algorithm>
#include <mutex>
#include <unordered_map>
#include <unordered_set>
#include <utility>

#include "hash/dict_index.hpp"
#include "hash/headword_index.hpp"
#include "memory/memory.hpp"
#include "text_processor/text_processor.hpp"

namespace {

using hash::headword_index;

// 一次 window 每侧最多取的行数：列表按块取窗口（一次几十到几百行），不逐行跨 FFI。
constexpr uint32_t kMaxWindowSide = 10000;

std::string utf8_of(char32_t cp) {
  std::string out;
  if (cp < 0x80) {
    out.push_back(static_cast<char>(cp));
  } else if (cp < 0x800) {
    out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  } else if (cp < 0x10000) {
    out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  } else {
    out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  }
  return out;
}

// 首字分段的桶：fold 首码点落在 [start, end) 的归 label。平假名按五十音行（Unicode 平假名
// 区块的固定划分，行首 あ か さ た な は ま や ら わ），拉丁字母 a–z 各一桶，数字一桶，其余
// 主要文字按 Unicode 区块各一桶；表里没有的码点归 "symbol"。fold 已做过 NFKC + 大小写折叠
// + 片假名→平假名，所以不必列全角 / 大写 / 片假名的五十音。按码点升序，互不重叠。
struct bucket_range {
  char32_t start;
  char32_t end;
  const char* label;
};

constexpr bucket_range kBuckets[] = {
    {0x30, 0x3A, "0-9"},
    {0x61, 0x62, "a"}, {0x62, 0x63, "b"}, {0x63, 0x64, "c"}, {0x64, 0x65, "d"}, {0x65, 0x66, "e"},
    {0x66, 0x67, "f"}, {0x67, 0x68, "g"}, {0x68, 0x69, "h"}, {0x69, 0x6A, "i"}, {0x6A, 0x6B, "j"},
    {0x6B, 0x6C, "k"}, {0x6C, 0x6D, "l"}, {0x6D, 0x6E, "m"}, {0x6E, 0x6F, "n"}, {0x6F, 0x70, "o"},
    {0x70, 0x71, "p"}, {0x71, 0x72, "q"}, {0x72, 0x73, "r"}, {0x73, 0x74, "s"}, {0x74, 0x75, "t"},
    {0x75, 0x76, "u"}, {0x76, 0x77, "v"}, {0x77, 0x78, "w"}, {0x78, 0x79, "x"}, {0x79, 0x7A, "y"},
    {0x7A, 0x7B, "z"},
    {0xC0, 0x250, "latin"},
    {0x370, 0x400, "greek"},
    {0x400, 0x530, "cyrillic"},
    {0x530, 0x590, "armenian"},
    {0x590, 0x600, "hebrew"},
    {0x600, 0x700, "arabic"},
    {0x750, 0x780, "arabic"},
    {0x900, 0x980, "devanagari"},
    {0xE00, 0xE80, "thai"},
    {0x10A0, 0x1100, "georgian"},
    {0x1100, 0x1200, "hangul"},
    {0x1E00, 0x1F00, "latin"},
    {0x1F00, 0x2000, "greek"},
    {0x2E80, 0x2FE0, "han"},
    {0x3041, 0x304B, "あ"},
    {0x304B, 0x3055, "か"},
    {0x3055, 0x305F, "さ"},
    {0x305F, 0x306A, "た"},
    {0x306A, 0x306F, "な"},
    {0x306F, 0x307E, "は"},
    {0x307E, 0x3083, "ま"},
    {0x3083, 0x3089, "や"},
    {0x3089, 0x308E, "ら"},
    {0x308E, 0x3097, "わ"},
    {0x30A0, 0x3100, "katakana"},
    {0x3100, 0x3130, "bopomofo"},
    {0x3130, 0x3190, "hangul"},
    {0x31F0, 0x3200, "katakana"},
    {0x3400, 0x4DC0, "han"},
    {0x4E00, 0xA000, "han"},
    {0xAC00, 0xD7B0, "hangul"},
    {0xF900, 0xFB00, "han"},
    {0x20000, 0x40000, "han"},
};

}  // namespace

struct HeadwordBrowser::Loaded {
  std::string path;
  const hash::dict_index* index = nullptr;
  const ZSTD_DDict_s* zstd_dict = nullptr;
  memory::shared_mapping mapping;
  headword_index table;

  std::string key_at(uint64_t record) const {
    hash::term_head head;
    if (!hash::read_term_head(index->blobs(), record, head)) return {};
    return std::string(head.key);
  }

  HeadwordRow make_row(const headword_index::row& r) const {
    HeadwordRow out;
    out.key = key_at(r.first_record);
    out.rank = r.rank;
    out.canonical_rank = r.alias() ? r.canonical_rank : headword_index::kNoRank;
    out.record_count = static_cast<uint16_t>(std::min<uint32_t>(r.record_count, 0xFFFF));
    out.flags = r.flags;
    return out;
  }
};

struct HeadwordBrowser::Cache {
  std::mutex mu;
  // 键是词典的 dict_index（词典只增不删，地址在 query 存续期内稳定）。只缓存合法的；
  // 缺失 / 失效的每次重查，ensure_headword_index 补建后下一次调用就能用上。
  std::unordered_map<const hash::dict_index*, std::shared_ptr<const Loaded>> loaded;
};

HeadwordBrowser::HeadwordBrowser(const DictionaryQuery& query) : query_(query), cache_(std::make_unique<Cache>()) {}
HeadwordBrowser::~HeadwordBrowser() = default;

std::shared_ptr<const HeadwordBrowser::Loaded> HeadwordBrowser::load(const std::string& dict) const {
  DictionaryQuery::TermDictRef ref;
  if (!query_.term_dict_ref(dict, ref)) return nullptr;
  std::lock_guard lock(cache_->mu);
  if (auto it = cache_->loaded.find(ref.index); it != cache_->loaded.end()) return it->second;
  auto loaded = std::make_shared<Loaded>();
  loaded->path = *ref.path;
  loaded->index = ref.index;
  loaded->zstd_dict = ref.zstd_dict;
  if (!headword_index::open(*ref.path, *ref.index, loaded->mapping, loaded->table)) return nullptr;
  cache_->loaded.emplace(ref.index, loaded);
  return loaded;
}

HeadwordIndexState HeadwordBrowser::state(const std::string& dict) const {
  DictionaryQuery::TermDictRef ref;
  if (!query_.term_dict_ref(dict, ref)) return HeadwordIndexState::Unsupported;
  return load(dict) ? HeadwordIndexState::Ready : HeadwordIndexState::Missing;
}

std::vector<HeadwordGroup> HeadwordBrowser::search(std::string_view query, HeadwordMatch match,
                                                   std::span<const std::string> dicts, uint32_t rows_per_dict,
                                                   const std::atomic<bool>* cancel) const {
  std::vector<HeadwordGroup> groups;
  if (match != HeadwordMatch::Prefix && match != HeadwordMatch::Exact) return groups;  // 第 3 批
  if (query.empty()) return groups;
  const std::string folded = text_processor::headword_fold(query);
  for (const std::string& dict : dicts) {
    if (cancel && cancel->load(std::memory_order_relaxed)) break;
    const std::shared_ptr<const Loaded> l = load(dict);
    if (!l) continue;
    const headword_index& t = l->table;

    // 区间内最多扫 kHeadwordCountCap 行：每行记下它落到的规范行。
    struct hit {
      uint32_t target;
      uint32_t rank;
      uint64_t first_record;
      bool alias;
    };
    std::vector<hit> hits;
    const uint32_t lo = t.lower_bound(folded);
    bool capped = false;
    {
      headword_index::cursor c = t.seek(lo);
      headword_index::row r;
      while (c.next(r)) {
        const bool in_range =
            match == HeadwordMatch::Prefix ? std::string_view(r.fold).starts_with(folded) : r.fold == folded;
        if (!in_range) break;
        if (hits.size() == kHeadwordCountCap) {
          capped = true;
          break;
        }
        hits.push_back({r.alias() ? r.canonical_rank : r.rank, r.rank, r.first_record, r.alias()});
      }
    }
    if (hits.empty()) continue;

    // 规范行本身也在区间里的，别名命中直接丢掉（规范行按自己的位置出现，不带「← 别名」）；
    // 只经别名命中的，规范行出现在第一个命中它的别名的位置，带来源键。同一规范行只出一次。
    std::unordered_set<uint32_t> direct;
    for (const hit& h : hits) {
      if (!h.alias) direct.insert(h.rank);
    }
    struct candidate {
      uint32_t target;
      uint64_t via_record;  // 经别名命中时的别名首条记录
      bool via;
    };
    std::vector<candidate> distinct;
    std::unordered_set<uint32_t> seen;
    for (const hit& h : hits) {
      if (h.alias && direct.contains(h.target)) continue;
      if (!seen.insert(h.target).second) continue;
      distinct.push_back({h.target, h.alias ? h.first_record : 0, h.alias});
    }

    HeadwordGroup group;
    group.dict_name = dict;
    group.total = static_cast<uint32_t>(distinct.size());
    group.total_capped = capped;
    // 完全一致：原始键与查询词逐字节相等的排前（经别名命中的看别名键）。
    std::vector<HeadwordRow> rows;
    const size_t want = match == HeadwordMatch::Exact ? distinct.size() : std::min<size_t>(distinct.size(), rows_per_dict);
    rows.reserve(want);
    for (size_t i = 0; i < want; i++) {
      headword_index::row r;
      if (!t.read(distinct[i].target, r)) continue;
      HeadwordRow row = l->make_row(r);
      if (distinct[i].via) row.via_alias = l->key_at(distinct[i].via_record);
      rows.push_back(std::move(row));
    }
    if (match == HeadwordMatch::Exact) {
      std::stable_partition(rows.begin(), rows.end(), [&](const HeadwordRow& row) {
        return (row.via_alias.empty() ? row.key : row.via_alias) == query;
      });
      if (rows.size() > rows_per_dict) rows.resize(rows_per_dict);
    }
    group.rows = std::move(rows);
    groups.push_back(std::move(group));
  }
  return groups;
}

std::vector<HeadwordRow> HeadwordBrowser::window(const std::string& dict, uint32_t center_rank, uint32_t before,
                                                 uint32_t after) const {
  std::vector<HeadwordRow> out;
  const std::shared_ptr<const Loaded> l = load(dict);
  if (!l) return out;
  const headword_index& t = l->table;
  before = std::min(before, kMaxWindowSide);
  after = std::min(after, kMaxWindowSide);
  center_rank = std::min(center_rank, t.main_count());

  // 前 [before] 个非别名行：从 center 所在块往回逐块解码。
  std::vector<headword_index::row> prior;
  if (before > 0) {
    uint32_t block = center_rank / headword_index::kBlockRows;
    uint32_t limit = center_rank;
    while (prior.size() < before) {
      std::vector<headword_index::row> in_block;
      headword_index::cursor c = t.seek(block * headword_index::kBlockRows);
      headword_index::row r;
      while (c.rank() < limit && c.next(r)) {
        if (!r.alias()) in_block.push_back(r);
      }
      const size_t need = before - prior.size();
      const size_t take = std::min(need, in_block.size());
      prior.insert(prior.begin(), in_block.end() - static_cast<std::ptrdiff_t>(take), in_block.end());
      if (block == 0) break;
      block--;
      limit = (block + 1) * headword_index::kBlockRows;
    }
  }
  for (const auto& r : prior) out.push_back(l->make_row(r));

  // center 与其后 [after] 行。
  headword_index::cursor c = t.seek(center_rank);
  headword_index::row r;
  uint32_t taken = 0;
  while (taken < after + 1 && c.next(r)) {
    if (r.alias()) continue;
    out.push_back(l->make_row(r));
    taken++;
  }
  return out;
}

std::optional<uint32_t> HeadwordBrowser::locate(const std::string& dict, std::string_view key) const {
  const std::shared_ptr<const Loaded> l = load(dict);
  if (!l || key.empty()) return std::nullopt;
  const headword_index& t = l->table;
  const std::string folded = text_processor::headword_fold(key);
  headword_index::cursor c = t.seek(t.lower_bound(folded));
  headword_index::row r;
  while (c.next(r) && r.fold == folded) {
    if (l->key_at(r.first_record) == key) return r.alias() ? r.canonical_rank : r.rank;
  }
  return std::nullopt;
}

std::vector<HeadwordSection> HeadwordBrowser::sections(const std::string& dict) const {
  std::vector<HeadwordSection> out;
  const std::shared_ptr<const Loaded> l = load(dict);
  if (!l) return out;
  const headword_index& t = l->table;

  // 连续码点区间 → 连续 rank 区间（UTF-8 字节序 = 码点序）。表里的空隙归 symbol。
  struct span {
    uint32_t start;
    uint32_t end;
    const char* label;
  };
  std::vector<span> spans;
  auto rank_of = [&](char32_t cp) { return cp > 0x10FFFF ? t.main_count() : t.lower_bound(utf8_of(cp)); };
  auto add = [&](char32_t from, char32_t to, const char* label) {
    if (from >= to) return;
    const uint32_t a = rank_of(from);
    const uint32_t b = rank_of(to);
    if (a >= b) return;
    if (!spans.empty() && spans.back().end == a && std::string_view(spans.back().label) == label) {
      spans.back().end = b;
    } else {
      spans.push_back({a, b, label});
    }
  };
  char32_t cursor_cp = 0;
  for (const bucket_range& br : kBuckets) {
    add(cursor_cp, br.start, "symbol");
    add(br.start, br.end, br.label);
    cursor_cp = br.end;
  }
  add(cursor_cp, 0x110000, "symbol");

  for (const span& s : spans) {
    const uint32_t visible = t.visible_before(s.end) - t.visible_before(s.start);
    if (visible == 0) continue;
    headword_index::cursor c = t.seek(s.start);
    headword_index::row r;
    uint32_t first = s.start;
    while (c.rank() < s.end && c.next(r)) {
      if (!r.alias()) {
        first = r.rank;
        break;
      }
    }
    out.push_back({s.label, first, visible});
  }
  return out;
}

std::vector<std::string> HeadwordBrowser::records(const std::string& dict, std::string_view key) const {
  std::vector<std::string> out;
  const std::shared_ptr<const Loaded> l = load(dict);
  if (!l || key.empty()) return out;
  const hash::dict_index& index = *l->index;
  const std::optional<hash::location> loc = index.locate(XXH3_64bits(key.data(), key.size()), key);
  if (!loc) return out;
  std::vector<uint64_t> offsets;
  hash::for_each_record_offset(index.blobs(), *loc, [&](uint64_t record) -> bool {
    offsets.push_back(record);
    return true;
  });
  std::sort(offsets.begin(), offsets.end());
  for (uint64_t record : offsets) {
    hash::term_head head;
    if (!hash::read_term_head(index.blobs(), record, head) || head.type != 0) continue;
    const memory::blob_span glossary = index.blobs().view(head.glossary_offset, head.glossary_size);
    if (glossary.size < head.glossary_size) continue;
    out.push_back(DictionaryQuery::decompress_glossary(glossary.data, glossary.size, l->zstd_dict));
  }
  return out;
}

int ensure_headword_index(const std::string& dir) {
  hash::dict_index index;
  if (!index.open(dir)) return -1;
  {
    memory::shared_mapping mapping;
    headword_index existing;
    if (headword_index::open(dir, index, mapping, existing)) return 0;
  }
  switch (headword_index::build(index, hash::dict_file(dir, hash::kHeadwordIndexFile))) {
    case headword_index::build_result::built:
      return 1;
    case headword_index::build_result::unsupported:
      return 2;
    case headword_index::build_result::failed:
      break;
  }
  return -1;
}
