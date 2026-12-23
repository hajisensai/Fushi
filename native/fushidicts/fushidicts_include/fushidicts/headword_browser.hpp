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
// 的 term 词典上，按有序词头表 headwords.index（hash/headword_index.hpp）做前方 / 完全 / 后方 /
// 部分一致与通配检索、相邻词条窗口、定位、首字分段，按键取全部记录。只对目录里有合法
// headwords.index 的词典生效；索引缺失由 ensure_headword_index 补建。

// Pattern：`*` = 任意多个字，`?` = 一个字（全角同义），从头到尾匹配。查询词里带着 `*`
// 时，选哪种匹配都按 Pattern 走。
enum class HeadwordMatch : int32_t { Prefix = 0, Exact = 1, Suffix = 2, Contains = 3, Pattern = 4 };

enum class HeadwordIndexState : int32_t {
  Ready = 0,        // 有合法的 headwords.index
  Missing = 1,      // 是已装载的 term 词典，但没有合法索引（ensure_headword_index 后可用）
  Unsupported = 2,  // 没有这本已装载的 term 词典，或它没有 term 记录（不建索引）
};

struct HeadwordRow {
  std::string key;  // 显示键 = 原始键（带读音的词典 = 表记）
  std::string reading;  // 带读音的词典里与表记不同的读音，否则空
  uint32_t rank = 0;
  uint32_t canonical_rank = 0xFFFFFFFFu;  // 别名行指向的规范行；0xFFFFFFFF = 非别名
  uint16_t record_count = 0;
  uint8_t flags = 0;  // bit0 别名，bit1 fold 退回（键全是标点）
  std::string via_alias;  // 检索结果经别名命中时：命中的那个别名键（「← 聞く」）
  // 见出し以外的检索范围（慣用句、用例……）：列表里显示的那句，与它在词条里的锚点。
  std::string text;
  std::string anchor;
  // 列表 / 标题里显示的词头；空 = 就是 key（key 带着区分用的编号时才不同，如 `go (22688)`）。
  std::string title;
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

// 付録的一页（spec §4.5，哪些键算付録见 hash/appendix_keys.hpp）：键去掉开头 `:` 与末尾 ` (n/m)` 是组名，
// n / m 是这一页的页号与总页数（没有该后缀时都是 0）。
struct SpecialKeyPage {
  std::string key;  // 原始键，取内容用 records(dict, key)
  uint32_t page = 0;
  uint32_t page_count = 0;
  uint16_t record_count = 0;
};

struct SpecialKeyGroup {
  std::string name;  // 组名（原样，不猜标题）
  std::vector<SpecialKeyPage> pages;  // 按页号升序（同页号按原始键字节序）
  bool contents = false;              // 列着其余附录的目录页
};

// 翻阅里隐藏的键（spec 待决 D17，按词典配置）：原始键以其中任一串（字节前缀，区分大小写）
// 开头的键不进翻阅——检索结果、window / 相邻、sections 计数、special_keys 都排除；
// records / 精确查词不受影响。空串忽略。只是查询参数，不改 headwords.index。
using HeadwordHiddenPrefixes = std::span<const std::string>;

// 检索的取消（spec §4.9）。票据是进程全局、按通道的单调计数，不挂在任何句柄上：发起方
// （宿主 isolate）在**另一条线程**上作废正在引擎 isolate 里跑的检索，不必拿到句柄、也就
// 没有句柄已销毁的问题。用法：每次发新请求前 headword_cancel(channel) 作废该通道此前的
// 全部票据并拿到新票据，随请求带上；检索在每本词典、每个块之间看一次票据是否已被作废。
//
// 返回这次作废之后发给下一个请求的票据。channel < 0 不作废任何东西、返回 0。
uint64_t headword_cancel(int32_t channel);

struct HeadwordCancelToken {
  int32_t channel = -1;  // < 0：不可取消
  uint64_t ticket = 0;
  // 票据已被 headword_cancel 作废（之后又发过新票据）。
  bool cancelled() const;
};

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
  // Exact 是有序区间；Suffix / Contains / Pattern 扫整张键表，命中按键表顺序。键里括着几种写法
  // 的（「ねこ【猫】」）每种写法各自算一个词尾 / 一个整词。[hidden] 为空或与 [dicts] 等长（第 i
  // 项是第 i 本的隐藏前缀）。[cancel] 的票据被作废时尽快返回已得结果并置 [*cancelled]。
  //
  // 隐藏键：命中的隐藏行丢掉；别名的规范行被隐藏时，由该规范行的「代表别名」（未隐藏的
  // 别名里首条记录最早的那个）顶替规范行——它在翻阅里成为可见行，其余别名落到它。
  std::vector<HeadwordGroup> search(std::string_view query, HeadwordMatch match, std::span<const std::string> dicts,
                                    uint32_t rows_per_dict, std::span<const std::vector<std::string>> hidden = {},
                                    const HeadwordCancelToken* cancel = nullptr, bool* cancelled = nullptr) const;

