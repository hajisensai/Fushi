// 「点一个字 → 查哪个词」在空格分词文本（英语等拉丁文）上的取词规则。
//
// 日语分词器 [JapaneseLanguage.wordFromIndex] 从被点字起向后做词典最长匹配：
// 这对日文成立，对英文却会从单词中间起查——点 "world" 的 'r' 查的是 "rld…"，
// 匹配不到就退化成单个字母 'r'。截屏识字（字框按行宽等分估计，几乎总落在词中）
// 与悬浮字幕点词最容易踩到。
//
// 规则与视频字幕点词（`subtitleTranscriptLookupSpan`）同口径：拉丁单词字符先把
// 起点回退到词首，其余脚本起点就是被点字本身。
library;

import 'package:fushi_dictionary/fushi_dictionary.dart';

final RegExp _latinWordCharRegExp = RegExp(
  r'^[\p{Script=Latin}0-9]',
  unicode: true,
);

/// 组合附加符（NFD 的 é = e + U+0301）：本身不是拉丁脚本，但属于前一个字母。
final RegExp _combiningMarkRegExp = RegExp(r'^\p{M}', unicode: true);

/// 一个字位簇（或单个 UTF-16 码元）是否是「拉丁单词字符」：拉丁字母（含重音字母）
/// 或 ASCII 数字。CJK / 空白 / 标点恒为 false。
bool isLatinWordGrapheme(String grapheme) {
  if (grapheme.isEmpty) return false;
  return _latinWordCharRegExp.hasMatch(grapheme);
}

bool _isLatinWordUnit(String text, int i) {
  final String unit = text[i];
  return _latinWordCharRegExp.hasMatch(unit) ||
      _combiningMarkRegExp.hasMatch(unit);
}

/// 撇号类字符（ASCII ' / ‘ / ’ / ʼ），与 `assets/popup/selection.js` 的
/// `intraWordApostrophePattern` 同一集合。
const String _apostropheChars = "'\u2018\u2019\u02BC";

/// 英语缩合形 / 所有格撇号后面的固定后半截（don’t / it’s / I’d / I’m / they’re /
/// we’ve / you’ll）。
final RegExp _contractionTailRegExp = RegExp(
  r'^(?:s|t|d|m|re|ve|ll)$',
  caseSensitive: false,
);

/// BUG-6169：[start] 是 [units] 里一个已回退好的词首；它若是英语缩合形撇号的**后半截**
/// （don’t 的 t、it’s 的 s、they’re 的 re），把起点再退到撇号前那个词的词首（可连退：
/// shouldn’t’ve 的 ve -> shouldn），返回新的词首；不是则原样返回。
///
/// 词首回退本身刻意不跨撇号——法语 / 意大利语省音（l’homme、dell’arte）点后半截必须从
/// homme / arte 起查；它们的后半截是实词，不在 s t d m re ve ll 这张表里，不受影响。
/// [units] 是逐字（UTF-16 码元或字位簇）切开的整句，[isWordUnit] 判一个字是不是词内字符。
/// 与 `assets/popup/selection.js` / `assets/reader_engine/selection.js` 的
/// `contractionHeadStart` 同一规则。
int backOverContractionTails(
  List<String> units,
  int start,
  bool Function(String unit) isWordUnit,
) {
  int result = start;
  while (result >= 2 &&
      _apostropheChars.contains(units[result - 1]) &&
      isWordUnit(units[result - 2])) {
    int end = result;
    while (end < units.length && isWordUnit(units[end])) {
      end++;
    }
    if (!_contractionTailRegExp.hasMatch(units.sublist(result, end).join())) {
      break;
    }
    int head = result - 2;
    while (head > 0 && isWordUnit(units[head - 1])) {
      head--;
    }
    result = head;
  }
  return result;
}

/// 逐字（字位簇）切开的整句 [graphemes] 里点第 [index] 个字时的查词起点：拉丁单词字符
/// 回退到词首（含英语缩合形后半截，见 [backOverContractionTails]），其余脚本起点就是
/// [index] 本身。
///
/// 视频字幕点词（`subtitleTranscriptLookupSpan`）与源文本条点字（`sourceLookupSuffixAt`）
/// 共用这一份——它们曾各自手抄「回退到词首」的循环，BUG-6169 只补进了其中一份，
/// 剪贴板 / 应用外源文本条点 don’t 的 t 仍查 "t …"。按 UTF-16 下标取词的
/// [latinWordRangeAt] 是同一规则的码元版。
int latinGraphemeWordStart(List<String> graphemes, int index) {
  if (!isLatinWordGrapheme(graphemes[index])) return index;
  int start = index;
  while (start > 0 && isLatinWordGrapheme(graphemes[start - 1])) {
    start--;
  }
  return backOverContractionTails(graphemes, start, isLatinWordGrapheme);
}

/// [index]（UTF-16 下标）所在拉丁单词的 `[start, end)`；被点的不是拉丁单词字符时
/// 返回 null。
({int start, int end})? latinWordRangeAt(String text, int index) {
  if (index < 0 || index >= text.length) return null;
  if (!_latinWordCharRegExp.hasMatch(text[index])) return null;
  int start = index;
  while (start > 0 && _isLatinWordUnit(text, start - 1)) {
    start--;
  }
  // 起点不能停在组合附加符上（它属于更前面那个非拉丁字）。
  while (start < index && _combiningMarkRegExp.hasMatch(text[start])) {
    start++;
  }
  start = backOverContractionTails(
    text.split(''),
    start,
    (String unit) =>
        _latinWordCharRegExp.hasMatch(unit) ||
        _combiningMarkRegExp.hasMatch(unit),
  );
  int end = index + 1;
  while (end < text.length && _isLatinWordUnit(text, end)) {
    end++;
  }
  return (start: start, end: end);
}

/// 从整句 [text] 与被点字的 UTF-16 下标 [index] 取出要查的词。
///
/// - 非拉丁字：原样交给 [wordFromIndex]（默认日语分词器：词典最长匹配）。
/// - 拉丁单词字符：从**词首**起交给 [wordFromIndex]，引擎在空格分词语言上只在词
///   边界切（`native/fushidicts/fushidicts_src/scan/word_scan.cpp`），匹配到
///   `look forward to` 这类短语就用短语；匹配不到整词（没装英语词典 / 引擎未就绪）
///   时用整个单词，而不是退化成单个字母。
///
/// 越界返回空串，调用方据此回退整句。
///
/// 异步：词典最长匹配是词典引擎 isolate 里的一条命令。
Future<String> lookupWordAtIndex(
  String text,
  int index, {
  Future<String> Function({required String text, required int index})?
  wordFromIndex,
}) async {
  if (index < 0 || index >= text.length) return '';
  final Future<String> Function({required String text, required int index})
  scan = wordFromIndex ?? JapaneseLanguage.instance.wordFromIndex;
  final ({int start, int end})? range = latinWordRangeAt(text, index);
  if (range == null) return scan(text: text, index: index);
  final String word = text.substring(range.start, range.end);
  final String matched = await scan(text: text, index: range.start);
  return matched.trim().length > word.length ? matched : word;
}
