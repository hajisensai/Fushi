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

/// 以「字母 . 字母…」收尾（`Ph.D` / `e.g` / `U.S` / `т.д`）：末一个词里已有夹在两个
/// 字母之间的缩写点。字母只认拉丁 / 希腊 / 西里尔（用空格分词、写缩写点的文字）。
final RegExp _dottedAbbreviationEndRegex = RegExp(
  r'[\p{Script=Latin}\p{Script=Greek}\p{Script=Cyrillic}]\.'
  r'[\p{Script=Latin}\p{Script=Greek}\p{Script=Cyrillic}]+$',
  unicode: true,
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

/// 首尾标点 / 符号剥离，但收尾的**点式缩写**（`Ph.D.` / `U.S.` / `e.g.` / `a.m.`，
/// 末一个词里已有夹在字母之间的点）保留紧贴的那一个 `.`：词典把这类缩写连句点一起收成
/// 词头，剥掉它引擎的候选前缀里就再也没有这个词头。只有一段的 `dog.` / `Mr.` / `etc.`
/// 照旧剥——从文本上分不出缩写点与句号，剥掉才不让句末的词都带着点进查询串 / 历史。
/// 句首分支与 [lookupEdgePunctuationRegex] 相同（[leadingPunctuationStripUnits] 的坐标
/// 不变）。与取词脚本 selection.js 的 isAbbreviationPeriod 同一判据。
String _stripEdgePunctuation(String s) {
  final Match? lead = lookupEdgePunctuationRegex.firstMatch(s);
  if (lead != null && lead.start == 0) s = s.substring(lead.end);
  final Match? tail = _trailingPunctuationRegex.firstMatch(s);
  if (tail == null) return s;
  final String body = s.substring(0, tail.start);
  final bool abbreviationPeriod =
      s.codeUnitAt(tail.start) == 0x2E /* . */ &&
      _dottedAbbreviationEndRegex.hasMatch(body);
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
