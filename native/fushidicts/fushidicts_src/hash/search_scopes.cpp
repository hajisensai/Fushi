#include "search_scopes.hpp"

#include <algorithm>
#include <cstring>
#include <iterator>
#include <map>

#include "../text_processor/text_processor.hpp"
#include "atomic_file.hpp"

namespace hash {
namespace {

constexpr char kMagic[8] = {'F', 'U', 'S', 'H', 'I', 'S', 'C', 'P'};
constexpr size_t kHeaderBytes = 24;
constexpr size_t kScopeBytes = 48;

template <typename T>
void put(std::vector<uint8_t>& out, T v) {
  const size_t at = out.size();
  out.resize(at + sizeof v);
  std::memcpy(out.data() + at, &v, sizeof v);
}

template <typename T>
void put_at(std::vector<uint8_t>& out, size_t at, T v) {
  std::memcpy(out.data() + at, &v, sizeof v);
}

template <typename T>
T get(const uint8_t* p) {
  T v;
  std::memcpy(&v, p, sizeof v);
  return v;
}

void put_varint(std::vector<uint8_t>& out, uint32_t v) {
  while (v >= 0x80) {
    out.push_back(static_cast<uint8_t>(v | 0x80));
    v >>= 7;
  }
  out.push_back(static_cast<uint8_t>(v));
}

bool get_varint(const uint8_t*& p, const uint8_t* end, uint32_t& v) {
  v = 0;
  for (int shift = 0; shift < 35 && p < end; shift += 7) {
    const uint8_t b = *p++;
    v |= static_cast<uint32_t>(b & 0x7F) << shift;
    if (!(b & 0x80)) return true;
  }
  return false;
}

void put_string(std::vector<uint8_t>& out, std::string_view s) {
  put_varint(out, static_cast<uint32_t>(s.size()));
  out.insert(out.end(), s.begin(), s.end());
}

bool get_string(const uint8_t*& p, const uint8_t* end, std::string_view& s) {
  uint32_t n = 0;
  if (!get_varint(p, end, n) || n > static_cast<size_t>(end - p)) return false;
  s = {reinterpret_cast<const char*>(p), n};
  p += n;
  return true;
}

// 表里第 [i] 项的字节范围；偏移越界时为 false。
bool slot(const uint8_t* table, uint32_t count, const uint8_t* limit, uint32_t i, const uint8_t*& from,
          const uint8_t*& to) {
  if (i >= count) return false;
  const uint8_t* data = table + (static_cast<size_t>(count) + 1) * sizeof(uint32_t);
  const auto a = get<uint32_t>(table + static_cast<size_t>(i) * 4);
  const auto b = get<uint32_t>(table + static_cast<size_t>(i) * 4 + 4);
  if (a > b || b > static_cast<size_t>(limit - data)) return false;
  from = data + a;
  to = data + b;
  return true;
}

}  // namespace

bool search_scopes::build(std::vector<scope_source> sources, const std::string& path) {
  std::erase_if(sources, [](const scope_source& s) {
    return s.kind != kTitleKind && (s.rows.empty() || s.postings.empty());
  });
  if (sources.empty()) return true;
  std::vector<uint8_t> out(std::begin(kMagic), std::end(kMagic));
  put(out, kFormatVersion);
  put(out, text_processor::kHeadwordFoldVersion);
  put(out, static_cast<uint32_t>(sources.size()));
  put(out, uint32_t{0});
  size_t scope_at = out.size();
  out.resize(out.size() + sources.size() * kScopeBytes);

  for (scope_source& s : sources) {
    // [count] 项的偏移表 + 数据；[write] 逐项追加。
    const auto section = [&](size_t count, const auto& write) {
      const size_t table = out.size();
      out.resize(table + (count + 1) * sizeof(uint32_t));
      const size_t data = out.size();
      for (size_t i = 0; i < count; i++) {
        put_at(out, table + i * 4, static_cast<uint32_t>(out.size() - data));
        write(i);
      }
      put_at(out, table + count * 4, static_cast<uint32_t>(out.size() - data));
      return static_cast<uint64_t>(table);
    };
    const uint64_t rows = section(s.rows.size(), [&](size_t i) {
      put_string(out, s.rows[i].key);
      put_string(out, s.rows[i].reading);
      put_string(out, s.rows[i].anchor);
      put_string(out, s.rows[i].text);
    });

    // 折叠后相同的检索词并成一项；同一行既有「只在完全一致时算」又有普通命中时算普通。
    std::map<std::string, std::vector<uint32_t>> keys;
    for (const scope_source::posting& p : s.postings) {
      if (p.row >= s.rows.size()) continue;
      std::string fold = text_processor::headword_fold(p.term);
      if (!fold.empty()) keys[std::move(fold)].push_back(p.row << 1 | (p.exact_only ? 1u : 0u));
    }
    std::vector<const std::pair<const std::string, std::vector<uint32_t>>*> order;
    order.reserve(keys.size());
    for (auto& entry : keys) {
      std::vector<uint32_t>& v = entry.second;
      std::sort(v.begin(), v.end());
      v.erase(std::unique(v.begin(), v.end(), [](uint32_t a, uint32_t b) { return a >> 1 == b >> 1; }), v.end());
      order.push_back(&entry);
    }
    const uint64_t key_table = section(order.size(), [&](size_t i) {
      put_string(out, order[i]->first);
      put_varint(out, static_cast<uint32_t>(order[i]->second.size()));
      uint32_t last = 0;
      for (const uint32_t v : order[i]->second) {
        put_varint(out, ((v >> 1) - last) << 1 | (v & 1));
        last = v >> 1;
      }
    });
    put_at(out, scope_at, static_cast<uint32_t>(s.kind));
    put_at(out, scope_at + 4, static_cast<uint32_t>(s.rows.size()));
    put_at(out, scope_at + 8, static_cast<uint32_t>(order.size()));
    put_at(out, scope_at + 12, static_cast<uint32_t>(s.split ? 1 : 0));
    put_at(out, scope_at + 16, rows);
    put_at(out, scope_at + 24, key_table);
    put_at(out, scope_at + 32, static_cast<uint64_t>(out.size()));
    scope_at += kScopeBytes;
  }
  return commit_file(path, out);
}

bool search_scopes::open(const std::string& dir, search_scopes& out) {
  out = {};
  memory::shared_mapping mapping = memory::map_rd_shared(dir + "/" + std::string(kSearchScopesFile));
  if (!mapping || !*mapping || mapping->size < kHeaderBytes) return false;
  const uint8_t* base = mapping->data;
  const size_t size = mapping->size;
  if (std::memcmp(base, kMagic, sizeof kMagic) != 0 || get<uint32_t>(base + 8) != kFormatVersion ||
      get<uint32_t>(base + 12) != text_processor::kHeadwordFoldVersion) {
    return false;
  }
  const auto count = get<uint32_t>(base + 16);
  if (count > 64 || kHeaderBytes + count * kScopeBytes > size) return false;
  std::vector<table> tables;
  uint32_t kinds = 0;
  bool native = false;
  for (uint32_t i = 0; i < count; i++) {
    const uint8_t* p = base + kHeaderBytes + i * kScopeBytes;
    table t;
    t.kind = get<uint32_t>(p);
    t.row_count = get<uint32_t>(p + 4);
    t.key_count = get<uint32_t>(p + 8);
    t.split = get<uint32_t>(p + 12) != 0;
    const auto rows = get<uint64_t>(p + 16);
    const auto keys = get<uint64_t>(p + 24);
    const auto end = get<uint64_t>(p + 32);
    if (end > size || keys > end || rows > keys || (keys - rows) / 4 < uint64_t{t.row_count} + 1 ||
        (end - keys) / 4 < uint64_t{t.key_count} + 1) {
      return false;
    }
    t.rows = base + rows;
    t.keys = base + keys;
    t.end = base + end;
    if (t.kind == static_cast<uint32_t>(kTitleKind)) {
      native = true;
    } else {
      if (t.kind == 0 || t.kind > kMaxScopeKind) continue;
      kinds |= 1u << t.kind;
    }
    tables.push_back(t);
  }
  out.mapping_ = std::move(mapping);
  out.tables_ = std::move(tables);
  out.kinds_ = kinds;
  out.native_ = native;
  return true;
}

const search_scopes::table* search_scopes::find(scope_kind kind) const {
  for (const table& t : tables_) {
    if (t.kind == static_cast<uint32_t>(kind)) return &t;
  }
  return nullptr;
}

bool search_scopes::key_at(const table& t, uint32_t i, std::string_view& fold, const uint8_t*& postings,
                           const uint8_t*& end) const {
  return slot(t.keys, t.key_count, t.end, i, postings, end) && get_string(postings, end, fold);
}

struct search_scopes::hits {
  std::vector<uint32_t> exact;  // 升序、不重复
  std::vector<uint32_t> all;    // 同上，含 exact
};

search_scopes::hits search_scopes::match_term(const table& t, std::string_view fold, match how) const {
  hits out;
  if (fold.empty()) return out;
  std::string_view key;
  const uint8_t* p = nullptr;
  const uint8_t* end = nullptr;
  const auto take = [&] {
    uint32_t n = 0;
    if (!get_varint(p, end, n)) return;
    const bool same = key == fold;
    uint32_t row = 0;
    uint32_t v = 0;
    for (uint32_t i = 0; i < n && get_varint(p, end, v); i++) {
      row += v >> 1;
      if (row >= t.row_count) return;
      if ((v & 1) && !same) continue;
      out.all.push_back(row);
      if (same) out.exact.push_back(row);
    }
  };
  if (how == match::prefix || how == match::exact) {
    uint32_t lo = 0;
    uint32_t hi = t.key_count;
    while (lo < hi) {
      const uint32_t mid = lo + (hi - lo) / 2;
      if (!key_at(t, mid, key, p, end)) return out;
      if (key < fold) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    for (; lo < t.key_count && key_at(t, lo, key, p, end); lo++) {
      if (how == match::exact ? key != fold : !key.starts_with(fold)) break;
      take();
    }
  } else {
    for (uint32_t i = 0; i < t.key_count && key_at(t, i, key, p, end); i++) {
      if (how == match::suffix ? key.ends_with(fold) : key.find(fold) != std::string_view::npos) take();
    }
  }
  std::sort(out.all.begin(), out.all.end());
  out.all.erase(std::unique(out.all.begin(), out.all.end()), out.all.end());
  return out;
}

std::vector<uint32_t> search_scopes::search(scope_kind kind, std::string_view query, match how) const {
  const table* t = find(kind);
  if (!t) return {};
  hits found;
  std::vector<std::string> words;
  if (t->split) {
    // 空白（含全角）隔开的各词。
    std::string normalized(query);
    for (size_t at = 0; (at = normalized.find("　", at)) != std::string::npos;) normalized.replace(at, 3, " ");
    for (size_t at = 0; at < normalized.size();) {
      const size_t to = std::min(normalized.find_first_of(" \t\r\n", at), normalized.size());
      if (to > at) words.push_back(text_processor::headword_fold(std::string_view(normalized).substr(at, to - at)));
      at = to + 1;
    }
  }
  if (words.size() > 1) {
    const auto intersect = [](const std::vector<uint32_t>& a, const std::vector<uint32_t>& b) {
      std::vector<uint32_t> both;
      std::set_intersection(a.begin(), a.end(), b.begin(), b.end(), std::back_inserter(both));
      return both;
    };
    found = match_term(*t, words[0], how);
    for (size_t i = 1; i < words.size() && !found.all.empty(); i++) {
      const hits next = match_term(*t, words[i], how);
      found.all = intersect(found.all, next.all);
      found.exact = intersect(found.exact, next.exact);
    }
  }
  // 几个词没有同时出现在一句里的，按连写再找一次（「水 入らず」）。
  if (found.all.empty()) found = match_term(*t, text_processor::headword_fold(query), how);
  if (found.exact.empty()) return std::move(found.all);
  std::vector<uint32_t> out = found.exact;
  std::set_difference(found.all.begin(), found.all.end(), found.exact.begin(), found.exact.end(),
                      std::back_inserter(out));
  return out;
}

namespace {

// ` (22688)`、` (107·9)` 括号里的那串。
bool is_number(std::string_view s) {
  constexpr std::string_view kMiddle = "·";
  const size_t dot = s.find(kMiddle);
  if (dot == std::string_view::npos) return !s.empty() && s.find_first_not_of("0123456789") == std::string_view::npos;
  return is_number(s.substr(0, dot)) && is_number(s.substr(dot + kMiddle.size()));
}

bool all_digits(std::string_view s) {
  return !s.empty() && s.find_first_not_of("0123456789") == std::string_view::npos;
}

// 词典自带索引里没有显示词头的键（部首、识别表、词条的片段），按键的固定写法去掉编号：
// `／10／が／識別表` → `が 識別表`，`／1／13747・月／つき` → `月 つき`，`<H>age</H> (1495109)` → `age`，
// `コケ／情景 0.5::▶ 植物` → `コケ／情景 ▶ 植物`。
std::string strip_numbering(std::string_view key) {
  constexpr std::string_view kSlash = "／";
  constexpr std::string_view kDot = "・";
  std::string out;
  if (key.starts_with(kSlash)) {
    const size_t second = key.find(kSlash, kSlash.size());
    if (second == std::string_view::npos || !all_digits(key.substr(kSlash.size(), second - kSlash.size()))) return {};
    const std::string_view rest = key.substr(second);
    for (size_t at = 0; at < rest.size();) {
      at += kSlash.size();
      const size_t end = std::min(rest.find(kSlash, at), rest.size());
      std::string part;
      for (size_t p = at; p <= end;) {
        const size_t stop = std::min(rest.substr(0, end).find(kDot, p), end);
        std::string_view piece = rest.substr(p, stop - p);
        // `13566:瓠`、`std_51418:魸`：外字编号后面跟着字。
        if (const size_t colon = piece.find(':'); colon != std::string_view::npos) piece.remove_prefix(colon + 1);
        if (!piece.empty() && !all_digits(piece) && !piece.starts_with("{img/")) {
          if (!part.empty()) part += kDot;
          part += piece;
        }
        p = stop + kDot.size();
      }
      if (!part.empty()) out += (out.empty() ? "" : " ") + part;
      at = end;
    }
    return out;
  }
  if (key.starts_with("<H>")) {
    const size_t end = key.find("</H>");
    return end == std::string_view::npos ? std::string() : std::string(key.substr(3, end - 3));
  }
  if (const size_t mark = key.find(" 0.5::"); mark != std::string_view::npos) {
    return std::string(key.substr(0, mark + 1)) + std::string(key.substr(mark + 6));
  }
  const size_t open = key.rfind(" (");
  if (open != std::string_view::npos && open > 0 && key.back() == ')' &&
      is_number(key.substr(open + 2, key.size() - open - 3))) {
    return std::string(key.substr(0, open));
  }
  return {};
}

}  // namespace

std::string search_scopes::title_of(std::string_view key) const {
  if (!native_) return {};
  scope_source::row row;
  if (const table* t = find(kTitleKind)) {
    for (const uint32_t i : match_term(*t, text_processor::headword_fold(key), match::exact).all) {
      if (read(kTitleKind, i, row) && row.key == key) return std::move(row.text);
    }
  }
  return strip_numbering(key);
}

std::string index_fold(std::string_view key, bool* fell_back) {
  if (key.starts_with("／") || key.starts_with("<H>")) {
    if (const std::string title = strip_numbering(key); !title.empty()) {
      return text_processor::headword_fold(title, fell_back);
    }
  }
  return text_processor::headword_fold(key, fell_back);
}

bool index_fold_drops_prefix(std::string_view key) { return key.starts_with("／") || key.starts_with('<'); }

bool search_scopes::read(scope_kind kind, uint32_t row, scope_source::row& out) const {
  const table* t = find(kind);
  const uint8_t* p = nullptr;
  const uint8_t* end = nullptr;
  if (!t || !slot(t->rows, t->row_count, t->end, row, p, end)) return false;
  std::string_view f[4];
  for (std::string_view& s : f) {
    if (!get_string(p, end, s)) return false;
  }
  out = {std::string(f[0]), std::string(f[1]), std::string(f[2]), std::string(f[3])};
  return true;
}

}  // namespace hash
