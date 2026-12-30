/// 补回没配上音的句子（未配音账本里的行）。
///
/// 每句一种做法（[TtsBackfillStrategy]）：
/// - 换配置重试：候选声音（本书的 → 系列的，见 [CastVoiceAssignment.retryVoicesOver]）
///   里第一个没失败过、也不是当前声音的；
/// - 指定声音：用户选的声音；
/// - 手动填写：用户填的念法，声音不变。
///
/// 只重合成账本里的句子。成功：把这次用的声音 / 念法写进选角表那一行
/// （[TtsCast.setLineOverrides]，之后重新生成也保留），从账本删掉；失败：账本里追加
/// 一次尝试。有成功的句子时排一个只做「含补回句的章」的制作任务（[planTtsBackfillRender]）：
/// 入库时与这本书已有的章合并（`tts_chapter_set.dart`），其余章原样保留。章与参数
/// （默认声音、停顿、响度）都按这些章入库时的清单取，不取队列里最近一个任务的——那个
/// 任务可能是之后另做别的章、被取消的一次，或者已经不在了。
///
/// 从读选角表到写回都占着这本书（[kTtsCastBackfillingCode]），标注与制作不会插进来；占用
/// 放开后才排制作，那一刻还被别处占着就把原因带回（[TtsBackfillResult.renderRejected]）。
library;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_audio/fushi_audio.dart' show AudiobookStorage;
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/tts_silence.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/render/tts_unvoiced.dart'
    show ttsFailureIsPerLine;
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_direction.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_retry.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi_engine/tts/local/irodori_voice_pack.dart';
import 'package:fushi_engine/tts/local/irodori_voice_pack_provider.dart';

import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_unvoiced.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';

enum TtsBackfillStrategy {
  /// 换配置重试（下一个候选声音）。
  retryNext,

  /// 用户指定声音。
  voice,

  /// 用户手动填写念法。
  say,
}

/// 补回一句的请求。
class TtsBackfillRequest {
  const TtsBackfillRequest.retryNext(this.lineId)
    : strategy = TtsBackfillStrategy.retryNext,
      voice = null,
      say = null;

  const TtsBackfillRequest.voice(this.lineId, String this.voice)
    : strategy = TtsBackfillStrategy.voice,
      say = null;

  const TtsBackfillRequest.say(this.lineId, String this.say)
    : strategy = TtsBackfillStrategy.say,
      voice = null;

  final String lineId;
  final TtsBackfillStrategy strategy;
  final String? voice;
  final String? say;
}

/// 一句补回的具体做法。
class TtsBackfillAttempt {
  const TtsBackfillAttempt({
    required this.lineId,
    required this.sentence,
    required this.presetId,
    required this.text,
    required this.voiceOverride,
    required this.sayOverride,
  });

  final String lineId;
  final TtsPlanSentence sentence;

  /// 这次合成用的声音预设。
  final String presetId;

  /// 这次念的文字。
  final String text;

  /// 成功后写进选角表那一行的单句声音 / 念法（null = 不单独指定）。
  final String? voiceOverride;
  final String? sayOverride;
}

/// 补回计划：能试的句子，以及「换配置重试」候选已经用尽的句子。
typedef TtsBackfillPlan = ({
  List<TtsBackfillAttempt> attempts,
  List<String> exhausted,
});

