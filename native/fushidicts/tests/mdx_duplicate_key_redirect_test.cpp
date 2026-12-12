// MDict allows one headword to own several records, and readers show all of
// them. Two import paths used to assume "first record wins":
//
//   1) @@@LINK= resolution kept only the FIRST record of the target headword.
//      moopoint's Monokakido conversions (CJ3.CNJ etc.) put a search stub
//      `<div data-mk-search-query><script src="monokakido-search.js">` ahead of
//      the real article under the same key, so `学习` -> `学习 xuéxí` imported
//      only the stub and the lookup showed an empty card.
//   2) The stylesheet was looked for only in the first 50 definitions. The same
//      dictionaries open with thousands of stub records that carry a <script>
//      but no <link>, so the <link href="style.css"> every real article has was
//      never seen, no styles.css was written and every entry rendered unstyled.
//
// Guards: a redirect yields every record of its target (chains included, each
// real record once); the stylesheet is found after more than 50 link-less
// leading records.
//
// Red/green: restore "duplicate headwords keep the first" in mdx_reader, or the
// single first-50-entries scan sample in import_mdx -> FAIL.
//
// Usage: mdx_duplicate_key_redirect_test  (no args) -> exit 0 PASS.
#include <algorithm>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <utility>
#include <vector>

#include "fushidicts/importer.hpp"
#include "mdx_fixture.hpp"
#include "mdx_reader.hpp"
#include "zip_fixture.hpp"

namespace {
int g_fail = 0;
void fail(const std::string& msg) {
  std::fprintf(stderr, "FAIL: %s\n", msg.c_str());
  ++g_fail;
}

const std::string kStubA = "<div data-mk-search-query=\"a\"><script src=\"stub.js\"></script></div>";
const std::string kStubB = "<div data-mk-search-query=\"b\"><script src=\"stub.js\"></script></div>";
const std::string kBody = "<link rel=\"stylesheet\" href=\"Dup.css\"/><div class=\"real\">BODY</div>";
const std::string kSecond = "<div>SECOND sense</div>";

std::vector<std::string> defs_of(const MdxResult& r, const std::string& key) {
  std::vector<std::string> out;
  for (const auto& e : r.entries) {
    if (e.key == key) out.push_back(e.definition);
  }
  return out;
}

bool has(const std::vector<std::string>& v, const std::string& s) {
  return std::find(v.begin(), v.end(), s) != v.end();
}

void write_bytes(const std::string& path, const std::vector<uint8_t>& bytes) {
  std::ofstream f(std::filesystem::u8path(path), std::ios::binary);
  f.write(reinterpret_cast<const char*>(bytes.data()), static_cast<std::streamsize>(bytes.size()));
}

std::string read_text(const std::string& path) {
  std::ifstream f(std::filesystem::u8path(path), std::ios::binary);
  if (!f) return {};
  return std::string((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
}
}  // namespace

int main() {
  // ---- 1) redirect -> every record of the target headword -------------------
  {
    // Keys ascend; `alias` and `chain` point at headwords owning two records.
    const std::vector<std::pair<std::string, std::string>> entries = {
        {"alias", kStubA},
        {"alias", "@@@LINK=target"},
        {"chain", "@@@LINK=alias"},
        {"target", kStubB},
        {"target", kBody},
        {"target", kSecond},
    };
    const auto file = mdx_fixture::build_mdx_plain("Dup", entries);
    MdxResult r = mdx_reader::parse(file.data(), file.size());

    const auto alias = defs_of(r, "alias");
    if (!has(alias, kBody)) fail("redirect lost the target's real article (only the first record kept)");
    if (!has(alias, kSecond)) fail("redirect lost the target's second record");
    if (!has(alias, kStubA)) fail("alias's own non-redirect record went missing");
    for (const auto& d : alias) {
      if (d.starts_with("@@@LINK=")) fail("resolved redirect left its @@@LINK= body behind");
    }

    // chain -> alias -> {stubA (real), target -> {stubB, body, second}}: each once.
    const auto chain = defs_of(r, "chain");
    for (const std::string& want : {kStubA, kStubB, kBody, kSecond}) {
      if (std::count(chain.begin(), chain.end(), want) != 1) {
        fail("chained redirect must yield each reachable record exactly once: " + want);
      }
    }

    // Circular chains still terminate and stay unresolved.
    const auto loop = mdx_fixture::build_mdx_plain("Loop", {{"x", "@@@LINK=y"}, {"y", "@@@LINK=x"}});
    MdxResult lr = mdx_reader::parse(loop.data(), loop.size());
    for (const auto& e : lr.entries) {
      if (!e.definition.starts_with("@@@LINK=")) fail("circular redirect produced a definition");
    }
  }

  // ---- 2) stylesheet found past > 50 link-less leading records --------------
  {
    const std::string base = fushi_test::temp_dir() + "/fushi_mdx_dup_key";
    std::filesystem::remove_all(std::filesystem::u8path(base));
    std::filesystem::create_directories(std::filesystem::u8path(base));
    const std::string css = ".real{color:#2B8E58}";
    {
      std::ofstream f(std::filesystem::u8path(base + "/Dup.css"), std::ios::binary);
      f << css;
    }

    std::vector<std::pair<std::string, std::string>> entries;
    for (int i = 0; i < 120; i++) {
      char key[16];
      std::snprintf(key, sizeof key, "a%03d", i);
      entries.emplace_back(key, kStubA);
    }
    entries.emplace_back("zz", kBody);
    write_bytes(base + "/Stubby.mdx", mdx_fixture::build_mdx_plain("Stubby", entries));

    ImportResult r = dictionary_importer::import(base + "/Stubby.mdx", base + "/out");
    if (!r.success) {
      fail(r.errors.empty() ? "import failed" : r.errors.front());
    } else if (read_text(base + "/out/" + r.title + "/styles.css") !=
               "/* fushi-inlined-stylesheets: [\"Dup.css\"] */\n" + css) {
      fail("styles.css not written: the <link> after 120 link-less records was never scanned");
    }
  }

  if (g_fail == 0) std::printf("PASS mdx_duplicate_key_redirect_test\n");
  return g_fail == 0 ? 0 : 1;
}
