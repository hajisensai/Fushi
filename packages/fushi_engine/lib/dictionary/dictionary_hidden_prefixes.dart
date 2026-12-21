import 'dart:convert';

/// 两个宿主读取相同的配置格式。
const String dictionaryHiddenPrefixesKey = 'dict_browse_hidden_key_prefixes';

Map<String, List<String>> decodeDictionaryHiddenPrefixes(String raw) {
  if (raw.isEmpty) return <String, List<String>>{};
  final Object? decoded = jsonDecode(raw);
  if (decoded is! Map) {
    throw const FormatException('Invalid dictionary prefixes');
  }
  return <String, List<String>>{
    for (final MapEntry<Object?, Object?> e in decoded.entries)
      if (e.value is List)
        '${e.key}': <String>[
          for (final Object? v in e.value! as List)
            if (v is String && v.isNotEmpty) v,
        ],
  };
}
