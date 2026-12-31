// 印地语（hi / 天城文）端到端查词与词形还原闭环：
//   scan_candidates → text_processor（nukta / 同部位鼻音 / chandrabindu / joiner）→
//   Deinflector（真 hi.json）→ query_raw → filter_by_pos。
//
// 覆盖两类词典形态：
//   A) 带词性的 Yomitan 词典（v / n / adj，语言标 "hi" / "hin"）
//   B) 无词性的简单词典（MDX/StarDict/DSL 形态，rules="*"，语言标 "hi"）
//   C) 多词复合动词（conjunct / light verbs：शुरू किया / शुरू कर रहा है / ध्यान दिया /
//      भाग लिया / तैयार हुआ / खो गया / याद आया），在默认 32 码点窗口下命中完整词条
//   D) 正字法变体（हिन्दी ↔ हिंदी、सम्बन्ध ↔ संबंध、ज़रूरत ↔ जरूरत、क़िताब ↔ किताब、
//      गाँव ↔ गांव、हिन्‌दी → हिंदी）
//   E) 负向噪声护栏（常见后置词/助词 के / को / में / से / का / था / रहा / कर 不误产伪词头）
//
// Usage: hi_inflection_lookup_test <path/to/fushi/assets/transforms/hi.json>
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
#include "fushidicts/tokenize.hpp"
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

bool has_whole_deinflected_hit(const std::vector<LookupResult>& results, const std::string& query,
                               const std::string& want_expression) {
  for (const LookupResult& r : results) {
    if (r.term.expression == want_expression && r.matched == query && !r.trace.empty()) return true;
  }
  return false;
}

void expect_lemma(Lookup& lk, const std::string& query, const std::string& want, const char* what,
                  size_t scan_length = 32) {
  const std::vector<LookupResult> results = lk.lookup(query, 32, scan_length);
  if (!has_whole_deinflected_hit(results, query, want)) {
    fail(std::string(what) + ": lookup(\"" + query + "\") did not deinflect to \"" + want + "\"; got " +
         dump(results));
  }
}

void expect_lemma_trace(Lookup& lk, const std::string& query, const std::string& want,
                        const std::string& want_trace_name, const char* what, size_t scan_length = 32) {
  const std::vector<LookupResult> results = lk.lookup(query, 32, scan_length);
  for (const LookupResult& r : results) {
    if (r.term.expression == want && r.matched == query && !r.trace.empty() &&
        r.trace.front().name == want_trace_name) {
      return;
    }
  }
  fail(std::string(what) + ": lookup(\"" + query + "\") expected \"" + want + "\" via /" + want_trace_name +
       "; got " + dump(results));
}

void expect_lemma_matched(Lookup& lk, const std::string& query, const std::string& matched, const std::string& want,
                          const char* what, size_t scan_length = 32) {
  const std::vector<LookupResult> results = lk.lookup(query, 32, scan_length);
  if (!has_whole_deinflected_hit(results, matched, want)) {
    fail(std::string(what) + ": lookup(\"" + query + "\") did not deinflect \"" + matched + "\" to \"" + want +
         "\"; got " + dump(results));
  }
}

void expect_hit(Lookup& lk, const std::string& query, const std::string& want, const char* what,
                size_t scan_length = 32) {
  const std::vector<LookupResult> results = lk.lookup(query, 32, scan_length);
  for (const LookupResult& r : results) {
    if (r.term.expression == want && r.matched == query) return;
  }
  fail(std::string(what) + ": lookup(\"" + query + "\") did not match \"" + want + "\"; got " + dump(results));
}

void expect_hit_matched(Lookup& lk, const std::string& query, const std::string& matched, const std::string& want,
                        const char* what, size_t scan_length = 32) {
  const std::vector<LookupResult> results = lk.lookup(query, 32, scan_length);
  for (const LookupResult& r : results) {
    if (r.term.expression == want && r.matched == matched) return;
  }
  fail(std::string(what) + ": lookup(\"" + query + "\") did not match \"" + matched + "\" -> \"" + want +
       "\"; got " + dump(results));
}

void expect_first_hit(Lookup& lk, const std::string& query, const std::string& want_first, const char* what,
                      size_t scan_length = 32) {
  const std::vector<LookupResult> results = lk.lookup(query, 32, scan_length);
  if (results.empty() || results.front().term.expression != want_first) {
    fail(std::string(what) + ": lookup(\"" + query + "\") expected first hit \"" + want_first + "\"; got " +
         dump(results));
  }
}

void expect_no_hit(Lookup& lk, const std::string& query, const std::string& forbidden, const char* what,
                   size_t scan_length = 32) {
  const std::vector<LookupResult> results = lk.lookup(query, 32, scan_length);
  for (const LookupResult& r : results) {
    if (r.term.expression == forbidden) {
      fail(std::string(what) + ": lookup(\"" + query + "\") must NOT hit \"" + forbidden + "\"; got " +
           dump(results));
      return;
    }
  }
}

