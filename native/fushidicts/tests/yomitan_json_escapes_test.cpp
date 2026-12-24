// BUG-6454：Yomitan 词典里的字符串可以写成 JSON 转义（Python json.dump 默认把「猫」写成
// \u732b，PHP json_encode 默认把 / 写成 \/）。以前这些字段按没解码的 JSON 原文入库：导入
// 报成功，查「猫」什么都没有。
//
// 本测试钉：
//   1) term / meta（freq、pitch、ipa）/ kanji 各 bank 的词头、读音、标签都按解码后的文字入库；
//   2) 读侧直接解析原始 JSON 的 type 1 meta 记录（存量词典）同样解码；
//   3) index.json 的标题、版本、地址解码后写回，且只转义一次；词典名是解码后的标题；
//   4) 一项里有解不出的转义（落单的代理对）不连累同一个 bank 的其它词。
//
// Usage: yomitan_json_escapes_test (no args) -> exit 0 PASS, non-zero FAIL.
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

#include "fushidicts/query.hpp"
#include "import_fixture.hpp"
#include "legacy_index_env.hpp"
#include "util/fs_utf8.hpp"

namespace {

int failures = 0;

void check(bool ok, const std::string& msg) {
  if (!ok) {
    std::fprintf(stderr, "FAIL: %s\n", msg.c_str());
    ++failures;
  }
}

void check_eq(const std::string& what, const std::string& got, const std::string& want) {
  check(got == want, what + ": got '" + got + "' want '" + want + "'");
}

constexpr const char* kIndex =
    R"({"title":"\u732b \"A\/B\"","format":3,"revision":"r\u00e9v\u00011","isUpdatable":true,)"
    R"("indexUrl":"https:\/\/e.x\/i.json?a=1\u0026b=2","downloadUrl":"https:\/\/e.x\/d.zip"})";

constexpr const char* kTerms =
    R"([["\u732b","\u306d\u3053","n\/a","v1\/x",0,["cat"],1,"t\"1"],)"
    R"(["\ud842\udf9f\u308b","","","",0,["scold"],2,""],)"
    R"(["say \"hi\"","","","",0,["greet"],3,""],)"
    R"(["and\/or","","","",0,["either"],4,""],)"
    R"(["\ud842","","","",0,["lone surrogate"],5,""],)"
    R"(["犬","いぬ","","",0,["dog"],6,""]])";

constexpr const char* kMeta =
    R"([["\u732b","freq",{"reading":"\u306d\u3053","value":7}],)"
    R"(["\u732b","freq",{"reading":"\u306d\u3053","frequency":8}],)"
    R"(["\u732b","pitch",{"reading":"\u306d\u3053","pitches":[{"position":1}]}],)"
    R"(["\u732b","\u0069pa",{"reading":"\u306d\u3053","transcriptions":[{"ipa":"ne\u031eko\u031e"}]}]])";

constexpr const char* kKanji =
    R"([["\u732b","\u30d3\u30e7\u30a6","\u306d\u3053","j\/n",["cat \"feline\""],)"
    R"({"radical":"\u72ac","strokes":"\u0031\u0031"}]])";

std::string import_dict(const std::string& out_dir, const std::string& name) {
  std::string error;
  const std::string dir = fushi_test::import_fixture_dict(name,
                                                          {{"index.json", kIndex},
                                                           {"term_bank_1.json", kTerms},
                                                           {"term_meta_bank_1.json", kMeta},
                                                           {"kanji_bank_1.json", kKanji}},
                                                          out_dir, error);
  check(!dir.empty(), name + ": " + error);
  return dir;
}

void check_queries(const std::string& label, const std::string& dir) {
  DictionaryQuery q;
  q.add_term_dict(dir);
  q.add_freq_dict(dir);
  q.add_pitch_dict(dir);
  q.add_kanji_dict(dir);

  const auto cat = q.query("猫");
  check(cat.size() == 1, label + ": 猫 must be found");
  if (cat.size() == 1) {
    const TermResult& t = cat[0];
    check_eq(label + " expression", t.expression, "猫");
    check_eq(label + " reading", t.reading, "ねこ");
    check_eq(label + " rules", t.rules, "v1/x");
    check(t.glossaries.size() == 1, label + ": one glossary");
    if (t.glossaries.size() == 1) {
      check_eq(label + " dict name", t.glossaries[0].dict_name, "猫 \"A/B\"");
      check_eq(label + " definition tags", t.glossaries[0].definition_tags, "n/a");
      check_eq(label + " term tags", t.glossaries[0].term_tags, "t\"1");
      check_eq(label + " glossary stays raw JSON", t.glossaries[0].glossary, R"(["cat"])");
    }
    // 读音对不上的 meta 会被丢掉，所以读音没解码时下面都是空的。
    check(t.frequencies.size() == 1 && t.frequencies[0].frequencies.size() == 2, label + ": both freq records");
    check(t.pitches.size() == 1 && t.pitches[0].pitches.size() == 1, label + ": pitch record");
    check(t.pitches.size() == 1 && t.pitches[0].transcriptions == std::vector<std::string>{"ne\u031eko\u031e"},
          label + ": ipa transcription");
  }
  check(q.query("ねこ").size() == 1, label + ": found by reading");
  for (const char* term : {"𠮟る", "say \"hi\"", "and/or", "犬"}) {
    check(q.query(term).size() == 1, label + ": " + term + " must be found");
  }

  const auto kanji = q.query_kanji("猫");
  check(kanji.size() == 1, label + ": kanji 猫 must be found");
  if (kanji.size() == 1) {
    check_eq(label + " onyomi", kanji[0].onyomi, "ビョウ");
    check_eq(label + " kunyomi", kanji[0].kunyomi, "ねこ");
    check_eq(label + " radical", kanji[0].radical, "犬");
    check(kanji[0].strokes == 11, label + ": strokes is " + std::to_string(kanji[0].strokes));
    check(kanji[0].meanings == std::vector<std::string>{"cat \"feline\""}, label + ": kanji meanings");
  }
}

}  // namespace

int main() {
  const std::string root = fushi_test::temp_dir() + "/fushi_yomitan_escapes";
  std::error_code ec;
  std::filesystem::remove_all(std::filesystem::path(root), ec);

  const std::string dir = import_dict(root + "/new", "yomitan_escapes_new");
  if (!dir.empty()) {
    check_queries("new", dir);
    // 词典目录名是解码后的标题（含「猫」）：UTF-8 路径必须走 fs_path。直接拿 std::string 构造
    // std::filesystem::path，在 Windows 上按 ANSI 代码页解码，解不出就抛异常、进程无声中止。
    std::ifstream in(fushi::fs_path(dir) / "index.json", std::ios::binary);
    check(in.is_open(), "index.json must be readable at " + dir);
    const std::string index((std::istreambuf_iterator<char>(in)), {});
    check_eq("written index.json", index,
             R"({"title":"猫 \"A/B\"","format":3,"revision":"rév\u00011","isUpdatable":true,)"
             R"("indexUrl":"https://e.x/i.json?a=1&b=2","downloadUrl":"https://e.x/d.zip"})");
  }
  {
    fushi_test::ScopedLegacyIndex legacy;
    const std::string legacy_dir = import_dict(root + "/legacy", "yomitan_escapes_legacy");
    if (!legacy_dir.empty()) check_queries("legacy", legacy_dir);
  }

  std::filesystem::remove_all(std::filesystem::path(root), ec);
  if (failures != 0) return 1;
  std::printf("yomitan_json_escapes_test: PASS\n");
  return 0;
}
