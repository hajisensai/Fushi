#include "fushidicts/headword_browser.hpp"
#include "fushidicts/query.hpp"

#include <xxh3.h>

#include <algorithm>
#include <atomic>
#include <deque>
#include <fstream>
#include <iterator>
#include <mutex>
#include <numeric>
#include <unordered_map>
#include <unordered_set>
#include <utility>

#include "hash/appendix_keys.hpp"
#include "hash/dict_index.hpp"
#include "hash/headword_index.hpp"
#include "hash/search_scopes.hpp"
#include "memory/memory.hpp"
#include "text_processor/text_processor.hpp"
#include "util/fs_utf8.hpp"
#include "util/parallel_batch.hpp"
#include "util/redirect_glossary.hpp"
#include "util/scope_sources.hpp"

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


// 去掉 [s] 末尾不完整的 UTF-8 序列（折叠会把它们当 U+FFFD，而原始键在那里可能接着一个
// 完整的字符）。
std::string_view trim_incomplete_utf8_tail(std::string_view s) {
  size_t i = s.size();
  size_t back = 0;
  while (i > 0 && back < 4 && (static_cast<uint8_t>(s[i - 1]) & 0xC0) == 0x80) {
    i--;
    back++;
  }
  if (i == 0) return s;
  const auto lead = static_cast<uint8_t>(s[i - 1]);
  size_t need = 0;
  if (lead >= 0xF0) {
    need = 4;
  } else if (lead >= 0xE0) {
    need = 3;
  } else if (lead >= 0xC0) {
    need = 2;
  } else {
    return s;  // ASCII 或孤立的续字节：没有截断的序列
  }
  return back + 1 < need ? s.substr(0, i - 1) : s;
}

// 去掉 UTF-8 串 [s] 的最后一个码点。
std::string drop_last_codepoint(std::string s) {
  if (s.empty()) return s;
  size_t i = s.size() - 1;
  while (i > 0 && (static_cast<uint8_t>(s[i]) & 0xC0) == 0x80) i--;
  s.resize(i);
  return s;
}

bool has_any_prefix(std::string_view key, std::span<const std::string> prefixes) {
  for (const std::string& p : prefixes) {
    if (!p.empty() && key.starts_with(p)) return true;
  }
  return false;
}

// 隐藏前缀的规范形：去空串、排序、去重（缓存键与匹配都用它）。
std::vector<std::string> normalize_prefixes(std::span<const std::string> prefixes) {
  std::vector<std::string> out;
  for (const std::string& p : prefixes) {
    if (!p.empty()) out.push_back(p);
  }
  std::sort(out.begin(), out.end());
  out.erase(std::unique(out.begin(), out.end()), out.end());
  return out;
}

// 一条检索词对一行的判据。fold 已去掉标点，所以键里括着的几种写法在 fold 里是连着的
// （「ねこ【猫】」→ ねこ猫）；后方一致与通配要知道一种写法到哪里为止，另看原始键。
class matcher {
 public:
  matcher(std::string_view query, HeadwordMatch match) : match_(match) {
    // `*` 从来不是词头的一部分，哪种方式里出现都按通配走；`?` 会随整句问话贴进来（「why?」），
    // 只在选了通配时才算。
    if (match == HeadwordMatch::Pattern || query.find('*') != std::string_view::npos ||
        query.find("＊") != std::string_view::npos) {
      match_ = HeadwordMatch::Pattern;
      for (const std::string& p : split_wildcards(query)) {
        if (p == "*" || p == "?") {
          tokens_.push_back({p[0], {}});
          continue;
        }
        const std::string folded = text_processor::headword_fold(p);
        if (folded.empty()) continue;
        if (folded.size() > needle_.size()) needle_ = folded;
        tokens_.push_back({0, folded});
      }
    } else {
      needle_ = text_processor::headword_fold(query);
    }
  }

  // 没有任何可匹配的内容（空串 / 只有 `*`）。
  bool empty() const {
    if (match_ != HeadwordMatch::Pattern) return needle_.empty();
    return std::all_of(tokens_.begin(), tokens_.end(), [](const token& t) { return t.wildcard == '*'; });
  }

  // 命中集中在一段连续的键里（可以二分定位）：区间里的 fold 都以它开头。空 = 要扫整表。
  std::string_view range_prefix() const {
    if (match_ == HeadwordMatch::Prefix || match_ == HeadwordMatch::Exact) return needle_;
    return {};
  }

  // 只看 fold 的判断；[needs_key] 置真时还要用 [matches_key] 复核原始键。
  bool matches_fold(std::string_view fold, bool& needs_key) const {
    needs_key = false;
    switch (match_) {
      case HeadwordMatch::Prefix:
        return fold.starts_with(needle_);
      case HeadwordMatch::Exact:
        return fold == needle_;
      case HeadwordMatch::Contains:
        return fold.find(needle_) != std::string_view::npos;
      case HeadwordMatch::Suffix:
        if (fold.ends_with(needle_)) return true;
        needs_key = fold.find(needle_) != std::string_view::npos;
        return needs_key;
      case HeadwordMatch::Pattern:
        if (glob(fold)) return true;
        needs_key = needle_.empty() || fold.find(needle_) != std::string_view::npos;
        return needs_key;
    }
    return false;
  }