/// 把请求落成具体做法（纯函数）。不在账本里、或计划里已经找不到的行忽略。
/// [defaultPresetId] = 任务默认声音（选角表没给声音的句子用它）。
TtsBackfillPlan planTtsBackfill({
  required TtsCast cast,
  required CastVoicingLedger ledger,
  required List<TtsPlanSentence> sentences,
  required List<TtsBackfillRequest> requests,
  required String defaultPresetId,
}) {
  final Map<String, TtsPlanSentence> byId = <String, TtsPlanSentence>{
    for (final TtsPlanSentence s in sentences) ttsSentenceLineId(s): s,
  };
  final List<String> candidates = cast.ownAssignment.retryVoicesOver(
    cast.series,
  );
  final List<TtsBackfillAttempt> attempts = <TtsBackfillAttempt>[];
  final List<String> exhausted = <String>[];
  for (final TtsBackfillRequest request in requests) {
    final CastVoicingEntry? entry = ledger.entries[request.lineId];
    final TtsPlanSentence? sentence = byId[request.lineId];
    if (entry == null || sentence == null) continue;
    final String? lineVoice =
        cast.lines[ttsLineKey(sentence.section, sentence.matchStart)]?.voice;
    final String? currentSay = cast.sayFor(
      sentence.section,
      sentence.matchStart,
    );
    final String assigned =
        cast.presetFor(sentence.section, sentence.matchStart) ??
        defaultPresetId;
    switch (request.strategy) {
      case TtsBackfillStrategy.retryNext:
        final String? next = entry.nextRetryVoice(assigned, candidates);
        if (next == null) {
          exhausted.add(request.lineId);
          continue;
        }
        attempts.add(
          TtsBackfillAttempt(
            lineId: request.lineId,
            sentence: sentence,
            presetId: next,
            text: currentSay ?? sentence.spokenText,
            voiceOverride: next,
            sayOverride: currentSay,
          ),
        );
      case TtsBackfillStrategy.voice:
        attempts.add(
          TtsBackfillAttempt(
            lineId: request.lineId,
            sentence: sentence,
            presetId: request.voice!,
            text: currentSay ?? sentence.spokenText,
            voiceOverride: request.voice,
            sayOverride: currentSay,
          ),
        );
      case TtsBackfillStrategy.say:
        final String say = request.say!.trim();
        if (say.isEmpty) continue;
        attempts.add(
          TtsBackfillAttempt(
            lineId: request.lineId,
            sentence: sentence,
            presetId: assigned,
            text: say,
            voiceOverride: lineVoice,
            sayOverride: say,
          ),
        );
    }
  }
  return (attempts: attempts, exhausted: exhausted);
}

/// 补回之后要排的制作任务：只做 [sections]（含补回句的章），参数取这些章入库时的
/// 清单。
typedef TtsBackfillRender = ({
  List<int> sections,
  String presetId,
  String pausePreset,
  bool normalizeLoudness,
  bool opus,
  bool verify,
});

/// 补回之后排什么任务（纯函数）。[filled] = 补回成功的句子。
///
/// 只在现有有声书是制作出来的时候排：导入的 / 没有有声书时补回只写缓存与选角表
/// （没有可补的成品；按章做会把导入的有声书整组换成这几章）。[sections] 永远非空
/// ——空表在任务里表示「全书」。参数按章的清单取（spine 顺序第一个有记录的章），
/// 没记录才退回 [last]（最近一个任务）与 [fallbackPresetId]。
TtsBackfillRender? planTtsBackfillRender({
  required TtsExistingAudiobook existing,
  required Iterable<TtsPlanSentence> filled,
  required TtsRenderJob? last,
  required String fallbackPresetId,
}) {
  if (!existing.isGenerated) return null;
  final List<int> sections = <int>{
    for (final TtsPlanSentence s in filled) s.section,
  }.toList()..sort();
  if (sections.isEmpty) return null;
  final ({String? presetId, TtsChapterManifest? manifest}) recorded =
      ttsRecordedRenderSettings(existing, sections);
  final TtsChapterManifest? m = recorded.manifest;
  return (
    sections: sections,
    presetId: recorded.presetId ?? last?.presetId ?? fallbackPresetId,
    pausePreset: m?.pausePreset ?? last?.pausePreset ?? 'standard',
    opus: m?.opus ?? last?.opus ?? false,
    normalizeLoudness: m?.loudnorm ?? last?.normalizeLoudness ?? true,
    verify: m == null ? (last?.verify ?? false) : m.verification != null,
  );
}

/// 补回的结果。
class TtsBackfillResult {
  const TtsBackfillResult({
    required this.succeeded,
    required this.failed,
    required this.exhausted,
    required this.renderQueued,
    required this.renderBusy,
    this.renderRejected,
  });

