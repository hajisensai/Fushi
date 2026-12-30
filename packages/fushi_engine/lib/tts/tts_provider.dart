/// TTS 引擎契约：描述符（静态信息 + 参数表 + 由预设造实例）与实例（真合成）。
library;

import 'dart:io';

import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi_engine/utils/net/app_http.dart';

/// 参数在设置页的输入形态。[multiline] 是多行文本（请求模板、请求头这类）。
enum TtsParamKind { url, text, secret, choice, voice, multiline }

/// 引擎的一个可配置参数。UI 按 [key] 取文案（app 侧 i18n），按 [kind] 选控件。
class TtsParamSpec {
  const TtsParamSpec({
    required this.key,
    required this.kind,
    this.required = false,
    this.defaultValue,
    this.choices = const <String>[],
    this.affectsAudio = true,
    this.allowsCustomValue = false,
    this.execTarget = false,
  });

  final String key;
  final TtsParamKind kind;
  final bool required;
  final String? defaultValue;

  /// [TtsParamKind.choice] 的取值（显示文案由 app 按值翻译或原样显示）。
  final List<String> choices;

  /// 改了它声音会变 → 进缓存键。地址、密钥这类不影响音色的参数为 false：
  /// 换个局域网 IP 不该让整本书的缓存失效。
  final bool affectsAudio;

  /// [TtsParamKind.voice] 的选择列表之外还能手填一个 id：服务端的声音库太大、
  /// 列不全（Fish Audio 公共声音库、ElevenLabs 共享声音），用户从网页复制 id 来用。
  final bool allowsCustomValue;

  /// 值是 app 合成时会启动的程序（VOICEPEAK 的位置）：换掉它等于换掉那个程序，所以只许
  /// 用户自己改，AI 助手经控制通道写不进（同一约束在操作参数侧是 `OpParamRole.execTarget`、
  /// 在设置行侧是 `SettingsTextItem.execTarget`）。
  final bool execTarget;
}

/// 宿主注入：出站 HTTP 与诊断日志。默认走全应用代理装配点。
class TtsHost {
  const TtsHost({this.httpClientFactory = _defaultHttpClient, this.log});

  final HttpClient Function() httpClientFactory;

  /// 只会收到错误码与 HTTP 状态这类可公开信息。
  final void Function(String message)? log;

  static HttpClient _defaultHttpClient() => createAppHttpClient();
}

/// 一个合成实例（绑定一份预设的地址 / 凭据 / 声音）。
abstract class TtsProvider {
  TtsCapabilities get capabilities;

  /// 把 [text] 合成到 [outputPath]。失败抛 [TtsFailure]。
  Future<TtsResult> synthesize(
    String text, {
    required String outputPath,
    required TtsCancelToken cancel,
  });

  /// 可选声音。不支持列举的引擎返回空列表。
  Future<List<TtsVoice>> listVoices({TtsCancelToken? cancel}) async =>
      const <TtsVoice>[];

  /// [TtsParamKind.voice] 类参数 [paramKey] 的可选值（设置页的选择列表）。默认就是
  /// [listVoices]；一个引擎有多个这类参数时（系统语音的「引擎」与「声音」）按 key 分别给。
  Future<List<TtsVoice>> listParamOptions(
    String paramKey, {
    TtsCancelToken? cancel,
  }) => listVoices(cancel: cancel);

  Future<void> dispose() async {}
}

/// 引擎的大类：自建 / 本机外部服务、在线服务、系统语音。
enum TtsProviderCategory { external, online, system }

/// 引擎描述符：一类引擎一个单例。
abstract class TtsProviderDescriptor {
  const TtsProviderDescriptor();

  /// 持久化 id（写进预设，不可改名）。
  String get id;

  TtsCapabilities get capabilities;

  /// 设置页「添加声音」按这一类列出；同类引擎在编辑页里互相切换。
  TtsProviderCategory get category => capabilities.online
      ? TtsProviderCategory.online
      : TtsProviderCategory.external;

  /// 用 [preset] 合成时，正文会不会发给第三方在线服务。隐私提示、计费提示、限流参数、
  /// 「改用本机声音」都只看它，不直接看 [capabilities]：同一个引擎可以因预设而异
  /// （自定义 HTTP 选了内置的在线服务模板）。
  bool isOnline(TtsVoicePreset preset) => capabilities.online;

  /// [preset] 归哪一类：在线与否按 [isOnline]，其余同引擎的 [category]。
  TtsProviderCategory categoryOf(TtsVoicePreset preset) =>
      isOnline(preset) ? TtsProviderCategory.online : category;

  List<TtsParamSpec> get params;

  /// 本平台能不能用（系统 TTS 之类受平台限制）。
  bool get isAvailable => true;

