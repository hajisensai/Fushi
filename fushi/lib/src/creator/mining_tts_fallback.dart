/// 制卡**单词音频**的 TTS 兜底：用哪个声音（偏好）与怎么合成。
///
/// 兜底链（[LocalAudioEnhancement]）：本地 Yomitan 音频库 → 配置的音频源 → 这里。
/// 声音可选：
/// - 系统语音（默认，`TtsChannel.ttsToFile`，按文字语言自动挑声音：Android
///   TextToSpeech、iOS AVSpeechSynthesizer、Windows OneCore / SAPI、macOS say、
///   Linux Open JTalk / espeak-ng，一律出 WAV）；想固定引擎 / 声音就选一份系统语音预设；
/// - 用户在「朗读声音」里配置的任一预设（在线 / 本机服务 / 系统），经引擎注册表
///   取 provider，合成走全应用共用的 [TtsAudioCache]（同词同音色不重复合成）；
/// - 不使用 TTS 兜底。
///
/// 例句的声音另记一份（[TtsVoiceUse.sentence]），与词语共用这里的解析与合成；制卡时怎么用
/// 见 mining_sentence_tts.dart。来源有原声却没取到的卡不做 TTS 顶替（BUG-172）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioFormat;
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_silence.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi_engine/tts/tts_reject_split.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show buildFfmpegAtempoFilter, retempoAudioFileViaFfmpeg;
import 'package:material_ui/material_ui.dart' show immutable, visibleForTesting;
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi/src/models/preference_keys.dart'
    show
        kMiningTtsFallbackVoicePref,
        kSentenceTtsLanguageVoicesPref,
        kSentenceTtsVoicePref,
        kTtsLanguageVoicesPref;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/playback_speed.dart';
import 'package:fushi/src/utils/misc/system_tts.dart';

export 'package:fushi/src/models/preference_keys.dart'
    show
        kMiningTtsFallbackVoicePref,
        kSentenceTtsLanguageVoicesPref,
        kSentenceTtsVoicePref,
        kTtsLanguageVoicesPref;

/// double：TTS 兜底发音（查词 ♪ / 自动发音、制卡单词音频）的倍速，默认 1.0。
/// 倍速是 TTS 声音本身的属性：制卡单词音频一律按它，不受有声书「句子音频跟随
/// 播放倍速」开关影响。范围同有声书倍速（[kTtsFallbackSpeedMin]..[kTtsFallbackSpeedMax]）。
const String kTtsFallbackSpeedPref = 'tts_fallback_speed';

/// TTS 兜底倍速下限 / 上限（与有声书倍速拖动条同一范围，[kPlaybackSpeedMin]..[kPlaybackSpeedMax]）。
const double kTtsFallbackSpeedMin = kPlaybackSpeedMin;
const double kTtsFallbackSpeedMax = kPlaybackSpeedMax;

/// 读 TTS 兜底倍速；坏值 / 越界夹回范围，非数字回落 1.0。
double ttsFallbackSpeedOf(PrefStore prefs) {
  final Object? raw = prefs.getPref(kTtsFallbackSpeedPref, defaultValue: 1.0);
  if (raw is! num || !raw.isFinite) return 1.0;
  return raw.toDouble().clamp(kTtsFallbackSpeedMin, kTtsFallbackSpeedMax);
}

Future<void> setTtsFallbackSpeed(PrefStore prefs, double speed) =>
    prefs.setPref(
      kTtsFallbackSpeedPref,
      speed.clamp(kTtsFallbackSpeedMin, kTtsFallbackSpeedMax),
    );

enum MiningTtsFallbackKind { system, none, preset }

/// 兜底声音的选择。
@immutable
class MiningTtsFallbackVoice {
  const MiningTtsFallbackVoice.system()
    : kind = MiningTtsFallbackKind.system,
      presetId = null;

  const MiningTtsFallbackVoice.none()
    : kind = MiningTtsFallbackKind.none,
      presetId = null;

  const MiningTtsFallbackVoice.preset(String this.presetId)
    : kind = MiningTtsFallbackKind.preset;

  static const String systemWire = 'system';
  static const String noneWire = 'none';
  static const String presetPrefix = 'preset:';

  final MiningTtsFallbackKind kind;

  /// 仅 [MiningTtsFallbackKind.preset] 非 null。
  final String? presetId;

