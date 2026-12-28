#include "fushidicts/deinflector.hpp"

#include <glaze/glaze.hpp>
#include <utf8.h>

#include "fushidicts/language_tag.hpp"
#include "fushidicts/platform.hpp"
#include "util/pos_required.hpp"

#include <algorithm>
#include <cctype>
#include <cstddef>
#include <map>
#include <optional>
#include <regex>
#include <string>
#include <string_view>
#include <vector>

#define LOGE FUSHI_LOGE
#define LOGW FUSHI_LOGW

namespace fushidicts_json {

struct Rule {
  std::string type;
  std::string fromSuffix;
  std::string toSuffix;
  std::string fromPrefix;
  std::string toPrefix;
  std::string from;
  std::string to;
  std::vector<std::string> conditionsIn;
  std::vector<std::string> conditionsOut;
  // 经这条规则得到的还原形只对自带词性的词条成立（见 util/pos_required.hpp）。
  bool requiresPartOfSpeech = false;
  // 正字法约束（只对 suffix 规则生效）：还原出的词形**整串**匹配这个 ECMAScript 正则时
  // 这条规则不成立。见 Deinflector::stem_admitted。
  std::string stemExclude;
};

struct Transform {
  std::string name;
  std::string description;
  std::vector<Rule> rules;
  // 本组的 suffix/wholeWord 规则同时作用于短语动词的动词头（Yomitan 对 past / ing /
  // 3sg 三组做的 createPhrasalVerbInflectionsFromSuffixInflections）。
  bool phrasalVerb = false;
  // 本组的 suffix/wholeWord 规则同时作用于多词串的首词、输出条件用规则自己的
  // （名词复数："birds of prey" → "bird of prey"）。见 deinflect_phrasal 1)。
  bool phraseHead = false;
  // 本组整词规则的 `from` 是不规则形 / 拼写例外：同一个词不再让同类（输入条件相交）的
  // 后缀规则按规则剥（has 只还原成 have，不再被 3sg 的 -s 剥成 ha）。见
  // Deinflector::blocked_by_irregular（BUG-6178）。
  bool blocksRegular = false;
};

// Yomitan english-transforms.js 的 phrasalVerbParticles / phrasalVerbPrepositions：
// 那边是正则型 `other` 规则，JSON 表达不了，所以这里把词表声明成数据、匹配逻辑进引擎。
struct PhrasalVerbs {
  std::string condition;  // 动词头还原后的输出条件名（en: "v_phr_base"）
  std::vector<std::string> particles;
  std::vector<std::string> prepositions;
  // 宾语插入（"turn the lights off" → "turn off"）的约束。Yomitan 的正则对宾语不设限，
  // 动词头之后到第一个小品词之间夹什么都算宾语，于是 "was hauled up" → "be up"、
  // "is the hired gun in" → "be in"、"The Caribou took off" → "the off"（BUG-6171）。
  //   interposedMaxWords：宾语最多几个词（0 = 不限）。
  //   interposedHeadExclude：不可能带宾语的「动词头」（助动词 / 系动词 / 情态词 /
  //     限定词 / 代词 / 连词——它们后面跟的是动词短语或名词，不是宾语）。
  //   interposedObjectExclude：宾语里不会出现的词（助动词、连词、关系词、主格代词：
  //     出现就说明跨进了另一个分句）。
  std::size_t interposedMaxWords = 0;
  std::vector<std::string> interposedHeadExclude;
  std::vector<std::string> interposedObjectExclude;
  // 首词变形（deinflect_phrasal 1)）不处理的首词。否定的 do 助动词（didn't / doesn't /
  // don't）后面跟的是动词原形，"didn't want" 还原成 "do want" 只会撞上强调 do 的词条、
  // 意思还反了；肯定的 did / does 不能进来（"did up her coat" → "do up"）。
  std::vector<std::string> phraseHeadExclude;
};

// 代词换占位词的一组词表（transforms JSON 顶层 `phrasePlaceholders` 的元素）。
struct PhrasePlaceholders {
  std::vector<std::string> forms;         // 原文里的代词（"his"、"me"）
  std::vector<std::string> placeholders;  // 词头里的占位词（"your"、"somebody"）
  // 只在后面还有词时才换（所有格限定词：后面必有名词，串尾的 "his" 是候选串截断在
  // 半路，换成 "one's" 再被 possessive 规则剥成 "one" 只会造出 "on one" 这种假命中）。
  bool requiresFollowingWord = false;
};

struct Condition {
  std::string name;
  bool isDictionaryForm = false;
  std::vector<std::string> subConditions;
};

struct Descriptor {
  std::string language;
  std::map<std::string, Condition> conditions;
  std::map<std::string, Transform> transforms;
  std::optional<PhrasalVerbs> phrasalVerbs;
  std::vector<PhrasePlaceholders> phrasePlaceholders;
};

}  // namespace fushidicts_json

template <>
struct glz::meta<fushidicts_json::Rule> {
  using T = fushidicts_json::Rule;
  static constexpr auto value = object(
    "type", &T::type,
    "fromSuffix", &T::fromSuffix,
    "toSuffix", &T::toSuffix,
    "fromPrefix", &T::fromPrefix,
    "toPrefix", &T::toPrefix,
    "from", &T::from,
    "to", &T::to,
    "conditionsIn", &T::conditionsIn,
    "conditionsOut", &T::conditionsOut,
    "requiresPartOfSpeech", &T::requiresPartOfSpeech,
    "stemExclude", &T::stemExclude
  );
};

