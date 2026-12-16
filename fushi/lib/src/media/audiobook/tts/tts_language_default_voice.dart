/// 「没有任何一层点名声音」时，读某种语言的内容用哪个声音。
///
/// 开箱声音原来是固定的一份日语声音（`builtin_edge` = 微软 Edge · Nanami），而且
/// 「跟随朗读声音」这一层不看内容语言：英文游戏的台词也交给日语声音读，读出来的是
/// 日语腔的英文字母，用户看到的就是「游戏朗读不能用」（反馈 hBtBBvOZrs）。
///
/// 这里把「默认声音」定义成内容语言的函数（[ttsDefaultPresetForLanguage]）：
///  1. 「使用中」声音读得了这门语言（同主语言，或看不出它的语言）→ 就用它；
///  2. 否则用清单里第一份这门语言的可用声音（用户自己配的优先于内置的）；
///  3. 否则用这门语言的内置微软 Edge 声音（[ttsBuiltinEdgePresetFor]，免费免配置，
///     不写进清单——它是推导值，不是用户数据）；
///  4. 这门语言没有内置声音 → 仍用「使用中」声音。
///
/// 用户明确点名的声音（规则 / 按游戏 / 按语言 / 全局默认）不经这里，点名什么就用
/// 什么。纯函数、不读偏好，注册表 / 清单由调用方传进来。
library;

import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi/src/profile/language_binding.dart';

/// 内置语言声音的预设 id 前缀（后接归一后的语言键）。这类预设不在清单里。
const String kTtsBuiltinEdgePresetIdPrefix = 'builtin_edge:';

/// [language]（任意形态的 BCP 47）的内置微软 Edge 声音；语言认不出或表里没有这门
/// 语言返回 null。
TtsVoicePreset? ttsBuiltinEdgePresetFor(String? language) {
  final String key = normalizeLanguageBinding(language);
  final String? voice = EdgeTtsDescriptor.defaultVoiceForLanguage(key);
  if (voice == null) return null;
  // `en-US-AriaNeural` → `Aria`。
  final String short = voice.split('-').last.replaceFirst('Neural', '');
  return TtsVoicePreset(
    id: '$kTtsBuiltinEdgePresetIdPrefix$key',
    providerId: EdgeTtsDescriptor.providerId,
    name: 'Microsoft Edge · $short',
    params: <String, String>{EdgeTtsDescriptor.voiceKey: voice},
  );
}

/// [preset] 读不读得了 [language] 的内容：看得出声音的语言时比主语言子标签，
/// 看不出（系统语音按文字自动挑、自建服务等）一律当读得了，不替用户猜。
bool ttsPresetSpeaksLanguage(TtsVoicePreset preset, String? language) {
  final String want = normalizeLanguageBinding(language).split('-').first;
  if (want.isEmpty) return true;
  // 多语言声音的地区前缀只代表主语言，不据此替换。
  if ((preset.params['voice'] ?? '').toLowerCase().contains('multilingual')) {
    return true;
  }
  final String? speaks = ttsPresetLanguage(preset);
  return speaks == null || speaks == want;
}

/// 读 [language] 内容的默认声音（规则见文件头）。[active] 是「使用中」声音，
/// 为 null（用户删光了声音）时返回 null：不替用户把声音塞回来。[usable] 判断清单
/// 里的某份声音此刻能不能合成（引擎在本平台可用、参数齐全）。
TtsVoicePreset? ttsDefaultPresetForLanguage({
  required TtsVoicePreset? active,
  required List<TtsVoicePreset> presets,
  required String? language,
  required bool Function(TtsVoicePreset preset) usable,
}) {
  if (active == null) return null;
  if (ttsPresetSpeaksLanguage(active, language)) return active;
  final String want = normalizeLanguageBinding(language).split('-').first;
  for (final TtsVoicePreset preset in presets) {
    if (ttsPresetLanguage(preset) == want && usable(preset)) return preset;
  }
  return ttsBuiltinEdgePresetFor(language) ?? active;
}