  bool matches_key(std::string_view key) const {
    bool found = false;
    size_t spellings = 0;
    for_each_spelling(key, [&](std::string_view s) {
      spellings++;
      if (found) return;
      const std::string fold = text_processor::headword_fold(s);
      found = match_ == HeadwordMatch::Suffix ? fold.ends_with(needle_) : glob(fold);
    });
    return found && spellings > 1;
  }

 private:
  struct token {
    char wildcard = 0;  // '*' / '?'；0 = 字面
    std::string literal;
  };

  static size_t sequence_length(uint8_t lead) { return lead < 0xC0 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4; }

  static std::vector<std::string> split_wildcards(std::string_view query) {
    std::vector<std::string> out;
    std::string literal;
    const auto flush = [&] {
      if (!literal.empty()) out.push_back(std::exchange(literal, {}));
    };
    for (size_t i = 0; i < query.size();) {
      const size_t n = std::min(sequence_length(static_cast<uint8_t>(query[i])), query.size() - i);
      const std::string_view c = query.substr(i, n);
      i += n;
      if (c == "*" || c == "＊") {
        flush();
        if (out.empty() || out.back() != "*") out.emplace_back("*");
      } else if (c == "?" || c == "？") {
        flush();
        out.emplace_back("?");
      } else {
        literal.append(c);
      }
    }
    flush();
    return out;
  }

  template <typename Visit>
  static void for_each_spelling(std::string_view key, const Visit& visit) {
    size_t from = 0;
    const auto take = [&](size_t to) {
      if (to > from) visit(key.substr(from, to - from));
    };
    for (size_t i = 0; i < key.size();) {
      const size_t n = std::min(sequence_length(static_cast<uint8_t>(key[i])), key.size() - i);
      const std::string_view c = key.substr(i, n);
      const bool separator = c == "【" || c == "】" || c == "〖" || c == "〗" || c == "［" || c == "］" || c == "[" ||
                             c == "]" || c == "・" || c == "，" || c == "、" || c == "|" || c == "｜";
      if (separator) {
        take(i);
        from = i + n;
      }
      i += n;
    }
    take(key.size());
  }

  // 贪心 + 回到最近一个 `*`：对 token 数与串长的乘积有界，不会指数回溯。
  bool glob(std::string_view text) const {
    size_t t = 0;
    size_t at = 0;
    size_t star = std::string::npos;
    size_t star_at = 0;
    while (true) {
      if (t < tokens_.size()) {
        const token& tok = tokens_[t];
        if (tok.wildcard == '*') {
          star = ++t;
          star_at = at;
          continue;
        }
        if (tok.wildcard == '?' && at < text.size()) {
          at += std::min(sequence_length(static_cast<uint8_t>(text[at])), text.size() - at);
          t++;
          continue;
        }
        if (tok.wildcard == 0 && text.substr(at).starts_with(tok.literal)) {
          at += tok.literal.size();
          t++;
          continue;
        }
      } else if (at == text.size()) {
        return true;
      }
      if (star == std::string::npos || star_at >= text.size()) return false;
      star_at += std::min(sequence_length(static_cast<uint8_t>(text[star_at])), text.size() - star_at);
      at = star_at;
      t = star;
    }
  }

  HeadwordMatch match_;
  std::string needle_;  // Pattern：最长的那段字面，扫表时先筛
  std::vector<token> tokens_;
};

// 取消票据：通道 → 已作废的上界（票据 < 上界即作废）。原子量只增不删，地址稳定。
struct cancel_registry {
  std::mutex mu;
  std::unordered_map<int32_t, std::unique_ptr<std::atomic<uint64_t>>> floors;

  std::atomic<uint64_t>* floor(int32_t channel) {
    std::lock_guard lock(mu);
    auto& slot = floors[channel];
    if (!slot) slot = std::make_unique<std::atomic<uint64_t>>(0);
    return slot.get();
  }
};
cancel_registry& cancels() {
  static cancel_registry* r = new cancel_registry();  // 进程级，不析构（退出期仍可能被调）
  return *r;
}

}  // namespace

uint64_t headword_cancel(int32_t channel) {
  if (channel < 0) return 0;
  return cancels().floor(channel)->fetch_add(1, std::memory_order_acq_rel) + 1;
}

bool HeadwordCancelToken::cancelled() const {
  if (channel < 0) return false;
  return cancels().floor(channel)->load(std::memory_order_acquire) > ticket;
}

// 一份隐藏前缀在某本词典上的结果（按（词典, 规范化前缀表）缓存，见 Loaded::hidden_for）。
struct HeadwordBrowser::HiddenSet {
  std::vector<uint64_t> hidden;    // 每行一位：原始键命中隐藏前缀
  std::vector<uint64_t> promoted;  // 每行一位：顶替被隐藏规范行的代表别名（可见）
  std::unordered_map<uint32_t, uint32_t> rep;  // 被隐藏的规范行 → 代表别名
  std::vector<uint32_t> visible_before;  // 每个块边界之前的可见行数（块数 + 1 项）
  std::vector<uint32_t> hidden_before;   // 每个块边界之前的隐藏行数（块数 + 1 项）

