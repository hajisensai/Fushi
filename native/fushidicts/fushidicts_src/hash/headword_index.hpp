#pragma once
#include <cstddef>
#include <cstdint>
#include <string>
#include <string_view>

#include "../memory/memory.hpp"
#include "dict_index.hpp"

namespace hash {

// 有序词头表 headwords.index：一本释义词典按折叠键（text_processor::headword_fold）排好序
// 的键表 + 付録（特殊键）表。两类词典同一种文件：
//   折叠键是 index_fold（search_scopes.hpp）：带编号的键按去掉编号后的词头排。
//   · 「简单词典」（MDX / StarDict / DSL，记录形态见 importer.cpp SimpleEntryAccumulator，
//     不带读音）：每个不同的键一行，按键排；
//   · 带读音的词典（Yomitan）：每个（表记, 读音）一行，按读音排；表记与读音折叠后不同时，
//     另有一行按表记排的别名行指向它，用汉字也检索得到。只写着「去查另一个词头」的条目
//     （变形表、异表记）是目标行的别名。
// 翻阅模式的前方 / 完全一致、相邻词条、首字分段都只读
// 它；记录本身、同名多记录、glossary 仍由 key.index + blobs.bin 负责，这里不复制。
// 设计见 docs/specs/2026-12-10-mdx-browse-mode.md §3。
//
// 布局（v1，小端）：
//   [header 64B]
//     magic "FUSHIHWI" | u32 format_version | u32 fold_version
//     u64 blobs_size            建它时记录文件（blobs.bin / blobs3.bin）的字节数
//     u32 blobs_file            0 = blobs.bin，1 = blobs3.bin（key_index::blobs_file）
//     u32 main_count | u32 special_count | u32 block_rows (=32)
//     u64 main_blocks_offset | u64 block_table_offset | u64 special_offset
//   [主表数据块]  每块 32 行。块首行：完整 fold（长度在块表里）；其余行：
//     varint shared_prefix | varint suffix_len | suffix
//     每行随后：varint first_record_offset | varint record_count | u8 flags
//              | [flags & alias 时 varint canonical_rank]
//   [块表]  每块 { u64 块偏移, u32 块首 fold 长度, u32 本块之前的非别名行数 }
//   [特殊键表]  每项 { varint first_record_offset, varint record_count }，按原始键字节序。
//     哪些键是付録见 hash/appendix_keys.hpp；同一页内容的几个别名键只留一个。
//
// 主表按 (fold 的 UTF-8 字节序, 首条记录偏移) 排序；行号即 rank。显示键 = 原始键（带读音的
// 词典另有读音），不存：从首条记录头 `[u8 0][u16 len][key][u16 len][reading]` 读。
//
// 别名：一个键的**全部**记录的 glossary blob 都已被另一个键更早（按记录偏移）引用过，
// 它就是别名，canonical_rank = 它首条记录的 blob 的最早引用者的 rank。最早引用者恒不是
// 别名（它自己引用着这个 blob 的首次出现）；最早引用者是特殊键时本键不算别名。
//
// 失效：magic / format_version / fold_version / blobs_size / blobs_file 任一不符即当作
// 没有（ensure_headword_index 重建）。不进导入完成标记，旧引擎不认它、照常加载。
inline constexpr std::string_view kHeadwordIndexFile = "headwords.index";

class headword_index {
 public:
  static constexpr uint32_t kFormatVersion = 3;
  static constexpr uint32_t kBlockRows = 32;
  static constexpr size_t kHeaderBytes = 64;
  static constexpr size_t kBlockEntryBytes = 16;
  static constexpr uint32_t kNoRank = 0xFFFFFFFFu;
  static constexpr uint8_t kFlagAlias = 1;
  static constexpr uint8_t kFlagFoldFallback = 2;

  enum class build_result {
    built,
    // 没有 term 记录（频率 / 音调 / 汉字词典）：不建。
    unsupported,
    // 读不了 / 写不了。
    failed,
  };

  // 唯一的构建函数：枚举 [index] 的全部记录 → 判别名 → 折叠、排序 → 写 [path]
  // （同目录唯一临时文件、落盘后改名提交）。导入时（importer.cpp finish_simple_dict，
  // key.index 写完之后）与已导入词典的补建（ensure_headword_index）都调它，所以两者
  // 逐字节一致。结果只取决于记录内容与记录偏移，与索引的槽位顺序无关。
  static build_result build(const dict_index& index, const std::string& path);