template <>
struct glz::meta<fushidicts_json::Transform> {
  using T = fushidicts_json::Transform;
  static constexpr auto value = object(
    "name", &T::name,
    "description", &T::description,
    "rules", &T::rules,
    "phrasalVerb", &T::phrasalVerb,
    "phraseHead", &T::phraseHead,
    "blocksRegular", &T::blocksRegular
  );
};

template <>
struct glz::meta<fushidicts_json::PhrasalVerbs> {
  using T = fushidicts_json::PhrasalVerbs;
  static constexpr auto value = object(
    "condition", &T::condition,
    "particles", &T::particles,
    "prepositions", &T::prepositions,
    "interposedMaxWords", &T::interposedMaxWords,
    "interposedHeadExclude", &T::interposedHeadExclude,
    "interposedObjectExclude", &T::interposedObjectExclude,
    "phraseHeadExclude", &T::phraseHeadExclude
  );
};

template <>
struct glz::meta<fushidicts_json::PhrasePlaceholders> {
  using T = fushidicts_json::PhrasePlaceholders;
  static constexpr auto value = object(
    "forms", &T::forms,
    "placeholders", &T::placeholders,
    "requiresFollowingWord", &T::requiresFollowingWord
  );
};

template <>
struct glz::meta<fushidicts_json::Condition> {
  using T = fushidicts_json::Condition;
  static constexpr auto value = object(
    "name", &T::name,
    "isDictionaryForm", &T::isDictionaryForm,
    "subConditions", &T::subConditions
  );
};

template <>
struct glz::meta<fushidicts_json::Descriptor> {
  using T = fushidicts_json::Descriptor;
  static constexpr auto value = object(
    "language", &T::language,
    "conditions", &T::conditions,
    "transforms", &T::transforms,
    "phrasalVerbs", &T::phrasalVerbs,
    "phrasePlaceholders", &T::phrasePlaceholders
  );
};

// Implementation

namespace {
// 上一步的输出条件 [conditions] 是否允许接 [rule_in] 这条规则：0 = 链首、什么都接；
// 判定前去掉「要求词性」标记位，它不是词性条件。
bool admits(uint64_t conditions, uint64_t rule_in) {
  const uint64_t pos = conditions & ~fushi::kRequiresPartOfSpeechBit;
  return pos == 0 || (pos & rule_in) != 0;
}

// 下一步的条件：本条规则的输出条件，外加沿链传下来的「要求词性」标记——链上任何一步
// 用过带标记的规则，最终还原形都要求词条自带词性。
uint64_t chain(uint64_t conditions, uint64_t rule_out) {
  return rule_out | (conditions & fushi::kRequiresPartOfSpeechBit);
}

// 只折 ASCII 大小写：宾语插入的两张排除词表都是英语功能词，句首大写（"The"、"Was"）
// 与小写形同等对待。
std::string ascii_lower(std::string_view s) {
  std::string out(s);
  for (char& c : out) {
    if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
  }
  return out;
}

// 宾语插入里夹在动词头与小品词之间的一个 token 能不能算宾语的一部分（BUG-6171）：
// 带句读标点（, ; : ! ? 引号 括号 破折号 省略号，或以 . 结尾）说明跨出了这个分句
//（"was cold, in" / "Don't worry – she'll come round"），整串不是宾语；连一个字母
// 数字都没有的 token（单独的 "-"）同理。撇号、连字符在词内照常（"John's"、"two-year-old"）。
bool interposed_object_token_ok(std::string_view token) {
  static constexpr std::string_view kBreaks[] = {",", ";", ":", "!", "?", "\"", "(", ")", "[", "]",
                                                 "\u201c", "\u201d", "\u2013", "\u2014", "\u2026"};
  if (token.empty() || token.back() == '.') return false;
  for (std::string_view mark : kBreaks) {
    if (token.find(mark) != std::string_view::npos) return false;
  }
  for (unsigned char c : token) {
    if (std::isalnum(c) || c >= 0x80) return true;
  }
  return false;
}

// 语言为 [rule_language] 的规则能否接在语言为 [chain_language] 的链上：链首（-1）看
// [allowed] 掩码，之后只接同一门语言。下标超出掩码位宽的语言恒允许起手。
bool language_admits(int chain_language, int rule_language, uint64_t allowed) {
  if (chain_language >= 0) return rule_language == chain_language;
  return rule_language >= 64 || ((allowed >> rule_language) & 1) != 0;
}
}  // namespace

uint64_t Deinflector::resolve_condition(const std::string& name) const {
  auto it = condition_bits_.find(name);
  return (it != condition_bits_.end()) ? it->second : 0;
}

uint64_t Deinflector::resolve_conditions(const std::vector<std::string>& names) const {
  uint64_t result = 0;
  for (const auto& name : names) {
    result |= resolve_condition(name);
  }
  return result;
}

int Deinflector::add_group(const TransformGroup& group) {
  groups_.push_back(group);
  return static_cast<int>(groups_.size() - 1);
}