  final int succeeded;
  final int failed;

  /// 候选声音用尽、没试的句子数。
  final int exhausted;

  /// 排了重新生成的任务。
  final bool renderQueued;

  /// 这本书已有任务在跑 / 排队，没再排（它跑完后再生成一次才能带上补回的句子）。
  final bool renderBusy;

  /// 句子补回了，但制作队列此刻不收这本书（准入原因码）：要等它放开后再生成一次。
  final String? renderRejected;
}

/// 补回失败（整体性的：书不在 / 没有可用的默认声音 / 选角表正被别处占着，一句都没试）。
class TtsBackfillFailure implements Exception {
  const TtsBackfillFailure(this.code);
  final String code;

  @override
  String toString() => 'TtsBackfillFailure($code)';
}

/// 补回 [requests]，见库注释。[onProgress] = 已试句数 / 待试句数。
Future<TtsBackfillResult> backfillTtsUnvoiced({
  required AudioProductionHost appModel,
  required String bookKey,
  required List<TtsBackfillRequest> requests,
  void Function(int done, int total)? onProgress,
  bool Function()? isCancelled,
  @visibleForTesting
  Future<void> Function(TtsBackfillAttempt attempt)? synthesize,
}) async {
  final TtsServices tts = TtsServices.of(appModel.prefsRepo);
  final ({EpubBookRow row, EpubBook book})? loaded = await loadEpubForStudio(
    appModel.database,
    bookKey,
  );
  if (loaded == null) throw const TtsBackfillFailure('book_missing');
  final TtsRenderQueue queue = ttsRenderQueueFor(appModel);
  await queue.load();
  final TtsRenderJob? last = queue.latestFor(bookKey);

  final _FilledBackfill done;
  try {
    done = await runTtsCastAiEdit(
      bookKey,
      () => _fillTtsUnvoiced(
        appModel: appModel,
        bookKey: bookKey,
        book: loaded.book,
        tts: tts,
        last: last,
        requests: requests,
        onProgress: onProgress,
        isCancelled: isCancelled,
        synthesize: synthesize,
      ),
      occupancy: kTtsCastBackfillingCode,
    );
  } on TtsCastEditBlocked catch (e) {
    throw TtsBackfillFailure(e.code);
  }

  bool queued = false;
  bool busy = false;
  String? rejected;
  if (done.render case final TtsBackfillRender render) {
    if (last != null && !last.isTerminal) {
      busy = true;
    } else {
      rejected = await enqueueTtsBackfillRender(
        queue,
        bookKey: bookKey,
        title: last?.title ?? loaded.row.title,
        render: render,
      );
      queued = rejected == null;
    }
  }
  return TtsBackfillResult(
    succeeded: done.succeeded,
    failed: done.failed,
    exhausted: done.exhausted,
    renderQueued: queued,
    renderBusy: busy,
    renderRejected: rejected,
  );
}

/// 排「重做受影响的章」；队列此刻不收这本书时返回准入原因码，排上了返回 null。句子到这里
/// 已经补回并落盘，拒收不能当成补回失败。
@visibleForTesting
Future<String?> enqueueTtsBackfillRender(
  TtsRenderQueue queue, {
  required String bookKey,
  required String title,
  required TtsBackfillRender render,
}) async {
  try {
    await queue.enqueue(
      bookKey: bookKey,
      title: title,
      presetId: render.presetId,
      sections: render.sections,
      verify: render.verify,
      pausePreset: render.pausePreset,
      opus: render.opus,
      normalizeLoudness: render.normalizeLoudness,
    );
    return null;
  } on TtsRenderRejected catch (e) {
    return e.reason;
  }
}

typedef _FilledBackfill = ({
  int succeeded,
  int failed,
  int exhausted,
  TtsBackfillRender? render,
});

