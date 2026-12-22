/// TTS 的应用级单例：引擎注册表、预设存储、磁盘缓存。
///
/// 缓存必须全应用一个实例（pin 计数不跨实例），所以统一从这里取。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/models/content_language.dart';
import 'package:fushi_engine/tts/local/gpt_sovits_local_engine.dart';
import 'package:fushi_engine/tts/local/irodori_local_engine.dart';
import 'package:fushi_engine/tts/local/irodori_voice_pack_provider.dart';
import 'package:fushi_engine/tts/local/voicevox_local_engine.dart';
import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/providers/gpt_sovits_tts_provider.dart';
import 'package:fushi_engine/tts/providers/irodori_server_tts_provider.dart';
import 'package:fushi_engine/tts/providers/voicevox_tts_provider.dart';
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_builtin_providers.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi_engine/utils/net/app_http.dart';

import 'package:fushi/src/media/audiobook/tts/system_tts_provider.dart';
import 'package:fushi/src/media/audiobook/tts/tts_language_default_voice.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/net/app_native_proxy.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

class TtsServices {
  TtsServices._(this.prefs)
    : store = TtsPresetStore(prefs),
      textRules = TtsTextRulesStore(prefs),
      localGptSovits = GptSovitsLocalEngine(
        prefs: prefs,
        httpClientFactory: createAppHttpClient,
      ),
      localIrodori = IrodoriLocalEngine(
        prefs: prefs,
        httpClientFactory: createAppHttpClient,
        // uv 自己出网（PyPI / PyTorch / Python 发行包）：经本机中继走 app 代理。
        childProxyEnvironment: () async =>
            appNativeProxyEnvironment(await ensureAppNativeProxyEndpoint()),
      ),
      localVoicevox = VoicevoxLocalEngine(
        prefs: prefs,
        httpClientFactory: createAppHttpClient,
        manifest: kVoicevoxManifest,
      ),
      localAivisSpeech = VoicevoxLocalEngine(
        prefs: prefs,
        httpClientFactory: createAppHttpClient,
        manifest: kAivisSpeechManifest,
        // AivisSpeech 首次启动会从 AivisHub 下默认模型：经本机中继走 app 代理。
        childProxyEnvironment: () async =>
            appNativeProxyEnvironment(await ensureAppNativeProxyEndpoint()),
      ) {
    registry = TtsProviderRegistry(<TtsProviderDescriptor>[
      for (final TtsProviderDescriptor d in kBuiltinTtsProviders)
        // GPT-SoVITS 换成会自动拉起本机托管服务的版本（id / 参数 / 缓存键不变）。
        if (d is GptSovitsTtsDescriptor)
          AutoStartGptSovitsTtsDescriptor(localGptSovits)
        // 官方 Irodori-TTS-Server 同理（本机部署的服务朗读时自动拉起）。
        else if (d is IrodoriServerTtsDescriptor)
          AutoStartIrodoriServerTtsDescriptor(localIrodori)
        // 本机一键部署的 VOICEVOX / AivisSpeech 同理。
        else if (d is VoicevoxTtsDescriptor)
          AutoStartVoicevoxTtsDescriptor(localVoicevox)
        else if (d is AivisSpeechTtsDescriptor)
          AutoStartAivisSpeechTtsDescriptor(localAivisSpeech)
        else
          d,
      const SystemTtsDescriptor(),
    ]);
  }

  static TtsServices? _instance;

  /// [prefs] 只在首次调用时生效（app 只有一份偏好仓储）。
  static TtsServices of(PrefStore prefs) => _instance ??= TtsServices._(prefs);

  /// 已创建的单例（退出清理用：没用过 TTS 就不必为了停服务而创建它）。
  static TtsServices? get existing => _instance;

  /// 建单例时的偏好仓（只读已建好的单例的地方——如设置搜索求值副标题——经它
  /// 读 TTS 相关偏好，不必碰 AppModel）。
  final PrefStore prefs;

  final TtsPresetStore store;

  /// 撤销删除把声音放回预设仓时递增：开着的声音列表据此重读。
  final ValueNotifier<int> voicesRestored = ValueNotifier<int>(0);

  /// 文本处理规则（发音词典 / 合成前替换 / 识别后替换）：朗读、制作与设置页共用
  /// 这一份。
  final TtsTextRulesStore textRules;

  /// 本机一键部署的 GPT-SoVITS（仅 Windows 可用；服务进程随 app 退出终止）。
  final GptSovitsLocalEngine localGptSovits;

  /// 本机一键部署的官方 Irodori-TTS-Server（桌面三端；服务进程随 app 退出终止）。
  final IrodoriLocalEngine localIrodori;

  /// 本机一键部署的 VOICEVOX ENGINE（桌面三端；服务进程随 app 退出终止）。
  final VoicevoxLocalEngine localVoicevox;

  /// 本机一键部署的 AivisSpeech Engine（同上）。
  final VoicevoxLocalEngine localAivisSpeech;

  /// [providerId] 对应的本机一键部署引擎（VOICEVOX / AivisSpeech）；其它引擎 null。
  VoicevoxLocalEngine? voicevoxLocalFor(String providerId) =>
      switch (providerId) {
        VoicevoxTtsDescriptor.providerId => localVoicevox,
        AivisSpeechTtsDescriptor.providerId => localAivisSpeech,
        _ => null,
      };

  late final TtsProviderRegistry registry;

  /// 声音包（Irodori v4-Large + LoRA / 参考音频组）的引擎描述符。故意不进 [registry]
  /// （那里的引擎会出现在「添加声音」里），只给制作侧经 [productionDescriptor] 查。
  late final IrodoriVoicePackTtsDescriptor voicePacks =
      IrodoriVoicePackTtsDescriptor(localIrodori);

