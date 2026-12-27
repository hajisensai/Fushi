#pragma once
#include <algorithm>
#include <charconv>
#include <cstdint>
#include <string>
#include <string_view>

// 翻阅的「付録」：哪些键是附录页（凡例、索引、活用表、序文……）而不是词条，spec
// docs/specs/2026-12-10-mdx-browse-mode.md §4.5。只看键名的通用写法，不认任何一本词典 / 任何
// 一家转换工具的私有命名。判据只在这里写一次：headwords.index 构建时用它分流，读取端只读结果。
namespace hash::appendix {

// 键 = 名字 + 可选页码后缀 ` (n/m)`（ASCII 数字）；没有后缀时 page = page_count = 0。
// 开头的 `:`（MDict 的特殊键约定）不算名字的一部分。
struct parts {
  std::string_view name;
  uint32_t page = 0;
  uint32_t page_count = 0;
};

inline parts split(std::string_view key) {
  const std::string_view body = key.starts_with(':') ? key.substr(1) : key;
  const parts whole{body};
  if (!body.ends_with(')')) return whole;
  const size_t open = body.rfind(" (");
  if (open == std::string_view::npos) return whole;
  const std::string_view inner = body.substr(open + 2, body.size() - open - 3);
  const size_t slash = inner.find('/');
  if (slash == std::string_view::npos) return whole;
  const auto number = [](std::string_view d, uint32_t& out) {
    const auto [end, ec] = std::from_chars(d.data(), d.data() + d.size(), out);
    return !d.empty() && ec == std::errc{} && end == d.data() + d.size();
  };
  parts out{body.substr(0, open)};
  if (!number(inner.substr(0, slash), out.page) || !number(inner.substr(slash + 1), out.page_count)) return whole;
  return out;
}

// `名字:编号:…` 这类内部编号（至少两个 `:`，没有空白），不是给人看的词头。
inline bool is_internal_id(std::string_view key) {
  return !key.starts_with(':') && std::count(key.begin(), key.end(), ':') >= 2 &&
         key.find_first_of(" \t") == std::string_view::npos;
}

// `XYZ:99:…`：开头就是「大写代号:数字:」的内部编号。没有附录指过去的页（目录、单独的图表）也
// 是这种键，不靠链接就能认出来。
// `XYZ3.J: Contents`（代号带点、冒号后有空格）是同一批页的另一个名字。
inline bool is_book_id(std::string_view key) {
  const size_t name = key.find(':');
  if (name != std::string_view::npos && name >= 3 && key.substr(name).starts_with(": ") && key[0] >= 'A' &&
      key[0] <= 'Z') {
    const std::string_view code = key.substr(0, name);
    const size_t dot = code.find('.');
    if (dot != std::string_view::npos && dot > 0 && dot + 1 < code.size() &&
        code.find_first_not_of("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.") == std::string_view::npos) {
      return true;
    }
  }
  if (name == std::string_view::npos || name < 3) return false;
  const size_t number = key.find(':', name + 1);
  if (number == std::string_view::npos || number == name + 1) return false;
  return key.substr(0, name).find_first_not_of("ABCDEFGHIJKLMNOPQRSTUVWXYZ") == std::string_view::npos &&
         key.substr(name + 1, number - name - 1).find_first_not_of("0123456789") == std::string_view::npos;
}

// 纯编号：`435`、`SSKW0180030`、`SSKW0180030-0010`（大写代号可有可无 + 数字，可再接 `-数字`）。
// 单看一个键说明不了什么（`10` 也可能就是词头），调用方要看整本词典是不是都拿编号当键。
inline bool is_serial_code(std::string_view key) {
  const size_t digits = key.find_first_not_of("ABCDEFGHIJKLMNOPQRSTUVWXYZ");
  if (digits == std::string_view::npos || digits == 1) return false;
  bool number = false;
  for (const char c : key.substr(digits)) {
    if (c >= '0' && c <= '9') {
      number = true;
    } else if (c == '-' && number) {
      number = false;
    } else {
      return false;
    }
  }
  return number;
}

// 全是汉字时的字数，否则 0。
inline size_t han_length(std::string_view key) {
  size_t n = 0;
  for (size_t i = 0; i < key.size(); n++) {
    const auto at = [&](size_t j) { return static_cast<uint32_t>(static_cast<unsigned char>(key[j])); };
    const uint32_t lead = at(i);
    const size_t len = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : 0;
    if (len == 0 || i + len > key.size()) return 0;
    uint32_t cp = lead & (len == 4 ? 0x07u : 0x0Fu);
    for (size_t j = 1; j < len; j++) cp = (cp << 6) | (at(i + j) & 0x3Fu);
    if (!(cp == 0x3005 || (cp >= 0x3400 && cp <= 0x9FFF) || (cp >= 0xF900 && cp <= 0xFAFF) || cp >= 0x20000)) return 0;
    i += len;
  }
  return n;
}

enum class kind : uint8_t {
  none,
  // 只可能是附录：`:` 开头（仅 MDX 等简单词典），或名字带「（付録）」「（目次）」标记。不进词条列表。
  marked,
  // 光是「凡例」「索引」这类书籍前后件的名字。它也可能就是一个普通词头，所以调用方要另看
  // 内容（见 headword_index 构建），列进付録的同时仍留在词条列表里。
  bare,
};

// [colon_marks]：`:` 开头算附录。那是 MDict 的约定；带读音的词典里 `:3` 就是一个词头。
inline kind classify(std::string_view key, bool colon_marks) {
  if (colon_marks && key.starts_with(':')) return kind::marked;
  const std::string_view name = split(key).name;
  for (const std::string_view tail : {"（付録）", "（附録）", "（附录）"}) {
    if (name.size() > tail.size() && name.ends_with(tail)) return kind::marked;
  }
  for (const std::string_view toc : {"付録（目次）", "附録（目次）", "附录（目录）"}) {
    if (name == toc) return kind::marked;
  }
  for (const std::string_view word :
       {"付録", "附録", "附录", "凡例", "目次", "総目次", "目录", "总目录", "索引", "総索引", "总索引", "五十音索引",
        "音訓索引", "部首索引", "総画索引", "はじめに", "まえがき", "あとがき", "序文", "前言", "后记", "後記"}) {
    if (name == word) return kind::bare;
  }
  // 「中国簡体字表 凡例」「○○の辞典 索引」「分類からさがす見出し語一覧」。
  for (const std::string_view tail : {" 凡例", " 索引", "　凡例", "　索引", "見出し語一覧"}) {
    if (name.size() > tail.size() && name.ends_with(tail)) return kind::bare;
  }
  return kind::none;
}

// 这一页是不是附录的目录（列着其余附录的那一页）：翻阅把它排在最前。
inline bool is_contents(std::string_view name) {
  for (const std::string_view toc : {"付録（目次）", "附録（目次）", "附录（目录）", "目次", "総目次", "目录", "总目录",
                                     "付録", "附録", "附录"}) {
    if (name == toc) return true;
  }
  // `appendix-list`、`Contents`：整个名字只由表示「附录 / 目录」的英文词组成。
  std::string lower(name);
  std::transform(lower.begin(), lower.end(), lower.begin(),
                 [](char c) { return c >= 'A' && c <= 'Z' ? static_cast<char>(c + 32) : c; });
  size_t words = 0;
  for (size_t at = 0; at < lower.size();) {
    size_t end = lower.find_first_of("-_ ", at);
    if (end == std::string::npos) end = lower.size();
    const std::string_view w = std::string_view(lower).substr(at, end - at);
    if (w != "appendix" && w != "contents" && w != "list" && w != "toc") return false;
    words++;
    at = end + 1;
  }
  return words > 0;
}

// 同一页附录常有几个只差假名种类的键（あとがき / アトガキ，活用表ノ見方 / 活用表の見方）。
// 分高的那个是原名：页主键里出现过的名字 > 平片混写的 > 平假名的。带页码的优先于不带的
// （后者只是指向第 1 页的入口）。
inline int name_score(std::string_view key, std::string_view owner) {
  const parts p = split(key);
  int score = p.page > 0 ? 8 : 0;
  std::string_view tail = p.name;
  if (const size_t dash = tail.find('-'); dash != std::string_view::npos && dash + 1 < tail.size()) {
    tail = tail.substr(dash + 1);
  }
  if (owner != key && owner.find(tail) != std::string_view::npos) score += 4;
  bool hiragana = false;
  bool katakana = false;
  for (size_t i = 0; i + 2 < key.size(); i++) {
    if (static_cast<uint8_t>(key[i]) != 0xE3) continue;
    const uint32_t cp = 0x3000u | ((static_cast<uint8_t>(key[i + 1]) & 0x3Fu) << 6) |
                        (static_cast<uint8_t>(key[i + 2]) & 0x3Fu);
    hiragana = hiragana || (cp >= 0x3041 && cp <= 0x3096);
    katakana = katakana || (cp >= 0x30A1 && cp <= 0x30FA);
  }
  if (hiragana && katakana) return score + 2;
  return score + (hiragana ? 1 : 0);
}

}  // namespace hash::appendix