  // 在见出し以外的范围里检索。[scope] = hash::scope_kind 的数值；没有这个范围的词典不出组。
  // 结果不受隐藏前缀影响，计数不封顶。
  std::vector<HeadwordGroup> search_scope(std::string_view query, HeadwordMatch match, uint32_t scope,
                                          std::span<const std::string> dicts, uint32_t rows_per_dict,
                                          const HeadwordCancelToken* cancel = nullptr,
                                          bool* cancelled = nullptr) const;

  // 这本词典带着哪些检索范围（第 n 位 = hash::scope_kind n）、是否竖排（kTraitVertical）。
  static constexpr uint32_t kTraitVertical = 1u << 31;
  uint32_t traits(const std::string& dict) const;

  // 以 [center_rank] 为中心的可见行（非别名、未隐藏，或顶替被隐藏规范行的代表别名）：
  // center 本身取 rank >= center_rank 的第一个可见行，其前 [before] 行、其后 [after] 行，
  // 按 rank 升序。
  std::vector<HeadwordRow> window(const std::string& dict, uint32_t center_rank, uint32_t before, uint32_t after,
                                  HeadwordHiddenPrefixes hidden = {}) const;

  // 原始键 [key] 的 rank；别名返回规范行（规范行被隐藏时返回代表别名）。[key] 自己被隐藏
  // 时仍返回它所在的 rank（精确定位不受隐藏影响；从它开窗口落到其后第一个可见行）。
  // [reading] 非空时只认这个读音的条目（「生」的「なま」与「き」是两行）。
  // nullopt = 没有（含付録键）/ 不可翻阅。
  std::optional<uint32_t> locate(const std::string& dict, std::string_view key, HeadwordHiddenPrefixes hidden = {},
                                 std::string_view reading = {}) const;

  // 按 fold 首码点分桶，只返回有可见行的桶，按 rank 升序；count 只数可见行。
  std::vector<HeadwordSection> sections(const std::string& dict, HeadwordHiddenPrefixes hidden = {}) const;

  // 付録：特殊键按组名分组（spec §4.5），目录页在前，其余按首条记录的先后。被隐藏的键不出现，整组都被
  // 隐藏的组不出现。
  std::vector<SpecialKeyGroup> special_keys(const std::string& dict, HeadwordHiddenPrefixes hidden = {}) const;

  // 「关于」：导入时从 MDX 头部 Description 写出的 description.html（spec §3.8）。不需要
  // headwords.index；没有这个文件（非 MDX、存量词典、头部没有 Description）为 nullopt。
  std::optional<std::string> description(const std::string& dict) const;

  // [key] 的全部记录的 glossary（解压后），按记录偏移序。经 key.index 精确定位，别名键
  // 返回的就是目标内容（共享 blob）。带读音的词典只取表记等于 [key] 的记录（[reading] 非空时
  // 读音也要相等），内容是 structured-content 的 JSON；只写着「去查另一个词头」的条目给目标的内容。
  std::vector<std::string> records(const std::string& dict, std::string_view key, std::string_view reading = {}) const;

  HeadwordIndexState state(const std::string& dict) const;

 private:
  struct Loaded;
  struct HiddenSet;
  class View;
  std::shared_ptr<const Loaded> load(const std::string& dict) const;

  const DictionaryQuery& query_;
  struct Cache;
  std::unique_ptr<Cache> cache_;
};

// 词典声明正文竖排（词典目录里，存在即是）。
inline constexpr std::string_view kVerticalFlagFile = "vertical_text.flag";

// 「关于」文件名（词典目录里，HTML）。
inline constexpr std::string_view kDescriptionFile = "description.html";

// 已导入词典的 headwords.index 补建（spec §3.8，照 ensure_redirect_glossary_flag 的模式）：
// 已有合法索引返回 0；否则整本扫描、写出（tmp + 改名）返回 1；没有 term 记录（频率 / 音调 /
// 汉字词典）返回 2，不写；读不了 / 写不了返回 -1。整本扫描（大词典秒级），只在
// 后台线程 / isolate 上调；结果在下一次检索时生效（引擎按需映射）。
int ensure_headword_index(const std::string& dir);
