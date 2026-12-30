/// TTS 引擎 / 参数 / 失败码的界面文案（引擎层只给稳定 id，文案在这里翻译）。
library;

import 'package:fushi_engine/tts/local/local_service_support.dart'
    show LocalInstallRemoveException;
import 'package:fushi_engine/tts/providers/azure_tts_provider.dart';
import 'package:fushi_engine/tts/providers/cloud_voice_providers.dart'
    show kTtsBackupApiKey;
import 'package:fushi_engine/tts/providers/custom_http_tts_provider.dart';
import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/providers/elevenlabs_tts_provider.dart';
import 'package:fushi_engine/tts/providers/fish_audio_tts_provider.dart';
import 'package:fushi_engine/tts/providers/google_cloud_tts_provider.dart';
import 'package:fushi_engine/tts/providers/gpt_sovits_tts_provider.dart';
import 'package:fushi_engine/tts/local/irodori_voice_pack_provider.dart'
    show kIrodoriPackProviderId;
import 'package:fushi_engine/tts/providers/irodori_server_tts_provider.dart';
import 'package:fushi_engine/tts/providers/openai_compatible_tts_provider.dart';
import 'package:fushi_engine/tts/providers/irodori_tts_provider.dart';
import 'package:fushi_engine/tts/providers/translate_tts_providers.dart';
import 'package:fushi_engine/tts/providers/unsloth_studio_tts_provider.dart';
import 'package:fushi_engine/tts/providers/voicepeak_tts_provider.dart';
import 'package:fushi_engine/tts/providers/voicevox_tts_provider.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/system_tts_provider.dart';
import 'package:fushi/src/onboarding/onboarding_sample_text.dart';
import 'package:fushi/src/utils/components/content_language_picker.dart'
    show contentLanguageLabelOf;
import 'package:fushi/src/utils/misc/system_tts.dart';

/// 「删除本机引擎」删不掉时的提示（路径 + 系统给的原因）。
String localInstallRemoveFailureText(LocalInstallRemoveException error) =>
    t.audiobook_tts_local_delete_failed(
      path: error.path,
      reason: error.cause.osError?.message ?? error.cause.message,
    );

String ttsProviderLabel(String providerId) => switch (providerId) {
  GptSovitsTtsDescriptor.providerId => t.audiobook_tts_provider_gpt_sovits,
  IrodoriTtsDescriptor.providerId => t.audiobook_tts_provider_irodori,
  IrodoriServerTtsDescriptor.providerId =>
    t.audiobook_tts_provider_irodori_server,
  UnslothStudioTtsDescriptor.providerId =>
    t.audiobook_tts_provider_unsloth_studio,
  OpenAiCompatibleTtsDescriptor.providerId =>
    t.audiobook_tts_provider_openai_compatible,
  CustomHttpTtsDescriptor.providerId => t.audiobook_tts_provider_custom_http,
  EdgeTtsDescriptor.providerId => t.audiobook_tts_provider_edge,
  MicrosoftTranslatorTtsDescriptor.providerId =>
    t.audiobook_tts_provider_ms_translator,
  GoogleTranslateTtsDescriptor.providerId =>
    t.audiobook_tts_provider_google_translate,
  AzureTtsDescriptor.providerId => t.audiobook_tts_provider_azure,
  GoogleCloudTtsDescriptor.providerId => t.audiobook_tts_provider_google_cloud,
  SystemTtsDescriptor.providerId => t.audiobook_tts_provider_system,
  VoicevoxTtsDescriptor.providerId => t.audiobook_tts_provider_voicevox,
  AivisSpeechTtsDescriptor.providerId => t.audiobook_tts_provider_aivis_speech,
  SharevoxTtsDescriptor.providerId => t.audiobook_tts_provider_sharevox,
  VoicepeakTtsDescriptor.providerId => t.audiobook_tts_provider_voicepeak,
  kIrodoriPackProviderId => t.audiobook_tts_provider_irodori_pack,
  FishAudioTtsDescriptor.providerId => t.audiobook_tts_provider_fish_audio,
  ElevenLabsTtsDescriptor.providerId => t.audiobook_tts_provider_elevenlabs,
  _ => providerId,
};