  String get wire => switch (kind) {
    MiningTtsFallbackKind.system => systemWire,
    MiningTtsFallbackKind.none => noneWire,
    MiningTtsFallbackKind.preset => '$presetPrefix$presetId',
  };

  /// 未写过 / 不认识的值 = 系统语音（升级前的行为）。
  static MiningTtsFallbackVoice parse(Object? raw) {
    if (raw is! String) return const MiningTtsFallbackVoice.system();
    if (raw == noneWire) return const MiningTtsFallbackVoice.none();
    if (raw.startsWith(presetPrefix) && raw.length > presetPrefix.length) {
      return MiningTtsFallbackVoice.preset(raw.substring(presetPrefix.length));
    }
    return const MiningTtsFallbackVoice.system();
  }

  @override
  bool operator ==(Object other) =>
      other is MiningTtsFallbackVoice &&
      other.kind == kind &&
      other.presetId == presetId;

  @override
  int get hashCode => Object.hash(kind, presetId);

  @override
  String toString() => 'MiningTtsFallbackVoice($wire)';
}

/// 一份声音选择管的是词语还是例句：两份分开记，格式与解析相同。
enum TtsVoiceUse {
  word,
  sentence;

  /// 通用声音的存值（空串 = 没设过）。
  Object? _readVoice(PrefStore prefs) => switch (this) {
    word => prefs.getPref(kMiningTtsFallbackVoicePref, defaultValue: ''),
    sentence => prefs.getPref(kSentenceTtsVoicePref, defaultValue: ''),
  };

  Future<void> _writeVoice(PrefStore prefs, String wire) => switch (this) {
    word => prefs.setPref(kMiningTtsFallbackVoicePref, wire),
    sentence => prefs.setPref(kSentenceTtsVoicePref, wire),
  };

  /// 按内容语言指定的声音映射的存值（JSON；空串 = 没设过）。
  Object? _readLanguageVoices(PrefStore prefs) => switch (this) {
    word => prefs.getPref(kTtsLanguageVoicesPref, defaultValue: ''),
    sentence => prefs.getPref(kSentenceTtsLanguageVoicesPref, defaultValue: ''),
  };

  Future<void> _writeLanguageVoices(PrefStore prefs, String json) =>
      switch (this) {
        word => prefs.setPref(kTtsLanguageVoicesPref, json),
        sentence => prefs.setPref(kSentenceTtsLanguageVoicesPref, json),
      };
}

/// 声音按主语言选择（英语 en-US / en-GB 共用，中文简繁共用）。
/// [tag] 只取有依据的内容语言（声明的语言、查词语言，或
/// [resolveSystemTtsLanguageTag] 的判定），不以界面语言顶替；取不到走通用设置。
String? ttsFallbackLanguageKey(String? tag) {
  final String value = (tag ?? '').trim().toLowerCase();
  if (!RegExp(r'^[a-z]{2,3}([-_][a-z0-9]{2,8})*$').hasMatch(value)) return null;
  final String base = primaryLanguageSubtag(value);
  return const <String>{'und', 'mul', 'zxx', 'mis'}.contains(base)
      ? null
      : base;
}

Map<String, MiningTtsFallbackVoice> ttsLanguageVoices(
  PrefStore prefs, {
  TtsVoiceUse use = TtsVoiceUse.word,
}) {
  final Object? raw = use._readLanguageVoices(prefs);
  final Map<String, MiningTtsFallbackVoice> result =
      <String, MiningTtsFallbackVoice>{};
  if (raw is! String || raw.isEmpty) return result;
  final Object? stored;
  try {
    stored = jsonDecode(raw);
  } on FormatException {
    return result;
  }
  if (stored is Map<String, dynamic>) {
    for (final MapEntry<String, dynamic> e in stored.entries) {
      final MiningTtsFallbackVoice voice = MiningTtsFallbackVoice.parse(
        e.value,
      );
      if (e.key == ttsFallbackLanguageKey(e.key) && voice.wire == e.value) {
        result[e.key] = voice;
      }
    }
  }
  return result;
}