// 同一门语言的短语动词配置可能分散在多份文件里（en.json 带词表与宾语插入规则，
// en_irregular.json 只给动词组打 phrasalVerb 标记），且 manifest 顺序不保证谁先加载：
// 这里按语言名取/建槽位，规则只记下标，词表晚到也能对上。
int Deinflector::phrasal_lang_index(const std::string& lang) {
  for (size_t i = 0; i < phrasal_langs_.size(); i++) {
    if (phrasal_langs_[i].lang == lang) return static_cast<int>(i);
  }
  phrasal_langs_.push_back({.lang = lang});
  return static_cast<int>(phrasal_langs_.size() - 1);
}

// 同一门语言的规则可能分在多份文件里（en.json / en_irregular.json 的 language 都是
// "en"），按归一后的标签取 / 建下标。
int Deinflector::language_index(const std::string& primary) {
  const int existing = language_id(primary);
  if (existing >= 0) return existing;
  languages_.push_back(primary);
  pos_to_condition_by_language_.emplace_back();
  next_condition_bit_by_language_.push_back(0);
  return static_cast<int>(languages_.size() - 1);
}

int Deinflector::language_id(std::string_view primary) const {
  for (size_t i = 0; i < languages_.size(); i++) {
    if (languages_[i] == primary) return static_cast<int>(i);
  }
  return -1;
}

