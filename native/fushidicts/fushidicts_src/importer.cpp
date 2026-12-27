#include "fushidicts/importer.hpp"
#include "fushidicts/media_path.hpp"

#include <ankerl/unordered_dense.h>
#include <xxh3.h>
#define ZDICT_STATIC_LINKING_ONLY
#include <zdict.h>
#include <zstd.h>

#include <algorithm>
#include <array>
#include <cstdio>
#include <cstdlib>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <deque>
#include <filesystem>
#include <fstream>
#include <future>
#include <limits>
#include <map>
#include <memory>
#include <optional>
#include <sstream>
#include <stdexcept>
#include <span>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#include "hash/bloom.hpp"
#include "hash/dict_index.hpp"
#include "hash/hash.hpp"
#include "hash/key_index.hpp"
#include "json/meta_record.hpp"
#include "json/yomitan_parser.hpp"
#include "mdx/mdx_reader.hpp"
#include "util/mdx_key_compare.hpp"
#include "util/parallel_batch.hpp"
#include "memory/memory.hpp"
#include "stardict/stardict_reader.hpp"
#include "hash/headword_index.hpp"
#include "fushidicts/headword_browser.hpp"
#include "util/dict_marker.hpp"
#include "util/fs_utf8.hpp"
#include "util/import_breadcrumb.hpp"
#include "util/redirect_glossary.hpp"
#include "util/scope_sources.hpp"
#include "util/single_byte_encoding.hpp"
#include "util/term_rules_flag.hpp"
#include "zip/zip.hpp"

#include "fushidicts/platform.hpp"
#include <utf8.h>

namespace {

// Resource limits to prevent OOM from malicious or huge dictionaries.
static constexpr size_t kMaxEntriesPerBank = 1'000'000;
static constexpr size_t kMaxTotalEntries = 10'000'000;
static constexpr size_t kMaxDataBufferBytes = 1024 * 1024 * 1024;       // 1 GB
static constexpr size_t kMaxGlossarySizeBytes = 10 * 1024 * 1024;       // 10 MB uncompressed

struct Files {
  std::vector<int> term_banks;
  std::vector<int> kanji_banks;
  std::vector<int> meta_banks;
  std::vector<int> tag_banks;
  std::vector<int> media_files;
};

struct ProcessedFile {
  std::vector<char> data;
  std::vector<std::pair<uint64_t, uint64_t>> offsets;
  ankerl::unordered_dense::map<uint64_t, std::vector<char>> glossaries;
  std::vector<std::pair<uint64_t, uint64_t>> glossary_offsets;
  size_t count = 0;
  size_t freq_count = 0;
  size_t pitch_count = 0;
  std::string_view first_meta_type;
  // Any written term record carried a non-empty `rules` (POS) string. Folded
  // into ImportResult::term_rules_present and persisted as term_rules.flag.
  bool rules_present = false;
  // Any compressed glossary of this bank is a pure dictionary-deinflection
  // redirect (util/redirect_glossary.hpp). Folded into
  // ImportResult::redirect_glossary_present and persisted as
  // redirect_glossary.flag.
  bool redirects_present = false;
};

void setup_stream_exceptions(std::ofstream& stream) { stream.exceptions(std::ios::failbit | std::ios::badbit); }

// FUSHIDICTS_LEGACY_INDEX=1：按改动前的格式导入——旧式 hash.table + bloom.filter（每个
// 键都写 offset 表）、meta 记录一律 type 1 原样 JSON。用途：测试里造「存量词典」（升级
// 等价、旧式回退），以及覆盖「key.index 装不下（超 4 GiB）→ 旧式」那条回退路径的读侧。
// 用环境变量而不是导入选项：与 FUSHIDICTS_BLOB_WINDOWED 同一种开关，不改导入 API / FFI，
// 整套原生测试也能不改代码地对旧格式跑一遍。每次导入时读一次。
bool legacy_index_forced() {
  const char* v = std::getenv("FUSHIDICTS_LEGACY_INDEX");
  return v != nullptr && std::string_view(v) == "1";
}

// Failure-path cleanup (BUG-2952). It runs *after* a failed import -- often a
// failed import on a full disk -- so it must never throw: the throwing
// std::filesystem::remove_all overload, and on Windows even building the path
// from a title that is not valid UTF-8, used to turn a clean "import failed"
// into an exception escaping the importer with the half-written directory
// left behind.
void remove_tree_quietly(const std::string& base, const std::string& child = {}) noexcept {
  try {
    std::filesystem::path p = fushi::fs_path(base);
    if (!child.empty()) p /= fushi::fs_path(child);
    std::error_code ec;
    std::filesystem::remove_all(p, ec);
  } catch (...) {
  }
}

Files get_files(const Zip& zip) {
  Files files;
  for (int i = 0; i < static_cast<int>(zip.entries.size()); i++) {
    // Logical (dictionary-relative) name: a dictionary re-zipped with a wrapper
    // directory stores "MyDict/term_bank_1.json", and matching the raw name sent
    // every bank into media_files, leaving offsets empty -> "empty dictionary".
    const std::string_view name = zip.logical_name(i);
    if (name.empty() || name.back() == '/' || is_packaging_noise(name)) {
      continue;  // BUG-2053: "__MACOSX/..." / ".DS_Store" are not dictionary media
    }

    if (name.starts_with("term_bank_")) {
      files.term_banks.push_back(i);
    } else if (name.starts_with("kanji_bank_")) {
      files.kanji_banks.push_back(i);
    } else if (name.starts_with("term_meta_bank_") || name.starts_with("kanji_meta_bank_")) {
      files.meta_banks.push_back(i);
    } else if (name.starts_with("tag_bank_")) {
      files.tag_banks.push_back(i);
    } else if (!(name == "styles.css" || name == "index.json")) {
      files.media_files.push_back(i);
    }
  }
  return files;
}

std::string_view detect_type(const ImportResult& result, std::string_view meta_type) {
  if (result.term_count != 0) return "term";
  if (result.kanji_count != 0) return "kanji";
  return meta_type.empty() ? "term" : meta_type;
}

template <typename T>
void write_val(std::vector<char>& out, T value) {
  const size_t old_size = out.size();
  out.resize(old_size + sizeof(T));
  std::memcpy(out.data() + old_size, &value, sizeof(T));
}

void write_str(std::vector<char>& out, std::string_view value) {
  if (value.empty()) {
    return;
  }
  const size_t old_size = out.size();
  out.resize(old_size + value.size());
  std::memcpy(out.data() + old_size, value.data(), value.size());
}

void write_bytes(std::vector<char>& out, const void* data, size_t n) {
  const size_t old_size = out.size();
  out.resize(old_size + n);
  std::memcpy(out.data() + old_size, data, n);
}

void radix_sort(std::vector<std::pair<uint64_t, uint64_t>>& offsets) {
  if (offsets.size() < 2) {
    return;
  }

  const size_t n = offsets.size();
  const size_t num_threads = std::max<size_t>(1, std::thread::hardware_concurrency());
  std::vector<std::pair<uint64_t, uint64_t>> temp(n);
  auto* src = &offsets;
  auto* dst = &temp;

  std::vector<std::array<size_t, 65536>> local_counts(num_threads);
  auto global_count = std::make_unique<std::array<size_t, 65536>>();
  auto global_pos = std::make_unique<std::array<size_t, 65536>>();

  for (uint32_t shift = 0; shift < 64; shift += 16) {
    const size_t chunk = (n + num_threads - 1) / num_threads;
    std::vector<std::future<void>> futures;
    for (size_t t = 0; t < num_threads; t++) {
      const size_t begin = t * chunk;
      const size_t end = std::min(begin + chunk, n);
      if (begin >= n) {
        break;
      }

      local_counts[t].fill(0);
      futures.push_back(std::async(std::launch::async, [src, shift, begin, end, &local_counts, t]() {
        for (size_t i = begin; i < end; i++) {
          local_counts[t][((*src)[i].first >> shift) & 0xffff]++;
        }
      }));
    }
    for (auto& future : futures) {
      future.get();
    }

    global_count->fill(0);
    for (size_t t = 0; t < futures.size(); t++) {
      for (size_t bucket = 0; bucket < 65536; bucket++) {
        (*global_count)[bucket] += local_counts[t][bucket];
      }
    }

    global_pos->fill(0);
    size_t total = 0;
    for (size_t bucket = 0; bucket < 65536; bucket++) {
      (*global_pos)[bucket] = total;
      total += (*global_count)[bucket];
    }

    std::vector<std::array<size_t, 65536>> thread_pos(futures.size());
    for (size_t bucket = 0; bucket < 65536; bucket++) {
      size_t pos = (*global_pos)[bucket];
      for (size_t t = 0; t < futures.size(); t++) {
        thread_pos[t][bucket] = pos;
        pos += local_counts[t][bucket];
      }
    }

    std::vector<std::future<void>> scatter_futures;
    for (size_t t = 0; t < futures.size(); t++) {
      const size_t begin = t * chunk;
      const size_t end = std::min(begin + chunk, n);
      scatter_futures.push_back(std::async(std::launch::async, [src, dst, shift, begin, end, &thread_pos, t]() {
        for (size_t i = begin; i < end; i++) {
          const size_t bucket = ((*src)[i].first >> shift) & 0xffff;
          (*dst)[thread_pos[t][bucket]++] = (*src)[i];
        }
      }));
    }
    for (auto& future : scatter_futures) {
      future.get();
    }

    std::swap(src, dst);
  }
}

// 上游 8993838：导入时从第一个 term bank 采样（≤2MB、<8 样本放弃）、
// ZDICT_optimizeTrainFromBuffer_fastCover 训练 ≤110KB 的 zstd dictionary。
// 短 glossary 的压缩率显著受益（跨条目共享统计模型）。只训 term bank——
// meta/kanji 记录数少、收益低，且上游注明可能反噬查询性能。
std::vector<char> train_zstd_dict(const Zip& zip, const Files& files, bool low_ram) {
  if (files.term_banks.empty()) {
    return {};
  }

  const std::string content = zip.read(files.term_banks[0]);
  std::vector<Term> terms;
  if (!yomitan_parser::parse_term_bank(content, terms)) {
    return {};
  }

  size_t bank_bytes = 0;
  for (const auto& term : terms) {
    bank_bytes += term.glossary.str.size();
  }

  std::vector<char> samples;
  std::vector<size_t> sizes;
  constexpr size_t max_sample_bytes = 2L * 1024 * 1024;
  const size_t step = std::max<size_t>(1, bank_bytes / max_sample_bytes);
  for (size_t i = 0; i < terms.size() && samples.size() < max_sample_bytes; i += step) {
    write_str(samples, terms[i].glossary.str);
    sizes.push_back(terms[i].glossary.str.size());
  }

  if (sizes.size() < 8) {
    return {};
  }

  ZDICT_fastCover_params_t params = {};
  params.d = 8;
  params.steps = 4;
  params.splitPoint = 1.0;
  params.nbThreads = low_ram ? 1 : std::max<unsigned int>(1, std::thread::hardware_concurrency());

  std::vector<char> dict(static_cast<size_t>(110 * 1024));
  const size_t dict_size = ZDICT_optimizeTrainFromBuffer_fastCover(
      dict.data(), dict.size(), samples.data(), sizes.data(), static_cast<unsigned>(sizes.size()), &params);
  if (ZDICT_isError(dict_size)) {
    return {};
  }

  dict.resize(dict_size);
  return dict;
}

ProcessedFile process_term_bank(const std::string& content, const ZSTD_CDict* cdict) {
  ProcessedFile processed;
  if (content.empty()) {
    return processed;
  }

  std::vector<Term> out;
  if (!yomitan_parser::parse_term_bank(content, out)) {
    return processed;
  }

  std::vector<char> compressed;
  ZSTD_CCtx* cctx = ZSTD_createCCtx();
  if (!cctx) {
    return processed;
  }
  // cdict 为空时 refCDict(nullptr) 即清除引用，退回普通压缩。
  ZSTD_CCtx_refCDict(cctx, cdict);

  for (auto& term : out) {
    if (processed.data.size() > kMaxDataBufferBytes) {
      FUSHI_LOGW("term bank data buffer exceeded %zu bytes, stopping", kMaxDataBufferBytes);
      break;
    }
    if (processed.count >= kMaxEntriesPerBank) {
      FUSHI_LOGW("term bank entry count exceeded %zu, stopping", kMaxEntriesPerBank);
      break;
    }

    const std::string_view glossary = term.glossary.str;
    if (glossary.size() > kMaxGlossarySizeBytes) {
      FUSHI_LOGW("glossary too large (%zu bytes), skipping entry", glossary.size());
      continue;
    }

    uint64_t glossary_hash = XXH3_64bits(glossary.data(), glossary.size());
    auto it = processed.glossaries.find(glossary_hash);
    if (it == processed.glossaries.end()) {
      const size_t bound = ZSTD_compressBound(glossary.size());
      compressed.resize(bound);
      const size_t compressed_size = ZSTD_compress2(cctx, compressed.data(), bound, glossary.data(), glossary.size());
      if (ZSTD_isError(compressed_size)) {
        ZSTD_freeCCtx(cctx);
        throw std::runtime_error("failed to compress glossary");
      }
      compressed.resize(compressed_size);
      processed.glossaries.emplace(glossary_hash, compressed);
      // 与查询期同一判据（util/redirect_glossary.hpp）。宁多勿少：后面因 tags 过长
      // 被跳过的条目也算进来只会让读侧照旧检测，不会漏掉真重定向。
      if (!processed.redirects_present && fushi::redirect_glossary::is_redirect(glossary)) {
        processed.redirects_present = true;
      }
    }

    uint64_t offset = processed.data.size();
    uint32_t blob_size = static_cast<uint32_t>(processed.glossaries[glossary_hash].size());
    std::string_view expr = term.expression;
    std::string_view reading = term.reading.empty() ? expr : term.reading.view();
    std::string_view definition_tags = term.definition_tags ? term.definition_tags->view() : std::string_view{};

    if (expr.size() > std::numeric_limits<uint16_t>::max()) {
      FUSHI_LOGW("expression too long (%zu bytes), skipping entry", expr.size());
      continue;
    }
    if (reading.size() > std::numeric_limits<uint16_t>::max()) {
      FUSHI_LOGW("reading too long (%zu bytes), skipping entry", reading.size());
      continue;
    }
    if (definition_tags.size() > std::numeric_limits<uint8_t>::max() ||
        term.rules.size() > std::numeric_limits<uint8_t>::max() ||
        term.term_tags.size() > std::numeric_limits<uint8_t>::max()) {
      FUSHI_LOGW("tags/rules too long, skipping entry");
      continue;
    }

    write_val<uint8_t>(processed.data, 0);
    write_val<uint16_t>(processed.data, static_cast<uint16_t>(expr.size()));
    write_str(processed.data, expr);
    write_val<uint16_t>(processed.data, static_cast<uint16_t>(reading.size()));
    write_str(processed.data, reading);

    uint64_t glossary_offset = processed.data.size();
    write_val<uint64_t>(processed.data, 0);
    write_val<uint32_t>(processed.data, blob_size);
    processed.glossary_offsets.emplace_back(glossary_hash, glossary_offset);

    write_val<uint8_t>(processed.data, static_cast<uint8_t>(definition_tags.size()));
    write_str(processed.data, definition_tags);
    write_val<uint8_t>(processed.data, static_cast<uint8_t>(term.rules.size()));
    write_str(processed.data, term.rules);
    if (!term.rules.empty()) {
      processed.rules_present = true;
    }
    write_val<uint8_t>(processed.data, static_cast<uint8_t>(term.term_tags.size()));
    write_str(processed.data, term.term_tags);
    // v2 term 记录追加段（上游 909c854）：Yomitan score，排序信号（JMdict 系词典
    // 用它区分常用/罕用词形）。v1 读侧到 term_tags 结束，v2 读侧版本门控读取。
    write_val<int32_t>(processed.data, static_cast<int32_t>(term.score));

    processed.offsets.emplace_back(XXH3_64bits(expr.data(), expr.size()), offset);
    if (reading != expr) {
      processed.offsets.emplace_back(XXH3_64bits(reading.data(), reading.size()), offset);
    }
    processed.count++;
  }
  ZSTD_freeCCtx(cctx);

  return processed;
}

// [preparse]：freq / pitch / ipa 在这里解析成 type 3 记录（json/meta_record.hpp），解析
// 不了的照旧 type 1；为假时一律 type 1（旧式导入）。
ProcessedFile process_meta_bank(const std::string& content, bool preparse) {
  ProcessedFile processed;
  if (content.empty()) {
    return processed;
  }

  std::vector<Meta> out;
  if (!yomitan_parser::parse_meta_bank(content, out)) {
    return processed;
  }

  for (auto& meta : out) {
    if (processed.data.size() > kMaxDataBufferBytes) {
      FUSHI_LOGW("meta bank data buffer exceeded %zu bytes, stopping", kMaxDataBufferBytes);
      break;
    }
    if (processed.count >= kMaxEntriesPerBank) {
      FUSHI_LOGW("meta bank entry count exceeded %zu, stopping", kMaxEntriesPerBank);
      break;
    }

    uint64_t offset = processed.data.size();
    std::string_view expr = meta.expression;
    std::string_view mode = meta.mode;
    std::string_view data = meta.data.str;

    meta_record::append(processed.data, expr, mode, data, preparse);

    processed.offsets.emplace_back(XXH3_64bits(expr.data(), expr.size()), offset);
    processed.count++;
    if (mode == "freq") {
      if (processed.first_meta_type.empty()) processed.first_meta_type = "frequency";
      processed.freq_count++;
    } else if (mode == "pitch" || mode == "ipa") {
      if (processed.first_meta_type.empty()) processed.first_meta_type = "pitch";
      processed.pitch_count++;
    }
  }

  return processed;
}

// ---------------------------------------------------------------------------
// S0 binary contract -- kanji record (type byte == 2).
//
// Kanji records live in the SAME blobs.bin and share the SAME hash.table /
// bloom.filter index as term (type 0) and meta (type 1) records. The hash key
// is xxh3(character). Layout (little-endian, mirrors the term layout so the
// existing build_offset_index / query plumbing is reused unchanged):
//
//   [u8  = 2]                       record type tag (term=0 / meta=1 / kanji=2)
//   [u16 char_len][char bytes]      single kanji, UTF-8
//   [u16 ony_len ][onyomi bytes]    onyomi (space-separated, as in Yomitan)
//   [u16 kun_len ][kunyomi bytes]   kunyomi (space-separated)
//   [u8  rad_len ][radical bytes]   radical from stats (may be empty)
//   [u16 strokes ]                  stroke count from stats (0 == unknown)
//   [u8  tags_len][tags bytes]      kanji tags (space-separated, may be empty)
//   [u64 meanings_offset][u32 meanings_blob_size]
//                                   meanings joined by newline, ZSTD-compressed,
//                                   pooled in the shared glossary blob region
//                                   (identical mechanism as term glossaries).
//   -- v2 only (marker .fushidicts_2), appended after the meanings pair --
//   [u8 stat_count] then per stat:  [u8 key_len][key][u16 val_len][val]
//                                   full stats key/value pairs (JLPT, grade,
//                                   freq, ...) minus the radical/strokes keys
//                                   already extracted above (借鉴上游 64afa2f 的
//                                   stats 保留能力). v1 readers never touch this
//                                   region; v2 readers gate on the dict-level
//                                   format version, so v1 records stay readable.
//
// meanings are joined with newline because Yomitan kanji meanings are
// single-line phrases; the reader splits them back on newline.
// ---------------------------------------------------------------------------

}  // end anonymous namespace (reopened below) -- glz::meta must be at global scope

