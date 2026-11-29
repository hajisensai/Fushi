import 'dart:convert';

import 'wire_fields.dart';

class DictionaryEntry {
  /// [toJson] 写出的 JSON 文本。不是 JSON 对象、或字段类型不对时抛 [FormatException]
  /// （见 [fromMap]）。
  factory DictionaryEntry.fromJson(String json) =>
      DictionaryEntry._fromFields(WireFields.decode(json, 'DictionaryEntry'));

  /// [toJson] 那个 JSON 对象解码后的 Map（[fromJson] 的后半步）。字段缺省取默认值，
  /// 类型不对抛 [FormatException]：与 `DictionarySearchResult.fromMap` 同一个 wire
  /// 契约、同一种失败形态（[WireFields]）。
  factory DictionaryEntry.fromMap(Map<String, dynamic> map) =>
      DictionaryEntry._fromFields(WireFields(map, 'DictionaryEntry'));

  factory DictionaryEntry._fromFields(WireFields f) {
    // `extra` 存量历史里出现过非字符串的标量（老版本写入时没转串），按原样转成串读回；
    // 数组 / 对象不是这个字段能承载的值。
    final Object? extra = f.map['extra'];
    if (extra is List || extra is Map)
      throw f.mismatch('extra', 'a scalar', extra);
    return DictionaryEntry(
      dictionaryName: f.string('dictionaryName'),
      word: f.string('word'),
      reading: f.string('reading'),
      meaning: f.string('meaning'),
      extra: (extra ?? '').toString(),
      popularity: f.real('popularity'),
    );
  }
  DictionaryEntry({
    this.id,
    this.dictionaryName = '',
    this.word = '',
    this.reading = '',
    this.meaning = '',
    this.extra = '',
    this.popularity = 0,
  });

  int? id;

  final String dictionaryName;

  final String word;

  final String reading;

  final String meaning;

  final String extra;

  final double popularity;

  int get wordLength => word.length;

  String get plainMeaning => meaningToPlainText(meaning);

  static String meaningToPlainText(String meaning) {
    if (meaning.isEmpty) return meaning;
    try {
      final dynamic parsed = jsonDecode(meaning);
      return _structuredToText(parsed).trim();
    } catch (_) {
      return meaning;
    }
  }

  static String _structuredToText(dynamic content) {
    if (content is String) return content;
    if (content is List) {
      return content.map(_structuredToText).join();
    }
    if (content is Map) {
      final dynamic tag = content['tag'];
      final dynamic inner = content['content'];
      final String childText = inner != null ? _structuredToText(inner) : '';
      if (tag == 'br') return '\n';
      if (tag == 'li') return '• $childText\n';
      if (tag == 'img') return (content['description'] ?? '') as String;
      return childText;
    }
    return content?.toString() ?? '';
  }

  Map<dynamic, dynamic> workingArea = {};

  String toJson() {
    return jsonEncode({
      'dictionaryName': dictionaryName,
      'word': word,
      'reading': reading,
      'meaning': meaning,
      'extra': extra,
      'popularity': popularity,
    });
  }

  @override
  bool operator ==(Object other) =>
      other is DictionaryEntry &&
      other.word == word &&
      other.reading == reading &&
      other.meaning == meaning;

  @override
  int get hashCode => Object.hash(word, reading, meaning);

  bool get isEmpty => word.isEmpty && reading.isEmpty && meaning.isEmpty;

  @override
  String toString() =>
      'DictionaryEntry(word: $word, reading: $reading, meaning: $meaning)';
}
