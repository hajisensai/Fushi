import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/audio_source_config.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/utils/misc/audio_mime.dart';
import 'package:fushi/src/utils/misc/desktop_audio_playback.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/learning_audio_ducking.dart';
import 'package:fushi/src/utils/misc/local_audio_db.dart'
    show LocalAudioUnavailableError, LocalAudioUnavailableReason;
import 'package:fushi/src/utils/misc/system_tts.dart'
    show resolveSystemTtsLanguageTag;
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi/src/utils/misc/word_audio_cache.dart';
import 'package:fushi/src/utils/misc/word_audio_resolver.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show Dictionary, FushiDicts;
import 'package:fushi_engine/dictionary/word_audio_request.dart';
import 'package:fushi_engine/dictionary/dictionary_media_types.dart'
    show DictionaryMediaRequest, parseDictionaryMediaUrl;
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/app_paths.dart';

export 'package:fushi/src/utils/misc/word_audio_cache.dart'
    show kWordAudioCacheMaxFiles;
export 'package:fushi/src/lookup/lookup_word_audio_entries.dart';
export 'package:fushi_engine/dictionary/word_audio_request.dart';

/// 单次本地音频库查询的**预算**上限：超过就不再等，把控制权还给 UI
/// （自动发音不能为了一个库把查词卡住）。
///
/// ⚠️ 这个值比 [LocalAudioDb] 只读连接自己的 `busy_timeout = 3000` **短**，
/// 所以库一旦真被占用，永远是这里先到点——[LocalAudioDb] 的 BUSY 分类根本
/// 来不及触发。因此预算耗尽必须**也**归成 [LocalAudioUnavailableError]
/// （BUG-1413）：旧实现 `return null` 与「库里真没这个词」同形，而且连一条
/// 日志都没有，是整条链上最静默的一个 fail-open 出口。
///
/// 预算本身不改（保持既有 500ms 手感）——改的是「预算耗尽」的**含义**：
/// 它是「没查出来」，不是「查出来没有」。
const Duration kLocalAudioQueryBudget = Duration(milliseconds: 500);

/// 查词发音解析从宿主读的东西（AppModel 实现）：音频源配置（合进本机本地音频库）、TTS 兜底
/// 的偏好与已装词典的词头语言、互联远端发音查询。窄接口让本文件不经 import 链连到 AppModel。
abstract interface class LookupAudioHost {
  /// App 当前生效的偏好仓库（TTS 兜底声音 / 倍速）。
  PreferencesRepository get prefsRepo;

  /// App 当前生效的音频源配置（已合入本机本地音频库条目）。
  List<AudioSourceConfig> get audioSourceConfigs;

  /// 把某份偏好里存的音频源配置 [saved] 合入本机本地音频库条目（浏览器扩展所选配置用）。
  List<AudioSourceConfig> audioSourceConfigsFrom(List<AudioSourceConfig> saved);

  /// App 当前生效的已装词典：词典名 → 声明的词头语言（[Dictionary.effectiveSourceLanguage]，
  /// 未声明为 null），形状同 [dictionaryLanguagesByName]。系统语音兜底定语言用——词条所在那本的
  /// 词头语言，其次各本声明的词头语言。词典仓库没装载就抛（不当成「没装词典」）。
  ///
  /// 只要这份派生数据、不要整个词典仓库：窄接口不把域服务再开一个入口给调用方
  /// （`app_model_domain_access_ratchet_test`）。
  Map<String, String?> get installedDictionaryLanguages;

  /// 本次查词语言（BCP 47）：[prefs] 为 null 时按 App 当前生效偏好，否则按那份偏好
  /// （浏览器扩展所选配置）的默认内容语言兜底。TTS 兜底没手动设过时按它取出厂值
  /// （[defaultLookupTtsFallbackVoiceFor]：英语 = 系统语音）。
  String? effectiveLookupLanguage({
    String? requested,
    PreferencesRepository? prefs,
  });

  /// 互联远端发音（`fushiRemote` 源启用时才调）。
  Future<String?> lookupRemoteAudio(String expression, String reading);
}