// Stats{} is an open-ended object whose key names differ per dictionary. Pull
// the two fields the UI needs (radical, stroke count) by trying the common
// KANJIDIC-derived key names; missing keys are tolerated. Defined at global
// scope so its glz::meta specialization is not in an anonymous namespace.
struct KanjiStats {
  std::optional<JsonText> radical;
  std::optional<JsonText> rad;
  std::optional<JsonText> kangxi_radical;
  std::optional<JsonText> strokes;
  std::optional<JsonText> stroke_count;
};

template <>
struct glz::meta<KanjiStats> {
  using T = KanjiStats;
  static constexpr auto value = object("radical", &T::radical, "rad", &T::rad, "kangxi_radical", &T::kangxi_radical,
                                       "strokes", &T::strokes, "stroke count", &T::stroke_count);
};

namespace {

// Parse the raw stats blob for radical (string) and stroke count (uint16).
void extract_kanji_stats(std::string_view stats_json, JsonText& radical_out, uint16_t& strokes_out) {
  radical_out = {};
  strokes_out = 0;
  if (stats_json.empty()) {
    return;
  }
  KanjiStats stats;
  auto error = glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = false}>(stats, stats_json);
  if (error) {
    return;
  }
  if (stats.radical.has_value() && !stats.radical->empty()) {
    radical_out = std::move(*stats.radical);
  } else if (stats.rad.has_value() && !stats.rad->empty()) {
    radical_out = std::move(*stats.rad);
  } else if (stats.kangxi_radical.has_value() && !stats.kangxi_radical->empty()) {
    radical_out = std::move(*stats.kangxi_radical);
  }
  std::string_view strokes_str;
  if (stats.strokes.has_value()) {
    strokes_str = *stats.strokes;
  } else if (stats.stroke_count.has_value()) {
    strokes_str = *stats.stroke_count;
  }
  if (!strokes_str.empty()) {
    unsigned long parsed = 0;
    for (char c : strokes_str) {
      if (c < 0x30 || c > 0x39) {
        break;
      }
      parsed = parsed * 10 + static_cast<unsigned long>(c - 0x30);
      if (parsed > std::numeric_limits<uint16_t>::max()) {
        parsed = std::numeric_limits<uint16_t>::max();
        break;
      }
    }
    strokes_out = static_cast<uint16_t>(parsed);
  }
}

// 收集 stats 里 radical/strokes 之外的全部键值对（值归一成字符串：带引号的经
// glaze 反转义，数字/布尔保留原 token）。std::map 使键有序稳定；展示排序本就由
// UI/tag 元数据决定，不依赖 bank 原始顺序。
std::vector<std::pair<std::string, std::string>> collect_kanji_stats(std::string_view stats_json) {
  std::vector<std::pair<std::string, std::string>> out;
  if (stats_json.empty()) {
    return out;
  }
  std::map<std::string, glz::raw_json_view> raw;
  auto error = glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = false}>(raw, stats_json);
  if (error) {
    return out;
  }
  for (auto& [key, val] : raw) {
    if (key == "radical" || key == "rad" || key == "kangxi_radical" || key == "strokes" || key == "stroke count") {
      continue;  // 已提取进专用字段，避免重复
    }
    if (key.empty() || key.size() > std::numeric_limits<uint8_t>::max()) {
      continue;
    }
    std::string value;
    std::string_view token = val.str;
    if (!token.empty() && token.front() == 0x22) {
      if (glz::read_json(value, token)) {
        continue;
      }
    } else {
      value.assign(token);
    }
    if (value.size() > std::numeric_limits<uint16_t>::max()) {
      continue;
    }
    out.emplace_back(key, std::move(value));
    if (out.size() >= std::numeric_limits<uint8_t>::max()) {
      break;
    }
  }
  return out;
}

ProcessedFile process_kanji_bank(const std::string& content) {
  ProcessedFile processed;
  if (content.empty()) {
    return processed;
  }

  std::vector<Kanji> out;
  size_t skipped = 0;
  if (!yomitan_parser::parse_kanji_bank(content, out, &skipped)) {
    FUSHI_LOGW("kanji bank is not a JSON array, skipping the bank");
    return processed;
  }
  if (skipped > 0) {
    FUSHI_LOGW("kanji bank: skipped %zu malformed entries", skipped);
  }

  std::vector<char> compressed;
  ZSTD_CCtx* cctx = ZSTD_createCCtx();
  if (!cctx) {
    return processed;
  }

  for (auto& kanji : out) {
    if (processed.data.size() > kMaxDataBufferBytes) {
      FUSHI_LOGW("kanji bank data buffer exceeded %zu bytes, stopping", kMaxDataBufferBytes);
      break;
    }
    if (processed.count >= kMaxEntriesPerBank) {
      FUSHI_LOGW("kanji bank entry count exceeded %zu, stopping", kMaxEntriesPerBank);
      break;
    }

    std::string_view character = kanji.character;
    if (character.empty()) {
      continue;
    }
    if (character.size() > std::numeric_limits<uint16_t>::max() ||
        kanji.onyomi.size() > std::numeric_limits<uint16_t>::max() ||
        kanji.kunyomi.size() > std::numeric_limits<uint16_t>::max() ||
        kanji.tags.size() > std::numeric_limits<uint8_t>::max()) {
      FUSHI_LOGW("kanji field too long, skipping entry");
      continue;
    }

    std::string meanings_joined;
    for (size_t i = 0; i < kanji.meanings.size(); i++) {
      if (i) {
        meanings_joined.push_back(static_cast<char>(0x0a));
      }
      meanings_joined.append(kanji.meanings[i]);
    }
    if (meanings_joined.size() > kMaxGlossarySizeBytes) {
      FUSHI_LOGW("kanji meanings too large (%zu bytes), skipping entry", meanings_joined.size());
      continue;
    }

    uint64_t meanings_hash = XXH3_64bits(meanings_joined.data(), meanings_joined.size());
    auto it = processed.glossaries.find(meanings_hash);
    if (it == processed.glossaries.end()) {
      const size_t bound = ZSTD_compressBound(meanings_joined.size());
      compressed.resize(bound);
      const size_t compressed_size =
          ZSTD_compressCCtx(cctx, compressed.data(), bound, meanings_joined.data(), meanings_joined.size(), 0);
      if (ZSTD_isError(compressed_size)) {
        ZSTD_freeCCtx(cctx);
        throw std::runtime_error("failed to compress kanji meanings");
      }
      compressed.resize(compressed_size);
      processed.glossaries.emplace(meanings_hash, compressed);
    }

    JsonText radical;
    uint16_t strokes = 0;
    extract_kanji_stats(kanji.stats.str, radical, strokes);
    if (radical.size() > std::numeric_limits<uint8_t>::max()) {
      radical = {};
    }

    uint64_t offset = processed.data.size();
    uint32_t blob_size = static_cast<uint32_t>(processed.glossaries[meanings_hash].size());

    write_val<uint8_t>(processed.data, 2);
    write_val<uint16_t>(processed.data, static_cast<uint16_t>(character.size()));
    write_str(processed.data, character);
    write_val<uint16_t>(processed.data, static_cast<uint16_t>(kanji.onyomi.size()));
    write_str(processed.data, kanji.onyomi);
    write_val<uint16_t>(processed.data, static_cast<uint16_t>(kanji.kunyomi.size()));
    write_str(processed.data, kanji.kunyomi);
    write_val<uint8_t>(processed.data, static_cast<uint8_t>(radical.size()));
    write_str(processed.data, radical);
    write_val<uint16_t>(processed.data, strokes);
    write_val<uint8_t>(processed.data, static_cast<uint8_t>(kanji.tags.size()));
    write_str(processed.data, kanji.tags);

    uint64_t meanings_offset_pos = processed.data.size();
    write_val<uint64_t>(processed.data, 0);
    write_val<uint32_t>(processed.data, blob_size);
    processed.glossary_offsets.emplace_back(meanings_hash, meanings_offset_pos);

    // v2 stats 追加段（见上方 S0 契约注释）。
    const auto stats_kv = collect_kanji_stats(kanji.stats.str);
    write_val<uint8_t>(processed.data, static_cast<uint8_t>(stats_kv.size()));
    for (const auto& [stat_key, stat_value] : stats_kv) {
      write_val<uint8_t>(processed.data, static_cast<uint8_t>(stat_key.size()));
      write_str(processed.data, stat_key);
      write_val<uint16_t>(processed.data, static_cast<uint16_t>(stat_value.size()));
      write_str(processed.data, stat_value);
    }

    processed.offsets.emplace_back(XXH3_64bits(character.data(), character.size()), offset);
    processed.count++;
  }
  ZSTD_freeCCtx(cctx);

  return processed;
}

void write_kanji(std::ofstream& file, std::vector<std::pair<uint64_t, uint64_t>>& offsets, const Zip& zip,
                 const std::vector<int>& files, uint64_t& write_offset, ImportResult& result, bool low_ram,
                 ankerl::unordered_dense::map<uint64_t, uint64_t>& glossaries,
                 const std::string& breadcrumb_dir) {
  if (files.empty()) {
    return;
  }

  size_t max_threads =
      low_ram ? 2 : std::max<size_t>(4, static_cast<const unsigned long>(std::thread::hardware_concurrency()) + 4);
  std::deque<std::future<ProcessedFile>> threads;

  bool limit_reached = false;
  auto write_processed = [&](ProcessedFile&& processed) {
    if (processed.data.empty() || limit_reached) {
      return;
    }
    if (result.kanji_count + processed.count > kMaxTotalEntries) {
      FUSHI_LOGW("total kanji entries would exceed %zu, stopping import of further banks", kMaxTotalEntries);
      limit_reached = true;
      return;
    }

    std::vector<char> meanings_buf;
    for (auto& [hash, compressed] : processed.glossaries) {
      auto [it, inserted] = glossaries.try_emplace(hash, write_offset);
      if (inserted) {
        write_bytes(meanings_buf, compressed.data(), compressed.size());
        write_offset += compressed.size();
      }
    }
    if (!meanings_buf.empty()) {
      file.write(meanings_buf.data(), static_cast<std::streamsize>(meanings_buf.size()));
    }

    for (auto& [hash, pos] : processed.glossary_offsets) {
      uint64_t meanings_offset = glossaries[hash];
      std::memcpy(processed.data.data() + pos, &meanings_offset, sizeof(uint64_t));
    }

    file.write(processed.data.data(), static_cast<std::streamsize>(processed.data.size()));

    for (auto& [hash, offset] : processed.offsets) {
      offsets.emplace_back(hash, offset + write_offset);
    }

    write_offset += processed.data.size();
    result.kanji_count += processed.count;
  };

  int bank_seq = 0;
  for (int file_index : files) {
    // Main (serial) import thread: record the bank we are about to submit before
    // fanning out decompression to a worker. If a worker hard-crashes (SEH), the
    // last breadcrumb pins the crash to this bank +/- the concurrency window.
    fushi::import_breadcrumb::set(breadcrumb_dir,
                                  "yomitan: kanji_bank #" + std::to_string(bank_seq++) + " / " +
                                      zip.entries[file_index].name);
    threads.push_back(
        std::async(std::launch::async, [&zip, file_index]() { return process_kanji_bank(zip.read(file_index)); }));

    if (threads.size() == max_threads) {
      write_processed(threads.front().get());
      threads.pop_front();
    }
  }

  while (!threads.empty()) {
    write_processed(threads.front().get());
    threads.pop_front();
  }
}

void write_terms(std::ofstream& file, std::vector<std::pair<uint64_t, uint64_t>>& offsets, const Zip& zip,
                 const std::vector<int>& files, uint64_t& write_offset, ImportResult& result, bool low_ram,
                 const std::string& breadcrumb_dir, const ZSTD_CDict* cdict) {
  if (files.empty()) {
    return;
  }

  size_t max_threads =
      low_ram ? 2 : std::max<size_t>(4, static_cast<const unsigned long>(std::thread::hardware_concurrency()) + 4);
  std::deque<std::future<ProcessedFile>> threads;

  bool limit_reached = false;
  ankerl::unordered_dense::map<uint64_t, uint64_t> glossaries;
  auto write_processed = [&](ProcessedFile&& processed) {
    if (processed.data.empty() || limit_reached) {
      return;
    }
    if (result.term_count + processed.count > kMaxTotalEntries) {
      FUSHI_LOGW("total term entries would exceed %zu, stopping import of further banks", kMaxTotalEntries);
      limit_reached = true;
      return;
    }

    std::vector<char> glossary_buf;
    for (auto& [hash, compressed] : processed.glossaries) {
      auto [it, inserted] = glossaries.try_emplace(hash, write_offset);
      if (inserted) {
        write_bytes(glossary_buf, compressed.data(), compressed.size());
        write_offset += compressed.size();
      }
    }
    if (!glossary_buf.empty()) {
      file.write(glossary_buf.data(), static_cast<std::streamsize>(glossary_buf.size()));
    }

    for (auto& [hash, pos] : processed.glossary_offsets) {
      uint64_t glossary_offset = glossaries[hash];
      std::memcpy(processed.data.data() + pos, &glossary_offset, sizeof(uint64_t));
    }

    file.write(processed.data.data(), static_cast<std::streamsize>(processed.data.size()));

    for (auto& [hash, offset] : processed.offsets) {
      offsets.emplace_back(hash, offset + write_offset);
    }

    write_offset += processed.data.size();
    result.term_count += processed.count;
    if (processed.rules_present) {
      result.term_rules_present = true;
    }
    if (processed.redirects_present) {
      result.redirect_glossary_present = true;
    }
  };

  int bank_seq = 0;
  for (int file_index : files) {
    fushi::import_breadcrumb::set(breadcrumb_dir,
                                  "yomitan: term_bank #" + std::to_string(bank_seq++) + " / " +
                                      zip.entries[file_index].name);
    threads.push_back(std::async(
        std::launch::async, [&zip, file_index, cdict]() { return process_term_bank(zip.read(file_index), cdict); }));

    if (threads.size() == max_threads) {
      write_processed(threads.front().get());
      threads.pop_front();
    }
  }

  while (!threads.empty()) {
    write_processed(threads.front().get());
    threads.pop_front();
  }
}