void Deinflector::load_transforms_json(const std::string& json) {
  fushidicts_json::Descriptor descriptor;
  auto ec = glz::read<glz::opts{.error_on_unknown_keys = false}>(descriptor, json);
  if (ec) {
    LOGE("failed to parse transforms JSON: %s", glz::format_error(ec, json).c_str());
    return;
  }

  const std::string& lang = descriptor.language;
  const int language = language_index(fushi::primary_language_tag(lang));

  // Per-language bit allocation (persisted across multi-file languages like en + en_irregular)
  int& next_bit = next_condition_bit_by_language_[static_cast<size_t>(language)];
  auto allocate_bit = [&]() -> uint64_t {
    // 最高位是 fushi::kRequiresPartOfSpeechBit，不分给词性条件。
    if (next_bit >= fushi::kRequiresPartOfSpeechBitIndex) {
      LOGW("language '%s' exceeds 63 condition bits, extra conditions ignored", lang.c_str());
      return 0;
    }
    return uint64_t{1} << next_bit++;
  };

  for (const auto& [key, cond] : descriptor.conditions) {
    std::string qualified = lang + ":" + key;
    if (condition_bits_.find(qualified) == condition_bits_.end()) {
      condition_bits_[qualified] = allocate_bit();
    }
  }

  // Expand sub-conditions (iterative fixed-point)
  bool changed = true;
  int iterations = 0;
  static constexpr int kMaxExpansionIterations = 100;
  while (changed && iterations < kMaxExpansionIterations) {
    changed = false;
    ++iterations;
    for (const auto& [key, cond] : descriptor.conditions) {
      if (cond.subConditions.empty()) continue;
      std::string qualified = lang + ":" + key;
      uint64_t expanded = condition_bits_[qualified];
      for (const auto& sub : cond.subConditions) {
        expanded |= resolve_condition(lang + ":" + sub);
      }
      if (expanded != condition_bits_[qualified]) {
        condition_bits_[qualified] = expanded;
        changed = true;
      }
    }
  }
  if (iterations >= kMaxExpansionIterations) {
    LOGW("language '%s': sub-condition expansion hit iteration limit, possible cycle", lang.c_str());
  }

  // 每门语言的条件位都从 bit 0 起独立分配，因此按语言单独建一份 POS → bits 表供
  // Lookup::filter_by_pos 按还原链语言查询（避免他语言同名 POS 如 "n" 与本语言另一条件
  // 撞位）。无语言上下文的旧调用（如跨语言重定向比对）退回合并表 pos_to_condition_cache_。
  auto& lang_pos_cache = pos_to_condition_by_language_[static_cast<size_t>(language)];
  for (const auto& [key, _] : descriptor.conditions) {
    std::string qualified = lang + ":" + key;
    const uint64_t bits = condition_bits_[qualified];
    pos_to_condition_cache_[key] |= bits;
    lang_pos_cache[key] |= bits;
  }

  // 短语动词词表（Yomitan phrasalVerbParticles / phrasalVerbPrepositions）
  if (descriptor.phrasalVerbs.has_value()) {
    const auto& pv = *descriptor.phrasalVerbs;
    const uint64_t out_bits = resolve_condition(lang + ":" + pv.condition);
    if (out_bits == 0) {
      LOGW("language '%s': phrasalVerbs.condition '%s' is not a declared condition", lang.c_str(),
           pv.condition.c_str());
    }
    PhrasalLanguage& pl = phrasal_langs_[phrasal_lang_index(lang)];
    pl.language = language;
    pl.conditions_out = out_bits;
    pl.open_conditions_out = 0;
    for (const auto& [key, cond] : descriptor.conditions) {
      for (const auto& sub : cond.subConditions) {
        if (sub == pv.condition) pl.open_conditions_out |= resolve_condition(lang + ":" + key);
      }
    }
    for (const auto& w : pv.particles) {
      pl.particles.insert(w);
      pl.words.insert(w);
    }
    for (const auto& w : pv.prepositions) {
      pl.words.insert(w);
    }
    pl.interposed_max_words = pv.interposedMaxWords;
    for (const auto& w : pv.interposedHeadExclude) pl.interposed_head_exclude.insert(ascii_lower(w));
    for (const auto& w : pv.interposedObjectExclude) pl.interposed_object_exclude.insert(ascii_lower(w));
    for (const auto& w : pv.phraseHeadExclude) pl.phrase_head_exclude.insert(ascii_lower(w));
  }

  // 代词换占位词词表：同一个代词可能出现在几组里（"her" 既是宾格又是所有格），
  // 占位词按组的先后并起来、去重。
  if (!descriptor.phrasePlaceholders.empty()) {
    PhrasalLanguage& pl = phrasal_langs_[phrasal_lang_index(lang)];
    pl.language = language;
    for (const auto& group : descriptor.phrasePlaceholders) {
      for (const auto& form : group.forms) {
        auto& list = pl.placeholder_forms[form];
        for (const auto& placeholder : group.placeholders) {
          const bool seen = std::any_of(list.begin(), list.end(),
                                        [&](const Placeholder& p) { return p.text == placeholder; });
          if (!seen) list.push_back({.text = placeholder, .requires_following_word = group.requiresFollowingWord});
        }
      }
    }
  }

  // Load transform rules
  for (const auto& [transform_key, transform] : descriptor.transforms) {
    int group_id = add_group({.name = transform.name, .description = transform.description});
    const int phrasal_lang = transform.phrasalVerb ? phrasal_lang_index(lang) : -1;
    const int head_lang = transform.phraseHead ? phrasal_lang_index(lang) : -1;

    for (const auto& rule : transform.rules) {
      uint64_t cond_in = 0;
      for (const auto& c : rule.conditionsIn) {
        cond_in |= resolve_condition(lang + ":" + c);
      }
      uint64_t cond_out = 0;
      for (const auto& c : rule.conditionsOut) {
        cond_out |= resolve_condition(lang + ":" + c);
      }
      if (rule.requiresPartOfSpeech) cond_out |= fushi::kRequiresPartOfSpeechBit;

      if (rule.type == "suffix") {
        auto& vec = suffix_transforms_[rule.fromSuffix];
        vec.push_back({.from = rule.fromSuffix, .to = rule.toSuffix,
                       .conditions_in = cond_in, .conditions_out = cond_out,
                       .group_id = group_id, .is_whole_word = false,
                       .language = language, .phrasal_lang = phrasal_lang, .head_lang = head_lang,
                       .stem_exclude = rule.stemExclude.empty() ? nullptr
                                                                : compile_stem_pattern(rule.stemExclude, lang)});
        size_t len = utf8::distance(rule.fromSuffix.begin(), rule.fromSuffix.end());
        max_suffix_length_ = std::max(max_suffix_length_, len);
      } else if (rule.type == "prefix") {
        auto& vec = prefix_transforms_[rule.fromPrefix];
        vec.push_back({.from = rule.fromPrefix, .to = rule.toPrefix,
                       .conditions_in = cond_in, .conditions_out = cond_out,
                       .group_id = group_id, .language = language,
                       .stem_exclude = rule.stemExclude.empty() ? nullptr
                                                                : compile_stem_pattern(rule.stemExclude, lang)});
        size_t len = utf8::distance(rule.fromPrefix.begin(), rule.fromPrefix.end());
        max_prefix_length_ = std::max(max_prefix_length_, len);
      } else if (rule.type == "wholeWord") {
        if (transform.blocksRegular) {
          irregular_forms_[rule.from].push_back({.language = language, .conditions_in = cond_in});
        }
        auto& vec = suffix_transforms_[rule.from];
        vec.push_back({.from = rule.from, .to = rule.to,
                       .conditions_in = cond_in, .conditions_out = cond_out,
                       .group_id = group_id, .is_whole_word = true,
                       .language = language, .phrasal_lang = phrasal_lang, .head_lang = head_lang});
        size_t len = utf8::distance(rule.from.begin(), rule.from.end());
        max_suffix_length_ = std::max(max_suffix_length_, len);
      } else if (rule.type == "phrasalVerbInterposedObject") {
        PhrasalLanguage& pl = phrasal_langs_[phrasal_lang_index(lang)];
        pl.language = language;
        pl.interposed.push_back({.conditions_in = cond_in, .conditions_out = cond_out, .group_id = group_id});
      } else if (rule.type == "phrasePlaceholder") {
        PhrasalLanguage& pl = phrasal_langs_[phrasal_lang_index(lang)];
        pl.language = language;
        pl.placeholder_rules.push_back({.conditions_in = cond_in, .conditions_out = cond_out, .group_id = group_id});
      }
    }
  }
}

std::shared_ptr<const std::regex> Deinflector::compile_stem_pattern(const std::string& pattern,
                                                                     const std::string& lang) {
  auto it = stem_patterns_.find(pattern);
  if (it != stem_patterns_.end()) return it->second;
  std::shared_ptr<const std::regex> compiled;
  try {
    compiled = std::make_shared<const std::regex>(pattern, std::regex::ECMAScript | std::regex::optimize);
  } catch (const std::regex_error& e) {
    LOGE("language '%s': invalid stemExclude pattern '%s': %s", lang.c_str(), pattern.c_str(), e.what());
  }
  stem_patterns_.emplace(pattern, compiled);
  return compiled;
}

