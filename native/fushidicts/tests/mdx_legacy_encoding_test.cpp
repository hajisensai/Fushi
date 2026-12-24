// BUG-6453：读取器没有 GBK / Big5 等编码的码表。以前这类 .mdx 的原始字节被当成 UTF-8 入库：
// 导入报成功、词条数正常，中文词却全都查不到、释义是乱码。现在要失败，并在错误里说出是
// 哪种编码。判据是「声明了别的编码 + 内容不是合法 UTF-8」，所以声明 GBK 的纯 ASCII 词典
// 照常可用。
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

void expect_imported(const std::string& root, const std::string& name, const char* encoding, const Rows& rows) {
  const ImportResult r = import_rows(root, name, encoding, rows);
  check(r.success, name + ": " + (r.errors.empty() ? std::string("import failed") : r.errors.front()));
  if (!r.success) return;
  DictionaryQuery q;
  q.add_term_dict(root + "/out/" + r.title);
  for (const auto& [key, definition] : rows) {
    const auto terms = q.query(key);
    check(terms.size() == 1 && terms[0].glossaries.size() == 1 && terms[0].glossaries[0].glossary == definition,
          name + ": " + key + " must be found with its definition");
  }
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
  expect_imported(root, "PlainUtf8Alias", "utf8", {{kCatUtf8, "cat"}});

  std::filesystem::remove_all(std::filesystem::path(root), ec);
  if (failures != 0) return 1;
  std::printf("mdx_legacy_encoding_test: PASS\n");
  return 0;
}
