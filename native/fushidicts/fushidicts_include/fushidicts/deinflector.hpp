#pragma once

#include <memory>
#include <regex>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include <cstdint>
#include <cstddef>

struct TransformGroup {
  std::string name;
  std::string description;
};

struct DeinflectionResult {
  std::string text;
  uint64_t conditions;
  std::vector<TransformGroup> trace;
  // 这条还原链用的是哪门语言的规则（Deinflector::language_name 的下标）；-1 = 没有
  // 经过任何规则（原文本身）。一条链只用一门语言的规则，见 Deinflector::deinflect。
  int language = -1;
};

class Deinflector {
 public:
  Deinflector() : max_suffix_length_(0), max_prefix_length_(0) {}

  // 「全部语言」的掩码（deinflect 的默认值）。
  static constexpr uint64_t kAllLanguages = ~uint64_t{0};

  void load_transforms_json(const std::string& json);
  // 还原 [text]。每条规则属于它所在变形表的语言，**一条链只用一门语言的规则**，
  // 结果因此带得上语言（DeinflectionResult::language），调用方据此判断哪本词典该接受
  // 它。变形表是所有语言一起装的，链首什么规则都能起手——Our 会被 sq 的 -ur 规则
  // 还原成 O——挡不挡由调用方按词典语言决定，这里只负责标清楚。
  // [allowed_languages]：第 i 位为 1 = 允许 language_name(i) 的规则起手；调用方已知
  // 没有任何词典会接受的语言不必展开（见 Lookup::lookup）。下标 >= 64 的语言恒允许。
  std::vector<DeinflectionResult> deinflect(const std::string& text,
                                            uint64_t allowed_languages = kAllLanguages) const;
  // 已装载变形表的语言数；language_name(i) 是第 i 门的归一标签（fushi::primary_language_tag）。
  size_t language_count() const { return languages_.size(); }
  const std::string& language_name(int language) const { return languages_[static_cast<size_t>(language)]; }
  // 归一标签 [primary] 对应的语言下标；没有这门语言的变形表返回 -1。
  int language_id(std::string_view primary) const;
  uint64_t pos_to_conditions(const std::vector<std::string>& part_of_speech, int language = -1) const;
  // 与 pos_to_conditions(把 [rules] 按空白切开, language) 逐位相同：空白取 C locale 的
  // isspace 六个字符（istringstream >> 的切分口径），"*" 仍是通配。原地扫描、不建
  // 中间 vector / stringstream——Lookup::filter_by_pos 对每个候选命中都调一次。
  // [language] >= 0 时只查该门语言自己的条件位表：各门语言的条件位都从 bit 0 起独立
  // 编号，不能把别门语言的同名 POS 位并进来（否则他语言的 "n" 落在 bit 1 会与印地语的
  // adj_base 撞位，让名词 लड़का 误中 adjective inflection）。
  uint64_t rules_to_conditions(std::string_view rules, int language = -1) const;

 private:
  struct SuffixRule {
    std::string from;
    std::string to;
    uint64_t conditions_in;
    uint64_t conditions_out;
    int group_id;
    bool is_whole_word;
    int language = -1;  // languages_ 的下标
    // >= 0：这条规则同时作用于短语动词的动词头（"gave up" → "give up"），值是
    // phrasal_langs_ 的下标；-1 = 只作用于整个候选串。见 deinflect_phrasal。
    int phrasal_lang = -1;
    // >= 0：这条规则同时作用于多词串的首词、输出规则自己的条件（transforms JSON 组上的
    // `phraseHead`，名词复数 "birds of prey" → "bird of prey"），值同上。
    int head_lang = -1;
    // transforms JSON 规则的 `stemExclude`：还原出的词形整串匹配它时这条规则不成立
    // （正字法约束，见 Deinflector::stem_admitted）。nullptr = 不约束。同一个模式串在
    // 整个 Deinflector 里只编译一次（stem_patterns_），各规则共享。
    std::shared_ptr<const std::regex> stem_exclude;
  };

  struct PrefixRule {
    std::string from;
    std::string to;
    uint64_t conditions_in;
    uint64_t conditions_out;
    int group_id;
    int language = -1;  // languages_ 的下标
    // 同 SuffixRule::stem_exclude：剥掉前缀后的整串匹配它时这条规则不成立。英语的
    // will / don't / going to 前缀用它挡「剥完以代词 / 副词起头」（"don't you" → "you"）。
    std::shared_ptr<const std::regex> stem_exclude;
  };

  // 「宾语插在动词与小品词之间」规则（Yomitan `phrasalVerbInterposedObjectRule`）：
  // "picked it up" → "picked up"，再由动词头规则链到 "pick up"。
  struct InterposedObjectRule {
    uint64_t conditions_in;
    uint64_t conditions_out;
    int group_id;
  };

  // 代词可换成的一个占位词。
  struct Placeholder {
    std::string text;
    bool requires_following_word = false;  // 代词在串尾时不换（见 `requiresFollowingWord`）
  };

