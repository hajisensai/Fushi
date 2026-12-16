// 英语词形变化还原的端到端闭环（用户实测：OALDPE10 / OALDPE En-Cn 上「各种形态的
// 变形」都查不到原形）。两条独立的断链，各钉一半：
//
//   1) 规则表只有 Yomitan 移植的 en.json（规则后缀），0 条 wholeWord：went / took /
//      children / mice / better / was 这类替补形（suppletive）根本没有还原路径，
//      better 只会被 comparative 拆成 bett / bet。修法是数据层新增
//      fushi/assets/transforms/en_irregular.json（本测试经 argv[2] 读真文件）。
//
//   2) Yomitan 格式词典若整本没写词性（OALDPE10：~86 万条 rules 全空），
//      Lookup::filter_by_pos 按 Yomitan 契约「空 rules = 非变形词」把**每一个**变形
//      还原命中全部丢掉——连 walked → walk 这种规则形也不生效，等于整张英语规则表
//      对这类词典是关的。修法是 term_rules.flag sidecar（util/term_rules_flag.hpp）：
//      整本无词性 → 读侧把空 rules 当通配 "*"；带词性的词典（日语 JMdict 系）语义
//      不变，名词不会被拿去当动词变形的原形。
//
// 跑的是 app 真正调用的路径 Lookup::lookup()（scan_candidates → text_processor →
// Deinflector::deinflect → query_raw → filter_by_pos），词典分别是真的
// write_simple_dict 产物（MDX/StarDict/DSL 存储形态）与真的 Yomitan zip 导入产物。
//
// Red/green：删掉 en_irregular.json 的规则 → A 组红；删掉 query.cpp 的
// rules_wildcard 分支 → B 组红；把空 rules 无条件当 "*" → C 组红。
//
//   3) 短语动词（BUG-2549）：Yomitan english-transforms.js 的 phrasal 规则是正则型
//      `other` 规则，移植成 JSON 时整体丢失，v_phr 条件存在但零条规则用到它——
//      "gave up" / "walked away" / "picked it up" 都还原不到 "give up" / "walk away" /
//      "pick up"。修法是 en.json 顶层 phrasalVerbs 词表 + 动词组 phrasalVerb 标记 +
//      Deinflector::deinflect_phrasal（动词头变形、宾语插入）。D 组覆盖；删掉
//      deinflect_phrasal 的调用 → D 组红；C5/C6 钉住 v_phr 经 filter_by_pos 的语义。
//
//   5) 多词词条的首词变形与代词占位（LDOCE5++ 短语首词点击回测：32 字符下 12.66%
//      漏查，几乎全是 "broke the ice" / "cover his tracks" 这两类）。首词变形原先只在
//      第二个词是小品词时才做；代词换占位词（transforms JSON 顶层 phrasePlaceholders）
//      原先没有。G 组覆盖；把 deinflect_phrasal 1) 的守卫改回 next_is_phrasal_word →
//      G1/G2/G6/G7 红；删掉 deinflect_placeholders 的调用 → G3~G5 红；去掉
//      requiresFollowingWord → G8 红；占位词表里与原词相同的项若仍算一个取值（重复
//      递归同一串）→ G12 红。
//
//   6) 剥整词的助动词前缀规则（视频字幕 "Why would you do that?" 点 would 弹出 you）：
//      en.json 的 will / going to / don't / do not 前缀规则把前导助动词整个剥掉，
//      在词性通配词典（LDOCE5++ / COBUILD 这类 MDX）上剩下的任何词都算「动词」——
//      "would you" → (不规则过去式) "will you" → (will 将来时) "you"，而且匹配段比
//      "would" 长，排到最前。修法是这四条规则带 requiresPartOfSpeech：只对自带词性
//      的词典成立。H 组覆盖；去掉 en.json 里的标记 → H1~H6 红；C7/C8 钉住带词性词典
//      上 "will go" → "go" 照常、"will you" → "you"（代词）被挡。
//
//   4) 正字法约束（BUG-5904）：词性通配词典上 used → us、bigger → bigg / bigge 这类拼写
//      上不可能的假原形。修法是 en.json 规则的 stemExclude（Deinflector::stem_admitted
//      执行）+ 自带双写辅音的真词（add / egg / odd …）进 wholeWord 例外。E / F 组覆盖；
//      删掉 stem_admitted 的两处调用 → E2/E5/E6/F2/F3 等红；删掉例外 → E25~E31 红。
//
// Usage: en_inflection_lookup_test <en.json> <en_irregular.json>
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