  // 这本词典按哪种方式建，只看开头几条记录（不建的那些不该每次启动都扫整表）。build 的
  // 入口判断与「没有索引」是在等补建还是本来就没有（HeadwordBrowser::state）共用。
  enum class layout {
    none,      // 没有 term 记录：不建
    keys,      // 简单词典
    readings,  // 带读音的词典
  };
  static layout layout_of(const dict_index& index);

  // [dir]/headwords.index 对 [index]（它的记录文件大小与种类）是否有效；有效时映射
  // 留在 [out]（经 map_rd_shared）并装载。
  static bool open(const std::string& dir, const dict_index& index, memory::shared_mapping& mapping,
                   headword_index& out);

  // [data, size) 是整份映射。false = 不合法 / 不配套，对象保持未装载。
  bool load(const uint8_t* data, size_t size, uint64_t blobs_size, key_index::blobs_file blobs);
  bool loaded() const { return data_ != nullptr; }

  uint32_t main_count() const { return main_count_; }
  uint32_t special_count() const { return special_count_; }

  struct row {
    uint32_t rank = 0;
    std::string fold;
    uint64_t first_record = 0;
    uint32_t record_count = 0;
    uint8_t flags = 0;
    uint32_t canonical_rank = kNoRank;
    bool alias() const { return (flags & kFlagAlias) != 0; }
  };

  // 主表的顺序解码器。坏数据（越界 / 前缀长度不符）当作到头。
  class cursor {
   public:
    // 下一行；false = 到头。
    bool next(row& out);
    uint32_t rank() const { return rank_; }

   private:
    friend class headword_index;
    const headword_index* index_ = nullptr;
    const uint8_t* p_ = nullptr;
    const uint8_t* end_ = nullptr;
    uint32_t rank_ = 0;
    std::string fold_;
  };

  // 定位到 [rank]：随后 next() 给出 rank 行（rank >= main_count 时直接到头）。
  cursor seek(uint32_t rank) const;
  bool read(uint32_t rank, row& out) const;

  // 第一个 fold >= [fold] 的 rank（没有则 main_count）。
  uint32_t lower_bound(std::string_view fold) const;
  // [0, rank) 里的非别名行数。
  uint32_t visible_before(uint32_t rank) const;

  // 特殊键表：visit(first_record_offset, record_count)，按原始键字节序。
  template <typename Visit>
  void for_each_special(Visit&& visit) const {
    const uint8_t* p = data_ + special_offset_;
    const uint8_t* end = data_ + size_;
    for (uint32_t i = 0; i < special_count_; i++) {
      uint64_t first = 0;
      uint64_t count = 0;
      if (!read_varint(p, end, first) || !read_varint(p, end, count)) return;
      visit(first, static_cast<uint32_t>(count));
    }
  }

  static bool read_varint(const uint8_t*& p, const uint8_t* end, uint64_t& out);

 private:
  static build_result build_keys(const dict_index& index, const std::string& path);
  static build_result build_readings(const dict_index& index, const std::string& path);

  struct block_entry {
    uint64_t offset;
    uint32_t first_len;
    uint32_t visible_before;
  };
  block_entry block(uint32_t b) const;
  uint64_t block_end(uint32_t b) const;
  uint32_t block_count() const { return (main_count_ + kBlockRows - 1) / kBlockRows; }
  std::string_view block_first_fold(uint32_t b) const;

  const uint8_t* data_ = nullptr;
  size_t size_ = 0;
  uint32_t main_count_ = 0;
  uint32_t special_count_ = 0;
  uint64_t blocks_offset_ = 0;
  uint64_t table_offset_ = 0;
  uint64_t special_offset_ = 0;
};

// term 记录的头：[u8 type][u16 len][key][u16 reading_len][reading][u64 glossary_offset]
// [u32 glossary_size]。读不全返回 false。
struct term_head {
  uint8_t type = 0xff;
  std::string_view key;  // 指向 [span] 里
  uint16_t reading_len = 0;
  std::string_view reading;  // 指向 [span] 里；简单词典恒为空
  uint64_t glossary_offset = 0;
  uint32_t glossary_size = 0;
  memory::blob_span span;  // 撑住 key 的字节
};
bool read_term_head(const memory::blob_file& blobs, uint64_t record, term_head& out);

}  // namespace hash