/// Resolves and plays the audio for [request]: enabled sources, then the
/// user-chosen TTS fallback voice (see [resolveLookupAudioUrl]).
///
/// 单一真相：收口自 base_source_page._playAutoReadWord 与
/// dictionary_page_mixin._playAutoReadWord 两份逐行相同的实现。两者唯一差异是
/// AppModel 的取法（[host] 现作参数），装配/超时/解析/播放完全一致。
Future<void> playLookupAudio(
  LookupAudioHost host,
  WordAudioRequest request,
) async {
  final String? url = await resolveLookupAudioUrl(host, request);
  if (url == null || url.isEmpty) return;

  // Plays remote URLs and local file paths uniformly, including Windows
  // drive-letter paths (BUG-046).
  await TtsChannel.instance.playAudioRef(
    url,
    volume: ReaderFushiSource.instance.lookupAudioVolumeGain,
  );
}

/// Resolves (but does not play) the word audio URL/path for [request]: enabled
/// sources first (looked up by its expression / reading), then — when
/// [ttsFallback] and a fallback voice is in effect for the lookup language
/// (see [lookupTtsFallbackVoiceOf]) — a TTS clip synthesized with that voice.
/// Single source of truth shared by [playLookupAudio], auto-read, the popup /
/// overlay `resolveWordAudio` bridge and remote-lookup audio.
///
/// 查词 ♪ 与制卡曾各走一套：制卡在音频源都落空后有 TTS 兜底，查词没有——同一个词
/// 点 + 制出的卡带 TTS 发音，查词页却显示「暂无发音」。兜底现在就在这一个解析点上。
/// 制卡链（[LocalAudioEnhancement]）自己的第 3 步就是 TTS 兜底，所以它传
/// `ttsFallback: false`，避免一个词合成两次。
///
/// [profileView]（反馈 biLEesNqWb）：浏览器扩展所选的非激活配置——音频源配置、TTS 兜底
/// 声音与系统语音的语言判据都取它；null = App 当前生效的设置。
///
/// [request] 的其余字段只影响 TTS 兜底（BUG-5946：整个词条上下文是一个值，见
/// [WordAudioRequest]）：命中原文决定念什么（反馈 WJFhjUGaTn，[wordAudioTtsText]），
/// 词典名决定系统语音用什么语言念（[wordAudioTtsLanguageTag]）。
///
/// 带 [WordAudioRequest.choice]（用户在「选择音频源」里明确选过，反馈 JIzK04ifXB）时只
/// 重新解析那一条：给不出就回 null，不悄悄换成别的源——退到哪里由调用方定。
Future<String?> resolveLookupAudioUrl(
  LookupAudioHost host,
  WordAudioRequest request, {
  bool ttsFallback = true,
  ProfileSettingsView? profileView,
}) async {
  final WordAudioChoiceRef? choice = request.choice;
  if (choice != null) {
    final WordAudioCandidate? chosen = await _buildLookupAudioResolver(host)
        .resolveChoice(
          expression: request.expression,
          reading: request.reading,
          sources: _lookupAudioSourceConfigs(host, profileView),
          choice: choice,
        );
    return chosen?.ref;
  }
  final String? configured = await _buildLookupAudioResolver(host)
      .resolveConfigured(
        expression: request.expression,
        reading: request.reading,
        sources: _lookupAudioSourceConfigs(host, profileView),
      );
  if (configured != null && configured.isNotEmpty) return configured;
  if (!ttsFallback) return configured;
  return synthesizeLookupTtsFallback(host, request, profileView: profileView);
}

List<AudioSourceConfig> _lookupAudioSourceConfigs(
  LookupAudioHost host,
  ProfileSettingsView? profileView,
) => profileView == null
    ? host.audioSourceConfigs
    : host.audioSourceConfigsFrom(profileView.prefs.audioSourceConfigs);

