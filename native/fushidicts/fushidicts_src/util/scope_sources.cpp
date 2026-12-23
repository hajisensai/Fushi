#include "scope_sources.hpp"

#include "fushidicts/platform.hpp"

#include <algorithm>
#include <charconv>
#include <cstring>
#include <exception>
#include <optional>
#include <unordered_map>
#include <utility>
#include <vector>

#include <ankerl/unordered_dense.h>
#include <xxh3.h>

#include "../hash/search_scopes.hpp"
#include "../memory/memory.hpp"
#include "../text_processor/text_processor.hpp"

namespace fushi::scope_sources {
namespace {

using hash::scope_kind;
using hash::scope_source;

// 顺着读的 JSON：数据量大（几十 MB）、形状固定，不建树。出错后 [ok] 为假，其后各步都不再动。
class json_reader {
 public:
  explicit json_reader(std::string_view text) : p_(text.data()), end_(text.data() + text.size()) {}

  bool ok() const { return ok_; }
  char peek() {
    while (p_ < end_ && (*p_ == ' ' || *p_ == '\n' || *p_ == '\r' || *p_ == '\t')) p_++;
    return p_ < end_ ? *p_ : '\0';
  }
  bool accept(char c) {
    if (!ok_ || peek() != c) return false;
    p_++;
    return true;
  }
  void expect(char c) {
    if (!accept(c)) ok_ = false;
  }

  std::string string() {
    std::string out;
    expect('"');
    while (ok_) {
      if (p_ >= end_) {
        ok_ = false;
        break;
      }
      const char c = *p_++;
      if (c == '"') break;
      if (c != '\\') {
        out.push_back(c);
        continue;
      }
      if (p_ >= end_) {
        ok_ = false;
        break;
      }
      switch (const char e = *p_++; e) {
        case 'n': out.push_back('\n'); break;
        case 't': out.push_back('\t'); break;
        case 'r': out.push_back('\r'); break;
        case 'b': out.push_back('\b'); break;
        case 'f': out.push_back('\f'); break;
        case 'u': {
          uint32_t cp = hex4();
          if (cp >= 0xD800 && cp < 0xDC00 && end_ - p_ >= 6 && p_[0] == '\\' && p_[1] == 'u') {
            p_ += 2;
            cp = 0x10000 + ((cp - 0xD800) << 10) + (hex4() - 0xDC00);
          }
          append_utf8(out, cp);
          break;
        }
        default: out.push_back(e);
      }
    }
    return out;
  }

  uint64_t number() {
    peek();
    uint64_t v = 0;
    const auto [end, ec] = std::from_chars(p_, end_, v);
    if (ec != std::errc{}) ok_ = false;
    p_ = end;
    return v;
  }

  // 倒排项的先后号：可以是负数（読解古語辞典的变化形排在词头前面）。平移成无符号，大小次序不变，
  // 且留出最高位给「排在所有命中之后」。
  uint64_t order_number() {
    peek();
    int64_t v = 0;
    const auto [end, ec] = std::from_chars(p_, end_, v);
    constexpr int64_t kBias = int64_t{1} << 62;
    if (ec != std::errc{} || v >= kBias || v < -kBias) ok_ = false;
    p_ = end;
    return ok_ ? static_cast<uint64_t>(v + kBias) : 0;
  }

  // 数组 / 对象的每一项各调一次；[item] 必须恰好读掉一个值。
  template <typename Item>
  void array(const Item& item) {
    expect('[');
    if (accept(']')) return;
    while (ok_) {
      item();
      if (!accept(',')) {
        expect(']');
        return;
      }
    }
  }
  template <typename Member>
  void object(const Member& member) {
    expect('{');
    if (accept('}')) return;
    while (ok_) {
      const std::string name = string();
      expect(':');
      if (ok_) member(name);
      if (!accept(',')) {
        expect('}');
        return;
      }
    }
  }

