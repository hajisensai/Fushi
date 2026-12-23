/// 「从声音里选一个 / 几个」的共用推导：声音预设 → 选择对话框条目，以及对话框的
/// 搜索文案与分组。所有声音选择弹窗（朗读快速切换、制作台、漫画有声、制卡兜底、游戏台词）
/// 都经这里，搜索与分组在每一处行为一致。不渲染，与设计系统无关。
library;

import 'package:flutter/widgets.dart' show IconData;
import 'package:fushi_engine/tts/tts_voice_groups.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi/src/utils/components/fushi_choice_search.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiChoiceOption;

/// 声音的显示名：预设名，没起名时用引擎名。
String ttsVoiceDisplayName(TtsVoicePreset preset) =>
    preset.name.isEmpty ? ttsProviderLabel(preset.providerId) : preset.name;

/// 除显示名外还能搜到这个声音的词。
List<String> ttsVoiceSearchTerms(TtsVoicePreset preset) => <String>[
  ttsProviderLabel(preset.providerId),
];

/// 声音选择弹窗 / 声音列表的搜索文案。
FushiChoiceSearch ttsVoiceChoiceSearch() => FushiChoiceSearch(
  hintText: t.audiobook_tts_voice_search_hint,
  emptyText: t.audiobook_tts_voice_search_empty,
);

/// 声音选择弹窗的分组：[workTitles]（当前作品的系列名 / 书名）对得上的组排最前并展开。
FushiChoiceGroups ttsVoiceChoiceGroups([
  Iterable<String?> workTitles = const <String?>[],
]) => FushiChoiceGroups(
  otherLabel: t.audiobook_tts_voice_group_other,
  preferred: (String group) => ttsVoiceGroupMatchesWork(group, workTitles),
);

/// 在「重试候选声音」里勾选 / 取消之后的新顺序：已有的保持原顺序（候选按顺序试），
/// 新勾的按声音列表顺序接在后面。
List<String> ttsRetryVoicesAfterPick({
  required List<String> current,
  required Set<String> picked,
  required List<TtsVoicePreset> presets,
}) => <String>[
  for (final String id in current)
    if (picked.contains(id)) id,
  for (final TtsVoicePreset p in presets)
    if (picked.contains(p.id) && !current.contains(p.id)) p.id,
];

/// 一个声音 → 选择对话框的一项。[value] 是调用方的结果值（多数就是预设 id）。
FushiChoiceOption<T> ttsVoiceChoiceOption<T>(
  TtsVoicePreset preset, {
  required T value,
  String? subtitle,
  IconData? icon,
  bool enabled = true,
}) => FushiChoiceOption<T>(
  value: value,
  label: ttsVoiceDisplayName(preset),
  subtitle: subtitle,
  icon: icon,
  enabled: enabled,
  searchTerms: ttsVoiceSearchTerms(preset),
  group: preset.group,
);