/// 查词 TTS 兜底：查词生效的兜底声音（手动设置值，没设过按查词语言取出厂值）合成
/// [request] 的读音（空则词头；词头带替换写法时念命中原文——与制卡兜底同一取词口径
/// [wordAudioTtsText]），语言按 [wordAudioTtsLanguageTag]，返回本地文件路径。不兜底
/// （非英语没设过 / 选了「不使用」）返回 null；合成
/// 失败（服务没起、凭据缺失……）记错误日志后返回 null，调用方照常显示「暂无发音」。
///
/// 「选择音频源」菜单在已配置源一条都没给出时补这一项：app 内弹窗
/// （[listWordAudioWebViewChoices]）与浏览器扩展（`/api/lookup/audio/list`）共用，
/// 菜单不能说「暂无发音」而单击 ♪ 却能播。
Future<String?> synthesizeLookupTtsFallback(
  LookupAudioHost host,
  WordAudioRequest request, {
  ProfileSettingsView? profileView,
}) async {
  // 兜底声音存在偏好里（查词界面只在偏好装载后出现）；没手动设过按查词语言取出厂值。
  final PreferencesRepository prefs = profileView?.prefs ?? host.prefsRepo;
  final MiningTtsFallbackVoice? choice = lookupTtsFallbackVoiceOf(
    prefs,
    lookupLanguage: host.effectiveLookupLanguage(prefs: profileView?.prefs),
  );
  if (choice == null) return null;
  final String text = wordAudioTtsText(
    expression: request.expression,
    reading: request.reading,
    matched: request.matched,
  );
  try {
    final File? file = await synthesizeMiningTtsFallback(
      text: text,
      choice: choice,
      audioFormat: prefs.miningAudioFormat,
      languageTag: wordAudioTtsLanguageTag(
        host,
        request,
        profileView: profileView,
      ),
      outputDir: await AppPaths.areaDirectory(AppStorageArea.lookupTtsTemp),
      systemTts: (String text, String outputPath, String? languageTag) =>
          TtsChannel.instance.ttsToFile(
            text,
            outputPath,
            languageTag: languageTag,
          ),
      voices: () => miningTtsVoiceSourceOf(TtsServices.of(prefs)),
      // 倍速烧进文件：弹窗 <audio>、Android 原生、桌面 just_audio 与跨设备查词
      // 拿到的都是同一份已变速的音频。
      tempo: ttsFallbackSpeedOf(prefs),
    );
    return file?.path;
  } on WordAudioUnavailable catch (e, stack) {
    reportWordAudioUnavailable(e, stack, manual: false);
    return null;
  }
}

/// 单词音频 TTS 兜底的系统语音语言（BUG-3669 / BUG-5946，判据见
/// [resolveSystemTtsLanguageTag]）：查词兜底与制卡兜底（`LocalAudioEnhancement`）
/// 共用这一个决定。词典按 [profileView]（浏览器扩展所选的非激活配置）或 App 当前
/// 的已装词典取。
String? wordAudioTtsLanguageTag(
  LookupAudioHost host,
  WordAudioRequest request, {
  ProfileSettingsView? profileView,
}) => wordAudioTtsLanguageTagFor(
  request,
  profileView == null
      ? host.installedDictionaryLanguages
      : dictionaryLanguagesByName(profileView.dictionaries),
);

/// 词典名 → 声明的词头语言（[Dictionary.effectiveSourceLanguage]，未声明为 null）：
/// [wordAudioTtsLanguageTagFor] 的词典入参形状，宿主（[LookupAudioHost.installedDictionaryLanguages]）
/// 与浏览器扩展所选配置（[ProfileSettingsView.dictionaries]）都折成它。
Map<String, String?> dictionaryLanguagesByName(
  Iterable<Dictionary> dictionaries,
) => <String, String?>{
  for (final Dictionary d in dictionaries) d.name: d.effectiveSourceLanguage,
};

/// [wordAudioTtsLanguageTag] 的纯函数半段：词条出自的那本词典（[dictionaryLanguages] 里名为
/// [WordAudioRequest.dictionaryName] 的）声明的词头语言是第 1 级判据；其次看文字
/// （词头 + 读音：日语汉字词的词头只有中日共用的汉字，假名在读音里）；再看已装词典
/// 是否只有一种词头语言。
String? wordAudioTtsLanguageTagFor(
  WordAudioRequest request,
  Map<String, String?> dictionaryLanguages,
) => resolveSystemTtsLanguageTag(
  text: '${request.expression} ${request.reading}',
  dictionaryLanguage: request.dictionaryName.isEmpty
      ? null
      : dictionaryLanguages[request.dictionaryName],
  installedDictionaryLanguages: dictionaryLanguages.values,
);