/// 逐句合成并写回选角表 / 账本，算出要重做哪些章。
Future<_FilledBackfill> _fillTtsUnvoiced({
  required AudioProductionHost appModel,
  required String bookKey,
  required EpubBook book,
  required TtsServices tts,
  required TtsRenderJob? last,
  required List<TtsBackfillRequest> requests,
  required void Function(int done, int total)? onProgress,
  required bool Function()? isCancelled,
  required Future<void> Function(TtsBackfillAttempt attempt)? synthesize,
}) async {
  final TtsCastBundle bundle = await loadTtsCastBundle(appModel, bookKey);
  // 与制作流程同一口径：念的文字过系列用词替换表（手动填写的念法不过）。
  final TtsBookPlan plan = ttsPlanWithSubstitutions(
    await buildStudioPlan(book, tts),
    (await SettingMap.load()).renderingTable(
      bundle.series?.substitutions ?? const <CastTextSubstitution>[],
    ),
    cast: bundle.cast,
    roster: bundle.series?.roster ?? kTtsNoSeriesRoster,
  );
  // 现有有声书按章认（持久目录里的章清单），补回的章与它当初的参数都从这里取。
  final TtsExistingAudiobook existing = await readTtsExistingAudiobook(
    db: appModel.database,
    bookKey: bookKey,
    persistDir: await AudiobookStorage.ensurePersistDir(bookKey),
  );
  final Map<String, TtsPlanSentence> byLineId = <String, TtsPlanSentence>{
    for (final TtsPlanSentence s in plan.sentences) ttsSentenceLineId(s): s,
  };
  final List<int> requestedSections = <int>{
    for (final TtsBackfillRequest r in requests)
      if (byLineId[r.lineId] case final TtsPlanSentence s) s.section,
  }.toList()..sort();
  // 没单独指定声音的句子用的默认声音：这些章当初做的时候用的那个。
  final String? defaultPresetId =
      ttsRecordedRenderSettings(existing, requestedSections).presetId ??
      last?.presetId ??
      tts.store.activePreset()?.id;
  if (defaultPresetId == null) throw const TtsBackfillFailure('no_voice');
  final TtsCast cast = bundle.cast;
  final CastVoicingStore voicingStore = ttsVoicingStoreFor(appModel);
  final CastVoicingLedger ledger = await voicingStore.load(bookKey);
  final TtsBackfillPlan backfill = planTtsBackfill(
    cast: cast,
    ledger: ledger,
    sentences: plan.sentences,
    requests: requests,
    defaultPresetId: defaultPresetId,
  );

  final TtsAudioCache cache = await tts.cache();
  final Map<String, TtsProvider> providers = <String, TtsProvider>{};
  late final List<TtsVoicePreset> productionPresets = ttsProductionPresets(
    tts,
    appModel,
  );
  final Map<String, TtsRenderVoice> voices = <String, TtsRenderVoice>{};
  final TtsCancelToken cancel = TtsCancelToken();
  final IrodoriRenderWindow window = IrodoriRenderWindow(cache);
  IrodoriRenderLine lineFor(TtsBackfillAttempt attempt) {
    final TtsRenderVoice voice = voices[attempt.presetId] ??=
        resolveTtsRenderVoice(
          tts,
          attempt.presetId,
          presets: productionPresets,
        );
    final TtsProvider provider = providers[attempt.presetId] ??= voice
        .descriptor
        .create(voice.preset, tts.host);
    // 与制作任务同一口径（演出参数 + 缓存键），随后排的制作任务才能直接命中这次
    // 补回的音频，而不是按原样再合成一遍。
    final TtsDirection direction = ttsSentenceDirection(
      support: ttsDirectionSupportOf(provider),
      cast: cast,
      sentence: attempt.sentence,
    );
    final String key = ttsSentenceCacheKey(
      voiceIdentity: voice.identity,
      direction: direction,
      text: attempt.text,
    );
    return (
      key: key,
      provider: provider,
      text: attempt.text,
      direction: direction,
    );
  }

  Iterable<IrodoriRenderLine> following(int start) sync* {
    for (final TtsBackfillAttempt attempt
        in backfill.attempts
            .skip(start)
            .take(IrodoriRenderWindow.capacity - 1)) {
      if (isCancelled?.call() ?? false) return;
      if (ttsTextIsSilent(attempt.text) ||
          !IrodoriPackVoiceId.isPackVoice(attempt.presetId)) {
        continue;
      }
      try {
        yield lineFor(attempt);
      } on TtsRenderFailure {
        // 尚未轮到的声音解析失败，留给对应句子的记账路径处理。
        continue;
      }
    }
  }

  int succeeded = 0;
  int failed = 0;
  final List<TtsPlanSentence> filled = <TtsPlanSentence>[];
  // 合成耗时期间选角表 / 账本可能被渲染入库、AI 标注或制作台并发改写：这里只收
  // 本次补回的增量，退出时在最新落盘状态上串行应用（BUG-6321）。
  final List<void Function(TtsCast)> castDeltas = <void Function(TtsCast)>[];
  final List<void Function(CastVoicingLedger)> ledgerDeltas =
      <void Function(CastVoicingLedger)>[];
  try {
    for (int i = 0; i < backfill.attempts.length; i++) {
      if (isCancelled?.call() ?? false) break;
      onProgress?.call(i, backfill.attempts.length);
      final TtsBackfillAttempt attempt = backfill.attempts[i];
      try {
        // 纯标点句（「！」）没有要念的内容：不送引擎，制作时按停顿处理，直接销账。
        if (!ttsTextIsSilent(attempt.text)) {
          if (synthesize != null) {
            await synthesize(attempt);
          } else {
            final IrodoriRenderLine line = lineFor(attempt);
            await ttsWithRetry(
              () => cache.obtain(
                line.key,
                (String outputPath) => window.synthesize(
                  line,
                  outputPath: outputPath,
                  cancel: cancel,
                  following: () => following(i + 1),
                ),
              ),
              cancel: cancel,
            );
          }
        }
        castDeltas.add(
          (TtsCast fresh) => fresh.setLineOverrides(
            attempt.sentence.section,
            attempt.sentence.matchStart,
            voice: attempt.voiceOverride,
            say: attempt.sayOverride,
          ),
        );
        ledgerDeltas.add(
          (CastVoicingLedger fresh) => fresh.resolve(attempt.lineId),
        );
        filled.add(attempt.sentence);
        succeeded++;
      } catch (e) {
        if (e is! TtsRenderFailure && !ttsFailureIsPerLine(e)) rethrow;
        final DateTime at = DateTime.now();
        final String code = ttsUnvoicedCode(e);
        final String? detail = ttsUnvoicedDetail(e);
        ledgerDeltas.add(
          (CastVoicingLedger fresh) => fresh.recordFailure(
            lineId: attempt.lineId,
            text: attempt.text,
            voice: attempt.presetId,
            code: code,
            detail: detail,
            now: at,
          ),
        );
        failed++;
      }
    }
    onProgress?.call(backfill.attempts.length, backfill.attempts.length);
  } finally {
    await window.close();
    for (final TtsProvider provider in providers.values) {
      await provider.dispose();
    }
    // 成功写进选角表的覆盖和账本按增量合并进最新落盘状态，中途出错也不丢已补回的句子，
    // 没有增量时不写盘。
    if (castDeltas.isNotEmpty) {
      await ttsCastStoreFor(appModel).update(bookKey, (TtsCast fresh) {
        for (final void Function(TtsCast) delta in castDeltas) {
          delta(fresh);
        }
      });
    }
    if (ledgerDeltas.isNotEmpty) {
      await voicingStore.update(bookKey, (CastVoicingLedger fresh) {
        for (final void Function(CastVoicingLedger) delta in ledgerDeltas) {
          delta(fresh);
        }
      });
    }
  }

  return (
    succeeded: succeeded,
    failed: failed,
    exhausted: backfill.exhausted.length,
    render: planTtsBackfillRender(
      existing: existing,
      filled: filled,
      last: last,
      fallbackPresetId: defaultPresetId,
    ),
  );
}