  static bool test(const std::vector<uint64_t>& bits, uint32_t i) {
    return !bits.empty() && ((bits[i >> 6] >> (i & 63)) & 1) != 0;
  }
  static void set(std::vector<uint64_t>& bits, uint32_t i) { bits[i >> 6] |= uint64_t{1} << (i & 63); }
};

struct HeadwordBrowser::Loaded {
  std::string path;
  const hash::dict_index* index = nullptr;
  const ZSTD_DDict_s* zstd_dict = nullptr;
  memory::shared_mapping mapping;
  headword_index table;
  hash::search_scopes scopes;
  bool vertical = false;

  // 最近用过的几份隐藏集（通常一本词典只有一份配置）。
  static constexpr size_t kHiddenCacheSlots = 4;
  mutable std::mutex hidden_mu;
  mutable std::deque<std::pair<std::string, std::shared_ptr<const HiddenSet>>> hidden_cache;

  // 记录头里的表记，以及与它不同的读音（简单词典恒空）。
  void head_at(uint64_t record, std::string& key, std::string& reading) const {
    hash::term_head head;
    if (!hash::read_term_head(index->blobs(), record, head)) return;
    key = head.key;
    if (head.reading != head.key) reading = head.reading;
  }

  std::string key_at(uint64_t record) const {
    hash::term_head head;
    if (!hash::read_term_head(index->blobs(), record, head)) return {};
    return std::string(head.key);
  }

  HeadwordRow make_row(const headword_index::row& r) const {
    HeadwordRow out;
    head_at(r.first_record, out.key, out.reading);
    out.title = scopes.title_of(out.key);
    out.rank = r.rank;
    out.canonical_rank = r.alias() ? r.canonical_rank : headword_index::kNoRank;
    out.record_count = static_cast<uint16_t>(std::min<uint32_t>(r.record_count, 0xFFFF));
    out.flags = r.flags;
    return out;
  }

  // [prefixes] 已规范化。只对主表生效的前缀（不以 `:` 开头）为空时返回 nullptr（不隐藏）。
  std::shared_ptr<const HiddenSet> hidden_for(const std::vector<std::string>& prefixes) const;
  std::shared_ptr<const HiddenSet> build_hidden(const std::vector<std::string>& prefixes) const;
};

std::shared_ptr<const HeadwordBrowser::HiddenSet> HeadwordBrowser::Loaded::hidden_for(
    const std::vector<std::string>& prefixes) const {
  std::vector<std::string> main;
  for (const std::string& p : prefixes) {
    if (!p.starts_with(':')) main.push_back(p);  // 主表里没有 `:` 开头的键
  }
  if (main.empty()) return nullptr;
  std::string cache_key;
  for (const std::string& p : main) {
    cache_key.append(std::to_string(p.size())).push_back(':');
    cache_key.append(p);
  }
  {
    std::lock_guard lock(hidden_mu);
    for (auto it = hidden_cache.begin(); it != hidden_cache.end(); ++it) {
      if (it->first == cache_key) {
        auto hit = *it;
        hidden_cache.erase(it);
        hidden_cache.push_front(hit);
        return hit.second;
      }
    }
  }
  // 在锁外建（大词典要几百毫秒）；并发重复建只是多做一次，结果相同。
  std::shared_ptr<const HiddenSet> built = build_hidden(main);
  std::lock_guard lock(hidden_mu);
  hidden_cache.emplace_front(cache_key, built);
  while (hidden_cache.size() > kHiddenCacheSlots) hidden_cache.pop_back();
  return built;
}

