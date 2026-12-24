// BUG-6453：读取器没有 GBK / Big5 等编码的码表。以前这类 .mdx 的原始字节被当成 UTF-8 入库：
// 导入报成功、词条数正常，中文词却全都查不到、释义是乱码。现在要失败，并在错误里说出是
// 哪种编码。判据是「声明了别的编码 + 内容不是合法 UTF-8」，所以声明 GBK 的纯 ASCII 词典
// 照常可用。
// 单字节代码页（ISO8859-1、cp1251 …）一张小表就能解，内置转码：词头、释义、跳转目标都要
// 变成正确的 UTF-8。
//
// Usage: mdx_legacy_encoding_test (no args) -> exit 0 PASS, non-zero FAIL.
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>
#include <utility>
#include <vector>

#include "fushidicts/importer.hpp"
#include "fushidicts/query.hpp"
#include "mdx_fixture.hpp"
#include "zip_fixture.hpp"

namespace {

int failures = 0;

void check(bool ok, const std::string& msg) {
  if (!ok) {
    std::fprintf(stderr, "FAIL: %s\n", msg.c_str());
    ++failures;
  }
}

using Rows = std::vector<std::pair<std::string, std::string>>;

// 「猫」「释义」在各编码里的字节。
const std::string kCatUtf8 = "\xE7\x8C\xAB";
const std::string kCatGbk = "\xC3\xA8";
const std::string kGlossGbk = "\xCA\xCD\xD2\xE5";
const std::string kGlossBig5 = "\xC4\xC0\xB8\x71";

ImportResult import_rows(const std::string& root, const std::string& name, const char* encoding, const Rows& rows) {
  mdx_fixture::ContainerShape shape;
  shape.encoding_attr = encoding;
  const std::vector<uint8_t> file = mdx_fixture::build_container_shaped(name, rows, /*null_terminate=*/true, shape);
  const std::string path = root + "/" + name + ".mdx";
  std::ofstream(std::filesystem::path(path), std::ios::binary)
      .write(reinterpret_cast<const char*>(file.data()), static_cast<std::streamsize>(file.size()));
  return dictionary_importer::import(path, root + "/out");
}

void expect_rejected(const std::string& root, const std::string& name, const char* encoding, const Rows& rows) {
  const ImportResult r = import_rows(root, name, encoding, rows);
  check(!r.success, name + ": import must fail");
  const std::string error = r.errors.empty() ? std::string() : r.errors.front();
  check(error.find("encoding \"" + std::string(encoding) + "\"") != std::string::npos,
        name + ": the error must name the encoding, got '" + error + "'");
  check(!std::filesystem::exists(std::filesystem::path(root + "/out/" + name)), name + ": no leftover directory");
}

void check_found(const std::string& root, const std::string& name, const std::string& title, const Rows& rows) {
  DictionaryQuery q;
  q.add_term_dict(root + "/out/" + title);
  for (const auto& [key, definition] : rows) {
    const auto terms = q.query(key);
    check(terms.size() == 1 && terms[0].glossaries.size() == 1 && terms[0].glossaries[0].glossary == definition,
          name + ": " + key + " must be found with its definition");
  }
}

void expect_imported(const std::string& root, const std::string& name, const char* encoding, const Rows& rows) {
  const ImportResult r = import_rows(root, name, encoding, rows);
  check(r.success, name + ": " + (r.errors.empty() ? std::string("import failed") : r.errors.front()));
  if (!r.success) return;
  check_found(root, name, r.title, rows);
}

// 按声明的单字节编码写进词典的 [encoded]，导入后要能按 [decoded] 查到。
void expect_transcoded(const std::string& root, const std::string& name, const char* encoding, const Rows& encoded,
                       const Rows& decoded) {
  const ImportResult r = import_rows(root, name, encoding, encoded);
  check(r.success, name + ": " + (r.errors.empty() ? std::string() : r.errors.front()));
  if (r.success) check_found(root, name, r.title, decoded);
}

}  // namespace

int main() {
  const std::string root = fushi_test::temp_dir() + "/fushi_mdx_legacy_encoding";
  std::error_code ec;
  std::filesystem::remove_all(std::filesystem::path(root), ec);
  std::filesystem::create_directories(std::filesystem::path(root + "/out"));

  expect_rejected(root, "GbkHeadword", "GBK", {{"abc", "ascii"}, {kCatGbk, kGlossGbk}});
  // 英汉词典：词头全是 ASCII，只有释义是 GBK / Big5。
  expect_rejected(root, "GbkDefinition", "GB18030", {{"cat", "ascii"}, {"dog", kGlossGbk}});
  expect_rejected(root, "Big5Definition", "Big5", {{"cat", kGlossBig5}});

  expect_imported(root, "AsciiDeclaredGbk", "GBK", {{"cat", "a small animal"}, {"dog", "another one"}});
  expect_imported(root, "PlainUtf8", "UTF-8", {{"cat", kCatUtf8}, {kCatUtf8, "cat"}});
  // 0x92 在 Windows-1252 里是弯引号；`@@@LINK=` 的目标与词头要按同一种编码转。
  expect_transcoded(root, "Latin1", "ISO8859-1",
                    {{"caf\xE9", "it\x92s caf\xE9"}, {"cat", "ascii"}, {"coffee", "@@@LINK=caf\xE9"}},
                    {{"caf\xC3\xA9", "it\xE2\x80\x99s caf\xC3\xA9"}, {"cat", "ascii"},
                     {"coffee", "it\xE2\x80\x99s caf\xC3\xA9"}});
  // cp1251 的「Её」是 C5 B8，恰好也是合法 UTF-8：编码按整本词典判，不逐条判。
  expect_transcoded(root, "Cp1251", "windows-1251", {{"\xC5\xB8", "her"}, {"\xEA\xEE\xF2", "\xEA\xEE\xF8\xEA\xE0"}},
                    {{"\xD0\x95\xD1\x91", "her"},
                     {"\xD0\xBA\xD0\xBE\xD1\x82", "\xD0\xBA\xD0\xBE\xD1\x88\xD0\xBA\xD0\xB0"}});
  // 声明写错、实为 UTF-8 的照读。
  expect_imported(root, "Utf8DeclaredLatin1", "ISO8859-1", {{"cat", kCatUtf8}, {kCatUtf8, "cat"}});
  expect_imported(root, "PlainUtf8Alias", "utf8", {{kCatUtf8, "cat"}});

  std::filesystem::remove_all(std::filesystem::path(root), ec);
  if (failures != 0) return 1;
  std::printf("mdx_legacy_encoding_test: PASS\n");
  return 0;
}
