#include "fushidicts/lookup.hpp"

#include <utf8.h>

#include <algorithm>
#include <climits>
#include <cstdlib>
#include <map>
#include <optional>
#include <ranges>
#include <set>
#include <unordered_map>

#include "scan/mixed_orthography.hpp"
#include "scan/ruby_reading.hpp"
#include "scan/word_scan.hpp"
#include "text_processor/text_processor.hpp"
#include "util/pos_required.hpp"
#include "util/redirect_glossary.hpp"

namespace {
// 上游 909c854 revert 了 4975788 的向量比较（作者自己否掉的实验：每次比较
// 分配+排序一个 vector，partial_sort 下纯浪费）；后随 bc62d2b 演化为 optional +
// 方向感知（Descending 时取该词典内最大值而非最小值）。
std::optional<int> get_freq_value_for_dict(const TermResult& term, std::string_view dictionary_name, bool descending) {
  std::optional<int> frequency;
  for (const auto& frequency_entry : term.frequencies) {
    if (frequency_entry.dict_name != dictionary_name || frequency_entry.frequencies.empty()) {
      continue;
    }

    for (const auto& candidate : frequency_entry.frequencies) {
      if (candidate.value < 0) {
        continue;
      }
      frequency = frequency.has_value() ? std::optional<int>(descending ? std::max(*frequency, candidate.value)
                                                                        : std::min(*frequency, candidate.value))
                                        : std::optional<int>(candidate.value);
    }
  }

  return frequency;
}

// Yomitan「词典自带变形」（dictionary deinflection）：term bank 里 glossary 项
// 除了文本 / structured-content，还可以是 `[formOf, [rule, ...]]`——「本词条是
// formOf 的一种形态，查它」。英语词典大量用它做短语重定向：LDOCE5++ 的
// `instead of` → `instead of somebody/something`、`brush off` →
// `brush somebody/something ↔ off`、`in fact` → `in (actual) fact`，一本 21.8 万条。
// Yomitan 的 translator（`_getDictionaryDeinflections`）把它当成一次额外的还原：
// 去查 formOf，命中的词条以原查询串的匹配长度入结果，rule 文本接在变形链后面。
//
// 只认**整条 glossary 都由这种项组成**的记录：它们没有任何可显示的释义，原样留着
// 只会在弹窗里变成被 isRedirectGlossary 滤空的卡片——这正是 BUG-2853 的症状（高亮
// 到了 `instead of`，卡片却只剩 `instead`）。与正文混排的自指标签（OALDPE10 的
// `["give up", ["Redirected from give up"]]` + 释义，BUG-2566）不动。
//
// Jitendex 的重定向词条（`怖気つく` → `怖気づく`）是同一回事的另一种写法：一张
// `data.content == "redirect-glossary"` 的「⟶ 目标词」链接卡，通常再跟一条 formOf
//（BUG-5272）。它同样整条没有释义，同样摘掉并跟随一层——效果与 HoshiDict 一致：
// 直接出目标词条。
//
// 判据（原始大小门槛 + 前置判据 + 整体解析）在 util/redirect_glossary.hpp 只写一次，
// 导入端打标与迁移扫描共用。所属词典经 sidecar 确认无重定向（dict_redirect_free）时
// 整条检测跳过：既不读帧头也不解压——冷页下这一步原本要把每个候选命中的每条
// glossary 所在页都缺页读进来，而它们大多数随后被去重 / 截断丢掉、根本不会 materialize。
bool redirect_check_needed(const GlossaryEntry& g) {
  return !g.dict_redirect_free && fushi::redirect_glossary::may_be_redirect(g.compressed_data, g.compressed_size);
}

bool matches_primary_reading(const TermResult& term, std::string_view primary_reading) {
  return term.reading == primary_reading;
}

// BUG-3212：关西方言变形跨词吞掉「ため / たび」的「た」。
//
// ja.json 的 kansai-ben -た 有一条与 Yomitan 上游逐字相同的 `うた → った`（用于
// 思うた / 言うた），于是「もらうためには」里的「もらうた」会被还原成 もらう；同一
// (expression, reading) 只保留最长匹配，结果高亮吞掉「ため」的「た」并挂上 -た /
// 关西方言标签。Yomitan 的 translator 同样按最长 transformedText 保留，上游大概率有
// 同样的问题——这里是有意偏离上游的窄修复，不改合并键、不改排序、不降方言权重。
//
// 同一 (expression, reading) 的长短两个候选竞争时，仅当下面四条**全部**成立才留短的：
//   1. 短候选无需变形即可直接命中（trace 为空）；
//   2. 长候选的变形链里有关西方言规则；
//   3. 从短候选的原文结束位置起，后续文本以保护结构开头；
//   4. 长候选的原文匹配确实越过了短候选的结束位置（即跨进了该结构）。
// 第一版保护结构只有下面六个；不保护所有「た / て」开头的词，也不凭出现「ため /
// たび」就截断。
constexpr std::string_view kKansaiBenGroup = "kansai-ben";
constexpr std::string_view kKansaiProtectedSuffixes[] = {
    "ために", "ためには", "ためにも", "ための", "たびに", "たびには",
};

bool has_kansai_rule(const std::vector<TransformGroup>& trace) {
  return std::ranges::any_of(trace, [](const TransformGroup& g) { return g.name == kKansaiBenGroup; });
}

// [window] 是本次查词的扫描窗口（lookup_string 的前 scan_length 个码点，UTF-8 字节
// 视图）；候选都是它的字节前缀（scan_candidates 保证），所以候选的原文结束位置就是
// `matched.size()` 这个**字节**偏移，不能拿还原后词条的长度去算。后缀检查只看窗口
// 内的文本：引擎结果因此只依赖前 scan_length 个码点，与 Dart 侧匹配长度缓存的键
// 覆盖范围一致（见 japanese_language.dart `_lookupMatchedLength`）。
bool protected_structure_follows(std::string_view window, std::size_t end_bytes) {
  if (end_bytes >= window.size()) return false;
  const std::string_view rest = window.substr(end_bytes);
  return std::ranges::any_of(kKansaiProtectedSuffixes,
                             [rest](std::string_view suffix) { return rest.starts_with(suffix); });
}

// 同一 (expression, reading) 的两个候选：短的原文匹配到字节 [short_end]、变形链
// [short_trace]，长的到 [long_end]、变形链 [long_trace]。四条都成立时返回 true，
// 表示应留短的。只做字符串比较，不访问词典。
bool kansai_short_match_wins(std::string_view window, std::size_t short_end,
                             const std::vector<TransformGroup>& short_trace, std::size_t long_end,
                             const std::vector<TransformGroup>& long_trace) {
  return short_trace.empty() && long_end > short_end && has_kansai_rule(long_trace) &&
         protected_structure_follows(window, short_end);
}

// 上游 hoshidicts ad0be91：还原形相对变体改写了多少个尾部码点——从两串第一个不同的
// 字节（退回到所在码点的首字节）数到变体末尾。只在尾部追加（食べ → 食べる）算 0。
// 与 TextVariant::min_rewrite / max_rewrite 比，见 text_processor.hpp。
size_t rewritten_chars(std::string_view variant, std::string_view deinflected) {
  auto it = std::ranges::mismatch(variant, deinflected).in1;
  while (it != variant.begin() && it != variant.end() && (static_cast<unsigned char>(*it) & 0xc0) == 0x80) {
    --it;
  }
  return utf8::distance(it, variant.end());
}

bool rewrite_allowed(const TextVariant& variant, const DeinflectionResult& deinflection) {
  const size_t rewritten = rewritten_chars(variant.text, deinflection.text);
  return rewritten <= variant.max_rewrite && (rewritten == 0 || rewritten >= variant.min_rewrite);
}

// 词条 rules 里去掉通配 "*" 之后剩下的词性标记。rules 是同一 (expression, reading) 在各
// 词典里的词性并起来的（query.cpp 的 query_raw 逐本追加）：无词性词典的记录贡献 "*"
// （见 Deinflector::pos_to_conditions），带词性的词典贡献真词性，所以一条词条可以同时
// 有两者——「要求词性」的还原只看真词性那部分，不能因为另一本词典给了 "*" 就整条丢掉。
// 切分口径与 rules_to_conditions 相同：C locale 的六个空白字符。
std::string explicit_rules(std::string_view rules) {
  constexpr std::string_view kSpace = " \t\n\v\f\r";
  std::string out;
  std::size_t pos = 0;
  while (true) {
    const std::size_t begin = rules.find_first_not_of(kSpace, pos);
    if (begin == std::string_view::npos) return out;
    std::size_t end = rules.find_first_of(kSpace, begin);
    if (end == std::string_view::npos) end = rules.size();
    const std::string_view token = rules.substr(begin, end - begin);
    if (token != "*") {
      if (!out.empty()) out += ' ';
      out += token;
    }
    pos = end;
  }
}

// 以空格分隔的词数（BUG-6174 打平时的次级键）。
int count_words(std::string_view text) {
  int n = 0;
  bool in_word = false;
  for (const char c : text) {
    if (c == ' ') {
      in_word = false;
    } else if (!in_word) {
      in_word = true;
      ++n;
    }
  }
  return n;
}

// 重定向的 rule 文本是否说「这是一个屈折形」（BUG-6175）。wty / kaikki 的 form-of 行把
// kaikki 的标准标签原样写进 rule（语言无关的英文标签：`past participle`、`plural`、
// `third-person singular present indicative simple`、`comparative` …，几条标签有时被
// 拼成一串 `past past participle simple and`），这里只认这套屈折标签词；`alt-of`、
// `alternative`、`misspelling`、`abbreviation`、LDOCE 的 `redirect`、Jitendex 的
// `alternative kanji`、wty-zh 的 `redirected from X`（X 是原页标题，可能恰好含这些词，
// 整条跳过）都不算。
bool is_inflection_label(std::string_view label) {
  static constexpr std::string_view kInflectionTags[] = {
      "past",       "participle",      "plural",      "present",   "singular",
      "gerund",     "indicative",      "subjunctive", "preterite", "comparative",
      "superlative", "third-person",   "second-person", "first-person", "first/second/third-person",
  };
  if (label.starts_with("redirected from")) return false;
  constexpr std::string_view kSpace = " \t\n\v\f\r";
  std::size_t pos = 0;
  while (true) {
    const std::size_t begin = label.find_first_not_of(kSpace, pos);
    if (begin == std::string_view::npos) return false;
    std::size_t end = label.find_first_of(kSpace, begin);
    if (end == std::string_view::npos) end = label.size();
    const std::string_view token = label.substr(begin, end - begin);
    if (std::ranges::find(kInflectionTags, token) != std::end(kInflectionTags)) return true;
    pos = end;
  }
}

// 两行词性是否相容（BUG-6172，跟随重定向时核对目标行）：落在同一变形条件里
// （rules_to_conditions 有交集，n 与 np 这类父子条件算相容），或带同一个词性标记（pron /
// prep 这类变形表里没有的词性）。任一方是通配 "*" 恒相容。切分口径同 explicit_rules。
bool rows_share_pos(const Deinflector& deinflector, std::string_view a, std::string_view b) {
  const uint64_t ca = deinflector.rules_to_conditions(a);
  const uint64_t cb = deinflector.rules_to_conditions(b);
  if (ca == ~uint64_t{0} || cb == ~uint64_t{0} || (ca & cb) != 0) return true;
  constexpr std::string_view kSpace = " \t\n\v\f\r";
  auto contains_token = [&](std::string_view rules, std::string_view token) {
    std::size_t pos = 0;
    while (true) {
      const std::size_t begin = rules.find_first_not_of(kSpace, pos);
      if (begin == std::string_view::npos) return false;
      std::size_t end = rules.find_first_of(kSpace, begin);
      if (end == std::string_view::npos) end = rules.size();
      if (rules.substr(begin, end - begin) == token) return true;
      pos = end;
    }
  };
  std::size_t pos = 0;
  while (true) {
    const std::size_t begin = a.find_first_not_of(kSpace, pos);
    if (begin == std::string_view::npos) return false;
    std::size_t end = a.find_first_of(kSpace, begin);
    if (end == std::string_view::npos) end = a.size();
    if (contains_token(b, a.substr(begin, end - begin))) return true;
    pos = end;
  }
}

// 扫描窗口内紧跟在候选 [candidate_bytes] 之后的码点；候选到窗口末尾时为 0。只看窗口内
// 的文本，理由同 protected_structure_follows。已知限制：候选恰好到窗口末尾（窗口在片假名
// 词中间截断）时取不到下一个字，片假名词边界保护对这个候选不生效；通常还有更短的候选
// 兜底，且改成看窗口外会破坏「结果只依赖前 scan_length 个码点」的缓存前提。
char32_t next_char_in_window(std::string_view window, std::size_t candidate_bytes) {
  if (candidate_bytes >= window.size()) return 0;
  auto it = window.begin() + static_cast<std::ptrdiff_t>(candidate_bytes);
  return utf8::peek_next(it, window.end());
}

// 同匹配长度的两条命中，a 是否比 b 更「直接」：先比变形链长，再比文本预处理步数。
//
// Yomitan（translator.js `_sortTermDictionaryEntries`）的顺序相反——先比预处理链、再比
// 变形链——那样「My」会排出 M 在 my 前面：大小写折叠算 1 步预处理、0 步变形，而
// My 经英语 -y 规则还原成 M 是 0 步预处理、1 步变形（反馈 WIZUEQx1fY）。预处理只是
// 把同一个词换一种写法（大小写、全半角、假名种类、去变音符），变形还原则是猜一个
// **别的词**，所以写法归一后的精确命中应当排在靠猜的还原形前面。大小写完全一致的
// 命中仍然优先（March / march 两边变形链都是 0，再比步数）。
bool more_direct(std::size_t trace_a, int steps_a, std::size_t trace_b, int steps_b) {
  if (trace_a != trace_b) return trace_a < trace_b;
  return steps_a < steps_b;
}

// more_direct 的变形链长：不带 rule 的重定向跳转也算一步（BUG-6199，见
// LookupResult::unlabeled_redirect）。result_map 同键取舍与排序比较器都经它算，口径一致。
std::size_t redirect_chain_length(std::size_t trace_size, int unlabeled_redirect) {
  return trace_size + static_cast<std::size_t>(unlabeled_redirect);
}

// 按 blob 身份（来源文件 + 偏移）判等，不比指针：32 位窗口映射下同一 blob 可能
// 落在不同窗口（BUG-4013）；64 位整份映射时两者等价。
bool same_blob(const GlossaryEntry& x, const GlossaryEntry& y) {
  return x.compressed_source == y.compressed_source && x.compressed_offset == y.compressed_offset &&
         x.compressed_size == y.compressed_size && x.dict_name == y.dict_name;
}

// 多条变形路径合并同一 (expression, reading) 的释义时去重：除了同一 blob 之外，还比对
// 标签与该行自己的 rules，避免同词典里共享正文 blob 但词性/标签不同的两条记录被误合并，
// 同时 100% 去掉跨路径重复返回的同一条记录（BUG-6955）。
bool same_glossary_row(const GlossaryEntry& x, const GlossaryEntry& y) {
  return same_blob(x, y) && x.definition_tags == y.definition_tags && x.term_tags == y.term_tags &&
         x.rules == y.rules;
}

// BUG-6955：同一 (expression, reading) 在同匹配长度下沿多条路径到达时，代表 trace 的择优键。
// 严格弱序（6 元组字典序），按以下优先级比较：
//   1. pos_verified：精确命中 / 已落地重定向 / 至少 1 条显式词性 glossary 存活 > 纯通配 "*" 存活；
//   2. more_direct：变形链长（含 unlabeled_redirect）短者优先，再比预处理步数少者；
//   3. exact_expression：表记精确等于查询串（term.expression == query_text）优先；
//   4. best_explicit_rank：显式词性 glossary 中词典注册顺序最靠前者优先；
//   5. explicit_pos_count：显式词性 glossary 条数多者优先；仍平则保留先到者。
struct TraceRank {
  bool pos_verified = false;
  std::size_t chain_length = 0;
  int preprocessor_steps = 0;
  bool exact_expression = false;
  int best_explicit_rank = INT_MAX;
  int explicit_pos_count = 0;
};

bool incoming_trace_wins(const TraceRank& incoming, const TraceRank& held) {
  if (incoming.pos_verified != held.pos_verified) {
    return incoming.pos_verified;
  }
  if (incoming.chain_length != held.chain_length || incoming.preprocessor_steps != held.preprocessor_steps) {
    return more_direct(incoming.chain_length, incoming.preprocessor_steps, held.chain_length,
                       held.preprocessor_steps);
  }
  if (incoming.exact_expression != held.exact_expression) {
    return incoming.exact_expression;
  }
  if (incoming.best_explicit_rank != held.best_explicit_rank) {
    return incoming.best_explicit_rank < held.best_explicit_rank;
  }
  return incoming.explicit_pos_count > held.explicit_pos_count;
}
}