Future<void> setTtsLanguageVoice(
  PrefStore prefs,
  String language,
  MiningTtsFallbackVoice? voice, {
  TtsVoiceUse use = TtsVoiceUse.word,
}) async {
  final String? key = ttsFallbackLanguageKey(language);
  if (key == null) throw ArgumentError.value(language, 'language');
  final Map<String, MiningTtsFallbackVoice> map = ttsLanguageVoices(
    prefs,
    use: use,
  );
  if (voice == null) {
    map.remove(key);
  } else {
    map[key] = voice;
  }
  await use._writeLanguageVoices(
    prefs,
    jsonEncode(<String, String>{
      for (final MapEntry<String, MiningTtsFallbackVoice> e in map.entries)
        e.key: e.value.wire,
    }),
  );
}

/// 用户手动设过的兜底声音（含「不使用」）；从没设过（空串 / 键不在）为 null，此时
/// 各条链按自己的出厂值走（制卡：[miningTtsFallbackVoiceOf]；查词：
/// [defaultLookupTtsFallbackVoiceFor]）。手动设过的值一律优先。
///
/// [contentLanguage] 必须表态：合成时给要念的内容的语言（按语言指定的声音优先，
/// 判不出为 null）；读写「通用兜底声音」这一项本身时给 null。
MiningTtsFallbackVoice? ttsFallbackVoiceOverrideOf(
  PrefStore prefs, {
  required String? contentLanguage,
  TtsVoiceUse use = TtsVoiceUse.word,
}) {
  final String? key = ttsFallbackLanguageKey(contentLanguage);
  if (key != null) {
    final MiningTtsFallbackVoice? selected = ttsLanguageVoices(
      prefs,
      use: use,
    )[key];
    if (selected != null) return selected;
  }
  final Object? raw = use._readVoice(prefs);
  if (raw is! String || raw.isEmpty) return null;
  return MiningTtsFallbackVoice.parse(raw);
}

/// 制卡（[LocalAudioEnhancement] 第 3 步）的兜底声音：手动设置值，没设过 = 系统语音
/// （升级前的行为，与语言无关）。[contentLanguage] 见 [ttsFallbackVoiceOverrideOf]。
MiningTtsFallbackVoice miningTtsFallbackVoiceOf(
  PrefStore prefs, {
  required String? contentLanguage,
}) =>
    ttsFallbackVoiceOverrideOf(prefs, contentLanguage: contentLanguage) ??
    const MiningTtsFallbackVoice.system();

/// 制卡时给没有原声的例句自动生成音频用的声音：该语言的例句声音 → 例句通用声音 → 不生成。
/// 没选过不生成，也不退到词语的声音：整句会发给所选服务，要用户明确选过。
MiningTtsFallbackVoice miningSentenceTtsVoiceOf(
  PrefStore prefs, {
  required String? contentLanguage,
}) =>
    ttsFallbackVoiceOverrideOf(
      prefs,
      contentLanguage: contentLanguage,
      use: TtsVoiceUse.sentence,
    ) ??
    const MiningTtsFallbackVoice.none();

/// 用户点了朗读键 / 「用 TTS 生成」时的声音：例句依次用例句声音、词语声音，词语只用词语声音；
/// 都没选或选了「不使用」时用系统语音（那两项管的是自动兜底，这里是用户明确要出声）。
MiningTtsFallbackVoice explicitTtsVoiceOf(
  PrefStore prefs, {
  required TtsVoiceUse use,
  required String? contentLanguage,
}) {
  for (final TtsVoiceUse source in <TtsVoiceUse>[
    if (use == TtsVoiceUse.sentence) TtsVoiceUse.sentence,
    TtsVoiceUse.word,
  ]) {
    final MiningTtsFallbackVoice? voice = ttsFallbackVoiceOverrideOf(
      prefs,
      contentLanguage: contentLanguage,
      use: source,
    );
    if (voice != null && voice.kind != MiningTtsFallbackKind.none) return voice;
  }
  return const MiningTtsFallbackVoice.system();
}

/// 查词 TTS 兜底在 [lookupLanguage]（BCP 47，`AppModel.effectiveLookupLanguage`；
/// null / 空 = 未知）下的**出厂值**（用户 2026-12-15 拍板，照扫描窗口按查词语言分
/// 出厂值的先例 `FushiDicts.defaultScanLengthFor`）：英语 = 系统语音，其余（含未知）
/// = 不兜底。
///
/// 为什么只有英语：2026-09-13 去掉内置第三方远端音频源后，英语没有出厂可用的真人
/// 音频源（local-audio-yomichan 默认关、偏日语），新英语用户点 ♪ 只会「暂无发音」；
/// 日语等语言维持「只用音频源」，不突然冒出系统语音。
MiningTtsFallbackVoice defaultLookupTtsFallbackVoiceFor(
  String? lookupLanguage,
) => primaryLanguageSubtag(lookupLanguage?.trim() ?? '') == 'en'
    ? const MiningTtsFallbackVoice.system()
    : const MiningTtsFallbackVoice.none();