/// 非官方在线接口（网页 / 客户端的朗读通道）在编辑页额外显示的「可能失效」提示；
/// 官方接口与本机引擎返回 null。微软翻译借用的是翻译 App 的通道，单独说清楚。
String? ttsUnofficialNotice(String providerId) => switch (providerId) {
  MicrosoftTranslatorTtsDescriptor.providerId =>
    t.audiobook_tts_ms_translator_notice,
  EdgeTtsDescriptor.providerId ||
  GoogleTranslateTtsDescriptor.providerId => t.audiobook_tts_unofficial_notice,
  _ => null,
};

/// 服务类型切换菜单里每个引擎的说明（免费 / 需密钥）。
String? ttsProviderHint(String providerId) => switch (providerId) {
  EdgeTtsDescriptor.providerId ||
  MicrosoftTranslatorTtsDescriptor.providerId ||
  GoogleTranslateTtsDescriptor.providerId =>
    t.audiobook_tts_unofficial_free_hint,
  AzureTtsDescriptor.providerId ||
  GoogleCloudTtsDescriptor.providerId => t.audiobook_tts_key_required_hint,
  FishAudioTtsDescriptor.providerId => t.audiobook_tts_provider_fish_audio_hint,
  ElevenLabsTtsDescriptor.providerId =>
    t.audiobook_tts_provider_elevenlabs_hint,
  VoicevoxTtsDescriptor.providerId ||
  AivisSpeechTtsDescriptor.providerId ||
  SharevoxTtsDescriptor.providerId => t.audiobook_tts_provider_voicevox_hint,
  VoicepeakTtsDescriptor.providerId => t.audiobook_tts_provider_voicepeak_hint,
  UnslothStudioTtsDescriptor.providerId =>
    t.audiobook_tts_provider_unsloth_studio_hint,
  OpenAiCompatibleTtsDescriptor.providerId =>
    t.audiobook_tts_provider_openai_compatible_hint,
  CustomHttpTtsDescriptor.providerId =>
    t.audiobook_tts_provider_custom_http_hint,
  _ => null,
};

/// 自定义 HTTP 选了内置服务模板：文字会发给那家在线服务，编辑页照在线引擎一样提示。
bool ttsUsesOnlineTemplate(TtsVoicePreset preset) =>
    preset.providerId == CustomHttpTtsDescriptor.providerId &&
    customHttpTtsTemplateOf(
          preset.param(CustomHttpTtsDescriptor.templateKey),
        ) !=
        null;

String ttsCategoryLabel(TtsProviderCategory category) => switch (category) {
  TtsProviderCategory.external => t.audiobook_tts_category_external,
  TtsProviderCategory.online => t.audiobook_tts_category_online,
  TtsProviderCategory.system => t.audiobook_tts_category_system,
};

String ttsCategoryHint(TtsProviderCategory category) => switch (category) {
  TtsProviderCategory.external => t.audiobook_tts_category_external_hint,
  TtsProviderCategory.online => t.audiobook_tts_category_online_hint,
  TtsProviderCategory.system => t.audiobook_tts_category_system_hint,
};

