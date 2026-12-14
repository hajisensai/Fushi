// BUG-6166：跟随 Yomitan 词典重定向（`[[formOf, [rule...]]]`）时必须遵守去变形规则与词条 rules。
//
// wty（kaikki / Wiktionary）英语词典把每个非原形写成一条 non-lemma 重定向行，行自己带词性：
//   ["ly",  "", "non-lemma", "n", 0, [["light year", ["abbreviation"]]], 0, ""]
//   ["ly",  "", "non-lemma", "v", 0, [["lie", ["alt-of"]]], 0, ""]
//   ["run", "", "non-lemma", "v", 0, [["rin", ["past participle"]]], 0, ""]
// 修前引擎把同 (表记, 读音) 的各行 rules 并成一串再判词性，于是 lying →(ing，要求 v) ly 时
// `n` 行的重定向被 `v` 行放行、跳到 light year；running →(ing) run 时又把「run 是 rin 的过去
// 分词」接在变形还原后面，跳到 rin。用户实测：lying → light year、running → rin。
//
// 本测试跑 app 真正调用的 Lookup::lookup()，词典是真 importer 导入的 Yomitan zip（带词性，
// term_rules.flag = 1，空 rules 不当通配），变形表是仓库里那份真 en.json（argv[1]）。
//
// Red/green：把 filter_by_pos 改回按 term.rules 并集判、或把 merge_terms 里「经变形还原查到
// 的键在同一本词典里另有释义就不跟随」那条删掉，W1–W3 变红；把比较器里的
// unlabeled_redirect 去掉，W6 变红。
//
// BUG-6172（W9–W11）：重定向的目标要在发出重定向的那本词典里有一行词性相容的正式释义才跟随
// （wty 的 better → we'll）。把 lookup.cpp 跟随重定向处的 redirect_lands 判断去掉，W9 变红。
//
// Usage: redirect_row_rules_lookup_test <path/to/fushi/assets/transforms/en.json>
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
    s += ") rules=" + r.term.rules + "] ";
  }
  return s.empty() ? "(none)" : s;
}

const LookupResult* find_expr(const std::vector<LookupResult>& results, const std::string& expr) {
  for (const LookupResult& r : results) {
    if (r.term.expression == expr) return &r;
  }
  return nullptr;
}

// Yomitan term bank v3 行：[expr, reading, def_tags, rules, score, [glossary], sequence, term_tags]
std::string def_row(const std::string& expr, const std::string& rules, int score = 0) {
  return "[\"" + expr + "\",\"\",\"\",\"" + rules + "\"," + std::to_string(score) + ",[\"definition of " + expr +
         "\"],0,\"\"]";
}

// [labels] 是已经写成 JSON 数组元素的 rule 文本（可为空 = `[formOf, []]`）。
std::string redirect_row(const std::string& expr, const std::string& rules, const std::string& target,
                         const std::string& labels) {
  return "[\"" + expr + "\",\"\",\"non-lemma\",\"" + rules + "\",0,[[\"" + target + "\",[" + labels + "]]],0,\"\"]";
}

std::string bank_of(const std::vector<std::string>& rows) {
  std::string bank = "[";
  for (size_t i = 0; i < rows.size(); i++) {
    if (i) bank += ",";
    bank += rows[i];
  }
  return bank + "]";
}