std::vector<LookupResult> Lookup::lookup(const std::string& lookup_string, int max_results, size_t scan_length,
                                         const LookupOptions& options) const {
  // 词典注册顺序表：merge_terms 同键择优与下方 dictionary_rank 共用（BUG-6955 / BUG-6174）。
  std::unordered_map<std::string_view, int> dictionary_index;
  dictionary_index.reserve(query_.term_dicts_.size());
  for (std::size_t i = 0; i < query_.term_dicts_.size(); ++i) {
    dictionary_index.try_emplace(query_.term_dicts_[i].name, static_cast<int>(i));
  }
  auto dict_rank_of = [&dictionary_index](std::string_view dict_name) {
    const auto it = dictionary_index.find(dict_name);
    return it != dictionary_index.end() ? it->second : INT_MAX;
  };
  auto compute_trace_rank = [&dict_rank_of](const TermResult& term, std::string_view query_text,
                                            const std::vector<TransformGroup>& trace, int preprocessor_steps,
                                            int unlabeled_redirect, bool pos_filtered) -> TraceRank {
    int explicit_count = 0;
    int best_rank = INT_MAX;
    for (const GlossaryEntry& g : term.glossaries) {
      if (explicit_rules(g.rules).empty()) continue;
      ++explicit_count;
      best_rank = std::min(best_rank, dict_rank_of(g.dict_name));
    }
    return TraceRank{
        .pos_verified = !pos_filtered || explicit_count > 0,
        .chain_length = redirect_chain_length(trace.size(), unlabeled_redirect),
        .preprocessor_steps = preprocessor_steps,
        .exact_expression = (term.expression == query_text),
        .best_explicit_rank = best_rank,
        .explicit_pos_count = explicit_count,
    };
  };
  auto rebuild_term_rules = [](TermResult& term) {
    std::string rules;
    for (const GlossaryEntry& g : term.glossaries) {
      if (g.rules.empty()) continue;
      if (!rules.empty()) rules += ' ';
      rules += g.rules;
    }
    term.rules = std::move(rules);
  };

  struct HeldEntry {
    LookupResult result;
    TraceRank rank;
  };
  std::map<std::pair<std::string, std::string>, HeldEntry> result_map;

  // 本次查词排除的词典（LookupOptions::excluded_dictionaries）：在查库层整本跳过
  //（query_raw / enrich_freq / enrich_pitch），所以它的释义、词性 rules、score、频率、
  // 音调都不进来，重定向也不跟随——不占 max_results 名额、不影响排序，与没装它逐字
  // 一致。空集时传 nullptr，查库路径与此前完全相同。
  const DictionaryQuery::ExcludedDictNames excluded_set(options.excluded_dictionaries.begin(),
                                                        options.excluded_dictionaries.end());
  const DictionaryQuery::ExcludedDictNames* excluded = excluded_set.empty() ? nullptr : &excluded_set;
  auto is_excluded = [excluded](std::string_view dict_name) { return excluded && excluded->contains(dict_name); };
  // 查库上下文：排除集 + 进入时取的联合过滤器快照（整次查词共用一份）。
  const DictionaryQuery::QueryScope scope = query_.make_scope(excluded);

  // 词典语言把关：标了语言的词典只接受**本语言**变形表还原出来的词形。变形表是所有
  // 语言一起装的，拉丁字母语言又共用后缀（阿尔巴尼亚语 -ur、拉丁语 -e），不把关的话
  // 英语词典会被别的语言的规则查到 Our → O、One → On（反馈 WIZUEQx1fY）。
  //
  //   * 精确命中（没经过任何规则，language == -1）照旧查全部词典——这不是按语言
  //     过滤词典，只是不拿 A 语言的语法去读 B 语言的词典；
  //   * 未标注语言的词典无从判断，照旧接受任何语言的还原链；
  //   * 把关落在查库层（复用排除集）：语言不符的词典整本跳过，它的词性 rules / score
  //     也不并进来，与 excluded_dictionaries 同一语义。
  //
  // allowed_languages：本次参与查词的词典**全都**标了语言时，没有任何词典会接受的
  // 语言不必展开还原（纯加速，结果不变）；只要有一本未标注就得全展开。
  struct LanguageScope {
    DictionaryQuery::ExcludedDictNames names;
    DictionaryQuery::QueryScope scope;
  };
  bool any_labeled = false;
  bool all_labeled = true;
  uint64_t allowed_languages = 0;
  for (const DictionaryQuery::Dictionary& dict : query_.term_dicts_) {
    if (is_excluded(dict.name)) continue;
    if (dict.language.empty()) {
      all_labeled = false;
      continue;
    }
    any_labeled = true;
    const int id = deinflector_.language_id(dict.language);
    if (id >= 0 && id < 64) allowed_languages |= uint64_t{1} << id;
  }
  if (!all_labeled) allowed_languages = Deinflector::kAllLanguages;
  std::unordered_map<int, LanguageScope> language_scopes;
  auto scope_for = [&](int language) -> const DictionaryQuery::QueryScope& {
    if (language < 0 || !any_labeled) return scope;
    auto [it, fresh] = language_scopes.try_emplace(language);
    LanguageScope& entry = it->second;
    if (fresh) {
      entry.scope = scope;
      const std::string& name = deinflector_.language_name(language);
      for (const DictionaryQuery::Dictionary& dict : query_.term_dicts_) {
        if (!dict.language.empty() && dict.language != name) entry.names.insert(dict.name);
      }
      if (!entry.names.empty()) {
        entry.names.insert(excluded_set.begin(), excluded_set.end());
        entry.scope.excluded = &entry.names;
      }
    }
    return entry.scope;
  };

  // BUG-3212：扫描窗口（前 scan_length 个码点）的字节视图，供关西方言保护结构判定。
  std::size_t window_bytes = 0;
  {
    auto it = lookup_string.begin();
    for (std::size_t n = 0; n < scan_length && it != lookup_string.end(); ++n) {
      utf8::next(it, lookup_string.end());
    }
    window_bytes = static_cast<std::size_t>(it - lookup_string.begin());
  }
  const std::string_view scan_window(lookup_string.data(), window_bytes);

  // BUG-3261：混写通路的本次查词内缓存。同一段汉字的读音、同一个候选读音的查库结果
  // 在 16 个前缀 × 文本变体 × 还原形里会反复出现，各查一次。
  std::unordered_map<std::string, std::vector<std::string>> run_readings_cache;
  std::unordered_map<std::string, std::vector<std::string>> mixed_candidates_cache;
  std::unordered_map<std::string, std::vector<TermResult>> mixed_reading_hits;
  const mixed_orthography::RunReadings run_readings = [&](const std::string& run) -> const std::vector<std::string>& {
    auto [it, inserted] = run_readings_cache.try_emplace(run);
    if (inserted) {
      // 按「多少本词典把它列为该表记的读音」降序：常用读音排前，组合截断时先保留它们。
      std::map<std::string, int> votes;
      for (const TermResult& term : query_.query_raw(run, scope)) {
        if (term.expression == run && !term.reading.empty()) {
          votes[mixed_orthography::to_hiragana(term.reading)] += static_cast<int>(term.glossaries.size());
        }
      }
      for (auto& [reading, _] : votes) it->second.push_back(reading);
      std::ranges::stable_sort(it->second, [&votes](const std::string& a, const std::string& b) {
        return votes[a] > votes[b];
      });
    }
    return it->second;
  };

  // 经 StripKey 比较命中的 (表记, 读音)：下面的同 blob 去重只对它们做。
  std::set<std::pair<std::string, std::string>> stripped_keys;

  // 候选前缀由词边界感知的扫描器生成（对齐 Yomitan searchResolution）：
  // 空格分词语言不在单词中间切断，CJK 仍逐码点。详见 scan/word_scan.hpp。
  for (const std::string& search_str : scan_candidates(lookup_string, scan_length)) {
    auto processor_results = text_processor::process(search_str, options.chinese_simp_to_trad,
                                                     next_char_in_window(scan_window, search_str.size()));
    for (auto& variant : processor_results) {
      auto deinflection_results = deinflector_.deinflect(variant.text, allowed_languages);

      // 跟随重定向时要查的目标：(formOf, 变形链 + 词典 rule, 变形链的语言)。见
      // DictionaryRedirect。
      struct RedirectTarget {
        std::string form_of;
        std::vector<TransformGroup> trace;
        int language;
        bool unlabeled;  // 重定向没带 rule 文本，trace 与源词条的相同（见 unlabeled_redirect）
        std::string source_dict;   // 重定向行所在的词典
        std::string source_rules;  // 重定向行自己的词性 rules（GlossaryEntry::rules）
      };
      std::vector<RedirectTarget> redirect_targets;

      // 见下方跟随重定向处（BUG-6172）。
      auto redirect_lands = [&](const std::vector<TermResult>& terms, const std::string& source_dict,
                                const std::string& source_rules) {
        const std::string source_pos = explicit_rules(source_rules);
        bool any_row = false;          // 本词典收了目标
        bool same_pos_row = false;     // 本词典对目标有词性相容的行
        bool same_pos_lemma = false;   // ……且其中有正式释义
        bool any_lemma = false;        // 本词典对目标有任何正式释义
        for (const TermResult& term : terms) {
          for (const GlossaryEntry& g : term.glossaries) {
            if (g.dict_name != source_dict) continue;
            const bool pos_match = !source_pos.empty() && rows_share_pos(deinflector_, source_pos, g.rules);
            const bool is_redirect =
                redirect_check_needed(g) &&
                fushi::redirect_glossary::parse(
                    DictionaryQuery::decompress_glossary(g.compressed_data, g.compressed_size, g.zstd_dict))
                    .has_value();
            any_row = true;
            same_pos_row = same_pos_row || pos_match;
            same_pos_lemma = same_pos_lemma || (pos_match && !is_redirect);
            any_lemma = any_lemma || !is_redirect;
          }
        }
        if (!any_row) return true;
        return same_pos_row ? same_pos_lemma : any_lemma;
      };

      // 把查库命中并入 result_map：纯重定向 glossary 摘掉（记下目标，跟随时 [follow]
      // 为真才记——Yomitan 只跟一层），摘空的词条不入结果。
      //
      // BUG-6199：经变形还原（[trace] 非空）查到的键已经被当成原形了。同一本词典对这个
      // 键另有正式释义时，它就是那本词典里的一个原形，不再跟随它的重定向——那些重定向说的
      // 是「这个键本身又是别的词的变形 / 异体」，接在变形还原后面就成了两层变形：
      // running →(ing) run →(run 是 rin 的过去分词) rin、houses →(复数) house →(异体)
      // housekey。只有这本词典里这个键**只剩**重定向（释义全在目标词条上：LDOCE 的
      // brush off → brush somebody/something off、Jitendex 的异体词条）才跟随，否则这本
      // 词典查不出任何东西。原样命中（trace 为空，含大小写等预处理）照旧全跟随：
      // better 本身就是 good 的比较级。哪些行算数已由 filter_by_pos 逐行把过词性关。
      auto merge_terms = [&](std::vector<TermResult>& terms, const std::string& query_text,
                             const std::vector<TransformGroup>& trace, int language, bool follow,
                             int unlabeled_redirect = 0, bool pos_filtered = false,
                             std::string_view redirect_source_rules = {}) {
        auto make_held = [&](TermResult&& t) {
          const TraceRank rank =
              compute_trace_rank(t, query_text, trace, variant.steps, unlabeled_redirect, pos_filtered);
          return HeldEntry{
              .result = LookupResult{.matched = search_str,
                                     .deinflected = query_text,
                                     .trace = trace,
                                     .term = std::move(t),
                                     .preprocessor_steps = variant.steps,
                                     .unlabeled_redirect = unlabeled_redirect},
              .rank = rank,
          };
        };

        for (auto& term : terms) {
          std::vector<std::optional<std::vector<fushi::redirect_glossary::Redirect>>> redirects(
              term.glossaries.size());
          bool any_redirect = false;
          for (std::size_t i = 0; i < term.glossaries.size(); ++i) {
            const GlossaryEntry& g = term.glossaries[i];
            if (!redirect_check_needed(g)) continue;
            redirects[i] = fushi::redirect_glossary::parse(
                DictionaryQuery::decompress_glossary(g.compressed_data, g.compressed_size, g.zstd_dict));
            any_redirect = any_redirect || redirects[i].has_value();
          }
          if (any_redirect) {
            if (follow) {
              auto defined_in_same_dict = [&](const GlossaryEntry& source) {
                for (std::size_t i = 0; i < term.glossaries.size(); ++i) {
                  if (!redirects[i] && term.glossaries[i].dict_name == source.dict_name) return true;
                }
                return false;
              };
              for (std::size_t i = 0; i < term.glossaries.size(); ++i) {
                if (!redirects[i]) continue;
                if (!trace.empty() && defined_in_same_dict(term.glossaries[i])) continue;
                for (auto& redirect : *redirects[i]) {
                  if (redirect.form_of == term.expression) continue;
                  // BUG-6175：经变形还原查到的键已被当成原形，再跟随「它是 X 的过去分词 /
                  // 复数 / 比较级」就是第二层屈折（seeded →(past) seed →(wty-en-zh：seed 是
                  // see 的过去分词) see）。只挡带屈折标签的；异体、拼写变体、LDOCE 短语
                  // 重定向这类不改变形层数的照旧跟随（见 is_inflection_label）。
                  if (!trace.empty() && std::ranges::any_of(redirect.rules, is_inflection_label)) continue;
                  std::vector<TransformGroup> chained = trace;
                  for (auto& rule : redirect.rules) {
                    chained.push_back(TransformGroup{.name = std::move(rule), .description = {}});
                  }
                  const bool unlabeled = redirect.rules.empty();
                  redirect_targets.push_back({.form_of = std::move(redirect.form_of),
                                              .trace = std::move(chained),
                                              .language = language,
                                              .unlabeled = unlabeled,
                                              .source_dict = term.glossaries[i].dict_name,
                                              .source_rules = term.glossaries[i].rules});
                }
              }
            }
            std::size_t kept = 0;
            for (std::size_t i = 0; i < term.glossaries.size(); ++i) {
              if (redirects[i]) continue;
              if (kept != i) term.glossaries[kept] = std::move(term.glossaries[i]);
              ++kept;
            }
            term.glossaries.resize(kept);
          }
          if (term.glossaries.empty()) continue;

          // deduplicate / merge glossaries for the same (expression, reading)
          auto key = std::make_pair(term.expression, term.reading);
          auto it = result_map.find(key);
          if (it != result_map.end()) {
            // BUG-3212：关西方言跨进「ため / たび」时留无需变形的短候选。扫描从长到短，
            // 通常是长候选先进来、短候选后到时替换；反过来（短的已在、长的后到）同一
            // 判据挡住长的。一旦留下短候选，后续更短的候选按下面的常规规则进不来，
            // 选定结果不会被再次覆盖。
            const LookupResult& held_result = it->second.result;
            if (kansai_short_match_wins(scan_window, search_str.size(), trace, held_result.matched.size(),
                                        held_result.trace)) {
              it->second = make_held(std::move(term));
              continue;
            }
            if (kansai_short_match_wins(scan_window, held_result.matched.size(), held_result.trace,
                                        search_str.size(), trace)) {
              continue;
            }
            // we only need the longest matched form
            const size_t incoming = utf8::distance(search_str.begin(), search_str.end());
            const size_t held = utf8::distance(held_result.matched.begin(), held_result.matched.end());
            if (incoming > held) {
              it->second = make_held(std::move(term));
            } else if (incoming == held) {
              HeldEntry& entry = it->second;
              // 来自带词性重定向的等长并入：按源重定向行词性筛过再合并与计分，避免把
              // 前面已由 filter_by_pos 剔除的无关词性行（如 walked → walk 的名词行）经
              // wty 重定向回灌进来。
              const std::string source_pos = explicit_rules(redirect_source_rules);
              if (!source_pos.empty()) {
                std::erase_if(term.glossaries, [&](const GlossaryEntry& g) {
                  return !rows_share_pos(deinflector_, source_pos, g.rules);
                });
                if (term.glossaries.empty()) continue;
              }

              const TraceRank incoming_rank =
                  compute_trace_rank(term, query_text, trace, variant.steps, unlabeled_redirect, pos_filtered);

              // BUG-6955：filter_by_pos 逐行筛词性后，同一词头沿不同变形路径会存活不同词典
              // 子集（如 乗り越えられます：passive [v5] 只留 "*" / v5 词典，potential or passive
              // [v1] 才带全部主力 v1 词典；students：3sg 只留 "*"，plural 才带名词词典；books：
              // 同一词典的 v / n 两行分属两条路径）。等长命中合并所有有效路径的释义并按
              // (blob, 标签, 词性) 去重，再按 incoming_trace_wins 择优保留代表 trace（去掉旧的
              // `variant.steps != preprocessor_steps` 门控，使同变体短链也能胜长链，且以
              // pos_verified 守住 食べれ 等反例不被纯通配短链抢走主 trace）。
              const std::size_t existing_count = entry.result.term.glossaries.size();
              bool merged_any = false;
              for (GlossaryEntry& g : term.glossaries) {
                bool duplicate = false;
                for (std::size_t i = 0; i < existing_count; ++i) {
                  if (same_glossary_row(entry.result.term.glossaries[i], g)) {
                    duplicate = true;
                    break;
                  }
                }
                if (!duplicate) {
                  entry.result.term.glossaries.push_back(std::move(g));
                  merged_any = true;
                }
              }
              entry.result.term.score = std::max(entry.result.term.score, term.score);
              if (merged_any) {
                // 路径到达的先后取决于变形表的遍历序，不能带进释义顺序：词典间按注册序，
                // 词典内按记录偏移（词典原始行序），与原形精确查词的顺序一致。
                std::ranges::stable_sort(entry.result.term.glossaries,
                                         [&dict_rank_of](const GlossaryEntry& a, const GlossaryEntry& b) {
                                           const int rank_a = dict_rank_of(a.dict_name);
                                           const int rank_b = dict_rank_of(b.dict_name);
                                           if (rank_a != rank_b) return rank_a < rank_b;
                                           return a.record_offset < b.record_offset;
                                         });
                rebuild_term_rules(entry.result.term);
              }

              if (incoming_trace_wins(incoming_rank, entry.rank)) {
                entry.result.deinflected = query_text;
                entry.result.trace = trace;
                entry.result.preprocessor_steps = variant.steps;
                entry.result.unlabeled_redirect = unlabeled_redirect;
                entry.rank = incoming_rank;
              }
            }
          } else {
            result_map.emplace(std::move(key), make_held(std::move(term)));
          }
        }
      };

      // 用一个还原形去查库并并入结果。`query_text` 未必等于 `deinflection.text`
      // ——见下面的谚文重组。
      auto merge_query = [&](const std::string& query_text, const DeinflectionResult& deinflection) {
        auto terms = query_.query_raw(query_text, scope_for(deinflection.language));
        filter_by_pos(terms, deinflection);
        merge_terms(terms, query_text, deinflection.trace, deinflection.language, /*follow=*/true,
                    /*unlabeled_redirect=*/0, /*pos_filtered=*/deinflection.conditions != 0);
      };

      for (auto& deinflection : deinflection_results) {
        // 上游 ad0be91：变形不得跨过预处理删掉的字符、不得只改写片假名词的一截。
        if (!rewrite_allowed(variant, deinflection)) continue;

        // 后处理（Yomitan `textPostprocessors`，本引擎此前完全没有这个阶段）：
        // 韩语的还原是在**兼容字母域**里做的（ko.json 整表这么写，预处理端由
        // text_processor::disassemble_hangul 拆字对齐），而词典索引的键是**预合成
        // 音节**，所以还原结果必须拼回音节才查得到（BUG-2148）。
        //
        // 两种形态都查而不是二选一：ko.json 有 116 条 rule 的 toSuffix 直接写着
        // 预合成音节（`있다`），还原输出本就可能是混合串；而对不含兼容字母的语言，
        // reassemble 恒等、一次字符串比较就跳过，既有结果集一个都不会变。
        // _utf8 版带字节级前置判据：不含兼容字母时原样返回、一次编码转换都不做
        // （一次日语查词的还原形有几十上百个，无条件往返是白烧 CPU）。
        const std::string reassembled = text_processor::reassemble_hangul_utf8(deinflection.text);
        merge_query(deinflection.text, deinflection);
        if (reassembled != deinflection.text) merge_query(reassembled, deinflection);

        // BUG-3261：汉字 + 假名混写（棚にあげる → 棚に上げる）。表记键与读音键都对不上，
        // 改用各汉字段的读音拼出候选完整读音去查读音索引，查回的词条逐字核对混写关系
        // 后才收录。deinflected 记查询里的混写形，排序比较器因此把它排在同长度的表记
        // 精确命中之后。
        if (mixed_orthography::is_mixed(deinflection.text)) {
          auto [cand_it, fresh] = mixed_candidates_cache.try_emplace(deinflection.text);
          if (fresh) cand_it->second = mixed_orthography::reading_candidates(deinflection.text, run_readings);
          // 读音查库的结果取决于语言把关后的词典集合：有标注词典时缓存键带上语言。
          const int scope_language = any_labeled ? deinflection.language : -1;
          for (const std::string& candidate : cand_it->second) {
            auto [hit_it, uncached] =
                mixed_reading_hits.try_emplace(candidate + '\x1f' + std::to_string(scope_language));
            if (uncached) hit_it->second = query_.query_raw(candidate, scope_for(deinflection.language));
            std::vector<TermResult> terms;
            for (const TermResult& term : hit_it->second) {
              if (mixed_orthography::matches_mixed_orthography(deinflection.text, term.expression, term.reading)) {
                terms.push_back(term);
              }
            }
            if (terms.empty()) continue;
            filter_by_pos(terms, deinflection);
            merge_terms(terms, deinflection.text, deinflection.trace, deinflection.language, /*follow=*/true,
                        /*unlabeled_redirect=*/0, /*pos_filtered=*/deinflection.conditions != 0);
          }
        }
      }

      // MDX StripKey（util/mdx_key_compare.hpp）：声明了它的词典里，键与本变体去标点空白
      // 后相等的词条（`Ph.D.` → 键 `PhD` / `, Ph.D.`）。MDict 不做变形还原，这里也只拿
      // 预处理变体去比；trace 为空、deinflected 是查询形，排序上落在同长度的原样命中之后。
      if (query_.has_strip_key_dicts()) {
        auto terms = query_.query_stripped(variant.text, scope);
        for (const TermResult& term : terms) stripped_keys.emplace(term.expression, term.reading);
        merge_terms(terms, variant.text, {}, -1, /*follow=*/false);
      }

      // 词典重定向的目标不经词性过滤（Yomitan 给它的 deinflection 不带条件），
      // 也不再跟随第二层。匹配长度仍是本轮 search_str。
      //
      // BUG-6172：重定向行是**本词典内**的交叉引用。wty-en-en 的
      // `["better", "", "non-lemma", "adv", 0, [["we'll", ["comparative"]]]]` 指的是这本词典里
      // we'll 的**副词**义项，而 wty 的 we'll 副词行本身又只是「well 的异体 / 误拼」重定向，
      // 正式释义只有一条无词性的缩约（we will）。按目标串整键去查，就把这个同形异义词
      // 当成 better 的原形摆了出来（better → we'll〔comparative〕）。所以先核对引用能否在
      // 发出它的那本词典里落地：那本词典对目标有与重定向行词性相容的行时，其中得有正式
      // 释义（全是重定向 = 引用的那个义项本身又是非原形，再跟就是两层、且落到同形异义词
      // 上）；没有词性相容的行时（LDOCE 的短语目标行不写词性），有任何正式释义即可；
      // 本词典收了目标却全是重定向，同样是悬空引用（wty 的 our → are：are 只是 be 的
      // 变形）。落了地照旧整键跟随、并入所有词典的同键词条（Yomitan 的行为）；本词典
      // 根本没收目标（wty-ja-zh 的 此の → 此 跳到中文条目页）时无从核对，也照旧跟随。
      for (RedirectTarget& target : redirect_targets) {
        auto terms = query_.query_raw(target.form_of, scope_for(target.language));
        if (!redirect_lands(terms, target.source_dict, target.source_rules)) continue;
        merge_terms(terms, target.form_of, target.trace, target.language, /*follow=*/false,
                    target.unlabeled ? 1 : 0, /*pos_filtered=*/false, target.source_rules);
      }
    }
  }

  std::vector<LookupResult> results;
  results.reserve(result_map.size());
  for (auto& [_, entry] : result_map) {
    results.push_back(std::move(entry.result));
  }

  // BUG-1665: MDX/StarDict importers resolve redirects (@@@LINK= / .syn) by
  // copying the target's definition under the inflected key, so "belongs"
  // carries belong's bytes as its own entry. A lookup of "belongs" then
  // surfaces BOTH that alias exact hit and the deinflected lemma hit, and the
  // alias (0 transforms) sorts first — the popup header and the mined Anki
  // term become the inflected surface form instead of the lemma (Yomitan
  // mines the lemma). The importer dedupes identical definitions by hash into
  // ONE compressed blob, so within a dict an alias glossary and its lemma
  // glossary share the same blob pointer — a byte-exact redirect detector
  // that needs no re-import of already-imported dictionaries. For each
  // surface form, drop from the untransformed exact hit every glossary whose
  // blob also backs a lemma hit (a real transform whose result is the entry's
  // own expression) of the same surface; drop the result once empty. Spelling
  // variants (colour → color) have no deinflection rule and are untouched; a
  // dictionary with a genuinely distinct inflected entry keeps it (different
  // blob).
  for (auto& r : results) {
    // Only an untransformed direct expression hit can be a redirect alias.
    if (!r.trace.empty() || r.term.expression != r.deinflected) {
      continue;
    }
    for (const auto& lemma : results) {
      if (&lemma == &r || lemma.matched != r.matched) continue;
      if (lemma.trace.empty() || lemma.term.expression != lemma.deinflected) continue;
      std::erase_if(r.term.glossaries, [&](const GlossaryEntry& g) {
        return std::ranges::any_of(lemma.term.glossaries,
                                   [&](const GlossaryEntry& lg) { return same_blob(g, lg); });
      });
    }
  }
  std::erase_if(results, [](const LookupResult& r) { return r.term.glossaries.empty(); });

  // StripKey 命中的去重：MDX 把同一词条挂在好几个只差标点的键上（G6.EJ 的 `PhD` 与
  // `, Ph.D.` 共用一个 blob），查一次就会出好几份一模一样的释义。按「去掉的标点空白越少
  // 越像原词」排先后：一个 blob 已经在原样命中或更靠前的 StripKey 命中里出现过，就从
  // 后者里摘掉；摘空的结果丢弃。只碰 StripKey 命中，别的结果一个都不动。
  if (!stripped_keys.empty()) {
    auto is_stripped = [&](const LookupResult& r) {
      return r.trace.empty() && r.term.expression != r.deinflected &&
             stripped_keys.contains({r.term.expression, r.term.reading});
    };
    auto removed_chars = [](const LookupResult& r) {
      // 只数删掉了多少字节，大小写不相干。
      return r.term.expression.size() - text_processor::mdx_strip_key(r.term.expression, true).size();
    };
    std::vector<LookupResult*> order;
    for (auto& r : results) {
      if (is_stripped(r)) order.push_back(&r);
    }
    // 大小写与查询原文一致（只比去标点后的形，不折大小写）：`Mr.` 命中 `Mr` 为真、`MR` 为假。
    auto case_mismatch = [](const LookupResult& r) {
      return text_processor::mdx_strip_key(r.term.expression, true) != text_processor::mdx_strip_key(r.matched, true)
                 ? 1
                 : 0;
    };
    for (LookupResult* r : order) {
      r->key_punctuation = static_cast<int>(removed_chars(*r));
      r->key_case_mismatch = case_mismatch(*r);
    }
    // 去重时先留下最像查询原文的：大小写一致的优先，其次键里标点空白少的。
    std::ranges::stable_sort(order, [](const LookupResult* a, const LookupResult* b) {
      if (a->key_case_mismatch != b->key_case_mismatch) return a->key_case_mismatch < b->key_case_mismatch;
      return a->key_punctuation < b->key_punctuation;
    });
    std::vector<const GlossaryEntry*> seen;
    for (const auto& r : results) {
      if (is_stripped(r)) continue;
      for (const auto& g : r.term.glossaries) seen.push_back(&g);
    }
    for (LookupResult* r : order) {
      std::erase_if(r->term.glossaries, [&](const GlossaryEntry& g) {
        return std::ranges::any_of(seen, [&](const GlossaryEntry* s) { return same_blob(g, *s); });
      });
      for (const auto& g : r->term.glossaries) seen.push_back(&g);
    }
    std::erase_if(results, [](const LookupResult& r) { return r.term.glossaries.empty(); });
  }

  // BUG-1304: frequency enrichment happens ONCE here, on the deduplicated set,
  // instead of inside every query_raw() call above (which runs once per
  // scan-candidate x text-variant x deinflection -- ~69 times per user lookup,
  // measured, each one hitting every frequency dictionary with its own JSON
  // parse, for results that the dedup/sort/resize below mostly discard).
  // Measured effect: 9.4 -> 3.2 enrichments per lookup, ~5-9% end to end.
  // It must precede the sort because the comparator ranks by frequency.
  // Enriching per (expression, reading) is what query_freq did all along, so
  // the surviving results carry byte-identical frequency data.
  for (auto& r : results) {
    query_.enrich_freq(r.term, scope);
  }

  // 打平时的次级键（BUG-6174）：结果里最靠前的词典在 term 词典注册顺序里的下标。
  for (auto& r : results) {
    int rank = INT_MAX;
    for (const GlossaryEntry& g : r.term.glossaries) {
      rank = std::min(rank, dict_rank_of(g.dict_name));
    }
    r.dictionary_rank = rank;
  }

  // 原文振假名一致度每条只算一次（比较器里会被反复比较）。
  const ruby_reading::Matcher ruby_matcher(options.ruby_readings);
  if (!ruby_matcher.empty()) {
    for (auto& r : results) {
      r.ruby_agreement = ruby_matcher.agreement(r.matched, r.term.expression, r.term.reading);
    }
  }

  // 上游 bc62d2b：排序选项解析。Auto = 既有比较器（按注册顺序遍历全部 freq 词典，
  // 零行为变化）；显式指定词典 + 升/降序时只按该词典排（找不到词典名则静默退回，
  // 不排序也不报错——与上游一致）。
  std::vector<std::string> auto_frequency_dictionaries;
  std::optional<std::string_view> frequency_dictionary;
  bool frequency_descending = false;
  switch (options.frequency_order) {
    case LookupFrequencyOrder::Auto:
      auto_frequency_dictionaries = query_.get_freq_dict_order();
      // 被排除的频率词典不进比较器的词典序（它的条目本来也没被富化进来）。
      std::erase_if(auto_frequency_dictionaries, [&is_excluded](const std::string& name) { return is_excluded(name); });
      break;
    case LookupFrequencyOrder::Ascending:
    case LookupFrequencyOrder::Descending:
      if (options.frequency_dictionary.has_value()) {
        const auto selected =
            std::ranges::find(query_.freq_dicts_, *options.frequency_dictionary, &DictionaryQuery::Dictionary::name);
        // 指定的排序词典被排除 = 当作找不到（与上游「找不到则静默不排」同一语义）。
        if (selected != query_.freq_dicts_.end() && !is_excluded(selected->name)) {
          frequency_dictionary = selected->name;
          frequency_descending = options.frequency_order == LookupFrequencyOrder::Descending;
        }
      }
      break;
    case LookupFrequencyOrder::Disabled:
      break;
  }
  std::string_view primary_reading;
  if (options.primary_reading.has_value()) {
    primary_reading = *options.primary_reading;
  }

  auto middle_iter = std::ranges::next(results.begin(), max_results, results.end());
  std::ranges::partial_sort(
      results, middle_iter,
      [&auto_frequency_dictionaries, frequency_dictionary, frequency_descending, primary_reading](const auto& a,
                                                                                                  const auto& b) {
        // 上游 86c6e2f：primary_reading 精确匹配者排最前（截断前生效）。
        if (!primary_reading.empty()) {
          const bool primary_a = matches_primary_reading(a.term, primary_reading);
          const bool primary_b = matches_primary_reading(b.term, primary_reading);
          if (primary_a != primary_b) {
            return primary_a;
          }
        }

        auto len_a = utf8::distance(a.matched.begin(), a.matched.end());
        auto len_b = utf8::distance(b.matched.begin(), b.matched.end());
        if (len_a != len_b) {
          return len_a > len_b;
        }

        // 原文 ruby：只在同匹配长度之内起作用（最长匹配决定高亮与制卡词形，ruby 不跨
        // 长度挪结果），压过变形步数与频率——`<ruby>忙<rt>せわ</rt></ruby>しい` 的
        // せわしい 排在高频的 いそがしい 前面。无 ruby 时两边恒 0，此档恒平。
        if (a.ruby_agreement != b.ruby_agreement) {
          return a.ruby_agreement > b.ruby_agreement;
        }

        // 变形链长先于预处理步数（与 Yomitan 相反，见 more_direct）。不带 rule 的重定向
        // 跳转也算一步（BUG-6199，见 LookupResult::unlabeled_redirect）。
        const std::size_t chain_a = redirect_chain_length(a.trace.size(), a.unlabeled_redirect);
        const std::size_t chain_b = redirect_chain_length(b.trace.size(), b.unlabeled_redirect);
        if (chain_a != chain_b || a.preprocessor_steps != b.preprocessor_steps) {
          return more_direct(chain_a, a.preprocessor_steps, chain_b, b.preprocessor_steps);
        }

        auto match_a = a.term.expression == a.deinflected;
        auto match_b = b.term.expression == b.deinflected;
        if (match_a != match_b) {
          return match_a > match_b;
        }

        // MDX StripKey 命中之间：大小写与查询原文一致的排前（`Mr` 先于 `MR`），再看键里
        // 标点空白少的（`PhD` 先于 `, Ph.D.`）。非 StripKey 命中两项恒 0。
        if (a.key_case_mismatch != b.key_case_mismatch) {
          return a.key_case_mismatch < b.key_case_mismatch;
        }
        if (a.key_punctuation != b.key_punctuation) {
          return a.key_punctuation < b.key_punctuation;
        }

        for (const auto& dictionary_name : auto_frequency_dictionaries) {
          const int freq_a = get_freq_value_for_dict(a.term, dictionary_name, false).value_or(INT_MAX);
          const int freq_b = get_freq_value_for_dict(b.term, dictionary_name, false).value_or(INT_MAX);
          if (freq_a != freq_b) {
            return freq_a < freq_b;
          }
        }

        if (frequency_dictionary.has_value()) {
          const auto freq_a = get_freq_value_for_dict(a.term, *frequency_dictionary, frequency_descending);
          const auto freq_b = get_freq_value_for_dict(b.term, *frequency_dictionary, frequency_descending);
          if (freq_a.has_value() != freq_b.has_value()) {
            return freq_a.has_value();
          }
          if (freq_a.has_value() && *freq_a != *freq_b) {
            return frequency_descending ? *freq_a > *freq_b : *freq_a < *freq_b;
          }
        }

        // 上游 909c854：Yomitan score 降序（v2 词典落盘；v1 恒 0 = 此档恒平）。
        if (a.term.score != b.term.score) {
          return a.term.score > b.term.score;
        }

        auto a_reading_expr_match = a.term.expression == a.term.reading;
        auto b_reading_expr_match = b.term.expression == b.term.reading;
        if (a_reading_expr_match != b_reading_expr_match) {
          return a_reading_expr_match > b_reading_expr_match;
        }

        // BUG-6174：以上全部打平时，partial_sort 不稳定，先后取决于输入排列——别的结果
        // 增减一条，同分的两条就可能互换（LDOCE 的 "be meant to be something" 与
        // "be meant to be good/excellent/bad etc" 随一条无关重定向的去留来回换首条）。
        // 补成全序，依次：
        //  1) 词头词数与点中的原文词数之差小的先（多词词条才会分出先后）："going to
        //     press" 的 go to press 先于把 going to 当将来时剥掉的 press，"bear it in
        //     mind" 的 bear something in mind 先于丢了宾语的 bear in mind，"falling to
        //     pieces" 的 fall to pieces 先于多出 be 的 be falling to pieces/bits；
        //  2) 词典注册顺序（用户排在前面的词典优先，与 Yomitan 的词典序一致）；
        //  3) (表记, 读音) 字典序——result_map 的键，结果间唯一，所以是全序。
        const int word_gap_a = std::abs(count_words(a.term.expression) - count_words(a.matched));
        const int word_gap_b = std::abs(count_words(b.term.expression) - count_words(b.matched));
        if (word_gap_a != word_gap_b) {
          return word_gap_a < word_gap_b;
        }
        if (a.dictionary_rank != b.dictionary_rank) {
          return a.dictionary_rank < b.dictionary_rank;
        }
        if (a.term.expression != b.term.expression) {
          return a.term.expression < b.term.expression;
        }
        return a.term.reading < b.term.reading;
      });

  if (results.size() > static_cast<size_t>(max_results)) {
    results.resize(max_results);
  }

  // Pitch is not read by the comparator, so it waits until after the resize:
  // only the <=max_results terms the user actually receives get enriched
  // (BUG-1304).
  if (!options.materialize) return results;
  for (auto& r : results) {
    query_.enrich_pitch(r.term, scope);
    query_.materialize(r.term);
  }

  return results;
}

