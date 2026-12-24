#include "headword_index.hpp"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <limits>
#include <numeric>
#include <system_error>
#include <thread>
#include <utility>
#include <vector>

#include "../text_processor/text_processor.hpp"
#include "../util/fs_utf8.hpp"
#include "../util/parallel_batch.hpp"

namespace hash {
namespace {

constexpr char kMagic[8] = {'F', 'U', 'S', 'H', 'I', 'H', 'W', 'I'};

template <typename T>
T load_le(const uint8_t* p) {
  T v{};
  std::memcpy(&v, p, sizeof(T));
  return v;
}

template <typename T>
void store_le(std::vector<uint8_t>& out, size_t at, T v) {
  std::memcpy(out.data() + at, &v, sizeof(T));
}

template <typename T>
void put_le(std::vector<uint8_t>& out, T v) {
  const size_t at = out.size();
  out.resize(at + sizeof(T));
  store_le(out, at, v);
}

void put_varint(std::vector<uint8_t>& out, uint64_t v) {
  while (v >= 0x80) {
    out.push_back(static_cast<uint8_t>(v) | 0x80);
    v >>= 7;
  }
  out.push_back(static_cast<uint8_t>(v));
}

// 一条记录对 glossary blob 的引用：(blob 偏移, 记录偏移, 键号)。按 4 字节对齐存成
// 20 字节——大词典有几百万条记录，这张表是构建期内存峰值的大头之一。
struct rec_ref {
  uint32_t w[5];
  static rec_ref make(uint64_t glossary, uint64_t record, uint32_t key) {
    return {{static_cast<uint32_t>(glossary), static_cast<uint32_t>(glossary >> 32), static_cast<uint32_t>(record),
             static_cast<uint32_t>(record >> 32), key}};
  }
  uint64_t glossary() const { return (static_cast<uint64_t>(w[1]) << 32) | w[0]; }
  uint64_t record() const { return (static_cast<uint64_t>(w[3]) << 32) | w[2]; }
  uint32_t key() const { return w[4]; }
};

std::string tmp_path_for(const std::string& final_path) {
  const auto stamp = static_cast<unsigned long long>(std::chrono::steady_clock::now().time_since_epoch().count());
  const auto tid = static_cast<unsigned long long>(std::hash<std::thread::id>{}(std::this_thread::get_id()));
  char suffix[64];
  std::snprintf(suffix, sizeof(suffix), ".%llx-%llx.tmp", stamp, tid);
  return final_path + suffix;
}

// 写 [bytes] 到 [path]：同目录唯一临时文件 → 落盘 → 改名提交。目标被别的引擎映射着
// （Windows 上改名覆盖会失败）时先摘掉旧名字再改名（memory::remove_file 是 POSIX 语义，
// 已有映射照常可读）。
bool commit_file(const std::string& path, const std::vector<uint8_t>& bytes) {
  const std::string tmp = tmp_path_for(path);
  {
    std::ofstream out(fushi::fs_path(tmp), std::ios::binary | std::ios::trunc);
    if (!out) return false;
    out.write(reinterpret_cast<const char*>(bytes.data()), static_cast<std::streamsize>(bytes.size()));
    out.flush();
    if (!out) {
      out.close();
      (void)memory::remove_file(tmp);
      return false;
    }
  }
  std::error_code ec;
  if (!memory::sync_file(tmp)) {
    (void)memory::remove_file(tmp);
    return false;
  }
  std::filesystem::rename(fushi::fs_path(tmp), fushi::fs_path(path), ec);
  if (ec) {
    (void)memory::remove_file(path);
    ec.clear();
    std::filesystem::rename(fushi::fs_path(tmp), fushi::fs_path(path), ec);
  }
  if (ec) {
    (void)memory::remove_file(tmp);
    return false;
  }
  return true;
}

// [items] 按 less 稳定排序：找出已有的升序段，两两归并。键按文件顺序进来，而词典文件本身
// 就按（近似的）折叠序写成，段又少又长，归并是几条顺序流；std::sort 在几百万个带长公共前缀
// 的键上则是满内存随机跳（400 万条的新和英：4.5 秒 → 不到 1 秒）。完全乱序时段先补到
// kMinRun 长，退化成普通归并排序。
template <typename Less>
void sort_natural_runs(std::vector<uint32_t>& items, const Less& less) {
  constexpr size_t kMinRun = 32;
  const size_t n = items.size();
  std::vector<size_t> bounds{0};
  for (size_t at = 0; at < n;) {
    size_t end = at + 1;
    while (end < n && !less(items[end], items[end - 1])) end++;
    if (end - at < kMinRun && end < n) {
      end = std::min(n, at + kMinRun);
      std::stable_sort(items.begin() + static_cast<std::ptrdiff_t>(at),
                       items.begin() + static_cast<std::ptrdiff_t>(end), less);
    }
    bounds.push_back(end);
    at = end;
  }
  if (bounds.size() <= 2) return;
  std::vector<uint32_t> merged(n);
  while (bounds.size() > 2) {
    std::vector<size_t> next{0};
    for (size_t r = 0; r + 1 < bounds.size(); r += 2) {
      const auto begin = items.begin() + static_cast<std::ptrdiff_t>(bounds[r]);
      const auto mid = items.begin() + static_cast<std::ptrdiff_t>(bounds[r + 1]);
      const size_t stop = r + 2 < bounds.size() ? bounds[r + 2] : bounds[r + 1];
      const auto end = items.begin() + static_cast<std::ptrdiff_t>(stop);
      const auto out = merged.begin() + static_cast<std::ptrdiff_t>(bounds[r]);
      if (mid == end || !less(*mid, *(mid - 1))) {
        std::copy(begin, end, out);
      } else {
        std::merge(begin, mid, mid, end, out, less);
      }
      next.push_back(stop);
    }
    items.swap(merged);
    bounds.swap(next);
  }
}

}  // namespace

bool read_term_head(const memory::blob_file& blobs, uint64_t record, term_head& out) {
  const memory::blob_span head = blobs.view(record, 3);
  if (head.size < 3) return false;
  const uint16_t key_len = load_le<uint16_t>(head.data + 1);
  const size_t to_reading = 3 + static_cast<size_t>(key_len) + 2;
  const memory::blob_span mid = blobs.view(record, to_reading);
  if (mid.size < to_reading) return false;
  const uint16_t reading_len = load_le<uint16_t>(mid.data + 3 + key_len);
  const size_t total = to_reading + reading_len + sizeof(uint64_t) + sizeof(uint32_t);
  memory::blob_span all = blobs.view(record, total);
  if (all.size < total) return false;
  out.type = all.data[0];
  out.key = std::string_view(reinterpret_cast<const char*>(all.data + 3), key_len);
  out.reading_len = reading_len;
  out.glossary_offset = load_le<uint64_t>(all.data + to_reading + reading_len);
  out.glossary_size = load_le<uint32_t>(all.data + to_reading + reading_len + sizeof(uint64_t));
  out.span = std::move(all);
  return true;
}

bool headword_index::read_varint(const uint8_t*& p, const uint8_t* end, uint64_t& out) {
  uint64_t v = 0;
  for (int shift = 0; shift < 64; shift += 7) {
    if (p >= end) return false;
    const uint8_t b = *p++;
    v |= static_cast<uint64_t>(b & 0x7f) << shift;
    if ((b & 0x80) == 0) {
      out = v;
      return true;
    }
  }
  return false;
}

// ── 构建 ──────────────────────────────────────────────────────────────

bool headword_index::supports(const dict_index& index) {
  const memory::blob_file& blobs = index.blobs();
  bool supported = true;
  index.for_each_location([&](location loc) -> bool {
    for_each_record_offset(blobs, loc, [&](uint64_t record) -> bool {
      term_head head;
      if (read_term_head(blobs, record, head)) supported = head.type == 0 && head.reading_len == 0;
      return false;
    });
    return false;
  });
  return supported;
}

headword_index::build_result headword_index::build(const dict_index& index, const std::string& path) {
  const memory::blob_file& blobs = index.blobs();

  // 第一遍：每个位置（= 每个不同的键）的首条记录偏移与记录数，外加每条记录引用的 blob。
  // 只看记录头，不读键字符串（第二遍才读、才折叠），两遍的大表不同时在世。
  // 先看第一条记录：带读音 / 非 term 的（Yomitan 等）当场判不建。维护服务每次启动对
  // 全部释义词典调 ensure，不建的那些不该每次都走一遍整表计数。下面第一遍照旧逐条把关。
  {
    if (!supports(index)) return build_result::unsupported;
  }

  std::vector<uint64_t> first;
  std::vector<uint32_t> count;
  std::vector<rec_ref> refs;
  {
    // 先数一遍（只读 offset 表头），按确数预留：倍增扩容会让峰值翻倍。
    uint64_t locations = 0;
    uint64_t records = 0;
    index.for_each_location([&](location loc) -> bool {
      locations++;
      records += loc.single ? 1 : memory::read_offset_list(blobs, loc.offset).count;
      return true;
    });
    first.reserve(locations);
    count.reserve(locations);
    refs.reserve(records);
  }
  bool unsupported = false;
  index.for_each_location([&](location loc) -> bool {
    const auto id = static_cast<uint32_t>(first.size());
    uint64_t lowest = std::numeric_limits<uint64_t>::max();
    uint32_t n = 0;
    for_each_record_offset(blobs, loc, [&](uint64_t record) -> bool {
      term_head head;
      if (!read_term_head(blobs, record, head)) return true;  // 坏记录：查询期同样读不出，跳过
      if (head.type != 0 || head.reading_len != 0) {
        unsupported = true;
        return false;
      }
      refs.push_back(rec_ref::make(head.glossary_offset, record, id));
      lowest = std::min(lowest, record);
      n++;
      return true;
    });
    if (unsupported) return false;
    if (n > 0) {
      first.push_back(lowest);
      count.push_back(n);
    }
    return true;
  });
  if (unsupported) return build_result::unsupported;
  if (first.size() >= kNoRank) return build_result::failed;
  const auto keys = static_cast<uint32_t>(first.size());

  // 键号改按首条记录的偏移（= 文件顺序）编：索引按哈希槽枚举，照那个顺序往下走，读键、折叠、
  // 排序、写出全是满文件 / 满内存的随机访问。重编之后都近似顺序，下面的排序也用得上原文件
  // 的有序性；键号大小就是首条记录的先后，同 fold 的并列直接由稳定排序保住。
  {
    std::vector<uint32_t> by_record(keys);
    std::iota(by_record.begin(), by_record.end(), 0u);
    std::sort(by_record.begin(), by_record.end(), [&](uint32_t a, uint32_t b) { return first[a] < first[b]; });
    std::vector<uint32_t> renumbered(keys);
    for (uint32_t k = 0; k < keys; k++) renumbered[by_record[k]] = k;
    for (rec_ref& r : refs) r.w[4] = renumbered[r.key()];
    for (uint32_t k = 0; k < keys; k++) renumbered[k] = count[by_record[k]];
    count.swap(renumbered);
    std::vector<uint32_t>().swap(renumbered);
    std::vector<uint32_t>().swap(by_record);
    std::sort(first.begin(), first.end());
  }

  // 别名判据：blob 的「最早引用者」= 引用它的记录里偏移最小的那条所属的键。
  //   owns[k]   = k 是它某条记录的 blob 的最早引用者；
  //   origin[k] = k 首条记录的 blob 的最早引用者。
  // 一个键 owns 为假（全部记录的 blob 都被别的键更早引用过）就是别名，规范键是 origin。
  std::sort(refs.begin(), refs.end(), [](const rec_ref& a, const rec_ref& b) {
    const uint64_t ga = a.glossary();
    const uint64_t gb = b.glossary();
    return ga != gb ? ga < gb : a.record() < b.record();
  });
  // 每键一个字节的状态：对外的 kFlagAlias / kFlagFoldFallback，加两个只在构建期用的位。
  constexpr uint8_t kOwns = 0x40;
  constexpr uint8_t kSpecial = 0x80;
  std::vector<uint8_t> flags(keys, 0);
  std::vector<uint32_t> origin(keys, kNoRank);
  for (size_t i = 0; i < refs.size();) {
    const uint64_t glossary = refs[i].glossary();
    const uint32_t owner = refs[i].key();
    for (; i < refs.size() && refs[i].glossary() == glossary; i++) {
      const uint32_t k = refs[i].key();
      if (k == owner) flags[k] |= kOwns;
      if (refs[i].record() == first[k]) origin[k] = owner;
    }
  }
  std::vector<rec_ref>().swap(refs);

  // 第二遍：读键、折叠。fold 写进一块连续 arena，不逐串分配。
  // fold_at[k, k+1) 是键 k 的 fold（特殊键长度为 0）。
  std::vector<char> arena;
  std::vector<uint32_t> fold_at(static_cast<size_t>(keys) + 1, 0);
  std::vector<std::pair<std::string, uint32_t>> specials;
  std::vector<uint32_t> order;
  order.reserve(keys);
  // 折叠是纯计算（utf8proc 约 1 µs / 键），按批并行：键在本线程读出、拷进批缓冲（32 位进程的
  // 窗口映射不能让一整批视图都占着），折好按键号顺序拼回 arena，产物与线程数无关。
  constexpr uint32_t kFoldBatch = 1u << 15;
  constexpr uint32_t kFoldChunk = 512;
  struct fold_chunk {
    std::string folds;
    std::vector<uint32_t> ends;  // 本段内每个键的 fold 在 folds 里的末尾
    std::vector<uint8_t> fell_back;
  };
  const unsigned workers = fushi::parallel_batch::workers();
  std::vector<fold_chunk> chunks(kFoldBatch / kFoldChunk);
  std::string batch_keys;
  std::vector<uint32_t> batch_ends;
  for (uint32_t base = 0; base < keys;) {
    const uint32_t n = std::min(kFoldBatch, keys - base);
    batch_keys.clear();
    batch_ends.clear();
    for (uint32_t i = 0; i < n; i++) {
      const uint32_t k = base + i;
      term_head head;
      if (!read_term_head(blobs, first[k], head)) return build_result::failed;
      if (!head.key.empty() && head.key.front() == ':') {
        flags[k] |= kSpecial;
        specials.emplace_back(std::string(head.key), k);
      } else {
        batch_keys.append(head.key);
      }
      batch_ends.push_back(static_cast<uint32_t>(batch_keys.size()));
    }
    fushi::parallel_batch::run((n + kFoldChunk - 1) / kFoldChunk, workers, [&](unsigned, size_t c) {
      fold_chunk& out = chunks[c];
      out.folds.clear();
      out.ends.clear();
      out.fell_back.clear();
      const uint32_t end = std::min<uint32_t>(n, static_cast<uint32_t>(c + 1) * kFoldChunk);
      for (uint32_t i = static_cast<uint32_t>(c) * kFoldChunk; i < end; i++) {
        bool fell_back = false;
        if (!(flags[base + i] & kSpecial)) {
          const uint32_t from = i == 0 ? 0 : batch_ends[i - 1];
          out.folds += text_processor::headword_fold(std::string_view(batch_keys).substr(from, batch_ends[i] - from),
                                                     &fell_back);
        }
        out.ends.push_back(static_cast<uint32_t>(out.folds.size()));
        out.fell_back.push_back(fell_back ? 1 : 0);
      }
    });
    for (uint32_t i = 0; i < n; i += kFoldChunk) {
      const fold_chunk& c = chunks[i / kFoldChunk];
      const size_t at = arena.size();
      if (at + c.folds.size() > std::numeric_limits<uint32_t>::max()) return build_result::failed;
      arena.insert(arena.end(), c.folds.begin(), c.folds.end());
      for (uint32_t j = 0; j < c.ends.size(); j++) {
        const uint32_t k = base + i + j;
        fold_at[k + 1] = static_cast<uint32_t>(at + c.ends[j]);
        if (flags[k] & kSpecial) continue;
        if (c.fell_back[j]) flags[k] |= kFlagFoldFallback;
        order.push_back(k);
      }
    }
    base += n;
  }
  const auto fold_of = [&](uint32_t k) {
    return std::string_view(arena.data() + fold_at[k], fold_at[k + 1] - fold_at[k]);
  };
  // order 此刻按键号（首条记录的先后）升序，稳定排序保住同 fold 的先后。
  sort_natural_runs(order, [&](uint32_t a, uint32_t b) { return fold_of(a) < fold_of(b); });
  std::sort(specials.begin(), specials.end(), [&](const auto& a, const auto& b) {
    if (a.first != b.first) return a.first < b.first;
    return first[a.second] < first[b.second];
  });

  std::vector<uint32_t> rank_of(keys, kNoRank);
  for (uint32_t r = 0; r < order.size(); r++) rank_of[order[r]] = r;
  for (uint32_t k = 0; k < keys; k++) {
    if (flags[k] & (kSpecial | kOwns)) continue;
    const uint32_t o = origin[k];
    if (o == kNoRank || o == k || (flags[o] & kSpecial)) continue;
    flags[k] |= kFlagAlias;
  }

  // 写出。
  const auto main_count = static_cast<uint32_t>(order.size());
  const uint32_t blocks = (main_count + kBlockRows - 1) / kBlockRows;
  std::vector<uint8_t> out(kHeaderBytes, 0);
  out.reserve(kHeaderBytes + arena.size() / 3 + static_cast<size_t>(main_count) * 8);
  std::vector<uint8_t> table;
  table.reserve(static_cast<size_t>(blocks) * kBlockEntryBytes);
  uint32_t visible = 0;
  std::string_view prev;
  for (uint32_t r = 0; r < main_count; r++) {
    const uint32_t k = order[r];
    const std::string_view fold = fold_of(k);
    if (r % kBlockRows == 0) {
      put_le<uint64_t>(table, out.size());
      put_le<uint32_t>(table, static_cast<uint32_t>(fold.size()));
      put_le<uint32_t>(table, visible);
      out.insert(out.end(), fold.begin(), fold.end());
    } else {
      size_t shared = 0;
      const size_t limit = std::min(prev.size(), fold.size());
      while (shared < limit && prev[shared] == fold[shared]) shared++;
      put_varint(out, shared);
      put_varint(out, fold.size() - shared);
      out.insert(out.end(), fold.begin() + static_cast<std::ptrdiff_t>(shared), fold.end());
    }
    prev = fold;
    put_varint(out, first[k]);
    put_varint(out, count[k]);
    out.push_back(flags[k] & (kFlagAlias | kFlagFoldFallback));
    if (flags[k] & kFlagAlias) {
      put_varint(out, rank_of[origin[k]]);
    } else {
      visible++;
    }
  }
  const uint64_t table_offset = out.size();
  out.insert(out.end(), table.begin(), table.end());
  const uint64_t special_offset = out.size();
  for (const auto& [raw, k] : specials) {
    (void)raw;
    put_varint(out, first[k]);
    put_varint(out, count[k]);
  }

  std::memcpy(out.data(), kMagic, sizeof(kMagic));
  store_le<uint32_t>(out, 8, kFormatVersion);
  store_le<uint32_t>(out, 12, text_processor::kHeadwordFoldVersion);
  store_le<uint64_t>(out, 16, blobs.size());
  const key_index* ki = index.keys();
  store_le<uint32_t>(out, 24, static_cast<uint32_t>(ki ? ki->blobs() : key_index::blobs_file::original));
  store_le<uint32_t>(out, 28, main_count);
  store_le<uint32_t>(out, 32, static_cast<uint32_t>(specials.size()));
  store_le<uint32_t>(out, 36, kBlockRows);
  store_le<uint64_t>(out, 40, kHeaderBytes);
  store_le<uint64_t>(out, 48, table_offset);
  store_le<uint64_t>(out, 56, special_offset);

  return commit_file(path, out) ? build_result::built : build_result::failed;
}

// ── 读取 ──────────────────────────────────────────────────────────────

bool headword_index::open(const std::string& dir, const dict_index& index, memory::shared_mapping& mapping,
                          headword_index& out) {
  memory::shared_mapping m = memory::map_rd_shared(dict_file(dir, kHeadwordIndexFile));
  if (!m) return false;
  const key_index* ki = index.keys();
  headword_index loaded;
  if (!loaded.load(m->data, m->size, index.blobs().size(), ki ? ki->blobs() : key_index::blobs_file::original)) {
    return false;
  }
  mapping = std::move(m);
  out = loaded;
  return true;
}

bool headword_index::load(const uint8_t* data, size_t size, uint64_t blobs_size, key_index::blobs_file blobs) {
  if (!data || size < kHeaderBytes || std::memcmp(data, kMagic, sizeof(kMagic)) != 0) return false;
  if (load_le<uint32_t>(data + 8) != kFormatVersion) return false;
  if (load_le<uint32_t>(data + 12) != text_processor::kHeadwordFoldVersion) return false;
  if (load_le<uint64_t>(data + 16) != blobs_size) return false;
  if (load_le<uint32_t>(data + 24) != static_cast<uint32_t>(blobs)) return false;
  const uint32_t main_count = load_le<uint32_t>(data + 28);
  const uint32_t special_count = load_le<uint32_t>(data + 32);
  if (load_le<uint32_t>(data + 36) != kBlockRows) return false;
  const uint64_t blocks_offset = load_le<uint64_t>(data + 40);
  const uint64_t table_offset = load_le<uint64_t>(data + 48);
  const uint64_t special_offset = load_le<uint64_t>(data + 56);
  if (main_count == kNoRank) return false;
  const uint64_t blocks = (static_cast<uint64_t>(main_count) + kBlockRows - 1) / kBlockRows;
  if (blocks_offset != kHeaderBytes || table_offset < blocks_offset || table_offset > size) return false;
  if (special_offset != table_offset + blocks * kBlockEntryBytes || special_offset > size) return false;
  // 块表：偏移单调、落在数据区内，块首 fold 装得下，非别名计数单调。
  uint64_t prev_offset = blocks_offset;
  uint32_t prev_visible = 0;
  for (uint64_t b = 0; b < blocks; b++) {
    const uint8_t* e = data + table_offset + b * kBlockEntryBytes;
    const uint64_t offset = load_le<uint64_t>(e);
    const uint32_t first_len = load_le<uint32_t>(e + 8);
    const uint32_t visible = load_le<uint32_t>(e + 12);
    if (offset < prev_offset || offset > table_offset || table_offset - offset < first_len) return false;
    if (visible < prev_visible || visible > main_count) return false;
    if (b == 0 && (offset != blocks_offset || visible != 0)) return false;
    prev_offset = offset;
    prev_visible = visible;
  }
  data_ = data;
  size_ = size;
  main_count_ = main_count;
  special_count_ = special_count;
  blocks_offset_ = blocks_offset;
  table_offset_ = table_offset;
  special_offset_ = special_offset;
  return true;
}

headword_index::block_entry headword_index::block(uint32_t b) const {
  const uint8_t* e = data_ + table_offset_ + static_cast<uint64_t>(b) * kBlockEntryBytes;
  return {load_le<uint64_t>(e), load_le<uint32_t>(e + 8), load_le<uint32_t>(e + 12)};
}

uint64_t headword_index::block_end(uint32_t b) const {
  return b + 1 < block_count() ? block(b + 1).offset : table_offset_;
}

std::string_view headword_index::block_first_fold(uint32_t b) const {
  const block_entry e = block(b);
  return {reinterpret_cast<const char*>(data_ + e.offset), e.first_len};
}

bool headword_index::cursor::next(row& out) {
  if (!index_ || rank_ >= index_->main_count_) return false;
  const uint32_t in_block = rank_ % kBlockRows;
  if (in_block == 0) {
    const uint32_t b = rank_ / kBlockRows;
    const block_entry e = index_->block(b);
    p_ = index_->data_ + e.offset;
    end_ = index_->data_ + index_->block_end(b);
    if (static_cast<size_t>(end_ - p_) < e.first_len) return false;
    fold_.assign(reinterpret_cast<const char*>(p_), e.first_len);
    p_ += e.first_len;
  } else {
    uint64_t shared = 0;
    uint64_t suffix = 0;
    if (!read_varint(p_, end_, shared) || !read_varint(p_, end_, suffix)) return false;
    if (shared > fold_.size() || static_cast<uint64_t>(end_ - p_) < suffix) return false;
    fold_.resize(static_cast<size_t>(shared));
    fold_.append(reinterpret_cast<const char*>(p_), static_cast<size_t>(suffix));
    p_ += suffix;
  }
  uint64_t first = 0;
  uint64_t count = 0;
  if (!read_varint(p_, end_, first) || !read_varint(p_, end_, count) || p_ >= end_) return false;
  const uint8_t flags = *p_++;
  uint64_t canonical = kNoRank;
  if (flags & kFlagAlias) {
    if (!read_varint(p_, end_, canonical) || canonical >= index_->main_count_) return false;
  }
  out.rank = rank_;
  out.fold = fold_;
  out.first_record = first;
  out.record_count = static_cast<uint32_t>(std::min<uint64_t>(count, std::numeric_limits<uint32_t>::max()));
  out.flags = flags;
  out.canonical_rank = static_cast<uint32_t>(canonical);
  rank_++;
  return true;
}

headword_index::cursor headword_index::seek(uint32_t rank) const {
  cursor c;
  c.index_ = this;
  if (!loaded() || rank >= main_count_) {
    c.rank_ = main_count_;
    return c;
  }
  const uint32_t start = rank - rank % kBlockRows;
  c.rank_ = start;
  row skipped;
  while (c.rank_ < rank) {
    if (!c.next(skipped)) {
      c.rank_ = main_count_;
      break;
    }
  }
  return c;
}

bool headword_index::read(uint32_t rank, row& out) const {
  cursor c = seek(rank);
  return c.next(out) && out.rank == rank;
}

uint32_t headword_index::lower_bound(std::string_view fold) const {
  if (!loaded() || main_count_ == 0) return 0;
  // 块首 fold < [fold] 的块数（单调）。
  uint32_t lo = 0;
  uint32_t hi = block_count();
  while (lo < hi) {
    const uint32_t mid = lo + (hi - lo) / 2;
    if (block_first_fold(mid) < fold) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  if (lo == 0) return 0;
  // 答案在块 lo-1 里，或正是块 lo 的开头。
  cursor c = seek((lo - 1) * kBlockRows);
  row r;
  const uint32_t stop = std::min(main_count_, lo * kBlockRows);
  while (c.rank() < stop && c.next(r)) {
    if (std::string_view(r.fold) >= fold) return r.rank;
  }
  return stop;
}

uint32_t headword_index::visible_before(uint32_t rank) const {
  if (!loaded()) return 0;
  if (rank >= main_count_) {
    // 最后一块的计数 + 块内非别名行。
    rank = main_count_;
  }
  const uint32_t b = rank / kBlockRows;
  if (b >= block_count()) {
    if (block_count() == 0) return 0;
    const uint32_t last = block_count() - 1;
    uint32_t visible = block(last).visible_before;
    cursor c = seek(last * kBlockRows);
    row r;
    while (c.next(r)) {
      if (!r.alias()) visible++;
    }
    return visible;
  }
  uint32_t visible = block(b).visible_before;
  cursor c = seek(b * kBlockRows);
  row r;
  while (c.rank() < rank && c.next(r)) {
    if (!r.alias()) visible++;
  }
  return visible;
}

}  // namespace hash
