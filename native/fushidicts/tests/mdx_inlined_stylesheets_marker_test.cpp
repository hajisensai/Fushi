// styles.css 第一行的「已内联样式表」标记（importer.hpp ensure_inlined_stylesheets_marker）。
//
// MDX 释义里的 <link href="style.css"> 指向 .mdx 旁的散 css：导入把它内联进 styles.css，
// 但散 css 不进媒体库。弹窗若仍把这条 <link> 改写成 dictmedia:// 去取只会 404（moopoint
// 物書堂转换版 G6.EJ 每条正文都带 <link href="style.css">）。导入时在 styles.css 第一行记下
// 被内联的名字，弹窗据此跳过；存量词典由启动期迁移补写。
//
// 守住：
//   ① 标记格式：规范化（首尾空白、反斜杠、开头的 ./ 与 /）、去重保序、`/` 写成 `\/`；
//   ② 新导入：只记实际读到内容的链接名（缺文件的不记），回落到同名 Foo.css 时记它的
//      文件名；没内联任何东西照旧不写 styles.css；标记不污染 url() 资源收集；
//   ③ 存量迁移：删掉标记模拟旧数据 → ensure 返回 1，补上的标记排除媒体库里有的名字
//      （缺文件的照记），原内容逐字节保留；再调返回 0、不重写；已有标记不重写；没有
//      styles.css 返回 0；
//   ④ 非简单词典（Yomitan）带 styles.css：返回 2，原样不动；
//   ⑤ C ABI fushidicts_ensure_inlined_stylesheets 同返回码，null → -1。
//
// Red/green: 去掉 import_mdx 写标记那段、让 ensure 直接返回 0 → ②③⑤ FAIL。
//
// Usage: mdx_inlined_stylesheets_marker_test (no args) -> exit 0 PASS, non-zero FAIL.
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

#include "fushidicts/importer.hpp"
#include "fushidicts/query.hpp"
#include "mdx_fixture.hpp"
#include "zip_fixture.hpp"

extern "C" int32_t fushidicts_ensure_inlined_stylesheets(const char* dir);

