// BUG-6202 端到端：英文原文里的排版痕迹（软连字符、行末连字符断词、空白串）不再让整词 /
// 短语查不到。
//
// 症状（修复前，LDOCE5++ 实测）：
//   · "un\u00ADder\u00ADstand"（EPUB 的 &shy;）-> 命中 "UN"，查不到 understand；
//   · "well- known"（字幕两行 `well-` / `known`，取词层把换行折成空格）-> 只到 well；
//   · "look  forward\nto"（源码换行 + 连写空格）-> 短语 look forward to 查不到。
// 根因：text_processor 没有任何处理器动这三类字符，scan_candidates 又把软连字符两侧当
// 合法切点；修复是 text_processor 的 reflow_spaced_text + word_scan 的 is_word_internal。
//
// 跑的是 app 真调用的 Lookup::lookup()，词典是 write_simple_dict 产物，变形表是仓库里
// 真的 en.json（argv[1]）。
//
// Usage: en_reflow_lookup_test <path/to/fushi/assets/transforms/en.json>
#include <cstdio>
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

const std::string SHY = "\xC2\xAD";      // U+00AD SOFT HYPHEN
const std::string NBSP = "\xC2\xA0";     // U+00A0
const std::string NNBSP = "\xE2\x80\xAF";  // U+202F NARROW NO-BREAK SPACE

std::string dump(const std::vector<LookupResult>& results) {
  std::string s;
  for (const LookupResult& r : results) {
    s += "[" + r.term.expression + " <- " + r.matched + "] ";
  }
  return s.empty() ? "(none)" : s;
}

// 首条结果必须是 [want]，且由 [want_matched]（原文里的那一段，含排版字符）匹配出来——
// 高亮长度按 matched 算，排版字符必须算在命中段里。
void expect_top(Lookup& lk, const std::string& query, const std::string& want,
                const std::string& want_matched, const char* what) {
  std::vector<LookupResult> results = lk.lookup(query, 16);
  if (results.empty() || results.front().term.expression != want ||
      results.front().matched != want_matched) {
    fail(std::string(what) + ": lookup(\"" + query + "\") top should be \"" + want + "\" <- \"" +
         want_matched + "\"; got " + dump(results));
  }
}

void expect_absent(Lookup& lk, const std::string& query, const std::string& forbidden,
                   const char* what) {
  for (const LookupResult& r : lk.lookup(query, 16)) {
    if (r.term.expression == forbidden) {
      fail(std::string(what) + ": lookup(\"" + query + "\") must not surface \"" + forbidden +
           "\"");
    }
  }
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 2) {
    std::fprintf(stderr, "usage: %s <en.json path>\n", argv[0]);
    return 2;
  }
  std::ifstream in(argv[1], std::ios::binary);
  if (!in) {
    std::fprintf(stderr, "FAIL: cannot open transforms json '%s'\n", argv[1]);
    return 1;
  }
  std::ostringstream buf;
  buf << in.rdbuf();

  const std::string out_dir = fushi_test::temp_dir() + "/fushi_en_reflow_out";
  std::vector<SimpleEntry> entries = {
      {"understand", "to know the meaning"},
      {"un", "the United Nations"},
      {"well", "in a good way"},
      {"well-known", "known by many people"},
      {"cooperate", "to work together"},
      {"look forward to", "to be pleased about something that is going to happen"},
      {"look", "to turn your eyes"},
      {"pre", "before"},
  };
  ImportResult r = dictionary_importer::write_simple_dict("EnReflowDict", entries, out_dir);
  if (!r.success) {
    fail(r.errors.empty() ? "write_simple_dict failed" : r.errors.front());
    return 1;
  }
  DictionaryQuery q;
  q.add_term_dict(out_dir + "/" + r.title);
  Deinflector d;
  d.load_transforms_json(buf.str());
  Lookup lk(q, d);

  // 0) 装置自检：干净拼写本来就查得到。
  expect_top(lk, "understand", "understand", "understand", "harness sanity");

  // 1) 软连字符：整词命中，matched 带着软连字符（高亮覆盖整词）；不再退到词中片段 "un"。
  const std::string shy_word = "un" + SHY + "der" + SHY + "stand";
  expect_top(lk, shy_word + " it", "understand", shy_word, "soft hyphen inside a word");
  expect_absent(lk, shy_word, "un", "soft hyphen must not expose the mid-word fragment");
  // 词形还原照常：under&shy;stand&shy;ing -> understand。
  const std::string shy_ing = "under" + SHY + "stand" + SHY + "ing";
  expect_top(lk, shy_ing, "understand", shy_ing, "soft hyphen + ing deinflection");

  // 2) 行末连字符断词（取词层已把换行折成空格；原样的 \n 也一样）。
  expect_top(lk, "well- known fact", "well-known", "well- known", "line-break hyphen (keep hyphen)");
  expect_top(lk, "well-\nknown", "well-known", "well-\nknown", "line-break hyphen with raw newline");
  expect_top(lk, "co- operate", "cooperate", "co- operate", "line-break hyphen (drop hyphen)");
  // 悬空连字符（pre- and post-war）：两路变体都不是词条，不得凭空拼出别的词。
  expect_top(lk, "pre- and post-war", "pre", "pre", "suspended hyphen stays a prefix hit");

  // 3) 空白串 / NBSP / 窄 NBSP 夹在短语里。
  expect_top(lk, "look  forward\nto it", "look forward to", "look  forward\nto",
             "whitespace run inside a phrase");
  expect_top(lk, "look" + NBSP + "forward" + NNBSP + "to", "look forward to",
             "look" + NBSP + "forward" + NNBSP + "to", "NBSP / narrow NBSP inside a phrase");

  if (g_fail) {
    std::fprintf(stderr, "%d FAIL\n", g_fail);
    return 1;
  }
  std::printf("PASS\n");
  return 0;
}