/// 查词在 [lookupLanguage] 下实际生效的兜底声音（含「不使用」）：手动设置值优先，
/// 没设过按语言取出厂值（[defaultLookupTtsFallbackVoiceFor]）。设置页显示的就是它。
MiningTtsFallbackVoice effectiveLookupTtsFallbackVoice(
  PrefStore prefs, {
  required String? lookupLanguage,
}) =>
    ttsFallbackVoiceOverrideOf(prefs, contentLanguage: lookupLanguage) ??
    defaultLookupTtsFallbackVoiceFor(lookupLanguage);

/// 查词播放（♪ / 自动发音）在全部音频源都没命中时用的兜底声音；null = 不兜底。
///
/// 与制卡兜底共用同一个偏好：手动选过的声音两条链一致；没设过时查词按
/// [lookupLanguage] 取出厂值（英语 = 系统语音，其余不兜底），制卡仍是系统语音
/// ——英语下两条链同为系统语音。选了「不使用」不兜底。
MiningTtsFallbackVoice? lookupTtsFallbackVoiceOf(
  PrefStore prefs, {
  required String? lookupLanguage,
}) {
  final MiningTtsFallbackVoice choice = effectiveLookupTtsFallbackVoice(
    prefs,
    lookupLanguage: lookupLanguage,
  );
  return choice.kind == MiningTtsFallbackKind.none ? null : choice;
}

Future<void> setMiningTtsFallbackVoice(
  PrefStore prefs,
  MiningTtsFallbackVoice voice, {
  TtsVoiceUse use = TtsVoiceUse.word,
}) => use._writeVoice(prefs, voice.wire);

/// 本平台制卡兜底用的系统语音引擎名（专有名词，不翻译）；null = 本平台没有。
///
/// 与 `TtsChannel.ttsToFile` / `ttsToFileDesktop` 的分派同一张表：Android / iOS 走
/// 原生，桌面走各 OS 自带引擎。「系统语音」这一项按文字语言自动挑声音；想固定某个
/// 引擎 / 声音，就建一份系统语音的朗读声音预设、在这里选那份预设。
String? systemTtsEngineName() {
  if (Platform.isAndroid) return 'Android TextToSpeech';
  if (Platform.isIOS) return 'iOS AVSpeechSynthesizer';
  if (Platform.isWindows) return 'Windows OneCore / SAPI';
  if (Platform.isMacOS) return 'macOS say';
  if (Platform.isLinux) return 'Open JTalk / espeak-ng';
  return null;
}

/// 这次单词音频确定拿不到，且有可以告诉用户的原因（选中的声音合成失败：服务没起、
/// 网络错误、凭据缺失、声音已删除……）。手动触发时把 [reason] 拼进
/// `audio_unavailable` 提示，自动触发时只记日志。
class WordAudioUnavailable implements Exception {
  const WordAudioUnavailable(this.reason, {this.cause});

  /// 已翻译的一句话原因。
  final String reason;

  /// 底层错误（[TtsFailure] 等），只进日志。
  final Object? cause;

  @override
  String toString() => cause == null
      ? 'WordAudioUnavailable($reason)'
      : 'WordAudioUnavailable($reason; $cause)';
}

/// 手动触发时给用户看的提示：`audio_unavailable` + 原因。
String wordAudioUnavailableMessage(WordAudioUnavailable error) =>
    '${t.audio_unavailable} ${error.reason}';

/// 单词音频拿不到时的上报：记日志 + 决定要不要提示用户。
///
/// - 总是记错误日志（设置 › 诊断 › 错误日志可查）；
/// - [manual]（用户主动点的）：每次都弹带原因的提示；
/// - 自动触发且原因是**系统语音**（[SystemTtsFailure]：不支持该语言、没装语音
///   数据、没有引擎……）：这是设备配置问题，不提示的话用户只会看到卡片永远没有
///   单词发音、却不知道为什么（BUG-3669）。但批量 / 连续制卡时每张卡都会撞同一个
///   原因，所以**同一判据（[SystemTtsFailure.dedupeKey] = 原因 + 语言）在本进程
///   内只提示一次**；换了原因或语言会再提示；
/// - 自动触发的其它原因（选中的在线 / 本机声音服务失败）维持只记日志——它们按句
///   变化（网络抖动等），自动路径逐张弹会刷屏，手动预览时会带原因提示。
class WordAudioFailureReporter {
  WordAudioFailureReporter({required this.log, required this.notify});

