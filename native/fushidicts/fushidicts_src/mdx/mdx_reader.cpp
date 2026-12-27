#include "mdx_reader.hpp"

#include <libdeflate.h>

#include <algorithm>
#include <array>
#include <cstring>
#include <stdexcept>
#include <string_view>
#include <unordered_map>
#include <unordered_set>

#include <utf8.h>

#include "../util/mdx_key_compare.hpp"
#include "../util/single_byte_encoding.hpp"

namespace {

inline uint16_t be16(const uint8_t* p) { return (uint16_t(p[0]) << 8) | p[1]; }

inline uint32_t be32(const uint8_t* p) {
  return (uint32_t(p[0]) << 24) | (uint32_t(p[1]) << 16) | (uint32_t(p[2]) << 8) | p[3];
}

inline uint64_t be64(const uint8_t* p) { return (uint64_t(be32(p)) << 32) | be32(p + 4); }

inline uint32_t le32(const uint8_t* p) {
  return p[0] | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
}

// --- MDX Encrypted="2" key-block-info obfuscation ---------------------------
// MDict scrambles the (already zlib-compressed) key-block-info section with a
// self-contained algorithm that needs no registration key: a RIPEMD-128 hash
// of the section's own adler32 bytes seeds a rolling XOR/nibble-swap cipher.
// Without undoing it, libdeflate sees garbage and the parse dies with
// "empty key block info". This is bit 1 of the header's `Encrypted` attribute;
// bit 0 (record encryption) genuinely needs a purchased key and is left alone.

inline uint32_t rol32(uint32_t x, unsigned s) { return (x << s) | (x >> (32 - s)); }

// RIPEMD-128 (16-byte digest). Follows the reference from
// homes.esat.kuleuven.be/~bosselae/ripemd/rmd128.txt.
std::array<uint8_t, 16> ripemd128(const uint8_t* msg, size_t len) {
  static const unsigned rr[64] = {
      0,  1,  2,  3,  4,  5,  6,  7,  8,  9,  10, 11, 12, 13, 14, 15, 7,  4,  13, 1,  10, 6,
      15, 3,  12, 0,  9,  5,  2,  14, 11, 8,  3,  10, 14, 4,  9,  15, 8,  1,  2,  7,  0,  6,
      13, 11, 5,  12, 1,  9,  11, 10, 0,  8,  12, 4,  13, 3,  7,  15, 14, 5,  6,  2};
  static const unsigned rrp[64] = {
      5,  14, 7,  0,  9,  2,  11, 4,  13, 6,  15, 8,  1,  10, 3,  12, 6,  11, 3,  7,  0,  13,
      5,  10, 14, 15, 8,  12, 4,  9,  1,  2,  15, 5,  1,  3,  7,  14, 6,  9,  11, 8,  12, 2,
      10, 0,  4,  13, 8,  6,  4,  1,  3,  11, 15, 0,  5,  12, 2,  13, 9,  7,  10, 14};
  static const unsigned ss[64] = {
      11, 14, 15, 12, 5,  8,  7,  9,  11, 13, 14, 15, 6,  7,  9,  8,  7,  6,  8,  13, 11, 9,
      7,  15, 7,  12, 15, 9,  11, 7,  13, 12, 11, 13, 6,  7,  14, 9,  13, 15, 14, 8,  13, 6,
      5,  12, 7,  5,  11, 12, 14, 15, 14, 15, 9,  8,  9,  14, 5,  6,  8,  6,  5,  12};
  static const unsigned ssp[64] = {
      8,  9,  9,  11, 13, 15, 15, 5,  7,  7,  8,  11, 14, 14, 12, 6,  9,  13, 15, 7,  12, 8,
      9,  11, 7,  7,  12, 7,  6,  15, 13, 11, 9,  7,  15, 11, 8,  6,  6,  14, 12, 13, 5,  14,
      13, 13, 7,  5,  15, 5,  8,  11, 14, 14, 6,  14, 6,  9,  12, 9,  12, 5,  15, 8};

  auto f = [](int j, uint32_t x, uint32_t y, uint32_t z) -> uint32_t {
    if (j < 16) return x ^ y ^ z;
    if (j < 32) return (x & y) | (~x & z);
    if (j < 48) return (x | ~y) ^ z;
    return (x & z) | (y & ~z);
  };
  auto K = [](int j) -> uint32_t {
    if (j < 16) return 0x00000000u;
    if (j < 32) return 0x5a827999u;
    if (j < 48) return 0x6ed9eba1u;
    return 0x8f1bbcdcu;
  };
  auto Kp = [](int j) -> uint32_t {
    if (j < 16) return 0x50a28be6u;
    if (j < 32) return 0x5c4dd124u;
    if (j < 48) return 0x6d703ef3u;
    return 0x00000000u;
  };

  // Pad: 0x80, then zeros to 56 mod 64, then 64-bit little-endian bit length.
  std::vector<uint8_t> buf(msg, msg + len);
  uint64_t bit_len = uint64_t(len) * 8;
  buf.push_back(0x80);
  while (buf.size() % 64 != 56) buf.push_back(0x00);
  for (int i = 0; i < 8; i++) buf.push_back(uint8_t((bit_len >> (8 * i)) & 0xff));

  uint32_t h0 = 0x67452301u, h1 = 0xefcdab89u, h2 = 0x98badcfeu, h3 = 0x10325476u;
  for (size_t chunk = 0; chunk < buf.size(); chunk += 64) {
    uint32_t X[16];
    for (int i = 0; i < 16; i++) X[i] = le32(buf.data() + chunk + i * 4);
    uint32_t A = h0, B = h1, C = h2, D = h3;
    uint32_t Ap = h0, Bp = h1, Cp = h2, Dp = h3;
    for (int j = 0; j < 64; j++) {
      uint32_t t = rol32(A + f(j, B, C, D) + X[rr[j]] + K(j), ss[j]);
      A = D;
      D = C;
      C = B;
      B = t;
      t = rol32(Ap + f(63 - j, Bp, Cp, Dp) + X[rrp[j]] + Kp(j), ssp[j]);
      Ap = Dp;
      Dp = Cp;
      Cp = Bp;
      Bp = t;
    }
    uint32_t t = h1 + C + Dp;
    h1 = h2 + D + Ap;
    h2 = h3 + A + Bp;
    h3 = h0 + B + Cp;
    h0 = t;
  }

  std::array<uint8_t, 16> out{};
  uint32_t hs[4] = {h0, h1, h2, h3};
  for (int i = 0; i < 4; i++)
    for (int b = 0; b < 4; b++) out[i * 4 + b] = uint8_t((hs[i] >> (8 * b)) & 0xff);
  return out;
}

// In-place undo of the MDX key-block-info cipher (rolling nibble-swap XOR).
void mdx_fast_decrypt(uint8_t* data, size_t len, const uint8_t* key, size_t key_len) {
  if (key_len == 0) return;
  uint8_t prev = 0x36;
  for (size_t i = 0; i < len; i++) {
    uint8_t b = data[i];
    uint8_t t = uint8_t((b >> 4) | (b << 4));
    t = uint8_t(t ^ prev ^ uint8_t(i & 0xff) ^ key[i % key_len]);
    prev = b;
    data[i] = t;
  }
}

std::string utf16le_to_utf8(const uint8_t* data, size_t byte_len) {
  std::u16string u16;
  for (size_t i = 0; i + 1 < byte_len; i += 2) {
    u16.push_back(uint16_t(data[i]) | (uint16_t(data[i + 1]) << 8));
  }
  std::string result;
  utf8::utf16to8(u16.begin(), u16.end(), std::back_inserter(result));
  return result;
}

std::vector<uint8_t> decompress_block(const uint8_t* block, size_t compressed_total, size_t decompressed_size) {
  if (compressed_total < 8) return {};

  uint32_t comp_type = le32(block);
  const uint8_t* comp_data = block + 8;
  size_t comp_data_size = compressed_total - 8;

  std::vector<uint8_t> result(decompressed_size);

  if (comp_type == 0) {
    if (comp_data_size < decompressed_size) return {};
    std::memcpy(result.data(), comp_data, decompressed_size);
  } else if (comp_type == 2) {
    auto* d = libdeflate_alloc_decompressor();
    if (!d) return {};
    auto ret = libdeflate_zlib_decompress(d, comp_data, comp_data_size, result.data(), decompressed_size, nullptr);
    libdeflate_free_decompressor(d);
    if (ret != LIBDEFLATE_SUCCESS) return {};
  } else {
    return {};
  }

  return result;
}

std::string get_attribute(const std::string& xml, const std::string& attr_name) {
  std::string search = attr_name + "=\"";
  auto pos = xml.find(search);
  if (pos == std::string::npos) {
    search = attr_name + "='";
    pos = xml.find(search);
    if (pos == std::string::npos) return "";
  }
  char quote = xml[pos + attr_name.size() + 1];
  pos += search.size();
  auto end = xml.find(quote, pos);
  if (end == std::string::npos) return "";
  return xml.substr(pos, end - pos);
}

// True when a header Title carries no real name: blank, or the literal
// placeholder MdxBuilder writes when the author left the title field empty.
bool is_placeholder_mdx_title(const std::string& title) {
  const auto first = title.find_first_not_of(" \t\r\n");
  if (first == std::string::npos) return true;
  const auto last = title.find_last_not_of(" \t\r\n");
  return title.compare(first, last - first + 1, "Title (No HTML code allowed)") == 0;
}

// True when a header Description carries nothing: blank, or MdxBuilder's
// default "Paste the description of this product in HTML source code format here".
bool is_placeholder_mdx_description(const std::string& description) {
  if (description.find_first_not_of(" \t\r\n") == std::string::npos) return true;
  return description.find("Paste the description of this product in HTML source code format here") !=
         std::string::npos;
}

struct KeyEntry {
  uint64_t record_offset;
  std::string headword;
};

struct BlockMeta {
  uint64_t num_entries;
  uint64_t compressed_size;
  uint64_t decompressed_size;
};

}  // namespace