std::string_view write_meta(std::ofstream& file, std::vector<std::pair<uint64_t, uint64_t>>& offsets, const Zip& zip,
                            const std::vector<int>& files, uint64_t& write_offset, ImportResult& result, bool low_ram,
                            const std::string& breadcrumb_dir, bool preparse) {
  if (files.empty()) {
    return {};
  }

  std::string_view first_meta_type;
  size_t max_threads =
      low_ram ? 2 : std::max<size_t>(4, static_cast<const unsigned long>(std::thread::hardware_concurrency()) + 4);
  bool limit_reached = false;
  std::deque<std::future<ProcessedFile>> threads;
  auto write_processed = [&](ProcessedFile&& processed) {
    if (processed.data.empty() || limit_reached) {
      return;
    }
    if (result.meta_count + processed.count > kMaxTotalEntries) {
      FUSHI_LOGW("total meta entries would exceed %zu, stopping import of further banks", kMaxTotalEntries);
      limit_reached = true;
      return;
    }

    file.write(processed.data.data(), static_cast<std::streamsize>(processed.data.size()));

    for (auto& [hash, offset] : processed.offsets) {
      offsets.emplace_back(hash, offset + write_offset);
    }

    write_offset += processed.data.size();
    if (first_meta_type.empty()) first_meta_type = processed.first_meta_type;
    result.meta_count += processed.count;
    result.freq_count += processed.freq_count;
    result.pitch_count += processed.pitch_count;
  };

  int bank_seq = 0;
  for (int file_index : files) {
    fushi::import_breadcrumb::set(breadcrumb_dir,
                                  "yomitan: meta_bank #" + std::to_string(bank_seq++) + " / " +
                                      zip.entries[file_index].name);
    threads.push_back(
        std::async(std::launch::async,
                   [&zip, file_index, preparse]() { return process_meta_bank(zip.read(file_index), preparse); }));

    if (threads.size() == max_threads) {
      write_processed(threads.front().get());
      threads.pop_front();
    }
  }

  while (!threads.empty()) {
    write_processed(threads.front().get());
    threads.pop_front();
  }
  return first_meta_type;
}

// 键 → 记录的索引，写在记录之后。[entries] 按键哈希升序、一个键一项；[tables] 是要追加
// 到记录文件末尾的 offset 表 [u32 count][u64 x count]（从 [base] 开始的偏移）。
struct OffsetIndex {
  std::vector<char> tables;
  std::vector<hash::key_index::entry> entries;
};

// 只对应一条记录的键标 single、offset 直接是那条记录，不写 offset 表（key.index 用）；
// 多条记录的键写 offset 表。旧式 hash.table 只认 offset 表，见 without_single。
OffsetIndex build_offset_index(std::vector<std::pair<uint64_t, uint64_t>>& offsets, uint64_t base) {
  OffsetIndex index;
  radix_sort(offsets);
  for (size_t i = 0; i < offsets.size();) {
    size_t j = i + 1;
    while (j < offsets.size() && offsets[j].first == offsets[i].first) {
      j++;
    }
    if (j - i == 1) {
      index.entries.push_back({.hash = offsets[i].first, .offset = offsets[i].second, .single = true});
      i = j;
      continue;
    }
    index.entries.push_back({.hash = offsets[i].first, .offset = base + index.tables.size(), .single = false});
    auto count = static_cast<uint32_t>(j - i);
    write_val<uint32_t>(index.tables, count);
    for (size_t k = i; k < j; ++k) {
      write_val<uint64_t>(index.tables, offsets[k].second);
    }
    i = j;
  }
  return index;
}

// 把 single 的键改回 offset 表（key.index 装不下、退回旧式时用）。结果与改动前的
// build_offset_index（每个键都写 offset 表，按键哈希升序）逐字节相同。
OffsetIndex without_single(const OffsetIndex& in, uint64_t base) {
  OffsetIndex out;
  out.entries.reserve(in.entries.size());
  for (const hash::key_index::entry& e : in.entries) {
    const uint64_t at = base + out.tables.size();
    if (e.single) {
      write_val<uint32_t>(out.tables, 1);
      write_val<uint64_t>(out.tables, e.offset);
    } else {
      const size_t from = static_cast<size_t>(e.offset - base);
      uint32_t count = 0;
      std::memcpy(&count, in.tables.data() + from, sizeof(count));
      const size_t len = sizeof(uint32_t) + static_cast<size_t>(count) * sizeof(uint64_t);
      out.tables.insert(out.tables.end(), in.tables.begin() + static_cast<std::ptrdiff_t>(from),
                        in.tables.begin() + static_cast<std::ptrdiff_t>(from + len));
    }
    out.entries.push_back({.hash = e.hash, .offset = at, .single = false});
  }
  return out;
}

// 词典目录里上一次导入留下的索引文件：key.index 比旧式文件优先，留着就会盖住这次写的
// 旧式索引；blobs3.bin 属于上一次的 key.index。都先删掉。删不掉的 key.index（Windows 上
// 别的引擎正映射着）是硬错误——这次导入的结果会被它盖住。
void remove_previous_index(const std::string& path) {
  for (const std::string_view name :
       {hash::kKeyIndexFile, hash::kRewrittenBlobsFile, hash::kHashTableFile, hash::kBloomFilterFile}) {
    std::error_code ec;
    std::filesystem::remove(fushi::fs_path(hash::dict_file(path, name)), ec);
  }
  std::error_code ec;
  if (std::filesystem::exists(fushi::fs_path(hash::dict_file(path, hash::kKeyIndexFile)), ec)) {
    throw std::runtime_error("could not remove the previous key.index");
  }
}

// 记录写完之后：建索引，并把 offset 表追加到 [blobs]（当前写到 [write_offset]）。
// 优先写 key.index（单记录的键直指记录、不写它的 offset 表）；key.index 装不下这本
// 词典（offset 超 32 位等）时退回旧式 hash.table + bloom.filter。[legacy] 直接走这条
// 回退路径（不试 key.index），所以旧式导入同时覆盖了「超 4 GiB 回退」的写侧。
// 返回 true = 写成了 key.index（完成标记据此选 .fushidicts_3，见 write_import_marker）。
bool write_index(const std::string& path, std::ofstream& blobs, std::vector<std::pair<uint64_t, uint64_t>>& offsets,
                 uint64_t write_offset, bool legacy) {
  remove_previous_index(path);
  OffsetIndex index = build_offset_index(offsets, write_offset);
  std::vector<std::pair<uint64_t, uint64_t>>().swap(offsets);

  if (!legacy && hash::key_index::build_to_file(index.entries, hash::key_index::blobs_file::original,
                                                hash::dict_file(path, hash::kKeyIndexFile))) {
    blobs.write(index.tables.data(), static_cast<std::streamsize>(index.tables.size()));
    return true;
  }
  index = without_single(index, write_offset);
  std::vector<std::pair<uint64_t, uint64_t>> hash_entries;
  hash_entries.reserve(index.entries.size());
  for (const hash::key_index::entry& e : index.entries) {
    hash_entries.emplace_back(e.hash, e.offset);
  }
  std::vector<hash::key_index::entry>().swap(index.entries);
  auto hash_thread = std::async(std::launch::async, [&hash_entries, &path]() {
    hash::linear table;
    table.build_to_file(hash_entries, hash::dict_file(path, hash::kHashTableFile));
    auto hashes = hash_entries | std::views::keys | std::ranges::to<std::vector>();
    hash::bloom::build_to_file(hashes, hash::dict_file(path, hash::kBloomFilterFile));
  });
  blobs.write(index.tables.data(), static_cast<std::streamsize>(index.tables.size()));
  hash_thread.get();
  return false;
}

// 「关于」（spec docs/specs/2026-12-10-mdx-browse-mode.md §3.8）：MDX 头部 Description（已解开
// 一层 XML 实体的 HTML）写成词典目录里的 description.html。
// 源文件导入后不保留，这是唯一能拿到它的时机。没有简介也写一个空文件：没有这个文件的只有老版本
// 导入的词典，界面据此区分「本来就没有」与「重新导入后可见」。写失败不让导入失败。
void write_description(const std::string& path, const std::string& description) {
  const std::string file = path + "/" + std::string(kDescriptionFile);
  (void)memory::remove_file(file);
  std::ofstream out(fushi::fs_path(file), std::ios::binary | std::ios::trunc);
  out.write(description.data(), static_cast<std::streamsize>(description.size()));
  if (!out.good()) {
    out.close();
    (void)memory::remove_file(file);
    FUSHI_LOGW("description.html: write failed, skipped");
  }
}

// 词典自己声明正文按竖排排版的（HeadwordBrowser::traits）。
void write_vertical_flag(const std::string& path) {
  std::ofstream(fushi::fs_path(path + "/" + std::string(kVerticalFlagFile)), std::ios::binary) << '1';
}

// MDX 旁边的 settings.ini 里 `direction = vertical`。
bool declares_vertical(const std::string& settings_ini) {
  std::istringstream lines(settings_ini);
  for (std::string line; std::getline(lines, line);) {
    std::string bare;
    for (const char c : line) {
      if (c != ' ' && c != '\t' && c != '\r') bare.push_back(c >= 'A' && c <= 'Z' ? static_cast<char>(c + 32) : c);
    }
    if (bare == "direction=vertical") return true;
  }
  return false;
}

// 简单词典导入的 headwords.index（spec docs/specs/2026-12-10-mdx-browse-mode.md §3.7）。
// 同目录上一次导入留下的旧文件先删掉（它可能恰好与新 blobs.bin 同大小而被误采信）。
void write_headword_index(const std::string& path) {
  const std::string file = hash::dict_file(path, hash::kHeadwordIndexFile);
  (void)memory::remove_file(file);
  try {
    hash::dict_index index;
    if (!index.open(path)) {
      FUSHI_LOGW("headwords.index: cannot open the index just written, skipped");
      return;
    }
    if (hash::headword_index::build(index, file) == hash::headword_index::build_result::failed) {
      FUSHI_LOGW("headwords.index: build failed, left for ensure_headword_index");
    }
  } catch (const std::exception& e) {
    FUSHI_LOGW("headwords.index: build threw (%s), left for ensure_headword_index", e.what());
  }
}

// 导入的最后一步：写完成标记（util/dict_marker.hpp 的版本阶梯）。[key_index] = 索引写成了
// key.index → .fushidicts_3（文件体记 [record_version]），旧引擎不认、整目录不加载；退回
// 旧式索引的写旧名字，旧引擎照读。同目录里上一次导入留下的别的标记一并删掉，免得旧引擎
// 按旧名字去读这次的 key.index。
void write_import_marker(const std::string& path, bool key_index, int record_version) {
  using namespace fushidicts::dict_marker;
  if (key_index) {
    (void)memory::remove_file(marker_file(path, kV2Marker));
    (void)memory::remove_file(marker_file(path, kV1Marker));
    (void)memory::remove_file(marker_file(path, kLegacyV1Marker));
    if (!write_key_index_marker(path, record_version)) {
      throw std::runtime_error("could not write the import marker");
    }
    return;
  }
  (void)memory::remove_file(marker_file(path, kKeyIndexMarker));
  std::ofstream sui(fushi::fs_path(marker_file(path, record_version >= 2 ? kV2Marker : kV1Marker)), std::ios::binary);
  if (!sui) {
    throw std::runtime_error("could not write the import marker");
  }
}

// Append one media record [u16 path_len][path][u32 blob_size][blob] to `media`,
// recording (normalized_path, record_offset) for the sorted index. Shared by the
// yomitan-zip writer and the .mdd writer so the on-disk media format stays
// byte-identical (the query side binary-searches media.idx by path). Returns
// false if the record was skipped (path too long).
// write_pos is u64 to match the on-disk u64 record offsets: multi-part MDD
// dictionaries (OALD ships ~3.7GB of mp3) sit right under the u32 cliff, and a
// u32 accumulator would wrap silently past 4GB -> garbage offsets in media.idx.
bool append_media_record(std::ofstream& media, uint64_t& write_pos,
                         std::vector<std::pair<std::string, uint64_t>>& index_entries,
                         std::string path, const void* blob, size_t blob_size) {
  path = fushidicts::normalize_media_path(std::move(path));
  if (path.size() > std::numeric_limits<uint16_t>::max()) {
    FUSHI_LOGW("media path too long (%zu bytes), skipping", path.size());
    return false;
  }
  uint64_t record_start = write_pos;
  std::vector<char> buf;
  write_val<uint16_t>(buf, static_cast<uint16_t>(path.size()));
  write_str(buf, path);
  write_val<uint32_t>(buf, static_cast<uint32_t>(blob_size));
  write_bytes(buf, blob, blob_size);
  media.write(buf.data(), static_cast<std::streamsize>(buf.size()));
  write_pos += buf.size();
  index_entries.emplace_back(std::move(path), record_start);
  return true;
}

// Finalize media.idx: [u32 count][u64 record_offset x count], sorted by path.
void write_media_idx(std::ofstream& media_idx,
                     std::vector<std::pair<std::string, uint64_t>>& index_entries) {
  std::ranges::sort(index_entries);
  std::vector<char> index_buf;
  write_val<uint32_t>(index_buf, static_cast<uint32_t>(index_entries.size()));
  for (const auto& [name, offset] : index_entries) {
    write_val<uint64_t>(index_buf, offset);
  }
  media_idx.write(index_buf.data(), static_cast<std::streamsize>(index_buf.size()));
}

size_t write_media(const std::string& path, const Zip& zip, const std::vector<int>& files,
                   const std::string& breadcrumb_dir) {
  if (files.empty()) {
    return 0;
  }

  std::ofstream media(fushi::fs_path(path + "/media.bin"), std::ios::binary);
  std::ofstream media_idx(fushi::fs_path(path + "/media.idx"), std::ios::binary);
  setup_stream_exceptions(media);
  setup_stream_exceptions(media_idx);

  size_t media_count = 0;
  uint64_t write_pos = 0;
  std::vector<std::pair<std::string, uint64_t>> index_entries;
  int media_seq = 0;
  for (int file_index : files) {
    // write_media runs on its own std::async thread (in parallel with the term/
    // meta/kanji loop), so this breadcrumb interleaves with theirs -- the stage
    // prefix still tells whether the last touched step was media decompression.
    fushi::import_breadcrumb::set(breadcrumb_dir,
                                  "yomitan: media #" + std::to_string(media_seq++) + " / " +
                                      zip.entries[file_index].name);
    auto media_file = zip.read_media(file_index);
    if (!media_file.has_value()) {
      continue;
    }
    if (append_media_record(media, write_pos, index_entries, std::move(media_file->path),
                            media_file->blob.data(), media_file->blob.size())) {
      media_count++;
    }
  }

  write_media_idx(media_idx, index_entries);
  return media_count;
}

// Import one or more .mdd files (MDX media companions) into an already-written
// dictionary directory, producing media.bin/media.idx that the query side +
// popup image:// scheme consume unchanged. All parts merge into ONE sorted
// index -- the query side binary-searches a single media.idx, so writing per
// file would truncate the previous part's store. Files are parsed one at a
// time so peak memory stays one part (BUG-1261: OALD's parts total ~3.7GB).
// Media failure never aborts the host dictionary; an unreadable/broken part is
// skipped and the rest still mount.
// A file that is not inside any .mdd but must still be reachable through the
// media store — e.g. the "NLT.js" / "oaldpex.js" sitting next to the .mdx that
// the entries reference with a bare <script src>. Serving those from the same
// store means the popup has ONE way to fetch a dictionary asset by name.
struct ExtraMediaFile {
  std::string path;   // media key, already dictionary-relative
  std::string bytes;
};