String ttsParamLabel(String key) => switch (key) {
  GptSovitsTtsDescriptor.endpointKey => t.audiobook_tts_param_endpoint,
  GptSovitsTtsDescriptor.textLangKey => t.audiobook_tts_param_text_lang,
  GptSovitsTtsDescriptor.refAudioKey => t.audiobook_tts_param_ref_audio,
  GptSovitsTtsDescriptor.promptTextKey => t.audiobook_tts_param_prompt_text,
  GptSovitsTtsDescriptor.promptLangKey => t.audiobook_tts_param_prompt_lang,
  AzureTtsDescriptor.regionKey => t.audiobook_tts_param_region,
  IrodoriServerTtsDescriptor.captionKey => t.audiobook_tts_param_caption,
  IrodoriServerTtsDescriptor.modelVersionKey =>
    t.audiobook_tts_param_model_version,
  IrodoriServerTtsDescriptor.styleCaptionKey =>
    t.audiobook_tts_param_style_caption,
  OpenAiCompatibleTtsDescriptor.modelKey => t.audiobook_tts_param_model,
  OpenAiCompatibleTtsDescriptor.deliveryInstructionsKey =>
    t.audiobook_tts_param_delivery_instructions,
  'api_key' => t.audiobook_tts_param_api_key,
  kTtsBackupApiKey => t.audiobook_tts_param_backup_key,
  ElevenLabsTtsDescriptor.voiceIdKey => t.audiobook_tts_param_voice_id,
  FishAudioTtsDescriptor.voicesKey => t.audiobook_tts_param_fish_voices,
  FishAudioTtsDescriptor.speedKey => t.audiobook_tts_param_fish_speed,
  FishAudioTtsDescriptor.volumeKey => t.audiobook_tts_param_fish_volume,
  'voice' => t.audiobook_tts_param_voice,
  SystemTtsDescriptor.engineKey => t.audiobook_tts_param_engine,
  VoicevoxCompatibleTtsDescriptor.speakerKey => t.audiobook_tts_param_speaker,
  VoicevoxCompatibleTtsDescriptor.speedScaleKey ||
  VoicepeakTtsDescriptor.speedKey => t.audiobook_tts_param_speed,
  VoicevoxCompatibleTtsDescriptor.pitchScaleKey ||
  VoicepeakTtsDescriptor.pitchKey => t.audiobook_tts_param_pitch,
  VoicevoxCompatibleTtsDescriptor.intonationScaleKey =>
    t.audiobook_tts_param_intonation,
  VoicevoxCompatibleTtsDescriptor.volumeScaleKey =>
    t.audiobook_tts_param_volume,
  VoicepeakTtsDescriptor.executableKey => t.audiobook_tts_param_executable,
  VoicepeakTtsDescriptor.narratorKey => t.audiobook_tts_param_narrator,
  VoicepeakTtsDescriptor.emotionKey => t.audiobook_tts_param_emotion,
  CustomHttpTtsDescriptor.templateKey => t.audiobook_tts_param_template,
  CustomHttpTtsDescriptor.methodKey => t.audiobook_tts_param_method,
  CustomHttpTtsDescriptor.queryKey => t.audiobook_tts_param_query_template,
  CustomHttpTtsDescriptor.bodyKey => t.audiobook_tts_param_body_template,
  CustomHttpTtsDescriptor.headersKey => t.audiobook_tts_param_headers,
  CustomHttpTtsDescriptor.langKey => t.audiobook_tts_param_lang,
  UnslothStudioTtsDescriptor.languageKey => t.audiobook_tts_param_language,
  CustomHttpTtsDescriptor.responseKey => t.audiobook_tts_param_response_format,
  CustomHttpTtsDescriptor.responsePathKey =>
    t.audiobook_tts_param_response_path,
  _ => key,
};

