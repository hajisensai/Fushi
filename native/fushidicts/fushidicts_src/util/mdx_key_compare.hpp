#pragma once

#include <fstream>
#include <optional>
#include <string>
#include <string_view>

#include "fs_utf8.hpp"

namespace fushi::mdx_key_compare {
// MDX 头部声明的键比较规则，导入时记进词典目录的 sidecar（源 .mdx 导入后不保留，这是
// 唯一能拿到它的时机）。
//
//   StripKey="Yes"        —— MDict 比较键时忽略标点与空白：查 `Ph.D.` 能命中键
//                            `PhD` / `, Ph.D.`。这类词典的键表常常就是按去标点之后排的
//                            （G6.EJ 的 Ph.D. 只以 `, Ph.D.` / `PhD, Ph.D.` 出现）。
//   KeyCaseSensitive="No" —— 比较时不分大小写。
//
// 文件内容 `<strip 0|1> <case_sensitive 0|1>`。每种格式导入都在完成标记之前写下（MDX 取
// 头部声明；StarDict / DSL / Yomitan 记「0 0」= 按原键精确匹配），写不成导入失败。没有
// 这个文件 = 本功能之前导入的存量词典（源 .mdx 不保留，路径也没记）：查询按原键精确匹配，
// 维护流程（ensure_headword_index → ensure_mdx_key_rules，query.hpp）补记——v2 记录
// （Yomitan）直接记「0 0」，v1 记录从键序推断——下一次装载生效。比较形见
// text_processor::mdx_strip_key（只删 ASCII 非字母数字）。
inline constexpr std::string_view kFilename = "mdx_keys.flag";

struct rules {
  bool strip_key = false;
  bool case_sensitive = false;
};

inline std::optional<rules> read(const std::string& dict_dir) {
  std::ifstream in(fushi::fs_path(dict_dir + "/" + std::string(kFilename)), std::ios::binary);
  if (!in) return std::nullopt;
  int strip = -1;
  int sensitive = -1;
  in >> strip >> sensitive;
  if (!in || (strip != 0 && strip != 1) || (sensitive != 0 && sensitive != 1)) return std::nullopt;
  return rules{.strip_key = strip == 1, .case_sensitive = sensitive == 1};
}

inline bool write(const std::string& dict_dir, const rules& r) {
  std::ofstream out(fushi::fs_path(dict_dir + "/" + std::string(kFilename)), std::ios::binary | std::ios::trunc);
  if (!out) return false;
  out << (r.strip_key ? '1' : '0') << ' ' << (r.case_sensitive ? '1' : '0') << '\n';
  return static_cast<bool>(out);
}

// MDX 头部布尔属性的取值：Yes / yes / true / 1 为真（作者工具写法不一）。
inline bool header_flag(std::string_view value) {
  return value == "Yes" || value == "yes" || value == "YES" || value == "true" || value == "True" || value == "1";
}
}  // namespace fushi::mdx_key_compare
