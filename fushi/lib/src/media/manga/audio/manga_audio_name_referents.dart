/// 漫画有声制作台的「判定名字指的是谁」（BUG-5271 缺口 2）：系列用词替换表里同一写法
/// 有几条人名条目（各属不同角色）时，让 AI 逐句判定本卷台词里这个写法指的是谁，记进
/// 演出稿（`MangaScriptLine.nameRefs`）并存盘。纯逻辑在
/// `fushi_engine/tts/manga_audio/manga_name_referents.dart`。
library;

import 'dart:io' show IOException;

import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_name_referent_pass.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate.dart'
    show mergedMangaRoster;
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_name_referents.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

import 'package:fushi/src/ai/ai_manga_audio_assistant.dart'
    show resolveMangaAudioProvider;
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_name_referents.dart'
    show castNameReferentAskOn;
import 'package:fushi/src/media/manga/audio/manga_audio_render_service.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';

/// 没给漫画有声配 AI 提供商。
const String kMangaNameReferentNoProvider = 'no_ai_provider';

/// 判出的结果没存上：这卷在判定期间被别处存过（标注任务、ctl），调用方应重读。
const String kMangaNameReferentStale = 'stale';

/// 判定 [volume] 里还没判定的台词并存盘。[CastNameReferentSummary.failure]：
/// [kMangaNameReferentNoProvider] / [kMangaNameReferentStale] / AI 客户端的脱敏短码 /
/// [kCastNameReferentBadOutput]。中途失败时已判出的句子照样存盘。
Future<CastNameReferentSummary> resolveMangaVolumeNameReferents(
  AudioProductionHost appModel,
  MangaAudioVolume volume,
) async {
  final AiProviderConfig? provider = resolveMangaAudioProvider(appModel);
  if (provider == null) {
    return (asked: 0, resolved: 0, failure: kMangaNameReferentNoProvider);
  }
  final ({CastNameReferentAsk ask, void Function() close}) asker =
      castNameReferentAskOn(provider);
  try {
    return await resolveAndSaveMangaNameReferents(
      settings: await SettingMap.load(),
      script: volume.script,
      pageBlocks: volume.pageBlocks,
      roster: mergedMangaRoster(
        series: volume.series?.roster ?? const <String, TtsCastCharacter>{},
        volume: volume.script.roster,
      ).values,
      ask: asker.ask,
      saveIfCurrent: () => mangaAudioScriptStoreFor(
        appModel,
      ).saveIfCurrent(volume.bookKey, volume.script),
    );
  } on FormatException {
    return (asked: 0, resolved: 0, failure: 'invalid_setting_map');
  } on IOException {
    return (asked: 0, resolved: 0, failure: 'io_error');
  } finally {
    asker.close();
  }
}

/// [resolveMangaVolumeNameReferents] 去掉提供商与存储的部分（测试用假的 [ask] /
/// [saveIfCurrent] 驱动）：[ask] 抛 [AiChatFailure] 时记下短码；演出稿的行有变化才存，
/// [saveIfCurrent] 返回 false = 这卷已被别处存过（[kMangaNameReferentStale]）。
Future<CastNameReferentSummary> resolveAndSaveMangaNameReferents({
  required MangaAudioScript script,
  required List<List<MokuroBlock>> pageBlocks,
  required Iterable<TtsCastCharacter> roster,
  required CastNameReferentAsk ask,
  required Future<bool> Function() saveIfCurrent,
  SettingMap settings = SettingMap.empty,
}) async {
  final List<MangaScriptLine> before = List<MangaScriptLine>.of(script.lines);
  CastNameReferentSummary summary;
  try {
    summary = await resolveMangaNameReferents(
      settings: settings,
      script: script,
      pageBlocks: pageBlocks,
      roster: roster,
      ask: ask,
    );
  } on AiChatFailure catch (e) {
    summary = (asked: 0, resolved: 0, failure: e.message);
  }
  bool changed = before.length != script.lines.length;
  for (int i = 0; !changed && i < before.length; i++) {
    changed = !identical(before[i], script.lines[i]);
  }
  if (changed && !await saveIfCurrent()) {
    return (
      asked: summary.asked,
      resolved: 0,
      failure: kMangaNameReferentStale,
    );
  }
  return summary;
}
