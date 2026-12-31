#pragma once

// Pure byte-level lookup of the chunks around one voice payload inside the
// SGRE voice_body.bin archive. Kept free of Win32 types so the parser runs in
// host-independent tests. Every byte read here comes from a file on the user's
// disk and is untrusted: all offsets, lengths and counts are range-checked
// before use.

#include <cstddef>
#include <cstdint>
#include <cstring>
#include <limits>

namespace fushi_voice_hook {

inline bool FindSgrePayloadOffsetInBytes(
    const uint8_t* archive, size_t archive_bytes, const uint8_t* payload,
    size_t payload_bytes, uint64_t* offset) {
  if (archive == nullptr || payload == nullptr || payload_bytes == 0 ||
      payload_bytes > archive_bytes || offset == nullptr) {
    return false;
  }
  const uint8_t* cursor = archive;
  const uint8_t* const last = archive + (archive_bytes - payload_bytes);
  while (cursor <= last) {
    const size_t remaining = static_cast<size_t>(last - cursor) + 1u;
    const void* found = std::memchr(cursor, payload[0], remaining);
    if (found == nullptr) return false;
    const auto* candidate = static_cast<const uint8_t*>(found);
    if (std::memcmp(candidate, payload, payload_bytes) == 0) {
      *offset = static_cast<uint64_t>(candidate - archive);
      return true;
    }
    cursor = candidate + 1;
  }
  return false;
}

struct SgreVoiceArchiveResourceParts {
  const uint8_t* fmt = nullptr;
  uint32_t fmt_bytes = 0;
  const uint8_t* dpds = nullptr;
  uint32_t dpds_bytes = 0;
  uint64_t body_offset = 0;
};

// WAVEFORMATEX with wFormatTag == WAVE_FORMAT_WMAUDIO2 and no extra bytes.
constexpr uint32_t kSgreFmtBytes = 18;

inline bool IsSgreWmaudio2Fmt(const uint8_t* fmt) {
  return fmt[0] == 0x61 && fmt[1] == 0x01;
}

// True when [offset, offset + length) lies inside [0, limit).
inline bool SgreRangeFits(uint64_t offset, uint64_t length, uint64_t limit) {
  return offset <= limit && length <= limit - offset;
}

inline uint64_t ReadSgreLittleEndian(const uint8_t* bytes, uint32_t width) {
  uint64_t value = 0;
  for (uint32_t i = 0; i < width; ++i) {
    value |= static_cast<uint64_t>(bytes[i]) << (8u * i);
  }
  return value;
}

// A PSB packed unsigned array: <0x0C + count width> <count> <0x0C + element
// width> <elements>, little endian.
struct SgrePsbArray {
  const uint8_t* elements = nullptr;
  uint32_t count = 0;
  uint32_t width = 0;
  uint64_t end = 0;  // offset just past the array, relative to the archive

  uint64_t at(uint32_t index) const {
    return ReadSgreLittleEndian(
        elements + static_cast<size_t>(index) * width, width);
  }
};

// One voice entry carries a handful of chunks. The ceiling only bounds the
// work a malformed file can demand.
constexpr uint32_t kSgrePsbMaxChunks = 4096;

inline bool ReadSgrePsbArray(const uint8_t* archive, uint64_t archive_bytes,
                             uint64_t offset, SgrePsbArray* array) {
  constexpr uint8_t kWidthBase = 0x0C;
  constexpr uint32_t kMaxWidth = 8;
  if (!SgreRangeFits(offset, 1, archive_bytes)) return false;
  const uint32_t count_width =
      static_cast<uint8_t>(archive[offset] - kWidthBase);
  if (count_width == 0 || count_width > kMaxWidth ||
      !SgreRangeFits(offset + 1, count_width + 1u, archive_bytes)) {
    return false;
  }
  const uint64_t count = ReadSgreLittleEndian(archive + offset + 1,
                                              count_width);
  const uint64_t width_offset = offset + 1 + count_width;
  const uint32_t width =
      static_cast<uint8_t>(archive[width_offset] - kWidthBase);
  if (count > kSgrePsbMaxChunks || width == 0 || width > kMaxWidth ||
      !SgreRangeFits(width_offset + 1, count * width, archive_bytes)) {
    return false;
  }
  array->elements = archive + width_offset + 1;
  array->count = static_cast<uint32_t>(count);
  array->width = width;
  array->end = width_offset + 1 + count * width;
  return true;
}

// The chunk table of one PSB entry, with every chunk proven to be in range.
struct SgrePsbChunkTable {
  SgrePsbArray offsets;
  SgrePsbArray lengths;
  uint64_t data_offset = 0;  // relative to the archive