/// 选择类参数取值的显示文案：自定义 HTTP 的返回格式有专门文案，其余按语言代码翻译
/// （认不出的原样显示，例如请求方法 `GET` / `POST`）。
String ttsChoiceLabel(String providerId, String key, String value) => switch ((
  providerId,
  key,
)) {
  (CustomHttpTtsDescriptor.providerId, CustomHttpTtsDescriptor.responseKey) =>
    switch (CustomHttpTtsResponse.parse(value)) {
      CustomHttpTtsResponse.audio => t.audiobook_tts_response_audio,
      CustomHttpTtsResponse.jsonBase64 => t.audiobook_tts_response_json_base64,
      CustomHttpTtsResponse.jsonUrl => t.audiobook_tts_response_json_url,
    },
  (CustomHttpTtsDescriptor.providerId, CustomHttpTtsDescriptor.templateKey) =>
    value.isEmpty
        ? t.audiobook_tts_template_none
        : customHttpTtsTemplateOf(value)?.name ?? value,
  (CustomHttpTtsDescriptor.providerId, _) => value,
  (
    OpenAiCompatibleTtsDescriptor.providerId,
    OpenAiCompatibleTtsDescriptor.deliveryInstructionsKey,
  ) =>
    switch (OpenAiDeliveryInstructionsMode.parse(value)) {
      OpenAiDeliveryInstructionsMode.auto =>
        t.audiobook_tts_param_delivery_instructions_auto,
      OpenAiDeliveryInstructionsMode.on =>
        t.audiobook_tts_param_delivery_instructions_on,
      OpenAiDeliveryInstructionsMode.off =>
        t.audiobook_tts_param_delivery_instructions_off,
    },
  (UnslothStudioTtsDescriptor.providerId, _) => _unslothLanguageLabel(value),
  (FishAudioTtsDescriptor.providerId, FishAudioTtsDescriptor.modelKey) =>
    value == FishAudioTtsDescriptor.freeModel
        ? '$value · ${t.audiobook_tts_param_fish_model_free}'
        : value,
  (ElevenLabsTtsDescriptor.providerId, ElevenLabsTtsDescriptor.languageKey) =>
    value == ElevenLabsTtsDescriptor.autoLanguage
        ? t.audiobook_tts_lang_auto
        : contentLanguageLabelOf(value),
  (
    IrodoriServerTtsDescriptor.providerId,
    IrodoriServerTtsDescriptor.modelVersionKey,
  ) =>
    switch (IrodoriServerModelVersion.parse(value)) {
      IrodoriServerModelVersion.v4 => t.audiobook_tts_irodori_model_v4,
      IrodoriServerModelVersion.v5 => t.audiobook_tts_irodori_model_v5,
    },
  _ => ttsLanguageLabel(value),
};

/// Unsloth Studio 的文本语言（CosyVoice 只读整句，没有 GPT-SoVITS「夹杂英文」那层
/// 区分，用不带括注的语言名）。
String _unslothLanguageLabel(String code) => switch (code) {
  UnslothStudioTtsDescriptor.autoLanguage => t.audiobook_tts_lang_auto,
  'zh' => t.audiobook_tts_lang_plain_zh,
  'ja' => t.audiobook_tts_lang_plain_ja,
  'en' => t.audiobook_tts_lang_en,
  'es' => t.audiobook_tts_lang_es,
  _ => code,
};

/// 非必填的声音类参数「不选」时显示什么（系统语音：默认引擎 / 按文字语言自动挑）。
String ttsParamEmptyLabel(String key) => switch (key) {
  SystemTtsDescriptor.engineKey => t.audiobook_tts_param_engine_default,
  _ => t.audiobook_tts_param_voice_auto,
};

/// GPT-SoVITS 语言代码的可读名称（`ja` 是「日语，夹杂的英文按英文读」，
/// `all_ja` 是「整句都按日语读」——只显示代码的话用户分不清）。未知代码原样返回。
String ttsLanguageLabel(String code) => switch (code) {
  'ja' => t.audiobook_tts_lang_ja,
  'all_ja' => t.audiobook_tts_lang_all_ja,
  'zh' => t.audiobook_tts_lang_zh,
  'all_zh' => t.audiobook_tts_lang_all_zh,
  'en' => t.audiobook_tts_lang_en,
  'ko' => t.audiobook_tts_lang_ko,
  'all_ko' => t.audiobook_tts_lang_all_ko,
  'yue' => t.audiobook_tts_lang_yue,
  'all_yue' => t.audiobook_tts_lang_all_yue,
  'auto' => t.audiobook_tts_lang_auto,
  'auto_yue' => t.audiobook_tts_lang_auto_yue,
  _ => code,
};