/// 「选择音频源」菜单的数据源：每个启用源各自解析出的全部候选（按配置顺序，
/// 远端列表型源展开成多个变体）。与 [resolveLookupAudioUrl] 共用同一个装配好的
/// [WordAudioResolver]（同样的本地库预算、远端冷却、互联查询），所以首项就是
/// 单击 ♪ 会播的那条。
///
/// [profileView]：同 [resolveLookupAudioUrl]。
Future<List<WordAudioCandidate>> listLookupAudioCandidates(
  LookupAudioHost host,
  WordAudioRequest request, {
  ProfileSettingsView? profileView,
}) {
  return _buildLookupAudioResolver(host).listConfigured(
    expression: request.expression,
    reading: request.reading,
    sources: _lookupAudioSourceConfigs(host, profileView),
  );
}

/// 菜单里一项的源显示名：用户起的名字优先；互联源用 i18n 名；没起名的远端源
/// 用 host（整条模板 URL 带 `{term}` 占位，塞进菜单既长又看不懂）。
String lookupAudioSourceDisplayName(AudioSourceConfig source) {
  final String label = source.label?.trim() ?? '';
  if (label.isNotEmpty) return label;
  switch (source.kind) {
    case AudioSourceKind.fushiRemote:
      return t.audio_source_fushi_interconnect;
    case AudioSourceKind.localAudio:
      return source.displayLabel;
    case AudioSourceKind.remoteAudio:
      final String url = source.url ?? '';
      final String host =
          Uri.tryParse(
            url.replaceAll('{term}', 'x').replaceAll('{reading}', 'x'),
          )?.host ??
          '';
      return host.isNotEmpty ? host : url;
  }
}

/// 「选择音频源」候选的 wire key：源在 `audioSourceConfigs` 里的下标（十进制串）。
/// 与变体名、变体次序一起构成一条发音的身份（[WordAudioChoiceRef]）：弹窗制卡与「高级
/// 制卡」都靠它在制卡那一刻只重新解析选中的那一个源；显示名会撞（没起名、同 host 的
/// 两个模板源）。
/// 不对应任何已配置源（TTS 兜底、别的设备给的结果）时为 `-1`。
const String kWordAudioChoiceSourceIndexKey = WordAudioChoiceRef.sourceIndexKey;

/// 「选择音频源」候选的 wire key：源种类（[AudioSourceKind.name]）；不对应已配置源时为空串。
const String kWordAudioChoiceKindKey = 'kind';

/// 「选择音频源」菜单的弹窗桥返回值（`listWordAudioSources`）：每项
/// `{name, variant, url, sourceIndex, variantIndex, kind}`，`url` 已经过 [audioRefToWebViewUrl]，
/// 弹窗 `<audio>` 可直接播放。转不出可播 URL 的候选（本地文件已不在）直接跳过。
Future<List<Map<String, String>>> listWordAudioWebViewChoices(
  LookupAudioHost host,
  WordAudioRequest request,
) async {
  final List<Map<String, String>> choices = await _webViewChoicesOf(
    await listLookupAudioCandidates(host, request),
  );
  if (choices.isNotEmpty) return choices;
  // 与单击 ♪ 同一兜底（[resolveLookupAudioUrl]）：菜单不能说「暂无发音」而单击却能播。
  final String? ttsUrl = await audioRefToWebViewUrl(
    await synthesizeLookupTtsFallback(host, request),
  );
  return <Map<String, String>>[
    if (ttsUrl != null && ttsUrl.isNotEmpty)
      <String, String>{
        'name': t.models_tts_fallback_voice,
        'variant': '',
        'url': ttsUrl,
        kWordAudioChoiceSourceIndexKey: '-1',
        kWordAudioChoiceKindKey: '',
      },
  ];
}

/// 只重新解析第 [sourceIndex] 个已配置源（形状同 [listWordAudioWebViewChoices]，
/// 不带 TTS 兜底）。「高级制卡」确认时刷新用户选中的互联源用：它的 URL 带短时令牌
/// （TODO-766），其余源的 URL 不会过期，不必把全部源再跑一遍。
Future<List<Map<String, String>>> listWordAudioWebViewChoicesForSource(
  LookupAudioHost host,
  WordAudioRequest request,
  int sourceIndex,
) async {
  return _webViewChoicesOf(
    await _buildLookupAudioResolver(host).listConfiguredSource(
      expression: request.expression,
      reading: request.reading,
      sources: _lookupAudioSourceConfigs(host, null),
      sourceIndex: sourceIndex,
    ),
  );
}