std::string import_dict(const char* label, const std::string& title, const std::vector<std::string>& rows) {
  const std::string out_dir = fushi_test::temp_dir() + "/fushi_" + label + "_out";
  std::filesystem::remove_all(out_dir);
  const std::vector<fushi_test::ZipFile> files = {
      {"index.json", "{\"title\":\"" + title + "\",\"format\":3,\"revision\":\"1\"}"},
      {"term_bank_1.json", bank_of(rows)},
  };
  ImportResult imported = dictionary_importer::import(fushi_test::write_zip(label, files), out_dir);
  if (!imported.success) {
    fail(std::string(label) + " import failed: " +
         (imported.errors.empty() ? std::string("(no error)") : imported.errors.front()));
    return {};
  }
  return out_dir + "/" + imported.title;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 2) {
    std::fprintf(stderr, "usage: %s <en.json>\n", argv[0]);
    return 2;
  }
  const std::string en_json = read_file(argv[1]);
  if (en_json.empty()) {
    fail("cannot read en.json");
    return 1;
  }

  // wty 形态：带词性的 Yomitan 词典，原形行 + non-lemma 重定向行混在一起。
  const std::string wty = import_dict(
      "redirect_row_rules_wty", "WtyLike",
      {
          def_row("lie", "v"),
          def_row("ly", "n"),  // 名词原形行：不能因为同键的 v 重定向行而接受 -ing 还原
          redirect_row("ly", "n", "light year", "\"abbreviation\""),
          redirect_row("ly", "v", "lie", "\"alt-of\""),
          def_row("light year", "n"),
          def_row("run", "v"),
          redirect_row("run", "v", "rin", "\"past participle\""),
          def_row("rin", "v"),
          redirect_row("running", "v", "run", "\"present participle\""),
          def_row("house", "n"),
          redirect_row("house", "n", "housekey", "\"alternative\""),
          def_row("housekey", "n"),
          // LDOCE 形态的短语重定向：键本身只有重定向（释义全在目标上），变形后照样跟随。
          redirect_row("brush off", "v", "brush somebody off", "\"redirect\""),
          def_row("brush somebody off", "v"),
          def_row("brush", "v"),
          // 不带 rule 文本的重定向（`[formOf, []]`）：原样命中与目标变形链长打平。
          def_row("me", ""),
          redirect_row("me", "", "I", ""),
          def_row("I", "", /*score=*/100),
      });
  if (wty.empty()) return 1;

  Deinflector d;
  d.load_transforms_json(en_json);
  DictionaryQuery q;
  q.add_term_dict(wty);
  Lookup lk(q, d);

  // W1：lying →(ing, v) ly。`n` 重定向行不过词性关，不跟到 light year；`n` 原形行同样不过关，
  // ly 本身不出现；lie 由 -ying 规则直接还原得到。
  {
    auto results = lk.lookup("lying in bed", 16);
    if (find_expr(results, "light year") != nullptr) {
      fail("W1 lying must not reach light year through ly's noun redirect row; got " + dump(results));
    }
    if (find_expr(results, "ly") != nullptr) {
      fail("W1 ly's noun definition row must not survive the -ing (verb) deinflection; got " + dump(results));
    }
    if (find_expr(results, "lie") == nullptr) fail("W1 lying -> lie must still be found; got " + dump(results));
  }

  // W2：running →(ing) run。run 在本词典有正式释义 = 原形，不再跟随「run 是 rin 的过去分词」。
  // 原样命中 running 的重定向（→ run）照旧跟随。
  {
    auto results = lk.lookup("running late", 16);
    if (find_expr(results, "rin") != nullptr) {
      fail("W2 running must not reach rin (run is a lemma once deinflected); got " + dump(results));
    }
    if (find_expr(results, "run") == nullptr) fail("W2 running -> run must still be found; got " + dump(results));
  }

  // W3：houses →(plural) house →(alternative) housekey 同理不跟。
  {
    auto results = lk.lookup("houses", 16);
    if (find_expr(results, "housekey") != nullptr) {
      fail("W3 houses must not reach housekey through house's alternative-form redirect; got " + dump(results));
    }
    if (find_expr(results, "house") == nullptr) fail("W3 houses -> house must still be found; got " + dump(results));
  }

  // W4：原样命中照旧跟随全部重定向（run 本身就是 rin 的过去分词这层信息不丢）。
  {
    auto results = lk.lookup("run", 16);
    const LookupResult* rin = find_expr(results, "rin");
    if (rin == nullptr || rin->trace.size() != 1 || rin->trace.front().name != "past participle") {
      fail("W4 a direct hit on run must still follow run -> rin [past participle]; got " + dump(results));
    }
    if (results.empty() || results.front().term.expression != "run") {
      fail("W4 the direct hit run must rank first; got " + dump(results));
    }
  }

  // W5：变形后查到的键在本词典里只有重定向（LDOCE 的短语写法）—— 照样跟随，链两段都在。
  {
    auto results = lk.lookup("brushed off the dust", 16);
    const LookupResult* hit = find_expr(results, "brush somebody off");
    if (hit == nullptr || hit->matched != "brushed off" || hit->trace.size() != 2 ||
        hit->trace.front().name != "past" || hit->trace.back().name != "redirect") {
      fail("W5 brushed off -> brush off (redirect only) -> brush somebody off [past, redirect]; got " +
           dump(results));
    }
  }

  // W6：不带 rule 文本的重定向（me → I，I 的 score 更高）算一步，排在原样命中 me 之后。
  {
    auto results = lk.lookup("me", 16);
    if (results.empty() || results.front().term.expression != "me") {
      fail("W6 the direct hit me must rank before the unlabeled redirect target I; got " + dump(results));
    }
    if (find_expr(results, "I") == nullptr) {
      fail("W6 the redirect target I must still be offered; got " + dump(results));
    }
  }

  // W7：逐行把关后，词条的 rules 只并留下的那些行（lie 由 lying 还原时是 v，不混进别的行）。
  {
    auto results = lk.lookup("lying", 16);
    const LookupResult* lie = find_expr(results, "lie");
    if (lie == nullptr || lie->term.rules != "v") {
      fail("W7 lie reached by deinflection must carry only the surviving rows' rules (\"v\"); got " + dump(results));
    }
  }

  // W8：跨词典同理——另一本词典给同键的名词行不能替这本词典的重定向行放行（词性逐行判，
  // 不是按 (表记, 读音) 并起来判）。
  {
    const std::string other = import_dict("redirect_row_rules_other", "OtherDict",
                                          {def_row("ly", "v"), def_row("lie", "v")});
    if (!other.empty()) {
      DictionaryQuery q2;
      q2.add_term_dict(wty);
      q2.add_term_dict(other);
      Lookup lk2(q2, d);
      auto results = lk2.lookup("lying in bed", 16);
      if (find_expr(results, "light year") != nullptr) {
        fail("W8 another dictionary's verb row for ly must not let WtyLike's noun redirect row through; got " +
             dump(results));
      }
      const LookupResult* ly = find_expr(results, "ly");
      if (ly == nullptr) {
        fail("W8 OtherDict's verb row for ly must still match lying -> ly; got " + dump(results));
      } else {
        for (const GlossaryEntry& g : ly->term.glossaries) {
          if (g.dict_name != "OtherDict") {
            fail("W8 only OtherDict's verb row may survive for ly; got a glossary from " + g.dict_name);
          }
        }
      }
    }
  }

  // W9–W11（BUG-6172）：重定向是本词典内的交叉引用，要在发出它的那本词典里落地才跟随。
  // wty-en-en 原文：better 的 adv 行指向 we'll（比较级），而 we'll 的 adv 行本身只是 well 的
  // 异体重定向，正式释义只有一条无词性的缩约。另一本无词性词典（MDX 形态）也收了 we'll。
  {
    const std::string wty2 = import_dict(
        "redirect_row_rules_wty2", "WtyLike2",
        {
            redirect_row("better", "adj", "good", "\"comparative\""),
            redirect_row("better", "adv", "well", "\"comparative\""),
            redirect_row("better", "adv", "we'll", "\"comparative\""),
            def_row("good", "adj"),
            def_row("well", "adv"),
            def_row("we'll", ""),  // 缩约 we will：无词性
            redirect_row("we'll", "adv", "well", "\"alt-of\""),
            // 重定向行没写词性：目标有正式释义就跟随，不看目标词性。
            redirect_row("thru", "", "through", "\"alt-of\""),
            def_row("through", "prep"),
            // 不在变形表里的词性（pron）按词性标记比对。
            redirect_row("thee", "pron", "thou", "\"objective\""),
            def_row("thou", "pron"),
        });
    std::vector<SimpleEntry> simple_entries = {{"we'll", "we will"}, {"good", "not bad"}};
    const std::string simple_out = fushi_test::temp_dir() + "/fushi_redirect_row_rules_simple_out";
    std::filesystem::remove_all(simple_out);
    ImportResult simple = dictionary_importer::write_simple_dict("SimpleLike", simple_entries, simple_out);
    if (!simple.success) fail("W9 write_simple_dict failed");
    if (!wty2.empty() && simple.success) {
      DictionaryQuery q3;
      q3.add_term_dict(wty2);
      q3.add_term_dict(simple_out + "/" + simple.title);
      Lookup lk3(q3, d);
      auto results = lk3.lookup("better", 16);
      if (find_expr(results, "we'll") != nullptr) {
        fail("W9 better's adv redirect to we'll dangles in WtyLike2 (we'll has no adv definition there) and must "
             "not pull we'll in from any dictionary; got " + dump(results));
      }
      const LookupResult* good = find_expr(results, "good");
      if (good == nullptr) {
        fail("W9 better -> good (adj row lands on good's adj definition) must still be followed; got " +
             dump(results));
      } else {
        bool from_simple = false;
        for (const LookupResult& r : results) {
          if (r.term.expression != "good") continue;
          for (const GlossaryEntry& g : r.term.glossaries) from_simple = from_simple || g.dict_name == "SimpleLike";
        }
        if (!from_simple) {
          fail("W9 a landed redirect still merges the target from every dictionary (SimpleLike's good); got " +
               dump(results));
        }
      }
      if (find_expr(results, "well") == nullptr) {
        fail("W9 better -> well (adv row lands on well's adv definition) must still be followed; got " +
             dump(results));
      }
      if (find_expr(lk3.lookup("thru", 16), "through") == nullptr) {
        fail("W10 a redirect row without part of speech lands on any definition of its target");
      }
      if (find_expr(lk3.lookup("thee", 16), "thou") == nullptr) {
        fail("W11 a redirect row tagged pron lands on the target's pron definition (tag outside en.json)");
      }
    }
  }

  if (g_fail == 0) {
    std::printf("redirect_row_rules_lookup_test: all checks passed\n");
    return 0;
  }
  std::fprintf(stderr, "redirect_row_rules_lookup_test: %d failure(s)\n", g_fail);
  return 1;
}
