import 'dart:convert';

import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show DictionaryEntry;

/// 用户在「选择音频源」菜单里点中的那一条发音的身份（反馈 JIzK04ifXB）。
///
/// 只在**列出它的那台宿主**上有意义（下标指向那台的音频源配置）。不带 URL：宿主给的
/// URL 可能是短命令牌，制卡时要按这个身份重新解析那一个源。
class WordAudioChoiceRef {
  const WordAudioChoiceRef({
    required this.sourceIndex,
    this.variant = '',
    this.variantIndex = 0,
  });

  /// 缺源下标 / 不对应任何已配置源（负数：TTS 兜底、别的设备给的默认一条）时为 null。
  static WordAudioChoiceRef? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final int? sourceIndex = int.tryParse('${raw[sourceIndexKey]}');
    if (sourceIndex == null || sourceIndex < 0) return null;
    return WordAudioChoiceRef(
      sourceIndex: sourceIndex,
      variant: raw[variantKey]?.toString() ?? '',
      variantIndex: int.tryParse('${raw[variantIndexKey]}') ?? 0,
    );
  }

  /// 候选列表（`listWordAudioSources` / `/api/lookup/audio/list`）每项用同一组 key。
  static const String sourceIndexKey = 'sourceIndex';
  static const String variantKey = 'variant';
  static const String variantIndexKey = 'variantIndex';

  /// 源在 `audioSourceConfigs` 里的下标。
  final int sourceIndex;

  /// 源内变体名（说话人等），可空。
  final String variant;

  /// 同一源里同名变体的第几条（从 0 起）：同一子来源可能有几条同名录音。
  final int variantIndex;

  Map<String, String> toJson() => <String, String>{
    sourceIndexKey: '$sourceIndex',
    variantKey: variant,
    variantIndexKey: '$variantIndex',
  };

  @override
  bool operator ==(Object other) =>
      other is WordAudioChoiceRef &&
      other.sourceIndex == sourceIndex &&
      other.variant == variant &&
      other.variantIndex == variantIndex;

  @override
  int get hashCode => Object.hash(sourceIndex, variant, variantIndex);

  @override
  String toString() => '#$sourceIndex/$variant/$variantIndex';
}

/// 「这段单词音频是给哪个词条的」——单词音频解析的唯一请求值（BUG-5946）。
///
/// 音频源只按 [expression] / [reading] 查；其余字段只给 TTS 兜底用：
/// - [matched]：查词命中的原文（反馈 WJFhjUGaTn），词头带替换写法时念它；
/// - [dictionaryName]：词条出自的词典，系统语音按它声明的词头语言念
///   （`resolveSystemTtsLanguageTag` 第 1 级判据）。
///
/// [choice]：用户明确选过的那条发音；非 null 时解析**只给那一条**（给不出就是 null，
/// 由调用方决定退到哪里），null = 按音频源顺序取首个命中。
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
    this.choice,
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
      choice: WordAudioChoiceRef.fromJson(raw[choiceKey]),
    );
  }

  static const String expressionKey = 'expression';
  static const String readingKey = 'reading';
  static const String matchedKey = 'matched';

  /// popup.js 词条里词典名的键（`entry.glossaries[i].dictionary`），沿用同一个名字。
  static const String dictionaryKey = 'dictionary';

  /// 选中的那条发音（[WordAudioChoiceRef]）；没选过时不带这个键。
  static const String choiceKey = 'audioChoice';

  final String expression;
  final String reading;

  /// 查词命中的原文；没有时为空串。
  final String matched;

  /// 词条出自的词典名；不知道（制卡器手填的词、复习补音频）时为空串。
  final String dictionaryName;

  /// 用户明确选过的那条发音；没选过为 null。
  final WordAudioChoiceRef? choice;

  /// 同一词条、换成 [choice] 这条发音（null = 按音频源顺序）。
  WordAudioRequest withChoice(WordAudioChoiceRef? choice) => WordAudioRequest(
    expression: expression,
    reading: reading,
    matched: matched,
    dictionaryName: dictionaryName,
    choice: choice,
  );

  /// 词头为空：没有可查的东西。
  bool get isEmpty => expression.trim().isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    expressionKey: expression,
    readingKey: reading,
    matchedKey: matched,
    dictionaryKey: dictionaryName,
    if (choice != null) choiceKey: choice!.toJson(),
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
      other.dictionaryName == dictionaryName &&
      other.choice == choice;

  @override
  int get hashCode =>
      Object.hash(expression, reading, matched, dictionaryName, choice);

  @override
  String toString() =>
      'WordAudioRequest($expression, $reading, matched: $matched, '
      'dictionary: $dictionaryName'
      '${choice == null ? '' : ', choice: $choice'})';
}
