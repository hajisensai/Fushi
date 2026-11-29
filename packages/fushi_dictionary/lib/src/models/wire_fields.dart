import 'dart:convert';

/// 查词结果线上 / 持久化 JSON 对象的逐字段读取：字段缺省（null）取默认值，类型不对抛
/// [FormatException]。
///
/// `DictionarySearchResult.fromMap`、`DictionaryEntry.fromMap`、`FushiKanjiResult.fromMap`
/// 共用这一个实现：同一个 wire 契约（查词历史、对端 `/api/lookup/dictionary` 回包、伴屏
/// 结果）只有一种失败形态。调用方只接 [FormatException]，不用去接 `TypeError`。
final class WireFields {
  const WireFields(this.map, this.owner);

  /// [value] 是 JSON 对象（键全是字符串）时按它读，否则抛 [FormatException]。
  factory WireFields.of(Object? value, String owner) {
    if (value is! Map) {
      throw FormatException(
        '$owner is not a JSON object: ${value.runtimeType}',
      );
    }
    final Map<String, dynamic> map = <String, dynamic>{};
    for (final MapEntry<Object?, Object?> e in value.entries) {
      final Object? key = e.key;
      if (key is! String) {
        throw FormatException(
          '$owner has a non-string key: ${key.runtimeType}',
        );
      }
      map[key] = e.value;
    }
    return WireFields(map, owner);
  }

  /// [json] 解出来的顶层对象（`jsonDecode` 自己的语法错误同样是 [FormatException]）。
  factory WireFields.decode(String json, String owner) =>
      WireFields.of(jsonDecode(json), owner);

  final Map<String, dynamic> map;

  /// 报错时的类型名（`DictionaryEntry`）。
  final String owner;

  FormatException mismatch(String key, String expected, Object? value) =>
      FormatException('$owner.$key is not $expected: ${value.runtimeType}');

  /// 必填的字符串字段：缺省同样是形状不对。
  String requiredString(String key) {
    final Object? value = map[key];
    if (value is String) return value;
    throw mismatch(key, 'a string', value);
  }

  String string(String key) {
    final Object? value = map[key];
    if (value == null) return '';
    if (value is String) return value;
    throw mismatch(key, 'a string', value);
  }

  /// 标量按文本读（缺省为空串）：非字符串的标量（数字 / 布尔）转成串，数组 / 对象抛
  /// [FormatException]。只给存量里出现过「写入时没转串」的字段用（`DictionaryEntry.extra`）。
  String scalarText(String key) {
    final Object? value = map[key];
    if (value == null) return '';
    if (value is List || value is Map) throw mismatch(key, 'a scalar', value);
    return value.toString();
  }

  bool boolean(String key) {
    final Object? value = map[key];
    if (value == null) return false;
    if (value is bool) return value;
    throw mismatch(key, 'a bool', value);
  }

  int integer(String key) {
    final Object? value = map[key];
    if (value == null) return 0;
    if (value is num) return value.toInt();
    throw mismatch(key, 'a number', value);
  }

  double real(String key) {
    final Object? value = map[key];
    if (value == null) return 0;
    if (value is num) return value.toDouble();
    throw mismatch(key, 'a number', value);
  }

  List<Object?> list(String key) {
    final Object? value = map[key];
    if (value == null) return const <Object?>[];
    if (value is List) return value;
    throw mismatch(key, 'a list', value);
  }

  List<String> strings(String key) => <String>[
    for (final Object? item in list(key))
      if (item is String) item else throw mismatch(key, 'a string list', item),
  ];

  /// 值为字符串的对象（缺省为空）；值为 null 的项取空串。
  Map<String, String> stringMap(String key) {
    final Object? value = map[key];
    if (value == null) return const <String, String>{};
    final WireFields inner = WireFields.of(value, '$owner.$key');
    return <String, String>{
      for (final String k in inner.map.keys) k: inner.string(k),
    };
  }
}