Future<List<Map<String, String>>> _webViewChoicesOf(
  List<WordAudioCandidate> candidates,
) async {
  final List<String?> urls = await Future.wait(<Future<String?>>[
    for (final WordAudioCandidate c in candidates) audioRefToWebViewUrl(c.ref),
  ]);
  return <Map<String, String>>[
    for (int i = 0; i < candidates.length; i++)
      if (urls[i] != null && urls[i]!.isNotEmpty)
        <String, String>{
          'name': lookupAudioSourceDisplayName(candidates[i].source),
          'variant': candidates[i].variant,
          'url': urls[i]!,
          kWordAudioChoiceSourceIndexKey: '${candidates[i].sourceIndex}',
          WordAudioChoiceRef.variantIndexKey: '${candidates[i].variantIndex}',
          kWordAudioChoiceKindKey: candidates[i].source.kind.name,
        },
  ];
}

WordAudioResolver _buildLookupAudioResolver(LookupAudioHost host) {
  return WordAudioResolver(
    queryLocalAudio: (expression, reading) async {
      try {
        return await TtsChannel.instance
            .queryLocalAudio(expression, reading)
            .timeout(kLocalAudioQueryBudget);
      } on TimeoutException {
        throw const LocalAudioUnavailableError(
          reason: LocalAudioUnavailableReason.timedOut,
        );
      }
    },
    queryLocalAudioByDbIndex: (expression, reading, dbIndex) async {
      try {
        return await TtsChannel.instance
            .queryLocalAudio(expression, reading, dbIndex: dbIndex)
            .timeout(kLocalAudioQueryBudget);
      } on TimeoutException {
        throw const LocalAudioUnavailableError(
          reason: LocalAudioUnavailableReason.timedOut,
        );
      }
    },
    queryLocalAudioListByDbIndex: (expression, reading, dbIndex) async {
      try {
        return await TtsChannel.instance
            .queryLocalAudioAll(expression, reading, dbIndex: dbIndex)
            .timeout(kLocalAudioQueryBudget);
      } on TimeoutException {
        throw const LocalAudioUnavailableError(
          reason: LocalAudioUnavailableReason.timedOut,
        );
      }
    },
    extractLocalAudio: TtsChannel.instance.extractLocalAudio,
    queryRemoteAudio: (expression, reading) =>
        host.lookupRemoteAudio(expression, reading),
  );
}

/// Auto-read a word, preferring the popup's own HTML5 `<audio>` element (the
/// unified fast path — no native/libmpv round-trip) and falling back to the Dart
/// player when the WebView is not ready or its `audio.play()` actually failed
/// (e.g. the platform autoplay policy blocked a document with no user
/// activation, BUG-1093), so auto-read never silently drops (Never break
/// userspace).
///
/// [playInWebView] plays an already-resolved WebView URL in the popup and
/// returns whether playback truly started (the popup reports the real
/// `audio.play()` outcome back over the `wordAudioPlayed` bridge); pass null
/// when this surface has no popup WebView (e.g. an inline full-page view),
/// which goes straight to the Dart fallback.
///
/// The audio ref is resolved exactly once and shared by both play paths — the
/// fallback must never re-resolve (a second resolve re-opens local DBs and
/// re-fires remote requests, and a transient remote failure would put the
/// source into cooldown twice).
///
/// Returns whether playback ACTUALLY started on either path (BUG-1127: the
/// caller-side dedupe window must not stay occupied by a silent failure).
Future<bool> autoReadWordUnified(
  LookupAudioHost host,
  WordAudioRequest request, {
  required Future<bool> Function(String url)? playInWebView,
}) async {
  final String? ref = await resolveLookupAudioUrl(host, request);
  return playResolvedLookupAudio(
    ref,
    label: request.expression,
    playInWebView: playInWebView,
  );
}