// 规则的正字法约束（BUG-5904）。Yomitan 的英语规则只按后缀剥，词形对不对全靠词典词条
// 自带的词性兜底（past 要求 v、comparative 要求 adj）。整本无词性的词典（ECDICT、MDX /
// StarDict 等）被当成词性通配，这层兜底不存在，于是任何恰好是词条的剥离结果都会冒出来：
// used → us（ed → ''）、bigger → bigg（er → ''）/ bigge（er → e）。
//
// 这几个结果不是「词性不对」，而是**拼写上不可能**：单音节「辅音 + 单元音 + 单辅音」的
// 词加 -ed / -er 时末辅音必须双写（us → ussed、big → bigger），所以 used 不可能来自 us；
// bigger 里的 gg 已由双写规则（gger → g）解释，单音节原形不会自带一个双写的非 f/l/s/z
// 辅音（少数真词 add / egg / err / odd … 在 en.json 里作 wholeWord 例外）；
// 短元音的双写辅音后也不会再跟表长元音的不发音 e。这些约束写在规则数据的 stemExclude
// 里（en.json），这里只负责执行：还原出的词形整串匹配即拒绝。与词性无关，所以对带词性
// 的词典同样成立。
// 不规则形挡掉规则剥法（BUG-6178，形态学的 blocking）。has / was / is 在 en_irregular.json
// 里是 have / be 的不规则形，可它们恰好以 -s 结尾，3sg 的规则 -s 又把它们剥成 ha / wa / i：
// hasn't → has →(3sg) ha。一个词形既已登记为某原形的不规则屈折，同类屈折就不会再由规则
// 构成它（英语没有「ha 的第三人称单数是 has」）。只挡同语言、输入条件相交的后缀规则：
// 名词复数（does → doe 雌鹿复数）、别的词性不受影响。真有两读的组不打标记：不规则复数
// （axes 既是 axis 也是 axe 的复数）、en.json 的双写拼写例外（putting 既是 putt 也是 put
// 的 -ing）。
bool Deinflector::blocked_by_irregular(std::string_view word, const SuffixRule& rule) const {
  if (rule.is_whole_word || irregular_forms_.empty()) return false;
  const auto it = irregular_forms_.find(std::string(word));
  if (it == irregular_forms_.end()) return false;
  return std::ranges::any_of(it->second, [&](const IrregularForm& f) {
    return f.language == rule.language && (f.conditions_in & rule.conditions_in) != 0;
  });
}

bool Deinflector::stem_admitted(const SuffixRule& rule, const std::string& stem) {
  return rule.stem_exclude == nullptr || !std::regex_match(stem, *rule.stem_exclude);
}

bool Deinflector::stem_admitted(const PrefixRule& rule, const std::string& stem) {
  return rule.stem_exclude == nullptr || !std::regex_match(stem, *rule.stem_exclude);
}

uint64_t Deinflector::pos_to_conditions(const std::vector<std::string>& part_of_speech, int language) const {
  const auto& table = (language >= 0 && static_cast<size_t>(language) < pos_to_condition_by_language_.size())
                          ? pos_to_condition_by_language_[static_cast<size_t>(language)]
                          : pos_to_condition_cache_;
  uint64_t result = 0;
  for (const auto& p : part_of_speech) {
    if (p == "*") {
      // Simple dictionaries (MDX / StarDict / DSL) carry no per-term part of
      // speech, so their terms are stored with the wildcard rule "*". Returning
      // all condition bits makes filter_by_pos keep them for ANY deinflected
      // lookup (its `(dict_conditions & d.conditions) == 0` erase test can never
      // fire), instead of dropping every inflected-form hit. Yomitan term banks
      // carry real POS tags and never use "*", so they are unaffected.
      return ~uint64_t{0};
    }
    if (const auto it = table.find(p); it != table.end()) {
      result |= it->second;
    }
  }
  return result;
}

uint64_t Deinflector::rules_to_conditions(std::string_view rules, int language) const {
  const auto& table = (language >= 0 && static_cast<size_t>(language) < pos_to_condition_by_language_.size())
                          ? pos_to_condition_by_language_[static_cast<size_t>(language)]
                          : pos_to_condition_cache_;
  // istringstream >> std::string 在 "C" locale 下以这六个字符为分隔（std::isspace）。
  constexpr std::string_view kSpace = " \t\n\v\f\r";
  uint64_t result = 0;
  std::string token;
  std::size_t pos = 0;
  while (true) {
    const std::size_t begin = rules.find_first_not_of(kSpace, pos);
    if (begin == std::string_view::npos) break;
    std::size_t end = rules.find_first_of(kSpace, begin);
    if (end == std::string_view::npos) end = rules.size();
    const std::string_view tok = rules.substr(begin, end - begin);
    if (tok == "*") {
      return ~uint64_t{0};  // 通配：见 pos_to_conditions
    }
    token.assign(tok);
    if (const auto it = table.find(token); it != table.end()) {
      result |= it->second;
    }
    pos = end;
  }
  return result;
}

std::vector<DeinflectionResult> Deinflector::deinflect(const std::string& text, uint64_t allowed_languages) const {
  std::vector<DeinflectionResult> results;
  std::vector<TransformGroup> trace;
  deinflect_recursive(text, 0, trace, results, 0, -1, allowed_languages, false);
  return results;
}

