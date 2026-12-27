#pragma once

#include <algorithm>
#include <string>

namespace fushidicts {

inline std::string normalize_media_path(std::string path) {
  std::ranges::replace(path, '\\', '/');
  while (!path.empty() && path.front() == '/') {
    path.erase(path.begin());
  }
  return path;
}

// 词典 HTML 里的资源引用是 URL，非 ASCII 文件名常写成 `%E5%8F%A3…`；资源表里存的是原名。
// 只解合法的 `%XX`，其余原样（文件名里真有 `%` 的由调用方先按原名找）。
inline std::string percent_decode_media_path(const std::string& path) {
  const auto hex = [](char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
  };
  std::string out;
  out.reserve(path.size());
  for (size_t i = 0; i < path.size(); i++) {
    if (path[i] == '%' && i + 2 < path.size()) {
      const int high = hex(path[i + 1]);
      const int low = hex(path[i + 2]);
      if (high >= 0 && low >= 0) {
        out.push_back(static_cast<char>(high * 16 + low));
        i += 2;
        continue;
      }
    }
    out.push_back(path[i]);
  }
  return out;
}

}
