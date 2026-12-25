// 查询串进引擎之前的清洗、坐标对齐与分类——全仓只有这一份。
//
// 此前 app（`normalizeSearchTerm` / `alignRubySpansToSearchTerm` / `isSingleKanji`）
// 与无头服务端（`normalizeServerSearchTerm` / `alignServerRubySpans` /
// `isSingleKanjiTerm`）各写一套，截断单位（字素簇 vs 码点）与 emoji 判据都不一样：
// 同一个请求打到 app host 与服务端 host，交给引擎的查询串可能不同。两个宿主现在都经
// [prepareLookupText]（`local_lookup.dart`）走这里。
library;

import 'package:characters/characters.dart';

import '../engine/ruby_spans.dart';

/// 查词输入的字素簇上限（BUG-442）。面板渲染、剪贴板 / 热键排队、查询串清洗都按它
/// 截断（用 `characters` 截断，不切碎代理对 / 字素簇）。
const int kMaxLookupInputChars = 2000;

/// 查询串首尾标点 / 符号（Unicode `\p{P}` + `\p{S}`）。
final RegExp lookupEdgePunctuationRegex = RegExp(
  r'^[\p{P}\p{S}]+|[\p{P}\p{S}]+$',
  unicode: true,
);

/// 句尾标点 / 符号串（[lookupEdgePunctuationRegex] 的句尾分支）。
final RegExp _trailingPunctuationRegex = RegExp(
  r'[\p{P}\p{S}]+$',
  unicode: true,
);

/// 空格分词类字母（拉丁 / 希腊 / 西里尔 / 亚美尼亚 / 希伯来 / 阿拉伯 / 天城文 / 格鲁吉亚）的正则字符类。
/// 全仓一个模型：与取词脚本的 `spaceDelimitedLetterPattern`（`fushi/assets/popup/selection.js`
/// 及其镜像、`fushi/assets/reader_engine/selection.js`）逐字相同，与
/// `native/fushidicts/fushidicts_src/scan/word_scan.cpp` 的 `is_space_delimited_letter` 逐区间
/// 对齐；守卫 `fushi/test/lookup/space_delimited_letter_parity_test.dart` 钉住两边一致。
const String spaceDelimitedLetterClass =
    r'[A-Za-z\u00AA\u00B5\u00BA\u00C0-\u00D6\u00D8-\u00F6\u00F8-\u02AF\u0370-\u03FF'
    r'\u0400-\u052F\u0531-\u0556\u0561-\u0587\u05D0-\u05EA\u05EF-\u05F2\u0620-\u063F'
    r'\u0641-\u064A\u066E\u066F\u0671-\u06D3\u06D5\u06EE\u06EF\u06FA-\u06FC\u06FF'
    r'\u0750-\u077F\u08A0-\u08BD\u0900-\u0963\u0971-\u097F\u10A0-\u10C5\u10D0-\u10FA'
    r'\u1CD0-\u1CD2\u1CD4-\u1CFA\u1E00-\u1EFF\u1F00-\u1FFF\uA8E0-\uA8F7\uA8FD-\uA8FF]';

/// 以空格分词类字母收尾（[spaceDelimitedLetterClass]：写缩写点的文字）。
final RegExp _abbreviationLetterEndRegex = RegExp(
  '$spaceDelimitedLetterClass\$',
);

final RegExp _emojiRegex = RegExp(r'\p{Extended_Pictographic}', unicode: true);

final RegExp _loneSurrogateRegex = RegExp(
  '[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?:[^\uD800-\uDBFF]|^)[\uDC00-\uDFFF]',
);

/// [punctuationRegex]（`^[\p{P}\p{S}]+|[\p{P}\p{S}]+$`）在查词前会剥掉 [raw] 的
/// **句首**标点 / 符号；返回被剥掉的 UTF-16 code unit 数（无句首标点 = 0）。
///
/// 只取句首分支（`match.start == 0` 的命中）；只有句尾标点时命中不在句首，返回 0。
/// 整串都是标点时返回整串长度。
int leadingPunctuationStripUnits(String raw, RegExp punctuationRegex) {
  if (raw.isEmpty) return 0;
  final Match? m = punctuationRegex.firstMatch(raw);
  return (m != null && m.start == 0) ? m.end : 0;
}

/// 首尾标点 / 符号剥离，但紧贴在空格分词类字母（[spaceDelimitedLetterClass]）后的那**一个**句尾 `.` 留给
/// 引擎（同 Yomitan：不破坏原文，候选由长到短）：词典把缩写连句点一起收成词头
/// （`Ph.D.` / `U.S.` / `Calif.` / `Ltd.`），剥掉它引擎的候选前缀里就再也没有这个词头；
/// 普通句号 `dog.` 留着也无妨——引擎 scan_candidates 先试 `dog.`、再试 `dog`。从文本上
/// 分不出缩写点与句号，所以交给词典来判。结果里的查询词显示 / 历史用
/// [lookupDisplayTerm]（没被匹配用上的句点不出现在那里）。句首分支与
/// [lookupEdgePunctuationRegex] 相同（[leadingPunctuationStripUnits] 的坐标不变）。与取词
/// 脚本 selection.js 的 abbreviationPeriodAt 同一判据：左侧是同一个字母集；右侧取词脚本看
/// 原文里的下一个字，这里句尾之后没有字，等同右侧不是字母（收尾的那一个点）。
String _stripEdgePunctuation(String s) {
  final Match? lead = lookupEdgePunctuationRegex.firstMatch(s);
  if (lead != null && lead.start == 0) s = s.substring(lead.end);
  final Match? tail = _trailingPunctuationRegex.firstMatch(s);
  if (tail == null) return s;
  final String body = s.substring(0, tail.start);
  final bool abbreviationPeriod =
      s.codeUnitAt(tail.start) == 0x2E /* . */ &&
      _abbreviationLetterEndRegex.hasMatch(body);
  return abbreviationPeriod ? '$body.' : body;
}

