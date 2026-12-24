#include "yomitan_parser.hpp"

#include <fstream>
#include <iterator>
#include <string>
#include <string_view>
#include <variant>

#include "../util/fs_utf8.hpp"

JsonText JsonText::from_raw(std::string_view raw) {
  if (raw.contains('\\')) {
    std::string quoted;
    quoted.reserve(raw.size() + 2);
    quoted.append("\"").append(raw).append("\"");
    auto decoded = std::make_unique<std::string>();
    if (!glz::read_json(*decoded, quoted)) {
      JsonText text(*decoded);
      text.owned_ = std::move(decoded);
      return text;
    }
  }
  return JsonText(raw);
}

template <>
struct glz::meta<Index> {
  using T = Index;
  static constexpr auto value =
      object("title", &T::title, "revision", &T::revision, "format", &T::format, "isUpdatable", &T::isUpdatable,
             "indexUrl", &T::indexUrl, "downloadUrl", &T::downloadUrl, "sourceLanguage", &T::sourceLanguage,
             "targetLanguage", &T::targetLanguage);
};

template <>
struct glz::meta<Term> {
  using T = Term;
  static constexpr auto value =
      array(&T::expression, &T::reading, &T::definition_tags, &T::rules, &T::score, &T::glossary, &T::sequence,
            &T::term_tags);
};

template <>
struct glz::meta<Meta> {
  using T = Meta;
  static constexpr auto value = array(&T::expression, &T::mode, &T::data);
};

template <>
struct glz::meta<Kanji> {
  using T = Kanji;
  // [character, onyomi, kunyomi, tags, meanings[], stats{}]
  static constexpr auto value =
      array(&T::character, &T::onyomi, &T::kunyomi, &T::tags, &T::meanings, &T::stats);
};

template <>
struct glz::meta<Tag> {
  using T = Tag;
  static constexpr auto value = array(&T::name, &T::category, &T::order, &T::notes, &T::score);
};

namespace internal {
// 读侧的 Index：前六个键与 Index 同型，语言字段先收原始 JSON，
// 由 parse_index 只在它是非空字符串时落进 Index（Index 的 meta 只管写盘）。
struct RawIndex {
  JsonText title;
  int format = 3;
  JsonText revision;
  bool isUpdatable = false;
  JsonText indexUrl;
  JsonText downloadUrl;
  glz::raw_json_view sourceLanguage;
  glz::raw_json_view targetLanguage;
};

struct FrequencyValue {
  int value;
  std::optional<std::string> display_value;
};

struct RawFrequencyFlat {
  std::optional<JsonText> reading;
  int value;
  std::optional<std::string> display_value;
};

struct RawFrequency {
  std::optional<JsonText> reading;
  std::variant<int, FrequencyValue> frequency;
};

// 上游 79c55c2：position 可以是数字或 pattern 字符串（"heiban" 等）——此前 int
// 独取会让含 pattern 条目的整条 meta 记录解析失败、数字条目一起陪葬；nasal/
// devoice 按规格是数字或数组，归一成数组。
struct PitchesArray {
  std::variant<int, std::string> position;
  std::optional<std::variant<int, std::vector<int>>> nasal;
  std::optional<std::variant<int, std::vector<int>>> devoice;
};

struct RawPitch {
  JsonText reading;
  std::vector<PitchesArray> pitches;
};

struct TranscriptionsArray {
  JsonText ipa;
};

struct RawIPA {
  JsonText reading;
  std::vector<TranscriptionsArray> transcriptions;
};
};

template <>
struct glz::meta<internal::RawIndex> {
  using T = internal::RawIndex;
  static constexpr auto value =
      object("title", &T::title, "revision", &T::revision, "format", &T::format, "isUpdatable", &T::isUpdatable,
             "indexUrl", &T::indexUrl, "downloadUrl", &T::downloadUrl, "sourceLanguage", &T::sourceLanguage,
             "targetLanguage", &T::targetLanguage);
};

template <>
struct glz::meta<internal::RawFrequencyFlat> {
  using T = internal::RawFrequencyFlat;
  static constexpr auto value = object("reading", &T::reading, "value", &T::value, "displayValue", &T::display_value);
};

template <>
struct glz::meta<internal::FrequencyValue> {
  using T = internal::FrequencyValue;
  static constexpr auto value = object("value", &T::value, "displayValue", &T::display_value);
};

template <>
struct glz::meta<internal::RawFrequency> {
  using T = internal::RawFrequency;
  static constexpr auto value = object("reading", &T::reading, "frequency", &T::frequency);
};

template <>
struct glz::meta<internal::PitchesArray> {
  using T = internal::PitchesArray;
  static constexpr auto value = object("position", &T::position, "nasal", &T::nasal, "devoice", &T::devoice);
};

template <>
struct glz::meta<internal::RawPitch> {
  using T = internal::RawPitch;
  static constexpr auto value = object("reading", &T::reading, "pitches", &T::pitches);
};

template <>
struct glz::meta<internal::TranscriptionsArray> {
  using T = internal::TranscriptionsArray;
  static constexpr auto value = object("ipa", &T::ipa);
};

template <>
struct glz::meta<internal::RawIPA> {
  using T = internal::RawIPA;
  static constexpr auto value = object("reading", &T::reading, "transcriptions", &T::transcriptions);
};

namespace {
// 语言字段在源 index.json 里不是字符串（null / 数字 / 对象）时当缺席，不让整本导入
// 失败——此前这两个键是未知键、直接忽略，这里保持同样的宽容。空串也当缺席。
std::optional<std::string> optional_language(std::string_view raw) {
  if (raw.empty() || raw.front() != '"') return std::nullopt;
  std::string value;
  if (glz::read_json(value, raw)) return std::nullopt;
  if (value.empty()) return std::nullopt;
  return value;
}
}  // namespace

