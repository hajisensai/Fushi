#pragma once

#include <windows.h>

#include <cstddef>
#include <cstdint>
#include <limits>

#include "sgre_voice_archive_parts.h"

namespace fushi_voice_hook {

struct SgreVoiceArchiveView {
  HANDLE file = INVALID_HANDLE_VALUE;
  HANDLE mapping = nullptr;
  const uint8_t* data = nullptr;
  size_t bytes = 0;
};

inline void CloseSgreVoiceArchive(SgreVoiceArchiveView* view) {
  if (view == nullptr) return;
  if (view->data != nullptr) UnmapViewOfFile(view->data);
  if (view->mapping != nullptr) CloseHandle(view->mapping);
  if (view->file != INVALID_HANDLE_VALUE) CloseHandle(view->file);
  *view = SgreVoiceArchiveView{};
}

inline bool OpenSgreVoiceArchive(const wchar_t* path,
                                 SgreVoiceArchiveView* view) {
  if (path == nullptr || path[0] == 0 || view == nullptr ||
      view->data != nullptr) {
    return false;
  }
  SgreVoiceArchiveView opened;
  opened.file = CreateFileW(
      path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
      nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (opened.file == INVALID_HANDLE_VALUE) return false;
  LARGE_INTEGER size = {};
  if (!GetFileSizeEx(opened.file, &size) || size.QuadPart <= 0 ||
      static_cast<uint64_t>(size.QuadPart) >
          static_cast<uint64_t>(std::numeric_limits<size_t>::max())) {
    CloseSgreVoiceArchive(&opened);
    return false;
  }
  opened.mapping =
      CreateFileMappingW(opened.file, nullptr, PAGE_READONLY, 0, 0, nullptr);
  if (opened.mapping == nullptr) {
    CloseSgreVoiceArchive(&opened);
    return false;
  }
  opened.data = static_cast<const uint8_t*>(
      MapViewOfFile(opened.mapping, FILE_MAP_READ, 0, 0, 0));
  if (opened.data == nullptr) {
    CloseSgreVoiceArchive(&opened);
    return false;
  }
  opened.bytes = static_cast<size_t>(size.QuadPart);
  *view = opened;
  return true;
}

inline bool FindSgreVoiceArchiveResourceParts(
    const SgreVoiceArchiveView& archive, const uint8_t* payload,
    size_t payload_bytes, const uint8_t* runtime_dpds, uint32_t packet_count,
    SgreVoiceArchiveResourceParts* parts) {
  return FindSgreVoiceArchiveResourcePartsInBytes(
      archive.data, archive.bytes, payload, payload_bytes, runtime_dpds,
      packet_count, parts);
}

}  // namespace fushi_voice_hook