void Deinflector::deinflect_recursive(const std::string& text, uint64_t conditions,
                                      std::vector<TransformGroup>& trace,
                                      std::vector<DeinflectionResult>& results,
                                      int depth, int language, uint64_t allowed_languages,
                                      bool phrase_only) const {
  size_t text_len = utf8::distance(text.begin(), text.end());
  if (text_len == 0) return;
  if (depth > kMaxRecursionDepth) return;
  // 链上走过短语还原（首词变形 / 宾语插入 / 代词占位）的候选串必须仍是多词：短语还原
  // 是为了够到多词词条，之后再被整串前缀规则剥成单词（"won't I?" → "will I" → "I"、
  // "would even" → "will even" → "even"）就只剩把助动词后面那个词顶到首条的噪声。
  // 单词串也不再往下展开：后缀 / 前缀规则都不会把它变回多词。
  if (phrase_only && text.find(' ') == std::string::npos) return;

  results.emplace_back(text, conditions, trace, language);

  if (text_len == 1) return;

  // Suffix matching: scan from longest to shortest
  // 后缀规则剥的是末词（见 blocked_by_irregular）。
  const std::string_view last_word = [&] {
    const std::string_view t(text);
    const std::size_t sp = t.rfind(' ');
    return sp == std::string_view::npos ? t : t.substr(sp + 1);
  }();
  size_t start = std::min(max_suffix_length_, text_len);
  auto prefix_it = text.begin();
  utf8::advance(prefix_it, text_len - start, text.end());

  for (size_t i = start; i > 0; i--) {
    std::string suffix(prefix_it, text.end());
    auto it = suffix_transforms_.find(suffix);
    if (it != suffix_transforms_.end()) {
      std::string prefix(text.begin(), prefix_it);
      for (const auto& rule : it->second) {
        if (rule.is_whole_word && !prefix.empty()) continue;
        if (!language_admits(language, rule.language, allowed_languages)) continue;
        if (!admits(conditions, rule.conditions_in)) continue;
        if (blocked_by_irregular(last_word, rule)) continue;
        std::string transformed = prefix + rule.to;
        if (!stem_admitted(rule, transformed)) continue;
        trace.push_back(groups_[rule.group_id]);
        deinflect_recursive(transformed, chain(conditions, rule.conditions_out), trace, results, depth + 1,
                            rule.language, allowed_languages, phrase_only);
        trace.pop_back();
      }
    }
    if (i > 1) {
      utf8::next(prefix_it, text.end());
    }
  }

  // Prefix matching
  if (max_prefix_length_ > 0) {
    size_t prefix_scan = std::min(max_prefix_length_, text_len - 1);
    auto end_it = text.begin();

    for (size_t i = 1; i <= prefix_scan; i++) {
      utf8::next(end_it, text.end());
      std::string prefix(text.begin(), end_it);
      auto it = prefix_transforms_.find(prefix);
      if (it != prefix_transforms_.end()) {
        std::string remainder(end_it, text.end());
        for (const auto& rule : it->second) {
          if (!language_admits(language, rule.language, allowed_languages)) continue;
          if (!admits(conditions, rule.conditions_in)) continue;
          std::string transformed = rule.to + remainder;
          if (!stem_admitted(rule, transformed)) continue;
          trace.push_back(groups_[rule.group_id]);
          deinflect_recursive(transformed, chain(conditions, rule.conditions_out), trace, results, depth + 1,
                              rule.language, allowed_languages, phrase_only);
          trace.pop_back();
        }
      }
    }
  }

  // 短语动词（放在最后、同样参与递归链：宾语插入 → 动词头还原 → …）
  if (!phrasal_langs_.empty()) {
    deinflect_phrasal(text, conditions, trace, results, depth, language, allowed_languages);
  }
}