  void skip(int depth = 0) {
    if (depth > 64) ok_ = false;
    if (!ok_) return;
    switch (peek()) {
      case '"': string(); return;
      case '[': array([&] { skip(depth + 1); }); return;
      case '{': object([&](const std::string&) { skip(depth + 1); }); return;
      case '\0': ok_ = false; return;
      default:
        while (p_ < end_ && !std::strchr(",]} \n\r\t", *p_)) p_++;
    }
  }

  static void append_utf8(std::string& out, uint32_t cp) {
    if (cp >= 0x110000 || (cp >= 0xD800 && cp < 0xE000)) cp = 0xFFFD;
    if (cp < 0x80) {
      out.push_back(static_cast<char>(cp));
    } else if (cp < 0x800) {
      out.push_back(static_cast<char>(0xC0 | cp >> 6));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
      out.push_back(static_cast<char>(0xE0 | cp >> 12));
      out.push_back(static_cast<char>(0x80 | (cp >> 6 & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else {
      out.push_back(static_cast<char>(0xF0 | cp >> 18));
      out.push_back(static_cast<char>(0x80 | (cp >> 12 & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (cp >> 6 & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
  }

 private:
  uint32_t hex4() {
    uint32_t v = 0;
    if (end_ - p_ < 4) {
      ok_ = false;
      return 0;
    }
    const auto [end, ec] = std::from_chars(p_, p_ + 4, v, 16);
    if (ec != std::errc{} || end != p_ + 4) ok_ = false;
    p_ += 4;
    return v;
  }

  const char* p_;
  const char* end_;
  bool ok_ = true;
};

// 行里显示的那句：去标签、解实体、去零宽空格。
std::string plain_text(std::string_view html) {
  std::string out;
  for (size_t i = 0; i < html.size();) {
    if (html[i] == '<') {
      const size_t close = html.find('>', i);
      if (close != std::string_view::npos) {
        i = close + 1;
        continue;
      }
    }
    if (html[i] == '&') {
      const size_t semi = html.find(';', i);
      if (semi != std::string_view::npos && semi - i <= 8) {
        const std::string_view name = html.substr(i + 1, semi - i - 1);
        uint32_t cp = 0;
        if (name == "amp") cp = '&';
        else if (name == "lt") cp = '<';
        else if (name == "gt") cp = '>';
        else if (name == "quot") cp = '"';
        else if (name == "apos") cp = '\'';
        else if (name == "nbsp") cp = ' ';
        else if (name.starts_with("#x") || name.starts_with("#X"))
          std::from_chars(name.data() + 2, name.data() + name.size(), cp, 16);
        else if (name.starts_with('#')) std::from_chars(name.data() + 1, name.data() + name.size(), cp);
        if (cp != 0) {
          json_reader::append_utf8(out, cp);
          i = semi + 1;
          continue;
        }
      }
    }
    if (html.substr(i).starts_with("\xE2\x80\x8B")) {
      i += 3;
      continue;
    }
    out.push_back(html[i++]);
  }
  return out;
}

// 词典目录里的媒体库（media.idx + media.bin，格式见 importer.cpp append_media_record）。
class media_store {
 public:
  explicit media_store(const std::string& dir)
      : index_(memory::map_rd_shared(dir + "/media.idx")), media_(dir + "/media.bin") {
    if (!index_ || !*index_ || index_->size < 4 || !media_) return;
    std::memcpy(&count_, index_->data, 4);
    if (4 + static_cast<uint64_t>(count_) * 8 > index_->size) count_ = 0;
  }

  // [prefix] 开头的全部文件名，按路径序。
  std::vector<std::string> list(std::string_view prefix) const {
    std::vector<std::string> out;
    std::string path;
    for (uint32_t i = lower_bound(prefix); i < count_ && path_at(i, path) && path.starts_with(prefix); i++) {
      out.push_back(path);
    }
    return out;
  }

  std::string read(std::string_view name) const {
    const uint32_t i = lower_bound(name);
    std::string path;
    if (i >= count_ || !path_at(i, path) || path != name) return {};
    const uint64_t at = offset(i) + 2 + path.size();
    uint32_t size = 0;
    if (!media_.read_at(at, &size, 4) || size > media_.size()) return {};
    std::string out(size, '\0');
    return media_.read_at(at + 4, out.data(), size) ? out : std::string();
  }

 private:
  uint64_t offset(uint32_t i) const {
    uint64_t v;
    std::memcpy(&v, index_->data + 4 + static_cast<size_t>(i) * 8, 8);
    return v;
  }
  bool path_at(uint32_t i, std::string& out) const {
    uint16_t n = 0;
    if (!media_.read_at(offset(i), &n, 2)) return false;
    out.resize(n);
    return n == 0 || media_.read_at(offset(i) + 2, out.data(), n);
  }
  uint32_t lower_bound(std::string_view name) const {
    uint32_t lo = 0;
    uint32_t hi = count_;
    std::string path;
    while (lo < hi) {
      const uint32_t mid = lo + (hi - lo) / 2;
      if (!path_at(mid, path)) return count_;
      if (path < name) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  memory::shared_mapping index_;
  memory::file_reader media_;
  uint32_t count_ = 0;
};

constexpr std::string_view kMonokakido = "monokakido-search/";

// 见出し由 headwords.index 管，不在这里。
std::optional<scope_kind> kind_of_tab(std::string_view tab) {
  static constexpr std::pair<std::string_view, scope_kind> kTabs[] = {
      {"Idiom", scope_kind::idiom},       {"Phrase", scope_kind::idiom},
      {"Phrasal Verb", scope_kind::idiom}, {"Example", scope_kind::example},
      {"Kanji", scope_kind::kanji},       {"Collocation", scope_kind::collocation},
      {"Meanings", scope_kind::meaning},  {"Group", scope_kind::category},
      {"Full-Text", scope_kind::fulltext}, {"Compound Noun", scope_kind::compound},
      {"Compound", scope_kind::compound},
  };
  for (const auto& [name, kind] : kTabs) {
    if (name == tab) return kind;
  }
  return std::nullopt;
}

// `monokakidoSearch.put(<JSON>);` 里的 JSON。
std::string_view js_payload(std::string_view js) {
  const size_t open = js.find('(');
  const size_t close = js.rfind(')');
  if (open == std::string_view::npos || close == std::string_view::npos || close <= open) return {};
  return js.substr(open + 1, close - open - 1);
}

struct tab_info {
  std::string name;
  bool split = false;
  std::string lemmas;
  std::vector<std::string> shards;
  // 旧式分片（出版社没给索引的栏）：[词, [行号…]]，行号就是先后，几个词要同时命中。
  std::vector<std::string> plain_shards;
};

// 占位要找的词：折叠键的哈希 → 同一折叠的几个下标（next 串起来）；命中平铺成一条条记录。
struct stub_lookup {
  static constexpr uint32_t kNone = 0xFFFFFFFF;
  struct hit {
    uint32_t key;
    uint32_t row;
    uint64_t sort;
    uint64_t term;  // 要求整条词头与它相同（折叠后的哈希）；0 = 不要求
  };
  stub_request& request;
  ankerl::unordered_dense::map<uint64_t, uint32_t> want;
  std::vector<uint32_t> next;
  std::vector<hit> hits;

  static uint64_t hash_of(std::string_view text) {
    const std::string fold = text_processor::headword_fold(text);
    if (fold.empty()) return 0;
    const uint64_t h = XXH3_64bits(fold.data(), fold.size());
    return h ? h : 1;
  }
  explicit stub_lookup(stub_request& r) : request(r), next(r.keys.size(), kNone) {
    want.reserve(r.keys.size());
    for (uint32_t i = 0; i < r.keys.size(); i++) {
      const uint64_t h = hash_of(r.keys[i]);
      if (h == 0) continue;
      const auto [it, fresh] = want.try_emplace(h, i);
      if (!fresh) next[i] = std::exchange(it->second, i);
    }
  }
  uint32_t find(uint64_t h) const {
    const auto it = h ? want.find(h) : want.end();
    return it == want.end() ? kNone : it->second;
  }
};

// 见出し行的显示文字去掉末尾的词类标注（`go <i …>verb</i>`）。
std::string headword_text(const std::string& html) {
  size_t at = html.rfind("<i");
  while (at != std::string::npos && at > 0 && html.compare(at, 3, "<i ") != 0 && html.compare(at, 3, "<i>") != 0) {
    at = html.rfind("<i", at - 1);
  }
  return plain_text(at == std::string::npos || at == 0 ? html : html.substr(0, at));
}

// 一行带的词头：没有锚点的行整行就是词头；有的词典每行都带锚点，词头后面跟一段释义
// （mk-result-field），取它之前的。例句、惯用句行没有词头，返回空串。
std::string row_title(const std::string& html, bool anchored) {
  const size_t field = html.find("<span class=\"mk-result-field\"");
  if (field == std::string::npos && anchored) return {};
  std::string text = headword_text(field == std::string::npos ? html : html.substr(0, field));
  while (!text.empty() && text.back() == ' ') text.pop_back();
  return text;
}

bool is_headword_tab(std::string_view tab) {
  return tab == "Word" || tab == "CJ" || tab == "JC" || tab == "English";
}

// 见出し栏里完全一致的行。变化形（went）按原形找。逐词切开的栏里「完全」只说明有这么一个词
// （the 对得上两千多条），那种要整条词头相同，等读到行时再核对。
bool collect_stub_rows(const media_store& media, const tab_info& tab, stub_lookup& stubs) {
  std::unordered_multimap<uint64_t, uint32_t> by_lemma;
  if (!tab.lemmas.empty()) {
    const std::string js = media.read(std::string(kMonokakido) + tab.lemmas + ".js");
    json_reader r(js_payload(js));
    r.object([&](const std::string& form) {
      const std::string lemma = r.string();
      if (form == lemma) return;
      for (uint32_t i = stubs.find(stub_lookup::hash_of(form)); i != stub_lookup::kNone; i = stubs.next[i]) {
        by_lemma.emplace(stub_lookup::hash_of(lemma), i);
      }
    });
  }
  const bool plain = tab.shards.empty();
  for (const std::string& shard : plain ? tab.plain_shards : tab.shards) {
    const std::string js = media.read(std::string(kMonokakido) + shard + ".js");
    json_reader r(js_payload(js));
    r.array([&] {
      size_t field = 0;
      std::string term;
      uint64_t term_hash = 0;
      std::vector<uint32_t> ids;
      r.array([&] {
        if (field++ == 0) {
          term = r.string();
          term_hash = stub_lookup::hash_of(term);
          for (uint32_t i = stubs.find(term_hash); i != stub_lookup::kNone; i = stubs.next[i]) ids.push_back(i);
          const auto [from, to] = by_lemma.equal_range(term_hash);
          for (auto it = from; it != to; ++it) ids.push_back(it->second);
        } else if (field == 2 && !ids.empty() && plain) {
          r.array([&] {
            const auto row = static_cast<uint32_t>(r.number());
            for (const uint32_t i : ids) stubs.hits.push_back({i, row, row, 0});
          });
        } else if (field == 2 && !ids.empty()) {
          uint64_t triple[3];
          size_t n = 0;
          r.array([&] {
            triple[n] = n == 0 ? r.order_number() : r.number();
            n++;
            if (n < 3) return;
            n = 0;
            if (!(triple[2] & 4)) return;
            for (const uint32_t i : ids) {
              if ((triple[2] & 64) && stubs.request.keys[i] != term) continue;
              stubs.hits.push_back({i, static_cast<uint32_t>(triple[1]), triple[0], tab.split ? term_hash : 0});
            }
          });
        } else {
          r.skip();
        }
      });
    });
    if (!r.ok()) return false;
  }
  return true;
}

bool read_monokakido(const media_store& media, std::string_view manifest, std::vector<scope_source>& out,
                     stub_lookup* stubs) {
  std::vector<tab_info> tabs;
  uint64_t row_size = 0;
  json_reader m(js_payload(manifest));
  m.object([&](const std::string& name) {
    if (name == "rowSize") {
      row_size = m.number();
    } else if (name == "tabs") {
      // [名字, 匹配方式, 旧式分片, …, 出版社索引的选项]
      m.array([&] {
        tab_info tab;
        size_t at = 0;
        m.array([&] {
          if (at++ == 0) {
            tab.name = m.string();
          } else if (at == 3 && m.peek() == '[') {
            m.array([&] {  // [首键, 尾键, 分片名]
              size_t field = 0;
              m.array([&] {
                if (field++ == 2) {
                  tab.plain_shards.push_back(m.string());
                } else {
                  m.skip();
                }
              });
            });
          } else if (at == 6 && m.peek() == '{') {
            m.object([&](const std::string& option) {
              if (option == "split") {
                tab.split = m.peek() == 't';
                m.skip();
              } else if (option == "lemmaShard" && m.peek() == '"') {
                tab.lemmas = m.string();
              } else if (option == "ranges") {
                m.array([&] {  // [首键, 尾键, 分片名]
                  size_t field = 0;
                  m.array([&] {
                    if (field++ == 2) {
                      tab.shards.push_back(m.string());
                    } else {
                      m.skip();
                    }
                  });
                });
              } else {
                m.skip();
              }
            });
          } else {
            m.skip();
          }
        });
        tabs.push_back(std::move(tab));
      });
    } else {
      m.skip();
    }
  });
  if (!m.ok() || row_size == 0 || row_size > 1 << 20) return false;

  struct target {
    size_t source;
    uint32_t row;
  };
  std::unordered_multimap<uint32_t, target> wanted;  // 词典的行号 → 要填的行
  struct stub_row {
    uint32_t target = stub_lookup::kNone;  // stub_request::targets 的下标
    uint64_t text = 0;                     // 整条词头（折叠后的哈希）
  };
  ankerl::unordered_dense::map<uint32_t, stub_row> stub_rows;  // 占位命中的行号
  ankerl::unordered_dense::map<std::string, uint32_t> target_of;
  const auto target_id = [&](const std::string& key) {
    const auto [it, fresh] = target_of.try_emplace(key, static_cast<uint32_t>(target_of.size()));
    if (fresh) stubs->request.targets.push_back(key);
    return it->second;
  };
  if (stubs) {
    for (const tab_info& tab : tabs) {
      if (is_headword_tab(tab.name) && !collect_stub_rows(media, tab, *stubs)) return false;
    }
    for (const stub_lookup::hit& h : stubs->hits) stub_rows.try_emplace(h.row);
  }
  for (const tab_info& tab : tabs) {
    const std::optional<scope_kind> kind = kind_of_tab(tab.name);
    const bool plain = tab.shards.empty();
    if (!kind || (plain && tab.plain_shards.empty())) continue;
    auto it = std::find_if(out.begin(), out.end(), [&](const scope_source& s) { return s.kind == *kind; });
    if (it == out.end()) {
      it = out.insert(out.end(), scope_source{});
      it->kind = *kind;
      it->split = plain || tab.split;
    }
    scope_source& source = *it;
    const auto source_at = static_cast<size_t>(it - out.begin());

    // 倒排项是三元组（先后, 行号, 匹配方式位）。位：1 前方、2 后方、4 完全、8 部分、16 通配、
    // 32 字谜、64 只在检索词与整个写法相同时算。只有通配 / 字谜位的是另一套用途，不收。
    struct raw {
      std::string term;
      uint32_t row;
      bool exact_only;
    };
    std::vector<raw> postings;
    std::unordered_map<uint32_t, uint64_t> first_sort;
    std::unordered_map<std::string, std::string> lemma_of;
    if (!tab.lemmas.empty()) {
      const std::string js = media.read(std::string(kMonokakido) + tab.lemmas + ".js");
      json_reader r(js_payload(js));
      r.object([&](const std::string& form) { lemma_of[form] = r.string(); });
      if (!r.ok()) lemma_of.clear();
    }
    const auto add_posting = [&](const std::string& term, uint32_t row, uint64_t sort, bool exact_only) {
      postings.push_back({term, row, exact_only});
      const auto [slot, fresh] = first_sort.try_emplace(row, sort);
      if (!fresh) slot->second = std::min(slot->second, sort);
    };
    for (const std::string& shard : plain ? tab.plain_shards : tab.shards) {
      const std::string js = media.read(std::string(kMonokakido) + shard + ".js");
      json_reader r(js_payload(js));
      r.array([&] {
        size_t field = 0;
        std::string term;
        r.array([&] {
          if (field++ == 0) {
            term = r.string();
          } else if (field == 2 && plain) {
            r.array([&] {
              const auto row = static_cast<uint32_t>(r.number());
              add_posting(term, row, row, false);
            });
          } else if (field == 2) {
            uint64_t triple[3];
            size_t n = 0;
            r.array([&] {
              triple[n] = n == 0 ? r.order_number() : r.number();
              n++;
              if (n < 3) return;
              n = 0;
              if (!(triple[2] & 0xF)) return;
              add_posting(term, static_cast<uint32_t>(triple[1]), triple[0], (triple[2] & 64) != 0);
            });
          } else {
            r.skip();
          }
        });
      });
      if (!r.ok()) return false;
    }

    std::vector<std::pair<uint64_t, uint32_t>> order;
    order.reserve(first_sort.size());
    for (const auto& [row, sort] : first_sort) order.emplace_back(sort, row);
    std::sort(order.begin(), order.end());
    std::unordered_map<uint32_t, uint32_t> number;
    number.reserve(order.size());
    const auto base = static_cast<uint32_t>(source.rows.size());
    source.rows.resize(base + order.size());
    for (uint32_t i = 0; i < order.size(); i++) {
      number.emplace(order[i].second, base + i);
      wanted.emplace(order[i].second, target{source_at, base + i});
    }
    // 变化形（went）查得到原形（go）的行。
    std::unordered_multimap<std::string_view, std::string_view> forms;
    for (const auto& [form, lemma] : lemma_of) {
      if (form != lemma) forms.emplace(lemma, form);
    }
    source.postings.reserve(source.postings.size() + postings.size());
    for (raw& p : postings) {
      const uint32_t row = number.at(p.row);
      const auto [from, to] = forms.equal_range(p.term);
      for (auto f = from; f != to; ++f) source.postings.push_back({std::string(f->second), row, true});
      source.postings.push_back({std::move(p.term), row, p.exact_only});
    }
  }
  // 占位也可能是一条惯用句 / 复合词：整条文字相同，就算它所在的词条，排在词头命中之后。
  constexpr uint64_t kPhraseSort = uint64_t{1} << 63;
  std::vector<std::pair<uint32_t, stub_request::link>> phrases;  // 行号, 对应
  const auto take_phrase = [&](const scope_source& source, uint32_t number, const scope_source::row& row) {
    if (!stubs || (source.kind != scope_kind::idiom && source.kind != scope_kind::compound)) return;
    for (uint32_t i = stubs->find(stub_lookup::hash_of(row.text)); i != stub_lookup::kNone; i = stubs->next[i]) {
      phrases.push_back({number, {i, target_id(row.key)}});
    }
  };

  // 词条键 → 显示的词头；没有锚点的行说了算。
  struct title {
    std::string text;
    bool anchored;
  };
  ankerl::unordered_dense::map<std::string, title> titles;
  const auto take_title = [&](const std::string& key, bool anchored, const std::string& html) {
    const auto it = titles.find(key);
    if (it != titles.end() && (anchored || !it->second.anchored)) return;
    std::string text = row_title(html, anchored);
    // 键里没有这几个字的不是这一条的词头（指向它的别的写法）。
    const std::string fold = text_processor::headword_fold(text);
    if (fold.empty() || text_processor::headword_fold(key).find(fold) == std::string::npos) return;
    titles.insert_or_assign(key, title{std::move(text), anchored});
  };

  // rows-<n>.js：[词条键, 锚点, 显示用 HTML, 附注, 词条锚点]
  std::string shard_js;
  for (const std::string& path : media.list(std::string(kMonokakido) + "rows-")) {
    const std::string_view digits = std::string_view(path).substr(kMonokakido.size() + 5);
    uint32_t shard = 0;
    if (std::from_chars(digits.data(), digits.data() + digits.size(), shard).ec != std::errc{}) continue;
    shard_js = media.read(path);
    json_reader r(js_payload(shard_js));
    uint64_t row = shard * row_size;
    r.array([&] {
      const auto number = static_cast<uint32_t>(row++);
      const auto stub_row = stub_rows.find(number);
      const auto [from, to] = wanted.equal_range(number);
      scope_source::row value;
      size_t field = 0;
      r.array([&] {
        field++;
        if (field > 3 || r.peek() != '"') {
          r.skip();
        } else if (field == 1) {
          value.key = r.string();
        } else if (field == 2) {
          value.anchor = r.string();
        } else {
          const std::string html = r.string();
          take_title(value.key, !value.anchor.empty(), html);
          if (from != to) value.text = plain_text(html);
          if (stub_row != stub_rows.end()) stub_row->second.text = stub_lookup::hash_of(headword_text(html));
        }
      });
      if (stub_row != stub_rows.end() && !value.key.empty()) stub_row->second.target = target_id(value.key);
      for (auto it = from; it != to; ++it) {
        take_phrase(out[it->second.source], number, value);
        out[it->second.source].rows[it->second.row] = value;
      }
    });
    if (!r.ok()) return false;
  }
  scope_source display;
  display.kind = hash::kTitleKind;
  display.split = false;
  for (auto& [key, title] : titles) {
    if (title.text == key) continue;
    display.postings.push_back({key, static_cast<uint32_t>(display.rows.size()), false});
    display.rows.push_back({key, {}, {}, std::move(title.text)});
  }
  out.push_back(std::move(display));
  if (stubs) {
    struct found {
      stub_request::link link;
      uint64_t sort;
    };
    std::vector<found> all;
    all.reserve(stubs->hits.size() + phrases.size());
    for (const stub_lookup::hit& h : stubs->hits) {
      const stub_row& at = stub_rows.at(h.row);
      if (at.target == stub_lookup::kNone || (h.term != 0 && h.term != at.text)) continue;
      all.push_back({{h.key, at.target}, h.sort});
    }
    std::vector<stub_lookup::hit>().swap(stubs->hits);
    for (const auto& [number, link] : phrases) all.push_back({link, kPhraseSort | number});
    std::sort(all.begin(), all.end(), [](const found& a, const found& b) {
      return a.link.key != b.link.key ? a.link.key < b.link.key : a.sort < b.sort;
    });
    std::vector<stub_request::link>& links = stubs->request.links;
    size_t first = 0;  // 当前词在 links 里的开头
    for (const found& f : all) {
      if (!links.empty() && links.back().key != f.link.key) first = links.size();
      if (std::none_of(links.begin() + static_cast<ptrdiff_t>(first), links.end(),
                       [&](const stub_request::link& l) { return l.target == f.link.target; })) {
        links.push_back(f.link);
      }
    }
  }
  return true;
}

// {"scopes":[{"kind":"idiom","split":true,"rows":[[表记,读音,锚点,显示文字],…],"terms":[["检索词",行号,…],…]}]}
bool parse_neutral(std::string_view json, std::vector<scope_source>& out) {
  static constexpr std::pair<std::string_view, scope_kind> kKinds[] = {
      {"idiom", scope_kind::idiom},     {"example", scope_kind::example},   {"kanji", scope_kind::kanji},
      {"collocation", scope_kind::collocation}, {"meaning", scope_kind::meaning}, {"category", scope_kind::category},
      {"fulltext", scope_kind::fulltext}, {"compound", scope_kind::compound},
  };
  json_reader r(json);
  r.object([&](const std::string& top) {
    if (top != "scopes") {
      r.skip();
      return;
    }
    r.array([&] {
      scope_source source;
      bool known = false;
      r.object([&](const std::string& name) {
        if (name == "kind") {
          const std::string kind = r.string();
          for (const auto& [text, value] : kKinds) {
            if (text == kind) {
              source.kind = value;
              known = true;
            }
          }
        } else if (name == "split") {
          source.split = r.peek() == 't';
          r.skip();
        } else if (name == "rows") {
          r.array([&] {
            scope_source::row row;
            std::string* fields[] = {&row.key, &row.reading, &row.anchor, &row.text};
            size_t at = 0;
            r.array([&] {
              if (at < 4) {
                *fields[at++] = r.string();
              } else {
                r.skip();
              }
            });
            source.rows.push_back(std::move(row));
          });
        } else if (name == "terms") {
          r.array([&] {
            std::string term;
            size_t at = 0;
            r.array([&] {
              if (at++ == 0) {
                term = r.string();
              } else {
                source.postings.push_back({term, static_cast<uint32_t>(r.number()), false});
              }
            });
          });
        } else {
          r.skip();
        }
      });
      if (known) out.push_back(std::move(source));
    });
  });
  return r.ok();
}

}  // namespace

bool is_search_query_stub(std::string_view definition) {
  return is_search_stub(definition) && definition.find("data-mk-search-query=") != std::string_view::npos;
}

bool is_search_stub(std::string_view definition) {
  // 占位只有一个空 <div> 和那段脚本；正文远比它长。
  constexpr size_t kMaxStubBytes = 4096;
  if (definition.size() > kMaxStubBytes) return false;
  if (definition.find("<script src=\"monokakido-search.js\"></script></div>") == std::string_view::npos) return false;
  return definition.find("<div data-mk-search-") != std::string_view::npos ||
         definition.find("<div data-mk-dynamic-command=") != std::string_view::npos;
}

void strip_search_button(std::string& definition) {
  constexpr std::string_view kHead =
      "<link rel=\"stylesheet\" href=\"monokakido-search/shortcut.css\"><div class=\"mk-article-search\">";
  constexpr std::string_view kTail = "</a></div>";
  const size_t at = definition.find_first_not_of(" \t\r\n");
  if (at == std::string::npos || !std::string_view(definition).substr(at).starts_with(kHead)) return;
  const size_t end = definition.find(kTail, at);
  if (end != std::string::npos) definition.erase(at, end + kTail.size() - at);
}

namespace {

int build_from(const std::string& dir, std::string_view neutral_json, stub_lookup* stubs) {
  try {
    std::vector<scope_source> sources;
    if (!neutral_json.empty()) {
      if (!parse_neutral(neutral_json, sources)) return -1;
    } else {
      const media_store media(dir);
      const std::string manifest = media.read(std::string(kMonokakido) + "manifest.js");
      if (manifest.empty()) return 0;
      if (!read_monokakido(media, manifest, sources, stubs)) {
        FUSHI_LOGW("search scopes: unreadable index in %s", dir.c_str());
        return -1;
      }
    }
    if (sources.empty()) return 0;
    return hash::search_scopes::build(std::move(sources), dir + "/" + std::string(hash::kSearchScopesFile)) ? 1 : -1;
  } catch (const std::exception& e) {
    FUSHI_LOGW("search scopes: %s", e.what());
    return -1;
  }
}

}  // namespace

int ensure(const std::string& dir, std::string_view neutral_json) {
  hash::search_scopes existing;
  if (hash::search_scopes::open(dir, existing)) return 0;
  return build_from(dir, neutral_json, nullptr);
}

int build(const std::string& dir, stub_request& stubs) {
  stub_lookup lookup(stubs);
  const int built = build_from(dir, {}, &lookup);
  if (built < 0) stubs.links.clear();
  return built;
}

}  // namespace fushi::scope_sources