/// [autoReadWordUnified] 的播放半段：[ref] 已解析好（本机音频源，或别的设备给的
/// 发音——手机字幕遥控器查电脑的词典时，发音来自那台电脑），先交给弹窗 WebView 自己
/// 的 `<audio>` 播，失败再回落 Dart 播放器。[label] 只用于诊断留痕。
Future<bool> playResolvedLookupAudio(
  String? ref, {
  required String label,
  required Future<bool> Function(String url)? playInWebView,
}) async {
  if (ref == null || ref.isEmpty) return false;

  // BUG-3311：Android 主引擎上单词音频一律交原生播放器（不申请音频焦点），
  // 不再经弹窗 <audio>——见 [lookupWordAudioPlaysNatively]。
  if (playInWebView != null && !lookupWordAudioPlaysNatively) {
    final String? url = await audioRefToWebViewUrl(ref);
    if (url != null && url.isNotEmpty) {
      if (await playInWebView(url)) {
        debugLookupAudioRouteObserver?.call(LookupAudioRoute.webView, label);
        return true;
      }
      // The WebView reported a real failure (autoplay blocked / JS error /
      // bridge timeout). Record it — this exact silence used to be invisible
      // (zero logs) and cost a mis-rooted fix in BUG-1015 — then fall back.
      ErrorLogService.instance.logDiagnostic(
        'autoReadWordUnified',
        'WebView 播放失败（autoplay 拦截/未就绪/JS 异常），回落 Dart 播放器：'
            '$label',
      );
    }
  }

  if (playInWebView != null && learningAudioDuckingEnabledReader()) {
    return _playDuckedLookupAudio(
      ref,
      label: label,
      playInWebView: playInWebView,
    );
  }

  debugLookupAudioRouteObserver?.call(LookupAudioRoute.hostPlayer, label);
  return await TtsChannel.instance.playAudioRef(
    ref,
    volume: ReaderFushiSource.instance.lookupAudioVolumeGain,
  );
}

/// [playResolvedLookupAudio] 在 iOS 开了「压低其他音频」时的走法：宿主播放器先播（只有它
/// 能压低别家），AVPlayer 解不了的编码（Ogg / Opus 等）退回弹窗 `<audio>`，与手动 ♪
/// （popup.js `playWordAudio`）同样的兜底。期间被停掉的（关了弹窗）不再出声。
Future<bool> _playDuckedLookupAudio(
  String ref, {
  required String label,
  required Future<bool> Function(String url) playInWebView,
}) async {
  final int stops = DesktopAudioPlayback.stopGeneration;
  debugLookupAudioRouteObserver?.call(LookupAudioRoute.hostPlayer, label);
  if (await TtsChannel.instance.playAudioRef(
    ref,
    volume: ReaderFushiSource.instance.lookupAudioVolumeGain,
  )) {
    return true;
  }
  if (stops != DesktopAudioPlayback.stopGeneration) return false;
  final String? url = await audioRefToWebViewUrl(ref);
  if (url == null || url.isEmpty || !await playInWebView(url)) return false;
  debugLookupAudioRouteObserver?.call(LookupAudioRoute.webView, label);
  return true;
}

/// [playResolvedLookupAudio] 这次把单词音频交给了谁。
enum LookupAudioRoute {
  /// 弹窗 WebView 自己的 `<audio>` 真的开播了（统一快路径）。
  webView,

  /// 宿主播放器（桌面 media_kit / Android 原生 MediaPlayer）。
  hostPlayer,
}

/// 测试钩子：[playResolvedLookupAudio] 每次选定播放路径后回调（[label] = 词头）。
/// BUG-5278 的集成测试靠它断言「阅读器自动发音走的是弹窗 `<audio>`」。生产不设。
@visibleForTesting
void Function(LookupAudioRoute route, String label)?
debugLookupAudioRouteObserver;