/// 参数下方的说明（没有返回 null）。
String? ttsParamHint(String providerId, String key) => switch ((
  providerId,
  key,
)) {
  (GptSovitsTtsDescriptor.providerId, GptSovitsTtsDescriptor.refAudioKey) =>
    t.audiobook_tts_param_ref_audio_hint,
  (GptSovitsTtsDescriptor.providerId, GptSovitsTtsDescriptor.apiKeyKey) =>
    t.audiobook_tts_param_bearer_hint,
  (
    OpenAiCompatibleTtsDescriptor.providerId,
    OpenAiCompatibleTtsDescriptor.modelKey,
  ) =>
    t.audiobook_tts_param_model_hint,
  (
    OpenAiCompatibleTtsDescriptor.providerId,
    OpenAiCompatibleTtsDescriptor.deliveryInstructionsKey,
  ) =>
    t.audiobook_tts_param_delivery_instructions_hint,
  (UnslothStudioTtsDescriptor.providerId, final String key) =>
    _unslothParamHint(key),
  (FishAudioTtsDescriptor.providerId, final String key) => _fishAudioParamHint(
    key,
  ),
  (ElevenLabsTtsDescriptor.providerId, final String key) =>
    _elevenLabsParamHint(key),
  (IrodoriTtsDescriptor.providerId, IrodoriTtsDescriptor.endpointKey) =>
    t.audiobook_tts_param_irodori_endpoint_hint,
  (
    IrodoriServerTtsDescriptor.providerId,
    IrodoriServerTtsDescriptor.endpointKey,
  ) =>
    t.audiobook_tts_param_irodori_server_endpoint_hint,
  (
    IrodoriServerTtsDescriptor.providerId,
    IrodoriServerTtsDescriptor.captionKey,
  ) =>
    t.audiobook_tts_param_caption_hint,
  (
    IrodoriServerTtsDescriptor.providerId,
    IrodoriServerTtsDescriptor.modelVersionKey,
  ) =>
    t.audiobook_tts_param_irodori_model_version_hint,
  (
    IrodoriServerTtsDescriptor.providerId,
    IrodoriServerTtsDescriptor.styleCaptionKey,
  ) =>
    t.audiobook_tts_param_irodori_style_caption_hint,
  (
    IrodoriServerTtsDescriptor.providerId,
    IrodoriServerTtsDescriptor.apiKeyKey,
  ) =>
    t.audiobook_tts_param_bearer_hint,
  (
    VoicevoxTtsDescriptor.providerId ||
        AivisSpeechTtsDescriptor.providerId ||
        SharevoxTtsDescriptor.providerId,
    VoicevoxCompatibleTtsDescriptor.endpointKey,
  ) =>
    t.audiobook_tts_param_voicevox_endpoint_hint,
  (
    VoicevoxTtsDescriptor.providerId ||
        AivisSpeechTtsDescriptor.providerId ||
        SharevoxTtsDescriptor.providerId,
    VoicevoxCompatibleTtsDescriptor.speedScaleKey ||
        VoicevoxCompatibleTtsDescriptor.pitchScaleKey ||
        VoicevoxCompatibleTtsDescriptor.intonationScaleKey ||
        VoicevoxCompatibleTtsDescriptor.volumeScaleKey,
  ) =>
    t.audiobook_tts_param_voicevox_scale_hint,
  (VoicepeakTtsDescriptor.providerId, VoicepeakTtsDescriptor.executableKey) =>
    t.audiobook_tts_param_voicepeak_executable_hint,
  (VoicepeakTtsDescriptor.providerId, VoicepeakTtsDescriptor.emotionKey) =>
    t.audiobook_tts_param_voicepeak_emotion_hint,
  (VoicepeakTtsDescriptor.providerId, VoicepeakTtsDescriptor.speedKey) =>
    t.audiobook_tts_param_voicepeak_speed_hint,
  (VoicepeakTtsDescriptor.providerId, VoicepeakTtsDescriptor.pitchKey) =>
    t.audiobook_tts_param_voicepeak_pitch_hint,
  (CustomHttpTtsDescriptor.providerId, final String key) =>
    _customHttpParamHint(key),
  _ => null,
};

/// Unsloth Studio 各参数的说明。
String? _unslothParamHint(String key) => switch (key) {
  UnslothStudioTtsDescriptor.apiKeyKey =>
    t.audiobook_tts_param_unsloth_api_key_hint,
  UnslothStudioTtsDescriptor.modelKey =>
    t.audiobook_tts_param_unsloth_model_hint,
  UnslothStudioTtsDescriptor.voiceKey =>
    t.audiobook_tts_param_unsloth_voice_hint,
  UnslothStudioTtsDescriptor.languageKey =>
    t.audiobook_tts_param_unsloth_language_hint,
  _ => null,
};

