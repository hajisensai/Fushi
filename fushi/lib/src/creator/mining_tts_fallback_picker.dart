/// 「制卡发音兜底声音」的选择器与摘要文案。
///
/// 选项与朗读的「快速切换声音」同一套推导（[ttsVoiceSwitchEntries]：不可用 / 未配置
/// 完整的声音灰掉）与同一个单选对话框（[showFushiChoiceDialog]），前面多两项
/// 「系统语音」「不使用 TTS 兜底」，末尾一项跳到朗读声音设置页。
library;

import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_choice.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_preview.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_quick_switch.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_settings_page.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiChoiceOption, showFushiChoiceDialog;
import 'package:fushi/src/utils/fushi_icons.dart';

/// 选择器里「管理声音」那一项的值（不是合法的 [MiningTtsFallbackVoice.wire]）。
const String kMiningTtsFallbackManageValue = '#manage';

/// 这份预设走在线服务（词条文本会发到对方服务器）。
bool _isOnline(
  TtsVoicePreset preset,
  TtsProviderDescriptor? Function(String providerId) descriptorOf,
) => descriptorOf(preset.providerId)?.isOnline(preset) ?? false;

String _offLabel(TtsVoiceUse use) => switch (use) {
  TtsVoiceUse.word => t.models_tts_fallback_off,
  TtsVoiceUse.sentence => t.models_tts_sentence_off,
};

String _onlineNotice(TtsVoiceUse use) => switch (use) {
  TtsVoiceUse.word => t.models_tts_fallback_online_notice,
  TtsVoiceUse.sentence => t.models_tts_sentence_online_notice,
};

/// 选择器的全部选项（值 = [MiningTtsFallbackVoice.wire]，末项是
/// [kMiningTtsFallbackManageValue]）。纯函数，便于测试。
///
/// [use]：例句的「不使用」与在线服务提示另有说法（发出去的是整句）。
List<FushiChoiceOption<String>> miningTtsFallbackChoiceOptions({
  TtsVoiceUse use = TtsVoiceUse.word,
  required List<TtsVoicePreset> presets,
  required TtsProviderDescriptor? Function(String providerId) descriptorOf,
  required String? systemEngineName,
}) => <FushiChoiceOption<String>>[
  FushiChoiceOption<String>(
    value: const MiningTtsFallbackVoice.system().wire,
    label: t.audiobook_tts_provider_system,
    subtitle: systemEngineName ?? t.models_tts_unavailable,
    icon: FushiIcons.volumeUp,
    pinned: true,
  ),
  FushiChoiceOption<String>(
    value: const MiningTtsFallbackVoice.none().wire,
    label: _offLabel(use),
    icon: FushiIcons.volumeOff,
    pinned: true,
  ),
  for (final TtsVoiceSwitchEntry e in ttsVoiceSwitchEntries(
    presets: presets,
    activePresetId: null,
    descriptorOf: descriptorOf,
  ))
    ttsVoiceChoiceOption<String>(
      e.preset,
      value: MiningTtsFallbackVoice.preset(e.preset.id).wire,
      subtitle: switch (e.block) {
        TtsVoiceSwitchBlock.unavailable => t.audiobook_tts_failure_unsupported,
        TtsVoiceSwitchBlock.incomplete =>
          t.audiobook_tts_voice_incomplete_status,
        null =>
          _isOnline(e.preset, descriptorOf)
              ? '${ttsProviderLabel(e.preset.providerId)} · '
                    '${_onlineNotice(use)}'
              : ttsProviderLabel(e.preset.providerId),
      },
      icon: FushiIcons.voice,
      enabled: e.selectable,
    ),
  FushiChoiceOption<String>(
    value: kMiningTtsFallbackManageValue,
    label: t.audiobook_tts_voice_settings,
    subtitle: t.audiobook_tts_voice_settings_hint,
    icon: FushiIcons.settings,
    pinned: true,
  ),
];

/// 设置行副标题：当前选择；选的是在线声音时另起一行提示词条会发给该服务。
String miningTtsFallbackSummary({
  TtsVoiceUse use = TtsVoiceUse.word,
  required MiningTtsFallbackVoice choice,
  required List<TtsVoicePreset> presets,
  required TtsProviderDescriptor? Function(String providerId) descriptorOf,
  required String? systemEngineName,
}) {
  switch (choice.kind) {
    case MiningTtsFallbackKind.system:
      return '${t.audiobook_tts_provider_system} · '
          '${systemEngineName ?? t.models_tts_unavailable}';
    case MiningTtsFallbackKind.none:
      return _offLabel(use);
    case MiningTtsFallbackKind.preset:
      final TtsVoicePreset? preset = presets
          .where((TtsVoicePreset p) => p.id == choice.presetId)
          .firstOrNull;
      if (preset == null) return t.models_tts_fallback_voice_missing;
      final String head =
          '${ttsVoiceDisplayName(preset)} · '
          '${ttsProviderLabel(preset.providerId)}';
      return _isOnline(preset, descriptorOf)
          ? '$head\n${_onlineNotice(use)}'
          : head;
  }
}