/// 单词音频是否改走宿主原生播放器而不是弹窗 WebView 的 `<audio>`（BUG-3311）。
///
/// Android WebView 的 `<audio>` 一出声，Chromium 的 `AudioFocusDelegate` 就以
/// `AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK` 向系统申请音频焦点（`dumpsys audio` 实测
/// `req=3`），宿主没有任何开关能关掉它；部分 ROM（联想 ZUI，反馈 #D5hTCEYMmT）据此
/// 把 app 自己正在播的视频一起压低数秒。原生 `TtsChannelHandler` 的 MediaPlayer
/// 不申请焦点，读一个一秒的词不该去抢系统焦点。
///
/// 只在 Android **主引擎**为真：原生播放器只注册在主 Activity 的引擎上，弹窗词典 /
/// 悬浮词典的副引擎仍走 WebView `<audio>`（见 [TtsChannel.hostPlaybackRegistered]）。
///
/// iOS 上用户开了「播放学习语音时压低其他音频」也为真（反馈 L07-XukxxG）：WKWebView 的
/// `<audio>` 用 WebKit 自己管的会话，压低不了别家；要走宿主播放器才能按
/// [LearningAudioDucking] 压低并在播完恢复。
bool get lookupWordAudioPlaysNatively =>
    TtsChannel.hostPlaybackRegistered || learningAudioDuckingEnabledReader();

/// 弹窗 `playWordAudioNative` 桥的落地：把 popup.js 手里的可播 URL（远端
/// `http(s)://`、本地文件转成的 `data:` URL，见 [audioRefToWebViewUrl]；或词典
/// 释义里 `sound://` 链接改写成的 `image://?dictionary=&path=` 词典媒体 URL）交原生
/// 播放器播放。返回是否真的开始播放（远端源要等原生 prepare 完、start 成功才回
/// true）；false 时 popup.js 回落 `<audio>`。
Future<bool> playWordAudioUrlNatively(String url) async {
  final String? ref = await webViewWordAudioUrlToPlayableRef(url);
  if (ref == null) return false;
  return TtsChannel.instance.playAudioRef(
    ref,
    volume: ReaderFushiSource.instance.lookupAudioVolumeGain,
  );
}

/// 读一条词典媒体的字节（与弹窗 `image://` scheme 拦截器同一字节源）。
typedef DictionaryMediaBytesLoader =
    FutureOr<Uint8List?> Function(String dictionary, String path);

/// [audioRefToWebViewUrl] 的逆向：`http(s)://` 原样返回；`data:` URL 解码、
/// `image://?dictionary=&path=` 词典媒体 URL 取出字节，落到缓存目录下按内容寻址的
/// 文件（同一段音频复用同一文件，播放中的文件不会被下一次播放覆写），返回其路径。
/// 目录最多留 [maxCacheFiles] 个文件，按 mtime 淘汰最旧（复用时刷新 mtime）。
/// 其它形态、取不到字节或解码失败返回 null。
Future<String?> webViewWordAudioUrlToPlayableRef(
  String url, {
  Directory? cacheDir,
  DictionaryMediaBytesLoader loadDictionaryMedia = FushiDicts.mediaFile,
  int maxCacheFiles = kWordAudioCacheMaxFiles,
}) async {
  if (url.startsWith('http://') || url.startsWith('https://')) return url;
  final (Uint8List, String)? payload = await _decodeWordAudioPayload(
    url,
    loadDictionaryMedia,
  );
  if (payload == null) return null;
  final (Uint8List bytes, String fileExt) = payload;
  return cacheWordAudioBytes(
    bytes,
    fileExt,
    cacheDir: cacheDir,
    maxFiles: maxCacheFiles,
  );
}

/// 把 popup 交来的非 http URL 解成「字节 + 落盘扩展名」；认不出 / 空载荷回 null。
Future<(Uint8List, String)?> _decodeWordAudioPayload(
  String url,
  DictionaryMediaBytesLoader loadDictionaryMedia,
) async {
  if (url.startsWith('data:')) {
    final UriData data;
    try {
      data = UriData.parse(url);
    } on FormatException {
      return null;
    }
    final Uint8List bytes = data.contentAsBytes();
    if (bytes.isEmpty) return null;
    return (bytes, _audioExtensionForMime(data.mimeType));
  }
  if (url.startsWith('image:')) {
    // popup.js rewriteDictionaryMediaPath 的产物：
    // `image://?dictionary=<enc>&path=<enc>`，与 scheme 拦截器同一解析口径。
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) return null;
    final DictionaryMediaRequest? request = parseDictionaryMediaUrl(uri);
    if (request == null || request.isStylesheet) return null;
    final Uint8List? bytes = await loadDictionaryMedia(
      request.dictionary,
      request.path,
    );
    if (bytes == null || bytes.isEmpty) return null;
    return (bytes, _audioExtensionForMediaPath(request.path));
  }
  return null;
}