namespace {
int g_fail = 0;

void expect(bool ok, const std::string& what) {
  if (!ok) {
    std::fprintf(stderr, "FAIL: %s\n", what.c_str());
    ++g_fail;
  }
}

void expect_eq(const std::string& got, const std::string& want, const std::string& what) {
  if (got != want) {
    std::fprintf(stderr, "FAIL: %s\n  got:  '%s'\n  want: '%s'\n", what.c_str(), got.c_str(), want.c_str());
    ++g_fail;
  }
}

void write_bytes(const std::string& path, const std::vector<uint8_t>& bytes) {
  std::ofstream f(std::filesystem::u8path(path), std::ios::binary);
  f.write(reinterpret_cast<const char*>(bytes.data()), static_cast<std::streamsize>(bytes.size()));
}

void write_text(const std::string& path, const std::string& text) {
  std::ofstream f(std::filesystem::u8path(path), std::ios::binary | std::ios::trunc);
  f.write(text.data(), static_cast<std::streamsize>(text.size()));
}

std::string read_text(const std::string& path) {
  std::ifstream f(std::filesystem::u8path(path), std::ios::binary);
  if (!f) return {};
  return std::string((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
}

bool exists(const std::string& path) {
  std::error_code ec;
  return std::filesystem::exists(std::filesystem::u8path(path), ec);
}

std::string fresh_dir(const std::string& name) {
  const std::string dir = fushi_test::temp_dir() + "/" + name;
  std::filesystem::remove_all(std::filesystem::u8path(dir));
  std::filesystem::create_directories(std::filesystem::u8path(dir));
  return dir;
}

std::string drop_first_line(const std::string& s) {
  const size_t nl = s.find('\n');
  return nl == std::string::npos ? std::string() : s.substr(nl + 1);
}

// ① 标记格式。
void test_marker_format() {
  using dictionary_importer::inlined_stylesheets_marker_line;
  expect_eq(inlined_stylesheets_marker_line({}), "/* fushi-inlined-stylesheets: [] */", "empty marker");
  expect_eq(inlined_stylesheets_marker_line({"style.css"}), "/* fushi-inlined-stylesheets: [\"style.css\"] */",
            "single name");
  expect_eq(inlined_stylesheets_marker_line(
                {"sub\\x.css", "./A.css", "/b.css", " c.css ", "sub/x.css", "././/d.css", "Style.CSS", "q\"t.css", ""}),
            "/* fushi-inlined-stylesheets: [\"sub\\/x.css\",\"A.css\",\"b.css\",\"c.css\",\"d.css\",\"Style.CSS\","
            "\"q\\\"t.css\"] */",
            "normalized, deduplicated, `/` escaped, case kept, order kept");
  // `*/` 绝不能出现在注释体里（会提前结束注释）。
  const std::string tricky = inlined_stylesheets_marker_line({"a*/b.css", "x/*y.css"});
  expect(tricky.find("*/") == tricky.size() - 2, "no `*/` inside the marker body: " + tricky);
}

// ② 新导入。
void test_import() {
  const std::string base = fresh_dir("fushi_mdx_inlined_marker_import");
  const std::string out = base + "/out";
  const std::string css_a = ".a{background:url(font.woff)}";
  const std::string css_b = ".b{color:red}";
  write_text(base + "/A.css", css_a);
  write_text(base + "/B\xE6\x97\xA5.css", css_b);  // 非 ASCII 名照原样记
  write_text(base + "/font.woff", "wOFF font bytes");
  // Missing.css 不存在：不记。
  const std::string def =
      "<link rel=\"stylesheet\" href=\"A.css\"><link href=\"Missing.css\" rel=\"stylesheet\">"
      "<LINK HREF=\"B\xE6\x97\xA5.css\"><link href=\"A.css\"><p>body</p>";
  write_bytes(base + "/Imp.mdx", mdx_fixture::build_mdx_plain("Imp", {{"apple", def}, {"banana", def}}));

  ImportResult r = dictionary_importer::import(base + "/Imp.mdx", out);
  expect(r.success, "import succeeds");
  if (!r.success) return;
  const std::string dir = out + "/" + r.title;
  expect_eq(read_text(dir + "/styles.css"),
            "/* fushi-inlined-stylesheets: [\"A.css\",\"B\xE6\x97\xA5.css\"] */\n" + css_a + "\n" + css_b,
            "fresh import: marker of the inlined names, then the stylesheets");

  // url() 资源收集只看样式表内容：font.woff 进媒体库，标记里的名字不会被当成资源。
  DictionaryQuery q;
  q.add_term_dict(dir);
  const std::vector<char> font = q.get_media_file(r.title, "font.woff");
  expect_eq(std::string(font.begin(), font.end()), "wOFF font bytes", "url() asset still collected");
  expect(q.get_media_file(r.title, "A.css").empty(), "inlined stylesheet itself is not in the media store");

  // 新导入的已带标记：迁移什么都不做。
  expect(dictionary_importer::ensure_inlined_stylesheets_marker(dir) == 0, "ensure on a fresh import: 0");

  // 回落到同名 Foo.css：记它的文件名。
  {
    const std::string b2 = fresh_dir("fushi_mdx_inlined_marker_stem");
    write_text(b2 + "/Stem.css", "body{color:blue}");
    write_bytes(b2 + "/Stem.mdx", mdx_fixture::build_mdx_plain("Stem", {{"apple", "no link"}}));
    ImportResult r2 = dictionary_importer::import(b2 + "/Stem.mdx", b2 + "/out");
    expect(r2.success, "stem import succeeds");
    if (r2.success) {
      expect_eq(read_text(b2 + "/out/" + r2.title + "/styles.css"),
                "/* fushi-inlined-stylesheets: [\"Stem.css\"] */\nbody{color:blue}", "stem fallback marker");
    }
  }

  // 没内联任何东西：照旧不写 styles.css。
  {
    const std::string b3 = fresh_dir("fushi_mdx_inlined_marker_none");
    write_bytes(b3 + "/None.mdx",
                mdx_fixture::build_mdx_plain("None", {{"apple", "<link href=\"Absent.css\">x"}}));
    ImportResult r3 = dictionary_importer::import(b3 + "/None.mdx", b3 + "/out");
    expect(r3.success, "no-css import succeeds");
    if (r3.success) expect(!exists(b3 + "/out/" + r3.title + "/styles.css"), "no stylesheet -> no styles.css");
  }
}

// ③ 存量迁移。
void test_migration() {
  const std::string base = fresh_dir("fushi_mdx_inlined_marker_migrate");
  const std::string out = base + "/out";
  const std::string css = ".s{color:#123}\n";
  write_text(base + "/style.css", css);
  // MediaSheet.css 只在 .mdd 里（弹窗取得到，不能进标记）；Gone.css 哪里都没有。
  write_bytes(base + "/Mig.mdd", mdx_fixture::build_mdd_plain("Mig", {{"\\MediaSheet.css", ".m{}"}}));
  const std::string body =
      "<link href=\"style.css\" rel=\"stylesheet\"><link href=\"MediaSheet.css\" rel=\"stylesheet\">"
      "<link href=\"Gone.css\" rel=\"stylesheet\"><div>article</div>";
  std::vector<std::pair<std::string, std::string>> entries;
  // 前面一大片不带 <link 的记录（物書堂转换版的检索桩）：迁移只数带 <link 的。
  for (int i = 0; i < 80; i++) {
    char key[16];
    std::snprintf(key, sizeof key, "stub%03d", i);
    entries.emplace_back(key, std::string("<div data-mk-search-query>") + key + "</div>");
  }
  entries.emplace_back("zz", body);
  write_bytes(base + "/Mig.mdx", mdx_fixture::build_mdx_plain("Mig", entries));

  ImportResult r = dictionary_importer::import(base + "/Mig.mdx", out);
  expect(r.success, "migration fixture import succeeds");
  if (!r.success) return;
  const std::string dir = out + "/" + r.title;
  const std::string styles_path = dir + "/styles.css";
  const std::string imported = read_text(styles_path);
  expect_eq(imported, "/* fushi-inlined-stylesheets: [\"style.css\"] */\n" + css, "import marks only style.css");

  // 模拟标记之前导入的存量：去掉第一行。
  write_text(styles_path, drop_first_line(imported));
  expect_eq(read_text(styles_path), css, "legacy styles.css has no marker");

  expect(dictionary_importer::ensure_inlined_stylesheets_marker(dir) == 1, "ensure on legacy data: 1 (written)");
  const std::string migrated = read_text(styles_path);
  expect_eq(migrated, "/* fushi-inlined-stylesheets: [\"style.css\",\"Gone.css\"] */\n" + css,
            "migration marks linked names minus the media store's, original bytes kept");
  expect(!exists(styles_path + ".tmp"), "no temp file left behind");

  expect(dictionary_importer::ensure_inlined_stylesheets_marker(dir) == 0, "ensure again: 0");
  expect_eq(read_text(styles_path), migrated, "second ensure does not rewrite");

  // 已有标记（哪怕内容不同）：不重写。
  const std::string preset = "/* fushi-inlined-stylesheets: [] */\n.keep{}";
  write_text(styles_path, preset);
  expect(dictionary_importer::ensure_inlined_stylesheets_marker(dir) == 0, "existing marker: 0");
  expect_eq(read_text(styles_path), preset, "existing marker left untouched");

  // C ABI：同一返回码。
  write_text(styles_path, css);
  expect(fushidicts_ensure_inlined_stylesheets(dir.c_str()) == 1, "ffi ensure on legacy data: 1");
  expect_eq(read_text(styles_path), migrated, "ffi ensure writes the same marker");
  expect(fushidicts_ensure_inlined_stylesheets(dir.c_str()) == 0, "ffi ensure again: 0");
  expect(fushidicts_ensure_inlined_stylesheets(nullptr) == -1, "ffi ensure(null): -1");

  // 没有 styles.css：0，也不凭空造一个。
  std::filesystem::remove(std::filesystem::u8path(styles_path));
  expect(dictionary_importer::ensure_inlined_stylesheets_marker(dir) == 0, "no styles.css: 0");
  expect(!exists(styles_path), "no styles.css is created");

  // 全词典都没有 <link：写空数组（判定过、没有），下次不再重扫。
  {
    const std::string b2 = fresh_dir("fushi_mdx_inlined_marker_nolink");
    write_bytes(b2 + "/NoLink.mdx", mdx_fixture::build_mdx_plain("NoLink", {{"apple", "plain"}}));
    ImportResult r2 = dictionary_importer::import(b2 + "/NoLink.mdx", b2 + "/out");
    expect(r2.success, "no-link import succeeds");
    if (r2.success) {
      const std::string p = b2 + "/out/" + r2.title + "/styles.css";
      write_text(p, "body{}");
      expect(dictionary_importer::ensure_inlined_stylesheets_marker(b2 + "/out/" + r2.title) == 1,
             "no-link legacy: 1");
      expect_eq(read_text(p), "/* fushi-inlined-stylesheets: [] */\nbody{}", "no-link legacy: empty marker");
    }
  }
}

// ④ 非简单词典（Yomitan）不动。
void test_yomitan_untouched() {
  const std::string out = fresh_dir("fushi_mdx_inlined_marker_yomitan");
  const std::string css = "<link href=\"x.css\">.y{color:red}";  // 内容里带 <link 也不能被当成简单词典
  const std::vector<fushi_test::ZipFile> files = {
      {"index.json", "{\"title\":\"YomiCss\",\"format\":3,\"revision\":\"1\"}"},
      {"term_bank_1.json", "[[\"\xE7\x8A\xAC\",\"\xE3\x81\x84\xE3\x81\xAC\",\"\",\"\",0,"
                           "[\"<link href=\\\"x.css\\\"> dog\"],0,\"\"]]"},
      {"styles.css", css},
  };
  ImportResult r = dictionary_importer::import(fushi_test::write_zip("inlined_marker_yomitan", files), out);
  expect(r.success, "yomitan import succeeds");
  if (!r.success) return;
  const std::string dir = out + "/" + r.title;
  expect_eq(read_text(dir + "/styles.css"), css, "yomitan import writes styles.css verbatim");
  expect(dictionary_importer::ensure_inlined_stylesheets_marker(dir) == 2, "ensure on a yomitan dict: 2");
  expect_eq(read_text(dir + "/styles.css"), css, "yomitan styles.css untouched");
}
}  // namespace

int main() {
  test_marker_format();
  test_import();
  test_migration();
  test_yomitan_untouched();
  if (g_fail) {
    std::fprintf(stderr, "%d FAIL\n", g_fail);
    return 1;
  }
  std::printf("PASS mdx_inlined_stylesheets_marker_test\n");
  return 0;
}