std::string dump(const std::vector<LookupResult>& results) {
  std::string s;
  for (const LookupResult& r : results) {
    s += "[" + r.term.expression + " <- " + r.matched;
    for (const TransformGroup& g : r.trace) s += " /" + g.name;
    s += "] ";
  }
  return s.empty() ? "(none)" : s;
}

// 命中必须来自**整个**查询串（scan_candidates 顺手生成的短前缀不算），且必须真的
// 经过了变形还原（trace 非空）——否则 "went" 恰好也是词条时这条恒真。
bool has_whole_deinflected_hit(const std::vector<LookupResult>& results, const std::string& query,
                               const std::string& want_expression) {
  for (const LookupResult& r : results) {
    if (r.term.expression == want_expression && r.matched == query && !r.trace.empty()) return true;
  }
  return false;
}

void expect_lemma(Lookup& lk, const std::string& query, const std::string& want, const char* what,
                  size_t scan_length = 16) {
  std::vector<LookupResult> results = lk.lookup(query, 32, scan_length);
  if (!has_whole_deinflected_hit(results, query, want)) {
    fail(std::string(what) + ": lookup(\"" + query + "\") did not deinflect to \"" + want + "\"; got " +
         dump(results));
  }
}

// 同上，但命中的匹配段是查询串的某个候选前缀（scan_candidates 的产物）而非整串。
void expect_lemma_matched(Lookup& lk, const std::string& query, const std::string& matched, const std::string& want,
                          const char* what) {
  std::vector<LookupResult> results = lk.lookup(query, 32);
  if (!has_whole_deinflected_hit(results, matched, want)) {
    fail(std::string(what) + ": lookup(\"" + query + "\") did not deinflect \"" + matched + "\" to \"" + want +
         "\"; got " + dump(results));
  }
}

void expect_no_lemma(Lookup& lk, const std::string& query, const std::string& unwanted, const char* what,
                     size_t scan_length = 16) {
  std::vector<LookupResult> results = lk.lookup(query, 32, scan_length);
  if (has_whole_deinflected_hit(results, query, unwanted)) {
    fail(std::string(what) + ": lookup(\"" + query + "\") must NOT deinflect to \"" + unwanted + "\"; got " +
         dump(results));
  }
}

void expect_flag(const std::string& dict_dir, char want, const char* what) {
  const std::string content = read_file(dict_dir + "/term_rules.flag");
  if (content.empty() || content[0] != want) {
    fail(std::string(what) + ": term_rules.flag should start with '" + want + "', got \"" + content + "\"");
  }
}

// Yomitan term bank v3 行：[expr, reading, def_tags, rules, score, [glossary], sequence, term_tags]
std::string term_row(const std::string& expr, const std::string& rules) {
  return "[\"" + expr + "\",\"\",\"\",\"" + rules + "\",0,[\"gloss of " + expr + "\"],0,\"\"]";
}