/// 设置页通用「兜底声音」一行的副标题：显示通用设置的**生效值**，与点开后读写的是
/// 同一个值。按语言指定的声音只在「按语言指定兜底声音」里显示，不混进这一行。
///
/// 一项偏好管两条链：制卡没设过 = 系统语音；查词没设过按 [lookupLanguage] 取出厂值
/// （[defaultLookupTtsFallbackVoiceFor]：英语 = 系统语音，其余不兜底）。两者相同时
/// 只显示一个值；没设过（通用与 [lookupLanguage] 的专用声音都没有）且当前查词语言下
/// 查词不兜底时，另起一行说明查词的生效值，免得副标题写着「系统语音」而查词 ♪ 却是
/// 「暂无发音」。
String ttsFallbackVoiceSettingSummary({
  required PrefStore prefs,
  required String? lookupLanguage,
  required List<TtsVoicePreset> presets,
  required TtsProviderDescriptor? Function(String providerId) descriptorOf,
  required String? systemEngineName,
}) {
  final String summary = miningTtsFallbackSummary(
    choice: miningTtsFallbackVoiceOf(prefs, contentLanguage: null),
    presets: presets,
    descriptorOf: descriptorOf,
    systemEngineName: systemEngineName,
  );
  final bool lookupOffByDefault =
      ttsFallbackVoiceOverrideOf(prefs, contentLanguage: lookupLanguage) ==
          null &&
      defaultLookupTtsFallbackVoiceFor(lookupLanguage).kind ==
          MiningTtsFallbackKind.none;
  return lookupOffByDefault
      ? '$summary\n${t.models_tts_fallback_lookup_default_off}'
      : summary;
}

/// 弹出选择器。返回新选择；取消或去了「管理声音」返回 null。
Future<MiningTtsFallbackVoice?> showMiningTtsFallbackVoicePicker(
  BuildContext context,
  TtsServices services, {
  required MiningTtsFallbackVoice current,
  TtsVoiceUse use = TtsVoiceUse.word,
  String? languageLabel,
  bool inheritsGeneral = false,
  Future<void> Function()? onInherit,
}) async {
  final List<TtsVoicePreset> presets = services.store.loadPresets();
  final TtsVoicePreview preview = TtsVoicePreview();
  final Widget? Function(String) button = ttsPresetPreviewBuilder(preview, (
    services: services,
    presets: presets,
  ));
  final String? picked = await showFushiChoiceDialog<String>(
    context: context,
    trailingBuilder: (String wire) {
      if (wire == kMiningTtsFallbackManageValue) return null;
      final String? id = MiningTtsFallbackVoice.parse(wire).presetId;
      return id == null ? null : button(id);
    },
    title:
        languageLabel ??
        switch (use) {
          TtsVoiceUse.word => t.models_tts_fallback_voice,
          TtsVoiceUse.sentence => t.models_tts_sentence_voice,
        },
    search: ttsVoiceChoiceSearch(),
    groups: ttsVoiceChoiceGroups(),
    icon: FushiIcons.voice,
    selected: inheritsGeneral ? '#inherit' : current.wire,
    options: <FushiChoiceOption<String>>[
      if (onInherit != null)
        FushiChoiceOption<String>(
          value: '#inherit',
          label: t.models_tts_fallback_inherit,
          pinned: true,
        ),
      ...miningTtsFallbackChoiceOptions(
        use: use,
        presets: presets,
        descriptorOf: (String id) => services.registry[id],
        systemEngineName: systemTtsEngineName(),
      ),
    ],
  ).whenComplete(preview.dispose);
  if (picked == '#inherit' && onInherit != null) {
    await onInherit();
    return null;
  }
  if (picked == null) return null;
  if (picked == kMiningTtsFallbackManageValue) {
    if (context.mounted) await openTtsVoiceSettingsPage(context, services);
    return null;
  }
  return MiningTtsFallbackVoice.parse(picked);
}