std::shared_ptr<const HeadwordBrowser::HiddenSet> HeadwordBrowser::Loaded::build_hidden(
    const std::vector<std::string>& prefixes) const {
  const headword_index& t = table;
  const uint32_t n = t.main_count();
  const uint32_t blocks = (n + headword_index::kBlockRows - 1) / headword_index::kBlockRows;
  auto set = std::make_shared<HiddenSet>();
  set->hidden.assign((static_cast<size_t>(n) + 63) / 64, 0);
  std::vector<uint32_t> hidden_canonical_in_block(blocks, 0);  // 被隐藏的非别名行
  std::vector<uint32_t> hidden_in_block(blocks, 0);
  bool any_hidden_canonical = false;

  // 1) 每个前缀只扫可能命中的 fold 区间，逐行读原始键比字节前缀。
  //    区间：原始键以 p 开头 ⇒ 它的 fold 以 fold(p) 去掉最后一个码点开头（折叠的 NFC 组合、
  //    韩文字母拼合、浊点只会改动 p 的最后一个字符；p 末尾不完整的 UTF-8 先截掉）。p 全是
  //    标点（fold 退回）时没有这样的界，扫整表。
  for (const std::string& p : prefixes) {
    bool fell_back = false;
    const std::string_view trimmed = trim_incomplete_utf8_tail(p);
    const std::string bound =
        trimmed.empty() ? std::string() : drop_last_codepoint(text_processor::headword_fold(trimmed, &fell_back));
    // 带编号写法的键按去掉编号的词头排，前缀界不住它们。
    const bool whole = trimmed.empty() || fell_back || bound.empty() || hash::index_fold_drops_prefix(p);
    headword_index::cursor c = t.seek(whole ? 0 : t.lower_bound(bound));
    headword_index::row r;
    while (c.next(r)) {
      if (!whole && !std::string_view(r.fold).starts_with(bound)) break;
      if (HiddenSet::test(set->hidden, r.rank)) continue;
      hash::term_head head;
      if (!hash::read_term_head(index->blobs(), r.first_record, head)) continue;
      if (!head.key.starts_with(p)) continue;
      HiddenSet::set(set->hidden, r.rank);
      const uint32_t b = r.rank / headword_index::kBlockRows;
      hidden_in_block[b]++;
      if (!r.alias()) {
        hidden_canonical_in_block[b]++;
        any_hidden_canonical = true;
      }
    }
  }

  // 2) 规范行被隐藏、自己没被隐藏的别名：选首条记录最早的那个当代表，顶替规范行。
  //    要找到指向被隐藏行的别名只能整表扫一遍（只解码索引、不读记录）；没有被隐藏的
  //    规范行时跳过。
  std::vector<uint32_t> promoted_in_block(blocks, 0);
  if (any_hidden_canonical) {
    std::unordered_map<uint32_t, std::pair<uint64_t, uint32_t>> best;  // 规范行 → (首条记录, rank)
    headword_index::cursor c = t.seek(0);
    headword_index::row r;
    while (c.next(r)) {
      if (!r.alias() || HiddenSet::test(set->hidden, r.rank)) continue;
      if (!HiddenSet::test(set->hidden, r.canonical_rank)) continue;
      auto [it, inserted] = best.try_emplace(r.canonical_rank, r.first_record, r.rank);
      if (!inserted && r.first_record < it->second.first) it->second = {r.first_record, r.rank};
    }
    if (!best.empty()) {
      set->promoted.assign(set->hidden.size(), 0);
      set->rep.reserve(best.size());
      for (const auto& [canonical, chosen] : best) {
        set->rep.emplace(canonical, chosen.second);
        HiddenSet::set(set->promoted, chosen.second);
        promoted_in_block[chosen.second / headword_index::kBlockRows]++;
      }
    }
  }

  // 3) 块边界计数：可见 = 原有非别名 − 被隐藏的非别名 + 代表别名。
  set->visible_before.resize(blocks + 1);
  set->hidden_before.resize(blocks + 1);
  uint32_t hidden_acc = 0;
  uint32_t delta_acc = 0;  // 被隐藏的非别名 − 代表别名，累计
  int64_t promoted_acc = 0;
  for (uint32_t b = 0; b <= blocks; b++) {
    const uint32_t base = t.visible_before(std::min(n, b * headword_index::kBlockRows));
    set->visible_before[b] = static_cast<uint32_t>(static_cast<int64_t>(base) - delta_acc + promoted_acc);
    set->hidden_before[b] = hidden_acc;
    if (b < blocks) {
      hidden_acc += hidden_in_block[b];
      delta_acc += hidden_canonical_in_block[b];
      promoted_acc += promoted_in_block[b];
    }
  }
  return set;
}

// 一本词典在一份隐藏配置下的「可见行」视图。没有隐藏配置时就是原表（可见 = 非别名）。
class HeadwordBrowser::View {
 public:
  View(const Loaded& l, std::shared_ptr<const HiddenSet> h) : l_(l), t_(l.table), h_(std::move(h)) {}

  const headword_index& table() const { return t_; }

  bool hidden(uint32_t rank) const { return h_ && HiddenSet::test(h_->hidden, rank); }

  bool visible(const headword_index::row& r) const {
    if (!h_) return !r.alias();
    if (HiddenSet::test(h_->hidden, r.rank)) return false;
    return !r.alias() || HiddenSet::test(h_->promoted, r.rank);
  }

  // 这一行在检索结果里落到的可见行；kNoRank = 不出现（行本身被隐藏）。
  uint32_t target(const headword_index::row& r) const {
    if (hidden(r.rank)) return headword_index::kNoRank;
    if (!r.alias()) return r.rank;
    if (!hidden(r.canonical_rank)) return r.canonical_rank;
    const auto it = h_->rep.find(r.canonical_rank);
    return it == h_->rep.end() ? headword_index::kNoRank : it->second;
  }

  // 出给调用方的行：在这份视图里顶替规范行的代表别名按非别名出（清别名位、无规范行），
  // 规范行被隐藏的普通别名指向代表别名。
  HeadwordRow make_row(const headword_index::row& r) const {
    HeadwordRow out = l_.make_row(r);
    if (!r.alias() || !h_) return out;
    const uint32_t to = target(r);
    if (to == r.rank) {
      out.flags = static_cast<uint8_t>(out.flags & ~headword_index::kFlagAlias);
      out.canonical_rank = headword_index::kNoRank;
    } else if (to != headword_index::kNoRank) {
      out.canonical_rank = to;
    }
    return out;
  }

  uint32_t blocks() const { return (t_.main_count() + headword_index::kBlockRows - 1) / headword_index::kBlockRows; }

