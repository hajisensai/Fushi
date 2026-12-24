// BUG-6452：DSL 一张卡片可以有连续几行词头，共用下面的释义。以前遇到词头行就把前一个
// 还没有释义的词头丢掉，只有最后一个词头查得到，导入照样报成功。同时钉住 DSL 的反斜杠
// 转义：词头入库、释义显示都是还原后的文字。
//
// Usage: dsl_headwords_test (no args) -> exit 0 PASS, non-zero FAIL.
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>
#include <utility>
#include <vector>

#include "fushidicts/importer.hpp"
#include "fushidicts/query.hpp"
#include "zip_fixture.hpp"

namespace {

int failures = 0;

void check(bool ok, const std::string& msg) {
  if (!ok) {
    std::fprintf(stderr, "FAIL: %s\n", msg.c_str());
    ++failures;
  }
}

// [term] 的全部释义；查不到为空。
std::vector<std::string> glossaries(const DictionaryQuery& q, const std::string& term) {
  std::vector<std::string> out;
  for (const auto& t : q.query(term)) {
    for (const auto& g : t.glossaries) out.push_back(g.glossary);
  }
  return out;
}

}  // namespace

int main() {
  const std::string root = fushi_test::temp_dir() + "/fushi_dsl_headwords";
  std::error_code ec;
  std::filesystem::remove_all(std::filesystem::path(root), ec);
  std::filesystem::create_directories(std::filesystem::path(root + "/out"));
  const std::string dsl_path = root + "/m.dsl";
  {
    std::ofstream dsl(std::filesystem::path(dsl_path), std::ios::binary);
    dsl << "#NAME \"DslHeadwords\"\n"
           "\n"
           "colour\r\n"
           "color\r\n"
           "\ta hue\r\n"
           "\n"
           "gray\n"
           "\n"
           "grey\n"
           "griseous\n"
           "\tbetween black and white\n"
           "\tash-coloured\n"
           "single\n"
           "\tone headword\n"
           "f\\(x\\)\n"
           "a\\{b\\}\\\\c\n"
           "\t[m1]see \\[note\\] \\(x\\)[/m]\n"
           "dangling\n";
  }

  const ImportResult r = dictionary_importer::import(dsl_path, root + "/out");
  check(r.success, "import: " + (r.errors.empty() ? std::string() : r.errors.front()));
  if (r.success) {
    DictionaryQuery q;
    q.add_term_dict(root + "/out/" + r.title);

    const std::vector<std::pair<std::string, std::string>> expected = {
        {"colour", "a hue"},
        {"color", "a hue"},
        {"gray", "between black and white\nash-coloured"},
        {"grey", "between black and white\nash-coloured"},
        {"griseous", "between black and white\nash-coloured"},
        {"single", "one headword"},
        {"f(x)", "see [note] (x)"},
        {"a{b}\\c", "see [note] (x)"},
    };
    for (const auto& [term, definition] : expected) {
      const auto got = glossaries(q, term);
      check(got.size() == 1, term + ": expected 1 glossary, got " + std::to_string(got.size()));
      if (got.size() == 1) check(got[0] == definition, term + ": glossary is " + got[0]);
    }
    check(glossaries(q, "dangling").empty(), "a headword without a definition must not be imported");
    check(r.term_count == expected.size(), "term_count is " + std::to_string(r.term_count));
  }

  std::filesystem::remove_all(std::filesystem::path(root), ec);
  if (failures != 0) return 1;
  std::printf("dsl_headwords_test: PASS\n");
  return 0;
}
