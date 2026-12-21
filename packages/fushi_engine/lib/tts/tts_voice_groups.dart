/// 朗读声音的分组：一份声音预设最多属于一个组（[TtsVoicePreset.group]），组就是一个
/// 名字，没有单独的表——最后一个声音离开，组就没了。
///
/// 这里是纯推导：组清单、同名归一、按作品名认组、按名字末尾的「(作品名)」建议分组。
library;

import 'package:fushi_core/fushi_core.dart' show foldMediaTitle;
import 'package:fushi_engine/tts/tts_voice_preset.dart';

/// 现有的组名，按声音清单里第一次出现的顺序。
List<String> ttsVoiceGroups(Iterable<TtsVoicePreset> presets) => <String>{
  for (final TtsVoicePreset p in presets)
    if (p.group.isNotEmpty) p.group,
}.toList();

/// 组名归一：去首尾空白；只差大小写 / 全半角 / 标点的，用已有的那个写法（[existing]），
/// 免得「Horimiya」「horimiya」并成两组。
String canonicalTtsVoiceGroup(String name, Iterable<String> existing) {
  final String trimmed = name.trim();
  final String folded = foldMediaTitle(trimmed);
  if (folded.isEmpty) return trimmed;
  for (final String group in existing) {
    if (foldMediaTitle(group) == folded) return group;
  }
  return trimmed;
}

/// 组 [group] 是不是 [titles]（系列名 / 书名）这部作品的：作品名里含组名。
/// 归一后不足两个字符的组名不认（一个字几乎什么都含）。
bool ttsVoiceGroupMatchesWork(String group, Iterable<String?> titles) {
  final String g = foldMediaTitle(group);
  return g.length >= 2 &&
      titles.any((String? title) => foldMediaTitle(title ?? '').contains(g));
}

final RegExp _trailingWork = RegExp(r'[(（]([^()（）]+)[)）]\s*$');

/// 按名字末尾的「(作品名)」给还没分组的声音建议分组：组名 → 声音 id。
///
/// 至少两个声音共用同一个词尾才算（`Irodori (JP)` 这种单个的括注不是作品名）；词尾
/// 已经是现有的组时一个也算。
Map<String, List<String>> suggestTtsVoiceGroups(List<TtsVoicePreset> presets) {
  final List<String> existing = ttsVoiceGroups(presets);
  final Map<String, List<String>> found = <String, List<String>>{};
  for (final TtsVoicePreset p in presets) {
    if (p.group.isNotEmpty) continue;
    final String? work = _trailingWork.firstMatch(p.name)?.group(1)?.trim();
    if (work == null || work.isEmpty) continue;
    final String group = canonicalTtsVoiceGroup(work, <String>[
      ...existing,
      ...found.keys,
    ]);
    found.putIfAbsent(group, () => <String>[]).add(p.id);
  }
  return <String, List<String>>{
    for (final MapEntry<String, List<String>> e in found.entries)
      if (e.value.length >= 2 || existing.contains(e.key)) e.key: e.value,
  };
}

/// 把 [ids] 这些声音归到 [group]（空串 = 不分组），其余不动。
List<TtsVoicePreset> assignTtsVoiceGroup(
  List<TtsVoicePreset> presets,
  Set<String> ids,
  String group,
) => <TtsVoicePreset>[
  for (final TtsVoicePreset p in presets)
    ids.contains(p.id) ? p.copyWith(group: group) : p,
];
