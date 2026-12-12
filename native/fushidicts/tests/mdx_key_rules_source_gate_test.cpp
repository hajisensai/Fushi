// 键比较规则（util/mdx_key_compare.hpp 的 mdx_keys.flag）只属于 MDX（BUG-6053 审查）：
//   1. 每种格式导入都在完成标记之前写下规则：StarDict / DSL / Yomitan 记「0 0」（按原键
//      精确匹配），缺这个文件只意味着本功能之前导入的存量词典；
//   2. 存量补记 ensure_mdx_key_rules 按来源门控：v2 记录（Yomitan 导入）不可能来自 MDX，
//      直接记「0 0」，不拿键序推断。
// 词条故意按 StripKey MDX 键块的顺序（删 ASCII 非字母数字、转小写后的字节序）排——从
// StripKey MDX 按原序转出来的 Yomitan 包就是这样（BUG-6053 报告里的 G6 Yomitan 试转包）。
// 不按来源门控时，推断在这本 Yomitan 上会得出 StripKey（原键形逆序对 11、strip 形 0）。

#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

#include "fushidicts/importer.hpp"
#include "fushidicts/query.hpp"
#include "import_fixture.hpp"
#include "util/mdx_key_compare.hpp"

namespace {

int failures = 0;

void check(bool ok, const std::string& what) {
  if (!ok) {
    std::fprintf(stderr, "FAIL: %s\n", what.c_str());
    ++failures;
  }
}

// StripKey 键块顺序（同形按原键字节序）。
const std::vector<std::string>& strip_ordered_keys() {
  static const std::vector<std::string> keys = {
      ", A.A.", "aax", ", B.B.", "bbx", ", C.C.", "ccx", "dog",     ", E.E.", "eex",   ", F.F.",
      "ffx",    ", G.G.", "ggx", ", H.H.", "hhx", ", J.J.", "jjx", ", K.K.", "kkx",   ", L.L.",
      "llx",    ", Ph.D.", "PhD", ", U.S.", "US",
  };
  return keys;
}

std::string json_escape(const std::string& s) {
  std::string out;
  for (const char c : s) {
    if (c == '"' || c == '\\') out += '\\';
    out += c;
  }
  return out;
}

std::string flag_text(const std::string& dir) {
  const auto rules = fushi::mdx_key_compare::read(dir);
  if (!rules) return "(missing)";
  return std::string(rules->strip_key ? "1" : "0") + " " + (rules->case_sensitive ? "1" : "0");
}

void yomitan_case(const std::string& out_dir) {
  std::string bank = "[";
  bool first = true;
  for (const std::string& key : strip_ordered_keys()) {
    if (!first) bank += ",";
    first = false;
    const std::string k = json_escape(key);
    bank += "[\"" + k + "\",\"\",\"\",\"\",0,[\"BODY-" + k + "\"],0,\"\"]";
  }
  bank += "]";
  std::string error;
  const std::string dir = fushi_test::import_fixture_dict(
      "mdx_key_rules_yomitan",
      {{"index.json", R"({"title":"KeyRulesYomitan","format":3,"revision":"1"})"}, {"term_bank_1.json", bank}},
      out_dir, error);
  check(!dir.empty(), "yomitan import: " + error);
  if (dir.empty()) return;

  check(flag_text(dir) == "0 0", "yomitan import writes 0 0, got " + flag_text(dir));

  // 存量：导入时没留 flag。补记不按键序推断，记「0 0」。
  std::filesystem::remove(fushi::fs_path(dir + "/" + std::string(fushi::mdx_key_compare::kFilename)));
  check(ensure_mdx_key_rules(dir) == 0, "legacy yomitan ensure returns 0 (not strip)");
  check(flag_text(dir) == "0 0", "legacy yomitan ensure writes 0 0, got " + flag_text(dir));
}

void dsl_case(const std::string& root, const std::string& out_dir) {
  const std::string dsl_path = root + "/key_rules.dsl";
  {
    std::ofstream dsl(fushi::fs_path(dsl_path), std::ios::binary);
    dsl << "#NAME \"KeyRulesDsl\"\n#INDEX_LANGUAGE \"English\"\n#CONTENTS_LANGUAGE \"English\"\n\n";
    for (const std::string& key : strip_ordered_keys()) dsl << key << "\n\tBODY-" << key << "\n";
  }
  const ImportResult r = dictionary_importer::import(dsl_path, out_dir);
  check(r.success, "dsl import: " + (r.errors.empty() ? std::string() : r.errors.front()));
  if (!r.success) return;
  const std::string dir = out_dir + "/" + r.title;
  check(flag_text(dir) == "0 0", "dsl import writes 0 0, got " + flag_text(dir));
  check(ensure_mdx_key_rules(dir) == 0, "dsl ensure keeps 0 (flag present, no inference)");
  check(flag_text(dir) == "0 0", "dsl flag unchanged after ensure, got " + flag_text(dir));
}

}  // namespace

int main() {
  const std::string root = fushi_test::temp_dir() + "/fushi_mdx_key_rules_gate";
  std::error_code ec;
  std::filesystem::remove_all(fushi::fs_path(root), ec);
  std::filesystem::create_directories(fushi::fs_path(root + "/out"));

  yomitan_case(root + "/out");
  dsl_case(root, root + "/out");

  std::filesystem::remove_all(fushi::fs_path(root), ec);
  if (failures != 0) {
    std::fprintf(stderr, "%d failure(s)\n", failures);
    return 1;
  }
  std::printf("mdx_key_rules_source_gate_test: OK\n");
  return 0;
}