// 短语动词还原（BUG-2549）。Yomitan english-transforms.js 的两类 `other` 规则的
// 等价实现——JSON 表达不了正则，所以词表进数据、匹配进引擎：
//
//   1) 动词头变形：`^\w*<inflected> (?:WORDS)` → 把第一个空格前的动词头单独过一遍
//      打了 phrasalVerb 标记的 suffix/wholeWord 规则，小品词原样接回去，输出条件
//      是 phrasalVerbs.condition（en: v_phr_base）。"gave up" → "give up"、"walked away"
//      → "walk away"。Yomitan 只给 past/ing/3sg 三组生成，这里由数据标记决定，
//      en_irregular.json 的动词组也打了标记，所以替补形一样能还原。
//   2) 宾语插入：`^\w* (?:(?!\b(WORDS)\b).)+ (?:PARTICLES)` → 动词头之后、第一个
//      小品词之前若夹着一段不含任何短语动词用词的宾语，把宾语抠掉。"picked it up"
//      → "picked up"（条件 v_phr_infl），再由 1) 链到 "pick up"。
//
// 与 Yomitan 的两处刻意差异：小品词按**整个空格分隔的 token** 匹配（Yomitan 的正则
// 不封尾，"gave upstairs" 也会被当成 "gave up…"）；动词头的 prefix 规则不参与
// （"will give up" 这种整串前缀由主循环的 prefix 匹配处理，不必重复）。
void Deinflector::deinflect_phrasal(const std::string& text, uint64_t conditions,
                                    std::vector<TransformGroup>& trace,
                                    std::vector<DeinflectionResult>& results,
                                    int depth, int language, uint64_t allowed_languages) const {
  const size_t sp = text.find(' ');
  if (sp == std::string::npos || sp == 0 || sp + 1 >= text.size()) return;
  const std::string head = text.substr(0, sp);
  const std::string tail = text.substr(sp + 1);
  const std::string next = tail.substr(0, tail.find(' '));
  if (next.empty()) return;

  for (size_t li = 0; li < phrasal_langs_.size(); li++) {
    const PhrasalLanguage& pl = phrasal_langs_[li];
    if (!language_admits(language, pl.language, allowed_languages)) continue;
    const bool next_is_phrasal_word = pl.words.count(next) > 0;

    // 1) 首词变形：与主循环同一套后缀扫描，只放行本语言打了标记的规则。
    //    不要求下一个词是小品词：动词起头的多词词条（"broke the ice" → "break the ice"、
    //    "is in error" → "be in error"、"knew no bounds" → "know no bounds"）同样只有
    //    首词带屈折，主循环的整串后缀扫描够不到它。phrasalVerb 组输出 v_phr_base（v_phr 的
    //    子条件，不满足屈折组的输入条件，所以首词不会被剥两次），只有自带
    //    动词词性（或无词性）的词条收得下；phraseHead 组（名词复数）输出规则自己的条件
    //    （ns），"birds of prey" → "bird of prey" 只落到名词词条上。
    //    phraseHeadExclude 里的首词（否定 do 助动词）不做首词变形。
    if (pl.phrase_head_exclude.count(ascii_lower(head)) == 0) {
      const size_t head_len = utf8::distance(head.begin(), head.end());
      const size_t start = std::min(max_suffix_length_, head_len);
      auto prefix_it = head.begin();
      utf8::advance(prefix_it, head_len - start, head.end());
      for (size_t i = start; i > 0; i--) {
        std::string suffix(prefix_it, head.end());
        auto it = suffix_transforms_.find(suffix);
        if (it != suffix_transforms_.end()) {
          std::string prefix(head.begin(), prefix_it);
          for (const auto& rule : it->second) {
            const bool verb_head = rule.phrasal_lang == static_cast<int>(li);
            const bool noun_head = rule.head_lang == static_cast<int>(li);
            if (!verb_head && !noun_head) continue;
            if (rule.is_whole_word && !prefix.empty()) continue;
            // 链上的条件说的是上一步改过的那个词。主循环的后缀规则剥的是末词，这里改的是
            // 首词（至少两个 token，不是同一个词）。屈折组输出 v_base 后不再满足屈折组的
            // 输入条件（BUG-6173，挡住 singing → s 这种同一个词剥两次），可末词刚剥成动词
            // 原形并不妨碍首词再还原："made the front pages" →(末词 -s) "made the front page"
            // →(首词 irregular past) "make the front page"。所以首词还没还原过（条件里不带
            // 首词输出位 pl.conditions_out，en: v_phr_base）、且上一步把末词剥成了本规则输出的
            // 那类原形时，照样放行——与修前 v → v 时的放行范围相同，只少了首词剥两次。
            const bool head_untouched = (conditions & pl.conditions_out) == 0;
            const bool tail_reduced_alike =
                (conditions & rule.conditions_out & ~fushi::kRequiresPartOfSpeechBit) != 0;
            if (!admits(conditions, rule.conditions_in) && !(verb_head && head_untouched && tail_reduced_alike)) {
              continue;
            }
            if (blocked_by_irregular(head, rule)) continue;
            if (!stem_admitted(rule, prefix + rule.to)) continue;
            std::string transformed = prefix + rule.to + " " + tail;
            // 动词头输出的是规则自己输出条件在短语格里的对应：规则输出原形（en: v_base，屈折组）
            // → phrasalVerbs.condition（en: v_phr_base），首词不再剥第二次；规则输出的是没定型的
            // 动词（en: v，否定缩约 wasn't → was）→ 上级条件（en: v_phr，含 v_phr_infl），首词还能
            // 再走一步屈折还原（was around → be around，BUG-6214），与主循环里 wasn't → was → be
            // 的链一致。名词头输出规则自己的条件。
            const uint64_t rule_out_pos = rule.conditions_out & ~fushi::kRequiresPartOfSpeechBit;
            const bool head_still_open = pl.open_conditions_out != 0 &&
                                         (rule_out_pos & pl.open_conditions_out) == pl.open_conditions_out;
            const uint64_t out = verb_head
                ? (head_still_open ? pl.open_conditions_out : pl.conditions_out) |
                      (rule.conditions_out & fushi::kRequiresPartOfSpeechBit)
                : rule.conditions_out;
            trace.push_back(groups_[rule.group_id]);
            deinflect_recursive(transformed, chain(conditions, out),
                                trace, results, depth + 1, pl.language, allowed_languages, true);
            trace.pop_back();
          }
        }
        if (i > 1) {
          utf8::next(prefix_it, head.end());
        }
      }
    }

    // 2) 宾语插入：tail 的 token 从头数，遇到的第一个短语动词用词必须是小品词，
    //    且它前面至少有一个 token（宾语）。
    //    宾语另受 interposed* 约束（BUG-6171）：词数上限、动词头 / 宾语排除词表、宾语
    //    不跨句读标点（见 interposed_object_token_ok）。
    if (!next_is_phrasal_word && !pl.interposed.empty() &&
        pl.interposed_head_exclude.count(ascii_lower(head)) == 0) {
      size_t pos = 0;
      size_t particle_start = std::string::npos;
      size_t object_words = 0;
      while (pos < tail.size()) {
        size_t end = tail.find(' ', pos);
        if (end == std::string::npos) end = tail.size();
        const std::string token = tail.substr(pos, end - pos);
        if (pl.words.count(token) > 0) {
          if (pl.particles.count(token) > 0) particle_start = pos;
          break;
        }
        if (!interposed_object_token_ok(token) || pl.interposed_object_exclude.count(ascii_lower(token)) > 0 ||
            (pl.interposed_max_words > 0 && ++object_words > pl.interposed_max_words)) {
          break;
        }
        pos = end + 1;
      }
      if (particle_start != std::string::npos && particle_start > 0) {
        for (const auto& rule : pl.interposed) {
          if (!admits(conditions, rule.conditions_in)) continue;
          std::string transformed = head + " " + tail.substr(particle_start);
          trace.push_back(groups_[rule.group_id]);
          deinflect_recursive(transformed, chain(conditions, rule.conditions_out), trace, results, depth + 1,
                              pl.language, allowed_languages, true);
          trace.pop_back();
        }
      }
    }

    // 3) 代词换占位词：见 deinflect_placeholders。
    if (!pl.placeholder_forms.empty()) {
      deinflect_placeholders(pl, text, conditions, trace, results, depth, allowed_languages);
    }
  }
}

