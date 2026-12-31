// BUG-6955（反馈 61jL1CRwc6）：查词多变形路径同词头先到先得导致主力词典释义被丢弃。
//
// 根因：BUG-6199 把 Lookup::filter_by_pos 改为逐条 glossary 判词性后，同一候选在同一
// (expression, reading) 上沿不同变形路径会筛出不同词典子集：
//   * 乗り越えられます：ja.json 字典序先走 passive [v5]，所有 v1 主力词典被剔除，但无词性
//     通配 "*" 词典（或标 v5 的词典）存活并抢先占住 result_map；随后 potential or passive [v1]
//     带着全部主力词典到达，因同变体同长度被 result_map 静默丢弃。
//   * students / books：en.json 先走 3rd pers. sing. pres [v_base]，再走 plural [ns]，同样
//     导致名词词典或同词典名词行被丢弃。
//   * 走れ / 行け：旧条件 `variant.steps != it->second.preprocessor_steps` 阻断同变体内的
//     more_direct，DFS 2 步 continuative + potential 压过 1 步 imperative（行け还让 "*" 占位
//     吞掉 v5sp 主力词典）。
//   * 反例守卫 食べれ：2 步实词性 continuative + potential [v1] 必须胜过 1 步纯通配 "*" 的
//     imperative [v5]，绝不能只按链长覆盖。
//
// 本测试经 app 真正调用的 Lookup::lookup() + 真 importer + 真 ja.json / en.json 验证。
//
// Usage: multi_path_deinflect_merge_test <ja.json> <en.json>
#include <algorithm>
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
  std::ifstream in(path, std::ios::binary);
  if (!in) return {};
  std::ostringstream buf;
  buf << in.rdbuf();
  return buf.str();
}

std::vector<std::string> trace_names(const LookupResult& r) {
  std::vector<std::string> out;
  for (const TransformGroup& g : r.trace) out.push_back(g.name);
  return out;
}

std::string join_vec(const std::vector<std::string>& v) {
  std::string s = "[";
  for (size_t i = 0; i < v.size(); ++i) {
    if (i) s += ", ";
    s += v[i];
  }
  return s + "]";
}

std::string dump(const std::vector<LookupResult>& results) {
  std::string s;
  for (const LookupResult& r : results) {
    s += "[" + r.term.expression + "(" + r.term.reading + ") <- " + r.matched + " trace=" + join_vec(trace_names(r)) +
         " dicts=";
    for (size_t i = 0; i < r.term.glossaries.size(); ++i) {
      if (i) s += ",";
      s += r.term.glossaries[i].dict_name;
    }
    s += " rules=\"" + r.term.rules + "\"] ";
  }
  return s.empty() ? "(none)" : s;
}

const LookupResult* find_expr(const std::vector<LookupResult>& results, const std::string& expr) {
  for (const LookupResult& r : results) {
    if (r.term.expression == expr) return &r;
  }
  return nullptr;
}

int count_dict_glossaries(const LookupResult& r, const std::string& dict_name) {
  int n = 0;
  for (const GlossaryEntry& g : r.term.glossaries) {
    if (g.dict_name == dict_name) ++n;
  }
  return n;
}

bool has_glossary_containing(const LookupResult& r, const std::string& dict_name, const std::string& needle) {
  for (const GlossaryEntry& g : r.term.glossaries) {
    if (g.dict_name == dict_name && g.glossary.find(needle) != std::string::npos) return true;
  }
  return false;
}

// 释义正文（带词典名）按展示顺序排成的序列。
std::vector<std::string> glossary_sequence(const LookupResult& r) {
  std::vector<std::string> out;
  for (const GlossaryEntry& g : r.term.glossaries) out.push_back(g.dict_name + ": " + g.glossary);
  return out;
}

