// BUG-6452：DSL 一张卡片可以有连续几行词头，共用下面的释义。以前遇到词头行就把前一个
// 还没有释义的词头丢掉，只有最后一个词头查得到，导入照样报成功。同时钉住 DSL 的反斜杠
// 转义：词头入库、释义显示都是还原后的文字。
//
// BUG-6453：没有 BOM 的老 .dsl 是单字节代码页，头部 `#SOURCE_CODE_PAGE` 写着是哪一个。
// 认得的转成 UTF-8；没写或不认得的导入失败，不再把原始字节当 UTF-8 入库。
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

ImportResult import_dsl(const std::string& root, const std::string& name, const std::string& bytes) {
  const std::string path = root + "/" + name + ".dsl";
  std::ofstream(std::filesystem::path(path), std::ios::binary) << bytes;
  return dictionary_importer::import(path, root + "/out");
}

void check_encodings(const std::string& root) {
  const std::string cat = "\xEA\xEE\xF2\n\t\xEA\xEE\xF8\xEA\xE0\n";  // cp1251 «кот» / «кошка»

  const ImportResult cyrillic =
      import_dsl(root, "Cyrillic", "#NAME \"Cyrillic \xD1\"\r\n#SOURCE_CODE_PAGE \"Cyrillic\"\r\n\r\n" + cat);
  check(cyrillic.success, "cp1251: " + (cyrillic.errors.empty() ? std::string() : cyrillic.errors.front()));
  check(cyrillic.title == "Cyrillic \xD0\xA1", "cp1251: title is " + cyrillic.title);
  if (cyrillic.success) {
    DictionaryQuery q;
    q.add_term_dict(root + "/out/" + cyrillic.title);
    check(glossaries(q, "\xD0\xBA\xD0\xBE\xD1\x82") ==
              std::vector<std::string>{"\xD0\xBA\xD0\xBE\xD1\x88\xD0\xBA\xD0\xB0"},
          "cp1251: the headword must be found with its definition");
  }

  const std::vector<std::pair<std::string, std::string>> rejected = {
      {"Undeclared", ""}, {"Japanese", "#SOURCE_CODE_PAGE \"Shift-JIS\"\n"}};
  for (const auto& [name, header] : rejected) {
    const ImportResult r = import_dsl(root, name, "#NAME \"" + name + "\"\n" + header + cat);
    const std::string error = r.errors.empty() ? std::string() : r.errors.front();
    check(!r.success, name + ": import must fail");
    check(error.find("unsupported text encoding") != std::string::npos, name + ": error is '" + error + "'");
    check(header.empty() || error.find("Shift-JIS") != std::string::npos, name + ": the error must name the code page");
    check(!std::filesystem::exists(std::filesystem::path(root + "/out/" + name)), name + ": no directory left behind");
  }

  // 带 UTF-8 BOM 的坏了个别字节照样能用。
  check(import_dsl(root, "Bom", "\xEF\xBB\xBF#NAME \"Bom\"\nword\n\tbroken \xE9 byte\n").success,
        "UTF-8 BOM with a broken byte must still import");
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
  check_encodings(root);

  std::filesystem::remove_all(std::filesystem::path(root), ec);
  if (failures != 0) return 1;
  std::printf("dsl_headwords_test: PASS\n");
  return 0;
}