  TtsProvider create(TtsVoicePreset preset, TtsHost host);

  /// 预设缺什么。空列表 = 可用。返回缺失 / 非法的参数 key。
  List<String> validate(TtsVoicePreset preset) {
    final List<String> problems = <String>[];
    for (final TtsParamSpec spec in params) {
      final String value = preset.param(spec.key, fallback: spec.defaultValue);
      if (spec.required && value.trim().isEmpty) {
        problems.add(spec.key);
        continue;
      }
      if (spec.kind == TtsParamKind.url && value.trim().isNotEmpty) {
        final Uri? uri = Uri.tryParse(value.trim());
        if (uri == null ||
            !(uri.isScheme('http') || uri.isScheme('https')) ||
            uri.host.isEmpty) {
          problems.add(spec.key);
        }
      }
    }
    return problems;
  }

  /// 参数 [key] 在这份预设下用不用得上（设置页只显示用得上的）。一个引擎的参数随别的
  /// 参数变得无效时覆盖（Irodori 官方服务：说法只有 v5 用）。用不上的值照样留在预设
  /// 里，切回来还在；合成与缓存身份由引擎自己按同一规则忽略它。
  bool paramApplies(TtsVoicePreset preset, String key) => true;

  /// 参数 [key] 由 app 托管的本机服务决定时，实际生效的值；null = 由预设自己说了算。
  /// 非 null 时预设里的值不起作用，设置页显示这个值、不让改，并说明原因。
  String? managedParamValue(TtsVoicePreset preset, String key) => null;

  /// 用户在 [paramKey] 的选择列表里选中 [option]（`null` = 清空）时，连同 [paramKey]
  /// 一起写进预设的其他参数；值为 `null` 表示删掉该键。用来把合成要用、但只有服务端
  /// 知道的属性（克隆声音的参考文字稿 / 参考语言）快照进预设，让 [audioIdentity]
  /// 看得到它们。默认不写。
  Map<String, String?> paramsForPickedOption(
    String paramKey,
    TtsVoice? option,
  ) => const <String, String?>{};

  /// [TtsParamKind.choice] 参数 [key] 改成 [value]（空串 = 清空）后的整份预设。一个选项牵动
  /// 别的参数或凭据时覆盖（自定义 HTTP 的服务模板）；默认只改这一项。设置页与控制通道同一条路。
  TtsVoicePreset presetForPickedChoice(
    TtsVoicePreset preset,
    String key,
    String value,
  ) {
    final Map<String, String> params = Map<String, String>.of(preset.params);
    if (value.isEmpty) {
      params.remove(key);
    } else {
      params[key] = value;
    }
    return preset.copyWith(params: params);
  }

  /// 进缓存键的音色身份：引擎 id + 影响声音的参数 + 预设版本。
  Map<String, Object?> audioIdentity(
    TtsVoicePreset preset,
  ) => <String, Object?>{
    'provider': id,
    'revision': preset.revision,
    for (final TtsParamSpec spec in params)
      if (spec.affectsAudio && spec.kind != TtsParamKind.secret)
        spec.key: preset.param(spec.key, fallback: spec.defaultValue).trim(),
  };
}

/// 预设里覆盖并发数的参数键（通用参数，不在各引擎的 [TtsProviderDescriptor.params] 里，
/// 不进缓存键）。
const String kTtsConcurrencyParam = 'concurrency';

/// 并发上限的可选范围（自建服务按显卡能力调，在线服务调高容易被限流）。
const int kTtsMaxConcurrency = 8;

/// 这份预设实际用的并发请求数：用户设了就用（夹到 1..[kTtsMaxConcurrency]），
/// 否则用引擎默认值。系统语音只能串行。
int ttsEffectiveConcurrency(
  TtsProviderDescriptor descriptor,
  TtsVoicePreset preset,
) {
  if (descriptor.category == TtsProviderCategory.system) return 1;
  final int? custom = int.tryParse(preset.param(kTtsConcurrencyParam).trim());
  if (custom == null) return descriptor.capabilities.maxConcurrency;
  return custom.clamp(1, kTtsMaxConcurrency);
}

/// 引擎注册表。app 在启动时把平台相关的描述符（系统 TTS）补进来。
class TtsProviderRegistry {
  TtsProviderRegistry(Iterable<TtsProviderDescriptor> descriptors)
    : _byId = <String, TtsProviderDescriptor>{
        for (final TtsProviderDescriptor d in descriptors) d.id: d,
      };

  final Map<String, TtsProviderDescriptor> _byId;

  TtsProviderDescriptor? operator [](String id) => _byId[id];

  List<TtsProviderDescriptor> get available => <TtsProviderDescriptor>[
    for (final TtsProviderDescriptor d in _byId.values)
      if (d.isAvailable) d,
  ];
}