  /// 生产实例：日志进 [ErrorLogService]，提示走 [FushiToast]。
  static WordAudioFailureReporter instance = WordAudioFailureReporter(
    log: (String tag, Object error, StackTrace stack) =>
        ErrorLogService.instance.log(tag, error, stack),
    notify: (String message) => FushiToast.show(
      msg: message,
      toastLength: Toast.LENGTH_LONG,
      gravity: ToastGravity.BOTTOM,
      severity: ToastSeverity.error,
    ),
  );

  final void Function(String tag, Object error, StackTrace stack) log;
  final void Function(String message) notify;

  final Set<String> _notifiedAutoKeys = <String>{};

  void report(
    WordAudioUnavailable error,
    StackTrace stack, {
    required bool manual,
  }) {
    // toString 带原因与底层错误码（TtsFailure 只含可公开诊断，不含正文 / 凭据）。
    log('LocalAudioEnhancement.ttsFallback', error, stack);
    if (manual) {
      notify(wordAudioUnavailableMessage(error));
      return;
    }
    final Object? cause = error.cause;
    if (cause is! SystemTtsFailure) return;
    if (!_notifiedAutoKeys.add(cause.dedupeKey)) return;
    notify(wordAudioUnavailableMessage(error));
  }
}

/// 统一的失败上报（见 [WordAudioFailureReporter]）。
void reportWordAudioUnavailable(
  WordAudioUnavailable error,
  StackTrace stack, {
  required bool manual,
}) => WordAudioFailureReporter.instance.report(error, stack, manual: manual);

/// 兜底合成要用到的 TTS 体系入口（生产 = [TtsServices]，测试可注入假实现）。
abstract interface class MiningTtsVoiceSource {
  TtsVoicePreset? presetById(String id);

  TtsProviderDescriptor? descriptorOf(String providerId);

  TtsHost get host;

  Future<TtsAudioCache> cache();
}

class _ServicesVoiceSource implements MiningTtsVoiceSource {
  const _ServicesVoiceSource(this._services);

  final TtsServices _services;

  @override
  TtsVoicePreset? presetById(String id) {
    for (final TtsVoicePreset preset in _services.store.loadPresets()) {
      if (preset.id == id) return preset;
    }
    return null;
  }

  @override
  TtsProviderDescriptor? descriptorOf(String providerId) =>
      _services.registry[providerId];

  @override
  TtsHost get host => _services.host;

  @override
  Future<TtsAudioCache> cache() => _services.cache();
}

MiningTtsVoiceSource miningTtsVoiceSourceOf(TtsServices services) =>
    _ServicesVoiceSource(services);

/// 单词音频 TTS 兜底**念什么字**：查词播放与制卡兜底共用这一处取词口径。
///
/// 读音是**假名 / 谚文**（[phoneticScriptLanguageOf] 非 null）时念读音，否则念词头。
/// 日语 / 韩语词典的读音是给汉字 / 汉字词标的表音写法，念它能避开 TTS 把汉字读错
/// （生 = せい / なま）；而中文词典的读音是拼音 / 注音 / 粤拼、别的语言是 IPA / 罗马字，
/// 那是给人看的转写，TTS 拿到 `qiǎng` 只会照拉丁字母念，必须念词头（搶）才对
/// （BUG-5945）。读音空时同样念词头。
///
/// 词头 / 读音里带替换写法（斜杠：英语习惯表达词典的
/// `quite a/the something`、`instead of somebody/something`）时，TTS 会把斜杠连同
/// 两侧的备选一起念出来（「quite a slash the something」，反馈 WJFhjUGaTn）——这时
/// 改念查词命中的**原文**（[matched]，即句子里实际出现的那个写法，如 `quite some`）。
///
/// 命中原文本身也带斜杠（词头就是 `AC/DC`、`24/7` 这类字面斜杠）、或没有命中原文
/// （手动建卡、别的设备给的结果）时照旧念读音 / 词头。
String wordAudioTtsText({
  required String expression,
  required String reading,
  String matched = '',
}) {
  final String headword = phoneticScriptLanguageOf(reading) != null
      ? reading
      : expression;
  final String source = matched.trim();
  if (source.isEmpty) return headword;
  if (!_hasAlternateSlash(headword) || _hasAlternateSlash(source)) {
    return headword;
  }
  return source;
}