size_t import_mdd_into(const std::vector<std::string>& mdd_paths, const std::string& dict_dir,
                       const std::vector<ExtraMediaFile>& extra_files = {}) {
  std::ofstream mbin;
  std::ofstream midx;
  bool opened = false;
  size_t count = 0;
  uint64_t write_pos = 0;
  std::vector<std::pair<std::string, uint64_t>> index_entries;

  // Lazily create the store on the first record: zero usable parts and no loose
  // siblings must leave no (empty) media.bin/media.idx behind.
  auto open_store = [&]() {
    if (opened) return;
    mbin.open(fushi::fs_path(dict_dir + "/media.bin"), std::ios::binary);
    midx.open(fushi::fs_path(dict_dir + "/media.idx"), std::ios::binary);
    setup_stream_exceptions(mbin);
    setup_stream_exceptions(midx);
    opened = true;
  };

  for (const auto& mdd_path : mdd_paths) {
    // Mapped and streamed record by record (BUG-3234): reading the part into a
    // buffer and then decoding every record into a second one held the media
    // companion in RAM twice, which is what killed the app on Android for any
    // dictionary with a few hundred MB of images or audio.
    memory::mapped_file mapped = memory::map_rd(mdd_path);
    if (!mapped) continue;
    struct MappingGuard {
      memory::mapped_file file;
      ~MappingGuard() { memory::unmap(file); }
    } mapping_guard{mapped};

    // Only a failure to *parse* this part is survivable here. Anything thrown
    // while writing a record (disk full, allocation) is the store's problem
    // and goes up to the caller, which drops the partial store.
    bool writing = false;
    try {
      mdx_reader::parse_mdd_streaming(mapped.data, mapped.size,
                                      [&](std::string&& path, const uint8_t* blob, size_t size) {
                                        writing = true;
                                        open_store();
                                        if (append_media_record(mbin, write_pos, index_entries, std::move(path),
                                                                blob, size)) {
                                          count++;
                                        }
                                        writing = false;
                                      });
    } catch (const std::exception& e) {
      if (writing) throw;
      // Records already written stay mounted; the rest of this part is lost.
      FUSHI_LOGW("mdd parse failed (%s), continuing without the rest of this part", e.what());
    }
  }

  // Loose siblings share the store, so a dictionary with no usable .mdd at all
  // still gets one created for them.
  for (const auto& e : extra_files) {
    if (e.path.empty() || e.bytes.empty()) continue;
    open_store();
    if (append_media_record(mbin, write_pos, index_entries, std::string(e.path), e.bytes.data(),
                            e.bytes.size())) {
      count++;
    }
  }

  if (!opened) return 0;
  write_media_idx(midx, index_entries);
  return count;
}

// MDict convention: media lives in Foo.mdd plus numbered overflow parts
// Foo.1.mdd / Foo.2.mdd / ... (large dictionaries -- OALD splits ~3.7GB of
// pronunciation mp3 across three numbered parts). Parts are strictly
// sequential, so stop at the first gap. BUG-1261: only Foo.mdd was mounted,
// leaving every blob in the numbered parts (all OALD audio + example images)
// unreachable.
std::vector<std::string> collect_sibling_mdd_paths(const std::string& mdx_path) {
  std::vector<std::string> mdd_paths;
  auto mdd_path = fushi::fs_path(mdx_path);
  mdd_path.replace_extension(".mdd");
  if (std::filesystem::exists(mdd_path)) {
    mdd_paths.push_back(fushi::fs_to_utf8(mdd_path));
  }
  for (int part = 1;; ++part) {
    auto part_path = fushi::fs_path(mdx_path);
    part_path.replace_extension("." + std::to_string(part) + ".mdd");
    if (!std::filesystem::exists(part_path)) break;
    mdd_paths.push_back(fushi::fs_to_utf8(part_path));
  }
  return mdd_paths;
}

// Term records for a simple dictionary. The glossary blobs they point at are
// already on disk, so each record carries its final blob offset and only the
// per-term bytes are held in memory.
struct SimpleDictRecords {
  std::vector<char> data;
  std::vector<std::pair<uint64_t, uint64_t>> offsets;  // (headword hash, offset within data)
  uint64_t blob_region_size = 0;                       // bytes of glossary blobs written ahead of data
  size_t count = 0;
  bool redirects_present = false;  // see ProcessedFile::redirects_present
};

// A simple dictionary's output directory, opened before any entry is processed
// so glossary blobs can be streamed straight into blobs.bin.
struct SimpleDictSink {
  std::string title;  // sanitized
  std::string path;
  std::ofstream blobs;
  // 这本词典的键比较规则（util/mdx_key_compare.hpp 的 mdx_keys.flag），finish_simple_dict
  // 在完成标记之前写下。默认「不 strip、按原键」——StarDict / DSL / 词条列表没有键比较
  // 规则这回事；只有 MDX 导入按头部声明改写它。
  fushi::mdx_key_compare::rules key_rules;
};

// Incremental builder for the simple-dictionary (MDX / StarDict / DSL) record
// stream. The per-entry logic lives here exactly once so the whole-vector
// callers and the streaming MDX caller cannot drift apart on caps, glossary
// dedup or record layout.
//
// Feeding entries one at a time, straight through to disk, is what lets a large
// dictionary import at all: the 389 MB sample in BUG-2160 used to need the file
// buffer, the fully decompressed record stream, a copy of every entry, the whole
// compressed glossary table AND a second copy of that table staged for writing.
class SimpleEntryAccumulator {
 public:
  // `blobs` is the dictionary's blobs.bin, already open. Each newly-seen
  // glossary is compressed and written to it a batch at a time; only its offset and
  // size are remembered (24 bytes), never the compressed bytes. That is what
  // makes peak memory scale with the entry COUNT rather than with the
  // dictionary's total text -- the 389 MB sample expands to 8.6 GB of HTML,
  // whose compressed form alone is 1.24 GB.
  //
  // Compression is where most of a large MDX import's time went (over half, one
  // blob at a time on one thread), so new glossaries are collected into a small
  // bounded batch, compressed on a few threads and written in arrival order.
  // Output bytes do not depend on the thread count or the batch size.
  explicit SimpleEntryAccumulator(std::ostream& blobs) : blobs_(blobs) {
    const unsigned workers = fushi::parallel_batch::workers();
    for (unsigned i = 0; i < workers; i++) {
      ZSTD_CCtx* cctx = ZSTD_createCCtx();
      if (!cctx) break;
      cctxs_.emplace_back(cctx);
    }
  }
  SimpleEntryAccumulator(const SimpleEntryAccumulator&) = delete;
  SimpleEntryAccumulator& operator=(const SimpleEntryAccumulator&) = delete;

  // Size the record buffers up front when the entry count is known. Growing by
  // doubling instead costs a multi-million-entry dictionary both the overshoot
  // (up to 2x the bytes it needs) and a transient copy of the whole buffer at
  // every reallocation, right where memory is tightest.
  void reserve(size_t entries) {
    if (entries == 0 || entries > kMaxTotalEntries) return;
    records_.offsets.reserve(entries);
    records_.data.reserve(entries * kEstimatedRecordBytes);
  }

  // Returns false once a whole-dictionary cap is hit; the caller should stop
  // feeding, and anything fed afterwards is ignored. An entry rejected on its
  // own merits (oversized glossary or headword) is skipped but returns true.
  bool add(std::string_view headword, std::string_view glossary) {
    if (cctxs_.empty() || stopped_) return false;

    if (records_.data.size() > kMaxDataBufferBytes) {
      FUSHI_LOGW("simple entries data buffer exceeded %zu bytes, stopping", kMaxDataBufferBytes);
      stopped_ = true;
      return false;
    }
    // BUG-1904：这里是 MDX / DSL 的**整本词典**条目流，不是 Yomitan 的单个
    // term_bank_N.json。kMaxEntriesPerBank 是给后者设计的——一本 Yomitan 词典摊成
    // 几十上百个 bank、每个几千条，100 万/bank 绰绰有余；而 MDX 整本词典就是这一
    // 个流，于是同一个常量在两种布局下语义完全不同。实测大辞林第四版声明
    // 1,086,308 条，被这里砍到正好 1,000,000（少 86,308），导入还报 success。
    // 整词典级别的 OOM 保护应当是 kMaxTotalEntries；数据量本身另有
    // kMaxDataBufferBytes（1 GB）与单条 kMaxGlossarySizeBytes 兜底，三道都还在。
    if (records_.count >= kMaxTotalEntries) {
      FUSHI_LOGW("simple entries count exceeded %zu, stopping", kMaxTotalEntries);
      stopped_ = true;
      return false;
    }

    if (glossary.size() > kMaxGlossarySizeBytes) {
      FUSHI_LOGW("glossary too large (%zu bytes), skipping entry", glossary.size());
      return true;
    }
    // Checked before the glossary is compressed: a rejected entry must not leave
    // an unreferenced blob behind in the dedup table.
    if (headword.size() > std::numeric_limits<uint16_t>::max()) {
      FUSHI_LOGW("expression too long (%zu bytes), skipping entry", headword.size());
      return true;
    }

    // Identical glossaries share one blob, which is what collapses @@@LINK=
    // aliases onto their lemma (BUG-1665). The dedup table now holds a
    // (offset, size) pair instead of the compressed bytes.
    uint64_t glossary_hash = XXH3_64bits(glossary.data(), glossary.size());
    auto it = blob_of_.find(glossary_hash);
    if (it == blob_of_.end()) {
      if (!records_.redirects_present && fushi::redirect_glossary::is_redirect(glossary)) {
        records_.redirects_present = true;
      }
      // Not compressed yet: until the batch is flushed the ref holds its place
      // in the batch, marked by kPendingSize.
      it = blob_of_.emplace(glossary_hash, BlobRef{pending_.size(), kPendingSize}).first;
      pending_text_.append(glossary);
      pending_.push_back({glossary_hash, pending_text_.size()});
    }
    const BlobRef blob = it->second;

    write_record(headword, blob);
    if (pending_text_.size() >= kBatchTextBytes || pending_.size() >= kBatchBlobs) flush_pending();
    return true;
  }

  // Give every stub key the records of the headwords it stands for (shared
  // blobs, exactly like a resolved @@@LINK=). A key that is itself an entry
  // keeps its record first; one that so far was only a link takes the whole
  // list, in the order the dictionary gives. Unknown targets are left out.
  void add_aliases(const fushi::scope_sources::stub_request& stubs) {
    using link = fushi::scope_sources::stub_request::link;
    flush_pending();
    const auto hash_of = [](const std::string& s) { return XXH3_64bits(s.data(), s.size()); };
    ankerl::unordered_dense::map<uint64_t, uint32_t> target_of;
    ankerl::unordered_dense::map<uint64_t, uint32_t> key_of;
    for (uint32_t i = 0; i < stubs.targets.size(); i++) target_of.try_emplace(hash_of(stubs.targets[i]), i);
    for (const link& l : stubs.links) key_of.try_emplace(hash_of(stubs.keys[l.key]), l.key);

    struct known {
      uint32_t id;     // key or target
      uint32_t index;  // into records_.offsets
    };
    std::vector<known> by_key;
    std::vector<known> by_target;
    ankerl::unordered_dense::map<uint64_t, uint64_t> earliest;  // blob -> first record that uses it
    for (uint32_t i = 0; i < records_.offsets.size(); i++) {
      const auto& [hash, offset] = records_.offsets[i];
      if (const auto it = target_of.find(hash); it != target_of.end()) by_target.push_back({it->second, i});
      if (const auto it = key_of.find(hash); it != key_of.end()) by_key.push_back({it->second, i});
      const auto [it, fresh] = earliest.try_emplace(blob_at(offset).offset, offset);
      if (!fresh) it->second = std::min(it->second, offset);
    }
    const auto by_id = [](const known& a, const known& b) { return a.id != b.id ? a.id < b.id : a.index < b.index; };
    std::sort(by_key.begin(), by_key.end(), by_id);
    std::sort(by_target.begin(), by_target.end(), by_id);
    const auto range = [&](const std::vector<known>& list, uint32_t id) {
      const auto from = std::lower_bound(list.begin(), list.end(), known{id, 0}, by_id);
      auto to = from;
      while (to != list.end() && to->id == id) ++to;
      return std::span<const known>(from, to);
    };

    std::vector<uint32_t> replaced;
    for (size_t at = 0; at < stubs.links.size();) {
      const uint32_t key = stubs.links[at].key;
      std::vector<BlobRef> wanted;
      const auto want = [&](const BlobRef& ref) {
        if (std::none_of(wanted.begin(), wanted.end(), [&](const BlobRef& r) { return r.offset == ref.offset; })) {
          wanted.push_back(ref);
        }
      };
      for (; at < stubs.links.size() && stubs.links[at].key == key; at++) {
        for (const known& k : range(by_target, stubs.links[at].target)) want(blob_at(records_.offsets[k.index].second));
      }
      if (stubs.keys[key].size() > std::numeric_limits<uint16_t>::max()) continue;
      const std::span<const known> have = range(by_key, key);
      const auto has = [&](const BlobRef& ref) {
        return std::any_of(have.begin(), have.end(), [&](const known& k) {
          return blob_at(records_.offsets[k.index].second).offset == ref.offset;
        });
      };
      if (std::all_of(wanted.begin(), wanted.end(), has)) continue;
      const bool is_entry = std::any_of(have.begin(), have.end(), [&](const known& k) {
        const uint64_t offset = records_.offsets[k.index].second;
        return earliest.at(blob_at(offset).offset) == offset;
      });
      if (is_entry) {
        std::erase_if(wanted, has);
      } else {
        for (const known& k : have) {
          want(blob_at(records_.offsets[k.index].second));
          replaced.push_back(k.index);
        }
      }
      for (const BlobRef& ref : wanted) {
        if (records_.count >= kMaxTotalEntries || records_.data.size() > kMaxDataBufferBytes) break;
        write_record(stubs.keys[key], ref);
      }
    }
    // The replaced link records stay in the data as unreferenced bytes.
    std::sort(replaced.begin(), replaced.end());
    size_t next = 0;
    size_t out = 0;
    for (size_t i = 0; i < records_.offsets.size(); i++) {
      if (next < replaced.size() && replaced[next] == i) {
        next++;
        continue;
      }
      records_.offsets[out++] = records_.offsets[i];
    }
    records_.offsets.resize(out);
    records_.count -= replaced.size();
  }

  SimpleDictRecords finish() {
    flush_pending();
    return std::move(records_);
  }

 private:
  // Fixed part of a term record (21 B) plus room for a typical headword; only a
  // sizing hint, the buffer still grows if the estimate is low.
  static constexpr size_t kEstimatedRecordBytes = 40;

  struct BlobRef {
    uint64_t offset;
    uint32_t size;
  };

  // The blob a record already written points at (final once flushed).
  BlobRef blob_at(uint64_t offset) const {
    uint16_t headword_size = 0;
    std::memcpy(&headword_size, records_.data.data() + offset + 1, sizeof(headword_size));
    const char* at = records_.data.data() + offset + 1 + 2 + headword_size + 2;
    BlobRef ref;
    std::memcpy(&ref.offset, at, sizeof(ref.offset));
    std::memcpy(&ref.size, at + sizeof(ref.offset), sizeof(ref.size));
    return ref;
  }

  void write_record(std::string_view headword, const BlobRef& blob) {
    uint64_t offset = records_.data.size();

    write_val<uint8_t>(records_.data, 0);
    write_val<uint16_t>(records_.data, static_cast<uint16_t>(headword.size()));
    write_str(records_.data, headword);
    write_val<uint16_t>(records_.data, 0);  // reading_len = 0

    // Final values when the blob is already on disk; a record whose blob is still
    // in the batch is patched when that batch is flushed.
    if (blob.size == kPendingSize) {
      fixups_.push_back({records_.data.size(), static_cast<size_t>(blob.offset)});
    }
    write_val<uint64_t>(records_.data, blob.offset);
    write_val<uint32_t>(records_.data, blob.size);

    write_val<uint8_t>(records_.data, 0);  // def_tags_len = 0
    // rules = "*": simple dicts have no per-term POS. The wildcard makes
    // filter_by_pos keep these terms for deinflected (inflected-form) lookups
    // instead of erasing them; see Deinflector::pos_to_conditions. Stored as a
    // normal variable-length rules string (reader consumes it by length).
    write_val<uint8_t>(records_.data, 1);  // rules_len = 1
    write_val<uint8_t>(records_.data, static_cast<uint8_t>('*'));
    write_val<uint8_t>(records_.data, 0);  // term_tags_len = 0

    records_.offsets.emplace_back(XXH3_64bits(headword.data(), headword.size()), offset);
    records_.count++;
  }

