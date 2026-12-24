/// 语言 / 地区代码 → 界面语言下的名字（CLDR 数据，见 `language_names.g.dart`）。
/// 与设计系统无关，不渲染。
library;

import 'package:fushi/src/utils/misc/language_names.g.dart';

final Map<String, Map<String, String>> _languages =
    <String, Map<String, String>>{};
final Map<String, Map<String, String>> _regions =
    <String, Map<String, String>>{};
final Map<String, String> _autonyms = _parse(kLanguageAutonyms);

Map<String, String> _parse(String packed) => <String, String>{
  for (final String entry in packed.split(';'))
    if (entry.indexOf('=') case final int at when at > 0)
      entry.substring(0, at): entry.substring(at + 1),
};

/// 表里没有的界面语言用英文名。
Map<String, String> _table(
  Map<String, Map<String, String>> cache,
  Map<String, String> source,
  String uiTag,
) => cache.putIfAbsent(uiTag, () => _parse(source[uiTag] ?? source['en']!));

/// [code]（主语言子标签，如 `cs`）在界面语言 [uiTag] 下的名字；不认识的原样返回。
String languageDisplayName(String code, {required String uiTag}) =>
    _table(_languages, kLanguageNamesByUi, uiTag)[code] ?? code;

/// [code] 的自称（`cs` → `čeština`）；不认识返回 null。
String? languageAutonym(String code) => _autonyms[code];

/// [code]（如 `CZ`）在界面语言 [uiTag] 下的地区名；不认识的原样返回。
String regionDisplayName(String code, {required String uiTag}) =>
    _table(_regions, kRegionNamesByUi, uiTag)[code] ?? code;

/// 按界面语言 [uiTag] 的排序规则给语言代码排序；不认识的排最后。
List<String> sortLanguageCodes(
  Iterable<String> codes, {
  required String uiTag,
}) {
  final Set<String> rest = codes.toSet();
  return <String>[
    for (final String code in _table(
      _languages,
      kLanguageNamesByUi,
      uiTag,
    ).keys)
      if (rest.remove(code)) code,
    ...rest.toList()..sort(),
  ];
}
