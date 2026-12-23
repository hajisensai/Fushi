#pragma once
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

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

// 有的 MDX 把自带的检索网页做进了词典：每个可检索的词都有一条占位记录，内容只有打开那个网页
// 的脚本（明鏡 109 万个键里有 98 万个），正文开头还有一颗打开它的按钮。那套检索由
// search_scopes.index 接管，占位与按钮都不进词典；占位对应哪些词条见 [stub_request]。
bool is_search_stub(std::string_view definition);
// 占位是某个词的检索（不是内部分页）。
bool is_search_query_stub(std::string_view definition);
void strip_search_button(std::string& definition);

// 占位记录的词，与它们各自指哪些词条：多半对应几个（あい → 愛 / 藍 / 合い…），原本靠网页列候选。
// 大辞林有近两百万个占位，所以对应关系平铺存放，不逐词开容器。
struct stub_request {
  struct link {
    uint32_t key;     // keys 的下标
    uint32_t target;  // targets 的下标
  };
  std::vector<std::string> keys;
  std::vector<std::string> targets;  // 词条键，不重复
  std::vector<link> links;           // 按 key 升序；同一个词的几条按词典的先后
};

// 导入端用：与 ensure 读同一遍来源，另填 [stubs] 的 targets / links。
int build(const std::string& dir, stub_request& stubs);

}  // namespace fushi::scope_sources