  // No compressed glossary reaches this: kMaxGlossarySizeBytes caps the input.
  static constexpr uint32_t kPendingSize = std::numeric_limits<uint32_t>::max();
  // A batch holds this much glossary text (plus at most one entry over it), and
  // its compressed form: a fixed few MB on top of the per-entry bytes.
  static constexpr size_t kBatchTextBytes = size_t{4} << 20;
  static constexpr size_t kBatchBlobs = 8192;
  static constexpr size_t kChunkBlobs = 16;

  struct PendingBlob {
    uint64_t hash;
    size_t text_end;  // its text is pending_text_[previous text_end, text_end)
  };
  struct Fixup {
    size_t at;       // where the record's blob offset + size go in records_.data
    size_t pending;  // index into pending_
  };
  struct CompressedChunk {
    std::vector<char> data;
    std::vector<uint32_t> sizes;
  };

  void flush_pending() {
    if (pending_.empty()) return;
    const size_t chunks = (pending_.size() + kChunkBlobs - 1) / kChunkBlobs;
    if (compressed_.size() < chunks) compressed_.resize(chunks);
    fushi::parallel_batch::run(chunks, static_cast<unsigned>(cctxs_.size()), [&](unsigned worker, size_t c) {
      CompressedChunk& out = compressed_[c];
      out.data.clear();
      out.sizes.clear();
      const size_t end = std::min(pending_.size(), (c + 1) * kChunkBlobs);
      for (size_t i = c * kChunkBlobs; i < end; i++) {
        const size_t from = i == 0 ? 0 : pending_[i - 1].text_end;
        const size_t text_size = pending_[i].text_end - from;
        const size_t at = out.data.size();
        const size_t bound = ZSTD_compressBound(text_size);
        out.data.resize(at + bound);
        const size_t compressed_size = ZSTD_compressCCtx(cctxs_[worker].get(), out.data.data() + at, bound,
                                                         pending_text_.data() + from, text_size, 0);
        if (ZSTD_isError(compressed_size)) {
          throw std::runtime_error("failed to compress glossary");
        }
        out.data.resize(at + compressed_size);
        out.sizes.push_back(static_cast<uint32_t>(compressed_size));
      }
    });

    std::vector<BlobRef> refs;
    refs.reserve(pending_.size());
    for (size_t c = 0; c < chunks; c++) {
      const CompressedChunk& chunk = compressed_[c];
      blobs_.write(chunk.data.data(), static_cast<std::streamsize>(chunk.data.size()));
      for (uint32_t size : chunk.sizes) {
        const BlobRef ref{records_.blob_region_size, size};
        records_.blob_region_size += size;
        blob_of_[pending_[refs.size()].hash] = ref;
        refs.push_back(ref);
      }
    }
    for (const Fixup& f : fixups_) {
      const BlobRef& ref = refs[f.pending];
      std::memcpy(records_.data.data() + f.at, &ref.offset, sizeof(ref.offset));
      std::memcpy(records_.data.data() + f.at + sizeof(ref.offset), &ref.size, sizeof(ref.size));
    }
    pending_.clear();
    fixups_.clear();
    pending_text_.clear();
  }

  struct FreeCCtx {
    void operator()(ZSTD_CCtx* cctx) const { ZSTD_freeCCtx(cctx); }
  };

  std::ostream& blobs_;
  ankerl::unordered_dense::map<uint64_t, BlobRef> blob_of_;
  SimpleDictRecords records_;
  std::vector<std::unique_ptr<ZSTD_CCtx, FreeCCtx>> cctxs_;  // one per worker
  std::string pending_text_;
  std::vector<PendingBlob> pending_;
  std::vector<Fixup> fixups_;
  std::vector<CompressedChunk> compressed_;
  bool stopped_ = false;
};

// Declared here so import_mdx can drive the same two-phase write the
// vector-taking entry point uses. Both are defined next to write_simple_dict.
std::string sanitize_title(const std::string& raw);
SimpleDictSink open_simple_dict(const std::string& title, const std::string& output_dir);
void finish_simple_dict(SimpleDictSink& sink, SimpleDictRecords&& records, const std::string& styles_css,
                        ImportResult& result);

// Read a whole file into a string. "" if absent/empty/unreadable.
std::string read_file_text(const std::filesystem::path& p) {
  std::ifstream in(p, std::ios::binary | std::ios::ate);
  if (!in) return "";
  auto n = in.tellg();
  if (n <= 0) return "";
  std::string text(static_cast<size_t>(n), '\0');
  in.seekg(0);
  in.read(text.data(), static_cast<std::streamsize>(n));
  return text;
}

