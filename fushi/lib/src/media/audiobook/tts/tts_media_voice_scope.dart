/// 一本书 / 一部漫画朗读时的「作品身份」（[TtsMediaVoiceScope]）：书键 + 系列 + 语言。
///
/// 系列与有声书制作台同一口径（[resolveSeriesKey]：制作台里显式关联的系列 → 书架
/// 合集；显式「不归入系列」的书没有系列），所以制作台里看到的系列与朗读记声音用的
/// 系列是同一个。保留语言来源，书和漫画共用同一解析。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/models/content_language.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';

/// 按作品语言和全局默认解析，同时保留系列分组用的语言。
Future<TtsMediaVoiceScope> resolveTtsMediaVoiceScope(
  AudioProductionHost host,
  String bookKey, {
  required String? globalDefault,
}) async {
  final EpubBookRow? row = await host.database.getEpubBook(bookKey);
  final String? declared = resolveContentLanguage(
    explicit: await declaredBookContentLanguage(host.database, bookKey),
  );
  return TtsMediaVoiceScope(
    bookKey: bookKey,
    seriesKey: await resolveSeriesKey(host, bookKey),
    language: resolveContentLanguage(
      explicit: declared,
      globalDefault: globalDefault,
    ),
    languageIsFallback: declared == null,
    titles: <String>[if (row != null) row.title],
  );
}
