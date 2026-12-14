// Shared builder for a minimal, valid, UNENCRYPTED MDX v2 file (UTF-8 records),
// used by tests that need a real .mdx on disk. Encrypted MDX fixtures live in
// mdx_encrypted_keyinfo_test.cpp (they additionally exercise the RIPEMD-128
// decrypt path). Container layout mirrors mdx_reader.cpp's parser.
#pragma once

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

#include <libdeflate.h>

namespace mdx_fixture {

inline void put_be16(std::vector<uint8_t>& v, uint16_t x) {
  v.push_back(uint8_t(x >> 8));
  v.push_back(uint8_t(x & 0xff));
}
inline void put_be32(std::vector<uint8_t>& v, uint32_t x) {
  for (int i = 3; i >= 0; i--) v.push_back(uint8_t((x >> (8 * i)) & 0xff));
}
inline void put_be64(std::vector<uint8_t>& v, uint64_t x) {
  for (int i = 7; i >= 0; i--) v.push_back(uint8_t((x >> (8 * i)) & 0xff));
}
inline void put_le32(std::vector<uint8_t>& v, uint32_t x) {
  for (int i = 0; i < 4; i++) v.push_back(uint8_t((x >> (8 * i)) & 0xff));
}

inline std::vector<uint8_t> zlib_compress(const std::vector<uint8_t>& in) {
  auto* c = libdeflate_alloc_compressor(6);
  size_t bound = libdeflate_zlib_compress_bound(c, in.size());
  std::vector<uint8_t> out(bound);
  size_t n = libdeflate_zlib_compress(c, in.data(), in.size(), out.data(), out.size());
  libdeflate_free_compressor(c);
  out.resize(n);
  return out;
}

// comp_type(le32=2) + 4-byte checksum placeholder + zlib(payload)
inline std::vector<uint8_t> make_zlib_block(const std::vector<uint8_t>& payload) {
  std::vector<uint8_t> z = zlib_compress(payload);
  std::vector<uint8_t> block;
  put_le32(block, 2);            // zlib
  put_le32(block, 0xDEADBEEF);   // checksum (reader ignores)
  block.insert(block.end(), z.begin(), z.end());
  return block;
}

// Build a single-key-block, single-record-block UTF-8 MDX-family v2 container
// (Encrypted=0) from ordered (key, record) pairs. When `null_terminate` is true
// (MDX text records) each record is NUL-terminated; when false (MDD binary
// files) records are concatenated byte-exact. `title` becomes the <Title>.
// How the container describes itself, and how its keys are encoded. Real .mdd
// files written by MDTT and friends use the `<Library_Data …>` root with an
// EMPTY Encoding attribute and UTF-16LE keys; .mdx uses `<Dictionary …>` and
// honours Encoding. build_mdx_plain/build_mdd_plain keep the original
// UTF-8/`<Dictionary>` shape; build_mdd_utf16 produces the real .mdd shape.
struct ContainerShape {
  const char* root_element = "Dictionary";
  const char* encoding_attr = "UTF-8";
  bool utf16_keys = false;
  // MDict engine generation. 2 = v2.x (64-bit numbers, zlib key block info,
  // NUL-terminated first/last keys in it). 1 = v1.x ("1.2"): 32-bit numbers,
  // uncompressed key block info, 8-bit first/last key lengths and NO terminator
  // after those inline copies.
  int version_major = 2;
  // Extra raw header attributes appended verbatim (e.g. ` Description="&lt;b&gt;…"`).
  std::string extra_header_attrs;
};

// ASCII-only headwords widen to UTF-16LE by interleaving zero bytes, which is
// all the fixtures need (paths like "\\scripts\\x.js").
inline void append_key_bytes(std::vector<uint8_t>& out, const std::string& key, bool utf16) {
  for (char c : key) {
    out.push_back(static_cast<uint8_t>(c));
    if (utf16) out.push_back(0);
  }
}

inline void append_key_terminator(std::vector<uint8_t>& out, bool utf16) {
  out.push_back(0);
  if (utf16) out.push_back(0);
}

// 记录流如何被切块，以及键表里写什么偏移。
struct RecordSplitOptions {
  // MDX text records are NUL-terminated; .mdd binary records are not.
  bool null_terminate = true;
  // Byte offsets into the concatenated decompressed stream where a new block starts.
  // Empty -> a single record block (what every non-streaming fixture wants).
  std::vector<size_t> split_offsets;
  // When non-empty, these values are written into the key table instead of the
  // real record positions -- for exercising a corrupt/hostile key table, whose
  // record_offset values are read straight out of the file with no validation.
  std::vector<uint64_t> record_offset_override;
};

// 容器构建的唯一实现：形状（root/Encoding/键宽）与记录分块都由参数决定。
// 单块就是「切点为空」的退化情况，所以这里没有第二条代码路径——
// build_container / build_container_record_splits 都是它的薄封装。
inline std::vector<uint8_t> build_container_shaped(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries,
    const ContainerShape& shape, const RecordSplitOptions& opts) {
  // Record stream: records concatenated (MDX: each NUL-terminated).
  std::vector<uint8_t> records;
  std::vector<uint64_t> offsets;
  for (const auto& [k, d] : entries) {
    (void)k;
    offsets.push_back(records.size());
    records.insert(records.end(), d.begin(), d.end());
    if (opts.null_terminate) records.push_back(0);
  }
  if (!opts.record_offset_override.empty()) {
    offsets = opts.record_offset_override;
    offsets.resize(entries.size(), 0);
  }

  const bool v2 = shape.version_major >= 2;
  auto put_num = [v2](std::vector<uint8_t>& v, uint64_t x) {
    if (v2) {
      put_be64(v, x);
    } else {
      put_be32(v, uint32_t(x));
    }
  };

  // Key block: (number record_offset + headword + terminator) per entry.
  std::vector<uint8_t> key_entries;
  for (size_t i = 0; i < entries.size(); i++) {
    put_num(key_entries, offsets[i]);
    append_key_bytes(key_entries, entries[i].first, shape.utf16_keys);
    append_key_terminator(key_entries, shape.utf16_keys);
  }
  std::vector<uint8_t> key_block = make_zlib_block(key_entries);

  // Key block info (one block meta): plaintext then zlib (comp_type=2), no crypto.
  // first/last headword lengths are CHARACTER counts (the reader multiplies by
  // 2 for UTF-16), and the inline copies use the same width as the keys.
  // v1: 8-bit lengths, bare inline keys (no terminator), stored uncompressed.
  std::vector<uint8_t> kbi_plain;
  put_num(kbi_plain, entries.size());  // num entries in this key block
  const std::string& first = entries.front().first;
  const std::string& last = entries.back().first;
  for (const std::string* edge : {&first, &last}) {
    if (v2) {
      put_be16(kbi_plain, uint16_t(edge->size()));
    } else {
      kbi_plain.push_back(uint8_t(edge->size()));
    }
    append_key_bytes(kbi_plain, *edge, shape.utf16_keys);
    if (v2) append_key_terminator(kbi_plain, shape.utf16_keys);
  }
  put_num(kbi_plain, key_block.size());    // compressed size of the key block
  put_num(kbi_plain, key_entries.size());  // decompressed size of the key block
  std::vector<uint8_t> kbi = v2 ? make_zlib_block(kbi_plain) : kbi_plain;

  // Cut the record stream at the requested offsets and zlib each piece. With no
  // split points this yields exactly one block covering the whole stream.
  std::vector<size_t> bounds{0};
  for (size_t off : opts.split_offsets) {
    if (off > 0 && off < records.size() && off > bounds.back()) bounds.push_back(off);
  }
  bounds.push_back(records.size());

  std::vector<std::vector<uint8_t>> record_blocks;
  std::vector<uint64_t> decompressed_sizes;
  for (size_t i = 0; i + 1 < bounds.size(); i++) {
    std::vector<uint8_t> chunk(records.begin() + static_cast<std::ptrdiff_t>(bounds[i]),
                               records.begin() + static_cast<std::ptrdiff_t>(bounds[i + 1]));
    decompressed_sizes.push_back(chunk.size());
    record_blocks.push_back(make_zlib_block(chunk));
  }

  std::vector<uint8_t> record_block_info;
  uint64_t record_blocks_total = 0;
  for (size_t i = 0; i < record_blocks.size(); i++) {
    put_num(record_block_info, record_blocks[i].size());
    put_num(record_block_info, decompressed_sizes[i]);
    record_blocks_total += record_blocks[i].size();
  }

  std::vector<uint8_t> file;
  std::string header = std::string("<") + shape.root_element +
                       " GeneratedByEngineVersion=\"" + (v2 ? "2.0" : "1.2") +
                       "\" Encrypted=\"0\" Encoding=\"" +
                       shape.encoding_attr + "\" Title=\"" + title + "\"" +
                       shape.extra_header_attrs + "/>";
  put_be32(file, uint32_t(header.size()));
  file.insert(file.end(), header.begin(), header.end());
  put_be32(file, 0);  // header adler (ignored)

  put_num(file, 1);                   // num key blocks
  put_num(file, entries.size());      // num entries
  if (v2) put_be64(file, kbi_plain.size());  // key_block_info_decomp_size (v2 only)
  put_num(file, kbi.size());          // key_block_info_size
  put_num(file, key_block.size());    // key_blocks_size
  if (v2) put_be32(file, 0);          // key block info adler (v2 only, ignored)
  file.insert(file.end(), kbi.begin(), kbi.end());
  file.insert(file.end(), key_block.begin(), key_block.end());

  put_num(file, record_blocks.size());      // num record blocks
  put_num(file, entries.size());            // num entries (ignored)
  put_num(file, record_block_info.size());
  put_num(file, record_blocks_total);       // record_blocks_total_size
  file.insert(file.end(), record_block_info.begin(), record_block_info.end());
  for (const auto& block : record_blocks) {
    file.insert(file.end(), block.begin(), block.end());
  }
  return file;
}

// 单记录块的便捷形态（绝大多数 fixture 用这个）。
inline std::vector<uint8_t> build_container_shaped(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries,
    bool null_terminate, const ContainerShape& shape) {
  RecordSplitOptions opts;
  opts.null_terminate = null_terminate;
  return build_container_shaped(title, entries, shape, opts);
}

// Build a single-key-block, single-record-block UTF-8 MDX-family v2 container
// (Encrypted=0) from ordered (key, record) pairs. When `null_terminate` is true
// (MDX text records) each record is NUL-terminated; when false (MDD binary
// files) records are concatenated byte-exact. `title` becomes the <Title>.
inline std::vector<uint8_t> build_container(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries,
    bool null_terminate) {
  return build_container_shaped(title, entries, null_terminate, ContainerShape{});
}

// MDX whose record stream is split across several zlib blocks, with the split
// points given as byte offsets into the concatenated DECOMPRESSED stream. A
// split may fall in the middle of a record.
//
// Key offsets index that concatenated stream and are unaffected by where the
// splits land -- which is precisely the invariant the streaming reader leans on
// when it inflates one block at a time. Every other fixture here emits a single
// record block, so nothing else in the suite can exercise a record that
// straddles a block boundary, a window that must carry bytes forward, or a
// redirect whose target lives in a different block than the redirect itself.
inline std::vector<uint8_t> build_container_record_splits(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries,
    const RecordSplitOptions& opts) {
  return build_container_shaped(title, entries, ContainerShape{}, opts);
}

inline std::vector<uint8_t> build_mdx_record_splits(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries,
    const std::vector<size_t>& split_offsets) {
  RecordSplitOptions opts;
  opts.split_offsets = split_offsets;
  return build_container_record_splits(title, entries, opts);
}

// .mdd shape (binary records, no NUL terminator) split across several blocks.
inline std::vector<uint8_t> build_mdd_record_splits(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries,
    const std::vector<size_t>& split_offsets) {
  RecordSplitOptions opts;
  opts.null_terminate = false;
  opts.split_offsets = split_offsets;
  return build_container_record_splits(title, entries, opts);
}

// Key table carrying caller-chosen record_offset values -- a corrupt container.
inline std::vector<uint8_t> build_mdx_bad_offsets(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries,
    const std::vector<uint64_t>& record_offsets, const std::vector<size_t>& split_offsets) {
  RecordSplitOptions opts;
  opts.split_offsets = split_offsets;
  opts.record_offset_override = record_offsets;
  return build_container_record_splits(title, entries, opts);
}

// MDX: text (HTML) records, NUL-terminated.
inline std::vector<uint8_t> build_mdx_plain(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries) {
  return build_container(title, entries, /*null_terminate=*/true);
}

// MDX with extra header attributes (Description etc.), otherwise build_mdx_plain.
inline std::vector<uint8_t> build_mdx_with_header(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries,
    const std::string& extra_header_attrs) {
  ContainerShape shape;
  shape.extra_header_attrs = extra_header_attrs;
  return build_container_shaped(title, entries, /*null_terminate=*/true, shape);
}

// MDD: binary file records keyed by path, byte-exact (no terminator).
inline std::vector<uint8_t> build_mdd_plain(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries) {
  return build_container(title, entries, /*null_terminate=*/false);
}

// MDD as real writers emit it: `<Library_Data …>` root, EMPTY Encoding
// attribute, UTF-16LE keys. Defaulting that empty attribute to UTF-8 walks the
// key scan through the wrong byte width and the parse dies with
// "record block info overflow", dropping the whole media companion.
inline std::vector<uint8_t> build_mdd_utf16_library_data(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries) {
  ContainerShape shape;
  shape.root_element = "Library_Data";
  shape.encoding_attr = "";
  shape.utf16_keys = true;
  return build_container_shaped(title, entries, /*null_terminate=*/false, shape);
}

// MDX written by an MDict 1.2-era engine (`GeneratedByEngineVersion="1.2"`):
// 32-bit numbers, uncompressed key block info whose inline first/last keys
// carry no terminator. UTF-8 keys and NUL-terminated text records.
inline std::vector<uint8_t> build_mdx_v1(
    const std::string& title, const std::vector<std::pair<std::string, std::string>>& entries) {
  ContainerShape shape;
  shape.version_major = 1;
  return build_container_shaped(title, entries, /*null_terminate=*/true, shape);
}

}  // namespace mdx_fixture
