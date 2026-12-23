#pragma once
#include <string>
#include <string_view>

// 从词典自带的检索索引生成 search_scopes.index（hash/search_scopes.hpp）。认识具体来源格式的
// 只有这一个文件：
//   · 词典根目录的 search_scopes.json（本应用的中立格式，见 parse_neutral）；
//   · MDX 媒体库里的 monokakido-search/（manifest.js + native-*.js + rows-*.js）。
// 没有这类数据的词典什么都不做。
namespace fushi::scope_sources {

inline constexpr std::string_view kNeutralFile = "search_scopes.json";

// 已有合法的 search_scopes.index 或没有来源：0；这次建好：1；来源在但读不了 / 写不了：-1。
// [neutral_json] 非空时直接用它（Yomitan 导入时 zip 里的那份）。
int ensure(const std::string& dir, std::string_view neutral_json = {});

}  // namespace fushi::scope_sources