  // 块 [b] 开头之前的可见行数（b ∈ [0, blocks]）。
  uint32_t block_visible_before(uint32_t b) const {
    if (h_) return h_->visible_before[b];
    return t_.visible_before(std::min(t_.main_count(), b * headword_index::kBlockRows));
  }

  bool block_has_visible(uint32_t b) const { return block_visible_before(b + 1) > block_visible_before(b); }

  bool block_all_hidden(uint32_t b) const {
    if (!h_) return false;
    const uint32_t rows = std::min(t_.main_count() - b * headword_index::kBlockRows, headword_index::kBlockRows);
    return h_->hidden_before[b + 1] - h_->hidden_before[b] == rows;
  }

  // [0, rank) 里的可见行数。
  uint32_t visible_before(uint32_t rank) const {
    rank = std::min(rank, t_.main_count());
    const uint32_t b = rank / headword_index::kBlockRows;
    uint32_t v = block_visible_before(b);
    if (b >= blocks()) return v;
    headword_index::cursor c = t_.seek(b * headword_index::kBlockRows);
    headword_index::row r;
    while (c.rank() < rank && c.next(r)) {
      if (visible(r)) v++;
    }
    return v;
  }

  uint32_t total_visible() const { return block_visible_before(blocks()); }

  // 第 [nth] 个（从 0 数）可见行的 rank；越界返回 main_count。
  uint32_t nth_visible(uint32_t nth) const {
    if (nth >= total_visible()) return t_.main_count();
    // 最后一个 block_visible_before(b) <= nth 的块。
    uint32_t lo = 0;
    uint32_t hi = blocks();
    while (hi - lo > 1) {
      const uint32_t mid = lo + (hi - lo) / 2;
      if (block_visible_before(mid) <= nth) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    uint32_t seen = block_visible_before(lo);
    headword_index::cursor c = t_.seek(lo * headword_index::kBlockRows);
    headword_index::row r;
    while (c.next(r)) {
      if (!visible(r)) continue;
      if (seen == nth) return r.rank;
      seen++;
    }
    return t_.main_count();
  }

  // 从 [rank] 起顺序取 [want] 个可见行；整块没有可见行的块直接跳过。
  std::vector<headword_index::row> visible_from(uint32_t rank, uint32_t want) const {
    std::vector<headword_index::row> out;
    const uint32_t n = t_.main_count();
    while (out.size() < want && rank < n) {
      const uint32_t b = rank / headword_index::kBlockRows;
      if (!block_has_visible(b)) {
        rank = (b + 1) * headword_index::kBlockRows;
        continue;
      }
      headword_index::cursor c = t_.seek(rank);
      headword_index::row r;
      const uint32_t stop = std::min(n, (b + 1) * headword_index::kBlockRows);
      while (out.size() < want && c.rank() < stop && c.next(r)) {
        if (visible(r)) out.push_back(r);
      }
      rank = stop;
    }
    return out;
  }

 private:
  const Loaded& l_;
  const headword_index& t_;
  std::shared_ptr<const HiddenSet> h_;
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
  hash::search_scopes::open(*ref.path, loaded->scopes);
  std::error_code ec;
  loaded->vertical = std::filesystem::exists(fushi::fs_path(*ref.path + "/" + std::string(kVerticalFlagFile)), ec);
  cache_->loaded.emplace(ref.index, loaded);
  return loaded;
}

uint32_t HeadwordBrowser::traits(const std::string& dict) const {
  const std::shared_ptr<const Loaded> l = load(dict);
  return l ? l->scopes.kinds() | (l->vertical ? kTraitVertical : 0) : 0;
}

std::vector<HeadwordGroup> HeadwordBrowser::search_scope(std::string_view query, HeadwordMatch match, uint32_t scope,
                                                         std::span<const std::string> dicts, uint32_t rows_per_dict,
                                                         const HeadwordCancelToken* cancel, bool* cancelled) const {
  using hash::search_scopes;
  std::vector<HeadwordGroup> groups;
  if (cancelled) *cancelled = false;
  if (scope == 0 || scope > hash::kMaxScopeKind) return groups;
  const auto kind = static_cast<hash::scope_kind>(scope);
  // 倒排表的检索词是整句里各处起头的片段，通配在这里没有另外的意思：按去掉 `*` `?` 的字面走部分一致。
  std::string literal(query);
  search_scopes::match how = search_scopes::match::prefix;
  const bool wildcard = query.find('*') != std::string_view::npos || query.find("＊") != std::string_view::npos;
  if (match == HeadwordMatch::Pattern || wildcard) {
    for (const std::string_view mark : {"*", "?", "＊", "？"}) {
      for (size_t at = 0; (at = literal.find(mark, at)) != std::string::npos;) literal.replace(at, mark.size(), " ");
    }
    how = search_scopes::match::contains;
  } else if (match != HeadwordMatch::Prefix) {
    how = match == HeadwordMatch::Exact    ? search_scopes::match::exact
          : match == HeadwordMatch::Suffix ? search_scopes::match::suffix
                                           : search_scopes::match::contains;
  }
  std::atomic<bool> stopped{false};
  std::vector<std::optional<HeadwordGroup>> found(dicts.size());
  fushi::parallel_batch::run(dicts.size(), fushi::parallel_batch::workers(), [&](unsigned, size_t d) {
    if (cancel && cancel->cancelled()) stopped = true;
    if (stopped) return;
    const std::shared_ptr<const Loaded> l = load(dicts[d]);
    if (!l) return;
    const std::vector<uint32_t> rows = l->scopes.search(kind, literal, how);
    if (rows.empty()) return;
    HeadwordGroup group;
    group.dict_name = dicts[d];
    group.total = static_cast<uint32_t>(rows.size());
    for (size_t i = 0; i < rows.size() && group.rows.size() < rows_per_dict; i++) {
      hash::scope_source::row source;
      if (!l->scopes.read(kind, rows[i], source)) continue;
      HeadwordRow row;
      row.rank = locate(dicts[d], source.key, {}, source.reading).value_or(headword_index::kNoRank);
      row.record_count = 1;
      row.title = l->scopes.title_of(source.key);
      row.key = std::move(source.key);
      row.reading = std::move(source.reading);
      row.text = std::move(source.text);
      row.anchor = std::move(source.anchor);
      group.rows.push_back(std::move(row));
    }
    found[d] = std::move(group);
  });
  if (cancelled) *cancelled = stopped;
  for (std::optional<HeadwordGroup>& group : found) {
    if (group) groups.push_back(std::move(*group));
  }
  return groups;
}

HeadwordIndexState HeadwordBrowser::state(const std::string& dict) const {
  DictionaryQuery::TermDictRef ref;
  if (!query_.term_dict_ref(dict, ref)) return HeadwordIndexState::Unsupported;
  if (load(dict)) return HeadwordIndexState::Ready;
  // 频率 / 音调这类没有词条的词典永远不会有索引，不能报成「还没建好」。
  return headword_index::layout_of(*ref.index) == headword_index::layout::none ? HeadwordIndexState::Unsupported
                                                                               : HeadwordIndexState::Missing;
}

std::vector<HeadwordGroup> HeadwordBrowser::search(std::string_view query, HeadwordMatch match,
                                                   std::span<const std::string> dicts, uint32_t rows_per_dict,
                                                   std::span<const std::vector<std::string>> hidden,
                                                   const HeadwordCancelToken* cancel, bool* cancelled) const {
  std::vector<HeadwordGroup> groups;
  if (cancelled) *cancelled = false;
  std::atomic<bool> stopped{false};
  const auto stop = [&]() {
    if (cancel && cancel->cancelled()) stopped = true;
    return stopped.load();
  };
  const matcher m(query, match);
  if (m.empty()) return groups;
  const std::string_view range = m.range_prefix();
  // 各本互不相干，结果按 [dicts] 的次序收。扫整张键表的方式（后方 / 部分 / 通配）几十本一起查
  // 要一两秒，分给几个线程；有序区间本来就是毫秒级，不值得开线程。
  std::vector<std::optional<HeadwordGroup>> found(dicts.size());
  const unsigned workers = range.empty() ? fushi::parallel_batch::workers() : 1;
  fushi::parallel_batch::run(dicts.size(), workers, [&](unsigned, size_t d) {
    if (stop()) return;
    const std::string& dict = dicts[d];
    const std::shared_ptr<const Loaded> l = load(dict);
    if (!l) return;
    const View view(*l, d < hidden.size() ? l->hidden_for(normalize_prefixes(hidden[d])) : nullptr);
    const headword_index& t = l->table;

    // 区间内最多数 kHeadwordCountCap 个未隐藏的行：每行记下它落到的可见行。整块被隐藏的
    // 块直接跳过（大辞林「m」开头的 81 万行几乎全是资源内部键）。
    struct hit {
      uint32_t target;
      uint32_t rank;
      uint64_t first_record;
    };
    std::vector<hit> hits;
    bool capped = false;
    bool halted = false;
    {
      uint32_t rank = range.empty() ? 0 : t.lower_bound(range);
      bool done = false;
      while (!done && rank < t.main_count()) {
        const uint32_t b = rank / headword_index::kBlockRows;
        const uint32_t block_end = std::min(t.main_count(), (b + 1) * headword_index::kBlockRows);
        if (stop()) {
          halted = true;
          break;
        }
        if (view.block_all_hidden(b)) {
          // 只看块首行判断区间是否已过（同一块内 fold 单调）。
          headword_index::row r;
          if (!range.empty() && (!t.read(rank, r) || !std::string_view(r.fold).starts_with(range))) break;
          rank = block_end;
          continue;
        }
        headword_index::cursor c = t.seek(rank);
        headword_index::row r;
        while (c.rank() < block_end && c.next(r)) {
          bool needs_key = false;
          if (!m.matches_fold(r.fold, needs_key)) {
            if (range.empty()) continue;
            done = true;  // 有序区间：第一个不合的就是区间尾
            break;
          }
          const uint32_t target = view.target(r);
          if (target == headword_index::kNoRank) continue;
          if (needs_key && !m.matches_key(l->key_at(r.first_record))) continue;
          if (hits.size() == kHeadwordCountCap) {
            capped = true;
            done = true;
            break;
          }
          hits.push_back({target, r.rank, r.first_record});
        }
        rank = block_end;
      }
    }
    if (halted || hits.empty()) return;

    // 落到的可见行本身也在区间里的，别名命中直接丢掉（可见行按自己的位置出现，不带「← 别名」）；
    // 只经别名命中的，可见行出现在第一个命中它的别名的位置，带来源键。同一可见行只出一次。
    std::unordered_set<uint32_t> direct;
    for (const hit& h : hits) {
      if (h.target == h.rank) direct.insert(h.rank);
    }
    struct candidate {
      uint32_t target;
      uint64_t via_record;  // 经别名命中时的别名首条记录
      bool via;
    };
    std::vector<candidate> distinct;
    std::unordered_set<uint32_t> seen;
    for (const hit& h : hits) {
      const bool via = h.target != h.rank;
      if (via && direct.contains(h.target)) continue;
      if (!seen.insert(h.target).second) continue;
      distinct.push_back({h.target, via ? h.first_record : 0, via});
    }

    HeadwordGroup group;
    group.dict_name = dict;
    group.total = static_cast<uint32_t>(distinct.size());
    group.total_capped = capped;
    // 完全一致：原始键与查询词逐字节相等的排前（经别名命中的看别名键）。
    std::vector<HeadwordRow> rows;
    const size_t want =
        match == HeadwordMatch::Exact ? distinct.size() : std::min<size_t>(distinct.size(), rows_per_dict);
    rows.reserve(want);
    for (size_t i = 0; i < want; i++) {
      headword_index::row r;
      if (!t.read(distinct[i].target, r)) continue;
      HeadwordRow row = view.make_row(r);
      // 按表记命中的（检索「食べ」→ 食べる【たべる】）是同一条目自己的另一行，不算经别名。
      if (distinct[i].via && distinct[i].via_record != r.first_record) {
        row.via_alias = l->key_at(distinct[i].via_record);
      }
      rows.push_back(std::move(row));
    }
    if (match == HeadwordMatch::Exact) {
      std::stable_partition(rows.begin(), rows.end(), [&](const HeadwordRow& row) {
        return (row.via_alias.empty() ? row.key : row.via_alias) == query;
      });
      if (rows.size() > rows_per_dict) rows.resize(rows_per_dict);
    }
    group.rows = std::move(rows);
    found[d] = std::move(group);
  });
  if (cancelled) *cancelled = stopped;
  for (std::optional<HeadwordGroup>& group : found) {
    if (group) groups.push_back(std::move(*group));
  }
  return groups;
}

std::vector<HeadwordRow> HeadwordBrowser::window(const std::string& dict, uint32_t center_rank, uint32_t before,
                                                 uint32_t after, HeadwordHiddenPrefixes hidden) const {
  std::vector<HeadwordRow> out;
  const std::shared_ptr<const Loaded> l = load(dict);
  if (!l) return out;
  const View view(*l, l->hidden_for(normalize_prefixes(hidden)));
  before = std::min(before, kMaxWindowSide);
  after = std::min(after, kMaxWindowSide);
  // center = rank >= center_rank 的第一个可见行，它的序号就是它之前的可见行数。
  const uint32_t center = view.visible_before(center_rank);
  const uint32_t total = view.total_visible();
  const uint32_t first = center > before ? center - before : 0;
  const uint32_t last = static_cast<uint32_t>(std::min<uint64_t>(total, uint64_t{center} + after + 1));
  if (first >= last) return out;
  for (const headword_index::row& r : view.visible_from(view.nth_visible(first), last - first)) {
    out.push_back(view.make_row(r));
  }
  return out;
}

std::optional<uint32_t> HeadwordBrowser::locate(const std::string& dict, std::string_view key,
                                                HeadwordHiddenPrefixes hidden, std::string_view reading) const {
  const std::shared_ptr<const Loaded> l = load(dict);
  if (!l || key.empty()) return std::nullopt;
  const headword_index& t = l->table;
  const std::string folded = hash::index_fold(reading.empty() ? key : reading);
  headword_index::cursor c = t.seek(t.lower_bound(folded));
  headword_index::row r;
  while (c.next(r) && r.fold == folded) {
    std::string row_key;
    std::string row_reading;
    l->head_at(r.first_record, row_key, row_reading);
    if (row_key != key || (!reading.empty() && row_reading != reading)) continue;
    const View view(*l, l->hidden_for(normalize_prefixes(hidden)));
    const uint32_t target = view.target(r);
    return target == headword_index::kNoRank ? r.rank : target;
  }
  return std::nullopt;
}

std::vector<HeadwordSection> HeadwordBrowser::sections(const std::string& dict, HeadwordHiddenPrefixes hidden) const {
  std::vector<HeadwordSection> out;
  const std::shared_ptr<const Loaded> l = load(dict);
  if (!l) return out;
  const headword_index& t = l->table;
  const View view(*l, l->hidden_for(normalize_prefixes(hidden)));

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
    const uint32_t before = view.visible_before(s.start);
    const uint32_t visible = view.visible_before(s.end) - before;
    if (visible == 0) continue;
    out.push_back({s.label, view.nth_visible(before), visible});
  }
  return out;
}