bool _hasAlternateSlash(String text) =>
    text.contains('/') || text.contains('／');

/// 兜底产物（系统语音 / 预设）复制到调用方目录时的文件名前缀：
/// `tts_term_<缓存键前 16 位>.<扩展名>`，同词同声音同名、不同词互不覆盖。
const String kTtsTermAudioFilePrefix = 'tts_term_';

/// 系统语音兜底在共用 [TtsAudioCache] 里的音色身份。系统声音随设备而变，身份里带
/// 平台名；语言决定系统挑哪个声音，也进身份（同一个词按英语 / 日语念是两段音频）。
@visibleForTesting
Map<String, Object?> systemTtsFallbackAudioIdentity({
  required String? languageTag,
  String? platform,
}) => <String, Object?>{
  'provider': 'system_word_fallback',
  'language': languageTag ?? '',
  'platform': platform ?? Platform.operatingSystem,
};

/// 系统语音合成函数的形状（生产 = `TtsChannel.ttsToFile`）：成功返回写出的路径，
/// 失败抛 [SystemTtsFailure]。
typedef SystemTtsToFile =
    Future<String> Function(
      String text,
      String outputPath,
      String? languageTag,
    );

/// 整段变速的形状（生产 = [retempoAudioFileViaFfmpeg]）：成功返回 [outputPath]，
/// 失败返回 null（失败原因已由实现记进错误日志）。
typedef TtsFallbackRetempo =
    Future<String?> Function({
      required String inputPath,
      required String outputPath,
      required double tempo,
    });

Future<String?> _ffmpegRetempo({
  required String inputPath,
  required String outputPath,
  required double tempo,
}) => retempoAudioFileViaFfmpeg(
  inputPath: inputPath,
  outputPath: outputPath,
  tempo: tempo,
);

/// 兜底链第 3 步：按 [choice] 合成 [text] 的单词音频。
///
/// - 系统语音：经全应用共用的 [TtsAudioCache]（键 = [systemTtsFallbackAudioIdentity]
///   + 文字）调 `systemTts(text, <缓存的 .part 临时文件>, languageTag)`，产物与预设
///   一样复制成 [outputDir] 下按缓存键命名的文件——不同词、并发合成、上一段还在播放
///   时合成下一段都互不覆盖（旧实现每次写同一个 `tts_term_audio.wav`，BUG-6180）。
///   [languageTag] 是要念的语言（[resolveSystemTtsLanguageTag] 的结果，null =
///   引擎默认语言）。失败抛带原因的 [WordAudioUnavailable]（cause 是
///   [SystemTtsFailure]），不再静默返回 null（BUG-3669）。
/// - 不使用：直接返回 null，不碰任何 TTS。
/// - 预设：经 [voices] 取引擎合成（走缓存），产物复制到 [outputDir] 下按缓存键
///   命名、扩展名随真实格式（wav / mp3）的文件——不同词互不覆盖。失败抛
///   [WordAudioUnavailable]，**不回退系统语音**。
///
/// [tempo]：倍速（变速不变调）。null / 1.0 原样返回合成产物；否则经 [retempo]
/// （ffmpeg atempo）另写一份 `<原名>_x<倍速>.<[audioFormat] 的扩展名>` 返回——三条播放
/// 后端（弹窗 `<audio>` / Android 原生 / 桌面 just_audio）与 Anki 卡片因此拿到同一份
/// 已变速的文件，不必各自实现倍速。变速失败（ffmpeg 缺失 / 编码失败，已记日志）时
/// 退回原速产物：发音照常可用，只是没变速。
///
/// [audioFormat]：变速产物的编码格式——它会进卡片，与句子音频同一个用户选择（AAC /
/// MP3，拍板 KVaud-OVEf），调用方传 `prefs.miningAudioFormat`（已按本机编码器落实）。
Future<File?> synthesizeMiningTtsFallback({
  required String text,
  required MiningTtsFallbackVoice choice,
  required SentenceAudioFormat audioFormat,
  required Directory outputDir,
  required SystemTtsToFile systemTts,
  required MiningTtsVoiceSource Function() voices,
  String? languageTag,
  double? tempo,
  TtsFallbackRetempo retempo = _ffmpegRetempo,
}) async {
  final File? source = await _synthesizeAtSourceSpeed(
    text: text,
    choice: choice,
    outputDir: outputDir,
    systemTts: systemTts,
    voices: voices,
    languageTag: languageTag,
  );
  if (source == null || tempo == null) return source;
  if (buildFfmpegAtempoFilter(tempo) == null) return source;
  final String name = p.basenameWithoutExtension(source.path);
  final File out = File(
    p.join(
      p.dirname(source.path),
      '${name}_x${tempo.toStringAsFixed(2)}.'
      '${audioFormat.extension}',
    ),
  );
  // 产物按缓存键命名（同名 = 同词同声音），已变速过的直接复用；同一份变速产物
  // 并发请求时只做一次（两路 ffmpeg 同写一个文件会互相截断）。
  return _onceByPath(out.path, () async {
    if (await out.exists() && await out.length() > 0) return out;
    final String? written = await retempo(
      inputPath: source.path,
      outputPath: out.path,
      tempo: tempo,
    );
    return written == null ? source : File(written);
  });
}

