/// 一次制作里每句的声音、演出与缓存键（制作流程与制作台「哪些章要重做」同一口径）。
///
/// 章清单（`TtsChapterManifest`）按这里算出的键序认「是不是同一章」：制作流程据此沿用
/// 已入库的章，制作台据此标出「已有音频 / 已过期」。两处各算一遍就会漂开（声音身份、
/// 种子、念法、系列用词替换任何一处口径不同，制作台说「已有音频」的章制作时却整章
/// 重做），所以只在这里算。
library;

import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_direction.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_unvoiced.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';

/// 每句的声音（单句指定 → 角色（本书 → 系列）→ 任务默认声音）、解析好的声音预设、
/// 引擎实例与各引擎声明的演出能力。
///
/// 引擎能力在 [open] 时读一次：[disposeProviders] 之后 [keyOf] 照旧可用（制作流程
/// 合成完就先释放引擎，后面的步骤仍按同一份键认章）。
class TtsRenderKeying {
  TtsRenderKeying._({
    required this.sentences,
    required this.cast,
    required this.presetOf,
    required this.voices,
    required this.unavailable,
    required this.providers,
    required Map<String, TtsDirectionSupport> support,
  }) : _support = support;

  /// 解析 [indices] 里每句的声音并建引擎实例。
  ///
  /// [strict]：任务默认声音 [defaultPresetId] 解析不到时抛 [TtsRenderFailure]（制作
  /// 流程如实失败）；false 时（制作台只是估算）同其它解析不到的声音一样记进
  /// [unavailable]。角色 / 单句的声音解析不到一律记进 [unavailable]（那些句子占位）。
  /// 建引擎实例中途抛错时已建的先释放再抛。
  static Future<TtsRenderKeying> open({
    required TtsServices tts,
    required List<TtsVoicePreset> presets,
    required List<TtsPlanSentence> sentences,
    required Iterable<int> indices,
    required TtsCast cast,
    required String defaultPresetId,
    bool strict = true,
  }) async {
    final Map<int, String> presetOf = resolveTtsSentencePresets(
      sentences: sentences,
      indices: indices,
      cast: cast,
      defaultPresetId: defaultPresetId,
    );
    final Map<String, TtsRenderVoice> voices = <String, TtsRenderVoice>{};
    final Map<String, TtsRenderFailure> unavailable =
        <String, TtsRenderFailure>{};
    for (final String presetId in presetOf.values.toSet()) {
      try {
        voices[presetId] = resolveTtsRenderVoice(
          tts,
          presetId,
          presets: presets,
        );
      } on TtsRenderFailure catch (e) {
        if (strict && presetId == defaultPresetId) rethrow;
        unavailable[presetId] = e;
      }
    }
    final Map<String, TtsProvider> providers = <String, TtsProvider>{};
    final Map<String, TtsDirectionSupport> support =
        <String, TtsDirectionSupport>{};
    try {
      voices.forEach((String presetId, TtsRenderVoice voice) {
        final TtsProvider provider = voice.descriptor.create(
          voice.preset,
          tts.host,
        );
        providers[presetId] = provider;
        support[presetId] = ttsDirectionSupportOf(provider);
      });
    } catch (_) {
      for (final TtsProvider provider in providers.values) {
        await provider.dispose();
      }
      rethrow;
    }
    return TtsRenderKeying._(
      sentences: sentences,
      cast: cast,
      presetOf: presetOf,
      voices: voices,
      unavailable: unavailable,
      providers: providers,
      support: support,
    );
  }

  final List<TtsPlanSentence> sentences;
  final TtsCast cast;

  /// 计划下标 → 声音预设 id（只含 [open] 时给的句子）。
  final Map<int, String> presetOf;

  /// 解析成功的声音预设。
  final Map<String, TtsRenderVoice> voices;

  /// 解析不到的声音预设 → 失败原因。
  final Map<String, TtsRenderFailure> unavailable;

  /// 引擎实例（[disposeProviders] 后清空）。
  final Map<String, TtsProvider> providers;

  final Map<String, TtsDirectionSupport> _support;

  /// 这句实际念的文字（手动填写的念法优先）。
  String textOf(int planIndex) =>
      ttsSentenceSpokenText(cast, sentences[planIndex]);

  /// 这句实际下发的演出参数：种子按选角表（单句 → 作品默认），只留引擎支持的字段。
  /// 声音解析不到的句子没有演出。
  TtsDirection directionOf(int planIndex) {
    final TtsDirectionSupport? support = _support[presetOf[planIndex]!];
    if (support == null) return TtsDirection.none;
    return ttsSentenceDirection(
      support: support,
      cast: cast,
      sentence: sentences[planIndex],
    );
  }

  /// 这句在合成缓存 / 章清单里的键。
  String keyOf(int planIndex) {
    final String presetId = presetOf[planIndex]!;
    return ttsSentenceCacheKey(
      voiceIdentity:
          voices[presetId]?.identity ??
          <String, Object?>{'unavailable': presetId},
      direction: directionOf(planIndex),
      text: textOf(planIndex),
    );
  }

  /// 这句声音的身份摘要：同一个声音在各章用同一个响度增益，按它认（不含演出与文字）。
  String voiceKeyOf(int planIndex) {
    final TtsRenderVoice? voice = voices[presetOf[planIndex]!];
    return voice == null
        ? ''
        : TtsAudioCache.keyFor(voice.identity, '').substring(0, 16);
  }

  /// 释放并清空引擎实例（可重复调用）。
  Future<void> disposeProviders() async {
    final List<TtsProvider> all = providers.values.toList();
    providers.clear();
    for (final TtsProvider provider in all) {
      await provider.dispose();
    }
  }
}

/// 一章「这次制作会编出来的样子」：按序的缓存键 + 要插的停顿 + 只按预设算的停顿
/// （认旧 sidecar 用，见 [TtsChapterManifest.matches]）。
typedef TtsChapterExpectation = ({
  List<String> keys,
  List<int> gapsMs,
  List<int> legacyGapsMs,
});

/// [chapter] 这次会编出来的样子（键序 + 停顿），制作流程与制作台共用。
TtsChapterExpectation ttsChapterExpectation({
  required List<TtsPlanSentence> sentences,
  required TtsRenderChapter chapter,
  required String Function(int planIndex) keyOf,
  required TtsPausePreset pause,
  required TtsCast cast,
}) => (
  keys: <String>[for (final int i in chapter.planIndices) keyOf(i)],
  gapsMs: ttsChapterGapsMs(
    sentences: sentences,
    chapter: chapter,
    preset: pause,
    cast: cast,
  ),
  // 旧 sidecar 没记停顿：它编码时插的是只按预设算的那一份。
  legacyGapsMs: ttsChapterGapsMs(
    sentences: sentences,
    chapter: chapter,
    preset: pause,
  ),
);

/// 已编好的一章 [manifest] 是否就是这次要编的那一章（键序、停顿、预设、响度全一致）。
bool ttsChapterUpToDate(
  TtsChapterManifest? manifest, {
  required TtsRenderChapter chapter,
  required TtsChapterExpectation expected,
  required TtsPausePreset pause,
  required bool loudnorm,
}) =>
    manifest != null &&
    manifest.matches(
      chapter.section,
      expected.keys,
      pausePreset: pause.name,
      loudnorm: loudnorm,
      gapsMs: expected.gapsMs,
      legacyGapsMs: expected.legacyGapsMs,
    );