std::vector<SpecialKeyGroup> HeadwordBrowser::special_keys(const std::string& dict,
                                                           HeadwordHiddenPrefixes hidden) const {
  std::vector<SpecialKeyGroup> out;
  const std::shared_ptr<const Loaded> l = load(dict);
  if (!l) return out;
  // 特殊键表按原始键字节序；组名是原始键的前缀，但「a (2/2)」与「a-b」这类交错不保证
  // 同组相邻，所以按组名归并。
  std::unordered_map<std::string, size_t> by_name;
  std::vector<uint64_t> first_of;  // 每组最早的首条记录
  l->table.for_each_special([&](uint64_t first, uint32_t count) {
    const std::string key = l->key_at(first);
    if (key.empty() || has_any_prefix(key, hidden)) return;
    const hash::appendix::parts parts = hash::appendix::split(key);
    auto [it, inserted] = by_name.try_emplace(std::string(parts.name), out.size());
    if (inserted) {
      out.push_back({std::string(parts.name), {}, hash::appendix::is_contents(parts.name)});
      first_of.push_back(first);
    }
    first_of[it->second] = std::min(first_of[it->second], first);
    out[it->second].pages.push_back(
        {key, parts.page, parts.page_count, static_cast<uint16_t>(std::min<uint32_t>(count, 0xFFFF))});
  });
  for (SpecialKeyGroup& g : out) {
    std::stable_sort(g.pages.begin(), g.pages.end(), [](const SpecialKeyPage& a, const SpecialKeyPage& b) {
      return a.page != b.page ? a.page < b.page : a.key < b.key;
    });
  }
  // 目录在前；其余按词典文件里的先后——转换工具按原书目录写的就是原书的次序。
  std::vector<size_t> order(out.size());
  std::iota(order.begin(), order.end(), size_t{0});
  std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) {
    return out[a].contents != out[b].contents ? out[a].contents : first_of[a] < first_of[b];
  });
  std::vector<SpecialKeyGroup> sorted;
  sorted.reserve(out.size());
  for (const size_t i : order) sorted.push_back(std::move(out[i]));
  return sorted;
}