// 变形命中 [inflected] 的释义序列与 term.rules 必须和原形 [lemma] 精确查词逐条一致，条数为
// [want_rows]，且首条正文含 [want_first]（钉死词典原序，防止两边一起错成同一个顺序）。
void expect_same_order_as_lemma(Lookup& lk, const std::string& tag, const std::string& inflected,
                                const std::string& lemma, size_t want_rows, const std::string& want_first) {
  const auto lemma_results = lk.lookup(lemma, 16);
  const auto inflected_results = lk.lookup(inflected, 16);
  const LookupResult* exact = find_expr(lemma_results, lemma);
  const LookupResult* hit = find_expr(inflected_results, lemma);
  if (exact == nullptr || hit == nullptr) {
    fail(tag + " missing " + lemma + "; exact=" + dump(lemma_results) + " inflected=" + dump(inflected_results));
    return;
  }
  const std::vector<std::string> want = glossary_sequence(*exact);
  const std::vector<std::string> got = glossary_sequence(*hit);
  if (want.size() != want_rows || want.front().find(want_first) == std::string::npos) {
    fail(tag + " exact lookup of " + lemma + " should list " + std::to_string(want_rows) + " rows starting with \"" +
         want_first + "\"; got " + join_vec(want));
  }
  if (got != want) {
    fail(tag + " " + inflected + " must list glossaries in the same order as " + lemma + ": want " +
         join_vec(want) + ", got " + join_vec(got));
  }
  if (hit->term.rules != exact->term.rules) {
    fail(tag + " " + inflected + " rules must match " + lemma + ": want \"" + exact->term.rules + "\", got \"" +
         hit->term.rules + "\"");
  }
}

// Yomitan term bank v3 行：[expr, reading, def_tags, rules, score, [glossary], sequence, term_tags]
std::string term_row(const std::string& expr, const std::string& reading, const std::string& rules,
                     const std::string& gloss_text) {
  return "[\"" + expr + "\",\"" + reading + "\",\"\",\"" + rules + "\",0,[\"" + gloss_text + "\"],0,\"\"]";
}

std::string redirect_row(const std::string& expr, const std::string& rules, const std::string& target,
                         const std::string& labels) {
  return "[\"" + expr + "\",\"\",\"non-lemma\",\"" + rules + "\",0,[[\"" + target + "\",[" + labels + "]]],0,\"\"]";
}

std::string import_yomitan(const char* label, const std::string& title, const std::vector<std::string>& rows,
                           const std::string& out_dir) {
  std::string bank = "[";
  for (size_t i = 0; i < rows.size(); ++i) {
    if (i) bank += ",";
    bank += rows[i];
  }
  bank += "]";
  const std::vector<fushi_test::ZipFile> files = {
      {"index.json", "{\"title\":\"" + title + "\",\"format\":3,\"revision\":\"1\"}"},
      {"term_bank_1.json", bank},
  };
  ImportResult r = dictionary_importer::import(fushi_test::write_zip(label, files), out_dir);
  if (!r.success) {
    fail(std::string("import ") + label + " failed: " + (r.errors.empty() ? "(no error)" : r.errors.front()));
    return {};
  }
  return out_dir + "/" + r.title;
}

