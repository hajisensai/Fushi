#pragma once

#include <string>
#include <vector>

struct ImportResult {
  bool success = false;
  std::string title;
  size_t term_count = 0;
  size_t meta_count = 0;
  size_t kanji_count = 0;
  size_t freq_count = 0;
  size_t pitch_count = 0;
  size_t media_count = 0;
  std::string detected_type = "term";
  // Any term record carries a non-empty `rules` (part-of-speech) string.
  // Persisted next to blobs.bin as term_rules.flag (util/term_rules_flag.hpp);
  // false means the reader treats empty rules as the "*" wildcard.
  bool term_rules_present = false;
  // Any written glossary is a pure redirect: Yomitan dictionary deinflection
  // (`[[formOf, [rule...]], ...]`) or a Jitendex `redirect-glossary` link card
  // (util/redirect_glossary.hpp). Persisted as
  // redirect_glossary.flag; false lets Lookup skip per-glossary redirect
  // detection for this dictionary.
  bool redirect_glossary_present = false;
  std::vector<std::string> errors;
};

struct SimpleEntry {
  std::string headword;
  std::string definition;
};

namespace dictionary_importer {
// First entry of ImportResult::errors when an import failed because the volume
// it was writing to ran out of space (BUG-2952). A stable token, not prose:
// the Dart side matches on it to show a localized "free up storage" message.
inline constexpr const char* kStorageFullMarker = "FUSHI_ERR_STORAGE_FULL";

ImportResult import(const std::string& zip_path, const std::string& output_dir, bool low_ram = false,
                    const std::string& breadcrumb_dir = "");
ImportResult write_simple_dict(const std::string& title, const std::vector<SimpleEntry>& entries,
                               const std::string& output_dir, const std::string& styles_css = "");

// 已导入词典 styles.css 首行「已内联样式表」标记的存量迁移。
//
// MDX 导入把释义 <link href="x.css"> 指向的散 css 内联进 styles.css，并在它第一行写
//   /* fushi-inlined-stylesheets: ["x.css"] */
// （格式见 importer.cpp 的 inlined_stylesheets_marker），弹窗据此跳过这些 <link>，不再去
// 媒体库取一个不存在的文件。标记之前导入的词典由这里补写：按导入同口径扫带 <link 的记录
// （至多 50 条）得到样式表名，去掉媒体库里取得到的（弹窗本来取得到，保持原行为），剩下的
// 写成标记插到 styles.css 开头（临时文件 + 改名替换）。
//
// 返回：1 = 这次补写了标记；0 = 无需处理（没有 styles.css，或第一行已是标记——每次启动
// 都调，这一支只读一个文件）；2 = 不适用（不是简单词典：Yomitan 等，styles.css 原样不动）；
// -1 = 读不了 / 写不了（styles.css 原样不动，下次再试）。
// 标记在下一次装载该词典（add_term_dict 读 styles.css）时生效。没有记录带 <link 的词典
// 要解压扫完整本，只在后台线程 / isolate 上调。
int ensure_inlined_stylesheets_marker(const std::string& dict_dir);

// 上面那行标记（不含换行）：[names] 规范化（去首尾空白、反斜杠转 /、去开头的 ./ 与 /）、
// 去重、保序，写成 JSON 字符串数组，`/` 一律转义成 `\/`。导入与迁移都用它。
std::string inlined_stylesheets_marker_line(const std::vector<std::string>& names);
};