// HTML tag/attribute names are case-insensitive, so the scan below must be too.
char ascii_lower(char c) { return (c >= 'A' && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c; }

size_t ci_find(std::string_view haystack, std::string_view needle, size_t from) {
  if (needle.empty() || haystack.size() < needle.size()) return std::string_view::npos;
  for (size_t i = from; i + needle.size() <= haystack.size(); i++) {
    size_t j = 0;
    while (j < needle.size() && ascii_lower(haystack[i + j]) == ascii_lower(needle[j])) j++;
    if (j == needle.size()) return i;
  }
  return std::string_view::npos;
}

bool ends_with_ci(std::string_view text, std::string_view suffix) {
  if (text.size() < suffix.size()) return false;
  const size_t off = text.size() - suffix.size();
  for (size_t i = 0; i < suffix.size(); i++) {
    if (ascii_lower(text[off + i]) != ascii_lower(suffix[i])) return false;
  }
  return true;
}

// Definitions to scan for <link>/<script> tags. The tags are per-entry
// boilerplate in MDict dictionaries, so this only has to be large enough to
// survive a few leading entries that are pure @@@LINK redirects or stubs.
constexpr size_t kCssScanEntryLimit = 50;

// Per-file ceiling for a loose sibling pulled out of an .mdx zip (stylesheets,
// scripts, images, fonts). Real ones are KB-to-low-MB; the cap only exists so a
// crafted archive cannot use the "take every sibling" rule to fill the temp dir.
constexpr uint64_t kMaxLooseSiblingBytes = 64ull * 1024ull * 1024ull;

// A bare file name safe to resolve against the dictionary's own directory:
// no separators, no "..", no drive letter. Everything else is dropped rather
// than sanitised, so a crafted href can never escape that directory.
bool is_plain_file_name(std::string_view name) {
  if (name.empty() || name.size() > 255) return false;
  if (name == "." || name == "..") return false;
  return name.find_first_of("/\\:") == std::string_view::npos;
}

// Collect the sibling files an MDX's own definitions ask for: the href of every
// <link ...href="....css"...>, or the src of every <script ...src="....js"...>.
//
// MDict dictionaries carry these tags in every entry, and the file they name
// does NOT have to match the .mdx stem — "NLT（話し言葉）.mdx" ships its styles
// as "NLT.css". Reading the name the HTML actually asks for replaces guessing
// it from the stem.
//
// Only bare file names are returned (is_plain_file_name), so a reference into a
// subdirectory — "scripts/foo-jquery.js", which lives in the .mdd rather than
// next to the .mdx — is skipped here and served from the media store instead.
// Only the first entries are scanned: the tags are boilerplate repeated per
// entry, so a handful of definitions surfaces every referenced file in practice.
//
// `required_ext` empty means "any bare file name": <img src> has no single
// extension worth enumerating (.png/.gif/.jpg/.svg/.webp all show up), and the
// name still has to survive is_plain_file_name and actually exist on disk next
// to the .mdx before anything is read.
std::vector<std::string> extract_referenced_names(const std::vector<SimpleEntry>& entries, size_t scan_limit,
                                                  std::string_view tag_name, std::string_view attr,
                                                  std::string_view required_ext) {
  std::vector<std::string> names;
  const size_t limit = std::min(scan_limit, entries.size());

  for (size_t i = 0; i < limit; i++) {
    std::string_view html = entries[i].definition;
    for (size_t pos = 0; (pos = ci_find(html, tag_name, pos)) != std::string_view::npos;) {
      const size_t tag_end = html.find('>', pos);
      if (tag_end == std::string_view::npos) break;
      const std::string_view tag = html.substr(pos, tag_end - pos);
      pos = tag_end + 1;

      const size_t attr_pos = ci_find(tag, attr, 0);
      if (attr_pos == std::string_view::npos) continue;
      const size_t eq = tag.find('=', attr_pos + attr.size());
      if (eq == std::string_view::npos) continue;
      size_t vs = tag.find_first_not_of(" \t\r\n", eq + 1);
      if (vs == std::string_view::npos) continue;
      const char quote = tag[vs];
      if (quote != '"' && quote != '\'') continue;
      const size_t ve = tag.find(quote, vs + 1);
      if (ve == std::string_view::npos) continue;

      const std::string_view value = tag.substr(vs + 1, ve - vs - 1);
      if (!is_plain_file_name(value)) continue;
      if (!required_ext.empty() && !ends_with_ci(value, required_ext)) continue;

      std::string name(value);
      if (std::find(names.begin(), names.end(), name) == names.end()) {
        names.push_back(std::move(name));
      }
    }
  }

  return names;
}

std::vector<std::string> extract_linked_css_names(const std::vector<SimpleEntry>& entries, size_t scan_limit) {
  return extract_referenced_names(entries, scan_limit, "<link", "href", ".css");
}

std::vector<std::string> extract_linked_script_names(const std::vector<SimpleEntry>& entries, size_t scan_limit) {
  return extract_referenced_names(entries, scan_limit, "<script", "src", ".js");
}

// Bare-name images the entries themselves show: <img src="sound.png">.
std::vector<std::string> extract_img_src_names(const std::vector<SimpleEntry>& entries, size_t scan_limit) {
  return extract_referenced_names(entries, scan_limit, "<img", "src", "");
}

// Bare file names a stylesheet asks for: `url(cdoicons.woff)`,
// `url("bg.png")`, `url('sprite.gif?v=3')`.
//
// The stylesheet is inlined into the dictionary's styles.css and injected as a
// <style> element, so every relative url() inside it resolves against the popup
// *document* — `file:///android_asset/.../popup/` on Android, an opaque origin
// on Windows/iOS. Neither has any relation to the .mdx's directory, so those
// bytes are unreachable unless they are pulled into the media store at import
// time and served by name through the one dictionary-asset channel.
std::vector<std::string> extract_css_url_names(std::string_view css) {
  std::vector<std::string> names;
  for (size_t pos = 0; (pos = ci_find(css, "url(", pos)) != std::string_view::npos;) {
    pos += 4;
    size_t vs = css.find_first_not_of(" \t\r\n", pos);
    if (vs == std::string_view::npos) break;
    // Optional quoting; unquoted values run to the closing paren.
    const char quote = (css[vs] == '"' || css[vs] == '\'') ? css[vs] : '\0';
    const size_t start = quote ? vs + 1 : vs;
    const size_t end = quote ? css.find(quote, start) : css.find(')', start);
    if (end == std::string_view::npos) break;
    pos = end + 1;

    std::string_view value = css.substr(start, end - start);
    // Trim trailing whitespace of an unquoted value, then drop ?query/#fragment
    // (`sprite.png?version=5.0.287` names the file `sprite.png`).
    while (!value.empty() && (value.back() == ' ' || value.back() == '\t' || value.back() == '\r' ||
                              value.back() == '\n')) {
      value.remove_suffix(1);
    }
    const size_t cut = value.find_first_of("?#");
    if (cut != std::string_view::npos) value = value.substr(0, cut);
    if (!is_plain_file_name(value)) continue;  // data:/http:/ absolute/nested all rejected

    std::string name(value);
    if (std::find(names.begin(), names.end(), name) == names.end()) {
      names.push_back(std::move(name));
    }
  }
  return names;
}

// The stylesheet(s) inlined as the dictionary's styles.css, and the names they
// were read under (what the entries' <link href> say, or the stem-named file).
struct InlinedStylesheets {
  std::string css;
  std::vector<std::string> names;
};

// The stylesheet(s) to inline as the dictionary's styles.css.
//
// Preferred source is whatever the definitions <link> to, resolved inside the
// .mdx's own directory (that is where MDict keeps them, and it is the only
// directory consulted). The stem-named sibling (Foo.mdx -> Foo.css) stays as
// the fallback for dictionaries whose entries carry no <link> at all.
// Multiple stylesheets are concatenated in first-seen order, matching the
// cascade a browser would build from the same tags.
//
// Only names that actually produced bytes are reported: those are the sheets
// the popup must not fetch again (inlined_stylesheets_marker below).
InlinedStylesheets read_sibling_css(const std::string& primary_path, const std::vector<SimpleEntry>& entries) {
  const auto dir = fushi::fs_path(primary_path).parent_path();

  InlinedStylesheets out;
  for (const auto& name : extract_linked_css_names(entries, kCssScanEntryLimit)) {
    std::string css = read_file_text(dir / fushi::fs_path(name));
    if (css.empty()) continue;
    if (!out.css.empty()) out.css += "\n";
    out.css += css;
    out.names.push_back(name);
  }
  if (!out.css.empty()) return out;

  auto css_path = fushi::fs_path(primary_path);
  css_path.replace_extension(".css");
  out.css = read_file_text(css_path);
  if (!out.css.empty()) out.names.push_back(fushi::fs_to_utf8(css_path.filename()));
  return out;
}

// ── styles.css 首行的「已内联样式表」标记 ─────────────────────────────
//
// MDX 释义里的 <link href="style.css"> 指向 .mdx 旁的散 css：导入时把它内联进
// styles.css（弹窗按词典加作用域），但散 css 本身不进媒体库。弹窗若仍把这条 <link>
// 改写成 dictmedia:// 去取，只会 404。所以 styles.css 第一行记下被内联的名字，弹窗
// 读到后跳过这些 <link>：
//   /* fushi-inlined-stylesheets: ["style.css","sub\/x.css"] */
// 数组是 JSON 字符串数组；元素按弹窗 normalizeDictMediaPath 同口径规范化（去首尾空白、
// 反斜杠转 /、去开头的 ./ 与 /），保持大小写、去重、按出现顺序；`/` 一律写成 `\/`，
// 注释里因此不会出现 `*/`。空数组 = 判定过、没有（存量迁移不再重扫）。弹窗用
//   ^\/\* fushi-inlined-stylesheets: (\[.*?\]) \*\/
// 读第一行。
constexpr std::string_view kInlinedStylesheetsMarkerHead = "/* fushi-inlined-stylesheets: ";
constexpr std::string_view kInlinedStylesheetsMarkerTail = " */";

std::string normalize_stylesheet_name(std::string_view name) {
  auto is_space = [](char c) { return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f' || c == '\v'; };
  while (!name.empty() && is_space(name.front())) name.remove_prefix(1);
  while (!name.empty() && is_space(name.back())) name.remove_suffix(1);
  std::string out(name);
  std::replace(out.begin(), out.end(), '\\', '/');
  size_t start = 0;
  for (;;) {
    if (out.compare(start, 2, "./") == 0) {
      start += 2;
    } else if (start < out.size() && out[start] == '/') {
      start += 1;
    } else {
      break;
    }
  }
  return out.substr(start);
}

void append_json_string(std::string& out, std::string_view s) {
  out += '"';
  for (const char ch : s) {
    const auto c = static_cast<unsigned char>(ch);
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '/': out += "\\/"; break;
      case '\b': out += "\\b"; break;
      case '\f': out += "\\f"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default:
        if (c < 0x20) {
          char buf[8];
          std::snprintf(buf, sizeof buf, "\\u%04x", c);
          out += buf;
        } else {
          out += ch;
        }
    }
  }
  out += '"';
}

// 标记行（不含换行）。
std::string inlined_stylesheets_marker(const std::vector<std::string>& names) {
  std::vector<std::string> normalized;
  for (const auto& name : names) {
    std::string n = normalize_stylesheet_name(name);
    if (n.empty()) continue;
    if (std::find(normalized.begin(), normalized.end(), n) == normalized.end()) normalized.push_back(std::move(n));
  }
  std::string out(kInlinedStylesheetsMarkerHead);
  out += '[';
  for (size_t i = 0; i < normalized.size(); i++) {
    if (i > 0) out += ',';
    append_json_string(out, normalized[i]);
  }
  out += ']';
  out += kInlinedStylesheetsMarkerTail;
  return out;
}

// styles.css 第一行已经是标记。
bool has_inlined_stylesheets_marker(std::string_view css) {
  if (!css.starts_with(kInlinedStylesheetsMarkerHead)) return false;
  const std::string_view first_line = css.substr(0, css.find('\n'));
  return first_line.find(std::string("]") + std::string(kInlinedStylesheetsMarkerTail)) != std::string_view::npos;
}

ImportResult import_mdx(const std::string& mdx_path, const std::string& output_dir) {
  // Mapped, not read: a 400 MB dictionary would otherwise open with a 400 MB
  // heap buffer that stays resident for the whole import. Mapped pages are clean
  // and file-backed, so the OS reclaims them under pressure instead of the
  // process being killed for holding them (iOS jetsam).
  memory::mapped_file mapped = memory::map_rd(mdx_path);
  if (!mapped) {
    return {.success = false, .errors = {"failed to open MDX file"}};
  }
  struct MappingGuard {
    memory::mapped_file file;
    ~MappingGuard() { memory::unmap(file); }
  } mapping_guard{mapped};

  // The <link>/<script>/<img> scans each look at up to kCssScanEntryLimit
  // definitions, so retain exactly that many as they stream past. That is the
  // only reason to hold on to any entry at all.
  //
  // One sample per tag, each admitting only definitions that carry that tag:
  // an MDX may open with any number of records that have none of them (or only
  // a <script>), e.g. the search stubs `<div data-mk-search-query><script
  // src="monokakido-search.js">` that fill the first thousands of records of
  // the moopoint Monokakido conversions. A single "first N entries" sample
  // then never sees the <link href="style.css"> every real entry carries, no
  // styles.css is written, and the whole dictionary renders unstyled.
  std::vector<SimpleEntry> css_scan_sample;
  std::vector<SimpleEntry> script_scan_sample;
  std::vector<SimpleEntry> img_scan_sample;
  auto admit_sample = [](std::vector<SimpleEntry>& sample, std::string_view tag, const std::string& key,
                         const std::string& definition) {
    if (sample.size() >= kCssScanEntryLimit) return;
    if (ci_find(definition, tag, 0) == std::string_view::npos) return;
    sample.push_back({key, definition});
  };
  ImportResult result;
  result.detected_type = "term";
  std::string sanitized;
  // 声明在 try 之前：解析结束后挂载媒体伴生件那一段（`if (result.success)`，在 try
  // 之外）要用它做 url() 资源收集（BUG-2147）。流式化之前它是整个函数的局部，
  // 流式化把它挪进了 try 内，两处合并后作用域正好错开。
  std::string styles_css;
  // 词典自带检索网页的占位（见 scope_sources::stub_request）。
  fushi::scope_sources::stub_request stubs;

  try {
    // The dictionary directory is opened from the header, before any entry is
    // read, so glossary blobs can stream straight to disk while the records
    // arrive. Nothing here ever holds the whole dictionary.
    std::optional<SimpleDictSink> sink;
    std::optional<SimpleEntryAccumulator> accumulator;
    bool capped = false;

    mdx_reader::parse_streaming(
        mapped.data, mapped.size,
        [&](std::string&& key, std::string&& definition) {
          // A whole-dictionary cap latches here the same way the vector entry
          // point breaks out of its loop, so both stop admitting entries at the
          // same point instead of one silently carrying on.
          if (capped) return;
          if (key.empty()) return;
          // Unresolvable @@@LINK= (circular or dangling) — already attempted in mdx_reader
          if (definition.starts_with("@@@LINK=")) return;
          if (fushi::scope_sources::is_search_stub(definition)) {
            if (fushi::scope_sources::is_search_query_stub(definition)) stubs.keys.push_back(std::move(key));
            return;
          }
          fushi::scope_sources::strip_search_button(definition);
          admit_sample(css_scan_sample, "<link", key, definition);
          admit_sample(script_scan_sample, "<script", key, definition);
          admit_sample(img_scan_sample, "<img", key, definition);
          if (!accumulator->add(key, definition)) capped = true;
        },
        [&](const MdxMeta& meta) {
          std::string title =
              meta.title.empty() ? fushi::fs_to_utf8(fushi::fs_path(mdx_path).stem()) : meta.title;
          // Recorded before open_simple_dict runs: it creates the directory and
          // can still throw afterwards (index.json, opening blobs.bin), and the
          // failure path below can only clean up a name it already knows.
          sanitized = sanitize_title(title);
          result.title = sanitized;
          sink.emplace(open_simple_dict(title, output_dir));
          accumulator.emplace(sink->blobs);
          accumulator->reserve(meta.entry_count);
          write_description(sink->path, meta.description);
          // 头部声明的键比较规则（查询端据此决定要不要忽略标点空白比较键，见
          // util/mdx_key_compare.hpp）；finish_simple_dict 在完成标记之前写进 mdx_keys.flag。
          sink->key_rules = {.strip_key = meta.strip_key, .case_sensitive = meta.key_case_sensitive};
        });

    if (!accumulator) {
      throw std::runtime_error("MDX parse error: no dictionary header");
    }

    // MDX glossaries are HTML that <link> a stylesheet sitting next to the .mdx.
    // Inline it as the dict's styles.css so the popup's constructDictCss scopes
    // and injects it; otherwise the definitions render unstyled. The name comes
    // from the <link> tags themselves (it need not match the .mdx stem), falling
    // back to the stem-named sibling. Nothing found -> empty -> no styles.css.
    //
    // Inlining, rather than letting the rewritten <link> fetch it over
    // dictmedia://, is what keeps the rules scoped to this dictionary: these
    // sheets style bare tags (table/th/td), which unscoped would repaint every
    // other dictionary's tables in the shared popup document.
    //
    // styles.css 的第一行记下内联了哪些名字（inlined_stylesheets_marker），弹窗据此
    // 跳过这些 <link>。styles_css 本身保持不带标记：下面的 url() 资源收集只看样式表
    // 内容。
    InlinedStylesheets inlined = read_sibling_css(mdx_path, css_scan_sample);
    styles_css = std::move(inlined.css);
    std::string styles_file;
    if (!styles_css.empty()) {
      styles_file = inlined_stylesheets_marker(inlined.names);
      styles_file += '\n';
      styles_file += styles_css;
    }

    // Auto-mount the media companions (Foo.mdx -> Foo.mdd + numbered overflow
    // parts Foo.N.mdd) into the same dict dir, so <img>/<link>/sound:// in the
    // glossaries resolve via the image:// media scheme.
    // Media is best-effort: a missing/broken .mdd never fails the dictionary.
    // The scripts the entries reference with a bare <script src="foo.js"> live
    // next to the .mdx, not inside the .mdd. Fold them into the same media store
    // so the popup fetches every dictionary asset — .mdd or loose sibling — by
    // one name through one channel.
    //
    // Mounted before the records are finished: the search index a dictionary
    // ships lives in its media, and it says which entries a search stub means.
    {
      const auto dir = fushi::fs_path(mdx_path).parent_path();
      std::vector<ExtraMediaFile> extra;

      // Every bare name the dictionary's own content asks for, from all three
      // places it can ask: <script src> (JS), <img src> (entry images) and the
      // stylesheet's url() (icon fonts, sprites, backgrounds).
      //
      // Only <script src>/<link href> used to be collected, so a dictionary that
      // keeps its assets loose next to the .mdx instead of inside a .mdd lost
      // them all: 剑桥在线2023_发音词典 ships sound.png + cdoicons.woff and no
      // .mdd at all, so its pronunciation button rendered as a broken 0x0 <img>
      // that could not be clicked — the entry's <audio> was fine, nothing could
      // reach it (BUG-2147).
      std::vector<std::string> asset_names = extract_linked_script_names(script_scan_sample, kCssScanEntryLimit);
      for (auto& name : extract_img_src_names(img_scan_sample, kCssScanEntryLimit)) {
        if (std::find(asset_names.begin(), asset_names.end(), name) == asset_names.end()) {
          asset_names.push_back(std::move(name));
        }
      }
      for (auto& name : extract_css_url_names(styles_css)) {
        if (std::find(asset_names.begin(), asset_names.end(), name) == asset_names.end()) {
          asset_names.push_back(std::move(name));
        }
      }
      for (const auto& name : asset_names) {
        std::string bytes = read_file_text(dir / fushi::fs_path(name));
        if (!bytes.empty()) extra.push_back({name, std::move(bytes)});
      }

      std::vector<std::string> mdd_paths = collect_sibling_mdd_paths(mdx_path);
      if (!mdd_paths.empty() || !extra.empty()) {
        // Media is best-effort (see above), and that has to include a write
        // failure: a disk that fills up while media.bin is being written threw
        // straight out of import_mdx -- past the dictionary it had just finished
        // -- and left a truncated media store behind (BUG-2952). Drop the partial
        // store; the dictionary itself is complete and stays.
        const std::string dict_dir = output_dir + "/" + result.title;
        try {
          import_mdd_into(mdd_paths, dict_dir, extra);
        } catch (const std::exception& e) {
          FUSHI_LOGW("mdd media import failed (%s), keeping the dictionary without media", e.what());
          std::error_code ec;
          std::filesystem::remove(fushi::fs_path(dict_dir + "/media.bin"), ec);
          std::filesystem::remove(fushi::fs_path(dict_dir + "/media.idx"), ec);
          result.errors.emplace_back(std::string("media skipped: ") + e.what());
        }
      }
      const std::string dict_dir = output_dir + "/" + result.title;
      if (declares_vertical(read_file_text(dir / "settings.ini"))) write_vertical_flag(dict_dir);
      std::sort(stubs.keys.begin(), stubs.keys.end());
      stubs.keys.erase(std::unique(stubs.keys.begin(), stubs.keys.end()), stubs.keys.end());
      (void)fushi::scope_sources::build(dict_dir, stubs);
      if (!stubs.links.empty()) accumulator->add_aliases(stubs);
    }

    finish_simple_dict(*sink, accumulator->finish(), styles_file, result);
    result.success = true;
  } catch (const std::exception& e) {
    result.success = false;
    result.errors.emplace_back(std::string("MDX parse error: ") + e.what());
  }

  if (!result.success && !sanitized.empty()) {
    remove_tree_quietly(output_dir, sanitized);
  }

  return result;
}

ImportResult import_mdx_from_zip(Zip& zip, const std::string& output_dir, const std::string& breadcrumb_dir) {
  int mdx_index = -1;
  for (size_t i = 0; i < zip.entries.size(); i++) {
    const auto& name = zip.entries[i].name;
    if (name.size() > 4 && name.substr(name.size() - 4) == ".mdx") {
      mdx_index = static_cast<int>(i);
      break;
    }
  }
  if (mdx_index < 0) {
    return {.success = false, .errors = {"no .mdx file found in zip"}};
  }

  std::string temp_dir = output_dir + "/_mdx_temp";
  std::filesystem::create_directories(fushi::fs_path(temp_dir));

  std::string mdx_filename = fushi::fs_to_utf8(fushi::fs_path(zip.entries[mdx_index].name).filename());
  std::string stem = fushi::fs_to_utf8(fushi::fs_path(mdx_filename).stem());
  std::string temp_path = temp_dir + "/" + mdx_filename;

  // Straight to disk (BUG-3234): an .mdd is routinely hundreds of MB, and
  // reading it into a std::string first got the app killed on Android before
  // the write even started. An entry that cannot be extracted is left out.
  auto extract = [&](int idx, const std::string& out_name) {
    fushi::import_breadcrumb::set(breadcrumb_dir, "mdx-zip: extracting " + zip.entries[idx].name);
    return zip.extract_to(idx, temp_dir + "/" + out_name);
  };

  // Extract the .mdx plus its sibling media (.mdd, incl. numbered overflow
  // parts Foo.N.mdd) / stylesheet (.css), flattened next to the .mdx so
  // import_mdx's sibling auto-mount (collect_sibling_mdd_paths) finds them.
  auto is_numbered_part_stem = [&stem](const std::string& fstem) {
    // "Foo.3" for stem "Foo": stem + '.' + at least one digit, digits only.
    if (fstem.size() < stem.size() + 2) return false;
    if (fstem.compare(0, stem.size(), stem) != 0 || fstem[stem.size()] != '.') return false;
    for (size_t k = stem.size() + 1; k < fstem.size(); ++k) {
      if (fstem[k] < '0' || fstem[k] > '9') return false;
    }
    return true;
  };
  // The extraction below writes the whole .mdx (+ media) into the temp dir; on a
  // full disk that write throws, and the temp dir must not outlive it (BUG-2952).
  try {
  if (!extract(mdx_index, mdx_filename)) {
    remove_tree_quietly(temp_dir);
    return {.success = false, .errors = {"failed to extract MDX archive: " + zip.entries[mdx_index].name}};
  }
  for (size_t i = 0; i < zip.entries.size(); i++) {
    if (static_cast<int>(i) == mdx_index) continue;
    const auto& name = zip.entries[i].name;
    if (name.empty() || name.back() == '/') continue;
    std::string fn = fushi::fs_to_utf8(fushi::fs_path(name).filename());
    std::string ext = fushi::fs_to_utf8(fushi::fs_path(fn).extension());
    std::string fstem = fushi::fs_to_utf8(fushi::fs_path(fn).stem());
    // Loose siblings are taken regardless of stem or extension: a dictionary's
    // stylesheet, scripts and assets are routinely named differently from its
    // .mdx ("NLT（話し言葉）.mdx" + "NLT.css" + "NLT.js"; 剑桥发音词典 +
    // "sound.png" + "cdoicons.woff"), and import_mdx resolves the ones its
    // <link>/<script>/<img> tags and its stylesheet's url() actually name.
    // Extracting a file the entries never reference costs one file in the temp
    // dir and is otherwise inert.
    //
    // The enumeration this replaces was `.css`/`.js` only, which silently
    // dropped every loose image/font before import_mdx ever got to look for it
    // (BUG-2147). What must still be excluded:
    //
    //   * **any other .mdx** — it is another dictionary's main file, never this
    //     one's asset. Critically, entries are flattened to `fstem + ext`, so a
    //     bundle holding `en/Foo.mdx` + `jp/Foo.mdx` (or any second .mdx whose
    //     bare name collides) would extract straight over the primary .mdx this
    //     import already wrote and then parse the wrong dictionary. The old
    //     `.css`/`.js` enumeration could never collide with it; widening the
    //     rule is what makes this reachable.
    //   * a .mdd belonging to a *different* dictionary — those are the entries
    //     that are routinely huge (OALD splits ~3.7 GB across parts).
    //
    // Everything else is bounded by kMaxLooseSiblingBytes so a pathological
    // archive cannot make the temp dir explode. The flattened-name collision
    // among assets themselves (`images/logo.png` vs `icons/logo.png`) predates
    // this change and stays as-is: both are candidate media for the same bare
    // name and the entries can only ever ask for one of them.
    if (ext == ".mdx") continue;
    const bool is_mdd = ext == ".mdd";
    const bool wanted = is_mdd ? (fstem == stem || is_numbered_part_stem(fstem))
                               : zip.entries[i].uncompressed_size <= kMaxLooseSiblingBytes;
    // Belt and braces: never write over the .mdx already extracted above, even
    // if some entry without an .mdx extension flattens onto its name.
    if (wanted && fstem + ext != mdx_filename) {
      extract(static_cast<int>(i), fstem + ext);
    }
  }
  } catch (const std::exception& e) {
    remove_tree_quietly(temp_dir);
    return {.success = false, .errors = {std::string("failed to extract MDX archive: ") + e.what()}};
  }

  fushi::import_breadcrumb::set(breadcrumb_dir, "mdx-zip: importing " + mdx_filename);
  auto result = import_mdx(temp_path, output_dir);
  remove_tree_quietly(temp_dir);
  return result;
}

ImportResult import_stardict(const std::string& ifo_path, const std::string& output_dir) {
  StardictResult sd;
  try {
    sd = stardict_reader::parse(ifo_path);
  } catch (const std::exception& e) {
    return {.success = false, .errors = {std::string("StarDict parse error: ") + e.what()}};
  }

  std::vector<SimpleEntry> entries;
  entries.reserve(sd.entries.size());
  for (auto& e : sd.entries) {
    entries.push_back({std::move(e.word), std::move(e.definition)});
  }

  return dictionary_importer::write_simple_dict(sd.bookname, entries, output_dir);
}

ImportResult import_stardict_from_zip(Zip& zip, const std::string& output_dir) {
  std::string temp_dir = output_dir + "/_stardict_temp";
  std::filesystem::create_directories(fushi::fs_path(temp_dir));
  std::string ifo_path;

  for (size_t i = 0; i < zip.entries.size(); i++) {
    const auto& name = zip.entries[i].name;
    if (name.empty() || name.back() == '/') continue;
    std::string filename = fushi::fs_to_utf8(fushi::fs_path(name).filename());
    std::string ext = fushi::fs_to_utf8(fushi::fs_path(filename).extension());
    if (ext == ".ifo" || ext == ".idx" || ext == ".dict" || ext == ".syn" || filename.ends_with(".dict.dz")) {
      std::string out_path = temp_dir + "/" + filename;
      std::string content = zip.read(static_cast<int>(i));
      std::ofstream out(fushi::fs_path(out_path), std::ios::binary);
      out.write(content.data(), static_cast<std::streamsize>(content.size()));
      if (ext == ".ifo") ifo_path = out_path;
    }
  }

  if (ifo_path.empty()) {
    remove_tree_quietly(temp_dir);
    return {.success = false, .errors = {"no .ifo file found in zip"}};
  }

  auto result = import_stardict(ifo_path, output_dir);
  remove_tree_quietly(temp_dir);
  return result;
}

std::string sanitize_title(const std::string& raw) {
  std::string title;
  title.reserve(raw.size());
  for (unsigned char c : raw) {
    if (c < 0x20) continue;
    if (c == '/' || c == '\\' || c == ':' || c == '*' ||
        c == '?' || c == '"' || c == '<' || c == '>' || c == '|') {
      title += '_';
    } else {
      title += static_cast<char>(c);
    }
  }
  // The title becomes a directory name. A byte string that is not valid UTF-8
  // cannot be converted to a Windows path at all (libc++ throws "locale not
  // supported" from the path constructor) and makes utf8::distance below throw
  // on long titles -- either way a malformed index.json title used to fail the
  // import with a meaningless message (BUG-2952, found by fuzzing). Repair it
  // to U+FFFD instead; the user still sees a recognisable name.
  if (!utf8::is_valid(title.begin(), title.end())) {
    title = utf8::replace_invalid(title);
  }
  while (!title.empty() && (title.back() == ' ' || title.back() == '.')) title.pop_back();
  if (title.empty()) title = "unnamed_dictionary";
  if (title.size() > 200) {
    size_t chars = utf8::distance(title.begin(), title.end());
    if (chars > 200) {
      auto it = title.begin();
      utf8::advance(it, 200, title.end());
      title.erase(it, title.end());
    }
  }
  return title;
}

// DSL 头部行（`#NAME "…"`）里 [directive] 的值，去掉两边的空白和引号；不是这一行返回空。
std::string dsl_header_value(std::string_view line, std::string_view directive) {
  if (!line.starts_with(directive)) return {};
  line.remove_prefix(directive.size());
  constexpr std::string_view kPadding = " \t\r\"";
  const size_t first = line.find_first_not_of(kPadding);
  if (first == std::string_view::npos) return {};
  return std::string(line.substr(first, line.find_last_not_of(kPadding) - first + 1));
}

// 没有 BOM 的 .dsl 声明的代码页（`#SOURCE_CODE_PAGE "Cyrillic"`）；没写为空。声明在词条之前的 # 行里。
std::string dsl_code_page(std::string_view content) {
  constexpr std::string_view kDirective = "#SOURCE_CODE_PAGE";
  while (!content.empty()) {
    const size_t eol = content.find('\n');
    const std::string_view line = content.substr(0, eol);
    if (!line.empty() && line[0] != '#' && line[0] != '\r') return {};
    if (line.starts_with(kDirective)) return dsl_header_value(line, kDirective);
    if (eol == std::string_view::npos) return {};
    content.remove_prefix(eol + 1);
  }
  return {};
}

// 读不到文件返回空；编码认不出就抛异常（原样当 UTF-8 入库会「导入成功但全是乱码」）。
std::string read_dsl_file_as_utf8(const std::string& dsl_path) {
  std::ifstream file(fushi::fs_path(dsl_path), std::ios::binary | std::ios::ate);
  if (!file.is_open()) return {};
  auto size = file.tellg();
  if (size < 2) return {};
  file.seekg(0);
  std::vector<uint8_t> raw(size);
  file.read(reinterpret_cast<char*>(raw.data()), size);

  // UTF-16 LE BOM: FF FE
  if (raw.size() >= 2 && raw[0] == 0xFF && raw[1] == 0xFE) {
    std::u16string u16;
    for (size_t i = 2; i + 1 < raw.size(); i += 2) {
      u16.push_back(uint16_t(raw[i]) | (uint16_t(raw[i + 1]) << 8));
    }
    std::string result;
    utf8::utf16to8(u16.begin(), u16.end(), std::back_inserter(result));
    return result;
  }

  const std::string_view content(reinterpret_cast<const char*>(raw.data()), raw.size());
  // UTF-8 BOM: EF BB BF — skip it. 写明了是 UTF-8，坏了个别字节也照读。
  if (content.starts_with("\xEF\xBB\xBF")) return std::string(content.substr(3));
  if (utf8::is_valid(content.begin(), content.end())) return std::string(content);

  // 老 Lingvo 词典是单字节代码页，头部写着是哪一个；没写就不猜（猜错还是乱码）。
  const std::string code_page = dsl_code_page(content);
  if (const auto* table = fushi::single_byte_encoding::table_for(code_page)) {
    return fushi::single_byte_encoding::to_utf8(content, *table);
  }
  throw std::runtime_error(
      code_page.empty()
          ? std::string("unsupported text encoding; save the .dsl dictionary as UTF-8 or UTF-16 and import it again")
          : "unsupported text encoding \"" + code_page +
                "\"; save the .dsl dictionary as UTF-8 or UTF-16 and import it again");
}

// DSL 转义：反斜杠去掉、后一个字符按字面保留（`\(`、`\{`、`\\` …）。末尾落单的反斜杠原样留着。
std::string unescape_dsl(std::string_view text) {
  std::string out;
  out.reserve(text.size());
  for (size_t i = 0; i < text.size(); i++) {
    if (text[i] == '\\' && i + 1 < text.size()) i++;
    out += text[i];
  }
  return out;
}

ImportResult import_dsl(const std::string& dsl_path, const std::string& output_dir) {
  std::string content;
  try {
    content = read_dsl_file_as_utf8(dsl_path);
  } catch (const std::exception& e) {
    return {.success = false, .errors = {std::string("DSL parse error: ") + e.what()}};
  }
  if (content.empty()) {
    return {.success = false, .errors = {"failed to open or read DSL file"}};
  }

  std::string title;
  std::vector<SimpleEntry> entries;
  // 连续几行词头共用下面的释义，提交时每个词头各写一条。
  std::vector<std::string> current_headwords;
  std::string current_definition;

  auto flush_entry = [&]() {
    if (!current_definition.empty()) {
      while (!current_definition.empty() &&
             (current_definition.back() == '\n' || current_definition.back() == '\r' ||
              current_definition.back() == ' ')) {
        current_definition.pop_back();
      }
      for (auto& headword : current_headwords) {
        entries.push_back({std::move(headword), current_definition});
      }
    }
    current_headwords.clear();
    current_definition.clear();
  };

  std::istringstream stream(content);
  std::string line;

  while (std::getline(stream, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.empty()) continue;

    if (line[0] == '#') {
      if (line.starts_with("#NAME")) {
        title = dsl_header_value(line, "#NAME");
      }
      continue;
    }

    if (line[0] == '\t' || line[0] == ' ') {
      size_t start = 0;
      while (start < line.size() && (line[start] == '\t' || line[start] == ' ')) start++;
      if (start < line.size()) {
        if (!current_definition.empty()) current_definition += '\n';
        current_definition += line.substr(start);
      }
    } else {
      if (!current_definition.empty()) flush_entry();
      current_headwords.push_back(unescape_dsl(line));
    }
  }
  flush_entry();

  if (title.empty()) {
    title = fushi::fs_to_utf8(fushi::fs_path(dsl_path).stem());
  }

  // Strip DSL markup: remove [tag] markers, handle backslash escapes, convert [m] to indent
  for (auto& e : entries) {
    std::string& def = e.definition;
    std::string cleaned;
    cleaned.reserve(def.size());
    size_t i = 0;
    while (i < def.size()) {
      if (def[i] == '\\' && i + 1 < def.size()) {
        cleaned += def[i + 1];
        i += 2;
        continue;
      }
      if (def[i] == '[') {
        size_t end = def.find(']', i);
        if (end != std::string::npos) {
          i = end + 1;
          continue;
        }
      }
      cleaned += def[i];
      i++;
    }
    def = std::move(cleaned);
  }

  return dictionary_importer::write_simple_dict(title, entries, output_dir);
}

ImportResult import_yomitan(Zip& zip, const std::string& output_dir, bool low_ram,
                            const std::string& breadcrumb_dir) {
  ImportResult result;
  fushi::import_breadcrumb::set(breadcrumb_dir, "yomitan: opened zip, reading index.json");
  try {
    int index_idx = zip.find("index.json");
    if (index_idx < 0) {
      throw std::runtime_error("could not find index.json");
    }
    std::string index_content = zip.read(index_idx);
    if (index_content.empty()) {
      throw std::runtime_error("could not read index.json");
    }

    Index index;
    if (!yomitan_parser::parse_index(index_content, index)) {
      throw std::runtime_error("failed to parse index.json");
    }

    result.title = sanitize_title(std::string(index.title));

    std::filesystem::path dict_path = fushi::fs_path(output_dir) / fushi::fs_path(result.title);
    {
      auto canonical_parent = std::filesystem::weakly_canonical(fushi::fs_path(output_dir));
      auto canonical_child = std::filesystem::weakly_canonical(dict_path);
      auto rel = std::filesystem::relative(canonical_child, canonical_parent);
      if (rel.empty() || *rel.begin() == "..") {
        throw std::runtime_error("path traversal detected in dictionary title");
      }
    }
    std::string path = fushi::fs_to_utf8(dict_path);
    std::filesystem::create_directories(dict_path);

    {
      std::string index_buf;
      if (glz::write_json(index, index_buf)) {
        throw std::runtime_error("failed to write index.json");
      }
      std::ofstream index_out(fushi::fs_path(path + "/index.json"), std::ios::binary);
      index_out.write(index_buf.data(), static_cast<std::streamsize>(index_buf.size()));
      if (!index_out.good()) {
        throw std::runtime_error("failed to write index.json");
      }
    }

    int styles_idx = zip.find("styles.css");
    if (styles_idx >= 0) {
      std::string styles = zip.read(styles_idx);
      if (!styles.empty()) {
        std::ofstream styles_file(fushi::fs_path(path + "/styles.css"), std::ios::binary);
        setup_stream_exceptions(styles_file);
        styles_file.write(styles.data(), static_cast<std::streamsize>(styles.size()));
      }
    }

    const Files files = get_files(zip);
    std::future<size_t> media_thread =
        std::async(std::launch::async, [&path, &zip, &files, &breadcrumb_dir]() {
          return write_media(path, zip, files.media_files, breadcrumb_dir);
        });

    // 上游 8993838：训练 zstd dictionary（可选，失败/样本不足即空）。训练成功则
    // 落盘 dict.zstd，term glossary 用 CDict 压缩；读侧凭 dict.zstd 是否存在决定
    // 是否挂 DDict（v2 marker 门控整个词典目录）。
    fushi::import_breadcrumb::set(breadcrumb_dir, "yomitan: training zstd dictionary");
    const std::vector<char> zstd_dict = train_zstd_dict(zip, files, low_ram);
    std::unique_ptr<ZSTD_CDict, decltype(&ZSTD_freeCDict)> cdict(nullptr, ZSTD_freeCDict);
    if (!zstd_dict.empty()) {
      cdict.reset(ZSTD_createCDict(zstd_dict.data(), zstd_dict.size(), 0));

      std::ofstream dict_file(fushi::fs_path(path + "/dict.zstd"), std::ios::binary);
      setup_stream_exceptions(dict_file);
      dict_file.write(zstd_dict.data(), static_cast<std::streamsize>(zstd_dict.size()));
    }

    const bool legacy = legacy_index_forced();
    std::ofstream blobs(fushi::fs_path(path + "/blobs.bin"), std::ios::binary);
    setup_stream_exceptions(blobs);
    std::vector<std::pair<uint64_t, uint64_t>> offsets;
    uint64_t write_offset = 0;
    write_terms(blobs, offsets, zip, files.term_banks, write_offset, result, low_ram, breadcrumb_dir, cdict.get());
    const auto meta_type =
        write_meta(blobs, offsets, zip, files.meta_banks, write_offset, result, low_ram, breadcrumb_dir, !legacy);
    ankerl::unordered_dense::map<uint64_t, uint64_t> kanji_glossaries;
    write_kanji(blobs, offsets, zip, files.kanji_banks, write_offset, result, low_ram, kanji_glossaries, breadcrumb_dir);
    result.detected_type = detect_type(result, meta_type);
    if (offsets.empty()) {
      // A kanji-only dictionary still produces offsets (one per character), so
      // the only way to reach here is a dictionary with no parseable entries of
      // any kind. Keep the guard; kanji entries now count toward it.
      throw std::runtime_error("empty dictionary");
    }

    const bool key_index = write_index(path, blobs, offsets, write_offset, legacy);

    result.media_count = media_thread.get();

    // term_rules.flag：本词典是否有任何 term 带词性（rules）。读侧据此决定空
    // rules 是「Yomitan 语义：非变形词」还是「转换器根本没产出词性 → 通配」。
    // 写在 marker 之前：marker 一落地读侧就会加载，flag 必须先就位。
    blobs.flush();
    const uint64_t blobs_size = std::filesystem::file_size(fushi::fs_path(path + "/blobs.bin"));
    fushi::term_rules_flag::write(path, result.term_rules_present, blobs_size);
    // redirect_glossary.flag：本词典有没有纯重定向 glossary（Lookup 据此决定要不要在
    // 查询期逐条检测）。同样写在 marker 之前；写失败只是读侧照旧检测。
    fushi::redirect_glossary::write_flag(path, result.redirect_glossary_present, blobs_size);
    // mdx_keys.flag：Yomitan 词条按原键精确匹配（没有 StripKey 这回事），同样写下来，
    // 让「缺这个文件」只意味着存量词典（finish_simple_dict 处同理）。
    if (!fushi::mdx_key_compare::write(path, {})) {
      throw std::runtime_error("could not write mdx_keys.flag");
    }

    // v2 记录 = 格式阶梯（fork 首个版本升级）：kanji 记录带 stats 追加段 + term
    // glossary 可能使用 dict.zstd 训练字典。key.index 索引再升一级到 .fushidicts_3
    // （util/dict_marker.hpp）。旧引擎认不出新 marker 会整目录不加载（降级后新导入词典
    // 不可见，不毁数据、重导可救）；v1 存量照读不变。
    write_import_marker(path, key_index, 2);
    result.success = true;
  } catch (const std::exception& e) {
    result.success = false;
    result.errors.emplace_back(e.what());
  }

  if (!result.success && !result.title.empty()) {
    remove_tree_quietly(output_dir, result.title);
  }
  return result;
}

}  // end anonymous namespace