/// Fish Audio 各参数的说明。
String? _fishAudioParamHint(String key) => switch (key) {
  FishAudioTtsDescriptor.apiKeyKey => t.audiobook_tts_param_fish_api_key_hint,
  FishAudioTtsDescriptor.modelKey => t.audiobook_tts_param_fish_model_hint,
  FishAudioTtsDescriptor.voiceKey => t.audiobook_tts_param_fish_voice_hint,
  _ => null,
};

/// ElevenLabs 各参数的说明。
String? _elevenLabsParamHint(String key) => switch (key) {
  ElevenLabsTtsDescriptor.apiKeyKey =>
    t.audiobook_tts_param_elevenlabs_api_key_hint,
  ElevenLabsTtsDescriptor.modelKey =>
    t.audiobook_tts_param_elevenlabs_model_hint,
  ElevenLabsTtsDescriptor.voiceKey =>
    t.audiobook_tts_param_elevenlabs_voice_hint,
  ElevenLabsTtsDescriptor.languageKey =>
    t.audiobook_tts_param_elevenlabs_language_hint,
  _ => null,
};

/// 自定义 HTTP 各参数的说明（占位符 `{text}` 等是字面文字：本仓 slang 的插值语法是
/// `${x}`，花括号不会被当成参数）。
String? _customHttpParamHint(String key) => switch (key) {
  CustomHttpTtsDescriptor.templateKey => t.audiobook_tts_param_template_hint,
  CustomHttpTtsDescriptor.queryKey => t.audiobook_tts_param_query_template_hint,
  CustomHttpTtsDescriptor.bodyKey => t.audiobook_tts_param_body_template_hint,
  CustomHttpTtsDescriptor.headersKey => t.audiobook_tts_param_headers_hint,
  CustomHttpTtsDescriptor.apiKeyKey =>
    t.audiobook_tts_param_custom_api_key_hint,
  CustomHttpTtsDescriptor.langKey => t.audiobook_tts_param_lang_hint,
  CustomHttpTtsDescriptor.speedKey => t.audiobook_tts_param_custom_speed_hint,
  CustomHttpTtsDescriptor.responsePathKey =>
    t.audiobook_tts_param_response_path_hint,
  _ => null,
};

/// 失败码的文案。给了 [descriptor] 且该引擎不需要凭据（微软 Edge / 翻译接口等免费
/// 接口）时，「拒绝了请求」不提示去检查密钥——用户根本没有密钥可查，那是服务端
/// 拒绝（例如 Edge 旧主机对各地出口一律 403）。
///
/// 系统语音的失败（[SystemTtsFailure]）带具体原因与语言，用它自己的文案
/// （「系统语音不支持 xx，可以……」），不落成笼统的「不支持」（BUG-3669）。
String ttsFailureText(
  TtsFailure failure, {
  TtsProviderDescriptor? descriptor,
}) => failure is SystemTtsFailure
    ? systemTtsFailureText(failure)
    : switch (failure.code) {
        TtsFailureCode.notConfigured => t.audiobook_tts_failure_not_configured,
        TtsFailureCode.network => t.audiobook_tts_failure_network,
        TtsFailureCode.timeout => t.audiobook_tts_failure_timeout,
        TtsFailureCode.unauthorized
            when descriptor != null &&
                !descriptor.capabilities.needsCredential &&
                // 密钥可填可不填的服务（自定义 HTTP、带密钥的本机服务）照样提示查密钥。
                !descriptor.params.any(
                  (TtsParamSpec s) => s.kind == TtsParamKind.secret,
                ) =>
          t.audiobook_tts_failure_server,
        TtsFailureCode.unauthorized => t.audiobook_tts_failure_unauthorized,
        TtsFailureCode.rateLimited => t.audiobook_tts_failure_rate_limited,
        TtsFailureCode.serverError => t.audiobook_tts_failure_server,
        TtsFailureCode.badResponse => t.audiobook_tts_failure_bad_response,
        TtsFailureCode.rejected => t.audiobook_tts_failure_rejected,
        TtsFailureCode.busy => t.audiobook_tts_failure_busy,
        TtsFailureCode.localServiceUnavailable =>
          t.audiobook_tts_failure_local_service_unavailable,
        TtsFailureCode.quotaExceeded => t.audiobook_tts_failure_quota_exceeded,
        TtsFailureCode.planRequired => t.audiobook_tts_failure_plan_required,
        TtsFailureCode.unsupported => t.audiobook_tts_failure_unsupported,
        TtsFailureCode.unsupportedParameter =>
          (failure.param != null && failure.param!.isNotEmpty)
              ? t.audiobook_tts_failure_unsupported_parameter_named(
                  param: failure.param!,
                )
              : t.audiobook_tts_failure_unsupported_parameter,
        TtsFailureCode.irodoriServerNeedsV5 =>
          t.audiobook_tts_failure_irodori_server_needs_v5,
        TtsFailureCode.cancelled => t.audiobook_tts_failure_cancelled,
      };

