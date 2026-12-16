#pragma once

#include <optional>
#include <string>
#include <vector>

#include "deinflector.hpp"
#include "query.hpp"

struct LookupResult {
  std::string matched;
  std::string deinflected;
  std::vector<TransformGroup> trace;
  TermResult term;
  int preprocessor_steps;
  // 与 LookupOptions::ruby_readings 的一致度（1 吻合 / 0 无从判断 / -1 冲突），比较器用。
  int ruby_agreement = 0;
  // 经 MDX StripKey 比较命中时，词条键比查询形多出 / 少掉的标点空白字节数（0 = 不是
  // StripKey 命中，或键本身没有标点）。同匹配长度、同样不是原样命中时，比较器让它小的
  // 排前：查 Ph.D. 时 `PhD` 先于 `, Ph.D.`。
  int key_punctuation = 0;
  // StripKey 命中而大小写与查询原文不同（`Mr.` 命中 `MR`）为 1，其余 0。同匹配长度、同样
  // 不是原样命中时，比较器先让大小写一致的排前（`Mr` 先于 `MR`），再看 key_punctuation。
  int key_case_mismatch = 0;
  // 经一条**不带任何 rule 文本**的词典重定向（`[formOf, []]`，有的英语词典这样把短语挂到
  // 词头下的写法）跟随到的结果为 1，其余 0。这种跳转不往 trace 里加东西，变形链长会与
  // 原样命中打平、再按词频把单词压到短语前面（go back to the drawing board 排出
  // drawing）。比较器把它当一步变形算（BUG-6199）；带 rule 的重定向本来就多一步。
  int unlabeled_redirect = 0;
  // 结果里出现最靠前的那本词典在注册顺序（DictionaryQuery 的 term 词典序）里的下标。
  // 比较器其余各档都打平时，依次按「词头与原文的词数差」、本字段、(表记, 读音) 字典序
  // 排，排序结果是全序、与输入排列无关（BUG-6174）。注册表外的名字记 INT_MAX。
  int dictionary_rank = 0;
};

// 查询串里一段带原文振假名的基字：[start, end) 是查询串的**码点**区间，reading 是该
// 基字自带的 <rt> 读音（来源读音，不是推断）。
struct RubyReading {
  std::size_t start = 0;
  std::size_t end = 0;
  std::string reading;
};

// 上游 bc62d2b/86c6e2f：调用方可控的排序选项。默认 Auto 逐字节复刻既有比较器
//（零行为变化）；显式指定 frequency_dictionary + Ascending/Descending 时按该词典
// 排序，且发生在 max_results 截断**之前**（前端截断后自己重排是排不回被丢掉的
// 条目的——这是该选项存在的意义）。primary_reading：reading 精确匹配者排最前
//（Yomitan `?query=食べる&primary_reading=たべる` 内链语义）。
enum class LookupFrequencyOrder { Auto, Ascending, Descending, Disabled };

struct LookupOptions {
  std::optional<std::string> frequency_dictionary;
  LookupFrequencyOrder frequency_order = LookupFrequencyOrder::Auto;
  std::optional<std::string> primary_reading;
  // false：跳过截断之后的 pitch 富化与释义解压（materialize）。比较器只读 freq，
  // 两者都发生在 partial_sort + resize 之后，所以结果集合、顺序、matched / reading
  // 逐字不变；返回的 glossary 只剩压缩指针、glossary 文本为空、pitches 为空。
  // 只给只要匹配长度 / 读音的调用方（分词，见 tokenize.hpp）用。
  bool materialize = true;
  // 这次查词按中文处理时置 true：文本预处理额外产出简体 ↔ 繁體双向变体（原查询仍
  // 先试；字段名沿用历史的 simp_to_trad）。引擎本身语言无关，由调用方（Dart 的查词
  // 语言 / 启用词典里有无中文词典）判定。
  bool chinese_simp_to_trad = false;
  // 原文自带振假名（阅读器 / 歌词 / 卡片 / 网页取词时从 <ruby> 读出）。非空时同匹配
  // 长度的候选里读音与 ruby 吻合的排前、冲突的排后（截断前生效），见
  // scan/ruby_reading.hpp。空 = 比较器逐字不变。
  std::vector<RubyReading> ruby_readings;
  // 本次查词排除的词典名（与词典注册名精确匹配）。名列其中的词典在查库层整本跳过
  //（query_raw / enrich_freq / enrich_pitch）：释义、跨词典合并的 rules / score、频率、
  // 音调都不进来，重定向也不跟随，所以不进 partial_sort + resize(max_results)、不占
  // 结果名额、不影响排序——语义 = 「这次查词当作没装这本词典」。服务端常驻全部词典、
  // 按请求切换启用集合用。空 = 行为逐字不变。
  std::vector<std::string> excluded_dictionaries;
};

class Lookup {
 public:
  Lookup(DictionaryQuery& query, Deinflector& deinflector) : query_(query), deinflector_(deinflector) {};
  std::vector<LookupResult> lookup(const std::string& lookup_string, int max_results = 16, size_t scan_length = 16,
                                   const LookupOptions& options = {}) const;

 private:
  void filter_by_pos(std::vector<TermResult>& terms, const DeinflectionResult& d) const;

  DictionaryQuery& query_;
  Deinflector& deinflector_;
};