namespace {

// One record block: where its compressed bytes sit in the file, and where its
// decompressed bytes land in the conceptual concatenated stream that the key
// table's record_offset values index into.
struct RecordBlockMeta {
  uint64_t file_offset = 0;
  uint64_t compressed_size = 0;
  uint64_t decompressed_size = 0;
  uint64_t decompressed_base = 0;
};

// The container parsed down to its index: header metadata, the decoded key
// table, and the record block table. Record bytes are deliberately NOT
// decompressed here -- callers stream them one block at a time (stream_records)
// or pull individual records back (extract_records). Materialising the whole
// decompressed stream is what used to make a 400 MB dictionary need well over a
// gigabyte of heap and get the app jetsam-killed on iOS.
struct ContainerIndex {
  std::string title;
  std::string description;
  std::string encoding;
  int version_major = 0;
  int version_minor = 0;
  bool strip_key = false;
  bool key_case_sensitive = false;
  bool is_utf16 = false;
  // 头部声明的既不是 UTF-16 也不是 UTF-8（GBK / Big5 / GB18030 / ISO8859-1 …）。
  bool is_legacy_encoding = false;
  std::vector<KeyEntry> keys;
  std::vector<RecordBlockMeta> record_metas;
  uint64_t total_decompressed = 0;
};

// Parse the MDX/MDD container down to decoded keys + the record block table.
// Shared by parse() (text records) and parse_mdd() (binary records) -- they
// differ only in how each record slice is interpreted afterwards.
ContainerIndex parse_container_index(const uint8_t* data, size_t size) {
  ContainerIndex result;
  if (size < 8) throw std::runtime_error("mdx: file too small");

  size_t pos = 0;

  // --- Header ---
  uint32_t header_bytes_size = be32(data + pos);
  pos += 4;
  if (pos + header_bytes_size + 4 > size) throw std::runtime_error("mdx: header overflow");

  std::string header_text;
  if (header_bytes_size >= 2 && data[pos] == 0xFF && data[pos + 1] == 0xFE) {
    header_text = utf16le_to_utf8(data + pos + 2, header_bytes_size - 2);
  } else if (header_bytes_size >= 4 && (data[pos + 1] == 0x00)) {
    header_text = utf16le_to_utf8(data + pos, header_bytes_size);
  } else {
    header_text.assign(reinterpret_cast<const char*>(data + pos), header_bytes_size);
  }
  pos += header_bytes_size;
  pos += 4;  // adler32

  result.title = get_attribute(header_text, "Title");
  // MdxBuilder 不填标题时写进头部的是占位文本「Title (No HTML code allowed)」，
  // 不是空串：导入端「标题为空才用文件名」的回退不触发，多本无标题 mdx 全部撞成
  // 同一本词典，后导入的被当重复跳过（反馈 cto-U3CIS_）。占位标题与空白标题都
  // 等同于没有标题，交给调用方按文件名命名。
  if (is_placeholder_mdx_title(result.title)) result.title.clear();

  // 「关于」（spec docs/specs/2026-12-10-mdx-browse-mode.md §3.8）：属性值解开一层 XML
  // 实体就是 HTML。MdxBuilder 不填时写进头部的占位说明与空白一样当没有（同标题的处理）。
  result.description = mdx_reader::decode_header_entities(get_attribute(header_text, "Description"));
  if (is_placeholder_mdx_description(result.description)) result.description.clear();

  // MDD (`<Library_Data …>`) keys are file paths and are ALWAYS UTF-16LE; only
  // MDX (`<Dictionary …>`) text honours the Encoding attribute. Writers such as
  // MDTT emit `Encoding=""` in .mdd headers, and defaulting that to UTF-8 made
  // the key-block scan walk single-byte NULs through UTF-16 data: every key
  // offset drifted and the parse died later with "record block info overflow",
  // dropping the whole media companion (fonts, images, scripts) on the floor.
  // An .mdd that does declare an encoding keeps being taken at its word.
  // MDict 的键比较规则（util/mdx_key_compare.hpp）。属性名大小写不一：MdxBuilder 写
  // StripKey，moopoint 等转换器写 Stripkey。
  for (const char* name : {"StripKey", "Stripkey", "stripkey", "STRIPKEY"}) {
    const std::string v = get_attribute(header_text, name);
    if (!v.empty()) {
      result.strip_key = fushi::mdx_key_compare::header_flag(v);
      break;
    }
  }
  for (const char* name : {"KeyCaseSensitive", "Keycasesensitive", "keycasesensitive"}) {
    const std::string v = get_attribute(header_text, name);
    if (!v.empty()) {
      result.key_case_sensitive = fushi::mdx_key_compare::header_flag(v);
      break;
    }
  }

  const bool is_mdd = header_text.find("<Library_Data") != std::string::npos;
  result.encoding = get_attribute(header_text, "Encoding");
  if (result.encoding.empty()) result.encoding = is_mdd ? "utf-16" : "utf-8";

  // `Encrypted` is a bitfield: bit 1 (value 2) scrambles the key-block-info
  // section (undoable, no key needed); bit 0 (value 1) encrypts record blocks
  // and requires a purchased registration key we cannot supply. Older dicts
  // wrote "No"/"Yes"; treat "Yes" as bit 0.
  int encrypted = 0;
  {
    std::string enc = get_attribute(header_text, "Encrypted");
    if (enc == "Yes" || enc == "yes") {
      encrypted = 1;
    } else if (!enc.empty()) {
      try {
        encrypted = std::stoi(enc);
      } catch (...) {
        encrypted = 0;
      }
    }
  }

  // Normalize encoding
  std::string enc_lower = result.encoding;
  std::transform(enc_lower.begin(), enc_lower.end(), enc_lower.begin(), ::tolower);

  std::string version_str = get_attribute(header_text, "GeneratedByEngineVersion");
  if (!version_str.empty()) {
    auto dot = version_str.find('.');
    if (dot != std::string::npos) {
      result.version_major = std::stoi(version_str.substr(0, dot));
      result.version_minor = std::stoi(version_str.substr(dot + 1));
    } else {
      result.version_major = std::stoi(version_str);
    }
  }

  bool is_v2 = result.version_major >= 2;
  bool is_utf16 = (enc_lower.find("utf-16") != std::string::npos || enc_lower.find("utf16") != std::string::npos);
  int null_term_bytes = is_utf16 ? 2 : 1;
  // The first/last headword copies inside key block info carry a NUL terminator
  // only in v2. A v1.x container (MDict 1.2 era, `GeneratedByEngineVersion="1.2"`)
  // stores them bare: adding the terminator there drifted every block meta, the
  // key-block walk stopped short, and the record section header was read from
  // the middle of the key blocks -> "record block info overflow" (feedback
  // qC77I6m6CK: five old 1.2 dictionaries all failed this way). The keys inside
  // the key blocks themselves are NUL-terminated in both versions.
  const size_t info_term_bytes = is_v2 ? static_cast<size_t>(null_term_bytes) : 0;

  // --- Key Block Header ---
  uint64_t num_key_blocks, num_entries;
  uint64_t key_block_info_decomp_size = 0, key_block_info_size, key_blocks_size;

  if (is_v2) {
    if (pos + 44 > size) throw std::runtime_error("mdx: key block header overflow");
    num_key_blocks = be64(data + pos);
    pos += 8;
    num_entries = be64(data + pos);
    pos += 8;
    key_block_info_decomp_size = be64(data + pos);
    pos += 8;
    key_block_info_size = be64(data + pos);
    pos += 8;
    key_blocks_size = be64(data + pos);
    pos += 8;
    pos += 4;  // adler32
  } else {
    if (pos + 16 > size) throw std::runtime_error("mdx: key block header overflow");
    num_key_blocks = be32(data + pos);
    pos += 4;
    num_entries = be32(data + pos);
    pos += 4;
    key_block_info_size = be32(data + pos);
    pos += 4;
    key_block_info_decomp_size = key_block_info_size;
    key_blocks_size = be32(data + pos);
    pos += 4;
  }

  if (pos + key_block_info_size > size) throw std::runtime_error("mdx: key block info overflow");

  // Decompress key block info. When Encrypted="2", the compressed payload
  // (everything after the 8-byte comp_type+adler32 prefix) is scrambled and
  // must be unscrambled before libdeflate can inflate it. The RIPEMD-128 key is
  // derived from the section's own adler32 bytes [4..8) plus the fixed 0x3695
  // little-endian salt.
  std::vector<uint8_t> key_block_info;
  std::vector<uint8_t> kbi_plain;  // holds the decrypted section if needed
  const uint8_t* kbi_ptr = data + pos;
  if ((encrypted & 2) && key_block_info_size >= 8) {
    kbi_plain.assign(data + pos, data + pos + key_block_info_size);
    uint8_t seed[8] = {kbi_plain[4], kbi_plain[5], kbi_plain[6], kbi_plain[7], 0x95, 0x36, 0x00, 0x00};
    auto key = ripemd128(seed, 8);
    mdx_fast_decrypt(kbi_plain.data() + 8, kbi_plain.size() - 8, key.data(), key.size());
    kbi_ptr = kbi_plain.data();
  }
  if (is_v2 && key_block_info_size >= 8) {
    uint32_t comp_type = le32(kbi_ptr);
    if (comp_type == 2 || comp_type == 1) {
      key_block_info = decompress_block(kbi_ptr, key_block_info_size, key_block_info_decomp_size);
    } else {
      key_block_info.assign(kbi_ptr, kbi_ptr + key_block_info_size);
    }
  } else {
    key_block_info.assign(kbi_ptr, kbi_ptr + key_block_info_size);
  }
  pos += key_block_info_size;

  if (key_block_info.empty()) throw std::runtime_error("mdx: empty key block info");

  // Parse key block info
  std::vector<BlockMeta> key_block_metas;
  {
    size_t ipos = 0;
    for (uint64_t b = 0; b < num_key_blocks; b++) {
      BlockMeta meta{};
      if (is_v2) {
        if (ipos + 8 > key_block_info.size()) break;
        meta.num_entries = be64(key_block_info.data() + ipos);
        ipos += 8;
        // Skip first key
        if (ipos + 2 > key_block_info.size()) break;
        uint16_t first_len = be16(key_block_info.data() + ipos);
        ipos += 2;
        ipos += (is_utf16 ? first_len * 2 : first_len) + info_term_bytes;
        // Skip last key
        if (ipos + 2 > key_block_info.size()) break;
        uint16_t last_len = be16(key_block_info.data() + ipos);
        ipos += 2;
        ipos += (is_utf16 ? last_len * 2 : last_len) + info_term_bytes;
        if (ipos + 16 > key_block_info.size()) break;
        meta.compressed_size = be64(key_block_info.data() + ipos);
        ipos += 8;
        meta.decompressed_size = be64(key_block_info.data() + ipos);
        ipos += 8;
      } else {
        if (ipos + 4 > key_block_info.size()) break;
        meta.num_entries = be32(key_block_info.data() + ipos);
        ipos += 4;
        if (ipos + 1 > key_block_info.size()) break;
        uint8_t first_len = key_block_info[ipos];
        ipos += 1;
        ipos += (is_utf16 ? first_len * 2 : first_len) + info_term_bytes;
        if (ipos + 1 > key_block_info.size()) break;
        uint8_t last_len = key_block_info[ipos];
        ipos += 1;
        ipos += (is_utf16 ? last_len * 2 : last_len) + info_term_bytes;
        if (ipos + 8 > key_block_info.size()) break;
        meta.compressed_size = be32(key_block_info.data() + ipos);
        ipos += 4;
        meta.decompressed_size = be32(key_block_info.data() + ipos);
        ipos += 4;
      }
      key_block_metas.push_back(meta);
    }
  }

  // Parse key blocks
  std::vector<KeyEntry> keys;
  keys.reserve(num_entries);

  if (pos + key_blocks_size > size) throw std::runtime_error("mdx: key blocks overflow");
  // The header's key_blocks_size is authoritative for where the record section
  // starts; the per-block walk below only decodes keys. Re-anchoring after the
  // walk keeps a short / partial walk from shifting the record header.
  const size_t record_section_pos = pos + static_cast<size_t>(key_blocks_size);

  for (const auto& meta : key_block_metas) {
    if (pos + meta.compressed_size > size) break;

    std::vector<uint8_t> block_data;
    if (meta.compressed_size != meta.decompressed_size && meta.compressed_size >= 8) {
      block_data = decompress_block(data + pos, meta.compressed_size, meta.decompressed_size);
    } else {
      // Uncompressed (or runt < 8B) block: copy decompressed_size bytes straight
      // from the source buffer. The pos+compressed_size guard above only bounds
      // compressed_size; a corrupt block whose decompressed_size exceeds the
      // available source bytes would read past data + size (OOB). Bound it.
      if (pos + meta.decompressed_size > size) break;
      block_data.assign(data + pos, data + pos + meta.decompressed_size);
    }
    pos += meta.compressed_size;

    if (block_data.empty()) continue;

    size_t bpos = 0;
    for (uint64_t e = 0; e < meta.num_entries; e++) {
      KeyEntry entry;
      if (is_v2) {
        if (bpos + 8 > block_data.size()) break;
        entry.record_offset = be64(block_data.data() + bpos);
        bpos += 8;
      } else {
        if (bpos + 4 > block_data.size()) break;
        entry.record_offset = be32(block_data.data() + bpos);
        bpos += 4;
      }

      if (is_utf16) {
        size_t start = bpos;
        while (bpos + 1 < block_data.size()) {
          uint16_t ch = block_data[bpos] | (uint16_t(block_data[bpos + 1]) << 8);
          if (ch == 0) {
            bpos += 2;
            break;
          }
          bpos += 2;
        }
        if (bpos > start + 2) {
          entry.headword = utf16le_to_utf8(block_data.data() + start, bpos - start - 2);
        }
      } else {
        const char* s = reinterpret_cast<const char*>(block_data.data() + bpos);
        size_t max_len = block_data.size() - bpos;
        size_t len = 0;
        while (len < max_len && s[len] != '\0') len++;
        entry.headword.assign(s, len);
        bpos += len + 1;
      }

      keys.push_back(std::move(entry));
    }
  }

  pos = record_section_pos;

  // --- Record Blocks ---
  uint64_t num_record_blocks, record_block_info_size, record_blocks_total_size;

  if (is_v2) {
    if (pos + 32 > size) throw std::runtime_error("mdx: record header overflow");
    num_record_blocks = be64(data + pos);
    pos += 8;
    pos += 8;  // num_entries (already known)
    record_block_info_size = be64(data + pos);
    pos += 8;
    record_blocks_total_size = be64(data + pos);
    pos += 8;
  } else {
    if (pos + 16 > size) throw std::runtime_error("mdx: record header overflow");
    num_record_blocks = be32(data + pos);
    pos += 4;
    pos += 4;
    record_block_info_size = be32(data + pos);
    pos += 4;
    record_blocks_total_size = be32(data + pos);
    pos += 4;
  }

  if (pos + record_block_info_size > size) throw std::runtime_error("mdx: record block info overflow");

  std::vector<RecordBlockMeta> record_metas;
  record_metas.reserve(num_record_blocks);

  for (uint64_t b = 0; b < num_record_blocks; b++) {
    RecordBlockMeta meta{};
    if (is_v2) {
      if (pos + 16 > size) break;
      meta.compressed_size = be64(data + pos);
      pos += 8;
      meta.decompressed_size = be64(data + pos);
      pos += 8;
    } else {
      if (pos + 8 > size) break;
      meta.compressed_size = be32(data + pos);
      pos += 4;
      meta.decompressed_size = be32(data + pos);
      pos += 4;
    }
    record_metas.push_back(meta);
  }

  // Locate each record block instead of decompressing it. `pos` now sits at the
  // first block's compressed bytes; walking the table assigns every block both
  // its file offset and its base in the decompressed stream, which is what lets
  // a block be inflated on its own later (in order, or by targeted lookup).
  //
  // A block whose compressed bytes run past EOF truncates the table here, which
  // is the same point the old eager loop stopped decompressing at.
  {
    uint64_t block_pos = pos;
    uint64_t running_base = 0;
    size_t usable = 0;
    for (auto& meta : record_metas) {
      if (block_pos + meta.compressed_size > size) break;
      meta.file_offset = block_pos;
      meta.decompressed_base = running_base;
      block_pos += meta.compressed_size;
      running_base += meta.decompressed_size;
      usable++;
    }
    record_metas.resize(usable);
    result.total_decompressed = running_base;
  }

  result.is_utf16 = is_utf16;
  result.is_legacy_encoding = !is_utf16 && enc_lower != "utf-8" && enc_lower != "utf8";
  result.keys = std::move(keys);
  result.record_metas = std::move(record_metas);
  return result;
}

// Inflate a single record block. Mirrors the old inline logic: a block whose
// compressed size equals its decompressed size (or is a runt < 8 B) is stored
// verbatim, and that raw copy is bounded against the source buffer exactly like
// the key-block path -- the file_offset+compressed_size check does not cover a
// corrupt decompressed_size that would read past data + size.
bool decompress_record_block(const uint8_t* data, size_t size, const RecordBlockMeta& meta,
                             std::vector<uint8_t>& out) {
  if (meta.file_offset + meta.compressed_size > size) return false;
  const uint8_t* src = data + meta.file_offset;

  if (meta.compressed_size != meta.decompressed_size && meta.compressed_size >= 8) {
    out = decompress_block(src, meta.compressed_size, meta.decompressed_size);
    return !out.empty();
  }
  if (meta.file_offset + meta.decompressed_size > size) return false;
  out.assign(src, src + meta.decompressed_size);
  return true;
}

// Ceiling on how many bytes one record may span while being carried across
// block boundaries. Real entries are dictionary definitions or single .mdd
// resources, orders of magnitude below this; anything larger is a corrupt key
// table, and the streaming window must not be sized by it.
constexpr uint64_t kMaxStreamedRecordBytes = 64ull * 1024 * 1024;

// Byte span of the record belonging to key `i` within the decompressed stream.
uint64_t record_end_offset(const ContainerIndex& idx, size_t i) {
  return (i + 1 < idx.keys.size()) ? idx.keys[i + 1].record_offset : idx.total_decompressed;
}

// Visit every record in key order while holding at most one block -- plus any
// record straddling a block boundary -- in memory.
//
// A block that fails to inflate is skipped along with the entries living in it,
// rather than dropping its bytes while keeping its span: key offsets index the
// decompressed stream, so a silent hole would misalign every later entry and
// hand back garbage definitions for the rest of the dictionary.
//
// [sink] returns false to stop early.
void stream_records(const uint8_t* data, size_t size, const ContainerIndex& idx,
                    const std::function<bool(size_t key_index, const uint8_t* rec, size_t len)>& sink) {
  if (idx.keys.empty()) return;

  std::vector<uint8_t> window;  // covers [window_base, window_base + window.size())
  std::vector<uint8_t> block;
  uint64_t window_base = 0;
  size_t key_index = 0;

  for (const auto& meta : idx.record_metas) {
    if (key_index >= idx.keys.size()) break;

    if (!decompress_record_block(data, size, meta, block)) {
      const uint64_t block_end = meta.decompressed_base + meta.decompressed_size;
      while (key_index < idx.keys.size() && idx.keys[key_index].record_offset < block_end) key_index++;
      window.clear();
      window_base = block_end;
      continue;
    }

    // Resync rather than concatenating across a dropped block.
    if (window_base + window.size() != meta.decompressed_base) {
      window.clear();
      window_base = meta.decompressed_base;
    }
    window.insert(window.end(), block.begin(), block.end());
    const uint64_t window_end = window_base + window.size();

    while (key_index < idx.keys.size()) {
      const uint64_t start = idx.keys[key_index].record_offset;
      const uint64_t end = record_end_offset(idx, key_index);
      if (end > window_end) {
        // A record whose span is larger than any real entry means a corrupt key
        // table, and honouring it would defeat the whole point of streaming:
        // the window would keep growing until it held the entire decompressed
        // stream (gigabytes), and every later entry would be stranded behind it
        // because this key can never complete. Drop the key and keep going.
        if (end - start > kMaxStreamedRecordBytes) {
          key_index++;
          continue;
        }
        break;  // genuinely straddles into the next block
      }
      if (start < window_base || start >= end) {
        key_index++;
        continue;
      }
      if (!sink(key_index, window.data() + (start - window_base), static_cast<size_t>(end - start))) return;
      key_index++;
    }

    // Release everything the remaining entries can no longer reach. The drop is
    // clamped to what the window actually holds: record_offset comes straight
    // out of the file, so a corrupt key table can name an offset past the end of
    // the current window (a hole between blocks), and an unclamped erase range
    // would run off the buffer.
    const uint64_t keep_from = (key_index < idx.keys.size())
                                   ? std::max<uint64_t>(idx.keys[key_index].record_offset, window_base)
                                   : window_end;
    const size_t drop = static_cast<size_t>(std::min<uint64_t>(keep_from - window_base, window.size()));
    if (drop > 0) {
      window.erase(window.begin(), window.begin() + static_cast<std::ptrdiff_t>(drop));
      window_base += drop;
    }
  }
}

// Pull back individual records named by key index, inflating only the blocks
// those records actually live in. Used to resolve @@@LINK= targets after the
// forward pass, so a redirect-heavy dictionary costs a handful of extra block
// inflations instead of a second full decompression.
void extract_records(const uint8_t* data, size_t size, const ContainerIndex& idx,
                     const std::vector<size_t>& wanted,
                     const std::function<void(size_t key_index, const uint8_t* rec, size_t len)>& sink) {
  if (idx.record_metas.empty()) return;

  // Last block whose decompressed_base is <= off.
  auto block_for = [&](uint64_t off) -> size_t {
    size_t lo = 0, hi = idx.record_metas.size();
    while (lo + 1 < hi) {
      size_t mid = lo + (hi - lo) / 2;
      if (idx.record_metas[mid].decompressed_base <= off) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  };

  std::vector<uint8_t> block;
  std::vector<uint8_t> joined;
  size_t cached = SIZE_MAX;

  for (size_t ki : wanted) {
    if (ki >= idx.keys.size()) continue;
    const uint64_t start = idx.keys[ki].record_offset;
    const uint64_t end = record_end_offset(idx, ki);
    if (start >= end || end > idx.total_decompressed) continue;
    // Same ceiling the streaming pass applies (`stream_records`): a corrupt key
    // table can make one "record" span the whole decompressed stream, and this
    // path would then stitch every block into `joined` — gigabytes for a
    // dictionary the streaming pass had already refused. Redirect targets reach
    // this function by key id, so the discard done upstream does not cover them.
    if (end - start > kMaxStreamedRecordBytes) continue;

    const size_t first = block_for(start);
    const size_t last = block_for(end - 1);

    if (first == last) {
      if (cached != first) {
        if (!decompress_record_block(data, size, idx.record_metas[first], block)) {
          cached = SIZE_MAX;
          continue;
        }
        cached = first;
      }
      const uint64_t base = idx.record_metas[first].decompressed_base;
      if (start < base || end - base > block.size()) continue;
      sink(ki, block.data() + (start - base), static_cast<size_t>(end - start));
      continue;
    }

    // Straddles a boundary: stitch just the covered blocks for this one record.
    joined.clear();
    bool ok = true;
    for (size_t b = first; b <= last; b++) {
      std::vector<uint8_t> part;
      if (!decompress_record_block(data, size, idx.record_metas[b], part)) {
        ok = false;
        break;
      }
      joined.insert(joined.end(), part.begin(), part.end());
    }
    cached = SIZE_MAX;
    if (!ok) continue;
    const uint64_t base = idx.record_metas[first].decompressed_base;
    if (start < base || end - base > joined.size()) continue;
    sink(ki, joined.data() + (start - base), static_cast<size_t>(end - start));
  }
}

}  // namespace

namespace {

// Whether every headword and definition is valid UTF-8. Decided for the whole
// dictionary, not string by string: a short single-byte string can happen to be
// valid UTF-8 (cp1251 "Её" is C5 B8), and it must be read like its neighbours.
// Only asked for dictionaries that declare another encoding, so the extra pass
// over the records costs nothing elsewhere; it stops at the first bad record.
bool text_is_utf8(const uint8_t* data, size_t size, const ContainerIndex& idx) {
  for (const auto& key : idx.keys) {
    if (!utf8::is_valid(key.headword.begin(), key.headword.end())) return false;
  }
  bool valid = true;
  stream_records(data, size, idx, [&valid](size_t, const uint8_t* rec, size_t len) {
    valid = utf8::is_valid(rec, rec + len);
    return valid;
  });
  return valid;
}

// Strip the trailing CR/LF/space MDict writers leave on a redirect target.
std::string link_target_of(const std::string& definition) {
  std::string target = definition.substr(8);
  while (!target.empty() && (target.back() == '\r' || target.back() == '\n' || target.back() == ' ')) {
    target.pop_back();
  }
  return target;
}

}  // namespace

MdxMeta mdx_reader::parse_streaming(const uint8_t* data, size_t size, const EntrySink& sink,
                                    const MetaSink& on_meta) {
  ContainerIndex idx = parse_container_index(data, size);

  // 声明了别的编码的词典：内容不是 UTF-8 才需要转码。单字节代码页（ISO8859-1 …）有内置
  // 小表；GBK / Big5 等没有码表，原样当 UTF-8 入库会「导入成功但查不到词、释义乱码」，
  // 所以报错。只管 .mdx 文字：.mdd 的记录是二进制文件。
  const fushi::single_byte_encoding::Table* code_page = nullptr;
  if (idx.is_legacy_encoding && !text_is_utf8(data, size, idx)) {
    code_page = fushi::single_byte_encoding::table_for(idx.encoding);
    if (code_page == nullptr) {
      throw std::runtime_error("unsupported text encoding \"" + idx.encoding +
                               "\"; only UTF-8, UTF-16, ISO8859-1 and Windows-1250 / 1251 / 1252 .mdx dictionaries can be imported");
    }
    for (auto& key : idx.keys) key.headword = fushi::single_byte_encoding::to_utf8(key.headword, *code_page);
  }

  MdxMeta meta;
  meta.title = idx.title;
  meta.description = idx.description;
  meta.encoding = idx.encoding;
  meta.version_major = idx.version_major;
  meta.version_minor = idx.version_minor;
  meta.strip_key = idx.strip_key;
  meta.key_case_sensitive = idx.key_case_sensitive;
  meta.entry_count = idx.keys.size();
  if (on_meta) on_meta(meta);

  // Text semantics for one record slice.
  const bool is_utf16 = idx.is_utf16;
  auto to_text = [is_utf16, code_page](const uint8_t* rec, size_t len) -> std::string {
    std::string s = is_utf16 ? utf16le_to_utf8(rec, len)
                             : std::string(reinterpret_cast<const char*>(rec), len);
    while (!s.empty() && s.back() == '\0') s.pop_back();
    return code_page != nullptr ? fushi::single_byte_encoding::to_utf8(s, *code_page) : s;
  };

  // A @@@LINK= redirect names a headword that can sit anywhere in the file, so
  // it cannot be resolved during a single forward pass. Redirect bodies are a
  // few dozen bytes each, so park them and resolve afterwards by inflating only
  // the blocks their targets live in -- rather than keeping the whole
  // dictionary around just in case something points backwards.
  struct PendingLink {
    size_t key_index;
    std::string target;
  };
  std::vector<PendingLink> links;

  stream_records(data, size, idx, [&](size_t ki, const uint8_t* rec, size_t len) {
    std::string text = to_text(rec, len);
    if (text.starts_with("@@@LINK=")) {
      links.push_back({ki, link_target_of(text)});
      return true;
    }
    sink(std::string(idx.keys[ki].headword), std::move(text));
    return true;
  });

  if (links.empty()) return meta;

  // Redirects are resolved entirely at the INDEX level: chains are walked over
  // key indices and no definition text is ever retained. Holding target text
  // instead would reintroduce exactly the blow-up this rewrite exists to remove
  // -- a redirect-heavy dictionary can name millions of targets whose combined
  // HTML runs to gigabytes.

  // Only the headwords redirects actually name, not a table over every key.
  // A headword may own several records (MDict allows duplicate keys, and
  // readers show every one of them), so each maps to ALL of its key indices:
  // a redirect stands for the whole article group its target names, not just
  // the first record. Keeping only the first one drops the real article
  // whenever a dictionary puts a stub or a second sense ahead of it (moopoint
  // Monokakido: `学习` -> `学习 xuéxí`, whose first record is a search stub).
  std::unordered_map<std::string_view, std::vector<size_t>> target_index;
  target_index.reserve(links.size());
  for (const auto& link : links) {
    target_index.emplace(std::string_view(link.target), std::vector<size_t>{});
  }
  // One linear pass over the key table resolves them all, in file order.
  for (size_t i = 0; i < idx.keys.size(); i++) {
    auto it = target_index.find(std::string_view(idx.keys[i].headword));
    if (it != target_index.end()) it->second.push_back(i);
  }

  // Redirect key index -> the target headword it names.
  std::unordered_map<size_t, std::string_view> redirect_of;
  redirect_of.reserve(links.size());
  for (const auto& link : links) redirect_of.emplace(link.key_index, std::string_view(link.target));

  // Expand each redirect over indices (a target record may itself be a
  // redirect, and a chain may point backwards), bounded by the same 10 hops the
  // old resolution allowed. Group the redirects by the record they ultimately
  // need, carrying the link's position so each one can be marked off once its
  // text has been handed over.
  std::unordered_map<size_t, std::vector<size_t>> links_by_target;
  std::vector<size_t> frontier;
  std::vector<size_t> next_frontier;
  std::unordered_set<size_t> visited;
  for (size_t pos = 0; pos < links.size(); pos++) {
    frontier.assign(1, links[pos].key_index);
    visited.clear();
    visited.insert(links[pos].key_index);
    for (int hop = 0; hop <= 10 && !frontier.empty(); hop++) {
      next_frontier.clear();
      for (size_t ki : frontier) {
        auto redirect = redirect_of.find(ki);
        if (redirect == redirect_of.end()) {
          // A real record: this link's text comes from here.
          links_by_target[ki].push_back(pos);
          continue;
        }
        if (hop == 10) continue;  // chain too long: treat as dangling
        auto targets = target_index.find(redirect->second);
        if (targets == target_index.end()) continue;  // dangling
        for (size_t t : targets->second) {
          if (visited.insert(t).second) next_frontier.push_back(t);  // circular guard
        }
      }
      frontier.swap(next_frontier);
    }
  }

  // Pull each needed record back once and emit its aliases on the spot, so the
  // text lives only for the duration of the callback. Sorted so the targeted
  // reader walks blocks forward and can reuse the one it just inflated.
  std::vector<size_t> targets;
  targets.reserve(links_by_target.size());
  for (const auto& [target, _] : links_by_target) targets.push_back(target);
  std::sort(targets.begin(), targets.end());

  // Aliases carry their target's bytes verbatim: byte-identical definitions are
  // what let the importer collapse them onto one glossary blob by hash
  // (BUG-1665), so this must stay a faithful copy, not a reference.
  std::vector<bool> resolved(links.size(), false);
  extract_records(data, size, idx, targets, [&](size_t ki, const uint8_t* rec, size_t len) {
    auto it = links_by_target.find(ki);
    if (it == links_by_target.end()) return;
    std::string definition = to_text(rec, len);
    for (size_t pos : it->second) {
      sink(std::string(idx.keys[links[pos].key_index].headword), std::string(definition));
      resolved[pos] = true;
    }
  });

  // A redirect whose target is dangling, circular or unreadable keeps its
  // "@@@LINK=" body -- import_mdx drops those, and parse() reports them exactly
  // as the old whole-table resolution left them.
  for (size_t pos = 0; pos < links.size(); pos++) {
    if (resolved[pos]) continue;
    sink(std::string(idx.keys[links[pos].key_index].headword), "@@@LINK=" + links[pos].target);
  }

  return meta;
}

MdxResult mdx_reader::parse(const uint8_t* data, size_t size) {
  MdxResult result;
  MdxMeta meta = parse_streaming(data, size, [&](std::string&& key, std::string&& definition) {
    result.entries.push_back({std::move(key), std::move(definition)});
  });
  result.title = std::move(meta.title);
  result.encoding = std::move(meta.encoding);
  result.version_major = meta.version_major;
  result.version_minor = meta.version_minor;
  return result;
}

void mdx_reader::parse_mdd_streaming(const uint8_t* data, size_t size, const MddSink& sink) {
  ContainerIndex idx = parse_container_index(data, size);

  // Each record slice is a raw binary file (image/audio/css/font); the key is
  // its path. Keep bytes verbatim -- no transcoding, no trailing-NUL stripping
  // (a PNG/JPEG legitimately ends in NUL bytes), no @@@LINK resolution.
  stream_records(data, size, idx, [&](size_t ki, const uint8_t* rec, size_t len) {
    sink(std::move(idx.keys[ki].headword), rec, len);
    return true;
  });
}

std::vector<MddEntry> mdx_reader::parse_mdd(const uint8_t* data, size_t size) {
  std::vector<MddEntry> out;
  parse_mdd_streaming(data, size, [&](std::string&& path, const uint8_t* blob, size_t len) {
    out.push_back(MddEntry{std::move(path), std::string(reinterpret_cast<const char*>(blob), len)});
  });
  return out;
}

std::string mdx_reader::decode_header_entities(std::string_view value) {
  std::string out;
  out.reserve(value.size());
  auto append_utf8 = [&out](uint32_t cp) {
    if (cp == 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) cp = 0xFFFD;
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
  };
  size_t i = 0;
  while (i < value.size()) {
    const char c = value[i];
    if (c != '&') {
      out.push_back(c);
      i++;
      continue;
    }
    const size_t semi = value.find(';', i + 1);
    // 实体名最长也就十来个字符；太远的 `;` 不是这个 `&` 的。
    if (semi == std::string_view::npos || semi - i > 12) {
      out.push_back(c);
      i++;
      continue;
    }
    const std::string_view name = value.substr(i + 1, semi - i - 1);
    bool done = true;
    if (name == "lt") {
      out.push_back('<');
    } else if (name == "gt") {
      out.push_back('>');
    } else if (name == "amp") {
      out.push_back('&');
    } else if (name == "quot") {
      out.push_back('"');
    } else if (name == "apos") {
      out.push_back('\'');
    } else if (name.size() >= 2 && name[0] == '#') {
      const bool hex = name[1] == 'x' || name[1] == 'X';
      const std::string_view digits = name.substr(hex ? 2 : 1);
      uint32_t cp = 0;
      bool ok = !digits.empty();
      for (char d : digits) {
        uint32_t v;
        if (d >= '0' && d <= '9') {
          v = static_cast<uint32_t>(d - '0');
        } else if (hex && d >= 'a' && d <= 'f') {
          v = static_cast<uint32_t>(d - 'a' + 10);
        } else if (hex && d >= 'A' && d <= 'F') {
          v = static_cast<uint32_t>(d - 'A' + 10);
        } else {
          ok = false;
          break;
        }
        cp = cp * (hex ? 16 : 10) + v;
        if (cp > 0x10FFFF) {
          ok = false;
          break;
        }
      }
      if (ok) {
        append_utf8(cp);
      } else {
        done = false;
      }
    } else {
      done = false;
    }
    if (done) {
      i = semi + 1;
    } else {
      out.push_back(c);
      i++;
    }
  }
  return out;
}