/// 同一个产物路径正在生成时，后到的请求等同一个 Future（并发查同一个词 / 连点 ♪）。
final Map<String, Future<File>> _inFlightOutputs = <String, Future<File>>{};

Future<File> _onceByPath(String path, Future<File> Function() produce) {
  final Future<File>? running = _inFlightOutputs[path];
  if (running != null) return running;
  final Future<File> started = produce();
  _inFlightOutputs[path] = started;
  started.whenComplete(() => _inFlightOutputs.remove(path)).ignore();
  return started;
}

/// 把缓存里的 [audio] 复制成 [outputDir] 下按 [key] 命名、带真实扩展名的文件。
///
/// 缓存文件会被淘汰，卡片要的文件得留住，所以复制一份出来（带扩展名：Anki 按它推断
/// MIME）。同名文件已在且大小一致就直接复用——它可能正被播放器打开，
/// 不能覆盖（Windows 上写一个被打开的文件会失败）。新文件先写到独占的临时名再改名
/// 发布，读者永远看不到写了一半的文件。
Future<File> _publishCachedCopy({
  required String key,
  required TtsCachedAudio audio,
  required Directory outputDir,
}) {
  final File out = File(
    p.join(
      outputDir.path,
      '$kTtsTermAudioFilePrefix${key.substring(0, 16)}.'
      '${audio.format.extension}',
    ),
  );
  return _onceByPath(out.path, () async {
    await outputDir.create(recursive: true);
    final File cached = File(audio.path);
    final int size = await cached.length();
    if (await out.exists() && await out.length() == size) return out;
    final File part = File(
      '${out.path}.${DateTime.now().microsecondsSinceEpoch}.part',
    );
    try {
      await cached.copy(part.path);
      if (await out.exists()) await out.delete();
      await part.rename(out.path);
    } finally {
      if (await part.exists()) {
        try {
          await part.delete();
        } on FileSystemException {
          // 临时区按 StorageLifecycle.cache 清理，残留不影响正确性。
        }
      }
    }
    return out;
  });
}

Future<File?> _synthesizeAtSourceSpeed({
  required String text,
  required MiningTtsFallbackVoice choice,
  required Directory outputDir,
  required SystemTtsToFile systemTts,
  required MiningTtsVoiceSource Function() voices,
  String? languageTag,
}) async {
  // 纯标点 / 符号词条（[ttsTextIsSilent]）没有能念的内容：合成入口只会给它一段
  // 静音，静音进卡片比没有音频更糟，按「没有单词音频」报出来。
  if (choice.kind != MiningTtsFallbackKind.none && ttsTextIsSilent(text)) {
    throw WordAudioUnavailable(t.models_tts_fallback_nothing_to_read);
  }
  switch (choice.kind) {
    case MiningTtsFallbackKind.none:
      return null;
    case MiningTtsFallbackKind.system:
      return _synthesizeWithSystemVoice(
        text: text,
        languageTag: languageTag,
        outputDir: outputDir,
        systemTts: systemTts,
        source: voices(),
      );
    case MiningTtsFallbackKind.preset:
      return _synthesizeWithPreset(
        text: text,
        presetId: choice.presetId!,
        outputDir: outputDir,
        source: voices(),
      );
  }
}

