#pragma once
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <string>
#include <thread>
#include <vector>

#include "../memory/memory.hpp"
#include "../util/fs_utf8.hpp"

// 词典目录里可重建的旁表（headwords.index、search_scopes.index）的提交方式。
namespace hash {

inline std::string tmp_path_for(const std::string& final_path) {
  const auto stamp = static_cast<unsigned long long>(std::chrono::steady_clock::now().time_since_epoch().count());
  const auto tid = static_cast<unsigned long long>(std::hash<std::thread::id>{}(std::this_thread::get_id()));
  char suffix[64];
  std::snprintf(suffix, sizeof(suffix), ".%llx-%llx.tmp", stamp, tid);
  return final_path + suffix;
}

// 写 [bytes] 到 [path]：同目录唯一临时文件 → 落盘 → 改名提交。目标被别的引擎映射着
// （Windows 上改名覆盖会失败）时先摘掉旧名字再改名（memory::remove_file 是 POSIX 语义，
// 已有映射照常可读）。
inline bool commit_file(const std::string& path, const std::vector<uint8_t>& bytes) {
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

}  // namespace hash