void Lookup::filter_by_pos(std::vector<TermResult>& terms, const DeinflectionResult& d) const {
  if (d.conditions == 0) {
    return;
  }
  // 还原链用过要求词性的规则（ja.json 的歴史的仮名遣い规则，见 util/pos_required.hpp）：
  // 只认词条自带的真词性，通配 "*" 不算数；其余位照常做词性匹配。
  const bool requires_pos = (d.conditions & fushi::kRequiresPartOfSpeechBit) != 0;
  const uint64_t pos_conditions = d.conditions & ~fushi::kRequiresPartOfSpeechBit;
  auto row_matches = [&](std::string_view rules) {
    if (requires_pos) {
      const std::string own = explicit_rules(rules);
      if (own.empty()) return false;
      return pos_conditions == 0 || (deinflector_.rules_to_conditions(own, d.language) & pos_conditions) != 0;
    }
    return (deinflector_.rules_to_conditions(rules, d.language) & pos_conditions) != 0;
  };
  // BUG-6199：逐行（逐条 glossary）把关，不拿同键各行 rules 的并集——并集会让 `ly` 的
  // 纯重定向行（rules v，「lie 的废弃异体」）替它的名词行放行 lying → ly，也会让名词行
  // 替重定向行放行 lying → ly → light year。Yomitan 的 _addEntriesToDeinflections 同样
  // 按行判。词条的 rules 改成留下那些行的并集，与 query_raw 的拼法一致。
  for (TermResult& term : terms) {
    std::string last_rules;  // 拷贝：erase_if 会挪动元素，不能留指向它们的视图
    bool last_match = false;
    bool have_last = false;
    std::erase_if(term.glossaries, [&](const GlossaryEntry& g) {
      if (!have_last || g.rules != last_rules) {
        last_rules = g.rules;
        last_match = row_matches(g.rules);
        have_last = true;
      }
      return !last_match;
    });
    std::string rules;
    for (const GlossaryEntry& g : term.glossaries) {
      if (g.rules.empty()) continue;
      if (!rules.empty()) rules += ' ';
      rules += g.rules;
    }
    term.rules = std::move(rules);
  }
  std::erase_if(terms, [](const TermResult& term) { return term.glossaries.empty(); });
}