void expect_no_matched(Lookup& lk, const std::string& query, const std::string& forbidden_matched, const char* what,
                       size_t scan_length = 32) {
  const std::vector<LookupResult> results = lk.lookup(query, 32, scan_length);
  for (const LookupResult& r : results) {
    if (r.matched == forbidden_matched) {
      fail(std::string(what) + ": lookup(\"" + query + "\") must NOT match \"" + forbidden_matched + "\"; got " +
           dump(results));
      return;
    }
  }
}

std::string build_yomitan_hi_dict(const std::string& base_dir) {
  const std::string out_dir = base_dir + "/hi_yomitan_out";

  const std::string index_json = R"({
    "title": "TestHiYomitan",
    "format": 3,
    "revision": "1",
    "sourceLanguage": "hin",
    "targetLanguage": "en"
  })";

  // [expression, reading, defTags, rules, score, glossary, seq, termTags]
  const std::string bank_json = R"([
    ["किताब", "", "n", "n", 10, ["book"], 1, ""],
    ["लड़का", "", "n", "n", 10, ["boy"], 2, ""],
    ["महिला", "", "n", "n", 10, ["woman"], 3, ""],
    ["लड़की", "", "n", "n", 10, ["girl"], 4, ""],
    ["दवाई", "", "n", "n", 10, ["medicine"], 5, ""],
    ["बहू", "", "n", "n", 10, ["daughter-in-law"], 6, ""],
    ["जाति", "", "n", "n", 10, ["caste/species"], 7, ""],
    ["चिड़िया", "", "n", "n", 10, ["bird"], 8, ""],
    ["रुपया", "", "n", "n", 10, ["rupee"], 9, ""],
    ["कुआँ", "", "n", "n", 10, ["well"], 10, ""],
    ["घर", "", "n", "n", 10, ["house"], 11, ""],
    ["हिंदू", "", "n", "n", 10, ["Hindu"], 12, ""],
    ["भाई", "", "n", "n", 10, ["brother"], 13, ""],
    ["दोस्त", "", "n", "n", 10, ["friend"], 14, ""],
    ["बच्चा", "", "n", "n", 10, ["child"], 15, ""],
    ["अच्छा", "", "adj", "adj", 10, ["good"], 16, ""],
    ["नया", "", "adj", "adj", 10, ["new"], 17, ""],
    ["बायाँ", "", "adj", "adj", 10, ["left"], 18, ""],
    ["पाँचवाँ", "", "adj", "adj", 10, ["fifth"], 19, ""],
    ["पढ़ना", "", "v", "v", 10, ["to read"], 20, ""],
    ["पढ़ाना", "", "v", "v", 10, ["to teach"], 21, ""],
    ["देखना", "", "v", "v", 10, ["to see"], 22, ""],
    ["खाना", "", "v", "v", 10, ["to eat"], 23, ""],
    ["पीना", "", "v", "v", 10, ["to drink"], 24, ""],
    ["छूना", "", "v", "v", 10, ["to touch"], 25, ""],
    ["सोना", "", "v", "v", 10, ["to sleep"], 26, ""],
    ["आना", "", "v", "v", 10, ["to come"], 27, ""],
    ["जाना", "", "v", "v", 10, ["to go"], 28, ""],
    ["करना", "", "v", "v", 10, ["to do"], 29, ""],
    ["देना", "", "v", "v", 10, ["to give"], 30, ""],
    ["लेना", "", "v", "v", 10, ["to take"], 31, ""],
    ["होना", "", "v", "v", 10, ["to be"], 32, ""],
    ["रहना", "", "v", "v", 10, ["to stay"], 33, ""],
    ["चाहना", "", "v", "v", 10, ["to want"], 34, ""],
    ["शुरू करना", "", "v", "v", 20, ["to begin"], 35, ""],
    ["ध्यान देना", "", "v", "v", 20, ["to pay attention"], 36, ""],
    ["भाग लेना", "", "v", "v", 20, ["to participate"], 37, ""],
    ["तैयार होना", "", "v", "v", 20, ["to get ready"], 38, ""],
    ["खो जाना", "", "v", "v", 20, ["to get lost"], 39, ""],
    ["याद आना", "", "v", "v", 20, ["to come to mind"], 40, ""],
    ["इंतज़ार करना", "", "v", "v", 20, ["to wait"], 41, ""],
    ["ज़िंदगी", "", "n", "n", 10, ["life"], 42, ""],
    ["बाज़ार", "", "n", "n", 10, ["market"], 43, ""],
    ["रोज़", "", "adv", "adv", 10, ["daily; every day"], 44, ""],
    ["फ़िल्म", "", "n", "n", 10, ["film; movie"], 45, ""],
    ["फ़र्क़", "", "n", "n", 10, ["difference"], 46, ""],
    ["काग़ज़", "", "n", "n", 10, ["paper"], 47, ""],
    ["सज़ा", "", "n", "n", 10, ["punishment"], 48, ""],
    ["सजा", "", "adj", "adj", 10, ["decorated"], 49, ""],
    ["खेल", "", "n", "n", 10, ["game; sport"], 50, ""],
    ["खेलना", "", "v", "v", 10, ["to play"], 51, ""],
    ["काम", "", "n", "n", 10, ["work"], 52, ""],
    ["कामना", "", "n", "n", 10, ["wish; desire"], 53, ""],
    ["मन", "", "n", "n", 10, ["mind; heart"], 54, ""],
    ["मनना", "", "v", "v", 10, ["to be appeased"], 55, ""],
    ["गाँव", "", "n", "n", 10, ["village"], 56, ""],
    ["आँख", "", "n", "n", 10, ["eye"], 57, ""],
    ["आँसू", "", "n", "n", 10, ["tear"], 58, ""],
    ["हँसना", "", "v", "v", 10, ["to laugh"], 59, ""],
    ["पहुँचना", "", "v", "v", 10, ["to reach"], 60, ""],
    ["जीना", "", "v", "v", 10, ["to live"], 61, ""]
  ])";

  const std::string zip_path =
      fushi_test::write_zip("hi_yomitan", {{"index.json", index_json}, {"term_bank_1.json", bank_json}});
  const ImportResult r = dictionary_importer::import(zip_path, out_dir);
  if (!r.success) {
    fail("import TestHiYomitan failed: " + (r.errors.empty() ? "unknown" : r.errors.front()));
    return {};
  }
  return out_dir + "/" + r.title;
}