ImportResult dictionary_importer::write_simple_dict(const std::string& title, const std::vector<SimpleEntry>& entries,
                                                    const std::string& output_dir, const std::string& styles_css) {
  ImportResult result;
  result.detected_type = "term";
  // Recorded before open_simple_dict runs: it creates the directory and can
  // still throw afterwards (index.json, opening blobs.bin), and the failure
  // path below can only clean up a name it already knows.
  //
  // Inside the try, not before it: sanitize_title uses utfcpp's *checked* API
  // on titles over 200 bytes, so a StarDict `.ifo` bookname (fully user
  // controlled, zero validation upstream) carrying a stray 0xFF throws
  // utf8::invalid_utf8. Thrown from out here it escapes this function's own
  // catch — the caller's temp dir (`import_temp/_sd_temp`) is then never
  // removed and the classified per-domain error degrades to a bare
  // "Invalid UTF-8".
  std::string sanitized;
  try {
    sanitized = sanitize_title(title);
    result.title = sanitized;
    SimpleDictSink sink = open_simple_dict(title, output_dir);

    SimpleEntryAccumulator accumulator(sink.blobs);
    for (const auto& entry : entries) {
      if (!accumulator.add(entry.headword, entry.definition)) break;
    }
    finish_simple_dict(sink, accumulator.finish(), styles_css, result);
    result.success = true;
  } catch (const std::exception& e) {
    // The import runs on its own pthread; an escaped exception would terminate
    // the process rather than fail the import.
    result.success = false;
    result.errors.emplace_back(e.what());
  }

  if (!result.success && !sanitized.empty()) {
    remove_tree_quietly(output_dir, sanitized);
  }
  return result;
}