/// 词典媒体路径的扩展名（MDX 的 `.spx` / `.wav` 等原样保留，只是给人看的提示；
/// 原生 MediaPlayer 按内容嗅探）。没有或不像扩展名时用 `mp3`。
String _audioExtensionForMediaPath(String path) {
  final String name = path.substring(path.lastIndexOf('/') + 1);
  final int dot = name.lastIndexOf('.');
  final String ext = dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
  return RegExp(r'^[a-z0-9]{1,5}$').hasMatch(ext) ? ext : 'mp3';
}

/// `data:` URL 的 MIME → 落盘扩展名（[kAudioMimeByExtension] 的反查，取首个命中；
/// 原生 MediaPlayer 按内容嗅探，扩展名只是给人看的提示）。
String _audioExtensionForMime(String mime) {
  for (final MapEntry<String, String> e in kAudioMimeByExtension.entries) {
    if (e.value == mime) return e.key;
  }
  return 'mp3';
}

/// Resolves word audio for [expression] / [reading] into a URL that an HTML5
/// `<audio>` element inside the popup WebView can play directly on **every**
/// surface — the in-app InAppWebView, the app-external overlay WebView2, and the
/// browser extension. This is the single unified word-audio play path: instead
/// of handing the ref back to a native player (Android `MediaPlayer`) or libmpv
/// (desktop `just_audio`), the popup plays it itself, exactly like the browser
/// extension already does (`assets/browser_extension/bridge-shim.js`).
///
/// See [audioRefToWebViewUrl] for the ref → URL conversion. Returns null when no
/// enabled source resolves.
Future<String?> resolveWordAudioWebViewUrl(
  LookupAudioHost host,
  WordAudioRequest request,
) async => audioRefToWebViewUrl(await resolveLookupAudioUrl(host, request));

/// Converts a resolved audio ref (from [resolveLookupAudioUrl] /
/// [WordAudioResolver], i.e. a remote `http(s)://` URL **or** a local file path)
/// into a URL an HTML5 `<audio>` element can load with no per-WebView custom
/// scheme or native file handler:
///  - remote `http(s)://` refs pass through so `<audio>` streams them directly;
///  - a local file becomes a base64 `data:<mime>;base64,…` URL.
///
/// A `data:` URL is used (rather than a custom `audio://` scheme) precisely so
/// the app-external overlay's **native** WebView2 window needs zero native
/// changes — every WebView host can already play a `data:` URL. Word-audio clips
/// are small (tens of KB), so the one-time base64 is negligible and popup.js
/// caches the result per entry.
///
/// Returns null when [ref] is empty or the local file is missing.
Future<String?> audioRefToWebViewUrl(String? ref) async {
  if (ref == null || ref.isEmpty) return null;
  if (ref.startsWith('http')) return ref;
  final String path = ref.startsWith('file://')
      ? Uri.parse(ref).toFilePath()
      : ref;
  final File file = File(path);
  if (!await file.exists()) return null;
  final Uint8List bytes = await file.readAsBytes();
  if (bytes.isEmpty) return null;
  final String mime = audioMimeForPath(path);
  return 'data:$mime;base64,${base64Encode(bytes)}';
}

/// Audio Content-Type by file extension for `data:` URLs, so the WebView picks
/// the right decoder. Covers the formats the local-audio libraries emit
/// (Yomitan local audio server: mp3 / opus; plus common fallbacks). Unknown
/// extensions fall back to `audio/mpeg` — a `data:` URL is never
/// content-sniffed, so a definite audio/* type is required, and the Anki side
/// derives the media file extension back from this MIME (mp3 is the dominant
/// word-audio format). The extension → MIME mapping itself is the shared
/// [kAudioMimeByExtension] table (audio_mime.dart), also consumed by the sync
/// server's `remoteAudioContentTypeForPath` with its own octet-stream fallback.
String audioMimeForPath(String path) =>
    audioMimeForPathWithFallback(path, fallback: 'audio/mpeg');
