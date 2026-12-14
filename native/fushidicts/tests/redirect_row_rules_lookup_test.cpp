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
// BUG-6175（W12–W14）：经变形还原查到的键不再跟随带屈折标签的重定向；去掉 lookup.cpp 里
// is_inflection_label 那一行 → W12 红。BUG-6174（W15–W17）：比较器打平时是全序；去掉比较器
// 末尾的次级键 → W16 / W17 红（W15 两种排列在修前恰好也排成字典序，钉的是修后不再依赖运气）。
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

  // W12–W14（BUG-6175）：经变形还原查到的键只剩重定向时照旧跟随（W5），但带屈折标签的
  // 重定向不跟——那是第二层屈折。wty-en-zh 原文：seed 只有「see 的过去分词」一行。
  {
    const std::string infl = import_dict(
        "redirect_row_rules_infl", "WtyLikeInfl",
        {
            redirect_row("seed", "v", "see", "\"past participle\""),
            def_row("see", "v"),
            redirect_row("colour", "v", "color", "\"alt-of\""),
            def_row("color", "v"),
            redirect_row("ceiling", "n", "ceil", "\"present gerund participle and\""),
            def_row("ceil", "v"),
            redirect_row("wend", "v", "go", "\"past\""),
            def_row("go", "v"),
        });
    if (!infl.empty()) {
      DictionaryQuery q4;
      q4.add_term_dict(infl);
      Lookup lk4(q4, d);
      if (find_expr(lk4.lookup("seeded", 16), "see") != nullptr) {
        fail("W12 seeded ->(past) seed must not follow seed's past-participle redirect to see");
      }
      if (find_expr(lk4.lookup("ceilings", 16), "ceil") != nullptr) {
        fail("W12 ceilings ->(plural) ceiling must not follow a joined inflection label to ceil");
      }
      if (find_expr(lk4.lookup("coloured", 16), "color") == nullptr) {
        fail("W13 coloured ->(past) colour still follows the alt-of redirect to color");
      }
      // 原样命中（无变形）照旧跟随屈折重定向：went 的古体 wend 就是 go 的过去式。
      const auto direct = lk4.lookup("wend", 16);
      const LookupResult* go = find_expr(direct, "go");
      if (go == nullptr || go->trace.size() != 1 || go->trace.front().name != "past") {
        fail("W14 a direct hit on wend still follows its redirect to go [past]; got " + dump(direct));
      }
    }
  }

  // W15–W17（BUG-6174）：比较器其余各档全部打平时排序是全序，与输入排列无关。
  {
    auto order_of = [&](Lookup& lk, const std::string& text) {
      std::vector<std::string> names;
      for (const LookupResult& r : lk.lookup(text, 32)) names.push_back(r.term.expression);
      return names;
    };
    auto join = [](const std::vector<std::string>& v) {
      std::string s;
      for (const auto& x : v) s += "[" + x + "] ";
      return s;
    };
    // W15：同一个键的两条不带 rule 的重定向目标，词数相同、同一本词典：按表记字典序，
    // 与词条在词库里的先后无关。
    const std::vector<std::string> forward = {
        redirect_row("meant", "", "beta target", "\"redirect\""),
        redirect_row("meant", "", "alpha target", "\"redirect\""),
        def_row("beta target", ""),
        def_row("alpha target", ""),
    };
    const std::vector<std::string> backward(forward.rbegin(), forward.rend());
    const std::string fwd = import_dict("redirect_row_rules_tie_fwd", "TieFwd", forward);
    const std::string bwd = import_dict("redirect_row_rules_tie_bwd", "TieBwd", backward);
    if (!fwd.empty() && !bwd.empty()) {
      DictionaryQuery qf;
      qf.add_term_dict(fwd);
      Lookup lkf(qf, d);
      DictionaryQuery qb;
      qb.add_term_dict(bwd);
      Lookup lkb(qb, d);
      const auto a = order_of(lkf, "meant");
      const auto b = order_of(lkb, "meant");
      const std::vector<std::string> want = {"alpha target", "beta target"};
      if (a != want || b != want) {
        fail("W15 tied redirect targets must come out in headword order regardless of row order; got " + join(a) +
             "| " + join(b));
      }
    }
    // W16：完全打平的两条来自两本词典时，注册在前的词典先（哪怕它的表记字典序靠后）。
    const std::string first = import_dict("redirect_row_rules_tie_first", "TieFirst",
                                          {redirect_row("meant", "", "zeta target", "\"redirect\""),
                                           def_row("zeta target", "")});
    const std::string second = import_dict("redirect_row_rules_tie_second", "TieSecond",
                                           {redirect_row("meant", "", "alpha target", "\"redirect\""),
                                            def_row("alpha target", "")});
    if (!first.empty() && !second.empty()) {
      DictionaryQuery q5;
      q5.add_term_dict(first);
      q5.add_term_dict(second);
      Lookup lk5(q5, d);
      const auto got = order_of(lk5, "meant");
      if (got.size() < 2 || got[0] != "zeta target" || got[1] != "alpha target") {
        fail("W16 fully tied results from two dictionaries follow dictionary registration order; got " + join(got));
      }
    }
    // W17：词数先于词典序与字典序——"bear it in mind" 的 bear something in mind（4 词）先于
    // 丢了宾语的 bear in mind（3 词）。
    const std::string idioms = import_dict(
        "redirect_row_rules_tie_words", "TieWords",
        {redirect_row("bear", "", "bear in mind", "\"redirect\""),
         redirect_row("bear", "", "bear something in mind", "\"redirect\""), def_row("bear in mind", ""),
         def_row("bear something in mind", "")});
    if (!idioms.empty()) {
      DictionaryQuery q6;
      q6.add_term_dict(idioms);
      Lookup lk6(q6, d);
      const auto got = order_of(lk6, "bear it in mind");
      if (got.size() < 2 || got[0] != "bear something in mind" || got[1] != "bear in mind") {
        fail("W17 the target whose word count matches the clicked text ranks first; got " + join(got));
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
