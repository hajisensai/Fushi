/// 制卡时给**没有原声**的例句生成音频：用「例句声音」（[TtsVoiceUse.sentence]），与词语的
/// 声音分开记，解析与合成都走 mining_tts_fallback.dart 那一套。
///
/// 句子音频的取用顺序：
/// 1. 原声（有声书 / 漫画有声成品 / 视频 / 音乐 / 游戏语音 / 应用捕获）——有就用，原样保留；
/// 2. 该内容语言指定的例句声音；
/// 3. 例句的通用声音；
/// 4. 都没选：不生成，卡片没有句子音频（没选过时的行为不变）。
///
/// 选中的声音合成失败不换别的声音：卡照常落下、没有句子音频，原因随制卡结果给出。来源有
/// 原声却没取到的卡也不生成（BUG-172）。何时调用见 `MiningSentenceTtsRepository`。
library;

import 'dart:io';

import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioFormat, miningAudioFormatOf;

import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/system_tts.dart'
    show resolveSystemTtsLanguageTag;
import 'package:fushi/src/utils/misc/tts_channel.dart';

/// 按 [contentLanguage] 取例句声音的合成函数；没选（或选了不生成）返回 null。
///
/// 合成失败时那个函数抛 [WordAudioUnavailable]（带给用户看的原因）。
Future<File?> Function(String text)? miningSentenceTtsSynthesizer({
  required PrefStore prefs,
  required String? contentLanguage,
  required List<String?> Function() dictionaryLanguages,
}) {
  final MiningTtsFallbackVoice choice = miningSentenceTtsVoiceOf(
    prefs,
    contentLanguage: contentLanguage,
  );
  if (choice.kind == MiningTtsFallbackKind.none) return null;
  final SentenceAudioFormat audioFormat = miningAudioFormatOf(prefs);
  final double tempo = ttsFallbackSpeedOf(prefs);
  return (String text) async => synthesizeMiningTtsFallback(
    text: text,
    choice: choice,
    audioFormat: audioFormat,
    languageTag: choice.kind == MiningTtsFallbackKind.system
        ? resolveSystemTtsLanguageTag(
            text: text,
            installedDictionaryLanguages: dictionaryLanguages(),
          )
        : null,
    // 产物按「声音 + 文字」的缓存键命名：换声音不会改写已生成的文件。
    outputDir: await AppPaths.areaDirectory(AppStorageArea.miningTtsTemp),
    systemTts: (String text, String outputPath, String? languageTag) =>
        TtsChannel.instance.ttsToFile(
          text,
          outputPath,
          languageTag: languageTag,
        ),
    voices: () => miningTtsVoiceSourceOf(TtsServices.of(prefs)),
    tempo: tempo,
  );
}