Future<File> _synthesizeWithSystemVoice({
  required String text,
  required String? languageTag,
  required Directory outputDir,
  required SystemTtsToFile systemTts,
  required MiningTtsVoiceSource source,
}) async {
  final TtsAudioCache cache = await source.cache();
  final String key = TtsAudioCache.keyFor(
    systemTtsFallbackAudioIdentity(languageTag: languageTag),
    text,
  );
  // 同一个词并发请求（连点 ♪、弹窗与制卡同时要）只合成一次：缓存本身不合并在途
  // 合成，两路系统语音各占一个工作进程既慢又多余。
  return _onceByPath(
    'system:$key|${outputDir.path}',
    () => _obtainSystemVoice(
      cache: cache,
      key: key,
      text: text,
      languageTag: languageTag,
      outputDir: outputDir,
      systemTts: systemTts,
    ),
  );
}

Future<File> _obtainSystemVoice({
  required TtsAudioCache cache,
  required String key,
  required String text,
  required String? languageTag,
  required Directory outputDir,
  required SystemTtsToFile systemTts,
}) async {
  final TtsCachedAudio audio;
  try {
    audio = await cache.obtain(key, (String partPath) async {
      final String written = await systemTts(text, partPath, languageTag);
      // 桌面实现可能写到别处（返回实际路径）：挪回缓存给的临时文件，由缓存校验发布。
      if (written != partPath) await File(written).rename(partPath);
      return const TtsResult(format: TtsAudioFormat.wav);
    });
  } on SystemTtsFailure catch (failure) {
    throw WordAudioUnavailable(systemTtsFailureText(failure), cause: failure);
  } on Object catch (error) {
    // 说成功却没写出文件 / 写出的不是能播的音频（缓存校验不过）：按合成失败上报。
    final SystemTtsFailure missing = SystemTtsFailure(
      SystemTtsFailureReason.synthesisFailed,
      languageTag: languageTag,
    );
    throw WordAudioUnavailable(
      systemTtsFailureText(missing),
      cause: error is FileSystemException || error is TtsFailure
          ? missing
          : error,
    );
  }
  return _publishCachedCopy(key: key, audio: audio, outputDir: outputDir);
}

Future<File> _synthesizeWithPreset({
  required String text,
  required String presetId,
  required Directory outputDir,
  required MiningTtsVoiceSource source,
}) async {
  final TtsVoicePreset? preset = source.presetById(presetId);
  if (preset == null) {
    throw WordAudioUnavailable(t.models_tts_fallback_voice_missing);
  }
  final TtsProviderDescriptor? descriptor = source.descriptorOf(
    preset.providerId,
  );
  if (descriptor == null || !descriptor.isAvailable) {
    throw WordAudioUnavailable(t.audiobook_tts_failure_unsupported);
  }
  if (descriptor.validate(preset).isNotEmpty) {
    throw WordAudioUnavailable(
      t.audiobook_tts_failure_not_configured,
      cause: const TtsFailure(TtsFailureCode.notConfigured),
    );
  }
  // 构造也在 try 里：引擎构造期就可能抛（参数解析 / 本机运行时缺失），漏在外面就会
  // 绕过下方的 WordAudioUnavailable 归一化，调用方只拿到一个裸异常。
  TtsProvider? provider;
  try {
    final TtsProvider active = descriptor.create(preset, source.host);
    provider = active;
    final TtsAudioCache cache = await source.cache();
    final String key = TtsAudioCache.keyFor(
      descriptor.audioIdentity(preset),
      text,
    );
    final TtsCachedAudio audio = await cache.obtain(
      key,
      (String out) => ttsSynthesizeSplittingOnReject(
        active,
        text,
        outputPath: out,
        cancel: TtsCancelToken(),
      ),
    );
    return await _publishCachedCopy(
      key: key,
      audio: audio,
      outputDir: outputDir,
    );
  } on WordAudioUnavailable {
    rethrow;
  } on TtsFailure catch (failure) {
    throw WordAudioUnavailable(
      ttsFailureText(failure, descriptor: descriptor),
      cause: failure,
    );
  } catch (error) {
    // 引擎的失败都是上面的 TtsFailure；到这里是本机问题，不说成「服务返回的音频无效」。
    throw WordAudioUnavailable(
      t.audiobook_studio_failure_internal,
      cause: error,
    );
  } finally {
    await provider?.dispose();
  }
}
