// 翻阅词头表基准（spec docs/specs/2026-12-10-mdx-browse-mode.md §3.6 / §3.7 的实测）：
//
//   headword_bench <词典目录> [--rebuild] [--iters N] [--hide 前缀]... [查询词...]
//
// 1. 补建 headwords.index（ensure_headword_index）：--rebuild 先删掉现有文件。报耗时、
//    索引体积、本进程峰值私有提交的增量（Windows：PeakPagefileUsage，映射的文件页不计入；
//    其它平台报 ru_maxrss，含文件页，只作参考）。
// 2. 装载词典，对每个查询词做前方一致（每本 50 行）：第 1 次（冷）与之后 N 次的平均，
//    报 total / total_capped 与前几行。再量一次 sections 与 window。
// 3. 给了 --hide（可重复）时：带隐藏前缀再量 sections（首次含隐藏集构建 / 之后走缓存）、
//    检索、window。
// **会写词典目录里的 headwords.index**，只对测试用的副本 / 隔离目录用。
//
//   headword_bench --import <源 .mdx> <输出目录>
// 先把一本 MDX 导入到隔离目录（导入端同时写 headwords.index / description.html），打印
// 词典目录与导入耗时，之后对那个目录跑上面的用法。
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

#ifdef _WIN32
#include <windows.h>
#include <psapi.h>
#include <shellapi.h>
#else
#include <sys/resource.h>
#endif

#include "fushidicts/headword_browser.hpp"
#include "fushidicts/importer.hpp"
#include "fushidicts/query.hpp"

namespace {

using clock_type = std::chrono::steady_clock;

double ms_since(clock_type::time_point t0) {
  return std::chrono::duration<double, std::milli>(clock_type::now() - t0).count();
}

double peak_mib() {
#ifdef _WIN32
  PROCESS_MEMORY_COUNTERS pmc{};
  pmc.cb = sizeof(pmc);
  GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof(pmc));
  return pmc.PeakPagefileUsage / 1048576.0;
#else
  rusage ru{};
  getrusage(RUSAGE_SELF, &ru);
#ifdef __APPLE__
  return ru.ru_maxrss / 1048576.0;
#else
  return ru.ru_maxrss / 1024.0;
#endif
#endif
}

std::string title_of(const std::string& dir) {
  // index.json 的 title（大辞林等 MDX 导入恒有）；简单取 "title":"..."。
  std::ifstream in(std::filesystem::u8path(dir + "/index.json"), std::ios::binary);
  const std::string text((std::istreambuf_iterator<char>(in)), {});
  const size_t k = text.find("\"title\":\"");
  if (k == std::string::npos) return {};
  const size_t start = k + 9;
  return text.substr(start, text.find('"', start) - start);
}

// argv 的 UTF-8 版：Windows 上 char** argv 是 ANSI 代码页，日文路径 / 查询词会被毁掉。
std::vector<std::string> utf8_args(int argc, char** argv) {
  std::vector<std::string> out;
#ifdef _WIN32
  (void)argv;
  int n = 0;
  LPWSTR* w = CommandLineToArgvW(GetCommandLineW(), &n);
  for (int i = 0; i < n; i++) {
    const int len = WideCharToMultiByte(CP_UTF8, 0, w[i], -1, nullptr, 0, nullptr, nullptr);
    std::string s(static_cast<size_t>(len > 0 ? len - 1 : 0), '\0');
    if (len > 1) WideCharToMultiByte(CP_UTF8, 0, w[i], -1, s.data(), len, nullptr, nullptr);
    out.push_back(std::move(s));
  }
  LocalFree(w);
#else
  for (int i = 0; i < argc; i++) out.emplace_back(argv[i]);
#endif
  return out;
}

}  // namespace