namespace {

// Phase 1 of writing a simple dictionary: validate the title, create the
// directory and index.json, and open blobs.bin. This happens BEFORE entries are
// processed so the accumulator can stream glossary blobs straight into the file.
SimpleDictSink open_simple_dict(const std::string& title, const std::string& output_dir) {
  SimpleDictSink sink;
  sink.title = sanitize_title(title);

  std::filesystem::path dict_path = fushi::fs_path(output_dir) / fushi::fs_path(sink.title);
  {
    auto canonical_parent = std::filesystem::weakly_canonical(fushi::fs_path(output_dir));
    auto canonical_child = std::filesystem::weakly_canonical(dict_path);
    auto rel = std::filesystem::relative(canonical_child, canonical_parent);
    if (rel.empty() || *rel.begin() == "..") {
      throw std::runtime_error("path traversal detected in dictionary title");
    }
  }
  sink.path = fushi::fs_to_utf8(dict_path);
  std::filesystem::create_directories(dict_path);

  Index index;
  index.title = std::string_view(sink.title);
  index.format = 3;
  {
    std::string index_buf;
    if (glz::write_json(index, index_buf)) {
      throw std::runtime_error("failed to write index.json");
    }
    std::ofstream index_out(fushi::fs_path(sink.path + "/index.json"), std::ios::binary);
    index_out.write(index_buf.data(), static_cast<std::streamsize>(index_buf.size()));
    if (!index_out.good()) {
      throw std::runtime_error("failed to write index.json");
    }
  }

  write_description(sink.path, {});  // 带简介的格式（MDX）随后写上自己的
  sink.blobs.open(fushi::fs_path(sink.path + "/blobs.bin"), std::ios::binary);
  setup_stream_exceptions(sink.blobs);
  return sink;
}

// Phase 2: the glossary blob region is already in blobs.bin, so append the term
// records after it, then build the offset index, hash table and bloom filter.
// Writes the optional stylesheet and the format marker.
void finish_simple_dict(SimpleDictSink& sink, SimpleDictRecords&& records_in, const std::string& styles_css,
                        ImportResult& result) {
  SimpleDictRecords records = std::move(records_in);
  if (records.data.empty()) {
    throw std::runtime_error("empty dictionary");
  }

  if (!styles_css.empty()) {
    std::ofstream styles_file(fushi::fs_path(sink.path + "/styles.css"), std::ios::binary);
    setup_stream_exceptions(styles_file);
    styles_file.write(styles_css.data(), static_cast<std::streamsize>(styles_css.size()));
  }

  // Term records sit after the blob region, so their offsets shift by its size.
  // Shifted in place: a second vector here would be another 16 bytes per entry
  // alive at the peak, which on a multi-million-entry dictionary is real money.
  for (auto& [hash, offset] : records.offsets) {
    (void)hash;
    offset += records.blob_region_size;
  }

  sink.blobs.write(records.data.data(), static_cast<std::streamsize>(records.data.size()));
  uint64_t write_offset = records.blob_region_size + records.data.size();
  result.term_count = records.count;
  std::vector<char>().swap(records.data);

  if (records.offsets.empty()) {
    throw std::runtime_error("empty dictionary");
  }

  const std::string& path = sink.path;
  const bool key_index = write_index(path, sink.blobs, records.offsets, write_offset, legacy_index_forced());

  // Simple dicts store the wildcard "*" on every term (SimpleEntryAccumulator),
  // so rules are always present; writing the flag just spares the reader the
  // legacy record scan.
  sink.blobs.flush();
  result.term_rules_present = true;
  result.redirect_glossary_present = records.redirects_present;
  const uint64_t blobs_size = std::filesystem::file_size(fushi::fs_path(path + "/blobs.bin"));
  fushi::term_rules_flag::write(path, true, blobs_size);
  fushi::redirect_glossary::write_flag(path, records.redirects_present, blobs_size);

  // headwords.index（翻阅用的有序词头表，hash/headword_index.hpp）：与补建
  // （ensure_headword_index）同一个构建函数、同一份输入——刚写完的 key.index + blobs.bin，
  // 所以两者逐字节一致；记录内存（records.data）此时已释放，构建期内存不与它叠加。
  // 可选 sidecar：写不成不让导入失败，缺文件由补建兜底。
  sink.blobs.close();
  write_headword_index(path);

  // mdx_keys.flag：每种格式导入都写（MDX 取头部声明，其余「不 strip」），所以「有完成标记、
  // 没这个文件」只意味着本功能之前导入的存量词典（ensure_mdx_key_rules）。写在 marker
  // 之前：marker 一落地读侧就会加载。
  if (!fushi::mdx_key_compare::write(path, sink.key_rules)) {
    throw std::runtime_error("could not write mdx_keys.flag");
  }
  write_import_marker(path, key_index, 1);
}

}  // namespace

namespace {
ImportResult import_dispatch(const std::string& file_path, const std::string& output_dir, bool low_ram,
                             const std::string& breadcrumb_dir) {
  std::string ext;
  {
    auto dot = file_path.rfind('.');
    if (dot != std::string::npos) {
      ext = file_path.substr(dot);
      std::transform(ext.begin(), ext.end(), ext.begin(), ::tolower);
    }
  }

  if (ext == ".mdx") return import_mdx(file_path, output_dir);
  if (ext == ".dsl") return import_dsl(file_path, output_dir);
  if (ext == ".ifo") return import_stardict(file_path, output_dir);

  Zip zip;
  if (!zip.open(file_path)) {
    return {.success = false, .errors = {"unsupported format or failed to open file"}};
  }

  if (zip.find("index.json") >= 0) {
    return import_yomitan(zip, output_dir, low_ram, breadcrumb_dir);
  }

  for (size_t i = 0; i < zip.entries.size(); i++) {
    const auto& name = zip.entries[i].name;
    if (name.size() > 4 && name.substr(name.size() - 4) == ".mdx") {
      return import_mdx_from_zip(zip, output_dir, breadcrumb_dir);
    }
  }

  for (size_t i = 0; i < zip.entries.size(); i++) {
    const auto& name = zip.entries[i].name;
    if (name.size() > 4 && name.substr(name.size() - 4) == ".ifo") {
      return import_stardict_from_zip(zip, output_dir);
    }
  }

  return {.success = false, .errors = {"unsupported dictionary format"}};
}

// A failed import on a (nearly) full volume surfaces as whatever write happened
// to hit the wall first -- an iostream failbit ("ios_base::clear: unspecified
// iostream_category error"), a map_rw ENOSPC, a zstd/temp-file error. None of
// those tell the user what to do. Tag the failure with the stable marker
// kStorageFullMarker when the cause is the disk, so the Dart side can show a
// "free up storage" message instead (BUG-2952).
//
// "The cause is the disk" = an ENOSPC actually reached us, or the volume the
// dictionary was being written to is now nearly out of space. The partial
// output has already been deleted at this point, so the free space measured
// here is what the import had to work with; less than the archive itself (or a
// 64 MiB floor) cannot hold the expanded dictionary.
bool storage_exhausted(const std::string& file_path, const std::string& output_dir, bool saw_enospc) noexcept {
  if (saw_enospc) return true;
  try {
    std::error_code ec;
    const auto info = std::filesystem::space(fushi::fs_path(output_dir), ec);
    if (ec) return false;
    uintmax_t needed = 64ull * 1024 * 1024;
    const auto input_size = std::filesystem::file_size(fushi::fs_path(file_path), ec);
    if (!ec && input_size > needed) needed = input_size;
    return info.available < needed;
  } catch (...) {
    return false;
  }
}

bool mentions_enospc(const ImportResult& r) {
  const std::string enospc = std::generic_category().message(ENOSPC);
  for (const auto& e : r.errors) {
    if (e.find(enospc) != std::string::npos) return true;
  }
  return false;
}
}  // namespace

// The public entry is the importer's exception boundary (BUG-2952). Every
// format path is supposed to turn its own failures into ImportResult::errors,
// but several did not (MDX extraction, the post-success MDD media write, the
// failure-path cleanup), and an exception escaping here goes straight into the
// FFI import thread. Catch everything once, here, so no input -- and no full
// disk -- can make the import end any other way than with a result.
ImportResult dictionary_importer::import(const std::string& file_path, const std::string& output_dir, bool low_ram,
                                        const std::string& breadcrumb_dir) {
  ImportResult result;
  bool saw_enospc = false;
  try {
    result = import_dispatch(file_path, output_dir, low_ram, breadcrumb_dir);
  } catch (const std::system_error& e) {
    saw_enospc = e.code() == std::errc::no_space_on_device;
    result = {.success = false, .errors = {e.what()}};
  } catch (const std::exception& e) {
    result = {.success = false, .errors = {e.what()}};
  } catch (...) {
    result = {.success = false, .errors = {"dictionary import failed (unknown native exception)"}};
  }
  if (!result.success) {
    if (storage_exhausted(file_path, output_dir, saw_enospc || mentions_enospc(result))) {
      result.errors.insert(result.errors.begin(), kStorageFullMarker);
    }
  }
  // Any return from here -- success or caught failure, whichever format left a
  // breadcrumb behind -- is not a crash: drop it so the next launch does not
  // misreport this import as one.
  fushi::import_breadcrumb::clear(breadcrumb_dir);
  return result;
}

namespace {

// [names] 里媒体库（media.idx + media.bin）取不到的那些，原顺序。查法与
// DictionaryQuery::get_media_file 同口径：规范化路径二分，未中再按旧式反斜杠路径；
// blob 为空的记录算取不到。没有 media.idx = 没有媒体库，原样返回；media.idx 在却读不了
// 返回 nullopt（不能把弹窗本来取得到的名字当成取不到）。
std::optional<std::vector<std::string>> names_missing_from_media_store(const std::string& dir,
                                                                       const std::vector<std::string>& names) {
  const auto idx_path = fushi::fs_path(dir + "/media.idx");
  std::error_code ec;
  if (names.empty() || !std::filesystem::exists(idx_path, ec)) return names;

  std::ifstream idx(idx_path, std::ios::binary);
  std::ifstream bin(fushi::fs_path(dir + "/media.bin"), std::ios::binary);
  if (!idx || !bin) return std::nullopt;
  const uint64_t idx_size = std::filesystem::file_size(idx_path, ec);
  if (ec) return std::nullopt;
  uint32_t count = 0;
  if (!idx.read(reinterpret_cast<char*>(&count), sizeof count)) return std::nullopt;
  if (idx_size < sizeof(uint32_t) + static_cast<uint64_t>(count) * sizeof(uint64_t)) return std::nullopt;
  std::vector<uint64_t> offsets(count);
  if (count > 0 &&
      !idx.read(reinterpret_cast<char*>(offsets.data()), static_cast<std::streamsize>(count * sizeof(uint64_t)))) {
    return std::nullopt;
  }

  std::string path_buf;
  // 1 在 / 0 不在 / -1 读不了。
  auto lookup = [&](std::string_view requested) -> int {
    size_t left = 0;
    size_t right = count;
    while (left < right) {
      const size_t mid = left + (right - left) / 2;
      bin.clear();
      bin.seekg(static_cast<std::streamoff>(offsets[mid]));
      uint16_t path_size = 0;
      if (!bin.read(reinterpret_cast<char*>(&path_size), sizeof path_size)) return -1;
      path_buf.resize(path_size);
      if (path_size > 0 && !bin.read(path_buf.data(), path_size)) return -1;
      const std::string_view indexed = path_buf;
      if (indexed < requested) {
        left = mid + 1;
      } else if (indexed > requested) {
        right = mid;
      } else {
        uint32_t blob_size = 0;
        if (!bin.read(reinterpret_cast<char*>(&blob_size), sizeof blob_size)) return -1;
        return blob_size != 0 ? 1 : 0;
      }
    }
    return 0;
  };

  std::vector<std::string> missing;
  for (const auto& name : names) {
    const std::string normalized = fushidicts::normalize_media_path(normalize_stylesheet_name(name));
    int found = lookup(normalized);
    if (found == 0) {
      std::string legacy = normalized;
      std::replace(legacy.begin(), legacy.end(), '/', '\\');
      if (legacy != normalized) found = lookup(legacy);
    }
    if (found < 0) return std::nullopt;
    if (found == 0) missing.push_back(name);
  }
  return missing;
}

}  // namespace

std::string dictionary_importer::inlined_stylesheets_marker_line(const std::vector<std::string>& names) {
  return inlined_stylesheets_marker(names);
}

// 存量迁移：见 importer.hpp。
int dictionary_importer::ensure_inlined_stylesheets_marker(const std::string& dir) {
  const std::string styles_path = dir + "/styles.css";
  std::error_code ec;
  if (!std::filesystem::is_regular_file(fushi::fs_path(styles_path), ec)) return 0;
  std::string styles;
  {
    std::ifstream in(fushi::fs_path(styles_path), std::ios::binary);
    if (!in) return -1;
    styles.assign(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
    if (in.bad()) return -1;
  }
  if (has_inlined_stylesheets_marker(styles)) return 0;

  // 只处理简单词典（MDX / StarDict / DSL 的 blobs 布局）：v1 记录，term 记录不带读音，
  // glossary 是不带训练字典的 zstd 帧。Yomitan 等（v2 记录、或带读音 / 非 term 的记录）
  // 一律不动；下面扫描途中见到任何一条不合的记录也当场判不适用。
  if (fushidicts::dict_marker::record_version(dir) != 1) return 2;
  hash::dict_index index;
  if (!index.open(dir)) return -1;
  const memory::blob_file& blobs = index.blobs();
  std::unique_ptr<ZSTD_DCtx, decltype(&ZSTD_freeDCtx)> dctx(ZSTD_createDCtx(), ZSTD_freeDCtx);
  if (!dctx) return -1;

  // 与导入同口径：只收带 <link 的记录，凑满 kCssScanEntryLimit 条为止，再交给
  // extract_linked_css_names。同一 glossary blob 被多条记录共享，只解一次。
  std::vector<SimpleEntry> sample;
  ankerl::unordered_dense::set<uint64_t> seen;
  std::string buf;
  bool any_record = false;
  bool simple = true;
  index.for_each_location([&](hash::location loc) -> bool {
    hash::for_each_record_offset(blobs, loc, [&](uint64_t record) -> bool {
      hash::term_head head;
      if (!hash::read_term_head(blobs, record, head)) return true;  // 坏记录：查询期同样读不出
      any_record = true;
      if (head.type != 0 || head.reading_len != 0) {
        simple = false;
        return false;
      }
      if (!seen.insert(head.glossary_offset).second) return true;
      const memory::blob_span glossary = blobs.view(head.glossary_offset, head.glossary_size);
      if (glossary.size < head.glossary_size) return true;
      const unsigned long long raw_size = ZSTD_getFrameContentSize(glossary.data, glossary.size);
      if (raw_size == ZSTD_CONTENTSIZE_ERROR || raw_size == ZSTD_CONTENTSIZE_UNKNOWN ||
          raw_size > kMaxGlossarySizeBytes) {
        return true;
      }
      buf.resize(static_cast<size_t>(raw_size));
      const size_t n = ZSTD_decompressDCtx(dctx.get(), buf.data(), buf.size(), glossary.data, glossary.size);
      if (ZSTD_isError(n)) return true;
      buf.resize(n);
      if (ci_find(buf, "<link", 0) == std::string_view::npos) return true;
      sample.push_back({std::string(head.key), buf});
      return sample.size() < kCssScanEntryLimit;
    });
    return simple && sample.size() < kCssScanEntryLimit;
  });
  if (!simple || !any_record) return 2;

  // 存量数据分不清某个名字当初是被内联了还是根本缺失，两种情况弹窗去取都只会 404，跳过
  // 与否渲染一致；媒体库里有的名字弹窗本来取得到，保持原行为，不写进标记。
  const std::optional<std::vector<std::string>> names =
      names_missing_from_media_store(dir, extract_linked_css_names(sample, kCssScanEntryLimit));
  if (!names) return -1;

  std::string out = inlined_stylesheets_marker(*names);
  out += '\n';
  out += styles;
  const std::string tmp_path = styles_path + ".tmp";
  {
    std::ofstream f(fushi::fs_path(tmp_path), std::ios::binary | std::ios::trunc);
    if (!f) return -1;
    f.write(out.data(), static_cast<std::streamsize>(out.size()));
    f.flush();
    if (!f) {
      f.close();
      std::filesystem::remove(fushi::fs_path(tmp_path), ec);
      return -1;
    }
  }
  std::filesystem::rename(fushi::fs_path(tmp_path), fushi::fs_path(styles_path), ec);
  if (ec) {
    std::filesystem::remove(fushi::fs_path(tmp_path), ec);
    return -1;
  }
  return 1;
}