std::string build_simple_hi_dict(const std::string& base_dir) {
  const std::string out_dir = base_dir + "/hi_simple_out";
  // 含正字法变体词条与高频虚词噪声诱饵
  const std::vector<SimpleEntry> entries = {
      {"हिंदी", "Hindi (anusvara)"},
      {"सम्बन्ध", "relation (half-nasal)"},
      {"कम्पनी", "company (half-nasal)"},
      {"जरूरत", "need (no nukta)"},
      {"किताब", "book"},
      {"کتاب", "book (Persian)"},  // 波斯语 ZWNJ 旧行为（C 段）
      {"गाँव", "village (chandrabindu)"},
      {"आँख", "eye (chandrabindu)"},
      {"हँसना", "to laugh (chandrabindu)"},
      {"पहुँचना", "to reach (chandrabindu)"},
      {"महिलाएँ", "women (chandrabindu)"},
      {"ज़िंदगी", "life (nukta)"},
      {"बाज़ार", "market (nukta)"},
      {"पढ़ना", "to read"},
      {"रहना", "to stay"},
      {"करना", "to do"},
      {"होना", "to be"},
      {"शुरू करना", "to begin"},
      {"खेल", "game"},
      {"खेलना", "to play"},
      {"काम", "work"},
      {"कामना", "desire (decoy)"},
      {"ना", "no/not (decoy)"},
      {"कोना", "corner (decoy)"},
      {"मना", "forbidden (decoy)"},
      {"काना", "one-eyed (decoy)"},
      {"थाना", "police station (decoy)"},
      {"हीना", "henna (decoy)"},
      {"सना", "praise (decoy)"},
      {"माँ", "mother (decoy)"},
      {"सा", "like (decoy)"},
      {"का", "of (decoy)"},
      {"या", "or (decoy)"},
      {"क्या", "what (decoy)"},
      {"तना", "trunk (decoy)"},
      {"जना", "person (decoy)"},
      {"कना", "decoy"},
  };
  const ImportResult r = dictionary_importer::write_simple_dict("TestHiSimple", entries, out_dir);
  if (!r.success) {
    fail("write_simple_dict TestHiSimple failed");
    return {};
  }
  return out_dir + "/" + r.title;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 2) {
    std::fprintf(stderr, "usage: %s <hi.json> [other transforms...]\n", argv[0]);
    return 2;
  }

  Deinflector d;
  for (int i = 1; i < argc; ++i) {
    const std::string json = read_file(argv[i]);
    if (json.empty()) {
      fail(std::string("cannot read ") + argv[i]);
      return 1;
    }
    d.load_transforms_json(json);
  }
  if (d.language_id("hi") < 0) {
    fail("hi.json failed to register language 'hi'");
    return 1;
  }

  const std::string tmp = fushi_test::temp_dir() + "/fushi_hi_inflection_test";
  std::filesystem::remove_all(tmp);
  std::filesystem::create_directories(tmp);

  const std::string yomitan_dir = build_yomitan_hi_dict(tmp);
  const std::string simple_dir = build_simple_hi_dict(tmp);
  if (yomitan_dir.empty() || simple_dir.empty()) return 1;

  // ---- A) POS-tagged Yomitan dictionary (tagged "hin" → normalized "hi") ----
  {
    DictionaryQuery q;
    q.add_term_dict(yomitan_dir, "hin");
    Lookup lk(q, d);

    // 1. Nouns: direct plural, oblique/plural, oblique plural, vocative plural
    expect_lemma(lk, "किताबें", "किताब", "A-noun-pl-cons");
    expect_lemma(lk, "महिलाएँ", "महिला", "A-noun-pl-aa-chandra");
    expect_lemma(lk, "महिलाएं", "महिला", "A-noun-pl-aa-anusvara");
    expect_lemma(lk, "लड़कियाँ", "लड़की", "A-noun-pl-ii");
    expect_lemma(lk, "दवाइयाँ", "दवाई", "A-noun-pl-vowel-ii");
    expect_lemma(lk, "बहुएँ", "बहू", "A-noun-pl-uu");
    expect_lemma(lk, "जातियाँ", "जाति", "A-noun-pl-short-i");
    expect_lemma(lk, "चिड़ियाँ", "चिड़िया", "A-noun-pl-iya");
    expect_lemma_trace(lk, "लड़के", "लड़का", "oblique / plural", "A-noun-obl-sg-pl-aa-pos-isolated");
    expect_lemma(lk, "रुपये", "रुपया", "A-noun-obl-pl-ya-ye");
    expect_lemma(lk, "रुपए", "रुपया", "A-noun-obl-pl-ya-e");
    expect_lemma(lk, "कुएँ", "कुआँ", "A-noun-obl-pl-aan");
    expect_lemma(lk, "घरों", "घर", "A-noun-obl-pl-cons");
    expect_lemma(lk, "लड़कों", "लड़का", "A-noun-obl-pl-aa");
    expect_lemma(lk, "महिलाओं", "महिला", "A-noun-obl-pl-fem-aa");
    expect_lemma(lk, "हिंदुओं", "हिंदू", "A-noun-obl-pl-uu");
    expect_lemma(lk, "लड़कियों", "लड़की", "A-noun-obl-pl-ii");
    expect_lemma(lk, "जातियों", "जाति", "A-noun-obl-pl-short-i");
    expect_lemma(lk, "चिड़ियों", "चिड़िया", "A-noun-obl-pl-iya");
    expect_lemma(lk, "भाइयों", "भाई", "A-noun-obl-pl-vowel-ii");
    expect_lemma(lk, "रुपयों", "रुपया", "A-noun-obl-pl-ya");
    expect_lemma(lk, "दोस्तो", "दोस्त", "A-noun-voc-pl-cons");
    expect_lemma(lk, "बच्चो", "बच्चा", "A-noun-voc-pl-aa");
    expect_lemma(lk, "महिलाओ", "महिला", "A-noun-voc-pl-fem-aa");
    expect_lemma(lk, "लड़कियो", "लड़की", "A-noun-voc-pl-ii");
    expect_lemma(lk, "भाइयो", "भाई", "A-noun-voc-pl-vowel-ii");

    // 2. Adjectives
    expect_lemma_trace(lk, "अच्छे", "अच्छा", "adjective inflection", "A-adj-m-pl-obl");
    expect_lemma(lk, "अच्छी", "अच्छा", "A-adj-f");
    expect_lemma(lk, "नए", "नया", "A-adj-ya-e");
    expect_lemma(lk, "नये", "नया", "A-adj-ya-ye");
    expect_lemma(lk, "नई", "नया", "A-adj-ya-ii");
    expect_lemma(lk, "बाएँ", "बायाँ", "A-adj-yaan-e");
    expect_lemma(lk, "पाँचवें", "पाँचवाँ", "A-adj-aan-e");

    // 3. Regular verbs
    expect_lemma(lk, "पढ़ने", "पढ़ना", "A-verb-infl-inf-ne");
    expect_lemma(lk, "पढ़नी", "पढ़ना", "A-verb-infl-inf-ni");
    expect_lemma(lk, "पढ़ता", "पढ़ना", "A-verb-hab-m");
    expect_lemma(lk, "पढ़ती", "पढ़ना", "A-verb-hab-f");
    expect_lemma(lk, "पढ़ा", "पढ़ना", "A-verb-perf-m");
    expect_lemma(lk, "पढ़ी", "पढ़ना", "A-verb-perf-f");
    expect_lemma(lk, "आया", "आना", "A-verb-perf-vowel-m");
    expect_lemma(lk, "आई", "आना", "A-verb-perf-vowel-f");
    expect_lemma(lk, "पिया", "पीना", "A-verb-perf-iina");
    expect_lemma(lk, "छुआ", "छूना", "A-verb-perf-uuna");
    expect_lemma_matched(lk, "पढ़ रहा है", "पढ़ रहा", "पढ़ना", "A-verb-prog");
    expect_lemma(lk, "पढ़ूँगा", "पढ़ना", "A-verb-fut-1sg-chandra");
    expect_lemma(lk, "पढ़ेगा", "पढ़ना", "A-verb-fut-3sg");
    expect_lemma(lk, "आएँगे", "आना", "A-verb-fut-vowel-pl");
    expect_lemma(lk, "पढ़ें", "पढ़ना", "A-verb-subj-pl");
    expect_lemma(lk, "पढ़ूँ", "पढ़ना", "A-verb-subj-1sg");
    expect_lemma(lk, "पढ़ो", "पढ़ना", "A-verb-imp");
    expect_lemma(lk, "आओ", "आना", "A-verb-imp-vowel");
    expect_lemma(lk, "पढ़िए", "पढ़ना", "A-verb-polite-imp");
    expect_lemma(lk, "आइए", "आना", "A-verb-polite-imp-vowel");
    expect_lemma(lk, "पढ़कर", "पढ़ना", "A-verb-conj-part-nospace");
    expect_lemma(lk, "पढ़के", "पढ़ना", "A-verb-conj-part-ke-nospace");
    // 空格分隔的 पढ़ कर 由 bare verb stem 在首词 पढ़ 上命中 पढ़ना（不劫持 <noun> कर / <noun> के）
    expect_lemma_matched(lk, "पढ़ कर", "पढ़", "पढ़ना", "A-verb-conj-part-space-via-stem");
    expect_lemma(lk, "पढ़", "पढ़ना", "A-verb-stem-nukta");
    expect_lemma(lk, "देख", "देखना", "A-verb-stem-cons");
    expect_lemma(lk, "खा", "खाना", "A-verb-stem-aa");
    expect_lemma(lk, "पी", "पीना", "A-verb-stem-ii");
    expect_lemma(lk, "सो", "सोना", "A-verb-stem-oo");
    // -ीना / -ूना 补充屈折（future / subjunctive / polite imperative）
    expect_lemma(lk, "पियेंगे", "पीना", "A-verb-iina-fut-pl");
    expect_lemma(lk, "पियेंगी", "पीना", "A-verb-iina-fut-pl-f");
    expect_lemma(lk, "पियें", "पीना", "A-verb-iina-subj-pl");
    expect_lemma(lk, "जियेंगे", "जीना", "A-verb-iina-jiina-fut-pl");
    expect_lemma(lk, "छुइए", "छूना", "A-verb-uuna-pol-imp");
    expect_lemma(lk, "छुइयेगा", "छूना", "A-verb-uuna-pol-imp-ga");
    expect_lemma(lk, "छुयेगा", "छूना", "A-verb-uuna-fut-ya");
    expect_lemma(lk, "छुयें", "छूना", "A-verb-uuna-subj-ya");

    // 4. Irregular verbs + polite imperative of होना（होइए 走规则屈折，不阻断复合动词）
    expect_lemma(lk, "गया", "जाना", "A-irreg-jaana-m");
    expect_lemma(lk, "गई", "जाना", "A-irreg-jaana-f");
    expect_lemma(lk, "किया", "करना", "A-irreg-karna-m");
    expect_lemma(lk, "कीजिए", "करना", "A-irreg-karna-pol");
    expect_lemma(lk, "दिया", "देना", "A-irreg-dena-m");
    expect_lemma(lk, "दूँगा", "देना", "A-irreg-dena-fut");
    expect_lemma(lk, "लिया", "लेना", "A-irreg-lena-m");
    expect_lemma(lk, "लेगा", "लेना", "A-irreg-lena-fut");
    expect_lemma(lk, "हुआ", "होना", "A-irreg-hona-perf");
    expect_lemma(lk, "था", "होना", "A-irreg-hona-past");
    expect_lemma(lk, "हैं", "होना", "A-irreg-hona-pres");
    expect_lemma(lk, "होइए", "होना", "A-hona-regular-pol-imp");
    expect_lemma(lk, "हूजिये", "होना", "A-irreg-hona-huujiye");
    expect_lemma(lk, "हूजिएगा", "होना", "A-irreg-hona-huujiega");
    expect_lemma(lk, "हूजियेगा", "होना", "A-irreg-hona-huujiyega");
    expect_lemma(lk, "चाहिए", "चाहना", "A-irreg-chaahna");

    // 5. Conjunct / light verbs (multi-word scan + suffix/conjunct deinflection)
    expect_lemma(lk, "शुरू किया", "शुरू करना", "A-conj-shuru-kiya");
    expect_lemma(lk, "शुरू की", "शुरू करना", "A-conj-shuru-kii");
    expect_lemma(lk, "शुरू करता", "शुरू करना", "A-conj-shuru-karta");
    expect_lemma_matched(lk, "शुरू कर रहा है", "शुरू कर रहा", "शुरू करना", "A-conj-shuru-prog");
    expect_lemma(lk, "शुरू कर", "शुरू करना", "A-conj-shuru-stem");
    expect_lemma(lk, "ध्यान दिया", "ध्यान देना", "A-conj-dhyaan-diya");
    expect_lemma(lk, "भाग लिया", "भाग लेना", "A-conj-bhaag-liya");
    expect_lemma(lk, "तैयार हुआ", "तैयार होना", "A-conj-taiyaar-hua");
    expect_lemma(lk, "तैयार होइए", "तैयार होना", "A-conj-taiyaar-hoiye");
    expect_lemma(lk, "तैयार हूजिए", "तैयार होना", "A-conj-taiyaar-huujie");
    expect_lemma(lk, "तैयार हूजियेगा", "तैयार होना", "A-conj-taiyaar-huujiyega");
    expect_lemma(lk, "खो गया", "खो जाना", "A-conj-kho-gaya");
    expect_lemma(lk, "याद आया", "याद आना", "A-conj-yaad-aaya");
    expect_lemma(lk, "याद आ", "याद आना", "A-conj-yaad-aa");
    // 超过 16 码点的复合动词需要 scan_length = 32 才能完整扫到
    expect_lemma_matched(lk, "इंतज़ार कर रहा है", "इंतज़ार कर रहा", "इंतज़ार करना",
                         "A-conj-long-scan32", /*scan_length=*/32);

    // 5b. 负向最长匹配护栏：<noun> के / <noun> कर 不得盖过精确名词词条
    expect_first_hit(lk, "खेल के मैदान", "खेल", "A-longest-match-khel-ke-maidaan");
    expect_no_matched(lk, "खेल के मैदान", "खेल के", "A-no-matched-khel-ke");
    expect_first_hit(lk, "काम के लिए", "काम", "A-longest-match-kaam-ke-liye");
    expect_no_matched(lk, "काम के लिए", "काम के", "A-no-matched-kaam-ke");
    expect_first_hit(lk, "काम कर रहा है", "काम", "A-longest-match-kaam-kar-rahaa");
    expect_no_hit(lk, "काम कर रहा है", "कामना", "A-no-kaam-kar-to-kaamnaa");
    expect_no_matched(lk, "काम कर रहा है", "काम कर", "A-no-matched-kaam-kar");
    expect_first_hit(lk, "मन कर रहा है", "मन", "A-longest-match-man-kar-rahaa");
    expect_no_matched(lk, "मन कर रहा है", "मन कर", "A-no-matched-man-kar");

    // 5c. 顶线上方元音护栏闭环：anusvara 写法查 chandrabindu 屈折词（गांवों / आंखें / हंसेंगे / पहुंचेंगे）
    expect_lemma(lk, "गांवों", "गाँव", "A-chandra-inflected-gaavon");
    expect_lemma(lk, "आंखें", "आँख", "A-chandra-inflected-aankhen");
    expect_lemma(lk, "आंखों", "आँख", "A-chandra-inflected-aankhon");
    expect_lemma(lk, "आंसुओं", "आँसू", "A-chandra-inflected-aansuon");
    expect_lemma(lk, "हंसेंगे", "हँसना", "A-chandra-inflected-hansenge");
    expect_lemma(lk, "पहुंचेंगे", "पहुँचना", "A-chandra-inflected-pahunchenge");

    // 6. 双向 nukta 查词：带 nukta 与省略 nukta 查询都能命中带 nukta 词头（含句中扫描与词形还原）
    expect_hit_matched(lk, "ज़िंदगी में", "ज़िंदगी", "ज़िंदगी", "A-nukta-exact-zindagi");
    expect_hit_matched(lk, "जिंदगी में", "जिंदगी", "ज़िंदगी", "A-nukta-missing-zindagi");
    expect_hit_matched(lk, "जिन्दगी में", "जिन्दगी", "ज़िंदगी", "A-nukta-missing-plus-half-nasal-zindagi");
    expect_hit_matched(lk, "बाज़ार गया", "बाज़ार", "बाज़ार", "A-nukta-exact-bazaar");
    expect_hit_matched(lk, "बाजार गया", "बाजार", "बाज़ार", "A-nukta-missing-bazaar");
    expect_hit(lk, "रोज़", "रोज़", "A-nukta-exact-roz");
    expect_hit(lk, "रोज", "रोज़", "A-nukta-missing-roz");
    expect_hit(lk, "फ़िल्म", "फ़िल्म", "A-nukta-exact-film");
    expect_hit(lk, "फिल्म", "फ़िल्म", "A-nukta-missing-film");
    expect_hit(lk, "फ़र्क़", "फ़र्क़", "A-nukta-exact-fark");
    expect_hit(lk, "फर्क", "फ़र्क़", "A-nukta-missing-double-fark");
    expect_hit(lk, "काग़ज़", "काग़ज़", "A-nukta-exact-kagaz");
    expect_hit(lk, "कागज", "काग़ज़", "A-nukta-missing-double-kagaz");
    // 省略 nukta 的屈折形：先补 nukta 再走 hi.json 词形还原命中原形词头
    expect_lemma(lk, "बाजारों", "बाज़ार", "A-nukta-missing-inflected-bazaaron");
    expect_lemma(lk, "फिल्मों", "फ़िल्म", "A-nukta-missing-inflected-filmon");
    expect_lemma(lk, "कागजों", "काग़ज़", "A-nukta-missing-inflected-kagazon");
    expect_lemma_trace(lk, "लडके", "लड़का", "oblique / plural", "A-nukta-missing-inflected-ladke");
    expect_lemma(lk, "पढता", "पढ़ना", "A-nukta-missing-inflected-padhta");
    expect_lemma(lk, "पढ", "पढ़ना", "A-nukta-missing-stem-padh");
    expect_lemma_matched(lk, "इंतजार कर रहा है", "इंतजार कर रहा", "इंतज़ार करना",
                         "A-nukta-missing-conj-intazar", /*scan_length=*/32);
    // 原文精确命中优先（steps = 0 永远压过补/去 nukta 变体）
    expect_first_hit(lk, "सज़ा", "सज़ा", "A-nukta-priority-exact-saza-nukta");
    expect_first_hit(lk, "सजा", "सजा", "A-nukta-priority-exact-saza-plain");
  }

  // ---- B) POS-less simple dict: orthography variants & negative noise guards ----
  {
    DictionaryQuery q;
    q.add_term_dict(simple_dir, "hi");
    Lookup lk(q, d);

    // Orthography variants
    expect_hit(lk, "हिन्दी", "हिंदी", "B-ortho-half-nasal-to-anusvara");
    expect_hit(lk, "हिन\xE0\xA5\x8D\xE2\x80\x8C" "दी", "हिंदी", "B-ortho-zwnj-plus-nasal");
    expect_hit(lk, "संबंध", "सम्बन्ध", "B-ortho-anusvara-to-half-nasal");
    expect_hit(lk, "ज़रूरत", "जरूरत", "B-ortho-nukta-strip");
    expect_hit(lk, "क़िताब", "किताब", "B-ortho-nukta-strip-q");
    expect_hit(lk, "गांव", "गाँव", "B-ortho-anusvara-to-chandra");
    expect_hit(lk, "महिलाएं", "महिलाएँ", "B-ortho-mahilaaen-to-chandra");
    expect_lemma(lk, "गांवों", "गाँव", "B-simple-chandra-gaavon");
    expect_lemma(lk, "आंखें", "आँख", "B-simple-chandra-aankhen");
    expect_lemma(lk, "हंसेंगे", "हँसना", "B-simple-chandra-hansenge");
    expect_lemma(lk, "पहुंचेंगे", "पहुँचना", "B-simple-chandra-pahunchenge");
    // Conjunct + deinflection on POS-less dict
    expect_lemma(lk, "शुरू किया", "शुरू करना", "B-simple-conj-shuru-kiya");
    // Standalone रहा → रहना (not hijacked by progressive " रहा")
    expect_lemma(lk, "रहा", "रहना", "B-standalone-rahaa-to-rahnaa");
    // Standalone कर → करना (not empty-stem ना)
    expect_lemma(lk, "कर", "करना", "B-standalone-kar-to-karnaa");
    // Longest-match negative guards on POS-less dict
    expect_first_hit(lk, "खेल के मैदान", "खेल", "B-longest-match-khel-ke");
    expect_no_matched(lk, "खेल के मैदान", "खेल के", "B-no-matched-khel-ke");
    expect_first_hit(lk, "काम के लिए", "काम", "B-longest-match-kaam-ke");
    expect_no_matched(lk, "काम के लिए", "काम के", "B-no-matched-kaam-ke");
    expect_first_hit(lk, "काम कर रहा है", "काम", "B-longest-match-kaam-kar");
    expect_no_matched(lk, "काम कर रहा है", "काम कर", "B-no-matched-kaam-kar");

    // Negative noise guards on POS-less dict (Top-50 Hindi function words must NOT hit decoys)
    expect_no_hit(lk, "कर", "ना", "B-no-empty-stem-kar");
    expect_no_hit(lk, "के", "ना", "B-no-empty-stem-ke");
    expect_no_hit(lk, "के", "का", "B-no-ke-to-kaa");
    expect_no_hit(lk, "के", "कना", "B-no-ke-to-kanaa");
    expect_no_hit(lk, "की", "का", "B-no-kii-to-kaa");
    expect_no_hit(lk, "की", "कना", "B-no-kii-to-kanaa");
    expect_no_hit(lk, "ने", "ना", "B-no-empty-stem-ne");
    expect_no_hit(lk, "को", "कोना", "B-no-ko-to-konaa");
    expect_no_hit(lk, "को", "का", "B-no-ko-to-kaa");
    expect_no_hit(lk, "को", "कना", "B-no-ko-to-kanaa");
    expect_no_hit(lk, "में", "मना", "B-no-men-to-manaa");
    expect_no_hit(lk, "में", "माँ", "B-no-men-to-maan");
    expect_no_hit(lk, "का", "काना", "B-no-kaa-to-kaanaa");
    expect_no_hit(lk, "का", "कना", "B-no-kaa-to-kanaa");
    expect_no_hit(lk, "था", "थाना", "B-no-thaa-to-thaanaa");
    expect_no_hit(lk, "ही", "हीना", "B-no-hii-to-hiinaa");
    expect_no_hit(lk, "से", "सना", "B-no-se-to-sanaa");
    expect_no_hit(lk, "से", "सा", "B-no-se-to-saa");
    expect_no_hit(lk, "ये", "या", "B-no-ye-to-yaa");
    expect_no_hit(lk, "क्यों", "क्या", "B-no-kyon-to-kyaa");
    expect_no_hit(lk, "तो", "तना", "B-no-to-to-tanaa");
    expect_no_hit(lk, "जो", "जना", "B-no-jo-to-janaa");
    expect_no_hit(lk, "कोई", "कोना", "B-no-koii-to-konaa");
    expect_no_hit(lk, "शुरू कर", "ना", "B-no-shuru-kar-to-naa");

    // ---- C) tokenize_corpus (tokenize.cpp:264): Devanagari ZWJ / ZWNJ / nukta ----
    // 1. 未知天城文词含 ZWJ / ZWNJ / nukta 时整词跳过，不从词中切出后半截已知词 "किताब"。
    {
      const std::string text_zwj = "अ\xE2\x80\x8Dकिताब किताब";
      const auto toks = tokenize_corpus(lk, text_zwj, 32, nullptr);
      if (toks.size() != 1 || toks[0].lemma != "किताब" || toks[0].start != 8 || toks[0].length != 5) {
        fail("C-tokenize-skip-unknown-zwj: unexpected token count=" + std::to_string(toks.size()));
      }
    }
    {
      const std::string text_zwnj = "अ\xE2\x80\x8Cकिताब किताब";
      const auto toks = tokenize_corpus(lk, text_zwnj, 32, nullptr);
      if (toks.size() != 1 || toks[0].lemma != "किताब" || toks[0].start != 8 || toks[0].length != 5) {
        fail("C-tokenize-skip-unknown-zwnj: unexpected token count=" + std::to_string(toks.size()));
      }
    }
    {
      const std::string text_nukta = "अज़किताब किताब";
      const auto toks = tokenize_corpus(lk, text_nukta, 32, nullptr);
      if (toks.size() != 1 || toks[0].lemma != "किताब" || toks[0].start != 9 || toks[0].length != 5) {
        fail("C-tokenize-skip-unknown-nukta: unexpected token count=" + std::to_string(toks.size()));
      }
    }
    // 2. 含 ZWNJ / ZWJ / 省 nukta 屈折 / 带 nukta 的已知词在语料分词中正确还原且按 danda 切止。
    {
      const std::string text_known = "हिन्\xE2\x80\x8C" "दी कम्\xE2\x80\x8Dपनी बाजारों ज़िंदगी।";
      const auto toks = tokenize_corpus(lk, text_known, 32, nullptr);
      const bool ok = toks.size() == 4 &&
                      toks[0].lemma == "हिंदी" && toks[0].start == 0 && toks[0].length == 7 &&
                      toks[1].lemma == "कम्पनी" && toks[1].start == 8 && toks[1].length == 7 &&
                      toks[2].lemma == "बाज़ार" && toks[2].start == 16 && toks[2].length == 7 &&
                      toks[3].lemma == "ज़िंदगी" && toks[3].start == 24 && toks[3].length == 7;
      if (!ok) {
        std::string got;
        for (const auto& t : toks) {
          got += "[" + std::to_string(t.start) + "+" + std::to_string(t.length) + " " + t.lemma + "] ";
        }
        fail("C-tokenize-known-zwj-zwnj-nukta: got " + got);
      }
    }
    // 3. ZWNJ 只在紧邻天城文字母时算词内：波斯语半空格后面的词缀不挡住词干，未知波斯语词
    //    也只跳到半空格为止。
    {
      const std::string fa_word = "کتاب\xE2\x80\x8C" "ها";
      expect_hit_matched(lk, fa_word, "کتاب", "کتاب", "C-fa-zwnj-stem-lookup");
      const auto known = tokenize_corpus(lk, fa_word, 32, nullptr);
      if (known.size() != 1 || known[0].lemma != "کتاب" || known[0].start != 0 || known[0].length != 4) {
        fail("C-tokenize-fa-zwnj-stem: unexpected token count=" + std::to_string(known.size()));
      }
      const auto after = tokenize_corpus(lk, "زز\xE2\x80\x8C" "کتاب", 32, nullptr);
      if (after.size() != 1 || after[0].lemma != "کتاب" || after[0].start != 3 || after[0].length != 4) {
        fail("C-tokenize-fa-zwnj-after-unknown: unexpected token count=" + std::to_string(after.size()));
      }
    }
  }

  std::filesystem::remove_all(tmp);

  if (g_fail) {
    std::fprintf(stderr, "hi_inflection_lookup_test: %d failure(s)\n", g_fail);
    return 1;
  }
  std::printf("hi_inflection_lookup_test: PASS\n");
  return 0;
}
