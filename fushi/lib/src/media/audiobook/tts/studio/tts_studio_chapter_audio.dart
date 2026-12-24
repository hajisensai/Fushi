/// 制作台上每章的音频状态（已有音频 / 需更新 / 无音频）：与制作流程同一口径
/// （[TtsRenderKeying] + [ttsChapterUpToDate]）判断已入库的章再做一次会不会直接沿用。
library;

import 'package:fushi_engine/media/video/ffmpeg_backend.dart'
    show resolveFfmpegBackend;
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';

import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_keying.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';

/// 本机 ffmpeg 能不能量响度（制作台打开一次查一次）。
Future<bool> ttsStudioLoudnormAvailable() =>
    ttsFfmpegCanMeasureLoudness(resolveFfmpegBackend());

/// 按现在的计划与设置（默认声音 [defaultPresetId]、停顿 [pause]、响度
/// [normalizeLoudness]，选角表与系列用词替换 [bundle]）判每章的音频状态。
/// [basePlan] = 制作台的计划（[buildStudioPlan]，还没过系列用词替换）。
///
/// 现有有声书不是制作出来的时不建引擎实例，全部 [TtsChapterAudioState.none]。
Future<Map<int, TtsChapterAudioState>> loadTtsStudioChapterStates({
  required AudioProductionHost appModel,
  required TtsServices tts,
  required TtsExistingAudiobook existing,
  required TtsBookPlan basePlan,
  required TtsCastBundle bundle,
  required String defaultPresetId,
  required TtsPausePreset pause,
  required bool normalizeLoudness,
  required bool loudnormAvailable,
}) async {
  final TtsBookPlan plan = ttsPlanWithSubstitutions(
    basePlan,
    (await SettingMap.load()).renderingTable(
      bundle.series?.substitutions ?? const <CastTextSubstitution>[],
    ),
    cast: bundle.cast,
    roster: bundle.series?.roster ?? kTtsNoSeriesRoster,
  );
  final List<TtsRenderChapter> chapters = groupTtsRenderChapters(
    plan.sentences,
  );
  final List<int> sections = <int>[
    for (final TtsRenderChapter c in chapters) c.section,
  ];
  if (!existing.isGenerated) {
    return ttsChapterAudioStates(
      existing: existing,
      sections: sections,
      upToDate: (_) => false,
    );
  }
  final Set<int> have = existing.sections;
  final Map<int, TtsRenderChapter> bySection = <int, TtsRenderChapter>{
    for (final TtsRenderChapter c in chapters)
      if (have.contains(c.section)) c.section: c,
  };
  final TtsRenderKeying keying = await TtsRenderKeying.open(
    tts: tts,
    presets: ttsProductionPresets(tts, appModel),
    sentences: plan.sentences,
    indices: <int>[
      for (final TtsRenderChapter c in bySection.values) ...c.planIndices,
    ],
    cast: bundle.cast,
    defaultPresetId: defaultPresetId,
    strict: false,
  );
  try {
    final bool loudnorm = normalizeLoudness && loudnormAvailable;
    return ttsChapterAudioStates(
      existing: existing,
      sections: sections,
      upToDate: (TtsStoredChapter stored) {
        final TtsRenderChapter? chapter = bySection[stored.section];
        if (chapter == null) return false;
        return ttsChapterUpToDate(
          stored.manifest,
          chapter: chapter,
          expected: ttsChapterExpectation(
            sentences: plan.sentences,
            chapter: chapter,
            keyOf: keying.keyOf,
            pause: pause,
            cast: bundle.cast,
          ),
          pause: pause,
          loudnorm: loudnorm,
        );
      },
    );
  } finally {
    await keying.disposeProviders();
  }
}