  /// 制作侧（有声书制作台 / 漫画有声）按引擎 id 查描述符：注册表里的引擎 + 声音包。
  TtsProviderDescriptor? productionDescriptor(String providerId) =>
      providerId == kIrodoriPackProviderId ? voicePacks : registry[providerId];

  final TtsHost host = TtsHost(
    log: (String message) =>
        ErrorLogService.instance.log('Tts', message, StackTrace.current),
  );

  TtsAudioCache? _cache;

  final StreamController<void> _cacheUsage = StreamController<void>.broadcast();

  /// 这次运行里已经打开过的缓存；还没人用过朗读时为 null（不为了查询去建它）。
  TtsAudioCache? get openedCache => _cache;

  /// 朗读缓存「有没有句子被钉着」可能变了（存储页的朗读缓存条目据此刷新此刻能不能
  /// 删）。缓存还没打开时也能先订：打开之后它的变化从这里转出来。
  Stream<void> get cacheUsageChanges => _cacheUsage.stream;

  Future<TtsAudioCache> cache() async {
    final TtsAudioCache? existing = _cache;
    if (existing != null) return existing;
    final Directory support = await enginePaths.supportRootDirectory();
    return _cache ??= TtsAudioCache(
      root: Directory(AppStorageArea.ttsCache.pathUnder(support.path)),
    )..addListener(() => _cacheUsage.add(null));
  }

  /// 从没配过声音时内置一份「微软 Edge」（免费、免配置，开箱即可朗读）。只在清单
  /// 从未写过时生效：用户删光声音后不会再塞回来。
  Future<void> seedBuiltinVoiceIfUnset() async {
    if (store.hasStoredPresets) return;
    const TtsVoicePreset edge = TtsVoicePreset(
      id: 'builtin_edge',
      providerId: EdgeTtsDescriptor.providerId,
      name: 'Microsoft Edge · Nanami',
      params: <String, String>{
        EdgeTtsDescriptor.voiceKey: EdgeTtsDescriptor.defaultVoice,
      },
    );
    await store.savePresets(const <TtsVoicePreset>[edge]);
    await store.setFallbackPresetId(edge.id);
  }

  /// 猜测语言只给尚未选过声音的用户兜底，作品声明的语言始终有效。
  String? voiceLanguage({
    required String? declared,
    required String? fallback,
  }) => resolveContentLanguage(
    explicit: declared,
    globalDefault: store.hasSelectedVoice ? null : fallback,
  );

  TtsVoicePreset? defaultForMedia(TtsMediaVoiceScope scope) =>
      defaultPresetForLanguage(
        voiceLanguage(
          declared: scope.languageIsFallback ? null : scope.language,
          fallback: scope.language,
        ),
      );

  /// 当前预设及其引擎；没配 / 引擎在本平台不可用返回 null。
  ({TtsVoicePreset preset, TtsProviderDescriptor descriptor})? activeVoice() {
    final TtsVoicePreset? preset = store.activePreset();
    if (preset == null) return null;
    final TtsProviderDescriptor? descriptor = registry[preset.providerId];
    if (descriptor == null || !descriptor.isAvailable) return null;
    return (preset: preset, descriptor: descriptor);
  }

  /// 没有任何一层点名声音时，读 [language] 内容用的声音：「使用中」声音读得了这门
  /// 语言就用它，否则换成这门语言的声音（清单里的优先，没有就用内置微软 Edge）。
  /// 规则见 [ttsDefaultPresetForLanguage]；用户删光了声音时返回 null。
  TtsVoicePreset? defaultPresetForLanguage(String? language) =>
      ttsDefaultPresetForLanguage(
        active: store.activePreset(),
        presets: store.loadPresets(),
        language: language,
        usable: (TtsVoicePreset preset) {
          final TtsProviderDescriptor? descriptor = registry[preset.providerId];
          return descriptor != null &&
              descriptor.isAvailable &&
              descriptor.validate(preset).isEmpty;
        },
      );

  /// [scope] 这部作品朗读用的声音：本书指定 → 系列 + 语言 → 全局「使用中」声音
  /// （[TtsMediaVoices]）。作品表里的声音已被删、或引擎在本机不可用时跳过它往下
  /// 回落，不报错——作品表是设备本地的，换台设备 / 删了声音都不该让朗读起不来。
  /// 参数不全的声音照样返回（与 [activeVoice] 同口径，由调用方提示去补）。
  TtsMediaVoice? voiceForMedia(TtsMediaVoiceScope scope) {
    final List<({String presetId, TtsVoiceSource source})> candidates = store
        .loadMediaVoices()
        .candidatesFor(scope);
    if (candidates.isNotEmpty) {
      final Map<String, TtsVoicePreset> presets = <String, TtsVoicePreset>{
        for (final TtsVoicePreset p in store.loadPresets()) p.id: p,
      };
      for (final ({String presetId, TtsVoiceSource source}) c in candidates) {
        final TtsVoicePreset? preset = presets[c.presetId];
        if (preset == null) continue;
        final TtsProviderDescriptor? descriptor = registry[preset.providerId];
        if (descriptor == null || !descriptor.isAvailable) continue;
        return (preset: preset, descriptor: descriptor, source: c.source);
      }
    }
    final TtsVoicePreset? preset = defaultForMedia(scope);
    if (preset == null) return null;
    final TtsProviderDescriptor? descriptor = registry[preset.providerId];
    if (descriptor == null || !descriptor.isAvailable) return null;
    return (
      preset: preset,
      descriptor: descriptor,
      source: TtsVoiceSource.defaultVoice,
    );
  }
}

/// 一部作品实际用的声音及其来源层。
typedef TtsMediaVoice = ({
  TtsVoicePreset preset,
  TtsProviderDescriptor descriptor,
  TtsVoiceSource source,
});