std::string import_yomitan(const char* label, const std::string& title, const std::vector<std::string>& rows,
                           const std::string& out_dir) {
  std::string bank = "[";
  for (size_t i = 0; i < rows.size(); i++) {
    if (i) bank += ",";
    bank += rows[i];
  }
  bank += "]";
  std::vector<fushi_test::ZipFile> files = {
      {"index.json", "{\"title\":\"" + title + "\",\"format\":3,\"revision\":\"1\"}"},
      {"term_bank_1.json", bank},
  };
  const std::string zip_path = fushi_test::write_zip(label, files);
  ImportResult r = dictionary_importer::import(zip_path, out_dir);
  if (!r.success) {
    fail(std::string("import ") + label + " failed: " + (r.errors.empty() ? "(no error)" : r.errors.front()));
    return {};
  }
  return out_dir + "/" + r.title;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 3) {
    std::fprintf(stderr, "usage: %s <en.json> <en_irregular.json>\n", argv[0]);
    return 2;
  }
  const std::string en_json = read_file(argv[1]);
  const std::string en_irregular_json = read_file(argv[2]);
  if (en_json.empty()) fail("cannot read en.json");
  if (en_irregular_json.empty()) fail("cannot read en_irregular.json");
  if (g_fail) return 1;

  const std::string out_dir = fushi_test::temp_dir() + "/fushi_en_inflection_out";
  std::filesystem::remove_all(out_dir);

  // 加载顺序故意与 manifest 相反（先 irregular 后 en）：条件块在两份文件里是同一份
  // 拷贝，位分配必须顺序无关。
  Deinflector d;
  d.load_transforms_json(en_irregular_json);
  d.load_transforms_json(en_json);

  // ---- A) simple dict（rules 恒 "*"）+ 不规则形 ------------------------------
  {
    std::vector<SimpleEntry> entries;
    for (const char* w : {"go", "child", "grandchild", "good", "well", "be", "take", "mouse", "woman", "walk",
                          "do", "can", "person", "many", "have"}) {
      entries.push_back({w, std::string("definition of ") + w});
    }
    ImportResult r = dictionary_importer::write_simple_dict("EnIrregularSimple", entries, out_dir);
    if (!r.success) {
      fail(r.errors.empty() ? "write_simple_dict failed" : r.errors.front());
      return 1;
    }
    DictionaryQuery q;
    q.add_term_dict(out_dir + "/" + r.title);
    Lookup lk(q, d);

    expect_lemma(lk, "walked", "walk", "A0 regular past still works");
    expect_lemma(lk, "went", "go", "A1 suppletive past");
    expect_lemma(lk, "Went", "go", "A1b capitalised suppletive past (text_processor lowercases)");
    expect_lemma(lk, "gone", "go", "A2 irregular participle");
    expect_lemma(lk, "took", "take", "A3 vowel-change past");
    expect_lemma(lk, "taken", "take", "A4 -en participle");
    expect_lemma(lk, "was", "be", "A5 be: was");
    expect_lemma(lk, "been", "be", "A6 be: been");
    expect_lemma(lk, "has", "have", "A7 has -> have");
    expect_lemma(lk, "children", "child", "A8 irregular plural");
    expect_lemma(lk, "grandchildren", "grandchild", "A9 irregular plural suffix over compound");
    expect_lemma(lk, "mice", "mouse", "A10 mice -> mouse");
    expect_lemma(lk, "women", "woman", "A11 women -> woman via -men");
    expect_lemma(lk, "people", "person", "A12 people -> person");
    expect_lemma(lk, "better", "good", "A13 irregular comparative (adj)");
    expect_lemma(lk, "better", "well", "A14 irregular comparative (adv)");
    expect_lemma(lk, "most", "many", "A15 irregular superlative");
    expect_lemma(lk, "didn't", "do", "A16 negative contraction chained through irregular past");
    expect_lemma(lk, "can't", "can", "A17 can't -> can");
    expect_lemma(lk, "children's", "child", "A18 possessive chained into irregular plural");
    expect_lemma(lk, "children\xE2\x80\x99s", "child", "A19 typographic possessive chained into irregular plural");
  }

  // ---- B) Yomitan 词典整本无词性：空 rules 当通配 -------------------------------
  {
    const std::string dict_dir = import_yomitan("en_posless", "EnPosless",
                                                {term_row("walk", ""), term_row("go", ""), term_row("child", "")},
                                                out_dir);
    if (dict_dir.empty()) return 1;
    expect_flag(dict_dir, '0', "B0 importer records no-POS");
    {
      DictionaryQuery q;
      q.add_term_dict(dict_dir);
      Lookup lk(q, d);
      expect_lemma(lk, "walked", "walk", "B1 regular past on POS-less Yomitan dict");
      expect_lemma(lk, "went", "go", "B2 irregular past on POS-less Yomitan dict");
      expect_lemma(lk, "children", "child", "B3 irregular plural on POS-less Yomitan dict");
    }
    // 存量词典：没有 sidecar → 加载时扫描一次并回填。
    std::filesystem::remove(dict_dir + "/term_rules.flag");
    {
      DictionaryQuery q;
      q.add_term_dict(dict_dir);
      Lookup lk(q, d);
      expect_lemma(lk, "walked", "walk", "B4 legacy dict without sidecar is scanned on load");
    }
    expect_flag(dict_dir, '0', "B5 sidecar backfilled after legacy scan");
    // 失效的 sidecar（blobs 大小对不上）不可信：重新扫描并覆盖。
    {
      std::ofstream stale(dict_dir + "/term_rules.flag", std::ios::binary | std::ios::trunc);
      stale << "1 12345\n";
    }
    {
      DictionaryQuery q;
      q.add_term_dict(dict_dir);
      Lookup lk(q, d);
      expect_lemma(lk, "walked", "walk", "B6 stale sidecar (size mismatch) is ignored and rescanned");
    }
    expect_flag(dict_dir, '0', "B7 stale sidecar rewritten");
  }

  // ---- C) Yomitan 词典带词性：Yomitan 语义不变 ----------------------------------
  {
    // walke 是个「名词」（rules 空）：walked 经 past(ed -> e) 会落到它，但 Yomitan 契约
    // 说空 rules 不是变形词，filter_by_pos 必须继续把它挡掉。
    const std::string dict_dir = import_yomitan("en_pos", "EnPos",
                                                {term_row("walk", "v"), term_row("walke", ""), term_row("go", "v"),
                                                 term_row("child", "n"), term_row("give up", "v"),
                                                 term_row("pick up", "n"), term_row("you", "pron")},
                                                out_dir);
    if (dict_dir.empty()) return 1;
    expect_flag(dict_dir, '1', "C0 importer records POS present");
    DictionaryQuery q;
    q.add_term_dict(dict_dir);
    Lookup lk(q, d);
    expect_lemma(lk, "walked", "walk", "C1 POS-tagged verb still deinflects");
    expect_no_lemma(lk, "walked", "walke", "C2 empty-rules noun is NOT a verb lemma (Yomitan semantics kept)");
    expect_lemma(lk, "went", "go", "C3 irregular past on POS-tagged dict");
    expect_lemma(lk, "children", "child", "C4 irregular plural on POS-tagged noun");
    // v_phr 是 v 的子条件：rules "v" 的词条必须接住短语动词还原（v 位集包含 v_phr 位），
    // 而 rules "n" 的 "pick up" 必须继续被 filter_by_pos 挡掉。
    expect_lemma(lk, "gave up", "give up", "C5 phrasal head deinflection accepted by POS 'v'");
    expect_no_lemma(lk, "picked up", "pick up", "C6 phrasal head deinflection rejected by POS 'n'");
    // 剥整词的助动词前缀规则（requiresPartOfSpeech）在带词性词典上照常生效。
    expect_lemma(lk, "will go", "go", "C7 will-future accepted by POS 'v'");
    expect_no_lemma(lk, "will you", "you", "C8 will-future rejected by non-verb POS");
  }

  // ---- H) 剥整词的助动词前缀规则不作用于词性通配词典 ------------------------------
  {
    std::vector<SimpleEntry> entries;
    for (const char* w : {"you", "would", "will", "the", "panic", "go", "do"}) {
      entries.push_back({w, std::string("definition of ") + w});
    }
    ImportResult r = dictionary_importer::write_simple_dict("EnAuxPrefixSimple", entries, out_dir);
    if (!r.success) {
      fail(r.errors.empty() ? "write_simple_dict failed" : r.errors.front());
      return 1;
    }
    DictionaryQuery q;
    q.add_term_dict(out_dir + "/" + r.title);
    Lookup lk(q, d);

    expect_no_lemma(lk, "would you", "you", "H1 would you must not become you");
    expect_no_lemma(lk, "will you", "you", "H2 will you must not become you");
    expect_no_lemma(lk, "don't you", "you", "H3 don't you must not become you");
    expect_no_lemma(lk, "going to the", "the", "H4 going to the must not become the");
    expect_no_lemma(lk, "do not panic", "panic", "H5 do not panic must not become panic");
    // 截图原场景：点 would，首条结果必须是 would 本身。
    const std::vector<LookupResult> results = lk.lookup("would you do that?", 32, 16);
    if (results.empty() || results.front().term.expression != "would") {
      fail("H6 lookup(\"would you do that?\") should rank \"would\" first; got " + dump(results));
    }
    // 单词级的不规则形不受影响。
    expect_lemma(lk, "went", "go", "H7 suppletive past unaffected");
  }

  // ---- D) 短语动词：动词头变形 + 宾语插入 --------------------------------------
  {
    std::vector<SimpleEntry> entries;
    for (const char* w : {"give up", "give", "pick up", "pick", "take out", "take", "look up", "look", "walk away",
                          "walk", "give upstairs", "cat"}) {
      entries.push_back({w, std::string("definition of ") + w});
    }
    ImportResult r = dictionary_importer::write_simple_dict("EnPhrasalSimple", entries, out_dir);
    if (!r.success) {
      fail(r.errors.empty() ? "write_simple_dict failed" : r.errors.front());
      return 1;
    }
    DictionaryQuery q;
    q.add_term_dict(out_dir + "/" + r.title);
    Lookup lk(q, d);

    expect_lemma(lk, "gave up", "give up", "D1 suppletive past head");
    expect_lemma(lk, "given up", "give up", "D2 irregular participle head");
    expect_lemma(lk, "gives up", "give up", "D3 3sg head");
    expect_lemma(lk, "giving up", "give up", "D4 -ing head");
    expect_lemma(lk, "walked away", "walk away", "D5 regular past head");
    expect_lemma(lk, "Gave Up", "give up", "D6 capitalised phrasal (text_processor lowercases)");
    expect_lemma(lk, "picked it up", "pick up", "D7 interposed object chained into regular past");
    // 查询串要压在默认 scan_length=16 码点以内，否则整串根本不进候选。
    expect_lemma(lk, "took it all out", "take out", "D8 multi-word interposed object chained into suppletive past");
    expect_lemma(lk, "look it up", "look up", "D9 interposed object on an uninflected head");
    // 尾随的词不是整串的一部分时，命中来自短候选 "gave up"（matched 也应是它）。
    expect_lemma_matched(lk, "gave up on me", "gave up", "give up", "D10 phrasal hit inside a longer scan window");
    // 小品词按整个 token 匹配（宾语插入只认整词小品词），但首词变形不再以小品词为前提：
    // 词典真有多词词条 "give upstairs" 时，"gave upstairs" 还原到它与 "broke the ice" →
    // "break the ice" 是同一条路径（G 组）。
    expect_lemma(lk, "gave upstairs", "give upstairs", "D11 head deinflection does not require a particle");
    // 动词头变形不能丢掉小品词：整串 "gave up" 不得还原成裸 "give"。
    expect_no_lemma(lk, "gave up", "give", "D12 phrasal deinflection keeps the particle");
    // 宾语里夹着短语动词用词就不是宾语插入（"walked up the hill" 的 "up" 是小品词本身）。
    expect_no_lemma(lk, "walked up the cat", "walk cat", "D13 object containing a phrasal word is not interposed");
  }

  // ---- E) 正字法约束 stemExclude（BUG-5904）----------------------------------
  // 词性通配的词典（ECDICT 这类整本无词性的词典与 MDX 同形态）没有 Yomitan 的词性兜底，
  // 剥后缀造出的假原形只要恰好是词条就会冒出来。这些假原形拼写上不可能：
  // us + ed 应拼 ussed、bigg / bigge 的双写 g 已由 gger → g 解释。
  {
    std::vector<SimpleEntry> entries;
    for (const char* w : {"us", "use", "u", "big", "bigg", "bigge", "hop", "hope", "stop", "sun", "sunn",
                          "sunne", "cap", "cape", "add", "ad", "odd", "egg", "putt", "put", "spill", "cool",
                          "look", "walk", "come", "visit", "program", "programme", "fur", "use up", "us up"}) {
      entries.push_back({w, std::string("definition of ") + w});
    }
    ImportResult r = dictionary_importer::write_simple_dict("EnSpellingSimple", entries, out_dir);
    if (!r.success) {
      fail(r.errors.empty() ? "write_simple_dict failed" : r.errors.front());
      return 1;
    }
    DictionaryQuery q;
    q.add_term_dict(out_dir + "/" + r.title);
    Lookup lk(q, d);

    // 用户报的两例
    expect_lemma(lk, "used", "use", "E1 used -> use");
    expect_no_lemma(lk, "used", "us", "E2 used must not strip to 'us' (us + ed would be 'ussed')");
    expect_no_lemma(lk, "used", "u", "E3 used must not chain to 'u'");
    expect_lemma(lk, "bigger", "big", "E4 bigger -> big via doubled consonant");
    expect_no_lemma(lk, "bigger", "bigg", "E5 bigger must not strip to 'bigg'");
    expect_no_lemma(lk, "bigger", "bigge", "E6 bigger must not restore to 'bigge'");
    expect_no_lemma(lk, "biggest", "bigg", "E7 biggest must not strip to 'bigg'");
    // 同一条拼写规则覆盖的整类
    expect_lemma(lk, "hoped", "hope", "E8 hoped -> hope");
    expect_no_lemma(lk, "hoped", "hop", "E9 hoped must not strip to 'hop'");
    expect_no_lemma(lk, "using", "us", "E10 using must not strip to 'us'");
    expect_lemma(lk, "using", "use", "E11 using -> use");
    expect_lemma(lk, "stopped", "stop", "E12 stopped -> stop");
    expect_lemma(lk, "sunny", "sun", "E13 sunny -> sun");
    expect_no_lemma(lk, "sunny", "sunn", "E14 sunny must not strip to 'sunn'");
    expect_no_lemma(lk, "sunny", "sunne", "E15 sunny must not restore to 'sunne'");
    expect_lemma(lk, "capable", "cape", "E16 -able e-restore unaffected");
    expect_no_lemma(lk, "capable", "cap", "E17 capable must not strip to 'cap'");
    expect_lemma(lk, "furry", "fur", "E18 furry -> fur via doubled consonant");
    // 不受约束的：多音节、双元音、f/l/s/z 双写
    expect_lemma(lk, "cooler", "cool", "E19 two-vowel stem keeps plain -er");
    expect_lemma(lk, "looked", "look", "E20 looked -> look");
    expect_lemma(lk, "walked", "walk", "E21 walked -> walk");
    expect_lemma(lk, "visited", "visit", "E22 polysyllabic stem keeps plain -ed");
    expect_lemma(lk, "spilled", "spill", "E23 floss doubling (ll) keeps plain -ed");
    expect_lemma(lk, "programmed", "programme", "E24 polysyllabic doubled+e stem kept");
    // 自带双写非 f/l/s/z 辅音的真词：例外表（wholeWord）接住
    expect_lemma(lk, "added", "add", "E25 exception: added -> add");
    expect_lemma(lk, "adding", "add", "E26 exception: adding -> add");
    expect_lemma(lk, "egged", "egg", "E27 exception: egged -> egg");
    expect_lemma(lk, "putting", "putt", "E28 exception: putting -> putt");
    expect_lemma(lk, "putting", "put", "E29 putting -> put via tting -> t");
    expect_lemma(lk, "odder", "odd", "E30 exception: odder -> odd");
    expect_lemma(lk, "oddest", "odd", "E31 exception: oddest -> odd");
    // 不规则形不受影响
    expect_lemma(lk, "came", "come", "E32 irregular past unaffected");
    // 短语动词的动词头走同一套约束
    expect_lemma(lk, "used up", "use up", "E33 phrasal head used -> use");
    expect_no_lemma(lk, "used up", "us up", "E34 phrasal head must not strip to 'us'");
  }

  // ---- F) 带词性词典：约束是拼写事实，对带词性的词典同样成立，且不误伤真原形 --------
  {
    const std::string dict_dir = import_yomitan("en_pos_spelling", "EnPosSpelling",
                                                {term_row("us", "v"), term_row("use", "v"), term_row("big", "adj"),
                                                 term_row("bigg", "adj"), term_row("add", "v")},
                                                out_dir);
    if (dict_dir.empty()) return 1;
    DictionaryQuery q;
    q.add_term_dict(dict_dir);
    Lookup lk(q, d);
    expect_lemma(lk, "used", "use", "F1 POS dict: used -> use");
    expect_no_lemma(lk, "used", "us", "F2 POS dict: spelling constraint applies regardless of POS");
    expect_no_lemma(lk, "bigger", "bigg", "F3 POS dict: bigger -/-> bigg even if tagged adj");
    expect_lemma(lk, "added", "add", "F4 POS dict: added -> add via exception");
  }

  // ---- G) 多词词条：首词变形 + 代词换占位词 -----------------------------------
  // 带词性的 Yomitan 词典（LDOCE5++ 的习语词条带 v_phr / n），所以条件链也一并钉住：
  // 动词首词输出 v_phr，名词首词（phraseHead）输出规则自己的 ns。
  {
    const std::string dict_dir = import_yomitan(
        "en_phrase_head", "EnPhraseHead",
        {term_row("break the ice", "n v_phr"), term_row("be in error", "v_phr"),
         term_row("cover your tracks", "n v_phr"), term_row("drive somebody to distraction", "n v_phr"),
         term_row("in somebody's power", "n"), term_row("bird of prey", "n"), term_row("man of letters", "n"),
         term_row("for one", "n"), term_row("on somebody", "n"), term_row("your call", "n"),
         term_row("excuse yourself", "v_phr")},
        out_dir);
    if (dict_dir.empty()) return 1;
    DictionaryQuery q;
    q.add_term_dict(dict_dir);
    Lookup lk(q, d);
    expect_lemma(lk, "broke the ice", "break the ice", "G1 suppletive past head before a non-particle word");
    expect_lemma(lk, "is in error", "be in error", "G2 'is' head -> 'be'");
    expect_lemma(lk, "covered his tracks", "cover your tracks", "G3 possessive pronoun -> 'your', chained with past",
                 32);
    expect_lemma(lk, "drove me to distraction", "drive somebody to distraction",
                 "G4 object pronoun -> 'somebody', chained with suppletive past", 32);
    expect_lemma(lk, "in their power", "in somebody's power", "G5 possessive pronoun -> \"somebody's\"");
    expect_lemma(lk, "excused myself", "excuse yourself", "G5b reflexive pronoun -> 'yourself'", 32);
    expect_lemma(lk, "birds of prey", "bird of prey", "G6 plural noun head");
    expect_lemma(lk, "men of letters", "man of letters", "G7 irregular plural noun head");
    // 串尾的所有格限定词不换：否则 "for her" → "for one's" → possessive 剥 's → "for one"。
    expect_no_lemma(lk, "for her", "for one", "G8 trailing possessive determiner is not replaced");
    // it 只换 something，不换 somebody。
    expect_no_lemma(lk, "on it", "on somebody", "G9 'it' never stands for 'somebody'");
    // 首个 token 不换。
    expect_no_lemma(lk, "my call", "your call", "G10 the first token is never a placeholder");
    // 动词规则作用于首词时输出 v_phr_base（v_phr 的子条件），名词词条收不下。
    expect_no_lemma(lk, "birding of prey", "bird of prey", "G11 verb head rule does not land on a noun entry");

    // 每种代词组合只生成一次：代词本身也是占位词（"your" 的占位词里有 "your"）时，
    // 「换成自己」与「保留原词」是同一个串，不得各递归一遍。两个代词位里第一个保留、
    // 第二个换成 one's 的串应恰好出现一次（只经过 pronoun placeholder 一步）。
    {
      const std::string query = "give your best to your friends";
      const std::string want = "give your best to one's friends";
      int hits = 0;
      for (const auto& r : d.deinflect(query)) {
        if (r.text == want && r.trace.size() == 1 && r.trace[0].name == "pronoun placeholder") hits++;
      }
      if (hits != 1) {
        fail("G12 deinflect(\"" + query + "\") produced \"" + want + "\" via one pronoun placeholder step " +
             std::to_string(hits) + " times, want exactly 1");
      }
    }
  }

  // ---- H) 变形不自我叠加（BUG-6173）--------------------------------------------
  // en.json 照 Yomitan 把 past / ing / 3sg / 比较级 / 最高级都写成 v → v、adj → adj，输出条件
  // 又满足自己的输入条件，于是一个词能被同一组（或另一组屈折）剥两次：singing → s[ing, ing]、
  // seeded → see[past, past]、ceilings → ceil[3sg, ing]、bitterer → bit[comparative, comparative]。
  // 修法同 Yomitan 名词 np → ns 的写法：屈折组输入 v_infl / v_phr_infl、输出 v_base（形容词
  // adj_infl → adj_base），屈折剥完的原形不再接受屈折规则；un- / dropped g / archaic / 宾语
  // 插入等合法前置步骤仍输出可再屈折的条件。词典词性 v / adj 照旧收得下（父条件含子条件）。
  // 把 en.json 改回 v → v（或 deinflect_phrasal 的首词放行改回只看 admits）→ H2~H9 / H14
  //（或 H17）红。
  {
    std::vector<SimpleEntry> entries;
    for (const char* w : {"s", "se", "sing", "seed", "see", "ceiling", "ceil", "bitter", "bit", "do", "undo",
                          "pick up", "sing up", "s up", "walk", "happy", "dirt", "proper", "prop",
                          "make the front page"}) {
      entries.push_back({w, std::string("definition of ") + w});
    }
    ImportResult r = dictionary_importer::write_simple_dict("EnStackSimple", entries, out_dir);
    if (!r.success) {
      fail(r.errors.empty() ? "write_simple_dict failed" : r.errors.front());
      return 1;
    }
    DictionaryQuery q;
    q.add_term_dict(out_dir + "/" + r.title);
    Lookup lk(q, d);
    expect_lemma(lk, "singing", "sing", "H1 singing -> sing");
    expect_no_lemma(lk, "singing", "s", "H2 -ing does not stack on -ing (singing -> s)");
    expect_no_lemma(lk, "singing", "se", "H3 -ing does not stack on -ing (singing -> se)");
    expect_lemma(lk, "seeded", "seed", "H4 seeded -> seed");
    expect_no_lemma(lk, "seeded", "see", "H5 -ed does not stack on -ed (seeded -> see)");
    expect_no_lemma(lk, "ceilings", "ceil", "H6 -ing does not stack under 3sg -s (ceilings -> ceil)");
    expect_lemma(lk, "bitterer", "bitter", "H7 bitterer -> bitter");
    expect_no_lemma(lk, "bitterer", "bit", "H8 comparative does not stack on comparative (bitterer -> bit)");
    expect_no_lemma(lk, "properly", "prop", "H9 comparative does not stack under -ly (properly -> prop)");
    // 合法叠用不受影响。
    expect_lemma(lk, "undoing", "do", "H10 un- + -ing still chain");
    expect_lemma(lk, "singin'", "sing", "H11 dropped g + -ing still chain");
    expect_lemma(lk, "picked it up", "pick up", "H12 interposed object + past head still chain");
    expect_lemma(lk, "singing it up", "sing up", "H13 interposed object + -ing head still chain");
    expect_no_lemma(lk, "singing it up", "s up", "H14 the phrasal head is not deinflected twice");
    expect_lemma(lk, "unhappier", "happy", "H15 un- + comparative still chain");
    expect_lemma(lk, "dirtily", "dirt", "H16 -ly + -y still chain");
    // 末词与首词是两个词：末词剥过屈折不妨碍首词还原（Deinflector::deinflect_phrasal 1)）。
    expect_lemma(lk, "made the front pages", "make the front page", "H17 last-word -s + head irregular past", 32);
  }

  // ---- I) -able 的条件方向（BUG-6173 顺带）：Yomitan 是 adj → v（readable 是形容词，原形
  // read 是动词）；本仓曾写反成 v → adj，带词性词典上 kickable 落不到动词 kick。
  {
    const std::string dict_dir = import_yomitan("en_able", "EnAble",
                                                {term_row("kick", "v"), term_row("read", "v"),
                                                 term_row("unread", "adj"), term_row("wash", "n")},
                                                out_dir);
    if (dict_dir.empty()) return 1;
    DictionaryQuery q;
    q.add_term_dict(dict_dir);
    Lookup lk(q, d);
    expect_lemma(lk, "kickable", "kick", "I1 -able lands on a POS-tagged verb");
    expect_lemma(lk, "unreadable", "read", "I2 un- + -able lands on a POS-tagged verb");
    expect_no_lemma(lk, "unreadable", "unread", "I3 -able does not land on an adjective");
    expect_no_lemma(lk, "washable", "wash", "I4 -able does not land on a noun-only entry");
  }

  // ---- J) 不规则形挡掉同类规则剥法（BUG-6178）------------------------------------
  // has / was 在 en_irregular.json 里是 have / be 的不规则形，又恰好以 -s 结尾：修前 3sg 的
  // -s 照样把它们剥成 ha / wa（hasn't → has → ha）。打了 blocksRegular 的组里，整词规则的
  // from 不再让输入条件相交的后缀规则剥；名词复数等别的类不受影响（does 仍是 doe 的复数），
  // 不规则复数不打标记（axes 既是 axis 也是 axe 的复数）。
  {
    const std::string dict_dir = import_yomitan(
        "en_block", "EnBlock",
        {term_row("ha", "v"), term_row("have", "v"), term_row("wa", "v"), term_row("be", "v"), term_row("ad", "v"),
         term_row("add", "v"), term_row("b", "adj"), term_row("good", "adj"), term_row("ca", "v"),
         term_row("can", "v"), term_row("axe", "n"), term_row("axis", "n"), term_row("doe", "n"),
         term_row("do", "v"), term_row("f", "v"), term_row("feed", "v")},
        out_dir);
    if (dict_dir.empty()) return 1;
    DictionaryQuery q;
    q.add_term_dict(dict_dir);
    Lookup lk(q, d);
    expect_lemma(lk, "has", "have", "J1 has -> have (irregular present)");
    expect_no_lemma(lk, "has", "ha", "J2 the irregular form has is not also a regular 3sg of ha");
    expect_no_lemma(lk, "hasn't", "ha", "J3 hasn't -> has is not stripped again to ha");
    expect_no_lemma(lk, "was", "wa", "J4 was is not a regular 3sg of wa");
    // en.json 的双写拼写例外（added / putting …）不打标记：它们给的是**多一种**读法，
    // putting 既是 putt 也是 put 的 -ing（E29）。
    expect_lemma(lk, "added", "add", "J5 added -> add (spelling exception)");
    expect_no_lemma(lk, "best", "b", "J7 best is not a regular superlative of b");
    expect_no_lemma(lk, "can't", "ca", "J8 can't -> can blocks the regular n't parse");
    expect_no_lemma(lk, "fed", "f", "J9 fed -> feed blocks the regular -ed parse");
    expect_lemma(lk, "fed", "feed", "J10 fed -> feed");
    expect_lemma(lk, "axes", "axe", "J11 irregular plural does not block: axes is also the plural of axe");
    expect_lemma(lk, "axes", "axis", "J12 axes -> axis");
    expect_lemma(lk, "does", "doe", "J13 noun plural is another class: does is the plural of doe");
    expect_lemma(lk, "does", "do", "J14 does -> do");
  }

  if (g_fail) {
    std::fprintf(stderr, "%d FAIL\n", g_fail);
    return 1;
  }
  std::printf("PASS\n");
  return 0;
}