// 代词 / 所有格换回词头里的占位词。词典把带宾语或所有格的习语收成占位形（LDOCE
// "cover your tracks" / "drive somebody to distraction" / "in somebody's power"，
// wiktionary "lose one's cool"），原文里那个位置是具体代词（"cover his tracks"、
// "drove me to distraction"），哪条后缀规则都还原不到。词表在 transforms JSON 顶层
// `phrasePlaceholders`：每组列出原文代词（forms）与可换成的占位词（placeholders），
// 不同词典用不同占位写法，所以一个代词换出全部占位词、各查一遍。
//
// 约束：首个 token 不换（占位词不会是词头首词，"my word" 之类也不该变）；一条串最多
// 换前 kMaxPlaceholderSlots 个代词位、每条链只换一轮（trace 里已有本组就不再换），
// 扇出因此有上界。换完的串照常递归，后面仍可接首词变形（"covered his tracks" →
// "covered your tracks" → "cover your tracks"）。条件原样传下去：换代词不改变词性。
void Deinflector::deinflect_placeholders(const PhrasalLanguage& pl, const std::string& text,
                                         uint64_t conditions, std::vector<TransformGroup>& trace,
                                         std::vector<DeinflectionResult>& results, int depth,
                                         uint64_t allowed_languages) const {
  for (const auto& applied : trace) {
    for (const auto& rule : pl.placeholder_rules) {
      if (applied.name == groups_[rule.group_id].name) return;
    }
  }

  std::vector<std::string> tokens;
  for (size_t pos = 0; pos <= text.size();) {
    size_t end = text.find(' ', pos);
    if (end == std::string::npos) end = text.size();
    tokens.emplace_back(text.substr(pos, end - pos));
    pos = end + 1;
  }
  if (tokens.size() < 2) return;

  std::vector<size_t> slots;
  for (size_t i = 1; i < tokens.size() && slots.size() < kMaxPlaceholderSlots; i++) {
    if (pl.placeholder_forms.count(tokens[i]) > 0) slots.push_back(i);
  }
  if (slots.empty()) return;

  for (const auto& rule : pl.placeholder_rules) {
    if (!admits(conditions, rule.conditions_in)) continue;
    const uint64_t next_conditions = rule.conditions_out != 0 ? chain(conditions, rule.conditions_out) : conditions;
    // 每个代词位的取值：0 = 保留原词，k = 第 k 个占位词。占位词表里与原词相同的那项
    // （"your" 的占位词里就有 "your"）不进 choices：它与「保留原词」是同一个串，放进来
    // 会让 (恒等, k) 与 (0, k) 生成同一串、重复递归。这样每个非全 0 组合都至少换掉一个
    // 词且两两生成的串不同；全保留的组合由里程表从 1 起步跳过。
    std::vector<std::vector<std::string>> choices;
    for (size_t slot : slots) {
      const bool last = slot + 1 == tokens.size();
      auto& list = choices.emplace_back();
      for (const auto& p : pl.placeholder_forms.at(tokens[slot])) {
        if (last && p.requires_following_word) continue;
        if (p.text == tokens[slot]) continue;
        list.push_back(p.text);
      }
    }
    std::vector<size_t> pick(slots.size(), 0);
    while (true) {
      size_t k = 0;
      while (k < pick.size() && ++pick[k] > choices[k].size()) pick[k++] = 0;
      if (k == pick.size()) break;
      std::vector<std::string> out = tokens;
      for (size_t j = 0; j < slots.size(); j++) {
        if (pick[j] != 0) out[slots[j]] = choices[j][pick[j] - 1];
      }
      std::string transformed = out[0];
      for (size_t j = 1; j < out.size(); j++) transformed += " " + out[j];
      trace.push_back(groups_[rule.group_id]);
      deinflect_recursive(transformed, next_conditions, trace, results, depth + 1, pl.language,
                          allowed_languages, true);
      trace.pop_back();
    }
  }
}