/// 日语试听文本（日语声音 / 认不出语言时的默认）。
const String kTtsDefaultSampleText = 'こんにちは。これは朗読のテストです。';

/// 声音配置的试听文本：按 [languageTag]（BCP 47，取主语言子标签）给一句该语言的
/// 日常短句（与新手引导练习句同一份数据）；日语、认不出或没有该语言的句子时用
/// [kTtsDefaultSampleText]。
String ttsSampleTextFor(String? languageTag) {
  final String? primary = onboardingPrimaryLanguageSubtag(languageTag);
  if (primary == null || primary == 'ja') return kTtsDefaultSampleText;
  return kOnboardingSampleSentences[primary] ?? kTtsDefaultSampleText;
}

/// GPT-SoVITS 语言代码 → BCP 47 主语言（`all_ja` → `ja`，`yue` → `zh`）；
/// `auto` / `auto_yue` 按文字自动判，没有确定语言，返回 null。
String? ttsLanguageCodeToTag(String code) {
  final String bare = code.startsWith('all_') ? code.substring(4) : code;
  return switch (bare) {
    'ja' || 'zh' || 'en' || 'ko' => bare,
    'yue' => 'zh',
    _ => null,
  };
}

final RegExp _kVoiceLocalePrefix = RegExp(r'^([a-z]{2,3})-[A-Z]{2}(?:-|$)');

/// 从声音配置推断它要读的语言（试听文本跟着换）：GPT-SoVITS 看「文本语言」；
/// 其余提供商看声音 id 前缀的地区代码（Edge / Azure / Google 的 `en-US-…`）。
/// 推不出返回 null（VOICEVOX / VOICEPEAK / Irodori 等日语引擎也落到这里，用日语）。
String? ttsPresetLanguage(TtsVoicePreset preset) {
  if (preset.providerId == GptSovitsTtsDescriptor.providerId) {
    return ttsLanguageCodeToTag(
      preset.param(GptSovitsTtsDescriptor.textLangKey, fallback: 'ja'),
    );
  }
  // Unsloth Studio：固定了文本语言就按它试听；自动时推不出（声音 id 是不透明串）。
  if (preset.providerId == UnslothStudioTtsDescriptor.providerId) {
    final String lang = preset.param(
      UnslothStudioTtsDescriptor.languageKey,
      fallback: UnslothStudioTtsDescriptor.autoLanguage,
    );
    return lang == UnslothStudioTtsDescriptor.autoLanguage ? null : lang;
  }
  // ElevenLabs：固定了文本语言就按它试听（自动时由声音 id 推不出）。
  if (preset.providerId == ElevenLabsTtsDescriptor.providerId) {
    final String lang = preset.param(
      ElevenLabsTtsDescriptor.languageKey,
      fallback: ElevenLabsTtsDescriptor.autoLanguage,
    );
    return lang == ElevenLabsTtsDescriptor.autoLanguage ? null : lang;
  }
  final String voice = preset.params['voice'] ?? '';
  return _kVoiceLocalePrefix.firstMatch(voice)?.group(1);
}
