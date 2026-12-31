// Chunk lookup inside voice_body.bin, on synthetic archives only: no game or
// patch bytes are used here.
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

#include "../hook/adapters/sgre_voice_archive_parts.h"

namespace {

using fushi_voice_hook::FindSgreVoiceArchiveResourcePartsInBytes;
using fushi_voice_hook::SgreVoiceArchiveResourceParts;
using Bytes = std::vector<uint8_t>;

struct Chunk {
  uint64_t offset;
  uint64_t length;
};

void PutLe(Bytes* out, uint64_t value, uint32_t width) {
  for (uint32_t i = 0; i < width; ++i) {
    out->push_back(static_cast<uint8_t>(value >> (8 * i)));
  }
}

void SetU32(Bytes* out, size_t at, uint32_t value) {
  for (uint32_t i = 0; i < 4; ++i) {
    (*out)[at + i] = static_cast<uint8_t>(value >> (8 * i));
  }
}

void PutArray(Bytes* out, const std::vector<uint64_t>& values,
              uint32_t width) {
  out->push_back(0x0D);
  PutLe(out, values.size(), 1);
  out->push_back(static_cast<uint8_t>(0x0C + width));
  for (uint64_t value : values) PutLe(out, value, width);
}

// A minimal PSB entry: header, chunk tables, then [data] at a 16-byte boundary.
Bytes MakePsb(const std::vector<Chunk>& chunks, const Bytes& data,
              uint32_t width = 4) {
  Bytes out(44, 0);
  std::memcpy(out.data(), "PSB", 4);
  out[4] = 3;
  std::vector<uint64_t> offsets;
  std::vector<uint64_t> lengths;
  for (const Chunk& chunk : chunks) {
    offsets.push_back(chunk.offset);
    lengths.push_back(chunk.length);
  }
  SetU32(&out, 24, static_cast<uint32_t>(out.size()));
  PutArray(&out, offsets, width);
  SetU32(&out, 28, static_cast<uint32_t>(out.size()));
  PutArray(&out, lengths, width);
  while (out.size() % 16 != 0) out.push_back(0);
  SetU32(&out, 32, static_cast<uint32_t>(out.size()));
  out.insert(out.end(), data.begin(), data.end());
  return out;
}

Bytes Join(std::initializer_list<Bytes> parts) {
  Bytes out;
  for (const Bytes& part : parts) {
    out.insert(out.end(), part.begin(), part.end());
  }
  return out;
}

Bytes MakePayload(uint8_t seed, size_t bytes = 300) {
  Bytes out(bytes);
  for (size_t i = 0; i < bytes; ++i) {
    out[i] = static_cast<uint8_t>(i * 7 + seed);
  }
  return out;
}

const uint32_t kDpds[4] = {2048, 4096, 8192, 12288};

Bytes DpdsBytes() {
  Bytes out;
  for (uint32_t value : kDpds) PutLe(&out, value, 4);
  return out;
}

Bytes FmtBytes(uint8_t channels = 1) {
  Bytes out(18, 0);
  out[0] = 0x61;
  out[1] = 0x01;
  out[2] = channels;
  out[4] = 0x80;
  out[5] = 0xBB;
  return out;
}

bool Find(const Bytes& archive, const Bytes& payload,
          SgreVoiceArchiveResourceParts* parts) {
  const Bytes dpds = DpdsBytes();
  return FindSgreVoiceArchiveResourcePartsInBytes(
      archive.data(), archive.size(), payload.data(), payload.size(),
      dpds.data(), 4, parts);
}

// The parser as it was before chunk-table support, for the official layout.
bool FindFixedLayout(const Bytes& archive, uint64_t body, size_t* fmt,
                     size_t* dpds) {
  if (body < 36) return false;
  *dpds = static_cast<size_t>(body - 16);
  *fmt = *dpds - 20;
  return std::memcmp(archive.data() + *dpds, DpdsBytes().data(), 16) == 0 &&
         archive[*fmt] == 0x61 && archive[*fmt + 1] == 0x01 &&
         archive[*fmt + 18] == 0 && archive[*fmt + 19] == 0;
}

void ExpectParts(const Bytes& archive, const Bytes& payload, uint64_t fmt,
                 uint64_t dpds, uint64_t body) {
  SgreVoiceArchiveResourceParts parts;
  assert(Find(archive, payload, &parts));
  assert(parts.fmt == archive.data() + fmt);
  assert(parts.fmt_bytes == 18);
  assert(parts.dpds == archive.data() + dpds);
  assert(parts.dpds_bytes == 16);
  assert(parts.body_offset == body);
}

void ExpectRejected(const Bytes& archive, const Bytes& payload) {
  SgreVoiceArchiveResourceParts parts;
  assert(!Find(archive, payload, &parts));
  assert(parts.fmt == nullptr && parts.dpds == nullptr);
}

const Bytes kPadding = {0, 0};

void TestOfficialLayout() {
  const Bytes payload = MakePayload(1);
  const Bytes data = Join({FmtBytes(), kPadding, DpdsBytes(), payload});
  const Bytes archive =
      MakePsb({{0, 18}, {20, 16}, {36, payload.size()}}, data);
  const size_t base = archive.size() - data.size();
  ExpectParts(archive, payload, base, base + 20, base + 36);
  size_t fmt = 0;
  size_t dpds = 0;
  assert(FindFixedLayout(archive, base + 36, &fmt, &dpds));
  assert(fmt == base && dpds == base + 20);

  // The table alone describes the same chunks as the fixed layout.
  SgreVoiceArchiveResourceParts parts;
  assert(fushi_voice_hook::FindSgrePartsByChunkTable(
      archive.data(), archive.size(), base + 36, payload.size(),
      DpdsBytes().data(), 16, &parts));
  assert(parts.fmt == archive.data() + base);
  assert(parts.dpds == archive.data() + base + 20);

  // An official-layout archive whose header cannot be read as PSB keeps the
  // result it had before.
  Bytes unreadable = archive;
  unreadable[0] = 'X';
  ExpectParts(unreadable, payload, base, base + 20, base + 36);
}

void TestPackedAndReorderedLayouts() {
  const Bytes payload = MakePayload(2);
  for (uint32_t width : {2u, 3u, 4u, 8u}) {
    const Bytes packed = Join({FmtBytes(), DpdsBytes(), payload});
    const Bytes archive =
        MakePsb({{0, 18}, {18, 16}, {34, payload.size()}}, packed, width);
    const size_t base = archive.size() - packed.size();
    size_t fmt = 0;
    size_t dpds = 0;
    assert(!FindFixedLayout(archive, base + 34, &fmt, &dpds));
    ExpectParts(archive, payload, base, base + 18, base + 34);

    const Bytes reversed = Join({DpdsBytes(), FmtBytes(), payload});
    const Bytes archive2 =
        MakePsb({{0, 16}, {16, 18}, {34, payload.size()}}, reversed, width);
    const size_t base2 = archive2.size() - reversed.size();
    ExpectParts(archive2, payload, base2 + 16, base2, base2 + 34);
  }
  // Table order and physical order are independent, and the body may come
  // first or be followed by unused chunk bytes.
  const Bytes data = Join({payload, {9, 9, 9, 9}, DpdsBytes(), FmtBytes()});
  const Bytes archive = MakePsb(
      {{payload.size() + 20, 18}, {0, payload.size() + 4},
       {payload.size() + 4, 16}},
      data);
  const size_t base = archive.size() - data.size();
  ExpectParts(archive, payload, base + payload.size() + 20,
              base + payload.size() + 4, base);
}

void TestEntrySelection() {
  // Each payload resolves inside its own entry, never a neighbour's chunks.
  const Bytes first = MakePayload(3);
  const Bytes second = MakePayload(4);
  const Bytes data1 = Join({FmtBytes(1), DpdsBytes(), first});
  const Bytes data2 = Join({FmtBytes(2), DpdsBytes(), second});
  const Bytes entry1 =
      MakePsb({{0, 18}, {18, 16}, {34, first.size()}}, data1);
  const Bytes entry2 =
      MakePsb({{0, 18}, {18, 16}, {34, second.size()}}, data2);
  const Bytes archive = Join({entry1, entry2});
  const size_t base1 = entry1.size() - data1.size();
  const size_t base2 = archive.size() - data2.size();
  ExpectParts(archive, first, base1, base1 + 18, base1 + 34);
  ExpectParts(archive, second, base2, base2 + 18, base2 + 34);

  // The nearest entry does not list this payload: do not borrow from the
  // previous one.
  const Bytes orphan = MakePayload(5);
  ExpectRejected(Join({entry1, orphan}), orphan);

  // A magic inside chunk bytes is not an entry.
  Bytes junk(64, 0xFF);
  std::memcpy(junk.data() + 8, "PSB", 4);
  const Bytes data3 = Join({FmtBytes(), DpdsBytes(), junk, first});
  const Bytes archive3 = MakePsb(
      {{0, 18}, {18, 16}, {34, 64}, {98, first.size()}}, data3);
  const size_t base3 = archive3.size() - data3.size();
  ExpectParts(archive3, first, base3, base3 + 18, base3 + 98);
  // ... and a file full of them is given up on.
  Bytes flood;
  for (int i = 0; i < 100; ++i) flood.insert(flood.end(), junk.begin(),
                                             junk.end());
  ExpectRejected(Join({entry1, flood, orphan}), orphan);
}

void TestMalformedTables() {
  const Bytes payload = MakePayload(6);
  const Bytes data = Join({FmtBytes(), DpdsBytes(), payload});
  const Chunk fmt = {0, 18};
  const Chunk dpds = {18, 16};
  const Chunk body = {34, payload.size()};
  const uint64_t huge = UINT64_MAX;

  // Out of range and wrapping values.
  ExpectRejected(MakePsb({{data.size(), 18}, dpds, body}, data), payload);
  ExpectRejected(MakePsb({fmt, {18, data.size()}, body}, data), payload);
  ExpectRejected(MakePsb({fmt, dpds, {34, payload.size() + 1}}, data),
                 payload);
  ExpectRejected(MakePsb({{huge - 8, 18}, dpds, body}, data, 8), payload);
  ExpectRejected(MakePsb({fmt, {18, huge}, body}, data, 8), payload);
  ExpectRejected(MakePsb({fmt, dpds, {34, huge - 33}}, data, 8), payload);

  // Body chunk elsewhere or shorter than what the engine submitted.
  ExpectRejected(MakePsb({fmt, dpds, {35, payload.size() - 1}}, data),
                 payload);
  ExpectRejected(MakePsb({fmt, dpds, {34, payload.size() - 1}}, data),
                 payload);
  // Missing roles.
  ExpectRejected(MakePsb({dpds, body}, data), payload);
  ExpectRejected(MakePsb({fmt, body}, data), payload);
  ExpectRejected(MakePsb({}, data), payload);

  // fmt and dpds overlapping each other: 0x61 0x01 sits inside dpds.
  const uint32_t tricky[4] = {2048, 0x0161, 8192, 12288};
  Bytes tricky_dpds;
  for (uint32_t value : tricky) PutLe(&tricky_dpds, value, 4);
  const Bytes tricky_data = Join({tricky_dpds, Bytes(18, 0), payload});
  const Bytes overlap =
      MakePsb({{0, 16}, {4, 18}, {34, payload.size()}}, tricky_data);
  SgreVoiceArchiveResourceParts parts;
  assert(!FindSgreVoiceArchiveResourcePartsInBytes(
      overlap.data(), overlap.size(), payload.data(), payload.size(),
      tricky_dpds.data(), 4, &parts));
  // fmt overlapping the body.
  Bytes fmt_body = payload;
  fmt_body[0] = 0x61;
  fmt_body[1] = 0x01;
  const Bytes body_data = Join({DpdsBytes(), fmt_body});
  ExpectRejected(
      MakePsb({{0, 16}, {16, 18}, {16, fmt_body.size()}}, body_data),
      fmt_body);

  // Two different fmt chunks are ambiguous; identical copies are not.
  const Bytes two = Join({FmtBytes(1), FmtBytes(2), DpdsBytes(), payload});
  const std::vector<Chunk> two_chunks = {
      {0, 18}, {18, 18}, {36, 16}, {52, payload.size()}};
  ExpectRejected(MakePsb(two_chunks, two), payload);
  const Bytes same = Join({FmtBytes(1), FmtBytes(1), DpdsBytes(), payload});
  const Bytes same_archive = MakePsb(two_chunks, same);
  const size_t base = same_archive.size() - same.size();
  ExpectParts(same_archive, payload, base, base + 36, base + 52);

  // Header fields and array descriptors.
  const Bytes good = MakePsb({fmt, dpds, body}, data);
  for (size_t field : {size_t{24}, size_t{28}, size_t{32}}) {
    for (uint32_t value :
         {0u, 8u, static_cast<uint32_t>(good.size()), 0xFFFFFFFFu}) {
      Bytes bad = good;
      SetU32(&bad, field, value);
      ExpectRejected(bad, payload);
    }
  }
  for (uint8_t value : {uint8_t{0x00}, uint8_t{0x0C}, uint8_t{0x15}, uint8_t{0xFF}}) {
    Bytes bad = good;
    bad[44] = value;  // width of the count
    ExpectRejected(bad, payload);
    bad = good;
    bad[46] = value;  // width of the elements
    ExpectRejected(bad, payload);
  }
  Bytes bad = good;
  bad[45] = 2;  // the arrays disagree on the chunk count
  ExpectRejected(bad, payload);
  bad[45] = 0xFF;
  ExpectRejected(bad, payload);
  bad = good;
  bad[4] = 9;  // unknown version
  ExpectRejected(bad, payload);

  // Any single corrupted metadata byte and any truncation must stay in bounds
  // (run under ASan) and never yield pointers outside the archive.
  const size_t metadata = good.size() - data.size();
  for (size_t at = 0; at < metadata; ++at) {
    for (int value = 0; value < 256; ++value) {
      Bytes mutated = good;
      mutated[at] = static_cast<uint8_t>(value);
      SgreVoiceArchiveResourceParts found;
      if (!Find(mutated, payload, &found)) continue;
      assert(std::memcmp(found.fmt, FmtBytes().data(), 18) == 0);
      assert(std::memcmp(found.dpds, DpdsBytes().data(), 16) == 0);
    }
  }
  for (size_t cut = 0; cut <= metadata + 34; ++cut) {
    SgreVoiceArchiveResourceParts found;
    Find(Bytes(good.begin() + static_cast<std::ptrdiff_t>(cut), good.end()),
         payload, &found);
  }
}

}  // namespace

int main() {
  TestOfficialLayout();
  TestPackedAndReorderedLayouts();
  TestEntrySelection();
  TestMalformedTables();
  std::puts("sgre_voice_archive_test: 4 groups passed");
  return 0;
}