int main(int argc, char** argv_raw) {
  const std::vector<std::string> argv = utf8_args(argc, argv_raw);
  argc = static_cast<int>(argv.size());
  if (argc < 2) {
    std::fprintf(stderr, "usage: headword_bench <dict dir> [--rebuild] [--iters N] [--hide PREFIX]... [query...]\n");
    return 2;
  }
#ifdef _WIN32
  SetConsoleOutputCP(CP_UTF8);
#endif
  if (argv[1] == "--import") {
    if (argc < 4) {
      std::fprintf(stderr, "usage: headword_bench --import <src.mdx> <out dir>\n");
      return 2;
    }
    const auto t0 = clock_type::now();
    const ImportResult r = dictionary_importer::import(argv[2], argv[3]);
    std::printf("import: success %d in %.0f ms, title \"%s\", %zu terms%s%s\n", r.success ? 1 : 0, ms_since(t0),
                r.title.c_str(), static_cast<size_t>(r.term_count), r.errors.empty() ? "" : ", error: ",
                r.errors.empty() ? "" : r.errors.front().c_str());
    return r.success ? 0 : 1;
  }
  const std::string dir = argv[1];
  bool rebuild = false;
  int iters = 20;
  std::vector<std::string> queries;
  std::vector<std::string> hide;
  for (int i = 2; i < argc; i++) {
    if (argv[i] == "--hide" && i + 1 < argc) {
      hide.push_back(argv[++i]);
    } else if (argv[i] == "--rebuild") {
      rebuild = true;
    } else if (argv[i] == "--iters" && i + 1 < argc) {
      iters = std::atoi(argv[++i].c_str());
    } else {
      queries.emplace_back(argv[i]);
    }
  }
  const std::filesystem::path index_file = std::filesystem::u8path(dir + "/headwords.index");
  if (rebuild) {
    std::error_code ec;
    std::filesystem::remove(index_file, ec);
  }

  const double peak_before = peak_mib();
  const auto t0 = clock_type::now();
  const int ensured = ensure_headword_index(dir);
  const double build_ms = ms_since(t0);
  const double peak_after = peak_mib();
  std::error_code ec;
  const auto size = std::filesystem::file_size(index_file, ec);
  std::printf("ensure_headword_index = %d in %.0f ms; headwords.index %.2f MiB; peak private %.1f -> %.1f MiB (+%.1f)\n",
              ensured, build_ms, ec ? 0.0 : size / 1048576.0, peak_before, peak_after, peak_after - peak_before);

  const std::string name = title_of(dir);
  DictionaryQuery q;
  q.add_term_dict(dir);
  HeadwordBrowser b(q);
  std::printf("dict \"%s\": state %d\n", name.c_str(), static_cast<int>(b.state(name)));
  const std::vector<std::string> dicts = {name};
  for (const std::string& query : queries) {
    auto t = clock_type::now();
    std::vector<HeadwordGroup> groups = b.search(query, HeadwordMatch::Prefix, dicts, 50);
    const double cold = ms_since(t);
    t = clock_type::now();
    for (int i = 0; i < iters; i++) groups = b.search(query, HeadwordMatch::Prefix, dicts, 50);
    const double warm = iters > 0 ? ms_since(t) / iters : 0.0;
    const HeadwordGroup* g = groups.empty() ? nullptr : &groups.front();
    std::printf("prefix \"%s\": cold %.3f ms, warm avg %.3f ms; total %u%s;", query.c_str(), cold, warm,
                g ? g->total : 0, g && g->total_capped ? "+" : "");
    for (size_t i = 0; g && i < g->rows.size() && i < 5; i++) {
      std::printf(" [%s%s%s]", g->rows[i].key.c_str(), g->rows[i].via_alias.empty() ? "" : " <- ",
                  g->rows[i].via_alias.c_str());
    }
    std::printf("\n");
    t = clock_type::now();
    groups = b.search(query, HeadwordMatch::Exact, dicts, 50);
    std::printf("  exact \"%s\": %.3f ms, %zu row(s)\n", query.c_str(), ms_since(t),
                groups.empty() ? size_t{0} : groups.front().rows.size());
  }
  auto t = clock_type::now();
  const std::vector<HeadwordSection> sections = b.sections(name);
  std::printf("sections: %.3f ms, %zu bucket(s):", ms_since(t), sections.size());
  for (const HeadwordSection& s : sections) std::printf(" %s=%u", s.bucket.c_str(), s.count);
  std::printf("\n");
  t = clock_type::now();
  const std::vector<HeadwordRow> rows = b.window(name, 1000000, 100, 100);
  std::printf("window(1000000, 100, 100): %.3f ms, %zu row(s)\n", ms_since(t), rows.size());
  t = clock_type::now();
  const std::vector<SpecialKeyGroup> specials = b.special_keys(name);
  size_t special = 0;
  for (const SpecialKeyGroup& g : specials) special += g.pages.size();
  std::printf("special_keys: %.3f ms, %zu group(s) / %zu key(s)\n", ms_since(t), specials.size(), special);
  if (hide.empty()) return 0;

  std::printf("-- hidden prefixes:");
  for (const std::string& p : hide) std::printf(" [%s]", p.c_str());
  std::printf("\n");
  for (int round = 0; round < 3; round++) {
    t = clock_type::now();
    const std::vector<HeadwordSection> hs = b.sections(name, hide);
    std::printf("sections (%s): %.3f ms, %zu bucket(s):", round == 0 ? "cold, builds the hidden set" : "cached",
                ms_since(t), hs.size());
    if (round == 0) {
      for (const HeadwordSection& s : hs) std::printf(" %s=%u", s.bucket.c_str(), s.count);
    }
    std::printf("\n");
  }
  const std::vector<std::vector<std::string>> hide_per_dict = {hide};
  const int n = iters > 0 ? iters : 1;
  for (const std::string& query : queries) {
    t = clock_type::now();
    std::vector<HeadwordGroup> groups;
    for (int i = 0; i < n; i++) groups = b.search(query, HeadwordMatch::Prefix, dicts, 50, hide_per_dict);
    const HeadwordGroup* g = groups.empty() ? nullptr : &groups.front();
    std::printf("hidden prefix \"%s\": avg %.3f ms; total %u%s;", query.c_str(), ms_since(t) / n,
                g ? g->total : 0, g && g->total_capped ? "+" : "");
    for (size_t i = 0; g && i < g->rows.size() && i < 5; i++) std::printf(" [%s]", g->rows[i].key.c_str());
    std::printf("\n");
  }
  for (const HeadwordSection& s : b.sections(name, hide)) {
    if (s.bucket != "m") continue;
    t = clock_type::now();
    const std::vector<HeadwordRow> w = b.window(name, s.start_rank, 100, 100, hide);
    const double hidden_ms = ms_since(t);
    t = clock_type::now();
    const std::vector<HeadwordRow> w2 = b.window(name, s.start_rank, 100, 100);
    std::printf("window(m start, 100, 100): hidden %.3f ms (%zu rows), unhidden %.3f ms (%zu rows)\n", hidden_ms,
                w.size(), ms_since(t), w2.size());
  }
  t = clock_type::now();
  const std::vector<HeadwordRow> wh = b.window(name, 1000000, 100, 100, hide);
  std::printf("hidden window(1000000, 100, 100): %.3f ms, %zu row(s)\n", ms_since(t), wh.size());
  return 0;
}