bool yomitan_parser::parse_index(std::string_view content, Index& out) {
  internal::RawIndex raw;
  if (auto error = glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = false}>(raw, content);
      error) {
    return false;
  }
  out.title = std::move(raw.title);
  out.format = raw.format;
  out.revision = std::move(raw.revision);
  out.isUpdatable = raw.isUpdatable;
  out.indexUrl = std::move(raw.indexUrl);
  out.downloadUrl = std::move(raw.downloadUrl);
  out.sourceLanguage = optional_language(raw.sourceLanguage.str);
  out.targetLanguage = optional_language(raw.targetLanguage.str);
  return true;
}

bool yomitan_parser::parse_term_bank(std::string_view content, std::vector<Term>& out) {
  auto error = glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = false}>(out, content);
  return !error;
}

bool yomitan_parser::parse_meta_bank(std::string_view content, std::vector<Meta>& out) {
  auto error = glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = false}>(out, content);
  return !error;
}

bool yomitan_parser::parse_tag_bank(std::string_view content, std::vector<Tag>& out) {
  auto error = glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = false}>(out, content);
  return !error;
}

bool yomitan_parser::parse_kanji_bank(std::string_view content, std::vector<Kanji>& out, size_t* skipped) {
  std::vector<glz::raw_json_view> raw;
  auto error = glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = false}>(raw, content);
  if (error) {
    return false;
  }
  size_t bad = 0;
  out.reserve(out.size() + raw.size());
  for (const auto& entry : raw) {
    Kanji kanji;
    // The views in [kanji] point into [content] (raw_json_view does too), so
    // they stay valid for the caller exactly as with the whole-bank read.
    auto entry_error =
        glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = false}>(kanji, entry.str);
    if (entry_error) {
      bad++;
      continue;
    }
    out.emplace_back(std::move(kanji));
  }
  if (skipped) *skipped = bad;
  return true;
}

bool yomitan_parser::parse_frequency(std::string_view content, ParsedFrequency& out) {
  internal::RawFrequencyFlat parsed_flat;
  auto error =
      glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = true}>(parsed_flat, content);
  if (!error) {
    out.reading = std::move(parsed_flat.reading).value_or(JsonText{});
    out.value = parsed_flat.value;
    out.display_value = parsed_flat.display_value.value_or(std::to_string(parsed_flat.value));
    return true;
  }

  int val;
  error = glz::read_json(val, content);
  if (error) {
    // 上游 fcea33f：有的频率词典把数值写成数字串（["語","freq","123"]），此前整条被丢。
    error = glz::read<glz::opt_on<glz::opts{}, glz::quoted_num_opt_tag{}>()>(val, content);
  }
  if (!error) {
    out.value = val;
    out.display_value = std::to_string(val);
    out.reading = {};
    return true;
  }

  internal::RawFrequency parsed;
  // 上游 01630e8：嵌套 object 变体与 flat 路径同样收紧——缺 frequency 键的畸形
  // 条目从「静默解析成 0」变为拒绝；displayValue 显式空串也如实保留。
  error = glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = true}>(parsed, content);
  if (error) {
    return false;
  }

  out.reading = std::move(parsed.reading).value_or(JsonText{});
  if (std::holds_alternative<int>(parsed.frequency)) {
    int freq = std::get<int>(parsed.frequency);
    out.value = freq;
    out.display_value = std::to_string(freq);
  } else {
    auto& freq = std::get<internal::FrequencyValue>(parsed.frequency);
    out.value = freq.value;
    out.display_value = freq.display_value.value_or(std::to_string(freq.value));
  }
  return true;
}

bool yomitan_parser::parse_pitch(std::string_view content, ParsedPitch& out) {
  internal::RawPitch parsed;
  auto error = glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = true}>(parsed, content);
  if (error) {
    return false;
  }

  auto to_number_array = [](const std::optional<std::variant<int, std::vector<int>>>& value) -> std::vector<int> {
    if (!value) {
      return {};
    }
    if (std::holds_alternative<int>(*value)) {
      return {std::get<int>(*value)};
    }
    return std::get<std::vector<int>>(*value);
  };

  out.reading = std::move(parsed.reading);
  for (auto& pitch : parsed.pitches) {
    ParsedAccent accent{.nasal = to_number_array(pitch.nasal), .devoice = to_number_array(pitch.devoice)};
    if (std::holds_alternative<int>(pitch.position)) {
      accent.position = std::get<int>(pitch.position);
    } else {
      accent.pattern = std::move(std::get<std::string>(pitch.position));
    }
    out.pitches.emplace_back(std::move(accent));
  }
  return true;
}

bool yomitan_parser::parse_ipa(std::string_view content, ParsedPitch& out) {
  internal::RawIPA parsed;
  auto error = glz::read<glz::opts{.error_on_unknown_keys = false, .error_on_missing_keys = false}>(parsed, content);
  if (error) {
    return false;
  }

  out.reading = std::move(parsed.reading);
  out.transcriptions.clear();
  out.transcriptions.reserve(parsed.transcriptions.size());
  for (auto& transcription : parsed.transcriptions) {
    out.transcriptions.push_back(std::move(transcription.ipa));
  }
  return true;
}

bool is_simple_dict(const std::string& dir) {
  std::ifstream in(fushi::fs_path(dir + "/index.json"), std::ios::binary);
  if (!in) return false;
  const std::string text((std::istreambuf_iterator<char>(in)), {});
  Index index;
  return !glz::read_json(index, text) && index.revision.empty();
}