  uint32_t count() const { return offsets.count; }
  uint64_t chunk_offset(uint32_t index) const {
    return data_offset + offsets.at(index);
  }
  uint64_t chunk_length(uint32_t index) const { return lengths.at(index); }
};

constexpr uint8_t kSgrePsbMagic[4] = {'P', 'S', 'B', 0};
constexpr uint32_t kSgrePsbMinHeaderBytes = 40;

// PSB header fields used here (little endian, offsets relative to the entry):
//   0 "PSB\0"   4 u16 version   24 u32 chunk offset array
//   28 u32 chunk length array   32 u32 chunk data
inline bool ReadSgrePsbChunkTable(const uint8_t* archive,
                                  uint64_t archive_bytes, uint64_t entry,
                                  SgrePsbChunkTable* table) {
  if (!SgreRangeFits(entry, kSgrePsbMinHeaderBytes, archive_bytes) ||
      std::memcmp(archive + entry, kSgrePsbMagic, sizeof(kSgrePsbMagic)) !=
          0) {
    return false;
  }
  const uint8_t* const header = archive + entry;
  const uint64_t version = ReadSgreLittleEndian(header + 4, 2);
  const uint64_t offsets_at = ReadSgreLittleEndian(header + 24, 4);
  const uint64_t lengths_at = ReadSgreLittleEndian(header + 28, 4);
  const uint64_t data_at = ReadSgreLittleEndian(header + 32, 4);
  if (version < 1 || version > 4 || offsets_at < kSgrePsbMinHeaderBytes ||
      lengths_at < kSgrePsbMinHeaderBytes ||
      !SgreRangeFits(entry, data_at, archive_bytes)) {
    return false;
  }
  SgrePsbChunkTable parsed;
  parsed.data_offset = entry + data_at;
  // Metadata must end before the chunk data starts, so both arrays are read
  // with the data offset as their limit.
  if (!ReadSgrePsbArray(archive, parsed.data_offset, entry + offsets_at,
                        &parsed.offsets) ||
      !ReadSgrePsbArray(archive, parsed.data_offset, entry + lengths_at,
                        &parsed.lengths) ||
      parsed.offsets.count != parsed.lengths.count) {
    return false;
  }
  const uint64_t data_limit = archive_bytes - parsed.data_offset;
  for (uint32_t i = 0; i < parsed.count(); ++i) {
    if (!SgreRangeFits(parsed.offsets.at(i), parsed.lengths.at(i),
                       data_limit)) {
      return false;
    }
  }
  *table = parsed;
  return true;
}

inline bool SgreRangesOverlap(uint64_t a, uint64_t a_bytes, uint64_t b,
                              uint64_t b_bytes) {
  return a < b + b_bytes && b < a + a_bytes;
}

// Resolves fmt/dpds from the entry's own chunk table. Order and padding of the
// chunks are whatever the table says. Each role is proven by content: the body
// chunk starts at the matched payload, dpds equals the runtime table, fmt is an
// 18-byte WMAUDIO2 WAVEFORMATEX. Overlapping roles and several different fmt
// candidates are rejected instead of guessed.
inline bool ResolveSgrePartsFromChunkTable(
    const uint8_t* archive, const SgrePsbChunkTable& table,
    uint64_t body_offset, uint64_t payload_bytes, const uint8_t* runtime_dpds,
    uint32_t dpds_bytes, SgreVoiceArchiveResourceParts* parts) {
  uint64_t body_bytes = 0;
  for (uint32_t i = 0; i < table.count(); ++i) {
    if (table.chunk_offset(i) == body_offset &&
        table.chunk_length(i) >= payload_bytes) {
      body_bytes = table.chunk_length(i);
      break;
    }
  }
  if (body_bytes == 0) return false;

  const uint8_t* fmt = nullptr;
  const uint8_t* dpds = nullptr;
  for (uint32_t i = 0; i < table.count(); ++i) {
    const uint64_t offset = table.chunk_offset(i);
    const uint64_t length = table.chunk_length(i);
    if (SgreRangesOverlap(offset, length, body_offset, body_bytes)) continue;
    const uint8_t* const chunk = archive + offset;
    if (length == kSgreFmtBytes && IsSgreWmaudio2Fmt(chunk)) {
      if (fmt != nullptr && std::memcmp(fmt, chunk, kSgreFmtBytes) != 0) {
        return false;
      }
      if (fmt == nullptr) fmt = chunk;
    } else if (dpds == nullptr && length == dpds_bytes &&
               std::memcmp(chunk, runtime_dpds, dpds_bytes) == 0) {
      dpds = chunk;
    }
  }
  if (fmt == nullptr || dpds == nullptr ||
      SgreRangesOverlap(static_cast<uint64_t>(fmt - archive), kSgreFmtBytes,
                        static_cast<uint64_t>(dpds - archive), dpds_bytes)) {
    return false;
  }
  parts->fmt = fmt;
  parts->fmt_bytes = kSgreFmtBytes;
  parts->dpds = dpds;
  parts->dpds_bytes = dpds_bytes;
  parts->body_offset = body_offset;
  return true;
}

// The archive stores whole PSB entries back to back, so the entry owning a
// payload is the nearest well-formed PSB header in front of it. A magic that
// occurs by chance inside other data fails the table checks and is skipped;
// the ceiling only bounds the work a malformed file can demand.
inline bool FindSgrePartsByChunkTable(
    const uint8_t* archive, uint64_t archive_bytes, uint64_t body_offset,
    uint64_t payload_bytes, const uint8_t* runtime_dpds, uint32_t dpds_bytes,
    SgreVoiceArchiveResourceParts* parts) {
  constexpr uint32_t kMaxMalformedHeaders = 64;
  if (body_offset < kSgrePsbMinHeaderBytes) return false;
  uint32_t malformed = 0;
  for (uint64_t next = body_offset - kSgrePsbMinHeaderBytes + 1; next > 0;
       --next) {
    const uint64_t entry = next - 1;
    if (archive[entry] != kSgrePsbMagic[0] ||
        std::memcmp(archive + entry, kSgrePsbMagic, sizeof(kSgrePsbMagic)) !=
            0) {
      continue;
    }
    SgrePsbChunkTable table;
    if (ReadSgrePsbChunkTable(archive, archive_bytes, entry, &table)) {
      return ResolveSgrePartsFromChunkTable(archive, table, body_offset,
                                            payload_bytes, runtime_dpds,
                                            dpds_bytes, parts);
    }
    if (++malformed >= kMaxMalformedHeaders) return false;
  }
  return false;
}

// The layout measured on the official archive: fmt, two zero bytes, dpds, body.
// Archives accepted here before chunk-table support keep byte-identical
// results. Remove once the chunk table has been confirmed on a real official
// archive; it describes the same chunks.
inline bool MatchSgreOfficialLayout(
    const uint8_t* archive, uint64_t body_offset, const uint8_t* runtime_dpds,
    uint32_t dpds_bytes, SgreVoiceArchiveResourceParts* parts) {
  constexpr uint32_t kPsbPaddingBytes = 2;
  const uint64_t prefix_bytes =
      static_cast<uint64_t>(kSgreFmtBytes) + kPsbPaddingBytes + dpds_bytes;
  if (body_offset < prefix_bytes) return false;
  const uint8_t* const dpds = archive + body_offset - dpds_bytes;
  const uint8_t* const fmt = dpds - kPsbPaddingBytes - kSgreFmtBytes;
  if (std::memcmp(dpds, runtime_dpds, dpds_bytes) != 0 ||
      !IsSgreWmaudio2Fmt(fmt) || fmt[kSgreFmtBytes] != 0 ||
      fmt[kSgreFmtBytes + 1] != 0) {
    return false;
  }
  parts->fmt = fmt;
  parts->fmt_bytes = kSgreFmtBytes;
  parts->dpds = dpds;
  parts->dpds_bytes = dpds_bytes;
  parts->body_offset = body_offset;
  return true;
}

inline bool FindSgreVoiceArchiveResourcePartsInBytes(
    const uint8_t* archive, size_t archive_bytes, const uint8_t* payload,
    size_t payload_bytes, const uint8_t* runtime_dpds, uint32_t packet_count,
    SgreVoiceArchiveResourceParts* parts) {
  if (archive == nullptr || payload_bytes < 256 || runtime_dpds == nullptr ||
      packet_count == 0 || parts == nullptr ||
      static_cast<uint64_t>(packet_count) * 4u >
          std::numeric_limits<uint32_t>::max()) {
    return false;
  }
  uint64_t body_offset = 0;
  if (!FindSgrePayloadOffsetInBytes(archive, archive_bytes, payload,
                                    payload_bytes, &body_offset)) {
    return false;
  }
  const uint32_t dpds_bytes = packet_count * 4u;
  return MatchSgreOfficialLayout(archive, body_offset, runtime_dpds,
                                 dpds_bytes, parts) ||
         FindSgrePartsByChunkTable(archive, archive_bytes, body_offset,
                                   payload_bytes, runtime_dpds, dpds_bytes,
                                   parts);
}

}  // namespace fushi_voice_hook
