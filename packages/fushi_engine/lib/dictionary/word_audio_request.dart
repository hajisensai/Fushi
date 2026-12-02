import 'dart:convert';

import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show DictionaryEntry;

/// 「这段单词音频是给哪个词条的」——单词音频解析的唯一请求值（BUG-5749）。
///
/// 音频源只按 [expression] / [reading] 查；其余字段只给 TTS 兜底用：
/// - [matched]：查词命中的原文（反馈 WJFhjUGaTn），词头带替换写法时念它；
/// - [dictionaryName]：词条出自的词典，系统语音按它声明的词头语言念
///   （`resolveSystemTtsLanguageTag` 第 1 级判据）。
///
/// 为什么是一个值而不是几个参数：词条上下文以前逐个字段手传——`matched` 一个字段就要
/// 改十来处签名与桥 / HTTP payload，`dictionaryName` 则几乎每条路都漏了（查词 ♪、
/// 自动朗读、「选择音频源」、app 外查词窗、浏览器扩展、跨设备查词），系统语音只能
/// 按文字猜语言，中日词典都装了时汉字词交给系统默认（日语）声音念。漏传是静默退化，
/// 编译器和测试都看不见。现在 popup.js 由 `wordAudioRequestOf(entry)` 一处构造、
/// Dart 由 [WordAudioRequest.fromEntry] / [WordAudioRequest.fromJson] 一处解析，
/// 中间整个值原样转交；再加字段只动这里。
class WordAudioRequest {
  const WordAudioRequest({
    required this.expression,
    this.reading = '',
    this.matched = '',
    this.dictionaryName = '',
  });

  /// 查词结果里的一个词条（引擎把命中原文放在 `extra` JSON 的 `matched`）。
  factory WordAudioRequest.fromEntry(DictionaryEntry entry) => WordAudioRequest(
    expression: entry.word,
    reading: entry.reading,
    matched: matchedTextOf(entry),
    dictionaryName: entry.dictionaryName,
  );

  /// 桥 / HTTP / 跨进程消息里的请求体的**唯一**解析点（wire key 见下面的常量）。
  /// 不是 Map 时得到空请求（[isEmpty]）；缺的键当空串，旧客户端不带
  /// [matched] / [dictionaryName] 照常可用。
  factory WordAudioRequest.fromJson(Object? raw) {
    if (raw is! Map) return const WordAudioRequest(expression: '');
    String field(String key) => raw[key]?.toString() ?? '';
    return WordAudioRequest(
      expression: field(expressionKey),
      reading: field(readingKey),
      matched: field(matchedKey),
      dictionaryName: field(dictionaryKey),
    );
  }

  static const String expressionKey = 'expression';
  static const String readingKey = 'reading';
  static const String matchedKey = 'matched';

  /// popup.js 词条里词典名的键（`entry.glossaries[i].dictionary`），沿用同一个名字。
  static const String dictionaryKey = 'dictionary';

  final String expression;
  final String reading;

  /// 查词命中的原文；没有时为空串。
  final String matched;

  /// 词条出自的词典名；不知道（制卡器手填的词、复习补音频）时为空串。
  final String dictionaryName;

  /// 词头为空：没有可查的东西。
  bool get isEmpty => expression.trim().isEmpty;

  Map<String, String> toJson() => <String, String>{
    expressionKey: expression,
    readingKey: reading,
    matchedKey: matched,
    dictionaryKey: dictionaryName,
  };

  /// 词条的查词命中原文（`extra` JSON 的 `matched`，即查询串里实际匹配上的那段）；
  /// 没有 / 解析不了时为空串。
  static String matchedTextOf(DictionaryEntry entry) {
    if (entry.extra.isEmpty) return '';
    try {
      final Object? decoded = jsonDecode(entry.extra);
      if (decoded is! Map) return '';
      return decoded['matched']?.toString() ?? '';
    } on FormatException {
      return '';
    }
  }

  @override
  bool operator ==(Object other) =>
      other is WordAudioRequest &&
      other.expression == expression &&
      other.reading == reading &&
      other.matched == matched &&
      other.dictionaryName == dictionaryName;

  @override
  int get hashCode => Object.hash(expression, reading, matched, dictionaryName);

  @override
  String toString() =>
      'WordAudioRequest($expression, $reading, matched: $matched, '
      'dictionary: $dictionaryName)';
}