std::string import_simple(const std::string& title, const std::vector<SimpleEntry>& entries,
                          const std::string& out_dir) {
  ImportResult r = dictionary_importer::write_simple_dict(title, entries, out_dir);
  if (!r.success) {
    fail("write_simple_dict " + title + " failed: " + (r.errors.empty() ? "(no error)" : r.errors.front()));
    return {};
  }
  return out_dir + "/" + r.title;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 3) {
    std::fprintf(stderr, "usage: %s <ja.json> <en.json>\n", argv[0]);
    return 2;
  }
  const std::string ja_json = read_file(argv[1]);
  const std::string en_json = read_file(argv[2]);
  if (ja_json.empty()) fail("cannot read ja.json");
  if (en_json.empty()) fail("cannot read en.json");
  if (g_fail) return 1;

  const std::string out_dir = fushi_test::temp_dir() + "/fushi_multi_path_merge_out";
  std::filesystem::remove_all(out_dir);

  Deinflector d_ja;
  d_ja.load_transforms_json(ja_json);
  Deinflector d_en;
  d_en.load_transforms_json(en_json);

  // ---- 日语词典夹具 ---------------------------------------------------------
  // 主力带词性词典（明鏡形态）：乗り越える / 耐える / 食べる 为 v1，走る 为 v5，行く 为 v5sp。
  const std::string meikyo = import_yomitan(
      "mp_meikyo", "Meikyo",
      {
          term_row("乗り越える", "のりこえる", "v1", "to climb over; to overcome (Meikyo)"),
          term_row("耐える", "たえる", "v1", "to endure (Meikyo)"),
          term_row("走る", "はしる", "v5", "to run (Meikyo)"),
          term_row("行く", "いく", "v5sp", "to go (Meikyo)"),
          term_row("食べる", "たべる", "v1", "to eat (Meikyo)"),
      },
      out_dir);
  // 整本无词性的 Yomitan 词典（Pixiv Light 形态，term_rules.flag = 0 -> 读侧 rules="*"）。
  const std::string pixiv = import_yomitan(
      "mp_pixiv", "Pixiv",
      {
          term_row("乗り越える", "のりこえる", "", "overcome (Pixiv)"),
          term_row("耐える", "たえる", "", "endure (Pixiv)"),
          term_row("行く", "いく", "", "go (Pixiv)"),
          term_row("食べる", "たべる", "", "eat (Pixiv)"),
      },
      out_dir);
  // 标错成 v5 的带词性词典（類語辞典形态）：在 passive [v5] 路径上作为实词性词典存活。
  const std::string ruigo = import_yomitan(
      "mp_ruigo", "Ruigo",
      {
          term_row("乗り越える", "のりこえる", "v5", "overcome synonyms (Ruigo)"),
          term_row("耐える", "たえる", "v5", "endure synonyms (Ruigo)"),
      },
      out_dir);
  if (g_fail) return 1;

  // ---- M1：乗り越えられますように！ — Meikyo [v1] + Pixiv [*] ---------------
  for (bool pixiv_first : {false, true}) {
    DictionaryQuery q;
    if (pixiv_first) {
      q.add_term_dict(pixiv);
      q.add_term_dict(meikyo);
    } else {
      q.add_term_dict(meikyo);
      q.add_term_dict(pixiv);
    }
    Lookup lk(q, d_ja);
    const std::string tag = pixiv_first ? "M1b(Pixiv first) " : "M1a(Meikyo first) ";
    const auto results = lk.lookup("乗り越えられますように！", 16);
    const LookupResult* hit = find_expr(results, "乗り越える");
    if (hit == nullptr) {
      fail(tag + "missing 乗り越える; got " + dump(results));
    } else {
      if (hit->matched != "乗り越えられます") {
        fail(tag + "expected matched=乗り越えられます, got " + hit->matched);
      }
      if (count_dict_glossaries(*hit, "Meikyo") != 1 || count_dict_glossaries(*hit, "Pixiv") != 1) {
        fail(tag + "expected 1 Meikyo and 1 Pixiv glossary (no drops, no duplicates); got " + dump(results));
      }
      const std::vector<std::string> want_trace = {"-ます", "potential or passive"};
      if (trace_names(*hit) != want_trace) {
        fail(tag + "expected trace=" + join_vec(want_trace) + ", got " + join_vec(trace_names(*hit)));
      }
      // 合并后的释义顺序应保持词典注册顺序。
      const std::string want_first = pixiv_first ? "Pixiv" : "Meikyo";
      if (hit->term.glossaries.empty() || hit->term.glossaries.front().dict_name != want_first) {
        fail(tag + "expected first glossary from " + want_first + "; got " + dump(results));
      }
    }
  }

  // ---- M2：乗り越えられますように！ — Meikyo [v1] + Ruigo [v5] --------------
  {
    // M2a：Meikyo 靠前注册 -> 两本都在，且靠前词典 Meikyo 的 v1 路径决定主 trace。
    DictionaryQuery q;
    q.add_term_dict(meikyo);
    q.add_term_dict(ruigo);
    Lookup lk(q, d_ja);
    const auto results = lk.lookup("乗り越えられますように！", 16);
    const LookupResult* hit = find_expr(results, "乗り越える");
    if (hit == nullptr) {
      fail("M2a missing 乗り越える; got " + dump(results));
    } else {
      if (count_dict_glossaries(*hit, "Meikyo") != 1 || count_dict_glossaries(*hit, "Ruigo") != 1) {
        fail("M2a expected 1 Meikyo and 1 Ruigo glossary; got " + dump(results));
      }
      const std::vector<std::string> want_trace = {"-ます", "potential or passive"};
      if (trace_names(*hit) != want_trace) {
        fail("M2a expected trace=" + join_vec(want_trace) + ", got " + join_vec(trace_names(*hit)));
      }
    }
  }
  {
    // M2b：Ruigo 靠前注册 -> 两本仍在（不丢 Meikyo），靠前实词性词典 Ruigo 的 v5 路径留作主 trace。
    DictionaryQuery q;
    q.add_term_dict(ruigo);
    q.add_term_dict(meikyo);
    Lookup lk(q, d_ja);
    const auto results = lk.lookup("乗り越えられますように！", 16);
    const LookupResult* hit = find_expr(results, "乗り越える");
    if (hit == nullptr) {
      fail("M2b missing 乗り越える; got " + dump(results));
    } else {
      if (count_dict_glossaries(*hit, "Meikyo") != 1 || count_dict_glossaries(*hit, "Ruigo") != 1) {
        fail("M2b expected 1 Meikyo and 1 Ruigo glossary; got " + dump(results));
      }
      const std::vector<std::string> want_trace = {"-ます", "passive"};
      if (trace_names(*hit) != want_trace) {
        fail("M2b expected trace=" + join_vec(want_trace) + ", got " + join_vec(trace_names(*hit)));
      }
    }
  }

  // ---- M3：耐えられない — Meikyo [v1] + Pixiv [*] + Ruigo [v5] --------------
  {
    DictionaryQuery q;
    q.add_term_dict(meikyo);
    q.add_term_dict(pixiv);
    q.add_term_dict(ruigo);
    Lookup lk(q, d_ja);
    const auto results = lk.lookup("耐えられない", 16);
    const LookupResult* hit = find_expr(results, "耐える");
    if (hit == nullptr) {
      fail("M3 missing 耐える; got " + dump(results));
    } else {
      if (count_dict_glossaries(*hit, "Meikyo") != 1 || count_dict_glossaries(*hit, "Pixiv") != 1 ||
          count_dict_glossaries(*hit, "Ruigo") != 1) {
        fail("M3 expected 1 glossary each from Meikyo/Pixiv/Ruigo; got " + dump(results));
      }
      const std::vector<std::string> want_trace = {"negative", "potential or passive"};
      if (trace_names(*hit) != want_trace) {
        fail("M3 expected trace=" + join_vec(want_trace) + ", got " + join_vec(trace_names(*hit)));
      }
    }
  }

  // ---- M4 & M5：英语复数 students / books -----------------------------------
  const std::string wty = import_yomitan(
      "mp_wty", "Wty",
      {
          term_row("student", "", "n", "a learner (Wty n)"),
          term_row("book", "", "n", "a written work (Wty n)"),
          term_row("book", "", "v", "to reserve (Wty v)"),
          term_row("walk", "", "v", "to move on foot (Wty v)"),
          term_row("walk", "", "n", "a path for walking (Wty n)"),
          redirect_row("walked", "v", "walk", "\"past\""),
          term_row("run", "", "v", "to move fast (Wty v)"),
          term_row("run", "", "n", "a period of running (Wty n)"),
          redirect_row("running", "n", "run", "\"gerund\""),
      },
      out_dir);
  // 整本无词性的英语 Yomitan 词典（ECDICT / OALDPE10 Yomitan 形态，term_rules.flag = 0 -> "*"，
  // 且与 Wty 共享 (expression, reading) = ("student", "student") / ("book", "book") 键）。
  const std::string ecdict = import_yomitan(
      "mp_ecdict", "ECDICT",
      {
          term_row("student", "", "", "n. student (ECDICT)"),
          term_row("book", "", "", "n. book; v. reserve (ECDICT)"),
      },
      out_dir);
  if (wty.empty() || ecdict.empty()) return 1;

  // M4：students — Wty [n] + ECDICT [*] -> 两本都在、ECDICT 不重复、trace=["plural"]。
  for (bool ecdict_first : {false, true}) {
    DictionaryQuery q;
    if (ecdict_first) {
      q.add_term_dict(ecdict);
      q.add_term_dict(wty);
    } else {
      q.add_term_dict(wty);
      q.add_term_dict(ecdict);
    }
    Lookup lk(q, d_en);
    const std::string tag = ecdict_first ? "M4b(ECDICT first) " : "M4a(Wty first) ";
    const auto results = lk.lookup("students", 16);
    const LookupResult* hit = find_expr(results, "student");
    if (hit == nullptr) {
      fail(tag + "missing student; got " + dump(results));
    } else {
      if (count_dict_glossaries(*hit, "Wty") != 1 || count_dict_glossaries(*hit, "ECDICT") != 1) {
        fail(tag + "expected 1 Wty and 1 ECDICT glossary; got " + dump(results));
      }
      const std::vector<std::string> want_trace = {"plural"};
      if (trace_names(*hit) != want_trace) {
        fail(tag + "expected trace=" + join_vec(want_trace) + ", got " + join_vec(trace_names(*hit)));
      }
    }
  }

  // M5：books — 仅单本 Wty（含 n + v 两行）-> 两行释义都保留（n 行不丢失）。
  {
    DictionaryQuery q;
    q.add_term_dict(wty);
    Lookup lk(q, d_en);
    const auto results = lk.lookup("books", 16);
    const LookupResult* hit = find_expr(results, "book");
    if (hit == nullptr) {
      fail("M5a missing book; got " + dump(results));
    } else {
      if (count_dict_glossaries(*hit, "Wty") != 2 || !has_glossary_containing(*hit, "Wty", "Wty n") ||
          !has_glossary_containing(*hit, "Wty", "Wty v")) {
        fail("M5a expected both Wty noun and verb rows for book; got " + dump(results));
      }
    }
    // 同一本词典的两行分属两条变形路径，合并后仍是词典原序，不是变形表的遍历序：
    // book 名词行在前，walk 动词行在前（不是「名词恒在前」）。
    expect_same_order_as_lemma(lk, "M5a", "books", "book", 2, "(Wty n)");
    expect_same_order_as_lemma(lk, "M5a", "walks", "walk", 2, "(Wty v)");
  }
  // M5b：单本词典内 2 条 n 行 + 1 条 v 行 -> 三行都保留，且 explicit_pos_count 更多（2 > 1）的
  // plural 路径胜出主 trace。
  {
    const std::string wty_multi_n = import_yomitan(
        "mp_wty_multi_n", "WtyMultiN",
        {
            term_row("book", "", "n", "a written work (n1)"),
            term_row("book", "", "n", "a set of tickets (n2)"),
            term_row("book", "", "v", "to reserve (v1)"),
        },
        out_dir);
    if (!wty_multi_n.empty()) {
      DictionaryQuery q;
      q.add_term_dict(wty_multi_n);
      Lookup lk(q, d_en);
      const auto results = lk.lookup("books", 16);
      const LookupResult* hit = find_expr(results, "book");
      if (hit == nullptr || count_dict_glossaries(*hit, "WtyMultiN") != 3 ||
          trace_names(*hit) != std::vector<std::string>{"plural"}) {
        fail("M5b expected 3 rows and trace=[plural] when noun has more explicit POS rows; got " + dump(results));
      }
      expect_same_order_as_lemma(lk, "M5b", "books", "book", 3, "(n1)");
    }
  }
  // M5c：名词行与动词行交错的词典、两本词典并存 -> 词典间按注册序，词典内按原序。
  {
    const std::string interleaved = import_yomitan(
        "mp_interleaved", "Interleaved",
        {
            term_row("book", "", "v", "to reserve (v1)"),
            term_row("book", "", "n", "a written work (n1)"),
            term_row("book", "", "v", "to charge (v2)"),
            term_row("book", "", "n", "a set of tickets (n2)"),
        },
        out_dir);
    if (!interleaved.empty()) {
      DictionaryQuery q;
      q.add_term_dict(ecdict);
      q.add_term_dict(interleaved);
      q.add_term_dict(wty);
      Lookup lk(q, d_en);
      expect_same_order_as_lemma(lk, "M5c", "books", "book", 7, "(ECDICT)");
    }
  }
  // M5d：两条路径用的是不同语言的规则，标了语言的词典只参加其中一条（Lookup::lookup 的
  // 语言把关），所以两次查库里排在 Mixed 前面的行数不同。Mixed 内部的先后必须只由它自己的
  // 记录决定，不能用「这一行在本次查库结果里排第几」当序号。两种变形表加载顺序（= 两条
  // 路径的到达顺序）各验一遍。
  {
    // 条件位按语言各自从 0 分配，两门语言都声明 n / v 才不会撞位。
    auto strip_s = [](const std::string& language, const std::string& pos) {
      return "{\"language\":\"" + language +
             "\",\"conditions\":{\"n\":{\"name\":\"Noun\",\"isDictionaryForm\":true},"
             "\"v\":{\"name\":\"Verb\",\"isDictionaryForm\":true}},"
             "\"transforms\":{\"strip-s\":{\"name\":\"strip-s " + pos +
             "\",\"rules\":[{\"type\":\"suffix\",\"fromSuffix\":\"s\",\"toSuffix\":\"\",\"conditionsIn\":[],"
             "\"conditionsOut\":[\"" + pos + "\"]}]}}}";
    };
    const std::string english_only = import_yomitan(
        "mp_english_only", "EnglishOnly",
        {
            term_row("book", "", "v", "to reserve (en v1)"),
            term_row("book", "", "v", "to charge (en v2)"),
        },
        out_dir);
    const std::string mixed = import_yomitan(
        "mp_mixed", "Mixed",
        {
            term_row("book", "", "v", "to reserve (mixed v)"),
            term_row("book", "", "n", "a written work (mixed n)"),
        },
        out_dir);
    if (!english_only.empty() && !mixed.empty()) {
      for (bool english_first : {false, true}) {
        Deinflector d_two;
        d_two.load_transforms_json(english_first ? strip_s("en", "v") : strip_s("fr", "n"));
        d_two.load_transforms_json(english_first ? strip_s("fr", "n") : strip_s("en", "v"));
        DictionaryQuery q;
        q.add_term_dict(english_only, "en");
        q.add_term_dict(mixed);
        Lookup lk(q, d_two);
        expect_same_order_as_lemma(lk, english_first ? "M5d(en path first)" : "M5d(fr path first)", "books", "book", 4,
                                   "(en v1)");
      }
    }
  }

  // ---- M6：走れ — 仅 Meikyo [v5] 与仅 MDX 通配词典 -> 1 步 imperative 胜 2 步 continuative+potential
  {
    DictionaryQuery q;
    q.add_term_dict(meikyo);
    Lookup lk(q, d_ja);
    const auto results = lk.lookup("走れ", 16);
    const LookupResult* hit = find_expr(results, "走る");
    if (hit == nullptr) {
      fail("M6a missing 走る; got " + dump(results));
    } else {
      if (count_dict_glossaries(*hit, "Meikyo") != 1) {
        fail("M6a expected 1 Meikyo glossary; got " + dump(results));
      }
      const std::vector<std::string> want_trace = {"imperative"};
      if (trace_names(*hit) != want_trace) {
        fail("M6a expected trace=" + join_vec(want_trace) + ", got " + join_vec(trace_names(*hit)));
      }
    }
  }
  {
    const std::string simple_ja = import_simple("SimpleJa", {{"走る", "to run (simple)"}}, out_dir);
    if (!simple_ja.empty()) {
      DictionaryQuery q;
      q.add_term_dict(simple_ja);
      Lookup lk(q, d_ja);
      const auto results = lk.lookup("走れ", 16);
      const LookupResult* hit = find_expr(results, "走る");
      if (hit == nullptr || count_dict_glossaries(*hit, "SimpleJa") != 1 ||
          trace_names(*hit) != std::vector<std::string>{"imperative"}) {
        fail("M6b simple dict on 走れ must also prefer 1-step imperative; got " + dump(results));
      }
    }
  }

  // ---- M7：行け — Meikyo [v5sp] + Pixiv [*] -> 两本都在、trace=["imperative"]
  {
    DictionaryQuery q;
    q.add_term_dict(meikyo);
    q.add_term_dict(pixiv);
    Lookup lk(q, d_ja);
    const auto results = lk.lookup("行け", 16);
    const LookupResult* hit = find_expr(results, "行く");
    if (hit == nullptr) {
      fail("M7 missing 行く; got " + dump(results));
    } else {
      if (count_dict_glossaries(*hit, "Meikyo") != 1 || count_dict_glossaries(*hit, "Pixiv") != 1) {
        fail("M7 expected 1 Meikyo and 1 Pixiv glossary; got " + dump(results));
      }
      const std::vector<std::string> want_trace = {"imperative"};
      if (trace_names(*hit) != want_trace) {
        fail("M7 expected trace=" + join_vec(want_trace) + ", got " + join_vec(trace_names(*hit)));
      }
    }
  }

  // ---- M8（反例守卫）：食べれ — Meikyo [v1] + Pixiv [*] ---------------------
  // 2 步实词性 continuative + potential [v1] 必须胜过 1 步纯通配 "*" imperative [v5]。
  for (bool pixiv_first : {false, true}) {
    DictionaryQuery q;
    if (pixiv_first) {
      q.add_term_dict(pixiv);
      q.add_term_dict(meikyo);
    } else {
      q.add_term_dict(meikyo);
      q.add_term_dict(pixiv);
    }
    Lookup lk(q, d_ja);
    const std::string tag = pixiv_first ? "M8b(Pixiv first) " : "M8a(Meikyo first) ";
    const auto results = lk.lookup("食べれ", 16);
    const LookupResult* hit = find_expr(results, "食べる");
    if (hit == nullptr) {
      fail(tag + "missing 食べる; got " + dump(results));
    } else {
      if (count_dict_glossaries(*hit, "Meikyo") != 1 || count_dict_glossaries(*hit, "Pixiv") != 1) {
        fail(tag + "expected 1 Meikyo and 1 Pixiv glossary; got " + dump(results));
      }
      const std::vector<std::string> want_trace = {"continuative", "potential"};
      if (trace_names(*hit) != want_trace) {
        fail(tag + "expected trace=" + join_vec(want_trace) + ", got " + join_vec(trace_names(*hit)));
      }
    }
  }

  // ---- M9：精确命中不降级（耐える / book）-----------------------------------
  {
    DictionaryQuery q;
    q.add_term_dict(meikyo);
    q.add_term_dict(pixiv);
    q.add_term_dict(ruigo);
    Lookup lk(q, d_ja);
    const auto results = lk.lookup("耐える", 16);
    const LookupResult* hit = find_expr(results, "耐える");
    if (hit == nullptr || !hit->trace.empty() || count_dict_glossaries(*hit, "Meikyo") != 1 ||
        count_dict_glossaries(*hit, "Pixiv") != 1 || count_dict_glossaries(*hit, "Ruigo") != 1) {
      fail("M9a exact hit on 耐える must keep empty trace and all 3 dicts; got " + dump(results));
    }
  }
  {
    DictionaryQuery q;
    q.add_term_dict(wty);
    q.add_term_dict(ecdict);
    Lookup lk(q, d_en);
    const auto results = lk.lookup("book", 16);
    const LookupResult* hit = find_expr(results, "book");
    if (hit == nullptr || !hit->trace.empty() || count_dict_glossaries(*hit, "Wty") != 2 ||
        count_dict_glossaries(*hit, "ECDICT") != 1) {
      fail("M9b exact hit on book must keep empty trace and all glossaries; got " + dump(results));
    }
  }

  // ---- M10：带词性重定向合并边界（不回灌无关词性行，合法词性重定向仍并入）---
  {
    DictionaryQuery q;
    q.add_term_dict(wty);
    Lookup lk(q, d_en);
    // walked ->(past, v) walk，且 wty 有 walked(v) -> walk 重定向：walk(n) 不得混入。
    const auto walked = lk.lookup("walked", 16);
    const LookupResult* walk = find_expr(walked, "walk");
    if (walk == nullptr || count_dict_glossaries(*walk, "Wty") != 1 ||
        !has_glossary_containing(*walk, "Wty", "Wty v") || has_glossary_containing(*walk, "Wty", "Wty n") ||
        walk->term.rules != "v" || trace_names(*walk) != std::vector<std::string>{"past"}) {
      fail("M10a walked must keep only Wty's verb row for walk (no noun leak from v redirect); got " + dump(walked));
    }
    // running ->(-ing, v) run，且 wty 另有 running(n) -> run 重定向：合法名词行应并入。
    const auto running = lk.lookup("running", 16);
    const LookupResult* run = find_expr(running, "run");
    if (run == nullptr || count_dict_glossaries(*run, "Wty") != 2 || !has_glossary_containing(*run, "Wty", "Wty v") ||
        !has_glossary_containing(*run, "Wty", "Wty n")) {
      fail("M10b running with noun gerund redirect should merge both v and n rows for run; got " + dump(running));
    }
  }

  if (g_fail == 0) {
    std::printf("multi_path_deinflect_merge_test: all checks passed\n");
    return 0;
  }
  std::fprintf(stderr, "multi_path_deinflect_merge_test: %d failure(s)\n", g_fail);
  return 1;
}