std::optional<std::string> HeadwordBrowser::description(const std::string& dict) const {
  DictionaryQuery::TermDictRef ref;
  if (!query_.term_dict_ref(dict, ref)) return std::nullopt;
  std::ifstream in(fushi::fs_path(*ref.path + "/" + std::string(kDescriptionFile)), std::ios::binary);
  if (!in) return std::nullopt;
  return std::string(std::istreambuf_iterator<char>(in), {});
}

std::vector<std::string> HeadwordBrowser::records(const std::string& dict, std::string_view key,
                                                  std::string_view reading) const {
  const std::shared_ptr<const Loaded> l = load(dict);
  if (!l || key.empty()) return {};
  const hash::dict_index& index = *l->index;
  const auto read = [&](std::string_view k, std::string_view want_reading) {
    std::vector<std::string> out;
    const std::optional<hash::location> loc = index.locate(XXH3_64bits(k.data(), k.size()), k);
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
      // 带读音的词典按读音也索引了一份：「せいぶつ」的位置下是 生物 的记录，那不是这个键的条目。
      if (head.reading_len > 0 && (head.key != k || (!want_reading.empty() && head.reading != want_reading))) continue;
      const memory::blob_span glossary = index.blobs().view(head.glossary_offset, head.glossary_size);
      if (glossary.size < head.glossary_size) continue;
      out.push_back(DictionaryQuery::decompress_glossary(glossary.data, glossary.size, l->zstd_dict));
    }
    return out;
  };
  std::vector<std::string> out = read(key, reading);
  // 整个条目只是「去查另一个词头」：给目标的内容（与列表里它是目标的别名一致）。只跟一步。
  std::string target;
  for (const std::string& glossary : out) {
    if (glossary.size() > fushi::redirect_glossary::kMaxRawBytes) return out;
    const auto to = fushi::redirect_glossary::parse(glossary);
    if (!to || to->empty()) return out;
    if (target.empty()) target = to->front().form_of;
  }
  if (target.empty() || target == key) return out;
  std::vector<std::string> resolved = read(target, {});
  return resolved.empty() ? out : resolved;
}

int ensure_headword_index(const std::string& dir) {
  hash::dict_index index;
  if (!index.open(dir)) return -1;
  const headword_index::layout layout = headword_index::layout_of(index);
  if (layout == headword_index::layout::none) return 2;
  // 同一轮存量维护顺带补记 MDX 键比较规则（StripKey 查词要用 headwords.index，两者同属「简单
  // 词典」、同一时机补）。sidecar 已有时只读一个小文件就返回。
  const auto ensure_key_rules = [&] {
    if (layout != headword_index::layout::keys) return;
    ensure_mdx_key_rules(dir);
    (void)fushi::scope_sources::ensure(dir);
  };
  {
    memory::shared_mapping mapping;
    headword_index existing;
    if (headword_index::open(dir, index, mapping, existing)) {
      ensure_key_rules();
      return 0;
    }
  }
  switch (headword_index::build(index, hash::dict_file(dir, hash::kHeadwordIndexFile))) {
    case headword_index::build_result::built:
      ensure_key_rules();
      return 1;
    case headword_index::build_result::unsupported:
      return 2;
    case headword_index::build_result::failed:
      break;
  }
  return -1;
}
