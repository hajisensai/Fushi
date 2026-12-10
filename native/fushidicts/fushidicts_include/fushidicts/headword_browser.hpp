#pragma once

#include <atomic>
#include <cstdint>
#include <memory>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

#include "fushidicts/query.hpp"

// 词典「翻阅」模式的引擎面（spec docs/specs/2026-12-10-mdx-browse-mode.md §4）：在已装载
// 的 term 词典上，按有序词头表 headwords.index（hash/headword_index.hpp）做前方 / 完全
// 一致检索、相邻词条窗口、定位、首字分段，按键取全部记录。只对目录里有合法
// headwords.index 的词典生效；索引缺失由 ensure_headword_index 补建。

enum class HeadwordMatch : int32_t { Prefix = 0, Exact = 1, Suffix = 2, Contains = 3 };

enum class HeadwordIndexState : int32_t {
  Ready = 0,        // 有合法的 headwords.index
  Missing = 1,      // 是已装载的 term 词典，但没有合法索引（ensure_headword_index 后可用）
  Unsupported = 2,  // 没有这本已装载的 term 词典
};

struct HeadwordRow {
  std::string key;  // 显示键 = 原始键
  uint32_t rank = 0;
  uint32_t canonical_rank = 0xFFFFFFFFu;  // 别名行指向的规范行；0xFFFFFFFF = 非别名
  uint16_t record_count = 0;
  uint8_t flags = 0;  // bit0 别名，bit1 fold 退回（键全是标点）
  std::string via_alias;  // 检索结果经别名命中时：命中的那个别名键（「← 聞く」）
};

struct HeadwordGroup {
  std::string dict_name;
  uint32_t total = 0;          // 别名合并后的条目数（最多数到 kHeadwordCountCap）
  bool total_capped = false;   // 区间行数超过 kHeadwordCountCap：显示「1000+」
  std::vector<HeadwordRow> rows;
};

struct HeadwordSection {
  std::string bucket;   // 五十音行首字（あ か さ…）、a–z、"0-9"，或文字桶名（han / katakana / hangul / …、symbol）
  uint32_t start_rank = 0;  // 桶内第一个非别名行
  uint32_t count = 0;       // 桶内非别名行数
};

// 检索计数最多扫这么多行（区间更长时 total_capped）。
inline constexpr uint32_t kHeadwordCountCap = 1000;

class HeadwordBrowser {
 public:
  // [query] 必须比本对象活得久；本对象只读它已装载的词典（add_term_dict 之后的新词典
  // 在下一次调用时可见）。线程安全：内部映射表自带锁，调用方另需保证 [query] 此刻
  // 没有在被 add_*_dict 修改（FFI 句柄的读写锁）。
  explicit HeadwordBrowser(const DictionaryQuery& query);
  ~HeadwordBrowser();
  HeadwordBrowser(const HeadwordBrowser&) = delete;
  HeadwordBrowser& operator=(const HeadwordBrowser&) = delete;

  // 按 [dicts] 的顺序逐本检索，每本一组（没有命中 / 不可翻阅的词典不出组）。Prefix /
  // Exact 之外（Suffix / Contains，第 3 批）返回空。[cancel] 非空且置位时尽快返回已得结果。
  std::vector<HeadwordGroup> search(std::string_view query, HeadwordMatch match, std::span<const std::string> dicts,
                                    uint32_t rows_per_dict, const std::atomic<bool>* cancel = nullptr) const;

  // 以 [center_rank] 为中心的非别名行：center 本身取 rank >= center_rank 的第一个非别名
  // 行，其前 [before] 行、其后 [after] 行，按 rank 升序。
  std::vector<HeadwordRow> window(const std::string& dict, uint32_t center_rank, uint32_t before,
                                  uint32_t after) const;

  // 原始键 [key] 的 rank；别名返回规范行。nullopt = 没有 / 不可翻阅。
  std::optional<uint32_t> locate(const std::string& dict, std::string_view key) const;

  // 按 fold 首码点分桶，只返回非空桶，按 rank 升序。
  std::vector<HeadwordSection> sections(const std::string& dict) const;

  // [key] 的全部记录的 glossary（解压后），按记录偏移序。经 key.index 精确定位，别名键
  // 返回的就是目标内容（共享 blob）。
  std::vector<std::string> records(const std::string& dict, std::string_view key) const;

  HeadwordIndexState state(const std::string& dict) const;

 private:
  struct Loaded;
  std::shared_ptr<const Loaded> load(const std::string& dict) const;

  const DictionaryQuery& query_;
  struct Cache;
  std::unique_ptr<Cache> cache_;
};

// 已导入词典的 headwords.index 补建（spec §3.8，照 ensure_redirect_glossary_flag 的模式）：
// 已有合法索引返回 0；否则整本扫描、写出（tmp + 改名）返回 1；不是简单词典（MDX /
// StarDict / DSL 以外）返回 2，不写；读不了 / 写不了返回 -1。整本扫描（大词典秒级），只在
// 后台线程 / isolate 上调；结果在下一次检索时生效（引擎按需映射）。
int ensure_headword_index(const std::string& dir);
