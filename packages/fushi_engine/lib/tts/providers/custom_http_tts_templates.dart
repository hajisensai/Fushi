part of 'custom_http_tts_provider.dart';

/// 自定义 HTTP 朗读的内置服务模板：一张数据表，每家服务一条，用户选了就只剩 API key 与
/// 声音要填。
///
/// - 预设里只存模板 id（`template`）、key 与声音，地址 / 请求体 / 取值路径在合成时从这张表
///   取（[customHttpTtsResolvePreset]）：服务改了接口，改表即可，用户不用重填。
/// - 加一家服务 = 加一条数据，不写新的引擎；字段只写官方文档给得出依据的，同一份示例写进
///   `docs/tts-custom-http.md`，由测试对齐。
class CustomHttpTtsTemplate {
  const CustomHttpTtsTemplate({
    required this.id,
    required this.name,
    required this.params,
    required this.defaultVoice,
    required this.voices,
    required this.docsUrl,
  });

  /// 持久化 id（写进预设，不可改名）。
  final String id;

  /// 服务名（专有名词，不翻译）。
  final String name;

  /// 自定义 HTTP 引擎的参数值（地址、方法、请求体、请求头、返回格式与路径）。
  final Map<String, String> params;

  /// 没选声音时代入 `{voice}` 的值。
  final String defaultVoice;

  /// 官方文档列出的声音 id（列表之外还能手填）。
  final List<String> voices;

  /// 接口依据。
  final String docsUrl;
}

/// 小米 MiMo（`mimo-v2.5-tts`）：走 OpenAI 风格的 chat/completions，要读的文字放在
/// assistant 消息里，音频以 base64 放在 `choices[0].message.audio.data`。
const CustomHttpTtsTemplate kXiaomiMimoTtsTemplate = CustomHttpTtsTemplate(
  id: 'xiaomi_mimo',
  name: 'Xiaomi MiMo',
  docsUrl: 'https://mimo.mi.com/docs/zh-CN/api/audio/tts',
  defaultVoice: 'mimo_default',
  voices: <String>[
    'mimo_default',
    '冰糖',
    '茉莉',
    '苏打',
    '白桦',
    'Mia',
    'Chloe',
    'Milo',
    'Dean',
  ],
  params: <String, String>{
    CustomHttpTtsDescriptor.endpointKey:
        'https://api.xiaomimimo.com/v1/chat/completions',
    CustomHttpTtsDescriptor.methodKey: 'POST',
    CustomHttpTtsDescriptor.headersKey: 'api-key: {api_key}',
    CustomHttpTtsDescriptor.bodyKey: '''
{
  "model": "mimo-v2.5-tts",
  "messages": [
    {"role": "assistant", "content": "{text}"}
  ],
  "audio": {"format": "wav", "voice": "{voice}"}
}''',
    CustomHttpTtsDescriptor.responseKey: 'json_base64',
    CustomHttpTtsDescriptor.responsePathKey: 'choices.0.message.audio.data',
  },
);

/// 全部内置模板。
const List<CustomHttpTtsTemplate> kCustomHttpTtsTemplates =
    <CustomHttpTtsTemplate>[kXiaomiMimoTtsTemplate];

/// 按 id 找模板；空串（自己填写）与不认识的 id 返回 null。
CustomHttpTtsTemplate? customHttpTtsTemplateOf(String id) {
  for (final CustomHttpTtsTemplate t in kCustomHttpTtsTemplates) {
    if (t.id == id) return t;
  }
  return null;
}

/// 一份预设实际用的参数：选了模板就用模板的整套字段（自己以前填的地址 / 请求体等不掺进来），
/// 没选原样返回。
TtsVoicePreset customHttpTtsResolvePreset(TtsVoicePreset preset) {
  final CustomHttpTtsTemplate? template = customHttpTtsTemplateOf(
    preset.param(CustomHttpTtsDescriptor.templateKey).trim(),
  );
  if (template == null) return preset;
  final String voice = preset.param(CustomHttpTtsDescriptor.voiceKey).trim();
  return preset.copyWith(
    params: <String, String>{
      ...template.params,
      CustomHttpTtsDescriptor.templateKey: template.id,
      CustomHttpTtsDescriptor.voiceKey: voice.isEmpty
          ? template.defaultVoice
          : voice,
    },
  );
}

/// 改选模板 [id]（空串 = 自己填写）后的预设：
/// - 选上模板：自己填过的字段留着（切回来还在），但清掉 API key 与声音——它们是另一家服务
///   的，不能带着发给新地址；
/// - 从模板切到自己填写：自己以前填过地址就回到那一套（同样清掉 key 与声音），没填过就把
///   模板的内容整套抄下来，在它的基础上改（同一家服务，key 与声音留着）。
TtsVoicePreset customHttpTtsPickTemplate(TtsVoicePreset preset, String id) {
  final String current = preset
      .param(CustomHttpTtsDescriptor.templateKey)
      .trim();
  if (id == current) return preset;
  final Map<String, String> params = Map<String, String>.of(preset.params);
  final CustomHttpTtsTemplate? leaving = customHttpTtsTemplateOf(current);
  final bool hasOwn = (params[CustomHttpTtsDescriptor.endpointKey] ?? '')
      .trim()
      .isNotEmpty;
  if (id.isEmpty && leaving != null && !hasOwn) {
    params
      ..addAll(leaving.params)
      ..remove(CustomHttpTtsDescriptor.templateKey);
    if ((params[CustomHttpTtsDescriptor.voiceKey] ?? '').trim().isEmpty) {
      params[CustomHttpTtsDescriptor.voiceKey] = leaving.defaultVoice;
    }
    return preset.copyWith(params: params);
  }
  if (id.isEmpty) {
    params.remove(CustomHttpTtsDescriptor.templateKey);
  } else {
    params[CustomHttpTtsDescriptor.templateKey] = id;
  }
  params.remove('${CustomHttpTtsDescriptor.voiceKey}_name');
  final CustomHttpTtsTemplate? entering = customHttpTtsTemplateOf(id);
  if (entering == null) {
    params.remove(CustomHttpTtsDescriptor.voiceKey);
  } else {
    params[CustomHttpTtsDescriptor.voiceKey] = entering.defaultVoice;
  }
  return preset.copyWith(
    params: params,
    secrets: Map<String, String>.of(preset.secrets)
      ..remove(CustomHttpTtsDescriptor.apiKeyKey),
  );
}