/// 查询串清洗：按字素簇截断到 [kMaxLookupInputChars] → 换行折空格 → emoji 换空格 →
/// 首尾标点 / 符号剥离（缩写句点保留，见 [_stripEdgePunctuation]）→ 孤立代理项换空格，
/// 顺序固定（变 = 查询语义 / 缓存键漂移）。
String normalizeLookupTerm(String term) {
  String s = term;
  // 码元数不超过上限时字素簇数一定不超过：短串不付分簇的代价。
  if (s.length > kMaxLookupInputChars) {
    final Characters chars = s.characters;
    if (chars.length > kMaxLookupInputChars) {
      s = chars.take(kMaxLookupInputChars).toString();
    }
  }
  s = s.replaceAll('\n', ' ');
  s = s.replaceAll(_emojiRegex, ' ');
  s = _stripEdgePunctuation(s);
  s = s.replaceAll(_loneSurrogateRegex, ' ');
  return s;
}

/// 查词结果里给人看 / 记进历史的查询词：[normalizeLookupTerm] 留下的句尾缩写点（见
/// [_stripEdgePunctuation]）只在最长匹配用上了它时保留。[fullMatchHeadwords] = 整串匹配到
/// [term]（`matched == term`）的那些结果的词头。
///
/// 去点只有一种情形：句点没参与匹配，词头就是去掉句点后的 body（不分大小写）——Yomitan
/// 的 `dog.` 只匹配到前缀 `dog`（没有整串匹配的结果），MDX StripKey 下 `dog.` 比较时忽略
/// 句点、整串命中词头 `dog`。其余整串命中都说明句点是这次匹配的一部分，原样保留：词头
/// 本身带点（`Calif.` / `, Ph.D.`），或 StripKey 词典只收了无点的 `US`、查 `U.S.` 命中它
/// ——这时剥成 `U.S` 既不是查询串也不是词头，是两头不靠的半截形。
String lookupDisplayTerm(
  String term, {
  required Iterable<String> fullMatchHeadwords,
}) {
  if (term.length < 2 || !term.endsWith('.')) return term;
  final String body = term.substring(0, term.length - 1);
  if (!_abbreviationLetterEndRegex.hasMatch(body)) return term;
  final String foldedBody = body.toLowerCase();
  for (final String headword in fullMatchHeadwords) {
    if (headword.toLowerCase() != foldedBody) return term;
  }
  return body;
}

/// 把取词方给的原文振假名区间（以清洗前的 [raw] 为坐标系）对齐到
/// [normalizeLookupTerm] 之后的 [normalized]：减去句首被剥掉的标点长度，丢掉越界 /
/// 被截断 / 清洗后基字对不上的段（emoji 换空格等改变长度的清洗会让后续坐标失真，
/// 宁可不用也不错配）。
List<FushiRubySpan> alignLookupRubySpans({
  required String raw,
  required String normalized,
  required List<FushiRubySpan> spans,
}) {
  if (spans.isEmpty) return spans;
  final int lead = leadingPunctuationStripUnits(
    raw,
    lookupEdgePunctuationRegex,
  );
  return <FushiRubySpan>[
    for (final FushiRubySpan span in shiftRubySpans(
      spans,
      leadingStrip: lead,
      length: normalized.length,
    ))
      if (span.end + lead <= raw.length &&
          raw.substring(span.start + lead, span.end + lead) ==
              normalized.substring(span.start, span.end))
        span,
  ];
}

/// [text] 恰好是一个汉字（按码点数，扩展区的代理对算一个字）。只有这种查询才额外查
/// 汉字词典桶。
bool isSingleKanji(String text) {
  final Iterator<int> runes = text.runes.iterator;
  if (!runes.moveNext()) return false;
  final int cp = runes.current;
  if (runes.moveNext()) return false;
  return (cp >= 0x4E00 && cp <= 0x9FFF) || // CJK Unified Ideographs
      (cp >= 0x3400 && cp <= 0x4DBF) || // Extension A
      (cp >= 0x20000 && cp <= 0x2A6DF) || // Extension B
      (cp >= 0x2A700 && cp <= 0x2EBEF) || // Extensions C–F
      (cp >= 0x30000 && cp <= 0x3134F) || // Extensions G–H
      (cp >= 0xF900 && cp <= 0xFAFF) || // CJK Compatibility Ideographs
      (cp >= 0x2F800 && cp <= 0x2FA1F); // Compatibility Ideographs Supplement
}
