// BUG-6171：短语动词「宾语插入」（turn the lights off → turn off）要有边界。
//
// Yomitan 的 phrasalVerbInterposedObject 正则对宾语不设限：动词头之后、第一个小品词之前夹
// 什么都算宾语。随机点击实测首条结果里约 2.2% 走了这条规则，大半是错的：
// "was hauled up" → "be up"、"is the hired gun in" → "be in"、"The Caribou took off" →
// "the off"、"was cold, in" → "be in"。en.json 的 phrasalVerbs 现在带三项约束：
// interposedMaxWords（宾语最多 4 个词）、interposedHeadExclude（助动词 / 系动词 / 情态词 /
// 限定词 / 代词 / 连词不当动词头）、interposedObjectExclude（宾语里出现助动词、连词、关系词、
// 主格代词就说明跨进了另一个分句），宾语 token 带句读标点也不算。
//
// 本测试跑真 importer 导入的 Yomitan 词典 + 仓库里那份真 en.json / en_irregular.json。
// Red/green：把 en.json 里这三个键删掉、或把 deinflect_phrasal 2) 的约束判断删掉，N1–N5 变红；
// P1–P4 在约束前后都必须是绿的。
//
// Usage: en_interposed_object_lookup_test <en.json> <en_irregular.json>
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

  const std::vector<std::string> rows = {
      row("turn off", "v"), row("give away", "v"),  row("take off", "v"), row("pick up", "v"),
      row("bring in", "v"), row("be up", "v"),      row("be in", "v"),    row("have on", "v"),
      row("the off", "v"),  row("come round", "v"), row("turn", "v"),     row("give", "v"),
      row("take", "v"),     row("be", "v"),         row("have", "v"),     row("pick", "v"),
  };
  std::string bank = "[";
  for (size_t i = 0; i < rows.size(); i++) {
    if (i) bank += ",";
    bank += rows[i];
  }
  bank += "]";
  const std::string out_dir = fushi_test::temp_dir() + "/fushi_en_interposed_out";
  std::filesystem::remove_all(out_dir);
  ImportResult imported = dictionary_importer::import(
      fushi_test::write_zip("en_interposed",
                            {{"index.json", "{\"title\":\"PhrasalDict\",\"format\":3,\"revision\":\"1\"}"},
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

  // P：真的宾语插入照常还原（含首词变形、四个词的宾语、带撇号 / 连字符的宾语）。
  expect_hit("P1", "turn the lights off now", "turn off", "turn the lights off");
  expect_hit("P2", "gave all my old clothes away", "give away", "gave all my old clothes away");
  expect_hit("P3", "took John's coat off", "take off", "took John's coat off");
  expect_hit("P4", "pick the two-year-old up later", "pick up", "pick the two-year-old up");

  // N1：宾语超过 4 个词。
  expect_no_hit("N1", "pick all the very old toys up", "pick up");
  // N2：助动词 / 系动词当动词头（后面是动词短语，不是宾语）；句首大写同样认。
  expect_no_hit("N2a", "was hauled up", "be up");
  expect_no_hit("N2b", "had her best shoes on", "have on");
  expect_no_hit("N2c", "The Caribou took off", "the off");
  // N3：宾语里出现助动词 / 关系词 / 主格代词 = 跨进了另一个分句。
  expect_no_hit("N3", "bring what they were in", "bring in");
  // N4：宾语带句读标点（逗号、破折号）。
  expect_no_hit("N4a", "bring the bags, in", "bring in");
  expect_no_hit("N4b", "turn \xE2\x80\x93 she said \xE2\x80\x93 off", "turn off");
  // N5：单独的标点 token 不算宾语。
  expect_no_hit("N5", "turn - off", "turn off");

  if (g_fail == 0) {
    std::printf("en_interposed_object_lookup_test: all checks passed\n");
    return 0;
  }
  std::fprintf(stderr, "en_interposed_object_lookup_test: %d failure(s)\n", g_fail);
  return 1;
}
