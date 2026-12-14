// headwords.index 构建期内存上限（spec docs/specs/2026-12-10-mdx-browse-mode.md §3.7 / R1，
// 第 1 批验收 ⑥）。
//
// 构建（hash::headword_index::build）要把每个键的 fold、每条记录引用的 blob 放进内存排序，
// 峰值随键数 / 记录数线性增长；大辞林 287 万键、396 万记录，iOS 上要防 jetsam。这里在
// 子进程里只跑补建（ensure_headword_index，与导入时同一个构建函数），Windows 上读子进程的
// 峰值私有提交（PeakPagefileUsage：映射的 blobs.bin / key.index 是文件页，不计入），要求
// 不超过「固定开销 + 每条记录 kBytesPerRecord」。其它平台的 RSS 会把文件页也算进去，只核对
// 结果。补建产物与导入产物逐字节相同也在这里顺带核对（大一点的输入）。
//
// 不沿用 import_memory_bound_test 的「整个导入」子进程：导入本身的记录缓冲（records.data，
// 约 40 B / 记录）与 key.index 构建会淹没这里要钉的量；而导入时的构建发生在 records.data
// 释放之后（importer.cpp finish_simple_dict），两者不叠加，所以单测构建就是导入期新增的峰值。
//
// Usage: headword_index_memory_test  (no args) -> exit 0 on PASS.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

#ifdef _WIN32
#include <windows.h>
#include <psapi.h>
#else
#include <sys/wait.h>
#include <unistd.h>
#endif

#include "fushidicts/headword_browser.hpp"
#include "fushidicts/importer.hpp"
#include "zip_fixture.hpp"

namespace {

namespace fs = std::filesystem;

constexpr int kKeys = 300000;      // 不同的键
constexpr int kAliasEvery = 4;     // 每 4 个键多一个共享 blob 的别名键
constexpr int kDupEvery = 10;      // 每 10 个键多一条同名记录
// 预算：固定开销（CRT / 静态库 / 第一遍的 offset 表头读取）+ 每条记录的构建期结构。
// 实测（MSVC Release，本测试 40.5 万记录）：峰值 31.4 MiB，扣掉固定部分约 50 B / 记录；
// 预算取 80 B / 记录。大辞林实测见 spec §3.7。
constexpr size_t kFixedBytes = size_t{12} << 20;
constexpr size_t kBytesPerRecord = 80;

int g_fail = 0;

void fail(const std::string& msg) {
  std::fprintf(stderr, "FAIL: %s\n", msg.c_str());
  ++g_fail;
}

std::string read_all(const std::string& path) {
  std::ifstream in(fs::u8path(path), std::ios::binary);
  return {std::istreambuf_iterator<char>(in), {}};
}

int child_ensure(const std::string& dir) { return ensure_headword_index(dir) == 1 ? 0 : 3; }

// 键一半 ASCII（快路）、一半片假名 + 汉字（utf8proc 慢路），fold 长度接近真实国语辞典。
std::string key_for(int i) {
  char buf[64];
  if (i % 2 == 0) {
    std::snprintf(buf, sizeof(buf), "Headword-%07d", i);
  } else {
    std::snprintf(buf, sizeof(buf), "カタカナ見出し【語%07d】", i);
  }
  return buf;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc == 3 && std::strcmp(argv[1], "--child-ensure") == 0) return child_ensure(argv[2]);

  const std::string out_dir = fushi_test::temp_dir() + "/fushi_headword_mem";
  std::error_code ec;
  fs::remove_all(fs::u8path(out_dir), ec);
  std::vector<SimpleEntry> entries;
  entries.reserve(kKeys + kKeys / kAliasEvery + kKeys / kDupEvery);
  for (int i = 0; i < kKeys; i++) entries.push_back({key_for(i), "<p>definition " + std::to_string(i) + "</p>"});
  for (int i = 0; i < kKeys; i += kAliasEvery) {
    entries.push_back({"alias-" + key_for(i), "<p>definition " + std::to_string(i) + "</p>"});
  }
  for (int i = 0; i < kKeys; i += kDupEvery) {
    entries.push_back({key_for(i), "<p>second record " + std::to_string(i) + "</p>"});
  }
  const size_t records = entries.size();
  const ImportResult r = dictionary_importer::write_simple_dict("MemBound", entries, out_dir);
  std::vector<SimpleEntry>().swap(entries);
  if (!r.success) {
    std::fprintf(stderr, "FAIL: write_simple_dict\n");
    return 1;
  }
  const std::string dir = out_dir + "/" + r.title;
  const std::string index_file = dir + "/headwords.index";
  const std::string imported = read_all(index_file);
  if (imported.empty()) fail("import wrote no headwords.index");
  fs::remove(fs::u8path(index_file), ec);

#ifdef _WIN32
  std::string cmd = "\"" + std::string(argv[0]) + "\" --child-ensure \"" + dir + "\"";
  STARTUPINFOA si{};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi{};
  if (!CreateProcessA(nullptr, cmd.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) {
    std::fprintf(stderr, "FAIL: could not start the child\n");
    return 1;
  }
  WaitForSingleObject(pi.hProcess, INFINITE);
  DWORD code = 1;
  GetExitCodeProcess(pi.hProcess, &code);
  PROCESS_MEMORY_COUNTERS pmc{};
  pmc.cb = sizeof(pmc);
  const bool measured = GetProcessMemoryInfo(pi.hProcess, &pmc, sizeof(pmc)) != 0;
  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  if (code != 0) fail("child ensure failed with exit code " + std::to_string(code));
  if (!measured) fail("could not read the child's memory counters");
  const size_t budget = kFixedBytes + kBytesPerRecord * records;
  const size_t peak = pmc.PeakPagefileUsage;
  std::fprintf(stderr,
               "INFO child build peak private commit %.1f MiB for %zu records / %d+ keys "
               "(%.0f B/record over the fixed part; budget %.1f MiB)\n",
               peak / 1048576.0, records, kKeys, peak > kFixedBytes ? double(peak - kFixedBytes) / records : 0.0,
               budget / 1048576.0);
  if (measured && peak > budget) fail("headwords.index build exceeded its memory budget");
#else
  const pid_t pid = fork();
  if (pid == 0) {
    execl(argv[0], argv[0], "--child-ensure", dir.c_str(), static_cast<char*>(nullptr));
    _exit(127);
  }
  int status = 0;
  waitpid(pid, &status, 0);
  if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) fail("child ensure failed");
  std::fprintf(stderr, "INFO peak-memory assertion runs on Windows only\n");
#endif

  if (read_all(index_file) != imported) fail("rebuilt headwords.index differs from the imported one");
  fs::remove_all(fs::u8path(out_dir), ec);
  if (g_fail) {
    std::fprintf(stderr, "headword_index_memory_test: %d failure(s)\n", g_fail);
    return 1;
  }
  std::printf("headword_index_memory_test: PASS\n");
  return 0;
}
