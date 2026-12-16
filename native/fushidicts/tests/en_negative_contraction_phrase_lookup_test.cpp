// 否定缩约当短语首词："...I wasn't around for that part." 点 wasn't 要够到 "be around"
//（wasn't → was → be，首词变形链），"hasn't got a clue" → "have got"、"won't be around" →
// "be around"。同时钉住它带出来的三类噪声不出现：
//   - 否定 do 助动词不当首词（phraseHeadExclude）："didn't want" ↛ "do want"；
//   - 否定缩约不当宾语插入的动词头（interposedHeadExclude）："didn't turn up" ↛ "do up"；
//   - 经短语还原的链不再被整串前缀剥成单词："won't I?" ↛ "I"、"would even" ↛ "even"；
//   - 助动词整串前缀剥完以代词 / 副词起头的不成立："don't you guys" ↛ "you"、"will I?" ↛ "I"。
//
// 本测试跑真 importer 导入的 Yomitan 词典 + 仓库里那份真 en.json / en_irregular.json。
// Red/green：en_irregular.json 的 negative contraction 组去掉 phrasalVerb → H1–H4 红；
// 删 phraseHeadExclude → N1 红；删 interposedHeadExclude 里的否定缩约 → N2 红；
// 删 deinflect_recursive 的 phrase_only 判断 → N3 红；删 en.json 助动词前缀规则的 stemExclude
// 或引擎对 prefix 规则的 stem_admitted 判断 → N4 红。P1–P5 前后都必须绿。
//
// Usage: en_negative_contraction_phrase_lookup_test <en.json> <en_irregular.json>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "fushidicts/deinflector.hpp"
#include "fushidicts/importer.hpp"
#include "fushidicts/lookup.hpp"
#include "fushidicts/query.hpp"
#include "zip_fixture.hpp"

namespace {

int g_fail = 0;

void fail(const std::string& msg) {
  std::fprintf(stderr, "FAIL: %s\n", msg.c_str());
  ++g_fail;
}

std::string read_file(const std::string& path) {
  std::ifstream f(path, std::ios::binary);
  if (!f) return {};
  std::ostringstream ss;
  ss << f.rdbuf();
  return ss.str();
}

std::string dump(const std::vector<LookupResult>& results) {
  std::string s;
  for (const LookupResult& r : results) {
    s += "[" + r.term.expression + " <- " + r.matched + " (";
    for (const auto& t : r.trace) s += t.name + ";";
    s += ")] ";
  }
  return s.empty() ? "(none)" : s;
}

const LookupResult* find_expr(const std::vector<LookupResult>& results, const std::string& expr) {
  for (const LookupResult& r : results) {
    if (r.term.expression == expr) return &r;
  }
  return nullptr;
}

std::string row(const std::string& expr, const std::string& rules) {
  return "[\"" + expr + "\",\"\",\"\",\"" + rules + "\",0,[\"definition of " + expr + "\"],0,\"\"]";
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 3) {
    std::fprintf(stderr, "usage: %s <en.json> <en_irregular.json>\n", argv[0]);
    return 2;
  }
  const std::string en_json = read_file(argv[1]);
  const std::string irregular_json = read_file(argv[2]);
  if (en_json.empty() || irregular_json.empty()) {
    fail("cannot read transforms");
    return 1;
  }

  // "I" / "even" / "you" / "just" 带 v：wty 把同形各义项的词性并在一行（"I" 有 v），
  // 词性过滤挡不住，只能靠还原链本身不产出。
  const std::vector<std::string> rows = {
      row("be around", "v"), row("have got", "v"), row("do want", "v"), row("do up", "v"),
      row("give up", "v"),   row("be", "v"),       row("have", "v"),    row("do", "v"),
      row("will", "v"),      row("I", "v"),        row("even", "v"),    row("you", "v"),
      row("just", "v"),
  };
  std::string bank = "[";
  for (size_t i = 0; i < rows.size(); i++) {
    if (i) bank += ",";
    bank += rows[i];
  }
  bank += "]";
  const std::string out_dir = fushi_test::temp_dir() + "/fushi_en_negative_contraction_out";
  std::filesystem::remove_all(out_dir);
  ImportResult imported = dictionary_importer::import(
      fushi_test::write_zip("en_negative_contraction",
                            {{"index.json", "{\"title\":\"NegDict\",\"format\":3,\"revision\":\"1\"}"},
                             {"term_bank_1.json", bank}}),
      out_dir);
  if (!imported.success) {
    fail("import failed");
    return 1;
  }

  Deinflector d;
  d.load_transforms_json(en_json);
  d.load_transforms_json(irregular_json);
  DictionaryQuery q;
  q.add_term_dict(out_dir + "/" + imported.title);
  Lookup lk(q, d);

  auto expect_hit = [&](const char* id, const std::string& text, const std::string& expr, const std::string& matched) {
    auto results = lk.lookup(text, 16, 32);
    const LookupResult* hit = find_expr(results, expr);
    if (hit == nullptr || hit->matched != matched) {
      fail(std::string(id) + " \"" + text + "\" must reach " + expr + " (matched \"" + matched + "\"); got " +
           dump(results));
    }
  };
  auto expect_no_hit = [&](const char* id, const std::string& text, const std::string& expr) {
    auto results = lk.lookup(text, 16, 32);
    if (find_expr(results, expr) != nullptr) {
      fail(std::string(id) + " \"" + text + "\" must not reach " + expr + "; got " + dump(results));
    }
  };

  // H：否定缩约首词还原到短语词条。
  expect_hit("H1", "wasn't around for that part.", "be around", "wasn't around");
  expect_hit("H1b", "Wasn't around", "be around", "Wasn't around");
  expect_hit("H2", "isn't around anymore", "be around", "isn't around");
  expect_hit("H3", "hasn't got a clue", "have got", "hasn't got");
  expect_hit("H4", "won't be around", "be around", "won't be around");

  // N1：否定 do 助动词不当首词。
  expect_no_hit("N1a", "didn't want to go", "do want");
  expect_no_hit("N1b", "doesn't want to go", "do want");
  // N2：否定缩约不当宾语插入的动词头（turn 不是宾语）。
  expect_no_hit("N2", "didn't turn up", "do up");
  // N3：短语还原后的链不剥成单词。
  expect_no_hit("N3a", "won't I?", "I");
  expect_no_hit("N3b", "would even", "even");
  // N4：助动词整串前缀（will / don't / going to）剥完以代词 / 副词起头的不成立（stemExclude）。
  expect_no_hit("N4a", "don't you guys get off my back?", "you");
  expect_no_hit("N4b", "will I?", "I");
  expect_no_hit("N4c", "will just", "just");
  expect_no_hit("N4d", "going to even", "even");

  // P：原有路径不受影响。
  expect_hit("P1", "did up her coat", "do up", "did up");          // 肯定 did 仍当首词
  expect_hit("P2", "will give up", "give up", "will give up");    // 整串前缀照旧
  expect_hit("P3", "would give up", "give up", "would give up");  // 首词 + 前缀，仍是多词
  expect_hit("P4", "wasn't there", "be", "wasn't");                // 单词还原照旧
  expect_hit("P5", "don't give up", "give up", "don't give up");  // 前缀约束不挡动词

  if (g_fail == 0) {
    std::printf("en_negative_contraction_phrase_lookup_test: all checks passed\n");
    return 0;
  }
  std::fprintf(stderr, "en_negative_contraction_phrase_lookup_test: %d failure(s)\n", g_fail);
  return 1;
}