  // 一门语言的短语动词配置（transforms JSON 顶层 `phrasalVerbs` 块，目前只有 en.json）。
  struct PhrasalLanguage {
    std::string lang;
    int language = -1;  // languages_ 的下标
    uint64_t conditions_out = 0;  // `phrasalVerbs.condition` 解析出的条件位（en: v_phr_base）
    // 把 `phrasalVerbs.condition` 列为子条件的那些条件的位并集（en: v_phr，含 v_phr_infl /
    // v_phr_base）：首词还原后仍可能带屈折时用它，见 deinflect_phrasal 1)。0 = 没有上级条件。
    uint64_t open_conditions_out = 0;
    std::unordered_set<std::string> words;      // particles ∪ prepositions
    std::unordered_set<std::string> particles;  // 宾语插入规则只认 particles
    std::vector<InterposedObjectRule> interposed;
    // 宾语插入的约束（`phrasalVerbs.interposed*`，见 deinflect_phrasal 2)）。0 = 不限词数
    //（Yomitan 原样）；两张词表存小写。
    std::size_t interposed_max_words = 0;
    std::unordered_set<std::string> interposed_head_exclude;
    std::unordered_set<std::string> interposed_object_exclude;
    // 首词变形跳过的首词（`phrasalVerbs.phraseHeadExclude`，小写）。
    std::unordered_set<std::string> phrase_head_exclude;
    // 代词 → 可换成的占位词（`phrasePlaceholders`，见 deinflect_placeholders）。
    std::unordered_map<std::string, std::vector<Placeholder>> placeholder_forms;
    // `phrasePlaceholder` 规则：只提供 trace 组名与条件，形状同宾语插入规则。
    std::vector<InterposedObjectRule> placeholder_rules;
  };

  static constexpr int kMaxRecursionDepth = 10;
  // 一条候选串最多换几个代词位（组合数 = Π(占位词数 + 1) − 1，两位约三十来条）。
  static constexpr size_t kMaxPlaceholderSlots = 2;

  // [language]：链上已用规则的语言（-1 = 链首）；[allowed_languages] 只约束链首。
  // [phrase_only]：链上走过短语还原，之后的候选串必须仍含空格（见实现处注释）。
  void deinflect_recursive(const std::string& text, uint64_t conditions,
                           std::vector<TransformGroup>& trace,
                           std::vector<DeinflectionResult>& results,
                           int depth, int language, uint64_t allowed_languages,
                           bool phrase_only) const;

  void deinflect_phrasal(const std::string& text, uint64_t conditions,
                         std::vector<TransformGroup>& trace,
                         std::vector<DeinflectionResult>& results,
                         int depth, int language, uint64_t allowed_languages) const;

  void deinflect_placeholders(const PhrasalLanguage& pl, const std::string& text, uint64_t conditions,
                              std::vector<TransformGroup>& trace,
                              std::vector<DeinflectionResult>& results, int depth,
                              uint64_t allowed_languages) const;

  uint64_t resolve_condition(const std::string& name) const;
  uint64_t resolve_conditions(const std::vector<std::string>& names) const;

  int add_group(const TransformGroup& group);
  int phrasal_lang_index(const std::string& lang);
  int language_index(const std::string& primary);
  // `stemExclude` 模式串 → 编译好的正则（同一模式只编译一次）；模式非法时记日志并返回
  // nullptr（等于这条规则不带约束），不让一处数据错误拖垮整张变形表的装载。
  std::shared_ptr<const std::regex> compile_stem_pattern(const std::string& pattern, const std::string& lang);
  // [stem] 是否满足 [rule] 的正字法约束（不带 stemExclude 的规则恒为真）。
  static bool stem_admitted(const SuffixRule& rule, const std::string& stem);
  static bool stem_admitted(const PrefixRule& rule, const std::string& stem);
  // [word] 是 blocksRegular 组里某条整词规则的原形以外的那一头（`from`），且那条规则与
  // 后缀规则 [rule] 同语言、输入条件有交集时为真：不规则形挡掉同类规则剥法（BUG-6178）。
  bool blocked_by_irregular(std::string_view word, const SuffixRule& rule) const;

  std::unordered_map<std::string, uint64_t> condition_bits_;
  std::unordered_map<std::string, uint64_t> pos_to_condition_cache_;
  std::vector<std::unordered_map<std::string, uint64_t>> pos_to_condition_by_language_;
  std::vector<int> next_condition_bit_by_language_;

  std::unordered_map<std::string, std::vector<SuffixRule>> suffix_transforms_;
  std::unordered_map<std::string, std::vector<PrefixRule>> prefix_transforms_;
  std::vector<PhrasalLanguage> phrasal_langs_;
  std::vector<TransformGroup> groups_;
  std::vector<std::string> languages_;
  std::unordered_map<std::string, std::shared_ptr<const std::regex>> stem_patterns_;
  // blocksRegular 组的整词规则：from → [(语言, 输入条件)]。见 blocked_by_irregular。
  struct IrregularForm {
    int language;
    uint64_t conditions_in;
  };
  std::unordered_map<std::string, std::vector<IrregularForm>> irregular_forms_;
  size_t max_suffix_length_;
  size_t max_prefix_length_;
};
